#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# 编译命令: pyinstaller --noconsole --onefile --name "SNES MSU1 BRR视频转换器" "SNES MSU1 BRR视频转换器.py"

import os
import sys
import subprocess
import shutil
import struct
import tkinter as tk
from tkinter import ttk, filedialog, messagebox
import threading
import time
import re

# 24kHz 立体声 BRR 常量 (1 块 = 297B 左 + 297B 右 = 594B = 22.000 ms; 27000 B/s)
BRR_SAMPLE_RATE = 24000
BRR_BLOCK_BYTES = 594
PREROLL_BLOCKS = 2             # 2 块预充 (44ms) + 实机 3 块静音 = 5 块 (110ms) 起播
PREROLL_BYTES = PREROLL_BLOCKS * BRR_BLOCK_BYTES
VIDEO_HALF1_BYTES = 16256
VIDEO_HALF2_BYTES = 16768
FRAME_FIXED_BYTES = VIDEO_HALF1_BYTES + 1 + VIDEO_HALF2_BYTES + 1  # 33026 B/帧 (含两个 1B 音频块数头)
NONE_TRACK_LABEL = "无 (仅单音轨)"


class MSU1Converter:
    def __init__(self, root):
        self.root = root
        self.root.title("SNES MSU1视频转换器 (24kHz BRR 双音轨+快进快退版)")
        self.root.geometry("880x570")
        self.root.resizable(False, False)

        # 修复 PyInstaller 路径问题
        if getattr(sys, 'frozen', False):
            self.base_path = os.path.dirname(sys.executable)
        else:
            self.base_path = os.path.dirname(os.path.abspath(__file__))

        self.bin_path = os.path.join(self.base_path, "bin")

        self.video_path = tk.StringVar()
        self.sub_path = tk.StringVar()
        self.output_dir = tk.StringVar()
        self.thread_mode = tk.StringVar(value="多线程")
        self.test_mode = tk.BooleanVar(value=False)

        self.total_frames = 0
        self.stop_monitor = False
        self.start_time = 0
        self.video_duration_sec = 0.0

        self.audio_map_dict = {}

        # --------------------------
        # 1. 输入文件区
        # --------------------------
        ttk.Label(root, text="输入视频文件:").place(x=20, y=10)
        ttk.Entry(root, textvariable=self.video_path, width=85).place(x=20, y=35)
        ttk.Button(root, text="浏览", command=self.select_video).place(x=720, y=32)

        ttk.Label(root, text="外挂字幕 (支持 srt/ass，全自动物理洗底):").place(x=20, y=65)
        ttk.Entry(root, textvariable=self.sub_path, width=85).place(x=20, y=90)
        ttk.Button(root, text="浏览", command=self.select_subtitle).place(x=720, y=87)

        # --------------------------
        # 2. 左侧选项区
        # --------------------------
        ttk.Label(root, text="帧率模式 (SPC700 硬件锁频):").place(x=20, y=130)
        fps_options = [
            "NTSC 29.97 fps (满帧)",
            "NTSC 23.976 fps (电影)",
            "NTSC 14.985 fps (半帧)",
            "NTSC 11.988 fps (低帧)",
            "PAL 25.00 fps (满帧)",
            "PAL 20.00 fps (省流)",
            "PAL 12.50 fps (半帧)",
            "PAL 10.00 fps (低帧)"
        ]
        self.fps_mode = tk.StringVar(value=fps_options[0])
        self.fps_combobox = ttk.Combobox(root, textvariable=self.fps_mode, state="readonly", values=fps_options, width=20)
        self.fps_combobox.place(x=20, y=150)

        ttk.Label(root, text="降色与抖动算法 (决定画质):").place(x=190, y=130)
        dither_options = [
            "Floyd-Steinberg (默认经典)",
            "无抖动硬切 (动漫平涂推荐)",
            "Riemersma (动态画面推荐)",
            "LAB色彩+Riemersma (高画质)"
        ]
        self.dither_algo = tk.StringVar()
        self.dither_combobox = ttk.Combobox(root, textvariable=self.dither_algo, state="readonly", values=dither_options, width=25)
        self.dither_combobox.place(x=190, y=150)
        self.dither_combobox.current(0)

        ttk.Label(root, text="线程模式:").place(x=20, y=190)
        ttk.Radiobutton(root, text="单线程", variable=self.thread_mode, value="单线程").place(x=80, y=190)
        ttk.Radiobutton(root, text="多线程", variable=self.thread_mode, value="多线程").place(x=150, y=190)

        ttk.Checkbutton(root, text="测试模式 (仅转换前 30 秒)", variable=self.test_mode).place(x=220, y=190)

        # --------------------------
        # 3. 右侧视频信息与双音轨选择
        # --------------------------
        ttk.Label(root, text="视频信息:").place(x=400, y=122)
        self.info_line1 = ttk.Label(root, text="—", width=40, anchor="w", relief="sunken", padding=(4, 1))
        self.info_line1.place(x=460, y=122)

        self.info_line2 = ttk.Label(root, text="—", width=40, anchor="w", relief="sunken", padding=(4, 1))
        self.info_line2.place(x=460, y=147)

        self.info_line3 = ttk.Label(root, text="—", width=40, anchor="w", relief="sunken", padding=(4, 1))
        self.info_line3.place(x=460, y=172)

        ttk.Label(root, text="音轨 1:").place(x=400, y=200)
        self.audio_track1_var = tk.StringVar()
        self.audio_combobox1 = ttk.Combobox(root, textvariable=self.audio_track1_var, state="readonly", width=38)
        self.audio_combobox1.place(x=460, y=200)
        self.audio_combobox1.set("等待载入视频...")

        ttk.Label(root, text="音轨 2:").place(x=400, y=228)
        self.audio_track2_var = tk.StringVar(value=NONE_TRACK_LABEL)
        self.audio_combobox2 = ttk.Combobox(root, textvariable=self.audio_track2_var, state="readonly", width=38)
        self.audio_combobox2.place(x=460, y=228)
        self.audio_combobox2.set(NONE_TRACK_LABEL)

        # --------------------------
        # 4. 输出文件夹
        # --------------------------
        ttk.Label(root, text="输出文件夹:").place(x=20, y=260)
        ttk.Entry(root, textvariable=self.output_dir, width=85).place(x=20, y=285)
        ttk.Button(root, text="浏览", command=self.select_output).place(x=720, y=282)

        # --------------------------
        # 5. 进度条与日志
        # --------------------------
        self.progress_var = tk.DoubleVar()
        self.progress_bar = ttk.Progressbar(root, variable=self.progress_var, maximum=100)
        self.progress_bar.place(x=20, y=330, width=710, height=24)

        self.progress_label = ttk.Label(root, text="0% | 00:00 / 00:00")
        self.progress_label.place(x=740, y=330)

        self.log_text = tk.Text(root, width=110, height=10)
        self.log_text.place(x=20, y=370)
        self.log_text.config(state=tk.DISABLED)

        self.start_btn = ttk.Button(root, text="开始转换", command=self.start_thread)
        self.start_btn.place(x=400, y=525)

    # ==========================
    # 辅助工具函数
    # ==========================
    def log(self, msg, replace=False):
        def _append():
            self.log_text.config(state=tk.NORMAL)
            if replace:
                lines = int(self.log_text.index('end-1c').split('.')[0])
                if lines > 1:
                    self.log_text.delete("end-2l", "end-1l")
            self.log_text.insert(tk.END, msg + "\n")
            self.log_text.see(tk.END)
            self.log_text.config(state=tk.DISABLED)
        self.root.after(0, _append)

    def update_progress_label(self, pct, used, eta):
        used_str = f"{used // 60:02d}:{used % 60:02d}"
        eta_str = f"{eta // 60:02d}:{eta % 60:02d}"
        txt = f"{pct:.0f}% | {used_str} / {eta_str}"
        self.root.after(0, lambda: self.progress_label.config(text=txt))

    def set_progress(self, v):
        self.root.after(0, lambda: self.progress_var.set(v))

    def set_video_info(self, line1, line2, line3):
        self.root.after(0, lambda: self.info_line1.config(text=line1))
        self.root.after(0, lambda: self.info_line2.config(text=line2))
        self.root.after(0, lambda: self.info_line3.config(text=line3))

    def select_video(self):
        path = filedialog.askopenfilename(filetypes=[("视频文件", "*.avi *.mp4 *.mkv *.mov *.mpg *.mpeg"), ("所有文件", "*.*")])
        if not path:
            return

        win_path = os.path.normpath(path)
        self.video_path.set(win_path)

        self.set_video_info("读取中...", "", "")
        threading.Thread(target=self.get_video_info, args=(win_path,), daemon=True).start()

        self.output_dir.set(os.path.normpath(os.path.splitext(win_path)[0] + "_msu1_brr"))

    def select_subtitle(self):
        path = filedialog.askopenfilename(filetypes=[("字幕文件", "*.srt *.ass *.vtt"), ("所有文件", "*.*")])
        if path:
            win_path = os.path.normpath(path)
            self.sub_path.set(win_path)
            self.log(f"已挂载字幕: {os.path.basename(win_path)}")

    def get_video_info(self, path):
        try:
            ffmpeg = os.path.join(self.bin_path, "ffmpeg.exe")
            cmd = f'"{ffmpeg}" -i "{path}"'
            result = subprocess.run(cmd, capture_output=True, text=True, shell=True, encoding='utf-8', errors='ignore')
            txt = result.stdout + result.stderr

            dur = re.search(r"Duration:\s*([\d:.]+)", txt)
            fps = re.search(r"(\d+(?:\.\d+)?)\s*fps", txt)
            v   = re.search(r"Video:\s*([^,]+)", txt)
            a   = re.search(r"Audio:\s*([^,]+)", txt)

            dur_str = dur.group(1) if dur else "?"
            fps_str = fps.group(1) if fps else "?"
            v_str   = v.group(1).strip() if v else "?"
            a_str   = a.group(1).strip() if a else "?"

            audio_streams = re.findall(r"Stream #(\d+:\d+)(.*?):\s*Audio:\s*([^,\n]+)", txt)
            self.audio_map_dict.clear()
            display_list = []

            if audio_streams:
                for idx, stream in enumerate(audio_streams):
                    map_idx, lang_tags, codec_info = stream[0].strip(), stream[1].strip(), stream[2].strip()
                    display_str = f"轨 {idx + 1}: [{map_idx}] {lang_tags} - {codec_info}"
                    display_list.append(display_str)
                    self.audio_map_dict[display_str] = map_idx

                list2 = [NONE_TRACK_LABEL] + display_list

                def _update_combos():
                    self.audio_combobox1.config(values=display_list)
                    self.audio_combobox1.current(0)
                    self.audio_combobox2.config(values=list2)
                    self.audio_combobox2.current(0)  # 默认仅单音轨，需双音轨时手动选第 2 轨

                self.root.after(0, _update_combos)
            else:
                def _update_empty():
                    self.audio_combobox1.config(values=["未检测到音轨"])
                    self.audio_combobox1.set("未检测到音轨")
                    self.audio_combobox2.config(values=[NONE_TRACK_LABEL])
                    self.audio_combobox2.set(NONE_TRACK_LABEL)

                self.root.after(0, _update_empty)

            if dur_str != "?":
                try:
                    h, m, s = dur_str.split(':')
                    self.video_duration_sec = float(h) * 3600 + float(m) * 60 + float(s)
                except Exception:
                    self.video_duration_sec = 0.0
            else:
                self.video_duration_sec = 0.0

            if dur_str == "?" and fps_str == "?":
                self.set_video_info("读取失败 (非视频格式或文件损坏)", "", "")
            else:
                self.set_video_info(f"{dur_str}  {fps_str}fps", f"V: {v_str}", f"A: {a_str}")

        except Exception as e:
            self.set_video_info(f"读取异常: {str(e)[:20]}", "", "")

    def select_output(self):
        path = filedialog.askdirectory()
        if path:
            self.output_dir.set(os.path.normpath(path))

    def run_simple_cmd(self, cmd):
        startupinfo = subprocess.STARTUPINFO()
        startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
        proc = subprocess.Popen(
            cmd, shell=isinstance(cmd, str), startupinfo=startupinfo,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
        )
        return proc.wait()

    def get_target_fps_info(self):
        """返回 (ffmpeg帧率字符串, 精确浮点帧率, 每帧块数分子num, 分母den, ~10s跳步帧数ΔF, 对应BRR块数ΔB)"""
        mode = self.fps_mode.get()
        if "29.97" in mode:   return ("30000/1001", 30000.0 / 1001.0, 91, 60, 300, 455)  # 10.010s
        elif "23.976" in mode: return ("24000/1001", 24000.0 / 1001.0, 91, 48, 240, 455)  # 10.010s
        elif "14.985" in mode: return ("15000/1001", 15000.0 / 1001.0, 91, 30, 150, 455)  # 10.010s
        elif "11.988" in mode: return ("12000/1001", 12000.0 / 1001.0, 91, 24, 120, 455)  # 10.010s
        elif "25.00" in mode:  return ("25", 25.0, 20, 11, 253, 460)                      # 10.120s
        elif "20.00" in mode:  return ("20", 20.0, 25, 11, 198, 450)                      # 9.900s
        elif "12.50" in mode:  return ("12.5", 12.5, 40, 11, 121, 440)                    # 9.680s
        elif "10.00" in mode:  return ("10", 10.0, 50, 11, 99, 450)                       # 9.900s
        return ("30000/1001", 30000.0 / 1001.0, 91, 60, 300, 455)

    def get_selected_audio_maps(self):
        """返回选中的 0~2 条音轨 map 参数列表"""
        maps = []
        m1 = self.audio_map_dict.get(self.audio_track1_var.get(), None)
        if m1:
            maps.append(m1)
        t2 = self.audio_track2_var.get()
        if t2 and t2 != NONE_TRACK_LABEL:
            m2 = self.audio_map_dict.get(t2, None)
            if m2:
                maps.append(m2)
        return maps

    def count_tga(self, folder):
        try:
            return len([f for f in os.listdir(folder) if f.lower().endswith(".tga")])
        except Exception:
            return 0

    def monitor_progress(self, total, watch_folder):
        self.start_time = time.time()
        self.log("   ⏳ 降色进度: 准备中...", replace=False)

        while not self.stop_monitor:
            now = self.count_tga(watch_folder)
            pct = min(now * 100.0 / total, 100) if total else 0
            used = int(time.time() - self.start_time)
            eta = int(used / (pct / 100)) - used if pct > 5 else 0

            self.set_progress(pct)
            self.update_progress_label(pct, used, max(eta, 0))

            eta_str = f"{max(eta, 0) // 60}分{max(eta, 0) % 60}秒"
            self.log(f"   ⏳ 降色进度: {int(pct)}% (已完成 {now}/{total} 帧，预计剩余 {eta_str})", replace=True)

            time.sleep(1)

    @staticmethod
    def read_brr_padded(f_brr, n_bytes):
        if n_bytes <= 0:
            return b""
        if f_brr is None:
            return b"\x00" * n_bytes
        data = f_brr.read(n_bytes)
        if len(data) < n_bytes:
            data += b"\x00" * (n_bytes - len(data))
        return data

    def encode_audio_brr_task(self, video, is_test, map_params, ffmpeg, brr_encoder, sfc_tmp, result_box):
        """后台并行任务：提取 1~2 条 24kHz 立体声 WAV 并调用 brr_encoder (-b 297 -g)"""
        try:
            if not map_params:
                result_box["ok"] = True
                result_box["brr_paths"] = []
                return

            brr_paths = []
            for t_idx, mp in enumerate(map_params):
                temp_wav = os.path.join(sfc_tmp, f"temp_24k_t{t_idx}.wav")
                temp_brr = os.path.join(sfc_tmp, f"temp_audio_t{t_idx}.brr")

                cmd_wav = [ffmpeg, "-i", video]
                if is_test:
                    cmd_wav += ["-t", "30"]
                cmd_wav += [
                    "-map", mp, "-vn",
                    "-ar", str(BRR_SAMPLE_RATE), "-ac", "2",
                    "-acodec", "pcm_s16le", temp_wav, "-y"
                ]
                rc1 = self.run_simple_cmd(cmd_wav)
                if rc1 != 0 or not os.path.exists(temp_wav):
                    result_box["error"] = f"FFmpeg 提取音轨 {t_idx + 1} 失败"
                    return

                cmd_brr = [brr_encoder, "-b", "297", "-g", temp_wav, temp_brr]
                rc2 = self.run_simple_cmd(cmd_brr)
                if rc2 != 0 or not os.path.exists(temp_brr):
                    result_box["error"] = f"brr_encoder 编码音轨 {t_idx + 1} 失败"
                    return

                if os.path.exists(temp_wav):
                    os.remove(temp_wav)
                brr_paths.append(temp_brr)

            result_box["ok"] = True
            result_box["brr_paths"] = brr_paths
        except Exception as e:
            result_box["error"] = str(e)

    def mux_video_and_brr(self, temp_video_msu, brr_paths, out_msu, exact_fps, num, den, step_frames, step_blocks):
        """单趟流式混流：12B头 (含 TrackCount + StepFrames + StepBytes) + 双轨预充 + 纯整数配额逐帧交错"""
        tick_frame = min(0xFFFF, int(round(120000.0 / exact_fps)))
        track_count = max(1, len(brr_paths))
        step_bytes = step_frames * FRAME_FIXED_BYTES + step_blocks * BRR_BLOCK_BYTES * track_count

        f_brrs = [open(p, "rb") for p in brr_paths] if brr_paths else [None]
        try:
            with open(temp_video_msu, "rb") as f_vid, open(out_msu, "wb") as f_out:
                header = f_vid.read(5)
                if len(header) < 5:
                    raise RuntimeError("临时视频文件头损坏")

                total_frames = header[0] | (header[1] << 8) | (header[2] << 16)

                # 1. 写入 12 字节头: 3B TotalFrames + 2B TickFrame + 1B TrackCount + 2B StepFrames + 4B StepBytes
                f_out.write(header[:3])
                f_out.write(struct.pack("<HBHI", tick_frame, track_count, step_frames, step_bytes))

                # 2. 写入预充音频 (1B 块数 + TrackCount × 2*594B)
                f_out.write(struct.pack("<B", PREROLL_BLOCKS))
                for fb in f_brrs:
                    f_out.write(self.read_brr_padded(fb, PREROLL_BYTES))

                # 3. 逐帧纯整数四舍五入配额混流 (保证任意帧 +ΔF 恒等于 +step_bytes，100% 字节对齐)
                emitted_blocks = 0
                for i in range(total_frames):
                    half1 = f_vid.read(VIDEO_HALF1_BYTES)
                    half2 = f_vid.read(VIDEO_HALF2_BYTES)
                    if len(half1) < VIDEO_HALF1_BYTES or len(half2) < VIDEO_HALF2_BYTES:
                        break

                    target_blocks = ((i + 1) * num + den // 2) // den
                    frame_blocks = max(0, target_blocks - emitted_blocks)
                    emitted_blocks = target_blocks

                    b1 = frame_blocks // 2
                    b2 = frame_blocks - b1

                    f_out.write(half1)
                    f_out.write(struct.pack("<B", b1))
                    if b1 > 0:
                        sz1 = b1 * BRR_BLOCK_BYTES
                        for fb in f_brrs:
                            f_out.write(self.read_brr_padded(fb, sz1))

                    f_out.write(half2)
                    f_out.write(struct.pack("<B", b2))
                    if b2 > 0:
                        sz2 = b2 * BRR_BLOCK_BYTES
                        for fb in f_brrs:
                            f_out.write(self.read_brr_padded(fb, sz2))

            return total_frames, tick_frame, track_count, step_frames, step_bytes
        finally:
            for fb in f_brrs:
                if fb is not None:
                    fb.close()

    def start_thread(self):
        is_test = self.test_mode.get()
        _, target_fps_float, _, _, _, _ = self.get_target_fps_info()
        video = self.video_path.get().strip()
        out_dir = self.output_dir.get().strip()

        if not video or not out_dir:
            messagebox.showwarning("提示", "请先选择视频文件和输出文件夹！")
            return

        brr_encoder = os.path.join(self.bin_path, "brr_encoder.exe")
        if not os.path.exists(brr_encoder):
            messagebox.showerror("缺少工具", f"未在 bin 目录下找到 brr_encoder.exe：\n{brr_encoder}")
            return

        num_tracks = max(1, len(self.get_selected_audio_maps()))

        if not is_test and self.video_duration_sec > 0:
            est_frames = self.video_duration_sec * target_fps_float
            est_size_bytes = est_frames * FRAME_FIXED_BYTES + self.video_duration_sec * 27000 * num_tracks + PREROLL_BYTES * num_tracks + 13
            limit_bytes = (4 * 1024 * 1024 * 1024) - (1024 * 1024)

            if est_size_bytes > limit_bytes:
                est_gb = est_size_bytes / (1024 * 1024 * 1024)
                msg = (f"【容量超限严重警告】\n\n"
                       f"根据计算，生成的 {num_tracks} 音轨单流 MSU 体积将达到 {est_gb:.2f} GB！\n"
                       f"强烈建议降低【帧率模式】或截短视频。\n你确定要强行继续转换吗？")
                if not messagebox.askyesno("物理极限预警", msg, icon='warning'):
                    return

        self.start_btn.config(state=tk.DISABLED)
        self.set_progress(0)
        self.progress_label.config(text="0% | 00:00 / 00:00")
        self.stop_monitor = False
        threading.Thread(target=self.real_convert, daemon=True).start()

    def real_convert(self):
        video = self.video_path.get().strip()
        subtitle = self.sub_path.get().strip()
        out_dir = self.output_dir.get().strip()
        is_test = self.test_mode.get()

        os.makedirs(out_dir, exist_ok=True)

        temp_base = os.path.join(self.base_path, "temp")
        sfc_tmp = os.path.join(temp_base, "sfcbrrtmp")
        img_seq = os.path.join(sfc_tmp, "img_seq")
        img_red = os.path.join(sfc_tmp, "img_seq_c_red")

        os.makedirs(temp_base, exist_ok=True)
        if os.path.exists(sfc_tmp):
            shutil.rmtree(sfc_tmp, ignore_errors=True)
        os.makedirs(img_seq, exist_ok=True)
        os.makedirs(img_red, exist_ok=True)

        ffmpeg      = os.path.join(self.bin_path, "ffmpeg.exe")
        magick_exe  = os.path.join(self.bin_path, "ImageMagick", "magick.exe")
        msu1conv    = os.path.join(self.bin_path, "msu1conv.exe")
        brr_encoder = os.path.join(self.bin_path, "brr_encoder.exe")

        try:
            self.log("=" * 55)
            fps_arg_str, exact_fps, blk_num, blk_den, step_frames, step_blocks = self.get_target_fps_info()
            selected_maps = self.get_selected_audio_maps()
            trk_label = f"{max(1, len(selected_maps))} 音轨"
            self.log(f"开始转换 | 帧率: {exact_fps:.3f} fps | 音频: 24kHz BRR ({trk_label}) | {'测试(30s)' if is_test else '完整'}")
            self.log("=" * 55)

            # ============================
            # 步骤1：拆解与翻转 (含字幕物理洗底与注入)
            # ============================
            self.log("▶ 步骤1: 拆帧为 TGA...")
            cmd_extract = f'"{ffmpeg}" -i "{video}"'
            if is_test:
                cmd_extract += ' -t 30'

            vf_filters = ["scale=224:144"]

            if subtitle and os.path.exists(subtitle):
                _, ext = os.path.splitext(subtitle)
                ext = ext.lower()
                temp_srt_path = os.path.join(sfc_tmp, "temp_encode_sub.srt")

                if ext == '.srt':
                    self.log("   ↳ 侦测到外挂 SRT 字幕")
                    shutil.copy(subtitle, temp_srt_path)
                elif ext in ['.ass', '.vtt']:
                    self.log("   ↳ 侦测到特效字幕，正在交给 FFmpeg 格式降维...")
                    cmd_convert_sub = f'"{ffmpeg}" -i "{subtitle}" "{temp_srt_path}" -y'
                    subprocess.run(cmd_convert_sub, shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    if not os.path.exists(temp_srt_path):
                        shutil.copy(subtitle, temp_srt_path)
                else:
                    shutil.copy(subtitle, temp_srt_path)

                if os.path.exists(temp_srt_path):
                    self.log("   ↳ 正在执行物理级消毒 (精准拔除强制字号与颜色代码)...")
                    with open(temp_srt_path, 'r', encoding='utf-8', errors='ignore') as f:
                        sub_content = f.read()

                    sub_content = re.sub(r'\{\\[^}]*\}', '', sub_content)
                    sub_content = re.sub(r'<\/?(?:font|b|i|u|s)[^>]*>', '', sub_content, flags=re.IGNORECASE)

                    with open(temp_srt_path, 'w', encoding='utf-8') as f:
                        f.write(sub_content)

                safe_sub_path = temp_srt_path.replace('\\', '/').replace(':', '\\:')
                sub_style = "FontName=SimHei,FontSize=21,Outline=2,Shadow=0,MarginV=10"
                vf_filters.append(f"subtitles='{safe_sub_path}':force_style='{sub_style}'")

            vf_filters.append("vflip")
            vf_str = ",".join(vf_filters)

            cmd_extract += f' -vf "{vf_str}" -r {fps_arg_str} -fps_mode cfr -f image2 -vcodec targa -rle 0 "{img_seq}\\%08d.tga" -y'
            self.run_simple_cmd(cmd_extract)

            total = self.count_tga(img_seq)
            self.log(f"提取总帧数: {total}")
            if total == 0:
                self.log("❌ 拆帧失败。")
                return

            # ============================
            # 步骤2：ImageMagick 降色 + 后台并行 24kHz BRR 音频编码
            # ============================
            audio_result = {"ok": False, "brr_paths": [], "error": ""}

            audio_thread = threading.Thread(
                target=self.encode_audio_brr_task,
                args=(video, is_test, selected_maps, ffmpeg, brr_encoder, sfc_tmp, audio_result),
                daemon=True
            )
            audio_thread.start()
            self.log(f"▶ 步骤2: 256色转换 + 后台并行编码 {trk_label} 24kHz BRR (-b 297 -g)...")

            algo_name = self.dither_algo.get()
            if "无抖动" in algo_name:
                algo_args_str = "+dither -colors 256"
            elif "Riemersma" in algo_name and "LAB" not in algo_name:
                algo_args_str = "-colors 256 -dither Riemersma"
            elif "LAB" in algo_name:
                algo_args_str = "-colorspace LAB -colors 256 -colorspace sRGB -dither Riemersma"
            else:
                algo_args_str = "-colors 256 -dither FloydSteinberg"

            algo_args_str += " -depth 8 -define tga:image-depth=8"

            mon = threading.Thread(target=self.monitor_progress, args=(total, img_red), daemon=True)
            mon.start()

            thread_limit = "-limit thread 1 " if self.thread_mode.get() == "单线程" else ""
            cmd_mogrify = f'"{magick_exe}" mogrify {thread_limit}-path "{img_red}" {algo_args_str} -type Palette -compress None *.tga'

            try:
                startupinfo = subprocess.STARTUPINFO()
                startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
                result = subprocess.run(
                    cmd_mogrify, shell=True, cwd=img_seq, startupinfo=startupinfo,
                    capture_output=True, text=True, encoding='utf-8', errors='ignore'
                )
                if result.returncode != 0 and result.stderr.strip():
                    self.log(f"⚠️ Mogrify 提示: {result.stderr.strip()[:200]}")
            except Exception as e:
                self.log(f"❌ Mogrify 运行异常: {str(e)}")

            self.stop_monitor = True
            mon.join(timeout=2)

            self.set_progress(100)
            self.update_progress_label(100, int(time.time() - self.start_time), 0)

            total_red = self.count_tga(img_red)
            if total_red == 0:
                self.log("❌ 256色转换失败。")
                return

            # ============================
            # 步骤3：生成临时纯视频流 + 等待并行音频收尾
            # ============================
            self.log("▶ 步骤3: 打包临时视频流...")
            msu_exe_target = os.path.join(img_red, "msu1conv.exe")
            shutil.copy(msu1conv, msu_exe_target)
            startupinfo = subprocess.STARTUPINFO()
            startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
            subprocess.run(
                [msu_exe_target, "-f", f"{exact_fps:.6f}"],
                cwd=img_red, startupinfo=startupinfo,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
            )

            temp_video_msu = os.path.join(img_red, "out.msu")
            if not os.path.exists(temp_video_msu):
                self.log("❌ msu1conv 打包视频流失败。")
                return

            audio_thread.join()
            if not audio_result["ok"]:
                self.log(f"❌ 音频 BRR 编码失败: {audio_result['error']}")
                return

            brr_paths = audio_result["brr_paths"]
            if brr_paths:
                total_kb = sum(os.path.getsize(p) for p in brr_paths) / 1024.0
                self.log(f"   ↳ {len(brr_paths)} 条 24kHz BRR 音轨就绪 (共 {total_kb:.1f} KB)")
            else:
                self.log("   ↳ 视频无音轨，将自动填充静音 BRR")

            # ============================
            # 步骤4：单趟流式混流 -> 最终 out.msu
            # ============================
            self.log("▶ 步骤4: 单趟流式混流 (12B头 + 双音轨 + 定长Seek对齐)...")
            out_msu = os.path.join(out_dir, "out.msu")
            mux_frames, tick_frame, trk_cnt, sf, sb = self.mux_video_and_brr(
                temp_video_msu, brr_paths, out_msu, exact_fps, blk_num, blk_den, step_frames, step_blocks
            )
            out_mb = os.path.getsize(out_msu) / (1024 * 1024)
            self.log(f"✅ out.msu 生成成功 | {mux_frames} 帧 | Tick={tick_frame} | {trk_cnt} 轨 | Seek={sf}帧({sb}B) | {out_mb:.2f} MB")

            # ============================
            # 收尾工作
            # ============================
            sfc_path = os.path.join(self.bin_path, "msu1video_brr.sfc")
            if os.path.exists(sfc_path):
                shutil.copy(sfc_path, os.path.join(out_dir, "out.sfc"))

            self.log("=" * 55)
            self.log("🎉 全部转换完成！(Start 暂停 | Select 切音轨 | L/R 快退/快进 ~10s)")
            os.startfile(out_dir)
            messagebox.showinfo("完成", f"24kHz BRR 单流 ({trk_cnt} 音轨 + 快进快退) 转换完成！")

        except Exception as e:
            self.log(f"❌ 运行异常: {str(e)}")
        finally:
            self.stop_monitor = True
            shutil.rmtree(sfc_tmp, ignore_errors=True)
            self.log("✅ 内部隔离室清理完毕！程序已就绪。")
            self.root.after(0, lambda: self.start_btn.config(state=tk.NORMAL))


if __name__ == "__main__":
    root = tk.Tk()
    app = MSU1Converter(root)
    root.mainloop()