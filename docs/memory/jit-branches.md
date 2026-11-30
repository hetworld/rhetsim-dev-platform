---
name: jit-branches
description: "Unmerged Rhetsim JIT/MTTCG experiment branches: page-level live, old chaining/opt/tier-up refs lost"
metadata:
  node_type: memory
  type: project
  originSessionId: ab60845d-0dc6-4146-b270-a084f5e16263
  modified: 2026-11-30T14:30:00+08:00
---

# Rhetsim experiment branches

Inventory taken 2026-11-30 after the MTTCG push and updated after the 4/8-hart
work. Local `dev` is `03dd65c` (three commits ahead of `origin/dev`: the
DTB CPU-count guard + divided clock, 4-hart atomics and quick-mode docs;
push pending). The dev-platform pin is `03dd65c` and its `main` is three
commits ahead of `origin/main` (kernel variant/test, benchmark/intbench,
CI/docs); push is pending user approval.

## Unmerged and still present

| Branch | Commit | Ahead of `dev` | Experiment | Result / decision |
|---|---|---|---|---|
| `jit-page-invalidation` | `d7edaa0` | 1 commit | Page-level FENCE.I invalidation: TBs record their guest physical pages; a per-engine code/dirty page bitmap routes stores to code pages through the slow path and FENCE.I invalidates only blocks on dirty pages (MTTCG keeps full invalidation). | Same-window boot 2876 → 2842 ms (~1.2%), compiles 6221 → 5733 (-7.8%), compile time 598 → 559 ms, fast-cache misses -13%, slow stores +21%; compute within noise. A code-VA remap without a store to the new page is not covered; a guard that full-flushes after SFENCE.VMA/satp costs +17% boot (compiles 9156). **Not merged**; kept for reference. |

Inspect without disturbing `dev`:

```bash
cd workspace/instances/riscv-virt-2hart/src/rhetsim
git log dev..jit-page-invalidation
git diff dev...jit-page-invalidation
# to try it: git switch jit-page-invalidation; ...; git switch dev
```

The branch is local only (not pushed). Do not merge it without deciding to
accept the remap-without-store boundary.

## Unmerged in the past, refs no longer present

These were local-only experiment branches before the physical-host switch; the
current repository has no such refs and the commit objects are gone
(`git cat-file` fails). The measurements and decisions are preserved in
[[jit-perf-tuning]]; do not try to reconstruct the branches from the hashes.

| Branch (gone) | Commit (gone) | Idea | Result |
|---|---|---|---|
| `jit-chaining` | `53f672d` | long TBs + direct chaining | ~4% at chain=16; chain>=64 hangs early Linux boot deterministically, not root-caused |
| `jit-opt-level` | `6e281d7` | global `opt_level=speed` | broke FP flags (JIT `fcsr` 0 vs interpreter 25) |
| `jit-opt-split` | `55ab0f8` | FP blocks `none`, integer blocks `speed` | FP-safe but compile +40% and wall +12% |
| `jit-tier-up` | `617c837` | compile `none` first, recompile hot integer blocks at `speed` | no measurable speedup (133 promotions at 10k: 3.12 vs 3.08 s); default disabled |

Also tried and reverted without a branch ref (details in [[jit-perf-tuning]]):

- conditional-branch fall-through inlining: early Linux boot hang, reverted,
  not root-caused;
- register-file-pointer state copy removal: neutral;
- register residency, two forms (deferred stores + flush; load-only
  forwarding): both slower on boot and compute;
- native AMO lowering, two forms (host `atomic_rmw`; plain load/compute/store
  with a helper): both slower than the interpreter AMO exit;
- softmmu slow-path inlining: rejected (only ~117k helper accesses per boot).

## Merged task branches (kept, not action items)

Rhetsim branches whose commits are in `dev` and are intentionally kept:
`ci-pr-dev`, `cpu-c908`, `cpu-c908-full`, `cpu-u74-fd`, `fp-compliance`,
`isa-compliance`, `jit-difftest`, `jit-fp-bitmanip`, `jit-tb-cache`,
`jit-wfi-idle`, `main` (stable line), `mttcg-8hart`, `mttcg-fast`, `mttcg-m1`,
`sim-parity`, `spike-difftest`.

Dev-platform: `bootstrap-p0`, `external-initrd`, `instance-patches`,
`lean-platform`, `pin-sim-parity`, `sim-bench`, `sim-dev-loop` are all merged
into local `main`; there is no unmerged dev-platform branch.

## Rules

- Task branches are kept after merging; they are not deleted unless asked.
- Local experiment branches are not pushed unless asked; `dev`/`main` are
  pushed in batches.
- The page-level branch is the only live unmerged experiment; re-measure with
  `./run.sh bench --runs 5` and `--compute/--compute-smp` before any decision
  to merge it.

**Why:** the branch/commit references in the older perf notes can be mistaken
for live refs; most are gone after the host switch, and the page-level branch
is easy to miss because it is local-only.
**How to apply:** check this file before trying to resume a JIT experiment;
use [[jit-perf-tuning]] for the measurements and [[current-plan]] for the
next-work list.
