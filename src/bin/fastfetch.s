; fastfetch: two-column dynamic system info for c64 breadbin
.include "../../include/breadbin.inc"
.include "../../include/version.inc"
.import print, newline, print_dec, print_dec_w, pw_find_uid, pw_name
.importzp lp1

; tty_on lives in the kernel's LOWDATA ($02A7, first variable of tty.s):
; bit 7 set = a 6551 ACIA (SwiftLink / Turbo232) was found at boot.
; Check the link map if LOWDATA ever gets another variable before it.
TTY_ON = $02A7

; C128 keyboard register (VIC-IIe): its low 3 bits keep what is written, in
; C64 mode too (the MMU and the C128 KERNAL are hidden there). A C64 has no
; register here: it always reads $FF
C128_KBD = $d02f

VIC_CTRL1  = $d011              ; bit 7: bit 8 of the raster line
VIC_RASTER = $d012
PAL_LINE   = 288                ; PAL has lines up to 311, NTSC up to 262
VIDEO_WAIT = 12                 ; jiffies to look for it (about 10 frames)

.segment "CODE"
start:
        ; --- Machine: C128 or C64 ---
        ldx #0
        php
        sei                     ; (nothing else may touch it meanwhile)
        ldy C128_KBD
        lda #$f8
        sta C128_KBD
        lda C128_KBD
        sty C128_KBD            ; as it was
        plp
        cmp #$f8
        bne @not128
        inx
@not128:
        stx is128

        ; --- CPU / accelerator detection ---
        jsr detect_cpu

        ; --- Video standard ---
        jsr detect_video

        ; 1. Pre-gather dynamic system data into variables/buffers

        ; --- UID & Username ---
        jsr SYS_GETUID
        sta uid
        jsr pw_find_uid
        lda #0                  ; carry is clobbered by the time we print,
        rol a                   ; so remember it: 1 = no passwd entry
        sta nouser

        ; --- Uptime ---
        jsr SYS_TIME            ; A/X/Y = jiffies
        sta t
        stx t+1
        sty t+2
        lda #60
        jsr div24
        lda #60
        jsr div24
        lda rem
        sta secs
        lda #60
        jsr div24
        lda rem
        sta mins
        lda t
        ldx t+1
        sta hours
        stx hours+1

        ; --- Memory Info ---
        lda #<meminfo_buf
        sta r0
        lda #>meminfo_buf
        sta r0+1
        jsr SYS_MEMINFO

        ; --- Theme ---
        lda #<s_theme_default
        ldx #>s_theme_default
        jsr copy_theme
        lda #<p_theme
        sta r0
        lda #>p_theme
        sta r0+1
        lda #O_RDONLY
        jsr SYS_OPEN
        bcs @theme_default
        sta theme_fd
        lda #<theme_name
        sta r0
        lda #>theme_name
        sta r0+1
        lda #15
        sta r1
        lda #0
        sta r1+1
        lda theme_fd
        jsr SYS_READ
        bcs @theme_close
        ldx r1
        bne @theme_read
        lda #<s_theme_default
        ldx #>s_theme_default
        jsr copy_theme
        jmp @theme_close
@theme_read:
        lda #0
        sta theme_name,x
        dex
        bmi @theme_close
        lda theme_name,x
        cmp #10
        beq @theme_trim
        cmp #13
        bne @theme_close
@theme_trim:
        lda #0
        sta theme_name,x
@theme_close:
        lda theme_fd
        jsr SYS_CLOSE
        jmp @theme_done
@theme_default:
        lda #<s_theme_default
        ldx #>s_theme_default
        jsr copy_theme
@theme_done:

        ; 2. Print row by row: logo slice + one info handler.
        ; row_idx is the only loop state (print/handlers clobber A/X/Y);
        ; it steps by 2 and indexes both row_ptrs and handlers (.word tables).
        lda #0
        sta row_idx
@row_loop:
        ldy row_idx
        lda row_ptrs,y
        ora row_ptrs+1,y
        beq @done               ; NULL pointer = end of list

        lda row_ptrs+1,y        ; left column (logo slice)
        tax
        lda row_ptrs,y
        jsr print

        lda #' '                ; gap between logo and text
        jsr SYS_PUTC

        ldy row_idx             ; right column
        lda handlers,y
        sta hptr
        lda handlers+1,y
        sta hptr+1
        jsr call_handler

        jsr newline

        inc row_idx
        inc row_idx
        jmp @row_loop

@done:
        lda #0
        jmp SYS_EXIT

call_handler:
        jmp (hptr)

; Subroutines for right-side metrics
print_username:
        lda nouser
        bne @def_user
        lda #<pw_name
        ldx #>pw_name
        jsr print
        jmp @print_at
@def_user:
        lda uid
        ldx #0
        jsr print_dec
@print_at:
        lda #<s_at_host
        ldx #>s_at_host
        jmp print

print_os:
        lda #<s_os
        ldx #>s_os
        jmp print

print_kernel:
        lda #<s_kernel
        ldx #>s_kernel
        jmp print

print_uptime_str:
        lda #<s_up_prefix
        ldx #>s_up_prefix
        jsr print
        lda hours
        ldx hours+1
        jsr print_dec
        lda #<s_hours_mins
        ldx #>s_hours_mins
        jsr print
        lda mins
        jsr two_digits
        lda #<s_mins_suffix
        ldx #>s_mins_suffix
        jmp print

print_shell:
        lda #<s_shell
        ldx #>s_shell
        jmp print

print_res:
        lda #<s_res
        ldx #>s_res
        jsr print
        lda #<s_ntsc
        ldx #>s_ntsc
        ldy is_pal
        beq @p
        lda #<s_pal
        ldx #>s_pal
@p:     jmp print

print_theme:
        lda #<s_theme
        ldx #>s_theme
        jsr print
        lda #<theme_name
        ldx #>theme_name
        jmp print

print_cpu:
        lda cpu_type
        beq @plain_c64
        cmp #1
        beq @c128_slow
        cmp #2
        beq @c128_fast
        cmp #3
        beq @u64
        ; type 4 = Elite-II / C64 Ultimate speed table
        lda #<s_cpu_u64e
        ldx #>s_cpu_u64e
        jsr print
        jmp @print_mhz
@u64:   lda #<s_cpu_u64
        ldx #>s_cpu_u64
        jsr print
        jmp @print_mhz
@c128_fast:
        lda #<s_cpu128_fast
        ldx #>s_cpu128_fast
        jmp print
@c128_slow:
        lda #<s_cpu128
        ldx #>s_cpu128
        jmp print
@plain_c64:
        lda #<s_cpu
        ldx #>s_cpu
        jmp print
@print_mhz:
        lda cpu_mhz
        ldx #0
        jsr print_dec
        lda #<s_mhz
        ldx #>s_mhz
        jmp print

; is_pal = 1 if the raster gets to PAL_LINE within VIDEO_WAIT jiffies, else 0.
; (The KERNAL's own flag, $02A6, is not set by the first ROM revision.)
detect_video:
        lda #0
        sta is_pal
        jsr SYS_TIME            ; A = low byte of the jiffies
        sta video_t
@look:  php
        sei                     ; the two halves must be of the same line
        lda VIC_CTRL1
        ldx VIC_RASTER
        and VIC_CTRL1           ; bit 7 set before and after
        plp
        and #$80
        beq @next
        cpx #<PAL_LINE
        bcs @pal
@next:  jsr SYS_TIME
        sec
        sbc video_t
        cmp #VIDEO_WAIT
        bcc @look
        rts
@pal:   inc is_pal
        rts

; Determine the CPU family and configured clock without measuring time.
; cpu_type: 0=C64, 1=C128 slow, 2=C128 fast, 3=U64, 4=U64E/Elite-II.
detect_cpu:
        lda is128
        beq @check_u64
        lda $d030               ; C128 CLKRATE bit 0: 0=1MHz, 1=2MHz
        and #$01
        beq @c128_slow
        lda #2
        sta cpu_type
        lda #2
        sta cpu_mhz
        rts
@c128_slow:
        lda #1
        sta cpu_type
        lda #1
        sta cpu_mhz
        rts

@check_u64:
        lda $df1d               ; UCI identification register
        cmp #$c9
        beq @uci_found
        cmp #$49               ; firmware 3.15+: IRQ-enabled identity
        bne @plain
@uci_found:
        ; UCI presence proves Ultimate-family hardware, not the exact model.
        ; Query $04/$28 to distinguish the 48MHz U64 from Elite-II/C64U.
        jsr uci_get_model
        lda is_u64
        bne @read_u64_speed
        ; Older firmware may not return model text. A live $D031 is
        ; additional evidence of U64-family turbo hardware.
        lda $d031
        cmp #$ff
        beq @plain
        lda #1
        sta is_u64
@read_u64_speed:
        lda $d031               ; valid only in register-controlled Turbo mode
        cmp #$ff
        beq @u64_default
        and #$0f
        tax
        lda is_u64e
        beq @u64_table
        lda u64e_speed_table,x
        sta cpu_mhz
        lda #4
        sta cpu_type
        rts
@u64_table:
        lda u64_speed_table,x
        sta cpu_mhz
        lda #3
        sta cpu_type
        rts
@u64_default:
        ; Model known, but turbo register unavailable: report nominal 1MHz.
        lda #1
        sta cpu_mhz
        lda is_u64e
        beq :+
        lda #4
        bne :++
:       lda #3
:       sta cpu_type
        rts
@plain:
        lda #0
        sta cpu_type
        lda #1
        sta cpu_mhz
        rts

; UCI CTRL_CMD_GET_HWINFO: target $04, command $28.
; Firmware 3.15+ returns the model name as ASCII in the response FIFO.
; Every wait is bounded so a missing/disabled UCI cannot hang fastfetch.
uci_get_model:
        lda #0
        sta is_u64
        sta is_u64e
        ldx #$ff
@idle_wait:
        lda $df1c
        and #$30
        beq @send
        dex
        bne @idle_wait
        rts
@send:
        lda #$04
        sta $df1d
        lda #$28
        sta $df1d
        lda #$01                ; PUSH_CMD
        sta $df1c

        ldx #$ff
@reply_wait:
        lda $df1c
        and #$30
        cmp #$20                ; DATA_LAST
        beq @read_reply
        cmp #$30                ; DATA_MORE
        beq @read_reply
        dex
        bne @reply_wait
        rts

@read_reply:
        ldy #0
@read_data:
        lda $df1c
        and #$80                ; DATA_AV
        beq @reply_done
        lda $df1e
        cpy #23
        bcs @read_data          ; drain excess bytes, don't overflow buffer
        sta model_buf,y
        iny
        bne @read_data
@reply_done:
        lda #0
        sta model_buf,y         ; terminate the returned ASCII model name
        ; Drain the status FIFO too (normally "00,OK").
@drain_status:
        lda $df1c
        and #$40                ; STAT_AV
        beq @ack
        lda $df1f
        jmp @drain_status
@ack:
        lda #$02                ; DATA_ACC: release response/status queues
        sta $df1c

        ; Identify the U64 family from "ULTIMATE 64".
        ldx #0
        ldy #0
@scan_u64:
        cpx #23
        bcs @scan_elite_start
        lda model_buf,x
        beq @scan_elite_start
        cmp u64_sig,y
        beq @u64_match
        ldy #0
        cmp u64_sig
        bne @next_u64
        iny
        jmp @next_u64
@u64_match:
        iny
        cpy #11
        beq @u64_found
@next_u64:
        inx
        jmp @scan_u64
@u64_found:
        lda #1
        sta is_u64

        ; Only the explicit ELITE-II model name selects the 64MHz table.
@scan_elite_start:
        ldx #0
        ldy #0
@scan_elite:
        cpx #23
        bcs @model_done
        lda model_buf,x
        beq @model_done
        cmp elite_sig,y
        beq @elite_match
        ldy #0
        cmp elite_sig
        bne @next_elite
        iny
        jmp @next_elite
@elite_match:
        iny
        cpy #8
        beq @elite_found
@next_elite:
        inx
        jmp @scan_elite
@elite_found:
        lda #1
        sta is_u64e
@model_done:
        rts

print_serial:
        bit TTY_ON
        bpl @off
        lda #<s_ser_on
        ldx #>s_ser_on
        jmp print
@off:   lda #<s_ser_off
        ldx #>s_ser_off
        jmp print

print_mem_str:
        lda #<s_mem_prefix
        ldx #>s_mem_prefix
        jsr print
        lda meminfo_buf+1
        sec
        sbc meminfo_buf
        jsr kb_print
        lda #<s_slash
        ldx #>s_slash
        jsr print
        lda meminfo_buf+1
        jsr kb_print
        lda #<s_kb
        ldx #>s_kb
        jmp print

print_reu_str:
        lda meminfo_buf+2
        beq @no_reu
        lda #<s_reu_prefix
        ldx #>s_reu_prefix
        ldy meminfo_buf+5
        cpy #2
        bne @reu_p
        lda #<s_geo_prefix
        ldx #>s_geo_prefix
@reu_p:
        jsr print
        lda meminfo_buf+2
        ldx #0
        stx tmp
        ldy #6
@m_l:
        asl a
        rol tmp
        dey
        bne @m_l
        ldx tmp
        ldy #0
        jsr print_dec_w
        lda #<s_kb
        ldx #>s_kb
        jsr print
@no_reu:
        rts

kb_print:
        lsr a
        lsr a
        ldx #0
        ldy #0
        jmp print_dec_w

two_digits:
        cmp #10
        bcs @td_ok
        pha
        lda #'0'
        jsr SYS_PUTC
        pla
@td_ok:
        ldx #0
        jmp print_dec

div24:  sta dv
        lda #0
        ldx #24
@l:     asl t
        rol t+1
        rol t+2
        rol a
        bcs @s
        cmp dv
        bcc @n
@s:     sbc dv
        inc t
@n:     dex
        bne @l
        sta rem
        rts

copy_theme:
        sta lp1
        stx lp1+1
        ldy #0
@copy:
        lda (lp1),y
        sta theme_name,y
        beq @done
        iny
        bne @copy
@done:
        rts

.segment "RODATA"
; Logo lines (19 characters wide)
l_00: .byte "     $$$$$$        ", 0
l_01: .byte "  ,$$$$$$$$$       ", 0
l_02: .byte "  $$$'      $$$$$$$", 0
l_03: .byte " $$$$       $$$$$  ", 0
l_04: .byte "$$$$        $$$$   ", 0
l_05: .byte "$$$$               ", 0
l_06: .byte "$$$$        ;;;;   ", 0
l_07: .byte " $$$$       ;;;;;  ", 0
l_08: .byte "  $$$.      ;;;;;;;", 0
l_09: .byte "  '$$$$$$$$$       ", 0
l_10: .byte "     $$$$$$        ", 0

row_ptrs:
        .word l_00, l_01, l_02, l_03, l_04
        .word l_05, l_06, l_07, l_08, l_09, l_10
        .word 0

; One handler per logo row (same index as row_ptrs)
handlers:
        .word print_username, print_os, print_kernel, print_uptime_str
        .word print_shell, print_res, print_theme, print_cpu
        .word print_mem_str, print_serial, print_reu_str

s_at_host:    .byte "@breadbin", 0
s_os:         .byte "OS: breadbin ", BB_VERSION, 0
s_kernel:     .byte "Kern: ", KERNEL_VERSION, "-breadbin", 0
s_up_prefix:  .byte "Uptime: ", 0
s_hours_mins: .byte "h ", 0
s_mins_suffix:.byte "m", 0
s_shell:      .byte "Shell: sh ", SH_VERSION, 0
s_res:        .byte "Res: 40x25", 0
s_pal:        .byte " PAL", 0
s_ntsc:       .byte " NTSC", 0
s_theme:      .byte "Theme: ", 0
s_theme_default:.byte "green", 0
p_theme:      .byte "/etc/theme", 0
s_cpu:        .byte "CPU: 6510 @ 1.0MHz", 0
s_cpu128:     .byte "CPU: 8502 @ 1.0MHz", 0
s_cpu128_fast:.byte "CPU: 8502 @ 2.0MHz (fast)", 0
s_cpu_u64:    .byte "CPU: U64 @ ", 0
s_cpu_u64e:   .byte "CPU: U64E @ ", 0
s_mhz:        .byte "MHz", 0
u64_sig:      .byte "ULTIMATE 64", 0
elite_sig:    .byte "ELITE-II", 0
u64_speed_table:
        .byte 1,2,3,4,5,6,8,10,12,14,16,20,24,32,40,48
u64e_speed_table:
        .byte 1,2,3,4,6,8,10,12,14,16,20,24,32,40,48,64
s_ser_on:     .byte "Serial: 6551 ACIA", 0
s_ser_off:    .byte "Serial: no card", 0
s_mem_prefix: .byte "Memory: ", 0
s_slash:      .byte " / ", 0
s_kb:         .byte "k", 0
s_reu_prefix: .byte "REU: ", 0
s_geo_prefix: .byte "GeoRAM: ", 0

.segment "BSS"
uid:         .res 1
is128:       .res 1
is_pal:      .res 1
video_t:     .res 1
cpu_type:    .res 1
cpu_mhz:     .res 1
is_u64:      .res 1
is_u64e:     .res 1
model_buf:   .res 24
nouser:      .res 1
hptr:        .res 2
row_idx:     .res 1
t:           .res 3
dv:          .res 1
rem:         .res 1
secs:        .res 1
mins:        .res 1
hours:       .res 2
tmp:         .res 1
meminfo_buf: .res 8
theme_fd:    .res 1
theme_name:  .res 16