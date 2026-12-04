#!/usr/bin/env bash
# Boot the instance and assert the NPU KMD probe and QUERY ioctl markers.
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
            exit 0
            ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"

"$ROOT/scripts/tests/boot-linux.sh" --instance "$INSTANCE"
logfile="$ws/logs/latest/uart.log"
require_file "$logfile"

ok=1
grep -q 'RHETSIM_NPU_KMD_OK' "$logfile" \
    || { echo "missing 'RHETSIM_NPU_KMD_OK' in $logfile"; ok=0; }
grep -q 'RHETSIM_NPU_QUERY version=00010000' "$logfile" \
    || { echo "missing 'RHETSIM_NPU_QUERY version=00010000' in $logfile"; ok=0; }
grep -q 'RHETSIM_NPU_GEMM_OK' "$logfile" \
    || { echo "missing 'RHETSIM_NPU_GEMM_OK' in $logfile"; ok=0; }
grep -q 'RHETSIM_NPU_SOFTMAX_OK' "$logfile" \
    || { echo "missing 'RHETSIM_NPU_SOFTMAX_OK' in $logfile"; ok=0; }
if [ "$ok" -ne 1 ]; then
    echo "---- tail of $logfile ----"
    tail -n 80 "$logfile" || true
    die "NPU smoke test failed"
fi

log "NPU smoke passed (KMD probe + QUERY + GEMM + softmax)"
