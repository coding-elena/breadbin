# Serial line: speed, late modems, late terminals (plan)

Status: **speeds and `stty` are built** (2026-12-15; see the plan, Phase 2); the modem line is built for the UP9600 card ([design-up9600-modem.md](design-up9600-modem.md)); the rest is a plan. It applies to both builds (ACIA and UP9600, [design-userport.md](design-userport.md)); [design-tty.md](design-tty.md) is the driver as it is.

Three things to support:
1. **Speeds 300–9600 baud**, set by the user, not fixed at 9600.
2. **A WiFi modem that isn't ready at boot**: powered later, still booting, or answering before it has joined a network.
3. **A terminal that connects late**: socat/PuTTY started after the C64, or a terminal that is reached through the WiFi modem only once it is online.

## What is wrong today

- The speed is a constant (`CTL_SPEED = $1C`, 9600 on a SwiftLink).
- `modem_probe` runs **once, at boot**, and its answer (`tty_on` bits 6 and 5, `$02A7`) is final:
  - a modem that answers late is never a modem: `fetch`, `ipaddr` and `lmb` refuse the line (they test bit 6), and `init` starts a login on it;
  - a login on a modem line is worse than useless: the login prompt goes to the modem, a modem in command mode echoes it, and the line discipline's own echo sends it back, so the two can talk to each other forever. A modem's unsolicited `RING` or boot banner ends in CR, which login reads as an empty user name, and it prompts again.
- A login on a line where nothing listens prints `breadbin login:` into the void at boot. A terminal that connects later shows nothing until the user presses RETURN (login then prompts again: an empty name loops back). That part already works, by luck.

## Speeds

### Hardware

| Speed | ACIA control register (SwiftLink, 3.6864 MHz: twice the 6551 table) | UP9600 TX latch (CIA 1 timer A) PAL / NTSC | UP9600 RX latch (CIA 2 timer B) PAL / NTSC |
|---|---|---|---|
| 300 | `$15` | 1641 / 1703 | 3283 / 3408 |
| 600 | `$16` | 820 / 851 | 1641 / 1703 |
| 1200 | `$17` | 409 / 425 | 820 / 851 |
| 2400 | `$18` | 204 / 212 | 409 / 425 |
| 4800 | `$1A` | 101 / 105 | 204 / 212 |
| 9600 | `$1C` | 50 / 52 | 102 / 106 |

UP9600 latches from Steil's formulas (`clock / (2·baud) − 1`, `clock / baud − 1`; 985249 Hz PAL, 1022727 Hz NTSC), to be checked against Dallmann's values at 9600 (49/51, 99/103) and by measuring. The Turbo232 is taken to be SwiftLink-compatible at these speeds; to be checked.

**Decision: 300–9600 only, no 19200.** The rings, RTS thresholds and `screen`'s timing are sized for 9600, and UP9600 stops at 9600. Lower speeds only make all of that easier.

**UP9600 at low speeds: first sample.** Today's scheme starts CIA 2 timer B at the start bit and samples on each underflow: the first sample comes one bit time plus the NMI latency (~30–50 cycles) after the edge. At 9600 (103 cycles a bit) that is near the middle of bit 0; at 300 (3283 cycles) it is at the very start of bit 0. So the start-bit NMI loads the timer with **1.5 bit times minus the entry latency** for the first period (force load), then writes the latch with one bit time for the rest: a CIA reloads its latch only at the next underflow. Same NMI length; right at every speed.

**Probe windows.** `mp_flush` waits for 10 ms of silence; at 300 baud the gap between two bytes of one answer is 33 ms. The silence and the reply windows become a number of byte times (at least 3), not fixed polls.

### Interface for programs

**Decision: extend `SYS_CONMODE`, no new system call.** It is already Breadbin's `ioctl` (mode `$80` + fd in X). A new call needs 3 bytes in the `$CF00` page, which has 4 left, and code in the cassette buffer, which has 1. A new operation inside `conmode` costs neither: `tty_cmhook` passes A on to `tty_mode` under the ROM with `tcall` (its `and #3` becomes `and #$7f`, same size), and the new code lives there.

A layout (bit 7 as today: fd in X):

| A bits 6, 5-3 | Operation | Bits 2-0 | Returns |
|---|---|---|---|
| 0, – | mode, as today | 0 cooked, 1 raw, 2 binary | 0 / `EBUSY` |
| 1, 0 | set speed | 0 = 300 … 5 = 9600 | 0 / `EINVAL` / `EBUSY` |
| 1, 1 | get | – | A = speed code + line kind × 16 |
| 1, 2 | set line kind | 0 unknown, 1 terminal, 2 ANSI terminal, 3 modem | 0 / `EBUSY` |

`EBUSY` follows the binary-mode rule: while a process has the line in binary mode, only it may change the line. The kernel keeps the speed code in `TTYBSS`; the line kind stays in `tty_on` bits 5 and 6, which programs already read, so `fetch`, `ipaddr`, `lmb` and `screen` keep working unchanged and see a late modem as soon as it is recorded.

## Commands

**Decision: Unix names where Unix has the thing, one new command for what it doesn't.**

### `stty`: Unix, a subset

```
stty [-F device] [speed] [raw | -raw | cooked | sane]
```

- No operands: `speed 9600 baud; line: modem` (on the console: `console`).
- `-F` as in GNU/Linux `stty` (BSD's `-f` is the same idea): without it, stdin's terminal, as on Unix.
- `stty 2400`, `stty -F /dev/ttyS0 1200`; any other number: `stty: invalid argument`, exit 1.
- `raw`/`-raw`/`cooked`/`sane` map onto modes 1 and 0. `sane` leaves the speed alone, as on Unix.

Why `stty`: it is exactly the Unix tool for this, people will type it first, and its behaviour on a serial line is well known. Only what Breadbin has: no `-a` flag zoo, no `ixon`, no character remapping (there is no termios to show).

### `getty`: Unix (agetty's `-w`), run by `init`

```
getty [-w] [speed] tty
```

`init` runs `getty -w ttyS0` on the serial line instead of `login`. `getty` sets the line up, decides whether a login belongs there, and **becomes** `login` with `SYS_EXEC` (same process, same pid, so `init`'s respawn logic stays as it is). A waiting `getty` costs what a waiting `login` costs today: one small process.

Its speed comes from its argument, else from `/etc/ttys` (below), else the kernel's (9600).

`-w` (from Linux `agetty --wait-cr`): send nothing until something arrives. This fixes all three cases:

1. `getty` puts the line in **raw mode** (no echo: nothing can bounce between it and a modem) and sends nothing.
2. When bytes arrive, it waits for ~0.3 s of silence and looks at what came:
   - **a lone CR or LF, then silence**: a person pressed RETURN. Send `ESC [ 5 n`; an answer makes it an ANSI terminal, none a plain one. Record the kind, put the line back in cooked mode, exec `login`. The terminal never sees `AT`.
   - **anything else** (`READY`, `OK`, `RING`, `NO CARRIER`, an ESP boot banner, or a CR followed by more: Hayes answers start with CR LF): ask `AT`. `OK` makes it a modem: record it (`tty_on` bit 6) and keep waiting, silently, without ever prompting. No `OK`: treat it as a terminal (as above).
3. On a modem line `getty` stays in raw mode and drops what comes when no program has the line. `screen`, `fetch`, `lmb` and `ipaddr` take the line in binary mode and `getty`'s reads wait (the existing rule), so nothing is taken from them.

**Late modem**: the WiFi card's first banner or `OK` turns the line into a modem line within a second; `fetch` and `lmb` work from then on, without a reboot. A modem off WiFi still answers `AT`; `ipaddr` then reports `network is down`, as it does now.

**Late terminal**: nothing is sent into the void at boot; whenever the user connects and presses RETURN, the login prompt comes.

**Terminal through the modem** (a modem line, and someone dials in, or the modem connects out to a host that is a terminal): out of scope here: a dial-in login needs `ATS0` auto-answer and `CONNECT` handling in `getty`. Noted under open questions.

`init` changes only in what it spawns (`/bin/getty` with `-w ttyS0`) and loses its bit 6 test: `getty` decides now. Its respawn after the login ends stays as it is.

### `/etc/ttys`: Unix-inspired, one line

```
ttyS0  2400  on
```

Device, speed, `on` (logins allowed) or `off` (`getty` only watches for a modem and never prompts: for a line that is only ever a modem). No file: `9600 on`. It is read by `getty`, not `init`: `init` is resident for the whole session and stays as small as it is; `getty` exits into `login`.

Why this file and not `/etc/inittab`: Breadbin has one serial line and one kind of process on it, so a whole `inittab` parser would cost `init` RAM for nothing. BSD's `/etc/ttys` has the same columns in spirit (device, getty with speed, on/off), shortened.

### `serial`: new, for what Unix has no command for

```
serial            ttyS0: 6551 acia, 9600 baud, modem
serial probe      ask again what is on the line
```

- Shows the interface (`6551 acia` / `up9600 userport` / `none`), the speed, and the line kind.
- `probe` runs the same questions as `getty` (`ESC [ 5 n`, then `AT`) at the current speed and records the answer. For when the modem was swapped for a terminal, or the speed was changed with `stty`. `EBUSY` while another program has the line.

Why a new command: Unix has no notion of "what is at the far end of the line"; that is what `getty`/`modem` configuration files fix statically there. Linux's `setserial` shows the UART but probes only the chip, never the far end, and putting `probe` into `stty` would make `stty` do something no Unix `stty` does. One small command keeps `stty` honest and is easy to find (`help`, README).

The probe code is shared by `getty` and `serial`: it goes in `src/lib`, so the kernel keeps only its boot probe (in `INIT`, freed after boot).

## What changes where

| Place | Change |
|---|---|
| `tty.s` `tty_cmhook` | `and #3` → `and #$7f` (same size) |
| `tty.s` `tty_mode` (under the ROM) | the speed / get / kind operations |
| `tty.s` ACIA | speed into the control register (during a hold: after it) |
| UP9600 driver | latches by speed; first period of 1.5 bits |
| `tty.s` boot probe | silence and windows in byte times |
| `src/lib` | `line_probe`: the questions, shared |
| `src/bin` | new `stty`, `getty`, `serial`; `init` spawns `getty` |
| `rootfs/etc/ttys` | default `ttyS0 9600 on` |
| `docs/programming.md` | `SYS_CONMODE` operations |
| `docs/terminal.md`, README, `/etc/help` | the commands, `/etc/ttys` |

## Tests

- `stty` sets and shows each speed; VICE's ACIA paces bytes by its control register, so a test peer at the same speed sees clean text, one at another speed doesn't.
- Late terminal: the test peer connects after boot, sends CR, gets `login:`; before that, nothing was sent.
- Late modem: a fake modem peer that sends `\r\nREADY\r\n` after boot and answers `AT` with `OK`: no login prompt is ever sent; `tty_on` bit 6 comes on; `fetch` then dials.
- Echo loop: a peer that echoes everything never gets a login prompt.
- `/etc/ttys` with `off`: nothing is ever sent but `AT`.
- The same tests on the UP9600 build once its driver exists.

## Open questions

- Turbo232: same control register values as a SwiftLink at 300–9600?
- VICE UP9600 emulation: does it follow the programmed latches, or only `-rsuserbaud`?
- Dial-in logins through a modem (`RING`, `ATA`, `CONNECT` → login), later.
- Should `getty` hang up a modem that keeps sending (a call left open) before treating the line as quiet?
