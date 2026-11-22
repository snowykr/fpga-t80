#!/usr/bin/env bash
# Open-source Cyclone V synthesis proxy: yosys-slang for the SystemVerilog,
# ghdl-yosys-plugin for T80, Yosys synth_intel_alm for mapping. This is not
# Quartus evidence: no ALM packing, fitting, or timing analysis.
# Usage: scripts/synth_proxy.sh [top...]
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
repo=$(git -C "$here" rev-parse --show-toplevel)
out=$repo/build/proxy/synth
mkdir -p "$out"
sv() { printf '/repo/rtl/%s.sv ' "$@"; }
t80=/repo/build/t80-eval/upstream
status=0
for top in ${*:-boot_fabric sdhc_reader memory_system de0cv_boot de0cv_system}; do
    arch=native cwd=/repo pads=-noiopad vhdl=
    case $top in
        boot_fabric|sdhc_reader) files=$(sv "$top") ;;
        memory_system) files=$(sv boot_fabric peripheral_bus memory_system sdram_ctrl sdhc_reader) ;;
        de0cv_boot|de0cv_system)
            # Board tops: keep I/O buffers; ROM_FILE is relative to quartus/.
            if [ "$top" = de0cv_boot ]; then files=$(sv boot_fabric t80s_bus_adapter de0cv_boot)
            else files=$(sv boot_fabric peripheral_bus memory_system sdram_ctrl sdhc_reader t80s_bus_adapter de0cv_system); fi
            arch=x64 cwd=/repo/quartus pads=
            vhdl="plugin -i ghdl
ghdl --std=08 -fsynopsys $t80/T80_Pack.vhd $t80/T80_ALU.vhd $t80/T80_MCode.vhd $t80/T80_Reg.vhd $t80/T80.vhd $t80/T80s.vhd -e T80s" ;;
        *) echo "synth_proxy: unknown top $top" >&2; exit 2 ;;
    esac
    o=/work/synth/$top
    cat > "$out/$top.ys" <<YS
plugin -i slang
$vhdl
read_slang -D SYNTHESIS --unroll-limit=10000 --top $top $files
hierarchy -check -top $top
synth_intel_alm -family cyclonev -top $top $pads -run begin:map_bram
tee -q -o $o.memories.txt dump t:\$mem_v2
synth_intel_alm -family cyclonev -top $top $pads -run map_bram:
tee -o $o.stat.txt stat
tee -o $o.check.txt check -assert
select -assert-none t:\$_DLATCH* t:\$_DLATCHSR* t:\$dlatch* t:\$adlatch*
YS
    if ! "$here/oss_cad_suite.sh" "$arch" "$cwd" yosys -q -l "$o.log" -s "/work/synth/$top.ys" >/dev/null; then
        echo "$top: FAILED (see $out/$top.log)"; status=1; continue
    fi
    awk -v top="$top" '$2 ~ /^MISTRAL_/ { n[$2] = $1; if ($2 ~ /^MISTRAL_ALUT/) alut += $1 }
        END { printf "%s: M10K=%d MLAB=%d FF=%d ALUT=%d, no latches, check clean\n", top,
              n["MISTRAL_M10K"], n["MISTRAL_MLAB"], n["MISTRAL_FF"], alut }' "$out/$top.stat.txt"
    awk '/cell \$mem_v2/ { m = $NF }
         /RD_CLK_ENABLE/ { print "  " m ": " ($NF ~ /0$/ ? "asynchronous read (no M10K)" : "synchronous read") }' \
        "$out/$top.memories.txt"
done
exit $status
