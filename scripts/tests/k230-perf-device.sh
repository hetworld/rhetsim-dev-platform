#!/usr/bin/env bash
# K230 KPU cross-model check.
#
# Runs the official media chain on the pure-performance KPU device (delayed
# completion, no functional output writes) and requires:
#   * the probe's empty-program handshake to complete with an error IRQ,
#   * the media chain to complete 31 jobs with no failed jobs,
#   * the performance device's replay instruction total (kpu_steps) to equal
#     the functional model's executed-step total for the same workload,
#   * the media summary and k230-kpu line to be stable across repeats.
#
# The functional reference comes from a previous `test k230-media` run
# (--reference) or is produced here by running the functional media chain
# first. The reference is copied before the performance run overwrites the
# media logs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
REPEAT="${K230_PERF_DEVICE_REPEAT:-1}"
REFERENCE=""

usage() {
    cat <<EOF
usage: $0 [--instance NAME] [--no-build] [--repeat N] [--reference FILE]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --repeat) REPEAT="$2"; shift 2 ;;
        --repeat=*) REPEAT="${1#*=}"; shift ;;
        --reference) REFERENCE="$2"; shift 2 ;;
        --reference=*) REFERENCE="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1 (try --help)" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
case "$REPEAT" in
    ''|*[!0-9]*) die "--repeat expects a positive integer" ;;
esac
[ "$REPEAT" -ge 1 ] || die "--repeat expects a positive integer"

[ "$BUILD" -eq 1 ] && "$ROOT/run.sh" build "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_file "$ws/bin/rhetsim-cli"
logdir="$ws/logs/k230-perf-device"
mkdir -p "$logdir"

log_msg() { printf '[k230-perf-device] %s\n' "$*"; }
fail() {
    printf '::error::%s\n' "$*" >&2
    exit 1
}
kpu_field() {
    local line="$1" key="$2"
    printf '%s\n' "$line" | sed -n "s/.* ${key}=\([0-9][0-9]*\).*/\1/p" | head -n1
}
kpu_model() {
    printf '%s\n' "$1" | sed -n 's/.*model=\([a-z][a-z-]*\).*/\1/p' | head -n1
}

# A functional reference is required. Reuse a previous functional media run
# or produce one now.
if [ -z "$REFERENCE" ]; then
    log_msg "running the functional media chain to produce the reference"
    "$ROOT/run.sh" test k230-media --instance "$INSTANCE" --no-build
    REFERENCE="$ws/logs/k230-media/k230-kpu.txt"
fi
require_file "$REFERENCE"
ref_file="$logdir/reference.txt"
cp "$REFERENCE" "$ref_file"
ref_line="$(cat "$ref_file")"
ref_model="$(kpu_model "$ref_line")"
[ "$ref_model" = "functional" ] ||
    fail "reference $REFERENCE is not a functional KPU summary ('$ref_line')"
ref_jobs="$(kpu_field "$ref_line" jobs)"
ref_steps="$(kpu_field "$ref_line" kpu_steps)"
[ -n "$ref_jobs" ] && [ -n "$ref_steps" ] || fail "incomplete functional reference"
log_msg "functional reference: jobs=$ref_jobs kpu_steps=$ref_steps"

log_msg "running the performance probe (KPU empty program + AI2D empty window error IRQs)"
RHETSIM_ARGS="--k230-kpu-model performance --k230-ai2d-model performance" \
    "$ROOT/run.sh" test k230-probe --instance "$INSTANCE" --no-build
# The probe's RT log is the deterministic exception-path evidence; the boot
# may be killed by its timeout before the CLI's end-of-boot summary.
rt_log="$ws/logs/k230-probe-rt.log"
require_file "$rt_log"
grep -aq "AI2D: poll=1 intr_num=2" "$rt_log" ||
    fail "the performance AI2D exception path did not complete (intr_num != 2)"
log_msg "ok: performance probe (KPU + AI2D exception IRQs)"

log_msg "running the media chain on the performance KPU, repeat=$REPEAT"
RHETSIM_ARGS="--k230-kpu-model performance" K230_MEDIA_REPEAT="$REPEAT" \
    "$ROOT/run.sh" test k230-media --instance "$INSTANCE" --no-build

declare -a lines=()
for ((run = 1; run <= REPEAT; run++)); do
    suffix=""
    [ "$run" -gt 1 ] && suffix="-r$run"
    perf_file="$ws/logs/k230-media/k230-kpu$suffix.txt"
    require_file "$perf_file"
    perf_line="$(cat "$perf_file")"
    model="$(kpu_model "$perf_line")"
    [ "$model" = "performance" ] ||
        fail "run $run did not use the performance KPU ('$perf_line')"
    jobs="$(kpu_field "$perf_line" jobs)"
    steps="$(kpu_field "$perf_line" kpu_steps)"
    failed="$(kpu_field "$perf_line" failed_jobs)"
    [ "$failed" = "0" ] || fail "run $run: performance KPU failed $failed job(s)"
    [ "$jobs" = "$ref_jobs" ] ||
        fail "run $run: performance jobs $jobs != functional jobs $ref_jobs"
    [ "$steps" = "$ref_steps" ] ||
        fail "run $run: performance kpu_steps $steps != functional kpu_steps $ref_steps"
    lines+=("$perf_line")
done

deterministic=true
for ((run = 1; run < REPEAT; run++)); do
    if [ "${lines[$run]}" != "${lines[0]}" ]; then
        deterministic=false
    fi
done
[ "$deterministic" = true ] || fail "repeated performance boots produced different k230-kpu summaries"
if [ "$REPEAT" -gt 1 ]; then
    log_msg "deterministic across $REPEAT performance boots"
fi

log_msg "ok: jobs=$ref_jobs kpu_steps=$ref_steps match the functional model"
log_msg "PASS canmv-k230 performance KPU device (probe + media cross-model)"
