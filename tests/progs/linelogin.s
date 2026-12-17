; linelogin: run /bin/login on /dev/ttyS0, as init does on a terminal's line
; (init starts none on a modem line), and say when it has ended.
.include "../../include/breadbin.inc"
.import print, perr
fd = $23
.segment "CODE"
        lda #<tty
        sta r0
        lda #>tty
        sta r0+1
        lda #O_RDWR
        jsr SYS_OPEN
        bcs @err
        sta fd
        lda #<path
        sta r0
        lda #>path
        sta r0+1
        lda #<av
        sta r1
        lda #>av
        sta r1+1
        lda #0
        sta r2
        lda fd
        sta r2+1
        tax
        ldy #SP_IGNINT | SP_ERR
        jsr SYS_SPAWN
        bcs @err
        ldx #0
        jsr SYS_WAIT
        lda #<s_end
        ldx #>s_end
        jsr print
        lda #0
        jmp SYS_EXIT
@err:   ldx #0
        ldy #0
        jsr perr
        lda #1
        jmp SYS_EXIT
.segment "RODATA"
tty:    .byte "/dev/ttyS0", 0
path:   .byte "/bin/login", 0
arg0:   .byte "login", 0
av:     .word arg0, 0
s_end:  .byte "login ended", 10, 0
