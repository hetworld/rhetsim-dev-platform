#!/usr/bin/env bash
# Run the NPU N4 analytical benchmark and collect its JSON + Markdown report.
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
            echo "  runs the cargo npu_benchmark test and writes"
            echo "  <instance>/logs/npu-bench/npu-benchmark.{json,md}"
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

report_dir="$ws/logs/npu-bench"
mkdir -p "$report_dir"
log "cargo test -p rhetsim-tests --test runtime-npu_benchmark in $src"
RHETSIM_NPU_BENCH_DIR="$report_dir" \
CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$SHARED_DIR/cargo-target}" \
    cargo test --manifest-path "$src/Cargo.toml" \
        -p rhetsim-tests --test runtime-npu_benchmark -- --nocapture

require_file "$report_dir/npu-benchmark.json"
require_file "$report_dir/npu-benchmark.md"
log "NPU benchmark report: $report_dir/npu-benchmark.md"
