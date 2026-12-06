#!/usr/bin/env bash
# Build the simulator, OpenSBI and Linux, then assemble the prebuilt rootfs.
# The rootfs is a resource from rhetsim-initramfs; the platform does not build it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
LINK_MODE=1
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --link) LINK_MODE=1; shift ;;
        --copy) LINK_MODE=0; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--link|--copy]"
            echo "  builds rhetsim-cli, OpenSBI and Linux; assembles the prebuilt rootfs"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
if [ ! -d "$ws" ]; then
    "$ROOT/scripts/instance-create.sh" "$INSTANCE"
fi
load_instance_env "$INSTANCE"

# Simulator development uses the instance worktree when present.
rhetsim_src="${RHETSIM_SRC:-}"
if [ -z "$rhetsim_src" ]; then
    if [ -e "$ws/src/rhetsim/.git" ]; then
        rhetsim_src="$ws/src/rhetsim"
    else
        rhetsim_src="$REPOS_DIR/rhetsim"
    fi
fi
export RHETSIM_SRC="$rhetsim_src"
profile="$(instance_platform_profile "$INSTANCE")"

sim_patches=(--patch-dir "$ENV_DIR/patches/rhetsim" --patch-dir "$ws/config/patches/rhetsim")
fw_patches=(--patch-dir "$ENV_DIR/patches/opensbi" --patch-dir "$ws/config/patches/opensbi")
linux_patches=(--patch-dir "$ENV_DIR/patches/linux" --patch-dir "$ws/config/patches/linux")
if [ -n "${RHETSIM_CLI:-}" ]; then
    # The SDK software platform downloads the simulator release instead of
    # building rhetsim; everything else is built with the same recipes.
    require_file "$RHETSIM_CLI"
    sim="$RHETSIM_CLI"
else
    sim="$("$ROOT/scripts/build-simulator.sh" "${sim_patches[@]}" | tail -n1)"
fi
big_core_fw=""
if [ "$profile" = "canmv-k230" ]; then
    # Stage the big-core RT-Smart firmware so an interactive `start` can load
    # both CPUs; the K1 tests suppress it with --no-big-core.
    big_core_entry="$(instance_run_big_core "$INSTANCE")"
    if [ -n "$big_core_entry" ]; then
        if big_core_bundle="$("$ROOT/scripts/build-k230-rt-smart.sh" | tail -n1)" &&
            [ -f "$big_core_bundle/fw_payload.bin" ]; then
            big_core_fw="$big_core_bundle/fw_payload.bin"
        else
            warn "big-core RT-Smart firmware unavailable; CPU1 will stay in the little-core OpenSBI"
        fi
    fi
fi
if [ "$profile" = "canmv-k230" ]; then
    # The K230 little-core OpenSBI payload embeds the kernel, so build the
    # kernel first and then wrap it with the vendor OpenSBI.
    kernel="$("$ROOT/scripts/build-kernel.sh" \
        --fragment "$ENV_DIR/configs/linux/fragments/smp-2hart.config" \
        --fragment "$ENV_DIR/configs/linux/fragments/initramfs.config" \
        --fragment "$ws/config/kernel.fragment" \
        "${linux_patches[@]}" | tail -n1)"
    fw="$("$ROOT/scripts/build-k230-firmware.sh" --kernel "$kernel" | tail -n1)"
    fw_distro=""
else
    fw="$("$ROOT/scripts/build-firmware.sh" "${fw_patches[@]}" | tail -n1)"
    # A distribution boot needs the FDT above a full-size kernel; build the
    # variant selected by [distro] fdt_addr alongside the default firmware.
    fw_distro=""
    if [ "$(instance_run_boot "$INSTANCE")" = "distro" ]; then
        distro_fdt_addr="$(instance_distro_get "$INSTANCE" fdt_addr 0x90000000)"
        fw_distro="$(FW_JUMP_FDT_ADDR="$distro_fdt_addr" "$ROOT/scripts/build-firmware.sh" "${fw_patches[@]}" | tail -n1)"
    fi
    kernel="$("$ROOT/scripts/build-kernel.sh" \
        --fragment "$ENV_DIR/configs/linux/fragments/smp-2hart.config" \
        --fragment "$ENV_DIR/configs/linux/fragments/initramfs.config" \
        --fragment "$ws/config/kernel.fragment" \
        "${linux_patches[@]}" | tail -n1)"
fi

# Root filesystem: pinned/prebuilt resource from rhetsim-initramfs.
initramfs_src="${INITRAMFS_SRC:-$REPOS_DIR/software/rhetsim-initramfs}"
cpio_src="$initramfs_src/initramfs.cpio"
require_file "$cpio_src"
require_cmd git
initramfs_commit="$(git -C "$initramfs_src" rev-parse HEAD)"
cpio_sha="$(sha256_of "$cpio_src")"
resource_id="$(make_build_id "$initramfs_commit" "$cpio_sha")"
resource_dir="$SHARED_DIR/resources/initramfs/$resource_id"
cpio="$resource_dir/initramfs.cpio"
if [ ! -f "$cpio" ]; then
    mkdir -p "$resource_dir"
    cp -f "$cpio_src" "$cpio"
    {
        echo "component=rhetsim-initramfs"
        echo "commit=$initramfs_commit"
        echo "resource_id=$resource_id"
        echo "sha256=$cpio_sha"
        echo "mode=prebuilt"
    } > "$resource_dir/manifest.txt"
fi

# NPU KMD (P1 N2): overlay the module and its loader when the guest kernel
# supports modules. Kernels without CONFIG_MODULES keep the base initramfs.
kbuild="$(dirname "$kernel")/build"
if [ -f "$kbuild/.config" ] && \
    grep -q '^CONFIG_MODULES=y' "$kbuild/.config"; then
    # The userspace NPU tools need the optional soft-float musl toolchain.
    # Do not turn its absence into a silent build failure: keep the base
    # initramfs and leave the explicit NPU tests to a prepared host.
    npu_cc="${NPU_CC:-}"
    if [ -z "$npu_cc" ]; then
        npu_cc="$(find "$SHARED_DIR/toolchain" -path '*/sysroot/bin/musl-gcc' \
            -type f 2>/dev/null | head -n1 || true)"
    fi
    if [ -n "$npu_cc" ]; then
        npu_dir="$(NPU_CC="$npu_cc" \
            "$ROOT/scripts/build-npu-driver.sh" --kernel-build "$kbuild" | tail -n1)"
        npu_ko="$npu_dir/npu.ko"
        npu_query="$npu_dir/npu-query"
        npu_test="$npu_dir/npu-gemm-test"
        require_file "$npu_ko"
        require_file "$npu_query"
        require_file "$npu_test"
        overlay_id="$(make_build_id "base=$resource_id" \
            "npu=$(sha256_of "$npu_ko")" \
            "query=$(sha256_of "$npu_query")" \
            "test=$(sha256_of "$npu_test")" \
            "script=$(sha256_of "$ROOT/scripts/build-npu-initramfs.sh")")"
        overlay_dir="$SHARED_DIR/resources/initramfs/$overlay_id"
        if [ ! -f "$overlay_dir/initramfs.cpio" ]; then
            mkdir -p "$overlay_dir"
            "$ROOT/scripts/build-npu-initramfs.sh" \
                --base "$cpio" --module "$npu_ko" --query "$npu_query" \
                --test "$npu_test" --out "$overlay_dir/initramfs.cpio" >/dev/null
            {
                echo "component=rhetsim-initramfs"
                echo "resource_id=$overlay_id"
                echo "base_resource=$resource_id"
                echo "npu_ko=$(sha256_of "$npu_ko")"
                echo "mode=npu-overlay"
            } > "$overlay_dir/manifest.txt"
        fi
        cpio="$overlay_dir/initramfs.cpio"
        resource_id="$overlay_id"
    else
        warn "soft-float musl-gcc not found; building without the NPU module overlay (build tools/toolchain to include it)"
    fi
fi

# Platform manifest and DTB follow the instance's selected profile. A
# reference profile stages the layered machine as a flat manifest so runs do
# not depend on the simulator source tree.
platform_stem "$profile" >/dev/null
manifest_name="$(instance_platform_manifest_name "$INSTANCE")"
dtb_name="$(instance_platform_dtb_name "$INSTANCE")"
if [ "$profile" = custom ]; then
    manifest_src="$ws/config/$manifest_name"
    machine_manifest=""
else
    manifest_src=""
    machine_manifest="$(platform_reference_manifest "$rhetsim_src" "$profile")"
fi
dtb_src="$(platform_reference_dtb "$rhetsim_src" "$profile")"
if [ "$profile" = custom ]; then
    require_file "$manifest_src"
else
    require_file "$machine_manifest"
fi
require_file "$dtb_src"
log "platform profile: $profile (manifest=$manifest_name dtb=$dtb_name)"

install_artifact() {
    local src="$1" dst="$2"
    if [ "$LINK_MODE" -eq 1 ]; then
        ln -sfn "$src" "$dst"
    else
        cp -f --remove-destination "$src" "$dst"
    fi
}

mkdir -p "$ws/bin"
install_artifact "$sim" "$ws/bin/rhetsim-cli"
install_artifact "$fw" "$ws/bin/fw_jump.bin"
if [ -n "$big_core_fw" ]; then
    install_artifact "$big_core_fw" "$ws/bin/big-core-fw_payload.bin"
fi
if [ -n "$fw_distro" ]; then
    install_artifact "$fw_distro" "$ws/bin/fw_jump.distro.bin"
fi
install_artifact "$kernel" "$ws/bin/Image"
install_artifact "$cpio" "$ws/bin/initramfs.cpio"
# The manifest and DTB are tiny; materialize them in the instance so runs do
# not depend on the simulator source tree.
if [ "$profile" = custom ]; then
    cp -f --remove-destination "$manifest_src" "$ws/bin/$manifest_name"
else
    "$sim" "$machine_manifest" --flatten --manifest-out "$ws/bin/$manifest_name"
fi
cp -f --remove-destination "$dtb_src" "$ws/bin/$dtb_name"

sim_build_id="$(basename "$(dirname "$sim")")"
if [ -n "${RHETSIM_CLI:-}" ] && [ -n "${RHETSIM_CLI_BUILD_ID:-}" ]; then
    sim_build_id="$RHETSIM_CLI_BUILD_ID"
fi
manifest_build_ids=(
    --build-id "rhetsim-cli=$sim_build_id"
    --build-id "fw_jump.bin=$(basename "$(dirname "$fw")")"
    --build-id "Image=$(basename "$(dirname "$kernel")")"
    --build-id "initramfs.cpio=$resource_id"
)
manifest_artifacts=(
    "rhetsim-cli=$ws/bin/rhetsim-cli"
    "fw_jump.bin=$ws/bin/fw_jump.bin"
    "Image=$ws/bin/Image"
    "initramfs.cpio=$ws/bin/initramfs.cpio"
    "$manifest_name=$ws/bin/$manifest_name"
    "$dtb_name=$ws/bin/$dtb_name"
)
if [ -n "$fw_distro" ]; then
    manifest_build_ids+=(--build-id "fw_jump.distro.bin=$(basename "$(dirname "$fw_distro")")")
    manifest_artifacts+=("fw_jump.distro.bin=$ws/bin/fw_jump.distro.bin")
fi
if [ -n "$big_core_fw" ]; then
    manifest_build_ids+=(
        --build-id "big-core-fw_payload.bin=$(basename "$(dirname "$big_core_fw")")"
    )
    manifest_artifacts+=("big-core-fw_payload.bin=$ws/bin/big-core-fw_payload.bin")
fi

python3 "$ROOT/scripts/lib/write_runtime_manifest.py" \
    --instance "$INSTANCE" \
    --output "$ws/bin/runtime.manifest.json" \
    --shared-root "$SHARED_DIR" \
    --platform-profile "$profile" \
    "${manifest_build_ids[@]}" \
    "${manifest_artifacts[@]}" >/dev/null

log "instance '$INSTANCE' built (sim + fw + kernel + prebuilt rootfs; profile=$profile)"
