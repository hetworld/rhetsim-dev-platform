#!/usr/bin/env bash
# Build the freestanding RV64 integer benchmark.
#
# The binary is linked with -nostdlib and needs only the cross compiler used by
# the kernel build, so CI does not need the optional musl sysroot. The expected
# self-test checksum lives in tools/bench/selftest.expected and is compiled
# into the binary; the same file is used by bench.sh to validate the guest.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

SRC_DIR="$ROOT/tools/bench"
START="$SRC_DIR/start.S"
SOURCE="$SRC_DIR/rhetsim-bench.c"
EXPECTED="$SRC_DIR/selftest.expected"
ALLOW_MISSING=0
while [ $# -gt 0 ]; do
    case "$1" in
        --allow-missing-expected) ALLOW_MISSING=1; shift ;;
        --help|-h)
            echo "usage: $0 [--allow-missing-expected]"
            echo "  builds tools/bench/rhetsim-bench.c into workspace/shared/bench/<id>/bench"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_cmd riscv64-linux-gnu-gcc
require_cmd riscv64-linux-gnu-readelf
require_cmd file
require_file "$START"
require_file "$SOURCE"
require_file "$EXPECTED"

read -r selftest_iters selftest_checksum < "$EXPECTED" \
    || die "cannot read '$EXPECTED' (expected '<iterations> <hex-checksum>')"
[[ "$selftest_iters" =~ ^[0-9]+$ ]] || die "invalid selftest iteration count: $selftest_iters"
[ "$selftest_iters" -gt 0 ] || die "selftest iteration count must be positive"
[[ "$selftest_checksum" =~ ^(0x)?[0-9a-fA-F]+$ ]] \
    || die "invalid selftest checksum: $selftest_checksum"
case "$selftest_checksum" in
    0|0x0|0x0000000000000000|0000000000000000)
        [ "$ALLOW_MISSING" -eq 1 ] \
            || die "selftest.expected has no checksum yet; run with --allow-missing-expected for the bootstrap build"
        log "selftest checksum is not set yet; building a bootstrap binary" >&2
        ;;
esac
case "$selftest_checksum" in
    0x*) ;;
    *) selftest_checksum="0x$selftest_checksum" ;;
esac

read -r cc_version <<< "$(riscv64-linux-gnu-gcc --version | head -n1)"
CFLAGS=(
    -march=rv64ima -mabi=lp64 -O2 -static
    -nostdlib -nostartfiles -ffreestanding -fno-builtin -fno-stack-protector
    -fno-pie -no-pie -mcmodel=medany -msmall-data-limit=0 -mno-relax
    -Wall -Wextra -Werror
)
build_id="$(make_build_id \
    "$(sha256_of "$START")" \
    "$(sha256_of "$SOURCE")" \
    "$(sha256_of "$EXPECTED")" \
    "$cc_version" \
    "${CFLAGS[*]}")"
out_dir="$SHARED_DIR/bench/$build_id"
artifact="$out_dir/bench"

if [ -f "$artifact" ]; then
    log "benchmark cached: $artifact" >&2
    printf '%s\n' "$artifact"
    exit 0
fi

mkdir -p "$out_dir"
log "building freestanding benchmark ($build_id)" >&2
riscv64-linux-gnu-gcc "${CFLAGS[@]}" \
    -DBENCH_SELFTEST_ITERS="${selftest_iters}ULL" \
    -DBENCH_SELFTEST_EXPECTED="${selftest_checksum}ULL" \
    -Wl,-e,_start -Wl,--build-id=none \
    -o "$artifact" "$START" "$SOURCE"

readelf_head="$(riscv64-linux-gnu-readelf -h "$artifact")"
printf '%s\n' "$readelf_head" | grep -q 'Type:.*EXEC' \
    || die "benchmark is not a static EXEC ELF"
printf '%s\n' "$readelf_head" | grep -q 'Machine:.*RISC-V' \
    || die "benchmark is not a RISC-V ELF"
if riscv64-linux-gnu-readelf -l "$artifact" | grep -q 'INTERP'; then
    die "benchmark has a program interpreter (not static)"
fi
if riscv64-linux-gnu-readelf -d "$artifact" 2>/dev/null | grep -q 'NEEDED'; then
    die "benchmark has dynamic dependencies (not static)"
fi
riscv64-linux-gnu-readelf -s "$artifact" | grep -qw '_start' \
    || die "benchmark has no _start symbol"
if riscv64-linux-gnu-readelf -A "$artifact" 2>/dev/null | grep -Eq 'Tag_RISCV_arch:.*_(f|d|c)[0-9]'; then
    die "benchmark ISA unexpectedly contains F/D/C extensions"
fi
file "$artifact" | grep -q 'statically linked' \
    || die "file(1) does not report a statically linked binary"

{
    echo "component=rhetsim-bench"
    echo "build_id=$build_id"
    echo "selftest_iterations=$selftest_iters"
    echo "selftest_checksum=$selftest_checksum"
    echo "compiler=$cc_version"
} > "$out_dir/manifest.txt"

log "benchmark ready: $artifact" >&2
printf '%s\n' "$artifact"
