#!/usr/bin/env bash
# Overlay the NPU KMD and a module-loading /init onto the base initramfs.
#
# The base /init is preserved as /init.base; the new /init insmods npu.ko,
# prints the RHETSIM_NPU_KMD_* markers (and runs the query/GEMM tests) when
# the device is present, then execs the original init. Machines without the
# NPU (U74/C908/advanced profiles) stay silent, so boot-signature goldens do
# not depend on the overlay.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

BASE=""
MODULE=""
QUERY=""
TEST=""
OUT=""

while [ $# -gt 0 ]; do
    case "$1" in
        --base) BASE="$2"; shift 2 ;;
        --base=*) BASE="${1#*=}"; shift ;;
        --module) MODULE="$2"; shift 2 ;;
        --module=*) MODULE="${1#*=}"; shift ;;
        --query) QUERY="$2"; shift 2 ;;
        --query=*) QUERY="${1#*=}"; shift ;;
        --test) TEST="$2"; shift 2 ;;
        --test=*) TEST="${1#*=}"; shift ;;
        --out) OUT="$2"; shift 2 ;;
        --out=*) OUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 --base <cpio> --module <npu.ko> --query <npu-query> --test <npu-gemm-test> --out <cpio>"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$BASE" ] || die "--base is required"
[ -n "$MODULE" ] || die "--module is required"
[ -n "$QUERY" ] || die "--query is required"
[ -n "$TEST" ] || die "--test is required"
[ -n "$OUT" ] || die "--out is required"
require_file "$BASE"
require_file "$MODULE"
require_file "$QUERY"
require_file "$TEST"
require_cmd cpio

base_size="$(stat -L -c %s "$BASE")"
[ $((base_size % 4)) -eq 0 ] || die "base initramfs size is not 4-byte aligned: $base_size"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/rhetsim-npu-initrd.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/base"
(
    cd "$tmp/base"
    cpio -id --quiet init < "$BASE"
)
require_file "$tmp/base/init"
cp -f "$tmp/base/init" "$tmp/init.base"
chmod 0755 "$tmp/init.base"

cat > "$tmp/init" <<'EOF'
#!/bin/sh
mount -t devtmpfs devtmpfs /dev 2>/dev/null
busybox insmod /npu.ko
if [ -e /dev/npu0 ]; then
    echo "RHETSIM_NPU_KMD_OK"
    /npu-query
    /npu-gemm-test
fi
exec /init.base
EOF
chmod 0755 "$tmp/init"
cp -f "$MODULE" "$tmp/npu.ko"
cp -f "$QUERY" "$tmp/npu-query"
chmod 0755 "$tmp/npu-query"
cp -f "$TEST" "$tmp/npu-gemm-test"
chmod 0755 "$tmp/npu-gemm-test"

gen="$REPOS_DIR/software/rhetsim-initramfs/gen_init_cpio"
if [ ! -x "$gen" ]; then
    gen="$tmp/gen_init_cpio"
    require_cmd cc
    require_file "$REPOS_DIR/software/linux/usr/gen_init_cpio.c"
    cc -O2 -o "$gen" "$REPOS_DIR/software/linux/usr/gen_init_cpio.c"
fi

printf 'file /init init 0755 0 0\nfile /init.base init.base 0755 0 0\nfile /npu.ko npu.ko 0644 0 0\nfile /npu-query npu-query 0755 0 0\nfile /npu-gemm-test npu-gemm-test 0755 0 0\n' \
    > "$tmp/overlay.spec"
(
    cd "$tmp"
    "$gen" overlay.spec > overlay.cpio
)

cpio -it < "$tmp/overlay.cpio" 2>/dev/null | grep -qE '(^|/)init$' \
    || die "overlay archive does not contain /init"
cpio -it < "$tmp/overlay.cpio" 2>/dev/null | grep -qE '(^|/)npu.ko$' \
    || die "overlay archive does not contain /npu.ko"
cpio -it < "$tmp/overlay.cpio" 2>/dev/null | grep -qE '(^|/)npu-query$' \
    || die "overlay archive does not contain /npu-query"
cpio -it < "$tmp/overlay.cpio" 2>/dev/null | grep -qE '(^|/)npu-gemm-test$' \
    || die "overlay archive does not contain /npu-gemm-test"

mkdir -p "$(dirname "$OUT")"
cat "$BASE" "$tmp/overlay.cpio" > "$OUT"
expected_size=$((base_size + $(stat -L -c %s "$tmp/overlay.cpio")))
actual_size="$(stat -L -c %s "$OUT")"
[ "$actual_size" -eq "$expected_size" ] \
    || die "combined initramfs size mismatch ($actual_size != $expected_size)"
[ $((actual_size % 4)) -eq 0 ] || die "combined initramfs is not 4-byte aligned"

log "NPU initramfs ready: $OUT ($actual_size bytes)" >&2
printf '%s\n' "$OUT"
