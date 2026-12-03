; version: print the Breadbin version
.include "../../include/breadbin.inc"
.include "../../include/version.inc"
.import print
.segment "CODE"
        lda #<s
        ldx #>s
        jmp print
.segment "RODATA"
s: .byte "breadbin ", BB_VERSION, " by kpatronas@gmail.com", 10, 0
