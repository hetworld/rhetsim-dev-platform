---
name: mttcg
description: "Opt-in free-running MTTCG: div work clock, WakeHub, safe/fast memory, 4/8-hart scaling, integer benchmark"
metadata:
  node_type: memory
  type: project
  originSessionId: ab60845d-0dc6-4146-b270-a084f5e16263
  modified: 2026-11-30T17:30:00+08:00
---

# MTTCG: free-running multi-threaded guest harts

Implemented on rhetsim `dev` (`3880516` M0, `e5eeb29` M1, `6c87b3d` M2);
the 4/8-hart work is on task branch `mttcg-8hart` (DTB guard, divided clock,
4-hart atomics) and merges into local `dev`. Dev-platform `main` carries the
bench/boot-matrix flags, the max-hart (`CONFIG_NR_CPUS=64`) kernel variant, the
integer benchmark and these docs. `dev`/`main` are pushed in batches when
requested.

## Usage

```bash
./run.sh start <instance> --batch --steps 200000000 --mttcg            # fast on x86-64
./run.sh start <instance> --batch --mttcg --mttcg-mode safe            # locked-bus reference
./run.sh start <instance> --batch --mttcg --mttcg-slice 4096           # scheduling slice
./run.sh start <instance> --batch --mttcg --mttcg-clock aggregate      # pre-div clock semantics
./run.sh bench --runs 5 --mttcg                                        # boot A/B
./run.sh bench --compute --iterations 50000 --runs 5 [--mttcg]         # one guest loop
./run.sh bench --compute-smp --iterations 50000 --runs 5 [--mttcg]     # two concurrent loops
./run.sh bench --intbench --harts 1,2,4,8 --runs 5 --iterations 200000 --mttcg
./run.sh test smp riscv-virt --harts 4 --runs 5 [--check-dtb-guard]
./run.sh test smp riscv-virt --harts 8 --mttcg --mttcg-mode fast
BOOT_MATRIX_MTTCG=1 ./run.sh test boot-matrix --no-shell               # five-profile MTTCG matrix
```

Default (no `--mttcg`) is the original deterministic sequential loop, byte for
byte. `--trace exec|cpu` falls back to the sequential loop; `--no-jit` is
allowed. `--mttcg` with one hart falls back to the sequential loop.

## Runtime architecture

- One host thread per hart; each owns its `RiscvCpu` and per-hart `JitEngine`.
  No generic Scheduler/UnitThread changes.
- **Work-driven shared clock**: the CLINT `mtime` atomic is the platform clock.
  Each worker adds retired instructions after every slice; the main idle
  manager adds idle jumps when every non-halted hart is parked. The CPU's
  `time_source` makes the `time` CSR and Sstc read the same atomic.
- **Clock modes** (`--mttcg-clock`/`RHETSIM_MTTCG_CLOCK`):
  - `div` (default): each worker adds `slice_steps / active_harts`, where the
    idle manager publishes the number of running harts. With N balanced harts
    the shared clock advances at roughly one tick per instruction instead of
    N ticks, so the guest timer/IPI rate no longer grows with the hart count.
    Time stays monotonic; harts that fall behind see a faster clock.
  - `aggregate`: the original shared-IPC icount mode, one tick per aggregate
    retired instruction. Kept for compatibility and A/B measurements.
  - Idle jumps advance the clock in both modes.
- **WakeHub** (`apps/rhetsim-cli/src/mttcg.rs`): mutex + condvar + per-hart
  parked flags and deadlines. Workers compute `wake_deadline` (min of enabled
  CLINT `mtimecmp` and Sstc `stimecmp`, horizon-filtered) before parking; the
  main jumps to the earliest deadline when all are parked, or wakes parked
  harts every 1 ms while others run. WFI parks on the hub; a 5 ms safety
  timeout re-polls IRQ lines. The hub mutex never nests a device lock.
- **Device wake hooks** (unset in ST): CLINT `msip`/`mtimecmp`/`mtime` writes,
  PLIC enable/threshold/claim/complete/raise/lower, UART IRQ-level changes and
  stdin `push_input` notify the hub.
- Main thread: drains UART (batch), checks `RHETSIM_INIT_OK`, `--steps`,
  all-halted, failures; interactive idle uses 10 ms virtual slices with host
  sleeps; batch idle jumps to the next deadline (1 s cap). The no-source case
  force-resumes WFI as a NOP with a 10k-round watchdog.
- Panics are caught, reported, and stop all workers; poison-tolerant locks are
  used throughout. Workers return their CPUs so the existing final log and
  boot-success check stay unchanged.
- **DTB CPU-count guard**: manifest-mode boot parses the DTB and rejects a DTB
  with fewer CPUs than the manifest harts (quick mode already requires exact
  equality). This prevents an N-CPU manifest from silently bringing up a
  2-CPU guest. A DTB with more CPUs warns.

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
  1024-instruction IRQ poll and drops its JIT cache.
- Fast mode accepts the QEMU-style contract: plain generated accesses and host
  atomics are not a formally sound Rust memory model, validated on x86-64
  (aligned accesses do not tear). Safe mode is used elsewhere.
- **Lesson**: making interpreter-executed FENCE.I flush the JIT cache in the
  sequential path caused +47% compiles and ~10% boot regression. The flush is
  gated on MTTCG; compiled FENCE.I exits still flush in both modes. A
  WakeHub `min_deadline` lock removal A/B was neutral (N=4 655 -> 653 ms,
  N=8 1279 -> 1274 ms) and was reverted.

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
   host atomics, validated on x86-64 with the boot device set and 2/4/8 harts);
3. the Linux boot is single-hart, so default MTTCG adds host threads and
   clock/atomic overhead without a latency win; the measured 1.29-2.1x is
   parallel-guest throughput;
4. MTTCG changes guest-visible time (shared CLINT `mtime` instead of per-hart
   instruction counts) and WFI/interrupt/UART ordering;
5. `--trace exec|cpu` and deterministic runs need the sequential engine.

The switch is analogous to QEMU's `thread=multi`, not to `-smp`: it selects the
runtime, while `-smp`/manifest CPU units select the guest hart count.

Future default policy: once devices have an MTTCG-safety classification (or
unified MMIO serialization), the fast-mode memory contract is hardened, and
MTTCG-aware tests exist, select MTTCG automatically for SMP manifests (single
hart stays sequential) and keep `--no-mttcg`/`--mttcg-mode safe` as escape
hatches, mirroring QEMU's default-multi-with-fallbacks model.

## >2 harts

- `scripts/build-smp-kernel.sh` builds a `CONFIG_NR_CPUS=64` Linux variant
  (the platform maximum: the simulator's `-smp` cap;
  `env/configs/linux/fragments/smp-8hart.config`) on demand, cached by
  fragment content. The 2-hart instance kernel now carries the same maximum,
  but its DTB stays at 2 CPUs; reference DTBs, goldens and the default build
  are untouched.
- `scripts/tests/smp-boot.sh` (`./run.sh test smp`) boots quick-mode guests with
  `-smp N`, generated manifest+DTB, and checks `smp: Brought up ... N CPUs`,
  INIT_OK, N `/proc/interrupts` CPU columns and non-decreasing timer/PLIC
  counts. It also has a negative DTB-guard test.
- MTTCG batch `--steps` is aggregate across harts. OpenSBI secondary harts
  busy-spin in `wait_for_coldboot` before parking, so the 8-hart boot needs a
  larger budget than 2 harts; `smp-boot` defaults to 1B steps and still stops
  early at INIT_OK.
- 4-hart is the CI correctness gate (ST, MTTCG fast, MTTCG safe); 8-hart is
  measured locally on the 8-vCPU host and is report-only in CI.
- **Integer benchmark**: `tools/bench/rhetsim-bench.c` is an original
  Dhrystone/CoreMark-style freestanding RV64 program (LCG, table/pointer chase,
  mul/div/mod, byte copy/compare, function-pointer dispatch, checksum). It is
  built with the cross gcc (`scripts/build-bench.sh`), staged into an appended
  `/bench/bench` cpio (`scripts/build-bench-initramfs.sh`) and run by
  `bench --intbench` with one pinned worker per hart. Host wall time is the
  scaling metric; the guest `guest_ns` uses the shared virtual clock and is
  diagnostic only.
- `--intbench` boots each hart count separately, checks the guest selftest
  against `tools/bench/selftest.expected`, runs one unrecorded warmup round,
  then medians of the timed rounds and checks every worker checksum/CPU.

## Results (2026-11-30, 8-vCPU Intel Core Ultra 5 225H, x86-64)

2-hart, median of 5, default `div` clock:

| Metric | ST sequential | MTTCG fast |
|---|---:|---:|
| Linux boot | 2920 ms | **2122 ms** |
| 1 guest awk loop, 50k iters | 4526 ms | — |
| 2 concurrent loops, same aggregate work | 7536 ms | **3519 ms** |

Two loops are 2.14x faster than sequential round-robin and 1.29x a single loop.
The old aggregate clock measured 2570 ms boot and 4884 ms two-loop compute;
`div` improves both. Safe mode boots in ~2.7 s (JIT) and ~5 s with `--no-jit`.

Integer benchmark (`--intbench --iterations 200000`, 7 runs, 200k iterations
per worker). The harness reports job wall (command send to all DONE) and the
timed-loop window (last BEGIN to last DONE):

| Harts | wall | loop | wall scale | loop scale |
|---:|---:|---:|---:|---:|
| 1 | 361 ms | 169 ms | 1.00 | 1.00 |
| 2 | 464 ms | 180 ms | 1.56 | 1.88 |
| 4 | 638 ms | 124 ms | 2.26 | 5.45 |
| 8 | 1105 ms | 162 ms | 2.61 | 8.35 |

The loop window can look superlinear because process starts are staggered (it
starts at the last BEGIN); treat it as a diagnostic, not an exact throughput
number. The wall is dominated by per-round process startup, not the MTTCG
compute loop: with `--iterations 1` (startup-dominated) 1 hart took 194 ms and
8 harts 830 ms, while the 200k timed loops were 124-180 ms. The guest
serializes exec/mmap/fault for eight concurrent processes; a persistent-worker
benchmark would separate the two. Host-only C threads scale normally (8 threads
44 ms vs 1 thread 38 ms for the same loop), so the host is not the limit.

PLIC and AtomicMonitor experiments (2026-11-30): a per-context atomic asserted
cache for PLIC `is_asserted` (avoiding the read lock + source scan) measured
~4% slower at 4 harts and ~3% slower at 8 in an interleaved A/B, and was
reverted. Sharding AtomicMonitor by physical address (64 shards, per-hart LR
address) measured ~7% faster at 8 harts but ~12% slower at 4, failing the
no-4-hart-regression gate, and was reverted. The WakeHub `min_deadline` lock
removal was neutral earlier. This is consistent with the compute loop being
near-linear: the job wall is a startup/benchmark artifact, not a hot-path
serialization limit. The host must be idle: three orphaned simulators (36% CPU)
distorted one table by ~15%.

Slice sweep (`--mttcg-slice`/`RHETSIM_MTTCG_SLICE`): boot medians of 3 at
512/1024/2048/4096/8192 were 2219/2238/2265/2304/2365 ms (smaller is slightly
better); the two-loop 50k compute medians of 5 at 1024/2048/4096 were
4344/4457/4404 ms, all within noise. The default stays **1024**.

## Validation

- 4-hart ST 5/5 and MTTCG fast 5/5, safe 2/2; 8-hart ST 3/3 and MTTCG fast
  3/3; all reach `RHETSIM_INIT_OK` with `smp: Brought up ... N CPUs`, N
  `/proc/interrupts` columns and non-decreasing timer/PLIC counts.
- The DTB guard rejects an N-CPU manifest with the 2-CPU instance DTB.
- `mttcg_atomics` covers 2 and 4 harts (AMO add and LR/SC increments, JIT and
  interpreter, safe and raw-DRAM modes); raw Dram concurrent-atomic unit tests
  pass.
- Default gates unchanged: `cargo fmt/clippy/test --workspace`, ISA 171/171,
  Spike 167/171, the five-profile ST boot matrix, and the five-profile MTTCG
  boot matrix with the `div` default.
- Interactive MTTCG boot reaches the shell and responds to typed input.
- `.github/workflows/mttcg.yml` (workflow_dispatch + nightly 04:47) runs the
  workspace tests, the five-profile MTTCG matrix, the 4-hart quick-boot gate
  and a report-only 4-hart integer benchmark. The new gate must be pushed
  together with the rhetsim pin so CI sees the DTB guard and `div` clock.

## Limits / next

- Fast mode is x86-64 only; aarch64 would need guest-fence/host-ordering work.
- Free-running scheduling is nondeterministic; tests must compare markers,
  checksums and medians, never exact step counts or full UART logs.
- 8-hart job wall is ~2.6x because each benchmark round starts eight guest
  processes (exec/mmap serialization); the timed compute loop is near-linear.
  PLIC asserted caching and AtomicMonitor sharding were measured and reverted
  (no gate win). A persistent-worker benchmark would give an exact compute
  throughput number.
- The max-hart kernel (`CONFIG_NR_CPUS=64`) is built on demand and may be
  reclaimed by `cache-gc`; `test smp`/`bench --intbench` rebuild it. It is not
  part of `./run.sh build`, the 2-hart instance, the SDK, or the boot matrix.
- 16/32+ harts, CPU hotplug, NUMA, MSI/AIA and a shared JIT code cache remain
  out of scope.
- The `rhetsim-runtime` Scheduler/UnitThread remains single-threaded. The
  MTTCG engine now lives in `rhetsim-runtime::mttcg` behind `MttcgHart` /
  `MttcgPlatform`, but it is still a boot-path feature; the CLI adapter
  (`apps/rhetsim-cli/src/mttcg.rs`) parses the knobs and wires `RiscvCpu`,
  CLINT, PLIC and the boot UART.
- The 2026-12-10 migration (`5926913`) moved the engine out of the CLI.
  `MttcgTuning` carries the timebase/idle policy that used to be CLI
  constants. Regression check: `test smp riscv-virt --harts 2 --mttcg
  --mttcg-mode safe|fast` (both pass); `cargo test -p rhetsim-runtime
  --lib mttcg` covers engine lifecycle and mode selection.

**Why:** the design, the clock-mode trade-off and the measured scaling/limits
are not obvious from the code; the FENCE.I gating and the safe/fast split are
easy to regress.
**How to apply:** use `--mttcg` only for SMP throughput work; keep the default
sequential path untouched; rerun the intbench table and the 5-profile matrix
after memory, clock, WFI or JIT changes. See [[jit-perf-tuning]],
[[linux-boot-smp]] and [[current-plan]].
