; fetch: get the root page of a web server on port 80
;
;   fetch <address>        GET / from <address>, the page goes to stdout
;
; The network is the Hayes modem line (wifitcpser/tcpser or a real modem) on
; /dev/ttyS0, as for screen: fetch dials ATDT <address>:80, waits for
; CONNECT, sends a minimal HTTP/1.0 request and copies what comes back
; to stdout, as it is (headers included), until the modem reports
; NO CARRIER (the server closed the connection). The NO CARRIER itself
; is not printed. If the line is silent for IDLE_TICKS (about 30 s) the
; call is hung up (+++, ATH), as screen does.
;
; The line is open with O_NONBLOCK and in binary mode (conmode 2 on its
; descriptor), as in screen. Both end with the process.
;
; Exit codes: 0 the page was read, 1 usage, no modem, line error,
; connection failed or timed out.
;
; vibed by Lenu

.include "../../include/breadbin.inc"
.import eprint, argn, perr

TTY_ON = $02A7          ; bit 6 set = a Hayes modem answered AT at boot
GUARD  = 70             ; jiffies of silence around +++ (more than 1 s)
BUFSZ  = 64
STEP   = 5              ; jiffies slept when the line has nothing
DIAL_TICKS = 600        ; 600 * STEP jiffies: about 60 s to connect
IDLE_TICKS = 300        ; about 30 s of silence after the last data
MAXLEN = 60             ; longest address

.macro setr0 lbl
        lda #<lbl
        sta r0
        lda #>lbl
        sta r0+1
.endmacro

.macro settmo n
        lda #<n
        sta tmolo
        lda #>n
        sta tmohi
.endmacro

.segment "ZEROPAGE"
ptr:    .res 2          ; the address argument

.segment "CODE"
start:  lda argc
        cmp #2
        bcs @arg
@use:   lda #<s_usage
        ldx #>s_usage
        jmp fail
@arg:   lda #1
        jsr argn
        sta ptr
        stx ptr+1
        ldy #0              ; its length: 1 to MAXLEN
@len:   lda (ptr),y
        beq @end
        iny
        cpy #MAXLEN+1
        bcc @len
        bcs @use            ; too long
@end:   tya
        beq @use            ; empty
        sty alen
        bit TTY_ON          ; a modem line only (bit 6 -> V)
        bvs @modem
        lda #<s_nomodem
        ldx #>s_nomodem
        jmp fail
@modem: setr0 s_dev
        lda #O_RDWR | O_NONBLOCK
        jsr SYS_OPEN
        bcc @open
@err:   ldx #<s_dev         ; "fetch: /dev/ttyS0: message"
        ldy #>s_dev
        jsr perr
        lda #1
        jmp SYS_EXIT
@open:  sta fd
        lda #$82            ; the line in binary mode: every byte as it is
        ldx fd
        jsr SYS_CONMODE
        bcs @err            ; EBUSY: another program has it
        jsr drain           ; what is left in the ring is not an answer

; --- dial: ATDT <address>:80 CR
        lda #'A'
        sta cmd
        lda #'T'
        sta cmd+1
        lda #'D'
        sta cmd+2
        lda #'T'
        sta cmd+3
        ldy #0
@cp:    lda (ptr),y
        sta cmd+4,y
        iny
        cpy alen
        bne @cp
        lda #':'
        sta cmd+4,y
        lda #'8'
        sta cmd+5,y
        lda #'0'
        sta cmd+6,y
        lda #13
        sta cmd+7,y
        tya
        clc
        adc #8
        tax
        lda #<cmd
        ldy #>cmd
        jsr putp

; --- wait for CONNECT: look at the first letter of each line: C is
; CONNECT (it counts when its line ends), N (NO CARRIER, NO ANSWER, NO
; DIALTONE), B (BUSY) and E (ERROR) are failures. The echo of the command
; starts with A and is ignored.
        settmo DIAL_TICKS
        lda #1
        sta bol             ; at the start of a line
        lda #0
        sta inl             ; inside the CONNECT line
@rd:    ldx #0
        jsr rdat
        bcc @got
        cmp #EAGAIN
        bne @lerr           ; the line failed
        jsr tick
        bcs @tmo
        lda #STEP
        ldx #0
        jsr SYS_SLEEP
        jmp @rd
@lerr:  lda #<s_line
        ldx #>s_line
        jmp fail
@tmo:   jsr hangup
        lda #<s_notime
        ldx #>s_notime
        jmp fail
@got:   beq @lerr           ; an empty read: the line is gone
        sta n
        ldy #0
@p:     lda ibuf,y
        cmp #13
        beq @eol
        cmp #10
        beq @eol
        ldx inl
        bne @nx             ; the rest of the CONNECT line
        ldx bol
        beq @nx             ; not at the start of a line
        ldx #0
        stx bol
        cmp #'C'
        beq @c
        cmp #'N'
        beq @bad
        cmp #'B'
        beq @bad
        cmp #'E'
        beq @bad
        bne @nx
@c:     lda #1
        sta inl
        bne @nx
@eol:   ldx inl
        bne @conn           ; the CONNECT line is complete
        ldx #1
        stx bol
@nx:    iny
        cpy n
        bne @p
        jmp @rd
@bad:   lda #<s_nocon
        ldx #>s_nocon
        jmp fail

; --- connected: the request
@conn:  lda #<s_get
        ldy #>s_get
        ldx #s_get_n
        jsr putp
        lda ptr
        ldy ptr+1
        ldx alen
        jsr putp
        lda #<s_end
        ldy #>s_end
        ldx #s_end_n
        jsr putp

; --- the page: ibuf[0..m-1] holds the m last bytes that may be the start
; of the modem's "NO CARRIER" (they are not written until it is known
; that they are not); a new read goes after them
        lda #0
        sta m
        settmo IDLE_TICKS
recv:   ldx m
        jsr rdat
        bcc @got
        cmp #EAGAIN
        beq @wt
        jmp @fin            ; the line failed: that is the end
@wt:    jsr tick
        bcc @sl
        jmp @idle           ; (too far for a branch)
@sl:    lda #STEP
        ldx #0
        jsr SYS_SLEEP
        jmp recv
@got:   bne @gd
        jmp @fin            ; an empty read
@gd:    clc
        adc m
        sta tot             ; the bytes in ibuf now
        settmo IDLE_TICKS
        ldy m
@p:     lda ibuf,y
        ldx m
        cmp pat,x
        bne @mis
        inx
        stx m
        cpx #PATLEN
        beq @done
        bne @nx
@mis:   ldx #0              ; no match: start again, maybe from this byte
        cmp pat
        bne @z
        inx
@z:     stx m
@nx:    iny
        cpy tot
        bne @p
        lda tot             ; write all but the m held back
        sec
        sbc m
        beq @held
        jsr wout
@held:  ldx m               ; ibuf[0..m-1] = the start of the pattern
        beq @again
@h:     dex
        lda pat,x
        sta ibuf,x
        txa
        bne @h
@again: jmp recv

@done:  tya                 ; NO CARRIER ends at ibuf[y]: write what is
        sec                 ; before it (y - 9 bytes), the carrier is gone
        sbc #PATLEN-1
        beq @out
        jsr wout
@out:   lda #STEP           ; the rest of the modem's message is on its
        ldx #0              ; way: it must not stay in the ring
        jsr SYS_SLEEP
        jsr drain
        jmp finish

@idle:  lda m               ; silence: flush, hang up, report
        beq @hang
        jsr wout
@hang:  jsr hangup
        jsr drain
        jsr nl
        lda #<s_notime
        ldx #>s_notime
        jmp fail

@fin:   lda m               ; the line ended: flush what was held back
        beq @hang2
        jsr wout
@hang2: jsr hangup
        jsr drain
        ; fall through

finish: jsr nl              ; the page may not end with a newline
        lda #$80            ; the line cooked again
        ldx fd
        jsr SYS_CONMODE
        lda fd
        jsr SYS_CLOSE
        lda #0
        jmp SYS_EXIT

; fail: the message at A/X on stderr, exit code 1
fail:   jsr eprint
        lda #1
        jmp SYS_EXIT

; ---------------------------------------------------------------------
; rdat: X = offset; read what waits on the line, at most BUFSZ - X bytes,
; into ibuf + X. C clear: A = the count (0: nothing more, ever); C set:
; A = the error (EAGAIN: nothing now)
rdat:   txa
        clc
        adc #<ibuf
        sta r0
        lda #>ibuf
        adc #0
        sta r0+1
        stx tmp
        lda #BUFSZ
        sec
        sbc tmp
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_READ
        bcs @r
        lda r1
@r:     rts

; nl: a newline -> stdout
nl:     setr0 s_nl
        lda #1
        sta r1
        lda #0
        sta r1+1
        lda #1
        jmp SYS_WRITE

; wout: A = a count: ibuf[0..A-1] -> stdout
wout:   sta r1
        lda #0
        sta r1+1
        setr0 ibuf
        lda #1
        jmp SYS_WRITE

; drain: read and drop all that waits on the line
drain:  setr0 ibuf
        lda #BUFSZ
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_READ
        bcs @r
        lda r1
        bne drain
@r:     rts

; tick: one step of the timeout. C set when it has run out
tick:   lda tmolo
        bne @l
        lda tmohi
        beq @out
        dec tmohi
@l:     dec tmolo
        clc
        rts
@out:   sec
        rts

; putp: X bytes at A/Y -> the line
putp:   sta r0
        sty r0+1
        stx r1
        lda #0
        sta r1+1
        lda fd
        jmp SYS_WRITE

; hangup: +++ between two guard times, then ATH CR
hangup: jsr guard
        lda #<s_esc
        ldy #>s_esc
        ldx #3
        jsr putp
        jsr guard
        lda #<s_ath
        ldy #>s_ath
        ldx #4
        jsr putp
guard:  lda #GUARD
        ldx #0
        jmp SYS_SLEEP

; ---------------------------------------------------------------------
.segment "RODATA"
s_dev:  .byte "/dev/ttyS0", 0
s_nl:   .byte 10
pat:    .byte "NO CARRIER"
PATLEN = * - pat
s_get:  .byte "GET / HTTP/1.0", 13, 10, "Host: "
s_get_n = * - s_get
s_end:  .byte 13, 10, "Connection: close", 13, 10, 13, 10
s_end_n = * - s_end
s_esc:  .byte "+++"
s_ath:  .byte "ATH", 13
s_usage: .byte "usage: fetch <address>", 10, 0
s_nomodem: .byte "fetch: no modem on /dev/ttyS0", 10, 0
s_line: .byte "fetch: the line failed", 10, 0
s_nocon: .byte "fetch: connection failed", 10, 0
s_notime: .byte "fetch: timed out", 10, 0

.segment "BSS"
ibuf:   .res BUFSZ
cmd:    .res MAXLEN+8
fd:     .res 1
alen:   .res 1          ; length of the address
n:      .res 1          ; bytes read while dialing
tot:    .res 1          ; bytes in ibuf while receiving
m:      .res 1          ; bytes of "NO CARRIER" matched at the end
bol:    .res 1          ; at the start of a line
inl:    .res 1          ; inside the CONNECT line
tmolo:  .res 1
tmohi:  .res 1
tmp:    .res 1