#!/usr/bin/env bash
# Build the K230 guest probe (K3.0) and stage it in a romfs tree.
#
# The probe is an RT-Smart user program: it maps /dev/mem at the KPU/AI2D
# windows, runs the register handshake and polls the vendor drivers. The
# staged tree is passed to build-k230-rt-smart.sh --romfs so the kernel image
# contains /bin/probe.elf.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

TOOLCHAIN="${RHETSIM_K230_RTT_TOOLCHAIN:-$SHARED_DIR/toolchain/k230-rtt/riscv64-linux-musleabi_for_x86_64-pc-linux-gnu}"
SDK="${RHETSIM_K230_SDK:-$REPOS_DIR/k230_sdk}"
SRC="$ROOT/software/k230-ai/probe/main.c"
LDS="$SDK/src/big/rt-smart/userapps/linker_scripts/riscv64/link.lds"

require_file "$SRC"
require_file "$LDS"
require_file "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-gcc"

src_sha="$(
    {
        sha256sum "$SRC" "$LDS"
        echo "probe-build-v1 -static -O2 -mcmodel=medany -T link.lds"
    } | sha256sum | awk '{print $1}'
)"
out="$SHARED_DIR/resources/k230-ai/probe/$src_sha"
elf="$out/probe.elf"

if [ ! -f "$elf" ]; then
    mkdir -p "$out"
    log "compiling K230 probe"
    "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-gcc" \
        -static -O2 -mcmodel=medany -T "$LDS" -o "$elf" "$SRC"
fi

stage="$out/romfs"
mkdir -p "$stage/bin"
cp -f "$elf" "$stage/bin/probe.elf"
log "K230 probe ready: $stage/bin/probe.elf"
printf '%s\n' "$stage"
