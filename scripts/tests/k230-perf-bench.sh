#!/usr/bin/env bash
# K230 end-to-end AI pipeline benchmark.
#
# Boots the official AI workload on both pure-performance models for N
# inferences (--frames, default 3), prints the aggregate stage and steady-state
# pipeline tables from the deterministic pipeline report, and requires
# repeated boots to reproduce that report byte-for-byte.
#
# The functional stage references are reused from a previous `test k230-ai`
# run; when they are missing (or --refresh-reference is passed) one functional
# boot produces them first.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
REPEAT="${K230_PERF_BENCH_REPEAT:-2}"
STEPS="${BOOT_STEPS:-12000000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-1200}"
BENCH_DIR="${K230_PERF_BENCH_DIR:-}"
KPU_REFERENCE="${K230_PERF_BENCH_KPU_REFERENCE:-}"
AI2D_REFERENCE="${K230_PERF_BENCH_AI2D_REFERENCE:-}"
FRAMES="${K230_PERF_BENCH_FRAMES:-3}"
REFRESH_REFERENCE=0

usage() {
    cat <<EOF
usage: $0 [--instance NAME] [--no-build] [--repeat N] [--frames N]
          [--bench-dir DIR] [--reference-summary FILE]
          [--ai2d-reference-summary FILE]
          [--refresh-reference] [--steps N] [--timeout SEC]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --repeat) REPEAT="$2"; shift 2 ;;
        --repeat=*) REPEAT="${1#*=}"; shift ;;
        --frames) FRAMES="$2"; shift 2 ;;
        --frames=*) FRAMES="${1#*=}"; shift ;;
        --bench-dir) BENCH_DIR="$2"; shift 2 ;;
        --bench-dir=*) BENCH_DIR="${1#*=}"; shift ;;
        --reference-summary) KPU_REFERENCE="$2"; shift 2 ;;
        --reference-summary=*) KPU_REFERENCE="${1#*=}"; shift ;;
        --ai2d-reference-summary) AI2D_REFERENCE="$2"; shift 2 ;;
        --ai2d-reference-summary=*) AI2D_REFERENCE="${1#*=}"; shift ;;
        --refresh-reference) REFRESH_REFERENCE=1; shift ;;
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
case "$REPEAT" in
    ''|*[!0-9]*) die "--repeat expects a positive integer" ;;
esac
[ "$REPEAT" -ge 1 ] || die "--repeat expects a positive integer"
case "$FRAMES" in
    ''|*[!0-9]*) die "--frames expects an integer in 1..16" ;;
esac
[ "$FRAMES" -ge 1 ] && [ "$FRAMES" -le 16 ] || die "--frames expects an integer in 1..16"

[ "$BUILD" -eq 1 ] && "$ROOT/run.sh" build "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_file "$ws/bin/rhetsim-cli"

bench_root="${BENCH_DIR:-$ws/logs/k230-perf-bench}"
mkdir -p "$bench_root"
rm -rf "$bench_root"/perf "$bench_root"/perf-r* "$bench_root"/pipeline "$bench_root"/pipeline-r*

log_msg() { printf '[k230-perf-bench] %s\n' "$*"; }
fail() {
    printf '::error::%s\n' "$*" >&2
    exit 1
}
kpu_model() {
    printf '%s\n' "$1" | sed -n 's/.*model=\([a-z][a-z-]*\).*/\1/p' | head -n1
}

if [ "$REFRESH_REFERENCE" -eq 1 ] &&
    { [ -n "$KPU_REFERENCE" ] || [ -n "$AI2D_REFERENCE" ]; }; then
    fail "--refresh-reference writes the default paths; do not combine it with custom references"
fi
kpu_ref="${KPU_REFERENCE:-$ws/logs/k230-ai/k230-kpu-functional.txt}"
ai2d_ref="${AI2D_REFERENCE:-$ws/logs/k230-ai/k230-ai2d-functional.txt}"
if [ "$REFRESH_REFERENCE" -eq 1 ] || [ ! -f "$kpu_ref" ] || [ ! -f "$ai2d_ref" ]; then
    log_msg "producing the functional stage references with one AI boot"
    "$ROOT/run.sh" test k230-ai --instance "$INSTANCE" --no-build --full \
        --steps "$STEPS" --timeout "$BOOT_TIMEOUT"
    kpu_ref="$ws/logs/k230-ai/k230-kpu-functional.txt"
    ai2d_ref="$ws/logs/k230-ai/k230-ai2d-functional.txt"
fi
require_file "$kpu_ref"
require_file "$ai2d_ref"
[ "$(kpu_model "$(cat "$kpu_ref")")" = "functional" ] ||
    fail "KPU reference is not a functional summary: $(cat "$kpu_ref")"
[ "$(kpu_model "$(cat "$ai2d_ref")")" = "functional" ] ||
    fail "AI2D reference is not a functional summary: $(cat "$ai2d_ref")"

log_msg "running the dual-performance AI workload, repeat=$REPEAT frames=$FRAMES"
"$ROOT/run.sh" test k230-ai --instance "$INSTANCE" --no-build --full \
    --steps "$STEPS" --timeout "$BOOT_TIMEOUT" \
    --kpu-model performance --ai2d-model performance --no-compare \
    --repeat "$REPEAT" --frames "$FRAMES" \
    --reference-summary "$kpu_ref" --ai2d-reference-summary "$ai2d_ref" \
    --ai2d-jobs 15 \
    --perf-report-dir "$bench_root/perf" \
    --ai2d-perf-report-dir "$bench_root/perf" \
    --pipeline-perf-report-dir "$bench_root/pipeline" \
    --pipeline-perf-label pipeline-full

for ((run = 1; run <= REPEAT; run++)); do
    suffix=""
    [ "$run" -gt 1 ] && suffix="-r$run"
    require_file "$bench_root/perf$suffix/k230-perf.json"
    require_file "$bench_root/perf$suffix/k230-ai2d-perf.json"
    require_file "$bench_root/pipeline$suffix/k230-pipeline-perf.json"
    if [ "$run" -gt 1 ]; then
        cmp -s "$bench_root/pipeline/k230-pipeline-perf.json" \
            "$bench_root/pipeline$suffix/k230-pipeline-perf.json" ||
            fail "repeat $run produced a different pipeline report"
    fi
done
if [ "$REPEAT" -gt 1 ]; then
    log_msg "deterministic across $REPEAT pipeline reports"
fi

python3 "$ROOT/scripts/tests/k230-perf-check.py" "$bench_root/perf/k230-perf.json"
python3 "$ROOT/scripts/tests/k230-ai2d-perf-check.py" \
    --expect-jobs "$((15 * FRAMES))" "$bench_root/perf/k230-ai2d-perf.json"
python3 "$ROOT/scripts/tests/k230-pipeline-perf-check.py" \
    --ai2d-report "$bench_root/perf/k230-ai2d-perf.json" \
    --kpu-report "$bench_root/perf/k230-perf.json" \
    --expect-frames "$FRAMES" \
    --expect-ai2d-jobs "$((15 * FRAMES))" --expect-kpu-jobs "$((31 * FRAMES))" \
    --expect-ai2d-jobs-per-frame 15 --expect-kpu-jobs-per-frame 31 \
    "$bench_root/pipeline/k230-pipeline-perf.json"

python3 - "$bench_root" "$INSTANCE" "$REPEAT" "$FRAMES" <<'PY'
import json
import sys
from pathlib import Path

bench_root, instance, repeat, frames = sys.argv[1:5]
pipeline = json.load(open(Path(bench_root) / "pipeline" / "k230-pipeline-perf.json"))
rows = []
for level in ("balanced", "accurate"):
    row = pipeline["pipeline"][level]
    rows.append(
        (level, row["ai2d_ns"], row["kpu_ns"], row["duration_ns"], row["fps_milli"])
    )
steady_rows = []
for level in ("balanced", "accurate"):
    row = pipeline["steady_state"][level]
    steady_rows.append(
        (
            level,
            row["serialized_ns"],
            row["serialized_fps_milli"],
            row["overlapped_ns"],
            row["overlapped_fps_milli"],
            row["bound"],
        )
    )
aggregate = {
    stage: {
        "jobs": pipeline["stages"][stage]["jobs"],
        "balanced_ns": pipeline["stages"][stage]["timing"]["balanced"]["duration_ns"],
        "accurate_ns": pipeline["stages"][stage]["timing"]["accurate"]["duration_ns"],
    }
    for stage in ("ai2d", "kpu")
}
print(f"[k230-perf-bench] per-frame pipeline latency (frames={pipeline['frames']})")
print("| level | AI2D ns | KPU ns | pipeline ns | fps_milli | FPS |")
print("|---|---:|---:|---:|---:|---:|")
for level, ai2d, kpu, total, fps in rows:
    print(f"| {level} | {ai2d} | {kpu} | {total} | {fps} | {fps / 1000:.3f} |")
print("[k230-perf-bench] steady state")
print("| level | serialized ns | serialized mFPS | overlapped ns | overlapped mFPS | bound |")
print("|---|---:|---:|---:|---:|---|")
for level, serialized, serialized_fps, overlapped, overlapped_fps, bound in steady_rows:
    print(
        f"| {level} | {serialized} | {serialized_fps} | "
        f"{overlapped} | {overlapped_fps} | {bound} |"
    )
print("[k230-perf-bench] aggregate stages")
print("| stage | jobs | balanced ns | accurate ns |")
print("|---|---:|---:|---:|")
for stage in ("ai2d", "kpu"):
    entry = aggregate[stage]
    print(
        f"| {stage} | {entry['jobs']} | "
        f"{entry['balanced_ns']} | {entry['accurate_ns']} |"
    )
record = {
    "bench": "rhetsim-k230-perf-bench",
    "schema": 2,
    "instance": instance,
    "label": pipeline["label"],
    "runs": int(repeat),
    "frames": pipeline["frames"],
    "pipeline_digest": pipeline["digest"],
    "jobs": {
        "ai2d": pipeline["stages"]["ai2d"]["jobs"],
        "kpu": pipeline["stages"]["kpu"]["jobs"],
        "per_frame": {
            "ai2d": pipeline["stages"]["ai2d"]["per_frame"]["jobs"],
            "kpu": pipeline["stages"]["kpu"]["per_frame"]["jobs"],
        },
    },
    "aggregate": aggregate,
    "pipeline": {
        level: {
            "ai2d_ns": ai2d,
            "kpu_ns": kpu,
            "duration_ns": total,
            "fps_milli": fps,
        }
        for level, ai2d, kpu, total, fps in rows
    },
    "steady_state": {
        level: {
            "serialized_ns": serialized,
            "serialized_fps_milli": serialized_fps,
            "overlapped_ns": overlapped,
            "overlapped_fps_milli": overlapped_fps,
            "bound": bound,
        }
        for level, serialized, serialized_fps, overlapped, overlapped_fps, bound in steady_rows
    },
}
Path(bench_root, "k230-perf-bench.json").write_text(
    json.dumps(record, indent=2, sort_keys=True) + "\n"
)
lines = [
    "# RhetSim K230 steady-state pipeline benchmark",
    "",
    f"- instance: `{instance}`",
    f"- runs: {repeat}",
    f"- frames: {pipeline['frames']}",
    f"- pipeline digest: `{pipeline['digest']}`",
    "",
    "## Per-frame latency (serialized)",
    "",
    "| level | AI2D ns | KPU ns | pipeline ns | fps_milli | FPS |",
    "|---|---:|---:|---:|---:|---:|",
]
for level, ai2d, kpu, total, fps in rows:
    lines.append(f"| {level} | {ai2d} | {kpu} | {total} | {fps} | {fps / 1000:.3f} |")
lines += [
    "",
    "## Steady state",
    "",
    "| level | serialized ns | serialized mFPS | overlapped ns | overlapped mFPS | bound |",
    "|---|---:|---:|---:|---:|---|",
]
for level, serialized, serialized_fps, overlapped, overlapped_fps, bound in steady_rows:
    lines.append(
        f"| {level} | {serialized} | {serialized_fps} | "
        f"{overlapped} | {overlapped_fps} | {bound} |"
    )
lines += [
    "",
    "## Aggregate stages",
    "",
    "| stage | jobs | balanced ns | accurate ns |",
    "|---|---:|---:|---:|",
]
for stage in ("ai2d", "kpu"):
    entry = aggregate[stage]
    lines.append(
        f"| {stage} | {entry['jobs']} | "
        f"{entry['balanced_ns']} | {entry['accurate_ns']} |"
    )
Path(bench_root, "k230-perf-bench.md").write_text("\n".join(lines) + "\n")
PY

log_msg "PASS canmv-k230 steady-state pipeline benchmark"
