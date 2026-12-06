#!/usr/bin/env bash
# Build the K230 still-image AI harness (K3.3) and stage a romfs tree.
#
# The harness links the nncase 2.10.0 RT-Smart runtime (static libraries from
# repos/k230-ai) against the vendor RT-Smart toolchain and replaces the MMZ
# driver with a /dev/mem bump arena.  The staged tree contains
#
#   /bin/harness.elf   the inference program
#   /bin/test.kmodel   the official K230 demo model
#
# and is passed to build-k230-rt-smart.sh --romfs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

TOOLCHAIN="${RHETSIM_K230_RTT_TOOLCHAIN:-$SHARED_DIR/toolchain/k230-rtt/riscv64-linux-musleabi_for_x86_64-pc-linux-gnu}"
SDK="${RHETSIM_K230_SDK:-$REPOS_DIR/k230_sdk}"
SRC_DIR="$ROOT/software/k230-ai/harness"
RUNTIME_DIR="${RHETSIM_K230_NNCASE_RTOS:-$REPOS_DIR/k230-ai/rtos/nncase_k230_v2.10.0_runtime_rtos}"
RUNTIME_PKG="$REPOS_DIR/k230-ai/nncase_k230_v2.10.0_runtime_rtos.tgz"
GSL_DIR="${RHETSIM_GSL_LITE:-$SHARED_DIR/resources/k230-ai/gsl-lite/v0.37.0}"
GSL_URL="https://github.com/martinmoene/gsl-lite/archive/refs/tags/v0.37.0.tar.gz"
GSL_SHA="a31d51b73742bb234acab8d2411223cf299e760ed713f0840ffed0dabe57ca38"
GSL_INC="$GSL_DIR/include"
KMODEL="${RHETSIM_K230_KMODEL:-$REPOS_DIR/k230-images/app/APP/test.kmodel}"
LDS="$SDK/src/big/rt-smart/userapps/linker_scripts/riscv64/link.lds"

require_file "$SRC_DIR/main.cc"
require_file "$SRC_DIR/mmz_shim.c"
require_file "$LDS"
require_file "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-g++"
require_file "$KMODEL"
require_file "$RUNTIME_PKG"

if [ ! -f "$RUNTIME_DIR/include/nncase/api.h" ]; then
    log "extracting the nncase RT-Smart runtime"
    mkdir -p "$(dirname "$RUNTIME_DIR")"
    tar xzf "$RUNTIME_PKG" -C "$(dirname "$RUNTIME_DIR")"
fi

if [ ! -f "$GSL_INC/gsl/gsl-lite.hpp" ]; then
    log "fetching gsl-lite 0.37.0"
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    curl -sSL -o "$tmp/gsl-lite.tar.gz" "$GSL_URL"
    echo "$GSL_SHA  $tmp/gsl-lite.tar.gz" | sha256sum -c -
    tar xzf "$tmp/gsl-lite.tar.gz" -C "$tmp"
    mkdir -p "$GSL_INC"
    cp -a "$tmp/gsl-lite-0.37.0/include/gsl" "$GSL_INC/"
    rm -rf "$tmp"
    trap - EXIT
fi

src_sha="$(
    {
        sha256sum "$SRC_DIR/main.cc" "$SRC_DIR/mmz_shim.c" "$SRC_DIR/mmz_shim.h" "$LDS"
        echo "k230-ai-harness-v3 -std=c++17 -O2 -mcmodel=medany -static"
    } | sha256sum | awk '{print $1}'
)"
out="$SHARED_DIR/resources/k230-ai/harness/$src_sha"
elf="$out/harness.elf"

if [ ! -f "$elf" ]; then
    mkdir -p "$out"
    log "compiling the K230 AI harness"
    "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-gcc" \
        -std=c11 -O2 -mcmodel=medany -c \
        -o "$out/mmz_shim.o" "$SRC_DIR/mmz_shim.c"
    "$TOOLCHAIN/bin/riscv64-unknown-linux-musl-g++" \
        -std=c++17 -O2 -mcmodel=medany -static -Wl,--gc-sections \
        -T "$LDS" \
        -I "$RUNTIME_DIR/include" -I "$GSL_INC" -I "$SRC_DIR" \
        -o "$elf" \
        "$SRC_DIR/main.cc" "$out/mmz_shim.o" \
        "$RUNTIME_DIR/lib/libNncase.Runtime.Native.a" \
        "$RUNTIME_DIR/lib/libnncase.rt_modules.k230.a" \
        "$RUNTIME_DIR/lib/libfunctional_k230.a" \
        -lm -lpthread
fi

stage="$out/romfs"
mkdir -p "$stage/bin"
cp "$elf" "$stage/bin/harness.elf"
cp "$KMODEL" "$stage/bin/test.kmodel"
harness_args="${HARNESS_ARGS:-}"
cat >"$stage/bin/init.sh" <<EOF
# RT-Smart init script: run the K230 AI harness once at boot.
echo "AI_INIT start"
/bin/harness.elf $harness_args /bin/test.kmodel
echo "AI_INIT exit \$?"
EOF
echo "$stage"
