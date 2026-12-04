# NPU software (P1 N2/N3)

Platform-side fixtures for the NPU ABI v0.1
(`docs/memory/plans/npu-abi.md`):

- `uapi/npu_uapi.h` — shared ioctl/descriptor ABI.
- `kmd/` — Linux platform driver (`rhetsim,npu-v0`): MMIO, descriptor queue,
  IRQ, `/dev/npu0`, mmap of the queue, SUBMIT/WAIT/QUERY/RESET.
- `umd/` — N3 userspace library and GEMM/softmax test (not started).

## Current status

The NPU model and the `riscv-virt` platform device/DT node are integrated and
validated in the simulator. The KMD is scaffolded but **not loadable yet**:
the pinned `rv64imac` guest kernel is built with `CONFIG_MODULES=n`
(`env/configs/linux/rv64imac_defconfig`), and the initramfs has no module
loader path.

## Next steps (N2)

1. Add a module-enabled guest kernel fragment (`CONFIG_MODULES=y`,
   `CONFIG_MODULE_UNLOAD`, `CONFIG_MODULES_TREE_LOOKUP`) and a build variant.
2. Build `npu.ko` against that kernel tree with the RISC-V toolchain.
3. Stage `npu.ko` into the initramfs (or a rootfs) and add `insmod`/probe
   coverage; verify `/dev/npu0`, `QUERY`, and the GEMM descriptor path.
4. Add DMA buffer allocation (`NPU_IOC_ALLOC`/`mmap`) for N3 UMD buffers.

Build check on a host kernel tree (syntax only):

```sh
make -C software/npu/kmd KDIR=/lib/modules/$(uname -r)/build
```
