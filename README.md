# fpga-t80

SDRAM and microSD interfaces in SystemVerilog for a Z80-compatible soft CPU on the Terasic DE0-CV (Cyclone V 5CEBA4F23C7).

The CPU is the open-source [T80](https://github.com/mist-devel/T80) core (VHDL), used unmodified and not stored in this repository. Everything under `rtl/` is written for this project:

| File | Role |
|---|---|
| `rtl/t80s_bus_adapter.sv` | Turns T80s pin timing into one request and one response per CPU access |
| `rtl/boot_fabric.sv` | 4 KiB boot ROM, 4 KiB RAM and an LED port |
| `rtl/sdram_ctrl.sv` | SDR SDRAM controller: initialization, byte access, refresh |
| `rtl/sdhc_reader.sv` | Read-only SPI microSD (SDHC) reader: initialization, CMD17, CRC16 |
| `rtl/peripheral_bus.sv`, `rtl/memory_system.sv` | Address decoding and the integrated memory system |
| `rtl/de0cv_boot.sv`, `rtl/de0cv_system.sv` | Board tops: boot-only, and the full system with SDRAM and microSD |

The memory map, I/O ports, bus handshake and controller contracts are in [AGENTS.md](AGENTS.md).

## Status

Checked in simulation, compiled with Quartus, and first tried on one DE0-CV board on 2026-11-24.

- Eleven self-checking benches pass with Icarus Verilog 13.0; all but the newest (`sim-de0cv-diag`) were also run with 11.0 and 12.0.
- The integrated diagnostic reads one sector from the SD card model, copies it to the SDRAM model and compares all 512 bytes.
- Quartus Prime Lite 25.1 compiles both board projects for the DE0-CV device: the full system uses 1,317 ALMs and 11 block RAMs, every pin is on its assigned location, and the internal 50 MHz paths meet timing with more than 4 ns of setup slack. The SDRAM and SD pins have no timing constraints yet, so that says nothing about them.
- On the board, the boot-only design shows its LED pattern and restarts with `KEY0`, and the bring-up diagnostic passes its on-chip RAM and SDRAM read-back stages and then reports the empty card socket. No microSD card has been tried.
- The SDRAM clock phase and the external SDRAM timing constraints are not decided, so the SDRAM result is an observation at room temperature, not a guarantee. The chip on this board is an `IS42S16320D-7TL`.

## Simulation

Needs [Icarus Verilog](https://steveicarus.github.io/iverilog/) 11 or newer and GNU Make.

- **Windows:** the Icarus Verilog installer for Windows also installs GTKWave. `make` needs a Unix-style shell such as Cygwin or MSYS2. Without one, run a bench by hand as shown below. Nothing here has been tried on Windows itself; only the Icarus versions were checked, on Linux and macOS.
- **macOS:** `brew install icarus-verilog`.

```sh
make sim                      # five benches that need no CPU core
make sim-boot WAVES=vcd       # also write build/waves/tb_boot.vcd
gtkwave build/waves/tb_boot.vcd
```

`WAVES=vcd` or `WAVES=fst` works with every simulation target.

Without `make`, compile and run one bench directly from the repository root (the file list for each bench is in the `Makefile`):

```sh
iverilog -g2012 -s tb_sdram -s wave_dump -o tb_sdram.vvp sim/wave_dump.sv rtl/sdram_ctrl.sv sim/sdram_model.sv sim/tb_sdram.sv
vvp tb_sdram.vvp +dumpfile=tb_sdram.vcd
```

### Benches that run the CPU

Icarus Verilog cannot read VHDL, so these benches use a Verilog netlist of T80 generated with GHDL. Use an installed GHDL (the lab's Cygwin environment has one), or Docker for a pinned GHDL 5.0.1:

```sh
make t80s-netlist GHDL=ghdl   # installed GHDL; writes build/t80-netlist/t80s-1364.v
make t80s-netlist             # or: pinned GHDL in Docker, same output path
make sim-t80s                 # five benches, about one minute
make sim-de0cv-diag           # bring-up ROM with fault injection, about ten minutes
```

| Target | What it checks |
|---|---|
| `sim-t80s-boot` | The boot ROM runs: RAM write and read, LED `0xA5`, `HALT` |
| `sim-t80s-system` | SD sector copied to SDRAM through the real controllers |
| `sim-t80s-interrupt` | IM 1 interrupts and NMI |
| `sim-de0cv-boot` | Boot-only board top, power-up and `KEY0` reset |
| `sim-de0cv-system` | Full board top with both device models on the board pins |
| `sim-de0cv-diag` | Bring-up ROM: every stage, and one injected fault per stage |

A simulator that reads both languages, such as the one shipped with Quartus, can use the T80 VHDL directly. That has not been tried here.

## Quartus

```sh
make prepare-t80              # fetch the pinned T80 sources into build/
make quartus-boot             # CPU + ROM/RAM + LEDs
make quartus-system           # adds SDRAM and microSD
make quartus-diag             # the same hardware with a staged bring-up ROM
scripts/jtag_load.sh diag     # volatile load over the USB-Blaster (openFPGALoader)
```

Both targets run `quartus_sh --flow compile` in `quartus/`, check the fitted pins against the QSF, and never program the board. Without a native Quartus (for example on a Mac), `scripts/quartus_docker.sh` runs Quartus Prime Lite for Linux from a local Docker image; see the comment at the top of that script. The projects can also be opened in the Quartus GUI (`quartus/de0cv_boot.qpf`, `quartus/de0cv_system.qpf`) after `make prepare-t80`. They need Cyclone V device support.

### With the lab's `hdl` tool

The Cygwin `hdl` driver can build the same top level. Work in a new directory one level below the repository root, because `hdl compile` creates its own project files (in `quartus/` it would overwrite the tracked ones):

```sh
make prepare-t80
mkdir hdl-build && cd hdl-build
hdl compile PROJECT=de0cv_system CLOCK=CLOCK_50 RESET=KEY0:key0 \
    ../rtl/boot_fabric.sv ../rtl/peripheral_bus.sv ../rtl/sdram_ctrl.sv \
    ../rtl/sdhc_reader.sv ../rtl/memory_system.sv ../rtl/t80s_bus_adapter.sv \
    ../rtl/de0cv_system.sv ../build/t80-eval/upstream/T80_Pack.vhd \
    ../build/t80-eval/upstream/T80_ALU.vhd ../build/t80-eval/upstream/T80_MCode.vhd \
    ../build/t80-eval/upstream/T80_Reg.vhd ../build/t80-eval/upstream/T80.vhd \
    ../build/t80-eval/upstream/T80s.vhd
```

This was checked with a macOS port of the `hdl` scripts, not on Windows. That flow has no timing constraint file, so its timing report assumes a 1 ns clock and shows failed setup; its Fmax figure (82 MHz) is the meaningful number.

Read "Verification and hardware safety" in [AGENTS.md](AGENTS.md) before programming a board. In short: check fitting and timing first, load a volatile `.sof` only, and use an expendable SD card.

## Other checks

These need Docker and are optional.

```sh
make lint                     # Verilator -Wall on the project RTL
make synth-proxy              # Yosys mapping for Cyclone V
make check-roms               # assemble rom/*.asm and compare with rom/*.hex
```

## Third-party code

T80 is copyright (c) 2001-2002 Daniel Wallner and later contributors, under a BSD-style license. `make prepare-t80` checks out revision `f7f776b54d67dcd6b19d3b97027dfbc6db6f14f4`. Its license text is in the header of each source file and must accompany any distributed source or synthesized binary.
