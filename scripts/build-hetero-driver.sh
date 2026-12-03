#!/usr/bin/env bash
# Build the heterogeneous RISC-V SoC guest driver package.
#
# The driver package lives in the platform software tree. Its UAPI header is
# the ABI contract owned by the device model and is taken from the pinned
# rhetsim checkout. This script copies the package into a content-addressed
# cache, injects the header and builds there; it never writes build outputs
# into `software/` or `repos/`.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

RHETSIM_SRC="${RHETSIM_SRC:-$REPOS_DIR/rhetsim}"
SRC="$ROOT/software/hetero/guest"
UAPI="$RHETSIM_SRC/components/accel/rhetsim-accel-riscv-soc/uapi/hetero_uapi.h"
HETERO_CC="${HETERO_CC:-$(command -v gcc-12 2>/dev/null || command -v gcc 2>/dev/null || true)}"
KDIR="${KDIR:-/lib/modules/$(uname -r)/build}"
EXAMPLE_ONLY=0
ALLOW_MISSING_HEADERS=0

while [ $# -gt 0 ]; do
    case "$1" in
        --example-only) EXAMPLE_ONLY=1; shift ;;
        --allow-missing-headers) ALLOW_MISSING_HEADERS=1; shift ;;
        --help|-h)
            echo "usage: $0 [--example-only] [--allow-missing-headers]"
            echo "  RHETSIM_SRC  rhetsim checkout (default repos/rhetsim)"
            echo "  HETERO_CC    C compiler (default gcc-12, then gcc)"
            echo "  KDIR         kernel build directory (default /lib/modules/\$(uname -r)/build)"
            echo "  builds workspace/shared/guest-drivers/<id>/{hetero-test,hetero_pci.ko,uapi_assert}"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_dir "$SRC"
require_file "$UAPI"
require_file "$SRC/Makefile"
require_file "$SRC/hetero_pci.c"
require_file "$SRC/examples/hetero-test.c"
require_file "$SRC/tests/uapi_assert.c"
[ -n "$HETERO_CC" ] || die "no C compiler found (set HETERO_CC)"

build_module=1
if [ "$EXAMPLE_ONLY" -eq 1 ]; then
    build_module=0
elif [ ! -d "$KDIR" ]; then
    if [ "$ALLOW_MISSING_HEADERS" -eq 1 ]; then
        warn "kernel headers missing at $KDIR; building the example only"
        build_module=0
    else
        die "kernel headers missing at $KDIR (use --example-only or --allow-missing-headers)"
    fi
fi

read -r cc_version <<< "$("$HETERO_CC" --version | head -n1)"
kernel_release="$(uname -r)"
inputs=()
while IFS= read -r file; do
    inputs+=("${file#"$SRC"/}:$(sha256_of "$file")")
done < <(find "$SRC" -type f \
    -not -name '*.ko' -not -name '*.o' -not -name '*.mod' -not -name '*.mod.c' \
    -not -name '*.cmd' -not -name 'hetero-test' -not -name 'uapi_assert' \
    -not -name 'Module.symvers' -not -name 'modules.order' \
    -not -path '*/.tmp_versions/*' | sort)
inputs+=("uapi/hetero_uapi.h:$(sha256_of "$UAPI")")
if [ "$build_module" -eq 1 ]; then
    kdir_id="$(readlink -f "$KDIR")"
else
    kdir_id="example-only"
fi
build_id="$(make_build_id \
    "${inputs[@]}" \
    "cc=$cc_version" \
    "kernel=$kernel_release" \
    "kdir=$kdir_id" \
    "module=$build_module")"
out_dir="$SHARED_DIR/guest-drivers/$build_id"
src_dir="$out_dir/src"

if [ -f "$out_dir/manifest.txt" ] &&
    [ -x "$out_dir/hetero-test" ] &&
    [ -x "$out_dir/uapi_assert" ] &&
    { [ "$build_module" -eq 0 ] || [ -f "$out_dir/hetero_pci.ko" ]; }; then
    log "guest driver cached: $out_dir" >&2
    printf '%s\n' "$out_dir"
    exit 0
fi

rm -rf "$out_dir"
mkdir -p "$src_dir"
cp -a "$SRC"/. "$src_dir"/
cp -f "$UAPI" "$src_dir/hetero_uapi.h"
# A previous manual build in the source tree must not leak into the cache.
rm -f "$src_dir/hetero-test" "$src_dir/uapi_assert" "$src_dir/hetero_pci.ko" \
    "$src_dir"/*.o "$src_dir"/*.mod "$src_dir"/*.mod.c "$src_dir"/*.cmd \
    "$src_dir"/.*.cmd "$src_dir/Module.symvers" "$src_dir/modules.order"
rm -rf "$src_dir/.tmp_versions"

log "building guest driver example ($build_id)" >&2
make -C "$src_dir" example uapi CC="$HETERO_CC" \
    >"$out_dir/build.log" 2>&1
install -m 0755 "$src_dir/hetero-test" "$out_dir/hetero-test"
install -m 0755 "$src_dir/uapi_assert" "$out_dir/uapi_assert"

if [ "$build_module" -eq 1 ]; then
    log "building guest driver module against $KDIR" >&2
    if ! make -C "$src_dir" module CC="$HETERO_CC" KDIR="$KDIR" \
        >>"$out_dir/build.log" 2>&1; then
        tail -n 40 "$out_dir/build.log" >&2 || true
        die "hetero_pci.ko build failed (see $out_dir/build.log)"
    fi
    require_file "$src_dir/hetero_pci.ko"
    cp "$src_dir/hetero_pci.ko" "$out_dir/hetero_pci.ko"
else
    warn "module not built; only hetero-test and uapi_assert are available" >&2
fi

{
    echo "component=rhetsim-hetero-driver"
    echo "build_id=$build_id"
    echo "source=$SRC"
    echo "compiler=$cc_version"
    echo "kernel_release=$kernel_release"
    echo "kdir=$kdir_id"
    echo "module=$build_module"
    echo "hetero_test=$(sha256_of "$out_dir/hetero-test")"
    if [ "$build_module" -eq 1 ]; then
        echo "hetero_pci_ko=$(sha256_of "$out_dir/hetero_pci.ko")"
    fi
} > "$out_dir/manifest.txt"

log "guest driver ready: $out_dir" >&2
printf '%s\n' "$out_dir"
