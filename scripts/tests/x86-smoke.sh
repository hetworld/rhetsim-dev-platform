#!/usr/bin/env bash
# x86 KVM smoke test: build a minimal ext4 rootfs, boot the host kernel in
# quick and manifest modes, and assert virtio-blk, virtio-console (including
# host stdin), virtio-rng, user-mode networking and ACPI poweroff.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

KERNEL_ARG="${RHETSIM_X86_KERNEL:-}"
SIM_ARG="${RHETSIM_X86_SIM:-}"
RNG_MODULE="${RHETSIM_X86_RNG_MODULE:-}"
TIMEOUT="${X86_SMOKE_TIMEOUT:-120}"
KEEP=0
REQUIRE_DRIVER="${X86_SMOKE_REQUIRE_DRIVER:-0}"
INNER_OS_DIR="${X86_SMOKE_INNER_OS_DIR:-}"
BUILD_INNER_OS="${X86_SMOKE_BUILD_INNER_OS:-0}"
M5D_DIR="${X86_SMOKE_M5D_DIR:-}"
BUILD_M5D="${X86_SMOKE_BUILD_M5D:-0}"
IOMMU="${X86_SMOKE_IOMMU:-0}"
VDPA="${X86_SMOKE_VDPA:-0}"

usage() {
    cat <<'EOF'
usage: x86-smoke.sh [options]

Boot a minimal ext4 rootfs on the x86 KVM backend and check the virtio
devices, console input, user-mode networking (DHCP, ICMP and HTTP through
10.0.2.2), the heterogeneous PCIe RISC-V SoC and ACPI poweroff in quick and
manifest modes. When
qemu-img is available the image is also converted to qcow2, booted twice
through a COW overlay, and the base image checksum is verified unchanged.

options:
  --kernel <bzImage>     Kernel to boot (default: host bzImage, cached)
  --sim <path>           rhetsim-cli binary (default: build the pinned one)
  --rng-module <ko>      virtio-rng module to load in the guest
  --timeout <seconds>    Per-boot timeout (default: 120)
  --require-driver       Fail when the hetero driver/headers cannot be built
                         (also X86_SMOKE_REQUIRE_DRIVER=1)
  --inner-os <dir>       Boot the OpenSBI/Linux inner SoC from a bundle dir
                         (also X86_SMOKE_INNER_OS_DIR)
  --build-inner-os       Build the bundle with scripts/build-inner-os.sh
                         (also X86_SMOKE_BUILD_INNER_OS=1)
  --m5d <dir>            Boot the M5-D inner virtio service bundle
                         (also X86_SMOKE_M5D_DIR)
  --build-m5d            Build the M5-D bundle (scripts/build-inner-os.sh --m5d)
                         (also X86_SMOKE_BUILD_M5D=1)
  --iommu                Also boot endpoint virtio-blk behind virtio-iommu
                         (requires CONFIG_VIRTIO_IOMMU; also X86_SMOKE_IOMMU=1)
  --vdpa                 Also hand the endpoint to host Linux vDPA
                         (needs the M5-D bundle, vdpa/vp_vdpa/virtio_vdpa.ko,
                          /usr/sbin/vdpa and its libs; also X86_SMOKE_VDPA=1)
  --keep                 Keep the work directory and logs
  -h, --help             Show this help

The host kernel is taken from /boot or from the installed linux-image
package (downloaded once and cached under workspace/shared/resources/x86).
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --kernel) KERNEL_ARG="$2"; shift 2 ;;
        --kernel=*) KERNEL_ARG="${1#*=}"; shift ;;
        --sim) SIM_ARG="$2"; shift 2 ;;
        --sim=*) SIM_ARG="${1#*=}"; shift ;;
        --rng-module) RNG_MODULE="$2"; shift 2 ;;
        --rng-module=*) RNG_MODULE="${1#*=}"; shift ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --timeout=*) TIMEOUT="${1#*=}"; shift ;;
        --require-driver) REQUIRE_DRIVER=1; shift ;;
        --inner-os) INNER_OS_DIR="$2"; shift 2 ;;
        --inner-os=*) INNER_OS_DIR="${1#*=}"; shift ;;
        --build-inner-os) BUILD_INNER_OS=1; shift ;;
        --m5d) M5D_DIR="$2"; shift 2 ;;
        --m5d=*) M5D_DIR="${1#*=}"; shift ;;
        --build-m5d) BUILD_M5D=1; shift ;;
        --iommu) IOMMU=1; shift ;;
        --vdpa) VDPA=1; shift ;;
        --keep) KEEP=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1 (see --help)" ;;
    esac
done

[ -e /dev/kvm ] && [ -r /dev/kvm ] && [ -w /dev/kvm ] ||
    { log "SKIP: /dev/kvm is not available"; exit 0; }

require_cmd mke2fs
require_cmd file
require_cmd timeout
require_cmd truncate

WORK="$SHARED_DIR/test/x86-smoke"
IMG="$WORK/rootfs.img"
SCRATCH="$WORK/scratch.img"
QCOW="$WORK/rootfs.qcow2"
QCOW_COMPRESSED="$WORK/rootfs-compressed.qcow2"
CMDLINE="console=ttyS0 earlycon=uart8250,io,0x3f8,115200n8 nokaslr no_timer_check root=/dev/vda rw rootwait rootfstype=ext4 init=/init"
HVC_READY="RHETSIM_X86_SMOKE_HVC_READY"
BOOT_INPUT_QUICK="smoke-quick"
BOOT_INPUT_MANIFEST="smoke-manifest"
BOOT_INPUT_INTX="smoke-intx"
BOOT_INPUT_REBOOT="smoke-reboot"
BOOT_INPUT_MULTIDISK="smoke-multidisk"
BOOT_INPUT_QCOW2="smoke-qcow2"
BOOT_INPUT_QCOW2_REOPEN="smoke-qcow2-reopen"
BOOT_INPUT_QCOW2_COMPRESSED="smoke-qcow2-compressed"
BOOT_INPUT_USERNET="smoke-usernet"
BOOT_INPUT_HETERO="smoke-hetero"
BOOT_INPUT_HETERO_REBOOT="smoke-hetero-reboot"
BOOT_INPUT_INNER_OS="smoke-inner-os"
BOOT_INPUT_RISCV_VIRTIO="smoke-riscv-virtio"
BOOT_INPUT_M5D="smoke-m5d"
BOOT_INPUT_IOMMU="smoke-iommu"
BOOT_INPUT_VDPA="smoke-vdpa"
BOOT_TIMEOUT=$((TIMEOUT > 10 ? TIMEOUT - 10 : TIMEOUT))
HTTP_PID=""
HTTP_PORT=""

cleanup() {
    if [ -n "$HTTP_PID" ]; then
        kill "$HTTP_PID" 2>/dev/null || true
    fi
    if [ "$KEEP" -eq 0 ]; then
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

# Find a statically linked BusyBox for the guest.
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
    return 1
}
BUSYBOX="$(find_busybox)" ||
    die "no statically linked busybox found; install busybox-static or set BUSYBOX=/path/to/busybox"

extract_kernel_from_deb() {
    local deb="$1" out="$2" release tmp member
    release="$(uname -r)"
    require_cmd dpkg-deb
    require_cmd tar
    tmp="$(mktemp -d)"
    if ! dpkg-deb --fsys-tarfile "$deb" |
        tar -x -C "$tmp" "./boot/vmlinuz-$release" 2>/dev/null; then
        rm -rf "$tmp"
        return 1
    fi
    member="$tmp/boot/vmlinuz-$release"
    if [ ! -r "$member" ]; then
        rm -rf "$tmp"
        return 1
    fi
    mkdir -p "$(dirname "$out")"
    cp "$member" "$out"
    chmod 644 "$out"
    rm -rf "$tmp"
}

resolve_kernel() {
    local release cache deb candidate
    release="$(uname -r)"
    if [ -n "$KERNEL_ARG" ]; then
        require_file "$KERNEL_ARG"
        KERNEL="$KERNEL_ARG"
        return
    fi
    cache="$SHARED_DIR/resources/x86/kernel/$release/vmlinuz-$release"
    if [ -r "$cache" ]; then
        KERNEL="$cache"
        return
    fi
    if [ -r "/boot/vmlinuz-$release" ]; then
        KERNEL="/boot/vmlinuz-$release"
        return
    fi
    deb=""
    for candidate in "$(dirname "$cache")"/linux-image-"$release"_*.deb \
        "$SHARED_DIR"/resources/x86/kernel/linux-image-"$release"_*.deb \
        /var/cache/apt/archives/linux-image-"$release"_*.deb \
        /tmp/linux-image-"$release"_*.deb; do
        if [ -f "$candidate" ]; then
            deb="$candidate"
            break
        fi
    done
    if [ -z "$deb" ]; then
        command -v apt-get >/dev/null 2>&1 ||
            die "no readable kernel and apt-get is unavailable; pass --kernel <bzImage>"
        log "downloading linux-image-$release (cached for later runs)"
        mkdir -p "$(dirname "$cache")"
        if ! (cd "$(dirname "$cache")" && apt-get download "linux-image-$release" >/dev/null); then
            die "failed to download linux-image-$release; pass --kernel <bzImage>"
        fi
        for candidate in "$(dirname "$cache")"/linux-image-"$release"_*.deb; do
            if [ -f "$candidate" ]; then
                deb="$candidate"
                break
            fi
        done
    fi
    [ -n "$deb" ] || die "no linux-image-$release package found; pass --kernel <bzImage>"
    extract_kernel_from_deb "$deb" "$cache" ||
        die "failed to extract vmlinuz-$release from $deb"
    KERNEL="$cache"
}

resolve_kernel

SIM="${SIM_ARG}"
if [ -z "$SIM" ]; then
    log "building the pinned simulator"
    SIM="$("$ROOT/scripts/build-simulator.sh")"
fi
[ -x "$SIM" ] || die "simulator is not executable: $SIM"

# Use the host's virtio-rng module only when the kernel release matches.
HAVE_RNG=0
RNG_SOURCE=""
kernel_release="$(basename "$KERNEL")"
kernel_release="${kernel_release#vmlinuz-}"
if [ -n "$RNG_MODULE" ]; then
    require_file "$RNG_MODULE"
    RNG_SOURCE="$RNG_MODULE"
elif [ "$kernel_release" = "$(uname -r)" ]; then
    candidate="/lib/modules/$(uname -r)/kernel/drivers/char/hw_random/virtio-rng.ko"
    if [ -r "$candidate" ]; then
        RNG_SOURCE="$candidate"
    fi
fi
if [ -n "$RNG_SOURCE" ]; then
    HAVE_RNG=1
fi

log "kernel: $KERNEL"
log "simulator: $SIM"
if [ "$HAVE_RNG" -eq 1 ]; then
    log "virtio-rng module: $RNG_SOURCE"
else
    log "virtio-rng module: none (guest rng check will be skipped)"
fi

rm -rf "$WORK"
mkdir -p "$WORK/rootfs"/{bin,dev,proc,sys,tmp,root,etc}
cp "$BUSYBOX" "$WORK/rootfs/bin/busybox"
chmod 755 "$WORK/rootfs/bin/busybox"
if [ "$HAVE_RNG" -eq 1 ]; then
    cp "$RNG_SOURCE" "$WORK/rootfs/virtio-rng.ko"
fi

cat > "$WORK/rootfs/init" <<'INIT'
#!/bin/busybox sh
/bin/busybox mount -t devtmpfs devtmpfs /dev 2>/dev/null
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sysfs /sys
exec >/dev/ttyS0 2>&1 </dev/ttyS0
hetero_run() {
    if [ -x /hetero-test ]; then
        /hetero-test ring
        echo "RHETSIM_X86_SMOKE_HETERO_STATUS=$?"
    else
        echo RHETSIM_X86_SMOKE_HETERO_MISSING
        return
    fi
    if [ -f /hetero_pci.ko ]; then
        /bin/busybox insmod /hetero_pci.ko
        echo "RHETSIM_X86_SMOKE_HETERO_MSIX_STATUS=$?"
    else
        echo RHETSIM_X86_SMOKE_HETERO_MSIX_SKIP
    fi
    if [ -x /hetero-test ] && [ -c /dev/hetero ]; then
        /hetero-test ioctl
        echo "RHETSIM_X86_SMOKE_HETERO_IOCTL_STATUS=$?"
        /hetero-test dma
        echo "RHETSIM_X86_SMOKE_HETERO_DMA_STATUS=$?"
        /hetero-test batch
        echo "RHETSIM_X86_SMOKE_HETERO_BATCH_STATUS=$?"
        /hetero-test inner
        echo "RHETSIM_X86_SMOKE_HETERO_INNER_STATUS=$?"
    fi
}
# A hetero reboot boot exercises DMA on both sides of the reset: run the
# endpoint once before the early reboot, then again on the second boot.
if [ ! -f /root/rebooted ] &&
    /bin/busybox grep -q "rhetsim.hetero=1" /proc/cmdline &&
    /bin/busybox grep -q "rhetsim.reboot=1" /proc/cmdline; then
    hetero_run
fi
# A dedicated smoke boot asks for one ACPI reset; the marker persists in the
# rootfs so the next boot powers off instead of looping. The first boot
# reboots before the hvc0 handshake; the second reports DONE later, after the
# UART has drained.
rebooted=
if /bin/busybox grep -q "rhetsim.reboot=1" /proc/cmdline; then
    if [ -f /root/rebooted ]; then
        rebooted=1
    else
        echo 1 > /root/rebooted
        /bin/busybox sync
        echo RHETSIM_X86_SMOKE_REBOOT_REQUEST
        /bin/busybox reboot -f
    fi
fi
# Do the hvc0 handshake before any ttyS0 marker: COM1 output is drained
# asynchronously, so a marker written while the guest switches to hvc0 can be
# interleaved with the virtio-console bytes.
if [ -c /dev/hvc0 ]; then
    exec </dev/hvc0
    echo RHETSIM_X86_SMOKE_HVC_READY > /dev/hvc0
    if read -r line; then
        echo "RHETSIM_X86_SMOKE_HVC_INPUT: $line" > /dev/hvc0
    else
        echo RHETSIM_X86_SMOKE_HVC_INPUT_EOF > /dev/hvc0
    fi
else
    echo RHETSIM_X86_SMOKE_HVC_MISSING
fi
/bin/busybox sleep 1
if [ -n "$rebooted" ]; then
    echo RHETSIM_X86_SMOKE_REBOOT_DONE
fi
echo RHETSIM_X86_SMOKE_INIT
if /bin/busybox grep -q "rhetsim.riscv_virtio_inner=1" /proc/cmdline; then
    echo RHETSIM_X86_SMOKE_M5D_WAIT
    /bin/busybox sleep 90
    echo RHETSIM_X86_SMOKE_M5D_DONE
fi
if /bin/busybox grep -q "rhetsim.riscv_vdpa=1" /proc/cmdline; then
    vdpa_status=1
    echo RHETSIM_X86_SMOKE_VDPA_WAIT
    /bin/busybox sleep 90
    echo RHETSIM_X86_SMOKE_VDPA_DONE
    ep=
    for d in /sys/bus/pci/devices/*; do
        [ -f "$d/device" ] || continue
        [ "$(/bin/busybox cat "$d/device")" = "0x1042" ] || continue
        bdf=${d##*/}
        sibling=${bdf%.*}.0
        [ -f "/sys/bus/pci/devices/$sibling/device" ] || continue
        [ "$(/bin/busybox cat "/sys/bus/pci/devices/$sibling/device")" = "0x5256" ] || continue
        ep=$bdf
    done
    if [ -n "$ep" ]; then
        echo "RHETSIM_X86_SMOKE_VDPA_BDF=$ep"
        echo RHETSIM_X86_SMOKE_VDPA_BDF_OK
    else
        echo RHETSIM_X86_SMOKE_VDPA_BDF_MISSING
    fi
    if [ -n "$ep" ] && [ -e "/sys/bus/pci/devices/$ep/driver" ]; then
        echo "$ep" > /sys/bus/pci/drivers/virtio-pci/unbind &&
            echo RHETSIM_X86_SMOKE_VDPA_UNBIND_OK
    fi
    /bin/busybox insmod /vdpa/vdpa.ko 2>/dev/null
    /bin/busybox insmod /vdpa/vp_vdpa.ko 2>/dev/null
    /bin/busybox insmod /vdpa/virtio_vdpa.ko 2>/dev/null
    if [ -e /sys/bus/pci/drivers/vp-vdpa ] &&
        [ -e /sys/bus/vdpa/drivers/virtio_vdpa ]; then
        echo RHETSIM_X86_SMOKE_VDPA_MODULES_OK
    fi
    if [ -n "$ep" ] &&
        /bin/busybox ls /sys/kernel/iommu_groups/*/devices/ 2>/dev/null |
        /bin/busybox grep -q "$ep"; then
        echo RHETSIM_X86_SMOKE_VDPA_IOMMU_OK
    fi
    echo -n vp-vdpa > "/sys/bus/pci/devices/$ep/driver_override"
    if echo "$ep" > /sys/bus/pci/drivers/vp-vdpa/bind; then
        echo RHETSIM_X86_SMOKE_VDPA_BIND_OK
    fi
    /bin/busybox sleep 1
    if /usr/sbin/vdpa mgmtdev show >/tmp/vdpa-mgmt.txt 2>&1 &&
        /bin/busybox grep -q "pci/$ep" /tmp/vdpa-mgmt.txt; then
        echo RHETSIM_X86_SMOKE_VDPA_MGMTDEV_OK
        /bin/busybox cat /tmp/vdpa-mgmt.txt >/dev/ttyS0
    fi
    if /usr/sbin/vdpa dev add name blk0 mgmtdev "pci/$ep" >/tmp/vdpa-add.txt 2>&1; then
        echo RHETSIM_X86_SMOKE_VDPA_ADD_OK
    else
        /bin/busybox cat /tmp/vdpa-add.txt >/dev/ttyS0
    fi
    tries=0
    while [ "$tries" -lt 20 ] && [ ! -b /dev/vdb ]; do
        /bin/busybox sleep 1
        tries=$((tries + 1))
    done
    if /usr/sbin/vdpa dev show >/tmp/vdpa-dev.txt 2>&1 &&
        /bin/busybox grep -q "^blk0:" /tmp/vdpa-dev.txt; then
        echo RHETSIM_X86_SMOKE_VDPA_DEV_OK
        /bin/busybox cat /tmp/vdpa-dev.txt >/dev/ttyS0
    fi
    if [ -b /dev/vda ] && [ -b /dev/vdb ]; then
        echo RHETSIM_X86_SMOKE_VDPA_VDB_OK
        /bin/busybox dd if=/dev/vda of=/tmp/vda-block bs=4096 count=16 2>/dev/null
        /bin/busybox dd if=/tmp/vda-block of=/dev/vdb bs=4096 count=16 conv=notrunc 2>/dev/null
        /bin/busybox dd if=/dev/vdb of=/tmp/vdb-block bs=4096 count=16 2>/dev/null
        if /bin/busybox cmp -s /tmp/vda-block /tmp/vdb-block; then
            echo RHETSIM_X86_SMOKE_VDPA_MATCH
            vdpa_status=0
        else
            echo RHETSIM_X86_SMOKE_VDPA_MISMATCH
            vdpa_status=2
        fi
    else
        echo RHETSIM_X86_SMOKE_VDPA_VDB_MISSING
    fi
    echo "RHETSIM_X86_SMOKE_VDPA_STATUS=$vdpa_status"
    /bin/busybox sync
    /bin/busybox poweroff -f
    exit 0
fi
if /bin/busybox grep -q "rhetsim.riscv_iommu=1" /proc/cmdline; then
    iommu_status=1
    if [ -d /sys/bus/virtio/drivers/virtio-iommu ] ||
        [ -d /sys/bus/virtio/drivers/virtio_iommu ]; then
        echo RHETSIM_X86_SMOKE_IOMMU_DRIVER_OK
    else
        echo RHETSIM_X86_SMOKE_IOMMU_DRIVER_MISSING
    fi
    groups=0
    for group in /sys/kernel/iommu_groups/*/; do
        [ -d "$group" ] && groups=$((groups + 1))
    done
    echo "RHETSIM_X86_SMOKE_IOMMU_GROUPS=$groups"
    devices=0
    for device in /sys/kernel/iommu_groups/*/devices/*; do
        [ -e "$device" ] && devices=$((devices + 1))
    done
    echo "RHETSIM_X86_SMOKE_IOMMU_DEVICES=$devices"
    if [ -b /dev/vda ] && [ -b /dev/vdb ]; then
        echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_OK
        /bin/busybox dd if=/dev/vda of=/tmp/vda-block bs=4096 count=16 2>/dev/null
        /bin/busybox dd if=/tmp/vda-block of=/dev/vdb bs=4096 count=16 conv=notrunc 2>/dev/null
        /bin/busybox dd if=/dev/vdb of=/tmp/vdb-block bs=4096 count=16 2>/dev/null
        if /bin/busybox cmp -s /tmp/vda-block /tmp/vdb-block; then
            echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH
            iommu_status=0
        else
            echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_MISMATCH
            iommu_status=2
        fi
    else
        echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_MISSING
    fi
    echo "RHETSIM_X86_SMOKE_IOMMU_STATUS=$iommu_status"
    /bin/busybox sync
    /bin/busybox poweroff -f
    exit 0
fi
if /bin/busybox grep -q "rhetsim.riscv_virtio=1" /proc/cmdline; then
    virtio_status=1
    if [ -b /dev/vda ] && [ -b /dev/vdb ]; then
        echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_OK
        /bin/busybox dd if=/dev/vda of=/tmp/vda-block bs=4096 count=16 2>/dev/null
        /bin/busybox dd if=/tmp/vda-block of=/dev/vdb bs=4096 count=16 conv=notrunc 2>/dev/null
        /bin/busybox dd if=/dev/vdb of=/tmp/vdb-block bs=4096 count=16 2>/dev/null
        if /bin/busybox cmp -s /tmp/vda-block /tmp/vdb-block; then
            echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH
            virtio_status=0
        else
            echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_MISMATCH
            virtio_status=2
        fi
    else
        echo RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_MISSING
    fi
    echo "RHETSIM_X86_SMOKE_RISCV_VIRTIO_STATUS=$virtio_status"
    /bin/busybox sync
    /bin/busybox poweroff -f
    exit 0
fi
if /bin/busybox grep -q "rhetsim.inner_os=1" /proc/cmdline; then
    echo RHETSIM_X86_SMOKE_INNER_OS_WAIT
    /bin/busybox sleep 90
    echo RHETSIM_X86_SMOKE_INNER_OS_DONE
    /bin/busybox sync
    /bin/busybox poweroff -f
    exit 0
fi
if [ -b /dev/vda ]; then
    echo RHETSIM_X86_SMOKE_VDA_OK
else
    echo RHETSIM_X86_SMOKE_VDA_MISSING
fi
if [ -b /dev/vdb ]; then
    echo RHETSIM_X86_SMOKE_VDB_OK
fi
if [ -f /virtio-rng.ko ]; then
    /bin/busybox insmod /virtio-rng.ko 2>/dev/null
    if [ -c /dev/hwrng ]; then
        echo RHETSIM_X86_SMOKE_HWRNG_OK
    else
        echo RHETSIM_X86_SMOKE_HWRNG_MISSING
    fi
else
    echo RHETSIM_X86_SMOKE_HWRNG_SKIP
fi
if [ -f /root/persist.txt ]; then
    echo RHETSIM_X86_SMOKE_PERSIST_EXISTING
else
    echo RHETSIM_X86_SMOKE_PERSIST_FRESH
fi
if /bin/busybox grep -q "rhetsim.hetero=1" /proc/cmdline; then
    hetero_run
fi
if /bin/busybox grep -q "rhetsim.usernet=1" /proc/cmdline; then
    http_port=$(
        /bin/busybox sed -n 's/.*rhetsim.http_port=\([0-9][0-9]*\).*/\1/p' /proc/cmdline
    )
    cat > /etc/udhcpc.script <<'UDHCPC'
#!/bin/busybox sh
case "$1" in
    bound|renew)
        /bin/busybox ifconfig "$interface" "$ip" netmask "$subnet" up
        /bin/busybox route add default gw "$router"
        ;;
esac
UDHCPC
    /bin/busybox chmod 755 /etc/udhcpc.script
    /bin/busybox ifconfig eth0 up 2>/dev/null
    if /bin/busybox udhcpc -f -q -n -i eth0 -t 5 -T 2 -s /etc/udhcpc.script >/tmp/udhcpc.log 2>&1; then
        echo RHETSIM_X86_SMOKE_NET_DHCP_OK
    else
        echo RHETSIM_X86_SMOKE_NET_DHCP_FAIL
    fi
    if /bin/busybox ping -c 1 -W 2 10.0.2.2 >/tmp/ping.log 2>&1; then
        echo RHETSIM_X86_SMOKE_NET_PING_OK
    else
        echo RHETSIM_X86_SMOKE_NET_PING_FAIL
    fi
    if /bin/busybox wget -q -O /tmp/hello.txt "http://10.0.2.2:$http_port/hello.txt"; then
        if [ "$(/bin/busybox cat /tmp/hello.txt)" = "rhetsim user net" ]; then
            echo RHETSIM_X86_SMOKE_NET_HTTP_OK
        else
            echo RHETSIM_X86_SMOKE_NET_HTTP_BAD
        fi
    else
        echo RHETSIM_X86_SMOKE_NET_HTTP_FAIL
    fi
fi
echo smoke > /root/persist.txt
/bin/busybox sync
echo RHETSIM_X86_SMOKE_DONE
/bin/busybox poweroff -f
INIT
chmod 755 "$WORK/rootfs/init"

# Build and stage the guest driver package from the rhetsim checkout. The
# package owns the UAPI; the smoke test never embeds a second copy of it.
HAVE_HETERO=0
HAVE_HETERO_MOD=0
HETERO_DIR=""
HETERO_SRC="${RHETSIM_SRC:-}"
if [ -z "$HETERO_SRC" ] && [ -d "$WORKSPACE_DIR/instances/$DEFAULT_INSTANCE/src/rhetsim/components/accel/rhetsim-accel-riscv-soc/guest" ]; then
    HETERO_SRC="$WORKSPACE_DIR/instances/$DEFAULT_INSTANCE/src/rhetsim"
fi
if [ -z "$HETERO_SRC" ]; then
    HETERO_SRC="$REPOS_DIR/rhetsim"
fi
if [ ! -d "$HETERO_SRC/components/accel/rhetsim-accel-riscv-soc/guest" ]; then
    if [ "$REQUIRE_DRIVER" -eq 1 ]; then
        die "hetero driver package missing at $HETERO_SRC/components/accel/rhetsim-accel-riscv-soc/guest"
    fi
    log "SKIP: hetero driver package missing at $HETERO_SRC/components/accel/rhetsim-accel-riscv-soc/guest"
else
    driver_args=()
    if [ "$REQUIRE_DRIVER" -eq 0 ]; then
        driver_args+=(--allow-missing-headers)
    fi
    if HETERO_DIR="$(RHETSIM_SRC="$HETERO_SRC" "$ROOT/scripts/build-hetero-driver.sh" \
        "${driver_args[@]}" 2>"$WORK/hetero-build.log")"; then
        if [ -x "$HETERO_DIR/hetero-test" ]; then
            cp "$HETERO_DIR/hetero-test" "$WORK/rootfs/hetero-test"
            chmod 755 "$WORK/rootfs/hetero-test"
            HAVE_HETERO=1
        fi
        if [ -f "$HETERO_DIR/hetero_pci.ko" ]; then
            cp "$HETERO_DIR/hetero_pci.ko" "$WORK/rootfs/hetero_pci.ko"
            HAVE_HETERO_MOD=1
        fi
    else
        if [ "$REQUIRE_DRIVER" -eq 1 ]; then
            tail -n 40 "$WORK/hetero-build.log" >&2 || true
            die "hetero driver build failed (see $WORK/hetero-build.log)"
        fi
        log "SKIP: hetero driver build failed (see $WORK/hetero-build.log)"
    fi
fi
if [ "$REQUIRE_DRIVER" -eq 1 ] && [ "$HAVE_HETERO_MOD" -ne 1 ]; then
    die "required hetero PCI driver module was not built"
fi
if [ "$HAVE_HETERO" -eq 1 ]; then
    log "hetero guest driver: ${HETERO_DIR:-unknown} (module=$HAVE_HETERO_MOD)"
fi

HAVE_VDPA=0
VDPA_RELEASE="$(basename "$KERNEL")"
VDPA_RELEASE="${VDPA_RELEASE#vmlinuz-}"
if [ "$VDPA" -eq 1 ]; then
    vdpa_mods="/lib/modules/$VDPA_RELEASE/kernel/drivers"
    vdpa_missing=""
    for f in \
        "$vdpa_mods/vdpa/vdpa.ko" \
        "$vdpa_mods/vdpa/virtio_pci/vp_vdpa.ko" \
        "$vdpa_mods/virtio/virtio_vdpa.ko" \
        /usr/sbin/vdpa \
        /lib/x86_64-linux-gnu/libmnl.so.0 \
        /lib/x86_64-linux-gnu/libcap.so.2 \
        /lib/x86_64-linux-gnu/libc.so.6 \
        /lib64/ld-linux-x86-64.so.2; do
        [ -e "$f" ] || vdpa_missing="$vdpa_missing $f"
    done
    if [ -n "$vdpa_missing" ]; then
        log "SKIP: vDPA boot (missing:$vdpa_missing)"
        VDPA=0
    else
        mkdir -p "$WORK/rootfs/vdpa" "$WORK/rootfs/usr/sbin" \
            "$WORK/rootfs/lib/x86_64-linux-gnu" "$WORK/rootfs/lib64"
        cp "$vdpa_mods/vdpa/vdpa.ko" "$WORK/rootfs/vdpa/vdpa.ko"
        cp "$vdpa_mods/vdpa/virtio_pci/vp_vdpa.ko" "$WORK/rootfs/vdpa/vp_vdpa.ko"
        cp "$vdpa_mods/virtio/virtio_vdpa.ko" "$WORK/rootfs/vdpa/virtio_vdpa.ko"
        cp /usr/sbin/vdpa "$WORK/rootfs/usr/sbin/vdpa"
        chmod 755 "$WORK/rootfs/usr/sbin/vdpa"
        cp -L /lib/x86_64-linux-gnu/libmnl.so.0 \
            "$WORK/rootfs/lib/x86_64-linux-gnu/libmnl.so.0"
        cp -L /lib/x86_64-linux-gnu/libcap.so.2 \
            "$WORK/rootfs/lib/x86_64-linux-gnu/libcap.so.2"
        cp -L /lib/x86_64-linux-gnu/libc.so.6 \
            "$WORK/rootfs/lib/x86_64-linux-gnu/libc.so.6"
        cp -L /lib64/ld-linux-x86-64.so.2 \
            "$WORK/rootfs/lib64/ld-linux-x86-64.so.2"
        HAVE_VDPA=1
    fi
elif [ "$VDPA" -ne 0 ]; then
    log "SKIP: vDPA boot (disabled)"
fi

log "creating 64 MiB ext4 rootfs"
: > "$IMG"
mke2fs -q -t ext4 -d "$WORK/rootfs" -F "$IMG" 64M
: > "$SCRATCH"
truncate -s 1M "$SCRATCH"

# Host HTTP server for the user-mode network boot. The guest fetches
# http://10.0.2.2:<port>/hello.txt, which libslirp forwards to 127.0.0.1.
if command -v python3 >/dev/null 2>&1; then
    cat > "$WORK/http-server.py" <<'PY'
import http.server
import socketserver


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = b"rhetsim user net"
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


with socketserver.TCPServer(("127.0.0.1", 0), Handler) as server:
    print(server.server_address[1], flush=True)
    server.serve_forever()
PY
    python3 "$WORK/http-server.py" > "$WORK/http.port" 2> "$WORK/http.err" &
    HTTP_PID=$!
    i=0
    while [ "$i" -lt 100 ] && [ ! -s "$WORK/http.port" ]; do
        sleep 0.05
        i=$((i + 1))
    done
    HTTP_PORT="$(cat "$WORK/http.port" 2>/dev/null || true)"
fi

LAST_LOG=""

# Start the simulator with a FIFO as stdin and send one line once the guest
# has opened /dev/hvc0 and announced itself.
boot_with_input() {
    local name="$1" input="$2" log fifo writer rc
    shift 2
    log="$WORK/$name.log"
    fifo="$WORK/$name.fifo"
    rm -f "$log" "$fifo"
    mkfifo "$fifo"
    (
        exec 3>"$fifo"
        local i=0
        while [ "$i" -lt "$((TIMEOUT * 10))" ]; do
            if grep -qF "$HVC_READY" "$log" 2>/dev/null; then
                break
            fi
            sleep 0.1
            i=$((i + 1))
        done
        printf '%s\n' "$input" >&3 2>/dev/null || true
        exec 3>&-
    ) &
    writer=$!

    set +e
    timeout "$TIMEOUT" "$@" < "$fifo" > "$log" 2>&1
    rc=$?
    set -e

    kill "$writer" 2>/dev/null || true
    wait "$writer" 2>/dev/null || true
    rm -f "$fifo"

    LAST_LOG="$log"
    if [ "$rc" -ne 0 ]; then
        tail -n 80 "$log" >&2 || true
        die "boot '$name' failed (simulator exit code $rc)"
    fi
}

expect_marker() {
    local log="$1" marker="$2"
    if ! grep -qF "$marker" "$log"; then
        tail -n 80 "$log" >&2 || true
        die "missing '$marker' in $log"
    fi
}

expect_pattern() {
    local log="$1" pattern="$2"
    if ! grep -qE "$pattern" "$log"; then
        tail -n 80 "$log" >&2 || true
        die "missing pattern '$pattern' in $log"
    fi
}

expect_marker_count() {
    local log="$1" marker="$2" minimum="$3" count
    count="$(grep -cF "$marker" "$log" || true)"
    if [ "$count" -lt "$minimum" ]; then
        tail -n 80 "$log" >&2 || true
        die "expected at least $minimum '$marker' in $log (got $count)"
    fi
}

expect_hetero() {
    local log="$1" with_module="$2"
    expect_marker "$log" "HETERO_REG_MAGIC_OK"
    expect_marker "$log" "HETERO_DONE_OK"
    expect_marker "$log" "HETERO_HARTS=0xf"
    expect_marker "$log" "HETERO_DOORBELL_OK"
    expect_marker "$log" "HETERO_RING_OK"
    expect_marker "$log" "RHETSIM_X86_SMOKE_HETERO_STATUS=0"
    if [ "$with_module" -ne 1 ]; then
        return 0
    fi
    expect_marker "$log" "HETERO_MSIX_OK"
    expect_marker "$log" "HETERO_IOCTL_OK"
    expect_marker "$log" "HETERO_SUM_OK"
    expect_marker "$log" "RHETSIM_X86_SMOKE_HETERO_MSIX_STATUS=0"
    expect_marker "$log" "RHETSIM_X86_SMOKE_HETERO_IOCTL_STATUS=0"
    expect_marker "$log" "HETERO_GET_VERSION_OK"
    expect_marker "$log" "HETERO_BUFFER_ALLOC_OK"
    expect_marker "$log" "HETERO_DMA_H2D_OK"
    expect_marker "$log" "HETERO_DMA_D2H_OK"
    expect_marker "$log" "HETERO_DMA_MATCH"
    expect_marker "$log" "HETERO_DMA_STATUS=0"
    expect_marker "$log" "HETERO_DMA_MSIX_OK"
    expect_marker "$log" "HETERO_BUFFER_FREE_OK"
    expect_marker "$log" "HETERO_BATCH_OK"
    expect_marker "$log" "RHETSIM_X86_SMOKE_HETERO_DMA_STATUS=0"
    expect_marker "$log" "RHETSIM_X86_SMOKE_HETERO_BATCH_STATUS=0"
    expect_marker "$log" "HETERO_GET_JOB_INFO_OK"
    expect_marker "$log" "HETERO_INNER_H2D_OK"
    expect_marker "$log" "HETERO_INNER_BATCH_OK"
    expect_marker "$log" "HETERO_INNER_CHECKSUM_OK"
    expect_marker "$log" "HETERO_INNER_WORKERS=0xf"
    expect_marker "$log" "HETERO_INNER_SUBMIT_OK"
    expect_marker "$log" "HETERO_INNER_COPY_OK"
    expect_marker "$log" "HETERO_INNER_MATCH"
    expect_marker "$log" "HETERO_INNER_STATUS=0"
    expect_marker "$log" "HETERO_INNER_MSIX_OK"
    expect_marker "$log" "RHETSIM_X86_SMOKE_HETERO_INNER_STATUS=0"
}

expect_inner_marker() {
    local log="$1" marker="$2"
    if [ ! -f "$log" ] || ! grep -qF "$marker" "$log"; then
        [ -f "$log" ] && tail -n 100 "$log" >&2 || true
        die "missing inner-OS marker '$marker' in $log"
    fi
}

expect_inner_pattern() {
    local log="$1" pattern="$2"
    if [ ! -f "$log" ] || ! grep -qE "$pattern" "$log"; then
        [ -f "$log" ] && tail -n 100 "$log" >&2 || true
        die "missing inner-OS pattern '$pattern' in $log"
    fi
}

expect_inner_os() {
    local log="$1"
    expect_inner_marker "$log" "OpenSBI"
    expect_inner_marker "$log" "Linux version"
    expect_inner_pattern "$log" "smp: Brought up .*[ ,]4 CPUs?"
    expect_inner_marker "$log" "RHETSIM_INIT_BEGIN"
    expect_inner_marker "$log" "RHETSIM_INIT_OK"
}

expect_rng() {
    local log="$1"
    if [ "$HAVE_RNG" -eq 1 ]; then
        expect_marker "$log" "RHETSIM_X86_SMOKE_HWRNG_OK"
    else
        expect_marker "$log" "RHETSIM_X86_SMOKE_HWRNG_SKIP"
    fi
}

run_quick_boot() {
    local name="$1" image="$2" input="$3" cmdline="$4"
    shift 4
    boot_with_input "$name" "$input" \
        "$SIM" -machine x86-kvm -kernel "$KERNEL" -m 512M \
        -append "$cmdline" --virtio-blk "$image" --virtio-console --virtio-rng \
        --boot-timeout "$BOOT_TIMEOUT" -nographic "$@"
}

log "booting quick mode"
run_quick_boot quick "$IMG" "$BOOT_INPUT_QUICK" "$CMDLINE"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDA_OK"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_QUICK"
expect_rng "$LAST_LOG"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_PERSIST_FRESH"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
expect_marker "$LAST_LOG" "reboot: Power down"
expect_pattern "$LAST_LOG" "PCIe Root Port"
expect_pattern "$LAST_LOG" "PCIe Endpoint"

if [ "$HAVE_HETERO" -eq 1 ]; then
    log "booting heterogeneous RISC-V SoC"
    run_quick_boot hetero "$IMG" "$BOOT_INPUT_HETERO" \
        "$CMDLINE rhetsim.hetero=1" --riscv-soc
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_hetero "$LAST_LOG" "$HAVE_HETERO_MOD"

    log "booting heterogeneous RISC-V SoC across an ACPI reboot"
    # Use a private image: the reboot marker must not leak into the later
    # dedicated reboot boot, which starts from the shared image.
    HETERO_REBOOT_IMG="$WORK/hetero-reboot.img"
    cp "$IMG" "$HETERO_REBOOT_IMG"
    run_quick_boot hetero-reboot "$HETERO_REBOOT_IMG" "$BOOT_INPUT_HETERO_REBOOT" \
        "$CMDLINE rhetsim.hetero=1 rhetsim.reboot=1" \
        --riscv-soc --max-reboots 1
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_REBOOT_REQUEST"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_REBOOT_DONE"
    expect_hetero "$LAST_LOG" "$HAVE_HETERO_MOD"
    if [ "$HAVE_HETERO_MOD" -eq 1 ]; then
        expect_marker_count "$LAST_LOG" "HETERO_DMA_MATCH" 2
        expect_marker_count "$LAST_LOG" "HETERO_BATCH_OK" 2
        expect_marker_count "$LAST_LOG" "HETERO_INNER_BATCH_OK" 2
        expect_marker_count "$LAST_LOG" "HETERO_INNER_MATCH" 2
    fi
else
    log "SKIP: heterogeneous boot (guest driver package unavailable)"
fi

HAVE_INNER_OS=0
if [ -n "$INNER_OS_DIR" ]; then
    INNER_OS_DIR="$(readlink -f "$INNER_OS_DIR")"
    for f in fw_jump.bin Image inner.dtb initramfs.cpio; do
        require_file "$INNER_OS_DIR/$f"
    done
    HAVE_INNER_OS=1
elif [ "$BUILD_INNER_OS" -eq 1 ]; then
    log "building the inner OpenSBI/Linux bundle"
    INNER_OS_DIR="$("$ROOT/scripts/build-inner-os.sh" | tail -n1)"
    require_dir "$INNER_OS_DIR"
    HAVE_INNER_OS=1
else
    log "SKIP: inner OS boot (use --inner-os <dir> or --build-inner-os)"
fi

log "booting endpoint virtio-blk"
run_quick_boot riscv-virtio "$IMG" "$BOOT_INPUT_RISCV_VIRTIO" \
    "$CMDLINE rhetsim.riscv_virtio=1" \
    --riscv-soc --riscv-soc-virtio-blk
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_OK"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_STATUS=0"
expect_marker "$LAST_LOG" "reboot: Power down"
expect_pattern "$LAST_LOG" "virtio_blk.*vdb.*32768"

log "booting endpoint virtio-blk from a manifest"
MANIFEST_RISCV_VIRTIO="$WORK/riscv-virtio.toml"
cat > "$MANIFEST_RISCV_VIRTIO" <<EOF
name = "x86-smoke-riscv-virtio"

[[units]]
id = "cpu0"
kind = "rhetsim-cpu-x86"
backend = "kvm"

[units.config]
memory_size = 536870912
payload = "$KERNEL"
cmdline = "$CMDLINE rhetsim.riscv_virtio=1"
virtio_blk = ["$IMG"]
virtio_console = true
virtio_rng = true
riscv_soc = true
riscv_soc_virtio_blk = true
console = true
EOF
boot_with_input riscv-virtio-manifest "$BOOT_INPUT_RISCV_VIRTIO" \
    "$SIM" "$MANIFEST_RISCV_VIRTIO" -nographic --time 30000000000
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_OK"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_STATUS=0"
expect_marker "$LAST_LOG" "reboot: Power down"
expect_pattern "$LAST_LOG" "virtio_blk.*vdb.*32768"

if [ "$IOMMU" -eq 1 ]; then
    log "booting endpoint virtio-blk behind virtio-iommu"
    run_quick_boot iommu "$IMG" "$BOOT_INPUT_IOMMU" \
        "$CMDLINE rhetsim.riscv_iommu=1" \
        --riscv-soc --riscv-soc-virtio-blk --riscv-soc-iommu
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_IOMMU_DRIVER_OK"
    expect_pattern "$LAST_LOG" "RHETSIM_X86_SMOKE_IOMMU_GROUPS=[1-9]"
    expect_pattern "$LAST_LOG" "RHETSIM_X86_SMOKE_IOMMU_DEVICES=[1-9]"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_IOMMU_STATUS=0"
    expect_marker "$LAST_LOG" "reboot: Power down"
    expect_pattern "$LAST_LOG" "virtio_blk.*vdb.*32768"

    MANIFEST_IOMMU="$WORK/iommu.toml"
    cat > "$MANIFEST_IOMMU" <<EOF
name = "x86-smoke-iommu"

[[units]]
id = "cpu0"
kind = "rhetsim-cpu-x86"
backend = "kvm"

[units.config]
memory_size = 536870912
payload = "$KERNEL"
cmdline = "$CMDLINE rhetsim.riscv_iommu=1"
virtio_blk = ["$IMG"]
virtio_console = true
virtio_rng = true
riscv_soc = true
riscv_soc_virtio_blk = true
riscv_soc_iommu = true
console = true
EOF
    boot_with_input iommu-manifest "$BOOT_INPUT_IOMMU" \
        "$SIM" "$MANIFEST_IOMMU" -nographic --time 30000000000
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_IOMMU_DRIVER_OK"
    expect_pattern "$LAST_LOG" "RHETSIM_X86_SMOKE_IOMMU_GROUPS=[1-9]"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_IOMMU_STATUS=0"
    expect_marker "$LAST_LOG" "reboot: Power down"
else
    log "SKIP: virtio-iommu boot (use --iommu or X86_SMOKE_IOMMU=1)"
fi

HAVE_M5D=0
if [ -n "$M5D_DIR" ]; then
    M5D_DIR="$(readlink -f "$M5D_DIR")"
    for f in fw_jump.bin Image inner.dtb initramfs.cpio; do
        require_file "$M5D_DIR/$f"
    done
    HAVE_M5D=1
elif [ "$BUILD_M5D" -eq 1 ]; then
    log "building the M5-D inner virtio bundle"
    M5D_DIR="$("$ROOT/scripts/build-inner-os.sh" --m5d | tail -n1)"
    require_dir "$M5D_DIR"
    HAVE_M5D=1
else
    log "SKIP: M5-D inner virtio service (use --m5d <dir> or --build-m5d)"
fi

if [ "$HAVE_M5D" -eq 1 ]; then
    log "booting M5-D inner virtio service ($M5D_DIR)"
    M5D_LOG="$WORK/m5d-uart.log"
    rm -f "$M5D_LOG"
    run_quick_boot m5d "$IMG" "$BOOT_INPUT_M5D" \
        "$CMDLINE rhetsim.riscv_virtio=1 rhetsim.riscv_virtio_inner=1" \
        --riscv-soc --inner-os "$M5D_DIR" --riscv-soc-virtio-inner \
        --inner-uart-log "$M5D_LOG"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_M5D_WAIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_M5D_DONE"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_STATUS=0"
    expect_marker "$LAST_LOG" "reboot: Power down"
    expect_inner_marker "$M5D_LOG" "RHETSIM_INIT_OK"
    expect_inner_marker "$M5D_LOG" "M5D_SERVICE_READY"
    expect_inner_marker "$M5D_LOG" "M5D_SERVICE_CMD"

    log "booting M5-D inner virtio service from a manifest"
    MANIFEST_M5D="$WORK/m5d-manifest.toml"
    M5D_MANIFEST_LOG="$WORK/m5d-manifest-uart.log"
    cat > "$MANIFEST_M5D" <<EOF
name = "x86-smoke-m5d"

[[units]]
id = "cpu0"
kind = "rhetsim-cpu-x86"
backend = "kvm"

[units.config]
memory_size = 536870912
payload = "$KERNEL"
cmdline = "$CMDLINE rhetsim.riscv_virtio=1 rhetsim.riscv_virtio_inner=1"
virtio_blk = ["$IMG"]
virtio_console = true
virtio_rng = true
riscv_soc = true
riscv_soc_inner_os = "$M5D_DIR"
riscv_soc_inner_uart_log = "$M5D_MANIFEST_LOG"
riscv_soc_virtio_inner = true
console = true
EOF
    rm -f "$M5D_MANIFEST_LOG"
    boot_with_input m5d-manifest "$BOOT_INPUT_M5D" \
        "$SIM" "$MANIFEST_M5D" -nographic --time 200000000000
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_M5D_WAIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_M5D_DONE"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_VDB_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_MATCH"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_RISCV_VIRTIO_STATUS=0"
    expect_marker "$LAST_LOG" "reboot: Power down"
    expect_inner_marker "$M5D_MANIFEST_LOG" "M5D_SERVICE_READY"
    expect_inner_marker "$M5D_MANIFEST_LOG" "M5D_SERVICE_CMD"
fi

if [ "$VDPA" -eq 1 ] && [ "$HAVE_VDPA" -eq 1 ] && [ "$HAVE_M5D" -eq 1 ]; then
    log "booting endpoint through host Linux vDPA"
    VDPA_LOG="$WORK/vdpa-uart.log"
    rm -f "$VDPA_LOG"
    run_quick_boot vdpa "$IMG" "$BOOT_INPUT_VDPA" \
        "$CMDLINE rhetsim.riscv_vdpa=1" \
        --riscv-soc --riscv-soc-vdpa --inner-os "$M5D_DIR" \
        --inner-uart-log "$VDPA_LOG"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_WAIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_DONE"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_BDF_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_UNBIND_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_MODULES_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_IOMMU_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_BIND_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_MGMTDEV_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_ADD_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_DEV_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_VDB_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_MATCH"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_STATUS=0"
    expect_marker "$LAST_LOG" "reboot: Power down"
    expect_pattern "$LAST_LOG" "virtio_blk.*vdb.*32768"
    expect_inner_marker "$VDPA_LOG" "M5D_SERVICE_READY"
    expect_inner_marker "$VDPA_LOG" "M5D_SERVICE_CMD"

    log "booting endpoint through host Linux vDPA from a manifest"
    MANIFEST_VDPA="$WORK/vdpa-manifest.toml"
    VDPA_MANIFEST_LOG="$WORK/vdpa-manifest-uart.log"
    cat > "$MANIFEST_VDPA" <<EOF
name = "x86-smoke-vdpa"

[[units]]
id = "cpu0"
kind = "rhetsim-cpu-x86"
backend = "kvm"

[units.config]
memory_size = 536870912
payload = "$KERNEL"
cmdline = "$CMDLINE rhetsim.riscv_vdpa=1"
virtio_blk = ["$IMG"]
virtio_console = true
virtio_rng = true
riscv_soc = true
riscv_soc_inner_os = "$M5D_DIR"
riscv_soc_inner_uart_log = "$VDPA_MANIFEST_LOG"
riscv_soc_vdpa = true
console = true
EOF
    rm -f "$VDPA_MANIFEST_LOG"
    boot_with_input vdpa-manifest "$BOOT_INPUT_VDPA" \
        "$SIM" "$MANIFEST_VDPA" -nographic --time 200000000000
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_MODULES_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_IOMMU_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_BIND_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_MGMTDEV_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_ADD_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_DEV_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_MATCH"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDPA_STATUS=0"
    expect_marker "$LAST_LOG" "reboot: Power down"
    expect_inner_marker "$VDPA_MANIFEST_LOG" "M5D_SERVICE_READY"
    expect_inner_marker "$VDPA_MANIFEST_LOG" "M5D_SERVICE_CMD"
elif [ "$VDPA" -eq 1 ]; then
    log "SKIP: vDPA boot (needs --m5d/--build-m5d and host vDPA tooling)"
fi

if [ "$HAVE_INNER_OS" -eq 1 ]; then
    log "booting inner OpenSBI/Linux ($INNER_OS_DIR)"
    INNER_LOG="$WORK/inner-os-uart.log"
    rm -f "$INNER_LOG"
    run_quick_boot inner-os "$IMG" "$BOOT_INPUT_INNER_OS" \
        "$CMDLINE rhetsim.inner_os=1" \
        --riscv-soc --inner-os "$INNER_OS_DIR" --inner-uart-log "$INNER_LOG"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INNER_OS_WAIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INNER_OS_DONE"
    expect_marker "$LAST_LOG" "reboot: Power down"
    expect_inner_os "$INNER_LOG"

    log "booting inner OpenSBI/Linux from a manifest"
    MANIFEST_INNER_OS="$WORK/inner-os-manifest.toml"
    cat > "$MANIFEST_INNER_OS" <<EOF
name = "x86-smoke-inner-os"

[[units]]
id = "cpu0"
kind = "rhetsim-cpu-x86"
backend = "kvm"

[units.config]
memory_size = 536870912
payload = "$KERNEL"
cmdline = "$CMDLINE rhetsim.inner_os=1"
virtio_blk = ["$IMG"]
virtio_console = true
virtio_rng = true
riscv_soc = true
riscv_soc_inner_os = "$INNER_OS_DIR"
riscv_soc_inner_uart_log = "$WORK/inner-os-manifest-uart.log"
console = true
EOF
    rm -f "$WORK/inner-os-manifest-uart.log"
    boot_with_input inner-os-manifest "$BOOT_INPUT_INNER_OS" \
        "$SIM" "$MANIFEST_INNER_OS" -nographic --time 200000000000
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INNER_OS_WAIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INNER_OS_DONE"
    expect_marker "$LAST_LOG" "reboot: Power down"
    expect_inner_os "$WORK/inner-os-manifest-uart.log"
fi

if [ -n "$HTTP_PORT" ]; then
    log "booting user-mode network (host HTTP port $HTTP_PORT)"
    run_quick_boot usernet "$IMG" "$BOOT_INPUT_USERNET" \
        "$CMDLINE rhetsim.usernet=1 rhetsim.http_port=$HTTP_PORT" \
        --virtio-net --net-backend user
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_NET_DHCP_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_NET_PING_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_NET_HTTP_OK"
else
    log "SKIP: user-mode network boot (python3 or HTTP server unavailable)"
fi

MANIFEST="$WORK/x86-smoke.toml"
cat > "$MANIFEST" <<EOF
name = "x86-smoke"

[[units]]
id = "cpu0"
kind = "rhetsim-cpu-x86"
backend = "kvm"

[units.config]
memory_size = 536870912
payload = "$KERNEL"
cmdline = "$CMDLINE rhetsim.hetero=1"
virtio_blk = ["$IMG", "$SCRATCH"]
virtio_console = true
virtio_rng = true
riscv_soc = true
console = true
EOF

log "booting manifest mode"
boot_with_input manifest "$BOOT_INPUT_MANIFEST" "$SIM" "$MANIFEST" -nographic
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDB_OK"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_MANIFEST"
expect_rng "$LAST_LOG"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_PERSIST_EXISTING"
expect_hetero "$LAST_LOG" "$HAVE_HETERO_MOD"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
expect_marker "$LAST_LOG" "reboot: Power down"

log "booting INTx mode (pci=nomsi)"
run_quick_boot intx "$IMG" "$BOOT_INPUT_INTX" "$CMDLINE pci=nomsi"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDA_OK"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_INTX"
expect_rng "$LAST_LOG"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_PERSIST_EXISTING"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
expect_marker "$LAST_LOG" "reboot: Power down"

log "booting reboot mode (ACPI reset)"
run_quick_boot reboot "$IMG" "$BOOT_INPUT_REBOOT" "$CMDLINE rhetsim.reboot=1" \
    --max-reboots 1
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_REBOOT_REQUEST"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_REBOOT_DONE"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_REBOOT"
expect_rng "$LAST_LOG"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
expect_marker "$LAST_LOG" "reboot: Power down"
[ "$(grep -c 'Linux version' "$LAST_LOG")" -ge 2 ] ||
    die "reboot boot did not reboot (single Linux boot)"

log "booting multi-disk mode"
run_quick_boot multidisk "$IMG" "$BOOT_INPUT_MULTIDISK" "$CMDLINE" \
    --virtio-blk "$SCRATCH"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDB_OK"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_MULTIDISK"
expect_rng "$LAST_LOG"
expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
expect_marker "$LAST_LOG" "reboot: Power down"

QCOW2_TESTED=0
if command -v qemu-img >/dev/null 2>&1; then
    require_cmd sha256sum
    log "converting the rootfs to qcow2"
    rm -f "$QCOW" "$QCOW.cow"
    qemu-img convert -f raw -O qcow2 "$IMG" "$QCOW"
    base_sha="$(sha256sum "$QCOW" | awk '{print $1}')"

    log "booting qcow2 (read-only base, COW overlay)"
    run_quick_boot qcow2 "$QCOW" "$BOOT_INPUT_QCOW2" "$CMDLINE"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDA_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_QCOW2"
    expect_rng "$LAST_LOG"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_PERSIST_EXISTING"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
    expect_marker "$LAST_LOG" "reboot: Power down"
    [ -s "$QCOW.cow" ] || die "qcow2 boot did not create a COW overlay"
    [ "$(sha256sum "$QCOW" | awk '{print $1}')" = "$base_sha" ] ||
        die "qcow2 base image changed during boot"

    log "rebooting qcow2 to reopen the COW overlay"
    run_quick_boot qcow2-reopen "$QCOW" "$BOOT_INPUT_QCOW2_REOPEN" "$CMDLINE"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_QCOW2_REOPEN"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
    expect_marker "$LAST_LOG" "reboot: Power down"
    [ "$(sha256sum "$QCOW" | awk '{print $1}')" = "$base_sha" ] ||
        die "qcow2 base image changed after reopening the overlay"

    log "booting compressed qcow2 (qemu-img convert -c)"
    rm -f "$QCOW_COMPRESSED" "$QCOW_COMPRESSED.cow"
    qemu-img convert -f raw -O qcow2 -c "$IMG" "$QCOW_COMPRESSED"
    compressed_sha="$(sha256sum "$QCOW_COMPRESSED" | awk '{print $1}')"
    run_quick_boot qcow2-compressed "$QCOW_COMPRESSED" \
        "$BOOT_INPUT_QCOW2_COMPRESSED" "$CMDLINE"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_VDA_OK"
    expect_marker "$LAST_LOG" \
        "RHETSIM_X86_SMOKE_HVC_INPUT: $BOOT_INPUT_QCOW2_COMPRESSED"
    expect_rng "$LAST_LOG"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_PERSIST_EXISTING"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_DONE"
    expect_marker "$LAST_LOG" "reboot: Power down"
    [ -s "$QCOW_COMPRESSED.cow" ] ||
        die "compressed qcow2 boot did not create a COW overlay"
    [ "$(sha256sum "$QCOW_COMPRESSED" | awk '{print $1}')" = "$compressed_sha" ] ||
        die "compressed qcow2 base image changed during boot"
    QCOW2_TESTED=1
    log "qcow2 base image unchanged; COW overlay persisted"
else
    warn "qemu-img not found; skipping the qcow2 case"
fi

if [ "$QCOW2_TESTED" -eq 1 ]; then
    log "x86 smoke test passed (raw quick + manifest + INTx + reboot + multi-disk, qcow2 COW + compressed)"
else
    log "x86 smoke test passed (raw quick + manifest + INTx + reboot + multi-disk; qcow2 skipped)"
fi
if [ "$KEEP" -eq 1 ]; then
    log "logs kept under $WORK"
fi
