; serial: the serial line and the WiFi SIXFOUR card on it
;
;   serial           "ttyS0: up9600 9600 baud 192.168.1.42", or why not:
;                    no reply, speed mismatch (garbage), no network
;   serial speed N   the card and Breadbin to N baud (AT$SB=N: the card
;                    takes 5 s for it). Not kept: see save
;   serial save      the card keeps its settings (AT&W)
;
; On a SwiftLink it only shows the line: speed and save are for the card.
.include "../../include/breadbin.inc"
.import at_open, at_bin, at_send, at_drain, at_next, at_line, at_class
.import at_fd, at_buf, at_tmo, at_junk, at_baud, spd_lo, spd_hi
.import find_ip, ip_buf
.import print, eprint, perr, argn, parse_dec, print_dec
TTY_ON = $02A7          ; bit 7 a line, bit 6 a modem, bit 4 UP9600
new   = $23
got   = $24
.segment "CODE"
start:  bit TTY_ON
        bmi @card
        lda #<s_nocard
        ldx #>s_nocard
        jmp fail
@card:  jsr at_open
        bcc @o
        jmp err
@o:     lda argc
        cmp #2
        bcs @args
        jmp show
@args:  lda TTY_ON
        and #$10
        bne @six
        lda #<s_six
        ldx #>s_six
        jmp fail
@six:   lda #<w_save
        ldx #>w_save
        jsr isarg
        bne @sp
        lda argc
        cmp #2
        bne usage
        jmp save
@sp:    lda #<w_speed
        ldx #>w_speed
        jsr isarg
        bne usage
        lda argc
        cmp #3
        bne usage
        lda #2
        jsr argn
        jsr parse_dec
        bcs usage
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
        lda #EINVAL
        ldx #0
        ldy #0
        jsr perr
        jmp bad
@set:   pla
        sty new
        jmp speed
usage:  lda #<s_usage
        ldx #>s_usage
        jmp fail

save:   jsr hello
        lda #<s_save
        ldx #>s_save
        jsr ask
        cmp #'O'
        bne no
        jmp done
no:     lda #<s_error
        ldx #>s_error
        jmp fail

; --- serial speed N. The card says SWITCHING ... IN 5 SECONDS at the old
; speed and OK at the new one; at the speed it has already only OK
speed:  jsr hello
        lda #<s_sb
        ldx #>s_sb
        jsr at_send
        lda #2
        jsr argn
        jsr at_send
        lda #<s_cr
        ldx #>s_cr
        jsr ask
        cmp #'O'
        beq @same
        cmp #'S'
        bne no
        lda #<s_wait
        ldx #>s_wait
        jsr print
        jsr setspd
        lda #230            ; 7.7 s
        sta at_tmo
        jsr at_next         ; its OK; if it is lost, AT tells
@same:  jsr setspd
        jsr hello
        jmp show2

; setspd: Breadbin's end to the new speed, once all has been sent
setspd: lda #4
        ldx #0
        jsr SYS_SLEEP
        lda new
        ora #$80 | CM_SPEED
        ldx at_fd
        jsr SYS_CONMODE
        bcc @r
        cmp #EAGAIN
        beq setspd
        jmp err
@r:     rts

; --- serial
show:   lda TTY_ON
        and #$10
        bne @six
        jsr line            ; a SwiftLink: what boot found on it
        lda #<s_modem
        ldx #>s_modem
        bit TTY_ON
        bvs @p
        lda #<s_term
        ldx #>s_term
@p:     jsr print
        jmp ok
@six:   jsr hello
show2:  lda #0
        sta got
        jsr at_drain
        lda #<s_ati
        ldx #>s_ati
        jsr at_send
        lda #150            ; 5 s
        sta at_tmo
@l:     jsr at_line
        bcs @nap
        lda got
        bne @cl             ; the first address is the card's
        lda #<at_buf
        ldx #>at_buf
        jsr find_ip
        bcs @cl
        inc got
        bne @l
@cl:    jsr at_class
        cmp #'O'
        beq @e
        cmp #'E'
        beq @e
        bne @l
@nap:   lda #2
        ldx #0
        jsr SYS_SLEEP
        dec at_tmo
        bne @l
@e:     jsr line
        lda got
        beq @down
        ldy #0              ; 0.0.0.0 is none
@z:     lda ip_buf,y
        beq @down
        cmp #'.'
        beq @zn
        cmp #'0'
        bne @ip
@zn:    iny
        bne @z
@ip:    lda #<ip_buf
        ldx #>ip_buf
        jsr print
        lda #<s_nl
        ldx #>s_nl
        jmp @p2
@down:  lda #<s_down
        ldx #>s_down
@p2:    jsr print
done:   lda #$80
        ldx at_fd
        jsr SYS_CONMODE
ok:     lda #0
        jmp SYS_EXIT

; line: "ttyS0: up9600 9600 baud " (an address must fit in 40 columns)
line:   lda TTY_ON
        and #$10
        bne @up
        lda #<s_sl
        ldx #>s_sl
        jmp @p
@up:    lda #<s_up
        ldx #>s_up
@p:     jsr print
        jsr at_baud
        jsr print_dec
        lda #<s_baud
        ldx #>s_baud
        jmp print

; hello: take the line; the card must say OK to AT, else say why and exit
hello:  jsr at_bin
        bcs err
        jsr at_drain
        lda #<s_at
        ldx #>s_at
        jsr at_send
        lda #60             ; 2 s
        sta at_tmo
@l:     jsr at_next
        cmp #'O'
        beq @r
        cmp #0
        bne @l
        lda at_junk
        bne @mis
        lda #<s_none
        ldx #>s_none
        jmp @s
@mis:   lda #<s_mis
        ldx #>s_mis
@s:     jsr print
        jsr at_baud
        jsr print_dec
        lda #<s_bnl
        ldx #>s_bnl
        jsr print
        jmp bad
@r:     rts

; ask: A/X = a command -> A = the answer (at_next), 4 s
ask:    jsr at_send
        lda #120
        sta at_tmo
        jmp at_next

; isarg: Z set if the first argument is the string at A/X
isarg:  pha
        txa
        pha
        lda #1
        jsr argn
        sta $32
        stx $33
        pla
        sta $31
        pla
        sta $30
        jmp SYS_STRCMP

err:    ldx #<s_dev
        ldy #>s_dev
        jsr perr
        jmp bad
fail:   jsr eprint
bad:    lda #1
        jmp SYS_EXIT

.segment "RODATA"
w_save:   .byte "save", 0
w_speed:  .byte "speed", 0
s_at:     .byte 13, "ATV1", 13, 0
s_ati:    .byte "ATI", 13, 0
s_sb:     .byte "AT$SB=", 0
s_cr:     .byte 13, 0
s_save:   .byte "AT&W", 13, 0
s_dev:    .byte "/dev/ttyS0", 0
s_up:     .byte "ttyS0: up9600 ", 0
s_sl:     .byte "ttyS0: swiftlink ", 0
s_baud:   .byte " baud ", 0
s_modem:  .byte "modem", 10, 0
s_term:   .byte "terminal", 10, 0
s_down:   .byte "no network"
s_nl:     .byte 10, 0
s_none:   .byte "ttyS0: no reply at ", 0
s_mis:    .byte "ttyS0: speed mismatch at ", 0
s_bnl:    .byte " baud", 10, 0
s_wait:   .byte "wait 5 seconds ...", 10, 0
s_error:  .byte "serial: the modem said ERROR", 10, 0
s_nocard: .byte "serial: no serial card", 10, 0
s_six:    .byte "serial: only for a WiFi SIXFOUR card", 10, 0
s_usage:  .byte "usage: serial [speed N | save]", 10, 0
