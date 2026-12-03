---
name: jit-perf-tuning
description: "RISC-V JIT performance: tiering 24.2s→3.1s, fast TLB, negative chaining/opt/tier-up experiments"
metadata:
  node_type: memory
  type: project
  originSessionId: e4bea1a5-f3ee-41f7-9ee4-07224a46e9f9
  modified: 2026-11-30T20:00:00+08:00
---

Boot-to-init benchmark (kernel Image #7 with BusyBox initramfs, 2 harts, ~134M steps, release CLI, JIT on):

| Step | Wall | Note |
|---|---:|---|
| baseline | 78.1s | |
| `sfence.vma` no longer invalidates JIT cache | 53.2s | invalidations 2403→690, compiles 438k→254k |
| Cranelift `opt_level=none` | 37.1s | blocks average ~5.6 guest insns; compile cost dominated |
| IRQ polling every 1024 insns instead of per block | 33.4s | |
| `enable_verifier=false`, `unwind_info=false`, `enable_alias_analysis=false` | **23.6s** | final, ~5.7M steps/s |

Diagnosis came from new stats (`RHETSIM_JIT_STATS=1`, printed on CPU Drop): executions, compiles, invalidations, slow loads/stores, sfence/satp counts.

Current platform harness (2026-11-27): `./run.sh bench --runs 1` with the external-initrd
kernel measured 23.6s / 113.4M steps / ~4.8M steps/s; hart 0: `execs=9.1M compiles=132k
invalidations=247`. The harness captures the stderr counters and reports steps/s per run.

Changes live in `components/cpu/rhetsim-cpu-riscv/src/cpu.rs` and the JIT (originally `components/cpu/rhetsim-cpu-riscv/src/jit.rs`, now `crates/rhetsim-tcg/src/frontends/riscv/jit.rs`), committed on `dev` as `68efa75` (2026-11-26, pushed). The `--no-jit` CLI flag was committed earlier in `8de7816`.

2026-11-30 tiering (rhetsim `43c3b6c`): interpret a block start until it has
been seen `RHETSIM_JIT_HOT` times (default 64), then compile it;
`RHETSIM_JIT_HOT=1` restores compile-on-first. Same harness:

| Mode | Wall | Compiles | Compile time |
|---|---:|---:|---:|
| compile-on-first | 24.2 s | 154,403 | 12.2 s |
| hot=16 | 4.0 s | 14,930 | 1.2 s |
| hot=32 | 3.3 s | 8,953 | 0.7 s |
| **hot=64 (default)** | **3.0-3.1 s** | **6,247** | **0.54 s** |
| hot=128 | 3.0 s | 4,254 | 0.4 s |
| no-JIT interpreter | 6.7 s | — | — |

The two-level TB cache (16K direct-mapped + HashMap, 97.3% fast-hit rate) and
compile-time counters are `4686a8d`; they did not change wall time on their own,
which proved compilation was the bottleneck. Tiering is the ~8x win and makes
the JIT ~2.2x faster than the interpreter. The five-profile boot matrix, JIT
difftest, ISA 171/171 and Spike 167/171 pass with tiering.

2026-11-30 fast TLB (rhetsim `4fc489d`, pushed; dev-platform pin `5d3fd67`):
`FAST_TLB_SIZE` 256 → 1024 and the hard-coded `0xFF` index mask in the four
emitted load/store fast paths became `FAST_TLB_MASK`. Same boot harness:

| Metric | 256 entries | 1024 entries |
|---|---:|---:|
| slow loads | 245,935 | 77,278 (-68%) |
| slow stores | 48,386 | 39,580 (-18%) |
| wall (median) | ~3.1-3.2 s | ~3.1-3.2 s |
| compile | ~530-540 ms | ~540 ms |

The inline TLB fast path was already present, so misses were not the
bottleneck; the change is kept for memory-heavy guests and removing the magic
mask, not for boot time. `jit-memory-fastpath` is merged into `dev` and
verified with workspace tests, ISA 171/171, and the five-profile boot matrix.

Failed experiment: inlining conditional-branch fall-through into the same native block (to raise the 5.6-insn average block length) made Linux hang in very early boot (only OpenSBI output; PC in `ct_kernel_exit`). It was fully reverted and not root-caused.

Negative JIT experiments (2026-11-30; the local-only branch refs were lost
after the host switch — see [[jit-branches]] for the inventory):

| Branch | Commit | Idea | Result |
|---|---|---|---|
| `jit-chaining` | `53f672d` | long TBs + direct chaining | ~4% at chain=16; chain>=64 hangs early Linux boot deterministically (also with `RHETSIM_JIT_HOT=1`), not root-caused |
| `jit-opt-level` | `6e281d7` | global `opt_level=speed` | broke FP flags (`fcsr` JIT 0 vs interpreter 25); comment-only record |
| `jit-opt-split` | `55ab0f8` | FP blocks `none` / integer blocks `speed` | FP-safe, but compile +40% (0.54→0.77 s) and wall +12% (3.18→3.58 s) |
| `jit-tier-up` | `617c837` | compile `none` first, recompile hot integer blocks at `speed` | threshold 10k: 133 promotions, 3.12 s vs 3.08 s, compile +19 ms; 1k: 960 promotions, 3.34 s; no measurable speedup, default disabled |

Takeaway: blocks average ~5 guest instructions and are dominated by dispatch
and helper calls, so Cranelift optimization levels do not buy wall time on the
boot workload; they only add compile time. Further codegen tuning needs a
compute-bound benchmark (Dhrystone/CoreMark). The dual-module/tier-up
experiment is documented here and in [[jit-branches]]; its local branch refs
no longer exist.

2026-11-30 WFI idle fast-forward (rhetsim `b7c8b48`, local `dev`):

- `RiscvCpu` tracks a WFI wait and idle virtual time. `exec` stops at the WFI
  boundary, and traps/`wake_from_wfi` clear the wait. The `time` CSR and the
  Sstc comparator use `insn_count + idle_time`; `minstret` still counts only
  retired instructions.
- The CLI skips execution for parked harts. When every non-halted hart is
  parked it advances CLINT mtime and virtual time to the earliest enabled
  CLINT/Sstc deadline (one-hour horizon): batch jumps up to 1 s per iteration,
  interactive paces 10 ms slices with host sleeps and polls UART input. With
  no wake source, WFI falls back to a NOP.
- Interrupt-enable CSR writes (`mstatus`/`sstatus`/`mie`/`sie`/`mip`/`sip`)
  now poll interrupts immediately. The idle loop is much shorter than the
  1024-instruction IRQ poll: `csrsi sstatus,2` followed by another WFI could
  re-disable interrupts before a pending Sstc timer was seen, which hung the
  c908 profile in `/init`'s `sleep 1`.
- Bench (custom): 3.55 s baseline run -> 3.09 s median of 3; JIT execs
  8.71M -> 6.91M. The step counter now reports retired instructions instead
  of `batch * harts`, so old and new step totals are not directly comparable.
  Interactive shell idle CPU dropped from ~100% of a core to ~19%.
- Five-profile boot matrix (with shells), ISA 171/171, Spike 167/171 and the
  workspace tests pass.

2026-11-30 compute benchmark (`./run.sh bench --compute`): a BusyBox awk
integer loop (`for(i=0;i<N;i++) s+=i%7`, 10,000 iterations) runs guest compute
without I/O. Median of 3 on the custom profile: **JIT 1.25 s vs interpreter
7.6 s** (~6x). Run-to-run variance is high (one run in each set was 3-5x
slower), because the guest process can migrate between the two harts and each
hart has its own JIT cache; compare medians and use more runs for regressions.
The marker is split in the awk source (`"AWK" "DONE"`) so the echoed command
line does not match the output marker. A Dhrystone/CoreMark port can replace
or complement the awk loop in the same mode.

2026-11-30 TB cache map merge (rhetsim `61b29d0`):

- The compiled-block map and the cold-visit counter map are now a single
  FxHash-hashed map with `Cold(count)` / `Compiled(tb)` values. A fast-cache
  miss performs one lookup instead of two, and the TB map no longer uses
  SipHash (the key is a guest PC plus privilege and satp).
- Same-window A/B (custom boot, 3 runs each): 3187 ms -> 3007 ms median
  (~5.6% faster); compile time 630-640 ms -> 600-620 ms. The compute benchmark
  is unchanged (median ~1.25 s). ISA 171/171, Spike 167/171, workspace tests
  and the five-profile boot matrix pass.
- Negative result: replacing `JitCpuState.regs` with a pointer to the CPU's
  register file (removing the 256-byte copy in and out of every block) was
  neutral on the boot (3074 vs 3087 ms) and slightly worse on the compute
  median (1296 vs 1251 ms); reverted. Per-block dispatch and the native call
  dominate, not the state copy.
- HOT=16/32/128 with the new cache measured 3.83 s / 3.11 s / 2.89 s versus
  2.87 s at the default 64 in that window; keep 64.

Register residency attempts (2026-11-30, both reverted):

- Deferred stores with a per-block SSA register cache and a flush at every
  exit: boot 3086 ms vs ~3007-3077 ms baseline, compute median 1354 vs
  1252 ms, compile time +80 ms. The flush code is duplicated on every exit
  path and the short blocks leave little reuse.
- Load-only forwarding (stores stay immediate, loads are cached in SSA):
  same-window boot 2936 vs 2911 ms, compute median 1287 vs 852 ms. Keeping
  values live across a short block raises compile pressure without enough
  redundant loads to pay for it.
- The compute benchmark is noisy (guest process migration between harts and
  per-hart JIT caches; one run in a set can be 3-4x slower). Treat compute
  deltas below ~20% cautiously and use more runs. The boot benchmark is
  stable enough for A/B at the few-percent level.

AMO / softmmu lowering (2026-11-30, reverted): the boot executes ~162k AMOs
on hart 0 (counted in the interpreter). Native AMO lowering (leaving AMOs
inside blocks) was tried with host `atomic_rmw` and with a plain
load/compute/store fast path plus a helper for LR/SC and TLB misses. They
measured 2867 ms and 2923 ms versus a same-window 2854 ms baseline. The
interpreter AMO exit is cheap in this single-threaded simulator, while the
longer blocks and extra compile work (compile 620 -> 650-660 ms) cost more.
Softmmu slow-path inlining only targets ~117k helper accesses per boot
(77k loads + 40k stores), so it is unlikely to pay off either. Both were left
unmerged.

2026-11-30 MTTCG (rhetsim `dev` `3880516`/`e5eeb29`/`6c87b3d`, pushed):

- Free-running hart threads with a work-driven clock (CLINT `mtime` advances by
  retired instructions plus all-parked idle jumps), a WakeHub for WFI parking,
  device wake hooks (CLINT/PLIC/UART/stdin) and a shared `AtomicMonitor` for
  AMO/LR/SC. The default sequential path is untouched; `--mttcg` is opt-in.
- Fast mode (default on x86-64 with the JIT) keeps the direct-DRAM fast TLB and
  enables `Dram::enable_mttcg_raw()`: raw unaligned plain accesses, raw bulk
  copies and host-atomic AMO/CAS. Safe mode routes every access through the
  locked bus and is the x86 fallback/correctness reference.
- 50k-iteration awk compute, medians of 5: one loop 4.41 s; two concurrent loops
  8.64 s with the sequential round-robin vs **4.88 s with MTTCG (1.77x)**, i.e.
  only 1.11x a single loop. Boot: 3.72 s ST vs **2.57 s MTTCG**. Safe-mode
  boots ~2.7 s; with `--no-jit` ~5 s. See [[mttcg]].
- Lesson: making interpreter-executed FENCE.I flush the JIT cache in the
  sequential path cost +47% compiles (6221→9175) and ~10% boot (3.36→3.70 s in
  the same window). The flush is now gated on MTTCG; compiled FENCE.I exits
  still flush. The ST JIT counters match the pre-MTTCG binary exactly.
- 5/5 fast boots, 5/5 safe boots, 2/2 safe+no-JIT, the five-profile MTTCG boot
  matrix, and the cross-hart atomics tests (AMO add and LR/SC, JIT/interpreter,
  safe/raw DRAM) pass. Default ISA/Spike/ST matrix gates unchanged.

2026-11-30 page-level TB invalidation experiment (branch
`jit-page-invalidation` `d7edaa0`, **not merged**):

- Each translated block records the guest physical pages it came from; a
  per-engine code/dirty page bitmap routes stores to code pages through the
  slow path and marks them dirty. FENCE.I invalidates only blocks on dirty
  pages (MTTCG keeps the full flush for cross-hart safety).
- Custom boot, same window, 5 runs: 2876 -> 2842 ms (~1.2%); compiles
  6221 -> 5733 (-7.8%); compile time 598 -> 559 ms; fast-cache misses -13%;
  slow stores +21%. Compute benchmarks were within their usual noise.
- A correctness guard that full-flushes after SFENCE.VMA/satp (to cover a
  code-VA remap without a store to the new page) made the boot 3290 ms and
  compiles 9156 (+47%), negating the win. The page-level path cannot cover
  remap-without-store, so the branch was not merged.
- The experiment also re-enabled interpreter-executed FENCE.I invalidation
  (gated since M1); the page-level dirty check made it free when no code page
  was written. The branch is local only; see [[jit-branches]] for inspection
  commands and the final status.

2026-11-30 >2-hart MTTCG and the integer benchmark (rhetsim branch
`mttcg-8hart`; dev-platform):

- A Linux variant (`smp-8hart.config`, `scripts/build-smp-kernel.sh`, now
  `CONFIG_NR_CPUS=64`) makes 4/8-hart quick-mode guests possible
  without touching the 2-hart instance kernel, reference DTBs or goldens.
  `./run.sh test smp` checks `smp: Brought up N CPUs`, N
  `/proc/interrupts` columns and non-decreasing timer/PLIC counts; a negative
  test rejects an N-CPU manifest with the 2-CPU instance DTB. Manifest-mode
  boot now rejects a DTB with fewer CPUs than the manifest.
- `tools/bench/rhetsim-bench.c` is an original Dhrystone/CoreMark-style
  freestanding RV64 benchmark (no libc/third-party source), built by
  `scripts/build-bench.sh` with the CI cross compiler, staged as an appended
  `/bench/bench` cpio, and driven by `bench --intbench --harts N`. Host wall
  time is the scaling metric; guest `clock_gettime` uses the shared virtual
  clock and is diagnostic only. Selftest checksum lives in
  `tools/bench/selftest.expected`; the host compares every worker's checksum.
- MTTCG clock: the original aggregate clock advances one tick per retired
  instruction across all harts, so with N busy harts each hart receives timer
  ticks at ~N times the ST rate. `--mttcg-clock div` (now the default) adds
  `slice_steps / active_harts`, giving roughly the ST tick rate while staying
  monotonic; `aggregate` remains selectable. A `max` per-hart experiment was
  rejected because late/slow harts saw frozen guest time (`guest_ns=0`).
- 2-hart median of 5 with `div`: boot 2920 ms ST -> 2122 ms MTTCG (was 2570 ms
  under aggregate); two 50k awk loops 7536 ms ST -> 3519 ms MTTCG (was
  4884 ms); single loop 4526 ms, so two-loop MTTCG is 1.29x a single loop.
- Integer benchmark, 200k iterations/worker, 7 runs. The harness now reports
  job wall and the last-BEGIN to last-DONE loop window:
  1/2/4/8 harts wall = 361/464/638/1105 ms (wall scale
  1.00/1.56/2.26/2.61), loop = 169/180/124/162 ms (loop scale
  1.00/1.88/5.45/8.35). The loop window can look superlinear because process
  starts are staggered (it starts at the last BEGIN); use it as a diagnostic,
  not an exact throughput number.
- **The 8-hart wall is dominated by benchmark process startup, not the MTTCG
  compute loop**: with `--iterations 1`, 1 hart took 194 ms and 8 harts 830 ms;
  the guest serializes exec/mmap/fault for eight concurrent processes. The
  200k timed loops were 124-180 ms. Host-only C threads scale normally
  (8 threads 44 ms vs 1 thread 38 ms for the same integer loop), so the host is
  not the limit. A persistent-worker benchmark would separate startup from
  compute; the current per-round process spawn makes the job wall a poor
  scaling metric.
- PLIC/AtomicMonitor experiments (2026-11-30), interleaved A/B on an idle host:
  a per-context atomic asserted cache for PLIC `is_asserted` (avoid the read
  lock + source scan) was ~4% slower at 4 harts and ~3% slower at 8, reverted.
  Sharding AtomicMonitor by physical address (64 shards, per-hart LR address)
  was ~7% faster at 8 harts but ~12% slower at 4, failing the no-4-hart-
  regression gate, reverted. WakeHub `min_deadline` lock removal was neutral
  (N=4 655 -> 653 ms, N=8 1279 -> 1274 ms). This is consistent with the
  compute loop being near-linear and the wall being a startup artifact.
  Beware orphaned simulator processes: three 4-hour-old CLI processes (36%
  host CPU) distorted one table by ~15%.
- 4-hart ST/fast 5/5 and safe 2/2; 8-hart ST/fast 3/3; the five-profile MTTCG
  matrix passes with `div`; 2/4-hart atomics pass.

2026-12-04 TCG engine refactor (rhetsim `55a616d`): TB cache, tiering and
dispatch moved into `rhetsim-tcg`'s `TcgEngine`; the RISC-V JIT is now a
frontend behind `TcgFrontend`/`TcgHostBackend`. Compute benchmark
(`./run.sh bench --compute --runs 3`): JIT median **1038 ms**, interpreter
(`--no-jit`) median **8549 ms** (~8.2x). JIT stats: execs=54.15M,
compiles=11.7k, compile=133.5 ms, fast_hits=53.67M, fast_misses=8.01M,
hot=64, tier_skips=7.54M. This is within the pre-refactor 1.0-1.25 s
run-to-run range; no measurable regression.

Remaining ideas, roughly by value: a persistent-worker intbench to measure
exact compute throughput across rounds; long TBs + chaining are blocked on the
chain>=64 hang and had only ~4% upside at chain=16. MTTCG slice tuning is done
(default 1024 retained). The Dhrystone/CoreMark-style port is
`bench --intbench`.

**Why:** the performance state and the negative result are not in git history yet, and the numbers/variables are easy to lose.
**How to apply:** re-measure with the same benchmark after any JIT change; keep `RHETSIM_JIT_STATS` instrumentation for A/B runs. See [[dev-platform-architecture]] for how these builds feed the planned SDK.
