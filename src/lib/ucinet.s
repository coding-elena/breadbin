; ucinet: a TCP connection through the Ultimate's command interface (UCI),
; for the U64 disk's ipaddr, telnet, fetch and lmb (docs/superpowers/plans/
; 2026-12-17-u64-uci.md). One connection at a time, for one process.
;
;   uci_open    r0 = host (0-terminated), A/X = port -> carry clear:
;               connected. Carry set: A = UE_HOST, UE_REFUSED, UE_TIMEOUT,
;               UE_BUSY (another process has it), UE_OFF (UCI disabled),
;               UE_IO
;   uci_read    r0 = buffer, r1 = room -> carry clear: A/X = bytes (0:
;               none yet; at most 893 a call); carry set: the far end has
;               closed (or the connection is gone)
;   uci_write   r0 = data, r1 = length -> carry clear: A/X = bytes sent (at
;               most 892 a call); carry set: A = EPIPE
;   uci_close   closes the connection and lets another process have UCI
;   uci_claim   UCI for this process without a connection (ipaddr's
;               uci_ip): carry set: A = UE_BUSY or UE_TIMEOUT. uci_close
;               gives it back
;   uci_err     A = a UE_ code -> A/X = its text (carry clear)
;
; The network target ($03; 1541ultimate network_target.cc):
;   OPEN_TCP  $07 <port lo> <port hi> <host>: 1 byte, the socket; or none
;             and status 84 (unresolved host), 85 (no socket), 11 (connect).
;             The interface stays busy through DNS and connect: 30 s here,
;             then the command is taken back.
;   READ      $10 <s> <len lo> <len hi>: count (2 bytes) + data; count
;             $FFFF no data yet, 0 closed by the far end. Never waits.
;   WRITE     $11 <s> <data>: count (2 bytes), $FFFF an error. Waits until
;             it is sent.
;   CLOSE     $09 <s>
; Registers as uci.s: $DF1D command bytes, $DF1C = 1 pushes, 2 takes an
; answer, 4 takes the command back; $DF1C bit 7 data waits in $DF1E, bit 6
; status text in $DF1F, bits 5-4 the state (0 idle, 1 busy, 2/3 answer).
;
; One process at a time: UCI_PID (0: free) and UCI_SOCK (socket + 1, 0:
; none) are kernel bytes (tty.s, U64 build). A process that was killed
; leaves them set: the next uci_open finds it gone, takes back whatever
; command it left, and closes its socket.
.include "../../include/breadbin.inc"
.export uci_open, uci_read, uci_write, uci_close, uci_err, uci_claim
.importzp lp1
TTYON    = $02A7        ; tty_on (tty.s): bit 2, TTY_UCI, from uci_probe

UCI_CTL  = $DF1C
UCI_CMD  = $DF1D
UCI_RESP = $DF1E
UCI_STAT = $DF1F
OPENTMO  = 30*60        ; jiffies: DNS and connect
WRTMO    = 30*60        ; a write the far end doesn't take
TMO      = 60           ; anything else
RDMAX    = 893          ; one answer block (895: the firmware leaves a byte free) less the count
WRMAX    = 892          ; the command buffer (895) less $03 $11 <s>

.segment "BSS"
mypid:  .res 1
port:   .res 2
tmo:    .res 2          ; jiffies left
cnt:    .res 2          ; the answer's count
lim:    .res 2
st:     .res 2          ; the status text's first two characters

.segment "CODE"
uci_open:
        sta port
        stx port+1
        lda r0
        sta lp1
        lda r0+1
        sta lp1+1
        lda TTYON
        and #TTY_UCI
        bne @on
        lda #UE_OFF
        sec
        rts
@on:    jsr claim
        bcs @r
        lda #<OPENTMO
        ldx #>OPENTMO
        jsr settmo
        lda #$07
        jsr cmd
        lda port
        sta UCI_CMD
        lda port+1
        sta UCI_CMD
        ldy #0
@h:     lda (lp1),y
        beq @end
        sta UCI_CMD
        iny
        bne @h
@end:   sta UCI_CMD         ; (0: the firmware ends the name there anyway)
        jsr push
        bcs @tmo
        jsr rbyte           ; the socket, if any
        php
        tax
        jsr fin
        plp
        bcs @no
        inx
        stx UCI_SOCK
        clc
@r:     rts
@tmo:   jsr release
        lda #UE_TIMEOUT
        sec
        rts
@no:    jsr release
        ldx #UE_HOST        ; 84
        lda st
        cmp #'8'
        bne @c
        lda st+1
        cmp #'4'
        beq @e
@c:     ldx #UE_REFUSED     ; 11
        lda st
        cmp #'1'
        bne @io
        lda st+1
        cmp #'1'
        beq @e
@io:    ldx #UE_IO
@e:     txa
        sec
        rts

uci_read:
        jsr ptr
        lda r1+1            ; at most RDMAX
        cmp #>RDMAX
        bcc @l
        bne @max
        lda r1
        cmp #<RDMAX
        bcc @l
@max:   lda #<RDMAX
        ldx #>RDMAX
        bne @set
@l:     lda r1
        ldx r1+1
@set:   sta lim
        stx lim+1
        ldx UCI_SOCK
        beq @gone
        lda #TMO
        ldx #0
        jsr settmo
        lda #$10
        jsr cmd
        jsr sockb
        lda lim
        sta UCI_CMD
        lda lim+1
        sta UCI_CMD
        jsr push
        bcs @gone
        jsr count
        bcs @shut           ; no count: an error (the socket is not there)
        lda cnt
        and cnt+1
        cmp #$ff
        beq @none
        lda cnt
        ora cnt+1
        beq @shut           ; 0: the far end has closed
        ldy #0
@d:     jsr rbyte
        bcs @fin
        sta (lp1),y
        iny
        bne @d
        inc lp1+1
        bne @d
@fin:   jsr fin
        lda cnt
        ldx cnt+1
        clc
        rts
@none:  jsr fin
        lda #0
        tax
        clc
        rts
@shut:  jsr fin
        lda #0              ; (the firmware has closed it)
        sta UCI_SOCK
@gone:  sec
        rts

uci_write:
        jsr ptr
        ldx UCI_SOCK
        beq @err
        lda r1+1            ; at most WRMAX
        cmp #>WRMAX
        bcc @l
        bne @max
        lda r1
        cmp #<WRMAX
        bcc @l
@max:   lda #<WRMAX
        ldx #>WRMAX
        bne @set
@l:     lda r1
        ldx r1+1
@set:   sta lim
        stx lim+1
        lda #<WRTMO
        ldx #>WRTMO
        jsr settmo
        lda #$11
        jsr cmd
        jsr sockb
        ldy #0
@d:     lda lim
        ora lim+1
        beq @go
        lda (lp1),y
        sta UCI_CMD
        lda lim
        bne @n
        dec lim+1
@n:     dec lim
        iny
        bne @d
        inc lp1+1
        bne @d
@go:    jsr push
        bcs @err
        jsr count
        php
        jsr fin
        plp
        bcs @err
        lda cnt
        and cnt+1
        cmp #$ff
        beq @err
        lda cnt
        ldx cnt+1
        clc
        rts
@err:   lda #EPIPE
        sec
        rts

uci_close:
        jsr SYS_GETPID
        cmp UCI_PID
        bne @r              ; not ours: leave it
        jsr shut
        lda #0
        sta UCI_PID
@r:     clc
        rts

uci_err:
        tax
        dex
        cpx #UE_IO
        bcc @k
        ldx #UE_IO-1
@k:     lda e_lo,x
        pha
        lda e_hi,x
        tax
        pla
        clc
        rts

; claim: UCI for this process -> carry set: A = UE_BUSY or UE_TIMEOUT
uci_claim:
claim:  jsr SYS_GETPID
        sta mypid
        php
        sei
        lda UCI_PID
        beq @mine
        cmp mypid
        beq @mine
        plp
        ldx #0              ; signal 0: is it alive?
        jsr SYS_KILL
        bcc @busy
        cmp #ESRCH
        bne @busy           ; (EPERM: alive, another user's)
        php
        sei
@mine:  lda mypid
        sta UCI_PID
        plp
        jsr idle            ; a command the last owner left
        bcs @stuck
        jmp shut            ; its socket (or one of ours not closed)
@busy:  lda #UE_BUSY
        sec
        rts
@stuck: jsr release
        lda #UE_TIMEOUT
        sec
        rts

; shut: close UCI_SOCK, if there is one
shut:   ldx UCI_SOCK
        beq @r
        lda #TMO
        ldx #0
        jsr settmo
        lda #$09
        jsr cmd
        jsr sockb
        jsr push
        bcs @z
        jsr fin
@z:     lda #0
        sta UCI_SOCK
@r:     clc
        rts

release:
        lda #0
        sta UCI_PID
        rts

; idle: until the interface takes a command, an answer nobody took dropped;
; a command still running after a second is taken back. Carry set: stuck.
idle:   lda #<(2*TMO)
        ldx #0
        jsr settmo
@l:     lda UCI_CTL
        and #$30
        beq @ok
        and #$20
        beq @busy
        lda #2
        sta UCI_CTL
        bne @nap
@busy:  lda tmo
        cmp #TMO
        bne @nap
        lda #4
        sta UCI_CTL
@nap:   jsr nap
        bcc @l
        rts
@ok:    clc
        rts

; cmd: the network target and command A
cmd:    pha
        lda #$03
        sta UCI_CMD
        pla
        sta UCI_CMD
        rts

sockb:  ldx UCI_SOCK
        dex
        stx UCI_CMD
        rts

; push: send the command and wait for its answer (tmo) -> carry set: none
; came, and the command is taken back
push:   lda #1
        sta UCI_CTL
        ldy #0
@s:     lda UCI_CTL         ; most answers come at once
        and #$20
        bne @ok
        dey
        bne @s
@n:     lda UCI_CTL
        and #$20
        bne @ok
        jsr nap
        bcc @n
        lda #4
        sta UCI_CTL
        sec
        rts
@ok:    clc
        rts

; rbyte: the answer's next byte -> carry set: no more
rbyte:  bit UCI_CTL
        bpl @no
        lda UCI_RESP
        clc
        rts
@no:    sec
        rts

; count: the answer's first two bytes -> cnt; carry set: not there
count:  jsr rbyte
        bcs @r
        sta cnt
        jsr rbyte
        sta cnt+1
@r:     rts

; fin: the status text's first two characters -> st, the rest dropped; the
; answer taken
fin:    lda #0
        sta st
        sta st+1
        ldy #0
@l:     bit UCI_CTL
        bvc @acc
        lda UCI_STAT
        cpy #2
        bcs @n
        sta st,y
@n:     iny
        bne @l
@acc:   lda #2
        sta UCI_CTL
        rts

ptr:    lda r0
        sta lp1
        lda r0+1
        sta lp1+1
        rts

settmo: sta tmo
        stx tmo+1
        rts

; nap: a jiffy -> carry set: tmo has run out
nap:    lda #1
        ldx #0
        jsr SYS_SLEEP
        lda tmo
        bne @d
        dec tmo+1
@d:     dec tmo
        lda tmo
        ora tmo+1
        bne @more
        sec
        rts
@more:  clc
        rts

.segment "RODATA"
e_host: .byte "unknown host", 0
e_ref:  .byte "connection refused", 0
e_tmo:  .byte "timed out", 0
e_busy: .byte "UCI busy", 0
e_off:  .byte "UCI disabled", 0
e_io:   .byte "UCI error", 0
e_lo:   .byte <e_host, <e_ref, <e_tmo, <e_busy, <e_off, <e_io
e_hi:   .byte >e_host, >e_ref, >e_tmo, >e_busy, >e_off, >e_io
