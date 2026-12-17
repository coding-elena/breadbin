# Serial line on the userport (UP9600): design

Status: **built** (2026-12-15), tested in VICE; a remote login works on a real card (2026-12-16): the driver, the line speeds and the modem line ([design-up9600-modem.md](design-up9600-modem.md)).

[design-tty.md](design-tty.md) describes the ACIA driver. Everything above the chip stays as it is there: the rings, the line discipline, the ANSI translation, `tty_of`, the signals, binary mode, `tcall`, the hooks. Only the code that talks to the hardware changes.

## Builds

| | ACIA (default) | UP9600 |
|---|---|---|
| Hardware | SwiftLink / Turbo232 (6551 at `$DE00`, NMI) | Dallmann's UP9600 userport wiring |
| Build | `make` | `make up9600` |
| Output | `build/breadbin.{prg,d64,d81}` | `build/breadbin-up9600.{prg,d64,d81}` |
| Kernel objects | `build/k/` | `build/k-up9600/` (`ca65 -D UP9600`) |
| VICE | `make run-tty` | `make run-up9600` (`-userportdevice 2 -rsuserup9600 -rsuserdev 0 -rsuserbaud 9600`) |

The programs in `/bin` are the same in both. Programs that care which interface is there should read `tty_on` at run time (a new bit 4, below), not be built twice. The UP9600 kernel never touches `$DE00`, so a GeoRAM keeps working there.

## Sources

- C64-Wiki, [UP9600](https://www.c64-wiki.com/wiki/UP9600): the cable (with a 7404, RTS/CTS); not compatible with a C128 in C64 mode.
- Michael Steil, [UP9600: How to Bit-Bang 9600 Baud RS-232 on the C64](https://www.pagetable.com/261) (also at `?p=1656`), 2022: how it works. Two corrections from its comments: a byte is one *start* bit, 8 data bits, one stop bit; footnote 7 has PAL and NTSC swapped (the body's 1022727 Hz NTSC, 985249 Hz PAL are right).
- Dallmann's original mail to Novaterm's author with the driver, 30 Nov 1997: [`up9600.txt`](https://www.pagetable.com/docs/up9600/up9600.txt). The reference for register values below.
- The same driver as adapted in Zimodem (KERNAL vectors, no CTS check): [`cbm8bit/src/up9600.asm`](https://github.com/bozimmerman/Zimodem/blob/master/cbm8bit/src/up9600.asm).
- **The working reference: CCGMS Terminal FUTURE** (Craig Smith, Alwyz, Michael Steil), [`mist64/ccgmsterm`](https://github.com/mist64/ccgmsterm), `rs232lib/`: `rs232_up9600.s` (Dallmann's driver, cleaned up), `rs232_userport.s` (the plain userport, 300–2400, from Novaterm 9.6), `rs232_swiftlink.s` (the 6551). It is the program the WiFi SIXFOUR card was seen answering, so what CCGMS does with the lines is what is known to work. Below, "CCGMS" means these files (read December 2026; quotes via a web reader, not byte-checked).

What the sources agree on, beyond the tables below:
- 9600 baud is the ceiling of the method; the KERNAL's own userport driver at 2400 "does not work reliably in practice" (Steil).
- The receive NMIs must stay under ~60 cycles including a 40-cycle badline; the start-bit NMI starts the timer within ~30 cycles of the edge.
- Dallmann's `nmi_startbit` and `nmi_bytrdy` switch the NMI vector's low byte only, so they "must be in the same code page".
- Dallmann: disable the interface before any floppy or printer access. Breadbin's disk holds do that.
- A C128 in 128 mode (and a Fast Serial drive) can't share the CIA 1 shift register: a jumper between M and 5 is the workaround. Not a Breadbin target.

## Wiring

| Userport | Signal | CIA |
|---|---|---|
| B + C + 7 | RXD | /FLAG2 (start-bit edge → NMI), PB0, SP2 (CIA 2 shift register in) |
| M + 5 | TXD | PA2 and SP1 (CIA 1 shift register out) |
| 6 + L | RX clock | CNT2 fed from PB7 (CIA 2 timer B output) |
| D | RTS (out) | PB1 |
| K | CTS (in) | PB6 |
| E | DTR (out) | PB2 |

**Lines, as CCGMS uses them under UP9600:**

| Line | Pin | CCGMS | Breadbin |
|---|---|---|---|
| RTS | PB1, output | off at 200 bytes in the receive buffer, on again below 50 | the same (`RXSTOP`/`RXGO` already are 200/50) |
| CTS | PB6, input | read before each byte sent: waits (50 ms timeout) while CTS = 0 and DTR = 1 | waits while PB6 = 0, with a timeout, as CCGMS |
| DTR | PB2 | **hang-up**: made an output, driven low for ½ s, then the DDR goes back to RTS only | the same, as the first step of a hang-up (decision in design-up9600-modem.md) |
| DCD | PB4 on the KERNAL cable | **never read**, under any driver | not relied on: `NO CARRIER` text (design-up9600-modem.md) |
| DSR | PB7 on the KERNAL cable | never read (PB7 is the clock) | gone |
| RI | PB3 | never read | not used |

The C64-Wiki cable has only RXD, TXD, RTS and CTS. CCGMS still drives DTR on PB2; where a card or cable doesn't wire it, that does nothing. Whether a given WiFi card wires DTR, and whether its firmware hangs up on it, is a property of the card (see design-up9600-modem.md), so Breadbin always ends with `+++`/`ATH` too.

## CIA usage

### Today (both builds)

| Resource | User |
|---|---|
| CIA 1 timer A | the jiffy IRQ (KERNAL default; acked in `proc.s` `irq`, polled as bit 0 of `$DC0D` by `ie_tick`/`ie_poll` in `iec.s`) |
| CIA 1 timer B, SDR | unused |
| CIA 2 port A | VIC bank (PA0-1), IEC ATN/CLK/DATA (PA3-7), bit by bit in `iec.s`; PA2 is a KERNAL output (`$DD02` = `$3F`) |
| CIA 2 timer A | unused |
| CIA 2 timer B | `iec.s` bus timeouts, one-shot, polled (`TB_CR` bit 0); its NMI is off (`iec_init`) |
| CIA 2 SDR, FLAG | unused |
| CIA 2 NMI mask | RESTORE path in `main.s` writes `$7F` to `$DD0D` (all off) |

### UP9600 build

| Resource | Use | Change needed |
|---|---|---|
| CIA 1 timer A | TX bit clock: continuous, SP out (`$DC0E` = `$41`), latch 51 (NTSC) / 49 (PAL) per Dallmann's code | the jiffy moves off it |
| CIA 1 SDR | TX: each byte is two writes (start bit + bits 0-6, then bit 7 + stop bits), an IRQ after each | the IRQ handler must dispatch on `$DC0D` |
| CIA 1 timer B | the jiffy: continuous, `$DC0F` = `$01`, latch 17045 (NTSC, `$02A6` = 0) / 16421 (PAL) | set in `iec_init`, before the first bus step; `ie_tick`/`ie_poll` test bit 1, not bit 0, and don't read `$DC0D` in timer B's last cycles (below) |
| CIA 1 IRQ mask | `$82`, and `$88` once the interface is found: timer B and SDR (timer A's IRQ off) | |
| CIA 2 timer B | RX bit clock: PB7 pulses on CNT2; started by the start-bit NMI (`$DD0F` = `$13`), stopped after the byte (`$92`); latch 103 (NTSC) / 99 (PAL) | `iec.s` loses it |
| CIA 2 timer A | `iec.s` bus timeouts, one-shot, polled | move `TB_*` to `$DD04`/`$DD05`/`$DD0E`; keep `$DD0E` bit 6 = 0 (SDR stays an input) and bit 1 = 0 (no PB6 output: PB6 is CTS) |
| CIA 2 SDR | RX: byte arrives bit-reversed, read in the NMI, reversed through a 128-byte table | |
| CIA 2 NMI mask | idle `$98` (FLAG + SDR); start bit: FLAG off until the byte is in | RESTORE path must not write `$7F`; holds mask FLAG + SDR |
| CIA 2 port A | PA2 is wired to SP1 (pin M + 5) | **PA2 is an input** (`$DD02` bit 2 = 0, set in `iec_init`). CCGMS leaves it an output at 1 (a CIA output at 1 is only a pull-up, so SP1 still pulls the line low), but Breadbin's bus code writes PRA read-modify-write while the line may be sending: a read of PA2 while SP1 sends a 0 gives 0, and writing that back would hold TXD low. As an input its latch doesn't matter |
| CIA 2 port B | PB1 RTS out, PB6 CTS in, PB2 DTR (output only while hanging up), PB7 timer output (CRB PBON overrides the DDR) | `$DD03` = `$02`, as CCGMS; the port is written whole, `$7B` (RTS on) or `$79` (off), never read-modify-write. PB2's latch holds 0: making it an output drops DTR |

**Speeds (CCGMS):** UP9600 runs 300–9600 (its table: 300, 1200, 2400, 4800, 9600 work; 19200 and 38400 don't). CCGMS computes one constant per standard for 300 baud and halves it per step:

| | CIA 2 timer B (RX, `clock / baud`) | CIA 1 timer A (TX, `clock / 2·baud`) |
|---|---|---|
| PAL 300 / 9600 | 3284 / 102 | 1642 / 51 |
| NTSC 300 / 9600 | 3409 / 106 | 1704 / 53 |

(CCGMS's own note: "technically, the timer values need to be 1 less".) Dallmann's code gives 99/103 and 49/51 at 9600; Steil's formula 102/106 and 50/52. Breadbin uses `clock / baud − 1` and `clock / 2·baud − 1`, and measures.

CCGMS starts the RX timer at the start bit and samples on its first underflow, at about one bit time plus the NMI latency. Breadbin takes the first sample at 1.5 bits less the NMI's way, at every speed.

**Detection:** CCGMS has none: the user picks the modem type in its menu. Breadbin's PB7 probe (below) comes from Dallmann's install routine, not from CCGMS.

**Disk access:** CCGMS's `rs232lib` says the driver "needs to be" switched off before the serial disk is used. Breadbin's holds do that per step.

**ROM banking:** CCGMS requires `$34`, not `$30`, in `$01` whenever the KERNAL ROM is off, because its NMI goes through `$0318`. Breadbin points `$FFFA` at its own entry too, so `$30`/`$35` stay fine (conflict 4 below).

## Conflicts and what to do about them

1. **CIA 2 timer B (`iec.s`).** Move the bus timeouts to CIA 2 timer A in the UP9600 build (`.ifdef UP9600` around the three `TB_*` constants). Same one-shot, same polling; the ACIA build stays as is.
2. **Jiffy on CIA 1 timer A.** Reprogram CIA 1 at boot (after the KERNAL's IOINIT): timer B for the jiffy, timer A for TX. `ie_tick`/`ie_poll` test a `JIFFY` constant (`$01` ACIA, `$02` UP9600). Nothing calls the KERNAL's IOINIT or CINT later (checked). **The 6526 timer B bug:** a read of `$DC0D` in the cycle before timer B runs out loses timer B's flag (VICE emulates it); the bus loops poll so often that 1.4% of the jiffies were lost during disk reads (`test_features.Clock`). So `ie_tick`/`ie_poll` wait out timer B's last 24 cycles before they read `$DC0D`, as `up_icr` does. (Skipping the read for the last 256 cycles was not enough: in a block read the next poll can be over a jiffy away, and 2-3% were still lost.) Done 2026-12-14.
3. **`$DC0D` reads clear every CIA 1 flag.** The IRQ handler's `lda $dc0d` becomes `jsr up_icr` (same 3 bytes, like `tty_sigchk`): read once, serve SDR (bit 3) and return from the IRQ if there was no jiffy (bit 1). `ie_tick`/`ie_poll` also read `$DC0D` with interrupts off and would eat an SDR flag, so a byte half sent would stall. A byte on its way needs nothing: both halves are in the chip, which finishes it alone; `hw_release` starts the next one.
4. **NMI latency.** `up_nmi` (at `$0200`, reachable with the ROM in and out: `$0318` and `$FFFA`) starts CIA 2 timer B before anything else, 23 cycles after the edge with the ROM in, 16 without, plus the running instruction and a badline. Bit 0 is then sampled 0.2-0.7 of a bit after it begins.
5. **RESTORE vs serial NMI.** Simpler than the ACIA: read `$DD0D` once. Bit 7 set: a CIA 2 source (bit 4 FLAG: start bit; bit 3 SDR: a byte). Clear: RESTORE. The `t_busy` / late-NMI special cases for the 6551 go away, but nesting stays possible: the byte NMI of one byte and the start bit of the next are ~1 bit (≈100 cycles) apart, so the byte NMI must re-arm FLAG within that time and store into the ring with nothing slow before it.
6. **Disk holds.** The 6551 keeps one byte during a hold; the userport keeps none. `up_hold`: RTS off, take what still comes in until the line is quiet for ~1.5 bytes (at most 8 bytes), FLAG off. A byte arriving later is lost, so the far end must honour RTS within 8 bytes. Release: as now, 3 quiet jiffies, then FLAG and RTS on.
7. **TX timing.** The second SDR write follows the first by 14 cycles. The next byte must not be written before the second half is out, 16 to 16.5 bits later. The two SDR flags can't be counted to know that: they merge when the IRQ is off for ~800 cycles, and always do in VICE 3.9. `up_age` measures the time on CIA 1 timer B instead, every jiffy and at every flag, so a lost flag costs at most a jiffy.
8. **CTS.** Dallmann's original and CCGMS both send the next byte only while `$DD01` bit 6 (PB6) is 1; the Zimodem adaptation dropped the check. Breadbin keeps it: the sender (IRQ or `tty_tick`) looks at PB6 before each byte. CCGMS gives up waiting after 50 ms and sends anyway, so a card that never raises CTS still works, slowly; Breadbin does the same. A line without CTS reads 1 (the CIA's pull-up) and always sends.

## Status lines (`TTY_ST`, `$02A8`)

`screen` and `lmb` read bit 5 (DCD) and bit 6 (DSR), 0 = on. There is no DSR (PB7 is the clock), and CCGMS never reads DCD under any driver, so neither does Breadbin at first: the driver keeps both 0 (on). Both programs already cope with lines that never change: the end of a call is found by `NO CARRIER` and their timeouts. There is no `modem_probe` on this line: it is a modem by construction (design-up9600-modem.md).

## `tty_on`

Bit 4 (new): the line is UP9600. Set together with bit 7 by the UP9600 `tty_init`. `fastfetch` prints `Serial: UP9600` for it instead of `Serial: 6551 ACIA`.

**Finding the interface.** Dallmann's install probe works without anything at the far end: with all CIA 2 NMIs off (`$DD0D` = `$7F`) and PB7 an output (`$DD03` = `$80`), it toggles PB7 eight times. On a UP9600 cable PB7 is tied to CNT2, so the eight pulses clock eight bits into CIA 2's shift register and its flag (`$DD0D` bit 3) comes on. Without the cable it stays off, and the driver reports no interface. The UP9600 `tty_init` does the same: no flag, no line (`tty_on` stays 0, `/dev/ttyS0` gives `ENODEV`). This only proves the PB7–CNT2 bridge.

## Memory

| Where | What |
|---|---|
| LOWNMI, `$0200`-`$0276` (BASIC's input buffer and the KERNAL's unused table of open files), 99 of 119 bytes | `up_nmi`, `up_hold0` |
| LOWCODE | `up_icr` in the place of the ACIA's NMI hook |
| HICODE, TTYBSS | everything else; `up_rev`, the 128-byte bit-reverse table, is built at boot |
| kernel RAM | the `jsr` hooks of the same size, +19 bytes of code in all |

## VICE 3.9 and its UP9600 (from its source and measured)

- It opens its TCP line at the first write to port B and closes it at a reset, so a peer sees two connections: the second one counts.
- Eight PB7 pulses with no read of `$DD01` between them make it put a `$00` byte into the shift register (its answer to the detection probe). The bit clock pulses PB7 at every byte, so `up_byte` reads the port each time.
- It drops a byte that is coming in when RTS goes off.
- It raises the flag of the first half of a sent byte late, together with the second's.
- It doesn't check the bit timing: the timer constants and the latency budget are only proven on the card.

## Order of work

1. Driver interface: move the 6551 accesses behind `hw_*` routines in `tty.s`; ACIA build byte-for-byte equivalent in behaviour (serial test classes pass).
2. `iec.s`: timeouts on CIA 2 timer A, `JIFFY_BIT` in `ie_tick`/`ie_poll` (UP9600 only). Fast-read check both ways, as CLAUDE.md asks.
3. Boot: CIA 1 timers swapped, `$DD02`/`$DD03`, bit-reverse table.
4. RX: NMI entry, start bit, byte, ring, RTS flow control.
5. TX: SDR pair from the IRQ (`up_icr`), CTS.
6. Holds, `modem_probe`, `tty_on` bit 4, `fastfetch`.
7. Tests: the serial test classes run against `breadbin-up9600` with the VICE userport options; then the full suite, NTSC and Open ROMs, on both builds.
8. Docs: this file becomes the design, `terminal.md` gets the cable and `make run-up9600`.

## Open questions

All for the real card; VICE can't answer them.

- The timer constants and the start-bit window at 9600, with the screen busy (badlines, up to ~43 cycles), on PAL and NTSC.
- How many bytes the WiFi SIXFOUR still sends after RTS goes off (`up_hold` takes 8).
- Open ROMs (MEGA65): do they touch CIA 1 timer B or reprogram the CIAs?
