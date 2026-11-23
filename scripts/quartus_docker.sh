#!/usr/bin/env bash
# Run a Quartus Prime Lite command-line tool from a local Docker image, for
# hosts without a native Quartus (for example an Apple Silicon Mac).
#
#   scripts/quartus_docker.sh install <dir>   build the image from the two
#       files downloaded from Altera into <dir> (needs a free account):
#         QuartusLiteSetup-25.1std.0.1129-linux.run
#         cyclonev-25.1std.0.1129.qdz
#       This accepts the Quartus license on your behalf (--accept_eula 1).
#   scripts/quartus_docker.sh <tool> [args...]   run a tool in the current
#       directory, e.g. "quartus_sh --flow compile de0cv_boot" in quartus/.
#
# The image is linux/amd64. The repository is mounted at its own path, so
# the current directory must be inside it. Nothing here can reach a
# USB-Blaster: this compiles and analyses only.
set -euo pipefail

VERSION=25.1std.0.1129
BASE_IMAGE=ubuntu:22.04
IMAGE="${QUARTUS_IMAGE:-fpga-t80-quartus:$VERSION}"
INSTALL_DIR=/opt/altera_lite/25.1std
SETUP="QuartusLiteSetup-$VERSION-linux.run"
SETUP_SHA1=ce0773469eacab5b7035c175484625f4ec3737d1
DEVICE="cyclonev-$VERSION.qdz"
DEVICE_SHA1=a7225ec1bd36ccfd6826ea6273df5d21dd95633b

die() { echo "quartus_docker: $*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "'docker' is not on PATH"
[ $# -ge 1 ] || die "usage: $0 install <dir> | <tool> [args...]"
repo="$(cd "$(dirname "$0")/.." && pwd -P)"

if [ "$1" = install ]; then
    [ $# -eq 2 ] || die "usage: $0 install <dir>"
    dir="$(cd "$2" && pwd -P)"
    for pair in "$SETUP:$SETUP_SHA1" "$DEVICE:$DEVICE_SHA1"; do
        file="${pair%%:*}"
        [ -f "$dir/$file" ] || die "missing $dir/$file"
        echo "${pair##*:}  $dir/$file" | shasum -a 1 -c - >/dev/null ||
            die "SHA-1 mismatch for $file"
    done
    chmod +x "$dir/$SETUP"
    docker rm -f fpga-t80-quartus-install >/dev/null 2>&1 || true
    # docker create/commit, not docker build: the installer is 3.4 GB and
    # must not be copied into a build context or an image layer.
    docker create --name fpga-t80-quartus-install --platform linux/amd64 \
        -v "$dir:/installer:ro" "$BASE_IMAGE" sh -eu -c "
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends ca-certificates locales \
    libglib2.0-0 libfontconfig1 libfreetype6 libx11-6 libxext6 libxrender1 \
    libxtst6 libxi6 libsm6 libice6 libxft2 libxss1 libpng16-16 libncurses5 \
    libtinfo5 zlib1g libbz2-1.0 liblzma5 libexpat1 libudev1 make procps
locale-gen en_US.UTF-8
rm -rf /var/lib/apt/lists/*
cd /tmp
/installer/$SETUP --mode unattended --unattendedmodeui none --accept_eula 1 \
    --installdir $INSTALL_DIR \
    --disable-components quartus_help,arria_lite,cyclone,cyclone10lp,max,max10,quartus_update,riscfree,questa_fse,questa_fe
rm -rf /tmp/*
test -x $INSTALL_DIR/quartus/bin/quartus_sh
" >/dev/null
    docker start -a fpga-t80-quartus-install ||
        { docker rm -f fpga-t80-quartus-install >/dev/null; die "installation failed"; }
    echo "quartus_docker: saving $IMAGE (about 10 GB, takes several minutes)" >&2
    docker commit --change 'CMD ["/bin/bash"]' --change 'ENV LANG=en_US.UTF-8' \
        --change "ENV QUARTUS_ROOTDIR=$INSTALL_DIR/quartus" \
        --change "ENV PATH=$INSTALL_DIR/quartus/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        fpga-t80-quartus-install "$IMAGE" >/dev/null
    docker rm fpga-t80-quartus-install >/dev/null
    exec docker run --rm --platform linux/amd64 "$IMAGE" quartus_sh --version
fi

docker image inspect "$IMAGE" >/dev/null 2>&1 ||
    die "image $IMAGE not found; run '$0 install <dir>' first"
cwd="$(pwd -P)"
case "$cwd/" in
    "$repo"/*) ;;
    *) die "run this from inside $repo" ;;
esac
exec docker run --rm --platform linux/amd64 --user "$(id -u):$(id -g)" -e HOME=/tmp \
    -v "$repo:$repo" -w "$cwd" "$IMAGE" "$@"
