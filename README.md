# Breadbin

A small Unix-like operating system for the Commodore 64 — the "breadbin".

By kpatronas@gmail.com.

It is a real kernel, not a shell that prints canned output:

- **Preemptive multitasking.** A timer interrupt drives a round-robin scheduler, so `cmd &` keeps running in the background while you type. Up to 12 processes.
- **Real programs.** `ls`, `cat`, `grep` and the rest are separate relocatable executables in `/bin`. The shell asks the kernel to `spawn` them and `wait`s for them.
- **Pipes and redirection.** `cat readme | grep unix | wc`, plus `>`, `>>` and `<`. A pipe is a kernel buffer: readers block when it is empty, writers block when it is full, and writing to a closed pipe raises `SIGPIPE`.
- **A Unix filesystem on the 1541.** c64fs has inodes, real directories (`mkdir`, `cd`, `..`), files up to 35 KB, modification times (`ls -l`, `stat`, `touch`), and `/dev/console` and `/dev/null` device nodes.
- **Signals and job control.** RUN/STOP sends `SIGINT` to the foreground job and CTRL-Z stops it; `fg` and `bg` bring it back, `jobs` and `ps` show it as stopped. `kill` sends any signal.
- **REU and GeoRAM support.** If a RAM Expansion Unit (or, without one, a GeoRAM) is present, it is detected at boot, formatted, and mounted at `/tmp` as a fast RAM disk. With an REU, 32 KB of it is also swap space: when programs need more memory than the C64 has, the ones that aren't running wait in the REU. Neither is required.
- **More drives.** `mount 9 /mnt` attaches drive 9, 10 or 11, a 1541 or a 1581. A Breadbin disk shows up with its directories. A normal C64 disk shows up as one flat directory that you can read, write (`cp`), `rm` and `mv`; the writes go through the drive's own DOS, so other C64 software can read the results.
- **Users and screen.** There's a `login` with passwords (`passwd`, `whoami`), a full-screen editor (`edit`), colour `theme`s, shell wildcards (`*.bas`) and `jobs`.
- **Stock hardware.** It runs on a stock C64 with a 1541, and the same disk boots with or without an REU. A C128 in C64 mode works too, with a 1541 or 1571. The clock (`date`) runs from the timer interrupt, so it keeps time even on C64s powered from a DC supply, whose TOD clock input is dead. The C64 has no battery clock: set it with `date 2026-11-02 14:30`. Until then it starts from the newest time saved on the boot disk, so it never goes backwards.
- **BASIC and an assembler.** Both run *on* the C64: `basic` is an integer BASIC, and `as` is a 6502 assembler that produces new Breadbin commands.

## Building

### What you need

| Tool | Used for | Tested with |
|------|----------|-------------|
| [cc65](https://cc65.github.io/) (`ca65`, `ld65`, `ar65`) | assembling and linking the kernel and programs | 2.19 |
| Python 3 (standard library only) | the disk image builder and relocation tool | 3.15 (3.8 or newer should work) |
| GNU make | the build | 3.81 |
| [VICE](https://vice-emu.sourceforge.io/) (`x64sc`, `c1541`) | running it and the automated tests | 3.10 |

VICE is only needed to run Breadbin and its tests. Building the disk image needs just cc65, Python and make.

Install them:

```sh
# macOS (Homebrew)
brew install cc65 vice python3

# Debian / Ubuntu
sudo apt install cc65 vice python3 make
#   (Debian's VICE package ships without the C64 ROMs; see the VICE docs
#    for where to put them, or use the free MEGA65 Open ROMs, which
#    Breadbin also runs on)

# Windows: use WSL with the Debian/Ubuntu commands above, or install the
# cc65 and VICE Windows builds and run make from MSYS2.
```

### Build

```sh
git clone https://github.com/kpatr1981/breadbin.git
cd breadbin
make
```

This assembles the kernel and every program in `src/bin/`, and packs them with the files from `rootfs/` into one disk image:

| Output | What it is |
|--------|------------|
| `build/breadbin.d64` | the bootable disk: put this in drive 8 |
| `build/breadbin.prg` | the kernel alone (the disk's boot file) |
| `build/root/bin/*` | the programs, as relocatable CX executables |

**Which disk do I need?** One build per way of getting online; the rest of the system is the same on all of them:

| Build | Disks | For |
|-------|-------|-----|
| `make` | `build/breadbin.d64`, `.d81` | a SwiftLink or Turbo232 card (or VICE's ACIA) with a Hayes modem: tcpser, wifitcpser, Zimodem, an Ultimate's modem |
| `make up9600` | `build/breadbin-up9600.d64`, `.d81` | a WiFi SIXFOUR card on the userport |
| `make u64` | `build/breadbin-u64.d64`, `.d81` | an Ultimate 64 or Ultimate-II+: `telnet`, `fetch`, `lmb` and `ipaddr` go through the Ultimate's own network (its command interface), no modem needed |

`make clean` removes `build/`. To add a program, drop a new `src/bin/name.s` in and run `make`: it is built automatically and lands in `/bin`.

### Run

```sh
make run        # boots build/breadbin.d64 in VICE
make run-fast   # the same in a few seconds: warp until the login prompt
make run-reu    # same, with a 512 KB REU (/tmp becomes a RAM disk)
x64sc -georam -georamsize 512 -autostart build/breadbin.d64   # or a GeoRAM
x64sc -drive9type 1541 -9 other.d64 -autostart build/breadbin.d64   # with a drive 9
```

Or attach `build/breadbin.d64` to drive 8 yourself and type `LOAD"*",8,1` and then `RUN`.

### Real hardware

Breadbin is tested in VICE, and a contributor runs it on an Ultimate 64 and an Ultimate 64-II with their 1541 emulation ([#4](https://github.com/kpatr1981/breadbin/issues/4)). Other hardware should work the same way, with one requirement: the disk is a hybrid (see [How it works](#how-it-works)), and the kernel reads and writes it as raw sectors with the 1541's `U1`, `U2` and `B-P` commands. So it needs a drive that understands them, either a real one or a full 1541 emulation, and the disk must be writable.

| Setup | Status | How |
|-------|--------|-----|
| Real 1541 or 1571 | should work | Write the image to a floppy: from a PC with a ZoomFloppy or XUM1541 and OpenCBM (`d64copy build/breadbin.d64 8`), or on the C64 with a copier such as DraCopy. |
| Ultimate 64, 1541 Ultimate-II+ | works (Ultimate 64 and 64-II) | Mount `breadbin.d64` on drive 8. Its REU (512 KB or more) gives you `/tmp`. Writes go into the mounted image: save it back, or turn on write-back, to keep them. Its modem works with `screen`, `fetch` and `lmb` (no https); for `ipaddr`, turn on its command interface. The U64 disk (`make u64`) uses that interface for the network instead of the modem. These parts are tested in an emulator only. |
| Pi1541 | should work | It emulates the 1541's hardware, so it behaves like a real drive. |
| SD2IEC | untested | Mount the image (`CD:breadbin.d64`). It depends on the firmware handling the block commands on `.d64` images. |
| Kung Fu Flash | needs a drive 8 | It can start the boot program, and it is out of the way once Breadbin runs ([#15](https://github.com/kpatr1981/breadbin/issues/15)). But everything else is on `breadbin.d64`, which must be on drive 8 (a 1541, Pi1541 or SD2IEC); without it the kernel stops with `no breadbin disk`. |
| EasyFlash, Action Replay, Final Cartridge | won't work | Their ROM stays on, where the kernel lives (see below). |

Then type `LOAD"*",8,1` and `RUN`, as in VICE.

Things to know:

- **No cartridges that stay on.** The kernel runs at `$8500–$CFFF`, over the area where a cartridge maps its ROM, so Action Replay, Final Cartridge, EasyFlash and the like must be removed or switched off. A cartridge that only starts the program and then gets out of the way, as Kung Fu Flash does, is fine. An REU or a GeoRAM is fine: they only use the I/O area.
- **Disk access is slowish.** Breadbin has its own serial bus driver, and it loads a small routine into the 1541 that sends sectors about twice as fast as the standard protocol (the disk's rotation is the limit after that). Loading a command from a floppy still takes a second or two, and the system pauses while the drive works. A drive that can't run 1541 code (SD2IEC) gets the standard protocol. JiffyDOS doesn't help, but it doesn't get in the way either. With an REU of 256 KB or more, every block read from drive 8 is kept in the REU, so the second load of a command is instant.
- **A drive that stops answering** gives an `i/o error` after about 20 seconds; the C64 doesn't freeze. A drive that was reset, or switched off and on, is opened again on its next use, without a reboot.
- **Handled:** PAL and NTSC, C64s on DC power supplies (the clock runs from the timer, not the TOD input), and a C128 in C64 mode with a 1541 or 1571.
- **1581 drives** work too: `build/breadbin.d81` boots from a 1581 (or an Ultimate with a .d81 mounted) and has 3200 blocks, and a 1581 in drive 9–11 takes Breadbin disks, normal 1581 disks and `format`. The fast disk routine is 1541 code, so a 1581 uses the standard protocol, and drive 8's REU copy is sized for a 1541. So with an REU, a system booted from a 1541 is quicker, with the 1581 in drive 9 for space (`mount 9 /mnt`): writing a small file took 13 s booted from a 1541 with an REU, against about 31 s booted from a 1581 on an Ultimate 64, and 30 s on a 1541 without an REU ([#4](https://github.com/kpatr1981/breadbin/issues/4)). Tested in VICE and on an Ultimate 64.
- **Not supported:** 40-track 1541 disks.

If you try it on real hardware, a report helps either way, and for a crash a photo of the screen (especially a `kernel panic:` line).

## Try it

Things to type at the `/ $` prompt:

```
ls /bin
cat /home/user/readme | grep unix | wc
mkdir /home/src ; cd /home/src ; echo hi > f ; ls -l
count > /dev/null &
ps
kill 5                      (use the pid that ps shows)
count                       (then CTRL-Z: it stops)
jobs ; bg ; fg              (resume it; RUN/STOP ends it)
basic /home/user/hello.bas
as /home/user/hello.s /home/user/hello ; /home/user/hello
df ; free
edit /home/notes            (^O saves, ^X quits)
mount 9 /mnt ; ls /mnt      (needs a disk in drive 9)
format 9 c64fs             (or: format 9 cbm name - erases drive 9)
theme c64
```

At the `login:` prompt, type `root` or `user`; neither has a password until you set one with `passwd`. On a modem line, which anyone who can call reaches, only accounts with a password can log in.

**A second user over a serial line.** With a SwiftLink or Turbo232 cartridge, `init` also runs a `login` on `/dev/ttyS0` (9600 baud, 8N1), and someone at a PC terminal can work alongside the person at the C64. In VICE the line is a TCP connection: start `socat -,raw,echo=0 tcp-listen:25232`, then `make run-tty`. Files have no owners yet, so every user can change every file. The two users can chat with `talk`: one types `talk`, the other answers with `talk`, and each line goes straight to the other screen until either side presses CTRL-D. [docs/terminal.md](docs/terminal.md) has the details.

`who` lists who is logged in, and `mail user` leaves a message that `mail` reads later (p prints it, d deletes it, q quits; `mail -a` shows the read ones again). Messages live in `/tmp/mail`, so they last until the next boot. `fastfetch` shows the machine (a C128 in C64 mode too), PAL or NTSC, uptime, memory, theme and serial card at a glance.

**Games.** `chess` plays against the computer: type moves as `e2e4`, `a` to let the computer make the move, `s` and `l` to save and load (`/tmp/chess.sav`), `q` to quit. `tetris`: `a`/`d` or the cursor keys move, `w` rotates, `s` steps down, space drops, `q` quits.

On a C64 keyboard, `|` is **SHIFT + `-`**, and RUN/STOP interrupts the running command. In VICE that key combination only holds with the *positional* keyboard mapping; with the *symbolic* mapping (the default on most builds) press your keyboard's own `|` key, and `_` for an underscore.

## Network, BBS and Internet

**A WiFi modem on the userport.** `make up9600` builds the same system for a WiFi SIXFOUR card instead of a SwiftLink: the card dials out for `screen`, `fetch` and `lmb`, and whoever connects to it gets `login:` (accounts with a password only). Set the card to 9600 baud first; see [docs/terminal.md](docs/terminal.md). Tested in VICE (`make run-up9600`), not on a real card yet.

**The Ultimate's own network.** `make u64` builds the disk for an Ultimate 64 or Ultimate-II+: `telnet`, `fetch`, `lmb` and `ipaddr` open their TCP connections through the Ultimate's command interface, with no modem and no serial line. Turn the command interface on in the Ultimate's menu; at boot Breadbin says `uci: enabled` (`fastfetch` shows it too). There is no https on it (`lmb -p` and a proxy can do it), and no incoming calls: `screen` and logins on the line still use the Ultimate's modem emulation. See [docs/terminal.md](docs/terminal.md#the-ultimate-64-disk-the-u64-build). Tested with a simulated Ultimate and in VICE (which has no command interface), not on a real Ultimate yet.

**Getting online.** With a SwiftLink or Turbo232 serial card and a Hayes-compatible WiFi modem, Breadbin can reach TCP services through `/dev/ttyS0`. In VICE, [wifitcpser](https://github.com/coding-elena/wifitcpser) emulates the modem on the host computer, using the host's Internet connection. Start it before booting Breadbin:

```sh
python3 wifitcpser.py -v 25232 -s 9600 --ssid free
```

Configure VICE's serial card for IP232 at `127.0.0.1:25232`, at 9600 baud, 8N1. Breadbin checks for a modem at boot. `ipaddr` shows the modem's IP address (on an Ultimate, the Ultimate's own: turn on its command interface). This is modem-based access, not a TCP/IP stack running on the C64. See the wifitcpser README for modem and emulator settings.

**Calling a BBS.** `telnet bbs.example.org 6400` calls a BBS or a telnet host, as on Unix: it dials, answers the telnet options a server sends, and hangs up with CTRL-A k; `telnet -p` is for C64 (PETSCII) BBSes. `screen /dev/ttyS0` is a plain ANSI terminal on the serial line, for a cable or a modem driven by hand (CTRL-A h hangs up). `telnet @20` dials entry 20 of `/etc/phonebook`, which comes with C64 BBSes and old-school hosts such as Telehack and SDF's public access Unix. [docs/terminal.md](docs/terminal.md) has the serial terminal details.

**Browsing the web.** With a modem on the serial line, `fetch example.com/page.html` gets a web page and prints it, headers included. `fetch https://example.com/page.html` works too with a modem that does the encryption (wifitcpser, Zimodem); neither checks that the site is genuine unless wifitcpser runs with `--verify-tls`, so don't send passwords this way. The modem in an Ultimate 64 or Ultimate-II can't encrypt, so there is no https with it. `lmb example.com` is a line mode browser, after CERN's first one: the page as text wrapped at 39 columns, its title in a reverse bar on the top row, each link numbered `[n]`. At its prompt a number follows that link, `B` goes back, `H` home, `L` lists the links, `T` loads the page again, anything else is an address to go to, `Q` quits; RETURN shows the next screenful. A search box (the first text field of a form sent with GET, as on FrogFind) shows as `[_][n]`: following it asks `Search:` and sends the words to the form. Into a pipe or a file (`lmb example.com | more`) it prints the whole page, then its links. Redirects are followed, http to https too. It says it is `LMB/1.0 [Lynx] breadbin`: sites for old computers such as FrogFind look for Lynx to send their plain pages. [docs/lmb.md](docs/lmb.md) has the details.

Try `lmb frogfind.com` or `lmb https://protoweb.org/` for sites suited to old browsers.

**Browsing the old and lost web.** [TimeBackProxy](https://github.com/coding-elena/timebackproxy) retrieves archived websites from the Wayback Machine and OoCities, including sites that no longer exist on the live web. It rewrites links and simplifies HTML for old browsers. Start it on the host, then start wifitcpser with its proxy option instead of the command above:

```sh
python3 timebackproxy.py --source auto --date 1994 --textmode --petscii
python3 wifitcpser.py -v 25232 -s 9600 --ssid free --proxy 127.0.0.1:8888
```

Run the two programs in separate terminals. From Breadbin, type `lmb http://www.yahoo.com/` or `lmb http://www.geocities.com/`. No proxy setting is needed in lmb: wifitcpser routes ordinary HTTP calls through TimeBackProxy. To go without that option, on a real C64 or for `https://` addresses, put the proxy's address in `/etc/proxy` (`echo 192.168.1.10:8888 > /etc/proxy`) and use `lmb -p`. Visit `http://snapshot/1997` to change the requested archive year and return to the last page. Without `-p` use plain HTTP addresses for archived browsing; HTTPS calls bypass the proxy. Not every old page has a surviving capture. [docs/lmb.md](docs/lmb.md) and the TimeBackProxy README have the details.

## Disks

The boot disk is mounted at `/`. More drives work too: put a disk in drive 9, 10 or 11 and `mount 9 /mnt`. A Breadbin disk keeps its directories; a normal C64 disk shows up flat and stays readable by other C64 software. To make a new disk, run `format 9 c64fs mydisk` (with directories) or `format 9 cbm mydisk` (a normal C64 disk). Both erase drive 9 and ask first. `df` shows free space, `fsck` checks a Breadbin disk (`fsck -f` repairs it), `sync` writes changed blocks out now, and `umount /mnt` detaches the disk.

[docs/filesystem.md](docs/filesystem.md) explains it all: the on-disk layout of c64fs (superblock, bitmap, inodes, directories), the REU/GeoRAM RAM disk, how normal C64 disks are handled, what `format` does, and the limits.

## Writing programs

[docs/programming.md](docs/programming.md) is the developer guide: the memory map a program sees, every system call, the user library, building with ca65 or with `as` on the C64, and how to port a Unix tool (with a worked example, [docs/examples/rev.s](docs/examples/rev.s)).

## Commands

`sh` `init` `login` `ls [-l] [-a]` `cat` `echo [-n] [-e]` `grep [-v] [-c]` `wc` `head [-n]` `tail [-n]` `sort [-r]` `tee [-a]` `more` `edit` `touch` `cp` `mv` `rm` `mkdir` `rmdir` `pwd` `stat` `hexdump` `ps` `htop` `kill [-sig]` `sleep` `free` `df` `mount` `umount` `format` `fsck [-f] [dir]` `sync` `uptime` `date [yyyy-mm-dd] [hh:mm[:ss]]` `uname [-a]` `version` `fastfetch` `whoami` `who` `passwd` `talk [user]` `mail [-a] [-c] [user]` `screen /dev/ttyS0` `telnet [-p] host [port]` `stty [-F /dev/ttyS0] [speed|sane]` `ipaddr` `serial [speed N | save]` `mgetty` `fetch address[/page]` `lmb [-p] address[/page]` `theme` `help` `clear` `count` `basic` `as` `chess` `tetris`

`echo -n` leaves out the final newline (each option is a separate argument: `echo -n -e`, not `-ne`). `echo -e` turns `\n` (newline), `\e` (ESC), `\b` (backspace), `\a` (bell: a beep), `\xHH` (a byte in hex, one or two digits) and `\\` (a backslash) into their bytes and prints any other backslash as typed; ESC starts the console sequences listed in [docs/terminal.md](docs/terminal.md), so `echo -e "\eRhi\er"` prints in reverse video. On the C64 keyboard the backslash is the £ key.

Shell built-ins: `cd`, `exit`, `kill`, `jobs`, `fg`, `bg`. CTRL-Z stops the foreground command. Cursor up and down recall earlier lines, and CTRL-I (TAB) completes a command or file name; pressed again, it lists the choices.

## Layout

| Path | What |
|------|------|
| `src/kernel/` | the kernel (ca65): `proc.s` scheduler, IRQ, signals · `jtab.s` syscall table at `$CF00` · `exec.s` loader · `file.s` fds, pipes, file syscalls · `fs.s` c64fs · `blk.s` block cache, 1541 and REU · `iec.s` serial bus driver · `drive.s` the sector-sending code that runs in the 1541 · `cbm.s` CBM DOS disks and mount · `con.s` console · `mem.s` page allocator · `tty.s` the serial terminal |
| `src/bin/` | user programs |
| `src/lib/` | the user library linked into programs |
| `include/breadbin.inc` | the system-call interface for programs |
| `tools/mkimage.py` | builds and inspects disk images (`ls`, `cat` subcommands); `upgrade` converts a disk from 0.4 or earlier |
| `tools/cx.py` | makes relocatable executables |
| `tools/vicetest.py` | drives VICE for the automated tests |
| `tools/ptest.py` | runs the system tests in parallel, one VICE per test class |
| `docs/filesystem.md` | disks, mounting, `format`, and the on-disk layout |
| `docs/programming.md` | writing programs: system calls, the library, building, porting Unix tools |
| `docs/lmb.md` | the line mode browser: usage, features, memory and code |
| `docs/terminal.md` | the serial terminal: a second user on `/dev/ttyS0` ([design](docs/design-tty.md)) |
| `docs/superpowers/` | design spec and implementation plan |

## How it works

- **Memory.** BASIC ROM is banked out. The kernel lives at `$8500–$CEFF` (plus process tables in the RAM under the KERNAL ROM), and programs get 256-byte pages from `$0800–$84FF`. The code that runs only at boot stays where it was loaded, low in that range, and the pool gets its pages once the system is up.
- **Context switch.** Each process has its own zero page `$02–$3F` and its slice of the stack page; both are saved and restored on every switch.
- **Kernel preemption.** The kernel itself is not preemptible, so disk I/O is a critical section. The serial bus driver is not re-entrant.
- **Executables (CX format).** Each program is linked twice, at `$0000` and at `$0100`. The bytes that differ by one are high bytes of addresses, and their offsets become the relocation table. The loader adds the load page to each of them.
- **Disk.** The `.d64` is a hybrid. Its CBM DOS directory holds only the boot file `BREADBIN` (`LOAD"*",8,1` / `RUN`). The rest of the disk is c64fs (Breadbin's filesystem), starting with its superblock at track 19 sector 0. The kernel reads and writes raw sectors with the drive's `U1`/`U2`/`B-P` commands.

## FAQ

**How much memory does it use?** The kernel is about 19 KB of RAM at `$8500–$CFFF`, including its tables, its buffers, the system-call jump table at `$CF00` and the user library that every program shares; the process save areas, names and working directories sit in the RAM under the KERNAL ROM. It has no ROM of its own and calls only a few KERNAL routines, for the keyboard and the screen. That leaves 125 pages (31 KB) at `$0800–$84FF` for programs, and each program gets its own pages. With an REU or a GeoRAM you also get a RAM disk at `/tmp`. With an REU, programs that aren't running (a shell waiting for its command, a background job) are moved there when the pool is full and come back when they run, so together they can use up to 128 pages more than the pool ([docs/design-swap.md](docs/design-swap.md)).

**How can programs run side by side without an MMU?** There is no memory protection and no virtual memory. Every program is relocated when it is loaded (see [How it works](#how-it-works)), so each one runs in its own pages and no two need the same addresses. That is the model of early Unix on machines without an MMU, or of AmigaOS. The cost: a program with a bug can overwrite another program's memory, or the kernel's. The kernel does catch some crashes: a program that hits a `BRK` is killed, and the rest keeps running.

**How does multitasking work on a 6502?** A CIA timer interrupt fires 60 times a second, and every 3 ticks the scheduler switches to the next ready process. The 6502 has a single stack page and a single zero page, so a switch copies the outgoing process's part of both into its save area and copies the next one's back in. A process that waits for a key, a pipe or a child is blocked and gets no CPU time.

**Does it run on a C128?** Yes, in C64 mode, with a 1541 or a 1571. That has been tested in VICE only so far (see [Real hardware](#real-hardware)).

**Are there compilers?** Not on the C64 yet. There is a 6502 assembler (`as`) and an integer BASIC (`basic`) that run on it. On a PC, any 6502 toolchain works; Breadbin itself is built with cc65. [docs/programming.md](docs/programming.md) explains how to write programs.

**Why?** For fun, and to see how much of a real Unix fits in a 64 KB machine from 1982: processes, pipes, signals, job control and a filesystem with directories, on a stock C64 and a 1541.

## Related projects

Breadbin is not the first Unix-like system for 6502 machines. It shares no code with these, and they are worth a look:

- [LUnix / LNG](https://github.com/ytmytm/c64-lng): "LUnix Next Generation", a multitasking Unix-like system for the C64, C128 and other 6502 machines, from the 1990s.
- ACE (Advanced Computing Environment): a Unix-like environment for the C64 and C128.
- GeckOS: a multitasking operating system for 6502 computers, including the C64.
- Fuzix: a Unix-like system for 8-bit and other small machines.
- [GordonOS](https://github.com/GordonOS/gordon-os): a preemptive multitasking OS for the C64 that requires an REU.

## Tests

```sh
make test-host   # image builder, relocation tool, the U64 disk's network programs on a simulated Ultimate (fast, no VICE needed)
make test        # boots VICE and drives the shell (slow, ~30 min in parallel)
make test-ntsc   # the same system tests on an NTSC machine
make test-openroms  # the same system tests under the MEGA65 Open ROMs
python3 tools/ptest.py --failed   # rerun only the classes that failed
python3 -m unittest -v tests.test_features.Touch   # one class
```

The system tests start `x64sc` without a window (`BB_WINDOW=1` shows it), type commands through VICE's remote monitor, and read the screen back. They need `x64sc` and `c1541` on your `PATH` (or set `X64SC=/path/to/x64sc`). Don't run other VICE instances at the same time: the tests are timing-sensitive under heavy CPU load.

Extract a file from a disk image on the host:

```sh
python3 tools/mkimage.py ls  build/breadbin.d64 /home
python3 tools/mkimage.py cat build/breadbin.d64 /home/user/readme
```

## License

MIT - see [LICENSE](LICENSE). Copyright (c) 2026 Konstantinos Patronas <kpatronas@gmail.com>.
