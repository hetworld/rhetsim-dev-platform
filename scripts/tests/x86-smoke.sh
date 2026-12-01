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
CMDLINE="console=ttyS0 earlycon=uart8250,io,0x3f8,115200n8 nokaslr root=/dev/vda rw rootwait rootfstype=ext4 init=/init"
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
    if [ -x /hetero-test ]; then
        /hetero-test
        echo "RHETSIM_X86_SMOKE_HETERO_STATUS=$?"
    else
        echo RHETSIM_X86_SMOKE_HETERO_MISSING
    fi
    if [ -f /hetero-msix.ko ]; then
        /bin/busybox insmod /hetero-msix.ko
        echo "RHETSIM_X86_SMOKE_HETERO_MSIX_STATUS=$?"
    fi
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

# Static guest program for the heterogeneous RISC-V SoC boot: find the PCI
# function, mmap its 1 MiB BAR, check the shared window and ring the doorbell.
HETERO_TEST="$WORK/rootfs/hetero-test"
if command -v gcc >/dev/null 2>&1; then
    cat > "$WORK/hetero-test.c" <<'HETERO_C'
#include <dirent.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

#define VENDOR 0x1b36
#define DEVICE 0x5256
#define BAR_SIZE 0x100000u
#define WINDOW_OFFSET 0x1000u
#define MAGIC 0x52534f43u
#define DONE 0x52534f44ull

static int read_hex(const char *path, unsigned *value) {
    FILE *file = fopen(path, "r");
    if (!file) return -1;
    int count = fscanf(file, "%x", value);
    fclose(file);
    return count == 1 ? 0 : -1;
}

int main(void) {
    DIR *dir = opendir("/sys/bus/pci/devices");
    if (!dir) {
        printf("HETERO_SYSFS_MISSING\n");
        return 1;
    }
    char base[512] = {0};
    char path[600];
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        unsigned vendor = 0, device = 0;
        if (entry->d_name[0] == '.') continue;
        snprintf(path, sizeof(path), "/sys/bus/pci/devices/%s/vendor", entry->d_name);
        if (read_hex(path, &vendor) != 0) continue;
        snprintf(path, sizeof(path), "/sys/bus/pci/devices/%s/device", entry->d_name);
        if (read_hex(path, &device) != 0) continue;
        if (vendor == VENDOR && device == DEVICE) {
            snprintf(base, sizeof(base), "/sys/bus/pci/devices/%s", entry->d_name);
            break;
        }
    }
    closedir(dir);
    if (!base[0]) {
        printf("HETERO_DEVICE_MISSING\n");
        return 1;
    }
    snprintf(path, sizeof(path), "%s/resource0", base);
    int fd = open(path, O_RDWR | O_SYNC);
    if (fd < 0) {
        printf("HETERO_OPEN_FAILED\n");
        return 1;
    }
    volatile uint8_t *bar = mmap(NULL, BAR_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (bar == MAP_FAILED) {
        printf("HETERO_MMAP_FAILED\n");
        return 1;
    }
    volatile uint32_t *regs = (volatile uint32_t *)bar;
    if (regs[0] != MAGIC) {
        printf("HETERO_MAGIC_BAD=0x%08x\n", regs[0]);
        return 1;
    }
    printf("HETERO_REG_MAGIC_OK\n");
    volatile uint64_t *shared = (volatile uint64_t *)(bar + WINDOW_OFFSET);
    int i;
    for (i = 0; i < 5000; i++) {
        if (shared[0] == DONE) break;
        usleep(1000);
    }
    if (shared[0] != DONE) {
        printf("HETERO_DONE_MISSING=0x%llx\n", (unsigned long long)shared[0]);
        return 1;
    }
    printf("HETERO_DONE_OK\n");
    unsigned mask = 0;
    for (i = 0; i < 4; i++) {
        if (shared[2 + i] == 1) mask |= 1u << i;
    }
    printf("HETERO_HARTS=0x%x\n", mask);
    if (mask != 0xf) return 1;
    uint32_t doorbell = 0x12345678u;
    regs[2] = doorbell;
    for (i = 0; i < 5000; i++) {
        if (shared[1] == doorbell) break;
        usleep(1000);
    }
    if (shared[1] != doorbell) {
        printf("HETERO_DOORBELL_TIMEOUT\n");
        return 1;
    }
    printf("HETERO_DOORBELL_OK\n");

    volatile uint64_t *req = (volatile uint64_t *)(bar + WINDOW_OFFSET + 0x40);
    volatile uint64_t *cmp = (volatile uint64_t *)(bar + WINDOW_OFFSET + 0x140);
    req[0] = 5;
    req[1] = 6;
    req[2] = 100;
    req[3] = 200;
    *(volatile uint32_t *)(bar + WINDOW_OFFSET + 0x34) = 2;
    __sync_synchronize();
    regs[2] = 0xAA55;
    for (i = 0; i < 5000; i++) {
        if (*(volatile uint32_t *)(bar + WINDOW_OFFSET + 0x3c) >= 2) break;
        usleep(1000);
    }
    if (*(volatile uint32_t *)(bar + WINDOW_OFFSET + 0x3c) < 2 || cmp[0] != 11 || cmp[2] != 300) {
        printf("HETERO_RING_BAD req_tail=%u req_head=%u cmp_tail=%u cmp0=0x%llx cmp2=0x%llx echo=0x%llx\n",
               *(volatile uint32_t *)(bar + WINDOW_OFFSET + 0x34),
               *(volatile uint32_t *)(bar + WINDOW_OFFSET + 0x30),
               *(volatile uint32_t *)(bar + WINDOW_OFFSET + 0x3c),
               (unsigned long long)cmp[0], (unsigned long long)cmp[2],
               (unsigned long long)shared[1]);
        return 1;
    }
    printf("HETERO_RING_OK\n");
    return 0;
}
HETERO_C
    if gcc -static -O2 -o "$HETERO_TEST" "$WORK/hetero-test.c"; then
        chmod 755 "$HETERO_TEST"
    else
        rm -f "$HETERO_TEST"
    fi
fi

# Optional guest kernel module: enables MSI-X, submits the same ring requests
# and waits for the interrupt. The kernel headers were built with gcc-12, so
# the module is only built when a compatible compiler is available.
HETERO_MOD="$WORK/rootfs/hetero-msix.ko"
HETERO_CC="${HETERO_CC:-$(command -v gcc-12 2>/dev/null || true)}"
HETERO_BUILD="/lib/modules/$(uname -r)/build"
if [ -n "$HETERO_CC" ] && [ -d "$HETERO_BUILD" ]; then
    mkdir -p "$WORK/hetero-mod"
    cat > "$WORK/hetero-mod/hetero_msix.c" <<'HETERO_MOD_C'
#include <linux/completion.h>
#include <linux/delay.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/pci.h>

#define HETERO_VENDOR 0x1b36
#define HETERO_DEVICE 0x5256
#define BAR_SIZE 0x100000
#define WINDOW_OFFSET 0x1000
#define REG_DOORBELL 0x08
#define REQ_TAIL (WINDOW_OFFSET + 0x34)
#define CMP_TAIL (WINDOW_OFFSET + 0x3c)
#define REQ_RING (WINDOW_OFFSET + 0x40)
#define CMP_RING (WINDOW_OFFSET + 0x140)
#define HETERO_MAGIC 0x52534f43u
#define HETERO_DONE 0x52534f44ULL

static int irq_hits;
static struct completion irq_seen;

static irqreturn_t hetero_irq(int irq, void *data)
{
	(void)irq;
	(void)data;
	irq_hits++;
	complete(&irq_seen);
	return IRQ_HANDLED;
}

static int hetero_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	const u64 arg0[3] = { 2, 10, 0x100 };
	const u64 arg1[3] = { 3, 20, 0x200 };
	const u64 want[3] = { 5, 30, 0x300 };
	void __iomem *bar;
	int ret, i, ok = 1, seen;
	u64 done = 0;
	u32 cmp = 0, req_base = 0, cmp_base = 0;

	(void)id;
	ret = pci_enable_device(pdev);
	if (ret)
		return ret;
	pci_set_master(pdev);
	bar = pci_iomap(pdev, 0, BAR_SIZE);
	if (!bar) {
		ret = -ENOMEM;
		goto err_disable;
	}
	if (ioread32(bar) != HETERO_MAGIC) {
		pr_err("hetero: bad BAR magic\n");
		ret = -ENODEV;
		goto err_unmap;
	}
	ret = pci_alloc_irq_vectors(pdev, 1, 1, PCI_IRQ_MSIX);
	if (ret < 0) {
		pr_err("hetero: pci_alloc_irq_vectors failed: %d\n", ret);
		goto err_unmap;
	}
	init_completion(&irq_seen);
	ret = request_irq(pci_irq_vector(pdev, 0), hetero_irq, 0,
			  "hetero-riscv-soc", NULL);
	if (ret) {
		pr_err("hetero: request_irq failed: %d\n", ret);
		goto err_vectors;
	}
	for (i = 0; i < 3000; i++) {
		done = readq(bar + WINDOW_OFFSET);
		if (done == HETERO_DONE)
			break;
		msleep(1);
	}
	if (done != HETERO_DONE) {
		pr_err("hetero: firmware DONE missing\n");
		ret = -ETIMEDOUT;
		goto err_irq;
	}
	req_base = ioread32(bar + REQ_TAIL);
	cmp_base = ioread32(bar + CMP_TAIL);
	for (i = 0; i < 3; i++) {
		u32 slot = (req_base + i) & 15;
		writeq(arg0[i], bar + REQ_RING + slot * 16);
		writeq(arg1[i], bar + REQ_RING + slot * 16 + 8);
	}
	wmb();
	iowrite32(req_base + 3, bar + REQ_TAIL);
	wmb();
	iowrite32(0x55, bar + REG_DOORBELL);
	for (i = 0; i < 3000; i++) {
		cmp = ioread32(bar + CMP_TAIL);
		if (cmp >= cmp_base + 3)
			break;
		msleep(1);
	}
	seen = wait_for_completion_timeout(&irq_seen, msecs_to_jiffies(1000));
	for (i = 0; i < 3; i++) {
		u32 slot = (cmp_base + i) & 15;
		u64 result = readq(bar + CMP_RING + slot * 16);
		u64 status = readq(bar + CMP_RING + slot * 16 + 8);
		if (result != want[i] || status != 0)
			ok = 0;
	}
	if (seen <= 0) {
		pr_err("hetero: no MSI-X interrupt (irqs=%d)\n", irq_hits);
		ok = 0;
	}
	pr_info("hetero: HETERO_MSIX_OK irqs=%d cmp=%u\n", irq_hits, cmp);
	pr_info("hetero: %s\n", ok ? "HETERO_RING_OK" : "HETERO_RING_BAD");
	if (!ok) {
		ret = -EIO;
		goto err_irq;
	}
	return 0;

err_irq:
	free_irq(pci_irq_vector(pdev, 0), NULL);
err_vectors:
	pci_free_irq_vectors(pdev);
err_unmap:
	pci_iounmap(pdev, bar);
err_disable:
	pci_disable_device(pdev);
	return ret;
}

static void hetero_remove(struct pci_dev *pdev)
{
	free_irq(pci_irq_vector(pdev, 0), NULL);
	pci_free_irq_vectors(pdev);
	pci_iounmap(pdev, pci_iomap(pdev, 0, BAR_SIZE));
	pci_disable_device(pdev);
}

static const struct pci_device_id hetero_ids[] = {
	{ PCI_DEVICE(HETERO_VENDOR, HETERO_DEVICE) },
	{ 0 }
};
MODULE_DEVICE_TABLE(pci, hetero_ids);

static struct pci_driver hetero_driver = {
	.name = "hetero-riscv-soc",
	.id_table = hetero_ids,
	.probe = hetero_probe,
	.remove = hetero_remove,
};
module_pci_driver(hetero_driver);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("RhetSim heterogeneous RISC-V SoC PCIe endpoint test");
HETERO_MOD_C
    cat > "$WORK/hetero-mod/Makefile" <<'HETERO_MOD_MK'
obj-m := hetero_msix.o
HETERO_MOD_MK
    if make -C "$HETERO_BUILD" M="$WORK/hetero-mod" CC="$HETERO_CC" modules \
        >"$WORK/hetero-mod.log" 2>&1; then
        cp "$WORK/hetero-mod/hetero_msix.ko" "$HETERO_MOD"
    else
        log "SKIP: hetero MSI-X module build failed (see $WORK/hetero-mod.log)"
    fi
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

if [ -x "$HETERO_TEST" ]; then
    log "booting heterogeneous RISC-V SoC"
    run_quick_boot hetero "$IMG" "$BOOT_INPUT_HETERO" \
        "$CMDLINE rhetsim.hetero=1" --riscv-soc
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_INIT"
    expect_marker "$LAST_LOG" "HETERO_REG_MAGIC_OK"
    expect_marker "$LAST_LOG" "HETERO_DONE_OK"
    expect_marker "$LAST_LOG" "HETERO_HARTS=0xf"
    expect_marker "$LAST_LOG" "HETERO_DOORBELL_OK"
    expect_marker "$LAST_LOG" "HETERO_RING_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HETERO_STATUS=0"
    if [ -f "$HETERO_MOD" ]; then
        expect_marker "$LAST_LOG" "HETERO_MSIX_OK"
        expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HETERO_MSIX_STATUS=0"
    fi
else
    log "SKIP: heterogeneous boot (static gcc unavailable)"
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
expect_marker "$LAST_LOG" "HETERO_DONE_OK"
expect_marker "$LAST_LOG" "HETERO_HARTS=0xf"
expect_marker "$LAST_LOG" "HETERO_DOORBELL_OK"
expect_marker "$LAST_LOG" "HETERO_RING_OK"
if [ -f "$HETERO_MOD" ]; then
    expect_marker "$LAST_LOG" "HETERO_MSIX_OK"
    expect_marker "$LAST_LOG" "RHETSIM_X86_SMOKE_HETERO_MSIX_STATUS=0"
fi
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
