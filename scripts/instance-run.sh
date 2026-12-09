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
NO_BIG_CORE=0
DC1=0
PRINT_MANIFEST_ONLY=0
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
  --no-big-core     Do not load the configured big-core firmware (K230 K1)
  --platform        Boot the built platform kernel/initramfs
  --distro          Boot the distribution image/kernel declared in [distro]
  --dc1             Emit the v2 host/DPU domain manifest (distro + inner OS)
  --print-manifest-only  Write the run manifest and print its path, do not boot

Everything else is passed to rhetsim-cli, e.g. --batch, --steps N, --trace ...,
--no-jit, --log-level debug.

The boot mode comes from config/instance.toml ([run] boot, default "platform");
--platform/--distro (or RHETSIM_BOOT) override it. RISC-V distro boots use
[distro] image/kernel/initrd/memory/fdt_addr/append unless a simulator flag or
RHETSIM_* override replaces them, and build materializes the matching OpenSBI
variant as bin/fw_jump.distro.bin. The x86 distro path materializes a run
manifest from [distro] image/kernel/initrd/memory/append, or boots a UEFI
firmware image when [distro] firmware is set (the disk then supplies its own
bootloader); RHETSIM_MANIFEST replaces that manifest entirely.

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
        --no-big-core) NO_BIG_CORE=1; shift ;;
        --platform) BOOT_MODE=platform; shift ;;
        --distro) BOOT_MODE=distro; shift ;;
        --dc1) DC1=1; shift ;;
        --print-manifest-only) PRINT_MANIFEST_ONLY=1; shift ;;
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
big_core="$(instance_run_big_core "$INSTANCE")"
if [ "$machine_type" = "x86-kvm" ]; then
    export RHETSIM_RISCV_SOC_FIRMWARE="${RHETSIM_RISCV_SOC_FIRMWARE:-$ROOT/software/hetero/firmware/hetero.bin}"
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

# K230 dual-console view: CPU0 Linux on UART0, CPU1 RT-Smart on UART3.
if [ "$machine_type" != "x86-kvm" ] && [ "$NO_BIG_CORE" -eq 0 ] &&
    [ -n "$big_core" ] && [ "${RHETSIM_NO_TMUX:-0}" != "1" ] && [ -t 1 ]; then
    has_batch=0
    for a in "${PASSTHROUGH[@]}"; do
        [ "$a" = "--batch" ] && has_batch=1
    done
    if [ "$has_batch" -eq 0 ]; then
        if tmux_bin="$(resolve_tmux 2>/dev/null)"; then
            exec "$ROOT/scripts/instance-k230-tmux.sh" "$INSTANCE" "${ORIGINAL_ARGS[@]}"
        else
            warn "tmux not found; starting with the Linux console only"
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
    boot_mode="$BOOT_MODE"
    if [ -z "$boot_mode" ]; then
        boot_mode="$(instance_run_boot "$INSTANCE")"
    fi
    case "$boot_mode" in
        platform|distro) ;;
        *) die "invalid boot mode '$boot_mode' (expected platform or distro)" ;;
    esac
    if [ -n "${RHETSIM_MANIFEST:-}" ]; then
        MANIFEST="$RHETSIM_MANIFEST"
    elif [ "$boot_mode" = "distro" ]; then
        [ -z "$SCENARIO" ] ||
            die "--scenario selects a built x86 scenario; use --platform to boot it"
        MANIFEST="" # materialized from [distro] after the run session exists
    else
        MANIFEST="$ws/bin/scenarios/$scenario.toml"
    fi
    if [ "$boot_mode" = "distro" ] && [ -z "${RHETSIM_MANIFEST:-}" ]; then
        distro_image="$(instance_distro_get "$INSTANCE" image)"
        distro_kernel="$(instance_distro_get "$INSTANCE" kernel)"
        distro_initrd="$(instance_distro_get "$INSTANCE" initrd)"
        distro_firmware="$(instance_distro_get "$INSTANCE" firmware)"
        distro_memory="$(instance_distro_get "$INSTANCE" memory 2G)"
        distro_iommu="$(instance_distro_get "$INSTANCE" iommu)"
        distro_dpu_inner_os="$(instance_distro_get "$INSTANCE" dpu_inner_os)"
        distro_dpu_virtio="$(instance_distro_get "$INSTANCE" dpu_virtio inner)"
        distro_append="$(instance_distro_get "$INSTANCE" append "console=ttyS0 console=hvc0 root=/dev/vda rw init=/bin/bash")"
        distro_net="$(instance_net_backend "$INSTANCE")"
        [ -n "$distro_image" ] || die "boot=distro requires [distro] image"
        require_file "$distro_image"
        distro_image="$(instance_stage_distro_image "$ws" "$distro_image")"
        if [ -n "$distro_firmware" ]; then
            require_file "$distro_firmware"
        else
            [ -n "$distro_kernel" ] ||
                die "boot=distro requires [distro] kernel or [distro] firmware"
            require_file "$distro_kernel"
            [ -z "$distro_initrd" ] || require_file "$distro_initrd"
        fi
        dpu_inner_os=""
        dpu_uart_log=""
        dpu_uart_input=""
        if [ -n "$distro_dpu_inner_os" ]; then
            case "$distro_dpu_inner_os" in
                /*) dpu_inner_os="$distro_dpu_inner_os" ;;
                *) dpu_inner_os="$ws/bin/inner-os/$distro_dpu_inner_os" ;;
            esac
            [ -d "$dpu_inner_os" ] ||
                die "DPU inner OS bundle not found: $dpu_inner_os (run ./run.sh build $INSTANCE)"
            case "$distro_dpu_virtio" in
                ""|inner|blk|virtio_blk|none) ;;
                *) die "invalid [distro] dpu_virtio '$distro_dpu_virtio' (expected inner, blk or none)" ;;
            esac
            dpu_uart_log="$ws/logs/inner-uart.log"
            dpu_uart_input="$ws/run/inner-uart.in"
            mkdir -p "$ws/logs" "$ws/run"
            touch "$dpu_uart_log"
            if [ ! -p "$dpu_uart_input" ]; then
                rm -f "$dpu_uart_input"
                mkfifo "$dpu_uart_input"
            fi
        fi
    fi
    require_file "$BIN"
    [ -z "$MANIFEST" ] || require_file "$MANIFEST"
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

    # [run] big_core defaults the CPU1 firmware; an explicit simulator flag
    # wins and --no-big-core suppresses it (K1 keeps the little-core stub).
    if [ "$boot_mode" = "platform" ] && [ "$NO_BIG_CORE" -eq 0 ] && [ -n "$big_core" ]; then
        has_big_core=0
        for a in "${PASSTHROUGH[@]}"; do
            case "$a" in
                --big-core-firmware|--big-core-firmware=*) has_big_core=1 ;;
            esac
        done
        if [ "$has_big_core" -eq 0 ]; then
            big_core_path="$ws/bin/$big_core"
            if [ -f "$big_core_path" ]; then
                run_args+=(--big-core-firmware "$big_core_path")
            else
                warn "big-core firmware '$big_core' not found; run ./run.sh build $INSTANCE"
            fi
        fi
    fi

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
        distro_firmware="$(instance_distro_get "$INSTANCE" firmware)"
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
        distro_image="$(instance_stage_distro_image "$ws" "$distro_image")"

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

    if [ "$PRINT_MANIFEST_ONLY" -eq 0 ]; then
        for f in "$BIN" "$MANIFEST" "$FIRMWARE" "$KERNEL" "$DTB"; do
            require_file "$f"
        done
        [ -z "$INITRD" ] || require_file "$INITRD"
        if [ "$boot_mode" = "distro" ]; then
            require_file "$distro_image"
        fi
        [ -x "$BIN" ] || die "simulator is not executable: $BIN"
    fi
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

if [ "$machine_type" = "x86-kvm" ] && [ -z "$MANIFEST" ]; then
    MANIFEST="$session/manifest.toml"
    python3 - "$MANIFEST" "$distro_kernel" "$distro_initrd" "$distro_image" \
        "$distro_firmware" "$distro_memory" "$distro_append" "$distro_net" \
        "$distro_iommu" "$dpu_inner_os" "$distro_dpu_virtio" "$dpu_uart_log" \
        "$dpu_uart_input" "$DC1" <<'PY'
import json
import re
import sys

(path, kernel, initrd, image, firmware, memory, append, net, iommu, dpu_inner_os,
 dpu_virtio, dpu_uart_log, dpu_uart_input, dc1) = sys.argv[1:]
match = re.fullmatch(r"\s*(\d+)\s*([KMG]?)i?B?\s*", memory, re.IGNORECASE)
if not match:
    raise SystemExit(f"invalid [distro] memory size: {memory!r}")
value = int(match.group(1))
unit = match.group(2).upper()
factors = {"": 1024 * 1024, "K": 1024, "M": 1024 * 1024, "G": 1024 * 1024 * 1024}
memory_size = value * factors[unit]

dpu_mode = dpu_virtio.strip().lower()
if dpu_mode not in ("", "none", "inner", "blk", "virtio_blk"):
    raise SystemExit(f"invalid [distro] dpu_virtio: {dpu_virtio!r}")

config = [f"memory_size = {memory_size}"]
if firmware:
    config.extend(
        [
            f"firmware = {json.dumps(firmware)}",
            # Firmware boot makes many I/O exits; the run budget bounds it.
            "max_exits = 0",
        ]
    )
else:
    config.extend(
        [
            f"cmdline = {json.dumps(append)}",
            f"payload = {json.dumps(kernel)}",
        ]
    )
    if initrd:
        config.append(f"initrd = {json.dumps(initrd)}")
config.append(f"virtio_blk = [{json.dumps(image)}]")
config.append("virtio_rng = true")
if iommu.strip().lower() in ("1", "true", "yes", "on"):
    config.append("virtio_iommu = true")
if not firmware:
    # The built platform shell relocates to hvc0; UEFI guests use COM1.
    config.append("virtio_console = true")
if net:
    config.extend(["virtio_net = true", f"net_backend = {json.dumps(net)}"])

if dc1 != "1":
    if dpu_inner_os:
        config.extend(
            [
                "riscv_soc = true",
                f"riscv_soc_inner_os = {json.dumps(dpu_inner_os)}",
                f"riscv_soc_inner_uart_log = {json.dumps(dpu_uart_log)}",
                f"riscv_soc_inner_uart_input = {json.dumps(dpu_uart_input)}",
            ]
        )
        if dpu_mode == "inner":
            config.append("riscv_soc_virtio_inner = true")
        elif dpu_mode in ("blk", "virtio_blk"):
            config.append("riscv_soc_virtio_blk = true")
    config.append("console = true")
    lines = [
        'name = "x86-kvm-distro"',
        "",
        "[[units]]",
        'id = "cpu0"',
        'kind = "rhetsim-cpu-x86"',
        'backend = "kvm"',
        "",
        "[units.config]",
    ]
    lines.extend(config)
else:
    if not dpu_inner_os:
        raise SystemExit("--dc1 requires [distro] dpu_inner_os (the inner Linux bundle)")
    config.append("console = true")
    dpu_line = None
    if dpu_mode == "inner":
        dpu_line = "virtio_inner = true"
    elif dpu_mode in ("blk", "virtio_blk"):
        dpu_line = "virtio_blk = true"
    lines = [
        "schema_version = 2",
        'name = "x86-kvm-dpu-dc1"',
        "",
        "[[domains]]",
        'id = "root"',
        'execution = { local = "host_driven" }',
        "",
        "[[domains.units]]",
        'id = "cpu0"',
        'kind = "rhetsim-cpu-x86"',
        'backend = "kvm"',
        "",
        "[domains.units.config]",
    ]
    lines.extend(config)
    lines.extend(
        [
            "",
            "[[domains]]",
            'id = "dpu"',
            'parent = "root"',
            'execution = { local = "free_running" }',
            "",
            "[[domains.units]]",
            'id = "soc0"',
            'kind = "rhetsim-accel-dpu"',
            "",
            "[domains.units.config]",
            f"inner_os = {json.dumps(dpu_inner_os)}",
            f"inner_uart_log = {json.dumps(dpu_uart_log)}",
            f"inner_uart_input = {json.dumps(dpu_uart_input)}",
        ]
    )
    if dpu_line:
        lines.append(dpu_line)
    lines.extend(
        [
            "",
            "[[boundaries]]",
            'id = "dpu-pf"',
            'kind = "pcie_function"',
            'owner = "composite"',
            "",
            "[[boundaries.sides]]",
            'domain = "root"',
            'view = "cpu0"',
            "",
            "[[boundaries.sides]]",
            'domain = "dpu"',
            'view = "soc0"',
            "",
        ]
    )
with open(path, "w", encoding="utf-8") as handle:
    handle.write("\n".join(lines))
PY
    require_file "$MANIFEST"
    log "x86 distro manifest: $MANIFEST"
fi

if [ "$PRINT_MANIFEST_ONLY" -eq 1 ]; then
    echo "$MANIFEST"
    exit 0
fi

cd "$ROOT"

batch=0
for a in "${PASSTHROUGH[@]}"; do
    [ "$a" = "--batch" ] && batch=1
done

if [ "$machine_type" = "x86-kvm" ]; then
    has_time=0
    for a in "${PASSTHROUGH[@]}"; do
        case "$a" in
            --time|--time=*) has_time=1 ;;
        esac
    done
    cmd=("$BIN" "$MANIFEST" -nographic)
    [ "$has_time" -eq 1 ] || cmd+=(--time "$(instance_run_time_ns "$INSTANCE")")
    max_reboots="$(instance_run_max_reboots "$INSTANCE")"
    if [ -n "$max_reboots" ]; then
        has_reboots=0
        for a in "${PASSTHROUGH[@]}"; do
            case "$a" in
                --max-reboots|--max-reboots=*) has_reboots=1 ;;
            esac
        done
        [ "$has_reboots" -eq 1 ] || cmd+=(--max-reboots "$max_reboots")
    fi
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
    if [ -n "${RHETSIM_MANIFEST:-}" ]; then
        log "instance=$INSTANCE machine=x86-kvm manifest=$MANIFEST run_id=$RUN_ID"
    elif [ "$boot_mode" = "distro" ]; then
        log "instance=$INSTANCE machine=x86-kvm boot=distro run_id=$RUN_ID"
    else
        log "instance=$INSTANCE machine=x86-kvm boot=$boot_mode scenario=$scenario run_id=$RUN_ID"
    fi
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
