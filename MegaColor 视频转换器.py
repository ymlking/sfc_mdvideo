#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# 编译命令: pyinstaller --noconsole --onefile --name "MegaColor 视频转换器" "MegaColor 视频转换器.py"

import os
import sys
import struct
import subprocess
import shutil
import threading
import concurrent.futures
import tkinter as tk
from tkinter import filedialog, messagebox, ttk
from tkinter.scrolledtext import ScrolledText
import numpy as np
from PIL import Image
import re
import time

# ==========================================
# 硬件与格式常量
# ==========================================
WIDTH, HEIGHT = 288, 192
FPS = 30
FRAME_SIZE = 46328
PAD_SIZE = 512
PAL_SIZE = 12288
TILE_HALF = 13824
AUDIO_SIZE = 5880

TILE_H, TILE_W = 8, 8
ZONE_W, ZONES = 72, 4
TILE_ROWS = HEIGHT // TILE_H

# ==========================================
# 算法引擎配置表
# ==========================================
ALGORITHMS = {
    "MD 官方算法 (原生复刻)": {
        "desc": "参照原版代码实现：瞎眼棋盘格 + 无Gamma补偿 (会有死黑暗部)",
        "im_args": None, 
        "hqdn3d": False
    },
    "Bayer_8x8 (推荐)": {
        "desc": "推荐！复古大网格，动态绝对稳定，色彩过渡优秀",
        "im_args": ["-gamma", "1.2", "-contrast", "-ordered-dither", "o8x8,8"],
        "hqdn3d": False
    },
    "Bayer_4x4 (紧凑)": {
        "desc": "较小网格，纱窗感减弱，但在平滑渐变区会有轻微断层",
        "im_args": ["-gamma", "1.2", "-contrast", "-ordered-dither", "o4x4,8"],
        "hqdn3d": False
    },
    "Error_Diff (误差扩散)": {
        "desc": "截图绝美，最强色彩过渡。缺点：视频播放时噪点会闪烁",
        "im_args": ["-gamma", "1.2", "-contrast", "-dither", "FloydSteinberg", "-posterize", "8"],
        "hqdn3d": False
    },
    "F_Ultimate_Floyd (终极版)": {
        "desc": "加入硬件级时域降噪 (提取耗时较长)，极大减轻扩散噪点的闪烁感！",
        "im_args": ["-gamma", "1.2", "-contrast", "-dither", "FloydSteinberg", "-posterize", "8"],
        "hqdn3d": True
    },
    "无抖动硬切 (动漫推荐)": {
        "desc": "动漫/平涂素材救星！绝对干净无麻点，但渐变色会有等高线断层",
        "im_args": ["-gamma", "1.2", "-contrast", "+dither", "-posterize", "8"],
        "hqdn3d": False
    }
}

# ==========================================
# 路径复用配置 (沙盒化) - 修复 PyInstaller 路径问题
# ==========================================
if getattr(sys, 'frozen', False):
    # 如果是用 PyInstaller 打包的 EXE，获取 EXE 所在的真实目录
    BASE_DIR = os.path.dirname(sys.executable)
else:
    # 如果是直接运行的 Python 源码，获取源码所在目录
    BASE_DIR = os.path.dirname(os.path.abspath(__file__))

BIN_DIR = os.path.join(BASE_DIR, "bin")

TEMP_BASE = os.path.join(BASE_DIR, "temp")
TMP_DIR = os.path.join(TEMP_BASE, "mdtmp")

FFMPEG_EXE = os.path.join(BIN_DIR, "ffmpeg.exe")
MAGICK_EXE = os.path.join(BIN_DIR, "ImageMagick", "magick.exe")

if not os.path.exists(FFMPEG_EXE): FFMPEG_EXE = "ffmpeg"
if not os.path.exists(MAGICK_EXE): MAGICK_EXE = "magick"

def get_subp_kwargs(hide_output=True):
    kwargs = {}
    if hide_output:
        kwargs["stdout"] = subprocess.DEVNULL
        kwargs["stderr"] = subprocess.DEVNULL
    if os.name == 'nt':
        kwargs["creationflags"] = subprocess.CREATE_NO_WINDOW
    return kwargs

Y_INDICES, X_INDICES = np.indices((HEIGHT, WIDTH))
CHECKERBOARD_MASK = ((X_INDICES ^ Y_INDICES) & 1) == 0

# ==========================================
# 核心封包与图像处理算法 (完美对齐 TS 物理时序)
# ==========================================
def rgb_to_md(r, g, b):
    return (((b >> 5) & 7) << 9) | (((g >> 5) & 7) << 5) | (((r >> 5) & 7) << 1)

def extract_palette(zone_rgb):
    """【改动1】：只提取最高质量的15个颜色，坚决不用它的索引！"""
    img = Image.fromarray(zone_rgb)
    q_img = img.quantize(colors=15, method=Image.MEDIANCUT)
    pal_rgb = q_img.getpalette()
    
    if not pal_rgb: pal_rgb = []
    pal_rgb = pal_rgb[:45] + [0] * max(0, 45 - len(pal_rgb[:45]))
    
    md_pal = [0] * 16
    for i in range(15):
        r, g, b = pal_rgb[i*3], pal_rgb[i*3+1], pal_rgb[i*3+2]
        md_pal[i+1] = rgb_to_md(r, g, b)
    return md_pal

def fill_empty_slots(target_pal, source_pal):
    si = 1
    for i in range(1, 16):
        if target_pal[i] != 0: continue
        while si < 16 and source_pal[si] == 0: si += 1
        if si >= 16: break
        target_pal[i] = source_pal[si]
        si += 1

def pack_mcv_frame(img_path, audio_bytes, is_official=False):
    frame = bytearray(FRAME_SIZE)
    img_array = np.array(Image.open(img_path).convert("RGB"))
    
    if is_official:
        img_int16 = img_array.astype(np.int16)
        img_int16[CHECKERBOARD_MASK] += 16
        img_array = np.clip(img_int16, 0, 255).astype(np.uint8)
    
    # ----------------------------------------------------
    # 第一步 (Pass 1)：计算所有的调色板
    # ----------------------------------------------------
    tile_row_pals = [[None]*ZONES for _ in range(TILE_ROWS)]
    
    for tr in range(TILE_ROWS):
        y_start = tr * TILE_H
        for zone in range(ZONES):
            x_start = zone * ZONE_W
            zone_rgb = img_array[y_start:y_start+TILE_H, x_start:x_start+ZONE_W, :]
            tile_row_pals[tr][zone] = extract_palette(zone_rgb)
            
        fill_empty_slots(tile_row_pals[tr][3], tile_row_pals[tr][2])
        fill_empty_slots(tile_row_pals[tr][1], tile_row_pals[tr][0])

    # ----------------------------------------------------
    # 第二步 (Pass 2)：硬件级物理时序像素映射 (完全 1:1 移植 TS 逻辑)
    # ----------------------------------------------------
    indices_map = np.zeros((HEIGHT, WIDTH), dtype=np.uint8)
    img_3bit = (img_array // 32).astype(np.int32) # 提前转为 3bit 空间用于极速距离计算
    
    def expand_pal(md_pal):
        arr = np.zeros((16, 3), dtype=np.int32)
        for i, c in enumerate(md_pal):
            arr[i, 0] = (c >> 1) & 7
            arr[i, 1] = (c >> 5) & 7
            arr[i, 2] = (c >> 9) & 7
        return arr
        
    expanded_pals = [[expand_pal(tile_row_pals[tr][z]) for z in range(ZONES)] for tr in range(TILE_ROWS)]
    
    for y in range(HEIGHT):
        tr = y // TILE_H
        is_preload = (y % TILE_H == TILE_H - 1)
        next_tr = (tr + 1) if tr < TILE_ROWS - 1 else 0
        
        for zone in range(ZONES):
            x_start = zone * ZONE_W
            
            # 【核心秘密】：DMA 提前换弹匣时序！
            # 如果是每8行的最后一行，且在左半边屏幕，必须强制使用下一行的调色板进行像素匹配！
            if is_preload and zone < 2:
                active_pal = expanded_pals[next_tr][zone]
                raw_pal = tile_row_pals[next_tr][zone]
            else:
                active_pal = expanded_pals[tr][zone]
                raw_pal = tile_row_pals[tr][zone]
                
            # Numpy 矩阵向量化极速距离计算 (替代 Nearest 循环)
            pixels = img_3bit[y, x_start:x_start+ZONE_W]
            diff = pixels[:, np.newaxis, :] - active_pal[np.newaxis, :, :]
            dist = np.sum(diff**2, axis=2)
            
            # 过滤掉空的调色板插槽
            valid_mask = np.ones(16, dtype=bool)
            for i in range(1, 16):
                if raw_pal[i] == 0:
                    valid_mask[i] = False
            dist[:, ~valid_mask] = 9999999
            
            best_indices = np.argmin(dist, axis=1)
            indices_map[y, x_start:x_start+ZONE_W] = best_indices

    # ----------------------------------------------------
    # 第三步：编码调色板到二进制 (交错写入)
    # ----------------------------------------------------
    pos = PAD_SIZE
    for y in range(HEIGHT):
        tr = y // TILE_H
        if y % 2 == 0:
            p = tile_row_pals[tr]
            for i in range(1, 16): struct.pack_into(">H", frame, pos, p[2][i]); pos+=2
            for i in range(0, 16): struct.pack_into(">H", frame, pos, p[3][i]); pos+=2
            struct.pack_into(">H", frame, pos, p[0][0]); pos+=2
        else:
            is_preload = (y % TILE_H == TILE_H - 1)
            next_tr = (tr + 1) if tr < TILE_ROWS - 1 else 0
            p = tile_row_pals[next_tr] if is_preload else tile_row_pals[tr]
            for i in range(1, 16): struct.pack_into(">H", frame, pos, p[0][i]); pos+=2
            for i in range(0, 16): struct.pack_into(">H", frame, pos, p[1][i]); pos+=2
            struct.pack_into(">H", frame, pos, p[2][0]); pos+=2

    # ----------------------------------------------------
    # 第四步：编码图块数据到二进制
    # ----------------------------------------------------
    for half in range(2):
        base_off = PAD_SIZE + PAL_SIZE + half * TILE_HALF
        start_row = half * 12
        for ty in range(12):
            for tx in range(WIDTH // TILE_W):
                tile_off = base_off + (ty * 36 + tx) * 32
                for row in range(TILE_H):
                    sy = (start_row + ty) * TILE_H + row
                    row_off = tile_off + row * 4
                    for p_idx in range(4):
                        x0 = tx * TILE_W + p_idx * 2
                        i0, i1 = indices_map[sy, x0], indices_map[sy, x0 + 1]
                        frame[row_off + p_idx] = (i0 << 4) | i1

    if audio_bytes:
        audio_off = PAD_SIZE + PAL_SIZE + TILE_HALF * 2
        length = min(len(audio_bytes), AUDIO_SIZE)
        frame[audio_off : audio_off+length] = audio_bytes[:length]

    return frame

def escape_sub_path(path):
    path = path.replace('\\', '/')
    path = path.replace(':', '\\:')
    path = path.replace("'", "\\'")
    return path

# ==========================================
# GUI 应用程序
# ==========================================
class MegaColorStudio(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("MegaColor Studio - MD 视频转换器 (算法终极版)")
        self.geometry("650x520") 
        self.resizable(False, False)
        
        self.video_path = tk.StringVar()
        self.sub_path = tk.StringVar()
        self.output_dir = tk.StringVar()
        self.algo_var = tk.StringVar(value=list(ALGORITHMS.keys())[1]) 
        self.audio_var = tk.StringVar(value="默认音轨")
        self.thread_mode = tk.StringVar(value="多线程加速")
        self.test_mode = tk.BooleanVar(value=False)
        
        self.audio_map_dict = {}
        self.is_converting = False
        self.video_duration_sec = 0.0
        self.monitor_active = False
        
        self.create_widgets()
        self.check_dependencies()

    def check_dependencies(self):
        if not os.path.exists(FFMPEG_EXE) or FFMPEG_EXE == "ffmpeg":
            messagebox.showwarning("警告", f"未在 {BIN_DIR} 中找到 ffmpeg.exe！将尝试使用环境变量。")
        if not os.path.exists(MAGICK_EXE) or MAGICK_EXE == "magick":
            messagebox.showwarning("警告", f"未找到 magick.exe，高级滤镜将失效！请确认路径:\n{MAGICK_EXE}")

    def create_widgets(self):
        main_frame = tk.Frame(self)
        main_frame.pack(fill=tk.BOTH, expand=True, padx=15, pady=15)

        lf_files = tk.LabelFrame(main_frame, text="文件设置", padx=10, pady=10)
        lf_files.pack(fill=tk.X, pady=5)

        tk.Label(lf_files, text="输入视频:").grid(row=0, column=0, sticky=tk.W)
        tk.Entry(lf_files, textvariable=self.video_path, width=50).grid(row=0, column=1, padx=5, pady=2)
        tk.Button(lf_files, text="浏览", command=self.browse_video).grid(row=0, column=2)

        tk.Label(lf_files, text="烧录字幕:").grid(row=1, column=0, sticky=tk.W)
        tk.Entry(lf_files, textvariable=self.sub_path, width=50).grid(row=1, column=1, padx=5, pady=2)
        tk.Button(lf_files, text="浏览", command=self.browse_sub).grid(row=1, column=2)

        tk.Label(lf_files, text="输出目录:").grid(row=2, column=0, sticky=tk.W)
        tk.Entry(lf_files, textvariable=self.output_dir, width=50).grid(row=2, column=1, padx=5, pady=2)
        tk.Button(lf_files, text="浏览", command=self.browse_outdir).grid(row=2, column=2)

        lf_params = tk.LabelFrame(main_frame, text="引擎与参数", padx=10, pady=10)
        lf_params.pack(fill=tk.X, pady=5)

        tk.Label(lf_params, text="画质引擎:").grid(row=0, column=0, sticky=tk.W, pady=2)
        self.cb_algo = ttk.Combobox(lf_params, textvariable=self.algo_var, values=list(ALGORITHMS.keys()), state="readonly", width=25)
        self.cb_algo.grid(row=0, column=1, sticky=tk.W, padx=5)
        self.cb_algo.bind("<<ComboboxSelected>>", self.update_algo_hint)
        
        self.lbl_algo_hint = tk.Label(lf_params, text=ALGORITHMS[self.algo_var.get()]["desc"], fg="#0066cc", font=("Arial", 9, "italic"))
        self.lbl_algo_hint.grid(row=0, column=2, sticky=tk.W, padx=5)

        tk.Label(lf_params, text="选择音轨:").grid(row=1, column=0, sticky=tk.W, pady=5)
        self.cb_audio = ttk.Combobox(lf_params, textvariable=self.audio_var, state="readonly", width=40)
        self.cb_audio.grid(row=1, column=1, columnspan=2, sticky=tk.W, padx=5)

        frame_opts = tk.Frame(lf_params)
        frame_opts.grid(row=2, column=0, columnspan=3, sticky=tk.W, pady=5)
        
        tk.Label(frame_opts, text="处理模式:").pack(side=tk.LEFT)
        ttk.Combobox(frame_opts, textvariable=self.thread_mode, values=["多线程加速", "单线程(防卡)"], state="readonly", width=12).pack(side=tk.LEFT, padx=5)
        tk.Checkbutton(frame_opts, text="30秒测试模式 (仅转换前30秒)", variable=self.test_mode).pack(side=tk.LEFT, padx=15)

        self.btn_convert = tk.Button(main_frame, text="开 始 转 换 .MCV", bg="#4CAF50", fg="white", font=("Arial", 12, "bold"), height=2, command=self.start_conversion)
        self.btn_convert.pack(fill=tk.X, pady=10)

        self.log_text = ScrolledText(main_frame, state=tk.DISABLED, bg="#1e1e1e", fg="#00ff00", font=("Consolas", 10), height=10)
        self.log_text.pack(fill=tk.BOTH, expand=True, pady=5)

    def update_algo_hint(self, event=None):
        desc = ALGORITHMS[self.algo_var.get()]["desc"]
        self.lbl_algo_hint.config(text=desc)

    def log(self, msg, replace=False):
        def _do():
            self.log_text.config(state=tk.NORMAL)
            if replace:
                lines = int(self.log_text.index('end-1c').split('.')[0])
                if lines > 1:
                    self.log_text.delete("end-2l", "end-1l")
            self.log_text.insert(tk.END, msg + "\n")
            self.log_text.see(tk.END)
            self.log_text.config(state=tk.DISABLED)
        self.after(0, _do)

    def browse_video(self):
        file = filedialog.askopenfilename(
            filetypes=[
                ("常用视频文件", "*.mp4 *.mkv *.avi *.flv *.mov *.ts *.rmvb *.mpg"), 
                ("所有文件", "*.*")
            ]
        )
        if file:
            self.video_path.set(file)
            self.output_dir.set(os.path.dirname(file))
            threading.Thread(target=self.probe_audio, args=(file,), daemon=True).start()

    def browse_sub(self):
        file = filedialog.askopenfilename(filetypes=[("字幕文件", "*.srt *.ass")])
        if file: self.sub_path.set(file)

    def browse_outdir(self):
        d = filedialog.askdirectory()
        if d: self.output_dir.set(d)

    def probe_audio(self, vid_path):
        self.after(0, lambda: self.cb_audio.set("正在扫描音轨..."))
        try:
            cmd = f'"{FFMPEG_EXE}" -i "{vid_path}"'
            result = subprocess.run(cmd, capture_output=True, text=True, shell=True, encoding='utf-8', errors='ignore', **get_subp_kwargs())
            txt = result.stdout + result.stderr

            dur = re.search(r"Duration:\s*([\d:.]+)", txt)
            if dur:
                try:
                    h, m, s = dur.group(1).split(':')
                    self.video_duration_sec = float(h)*3600 + float(m)*60 + float(s)
                except:
                    self.video_duration_sec = 0.0

            audio_streams = re.findall(r"Stream #(\d+:\d+)(.*?):\s*Audio:\s*([^,\n]+)", txt)
            self.audio_map_dict.clear()
            cb_values = []

            if audio_streams:
                for idx, stream in enumerate(audio_streams):
                    map_idx, lang_tags, codec_info = stream[0].strip(), stream[1].strip(), stream[2].strip()
                    disp = f"轨 {idx + 1}: [{map_idx}] {lang_tags} - {codec_info}"
                    cb_values.append(disp)
                    self.audio_map_dict[disp] = map_idx
                
                self.after(0, lambda: self.cb_audio.config(values=cb_values))
                self.after(0, lambda: self.cb_audio.current(0))
            else:
                self.after(0, lambda: self.cb_audio.config(values=["未检测到音轨"]))
                self.after(0, lambda: self.cb_audio.set("未检测到音轨"))

        except Exception as e:
            self.after(0, lambda: self.cb_audio.config(values=["默认音轨 (0:a:0)"]))
            self.after(0, lambda: self.cb_audio.current(0))
            self.audio_map_dict["默认音轨 (0:a:0)"] = "0:a:0"

    def monitor_folder_progress(self, folder, total_frames, prefix_text):
        self.monitor_active = True
        last_update_time = 0
        
        while self.monitor_active:
            curr_time = time.time()
            if curr_time - last_update_time >= 5.0:
                last_update_time = curr_time
                count = len([f for f in os.listdir(folder) if f.endswith(".tga")]) if os.path.exists(folder) else 0
                
                if total_frames > 0:
                    pct = min(100, int(count * 100 / total_frames))
                    self.log(f"   ⏳ {prefix_text}: {count} / {total_frames} 帧 ({pct}%)", replace=True)
                else:
                    self.log(f"   ⏳ {prefix_text}: 已生成 {count} 帧", replace=True)
            time.sleep(0.5)

    def start_conversion(self):
        if self.is_converting: return
        if not self.video_path.get() or not self.output_dir.get():
            messagebox.showerror("错误", "请选择视频文件和输出目录！")
            return
            
        self.is_converting = True
        self.btn_convert.config(state=tk.DISABLED, text="转换中...")
        self.log_text.config(state=tk.NORMAL); self.log_text.delete(1.0, tk.END); self.log_text.config(state=tk.DISABLED)
        
        threading.Thread(target=self.process_video, daemon=True).start()

    def process_video(self):
        os.makedirs(TEMP_BASE, exist_ok=True)
        if os.path.exists(TMP_DIR):
            shutil.rmtree(TMP_DIR, ignore_errors=True)
        os.makedirs(TMP_DIR, exist_ok=True)
        
        algo_name = self.algo_var.get()
        algo_cfg = ALGORITHMS[algo_name]
        is_official = (algo_cfg["im_args"] is None)
        is_test = self.test_mode.get()
        
        try:
            self.log(f"--- MegaColor Studio 启动 ---")
            self.log(f"引擎: {algo_name}")
            
            self.log("\n阶段 1/4: 提取音频轨...")
            audio_path = os.path.join(TMP_DIR, "audio.raw")
            map_str = self.audio_map_dict.get(self.audio_var.get(), "0:a:0")
            
            aud_cmd = [FFMPEG_EXE, "-y", "-i", self.video_path.get()]
            if is_test: aud_cmd.extend(["-t", "30"])
            aud_cmd.extend(["-map", map_str, "-vn", "-f", "s16le", "-ar", "44100", "-ac", "2", "-acodec", "pcm_s16le", audio_path])
            
            subprocess.run(aud_cmd, **get_subp_kwargs())
            
            audio_data = b""
            if os.path.exists(audio_path):
                with open(audio_path, "rb") as f:
                    audio_data = f.read()

            self.log("\n阶段 2/4: 提取画面帧 (处理字幕与降噪)...")
            vf_filters = []
            
            sub_file = self.sub_path.get()
            if sub_file and os.path.exists(sub_file):
                vf_filters.append(f"subtitles='{escape_sub_path(sub_file)}':force_style='FontSize=24'")
            
            if algo_cfg["hqdn3d"]:
                vf_filters.append("hqdn3d=4:4:5:5")
                
            vid_cmd = [FFMPEG_EXE, "-y", "-i", self.video_path.get()]
            if is_test: vid_cmd.extend(["-t", "30"])
            vid_cmd.extend(["-s", f"{WIDTH}x{HEIGHT}", "-r", str(FPS)])
            if vf_filters:
                vid_cmd.extend(["-vf", ",".join(vf_filters)])
            
            vid_cmd.extend(["-vcodec", "targa", "-rle", "1", os.path.join(TMP_DIR, "frame_%05d.tga")])
            
            est_total_frames = int(self.video_duration_sec * FPS) if self.video_duration_sec > 0 else 0
            if is_test: est_total_frames = min(est_total_frames, 30 * FPS) if est_total_frames else 30 * FPS
            
            self.log("   ⏳ 提取进度: 准备中...", replace=False)
            mon_thread = threading.Thread(target=self.monitor_folder_progress, args=(TMP_DIR, est_total_frames, "提取帧"), daemon=True)
            mon_thread.start()
            
            subprocess.run(vid_cmd, **get_subp_kwargs())
            
            self.monitor_active = False
            mon_thread.join()
            
            frames = sorted([f for f in os.listdir(TMP_DIR) if f.startswith("frame_") and f.endswith(".tga")])
            num_frames = len(frames)
            if num_frames % 2 != 0: num_frames -= 1 
            frames = frames[:num_frames]
            
            if num_frames == 0: raise Exception("视频提取失败，请检查输入或 ffmpeg 设置！")
            
            self.log(f"   ✅ 阶段 2 完成: 共成功提取 {num_frames} 帧", replace=True)

            final_images = []
            if not is_official:
                self.log(f"\n阶段 3/4: 调用 ImageMagick 执行 {algo_name} 预处理...")
                
                im_out_dir = os.path.join(TMP_DIR, "im_out")
                os.makedirs(im_out_dir, exist_ok=True)
                
                cmd_str = f'"{MAGICK_EXE}" mogrify '
                if self.thread_mode.get() == "单线程(防卡)":
                    cmd_str += "-limit thread 1 "
                
                args_str = " ".join(algo_cfg["im_args"])
                cmd_str += f'{args_str} -path "{im_out_dir}" *.tga'
                
                self.log("   ⏳ 降色进度: 准备中...", replace=False) 
                mon_thread2 = threading.Thread(target=self.monitor_folder_progress, args=(im_out_dir, num_frames, "处理中"), daemon=True)
                mon_thread2.start()
                
                subprocess.run(cmd_str, shell=True, cwd=TMP_DIR, **get_subp_kwargs())
                
                self.monitor_active = False
                mon_thread2.join()
                
                final_images = sorted([os.path.join(im_out_dir, f) for f in os.listdir(im_out_dir) if f.endswith(".tga")])
                
                if len(final_images) < num_frames:
                    num_frames = len(final_images)
                    
                self.log(f"   ✅ 阶段 3 完成: 预处理结束", replace=True)
            else:
                self.log("\n阶段 3/4: 选用 MD 官方原生算法，跳过 IM 预处理...")
                final_images = [os.path.join(TMP_DIR, f) for f in frames]

            self.log("\n阶段 4/4: 物理级硬件时序匹配封装...")
            base_name = os.path.splitext(os.path.basename(self.video_path.get()))[0]
            out_file = os.path.join(self.output_dir.get(), f"{base_name}.mcv")
            
            def pack_single(idx):
                img_path = final_images[idx]
                aud_chunk = audio_data[idx*AUDIO_SIZE : (idx+1)*AUDIO_SIZE]
                return idx, pack_mcv_frame(img_path, aud_chunk, is_official=is_official)

            results = [None] * num_frames
            self.log("   ⏳ 封装进度: 准备中...", replace=False)
            
            last_log_time = time.time()
            
            if self.thread_mode.get() == "多线程加速":
                with concurrent.futures.ThreadPoolExecutor() as executor:
                    futures = {executor.submit(pack_single, i): i for i in range(num_frames)}
                    completed = 0
                    for future in concurrent.futures.as_completed(futures):
                        idx, mcv_bytes = future.result()
                        results[idx] = mcv_bytes
                        completed += 1
                        
                        curr_time = time.time()
                        if curr_time - last_log_time >= 5.0 or completed == num_frames:
                            last_log_time = curr_time
                            pct = int(completed * 100 / num_frames)
                            self.log(f"   ⏳ 封装进度: {completed} / {num_frames} 帧 ({pct}%)", replace=True)
            else:
                completed = 0
                for i in range(num_frames):
                    _, mcv_bytes = pack_single(i)
                    results[i] = mcv_bytes
                    completed += 1
                    
                    curr_time = time.time()
                    if curr_time - last_log_time >= 5.0 or completed == num_frames:
                        last_log_time = curr_time
                        pct = int(completed * 100 / num_frames)
                        self.log(f"   ⏳ 封装进度: {completed} / {num_frames} 帧 ({pct}%)", replace=True)

            self.log(f"   ✅ 阶段 4 完成: 数据封装完毕", replace=True)

            with open(out_file, "wb") as f_out:
                for chunk in results:
                    f_out.write(chunk)

            self.log(f"\n🎉 转换圆满完成！")
            self.log(f"文件保存在: {out_file}")
            messagebox.showinfo("完成", f"视频已成功转换为 MCV 格式！\n输出文件: {os.path.basename(out_file)}")

        except Exception as e:
            self.log(f"\n❌ 发生致命错误: {str(e)}")
            messagebox.showerror("错误", str(e))
        finally:
            shutil.rmtree(TMP_DIR, ignore_errors=True)
            self.log("\n✅ 临时文件清理完毕！程序已就绪。")
            self.is_converting = False
            self.btn_convert.config(state=tk.NORMAL, text="开 始 转 换 .MCV")

if __name__ == "__main__":
    app = MegaColorStudio()
    app.mainloop()