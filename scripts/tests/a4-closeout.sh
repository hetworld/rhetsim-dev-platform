#!/usr/bin/env bash
# A4 closeout: ModelDesc / model family + timing/metrics gate.
#
# Runs the code gates, the component conformance suites (including the
# cross-model cases), the model listings and fidelity-alias checks, then
# rebuilds and boots the compatibility platforms and the K230 functional /
# performance model matrix. Every step is logged under
# <instance>/logs/a4-closeout/; the summary is a4-closeout.{json,md}.
#
# The source is fixed to the riscv-virt worktree (or RHETSIM_SRC) and exported
# for the instance builds. RHETSIM_CONFORMANCE_DIR receives the per-component
# reports.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${A4_INSTANCE:-riscv-virt}"
K230_INSTANCE="${A4_K230_INSTANCE:-canmv-k230}"
NO_BUILD=0
ALLOW_PARTIAL=0
SOURCE_REF=""
STEP_TIMEOUT="${A4_CLOSEOUT_STEP_TIMEOUT:-2400}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --k230-instance) K230_INSTANCE="$2"; shift 2 ;;
        --k230-instance=*) K230_INSTANCE="${1#*=}"; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --allow-partial) ALLOW_PARTIAL=1; shift ;;
        --source-ref) SOURCE_REF="$2"; shift 2 ;;
        --source-ref=*) SOURCE_REF="${1#*=}"; shift ;;
        --step-timeout) STEP_TIMEOUT="$2"; shift 2 ;;
        --step-timeout=*) STEP_TIMEOUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--k230-instance NAME] [--no-build]"
            echo "          [--allow-partial] [--source-ref REF] [--step-timeout SEC]"
            echo "  runs the A4 closeout matrix and writes"
            echo "  <instance>/logs/a4-closeout/a4-closeout.{json,md}"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
validate_instance_name "$K230_INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
k230_ws="$(instance_workspace "$K230_INSTANCE")"
require_dir "$ws"
require_dir "$k230_ws"

src="${RHETSIM_SRC:-$ROOT/workspace/instances/riscv-virt/src/rhetsim}"
require_dir "$src"
require_file "$src/Cargo.toml"
require_cmd cargo
require_cmd pkg-config
require_cmd python3
if ! command -v dtc >/dev/null 2>&1; then
    DTC_BIN="$(find "$SHARED_DIR/build/linux" -path '*/build/scripts/dtc/dtc' \
        -type f 2>/dev/null | head -n1 || true)"
    if [ -n "$DTC_BIN" ]; then
        export PATH="$(dirname "$DTC_BIN"):$PATH"
    fi
fi
if ! command -v dtc >/dev/null 2>&1; then
    die "dtc is required to build the K230 firmware; add it to PATH"
fi
if ! pkg-config --exists slirp; then
    die "libslirp development files not found; export PKG_CONFIG_PATH (e.g. /tmp/libslirp-prefix/lib)"
fi

export RHETSIM_SRC="$src"
export RHETSIM_RISCV_SOC_FIRMWARE="${RHETSIM_RISCV_SOC_FIRMWARE:-$ROOT/software/hetero/firmware/hetero.bin}"
export CARGO_TARGET_DIR="${RHETSIM_A4_CARGO_TARGET:-$src/target}"
pin_ref="$(component_ref rhetsim)"
expected_ref="${SOURCE_REF:-$pin_ref}"

report_dir="$ws/logs/a4-closeout"
rm -rf "$report_dir"
mkdir -p "$report_dir"
export RHETSIM_CONFORMANCE_DIR="$report_dir/conformance"
steps_file="$report_dir/steps.tsv"
: > "$steps_file"

rhetsim_commit="$(git -C "$src" rev-parse HEAD 2>/dev/null || true)"
platform_commit="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
platform_dirty="$(git -C "$ROOT" status --porcelain 2>/dev/null | wc -l)"

failed=0
partial=0
run_step() {
    local name="$1"
    shift
    log "closeout $name: $*"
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
    log "closeout $name: $status (${seconds}s, log $report_dir/$name.log)"
}

record_skipped() {
    local name="$1" reason="${2:-}"
    log "closeout $name: skipped${reason:+ ($reason)}"
    printf '%s\tskipped\t0\n' "$name" >> "$steps_file"
    partial=1
}

run_step status_check "$ROOT/run.sh" status check
run_step verify_lock "$ROOT/run.sh" verify-lock
run_step source_pin bash -c '
    head="$(git -C "$1" rev-parse HEAD)"
    expected="$(git -C "$1" rev-parse "$2")"
    if [ "$head" != "$expected" ]; then
        echo "source HEAD $head does not match the expected ref $2 ($expected)"
        exit 1
    fi
    dirty="$(git -C "$1" status --porcelain)"
    if [ -n "$dirty" ]; then
        echo "source worktree is dirty:"
        printf "%s\n" "$dirty"
        exit 1
    fi
' _ "$src" "$expected_ref"

run_step fmt cargo fmt --manifest-path "$src/Cargo.toml" --all -- --check
run_step clippy cargo clippy --manifest-path "$src/Cargo.toml" \
    -p rhetsim-core -p rhetsim-component -p rhetsim-component-test \
    -p rhetsim-accel-kpu -p rhetsim-accel-ai2d -p rhetsim-perf-kpu -p rhetsim-perf-ai2d \
    -p rhetsim-accel-npu -p rhetsim-accel-gpgpu -p rhetsim-mem-dram \
    -p rhetsim-manifest -p rhetsim-cli -p rhetsim-components \
    --all-targets --no-deps -- -D warnings
run_step workspace_tests "$ROOT/run.sh" test sim --instance "$INSTANCE"
run_step dependency_rule "$src/scripts/check-component-deps.sh"
run_step conformance cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-tests --test components-io-uart-conformance \
    --test components-intc-plic-conformance --test components-accel-npu-conformance \
    --test components-perf-kpu-conformance --test components-perf-ai2d-conformance

if [ "$NO_BUILD" -eq 1 ]; then
    record_skipped build_riscv "--no-build"
    record_skipped build_k230 "--no-build"
else
    run_step build_riscv "$ROOT/run.sh" build "$INSTANCE"
    run_step build_k230 "$ROOT/run.sh" build "$K230_INSTANCE"
fi

run_step list_units "$ws/bin/rhetsim-cli" --list-units --json --schema
run_step list_units_check bash -c '
    log="$1/list_units.log"
    grep -q "\"kind\": \"rhetsim-accel-kpu\"" "$log" || { echo "KPU descriptor missing"; exit 1; }
    grep -q "\"kind\": \"rhetsim-accel-ai2d\"" "$log" || { echo "AI2D descriptor missing"; exit 1; }
    grep -q "\"kind\": \"rhetsim-accel-gpgpu\"" "$log" || { echo "GPGPU descriptor missing"; exit 1; }
    grep -q "performance-analytical" "$log" || { echo "KPU model names missing"; exit 1; }
    grep -q "\"guarantees\"" "$log" || { echo "model guarantees missing"; exit 1; }
    grep -q "\"deferred_completion\"" "$log" || { echo "deferred completion flag missing"; exit 1; }
    grep -q "\"metrics\"" "$log" || { echo "metric contract missing"; exit 1; }
    grep -q "\"invariant\": true" "$log" || { echo "invariant metric missing"; exit 1; }
' _ "$report_dir"
run_step print_models "$ws/bin/rhetsim-cli" --print-models --json
run_step print_models_check bash -c '
    log="$1/print_models.log"
    grep -q "performance-analytical" "$log" || { echo "KPU analytical model missing"; exit 1; }
    grep -q "deferred_completion" "$log" || { echo "guarantees missing"; exit 1; }
    grep -q "kpu_steps" "$log" || { echo "KPU metric missing"; exit 1; }
    grep -q "output_pixels" "$log" || { echo "AI2D metric missing"; exit 1; }
' _ "$report_dir"
run_step fidelity_alias bash -c '
    bin="$1"
    tmp="$(mktemp -d)"
    cat > "$tmp/legacy.toml" <<EOF
name = "legacy"
[[units]]
id = "kpu0"
kind = "rhetsim-accel-kpu"
[units.config]
model = "performance"
EOF
    out="$("$bin" "$tmp/legacy.toml" --print-expanded 2>"$tmp/err")"
    printf "%s\n" "$out"
    cat "$tmp/err"
    grep -q "fidelity = \"balanced\"" <<<"$out" || { echo "legacy model did not map to balanced"; exit 1; }
    grep -q "deprecated" "$tmp/err" || { echo "deprecation warning missing"; exit 1; }
    rm -rf "$tmp"
' _ "$ws/bin/rhetsim-cli"
run_step fidelity_for bash -c '
    bin="$1"
    tmp="$(mktemp -d)"
    cat > "$tmp/fidelity.toml" <<EOF
name = "fidelity"
[[units]]
id = "kpu0"
kind = "rhetsim-accel-kpu"
fidelity = "functional"
[[units]]
id = "ai2d0"
kind = "rhetsim-accel-ai2d"
fidelity = "functional"
EOF
    out="$("$bin" "$tmp/fidelity.toml" --print-expanded \
        --fidelity-for rhetsim-accel-kpu=approximate 2>/dev/null)"
    printf "%s\n" "$out"
    grep -q "fidelity = \"approximate\"" <<<"$out" || { echo "per-kind override missing"; exit 1; }
    rm -rf "$tmp"
' _ "$ws/bin/rhetsim-cli"

run_step boot "$ROOT/run.sh" test boot "$INSTANCE"
run_step npu "$ROOT/run.sh" test npu "$INSTANCE"
run_step k230 "$ROOT/run.sh" test k230 "$K230_INSTANCE" --no-build
run_step boot_matrix "$ROOT/run.sh" test boot-matrix "$INSTANCE" --no-shell
run_step k230_perf_device "$ROOT/run.sh" test k230-perf-device "$K230_INSTANCE" --no-build
run_step k230_ai_functional "$ROOT/run.sh" test k230-ai "$K230_INSTANCE" --no-build
run_step k230_ai_perf "$ROOT/run.sh" test k230-ai "$K230_INSTANCE" --no-build \
    --kpu-fidelity loose --ai2d-fidelity loose --no-compare \
    --reference-summary "$k230_ws/logs/k230-ai/k230-kpu-functional.txt" \
    --ai2d-reference-summary "$k230_ws/logs/k230-ai/k230-ai2d-functional.txt"
run_step k230_alias bash -c '
    ws="$1" root="$2" instance="$3"
    "$root/run.sh" start "$instance" --batch --steps 300000000 \
        --k230-kpu-model performance >/dev/null 2>&1
    log="$ws/logs/latest/sim.log"
    grep -q "WARN fidelity: unit .*deprecated --k230-" "$log" || {
        echo "deprecated alias warning missing"; exit 1;
    }
    grep -q "KPU     @ .*model=performance" "$log" || {
        echo "performance KPU was not selected"; exit 1;
    }
' _ "$k230_ws" "$ROOT" "$K230_INSTANCE"

python3 - "$report_dir" "$INSTANCE" "$rhetsim_commit" "$platform_commit" \
    "$platform_dirty" "$failed" "$partial" <<'PY'
import json
import sys

(report_dir, instance, rhetsim_commit, platform_commit, platform_dirty,
 failed, partial) = sys.argv[1:8]
steps = []
with open(f"{report_dir}/steps.tsv") as handle:
    for line in handle:
        name, status, seconds = line.rstrip("\n").split("\t")
        steps.append({"name": name, "status": status, "seconds": int(seconds)})
by_name = {step["name"]: step["status"] for step in steps}

criteria = {
    "model_family_api": ["list_units", "list_units_check", "print_models", "print_models_check"],
    "fidelity_unification": ["fidelity_alias", "fidelity_for", "k230_alias"],
    "timing_framework": ["k230_perf_device", "k230_ai_perf"],
    "metrics_cross_validation": ["conformance", "k230_ai_perf"],
    "compatibility": [
        "build_riscv",
        "build_k230",
        "boot",
        "npu",
        "k230",
        "boot_matrix",
    ],
    "code_quality": [
        "status_check",
        "verify_lock",
        "source_pin",
        "fmt",
        "clippy",
    ],
}


def criterion_status(names):
    statuses = [by_name.get(name) for name in names]
    if any(status in (None, "failed") for status in statuses):
        return "failed"
    if any(status != "passed" for status in statuses):
        return "partial"
    return "passed"


exit_criteria = {name: criterion_status(names) for name, names in criteria.items()}
if int(failed) != 0:
    result = "failed"
elif int(partial) != 0 or any(status == "partial" for status in exit_criteria.values()):
    result = "partial"
else:
    result = "passed"
payload = {
    "closeout": "rhetsim-a4",
    "schema": 1,
    "instance": instance,
    "rhetsim_commit": rhetsim_commit,
    "platform_commit": platform_commit,
    "platform_dirty": int(platform_dirty),
    "result": result,
    "steps": steps,
    "exit_criteria": exit_criteria,
    "conformance_dir": f"{report_dir}/conformance",
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"

with open(f"{report_dir}/a4-closeout.json", "w") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

lines = [
    "# RhetSim A4 closeout",
    "",
    f"- instance: `{instance}`",
    f"- rhetsim: `{rhetsim_commit}`",
    f"- platform: `{platform_commit}`",
    f"- platform dirty files: {platform_dirty}",
    f"- result: **{result}**",
    f"- digest: `{payload['digest']}`",
    f"- conformance reports: `{report_dir}/conformance/`",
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
    "## A4 exit criteria",
    "",
    "| Criterion | Evidence | Status |",
    "|---|---|---|",
    "| ModelDesc/guarantees/metrics and per-fidelity factories | "
    f"`list_units*`, `print_models*` | {exit_criteria['model_family_api']} |",
    "| One fidelity selector; deprecated aliases still work | "
    f"`fidelity_alias`, `fidelity_for`, `k230_alias` | {exit_criteria['fidelity_unification']} |",
    "| Framework timing drives the K230 performance models | "
    f"`k230_perf_device`, `k230_ai_perf` | {exit_criteria['timing_framework']} |",
    "| Invariant metrics match across models; latency is modeled | "
    f"`conformance`, `k230_ai_perf` | {exit_criteria['metrics_cross_validation']} |",
    "| Existing platforms boot through the compatibility path | "
    f"`build_*`, `boot`, `npu`, `k230`, `boot_matrix` | {exit_criteria['compatibility']} |",
    "",
])
with open(f"{report_dir}/a4-closeout.md", "w") as handle:
    handle.write("\n".join(lines))
PY

require_file "$report_dir/a4-closeout.json"
require_file "$report_dir/a4-closeout.md"
log "A4 closeout report: $report_dir/a4-closeout.md"

result="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' \
    "$report_dir/a4-closeout.json")"
if [ "$result" = "passed" ]; then
    log "A4 closeout passed"
    exit 0
fi
if [ "$result" = "partial" ] && [ "$ALLOW_PARTIAL" -eq 1 ]; then
    warn "A4 closeout is partial (--allow-partial); see $report_dir"
    exit 0
fi
die "A4 closeout result: $result; see $report_dir"
