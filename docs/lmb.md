# lmb, the line mode browser

`lmb` is a text web browser for Breadbin, in the spirit of CERN's Line Mode Browser (1991). It shows a web page as plain text wrapped at 39 columns, numbers its links, and lets you follow them by typing their number. It reaches the web through a Hayes modem on the serial line (wifitcpser, Zimodem or a real WiFi modem), the same way `fetch` does.

## Contents

- [Usage](#usage)
- [Internet access with wifitcpser](#internet-access-with-wifitcpser)
- [Through a proxy](#through-a-proxy)
- [Browsing the old web with TimeBackProxy](#browsing-the-old-web-with-timebackproxy)
- [What a page looks like](#what-a-page-looks-like)
- [Search boxes](#search-boxes)
- [Features and limits](#features-and-limits)
- [Memory usage](#memory-usage)
- [Code structure](#code-structure)

## Usage

```
lmb [-p] [http[s]://]<address>[/page]
```

```
lmb frogfind.com
lmb https://protoweb.org/
lmb example.com/d/intro.html | more
lmb example.com > /tmp/page.txt
lmb -p https://www.yahoo.com/
```

With `-p` every page comes through the proxy in `/etc/proxy`: see [Through a proxy](#through-a-proxy).

With no scheme, `http://` is assumed. A modem must have answered `AT` at boot (bit 6 of `$02A7`), otherwise lmb says `no modem on /dev/ttyS0` and exits.

### On the console

The screen is cleared, the address is shown on the top row while the page loads, then the page title replaces it in a reverse bar. After each screenful (23 lines, title included) lmb stops and asks:

```
#, url, Back, Quit, <RETURN>:        (in the middle of a page)
[End] #, url, Back, Quit:            (at the end)
```

| You type | lmb does |
|---|---|
| RETURN | the next screenful |
| a number `n` | follows link `n` (a search box asks for words first) |
| `B` | back to the previous page (up to 32 pages back) |
| `H` | home: the first page lmb opened |
| `L` | lists the links as `[n] url` |
| `T` | top: loads this page again from the start |
| `Q` | quits |
| anything else | an address to go to |

A single letter is a command; a longer word that isn't a number is taken as an address. CTRL-D at the prompt quits.

Pages are not kept in memory. `B`, `H` and `T` load the page again from the network.

### Into a pipe or a file

When standard output is not a terminal, lmb prints the whole page with no prompts, then the links under `References:`, and exits:

```
Test & page
Welcome

Go to About[1] or news[2].

References:
[1] http://example.com/about
[2] http://example.com/d/news.html
```

### Exit codes

| Code | Meaning |
|---|---|
| 0 | done |
| 1 | usage error, no modem, line or file error, or the first page could not be loaded |

If a later page fails to load, lmb stays on the prompt and `B` returns to where you were.

## Internet access with wifitcpser

[wifitcpser](https://github.com/coding-elena/wifitcpser) emulates a Hayes-compatible WiFi modem card on the host computer. It uses the host's Internet connection and simulates WiFi association; no physical WiFi card is required in VICE.

Start the modem before booting Breadbin:

```sh
python3 wifitcpser.py -v 25232 -s 9600 --ssid free
```

Configure VICE's RS232 network device to use `127.0.0.1:25232`, enable IP232 and select that device for the emulated serial interface. Match the serial speed to 9600 baud. For RS232 device 1, the VICE command-line settings are `-rsdev1 "127.0.0.1:25232" -rsdev1ip232`.

`--ssid free` starts the modem with a simulated WiFi connection already established. Boot Breadbin with the modem available so its startup detection can succeed. Then browse the live web:

```sh
lmb frogfind.com
lmb https://protoweb.org/
```

```text
Breadbin/lmb <-> VICE <-> wifitcpser <-> Internet
                   IP232
```

No archive proxy is needed for ordinary Internet access. See the [wifitcpser README](https://github.com/coding-elena/wifitcpser#readme) for additional modem and VICE settings.

## Through a proxy

`lmb -p` gets every page through an HTTP proxy. Its address is one line, `host:port`, in `/etc/proxy`:

```
echo 192.168.1.10:8888 > /etc/proxy
lmb -p https://www.yahoo.com/
```

lmb dials the proxy instead of the site, without TLS, and asks for the whole address (`GET https://www.yahoo.com/ HTTP/1.0`). The proxy makes the secure connection, so `https://` works on modems that have no TLS too: a WiFi SIXFOUR, an Ultimate's. Between the C64 and the proxy nothing is encrypted.

`-p` holds until lmb quits: links, redirects, `B`, searches and typed addresses all go through the proxy, and lmb never dials a site by itself. Without `-p`, `/etc/proxy` is not read.

| Message | Why |
|---|---|
| `lmb: no proxy: set it in /etc/proxy` | there is no such file |
| `lmb: bad address in /etc/proxy` | it isn't `host:port` (the port is needed; no `http://`, no path; 60 characters at most) |
| `lmb: the proxy doesn't answer` | the call to it failed: is it running, and does it listen on that address? |

## Browsing the old web with TimeBackProxy

For browsing historical websites, use [**TimeBackProxy**](https://github.com/coding-elena/timebackproxy) (*Turn back time. Browse the past.*), a lightweight Python HTTP proxy that retrieves archived pages from the Wayback Machine and OoCities. Its text mode simplifies HTML for old browsers such as lmb, while keeping links navigable.

Start TimeBackProxy on the host computer:

```sh
python3 timebackproxy.py --source auto --date 1994 --textmode --petscii
```

There are two ways to reach it: `lmb -p`, with any modem, or wifitcpser's `--proxy`.

**With `lmb -p`.** On a real C64 the proxy must listen on the network, not only on its own computer (its default): add `--host` with the computer's address, and put the same address in `/etc/proxy`. Anyone on that network can then use it.

```sh
python3 timebackproxy.py --host 192.168.1.10 --source auto --date 1994 --textmode --petscii
```

In VICE leave `--host` out and use `127.0.0.1:8888` in `/etc/proxy`. `https://` addresses work, and show the archived page.

**With wifitcpser's `--proxy`.** Instead of the live-web modem command above, start wifitcpser with proxy support in a second terminal:

```sh
python3 wifitcpser.py -v 25232 -s 9600 --ssid free --proxy 127.0.0.1:8888
```

Configure VICE to connect to wifitcpser at `127.0.0.1:25232` using IP232, and match the serial speed to 9600 baud. With lmb connected to wifitcpser, browse using the original HTTP addresses:

```
lmb http://www.yahoo.com/
lmb http://www.altavista.com/
```

wifitcpser routes ordinary HTTP calls through TimeBackProxy transparently; no proxy configuration is needed in lmb. Use HTTP rather than HTTPS addresses this way: https calls bypass the proxy.

To change the requested archive year, enter `http://snapshot/1997` at the lmb prompt. TimeBackProxy redirects to the last successfully loaded page. Full Wayback timestamps are also accepted, for example `http://snapshot/19961017235908`.

The recommended configuration enables `--textmode` and `--petscii` for simplified HTML and PETSCII-compatible display substitutions. Optionally add `--info` to show the actual Wayback capture date when available. Archived pages and links may be missing, and OoCities content is not date-selectable. Restart wifitcpser without `--proxy` to return to ordinary live-web browsing. See the [TimeBackProxy README](https://github.com/coding-elena/timebackproxy#readme) for more options.

## What a page looks like

- Tags are dropped. Block tags (`p`, `div`, `h1`–`h6`, `table`, `tr`, `ul`, `ol`, `form`, `section`, ...) break the text into paragraphs; `br` breaks a line.
- `<li>` starts a line with `*`.
- Table cells (`td`, `th`) are separated by a space.
- `<pre>` keeps its lines and spaces.
- `<img>` shows as `[IMAGE]`.
- `<script>` and `<style>` are skipped, as are comments and `<!DOCTYPE>`.
- `&amp;` `&lt;` `&gt;` `&quot;` `&apos;` `&nbsp;` and decimal entities (`&#65;`) are decoded. Hex entities (`&#x41;`), characters outside ASCII and UTF-8 sequences show as `?`; `&#160;` is a space.
- Words are wrapped at 39 columns (a 40th character would make the C64 screen wrap on its own).
- A link shows as its text followed by `[n]`. Only links lmb can follow are numbered: `#fragment`, `mailto:`, `javascript:` and other schemes are shown as plain text.

## Search boxes

A form sent with GET (no `method`, or `method="get"`) gets its first text field (`type="text"`, `type="search"` or no type) shown as `[_][n]`. On FrogFind:

```
Leap to: [_][1]
```

Typing `1` asks:

```
Search: commodore 64
```

and lmb loads the form's `action` with the words added as `?name=words`, here `GET /?q=commodore+64`. Spaces become `+`; anything other than letters, digits and `-._~` is sent as `%XX`. If the action already has a `?`, the words are added with `&`. A form with no action sends to the page itself. An empty line stays on the page.

What is skipped: POST forms, hidden fields, buttons, every field after the first one of a form, and a form whose action is longer than 64 characters. In the link list (`L`, or `References:`) a search box shows as `[n] ? url`.

## Features and limits

**The network.** lmb opens `/dev/ttyS0`, dials `ATDT"host:80"` (or `ATDS"host:443"` for https, where the modem does the TLS; without quotes, and no https unless with `-p`, on a WiFi SIXFOUR or an Ultimate's modem), waits for `CONNECT`, sends an HTTP/1.0 request and reads until the modem reports `NO CARRIER`. The request is:

```
GET /path HTTP/1.0
Host: host
User-Agent: LMB/1.0 [Lynx] breadbin
Connection: close
```

The `[Lynx]` matters: sites made for old computers look for a known old browser. FrogFind sends a plain page to Lynx, adds a `<style>` block for an agent it doesn't know, and sends a modern browser back to its front page.

**Flow control.** On the console, while lmb waits at a prompt it stops reading the line. RTS flow control holds the rest of the page in the modem, so a long page is never lost, it simply waits.

**Hanging up.** Following a link, going back or quitting while a call is still up first releases RTS and reads everything the modem was holding (`waitcarrier`), looking for `NO CARRIER` in the stream or the carrier off. The server may have hung up long before: the rest of the page, the carrier going and the modem's `NO CARRIER` were only held by RTS (a real ACIA card sets DCD at once; VICE reads IP232 carrier news in its receive path, so RTS holds it back with the data). If either shows, the modem is already in command mode and no `+++ATH` is sent: it would cost two guard times of about 1.2 s and be answered with `ERROR`. If neither shows within about 5 s (the server is still sending), lmb looks at the carrier once more, then sends `+++` and `ATH`. In both cases it then drops whatever still comes on the line until it has been silent for a second (a quarter of a second with the carrier off), so that it is not read as the answer to the next dial (by lmb, or by the next program on the line). Quitting in the middle of a live call can therefore take up to about 5 s. A link that fails from a page shown in part goes back to the prompt, as from a whole one.

**Which line is the carrier.** A 6551 shows the carrier on DCD (status bit 5). VICE's C64/C128 ACIA does not: with IP232 (`$FF $01` carrier on, `$FF $00` off) DCD stays on whatever happens, and the call shows on DSR (bit 6) instead (status `$10` in a call, `$50` after it). So lmb doesn't assume a bit: `dial` keeps the status before dialing, and at `CONNECT` (`cdetect`) picks the bit that came on with the call: DSR if only DSR did, DCD otherwise (both, or no change seen). It keeps that bit (`cmask`) for the whole call; a new dial picks again. lmb reads the status from `TTY_ST`, which the kernel's NMI keeps, never from `$DE01`: reading the chip clears its interrupt, and the kernel's NMI would then take it for RESTORE. When no bit changes (VICE without IP232, as in `make run-tty`), lmb watches DCD as before and the end of a call is found by `NO CARRIER` and the timeouts.

**Redirects.** A 3xx answer with a `Location` is followed, http to https too, up to 3 times. The server has already hung up, so lmb sends no `+++ATH` (the modem, back in command mode, would take it as a command): it drops whatever still arrives until the line has been silent for a second, then dials the new address.

**Timeouts.** About 60 s to connect, 90 s for the server to start its answer (an archive can be slow), and then 30 s of silence after the last data ends the page (`lmb: timed out`, under what came).

| Limit | Value |
|---|---|
| Address (host) | 60 characters |
| URL | 199 characters |
| An href | 160 characters (longer links aren't numbered) |
| A form action | 64 characters |
| Links on a page | 99 |
| Back history | 32 pages, plus the home page |
| Redirects in a row | 3 |
| Search words | 79 characters typed, the URL must still fit 199 |

## Memory usage

lmb is a normal relocatable Breadbin program. The loader gives it a run of 256-byte pages: code, read-only data, BSS (zero-filled), then the arguments.

| Part | Bytes | What |
|---|---|---|
| CODE | 5471 | the program |
| RODATA | 857 | messages, the request, the tag table (185 bytes), entities, attribute names |
| BSS | 1424 | buffers and state, below |
| **Total in RAM** | **7752** | **31 pages**, about a quarter of the 31 KB program pool |
| Zero page | 13 | `ptr`, `sptr` and the nine most used state bytes (besides the system's own, such as `r0` and `r1`) |
| `/bin/lmb` on disk | 7985 | the CX file: the program and its relocation data |

The BSS, largest first:

| Buffer | Bytes | Holds |
|---|---|---|
| `hbuf` | 201 | the href being read, a link record, a URL being resolved or a search |
| `url` | 200 | the address of the page being shown |
| `bpath` | 200 | the page's path, to resolve relative links against |
| `ilo`, `ihi` | 99 + 99 | where each link starts in the link file |
| `cbuf` (`cmd`) | 80 | the line typed at the prompt, then the dial command |
| `ibuf` | 64 | bytes just read from the line |
| `fbuf` | 64 | the action of the open form |
| `phost` | 61 | the proxy, with `-p` |
| `bhost` | 60 | the page's host |
| `obuf` | 48 | a list line |
| `lbuf`, `wbuf` | 41 + 39 | the line and the word being filled |
| `tbuf` | 40 | the title |
| `n_lnk`, `n_bak` | 16 + 16 | the names of the two temp files |
| `key`, `aname`, `vbuf` | 10 + 7 + 8 | a tag or entity name, an attribute name, a method or type value |
| the rest | about 70 | one-byte state: renderer, HTTP, paging, links, timeouts |

The page itself is never stored: each byte goes through the renderer as it arrives. What would not fit in RAM goes to two files in `/tmp` (fast with an REU or GeoRAM, on the boot disk without), both removed when lmb exits:

| File | Holds | Size |
|---|---|---|
| `/tmp/lmb<pid>.lnk` | the hrefs of the page as written, each ending in 0 | up to about 16 KB (99 links of 160 bytes); a few hundred bytes usually |
| `/tmp/lmb<pid>.bak` | 200-byte records: the home page, then a ring of 32 to go back to | up to 6600 bytes |

Only the links' offsets (`ilo`/`ihi`) are in RAM; following link `n` seeks to its offset and reads the href back.

## Code structure

All of lmb is one source file, `src/bin/lmb.s` (about 3100 lines, ca65). It uses the system calls and three library routines (`eprint`, `argn`, `perr`).

### The flow

```
start --> load --> parse --> dial --> request --> receive --> endpage --> prompt
           ^                                                                |
           +------------------ abort (a link, an address, B, H, T) <--------+
```

`load` resets the page state, and `abort` resets the stack and jumps back to it, so following a link from deep inside the prompt is just setting `url` and calling `abort`.

While a page is received, each byte goes down a pipeline of small routines, each a state machine fed one byte at a time:

```
rdat  -> receive -> feed  ->  http  ->  html  ->  emitc -> putch -> flushword -> eline -> screen
(line)   (paging,   (watches  (status,  (tags,    (title   (word     (wrap at       (a line;
          timeouts)  NO       Location, entities, or text)  buffer)   39 columns)    stop after
                     CARRIER) headers)  comments)                                    a screenful)
```

### The sections

| Lines | Routines | What they do |
|---|---|---|
| 1–133 | header, constants, macros | usage notes, limits, tag action codes, `setr0`/`setsp`/`settmo` |
| 134–217 | `start`, `abort` | arguments, the modem check, opening the line and the temp files |
| 218–315 | `load`, `reload`, `endpage`, `cmdloop`, `pgfail` | one page from start to end, and what happens when it fails |
| 316–388 | `quit`, `lerr`, `berr`, `mknames` | closing, removing the temp files, their names from the pid |
| 389–471 | `parse`, `scheme`, `lower` | an address into secure flag, host and path |
| 472–707 | `dial`, `cdetect`, `request`, `receive`, `feed` | the modem call and its carrier bit, the GET request, reading with paging and timeouts, spotting `NO CARRIER` |
| 708–815 | `http`, `redirect` | the status line and headers; following a `Location` |
| 816–1552 | `html`, `tagstart`, `tagc`/`tg1`–`tg9`, `vstart`, `vch`, `tagend`, `doform`, `doinput`, `doa`, `addlink`, `fok`, `closelink`, `lookup` | the HTML renderer: tag names and attributes, what each tag does, links and search boxes |
| 1553–1661 | `entc`, `entout`, `entnum` | entities, named and numeric |
| 1662–1899 | `emitc`, `titlec`, `putch`, `flushword`, `parbreak`, `eline`, `ensure_title` | text out: words, wrapping, paragraphs, the title bar, the pause after a screenful |
| 1900–1931 | `lseek`, `readlink` | the link file |
| 1932–2143 | `resolve`, `norm`, `mkurl` | a relative href against the page: `../`, `./`, `/`, `?`, `#`, schemes |
| 2144–2235 | `pushcur`, `popurl`, `bput`, `bget`, `bseek` | the back file and its ring |
| 2236–2609 | `prompt`, `follow`, `query`, `safe`, `hexd`, `listl`, `prline` | the prompt and its commands, search words, the link list |
| 2610–2785 | `rdat`, `drain`, `nap`, `tick`, `hangif`, `hangnow`, `waitcarrier`, `ncmatch`, `quiet`, `hangup`, `guard` | the line: reading, waiting, ending a call (`hangif` waits for the carrier to go, `hangnow` hangs up at once, `hangup` is the `+++ATH`) |
| 2786–end | RODATA, BSS | strings, `tagtab`, `enttab`, attribute names, buffers |

### How the renderer reads a tag

`html` dispatches on `rst` (text, tag, entity, comment, `<` inside script). Inside a tag, `ts` walks through the tag name, attribute names, `=` and quoted or bare values. The tag name goes into `key` and is looked up in `tagtab` (length, name, action). When a value starts, `vstart` decides from the tag and the attribute name (in `aname`) whether to keep it, and sets `hcap`:

| `hcap` | Kept in | For |
|---|---|---|
| 1 | `hbuf` | `href` of `<a>`, `name` of `<input>` |
| 2 | `fbuf` | `action` of `<form>` |
| 3 | `vbuf` (lower case) | `method` of `<form>`, `type` of `<input>` |

At `>`, `tagend` acts on the tag's action code (`A_A`, `A_BLK`, `A_FORM`, `A_INPUT`, ...).

### Link records

A link is the href as written, followed by 0, appended to the link file. It is resolved only when it is followed or listed. A search box is a record that starts with byte `$01`, then the action, `?` (or `&`), the field name and `=`. `follow` sees the mark, `query` drops it and adds the encoded words, and the result is resolved like any href.