# screenw: direct-to-screen-RAM version with PETSCII mode

`screenw.s` (in `direct/`) keeps its own 40x25 terminal state and draws
into screen RAM (`$0400`) and colour RAM (`$D800`). The KERNAL's CHROUT
is never called, so none of the ANSI features of the original are lost:
scroll regions, insert/delete of lines and characters, auto-wrap on/off,
deferred wrap, the background fill on clear, the own reversed-cell
cursor and the fast full-screen scroll are all as in the original.

## New: two modes

- `mode` 0 = PETSCII (the mode at the start), 1 = ANSI.
- PETSCII mode emulates CHROUT by writing screen and colour RAM itself.
- PETSCII to ANSI is detected from the data: `ESC [`. In PETSCII mode an
  `ESC` is held back; if `[` follows, ANSI starts and the CSI continues.
  Any other byte after the ESC is drawn normally (CHROUT ignores ESC, so
  the ESC itself is dropped).
- Ctrl-A p (`$01`, then `p` or `P`, from the line) toggles between PETSCII
  and ANSI, in either direction and in any state. Ctrl-A followed by any
  other byte is dropped and that byte is handled normally. `ca` byte: the
  last byte was Ctrl-A.
- A switch keeps the screen and the cursor position and starts the new
  mode clean (`reset`, plus `pinit` for PETSCII): colour back to the
  default, reverse off, scroll region full screen, quote and insert mode
  off, link flags cleared, pending ESC dropped.
- Entering ANSI takes the colour in use as the default colour and selects
  the lowercase charset (`$D018` bit 1), which the ANSI tables assume.
- Not implemented: Ctrl-A a (ANSI only) and an optional `a` argument.
  Ctrl-A p is a toggle.

## PETSCII mode: what is emulated

| Code | Behaviour |
|---|---|
| `$20-$7F`, `$A0-$FF` | drawn as screen codes (KERNAL mapping, `$FF` = pi), in the current colour, reversed after `$12`; `$22` toggles quote mode |
| `$0D`, `$8D` | next logical line, column 0; reverse, quote and insert mode off |
| `$11`, `$91`, `$1D`, `$9D` | cursor down, up, right, left; down and right scroll the whole screen at the bottom right, left wraps to the end of the row above, up stops at row 0 |
| `$13`, `$93` | home; clear (filled with the current colour) and home |
| `$14` DEL | deletes the cell left of the cursor, the rest of the row moves left; at column 0 of a linked row it goes back to the end of the row above and blanks that cell |
| `$94` INST | blank cell at the cursor, the rest of the row moves right; insert mode counts the blanks still to be filled |
| `$12`, `$92` | reverse on, off |
| `$90 $05 $1C $9F $9C $1E $1F $9E $81 $95 $96 $97 $98 $99 $9A $9B` | the 16 colours |
| `$0E`, `$8E` | lowercase, uppercase/graphics charset (`$D018`) |
| `$08`, `$09` | lock, unlock that switch (`$0291` bit 7) |
| anything else | ignored, as on the C64 (`$07`, `$0A`, F keys, ...) |

- Quote mode: control codes are shown as reversed graphics instead of acting.
- Insert mode: the same, except DEL, which still works.
- Wrap is immediate, as in the KERNAL: after column 39 the cursor is at
  column 0 of the next row (scrolling at once at the bottom right), and
  the new row is linked to the previous one.
- Logical lines: link flags per row (`lnk`) make CR skip a whole linked
  line and DEL at column 0 go back up. The flags scroll with the screen.

## PETSCII mode: differences from the real KERNAL

- INST and DEL do not reach into the linked row below.
- A scroll never takes a second row to keep a logical line whole; the
  row that reaches the top is simply treated as unlinked.
- `$07` does nothing (no bell), like the C64's CHROUT.
- The ANSI scroll region is ignored in PETSCII mode (the whole screen scrolls).
- The KERNAL's own variables (`$D3`, `$D6`, `$C7`, `$D4`, `$0286`, ...)
  are not updated; the state lives in `row`, `cx`, `rev`, `quote`, `ins`,
  `curcol`. `$0286` is only read at the start for the default colour.
- Still hand-checked only: the file has not been assembled or run here.

### New

- Two modes: PETSCII (every byte goes straight to CHROUT, the mode at the start) and ANSI.
- PETSCII to ANSI is detected from the data: `ESC [`. An `ESC` not followed by `[` is sent to CHROUT as data.
- Ctrl-A p (`$01`, then `p` or `P`, from the line) toggles between PETSCII and ANSI, in either direction and in any state (also in the middle of an ANSI sequence). Ctrl-A followed by any other byte is dropped and that byte is handled normally.
- A switch keeps the screen and the cursor position and starts the new mode clean:
  - to ANSI: the console's current text colour (`$0286`) becomes the default colour, and the ANSI attributes (colours, bold, reverse, saved cursor) are reset; the cursor is made visible;
  - to PETSCII: the console's colour is restored, reverse and quote mode are cleared, a pending ESC or CSI is dropped, and the cursor is made visible.
- `mode` byte: 0 PETSCII, 1 ANSI; `ca` byte: the last byte was Ctrl-A.
- Not implemented: Ctrl-A a (switch to ANSI only) and the optional `a` argument. Ctrl-A p is a toggle, so a BBS cannot force a mode without knowing the current one.