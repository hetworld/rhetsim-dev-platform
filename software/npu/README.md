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
`CONFIG_MODULES` + devtmpfs; `scripts/build-npu-driver.sh` builds `npu.ko`,
`npu-query` and the UMD/GEMM test (soft-float musl), and
`scripts/build-npu-initramfs.sh` overlays them with a module-loading `/init`.
`./run.sh test npu` boots the instance and asserts KMD probe, QUERY, INT8 GEMM
and softmax (`RHETSIM_NPU_GEMM_OK` / `RHETSIM_NPU_SOFTMAX_OK`).

The KMD provides a 16×64 KiB DMA arena via `NPU_IOC_ALLOC`/`NPU_IOC_FREE` and
mmap offsets (`NPU_DMA_MMAP_OFFSET + slot*64K`); the UMD uses those buffers for
descriptors.

## Next steps (N4)

1. Add the analytical NPU performance model and latency/throughput counters.
2. Run GEMM/softmax under `fast/balanced/accurate` and capture evidence.
3. Add the benchmark report and wire it into the P1 gate.

Build check on a host kernel tree (syntax only):

```sh
make -C software/npu/kmd KDIR=/lib/modules/$(uname -r)/build
```
