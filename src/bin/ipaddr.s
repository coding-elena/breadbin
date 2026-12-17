; ipaddr: the IP address of a WiFi modem (Zimodem and compatibles)
;
;   ipaddr          prints the modem's address, e.g. 192.168.1.42
;
; Asks the modem on /dev/ttyS0 with ATI2 (Zimodem: "the modem's current
; IP address"), a WiFi SIXFOUR (UP9600 line) with ATI, and prints the
; first address in its answer. The line must be a modem line (a Hayes modem answered AT at
; boot) and the modem in command mode: during a call ATI2 would go to the
; far end, so hang up first (CTRL-A h in screen).
;
; The modem in an Ultimate 64 or Ultimate-II (bit 3) has no command for it:
; ipaddr asks the Ultimate itself, through its command interface (uci.s).
; It does that without a modem line, too, if there is one.
;
; It opens the line with O_NONBLOCK (a read with nothing waiting returns
; EAGAIN) and puts it in binary mode with conmode on that descriptor
; (mode | $80, X = the descriptor), so the modem's answer is not echoed
; back to it as a cooked line would.
;
; The U64 disk's ipaddr (assembled with UCI) asks only the Ultimate, and
; only when the kernel found its command interface at boot (tty_on bit 2);
; it takes UCI for itself meanwhile (ucinet.s), so it never talks across
; a telnet or lmb using it. Messages: "UCI disabled: turn on the
; Ultimate's command interface", "UCI busy", "no answer from the Ultimate".
;
; Exit code 1, with a message, when there is no modem line, the line is
; busy (screen is running), the modem has no network (a Zimodem off WiFi
; answers 0.0.0.0: "network is down", as on Unix), answers ERROR or no
; address, or nothing at all within about 4 seconds.
;
; vibed by Lenu
;

.include "../../include/breadbin.inc"
.import print, eprint, perr, find_ip, ip_buf, uci_ip
.ifdef UCI
.import uci_claim, uci_close, uci_err
.endif

; tty_on lives in the kernel's LOWDATA ($02A7, first variable of tty.s):
; bit 6 set = a Hayes modem answered AT at boot (a modem line)
TTY_ON = $02A7
BUFSZ  = 64
LMAX   = 39             ; longest line kept ("IP ADDRESS.: 255.255.255.255")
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
.ifdef UCI
start:  lda TTY_ON
        and #TTY_UCI
        bne @on
        lda #<s_disabled
        ldx #>s_disabled
        jmp fail
@on:    jsr uci_claim       ; no other program in the middle of a command
        bcs @busy
        jsr uci_ip
        php
        pha
        jsr uci_close       ; (gives UCI back)
        pla
        plp
        bcc found
        lda #<s_ucino
        ldx #>s_ucino
        jmp fail
@busy:  pha                 ; "ipaddr: UCI busy"
        lda #<s_pre
        ldx #>s_pre
        jsr eprint
        pla
        jsr uci_err
        jsr eprint
        lda #<s_nl
        ldx #>s_nl
        jmp fail
.else
start:
        bit TTY_ON          ; a modem line only (bit 6 -> V)
        bvc @ult
        lda TTY_ON
        and #$08
        beq @open
@ult:   jsr uci_ip
        bcs @no
        jmp found
@no:    tax
        bne @mute
        bit TTY_ON
        bvs @off
        lda #<s_nomodem
        ldx #>s_nomodem
        jmp fail
@off:   lda #<s_ucioff
        ldx #>s_ucioff
        jmp fail
@mute:  lda #<s_ucino
        ldx #>s_ucino
        jmp fail
@open:  setr0 p_dev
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
        ldy #5
        setr0 s_ati2
        lda TTY_ON
        and #$10
        beq @ask
        dey
        setr0 s_ati
@ask:   sty r1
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
        beq none
.endif
found:  ldy #0              ; 0.0.0.0: the card has no network
@z:     lda ip_buf,y
        cmp s_any,y
        bne @show
        tax
        beq @down           ; both ended: the same
        iny
        bne @z
@down:  lda #<s_netdown
        ldx #>s_netdown
        jmp fail
@show:  lda #<ip_buf
        ldx #>ip_buf
        jsr print
        lda #<s_nl
        ldx #>s_nl
        jsr print
        lda #0
        jmp SYS_EXIT
.ifndef UCI
none:   lda err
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
.endif

; fail: the message at A/X on stderr, exit code 1
fail:   jsr eprint
        lda #1
        jmp SYS_EXIT
.ifndef UCI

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
        lda #<lbuf
        ldx #>lbuf
        jsr find_ip
        bcs @n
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
.endif

; ---------------------------------------------------------------------
.segment "RODATA"
.ifdef UCI
s_disabled: .byte "ipaddr: UCI disabled: turn on the Ultimate's command interface", 10, 0
s_pre:    .byte "ipaddr: ", 0
.else
p_dev:    .byte "/dev/ttyS0", 0
s_ati2:   .byte "ATI2", 13
s_ati:    .byte "ATI", 13
s_ok:     .byte "OK", 0
s_err:    .byte "ERROR", 0
s_nomodem: .byte "ipaddr: no modem on /dev/ttyS0", 10, 0
s_ucioff: .byte "ipaddr: command interface is off", 10, 0
s_error:  .byte "ipaddr: the modem said ERROR", 10, 0
s_noaddr: .byte "ipaddr: no address", 10, 0
s_noans:  .byte "ipaddr: no answer from the modem", 10, 0
.endif
s_nl:     .byte 10, 0
s_ucino:  .byte "ipaddr: no answer from the Ultimate", 10, 0
s_netdown: .byte "ipaddr: network is down", 10, 0
s_any:    .byte "0.0.0.0", 0

.segment "BSS"
.ifndef UCI
ibuf:   .res BUFSZ
lbuf:   .res LMAX+1
llen:   .res 1
iplen:  .res 1
err:    .res 1
naps:   .res 1
bi:     .res 1
fd:     .res 1
.endif
