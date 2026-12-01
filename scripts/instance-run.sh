#!/usr/bin/env bash
# Run an instance. Root run.sh delegates here.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/tmux.sh
source "$ROOT/scripts/lib/tmux.sh"

ORIGINAL_ARGS=("$@")
INSTANCE="${RHETSIM_INSTANCE:-$DEFAULT_INSTANCE}"
RUN_ID=""
NO_LOCK=0
WAIT_LOCK=0
PASSTHROUGH=()
SCENARIO=""
BOOT_MODE="${RHETSIM_BOOT:-}"
boot_mode=""
distro_args=()
run_args=()

usage() {
    cat <<EOF
usage: ./run.sh start [--instance NAME] [--platform|--distro] [--run-id ID] [--wait|--no-lock] [simulator args...]

Instance selection:
  --instance NAME   Instance to run (default: $DEFAULT_INSTANCE, env RHETSIM_INSTANCE)
  --scenario NAME   x86-kvm scenario to boot (default: instance.toml [run] scenario)
  --run-id ID       Use a specific run id (default: UTC timestamp)
  --wait            Wait for an already-running instance to finish
  --no-lock         Do not take the per-instance run lock
  --platform        Boot the built platform kernel/initramfs
  --distro          Boot the distribution image/kernel declared in [distro]

Everything else is passed to rhetsim-cli, e.g. --batch, --steps N, --trace ...,
--no-jit, --log-level debug.

The boot mode comes from config/instance.toml ([run] boot, default "platform");
--platform/--distro (or RHETSIM_BOOT) override it. In distro mode the run uses
[distro] image/kernel/initrd/memory/fdt_addr/append unless the corresponding
simulator flag or RHETSIM_* override is given, and build materializes the
matching OpenSBI variant as bin/fw_jump.distro.bin.

The platform profile comes from config/instance.toml ([platform] profile) and
build materializes its manifest and DTB in bin/. Artifacts come from
workspace/instances/<name>/bin; override with RHETSIM_BIN, RHETSIM_MANIFEST,
RHETSIM_FIRMWARE, RHETSIM_KERNEL, RHETSIM_INITRD, RHETSIM_DTB.
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --scenario) SCENARIO="$2"; shift 2 ;;
        --scenario=*) SCENARIO="${1#*=}"; shift ;;
        --run-id) RUN_ID="$2"; shift 2 ;;
        --run-id=*) RUN_ID="${1#*=}"; shift ;;
        --wait) WAIT_LOCK=1; shift ;;
        --no-lock) NO_LOCK=1; shift ;;
        --platform) BOOT_MODE=platform; shift ;;
        --distro) BOOT_MODE=distro; shift ;;
        --help|-h) usage; exit 0 ;;
        *) PASSTHROUGH+=("$1"); shift ;;
    esac
done

case "$BOOT_MODE" in
    ""|platform|distro) ;;
    *) die "invalid boot mode '$BOOT_MODE' (expected platform or distro)" ;;
esac

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
[ -d "$ws" ] || die "instance '$INSTANCE' not found; run scripts/instance-create.sh $INSTANCE"
load_instance_env "$INSTANCE"

machine_type="$(instance_machine_type "$INSTANCE")"
if [ "$machine_type" = "x86-kvm" ] && [ "$BOOT_MODE" = "distro" ]; then
    die "--distro is only supported for RISC-V instances"
fi
if [ "$machine_type" = "x86-kvm" ] &&
    [ "$(instance_machine_tmux "$INSTANCE")" != "false" ] &&
    [ "${RHETSIM_NO_TMUX:-0}" != "1" ] && [ -t 1 ]; then
    has_batch=0
    for a in "${PASSTHROUGH[@]}"; do
        [ "$a" = "--batch" ] && has_batch=1
    done
    if [ "$has_batch" -eq 0 ]; then
        if tmux_bin="$(resolve_tmux 2>/dev/null)"; then
            exec "$ROOT/scripts/instance-x86-tmux.sh" "$INSTANCE" "${ORIGINAL_ARGS[@]}"
        else
            warn "tmux not found; run scripts/install-tmux-local.sh or install tmux; starting without split view"
        fi
    fi
fi
profile=""
if [ "$machine_type" = "x86-kvm" ]; then
    mkdir -p "$ws/run"
    if [ ! -p "$ws/run/inner-uart.in" ]; then
        rm -f "$ws/run/inner-uart.in"
        mkfifo "$ws/run/inner-uart.in" 2>/dev/null || true
    fi
    scenario="${SCENARIO:-$(instance_run_scenario "$INSTANCE")}"
    BIN="${RHETSIM_BIN:-$ws/bin/rhetsim-cli}"
    if [ -n "${RHETSIM_MANIFEST:-}" ]; then
        MANIFEST="$RHETSIM_MANIFEST"
    else
        MANIFEST="$ws/bin/scenarios/$scenario.toml"
    fi
    require_file "$BIN"
    require_file "$MANIFEST"
    [ -x "$BIN" ] || die "simulator is not executable: $BIN"
else
    [ -z "$SCENARIO" ] || die "--scenario is only supported by x86-kvm instances"
    profile="$(instance_platform_profile "$INSTANCE")"
    platform_stem "$profile" >/dev/null
    manifest_name="$(instance_platform_manifest_name "$INSTANCE")"
    dtb_name="$(instance_platform_dtb_name "$INSTANCE")"

    BIN="${RHETSIM_BIN:-$ws/bin/rhetsim-cli}"
    # build materializes the selected profile in bin/; older instances still have
    # their manifest under config/. An explicit RHETSIM_MANIFEST is always honored.
    if [ -n "${RHETSIM_MANIFEST:-}" ]; then
        MANIFEST="$RHETSIM_MANIFEST"
    elif [ -f "$ws/bin/$manifest_name" ]; then
        MANIFEST="$ws/bin/$manifest_name"
    else
        MANIFEST="$ws/config/$manifest_name"
    fi
    boot_mode="$BOOT_MODE"
    if [ -z "$boot_mode" ]; then
        boot_mode="$(instance_run_boot "$INSTANCE")"
    fi
    case "$boot_mode" in
        platform|distro) ;;
        *) die "invalid boot mode '$boot_mode' (expected platform or distro)" ;;
    esac

    # [run] max_reboots is a default; an explicit simulator flag wins.
    has_reboots=0
    for a in "${PASSTHROUGH[@]}"; do
        case "$a" in
            --max-reboots|--max-reboots=*) has_reboots=1 ;;
        esac
    done
    max_reboots="$(instance_run_max_reboots "$INSTANCE")"
    if [ "$has_reboots" -eq 0 ] && [ -n "$max_reboots" ]; then
        run_args+=(--max-reboots "$max_reboots")
    fi

    # [net] selects one NIC on virtio-mmio or virtio-pci; any explicit NIC flag
    # on the command line disables the configured default.
    has_net=0
    for a in "${PASSTHROUGH[@]}"; do
        case "$a" in
            --virtio-net|--virtio-net=*|--pci-virtio-net|--pci-virtio-net=*) has_net=1 ;;
            --net-backend|--net-backend=*|--pci-net-backend|--pci-net-backend=*) has_net=1 ;;
        esac
    done
    net_backend="$(instance_net_backend "$INSTANCE")"
    if [ "$has_net" -eq 0 ] && [ -n "$net_backend" ]; then
        net_transport="$(instance_net_transport "$INSTANCE")"
        case "$net_transport" in
            mmio) run_args+=(--virtio-net --net-backend "$net_backend") ;;
            pci) run_args+=(--pci-virtio-net --pci-net-backend "$net_backend") ;;
            *) die "invalid [net] transport '$net_transport' (expected mmio or pci)" ;;
        esac
    fi

    if [ "$boot_mode" = "distro" ]; then
        distro_image="$(instance_distro_get "$INSTANCE" image)"
        distro_kernel="$(instance_distro_get "$INSTANCE" kernel)"
        distro_initrd="$(instance_distro_get "$INSTANCE" initrd)"
        distro_memory="$(instance_distro_get "$INSTANCE" memory 2G)"
        distro_fdt_addr="$(instance_distro_get "$INSTANCE" fdt_addr 0x90000000)"
        distro_append="$(instance_distro_get "$INSTANCE" append "console=ttyS0 earlycon=sbi root=/dev/vda1 rw rootwait init=/bin/bash")"
        distro_transport="$(instance_distro_transport "$INSTANCE")"
        case "$distro_transport" in
            mmio) disk_flag="--virtio-blk" ;;
            pci) disk_flag="--pci-virtio-blk" ;;
            *) die "invalid [distro] transport '$distro_transport' (expected mmio or pci)" ;;
        esac
        [ -n "$distro_image" ] || die "instance '$INSTANCE' selects boot=distro but [distro] image is empty"
        [ -n "$distro_kernel" ] || die "instance '$INSTANCE' selects boot=distro but [distro] kernel is empty"

        FIRMWARE="${RHETSIM_FIRMWARE:-$ws/bin/fw_jump.distro.bin}"
        KERNEL="${RHETSIM_KERNEL:-$distro_kernel}"
        # fdt_addr is compiled into the firmware; refuse a stale build.
        if [ -z "${RHETSIM_FIRMWARE:-}" ]; then
            fw_real="$(readlink -f "$FIRMWARE" 2>/dev/null || true)"
            fw_manifest="$(dirname "$fw_real")/manifest.txt"
            if [ -n "$fw_real" ] && [ -f "$fw_manifest" ]; then
                built_fdt="$(sed -n 's/^fw_jump_fdt_addr=//p' "$fw_manifest" | head -n1)"
                if [ -n "$built_fdt" ] && [ "$built_fdt" != "$distro_fdt_addr" ]; then
                    die "fw_jump.distro.bin was built with FW_JUMP_FDT_ADDR=$built_fdt but [distro] fdt_addr=$distro_fdt_addr; run ./run.sh build $INSTANCE"
                fi
            fi
        fi
        # An explicitly empty RHETSIM_INITRD boots without an initrd.
        if [ -n "${RHETSIM_INITRD+x}" ]; then
            INITRD="$RHETSIM_INITRD"
        else
            INITRD="$distro_initrd"
        fi

        # [distro] values are defaults; explicit simulator flags win.
        has_memory=0 has_disk=0 has_dtb=0 has_append=0
        for a in "${PASSTHROUGH[@]}"; do
            case "$a" in
                --memory|--memory=*|-m|-m=*) has_memory=1 ;;
                --virtio-blk|--virtio-blk=*|--pci-virtio-blk|--pci-virtio-blk=*) has_disk=1 ;;
                --dtb-addr|--dtb-addr=*) has_dtb=1 ;;
                --append|--append=*|-append) has_append=1 ;;
            esac
        done
        [ "$has_memory" -eq 1 ] || distro_args+=(--memory "$distro_memory")
        [ "$has_disk" -eq 1 ] || distro_args+=("$disk_flag" "$distro_image")
        [ "$has_dtb" -eq 1 ] || distro_args+=(--dtb-addr "$distro_fdt_addr")
        [ "$has_append" -eq 1 ] || distro_args+=(--append "$distro_append")
    else
        FIRMWARE="${RHETSIM_FIRMWARE:-$ws/bin/fw_jump.bin}"
        KERNEL="${RHETSIM_KERNEL:-$ws/bin/Image}"
        # An explicitly empty RHETSIM_INITRD boots without an initrd (for
        # distribution kernels with built-in virtio/ext4 that mount the root disk).
        INITRD="${RHETSIM_INITRD-$ws/bin/initramfs.cpio}"
    fi
    DTB="${RHETSIM_DTB:-$ws/bin/$dtb_name}"

    # Refuse to boot a stale platform selection; explicit overrides are allowed.
    built_profile="$(instance_built_profile "$INSTANCE")"
    if [ -n "$built_profile" ] && [ "$built_profile" != "$profile" ] &&
        [ -z "${RHETSIM_MANIFEST:-}" ] && [ -z "${RHETSIM_DTB:-}" ]; then
        die "instance '$INSTANCE' was built for profile '$built_profile' but config selects '$profile'; run ./run.sh build $INSTANCE"
    fi

    for f in "$BIN" "$MANIFEST" "$FIRMWARE" "$KERNEL" "$DTB"; do
        require_file "$f"
    done
    [ -z "$INITRD" ] || require_file "$INITRD"
    if [ "$boot_mode" = "distro" ]; then
        require_file "$distro_image"
    fi
    [ -x "$BIN" ] || die "simulator is not executable: $BIN"
fi

if [ "$NO_LOCK" -eq 0 ]; then
    exec 9>"$ws/run/lock"
    if [ "$WAIT_LOCK" -eq 1 ]; then
        flock 9
    else
        flock -n 9 || die "instance '$INSTANCE' is already running (use --wait or --no-lock)"
    fi
fi

RUN_ID="${RUN_ID:-$(new_run_id)}"
session="$ws/run/sessions/$RUN_ID"
logdir="$ws/logs/$RUN_ID"
mkdir -p "$session" "$logdir"
ln -sfn "$RUN_ID" "$ws/logs/latest"

cd "$ROOT"

batch=0
for a in "${PASSTHROUGH[@]}"; do
    [ "$a" = "--batch" ] && batch=1
done

if [ "$machine_type" = "x86-kvm" ]; then
    cmd=("$BIN" "$MANIFEST" -nographic --time "$(instance_run_time_ns "$INSTANCE")")
else
    cmd=("$BIN" "$MANIFEST" --firmware "$FIRMWARE" --kernel "$KERNEL" --dtb "$DTB")
    [ -z "$INITRD" ] || cmd+=(--initrd "$INITRD")
    [ ${#distro_args[@]} -eq 0 ] || cmd+=("${distro_args[@]}")
    [ ${#run_args[@]} -eq 0 ] || cmd+=("${run_args[@]}")
    if [ "$batch" -eq 1 ]; then
        has_uart=0 has_logfile=0 has_trace=0 has_tracefile=0
        for a in "${PASSTHROUGH[@]}"; do
            case "$a" in
                --uart-log|--uart-log=*) has_uart=1 ;;
                --log-file|--log-file=*) has_logfile=1 ;;
                --trace-file|--trace-file=*) has_tracefile=1 ;;
                --trace|--trace=*) has_trace=1 ;;
            esac
        done
        [ "$has_uart" -eq 0 ] && cmd+=(--uart-log "$logdir/uart.log")
        [ "$has_logfile" -eq 0 ] && cmd+=(--log-file "$logdir/sim.log")
        [ "$has_trace" -eq 1 ] && [ "$has_tracefile" -eq 0 ] && cmd+=(--trace-file "$logdir/trace.log")
    fi
fi

if [ -n "${RHETSIM_ARGS:-}" ]; then
    read -r -a extra_args <<< "$RHETSIM_ARGS"
    cmd+=("${extra_args[@]}")
fi
if [ "$machine_type" = "x86-kvm" ]; then
    # --batch selects the runner's log redirection; it is not a manifest-mode
    # simulator option.
    filtered=()
    for a in "${PASSTHROUGH[@]}"; do
        [ "$a" = "--batch" ] || filtered+=("$a")
    done
    cmd+=("${filtered[@]}")
else
    cmd+=("${PASSTHROUGH[@]}")
fi

python3 - "$session/run.json" "$INSTANCE" "$RUN_ID" "$ROOT" "${cmd[@]}" <<'PY'
import datetime
import json
import sys

path, instance, run_id, cwd, *argv = sys.argv[1:]
payload = {
    "instance": instance,
    "run_id": run_id,
    "cwd": cwd,
    "argv": argv,
    "batch": "--batch" in argv,
    "started_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
}
with open(path, "w", encoding="utf-8") as f:
    json.dump(payload, f, indent=2)
    f.write("\n")
PY

if [ "$machine_type" = "x86-kvm" ]; then
    log "instance=$INSTANCE machine=x86-kvm scenario=$scenario run_id=$RUN_ID"
else
    effective_profile="$profile"
    if [ -n "${RHETSIM_MANIFEST:-}" ] || [ -n "${RHETSIM_DTB:-}" ]; then
        effective_profile="override"
    fi
    log "instance=$INSTANCE profile=$effective_profile boot=$boot_mode run_id=$RUN_ID"
    if [ "$batch" -eq 1 ]; then
        log "uart log: $logdir/uart.log"
    fi
fi

set +e
if [ "$machine_type" = "x86-kvm" ] && [ "$batch" -eq 1 ]; then
    "${cmd[@]}" > "$logdir/uart.log" 2> "$logdir/sim.log"
else
    "${cmd[@]}"
fi
rc=$?
set -e

python3 - "$session/run.json" "$rc" <<'PY'
import datetime
import json
import sys

path, code = sys.argv[1], int(sys.argv[2])
with open(path, encoding="utf-8") as f:
    payload = json.load(f)
payload["exit_code"] = code
payload["ended_at"] = datetime.datetime.now(datetime.timezone.utc).isoformat()
with open(path, "w", encoding="utf-8") as f:
    json.dump(payload, f, indent=2)
    f.write("\n")
PY

if [ "$rc" -ne 0 ]; then
    warn "simulator exited with code $rc"
    if [ "$batch" -eq 1 ]; then
        warn "see $logdir/uart.log and $logdir/sim.log"
    fi
fi
exit "$rc"
