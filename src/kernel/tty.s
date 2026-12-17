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
SPD_BOOT  = 5           ; the speed at boot: 0 = 300, 1 = 600 ... 5 = 9600
SPD_N     = 6
; the UP9600 (docs/design-userport.md): CIA 2 port B, PB1 RTS out (1 = on),
; PB2 DTR, PB6 CTS in (1 = send). PB1 is the only output (DDR $02; PB7 is
; timer B's, PBON), so the port is written whole: no read-modify-write an NMI
; could undo. PB2 always holds a 0: the line is dropped by making it an
; output (DDR $06), and pulled up otherwise. Bit 7 is timer B's (PBON), so
; what is written there does nothing. VICE takes eight pulses on it with no
; read of port B between them for Dallmann's probe, and puts a $00 byte into
; the shift register; the bit clock pulses it at every byte, so up_byte
; reads the port once a byte. A real card doesn't care.
CIA2_PB   = $dd01
CIA2_DDRB = $dd03
PB_RTSON  = $7b
PB_RTSOFF = $79
DDR_LINE  = $02
DDR_DTR   = $06
UP_CTSW   = 3           ; jiffies CTS may hold a byte back (CCGMS: 50 ms)
UP_RXWAIT = 4           ; jiffies a byte may take to come in: the clock is stuck
UP_DTRJ   = 30          ; jiffies DTR stays low to hang up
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
                        ; bit 5: an ANSI terminal answered ESC [ 5 n,
                        ; bit 4: UP9600, bit 3: the modem is an Ultimate's,
                        ; bit 2: the Ultimate's command interface is on (U64
                        ; build, main.s uci_probe)
tty_st:   .byte 0       ; ACIA status, as the NMI hook read it
hold_cnt: .byte 0       ; jiffies left of a disk hold (0 = none)
fg_tty:   .byte 0       ; the terminal sigint_fg / sigtstp_fg act on
.ifdef UP9600
up_rx:    .byte 0       ; a byte is coming in (the bit clock runs, FLAG is off)
up_held:  .byte 0       ; the receiver is off for the disk (up_hold)
up_drop:  .byte 0       ; RTS off as soon as the byte coming in has ended
.else
t_busy:   .byte 0       ; tty_nmi is serving the chip (an NMI may come inside)
t_again:  .byte 0       ; an NMI came meanwhile: its status read let the line go
.endif
.ifdef U64
uci_pid:  .byte 0       ; the process using UCI, 0: none (lib/ucinet.s)
uci_sock: .byte 0       ; its socket + 1, 0: none
.assert uci_pid = UCI_PID, lderror, "uci_pid moved: change UCI_PID in breadbin.inc"
.assert uci_sock = UCI_SOCK, lderror, "uci_sock moved: change UCI_SOCK in breadbin.inc"
.endif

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
.ifndef UP9600              ; (UP9600: only RESTORE comes here, from up_nmi)
        bit tty_on
        bpl @rst
        lda ACIA_ST         ; reading it releases the chip's line
        bmi @acia
        lda t_busy          ; inside a tty_nmi pass: a late ACIA NMI (its
        bne @done           ; status read cleared the bit), not RESTORE
        lda hold_cnt        ; just put on hold for the disk: a late ACIA
        bne @done           ; NMI, not RESTORE
.endif
@rst:   ldx cur             ; RESTORE while a serial-line process runs: not
        cpx #$ff            ; that one: the console's job, at the next IRQ
        beq @r
        jsr tty_of          ; keeps Y (the handler doesn't save it)
        beq @r
.ifndef UP9600
        lda #$7f            ; (CIA 2 NMIs off and acknowledged, as RESTORE does)
        sta $dd0d
        lda $dd0d
.endif
        lda #1
        sta restore_pending
        bne @done
.ifndef UP9600
@acia:  sta tty_st
        lda $01
        pha
        lda #MAP_RAM
        sta $01
        jsr tty_nmi
        pla
        sta $01
.endif
@done:  pla                 ; our return address
        pla
        pla                 ; the handler's X and A
        tax
        pla
        rti
@r:     rts

.ifdef UP9600
.export up_icr
; up_icr: the IRQ's `lda $dc0d`. CIA 1 interrupts for the jiffy (timer B)
; and when the shift register has sent 8 bits. Returns only for a jiffy.
; The 6526 loses timer B's flag when the ICR is read in the cycle before it
; runs out (iec.s, ie_tick), and the send interrupt comes at any time: so
; wait out timer B's last cycles first.
up_icr: lda $dc07
        bne @rd
        lda $dc06
        cmp #24
        bcc up_icr
@rd:    lda $dc0d
        pha
        and #$08            ; SDR: 8 bits have gone out
        beq @j
        lda #<up_txirq
        ldx #>up_txirq
        jsr tcall
@j:     pla
        and #$02            ; timer B
        bne @r
        pla                 ; no jiffy: leave the IRQ
        pla
        dec in_irq
        jmp $ea81
@r:     rts

; ---------------------------------------------------------------------
; LOWNMI ($0200-$0276: BASIC's input buffer, and the KERNAL's table of open
; files, which Breadbin never opens any of)
.segment "LOWNMI"

; up_nmi: the NMI vector ($0318, and $FFFA for while the ROM is out), set by
; up_init. Three things come here: a start bit (FLAG), 8 bits in (SDR) and
; RESTORE (no CIA 2 source). The bit clock is started before anything else:
; from the edge to the write are 23 cycles with the ROM in (7 NMI entry,
; 7 in the ROM, 9 here) and 16 without, plus what is left of the instruction
; that was running (up to 7) and perhaps a badline (43). up_first takes 45
; of these off 1.5 bits, so every bit is sampled near its middle.
; For the other two the start does no harm: they stop the clock again
; before it runs out (over 100 cycles).
up_nmi: pha
        lda #$13            ; load, start, PB7
        sta $dd0f
        lda $dd0d           ; which one (and acknowledged)
        bpl up_nrst
        and #$08
        bne up_nbyt
up_b0   = * + 1             ; a start bit: the first sample comes 1.5 bits
        lda #0              ; after its edge (up_first is loaded), the others
        sta $dd06           ; a bit apart: the latch for those (up_speed
up_b1   = * + 1             ; writes them here)
        lda #0
        sta $dd07
        lda #$10            ; FLAG off, it follows the data too
        sta $dd0d
        sta up_rx
        pla
        rti
up_nbyt:
        lda #$92            ; stop the clock
        sta $dd0f
        lda up_drop         ; RTS off goes here, as early as can be: between
        beq @on             ; two bytes, never inside one (VICE drops a byte
        lda #PB_RTSOFF      ; that RTS cuts, and has the next one ~100 cycles
        sta CIA2_PB         ; after this NMI)
@on:    txa
        pha
        lda $01
        pha
        lda #MAP_RAM
        sta $01
        jsr up_byte
        pla
        sta $01
        pla
        tax
        pla
        rti
up_nrst:
        lda up_rx           ; RESTORE in the middle of a byte: let the clock
        bne @go             ; run (the byte is spoilt, but it ends)
        lda #$92
        sta $dd0f
@go:    pla
        jmp nmi_handler

; up_hold0: from tty_hold, the first time: up_hold, keeping X, Y and carry
up_hold0:
        txa
        pha
        tya
        pha
        lda #<up_hold
        ldx #>up_hold
        jsr tcall
        pla
        tay
        pla
        tax
        rts

.segment "LOWCODE"
.endif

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
        and #$7f            ; a mode, or a line operation (tty_mode)
        tay
        pla
        pla
        lda #<tty_mode
        ldx #>tty_mode
        jsr tcall           ; A = a value, or an error + $80
        cmp #$80
        and #$7f
        rts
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
.ifdef UP9600
        lda up_held         ; already off?
        bne @h
        jsr up_hold0        ; RTS off, the last bytes in, receiver off
@h:
.else
        lda #CMD_HOLD
        sta ACIA_CMD
.endif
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
.ifdef UP9600
.import __LOWNMI_LOAD__, __LOWNMI_RUN__, __LOWNMI_SIZE__
.import nmi_handler, ie_tick
.endif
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
.ifdef UP9600
        ldx #<__LOWNMI_SIZE__
@n:     lda __LOWNMI_LOAD__-1,x
        sta __LOWNMI_RUN__-1,x
        dex
        bne @n
.endif
        rts

; tty_init: find the card (after blk_init: not with GeoRAM, which has its
; window at $DE00 too)
tty_init:
.ifdef UP9600
        jmp up_init         ; the userport build never touches the ACIA
.endif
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
        jsr modem_probe     ; A = $80, $a0 ANSI terminal, $c0 modem, $c8 Ultimate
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
        lda #SPD_BOOT
        sta t_spd
        lda mp_b
        and #$40
        bne @un             ; a modem: DCD is its call state, never a hangup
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
        sta tty_on          ; bit 7 card, 6 modem (no login there), 5 ANSI terminal,
                            ; 3 an Ultimate's modem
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
;  3. ATI, to a modem: the one in an Ultimate 64 or Ultimate-II says
;     ULTIMATE-II MODEM ... It takes no quotes around a number, has no TLS
;     and no command for its address (fetch, lmb, ipaddr look at bit 3).
; Silent: $80, a plain card (a dumb terminal or nothing: login starts as before).
; Every wait is bounded, also when the chip never takes a byte (TDRE stays
; clear) or bytes keep coming. Stale and trailing bytes are dropped.
; Out: A = $80 plain card, $a0 ANSI terminal, $c0 modem, $c8 an Ultimate's.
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
        ldx #q_ati - mp_str
        jsr mp_send
        bcs @modem
        jsr mp_ult
        php
        jsr mp_flush        ; the rest of the answer
        plp
        bcs @modem
        lda #$c8            ; an Ultimate's modem
        rts
@modem: lda #$c0            ; a modem answered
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

; mp_ult: as mp_wait, for q_ult. C clear when it came.
mp_ult: lda #0
        sta mp_c            ; letters of it seen so far
        tay
        ldx mp_n
@w:     lda ACIA_ST
        and #$08            ; RDRF
        beq @t
        lda ACIA_DATA
        stx mp_1
        ldx mp_c
        cmp q_ult,x
        beq @m
        ldx #$ff            ; another letter: from the start again
@m:     inx
        stx mp_c
        lda q_ult,x
        beq @yes
        ldx mp_1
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
q_ati:  .byte $41, $54, $49, 13, 0       ; A T I CR
q_ult:  .byte $55, $4c, $54, $49, $4d, $41, $54, $45, 0   ; ULTIMATE
; scratch (RAM in INIT): mp_b the previous byte read (tty_init keeps the
; result there), mp_c a counter, mp_1/mp_2 the pair looked for
mp_b:   .byte 0
mp_n:   .byte 0
mp_c:   .byte 0
mp_1:   .byte 0
mp_2:   .byte 0

.ifdef UP9600
; the UP9600 bit times, in CIA cycles: round(clock / rate) - 1

; up_init: tty_init of the UP9600 build (docs/design-userport.md). Finds
; the interface with Dallmann's probe, which needs nothing at the far end:
; with PB7 an output, eight pulses on it clock eight bits into CIA 2's
; shift register only if the L-6 bridge feeds PB7 to CNT2, and only then
; its flag comes on. No flag: no interface, tty_on stays 0 (ENODEV).
; Found: the CIAs are set up for 9600 baud, the line is a modem by
; construction (a WiFi SIXFOUR card: docs/design-up9600-modem.md), and
; tty_on = $D0 (card, modem, UP9600).
up_init:
        php
        sei
        lda #$7f            ; CIA 2: no NMIs while probing
        sta $dd0d
        lda #0              ; timer B stopped, PB7 a plain port bit
        sta $dd0f
        lda $dd0e           ; the SDR an input (CRA bit 6; keep the rest,
        and #$bf            ; timer A is the bus timeout's)
        and #$ef            ; (no force load)
        sta $dd0e
        lda #$ff
        sta $dd01           ; PB7 high, then an output
        lda #$80
        sta $dd03
        lda $dd0d           ; drop any old flag
        ldx #8
@t:     lda #$7f            ; PB7 low ...
        sta $dd01
        lda #$ff            ; ... and high: a rising edge on CNT2 (if the
        sta $dd01           ; bridge is there) shifts a bit in
        dex
        bne @t
        lda $dd0d
        and #$08            ; SDR full
        bne @found
        lda #0              ; nothing: port B all inputs again (as IOINIT)
        sta $dd03
        plp
        rts

@found: lda #PB_RTSON       ; port B: only RTS (PB1) is an output; PB7 is
        sta CIA2_PB         ; timer B's from now on (PBON)
        lda #DDR_LINE
        sta CIA2_DDRB
        lda #MAP_RAM        ; TTYBSS is under the ROM: clear its variables,
        sta $01             ; build up_rev
        lda #0
        ldx #tty_end - rx_head - 1
@z:     sta rx_head,x
        dex
        bpl @z
        ldx #127
@rv:    txa
        ldy #8
@b:     lsr a               ; bit 0 first out ...
        rol mp_b            ; ... ends in bit 7
        dey
        bne @b
        lda mp_b
        sta up_rev,x
        dex
        bpl @rv
        lda #SPD_BOOT       ; the bit clocks' latches
        jsr up_speed
        lda #$92            ; CIA 2 timer B, receive: stopped until a start bit
        sta $dd0f           ; comes, loaded, PB7 shows it
        lda #$51            ; CIA 1 timer A, send: running; its IRQ stays off
        sta $dc0e           ; (iec_init), SP1 an output
        lda #$ff            ; SP1 idles at 1 (eight 1 bits: the line stays
        sta $dc0c           ; marking)
        lda $dd0d           ; drop the probe's flag
        lda #MAP_KERNAL
        sta $01
        lda #$d0            ; card, modem (no login on the raw line), UP9600
        sta tty_on
        lda #<up_nmi        ; the NMI vectors, ROM in and out (the write to
        sta $0318           ; $FFFA goes to the RAM under the ROM)
        sta $fffa
        lda #>up_nmi
        sta $0319
        sta $fffb
        lda #$88            ; CIA 1: an IRQ for every 8 bits sent
        sta $dc0d
        lda $dd0d
        lda #$98            ; CIA 2: NMIs for a start bit and 8 bits in
        sta $dd0d
        plp
        rts
.endif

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
t_spd:    .res 1        ; the speed: 0 = 300 ... 5 = 9600 (conmode)
.ifdef UP9600
up_tx:    .res 1        ; a byte is going out
up_t0:    .res 2        ; timer B when up_age last looked
up_now:   .res 2        ; (up_age, up_shr)
up_lt:    .res 1        ; 1: that was in hw_tick, so a jiffy ends before the next
up_el:    .res 2        ; cycles since it was given to the chip
up_rem:   .res 2        ; cycles until it is out
up_q:     .res 1        ; up_hold's waits: 1 at 9600, 2 at 4800 ... 32 at 300
up_qc:    .res 1
up_bit:   .res 2        ; by speed (up_speed): cycles of a bit
up_first: .res 2        ; the latch for the first sample
up_lim:   .res 2        ; cycles a byte takes to go out
up_win:   .res 2        ; a send flag this near to that is the second one
up_j:     .res 2        ; cycles of a jiffy
up_b300:  .res 2        ; (up_speed) a bit at 300 baud
up_ct:    .res 1        ; jiffies CTS has held a byte back
up_rxw:   .res 1        ; jiffies since the byte coming in should have ended
up_dtr:   .res 1        ; jiffies left of a hang-up (DTR low)
up_nc:    .res 1        ; how much of up_ncs has come in
up_iac:   .res 1        ; telnet: bytes of a command still to come (rx_put)
t_call:   .res 1        ; a call is up: the pid of its session (conmode), or 0
.endif
tty_end:
.ifdef UP9600
up_rev:   .res 128      ; bit order reversed: up_rev[i] = i, bits 7..0 as 0..7
                        ; (i < 128; built by tty_init). The CIA shift
                        ; registers move the MSB first, RS-232 the LSB
.endif

.segment "HICODE"

.ifndef UP9600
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
        jsr rx_put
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

; ---- the 6551: what the shared code below asks of the line hardware ----
; (the UP9600 build has its own hw_* routines: docs/design-userport.md)

; hw_cmd: the command register as t_cmd says (RTS, transmit interrupt).
; Not during a disk hold (the callers check hold_cnt). Keeps X and Y.
hw_cmd: jsr t_cmd
        sta ACIA_CMD
        rts

; hw_rtsoff: from rx_put (in the NMI): the receive ring is too full
hw_rtsoff:
        ldx #CMD_THR
        stx ACIA_CMD
        rts

; hw_release: a disk hold has just ended
hw_release:
        jsr hw_cmd
        jmp tty_nmi         ; a byte that came during the hold waits in the
                            ; chip, and turning the receive interrupt on
                            ; raises none: take it now, or the next byte
                            ; overruns it

; hw_tick: every jiffy, from tty_tick
hw_tick:
        lda t_thr           ; RTS off, so no transmit interrupt: a byte to
        beq @r              ; send goes from here, one a jiffy (tty_nmi
        lda hold_cnt        ; sends when the chip is ready, and serves
        bne @r              ; anything else the chip has)
        lda tx_head
        cmp tx_tail
        beq @r
        jmp tty_nmi
@r:     rts

.else
; ---- the UP9600: the same hw_* calls (docs/design-userport.md) ----

; up_byte: from up_nmi: 8 bits are in, the bit clock has stopped. The next
; start bit is 1.3 bits away at the earliest (~135 cycles), and its NMI may
; come inside this: it only starts the clock.
up_byte:
        bit CIA2_PB         ; for VICE only: see PB_RTSON
        jsr up_idle
        lda #0
        sta up_rx
        sta up_rxw
        lda up_held         ; (being held for the disk: no more bytes)
        bne @k
        lda #$90            ; FLAG on again
        sta $dd0d
@k:     lda $dd0c           ; bit 0 came first: it is in bit 7
        cmp #$80
        and #$7f
        tax
        lda up_rev,x
        adc #0              ; bit 7 (the carry) is bit 0
        jmp rx_put

; up_idle: the receive clock is stopped: its latch for the next start bit
up_idle:
        lda up_first
        sta $dd06
        lda up_first+1
        sta $dd07
        rts

; up_hold: from tty_hold: a disk transfer is about to start. RTS off, then
; take what the other side still sends (it needs a moment to stop: what
; comes later is lost) until the line has been quiet for ~1.5 bytes, at
; most 8 bytes; then no more start bits. A byte going out needs nothing:
; both its halves are in CIA 1, which finishes it alone.
up_hold:
        ldy #8
        sty up_drop         ; a byte is coming in: RTS off at its end
        ldx #25             ; none? One right after another would start
@s:     lda up_rx           ; within ~100 cycles: wait 250
        bne @b
        dex
        bne @s
        lda #PB_RTSOFF      ; none: now
        sta CIA2_PB
@q:     lda up_q
        sta up_qc
@q1:    jsr ie_tick         ; (50 ms at 300 baud: the clock keeps time)
        ldx #145            ; 11 cycles each
@w:     lda up_rx
        bne @b
        dex
        bne @w
        dec up_qc
        bne @q1
@mask:  lda #1              ; first: up_byte must not turn FLAG on again
        sta up_held
        lda #$10
        sta $dd0d
        lda up_rx           ; one that began just before that
        beq @r
@b:     lda up_q            ; wait for its end (1 byte is ~1000 cycles at
        sta up_qc           ; 9600, this up to 3800)
@b1:    jsr ie_tick
        ldx #0
@bw:    lda up_rx
        beq @bd
        nop
        nop
        dex
        bne @bw
        dec up_qc
        bne @b1
        jsr up_sync         ; it never ends
        jmp @mask
@bd:    lda up_held
        bne @r
        dey
        bne @q
        beq @mask
@r:     rts

; up_sync: the receiver lost count of its bits: clock the shift register by
; hand (PB7, as up_init's probe) until it is full, so that the next byte
; starts at bit 0. Leaves RTS off and the NMIs on.
up_sync:
        lda #$18
        sta $dd0d
        lda #PB_RTSOFF      ; (PB7 low)
        sta CIA2_PB
        lda #0
        sta $dd0f
        lda CIA2_DDRB
        ora #$80
        sta CIA2_DDRB
        lda $dd0d
        ldx #9
@p:     lda #PB_RTSOFF
        sta CIA2_PB
        lda #PB_RTSOFF | $80
        sta CIA2_PB
        nop                 ; (the flag comes a few cycles after the edge)
        nop
        nop
        nop
        lda $dd0d
        and #$08
        bne @ok
        dex
        bne @p
@ok:    lda #$92
        sta $dd0f
        lda CIA2_DDRB
        and #$7f
        sta CIA2_DDRB
        jsr up_idle
        lda #0
        sta up_rx
        sta up_rxw
        lda $dd0d
        lda #$98
        sta $dd0d
        rts

; up_txirq: from up_icr: 8 bits have gone out, and the second half of the
; byte is next, or that was it. The two flags can come as one (the IRQ off
; for half a byte; VICE 3.9 raises the first one late), so they are not
; counted: up_age says how long ago the byte was given to the chip. The
; next one must not be given to it before this one is out: its two writes
; would fall on the second half that still waits.
up_txirq:
        lda up_tx
        beq @r
        lda #0
        sta up_lt
        jsr up_age
        bcs @out
        tax                 ; up_rem+1
        bne @far
        lda up_rem          ; less than 256 cycles to go: wait for them
        sec                 ; (always so for the second flag at 9600, 4800)
@w:     sbc #5              ; 5 cycles
        bcs @w
@out:   lda #0
        sta up_tx           ; and on to the next byte:
        beq up_kick
@far:   lda up_rem          ; slower: the second flag comes up to a bit
        cmp up_win          ; before the time is up. Don't wait that long:
        lda up_rem+1        ; the first one can't be late by seven bits
        sbc up_win+1
        bcc @out
@r:     rts

; up_age: how long has the byte been going out? Carry set: it is out; clear:
; up_rem = cycles to go (A = its high byte). Time is read off the jiffy's
; timer and added up, so this must run once a jiffy (hw_tick does, and says
; so in up_lt); if a jiffy is missed the byte only seems younger than it is.
up_age: jsr up_tb
        stx up_now
        sta up_now+1
        lda up_t0           ; (it counts down)
        sec
        sbc up_now
        tax
        lda up_t0+1
        sbc up_now+1
        tay
        bcc @j              ; a jiffy ended in between
        lda up_lt
        beq @e
        clc                 ; from one tick to the next: one did, too, only
@j:     txa                 ; this tick runs a little later than the last
        adc up_j
        tax
        tya
        adc up_j+1
        tay
@e:     lda up_now
        sta up_t0
        lda up_now+1
        sta up_t0+1
        txa
        clc
        adc up_el
        sta up_el
        tya
        adc up_el+1
        sta up_el+1
        bcs @r
        lda up_lim
        sbc up_el           ; (carry clear: one less)
        sta up_rem
        lda up_lim+1
        sbc up_el+1
        sta up_rem+1
        bcc @o
        clc
@r:     rts
@o:     sec
        rts

; up_kick: send the next byte, if there is one, none is going out, no disk
; hold is on and CTS lets us. Keeps Y.
up_kick:
        lda up_tx
        ora hold_cnt
        bne up_r
        ldx tx_tail
        cpx tx_head
        beq up_r
        bit CIA2_PB         ; V = PB6, CTS
        bvc up_r            ; (hw_tick tries again)

; up_send: X = tx_tail: send that byte. The shift register sends the MSB
; first, so as 16 bits: 0 (the start bit), bits 0-6; bit 7, seven 1s (the
; stop bit and idle). The second half waits in CIA 1 until the first is out;
; the 14 cycles between the writes are Dallmann's.
up_send:
        lda #0
        sta up_ct
        sta up_el
        sta up_el+1
        sta up_lt
        lda #1
        sta up_tx
        lda #1              ; a writer may be waiting for room
        sta tf_wake
        lda tx_buf,x
        pha
        inx
        txa
        and #TXMASK
        sta tx_tail
        pla
        pha
        and #$7f
        tax
        lda up_rev,x
        lsr a
        sta $dc0c
        pla
        ora #$7f
        nop
        nop
        sta $dc0c
        jsr up_tb
        stx up_t0
        sta up_t0+1
up_r:   rts

; up_tb: CIA 1 timer B: X = low, A = high
up_tb:  lda $dc07
        ldx $dc06
        cmp $dc07
        bne up_tb
        rts

; hw_cmd: RTS as t_thr says, and send if there is something to. Not during a
; disk hold (the callers check hold_cnt). Off is left to up_nmi: at the end
; of a byte, never inside one. Keeps Y.
hw_cmd: lda #0              ; (in this order: the NMI may set t_thr and
        sta up_drop         ; up_drop at any point)
        lda t_thr
        bne @off
        lda #PB_RTSON
        sta CIA2_PB
        jmp up_kick
@off:   lda #1
        sta up_drop
        jmp up_kick

; hw_rtsoff: from rx_put (in the NMI): the receive ring is too full: RTS
; goes off as the next byte ends (up_nmi); the ring has room for it
hw_rtsoff:
        inc up_drop
        rts

; hw_release: a disk hold has just ended. (A byte that was going out when it
; began may still be: at 300 baud it takes longer than a hold. hw_tick
; knows, with no flag.)
hw_release:
        lda #0
        sta up_drop
        sta up_held
        lda $dd0d           ; old edges
        lda #$90
        sta $dd0d
        jmp hw_cmd

; hw_tick: every jiffy, from tty_tick: the end of a hang-up, and what the
; interrupts can't do: a lost flag, a byte that CTS held back
hw_tick:
        lda up_dtr
        beq @h
        dec up_dtr
        bne @h
        lda #DDR_LINE       ; DTR up again
        sta CIA2_DDRB
@h:     lda up_tx           ; a send flag that got lost
        beq @o
        jsr up_age
        lda #1
        sta up_lt
        bcc @o
        lda #0
        sta up_tx
@o:     lda hold_cnt
        bne up_r2
        lda up_rx
        beq @t
        inc up_rxw          ; (up_byte clears it)
        lda up_rxw
        cmp #UP_RXWAIT
        bcc @t
        jsr up_sync
        jsr hw_cmd
@t:     lda up_tx
        bne up_r2
@idle:  ldx tx_tail
        cpx tx_head
        beq @r
        bit CIA2_PB
        bvs @go
        inc up_ct           ; CTS off: after 50 ms send it anyway, as CCGMS
        lda up_ct
        cmp #UP_CTSW
        bcc @r
@go:    jmp up_send
@r:
up_r2:  rts

; up_speed: A = the speed code (checked): the latches and the waits for it.
; Everything comes from one number, as in CCGMS: the cycles of a bit at 300
; baud, halved for each step (rounded at the end).
up_speed:
        sta t_spd
        ldx #<3284          ; PAL
        ldy #>3284
        lda $02a6
        bne @p
        ldx #<3409          ; NTSC
        ldy #>3409
@p:     stx up_b300
        sty up_b300+1
        lsr a               ; the jiffy's length (iec_init's latch + 1)
        ldx #$26
        ldy #$40
        bcs @j
        ldx #$96
        ldy #$42
@j:     stx up_j
        sty up_j+1
        ldy t_spd           ; half a bit: the send clock (the SDR shifts out
        iny                 ; a bit every second underflow)
        jsr up_shr
        jsr up_dec
        lda up_now
        sta $dc04
        lda up_now+1
        sta $dc05
        ldy t_spd
        jsr up_shr
        lda up_now
        sta up_bit
        lda up_now+1
        sta up_bit+1
        lsr a               ; the first sample: 1.5 bits less the NMI's way
        sta up_first+1
        lda up_bit
        ror a
        clc
        adc up_bit
        sta up_first
        lda up_first+1
        adc up_bit+1
        sta up_first+1
        lda up_first
        sec
        sbc #46
        sta up_first
        bcs @f
        dec up_first+1
@f:     jsr up_idle
        jsr up_dec          ; the other samples: the NMI writes these
        lda up_now
        sta up_b0
        lda up_now+1
        sta up_b1
        lda up_bit+1        ; a byte is out 16.5 bits after up_send at the
        lsr a               ; latest (two halves, and up to half a bit until
        sta up_lim+1        ; the clock's next edge), and 16 cycles for luck:
        lda up_bit          ; bit / 2 + 16 ...
        ror a
        clc
        adc #16
        sta up_lim
        bcc @l
        inc up_lim+1
@l:     ldx #16             ; ... + 16 bits
@a:     lda up_lim
        clc
        adc up_bit
        sta up_lim
        lda up_lim+1
        adc up_bit+1
        sta up_lim+1
        dex
        bne @a
        lda up_bit          ; up_win: 1.25 bits + 16
        sta up_win
        lda up_bit+1
        lsr a
        ror up_win
        lsr a
        ror up_win
        sta up_win+1
        lda up_win
        clc
        adc #16
        bcc @w
        inc up_win+1
        clc
@w:     adc up_bit
        sta up_win
        lda up_win+1
        adc up_bit+1
        sta up_win+1
        lda #64             ; up_hold's waits: 2 ^ (5 - code)
        ldy t_spd
        iny
@s:     lsr a
        dey
        bne @s
        sta up_q
        rts

; up_shr: up_now = up_b300 / 2^Y, rounded
up_shr: lda up_b300
        sta up_now
        lda up_b300+1
        sta up_now+1
        tya
        beq @r
@l:     lsr up_now+1
        ror up_now
        dey
        bne @l
        bcc @r
        inc up_now
        bne @r
        inc up_now+1
@r:     rts

; up_dec: up_now - 1 (a timer with latch n runs n + 1 cycles)
up_dec: lda up_now
        bne @d
        dec up_now+1
@d:     dec up_now
        rts

; up_match: A = a byte that came in. The line has no carrier signal: the
; modem's CR LF NO CARRIER is the end of the call. Keeps A.
up_match:
        ldx up_nc
        cmp up_ncs,x
        beq @m
        ldx #0
        cmp #13
        bne @s
@m:     inx
        cpx #UP_NCLEN
        bne @s
        sta tf_hup          ; (A = 'R': not 0)
        ldx #0
@s:     stx up_nc
        rts
up_ncs: .byte 13, 10, $4e, $4f, $20, $43, $41, $52, $52, $49, $45, $52
UP_NCLEN = * - up_ncs
.endif

; ---- shared by both line drivers ----

; rx_put: A = a byte from the line (in the NMI, ROM out). CTRL-C and
; CTRL-Z become flags, anything else goes into the receive ring, and at
; RXSTOP bytes RTS goes off (a disk hold has it off already; its end asks
; t_cmd). Clobbers A and X, keeps Y.
rx_put: ldx t_raw
        cpx #2
        bcs @put            ; binary: every byte is data, CTRL-C too
.ifdef UP9600
        jsr up_match        ; NO CARRIER? Then tty_tick hangs up, and until it
        ldx tf_hup          ; does, nothing more comes in (the call's length
        bne @r              ; after the message)
        ldx up_iac          ; what a caller's telnet says to mgetty's options
        bne @iac            ; (RFC 854) is not typed: there is a $03 in it
        cmp #$ff
        beq @ff
.endif
        cmp #$03            ; CTRL-C: SIGINT, never queued
        bne @nc
        sta tf_int
        rts
@nc:    cmp #$1a            ; CTRL-Z: SIGTSTP, unless a raw reader wants it
        bne @put
        ldx t_raw
        bne @put
        sta tf_stp
        rts
@put:   ldx rx_head
        sta rx_buf,x
        inx
        txa
        cmp rx_tail
        beq @r              ; full: the byte is lost
        sta rx_head
        sec                 ; RXSTOP bytes in it: RTS off
        sbc rx_tail
        cmp #RXSTOP
        bcc @w
        ldx t_thr
        bne @w
        inc t_thr
        ldx hold_cnt
        bne @w
        jsr hw_rtsoff
@w:     lda #1
        sta tf_wake
@r:     rts
.ifdef UP9600
@ff:    ldx #2              ; IAC: a command follows ...
        bne @si
@iac:   dex
        beq @si             ; (that was the option)
        cmp #$ff
        beq @z
        cmp #$fb            ; ... and after WILL, WONT, DO, DONT an option
        bcs @si
@z:     ldx #0
@si:    stx up_iac
        rts
.endif

; tty_tick: every jiffy, from the IRQ (via tcall)
tty_tick:
        lda hold_cnt        ; a disk hold ends 3 quiet jiffies after its last step
        beq @w
        dec hold_cnt
        bne @w
        jsr hw_release
@w:     jsr hw_tick
        lda tf_wake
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

.ifndef UP9600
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
.endif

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
.ifdef UP9600
        lda tx_tail         ; what was still to be sent would reach the modem
        sta tx_head         ; as commands
        lda #0
        sta t_call
        sta up_iac
.endif
        lda hold_cnt
        bne @r
        jsr hw_cmd
@r:     rts

; tty_mode: Y = 0 cooked, 1 raw, 2 binary (conmode with stdin on the serial
; line). Binary passes every byte both ways as it is (CTRL-C too, no LF
; to CR LF) and a read returns all that is waiting: for a terminal program.
; In binary mode only the process that set it reads the line (tty_rd),
; and only it may change the mode while it lives: anyone else gets EBUSY
; (screen's line can't be taken from it).
;
; Y = $40 + ...: line operations, both builds. $40-$45: set the speed (300,
; 600, 1200, 2400, 4800, 9600 baud); EAGAIN while there is something to send
; (it would go out at the new one). $48: get: the speed code + the line's
; kind * 16. $51-$53: set the kind: 1 plain, 2 an ANSI terminal, 3 a modem
; (a UP9600 line is always a modem). $57 (UP9600): a call is up, and the
; line this process's: until it ends or the call does, no process of the
; console gets a mode or a speed there (EBUSY). Another process's binary mode: EBUSY,
; except for get.
; Returns A = 0 or a value, or an error + $80 (tty_cmhook sorts them).
.ifndef UP9600
ctl_tab:  .byte $15, $16, $17, $18, $1a, $1c   ; 8N1, on a SwiftLink's clock
kind_tab: .byte $80, $a0, $c0
.endif
tty_mode:
        cpy #$48
        beq @get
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
        lda #EBUSY | $80
        rts
@get:   ldx #1              ; tty_on: bit 6 a modem, bit 5 an ANSI terminal
        bit tty_on
        bvc @g1
        ldx #3
        bne @g2
@g1:    lda tty_on
        and #$20
        beq @g2
        inx
@g2:    txa
        asl a
        asl a
        asl a
        asl a
        ora t_spd
        rts
@inval: lda #EINVAL | $80
        rts
@line:  tya
        and #$3f
        cmp #SPD_N
        bcs @kind
        tay                 ; the speed
        lda tx_head
        cmp tx_tail
        bne @wait
.ifdef UP9600
        lda up_tx
        bne @wait
        tya
        jsr up_speed
.else
        sty t_spd
        lda ctl_tab,y
        sta ACIA_CTL
.endif
        lda #0
        rts
@wait:  lda #EAGAIN | $80
        rts
@kind:
.ifndef UP9600
        sec
        sbc #$11            ; 1-3
        cmp #3
        bcs @inval
        tay
        cpy #2
        bne @k1
        lda #0              ; a modem: losing DCD is not a hangup
        sta t_darm
@k1:    lda tty_on
        and #$0c            ; (what modem it is and UCI: boot found out)
        ora kind_tab,y
        sta tty_on
        lda #0
        rts
.else
        cmp #CM_CALL & $3f  ; a call is up: the line is this process's
        bne @inval          ; (login, then the shell: same pid) and its
        ldx cur             ; children's
        lda p_pid,x
        sta t_call
        lda #0
        rts
.endif
@set:
.ifdef UP9600
        cpy #3              ; (hanging up is always possible)
        beq @nocall
        lda t_call
        beq @nocall
        jsr pid_alive
        bcs @up
        lda #0              ; that session has ended
        sta t_call
        beq @nocall
@up:    ldx cur
        jsr tty_of
        bne @nocall         ; one of the caller's own programs
        lda #EBUSY | $80
        rts
@nocall:
.endif
        cpy #$40
        bcs @line
.ifdef UP9600
        cpy #4
        bcs @inval
        cpy #3              ; 3: hang up (DTR low for half a second); the mode
        bne @md             ; stays
        lda #UP_DTRJ
        sta up_dtr
        lda #DDR_DTR
        sta CIA2_DDRB
        lda #0
        sta t_call
        rts
@md:
.else
        cpy #3
        bcs @inval
.endif
        sty t_raw
        ldx cur
        lda p_pid,x
        sta t_rawpid
        lda #0
        sta lb_len
        sta lb_rpos
        sta lb_ready
        sta i_esc
        rts

.ifdef UP9600
; pid_alive: A = a pid -> carry set: it lives. Keeps A and Y
pid_alive:
        ldx #MAXPROC-1
@l:     cmp p_pid,x
        bne @n
        pha
        lda p_state,x
        beq @d
        cmp #PS_ZOMBIE
        beq @d
        pla
        sec
        rts
@d:     pla
@n:     dex
        bpl @l
        clc
        rts
.endif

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
        jsr hw_cmd          ; (RTS off: tty_tick sends)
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
        jsr hw_cmd
@p:     pla
        clc
        rts
@e:     sec
        rts

; in_map: A = byte from the line -> A = key as the console gives it
; (RETURN K_RET, DEL K_DEL, ESC [ A-D or ESC O A-D cursor keys); carry set:
; drop it (a NUL: telnet sends RETURN as CR NUL)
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
        tax
        beq @drop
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
        beq @csi
        cmp #$4f            ; O: a terminal in application mode
        bne @drop           ; ESC and anything else: dropped
@csi:   lda #2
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