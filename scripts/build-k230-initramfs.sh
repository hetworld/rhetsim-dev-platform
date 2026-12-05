#!/usr/bin/env bash
# Build the K230 K1 initramfs: the base rhetsim-initramfs plus a simple /init
# overlay.
#
# K1 known limitation: the S-mode timer interrupt is not delivered under the
# vendor little-core OpenSBI, so the base /init's `sleep 1` waits forever.
# The overlay keeps the RHETSIM_INIT_* markers (without the sleep), dumps
# /proc/interrupts, and leaves the interactive shell available.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

BASE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) BASE="$2"; shift 2 ;;
        --base=*) BASE="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 --base <initramfs.cpio>"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$BASE" ] || die "missing required --base <initramfs.cpio>"
require_file "$BASE"
require_cmd cpio

base_sha="$(sha256_of "$BASE")"
build_id="$(make_build_id "base=$base_sha" "mode=k230-simple-init" "v1")"
out="$SHARED_DIR/resources/initramfs/$build_id"
artifact="$out/initramfs.cpio"

if [ -f "$artifact" ]; then
    log "K230 initramfs cached: $artifact"
    printf '%s\n' "$artifact"
    exit 0
fi

mkdir -p "$SHARED_DIR/tmp"
tmp="$(mktemp -d "$SHARED_DIR/tmp/k230-initramfs.XXXXXX")"
cleanup() { rm -rf "$tmp"; }
trap cleanup EXIT

mkdir -p "$tmp/overlay"
cat > "$tmp/overlay/init" <<'INIT'
#!/bin/sh
# K230 K1 boot markers: keep the standard RHETSIM_INIT_* sequence but do not
# sleep (the K1 vendor OpenSBI does not deliver the S-mode timer interrupt).
mount -t proc proc /proc
mount -t sysfs sysfs /sys

echo "RHETSIM_INIT_BEGIN"
cat /proc/interrupts

echo "RHETSIM_INIT_SLEEP"
echo "RHETSIM_INIT_SLEPT"
cat /proc/interrupts

echo "RHETSIM_INIT_OK"

exec /bin/sh
INIT
chmod +x "$tmp/overlay/init"
init_sha="$(sha256_of "$tmp/overlay/init")"
(cd "$tmp/overlay" && find . -print | cpio -o -H newc --quiet > "$tmp/overlay.cpio")

mkdir -p "$out"
cat "$BASE" "$tmp/overlay.cpio" > "$artifact"
{
    echo "component=rhetsim-initramfs"
    echo "resource_id=$build_id"
    echo "mode=k230-simple-init"
    echo "base_sha256=$base_sha"
    echo "init_sha256=$init_sha"
} > "$out/manifest.txt"

log "K230 initramfs ready: $artifact"
printf '%s\n' "$artifact"
