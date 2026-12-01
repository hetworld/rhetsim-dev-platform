---
name: hetero-riscv-soc
description: "PCIe endpoint embedding a 4-hart bare-metal RISC-V SoC: shared window, doorbell, MSI-X, DMA engine, IOMMU-lite whitelist and the guest driver package (M1-M4)"
metadata:
  type: project
---

# Heterogeneous PCIe RISC-V SoC (M1-M4)

Implemented on rhetsim `dev` (M1 `f08fcef`, M2 `aef102b`, M3 `2bef7d7`;
M4 `9e24483` device and `7def98e` driver package, merged and pushed; the
dev-platform pin is `7def98e`). An x86 KVM machine can attach a
PCIe endpoint (`1b36:5256`, class 0x0b4000) that contains an independent
four-hart RV64 bare-metal SoC. The device is attached with quick
`--riscv-soc` or manifest `riscv_soc = true` and lands behind the next PCIe
root port (MSI-X only; no INTx).

M4 keeps every M1-M3 register and ABI in place and adds host-memory DMA, a
64-slot IOMMU-lite allow-list, a second MSI-X vector and a versioned guest
driver package. The endpoint is the DPU dataplane foundation; M5 adds the
inner multi-queue/hart dataplane.

## Device layout

- BAR0 is 1 MiB, 64-bit:
  - +0x0000 control: magic `0x52534f43` ("RSOC"), version 2, host doorbell
    at +0x8, status at +0xc (bit 0 running, bit 1 DONE), hart count at
    +0x10, features at +0x14 (`0x3f`);
  - +0x0100 DMA register block (see below);
  - +0x0200 whitelist: 64 slots x 24 bytes (base u64, len u64, flags u32,
    pad u32), ending at +0x0800;
  - +0x0800 MSI-X table, 2 entries (vector 0 ring/doorbell, vector 1 DMA),
    +0x0900 PBA (bits 0/1);
  - +0x1000 shared window (0xFF000 bytes).
- MSI-X capability at config 0x40 (table size field = 1), PCIe endpoint
  capability at 0x50 (5 GT/s x1, link up).
- Inner SoC: 16 MiB DRAM at `0x8000_0000`, shared window at `0x8010_0000`,
  doorbell page at `0x9100_0000`. Reading doorbell +8 returns the host
  doorbell value; writing doorbell +0 queues vector 0.
- Four `RiscvCpu` harts (JIT) run on host threads, each with
  `with_bus_type` on a shared `MemBus` and `exec(1_000_000)` loops. A
  `Drop` stops the DMA worker, notifies its condvar, stops the harts and
  joins everything, so a guest reboot rebuilds the SoC cleanly.

## DMA engine (M4)

BAR0 +0x100:

| Offset | Register |
|---|---|
| +0x100 | DMA_ID `0x444d4131` ("DMA1") |
| +0x104 | DMA_VERSION 1 |
| +0x108 | DMA_CAPS (ops, flags, in-flight=1, inner size) |
| +0x110 | HOST_ADDR (guest physical) |
| +0x118 | INNER_ADDR (inner absolute) |
| +0x120 | LEN (bytes) |
| +0x124 | OP: 0 COPY_H2D, 1 COPY_D2H |
| +0x128 | CTRL: bit0 START (W1, reads 0), bit1 IRQ_EN |
| +0x12c | STATUS: bit0 BUSY, bit1 DONE, bit2 ERROR, code in 16-23 |
| +0x130 | SEQ (increments on every terminal state) |
| +0x134 | XFERRED (bytes copied by the last job) |
| +0x138 | ERR_ADDR (first failing GPA/inner address) |
| +0x140 | INNER_BASE `0x8010_0000` |
| +0x148 | INNER_SIZE 15 MiB |

- `RiscvSocOptions { guest_mem, guest_size }` wires an `Arc<dyn GuestMem>`
  from the KVM backend. `new()` keeps the no-DMA compatibility constructor.
- `START` validates under the state lock: no guest -> 6 ENODEV, len 0 -> 1
  EINVAL, unknown op -> 2 EOPNOTSUPP, overflowing/out-of-guest or unlisted
  host range -> 4 ERANGE / 3 ENOREG, inner range outside
  `[INNER_BASE, INNER_BASE+INNER_SIZE)` -> 4 ERANGE. Failures are terminal:
  `STATUS=ERROR|code`, `SEQ++`, `ERR_ADDR`; the driver gets vector 1 when
  `IRQ_EN` is set.
- A valid job sets BUSY and wakes one worker. The worker copies 64 KiB
  chunks with `GuestMem::read_guest/write_guest` and `Dram::{read,write}_bulk`
  without holding the state lock, then writes DONE/ERROR, `SEQ++`,
  `XFERRED`, `ERR_ADDR` and queues vector 1.
- The DMA-safe inner area starts at the shared window, excluding the low
  1 MiB firmware/stack area. The shared-window ring metadata occupies its
  first 0x240 bytes, so DMA offsets should start above that (the example
  uses 0x10000).
- The whitelist is an allow-list, not a translating IOMMU. A whole host
  range must fit in one slot with `WL_VALID` plus `WL_HOST_READ` (H2D
  source) or `WL_HOST_WRITE` (D2H destination).

## MSI-X

The MSI-X table expands to two 16-byte entries while the table/PBA offsets
stay unchanged. `queue_msi(state, vector)` checks global enable (0x8000),
function mask (0x4000) and the entry mask; masked delivery sets the PBA bit
and sends nothing. Table writes, function-mask clears and global enables
call `flush_pending`, which delivers each PBA bit once with the descriptor
snapshotted outside the state lock. The old firmware startup doorbell is
pending while MSI-X is disabled, so drivers must program the table before
enabling MSI-X.

## Firmware protocol

`components/accel/rhetsim-accel-riscv-soc/firmware/hetero.c` (with
`start.S`) is built by `riscv64-linux-gnu-gcc -march=rv64ima -mabi=lp64
-nostdlib -static -no-pie -Wl,-Ttext=0x80000000`, converted with
`objcopy -O binary -j .text` and embedded as a 416-byte blob. With the hart
ID in a0 it stores 1 at `shared + 0x10 + 8*hart`; hart 0 waits for the other
slots, writes `0x52534f44` ("RSOD") at `shared + 0`, then loops as a mailbox
service: it echoes the host doorbell value to `shared + 8` and processes the
request ring. Harts 1-3 park in `wfi` after publishing their slot. The
firmware also writes the doorbell page once at DONE, which is the pending
vector-0 event described above.

## Transport (M2/M3, frozen)

Shared-window layout beyond the hart slots:

- `0x30` request head (device), `0x34` request tail (host);
- `0x38` completion head (reserved), `0x3c` completion tail (device);
- `0x40` 16-entry request ring, 32 bytes per entry
  (`op` u64, `a` u64, `b` u64, `pad` u64);
- `0x240` 16-entry completion ring, 16 bytes per entry (`result` u64,
  `status` u64);
- `0x400` onwards is free for data; op 2 reads its input from there.

Indices are free-running counters and the ring slot is `index & 15`. The
firmware processes every entry between head and tail, writes the completion,
advances `shared + 0x30`/`shared + 0x3c` and rings MSI-X once per batch.
Opcodes: 1 = `a + b`; 2 = sum `b` u64 words at shared-window byte offset `a`
(status 2 when out of bounds, status 1 for an unknown op). The host doorbell
register still echoes to `shared + 8`. Host software must append at the
current tail; the ring test reads the counters instead of assuming zero.

## Guest driver package (M4)

The driver and UAPI live in rhetsim
`tools/guest-drivers/hetero/` so they version with the device:

```text
hetero_uapi.h          register/ring/DMA/whitelist/ioctl ABI
hetero_pci.c           hetero_pci.ko, /dev/hetero
examples/hetero-test.c ring|ioctl|dma|batch
tests/uapi_assert.c     compile-time ABI checks
Makefile, README.md
```

`scripts/build-hetero-driver.sh` copies the package to
`workspace/shared/guest-drivers/<id>/` and builds there; it never writes into
the rhetsim tree. `RHETSIM_SRC`, `HETERO_CC` and `KDIR` override the source,
compiler and kernel build tree. `--example-only`/`--allow-missing-headers`
build the user-space parts without the module; the default is fail-fast.

UAPI (ioctl magic `'H'`):

- nr 1 `HETERO_SUBMIT`: the frozen 48-byte `struct hetero_req`.
- nr 2 `HETERO_GET_VERSION`: UAPI/device version, features, whitelist slots,
  inner base/size, MSI-X vector count.
- nr 3/4 `HETERO_BUFFER_ALLOC/FREE`: `dma_alloc_coherent` buffers, at most
  8 live, 16 MiB each, page-aligned. ALLOC returns id, DMA address and
  `mmap_offset = (id+1) << PAGE_SHIFT`; the driver registers the whole
  buffer read/write in the whitelist. FREE invalidates the slot immediately
  and frees after the last VMA closes.
- nr 5/6 `HETERO_DMA_REGISTER/UNREGISTER`: reserved for contiguous user
  pages; currently `-EOPNOTSUPP`.
- nr 7 `HETERO_DMA_SUBMIT` (alias `HETERO_JOB_SUBMIT`): `struct hetero_job`
  with op/flags/src_id/dst_id/src_off/dst_off/len/cookie and result fields
  status/xferred/err_addr/seq. H2D host offsets are buffer-relative and the
  inner offset is relative to `inner_base`; D2H is the reverse. Only
  COPY_H2D/COPY_D2H are accepted.
- nr 8 `HETERO_SUBMIT_BATCH`: up to 16 legacy ring requests, one tail
  update/doorbell and one completion wait; the driver rejects when fewer
  slots are free.

The module requests two MSI-X vectors (fallback to one and polling on an
old device), waits on the vector-1 waitqueue with a 50 ms recheck and a 5 s
deadline, and uses the same pattern for vector 0. `/dev/hetero` is
exclusive. Probe disables MSI-X once (clearing the firmware startup PBA),
programs no table entries itself, uses the kernel's MSI-X setup, requests
both IRQs, then registers the misc device. Hot-unbind while open/mapped is
not supported.

## Smoke and CI

`scripts/tests/x86-smoke.sh` stages the package instead of embedding C
sources. It requires the module with `--require-driver` /
`X86_SMOKE_REQUIRE_DRIVER=1` (CI), otherwise builds the example and skips
module-specific checks. The hetero boot runs ring, then insmod, then
`ioctl`, `dma` and `batch`; a private image copy adds a hetero ACPI-reboot
boot that runs the same suite on both boots. Markers: the M3 set plus
`HETERO_GET_VERSION_OK`, `HETERO_BUFFER_ALLOC_OK`, `HETERO_DMA_H2D_OK`,
`HETERO_DMA_D2H_OK`, `HETERO_DMA_MATCH`, `HETERO_DMA_STATUS=0`,
`HETERO_DMA_MSIX_OK`, `HETERO_BUFFER_FREE_OK`, `HETERO_BATCH_OK` and the
`RHETSIM_X86_SMOKE_HETERO_{MSIX,IOCTL,DMA,BATCH}_STATUS=0` lines.

`.github/workflows/hetero-uapi.yml` compiles the example and ABI assertions
on a stock runner; `x86-smoke.yml` sets `X86_SMOKE_REQUIRE_DRIVER=1` and
checks gcc-12 plus kernel headers on the self-hosted runner.

Note that `vma->vm_flags` is read-only in 6.8: use `vm_flags_set()` in
`mmap`. `dma_mmap_coherent()` treats `vm_pgoff` as an offset into the
buffer, so the driver validates the id and resets `vm_pgoff` to 0.

## Next

M5-A: use all four inner harts for a multi-queue dataplane with PLIC
doorbells and batched jobs. M5-B: virtualize the inner side with OpenSBI and
an OS, then expose virtio/vDPA over PCIe. M4's generic job engine and buffer
UAPI are the stable base for both. See [[x86-kvm]] and the follow-up plan in
[[current-plan]].
