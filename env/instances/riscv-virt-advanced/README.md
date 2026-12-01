# riscv-virt-advanced

RISC-V `riscv-virt` instance using the simulator's `advanced` reference
platform: two harts with the complete standard CPU profile
(`rhetsim-rv64-advanced`, including F/D), a Linux kernel built with
`CONFIG_FPU=y`, and the prebuilt BusyBox initramfs.

Use it when a guest needs floating point (for example an lp64d distribution
rootfs). The default `riscv-virt-2hart` instance is `rv64imac` (no F/D).

```bash
./run.sh create riscv-virt-advanced
./run.sh build riscv-virt-advanced
./run.sh start riscv-virt-advanced
./run.sh test boot riscv-virt-advanced
```

The platform manifest and DTB are copied from
`platforms/reference/server/riscv-virt-advanced.{toml,dtb}` to
`bin/platform.toml` and `bin/riscv-virt.dtb` at build time.

## Booting a distribution image

The instance can boot a RISC-V cloud image as a virtio-mmio disk. The host
build of OpenSBI relocates the FDT to `0x82200000` by default, which a large
distribution kernel (for example Ubuntu's 39 MiB Image) can overlap, so build
the firmware variant that places the FDT at `0x90000000`:

```bash
FW_JUMP_FDT_ADDR=0x90000000 ./scripts/build-firmware.sh
# prints workspace/shared/build/firmware/<id>/fw_jump.bin
```

Extract the image's kernel from its root partition (Ubuntu cloud images ship
`/boot/vmlinuz-*`; `VIRTIO_MMIO`, `VIRTIO_BLK` and `EXT4` are built in, so
`/dev/vda1` can be mounted without an initrd):

```bash
debugfs -R 'dump /boot/vmlinuz-6.8.0-146-generic /tmp/vmlinuz' root-partition.img
```

Then boot with the manifest-mode overrides, which attach the disk, grow DRAM,
patch the DTB and set the command line:

```bash
RHETSIM_KERNEL=/tmp/vmlinuz \
RHETSIM_INITRD= \
RHETSIM_FIRMWARE=$PWD/workspace/shared/build/firmware/<id>/fw_jump.bin \
./run.sh start riscv-virt-advanced --batch --steps 4000000000 --memory 2G \
  --virtio-blk /path/to/ubuntu-cloudimg-riscv64.img \
  --dtb-addr 0x90000000 \
  --append "console=ttyS0 earlycon=sbi root=/dev/vda1 rw rootwait init=/bin/bash"
```

- Raw images are written in place; qcow2 images stay read-only and guest
  writes go to a persistent `<image>.cow` overlay next to them.
- `RHETSIM_INITRD=` (empty) boots without the platform initramfs. Point it at
  the distribution initrd for a cloud-init/systemd boot; cloud images also
  need a NoCloud seed disk to provide login credentials.
- `init=/bin/bash` gives a minimal shell as PID 1; drop `--batch` to use the
  console interactively.
