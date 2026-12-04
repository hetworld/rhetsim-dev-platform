# NPU software (P1 N2–N4)

Platform-side fixtures for the NPU ABI v0.1
(`docs/memory/plans/npu-abi.md`):

- `uapi/npu_uapi.h` — shared ioctl/descriptor/register ABI.
- `kmd/` — Linux platform driver (`rhetsim,npu-v0`): MMIO, descriptor queue,
  IRQ, `/dev/npu0`, mmap of the queue, SUBMIT/WAIT/QUERY/RESET.
- `umd/` — N3 userspace library and GEMM/softmax test.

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

## N4 performance model and benchmark

`rhetsim-accel-npu` carries an analytical timing model (MAC issue, SRAM/DMA
bandwidth and latency, per-descriptor overhead, queue depth) exposed through
read-only MMIO counters (0x040–0x097). `fast` (L0) has no timing; `balanced`
(L2) overlaps compute and memory; `accurate` (L3) serializes them. Results are
identical across all three; only the modeled latency changes.

```sh
./run.sh test npu        # guest KMD/QUERY/GEMM/softmax smoke
./run.sh test npu-bench  # fidelity consistency + JSON/Markdown benchmark
```

The benchmark writes `npu-benchmark.json` and `npu-benchmark.md` to
`workspace/instances/<name>/logs/npu-bench/`.

Build check on a host kernel tree (syntax only):

```sh
make -C software/npu/kmd KDIR=/lib/modules/$(uname -r)/build
```
