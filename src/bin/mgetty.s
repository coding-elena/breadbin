; mgetty: answers calls on the modem line, a login for each caller
;
; init runs it on the UP9600 line, where the modem is a WiFi SIXFOUR card
; (docs/design-up9600-modem.md), with the line as fd 0-2. It sets the card
; up (echo for who uses screen, answers in words, RTS/CTS, no telnet of its
; own, no auto-answer), waits for RING, says ATA, and once CONNECT came it
; tells the caller's telnet who echoes and becomes /bin/login: same process, so
; init starts a new mgetty when the caller's session ends. That one first
; hangs up, if the call is still there.
;
; It waits in raw mode, so any program may take the line (screen, fetch,
; serial: binary mode). While one has it, calls aren't answered. When it
; is free again for 10 s, the card is set up again: who knows what was typed.
;
; No OK: it says why on the console, once, and keeps trying every 5 s, after
; half a minute every 30 s, always at the same speed:
;   speed mismatch   garbage came back
;   no reply         nothing did: the card is off, or at another speed
;
; "mgetty boot" (init's first) only reads /etc/ttys, "ttyS0 9600 on", sets
; the line's speed, and ends with exit code 0, or 2 for "off": no mgetty.
.include "../../include/breadbin.inc"
.import at_open, at_bin, at_raw, at_send, at_drain, at_next, at_line, at_class
.import at_fd, at_tmo, at_junk, at_seen, at_baud, spd_lo, spd_hi
.import fprint, dec_str, parse_dec

con   = $23
tim   = $24             ; idle: loops until the card is set up again, 0: never
lost  = $25             ; another program has the line
kind  = $26             ; what the last try gave: 0 OK, 1 nothing, 2 garbage
tries = $27
cmdi  = $28
tp    = $29

IDLE  = 15              ; jiffies between two looks at the line

.segment "CODE"
start:  lda #0
        sta kind
        sta tries
        sta tim
        sta lost
        lda #<s_con
        sta r0
        lda #>s_con
        sta r0+1
        lda #O_WRONLY
        jsr SYS_OPEN
        bcs quit
        sta con
        jsr at_open
        bcs quit
        lda argc
        cmp #2
        bcc go
        jsr ttys            ; "boot": only this
        lda #0
        rol a
        asl a               ; 2: off
        .byte $2c
quit:   lda #1
        jmp SYS_EXIT

go:     jsr at_bin          ; (a NO CARRIER in raw mode would be our SIGHUP)
        bcc hup
toidle: jmp idle
hup:    lda #$83            ; hang up: DTR low for half a second
        ldx at_fd
        jsr SYS_CONMODE
        lda #60
        jsr nap
        jsr at_raw

; --- set the card up. ATV1: OK must come as a word
setup:  jsr probe
        beq ready
        jsr at_bin          ; garbage only shows in binary mode
        bcs toidle
        lda #70             ; a call may still be up (no DTR on the card):
        jsr nap             ; +++ between two silences, then ATH
        jsr at_drain
        lda #<s_esc
        ldx #>s_esc
        jsr at_send
        lda #45
        sta at_tmo
        jsr at_next
        cmp #'O'
        bne @noc
        lda #<s_ath
        ldx #>s_ath
        jsr at_send
        lda #60
        sta at_tmo
        jsr at_next
@noc:   jsr probe
        beq ready
        ldx #2
        lda at_junk
        bne @k
        dex
        lda at_seen
        bne @wait           ; text, but no OK: it is starting, say
@k:     cpx kind
        beq @wait
        stx kind
        jsr report
@wait:  lda #20             ; 5 s
        ldx tries
        cpx #6
        bcs @slow
        inc tries
        .byte $2c
@slow:  lda #120            ; 30 s
        sta tim
        bne idle

ready:  lda #0
        sta kind
        sta tries
        sta tim
        jsr at_raw
        bcs idle
        ldy #0
@c:     sty cmdi
        lda cmds_lo,y
        ldx cmds_hi,y
        jsr at_send
        lda #60
        sta at_tmo
        jsr at_next
        ldy cmdi
        iny
        cpy #NCMD-1         ; the last one only if the one before it was
        bcc @c              ; an ERROR (auto-answer off, older firmware)
        bne idle
        cmp #'E'
        beq @c

; --- wait for a call
idle:   jsr at_raw          ; (each time: a program that had the line left
        lda #1              ; it cooked)
        bcs @lost
        lda lost
        beq @mine
        lda #0
        sta lost
        lda #40             ; 10 s
        sta tim
@mine:  jsr at_line
        bcs @nap
        jsr at_class
        cmp #'R'
        bne @mine
        beq answer
@lost:  sta lost
@nap:   lda #IDLE
        jsr nap
        lda lost
        bne idle
        lda tim
        beq idle
        dec tim
        bne idle
        jmp setup

toid2:  jmp idle
answer: jsr at_bin
        bcs toid2
        lda #<s_ata
        ldx #>s_ata
        jsr at_send
        lda #255            ; 8.5 s
        sta at_tmo
@l:     jsr at_next
        cmp #'R'
        beq @l
        cmp #'C'
        bne toid2           ; the caller gave up
        lda #<s_tel         ; telnet: we echo, and want each key at once. Not
        ldx #>s_tel         ; told, it echoes too and sends whole lines, with
        jsr at_send         ; ^[[A for a cursor key
        jsr at_raw          ; from here on NO CARRIER ends us (and the kernel
                            ; drops what telnet answers)
        lda #$80 | CM_CALL  ; the line is the caller's: no program of the
        ldx at_fd           ; console may take it
        jsr SYS_CONMODE
        lda #30
        jsr nap
        jsr at_drain        ; (what it said before that)
        lda #$80            ; cooked
        ldx at_fd
        jsr SYS_CONMODE
        lda at_fd
        jsr SYS_CLOSE
        lda con
        jsr SYS_CLOSE
        lda #<s_login
        sta r0
        lda #>s_login
        sta r0+1
        lda #<l_argv
        sta r1
        lda #>l_argv
        sta r1+1
        jsr SYS_EXEC
        jmp quit

; probe: Z set: the modem said OK
probe:  jsr at_drain
        lda #<s_probe
        ldx #>s_probe
        jsr at_send
        lda #45             ; 1.5 s
        sta at_tmo
@l:     jsr at_next
        cmp #'O'
        beq @r
        cmp #0              ; (ERROR: what stood before our CR)
        bne @l
        lda #1
@r:     rts

nap:    ldx #0
        jmp SYS_SLEEP

; report: kind -> a line on the console
report: lda #<s_me
        ldx #>s_me
        jsr say
        ldy #<s_none
        ldx #>s_none
        lda kind
        cmp #2
        bne @s
        ldy #<s_speed
        ldx #>s_speed
@s:     tya
        jsr say
        jsr at_baud
        jsr dec_str
        jsr say
        lda #<s_baud
        ldx #>s_baud
say:    ldy con
        jmp fprint

; ttys: /etc/ttys -> the speed. Carry set: the line is off
ttys:   lda #<s_ttys
        sta r0
        lda #>s_ttys
        sta r0+1
        lda #O_RDONLY
        jsr SYS_OPEN
        bcs @tonone
        pha
        lda #<tbuf
        sta r0
        lda #>tbuf
        sta r0+1
        lda #127
        sta r1
        lda #0
        sta r1+1
        pla
        pha
        jsr SYS_READ
        ldx r1
        bcc @rd
        ldx #0
@rd:    lda #0
        sta tbuf,x
        pla
        jsr SYS_CLOSE
        ldx #0
@line:  ldy #0              ; a line that starts with "ttyS0 "
@m:     lda tbuf,x
        bne @m2
@tonone: jmp @none
@m2:    cmp s_name,y
        bne @skip
        inx
        iny
        cpy #6
        bne @m
        stx tp              ; the number
@d:     lda tbuf,x
        beq @num
        cmp #$21
        bcc @num
        inx
        bne @d
@num:   ldy tbuf,x
        lda #0
        sta tbuf,x
        tya
        beq @e
        inx
@e:     txa
        pha
        lda #<tbuf
        clc
        adc tp
        ldx #>tbuf
        bcc @p
        inx
@p:     jsr parse_dec
        bcs @on
        ldy #5
@f:     cmp spd_lo,y
        bne @fn
        pha
        txa
        cmp spd_hi,y
        beq @set
        pla
@fn:    dey
        bpl @f
        bmi @on
@set:   pla
        tya
        ora #$80 | CM_SPEED
        ldx at_fd
        jsr SYS_CONMODE
@on:    pla
        tax
        lda tbuf,x          ; "off"
        cmp #'o'
        bne @none
        lda tbuf+1,x
        cmp #'f'
        beq @off
@none:  clc
        rts
@skip:  lda tbuf,x          ; to the next line
        beq @none
        inx
        cmp #10
        bne @skip
        beq @line
@off:   sec
        rts

.segment "RODATA"
cmds_lo: .byte <s_e1, <s_k1, <s_net, <s_s00, <s_s0
cmds_hi: .byte >s_e1, >s_k1, >s_net, >s_s00, >s_s0
NCMD = * - cmds_hi
s_con:   .byte "/dev/console", 0
s_probe: .byte 13, "ATV1", 13, 0
s_e1:    .byte "ATE1", 13, 0
s_net:   .byte "ATNET0", 13, 0   ; (with 1 it would double the $FFs of s_tel)
s_tel:   .byte $ff, $fb, 1, $ff, $fb, 3, 0   ; IAC WILL ECHO, IAC WILL SGA
s_k1:    .byte "AT&K1", 13, 0
s_s00:   .byte "ATS0=0", 13, 0
s_s0:    .byte "ATS0", 13, 0
s_ata:   .byte "ATA", 13, 0
s_esc:   .byte "+++", 0
s_ath:   .byte "ATH", 13, 0
s_login: .byte "/bin/login", 0
l_arg0:  .byte "login", 0
l_argv:  .word l_arg0, 0
s_ttys:  .byte "/etc/ttys", 0
s_name:  .byte "ttyS0 "
s_me:    .byte 10, "mgetty: ", 0
s_none:  .byte "no reply at ", 0
s_speed: .byte "speed mismatch at ", 0
s_baud:  .byte " baud", 10, 0
.segment "BSS"
tbuf:    .res 128
