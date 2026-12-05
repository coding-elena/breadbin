; Breadbin serial terminal: /dev/ttyS0 on a SwiftLink or Turbo232 cartridge
; (a 6551 ACIA at $DE00, interrupting through the NMI line).
;
; Terminal 0 is the console (screen and keyboard), terminal 1 the serial
; line. A process's terminal is that of its standard input, or its
; parent's (tty_of); CTRL-C / CTRL-Z typed on a terminal go to that
; terminal's foreground processes only. docs/terminal.md is the user's
; guide, docs/design-tty.md the design.
;
; Kernel RAM is full, so almost nothing of this lives there. Each hook in
; the kernel is one `jsr` into code that is copied at boot to RAM the
; KERNAL leaves alone (Breadbin never uses tape):
;   LOWCODE  $0334-$03FF  the cassette buffer: the hooks
;   LOWDATA  $02A7-$02FF  unused by the KERNAL: variables, more hooks
;   JTCODE   the end of the $CF00 jump table page: tcall, tty_hold, read/write
;   HICODE / TTYBSS  under the KERNAL ROM: the driver, the send ring, the
;            line discipline and the ANSI translation, called with tcall
;   RXRING   $FE00-$FEFF  under the KERNAL ROM: the receive ring
;
; The NMI handler (main.s) calls tty_nmihook, which serves the ACIA through
; tty_nmi: bytes go between the chip and two rings (receive 256 bytes,
; send 128), and only flags are raised. The 60 Hz IRQ calls tty_tick
; (tty_irqhook), which acts on them: wakeups, signals, hangup (an NMI can
; interrupt the IRQ in the middle of wakeup, so the NMI never calls it).
;
; RTS flow control: when the receive ring holds RXSTOP bytes the NMI turns
; RTS off, and the other side stops sending (VICE stops reading its TCP
; line; a modem with RTS/CTS on stops); when a reader has taken it down
; below RXGO, rx_get turns it on again. The 6551 has no setting with RTS
; off and the transmit interrupt on: meanwhile tty_tick sends, a byte a
; jiffy (t_cmd says what the command register should be).
;
; Disk transfers are timed to the cycle: an NMI in one breaks it. The
; serial bus code calls tty_hold before each step; it turns the receive
; interrupt and RTS off (the other side should stop sending; the chip
; keeps one byte) for 3 jiffies, renewed on every call.
;
; vibed by Lenu
;

.include "k.inc"
.import bg_stop, fd_install, sigint_fg, sigtstp_fg, p_pslot

ACIA_DATA = $de00
ACIA_ST   = $de01       ; bit 7 IRQ, 5 DCD (1 = no carrier), 4 TDRE, 3 RDRF
ACIA_CMD  = $de02
ACIA_CTL  = $de03
CMD_IDLE  = $09         ; DTR, receive IRQ on, RTS on, transmit IRQ off
CMD_SEND  = $05         ; the same, and transmit IRQ on
CMD_HOLD  = $03         ; receive IRQ off, RTS off, transmit IRQ off
CMD_THR   = $01         ; DTR, receive IRQ on, RTS off, transmit IRQ off
RXSTOP    = 200         ; receive ring this full: RTS off (56 bytes to spare)
RXGO      = 50          ; and down to less than this: RTS on again
CTL_SPEED = $1c         ; 8N1, internal clock, 9600 baud on a SwiftLink
HOLDJ     = 3           ; jiffies a hold lasts after the last bus step
LBMAX     = 79
TXMASK    = $7f         ; the send ring: 128 bytes
TXNEED    = 8           ; room one translated byte may need (ESC [ 2 5 ; 4 0 H)

.export tty_boot, tty_init, tty_hold, tty_read, tty_write
.export tty_nmihook, tty_irqhook, tty_sigchk, tty_chrhook, tty_athook
.export tty_rdhook, tty_wrhook, tty_cmhook, tty_on

; ---------------------------------------------------------------------
; LOWDATA ($02A7-$02FF): variables (copied at boot: all start at 0)
.segment "LOWDATA"
tty_on:   .byte 0       ; bit 7: a card was found at boot, bit 6: a modem answered AT,
                        ; bit 5: an ANSI terminal answered ESC [ 5 n
tty_st:   .byte 0       ; ACIA status, as the NMI hook read it
hold_cnt: .byte 0       ; jiffies left of a disk hold (0 = none)
fg_tty:   .byte 0       ; the terminal sigint_fg / sigtstp_fg act on
t_busy:   .byte 0       ; tty_nmi is serving the chip (an NMI may come inside)
t_again:  .byte 0       ; an NMI came meanwhile: its status read let the line go

; tty_of: X = process slot -> A = its terminal (0 console, 1 serial; Z set
; for 0): its stdin's, else its parent's, up to init (the console). Orphans
; get init as their parent (proc_exit), so the chain always ends. Keeps X
; and Y (on the stack: the NMI may call it while another call is running);
; returns with carry clear.
tty_of: tya
        pha
        txa
        pha
@up:    txa
        asl a
        asl a
        asl a               ; NFD = 8 descriptors a process
        tay
        lda p_fd,y
        cmp #$ff
        beq @par
        tay
        lda f_type,y
        cmp #FT_TTY
        beq @ser
        cmp #FT_CON
        beq @con
@par:   lda p_pslot,x
        tax
        bpl @up             ; $ff: init's parent: the console
@con:   clc                 ; 0
        .byte $24           ; bit zp: skips the sec
@ser:   sec                 ; 1
        pla
        tax
        pla
        tay
        lda #0
        rol a               ; A = the carry: 0 or 1, Z set for 0, carry clear
        rts

; tty_irqhook: from the IRQ, every jiffy
tty_irqhook:
        bit tty_on
        bpl @r
        lda #<tty_tick
        ldx #>tty_tick
        jmp tcall
@r:     rts

; tty_athook: in sys_isatty, after `lda f_type,x`: the serial line is a
; terminal too. X = which: 0 the console, 1 the serial line.
tty_athook:
        ldx #0
        cmp #FT_TTY
        bne @r
        inx
        lda #FT_CON
@r:     rts

; tty_rdhook: in sys_read, A = the file's type
tty_rdhook:
        cmp #FT_TTY
        bne @r
        pla
        pla
        jmp tty_read
@r:     rts

; ---------------------------------------------------------------------
; LOWCODE ($0334-$03FF): the hooks
.segment "LOWCODE"

; tty_nmihook: first thing in nmi_handler (A and X pushed). Serves the ACIA
; and returns from the NMI itself; or returns to the RESTORE code.
tty_nmihook:
        bit tty_on
        bpl @rst
        lda ACIA_ST         ; reading it releases the chip's line
        bmi @acia
        lda t_busy          ; inside a tty_nmi pass: a late ACIA NMI (its
        bne @done           ; status read cleared the bit), not RESTORE
        lda hold_cnt        ; just put on hold for the disk: a late ACIA
        bne @done           ; NMI, not RESTORE
@rst:   ldx cur             ; RESTORE while a serial-line process runs: not
        cpx #$ff            ; that one: the console's job, at the next IRQ
        beq @r
        jsr tty_of          ; keeps Y (the handler doesn't save it)
        beq @r
        lda #$7f            ; (CIA 2 NMIs off and acknowledged, as RESTORE does)
        sta $dd0d
        lda $dd0d
        lda #1
        sta restore_pending
        bne @done
@acia:  sta tty_st
        lda $01
        pha
        lda #MAP_RAM
        sta $01
        jsr tty_nmi
        pla
        sta $01
@done:  pla                 ; our return address
        pla
        pla                 ; the handler's X and A
        tax
        pla
        rti
@r:     rts

; tty_sigchk: in sigint_fg's loop, in place of its `lda p_state,x`: a
; process of another terminal looks free there, so it is passed over.
; A free slot is never followed up the parents: its parent slot is stale,
; and two stale slots can point at each other (an endless loop in the IRQ).
tty_sigchk:
        lda p_state,x
        beq @r
        jsr tty_of          ; keeps X and Y
        cmp fg_tty
        bne @no
        lda p_state,x
        rts
@no:    lda #PS_FREE
@r:     rts

; tty_chrhook: in sys_open, after `lda ci+I_MAJOR` of a device (X = the
; open-file entry). /dev/ttyS0 is opened here; /dev/tty is the caller's own
; terminal: the console's major goes back for it, or it is /dev/ttyS0.
tty_chrhook:
        cmp #MAJ_CTTY
        bne @c1
        txa                 ; the open-file entry, kept on the stack
        pha
        ldx cur
        jsr tty_of
        lsr a               ; carry = the serial line (pla, tax keep it)
        pla
        tax
        bcs @ser
        lda #MAJ_CON
        rts
@c1:    cmp #MAJ_TTY
        beq @ser
        rts
@ser:   pla                 ; the open ends here
        pla
        bit tty_on
        bmi @on
        txa                 ; no card
        jsr oft_unref
        lda #ENODEV
        sec
        rts
@on:    lda #FT_TTY
        sta f_type,x
        jmp fd_install

; tty_wrhook: in sys_write, A = the file's type (tty_rdhook: in LOWDATA)
tty_wrhook:
        cmp #FT_TTY
        bne @r
        pla
        pla
        jmp tty_write
@r:     rts

; tty_cmhook: first thing in sys_conmode (A = mode; with bit 7 set, X =
; the descriptor whose terminal it is for, else stdin): on the serial
; line, set its mode and return from the system call. On the console, go
; on in sys_conmode. A descriptor of bit 7 that is no terminal fails
; (EBADF, or EINVAL for a file or pipe); stdin on one acts on the console,
; as it always did.
tty_cmhook:
        pha
        tay                 ; N = bit 7: a descriptor in X
        bmi @fd
        lda #0              ; stdin
        beq @get
@fd:    txa
@get:   jsr fd_get
        bcs @bad            ; A = EBADF
        lda f_type,x
        cmp #FT_TTY
        beq @tty
        cmp #FT_CON
        beq @no
        lda #EINVAL         ; a file or a pipe
@bad:   tax
        pla
        pha
        bpl @no             ; stdin: the console
        pla                 ; drop the mode and sys_conmode's return
        pla
        pla
        txa
        sec
        rts
@tty:   pla
        and #3              ; 0 cooked, 1 raw, 2 binary (tty_mode)
        tay
        pla
        pla
        lda #<tty_mode
        ldx #>tty_mode
        jsr tcall           ; A = 0, or an error (Z from tcall)
        clc
        beq @r
        sec
@r:     rts
@no:    pla
        rts

; ---------------------------------------------------------------------
; JTCODE: the end of the jump table page
.segment "JTCODE"

; tcall: A/X = a routine under the ROM, Y = its argument. Runs it with
; interrupts off and the ROM switched out. Returns its A (Z/N set from it);
; X is lost, carry is the caller's. The target is written into the jsr
; itself (this page is RAM); interrupts are off from before that write
; until the call returns, and the NMI never comes here.
tcall:  php
        sei
        sta @js+1
        stx @js+2
        lda #MAP_RAM
        sta $01
@js:    jsr $ffff           ; patched above
        ldx #MAP_KERNAL
        stx $01
        plp
        ora #0
        rts

; tty_hold: from the serial bus code, before a step that is timed to the
; cycle. Keeps A, X, Y and carry.
tty_hold:
        bit tty_on
        bpl @r
        pha
        lda #HOLDJ
        sta hold_cnt        ; first: the NMI must not turn it back on
        lda #CMD_HOLD
        sta ACIA_CMD
        pla
@r:     rts

; tty_read / tty_write: read and write on /dev/ttyS0 (r0, r1 as theirs).
; tty_rw does as much as it can; when it can't go on (no complete line, or
; the send ring is full) the caller sleeps until tty_tick wakes it. sb4
; (0 read, 1 write) and sb5 survive the sleep: they are saved per process.
tty_write:
        lda #1
        .byte $2c           ; bit abs: skip the lda #0
tty_read:
        lda #0
        sta sb4
        lda #0
        sta sb5
@w:     lda sb4
        bne @go             ; writing in the background is allowed
        jsr bg_stop
@go:    lda #<tty_rw
        ldx #>tty_rw
        jsr tcall
        bmi @again          ; nothing to read, opened with O_NONBLOCK
        bne @d
        lda #CH_TTY
        jsr block_on
        jmp @w
@d:     clc
        rts
@again: lda #EAGAIN
        sec
        rts

; ---------------------------------------------------------------------
; boot
.import __LOWCODE_LOAD__, __LOWCODE_RUN__, __LOWCODE_SIZE__
.import __LOWDATA_LOAD__, __LOWDATA_RUN__, __LOWDATA_SIZE__
.segment "INIT"

; tty_boot: before the NMI vector is set: copy the hooks down
tty_boot:
        ldx #<__LOWCODE_SIZE__
@c:     lda __LOWCODE_LOAD__-1,x
        sta __LOWCODE_RUN__-1,x
        dex
        bne @c
        ldx #<__LOWDATA_SIZE__
@d:     lda __LOWDATA_LOAD__-1,x
        sta __LOWDATA_RUN__-1,x
        dex
        bne @d
        rts

; tty_init: find the card (after blk_init: not with GeoRAM, which has its
; window at $DE00 too)
tty_init:
        lda ram_type
        cmp #2
        beq @no
        lda #CTL_SPEED
        sta ACIA_CTL
        lda #$02            ; receive IRQ off, DTR still off (VICE connects
        sta ACIA_CMD        ; its TCP line when DTR goes on)
        lda ACIA_CTL        ; registers that keep what was written ...
        cmp #CTL_SPEED
        bne @no
        lda ACIA_CMD
        cmp #$02
        bne @no
        sta ACIA_ST         ; ... and a programmed reset clears command bits 0-4
        lda ACIA_CMD
        and #$1f
        bne @no             ; plain RAM (or nothing) would still read $02
        lda #CTL_SPEED
        sta ACIA_CTL
        jsr modem_probe     ; A = $80, $a0 ANSI terminal, $c0 modem
        sta mp_b
        php
        sei
        lda #MAP_RAM        ; TTYBSS is under the ROM: clear its variables
        sta $01             ; (the rings' contents don't matter)
        lda #0
        ldx #tty_end - rx_head - 1
@z:     sta rx_head,x
        dex
        bpl @z
        lda ACIA_ST
        sta tty_st          ; lines as they are now (bit 5 DCD, bit 6 DSR, 1 = off)
        and #$20
        sta t_dcd
        lda mp_b
        cmp #$c0
        beq @un             ; a modem: DCD is its call state, never a hangup
        lda t_dcd
        bne @un             ; DCD off or not wired (3-wire cable, floating
        lda #1              ; input): never trust it. Asserted at boot: the
        sta t_darm          ; terminal or the pty drives it, so losing it hangs up
@un:    lda #MAP_KERNAL
        sta $01
        plp
        lda #CMD_IDLE
        sta ACIA_CMD
        lda mp_b
        sta tty_on          ; bit 7 card, 6 modem (no login there), 5 ANSI terminal
@no:    rts

; modem_probe: what is at the far end of the line? Polled, with the chip's
; interrupts off and the NMI hooks still inert (tty_on is not set yet).
; DTR is raised: VICE connects its TCP line then, and the 6551 does not
; receive with DTR off.
; DSR and DCD are only hints, never a gate: a 3-wire cable, a socat pty and
; the IP232 server (DSR follows its DCD, off until a call) show no DSR with
; a live device behind them. So the probes always run; DSR only sets how long
; they wait: ~0.46 s per probe when DSR is up, ~0.23 s when it is not (a
; terminal or modem answers within ms; nothing there costs ~0.5 s of boot).
;  1. ESC [ 5 n (ANSI device status): ESC [ 0 n = a VT100/ANSI terminal
;     (xterm, Windows Terminal, PuTTY behind socat, a real terminal on the
;     serial port). AT is then not sent, so it never shows on its screen.
;  2. CR A T CR: OK = a Hayes modem (tcpser, a WiFi modem, wifitcpser). The
;     first CR ends the line the modem got from step 1 (it answers ERROR).
; Silent: $80, a plain card (a dumb terminal or nothing: login starts as before).
; Every wait is bounded, also when the chip never takes a byte (TDRE stays
; clear) or bytes keep coming. Stale and trailing bytes are dropped.
; Out: A = $80 plain card, $a0 ANSI terminal, $c0 modem.
modem_probe:
        lda #$0b            ; DTR on, receive IRQ off
        sta ACIA_CMD
        lda #$80            ; wait count (x 256 polls, ~0.46 s) with DSR
        sta mp_n
        lda #16             ; 16 * 256 polls (~50 ms) for DSR
        sta mp_b
        ldy #0
@dsr:   lda ACIA_ST
        and #$40            ; DSR: 0 = asserted
        beq @go
        dey
        bne @dsr
        dec mp_b
        bne @dsr
        lda #$40            ; no DSR: shorter waits, still probe
        sta mp_n
@go:    jsr mp_flush        ; what a terminal typed or a modem said before
        ldx #q_dsr - mp_str
        jsr mp_send
        bcs @plain
        lda #$30            ; '0' then 'n' (ASCII)
        ldy #$6e
        jsr mp_wait
        bcs @at
        jsr mp_flush
        lda #$a0            ; an ANSI terminal answered
        rts
@at:    ldx #q_at - mp_str
        jsr mp_send
        bcs @plain
        lda #$4f            ; 'O' then 'K'
        ldy #$4b
        jsr mp_wait
        bcs @plain
        jsr mp_flush        ; the CR LF after OK
        lda #$c0            ; a modem answered
        rts
@plain: lda #$80
        rts

; mp_flush: drop received bytes until ~10 ms of silence (at most 200 bytes,
; so a chattering line cannot stall the boot). Clobbers A, X, Y, mp_c.
mp_flush:
        lda #200
        sta mp_c
        ldx #3
        ldy #0
@f:     lda ACIA_ST
        and #$08            ; RDRF
        beq @q
        lda ACIA_DATA
        ldx #3              ; a byte came: the silence starts again
        dec mp_c
        beq @d
@q:     dey
        bne @f
        dex
        bne @f
@d:     rts

; mp_send: send the zero-terminated string at mp_str+X, giving each byte
; ~50 ms to go out. C set when the chip never took one.
mp_send:
        lda #16
        sta mp_c
        ldy #0
@tw:    lda ACIA_ST
        and #$10            ; TDRE
        bne @put
        dey
        bne @tw
        dec mp_c
        bne @tw
        sec
        rts
@put:   lda mp_str,x
        beq @done
        sta ACIA_DATA
        inx
        bne mp_send
@done:  clc
        rts

; mp_wait: poll mp_n * 256 polls (counted whether or not a byte came)
; for byte A followed by byte Y. C clear when they came.
mp_wait:
        sta mp_1
        sty mp_2
        lda #0
        sta mp_b            ; no previous byte yet
        tay
        ldx mp_n            ; ~0.46 s with DSR, ~0.23 s without
@w:     lda ACIA_ST
        and #$08            ; RDRF
        beq @t
        lda ACIA_DATA
        cmp mp_2
        bne @nk
        lda mp_b
        cmp mp_1
        beq @yes
        lda mp_2
@nk:    sta mp_b
@t:     dey
        bne @w
        dex
        bne @w
        sec
        rts
@yes:   clc
        rts

; the probes, as ASCII bytes (no PETSCII translation)
mp_str:
q_dsr:  .byte $1b, $5b, $35, $6e, 0         ; ESC [ 5 n
q_at:   .byte 13, $41, $54, 13, 0           ; CR A T CR
; scratch (RAM in INIT): mp_b the previous byte read (tty_init keeps the
; result there), mp_c a counter, mp_1/mp_2 the pair looked for
mp_b:   .byte 0
mp_n:   .byte 0
mp_c:   .byte 0
mp_1:   .byte 0
mp_2:   .byte 0

; ---------------------------------------------------------------------
; under the KERNAL ROM
; the receive ring: 256 bytes, ~0.27 s at 9600 baud (the KERNAL clears the
; screen in ~57 ms: a BBS picture starting with three clears needs ~170 ms).
; 8-bit rx_head and rx_tail wrap by themselves; a page of its own, so that
; lda rx_buf,x never crosses one
.segment "RXRING"
rx_buf:   .res 256
.assert <rx_buf = 0, lderror, "rx_buf not page-aligned"

.segment "TTYBSS"
tx_buf:   .res 128
lbuf:     .res LBMAX+1  ; the line being typed (cooked mode)
rx_head:  .res 1        ; written by the NMI
rx_tail:  .res 1
tx_head:  .res 1
tx_tail:  .res 1        ; written by the NMI
lb_len:   .res 1
lb_rpos:  .res 1
lb_ready: .res 1
t_raw:    .res 1        ; 1 = raw keys, 2 = binary: no translation (conmode)
t_rawpid: .res 1
i_esc:    .res 1        ; input: 1 after ESC, 2 inside ESC [
i_cr:     .res 1        ; input: the last byte was CR (drop a following LF)
o_esc:    .res 1        ; output: 1 after ESC, 2 row, 3 column, 4-6 colours
o_row:    .res 1
t_dcd:    .res 1        ; DCD as last seen
t_darm:   .res 1        ; 1: a lost DCD hangs up (set by tty_init)
tf_wake:  .res 1        ; flags from the NMI for tty_tick
tf_int:   .res 1
tf_stp:   .res 1
tf_hup:   .res 1
t_px:     .res 1
t_thr:    .res 1        ; 1: RTS is off, the receive ring is too full
tty_end:

.segment "HICODE"

; tty_nmi: from tty_nmihook, ROM out, A and X saved (not Y), tty_st = the
; status it read (bit 7 set). Serve the chip until it lets go of the line:
; the NMI input reacts to an edge, so an interrupt that comes while we are
; here would be lost otherwise (and RESTORE with it).
;
; An NMI can come in the middle of this (a byte arrives, the transmitter
; empties: the line goes down again after the status read, and a 6502
; can't mask an NMI). A second pass then would see TDRE set from its own
; status read and send a byte, and this one, resuming with its own stale
; status and tx_tail, would send another: VICE logs "data register written
; although data has not been sent yet", one byte is lost and one may go
; twice. So only one pass serves the chip (t_busy). A nested NMI only
; sets t_again: its status read has let the line go, so this pass reads
; the status again and serves once more, also when it comes just as the
; pass ends. Each pass starts from a fresh status read: one that ran
; between the hook's read and t_busy may have used up what it saw.
tty_nmi:
        lda t_busy          ; inside a pass: only note it
        beq @first
        sta t_again
        rts
@first: inc t_busy
@fresh: lda ACIA_ST
        sta tty_st
@svc:   lda tty_st
        and #$08            ; a byte came in
        beq @tx
        lda ACIA_DATA
        ldx t_raw
        cpx #2
        bcs @put            ; binary: every byte is data, CTRL-C too
        cmp #$03            ; CTRL-C: SIGINT, never queued
        bne @nc
        sta tf_int
        bne @tx
@nc:    cmp #$1a            ; CTRL-Z: SIGTSTP, unless a raw reader wants it
        bne @put
        ldx t_raw
        bne @put
        sta tf_stp
        bne @tx
@put:   ldx rx_head
        sta rx_buf,x
        inx
        txa
        cmp rx_tail
        beq @tx             ; full: the byte is lost
        sta rx_head
        sec                 ; RXSTOP bytes in it: RTS off (a disk hold has
        sbc rx_tail         ; it off already; its end asks t_cmd)
        cmp #RXSTOP
        bcc @w
        ldx t_thr
        bne @w
        inc t_thr
        ldx hold_cnt
        bne @w
        ldx #CMD_THR
        stx ACIA_CMD
@w:     lda #1
        sta tf_wake
@tx:    lda tty_st
        and #$10            ; ready for the next byte to send
        beq @dcd
        lda hold_cnt
        bne @dcd            ; holding for the disk: leave the chip alone
        ldx tx_tail
        cpx tx_head
        beq @idle
        lda tx_buf,x
        sta ACIA_DATA
        inx
        txa
        and #TXMASK
        sta tx_tail
        lda #1              ; a writer may be waiting for room
        sta tf_wake
        bne @dcd
@idle:  jsr t_cmd           ; nothing left: transmit interrupt off
        sta ACIA_CMD
@dcd:   lda t_darm          ; DCD is a hangup signal only on a line where it
        beq @next           ; was seen asserted at boot (not on a modem: there
        lda tty_st          ; it is the call state, tty_st bit 5 for the program)
        and #$20            ; carrier lost: hang up
        cmp t_dcd
        beq @next
        sta t_dcd
        cmp #0
        beq @next
        sta tf_hup
@next:  lda ACIA_ST         ; still interrupting
        bmi @again
        lda t_again         ; or a nested NMI took the status read meanwhile
        beq @out
@again: lda #0
        sta t_again
        jmp @fresh
@out:   lda #0              ; done: from here an NMI serves the chip itself
        sta t_busy
        lda t_again         ; one that came just before that: once more
        beq @end
        jmp @first
@end:   rts

; tty_tick: every jiffy, from the IRQ (via tcall)
tty_tick:
        lda hold_cnt        ; a disk hold ends 3 quiet jiffies after its last step
        beq @w
        dec hold_cnt
        bne @w
        jsr t_cmd
        sta ACIA_CMD
        jsr tty_nmi         ; a byte that came during the hold waits in the
                            ; chip, and turning the receive interrupt on
                            ; raises none: take it now, or the next byte
                            ; overruns it
@w:     lda t_thr           ; RTS off, so no transmit interrupt: a byte to
        beq @w2             ; send goes from here, one a jiffy (tty_nmi
        lda hold_cnt        ; sends when the chip is ready, and serves
        bne @w2             ; anything else the chip has)
        lda tx_head
        cmp tx_tail
        beq @w2
        jsr tty_nmi
@w2:    lda tf_wake
        beq @s1
        lda #0
        sta tf_wake
        lda #CH_TTY
        jsr wakeup
@s1:    lda #1              ; the signals: to the serial line's processes
        sta fg_tty
        lda tf_int
        beq @s2
        lda #0
        sta tf_int
        jsr sigint_fg
@s2:    lda tf_stp
        beq @s3
        lda #0
        sta tf_stp
        jsr sigtstp_fg
@s3:    lda #0
        sta fg_tty
        lda tf_hup
        beq @r
        lda #0
        sta tf_hup
        jmp hangup
@r:     rts

; t_cmd: A = the command register as things are now: RTS off while the
; receive ring is too full (then no transmit interrupt: the 6551 has no
; such setting), else the transmit interrupt on while there is something
; to send. Keeps X and Y.
t_cmd:  lda t_thr
        bne @thr
        lda tx_head
        cmp tx_tail
        beq @i
        lda #CMD_SEND
        rts
@i:     lda #CMD_IDLE
        rts
@thr:   lda #CMD_THR
        rts

; hangup: the carrier went: SIGHUP to every process of the serial line
; (init then starts a new login there), and forget what was typed
hangup: ldx #MAXPROC-1
@l:     lda p_state,x       ; live processes only (tty_sigchk says why)
        cmp #PS_READY
        beq @k
        cmp #PS_BLOCKED
        beq @k
        cmp #PS_STOPPED
        bne @n
@k:     jsr tty_of
        beq @n
        lda #SIGHUP
        sta p_sig,x
        lda #PS_READY
        sta p_state,x
@n:     dex
        bpl @l
        lda rx_head
        sta rx_tail
        lda #0
        sta t_thr           ; (and the ring is empty: RTS on again)
        sta t_raw
        sta lb_len
        sta lb_rpos
        sta lb_ready
        sta i_esc
        sta o_esc
        lda hold_cnt
        bne @r
        jsr t_cmd
        sta ACIA_CMD
@r:     rts

; tty_mode: Y = 0 cooked, 1 raw, 2 binary (conmode with stdin on the serial
; line). Binary passes every byte both ways as it is (CTRL-C too, no LF
; to CR LF) and a read returns all that is waiting: for a terminal program.
; In binary mode only the process that set it reads the line (tty_rd),
; and only it may change the mode while it lives: anyone else gets EBUSY
; (screen's line can't be taken from it). Returns A = 0 or EBUSY.
tty_mode:
        lda t_raw
        cmp #2
        bne @set
        ldx cur
        lda p_pid,x
        cmp t_rawpid
        beq @set            ; the owner itself
        jsr raw_alive       ; keeps Y; t_raw = 0 if the owner has gone
        lda t_raw
        beq @set
        lda #EBUSY
        rts
@set:   sty t_raw
        ldx cur
        lda p_pid,x
        sta t_rawpid
        lda #0
        sta lb_len
        sta lb_rpos
        sta lb_ready
        sta i_esc
        rts

; raw_alive: raw mode belongs to the process that set it: once that one
; has gone (exited or was killed in raw mode), the line is cooked again
raw_alive:
        lda t_raw
        beq @r
        ldx #MAXPROC-1
@l:     lda p_state,x
        beq @n
        cmp #PS_ZOMBIE
        beq @n
        lda p_pid,x
        cmp t_rawpid
        beq @r
@n:     dex
        bpl @l
        lda #0
        sta t_raw
@r:     rts

; tty_rw: one pass of a read (sb4 = 0) or write (sb4 = 1). A = 1 when the
; call is done, 0 when it must wait.
tty_rw: lda sb4
        bne @wr
        jsr raw_alive
        jsr tty_rd
        jmp @k
@wr:    jsr tty_wr
@k:     pha
        lda tx_head         ; something to send: transmit interrupt on
        cmp tx_tail
        beq @r
        lda hold_cnt
        bne @r              ; (tty_tick does it when the hold ends)
        jsr t_cmd           ; (RTS off: tty_tick sends)
        sta ACIA_CMD
@r:     pla
        rts

; ---- reading ----
tty_rd: lda t_raw
        beq @cooked
        cmp #2
        bcc @raw
        ldx cur             ; binary: the line is its owner's alone (such
        lda p_pid,x         ; as screen). Any other reader, such as init's
        cmp t_rawpid        ; login, waits as if nothing came, and gets the
        bne @wait           ; line back cooked when the owner has gone
        ldy #0              ; all that is waiting, up to r1 (255)
@bl:    lda r1+1
        bne @bg
        cpy r1
        bcs @bd
@bg:    cpy #$ff
        beq @bd
        jsr rx_get          ; keeps Y
        bcs @bd
        sta (r0),y
        iny
        bne @bl
@bd:    tya
        beq @wait           ; nothing yet
        sty r1
        lda #0
        sta r1+1
        lda #1
        rts
@raw:   jsr rx_get
        bcs @wait
        jsr in_map
        bcs @raw
        ldy #0
        sta (r0),y
        lda #1
        sta r1
        lda #0
        sta r1+1
        lda #1
        rts
@wait:  ldx sb6             ; the open file (sys_read; saved per process)
        lda f_flags,x
        and #O_NONBLOCK
        beq @blk
        lda #$ff            ; don't wait: tty_read returns EAGAIN
        rts
@blk:   lda #0
        rts
@cooked:
        lda lb_ready
        bne @copy
@more:  jsr tx_room         ; the echo needs room
        bcc @wait
        jsr rx_get
        bcs @wait
        jsr in_map
        bcs @more
        cmp #K_RET
        beq @ret
        cmp #K_DEL
        beq @del
        cmp #$15            ; CTRL-U: drop the line
        beq @kill
        cmp #$04            ; CTRL-D on an empty line: end of file
        beq @eof
        cmp #$20
        bcc @more
        cmp #$7f
        bcs @more
        ldx lb_len
        cpx #LBMAX
        bcs @more
        sta lbuf,x
        inc lb_len
        jsr out_byte        ; echo
        jmp @more
@del:   lda lb_len
        beq @more
        dec lb_len
        lda #K_DEL          ; out_byte erases with "\b \b"
        jsr out_byte
        jmp @more
@kill:  lda #0
        sta lb_len
        lda #10
        jsr out_byte
        jmp @more
@eof:   lda lb_len
        bne @more
        sta r1
        sta r1+1
        lda #1
        rts
@ret:   lda #10
        ldx lb_len
        sta lbuf,x
        inc lb_len
        jsr out_byte
        lda #1
        sta lb_ready
@copy:  ldy #0              ; copy min(r1, what is left of the line)
        ldx lb_rpos
@cl:    cpx lb_len
        bcs @done
        lda r1+1
        bne @mv
        cpy r1
        bcs @done
@mv:    lda lbuf,x
        sta (r0),y
        inx
        iny
        bne @cl
@done:  stx lb_rpos
        sty r1
        lda #0
        sta r1+1
        cpx lb_len
        bcc @ok
        sta lb_len
        sta lb_rpos
        sta lb_ready
@ok:    lda #1
        rts

; rx_get: A = next byte typed; carry set if there is none
rx_get: ldx rx_tail
        cpx rx_head
        beq @e
        lda rx_buf,x
        pha
        inc rx_tail         ; (wraps at 256)
        lda t_thr           ; RTS off and the ring down below RXGO: on
        beq @p
        lda rx_head
        sec
        sbc rx_tail
        cmp #RXGO
        bcs @p
        lda #0
        sta t_thr
        lda hold_cnt
        bne @p              ; (the end of the hold asks t_cmd)
        jsr t_cmd
        sta ACIA_CMD
@p:     pla
        clc
        rts
@e:     sec
        rts

; in_map: A = byte from the line -> A = key as the console gives it
; (RETURN K_RET, DEL K_DEL, ESC [ A-D cursor keys); carry set: drop it
in_map: ldx i_esc
        bne @esc
        cmp #10
        beq @lf
        ldx #0
        stx i_cr
        cmp #13
        beq @cr
        cmp #$1b
        beq @e1
        cmp #$7f
        bne @k
        lda #K_DEL
@k:     cmp #$80            ; carry set (drop) for bytes $80 and up
        rts
@cr:    inc i_cr
        lda #K_RET
        clc
        rts
@lf:    lda i_cr            ; LF after CR: the same RETURN
        ldx #0
        stx i_cr
        cmp #1
        lda #K_RET
        rts
@e1:    lda #1
        sta i_esc
        sec
        rts
@esc:   cpx #1
        bne @e2
        ldx #0
        stx i_esc
        cmp #'['
        bne @drop           ; ESC and anything else: dropped
        lda #2
        sta i_esc
        sec
        rts
@e2:    cmp #$40
        bcc @drop           ; a parameter byte: the sequence goes on
        ldx #0
        stx i_esc
        ldx #3
@m:     cmp esc_in,x
        beq @hit
        dex
        bpl @m
@drop:  sec
        rts
@hit:   lda esc_out,x
        clc
        rts

; ---- writing ----
tty_wr: lda sb5
        bne @go
        inc sb5             ; first pass: s0 = where, s1 = how many
        lda r0
        sta s0
        lda r0+1
        sta s0+1
        lda r1
        sta s1
        lda r1+1
        sta s1+1
@go:    lda s1
        ora s1+1
        beq @done
        jsr tx_room
        bcc @full
        ldy #0
        lda (s0),y
        ldx t_raw
        cpx #2
        bcs @bin            ; binary: the byte as it is
        jsr out_byte
        jmp @nx
@bin:   jsr tx_put
@nx:    inc s0
        bne @c
        inc s0+1
@c:     lda s1
        bne @d
        dec s1+1
@d:     dec s1
        jmp @go
@done:  lda #1              ; r1 is still the count asked for
        rts
@full:  lda #0
        rts

; tx_room: carry set if the send ring has room for one translated byte
tx_room:
        lda tx_tail
        clc
        sbc tx_head         ; tail - head - 1
        and #TXMASK
        cmp #TXNEED
        rts

; out_byte: A = byte from a program -> the send ring, translated for an
; ANSI (VT100) terminal:
;   LF                 CR LF
;   8 (backspace)      BS space BS: erases
;   12 (form feed)     ESC [ H  ESC [ 2 J: home, clear the screen
;   ESC = row col      ESC [ row+1 ; col+1 H: cursor position
;   ESC R / r / K      ESC [ 7 m / ESC [ m / ESC [ K
;   ESC C fg bg bd     dropped (colours)
out_byte:
        ldx o_esc
        bne @esc
        cmp #$1b
        beq @e
        cmp #10
        beq @lf
        cmp #8
        beq @bs
        cmp #12
        beq @ff
        jmp tx_put
@e:     lda #1
        sta o_esc
        rts
@lf:    lda #13
        jsr tx_put
        lda #10
        jmp tx_put
@bs:    ldx #s_bs - strs
        jmp put_str
@ff:    ldx #s_ff - strs
        jmp put_str
@esc:   cpx #2
        beq @row
        cpx #3
        beq @col
        cpx #1
        bne @skip
        ldx #0
        stx o_esc
        ldx #s_rev - strs
        cmp #'R'
        beq put_str
        ldx #s_norm - strs
        cmp #'r'
        beq put_str
        ldx #s_eol - strs
        cmp #'K'
        beq put_str
        ldx #2              ; ESC = row col
        cmp #'='
        beq @st
        ldx #4              ; ESC C fg bg border: drop 3 more
        cmp #'C'
        bne @r
@st:    stx o_esc
@r:     rts
@skip:  inx                 ; 4, 5, 6: colour bytes
        cpx #7
        bne @st
        ldx #0
        beq @st
@row:   sec
        sbc #32
        cmp #25             ; as the console: clamp to the screen
        bcc @rok
        lda #24
@rok:   sta o_row
        ldx #3
        bne @st
@col:   ldx #0
        stx o_esc
        sec
        sbc #32
        cmp #40
        bcc @cok
        lda #39
@cok:   pha
        ldx #s_csi - strs
        jsr put_str
        lda o_row
        jsr put_dec1
        lda #';'
        jsr tx_put
        pla
        jsr put_dec1
        lda #'H'
        jmp tx_put

; put_dec1: A = 0-39 -> its value + 1 in decimal -> the send ring
put_dec1:
        clc
        adc #1
        ldy #0
@t:     cmp #10
        bcc @u
        sbc #10
        iny
        bne @t
@u:     pha
        tya
        beq @nt
        ora #'0'
        jsr tx_put
@nt:    pla
        ora #'0'
        jmp tx_put

; put_str: X = offset in strs of a NUL-terminated string -> the send ring
put_str:
        lda strs,x
        beq @r
        jsr tx_put
        inx
        bne put_str
@r:     rts

; tx_put: A -> the send ring (room checked by the caller). Keeps X, Y.
tx_put: stx t_px
        ldx tx_head
        sta tx_buf,x
        inx
        txa
        and #TXMASK
        sta tx_head
        ldx t_px
        rts

strs:
s_bs:   .byte 8, ' ', 8, 0
s_ff:   .byte $1b, "[H", $1b, "[2J", 0
s_rev:  .byte $1b, "[7m", 0
s_norm: .byte $1b, "[m", 0
s_eol:  .byte $1b, "[K", 0
s_csi:  .byte $1b, "[", 0
esc_in:  .byte "ABCD"
esc_out: .byte K_UP, K_DOWN, K_RIGHT, K_LEFT