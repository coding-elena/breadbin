; uci_ip: the address of an Ultimate (64, II+), from its command interface
;
;   A command is written to $DF1D and pushed with $DF1C = 1; the answer
;   comes in $DF1E, its status text in $DF1F (the Ultimate's
;   uci_network_target document; 1541ultimate, network_target.cc):
;
;     $03 $05 <interface>   network, get the address: 12 bytes (address,
;                           mask, gateway), or none: no such interface
;
;   Interface 0 is the wired one; some models have WiFi as another. The
;   first that has an address counts.
;
;   Carry clear: ip_buf = the address as a string, 0.0.0.0 if no interface
;   has one. Carry set: A = 0 there is no command interface (or it is
;   turned off in the Ultimate's menu), 1 it doesn't answer.
.include "../../include/breadbin.inc"
.export uci_ip
.import ip_buf
.importzp lp1
UCI_CTL  = $DF1C        ; write: 1 push, 2 data accepted, 4 abort; read: bit 7
                        ; answer, 6 status text waiting, 5-4 the state: 0 idle,
                        ; 1 busy, 2 the answer is there, 3 a part of it
UCI_CMD  = $DF1D        ; read: $C9 ($49 with its interrupt on)
UCI_RESP = $DF1E
UCI_STAT = $DF1F
MAXIF    = 4
WAIT     = 60           ; jiffies: 1 s

.segment "BSS"
ifn:    .res 1          ; the interface
seen:   .res 1          ; one has answered
naps:   .res 1
ipb:    .res 4

.segment "CODE"
uci_ip: lda UCI_CMD
        cmp #$c9
        beq @is
        cmp #$49
        beq @is
        lda #0
        sec
        rts
@is:    lda #0
        sta ifn
        sta seen
@if:    jsr idle
        bcs @bad
        lda #$03
        sta UCI_CMD
        lda #$05
        sta UCI_CMD
        lda ifn
        sta UCI_CMD
        lda #1
        sta UCI_CTL
        lda #WAIT
        sta naps
@wait:  lda UCI_CTL
        and #$20
        bne @ans
        jsr nap
        bcc @wait
        lda #4              ; no answer: take the command back
        sta UCI_CTL
@bad:   lda #1
        sec
        rts
@ans:   ldx #0
@rd:    lda UCI_CTL
        bpl @st
        lda UCI_RESP
        cpx #4
        bcs @n              ; (the mask and the gateway)
        sta ipb,x
@n:     inx
        bne @rd
@st:    ldy #0
@sd:    bit UCI_CTL         ; the status text: the answer says enough
        bvc @acc
        lda UCI_STAT
        dey
        bne @sd
@acc:   lda #2
        sta UCI_CTL
        cpx #4
        bcc @end            ; no such interface
        inc seen
        lda ipb
        ora ipb+1
        ora ipb+2
        ora ipb+3
        bne text
        inc ifn
        lda ifn
        cmp #MAXIF
        bne @if
@end:   lda seen
        beq @bad            ; (else ipb is 0.0.0.0)

; text: ipb -> ip_buf
text:   lda #0
        sta ifn             ; the number
        sta seen            ; where in ip_buf
@n:     ldx ifn
        lda ipb,x
        ldx #0
        jsr SYS_DECSTR
        sta lp1
        stx lp1+1
        sty naps
        ldx seen
        ldy #0
@c:     lda (lp1),y
        sta ip_buf,x
        inx
        iny
        cpy naps
        bne @c
        lda #'.'
        sta ip_buf,x
        inx
        stx seen
        inc ifn
        lda ifn
        cmp #4
        bne @n
        lda #0
        sta ip_buf-1,x      ; (over the last dot)
        clc
        rts

; idle: wait until the interface takes a command; carry set: it doesn't.
; An answer another program left there is dropped.
idle:   lda #WAIT
        sta naps
@l:     lda UCI_CTL
        and #$30
        clc
        beq @r
        and #$20
        beq @nap            ; busy
        lda #2
        sta UCI_CTL
@nap:   jsr nap
        bcc @l
@r:     rts

; nap: a jiffy; carry set: there have been enough
nap:    lda #1
        ldx #0
        jsr SYS_SLEEP
        dec naps
        clc
        bne @r
        sec
@r:     rts
