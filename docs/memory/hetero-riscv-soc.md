---
name: hetero-riscv-soc
description: "PCIe endpoint embedding a 4-hart bare-metal RISC-V SoC: shared window, doorbell, MSI-X, DMA engine, IOMMU-lite whitelist, PLIC job queues and the guest driver package (M1-M5)"
metadata:
  type: project
---

# Heterogeneous PCIe RISC-V SoC (M1-M5E2)

Implemented on rhetsim `dev` (M1 `f08fcef`, M2 `aef102b`, M3 `2bef7d7`;
M4 `9e24483` device and `7def98e` driver package, pushed; M5-A `5de78da`
device/firmware and `ea405f8` UAPI/driver, pushed; M5-B `7391aca` inner
OpenSBI/Linux mode, merged into `dev` and pushed; M5-C `46c14d6` virtio-pci
front-end, M5-D `b539f67` inner Linux virtio service, M5-E1 `2f4c654`
virtio-iommu/VIOT and M5-E2 `5780c12` host Linux vDPA, all merged into `dev`
and pushed; the dev-platform pin is `b2a1092`).
An x86 KVM machine can
attach a PCIe endpoint (`1af4:5256`, class 0x0b4000) that contains an
independent four-hart RV64 SoC. The device is attached with quick
`--riscv-soc` or manifest `riscv_soc = true` and lands behind the next PCIe
root port (MSI-X only; no INTx).

M4 keeps every M1-M3 register and ABI in place and adds host-memory DMA, a
64-slot IOMMU-lite allow-list, a second MSI-X vector and a versioned guest
driver package. M5-A turns the endpoint into a four-hart dataplane: four
shared-memory job queues, one per hart, with PLIC doorbells and CHECKSUM64/
COPY64 jobs; DMA completions and job completions share MSI-X vector 1.
M5-B adds an opt-in inner OpenSBI/Linux boot with a 64 MiB DRAM image, CLINT,
UART and a 64-source PLIC; the bare-metal dataplane stays the default.
M5-C adds an opt-in second PCIe function exposing virtio-blk backed by
endpoint SRAM. M5-D moves the post-ready virtio-blk dataplane into an M5-B
inner Linux service over a host-memory aperture. M5-E1 adds an opt-in
virtio-iommu function, an ACPI VIOT table and IOVA translation for the
endpoint virtio-blk function. M5-E2 hands that function to the host Linux
vDPA subsystem (`vp_vdpa` + `virtio_vdpa` + `virtio_blk`).

## Device layout

- BAR0 is 1 MiB, 64-bit:
  - +0x0000 control: magic `0x52534f43` ("RSOC"), version 3, host doorbell
    at +0x8, status at +0xc (bit 0 running, bit 1 DONE), hart count at
    +0x10, features at +0x14 (`0x7f`, bit 6 = INNER_JOB);
  - +0x0100 DMA register block (see below);
  - +0x0150 inner-job register block (see below);
  - +0x0200 whitelist: 64 slots x 24 bytes (base u64, len u64, flags u32,
    pad u32), ending at +0x0800;
  - +0x0800 MSI-X table, 2 entries (vector 0 ring/doorbell, vector 1
    DMA/job completion), +0x0900 PBA (bits 0/1);
  - +0x1000 shared window (0xFF000 bytes).
- MSI-X capability at config 0x40 (table size field = 1), PCIe endpoint
  capability at 0x50 (5 GT/s x1, link up).
- Inner SoC (M5-A default): 16 MiB DRAM at `0x8000_0000`, shared window at
  `0x8010_0000`, doorbell page at `0x9100_0000`, PLIC at `0x9200_0000`
  (64 sources, 8 contexts). Reading doorbell +8 returns the host doorbell
  value; writing +0 queues vector 0, +4 queues vector 1, +0x20+q*4 lowers
  queue q's PLIC source, +0x30 lowers the legacy source. CLINT
  (`0x9000_0000`) and UART (`0x9300_0000`, IRQ 10) are mapped in both modes.
- Four `RiscvCpu` harts (JIT) run on host threads, each with
  `with_bus_type` on a shared `MemBus` and `exec(1_000_000)` loops. Harts
  that execute WFI are parked by `hart_loop` (50 us poll) instead of
  spinning; `Drop` stops the DMA worker, notifies its condvar, stops the
  harts and joins everything, so a guest reboot rebuilds the SoC cleanly.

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
  1 MiB firmware/stack area. DMA also rejects any inner range overlapping
  the legacy metadata page (`inner_base..inner_base+0x1000`) or the M5 job
  queue block (`inner_base+0x80000..inner_base+0x82000`), so metadata cannot
  be overwritten. M4/M5 data starts at 0x10000/0x100000.
- The whitelist is an allow-list, not a translating IOMMU. A whole host
  range must fit in one slot with `WL_VALID` plus `WL_HOST_READ` (H2D
  source) or `WL_HOST_WRITE` (D2H destination).

## Inner job dataplane (M5-A)

BAR0 +0x150:

| Offset | Register |
|---|---|
| +0x150 | JOB_ID `0x4a4f4231` ("JOB1") |
| +0x154 | JOB_VERSION 1 |
| +0x158 | JOB_CAPS u64 (CHECKSUM64/COPY64, 4 queues, 16 entries, 64 B descriptor) |
| +0x160 | QUEUE_BASE 0x8018_0000 |
| +0x168 | QUEUE_SIZE 0x2000 |
| +0x16c | QUEUE_COUNT 4 |
| +0x170+q*4 | JOB_DOORBELL (write 1 raises PLIC source q+1) |

- Queue `q` lives at shared-window offset `0x80000 + q*0x800`: host tail
  u32 at +0, device head u32 at +4, completion tail u32 at +8, 16 x 64 B
  descriptors at +0x40, 16 x 32 B completions at +0x440. Descriptor qwords
  are `{src,dst,len,cookie,op|flags<<32,pad,pad,pad}`; completion qwords are
  `{cookie,result,status,worker|seq<<32}`.
- Op 1 CHECKSUM64 sums u64 words in `[src,src+len)`; op 2 COPY64 copies
  inner-to-inner (memmove). Ranges must be 8-byte aligned, non-empty and in
  the DMA-safe area; COPY destinations must avoid the metadata/queue
  ranges. Errors complete with status 1/2/4 and do not stall the queue.
- The inner PLIC at `0x9200_0000` has source 1-4 for queues 0-3 and source 5
  for the legacy host doorbell; hart h uses M-mode context `2*h`. The
  firmware does not use claim/complete: it polls the pending word and
  lowers each source after acking it. This keeps the level line asserted
  until the ack, so a hart in WFI cannot sleep through a doorbell.
- Firmware order per worker: read pending -> lower/ack its source(s) ->
  read tail and drain to the latest tail -> write completions and
  completion tail -> `fence` -> ring vector 1 -> loop; WFI only when no
  work remains. Host publishes descriptors, `wmb`, tail, `wmb`, doorbell.
- Hart 0 also services the legacy ring on source 5 and echoes the host
  doorbell; harts 1-3 only service their queues. All harts publish ready
  slots; hart 0 writes DONE after all four are up.
- The firmware has no trap handler: `mie.MEIE` is set, `mstatus.MIE` stays
  0, and WFI is woken by the PLIC context line. Four independent 16 KiB
  stacks live in the low 1 MiB (`0x800f_f000 - hart*0x4000`), outside the
  DMA-safe area.
- The dev-platform `software/hetero/firmware/build.sh` compiles
  `hetero.c`/`start.S` with `link.ld` and writes the committed `hetero.bin`
  (1712 bytes at M5-A); `build.sh --check` verifies the blob. The device model
  loads the image at runtime (`--riscv-soc-firmware` /
  `RHETSIM_RISCV_SOC_FIRMWARE`, manifest `riscv_soc_firmware`).

## Inner OpenSBI/Linux mode (M5-B)

Opt-in via `--riscv-soc --inner-os <bundle>` (quick) or
`riscv_soc = true` + `riscv_soc_inner_os = "<bundle>"` (manifest). Without
the bundle the endpoint runs the M5-A firmware exactly as before.

A bundle contains `fw_jump.bin`, `Image`, `inner.dtb` and `initramfs.cpio`.
`scripts/build-inner-os.sh` builds it with `build-firmware.sh`, a
`CONFIG_SMP=y`/`CONFIG_NR_CPUS=64` external-initrd kernel and `dtc`, then
caches it under `workspace/shared/inner-os/<id>/`. The device validates
non-empty images, fixed addresses, DRAM bounds and overlap before loading.

OS-mode address map:

| Region | Address |
|---|---|
| DRAM (64 MiB) | `0x8000_0000` |
| `fw_jump` | `0x8000_0000` |
| shared window (reserved, no-map) | `0x8010_0000` (`0xFF000`, reserve 1 MiB) |
| Linux `Image` | `0x8020_0000` |
| DTB (OpenSBI `FW_JUMP_FDT_OFFSET`) | `0x8220_0000` |
| initramfs | `0x8300_0000` |
| CLINT | `0x9000_0000` (`0xC000`) |
| doorbell page | `0x9100_0000` |
| PLIC | `0x9200_0000` (64 sources / 8 contexts) |
| UART 16550 | `0x9300_0000` (IRQ 10) |

- Harts start at `0x8000_0000` with `a0=hartid`, `a1=DTB`; OpenSBI forwards
  the DTB and jumps to `0x80200000`.
- The OS harts enable MTTCG with `clint.shared_clock()`, a shared fence epoch
  and `AtomicMonitor`; a thread advances `mtime` by 10,000 ticks every 1 ms
  (10 MHz). `Plic::set_smp_claim(true)` is enabled for four-hart claims.
- M-mode contexts are `2*hart`, S-mode contexts `2*hart+1`; PLIC source 10 is
  the UART. The 4-CPU DTB advertises `rv64imac`, Sv39.
- The inner UART is drained every 10 ms to `--inner-uart-log` (or stdout).
  Smoke boots pass a separate file so outer COM1 output is not interleaved.
- The shared window stays at DRAM `0x80100000` and is reserved from Linux;
  OS-mode `DMA_INNER_SIZE` is exactly `0xFF000`, so host DMA cannot touch the
  kernel, DTB or initrd. M5-A mode keeps the 15 MiB DMA range.
- OS mode does **not** run the M5-A firmware; the legacy ring and job queues
  are not serviced. The BAR/UAPI values remain frozen, so a driver should be
  feature-gated by mode (the OS smoke does not load `/dev/hetero`).

Non-obvious details:

- OpenSBI generic `fw_jump` relocates the FDT to `_fw_start + 0x2200000`;
  place the DTB at `0x82200000` and never put the kernel/initrd there.
- The instance's cached `Image` can be stale with `CONFIG_NR_CPUS=2`; the
  bundle builder rebuilds with the explicit fragments and checks
  `CONFIG_SMP=y`, `CONFIG_NR_CPUS=64` and `CONFIG_INITRAMFS_SOURCE=""`.
- Manifest x86 boots default to 10 virtual seconds of scheduler time; an
  inner-OS manifest boot needs `--time 200000000000` so the outer init can
  wait ~90 s for the inner kernel.
- `inner.dtb` has `/chosen` initrd placeholders; `InnerOsBundle::load` patches
  them with `rhetsim-fdt` before the device sees the image.
- An ignored device test runs the whole boot without KVM:
  `RHETSIM_INNER_OS_DIR=<bundle> cargo test -p rhetsim-accel-riscv-soc --
  --ignored inner_os_boots`.

## MSI-X

The MSI-X table keeps two 16-byte entries and the table/PBA offsets while
vector 1 is shared by DMA and inner-job completions. `queue_msi(state,
vector)` checks global enable (0x8000), function mask (0x4000) and the entry
mask; masked delivery sets the PBA bit and sends nothing. Table writes,
function-mask clears and global enables call `flush_pending`, which delivers
each PBA bit once with the descriptor snapshotted outside the state lock.
The firmware startup doorbell is pending while MSI-X is disabled, so drivers
must program the table before enabling MSI-X.

## Firmware

The dev-platform `software/hetero/firmware/hetero.c` (with `start.S` and
`link.ld`) is built by `software/hetero/firmware/build.sh`, converted with
`objcopy -O binary` and committed as `hetero.bin`; the device model loads it
at runtime from `RiscvSocOptions::firmware` (CLI `--riscv-soc-firmware`,
`RHETSIM_RISCV_SOC_FIRMWARE`, or manifest `riscv_soc_firmware`). With the
hart ID in a0 every hart initializes its queue metadata and PLIC context, sets
`mie.MEIE`, clears `mstatus.MIE`, and publishes 1 at
`shared + 0x10 + 8*hart`. Hart 0 waits for the other slots, writes
`0x52534f44` ("RSOD") at `shared + 0`, and rings vector 0; harts 0-3 then
run the worker loop. Hart 0 also services the legacy mailbox ring on PLIC
source 5, echoes the host doorbell to `shared + 8`, and rings vector 0.
DMA and inner-job completions ring vector 1 through the inner doorbell
page. The firmware writes the doorbell page once at DONE, which is the
pending vector-0 event described above.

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

## Guest driver package (M4/M5)

The driver lives in the dev-platform `software/hetero/guest/`; the UAPI
header is the ABI contract and lives with the device model in rhetsim
`components/accel/rhetsim-accel-riscv-soc/uapi/hetero_uapi.h`:

```text
hetero_uapi.h          register/ring/DMA/queue/whitelist/ioctl ABI (rhetsim)
hetero_pci.c           hetero_pci.ko, /dev/hetero
examples/hetero-test.c ring|ioctl|dma|batch|inner
tests/uapi_assert.c     compile-time ABI checks
Makefile, README.md
```

`scripts/build-hetero-driver.sh` copies the package to
`workspace/shared/guest-drivers/<id>/`, injects the UAPI header from the
pinned rhetsim checkout (`RHETSIM_SRC`) and builds there; it never writes into
`repos/`. `HETERO_CC` and `KDIR` override the compiler and kernel build tree. `--example-only`/`--allow-missing-headers`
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
- nr 9 `HETERO_INNER_SUBMIT`: one `struct hetero_inner_job` (72 B) on queue
  0-3; offsets are relative to `inner_base`. The driver writes the 64-byte
  descriptor, publishes the tail, rings the BAR queue doorbell and waits for
  the completion tail (vector 1, 50 ms recheck, 5 s deadline). It fills
  result/status/worker/seq and verifies the cookie; a timeout latches
  `inner_stuck`.
- nr 10 `HETERO_INNER_SUBMIT_BATCH`: up to 16 jobs (1168-byte struct),
  grouped per queue, one tail update and doorbell per queue.
- nr 11 `HETERO_GET_JOB_INFO`: 48-byte info struct (job version, queues,
  ring entries, queue base/size, caps, completion vector = 1).

The module requests two MSI-X vectors (fallback to one and polling on an
old device), waits on the vector-1 waitqueue with a 50 ms recheck and a 5 s
deadline, and uses the same pattern for vector 0. Vector 1 wakes both the
DMA and inner-job wait queues. `/dev/hetero` is exclusive. Probe disables
MSI-X once (clearing the firmware startup PBA), programs no table entries
itself, uses the kernel's MSI-X setup, requests both IRQs, then registers
the misc device. Hot-unbind while open/mapped is not supported.

## Virtio-pci front-end (M5-C)

Opt-in via `--riscv-soc --riscv-soc-virtio-blk` (quick) or
`riscv_soc = true` + `riscv_soc_virtio_blk = true` (manifest). It can be
combined with `--inner-os`; the virtio backend uses its own SRAM, not the
64 MiB OS DRAM.

- The same root port exposes two functions: function 0 is the hetero
  endpoint (`1af4:5256`, BAR0 1 MiB); function 1 is a standard modern
  virtio-pci block device (`1af4:1042`, class 0x010000, 16 KiB BAR, four
  MSI-X vectors, one split virtqueue).
- Both functions set the PCI header multifunction bit. `PciHost` stores up
  to eight function slots per root port; config/ECAM, BAR MMIO and RX
  polling are function-aware. `next_bdf()` still allocates function 0;
  `add_device()` routes by the device's BDF.
- The virtio-blk backend is `VirtioBlk` over a `BlockDevice` that reads and
  writes a 16 MiB endpoint SRAM at `0x9400_0000..0x9500_0000` (32768
  sectors). The SRAM is mapped on the inner bus but is not described in the
  inner Linux DTB.
- The backend runs in the simulator host process. This milestone proves the
  PCIe/virtio transport and endpoint-local data path; it does not run a
  virtio service on the inner CPU.
- Outer Linux sees `/dev/vdb` when the root image is `/dev/vda`; the smoke
  copies 64 KiB from vda to vdb and compares the read-back. Completions use
  MSI-X; the root-port GSI is only the INTx fallback.
- M5-A firmware, BAR0/UAPI, the M5-B bundle and the default single-function
  topology are unchanged.

With the smoke's root disk, virtio-console and virtio-rng attached first,
the endpoint lands at `04:00.0` with virtio-blk at `04:00.1`; the bus
number is topology-dependent, not fixed.

## M5-D inner virtio service

Opt-in via `--riscv-soc-virtio-inner` (quick) or `riscv_soc_virtio_inner =
true` (manifest). It requires `--inner-os` / `riscv_soc_inner_os`, implies
the M5-C virtio-blk function, and is a **vDPA-style dataplane**: the host
keeps virtio-pci config/queue/used-ring/MSI-X, while the inner Linux service
owns request parsing and block data movement. It is not a full vDPA bus or
IOMMU implementation.

- Outer guest RAM is mapped into the inner SoC at `0x9800_0000` +
  guest GPA (`HostMemWindow`, U8..U128 accesses). Only M5-D installs this
  aperture.
- A host `VirtioService` writes a fixed command (up to 16 descriptors) to
  shared-window `+0xC0000`, completion at `+0xC1000` and ready at `+0xC2000`.
  It polls for a matching completion with a timeout; no PLIC doorbell is used.
- Before the inner service writes the ready magic, `InnerVirtioBlk` uses the
  M5-C host `VirtioBlk`/SramDisk fallback so outer boot and partition
  scanning do not block on inner Linux boot. After ready, chains go to the
  inner service; errors are returned rather than silently falling back.
- The inner service is `/m5d-service`, a static rv64ima/lp64 musl user-space
  program in the initramfs. It maps `/dev/mem` for the shared window,
  aperture and endpoint SRAM, parses virtio-blk IN/OUT/FLUSH requests, reads
  request headers and data buffers through the aperture, and writes the
  status byte and used length.
- `m5d-init.sh` creates `/dev/mem` with `mknod`, starts the service, prints
  the normal `RHETSIM_INIT_*` markers, and then runs the shell. The kernel
  must have `CONFIG_DEVMEM=y` and `CONFIG_STRICT_DEVMEM` disabled (the
  pinned inner kernel already does).
- `scripts/build-inner-os.sh --m5d` builds a separate content-addressed
  bundle: the same M5-B kernel/fw, a musl-built service, a `gen_init_cpio`
  overlay appended to the base initramfs, and a DTB with
  `rdinit=/m5d-init` set via `fdtput`. The base M5-B bundle is unchanged.
- The service prints `M5D_SERVICE_READY` and one `M5D_SERVICE_CMD seq=...`
  per handled command to the inner UART. The smoke requires both; a data
  match alone is not proof that the inner path ran.
- M5-D smoke uses quick and manifest boots; the outer init waits 90 s for
  inner Linux, then runs the same 64 KiB vda→vdb→readback check. The inner
  log should also show 26+ command lines for the smoke workload.

## Virtio-iommu and VIOT (M5-E1)

M5-E1 puts an opt-in virtio-iommu ahead of the endpoint and routes the
endpoint virtio-blk function through IOVA translation:

- The IOMMU is the first PCIe function (bus 1, BDF `01:00.0`, `1af4:1057`
  / virtio type 23, class 0x088000). It reuses `VirtioPci` with two queues
  (request 0, event 1) and 4 MSI-X vectors.
- Features: `VIRTIO_F_VERSION_1`, `VIRTIO_IOMMU_F_INPUT_RANGE` and
  `VIRTIO_IOMMU_F_MAP_UNMAP`. The 40-byte device config exposes
  `page_size_mask=1<<12`, input range `0..u64::MAX`, no domain range and
  `probe_size=0`; PROBE is not advertised.
- `acpi::viot` builds an 88-byte ACPI VIOT at `0xe1200`: a PCI range node
  (segment 0, BDF `0x0200..0x0fff` for buses 2-15, endpoint ID base 0)
  pointing at an IOMMU PCI node at table offset 72 (BDF `0x0100`). The
  RSDT/XSDT gain a fifth entry only in this mode.
- The endpoint virtio-blk function negotiates `VIRTIO_F_ACCESS_PLATFORM`
  (bit 33) through a backend wrapper. Its `VirtioPci` uses `IovaGuestMem`,
  so queue addresses, descriptors and used-ring stores are translated by
  a shared `IovaMap`; MAP/UNMAP use inclusive `virt_end`, split partially
  unmapped ranges, and preserve the physical offset of a surviving tail.
- The M5-D inner backend translates each descriptor address back to a GPA
  before submitting the chain to the inner Linux service.
- Linux posts each request as a device-readable descriptor plus a
  device-writable 4-byte status tail; the backend writes the status into
  the tail and reports the writable length.
- `acpi_viot_init` resolves the IOMMU node's PCI device after the PCI bus
  scan, so the IOMMU function must exist before the guest boots. This is
  analogous to QEMU's virtio-iommu/VIOT topology.

Enable with `--riscv-soc-iommu` (quick) or `riscv_soc_iommu = true`
(manifest). Both require `--riscv-soc` and the endpoint virtio-blk
function. Without the flag, M5-A/B/C/D topologies and DMA paths are
unchanged.

## Host Linux vDPA (M5-E2)

M5-E2 moves the endpoint virtio-blk function from virtio-pci to the host
Linux vDPA subsystem, keeping the M5-D inner data path and E1 IOVA
translation:

- The guest locates the `1af4:1042` function whose sibling (`devfn .0`)
  is the `1af4:5256` SoC function, unbinds it from virtio-pci, loads
  `vdpa.ko`, `vp_vdpa.ko` and `virtio_vdpa.ko`, sets
  `driver_override=vp-vdpa` and writes the BDF to the vp-vdpa `bind`
  file. `vp-vdpa` has a NULL id_table and binds only through the
  override or a dynamic ID.
- `vdpa mgmtdev show` then reports `pci/<bdf>` (supported class block);
  `vdpa dev add name blk0 mgmtdev pci/<bdf>` creates the vDPA device and
  the `virtio_vdpa` vdpa driver registers a virtio device that the
  built-in `virtio_blk` driver probes as `/dev/vdb`.
- Data path: virtio_blk -> virtio_vdpa -> vp_vdpa -> endpoint
  `VirtioPci` -> M5-D `InnerVirtioBlk` -> inner Linux service. The
  virtio device keeps `VIRTIO_F_ACCESS_PLATFORM`, so virtio_vdpa's
  vrings and buffers are DMA-mapped through the E1 virtio-iommu.
- `VirtioPci` now accepts `queue_size` writes while a queue is stopped.
  `vp_vdpa` creates 256-entry vrings (`VP_VDPA_QUEUE_MAX`) and writes
  that size, larger than the 128-entry virtio-pci default.
- Enable with `--riscv-soc-vdpa` / manifest `riscv_soc_vdpa`. The mode
  implies `riscv_soc_virtio_inner` and `riscv_soc_iommu` and requires an
  inner OS bundle (`--inner-os`), so the smoke uses the M5-D bundle.
  Without the flag, M5-A/B/C/D and M5-E1 behavior is unchanged.

## Dev-platform instance (x86-kvm-dpu)

The full-system environment is a first-class dev-platform instance
(design archive: [[hetero-soc-instance]]):

```bash
./run.sh create x86-kvm-dpu
./run.sh build  x86-kvm-dpu
./run.sh start  x86-kvm-dpu                 # tmux split, interactive full system
./run.sh test hetero-soc x86-kvm-dpu        # virtio, inner and vdpa scenarios
```

`env/instances/x86-kvm-dpu/` is the committed definition (`[machine]
type = "x86-kvm"`, `init.sh`, scenario manifests); `./run.sh create`
materializes it under `workspace/instances/x86-kvm-dpu/`. The build
resolves the running host bzImage (or `RHETSIM_X86_KERNEL`), builds a
BusyBox ext4 rootfs with the hetero driver and vDPA modules/tool staged when
available, builds the M5-D inner OS bundle, and copies the scenario manifests
into `bin/scenarios/`.

`start` without `--scenario` boots the `shell` scenario: tmux splits the
outer x86 Linux console (left) and the inner RISC-V UART (right), the
endpoint is already visible as `/dev/vdb` through virtio-pci and the inner
service, and the user can switch it to `vp_vdpa` from the outer shell. The
`--scenario` option selects `virtio`, `inner`, `vdpa` or `baremetal`;
`--batch` disables tmux for scripted runs. `test hetero-soc` runs the
full-system scenarios (`virtio`, `inner`, `vdpa`) and asserts the 64 KiB
readback plus the inner `M5D_SERVICE_READY`/`M5D_SERVICE_CMD` markers; the
M5-A bare-metal scenario is intentionally not part of that suite.

The right pane is interactive: `scripts/x86-inner-uart-relay.py` tails the
inner UART log and forwards keyboard bytes to `run/inner-uart.in`. The
simulator option `--inner-uart-input <fifo>` (manifest
`riscv_soc_inner_uart_input`) opens the FIFO with `O_NONBLOCK` and pushes
bytes into the inner 16550, raising its PLIC line and waking parked harts.

## Smoke and CI

`scripts/tests/x86-smoke.sh` stages the package instead of embedding C
sources. It requires the module with `--require-driver` /
`X86_SMOKE_REQUIRE_DRIVER=1` (CI), otherwise builds the example and skips
module-specific checks. The hetero boot runs ring, then insmod, then
`ioctl`, `dma`, `batch` and `inner`; a private image copy adds a hetero
ACPI-reboot boot that runs the same suite on both boots. Markers: the M3 set
plus `HETERO_GET_VERSION_OK`, `HETERO_BUFFER_ALLOC_OK`, `HETERO_DMA_H2D_OK`,
`HETERO_DMA_D2H_OK`, `HETERO_DMA_MATCH`, `HETERO_DMA_STATUS=0`,
`HETERO_DMA_MSIX_OK`, `HETERO_BUFFER_FREE_OK`, `HETERO_BATCH_OK`,
`HETERO_GET_JOB_INFO_OK`, `HETERO_INNER_H2D_OK`, `HETERO_INNER_BATCH_OK`,
`HETERO_INNER_CHECKSUM_OK`, `HETERO_INNER_WORKERS=0xf`,
`HETERO_INNER_SUBMIT_OK`, `HETERO_INNER_COPY_OK`, `HETERO_INNER_MATCH`,
`HETERO_INNER_STATUS=0`, `HETERO_INNER_MSIX_OK` and the
`RHETSIM_X86_SMOKE_HETERO_{MSIX,IOCTL,DMA,BATCH,INNER}_STATUS=0` lines.
The hetero reboot boot asserts the inner batch and match markers twice.

M5-C adds two smoke boots (`--riscv-soc-virtio-blk` and manifest
`riscv_soc_virtio_blk`): `/dev/vdb` appears with 32768 sectors, a 64 KiB
vda→vdb→readback comparison matches, and the log has
`RHETSIM_X86_SMOKE_RISCV_VIRTIO_{VDB_OK,MATCH,STATUS=0}`. These boots do
not need the hetero driver module.

M5-D adds two more boots (`--m5d <bundle>` / `--build-m5d`): the outer init
waits 90 s (`RHETSIM_X86_SMOKE_M5D_WAIT/DONE`), then the same vdb check runs;
the inner UART log must contain `M5D_SERVICE_READY` and `M5D_SERVICE_CMD`.
The bundle is built by `scripts/build-inner-os.sh --m5d`; CI gates it with
`X86_SMOKE_M5D_ENABLED=true` and additionally needs `fdtget`/`fdtput`,
`gen_init_cpio` and the soft-float musl toolchain.

M5-E1 adds two opt-in boots (`--iommu` / `X86_SMOKE_IOMMU=1`) for
`--riscv-soc-iommu` and manifest `riscv_soc_iommu`. Assertions are
`RHETSIM_X86_SMOKE_IOMMU_DRIVER_OK`, `IOMMU_GROUPS=[1-9]`,
`IOMMU_DEVICES=[1-9]`, the 64 KiB vdb match and `IOMMU_STATUS=0`; the log
also shows `virtio_iommu ... page mask: 0x1000` and the endpoint
`Adding to iommu group`.

M5-E2 adds two opt-in boots (`--vdpa` / `X86_SMOKE_VDPA=1`) gated on the
M5-D bundle. The rootfs stages the host's vdpa/vp_vdpa/virtio_vdpa modules
for the boot kernel, `/usr/sbin/vdpa` and its shared libraries. The init
waits 90 s, unbinds the endpoint from virtio-pci, binds vp-vdpa, adds
`blk0` and checks the 64 KiB vda->vdb readback. Markers:
`RHETSIM_X86_SMOKE_VDPA_{WAIT,DONE,BDF_OK,UNBIND_OK,MODULES_OK,IOMMU_OK,BIND_OK,MGMTDEV_OK,ADD_OK,DEV_OK,VDB_OK,MATCH,STATUS=0}`;
the inner UART must contain `M5D_SERVICE_READY` and `M5D_SERVICE_CMD`.

M5-B adds two smoke boots (`--inner-os <dir>` or `--build-inner-os`):
quick `--riscv-soc --inner-os` and a manifest with `riscv_soc_inner_os`.
Both add `rhetsim.inner_os=1`; the outer init sleeps 90 s and the inner UART
goes to a separate file. Assertions are `OpenSBI`, `Linux version`,
`smp: Brought up ... 4 CPUs`, `RHETSIM_INIT_BEGIN` and `RHETSIM_INIT_OK`
plus the outer `RHETSIM_X86_SMOKE_INNER_OS_{WAIT,DONE}` markers. The manifest
boot passes `--time 200000000000`. Without a bundle the boot is skipped.

`.github/workflows/hetero-uapi.yml` compiles the example and ABI assertions
on a stock runner; `x86-smoke.yml` sets `X86_SMOKE_REQUIRE_DRIVER=1` and
checks gcc-12 plus kernel headers on the self-hosted runner. Inner-OS smoke
is opt-in through the `X86_SMOKE_INNER_OS_ENABLED=true` repository variable
(it also needs `riscv64-linux-gnu-gcc` and `dtc`).

Note that `vma->vm_flags` is read-only in 6.8: use `vm_flags_set()` in
`mmap`. `dma_mmap_coherent()` treats `vm_pgoff` as an offset into the
buffer, so the driver validates the id and resets `vm_pgoff` to 0.

## Next

Follow-ups after M5-E2: multiple in-flight DMA/job queues, per-queue
completion vectors, transform opcodes and broader inner-owned virtqueues.
The M5-B OS mode remains the inner service host. Follow-ups on M5-A: more transform
opcodes, multiple in-flight DMA jobs, per-queue completion vectors, and a
poll/read completion API. M4's generic job engine and buffer UAPI remain the
stable base. See [[x86-kvm]] and the follow-up plan in [[current-plan]].
