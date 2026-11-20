# Repository Guidelines

## Project scope

- Target the Terasic DE0-CV (Cyclone V). The working baseline is a T80 Z80-compatible VHDL soft core inside the FPGA, with a SystemVerilog CPU-bus adapter, address decoder, SDRAM controller, and microSD controller. T80 is not an 8085 core.
- Keep T80-specific bus timing in the adapter. Give the peripheral logic a CPU-independent request/response interface so a different Z80 core can reuse it. Document the memory map, I/O addresses, and handshake; one CPU access must result in one downstream transaction.
- Start with a small on-chip boot ROM and RAM, then verify SDRAM and SPI microSD independently before integrating them. The initial SD target is read-only SDHC sector access. Treat MMC compatibility, SD writes, FAT, and SD boot as separate requirements; do not assume they are required. The assignment permits T80 reuse and mixed VHDL/SystemVerilog RTL.
- Keep third-party HDL separate from project-authored RTL. When importing T80, record the upstream repository and exact revision, preserve copyright and license notices, and include the required notices with any distributed binaries.

## CPU-independent boot simulation

- Run `make sim-boot` from the repository root with Icarus Verilog and `vvp` on `PATH`. The testbench acts as a CPU bus master; this check does not run a Z80 or prove Cyclone V block RAM inference.
- The byte-wide bus accepts a request on a rising edge with `req_valid && req_ready`. A write takes effect on that edge or not at all. One registered response (`rsp_valid`, `rsp_rdata`, `rsp_error`) remains stable until `rsp_ready`; no new request is accepted on its retirement edge. The master holds request fields stable while waiting for acceptance. Separate ready edges mean separate requests, even at the same address.
- Memory `0x0000–0x0FFF` is read-only boot ROM; `0x1000–0x1FFF` is RAM. In I/O space, low address byte `0x00` selects a readable LED latch; the high byte is intentionally ignored. Successful writes return `0x00`. ROM writes and unmapped reads/writes return `0xFF` with the error flag and no side effect. The simulation model also rejects unknown address or decode-control bits.
- Active-high reset masks both handshakes; on the rising edge it discards a pending response and clears the LED latch. It does not initialize RAM or undo writes already accepted.

## Candidate T80s simulation

- Run `make sim-t80s-adapter` to test T80s pin-level timing without third-party RTL. The adapter shares the T80s clock, assumes `Mode=0`, `T2Write=1`, `IOWait=1`, and uses active-low `WAIT` to keep a data cycle open until its response is registered. Opcode fetches are ordinary memory reads; CPU refresh and interrupt acknowledge do not create bus requests. A bus error returns `0xFF` to the CPU.
- The optional `make sim-t80s-boot T80S_NETLIST=<path>` runs the boot ROM on a generated Verilog `T80s` netlist and checks the RAM access, LED output, and `HALT`. The candidate is [mist-devel/T80 at `f7f776b`](https://github.com/mist-devel/T80/tree/f7f776b54d67dcd6b19d3b97027dfbc6db6f14f4); it is not vendored. With GHDL 5.0.1, analyze `T80_Pack.vhd`, `T80_ALU.vhd`, `T80_MCode.vhd`, `T80_Reg.vhd`, `T80.vhd`, and `T80s.vhd` with `--std=08 -fsynopsys`, then synthesize with `--out=verilog T80s`. For that version, rename the `alu` instance label in a scratch copy of `T80.vhd` to `arithmetic_unit` to avoid a generated `alu_q` name collision; wrap the emitted file in `` `begin_keywords "1364-2005" `` and `` `end_keywords `` so the internal port named `do` is not treated as a SystemVerilog keyword, and give it a `1ns/1ps` timescale. Keep the scratch source and netlist under `build/`, not in Git. This is not a native mixed-language or Quartus check.

## Standalone peripheral simulation

- Run `make sim` for the local regressions, or `make sim-sdram` / `make sim-sdhc` for an individual controller. These use digital device models, not a CPU or a physical board.
- `sdram_ctrl` accepts one byte request at a time after `init_done`. Its 26-bit byte address is `{bank[1:0], row[12:0], column[9:0], lane}`. Write data is masked to the selected lane; writes return `0x00`. Refresh continues while a response is held. The illustrative 50 MHz timing assumes the 64 MiB x16 geometry in the [DE0-CV User Manual, §3.9](https://mm.digikey.com/Volume0/opasdata/d220001/medias/docus/5740/DE0_CV_User_Manual_112.pdf) and ordinary-temperature refresh for the [ISSI IS42S16320D reference](https://media.digikey.com/pdf/Data%20Sheets/ISSI%20PDFs/IS42_45R_S_86400D_16320D_32160D.pdf). Confirm the part marked on U7, timing grade, temperature range, SDRAM clock phase, and pin timing before hardware use.
- `sdhc_reader` initializes automatically after reset. It accepts an unscaled LBA on `rd_valid && rd_ready`, then performs SPI CMD17 and checks all 512 bytes against the card's CRC16. Read the buffer only while `sector_valid` is high. Reissue the request after a read error; reset is required after a failed initialization. The default SPI rates at 50 MHz are 200 kHz for initialization and up to 6.25 MHz for reads. The design never sends card write commands.

## Integrated memory system

- `memory_system` keeps the existing boot ROM, RAM, and LED map, and maps CPU memory `0x8000–0xFFFF` to the first 32 KiB of SDRAM. SDRAM accesses wait for initialization and a controller response. I/O decodes only the low address byte, leaving the full address on the CPU bus.
- I/O port `0x10` reads status (bits 3:0: error, sector valid, busy, initialized); writing `0x01` starts a sector read when ready without waiting for the sector. Ports `0x11–0x14` hold the LBA, least significant byte first. A valid read of `0x15` returns the next sector byte and advances the pointer modulo 512; an accepted start resets the pointer. Invalid commands and reads of unavailable data return `0xFF` with bus error and no side effect.
- `make sim-peripheral-bus` verifies the decoded bus and reset/backpressure with host-side models. The optional `make sim-t80s-system T80S_NETLIST=<path>` runs the diagnostic ROM with the generated core and the actual SystemVerilog controllers against their pin-level models: copy one nonzero-LBA sector into SDRAM, compare all 512 bytes, and check readback, LED, and `HALT`. The test uses accelerated SPI divisors; it does not verify Quartus fitting, SDRAM clock phase, or board behavior.

## Build inputs and Git hygiene

- Track HDL, testbenches, build scripts, and authored Quartus inputs such as `.qpf`, `.qsf`, `.sdc`, and source ROM images. Keep generated databases, waveforms, bitstreams, and local AI session state out of Git. Keep local diagnostic output in `artifacts/` and raw hardware captures in `captures/`.
- Stage explicit paths and inspect `git diff --cached`; do not rely on `.gitignore` alone.

## Verification and hardware safety

- Simulate changed RTL before programming the board. Cover relevant cases such as reset, CPU wait states and duplicate writes, SDRAM initialization, refresh and byte lanes, and SD initialization, read data and timeouts. Use a blank or expendable microSD card for hardware tests; do not send card write commands or program persistent FPGA configuration flash without explicit approval for that operation.
- Verify the board revision, FPGA part, pin assignments, I/O standards, reset polarity, and clock constraints against the Terasic manual and reference design before programming. Use a supported Quartus installation with Cyclone V support for synthesis, fitting, and timing analysis.
- Report the exact checks run. Distinguish document review, simulation, synthesis and timing analysis, and real-board observations. State what was not tested; do not infer board behavior from simulation alone.

## Documentation and PRs

- Write repository documentation and GitHub issue and PR titles and bodies in English.
- Update affected documentation in the same change when behavior, setup, layout, bus or register contracts, or hardware findings change. Include verification results and limitations in the PR description.
