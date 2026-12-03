# riscv-virt-advanced

RISC-V `riscv-virt` instance using the simulator's `advanced` reference
platform: two harts with the complete standard CPU profile
(`rhetsim-rv64-advanced`, including F/D), a Linux kernel built with
`CONFIG_FPU=y`, and the prebuilt BusyBox initramfs.

Use it when a guest needs floating point (for example an lp64d distribution
rootfs). The default `riscv-virt` instance is `rv64imac` (no F/D).

The instance boots the distribution image declared in `[distro]` by default;
`--platform` selects the built BusyBox image instead:

```bash
./run.sh create riscv-virt-advanced
./run.sh build riscv-virt-advanced
./run.sh start riscv-virt-advanced --steps 4000000000  # distribution image
./run.sh start riscv-virt-advanced --platform          # built platform Image + initramfs
./run.sh test boot riscv-virt-advanced                 # platform boot markers
```

The distribution kernel needs a larger step budget than the CLI default
(100M); the command above uses 4B steps and reaches the root shell in about
a minute. The platform boot test uses the default budget.

At build time the simulator flattens
`platforms/reference/server/riscv-virt-advanced/machine.toml` into
`bin/platform.toml` and copies its SoC DTB
(`soc/riscv-virt-advanced.dtb`) to `bin/riscv-virt.dtb`.

## Booting a distribution image

The definition declares the host-local runtime inputs in `[distro]` and selects
them with `[run] boot = "distro"`:

```toml
[run]
boot = "distro"

[distro]
image = "/home/leo/leo/file/img/ubuntu-22.04-server-cloudimg-riscv64.img"
kernel = "/home/leo/leo/file/img/ubuntu2204-boot/vmlinuz"
memory = "2G"
fdt_addr = "0x90000000"
append = "console=ttyS0 earlycon=sbi root=/dev/vda1 rw rootwait init=/bin/bash"
# Attach the root disk through virtio-pci; `mmio` is the default.
transport = "pci"
```

`./run.sh start riscv-virt-advanced` then boots that image. The platform kernel
has no ext4 support or distribution userspace, so the kernel must come from the
image. Ubuntu cloud images ship `/boot/vmlinuz-*` on their boot partition
(`VIRTIO_PCI`, `VIRTIO_BLK` and `EXT4` are built in, so `/dev/vda1` can be
mounted without an initrd):

```bash
debugfs -R 'dump /boot/vmlinuz-6.8.0-146-generic /tmp/vmlinuz' boot-partition.img
```

How the pieces map onto the instance lifecycle:

- `build` also builds the OpenSBI variant with `FW_JUMP_FDT_ADDR=fdt_addr` and
  installs it as `bin/fw_jump.distro.bin`; the default OpenSBI FDT relocation
  (`0x82200000`) overlaps a large distribution kernel.
- `start` reads `[distro]` from the materialized instance config and adds
  `--memory`, the disk flag selected by `transport` (`--virtio-blk` for
  `mmio`, `--pci-virtio-blk` for `pci`), `--dtb-addr` and `--append` unless
  the corresponding simulator flag or `RHETSIM_*` override is given.
- `start --platform` (or `RHETSIM_BOOT=platform`) boots the built platform
  Image/initramfs; `test boot`, `test boot-matrix` and `bench` use that mode.
- `--batch --steps 4000000000` for a non-interactive boot. For a
  cloud-init/systemd boot, remove `init=/bin/bash` from `append` and set
  `initrd` for a distribution initrd (cloud images also need a NoCloud seed
  disk for login credentials).
- Raw images are written in place; qcow2 images stay read-only and guest writes
  go to a per-instance `workspace/instances/riscv-virt-advanced/images/<image>.cow`
  overlay created next to a symlink to the base image (an overlay already
  beside the base is copied once on first use).
- `[distro]` paths are host-local and are not build inputs. After editing them
  run `./run.sh update riscv-virt-advanced`; rebuild when `fdt_addr` changes so
  `bin/fw_jump.distro.bin` matches.

## Networking and PCIe

Both virtio-net and virtio-blk can sit on either transport; the choice is
purely configuration:

```toml
[net]
transport = "pci"   # mmio | pci
backend = "user"

[distro]
transport = "pci"   # mmio | pci
```

The instance defaults to PCIe for both. `./run.sh update riscv-virt-advanced`
applies a change; the simulator and both kernels build the mmio and PCI
drivers in, so no rebuild is needed when switching transports.

- When either transport is `pci`, Linux finds a QEMU-virt PCIe host bridge
  (ECAM `0x3000_0000`, 16 buses; 1 GiB memory window `0x4000_0000`) through
  `pci-host-ecam-generic`.
- PCIe functions take root ports in order (`00:04.0`, `00:08.0`, ...) with
  INTx at PLIC 32, 36, ...; no MSI controller is described. A one-off
  `pcieport ... Spurious native interrupt!` message is harmless.
- Typical layouts:
  - both `pci`: blk `0000:01:00.0` (PLIC 32, `/dev/vda`), net
    `0000:02:00.0` (PLIC 36, `eth0`);
  - only net `pci`: net `0000:01:00.0` (PLIC 32), mmio blk at `0x10001000`
    (PLIC 1);
  - only blk `pci`: blk `0000:01:00.0` (PLIC 32), mmio net at `0x10001000`
    (PLIC 1);
  - both `mmio`: blk at `0x10001000` (PLIC 1), net at `0x10002000` (PLIC 2).

`user` uses slirp's user-mode network: guest `10.0.2.15/24`, gateway/host
alias `10.0.2.2`, DNS proxy `10.0.2.3`. Other backends are `null`,
`loopback`, `socket-connect:HOST:PORT`, `socket-listen:HOST:PORT` and
`tap[:NAME]`. Explicit `--virtio-net`/`--net-backend` or
`--pci-virtio-net`/`--pci-net-backend` flags on `start` override the
configured NIC; `--virtio-blk`/`--pci-virtio-blk` override the root disk.
The configured NIC MAC is `52:54:00:12:34:57`.

Guest setup (the BusyBox initramfs exposes `ip`/`ifconfig` but no `ping`
symlink; with an Ubuntu `init=/bin/bash` shell, mount sysfs first if you want
to inspect the PCI tree):

```bash
~ # ip link set eth0 up
~ # ip addr add 10.0.2.15/24 dev eth0
~ # busybox ping -c 1 10.0.2.2        # Ubuntu: ping -c 1 10.0.2.2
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
