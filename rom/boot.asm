; Boot ROM for sim/tb_boot.sv, sim/tb_t80s_boot.sv and the DE0-CV boot project.
; Source for rom/boot.hex. Assemble and compare with:
;   python3 -I scripts/asm_rom.py check rom/boot.asm rom/boot.hex
; z80asm places code only by emission order; never use a second org.

RAM:         equ 0x1000      ; first byte of on-chip RAM
LED_PORT:    equ 0x00        ; low I/O address byte of the LED latch
PATTERN:     equ 0xa5        ; value shown on LEDR[7:0]

            org 0x0000
reset:      ld a,PATTERN
            ld (RAM),a      ; one RAM write
            ld a,(RAM)      ; one RAM read: the LED value depends on RAM
            out (LED_PORT),a ; high I/O address byte is A (0xA5)
            halt
