# screenw: ANSI features removed in the CHROUT version

The original `screenw.s` kept its own 40x25 terminal state and drew into
screen RAM (`$0400`) and colour RAM (`$D800`). The new version only uses
CHROUT (plus `PLOT` to place the cursor), so anything that needed direct
access to the screen is gone or reduced.

## Removed completely (sequence is now ignored)

| Sequence | Function | Why it is gone |
|---|---|---|
| `CSI t ; b r` | set scroll region (DECSTBM) | CHROUT only scrolls the whole screen |
| `CSI n L` | insert n lines | needs copying screen rows |
| `CSI n M` | delete n lines | needs copying screen rows |
| `CSI n @` | insert n characters | would need INST, which extends/scrolls logical lines |
| `CSI n P` | delete n characters | same, with DEL |
| `CSI ? 7 h` / `CSI ? 7 l` | auto-wrap on/off | the KERNAL always wraps |

## Reduced

| Feature | Before | Now |
|---|---|---|
| `ESC M` / reverse index | scrolls the region down at the top row | moves up; does nothing on row 0 (no scroll down) |
| `ESC D`, LF, VT, FF (index) | scrolled the scroll region | cursor down (`$11`); the KERNAL scrolls the whole screen at row 24 |
| Line wrap | deferred (the cursor waits in column 40 until the next character) | immediate, done by the KERNAL: a 40-character line followed by CR LF gives an extra blank line |
| Writing column 39 of row 24 | no scroll until the next character | the screen scrolls at once |
| `CSI 2 J`, `CSI J` from the top-left, `ESC c` | filled the screen with blanks in the current background | CHROUT `$93`: clear and home, no background fill |
| `CSI K`, `CSI J`, `CSI X` (erase) | wrote blank cells directly | print spaces with CHROUT and put the cursor back |
| Erasing column 39 | blanked directly | blanked with a DEL trick so nothing scrolls; if only column 39 is erased, it is left alone |
| Erased cell in an ANSI background | reversed space in the background colour | same, except the DEL-blanked column 39 is a plain space |
| Cursor | own reversed cell drawn in screen RAM | the KERNAL's blinking cursor (`$CC`, `$CF`, `$CD`) |
| Cursor save/restore, DSR 6n | own `row`/`cx` variables | read from `$D6` / `$D3` |
| Fast full-screen scroll | unrolled copy loop | the KERNAL's scroll |

## Unchanged

- Control codes: BEL, BS, TAB, LF, VT, FF, CR, CAN/SUB, ESC; DEL moves the cursor left (as in your edited version).
- `ESC 7`, `ESC 8`, `ESC D`, `ESC E`, `ESC c`; `ESC ( ) #` are skipped.
- Cursor movement: `CSI A B C D E F G H f d`, `CSI s`, `CSI u`.
- Colours: `CSI m` with 0 1 7 22 27 30-37 39 40-47 49 90-97 100-107.
- Replies: `CSI 5 n`, `CSI 6 n`, `CSI c`.
- `CSI ? 25 h` / `CSI ? 25 l` (cursor visible/hidden).
- ASCII to PETSCII mapping for bytes `$20`-`$7E`, and the code page 437 table for bytes `$80`-`$FF`.
- Row and column are still clamped to 24 and 39.

## New

- Two modes: PETSCII (every byte goes straight to CHROUT, the mode at the start) and ANSI.
- PETSCII to ANSI is detected from the data: `ESC [`. An `ESC` not followed by `[` is sent to CHROUT as data. There is no way back to PETSCII.
- `mode` byte: 0 PETSCII, 1 ANSI. The Ctrl-A p / Ctrl-A a switch is not implemented, and the optional `a` argument is gone.