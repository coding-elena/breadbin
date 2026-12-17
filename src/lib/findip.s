; find_ip: A/X = a line -> the first IP address in it, as a string in ip_buf;
; carry set: none. "IP ADDRESS.: 192.168.1.42" (WiFi SIXFOUR) or only the
; number (Zimodem): digits and dots, three of these.
.include "../../include/breadbin.inc"
.importzp lp1
.export find_ip, ip_buf
.segment "BSS"
ip_buf: .res 17
dots:   .res 1
.segment "CODE"
find_ip:
        sta lp1
        stx lp1+1
        ldy #0
@start: ldx #0
        stx dots
@c:     lda (lp1),y
        cmp #'.'
        beq @dot
        cmp #'0'
        bcc @end
        cmp #'9'+1
        bcs @end
@put:   iny
        cpx #16
        bcs @c              ; (too long for an address: the rest is dropped)
        sta ip_buf,x
        inx
        bne @c
@dot:   cpx #0              ; not at its start
        beq @end
        inc dots
        bne @put
@end:   lda dots
        cmp #3
        beq @yes
        lda (lp1),y
        beq @no
        iny
        bne @start
@no:    sec
        rts
@yes:   lda #0
        sta ip_buf,x
        clc
        rts
