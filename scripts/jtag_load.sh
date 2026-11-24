#!/usr/bin/env bash
# Load a compiled DE0-CV project into the FPGA's volatile configuration
# memory (SRAM) through the on-board USB-Blaster, using openFPGALoader. The
# configuration is lost at power-off; this script never writes the
# configuration flash.
#
#   scripts/jtag_load.sh <boot|system|diag>
#
# It refuses to load unless the fitted pins match the QSF and the JTAG chain
# shows exactly the DE0-CV FPGA. Quartus is needed once per build to convert
# the .sof into an SVF file: set QUARTUS_CPF, or the Docker wrapper is used.
set -euo pipefail

IDCODE=0x2b050dd   # Cyclone V 5CEBA4
die() { echo "jtag_load: $*" >&2; exit 1; }

[ $# -eq 1 ] || die "usage: $0 <boot|system|diag>"
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
project="de0cv_$1"
out="$repo/quartus/output_files"
[ -f "$out/$project.sof" ] || die "$out/$project.sof not found; run 'make quartus-$1' first"
command -v openFPGALoader >/dev/null 2>&1 || die "'openFPGALoader' is not on PATH"

python3 "$repo/scripts/check_quartus_pins.py" "$repo/quartus/$project.qsf" "$out/$project.pin"

if [ ! -f "$out/$project.svf" ] || [ "$out/$project.sof" -nt "$out/$project.svf" ]; then
    # 6 MHz and 3.3 V are what the USB-Blaster and this board use; "-n p"
    # writes the configure-only sequence.
    (cd "$out" && ${QUARTUS_CPF:-"$repo/scripts/quartus_docker.sh" quartus_cpf} \
        -c -q 6MHz -g 3.3 -n p "$project.sof" "$project.svf" >/dev/null) ||
        die "could not convert $project.sof to SVF"
fi

# The first scan after plugging in often times out, so allow a few tries.
found=""
for _ in 1 2 3 4 5; do
    scan="$(openFPGALoader -c usb-blaster --detect 2>&1 || true)"
    if echo "$scan" | grep -q "idcode $IDCODE"; then
        [ "$(echo "$scan" | grep -c '^index ')" = 1 ] || die "more than one device on the JTAG chain"
        found=yes
        break
    fi
done
[ -n "$found" ] || die "no FPGA with IDCODE $IDCODE on the USB-Blaster (board powered and connected?)"

echo "jtag_load: loading $project into SRAM (volatile)" >&2
openFPGALoader -c usb-blaster --write-sram "$out/$project.svf"
