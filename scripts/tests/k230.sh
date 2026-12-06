#!/usr/bin/env bash
# K1 CanMV-K230 boot test.
#
# Boots the canmv-k230 instance and checks the K230 map (DRAM at 0x0, PLIC
# 223 sources, UART0/UART3), Linux on CPU0, and the init markers. CPU1 stays
# in the vendor little-core OpenSBI as the big-core stub.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
STEPS="${BOOT_STEPS:-300000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-300}"

usage() {
    cat <<EOF
usage: $0 [instance] [--instance NAME] [--no-build] [--steps N] [--timeout SEC]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --timeout) BOOT_TIMEOUT="$2"; shift 2 ;;
        --timeout=*) BOOT_TIMEOUT="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1 (try --help)" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
[ "$BUILD" -eq 1 ] && "$ROOT/run.sh" build "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in "$ws/bin/rhetsim-cli" "$ws/bin/platform.toml" "$ws/bin/Image" \
    "$ws/bin/initramfs.cpio" "$ws/bin/k230.dtb" "$ws/bin/fw_jump.bin"; do
    require_file "$f"
done

mkdir -p "$ws/logs"
log="$ws/logs/k230-test-uart.log"
runlog="$ws/logs/k230-test-run.log"

log_msg() { printf '[k230-test] %s\n' "$*"; }
fail() {
    printf '::error::%s\n' "$*" >&2
    exit 1
}
marker() {
    local name="$1" text="$2" file="$3"
    if ! grep -aq -- "$text" "$file"; then
        fail "missing $name marker '$text' in $file"
    fi
    log_msg "ok: $name"
}
marker_re() {
    local name="$1" pattern="$2" file="$3"
    if ! grep -aqE -- "$pattern" "$file"; then
        fail "missing $name marker /$pattern/ in $file"
    fi
    log_msg "ok: $name"
}

log_msg "booting instance=$INSTANCE steps=$STEPS"
set +e
timeout "$BOOT_TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
    --batch --steps "$STEPS" --uart-log "$log" --no-big-core >"$runlog" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    tail -40 "$runlog" >&2 || true
    tail -40 "$log" >&2 || true
    fail "canmv-k230 boot failed (exit $rc)"
fi
# instance-run keeps the simulator's own log in logs/<run-id>/sim.log (latest
# points at it); the CLI's boot verdict is written there.
simlog="$ws/logs/latest/sim.log"
require_file "$simlog"
grep -aq "Boot SUCCESS" "$simlog" || fail "simulator did not report Boot SUCCESS"

marker_re "OpenSBI platform" "Platform Name +: rhetsim,canmv-k230" "$log"
marker_re "OpenSBI hart count" "Platform HART Count +: 2" "$log"
marker "Linux kernel" "Linux version" "$log"
marker_re "K230 PLIC" "mapped 223 interrupts with [0-9]+ handlers for 4 contexts" "$log"
marker_re "Linux memory" "Memory: [0-9]+K/129024K available" "$log"
marker "UART0 console" "ttyS0 at MMIO 0x91400000" "$log"
marker "UART3 console" "ttyS1 at MMIO 0x91403000" "$log"
marker "interrupts CPU0" "CPU0" "$log"
marker "PLIC interrupt" "SiFive PLIC" "$log"
marker "local interrupts" "RISC-V INTC" "$log"
marker "init begin" "RHETSIM_INIT_BEGIN" "$log"
marker "init slept" "RHETSIM_INIT_SLEPT" "$log"
marker "init ok" "RHETSIM_INIT_OK" "$log"

log_msg "PASS canmv-k230 K1 boot"
