; stty: the serial line's speed
;
;   stty [-F dev]          shows it: "speed 9600 baud; line: modem"
;   stty [-F dev] speed    sets it: 300, 600, 1200, 2400, 4800, 9600
;   stty [-F dev] sane     puts the line back to cooked mode
;
; The terminal is that of the standard input, or dev (/dev/ttyS0). It only
; changes this end: a modem or a terminal at the other end must be set to the
; same speed. What is waiting to be sent goes out first, at the old speed.
; The console has no speed: "console", and setting one is an error.
.include "../../include/breadbin.inc"
.import argn, perr, print, eprint, print_dec, parse_dec
idx   = $23
fd    = $24
new   = $25             ; the speed code to set
op    = $26
tries = $27             ; 2 bytes
TRIES = 600             ; jiffies: 10 s for the send ring to empty

.segment "CODE"
        lda #0
        sta fd
        lda #1
        sta idx
        jsr argn
        bcs @sh
        sta $30
        stx $31
        lda #<s_f
        sta $32
        lda #>s_f
        sta $33
        jsr SYS_STRCMP
        bne @args
        lda #2
        jsr argn
        bcs @usage
        ldy #O_RDWR
        jsr SYS_OPENDIE
        sta fd
        lda #3
        sta idx
@args:  lda idx
        jsr argn
        bcs @sh
        sta $30             ; one operand, the last argument
        stx $31
        ldy idx
        iny
        cpy argc
        bne @usage
        lda #<s_sane
        sta $32
        lda #>s_sane
        sta $33
        jsr SYS_STRCMP
        bne @num
        lda #$80
        ldx fd
        jsr SYS_CONMODE
        bcs @err
        bcc @ok
@sh:    jmp @show
@num:   lda idx
        jsr argn
        jsr parse_dec
        bcs @usage
        ldy #5
@f:     cmp sp_lo,y
        bne @fn
        pha
        txa
        cmp sp_hi,y
        beq @set
        pla
@fn:    dey
        bpl @f
        lda #EINVAL
        bne @err
@set:   pla
        sty new
        jsr get
        bcs @err
        and #$07            ; what waits goes out at the old speed: "set" it
        jsr set             ; until that is possible ...
        bcs @err
        lda #4              ; ... and the last byte leaves the chip
        ldx #0
        jsr SYS_SLEEP
        lda new
        jsr set
        bcs @err
@ok:    lda #0
        jmp SYS_EXIT
@usage: lda #<s_usage
        ldx #>s_usage
        jsr eprint
        lda #1
        jmp SYS_EXIT
@err:   ldx #0
        ldy #0
        jsr perr
        lda #1
        jmp SYS_EXIT

@show:  lda fd
        jsr SYS_ISATTY      ; X = 0: the console
        bcs @notty
        txa
        bne @line
        lda #<s_con
        ldx #>s_con
        jsr print
        jmp @ok
@notty: lda #EINVAL
        bne @err
@line:  jsr get
        bcs @err
        pha
        lda #<s_speed
        ldx #>s_speed
        jsr print
        pla
        pha
        and #$07
        tay
        lda sp_hi,y
        tax
        lda sp_lo,y
        jsr print_dec
        lda #<s_baud
        ldx #>s_baud
        jsr print
        pla
        lsr a
        lsr a
        lsr a
        lsr a
        tay
        lda k_lo-1,y
        ldx k_hi-1,y
        jsr print
        jmp @ok

; get: A = speed code + kind * 16, or carry set and an error
get:    lda #$80 | CM_GET
        ldx fd
        jmp SYS_CONMODE

; set: the speed code in A, once nothing waits to be sent
set:    ora #$80 | CM_SPEED
        sta op
        lda #<TRIES
        sta tries
        lda #>TRIES
        sta tries+1
@l:     lda op
        ldx fd
        jsr SYS_CONMODE
        bcc @r
        cmp #EAGAIN
        bne @e
        lda #1
        ldx #0
        jsr SYS_SLEEP
        lda tries
        bne @d
        dec tries+1
        bmi @t
@d:     dec tries
        jmp @l
@t:     lda #EBUSY          ; the other side doesn't let us send
@e:     sec
@r:     rts

.segment "RODATA"
sp_lo:   .byte <300, <600, <1200, <2400, <4800, <9600
sp_hi:   .byte >300, >600, >1200, >2400, >4800, >9600
k_lo:    .byte <s_plain, <s_ansi, <s_modem
k_hi:    .byte >s_plain, >s_ansi, >s_modem
s_f:     .byte "-F", 0
s_sane:  .byte "sane", 0
s_con:   .byte "console", 10, 0
s_speed: .byte "speed ", 0
s_baud:  .byte " baud; line: ", 0
s_plain: .byte "terminal", 10, 0
s_ansi:  .byte "ansi terminal", 10, 0
s_modem: .byte "modem", 10, 0
s_usage: .byte "usage: stty [-F dev] [speed|sane]", 10, 0
