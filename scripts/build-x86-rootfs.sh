#!/usr/bin/env bash
# Build the ext4 rootfs used by x86 KVM instances.
#
# The rootfs is a minimal BusyBox userland plus optional staging:
#   --with-hetero  hetero-test and hetero_pci.ko from the guest driver package
#   --with-vdpa    vdpa/vp_vdpa/virtio_vdpa modules, /usr/sbin/vdpa and libs
# The init script is copied to /init and selects behaviour from the
# rhetsim.scenario= kernel command line argument.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

OUTPUT=""
INIT=""
WITH_HETERO=0
WITH_VDPA=0
SIZE="64M"
while [ $# -gt 0 ]; do
    case "$1" in
        --output) OUTPUT="$2"; shift 2 ;;
        --output=*) OUTPUT="${1#*=}"; shift ;;
        --init) INIT="$2"; shift 2 ;;
        --init=*) INIT="${1#*=}"; shift ;;
        --with-hetero) WITH_HETERO=1; shift ;;
        --with-vdpa) WITH_VDPA=1; shift ;;
        --size) SIZE="$2"; shift 2 ;;
        --size=*) SIZE="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 --output PATH --init SCRIPT [--with-hetero] [--with-vdpa] [--size 64M]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$OUTPUT" ] || die "--output is required"
[ -n "$INIT" ] || die "--init is required"
require_file "$INIT"
require_cmd mke2fs
require_cmd file

find_busybox() {
    local candidate
    for candidate in "${BUSYBOX:-}" /bin/busybox /usr/bin/busybox \
        "$(command -v busybox 2>/dev/null || true)"; do
        [ -n "$candidate" ] && [ -x "$candidate" ] || continue
        if file -L "$candidate" | grep -q 'statically linked'; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    die "no statically linked BusyBox found (install busybox-static or set BUSYBOX)"
}

busybox="$(find_busybox)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
root="$tmp/rootfs"
mkdir -p "$root"/{bin,dev,proc,sys,tmp,root,etc,usr/sbin,lib/x86_64-linux-gnu,lib64}
cp "$busybox" "$root/bin/busybox"
chmod 755 "$root/bin/busybox"

# A dash shell gives a clean interactive console without BusyBox ash's
# terminal cursor-position queries (which tmux answers late, producing
# escaped CPR bytes in the console).
if [ -x /bin/dash ]; then
    cp /bin/dash "$root/bin/dash"
    chmod 755 "$root/bin/dash"
    cp -L /lib/x86_64-linux-gnu/libc.so.6 "$root/lib/x86_64-linux-gnu/libc.so.6"
    cp -L /lib64/ld-linux-x86-64.so.2 "$root/lib64/ld-linux-x86-64.so.2"
fi

if [ "$WITH_HETERO" -eq 1 ]; then
    hetero_src="${RHETSIM_SRC:-$REPOS_DIR/rhetsim}"
    if [ -d "$hetero_src/components/accel/rhetsim-accel-riscv-soc/guest" ]; then
        if driver_dir="$(RHETSIM_SRC="$hetero_src" "$ROOT/scripts/build-hetero-driver.sh" \
            --allow-missing-headers 2>/dev/null | tail -n1)" && [ -n "$driver_dir" ]; then
            cp -f "$driver_dir/hetero-test" "$root/hetero-test"
            chmod 755 "$root/hetero-test"
            if [ -f "$driver_dir/hetero_pci.ko" ]; then
                cp -f "$driver_dir/hetero_pci.ko" "$root/hetero_pci.ko"
            fi
        else
            warn "hetero driver package could not be built; baremetal scenario will be limited"
        fi
    else
        warn "hetero driver package not found at $hetero_src/components/accel/rhetsim-accel-riscv-soc/guest"
    fi
fi

if [ "$WITH_VDPA" -eq 1 ]; then
    release="$(uname -r)"
    mods="/lib/modules/$release/kernel/drivers"
    needed=(
        "$mods/vdpa/vdpa.ko"
        "$mods/vdpa/virtio_pci/vp_vdpa.ko"
        "$mods/virtio/virtio_vdpa.ko"
        /usr/sbin/vdpa
        /lib/x86_64-linux-gnu/libmnl.so.0
        /lib/x86_64-linux-gnu/libcap.so.2
        /lib/x86_64-linux-gnu/libc.so.6
        /lib64/ld-linux-x86-64.so.2
    )
    missing=()
    for f in "${needed[@]}"; do
        [ -e "$f" ] || missing+=("$f")
    done
    if [ ${#missing[@]} -ne 0 ]; then
        warn "vDPA staging skipped; missing: ${missing[*]}"
    else
        mkdir -p "$root/vdpa"
        cp "$mods/vdpa/vdpa.ko" "$root/vdpa/vdpa.ko"
        cp "$mods/vdpa/virtio_pci/vp_vdpa.ko" "$root/vdpa/vp_vdpa.ko"
        cp "$mods/virtio/virtio_vdpa.ko" "$root/vdpa/virtio_vdpa.ko"
        cp /usr/sbin/vdpa "$root/usr/sbin/vdpa"
        chmod 755 "$root/usr/sbin/vdpa"
        cp -L /lib/x86_64-linux-gnu/libmnl.so.0 "$root/lib/x86_64-linux-gnu/libmnl.so.0"
        cp -L /lib/x86_64-linux-gnu/libcap.so.2 "$root/lib/x86_64-linux-gnu/libcap.so.2"
        cp -L /lib/x86_64-linux-gnu/libc.so.6 "$root/lib/x86_64-linux-gnu/libc.so.6"
        cp -L /lib64/ld-linux-x86-64.so.2 "$root/lib64/ld-linux-x86-64.so.2"
    fi
fi

cp "$INIT" "$root/init"
chmod 755 "$root/init"

mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"
mke2fs -q -t ext4 -d "$root" -F "$OUTPUT" "$SIZE"
log "x86 rootfs ready: $OUTPUT" >&2
printf '%s\n' "$OUTPUT"
