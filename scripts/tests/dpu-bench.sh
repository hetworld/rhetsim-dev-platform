#!/usr/bin/env bash
# Run the D4 DPU PF/VF benchmark and collect its JSON + Markdown report.
#
# The benchmark drives a virtio-net SR-IOV VF through its split virtqueues
# with a loopback backend, computes queue-depth/latency/bandwidth with the
# analytical NetTiming model, and records per-VF IOMMU isolation and FLR
# evidence. It writes dpu-benchmark.{json,md} under <instance>/logs/dpu-bench.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME]"
            echo "  runs the cargo dpu_benchmark test and writes"
            echo "  <instance>/logs/dpu-bench/dpu-benchmark.{json,md}"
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

report_dir="$ws/logs/dpu-bench"
mkdir -p "$report_dir"
log "cargo test -p rhetsim-tests --test runtime-dpu_benchmark in $src"
RHETSIM_DPU_BENCH_DIR="$report_dir" \
CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$SHARED_DIR/cargo-target}" \
    cargo test --manifest-path "$src/Cargo.toml" \
        -p rhetsim-tests --test runtime-dpu_benchmark -- --nocapture

require_file "$report_dir/dpu-benchmark.json"
require_file "$report_dir/dpu-benchmark.md"
log "DPU benchmark report: $report_dir/dpu-benchmark.md"
