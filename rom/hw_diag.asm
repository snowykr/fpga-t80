; Staged board bring-up ROM for de0cv_system (project quartus/de0cv_diag).
; Source for rom/hw_diag.hex. Assemble and compare with:
;   python3 -I scripts/asm_rom.py check rom/hw_diag.asm rom/hw_diag.hex
; z80asm places code only by emission order; never use a second org.
;
; The LED latch always shows the stage in progress, so a hang is as readable
; as a failure:
;   0x01 on-chip RAM test       0xE1 RAM mismatch
;   0x02 SDRAM pattern pass     0xE2 SDRAM mismatch
;   0x03 SDRAM inverted pass    0xE3 SDRAM mismatch
;   0x04 waiting for SD init    0xE4 SD initialization failed (or no card)
;   0x05 reading SD sector 0    0xE5 sector read failed
;   0x06 SD to SDRAM compare    0xE6 copy differs from the sector buffer
;   0xC3 everything passed
; No stage depends on what the card contains. Each SDRAM pass writes both
; blocks completely before reading anything back, so a cell is never read
; while its own write is still the last value on the data bus.

LED_PORT:    equ 0x00        ; LED latch
SD_STATUS:   equ 0x10        ; read: bit 0 initialized, 1 busy, 2 sector valid, 3 error
SD_COMMAND:  equ 0x10        ; write 0x01: start a sector read
SD_LBA0:     equ 0x11        ; LBA, least significant byte first (0x11-0x14)
SD_DATA:     equ 0x15        ; read: next sector byte, pointer advances modulo 512
RAM:         equ 0x1000      ; on-chip RAM, 0x1000-0x1fff
STACK_TOP:   equ 0x2000
BLOCK_A:     equ 0x8000      ; SDRAM row 0
BLOCK_B:     equ 0xfe00      ; SDRAM row 15, up to the top of the CPU window
BLOCK_LEN:   equ 0x0200      ; even and odd addresses are the two byte lanes
COPY:        equ 0x9000      ; SDRAM row 2, destination of the SD sector

            org 0x0000
            ld a,0x01
            out (LED_PORT),a
            ld hl,RAM
            ld (hl),0x5a
            inc hl
            ld (hl),0xa5
            dec hl
            ld a,(hl)
            cp 0x5a
            jp nz,fail_ram
            inc hl
            ld a,(hl)
            cp 0xa5
            jp nz,fail_ram
            ld sp,STACK_TOP

            ld a,0x02
            out (LED_PORT),a
            ld c,0x00       ; pattern: low address byte xor high address byte
            call fill_both
            call check_both
            jp nz,fail_sdram1

            ld a,0x03
            out (LED_PORT),a
            ld c,0xff       ; the same pattern inverted
            call fill_both
            call check_both
            jp nz,fail_sdram2

            ld a,0x04
            out (LED_PORT),a
wait_init:  in a,(SD_STATUS)
            bit 3,a         ; error: initialization failed, it never retries
            jp nz,fail_init
            bit 0,a         ; initialized
            jr z,wait_init

            ld a,0x05
            out (LED_PORT),a
            xor a           ; LBA 0
            out (SD_LBA0),a
            out (SD_LBA0 + 1),a
            out (SD_LBA0 + 2),a
            out (SD_LBA0 + 3),a
            ld a,0x01
            out (SD_COMMAND),a ; an accepted start clears valid and error
wait_data:  in a,(SD_STATUS)
            bit 3,a
            jp nz,fail_read
            bit 2,a         ; sector valid
            jr z,wait_data

            ld a,0x06
            out (LED_PORT),a
            ld hl,COPY
            ld bc,SD_DATA   ; B=0 means 256 iterations of INIR, C is the data port
            inir
            inir            ; 512 bytes read: the buffer pointer is back at 0
            ld hl,COPY
            ld d,0x02
cmp_half:   ld b,0x00
cmp_byte:   in a,(SD_DATA)
            cp (hl)
            jp nz,fail_copy
            inc hl
            djnz cmp_byte
            dec d
            jr nz,cmp_half
            ld a,0xc3
show:       out (LED_PORT),a
            halt

fail_ram:   ld a,0xe1
            jr show
fail_sdram1: ld a,0xe2
            jr show
fail_sdram2: ld a,0xe3
            jr show
fail_init:  ld a,0xe4
            jr show
fail_read:  ld a,0xe5
            jr show
fail_copy:  ld a,0xe6
            jr show

; Write (L xor H xor C) to every byte of both blocks. Uses A, DE, HL.
fill_both:  ld hl,BLOCK_A
            call fill
            ld hl,BLOCK_B
fill:       ld de,BLOCK_LEN
fill_byte:  ld a,l
            xor h
            xor c
            ld (hl),a
            inc hl
            dec de
            ld a,d
            or e
            jr nz,fill_byte
            ret

; Compare both blocks with the pattern. Returns Z set when they match.
check_both: ld hl,BLOCK_A
            call check
            ret nz
            ld hl,BLOCK_B
check:      ld de,BLOCK_LEN
check_byte: ld a,l
            xor h
            xor c
            cp (hl)
            ret nz
            inc hl
            dec de
            ld a,d
            or e
            jr nz,check_byte
            ret
