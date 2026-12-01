---
name: hetero-riscv-soc
description: "PCIe endpoint embedding a 4-hart bare-metal RISC-V SoC: shared window, doorbell, MSI-X, firmware and the M1 smoke"
metadata:
  type: project
---

# Heterogeneous PCIe RISC-V SoC (M1/M2)

Implemented on rhetsim `dev` (M1 `f08fcef`, M2 `aef102b`) and pinned by
dev-platform `54c44fb`. An x86 KVM machine can attach a PCIe endpoint (`1b36:5256`, class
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
`objcopy -O binary -j .text` and embedded as a 264-byte blob. With the hart
ID in a0 it stores 1 at `shared + 0x10 + 8*hart`; hart 0 waits for the other
slots, writes `0x52534f44` ("RSOD") at `shared + 0`, then loops as a mailbox
service: it echoes the host doorbell value to `shared + 8` and processes the
request ring. Harts 1-3 park in `wfi` after publishing their slot.

## Transport (M2)

Shared-window layout beyond the hart slots:

- `0x30` request head (device), `0x34` request tail (host);
- `0x38` completion head (reserved), `0x3c` completion tail (device);
- `0x40` 16-entry request ring, 16 bytes per entry (`arg0` u64, `arg1` u64);
- `0x140` 16-entry completion ring, 16 bytes per entry (`result` u64,
  `status` u64), currently `arg0 + arg1` with status 0.

Indices are free-running counters and the ring slot is `index & 15`. The
firmware processes every entry between head and tail, writes the completion,
advances `shared + 0x30`/`shared + 0x3c` and rings MSI-X once per batch. The
host doorbell register still echoes to `shared + 8`, so the M1 guest test
keeps working.

The shared window is a slice of the same `Dram` the inner harts use: the
outer BAR MMIO and the inner memory bus touch the same buffer, so no copy
is needed. The guest test maps `/sys/bus/pci/devices/<bdf>/resource0`,
checks the magic, waits for DONE, verifies all four hart slots, writes the
host doorbell and waits for the echo. MSI-X enabling is exercised by the
crate unit test (the smoke guest has no driver and only polls).

## Smoke

The x86 smoke compiles a static C guest test with gcc and adds a hetero
boot in quick mode and in manifest mode, asserting `HETERO_REG_MAGIC_OK`,
`HETERO_DONE_OK`, `HETERO_HARTS=0xf`, `HETERO_DOORBELL_OK` and
`HETERO_RING_OK` (two add requests through the request ring).

The same boot optionally builds a PCI test module from
`linux-headers-$(uname -r)`. The headers were built with gcc-12 and pass
`-ftrivial-auto-var-init=zero`, so the module needs a matching compiler:
the smoke uses `HETERO_CC`, else `gcc-12`, and skips the module when
neither is available. The module enables the MSI-X vector with
`pci_alloc_irq_vectors`, submits three add requests, waits for the IRQ and
verifies the completions, printing `HETERO_MSIX_OK`/`HETERO_RING_OK`. The
request/completion ring is per device instance, so the module appends at the
current tail/cmp counters rather than assuming zero.

## Next

- M3: a stable guest driver (char device or ioctl instead of a probe
  self-test), DMA instead of a shared window for larger transfers, and a
  richer inner firmware/OS. virtio-over-PCIe is a candidate; see
  [[x86-kvm]] for the outer machine.
