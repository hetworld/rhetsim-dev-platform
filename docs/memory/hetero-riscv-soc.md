---
name: hetero-riscv-soc
description: "PCIe endpoint embedding a 4-hart bare-metal RISC-V SoC: shared window, doorbell, MSI-X, firmware and the M1 smoke"
metadata:
  type: project
---

# Heterogeneous PCIe RISC-V SoC (M1-M3)

Implemented on rhetsim `dev` (M1 `f08fcef`, M2 `aef102b`, M3 `2bef7d7`)
and pinned by dev-platform `072373c`. An x86 KVM machine can attach a PCIe endpoint (`1b36:5256`, class
0x0b4000) that contains an independent four-hart RV64 bare-metal SoC. The
device is attached with quick `--riscv-soc` or manifest `riscv_soc = true`
and lands behind the next PCIe root port (MSI-X only; no INTx).

## Device layout

- BAR0 is 1 MiB, 64-bit:
  - +0x0000 control: magic `0x52534f43` ("RSOC"), version, host doorbell
    at +0x8, status at +0xc (bit 0 running, bit 1 DONE), hart count at +0x10;
  - +0x0800 one MSI-X table entry, +0x0900 PBA;
  - +0x1000 shared window (0xFF000 bytes).
- MSI-X capability at config 0x40 (one vector), PCIe endpoint capability
  at 0x50 (5 GT/s x1, link up).
- Inner SoC: 16 MiB DRAM at `0x8000_0000`, shared window at `0x8010_0000`,
  doorbell page at `0x9100_0000`. Reading doorbell +8 returns the host
  doorbell value; writing doorbell +0 rings the host (MSI-X).
- Four `RiscvCpu` harts (JIT) run on host threads, each with
  `with_bus_type` on a shared `MemBus` and `exec(1_000_000)` loops. A
  `Drop` stops and joins them, so a guest reboot rebuilds the SoC cleanly.

## Firmware protocol

`components/accel/rhetsim-accel-riscv-soc/firmware/hetero.c` (with
`start.S`) is built by `riscv64-linux-gnu-gcc -march=rv64ima -mabi=lp64
-nostdlib -static -no-pie -Wl,-Ttext=0x80000000`, converted with
`objcopy -O binary -j .text` and embedded as a 416-byte blob. With the hart
ID in a0 it stores 1 at `shared + 0x10 + 8*hart`; hart 0 waits for the other
slots, writes `0x52534f44` ("RSOD") at `shared + 0`, then loops as a mailbox
service: it echoes the host doorbell value to `shared + 8` and processes the
request ring. Harts 1-3 park in `wfi` after publishing their slot.

## Transport (M2/M3)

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
register still echoes to `shared + 8`.

## Driver (M3)

The optional guest module is now a misc character device `/dev/hetero`:

- `HETERO_SUBMIT` (`_IOWR('H', 1, struct hetero_req { op,a,b,c,result,status })`)
  appends one entry to the ring, kicks the doorbell, waits for the
  completion counter to advance (woken by the MSI-X IRQ handler, with an
  echo-IRQ spurious wake handled by rechecking the counter) and returns the
  result/status.
- `mmap(fd, ..., 0)` maps the shared window (BAR + 0x1000, 0xFF000 bytes)
  with `remap_pfn_range` on the BAR physical address, so userspace can fill
  the SUM input directly.
- The probe enables MSI-X with `pci_alloc_irq_vectors` and logs
  `HETERO_MSIX_OK` on the first interrupt. The userspace test opens the
  device, runs two ADD ioctls and one SUM (8 words, expected 36), printing
  `HETERO_IOCTL_OK`/`HETERO_SUM_OK`.

The shared window is a slice of the same `Dram` the inner harts use: the
outer BAR MMIO and the inner memory bus touch the same buffer, so no copy
is needed. The guest test maps `/sys/bus/pci/devices/<bdf>/resource0`,
checks the magic, waits for DONE, verifies all four hart slots, writes the
host doorbell and waits for the echo. MSI-X enabling is exercised by the
crate unit test (the smoke guest has no driver and only polls).

## Smoke

The x86 smoke compiles a static C guest test with gcc and adds a hetero
boot in quick mode and in manifest mode. The test has two modes: `ring`
uses the sysfs BAR mapping and asserts `HETERO_REG_MAGIC_OK`,
`HETERO_DONE_OK`, `HETERO_HARTS=0xf`, `HETERO_DOORBELL_OK` and
`HETERO_RING_OK` (two adds and a sum); `ioctl` uses `/dev/hetero` after the
module is loaded and asserts `HETERO_IOCTL_OK`/`HETERO_SUM_OK`.

The same boot optionally builds the PCI module from
`linux-headers-$(uname -r)`. The headers were built with gcc-12 and pass
`-ftrivial-auto-var-init=zero`, so the module needs a matching compiler:
the smoke uses `HETERO_CC`, else `gcc-12`, and skips the module when
neither is available. The driver appends at the current ring counters
(userspace ring traffic runs first), so it must not assume zero. Note that
`vma->vm_flags` is read-only in 6.8: use `vm_flags_set()` in `mmap`.

## Next

- M4: DMA engine (registered guest buffers, IOMMU-lite whitelist, completion
  MSI-X) alongside the shared window, and move the driver out of the smoke
  into a proper `tools/guest-drivers/hetero/` package with a stable
  ioctl/mmap UAPI. M5 then chooses between bare-metal four-hart/PLIC
  doorbells and an inner OpenSBI + OS with virtio-over-PCIe. See
  [[x86-kvm]] and the follow-up plan in [[current-plan]].
