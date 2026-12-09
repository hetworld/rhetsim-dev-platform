#!/usr/bin/env bash
# A3 closeout: Component Kit / Component API + conformance gate.
#
# Runs the code gates, the dependency rule, the component conformance suites
# and the external-author template, checks the descriptor/schema output, then
# rebuilds and boots the compatibility platforms (riscv-virt NPU smoke, K230
# K1, boot matrix). Every step is logged under <instance>/logs/a3-closeout/;
# the summary is a3-closeout.{json,md}.
#
# The source is fixed to the riscv-virt worktree (or RHETSIM_SRC) and is
# exported as RHETSIM_SRC for the instance builds, because the other instance
# worktrees predate the A1/A2/A3 code. RHETSIM_CONFORMANCE_DIR receives the
# per-component reports.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${A3_INSTANCE:-riscv-virt}"
K230_INSTANCE="${A3_K230_INSTANCE:-canmv-k230}"
NO_BUILD=0
ALLOW_PARTIAL=0
STEP_TIMEOUT="${A3_CLOSEOUT_STEP_TIMEOUT:-1800}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --k230-instance) K230_INSTANCE="$2"; shift 2 ;;
        --k230-instance=*) K230_INSTANCE="${1#*=}"; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --allow-partial) ALLOW_PARTIAL=1; shift ;;
        --step-timeout) STEP_TIMEOUT="$2"; shift 2 ;;
        --step-timeout=*) STEP_TIMEOUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--k230-instance NAME] [--no-build]"
            echo "          [--allow-partial] [--step-timeout SEC]"
            echo "  runs the A3 closeout matrix and writes"
            echo "  <instance>/logs/a3-closeout/a3-closeout.{json,md}"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
validate_instance_name "$K230_INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_dir "$(instance_workspace "$K230_INSTANCE")"

src="${RHETSIM_SRC:-$ROOT/workspace/instances/riscv-virt/src/rhetsim}"
require_dir "$src"
require_file "$src/Cargo.toml"
require_cmd cargo
require_cmd pkg-config
require_cmd python3
if ! command -v dtc >/dev/null 2>&1; then
    die "dtc is required to build the K230 firmware; add it to PATH"
fi
if ! pkg-config --exists slirp; then
    die "libslirp development files not found; export PKG_CONFIG_PATH (e.g. /tmp/libslirp-prefix/lib)"
fi

export RHETSIM_SRC="$src"
export RHETSIM_RISCV_SOC_FIRMWARE="${RHETSIM_RISCV_SOC_FIRMWARE:-$ROOT/software/hetero/firmware/hetero.bin}"
export CARGO_TARGET_DIR="${RHETSIM_A3_CARGO_TARGET:-$src/target}"
pin_ref="$(component_ref rhetsim)"

report_dir="$ws/logs/a3-closeout"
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
    if [ "$head" != "$2" ]; then
        echo "source HEAD $head does not match the rhetsim pin $2"
        exit 1
    fi
    dirty="$(git -C "$1" status --porcelain)"
    if [ -n "$dirty" ]; then
        echo "source worktree is dirty:"
        printf "%s\n" "$dirty"
        exit 1
    fi
' _ "$src" "$pin_ref"

run_step fmt cargo fmt --manifest-path "$src/Cargo.toml" --all -- --check
run_step template_fmt cargo fmt --manifest-path "$src/templates/component-timer/Cargo.toml" --all -- --check
run_step clippy cargo clippy --manifest-path "$src/Cargo.toml" \
    -p rhetsim-component -p rhetsim-component-macros -p rhetsim-component-test \
    -p rhetsim-io-uart -p rhetsim-intc-plic -p rhetsim-accel-npu \
    -p rhetsim-mem-dram -p rhetsim-manifest -p rhetsim-cli -p rhetsim-components \
    --all-targets --no-deps -- -D warnings
run_step template_clippy cargo clippy \
    --manifest-path "$src/templates/component-timer/Cargo.toml" \
    --all-targets -- -D warnings
run_step workspace_tests "$ROOT/run.sh" test sim --instance "$INSTANCE"
run_step dependency_rule "$src/scripts/check-component-deps.sh"
run_step conformance cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-tests --test components-io-uart-conformance \
    --test components-intc-plic-conformance --test components-accel-npu-conformance
run_step template_test cargo test \
    --manifest-path "$src/templates/component-timer/Cargo.toml"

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
    grep -q "\"kind\": \"rhetsim-io-uart\"" "$log" || { echo "UART descriptor missing"; exit 1; }
    grep -q "\"kind\": \"rhetsim-intc-plic\"" "$log" || { echo "PLIC descriptor missing"; exit 1; }
    grep -q "\"arrays\"" "$log" || { echo "PLIC register arrays missing"; exit 1; }
    grep -q "\"schema\"" "$log" || { echo "config schema missing"; exit 1; }
' _ "$report_dir"

run_step boot "$ROOT/run.sh" test boot "$INSTANCE"
run_step npu "$ROOT/run.sh" test npu "$INSTANCE"
run_step k230 "$ROOT/run.sh" test k230 "$K230_INSTANCE" --no-build
run_step boot_matrix "$ROOT/run.sh" test boot-matrix "$INSTANCE" --no-shell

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
    "api_and_schema": ["template_test", "list_units", "list_units_check"],
    "register_bank_and_handles": ["workspace_tests", "conformance"],
    "migration": ["conformance", "boot", "npu", "k230"],
    "conformance": ["conformance"],
    "external_author_trial": ["template_fmt", "template_clippy", "template_test"],
    "dependency_rule": ["dependency_rule"],
    "compatibility": [
        "build_riscv",
        "build_k230",
        "boot",
        "k230",
        "boot_matrix",
    ],
    "code_quality": [
        "status_check",
        "verify_lock",
        "source_pin",
        "fmt",
        "template_fmt",
        "clippy",
        "template_clippy",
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
    "closeout": "rhetsim-a3",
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

with open(f"{report_dir}/a3-closeout.json", "w") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

lines = [
    "# RhetSim A3 closeout",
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
    "## A3 exit criteria",
    "",
    "| Criterion | Evidence | Status |",
    "|---|---|---|",
    "| Component API façade, typed config derive and JSON schema | "
    f"`template_test`, `list_units` | {exit_criteria['api_and_schema']} |",
    "| RegisterBank/regs! and IrqOutput/DmaClient/Clock/Trace handles | "
    f"`workspace_tests`, `conformance` | {exit_criteria['register_bank_and_handles']} |",
    "| UART/PLIC/NPU migrated to CK | "
    f"`conformance`, `boot`, `npu`, `k230` | {exit_criteria['migration']} |",
    "| Conformance suites (realize/MMIO/IRQ/DMA/reset/fidelity/error/multi) | "
    f"`conformance` | {exit_criteria['conformance']} |",
    "| External author: one crate + one manifest, no core/CLI changes | "
    f"`template_*` | {exit_criteria['external_author_trial']} |",
    "| Components depend only on CK | "
    f"`dependency_rule` | {exit_criteria['dependency_rule']} |",
    "| Existing platforms boot through the compatibility path | "
    f"`build_*`, `boot`, `k230`, `boot_matrix` | {exit_criteria['compatibility']} |",
    "",
])
with open(f"{report_dir}/a3-closeout.md", "w") as handle:
    handle.write("\n".join(lines))
PY

require_file "$report_dir/a3-closeout.json"
require_file "$report_dir/a3-closeout.md"
log "A3 closeout report: $report_dir/a3-closeout.md"

result="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' \
    "$report_dir/a3-closeout.json")"
if [ "$result" = "passed" ]; then
    log "A3 closeout passed"
    exit 0
fi
if [ "$result" = "partial" ] && [ "$ALLOW_PARTIAL" -eq 1 ]; then
    warn "A3 closeout is partial (--allow-partial); see $report_dir"
    exit 0
fi
die "A3 closeout result: $result; see $report_dir"
