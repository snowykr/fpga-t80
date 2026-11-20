# Repository Guidelines

## Project scope

- Target the Terasic DE0-CV (Cyclone V). The working baseline is a T80 Z80-compatible VHDL soft core inside the FPGA, with a SystemVerilog CPU-bus adapter, address decoder, SDRAM controller, and microSD controller. T80 is not an 8085 core.
- Keep T80-specific bus timing in the adapter. Give the peripheral logic a CPU-independent request/response interface so a different Z80 core can reuse it. Document the memory map, I/O addresses, and handshake; one CPU access must result in one downstream transaction.
- Start with a small on-chip boot ROM and RAM, then verify SDRAM and SPI microSD independently before integrating them. The initial SD target is read-only SDHC sector access. Treat MMC compatibility, SD writes, FAT, and SD boot as separate requirements; do not assume they are required. Confirm that the assignment permits T80 and mixed-language RTL before treating that choice as final.
- Keep third-party HDL separate from project-authored RTL. When importing T80, record the upstream repository and exact revision, preserve copyright and license notices, and include the required notices with any distributed binaries.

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
