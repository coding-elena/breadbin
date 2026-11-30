; ipaddr: the IP address of a WiFi modem (Zimodem and compatibles)
;
;   ipaddr          prints the modem's address, e.g. 192.168.1.42
;
; Asks the modem on /dev/ttyS0 with ATI2 (Zimodem: "the modem's current
; IP address") and prints the first line of its answer that is a dotted
; number. The line must be a modem line (a Hayes modem answered AT at
; boot) and the modem in command mode: during a call ATI2 would go to the
; far end, so hang up first (CTRL-A h in screen).
;
; It opens the line with O_NONBLOCK (a read with nothing waiting returns
; EAGAIN) and puts it in binary mode with conmode on that descriptor
; (mode | $80, X = the descriptor), so the modem's answer is not echoed
; back to it as a cooked line would.
;
; Exit code 1, with a message, when there is no modem line, the line is
; busy (screen is running), the modem has no network (a Zimodem off WiFi
; answers 0.0.0.0: "network is down", as on Unix), answers ERROR or no
; address, or nothing at all within about 4 seconds.
;
; vibed by Lenu
;

.include "../../include/breadbin.inc"
.import print, eprint, perr

; tty_on lives in the kernel's LOWDATA ($02A7, first variable of tty.s):
; bit 6 set = a Hayes modem answered AT at boot (a modem line)
TTY_ON = $02A7
BUFSZ  = 64
LMAX   = 23             ; longest line kept ("255.255.255.255" is 15)
NAPS   = 120            ; 2-jiffy naps: about 4 s for the whole answer

.segment "ZEROPAGE"
sp:     .res 2          ; same: the string compared

.macro setr0 lbl
        lda #<lbl
        sta r0
        lda #>lbl
        sta r0+1
.endmacro

.segment "CODE"
start:
        bit TTY_ON          ; a modem line only (bit 6 -> V)
        bvs @modem
        lda #<s_nomodem
        ldx #>s_nomodem
        jmp fail
@modem: setr0 p_dev
        lda #O_RDWR | O_NONBLOCK
        jsr SYS_OPEN
        bcs @err
        sta fd
        tax                 ; binary on that descriptor: every byte as it
        lda #$82            ; is, no echo (EBUSY while screen has the line)
        jsr SYS_CONMODE
        bcc @drain
@err:   ldx #<p_dev         ; "ipaddr: /dev/ttyS0: message"
        ldy #>p_dev
        jsr perr
        lda #1
        jmp SYS_EXIT
@drain: jsr rd              ; drop what was waiting before we asked
        bcc @drain
        setr0 s_ati2
        lda #5
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_WRITE
        lda #0
        sta llen
        sta iplen
        sta err
        lda #NAPS
        sta naps
@loop:  jsr rd
        bcs @nap
        ldx #0
@b:     stx bi
        lda ibuf,x
        jsr byte
        bcs done            ; OK or ERROR: the answer is complete
        ldx bi
        inx
        cpx r1
        bne @b
        jmp @loop
@nap:   lda #2
        ldx #0
        jsr SYS_SLEEP
        dec naps
        bne @loop
        ; fall through: no more is coming

; done: the address, or why there is none
done:   ldx fd              ; the line cooked again
        lda #$80
        jsr SYS_CONMODE
        lda iplen
        beq @none
        ldy #0              ; 0.0.0.0: the card has no network
@z:     lda ipbuf,y
        cmp s_any,y
        bne @show
        tax
        beq @down           ; both ended: the same
        iny
        bne @z
@down:  lda #<s_netdown
        ldx #>s_netdown
        jmp fail
@show:  lda #<ipbuf
        ldx #>ipbuf
        jsr print
        lda #<s_nl
        ldx #>s_nl
        jsr print
        lda #0
        jmp SYS_EXIT
@none:  lda err
        beq @nerr
        lda #<s_error
        ldx #>s_error
        jmp fail
@nerr:  lda naps
        beq @quiet
        lda #<s_noaddr      ; answered OK, but without an address
        ldx #>s_noaddr
        jmp fail
@quiet: lda #<s_noans
        ldx #>s_noans
        ; fall through

; fail: the message at A/X on stderr, exit code 1
fail:   jsr eprint
        lda #1
        jmp SYS_EXIT

; rd: what is waiting on the line -> ibuf, r1 = count; carry set if nothing
rd:     setr0 ibuf
        lda #BUFSZ
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_READ
        bcs @r
        lda r1
        bne @r              ; carry clear: bytes
        sec                 ; 0: end of file (hung up)
@r:     rts

; byte: A = one byte of the answer, gathered into lines. Carry set when
; the answer is complete (OK, or ERROR: err = 1)
byte:   cmp #13
        beq @eol
        cmp #10
        beq @eol
        cmp #$20
        bcc @no             ; other control codes: dropped
        ldx llen
        cpx #LMAX
        bcs @no             ; past LMAX: dropped (no address is that long)
        sta lbuf,x
        inc llen
@no:    clc
        rts
@eol:   ldx llen
        beq @no             ; an empty line (CR LF)
        lda #0
        sta lbuf,x
        sta llen
        ; fall through

; line: lbuf holds a whole line (X = its length)
line:   lda #<s_ok
        ldy #>s_ok
        jsr same
        bne @e
        sec                 ; OK: the end
        rts
@e:     lda #<s_err
        ldy #>s_err
        jsr same
        bne @ip
        inc err             ; ERROR: the end
        sec
        rts
@ip:    lda iplen           ; only the first address counts
        bne @n
        ldy #0              ; digits and dots, at least one dot
        sty tmp
@c:     lda lbuf,y
        beq @end
        cmp #'.'
        bne @d
        inc tmp
        bne @nx
@d:     cmp #'0'
        bcc @n
        cmp #'9'+1
        bcs @n
@nx:    iny
        bne @c
@end:   lda tmp
        beq @n
@cp:    lda lbuf,y          ; the NUL first, then the rest
        sta ipbuf,y
        dey
        bpl @cp
        inc iplen
@n:     clc                 ; anything else (the echoed ATI2): go on
        rts

; same: Z set if lbuf equals the NUL-terminated string at A/Y
same:   sta sp
        sty sp+1
        ldy #0
@l:     lda (sp),y
        cmp lbuf,y
        bne @r
        tax
        beq @r              ; both ended: Z set
        iny
        bne @l
@r:     rts

; ---------------------------------------------------------------------
.segment "RODATA"
p_dev:    .byte "/dev/ttyS0", 0
s_ati2:   .byte "ATI2", 13
s_ok:     .byte "OK", 0
s_err:    .byte "ERROR", 0
s_nl:     .byte 10, 0
s_nomodem: .byte "ipaddr: no modem on /dev/ttyS0", 10, 0
s_error:  .byte "ipaddr: the modem said ERROR", 10, 0
s_noaddr: .byte "ipaddr: no address", 10, 0
s_netdown: .byte "ipaddr: network is down", 10, 0
s_any:    .byte "0.0.0.0", 0
s_noans:  .byte "ipaddr: no answer from the modem", 10, 0

.segment "BSS"
ibuf:   .res BUFSZ
lbuf:   .res LMAX+1
ipbuf:  .res LMAX+1
llen:   .res 1
iplen:  .res 1
err:    .res 1
naps:   .res 1
bi:     .res 1
tmp:    .res 1
fd:     .res 1
