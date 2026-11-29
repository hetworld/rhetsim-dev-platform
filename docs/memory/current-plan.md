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

P2 dev-platform platform integration is also complete: an instance selects
`[platform] profile = custom | advanced | u74 | c908 | c908-full` in
`instance.toml`; `build` materializes the profile manifest/DTB into `bin/` and
`start` uses them by default (`RHETSIM_MANIFEST`/`RHETSIM_DTB` still override).
`boot-matrix` resolves every profile through the same helpers, and SDK packaging
follows the selected profile. Verified with instance-selected u74 and c908-full
boots plus the full five-profile boot matrix.

State when this note was written: rhetsim local `dev` = `4fc489d` (M5 topology
layers, quick CLI/DTB generation, tiered JIT, fast TLB), pushed to
`origin/dev`; dev-platform `main` = `5d3fd67` pins `4fc489d` and keeps
`./run.sh test difftest`, its CI step and the `device-tree-compiler`
dependency. `repos/` was fetched and `./run.sh verify-lock` passes.
`cargo fmt/clippy/test --workspace`, layered boots for
`riscv-virt`/`advanced`/`k230`/`visionfive2`, quick-mode generated-DTB boots,
an external DTB with `-append`, and the five-profile boot matrix pass. The
tiered JIT with the fast TLB benchmarks at ~3.1-3.2 s median vs 6.7 s no-JIT.
The boot-matrix shell check anchors its markers because the echoed command line
used to match an unanchored grep. The 171-test ISA run and the Spike difftest
(167/171, four documented skips) pass.

Next work:

- **P7 performance**: tiering and the fast TLB landed (24.2 s → ~3.1 s; slow
  loads -68%). The remaining measured cost is per-block dispatch/state copies
  and helper calls. Next is WFI idle fast-forward: interactive and quick-mode
  runs currently spin a host core while the guest idles. After that, build a
  compute-bound benchmark (Dhrystone/CoreMark) before any further codegen
  tuning; register residency, AMO/softmmu inlining, page-level invalidation and
  MTTCG are the larger open items. Long TB/chaining is blocked on the chain>=64 hang and had
  only ~4% upside at chain=16. Measure with `./run.sh bench --runs N` and
  `RHETSIM_JIT_HOT`.
- **P3 SDK/release** is the next product milestone: first SDK bundle with
  sysroot and kernel config/headers, the `sdk/examples/hello` consumer, and
  release automation (P4).
- Optional: embedded DTB source (`FW_FDT_PATH`/kernel built-in DTB) with the
  planned embedded > external > generated precedence, plus `-device`-style
  quick-mode extensions.
- Optional: riscv-arch-test integration and a QEMU cross-check (the Spike
  difftest covers this area); the CI cache key currently uses the lock hash, so
  cache hits never refresh the stored cache (a run-id suffix would fix that).
