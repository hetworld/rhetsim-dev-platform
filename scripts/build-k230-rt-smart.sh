#!/usr/bin/env bash
# Build the K230 big-core firmware: a no-V RT-Smart kernel followed by a
# generic OpenSBI payload with the big-core device tree embedded.
#
# The big core (CPU1) boots this image at 0x0020_0000; OpenSBI's payload
# offset is 0x0002_0000, so RT-Smart's link address 0x0022_0000 matches the
# SDK's big-core layout. The K230 SDK's own big-core platform
# (kendryte/fpgac908) targets the FPGA board and uses C908 custom CSRs, so
# this script reuses the generic platform with the K230 SoC patches and a
# K230-specific FDT (env/instances/canmv-k230/rt-smart.dts).
#
# RT-Smart is built from the SDK source with a small patch that disables RVV
# (the simulator's C908 profile has no vector unit), selects the SBI timer
# path and drops the SDK media/inter-core components for this first milestone.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

SDK="${RHETSIM_K230_SDK:-$REPOS_DIR/k230_sdk}"
DTS="$ROOT/env/instances/canmv-k230/rt-smart.dts"
PATCH="$ROOT/env/instances/canmv-k230/patches/rt-smart/k230-rt-smart.patch"
ROMFS=""
TOOLCHAIN="${RHETSIM_K230_RTT_TOOLCHAIN:-$SHARED_DIR/toolchain/k230-rtt/riscv64-linux-musleabi_for_x86_64-pc-linux-gnu}"
TOOLCHAIN_URL="https://download.rt-thread.org/rt-smart/riscv64/riscv64-unknown-linux-musl-rv64imafdcv-lp64d-20230420.tar.bz2"
TOOLCHAIN_MD5="e6c0ce95844595eb0153db8dfaa74bcb"
SCONS="${RHETSIM_SCONS:-$(command -v scons || true)}"

while [ $# -gt 0 ]; do
    case "$1" in
        --toolchain) TOOLCHAIN="$2"; shift 2 ;;
        --toolchain=*) TOOLCHAIN="${1#*=}"; shift ;;
        --romfs) ROMFS="$2"; shift 2 ;;
        --romfs=*) ROMFS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--toolchain DIR] [--romfs DIR]"
            echo "  env: RHETSIM_K230_SDK, RHETSIM_K230_RTT_TOOLCHAIN, RHETSIM_SCONS"
            echo "  --romfs DIR  copy DIR into the kernel romfs (guest test apps)"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

RTT_SRC="$SDK/src/big/rt-smart/kernel"
OSBI_SRC="$SDK/src/common/opensbi"
require_dir "$RTT_SRC"
require_file "$OSBI_SRC/Makefile"
require_file "$DTS"
require_file "$PATCH"
require_cmd make
require_cmd rsync
require_cmd patch
require_cmd python3
require_cmd curl
require_cmd riscv64-linux-gnu-gcc

if [ ! -x "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-gcc" ]; then
    log "downloading the RT-Smart musl toolchain (108 MiB) from $TOOLCHAIN_URL"
    mkdir -p "$(dirname "$TOOLCHAIN")"
    tarball="$(dirname "$TOOLCHAIN")/rt-smart-toolchain.tar.bz2"
    [ -f "$tarball" ] || curl -fL --retry 3 -o "$tarball" "$TOOLCHAIN_URL"
    echo "$TOOLCHAIN_MD5  $tarball" | md5sum -c - >/dev/null ||
        die "RT-Smart toolchain checksum mismatch: $tarball"
    tar xjf "$tarball" -C "$(dirname "$TOOLCHAIN")"
fi
require_file "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-gcc"

if [ -z "$SCONS" ]; then
    # scons is the RT-Thread build driver. When the host does not provide it,
    # unpack the distribution package into the shared toolchain cache.
    SCONS_DIR="$SHARED_DIR/toolchain/scons"
    SCONS="$SCONS_DIR/usr/bin/scons"
    if [ ! -x "$SCONS" ]; then
        log "scons not found; fetching the distribution package"
        tmp="$(mktemp -d)"
        (cd "$tmp" && apt-get download scons >/dev/null 2>&1) ||
            die "install scons (apt install scons) or set RHETSIM_SCONS"
        deb="$(find "$tmp" -maxdepth 1 -name 'scons_*.deb' | head -n1)"
        [ -n "$deb" ] || die "could not download the scons package"
        mkdir -p "$SCONS_DIR"
        dpkg-deb -x "$deb" "$SCONS_DIR"
        rm -rf "$tmp"
    fi
    export PYTHONPATH="$SCONS_DIR/usr/lib/python3/dist-packages${PYTHONPATH:+:$PYTHONPATH}"
fi

sdk_commit="$(git -C "$SDK" rev-parse HEAD 2>/dev/null || true)"
patch_sha="$(sha256_of "$PATCH")"
dts_sha="$(sha256_of "$DTS")"
toolchain_md5="$(md5sum "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-gcc" 2>/dev/null | awk '{print $1}')"
[ -n "$toolchain_md5" ] || toolchain_md5="missing"
if [ -n "$ROMFS" ]; then
    require_dir "$ROMFS"
    romfs_sha="$(cd "$ROMFS" && find . -type f -print0 | sort -z |
        xargs -0 sha256sum | sha256sum | awk '{print $1}')"
    build_id="$(make_build_id "${sdk_commit:-unknown}" "$patch_sha" "$dts_sha" "$toolchain_md5" "k230-rt-smart-v2" "$romfs_sha")"
else
    build_id="$(make_build_id "${sdk_commit:-unknown}" "$patch_sha" "$dts_sha" "$toolchain_md5" "k230-rt-smart-v2")"
fi
out="$SHARED_DIR/build/k230-rt-smart/$build_id"
artifact="$out/fw_payload.bin"

if [ -f "$artifact" ]; then
    log "K230 big-core firmware cached: $artifact"
    printf '%s\n' "$out"
    exit 0
fi

log "building K230 big-core RT-Smart firmware ($build_id)"
mkdir -p "$out"
src="$out/src/kernel"
mkdir -p "$out/src"
rsync -a --delete "$RTT_SRC/" "$src/"
(cd "$src" && patch -p1 --silent < "$PATCH")

# Build the CDK inter-core libraries for the RT-Smart node (LOCAL_ID=1):
# libipcm.a, libsharefs.a, libvirt_tty.a and librtt_ctrl.a. The vendor
# Makefiles target rv64imafdcv, so the copy written to the cache drops V;
# they also locate the RT-Thread kernel through the config's relative
# kernel_dir, which is rewritten to the patched tree used here.
cdk="$out/cdk"
mkdir -p "$cdk/kernel"
rsync -a --delete "$SDK/src/common/cdk/kernel/ipcm/" "$cdk/kernel/ipcm/"
sed -i "s|^kernel_dir=.*|kernel_dir=$src/rt-thread|" \
    "$cdk/kernel/ipcm/arch/k230/configs/k230_riscv_rtsmart_config"
find "$cdk/kernel/ipcm/class" -name Makefile -type f -exec \
    sed -i 's/-march=rv64imafdcv/-march=rv64imafdc/g' {} +
if ! (cd "$cdk/kernel/ipcm" && PATH="$TOOLCHAIN/bin:$PATH" make \
    PLATFORM=k230 CFG=k230_riscv_rtsmart_config all \
    >"$out/cdk-build.log" 2>&1); then
    tail -n 40 "$out/cdk-build.log" >&2 || true
    die "CDK RT-Smart library build failed (log: $out/cdk-build.log)"
fi
require_file "$cdk/kernel/ipcm/out/node_1/libipcm.a"

# The kernel mounts a romfs at "/"; without built musl userapps the tree is
# empty, which still lets msh start and keeps the image self-contained.
mkdir -p "$out/romfs-root"
if [ -n "$ROMFS" ]; then
    cp -a "$ROMFS"/. "$out/romfs-root/"
fi
python3 "$SDK/src/big/rt-smart/tools/mkromfs.py" \
    "$out/romfs-root" "$src/bsp/maix3/applications/romfs.c"

mkdir -p "$out/rtt-build"
if ! (cd "$src/bsp/maix3" &&
    CDK_SRC_DIR="$cdk" \
        RTT_SDK_BUILD_DIR="$out/rtt-build" \
        RTT_CC=gcc \
        RTT_CC_PREFIX=riscv64-unknown-linux-musl- \
        RTT_EXEC_PATH="$TOOLCHAIN/bin" \
        "$SCONS" -j"$(nproc)" >"$out/rt-smart-build.log" 2>&1); then
    tail -n 40 "$out/rt-smart-build.log" >&2 || true
    die "RT-Smart kernel build failed (log: $out/rt-smart-build.log)"
fi
require_file "$src/bsp/maix3/rtthread.bin"

DTC="$(find "$SHARED_DIR/build/linux" -path '*/build/scripts/dtc/dtc' -type f 2>/dev/null |
    head -n1 || true)"
[ -n "$DTC" ] || die "host dtc not found; build the Linux image first (scripts/build-kernel.sh)"
"$DTC" -I dts -O dtb -o "$out/rt-smart.dtb" "$DTS" 2>"$out/dtc.log" ||
    die "failed to compile $DTS (log: $out/dtc.log)"

make -C "$OSBI_SRC" \
    O="$out/opensbi" \
    PLATFORM=generic \
    CROSS_COMPILE=riscv64-linux-gnu- \
    K230_LITTLE_CORE=1 \
    FW_TEXT_START=0x00200000 \
    FW_PAYLOAD_OFFSET=0x00020000 \
    FW_FDT_PATH="$out/rt-smart.dtb" \
    FW_PAYLOAD_PATH="$src/bsp/maix3/rtthread.bin" \
    -j"$(nproc)" >"$out/opensbi-build.log" 2>&1 ||
    die "big-core OpenSBI build failed (log: $out/opensbi-build.log)"
cp -f "$out/opensbi/platform/generic/firmware/fw_payload.bin" "$artifact"
cp -f "$src/bsp/maix3/rtthread.elf" "$out/rtthread.elf"
{
    echo "component=k230-rt-smart"
    echo "sdk_commit=${sdk_commit:-unknown}"
    echo "build_id=$build_id"
    echo "fw_text_start=0x00200000"
    echo "fw_payload_offset=0x00020000"
    echo "rt_smart_load=0x00220000"
    echo "isa=rv64imafdc"
    echo "toolchain=$TOOLCHAIN"
} >"$out/manifest.txt"

log "K230 big-core firmware ready: $artifact"
printf '%s\n' "$out"
