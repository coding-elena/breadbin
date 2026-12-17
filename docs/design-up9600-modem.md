# UP9600 line: a WiFi SIXFOUR modem

Status: **built** (2026-12-15), tested in VICE against wifitcpser; a remote login works on a real card (2026-12-16). What differs from the text below is in [As built](#as-built). It narrows [design-serial-lines.md](design-serial-lines.md) for the UP9600 build ([design-userport.md](design-userport.md)); the ACIA build keeps that general plan (and its Zimodem-style modems).

## The scenario

1. When the UP9600 interface is found (Dallmann's PB7 probe), **a WiFi SIXFOUR card is behind it**. No other modem firmware, no terminal and no plain cable is supported on this line, and Breadbin doesn't ask which firmware it is (no `ATI` check).
2. **No `OK` to `AT`** has two causes Breadbin can't tell apart for sure: a **speed mismatch** (garbage comes back) or **no reply** (silence: the card is off, still starting, or at another speed). Breadbin reports which of the two it saw and doesn't search for the speed.
3. The card **starts with no network** (WiFi not joined). That is the normal state at power-on, not an error.
4. **Terminals come in through the card**: someone telnets to its IP and port, the card says `RING`, Breadbin answers with `ATA`, and they get a login. Only accounts with a password can log in that way.

## The WiFi SIXFOUR firmware

The card in use (photo, CCGMS Terminal FUTURE 0.2, December 2026; CCGMS set to `UP9600`) answered the first `at` with:

```
WIFI SIXFOUR BUILD 20160621182048 BY @PAULRICKARDS
BASED ON GITHUB.COM/JSALIN/ESP8266_MODEM
CONFIGURE SSID AND PASSWORD. TYPE AT? FOR HELP.
OK
```

Paul Rickards' WiFi SIXFOUR firmware (2016), built on Jussi Salin's `esp8266_modem`. The source of exactly this build is in [RolandJuno/esp8266_modem](https://github.com/RolandJuno/esp8266_modem); the table follows it. Later forks, such as DrZingo's [`c64-wifimodem`](https://github.com/DrZingo/c64-wifimodem), differ in places.

| | WiFi SIXFOUR |
|---|---|
| Factory speed | **300** (EEPROM) |
| Speed at boot | the one saved with `AT&W` |
| Back to factory speed | hold GPIO0 (the card's button, if fitted) 5 s |
| At power-on | **waits for a RETURN** before it prints anything; then banner, WiFi attempt, `OK` |
| Change speed | `AT$SB=n` (300, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200; **not 600**, which is an `ERROR`): `SWITCHING SERIAL PORT TO n IN 5 SECONDS`, 5 s, then `OK` **at the new speed** |
| Save | `AT&W` |
| WiFi | `AT$SSID=…`, `AT$PASS=…`, `ATC1` |
| Network status, address | `ATI` (several lines, one with the IP address) |
| Listener | **always on** once on WiFi, port **6400** (`AT$SP=n`) |
| Incoming call | auto-answer on by default (`ATS0=0`/`ATS0=1`; other builds `ATS0`/`ATS1`); off: `RING` at once and every 6 s, after the 4th the caller gets the busy message |
| Second caller during a call | gets the busy message (`AT$BM=`); nothing reaches the C64 |
| Answer | `ATA` |
| Dial | `ATDT host:port` (**no quotes**; no TLS: no `ATDS`) |
| Call ends | `NO CARRIER (hh:mm:ss)`; `ATH` answers the same, not `OK` |
| Call starts | `CONNECT 9600` (the serial speed); auto-answer says `RING <address>` first |
| Lines | The firmware has RTS, CTS and DCD pins, and **no DTR or RI**: dropping DTR doesn't hang up. On the descendant's board (our card's schematic isn't known) RTS is PB1, CTS PB6, DCD PB4 |
| Failed dial | `NO ANSWER` |
| Flow control | `AT&K1` RTS/CTS, `AT&K0` none (default) |
| `AT&P` | pin polarity (never sent) |
| Telnet | `ATNET1` / `ATNET0` (default off) |
| Commands per line | **one** (`ATE0V1` → `OK`, but only the `E0` counts) |

## Decisions

### 1. The line is a modem by construction

The UP9600 kernel sets `tty_on` bit 6 (modem) as soon as the interface is found, without asking. No `ESC [ 5 n`, no terminal probe, no login on the raw line. `fetch`, `ipaddr`, `lmb` and `screen` see a modem line.

### 2. The speed: one speed, no scan

**Decision:** Breadbin uses **one speed**: the one in `/etc/ttys`, default **9600**. It never tries others.

1. `mgetty` sets the speed and sends `CR AT CR` (the first CR also wakes a SIXFOUR card that waits for RETURN), waiting ~20 byte times plus 0.3 s for `OK`. The banner, if it comes, ends in `OK` and counts as the answer.
2. **`OK`**: go on (decision 3).
3. **Garbage** (bytes that are not printable ASCII, CR or LF, or text that never forms `OK`): **speed mismatch**. UP9600 checks no stop bits, so the test is on the bytes.
4. **Silence**: **no reply**: the card is off or still starting, or at a speed where it reads Breadbin's bytes as garbage and stays quiet.
5. `mgetty` prints once on the console, and `serial` shows it until it is fixed:
   ```
   mgetty: ttyS0: speed mismatch at 9600 baud
   mgetty: ttyS0: no reply at 9600 baud
   ```
   It keeps asking `AT` at **the same speed** every 5 s for the first 30 s, then every 30 s, and goes on by itself when `OK` comes (the message changes if the kind of failure does).
6. **The user fixes it**: Breadbin to the card, `stty -F /dev/ttyS0 300` (or `/etc/ttys`); or the card to Breadbin, once: `stty -F /dev/ttyS0 300`, `serial speed 9600` (`AT$SB=9600`, wait 5 s, switch, check `AT`), `serial save` (`AT&W`).
7. Never `AT&W` on its own: only `serial save`, or the user in `screen`.

**Why no scan:** it sends `AT` at wrong speeds into a card that may be fine, hides a configuration that will be wrong at the next boot, and costs seconds. **Why 9600:** the receive ring, RTS thresholds and `screen`'s timing are tuned for it. A card fresh from the factory needs `AT$SB=9600` and `AT&W` once.

### 3. The card's setup

Once `OK` came, `mgetty` sends, **one per line**, each waiting for `OK` (an `ERROR` is noted and the next one sent):

| Command | Why |
|---|---|
| `ATE0` | no echo: questions and answers don't pile up on the line (built: `ATE1`) |
| `ATV1` | answers as words (`CONNECT`, `NO CARRIER`, `OK`), as the programs parse them |
| `AT&K1` | RTS/CTS: the disk holds need the card to stop when RTS goes off (default none) |
| `ATS0` (on `ERROR`: `ATS0=0`) | auto-answer off: `mgetty` answers itself (decision 5) |
| `AT$SP=n` | only when `/etc/ttys` names a port other than 6400 |

Sent again whenever `mgetty` gets the line back from another program (a `screen` user may have typed `ATZ`). Never `AT&P`.

### 4. No network at start

`mgetty` does nothing about WiFi and doesn't poll it: the credentials live in the card (`AT$SSID=…`, `AT$PASS=…`, `ATC1`, `AT&W`, set once by the user in `screen`), and the listener is the card's own, on as soon as WiFi is up. Until then no `RING` can come, and `mgetty` just waits. `serial` and `ipaddr` ask `ATI` when the user runs them (`network is down` without an address).

### 5. Terminals via `ATA`

1. The card listens on 6400 once on WiFi; nothing to open.
2. An incoming connection: the card sends `RING`. `mgetty` answers `ATA` at the first `RING` and waits for `CONNECT` (10 s).
3. `CONNECT`: `mgetty` sends `ESC [ 5 n` (an answer marks an ANSI terminal, `tty_on` bit 5), puts the line in cooked mode and **becomes `login`** (`SYS_EXEC`: same pid, so `init` restarts `mgetty` when the session ends).
4. The session ends:
   - the user logs out: `init` starts `mgetty`, which hangs up: DTR low for ½ s (PB2, as CCGMS), then, if the card is still in a call, `+++`, guard times, `ATH`. Then it waits again;
   - the far end goes away: the card sends `NO CARRIER` (decision 6).

**Only accounts with a password log in from the line.** On a modem line `login` (it asks the kernel with `CM_GET`; no option) treats an account with no password like a wrong password: it still asks `password:`, then says `login incorrect`, so a caller can't tell which accounts are open. The console's `login` is unchanged. So the listener is always on, the shipped passwordless `root`, `user` and `alice` can't be reached over the network, and an account becomes reachable once it gets a password (`passwd`). **Why:** the card's port is reachable from the whole network, and c64fs has no permissions to limit what a shell can do.

**Why answer ourselves (`ATS0`):** `mgetty` only sees `RING` while the line is free. If `screen`, `fetch` or `lmb` has the line, the call isn't answered (after 4 rings the card sends the caller its busy message) instead of being connected into someone else's session.

**Why `mgetty`:** the Unix name for a getty for a modem (init string, `RING`, `ATA`, `CONNECT`, login).

### 6. Hangup without DCD

Dallmann's cable has no DCD and CCGMS never reads one, so the end of a call is the text `NO CARRIER`. **Decision:** the driver watches the received bytes for `CR LF NO CARRIER` at the start of a line (the SIXFOUR adds ` (hh:mm:ss)`: the match stops at the `R`) while a login session is on the line (not in binary mode: `screen` and `lmb` look for it themselves). A match raises `tf_hup` as a lost DCD does on the ACIA: `SIGHUP` to the line's processes, the ring emptied, so the text never reaches the shell. The matcher is a byte of state in `rx_put` (under the ROM, in the NMI): a shell that isn't reading gets its `SIGHUP` too. To hang up, a program drops DTR for half a second with conmode 3.

### 7. Dialling out: the SIXFOUR syntax

`fetch` and `lmb` dial Zimodem-style today: `ATDT"host:80"` (quotes) and `ATDS"host:443"` (TLS in the modem). The SIXFOUR takes `ATDT host:port` without quotes and has no TLS. `ipaddr` asks `ATI2` (Zimodem); the SIXFOUR's address is a line of `ATI`'s answer. The programs are the same on both images, so they choose by `tty_on` bit 4 (UP9600 line = SIXFOUR card):
- `fetch`, `lmb`: no quotes; `https://` → `https needs a TLS modem` (exit 1).
- `ipaddr`: `ATI`, the first dotted number in any line of the answer (after `IP ADDRESS`).
- `screen`: unchanged (the user types the commands).

### 8. Configuration: `/etc/ttys`

```
ttyS0  9600  modem  6400
```

Speed (300–9600; never searched), `modem` (`off` = no `mgetty`), the card's listener port (6400 = the card's default, nothing sent).

### 9. Commands

| Command | Kind | Behaviour |
|---|---|---|
| `mgetty` | Unix name | started by `init`: `AT` (speed mismatch / no reply message), setup, `RING` → `ATA` → `CONNECT` → `login` |
| `login` | as before | on a modem line, accounts without a password are refused; built |
| `stty -F /dev/ttyS0 [speed]` | Unix | shows or sets Breadbin's speed |
| `serial` | new | `ttyS0: up9600, 9600 baud, wifi 192.168.1.42, port 6400` (or the `mgetty` message) |
| `serial speed N` | new | `AT$SB=N`, 5 s, switch, check `AT` (not saved) |
| `serial save` | new | `AT&W` |
| `ipaddr`, `fetch`, `lmb` | as now | SIXFOUR syntax on a UP9600 line (decision 7) |

`init`: on UP9600 it starts `mgetty ttyS0`, with `SP_IGNINT | SP_ERR` as for `login` today.

## Sharing the line

| Who has it | `mgetty` | Incoming call |
|---|---|---|
| nobody | waits in raw mode (no echo) for `RING` | answered |
| `screen`, `fetch`, `lmb`, `ipaddr`, `serial` (binary mode) | its reads wait (existing rule) | not answered (busy message after 3 rings) |
| a dial-in session | it has become `login` | the card sends the busy message |

## Tests

wifitcpser copies Zimodem; it needs a SIXFOUR mode for these tests (plan, Task 3.1): RETURN before the banner, the uppercase banner, `AT$SB=`, `ATI` with an `IP ADDRESS` line, `ATS0`, `AT&K1`, one command per line, `ATDT host:port` without quotes, a listener on 6400 with `RING` / `ATA` / `CONNECT` / `NO CARRIER (hh:mm:ss)`, and a stand-in for a wrong speed (garbage, or silence, until `AT$SB=` sets a given value). A real speed mismatch can't be made over VICE's TCP line; the real check is on the card.

Breadbin tests (VICE `-userportdevice 2 -rsuserup9600`):
- boot with WiFi off: no prompt sent; WiFi up later: a caller gets `login:`.
- dial-in: log in as an account with a password, `exit`: the call is hung up, the next caller gets in.
- an account without a password: `login incorrect` from the line; the console still logs it in.
- caller drops: `NO CARRIER` → the session gets `SIGHUP`, the shell never sees the text.
- `screen` holds the line: an incoming call isn't answered.
- speed mismatch (garbage) and no reply (silence): the two messages, then recovery.
- `fetch` and `ipaddr` with the SIXFOUR syntax.

## As built

- **Probe.** `CR ATV1 CR` instead of `CR AT CR`: `OK` must come as a word. `mgetty` first drops DTR for half a second, then probes; only if there is no `OK` does it send `+++` between two silences, and `ATH` only after an `OK` to that.
- **Echo stays on** (`ATE1`, not `ATE0` as planned): with it off, `screen` showed nothing of what was typed. The library that reads the answers skips echoed commands.
- **Telnet.** After `CONNECT`, `mgetty` sends `IAC WILL ECHO`, `IAC WILL SGA`; otherwise a telnet client echoes by itself and sends whole lines, with `^[[A` for a cursor key. The kernel (`rx_put`, not in binary mode) drops telnet commands that come in: the answer to SGA ends in `$03`, CTRL-C. The card must not handle telnet itself (`ATNET0`): with `ATNET1` it doubles each `$FF` we send.
- **Garbage or silence** only shows in binary mode (raw mode drops bytes above `$7F`), so that part of the probe runs in binary mode.
- **Messages** are `mgetty: no reply at 9600 baud` and `mgetty: speed mismatch at 9600 baud`, without `ttyS0:`: the screen has 40 columns. `serial` prints `ttyS0: up9600 9600 baud 192.168.1.42` for the same reason.
- **Auto-answer off** is `ATS0=0`, and `ATS0` if that gives `ERROR`.
- **Who may take the line during a call.** The session's programs aren't in binary mode, so the rule for `screen` didn't protect it. `mgetty` marks the call with conmode `CM_CALL` (`$57`): until that process or the call ends, programs of the console get `EBUSY` for any mode or speed.
- **No `ESC [ 5 n`.** The line's kind can't be changed on UP9600, and nothing used the answer.
- **No port in `/etc/ttys`.** `AT$SP=` only works after `AT&W` and a restart of the card: set it once in `screen`.
- **`/etc/ttys` is read by `mgetty boot`**, which `init` runs first: exit code 2 means `off`. It never becomes a login, so a caller's `exit 2` isn't taken for it.
- **`serial`** doesn't show the port (nothing to ask the card for it).
