#!/usr/bin/env bash
# K2b sharefs test: the Linux userspace sharefs server on CPU0 and the
# RT-Smart sharefs client on CPU1 exchange files through the IPCM mailbox.
#
# The test logs in on the Linux console and writes a marker file into
# /sharefs; the RT-Smart msh reads it back and writes its own marker file,
# which the Linux side reads after a delay. Scripted UART input is injected
# at fixed virtual times so both consoles run without an operator.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
STEPS="${BOOT_STEPS:-20000000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-900}"
IMAGE="${RHETSIM_K230_IMAGE:-$REPOS_DIR/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img}"
LINUX_DELAY_MS="${LINUX_DELAY_MS:-100000}"
LINUX_CMD_DELAY_MS="${LINUX_CMD_DELAY_MS:-104000}"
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
linux_log="$ws/logs/k230-sharefs-linux.log"
rt_log="$ws/logs/k230-sharefs-rt.log"
runlog="$ws/logs/k230-sharefs-run.log"
linux_input="$ws/logs/k230-sharefs-linux.in"
linux_cmds="$ws/logs/k230-sharefs-linux-cmds.in"
rt_input="$ws/logs/k230-sharefs-rt.in"

log_msg() { printf '[k230-sharefs] %s\n' "$*"; }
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

log_msg "preparing the big-core RT-Smart bundle"
rt_bundle="$("$ROOT/scripts/build-k230-rt-smart.sh" | tail -n1)"
require_file "$rt_bundle/fw_payload.bin"

# Linux: log in as root (empty password) first; the login program flushes
# pending console input when it hands the tty to the shell, so the commands
# follow in a second chunk. Then write a marker into /sharefs and read the
# file the RT-Smart side writes after its own delayed command flush.
printf 'root\n' >"$linux_input"
printf 'echo SHAREFS_LINUX_OK > /sharefs/linux.txt\nsleep 25\ncat /sharefs/rt.txt\n' \
    >"$linux_cmds"
# RT-Smart: msh reads the Linux marker and writes the RT marker. The RT-Thread
# `echo` command takes the string and an optional file name (no shell `>`).
printf 'cat /sharefs/linux.txt\necho SHAREFS_RT_OK /sharefs/rt.txt\n' >"$rt_input"

log_msg "booting Linux + RT-Smart with scripted consoles steps=$STEPS"
set +e
RHETSIM_FIRMWARE="$linux_bundle/fw_payload.bin" \
RHETSIM_KERNEL="$linux_bundle/official-Image" \
RHETSIM_DTB="$linux_bundle/official-patched.dtb" \
RHETSIM_INITRD= \
    timeout "$BOOT_TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
    --batch --steps "$STEPS" --sd-image "$IMAGE" \
    --big-core-firmware "$rt_bundle/fw_payload.bin" \
    --uart-log "$linux_log" --aux-uart-log "$rt_log" \
    --uart-input "$linux_input" --uart-input-delay-ms "$LINUX_DELAY_MS" \
    --uart-input-at "$LINUX_CMD_DELAY_MS:$linux_cmds" \
    --aux-uart-input "$rt_input" --aux-uart-input-delay-ms "$RT_DELAY_MS" \
    >"$runlog" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    tail -40 "$runlog" >&2 || true
    tail -40 "$linux_log" >&2 || true
    tail -40 "$rt_log" >&2 || true
    fail "canmv-k230 sharefs boot failed (exit $rc)"
fi

marker "Linux login" "canaan login:" "$linux_log"
marker "RT-Smart shell" "msh />" "$rt_log"
# The RT-Smart side reads the file the Linux side wrote into /sharefs.
marker "sharefs linux->rt" "SHAREFS_LINUX_OK" "$rt_log"
# The Linux side reads the file the RT-Smart side wrote into /sharefs.
marker "sharefs rt->linux" "SHAREFS_RT_OK" "$linux_log"

log_msg "PASS canmv-k230 K2b sharefs"
