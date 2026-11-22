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
- The optional `make sim-t80s-boot` runs the boot ROM on a generated Verilog `T80s` netlist and checks the RAM access, LED output, and `HALT`. The candidate is [mist-devel/T80 at `f7f776b`](https://github.com/mist-devel/T80/tree/f7f776b54d67dcd6b19d3b97027dfbc6db6f14f4); it is not vendored. This is not a native mixed-language or Quartus check.
- `make t80s-netlist` (needs Docker) writes the netlist to `build/t80-netlist/t80s-1364.v`, the default `T80S_NETLIST`; pass `T80S_NETLIST=<path>` to use another file. `scripts/gen_t80s_netlist.sh` checks the upstream checkout against the pinned revision and runs GHDL 5.0.1 from a digest-pinned Debian image: it analyzes `T80_Pack.vhd`, `T80_ALU.vhd`, `T80_MCode.vhd`, `T80_Reg.vhd`, `T80.vhd`, and `T80s.vhd` with `--std=08 -fsynopsys` and synthesizes with `--out=verilog T80s`. In a scratch copy of `T80.vhd` it renames the `alu` instance label to `arithmetic_unit` to avoid a generated `alu_q` name collision. It wraps the emitted file in `` `begin_keywords "1364-2005" `` and `` `end_keywords `` so the internal port named `do` is not treated as a SystemVerilog keyword, and gives it a `1ns/1ps` timescale. The scratch source and netlist stay under `build/`, not in Git.
- `rom/*.asm` are the sources of the ROM images. `make check-roms` (needs Docker) assembles them with z80asm 1.8-2+b1 from a digest-pinned Debian image and compares the 4 KiB byte maps with the tracked `.hex` files; `make roms` regenerates `rom/interrupt.hex` only, because `boot.hex` and `sector_copy.hex` keep their hand-written comments.
- `make sim-t80s-interrupt T80S_NETLIST=<path>` covers a maskable IM 1 interrupt taken from `HALT` and during a wait state, a masked interrupt, and an NMI, with stalls injected on both handshakes. It checks one request per CPU data cycle and none during interrupt acknowledge or refresh. The adapter supplies no interrupt vector: the CPU sees the last byte it read, so IM 0 and IM 2 are unsupported. `make sim-t80s` runs every bench that needs the netlist.

## Standalone peripheral simulation

- Run `make sim` for the local regressions, or `make sim-sdram` / `make sim-sdhc` for an individual controller. These use digital device models, not a CPU or a physical board.
- Add `WAVES=vcd` or `WAVES=fst` to any simulation target to also write `build/waves/<bench>.<ext>` for GTKWave. `sim/wave_dump.sv` is compiled into every bench as an idle second root, so results do not change without the option. The full system bench writes about 100 MB of VCD; prefer FST there.
- The benches use only constructs that Icarus Verilog 11.0, 12.0 and 13.0 accept. Keep it that way: Windows installers commonly ship 11 or 12.
- `sdram_ctrl` accepts one byte request at a time after `init_done`. Its 26-bit byte address is `{bank[1:0], row[12:0], column[9:0], lane}`. Write data is masked to the selected lane; writes return `0x00`. Refresh continues while a response is held. Read data is captured on the CAS-latency edge (READ+2 with CL=2) in the zero-skew model; on the board the capture edge also depends on the SDRAM clock phase and I/O delays.
- SDRAM reset: until the first initialization completes, reset restarts the whole power-up sequence with CKE low. After that, reset only flushes the host handshake. An access that was already accepted still runs to its precharge, so an accepted write is never dropped and no row stays open; its response is discarded, refresh keeps running while reset is held, and the device stays initialized with its data. `initialized` relies on its power-up value; reconfigure the FPGA to force a new SDRAM initialization.
- The SDRAM model checks pins only: initialization order, tRCD/tRAS/tRP/tRFC/tMRD/tWR in cycles, tRAS(max), the refresh deadline, and read data driven only on the CAS-latency edge. The illustrative 50 MHz timing assumes the 64 MiB x16 geometry in the [DE0-CV User Manual, §3.9](https://mm.digikey.com/Volume0/opasdata/d220001/medias/docus/5740/DE0_CV_User_Manual_112.pdf) and ordinary-temperature refresh for the [ISSI IS42S16320D reference](https://media.digikey.com/pdf/Data%20Sheets/ISSI%20PDFs/IS42_45R_S_86400D_16320D_32160D.pdf). Confirm the part marked on U7, timing grade, temperature range, SDRAM clock phase, and pin timing before hardware use.
- `sdhc_reader` initializes automatically after reset. It accepts an unscaled LBA on `rd_valid && rd_ready`, then performs SPI CMD17 and checks all 512 bytes against the card's CRC16. Read the buffer only while `sector_valid` is high; the read is registered, so `buf_data` shows the byte at the `buf_addr` sampled on the previous clock edge. Reissue the request after a read error; reset is required after a failed initialization. The default SPI rates at 50 MHz are 200 kHz for initialization and up to 6.25 MHz for reads. The design never sends card write commands.

## Lint and synthesis proxy

- `make lint` runs Verilator `--lint-only -Wall` over every authored top, with and without `SYNTHESIS`, using a port stub for the VHDL `T80s`. Keep its output empty; annotate an intentional exception next to the code.
- `make synth-proxy` maps `boot_fabric`, `sdhc_reader`, `memory_system`, and `de0cv_boot` (with the T80 VHDL) for Cyclone V with Yosys `synth_intel_alm` and prints block-RAM, register, and LUT counts. Both targets need Docker and fetch the pinned OSS CAD Suite into `build/tools/` (about 6 GB). This is open-source proxy evidence only: no ALM packing, fitting, or timing, and not a Quartus result.
- Keep memories inferable as block RAM: read each array through its own register with a plain enable and no reset, and select between sources after those registers. The boot ROM, boot RAM, and SD sector buffer map to M10K in the proxy flow (8, and 1 block). Define `SYNTHESIS` for synthesis; the ROM zero-fill loop in `boot_fabric` is simulation-only.

## Integrated memory system

- `memory_system` keeps the existing boot ROM, RAM, and LED map, and maps CPU memory `0x8000–0xFFFF` to the first 32 KiB of SDRAM. SDRAM accesses wait for initialization and a controller response. I/O decodes only the low address byte, leaving the full address on the CPU bus.
- I/O port `0x10` reads status (bits 3:0: error, sector valid, busy, initialized); writing `0x01` starts a sector read when ready without waiting for the sector. Ports `0x11–0x14` hold the LBA, least significant byte first. A valid read of `0x15` returns the next sector byte and advances the pointer modulo 512; an accepted start resets the pointer. Invalid commands and reads of unavailable data return `0xFF` with bus error and no side effect.
- `make sim-peripheral-bus` verifies the decoded bus and reset/backpressure with host-side models. The optional `make sim-t80s-system T80S_NETLIST=<path>` runs the diagnostic ROM with the generated core and the actual SystemVerilog controllers against their pin-level models: copy one nonzero-LBA sector into SDRAM, compare all 512 bytes, and check readback, LED, and `HALT`. The test uses accelerated SPI divisors; it does not verify Quartus fitting, SDRAM clock phase, or board behavior.

## Build inputs and Git hygiene

- Track HDL, testbenches, build scripts, and authored Quartus inputs such as `.qpf`, `.qsf`, `.sdc`, and source ROM images. Keep generated databases, waveforms, bitstreams, and local AI session state out of Git. Keep local diagnostic output in `artifacts/` and raw hardware captures in `captures/`.
- Stage explicit paths and inspect `git diff --cached`; do not rely on `.gitignore` alone.

## DE0-CV boot project

- `make prepare-t80` checks out the pinned, unmodified VHDL sources under ignored `build/`. `make quartus-boot` uses those sources (not the generated Verilog simulation netlist) with `quartus/de0cv_boot.qpf`. Run it on a supported Quartus host with Cyclone V installed. The expected volatile output is `quartus/output_files/de0cv_boot.sof`; the target only compiles and does not program hardware.
- The reference project uses only `CLOCK_50`, `KEY0`, and `LEDR[7:0]`. It does not drive SDRAM or microSD. `make sim-de0cv-boot T80S_NETLIST=<path>` runs from `quartus/` with the board wrapper's default ROM path and checks that power-up and a `KEY0` press/release both reach LED `0xA5`. This does not establish that the QSF/SDC fits or closes timing.

## Verification and hardware safety

- Simulate changed RTL before programming the board. Cover relevant cases such as reset, CPU wait states and duplicate writes, SDRAM initialization, refresh and byte lanes, and SD initialization, read data and timeouts. Use a blank or expendable microSD card for hardware tests; do not send card write commands or program persistent FPGA configuration flash without explicit approval for that operation.
- Confirm the actual DE0-CV revision and FPGA marking before using the reference boot project. Identify the SDRAM package marking before adding external-memory timing constraints; U7 is the SDRAM on the Rev. C schematic, not FPGA pin U7. The [Terasic manual](https://mm.digikey.com/Volume0/opasdata/d220001/medias/docus/5740/DE0_CV_User_Manual_112.pdf), tables 3-2/3-4/3-6/3-12/3-13, lists `CLOCK_50` at M9, active-low `KEY0` at U7, active-high `LEDR`, and the microSD and SDRAM connections. Use a synchronized `KEY0` reset for the design rather than assuming the board's separate `RESET_N`/`DEV_CLRN` pin is an ordinary user input.
- Use a supported Windows or Linux Quartus installation with Cyclone V device support (for example, [Quartus Prime Lite 25.1 for Linux](https://www.altera.com/downloads/fpga-development-tools/quartus-prime-lite-edition-design-software-version-25-1-linux)). Fit the native VHDL/SystemVerilog design and check timing before any download. Constrain the 50 MHz input and the SDRAM forwarded clock and external DQ/control paths against the fitted part; do not copy the manual's 100 MHz SDRAM demo timing into the 50 MHz design. Review unconstrained paths and both setup and hold.
- With the board connected, use `jtagconfig` to verify the JTAG chain. Test with a volatile `.sof` only after fitting and timing pass. For the integrated diagnostic, provide a prepared, expendable card with known data at LBA `0x1234`. The simulation's `0xC1` LED signature is specific to the modeled sector; only expect it on hardware for the same payload.
- Report the exact checks run. Distinguish document review, simulation, synthesis and timing analysis, and real-board observations. State what was not tested; do not infer board behavior from simulation alone.

## Documentation and PRs

- Write repository documentation and GitHub issue and PR titles and bodies in English.
- Update affected documentation in the same change when behavior, setup, layout, bus or register contracts, or hardware findings change. Include verification results and limitations in the PR description.
