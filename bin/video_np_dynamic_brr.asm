arch snes.cpu
hirom
math pri on
math round off

; =========================================
; 24kHz BRR 音频核心参数 (必须位于 incsrc "spc.asm" 之前)
; =========================================
!SAMPLERATE  = 24000
!SPC_DIVIDER = 176
!BLOCK_SIZE  = 297
!CHUNK1      = 189
!CHUNK2      = 108

; =========================================
; 常量与寄存器宏定义 (24kHz BRR 双音轨 + L/R 快进快退版)
; =========================================
!irqCounter = $0011

; -----------------------------------------
; 零页变量分配 (严格避开 $0006-$0010 原有占用)
; -----------------------------------------
!TimePool      = $0012   ; 16-bit 视频时间池 (1秒 = 500,000 ticks)
!IsPaused      = $0014   ; 0=播放, 1=暂停
!FramesLeft_L  = $0015   ; 剩余帧数低 16 位
!FramesLeft_H  = $0017   ; 剩余帧数高 8 位
!DmaTarget     = $0018   ; $18=VRAM, $34=黑洞
!RenderState   = $0019   ; 0=待画前半帧, 1=待画后半帧
!TickFrame     = $001A   ; 每帧视频对应的 tick 数 (2B)
!SpcLastSlot   = $001C   ; 上次读到的 SPC700 $2143 (22ms 槽位计数)
!ShieldActive  = $001D   ; 整次传输级防爆盾状态 (0=正常, 1=已黑屏锁定)
!SpcSendStage  = $001E   ; 0=空闲, 1=L1(189), 2=L2(108), 3=R1(189), 4=R2(108)
!SpcSendY      = $001F   ; 当前 Chunk 内已发字节索引 (0,3,6...)
!SpcChunkEnd   = $0021   ; 当前 Chunk 长度 (189 或 108)

; Bank $7F WRAM 音频环形缓冲 (24 块 × 594B = 14256B = $37B0, 528ms)
!RingWrPtr     = $0022   ; 16-bit 写指针 ($0000..$37AF)
!RingRdPtr     = $0024   ; 16-bit 读指针 ($0000..$37AF)
!OldJoy1L      = $0027   ; 上一帧 JOY1L ($4218) 状态 (紧邻 $0026 JOY1H)
!RingCount     = $0028   ; 16-bit 已缓存字节数
!SpcSendPtr    = $002A   ; 16-bit 当前正在发送的 $7F 块内偏移
!AudioBlkCnt   = $002C   ; 8-bit 本半帧待抽音频块数
!TrackCount    = $002D   ; 8-bit 总音轨数 (1 或 2)
!CurAudioTrack = $002E   ; 8-bit 当前选中音轨 (0 或 1)
!LoopTrackIdx  = $002F   ; 8-bit 抽音频循环临时音轨索引

; 32位 MSU 单流指针与快进快退参数
!MsuStreamPos  = $0030   ; 4B ($0030..$0033) 当前流指针
!FrameStartPos = $0034   ; 4B ($0034..$0037) 当前帧精确起点
!LoopBlkRem    = $0038   ; 8-bit 抽音频循环临时剩余块数
!SeekAction    = $0039   ; 8-bit 跳转动作请求 (0=无, 1=触发完整重播)
!StepFrames    = $003A   ; 2B ($003A..$003B) 单次 ~10s 跳步帧数 ΔF
!StepBytes     = $003C   ; 4B ($003C..$003F) 单次 ~10s 精确字节步长 ΔOffset
!FirstFramePos = $0040   ; 4B ($0040..$0043) 第 0 帧精确起点 (快退底线)
!SeekTmp       = $0044   ; 4B ($0044..$0047) 32位快退计算临时缓存

!AUDIO_BLK_SZ  = $0252   ; 594 字节 (297B 左 + 297B 右 = 22.000ms)
!RING_SIZE     = $37B0   ; 24 × 594 = 14256 字节 (严格整块回绕)
!TICKS_PER_22MS = $0A50  ; 2640 ticks (0.022s × 120000，NTSC/PAL 全 8 档精确整除零漂移)

!INIDISP  = $2100  
!BGMODE   = $2105  
!BG1SC    = $2107  
!BG12NBA  = $210B  
!VMAIN    = $2115  
!VMADDL   = $2116  
!VMDATAL  = $2118  
!CGADD    = $2121  
!TM       = $212C  
!TS       = $212D  
!CGWSEL   = $2130  
!COLDATA  = $2132  
!SLHV     = $2137
!OPVCT    = $213D

!NMITIMEN = $4200  
!VTIMEL   = $4209  
!MDMAEN   = $420B  
!HDMAEN   = $420C  
!MEMSEL   = $420D  
!TIMEUP   = $4211  
!HVBJOY   = $4212  
!JOY1L    = $4218  
!JOY1H    = $4219  

!MSU_STAT = $2000  
!MSU_DATA = $2001  
!MSU_ID   = $2002  

org $00FFC0
db "MSU VIDEO BRR 24K   " 
org $00FFD5
db $21 ; HiROM
db $00 ; ROM Only
db $08 ; 256KB
db $00, $00, $00, $00 
db $00, $00 
dw $FFFF, $0000 

org $00FFE4 
dw Empty, Empty, Empty, Empty, Boot, MyIRQ

org $00FFF4 
dw Empty, Empty, Empty, Empty, Boot, Empty

org $C08000    

Boot:
    SEI             
    CLC
    XCE             
    REP #$38        
    LDA #$0000
    TCD             
    SEP #$20        
    PHA             
    PLB             
    LDX #$1FFF      
    TXS
    JML Main        

; --- 【硬件级极简中断：仅清标志 + 帧计数累加 (Bank $00 SlowROM)】 ---
MyIRQ:
    REP #$20
    PHA
    SEP #$20
    LDA !TIMEUP
    INC !irqCounter
    REP #$20
    PLA
    RTI

Empty:
    RTI             

org $C10000    
Main:
    LDA !JOY1H
    STA $0026       
    LDA !JOY1L
    STA !OldJoy1L

    STZ !NMITIMEN
    JSR init
    JSR waitvblank
    JSR init2
    JSR spc_init_driver     ; 上传内联 spc.asm 至 $0400 并启动

    STZ !irqCounter
    STZ !ShieldActive
    STZ !SpcSendStage
    STZ !SpcLastSlot
    STZ !CurAudioTrack      ; 开机默认音轨 0，循环重播保留用户选择
    STZ !SeekAction

    LDA #$01
    STA !MEMSEL     
    JSR hdma
    SEP #$20
    REP #$10
    STZ !CGWSEL
    JSR init3
    JSR init4
    JSR msuinit
    CLI             
    JMP irqcheck

; =========================================
; 冷启动 / 完整重播入口
; =========================================
irqcheck:
    SEP #$20
    LDA #$8F                ; 黑屏过渡
    STA !INIDISP
    STZ !HDMAEN             ; 关 HDMA，避开冷启动抽预充时的 5A22 Rev 1 碰撞

    JSR spc_reset_stop      ; 停播并重置 SPC700 状态
    JSR wait_half_second_routine 

    SEP #$20
    REP #$10
    STZ !ShieldActive
    STZ !RenderState
    STZ !IsPaused
    STZ !SpcSendStage
    STZ !SpcLastSlot
    STZ !SeekAction

    REP #$20
    STZ !RingWrPtr
    STZ !RingRdPtr
    STZ !RingCount

    ; 1. 读取 12 字节文件头:
    ;    3B TotalFrames + 2B TickFrame + 1B TrackCount + 2B StepFrames + 4B StepBytes
    SEP #$20
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA $0006
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA $0007
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA $0008
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !TickFrame
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !TickFrame+1
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !TrackCount
    BNE .trk_cnt_ok
    LDA #$01 : STA !TrackCount
.trk_cnt_ok:
    LDA !CurAudioTrack
    CMP !TrackCount
    BCC .cur_trk_ok
    STZ !CurAudioTrack
.cur_trk_ok:
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !StepFrames
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !StepFrames+1
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !StepBytes
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !StepBytes+1
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !StepBytes+2
    JSR wait_msu_ready_shielded : LDA !MSU_DATA : STA !StepBytes+3

    REP #$20
    LDA $0006
    STA !FramesLeft_L
    SEP #$20
    LDA $0008
    STA !FramesLeft_H

    REP #$20
    LDA #$000C              ; 已读 12 字节文件头
    STA !MsuStreamPos
    STZ !MsuStreamPos+2

    ; 2. 抽预充块 (仅保留当前轨进 WRAM)，灌 3 块静音 + 2 块预充 = 5 块 (110ms) 点火
    JSR pull_msu_audio_to_ring
    JSR spc_send_silent_block
    JSR spc_send_silent_block
    JSR spc_send_silent_block
    JSR pump_all_blocking
    JSR release_shield

    ; 备份第 0 帧精确起点 (供快退底线比对与首帧回退)
    REP #$20
    LDA !MsuStreamPos   : STA !FrameStartPos   : STA !FirstFramePos
    LDA !MsuStreamPos+2 : STA !FrameStartPos+2 : STA !FirstFramePos+2

    ; 刷新手柄快照，防止黑屏期按住按键在开屏瞬间误触发
    SEP #$20
    LDA !JOY1H : STA $0026
    LDA !JOY1L : STA !OldJoy1L

    ; 开屏并同步硬件时钟起点 (先等 VBlank 恢复 HDMA，确保第 0 行正常初始化)
    JSR waitvblank
    LDA #$0E
    STA !HDMAEN
    LDA #$0F
    STA !INIDISP
.sync_slot_start:
    LDA $2143
    CMP $2143
    BNE .sync_slot_start
    STA !SpcLastSlot

    REP #$20
    LDA !TickFrame
    STA !TimePool           ; 预置 1 帧预算，首帧立即补水，彻底防止 10fps 低帧干涸
    SEP #$20
    STZ !irqCounter

; ----------------------------------------------------
; 主循环 (强制黑屏视频+音频DMA，活动区 9B 展开 BRR 推流)
; ----------------------------------------------------
jumploop:         
    SEP #$20        
    WAI             
    SEI
    LDA !irqCounter 
    BNE .has_irq
    CLI
    BRA jumploop

.has_irq:
    STZ !irqCounter 
    CLI

    ; 1. 若未暂停，读取 SPC700 $2143 (22ms 硬件时钟锁) 累加 TimePool
    LDA !IsPaused
    BNE .skip_clock
    JSR poll_spc_clock_and_add
.skip_clock:

    ; 2. 手柄控制 (Select 切音轨 / Start 暂停恢复 / L 快退 / R 快进)
    SEP #$20
    JSR handle_input 

    ; 若快进超尾或快退低于 0:00，安全执行完整重播
    LDA !SeekAction
    BEQ .no_replay_req
    STZ !SeekAction
    JMP .end_of_video
.no_replay_req:
    
    LDA !IsPaused
    BEQ .not_paused
    JMP jumploop
.not_paused:

    ; 3. 视频渲染状态机
    SEP #$20
    LDA !RenderState
    BEQ .evaluate_new_frame 
    JMP .finish_half_frame  

.evaluate_new_frame:
    REP #$20
    LDA !TimePool
    CMP !TickFrame          
    BCS .has_enough_time
    JMP .not_enough_time
.has_enough_time: 

    SEC
    SBC !TickFrame          
    STA !TimePool           

    ; 备份本帧起点偏移
    LDA !MsuStreamPos   : STA !FrameStartPos
    LDA !MsuStreamPos+2 : STA !FrameStartPos+2

    LDA !TimePool
    CMP !TickFrame
    BCC .normal_draw_first_half

; --- 丢帧追赶：画面丢黑洞，音频照常过滤抽取不断音 ---
.black_hole_drop:
    SEP #$20
    LDA #$34            
    STA !DmaTarget
    JSR do_dma_payload          ; 丢前半帧 CHR (16256B)
    REP #$20
    LDA #$3F80 : JSR add_msu_pos_16
    JSR pull_msu_audio_to_ring  ; 抽前半帧音频

    SEP #$20
    LDA #$34
    STA !DmaTarget
    JSR do_dma_payload          ; 丢后半帧 CHR (16256B)
    JSR do_dma_palette          ; 丢调色板 (512B)
    REP #$20
    LDA #$4180 : JSR add_msu_pos_16
    JSR pull_msu_audio_to_ring  ; 抽后半帧音频
    JSR release_shield

    REP #$20
    LDA !FramesLeft_L
    BNE .dec_lo_bh
    SEP #$20
    LDA !FramesLeft_H
    BEQ .bh_end_now
    DEC !FramesLeft_H
    REP #$20
.dec_lo_bh:
    DEC !FramesLeft_L
    BNE .bh_not_end
    SEP #$20
    LDA !FramesLeft_H
    BNE .bh_not_end_a8
.bh_end_now:
    JMP .end_of_video_jmp
.bh_not_end_a8:
    REP #$20
.bh_not_end:

    ; 同步下一帧起点，确保 PAL 丢帧后快进/快退绝对对齐
    LDA !MsuStreamPos   : STA !FrameStartPos
    LDA !MsuStreamPos+2 : STA !FrameStartPos+2

    JSR pump_audio_to_spc       ; 活动区推流
    JMP jumploop   

; --- 正常绘制前半帧 ---
.normal_draw_first_half:
    SEP #$20
    LDA #$18            
    STA !DmaTarget
    JSR do_dma_payload  
    REP #$20
    LDA #$3F80 : JSR add_msu_pos_16
    JSR pull_msu_audio_to_ring
    JSR release_shield

    SEP #$20
    LDA #$01
    STA !RenderState    
    JSR pump_audio_to_spc
    JMP jumploop        

.not_enough_time:
    JSR pump_audio_to_spc       ; 空闲帧继续补水
    JMP jumploop

; --- 正常绘制后半帧 ---
.finish_half_frame:
    SEP #$20
    LDA #$18
    STA !DmaTarget
    JSR do_dma_payload  
    JSR do_dma_palette  
    
    SEP #$20
    LDA $0009  
    BNE .flip_buffer    
    LDA #$04 
    STA !BG12NBA
    STA $0009 
    LDY #$0000 
    STY !VMADDL  
    JMP .frame_done
.flip_buffer:
    STZ !BG12NBA
    STZ $0009
    LDY #$4000 
    STY !VMADDL

.frame_done:
    REP #$20
    LDA #$4180 : JSR add_msu_pos_16
    JSR pull_msu_audio_to_ring
    JSR release_shield

    SEP #$20
    STZ !RenderState    
    JSR pump_audio_to_spc

    REP #$20
    LDA !FramesLeft_L
    BNE .dec_lo_norm
    SEP #$20
    LDA !FramesLeft_H
    BEQ .norm_end_now
    DEC !FramesLeft_H
    REP #$20
.dec_lo_norm:
    DEC !FramesLeft_L
    BNE .norm_not_end
    SEP #$20
    LDA !FramesLeft_H
    BNE .norm_not_end_a8
.norm_end_now:
    JMP .end_of_video_jmp
.norm_not_end_a8:
    REP #$20
.norm_not_end:

    ; 同步下一帧起点，确保空闲帧按快进/快退零偏差
    LDA !MsuStreamPos   : STA !FrameStartPos
    LDA !MsuStreamPos+2 : STA !FrameStartPos+2
    
    JMP jumploop

.end_of_video_jmp:
    JMP .end_of_video
    
.end_of_video:
    SEP #$20
    LDA #$8F : STA !INIDISP
    STZ !HDMAEN
    STZ !ShieldActive
    JSR spc_reset_stop
    ; 清零 512B 调色板，防止中途按 L/R 触发重播时开屏瞬间闪出旧帧残影
    REP #$10
    STZ !CGADD
    LDA #$08 : STA $4300
    LDA #$22 : STA $4301
    LDX #hdma1_data : STX $4302
    LDA #$C1 : STA $4304
    LDX #$0200 : STX $4305
    LDA #$01 : STA !MDMAEN
    JSR msuinit     
    JMP irqcheck

; =========================================
; 32位流指针累加 (输入: 16-bit A)
; =========================================
add_msu_pos_16:
    REP #$20
    CLC
    ADC !MsuStreamPos
    STA !MsuStreamPos
    BCC .no_c
    INC !MsuStreamPos+2
.no_c:
    RTS

; =========================================
; 读取 SPC700 $2143 (22ms 硬件时钟锁) 并累加 11000 ticks/格
; =========================================
poll_spc_clock_and_add:
    SEP #$20
.rd_clk:
    LDA $2143
    CMP $2143
    BNE .rd_clk
    PHA
    SEC
    SBC !SpcLastSlot
    BEQ .clk_none
    REP #$20
    AND #$00FF                  ; 彻底清零高 8 位 B，防止污染 16-bit X
    TAX                         ; X = 真实经过的 22ms 格数 ($0001..$00FF)
    SEP #$20
    PLA
    STA !SpcLastSlot

    REP #$20
    LDA !TimePool
.add_loop:
    CLC
    ADC #!TICKS_PER_22MS
    BCC .no_ovf
    LDA #$FFFF
    BRA .clk_store
.no_ovf:
    DEX
    BNE .add_loop
.clk_store:
    STA !TimePool
    SEP #$20
    RTS

.clk_none:
    PLA
    RTS

; =========================================
; 双音轨抽取: !MSU_DATA -> 选中轨进 Bank $7F, 另一轨丢入 $2134 黑洞
; 格式: 1B 块数 N + TrackCount × (N × 594B)
; =========================================
pull_msu_audio_to_ring:
    SEP #$20
    REP #$10
    JSR wait_msu_ready_plain    ; 仅等就绪防脏字节，不碰显存绝不黑屏
    LDA !MSU_DATA
    STA !AudioBlkCnt

    REP #$20
    LDA #$0001
    JSR add_msu_pos_16

    SEP #$20
    LDA !AudioBlkCnt
    BNE .start_trk_loop
    RTS

.start_trk_loop:
    STZ !LoopTrackIdx

.trk_loop:
    LDA !AudioBlkCnt
    STA !LoopBlkRem

.blk_loop:
    REP #$20
    LDA #!AUDIO_BLK_SZ
    JSR add_msu_pos_16

    SEP #$20
    LDA !LoopTrackIdx
    CMP !CurAudioTrack
    BNE .dump_to_blackhole      ; 非选中音轨直接丢入 $2134 黑洞

    REP #$20
    LDA !RingCount
    CMP #!RING_SIZE
    BCC .dma_to_wram

.dump_to_blackhole:
    SEP #$20
    LDA #$34 : STA $4301
    LDA #$08 : STA $4300
    LDY #!AUDIO_BLK_SZ : STY $4305
    JSR dma_trigger_plain       ; 音频黑洞不触发黑屏
    BRA .next_blk

.dma_to_wram:
    CLC
    ADC #!AUDIO_BLK_SZ
    STA !RingCount

    LDA !RingWrPtr
    STA $2181                   ; WMADDL/M (16-bit 写 $2181-$2182)
    CLC
    ADC #!AUDIO_BLK_SZ
    CMP #!RING_SIZE
    BCC .wr_ok
    LDA #$0000
.wr_ok:
    STA !RingWrPtr

    SEP #$20
    LDA #$01 : STA $2183        ; WMADDH = 1 -> Bank $7F
    LDA #$80 : STA $4301        ; 目的寄存器 = $2180 (WMDATA)
    LDA #$08 : STA $4300        ; 固定源地址 $2001, 单字节写
    LDY #!AUDIO_BLK_SZ : STY $4305
    JSR dma_trigger_plain       ; 音频进 WRAM 不触发黑屏

.next_blk:
    SEP #$20
    DEC !LoopBlkRem
    BNE .blk_loop

    INC !LoopTrackIdx
    LDA !LoopTrackIdx
    CMP !TrackCount
    BEQ .pull_done
    JMP .trk_loop

.pull_done:
    SEP #$20
    RTS

; 音频/黑洞专用等待 (不碰 VRAM/CGRAM，只等 !MSU_STAT bit7==0，绝不黑屏)
wait_msu_ready_plain:
    SEP #$20
.wait_p:
    BIT !MSU_STAT
    BMI .wait_p
    RTS

dma_trigger_plain:
    JSR wait_msu_ready_plain
.chk_hdma_gap:
    LDA !SLHV
    LDA !OPVCT
    STA $0020
    LDA !OPVCT
    AND #$01
    BNE .fire_plain         ; 扫描线 >= 256，直接发送
    LDA $0020
    CMP #35
    BCC .fire_plain         ; 0..34 行：能在第 40 行前结束
    CMP #41
    BCC .chk_hdma_gap       ; 35..40 行：避让第 40 行 HDMA (Ch1/Ch2)
    CMP #52
    BCC .fire_plain         ; 41..51 行：落在空白窗口内，安全
    CMP #57
    BCC .chk_hdma_gap       ; 52..56 行：避让第 56 行 HDMA (Ch3)
.fire_plain:
    LDA #$01 : STA !MDMAEN
    RTS

; 等待 !MSU_STAT bit7 == 0 (仅显存/调色板 DMA 使用，放宽至 ~8 行 / ~510us)
wait_msu_ready_shielded:
    SEP #$20
.wait_hdr:
    BIT !MSU_STAT
    BMI .wait_hdr
    RTS

; 49 行显存切片专用防爆盾：仅在安全扫描线 185..248 放行，逼近第 40 行前立刻拉黑兜底
dma_trigger_shielded_vram:
    SEP #$20
    LDA !DmaTarget
    CMP #$34
    BEQ .vram_wait_late
    LDA !ShieldActive
    BNE .vram_wait_late
.vram_wait_rdy:
    LDA !SLHV
    LDA !OPVCT
    STA $0020
    LDA !OPVCT
    AND #$01
    BNE .vram_trip
    LDA $0020
    CMP #185
    BCC .vram_trip
    CMP #249
    BCS .vram_trip
    BIT !MSU_STAT
    BMI .vram_wait_rdy
    BRA .vram_fire
.vram_trip:
    LDA #$8F : STA !INIDISP
    STZ !HDMAEN
    LDA #$01 : STA !ShieldActive
.vram_wait_late:
    BIT !MSU_STAT
    BMI .vram_wait_late
.vram_fire:
    LDA #$01 : STA !MDMAEN
    RTS

; 3.1 行调色板专用防爆盾：仅在 35..184 行警戒区拉盾，严防 1CHIP 越过第 40 行错位
dma_trigger_shielded_pal:
    SEP #$20
    LDA !DmaTarget
    CMP #$34
    BEQ .pal_wait_late
    LDA !ShieldActive
    BNE .pal_wait_late
.pal_wait_rdy:
    LDA !SLHV
    LDA !OPVCT
    STA $0020
    LDA !OPVCT
    AND #$01
    BNE .pal_chk_msu
    LDA $0020
    CMP #35
    BCC .pal_chk_msu
    CMP #185
    BCS .pal_chk_msu
    LDA #$8F : STA !INIDISP
    STZ !HDMAEN
    LDA #$01 : STA !ShieldActive
    BRA .pal_wait_late
.pal_chk_msu:
    BIT !MSU_STAT
    BMI .pal_wait_rdy
    BRA .pal_fire
.pal_wait_late:
    BIT !MSU_STAT
    BMI .pal_wait_late
.pal_fire:
    LDA #$01 : STA !MDMAEN
    RTS

; =========================================
; 活动区 9 字节展开推流给 SPC700 (179..184 行硬门限 + 跨帧续传)
; =========================================
pump_audio_to_spc:
    SEP #$20
    REP #$10

.stage_dispatch:
    LDA !SpcSendStage
    BNE .resume_chunk

    ; Stage 0: 需至少缓存 1 块 (594B) 且 SPC700 Ready ($2142 bit7 = 1)
    REP #$20
    LDA !RingCount
    CMP #!AUDIO_BLK_SZ
    BCS +
    JMP .pump_ret
+
    SEP #$20

    LDA $2142
    BMI +
    JMP .pump_ret               ; bit7=0 (SPC 满槽)，退出
+
    ; 检查扫描线：仅 180..184 行警戒区不开启新块 (第 185 行刚过 IRQ 安全)
    LDA !SLHV
    LDA !OPVCT
    TAY
    LDA !OPVCT
    AND #$01
    BNE .start_new_blk
    TYA
    CMP #180
    BCC .start_new_blk
    CMP #185
    BCS .start_new_blk
    JMP .pump_ret

.start_new_blk:
    LDA #$FF
    STA $2140
.wait_ff:
    CMP $2140
    BNE .wait_ff

    REP #$20
    LDA !RingRdPtr
    STA !SpcSendPtr
    SEP #$20
    LDA #$01 : STA !SpcSendStage
    STZ !SpcSendY
    LDA #!CHUNK1 : STA !SpcChunkEnd

.resume_chunk:
    LDX !SpcSendPtr
    LDA !SpcSendY
    TAY                         ; Y 低 8 位 = 当前包序号 (0,3,6...)

.pkt_loop:
    ; 每发 9 字节 (3 包，约 2.1 扫描线) 前检查一次 179..184 行硬门限
    LDA !SLHV
    LDA !OPVCT
    STA $0020
    LDA !OPVCT
    AND #$01
    BNE .send_9b
    LDA $0020
    CMP #179
    BCC .send_9b
    CMP #185
    BCS .send_9b
    JMP .save_and_pause         ; 逼近第 185 行 V-IRQ，立刻保存现场让路!

.send_9b:
    ; 包 0 (X+0..2)
    LDA $7F0000, X : STA $2141
    LDA $7F0001, X : STA $2142
    LDA $7F0002, X : STA $2143
    TYA            : STA $2140
.wa0: CMP $2140 : BNE .wa0
    INY : INY : INY

    ; 包 1 (X+3..5)
    LDA $7F0003, X : STA $2141
    LDA $7F0004, X : STA $2142
    LDA $7F0005, X : STA $2143
    TYA            : STA $2140
.wa1: CMP $2140 : BNE .wa1
    INY : INY : INY

    ; 包 2 (X+6..8)
    LDA $7F0006, X : STA $2141
    LDA $7F0007, X : STA $2142
    LDA $7F0008, X : STA $2143
    TYA            : STA $2140
.wa2: CMP $2140 : BNE .wa2
    INY : INY : INY

    REP #$20
    TXA
    CLC
    ADC #$0009
    TAX
    SEP #$20

    TYA
    CMP !SpcChunkEnd
    BEQ +
    JMP .pkt_loop
+
    ; 当前 Chunk 发送完毕，切换下一阶段
    STX !SpcSendPtr
    STZ !SpcSendY
    INC !SpcSendStage
    LDA !SpcSendStage
    CMP #$02 : BEQ .set_c2
    CMP #$03 : BEQ .set_c1
    CMP #$04 : BEQ .set_c2

    ; Stage 5 -> 整块 (594B) 发送完成，释放 WRAM 读指针
    STZ !SpcSendStage
    REP #$20
    LDA !RingCount
    SEC
    SBC #!AUDIO_BLK_SZ
    STA !RingCount

    LDA !RingRdPtr
    CLC
    ADC #!AUDIO_BLK_SZ
    CMP #!RING_SIZE
    BCC .rd_ok
    LDA #$0000
.rd_ok:
    STA !RingRdPtr
    SEP #$20

    ; 等 SPC700 完成槽位结算并清零 $2140 (~2 扫描线)，再查 $2142
.wait_spc_ready:
    LDA $2140
    BNE .wait_spc_ready

    JMP .stage_dispatch

.set_c1:
    LDA #!CHUNK1 : STA !SpcChunkEnd
    JMP .resume_chunk
.set_c2:
    LDA #!CHUNK2 : STA !SpcChunkEnd
    JMP .resume_chunk

.save_and_pause:
    STX !SpcSendPtr
    TYA
    STA !SpcSendY
.pump_ret:
    SEP #$20
    RTS

; 黑屏期无门限阻塞推流 (用于冷启动灌完预充块)
pump_all_blocking:
    SEP #$20
    REP #$10
.blk_all_loop:
    REP #$20
    LDA !RingCount
    CMP #!AUDIO_BLK_SZ
    BCC .all_done
    SEP #$20
.wait_rdy_blk:
    LDA $2142
    BPL .wait_rdy_blk

    LDA #$FF : STA $2140
.w_ff:
    CMP $2140 : BNE .w_ff

    LDX !RingRdPtr
    LDA #!CHUNK1 : JSR send_chunk_blocking
    LDA #!CHUNK2 : JSR send_chunk_blocking
    LDA #!CHUNK1 : JSR send_chunk_blocking
    LDA #!CHUNK2 : JSR send_chunk_blocking

    REP #$20
    LDA !RingCount : SEC : SBC #!AUDIO_BLK_SZ : STA !RingCount
    LDA !RingRdPtr : CLC : ADC #!AUDIO_BLK_SZ
    CMP #!RING_SIZE : BCC .b_ok
    LDA #$0000
.b_ok:
    STA !RingRdPtr
    SEP #$20
.wait_blk_rdy:
    LDA $2140
    BNE .wait_blk_rdy
    BRA .blk_all_loop
.all_done:
    SEP #$20
    RTS

send_chunk_blocking:
    STA !SpcChunkEnd
    LDY #$0000
.sb_loop:
    LDA $7F0000, X : STA $2141
    LDA $7F0001, X : STA $2142
    LDA $7F0002, X : STA $2143
    TYA            : STA $2140
.sb_w:
    CMP $2140 : BNE .sb_w
    INX : INX : INX
    INY : INY : INY
    TYA
    CMP !SpcChunkEnd
    BNE .sb_loop
    RTS

; 灌入 1 块纯静音 (594B 0x00) 用于冷启动/恢复/快进快退时平滑点亮 SPC700
spc_send_silent_block:
    SEP #$20
    REP #$10
.w_srdy:
    LDA $2142
    BPL .w_srdy
    LDA #$FF : STA $2140
.w_sff:
    CMP $2140 : BNE .w_sff

    LDA #!CHUNK1 : JSR send_silent_chunk
    LDA #!CHUNK2 : JSR send_silent_chunk
    LDA #!CHUNK1 : JSR send_silent_chunk
    LDA #!CHUNK2 : JSR send_silent_chunk
.wait_sil_rdy:
    LDA $2140
    BNE .wait_sil_rdy
    RTS

send_silent_chunk:
    STA !SpcChunkEnd
    LDY #$0000
.ss_loop:
    STZ $2141 : STZ $2142 : STZ $2143
    TYA : STA $2140
.ss_w:
    CMP $2140 : BNE .ss_w
    INY : INY : INY
    TYA
    CMP !SpcChunkEnd
    BNE .ss_loop
    RTS

; 安全停止并复位 SPC700 (若正处于半块传输中，先补齐剩余静音包再发 $FE)
spc_reset_stop:
    SEP #$20
    REP #$10
    LDA !SpcSendStage
    BEQ .do_send_fe

.finish_loop:
    LDA !SpcSendY
    TAY
.f_pkt:
    STZ $2141 : STZ $2142 : STZ $2143
    TYA : STA $2140
.f_w:
    CMP $2140 : BNE .f_w
    INY : INY : INY
    TYA
    CMP !SpcChunkEnd
    BNE .f_pkt

    STZ !SpcSendY
    INC !SpcSendStage
    LDA !SpcSendStage
    CMP #$02 : BEQ .fc2
    CMP #$03 : BEQ .fc1
    CMP #$04 : BEQ .fc2
    STZ !SpcSendStage
.wait_spc_idle:
    LDA $2140
    BNE .wait_spc_idle
    BRA .do_send_fe
.fc1:
    LDA #!CHUNK1 : STA !SpcChunkEnd : BRA .finish_loop
.fc2:
    LDA #!CHUNK2 : STA !SpcChunkEnd : BRA .finish_loop

.do_send_fe:
    LDA #$FE : STA $2140
.w_fe:
    CMP $2140 : BNE .w_fe
    STZ $2140
.w_fe0:
    LDA $2140 : BNE .w_fe0
    STZ !SpcLastSlot
    RTS

; =========================================
; 整次传输级防爆盾 DMA 子程序
; =========================================
do_dma_payload:
    SEP #$20
    LDA !DmaTarget  
    STA $4301       
    LDA #$09                
    STA $4300  

    PHX               
    LDX #$0002        
.dma_slice_loop:
    LDY #$1FC0        
    STY $4305  
    JSR dma_trigger_shielded_vram

    LDY #$0010        
.breathe:             
    DEY
    BNE .breathe

    DEX               
    BNE .dma_slice_loop 
    
    PLX               
    RTS               

do_dma_palette:
    SEP #$20
    STZ !CGADD
    LDA !DmaTarget
    CMP #$34
    BEQ .pal_blackhole
    LDA #$22        
    BRA .set_pal_target
.pal_blackhole:
    LDA #$34        
.set_pal_target:
    STA $4301
    LDA #$08  
    STA $4300
    LDY #$0200
    STY $4305
    JSR dma_trigger_shielded_pal
    RTS

release_shield:
    SEP #$20
    LDA !ShieldActive
    BEQ .no_shield
.wait_vb_restore:
    LDA !HVBJOY
    BPL .wait_vb_restore
    LDA #$0E
    STA !HDMAEN
    STZ !ShieldActive
.no_shield:
    RTS

; =========================================
; 控制与热重载子程序
;   Select : 双音轨无停顿热切 (~110ms)
;   Start  : 暂停 / 恢复
;   R / L  : 播放中快进 / 快退 ~10s (暂停无效; 超尾/低于0:00 完整重播)
; =========================================
handle_input:
    SEP #$20

    ; --- A. 始终更新 JOY1L ($4218) 边沿快照，防暂停期间按 L/R 恢复后误触 ---
    LDA !JOY1L
    STA $0020
    EOR !OldJoy1L
    AND $0020
    PHA                         ; 压栈保存本帧新按下的 L/R 掩码
    LDA $0020
    STA !OldJoy1L

    ; --- B. 读取 JOY1H ($4219) 边沿快照 ---
    LDA !JOY1H      
    STA $0020       
    EOR $0026       
    AND $0020       
    PHA             
    LDA $0020       
    STA $0026       
    PLA             
    STA $0020                   ; $0020 = 本帧新按下的 JOY1H 掩码

    ; 1. Select 键 ($20): 双音轨热切
    AND #$20
    BEQ .check_start
    LDA !TrackCount
    CMP #$02
    BCC .check_start
    LDA !CurAudioTrack
    EOR #$01
    STA !CurAudioTrack

.check_start:
    ; 2. Start 键 ($10): 暂停 / 恢复
    LDA $0020
    AND #$10        
    BEQ .check_lr
    PLA                         ; 平衡堆栈 (丢弃 L/R 掩码)
    JMP .check_pause_state

.check_lr:
    PLA                         ; 取回 L/R 新按下掩码
    STA $0020

    ; 暂停状态下 L/R 无效
    LDA !IsPaused
    BEQ +
    JMP .done
+
    ; 若步长为 0 则跳过
    REP #$20
    LDA !StepFrames
    BNE +
    JMP .done
+
    SEP #$20

    ; 3. R 键 ($10): 快进 ~10s
    LDA $0020
    AND #$10
    BEQ .check_rewind
    JMP .do_fast_forward

.check_rewind:
    ; 4. L 键 ($20): 快退 ~10s
    LDA $0020
    AND #$20
    BEQ .done_jmp
    JMP .do_fast_rewind

.done_jmp:
    JMP .done

; --- 快进 ~10s (超出视频时长 -> 完整重播) ---
.do_fast_forward:
    SEP #$20
    LDA !FramesLeft_H
    BNE .ff_do_sub              ; 剩余 >= 65536 帧，安全
    REP #$20
    LDA !FramesLeft_L
    CMP !StepFrames
    BCC .ff_over_end
    BEQ .ff_over_end
    BRA .ff_do_sub_a16
.ff_over_end:
    JMP .trigger_full_replay

.ff_do_sub:
    REP #$20
    LDA !FramesLeft_L
.ff_do_sub_a16:
    SEC
    SBC !StepFrames
    STA !FramesLeft_L
    BCS .ff_frames_ok
    SEP #$20
    DEC !FramesLeft_H
.ff_frames_ok:
    REP #$20
    CLC
    LDA !FrameStartPos
    ADC !StepBytes
    STA !FrameStartPos
    LDA !FrameStartPos+2
    ADC !StepBytes+2
    STA !FrameStartPos+2
    JMP .do_seek_jump

; --- 快退 ~10s (低于或等于 0:00 -> 完整重播) ---
.do_fast_rewind:
    REP #$20
    SEC
    LDA !FrameStartPos
    SBC !StepBytes
    STA !SeekTmp
    LDA !FrameStartPos+2
    SBC !StepBytes+2
    STA !SeekTmp+2
    BCC .rw_under_zero          ; 借位 (< 0) -> 完整重播

    CMP !FirstFramePos+2        ; 32-bit 比较高 16 位
    BCC .rw_under_zero
    BNE .rw_pos_ok
    LDA !SeekTmp
    CMP !FirstFramePos          ; 比较低 16 位
    BCC .rw_under_zero
    BEQ .rw_under_zero
    BRA .rw_pos_ok

.rw_under_zero:
    JMP .trigger_full_replay

.rw_pos_ok:
    LDA !SeekTmp   : STA !FrameStartPos
    LDA !SeekTmp+2 : STA !FrameStartPos+2

    CLC
    LDA !FramesLeft_L
    ADC !StepFrames
    STA !FramesLeft_L
    BCC .rw_frames_ok
    SEP #$20
    INC !FramesLeft_H
.rw_frames_ok:
    JMP .do_seek_jump

.trigger_full_replay:
    SEP #$20
    LDA #$01
    STA !SeekAction
    JMP .done

; --- 暂停 / 恢复 ---
.check_pause_state:
    LDA !IsPaused
    EOR #$01
    STA !IsPaused
    BEQ .do_resume
    JMP .do_pause
    
.do_resume:
    SEP #$20
    JSR spc_reset_stop

    REP #$20
    STZ !RingWrPtr
    STZ !RingRdPtr
    STZ !RingCount

    LDA !FrameStartPos   : STA !MsuStreamPos
    LDA !FrameStartPos+2 : STA !MsuStreamPos+2

    SEP #$20
    LDA !FrameStartPos   : STA $2000
    LDA !FrameStartPos+1 : STA $2001
    LDA !FrameStartPos+2 : STA $2002
    LDA !FrameStartPos+3 : STA $2003

    JSR wait_half_second_routine
    BRA .seek_wait_msu

; --- 快进 / 快退无黑屏安全寻址 (保留 4 帧缓冲，不关 HDMA) ---
.do_seek_jump:
    SEP #$20
    JSR spc_reset_stop

    REP #$20
    STZ !RingWrPtr
    STZ !RingRdPtr
    STZ !RingCount

    LDA !FrameStartPos   : STA !MsuStreamPos
    LDA !FrameStartPos+2 : STA !MsuStreamPos+2

    SEP #$20
    LDA !FrameStartPos   : STA $2000
    LDA !FrameStartPos+1 : STA $2001
    LDA !FrameStartPos+2 : STA $2002
    LDA !FrameStartPos+3 : STA $2003

    JSR wait_seek_settle_routine

.seek_wait_msu:
    SEP #$20
.wait_resume_seek:
    BIT !MSU_STAT
    BMI .wait_resume_seek

    STZ !RenderState

.resume_sync:
    ; 灌 5 块静音 (110ms) 点亮 SPC700 与 22ms 时钟锁，对齐 KEYON_WAIT=5
    JSR spc_send_silent_block
    JSR spc_send_silent_block
    JSR spc_send_silent_block
    JSR spc_send_silent_block
    JSR spc_send_silent_block

.sync_slot_res:
    LDA $2143
    CMP $2143
    BNE .sync_slot_res
    STA !SpcLastSlot

    REP #$20
    LDA !TickFrame
    STA !TimePool               ; 预置 1 帧预算，跳转后立即补水防低帧干涸
    SEP #$20
    STZ !irqCounter
.wait_seek_irq:
    WAI                         ; 严格对齐下一个第 185 行强制黑屏，再写 VMADDL 并返回绘制
    LDA !irqCounter
    BEQ .wait_seek_irq
    STZ !irqCounter

    REP #$10
    LDA $0009
    BNE .resume_buf1
.resume_buf0:
    LDY #$4000
    STY !VMADDL
    JMP .done
.resume_buf1:
    LDY #$0000
    STY !VMADDL
    JMP .done

.do_pause:
    JSR spc_reset_stop
    
.done:
    SEP #$20
    RTS             

; === 【0.5 秒挂机子程序】 ===
wait_seek_settle_routine:
    PHP
    SEP #$30
    LDX #4
    BRA wait_half_second_routine_loop

wait_half_second_routine:
    PHP
    SEP #$30
    LDX #30
wait_half_second_routine_loop:             
.wait_loop:
    WAI
    LDA !irqCounter
    BEQ .wait_loop
    STZ !irqCounter
    DEX
    BNE .wait_loop
    PLP                 
    RTS

; =========================================
; 硬件初始化与 HDMA 原装数据
; =========================================
init:
    STZ !MDMAEN : STZ !HDMAEN
    STZ $4310 : STZ $4311 : STZ $4312 : STZ $4313 : STZ $4314
    STZ $4320 : STZ $4321 : STZ $4322 : STZ $4323 : STZ $4324
    STZ $4330 : STZ $4331 : STZ $4332 : STZ $4333 : STZ $4334
    STZ $4340 : STZ $4341 : STZ $4342 : STZ $4343 : STZ $4344
    STZ $4350 : STZ $4351 : STZ $4352 : STZ $4353 : STZ $4354
    STZ $4360 : STZ $4361 : STZ $4362 : STZ $4363 : STZ $4364
    RTS

waitvblank:
.loop1: LDA !HVBJOY : AND #$80 : BNE .loop1
.loop2: LDA !HVBJOY : AND #$80 : BEQ .loop2
    RTS

init2:
    SEP #$20 : REP #$10
    STZ !NMITIMEN
    LDA #$FF : STA $4201
    STZ $4202 : STZ $4203 : STZ $4204 : STZ $4205 : STZ $4206
    STZ $4207 : STZ $4208 : STZ $4209 : STZ $420A
    STZ !MDMAEN : STZ !HDMAEN : STZ !MEMSEL 
    LDA #$8F : STA !INIDISP
    STZ $2101 : STZ $2102 : STZ $2103 : STZ $2104
    STZ !BGMODE : STZ $2106 : STZ !BG1SC
    STZ $2108 : STZ $2109 : STZ $210A : STZ !BG12NBA
    STZ $210C : STZ $210D : STZ $210E : STZ $210F
    STZ $2110 : STZ $2111 : STZ $2112 : STZ $2113 : STZ $2114
    LDA #$80 : STA !VMAIN
    STZ !VMADDL : STZ $2117 : STZ $211A
    LDA #$01 : STA $211B 
    STZ $211C : STZ $211D : STZ $211E : STZ $211F : STZ $2120
    STZ !CGADD
    STZ $2123 : STZ $2124 : STZ $2125 : STZ $2126 : STZ $2127
    STZ $2128 : STZ $2129 : STZ $212A : STZ $212B
    STZ !TM : STZ !TS : STZ $212E : STZ $212F
    STZ !CGWSEL : STZ $2131
    LDA #$E0 : STA !COLDATA
    STZ $2133
    RTS

hdma:
    SEP #$20 : REP #$10
    STZ !NMITIMEN : STZ !MDMAEN : STZ !HDMAEN
    LDX #$0000 : STX !VMADDL : LDA #$09 : STA $0010
    LDX #hdma1_data : LDA #$C1 : STX $000B : STA $000A
    LDX #$0000 : STX $000E : LDA #$18 : STA $000D : JSR runhdma
    LDX #$3F80 : STX !VMADDL : LDA #$01 : STA $0010
    LDX #hdma2_data : LDA #$C1 : STX $000B : STA $000A
    LDX #$0100 : STX $000E : LDA #$18 : STA $000D : JSR runhdma
    LDX #$7F80 : STX !VMADDL : LDA #$01 : STA $0010
    LDX #hdma3_data : LDA #$C1 : STX $000B : STA $000A
    LDX #$0020 : STX $000E : LDA #$18 : STA $000D : JSR runhdma
    LDX #$0000 : STX $2102 : LDA #$08 : STA $0010
    LDX #hdma1_data : LDA #$C1 : STX $000B : STA $000A
    LDX #$0220 : STX $000E : LDA #$04 : STA $000D : JSR runhdma
    RTS

runhdma:
    REP #$10 : SEP #$20
    LDA $0010 : STA $4300
    LDA $000D : STA $4301
    LDA $000A : LDX $000B : STX $4302 : STA $4304
    LDX $000E : STX $4305
    LDA #$01 : STA !MDMAEN
    RTS

init3:
    SEP #$20 : REP #$10
    STZ !MDMAEN : STZ !HDMAEN
    LDA #$00 : STA $4310 : STA $4311
    LDA #$C1 : LDY #hdma4_data : STY $4312 : STA $4314
    LDA #$00 : STA $4320 : LDA #$07 : STA $4321
    LDA #$C1 : LDY #hdma5_data : STY $4322 : STA $4324
    LDA #$03 : STA $4330 : LDA #$0D : STA $4331
    LDA #$C1 : LDY #hdma6_data : STY $4332 : STA $4334
    LDX #$00B9 : STX !VTIMEL
    LDA #$21 : STA !NMITIMEN
    LDA #$0E : STA !HDMAEN
    RTS

init4:
    SEP #$20 : REP #$10
    LDA #$13 : STA !BGMODE  
    LDA #$3C : STA !BG1SC  
    LDA #$00 : STA !BG12NBA  
    LDA #$01 : STA !TM : STA !TS 
    LDA #$20 : STA $2125  
    LDA #$10 : STA $2126 
    LDA #$EF : STA $2127
    LDA #$40 : STA !CGWSEL 
    STZ !CGADD
    LDA #$0F : STA !INIDISP 
    RTS 

msuinit:
    SEP #$20 : REP #$10
    LDX #$0000 : STX !MSU_STAT : STX !MSU_ID
.wait:
    BIT !MSU_STAT : BMI .wait
    LDX #$0000 : STX !VMADDL
    LDA #$04 : STA $0009 : STA !BG12NBA
    LDX #!MSU_DATA : STX $4302
    STZ $4304
    RTS

hdma1_data:
db $00,$00

hdma4_data:
db $28,$8f,$7f,$0f,$11,$0f,$01,$8f,$00

hdma6_data:
db $38,$00,$00,$97,$01,$10,$00,$01,$87,$01,$10,$00,$00,$87,$01,$10
db $00,$01,$77,$01,$10,$00,$00,$77,$01,$10,$00,$01,$67,$01,$10,$00
db $00,$67,$01,$10,$00,$01,$57,$01,$10,$00,$00,$17,$01,$00

hdma5_data:
db $28,$bc,$7f,$bc,$01,$bc,$01,$fc,$00

hdma2_data:
db $00,$00,$00,$00,$02,$00,$04,$00,$06,$00,$08,$00,$0a,$00,$0c,$00
db $0e,$00,$20,$00,$22,$00,$24,$00,$26,$00,$28,$00,$2a,$00,$00,$00
db $00,$00,$2c,$00,$2e,$00,$40,$00,$42,$00,$44,$00,$46,$00,$48,$00
db $4a,$00,$4c,$00,$4e,$00,$60,$00,$62,$00,$64,$00,$66,$00,$00,$00
db $00,$00,$68,$00,$6a,$00,$6c,$00,$6e,$00,$80,$00,$82,$00,$84,$00
db $86,$00,$88,$00,$8a,$00,$8c,$00,$8e,$00,$a0,$00,$a2,$00,$00,$00
db $00,$00,$a4,$00,$a6,$00,$a8,$00,$aa,$00,$ac,$00,$ae,$00,$c0,$00
db $c2,$00,$c4,$00,$c6,$00,$c8,$00,$ca,$00,$cc,$00,$ce,$00,$00,$00
db $00,$00,$e0,$00,$e2,$00,$e4,$00,$e6,$00,$e8,$00,$ea,$00,$ec,$00
db $ee,$00,$00,$01,$02,$01,$04,$01,$06,$01,$08,$01,$0a,$01,$00,$00
db $00,$00,$0c,$01,$0e,$01,$20,$01,$22,$01,$24,$01,$26,$01,$28,$01
db $2a,$01,$2c,$01,$2e,$01,$40,$01,$42,$01,$44,$01,$46,$01,$00,$00
db $00,$00,$48,$01,$4a,$01,$4c,$01,$4e,$01,$60,$01,$62,$01,$64,$01
db $66,$01,$68,$01,$6a,$01,$6c,$01,$6e,$01,$80,$01,$82,$01,$00,$00
db $00,$00,$84,$01,$86,$01,$88,$01,$8a,$01,$8c,$01,$8e,$01,$a0,$01
db $a2,$01,$a4,$01,$a6,$01,$a8,$01,$aa,$01,$ac,$01,$ae,$01,$00,$00

hdma3_data:
db $00,$00,$c0,$01,$c2,$01,$c4,$01,$c6,$01,$c8,$01,$ca,$01,$cc,$01
db $ce,$01,$e0,$01,$e2,$01,$e4,$01,$e6,$01,$e8,$01,$ea,$01,$00,$00

; =========================================
; 直接内联嵌入 spc.asm (位于 Bank $C1，可直接 JSR)
; =========================================
incsrc "spc_brr.asm"

; =========================================
; 强制 ROM 体积对齐到 256KB (262,144 字节)
; =========================================
org $C3FFFF
db $00
