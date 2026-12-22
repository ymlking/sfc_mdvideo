#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# 编译命令: pyinstaller --noconsole --onefile --name "SNES MSU1视频转换器" "SNES MSU1视频转换器.py"

import os
import sys
import subprocess
import shutil
import tkinter as tk
from tkinter import ttk, filedialog, messagebox
import threading
import time
import concurrent.futures
import math
import re

class MSU1Converter:
    def __init__(self, root):
        self.root = root
        self.root.title("SNES MSU1视频转换器（清流之风大佬出品）")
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
        ttk.Label(root, text="帧率模式 (全能适配):").place(x=20, y=130)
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
        # 3. 右侧视频信息与音轨选择
        # --------------------------
        ttk.Label(root, text="视频信息:").place(x=400, y=130)
        self.info_line1 = ttk.Label(root, text="—", width=40, anchor="w", relief="sunken", padding=(4,1))
        self.info_line1.place(x=460, y=130)

        self.info_line2 = ttk.Label(root, text="—", width=40, anchor="w", relief="sunken", padding=(4,1))
        self.info_line2.place(x=460, y=165)

        self.info_line3 = ttk.Label(root, text="—", width=40, anchor="w", relief="sunken", padding=(4,1))
        self.info_line3.place(x=460, y=200)

        ttk.Label(root, text="选择音轨:").place(x=400, y=240)
        self.audio_track_var = tk.StringVar()
        self.audio_combobox = ttk.Combobox(root, textvariable=self.audio_track_var, state="readonly", width=38)
        self.audio_combobox.place(x=460, y=240)
        self.audio_combobox.set("等待载入视频...")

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
        used_str = f"{used//60:02d}:{used%60:02d}"
        eta_str = f"{eta//60:02d}:{eta%60:02d}"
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
        if not path: return
        
        win_path = os.path.normpath(path)
        self.video_path.set(win_path)
        
        self.set_video_info("读取中...", "", "")
        threading.Thread(target=self.get_video_info, args=(win_path,)).start()
        
        self.output_dir.set(os.path.normpath(os.path.splitext(win_path)[0] + "_msu1"))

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
                
                self.root.after(0, lambda: self.audio_combobox.config(values=display_list))
                self.root.after(0, lambda: self.audio_combobox.current(0))
            else:
                self.root.after(0, lambda: self.audio_combobox.config(values=["未检测到音轨"]))
                self.root.after(0, lambda: self.audio_combobox.set("未检测到音轨"))

            if dur_str != "?":
                try:
                    h, m, s = dur_str.split(':')
                    self.video_duration_sec = float(h)*3600 + float(m)*60 + float(s)
                except:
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
        if path: self.output_dir.set(os.path.normpath(path))

    def run_simple_cmd(self, cmd):
        try:
            startupinfo = subprocess.STARTUPINFO()
            startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
            subprocess.Popen(cmd, shell=True, startupinfo=startupinfo,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).wait()
        except: pass

    def get_target_fps_str(self):
        mode = self.fps_mode.get()
        if "29.97" in mode: return "29.968353"
        elif "23.976" in mode: return "23.974682"
        elif "14.985" in mode: return "14.984176"
        elif "11.988" in mode: return "11.987341"
        elif "25.00" in mode: return "25.003489"
        elif "20.00" in mode: return "20.002791"
        elif "12.50" in mode: return "12.501744"
        elif "10.00" in mode: return "10.001395"
        return "29.968353"

    def count_tga(self, folder):
        try: return len([f for f in os.listdir(folder) if f.lower().endswith(".tga")])
        except: return 0

    def monitor_progress(self, total, watch_folder):
        self.start_time = time.time()
        self.log("   ⏳ 降色进度: 准备中...", replace=False)
        
        while not self.stop_monitor:
            now = self.count_tga(watch_folder)
            pct = min(now * 100.0 / total, 100) if total else 0
            used = int(time.time() - self.start_time)
            eta = int(used / (pct/100)) - used if pct > 5 else 0
            
            self.set_progress(pct)
            self.update_progress_label(pct, used, max(eta, 0))

            eta_str = f"{max(eta, 0)//60}分{max(eta, 0)%60}秒"
            self.log(f"   ⏳ 降色进度: {int(pct)}% (已完成 {now}/{total} 帧，预计剩余 {eta_str})", replace=True)

            time.sleep(1)

    def start_thread(self):
        is_test = self.test_mode.get()
        target_fps_float = float(self.get_target_fps_str())
        video = self.video_path.get().strip()
        out_dir = self.output_dir.get().strip()

        if not video or not out_dir:
            messagebox.showwarning("提示", "请先选择视频文件和输出文件夹！")
            return

        if not is_test and self.video_duration_sec > 0:
            est_frames = self.video_duration_sec * target_fps_float
            est_size_bytes = est_frames * 33024 + 5
            limit_bytes = (4 * 1024 * 1024 * 1024) - (1024 * 1024) 
            
            if est_size_bytes > limit_bytes:
                est_gb = est_size_bytes / (1024 * 1024 * 1024)
                msg = (f"【容量超限严重警告】\n\n"
                       f"根据计算，生成的 MSU 视频体积将达到 {est_gb:.2f} GB！\n"
                       f"强烈建议降低【帧率模式】或截短视频。\n你确定要强行继续转换吗？")
                if not messagebox.askyesno("物理极限预警", msg, icon='warning'):
                    return 

        self.start_btn.config(state=tk.DISABLED)
        self.set_progress(0)
        self.progress_label.config(text="0% | 00:00 / 00:00")
        self.stop_monitor = False
        threading.Thread(target=self.real_convert).start()

    def real_convert(self):
        video = self.video_path.get().strip()
        subtitle = self.sub_path.get().strip()  
        out_dir = self.output_dir.get().strip()
        is_test = self.test_mode.get()
        
        os.makedirs(out_dir, exist_ok=True)
        
        # 建立隐形垃圾桶 temp，以及它里面的专属隔离室 sfctmp
        temp_base = os.path.join(self.base_path, "temp")
        sfc_tmp = os.path.join(temp_base, "sfctmp")
        img_seq = os.path.join(sfc_tmp, "img_seq")
        img_red = os.path.join(sfc_tmp, "img_seq_c_red")

        os.makedirs(temp_base, exist_ok=True)
        if os.path.exists(sfc_tmp):
            shutil.rmtree(sfc_tmp, ignore_errors=True)
        os.makedirs(img_seq, exist_ok=True)
        os.makedirs(img_red, exist_ok=True)

        ffmpeg     = os.path.join(self.bin_path, "ffmpeg.exe")
        magick_exe = os.path.join(self.bin_path, "ImageMagick", "magick.exe")
        msu1conv   = os.path.join(self.bin_path, "msu1conv.exe")

        temp_srt_path = "" 

        try:
            self.log("="*50)
            target_fps_str = self.get_target_fps_str()
            self.log(f"开始转换 | 帧率: {target_fps_str} fps | {'测试(30s)' if is_test else '完整'}")
            self.log("="*50)

            # ============================
            # 步骤1：拆解与翻转 (含字幕物理洗底与注入)
            # ============================
            self.log(f"▶ 步骤1: 拆帧为TGA (晶振匹配)...")
            cmd_extract = f'"{ffmpeg}" -i "{video}"'
            if is_test: cmd_extract += ' -t 30' 

            vf_filters = []
            vf_filters.append("scale=224:144")

            if subtitle and os.path.exists(subtitle):
                _, ext = os.path.splitext(subtitle)
                ext = ext.lower()
                # 将字幕也存入隔离室
                temp_srt_path = os.path.join(sfc_tmp, "temp_encode_sub.srt")
                
                if ext == '.srt':
                    self.log(f"   ↳ 侦测到外挂 SRT 字幕")
                    shutil.copy(subtitle, temp_srt_path)
                elif ext in ['.ass', '.vtt']:
                    self.log(f"   ↳ 侦测到特效字幕，正在交给 FFmpeg 格式降维...")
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

            cmd_extract += f' -vf "{vf_str}" -r {target_fps_str} -fps_mode cfr -f image2 -vcodec targa -rle 0 "{img_seq}\\%08d.tga" -y'
            self.run_simple_cmd(cmd_extract)

            total = self.count_tga(img_seq)
            self.log(f"提取总帧数: {total}")
            if total == 0:
                self.log("❌ 拆帧失败。")
                self.start_btn.config(state=tk.NORMAL)
                return

            # ============================
            # 步骤2：ImageMagick 降色 
            # ============================
            algo_name = self.dither_algo.get()
            self.log(f"▶ 步骤2: 256色转换 [{algo_name}] ({self.thread_mode.get()})...")
            
            if "无抖动" in algo_name:
                algo_args_str = "+dither -colors 256"
            elif "Riemersma" in algo_name and "LAB" not in algo_name:
                algo_args_str = "-colors 256 -dither Riemersma"
            elif "LAB" in algo_name:
                algo_args_str = "-colorspace LAB -colors 256 -colorspace sRGB -dither Riemersma"
            else:
                algo_args_str = "-colors 256 -dither FloydSteinberg"

            algo_args_str += " -depth 8 -define tga:image-depth=8"

            mon = threading.Thread(target=self.monitor_progress, args=(total, img_red))
            mon.daemon = True
            mon.start()

            thread_limit = "-limit thread 1 " if self.thread_mode.get() == "单线程" else ""
            
            cmd_mogrify = f'"{magick_exe}" mogrify {thread_limit}-path "{img_red}" {algo_args_str} -type Palette -compress None *.tga'
            
            try:
                startupinfo = subprocess.STARTUPINFO()
                startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
                result = subprocess.run(cmd_mogrify, shell=True, cwd=img_seq, startupinfo=startupinfo, capture_output=True, text=True, encoding='utf-8', errors='ignore')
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
                self.start_btn.config(state=tk.NORMAL)
                return

            # ============================
            # 步骤3：视频打包
            # ============================
            self.log(f"▶ 步骤3: 正在打包 MSU...")
            msu_exe_target = os.path.join(img_red, "msu1conv.exe")
            shutil.copy(msu1conv, msu_exe_target)
            startupinfo = subprocess.STARTUPINFO()
            startupinfo.dwFlags |= subprocess.STARTF_USESHOWWINDOW
            subprocess.run([msu_exe_target, "-f", target_fps_str], cwd=img_red, startupinfo=startupinfo, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

            msu_out = os.path.join(out_dir, "out.msu")
            if os.path.exists(os.path.join(img_red, "out.msu")):
                if os.path.exists(msu_out): os.remove(msu_out)
                shutil.move(os.path.join(img_red, "out.msu"), msu_out)
                self.log(f"✅ MSU视频生成成功")

            # ============================
            # 步骤4：音频提取打包
            # ============================
            self.log("▶ 步骤4: 音频提取打包...")
            temp_raw_pcm = os.path.join(out_dir, "temp_raw.pcm")
            pcm_file = os.path.join(out_dir, "out-0.pcm")

            selected_display = self.audio_track_var.get()
            map_param = self.audio_map_dict.get(selected_display, "0:a:0")
            cmd_audio = f'"{ffmpeg}" -i "{video}"'
            if is_test: cmd_audio += ' -t 30'
            cmd_audio += f' -map {map_param} -vn -f s16le -ar 44100 -ac 2 "{temp_raw_pcm}" -y'
            self.run_simple_cmd(cmd_audio)

            with open(pcm_file, 'wb') as f_final_audio:
                f_final_audio.write(b'MSU1\x00\x00\x00\x00')
                if os.path.exists(temp_raw_pcm):
                    with open(temp_raw_pcm, 'rb') as f_raw_audio:
                        shutil.copyfileobj(f_raw_audio, f_final_audio)
                    os.remove(temp_raw_pcm)

            # 生成 998 号轨 (0.25s) 与 999 号轨 (0.75s) 静音校准轨
            with open(os.path.join(out_dir, "out-998.pcm"), 'wb') as f_cal:
                f_cal.write(b'MSU1\x00\x00\x00\x00' + bytes(11025 * 4))
            with open(os.path.join(out_dir, "out-999.pcm"), 'wb') as f_cal:
                f_cal.write(b'MSU1\x00\x00\x00\x00' + bytes(33075 * 4))

            # ============================
            # 收尾工作
            # ============================
            sfc_file = "msu1video.sfc" 
            sfc_path = os.path.join(self.bin_path, sfc_file)
            if os.path.exists(sfc_path):
                shutil.copy(sfc_path, os.path.join(out_dir, "out.sfc"))

            self.log("="*50)
            self.log("🎉 全部转换完成！")
            os.startfile(out_dir)
            messagebox.showinfo("完成", "MSU1全能视频转换完成！")

        except Exception as e:
            self.log(f"❌ 运行异常: {str(e)}")
        finally:
            self.stop_monitor = True
            # 退出时，只清理 sfctmp，绝对不动外层的 temp
            shutil.rmtree(sfc_tmp, ignore_errors=True)
            self.log("✅ 内部隔离室清理完毕！程序已就绪。") 
            self.start_btn.config(state=tk.NORMAL)

if __name__ == "__main__":
    root = tk.Tk()
    app = MSU1Converter(root)
    root.mainloop()