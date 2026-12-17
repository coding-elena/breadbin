# Serial terminal: design

How `/dev/ttyS0` works inside. [terminal.md](terminal.md) is the user's guide. The code is `src/kernel/tty.s`, plus one `jsr` hook in each kernel routine it extends.

## The constraint: memory

Kernel RAM (`$8500-$CEFF`) has about 34 free bytes, and kernel zero page none: version 0.7 gave the space back to programs (125 pages). So the serial line lives almost entirely elsewhere, and touches the existing code only through 3-byte `jsr` hooks.

| Where | Size | What |
|---|---|---|
| Kernel RAM | 33 bytes | 12 `jsr` hooks (one replaces an instruction of the same size), nothing else |
| `LOWDATA`: `$02A7-$02FF` (unused by the KERNAL) | ≤ 89 bytes | variables, `tty_of`, `tty_irqhook`, `tty_athook`, `tty_rdhook` |
| `LOWCODE`: `$0334-$03FF` (the cassette buffer; Breadbin never uses tape) | ≤ 204 bytes | the other hooks |
| `JTCODE`: the end of the `$CF00` jump table page | ≤ 88 bytes (84 used) | `tcall`, `tty_hold`, `tty_read`/`tty_write` |
| `HICODE` / `TTYBSS` (under the KERNAL ROM) | ~1.3 KB + 228 bytes | the driver, the send ring, the line discipline, the ANSI translation |
| `RXRING` (`$FE00`–`$FEFF`, under the KERNAL ROM) | 256 bytes | the receive ring, page-aligned |

`LOWCODE` and `LOWDATA` are copied down by `tty_boot` before kmain sets the NMI vector. `JTCODE` is copied up with the jump table page. `HICODE` is copied with the swap code.

The hooks don't change what the code around them does when there is no card:

| Hook | In | Replaces / adds |
|---|---|---|
| `tty_nmihook` | `main.s` `nmi_handler` | first: the ACIA, else RESTORE as before |
| `tty_irqhook` | `proc.s` IRQ | every jiffy: `tty_tick` |
| `tty_sigchk` | `proc.s` `sigint_fg` loop | **replaces** its `lda p_state,x` (same size) |
| `tty_chrhook` | `file.s` open of a device | `/dev/ttyS0`, `/dev/tty` |
| `tty_athook` | `file.s` `sys_isatty` | serial line is a terminal; X = which |
| `tty_rdhook`, `tty_wrhook` | `file.s` `sys_read`, `sys_write` | `FT_TTY` |
| `tty_cmhook` | `con.s` `sys_conmode` | stdin (or, with A bit 7, fd X) on the serial line: its mode |
| `tty_hold` ×4 | `iec.s` `ie_cmd`, `ie_send`, `iecin`; `blk.s` `fr_recv` | pause the line for the disk |

## Calling code under the ROM: `tcall`

`tcall` takes A/X = the routine and Y = its argument. It runs the routine with interrupts off and the ROM switched out (`MAP_RAM`), and returns its A with Z/N set.

Code there may call kernel code that doesn't use the KERNAL (`wakeup`, `sigint_fg`), and the low hooks. It must never sleep. So `tty_read`/`tty_write` stay in `JTCODE`: they call `tty_rw` for one pass, and if it returns 0 they `block_on CH_TTY` and try again. Their state (`sb4`, `sb5`, `s0`, `s1`) is saved per process.

A read of a file opened with `O_NONBLOCK` doesn't wait: where `tty_rd` would return 0, it looks at the open file's `f_flags` (entry `sb6`, set by `sys_read`) and returns `$FF` instead, and `tty_read` turns that into `EAGAIN`. Writes always wait.

## Which terminal a process is on: `tty_of`

There is no per-process table: there's no RAM for one.

`tty_of` (X = slot) looks at the process's standard input:
- the serial line means terminal 1
- the console means terminal 0
- anything else (a pipe, a file, closed): it asks the parent, up to `init`, whose parent is `$FF` and means the console

So everything started from the remote shell, pipelines and `&` jobs included, belongs to terminal 1.

**Only live processes are ever followed.** `proc_exit` gives orphans `init` as their parent, so a live process's chain always ends. A free slot's parent number is stale, and two stale slots can point at each other, so callers check `p_state` first.

`tty_of` keeps X on the stack, not in a variable: the NMI (RESTORE) may call it while another call is running.

## Signals

`sigint_fg`, `sigtstp_fg` and `sigkill_fg` act on the terminal in `fg_tty`:
- 0 normally: RUN/STOP, CTRL-Z on the C64, RESTORE.
- `tty_tick` sets it to 1 around the calls for CTRL-C and CTRL-Z typed on the serial line, then back to 0.

`tty_sigchk`, in place of the loop's `lda p_state,x`, makes a process of the other terminal look free, so it is passed over.

RESTORE while a serial-line process is the one running doesn't kill that process. It is deferred to the IRQ like RESTORE in the kernel, and the IRQ only kills console processes.

CTRL-C and CTRL-Z never reach the receive ring: `tty_nmi` turns them into flags, so they work even when nothing reads. In raw mode CTRL-Z is an ordinary key, as on the console.

## Interrupts

The SwiftLink pulls NMI. `tty_nmihook` reads the ACIA status, which releases the chip's line:

- **Bit 7 set:** `tty_nmi` runs under the ROM and serves the chip until bit 7 reads clear. The NMI input reacts to an edge, so leaving an interrupt pending would block every later NMI, RESTORE included. `tty_nmihook` then returns from the NMI itself.
- **An NMI inside `tty_nmi`:** the chip can pull the line again as soon as its status has been read, and a 6502 can't mask an NMI. Two passes serving the chip at once would each send a byte (VICE: "data register written although data has not been sent yet"; one byte lost, one maybe sent twice). So only one pass serves it (`t_busy`): a nested NMI only sets `t_again`, and the pass reads the status again and serves once more, also when the note comes just as it ends. Each pass starts from a fresh status read.
- **Bit 7 clear while a disk hold is on:** a late ACIA NMI (the hold just turned its interrupt off), so it is ignored.
- **Bit 7 clear while a pass is serving the chip (`t_busy`):** also a late ACIA NMI, so it is ignored. A byte that comes in just as the pass reads the status pulls the line, so the NMI is taken, but that read has already cleared bit 7: the nested NMI finds it clear. Taken for RESTORE, it killed whichever console program was running (`screen` drawing a BBS, exit code 137). The pass sees the byte itself at its next status read. A real RESTORE pressed in that moment is lost.
- **Otherwise:** RESTORE, handled by the original code.

An NMI can interrupt the IRQ in the middle of `wakeup`. So `tty_nmi` only raises flags (`tf_wake`, `tf_int`, `tf_stp`, `tf_hup`), and `tty_tick`, from the IRQ, acts on them.

Two rings, each with one producer and one consumer: the receive ring holds 256 bytes (about 0.27 s at 9600 baud, for a reader that is busy drawing), the send ring 128:

| Ring | Filled by | Emptied by |
|---|---|---|
| receive | `tty_nmi` (`rx_head`) | `tty_rw` (`rx_tail`) |
| send | `tty_rw` (`tx_head`) | `tty_nmi` (`tx_tail`) |

The transmit interrupt is on only while there is something to send.

**RTS flow control.** When the receive ring holds 200 bytes (`RXSTOP`), `tty_nmi` turns RTS off (command register `$01`, `t_thr` = 1) and the other side stops sending. When a reader has taken it down below 50 (`RXGO`), `rx_get` turns RTS on again. The 56 bytes left are for what is already on its way. Under VICE this works with any peer, a BBS reached over telnet too: while RTS is off VICE doesn't read its TCP line, so the bytes wait there and TCP holds the sender back; none is lost. A real modem needs its RTS/CTS flow control on (Zimodem: `ATF0` or `AT&K3`); without it, bytes past the end of the ring are still lost. The 6551 has no setting with RTS off and the transmit interrupt on: meanwhile `tty_tick` sends, a byte a jiffy, by calling `tty_nmi`, which sends when the chip is ready. `t_cmd` gives the command register for the state of things (RTS off, sending, idle); every place that writes it uses that, so the end of a disk hold or a new write doesn't turn RTS back on too early. A hangup empties the ring and turns RTS on. This is how CCGMS's SwiftLink driver works too (stop at 200, go below 50).

**Why the receive ring is 256 bytes.** Before RTS flow control nothing stopped the far end when the ring was full, and a modem without flow control still doesn't: a byte that comes in while the ring is full is lost. So the ring must hold everything that arrives while its reader is busy. At 9600 baud that is about 1 byte a millisecond. With 128 bytes (0.13 s) it was not enough: `screen -p` (PETSCII is `telnet -p` now) lost bytes, and rows of the pictures ran together. Each picture starts with up to four clears (`$93`), and the KERNAL takes ~57 ms for each, ~230 ms in all: ~220 bytes came in meanwhile. `screen` now clears the screen itself (~12 ms, `pclear` in `screen.s`). The 256-byte ring (0.27 s) leaves room for other slow work. It was still not enough: 25 CRs at the bottom row and then a picture sent without line ends, so the KERNAL scrolls (~30 ms a row) on every CR and on every second wrap; that is what RTS flow control is for. It costs no pool pages: it lives under the KERNAL ROM. 256 is also the most that 8-bit `rx_head`/`rx_tail` can index without more code in the NMI.

## Disk transfers: holds

The fast read (`fr_recv`) and the serial bus code are timed to the cycle; an NMI inside them corrupts a transfer or misses a clock edge.

- Before each step, they call `tty_hold`. It sets `hold_cnt = 3` and command `$03`: receive interrupt off and RTS off, so the other side should stop. The chip keeps one received byte.
- `tty_tick` turns the chip back on 3 quiet jiffies after the last step, then calls `tty_nmi` at once. A byte that came during the hold is waiting in the chip, and turning the receive interrupt back on raises no interrupt for it: left there, the next byte overran it and it was lost (lmb without an REU lost the first letter of a link's text after writing the link to `/tmp` on disk).
- While `hold_cnt` is set, nothing else writes the command register.

A far end without RTS/CTS (VICE's TCP line) can lose bytes sent during disk work.

## Line discipline

**Cooked:**

| Typed | Effect |
|---|---|
| CR, LF, or CR LF | ends the line |
| BS or DEL | erases (echo `\b \b`) |
| CTRL-U | drops the line |
| CTRL-D on an empty line | end of file |

Lines are 79 characters at most. Echo needs room in the send ring; when there is none, the reader waits.

**Raw** (`conmode` with stdin on the serial line): one key per read, no echo.

**Binary** (`conmode` 2, for a terminal program such as `screen`): `t_raw` = 2. The NMI queues every byte, CTRL-C and CTRL-Z too; a read skips `in_map` and returns all that is in the receive ring (up to 255 bytes; it waits for the first); a write puts the bytes in the send ring as they are, with no `out_byte` translation. Like raw mode it belongs to the process that set it, and while it is set only that process reads the line: `tty_rd` makes any other reader wait as if nothing had come. So `screen` on a line with a login (a terminal, not a modem) gets everything that comes in, and the login, which would otherwise take bytes from the same ring one read at a time and answer each with a new `login:`, sleeps until `screen` has gone and the line is cooked again (`raw_alive`). Bytes that came while `screen` ran are not replayed to it. While its owner lives, nobody else can change the mode: `tty_mode` returns `EBUSY` (so `ipaddr` can't take the line from `screen`).

`conmode` normally acts on the terminal of stdin. With bit 7 of A set it acts on that of the descriptor in X, as `ioctl` does on Unix: a program opens `/dev/ttyS0` and sets that line to binary without making it its stdin (`ipaddr`). Programs that pass only a mode (bit 7 clear) behave as before, whatever is in X.

| Typed | Key |
|---|---|
| CR / LF | `K_RET` |
| DEL | `K_DEL` |
| `ESC [ A-D` | `K_UP`, `K_DOWN`, `K_RIGHT`, `K_LEFT` |
| other `ESC [` sequences | dropped |

Raw mode belongs to the process that set it. When that process is gone (`raw_alive`, checked on every read), the line is cooked again. This replaces a hook in `con_release`.

## Output translation

| Program writes | Sent |
|---|---|
| LF | CR LF |
| 8 | `\b \b` |
| 12 | `ESC[H ESC[2J` |
| `ESC = row col` | `ESC[row+1;col+1H` (clamped to 25×40, like the console) |
| `ESC R` / `r` / `K` | `ESC[7m` / `ESC[m` / `ESC[K` |
| `ESC C fg bg border` | dropped |

One input byte can become up to 8 output bytes (`ESC [ 2 5 ; 4 0 H`), so `tx_room` keeps 8 bytes free.

## Full-screen programs

`edit` and `htop` refuse to run on the serial line: when `isatty(0)` says terminal 1, they print `needs the console` and exit 1. They rely on the C64 keyboard (F-keys, HOME, `htop` peeks at the KERNAL keyboard buffer) and on the 40×25 screen, none of which the far end is guaranteed to have.

## Devices

- **`/dev/ttyS0`:** major 2. `ENODEV` without the cartridge.
- **`/dev/tty`:** major 3, the opener's own terminal. On the console it opens as `/dev/console`.

`mkimage.py` makes both: `--dev ttyS0:2 --dev tty:3`.

## Finding the cartridge

`tty_init` runs after `blk_init`, and not with GeoRAM, whose window is at `$DE00` too. It:
1. writes the control and command registers and reads them back;
2. does a programmed reset (a write to the status register), which clears command bits 0-4.

Plain RAM, or nothing at all, can't do both.

DTR stays off until the card is confirmed, because VICE opens and closes its TCP line with DTR. Then `modem_probe` raises it (the 6551 doesn't receive with DTR off) for the modem probe below, and the final command write leaves it on.

### Finding a modem or a terminal

Right after the card is confirmed, `tty_init` calls `modem_probe` (INIT segment, polled, receive IRQ off). It asks these questions in turn:
1. **Is anything there?** It raises DTR (command `$0B`) and waits up to ~50 ms (16 x 256 polls) for DSR (status bit 6 clear). With nothing at the far end DSR stays off (VICE with no listener on its TCP port keeps it off; with a listener it is on), so the probe returns `$80` (plain card) without sending anything.
2. **An ANSI terminal?** It drops a stale byte, sends `ESC [ 5 n` (VT100 device status report) and polls about 0.4 s for `0` followed by `n`, the end of the answer `ESC [ 0 n`. xterm, Windows Terminal and PuTTY answer it (behind socat too: socat passes it on to the terminal it runs in). Then it returns `$A0`, and `AT` is never sent, so it doesn't appear on the terminal's screen.
3. **A Hayes modem?** It sends CR `AT` CR and polls about 0.4 s for `O` followed by `K` (a bare `OK`, or one after the echoed `AT`). The first CR ends the line a modem got from step 2: tcpser echoes `ESC [ 5 n` (not `0n`, so step 2 doesn't take it for a terminal), and the CR makes it answer that line with `ERROR` (no `O` followed by `K`) before the `AT`. Then it returns `$C0`.
4. **Which modem?** A modem is also sent `ATI`. The one in an Ultimate 64 or Ultimate-II answers `ULTIMATE-II MODEM EMULATION LAYER`, and the probe returns `$C8`. Any other answer, or none within the window, leaves `$C0`.

Every wait is bounded: each byte sent gets ~50 ms for TDRE (if the 6551 never takes a byte the probe returns `$80` instead of hanging the boot), and each reply window counts its polls whether or not bytes come, so a line that keeps sending can't hold up the boot either. ENQ (`$05`) was tried as the terminal question and dropped: most terminals have an empty answerback (xterm, Windows Terminal), and socat answers nothing itself.

What the probe sees on each kind of line:

| Line | DSR (status bit 6) | `ESC [ 5 n` sent | `AT` sent | `tty_on` | Login on `/dev/ttyS0` |
|---|---|---|---|---|---|
| Nothing listening (VICE, no TCP listener) | 1, off | no | no | `$80` | yes |
| Silent listener (socat in a pipe, no terminal) | 0, on | yes | yes | `$80` | yes |
| ANSI terminal (socat in a terminal, PuTTY) | 0, on | yes | no | `$A0` | yes |
| Modem answering `OK` (tcpser) | 0, on | yes | yes | `$C0` | no |

Checked in VICE with `tests.test_features.SerialNoPeer` and `LineProbe` (peers that answer at once), and by hand at normal speed: socat running in a terminal gave `$A0`, with only `breadbin login:` on its screen; tcpser (`-v`, raw TCP as in [terminal.md](terminal.md)) gave `$C0`. In the tests' warp mode tcpser answers too late for the 0.4 s window and the line gets `$80`. DCD (status bit 5) can't tell the lines apart: VICE shows it on both with and without a listener.

`tty_init` stores the result in `tty_on`: **bit 7** is "a card was found", **bit 6** is "a Hayes-style modem (tcpser, a WiFi modem) answered", **bit 5** is "an ANSI terminal answered", **bit 3** is "the modem is an Ultimate's" (`fetch` and `lmb` then dial without quotes and refuse https, `ipaddr` asks the Ultimate's command interface). **Bit 2** is set only on the U64 build, by `uci_probe` (`uci_probe.inc`, run just after `tty_init`): "the Ultimate's command interface answered `IDENTIFY` on its network target". `telnet`, `fetch`, `lmb` and `ipaddr` then use it instead of the line (`src/lib/ucinet.s`); bit 2 means nothing to the driver. All the driver's tests are `bit tty_on` / `bpl` / `bmi` (bits 7 and 6), so bit 5 changes nothing for the driver, and bit 6 only stops the login: the line works as before, and other programs can use it (for example to dial). The probe runs before `tty_on` bit 7 is set, so the NMI and IRQ hooks are still inert while it polls.

The probe runs once, at boot. A modem or terminal attached later isn't detected. Boot time: about 50 ms with nothing on the line, up to 0.4 s for a terminal, 0.8 s for a silent listener, 1.3 s for a modem. Its scratch bytes (`mp_b`, `mp_c`, `mp_1`, `mp_2`) are inside the INIT code, so they take no resident RAM; INIT grows by about 160 bytes, which the pool gets back after boot.

`CTL_SPEED = $1C` is 9600 baud on a SwiftLink (double-speed crystal).

## init

`init` opens `/dev/ttyS0` (only with `/etc/passwd`: the line never gets a shell without a password). It runs `login` on it with `SP_IGNINT | SP_ERR`, and starts it again when it exits. If the open fails, it doesn't try again.

**Not on a modem line.** `tty_up` first tests bit 6 of `tty_on` (`$02A7`, LOWDATA, a fixed address): when a modem was detected it returns at once, so no login is started and the line isn't even opened. A modem line is for dialling out or for a program of its own, not for a login nobody is attached to.

## Not done / not verified

- The line probe is tested against tcpser and a terminal behind socat in VICE, not against a real modem or a real serial cable, and the 0.4 s windows may be short for a slow one. A modem that keeps DSR off isn't detected, and neither is tcpser when VICE uses its IP232 protocol (`-rsdev1ip232`): VICE then keeps DSR off.
- DCD-based hangup is written but not tested. VICE's C64/C128 ACIA doesn't drop DCD when the call ends: with IP232 it keeps DCD on and shows the carrier on DSR (bit 6: status `$10` in a call, `$50` after), so on such a line `t_darm` never fires. lmb picks DCD or DSR at each call instead (see [lmb.md](lmb.md)).
- Open ROMs (MEGA65): not checked whether they leave `$02A7-$02FF` and the cassette buffer alone.
- Multi-user safety: c64fs has no owners or permissions.