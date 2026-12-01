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
To boot a distribution image as a disk, attach it with `--virtio-blk`
(manifest `virtio_blk`) and pass the matching kernel/initrd; raw images are
written in place, qcow2 writes go to an `<image>.cow` overlay.
