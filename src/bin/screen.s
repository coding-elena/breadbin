; screen: an ANSI terminal on the serial line; telnet: a BBS and telnet
; client (telnet.s: this file with TELNET defined, see the end)
;
; The U64 disk's telnet (TELNET and UCI defined) has no modem: the
; Ultimate opens the TCP connection itself (ucinet.s), CTRL-A k closes it,
; and the session ends when the far end closes it.
;
;   screen /dev/ttyS0      connect the console to the device as an ANSI
;                          (VT100) terminal: a direct serial connection to
;                          a terminal, another computer, or a modem driven
;                          by hand with AT commands
;
; screen sends what is typed and shows what comes: it doesn't dial and has
; no PETSCII mode (those are telnet's, for ANSI and PETSCII BBSes and
; telnet hosts), but on a modem line it follows a call dialed by hand and
; can hang it up (see "Hanging up" and "The carrier", in telnet's part).
;
; Keys: CTRL-A k quits, hanging up first only if a call is up (the carrier
; came on, or the modem said CONNECT); CTRL-A h hangs up the modem always
; (a modem line only) and stays; CTRL-A c clears the screen and puts the
; default colour back with reverse off and lowercase, CTRL-A CTRL-A sends a
; CTRL-A. The letters are lowercase only (SHIFT does nothing). CLR/HOME is
; the prefix too. In telnet CTRL-A h is as k, and CTRL-A p changes between
; PETSCII and ANSI.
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
; The display: an ANSI (VT100) terminal drawn straight into screen RAM
; ($0400) and colour RAM ($D800), 40 x 25; CHROUT is not called (see afeed).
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
; Note: init's login on /dev/ttyS0 reads the same receive ring (not on a
; modem line: there init starts no login); while screen has the line in
; binary mode, the login waits.
;
; telnet (src/bin/telnet.s, this file with TELNET defined):
;
;   telnet [-p] host [port]   dial host:port (23 if none) and be its
;                             terminal: ANSI, or PETSCII with -p
;   telnet [-p] @id           dial entry id of /etc/phonebook
;
; /etc/phonebook has one entry a line, id=host[:port], as wifitcpser's
; phonebook: 1=bbs.example.org:6400. Other lines are skipped. (Not #id:
; the shell takes # for a comment.)
;
; It needs a modem line. It dials as fetch and lmb do: ATDT"host:port" CR,
; with no quotes on a WiFi SIXFOUR or an Ultimate's modem (tty_on bits 4,
; 3), and waits up to DIALTMO for the modem's word: a line starting with C
; (CONNECT) is the call, N, B or E (NO CARRIER, NO ANSWER, BUSY, ERROR) a
; failure, shown as the reason. From then on it is screen's terminal, with
; PETSCII as well (below), and these differences: CTRL-A k and CTRL-A h close the call (and quit); the call
; ending (the carrier, or NO CARRIER at the start of a line) prints
; "Connection closed by foreign host." and quits, after 2 s (farend).
;
; PETSCII (telnet -p, CTRL-A p):
;
; With -p (or after CTRL-A p) the keys go out as GETIN gives them, as a C64 sends them (only
; CTRL-A and CLR/HOME are kept back as the prefix). Only CTRL-A p typed here
; changes the key mode: if the line switches the display to ANSI (ESC [, Ctrl-A p), the keys
; stay PETSCII.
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
; Hanging up (screen and telnet; CTRL-A h, and CTRL-A k before it leaves) on a modem line:
; the Hayes escape, GUARD jiffies of silence, +++, GUARD jiffies of
; silence (the guard time: S12 = 50, 1 s, on tcpser and most modems), then
; ATH CR. Without a call the modem is in command mode already: it ignores
; the +++ and answers ATH with OK. So when telnet knows the call is over
; (the carrier went), it skips all that, and its 2.4 s of guard times.
;
; The carrier: telnet watches the ACIA status the kernel's NMI keeps (TTY_ST, bit 5 DCD, bit 6 DSR,
; 1 = off) from the start. The first bit that comes on after the start is
; the carrier of the call (cmask): DSR if DSR alone came on, else DCD. A
; 6551 shows the carrier on DCD; VICE's C64/C128 ACIA with IP232 keeps DCD
; on and shows the call on DSR. When that bit goes off the call is over,
; and the status then is the new "no call" one for the next call. With no
; bit ever changing (VICE without IP232, a modem with AT&C0), telnet can't
; tell, and hangs up with +++ATH anyway. The chip itself ($DE01) is
; never read: that would clear its interrupt under the kernel's NMI.
;
; DTR is not dropped for it: VICE's TCP
; line (without IP232) doesn't pass DTR on, and many modems ignore DTR
; anyway (AT&D0). Meanwhile what the line sends waits in the receive ring
; and keys in the keyboard buffer.
;
; Telnet (RFC 854) is what the far end may mix into the data: IAC ($FF)
; and a command. The modem may handle it (Zimodem, wifitcpser on port 23)
; or pass it on (a WiFi SIXFOUR, an Ultimate's modem); the line is in
; binary mode, so the kernel doesn't (see tnet). telnet:
;   accepts WILL ECHO and WILL SGA (the far end echoes, a key goes at once),
;   answers DO TTYPE with WILL, and SB TTYPE SEND with "ANSI" or "PETSCII"
;     (the display mode),
;   answers DO NAWS with WILL and the size, 40 x 25,
;   refuses every other WILL (DONT) and DO (WONT), ignores WONT and DONT,
;   takes IAC IAC as a data byte $FF, and sends a $FF key as IAC IAC.
; Once the far end has sent an IAC, RETURN goes as CR NUL (a telnet
; server's end of line); before that as CR, for a BBS that is no telnet
; server. Nothing is echoed here: the far end does it.
;
; vibed by Lenu

.include "../../include/breadbin.inc"
.import print, eprint, argn, perr
.macpack longbranch     ; jeq, jne
.ifdef UCI              ; the U64 disk's telnet: TCP through the Ultimate
.ifndef TELNET
.error "UCI is telnet's (screen is a serial terminal)"
.endif
.import uci_open, uci_read, uci_write, uci_close, uci_err
.endif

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
ENDWAIT = 2*60          ; jiffies (2 s) the screen stays when the far end hangs up
.ifdef TELNET
PLAIN   = $18           ; tty_on: a WiFi SIXFOUR or an Ultimate's modem
DIALTMO = 3600          ; jiffies to wait for the modem's word (60 s)
IAC     = $ff
MAXHOST = 60
PBMAX   = 1024          ; the most of /etc/phonebook read
.endif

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
.ifdef TELNET
@tty:   lda #1              ; argv: [-p] host [port]
        sta argi
        lda argc
        cmp #2
        bcc @use
        lda #1
        jsr argn
        sta src
        stx src+1
        ldy #0
        lda (src),y
        cmp #'-'
        bne @hst
        iny
        lda (src),y
        cmp #'p'
        bne @use
        iny
        lda (src),y
        bne @use
        lda #1
        sta pmode
        inc argi
@hst:   lda argi            ; the host is there, and at most a port after it
        cmp argc
        bcs @use
        adc #2
        cmp argc
        bcc @use
        lda argi
        jsr argn
        sta hostp
        stx hostp+1
        lda #0
        sta portp+1
        inc argi
        lda argi
        cmp argc
        bcs @nop
        jsr argn
        sta portp
        stx portp+1
@nop:
.ifdef UCI
        lda TTY_ON          ; the Ultimate's command interface, found at boot
        and #TTY_UCI
        bne @mk
        lda #<s_ucioff
        ldx #>s_ucioff
        jmp fail
@mk:    jsr phone           ; @id: the host from the phonebook
        jsr mkuci
        bcs @use
        jmp @arg
.else
        bit TTY_ON          ; a modem line only (bit 6 -> V)
        bvs @mk
        lda #<s_nomodem
        ldx #>s_nomodem
        jmp fail
@mk:    jsr phone           ; @id: the host from the phonebook
        jsr mkdial
        bcs @use
        lda #<s_dev
        sta devp
        lda #>s_dev
        sta devp+1
        jmp @arg
.endif
@use:   lda #<s_usage
        ldx #>s_usage
        jmp fail
.else
@tty:   lda argc
        cmp #2              ; the device
        bcc @use
        lda #1
        jsr argn
        sta devp
        stx devp+1
        sta src
        stx src+1
        ldy #0              ; not an option (PETSCII is telnet's)
        lda (src),y
        cmp #'-'
        bne @arg
@use:   lda #<s_usage
        ldx #>s_usage
        jmp fail
.endif
@arg:   lda #<s_bye
        sta byemsg
        lda #>s_bye
        sta byemsg+1
        lda KV_CLR          ; put back when leaving
        sta savcol
        lda VIC_BORDER
        sta savbd
        lda VIC_BG
        sta savbg
        lda KV_LOCK
        sta savlock
.ifdef TELNET
        lda #<s_try         ; Trying host...
        ldx #>s_try
.else
        lda #<s_welcome     ; the welcome text
        ldx #>s_welcome
.endif
        jsr print
.ifdef TELNET
        lda hostp
        ldx hostp+1
.else
        lda devp
        ldx devp+1
.endif
        jsr print
        lda #<s_dots
        ldx #>s_dots
        jsr print
.ifdef UCI
        lda #2              ; raw console keys, no console cursor
        jsr SYS_CONMODE
        lda #0
        sta n
        sta p0
        setr0 cmd           ; the host, uport the port (mkuci)
        lda uport
        ldx uport+1
        jsr uci_open
        bcc @up
        pha                 ; "telnet: Unable to connect: <why>"
        lda #<s_unable
        ldx #>s_unable
        jsr eprint
        pla
        jsr uci_err
        jsr eprint
        lda #<s_nl
        ldx #>s_nl
        jsr eprint
        lda #0              ; the console as it was
        jsr SYS_CONMODE
        lda #1
        jmp SYS_EXIT
.else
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
        sta wi
        sta online
        bit TTY_ON          ; not a modem: there is always somebody there
        bvs @mod
        inc online
@mod:
        lda #$82           ; the line in binary mode: every byte as it is
        ldx fd
        jsr SYS_CONMODE
        bcs @err            ; EBUSY: another program has it
        lda #2              ; raw console keys, no console cursor
        jsr SYS_CONMODE
.ifdef TELNET
        jsr dial
        bcc @up
        pha                 ; "telnet: Unable to connect: <the modem's
        txa                 ; word>"
        pha
        lda #<s_unable
        ldx #>s_unable
        jsr eprint
        pla
        tax
        pla
        jsr eprint
        lda #<s_nl
        ldx #>s_nl
        jsr eprint
        lda #$80            ; the line and the console as they were
        ldx fd
        jsr SYS_CONMODE
        lda fd
        jsr SYS_CLOSE
        lda #0
        jsr SYS_CONMODE
        lda #1
        jmp SYS_EXIT
.endif
.endif
.ifdef TELNET
@up:    lda #1              ; in the call
        sta online
        lda #<s_conn        ; Connected to host.
        ldx #>s_conn
        jsr print
        lda hostp
        ldx hostp+1
        jsr print
        lda #<s_dotnl
        ldx #>s_dotnl
        jsr print
.endif
        lda #<s_help        ; the help line and the mode: the terminal is up
        ldx #>s_help
        jsr print
.ifdef TELNET
        lda pmode
        bne @pet
        lda #<s_ansi
        ldx #>s_ansi
        jsr print
.endif
        jsr enter_ansi
        jmp @main
.ifdef TELNET
@pet:   lda #<s_pet
        ldx #>s_pet
        jsr print
        jsr psync           ; the cursor where print left it
        lda KV_CLR          ; the colour in use is the default one (enter_pet
        and #15             ; takes it from defcol; without this it is 0 =
        sta defcol          ; black, as enter_ansi is not run first)
        jsr enter_pet
.endif

@main:
.ifdef TELNET
        ldx p0              ; what came with CONNECT, after it
        cpx n
        bcs @m0
        lda n
        sta p0
        jsr cur_hide
        jsr feedbuf
@m0:
.endif
        jsr cur_draw
.ifndef UCI
        jsr carrier
.endif
.ifdef TELNET
        lda online          ; the call has ended
        bne @on
        jmp farend
@on:
.endif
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
.ifdef UCI
        jsr uci_read        ; all that has come, without waiting
        bcs @gone           ; the far end has closed
        cmp #0              ; (X = 0: BUFSZ < 256)
        bne @n
        lda KBNDX
        bne @main
        jsr SYS_YIELD       ; nothing to do: let others run
        jmp @main
@gone:  jmp farend
@n:     sta r1
.else
        lda fd              ; all the line has, without waiting
        jsr SYS_READ
        bcc @got
        cmp #EAGAIN
        bne quit            ; the line failed
        lda KBNDX
        bne @main
        jsr SYS_YIELD       ; nothing to do: let others run
        jmp @main
.endif
@got:   lda r1
        beq quit
        sta n
.ifdef TELNET
        sta p0              ; (nothing left over)
.endif
        jsr cur_hide
        ldx #0
        jsr feedbuf
        jmp @main

.ifdef TELNET
; farend: the far end has ended the call: its last words stay for ENDWAIT,
; as quit clears the screen
farend: lda #<s_closed
        sta byemsg
        lda #>s_closed
        sta byemsg+1
        lda #<ENDWAIT
        ldx #>ENDWAIT
        jsr SYS_SLEEP
        jmp quit
.endif

; feedbuf: ibuf from X to n -> the screen
feedbuf:
@feed:  stx ip
        lda ibuf,x
.ifdef TELNET
        jsr tnet            ; telnet's commands are not data
        bcs @nx
.endif
.ifndef UCI
        jsr watch
.endif
        ldx ip
        lda ibuf,x
.ifdef TELNET
        cmp #IAC            ; (a data $FF from IAC IAC: watch saw it)
        bne @fd
        ldy tn_st
        bne @nx
.endif
@fd:    jsr feed
@nx:    ldx ip
        inx
        cpx n
        bne @feed
        rts

; quit: hang up a call that is up, the line and the console back to
; cooked, the console's colours and charset back, a clear screen
quit:   jsr cur_hide
.ifdef UCI
        jsr uci_close       ; (the far end may have closed it already)
.else
        bit TTY_ON          ; a modem line: hang up first (bit 6 -> V)
        bvc @stop
        lda online          ; only a call that is up (no call, or it is over)
        beq @stop
        jsr hangif
        jsr drain           ; the modem's answer (ATH echo, OK) must not
@stop:  lda #$80            ; be left in the ring for the next reader
        ldx fd
        jsr SYS_CONMODE
        lda fd
        jsr SYS_CLOSE
.endif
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
        lda byemsg          ; clears the screen: the console's own idea of
        ldx byemsg+1        ; it is out of date
        jsr print
        lda #0
        jmp SYS_EXIT

.ifndef UCI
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

.endif

; dokey: A = a key (PETSCII, from GETIN)
dokey:  cmp #$03            ; RUN/STOP: the kernel sends SIGINT when it sees
        bne @k              ; it in the buffer, but GETIN here may take it
        jsr SYS_GETPID      ; first; then send it ourselves, as the kernel
        ldx #SIGINT         ; would (it ends us at once, without tidying)
        jsr SYS_KILL
        jmp SYS_YIELD
@k:     ldx prefix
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
@h:     cmp #'H'            ; h: hang up
        bne @cl
.ifdef TELNET
        jmp quit            ; (telnet: the call is all there is, as k)
.else
        bit TTY_ON          ; a modem line only (bit 6 -> V): on any other
        bvc @r              ; line there is nothing to hang up
        lda #0              ; always: the call may be up unseen
        sta online
        jmp hangup
.endif
@cl:
        cmp #'C'            ; c: clear the screen
        bne @pk
        jmp clrkey
@pk:
.ifdef TELNET
        cmp #'P'            ; p: the other mode
        bne @r
        jmp toggle
.else
        rts
.endif
@ca:    lda #$01
        jmp put1
@tr:
.ifdef TELNET
        ldx pmode           ; PETSCII: as the C64 sends it
        jne put1
.endif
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
.ifdef TELNET
        cmp #IAC            ; telnet: a data $FF is IAC IAC
        beq @two
        cmp #13             ; RETURN: CR NUL to a telnet server
        bne putn
        ldy tnseen
        beq putn
        lda #0
@two:   sta out+1
        inx
.endif
putn:   stx r1
        lda #0
        sta r1+1
        setr0 out
        jmp lwrite

; putp: X bytes at A/Y -> the line
putp:   sta r0
        sty r0+1
        stx r1
        lda #0
        sta r1+1
        jmp lwrite

; lwrite: r0/r1 as SYS_WRITE -> the line (telnet on the U64 disk: UCI)
lwrite:
.ifdef UCI
        jmp uci_write
.else
        lda fd
        jmp SYS_WRITE
.endif

.ifndef UCI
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
        sta online
@r:     rts
@in:    lda TTY_ST          ; in a call: is the carrier still on?
        and cmask
        beq @r
        lda TTY_ST          ; gone: this is how "no call" looks now
        sta cidle
        lda #0
        sta incall
        sta online
        rts

; watch: A = a byte from the line. online follows the modem's words, at the
; start of a line: CONNECT (then a space or the end: not CONNECTED TO ...)
; and NO CARRIER. The carrier says it too where there is one (carrier); the
; UP9600 line has none. wi: the next letter of words; 0 at the start of a
; line, $ff: not one of them
watch:  bit TTY_ON
        bvc @r
        ldx wi
        bmi @no
        bne @in
        ldx #w_con - words
        cmp words,x
        beq @m
        ldx #w_nc - words
@in:    cmp words,x
        bne @t
@m:     inx
        stx wi
        cpx #w_end - words
        bne @r
        ldy #0
        beq @set
@t:     cpx #w_sp - words   ; after CONNECT
        bne @no
        ldy #1
        cmp #' '
        beq @set
        cmp #13
        bne @no
@set:   sty online
@no:    ldx #0
        cmp #13
        beq @s
        cmp #10
        beq @s
        dex
@s:     stx wi
@r:     rts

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
.endif

.ifdef TELNET
; phone: if the host is @id, hostp = its entry in /etc/phonebook (ehost).
; A missing file or entry ends telnet with the reason
phone:  lda hostp
        sta src
        lda hostp+1
        sta src+1
        ldy #0
        lda (src),y
        cmp #'@'
        beq @pb
        rts
@pb:    inc src             ; the id
        bne @i
        inc src+1
@i:     lda (src),y
        bne @op
        lda #<s_usage
        ldx #>s_usage
        jmp fail
@op:    setr0 s_pbook
        lda #O_RDONLY
        jsr SYS_OPEN
        bcc @o
        ldx #<s_pbook       ; "telnet: /etc/phonebook: <the error>"
        ldy #>s_pbook
        jsr perr
        lda #1
        jmp SYS_EXIT
@o:     pha
        setr0 pbk
        lda #<(PBMAX-1)
        sta r1
        lda #>(PBMAX-1)
        sta r1+1
        pla
        pha
        jsr SYS_READ
        bcc @rd
        lda #0              ; (a failed read: nothing)
        sta r1
        sta r1+1
@rd:    pla
        jsr SYS_CLOSE
        clc                 ; its end: a 0
        lda #<pbk
        adc r1
        sta dst
        lda #>pbk
        adc r1+1
        sta dst+1
        ldy #0
        tya
        sta (dst),y
        lda #<pbk
        sta dst
        lda #>pbk
        sta dst+1
@ln:    ldy #0              ; a line: id=?
@c:     lda (src),y
        beq @ide
        cmp (dst),y
        bne @sk
        iny
        bne @c
@ide:   lda (dst),y
        cmp #'='
        bne @sk
        iny
        ldx #0
@cv:    lda (dst),y         ; the entry, up to a space or the line's end
        cmp #' '+1
        bcc @cve
        sta ehost,x
        inx
        iny
        cpx #MAXHOST
        bcc @cv
        bcs @nf
@cve:   cpx #0
        beq @nf
        lda #0
        sta ehost,x
        lda #<ehost
        sta hostp
        lda #>ehost
        sta hostp+1
        rts
@sk:    ldy #0              ; the next line
        lda (dst),y
        beq @nf
        inc dst
        bne @s1
        inc dst+1
@s1:    cmp #10
        beq @ln
        cmp #13
        beq @ln
        bne @sk
@nf:    lda #<s_tn          ; "telnet: @id: not in /etc/phonebook"
        ldx #>s_tn
        jsr eprint
        lda hostp
        ldx hostp+1
        jsr eprint
        lda #<s_notin
        ldx #>s_notin
        jmp fail

.ifdef UCI
; mkuci: cmd = the host (0-terminated), uport = the port: the host's own
; (host:port), else the port argument, else 23. C set: a host or port that
; can't be used (too long, a space or a control code, not a number)
mkuci:  lda hostp
        sta src
        lda hostp+1
        sta src+1
        ldy #0
@h:     lda (src),y
        beq @he
        cmp #':'
        beq @he
        cmp #' '+1
        jcc @bad            ; a space, a control code
        sta cmd,y
        iny
        cpy #MAXHOST
        bcc @h
@bad:   sec
        rts
@he:    cpy #0
        jeq @bad
        tax                 ; 0, or the host's ':'
        lda #0
        sta cmd,y
        txa
        beq @arg
        lda portp+1         ; a port in the host and one as an argument
        jne @bad
        iny                 ; the host's: after its ':'
        tya
        clc
        adc src
        sta src
        bcc @num
        inc src+1
        bne @num
@arg:   lda portp+1
        beq @23
        lda portp
        sta src
        lda portp+1
        sta src+1
@num:   lda #0
        sta uport
        sta uport+1
        ldy #0
@d:     lda (src),y
        beq @de
        sec
        sbc #'0'
        cmp #10
        jcs @bad
        sta tmp
        asl uport           ; uport * 10 + the digit, at most 65535
        rol uport+1
        jcs @bad
        lda uport
        sta dst
        lda uport+1
        sta dst+1
        asl uport
        rol uport+1
        jcs @bad
        asl uport
        rol uport+1
        jcs @bad
        lda uport
        adc dst
        sta uport
        lda uport+1
        adc dst+1
        sta uport+1
        jcs @bad
        lda uport
        adc tmp
        sta uport
        bcc @nx
        inc uport+1
        jeq @bad
@nx:    iny
        cpy #6
        bcc @d
        jcs @bad
@de:    cpy #0
        jeq @bad
        clc
        rts
@23:    lda #23
        sta uport
        lda #0
        sta uport+1
        clc
        rts
.else
; mkdial: cmd = ATDT"host:port" CR (no quotes on PLAIN modems), cmdl its
; length. The port is 23 if none is given and the host has none. C set: a
; host or port that can't be dialed (too long, a quote, not digits)
mkdial: ldx #0
@a:     lda s_atdt,x
        sta cmd,x
        inx
        cpx #4
        bne @a
        lda TTY_ON
        and #PLAIN
        sta plain
        bne @h0
        lda #'"'
        sta cmd,x
        inx
@h0:    lda hostp
        sta src
        lda hostp+1
        sta src+1
        ldy #0
        sty tmp             ; the host has a port of its own
@h:     lda (src),y
        beq @he
        cmp #'"'+1
        bcc @bad            ; a quote, a space, a control code
        cmp #':'
        bne @h1
        inc tmp
@h1:    sta cmd,x
        inx
        iny
        cpy #MAXHOST
        bcc @h
@bad:   sec
        rts
@he:    cpy #0
        beq @bad
        lda portp+1         ; a port argument?
        beq @np
        lda tmp
        bne @bad            ; and one in the host
        lda #':'
        sta cmd,x
        inx
        lda portp
        sta src
        lda portp+1
        sta src+1
        ldy #0
@p:     lda (src),y
        beq @pe
        cmp #'0'
        bcc @bad
        cmp #'9'+1
        bcs @bad
        sta cmd,x
        inx
        iny
        cpy #6
        bcc @p
        bcs @bad
@pe:    cpy #0
        beq @bad
        bne @q
@np:    lda tmp
        bne @q
        ldy #0
@d:     lda s_23,y
        sta cmd,x
        inx
        iny
        cpy #3
        bne @d
@q:     lda plain
        bne @cr
        lda #'"'
        sta cmd,x
        inx
@cr:    lda #13
        sta cmd,x
        inx
        stx cmdl
        clc
        rts

; dial: send cmd and wait for the modem's word. C clear: the call is up,
; ibuf from p0 to n is what came after CONNECT. C set: A/X = the reason
dial:   jsr drain
        lda #<cmd
        ldy #>cmd
        ldx cmdl
        jsr putp
        jsr SYS_TIME
        clc
        adc #<DIALTMO
        sta dl
        txa
        adc #>DIALTMO
        sta dh
        lda #1
        sta dbol
        lda #0
        sta n
        sta p0
@rd:    setr0 ibuf
        lda #BUFSZ
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_READ
        bcc @got
        cmp #EAGAIN
        jne @lerr
        jsr SYS_TIME        ; now - the deadline: past it?
        sec
        sbc dl
        txa
        sbc dh
        jpl @tmo
        jsr SYS_YIELD
        jmp @rd
@got:   lda r1
        jeq @lerr           ; an empty read: the line is gone
        sta n
        ldy #0
@p:     lda ibuf,y
        cmp #13
        beq @eol
        cmp #10
        beq @eol
        ldx dbol             ; the first letter of a line: what it is
        beq @in
        ldx #0
        stx dbol
        stx llen
        stx dkind
        cmp #'C'
        beq @k
        cmp #'N'
        beq @f
        cmp #'B'
        beq @f
        cmp #'E'
        bne @in
@f:     ldx #'F'
        .byte $2c           ; (skip the next 2 bytes)
@k:     ldx #'C'
        stx dkind
@in:    ldx llen            ; the line, for the reason
        cpx #39
        bcs @nx
        sta lbf,x
        inc llen
@nx:    iny
        cpy n
        bne @p
        jmp @rd
@eol:   ldx dbol
        bne @nx             ; (CR LF: the line ended already)
        ldx #1
        stx dbol
        ldx dkind
        cpx #'C'
        beq @con
        cpx #'F'
        bne @nx
        ldx llen
        lda #0
        sta lbf,x
        lda #<lbf
        ldx #>lbf
        sec
        rts
@con:   iny
        sty p0
        clc
        rts
@tmo:   lda #13             ; a key stops a modem dialing
        jsr put1
        lda #<s_tmo
        ldx #>s_tmo
        sec
        rts
@lerr:  lda #<s_lfail
        ldx #>s_lfail
        sec
        rts

.endif

; tnet: A = a byte from the line. C set: telnet's, not data. tn_st: 0
; data, 1 after IAC, 2 after WILL/WONT/DO/DONT (tn_cmd), 3 in SB, 4 IAC
; in SB. A data $FF (IAC IAC) leaves tn_st 0 and comes back with C clear
tnet:   ldx tn_st
        bne @st
        cmp #IAC
        bne @dat
        lda #1
        sta tn_st
        sta tnseen
        sec
        rts
@dat:   clc
        rts
@st:    cpx #1
        bne @s2
        ldx #0
        stx tn_st
        cmp #IAC            ; IAC IAC: a $FF
        beq @dat
        cmp #250            ; SB
        bne @c
        lda #3
        sta tn_st
        lda #0
        sta tn_sbn
        sec
        rts
@c:     cmp #251            ; WILL WONT DO DONT: an option follows
        bcc @used           ; the rest (NOP, GA, ...): nothing
        sta tn_cmd
        lda #2
        sta tn_st
@used:  sec
        rts
@s2:    cpx #2
        bne @s3
        ldx #0
        stx tn_st
        ldx tn_cmd
        cpx #251            ; WILL: DO for ECHO and SGA, else DONT
        bne @do
        ldx #253
        cmp #1
        beq @snd
        cmp #3
        beq @snd
        ldx #254
        bne @snd
@do:    cpx #253            ; DO: WILL for TTYPE and NAWS, else WONT
        bne @used           ; (WONT, DONT: nothing to say)
        ldx #251
        cmp #24
        beq @snd
        cmp #31
        beq @naws
        ldx #252
@snd:   sta out+2
        stx out+1
        lda #IAC
        sta out
        ldx #3
        jsr putn
        sec
        rts
@naws:  lda #<s_naws        ; WILL NAWS, then the size
        ldy #>s_naws
        ldx #s_naws_n
        jsr putp
        sec
        rts
@s3:    cpx #3
        bne @s4
        cmp #IAC
        bne @sbd
        lda #4
        sta tn_st
        sec
        rts
@sbd:   ldx tn_sbn          ; the option, then its first byte
        cpx #2
        bcs @used
        sta tn_sbo,x
        inc tn_sbn
        sec
        rts
@s4:    ldx #3              ; IAC in SB: SE ends it, anything else is data
        stx tn_st
        cmp #240
        bne @used
        ldx #0
        stx tn_st
        lda tn_sbo          ; TTYPE SEND: our type
        cmp #24
        bne @used
        lda tn_sbo+1
        cmp #1
        jne @used
        lda mode
        beq @tp
        lda #<s_tta
        ldy #>s_tta
        ldx #s_tta_n
        bne @tt
@tp:    lda #<s_ttp
        ldy #>s_ttp
        ldx #s_ttp_n
@tt:    jsr putp
        sec
        rts
.endif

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
.ifdef TELNET
        lda mode
        bne @a
        jsr psync
@a:
.endif
        lda row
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

.ifdef TELNET
; ---------------------------------------------------------------------
; PETSCII mode (telnet): the KERNAL draws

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

.endif

; clrkey: CTRL-A c, a clear screen in the starting colour with reverse off
; (in ANSI mode all attributes, as ESC c resets them). Only the display:
; nothing goes on the line. Our cursor first: it would put its old cell
; back on the cleared screen.
clrkey: jsr cur_hide
        lda VIC_D018        ; lowercase
        ora #2
        sta VIC_D018
        lda savcol          ; the colour at the start, as quit puts back
        and #15             ; (defcol may be one the line left on when it
        sta defcol          ; switched to ANSI)
.ifdef TELNET
        lda mode
        beq @pet
.endif
        jsr reset
        jsr clr_all
        jmp home
.ifdef TELNET
@pet:   lda defcol
        sta KV_CLR
        lda #0
        sta KV_RVS
        sta KV_QTSW
        sta KV_INSRT
        jmp pclear
.endif

.ifdef TELNET
; toggle: CTRL-A p, the other mode for the display and the keys, on a screen
; as CTRL-A c leaves it, with the mode's name
toggle: jsr cur_hide
        lda #0
        sta ca
        lda mode
        beq @ansi
        jsr enter_pet
        ldy #1
        ldx #t_pet - t_ansi
        bne @do
@ansi:  jsr enter_ansi
        ldy #0
        ldx #0
@do:    sty pmode
        stx ip
        jsr clrkey
@l:     ldx ip
        lda t_ansi,x
        beq @r
        ldy mode
        beq @p
        jsr afeed
        jmp @n
@p:     jsr pfeed
@n:     inc ip
        bne @l
@r:     rts

; switch: Ctrl-A p from the line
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

.endif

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
.ifdef TELNET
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
.else
feed:                       ; (screen: ANSI only)
.endif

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
        jmp lwrite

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
.ifndef TELNET
s_welcome: .byte "Welcome to screen.", 10, "Connecting to ", 0
.endif
s_dots: .byte "...", 10, 0
.ifdef TELNET
s_help: .byte "C-a: k)close c)clear C-a)C-a", 10   ; at most 39 wide
        .byte "     p)PETSCII/ANSI", 10, 0
.else
s_help: .byte "C-a: k)quit h)hangup c)clear C-a)C-a", 10, 10, 0
.endif
.ifdef TELNET
s_ansi: .byte "ANSI mode", 10, 10, 0
s_pet:  .byte "PETSCII mode", 10, 10, 0
.endif
.ifdef TELNET
s_bye:  .byte 12, "Connection closed.", 10, 0
.else
s_bye:  .byte 12, "[screen is terminating]", 10, 0
.endif
.ifdef TELNET
t_ansi: .byte "ANSI mode", 13, 10, 10, 0
t_pet:  .byte "PETSCII MODE", 13, 13, 0   ; (in PETSCII: petscii mode)
.endif
words:  .byte 0
w_con:  .byte "CONNECT"
w_sp:   .byte 0
w_nc:   .byte "NO CARRIER"
w_end:
s_esc:  .byte "+++"
s_ath:  .byte "ATH", 13
.ifdef TELNET
s_usage: .byte "usage: telnet [-p] host [port]", 10, 0
s_notty: .byte "telnet: needs the console", 10, 0
s_nomodem: .byte "telnet: no modem on /dev/ttyS0", 10, 0
.ifdef UCI
s_ucioff: .byte "telnet: UCI disabled: turn on the Ultimate's command interface", 10, 0
.endif
s_dev:  .byte "/dev/ttyS0", 0
s_try:  .byte "Trying ", 0
s_conn: .byte "Connected to ", 0
s_dotnl: .byte ".", 10, 0
s_nl:   .byte 10, 0
s_unable: .byte "telnet: Unable to connect: ", 0
s_tmo:  .byte "timed out", 0
s_lfail: .byte "the line failed", 0
s_closed: .byte 12, "Connection closed by foreign host.", 10, 0
s_atdt: .byte "ATDT"
s_pbook: .byte "/etc/phonebook", 0
s_tn:   .byte "telnet: ", 0
s_notin: .byte ": not in /etc/phonebook", 10, 0
s_23:   .byte ":23"
s_naws: .byte IAC, 251, 31, IAC, 250, 31, 0, 40, 0, 25, IAC, 240
s_naws_n = * - s_naws
s_tta:  .byte IAC, 250, 24, 0, "ANSI", IAC, 240
s_tta_n = * - s_tta
s_ttp:  .byte IAC, 250, 24, 0, "PETSCII", IAC, 240
s_ttp_n = * - s_ttp
.else
s_usage: .byte "usage: screen /dev/ttyS0", 10, 0
s_notty: .byte "screen: needs the console", 10, 0
.endif

.segment "BSS"
ibuf:   .res BUFSZ
rbuf:   .res 10
out:    .res 3
devp:   .res 2
fd:     .res 1
prefix: .res 1
pmode:  .res 1          ; 1: PETSCII keys (-p, CTRL-A p)
savcol: .res 1
savbd:  .res 1
savbg:  .res 1
savlock: .res 1
cidle:  .res 1          ; TTY_ST with no call
cmask:  .res 1          ; the carrier bit: DCD_MASK or DSR_MASK (1 = off)
incall: .res 1          ; 1: the carrier is on
known:  .res 1          ; 1: a carrier bit was seen to change
online: .res 1          ; 1: a call is up, or no modem is there (watch)
byemsg: .res 2          ; what quit prints
.ifdef TELNET
argi:   .res 1
hostp:  .res 2
portp:  .res 2          ; (high byte 0: none)
plain:  .res 1
cmd:    .res 80         ; ATDT"host:port" CR
cmdl:   .res 1
lbf:    .res 40         ; the modem's line while dialing
llen:   .res 1
dbol:   .res 1
dkind:  .res 1          ; the line: 'C' CONNECT, 'F' a failure, 0 other
dl:     .res 1          ; the deadline (jiffies, low 16 bits)
dh:     .res 1
p0:     .res 1          ; ibuf from here to n came after CONNECT
tn_st:  .res 1
tn_cmd: .res 1
tn_sbn: .res 1
tn_sbo: .res 2          ; SB: the option and its first byte
tnseen: .res 1          ; the far end has sent an IAC
ehost:  .res MAXHOST+1  ; the host of a phonebook entry
.ifdef UCI
uport:  .res 2          ; the port (mkuci)
.endif
pbk:    .res PBMAX      ; /etc/phonebook
.endif
wi:     .res 1          ; watch: the next letter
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