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
INTBENCH=0
HARTS_LIST=""
HARTS_SET=0
NO_PIN=0
MTTCG=0
MTTCG_MODE=""
MTTCG_SLICE=""
MTTCG_CLOCK=""
SMP=0
ITERATIONS="${BENCH_ITERATIONS:-10000}"
ITER_SET=0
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
        --mttcg-clock) MTTCG_CLOCK="$2"; shift 2 ;;
        --mttcg-clock=*) MTTCG_CLOCK="${1#*=}"; shift ;;
        --compute) COMPUTE=1; shift ;;
        --compute-smp) COMPUTE=1; SMP=1; shift ;;
        --intbench) INTBENCH=1; shift ;;
        --harts) HARTS_LIST="$2"; HARTS_SET=1; shift 2 ;;
        --harts=*) HARTS_LIST="${1#*=}"; HARTS_SET=1; shift ;;
        --no-pin) NO_PIN=1; shift ;;
        --iterations) ITERATIONS="$2"; ITER_SET=1; shift 2 ;;
        --iterations=*) ITERATIONS="${1#*=}"; ITER_SET=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--runs N] [--steps N] [--timeout SEC] [--no-jit]"
            echo "          [--mttcg] [--mttcg-mode safe|fast] [--mttcg-slice N]"
            echo "          [--mttcg-clock div|aggregate]"
            echo "          [--compute|--compute-smp] [--iterations N]"
            echo "          [--intbench [--harts LIST] [--no-pin]]"
            echo "  default: runs the Linux boot with RHETSIM_JIT_STATS=1 and reports wall time/steps"
            echo "  --mttcg: run the workload with MTTCG (free-running hart threads)"
            echo "  --mttcg-slice: MTTCG instructions per hart scheduling slice (default 1024)"
            echo "  --compute: runs a guest compute workload (BusyBox awk loop) and reports wall time"
            echo "  --compute-smp: two concurrent awk loops (one per guest hart) for MTTCG scaling"
            echo "  --intbench: runs the freestanding rhetsim-bench integer benchmark; --harts is a"
            echo "              comma-separated list (e.g. 1,2,4,8), default 2"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ "$INTBENCH" -eq 1 ] && [ "$COMPUTE" -eq 1 ] \
    && die "--intbench and --compute/--compute-smp are mutually exclusive"
[ "$INTBENCH" -eq 0 ] && [ "$HARTS_SET" -eq 1 ] && die "--harts requires --intbench"
[ "$INTBENCH" -eq 0 ] && [ "$NO_PIN" -eq 1 ] && die "--no-pin requires --intbench"
case "${MTTCG_CLOCK:-aggregate}" in
    div|aggregate) ;;
    *) die "--mttcg-clock must be 'div' or 'aggregate'" ;;
esac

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
    [ -n "$MTTCG_CLOCK" ] && extra+=(--mttcg-clock "$MTTCG_CLOCK")
    run_id="bench-compute-$(date -u +%Y%m%dT%H%M%SZ)"

    RHETSIM_JIT_STATS=1 setsid "$ROOT/run.sh" start "$INSTANCE" --platform --no-lock \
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

median_of() {
    if [ "$#" -eq 0 ]; then
        printf '0\n'
        return
    fi
    printf '%s\n' "$@" | sort -n \
        | awk '{a[NR]=$1} END { if (NR==0) print 0; else if (NR%2) print a[(NR+1)/2]; else print int((a[NR/2]+a[NR/2+1])/2) }'
}

intbench_fail() {
    local uart="$1" message="$2"
    echo "---- tail of $uart ----" >&2
    tail -n 80 "$uart" >&2 2>/dev/null || true
    kill -TERM -"$INTBENCH_PID" 2>/dev/null || true
    wait "$INTBENCH_PID" 2>/dev/null || true
    die "$message"
}

# Boot a quick-mode guest with N harts, then run the freestanding integer
# benchmark on one pinned worker per hart. Host wall time (from all BEGIN
# markers to all DONE markers) is the authoritative scaling metric; the
# benchmark's guest_ns comes from the shared virtual clock and is diagnostic.
run_intbench() {
    require_cmd setsid
    require_cmd mkfifo
    require_cmd date
    require_cmd awk

    [ "$RUNS_SET" -eq 0 ] && RUNS=5
    [ "$ITER_SET" -eq 0 ] && ITERATIONS=200000
    [ "$HARTS_SET" -eq 0 ] && HARTS_LIST=2
    [ "$ITERATIONS" -gt 0 ] || die "intbench iterations must be positive"

    read -r -a harts <<< "${HARTS_LIST//,/ }"
    [ "${#harts[@]}" -gt 0 ] || die "--harts is empty"
    for n in "${harts[@]}"; do
        [[ "$n" =~ ^[0-9]+$ ]] || die "invalid hart count: $n"
        [ "$n" -ge 1 ] && [ "$n" -le 8 ] || die "intbench supports 1..8 harts, got $n"
    done

    local expected_iters expected_checksum
    read -r expected_iters expected_checksum < "$ROOT/tools/bench/selftest.expected" \
        || die "cannot read tools/bench/selftest.expected"
    case "$expected_checksum" in
        0|0x0|0x0000000000000000|0000000000000000)
            die "tools/bench/selftest.expected has no checksum; run scripts/build-bench.sh once in the guest" ;;
    esac
    expected_checksum="${expected_checksum#0x}"
    expected_checksum="${expected_checksum,,}"

    local kernel bench_bin combined cli
    cli="${RHETSIM_BIN:-$ws/bin/rhetsim-cli}"
    require_file "$cli"
    kernel="$("$ROOT/scripts/build-smp-kernel.sh" --instance "$INSTANCE" | tail -n1)"
    require_file "$kernel"
    bench_bin="$("$ROOT/scripts/build-bench.sh" | tail -n1)"
    require_file "$bench_bin"

    INTBENCH_TMP="$(mktemp -d)"
    trap 'rm -rf "$INTBENCH_TMP"' EXIT
    combined="$("$ROOT/scripts/build-bench-initramfs.sh" \
        --base "$ws/bin/initramfs.cpio" --binary "$bench_bin" \
        --out "$INTBENCH_TMP/initramfs-bench.cpio" | tail -n1)"
    require_file "$combined"

    local stamp base
    stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    base="$ws/logs/bench-int/$stamp"
    mkdir -p "$base"

    declare -A boot_ms_by_n=()
    declare -A median_ms_by_n=()
    declare -A median_loop_ms_by_n=()
    declare -A aggregate_by_n=()
    declare -A aggregate_loop_by_n=()
    declare -A per_hart_by_n=()
    declare -A per_hart_loop_by_n=()

    log "intbench: instance=$INSTANCE harts=[${harts[*]}] iterations=$ITERATIONS runs=$RUNS no_jit=$NO_JIT mttcg=$MTTCG mode=${MTTCG_MODE:-default} pin=$((1 - NO_PIN))"

    local n
    for n in "${harts[@]}"; do
        local logdir fifo uart simlog extra=() boot_start boot_end boot_ms
        local off online deadline selftest_line guest_selftest_ck guest_selftest_iters
        local round elapsed_ms loop_ms start_ns end_ns loop_start_ns loop_end_ns prompt_deadline
        local -a round_ms=()
        local -a round_loop_ms=()

        logdir="$base/n$n"
        mkdir -p "$logdir"
        fifo="$INTBENCH_TMP/n$n.in"
        uart="$logdir/uart.log"
        simlog="$logdir/sim.log"
        mkfifo "$fifo"
        [ "$NO_JIT" -eq 1 ] && extra+=(--no-jit)
        [ "$MTTCG" -eq 1 ] && extra+=(--mttcg)
        [ -n "$MTTCG_MODE" ] && extra+=(--mttcg-mode "$MTTCG_MODE")
        [ -n "$MTTCG_SLICE" ] && extra+=(--mttcg-slice "$MTTCG_SLICE")
        [ -n "$MTTCG_CLOCK" ] && extra+=(--mttcg-clock "$MTTCG_CLOCK")

        boot_start="$(date +%s%N)"
        RHETSIM_JIT_STATS=1 setsid "$cli" \
            -machine virt -m 64M -smp "$n" \
            -bios "$ws/bin/fw_jump.bin" -kernel "$kernel" -initrd "$combined" \
            "${extra[@]}" < "$fifo" > "$uart" 2> "$simlog" &
        INTBENCH_PID=$!
        exec 7>"$fifo"

        deadline=$((SECONDS + TIMEOUT))
        until grep -aq 'RHETSIM_INIT_OK' "$uart" 2>/dev/null; do
            if [ "$SECONDS" -ge "$deadline" ] || ! kill -0 "$INTBENCH_PID" 2>/dev/null; then
                intbench_fail "$uart" "intbench n=$n: guest did not reach RHETSIM_INIT_OK"
            fi
            sleep 0.1
        done
        boot_end="$(date +%s%N)"
        boot_ms=$(( (boot_end - boot_start) / 1000000 ))
        boot_ms_by_n[$n]=$boot_ms
        log "n=$n booted in ${boot_ms} ms (log: $logdir)"

        if ! grep -aqE "smp: Brought up .*[ ,]${n} CPUs?" "$uart"; then
            intbench_fail "$uart" "intbench n=$n: Linux did not bring up $n CPUs"
        fi

        sleep 1.5
        printf '\n' >&7
        deadline=$((SECONDS + 15))
        until grep -aq '~ #' "$uart" 2>/dev/null; do
            if [ "$SECONDS" -ge "$deadline" ]; then
                intbench_fail "$uart" "intbench n=$n: guest shell prompt not seen"
            fi
            sleep 0.1
        done

        off=$(wc -c < "$uart")
        printf '/bin/busybox nproc\n' >&7
        deadline=$((SECONDS + 30))
        online=""
        while [ "$SECONDS" -lt "$deadline" ]; do
            online="$(tail -c +$((off + 1)) "$uart" | tr -d '\r' | grep -aE '^[0-9]+$' | tail -n1 || true)"
            [ -n "$online" ] && break
            kill -0 "$INTBENCH_PID" 2>/dev/null \
                || intbench_fail "$uart" "intbench n=$n: simulator exited during nproc"
            sleep 0.05
        done
        [ "$online" = "$n" ] \
            || intbench_fail "$uart" "intbench n=$n: guest reports '${online:-no}' online CPUs"

        off=$(wc -c < "$uart")
        printf '/bench/bench selftest\n' >&7
        deadline=$((SECONDS + 60))
        selftest_line=""
        while [ "$SECONDS" -lt "$deadline" ]; do
            selftest_line="$(tail -c +$((off + 1)) "$uart" | tr -d '\r' \
                | grep -aE 'RHETSIM_BENCH_SELFTEST ok=[01][[:space:]]+checksum=[0-9a-f]+[[:space:]]+iterations=[0-9]+' \
                | tail -n1 || true)"
            [ -n "$selftest_line" ] && break
            kill -0 "$INTBENCH_PID" 2>/dev/null \
                || intbench_fail "$uart" "intbench n=$n: simulator exited during selftest"
            sleep 0.05
        done
        [[ "$selftest_line" =~ ok=1[[:space:]]+checksum=([0-9a-f]+)[[:space:]]+iterations=([0-9]+) ]] \
            || intbench_fail "$uart" "intbench n=$n: benchmark selftest failed (${selftest_line:-no output})"
        guest_selftest_ck="${BASH_REMATCH[1]}"
        guest_selftest_iters="${BASH_REMATCH[2]}"
        [ "$guest_selftest_ck" = "$expected_checksum" ] \
            || intbench_fail "$uart" "intbench n=$n: selftest checksum $guest_selftest_ck != $expected_checksum"
        [ "$guest_selftest_iters" = "$expected_iters" ] \
            || intbench_fail "$uart" "intbench n=$n: selftest iterations $guest_selftest_iters != $expected_iters"

        for ((round = 1; round <= RUNS + 1; round++)); do
            local i seg begins dones done_line run_checksum=""
            local -a done_lines=()
            declare -A ck_by_id=() ns_by_id=() cpu_by_id=()

            off=$(wc -c < "$uart")
            kill -0 "$INTBENCH_PID" 2>/dev/null \
                || intbench_fail "$uart" "intbench n=$n run=$round: simulator exited before the round"
            start_ns="$(date +%s%N)"
            for ((i = 0; i < n; i++)); do
                if [ "$NO_PIN" -eq 1 ]; then
                    printf '/bench/bench run %s %s &\n' "$ITERATIONS" "$i" >&7 \
                        || intbench_fail "$uart" "intbench n=$n run=$round: lost guest stdin"
                else
                    printf '/bin/busybox taskset -c %s /bench/bench run %s %s &\n' "$i" "$ITERATIONS" "$i" >&7 \
                        || intbench_fail "$uart" "intbench n=$n run=$round: lost guest stdin"
                fi
            done
            printf 'wait\n' >&7 \
                || intbench_fail "$uart" "intbench n=$n run=$round: lost guest stdin"

            deadline=$((SECONDS + TIMEOUT))
            loop_start_ns=""
            begins=0
            while [ "$SECONDS" -lt "$deadline" ]; do
                seg="$(tail -c +$((off + 1)) "$uart" | tr -d '\r' || true)"
                begins="$(printf '%s\n' "$seg" \
                    | grep -aoE 'RHETSIM_BENCH_BEGIN id=[0-9]+' | sort -u | wc -l || true)"
                if [ "$begins" -ge "$n" ]; then
                    loop_start_ns="$(date +%s%N)"
                    break
                fi
                kill -0 "$INTBENCH_PID" 2>/dev/null \
                    || intbench_fail "$uart" "intbench n=$n run=$round: simulator exited before BEGIN"
                sleep 0.005
            done
            [ -n "$loop_start_ns" ] \
                || intbench_fail "$uart" "intbench n=$n run=$round: only ${begins:-0}/$n BEGIN markers"

            loop_end_ns=""
            dones=0
            while [ "$SECONDS" -lt "$deadline" ]; do
                seg="$(tail -c +$((off + 1)) "$uart" | tr -d '\r' || true)"
                dones="$(printf '%s\n' "$seg" \
                    | grep -aoE 'RHETSIM_BENCH_DONE[0-9]+ checksum=[0-9a-f]+ guest_ns=[0-9]+ iters=[0-9]+ cpu=-?[0-9]+' \
                    | sort -u | wc -l || true)"
                if [ "$dones" -ge "$n" ]; then
                    loop_end_ns="$(date +%s%N)"
                    end_ns="$loop_end_ns"
                    break
                fi
                kill -0 "$INTBENCH_PID" 2>/dev/null \
                    || intbench_fail "$uart" "intbench n=$n run=$round: simulator exited before DONE"
                sleep 0.005
            done
            [ -n "$loop_end_ns" ] \
                || intbench_fail "$uart" "intbench n=$n run=$round: only ${dones:-0}/$n DONE markers"

            elapsed_ms=$(( (end_ns - start_ns) / 1000000 ))
            loop_ms=$(( (loop_end_ns - loop_start_ns) / 1000000 ))

            mapfile -t done_lines < <(
                tail -c +$((off + 1)) "$uart" | tr -d '\r' \
                    | grep -aoE 'RHETSIM_BENCH_DONE[0-9]+ checksum=[0-9a-f]+ guest_ns=[0-9]+ iters=[0-9]+ cpu=-?[0-9]+' \
                    | sort -u
            )
            for done_line in "${done_lines[@]}"; do
                [[ "$done_line" =~ ^RHETSIM_BENCH_DONE([0-9]+)[[:space:]]checksum=([0-9a-f]+)[[:space:]]guest_ns=([0-9]+)[[:space:]]iters=([0-9]+)[[:space:]]cpu=(-?[0-9]+)$ ]] \
                    || intbench_fail "$uart" "intbench n=$n run=$round: malformed DONE line: $done_line"
                local id="${BASH_REMATCH[1]}" ck="${BASH_REMATCH[2]}"
                local ns="${BASH_REMATCH[3]}" iters="${BASH_REMATCH[4]}" cpu="${BASH_REMATCH[5]}"
                [ "$id" -lt "$n" ] \
                    || intbench_fail "$uart" "intbench n=$n run=$round: unexpected worker id $id"
                [ "$iters" = "$ITERATIONS" ] \
                    || intbench_fail "$uart" "intbench n=$n run=$round: worker $id ran $iters iterations"
                [ "$ns" -gt 0 ] \
                    || intbench_fail "$uart" "intbench n=$n run=$round: worker $id reported guest_ns=0"
                if [ "$NO_PIN" -eq 0 ] && [ "$cpu" != "$id" ]; then
                    intbench_fail "$uart" "intbench n=$n run=$round: worker $id ran on cpu $cpu"
                fi
                ck_by_id[$id]="$ck"
                ns_by_id[$id]="$ns"
                cpu_by_id[$id]="$cpu"
            done
            for ((i = 0; i < n; i++)); do
                [ -n "${ck_by_id[$i]:-}" ] \
                    || intbench_fail "$uart" "intbench n=$n run=$round: missing DONE$i"
            done
            run_checksum="${ck_by_id[0]}"
            for ((i = 1; i < n; i++)); do
                [ "${ck_by_id[$i]}" = "$run_checksum" ] \
                    || intbench_fail "$uart" "intbench n=$n run=$round: checksum mismatch worker $i"
            done

            if [ "$round" -eq 1 ]; then
                printf 'n=%d warmup: wall=%6d ms loop=%6d ms (not counted)  checksum=%s\n' \
                    "$n" "$elapsed_ms" "$loop_ms" "$run_checksum"
            else
                round_ms+=("$elapsed_ms")
                round_loop_ms+=("$loop_ms")
                printf 'n=%d run %d: wall=%6d ms loop=%6d ms  ' \
                    "$n" "$((round - 1))" "$elapsed_ms" "$loop_ms"
                for ((i = 0; i < n; i++)); do
                    printf 'cpu%s ck=%s ns=%s  ' "${cpu_by_id[$i]}" "${ck_by_id[$i]}" "${ns_by_id[$i]}"
                done
                printf '\n'
            fi

            prompt_deadline=$((SECONDS + 15))
            while [ "$SECONDS" -lt "$prompt_deadline" ]; do
                if tail -c +$((off + 1)) "$uart" | grep -aq '~ #'; then
                    break
                fi
                sleep 0.05
            done
        done

        local median_ms median_loop_ms aggregate per_hart
        local aggregate_loop per_hart_loop
        median_ms="$(median_of "${round_ms[@]}")"
        median_loop_ms="$(median_of "${round_loop_ms[@]}")"
        if [ "$median_ms" -gt 0 ]; then
            aggregate=$(( n * ITERATIONS * 1000 / median_ms ))
        else
            aggregate=0
        fi
        if [ "$median_loop_ms" -gt 0 ]; then
            aggregate_loop=$(( n * ITERATIONS * 1000 / median_loop_ms ))
        else
            aggregate_loop=0
        fi
        per_hart=$(( aggregate / n ))
        per_hart_loop=$(( aggregate_loop / n ))
        median_ms_by_n[$n]=$median_ms
        median_loop_ms_by_n[$n]=$median_loop_ms
        aggregate_by_n[$n]=$aggregate
        aggregate_loop_by_n[$n]=$aggregate_loop
        per_hart_by_n[$n]=$per_hart
        per_hart_loop_by_n[$n]=$per_hart_loop
        log "n=$n wall median=${median_ms} ms loop median=${median_loop_ms} ms wall aggregate=${aggregate} iters/s loop aggregate=${aggregate_loop} iters/s"
        if grep -aq 'jit-stats hart=' "$simlog"; then
            grep -a 'jit-stats hart=' "$simlog" | sed 's/^/  /' >&2 || true
            log "n=$n jit aggregate: $(grep -a 'jit-stats hart=' "$simlog" | awk '
                { for (i = 2; i <= NF; i++) { split($i, kv, "="); sum[kv[1]] += kv[2] } }
                END { printf "execs=%d compiles=%d invalidations=%d compile_ms=%.1f slow_loads=%d slow_stores=%d",
                    sum["execs"], sum["compiles"], sum["invalidations"], sum["compile_ms"],
                    sum["slow_loads"], sum["slow_stores"] }')"
        fi

        printf '\001x' >&7 2>/dev/null || true
        exec 7>&-
        for _ in $(seq 1 50); do
            kill -0 "$INTBENCH_PID" 2>/dev/null || break
            sleep 0.1
        done
        kill -TERM -"$INTBENCH_PID" 2>/dev/null || true
        wait "$INTBENCH_PID" 2>/dev/null || true
    done

    log "intbench summary (iterations=$ITERATIONS runs=$RUNS; scale_vs_1 uses job wall, loop_scale uses the last-BEGIN to last-DONE window)"
    local scale efficiency loop_scale loop_efficiency
    for n in "${harts[@]}"; do
        scale="n/a"
        efficiency="n/a"
        loop_scale="n/a"
        loop_efficiency="n/a"
        if [ -n "${median_ms_by_n[1]:-}" ] && [ "${median_ms_by_n[1]}" -gt 0 ] \
            && [ "${median_ms_by_n[$n]}" -gt 0 ]; then
            scale="$(awk -v n="$n" -v w1="${median_ms_by_n[1]}" -v wn="${median_ms_by_n[$n]}" \
                'BEGIN { printf "%.2f", n * w1 / wn }')"
            efficiency="$(awk -v s="$scale" -v n="$n" 'BEGIN { printf "%.2f", s / n }')"
        fi
        if [ -n "${median_loop_ms_by_n[1]:-}" ] && [ "${median_loop_ms_by_n[1]}" -gt 0 ] \
            && [ "${median_loop_ms_by_n[$n]}" -gt 0 ]; then
            loop_scale="$(awk -v n="$n" -v w1="${median_loop_ms_by_n[1]}" -v wn="${median_loop_ms_by_n[$n]}" \
                'BEGIN { printf "%.2f", n * w1 / wn }')"
            loop_efficiency="$(awk -v s="$loop_scale" -v n="$n" 'BEGIN { printf "%.2f", s / n }')"
        fi
        printf 'n=%d boot=%d ms wall=%d ms loop=%d ms scale_vs_1=%s efficiency=%s loop_scale=%s loop_efficiency=%s loop_aggregate=%d iters/s loop_per_hart=%d iters/s\n' \
            "$n" "${boot_ms_by_n[$n]}" "${median_ms_by_n[$n]}" "${median_loop_ms_by_n[$n]}" \
            "$scale" "$efficiency" "$loop_scale" "$loop_efficiency" \
            "${aggregate_loop_by_n[$n]}" "${per_hart_loop_by_n[$n]}"
    done
    [ -n "${median_ms_by_n[1]:-}" ] \
        || log "note: include 1 in --harts to compute scale_vs_1"
    log "intbench logs: $base"
}

if [ "$INTBENCH" -eq 1 ]; then
    run_intbench
    exit 0
fi

if [ "$COMPUTE" -eq 1 ]; then
    [ "$RUNS_SET" -eq 0 ] && RUNS=1
    run_compute_bench
    exit 0
fi

args=(--instance "$INSTANCE" --platform --batch --steps "$STEPS")
[ "$NO_JIT" -eq 1 ] && args+=(--no-jit)
[ "$MTTCG" -eq 1 ] && args+=(--mttcg)
[ -n "$MTTCG_MODE" ] && args+=(--mttcg-mode "$MTTCG_MODE")
[ -n "$MTTCG_SLICE" ] && args+=(--mttcg-slice "$MTTCG_SLICE")
[ -n "$MTTCG_CLOCK" ] && args+=(--mttcg-clock "$MTTCG_CLOCK")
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
