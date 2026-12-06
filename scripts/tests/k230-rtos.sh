#!/usr/bin/env bash
# K2b CanMV-K230 big-core RT-Smart boot test.
#
# Boots the canmv-k230 machine with the official SD image on CPU0 (Linux,
# little-core OpenSBI) and the self-built no-V RT-Smart firmware on CPU1
# (big-core OpenSBI), then checks both consoles:
#   * UART0: Linux 5.10.4, the official rootfs and the Buildroot login prompt
#   * UART3: big-core OpenSBI banner, the RT-Smart hello message and msh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
STEPS="${BOOT_STEPS:-12000000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-600}"
IMAGE="${RHETSIM_K230_IMAGE:-$REPOS_DIR/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img}"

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
linux_log="$ws/logs/k230-rtos-linux.log"
rt_log="$ws/logs/k230-rtos-rt.log"
runlog="$ws/logs/k230-rtos-run.log"

log_msg() { printf '[k230-rtos] %s\n' "$*"; }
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

log_msg "preparing the SD image with SSH host keys"
sd_image="$("$ROOT/scripts/k230-sd-ssh-keys.sh" --image "$IMAGE" | tail -n1)"
require_file "$sd_image"

log_msg "preparing the official Linux bundle"
linux_bundle="$("$ROOT/scripts/build-k230-image.sh" --image "$IMAGE" | tail -n1)"
for f in fw_payload.bin official-Image official-patched.dtb; do
    require_file "$linux_bundle/$f"
done

log_msg "preparing the big-core RT-Smart bundle"
rt_bundle="$("$ROOT/scripts/build-k230-rt-smart.sh" | tail -n1)"
require_file "$rt_bundle/fw_payload.bin"

log_msg "booting Linux (CPU0) and RT-Smart (CPU1) steps=$STEPS"
set +e
RHETSIM_FIRMWARE="$linux_bundle/fw_payload.bin" \
RHETSIM_KERNEL="$linux_bundle/official-Image" \
RHETSIM_DTB="$linux_bundle/official-patched.dtb" \
RHETSIM_INITRD= \
    timeout "$BOOT_TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
    --batch --steps "$STEPS" --sd-image "$sd_image" \
    --big-core-firmware "$rt_bundle/fw_payload.bin" \
    --uart-log "$linux_log" --aux-uart-log "$rt_log" \
    >"$runlog" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    tail -40 "$runlog" >&2 || true
    tail -40 "$linux_log" >&2 || true
    tail -40 "$rt_log" >&2 || true
    fail "canmv-k230 dual-core boot failed (exit $rc)"
fi

marker "Linux kernel" "Linux version 5.10.4" "$linux_log"
marker "Linux rootfs" "EXT4-fs (mmcblk0p3): mounted filesystem" "$linux_log"
marker "Linux login" "canaan login:" "$linux_log"
marker "big-core OpenSBI" "Canaan K230 big core (RT-Smart)" "$rt_log"
marker "RT-Smart boot" "RT-SMART Hello RISC-V" "$rt_log"
marker "RT-Smart shell" "msh />" "$rt_log"

log_msg "PASS canmv-k230 K2b dual-core boot"
