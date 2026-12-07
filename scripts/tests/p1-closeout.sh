#!/usr/bin/env bash
# P1 closeout: full validation matrix and evidence report.
#
# Runs the Rust gates, the riscv-virt and riscv-virt-advanced boots, the
# boot matrix, the x86 KVM smoke suite, the heterogeneous-SoC scenarios and
# the NPU/DPU evidence gate. Every step is logged under
# <instance>/logs/p1-closeout/ and the summary is written to
# p1-closeout.{json,md}; the script exits non-zero if any step failed.
#
# Environment: export PKG_CONFIG_PATH (libslirp) and, when the build host
# cannot read /boot/vmlinuz-$(uname -r), RHETSIM_HOST_KERNEL. Spike difftest
# additionally needs dtc on PATH.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
SKIP_X86=0
SKIP_MATRIX=0
SKIP_ADVANCED=0
SKIP_HETERO=0
SKIP_NPU=0
STEP_TIMEOUT="${P1_CLOSEOUT_STEP_TIMEOUT:-1800}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --skip-x86) SKIP_X86=1; shift ;;
        --skip-matrix) SKIP_MATRIX=1; shift ;;
        --skip-advanced) SKIP_ADVANCED=1; shift ;;
        --skip-hetero) SKIP_HETERO=1; shift ;;
        --skip-npu) SKIP_NPU=1; shift ;;
        --step-timeout) STEP_TIMEOUT="$2"; shift 2 ;;
        --step-timeout=*) STEP_TIMEOUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--skip-x86] [--skip-matrix]"
            echo "          [--skip-advanced] [--skip-hetero] [--skip-npu]"
            echo "          [--step-timeout SEC]"
            echo "  runs the P1 closeout matrix and writes"
            echo "  <instance>/logs/p1-closeout/p1-closeout.{json,md}"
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

export RHETSIM_RISCV_SOC_FIRMWARE="${RHETSIM_RISCV_SOC_FIRMWARE:-$ROOT/software/hetero/firmware/hetero.bin}"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$SHARED_DIR/cargo-target}"

report_dir="$ws/logs/p1-closeout"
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

run_step status_check "$ROOT/run.sh" status check
run_step verify_lock "$ROOT/run.sh" verify-lock
run_step clippy cargo clippy --manifest-path "$src/Cargo.toml" \
    --workspace --all-targets -- -D warnings
run_step fmt cargo fmt --manifest-path "$src/Cargo.toml" --all -- --check
run_step workspace_tests "$ROOT/run.sh" test sim
run_step build "$ROOT/run.sh" build "$INSTANCE"
run_step boot_riscv_virt "$ROOT/run.sh" test boot "$INSTANCE"
if [ "$SKIP_ADVANCED" -eq 0 ]; then
    run_step build_advanced "$ROOT/run.sh" build riscv-virt-advanced
    run_step boot_riscv_virt_advanced "$ROOT/run.sh" test boot riscv-virt-advanced
fi
if [ "$SKIP_MATRIX" -eq 0 ]; then
    run_step boot_matrix "$ROOT/run.sh" test boot-matrix "$INSTANCE" --no-shell
fi
if [ "$SKIP_X86" -eq 0 ]; then
    run_step x86_smoke "$ROOT/run.sh" test x86
fi
if [ "$SKIP_HETERO" -eq 0 ]; then
    run_step hetero_soc "$ROOT/run.sh" test hetero-soc x86-kvm-dpu
fi
if [ "$SKIP_NPU" -eq 0 ]; then
    run_step npu "$ROOT/run.sh" test npu
fi
run_step evidence "$ROOT/run.sh" test evidence --with-difftest

python3 - "$report_dir" "$INSTANCE" "$rhetsim_commit" "$platform_commit" "$failed" <<'PY'
import json
import sys

report_dir, instance, rhetsim_commit, platform_commit, failed = sys.argv[1:6]
steps = []
with open(f"{report_dir}/steps.tsv") as handle:
    for line in handle:
        name, status, seconds = line.rstrip("\n").split("\t")
        steps.append({"name": name, "status": status, "seconds": int(seconds)})
payload = {
    "closeout": "rhetsim-p1",
    "schema": 1,
    "instance": instance,
    "rhetsim_commit": rhetsim_commit,
    "platform_commit": platform_commit,
    "result": "failed" if failed != "0" else "passed",
    "steps": steps,
    "exit_criteria": {
        "npu_end_to_end_golden": "npu gate",
        "dpu_vf_probe_and_data_plane": "hetero_soc sriov + dpu_benchmark",
        "checker_and_benchmark_baseline": "evidence --with-difftest",
        "reproducible_runs": "per-step logs + digests",
    },
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"

with open(f"{report_dir}/p1-closeout.json", "w") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

lines = [
    "# RhetSim P1 closeout",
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
    "## P1 exit criteria",
    "",
    "| Criterion | Evidence |",
    "|---|---|",
    "| NPU end-to-end result matches scalar golden | `npu` gate |",
    "| DPU VF created, driver probes, data plane round-trip | `hetero_soc` + `dpu_benchmark` |",
    "| Checker blocks violations, benchmarks have a baseline, latency is explainable | `evidence --with-difftest` |",
    "| Every run has logs/manifests and is reproducible | per-step logs + report digest |",
    "",
])
with open(f"{report_dir}/p1-closeout.md", "w") as handle:
    handle.write("\n".join(lines))
PY

require_file "$report_dir/p1-closeout.json"
require_file "$report_dir/p1-closeout.md"
log "P1 closeout report: $report_dir/p1-closeout.md"
if [ "$failed" -ne 0 ]; then
    die "one or more P1 closeout steps failed; see $report_dir"
fi
