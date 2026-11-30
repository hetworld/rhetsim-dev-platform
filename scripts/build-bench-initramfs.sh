#!/usr/bin/env bash
# Stage a benchmark binary into an initramfs without rebuilding the rootfs.
#
# Generates a tiny newc archive containing /bench/bench and concatenates it
# after the base archive. The kernel's initramfs unpacker accepts multiple
# concatenated archives (and skips their padding), so the combined file can be
# passed straight to rhetsim-cli --initrd.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

BASE=""
BINARY=""
OUT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) BASE="$2"; shift 2 ;;
        --base=*) BASE="${1#*=}"; shift ;;
        --binary) BINARY="$2"; shift 2 ;;
        --binary=*) BINARY="${1#*=}"; shift ;;
        --out) OUT="$2"; shift 2 ;;
        --out=*) OUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 --base <initramfs.cpio> --binary <rhetsim-bench> --out <combined.cpio>"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$BASE" ] || die "--base is required"
[ -n "$BINARY" ] || die "--binary is required"
[ -n "$OUT" ] || die "--out is required"
require_file "$BASE"
require_file "$BINARY"
require_cmd cpio

base_size="$(stat -L -c %s "$BASE")"
[ $((base_size % 4)) -eq 0 ] || die "base initramfs size is not 4-byte aligned: $base_size"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/rhetsim-bench-initrd.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

gen="$REPOS_DIR/software/rhetsim-initramfs/gen_init_cpio"
if [ ! -x "$gen" ]; then
    gen="$tmp/gen_init_cpio"
    require_cmd cc
    require_file "$REPOS_DIR/software/linux/usr/gen_init_cpio.c"
    cc -O2 -o "$gen" "$REPOS_DIR/software/linux/usr/gen_init_cpio.c"
fi

cp -f "$BINARY" "$tmp/bench"
printf 'dir /bench 0755 0 0\nfile /bench/bench bench 0755 0 0\n' > "$tmp/overlay.spec"
(
    cd "$tmp"
    "$gen" overlay.spec > overlay.cpio
)

cpio -it < "$tmp/overlay.cpio" 2>/dev/null | grep -qE '(^|/)bench/bench$' \
    || die "overlay archive does not contain /bench/bench"

mkdir -p "$(dirname "$OUT")"
cat "$BASE" "$tmp/overlay.cpio" > "$OUT"
expected_size=$((base_size + $(stat -L -c %s "$tmp/overlay.cpio")))
actual_size="$(stat -L -c %s "$OUT")"
[ "$actual_size" -eq "$expected_size" ] \
    || die "combined initramfs size mismatch ($actual_size != $expected_size)"
[ $((actual_size % 4)) -eq 0 ] || die "combined initramfs is not 4-byte aligned"

log "benchmark initramfs ready: $OUT ($actual_size bytes)" >&2
printf '%s\n' "$OUT"
