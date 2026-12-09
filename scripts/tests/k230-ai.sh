#!/usr/bin/env bash
# K3.3 CanMV-K230 AI still-image test.
#
# Boots the self-built RT-Smart firmware (CPU1) with the nncase runtime
# harness in its romfs.  The init script runs /bin/harness.elf, which loads
# /bin/test.kmodel through the vendor K230 runtime, feeds it a deterministic
# uint8 input, runs inference through the modelled KPU and exports the input
# and output tensors through the simulator's --dump-mem-bin.
#
# The host then compares the tensors against the vendor nncase 2.10.0 K230
# simulator reference in software/k230-ai/reference/test.kmodel.gold.bin
# (regenerate with gen_gold.py when the model changes):
#   * the input must be byte-identical
#   * every output must match in dtype/shape/size
#   * float outputs: max abs diff <= tolerance and cosine >= 0.9999
#
# The report is written to logs/k230-ai/k230-ai-report.{json,md}.
# The same boot also writes the K230 KPU and AI2D L1 performance reports to
# logs/k230-ai/perf[-rN]/k230-perf.{json,md} and k230-ai2d-perf.{json,md};
# a boot with both performance models also writes the composed pipeline
# report to logs/k230-ai/pipeline[-rN]/k230-pipeline-perf.{json,md}.
# Repeated runs must reproduce them byte-for-byte in addition to the tensor
# hashes.
#
# Modes:
#   --handshake-only  run the K3.0 KPU/AI2D register probe test instead
#   --kpu-only        deterministic input straight into the model
#   --full            (default) deterministic 720x1280x3 image -> AI2D
#                     (tf_bilinear half_pixel, constant pad 70) -> model
#
# --repeat N boots the same configuration N times and requires every run to
# produce the same tensor hashes (deterministic behaviour).
#
# --frames N (1..16) runs N inferences in one boot. Multi-frame boots use the
# two pure-performance devices only, stop on the harness AI_DONE marker, scale
# the cross-model work expectations by N, and require every frame's tensor
# hashes to match frame 0.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="canmv-k230"
BUILD=1
MODE="full"
REPEAT="${K230_AI_REPEAT:-1}"
STEPS="${BOOT_STEPS:-12000000000}"
BOOT_TIMEOUT="${BOOT_TIMEOUT:-1200}"
IMAGE="${RHETSIM_K230_IMAGE:-$REPOS_DIR/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img}"
MAX_ABS_DIFF="${MAX_ABS_DIFF:-0.05}"
MIN_COSINE="${MIN_COSINE:-0.9999}"
GOLD="${RHETSIM_K230_AI_GOLD:-$ROOT/software/k230-ai/reference/test.kmodel.gold.bin}"
AI2D_GOLD="${RHETSIM_K230_AI2D_GOLD:-$ROOT/software/k230-ai/reference/test.kmodel.ai2d.gold.bin}"
KPU_MODEL="${K230_AI_KPU_MODEL:-functional}"
AI2D_MODEL="${K230_AI_AI2D_MODEL:-functional}"
KPU_FIDELITY="${K230_AI_KPU_FIDELITY:-}"
AI2D_FIDELITY="${K230_AI_AI2D_FIDELITY:-}"
NO_COMPARE="${K230_AI_NO_COMPARE:-0}"
PERF_REPORT_DIR="${K230_AI_PERF_DIR:-}"
PERF_LABEL="${K230_AI_PERF_LABEL:-}"
REFERENCE_SUMMARY="${K230_AI_REFERENCE_SUMMARY:-}"
AI2D_PERF_REPORT_DIR="${K230_AI_AI2D_PERF_DIR:-}"
AI2D_PERF_LABEL="${K230_AI_AI2D_PERF_LABEL:-}"
AI2D_REFERENCE_SUMMARY="${K230_AI_AI2D_REFERENCE_SUMMARY:-}"
AI2D_JOBS="${K230_AI_AI2D_JOBS:-15}"
PIPELINE_PERF_REPORT_DIR="${K230_AI_PIPELINE_PERF_DIR:-}"
PIPELINE_PERF_LABEL="${K230_AI_PIPELINE_PERF_LABEL:-}"
FRAMES="${K230_AI_FRAMES:-1}"

usage() {
    cat <<EOF
usage: $0 [--instance NAME] [--no-build] [--steps N] [--timeout SEC]
          [--image PATH] [--handshake-only|--kpu-only|--full]
          [--repeat N] [--max-abs-diff F] [--min-cosine F]
          [--kpu-model functional|performance]
          [--kpu-fidelity LEVEL] [--ai2d-fidelity LEVEL] [--no-compare]
          [--perf-report-dir DIR] [--perf-label NAME] [--reference-summary FILE]
          [--ai2d-model functional|performance] [--ai2d-jobs N]
          [--ai2d-perf-report-dir DIR] [--ai2d-perf-label NAME]
          [--ai2d-reference-summary FILE]
          [--pipeline-perf-report-dir DIR] [--pipeline-perf-label NAME]
          [--frames N]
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
        --handshake-only) MODE="handshake-only"; shift ;;
        --kpu-only) MODE="kpu"; shift ;;
        --full) MODE="full"; shift ;;
        --repeat) REPEAT="$2"; shift 2 ;;
        --repeat=*) REPEAT="${1#*=}"; shift ;;
        --max-abs-diff) MAX_ABS_DIFF="$2"; shift 2 ;;
        --max-abs-diff=*) MAX_ABS_DIFF="${1#*=}"; shift ;;
        --min-cosine) MIN_COSINE="$2"; shift 2 ;;
        --min-cosine=*) MIN_COSINE="${1#*=}"; shift ;;
        --kpu-model) KPU_MODEL="$2"; shift 2 ;;
        --kpu-model=*) KPU_MODEL="${1#*=}"; shift ;;
        --kpu-fidelity) KPU_FIDELITY="$2"; shift 2 ;;
        --kpu-fidelity=*) KPU_FIDELITY="${1#*=}"; shift ;;
        --ai2d-fidelity) AI2D_FIDELITY="$2"; shift 2 ;;
        --ai2d-fidelity=*) AI2D_FIDELITY="${1#*=}"; shift ;;
        --no-compare) NO_COMPARE=1; shift ;;
        --perf-report-dir) PERF_REPORT_DIR="$2"; shift 2 ;;
        --perf-report-dir=*) PERF_REPORT_DIR="${1#*=}"; shift ;;
        --perf-label) PERF_LABEL="$2"; shift 2 ;;
        --perf-label=*) PERF_LABEL="${1#*=}"; shift ;;
        --reference-summary) REFERENCE_SUMMARY="$2"; shift 2 ;;
        --reference-summary=*) REFERENCE_SUMMARY="${1#*=}"; shift ;;
        --ai2d-model) AI2D_MODEL="$2"; shift 2 ;;
        --ai2d-model=*) AI2D_MODEL="${1#*=}"; shift ;;
        --ai2d-jobs) AI2D_JOBS="$2"; shift 2 ;;
        --ai2d-jobs=*) AI2D_JOBS="${1#*=}"; shift ;;
        --ai2d-perf-report-dir) AI2D_PERF_REPORT_DIR="$2"; shift 2 ;;
        --ai2d-perf-report-dir=*) AI2D_PERF_REPORT_DIR="${1#*=}"; shift ;;
        --ai2d-perf-label) AI2D_PERF_LABEL="$2"; shift 2 ;;
        --ai2d-perf-label=*) AI2D_PERF_LABEL="${1#*=}"; shift ;;
        --ai2d-reference-summary) AI2D_REFERENCE_SUMMARY="$2"; shift 2 ;;
        --ai2d-reference-summary=*) AI2D_REFERENCE_SUMMARY="${1#*=}"; shift ;;
        --pipeline-perf-report-dir) PIPELINE_PERF_REPORT_DIR="$2"; shift 2 ;;
        --pipeline-perf-report-dir=*) PIPELINE_PERF_REPORT_DIR="${1#*=}"; shift ;;
        --pipeline-perf-label) PIPELINE_PERF_LABEL="$2"; shift 2 ;;
        --pipeline-perf-label=*) PIPELINE_PERF_LABEL="${1#*=}"; shift ;;
        --frames) FRAMES="$2"; shift 2 ;;
        --frames=*) FRAMES="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1 (try --help)" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
case "$REPEAT" in
    ''|*[!0-9]*) die "--repeat expects a positive integer" ;;
esac
[ "$REPEAT" -ge 1 ] || die "--repeat expects a positive integer"
case "$KPU_MODEL" in
    functional|performance) ;;
    *) die "--kpu-model expects functional or performance" ;;
esac
case "$AI2D_MODEL" in
    functional|performance) ;;
    *) die "--ai2d-model expects functional or performance" ;;
esac
validate_fidelity() {
    case "$1" in
        fast|balanced|accurate|functional|analytical|loose|approximate|cycle_accurate) ;;
        *) die "$2 expects fast|balanced|accurate or a level name" ;;
    esac
}
[ -z "$KPU_FIDELITY" ] || validate_fidelity "$KPU_FIDELITY" --kpu-fidelity
[ -z "$AI2D_FIDELITY" ] || validate_fidelity "$AI2D_FIDELITY" --ai2d-fidelity
if [ -n "$KPU_FIDELITY" ]; then
    case "$KPU_FIDELITY" in
        functional|fast) KPU_MODEL=functional ;;
        *) KPU_MODEL=performance ;;
    esac
fi
if [ -n "$AI2D_FIDELITY" ]; then
    case "$AI2D_FIDELITY" in
        functional|fast) AI2D_MODEL=functional ;;
        *) AI2D_MODEL=performance ;;
    esac
fi
case "$AI2D_JOBS" in
    ''|*[!0-9]*) die "--ai2d-jobs expects a positive integer" ;;
esac
[ "$AI2D_JOBS" -ge 1 ] || die "--ai2d-jobs expects a positive integer"
case "$FRAMES" in
    ''|*[!0-9]*) die "--frames expects an integer in 1..16" ;;
esac
[ "$FRAMES" -ge 1 ] && [ "$FRAMES" -le 16 ] || die "--frames expects an integer in 1..16"
case "$NO_COMPARE" in
    0|1) ;;
    *) die "--no-compare is a flag" ;;
esac
if { [ "$KPU_MODEL" = "performance" ] || [ "$AI2D_MODEL" = "performance" ]; } &&
    [ "$NO_COMPARE" -ne 1 ]; then
    die "a performance model does not compute golden outputs; pass --no-compare"
fi
if [ "$AI2D_MODEL" = "performance" ] && [ "$MODE" != "full" ]; then
    die "the performance AI2D model requires --full (the AI2D workload only runs there)"
fi
if { [ -n "$PIPELINE_PERF_REPORT_DIR" ] || [ -n "$PIPELINE_PERF_LABEL" ]; } &&
    { [ "$KPU_MODEL" != "performance" ] || [ "$AI2D_MODEL" != "performance" ]; }; then
    die "the pipeline perf report requires both performance models"
fi
if [ "$FRAMES" -gt 1 ]; then
    [ "$MODE" = "full" ] || die "--frames > 1 requires --full"
    { [ "$KPU_MODEL" = "performance" ] && [ "$AI2D_MODEL" = "performance" ]; } ||
        die "--frames > 1 requires both performance models (the golden compare is single-frame)"
fi

if [ "$MODE" = "handshake-only" ]; then
    probe_args=(--instance "$INSTANCE" --steps "$STEPS" --timeout "$BOOT_TIMEOUT"
        --image "$IMAGE")
    if [ "$BUILD" -eq 0 ]; then
        probe_args+=(--no-build)
    fi
    exec "$ROOT/scripts/tests/k230-probe.sh" "${probe_args[@]}"
fi
harness_args=""
if [ "$MODE" = "full" ]; then
    GOLD="${RHETSIM_K230_AI_GOLD:-$ROOT/software/k230-ai/reference/test.kmodel.gold.full.bin}"
    harness_args="--full"
    if [ "$FRAMES" -gt 1 ]; then
        harness_args+=" --frames $FRAMES"
    fi
fi

[ "$BUILD" -eq 1 ] && "$ROOT/run.sh" build "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_file "$ws/bin/rhetsim-cli"
require_file "$ws/bin/platform.toml"
require_file "$IMAGE"
require_file "$GOLD"
require_file "$GOLD.json"
if [ "$MODE" = "full" ]; then
    require_file "$AI2D_GOLD"
fi
require_file "$ROOT/software/k230-ai/reference/compare.py"

logdir="$ws/logs/k230-ai"
mkdir -p "$logdir"
linux_log="$logdir/k230-ai-linux.log"
rt_log="$logdir/k230-ai-rt.log"
runlog="$logdir/k230-ai-run.log"
scratch="$logdir/k230-ai-scratch.bin"
compare_json="$logdir/k230-ai-compare.json"
report_json="$logdir/k230-ai-report.json"
report_md="$logdir/k230-ai-report.md"

log_msg() { printf '[k230-ai] %s\n' "$*"; }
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

# Extract an integer field from a `k230-kpu:` summary line.
kpu_field() {
    local line="$1" key="$2"
    printf '%s\n' "$line" | sed -n "s/.* ${key}=\([0-9][0-9]*\).*/\1/p" | head -n1
}

log_msg "preparing the official Linux bundle"
linux_bundle="$("$ROOT/scripts/build-k230-image.sh" --image "$IMAGE" | tail -n1)"
for f in fw_payload.bin official-Image official-patched.dtb; do
    require_file "$linux_bundle/$f"
done

log_msg "building the AI harness and the RT-Smart firmware romfs"
harness_romfs="$(HARNESS_ARGS="$harness_args" "$ROOT/scripts/build-k230-ai-harness.sh" | tail -n1)"
require_file "$harness_romfs/bin/harness.elf"
require_file "$harness_romfs/bin/test.kmodel"
require_file "$harness_romfs/bin/init.sh"
rt_bundle="$("$ROOT/scripts/build-k230-rt-smart.sh" --romfs "$harness_romfs" | tail -n1)"
require_file "$rt_bundle/fw_payload.bin"

# The reference tensors are only valid for the exact kmodel they were
# generated from; refuse to compare across model changes silently.
staged_model_sha="$(sha256sum "$harness_romfs/bin/test.kmodel" | awk '{print $1}')"
gold_model_sha="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["model_sha256"])' "$GOLD.json")"
if [ "$staged_model_sha" != "$gold_model_sha" ]; then
    fail "staged kmodel $staged_model_sha does not match the gold reference ($gold_model_sha)"
fi
log_msg "kmodel matches the gold reference ($gold_model_sha)"

declare -a run_hashes=()
declare -a run_reports=()
for ((run = 1; run <= REPEAT; run++)); do
    suffix=""
    if [ "$run" -gt 1 ]; then
        suffix="-r$run"
    fi
    linux_log="$logdir/k230-ai-linux$suffix.log"
    rt_log="$logdir/k230-ai-rt$suffix.log"
    runlog="$logdir/k230-ai-run$suffix.log"
    scratch="$logdir/k230-ai-scratch$suffix.bin"
    perf_dir="${PERF_REPORT_DIR:-$logdir/perf}${suffix}"
    ai2d_perf_dir="${AI2D_PERF_REPORT_DIR:-$logdir/perf}${suffix}"
    pipeline_perf_dir="${PIPELINE_PERF_REPORT_DIR:-$logdir/pipeline}${suffix}"
    rm -f "$scratch"
    rm -rf "$perf_dir" "$ai2d_perf_dir"
    if [ "$KPU_MODEL" = "performance" ] && [ "$AI2D_MODEL" = "performance" ]; then
        rm -rf "$pipeline_perf_dir"
    fi
    log_msg "run $run/$REPEAT: booting Linux (CPU0) and the AI harness firmware (CPU1) steps=$STEPS frames=$FRAMES"
    set +e
    RHETSIM_FIRMWARE="$linux_bundle/fw_payload.bin" \
    RHETSIM_KERNEL="$linux_bundle/official-Image" \
    RHETSIM_DTB="$linux_bundle/official-patched.dtb" \
    RHETSIM_INITRD= \
        timeout "$BOOT_TIMEOUT" "$ROOT/run.sh" start "$INSTANCE" \
        --batch --steps "$STEPS" --sd-image "$IMAGE" \
        --big-core-firmware "$rt_bundle/fw_payload.bin" \
        $(if [ -n "$KPU_FIDELITY" ] || [ -n "$AI2D_FIDELITY" ]; then
            pairs=""
            [ -n "$KPU_FIDELITY" ] && pairs="rhetsim-accel-kpu=$KPU_FIDELITY"
            if [ -n "$AI2D_FIDELITY" ]; then
                pairs="${pairs:+$pairs,}rhetsim-accel-ai2d=$AI2D_FIDELITY"
            fi
            printf -- '--fidelity-for %s' "$pairs"
        else
            printf -- '--k230-kpu-model %s --k230-ai2d-model %s' "$KPU_MODEL" "$AI2D_MODEL"
        fi) \
        $(if [ "$KPU_MODEL" = "performance" ]; then
            printf '%s\n' "--k230-perf-report" "$perf_dir" \
                "--k230-perf-label" "${PERF_LABEL:-ai-$MODE}"
        fi) \
        $(if [ "$AI2D_MODEL" = "performance" ]; then
            printf '%s\n' "--k230-ai2d-perf-report" "$ai2d_perf_dir" \
                "--k230-ai2d-perf-label" "${AI2D_PERF_LABEL:-ai2d-$MODE}"
        fi) \
        $(if [ "$KPU_MODEL" = "performance" ] && [ "$AI2D_MODEL" = "performance" ]; then
            printf '%s\n' "--k230-pipeline-perf-report" "$pipeline_perf_dir" \
                "--k230-pipeline-perf-label" "${PIPELINE_PERF_LABEL:-pipeline-$MODE}" \
                "--k230-pipeline-frames" "$FRAMES"
        fi) \
        $(if [ "$FRAMES" -gt 1 ]; then printf '%s\n' "--k230-ai-stop-at-done"; fi) \
        --uart-log "$linux_log" --aux-uart-log "$rt_log" \
        --dump-mem-bin "0x14000000:0x800000:$scratch" \
        >"$runlog" 2>&1
    rc=$?
    set -e
    if [ "$rc" -ne 0 ]; then
        tail -40 "$runlog" >&2 || true
        tail -40 "$linux_log" >&2 || true
        tail -60 "$rt_log" >&2 || true
        fail "canmv-k230 AI boot failed (run $run, exit $rc)"
    fi

    marker "RT-Smart shell" "msh />" "$rt_log"
    marker "AI harness start" "AI_INIT start" "$rt_log"
    marker "AI model loaded" "AI_BEGIN" "$rt_log"
    marker "AI output table" "AI_BIN" "$rt_log"
    if [ "$MODE" = "full" ]; then
        marker "AI2D output" "AI_AI2D " "$rt_log"
    fi
    marker "AI harness done" "AI_DONE" "$rt_log"
    if grep -aq "AI_ERROR" "$rt_log"; then
        fail "the harness reported AI_ERROR (run $run)"
    fi
    ai_bin_count="$(grep -ac '^AI_BIN ' "$rt_log" || true)"
    [ "$ai_bin_count" = 1 ] || fail "expected one AI_BIN marker, found $ai_bin_count (run $run)"
    ai_done_count="$(grep -ac '^AI_DONE' "$rt_log" || true)"
    [ "$ai_done_count" = 1 ] || fail "expected one AI_DONE marker, found $ai_done_count (run $run)"
    if [ "$FRAMES" -gt 1 ]; then
        # The performance KPU does not compute outputs, so output buffers hold
        # runtime leftovers; the per-frame invariant is the AI2D input tensor.
        mapfile -d '' -t frame_blocks < <(awk '
            /^AI_FRAME / { if (seen) printf "%s", block "\0"; block=""; seen=1; next }
            /^AI_(IN|AI2D) / { sub(/ phys=0x[0-9a-f]+/, ""); block = block $0 "\n" }
            END { if (seen) printf "%s", block "\0" }' "$rt_log")
        [ "${#frame_blocks[@]}" -eq "$FRAMES" ] ||
            fail "expected $FRAMES AI_FRAME blocks, found ${#frame_blocks[@]} (run $run)"
        for ((frame = 1; frame < FRAMES; frame++)); do
            [ "${frame_blocks[$frame]}" = "${frame_blocks[0]}" ] ||
                fail "frame $frame AI2D input markers differ from frame 0 (run $run)"
        done
        outputs="$(sed -n 's/.* outputs=\([0-9][0-9]*\).*/\1/p' "$rt_log" | head -n1)"
        [ -n "$outputs" ] || fail "missing outputs count in AI_BEGIN (run $run)"
        ai_out_count="$(grep -ac '^AI_OUT ' "$rt_log" || true)"
        expected_out=$((outputs * FRAMES))
        [ "$ai_out_count" = "$expected_out" ] ||
            fail "expected $expected_out AI_OUT markers ($outputs per frame), found $ai_out_count (run $run)"
        log_msg "ok: $FRAMES frames with identical AI2D inputs and $outputs outputs each"
    fi
    # CPU0 boots the official rootfs in parallel. Its first-boot ssh-keygen
    # exercises the user-mode ISA even though this test only inspects the AI
    # console, so keep the illegal-instruction regression check here too.
    if grep -aq "unhandled signal 4" "$linux_log"; then
        fail "user-mode illegal instruction in the official rootfs (run $run, see $linux_log)"
    fi
    if grep -aq "\[K230_POWER\]:Error" "$linux_log"; then
        fail "power-domain failure in the Linux log (run $run, see $linux_log)"
    fi
    if grep -aq "\[ERROR K230_CLK\]" "$linux_log"; then
        fail "clock failure in the Linux log (run $run, see $linux_log)"
    fi
    require_file "$scratch"
    sim_log="$ws/logs/latest/sim.log"
    require_file "$sim_log"
    report_blob=""
    kpu_line="$(grep -a 'k230-kpu: model=' "$sim_log" | tail -n1 || true)"
    [ -n "$kpu_line" ] || fail "missing k230-kpu summary in $sim_log (run $run)"
    if [ "$KPU_MODEL" = "functional" ]; then
        ref="${REFERENCE_SUMMARY:-$logdir/k230-kpu-functional.txt}"
        mkdir -p "$(dirname "$ref")"
        printf '%s\n' "$kpu_line" > "$ref"
        REFERENCE_SUMMARY="$ref"
        log_msg "functional KPU summary: $(printf '%s' "$kpu_line" | sed 's/^.*k230-kpu: //')"
    else
        require_file "$perf_dir/k230-perf.json"
        require_file "$perf_dir/k230-perf.md"
        [ -n "$REFERENCE_SUMMARY" ] && [ -f "$REFERENCE_SUMMARY" ] ||
            fail "performance mode requires --reference-summary from a functional run"
        ref_line="$(cat "$REFERENCE_SUMMARY")"
        perf_jobs="$(kpu_field "$kpu_line" jobs)"
        ref_jobs="$(kpu_field "$ref_line" jobs)"
        perf_steps="$(kpu_field "$kpu_line" kpu_steps)"
        ref_steps="$(kpu_field "$ref_line" kpu_steps)"
        perf_failed="$(kpu_field "$kpu_line" failed_jobs)"
        [ "$perf_failed" = "0" ] || fail "performance KPU failed $perf_failed job(s) (run $run)"
        expect_jobs=$((ref_jobs * FRAMES))
        expect_steps=$((ref_steps * FRAMES))
        [ "$perf_jobs" = "$expect_jobs" ] ||
            fail "performance jobs $perf_jobs != functional jobs $ref_jobs x$FRAMES = $expect_jobs (run $run)"
        [ "$perf_steps" = "$expect_steps" ] ||
            fail "performance kpu_steps $perf_steps != functional kpu_steps $ref_steps x$FRAMES = $expect_steps (run $run)"
        log_msg "cross-model: jobs=$perf_jobs kpu_steps=$perf_steps match the functional run x$FRAMES"
        report_blob+="$(cat "$perf_dir/k230-perf.json")"
    fi
    ai2d_line="$(grep -a 'k230-ai2d: model=' "$sim_log" | tail -n1 || true)"
    [ -n "$ai2d_line" ] || fail "missing k230-ai2d summary in $sim_log (run $run)"
    if [ "$AI2D_MODEL" = "functional" ]; then
        ai2d_ref="${AI2D_REFERENCE_SUMMARY:-$logdir/k230-ai2d-functional.txt}"
        mkdir -p "$(dirname "$ai2d_ref")"
        printf '%s\n' "$ai2d_line" > "$ai2d_ref"
        AI2D_REFERENCE_SUMMARY="$ai2d_ref"
        log_msg "functional AI2D summary: $(printf '%s' "$ai2d_line" | sed 's/^.*k230-ai2d: //')"
    else
        require_file "$ai2d_perf_dir/k230-ai2d-perf.json"
        require_file "$ai2d_perf_dir/k230-ai2d-perf.md"
        [ -n "$AI2D_REFERENCE_SUMMARY" ] && [ -f "$AI2D_REFERENCE_SUMMARY" ] ||
            fail "performance AI2D mode requires --ai2d-reference-summary from a functional run"
        ai2d_ref_line="$(cat "$AI2D_REFERENCE_SUMMARY")"
        ai2d_jobs="$(kpu_field "$ai2d_line" jobs)"
        ai2d_ref_jobs="$(kpu_field "$ai2d_ref_line" jobs)"
        ai2d_failed="$(kpu_field "$ai2d_line" failed_jobs)"
        [ "$ai2d_failed" = "0" ] || fail "performance AI2D failed $ai2d_failed job(s) (run $run)"
        expect_ai2d_jobs=$((AI2D_JOBS * FRAMES))
        [ "$ai2d_jobs" = "$expect_ai2d_jobs" ] ||
            fail "performance AI2D ran $ai2d_jobs jobs, expected $expect_ai2d_jobs (run $run)"
        [ "$ai2d_jobs" = "$((ai2d_ref_jobs * FRAMES))" ] ||
            fail "performance AI2D jobs $ai2d_jobs != functional jobs $ai2d_ref_jobs x$FRAMES (run $run)"
        for field in output_pixels pad_pixels taps src_bytes dst_bytes dma_reads dma_writes; do
            perf_value="$(kpu_field "$ai2d_line" "$field")"
            ref_value="$(kpu_field "$ai2d_ref_line" "$field")"
            expect_value=$((ref_value * FRAMES))
            [ "$perf_value" = "$expect_value" ] ||
                fail "performance AI2D $field $perf_value != functional $ref_value x$FRAMES = $expect_value (run $run)"
        done
        log_msg "cross-model AI2D: jobs=$ai2d_jobs work matches the functional run x$FRAMES"
        report_blob+="$(cat "$ai2d_perf_dir/k230-ai2d-perf.json")"
    fi
    if [ "$KPU_MODEL" = "performance" ] && [ "$AI2D_MODEL" = "performance" ]; then
        require_file "$pipeline_perf_dir/k230-pipeline-perf.json"
        require_file "$pipeline_perf_dir/k230-pipeline-perf.md"
        pipeline_line="$(grep -a 'k230-pipeline: model=' "$sim_log" | tail -n1 || true)"
        [ -n "$pipeline_line" ] || fail "missing k230-pipeline summary in $sim_log (run $run)"
        pipeline_ai2d_jobs="$(kpu_field "$pipeline_line" ai2d_jobs)"
        pipeline_kpu_jobs="$(kpu_field "$pipeline_line" kpu_jobs)"
        pipeline_frames="$(kpu_field "$pipeline_line" frames)"
        [ "$pipeline_frames" = "$FRAMES" ] ||
            fail "pipeline frames $pipeline_frames != $FRAMES (run $run)"
        [ "$pipeline_ai2d_jobs" = "$ai2d_jobs" ] ||
            fail "pipeline ai2d_jobs $pipeline_ai2d_jobs != stage $ai2d_jobs (run $run)"
        [ "$pipeline_kpu_jobs" = "$perf_jobs" ] ||
            fail "pipeline kpu_jobs $pipeline_kpu_jobs != stage $perf_jobs (run $run)"
        log_msg "pipeline: $(printf '%s' "$pipeline_line" | sed 's/^.*k230-pipeline: //')"
        report_blob+="$(cat "$pipeline_perf_dir/k230-pipeline-perf.json")"
    fi
    run_reports+=("$report_blob")
    run_hashes+=("$(grep -aE '^AI_(IN|AI2D|OUT) ' "$rt_log" |
        sed -E 's/ phys=0x[0-9a-f]+//')")
done

deterministic=true
for ((run = 1; run < REPEAT; run++)); do
    if [ "${run_hashes[$run]}" != "${run_hashes[0]}" ]; then
        deterministic=false
    fi
    if [ "$KPU_MODEL" = "performance" ] || [ "$AI2D_MODEL" = "performance" ]; then
        if [ "${run_reports[$run]}" != "${run_reports[0]}" ]; then
            deterministic=false
        fi
    fi
done
if [ "$deterministic" != true ]; then
    fail "repeated runs produced different tensor hashes or perf reports"
fi
if [ "$REPEAT" -gt 1 ]; then
    log_msg "deterministic across $REPEAT runs (tensors and perf report)"
fi

count="$(grep -ac '^AI_OUT ' "$rt_log" || true)"
[ "$count" -gt 0 ] || fail "no AI_OUT markers in $rt_log"
log_msg "guest produced $count output tensors"

if [ "$NO_COMPARE" -ne 0 ]; then
    log_msg "golden compare skipped (no-compare mode)"
    log_msg "PASS canmv-k230 AI workload (kpu=$KPU_MODEL ai2d=$AI2D_MODEL frames=$FRAMES, golden compare skipped)"
    exit 0
fi

log_msg "comparing against $GOLD"
set +e
compare_args=(--scratch "$scratch" --gold "$GOLD"
    --max-abs-diff "$MAX_ABS_DIFF" --min-cosine "$MIN_COSINE"
    --report "$compare_json")
if [ "$MODE" = "full" ]; then
    compare_args+=(--ai2d-gold "$AI2D_GOLD")
fi
python3 "$ROOT/software/k230-ai/reference/compare.py" "${compare_args[@]}" >/dev/null
compare_rc=$?
set -e
if [ ! -f "$compare_json" ]; then
    fail "compare.py did not produce $compare_json"
fi

python3 - "$compare_json" "$report_json" "$report_md" "$GOLD" "$rt_log" \
    "$scratch" "$count" "$MODE" "$REPEAT" "$deterministic" <<'PY'
import json
import sys

compare_path, report_json, report_md, gold, rt_log, scratch, count, mode, runs, deterministic = sys.argv[1:]
with open(compare_path) as f:
    compare = json.load(f)
report = {
    "schema": "rhetsim-k230-ai-v1",
    "mode": mode,
    "runs": int(runs),
    "deterministic": deterministic == "true",
    "pass": bool(compare.get("pass")) and deterministic == "true",
    "guest_outputs": int(count),
    "gold": gold,
    "logs": {"rt": rt_log, "scratch": scratch},
    "compare": compare,
}
with open(report_json, "w") as f:
    json.dump(report, f, indent=2, sort_keys=True)
    f.write("\n")

mode_text = (
    "deterministic 720x1280x3 -> AI2D (tf_bilinear half_pixel, pad 70) -> model.run"
    if mode == "full"
    else "deterministic input -> model.run"
)
lines = [
    "# K230 AI still-image report",
    "",
    f"- result: **{'PASS' if report['pass'] else 'FAIL'}**",
    f"- mode: {mode} ({mode_text})",
    f"- guest output tensors: {count}",
    f"- runs: {runs} (tensor hashes {'identical' if deterministic == 'true' else 'DIFFER'})",
    f"- gold reference: `{gold}`",
    "",
    "| # | shape | bytes | max abs diff | cosine | exact | pass |",
    "|---|-------|-------|--------------|--------|-------|------|",
]
for item in compare.get("outputs", []):
    g = item.get("guest", {})
    shape = "x".join(str(d) for d in g.get("shape", []))
    mad = item.get("max_abs_diff")
    cos = item.get("cosine")
    lines.append(
        "| {} | {} | {} | {} | {} | {} | {} |".format(
            item.get("index"),
            shape,
            g.get("bytes"),
            f"{mad:.6g}" if mad is not None else "-",
            f"{cos:.9f}" if cos is not None else "-",
            item.get("exact", item.get("guest", {}).get("fnv1a") == item.get("gold", {}).get("fnv1a")),
            "yes" if item.get("pass") else "no",
        )
    )
if "ai2d" in compare:
    a = compare["ai2d"]
    lines += [
        "",
        f"- AI2D output: {a.get('guest_bytes', '-')} bytes, "
        f"{'byte-identical to the vendor engine' if a.get('exact') else 'MISMATCH'}",
    ]
inputs = compare.get("inputs", [])
if inputs:
    lines += [
        "",
        f"- input: {inputs[0]['guest']['dtype_name']} "
        f"{'x'.join(str(d) for d in inputs[0]['guest']['shape'])}, "
        f"{'byte-identical' if inputs[0].get('exact') else 'MISMATCH'}",
    ]
lines += [
    "",
    f"- tolerance: max abs diff {compare['tolerance']['max_abs_diff']}, "
    f"cosine {compare['tolerance']['min_cosine']}",
    "",
]
with open(report_md, "w") as f:
    f.write("\n".join(lines))
print("\n".join(lines))
PY

if [ "$compare_rc" -ne 0 ]; then
    fail "tensor comparison failed (see $report_md)"
fi
log_msg "report: $report_json"
if [ "$MODE" = "full" ]; then
    log_msg "PASS canmv-k230 K3.2/K3.3 AI2D + KPU still-image inference"
else
    log_msg "PASS canmv-k230 K3.3 KPU still-image inference"
fi
