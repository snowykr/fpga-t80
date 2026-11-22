#!/usr/bin/env bash
# Verilator --lint-only -Wall over each project-authored SystemVerilog top,
# with and without SYNTHESIS. The VHDL T80s is replaced by a port stub.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(git -C "$here" rev-parse --show-toplevel)
out=$repo/build/proxy/lint
mkdir -p "$out"
cat > "$out/T80s.sv" <<'SV'
// Lint-only port stub for the VHDL T80s entity (mist-devel/T80 f7f776b).
/* verilator lint_off UNUSEDPARAM */
module T80s #(parameter integer Mode = 0, parameter integer T2Write = 1,
              parameter integer IOWait = 1) (
    input  logic        RESET_n, CLK, CEN, WAIT_n, INT_n, NMI_n, BUSRQ_n,
    output logic        M1_n, MREQ_n, IORQ_n, RD_n, WR_n, RFSH_n, HALT_n, BUSAK_n,
    input  logic        OUT0,
    output logic [15:0] A,
    input  logic [7:0]  DI,
    output logic [7:0]  DO
);
    timeunit 1ns;
    timeprecision 1ps;
    /* verilator lint_off UNUSEDSIGNAL */
    wire unused = &{RESET_n, CLK, CEN, WAIT_n, INT_n, NMI_n, BUSRQ_n, OUT0, DI};
    /* verilator lint_on UNUSEDSIGNAL */
    assign {M1_n, MREQ_n, IORQ_n, RD_n, WR_n, RFSH_n, HALT_n, BUSAK_n} = '1;
    assign A = '0;
    assign DO = '0;
endmodule
SV
sv() { printf '/repo/rtl/%s.sv ' "$@"; }
status=0
for top in boot_fabric t80s_bus_adapter sdram_ctrl sdhc_reader peripheral_bus memory_system de0cv_boot de0cv_system; do
    case $top in
        peripheral_bus) files=$(sv boot_fabric peripheral_bus) ;;
        memory_system)  files=$(sv boot_fabric peripheral_bus memory_system sdram_ctrl sdhc_reader) ;;
        de0cv_boot)     files="/work/lint/T80s.sv $(sv boot_fabric t80s_bus_adapter de0cv_boot)" ;;
        de0cv_system)   files="/work/lint/T80s.sv $(sv boot_fabric peripheral_bus memory_system sdram_ctrl sdhc_reader t80s_bus_adapter de0cv_system)" ;;
        *)              files=$(sv "$top") ;;
    esac
    for define in "" -DSYNTHESIS; do
        log=$out/$top${define:+.synthesis}.log
        "$here/oss_cad_suite.sh" native /repo verilator --lint-only -Wall -Wno-fatal $define \
            --top-module "$top" --Mdir /tmp/obj $files > "$log" 2>&1 || status=1
        grep -h '^%' "$log" | grep -v '^%Warning-.*: \.\.\.' | sed "s|^|$top${define:+ $define}: |" || true
        if grep -q '^%Error' "$log"; then status=1; fi
    done
done
exit $status
