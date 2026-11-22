; Integrated diagnostic ROM for sim/tb_t80s_system.sv (memory_system).
; Source for rom/sector_copy.hex. Assemble and compare with:
;   python3 -I scripts/asm_rom.py check rom/sector_copy.asm rom/sector_copy.hex
; z80asm places code only by emission order; never use a second org.

LED_PORT:    equ 0x00        ; LED latch
SD_STATUS:   equ 0x10        ; read: bit 0 initialized, 1 busy, 2 sector valid, 3 error
SD_COMMAND:  equ 0x10        ; write 0x01: start a sector read
SD_LBA0:     equ 0x11        ; LBA, least significant byte first (0x11-0x14)
SD_LBA1:     equ 0x12
SD_DATA:     equ 0x15        ; read: next sector byte, pointer advances modulo 512
SDRAM:       equ 0x8000      ; CPU window onto the first 32 KiB of SDRAM

            org 0x0000
; Wait for the card to initialize. The simulation watchdog bounds failures.
wait_init:  in a,(SD_STATUS)
            bit 0,a         ; initialized
            jr z,wait_init
; Select nonzero LBA 0x00001234; the upper LBA bytes reset to zero.
            ld a,0x34
            out (SD_LBA0),a
            ld a,0x12
            out (SD_LBA1),a
            ld a,0x01
            out (SD_COMMAND),a ; start the read; do not wait inside the OUT
; Poll completion, then use two 256-byte block I/O operations.
wait_data:  in a,(SD_STATUS)
            bit 2,a         ; sector valid
            jr z,wait_data
            ld hl,SDRAM
            ld bc,SD_DATA   ; B=0 means 256 iterations of INIR, C is the data port
            inir            ; copy first half to 0x8000..0x80ff
            inir            ; copy second half to 0x8100..0x81ff
            ld a,(SDRAM)
            ld b,a
            ld a,(SDRAM + 0x01ff)
            xor b
            out (LED_PORT),a ; show first XOR last byte
            halt
