; at: talk to a Hayes modem on /dev/ttyS0 (mgetty, serial)
;
;   at_open            open the line (O_NONBLOCK) -> at_fd; carry set: A = error
;   at_bin, at_raw     its mode: alone on it / others may take it; carry set:
;                      A = error (EBUSY: another program has it alone)
;   at_send            A/X = a string -> the line
;   at_drain           forget what has come in
;   at_next            the next answer, waiting up to at_tmo naps of 2
;                      jiffies in all: A = O OK, E ERROR, C CONNECT, N NO
;                      CARRIER / NO ANSWER, R RING, S SWITCHING; 0: no more
;                      time. Other lines only count in at_seen
;   at_line            a whole line -> at_buf, if one is there: carry clear
;   at_class           at_buf -> A as at_next, 0: another line (Z set)
;   at_junk, at_seen   bytes no modem sends / printable ones have come
;   spd_lo, spd_hi     the speeds by code (conmode CM_SPEED)
;   at_baud            -> A/X = the line's speed, Y = its code
.include "../../include/breadbin.inc"
.export at_open, at_bin, at_raw, at_send, at_drain, at_next, at_line, at_class
.export at_fd, at_buf, at_tmo, at_junk, at_seen, at_baud, spd_lo, spd_hi
LMAX = 39
IBUF = 32

.segment "BSS"
at_fd:   .res 1
at_buf:  .res LMAX+1
at_len:  .res 1
at_tmo:  .res 1
at_junk: .res 1
at_seen: .res 1
ibuf:    .res IBUF
icnt:    .res 1         ; bytes in ibuf
inxt:    .res 1         ; the next one

.segment "CODE"
at_open:
        lda #<dev
        sta r0
        lda #>dev
        sta r0+1
        lda #O_RDWR | O_NONBLOCK
        jsr SYS_OPEN
        bcs @r
        sta at_fd
@r:     rts

at_raw: lda #$81
        .byte $2c           ; (bit abs: skips the lda)
at_bin: lda #$82
        ldx at_fd
        jmp SYS_CONMODE

at_send:
        sta r0
        stx r0+1
        jsr SYS_STRLEN
        sta r1
        lda #0
        sta r1+1
        lda at_fd
        jmp SYS_WRITE

; byte: A = the next byte that has come in; carry set: none
byte:   ldx inxt
        cpx icnt
        bcc @have
        lda #<ibuf
        sta r0
        lda #>ibuf
        sta r0+1
        lda #IBUF
        sta r1
        ldx #0
        stx r1+1
        stx inxt
        stx icnt
        lda at_fd
        jsr SYS_READ
        bcs @r
        lda r1
        sta icnt
        cmp #1              ; carry clear if nothing came
        ldx #0
        bcs @have
        sec
@r:     rts
@have:  lda ibuf,x
        inc inxt
        clc
        rts

at_drain:
        jsr byte
        bcc at_drain
        lda #0
        sta at_len
        sta at_junk
        sta at_seen
        rts

at_line:
        jsr byte
        bcs @r
        ldx at_len
        cmp #13
        beq @eol
        cmp #10
        beq @eol
        cmp #$20
        bcc @junk
        cmp #$7f
        bcs @junk
        ldy #1
        sty at_seen
        cpx #LMAX
        bcs at_line
        sta at_buf,x
        inc at_len
        bne at_line
@junk:  lda #1
        sta at_junk
        bne at_line
@eol:   txa
        beq at_line         ; an empty one
        lda #0
        sta at_buf,x
        sta at_len
        clc
@r:     rts

at_class:
        ldy #0              ; three letters each
@l:     lda words,y
        beq @r
        cmp at_buf
        bne @n
        lda words+1,y
        cmp at_buf+1
        bne @n
        lda words+2,y
        cmp at_buf+2
        bne @n
        lda words,y
        cmp #'C'
        bne @y
        lda at_buf+7        ; CONNECT, but not CONNECTED TO ...
        and #$df
        beq @c
        lda #0
        rts
@c:     lda #'C'
@y:     cmp #0
@r:     rts
@n:     iny
        iny
        iny
        bne @l

at_next:
        jsr at_line
        bcs @nap
        jsr at_class
        beq at_next
        rts
@nap:   lda at_tmo
        beq @r
        dec at_tmo
        lda #2
        ldx #0
        jsr SYS_SLEEP
        jmp at_next
@r:     rts

at_baud:
        lda #$80 | CM_GET
        ldx at_fd
        jsr SYS_CONMODE
        and #$07
        tay
        ldx spd_hi,y
        lda spd_lo,y
        rts

.segment "RODATA"
dev:    .byte "/dev/ttyS0", 0
words:  .byte "OK", 0, "ERRCONNO RINSWI", 0
spd_lo: .byte <300, <600, <1200, <2400, <4800, <9600
spd_hi: .byte >300, >600, >1200, >2400, >4800, >9600
