#!/usr/bin/env bash
# Build the vendor K230 little-core OpenSBI payload (fw_payload.bin).
#
# The K230 SDK's generic little-core OpenSBI is the only public firmware that
# sets up the K230 domain/PLIC/UART correctly; the dev-platform upstream
# OpenSBI (v1.9) rejects the K230 device tree during domain sanitization.
# The payload embeds the Linux Image at FW_TEXT_START + FW_PAYLOAD_OFFSET
# (0x0800_0000 + 0x200000), matching the canmv-k230 machine boot addresses.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

KERNEL=""
while [ $# -gt 0 ]; do
    case "$1" in
        --kernel) KERNEL="$2"; shift 2 ;;
        --kernel=*) KERNEL="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 --kernel <Image>"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$KERNEL" ] || die "missing required --kernel <Image>"
require_file "$KERNEL"
KERNEL="$(readlink -f -- "$KERNEL")"

SDK="${RHETSIM_K230_SDK:-$REPOS_DIR/k230_sdk}"
require_dir "$SDK/src/common/opensbi"
require_file "$SDK/src/common/opensbi/Makefile"
require_cmd make
require_cmd git
require_cmd riscv64-linux-gnu-gcc

sdk_commit="$(git -C "$SDK" rev-parse HEAD 2>/dev/null || true)"
[ -n "$sdk_commit" ] || warn "K230 SDK at $SDK is not a git checkout; using its files as-is"
kernel_sha="$(sha256_of "$KERNEL")"
# v2: keep the full OpenSBI banner (no OPENSBI_QUIET) so the boot log records
# the platform name, hart count and domain/PLIC setup the K1 test checks.
build_id="$(make_build_id "${sdk_commit:-unknown}" "$kernel_sha" "k230-little-core-v2")"
out="$SHARED_DIR/build/k230-firmware/$build_id"
artifact="$out/fw_payload.bin"

if [ -f "$artifact" ]; then
    log "K230 firmware cached: $artifact"
    printf '%s\n' "$artifact"
    exit 0
fi

log "building K230 little-core OpenSBI payload ($build_id)"
mkdir -p "$out/build"
make -C "$SDK/src/common/opensbi" \
    O="$out/build" \
    PLATFORM=generic \
    CROSS_COMPILE=riscv64-linux-gnu- \
    K230_LITTLE_CORE=1 \
    FW_PAYLOAD_PATH="$KERNEL" \
    -j"$(nproc)"

src_artifact="$out/build/platform/generic/firmware/fw_payload.bin"
require_file "$src_artifact"
cp -f "$src_artifact" "$artifact"
{
    echo "component=k230-opensbi"
    echo "sdk_commit=${sdk_commit:-unknown}"
    echo "kernel_sha256=$kernel_sha"
    echo "build_id=$build_id"
    echo "platform=generic"
    echo "k230_little_core=1"
    echo "fw_text_start=0x08000000"
    echo "fw_jump_addr=0x08200000"
    echo "fw_payload_offset=0x00200000"
} > "$out/manifest.txt"

log "K230 firmware ready: $artifact"
printf '%s\n' "$artifact"
