---
name: mttcg
description: "Opt-in free-running MTTCG: work clock, WakeHub, safe/fast memory, 1.77x SMP compute, 2.57s boot"
metadata:
  node_type: memory
  type: project
  originSessionId: ab60845d-0dc6-4146-b270-a084f5e16263
  modified: 2026-11-30T13:05:00+08:00
---

# MTTCG: free-running multi-threaded guest harts

Implemented on rhetsim `dev` (`3880516` M0, `e5eeb29` M1, `6c87b3d` M2) on top
of `61b29d0`, pushed to `origin/dev`; the task branch `mttcg-fast` is kept.
Dev-platform `main` carries the bench/boot-matrix flags (`b5ac020`), these docs
and the `6c87b3d` pin.

## Usage

```bash
./run.sh start <instance> --batch --steps 200000000 --mttcg            # fast on x86-64
./run.sh start <instance> --batch --mttcg --mttcg-mode safe            # locked-bus reference
./run.sh start <instance> --batch --mttcg --mttcg-slice 4096           # scheduling slice
./run.sh bench --runs 5 --mttcg                                        # boot A/B
./run.sh bench --compute --iterations 50000 --runs 5 [--mttcg]         # one guest loop
./run.sh bench --compute-smp --iterations 50000 --runs 5 [--mttcg]     # two concurrent loops
BOOT_MATRIX_MTTCG=1 ./run.sh test boot-matrix --no-shell               # five-profile MTTCG matrix
```

Default (no `--mttcg`) is the original deterministic sequential loop, byte for
byte. `--trace exec|cpu` falls back to the sequential loop; `--no-jit` is
allowed. `--mttcg` with one hart falls back to the sequential loop.

## Runtime architecture

- One host thread per hart; each owns its `RiscvCpu` and per-hart `JitEngine`.
  No generic Scheduler/UnitThread changes.
- **Work-driven shared clock**: the CLINT `mtime` atomic is the platform clock.
  Each worker calls `clint.tick(retired_instructions)` after every slice; the
  main idle manager adds idle jumps when every non-halted hart is parked. The
  CPU's `time_source` makes the `time` CSR and Sstc read the same atomic.
  With N busy harts, time advances by aggregate retired instructions
  (shared-IPC icount semantics); boot is ~1:1 because only hart 0 is active.
- **WakeHub** (`tools/rhetsim-cli/src/mttcg.rs`): mutex + condvar + per-hart
  parked flags and deadlines. Workers compute `wake_deadline` (min of enabled
  CLINT `mtimecmp` and Sstc `stimecmp`, horizon-filtered) before parking; the
  main jumps to the earliest deadline when all are parked, or wakes parked
  harts every 1 ms while others run. WFI parks on the hub; a 5 ms safety
  timeout re-polls IRQ lines.
- **Device wake hooks** (unset in ST): CLINT `msip`/`mtimecmp`/`mtime` writes,
  PLIC enable/threshold/claim/complete/raise/lower, UART IRQ-level changes and
  stdin `push_input` notify the hub. The hub mutex never nests a device lock:
  workers read devices before parking; the idle manager only touches atomics.
- Main thread: drains UART (batch), checks `RHETSIM_INIT_OK`, `--steps`,
  all-halted, failures; interactive idle uses 10 ms virtual slices with host
  sleeps; batch idle jumps to the next deadline (1 s cap). The no-source case
  force-resumes WFI as a NOP with a 10k-round watchdog.
- Panics are caught, reported, and stop all workers; poison-tolerant locks are
  used throughout. Workers return their CPUs so the existing final log and
  boot-success check stay unchanged.

## Memory model

- **fast** (default on x86-64 with the JIT): `Dram::enable_mttcg_raw()` creates
  a `DirectMemory` view; plain accesses use unaligned raw reads/writes, bulk
  copies are raw, and AMO/LR/SC use host `AtomicU8/16/32/64` CAS loops. The JIT
  fast TLB and direct-DRAM pointer stay enabled. The buffer must be 8-byte
  aligned; otherwise the CLI falls back to safe mode.
- **safe**: no direct-DRAM pointer; every guest access goes through
  `MemBus` -> `Dram` locks, with `MemTarget::atomic_*` serialized under the
  Dram write lock. It is the correctness reference and the non-x86-64 fallback.
- **AtomicMonitor** (`components/cpu/rhetsim-cpu-riscv/src/smp.rs`): all
  AMO/LR/SC execution is serialized by one mutex. AMO bumps an epoch; LR records
  `(pa, size, value, epoch)`; SC fails if the epoch changed (spurious failure is
  allowed) and otherwise CASes the LR value. This is QEMU-style value-based SC
  plus an epoch guard against AMO-induced ABA. Plain non-AMO stores to a
  reserved address are not tracked (DRF guests synchronize with atomics).
- Guest `FENCE` becomes a host `SeqCst` fence: the interpreter emits it in
  MTTCG, and the JIT exits the block (`EXIT_FENCE`) when its MTTCG flag is set.
  Guest `FENCE.I` bumps a shared epoch; each hart checks it at the existing
  1024-instruction IRQ poll and drops its JIT cache. Per-hart FENCE.I already
  invalidates locally (Linux IPIs remote harts).
- Fast mode accepts the QEMU-style contract: plain generated accesses and host
  atomics are not a formally sound Rust memory model, validated on x86-64
  (aligned accesses do not tear). Safe mode is used elsewhere.
- **Lesson**: making interpreter-executed FENCE.I flush the JIT cache in the
  sequential path caused +47% compiles and ~10% boot regression. The flush is now
  gated on MTTCG; compiled FENCE.I exits still flush in both modes.

## Configuration model: QEMU MTTCG vs `--mttcg`

QEMU's MTTCG is a TCG threading mode, not a separate accelerator:
`-accel tcg,thread=multi|single`; `-smp N` only sets the guest hart count.
Modern QEMU defaults to `thread=multi` for supported targets/machines and falls
back to single-threaded TCG where a machine/CPU model is not MTTCG-safe; its
deterministic `-icount` mode requires single-threaded TCG.

RhetSim keeps `--mttcg` explicit because:

1. the sequential loop is the test oracle: ISA JIT/interpreter parity, the
   Spike commit replay, exact runtime counts, golden boot signatures and the
   interactive shell probes all assume lock-step ordering;
2. fast mode is still a QEMU-style experimental contract (raw shared DRAM +
   host atomics, only the boot device set and 2 harts validated);
3. the Linux boot is single-hart, so default MTTCG adds host threads and
   clock/atomic overhead without a latency win; the measured 1.77x is
   parallel-guest throughput;
4. MTTCG changes guest-visible time (shared CLINT `mtime` instead of per-hart
   instruction counts) and WFI/interrupt/UART ordering;
5. `--trace exec|cpu` and deterministic runs need the sequential engine.

The switch is therefore analogous to QEMU's `thread=multi`, not to `-smp`: it
selects the runtime, while `-smp`/manifest CPU units select the guest hart
count.

Future default policy: once devices have an MTTCG-safety classification (or
unified MMIO serialization), the fast-mode memory contract is hardened, and
MTTCG-aware tests exist, select MTTCG automatically for SMP manifests (single
hart stays sequential) and keep `--no-mttcg`/`--mttcg-mode safe` as escape
hatches, mirroring QEMU's default-multi-with-fallbacks model.

## Results (2026-11-30, 8-core Intel Core Ultra 5 225H, x86-64)

| Metric | ST sequential | MTTCG fast |
|---|---:|---:|
| Linux boot, median of 5 | 3721 ms | **2570 ms** |
| 1 guest awk loop, 50k iters, median of 5 | 4409 ms | — |
| 2 concurrent loops, same aggregate work | 8638 ms | **4884 ms** |

The two-loop MTTCG run is 1.77x faster than sequential round-robin and only
1.11x a single loop (near-perfect 2-hart scaling). Boot is ~0.69x ST because
hart 0 runs freely; the MTTCG boot also skips the round-robin wait for the
parked hart. Safe mode boots in ~2.7 s (JIT) and ~5 s with `--no-jit`; fast
mode in ~1.9-2.6 s in different windows.

Slice sweep (`--mttcg-slice`/`RHETSIM_MTTCG_SLICE`): boot medians of 3 at
512/1024/2048/4096/8192 were 2219/2238/2265/2304/2365 ms (smaller is slightly
better); the two-loop 50k compute medians of 5 at 1024/2048/4096 were
4344/4457/4404 ms, i.e. all within noise. The default stays **1024**: it is
best for boot and the compute difference is not robust.

## Validation

- 5/5 fast-mode custom boots and a five-profile fast MTTCG boot matrix
  (`custom u74 c908 c908-full advanced`, no shell) with the golden marker and
  CPU0/CPU1 `/proc/interrupts` checks; 5/5 safe-mode boots and 2/2 safe+no-JIT.
- `mttcg_atomics` (AMO add and LR/SC increments, 10 iterations each, JIT and
  interpreter, safe and raw-DRAM modes) passes; raw Dram concurrent-atomic unit
  tests pass.
- Default gates unchanged: `cargo fmt/clippy/test --workspace`, ISA 171/171,
  Spike 167/171, the five-profile ST boot matrix with interactive shells, and
  the ST boot A/B matches the M0 binary's JIT counters (compiles 6221,
  invalidations 122).
- Interactive MTTCG boot reaches the shell and responds to typed input.
- `.github/workflows/mttcg.yml` (workflow_dispatch + nightly 04:47) runs the
  workspace tests (including the atomics), `BOOT_MATRIX_MTTCG=1 --no-shell`
  for all five profiles, and a report-only single/two-loop bench.

## Limits / next

- Only the boot device set (DRAM/CLINT/PLIC/UART) and 2 harts; the kernel is
  `CONFIG_NR_CPUS=2`. More harts need a kernel rebuild and PLIC context sizing.
- Fast mode is x86-64 only; aarch64 would need guest-fence/host-ordering work.
- Free-running scheduling is nondeterministic; tests must compare markers,
  checksums and medians, never exact step counts or full UART logs.
- No MTTCG CI workflow gating yet beyond the opt-in dispatch/nightly job above;
  it runs the matrix and reports the bench but does not fail on bench numbers.
- Optional tuning: slice sweep is done (default 1024 retained); per-page TB
  invalidation, a bare-metal 2-hart atomic microbenchmark, >2-hart support (needs
  a kernel `NR_CPUS` rebuild and PLIC context sizing), and a Dhrystone/CoreMark
  port remain.
- The generic `rhetsim-runtime` Scheduler/UnitThread remains single-threaded;
  MTTCG is a CLI boot-path feature.

**Why:** the design and the measured win/limits are not obvious from the code;
the FENCE.I gating and the safe/fast split are easy to regress.
**How to apply:** use `--mttcg` only for SMP throughput work; keep the default
path untouched; rerun the two-loop bench and the 5-profile matrix after memory,
clock, WFI or JIT changes. See [[jit-perf-tuning]] and [[current-plan]].
