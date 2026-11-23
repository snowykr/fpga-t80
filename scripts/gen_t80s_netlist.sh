#!/usr/bin/env bash
# Generate the Verilog-2005 T80s simulation netlist used by the optional
# sim-t80s-boot, sim-t80s-system and sim-de0cv-boot targets.
#
# Usage: scripts/gen_t80s_netlist.sh <t80-upstream-dir> <output.v>
#
# The upstream directory must be the top of an unmodified mist-devel/T80 git
# checkout at T80_REV. The output and the scratch VHDL/work directory must be
# under this repository's build/ directory. GHDL runs in a Debian container:
# the base image is pinned by index digest and apt reads a fixed
# snapshot.debian.org timestamp, so the GHDL package set does not drift.
#
# Environment:
#   T80_NETLIST_GHDL      a GHDL command to run directly instead of Docker,
#                         for example "ghdl" in a Cygwin installation that
#                         ships it. Any version with --synth is accepted, so
#                         the result is not the pinned, reproducible netlist;
#                         run the sim-t80s benches to qualify it.
#   T80_NETLIST_PLATFORM  docker platform, default linux/<docker server arch>
#                         (for reviewing a toolchain change, not normal use)
set -euo pipefail

T80_REV=f7f776b54d67dcd6b19d3b97027dfbc6db6f14f4
BASE_IMAGE=debian@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2
DEBIAN_SNAPSHOT=20261104T212339Z
GHDL_VERSION=5.0.1
VHDL_SOURCES=(T80_Pack.vhd T80_ALU.vhd T80_MCode.vhd T80_Reg.vhd T80.vhd T80s.vhd)

die() { echo "gen_t80s_netlist: error: $*" >&2; exit 1; }
log() { echo "gen_t80s_netlist: $*" >&2; }

[ "$#" -eq 2 ] || die "usage: $0 <t80-upstream-dir> <output.v>"
upstream_arg=$1
output_arg=$2

local_ghdl=${T80_NETLIST_GHDL:-}
for tool in git "${local_ghdl:-docker}"; do
    command -v "$tool" >/dev/null 2>&1 || die "'$tool' is not on PATH"
done
if command -v sha256sum >/dev/null 2>&1; then
    sha256() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then
    sha256() { shasum -a 256 "$1" | cut -d' ' -f1; }
else
    die "neither sha256sum nor shasum is on PATH"
fi

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
repo_root=$(git -C "$script_dir" rev-parse --show-toplevel) ||
    die "cannot locate the project repository from $script_dir"
repo_root=$(cd "$repo_root" && pwd -P)
build_root="$repo_root/build"

# --- Upstream checkout: pinned revision, repository top, no tracked changes.
[ -d "$upstream_arg" ] || die "upstream directory not found: $upstream_arg"
upstream=$(cd "$upstream_arg" && pwd -P)
prefix=$(git -C "$upstream" rev-parse --show-prefix 2>/dev/null) ||
    die "$upstream is not a git checkout"
[ -z "$prefix" ] ||
    die "$upstream is not the top of its own git checkout (prefix '$prefix')"
head=$(git -C "$upstream" rev-parse HEAD) || die "cannot read HEAD of $upstream"
[ "$head" = "$T80_REV" ] ||
    die "$upstream is at $head, expected pinned T80 revision $T80_REV"
status=$(git -C "$upstream" status --porcelain --untracked-files=no) ||
    die "git status failed in $upstream"
[ -z "$status" ] || die "$upstream has modified tracked files:
$status"
for f in "${VHDL_SOURCES[@]}"; do
    git -C "$upstream" cat-file -e "$T80_REV:$f" 2>/dev/null ||
        die "$f is not tracked at $T80_REV"
    git -C "$upstream" show "$T80_REV:$f" | cmp -s - "$upstream/$f" ||
        die "$upstream/$f differs from $T80_REV:$f"
done

# --- Output and scratch locations: both must stay under build/.
case "$output_arg" in
    /*) output_abs=$output_arg ;;
    *)  output_abs="$PWD/$output_arg" ;;
esac
case "/$output_abs/" in
    */../*|*/./*) die "output path must not contain '.' or '..' components: $output_arg" ;;
esac
case "$output_abs" in
    *.v) ;;
    *) die "output path must end in .v: $output_arg" ;;
esac
case "$output_abs" in
    "$build_root"/*) ;;
    *) die "output must be under $build_root/: $output_arg" ;;
esac
mkdir -p "$(dirname "$output_abs")"
output_dir=$(cd "$(dirname "$output_abs")" && pwd -P)
case "$output_dir/" in
    "$build_root"/*) ;;
    *) die "output directory resolves outside $build_root/: $output_dir" ;;
esac
output="$output_dir/$(basename "$output_abs")"
work="$output_dir/$(basename "$output" .v).work"
[ ! -L "$work" ] || die "scratch path is a symlink: $work"
# Never leave a previous netlist in place if this run fails.
rm -f "$output"
rm -rf "$work"
mkdir -p "$work/src" "$work/obj"

# --- Scratch VHDL: exported from the pinned commit, with one instance rename
# that avoids a generated 'alu_q' name collision in the GHDL 5.0.1 output.
for f in "${VHDL_SOURCES[@]}"; do
    git -C "$upstream" show "$T80_REV:$f" > "$work/src/$f"
done
alu_pattern='^[[:space:]]*alu : T80_ALU$'
count=$(grep -c -E "$alu_pattern" "$work/src/T80.vhd" || true)
[ "$count" = 1 ] || die "expected exactly one 'alu : T80_ALU' instance in T80.vhd, found $count"
sed -E 's/^([[:space:]]*)alu : T80_ALU$/\1arithmetic_unit : T80_ALU/' \
    "$work/src/T80.vhd" > "$work/src/T80.vhd.tmp"
mv "$work/src/T80.vhd.tmp" "$work/src/T80.vhd"
changed=$(diff "$upstream/T80.vhd" "$work/src/T80.vhd" | grep -c '^[<>]' || true)
[ "$changed" = 2 ] || die "scratch T80.vhd should differ from upstream by one line, got $changed diff lines"
grep -q -E '^[[:space:]]*arithmetic_unit : T80_ALU$' "$work/src/T80.vhd" ||
    die "instance rename did not apply"

if [ -n "$local_ghdl" ]; then
    # --- Local GHDL. Only paths relative to the scratch directory are used,
    # so a wrapper that exposes just the current directory also works.
    (
        cd "$work"
        "$local_ghdl" --version > ghdl-version.txt
        "$local_ghdl" -a --std=08 -fsynopsys --workdir=obj src/T80_Pack.vhd \
            src/T80_ALU.vhd src/T80_MCode.vhd src/T80_Reg.vhd src/T80.vhd src/T80s.vhd
        "$local_ghdl" --synth --std=08 -fsynopsys --workdir=obj --out=verilog T80s \
            > t80s.raw.v
    ) 2> "$work/ghdl.log" || {
        cat "$work/ghdl.log" >&2
        die "GHDL analysis/synthesis failed (log: $work/ghdl.log)"
    }
else
    # --- Toolchain image: pinned base digest + pinned Debian snapshot.
    server_arch=$(docker version --format '{{.Server.Arch}}') ||
        die "cannot reach the Docker daemon"
    platform=${T80_NETLIST_PLATFORM:-linux/$server_arch}
    case "$platform" in
        linux/amd64|linux/arm64) ;;
        *) die "unsupported platform '$platform' (use linux/amd64 or linux/arm64)" ;;
    esac
    image="fpga-t80-ghdl:${GHDL_VERSION}-${DEBIAN_SNAPSHOT}-${platform//\//-}"
    inspect_format='{{index .Config.Labels "fpga-t80.base"}} {{index .Config.Labels "fpga-t80.snapshot"}} {{.Os}}/{{.Architecture}}'
    image_expected="$BASE_IMAGE $DEBIAN_SNAPSHOT $platform"
    image_found=$(docker image inspect --format "$inspect_format" "$image" 2>/dev/null || true)
    if [ "$image_found" != "$image_expected" ]; then
        [ -z "$image_found" ] ||
            die "existing image $image is '$image_found', expected '$image_expected'; remove it and rerun"
        log "creating $image from $BASE_IMAGE ($platform) with snapshot $DEBIAN_SNAPSHOT"
        # docker create/commit, not docker build: the legacy builder ignores
        # --platform and would silently reuse a cached native base image.
        install_script="rm -f /etc/apt/sources.list.d/* /etc/apt/sources.list
    printf '%s\n' 'Types: deb' \
      'URIs: http://snapshot.debian.org/archive/debian/$DEBIAN_SNAPSHOT' \
      'Suites: trixie' 'Components: main' \
      'Signed-By: /usr/share/keyrings/debian-archive-keyring.pgp' \
      > /etc/apt/sources.list.d/snapshot.sources
    apt-get -o Acquire::Check-Valid-Until=false -o Acquire::Retries=3 update
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ghdl-llvm
    rm -rf /var/lib/apt/lists/*"
        cid=$(docker create --platform "$platform" "$BASE_IMAGE" sh -eu -c "$install_script") ||
            die "cannot create a container from $BASE_IMAGE"
        if ! docker start -a "$cid" >&2; then
            docker rm -f "$cid" >/dev/null 2>&1 || true
            die "installing ghdl-llvm from snapshot $DEBIAN_SNAPSHOT failed"
        fi
        docker commit \
            --change "LABEL fpga-t80.base=$BASE_IMAGE fpga-t80.snapshot=$DEBIAN_SNAPSHOT" \
            --change 'CMD ["/bin/sh"]' "$cid" "$image" >/dev/null || {
            docker rm -f "$cid" >/dev/null 2>&1 || true
            die "docker commit of $image failed"
        }
        docker rm "$cid" >/dev/null
        image_found=$(docker image inspect --format "$inspect_format" "$image") ||
            die "cannot inspect $image"
        [ "$image_found" = "$image_expected" ] ||
            die "created image $image is '$image_found', expected '$image_expected'"
    fi
    image_id=$(docker image inspect --format '{{.Id}}' "$image") || die "cannot inspect $image"

    # --- Analyze and synthesize, offline, as the invoking user.
    docker run --rm --platform "$platform" --network none --read-only \
        --tmpfs /tmp --user "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "$work:/work" -w /work "$image" sh -eu -c '
            expected=$1
            arch=$(dpkg --print-architecture)
            [ "$arch" = "$2" ] ||
                { echo "container architecture is $arch, expected $2" >&2; exit 1; }
            ghdl --version > ghdl-version.txt
            head -n 1 ghdl-version.txt | grep -q "^GHDL $expected " ||
                { echo "unexpected GHDL version: $(head -n 1 ghdl-version.txt)" >&2; exit 1; }
            grep -q "llvm" ghdl-version.txt ||
                { echo "GHDL is not the LLVM backend" >&2; exit 1; }
            dpkg-query -W -f "\${Package} \${Version} \${Architecture}\n" ghdl-llvm >> ghdl-version.txt
            cd src
            ghdl -a --std=08 -fsynopsys --workdir=../obj T80_Pack.vhd T80_ALU.vhd \
                T80_MCode.vhd T80_Reg.vhd T80.vhd T80s.vhd
            ghdl --synth --std=08 -fsynopsys --workdir=../obj --out=verilog T80s \
                > ../t80s.raw.v
        ' sh "$GHDL_VERSION" "${platform#linux/}" 2> "$work/ghdl.log" || {
            cat "$work/ghdl.log" >&2
            die "GHDL analysis/synthesis failed (log: $work/ghdl.log)"
        }
fi

raw="$work/t80s.raw.v"
[ -s "$raw" ] || die "GHDL produced an empty netlist"
grep -q '^module T80s$' "$raw" || die "netlist has no 'module T80s'"
if grep -q -E '^`(timescale|begin_keywords|end_keywords)' "$raw"; then
    die "raw netlist already contains compiler directives; wrapper would be ambiguous"
fi

# --- Wrap: 1ns/1ps timescale and Verilog-2005 keywords (the netlist has a
# port named 'do', which is a SystemVerilog keyword).
tmp="$output.tmp.$$"
trap 'rm -f "$tmp"' EXIT
{
    printf '`timescale 1ns/1ps\n`begin_keywords "1364-2005"\n'
    cat "$raw"
    printf '\n`end_keywords\n'
} > "$tmp"
mv -f "$tmp" "$output"
trap - EXIT

log "toolchain: $(head -n 1 "$work/ghdl-version.txt")"
if [ -n "$local_ghdl" ]; then
    log "local GHDL '$local_ghdl': not the pinned toolchain; qualify with 'make sim-t80s'"
else
    log "package:   $(tail -n 1 "$work/ghdl-version.txt")"
    log "image:     $image ($image_id)"
fi
log "raw sha256:     $(sha256 "$raw")  $raw"
log "wrapped sha256: $(sha256 "$output")  $output"
