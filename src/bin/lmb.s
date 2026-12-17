; lmb: a line mode browser, after CERN's Line Mode Browser (1991)
;
;   lmb [-p] [http[s]://]<address>[/page]
;
; With -p every page comes through the HTTP proxy in /etc/proxy, one line,
; host:port (getproxy): lmb dials the proxy, never the site, and asks for
; the whole address (GET https://host/page). The proxy does the TLS, so https
; works on any modem. Without -p the file is not read.
;
; The network is the Hayes modem line on /dev/ttyS0, as for fetch: lmb
; dials ATDT"<address>:80" (ATDS"<address>:443" for https: the modem does
; the TLS), waits for CONNECT, sends an HTTP/1.0 GET and reads the answer
; until the modem reports NO CARRIER. A 3xx answer with a Location is
; followed (3 times at most): the server hangs up after it, so there is
; no +++ATH (the modem, back in command mode, would take it for a
; command); wait for the carrier to go, drain the modem response, then
; dial the Location.
;
; The carrier: a 6551 shows it on DCD (status bit 5), but VICE's C64/C128
; ACIA with IP232 keeps DCD on and shows the call on DSR (bit 6) instead.
; So dial looks at both before the call and again at CONNECT, and keeps
; the one that came on (cmask): DSR only when DSR alone did, else DCD.
;
; It says it is "LMB/1.0 [Lynx] breadbin". The Lynx is needed: sites for
; old computers look for a known old browser in the User-Agent. FrogFind
; sends a page with no CSS to Lynx and MSIE 5, adds a <style> block for
; an agent it doesn't know, and sends a modern one (Chrome) back to its
; front page.
;
; The page is not kept: each byte goes through the HTML renderer as it
; comes. Tags are dropped, block tags break the text into paragraphs,
; script and style are skipped, entities are decoded, UTF-8 becomes ?,
; and the words are wrapped at 39 columns. A link is shown as its text
; followed by [n].
;
; A search form (a GET form, its first text or search field) is shown as
; [_][n]. Following n asks "Search: " for a line and goes to the form's
; action with ?name=words (space as +, the rest %XX encoded); an empty
; line stays on the page. POST forms and the other fields are skipped.
; In the list of links a field is "[n] ? url".
;
; On a terminal the screen is cleared and the title is shown on the top
; row in reverse, cut or padded to 40 columns. After a screenful lmb
; stops reading the line (RTS flow control holds the rest of the page in
; the modem) and asks:
;
;   #, url, Back, Quit, <RETURN>:    [End] #, url, Back, Quit:
;
;   RETURN  more          n  follow link n     B  back       H  home
;   L       list links    url  go there        Q  quit
;   T       top: this page again, loaded anew
;
; (one letter alone is a command; anything else that isn't a number is a
; URL). While a page loads, its URL is on the top row.
;
; Not on a terminal (a pipe, a file) it prints the whole page, then the
; links as "[n] url", and exits.
;
; The links of the page are kept in /tmp/lmb<pid>.lnk (the hrefs as
; written, each ending in 0; only their offsets are in RAM) and the pages
; in /tmp/lmb<pid>.bak, in records of 200 bytes: the first page (for H),
; then a ring of 32 to go back to. Both files are removed on exit.
;
; The U64 disk's lmb (assembled with UCI) has no modem: the Ultimate opens
; each TCP connection itself (ucinet.s, when the kernel found its command
; interface at boot), a page ends when the server closes it, and a page is
; left by closing it. No https without -p: no Ultimate firmware does TLS.
;
; Exit codes: 0 done, 1 usage, no modem, line or file error, or the first
; page could not be loaded.
;
; vibed by Lenu

.include "../../include/breadbin.inc"
.import eprint, argn, perr
.ifdef UCI
.import uci_open, uci_read, uci_write, uci_close, uci_err
UBUF   = 255            ; read at once from the Ultimate
.endif

TTY_ON = $02A7          ; bit 6 set = a Hayes modem answered AT at boot
PLAIN  = $18            ; bit 4 a WiFi SIXFOUR, bit 3 an Ultimate's
TTY_ST = $02A8          ; the ACIA status, kept up to date by the NMI:
                        ; bit 5 DCD, bit 6 DSR (1 = off). lmb never reads
                        ; the chip itself: that would ack its NMI
DCD_MASK = $20          ; the carrier on a 6551 (SwiftLink, Turbo232)
DSR_MASK = $40          ; the carrier in VICE's C64 ACIA with IP232
GUARD  = 70             ; jiffies of silence around +++ (more than 1 s)
BUFSZ  = 64
STEP   = 5              ; jiffies slept when the line has nothing
DIAL_TICKS = 600        ; about 60 s to connect
REDIR_TICKS = 60       ; about 5 s: the longest wait for the carrier to go
IDLE_TICKS = 300        ; about 30 s of silence after the last data
MAXHOST = 60            ; longest address
MAXURL = 199            ; longest URL (and its buffers hold 200 bytes)
LW     = 39             ; text columns (a 40th would wrap the C64 screen)
PAGE   = 23             ; lines in a screenful, the title included
MAXLINK = 99
HREFMAX = 160           ; longest href kept
FACTMAX = 64            ; longest form action kept
BAKREC = 200            ; a record of the back file
BAKN   = 32             ; records in the back ring (a power of two)

; renderer states
RS_TEXT = 0
RS_TAG  = 1
RS_ENT  = 2
RS_COM  = 3
RS_RAWLT = 4            ; a < inside script or style

; tag actions
A_A     = 1
A_BR    = 2
A_BLK   = 3
A_LI    = 4
A_TITLE = 5
A_RAW   = 6
A_PRE   = 7
A_IMG   = 8
A_CELL  = 9
A_FORM  = 10
A_INPUT = 11

.macro setr0 lbl
        lda #<lbl
        sta r0
        lda #>lbl
        sta r0+1
.endmacro

.macro setsp lbl
        lda #<lbl
        sta sptr
        lda #>lbl
        sta sptr+1
.endmacro

.macro settmo n
        lda #<n
        sta tmolo
        lda #>n
        sta tmohi
.endmacro

.segment "ZEROPAGE"
ptr:    .res 2
sptr:   .res 2

.segment "CODE"
start:  lda #$ff
        sta fd
        sta lfd
        sta bfd
        lda #0
        sta conn
        sta loaded
        sta btop
        sta bcnt
        lda argc
        cmp #2
        bcs @arg
@use:   lda #<s_usage
        ldx #>s_usage
        jsr eprint
        lda #1
        jmp SYS_EXIT
@arg:   lda #1
        jsr argn
        sta ptr
        stx ptr+1
        ldy #0
        sty phlen
        lda (ptr),y         ; -p: through the proxy
        cmp #'-'
        bne @cp
        iny
        lda (ptr),y
        cmp #'p'
        bne @use
        iny
        lda (ptr),y
        bne @use
        lda argc
        cmp #3
        bcc @use
        jsr getproxy
        bcc @prox
        jsr eprint
        lda #1
        jmp SYS_EXIT
@prox:  lda #2
        jsr argn
        sta ptr
        stx ptr+1
        ldy #0
@cp:    lda (ptr),y
        sta url,y
        beq @cpd
        iny
        cpy #MAXURL
        bne @cp
        beq @use            ; too long
@cpd:   jsr parse
        bcs @use
        lda #1
        jsr SYS_ISATTY
        lda #0
        bcs @nt
        lda #1
@nt:    sta inter
.ifdef UCI
        lda TTY_ON          ; the Ultimate's command interface, found at boot
        and #TTY_UCI
        bne @modem
        lda #<s_ucioff
        ldx #>s_ucioff
.else
        bit TTY_ON          ; a modem line only (bit 6 -> V)
        bvs @modem
        lda #<s_nomodem
        ldx #>s_nomodem
.endif
        jsr eprint
        lda #1
        jmp SYS_EXIT
@modem: jsr SYS_GETPID
        jsr mknames
        setr0 n_lnk
        lda #O_RDWR | O_CREAT | O_TRUNC
        jsr SYS_OPEN
        bcc @l1
        jmp lerr
@l1:    sta lfd
        setr0 n_bak
        lda #O_RDWR | O_CREAT | O_TRUNC
        jsr SYS_OPEN
        bcc @b1
        jmp berr
@b1:    sta bfd
        lda #0              ; record 0: the home page
        jsr bput
.ifndef UCI
        setr0 s_dev
        lda #O_RDWR | O_NONBLOCK
        jsr SYS_OPEN
        bcs @derr
        sta fd
        lda #$82            ; the line in binary mode
        ldx fd
        jsr SYS_CONMODE
        bcc @ok
@derr:  ldx #<s_dev         ; "lmb: /dev/ttyS0: message"
        ldy #>s_dev
        jsr perr
        jmp quit1
@ok:    jsr drain
.endif
        tsx                 ; load and the commands come back to here
        stx savesp
        jmp load

; getproxy: /etc/proxy -> phost/phlen. It is host:port up to the first
; space or the end of the line; the port must be there, a scheme or a path
; must not. C set: A/X = the message
getproxy: setr0 s_proxy
        lda #O_RDONLY
        jsr SYS_OPEN
        bcc @o
        lda #<s_nopfile
        ldx #>s_nopfile
        sec
        rts
@o:     pha
        setr0 phost
        lda #MAXHOST+1      ; (one more: too long shows)
        sta r1
        lda #0
        sta r1+1
        pla
        pha
        jsr SYS_READ
        pla
        php
        pha
        lda r1
        sta tmp
        pla
        jsr SYS_CLOSE
        plp
        bcs @bad
        ldx #0
        stx tmp2            ; where the port starts (0: no : yet)
@l:     cpx tmp
        beq @end
        lda phost,x
        cmp #' '+1
        bcc @end
        cmp #'/'
        beq @bad
        cmp #'"'
        beq @bad
        cmp #':'
        beq @col
        ldy tmp2
        beq @n
        cmp #'0'            ; the port: digits
        bcc @bad
        cmp #'9'+1
        bcs @bad
@n:     inx
        cpx #MAXHOST+1
        bcc @l
@bad:   lda #<s_badproxy
        ldx #>s_badproxy
        sec
        rts
@col:   lda tmp2
        bne @bad
        cpx #0
        beq @bad
        inx
        stx tmp2
        bne @l
@end:   lda tmp2
        beq @bad
        cpx tmp2
        beq @bad            ; nothing after the :
        cpx #MAXHOST+1
        bcs @bad
        stx phlen
        clc
        rts

; abort: leave whatever is going on (a page, a prompt) and load url
abort:  ldx savesp
        txs
        jmp load

; ---------------------------------------------------------------------
; load: get url and show it
load:   lda #0
        sta hops
reload: jsr showurl          ; first of all: clear, the destination on top
        jsr hangif
        lda #0
        sta nlinks
        sta lflo
        sta lfhi
        sta inlink
        sta inform
        sta llen
        sta wlen
        sta space
        sta pre
        sta rawm
        sta intitle
        sta tlen
        sta tdone
        sta lines
        sta rst
        sta m
        sta hstate
        sta hcol
        sta hline
        sta hsp
        sta hstat
        sta locl
        sta atend
        lda #1
        sta blank           ; no empty line at the top
        jsr parse
        bcc @ok
        lda #<s_badurl
        ldx #>s_badurl
        jsr eprint
        jmp pgfail
@ok:    jsr dial
        bcc @con
        jsr eprint
        jmp pgfail
@con:   lda #1
        sta conn
        jsr request
        jsr receive
        bcc endpage
        jsr eprint          ; timed out: what came is shown

endpage: jsr flushword
        lda llen
        beq @a
        jsr eline
@a:     jsr ensure_title
        lda #1
        sta loaded
        lda inter
        bne @i
        jsr reflist
        jmp quit0
@i:     lda #1
        sta atend
cmdloop: jsr prompt
        jmp cmdloop

; pgfail: the page could not be had. The first one ends lmb, a later one
; goes back to the prompt (B returns to where we were)
pgfail: lda inter
        beq @q
        lda loaded
        beq @q
        lda #0
        sta nlinks
        lda #1
        sta atend
        jmp cmdloop
@q:     jmp quit1

; showurl: on a terminal, clear the screen and show the URL on the top
; row at once (before the old call is hung up, which takes seconds); the
; title bar replaces it later
showurl: lda inter
        beq @r
        lda #12
        jsr SYS_PUTC
        lda #<url
        ldx #>url
        jsr SYS_STRLEN
        cmp #LW
        bcc @sl
        lda #LW
@sl:    tax
        lda #<url
        ldy #>url
        jsr wr1
        jmp SYS_NEWLINE
@r:     rts

; ---------------------------------------------------------------------
; quit: close and remove everything, exit with 0 (quit0) or 1 (quit1)
quit0:  lda #0
        beq quit
quit1:  lda #1
quit:   sta xcode
        jsr hangif
        lda fd
        cmp #$ff
        beq @a
        lda #$80            ; the line cooked again
        ldx fd
        jsr SYS_CONMODE
        lda fd
        jsr SYS_CLOSE
@a:     lda lfd
        cmp #$ff
        beq @b
        jsr SYS_CLOSE
        setr0 n_lnk
        jsr SYS_UNLINK
@b:     lda bfd
        cmp #$ff
        beq @c
        jsr SYS_CLOSE
        setr0 n_bak
        jsr SYS_UNLINK
@c:     lda xcode
        jmp SYS_EXIT

; file errors: "lmb: /tmp/lmbN.lnk: message", then quit
lerr:   ldx #<n_lnk
        ldy #>n_lnk
        jsr perr
        jmp quit1
berr:   ldx #<n_bak
        ldy #>n_bak
        jsr perr
        jmp quit1

; mknames: A = pid -> n_lnk = /tmp/lmb<pid>.lnk, n_bak = /tmp/lmb<pid>.bak
mknames: ldx #0
        jsr SYS_DECSTR      ; A/X = the digits, Y = how many
        sta sptr
        stx sptr+1
        sty tmp
        ldx #0
@a:     lda s_tmpl,x
        sta n_lnk,x
        sta n_bak,x
        inx
        cpx #8
        bne @a
        ldy #0
@b:     cpy tmp
        beq @c
        lda (sptr),y
        sta n_lnk,x
        sta n_bak,x
        inx
        iny
        bne @b
@c:     ldy #0
@d:     lda s_lnk,y
        sta n_lnk,x
        lda s_bak,y
        sta n_bak,x
        inx
        iny
        cpy #5
        bne @d
        rts

; ---------------------------------------------------------------------
; parse: url -> bsec, bhost/hlen, bpath/plen. C set if it is no address
parse:  setsp url
        jsr scheme
        lda ssec
        sta bsec
        ldx #0
@h:     lda url,y
        beq @he
        cmp #'/'
        beq @he
        cpx #MAXHOST
        bcs @bad
        sta bhost,x
        inx
        iny
        bne @h
@he:    cpx #0
        beq @bad
        stx hlen
        ldx #0
        lda url,y
        bne @p
        lda #'/'            ; no page: the root one
        sta bpath
        inx
        bne @pe
@p:     lda url,y
        beq @pe
        sta bpath,x
        inx
        iny
        bne @p
@pe:    stx plen
        lda #0
        sta bpath,x
        clc
        rts
@bad:   sec
        rts

; scheme: is there http:// or https:// at sptr? C clear: yes, Y = what
; follows, ssec = 1 for https. C set: no, Y = 0, ssec = 0
scheme: lda #0
        sta ssec
        tay
@a:     lda (sptr),y
        jsr lower
        cmp s_http,y
        bne @no
        iny
        cpy #4
        bne @a
        lda (sptr),y
        jsr lower
        cmp #'s'
        bne @b
        inc ssec
        iny
@b:     ldx #0
@c:     lda (sptr),y
        cmp s_css,x
        bne @no
        iny
        inx
        cpx #3
        bne @c
        clc
        rts
@no:    lda #0
        sta ssec
        tay
        sec
        rts

; lower: A in lower case
lower:  cmp #'A'
        bcc @r
        cmp #'Z'+1
        bcs @r
        ora #$20
@r:     rts

; ---------------------------------------------------------------------
.ifdef UCI
; dial: the host (bhost, or the proxy in phost) and its port (its own after
; a ':', else 80) -> uci_open. C clear: connected. C set: A/X = the
; message. No https without -p: no Ultimate firmware does TLS
dial:   ldx #0
        ldy phlen
        beq @site
@pp:    lda phost,x         ; the proxy: host:port (getproxy checked it)
        sta cmd,x
        inx
        dey
        bne @pp
        beq @split
@site:  lda bsec
        beq @sh
        lda #<s_notls
        ldx #>s_notls
        sec
        rts
@sh:    ldy hlen
@hp:    lda bhost,x
        sta cmd,x
        inx
        dey
        bne @hp
@split: lda #0
        sta cmd,x
        sta uport+1
        lda #80
        sta uport
        ldx #0
@f:     lda cmd,x           ; a ':': the port follows
        beq @open
        cmp #':'
        beq @port
        inx
        bne @f
@port:  lda #0
        sta cmd,x           ; the host ends there
        sta uport
@d:     inx
        lda cmd,x
        beq @open
        sec
        sbc #'0'
        cmp #10
        bcc @dg
        lda #<s_badurl
        ldx #>s_badurl
        sec
        rts
@dg:    pha                 ; uport * 10 + the digit
        asl uport
        rol uport+1
        lda uport
        sta tmp
        lda uport+1
        sta tmp2
        asl uport
        rol uport+1
        asl uport
        rol uport+1
        clc
        lda uport
        adc tmp
        sta uport
        lda uport+1
        adc tmp2
        sta uport+1
        pla
        clc
        adc uport
        sta uport
        bcc @d
        inc uport+1
        jmp @d
@open:  setr0 cmd
        lda uport
        ldx uport+1
        jsr uci_open
        bcs @no
        rts
@no:    ldy phlen
        beq @why
        lda #<s_noproxy
        ldx #>s_noproxy
        sec
        rts
@why:   jsr uci_err         ; "lmb: <why>"
        sta ptr
        stx ptr+1
        ldx #0
@e1:    lda s_pre,x
        beq @e2
        sta ebuf,x
        inx
        bne @e1
@e2:    ldy #0
@e3:    lda (ptr),y
        beq @e4
        sta ebuf,x
        inx
        iny
        bne @e3
@e4:    lda #10
        sta ebuf,x
        lda #0
        sta ebuf+1,x
        lda #<ebuf
        ldx #>ebuf
        sec
        rts

.else
; dial: ATDT"<host>:80" CR (ATDS, :443 for https; no port added when the
; address has one) and wait for CONNECT. C clear: connected. C set:
; A/X = the message. cmask is the carrier bit from here on (DCD until
; CONNECT says otherwise). With -p: the proxy, as it is in phost, no TLS
dial:   lda TTY_ST          ; the lines with no call
        sta cidle
        lda #DCD_MASK
        sta cmask
        ldy #4
@pf:    lda s_dial,y
        sta cmd,y
        dey
        bpl @pf
        ldx #5
        lda TTY_ON          ; a WiFi SIXFOUR (UP9600) or an Ultimate's
        and #PLAIN          ; modem: no quotes, no TLS
        sta six
        beq @zi
        dex                 ; (over the quote)
        lda phlen
        bne @hp
        lda bsec
        beq @hh
        lda #<s_notls
        ldx #>s_notls
        sec
        rts
@zi:    lda phlen
        bne @hp
        lda bsec
        beq @hh
        lda #'S'
        sta cmd+3
        bne @hh
@hp:    ldy #0
@pc:    lda phost,y
        sta cmd,x
        inx
        iny
        cpy phlen
        bne @pc
        sty tmp             ; (it has its port)
        jmp @suf
@hh:    ldy #0
        sty tmp
@cp:    lda bhost,y
        cmp #':'
        bne @c2
        inc tmp             ; a port of its own
@c2:    sta cmd,x
        inx
        iny
        cpy hlen
        bne @cp
@suf:   lda six
        beq @zs
        ldy #s_80c - s_80
        lda tmp
        bne @sf
        ldy #s_80n - s_80
        bne @sf
@zs:    ldy #s_q - s_80
        lda tmp
        bne @sf
        ldy #0
        lda bsec
        beq @sf
        ldy #s_443 - s_80
@sf:    lda s_80,y
        sta cmd,x
        inx
        iny
        cmp #13
        bne @sf
        lda #<cmd
        ldy #>cmd
        jsr putp

; the first letter of each line: C is CONNECT (it counts when its line
; ends), N (NO CARRIER, NO ANSWER, NO DIALTONE), B (BUSY) and E (ERROR)
; are failures. The echo of the command starts with A and is ignored.
        settmo DIAL_TICKS
        lda #1
        sta bol
        lda #0
        sta inl
@rd:    jsr rdat
        bcc @got
        cmp #EAGAIN
        bne @lerr
        jsr tick
        bcs @tmo
        jsr nap
        jmp @rd
@lerr:  lda #<s_line
        ldx #>s_line
        sec
        rts
@tmo:   jsr hangup
        jsr quiet
        lda #<s_notime
        ldx #>s_notime
        sec
        rts
@got:   beq @lerr           ; an empty read: the line is gone
        sta n
        ldy #0
@p:     lda ibuf,y
        cmp #13
        beq @eol
        cmp #10
        beq @eol
        ldx inl
        bne @nx
        ldx bol
        beq @nx
        ldx #0
        stx bol
        cmp #'C'
        beq @c
        cmp #'N'
        beq @bad
        cmp #'B'
        beq @bad
        cmp #'E'
        beq @bad
        bne @nx
@c:     lda #1
        sta inl
        bne @nx
@eol:   ldx inl
        bne @conn
        ldx #1
        stx bol
@nx:    iny
        cpy n
        bne @p
        jmp @rd
@bad:   lda #<s_nocon
        ldx #>s_nocon
        ldy phlen
        beq @b1
        lda #<s_noproxy
        ldx #>s_noproxy
@b1:    sec
        rts
@conn:  jsr cdetect
        clc
        rts

; cdetect: which line came on with the call? The bits that were off (1)
; before dialing and are on (0) now; DSR only if DSR alone came on, DCD
; otherwise (both, or neither: no change seen, keep the standard one)
cdetect: lda TTY_ST
        eor #$ff            ; 1 = on now
        and cidle           ; ... and off before the call
        and #DCD_MASK|DSR_MASK
        ldx #DCD_MASK
        cmp #DSR_MASK
        bne @s
        ldx #DSR_MASK
@s:     stx cmask
        rts

.endif

; request: GET <path> HTTP/1.0, Host, User-Agent, Connection: close. A
; proxy gets the scheme and the host before the path
request: lda #<s_get
        ldy #>s_get
        ldx #4
        jsr putp
        lda phlen
        beq @path
        lda #<s_http        ; (s_css follows it)
        ldy #>s_http
        ldx bsec
        bne @tls
        ldx #7
        bne @sch
@tls:   lda #<s_https
        ldy #>s_https
        ldx #8
@sch:   jsr putp
        lda #<bhost
        ldy #>bhost
        ldx hlen
        jsr putp
@path:  lda #<bpath
        ldy #>bpath
        ldx plen
        jsr putp
        lda #<s_host
        ldy #>s_host
        ldx #s_host_n
        jsr putp
        lda #<bhost
        ldy #>bhost
        ldx hlen
        jsr putp
        lda #<s_end
        ldy #>s_end
        ldx #s_end_n
        jmp putp

.ifdef UCI
; receive: the answer, byte by byte through http, until the server closes
; the connection, or silence. C set: timed out, A/X = the message
receive: settmo IDLE_TICKS
@rd:    setr0 ubuf
        lda #UBUF
        sta r1
        lda #0
        sta r1+1
        jsr uci_read
        bcs @end            ; closed: the end of the page
        cmp #0
        bne @got
        jsr tick
        bcs @idle
        jsr nap
        jmp @rd
@got:   sta tot
        settmo IDLE_TICKS
        lda #0
        sta ri
@p:     ldy ri
        lda ubuf,y
        jsr http
        inc ri
        lda ri
        cmp tot
        bne @p
        jmp @rd
@end:   jsr hangif
        clc
        rts
@idle:  jsr hangif
        lda #<s_notime
        ldx #>s_notime
        sec
        rts

.else
; receive: the answer, byte by byte through feed, until NO CARRIER, the
; end of the line or silence. C set: timed out, A/X = the message
receive: lda #0
        sta m
        settmo IDLE_TICKS
@rd:    jsr rdat
        bcc @got
        cmp #EAGAIN
        bne @end            ; the line failed: that is the end
        jsr tick
        bcs @idle
        jsr nap
        jmp @rd
@got:   beq @end            ; an empty read
        sta tot
        settmo IDLE_TICKS
        lda #0
        sta ri
@p:     ldy ri
        lda ibuf,y
        jsr feed
        bcs @nc
        inc ri
        lda ri
        cmp tot
        bne @p
        jmp @rd
@nc:    lda #0              ; the carrier is gone: no hangup needed
        sta conn
        jsr nap             ; the rest of the modem's message must not
        jsr drain           ; stay in the ring
        clc
        rts
@end:   jsr relm
        jsr hangif
        clc
        rts
@idle:  jsr relm
        jsr hangif
        lda #<s_notime
        ldx #>s_notime
        sec
        rts

.endif

; feed: A = a byte from the line. The bytes that may be the start of
; "NO CARRIER" are held back (m of them) until it is known that they are
; not. C set: NO CARRIER
feed:   ldx m
        cmp pat,x
        bne @mis
        inx
        stx m
        cpx #PATLEN
        beq @nc
        clc
        rts
@nc:    sec
        rts
@mis:   sta fch
        jsr relm
        lda fch
        cmp pat
        bne @pass
        lda #1
        sta m
        clc
        rts
@pass:  jsr http
        clc
        rts

; relm: the m bytes held back go on to http
relm:   lda #0
        sta rmx
@l:     ldx rmx
        cpx m
        beq @d
        lda pat,x
        jsr http
        inc rmx
        bne @l
@d:     lda #0
        sta m
        rts

; ---------------------------------------------------------------------
; http: A = a byte of the answer. The status line and the headers are
; read for the status and the Location; the body goes to html
http:   ldx hstate
        beq @hdr
        jmp html
@hdr:   cmp #13
        beq @r
        cmp #10
        beq @eol
        ldx hline
        bne @fld
        ldx hstat           ; status line: the first digit after a space
        bne @inc
        ldx hsp
        bne @dig
        cmp #' '
        bne @inc
        inc hsp
        bne @inc
@dig:   sta hstat
        bne @inc
@fld:   ldx hcol
        cpx #9
        bcs @val
        jsr lower
        cmp s_loc,x         ; "location:"
        beq @inc
        lda #$ff            ; another header
        sta hcol
        rts
@val:   cpx #$ff
        beq @r
        ldx locl            ; the Location's value
        bne @st
        cmp #' '
        beq @r              ; leading spaces
@st:    cpx #MAXURL         ; kept in hbuf: no tag is read before the body
        bcs @r
        sta hbuf,x
        inc locl
        rts
@inc:   inc hcol
@r:     rts
@eol:   lda hcol
        bne @nl
        lda hline
        beq @r              ; an empty line before the status line (the LF
                            ; of CONNECT's CRLF, say): ignore it, or the
                            ; status line would be read as a header
        lda hstat           ; an empty line: the end of the headers
        cmp #'3'
        bne @body
        lda locl
        beq @body
        jmp redirect
@body:  lda #1
        sta hstate
        rts
@nl:    lda #1
        sta hline
        lda #0
        sta hcol
        rts

; redirect: wait for actual carrier loss (cmask off or NO CARRIER in the
; stream) before redialling. Silence alone is insufficient when the
; modem delays disconnect using S10.
redirect: ldx locl
        lda #0
        sta hbuf,x
.ifdef UCI
        jsr hangif          ; this answer is over: close it
.else
        sta wm
        ldy ri              ; the rest of this chunk may already hold
@rest:  iny                 ; the end of the call: look at it first
        cpy tot
        bcs @wc
        lda ibuf,y
        jsr ncmatch         ; keeps Y
        bcc @rest
        bcs @gone           ; "NO CARRIER" seen
@wc:    jsr waitcarrier
        bcc @gone
        jsr hangnow         ; no sign of the carrier going (tty_st is only
        jmp @next           ; refreshed by an NMI, and none comes while RTS
                            ; holds the line): hang up ourselves, +++ATH
                            ; is harmless if the modem is already offline
@gone:  lda #0
        sta conn
        jsr quiet           ; discard the trailing modem result
.endif
@next:  inc hops
        lda hops
        cmp #4
        bcs @many
        jsr resolve
        bcs @long
        ldx savesp
        txs
        jmp reload
@many:  lda #<s_redir
        ldx #>s_redir
        bne @e
@long:  lda #<s_badurl
        ldx #>s_badurl
@e:     jsr eprint
        ldx savesp
        txs
        jmp pgfail

; ---------------------------------------------------------------------
; html: A = a byte of the page
html:   ldx rst
        beq @text
        dex
        bne @n1
        jmp tagc
@n1:    dex
        bne @n2
        jmp entc
@n2:    dex
        bne @n3
        jmp comc
@n3:    cmp #'/'            ; RS_RAWLT: </ ends script or style?
        bne @nraw
        jsr tagstart
        lda #1
        sta tclose
        sta ts
        rts
@nraw:  lda #RS_TEXT
        sta rst
        rts
@text:  cmp #'<'
        bne @t1
        ldx rawm
        beq @tg
        lda #RS_RAWLT
        sta rst
        rts
@tg:    jmp tagstart
@t1:    ldx rawm
        bne @r              ; the text of script or style
        cmp #'&'
        bne @t2
        lda #RS_ENT
        sta rst
        lda #0
        sta klen
@r:     rts
@t2:    jmp emitc

; comc: inside <!-- -->
comc:   cmp #'-'
        bne @n
        inc dcnt
        bne @r
        dec dcnt
@r:     rts
@n:     cmp #'>'
        bne @z
        lda dcnt
        cmp #2
        bcc @z
        lda #RS_TEXT
        sta rst
@z:     lda #0
        sta dcnt
        rts

; tagstart: a < was seen
tagstart: lda #RS_TAG
        sta rst
        lda #0
        sta ts
        sta klen
        sta tclose
        sta alen
        sta hhas
        sta hcap
        sta fhas
        sta fovf
        sta vlen
        rts

; tagc: A = a byte inside a tag. ts: 0 start, 1 name, 2 between
; attributes, 3 attribute name, 4 after it, 5 value start, 6 quoted
; value, 7 unquoted value, 8 skip to >, 9 after <!
tagc:   sta ch
        ldx ts
        bne tg1
        cmp #'/'
        bne @s1
        inc tclose
        lda #1
        sta ts
        rts
@s1:    cmp #'!'
        bne @s2
        lda #9
        sta ts
        lda #0
        sta bangn
        rts
@s2:    lda #1
        sta ts
        lda ch
        jmp tgname
tg1:    dex
        bne tg2
tgname: cmp #'>'
        bne @a
        jmp tagend
@a:     cmp #'/'
        beq @sp
        cmp #' '+1
        bcs @nm
@sp:    lda #2
        sta ts
        rts
@nm:    jsr lower
        ldx klen
        cpx #8
        bcs @long
        sta key,x
        inc klen
        rts
@long:  lda #9              ; no tag that long is known
        sta klen
        rts
tg2:    dex
        bne tg3
        cmp #'>'
        bne @a
        jmp tagend
@a:     cmp #'/'
        beq @r
        cmp #' '+1
        bcc @r
        lda #0
        sta alen
        lda #3
        sta ts
        lda ch
        jmp anc
@r:     rts
tg3:    dex
        bne tg4
        cmp #'='
        bne @a
        lda #5
        sta ts
        rts
@a:     cmp #'>'
        bne @b
        jmp tagend
@b:     cmp #' '+1
        bcs anc
        lda #4
        sta ts
        rts
anc:    jsr lower           ; a letter of an attribute name
        ldx alen
        cpx #6
        bcs @l
        sta aname,x
        inc alen
        rts
@l:     lda #7              ; no attribute that long is wanted
        sta alen
        rts
tg4:    dex
        bne tg5
        cmp #' '+1
        bcc @r
        cmp #'='
        bne @a
        lda #5
        sta ts
@r:     rts
@a:     cmp #'>'
        bne @b
        jmp tagend
@b:     lda #0              ; an attribute without a value, then this one
        sta alen
        lda #3
        sta ts
        lda ch
        jmp anc
tg5:    dex
        bne tg6
        cmp #' '+1
        bcc @r
        cmp #'>'
        bne @a
        jmp tagend
@a:     cmp #'"'
        beq @q
        cmp #$27
        beq @q
        lda #7
        sta ts
        jsr vstart
        lda ch
        jmp vch
@q:     sta quote
        lda #6
        sta ts
        jmp vstart
@r:     rts
tg6:    dex
        bne tg7
        cmp quote
        beq @e
        jmp vch
@e:     lda #2
        sta ts
        rts
tg7:    dex
        bne tg8
        cmp #' '+1
        bcs @a
        lda #2
        sta ts
        rts
@a:     cmp #'>'
        bne @b
        jmp tagend
@b:     jmp vch
tg8:    dex
        bne tg9
        cmp #'>'
        bne @r
        lda #RS_TEXT
        sta rst
@r:     rts
tg9:    cmp #'-'            ; after <!: -- starts a comment
        bne @a
        inc bangn
        lda bangn
        cmp #2
        bne @r
        lda #RS_COM
        sta rst
        lda #0
        sta dcnt
@r:     rts
@a:     cmp #'>'
        beq @e
        lda #8              ; <!DOCTYPE ...>
        sta ts
        rts
@e:     lda #RS_TEXT
        sta rst
        rts

; vstart: an attribute value starts: is it one that is kept? hcap: 1 the
; href of an <a> or the name of an <input> (-> hbuf), 2 the action of a
; <form> (-> fbuf), 3 the method of a <form> or the type of an <input>
; (-> vbuf, in lower case)
vstart: lda #0
        sta hcap
        lda tclose
        bne @r
        setsp tagtab
        jsr lookup          ; the tag's action tells which tag it is
        cmp #A_A
        beq @a
        cmp #A_FORM
        beq @f
        cmp #A_INPUT
        bne @r
        ldx #an_type - s_an
        jsr attris
        beq @v
        ldx #an_name - s_an
        jsr attris
        beq @h
@r:     rts
@a:     ldx #an_href - s_an
        jsr attris
        bne @r
@h:     lda #0
        sta hl
        sta hovf
        lda #1
        sta hhas
        bne @set
@f:     ldx #an_action - s_an
        jsr attris
        bne @fm
        lda #0
        sta flen
        lda #1
        sta fhas
        lda #2
        bne @set
@fm:    ldx #an_method - s_an
        jsr attris
        bne @r
@v:     lda #0
        sta vlen
        lda #3
@set:   sta hcap
        rts

; attris: is the attribute name (aname, alen) the one at s_an+X (length,
; name)? Z set: yes. vis: the same for the value in vbuf
attris: lda s_an,x
        cmp alen
        bne @r
        sta tmp
        ldy #0
@c:     lda s_an+1,x
        cmp aname,y
        bne @r
        inx
        iny
        cpy tmp
        bne @c
@r:     rts
vis:    lda s_an,x
        cmp vlen
        bne @r
        sta tmp
        ldy #0
@c:     lda s_an+1,x
        cmp vbuf,y
        bne @r
        inx
        iny
        cpy tmp
        bne @c
@r:     rts

; vch: A = a byte of an attribute value: kept where hcap says
vch:    ldx hcap
        beq @r
        dex
        bne @nh
        ldx hl
        cpx #HREFMAX
        bcs @ov
        sta hbuf,x
        inc hl
        rts
@ov:    lda #1
        sta hovf
        rts
@nh:    dex
        bne @v
        ldx flen
        cpx #FACTMAX
        bcs @fo
        sta fbuf,x
        inc flen
        rts
@fo:    lda #1
        sta fovf
        rts
@v:     ldx vlen
        cpx #8
        bcs @r
        jsr lower
        sta vbuf,x
        inc vlen
@r:     rts

; tagend: the > of a tag: act on it
tagend: lda #RS_TEXT
        sta rst
        setsp tagtab
        jsr lookup          ; A = the action, 0 = none
        bcc @fnd
        lda klen            ; h1 to h6
        cmp #2
        bne @no
        lda key
        cmp #'h'
        bne @no
        lda key+1
        cmp #'1'
        bcc @no
        cmp #'7'
        bcs @no
        lda #A_BLK
        bne @fnd
@no:    lda #0
@fnd:   ldx rawm
        beq @norm
        cmp #A_RAW          ; inside script or style only its end counts
        bne @r
        ldx tclose
        beq @r
        lda #0
        sta rawm
@r:     rts
@norm:  cmp #A_A
        bne @n2
        jmp doa
@n2:    cmp #A_BR
        bne @n3
        jsr flushword
        jmp eline
@n3:    cmp #A_BLK
        bne @n4
        jmp parbreak
@n4:    cmp #A_LI
        bne @n5
        lda tclose
        bne @r
        jsr flushword
        lda llen
        beq @li
        jsr eline
@li:    lda #'*'
        jsr putch
        jsr flushword
        lda #1
        sta space
        rts
@n5:    cmp #A_TITLE
        bne @n6
        lda tclose
        bne @tc
        lda tdone
        bne @r
        lda #1
        sta intitle
        rts
@tc:    jmp ensure_title
@n6:    cmp #A_RAW
        bne @n7
        lda tclose
        bne @r
        lda #1
        sta rawm
        rts
@n7:    cmp #A_PRE
        bne @n8
        jsr parbreak
        lda tclose
        eor #1
        and #1
        sta pre
        rts
@n8:    cmp #A_IMG
        bne @n9
        jsr flushword
        lda #1
        sta space
        ldx #0
@im:    stx tmp
        lda s_image,x
        jsr putch
        ldx tmp
        inx
        cpx #7
        bne @im
        jsr flushword
        lda #1
        sta space
        rts
@n9:    cmp #A_CELL
        bne @n10
        lda tclose
        bne @r2
        jsr flushword
        lda #1
        sta space
@r2:    rts
@n10:   cmp #A_FORM
        bne @n11
        jmp doform
@n11:   cmp #A_INPUT
        bne @r2
        jmp doinput

; doform: <form ...> or </form>. A form sent with GET (no method, or
; method=get) opens: its action (the page itself when it has none) is
; kept in fbuf for its first text field
doform: jsr parbreak
        lda #0
        sta inform
        lda tclose
        bne @r
        lda fovf            ; an action too long to keep
        bne @r
        lda vlen
        beq @get
        ldx #an_get - s_an
        jsr vis
        bne @r              ; POST: lmb can't send it
@get:   lda fhas
        bne @ok
        ldx #0              ; no action: the page itself
@cp:    lda bpath,x
        beq @cpd
        cpx #FACTMAX
        bcs @r
        sta fbuf,x
        inx
        bne @cp
@cpd:   stx flen
@ok:    inc inform
@r:     rts

; doinput: <input ...>. The first text field of an open form, with a
; name, becomes a numbered link shown as [_][n]. Its record in the link
; file: $01, the action, ? (& when the action has one), name=, then 0
doinput: lda inform
        beq @x
        lda vlen            ; no type, text or search
        beq @tx
        ldx #an_text - s_an
        jsr vis
        beq @tx
        ldx #an_search - s_an
        jsr vis
        bne @x
@tx:    lda hhas
        beq @x
        lda hovf
        bne @x
        lda hl
        beq @x
        clc
        adc flen
        cmp #HREFMAX-3+1    ; the whole record fits an href
        bcc @fit
@x:     rts
@fit:   ;
        lda flen            ; the name moves flen+2 to the right
        clc
        adc #2
        sta tmp
        ldx hl
@mv:    txa
        beq @mvd
        dex
        txa
        clc
        adc tmp
        tay
        lda hbuf,x
        sta hbuf,y
        jmp @mv
@mvd:   lda #1              ; the mark of a field
        sta hbuf
        lda #'?'
        sta tmp2
        ldx #0
@ac:    cpx flen
        beq @acd
        lda fbuf,x
        sta hbuf+1,x
        cmp #'?'
        bne @a2
        lda #'&'
        sta tmp2
@a2:    inx
        bne @ac
@acd:   lda tmp2
        sta hbuf+1,x
        lda tmp
        clc
        adc hl
        tax
        lda #'='
        sta hbuf,x
        inx
        stx hl
        lda #0
        sta hbuf,x
        sta inform          ; one field a form
        jsr closelink       ; an open link gets its [n] first
        jsr addlink
        bcs @r
        lda #'['
        jsr outc
        lda #'_'
        jsr outc
        lda #']'
        jsr outc
        lda nlinks          ; then [n]
        sta inlink
        jmp closelink
@r:     rts

; doa: <a ...> or </a>
doa:    jsr closelink
        lda tclose
        bne @r
        lda hhas
        beq @r
        lda hovf
        bne @r
        ldx hl
        beq @r
        lda #0
        sta hbuf,x
        jsr fok
        bcs @r
        jsr addlink
        bcs @r
        lda nlinks
        sta inlink
@r:     rts

; addlink: the href in hbuf (hl bytes and its 0) -> the end of the link
; file, as link nlinks+1. C set: no room for more links
addlink: lda nlinks
        cmp #MAXLINK
        bcs @r
        ldx nlinks          ; its offset: the end of the link file
        lda lflo
        sta ilo,x
        sta r0
        lda lfhi
        sta ihi,x
        sta r0+1
        jsr lseek
        setr0 hbuf          ; the href and its 0
        ldx hl
        inx
        stx r1
        lda #0
        sta r1+1
        lda lfd
        jsr SYS_WRITE
        bcs @err
        lda r1              ; hl+1 bytes written, or the disk is full
        sec
        sbc #1
        cmp hl
        bne @full
        lda r1
        clc
        adc lflo
        sta lflo
        bcc @n
        inc lfhi
@n:     inc nlinks
        clc
@r:     rts
@full:  lda #ENOSPC
@err:   jmp lerr

; fok: can the href in hbuf be followed? C clear: yes. Not: #..., and
; any scheme but http and https (mailto:, javascript:, ...)
fok:    lda hbuf
        cmp #'#'
        beq @no
        ldy #0
@s:     lda hbuf,y
        beq @ok
        cmp #':'
        beq @col
        cmp #'/'
        beq @ok
        cmp #'?'
        beq @ok
        cmp #'#'
        beq @ok
        iny
        bne @s
@col:   cpy #4
        beq @ch
        cpy #5
        bne @no
        lda hbuf+4
        jsr lower
        cmp #'s'
        bne @no
@ch:    ldx #3
@c:     lda hbuf,x
        jsr lower
        cmp s_http,x
        bne @no
        dex
        bpl @c
@ok:    clc
        rts
@no:    sec
        rts

; closelink: the end of a numbered link: [n] after its text
closelink: lda inlink
        beq @r
        lda wlen
        bne @g
        lda #0              ; glue it to the last word
        sta space
@g:     lda #'['
        jsr outc
        lda inlink
        ldx #0
@t:     cmp #10
        bcc @o
        sbc #10
        inx
        bne @t
@o:     sta tmp2
        txa
        beq @u
        ora #'0'
        jsr outc
@u:     lda tmp2
        ora #'0'
        jsr outc
        lda #']'
        jsr outc
        lda #0
        sta inlink
@r:     rts

; lookup: is key/klen in the table at sptr (length, name, value; 0 ends
; it)? C clear: A = its value. C set: A = 0
lookup: ldy #0
@e:     lda (sptr),y
        beq @none
        sta tmp
        iny
        sty tmp2            ; where the name starts
        ldx #0
        cmp klen
        bne @nx
@c:     lda (sptr),y
        cmp key,x
        bne @nx
        iny
        inx
        cpx tmp
        bne @c
        lda (sptr),y
        clc
        rts
@nx:    lda tmp2
        clc
        adc tmp
        tay
        iny                 ; past the value
        bne @e
@none:  lda #0
        sec
        rts

; ---------------------------------------------------------------------
; entc: A = a byte of an entity (after &)
entc:   cmp #';'
        beq @end
        sta ch
        cmp #'#'
        beq @st
        cmp #'0'
        bcc @bad
        cmp #'9'+1
        bcc @st
        ora #$20
        cmp #'a'
        bcc @bad
        cmp #'z'+1
        bcs @bad
        lda ch
@st:    ldx klen
        cpx #8
        bcs @bad
        sta key,x
        inc klen
        rts
@bad:   lda #RS_TEXT        ; no entity: & and what came, then this byte
        sta rst
        jsr entraw
        lda ch
        jmp html
@end:   lda #RS_TEXT
        sta rst
        lda key
        cmp #'#'
        beq @num
        setsp enttab
        jsr lookup
        bcc entout
        jsr entraw          ; unknown: as it was
        lda #';'
        jmp emitc
@num:   jsr entnum
        ; fall through
entout: ldx intitle
        beq @a
        jmp titlec
@a:     ; fall through
outc:   ldx pre
        beq @w
        jmp putpre
@w:     jmp putch

; entraw: & and the bytes of the entity, as text
entraw: lda #'&'
        jsr emitc
        lda #0
        sta ei
@l:     ldx ei
        cpx klen
        beq @r
        lda key,x
        jsr emitc
        inc ei
        bne @l
@r:     rts

; entnum: &#NNN; -> A = the character (? when not printable ASCII)
entnum: lda #0
        sta val
        sta big
        ldx #1
@l:     cpx klen
        beq @d
        lda key,x
        sec
        sbc #'0'
        cmp #10
        bcs @q              ; &#x...; and the like
        sta tmp
        lda val
        cmp #26
        bcs @big
        asl
        sta tmp2
        asl
        asl
        clc
        adc tmp2
        adc tmp
        bcs @big
        sta val
        bcc @n
@big:   lda #1
        sta big
@n:     inx
        bne @l
@d:     lda big
        bne @q
        lda val
        cmp #160            ; a no-break space
        beq @sp
        cmp #' '
        bcc @q
        cmp #127
        bcs @q
        rts
@sp:    lda #' '
        rts
@q:     lda #'?'
        rts

; ---------------------------------------------------------------------
; emitc: A = a character of text (not of a tag)
emitc:  ldx intitle
        beq @txt
        jmp titlec
@txt:   cmp #$80
        bcc @asc
        cmp #$c0
        bcc @r              ; the rest of a UTF-8 sequence
        lda #'?'
        jmp outc
@asc:   cmp #' '+1
        bcs @vis
        ldx pre
        bne @pre
        jsr flushword       ; white space
        lda #1
        sta space
@r:     rts
@pre:   cmp #10
        bne @p2
        jsr flushword
        jmp eline
@p2:    cmp #9
        bne @p3
        lda #' '
@p3:    cmp #' '
        bne @r
        jmp putpre
@vis:   cmp #127
        beq @r
        jmp outc

; titlec: A = a character of the title
titlec: ldx tdone
        bne @r              ; the bar is already shown
        cmp #$80
        bcc @asc
        cmp #$c0
        bcc @r
        lda #'?'
@asc:   cmp #' '+1
        bcs @add
        ldx tlen            ; white space: one space, not at the start
        beq @r
        lda tbuf-1,x
        cmp #' '
        beq @r
        lda #' '
@add:   ldx tlen
        cpx #40
        bcs @r
        sta tbuf,x
        inc tlen
@r:     rts

; putch: A = a character of a word
putch:  ldx wlen
        cpx #LW
        bcc @ok
        pha                 ; a word as long as a line: break it
        jsr flushword
        pla
        ldx wlen
@ok:    sta wbuf,x
        inc wlen
        rts

; putpre: A = a character in <pre>: straight to the line
putpre: pha
        jsr flushword
        ldx llen
        cpx #LW
        bcc @ok
        jsr eline
@ok:    pla
        ldx llen
        sta lbuf,x
        inc llen
        rts

; flushword: the word goes on the line (with a space before it if one
; was seen), or on a new line if it doesn't fit
flushword: lda wlen
        bne @go
        rts
@go:    ldx #0
        lda space
        beq @n
        lda llen
        beq @n
        inx
@n:     stx tmp
        lda llen
        clc
        adc tmp
        adc wlen
        cmp #LW+1
        bcc @fits
        jsr eline
        lda #0
        sta tmp
@fits:  ldx llen
        lda tmp
        beq @cp
        lda #' '
        sta lbuf,x
        inx
@cp:    ldy #0
@c:     lda wbuf,y
        sta lbuf,x
        inx
        iny
        cpy wlen
        bne @c
        stx llen
        lda #0
        sta wlen
        sta space
        rts

; parbreak: end the line, then one empty line
parbreak: jsr flushword
        lda llen
        beq @e
        jsr eline
@e:     lda blank
        bne @r
        jsr eline
@r:     lda #0
        sta space
        rts

; eline: the line -> stdout. On a terminal, a screenful asks first
eline:  jsr ensure_title
        ldx llen
        lda #10
        sta lbuf,x
        inx
        stx r1
        lda #0
        sta r1+1
        setr0 lbuf
        lda #1
        jsr SYS_WRITE
        ldx #1
        lda llen
        beq @b
        dex
@b:     stx blank
        lda #0
        sta llen
        lda inter
        beq @r
        inc lines
        lda lines
        cmp #PAGE
        bcc @r
        lda #0
        sta atend
        jmp prompt
@r:     rts

; ensure_title: show the title once: on a terminal as a reverse bar of
; 40 columns on the top row; else as a plain line. No title: the address
ensure_title: lda tdone
        beq @go
        rts
@go:    lda #1
        sta tdone
        lda #0
        sta intitle
        ldx tlen
        beq @addr
@trim:  lda tbuf-1,x        ; no space at the end
        cmp #' '
        bne @have
        dex
        bne @trim
        beq @addr
@addr:  ldy #0              ; the address: host and page
@h:     cpx #40
        bcs @have
        lda bhost,y
        sta tbuf,x
        inx
        iny
        cpy hlen
        bne @h
        ldy #0
@pp:    cpx #40
        bcs @have
        lda bpath,y
        beq @have
        sta tbuf,x
        inx
        iny
        bne @pp
@have:  stx tlen
        lda inter
        bne @bar
        lda #<tbuf
        ldy #>tbuf
        ldx tlen
        jsr wr1
        jmp SYS_NEWLINE
@bar:   ldx tlen
        lda #' '
@pd:    cpx #40
        bcs @w
        sta tbuf,x
        inx
        bne @pd
@w:     lda #<s_rvon
        ldy #>s_rvon
        ldx #6
        jsr wr1
        lda #<tbuf
        ldy #>tbuf
        ldx #40
        jsr wr1
        lda #<s_rvoff       ; reverse off, cursor to row 1, column 0
        ldy #>s_rvoff
        ldx #s_rvoff_n
        jsr wr1
        lda #1
        sta lines
        rts

; wr1: X bytes at A/Y -> stdout
wr1:    sta r0
        sty r0+1
        stx r1
        lda #0
        sta r1+1
        lda #1
        jmp SYS_WRITE

; ---------------------------------------------------------------------
; the link file: each href ends in 0; ilo/ihi hold where each starts

; lseek: the link file to r0/r0+1
lseek:  lda #0
        sta r1
        ldy #SEEK_SET
        lda lfd
        jsr SYS_SEEK
        bcs lerrj
        rts
lerrj:  jmp lerr

; readlink: A = a link number (1..nlinks) -> its href in hbuf
readlink: tax
        lda ilo-1,x
        sta r0
        lda ihi-1,x
        sta r0+1
        jsr lseek
        setr0 hbuf
        lda #HREFMAX+1
        sta r1
        lda #0
        sta r1+1
        lda lfd
        jsr SYS_READ
        bcs lerrj
        lda #0
        sta hbuf+HREFMAX+1
        rts

; ---------------------------------------------------------------------
; resolve: the href in hbuf, against the page (bsec, bhost, bpath) ->
; url. A fragment (#...) is dropped, &amp; becomes &. C set: too long
resolve: setsp hbuf
        jsr scheme
        bcs @rel
        ldx #0              ; http(s)://...: as it is
        ldy #0
        jmp cpyh
@rel:   ldx #0
        jsr putscheme
        lda hbuf
        cmp #'/'
        bne @dir
        lda hbuf+1
        cmp #'/'
        bne @abs
        ldy #2              ; //host/page
        jmp cpyh
@abs:   jsr puthost         ; /page
        stx pst
        ldy #0
        jsr cpyh
        bcs @r
        jmp norm
@dir:   jsr puthost         ; page: next to this one
        stx pst
        ldy #0
        sty tmp
@ls:    lda bpath,y         ; tmp = after the last / of bpath
        beq @lsd
        iny
        cmp #'/'
        bne @ls
        sty tmp
        beq @ls
        bne @ls
@lsd:   ldy #0
@cd:    cpy tmp
        beq @hr
        lda bpath,y
        sta url,x
        inx
        iny
        bne @cd
@hr:    ldy #0
        jsr cpyh
        bcs @r
        jmp norm
@r:     rts

; putscheme: http:// or https:// (the page's) -> url at X
putscheme: ldy #0
@s1:    lda s_http,y
        sta url,x
        inx
        iny
        cpy #4
        bne @s1
        lda bsec
        beq @s2
        lda #'s'
        sta url,x
        inx
@s2:    ldy #0
@s3:    lda s_css,y
        sta url,x
        inx
        iny
        cpy #3
        bne @s3
        rts

; puthost: bhost -> url at X
puthost: ldy #0
@h:     lda bhost,y
        sta url,x
        inx
        iny
        cpy hlen
        bne @h
        rts

; cpyh: hbuf from Y -> url from X, until its end or #. C set: too long
cpyh:   lda hbuf,y
        beq @e
        cmp #'#'
        beq @e
        cmp #'&'
        bne @st
        lda hbuf+1,y
        cmp #'a'
        bne @amp
        lda hbuf+2,y
        cmp #'m'
        bne @amp
        lda hbuf+3,y
        cmp #'p'
        bne @amp
        lda hbuf+4,y
        cmp #';'
        bne @amp
        iny
        iny
        iny
        iny
@amp:   lda #'&'
@st:    cpx #MAXURL
        bcs @ov
        sta url,x
        inx
        iny
        bne cpyh
@e:     lda #0
        sta url,x
        clc
        rts
@ov:    sec
        rts

; norm: the path of url (from pst) without its /./ and /../
norm:   lda pst
        sta ni
        sta no
@l:     ldx ni
        lda url,x
        beq @end
        cmp #'?'
        beq @rest
        cmp #'/'
        bne @cp
        lda url+1,x
        cmp #'.'
        bne @cp
        lda url+2,x
        jsr endseg
        bne @dd
        inc ni              ; /. : dropped, the / stays
        inc ni
        jmp @l
@dd:    lda url+2,x
        cmp #'.'
        bne @cp
        lda url+3,x
        jsr endseg
        bne @cp
        lda ni              ; /.. : back to the / before the last part
        clc
        adc #3
        sta ni
        ldx no
@bk:    cpx pst
        beq @bs
        dex
        lda url,x
        cmp #'/'
        bne @bk
@bs:    stx no
        jmp @l
@cp:    ldx ni
        lda url,x
        ldx no
        sta url,x
        inc ni
        inc no
        jmp @l
@rest:  ldx ni              ; ?query: as it is
        lda url,x
        ldx no
        sta url,x
        cmp #0              ; (ldx changed Z: test the byte itself)
        beq @end2
        inc ni
        inc no
        bne @rest
@end:   ldx no
        cpx pst
        bne @z
        lda #'/'            ; nothing left: the root
        sta url,x
        inx
@z:     lda #0
        sta url,x
@end2:  clc
        rts

; endseg: Z set if A ends a path part (/, ? or the end)
endseg: cmp #'/'
        beq @r
        cmp #'?'
        beq @r
        cmp #0
@r:     rts

; mkurl: url = the page's own address again (resolve and the link list
; use url)
mkurl:  ldx #0
        jsr putscheme
        jsr puthost
        ldy #0
@p:     cpx #MAXURL
        bcs @e
        lda bpath,y
        beq @e
        sta url,x
        inx
        iny
        bne @p
@e:     lda #0
        sta url,x
        rts

; ---------------------------------------------------------------------
; the back file: record 0 is the home page, then a ring of BAKN records
; (1 to BAKN); btop is the next free one, bcnt how many are kept

; pushcur: the page shown -> the ring
pushcur: jsr mkurl
        lda btop
        jsr bputr
        lda btop
        clc
        adc #1
        and #BAKN-1
        sta btop
        lda bcnt
        cmp #BAKN
        bcs @r
        inc bcnt
@r:     rts

; popurl: url = the last one pushed. C set: none
popurl: lda bcnt
        bne @go
        sec
        rts
@go:    dec bcnt
        lda btop
        sec
        sbc #1
        and #BAKN-1
        sta btop
        jsr bgetr
        clc
        rts

; bput: A = a record: url -> there (bputr: A = a ring slot)
bputr:  clc
        adc #1
bput:   jsr bseek
        jsr burl
        jsr SYS_WRITE
        bcs @err
        lda r1
        cmp #BAKREC
        beq @r
        lda #ENOSPC
@err:   jmp berr
@r:     rts

; bget: A = a record -> url (bgetr: A = a ring slot)
bgetr:  clc
        adc #1
bget:   jsr bseek
        jsr burl
        jsr SYS_READ
        bcs @err
        lda #0
        sta url+MAXURL
        rts
@err:   jmp berr

; burl: r0/r1 = url, BAKREC bytes; A = the back file
burl:   setr0 url
        lda #BAKREC
        sta r1
        lda #0
        sta r1+1
        lda bfd
        rts

; bseek: A = a record -> the back file there
bseek:  tax
        lda #0
        sta r0
        sta r0+1
        sta r1
        cpx #0
        beq @go
@m:     lda r0
        clc
        adc #BAKREC
        sta r0
        bcc @n
        inc r0+1
@n:     dex
        bne @m
@go:    ldy #SEEK_SET
        lda bfd
        jsr SYS_SEEK
        bcs @err
        rts
@err:   jmp berr

; ---------------------------------------------------------------------
; prompt: ask what next. Mid-page (atend 0) RETURN comes back here for
; more; at the end of the page RETURN asks again
prompt: lda #1             ; something is on screen: a page that
        sta loaded          ; fails from here goes back to the prompt
        ldx #0
        lda atend
        beq @p2
        ldy #0
@e:     lda s_endp,y
        beq @p2
        sta obuf,x
        inx
        iny
        bne @e
@p2:    ldy #0
@bq:    lda s_bq,y
        beq @p3
        sta obuf,x
        inx
        iny
        bne @bq
@p3:    lda atend
        bne @p4
        ldy #0
@rt:    lda s_ret,y
        beq @p4
        sta obuf,x
        inx
        iny
        bne @rt
@p4:    lda #':'
        sta obuf,x
        inx
        lda #' '
        sta obuf,x
        inx
        lda #<obuf
        ldy #>obuf
        jsr wr1
        setr0 cbuf          ; the answer: a line
        lda #79
        sta r1
        lda #0
        sta r1+1
        lda #0
        jsr SYS_READ
        bcs @q
        ldx r1
        bne @got
@q:     jmp quit0           ; end of input (CTRL-D)
@got:   lda #0
        sta cbuf,x
        dex
        lda cbuf,x
        cmp #10
        bne @sk0
        lda #0
        sta cbuf,x
@sk0:   ldy #0
@sk:    lda cbuf,y
        cmp #' '
        bne @c
        iny
        bne @sk
@c:     cmp #0
        bne @c1
        lda atend           ; RETURN
        beq @more
        jmp prompt
@more:  lda #0
        sta lines
        rts
@c1:    cmp #'0'
        bcc @let
        cmp #'9'+1
        bcs @let
        tya                 ; a link number
        clc
        adc #<cbuf
        pha
        lda #>cbuf
        adc #0
        tax
        pla
        jsr SYS_PARSEDEC
        bcc @pk
        jmp @url            ; not a number (9gag.com): a URL
@pk:    cpx #0
        bne @nol
        cmp #0
        beq @nol
        cmp nlinks
        beq @ok
        bcs @nol
@ok:    jmp follow
@nol:   lda #<s_nolink
        ldx #>s_nolink
        jsr eprint
        jmp prompt
@let:   ldx cbuf+1,y
        bne @url
        jsr lower
        cmp #'q'
        bne @l1
        jmp quit0
@l1:    cmp #'b'
        bne @l2
        jsr popurl
        bcs @nob
        jmp abort
@nob:   lda #<s_noback
        ldx #>s_noback
        jsr eprint
        jmp prompt
@l2:    cmp #'h'
        bne @l3
        jsr pushcur
        lda #0
        jsr bget
        jmp abort
@l3:    cmp #'t'
        bne @l4
        jsr mkurl           ; T: this page again, from the top
        jmp abort
@l4:    cmp #'l'
        bne @huh
        jsr listl
        jmp prompt
@url:   sty tmp             ; a URL: go there
        jsr pushcur
        ldy tmp
        ldx #0
@gc:    lda cbuf,y
        sta url,x
        beq @gd
        inx
        iny
        cpx #MAXURL
        bne @gc
        lda #0
        sta url,x
@gd:    jmp abort
@huh:   lda #<s_help
        ldx #>s_help
        jsr SYS_PRINT
        jmp prompt

; follow: A = a link number: go there. A search field asks for the words
follow: pha
        jsr pushcur
        pla
        jsr readlink
        lda hbuf
        cmp #1
        bne @go
        jsr query
        bcc @go
        cmp #0
        bne @long
        jsr popurl          ; nothing typed: stay
        jmp prompt
@go:    jsr resolve
        bcs @long
        jmp abort
@long:  jsr popurl
        lda #<s_badurl
        ldx #>s_badurl
        jsr eprint
        jmp prompt

; unmark: hbuf without its first byte (the mark of a field). X = its length
unmark: ldx #0
@sh:    lda hbuf+1,x
        sta hbuf,x
        beq @r
        inx
        bne @sh
@r:     rts

; query: the field in hbuf: "Search: ", a line, its words after the
; field's name= (space as +, all but letters, digits and -._~ as %XX).
; C clear: done. C set: A = 0 nothing typed, A = 1 too long
query:  jsr unmark
        stx tmp3            ; where the words go
        lda #<s_search
        ldx #>s_search
        jsr SYS_PRINT
        setr0 cbuf
        lda #79
        sta r1
        lda #0
        sta r1+1
        jsr SYS_READ        ; A = 0: stdin
        bcs @no
        ldx r1
        beq @no
        lda #0
        sta cbuf,x
        ldy #0
        ldx tmp3
@e:     lda cbuf,y
        beq @end
        cmp #10
        beq @end
        cpx #MAXURL-3
        bcs @long
        cmp #' '
        bne @n1
        lda #'+'
        bne @put
@n1:    jsr safe
        bcc @put
        pha
        lda #'%'
        sta hbuf,x
        inx
        pla
        pha
        lsr
        lsr
        lsr
        lsr
        jsr hexd
        sta hbuf,x
        inx
        pla
        and #15
        jsr hexd
@put:   sta hbuf,x
        inx
        iny
        bne @e
@end:   cpx tmp3
        beq @no
        lda #0
        sta hbuf,x
        clc
        rts
@no:    lda #0
        sec
        rts
@long:  lda #1
        sec
        rts

; safe: A goes in a URL as it is? C clear: yes (letters, digits, -._~)
safe:   cmp #'-'
        beq @ok
        cmp #'.'
        beq @ok
        cmp #'_'
        beq @ok
        cmp #'~'
        beq @ok
        cmp #'0'
        bcc @no
        cmp #'9'+1
        bcc @ok
        cmp #'A'
        bcc @no
        cmp #'Z'+1
        bcc @ok
        cmp #'a'
        bcc @no
        cmp #'z'+1          ; C clear below it
        rts
@ok:    clc
        rts
@no:    sec
        rts

; hexd: A (0-15) -> its hex digit
hexd:   cmp #10
        bcc @d
        adc #6              ; C is set: +7
@d:     adc #'0'
        rts

; num: A (0-99) in decimal -> obuf at X
num:    ldy #0
@t:     cmp #10
        bcc @o
        sbc #10
        iny
        bne @t
@o:     pha
        tya
        beq @u
        ora #'0'
        sta obuf,x
        inx
@u:     pla
        ora #'0'
        sta obuf,x
        inx
        rts

; reflist: after a page that went to a pipe or file: its links
reflist: lda nlinks
        beq listd
        jsr SYS_NEWLINE
        lda #<s_refs
        ldx #>s_refs
        jsr SYS_PRINT
        ; fall through

; listl: the links, "[n] url", cut at 39 columns
listl:  lda #1
        sta li
@l:     lda nlinks
        cmp li
        bcc listd
        lda li
        jsr readlink
        lda #0
        sta isf
        lda hbuf
        cmp #1
        bne @r
        inc isf
        jsr unmark
@r:     jsr resolve
        lda #0
        rol                 ; 1: it didn't resolve, show the href
        sta tmp3
        lda li
        jsr prline
        inc li
        jmp @l
listd:  jmp mkurl

; prline: A = n -> "[n] " and url (hbuf if tmp3), cut at 39 columns
prline: pha
        ldx #0
        lda #'['
        sta obuf,x
        inx
        pla
        jsr num
        lda #']'
        sta obuf,x
        inx
        lda #' '
        sta obuf,x
        inx
        lda isf
        beq @nf
        lda #'?'
        sta obuf,x
        inx
        lda #' '
        sta obuf,x
        inx
@nf:    ldy #0
@c:     cpx #LW
        bcs @w
        lda tmp3
        bne @hb
        lda url,y
        jmp @h2
@hb:    lda hbuf,y
@h2:    beq @w
        sta obuf,x
        inx
        iny
        bne @c
@w:     lda #10
        sta obuf,x
        inx
        lda #<obuf
        ldy #>obuf
        jmp wr1

; ---------------------------------------------------------------------
; the line (as in fetch)

.ifndef UCI
; rdat: read what waits on the line, at most BUFSZ bytes, into ibuf.
; C clear: A = the count (0: nothing more, ever); C set: A = the error
rdat:   setr0 ibuf
        lda #BUFSZ
        sta r1
        lda #0
        sta r1+1
        lda fd
        jsr SYS_READ
        bcs @r
        lda r1
@r:     rts

; drain: read and drop all that waits on the line
drain:  jsr rdat
        bcs @r
        cmp #0
        bne drain
@r:     rts

.endif

; nap: STEP jiffies
nap:    lda #STEP
        ldx #0
        jmp SYS_SLEEP

; tick: one step of the timeout. C set when it has run out
tick:   lda tmolo
        bne @l
        lda tmohi
        beq @out
        dec tmohi
@l:     dec tmolo
        clc
        rts
@out:   sec
        rts

; putp: X bytes at A/Y -> the line
putp:   sta r0
        sty r0+1
        stx r1
        lda #0
        sta r1+1
.ifdef UCI
        jmp uci_write
.else
        lda fd
        jmp SYS_WRITE
.endif

.ifdef UCI
; hangif: if connected, close the connection (it gives UCI back)
hangif: lda conn
        beq @r
        lda #0
        sta conn
        jmp uci_close
@r:     rts

.else
; hangif: if connected, end the call. The server may have hung up while
; RTS held the line (lmb waiting at a prompt): the rest of the page, the
; carrier going (cmask) and NO CARRIER are still held (VICE handles IP232
; carrier news in its receive path, so RTS holds them back with the data;
; a real ACIA card sets DCD at once, but the text waits the same). So
; first release RTS and drain everything (waitcarrier): NO CARRIER in
; the stream or the carrier off means the modem is in command mode
; already, so no +++ATH (guard times, and it would only answer ERROR).
; Only with no sign of the call ending is it hung up. Then the line is
; quieted, or the next dial would take what is left for its answer.
hangif: lda conn
        beq @r
        lda #0
        sta wm
        jsr waitcarrier     ; C clear: the call is over
        bcc hgone
        jmp hangnow
@r:     rts

; hangnow: hang up without waiting (the caller has waited already). A
; last look at the carrier: off means the modem hung up. TTY_ST, not the
; chip: reading $DE01 here would clear its interrupt under the kernel's NMI,
; which would then take it for RESTORE. waitcarrier has just drained the
; line, so the NMIs have kept TTY_ST fresh
hangnow: lda TTY_ST
        and cmask
        bne hgone
        jsr hangup
hgone:  lda #0
        sta conn
        jmp quiet

; waitcarrier: discard the rest of the answer until the call is over.
; The call is over when ANY of these shows up (TTY_ST alone is not
; trusted: it is only refreshed by the NMI and was seen staying on
; "carrier" after the modem had sent carrier off and NO CARRIER):
;   - the carrier (cmask) off in TTY_ST
;   - the text "NO CARRIER" in the stream (wm = bytes matched so far)
;   - an empty read (the line is gone, as in receive)
; C clear: disconnected. C set: timeout or line error.
; Bound the wait even if the server keeps sending data.
waitcarrier:
        settmo REDIR_TICKS
@lp:    jsr rdat            ; drain all that waits: it frees the ring, RTS
        bcs @e              ; goes on, VICE delivers what it held (carrier
        beq @chk            ; off, NO CARRIER) and the NMIs refresh tty_st
        sta tot
        ldy #0
@s:     lda ibuf,y
        jsr ncmatch
        bcs @gone           ; NO CARRIER in the stream
        iny
        cpy tot
        bne @s
        jmp @lp             ; more may wait
@e:     cmp #EAGAIN
        bne @fail
@chk:   lda TTY_ST          ; drained: now the carrier is worth looking at
        and cmask
        bne @gone
        jsr tick
        bcs @fail
        jsr nap             ; give VICE time to send more
        jmp @lp
@gone:  clc
        rts
@fail:  sec
        rts

; ncmatch: A = a byte; match it against "NO CARRIER" (wm = matched so
; far). C set when the whole text has been seen. Keeps Y.
ncmatch: ldx wm
        cmp pat,x
        bne @mis
        inx
        stx wm
        cpx #PATLEN
        beq @hit
        clc
        rts
@hit:   sec
        rts
@mis:   ldx #0              ; start over; this byte may begin a new match
        stx wm
        cmp pat
        bne @r
        inc wm
@r:     clc
        rts

; quiet: read and drop what comes on the line until it has been silent
; for a second (a quarter of a second with the carrier off) (drain stops
; at the first empty read: at 9600 baud the next bytes are still on their
; way)
quiet:
@sil:   lda TTY_ST          ; carrier off: the call is over, what is left is
        and cmask           ; in the modem's buffer and comes without gaps:
        beq @full           ; a quarter of a second of silence will do
        settmo 15/STEP
        jmp @rd
@full:  settmo 60/STEP      ; a second of naps
@rd:    jsr rdat
        bcc @got
        cmp #EAGAIN
        bne @r              ; the line failed: go on
        jsr tick
        bcs @r              ; a second of silence
        jsr nap
        jmp @rd
@got:   bne @sil            ; bytes: dropped, the second starts again
@r:     rts

; hangup: +++ between two guard times, then ATH CR
hangup: jsr guard
        lda #<s_esc
        ldy #>s_esc
        ldx #3
        jsr putp
        jsr guard
        lda #<s_ath
        ldy #>s_ath
        ldx #4
        jsr putp
guard:  lda #GUARD
        ldx #0
        jmp SYS_SLEEP

.endif

; ---------------------------------------------------------------------
.segment "RODATA"
s_dev:  .byte "/dev/ttyS0", 0
s_tmpl: .byte "/tmp/lmb"
s_lnk:  .byte ".lnk", 0
s_bak:  .byte ".bak", 0
pat:    .byte "NO CARRIER"
PATLEN = * - pat
s_get:  .byte "GET "
s_host: .byte " HTTP/1.0", 13, 10, "Host: "
s_host_n = * - s_host
s_end:  .byte 13, 10, "User-Agent: LMB/1.0 [Lynx] breadbin", 13, 10, "Connection: close", 13, 10, 13, 10
s_end_n = * - s_end
s_dial: .byte "ATDT", $22
s_80:   .byte ":80", $22, 13
s_443:  .byte ":443", $22, 13
s_80n:  .byte ":80"
s_80c:  .byte 13
s_q:    .byte $22, 13
s_http: .byte "http"
s_css:  .byte "://"
s_https: .byte "https://"
s_proxy: .byte "/etc/proxy", 0
s_loc:  .byte "location:"
s_image: .byte "[IMAGE]"
s_esc:  .byte "+++"
s_ath:  .byte "ATH", 13
s_rvon: .byte 27, "=", 32, 32, 27, "R"    ; row 0, column 0, reverse
s_rvoff: .byte 27, "r", 27, "=", 33, 32
s_rvoff_n = * - s_rvoff
s_endp: .byte "[End] ", 0
s_bq:   .byte "#, url, Back, Quit", 0
s_ret:  .byte ", <RETURN>", 0
s_refs: .byte "References:", 10, 0
s_help: .byte "# url B)ack H)ome L)ist T)op Q)uit", 10, 0
s_usage: .byte "usage: lmb [-p] [http[s]://]host[/page]", 10, 0
s_nomodem: .byte "lmb: no modem on /dev/ttyS0", 10, 0
s_line: .byte "lmb: the line failed", 10, 0
.ifdef UCI
s_notls: .byte "lmb: no https over UCI (use -p)", 10, 0
s_ucioff: .byte "lmb: UCI disabled: turn on the Ultimate's command interface", 10, 0
s_pre:  .byte "lmb: ", 0
.else
s_notls: .byte "lmb: https needs a TLS modem (or -p)", 10, 0
.endif
s_nocon: .byte "lmb: connection failed", 10, 0
s_nopfile: .byte "lmb: no proxy: set it in /etc/proxy", 10, 0
s_badproxy: .byte "lmb: bad address in /etc/proxy", 10, 0
s_noproxy: .byte "lmb: the proxy doesn't answer", 10, 0
s_notime: .byte "lmb: timed out", 10, 0
s_badurl: .byte "lmb: bad address", 10, 0
s_redir: .byte "lmb: too many redirects", 10, 0
s_nolink: .byte "lmb: no such link", 10, 0
s_noback: .byte "lmb: no page to go back to", 10, 0
s_search: .byte "Search: ", 0

; attribute names and values: length, name
s_an:
an_href:   .byte 4, "href"
an_action: .byte 6, "action"
an_method: .byte 6, "method"
an_type:   .byte 4, "type"
an_name:   .byte 4, "name"
an_get:    .byte 3, "get"
an_text:   .byte 4, "text"
an_search: .byte 6, "search"

; tags: length, name, action
tagtab: .byte 1, "a", A_A, 2, "br", A_BR, 1, "p", A_BLK, 3, "div", A_BLK
        .byte 2, "li", A_LI, 5, "title", A_TITLE, 6, "script", A_RAW
        .byte 5, "style", A_RAW, 3, "pre", A_PRE, 3, "img", A_IMG
        .byte 2, "td", A_CELL, 2, "th", A_CELL, 2, "tr", A_BLK
        .byte 2, "ul", A_BLK, 2, "ol", A_BLK, 2, "hr", A_BLK
        .byte 5, "table", A_BLK, 2, "h1", A_BLK, 2, "h2", A_BLK
        .byte 2, "h3", A_BLK, 2, "h4", A_BLK, 2, "h5", A_BLK, 2, "h6", A_BLK
        .byte 2, "dl", A_BLK, 2, "dt", A_BLK, 2, "dd", A_BLK
        .byte 4, "form", A_FORM, 5, "input", A_INPUT, 6, "center", A_BLK, 7, "section", A_BLK
        .byte 6, "header", A_BLK, 6, "footer", A_BLK, 3, "nav", A_BLK
        .byte 7, "article", A_BLK, 4, "main", A_BLK
        .byte 0

; entities: length, name, character
enttab: .byte 3, "amp", '&', 2, "lt", '<', 2, "gt", '>', 4, "quot", '"'
        .byte 4, "apos", $27, 4, "nbsp", ' '
        .byte 0

.segment "BSS"
url:    .res MAXURL+1   ; the page being shown
hbuf:   .res MAXURL+2   ; an href
bhost:  .res MAXHOST
bpath:  .res MAXURL+1
phost:  .res MAXHOST+1  ; the proxy, host:port
ibuf:   .res BUFSZ
cmd:    .res MAXHOST+11
.ifdef UCI
ubuf:   .res UBUF
uport:  .res 2
ebuf:   .res 40         ; "lmb: <why>"
.endif
lbuf:   .res LW+2       ; the line being filled
wbuf:   .res LW         ; the word being filled
tbuf:   .res 40         ; the title
obuf:   .res 48         ; a prompt or a list line
cbuf:   .res 80         ; a command
ilo:    .res MAXLINK    ; link offsets in the file
ihi:    .res MAXLINK
key:    .res 10         ; a tag name or an entity
aname:  .res 7          ; an attribute name
fbuf:   .res FACTMAX    ; a form's action
vbuf:   .res 8          ; a method or type value
flen:   .res 1
fovf:   .res 1          ; the action was too long
fhas:   .res 1          ; the form had an action
vlen:   .res 1
inform: .res 1          ; in a get form, no field yet
isf:    .res 1          ; the listed link is a field
n_lnk:  .res 16
n_bak:  .res 16
fd:     .res 1
lfd:    .res 1
bfd:    .res 1
inter:  .res 1          ; stdout is a terminal
conn:   .res 1          ; a call is up
loaded: .res 1          ; a page was shown
savesp: .res 1
xcode:  .res 1
hops:   .res 1          ; redirects followed
six:    .res 1          ; not 0: a WiFi SIXFOUR or an Ultimate
bsec:   .res 1          ; the page: https
hlen:   .res 1
phlen:  .res 1          ; 0: no proxy
plen:   .res 1
ssec:   .res 1          ; scheme's answer
btop:   .res 1
bcnt:   .res 1
nlinks: .res 1
inlink: .res 1          ; the number of the open <a>
lflo:   .res 1          ; bytes in the link file
lfhi:   .res 1
llen:   .res 1
wlen:   .res 1
space:  .res 1          ; a space before the next word
blank:  .res 1          ; the last line was empty
pre:    .res 1
rawm:   .res 1          ; inside script or style
intitle: .res 1
tlen:   .res 1
tdone:  .res 1          ; the title bar is shown
lines:  .res 1          ; lines on this screenful
atend:  .res 1
rst:    .res 1          ; renderer state
ts:     .res 1          ; tag state
tclose: .res 1          ; </...>
klen:   .res 1
alen:   .res 1
quote:  .res 1
hcap:   .res 1          ; this value is the href
hhas:   .res 1          ; the tag has an href
hl:     .res 1
hovf:   .res 1
bangn:  .res 1
dcnt:   .res 1
ch:     .res 1
ei:     .res 1
val:    .res 1
big:    .res 1
hstate: .res 1          ; 0 headers, 1 body
hcol:   .res 1
hline:  .res 1
hsp:    .res 1
hstat:  .res 1          ; the first digit of the status
locl:   .res 1
m:      .res 1          ; bytes of "NO CARRIER" matched
wm:     .res 1          ; same, while waiting for the end of a call
cidle:  .res 1          ; TTY_ST before dialing (no call)
cmask:  .res 1          ; the carrier bit: DCD_MASK or DSR_MASK (1 = off)
fch:    .res 1
rmx:    .res 1
tot:    .res 1
ri:     .res 1
n:      .res 1
bol:    .res 1
inl:    .res 1
tmolo:  .res 1
tmohi:  .res 1
li:     .res 1
pst:    .res 1          ; where the path of url starts
ni:     .res 1
no:     .res 1
tmp:    .res 1
tmp2:   .res 1
tmp3:   .res 1