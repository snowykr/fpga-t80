; Interrupt diagnostic ROM for sim/tb_t80s_interrupt.sv (T80s, t80s_bus_adapter,
; boot_fabric). Source for rom/interrupt.hex; regenerate it with:
;   python3 -I scripts/asm_rom.py build rom/interrupt.asm rom/interrupt.hex
; z80asm places code only by emission order. The vectors are placed with ds,
; which is a hard error if earlier code overruns them; never use a second org.
;
; LED sequence (the bench checks every LED write in order):
;   0x11  IM 1 and state set up, EI, HALT. The bench asserts INT_n while halted.
;   0x81  RST 38h handler, first entry. EI, RETI resumes after the HALT.
;   0x22  Polling loop with interrupts enabled. The bench asserts INT_n while a
;         polling read is held in a wait state.
;   0x82  RST 38h handler, second entry.
;   0x33  DI, polling loop. The bench holds INT_n low, which must stay masked,
;         and pulses NMI_n.
;   0x41  NMI handler. RETN copies IFF2 (clear) back to IFF1.
;   0x5A  Counters, HL and SP all check out; HALT with INT_n still low.
;   0xEE  A check failed; HALT.

INT_COUNT:  equ 0x1000      ; RST 38h handler entries
NMI_COUNT:  equ 0x1001      ; NMI handler entries
STACK_TOP:  equ 0x2000      ; one past RAM; the first push writes 0x1FFF
LED_PORT:   equ 0x00        ; LED latch
HL_MARK:    equ 0x5aa5      ; both handlers push and pop HL

            org 0x0000
reset:      di
            ld sp,STACK_TOP
            jp main

            ds 0x0038 - $, 0x00
; IM 1 maskable interrupt. Changes only AF and HL, and restores both.
int_vector: push af
            push hl
            ld hl,INT_COUNT
            inc (hl)
            ld a,(hl)
            or 0x80
            out (LED_PORT),a ; 0x81, then 0x82
            pop hl
            pop af
            ei              ; takes effect after RETI
            reti

            ds 0x0066 - $, 0x00
; Nonmaskable interrupt. Changes only AF and HL, and restores both.
nmi_vector: push af
            push hl
            ld hl,NMI_COUNT
            inc (hl)
            ld a,(hl)
            or 0x40
            out (LED_PORT),a ; 0x41
            pop hl
            pop af
            retn

; Set the mode and write every RAM byte that is read before enabling
; interrupts. Reset leaves IM 0, which would execute the byte on the bus.
main:       im 1
            xor a
            ld (INT_COUNT),a
            ld (NMI_COUNT),a
            ld hl,HL_MARK
            ld a,0x11
            out (LED_PORT),a
            ei              ; takes effect after HALT
            halt            ; the first interrupt returns to HALT + 1
wake:       ld a,(INT_COUNT)
            cp 1
            jr nz,fail
            ld a,0x22
            out (LED_PORT),a
poll_int:   ld a,(INT_COUNT) ; the second interrupt arrives in this loop
            cp 2
            jr nz,poll_int
            di
            ld a,0x33
            out (LED_PORT),a
poll_nmi:   ld a,(NMI_COUNT) ; INT_n is low but masked; only NMI ends the loop
            or a
            jr z,poll_nmi
; Verify the counters, the register both handlers saved, and the stack depth.
            ld a,(INT_COUNT)
            cp 2
            jr nz,fail
            ld a,(NMI_COUNT)
            cp 1
            jr nz,fail
            ld a,h
            cp HL_MARK / 0x100
            jr nz,fail
            ld a,l
            cp HL_MARK & 0xff
            jr nz,fail
            ld hl,0
            add hl,sp
            ld a,h
            cp STACK_TOP / 0x100
            jr nz,fail
            ld a,l
            cp STACK_TOP & 0xff
            jr nz,fail
            ld a,0x5a
            out (LED_PORT),a
            halt
fail:       ld a,0xee
            out (LED_PORT),a
            halt
