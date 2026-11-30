#!/usr/bin/env bash
# Boot a quick-mode guest with N harts and assert that all N CPUs come online.
#
# Uses the shared CONFIG_NR_CPUS=64 benchmark kernel (scripts/build-smp-kernel.sh)
# and the instance's firmware/rootfs. The 2-hart instance and its reference DTB
# are untouched: quick mode generates an N-hart manifest and matching DTB.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
HARTS="4"
SOCKETS=""
RUNS=1
# MTTCG counts --steps across all harts. OpenSBI's secondary harts busy-spin in
# wait_for_coldboot before parking, so an 8-hart boot needs a much larger
# aggregate budget than the sequential loop; INIT_OK still stops the run early.
STEPS="${BOOT_STEPS:-1000000000}"
TIMEOUT="${BOOT_TIMEOUT:-240}"
MTTCG=0
MTTCG_MODE=""
MTTCG_CLOCK=""
NO_JIT=0
KERNEL=""
CHECK_DTB_GUARD=0

usage() {
    cat <<EOF
usage: $0 [instance] [--instance NAME] [--harts LIST] [--sockets N] [--runs N]
          [--steps N] [--timeout SEC] [--mttcg] [--mttcg-mode safe|fast]
          [--mttcg-clock div|aggregate] [--no-jit] [--kernel PATH] [--check-dtb-guard]

  Boots the shared CONFIG_NR_CPUS=64 kernel in quick mode with -smp N for each N
  in --harts (comma/space separated, default 4) and checks that Linux brings up
  N CPUs, /proc/interrupts has N columns, and RHETSIM_INIT_OK is reached.

  --sockets N  pass -smp N,sockets=S so quick mode generates a socket-level
               cpu-map; S must divide N (default: flat topology, no cpu-map).

  --check-dtb-guard  also boots an N-CPU manifest against the 2-CPU instance DTB
                     and expects the DTB/manifest CPU-count guard to reject it.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --harts) HARTS="$2"; shift 2 ;;
        --harts=*) HARTS="${1#*=}"; shift ;;
        --sockets) SOCKETS="$2"; shift 2 ;;
        --sockets=*) SOCKETS="${1#*=}"; shift ;;
        --runs) RUNS="$2"; shift 2 ;;
        --runs=*) RUNS="${1#*=}"; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --mttcg) MTTCG=1; shift ;;
        --mttcg-mode) MTTCG_MODE="$2"; shift 2 ;;
        --mttcg-mode=*) MTTCG_MODE="${1#*=}"; shift ;;
        --mttcg-clock) MTTCG_CLOCK="$2"; shift 2 ;;
        --mttcg-clock=*) MTTCG_CLOCK="${1#*=}"; shift ;;
        --no-jit) NO_JIT=1; shift ;;
        --kernel) KERNEL="$2"; shift 2 ;;
        --kernel=*) KERNEL="${1#*=}"; shift ;;
        --check-dtb-guard) CHECK_DTB_GUARD=1; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

[ "$MTTCG" -eq 1 ] || [ -z "$MTTCG_MODE" ] || die "--mttcg-mode requires --mttcg"
[ "$MTTCG" -eq 1 ] || [ -z "$MTTCG_CLOCK" ] || die "--mttcg-clock requires --mttcg"
case "${MTTCG_MODE:-fast}" in
    fast|safe) ;;
    *) die "--mttcg-mode must be 'fast' or 'safe'" ;;
esac
case "${MTTCG_CLOCK:-aggregate}" in
    div|aggregate) ;;
    *) die "--mttcg-clock must be 'div' or 'aggregate'" ;;
esac

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in bin/rhetsim-cli bin/fw_jump.bin bin/initramfs.cpio bin/riscv-virt.dtb; do
    require_file "$ws/$f"
done
require_cmd timeout
require_cmd date

if [ -z "$KERNEL" ]; then
    KERNEL="$("$ROOT/scripts/build-smp-kernel.sh" --instance "$INSTANCE" | tail -n1)"
fi
require_file "$KERNEL"

read -r -a hart_list <<< "${HARTS//,/ }"
[ "${#hart_list[@]}" -gt 0 ] || die "--harts is empty"
# 64 is the platform maximum: the simulator's -smp cap and the benchmark
# kernel's CONFIG_NR_CPUS. CI still exercises 4/8 harts; the wider range is for
# manual scaling checks.
for n in "${hart_list[@]}"; do
    [[ "$n" =~ ^[0-9]+$ ]] || die "invalid hart count: $n"
    [ "$n" -ge 1 ] && [ "$n" -le 64 ] || die "hart count must be between 1 and 64: $n"
done

if [ -n "$SOCKETS" ]; then
    [[ "$SOCKETS" =~ ^[0-9]+$ ]] || die "invalid socket count: $SOCKETS"
    [ "$SOCKETS" -ge 1 ] && [ "$SOCKETS" -le 64 ] \
        || die "socket count must be between 1 and 64: $SOCKETS"
    for n in "${hart_list[@]}"; do
        [ $((10#$n % 10#$SOCKETS)) -eq 0 ] || die "--sockets $SOCKETS does not divide $n harts"
    done
fi

extra=()
[ "$MTTCG" -eq 1 ] && extra+=(--mttcg)
[ -n "$MTTCG_MODE" ] && extra+=(--mttcg-mode "$MTTCG_MODE")
[ -n "$MTTCG_CLOCK" ] && extra+=(--mttcg-clock "$MTTCG_CLOCK")
[ "$NO_JIT" -eq 1 ] && extra+=(--no-jit)
mode="st"
[ "$MTTCG" -eq 1 ] && mode="mttcg-${MTTCG_MODE:-default}"
suffix=""
[ -n "$SOCKETS" ] && suffix="-sockets$SOCKETS"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
base="$ws/logs/smp-boot/$stamp-$mode$suffix"
mkdir -p "$base"

tail_log() {
    local log="$1"
    echo "---- tail of $log ----" >&2
    tail -n 80 "$log" 2>/dev/null >&2 || true
}

check_boot() {
    local n="$1" uart="$2" simlog="$3"
    grep -aq 'Linux version' "$uart" || die "no Linux version line in $uart"
    grep -aq 'RHETSIM_INIT_OK' "$uart" || die "no RHETSIM_INIT_OK in $uart"
    if grep -aq 'Kernel panic' "$uart"; then
        die "kernel panic while booting $n harts (see $uart)"
    fi

    local brought
    brought="$(grep -a 'smp: Brought up' "$uart" | tail -n1 || true)"
    if ! printf '%s\n' "$brought" | grep -Eq "smp: Brought up .*[ ,]${n} CPUs?"; then
        tail_log "$uart"
        die "Linux did not bring up $n CPUs (last smp line: ${brought:-none})"
    fi

    local header count index
    header="$(grep -E '^[[:space:]]*CPU[0-9]+' "$uart" | head -n1 || true)"
    [ -n "$header" ] || die "/proc/interrupts header not found in $uart"
    count="$(printf '%s\n' "$header" | grep -oE 'CPU[0-9]+' | wc -l)"
    [ "$count" -eq "$n" ] || die "/proc/interrupts has $count CPU columns, expected $n"
    for ((index = 0; index < n; index++)); do
        printf '%s\n' "$header" | grep -qE "(^|[[:space:]])CPU${index}([[:space:]]|$)" \
            || die "/proc/interrupts lacks CPU$index"
    done

    # RISC-V timer and PLIC rows: N numeric columns and non-decreasing counts
    # between the two /init snapshots.
    local row first_sum second_sum
    row="$(grep -E 'RISC-V INTC.*riscv-timer' "$uart" | head -n1 || true)"
    [ -n "$row" ] || die "riscv-timer interrupt row not found"
    count="$(printf '%s\n' "$row" | awk '{for (i=2; i<=NF; i++) { if ($i ~ /^[0-9]+$/) c++; else break }} END {print c+0}')"
    [ "$count" -eq "$n" ] || die "riscv-timer row has $count CPU counts, expected $n"
    first_sum="$(grep -E 'RISC-V INTC.*riscv-timer' "$uart" | head -n1 \
        | awk '{s=0; for (i=2; i<=NF; i++) { if ($i ~ /^[0-9]+$/) s+=$i; else break }} END {print s+0}')"
    second_sum="$(grep -E 'RISC-V INTC.*riscv-timer' "$uart" | tail -n1 \
        | awk '{s=0; for (i=2; i<=NF; i++) { if ($i ~ /^[0-9]+$/) s+=$i; else break }} END {print s+0}')"
    [ "$second_sum" -ge "$first_sum" ] \
        || die "riscv-timer counts decreased ($first_sum -> $second_sum)"

    row="$(grep -E 'SiFive PLIC.*ttyS0' "$uart" | head -n1 || true)"
    [ -n "$row" ] || die "PLIC ttyS0 interrupt row not found"
    count="$(printf '%s\n' "$row" | awk '{for (i=2; i<=NF; i++) { if ($i ~ /^[0-9]+$/) c++; else break }} END {print c+0}')"
    [ "$count" -eq "$n" ] || die "PLIC ttyS0 row has $count CPU counts, expected $n"

    if ! grep -aq 'simulation finished' "$simlog"; then
        die "simulator did not finish cleanly (see $simlog)"
    fi
}

guard_check() {
    local n="$1" guard_dir="$2"
    local manifest="$guard_dir/manifest-n${n}.toml"
    local guard_uart="$guard_dir/guard-uart.log"
    local guard_sim="$guard_dir/guard-sim.log"
    "$ws/bin/rhetsim-cli" -machine virt -m 64M -smp "$n" --print-manifest > "$manifest"

    set +e
    timeout "$TIMEOUT" "$ws/bin/rhetsim-cli" "$manifest" \
        --firmware "$ws/bin/fw_jump.bin" --kernel "$KERNEL" \
        --initrd "$ws/bin/initramfs.cpio" --dtb "$ws/bin/riscv-virt.dtb" \
        --batch --steps "$STEPS" --uart-log "$guard_uart" --log-file "$guard_sim"
    local rc=$?
    set -e

    [ "$rc" -ne 0 ] || die "DTB guard accepted an $n-CPU manifest with the 2-CPU instance DTB"
    grep -aq "DTB describes 2 CPUs but the manifest has $n harts" "$guard_sim" \
        || { tail_log "$guard_sim"; die "DTB guard failed without the expected error message"; }
    log "DTB guard rejected ${n}-CPU manifest + 2-CPU DTB as expected"
}

log "SMP boot test: instance=$INSTANCE harts=[${hart_list[*]}] runs=$RUNS mttcg=$MTTCG mode=${MTTCG_MODE:-default} sockets=${SOCKETS:-none}"
for n in "${hart_list[@]}"; do
    smp_arg="$n"
    [ -n "$SOCKETS" ] && smp_arg="$n,sockets=$SOCKETS"
    for ((run = 1; run <= RUNS; run++)); do
        logdir="$base/n$n/run$run"
        mkdir -p "$logdir"
        uart="$logdir/uart.log"
        simlog="$logdir/sim.log"
        log "boot n=$n run=$run/$RUNS (log: $logdir)"
        set +e
        timeout "$TIMEOUT" "$ws/bin/rhetsim-cli" -machine virt -m 64M -smp "$smp_arg" \
            -bios "$ws/bin/fw_jump.bin" -kernel "$KERNEL" \
            -initrd "$ws/bin/initramfs.cpio" \
            --batch --steps "$STEPS" --uart-log "$uart" --log-file "$simlog" \
            "${extra[@]}"
        rc=$?
        set -e
        if [ "$rc" -ne 0 ]; then
            tail_log "$uart"
            tail_log "$simlog"
            die "n=$n run=$run failed (exit code $rc)"
        fi
        check_boot "$n" "$uart" "$simlog"
        log "boot n=$n run=$run passed"
    done
    if [ "$CHECK_DTB_GUARD" -eq 1 ]; then
        guard_check "$n" "$base/n$n"
    fi
done

log "SMP boot test passed (harts=[${hart_list[*]}], runs=$RUNS, mode=$mode, sockets=${SOCKETS:-none})"
log "logs: $base"
