---
name: linux-boot-smp
description: RhetSim boots 2-hart SMP Linux to /init with per-hart PLIC/CLINT wiring
metadata:
  node_type: memory
  type: project
  originSessionId: 4236ed53-3185-4e87-aa27-d61d2920e880
  modified: 2026-11-26T11:45:16.020Z
---

As of 2026-11-26, RhetSim boots a 2-hart SMP Linux to `/init`:

- Kernel config: `CONFIG_SMP=y`, `CONFIG_NR_CPUS=2`; Image at `../linux-6.1/arch/riscv/boot/Image` (SMP, initramfs embedded). Backups: `Image.before-smp`, `.config.before-smp`.
- DTB: `cpu@0`/`cpu@1`, PLIC `0x0c000000` with 4 contexts (M/S per hart), CLINT `num_harts=2`; TOML has `rv-core0`/`rv-core1`, PLIC `num_contexts=4`.
- CLI creates one RiscvCpu per hart, sets `mhartid` and `a0=hartid`, attaches CLINT/PLIC lines per hart (`PlicContextLine` context `2*hart`/`2*hart+1`), and round-robins `exec` over all CPUs.
- Boot log includes `smp: Brought up 1 node, 2 CPUs`; `/proc/interrupts` has CPU0/CPU1 columns, PLIC UART IRQ and per-CPU riscv-timer counts, plus IPI rows.
- `/init` prints markers, sleeps 1s, prints again, then `RHETSIM_INIT_OK`; CLI exits early at the marker. `linux_boot` (2 harts) passes in ~140s debug; full workspace tests green.
- OpenSBI has no platform HSM device; `sbi_hsm_hart_start` starts secondary harts via the CLINT MSIP IPI (and the warm wait loop polls HSM state).

**Why:** Multi-hart exposed the false-AIA issue; see [[aia-false-detect]].
**How to apply:** When adding more harts, extend DTB CPU nodes, PLIC contexts to
`2*N`, CLINT `num_harts`, TOML CPU units, and the CLI loop.

## 2026-11-30: 4/8-hart support

- `env/configs/linux/fragments/smp-8hart.config` builds a shared
  `CONFIG_NR_CPUS=64` kernel variant via `scripts/build-smp-kernel.sh`; it is
  merged after the instance fragment so `NR_CPUS=64` wins. 64 is the platform
  maximum: the simulator's `-smp` cap and the Kconfig max with
  `CONFIG_RISCV_SBI_V01=y` on 64-bit. The 2-hart instance kernel carries the
  same maximum, but its DTB stays at 2 CPUs. OpenSBI needs no rebuild (generic
  platform reads the DTB, up to 128 harts).
- Quick mode `-smp N` already generated CLINT `num_harts=N`, PLIC
  `num_contexts=2N`, N CPU units and a matching DTB. `test smp` boots the
  variant with `-smp 4`/`-smp 8` and checks `smp: Brought up N CPUs`, N
  `/proc/interrupts` columns (CPU0..CPU{N-1}), non-decreasing PLIC/riscv-timer
  counts and INIT_OK.
- Manifest-mode boot now parses the DTB: fewer DTB CPUs than manifest harts is
  a hard error (it used to silently bring up only the DTB CPUs); more DTB CPUs
  warns. Quick mode with an external DTB still requires exact equality.
- MTTCG batch `--steps` is aggregate across harts. OpenSBI secondary harts
  busy-spin in `wait_for_coldboot` before parking, so an 8-hart boot needs a
  larger budget; `smp-boot` defaults to 1B steps and stops early at INIT_OK.
- Validated: 4-hart ST/fast 5/5, safe 2/2; 8-hart ST/fast 3/3; the DTB guard
  negative test; the five-profile MTTCG matrix with the new `div` clock.
- See [[mttcg]] for the runtime and benchmark results.

