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

P2 dev-platform platform integration is also complete: an instance selects
`[platform] profile = custom | advanced | u74 | c908 | c908-full` in
`instance.toml`; `build` materializes the profile manifest/DTB into `bin/` and
`start` uses them by default (`RHETSIM_MANIFEST`/`RHETSIM_DTB` still override).
`boot-matrix` resolves every profile through the same helpers, and SDK packaging
follows the selected profile. Verified with instance-selected u74 and c908-full
boots plus the full five-profile boot matrix.

State when this note was written: rhetsim local `dev` = `43c3b6c` (M5 topology
layers, quick CLI/DTB generation, tiered JIT); dev-platform `main` pins
`43c3b6c` and keeps `./run.sh test difftest`, its CI step and the
`device-tree-compiler` dependency. `cargo fmt/clippy/test --workspace`, layered
boots for `riscv-virt`/`advanced`/`k230`/`visionfive2`, quick-mode generated-DTB
boots, an external DTB with `-append`, and the five-profile boot matrix pass.
The tiered JIT benchmarks at 3.1 s median vs 6.7 s no-JIT. The boot-matrix shell
check now anchors its markers because the echoed command line used to match an
unanchored grep. The 171-test ISA run and the Spike difftest (167/171, four
documented skips) pass.

Next work:

- **P3 performance**: tiering landed (24.2 s → 3.1 s). Remaining JIT time is
  per-block dispatch/state copies and memory helpers; compilation is ~0.5 s.
  Next: longer TBs + direct chaining, register residency, an inline softmmu
  fast path, WFI idle fast-forward and page-level invalidation. Measure with
  `./run.sh bench --runs N` and `RHETSIM_JIT_HOT`.
- Optional: embedded DTB source (`FW_FDT_PATH`/kernel built-in DTB) with the
  planned embedded > external > generated precedence, plus `-device`-style
  quick-mode extensions.
- Optional: riscv-arch-test integration and a QEMU cross-check (the Spike
  difftest covers this area); the CI cache key currently uses the lock hash, so
  cache hits never refresh the stored cache (a run-id suffix would fix that).
