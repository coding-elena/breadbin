; screenw: screen's receiver (screen starts it; not a command of its own)
;
;   screenw P       P: one byte, screen's pid; stdin is the serial line
;
; Puts the serial line in binary mode (conmode 2: every byte as it comes,
; a read returns all that is waiting) and shows what arrives on the console
; through the KERNAL's CHROUT only; nothing is written to screen RAM or
; colour RAM. The cursor is the KERNAL's own: its position is read from
; $D3 (column) and $D6 (row) and set with PLOT.
;
; Two modes (variable "mode"):
;   0 PETSCII  every byte goes straight to CHROUT (the mode at the start)
;   1 ANSI     ANSI (VT100) converted to PETSCII, then CHROUT
; PETSCII -> ANSI is detected from the data: ESC [ (an ESC not followed
; by [ goes to CHROUT as it is).
; Either way, Ctrl-A p (bytes $01 then 'p' or 'P', from the line) toggles
; between PETSCII and ANSI. Ctrl-A followed by anything else is dropped
; and that byte is handled normally. Entering ANSI takes the console's
; current text colour as the default colour and resets the ANSI
; attributes; going back to PETSCII restores colour and clears reverse,
; so each mode starts clean. Neither switch touches the screen or the
; cursor position.
;
; ANSI mode understands:
;   BEL BS TAB LF VT FF CR, CAN/SUB (cancel a sequence), DEL = BS
;   ESC 7 / 8 (save, restore), D M E (index, reverse index, next line),
;   ESC c (reset), ESC ( ) # x (charset: ignored)
;   CSI A B C D E F G H f d (cursor), J K X (erase),
;   m (colours), s u, n (5n, 6n: replies on the line),
;   c (device attributes), ? 25 h/l (cursor)
;   m: 0 1 7 22 27 30-37 39 40-47 49 90-97 100-107; the rest ignored
;   Backgrounds: the C64 has one background colour per screen, so a cell
;   with an ANSI background is drawn as a reversed space/letter in that
;   colour. A background equal to the screen's ($D021) counts as none.
;   bytes $80-$FF as code page 437 (box drawing and blocks -> the nearest
;   PETSCII graphics, accented letters -> plain ones)
; Not done (the KERNAL has no way to): scroll regions, insert/delete of
; lines and characters (ignored), reverse index at the top row (no scroll).
; ESC [ 2 J clears with CHROUT $93 (which also homes the cursor).
; Erasing the last column goes with the cell before it (DEL trick), so
; the screen never scrolls from an erase.
;
; It ends when the line hangs up, on a read error, or when it sees that
; screen has gone (checked once per read, with kill signal 0).
;
; vibed by Lenu
;

.include "../../include/breadbin.inc"
.import argn

.ifndef CHROUT
CHROUT = $FFD2
.endif
.ifndef PLOT
PLOT   = $FFF0
.endif

KV_COL   = $D3           ; cursor column 0-39
KV_ROW   = $D6           ; cursor row 0-24
KV_QUOTE = $D4           ; quote mode flag
KV_RVS   = $C7           ; reverse flag
KV_CSR   = $CC           ; 0: the KERNAL blinks its cursor
KV_BLINK = $CD           ; blink countdown
KV_PHASE = $CF           ; 1: cursor cell is shown reversed
KV_CLR   = $0286         ; current text colour

BUFSZ  = 64

.segment "ZEROPAGE"
src:    .res 2

.segment "CODE"
start:
        lda #0
        jsr SYS_ISATTY      ; stdin must be the serial line
        bcs @no
        cpx #1
        beq @yes
@no:    jmp @bad
@yes:
        lda #1              ; screen's pid
        jsr argn
        bcs @no             ; (@no is a jmp: @bad is out of branch range)
        sta src
        stx src+1
        ldy #0
        lda (src),y
        sta ppid
        lda #0              ; PETSCII to begin with
        sta mode
        sta pe
        sta ca
        lda #2              ; binary: no translation, whole reads
        jsr SYS_CONMODE
        lda KV_CLR           ; the console's text colour
        and #15
        sta defcol
        jsr reset

@main:  jsr cur_show
        lda #<ibuf
        sta r0
        lda #>ibuf
        sta r0+1
        lda #BUFSZ
        sta r1
        lda #0
        sta r1+1
        lda #0              ; stdin = the line; waits for a byte
        jsr SYS_READ
        bcs @end
        lda r1
        beq @end
        sta n
        jsr cur_hide
        lda ppid            ; screen gone (RUN/STOP): end too
        ldx #0
        jsr SYS_KILL
        bcc @live
        cmp #ESRCH
        beq @end
@live:  ldx #0
@feed:  stx ip
        lda ibuf,x
        jsr feed
        ldx ip
        inx
        cpx n
        bne @feed
        jmp @main
@end:   jsr cur_hide
        jsr plain           ; leave the console as it was
@bad:   lda #0
        jmp SYS_EXIT

; ---------------------------------------------------------------------
; reset: attributes and modes as at the start
reset:  lda #$ff
        sta fgidx
        sta bgidx
        lda #0
        sta bold
        sta rev
        sta st
        sta sv_row
        sta sv_cx
        lda #1
        sta curvis
        lda #$ff            ; ESC 8 before any ESC 7: these attributes
        sta sv_fg
        sta sv_bg
        lda #0
        sta sv_bold
        sta sv_rev
        ; fall through

; setcol: fgidx, bold, bgidx, rev -> curcol, effrev: what putc draws with
setcol: lda defcol
        ldx fgidx
        bmi @fg
        txa
        ora bold
        tax
        lda ctab,x
@fg:    sta curcol
        lda rev
        sta effrev
        ldx bgidx
        bmi @r
        lda $d021           ; the screen's own background: no background
        eor ctab,x
        and #15
        beq @r
        lda ctab,x          ; a background: reversed cells in its colour
        sta curcol
        lda rev
        eor #$80
        sta effrev
@r:     rts

; ---------------------------------------------------------------------
; the KERNAL's cursor, blinking while we wait for the line
cur_show:
        lda curvis
        beq @r
        lda #0
        sta KV_CSR
@r:     rts

; cur_hide: stop the blink; if the cursor cell is shown reversed, let the
; KERNAL's IRQ turn it off first (bounded wait)
cur_hide:
        lda KV_CSR
        bne @r              ; not blinking
        lda KV_PHASE
        beq @off
        lda #1
        sta KV_BLINK         ; the next IRQ toggles the phase
        ldx #0
        ldy #16
@w:     lda KV_PHASE
        beq @off
        dex
        bne @w
        dey
        bne @w
@off:   lda #1
        sta KV_CSR
@r:     rts

; ---------------------------------------------------------------------
; output helpers
; out: A = a PETSCII control code -> CHROUT (quote mode off first)
out:    pha
        lda #0
        sta KV_QUOTE
        pla
        jmp CHROUT

; plain: the console's own colour, no reverse
plain:  lda #0
        sta KV_RVS
        lda defcol
        sta KV_CLR
        rts

; putc: A = PETSCII character, drawn in the current colours.
; putx: the same, X = $80 to draw it reversed on top of that
putc:   ldx #0
putx:   stx tmp
        pha
        lda effrev
        eor tmp
        sta KV_RVS
        lda curcol
        sta KV_CLR
        lda #0
        sta KV_QUOTE
        pla
        jsr CHROUT
        lda #0
        sta KV_QUOTE
        rts

; gotorc: A = row, X = column -> the cursor (PLOT; clamped to 25 x 40)
gotorc: cmp #25
        bcc @a
        lda #24
@a:     cpx #40
        bcc @b
        ldx #39
@b:     stx tmp
        tax
        ldy tmp
        clc
        jmp PLOT

; scpet: A = screen code -> A = PETSCII, X = $80 if it is a reversed one
scpet:  ldx #0
        cmp #$80
        bcc @n
        and #$7f
        ldx #$80
@n:     cmp #$20
        bcc @lo             ; $00-$1F: + $40
        cmp #$40
        bcc @r              ; $20-$3F: the same
        cmp #$60
        bcc @g1             ; $40-$5F: + $80
        clc
        adc #$40            ; $60-$7F: + $40
        rts
@g1:    clc
        adc #$80
        rts
@lo:    clc
        adc #$40
@r:     rts

; ---------------------------------------------------------------------
; feed: A = one byte from the line
feed:   ldx ca              ; Ctrl-A seen: is this the 'p'?
        beq @nca
        ldx #0
        stx ca
        cmp #'p'
        beq switch
        cmp #'P'
        beq switch
@nca:   cmp #1              ; Ctrl-A: wait for the next byte (CHROUT would
        bne @go             ; ignore $01 anyway)
        sta ca
        rts
@go:    ldx mode
        bne ansi
        ldx pe              ; PETSCII: straight through, but watch for ESC [
        beq @n
        ldx #0
        stx pe
        cmp #'['
        bne @fl
        jsr enter_ansi      ; ESC [ : ANSI, and we are inside the CSI
        jmp csi_start
@fl:    pha                 ; not [ : the ESC was data after all
        lda #$1b
        jsr CHROUT
        pla
@n:     cmp #$1b
        bne @o
        sta pe
        rts
@o:     jmp CHROUT

; switch: Ctrl-A p, toggle PETSCII / ANSI
switch: lda mode
        beq enter_ansi
        ; ANSI -> PETSCII: leave the console's colour and reverse as it was
        lda #0
        sta mode
        sta pe
        sta st
        lda #1
        sta curvis
        jmp plain

; enter_ansi: PETSCII -> ANSI; the colour now in use is the default one
enter_ansi:
        lda #0
        sta pe              ; no ESC pending
        lda #1
        sta mode
        lda KV_CLR
        and #15
        sta defcol
        jmp reset           ; attributes cleared, st = 0

ansi:   cmp #$20
        bcs @nc
        jmp ctrl            ; control codes act in any state
@nc:    ldx st
        bne @state
        cmp #$7f
        bne @np
        jmp bs              ; DEL: cursor left
@np:    cmp #$80
        bcs @hi
        tax
        lda ptab-$20,x
        jmp putc
@hi:    tax
        lda cptab-$80,x
        jsr scpet
        jmp putx
@state: cpx #1
        bne @s2
        jmp do_esc
@s2:    cpx #2
        bne @s3
        jmp csi
@s3:    lda #0              ; ESC ( x and the like: x is dropped
        sta st
        rts

; ---------------------------------------------------------------------
; control codes
ctrl:   cmp #$1b
        bne @c1
        lda #1
        sta st
        rts
@c1:    cmp #$18            ; CAN, SUB: cancel a sequence
        beq @can
        cmp #$1a
        bne @c2
@can:   lda #0
        sta st
        rts
@c2:    cmp #13
        bne @c3
        jmp cr
@c3:    cmp #10
        bcc @c4
        cmp #13
        bcs @r              ; 14-31: nothing
        jmp index           ; LF, VT, FF
@c4:    cmp #8
        bne @c5
        jmp bs
@c5:    cmp #9
        bne @c6
        lda KV_COL
        ora #7
        cmp #39
        bcs @t
        adc #1
@t:     tax
        lda KV_ROW
        jmp gotorc
@c6:    cmp #7
        bne @r
        lda #<s_bel         ; BEL: the console beeps
        sta r0
        lda #>s_bel
        sta r0+1
        lda #1
        sta r1
        lda #0
        sta r1+1
        lda #1
        jmp SYS_WRITE
@r:     rts

cr:     lda KV_ROW
        ldx #0
        jmp gotorc

bs:     ldx KV_COL
        beq @r
        dex
        lda KV_ROW
        jmp gotorc
@r:     rts

; index: down a line (the KERNAL scrolls at the bottom)
index:  lda #$11
        jmp out

; rindex: up a line (no scrolling down at the top)
rindex: lda KV_ROW
        beq @r
        lda #$91
        jmp out
@r:     rts

; ---------------------------------------------------------------------
; ESC x
do_esc: ldx #0
        stx st
        cmp #'['
        bne @e1
        jmp csi_start
@e1:    cmp #'7'
        bne @e2
        jmp save
@e2:    cmp #'8'
        bne @e3
        jmp restore
@e3:    cmp #'D'
        bne @e4
        jmp index
@e4:    cmp #'M'
        bne @e5
        jmp rindex
@e5:    cmp #'E'
        bne @e6
        jsr cr
        jmp index
@e6:    cmp #'c'
        bne @e7
        jsr reset
        lda #$93
        jmp out
@e7:    cmp #'('
        beq @sk
        cmp #')'
        beq @sk
        cmp #'#'
        bne @r
@sk:    lda #3
        sta st
@r:     rts

; ---------------------------------------------------------------------
; csi_start: inside ESC [ with no parameters yet
csi_start:
        lda #0
        sta np
        sta priv
        sta par
        sta par+1
        sta par+2
        sta par+3
        lda #2
        sta st
        rts

; ESC [ ... : parameters, then the final byte
csi:    cmp #'0'
        bcc @nd
        cmp #'9'+1
        bcs @nd
        and #$0f            ; a digit: par = par * 10 + digit, at most 255
        sta tmp
        ldx np
        lda par,x
        cmp #26
        bcs @max
        asl a
        sta tmp2
        asl a
        asl a
        adc tmp2
        adc tmp
        bcc @st
@max:   lda #255
@st:    sta par,x
        rts
@nd:    cmp #';'
        bne @n1
        lda np
        cmp #3
        bcs @r
        inc np
@r:     rts
@n1:    cmp #'?'
        bcc @n2
        cmp #'@'
        bcs @fin
        lda #1              ; ? > = : a private sequence
        sta priv
        rts
@n2:    rts                 ; intermediate bytes: nothing
@fin:   ldx #0
        stx st
        ldx #ntab-1
@f:     cmp ftab,x
        beq @go
        dex
        bpl @f
        rts
@go:    lda jhi,x           ; rts to the routine (no jmp (): its page bug)
        pha
        lda jlo,x
        pha
        rts

; n1: A = the first parameter, 0 counting as 1
n1:     lda par
        bne @r
        lda #1
@r:     rts

; dec0: A = a 1-based parameter (0 = 1) -> 0-based
dec0:   sec
        sbc #1
        bcs @r
        lda #0
@r:     rts

c_up:   jsr n1              ; CSI n A
        sta tmp
        lda KV_ROW
        sec
        sbc tmp
        bcs @s
        lda #0
@s:     ldx KV_COL
        jmp gotorc
c_down: jsr n1              ; CSI n B
        clc
        adc KV_ROW
        bcc @s
        lda #24
@s:     ldx KV_COL
        jmp gotorc
c_right:
        jsr n1              ; CSI n C
        clc
        adc KV_COL
        bcc @s
        lda #39
@s:     tax
        lda KV_ROW
        jmp gotorc
c_left: jsr n1              ; CSI n D
        sta tmp
        lda KV_COL
        sec
        sbc tmp
        bcs @s
        lda #0
@s:     tax
        lda KV_ROW
        jmp gotorc
c_nextl:
        jsr n1              ; CSI n E
        clc
        adc KV_ROW
        bcc @s
        lda #24
@s:     ldx #0
        jmp gotorc
c_prevl:
        jsr n1              ; CSI n F
        sta tmp
        lda KV_ROW
        sec
        sbc tmp
        bcs @s
        lda #0
@s:     ldx #0
        jmp gotorc
c_col:  lda par             ; CSI n G
        jsr dec0
        tax
        lda KV_ROW
        jmp gotorc
c_row:  lda par             ; CSI n d
        jsr dec0
        ldx KV_COL
        jmp gotorc
c_pos:  lda par             ; CSI row ; col H (and f)
        jsr dec0
        pha
        lda par+1
        jsr dec0
        tax
        pla
        jmp gotorc

; CSI n J: 0 to the end of the screen, 1 from its start, 2 all (and home,
; as ANSI.SYS does: BBSes count on it)
c_ed:   lda KV_ROW
        sta e_sr
        lda KV_COL
        sta e_sc
        lda par
        beq @e0
        cmp #1
        beq @e1
@e2:    lda #$93            ; clear screen, cursor home
        jmp out
@e0:    lda e_sr
        ora e_sc
        beq @e2             ; from the very top: all
        lda e_sr
        sta e_row
        lda e_sc
        sta e_a
        lda #39
        sta e_b
        jsr blank_span      ; the rest of this line
        lda #0
        sta e_a
        lda e_sr
        sta e_lr
@l0:    inc e_lr            ; the rows below
        lda e_lr
        cmp #25
        bcs @back
        sta e_row
        jsr blank_span
        jmp @l0
@e1:    lda #0
        sta e_a
        lda #39
        sta e_b
        lda #0
        sta e_lr
@l1:    lda e_lr            ; the rows above
        cmp e_sr
        bcs @c1
        sta e_row
        jsr blank_span
        inc e_lr
        jmp @l1
@c1:    lda e_sr            ; this line up to the cursor
        sta e_row
        lda #0
        sta e_a
        lda e_sc
        sta e_b
        jsr blank_span
@back:  lda e_sr
        ldx e_sc
        jmp gotorc

; CSI n K: 0 to the end of the line, 1 from its start, 2 all of it
c_el:   lda KV_ROW
        sta e_sr
        sta e_row
        lda KV_COL
        sta e_sc
        lda par
        beq @e0
        cmp #1
        beq @e1
        lda #0              ; 2: all
        sta e_a
        lda #39
        sta e_b
        bne @go
@e0:    lda e_sc
        sta e_a
        lda #39
        sta e_b
        bne @go
@e1:    lda #0
        sta e_a
        lda e_sc
        sta e_b
@go:    jsr blank_span
        lda e_sr
        ldx e_sc
        jmp gotorc

; CSI n X: n characters from the cursor
c_ech:  lda KV_ROW
        sta e_sr
        sta e_row
        lda KV_COL
        sta e_sc
        sta e_a
        jsr n1
        clc
        adc KV_COL
        bcs @c
        sbc #0              ; carry clear: - 1
        cmp #40
        bcc @s
@c:     lda #39
@s:     sta e_b
        jsr blank_span
        lda e_sr
        ldx e_sc
        jmp gotorc

; blank_span: blank columns e_a..e_b of row e_row (the cursor is left
; wherever; callers put it back). Printing into column 39 would wrap or
; scroll, so that cell is blanked with DEL: after the spaces up to column
; 38 the cursor is on 39; DEL there pulls the cell into 38 and leaves 39
; blank, then column 38 gets its space again. If only column 39 is asked
; for, it is left alone.
blank_span:
        lda e_row
        ldx e_a
        jsr gotorc
        ldx e_b
        cpx #39
        bcc @s
        ldx #38
@s:     stx e_end
        lda e_a
        sta e_c
@l:     lda e_end
        cmp e_c
        bcc @e              ; e_c > e_end: done
        lda #$20
        jsr putc
        inc e_c
        jmp @l
@e:     lda e_b
        cmp #39
        bcc @r
        lda e_a
        cmp #39
        beq @r
        lda #$14            ; DEL
        jsr out
        lda #$20
        jsr putc
@r:     rts

; CSI ? 25 h / l: the cursor
c_set:  lda #1
        .byte $2c           ; bit abs: skip the lda #0
c_res:  lda #0
        ldx priv
        beq @r
        ldx par
        cpx #25
        bne @r
        sta curvis
@r:     rts

c_save: jmp save
c_rest: jmp restore

; CSI 5 n / 6 n: status, cursor position (ESC [ row ; col R)
c_dsr:  lda par
        cmp #5
        bne @p
        lda #<s_ok
        ldx #>s_ok
        ldy #4
        jmp reply
@p:     cmp #6
        bne @r
        ldy #0
        lda #$1b
        sta rbuf,y
        iny
        lda #'['
        sta rbuf,y
        iny
        lda KV_ROW
        jsr dec1
        lda #';'
        sta rbuf,y
        iny
        lda KV_COL
        jsr dec1
        lda #'R'
        sta rbuf,y
        iny
        lda #<rbuf
        ldx #>rbuf
        jmp reply
@r:     rts
; dec1: A = 0-39 -> A + 1 in decimal at rbuf,y
dec1:   clc
        adc #1
        ldx #0
@t:     cmp #10
        bcc @u
        sbc #10
        inx
        bne @t
@u:     pha
        txa
        beq @n
        ora #'0'
        sta rbuf,y
        iny
@n:     pla
        ora #'0'
        sta rbuf,y
        iny
        rts

; CSI c: device attributes (a VT100 with no options)
c_da:   lda priv
        bne @r
        lda #<s_da
        ldx #>s_da
        ldy #7
        jmp reply
@r:     rts

; reply: Y bytes at A/X -> the line (stdin is the line, open read/write)
reply:  sta r0
        stx r0+1
        sty r1
        lda #0
        sta r1+1
        lda #0
        jmp SYS_WRITE

; CSI ... m: colours and attributes
c_sgr:  ldx #0
@l:     stx tmp3
        lda par,x
        bne @p1
        lda #$ff            ; 0: everything off
        sta fgidx
        sta bgidx
        lda #0
        sta bold
        sta rev
        beq @nx
@p1:    cmp #1
        bne @p2
        lda #8
        sta bold
        bne @nx
@p2:    cmp #22
        bne @p3
        lda #0
        sta bold
        beq @nx
@p3:    cmp #7
        bne @p4
        lda #$80
        sta rev
        bne @nx
@p4:    cmp #27
        bne @p5
        lda #0
        sta rev
        beq @nx
@p5:    cmp #39
        bne @p6
        lda #$ff
        sta fgidx
        bne @nx
@p6:    cmp #30
        bcc @nx
        cmp #38
        bcs @p7
        sbc #29             ; carry clear: - 30
        sta fgidx
        jmp @nx
@p7:    cmp #40
        bcc @nx
        cmp #48
        bcs @p8
        sbc #39             ; carry clear: - 40
        sta bgidx
        jmp @nx
@p8:    cmp #49
        bne @p9
        lda #$ff
        sta bgidx
        bne @nx
@p9:    cmp #90
        bcc @nx
        cmp #98
        bcs @p10
        sbc #81             ; carry clear: - 90 + 8
        sta fgidx
        jmp @nx
@p10:   cmp #100
        bcc @nx
        cmp #108
        bcs @nx
        sbc #91             ; carry clear: - 100 + 8
        sta bgidx
@nx:    ldx tmp3
        inx
        cpx np
        beq @nl
        bcs @set
@nl:    jmp @l
@set:   jmp setcol          ; the colours from fgidx, bold, bgidx, rev

; ---------------------------------------------------------------------
; save / restore: the cursor and its attributes (ESC 7 / 8, CSI s / u)
save:   lda KV_ROW
        sta sv_row
        lda KV_COL
        sta sv_cx
        lda bgidx
        sta sv_bg
        lda fgidx
        sta sv_fg
        lda bold
        sta sv_bold
        lda rev
        sta sv_rev
        rts
restore:
        lda sv_bg
        sta bgidx
        lda sv_fg
        sta fgidx
        lda sv_bold
        sta bold
        lda sv_rev
        sta rev
        jsr setcol
        lda sv_row
        ldx sv_cx
        jmp gotorc

; ---------------------------------------------------------------------
.segment "RODATA"
; final bytes and their routines
ftab:   .byte "ABCDEFGHfdJKXhlsunc", "m"
ntab = * - ftab
; -1 each: they are reached by rts
.define JT c_up-1, c_down-1, c_right-1, c_left-1, c_nextl-1, c_prevl-1, c_col-1, c_pos-1, c_pos-1, c_row-1, c_ed-1, c_el-1, c_ech-1, c_set-1, c_res-1, c_save-1, c_rest-1, c_dsr-1, c_da-1, c_sgr-1
jlo:    .lobytes JT
jhi:    .hibytes JT
.assert * - jhi = ntab, error, "ftab and the jump table differ"

; ANSI colours -> C64: black red green yellow blue magenta cyan white,
; then the bright ones (bold or 90-97)
ctab:   .byte 0, 2, 5, 9, 6, 4, 3, 15
        .byte 11, 10, 13, 7, 14, 4, 3, 1

; ASCII $20-$7F -> PETSCII (the lowercase/uppercase charset: a-z are
; $41-$5A, A-Z are $C1-$DA); \ is the pound sign, ^ the up arrow,
; _ a low line, | a vertical line, as on the console
ptab:   .repeat 32, I
        .byte $20+I         ; space - ?
        .endrepeat
        .byte $40           ; @
        .repeat 26, I
        .byte $c1+I         ; A-Z
        .endrepeat
        .byte $5b, $5c, $5d, $5e, $a4
        .byte $27           ; `
        .repeat 26, I
        .byte $41+I         ; a-z
        .endrepeat
        .byte $5b, $dd, $5d, $2d, $20

; code page 437 $80-$FF -> screen codes
cptab:  .byte $43,$15,$05,$01,$01,$01,$01,$03  ; 80 Ç ü é â ä à å ç
        .byte $05,$05,$05,$09,$09,$09,$41,$41  ; 88 ê ë è ï î ì Ä Å
        .byte $45,$01,$41,$0f,$0f,$0f,$15,$15  ; 90 É æ Æ ô ö ò û ù
        .byte $19,$4f,$55,$03,$1c,$59,$50,$06  ; 98 ÿ Ö Ü ¢ £ ¥ Pt ƒ
        .byte $01,$09,$0f,$15,$0e,$4e,$01,$0f  ; A0 á í ó ú ñ Ñ ª º
        .byte $3f,$70,$6e,$2f,$2f,$21,$3c,$3e  ; A8 ¿ ⌐ ¬ ½ ¼ ¡ « »
        .byte $66,$66,$e6,$5d,$73,$73,$73,$6e  ; B0 ░ ▒ ▓ │ ┤ ╡ ╢ ╖
        .byte $6e,$73,$5d,$6e,$7d,$7d,$7d,$6e  ; B8 ╕ ╣ ║ ╗ ╝ ╜ ╛ ┐
        .byte $6d,$71,$72,$6b,$40,$5b,$6b,$6b  ; C0 └ ┴ ┬ ├ ─ ┼ ╞ ╟
        .byte $6d,$70,$71,$72,$6b,$40,$5b,$71  ; C8 ╚ ╔ ╩ ╦ ╠ ═ ╬ ╧
        .byte $71,$72,$72,$6d,$6d,$70,$70,$5b  ; D0 ╨ ╤ ╥ ╙ ╘ ╒ ╓ ╫
        .byte $5b,$7d,$70,$a0,$62,$61,$e1,$e2  ; D8 ╪ ┘ ┌ █ ▄ ▌ ▐ ▀
        .byte $01,$13,$47,$10,$53,$13,$15,$14  ; E0 α ß Γ π Σ σ µ τ
        .byte $4f,$4f,$4f,$04,$38,$0f,$05,$0e  ; E8 Φ Θ Ω δ ∞ φ ε ∩
        .byte $3d,$2b,$3e,$3c,$5d,$5d,$2f,$2d  ; F0 ≡ ± ≥ ≤ ⌠ ⌡ ÷ ≈
        .byte $0f,$2e,$2e,$56,$0e,$32,$a0,$20  ; F8 ° ∙ · √ ⁿ ² ■ nbsp

s_bel:  .byte 7
s_ok:   .byte $1b, "[0n"
s_da:   .byte $1b, "[?1;0c"

.segment "BSS"
ibuf:   .res BUFSZ
rbuf:   .res 10
n:      .res 1
ip:     .res 1
ppid:   .res 1
mode:   .res 1          ; 0 PETSCII, 1 ANSI
pe:     .res 1          ; PETSCII mode: the last byte was ESC
ca:     .res 1          ; the last byte was Ctrl-A (any mode)
st:     .res 1          ; 0 text, 1 after ESC, 2 in ESC [, 3 drop one byte
np:     .res 1          ; index of the parameter being read
par:    .res 4
priv:   .res 1
defcol: .res 1
curcol: .res 1
fgidx:  .res 1          ; $ff default, 0-7 normal, 8-15 bright
bold:   .res 1          ; 0 or 8
rev:    .res 1          ; 0 or $80
bgidx:  .res 1          ; $ff default, 0-7 normal, 8-15 bright
effrev: .res 1          ; what putc draws reversed: rev, flipped under a bg
curvis: .res 1
sv_row: .res 1
sv_cx:  .res 1
sv_bg:  .res 1
sv_fg:  .res 1
sv_bold: .res 1
sv_rev: .res 1
e_sr:   .res 1          ; erasing: the cursor to put back
e_sc:   .res 1
e_row:  .res 1          ; blank_span: row, first, last column
e_a:    .res 1
e_b:    .res 1
e_c:    .res 1
e_end:  .res 1
e_lr:   .res 1
tmp:    .res 1
tmp2:   .res 1
tmp3:   .res 1