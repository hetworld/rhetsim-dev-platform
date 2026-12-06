#!/usr/bin/env bash
# Build the NPU KMD against the instance's RISC-V kernel build tree.
#
# The module is built in a content-addressed cache; the module and UAPI stay
# under software/npu and are never built in place.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
KBUILD=""
CROSS_COMPILE="${CROSS_COMPILE:-riscv64-linux-gnu-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --kernel-build) KBUILD="$2"; shift 2 ;;
        --kernel-build=*) KBUILD="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--kernel-build DIR]"
            echo "  builds workspace/shared/guest-drivers/npu/<id>/npu.ko"
            exit 0
            ;;
        -*) die "unknown argument: $1" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

if [ -z "$KBUILD" ]; then
    validate_instance_name "$INSTANCE"
    ws="$(instance_workspace "$INSTANCE")"
    kernel="$(readlink -f "$ws/bin/Image" 2>/dev/null || true)"
    [ -n "$kernel" ] || die "instance '$INSTANCE' has no built Image; run ./run.sh build $INSTANCE"
    KBUILD="$(dirname "$kernel")/build"
fi
require_dir "$KBUILD"
require_file "$KBUILD/.config"
require_file "$KBUILD/Module.symvers"
grep -q '^CONFIG_MODULES=y' "$KBUILD/.config" \
    || die "kernel at $KBUILD was built without CONFIG_MODULES=y"
require_cmd make
require_cmd "${CROSS_COMPILE}gcc"

NPU_CC="${NPU_CC:-}"
if [ -z "$NPU_CC" ]; then
    NPU_CC="$(find "$SHARED_DIR/toolchain" -path '*/sysroot/bin/musl-gcc' -type f 2>/dev/null | head -n1 || true)"
fi
[ -n "$NPU_CC" ] || die "soft-float musl-gcc not found; set NPU_CC or build tools/toolchain"

SRC="$ROOT/software/npu"
require_dir "$SRC"
require_file "$SRC/kmd/npu.c"
require_file "$SRC/uapi/npu_uapi.h"
require_file "$SRC/tests/npu-query.c"
require_file "$SRC/tests/npu-gemm-test.c"
require_file "$SRC/umd/npu.c"

inputs=()
while IFS= read -r file; do
    inputs+=("${file#"$SRC"/}:$(sha256_of "$file")")
done < <(find "$SRC" -type f \
    -not -name '*.ko' -not -name '*.o' -not -name '*.mod' -not -name '*.mod.c' \
    -not -name '*.cmd' -not -path '*/.tmp_versions/*' | sort)
kbuild_id="$(basename "$(dirname "$KBUILD")")"
cc_version="$("${CROSS_COMPILE}gcc" --version | sed -n '1p')"
npu_cc_version="$("$NPU_CC" --version | sed -n '1p')"
build_id="$(make_build_id "${inputs[@]}" "kernel=$kbuild_id" \
    "cc=$cc_version" "npu_cc=$NPU_CC:$npu_cc_version")"
out_dir="$SHARED_DIR/guest-drivers/npu/$build_id"
src_dir="$out_dir/src"

if [ -f "$out_dir/manifest.txt" ] && [ -f "$out_dir/npu.ko" ] && \
    [ -x "$out_dir/npu-query" ] && [ -x "$out_dir/npu-gemm-test" ]; then
    log "NPU driver cached: $out_dir" >&2
    printf '%s\n' "$out_dir"
    exit 0
fi

rm -rf "$out_dir"
mkdir -p "$src_dir"
cp -a "$SRC"/. "$src_dir"/
rm -f "$src_dir"/kmd/*.o "$src_dir"/kmd/*.ko "$src_dir"/kmd/*.mod \
    "$src_dir"/kmd/*.mod.c "$src_dir"/kmd/.*.cmd \
    "$src_dir"/kmd/Module.symvers "$src_dir"/kmd/modules.order
rm -rf "$src_dir"/kmd/.tmp_versions

log "building NPU KMD against $KBUILD ($build_id)" >&2
if ! make -C "$src_dir/kmd" KDIR="$KBUILD" ARCH=riscv \
    CROSS_COMPILE="$CROSS_COMPILE" modules >"$out_dir/build.log" 2>&1; then
    tail -n 40 "$out_dir/build.log" >&2 || true
    die "npu.ko build failed (see $out_dir/build.log)"
fi
require_file "$src_dir/kmd/npu.ko"
cp "$src_dir/kmd/npu.ko" "$out_dir/npu.ko"

if ! "$NPU_CC" -static -O2 -Wall -Wextra -march=rv64ima -mabi=lp64 \
    -I"$src_dir/uapi" -o "$out_dir/npu-query" "$src_dir/tests/npu-query.c" \
    >>"$out_dir/build.log" 2>&1; then
    tail -n 40 "$out_dir/build.log" >&2 || true
    die "npu-query build failed (see $out_dir/build.log)"
fi
if ! "$NPU_CC" -static -O2 -Wall -Wextra -march=rv64ima -mabi=lp64 \
    -I"$src_dir/uapi" -I"$src_dir/umd" \
    -o "$out_dir/npu-gemm-test" "$src_dir/tests/npu-gemm-test.c" \
    "$src_dir/umd/npu.c" -lm >>"$out_dir/build.log" 2>&1; then
    tail -n 40 "$out_dir/build.log" >&2 || true
    die "npu-gemm-test build failed (see $out_dir/build.log)"
fi

{
    echo "component=rhetsim-npu-driver"
    echo "build_id=$build_id"
    echo "source=$SRC"
    echo "compiler=$cc_version"
    echo "userspace_compiler=$NPU_CC"
    echo "kernel_build=$(readlink -f "$KBUILD")"
    echo "npu_ko=$(sha256_of "$out_dir/npu.ko")"
    echo "npu_query=$(sha256_of "$out_dir/npu-query")"
    echo "npu_gemm_test=$(sha256_of "$out_dir/npu-gemm-test")"
} > "$out_dir/manifest.txt"

log "NPU driver ready: $out_dir" >&2
printf '%s\n' "$out_dir"
