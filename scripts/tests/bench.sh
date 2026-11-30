#!/usr/bin/env bash
# Benchmark the simulator's Linux boot (JIT by default).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
RUNS=3
RUNS_SET=0
STEPS="${BOOT_STEPS:-200000000}"
TIMEOUT="${BENCH_TIMEOUT:-180}"
NO_JIT=0
COMPUTE=0
MTTCG=0
MTTCG_MODE=""
MTTCG_SLICE=""
SMP=0
ITERATIONS="${BENCH_ITERATIONS:-10000}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --runs) RUNS="$2"; RUNS_SET=1; shift 2 ;;
        --runs=*) RUNS="${1#*=}"; RUNS_SET=1; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --no-jit) NO_JIT=1; shift ;;
        --mttcg) MTTCG=1; shift ;;
        --mttcg-mode) MTTCG_MODE="$2"; shift 2 ;;
        --mttcg-mode=*) MTTCG_MODE="${1#*=}"; shift ;;
        --mttcg-slice) MTTCG_SLICE="$2"; shift 2 ;;
        --mttcg-slice=*) MTTCG_SLICE="${1#*=}"; shift ;;
        --compute) COMPUTE=1; shift ;;
        --compute-smp) COMPUTE=1; SMP=1; shift ;;
        --iterations) ITERATIONS="$2"; shift 2 ;;
        --iterations=*) ITERATIONS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--runs N] [--steps N] [--timeout SEC] [--no-jit]"
            echo "          [--mttcg] [--mttcg-mode safe|fast] [--mttcg-slice N]"
            echo "          [--compute|--compute-smp] [--iterations N]"
            echo "  default: runs the Linux boot with RHETSIM_JIT_STATS=1 and reports wall time/steps"
            echo "  --mttcg: run the workload with MTTCG (free-running hart threads)"
            echo "  --mttcg-slice: MTTCG instructions per hart scheduling slice (default 1024)"
            echo "  --compute: runs a guest compute workload (BusyBox awk loop) and reports wall time"
            echo "  --compute-smp: two concurrent awk loops (one per guest hart) for MTTCG scaling"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in bin/rhetsim-cli bin/fw_jump.bin bin/Image bin/initramfs.cpio bin/riscv-virt.dtb; do
    require_file "$ws/$f"
done
require_cmd timeout
require_cmd awk
require_cmd mktemp

# Guest compute workload: BusyBox awk runs a tight integer loop, giving a
# compute-bound guest binary that exercises the interpreter/JIT without I/O.
# The marker is split in the awk source ("AWK" "DONE") so the echoed command
# line does not match the output marker.
run_compute_bench() {
    require_cmd setsid
    require_cmd mkfifo
    require_cmd date

    local tmp fifo uart simlog pid offset start_ns end_ns elapsed_ms found seen
    local deadline run_id result median_ms
    local results=()
    local extra=()

    tmp="$(mktemp -d)"
    fifo="$tmp/in"
    uart="$tmp/uart"
    simlog="$tmp/sim.log"
    mkfifo "$fifo"
    [ "$NO_JIT" -eq 1 ] && extra+=(--no-jit)
    [ "$MTTCG" -eq 1 ] && extra+=(--mttcg)
    [ -n "$MTTCG_MODE" ] && extra+=(--mttcg-mode "$MTTCG_MODE")
    [ -n "$MTTCG_SLICE" ] && extra+=(--mttcg-slice "$MTTCG_SLICE")
    run_id="bench-compute-$(date -u +%Y%m%dT%H%M%SZ)"

    RHETSIM_JIT_STATS=1 setsid "$ROOT/run.sh" start "$INSTANCE" --no-lock \
        --run-id "$run_id" "${extra[@]}" < "$fifo" > "$uart" 2> "$simlog" &
    pid=$!
    exec 7>"$fifo"

    deadline=$((SECONDS + TIMEOUT))
    until grep -aq 'RHETSIM_INIT_OK' "$uart" 2>/dev/null; do
        if [ "$SECONDS" -ge "$deadline" ] || ! kill -0 "$pid" 2>/dev/null; then
            tail -n 20 "$uart" >&2 || true
            exec 7>&-
            kill -TERM -"$pid" 2>/dev/null || true
            rm -rf "$tmp"
            die "compute bench: guest did not reach RHETSIM_INIT_OK"
        fi
        sleep 0.2
    done
    # /init takes a real-time-paced 1 s sleep before it execs the shell.
    sleep 1.5
    printf '\n' >&7
    deadline=$((SECONDS + 15))
    until grep -aq '~ #' "$uart" 2>/dev/null; do
        if [ "$SECONDS" -ge "$deadline" ]; then
            tail -n 20 "$uart" >&2 || true
            exec 7>&-
            kill -TERM -"$pid" 2>/dev/null || true
            rm -rf "$tmp"
            die "compute bench: guest shell prompt not seen"
        fi
        sleep 0.1
    done

    log "compute benchmark: instance=$INSTANCE iterations=$ITERATIONS runs=$RUNS no_jit=$NO_JIT mttcg=$MTTCG smp=$SMP mode=${MTTCG_MODE:-default}"
    local expected=""
    if [ "$SMP" -eq 1 ]; then
        expected="$(awk -v n="$ITERATIONS" 'BEGIN{s=0; for(i=0;i<n;i++) s+=i%7; print s}')"
    fi
    for i in $(seq 1 "$RUNS"); do
        offset=$(wc -c < "$uart")
        start_ns=$(date +%s%N)
        if [ "$SMP" -eq 1 ]; then
            printf "awk 'BEGIN{for(i=0;i<%s;i++)s+=i%%7; print \"AWK\" \"DONE0\", s}' & awk 'BEGIN{for(i=0;i<%s;i++)s+=i%%7; print \"AWK\" \"DONE1\", s}' & wait\n" \
                "$ITERATIONS" "$ITERATIONS" >&7
        else
            printf "awk 'BEGIN{for(i=0;i<%s;i++)s+=i%%7; print \"AWK\" \"DONE\", s}'\n" \
                "$ITERATIONS" >&7
        fi
        found=0
        deadline=$((SECONDS + TIMEOUT))
        while [ "$SECONDS" -lt "$deadline" ]; do
            if [ "$SMP" -eq 1 ]; then
                seen=$(tail -c +$((offset + 1)) "$uart" | grep -ao 'AWKDONE[01]' | wc -l || true)
                if [ "$seen" -ge 2 ]; then
                    found=1
                fi
            else
                if tail -c +$((offset + 1)) "$uart" | grep -aq 'AWKDONE'; then
                    found=1
                fi
            fi
            if [ "$found" -eq 1 ]; then
                break
            fi
            if ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.05
        done
        end_ns=$(date +%s%N)
        if [ "$found" -ne 1 ]; then
            tail -n 30 "$uart" >&2 || true
            exec 7>&-
            kill -TERM -"$pid" 2>/dev/null || true
            rm -rf "$tmp"
            die "compute bench: run $i did not finish (iterations=$ITERATIONS, smp=$SMP)"
        fi
        elapsed_ms=$(( (end_ns - start_ns) / 1000000 ))
        results+=("$elapsed_ms")
        result="$(tail -c +$((offset + 1)) "$uart" | grep -a 'AWKDONE' | tr -d '\r')"
        if [ "$SMP" -eq 1 ]; then
            for sum in $(printf '%s\n' "$result" | awk '/AWKDONE[01]/{print $2}'); do
                if [ "$sum" != "$expected" ]; then
                    die "compute-smp: sum mismatch (got $sum, expected $expected)"
                fi
            done
            [ "$(printf '%s\n' "$result" | awk '/AWKDONE[01]/{n++} END{print n+0}')" -ge 2 ] \
                || die "compute-smp: expected two AWKDONE markers"
        fi
        printf 'run %d: %6d ms\n%s\n' "$i" "$elapsed_ms" "$result"
    done

    median_ms="$(printf '%s\n' "${results[@]}" | sort -n | awk '{a[NR]=$1} END { if (NR==0) {print 0} else if (NR%2) {print a[(NR+1)/2]} else {print int((a[NR/2]+a[NR/2+1])/2)} }')"
    log "compute median: ${median_ms} ms (iterations=$ITERATIONS, runs=$RUNS, no_jit=$NO_JIT, mttcg=$MTTCG, smp=$SMP)"

    printf '\001x' >&7 2>/dev/null || true
    local wait_ticks=0
    while kill -0 "$pid" 2>/dev/null && [ "$wait_ticks" -lt 50 ]; do
        sleep 0.1
        wait_ticks=$((wait_ticks + 1))
    done
    exec 7>&-
    kill -TERM -"$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    grep -m1 'jit-stats hart=0' "$simlog" || true
    rm -rf "$tmp"
}

if [ "$COMPUTE" -eq 1 ]; then
    [ "$RUNS_SET" -eq 0 ] && RUNS=1
    run_compute_bench
    exit 0
fi

args=(--instance "$INSTANCE" --batch --steps "$STEPS")
[ "$NO_JIT" -eq 1 ] && args+=(--no-jit)
[ "$MTTCG" -eq 1 ] && args+=(--mttcg)
[ -n "$MTTCG_MODE" ] && args+=(--mttcg-mode "$MTTCG_MODE")
[ -n "$MTTCG_SLICE" ] && args+=(--mttcg-slice "$MTTCG_SLICE")
export RHETSIM_JIT_STATS=1

# The simulator prints JIT counters to stderr from RiscvCpu::drop; keep stderr
# separate from the guest console so the counters can be parsed per run.
errlog="$(mktemp "${TMPDIR:-/tmp}/rhetsim-bench.XXXXXX")"
trap 'rm -f "$errlog"' EXIT

log "benchmark instance '$INSTANCE': runs=$RUNS steps=$STEPS timeout=${TIMEOUT}s no_jit=$NO_JIT mttcg=$MTTCG mode=${MTTCG_MODE:-default}"
results=()
for i in $(seq 1 "$RUNS"); do
    : > "$errlog"
    start_ns="$(date +%s%N)"
    if ! timeout "$TIMEOUT" "$ROOT/run.sh" start "${args[@]}" >/dev/null 2>"$errlog"; then
        tail -n 20 "$errlog" >&2 || true
        die "run $i failed (timeout or simulator error); see $ws/logs/latest"
    fi
    end_ns="$(date +%s%N)"
    elapsed_ms=$(( (end_ns - start_ns) / 1000000 ))
    logdir="$(readlink -f "$ws/logs/latest")"
    simlog="$logdir/sim.log"
    steps_done="$(sed -n 's/.*simulation finished steps=\([0-9]*\).*/\1/p' "$simlog" | tail -n1)"
    [ -n "$steps_done" ] || steps_done=0
    if [ "$elapsed_ms" -gt 0 ]; then
        steps_per_sec=$(( steps_done * 1000 / elapsed_ms ))
    else
        steps_per_sec=0
    fi
    jitline="$(grep -m1 'jit-stats hart=0' "$errlog" || true)"
    results+=("$i|$elapsed_ms|$steps_done|$steps_per_sec")
    printf 'run %d: %6d ms  %12s steps  %10s steps/s\n' "$i" "$elapsed_ms" "$steps_done" "$steps_per_sec"
    [ -n "$jitline" ] && printf '        %s\n' "$jitline"
done

median_ms="$(printf '%s\n' "${results[@]}" | awk -F'|' '{print $2}' | sort -n \
    | awk '{a[NR]=$1} END { if (NR==0) {print 0} else if (NR%2) {print a[(NR+1)/2]} else {print int((a[NR/2]+a[NR/2+1])/2)} }')"
best_ms="$(printf '%s\n' "${results[@]}" | awk -F'|' '{print $2}' | sort -n | head -n1)"
log "median wall time: ${median_ms} ms (best ${best_ms} ms)"
log "run logs: $ws/logs/<run-id>/{sim,uart}.log"
