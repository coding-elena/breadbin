; fetch: get a page of a web server on port 80, or 443 for https
;
;   fetch [http[s]://]<address>[/page]
;                          GET /page (or /) from <address>, the page goes
;                          to stdout
;
; The network is the Hayes modem line (wifitcpser/tcpser or a real modem) on
; /dev/ttyS0, as for screen: fetch dials ATDT"<address>:80" (for https
; ATDS"<address>:443": the modem does the TLS, as Zimodem and wifitcpser
; do; the quotes keep the T or S out of the address). On a UP9600 line
; the modem is a WiFi SIXFOUR card: ATDT<address>:80, no quotes, and no
; https; the same for the modem in an Ultimate 64 or Ultimate-II. It waits for CONNECT, sends a minimal HTTP/1.0 request and copies what comes back
; to stdout, as it is (headers included), until the modem reports
; NO CARRIER (the server closed the connection). The NO CARRIER itself
; is not printed. If the line is silent for IDLE_TICKS (about 30 s) the
; call is hung up (+++, ATH), as screen does.
;
; The line is open with O_NONBLOCK and in binary mode (conmode 2 on its
; descriptor), as in screen. Both end with the process.
;
; The U64 disk's fetch (assembled with UCI) has no modem: the Ultimate
; opens the TCP connection itself (ucinet.s, when the kernel found its
; command interface at boot), and the page ends when the server closes
; it. No https: no Ultimate firmware does TLS.
;
; Exit codes: 0 the page was read, 1 usage, no modem, line error,
; connection failed or timed out.
;
; vibed by Lenu

.include "../../include/breadbin.inc"
.import eprint, argn, perr
.ifdef UCI
.import uci_open, uci_read, uci_write, uci_close, uci_err
UBUF   = 512            ; read at once from the Ultimate
.endif

TTY_ON = $02A7          ; bit 6 set = a Hayes modem answered AT at boot
PLAIN  = $18            ; bit 4 a WiFi SIXFOUR, bit 3 an Ultimate's
GUARD  = 70             ; jiffies of silence around +++ (more than 1 s)
BUFSZ  = 64
STEP   = 5              ; jiffies slept when the line has nothing
DIAL_TICKS = 600        ; 600 * STEP jiffies: about 60 s to connect
IDLE_TICKS = 300        ; about 30 s of silence after the last data
MAXLEN = 60             ; longest address
MAXARG = 200            ; longest address and page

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
        jsr scheme
        ldy #0              ; its length: 1 to MAXLEN
@len:   lda (ptr),y
        beq @end
        cmp #'/'
        beq @end            ; the page starts here
        iny
        cpy #MAXLEN+1
        bcc @len
        bcs @use            ; too long
@end:   tya
        beq @use            ; empty
        sty alen
@pl:    lda (ptr),y         ; the page's length: the rest (0: none given)
        beq @pe
        iny
        cpy #MAXARG+1
        bcc @pl
        bcs @use            ; too long
@pe:    tya
        sec
        sbc alen
        sta plen
.ifdef UCI
        lda TTY_ON          ; the Ultimate's command interface, found at boot
        and #TTY_UCI
        bne @on
        lda #<s_ucioff
        ldx #>s_ucioff
        jmp fail
@on:    lda secure
        beq @host
        lda #<s_notls
        ldx #>s_notls
        jmp fail
@host:  ldy #0              ; cmd = the address, 0-terminated
@hc:    lda (ptr),y
        sta cmd,y
        iny
        cpy alen
        bne @hc
        lda #0
        sta cmd,y
        setr0 cmd
        lda #80
        ldx #0
        jsr uci_open
        bcc request
        pha                 ; "fetch: <why>" (unknown host, ...)
        lda #<s_pre
        ldx #>s_pre
        jsr eprint
        pla
        jsr uci_err
        jsr eprint
        lda #<s_nlz
        ldx #>s_nlz
        jmp fail
.else
        bit TTY_ON          ; a modem line only (bit 6 -> V)
        bvs @modem
        lda #<s_nomodem
        ldx #>s_nomodem
        jmp fail
@modem: lda TTY_ON
        and #PLAIN
        sta six
        beq @dev
        lda secure
        beq @dev
        lda #<s_notls
        ldx #>s_notls
        jmp fail
@dev:   setr0 s_dev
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

; --- dial: ATDT"<address>:80" CR, or ATDS"<address>:443" CR
        ldy #4
@pf:    lda s_dial,y
        sta cmd,y
        dey
        bpl @pf
        lda secure
        beq @hh
        lda #'S'
        sta cmd+3
@hh:    ldx #5
        lda six
        beq @q
        dex                 ; (over the quote)
@q:     ldy #0
@cp:    lda (ptr),y
        sta cmd,x
        inx
        iny
        cpy alen
        bne @cp
        ldy #s_80n - s_80
        lda six
        bne @sf
        ldy #0
        lda secure
        beq @sf
        ldy #s_443 - s_80
@sf:    lda s_80,y
        sta cmd,x
        inx
        iny
        cmp #13
        bne @sf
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
        bne request         ; the CONNECT line is complete
        ldx #1
        stx bol
@nx:    iny
        cpy n
        bne @p
        jmp @rd
@bad:   lda #<s_nocon
        ldx #>s_nocon
        jmp fail

.endif

; --- connected: the request
request:
        lda #<s_get
        ldy #>s_get
        ldx #s_get_n
        jsr putp
        ldx plen
        bne @page
        lda #<s_slash       ; no page: the root one
        ldy #>s_slash
        inx
        bne @sp
@page:  ldy ptr+1
        lda ptr
        clc
        adc alen
        bcc @sp
        iny
@sp:    jsr putp
        lda #<s_host
        ldy #>s_host
        ldx #s_host_n
        jsr putp
        lda ptr
        ldy ptr+1
        ldx alen
        jsr putp
        lda #<s_end
        ldy #>s_end
        ldx #s_end_n
        jsr putp

.ifdef UCI
; --- the page: as it comes, until the server closes the connection
        settmo IDLE_TICKS
urecv:  setr0 ubuf
        lda #<UBUF
        sta r1
        lda #>UBUF
        sta r1+1
        jsr uci_read
        bcs ufin            ; closed: the end
        sta r1
        stx r1+1
        ora r1+1
        bne @gd
        jsr tick            ; nothing yet
        bcs @idle
        lda #STEP
        ldx #0
        jsr SYS_SLEEP
        jmp urecv
@gd:    setr0 ubuf          ; -> stdout
        lda #1
        jsr SYS_WRITE
        settmo IDLE_TICKS
        jmp urecv
@idle:  jsr uci_close
        jsr nl
        lda #<s_notime
        ldx #>s_notime
        jmp fail
ufin:   jsr uci_close
        jsr nl              ; the page may not end with a newline
        lda #0
        jmp SYS_EXIT

.else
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

.endif

; fail: the message at A/X on stderr, exit code 1
fail:   jsr eprint
        lda #1
        jmp SYS_EXIT

; ---------------------------------------------------------------------
.ifndef UCI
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

.endif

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

.ifndef UCI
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

.endif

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

; scheme: skip http:// or https:// at ptr; secure = 1 for https
scheme: lda #0
        sta secure
        tay
@a:     lda (ptr),y
        cmp s_http,y
        bne @no
        iny
        cpy #4
        bne @a
        lda (ptr),y
        cmp #'s'
        bne @b
        inc secure
        iny
@b:     ldx #0
@c:     lda (ptr),y
        cmp s_css,x
        bne @no
        iny
        inx
        cpx #3
        bne @c
        tya
        clc
        adc ptr
        sta ptr
        bcc @r
        inc ptr+1
@r:     rts
@no:    lda #0
        sta secure
        rts

; putp: X bytes at A/Y -> the line
putp:   sta r0
        sty r0+1
        stx r1
        lda #0
        sta r1+1
.ifdef UCI
        jmp uci_write
.else
        lda fd
        jmp SYS_WRITE
.endif

.ifndef UCI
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

.endif

; ---------------------------------------------------------------------
.segment "RODATA"
s_dev:  .byte "/dev/ttyS0", 0
s_nl:   .byte 10
pat:    .byte "NO CARRIER"
PATLEN = * - pat
s_get:  .byte "GET "
s_get_n = * - s_get
s_slash: .byte "/"
s_host: .byte " HTTP/1.0", 13, 10, "Host: "
s_host_n = * - s_host
s_end:  .byte 13, 10, "User-Agent: breadbin", 13, 10, "Connection: close", 13, 10, 13, 10
s_end_n = * - s_end
s_dial: .byte "ATDT", $22
s_80:   .byte ":80", $22, 13
s_443:  .byte ":443", $22, 13
s_80n:  .byte ":80", 13
s_http: .byte "http"
s_css:  .byte "://"
s_esc:  .byte "+++"
s_ath:  .byte "ATH", 13
s_usage: .byte "usage: fetch [http[s]://]<address>[/page]", 10, 0
s_nomodem: .byte "fetch: no modem on /dev/ttyS0", 10, 0
.ifdef UCI
s_notls: .byte "fetch: no https over UCI", 10, 0
s_ucioff: .byte "fetch: UCI disabled: turn on the Ultimate's command interface", 10, 0
s_pre:  .byte "fetch: ", 0
s_nlz:  .byte 10, 0
.else
s_notls: .byte "fetch: https needs a TLS modem", 10, 0
.endif
s_line: .byte "fetch: the line failed", 10, 0
s_nocon: .byte "fetch: connection failed", 10, 0
s_notime: .byte "fetch: timed out", 10, 0

.segment "BSS"
ibuf:   .res BUFSZ
cmd:    .res MAXLEN+11
fd:     .res 1
alen:   .res 1          ; length of the address
six:    .res 1          ; not 0: a WiFi SIXFOUR or an Ultimate
secure: .res 1          ; 1 = https
plen:   .res 1          ; length of the page, with its /
n:      .res 1          ; bytes read while dialing
tot:    .res 1          ; bytes in ibuf while receiving
m:      .res 1          ; bytes of "NO CARRIER" matched at the end
bol:    .res 1          ; at the start of a line
inl:    .res 1          ; inside the CONNECT line
tmolo:  .res 1
tmohi:  .res 1
.ifdef UCI
ubuf:   .res UBUF
.endif
tmp:    .res 1