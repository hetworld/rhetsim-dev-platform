#!/usr/bin/env bash
# Boot a boundary-enabled manifest and verify the guest-visible Channel ABI:
# DTB node, CHNL ID, shared data registers and doorbell-safe MMIO via busybox
# devmem. The child domain remains passive; this checks the root-side ABI only.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
TIMEOUT="${BOUNDARY_GUEST_TIMEOUT:-60}"
STEPS="${BOUNDARY_GUEST_STEPS:-200000000}"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--timeout SEC] [--steps N]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
for f in bin/rhetsim-cli bin/platform.toml bin/fw_jump.bin bin/Image bin/riscv-virt.dtb bin/initramfs.cpio; do
    require_file "$ws/$f"
done

evidence="$(mktemp -d "$ws/logs/boundary-guest.XXXXXX")"
manifest="$ws/bin/.boundary-guest-$$.toml"
input="$ws/bin/.boundary-guest-input-$$.txt"
cleanup() {
    rm -f "$manifest" "$input"
}
trap cleanup EXIT

"$ws/bin/rhetsim-cli" "$ws/bin/platform.toml" --print-expanded > "$manifest"
cat >> "$manifest" <<'EOF'

[[domains]]
id = "dpu0"
parent = "root"
execution = "passive"

[[domains.buses]]
kind = "mem"
id = "dpu-bus"
initiators = []
targets = []

[[boundaries]]
id = "mbox0"
kind = "channel"

[[boundaries.sides]]
domain = "root"
window_base = 0x30000000
irq = 1
irq_sink = "plic0"

[[boundaries.sides]]
domain = "dpu0"
window_base = 0x0
EOF

cat > "$input" <<'EOF'
echo BOUNDARY_GUEST_BEGIN
busybox devmem 0x3000002C 32
busybox devmem 0x30000000 32 0x12345678
busybox devmem 0x30000000 32
cat /proc/device-tree/soc/channel@30000000/compatible; echo
cat /proc/device-tree/soc/channel@30000000/rhetsim,boundary-id; echo
echo BOUNDARY_GUEST_OK
EOF

log "booting '$INSTANCE' with a boundary manifest (timeout ${TIMEOUT}s)"
set +e
timeout "$TIMEOUT" "$ws/bin/rhetsim-cli" "$manifest" \
    --steps "$STEPS" \
    --uart-input-at "7000:$input" \
    > "$evidence/console.log" \
    2> "$evidence/simulator.log"
rc=$?
set -e

console="$evidence/console.log"
ok=1
grep -aq 'RHETSIM_INIT_OK' "$console" \
    || { echo "missing RHETSIM_INIT_OK"; ok=0; }
grep -aq 'BOUNDARY_GUEST_BEGIN' "$console" \
    || { echo "missing BOUNDARY_GUEST_BEGIN"; ok=0; }
grep -qai '0x43484E4C' "$console" \
    || { echo "missing CHNL ID 0x43484E4C"; ok=0; }
data_reads="$(grep -aci '0x12345678' "$console" || true)"
[ "$data_reads" -ge 2 ] \
    || { echo "expected shared-data write and read (got $data_reads matches)"; ok=0; }
grep -aq 'rhetsim,boundary-channel' "$console" \
    || { echo "missing DTB compatible rhetsim,boundary-channel"; ok=0; }
grep -aq 'mbox0' "$console" \
    || { echo "missing DTB boundary id mbox0"; ok=0; }
grep -aq 'BOUNDARY_GUEST_OK' "$console" \
    || { echo "missing BOUNDARY_GUEST_OK"; ok=0; }

if [ "$ok" -ne 1 ]; then
    echo "---- tail of console.log ----"
    tail -n 80 "$console" || true
    die "boundary guest test failed (simulator exit code $rc)"
fi

log "boundary guest test passed (exit $rc, evidence: $evidence)"
