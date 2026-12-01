# riscv-virt-advanced

RISC-V `riscv-virt` instance using the simulator's `advanced` reference
platform: two harts with the complete standard CPU profile
(`rhetsim-rv64-advanced`, including F/D), a Linux kernel built with
`CONFIG_FPU=y`, and the prebuilt BusyBox initramfs.

Use it when a guest needs floating point (for example an lp64d distribution
rootfs). The default `riscv-virt-2hart` instance is `rv64imac` (no F/D).

The instance boots the distribution image declared in `[distro]` by default;
`--platform` selects the built BusyBox image instead:

```bash
./run.sh create riscv-virt-advanced
./run.sh build riscv-virt-advanced
./run.sh start riscv-virt-advanced            # distribution image
./run.sh start riscv-virt-advanced --platform # built platform Image + initramfs
./run.sh test boot riscv-virt-advanced        # platform boot markers
```

The platform manifest and DTB are copied from
`platforms/reference/server/riscv-virt-advanced.{toml,dtb}` to
`bin/platform.toml` and `bin/riscv-virt.dtb` at build time.

## Booting a distribution image

The definition declares the host-local runtime inputs in `[distro]` and selects
them with `[run] boot = "distro"`:

```toml
[run]
boot = "distro"

[distro]
image = "/mnt/hgfs/share/ubuntu-22.04-server-cloudimg-riscv64.img"
kernel = "/tmp/ubuntu2204-inspect/vmlinuz"
memory = "2G"
fdt_addr = "0x90000000"
append = "console=ttyS0 earlycon=sbi root=/dev/vda1 rw rootwait init=/bin/bash"
```

`./run.sh start riscv-virt-advanced` then boots that image. The platform kernel
has no virtio-mmio/block or ext4 support, so the kernel must come from the
image. Ubuntu cloud images ship `/boot/vmlinuz-*` on their boot partition
(`VIRTIO_MMIO`, `VIRTIO_BLK` and `EXT4` are built in, so `/dev/vda1` can be
mounted without an initrd):

```bash
debugfs -R 'dump /boot/vmlinuz-6.8.0-146-generic /tmp/vmlinuz' boot-partition.img
```

How the pieces map onto the instance lifecycle:

- `build` also builds the OpenSBI variant with `FW_JUMP_FDT_ADDR=fdt_addr` and
  installs it as `bin/fw_jump.distro.bin`; the default OpenSBI FDT relocation
  (`0x82200000`) overlaps a large distribution kernel.
- `start` reads `[distro]` from the materialized instance config and adds
  `--memory`, `--virtio-blk`, `--dtb-addr` and `--append` unless the
  corresponding simulator flag or `RHETSIM_*` override is given.
- `start --platform` (or `RHETSIM_BOOT=platform`) boots the built platform
  Image/initramfs; `test boot`, `test boot-matrix` and `bench` use that mode.
- `--batch --steps 4000000000` for a non-interactive boot. For a
  cloud-init/systemd boot, remove `init=/bin/bash` from `append` and set
  `initrd` for a distribution initrd (cloud images also need a NoCloud seed
  disk for login credentials).
- Raw images are written in place; qcow2 images stay read-only and guest writes
  go to a persistent `<image>.cow` overlay next to them.
- `[distro]` paths are host-local and are not build inputs. After editing them
  run `./run.sh update riscv-virt-advanced`; rebuild when `fdt_addr` changes so
  `bin/fw_jump.distro.bin` matches.

## Networking

The instance attaches one virtio-mmio NIC declared by `[net]`:

```toml
[net]
backend = "user"
```

`user` uses slirp's user-mode network: the guest address is `10.0.2.15/24`,
the gateway/host alias is `10.0.2.2`, and DNS is proxied at `10.0.2.3`. Other
backends are `null`, `loopback`, `socket-connect:HOST:PORT`,
`socket-listen:HOST:PORT` and `tap[:NAME]`; `--virtio-net` / `--net-backend`
on `start` override the config. The NIC sits after any virtio-blk disks in the
virtio-mmio window.

The platform BusyBox kernel builds `VIRTIO_MMIO` and `VIRTIO_NET` in, so the
NIC is usable from the BusyBox shell (the initramfs exposes `ip`/`ifconfig`
but not a `ping` symlink):

```bash
~ # ip link set eth0 up
~ # ip addr add 10.0.2.15/24 dev eth0
~ # busybox ping -c 1 10.0.2.2
```

Ubuntu's 6.8 kernel also builds `virtio_net` in, so the distribution shell can
use the NIC with the same commands (`ping` is available there).

## PCIe

The instance exposes a QEMU-virt PCIe host bridge when `[pcie]` is set:

```toml
[pcie]
net_backend = "user"
```

- ECAM at `0x3000_0000` (16 buses) and a 1 GiB 32-bit memory window at
  `0x4000_0000`; Linux binds it through `pci-host-ecam-generic`.
- One virtio-pci function sits behind root port `00:04.0`. Its INTx line is
  PLIC source 32; the DTB deliberately describes no MSI controller, so the
  guest uses legacy INTx. A one-off `pcieport ... Spurious native interrupt!`
  message is harmless (shared legacy PME line).
- With the default `[net]` and `[pcie]` sections the guest has two NICs:
  virtio-mmio (`52:54:00:12:34:56`, PLIC 1) and virtio-pci
  (`52:54:00:12:34:57`, PLIC 32). They probe as `eth0`/`eth1`; the PCIe one
  is the netdev under
  `/sys/bus/pci/devices/0000:01:00.0/virtio*/net`.
- Both the platform kernel and the Ubuntu image build PCI,
  `PCI_HOST_GENERIC` and `VIRTIO_PCI` in. With `init=/bin/bash`, mount sysfs
  first (`mount -t sysfs sysfs /sys`) before inspecting the PCI tree.
- Configure it like the mmio NIC:

```bash
~ # ip link set eth1 up
~ # ip addr add 10.0.2.15/24 dev eth1
~ # ping 10.0.2.2
```

## Poweroff and reboot

The reference DTB describes the QEMU-virt SiFive test finisher at `0x100000`
with its `syscon-poweroff`/`syscon-reboot` consumers. OpenSBI registers it as
its system reset device, so Linux uses SBI SRST for `poweroff` and `reboot`.
`[run] max_reboots = "3"` allows up to three guest-requested reboots; each one
rebuilds the machine (DRAM, CPUs, CLINT, PLIC, virtio devices and the
firmware/kernel/DTB) while the UART console continues.

With the platform BusyBox initramfs, PID 1 is a plain shell, so force the
syscall:

```bash
~ # poweroff -f
~ # reboot -f
```

The same applies to the Ubuntu image booted with `init=/bin/bash`; with systemd
as PID 1 the plain `poweroff`/`reboot` commands work.
