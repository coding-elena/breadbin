# Three serial builds: implementation plan

**Superseded in part (2026-12-17):** the UCI build below is replaced by [2026-12-17-u64-uci.md](2026-12-17-u64-uci.md): the ACIA kernel with a UCI check at boot, and `ipaddr`, `telnet`, `fetch`, `lmb` built to use UCI only; no modem in the kernel. Phase 1 (splitting `tty.s`) still stands on its own.

**Goal:** three Breadbin disks, one for each way of reaching the outside world. The programs and the root file system are the same on all three; only the kernel's line driver differs.

| Build | `make` | Disk | Hardware | Remote |
|---|---|---|---|---|
| **ACIA** (default) | `make` | `breadbin.d64` | SwiftLink or Turbo232 (6551 at `$DE00`); in VICE, the ACIA cartridge | a Hayes modem (tcpser, wifitcpser, Zimodem, the Ultimate's modem emulation), or a terminal on socat |
| **UP9600** | `make up9600` | `breadbin-up9600.d64` | Dallmann's userport wiring | a WiFi SIXFOUR |
| **UCI** | `make u64` | `breadbin-u64.d64` | an Ultimate 64 or Ultimate-II+ with its command interface on | none: the Ultimate itself opens TCP connections |

**Already done:** the ACIA and UP9600 builds (`-D UP9600`, `build/k-up9600/`, `BB_SERIAL=up9600` in the tests); `uci_ip` (`src/lib/uci.s`), which `ipaddr` uses on the Ultimate's modem; the mini 6502 simulator with a fake command interface (`tools/test_uci.py`).

## What the UCI build is, and isn't

The Ultimate's network target (1541ultimate, `software/io/network/network_target.cc`, target `$03`):

| Command | Bytes | Answer |
|---|---|---|
| GET_IPADDR | `$03 $05 <interface>` | 12 bytes: address, mask, gateway |
| OPEN_TCP | `$03 $07 <port lo> <port hi> <host> 0` | 1 byte: the socket; status `84,UNRESOLVED HOST`, `11,ERROR ON CONNECT: n` |
| READ_SOCKET | `$03 $10 <socket> <len lo> <len hi>` | the data; `$FF $FF` and `02,NO DATA` when nothing waits; `01,CONNECTION CLOSED BY HOST` at the end |
| WRITE_SOCKET | `$03 $11 <socket> <data>` | 2 bytes: how many were sent |
| CLOSE_SOCKET | `$03 $09 <socket>` | |

**No incoming calls.** The target can connect out, but it cannot listen or accept a TCP connection. So the UCI build has no `mgetty` and no remote login. A remote login on an Ultimate keeps using the ACIA build with the Ultimate's modem emulation.

**No waiting.** A command is pushed (`$DF1C = 1`) and its answer is there when the state bits leave "busy". The kernel never has to wait inside a command: it pushes one, and picks the answer up on a later jiffy. Older firmware waits about 40 ms inside an empty READ before answering (the firmware's `doc/uci_network_target_read.md`). With the command pushed and collected later, that costs nothing.

**Why have it, when the ACIA build already runs on an Ultimate:** no ACIA emulation to turn on in the Ultimate's menu, and no 9600-baud ceiling, so pages load several times faster. Not `https://`: no Ultimate firmware does TLS (see phase 4), so https stays with `lmb -p` and a proxy.

**The design choice: a modem in the kernel.** In the UCI build `/dev/ttyS0` is a modem that the kernel plays: it takes AT commands and turns `ATDT host:port` into OPEN_TCP. So `screen`, `fetch`, `lmb`, `ipaddr` and their tests stay as they are. The alternative, socket system calls (`connect`, `read`, `write`) used by the programs directly, is cleaner but means a second network path in every program, and `screen` would need a `telnet` beside it. It is set aside.

## Rules for every task

- **The ACIA and UP9600 builds don't change behaviour.** After each kernel task, the serial test classes on both images, as for UP9600.
- **No kernel RAM** (`$8500-$CEFF`) beyond what an `.ifdef` replaces. The UCI driver goes under the ROM (`HICODE`/`TTYBSS`: the UP9600 build leaves about 1.2 KB of the `$EC00-$FDFF` area free, the ACIA build about 2.2 KB), and the ACIA NMI code it replaces frees more.
- **VICE has no command interface.** The driver is tested in `tools/test_uci.py`'s simulator against a fake network target backed by real host sockets, and on real hardware. The tests say which.
- One commit per task, on a branch `feat/uci`.

## Phase 1: one tty, three line drivers (no behaviour change)

`tty.s` is 2271 lines with about 40 `.ifdef UP9600` blocks. A third build would make it unreadable.

- **1.1** Split it: `tty.s` keeps what every line shares (rings, cooked mode, the terminal translation, signals, `SYS_CONMODE`); `tty_acia.s` and `tty_up9600.s` hold the hardware (init, NMI, send, RTS, hold for the disk, speed). The Makefile picks one per build. The `hw_*` routines the UP9600 plan introduced become the interface between them.
- **1.2** Build both, compare `build/kernel*.map`: the same sizes, give or take the moved code. Run the full serial test classes on both builds.
- **1.3** `make u64`: a `-D UCI` kernel with a `tty_uci.s` whose routines do nothing yet, the disk `breadbin-u64.d64`, and `BB_SERIAL=uci` in the tests, which skips every serial class.

## Phase 2: the UCI line driver

`tty_uci.s`, a state machine with one command in flight:

- **2.1 Boot:** `$DF1D` reads `$C9` or `$49`: the command interface is there. Then `tty_on` = card + modem + a new bit for UCI, and NETWORK IDENTIFY (`$03 $01`) to check the network target answers. Without it: no line, as when the ACIA build finds no card.
- **2.2 Each jiffy (`tty_tick`):** if a command is in flight and its answer is ready, take it (READ: data into the receive ring; WRITE: drop what was sent from the send ring). Then push the next: a WRITE if the send ring has bytes, else a READ for at most the free room of the receive ring (none while it is full: that is the flow control), else nothing.
- **2.3 Command mode:** while there is no call, what the programs write is parsed as AT commands and answered as wifitcpser's `generic` does, so it's a classic Hayes modem: echo (`ATE`), `OK`, `ERROR`, `ATZ`, `ATH`, `ATI`, `ATI2` (the address, from GET_IPADDR: `ipaddr` works unchanged and no longer drives UCI itself, so no two users of the interface collide), `ATDT host:port` with or without Zimodem's quotes, `CONNECT 9600` / `NO ANSWER`. `ATDS` (TLS) answers `NO CARRIER` until phase 4.
- **2.4 In a call:** `+++` with the guard times, then command mode with the call held; `ATO` back; `ATH` closes the socket. The far end closing it (`01,CONNECTION CLOSED BY HOST`) gives `NO CARRIER`, as a modem does. `TTY_ST` shows the carrier on DCD, so `screen` and `lmb` see the call end without looking for the text.
- **2.5 Aborts:** an OPEN that takes longer than 30 s (DNS, a host that never answers) is aborted (`$DF1C = 4`) and answers `NO ANSWER`.
- **2.6 Telnet:** the Ultimate passes the bytes as they are, like a SIXFOUR. The `up_iac` filter of the UP9600 build answers the far end's telnet options here too.
- **Tests:** the state machine in the simulator against a fake target that keeps real host sockets: dial a local echo server and a local web server, `+++ATH`, the far end closing, a host that doesn't resolve, a full receive ring, an abort. Then on an Ultimate: `screen` to a BBS, `fetch`, `lmb`, `ipaddr`.

## Phase 3: the programs and the docs

- **3.1** `fastfetch`: `Serial: Ultimate` (fits in its 19 columns).
- **3.2** `fetch`, `lmb`: on the UCI line they dial as on the ACIA (quotes accepted), `https://` → `https needs a TLS modem (or -p)` until phase 4; `lmb -p` works unchanged.
- **3.3** `screen`: nothing changes; the help says which commands the kernel's modem knows.
- **3.4** Docs: the build table above in the README ("which disk do I need?"), `docs/terminal.md`, a `docs/design-uci-line.md` with the state machine and the firmware's quirks, `fastfetch`'s serial line in `design-userport.md`.

## Phase 4: https: not possible through the Ultimate (checked 2026-12-17)

The firmware's HTTP target ("ULTIMATE HTTP TARGET V1.0", `software/io/command_interface/http_target.cc`, added in #694) is in v3.15 (2026-09) and v3.16 (2026-12-16, with later fixes). It accepts `https://` addresses, but that only picks port 443: its request (`software/network/http_request.cc`, `connect_to_server`) is a plain TCP connection, and the firmware has no TLS library at all. So no firmware fetches an https page, and the network target's sockets are plain TCP too. https on an Ultimate stays with `lmb -p` and a proxy that does the TLS.

## Order

Phase 1 first: it touches both existing builds, so it lands alone with both test sets green. Phases 2 and 3 follow; 3.1 and 3.4 can run beside 2. There is no phase 4 work.

## Risks

- **No emulator.** Everything in phase 2 is checked in the simulator and on real hardware only. Whoever owns an Ultimate 64 runs the hardware checks of each task.
- **Firmware differences.** The 40 ms READ, and commands that older firmware lacks. The driver must only ever use commands IDENTIFY says are there.
- **The command interface is shared.** Another program that drives `$DF1C` directly while the kernel has a command in flight would break both. The UCI build's `ipaddr` asks the kernel (`ATI2`), and nothing else in Breadbin uses UCI.
- **Throughput.** A jiffy poll with one READ of up to the ring's free room is about 12-15 KB/s at most with a 256-byte ring. Enough for text; check `lmb` on large pages.
