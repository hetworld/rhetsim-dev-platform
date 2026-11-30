#!/usr/bin/env bash
# Build the shared SMP benchmark kernel (CONFIG_NR_CPUS=64, the platform
# maximum) used by the 4/8-hart quick-mode boot test and the integer benchmark.
#
# The variant is built on demand and cached like every other kernel build; it
# does not change the 2-hart instance kernel produced by build-all.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="$DEFAULT_INSTANCE"
FRAGMENT="$ENV_DIR/configs/linux/fragments/smp-8hart.config"
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --fragment) FRAGMENT="$2"; shift 2 ;;
        --fragment=*) FRAGMENT="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--fragment FILE]"
            echo "  builds a CONFIG_NR_CPUS=64 kernel variant (cached under workspace/shared)"
            exit 0
            ;;
        -*) die "unknown argument: $1" ;;
        *) INSTANCE="$1"; shift ;;
    esac
done

validate_instance_name "$INSTANCE"
ws="$(instance_workspace "$INSTANCE")"
require_dir "$ws"
require_file "$FRAGMENT"
require_file "$ws/config/kernel.fragment"

log "building SMP benchmark kernel (instance=$INSTANCE fragment=$FRAGMENT)" >&2
artifact="$("$ROOT/scripts/build-kernel.sh" \
    --fragment "$ENV_DIR/configs/linux/fragments/initramfs.config" \
    --fragment "$ws/config/kernel.fragment" \
    --fragment "$FRAGMENT" \
    --patch-dir "$ENV_DIR/patches/linux" \
    --patch-dir "$ws/config/patches/linux" | tail -n1)"

require_file "$artifact"
config="$(dirname "$artifact")/kernel.config"
require_file "$config"
grep -qx 'CONFIG_SMP=y' "$config" || die "SMP benchmark kernel is missing CONFIG_SMP=y: $config"
grep -qx 'CONFIG_NR_CPUS=64' "$config" || die "SMP benchmark kernel does not have CONFIG_NR_CPUS=64: $config"
grep -qx 'CONFIG_INITRAMFS_SOURCE=""' "$config" \
    || die "SMP benchmark kernel embeds an initramfs; expected an external initrd: $config"

log "SMP benchmark kernel ready: $artifact" >&2
printf '%s\n' "$artifact"
