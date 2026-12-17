; Breadbin kernel: boot stub, init, panic
.include "k.inc"
.include "../../include/version.inc"

.import __CODE_LOAD__, __CODE_RUN__, __CODE_SIZE__, __RODATA_SIZE__, __DATA_SIZE__
.import __JUMPTAB_LOAD__, __JUMPTAB_RUN__, __BSS_RUN__, __BSS_SIZE__, __ZP_SIZE__
.import __HICODE_LOAD__, __HICODE_RUN__, __HICODE_SIZE__, __HIBSS_RUN__, __HIBSS_SIZE__
.import __HI_START__, __RING_START__, __TTYBSS_RUN__, __TTYBSS_SIZE__
; the swap code sits under the KERNAL ROM after the process tables, clear
; of the CPU vectors, and its tables are cleared with an 8-bit index
.assert P_NAME + MAXPROC*NAMELEN <= __HI_START__, lderror, "HI overlaps the process tables"
.assert __HICODE_RUN__ + __HICODE_SIZE__ + __HIBSS_SIZE__ + 255 < __RING_START__, lderror, "HI too big"
.assert __HIBSS_SIZE__ < 256, lderror, "HIBSS over 255 bytes"
.assert __TTYBSS_RUN__ + __TTYBSS_SIZE__ <= __RING_START__, lderror, "TTYBSS too big"

.segment "ZEROPAGE"
cur:          .res 1    ; current process slot, $FF = none
in_kernel:    .res 1    ; nonzero while executing kernel code
need_resched: .res 1
slice:        .res 1
ticks:        .res 3    ; jiffies since boot
p1:           .res 2    ; kernel pointers (not preserved across blocking)
p2:           .res 2
p3:           .res 2
p4:           .res 2
k_a:          .res 1
k_x:          .res 1
k_n:          .res 1
k_vec:        .res 2
tmp0:         .res 1
tmp1:         .res 1
tmp2:         .res 1
tmp3:         .res 1
stop_prev:    .res 1
intr_pending: .res 1
in_irq:       .res 1    ; the IRQ handler is running
restore_pending: .res 1 ; RESTORE came while the kernel ran

; ---------------------------------------------------------------------
.segment "LOADADDR"
        .word $0801

.segment "STUB"
        ; 10 SYS2061
        .word basic_end, 10
        .byte $9e, "2061", 0
basic_end:
        .word 0
stub:
        sei
        cld
        ; copy CODE+RODATA+DATA to its run address
        lda #<__CODE_LOAD__
        sta $fb
        lda #>__CODE_LOAD__
        sta $fc
        lda #<__CODE_RUN__
        sta $fd
        lda #>__CODE_RUN__
        sta $fe
        ldx #>(__CODE_SIZE__ + __RODATA_SIZE__ + __DATA_SIZE__ + 255)
        jsr stub_copy
        lda #<__JUMPTAB_LOAD__
        sta $fb
        lda #>__JUMPTAB_LOAD__
        sta $fc
        lda #<__JUMPTAB_RUN__
        sta $fd
        lda #>__JUMPTAB_RUN__
        sta $fe
        ldx #1
        jsr stub_copy
        lda #MAP_KERNAL     ; BASIC out, KERNAL + I/O in
        sta $01
        jmp kmain
stub_copy:                  ; copy X pages ($fb) -> ($fd)
        ldy #0
@l:     lda ($fb),y
        sta ($fd),y
        iny
        bne @l
        inc $fc
        inc $fe
        dex
        bne @l
        rts

; ---------------------------------------------------------------------
.segment "INIT"
banner: .byte "breadbin ", BB_VERSION, 10
        .byte "unix-like os by kpatronas@gmail.com", 10, 0
s_mem:  .byte "memory: ", 0
s_kb:   .byte " pages free", 10, 0
s_reu:  .byte "reu: ", 0
s_geo:  .byte "georam: ", 0
s_reuk: .byte " x 64k", 10, 0
s_noreu: .byte "reu: none", 10, 0
s_mount: .byte "no breadbin disk", 10    ; (two lines: 40 columns)
        .byte "put breadbin.d64 on drive 8", 0
s_tty:  .byte "serial: on, /dev/ttyS0 9600 8n1", 10, 0
s_ttygeo: .byte "serial: off (georam is at $de00)", 10, 0
.ifdef U64
s_ucion:  .byte "uci: enabled", 10, 0
s_ucioff: .byte "uci: disabled (command interface off)", 10, 0
.endif

.segment "RODATA"
s_init: .byte "/bin/init", 0
s_noinit: .byte "cannot start /bin/init", 0
s_panic: .byte 10, "kernel panic: ", 0

; kmain: the boot. It runs where the loader put it, in what becomes the
; program pool, and ends in boot_run, which is part of the kernel proper.
.segment "INIT"
kmain:
        ldx #$ff
        txs
        lda #0
        sta $d020
        sta $d021
        ; clear kernel BSS (exactly: the jump table sits right after it)
        lda #<__BSS_RUN__
        sta p1
        lda #>__BSS_RUN__
        sta p1+1
        lda #<__BSS_SIZE__
        sta p2
        lda #>__BSS_SIZE__
        sta p2+1
        ldy #0
@z:     lda p2
        ora p2+1
        beq @zd
        tya
        sta (p1),y
        inc p1
        bne @zn
        inc p1+1
@zn:    lda p2
        bne @zl
        dec p2+1
@zl:    dec p2
        jmp @z
@zd:    lda #0              ; and the kernel's zero page (ZP in kernel.cfg:
        ldx #<(__ZP_SIZE__-1) ; $40-$8F, BASIC's, which is switched out)
@zz:    sta $40,x
        dex
        bpl @zz
        lda #$ff
        sta cur
        lda #1
        sta in_kernel

        jsr tty_boot        ; the serial line's hooks, before the NMI vector
        ; vectors
        lda #<irq
        sta $0314
        lda #>irq
        sta $0315
        lda #<brk_handler
        sta $0316
        lda #>brk_handler
        sta $0317
        lda #<nmi_handler
        sta $0318
        lda #>nmi_handler
        sta $0319
        ; the RAM under the KERNAL ROM holds the process save areas. While
        ; it is switched in (interrupts off) the CPU takes its vectors from
        ; there: an NMI (RESTORE) goes straight to our handler, which runs
        ; from RAM; a BRK (a kernel bug) gets the ROM back for the panic
        lda #MAP_RAM
        sta $01
        lda #<nmi_handler
        sta $fffa
        lda #>nmi_handler
        sta $fffb
        lda #<$fce2         ; RESET
        sta $fffc
        lda #>$fce2
        sta $fffd
        lda #<rom_irq
        sta $fffe
        lda #>rom_irq
        sta $ffff
        ; the swap code (swap.s) runs from there too: copy it, clear its tables
        lda #<__HICODE_LOAD__
        sta p1
        lda #>__HICODE_LOAD__
        sta p1+1
        lda #<__HICODE_RUN__
        sta p2
        lda #>__HICODE_RUN__
        sta p2+1
        ldx #>(__HICODE_SIZE__ + __HIBSS_SIZE__ + 255)
        ldy #0
@hc:    lda (p1),y          ; (whole pages: the tail past HICODE is then
        sta (p2),y          ; cleared below, as HIBSS follows it)
        iny
        bne @hc
        inc p1+1
        inc p2+1
        dex
        bne @hc
        ldy #0
        tya
@hz:    cpy #<__HIBSS_SIZE__
        beq @hd
        sta __HIBSS_RUN__,y
        iny
        bne @hz
@hd:    lda #MAP_KERNAL
        sta $01

        jsr con_init
        lda #<banner
        ldx #>banner
        jsr con_puts_ax
        jsr mem_init
        jsr proc_init
        jsr file_init
        cli
        jsr blk_init
        jsr tty_init        ; a SwiftLink? (after blk_init: not with GeoRAM)
.ifdef U64
        jsr uci_probe       ; the Ultimate's command interface: tty_on bit 2
.endif
        lda #<s_mem
        ldx #>s_mem
        jsr con_puts_ax
        lda free_pages
        ldx #0
        jsr con_dec
        lda #<s_kb
        ldx #>s_kb
        jsr con_puts_ax
        lda reu_banks
        beq @noreu
        lda #<s_reu
        ldx #>s_reu
        ldy ram_type
        cpy #2
        bne @r1
        lda #<s_geo
        ldx #>s_geo
@r1:    jsr con_puts_ax
        lda reu_banks
        ldx #0
        jsr con_dec
        lda #<s_reuk
        ldx #>s_reuk
        jsr con_puts_ax
        jmp @mount
@noreu: lda #<s_noreu
        ldx #>s_noreu
        jsr con_puts_ax
@mount: bit tty_on          ; the serial line (tty.s): on, or why not
        bpl @nos
        lda #<s_tty
        ldx #>s_tty
        jsr con_puts_ax
        jmp @fs
@nos:   lda ram_type
        cmp #2
        bne @fs
        lda #<s_ttygeo
        ldx #>s_ttygeo
        jsr con_puts_ax
@fs:
.ifdef U64
        ldx #>s_ucion
        lda tty_on
        and #$04
        bne @uci
        lda #<s_ucioff
        ldx #>s_ucioff
        bne @ucip
@uci:   lda #<s_ucion
@ucip:  jsr con_puts_ax
.endif
        jsr fs_mount
        bcc @ok
        lda #<s_mount
        ldx #>s_mount
        jmp panic
@ok:    jmp boot_run

.ifdef U64
.include "uci_probe.inc"  ; uci_probe: boot code (INIT)
.endif

; boot_run: start /bin/init and the scheduler. Loading init takes pool
; pages, which may be the ones the boot code ran from.
.segment "CODE"
boot_run:
        lda #<s_init
        ldx #>s_init
        jsr spawn_kernel
        bcc @run
        lda #<s_noinit
        ldx #>s_noinit
        jmp panic
@run:   sei
        jmp sched           ; never returns here (cur = $FF, nothing saved)

; nmi_handler: RESTORE (or a CIA 2 NMI). A foreground program that was
; running is killed at once, even one hung with interrupts off; otherwise
; (kernel, IRQ handler, idle) the next IRQ sends SIGKILL to the foreground
; job. The KERNAL's NMI entry saves no registers.
.ifdef UP9600
.export nmi_handler
.endif
nmi_handler:
        pha
        txa
        pha
        jsr tty_nmihook     ; the serial card interrupts here too (tty.s)
.ifndef UP9600              ; (UP9600: up_nmi has read $DD0D; reading it again
        lda #$7f            ; could lose the receiver's next flag)
        sta $dd0d           ; CIA 2 NMIs off, and acknowledged
        lda $dd0d
.endif
        lda in_kernel
        ora in_irq
        bne @later
        ldx cur
        cpx #$ff
        beq @later
        lda p_flags,x
        and #(SP_BG | SP_IGNINT)
        bne @later
        inc in_kernel
        lda #128+SIGKILL
        jmp proc_exit
@later: lda #1
        sta restore_pending
        pla
        tax
        pla
        rti

; rom_irq: IRQ/BRK vector while the KERNAL ROM is switched out (only a BRK
; can get here: interrupts are off then). Put the ROM back and take the
; usual entry; A is lost, which only a panic message could miss.
rom_irq:
        lda #MAP_KERNAL
        sta $01
        jmp $ff48

; brk_handler: a BRK in a program kills only that process (exit code
; 128+4, as for SIGILL); one in the kernel is a kernel bug
brk_handler:
        lda in_kernel
        bne @kern
        ldx cur
        cpx #$ff
        beq @kern
        inc in_kernel
        lda #128+4
        jmp proc_exit
@kern:  lda #<s_brk
        ldx #>s_brk
        ; fall through
; panic: print message (A/X) and halt
panic:
        sei
        pha
        txa
        pha
        lda #<s_panic
        ldx #>s_panic
        jsr con_puts_ax
        pla
        tax
        pla
        jsr con_puts_ax
@h:     inc $d020
        jmp @h

.segment "RODATA"
s_brk:  .byte "brk", 0
