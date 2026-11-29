---
name: jit-perf-tuning
description: "RISC-V JIT performance: tiering 24.2s→3.1s, two-level TB cache, failed inlining experiment"
metadata:
  node_type: memory
  type: project
  originSessionId: e4bea1a5-f3ee-41f7-9ee4-07224a46e9f9
  modified: 2026-11-30T03:00:00+08:00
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

Changes live in `components/cpu/rhetsim-cpu-riscv/src/cpu.rs` and `jit.rs`, committed on `dev` as `68efa75` (2026-11-26, pushed). The `--no-jit` CLI flag was committed earlier in `8de7816`.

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

Failed experiment: inlining conditional-branch fall-through into the same native block (to raise the 5.6-insn average block length) made Linux hang in very early boot (only OpenSBI output; PC in `ct_kernel_exit`). It was fully reverted and not root-caused.

Remaining ideas, roughly by value: longer TBs + direct chaining (the next lever;
retry fall-through inlining with tiering in place); register residency and an
inline softmmu fast path (every guest load/store currently calls a Rust helper);
WFI idle fast-forward (interactive mode burns a host core while the guest is
idle); page-level TB invalidation. Tiered compilation and the direct-mapped TB
cache are done.

**Why:** the performance state and the negative result are not in git history yet, and the numbers/variables are easy to lose.
**How to apply:** re-measure with the same benchmark after any JIT change; keep `RHETSIM_JIT_STATS` instrumentation for A/B runs. See [[dev-platform-architecture]] for how these builds feed the planned SDK.
