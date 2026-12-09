#!/usr/bin/env bash
# A2 closeout: Domain / ExecutionScope / Boundary v1 acceptance gate.
#
# Runs the code gates, builds the three conformance instances and exercises
# the five A2 acceptance criteria: DC-1/EM-1 contract boots, the dual-domain
# mailbox, PowerControl, domain isolation/checker rejection and the
# compatibility boot path. Every step is logged under
# <instance>/logs/a2-closeout/ and the summary is written to
# a2-closeout.{json,md}; the script exits non-zero unless the run is a full
# pass (or --allow-partial is given for an explicitly partial run).
#
# Environment: export PKG_CONFIG_PATH when libslirp is not in the default
# pkg-config path. The source is fixed to the riscv-virt worktree (or
# RHETSIM_SRC) and is built with RHETSIM_SRC for every instance, because the
# canmv-k230 / x86-kvm-dpu instance worktrees predate the A1/A2 code.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${A2_INSTANCE:-riscv-virt}"
K230_INSTANCE="${A2_K230_INSTANCE:-canmv-k230}"
X86_INSTANCE="${A2_X86_INSTANCE:-x86-kvm-dpu}"
NO_BUILD=0
SKIP_DC1=0
ALLOW_PARTIAL=0
STEP_TIMEOUT="${A2_CLOSEOUT_STEP_TIMEOUT:-1800}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --k230-instance) K230_INSTANCE="$2"; shift 2 ;;
        --k230-instance=*) K230_INSTANCE="${1#*=}"; shift ;;
        --x86-instance) X86_INSTANCE="$2"; shift 2 ;;
        --x86-instance=*) X86_INSTANCE="${1#*=}"; shift ;;
        --no-build) NO_BUILD=1; shift ;;
        --skip-dc1) SKIP_DC1=1; shift ;;
        --allow-partial) ALLOW_PARTIAL=1; shift ;;
        --step-timeout) STEP_TIMEOUT="$2"; shift 2 ;;
        --step-timeout=*) STEP_TIMEOUT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--k230-instance NAME]"
            echo "          [--x86-instance NAME] [--no-build] [--skip-dc1]"
            echo "          [--allow-partial] [--step-timeout SEC]"
            echo "  runs the A2 closeout matrix and writes"
            echo "  <instance>/logs/a2-closeout/a2-closeout.{json,md}"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
validate_instance_name "$K230_INSTANCE"
validate_instance_name "$X86_INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_dir "$(instance_workspace "$K230_INSTANCE")"
require_dir "$(instance_workspace "$X86_INSTANCE")"

src="${RHETSIM_SRC:-$ROOT/workspace/instances/riscv-virt/src/rhetsim}"
require_dir "$src"
require_file "$src/Cargo.toml"
require_cmd cargo
require_cmd pkg-config
if ! command -v dtc >/dev/null 2>&1; then
    die "dtc is required to build the x86 inner OS; add the host dtc to PATH"
fi
if ! pkg-config --exists slirp; then
    die "libslirp development files not found; export PKG_CONFIG_PATH (e.g. /tmp/libslirp-prefix/lib)"
fi

export RHETSIM_SRC="$src"
export RHETSIM_RISCV_SOC_FIRMWARE="${RHETSIM_RISCV_SOC_FIRMWARE:-$ROOT/software/hetero/firmware/hetero.bin}"
export CARGO_TARGET_DIR="${RHETSIM_A2_CARGO_TARGET:-$src/target}"
pin_ref="$(component_ref rhetsim)"
dc1_image="$(instance_distro_get "$X86_INSTANCE" image "")"
dc1_firmware="$(instance_distro_get "$X86_INSTANCE" firmware "")"

report_dir="$ws/logs/a2-closeout"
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

step_status() {
    awk -F'\t' -v name="$1" '$1 == name { status = $2 } END { print status }' "$steps_file"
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
        echo "source worktree is dirty; commit or clean it before the closeout:"
        printf "%s\n" "$dirty"
        exit 1
    fi
' _ "$src" "$pin_ref"
run_step fmt cargo fmt --manifest-path "$src/Cargo.toml" --all -- --check
run_step clippy cargo clippy --manifest-path "$src/Cargo.toml" \
    -p rhetsim-core -p rhetsim-component -p rhetsim-manifest \
    -p rhetsim-dtb -p rhetsim-runtime -p rhetsim-cli \
    --all-targets --no-deps -- -D warnings
run_step workspace_tests "$ROOT/run.sh" test sim --instance "$INSTANCE"

if [ "$NO_BUILD" -eq 1 ]; then
    record_skipped build_riscv "--no-build"
    record_skipped build_k230 "--no-build"
    record_skipped build_x86 "--no-build"
else
    run_step build_riscv "$ROOT/run.sh" build "$INSTANCE"
    run_step build_k230 "$ROOT/run.sh" build "$K230_INSTANCE"
    run_step build_x86 "$ROOT/run.sh" build "$X86_INSTANCE"
fi

run_step boundary_guest "$ROOT/run.sh" test boundary-guest "$INSTANCE"
run_step active_child "$ROOT/run.sh" test active-child "$INSTANCE"
run_step active_child_irq "$ROOT/run.sh" test active-child-irq "$INSTANCE"
run_step power_control "$ROOT/run.sh" test power-control "$INSTANCE"

if [ "$SKIP_DC1" -eq 1 ]; then
    record_skipped dc1_preflight "--skip-dc1"
else
    run_step dc1_preflight bash -c '
        if [ ! -e /dev/kvm ]; then
            echo "missing /dev/kvm"
            exit 1
        fi
        if [ -z "$1" ] || [ ! -f "$1" ]; then
            echo "missing DC-1 distro image: ${1:-<empty>}"
            exit 1
        fi
        if [ -z "$2" ] || [ ! -f "$2" ]; then
            echo "missing DC-1 firmware: ${2:-<empty>}"
            exit 1
        fi
    ' _ "$dc1_image" "$dc1_firmware"
fi
run_step dc1_contract "$ROOT/run.sh" test dc-1 "$X86_INSTANCE" --no-build --no-boot
if [ "$SKIP_DC1" -eq 1 ]; then
    record_skipped dc1_boot "--skip-dc1"
elif [ "$(step_status dc1_preflight)" = "passed" ]; then
    run_step dc1_boot "$ROOT/run.sh" test dc-1 "$X86_INSTANCE" --no-build
else
    record_skipped dc1_boot "DC-1 prerequisites missing"
fi
run_step em1 "$ROOT/run.sh" test em-1 "$K230_INSTANCE" --no-build
run_step k230_flat "$ROOT/run.sh" test k230 "$K230_INSTANCE" --no-build
run_step boot "$ROOT/run.sh" test boot "$INSTANCE"
run_step boot_matrix "$ROOT/run.sh" test boot-matrix "$INSTANCE" --no-shell
run_step evidence "$ROOT/run.sh" test evidence "$INSTANCE"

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
    "contract_and_boot": ["dc1_boot", "em1"],
    "dual_domain_mailbox": [
        "boundary_guest",
        "active_child",
        "active_child_irq",
        "power_control",
    ],
    "power_control": ["power_control"],
    "domain_isolation": ["workspace_tests", "evidence"],
    "compatibility": [
        "build_riscv",
        "build_k230",
        "build_x86",
        "k230_flat",
        "boot",
        "boot_matrix",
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
    "closeout": "rhetsim-a2",
    "schema": 1,
    "instance": instance,
    "rhetsim_commit": rhetsim_commit,
    "platform_commit": platform_commit,
    "platform_dirty": int(platform_dirty),
    "result": result,
    "steps": steps,
    "exit_criteria": exit_criteria,
    "deferred": {
        "product_instance_lifecycle": "platform-model v1 / A6",
        "pcie_function_data_plane_flr": "A5",
        "dma_port": "A5",
        "composite_container_expansion": "A3/A5",
    },
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"

with open(f"{report_dir}/a2-closeout.json", "w") as handle:
    json.dump(payload, handle, indent=2, sort_keys=True)
    handle.write("\n")

lines = [
    "# RhetSim A2 closeout",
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
    "## A2 exit criteria",
    "",
    "| Criterion | Evidence | Status |",
    "|---|---|---|",
    "| DC-1/EM-1 expressed with the contract and booted | `dc1_boot`, `em1` | "
    f"{exit_criteria['contract_and_boot']} |",
    "| Dual-domain mailbox: bidirectional IRQ, shared state, clean reset | "
    "`boundary_guest`, `active_child`, `active_child_irq`, `power_control` | "
    f"{exit_criteria['dual_domain_mailbox']} |",
    "| PowerControl: off/on, Denied, always-on cannot be off | `power_control` | "
    f"{exit_criteria['power_control']} |",
    "| Domain isolation: no direct handles, checker rejects OOB | "
    f"`workspace_tests`, `evidence` | {exit_criteria['domain_isolation']} |",
    "| Existing platforms boot through the compatibility path | "
    "builds, `k230_flat`, `boot`, `boot_matrix` | "
    f"{exit_criteria['compatibility']} |",
    "",
    "## Deferred to later phases",
    "",
    "| Item | Target |",
    "|---|---|",
    "| Product instance lifecycle (run/stop/shutdown/monitor/evidence) | "
    "platform-model v1 / A6 |",
    "| PcieFunction data plane / FLR | A5 |",
    "| DmaPort | A5 |",
    "| Real Composite/Container expansion | A3/A5 |",
    "",
])
with open(f"{report_dir}/a2-closeout.md", "w") as handle:
    handle.write("\n".join(lines))
PY

require_file "$report_dir/a2-closeout.json"
require_file "$report_dir/a2-closeout.md"
log "A2 closeout report: $report_dir/a2-closeout.md"

result="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' \
    "$report_dir/a2-closeout.json")"
if [ "$result" = "passed" ]; then
    log "A2 closeout passed"
    exit 0
fi
if [ "$result" = "partial" ] && [ "$ALLOW_PARTIAL" -eq 1 ]; then
    warn "A2 closeout is partial (--allow-partial); see $report_dir"
    exit 0
fi
die "A2 closeout result: $result; see $report_dir"
