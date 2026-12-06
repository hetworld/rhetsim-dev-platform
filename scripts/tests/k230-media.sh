#!/usr/bin/env bash
# K4.3 CanMV-K230 media-chain test.
#
# Boots the official SD image on CPU0 (Linux) and the official big-core
# RT-Smart firmware on CPU1 (unmodified RT-Smart + MPP).  The modelled
# I2C/GPIO/SYSCTL, CSI/ISP, DSI and DeWarp/VSE blocks let the built-in
# fastboot_app.elf pass sensor/ISP/VICAP/display initialization.  The ISP
# writes deterministic RGB888 frames into the VB buffers the kernel
# programmed and raises the MI path-done interrupt, so the demo's
# dump_frame -> model.run -> dump_release loop runs the nncase model.
#
# The simulator stops after K230_MEDIA_FRAMES frames (default 3) once the KPU
# has completed an inference *and* the little core reached its login prompt,
# logs a summary line, and the test asserts:
#   * the sensor/ISP/VICAP/dump failure strings are absent,
#   * the demo reached its input prompt,
#   * exactly FRAMES frames were counted and the KPU ran,
#   * repeated boots produce the same frame/KPU summary and first checksum.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
STEPS="${BOOT_STEPS:-12000000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-900}"
FRAMES="${K230_MEDIA_FRAMES:-3}"
REPEAT="${K230_MEDIA_REPEAT:-1}"
IMAGE="${RHETSIM_K230_IMAGE:-$REPOS_DIR/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img}"

usage() {
    cat <<EOF
usage: $0 [--instance NAME] [--no-build] [--steps N] [--timeout SEC]
          [--image PATH] [--frames N] [--repeat N]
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
        --frames) FRAMES="$2"; shift 2 ;;
        --frames=*) FRAMES="${1#*=}"; shift ;;
        --repeat) REPEAT="$2"; shift 2 ;;
        --repeat=*) REPEAT="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1 (try --help)" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
case "$FRAMES" in
    ''|*[!0-9]*) die "--frames expects a positive integer" ;;
esac
[ "$FRAMES" -ge 1 ] || die "--frames expects a positive integer"
case "$REPEAT" in
    ''|*[!0-9]*) die "--repeat expects a positive integer" ;;
esac
[ "$REPEAT" -ge 1 ] || die "--repeat expects a positive integer"

[ "$BUILD" -eq 1 ] && "$ROOT/run.sh" build "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_file "$ws/bin/rhetsim-cli"
require_file "$ws/bin/platform.toml"
require_file "$IMAGE"

logdir="$ws/logs/k230-media"
mkdir -p "$logdir"

log_msg() { printf '[k230-media] %s\n' "$*"; }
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

log_msg "preparing the official big-core RT-Smart firmware"
big_bundle="$("$ROOT/scripts/build-k230-big-core.sh" --image "$IMAGE" | tail -n1)"
require_file "$big_bundle/official-rt-smart.bin"

declare -a summaries=()
for ((run = 1; run <= REPEAT; run++)); do
    suffix=""
    [ "$run" -gt 1 ] && suffix="-r$run"
    linux_log="$logdir/k230-media-linux$suffix.log"
    rt_log="$logdir/k230-media-rt$suffix.log"
    runlog="$logdir/k230-media-run$suffix.log"
    rm -f "$ws/logs/latest/sim.log" 2>/dev/null || true

    log_msg "run $run/$REPEAT: booting Linux (CPU0) and the official RT-Smart (CPU1), frames=$FRAMES"
    set +e
    RHETSIM_FIRMWARE="$linux_bundle/fw_payload.bin" \
    RHETSIM_KERNEL="$linux_bundle/official-Image" \
    RHETSIM_DTB="$linux_bundle/official-patched.dtb" \
    RHETSIM_INITRD= \
        timeout "$BOOT_TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
        --batch --steps "$STEPS" --sd-image "$sd_image" \
        --big-core-firmware "$big_bundle/official-rt-smart.bin" \
        --k230-media-frames "$FRAMES" \
        --uart-log "$linux_log" --aux-uart-log "$rt_log" \
        >"$runlog" 2>&1
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
        tail -40 "$runlog" >&2 || true
        tail -40 "$linux_log" >&2 || true
        tail -40 "$rt_log" >&2 || true
        fail "canmv-k230 media boot failed (run $run, exit $rc)"
    fi

    marker "Linux login" "canaan login:" "$linux_log"
    marker "big-core OpenSBI" "OpenSBI v0.9" "$rt_log"
    marker "RT-Smart boot" "RT-SMART Hello RISC-V" "$rt_log"
    marker "RT-Smart shell" "msh />" "$rt_log"
    marker "demo prompt" "press 'q' to exit application!!" "$rt_log"

    # The media path must have advanced past every driver-visible failure.
    #
    # `kd_mpi_vicap_dump_frame failed` is deliberately not in this list: the
    # demo's capture loop exits when a dump times out after the 3-buffer VICAP
    # ring is drained. The synthetic frame limit keeps the loop fed exactly
    # that long, and whether the 1000 ms dump timeout expires before the stop
    # gate (Linux login) depends on guest timing. The frames/kpu_jobs checks
    # below still prove the chain ran; the other failures remain fatal.
    for text in \
        "kd_mpi_sensor_power_set, error" \
        "kd_mpi_sensor_init, error" \
        "sensor open failed" \
        "test_pattern failed" \
        "vsi connect failed" \
        "kd_mpi_isp_init, isp connect failed" \
        "sample_vicap, kd_mpi_vicap_init failed" \
        "kd_mpi_vicap_start_stream failed" \
        "kd_mpi_vicap_dump_release failed"; do
        if grep -aq -- "$text" "$rt_log"; then
            fail "unexpected media failure '$text' in $rt_log (run $run)"
        fi
    done
    log_msg "ok: no media failure strings"

    sim_log="$ws/logs/latest/sim.log"
    require_file "$sim_log"
    # Keep only the stable fields: the tracing timestamp is wall-clock and
    # must not take part in the determinism comparison.
    summary="$(grep -a 'k230-media: summary' "$sim_log" | tail -n1 |
        sed -n 's/.*\(k230-media: summary .*\)/\1/p' || true)"
    [ -n "$summary" ] || fail "missing media summary in $sim_log (run $run)"
    frames_seen="$(printf '%s\n' "$summary" | sed -n 's/.*frames=\([0-9]*\).*/\1/p')"
    kpu_jobs="$(printf '%s\n' "$summary" | sed -n 's/.*kpu_jobs=\([0-9]*\).*/\1/p')"
    first_sum="$(printf '%s\n' "$summary" | sed -n 's/.*first_sum=\(0x[0-9a-f]*\).*/\1/p')"
    [ "$frames_seen" = "$FRAMES" ] ||
        fail "injected $frames_seen frames, expected $FRAMES (run $run)"
    [ -n "$kpu_jobs" ] && [ "$kpu_jobs" -gt 0 ] ||
        fail "the model did not run (kpu_jobs=$kpu_jobs, run $run)"
    [ -n "$first_sum" ] || fail "missing first-frame checksum (run $run)"
    grep -aq "k230-media: frame limit reached: frames=$FRAMES" "$sim_log" ||
        fail "missing frame-limit stop marker (run $run)"
    log_msg "ok: summary $summary"
    summaries+=("$summary")
done

deterministic=true
for ((run = 1; run < REPEAT; run++)); do
    if [ "${summaries[$run]}" != "${summaries[0]}" ]; then
        deterministic=false
    fi
done
if [ "$deterministic" != true ]; then
    fail "repeated media boots produced different summaries"
fi
if [ "$REPEAT" -gt 1 ]; then
    log_msg "deterministic across $REPEAT boots"
fi

log_msg "PASS canmv-k230 K4.3 media chain (sensor -> VICAP/ISP -> VSE frames -> model)"
