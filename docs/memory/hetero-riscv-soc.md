---
name: hetero-riscv-soc
description: "PCIe endpoint embedding a 4-hart bare-metal RISC-V SoC: shared window, doorbell, MSI-X, firmware and the M1 smoke"
metadata:
  type: project
---

# Heterogeneous PCIe RISC-V SoC (M1)

Implemented on rhetsim `dev` (`f08fcef`) and pinned by dev-platform
`49677ee`. An x86 KVM machine can attach a PCIe endpoint (`1b36:5256`, class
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

`components/accel/rhetsim-accel-riscv-soc/firmware/hetero.S` is assembled
with `riscv64-linux-gnu-as -march=rv64ima -mabi=lp64` and embedded as a
104-byte blob. With the hart ID in a0 it stores 1 at
`shared + 0x10 + 8*hart`; hart 0 waits for the other slots, writes
`0x52534f44` ("RSOD") at `shared + 0`, rings the host, then polls the
doorbell page, echoes the host value to `shared + 8` and rings again.
Harts 1-3 spin after publishing their slot.

The shared window is a slice of the same `Dram` the inner harts use: the
outer BAR MMIO and the inner memory bus touch the same buffer, so no copy
is needed. The guest test maps `/sys/bus/pci/devices/<bdf>/resource0`,
checks the magic, waits for DONE, verifies all four hart slots, writes the
host doorbell and waits for the echo. MSI-X enabling is exercised by the
crate unit test (the smoke guest has no driver and only polls).

## Smoke

The x86 smoke compiles a static C guest test with gcc and adds a hetero
boot in quick mode and in manifest mode, asserting `HETERO_REG_MAGIC_OK`,
`HETERO_DONE_OK`, `HETERO_HARTS=0xf` and `HETERO_DOORBELL_OK`.

## Next

- M2: a ring/DMA transport, a guest driver enabling MSI-X, and a richer
  inner firmware/OS. virtio-over-PCIe or a custom queue protocol are the
  candidates; see [[x86-kvm]] for the outer machine.
