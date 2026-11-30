# Current plan and progress (2026-11-30)

Completed: P0 (XThead/Smepmp/C908 full profile, FP/bitmanip JIT lowering),
P1 (JIT/interpreter difftest, riscv-tests compliance 171/171 under both
engines, boot matrix + CI, Spike instruction-level difftest 167/171 with four
documented skips), M4 custom CPU profile finalization: `rhetsim-rv64imac`
stays the stable Linux default, `rhetsim-rv64-advanced` carries every
implemented standard extension (growing with new ones), and the transitional
`rhetsim-rv64ima` became a test-only fixture. The advanced reference platform
is used by the ISA/JIT/Spike tests and the five-profile boot matrix.

M5 SoC / Board / Machine topology is complete on rhetsim `dev` (`77501d4`):
machine files select one SoC and one board, and the loader merges both layers
into the existing flat `Manifest` at load time. Same-id buses merge their
initiators, participants, targets and connections. The loader validates
duplicate ids, dangling bus/IRQ references, memory-map overlaps, the SoC CPU
profile and the board DTB `riscv,isa` string (with `g`/`b` alias expansion).
Reference compositions `riscv-virt`, `advanced`, `k230` (C908) and
`visionfive2` (U74) live under `platforms/reference/server/topology/`; flat
manifests keep working unchanged. Also fixed `riscv-virt-advanced.toml` to
boot its own DTB.

Quick CLI and DTB generation are complete on rhetsim `dev` (`f9cbfd9`):
`rhetsim-cli -machine ...` builds a flat manifest from presets, generates a
matching DTB (`rhetsim-fdt` + `DtbBuilder`), validates external DTBs and
patches `/chosen` with `-append`; `--print-manifest`/`--print-dtb`/`--dtb-out`
provide the graduation path to manifest mode. Verified with generated-DTB
boots for virt/advanced/k230/visionfive2, an external DTB with `-append`, and
the five-profile boot matrix.

JIT performance is now tiered on rhetsim `dev` (`43c3b6c`): cold block starts
are interpreted until `RHETSIM_JIT_HOT` visits (default 64), then compiled;
`RHETSIM_JIT_HOT=1` restores compile-on-first. The Linux boot dropped from
~24.2 s (compile-on-first) to ~3.1 s, about 2.2x faster than the 6.7 s
interpreter, and compilation fell from ~12.2 s to ~0.5 s. A two-level TB cache
and compile-time counters landed in `4686a8d`. The five-profile boot matrix,
JIT difftest, ISA 171/171 and Spike 167/171 pass.

Fast TLB is merged on rhetsim `dev` (`4fc489d`, pushed): 1024 entries (was
256) with the index mask derived from the size instead of a hard-coded `0xFF`.
slow loads drop 68% and slow stores 18% while boot wall time stays ~3.1-3.2 s.
The other JIT experiments from this round (long TB/chaining, global and
dual-module `opt_level=speed`, hot-block tier-up) were measured and left on
unmerged branches: none beat the tiered baseline on the boot workload. Details
and the branch/commit list are in [[jit-perf-tuning]].

WFI idle fast-forward landed on rhetsim `dev` (`b7c8b48`, local): parked harts
skip the guest idle loop. Batch runs advance virtual time to the next enabled
CLINT/Sstc deadline; interactive runs pace 10 ms slices and sleep, polling UART
input. The bench improved from 3.55 s (baseline run) to 3.09 s median (JIT
execs 8.71M → 6.91M) and interactive shell idle host CPU dropped from ~100% to
~19% of a core. The work also fixed the Sstc idle hang: `exec` now stops at the
WFI boundary, and interrupt-enable CSR writes poll interrupts immediately so a
pending timer is not missed by the short idle loop.

A guest compute benchmark is available via `./run.sh bench --compute`: a
BusyBox awk integer loop (10k iterations by default) reports host wall time per
run and the median. On the custom profile the median of 3 is ~1.25 s with JIT
vs ~7.6 s with `--no-jit`.

The JIT TB cache now keeps cold counters and compiled blocks in one
FxHash-hashed map (`61b29d0`), so a fast-cache miss does one lookup instead of
two. Same-window boot A/B: 3.19 s → 3.01 s median (-5.6%), compile time
630-640 ms → 600-620 ms; the compute benchmark is unchanged. A
register-file-pointer experiment (removing the 256-byte per-block state copy)
was neutral and was reverted.

MTTCG is implemented on rhetsim `dev` (`3880516`, `e5eeb29`, `6c87b3d`,
pushed): opt-in `--mttcg` runs free-running hart threads on a work-driven
clock with a WakeHub and CLINT/PLIC/UART/stdin wake hooks. Fast mode (default
on x86-64 with the JIT) keeps the direct-DRAM fast TLB and adds a raw Dram with
host atomics; safe mode routes everything through the locked bus. Two
concurrent 50k awk loops: 8.64 s sequential round-robin → 4.88 s MTTCG (1.77x)
vs 4.41 s for one loop; the MTTCG boot is 3.72 s → 2.57 s. `./run.sh bench
--compute-smp` and `BOOT_MATRIX_MTTCG=1` exercise it; the five-profile MTTCG
matrix, cross-hart atomics tests (JIT/interpreter, safe/raw) and all default
gates pass. The interpreter FENCE.I JIT flush is gated to MTTCG so the ST JIT
counters stay identical. Dev-platform `main` `b5ac020` adds the bench/matrix
flags and the pin is `6c87b3d`. Details in [[mttcg]]. The opt-in
`.github/workflows/mttcg.yml` job (dispatch/nightly) runs the workspace tests,
the five-profile MTTCG matrix and a report-only bench; the slice sweep
(512/1024/2048/4096/8192) showed no robust compute gain, so the default stays
1024.

P2 dev-platform platform integration is also complete: an instance selects
`[platform] profile = custom | advanced | u74 | c908 | c908-full` in
`instance.toml`; `build` materializes the profile manifest/DTB into `bin/` and
`start` uses them by default (`RHETSIM_MANIFEST`/`RHETSIM_DTB` still override).
`boot-matrix` resolves every profile through the same helpers, and SDK packaging
follows the selected profile. Verified with instance-selected u74 and c908-full
boots plus the full five-profile boot matrix.

State when this note was written: rhetsim `dev` = `6c87b3d` (M5 topology
layers, quick CLI/DTB generation, tiered JIT, fast TLB, WFI idle fast-forward,
merged TB cache, MTTCG M0–M2); dev-platform `main` pins `6c87b3d`
and keeps `./run.sh test difftest`, its CI step and the
`device-tree-compiler` dependency. `repos/` was fetched and
`./run.sh verify-lock` passes. `cargo fmt/clippy/test --workspace`, layered
boots for `riscv-virt`/`advanced`/`k230`/`visionfive2`, quick-mode generated-DTB
boots, an external DTB with `-append`, and the five-profile boot matrix pass.
The tiered JIT with the fast TLB, WFI fast-forward and merged TB cache
benchmarks at ~3.0-3.7 s median vs 6.7 s no-JIT; the compute benchmark is
~1.25 s JIT vs ~7.6 s interpreter per 10k iterations. MTTCG boots in 2.57 s
and runs two concurrent 50k loops in 4.88 s vs 8.64 s sequential. The
boot-matrix shell check anchors its markers because the echoed command line
used to match an unanchored grep. The 171-test ISA run and the Spike difftest
(167/171, four documented skips) pass.

Next work:

- **P7 performance**: tiering, the fast TLB, WFI idle fast-forward, the merged
  TB cache and MTTCG landed (24.2 s → ~3.0-3.7 s ST boot; MTTCG boot 2.57 s;
  two concurrent 50k awk loops 4.88 s vs 8.64 s sequential). A guest compute
  benchmark is available (`./run.sh bench --compute`): ~1.25 s JIT vs ~7.6 s
  interpreter median for 10k iterations (noisy; see below), and
  `./run.sh bench --compute-smp [--mttcg]` measures two concurrent loops.
  Register residency (two forms) and native AMO lowering (two forms) were tried
  and regressed; details in [[jit-perf-tuning]]. MTTCG design and limits are in
  [[mttcg]]. Page-level TB invalidation was implemented and measured on branch
  `jit-page-invalidation` (`d7edaa0`): ~1.2% boot win and -7.8% compiles, but
  code-VA remaps without a store are not covered and the correctness guard
  costs ~17% boot, so it was not merged. Unmerged JIT/MTTCG experiment branches
  and their status are catalogued in [[jit-branches]]. Next are >2-hart support
  (kernel `NR_CPUS`/PLIC sizing), a Dhrystone/CoreMark port, and the SDK. Measure with
  `./run.sh bench --runs N` / `bench --compute[-smp]` and `RHETSIM_JIT_HOT`.
  Long TB/chaining remains blocked on the chain>=64 hang and had only ~4%
  upside at chain=16.
- **P3 SDK/release** is the next product milestone: first SDK bundle with
  sysroot and kernel config/headers, the `sdk/examples/hello` consumer, and
  release automation (P4).
- Optional: embedded DTB source (`FW_FDT_PATH`/kernel built-in DTB) with the
  planned embedded > external > generated precedence, plus `-device`-style
  quick-mode extensions.
- Optional: riscv-arch-test integration and a QEMU cross-check (the Spike
  difftest covers this area); the CI cache key currently uses the lock hash, so
  cache hits never refresh the stored cache (a run-id suffix would fix that).
