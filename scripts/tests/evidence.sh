#!/usr/bin/env bash
# P1 evidence gate: checker v1 + NPU N4 + DPU D4 benchmark reports.
#
# The pytest-style cargo tests write their own JSON/Markdown reports; this
# script collects them under <instance>/logs/p1-evidence/ and merges them into
# a single deterministic p1-evidence.{json,md} with the component commits, the
# gate status and a content digest.
#
# Default gates: checker_v1, npu_benchmark, dpu_benchmark.
#   --with-difftest   also run the frozen Spike difftest baseline
#   --full            also run the workspace test suite (`test sim`) and the
#                     Spike difftest baseline
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
FULL=0
WITH_DIFFTEST=0
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --full) FULL=1; shift ;;
        --with-difftest) WITH_DIFFTEST=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--with-difftest] [--full]"
            echo "  runs checker v1 + NPU + DPU benchmarks and writes"
            echo "  <instance>/logs/p1-evidence/p1-evidence.{json,md}"
            echo "  --with-difftest  include the Spike difftest baseline"
            echo "  --full           also run the workspace test suite"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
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
require_cmd cargo
require_cmd python3

report_dir="$ws/logs/p1-evidence"
rm -rf "$report_dir"
mkdir -p "$report_dir/npu" "$report_dir/dpu" "$report_dir/checker"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$SHARED_DIR/cargo-target}"

rhetsim_commit="$(git -C "$src" rev-parse HEAD 2>/dev/null || true)"
platform_commit="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"

failed=0
declare -A gate_status
run_gate() {
    local name="$1"
    shift
    log "gate $name: $*"
    if "$@"; then
        gate_status["$name"]="passed"
    else
        gate_status["$name"]="failed"
        failed=1
    fi
}

run_gate checker_v1 \
    env RHETSIM_CHECKER_BENCH_DIR="$report_dir/checker" \
    cargo test --manifest-path "$src/Cargo.toml" \
        -p rhetsim-tests --test runtime-checker_v1 -- --nocapture
run_gate npu_benchmark \
    env RHETSIM_NPU_BENCH_DIR="$report_dir/npu" \
    cargo test --manifest-path "$src/Cargo.toml" \
        -p rhetsim-tests --test runtime-npu_benchmark -- --nocapture
run_gate dpu_benchmark \
    env RHETSIM_DPU_BENCH_DIR="$report_dir/dpu" \
    cargo test --manifest-path "$src/Cargo.toml" \
        -p rhetsim-tests --test runtime-dpu_benchmark -- --nocapture

if [ "$WITH_DIFFTEST" -eq 1 ] || [ "$FULL" -eq 1 ]; then
    run_gate spike_difftest "$ROOT/run.sh" test difftest "$INSTANCE"
fi
if [ "$FULL" -eq 1 ]; then
    run_gate workspace_tests "$ROOT/run.sh" test sim
fi

require_file "$report_dir/npu/npu-benchmark.json"
require_file "$report_dir/dpu/dpu-benchmark.json"
require_file "$report_dir/checker/checker-v1.json"

gates_json="$(
    for name in "${!gate_status[@]}"; do
        printf '%s\t%s\n' "$name" "${gate_status[$name]}"
    done | python3 -c '
import json, sys
print(json.dumps({k: v for k, v in (line.rstrip("\n").split("\t") for line in sys.stdin)}, sort_keys=True))
'
)"

python3 - "$report_dir" "$INSTANCE" "$rhetsim_commit" "$platform_commit" "$gates_json" <<'PY'
import json
import sys

report_dir, instance, rhetsim_commit, platform_commit, gates_json = sys.argv[1:6]
gates = json.loads(gates_json)
npu = json.load(open(f"{report_dir}/npu/npu-benchmark.json"))
dpu = json.load(open(f"{report_dir}/dpu/dpu-benchmark.json"))
checker = json.load(open(f"{report_dir}/checker/checker-v1.json"))

payload = {
    "evidence": "rhetsim-p1",
    "schema": 1,
    "instance": instance,
    "rhetsim_commit": rhetsim_commit,
    "platform_commit": platform_commit,
    "gates": gates,
    "assumptions": {
        "npu": npu.get("assumptions", []),
        "dpu": dpu.get("assumptions", []),
        "checker": [
            "warn mode records and continues; fail mode records and rejects",
            "every listed rule is exercised at least once",
        ],
    },
    "checker": checker,
    "npu_benchmark": npu,
    "dpu_benchmark": dpu,
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"

with open(f"{report_dir}/p1-evidence.json", "w") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

lines = []
lines.append("# RhetSim P1 evidence")
lines.append("")
lines.append(f"- instance: `{instance}`")
lines.append(f"- rhetsim: `{rhetsim_commit}`")
lines.append(f"- platform: `{platform_commit}`")
lines.append(f"- digest: `{payload['digest']}`")
lines.append("")
lines.append("## Gates")
lines.append("")
lines.append("| Gate | Status |")
lines.append("|---|---|")
for name in sorted(gates):
    lines.append(f"| `{name}` | {gates[name]} |")
lines.append("")
lines.append("## Checker v1")
lines.append("")
summary = checker.get("summary", {})
lines.append(f"- cases: {summary.get('cases', 0)}")
lines.append(f"- recorded violations: {summary.get('recorded', 0)}")
lines.append("")
lines.append("| Rule | Count |")
lines.append("|---|---:|")
for entry in summary.get("by_rule", []):
    lines.append(f"| `{entry['rule']}` | {entry['count']} |")
lines.append("")
lines.append("## NPU N4 (balanced/accurate rows)")
lines.append("")
lines.append("| Case | Level | Duration (ns) | GOPS | Checksum |")
lines.append("|---|---|---:|---:|---:|")
for case in npu.get("cases", []):
    if case.get("level") in ("balanced", "accurate"):
        lines.append(
            f"| {case['case']} | {case['level']} | {case['duration_ns']} | "
            f"{case['modeled_gops']:.3f} | {case['checksum']} |"
        )
lines.append("")
lines.append("## DPU D4 (balanced, depth 1/64)")
lines.append("")
lines.append("| Frame | Depth | Duration (ns) | Bandwidth (Gbps) | Frame latency (ns) |")
lines.append("|---:|---:|---:|---:|---:|")
for case in dpu.get("cases", []):
    if case.get("level") == "balanced" and case.get("queue_depth") in (1, 64):
        lines.append(
            f"| {case['frame_bytes']} | {case['queue_depth']} | {case['duration_ns']} | "
            f"{case['bandwidth_bps'] / 1e9:.3f} | {case['frame_latency_ns']} |"
        )
lines.append("")
isolation = dpu.get("isolation", {})
lines.append("## DPU isolation/FLR")
lines.append("")
lines.append(f"- cross-VF DMA rejected: {isolation.get('cross_vf_rejected')}")
lines.append(f"- VF0 FLR status: {isolation.get('vf0_status_before_flr')} -> {isolation.get('vf0_status_after_flr')}")
lines.append(f"- VF1 status after VF0 FLR: {isolation.get('vf1_status_after_flr')}")
lines.append(f"- VF1 DMA after VF0 FLR: {isolation.get('vf1_dma_after_flr')}")
lines.append(f"- checker violations: {isolation.get('expected_violations')} expected, {isolation.get('unexplained_violations')} unexplained")
lines.append("")
lines.append("## Assumptions")
lines.append("")
for source in ("npu", "dpu"):
    for assumption in payload["assumptions"][source]:
        lines.append(f"- {source}: {assumption}")
for assumption in payload["assumptions"]["checker"]:
    lines.append(f"- checker: {assumption}")
lines.append("")

with open(f"{report_dir}/p1-evidence.md", "w") as handle:
    handle.write("\n".join(lines))
PY

require_file "$report_dir/p1-evidence.json"
require_file "$report_dir/p1-evidence.md"
log "P1 evidence report: $report_dir/p1-evidence.md"
if [ "$failed" -ne 0 ]; then
    die "one or more P1 evidence gates failed"
fi
