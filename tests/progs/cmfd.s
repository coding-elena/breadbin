; cmfd: conmode on a descriptor (A = mode | $80, X = fd)
;
;   cmfd        tries it on a closed descriptor and on a file: prints
;               "cmfd: fd7: ..." and "cmfd: file: ..." with the errors,
;               then on the console (fd 1) and prints "console ok"
;   cmfd hold   opens /dev/ttyS0, puts it in binary mode and sleeps
;               until killed, holding the line (as screenw does)
.include "../../include/breadbin.inc"
.import argn, perr
.segment "CODE"
        lda #1
        jsr argn
        bcs @try
        jmp hold
@try:   lda #$81            ; fd 7: not open
        ldx #7
        jsr SYS_CONMODE
        bcc @bad
        ldx #<s_fd7
        ldy #>s_fd7
        jsr perr
        lda #<p_file        ; a file
        sta r0
        lda #>p_file
        sta r0+1
        lda #O_RDONLY
        jsr SYS_OPEN
        bcs @bad
        tax
        lda #$81
        jsr SYS_CONMODE
        bcc @bad
        ldx #<s_file
        ldy #>s_file
        jsr perr
        lda #$81            ; the console, through stdout: works
        ldx #1
        jsr SYS_CONMODE
        bcs @bad
        lda #$80
        ldx #1
        jsr SYS_CONMODE
        bcs @bad
        lda #<s_ok
        ldx #>s_ok
        jsr SYS_PRINT
        lda #0
        jmp SYS_EXIT
@bad:   lda #<s_bad
        ldx #>s_bad
        jsr SYS_PRINT
        lda #1
        jmp SYS_EXIT

hold:   lda #<p_tty
        sta r0
        lda #>p_tty
        sta r0+1
        lda #O_RDWR
        jsr SYS_OPEN
        bcs @err
        tax
        lda #$82
        jsr SYS_CONMODE
        bcs @err
        lda #<s_held
        ldx #>s_held
        jsr SYS_PRINT
@z:     lda #60
        ldx #0
        jsr SYS_SLEEP
        jmp @z
@err:   ldx #<p_tty
        ldy #>p_tty
        jsr perr
        lda #1
        jmp SYS_EXIT

.segment "RODATA"
p_file: .byte "/etc/help", 0
p_tty:  .byte "/dev/ttyS0", 0
s_fd7:  .byte "fd7", 0
s_file: .byte "file", 0
s_ok:   .byte "console ok", 10, 0
s_bad:  .byte "unexpected", 10, 0
s_held: .byte "held", 10, 0
