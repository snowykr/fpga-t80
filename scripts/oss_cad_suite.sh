#!/usr/bin/env bash
# Run a tool from the pinned OSS CAD Suite inside the pinned Debian image,
# offline. The repository is mounted read-only at /repo; build/proxy is the
# only writable mount (/work). The suite is fetched once into build/tools/.
# Usage: scripts/oss_cad_suite.sh <native|x64> <container-cwd> <command...>
# x64 is needed for the GHDL Yosys plugin, which the linux-arm64 suite lacks.
set -euo pipefail
OSS_DATE=2026-11-22
BASE_IMAGE=debian@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2
die() { echo "oss_cad_suite: error: $*" >&2; exit 1; }
[ "$#" -ge 3 ] || die "usage: $0 <native|x64> <container-cwd> <command...>"
arch=$1 cwd=$2; shift 2
repo=$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)
if [ "$arch" = native ]; then
    case $(docker version --format '{{.Server.Arch}}') in
        arm64|aarch64) arch=arm64 ;;
        amd64|x86_64)  arch=x64 ;;
        *) die "unsupported Docker server architecture" ;;
    esac
fi
case $arch in
    arm64) platform=linux/arm64 sha=9d8e61a992869b9edc102d32456426022b1856ba26692c43dae3fee3f09c71ed ;;
    x64)   platform=linux/amd64 sha=2aad704349a323e3669e3df73ec893d96fd87c1fc7ef70889e0b0c6a841a0097 ;;
    *) die "architecture must be native or x64" ;;
esac
name=oss-cad-suite-linux-$arch-${OSS_DATE//-/}
suite=$repo/build/tools/$name
if [ ! -x "$suite/oss-cad-suite/bin/yosys" ]; then
    dl=$repo/build/tools/download-$name
    mkdir -p "$dl"
    if [ ! -f "$dl/$name.tgz" ]; then
        curl -fSL -o "$dl/$name.tgz.part" \
            "https://github.com/YosysHQ/oss-cad-suite-build/releases/download/$OSS_DATE/$name.tgz"
        mv "$dl/$name.tgz.part" "$dl/$name.tgz"
    fi
    if command -v sha256sum >/dev/null; then got=$(sha256sum "$dl/$name.tgz" | cut -d' ' -f1)
    else got=$(shasum -a 256 "$dl/$name.tgz" | cut -d' ' -f1); fi
    [ "$got" = "$sha" ] || die "$name.tgz has sha256 $got, expected $sha"
    rm -rf "$suite.tmp" && mkdir -p "$suite.tmp"
    tar -xzf "$dl/$name.tgz" -C "$suite.tmp"
    [ -x "$suite.tmp/oss-cad-suite/bin/yosys" ] || die "unexpected archive layout in $name.tgz"
    mv "$suite.tmp" "$suite"
fi
mkdir -p "$repo/build/proxy"
exec docker run --rm --platform "$platform" --network none \
    --user "$(id -u):$(id -g)" -e HOME=/tmp --tmpfs /tmp \
    -v "$repo:/repo:ro" -v "$repo/build/proxy:/work" -w "$cwd" "$BASE_IMAGE" \
    bash -c 'export PATH="/repo/build/tools/$0/oss-cad-suite/bin:$PATH"; exec "$@"' "$name" "$@"
