#!/usr/bin/env bash
# A5 closeout: heterogeneous cross-cutting capability gate.
#
# Runs the code gates, the A5 crate tests, the reference-topology preflight,
# the SCP-first boot sequence, and the compatibility regressions, then writes
# <instance>/logs/a5-closeout/a5-closeout.{json,md}.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${A5_INSTANCE:-riscv-virt}"
K230_INSTANCE="${A5_K230_INSTANCE:-canmv-k230}"
DC1_INSTANCE="${A5_DC1_INSTANCE:-x86-kvm-dpu}"
NO_BUILD=0
ALLOW_PARTIAL=0
SOURCE_REF=""
STEP_TIMEOUT="${A5_CLOSEOUT_STEP_TIMEOUT:-2400}"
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
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
validate_instance_name "$K230_INSTANCE"
validate_instance_name "$DC1_INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
k230_ws="$(instance_workspace "$K230_INSTANCE")"
dc1_ws="$(instance_workspace "$DC1_INSTANCE")"
require_dir "$ws"
require_dir "$k230_ws"
require_dir "$dc1_ws"

src="${RHETSIM_SRC:-$ROOT/workspace/instances/riscv-virt/src/rhetsim}"
require_dir "$src"
require_file "$src/Cargo.toml"
require_cmd cargo
require_cmd python3
# dtc/fdt tools: prefer a user-local dtc package (it ships fdtget), then the
# dtc built with the Linux artifacts.
for candidate in "${HOME:-/nonexistent}"/.local/opt/dtc-*/usr/bin; do
    if [ -x "$candidate/dtc" ] && [ -x "$candidate/fdtget" ]; then
        export PATH="$candidate:$PATH"
        break
    fi
done
if ! command -v dtc >/dev/null 2>&1; then
    dtc_bin="$(find "$SHARED_DIR/build/linux" -path '*/build/scripts/dtc/dtc' \
        -type f 2>/dev/null | head -n1 || true)"
    if [ -n "$dtc_bin" ]; then
        export PATH="$(dirname "$dtc_bin"):$PATH"
    fi
fi
export RHETSIM_SRC="$src"
export CARGO_TARGET_DIR="${RHETSIM_A5_CARGO_TARGET:-$src/target}"
export RHETSIM_RISCV_SOC_FIRMWARE="${RHETSIM_RISCV_SOC_FIRMWARE:-$ROOT/software/hetero/firmware/hetero.bin}"
if [ "$NO_BUILD" -eq 1 ] && [ -x "$src/target/debug/rhetsim-cli" ]; then
    export RHETSIM_CLI="$src/target/debug/rhetsim-cli"
fi
pin_ref="$(component_ref rhetsim)"
expected_ref="${SOURCE_REF:-$pin_ref}"

report_dir="$ws/logs/a5-closeout"
rm -rf "$report_dir"
mkdir -p "$report_dir"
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
    -p rhetsim-manifest -p rhetsim-runtime -p rhetsim-cli -p rhetsim-components \
    -p rhetsim-bus-pci -p rhetsim-accel-dpu -p rhetsim-cpu-x86 \
    -p rhetsim-accel-npu -p rhetsim-mem-dram -p rhetsim-mem-sram \
    -p rhetsim-misc-composite-npu \
    --all-targets --no-deps -- -D warnings
run_step workspace_tests "$ROOT/run.sh" test sim --instance "$INSTANCE"
run_step dependency_rule "$src/scripts/check-component-deps.sh"

run_step manifest_a5_tests cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-tests --test manifest-cross_cutting --test manifest-dma_port \
    --test manifest-composite --test manifest-boot_sequence
run_step runtime_boot_sequence cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-tests --test runtime-boot_sequence
run_step component_a5_tests cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-component --lib dma_port
run_step component_boundary_tests cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-component --lib boundary_ext
run_step pci_flr cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-bus-pci function_level_reset
run_step dpu_flr cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-accel-dpu guest_pf_flr
run_step npu_dma_port cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-tests --test components-accel-npu-dma_port
run_step composite_npu_class cargo test --manifest-path "$src/Cargo.toml" \
    -p rhetsim-misc-composite-npu

if [ "$NO_BUILD" -eq 1 ]; then
    record_skipped build_riscv "--no-build"
    record_skipped build_k230 "--no-build"
    preflight_args=(--no-build)
else
    run_step build_riscv "$ROOT/run.sh" build "$INSTANCE"
    run_step build_k230 "$ROOT/run.sh" build "$K230_INSTANCE"
    preflight_args=()
fi

run_step a5_preflight "$ROOT/run.sh" test a5-preflight "$INSTANCE" "${preflight_args[@]}"
run_step boot_sequence "$ROOT/run.sh" test boot-sequence "$INSTANCE"

run_step boot "$ROOT/run.sh" test boot "$INSTANCE"
run_step boundary_guest "$ROOT/run.sh" test boundary-guest "$INSTANCE"
run_step power_control "$ROOT/run.sh" test power-control "$INSTANCE"
run_step active_child "$ROOT/run.sh" test active-child "$INSTANCE"
run_step npu "$ROOT/run.sh" test npu "$INSTANCE"
run_step boot_matrix "$ROOT/run.sh" test boot-matrix "$INSTANCE" --no-shell
if [ "$NO_BUILD" -eq 1 ]; then
    run_step dc1_preflight "$ROOT/run.sh" test dc-1 "$DC1_INSTANCE" --no-boot --no-build
else
    run_step dc1_preflight "$ROOT/run.sh" test dc-1 "$DC1_INSTANCE" --no-boot
fi
if [ "$NO_BUILD" -eq 1 ]; then
    run_step em1 "$ROOT/run.sh" test em-1 "$K230_INSTANCE" --no-build
else
    run_step em1 "$ROOT/run.sh" test em-1 "$K230_INSTANCE"
fi
if [ "$NO_BUILD" -eq 1 ]; then
    run_step k230 "$ROOT/run.sh" test k230 "$K230_INSTANCE" --no-build
else
    run_step k230 "$ROOT/run.sh" test k230 "$K230_INSTANCE"
fi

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
    "boundary_framework": ["manifest_a5_tests", "component_boundary_tests", "a5_preflight"],
    "dma_port": ["manifest_a5_tests", "component_a5_tests", "npu_dma_port"],
    "flr_and_function_reset": ["pci_flr", "dpu_flr", "manifest_a5_tests"],
    "composite_expansion": ["manifest_a5_tests", "composite_npu_class", "a5_preflight"],
    "boot_sequencer": ["runtime_boot_sequence", "boot_sequence", "a5_preflight"],
    "reference_topologies": ["a5_preflight"],
    "compatibility": [
        "build_riscv",
        "build_k230",
        "boot",
        "boundary_guest",
        "power_control",
        "active_child",
        "npu",
        "boot_matrix",
        "dc1_preflight",
        "em1",
        "k230",
    ],
    "code_quality": ["status_check", "verify_lock", "source_pin", "fmt", "clippy"],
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
    "closeout": "rhetsim-a5",
    "schema": 1,
    "instance": instance,
    "rhetsim_commit": rhetsim_commit,
    "platform_commit": platform_commit,
    "platform_dirty": int(platform_dirty),
    "result": result,
    "steps": steps,
    "exit_criteria": exit_criteria,
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"

with open(f"{report_dir}/a5-closeout.json", "w") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

lines = [
    "# RhetSim A5 closeout",
    "",
    f"- instance: `{instance}`",
    f"- rhetsim: `{rhetsim_commit}`",
    f"- platform: `{platform_commit}`",
    f"- platform dirty files: {platform_dirty}",
    f"- result: **{result}**",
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
    "## A5 exit criteria",
    "",
    "| Criterion | Evidence | Status |",
    "|---|---|---|",
    "| Cross-cutting boundary kinds/capabilities and schema | "
    f"`manifest_a5_tests`, `component_boundary_tests`, `a5_preflight` | {exit_criteria['boundary_framework']} |",
    "| Boundary-owned DMA ports translate and complete | "
    f"`manifest_a5_tests`, `component_a5_tests`, `npu_dma_port` | {exit_criteria['dma_port']} |",
    "| PCIe FLR is latched, routed and scoped | "
    f"`pci_flr`, `dpu_flr`, `manifest_a5_tests` | {exit_criteria['flr_and_function_reset']} |",
    "| Composite child domains expand with owned boundaries | "
    f"`manifest_a5_tests`, `composite_npu_class`, `a5_preflight` | {exit_criteria['composite_expansion']} |",
    "| Boot sequences order SCP-first and release the AP | "
    f"`runtime_boot_sequence`, `boot_sequence`, `a5_preflight` | {exit_criteria['boot_sequencer']} |",
    "| DC-2/EM-2 reference topologies validate | "
    f"`a5_preflight` | {exit_criteria['reference_topologies']} |",
    "| Existing platforms keep booting | "
    f"`build_*`, `boot`, `boundary_guest`, `power_control`, `active_child`, `npu`, `boot_matrix`, `dc1_preflight`, `em1`, `k230` | {exit_criteria['compatibility']} |",
    "",
])
with open(f"{report_dir}/a5-closeout.md", "w") as handle:
    handle.write("\n".join(lines))
PY

require_file "$report_dir/a5-closeout.json"
require_file "$report_dir/a5-closeout.md"
log "A5 closeout report: $report_dir/a5-closeout.md"

result="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' \
    "$report_dir/a5-closeout.json")"
if [ "$result" = "passed" ]; then
    log "A5 closeout passed"
    exit 0
fi
if [ "$result" = "partial" ] && [ "$ALLOW_PARTIAL" -eq 1 ]; then
    warn "A5 closeout is partial (--allow-partial); see $report_dir"
    exit 0
fi
die "A5 closeout result: $result; see $report_dir"
