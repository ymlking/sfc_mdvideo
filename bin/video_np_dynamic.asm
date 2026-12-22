arch snes.cpu
hirom

; =========================================
; 常量与寄存器宏定义 
; =========================================
!irqCounter = $0011
!msutrack   = $00     ; ★ 默认读取 Track 0 

; -----------------------------------------
; 零页变量分配
; -----------------------------------------
!TimePool      = $0012   
!IsPaused      = $0014   
!FramesLeft_L  = $0015   
!FramesLeft_H  = $0017   
!DmaTarget     = $0018   
!RenderState   = $0019   
!TickFrame     = $001A   
!SpcLastTick   = $001C   ; 上一帧 SPC700 2kHz 计数读数
!Is50Hz        = $001D   ; 0 = 60Hz, 1 = 50Hz (实时热检测)
!PendingFrames = $001E   ; 本次主循环待结算的中断帧数
!ShieldActive  = $001F   ; 整次传输级防爆盾状态 (0=正常, 1=已黑屏锁定)

; 24位视频已播放帧数（用于32位绝对寻址）
!CurrentFrame_L = $002A ; 低 16位
!CurrentFrame_H = $002C ; 高 16位 

; 静默渲染护盾标志位
!StealthResume  = $002E  

; 16.16 定点小数累加器与 6 档平台校准变量
!TimeFrac       = $0040 ; 16-bit 小数累加器 (16.16 定点数低 16 位)
!PlatformType   = $0042 ; 0 = EMU(模拟器), 1 = REL(真机烧录卡), 2 = MIS(MiSTer)
!CalibShort     = $0044 ; 998号轨(0.25s) H-Blank 扫描线计数
!CalibLong      = $0046 ; 999号轨(0.75s) H-Blank 扫描线计数
!CalibDelta     = $0048 ; 净差值 (Long - Short)
!TickFrac60     = $004A ; 预加载：当前平台 60Hz 小数步进
!TickInt60      = $004C ; 预加载：当前平台 60Hz 整数步进
!TickFrac50     = $004E ; 预加载：当前平台 50Hz 小数步进
!TickInt50      = $0050 ; 预加载：当前平台 50Hz 整数步进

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

!NMITIMEN = $4200  
!VTIMEL   = $4209  
!MDMAEN   = $420B  
!HDMAEN   = $420C  
!MEMSEL   = $420D  
!TIMEUP   = $4211  
!HVBJOY   = $4212  
!JOY1H    = $4219  

!MSU_STAT = $2000  
!MSU_DATA = $2001  
!MSU_ID   = $2002  
!MSU_TRK  = $2004  
!MSU_TRKH = $2005  
!MSU_VOL  = $2006  
!MSU_CTRL = $2007  

org $00FFC0
db "MSU VIDEO PLAYER 1029" 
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

; --- 【硬件级极简中断：仅清标志 + 帧计数累加 (Bank $00 SlowROM 极致瘦身)】 ---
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

; =========================================
; ★ 6 档 16.16 定点 TICK 查找表 (1秒 = 500,000 ticks)
; 索引: [0]=EMU60(8319.6317), [1]=EMU50(9998.6044),
;       [2]=REL60(8331.7433), [3]=REL50(9921.7707),
;       [4]=MIS60(8324.3312), [5]=MIS50(10004.4892)
; =========================================
VideoTick_Frac:
    dw $A1BA, $9ABB, $BE49, $C54A, $54C9, $7D3C
VideoTick_Int:
    dw $207F, $270E, $208B, $26C1, $2084, $2714

org $C10000    
Main:
    LDA !JOY1H
    STA $0026       

    STZ !NMITIMEN
    JSR init
    JSR waitvblank
    JSR init2
    JSR init_apu
    JSR detect_platform 
    STZ !Is50Hz
    STZ !irqCounter
    STZ !ShieldActive

.init_spc_tick:
    LDA $2140
    CMP $2140
    BNE .init_spc_tick
    STA !SpcLastTick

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

irqcheck:
    ; === 首次播放冷启动专用黑屏 ===
    SEP #$20
    LDA #$8F            ; 在调用等待前手动黑屏
    STA !INIDISP

    JSR wait_half_second_routine 

    SEP #$20                
    LDA #$0F
    STA !INIDISP
    STZ !StealthResume  ; 确保没有隐身护盾

    REP #$10                
    
    LDA !MSU_DATA  
    STA $0006       
    LDA !MSU_DATA 
    STA $0007       
    LDA !MSU_DATA   
    STA $0008       
    
    LDA !MSU_DATA   
    STA !TickFrame  
    LDA !MSU_DATA   
    STA !TickFrame+1
    
    REP #$20
    LDA $0006
    STA !FramesLeft_L 
    STZ !CurrentFrame_L
    STZ !CurrentFrame_H
    
    SEP #$20
    LDA $0008
    STA !FramesLeft_H 
    STZ $0009       
    STZ !RenderState  
    STZ !ShieldActive
    
    JSR playtrack       ; 先等音轨寻道就绪并点火

    REP #$20
    LDA !TickFrame
    STA !TimePool       ; 音轨点火后再初始化时间池
    STZ !TimeFrac       ; 清零 16.16 小数累加器
    SEP #$20
    STZ !IsPaused

.sync_spc_start:
    LDA $2140
    CMP $2140
    BNE .sync_spc_start
    STA !SpcLastTick    ; 刷新 SPC 基准，确保开播首帧制式判定准确
    STZ !irqCounter     ; ★ 清掉 playtrack 寻道期间攒下的中断帧数，真正防止吞片头帧

; ----------------------------------------------------
; 主循环 (FastROM Bank $C1 统一结算时间与制式)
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
    STA !PendingFrames

    ; 1. 通过 SPC700 2kHz 定时器实时测帧间隔 (60Hz≈33格, 50Hz≈40格)
.read_spc:
    LDA $2140
    CMP $2140
    BNE .read_spc
    PHA                     ; 暂存本次 8-bit 计数值
    LDA !PendingFrames
    CMP #$01
    BNE .hz_keep            ; 多帧卡顿时跳过判定，避免假间隔误判
    LDA $01, S              ; 取回本次计数值
    SEC
    SBC !SpcLastTick        ; 计算与上一帧的时间差 (0.5ms/格)
    CMP #25                 ; <12.5ms 异常帧忽略，沿用上次判定
    BCC .hz_keep
    CMP #50                 ; >=25ms 异常/卡顿帧忽略，沿用上次判定
    BCS .hz_keep
    CMP #37                 ; <37 (18.5ms) -> 60Hz, >=37 -> 50Hz
    BCC .set_60hz
    LDA #$01
    STA !Is50Hz
    BRA .hz_keep
.set_60hz:
    STZ !Is50Hz
.hz_keep:
    PLA
    STA !SpcLastTick

    ; 2. 16.16 定点高精度 TICK 累加 (单线程无并发竞态)
    LDA !IsPaused
    BNE .skip_time_acc

    LDA !Is50Hz
    BEQ .acc_ntsc
.acc_pal:
    REP #$20
.acc_pal_loop:
    LDA !TimeFrac
    CLC
    ADC !TickFrac50
    STA !TimeFrac
    LDA !TimePool
    ADC !TickInt50
    BCC .pal_no_ovf
    LDA #$FFFF
.pal_no_ovf:
    STA !TimePool
    SEP #$20
    DEC !PendingFrames
    BEQ .skip_time_acc
    REP #$20
    BRA .acc_pal_loop

.acc_ntsc:
    REP #$20
.acc_ntsc_loop:
    LDA !TimeFrac
    CLC
    ADC !TickFrac60
    STA !TimeFrac
    LDA !TimePool
    ADC !TickInt60
    BCC .ntsc_no_ovf
    LDA #$FFFF
.ntsc_no_ovf:
    STA !TimePool
    SEP #$20
    DEC !PendingFrames
    BEQ .skip_time_acc
    REP #$20
    BRA .acc_ntsc_loop

.skip_time_acc:
    SEP #$20
    JSR handle_input 
    
    LDA !IsPaused
    BEQ .not_paused
    JMP jumploop
.not_paused:

    SEP #$20
    LDA !RenderState
    BEQ .evaluate_new_frame 
    JMP .finish_half_frame  

.evaluate_new_frame:
    REP #$20
    LDA !TimePool
    CMP !TickFrame          
    BCC .not_enough_time    

    SEC
    SBC !TickFrame          
    STA !TimePool           

    CMP !TickFrame
    BCC .normal_draw_first_half

.black_hole_drop:
    SEP #$20
    LDA #$34            
    STA !DmaTarget
    JSR do_dma_payload  
    JSR do_dma_payload  
    JSR do_dma_palette  
    JSR release_shield
    
    ; 废片被丢弃，当前帧进度必须前进！
    REP #$20
    INC !CurrentFrame_L
    BNE .cf_bh_no_high
    INC !CurrentFrame_H
.cf_bh_no_high:

    LDA !FramesLeft_L
    BNE .just_dec_bh
    SEP #$20
    LDA !FramesLeft_H
    BNE .no_end_bh
    JMP .end_of_video_jmp
.no_end_bh:
    DEC !FramesLeft_H
    REP #$20
.just_dec_bh:
    DEC !FramesLeft_L
    
    JMP jumploop   

.normal_draw_first_half:
    SEP #$20
    LDA #$18            
    STA !DmaTarget
    JSR do_dma_payload  
    JSR release_shield
    
    SEP #$20
    LDA #$01
    STA !RenderState    
    JMP jumploop        

.not_enough_time:
    JMP jumploop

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
    JSR release_shield
    SEP #$20
    STZ !RenderState    

    ; 第一帧绘制完毕，只需卸下护盾并恢复音频
    LDA !StealthResume
    BEQ .normal_frame_done
    
    STZ !StealthResume  ; 卸下护盾
    LDA #$05
    STA !MSU_CTRL       ; 音频同步接力点火！

.normal_frame_done:
    ; 正常渲染完毕，当前帧进度前进！
    REP #$20
    INC !CurrentFrame_L
    BNE .cf_no_high
    INC !CurrentFrame_H
.cf_no_high:

    LDA !FramesLeft_L
    BNE .just_dec_norm
    SEP #$20
    LDA !FramesLeft_H
    BNE .no_end_norm
    JMP .end_of_video_jmp
.no_end_norm:
    DEC !FramesLeft_H
    REP #$20
.just_dec_norm:
    DEC !FramesLeft_L
    
    JMP jumploop

.end_of_video_jmp:
    JMP .end_of_video
    
.end_of_video:
    SEP #$20
    STZ !MSU_CTRL       ; ★ 重播过渡黑屏前先停止音频，避免残留尾音
    STZ !MSU_VOL
    JSR msuinit     
    JMP irqcheck

; =========================================
; 整次传输级防爆盾 DMA 子程序 (超时门限 #$0048 ≈ 3.5~4 扫描线)
; =========================================
do_dma_payload:
    SEP #$20
    LDA !DmaTarget  
    STA $4301       
    LDA #$09                
    STA $4300  

    PHX               
    LDX #$0004        
.dma_slice_loop:
    LDY #$0FE0        
    STY $4305  

    ; 若本帧已触发防爆盾，直接安全等待并传输，不再重复计时
    LDA !ShieldActive
    BNE .wait_msu_late

    LDY #$0048          
.wait_msu_data:
    BIT !MSU_STAT         
    BPL .msu_ready      
    DEY                 
    BNE .wait_msu_data  

    ; === 触发整次传输级防爆盾 (切片循环内绝不提前卸盾) ===
    LDA #$8F            
    STA !INIDISP         
    STZ !HDMAEN         
    LDA #$01
    STA !ShieldActive
    
.wait_msu_late:
    BIT !MSU_STAT
    BMI .wait_msu_late 

.msu_ready:
    LDA #$01               
    STA !MDMAEN         

.do_breathe:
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

    LDA !ShieldActive
    BNE .wait_pal_late

    LDY #$0048          
.wait_msu_pal:
    BIT !MSU_STAT
    BPL .pal_ready
    DEY
    BNE .wait_msu_pal

    ; === 触发整次传输级防爆盾 ===
    LDA #$8F            
    STA !INIDISP
    STZ !HDMAEN
    LDA #$01
    STA !ShieldActive
    
.wait_pal_late:
    BIT !MSU_STAT
    BMI .wait_pal_late

.pal_ready:
    LDA #$01
    STA !MDMAEN
    RTS

; === 统一卸盾：整次传输结束后对齐 VBlank 安全重开 HDMA ===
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
; =========================================
handle_input:
    SEP #$20
    LDA !JOY1H      
    STA $0020       
    EOR $0026       
    AND $0020       
    PHA             
    LDA $0020       
    STA $0026       
    PLA             
    
    AND #$10        
    BNE .check_pause_state
    JMP .done       
    
.check_pause_state:
    LDA !IsPaused
    EOR #$01
    STA !IsPaused
    BEQ .do_resume
    JMP .do_pause
    
.do_resume:
    REP #$20
    LDA #$0005
    STA $0030
    STZ $0032

    SEP #$20
    LDA #$00
    STA $0034
    LDA !CurrentFrame_L
    STA $0035
    REP #$20
    LDA $0030
    CLC
    ADC $0034
    STA $0030

    SEP #$20
    LDA !CurrentFrame_L+1
    STA $0036
    LDA !CurrentFrame_H
    STA $0037
    REP #$20
    LDA $0032
    ADC $0036
    STA $0032

    ; 32位级联右移
    REP #$20
    LDA !CurrentFrame_H
    LSR A
    PHA
    
    LDA !CurrentFrame_L
    ROR A
    STA $0036
    
    LDA #$0000              
    ROR A
    STA $0034
    
    PLA

    LDA $0030
    CLC
    ADC $0034
    STA $0030
    LDA $0032
    ADC $0036
    STA $0032

    SEP #$20
    LDA $0030
    STA $2000           
    LDA $0031
    STA $2001           
    LDA $0032
    STA $2002           
    LDA $0033
    STA $2003           

    ; 开启 0.5秒 等待 留给 FPGA 去 SD 卡寻址
    JSR wait_half_second_routine

    SEP #$20
.wait_resume_seek:
    BIT !MSU_STAT
    BMI .wait_resume_seek

    STZ !RenderState

    REP #$10
    LDA $0009
    BNE .resume_buf1
.resume_buf0:
    LDY #$4000
    STY !VMADDL         
    BRA .resume_sync
.resume_buf1:
    LDY #$0000
    STY !VMADDL         

.resume_sync:
    REP #$20
    LDA !TickFrame
    STA !TimePool       
    STZ !TimeFrac       ; 恢复播放同步清零小数位
    SEP #$20

    LDA #$01        
    STA !StealthResume  ; 开启静默渲染护盾

.sync_spc_resume:
    LDA $2140
    CMP $2140
    BNE .sync_spc_resume
    STA !SpcLastTick    ; 刷新 SPC 基准，防 .wait_resume_seek 拖延导致首帧制式误判
    STZ !irqCounter     ; 清掉寻址期间攒下的中断帧数，防止恢复播放吞帧

    JMP .done

.do_pause:
    STZ !MSU_CTRL       ; 切断音频
    
.done:
    RTS             

; === 【0.5 秒挂机子程序】 ===
wait_half_second_routine:
    PHP                 
    SEP #$30            

    LDX #30             ; 纯粹挂机 30 帧
.wait_loop:
    WAI
    LDA !irqCounter
    BEQ .wait_loop
    STZ !irqCounter
    DEX
    BNE .wait_loop

    ; 挂机结束时刷新 SPC700 基准计数，防止首帧误判
.sync_spc:
    LDA $2140
    CMP $2140
    BNE .sync_spc
    STA !SpcLastTick
    
    PLP                 
    RTS

playtrack:
    SEP #$20
    STZ !MSU_VOL  
    LDA #!msutrack               
    STA !MSU_TRK  
    STZ !MSU_TRKH  
.wait_audio:
    LDA !MSU_STAT  
    AND #$40         
    BNE .wait_audio 
    LDA #$FF       
    STA !MSU_VOL 
    LDA #$01         
    STA !MSU_CTRL 
    RTS

; =========================================
; ★ 开机静默 998/999 轨差分测速 (与音频逻辑完全一致)
; 输出: !PlatformType (0=EMU, 1=REL, 2=MIS)
; =========================================
detect_platform:
    SEP #$20
    REP #$10

    ; 对齐到 VBlank 结束 (第 0 行起测，保证与音频指纹窗口 100% 一致)
.WaitVB:
    LDA !HVBJOY
    BPL .WaitVB
.WaitVBEnd:
    LDA !HVBJOY
    BMI .WaitVBEnd

    REP #$20
    STZ !CalibShort
    STZ !CalibLong
    STZ !CalibDelta
    STZ !PlatformType   ; 默认 0 = EMU (缺校准轨时安全回退)

    LDA #$03E6          ; Track 998 (0.25s)
    JSR measure_msu_track
    BCS .calib_done
    STX !CalibShort

    REP #$20
    LDA #$03E7          ; Track 999 (0.75s)
    JSR measure_msu_track
    BCS .calib_done
    STX !CalibLong

    ; Delta = CalibLong - CalibShort
    REP #$20
    LDA !CalibLong
    SEC
    SBC !CalibShort
    BCC .calib_done
    STA !CalibDelta

    ; 1. 优先判定 MiSTer (3000 <= CalibShort < 3750，即 $0BB8 ~ $0EA5)
    LDA !CalibShort
    CMP #$0BB8
    BCC .check_rel
    CMP #$0EA6
    BCS .check_rel
    LDA #$0002
    STA !PlatformType
    BRA .calib_done

.check_rel:
    ; 2. 判定真机烧录卡 (7850 <= Delta <= 7865，即 $1EAA ~ $1EB9)
    LDA !CalibDelta
    CMP #$1EAA
    BCC .calib_done
    CMP #$1EBA
    BCS .calib_done
    LDA #$0001
    STA !PlatformType

.calib_done:
    ; 根据 PlatformType 一次性预加载 60Hz / 50Hz 的 16.16 步进到零页
    REP #$30
    LDA !PlatformType
    AND #$0003
    ASL A
    ASL A               ; 0=EMU(0), 1=REL(4), 2=MIS(8)
    TAX
    LDA.l VideoTick_Frac, X
    STA !TickFrac60
    LDA.l VideoTick_Int, X
    STA !TickInt60
    LDA.l VideoTick_Frac+2, X
    STA !TickFrac50
    LDA.l VideoTick_Int+2, X
    STA !TickInt50

    SEP #$20
    REP #$10
    STZ !MSU_CTRL
    STZ !MSU_VOL
    RTS

; 公共 MSU-1 单轨 H-Blank 扫描线测量子程序
; 输入: 16-bit A = 目标曲目号 ($03E6 或 $03E7)
; 输出: Carry = 0 成功 (X = 16-bit 扫描线计数); Carry = 1 失败/缺轨/超时
measure_msu_track:
    REP #$30
    PHA
    SEP #$20
    STZ !MSU_CTRL
    STZ !MSU_VOL
    REP #$20
    PLA
    STA !MSU_TRK
    SEP #$20

    LDY #$0004
.wait_seek_outer:
    LDX #$FFFF
.wait_seek:
    LDA !MSU_STAT
    BIT #$40
    BEQ .seek_done
    DEX
    BNE .wait_seek
    DEY
    BNE .wait_seek_outer
    BRA .fail

.seek_done:
    LDA !MSU_STAT
    BIT #$08
    BNE .fail

    LDA #$01
    STA !MSU_CTRL

    LDX #$FFFF
.wait_play_start:
    LDA !MSU_STAT
    BIT #$10
    BNE .play_started
    DEX
    BNE .wait_play_start
    BRA .fail

.play_started:
.sync_h1:
    LDA !HVBJOY
    BIT #$40
    BNE .sync_h1
.sync_h2:
    LDA !HVBJOY
    BIT #$40
    BEQ .sync_h2

    LDX #$0000

.measure_loop:
.wait_h_low:
    LDA !MSU_STAT
    BIT #$10
    BEQ .measure_done
    LDA !HVBJOY
    BIT #$40
    BNE .wait_h_low

.wait_h_high:
    LDA !MSU_STAT
    BIT #$10
    BEQ .measure_done
    LDA !HVBJOY
    BIT #$40
    BEQ .wait_h_high

    INX
    CPX #$6000
    BCC .measure_loop

.fail:
    STZ !MSU_CTRL
    SEC
    RTS

.measure_done:
    STZ !MSU_CTRL
    CLC
    RTS

; =========================================
; 硬件初始化系列
; =========================================
init:
    STZ !MDMAEN
    STZ !HDMAEN
    STZ $4310
    STZ $4311
    STZ $4312
    STZ $4313
    STZ $4314
    STZ $4320
    STZ $4321
    STZ $4322
    STZ $4323
    STZ $4324
    STZ $4330
    STZ $4331
    STZ $4332
    STZ $4333
    STZ $4334
    STZ $4340
    STZ $4341
    STZ $4342 
    STZ $4343
    STZ $4344
    STZ $4350
    STZ $4351
    STZ $4352 
    STZ $4353
    STZ $4354
    STZ $4360
    STZ $4361
    STZ $4362
    STZ $4363
    STZ $4364
    RTS

waitvblank:
.loop1:
    LDA !HVBJOY
    AND #$80 
    BNE .loop1
.loop2:
    LDA !HVBJOY
    AND #$80
    BEQ .loop2
    RTS

init2:
    SEP #$20
    REP #$10
    STZ !NMITIMEN
    LDA #$FF
    STA $4201
    STZ $4202
    STZ $4203
    STZ $4204
    STZ $4205
    STZ $4206
    STZ $4207
    STZ $4208
    STZ $4209
    STZ $420A
    STZ !MDMAEN
    STZ !HDMAEN
    STZ !MEMSEL 
    LDA #$8F
    STA !INIDISP
    STZ $2101
    STZ $2102
    STZ $2103
    STZ $2104
    STZ !BGMODE
    STZ $2106
    STZ !BG1SC
    STZ $2108
    STZ $2109
    STZ $210a
    STZ !BG12NBA
    STZ $210c
    STZ $210d
    STZ $210e
    STZ $210f
    STZ $2110
    STZ $2111
    STZ $2112
    STZ $2113
    STZ $2114
    LDA #$80
    STA !VMAIN
    STZ !VMADDL
    STZ $2117
    STZ $211A
    LDA #$01
    STA $211B 
    STZ $211C
    STZ $211D
    STZ $211E
    STZ $211F
    STZ $2120
    STZ !CGADD
    STZ $2123
    STZ $2124
    STZ $2125
    STZ $2126
    STZ $2127
    STZ $2128
    STZ $2129
    STZ $212A
    STZ $212B
    STZ !TM
    STZ !TS
    STZ $212E
    STZ $212F
    STZ !CGWSEL
    STZ $2131
    LDA #$E0
    STA !COLDATA
    STZ $2133
    RTS

; =========================================
; APU 声卡物理锁解除 + 2kHz 自由计时器
; =========================================
init_apu:
    PHP                 
    REP #$20            
    SEP #$10            

    LDA #$BBAA          
.WaitBoot:
    CMP $2140
    BNE .WaitBoot
    
    LDA #$0200          
    STA $2142
    LDX #$01            
    STX $2141
    LDX #$CC            
    STX $2140
.WaitEcho:
    CPX $2140
    BNE .WaitEcho

    SEP #$20            
    LDX #$00            
    LDY #43             
.TransferLoop:
    LDA.l spc_code, X   
    STA $2141           
    STX $2140           
.WaitCounter:
    CPX $2140
    BNE .WaitCounter    
    INX
    DEY
    BNE .TransferLoop

    REP #$20            
    LDA #$0200          
    STA $2142
    SEP #$20            
    STZ $2141           
    LDX $2140
    INX
    INX
    STX $2140           
.WaitExecute:
    CPX $2140
    BNE .WaitExecute

    PLP                 
    RTS

spc_code:
    db $8F, $0C, $F2   ; MOV $F2, #$0C (DSP MVOLL)
    db $8F, $7F, $F3   ; MOV $F3, #$7F
    db $8F, $1C, $F2   ; MOV $F2, #$1C (DSP MVOLR)
    db $8F, $7F, $F3   ; MOV $F3, #$7F
    db $8F, $6C, $F2   ; MOV $F2, #$6C (DSP FLG)
    db $8F, $00, $F3   ; MOV $F3, #$00 (解除静音)
    ; 启动 Timer 0 (8000Hz / 4 = 2000Hz, 0.5ms/格) 并实时输出到 $2140
    db $8F, $00, $F1   ; MOV $F1, #$00 (停止定时器)
    db $8F, $04, $FA   ; MOV $FA, #$04 (T0TARGET = 4 -> 2kHz)
    db $8F, $01, $F1   ; MOV $F1, #$01 (启动 Timer 0)
    db $E8, $00        ; MOV A, #$00
    db $C4, $F4        ; MOV $F4, A    (APUIO0 = 0)
    ; .loop:
    db $F8, $FD        ; MOV X, $FD    (读取并自动清零 T0OUT)
    db $F0, $FC        ; BEQ .loop
    ; .inc_loop:
    db $BC             ; INC A
    db $1D             ; DEC X
    db $D0, $FC        ; BNE .inc_loop
    db $C4, $F4        ; MOV $F4, A    (输出累计值到 $2140)
    db $2F, $F4        ; BRA .loop

; =========================================
; 其余原装子程序 (HDMA / 特效数据等)
; =========================================
hdma:
    SEP #$20 
    REP #$10
    STZ !NMITIMEN
    STZ !MDMAEN
    STZ !HDMAEN
    
    LDX #$0000
    STX !VMADDL
    LDA #$09
    STA $0010
    LDX #hdma1_data
    LDA #$C1       
    STX $000B
    STA $000A 
    LDX #$0000
    STX $000E
    LDA #$18
    STA $000D
    JSR runhdma

    LDX #$3F80
    STX !VMADDL
    LDA #$01
    STA $0010
    LDX #hdma2_data
    LDA #$C1  
    STX $000B
    STA $000A 
    LDX #$0100 
    STX $000E
    LDA #$18
    STA $000D
    JSR runhdma

    LDX #$7F80
    STX !VMADDL
    LDA #$01
    STA $0010
    LDX #hdma3_data
    LDA #$C1  
    STX $000B
    STA $000A 
    LDX #$0020 
    STX $000E
    LDA #$18
    STA $000D
    JSR runhdma

    LDX #$0000
    STX $2102
    LDA #$08
    STA $0010
    LDX #hdma1_data
    LDA #$C1  
    STX $000B
    STA $000A 
    LDX #$0220 
    STX $000E
    LDA #$04
    STA $000D
    JSR runhdma
    RTS

runhdma:
    REP #$10
    SEP #$20
    LDA $0010
    STA $4300
    LDA $000D
    STA $4301
    LDA $000A
    LDX $000B
    STX $4302
    STA $4304
    LDX $000E
    STX $4305
    LDA #$01
    STA !MDMAEN
    RTS

init3:
    SEP #$20
    REP #$10
    STZ !MDMAEN
    STZ !HDMAEN
    
    LDA #$00
    STA $4310
    STA $4311
    LDA #$C1       
    LDY #hdma4_data
    STY $4312
    STA $4314
    
    LDA #$00
    STA $4320
    LDA #$07
    STA $4321
    LDA #$C1      
    LDY #hdma5_data
    STY $4322
    STA $4324
    
    LDA #$03
    STA $4330
    LDA #$0D 
    STA $4331
    LDA #$C1       
    LDY #hdma6_data
    STY $4332
    STA $4334
    
    LDX #$00B9
    STX !VTIMEL
    LDA #$21
    STA !NMITIMEN
    LDA #$0E
    STA !HDMAEN
    RTS

init4:
    SEP #$20                
    REP #$10              
    LDA #$13               
    STA !BGMODE  
    LDA #$3C         
    STA !BG1SC  
    LDA #$00     
    STA !BG12NBA  
    LDA #$01      
    STA !TM 
    STA !TS 
    LDA #$20       
    STA $2125  
    LDA #$10   
    STA $2126 
    LDA #$EF     
    STA $2127
    LDA #$40      
    STA !CGWSEL 
    STZ !CGADD
    LDA #$0F     
    STA !INIDISP 
    RTS 

msuinit:
    SEP #$20
    REP #$10
    LDX #$0000
    STX !MSU_STAT
    STX !MSU_ID
.wait:
    BIT !MSU_STAT
    BMI .wait
    LDX #$0000
    STX !VMADDL
    LDA #$04
    STA $0009
    STA !BG12NBA
    LDX #!MSU_DATA
    STX $4302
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
; 强制 ROM 体积对齐到 256KB (262,144 字节)
; =========================================
org $C3FFFF
db $00
