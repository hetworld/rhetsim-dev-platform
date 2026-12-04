# NPU software (P1 N2/N3)

Platform-side fixtures for the NPU ABI v0.1
(`docs/memory/plans/npu-abi.md`):

- `uapi/npu_uapi.h` — shared ioctl/descriptor ABI.
- `kmd/` — Linux platform driver (`rhetsim,npu-v0`): MMIO, descriptor queue,
  IRQ, `/dev/npu0`, mmap of the queue, SUBMIT/WAIT/QUERY/RESET.
- `umd/` — N3 userspace library and GEMM/softmax test (not started).

## Current status

The NPU model and the `riscv-virt` platform device/DT node are integrated and
validated in the simulator. The guest kernel for `riscv-virt` now enables
`CONFIG_MODULES` + devtmpfs; `scripts/build-npu-driver.sh` builds `npu.ko` and
`npu-query` (soft-float musl), and `scripts/build-npu-initramfs.sh` overlays
them with a module-loading `/init`. `./run.sh test npu` boots the instance and
asserts the KMD probe and `NPU_IOC_QUERY` (v0.1, caps `00004005`).

## Next steps (N3)

1. Add DMA buffer allocation (`NPU_IOC_ALLOC`/`mmap`) to the KMD.
2. Build the UMD/runtime and a GEMM/softmax test against the UAPI.
3. Add a guest GEMM descriptor test and performance evidence.

Build check on a host kernel tree (syntax only):

```sh
make -C software/npu/kmd KDIR=/lib/modules/$(uname -r)/build
```
