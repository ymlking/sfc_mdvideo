; ==============================================================
; 24kHz 立体声 BRR 流式驱动 (12槽/8上限缓冲 + 双层尾块防越界 + ADSR软淡入)
; 编译器: Asar 1.8.1 (由主程序 incsrc "spc.asm" 直接嵌入)
; 端口约定:
;   $2140 ($F4) : 握手 / $FF 开始收块 / $FE 停播并重置 / $00 结算就绪
;   $2141 ($F5) : 读=FREE_SLOTS(0..8), 写=字节0
;   $2142 ($F6) : 读=bit7 Ready / bit0 Playing, 写=字节1
;   $2143 ($F7) : 读=已播 22ms 槽位计数(硬件时钟锁), 写=字节2
; ==============================================================

spc_init_driver:
    SEP #$20
    REP #$10
    jsr spc_wait_boot

    ldx #spc_driver_end-spc_driver      ; Get spc driver size in bytes
    ldy #$0400
    jsr spc_begin_upload   

-
    phx : tyx
    lda.l spc_driver+$4, x
    plx
    jsr spc_upload_byte
    dex
    bne -

    SEP #$20
    REP #$10

    ldy #$0400
    jsr spc_execute
    rts

spc_wait_boot:
    lda #$AA
    -   cmp $2140
        bne -

    sta $2140

    lda #$BB
    -   cmp $2141
        bne -

    rts

spc_begin_upload:
    sty $2142

    ; Send command
    lda $2140
    clc
    adc #$22
    bne +
        inc
    +
    sta $2141
    sta $2140

    ; Wait for acknowledgement
    -   cmp $2140
        bne -

    ; Initialize index
    ldy.w #0

    rts

spc_upload_byte:
    sta $2141

    ; Signal that it's ready
    tya
    sta $2140
    iny

    ; Wait for acknowledgement
    -   cmp $2140
        bne -

    rts

spc_execute:
    sty $2142

    stz $2141

    lda $2140
    clc
    adc #$22
    sta $2140

    ; Wait for acknowledgement
    -   cmp $2140
        bne -

    ldy #$0000
    sty $2142
    sty $2140
    rts

spc_driver:
arch spc700-inline
!SAMPLEHDR = $0200
!SAMPLEBUF = $1000

!SAMPLEBUFSIZE #= !BLOCK_SIZE*12
!SAMPLEBUFLEFT = $1000
!SAMPLEBUFRIGHT = $8000
!SAMPLEBLOCKSIZE = !BLOCK_SIZE
!PITCH #= $1000*(!SAMPLERATE/32000)

!SAMPLEBUFEND_LEFT #= ($1000+!SAMPLEBUFSIZE)
!SAMPLEBUFEND_RIGHT #= ($8000+!SAMPLEBUFSIZE)
!SAMPLEBUF_KON_SAFE #= ($1000+(!BLOCK_SIZE*2))

!BUFPTR = $10
!BUFPTRRIGHT = $14

!SAMPLEBUFEND_LEFT_ZP = $32
!KON_SAFE_ZP = $34

!KEYON_WAIT = $40
!CHUNK_END = $42
!TRANSFER_PTR = $44
!USED_SLOTS = $46
!FREE_SLOTS = $47
!PLAYED_TICKS = $48          ; 22ms 硬件时钟累计计数 (输出至 $F7)
!ENV_CHECK_CD = $4a
!TMP3 = $4c
!BUFTMP = $ea

macro movwi(addr, val)
    mov a, #<val>&$ff
    mov <addr>, a
    mov a, #<val>>>8
    mov <addr>+1, a
endmacro

macro movdsp(reg, val)
    mov $f2, #<reg>
    mov $f3, #(<val>&$ff)
endmacro

org $0400
spc_init:
    %movwi(!SAMPLEHDR, $1000)
    %movwi(!SAMPLEHDR+2, $1000)
    %movwi(!SAMPLEHDR+4, $8000)
    %movwi(!SAMPLEHDR+6, $8000)
    %movwi(!SAMPLEBUFEND_LEFT_ZP, !SAMPLEBUFEND_LEFT)
    %movwi(!KON_SAFE_ZP, !SAMPLEBUF_KON_SAFE)
    %movwi(!BUFPTR, !SAMPLEBUF)
    %movwi(!BUFPTRRIGHT, !SAMPLEBUFRIGHT)

    mov $f0, #$0a
    mov $f1, #$00

    %movdsp($6c, $60) ; FLG - 初始化期间保持静音并禁用 Echo
    %movdsp($4c, $00) ; Clear KON
    %movdsp($5c, $ff) ; Key-off all voices
    mov y, #$20
-   dbnz y, -         ; 等待 S-DSP 锁存 KOF
    %movdsp($5c, $00) ; Release KOFF
    %movdsp($4d, $00) ; Clear EON
    %movdsp($3d, $00) ; Clear noise enable
    %movdsp($7d, $00) ; Echo buffer size to $00 (4 bytes)
    %movdsp($6d, $03) ; Echo buffer to $0300
    %movdsp($5d, $02) ; DIR - Set sample table to $0200
    %movdsp($2c, $00) ; EVOLL
    %movdsp($3c, $00) ; EVOLR
    %movdsp($2d, $00) ; PMON
    %movdsp($0d, $00) ; EFB
    %movdsp($0c, $7f) ; MVOLL
    %movdsp($1c, $7f) ; MVOLR

    %movdsp($00, $7f) ; Left Voice 0
    %movdsp($01, $00)
    %movdsp($02, !PITCH)
    %movdsp($03, !PITCH>>8)
    %movdsp($05, $fd) ; ADSR 开启, Attack=13 (约12ms软淡入), Decay=7
    %movdsp($06, $e0) ; Sustain Level=100%, Sustain Rate=0 (满音量无限保持)
    %movdsp($07, $7f)
    %movdsp($04, $00)

    %movdsp($10, $00) ; Right Voice 1
    %movdsp($11, $7f)
    %movdsp($12, !PITCH)
    %movdsp($13, !PITCH>>8)
    %movdsp($15, $fd) ; ADSR 开启, Attack=13 (约12ms软淡入), Decay=7
    %movdsp($16, $e0) ; Sustain Level=100%, Sustain Rate=0 (满音量无限保持)
    %movdsp($17, $7f)
    %movdsp($14, $01)

    mov $fa, #!SPC_DIVIDER
    mov $f1, #$00

    mov a, $fd
    mov !KEYON_WAIT, #$05        ; 预缓冲 5 块 (110ms) 后起播，彻底防止欠载错位
    mov !USED_SLOTS, #$00
    mov !FREE_SLOTS, #$08
    mov !PLAYED_TICKS, #$00
    mov !ENV_CHECK_CD, #$00

    call ClearBuffers            ; 清零双声道 12 槽 ARAM 并预置尾块闭环与永久护栏块
    %movdsp($6c, $20)            ; 全部就绪后再解除 DSP 静音

    mov $f4, #$00
    mov $f5, #$08
    mov $f6, #$80
    mov $f7, #$00

.mainloop:
    ; --- 1. 起播后根据 Timer 0 (22ms) 释放槽位并推进硬件时钟锁 ---
    cmp !KEYON_WAIT, #$00
    bne .calc_slots

    mov a, $fd
    beq .check_env_guard
    mov !BUFTMP, a

    clrc
    adc a, !PLAYED_TICKS
    mov !PLAYED_TICKS, a
    mov $f7, a                   ; $2143 实时输出已播 22ms 槽位数

    mov a, !USED_SLOTS
    setc
    sbc a, !BUFTMP
    bcs +
    mov a, #$00
+   mov !USED_SLOTS, a

.check_env_guard:
    movw ya, $10
    cmpw ya, !KON_SAFE_ZP
    bne .calc_slots

    mov a, !ENV_CHECK_CD
    beq .do_env_check
    dec !ENV_CHECK_CD
    bra .calc_slots

.do_env_check:
    mov $f2, #$08                ; V0ENVX
    mov a, $f3
    bne .check_v1_guard
    %movdsp($4c, $01)
    mov y, #$10
-   dbnz y, -
    %movdsp($4c, $00)
    mov !ENV_CHECK_CD, #$40

.check_v1_guard:
    mov $f2, #$18                ; V1ENVX
    mov a, $f3
    bne .calc_slots
    %movdsp($4c, $02)
    mov y, #$10
-   dbnz y, -
    %movdsp($4c, $00)
    mov !ENV_CHECK_CD, #$40

    ; --- 2. 检查暂停/复位命令 ($FE)，再计算空槽 ---
.calc_slots:
    mov a, $f4
    cmp a, #$fe
    bne .no_reset_cmd

    ; 执行停播 + 重置指针与计时器
    %movdsp($4c, $00)            ; 先清除 KON
    %movdsp($5c, $03)            ; KOF Voice 0 & 1
    mov y, #$20
-   dbnz y, -                    ; 等待 >=64 SPC 周期让 S-DSP 完成静音
    %movdsp($5c, $00)            ; 释放 KOF
    mov $f1, #$00                ; 停 Timer 0
    mov a, $fd                   ; 清残留计数
    call ClearBuffers            ; 清空旧残音并重新预置尾块闭环与永久护栏块
    %movwi(!BUFPTR, !SAMPLEBUF)
    %movwi(!BUFPTRRIGHT, !SAMPLEBUFRIGHT)
    mov !KEYON_WAIT, #$05        ; 预缓冲 5 块 (110ms) 后起播，与冷启动及 5 块静音对齐
    mov !USED_SLOTS, #$00
    mov !FREE_SLOTS, #$08
    mov !PLAYED_TICKS, #$00
    mov !ENV_CHECK_CD, #$00
    mov $f5, #$08
    mov $f6, #$00
    mov $f7, #$00
    mov $f4, #$fe                ; 回显 $FE
-   mov a, $f4
    cmp a, #$fe
    beq -                        ; 等 CPU 撤掉 $FE
    mov $f4, #$00
    jmp .mainloop

.no_reset_cmd:
    mov a, #$08
    setc
    sbc a, !USED_SLOTS
    bcs +
    mov a, #$00
+   mov !FREE_SLOTS, a
    mov $f5, a

    cmp !FREE_SLOTS, #$00
    bne .ready_to_receive

    mov a, #$00
    cmp !KEYON_WAIT, #$00
    bne +
    or a, #$01
+   mov $f6, a
    mov $f4, #$00                ; 通知 CPU：状态端口已更新完毕
    jmp .mainloop

.ready_to_receive:
    mov a, #$80
    cmp !KEYON_WAIT, #$00
    bne +
    or a, #$01
+   mov $f6, a
    mov $f4, #$00                ; 通知 CPU：状态端口已更新完毕

    mov a, $f4
    cmp a, #$ff
    beq +
    jmp .mainloop
+
    ; --- 3. 收到 $FF：立刻拉低 Ready 并回显 $FF，进入全闭环接收 ---
    mov $f6, #$00
    mov $f4, #$ff

    ; 接收左声道 (297B = 189 + 108)
    movw ya, $10
    movw !TRANSFER_PTR, ya
    mov !CHUNK_END, #!CHUNK1
    call recv_chunk
if !CHUNK2 > 0
    mov !CHUNK_END, #!CHUNK2
    call recv_chunk
endif
    movw ya, !TRANSFER_PTR
    movw $10, ya
    cmpw ya, !SAMPLEBUFEND_LEFT_ZP
    bne .recv_right
    mov a, (!SAMPLEBUFEND_LEFT-9)    ; 收完左声道立刻补 END|LOOP，不等右声道
    or a, #$03
    mov (!SAMPLEBUFEND_LEFT-9), a

.recv_right:
    ; 接收右声道 (297B = 189 + 108)
    movw ya, $14
    movw !TRANSFER_PTR, ya
    mov !CHUNK_END, #!CHUNK1
    call recv_chunk
if !CHUNK2 > 0
    mov !CHUNK_END, #!CHUNK2
    call recv_chunk
endif
    movw ya, !TRANSFER_PTR
    movw $14, ya

    ; --- 4. 环形回绕与首次起播 ---
    movw ya, $10
    cmpw ya, !SAMPLEBUFEND_LEFT_ZP
    bne .not_end

    mov a, (!SAMPLEBUFEND_RIGHT-9)
    or a, #$03
    mov (!SAMPLEBUFEND_RIGHT-9), a

    %movwi($10, $1000)
    %movwi($14, $8000)

.not_end:
    mov a, !USED_SLOTS
    cmp a, #$08
    bcs +
    inc !USED_SLOTS
+
    cmp !KEYON_WAIT, #$00
    beq .done_keyon
    dec !KEYON_WAIT
    bne .done_keyon
    %movdsp($4c, $03)
    mov y, #$20
-   dbnz y, -                    ; 等待 S-DSP 锁存 KON
    %movdsp($4c, $00)            ; 清除 KON 防止后续误触发
    mov !ENV_CHECK_CD, #$40      ; 冷却期内禁止 .do_env_check 误重打 KON
    mov $f1, #$01
    mov a, $fd

.done_keyon:
    jmp .mainloop

; ==============================================================
; 3 字节打包流水线接收子程序 (3× 循环展开 SMC 优化: 46.3 cyc / 3B ≈ 66 KB/s)
; ==============================================================
recv_chunk:
    ; 写入 3× 展开的基址 (ptr+0 与 ptr+1)
    mov a, !TRANSFER_PTR
    mov .st0a+1, a : mov .st1a+1, a
    mov .st0b+1, a : mov .st1b+1, a
    mov .st0c+1, a : mov .st1c+1, a
    mov a, !TRANSFER_PTR+1
    mov .st0a+2, a : mov .st1a+2, a
    mov .st0b+2, a : mov .st1b+2, a
    mov .st0c+2, a : mov .st1c+2, a

    clrc
    mov a, !TRANSFER_PTR
    adc a, #$01
    mov .st2a+1, a : mov .st2b+1, a : mov .st2c+1, a
    mov a, !TRANSFER_PTR+1
    adc a, #$00
    mov .st2a+2, a : mov .st2b+2, a : mov .st2c+2, a

    mov y, #$00
.wait_pkt:
    ; --- 包 0 (44 cyc) ---
    cmp y, $f4
    bne .wait_pkt
    mov a, $f5 : mov x, $f6
.st0a: mov $1000+y, a
    mov a, $f7 : mov $f4, y
    inc y
.st2a: mov $1001+y, a
    mov a, x
.st1a: mov $1000+y, a
    inc y : inc y

    ; --- 包 1 (44 cyc) ---
.wait_pkt1:
    cmp y, $f4
    bne .wait_pkt1
    mov a, $f5 : mov x, $f6
.st0b: mov $1000+y, a
    mov a, $f7 : mov $f4, y
    inc y
.st2b: mov $1001+y, a
    mov a, x
.st1b: mov $1000+y, a
    inc y : inc y

    ; --- 包 2 (44 cyc + 循环判定 7 cyc) ---
.wait_pkt2:
    cmp y, $f4
    bne .wait_pkt2
    mov a, $f5 : mov x, $f6
.st0c: mov $1000+y, a
    mov a, $f7 : mov $f4, y
    inc y
.st2c: mov $1001+y, a
    mov a, x
.st1c: mov $1000+y, a
    inc y : inc y

    cmp y, !CHUNK_END
    bne .wait_pkt

    mov a, !CHUNK_END
    mov y, #$00
    addw ya, !TRANSFER_PTR
    movw !TRANSFER_PTR, ya
    ret

; 清零左右声道 12 槽 ARAM 缓冲 (各清 14 页 = 3584B，覆盖 3564B + 护栏块)
ClearBuffers:
    %movwi(!TRANSFER_PTR, !SAMPLEBUFLEFT)
    call .clear_14pages
    %movwi(!TRANSFER_PTR, !SAMPLEBUFRIGHT)
    call .clear_14pages
    mov a, #$03
    mov (!SAMPLEBUFEND_LEFT-9), a   ; 预置左声道尾块 END|LOOP
    mov (!SAMPLEBUFEND_RIGHT-9), a  ; 预置右声道尾块 END|LOOP
    mov (!SAMPLEBUFEND_LEFT), a     ; 永久防越界静音护栏块 ($1DEC: $03 + 8×$00)
    mov (!SAMPLEBUFEND_RIGHT), a    ; 永久防越界静音护栏块 ($8DEC: $03 + 8×$00)
    ret

.clear_14pages:
    mov x, #$0e
    mov a, #$00
    mov y, #$00
.clr_loop:
    mov (!TRANSFER_PTR)+y, a
    dbnz y, .clr_loop
    inc !TRANSFER_PTR+1
    dec x
    bne .clr_loop
    ret

arch 65816
spc_driver_end: