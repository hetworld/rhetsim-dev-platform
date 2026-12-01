#!/usr/bin/env bash
# Build the OpenSBI/Linux bundle used by the heterogeneous SoC --inner-os mode.
#
# The bundle always contains fw_jump.bin, Image, inner.dtb and initramfs.cpio,
# so the simulator only needs the directory path. The kernel is rebuilt with
# CONFIG_SMP=y and CONFIG_NR_CPUS=64 (the instance Image may be stale) and
# must have an external initrd.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

DTS="$ROOT/tools/inner-os/inner.dts"
while [ $# -gt 0 ]; do
    case "$1" in
        --dts) DTS="$2"; shift 2 ;;
        --dts=*) DTS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--dts FILE]"
            echo "  builds/caches workspace/shared/inner-os/<id> and prints its path"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_file "$DTS"
require_cmd dtc
require_cmd riscv64-linux-gnu-gcc
require_cmd make
require_cmd git

initramfs="$REPOS_DIR/software/rhetsim-initramfs/initramfs.cpio"
require_file "$initramfs"

log "building OpenSBI fw_jump"
fw="$("$ROOT/scripts/build-firmware.sh" | tail -n1)"
require_file "$fw"

log "building the 4-hart SMP kernel (external initrd)"
kernel="$("$ROOT/scripts/build-kernel.sh" \
    --fragment "$ENV_DIR/configs/linux/fragments/smp-8hart.config" \
    --fragment "$ENV_DIR/configs/linux/fragments/initramfs.config" \
    --patch-dir "$ENV_DIR/patches/linux" | tail -n1)"
require_file "$kernel"
kernel_config="$(dirname "$kernel")/kernel.config"
require_file "$kernel_config"
for expected in 'CONFIG_SMP=y' 'CONFIG_NR_CPUS=64' 'CONFIG_INITRAMFS_SOURCE=""'; do
    grep -qx "$expected" "$kernel_config" ||
        die "inner OS kernel is missing $expected in $kernel_config"
done

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
dtb="$tmp/inner.dtb"
log "compiling $DTS"
dtc -I dts -O dtb -o "$dtb" "$DTS" >/dev/null

bundle_id="$(make_build_id \
    "$(sha256_of "$fw")" \
    "$(sha256_of "$kernel")" \
    "$(sha256_of "$dtb")" \
    "$(sha256_of "$initramfs")" \
    "inner-os-layout=1")"
out="$SHARED_DIR/inner-os/$bundle_id"

if [ ! -f "$out/Image" ]; then
    log "creating inner OS bundle $bundle_id"
    mkdir -p "$out"
    cp -f "$fw" "$out/fw_jump.bin"
    cp -f "$kernel" "$out/Image"
    cp -f "$dtb" "$out/inner.dtb"
    cp -f "$initramfs" "$out/initramfs.cpio"
    {
        echo "bundle_id=$bundle_id"
        echo "layout=1"
        echo "firmware_addr=0x80000000"
        echo "kernel_addr=0x80200000"
        echo "dtb_addr=0x82200000"
        echo "initrd_addr=0x83000000"
        echo "dram_size=67108864"
        echo "shared_window=0x80100000"
        echo "dma_inner_size=0xff000"
        echo "fw_sha256=$(sha256_of "$fw")"
        echo "kernel_sha256=$(sha256_of "$kernel")"
        echo "dtb_sha256=$(sha256_of "$dtb")"
        echo "initrd_sha256=$(sha256_of "$initramfs")"
    } > "$out/manifest.txt"
else
    log "inner OS bundle cached: $out"
fi

printf '%s\n' "$out"
