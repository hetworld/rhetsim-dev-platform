# Current plan and progress (2026-11-30)

Completed: P0 (XThead/Smepmp/C908 full profile, FP/bitmanip JIT lowering),
P1 (JIT/interpreter difftest, riscv-tests compliance 171/171 under both
engines, boot matrix + CI, Spike instruction-level difftest 167/171 with four
documented skips), and M4 custom CPU profile finalization: `rhetsim-rv64imac`
stays the stable Linux default, `rhetsim-rv64-advanced` carries every
implemented standard extension (growing with new ones), and the transitional
`rhetsim-rv64ima` became a test-only fixture. The advanced reference platform
is used by the ISA/JIT/Spike tests and the five-profile boot matrix.

P2 dev-platform platform integration is also complete: an instance selects
`[platform] profile = custom | advanced | u74 | c908 | c908-full` in
`instance.toml`; `build` materializes the profile manifest/DTB into `bin/` and
`start` uses them by default (`RHETSIM_MANIFEST`/`RHETSIM_DTB` still override).
`boot-matrix` resolves every profile through the same helpers, and SDK packaging
follows the selected profile. Verified with instance-selected u74 and c908-full
boots plus the full five-profile boot matrix.

State when this note was written: rhetsim local `dev` = `619c40f` (M4, the
advanced profile); dev-platform `main` pins `619c40f` and keeps
`./run.sh test difftest`, its CI step and the `device-tree-compiler`
dependency. `cargo fmt/clippy/test --workspace`, the 171-test ISA run, the
Spike difftest (167/171, four documented skips) and the five-profile boot
matrix pass.

Next work:

- **M5**: split simulator platform sources into SoC / Board / Machine layers
  (chip units, buses, interrupt controllers and address map; board devices and
  DTS; machine composition), with declarative manifests.
- **P3 performance**: the JIT is ~3.5x slower than the interpreter on the Linux
  boot (~26-27 s vs ~7.6 s no-JIT). Candidates: fall-through inlining, tiered
  compilation, direct-mapped translation-block cache, WFI idle fast-forward.
  Measure with `./run.sh bench --runs N` and watch the JIT stats.
- Optional: riscv-arch-test integration and a QEMU cross-check (the Spike
  difftest covers this area); the CI cache key currently uses the lock hash, so
  cache hits never refresh the stored cache (a run-id suffix would fix that).
