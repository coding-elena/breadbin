; serecho: the serial line, every byte both ways
;
;   serecho      echoes what comes in on /dev/ttyS0, in binary mode
;   serecho r    only reads, to its standard output: into a file it makes
;                the disk and the line take turns (disk holds)
;   serecho h    hangs up (conmode 3: DTR low for half a second)
;
; A read that starts with CTRL-D ends it. "ready" goes to the line first.
.include "../../include/breadbin.inc"
.import argn, perr
fd    = $23
mode  = $24
len   = $25
.segment "CODE"
        lda #0
        sta mode
        lda #1
        jsr argn
        bcs @open
        sta r0
        stx r0+1
        ldy #0
        lda (r0),y
        sta mode
@open:  lda #<path
        sta r0
        lda #>path
        sta r0+1
        lda #O_RDWR
        jsr SYS_OPEN
        bcs @err
        sta fd
        lda mode
        cmp #'h'
        beq @hup
        lda #$82            ; binary, on the descriptor in X
        ldx fd
        jsr SYS_CONMODE
        bcs @err
        lda #<s_ready
        sta r0
        lda #>s_ready
        sta r0+1
        lda #5
        jsr wline
@read:  lda #<buf
        sta r0
        lda #>buf
        sta r0+1
        lda #128
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_READ
        bcs @err
        lda r1
        beq @read
        sta len
        lda buf
        cmp #$04
        beq @end
        lda #<buf
        sta r0
        lda #>buf
        sta r0+1
        ldx fd
        lda mode
        cmp #'r'
        bne @w
        ldx #1
@w:     lda len
        sta r1
        lda #0
        sta r1+1
        txa
        jsr SYS_WRITE
        bcs @err
        jmp @read
@end:   lda #$80            ; the line back to cooked, as screen does
        ldx fd
        jsr SYS_CONMODE
@x:     lda #0
        jmp SYS_EXIT
@hup:   lda #$83
        ldx fd
        jsr SYS_CONMODE
        bcc @x
@err:   ldx #0
        ldy #0
        jsr perr
        lda #1
        jmp SYS_EXIT

wline:  sta r1              ; A bytes at r0 to the line
        lda #0
        sta r1+1
        lda fd
        jmp SYS_WRITE
.segment "RODATA"
path:    .byte "/dev/ttyS0", 0
s_ready: .byte "ready"
.segment "BSS"
buf:     .res 128
