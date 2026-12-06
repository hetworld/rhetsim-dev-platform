#!/usr/bin/env bash
# K4 closeout gate for canmv-k230.
#
# Runs the RVV unit/clippy/fmt gates for the changed crates, builds the
# instance, then runs the platform acceptance and performance-report tests.
# The official
# RT-Smart and AI tests also run with RHETSIM_RVV_CENSUS pointed into the
# report directory, so the same boot produces the encoding census; the gate
# compares it against the frozen K4 baselines (AI 21 HIT/0 TRAP, official
# 17 HIT/0 TRAP plus their SHA-256) and fails on any drift.
#
# Every step is logged under <instance>/logs/k230-k4/ and the summary is
# written to k230-k4.{json,md}; the script exits non-zero if any step or
# census check failed.
#
# Environment: export PKG_CONFIG_PATH (libslirp) before running.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
STEP_TIMEOUT="${K230_K4_STEP_TIMEOUT:-1800}"
AI_CENSUS_SHA="04aec37ce0ea9c0febb6c5f493952c6f7bcc69adb5b0f92d3ceb2911ff81ae38"
# v3 harness (--frames): the same 21 encoding classes execute, but every
# first-sighting PC shifts with the larger harness image; verified against a
# v2 replay (21 identical class keys, 0 traps).
AI_CENSUS_HIT=21
AI_CENSUS_TRAP=0
OFFICIAL_CENSUS_SHA="989392f3c0915d28535cb031b7abae8aa229d4f463a2be17314f18d06d135a70"
OFFICIAL_CENSUS_HIT=17
OFFICIAL_CENSUS_TRAP=0

usage() {
    cat <<EOF
usage: $0 [--instance NAME] [--no-build] [--step-timeout SEC]

Runs the K4 closeout matrix for canmv-k230 and writes
<instance>/logs/k230-k4/k230-k4.{json,md}.

  --no-build       reuse the existing instance build (skip ./run.sh build)
  --step-timeout   per-step timeout in seconds (default: $STEP_TIMEOUT)
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --step-timeout) STEP_TIMEOUT="$2"; shift 2 ;;
        --step-timeout=*) STEP_TIMEOUT="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
if [ -e "$ws/src/rhetsim/.git" ]; then
    src="$ws/src/rhetsim"
else
    src="${RHETSIM_SRC:-$REPOS_DIR/rhetsim}"
fi
require_dir "$src"
require_file "$src/Cargo.toml"

export CARGO_TARGET_DIR="${RHETSIM_K4_CARGO_TARGET:-$SHARED_DIR/cargo-target-k230-k4}"
mkdir -p "$CARGO_TARGET_DIR"

report_dir="$ws/logs/k230-k4"
rm -rf "$report_dir"
mkdir -p "$report_dir"
steps_file="$report_dir/steps.tsv"
: > "$steps_file"

rhetsim_commit="$(git -C "$src" rev-parse HEAD 2>/dev/null || true)"
platform_commit="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"

failed=0
run_step() {
    local name="$1"
    shift
    log "k230-k4 $name: $*"
    local start
    start="$(date +%s)"
    set +e
    timeout "$STEP_TIMEOUT" "$@" > "$report_dir/$name.log" 2>&1
    local rc=$?
    set -e
    local seconds=$(( $(date +%s) - start ))
    local status="passed"
    if [ "$rc" -ne 0 ]; then
        status="failed"
        failed=1
    fi
    printf '%s\t%s\t%s\n' "$name" "$status" "$seconds" >> "$steps_file"
    log "k230-k4 $name: $status (${seconds}s, log $report_dir/$name.log)"
}

# Code gates first: they are fast and fail before the long boots.
run_step verify_lock "$ROOT/run.sh" verify-lock
run_step fmt cargo fmt --manifest-path "$src/Cargo.toml" --all -- --check
run_step clippy env CARGO_TARGET_DIR="$CARGO_TARGET_DIR" \
    cargo clippy --manifest-path "$src/Cargo.toml" \
    -p rhetsim-cpu-riscv -p rhetsim-tcg -p rhetsim-misc-k230 -p rhetsim-io-mailbox \
    -p rhetsim-io-k230-media -p rhetsim-accel-kpu -p rhetsim-perf-kpu \
    -p rhetsim-accel-ai2d -p rhetsim-perf-ai2d \
    --all-targets --no-deps -- -D warnings
run_step unit_tests env CARGO_TARGET_DIR="$CARGO_TARGET_DIR" \
    cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-cpu-riscv -p rhetsim-tcg -p rhetsim-misc-k230 -p rhetsim-io-mailbox \
    -p rhetsim-io-k230-media -p rhetsim-accel-kpu -p rhetsim-perf-kpu \
    -p rhetsim-accel-ai2d -p rhetsim-perf-ai2d

if [ "$BUILD" -eq 1 ]; then
    # build-simulator.sh probes pkg-config before its cache lookup, so the
    # env var is required even for a cached build. Fail early with a clear
    # message instead of a zero-second build step.
    if ! pkg-config --exists slirp 2>/dev/null; then
        die "libslirp pkg-config not found; export PKG_CONFIG_PATH (see scripts/build-simulator.sh)"
    fi
    run_step build "$ROOT/run.sh" build "$INSTANCE"
else
    require_file "$ws/bin/rhetsim-cli"
fi

run_step k230 "$ROOT/run.sh" test k230 --instance "$INSTANCE" --no-build
run_step k230_rtos "$ROOT/run.sh" test k230-rtos --instance "$INSTANCE" --no-build
run_step k230_official_rt env \
    RHETSIM_RVV_CENSUS="$report_dir/census-official-rt.txt" \
    "$ROOT/run.sh" test k230-official-rt --instance "$INSTANCE" --no-build
run_step k230_ai env \
    RHETSIM_RVV_CENSUS="$report_dir/census-ai.txt" \
    "$ROOT/run.sh" test k230-ai --instance "$INSTANCE" --no-build
run_step k230_ai_perf "$ROOT/run.sh" test k230-ai --instance "$INSTANCE" --no-build \
    --kpu-model performance --ai2d-model performance --no-compare --frames 3 \
    --reference-summary "$ws/logs/k230-ai/k230-kpu-functional.txt" \
    --ai2d-reference-summary "$ws/logs/k230-ai/k230-ai2d-functional.txt" \
    --ai2d-jobs 15 \
    --pipeline-perf-report-dir "$ws/logs/k230-ai/pipeline" \
    --pipeline-perf-label pipeline-full
run_step k230_perf python3 "$ROOT/scripts/tests/k230-perf-check.py" \
    "$ws/logs/k230-ai/perf/k230-perf.json"
run_step k230_ai2d_perf python3 "$ROOT/scripts/tests/k230-ai2d-perf-check.py" \
    --expect-jobs 45 "$ws/logs/k230-ai/perf/k230-ai2d-perf.json"
run_step k230_pipeline_perf python3 "$ROOT/scripts/tests/k230-pipeline-perf-check.py" \
    --ai2d-report "$ws/logs/k230-ai/perf/k230-ai2d-perf.json" \
    --kpu-report "$ws/logs/k230-ai/perf/k230-perf.json" \
    --expect-frames 3 \
    --expect-ai2d-jobs 45 --expect-kpu-jobs 93 \
    --expect-ai2d-jobs-per-frame 15 --expect-kpu-jobs-per-frame 31 \
    "$ws/logs/k230-ai/pipeline/k230-pipeline-perf.json"
run_step k230_media "$ROOT/run.sh" test k230-media --instance "$INSTANCE" --no-build
run_step k230_perf_device "$ROOT/run.sh" test k230-perf-device \
    --instance "$INSTANCE" --no-build \
    --reference "$ws/logs/k230-media/k230-kpu.txt"

set +e
python3 - "$report_dir" "$INSTANCE" "$rhetsim_commit" "$platform_commit" "$failed" \
    "$AI_CENSUS_SHA" "$AI_CENSUS_HIT" "$AI_CENSUS_TRAP" \
    "$OFFICIAL_CENSUS_SHA" "$OFFICIAL_CENSUS_HIT" "$OFFICIAL_CENSUS_TRAP" <<'PY'
import hashlib
import json
import os
import sys

(
    report_dir,
    instance,
    rhetsim_commit,
    platform_commit,
    failed,
    ai_sha,
    ai_hit,
    ai_trap,
    official_sha,
    official_hit,
    official_trap,
) = sys.argv[1:12]

steps = []
with open(f"{report_dir}/steps.tsv") as handle:
    for line in handle:
        name, status, seconds = line.rstrip("\n").split("\t")
        steps.append({"name": name, "status": status, "seconds": int(seconds)})


def census_info(filename, expected_sha, expected_hit, expected_trap):
    expected_hit = int(expected_hit)
    expected_trap = int(expected_trap)
    path = f"{report_dir}/{filename}"
    if not os.path.exists(path):
        return {
            "path": path,
            "present": False,
            "expected_sha256": expected_sha,
            "expected_hit": expected_hit,
            "expected_trap": expected_trap,
            "matches": False,
        }
    data = open(path, "rb").read()
    lines = data.decode("utf-8", "replace").splitlines()
    hit = sum(1 for line in lines if line.startswith("HIT "))
    trap = sum(1 for line in lines if line.startswith("TRAP "))
    sha = hashlib.sha256(data).hexdigest()
    matches = sha == expected_sha and hit == expected_hit and trap == expected_trap
    return {
        "path": path,
        "present": True,
        "sha256": sha,
        "hit": hit,
        "trap": trap,
        "expected_sha256": expected_sha,
        "expected_hit": expected_hit,
        "expected_trap": expected_trap,
        "matches": matches,
    }


census = {
    "ai": census_info("census-ai.txt", ai_sha, ai_hit, ai_trap),
    "official_rt": census_info("census-official-rt.txt", official_sha, official_hit, official_trap),
}
census_ok = all(entry["matches"] for entry in census.values())
if not census_ok:
    failed = "1"

payload = {
    "closeout": "rhetsim-k230-k4",
    "schema": 1,
    "instance": instance,
    "rhetsim_commit": rhetsim_commit,
    "platform_commit": platform_commit,
    "result": "failed" if failed != "0" else "passed",
    "steps": steps,
    "census": census,
    "exit_criteria": {
        "per_cpu_profile_and_dtb": "k230 + k230_rtos",
        "legal_rvv_encodings_no_traps": "unit_tests + census baselines",
        "official_rt_smart_unmodified": "k230_official_rt",
        "ai_inference_matches_golden": "k230_ai",
        "media_chain_reaches_model_loop": "k230_media",
        "performance_device_cross_model": "k230_perf_device",
        "l1_performance_model": "k230_perf",
        "ai2d_l1_performance_model": "k230_ai2d_perf",
        "steady_state_pipeline_performance_model": "k230_pipeline_perf",
    },
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"

with open(f"{report_dir}/k230-k4.json", "w") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

lines = [
    "# RhetSim K4 closeout (canmv-k230)",
    "",
    f"- instance: `{instance}`",
    f"- rhetsim: `{rhetsim_commit}`",
    f"- platform: `{platform_commit}`",
    f"- result: **{payload['result']}**",
    f"- digest: `{payload['digest']}`",
    "",
    "## Validation matrix",
    "",
    "| Step | Status | Seconds | Log |",
    "|---|---|---:|---|",
]
for step in steps:
    lines.append(
        f"| `{step['name']}` | {step['status']} | {step['seconds']} | "
        f"`{report_dir}/{step['name']}.log` |"
    )

lines.extend([
    "",
    "## RVV census baseline",
    "",
    "| Workload | HIT | TRAP | SHA-256 | Expected | Match |",
    "|---|---:|---:|---|---|---|",
])
for name, entry in census.items():
    if entry["present"]:
        lines.append(
            f"| `{name}` | {entry['hit']} | {entry['trap']} | `{entry['sha256']}` | "
            f"{entry['expected_hit']}/{entry['expected_trap']} `{entry['expected_sha256']}` | "
            f"{'yes' if entry['matches'] else 'NO'} |"
        )
    else:
        lines.append(
            f"| `{name}` | - | - | missing | "
            f"{entry['expected_hit']}/{entry['expected_trap']} | NO |"
        )

lines.extend([
    "",
    "## K4 exit criteria",
    "",
    "| Criterion | Evidence |",
    "|---|---|",
    "| per-CPU profile and DTB consistency | `k230` + `k230_rtos` |",
    "| legal RVV 1.0 encodings modelled, no census traps | `unit_tests` + census baselines |",
    "| official RT-Smart/demo runs unmodified | `k230_official_rt` |",
    "| AI inference matches the golden reference | `k230_ai` |",
    "| sensor -> ISP/VICAP -> VSE -> model media chain | `k230_media` |",
    "| pure-performance KPU device cross-model check | `k230_perf_device` |",
    "| K230 KPU L1 performance report and digest | `k230_perf` |",
    "| K230 AI2D L1 performance report and cross-model check | `k230_ai2d_perf` |",
    "| K230 multi-frame steady-state pipeline performance report | `k230_pipeline_perf` |",
    "",
])
with open(f"{report_dir}/k230-k4.md", "w") as handle:
    handle.write("\n".join(lines))

sys.exit(0 if census_ok else 2)
PY
census_rc=$?
set -e
if [ "$census_rc" -ne 0 ]; then
    failed=1
    log "k230-k4 census: baseline mismatch or missing census file"
fi

require_file "$report_dir/k230-k4.json"
require_file "$report_dir/k230-k4.md"
log "K4 closeout report: $report_dir/k230-k4.md"
if [ "$failed" -ne 0 ]; then
    die "one or more K4 closeout steps failed; see $report_dir"
fi
log "K4 closeout: PASS"
