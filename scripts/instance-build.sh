#!/usr/bin/env bash
# Build or link the boot artifacts for an instance.
# Default build: rhetsim-cli + OpenSBI + Linux + prebuilt rootfs from
# rhetsim-initramfs. The rootfs and toolchain are resources/tools, not part of
# the default build.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE=""
REUSE=""
LINK_MODE=""   # empty: default (link for build-all, copy for --reuse-existing)
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --reuse-existing) REUSE="$2"; shift 2 ;;
        --reuse-existing=*) REUSE="${1#*=}"; shift ;;
        --link) LINK_MODE=1; shift ;;
        --copy) LINK_MODE=0; shift ;;
        --help|-h)
            echo "usage: $0 [<instance>] [--reuse-existing DIR] [--link|--copy]"
            echo "  default build: simulator + OpenSBI + Linux + prebuilt rootfs"
            echo "  --copy           materialize independent copies in the instance"
            echo "  --reuse-existing consume an old rhet/ tree as-is (legacy)"
            exit 0
            ;;
        -*) die "unknown argument: $1" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

INSTANCE="${INSTANCE:-$DEFAULT_INSTANCE}"
validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
if [ ! -d "$ws" ]; then
    "$ROOT/scripts/instance-create.sh" "$INSTANCE"
fi
load_instance_env "$INSTANCE"

if [ "$(instance_machine_type "$INSTANCE")" = "x86-kvm" ]; then
    [ -z "$REUSE" ] || die "--reuse-existing is not supported for x86-kvm instances"
    exec "$ROOT/scripts/build-x86-instance.sh" --instance "$INSTANCE"
fi

if [ -z "$REUSE" ]; then
    args=(--instance "$INSTANCE")
    if [ -n "$LINK_MODE" ]; then
        if [ "$LINK_MODE" -eq 1 ]; then args+=(--link); else args+=(--copy); fi
    fi
    exec "$ROOT/scripts/build-all.sh" "${args[@]}"
fi

require_dir "$REUSE"
sim="$REUSE/rhetsim/target/release/rhetsim-cli"
fw="$REUSE/opensbi/build/platform/generic/firmware/fw_jump.bin"
kernel="$REUSE/linux-6.1/arch/riscv/boot/Image"
cpio="$REUSE/rhetsim-initramfs/initramfs.cpio"
profile="$(instance_platform_profile "$INSTANCE")"
platform_stem "$profile" >/dev/null
manifest_name="$(instance_platform_manifest_name "$INSTANCE")"
dtb_name="$(instance_platform_dtb_name "$INSTANCE")"
if [ "$profile" = custom ]; then
    manifest_src="$ws/config/$manifest_name"
    machine_manifest=""
else
    manifest_src=""
    machine_manifest="$(platform_reference_manifest "$REUSE/rhetsim" "$profile")"
fi
dtb="$(platform_reference_dtb "$REUSE/rhetsim" "$profile")"
for f in "$sim" "$fw" "$kernel" "$dtb" "$cpio"; do
    require_file "$f"
done
if [ "$profile" = custom ]; then
    require_file "$manifest_src"
else
    require_file "$machine_manifest"
fi

COPY_MODE=1
if [ -n "$LINK_MODE" ] && [ "$LINK_MODE" -eq 1 ]; then
    COPY_MODE=0
fi

install_artifact() {
    local src="$1" dst="$2"
    if [ "$COPY_MODE" -eq 1 ]; then
        cp -f --remove-destination "$src" "$dst"
    else
        ln -sfn "$src" "$dst"
    fi
}

mkdir -p "$ws/bin"
install_artifact "$sim" "$ws/bin/rhetsim-cli"
install_artifact "$fw" "$ws/bin/fw_jump.bin"
install_artifact "$kernel" "$ws/bin/Image"
install_artifact "$dtb" "$ws/bin/$dtb_name"
install_artifact "$cpio" "$ws/bin/initramfs.cpio"
# Always materialize the manifest: config/ is replaced by `./run.sh update`.
if [ "$profile" = custom ]; then
    cp -f --remove-destination "$manifest_src" "$ws/bin/$manifest_name"
else
    "$sim" "$machine_manifest" --flatten --manifest-out "$ws/bin/$manifest_name"
fi

python3 "$ROOT/scripts/lib/write_runtime_manifest.py" \
    --instance "$INSTANCE" \
    --output "$ws/bin/runtime.manifest.json" \
    --reused-from "$REUSE" \
    --platform-profile "$profile" \
    "rhetsim-cli=$ws/bin/rhetsim-cli" \
    "fw_jump.bin=$ws/bin/fw_jump.bin" \
    "Image=$ws/bin/Image" \
    "initramfs.cpio=$ws/bin/initramfs.cpio" \
    "$manifest_name=$ws/bin/$manifest_name" \
    "$dtb_name=$ws/bin/$dtb_name" >/dev/null

log "instance '$INSTANCE' linked from $REUSE (copy=$COPY_MODE profile=$profile)"
