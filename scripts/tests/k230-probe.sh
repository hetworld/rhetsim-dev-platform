#!/usr/bin/env bash
# K3.0 CanMV-K230 KPU/AI2D register-handshake probe test.
#
# Boots the self-built RT-Smart firmware (CPU1) with the guest probe baked
# into its romfs, runs /bin/probe.elf from msh, and checks the probe markers:
#   * the KPU ctrl/status/IRQ 189 handshake completes through /dev/gnne_device
#   * the AI2D trigger completes through /dev/ai_2d_device (IRQ 191)
#   * the KPU L2 and shared SRAM windows are writable through /dev/mem
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
STEPS="${BOOT_STEPS:-12000000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}"
IMAGE="${RHETSIM_K230_IMAGE:-$REPOS_DIR/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img}"
RT_DELAY_MS="${RT_DELAY_MS:-115000}"

usage() {
    cat <<EOF
usage: $0 [--instance NAME] [--no-build] [--steps N] [--timeout SEC] [--image PATH]
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --no-build) BUILD=0; shift ;;
        --steps) STEPS="$2"; shift 2 ;;
        --steps=*) STEPS="${1#*=}"; shift ;;
        --timeout) BOOT_TIMEOUT="$2"; shift 2 ;;
        --timeout=*) BOOT_TIMEOUT="${1#*=}"; shift ;;
        --image) IMAGE="$2"; shift 2 ;;
        --image=*) IMAGE="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1 (try --help)" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
[ "$BUILD" -eq 1 ] && "$ROOT/run.sh" build "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_file "$ws/bin/rhetsim-cli"
require_file "$ws/bin/platform.toml"
require_file "$IMAGE"

mkdir -p "$ws/logs"
linux_log="$ws/logs/k230-probe-linux.log"
rt_log="$ws/logs/k230-probe-rt.log"
runlog="$ws/logs/k230-probe-run.log"
rt_input="$ws/logs/k230-probe.in"

log_msg() { printf '[k230-probe] %s\n' "$*"; }
fail() {
    printf '::error::%s\n' "$*" >&2
    exit 1
}
marker() {
    local name="$1" text="$2" file="$3"
    if ! grep -aq -- "$text" "$file"; then
        fail "missing $name marker '$text' in $file"
    fi
    log_msg "ok: $name"
}

log_msg "preparing the official Linux bundle"
linux_bundle="$("$ROOT/scripts/build-k230-image.sh" --image "$IMAGE" | tail -n1)"
for f in fw_payload.bin official-Image official-patched.dtb; do
    require_file "$linux_bundle/$f"
done

log_msg "building the guest probe and the RT-Smart firmware romfs"
probe_romfs="$("$ROOT/scripts/build-k230-ai-probe.sh" | tail -n1)"
require_file "$probe_romfs/bin/probe.elf"
rt_bundle="$("$ROOT/scripts/build-k230-rt-smart.sh" --romfs "$probe_romfs" | tail -n1)"
require_file "$rt_bundle/fw_payload.bin"

printf '/bin/probe.elf\n' >"$rt_input"

log_msg "booting Linux (CPU0) and the probe firmware (CPU1) steps=$STEPS"
set +e
RHETSIM_FIRMWARE="$linux_bundle/fw_payload.bin" \
RHETSIM_KERNEL="$linux_bundle/official-Image" \
RHETSIM_DTB="$linux_bundle/official-patched.dtb" \
RHETSIM_INITRD= \
    timeout "$BOOT_TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
    --batch --steps "$STEPS" --sd-image "$IMAGE" \
    --big-core-firmware "$rt_bundle/fw_payload.bin" \
    --uart-log "$linux_log" --aux-uart-log "$rt_log" \
    --aux-uart-input "$rt_input" --aux-uart-input-delay-ms "$RT_DELAY_MS" \
    >"$runlog" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    tail -40 "$runlog" >&2 || true
    tail -40 "$linux_log" >&2 || true
    tail -40 "$rt_log" >&2 || true
    fail "canmv-k230 probe boot failed (exit $rc)"
fi

marker "RT-Smart shell" "msh />" "$rt_log"
marker "probe start" "PROBE: K230 KPU/AI2D handshake probe" "$rt_log"
marker "SRAM windows" "SRAM: probe PASS" "$rt_log"
marker "KPU handshake" "KPU: probe PASS" "$rt_log"
marker "AI2D trigger" "AI2D: probe PASS" "$rt_log"
marker "probe complete" "PROBE: PASS" "$rt_log"

log_msg "PASS canmv-k230 K3.0 KPU/AI2D register probe"
