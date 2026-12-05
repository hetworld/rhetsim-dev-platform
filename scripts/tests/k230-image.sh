#!/usr/bin/env bash
# K2a CanMV-K230 official-image boot test.
#
# Extracts the official SD image's Linux payload and DTB, boots them on the
# canmv-k230 machine with our little-core OpenSBI, attaches the full SD image
# to the new SDHCI host, and checks the Linux console reaches the Buildroot
# login prompt from the rootfs on /dev/mmcblk0p3.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="${DEFAULT_INSTANCE}"
INSTANCE="canmv-k230"
BUILD=1
STEPS="${BOOT_STEPS:-10000000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-400}"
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
log="$ws/logs/k230-image-uart.log"
runlog="$ws/logs/k230-image-run.log"

log_msg() { printf '[k230-image] %s\n' "$*"; }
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

log_msg "preparing the official image payload"
bundle="$("$ROOT/scripts/build-k230-image.sh" --image "$IMAGE" | tail -n1)"
for f in fw_payload.bin official-Image official-patched.dtb; do
    require_file "$bundle/$f"
done

# The official Linux DTB describes a single CPU; run the machine with one hart
# for this boot so the DTB/manifest topology check passes.
manifest="$ws/bin/platform-1hart.toml"
python3 - "$ws/bin/platform.toml" "$manifest" <<'PY'
import re
import sys

src, dst = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8").read()
# Remove only the rv-core1 unit block; other SoC units and the bus map follow.
start = text.index('[[units]]\nid = "rv-core1"')
end = text.index('[[units]]', start + len('[[units]]'))
text = text[:start] + text[end:]
text = text.replace("num_harts = 2", "num_harts = 1")


def drop_core1(match):
    entries = [item.strip() for item in match.group(1).split(",")]
    kept = [item for item in entries if item != '"rv-core1"']
    return "initiators = [" + ", ".join(kept) + "]"


text = re.sub(r"initiators = \[(.*?)\]", drop_core1, text, count=1)
open(dst, "w", encoding="utf-8").write(text)
PY

log_msg "booting official image steps=$STEPS"
set +e
RHETSIM_MANIFEST="$manifest" \
RHETSIM_FIRMWARE="$bundle/fw_payload.bin" \
RHETSIM_KERNEL="$bundle/official-Image" \
RHETSIM_DTB="$bundle/official-patched.dtb" \
RHETSIM_INITRD= \
    timeout "$BOOT_TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
    --batch --steps "$STEPS" --sd-image "$IMAGE" --uart-log "$log" \
    >"$runlog" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    tail -40 "$runlog" >&2 || true
    tail -40 "$log" >&2 || true
    fail "canmv-k230 official image boot failed (exit $rc)"
fi

marker "official kernel" "Linux version 5.10.4" "$log"
marker "SDHCI host" "mmc0" "$log"
marker "root partition" "mmcblk0p3" "$log"
marker "root filesystem" "EXT4-fs (mmcblk0p3): mounted filesystem" "$log"
marker "init" "Run /sbin/init as init process" "$log"
marker "Buildroot console" "Welcome to Buildroot" "$log"
marker "login prompt" "canaan login:" "$log"

log_msg "PASS canmv-k230 K2a official image"
