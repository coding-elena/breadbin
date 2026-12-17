; uci_probe (U64 build): the Ultimate's command interface is on and its
; network target answers -> tty_on bit 2, which ipaddr, telnet, fetch, lmb
; and fastfetch read. Boot code only (INIT): it costs the kernel nothing
; after. Every wait is a second at most, so a machine without an Ultimate
; boots as quickly (docs/superpowers/plans/2026-12-17-u64-uci.md).
; main.s includes it (U64 only); tools/test_uci.py runs it on its
; simulator, as VICE has no command interface. Needs ticks (zero
; page), tty_on and ram_type.
;
;   $DF1D reads $C9 ($49 with its interrupt on): the interface is there.
;   $03 $01 (network target, IDENTIFY) pushed with $DF1C = 1; the answer
;   "ULTIMATE-II NETWORK INTERFACE V1.0" comes in $DF1E while $DF1C bit 7,
;   status text in $DF1F while bit 6; $DF1C = 2 accepts it, 4 aborts.
UCI_CTL  = $DF1C
UCI_CMD  = $DF1D
UCI_RESP = $DF1E
UCI_STAT = $DF1F

uci_probe:
        lda ram_type        ; GeoRAM's registers are in this page: hands off
        cmp #2
        beq @no
        lda UCI_CMD
        cmp #$c9
        beq @is
        cmp #$49
        bne @no
@is:    ldy #60             ; until the interface is idle
@idle:  lda UCI_CTL
        and #$30            ; the state: 0 idle, 1 busy, 2/3 an answer
        beq @push
        and #$20
        beq @nap
        lda #2              ; an answer nobody took (a reset): drop it
        sta UCI_CTL
@nap:   jsr jiffy
        bne @idle
        beq @abort
@push:  lda #$03
        sta UCI_CMD
        lda #$01
        sta UCI_CMD
        lda #1
        sta UCI_CTL
        ldy #60
@wait:  lda UCI_CTL
        and #$20
        bne @ans
        jsr jiffy
        bne @wait
@abort: lda #4              ; no answer: take the command back
        sta UCI_CTL
@no:    rts
@ans:   ldy #0              ; 1: the answer starts with "U"
        ldx #0
@rd:    bit UCI_CTL
        bpl @st
        lda UCI_RESP
        cpx #0
        bne @n
        cmp #$55            ; "U" (ASCII)
        bne @n
        iny
@n:     inx
        bne @rd
@st:    ldx #0
@sd:    bit UCI_CTL         ; the status text: not needed
        bvc @acc
        lda UCI_STAT
        dex
        bne @sd
@acc:   lda #2
        sta UCI_CTL
        tya
        beq @no             ; no network target (an unknown command)
        lda tty_on
        ora #$04
        sta tty_on
        rts

; jiffy: wait for the next jiffy; Y - 1, Z set at 0
jiffy:  lda ticks
@w:     cmp ticks
        beq @w
        dey
        rts
