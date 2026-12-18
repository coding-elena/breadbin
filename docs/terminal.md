# The serial terminal: a second user on /dev/ttyS0

With a SwiftLink or Turbo232 cartridge, Breadbin has two terminals:

- **The console:** the C64's screen and keyboard.
- **The serial line:** `/dev/ttyS0`, at 9600 baud, 8N1.

When `/etc/passwd` exists, `init` runs a `login` on each, so two people can work at once: one at the C64 and one at a PC terminal (or over TCP in VICE). Each has their own shell, jobs, CTRL-C and CTRL-Z.

This page covers using it. [design-tty.md](design-tty.md) explains how it works inside.

## What you need

| | |
|---|---|
| Cartridge | SwiftLink or Turbo232 (a 6551 ACIA at `$DE00`, interrupting through NMI) |
| Not at the same time | GeoRAM: it also sits at `$DE00`. An REU (at `$DF00`) is fine. |
| Far end | any ANSI/VT100 terminal |
| Flow control | RTS/CTS, recommended (see [Limits](#limits)) |

At boot the console shows whether the line is on:

```
serial: on, /dev/ttyS0 9600 8n1
```

If Breadbin is using GeoRAM, it shows `serial: off (georam is at $de00)`. With no card, there is no `serial:` line at all.

### Modems

At boot, after finding the card, Breadbin raises DTR and checks DSR: if nothing is at the far end (in VICE: nothing listening on the TCP port), it sends nothing and goes on booting. Otherwise it asks the terminal for its status (`ESC [ 5 n`); an ANSI terminal (xterm, Windows Terminal, PuTTY, also behind socat) answers, and Breadbin stops there. If nothing answers, it sends `AT` and waits about 0.4 s for `OK`. If a Hayes-style modem answers (tcpser, a WiFi modem), the line is marked as a **modem line**:
- no `login` is started on `/dev/ttyS0`;
- the line itself still works, so a program can open `/dev/ttyS0` and talk to the modem (dial, answer);
- this is checked only at boot: switch the modem on before the C64.

A terminal, or a card with nothing attached, gets a login as before; a terminal never sees the `AT`. The check raises DTR for a moment (in VICE this connects the TCP line, as the boot does anyway).

## Trying it in VICE

VICE emulates the SwiftLink and joins its serial line to a TCP connection. **VICE connects out**, so start the listener first.

1. Start the listener in one terminal window. It becomes the serial terminal:
   ```
   socat -,raw,echo=0 tcp-listen:25232
   ```
   - `raw` sends each key at once.
   - `echo=0` stops your terminal echoing what you type, because Breadbin echoes it itself.
2. Start the C64 in another window:
   ```
   make run-tty
   ```
   or by hand, here with an REU:
   ```
   x64sc +georam -reu -reusize 512 -acia1 -acia1base 0xde00 -acia1irq 1 -acia1mode 1 \
         -myaciadev 0 -rsdev1 127.0.0.1:25232 -rsdev1baud 9600 -autostart build/breadbin.d64
   ```
3. A few seconds after the boot, `breadbin login:` appears in the socat window. Log in as `root` or `user`.

Notes:
- `+georam` makes sure GeoRAM is off even when your saved VICE settings turn it on. With GeoRAM on, VICE never shows the SwiftLink to the C64.
- VICE connects only once, at boot. If it is restarted, restart socat too, and before it.
- socat in raw mode passes CTRL-C on to the C64, so close its window to stop it.

## A modem in VICE: tcpser

[tcpser](https://github.com/FozzTexx/tcpser) emulates a Hayes modem over TCP. Run it instead of socat, and start it before VICE (VICE connects out, as above):

```
tcpser -v 25232 -s 9600 -l 4
```

- `-v 25232`: tcpser listens on this port for the emulator's serial line (the same port as `-rsdev1` below).
- `-s 9600`: the line speed, matching Breadbin's 9600 baud.
- `-l 4`: log level; the log shows the `AT` command Breadbin sends at boot.

Then start the C64 with the same options as before (`make run-tty`, or the `x64sc` line with `-rsdev1 127.0.0.1:25232 -rsdev1baud 9600`).

At boot tcpser answers the `AT` with `OK`, so Breadbin marks the line as a modem line: **no `login:` is started** on `/dev/ttyS0`, and the line is left free for a program that talks to the modem. If tcpser isn't running (or you use socat), the line gets its login as before.

### A WiFi modem in VICE: wifitcpser

[wifitcpser](https://github.com/coding-elena/wifitcpser) emulates a Hayes-compatible WiFi modem, including outgoing TCP calls and a simulated WiFi network. It listens on `127.0.0.1:25232` by default, the address and port used by `make run-tty`. Start it before VICE, in its checkout directory:

```
python3 wifitcpser.py -s 9600 --ssid free
```

`-s 9600` sets the modem's output pacing to Breadbin's line speed. `--ssid free` starts with simulated WiFi connected; omit it to start disconnected. The included `wifi_list.txt` defines the simulated networks, and joining one does not configure or connect a real WiFi device.

In another terminal, from the Breadbin checkout, run:

```
make run-tty
```

At boot the emulator answers Breadbin's `AT` probe, so the line is marked as a modem line and no `login:` is started on `/dev/ttyS0`. On the C64 console, use `screen /dev/ttyS0` and dial with a Hayes command, for example:

```
atdt"bbs.example.org:6400"
```

With `--profile sixfour` it plays a WiFi SIXFOUR card instead, for the UP9600 build (below). The emulator implements a subset of WiFi-modem AT commands. With its default `--telnet auto`, Telnet negotiation is enabled for port 23; use `--telnet on` when dialing a Telnet service on another port. See the [wifitcpser README](https://github.com/coding-elena/wifitcpser) for its commands and options.

## A terminal on the line: screen

`screen /dev/ttyS0` turns the C64 into an ANSI (VT100) terminal on the serial line, 40 x 25 in colour: a direct serial connection, as on Unix. It sends what you type and shows what comes: for a terminal or another computer on a cable, or a modem you drive by hand with AT commands (its settings, `ATI`, a call dialed with `atdt`), and it can hang that call up. To call a BBS or a telnet host, use [`telnet`](#calling-out-telnet): it dials by itself, and has PETSCII too.

```
screen /dev/ttyS0
C-a: k)quit h)hangup c)clear C-a)C-a
```

- **CTRL-A k** quits (the screen is cleared), **CTRL-A c** clears the screen and puts every attribute back to its default, as `ESC c` does, with the lowercase charset, **CTRL-A CTRL-A** sends a CTRL-A. The letters after CTRL-A are lowercase only: with SHIFT they do nothing.
- **Hanging up**, on a modem line (on a terminal line both send nothing):
  - **CTRL-A h** hangs up the modem, always, and stays in `screen`: a second of silence, `+++`, another second, then `ATH` (the Hayes escape and hang-up), about 2.5 s. Without a call the modem just answers `OK`.
  - **CTRL-A k** hangs up the same way first only if a call is up, and then quits; with no call it just quits.
  - A call is up from the modem's `CONNECT` at the start of a line, or the carrier coming on, until `NO CARRIER` or the carrier going off. The carrier comes from the ACIA status the kernel keeps: the first of DCD (bit 5) or DSR (bit 6) to come on after `screen` starts, DSR only if DSR alone came on. A 6551 card shows it on DCD; VICE's C64 ACIA with IP232 (`-rsdev1ip232`) keeps DCD on and shows it on DSR. The UP9600 card has none: there the words count. These need the modem's answers in words (`ATV1`); with neither (`ATV0` and no carrier), CTRL-A k leaves the call up: use CTRL-A h.
- The C64's keys become what an ANSI terminal sends:

  | C64 key | Sent |
  |---|---|
  | RETURN | CR (`$0D`) |
  | INST/DEL | BS (`$08`): the Hayes backspace (tcpser's `S5`), so AT commands typed to a modem can be corrected; most hosts take it too |
  | cursor keys | `ESC [ A` / `B` / `C` / `D` |
  | CLR/HOME | nothing: like CTRL-A, it is the prefix |
  | SHIFT CLR/HOME | form feed (`$0C`, CTRL-L) |
  | CTRL-letters | `$01`-`$1A`, except CTRL-A (the prefix), CTRL-C (`$03`, RUN/STOP's code: it ends the program as RUN/STOP does) and those that are the same key code as a C64 key: CTRL-M (RETURN), CTRL-Q (cursor down), CTRL-S (HOME: the prefix), CTRL-T (INST/DEL) |
  | F1-F8, CTRL and C= colour keys | nothing |
  | RUN/STOP | ends `screen` (or `telnet`) at once, without hanging up or putting the console's colours and lowercase charset back: use CTRL-A k (`theme` puts both back afterwards) |

  A host that wants DEL (`$7F`) to erase, such as a Linux shell with `stty erase ^?`, sees BS instead: use `stty erase ^H` there (bash's line editor takes both).
- While it runs the line is in binary mode: every byte passes as it is, both ways, and what arrives is drawn straight into screen RAM.
- On CTRL-A k the screen is cleared and the console's text, border and background colours, its lowercase charset and its charset lock come back, whatever the far end changed.
- Understood: cursor movement and positioning, erasing (`J`, `K`, `X`), inserting and deleting lines and characters, the scroll region, save and restore, foreground colours 30-37 and 90-97 with bold as bright, background colours 40-47 and 100-107, reverse video, wrapping, and the replies to `ESC [ 6 n` (cursor position) and `ESC [ c`, which BBSes use to detect ANSI. Bytes `$80`-`$FF` are code page 437: box drawing and blocks become PETSCII graphics, accented letters plain ones.
- Not understood: string sequences (`ESC _`, `ESC P`, `ESC ]` up to `ESC \`). Their text shows on the screen: Synchronet's terminal check prints `SyncTERM:Q;libsndfile` there; the rest of its screen is drawn as usual.
- DEL: the C64 erases nothing by itself; the far end's echo does. BS and DEL from the line only move the cursor left (a BBS erases with BS, space, BS); in `telnet -p` a `$14` from the line deletes, as on a C64.
- Background colours: the C64 has one background for the whole screen and one colour a cell, so a character on an ANSI background is drawn reversed in the background's colour (its shape shows in the screen's own background, and its foreground colour is lost), and erasing on a background fills with reversed spaces. A background the same as the screen's counts as none.
- Not on a C64 screen: 80 columns (positions past column 40 stay on the last one). Most BBSes ask how wide the screen is: answer 40. A BBS that asks about linefeeds wants yes: a CR alone only returns to the start of the line.
- Not on a C64 screen: 80 columns (positions past column 40 stay on the last one). Most BBSes ask how wide the screen is: answer 40. A BBS that asks about linefeeds wants yes: a CR alone only returns to the start of the line.
- It runs on the console only. On a modem line no `login` runs there (on the UP9600 build `mgetty` does, and leaves the line to `screen`). Without a modem, `init`'s login on `/dev/ttyS0` waits while `screen` runs (the line is `screen`'s alone in binary mode) and answers again after CTRL-A k.

## Calling out: telnet

`telnet` dials by itself and is the terminal of the call, as on Unix:

```
telnet bbs.example.org 6400      ANSI (VT100)
telnet -p bbs.example.org 6400   PETSCII, for C64 BBSes
telnet host.example.org          port 23
```

```
Trying bbs.example.org...
Connected to bbs.example.org.
C-a: k)close c)clear C-a)C-a
     p)PETSCII/ANSI
```

- It needs a modem line. It sends `ATDT"host:port"` (no quotes on a WiFi SIXFOUR or an Ultimate's modem) and waits up to a minute. A modem that answers `NO ANSWER`, `BUSY`, `NO CARRIER` or `ERROR` gives `telnet: Unable to connect: NO ANSWER` (exit code 1).
- From then on it is a terminal as `screen` is, with the same ANSI display and keys, and more. **CTRL-A k** (or **h**) hangs up and quits with `Connection closed.`: a second of silence, `+++`, another second, then `ATH` (the Hayes escape and hang-up), about 2.5 s. When the far end hangs up, `telnet` leaves the screen as it is for 2 s, then clears it, says `Connection closed by foreign host.` and quits: it follows the call as `screen` does: the carrier, and the modem's `NO CARRIER` at the start of a line. Unix's escape key, CTRL-], can't be typed on a C64 (its code is cursor right), so the escape is CTRL-A, as in `screen`.
- **CTRL-A p** changes between PETSCII and ANSI, the display and the keys, on a clear screen that shows the new mode's name. **CTRL-A c** clears as in `screen` (in PETSCII: the default colour, reverse off).
- **PETSCII** (`-p`, for C64 BBSes): what arrives goes to the C64's own CHROUT (colours, reverse, cursor codes, clear, INST/DEL; quote and insert mode are switched off after every byte, as C64 terminal programs do, so a control code always acts; `$93` clears the screen without CHROUT, about five times faster, because BBS pictures start with several clears and at 9600 baud the KERNAL's slow ones made the terminal fall behind and lose bytes), and the keys go out as a C64 sends them: letters in PETSCII case, RETURN `$0D`, INST/DEL `$14`, cursor keys `$91` `$11` `$1D` `$9D`, SHIFT CLR/HOME `$93`, F1-F8 `$85`-`$8C`, graphics and colour keys too. The case can change: the BBS may send `$0E`/`$8E` (lower and upper case), and SHIFT+C= switches it. `$08`/`$09` (lock and unlock) are ignored. `ESC [` from the line switches the display to ANSI; the keys stay PETSCII.
- The far end can switch the display between ANSI and PETSCII, either way, by sending CTRL-A (`$01`) then `p`: colours and modes go back to their defaults. Going to PETSCII clears the screen; going to ANSI keeps the text on it. A CTRL-A followed by anything else is passed on as usual.
- INST/DEL is `$14` in PETSCII (the call is up: a C64 BBS wants it), BS in ANSI.
- **Telnet options.** A telnet server mixes commands into the data (`IAC`, byte 255, then a command), to agree on how the session works. Without a client that answers them they show as odd characters, and some servers wait. Zimodem and wifitcpser (on port 23) handle them; a WiFi SIXFOUR (after `mgetty`'s `ATNET0`) and an Ultimate's modem pass them on, and `telnet` answers them itself:

  | The server says | telnet answers |
  |---|---|
  | `WILL ECHO`, `WILL SGA` (it echoes, keys go one at a time) | `DO`: yes |
  | `DO TTYPE`, then asks for it | `WILL`, then `ANSI` or `PETSCII` (the display mode) |
  | `DO NAWS` (the window size) | `WILL`, then 40 x 25 |
  | any other `WILL` / `DO` | `DONT` / `WONT` |

  A data byte 255 (PETSCII's pi) comes as `IAC IAC` and is shown once; a 255 typed goes out doubled. Once the server has sent telnet commands, RETURN goes as CR NUL, a telnet server's end of line; to a BBS that sends none, as CR.
- `screen` stays for a direct connection: a terminal or cable on the line, or the modem itself (AT commands, its settings).

### The phonebook: telnet @id

`telnet @1` dials entry 1 of `/etc/phonebook`, one entry a line, `id=host[:port]` (port 23 if none), as wifitcpser's phonebook files. Text after a space is a note, and other lines (`#` comments) are skipped. `cat /etc/phonebook` lists it, `edit /etc/phonebook` changes it. (Not `#1`: the shell takes `#` for a comment.) Breadbin's own list works with any modem; the modems' phonebooks (`ATDS1` on a WiFi SIXFOUR, `ATDT5551212` on Zimodem, none on an Ultimate) are for `screen`.

The disk comes with some that answered in December 2026: C64 BBSes as 1–11 (`telnet -p @1`, PETSCII), and old-school hosts from 20, in ANSI:

| id | Host | |
|---|---|---|
| 1 | c64u.club:6400 | C64 Ultimate club |
| 2–5 | Particles, Cottonwood, Borderline, The Oasis | the classic C64 boards |
| 6 | bbs.retrocampus.com | a menu: choose the C64 |
| 7–11 | Citadel 64, Taco Pronto, P2I Lab, Delta City, Syd Bolton's | |
| 20 | telehack.com | Telehack |
| 21 | sdf.org | SDF, a public access Unix |
| 22 | nethack.alt.org | NetHack |
| 23 | freechess.org:5000 | the Free Internet Chess Server |
| 24 | towel.blinkenlights.nl | Star Wars in ASCII |
| 25 | bbs.fozztexx.com | Level 29 BBS |

BBSes come and go: an entry that no longer answers gives `telnet: Unable to connect`.

**Where the list comes from.** Thanks to:

- the [Telnet BBS Guide](https://www.telnetbbsguide.com/bbs/software/petscii-bbs/list/detail), its list of PETSCII boards (c64u.club, Citadel 64, Taco Pronto, P2I Lab, Syd Bolton's, Retrocampus);
- the speed dials that WiFi modem firmwares come with: Paul Rickards' [ESP8266 virtual modem](https://github.com/RolandJuno/esp8266_modem), which the WiFi SIXFOUR runs (Level 29, Cottonwood, Borderline, Particles), and the [C64 WiFi modem](https://github.com/DrZingo/c64-wifimodem) firmware (Delta City);
- The Oasis BBS, the board this guide's `screen` example has always dialed;
- [telnet.org's Places to Telnet](https://telnet.org/htm/places.htm) and [Telehack](https://telehack.com/telehack.html) for the old-school hosts;
- the sysops who keep these boards and hosts running, for free.

Every entry was checked by calling it in December 2026; four of the firmwares' boards no longer answered and were left out.

**Telehack** (`telnet @20`) recreates the ARPANET and Usenet of the early 1980s. Its prompt is a `.`; `help` lists the commands. Without an account there are games and toys (`2048`, `minesweeper`, `eliza`, `starwars`, `figlet`, `phoon`), `finger`, `netstat` and `uumap` for the old network, and `rfc` to read the RFCs; `newuser` makes an account, for the rest (logging into its simulated hosts among them). It asks the terminal where the cursor is (`ESC [6n`) to learn the screen's width, and `telnet` answers, so its text fits 40 columns where it can; things drawn for 80 columns (`starwars`) wrap. CTRL-C stops a command.

**SDF** (`telnet @21`) is the Super Dimension Fortress, a public access Unix (NetBSD) running since 1987. It shows `if new, login 'new'`: at `login:` type `new`, and `new` again if a password is asked, to make a free account; then log in with yours. It has a Unix shell, mail, its message boards (`bboard`) and chat (`com`), and games; more comes with a membership. `telnet` tells it the screen is 40 x 25, but most of its programs are written for 80 columns and look cramped. A password goes over telnet as plain text: use one you use nowhere else.


## A WiFi SIXFOUR card (the UP9600 build)

`make up9600` builds the disks for a WiFi SIXFOUR, a WiFi modem on the userport (`build/breadbin-up9600.d64`, `.d81`). There the serial line is always this card's, and Breadbin answers its calls: anyone who connects to the card's port (6400 unless you change it) gets `login:`.

**Setting the card up, once.** It must be on your WiFi and at Breadbin's speed, 9600 baud. Do it with any C64 terminal program, or here with `screen /dev/ttyS0` if the card already runs at 9600: `AT$SSID=name`, `AT$PASS=password`, `ATC1`, `AT$SB=9600`, then `AT&W` to keep it all.

**What happens then.** `init` runs `mgetty`, which sets the card up at each boot (echo, answers in words, RTS/CTS, no telnet handling of its own, no auto-answer), waits for `RING` and answers with `ATA`. The caller gets `login:`, only for accounts with a password (next section). When the session ends, `mgetty` hangs up and waits for the next call. When the caller goes, the card says `NO CARRIER` and the session's programs get SIGHUP. Nobody at the console can take the line during a call (`device busy`).

`screen`, `fetch`, `lmb`, `ipaddr` and `serial` can use the line whenever there is no call. While one of them has it, calls aren't answered. About 10 seconds after it ends, `mgetty` sets the card up again.

**When the card doesn't answer**, `mgetty` says so once on the console and keeps trying, every 5 seconds and later every 30. It never changes the speed by itself:

- `mgetty: speed mismatch at 9600 baud`: garbage came back. Set the card to 9600, or Breadbin to the card's speed (`/etc/ttys`, or `stty -F /dev/ttyS0 1200`).
- `mgetty: no reply at 9600 baud`: nothing came back. The card is off, not there, or at another speed.

**`serial`** shows the line and the card, `ttyS0: up9600 9600 baud 192.168.1.42`, or one of the two messages above.

- `serial speed 2400` sets both the card and Breadbin (the card takes 5 seconds). The card has no 600 baud: it says `ERROR`.
- `serial save` makes the card keep its settings (`AT&W`). Put the same speed in `/etc/ttys`, or they won't match at the next boot.

**`/etc/ttys`** is read at boot: the line, its speed, and `modem`, or `off` for no `mgetty`. Without the file it is 9600 and on.

```
ttyS0 9600 modem
```

**Calling out:** `telnet bbs.example.org 6400` (or `telnet -p` for PETSCII), which dials without quotes on this card. `fetch` and `lmb` dial by themselves, but the card has no TLS: `https://` addresses need a modem that does, or `lmb -p` and a [proxy](lmb.md#through-a-proxy).

**In VICE:** start `python3 wifitcpser.py --profile sixfour -s 9600 --ssid free` and then `make run-up9600`. `--listen 6400` is its port for calls: `telnet 127.0.0.1 6400`.

**Telnet callers.** When a call comes in, `mgetty` tells the caller's telnet client that Breadbin echoes and wants each key at once (`IAC WILL ECHO`, `IAC WILL SGA`), and the kernel drops what the client answers. So each key shows once, a password shows as `*`, and cursor up recalls a command. A caller whose program isn't a telnet client sees six odd characters before `login:`. This needs the card's `ATNET0`, which `mgetty` sets; `telnet` answers a host's options itself; to dial a telnet host by hand in `screen` instead, type `ATNET1` first (it lasts until `mgetty` sets the card up again).

On a real card, a login from a remote telnet client has been tried (2026-12-16). The rest, the telnet handling above included, has been tested in VICE against wifitcpser only.

## The Ultimate 64 disk (the U64 build)

`make u64` builds the disks for an Ultimate 64 or an Ultimate-II+ (`build/breadbin-u64.d64`, `.d81`). On them `telnet`, `fetch`, `lmb` and `ipaddr` don't use a modem: they ask the Ultimate to open the TCP connection itself, through its command interface (UCI, `$DF1C`-`$DF1F`, the network target `$03`). The rest of the system is the same as on the standard disk.

**Turning it on.** In the Ultimate's menu (F2), under *C64 and Cartridge Settings*, set *Command Interface* to *Enabled*, and reboot Breadbin. At boot it says `uci: enabled`, or `uci: disabled (command interface off)`; `fastfetch` shows `UCI: enabled` or `UCI: disabled` under the serial line. With it off, the four programs say so and stop (`telnet: UCI disabled: turn on the Ultimate's command interface`).

**What changes:**

- `telnet bbs.example.org 6400` (or `host:port`, or `@id` from the phonebook) connects at once: no dialing, no `CONNECT`, and CTRL-A k closes the connection. When the far end closes it, telnet waits 2 s, then says `Connection closed by foreign host.` Errors are the Ultimate's: `unknown host`, `connection refused`, `timed out`.
- `fetch` and `lmb` read a page until the server closes the connection. A port of its own works (`lmb example.com:8080/page`).
- No https: no Ultimate firmware does TLS. `fetch https://...` says `fetch: no https over UCI`; `lmb -p` and a [proxy](lmb.md#through-a-proxy) can still get https pages.
- `ipaddr` asks only the Ultimate, never a modem.
- One program at a time has the network: while `telnet` runs, `fetch` in another window says `UCI busy`. If that program is killed, the next one takes the interface back.
- `screen /dev/ttyS0`, incoming calls and logins on the line are unchanged: they use the Ultimate's modem emulation on the ACIA, as on the standard disk.

**Limits.** Outgoing connections only (no listening), one at a time. The interface answers one command at a time, so a slow DNS lookup or connect holds the program for up to 30 seconds. The parts above have been tested with a simulated Ultimate (`tools/test_uci.py`) and the boot in VICE, which has no command interface; not yet on a real Ultimate.

## Logging in over a modem line

`login` asks for a password on a modem line (`stty` says `line: modem`), whatever the account:

- An account without a password, or a name that doesn't exist, is asked for one too and gets `login incorrect`. Set one on the C64 first: `passwd`, or as root `passwd user`.
- A wrong password costs 2 seconds. After the third, `login` ends; on a UP9600 line it hangs up.

The console, and a terminal on a cable, work as before: an account without a password just logs in. The stored check of a password is only 16 bits, so this keeps out visitors, not attackers: don't open the card's port to the internet.

## The line's speed: stty

The serial line starts at 9600 baud. `stty` shows and changes the speed of Breadbin's end; set the modem or terminal at the other end to the same speed yourself.

- `stty -F /dev/ttyS0` prints `speed 9600 baud; line: modem` (or `terminal`, `ansi terminal`).
- `stty -F /dev/ttyS0 1200` sets it: 300, 600, 1200, 2400, 4800 or 9600. What is still waiting goes out first, at the old speed. The setting is lost at a reboot.
- `stty -F /dev/ttyS0 sane` puts the line back to cooked mode.
- Without `-F` it is about the terminal `stty` runs on. The console has no speed: it prints `console`.
- `device busy`: another program (`screen`) holds the line, or the other side didn't let Breadbin send for 10 seconds.

## A WiFi modem's address: ipaddr

`ipaddr` prints the IP address of a WiFi modem on a modem line: it sends `ATI2`, the [Zimodem](https://github.com/bozimmerman/Zimodem) command for the current address, and prints the first line of the answer that is a dotted number (`192.168.1.42`). Other Zimodem-compatible modems answer the same way. On the UP9600 build it sends `ATI`, a WiFi SIXFOUR's, and takes the first address in the answer. The modem in an Ultimate 64 or Ultimate-II has no command for it, so there `ipaddr` asks the Ultimate itself, through its command interface (`$DF1C`-`$DF1F`, command `$03 $05 <interface>`), and prints the address of the first network interface that has one. That works without a modem line, too. The command interface must be turned on in the Ultimate's settings; otherwise: `ipaddr: command interface is off`.

- The modem must be in command mode: during a call `ATI2` would go to the far end. Hang up first (CTRL-A h in `screen`).
- It puts the line in binary mode while it asks (`conmode` on its descriptor of `/dev/ttyS0`), so the modem's answer isn't echoed back to it, and waits about 4 seconds at most.
- It fails (exit code 1) on a line that is not a modem line (except on an Ultimate, see above), when the modem has no network, when it answers `ERROR`, when it answers `OK` with no address and when nothing answers.
- A Zimodem that isn't on a WiFi network answers `0.0.0.0`; `ipaddr` then prints `ipaddr: network is down`, as Unix does.
- While `screen` is running the line is `screen`'s alone: `ipaddr` then fails with `ipaddr: /dev/ttyS0: device busy`.

## On a real C64

- **SwiftLink or Turbo232 with a null-modem cable** to a PC serial port. Use a terminal program (PuTTY, minicom, screen) set to 9600 baud, 8N1, RTS/CTS flow control, VT100/ANSI emulation.
- **A WiFi modem** on the cartridge's port gives telnet access from the network.

## What works there

Everything that works with lines of text:
- the shell, with pipes, redirections, `&` jobs, history (cursor up and down) and TAB completion
- `ls`, `cat`, `grep`, `more`, `ps`, `kill`, `passwd`, `basic`, `as` and the rest

`more` reads its keys from `/dev/tty`, the terminal it runs on, so a remote `more` waits for the remote keyboard.

The full-screen programs, `edit` and `htop`, run only on the console. On the serial line they stop at once:

```
/ $ edit notes
edit: needs the console
```

and exit with status 1. They check `isatty`, which tells them which terminal they're on (below). Cursor positioning is still translated for other programs that use it.

### Keys

| On the remote keyboard | Becomes |
|---|---|
| Enter (CR, LF or CR LF) | RETURN |
| Backspace (DEL or BS) | DEL |
| cursor keys (`ESC [ A`/`B`/`C`/`D`, or `ESC O` and the letter) | cursor up / down / right / left |
| CTRL-C | interrupts this terminal's foreground job (SIGINT) |
| CTRL-Z | stops it (SIGTSTP), except in raw mode, where it is an ordinary key, as on the console |
| CTRL-D on an empty line | end of input |
| CTRL-U | throws away the line being typed |
| other `ESC [ …` sequences (Home, End, F-keys, PgUp…) | ignored |
| bytes `$80` and up | ignored (7-bit ASCII) |

RUN/STOP and RESTORE on the C64 only ever affect the console's jobs. CTRL-C on the serial line only affects the serial line's.

### What the screen gets

Programs write the same bytes as on the console. The serial line translates them:

| A program writes | The terminal receives |
|---|---|
| LF | CR LF |
| 8 (backspace) | `\b \b` (erases the character) |
| 12 (form feed, `clear`) | `ESC [ H` `ESC [ 2 J` (cursor home, clear the screen) |
| 7 (BEL) | BEL unchanged: the terminal beeps (the console beeps on the SID) |
| `ESC = row col` (cursor to row 0–24, column 0–39) | `ESC [ row+1 ; col+1 H` (rows and columns past the screen are clamped, as on the console) |
| `ESC R` / `ESC r` | `ESC [ 7 m` / `ESC [ m` (reverse video on / off) |
| `ESC K` | `ESC [ K` (clear to the end of the line) |
| `ESC C fg bg border` | nothing: colours are dropped (`theme` has no effect remotely) |

## Logging out, hanging up

- **`exit`** in the remote shell ends the session, and `init` shows `login:` again.
- **Losing the carrier** (DCD drops, for example the modem hangs up): every process of the serial line gets SIGHUP, and a new login starts.

## For programs

| | |
|---|---|
| `isatty(fd)` | carry clear for both terminals; **X** says which (0 console, 1 serial line) |
| `conmode` | acts on the terminal of your standard input, or, with `$80` added to the mode, of the descriptor in X (open `/dev/ttyS0` and set it to binary to talk to a modem). Mode 2 on the serial line is binary (no translation either way, CTRL-C is data, a read returns all that is waiting); on the console it is raw without the blinking cursor |
| `/dev/tty` | always the terminal you run on |
| `/dev/ttyS0` | the serial line itself (`ENODEV` without the cartridge) |
| `O_NONBLOCK` | opened with it, a read with nothing typed (cooked: no whole line yet) returns `EAGAIN` instead of waiting; serial line only |

See [programming.md](programming.md).

## Limits

- **No file owners or permissions.** Every user can read, change or delete every file. c64fs inodes have no owner field yet.
- **One serial line, 9600 baud.** A full 40×25 screen takes about a second to draw.
- **Typing during disk activity.** While the disk is busy, the serial line is paused for a few jiffies at a time (RTS off) so that its interrupts can't spoil the disk's timing. A terminal with RTS/CTS waits; one without it (VICE's TCP line) can lose characters typed during long disk work. Typing at normal speed is fine; pasting a lot at once while the disk runs is not.
- **RESTORE during a disk transfer**, or just while a byte from the serial line is being served, may be ignored. Press it again.
- **Memory:** every logged-in user has a shell, about 20 pages of the 125-page program pool and 2 of the 12 process slots.
- **Not with GeoRAM** (same address as the cartridge).