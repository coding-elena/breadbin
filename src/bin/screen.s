; screen: an ANSI or PETSCII terminal on the serial line
;
;   screen /dev/ttyS0      connect the console to the device, as an ANSI
;                          (VT100) terminal
;   screen -p /dev/ttyS0   the same as a PETSCII terminal (C64 BBSes): it
;                          starts in PETSCII mode and the keys go out as a
;                          C64 sends them; any further arguments are ignored
;
; Keys: CTRL-A k quits, CTRL-A h hangs up the modem (and stays connected),
; CTRL-A c clears the screen and puts the default colour back with reverse
; off, CTRL-A CTRL-A sends a CTRL-A. The letters are lowercase only (SHIFT
; does nothing). CLR/HOME is the prefix too.
;
; One process does both ends. A console read waits for a key, so the keys
; are not read through the kernel: screen looks at the KERNAL keyboard
; buffer (KBNDX, as tetris does) and takes a key with GETIN, a PETSCII
; code. The line is open with O_NONBLOCK and in binary mode (conmode 2 on
; its descriptor: every byte as it is, a read returns all that waits). The
; loop: a key -> the line; what the line has -> the screen; neither: yield.
; The console is in conmode 2 too (no blinking cursor, CTRL-Z is a key):
; screen draws its own cursor, a reversed cell.
;
; Keys: C64 -> ANSI (GETIN's PETSCII):
;
;   C64 key          PETSCII         sent on the line
;   RETURN           $0D             $0D CR (a modem or a BBS ends a line
;                                    on CR)
;   INST/DEL         $14             $08 BS: the Hayes backspace (tcpser's
;                                    S5 register, 8 by default) and what
;                                    most BBSes expect. Not $7f: tcpser's
;                                    command mode takes $7f as a character
;   CRSR up/down     $91 $11         ESC [ A / ESC [ B (VT100 cursor keys)
;   CRSR right/left  $1D $9D         ESC [ C / ESC [ D
;   CLR/HOME         $13             the CTRL-A prefix
;   SHIFT CLR        $93             $0C (CTRL-L, form feed)
;   CTRL keys        $01-$1F         as they are (CTRL-A is the prefix)
;   letters, digits                  ASCII, in ASCII's case
;   F1-F8, colours   $80 and up      dropped
;   RUN/STOP         (no code)       the kernel's SIGINT: ends screen at
;                                    once, without tidying up (use CTRL-A k)
;
; With -p the keys go out as GETIN gives them, as a C64 sends them (only
; CTRL-A and CLR/HOME are kept back as the prefix). The key mode is fixed
; for the session: if the line switches the display to ANSI (ESC [,
; Ctrl-A p), the keys stay PETSCII.
;
; The display has two modes (variable "mode"):
;   0 PETSCII  every byte goes to the KERNAL's CHROUT, so it is drawn as a
;              C64 draws it: colours, reverse, cursor codes, clear, INST
;              and DEL, line links. Quote and insert mode are switched off
;              after every byte, as C64 terminal programs (CCGMS) do: a
;              control code always acts, even after a " or an INST.
;              $93 (clear) is done here, not by CHROUT (see pclear).
;              Case changes are allowed:
;              $0E/$8E from the line and SHIFT+C= on the keyboard (the
;              charset is unlocked; $08/$09, lock and unlock, are
;              ignored, so the line can't lock it). ESC is held back:
;              ESC [ switches to ANSI (any other ESC is dropped, as CHROUT
;              does)
;   1 ANSI     an ANSI (VT100) terminal drawn straight into screen RAM
;              ($0400) and colour RAM ($D800), 40 x 25; CHROUT is not
;              called (see afeed)
; Ctrl-A p ($01, then 'p' or 'P') from the line toggles between them in
; either direction; Ctrl-A followed by anything else is handled as usual,
; and so is that byte. A switch resets the attributes. Entering ANSI
; keeps the screen and the cursor position, takes the colour in use as its
; default one and selects (and locks) the lowercase charset. Entering
; PETSCII from ANSI clears the screen ($93, in ANSI's default colour):
; what ANSI drew is for an ANSI screen, and the KERNAL starts clean, with
; no line links and the cursor at home.
;
; ANSI mode understands:
;   BEL BS TAB LF VT FF CR, CAN/SUB (cancel a sequence), DEL = BS
;   ESC 7 / 8 (save, restore), D M E (index, reverse index, next line),
;   ESC c (reset), ESC ( ) # x (charset: ignored)
;   CSI A B C D E F G H f d (cursor), J K X (erase), L M (lines),
;   @ P (characters), m (colours), s u, r (scroll region),
;   n (5n, 6n: replies on the line), c (device attributes),
;   ? 25 h/l (cursor), ? 7 h/l (wrap)
;   m: 0 1 7 22 27 30-37 39 90-97, backgrounds 40-47 49 100-107; the
;   rest is ignored. The C64 has one background a screen and one colour
;   a cell, so a cell on a background is drawn reversed in the
;   background's colour (its foreground colour is lost) and erasing on a
;   background fills with reversed spaces; under a background 7 (reverse)
;   draws the cell plain in that colour. A background equal to the
;   screen's ($D021) counts as none
;   bytes $80-$FF as code page 437 (box drawing and blocks -> the nearest
;   PETSCII graphics, accented letters -> plain ones)
; Columns past 40 are clamped to the last one.
;
; Leaving (CTRL-A k, or the line fails): the text, border and background
; colours ($0286, $D020, $D021) and the charset lock ($0291) saved at the
; start come back, with reverse, quote and insert mode off and the
; lowercase charset (the console's), and the screen is cleared: a BBS may
; have changed any of them. Raw and binary modes belong to the process
; that set them, so they end with it even after RUN/STOP.
;
; Hanging up (CTRL-A h, and CTRL-A k before it leaves) on a modem line:
; the Hayes escape, GUARD jiffies of silence, +++, GUARD jiffies of
; silence (the guard time: S12 = 50, 1 s, on tcpser and most modems), then
; ATH CR. Without a call the modem is in command mode already: it ignores
; the +++ and answers ATH with OK. So when screen knows the call is over
; (the carrier went), it skips all that, and its 2.4 s of guard times.
;
; The carrier: screen doesn't dial (the user types ATDT), so it watches
; the ACIA status the kernel's NMI keeps (TTY_ST, bit 5 DCD, bit 6 DSR,
; 1 = off) from the start. The first bit that comes on after the start is
; the carrier of the call (cmask): DSR if DSR alone came on, else DCD. A
; 6551 shows the carrier on DCD; VICE's C64/C128 ACIA with IP232 keeps DCD
; on and shows the call on DSR. When that bit goes off the call is over,
; and the status then is the new "no call" one for the next call. With no
; bit ever changing (VICE without IP232, a modem with AT&C0), screen can't
; tell, and hangs up with +++ATH as before. The chip itself ($DE01) is
; never read: that would clear its interrupt under the kernel's NMI.
;
; DTR is not dropped for it: VICE's TCP
; line (without IP232) doesn't pass DTR on, and many modems ignore DTR
; anyway (AT&D0). Meanwhile what the line sends waits in the receive ring
; and keys in the keyboard buffer. CTRL-A h on a line that is not a modem
; line does nothing.
;
; Note: init's login on /dev/ttyS0 reads the same receive ring (not on a
; modem line: there init starts no login); while screen has the line in
; binary mode, the login waits.
;
; vibed by Lenu

.include "../../include/breadbin.inc"
.import print, eprint, argn, perr

; tty_on lives in the kernel's LOWDATA ($02A7, first variable of tty.s):
; bit 6 set = a Hayes modem answered AT at boot (a modem line)
TTY_ON = $02A7
TTY_ST = $02A8          ; the ACIA status, kept by the NMI: bit 5 DCD, 6 DSR
DCD_MASK = $20          ; the carrier on a 6551 (SwiftLink, Turbo232)
DSR_MASK = $40          ; the carrier in VICE's C64 ACIA with IP232
GUARD  = 70            ; jiffies of silence around +++ (more than 1 s)
KBNDX   = $C6           ; KERNAL: keys in the keyboard buffer
KV_RVS  = $C7           ; KERNAL: reverse flag
KV_PNTR = $D3           ; KERNAL: cursor column in its logical line (0-79)
KV_QTSW = $D4           ; KERNAL: quote mode
KV_TBLX = $D6           ; KERNAL: cursor row
KV_INSRT = $D8          ; KERNAL: INST count (insert mode)
KV_LDTB1 = $D9          ; KERNAL: line link table, 25 bytes
KV_CLR  = $0286         ; KERNAL: current text colour
KV_LOCK = $0291         ; KERNAL: bit 7 = charset switching locked
CHROUT  = $FFD2
GETIN   = $FFE4
PLOT    = $FFF0
SCR     = $0400
COLR    = $D800
VIC_D018 = $D018        ; bit 1: lowercase charset
VIC_BORDER = $D020
VIC_BG  = $D021
BUFSZ   = 64

.macro setr0 lbl
        lda #<lbl
        sta r0
        lda #>lbl
        sta r0+1
.endmacro

.segment "ZEROPAGE"
scr:    .res 2          ; the row being drawn: screen RAM
colp:   .res 2          ;                       colour RAM
src:    .res 2          ; scroll: from (at the start: argv[1])
csrc:   .res 2
dst:    .res 2          ; scroll: to
cdst:   .res 2

.segment "CODE"
start:
        lda #0
        jsr SYS_ISATTY      ; X = 0 console, 1 serial line
        bcs @no
        txa
        beq @tty            ; it draws on the C64's screen: console only
@no:    lda #<s_notty
        ldx #>s_notty
        jmp fail
@tty:   lda argc
        cmp #2              ; first argument: -p or the device
        bcc @use
        lda #1
        jsr argn
        sta devp
        stx devp+1
        sta src
        stx src+1
        ldy #0              ; "-p": PETSCII
        lda (src),y
        cmp #'-'
        bne @arg
        iny
        lda (src),y
        cmp #'p'
        bne @use
        iny
        lda (src),y
        bne @use
        lda argc            ; then the device
        cmp #3
        bcc @use
        lda #1
        sta pmode
        lda #2
        jsr argn
        sta devp
        stx devp+1
        jmp @arg
@use:   lda #<s_usage
        ldx #>s_usage
        jmp fail
@arg:   lda KV_CLR          ; put back when leaving
        sta savcol
        lda VIC_BORDER
        sta savbd
        lda VIC_BG
        sta savbg
        lda KV_LOCK
        sta savlock
        lda #<s_welcome     ; the welcome text
        ldx #>s_welcome
        jsr print
        lda devp
        ldx devp+1
        jsr print
        lda #<s_dots
        ldx #>s_dots
        jsr print
        lda devp
        sta r0
        lda devp+1
        sta r0+1
        lda #O_RDWR | O_NONBLOCK
        jsr SYS_OPEN
        bcc @open
@err:   ldx devp            ; "screen: <device>: message"
        ldy devp+1
        jsr perr
        lda #1
        jmp SYS_EXIT
@open:  sta fd
        lda TTY_ST          ; the lines as they are now: no call yet
        sta cidle
        lda #DCD_MASK
        sta cmask
        lda #0
        sta incall
        sta known
        lda #$82           ; the line in binary mode: every byte as it is
        ldx fd
        jsr SYS_CONMODE
        bcs @err            ; EBUSY: another program has it
        lda #2              ; raw console keys, no console cursor
        jsr SYS_CONMODE
        lda #<s_help        ; the help line and the mode: the terminal is up
        ldx #>s_help
        jsr print
        lda pmode
        bne @pet
        lda #<s_ansi
        ldx #>s_ansi
        jsr print
        jsr enter_ansi
        jmp @main
@pet:   lda #<s_pet
        ldx #>s_pet
        jsr print
        jsr psync           ; the cursor where print left it
        lda KV_CLR          ; the colour in use is the default one (enter_pet
        and #15             ; takes it from defcol; without this it is 0 =
        sta defcol          ; black, as enter_ansi is not run first)
        jsr enter_pet

@main:  jsr cur_draw
        jsr carrier
        lda KBNDX          ; a key waiting?
        beq @line
        php
        sei
        jsr GETIN
        plp
        cmp #0
        beq @line
        jsr dokey
@line:  setr0 ibuf
        lda #BUFSZ
        sta r1
        lda #0
        sta r1+1
        lda fd              ; all the line has, without waiting
        jsr SYS_READ
        bcc @got
        cmp #EAGAIN
        bne quit            ; the line failed
        lda KBNDX
        bne @main
        jsr SYS_YIELD       ; nothing to do: let others run
        jmp @main
@got:   lda r1
        beq quit
        sta n
        jsr cur_hide
        ldx #0
@feed:  stx ip
        lda ibuf,x
        jsr feed
        ldx ip
        inx
        cpx n
        bne @feed
        jmp @main

; quit: hang up a modem line, the line and the console back to cooked,
; the console's colours and charset back, a clear screen
quit:   jsr cur_hide
        bit TTY_ON          ; a modem line: hang up first (bit 6 -> V)
        bvc @stop
        jsr hangif
        jsr drain           ; the modem's answer (ATH echo, OK) must not
@stop:  lda #$80            ; be left in the ring for the next reader
        ldx fd
        jsr SYS_CONMODE
        lda fd
        jsr SYS_CLOSE
        lda #0
        jsr SYS_CONMODE
        lda savcol
        sta KV_CLR
        lda #0
        sta KV_RVS
        sta KV_QTSW
        sta KV_INSRT
        lda savbd
        sta VIC_BORDER
        lda savbg
        sta VIC_BG
        lda savlock
        sta KV_LOCK
        lda VIC_D018        ; the console's lowercase charset again
        ora #2
        sta VIC_D018
        lda #<s_bye         ; clears the screen: the console's own idea of
        ldx #>s_bye         ; it is out of date
        jsr print
        lda #0
        jmp SYS_EXIT

; drain: read and drop all that waits on the line (it is O_NONBLOCK: the
; first EAGAIN or an empty read ends it)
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

; dokey: A = a key (PETSCII, from GETIN)
dokey:  ldx prefix
        bne @pfx
        cmp #$01            ; CTRL-A or CLR/HOME: the prefix
        beq @set
        cmp #$13
        bne @tr
@set:   sta prefix
        rts
@pfx:   ldx #0
        stx prefix
        cmp #$01            ; the prefix twice: a CTRL-A to the line
        beq @ca
        cmp #$13
        beq @ca
        ; the letters are lowercase only: unshifted, PETSCII $41-$5A ('A'-'Z'
        ; here); SHIFT gives $C1-$DA, which does nothing
        cmp #'K'            ; k: quit
        bne @h
        jmp quit
@h:     cmp #'H'            ; h: hang up, stay in screen
        bne @cl
        bit TTY_ON          ; a modem line only (bit 6 -> V): on any other
        bvc @r              ; line there is nothing to hang up
        jmp hangif
@cl:    cmp #'C'            ; c: clear the screen
        bne @r
        jmp clrkey
@ca:    lda #$01
        jmp put1
@tr:    ldx pmode           ; -p: as the C64 sends it
        bne put1
        cmp #$0d            ; RETURN: CR
        beq put1
        cmp #$14            ; INST/DEL: BS
        bne @n1
        lda #$08
        bne put1
@n1:    ldx #3              ; cursor keys -> ESC [ A-D
@c:     cmp ktab,x
        beq @esc
        dex
        bpl @c
        cmp #$93            ; SHIFT CLR: form feed
        bne @n2
        lda #$0c
        bne put1
@n2:    cmp #$20            ; control codes: as they are
        bcc put1
        jsr to_ascii
        bne put1
@r:     rts                 ; nothing for it
@esc:   lda ltab,x
        sta out+2
        lda #ESC
        sta out
        lda #'['
        sta out+1
        ldx #3
        jmp putn

; to_ascii: A = PETSCII $20-$FF -> ASCII, Z set (A = 0) if none (the
; console's raw-key translation, con.s)
to_ascii:
        cmp #$41
        bcc @same
        cmp #$5b
        bcc @low
        cmp #$5f
        beq @under
        bcc @same
        cmp #$61
        bcc @none
        cmp #$7b
        bcc @up
        cmp #$dd
        beq @bar
        cmp #$a9            ; shift+pound: where emulators put a PC's '|'
        beq @bar
        cmp #$a4            ; where emulators put a PC's '_'
        beq @under
        cmp #$c1
        bcc @none
        cmp #$db
        bcs @none
        and #$7f
        rts
@low:   ora #$20
        rts
@up:    and #$df
        rts
@under: lda #$5f
        rts
@bar:   lda #$7c
        rts
@same:  ora #0
        rts
@none:  lda #0
        rts

; put1: A = a byte -> the line.  putn: X bytes of out -> the line
put1:   sta out
        ldx #1
putn:   stx r1
        lda #0
        sta r1+1
        setr0 out
        lda fd
        jmp SYS_WRITE

; putp: X bytes at A/Y -> the line
putp:   sta r0
        sty r0+1
        stx r1
        lda #0
        sta r1+1
        lda fd
        jmp SYS_WRITE

; carrier: follow the call on a modem line (see the top). incall: 1 while
; the carrier bit (cmask) is on; known: a carrier bit was seen to change,
; so incall can be trusted
carrier: bit TTY_ON         ; a modem line only (bit 6 -> V)
        bvc @r
        lda incall
        bne @in
        lda TTY_ST          ; no call: did a line come on?
        eor #$ff            ; 1 = on now
        and cidle           ; ... and off with no call
        and #DCD_MASK|DSR_MASK
        beq @r
        ldx #DCD_MASK       ; DSR only if DSR alone came on
        cmp #DSR_MASK
        bne @s
        ldx #DSR_MASK
@s:     stx cmask
        lda #1
        sta incall
        sta known
@r:     rts
@in:    lda TTY_ST          ; in a call: is the carrier still on?
        and cmask
        beq @r
        lda TTY_ST          ; gone: this is how "no call" looks now
        sta cidle
        lda #0
        sta incall
        rts

; hangif: hang up unless the call is known to be over already
hangif: lda known
        beq hangup          ; the carrier can't be told: hang up anyway
        lda incall
        bne hangup
        rts

; hangup: +++ between two guard times, then ATH CR; then a moment more,
; so the modem's answer has come before screen goes on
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

; fail: the message at A/X on stderr, exit code 1
fail:   jsr eprint
        lda #1
        jmp SYS_EXIT

; ---------------------------------------------------------------------
; reset: ANSI attributes, modes and margins as at the start
reset:  lda #$ff
        sta fgidx
        sta bgidx
        sta bgcol
        lda #0
        sta bold
        sta rev
        sta wrap
        sta st
        sta top
        sta sv_row
        sta sv_cx
        lda #24
        sta bot
        lda #1
        sta awrap
        sta curvis
        lda defcol
        sta curcol
        sta sv_col
        rts

; rowptr: X = row -> scr, colp.  setrow: the cursor's row
setrow: ldx row
rowptr: lda rowlo,x
        sta scr
        sta colp
        lda rowhi,x
        sta scr+1
        clc
        adc #>(COLR - SCR)
        sta colp+1
        rts

; psync: row, cx = the KERNAL's cursor (its column counts in a logical
; line of up to two rows; its row is the cursor's own)
psync:  lda KV_TBLX
        cmp #25
        bcc @r
        lda #24
@r:     sta row
        lda KV_PNTR
        cmp #40
        bcc @c
        sbc #40
@c:     sta cx
        rts

; cur_draw / cur_hide: our cursor, a reversed cell (in PETSCII mode where
; the KERNAL's cursor is)
cur_draw:
        lda cur_on
        bne @r
        lda curvis
        beq @r
        lda mode
        bne @a
        jsr psync
@a:     lda row
        sta cur_r
        tax
        jsr rowptr
        ldy cx
        sty cur_c
        lda (scr),y
        sta cur_ch
        eor #$80
        sta (scr),y
        lda #1
        sta cur_on
@r:     rts

cur_hide:
        lda cur_on
        beq @r
        ldx cur_r
        jsr rowptr
        ldy cur_c
        lda cur_ch
        sta (scr),y
        lda #0
        sta cur_on
@r:     rts

; ---------------------------------------------------------------------
; PETSCII mode: the KERNAL draws

; pfeed: A = one byte from the line, in PETSCII mode
pfeed:  ldx pe              ; ESC pending: is it ESC [ ?
        beq @n
        ldx #0
        stx pe
        cmp #'['
        bne @n              ; no: the ESC is dropped, this byte is data
        jsr enter_ansi
        lda #'['            ; we are inside the CSI
        jmp esc
@n:     cmp #$1b
        bne @c
        sta pe
        rts
@c:     cmp #$08            ; lock / unlock the case: ignored
        beq @r
        cmp #$09
        bne pchr
@r:     rts

; pchr: A -> CHROUT
pchr:   cmp #$93            ; clear: done here, see pclear
        beq pclear
        php                 ; no other process draws in the middle
        sei
        jsr CHROUT
        lda #0              ; quote and insert mode off after every byte,
        sta KV_QTSW         ; as C64 terminal programs do: a " in a picture
        sta KV_INSRT        ; must not turn the next control codes into
        plp                 ; characters
        rts

; pclear: $93 from the line, without CHROUT. The KERNAL clears a row at a
; time and the colour cell by cell, ~57 ms a screen; BBS pictures start
; with up to four clears ({clr} cr {clr} ...), and at 9600 baud that is
; more than the receive ring holds while screen is busy: the bytes after
; them were lost. This is ~12 ms and leaves what the
; KERNAL leaves: spaces in the current colour, every row a line of its
; own, the cursor at home.
pclear: php
        sei
        ldy KV_CLR
        ldx #250
@l:     lda #' '
        sta SCR-1,x
        sta SCR+249,x
        sta SCR+499,x
        sta SCR+749,x
        tya
        sta COLR-1,x
        sta COLR+249,x
        sta COLR+499,x
        sta COLR+749,x
        dex
        bne @l
        jsr links
        ldx #0
        ldy #0
        clc
        jsr PLOT
        plp
        rts

; links: every row a line of its own (the KERNAL's line link table)
links:  ldx #24
@l:     lda rowhi,x
        ora #$80
        sta KV_LDTB1,x
        dex
        bpl @l
        rts

; ---------------------------------------------------------------------
; the switch between the modes

; clrkey: CTRL-A c, a clear screen in the starting colour with reverse off
; (in ANSI mode all attributes, as ESC c resets them). Only the display:
; nothing goes on the line. Our cursor first: it would put its old cell
; back on the cleared screen.
clrkey: jsr cur_hide
        lda savcol          ; the colour at the start, as quit puts back
        and #15             ; (defcol may be one the line left on when it
        sta defcol          ; switched to ANSI)
        lda mode
        beq @pet
        jsr reset
        jsr clr_all
        jmp home
@pet:   lda defcol
        sta KV_CLR
        lda #0
        sta KV_RVS
        sta KV_QTSW
        sta KV_INSRT
        jmp pclear

; switch: Ctrl-A p
switch: lda mode
        beq enter_ansi      ; PETSCII -> ANSI
        jsr enter_pet       ; ANSI -> PETSCII, on a clear screen
        lda #$93
        jmp pchr

; enter_pet: the cursor (row, cx) and the default colour go to the KERNAL;
; reverse, quote and insert mode off, every row a line of its own, case
; changes allowed
enter_pet:
        lda #0
        sta mode
        sta pe
        jsr reset
        lda curcol
        sta KV_CLR
        lda #0
        sta KV_RVS
        sta KV_QTSW
        sta KV_INSRT
        sta KV_LOCK
        jsr links
        ldx row
        ldy cx
        clc
        jmp PLOT

; enter_ansi: the KERNAL's cursor and colour become ours; the lowercase
; charset (the ANSI tables are for it), locked
enter_ansi:
        lda #1
        sta mode
        lda #0
        sta pe
        sta KV_RVS
        sta KV_QTSW
        sta KV_INSRT
        jsr psync
        lda KV_CLR
        and #15
        sta defcol
        lda #$80
        sta KV_LOCK
        lda VIC_D018
        ora #2
        sta VIC_D018
        jmp reset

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
        pha                 ; not p: the Ctrl-A held back first
        lda #1
        jsr @go
        pla
@nca:   cmp #1              ; Ctrl-A: look at the next byte
        bne @go
        sta ca
        rts
@go:    ldx mode
        bne afeed
        jmp pfeed

; afeed: A = one byte from the line, in ANSI mode
afeed:  cmp #$20
        bcs @nc
        jmp ctrl            ; control codes act in any state
@nc:    ldx st
        bne @state
        cmp #$7f
        ;; beq @r              ; DEL: nothing
        beq @del
        jsr map
        jmp putc
@del:   lda #0              ; DEL: as BS
        sta wrap
        lda cx
        beq @r              ; start of line
        dec cx
        rts
@state: cpx #1
        bne @s2
        jmp esc
@s2:    cpx #2
        bne @s3
        jmp csi
@s3:    lda #0              ; ESC ( x and the like: x is dropped
        sta st
@r:     rts

; map: A = a byte $20-$FF -> its screen code (lowercase charset)
map:    cmp #$80
        bcs @hi
        cmp #$40
        bcc @r              ; $20-$3F: the same
        tax
        lda asctab-$40,x
@r:     rts
@hi:    tax
        lda cptab-$80,x
        rts

; putc: A = a screen code -> the cursor, then the cursor moves on
putc:   eor rev
        ldx bgcol           ; on a background: reversed, in its colour
        bmi @nb
        eor #$80
@nb:    pha
        lda wrap            ; the last column was written: wrap first
        beq @nw
        lda #0
        sta wrap
        sta cx
        jsr index
@nw:    jsr setrow
        ldy cx
        pla
        sta (scr),y
        lda bgcol
        bpl @bc
        lda curcol
@bc:    sta (colp),y
        cpy #39
        bcc @inc
        lda awrap
        sta wrap
        rts
@inc:   inc cx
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
@c2:    ldx #0
        stx wrap
        cmp #13
        bne @c3
        stx cx
        rts
@c3:    cmp #10
        bcc @c4
        cmp #13
        bcs @r              ; 14-31: nothing
        jmp index           ; LF, VT, FF
@c4:    cmp #8
        bne @c5
        lda cx
        beq @r
        dec cx
        rts
@c5:    cmp #9
        bne @c6
        lda cx
        ora #7
        cmp #39
        bcs @t
        adc #1
@t:     sta cx
        rts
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

; ---------------------------------------------------------------------
; ESC x
esc:    ldx #0
        stx st
        stx wrap
        cmp #'['
        bne @e1
        lda #2
        sta st
        stx np
        stx priv
        stx par
        stx par+1
        stx par+2
        stx par+3
        rts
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
        stx cx
        jmp index
@e6:    cmp #'c'
        bne @e7
        jsr reset
        jsr clr_all
        jmp home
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
@go:    cmp #'m'            ; moving the cursor ends a pending wrap
        beq @sgr
        ldy #0
        sty wrap
@sgr:   lda jhi,x           ; rts to the routine (no jmp (): its page bug)
        pha
        lda jlo,x
        pha
        rts

; n1: A = the first parameter, 0 counting as 1
n1:     lda par
        bne @r
        lda #1
@r:     rts

; tocol / torow: A = a 1-based parameter (0 = 1) -> 0-based, clamped
tocol:  jsr dec0
        cmp #40
        bcc @r
        lda #39
@r:     rts
torow:  jsr dec0
        cmp #25
        bcc @r
        lda #24
@r:     rts
dec0:   sec
        sbc #1
        bcs @r
        lda #0
@r:     rts

c_up:   jsr n1              ; CSI n A
        sta tmp
        lda row
        sec
        sbc tmp
        bcs @s
        lda #0
@s:     sta row
        rts
c_down: jsr n1              ; CSI n B
        clc
        adc row
        bcs @c
        cmp #25
        bcc @s
@c:     lda #24
@s:     sta row
        rts
c_right:
        jsr n1              ; CSI n C
        clc
        adc cx
        bcs @c
        cmp #40
        bcc @s
@c:     lda #39
@s:     sta cx
        rts
c_left: jsr n1              ; CSI n D
        sta tmp
        lda cx
        sec
        sbc tmp
        bcs @s
        lda #0
@s:     sta cx
        rts
c_nextl:
        jsr c_down          ; CSI n E
        lda #0
        sta cx
        rts
c_prevl:
        jsr c_up            ; CSI n F
        lda #0
        sta cx
        rts
c_col:  lda par             ; CSI n G
        jsr tocol
        sta cx
        rts
c_row:  lda par             ; CSI n d
        jsr torow
        sta row
        rts
c_pos:  lda par             ; CSI row ; col H (and f)
        jsr torow
        sta row
        lda par+1
        jsr tocol
        sta cx
        rts
home:   lda #0
        sta row
        sta cx
        rts

; CSI n J: 0 to the end of the screen, 1 from its start, 2 all (and home,
; as ANSI.SYS does: BBSes count on it)
c_ed:   lda par
        bne @e1
        jsr eol             ; 0: the rest of this line, the rows below
        ldx row
@l0:    inx
        cpx #25
        bcs @r
        jsr clr_row
        jmp @l0
@e1:    cmp #1
        bne @e2
        jsr bol             ; 1: the rows above, this line up to us
        ldx row
@l1:    dex
        bmi @r
        jsr clr_row
        jmp @l1
@e2:    jsr clr_all
        jmp home
@r:     rts

; CSI n K: 0 to the end of the line, 1 from its start, 2 all of it
c_el:   lda par
        beq eol
        cmp #1
        beq bol
        ldx row
        jmp clr_row
eol:    lda cx
        ldx #39
        jmp span
bol:    lda #0
        ldx cx
        jmp span

; CSI n X: n characters from the cursor
c_ech:  jsr n1
        clc
        adc cx
        bcs @c
        sbc #0              ; carry clear: - 1
        cmp #40
        bcc @s
@c:     lda #39
@s:     tax
        lda cx
        ; fall through

; span: blank columns A..X of the cursor's row
span:   sta tmp
        stx tmp2
        jsr setrow
        jsr blank
        ldy tmp
@l:     cpy tmp2
        beq @w
        bcs @r
@w:     lda bch
        sta (scr),y
        lda bcol
        sta (colp),y
        iny
        bne @l
@r:     rts

; clr_row: X = row, blanked.  clr_all: every row
clr_row:
        jsr rowptr
        jsr blank
        ldy #39
@l:     lda bch
        sta (scr),y
        lda bcol
        sta (colp),y
        dey
        bpl @l
        rts
; blank: bch/bcol = an erased cell: a space in the text colour, or on a
; background a reversed space in its colour (X kept)
blank:  lda bgcol
        bmi @n
        sta bcol
        lda #$a0
        sta bch
        rts
@n:     lda curcol
        sta bcol
        lda #$20
        sta bch
        rts

clr_all:
        ldx #24
@l:     jsr clr_row
        dex
        bpl @l
        rts

; CSI n L / M: insert / delete n lines at the cursor (inside the region)
c_il:   jsr inreg
        bcs @r
        jsr n1
        sta tmp3
@l:     lda row
        ldx bot
        jsr scr_down
        dec tmp3
        bne @l
        lda #0
        sta cx
@r:     rts
c_dl:   jsr inreg
        bcs @r
        jsr n1
        sta tmp3
@l:     lda row
        ldx bot
        jsr scr_up
        dec tmp3
        bne @l
        lda #0
        sta cx
@r:     rts
; inreg: carry clear if the cursor is inside the scroll region
inreg:  lda row
        cmp top
        bcc @no
        lda bot
        cmp row
        bcc @no
        clc
        rts
@no:    sec
        rts

; CSI n P / @: delete / insert n characters at the cursor
c_dch:  jsr n1
        jsr cnt
        jsr setrow
        ldy cx              ; move cx+n.. left by n
@l:     tya
        clc
        adc tmp
        cmp #40
        bcs @fill
        sty tmp2
        tay
        lda (scr),y
        pha
        lda (colp),y
        ldy tmp2
        sta (colp),y
        pla
        sta (scr),y
        iny
        bne @l
@fill:  tya                 ; blank the last n
        ldx #39
        jmp span
c_ich:  jsr n1
        jsr cnt
        jsr setrow
        ldy #39             ; move ..39-n right by n
@l:     tya
        sec
        sbc tmp
        bcc @fill
        cmp cx
        bcc @fill
        sty tmp2
        tay
        lda (scr),y
        pha
        lda (colp),y
        ldy tmp2
        sta (colp),y
        pla
        sta (scr),y
        dey
        bpl @l
@fill:  lda cx              ; blank cx .. cx+n-1
        clc
        adc tmp
        sbc #0
        tax
        lda cx
        jmp span
; cnt: A = n -> tmp = min(n, 40 - cx)
cnt:    sta tmp
        lda #40
        sec
        sbc cx
        cmp tmp
        bcs @r
        sta tmp
@r:     rts

; CSI top ; bottom r: the scroll region; the cursor goes home
c_stbm: lda par
        jsr torow
        sta tmp
        lda par+1
        bne @b
        lda #25
@b:     jsr torow
        cmp tmp
        beq @all
        bcs @ok
@all:   lda #0
        sta tmp
        lda #24
@ok:    sta bot
        lda tmp
        sta top
        jmp home

; CSI ? n h / l: 25 the cursor, 7 wrapping
c_set:  lda #1
        .byte $2c           ; bit abs: skip the lda #0
c_res:  lda #0
        ldx priv
        beq @r
        ldx par
        cpx #25
        bne @w
        sta curvis
        rts
@w:     cpx #7
        bne @r
        sta awrap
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
        lda row
        jsr dec1
        lda #';'
        sta rbuf,y
        iny
        lda cx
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

; reply: Y bytes at A/X -> the line
reply:  sta r0
        stx r0+1
        sty r1
        lda #0
        sta r1+1
        lda fd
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
        beq @j
        bcs @dn
@j:     jmp @l              ; the next parameter (too far for a branch)
@dn:
        ; the colour from fgidx and bold
        lda fgidx
        bmi @def
        ora bold
        tax
        lda ctab,x
        bpl @fs             ; always: 0-15
@def:   lda defcol
@fs:    sta curcol
        ; fall through

; setbg: bgcol = the C64 colour of bgidx, $ff for none (also when it is
; the screen's own background)
setbg:  lda bgidx
        bmi @nb
        tax
        lda ctab,x
        sta tmp
        lda $d021
        and #15
        cmp tmp
        beq @nb
        lda tmp
        .byte $2c           ; bit abs: skip the lda #$ff
@nb:    lda #$ff
        sta bgcol
        rts

; ---------------------------------------------------------------------
; save / restore: the cursor and its attributes (ESC 7 / 8, CSI s / u)
save:   lda row
        sta sv_row
        lda cx
        sta sv_cx
        lda curcol
        sta sv_col
        lda fgidx
        sta sv_fg
        lda bold
        sta sv_bold
        lda rev
        sta sv_rev
        lda bgidx
        sta sv_bgi
        lda bgcol
        sta sv_bgc
        rts
restore:
        lda sv_row
        sta row
        lda sv_cx
        sta cx
        lda sv_col
        sta curcol
        lda sv_fg
        sta fgidx
        lda sv_bold
        sta bold
        lda sv_rev
        sta rev
        lda sv_bgi
        sta bgidx
        lda sv_bgc
        sta bgcol
        lda #0
        sta wrap
        rts

; index: down a line, scrolling the region at its bottom
index:  lda row
        cmp bot
        beq @s
        cmp #24
        bcs @r
        inc row
@r:     rts
@s:     lda top
        ldx bot
        bne scr_up          ; always (bot > top >= 0)

; rindex: up a line, scrolling the region down at its top
rindex: lda row
        cmp top
        beq @s
        cmp #0
        beq @r
        dec row
@r:     rts
@s:     ldx bot
        jmp scr_down

; scr_up: rows A..X move up one, row X is blanked. The whole screen has
; a fast path (absolute copies, about 17 ms)
scr_up: cmp #0
        bne @sl
        cpx #24
        beq @fast
@sl:    jmp @slow
@fast:  ldx #39
@f:     .repeat 24, I
        lda SCR+40*(I+1),x
        sta SCR+40*I,x
        .endrepeat
        .repeat 24, I
        lda COLR+40*(I+1),x
        sta COLR+40*I,x
        .endrepeat
        dex
        bmi @fd
        jmp @f
@fd:    ldx #24
        jmp clr_row
@slow:  stx tmp2
        tax
@l:     cpx tmp2
        bcs @clr
        jsr rowptr
        jsr to_dst
        inx
        jsr rowptr
        jsr copyrow
        jmp @l
@clr:   ldx tmp2
        jmp clr_row

; scr_down: rows A..X move down one, row A is blanked
scr_down:
        sta tmp
@l:     cpx tmp
        beq @clr
        bcc @clr
        jsr rowptr
        jsr to_dst
        dex
        jsr rowptr
        jsr copyrow
        jmp @l
@clr:   ldx tmp
        jmp clr_row

; to_dst: scr/colp -> dst/cdst.  copyrow: scr/colp's row -> dst/cdst's
to_dst: lda scr
        sta dst
        sta cdst
        lda scr+1
        sta dst+1
        lda colp+1
        sta cdst+1
        rts
copyrow:
        lda scr
        sta src
        sta csrc
        lda scr+1
        sta src+1
        lda colp+1
        sta csrc+1
        ldy #39
@c:     lda (src),y
        sta (dst),y
        lda (csrc),y
        sta (cdst),y
        dey
        bpl @c
        rts

; ---------------------------------------------------------------------
.segment "RODATA"
; final bytes and their routines
ftab:   .byte "ABCDEFGHfdJKXLMP@rhlsunc", "m"
ntab = * - ftab
; -1 each: they are reached by rts
.define JT c_up-1, c_down-1, c_right-1, c_left-1, c_nextl-1, c_prevl-1, c_col-1, c_pos-1, c_pos-1, c_row-1, c_ed-1, c_el-1, c_ech-1, c_il-1, c_dl-1, c_dch-1, c_ich-1, c_stbm-1, c_set-1, c_res-1, c_save-1, c_rest-1, c_dsr-1, c_da-1, c_sgr-1
jlo:    .lobytes JT
jhi:    .hibytes JT
.assert * - jhi = ntab, error, "ftab and the jump table differ"

rowlo:  .repeat 25, I
        .byte <(SCR+40*I)
        .endrepeat
rowhi:  .repeat 25, I
        .byte >(SCR+40*I)
        .endrepeat

; ANSI colours -> C64: black red green yellow blue magenta cyan white,
; then the bright ones (bold or 90-97)
ctab:   .byte 0, 2, 5, 9, 6, 4, 3, 15
        .byte 11, 10, 13, 7, 14, 4, 3, 1

; ASCII $40-$7F -> screen codes (lowercase charset): \ is the pound sign,
; ^ the up arrow, _ a low line, | a vertical line, as on the console
asctab: .byte $00
        .repeat 26, I
        .byte $41+I         ; A-Z
        .endrepeat
        .byte $1b, $1c, $1d, $1e, $64, $27
        .repeat 26, I
        .byte $01+I         ; a-z
        .endrepeat
        .byte $1b, $5d, $1d, $2d, $20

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

ktab:   .byte $91, $11, $1d, $9d    ; CRSR up down right left
ltab:   .byte "ABCD"
s_welcome: .byte "Welcome to screen.", 10, "Connecting to ", 0
s_dots: .byte "...", 10, 0
s_help: .byte "C-a: k)quit h)hangup c)clear C-a)C-a", 10, 0  ; at most 39 wide
s_ansi: .byte "ANSI mode", 10, 10, 0
s_pet:  .byte "PETSCII mode", 10, 10, 0
s_bye:  .byte 12, "[screen is terminating]", 10, 0
s_esc:  .byte "+++"
s_ath:  .byte "ATH", 13
s_usage: .byte "usage: screen [-p] /dev/ttyS0", 10, 0
s_notty: .byte "screen: needs the console", 10, 0

.segment "BSS"
ibuf:   .res BUFSZ
rbuf:   .res 10
out:    .res 3
devp:   .res 2
fd:     .res 1
prefix: .res 1
pmode:  .res 1          ; 1: -p, PETSCII keys
savcol: .res 1
savbd:  .res 1
savbg:  .res 1
savlock: .res 1
cidle:  .res 1          ; TTY_ST with no call
cmask:  .res 1          ; the carrier bit: DCD_MASK or DSR_MASK (1 = off)
incall: .res 1          ; 1: the carrier is on
known:  .res 1          ; 1: a carrier bit was seen to change
n:      .res 1
ip:     .res 1
mode:   .res 1          ; 0 PETSCII, 1 ANSI
ca:     .res 1          ; the last byte was Ctrl-A (either mode)
pe:     .res 1          ; PETSCII: the last byte was ESC
st:     .res 1          ; 0 text, 1 after ESC, 2 in ESC [, 3 drop one byte
np:     .res 1          ; index of the parameter being read
par:    .res 4
priv:   .res 1
row:    .res 1
cx:     .res 1
wrap:   .res 1          ; the last column was written: wrap before the next
awrap:  .res 1
top:    .res 1
bot:    .res 1
defcol: .res 1
curcol: .res 1
fgidx:  .res 1          ; $ff default, 0-7 normal, 8-15 bright
bold:   .res 1          ; 0 or 8
rev:    .res 1          ; 0 or $80
bgidx:  .res 1          ; $ff none, 0-7 normal, 8-15 bright
bgcol:  .res 1          ; its C64 colour, $ff none (or the screen's own)
bch:    .res 1          ; blank: an erased cell's code
bcol:   .res 1          ;        and its colour
curvis: .res 1
cur_on: .res 1
cur_r:  .res 1
cur_c:  .res 1
cur_ch: .res 1
sv_row: .res 1
sv_cx:  .res 1
sv_col: .res 1
sv_fg:  .res 1
sv_bold: .res 1
sv_rev: .res 1
sv_bgi: .res 1
sv_bgc: .res 1
tmp:    .res 1
tmp2:   .res 1
tmp3:   .res 1