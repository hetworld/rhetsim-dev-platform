# Roadmap

<!-- status:begin: generated from docs/status.json; run ./run.sh status render -->
> Current focus: A5 is closed by the a5-closeout gate; A6
> (validation/observability gates) is next. Components can declare composite
> child domains, boundary-owned DMA ports and typed boot sequences; DC-2/EM-2
> are structural reference manifests.
>
> Platform release `v0.3.1`; pinned simulator `de358c8f7982`; status updated
> 2026-12-10.

| Phase | Status | Goal |
|---|---|---|
| A0 | Done | 架构：契约与基线（8 条初心、覆盖矩阵、Domain/ExecutionScope/Boundary v1、双层 manifest） |
| A1 | Done | 架构：组件对象模型 + 自注册 + scoped registry + manifest 展开 |
| A2 | Done | 架构：Domain/ExecutionScope/Boundary v1 运行时（DC-1/EM-1 验收通过；产品生命周期/FLR/DmaPort/Composite 转后续） |
| A3 | Done | 架构：CK/Component API + conformance（A3 收口：类型化配置/schema、RegisterBank、资源句柄、UART/PLIC/NPU 迁移、模板与外部 trial） |
| A4 | Done | 架构：ModelDesc / 功能-性能模型族（A4 收口：统一 fidelity、per-fidelity 工厂、TimingCoordinator、metrics 契约与跨模型校验；NPU/GPGPU/DRAM 记账式，K230 perf 延迟完成） |
| A5 | Done | 架构：Fabric/Translation/IRQ/Power/安全等横切能力（A5 收口：boundary kinds/capabilities + schema/validator、DmaPort、PCIe FLR、Composite 展开、可执行 BootSequencer、DC-2/EM-2 参考拓扑；SMMU/ITS/vGIC/NoC/MPU/TrustZone 为声明/test double） |
| A6 | Planned | 架构：验证/可观测/证据门禁 |
| A7 | Planned | 架构：动态插件 ABI、IP 分发、外部模拟器 Domain |
| P0 | Done | Repository skeleton, instance model, scripts, Claude assets, reuse-existing boot path |
| P1 | Done | Fetch + version lock + optional toolchain/rootfs tooling |
| P2 | Done | Reproducible simulator/OpenSBI/Linux build + prebuilt rootfs |
| P3 | In progress | SDK release assets done; software-platform local loop done; published consumer CI pending |
| P4 | In progress | OCI/devcontainer image and smoke gate done; release automation and sandboxed/parallel runs pending |
| P5 | Done | Simulator CPU profiles M1–M4 + SoC / Board / Machine topology M5 |
| P6 | Done | QEMU-style quick CLI + generated device trees |
| P7 | In progress | JIT/SMP performance: tiering, fast TLB, WFI, TB cache merge, MTTCG and 4/8-hart support done; page-level invalidation attempted (not merged) |
| P8 | Done | x86 KVM backend and heterogeneous RISC-V PCIe SoC (M5-A–E2); `x86-kvm-dpu` full-system instance |
<!-- status:end -->

## P0 — skeleton (done)

- Final directory layout: `env/`, `scripts/`, `tools/`, `repos/`, `workspace/`,
  `sdk/`, `docs/`.
- `./run.sh` project command entry (`fetch/create/build/start/sdk/test/...`) with
  thin `make` aliases.
- Instance definition + materialization + per-instance run lock and run IDs.
- Bootstrap via an existing `rhet/` tree (`./run.sh build <instance> --reuse-existing`).
- Project skills, memory base and commit rules committed with the repository.
- Verified: Linux boot to `RHETSIM_INIT_OK`, per-instance lock, SDK package +
  consumer compile, SDK boot, shared artifact links, a prebuilt rootfs resource from
  `rhetsim-initramfs`, and an external-initrd boot with a kernel that has no embedded
  initramfs (no-initrd control panics with "unable to mount root fs").

## P1 — sources and lock

- [x] Lock file (`env/versions.toml`) with `./run.sh pin` and `./run.sh verify-lock`;
  builds never rewrite the lock.
- [x] Optional toolchain rebuild moved to `tools/toolchain/`; the static-only
  sysroot and relocatable `musl-gcc` are verified (example compile, relocated
  sysroot/SDK compile, SDK boot).
- [x] Validate `fetch-sources.sh` + `verify-lock` end to end for the 4 pinned git
  components.
- [x] Default platform has no manual out-of-repo build state; toolchain and rootfs
  rebuilds are documented optional tools.

## P2 — default build

- Default build: simulator + OpenSBI + Linux + prebuilt rootfs resource.
- Keep each build stage reproducible and cached by content hash.
- [x] Simulator development uses `workspace/instances/<name>/src/rhetsim`; `build-all`
  prefers it and `./run.sh test sim` runs the workspace tests.
- [x] Add global/instance component patches; applied in a temporary worktree and
  included in the component build ID.
- [x] Verified 2026-11-27: `fetch` + `verify-lock` (4 components) → lean `build-all`
  (sim + OpenSBI + Linux + prebuilt rootfs) → instance boot and SDK boot both reach
  `RHETSIM_INIT_OK`.

## P3 — SDK and consumer

- [x] Publish the rhetsim-cli binary asset (`hetworld/rhetsim` release) and the
      SDK env asset (env definitions + build recipes + per-instance resource
      references) from `./run.sh test sdk-release`.
- [x] Assemble the SDK development environment in
      `rhetsim-software-dev-platform` (downloaded simulator, env-built
      toolchain/sysroot, hello scenario) and package the first scenario SDK;
      the local loop verifies the extracted bundle end to end.
- [ ] Add consumer-side CI that downloads a released asset from GitHub, builds
      the example and boots it (local-loop covers the asset tarball today).

## P4 — release and isolation

- Automate release packaging/publishing with a build runner.
- [x] Provide an OCI/devcontainer image (also solves the simulator's glibc host
  issue). `containers/Containerfile` pins Ubuntu 22.04 + Rust 1.100.1 and
  installs libslirp, dtc, the RISC-V cross toolchain, tmux and the Spike build
  deps; it also builds the soft-float musl toolchain into the image and sets
  `NPU_CC`, so the default build includes the NPU initramfs overlay.
  `.devcontainer/` mounts the checkout; `./run.sh container build|run`
  and `./run.sh test container` drive it. CI builds and smoke-tests the image
  and publishes `ghcr.io/hetworld/rhetsim-dev-platform:latest`/`:sha-<short>`
  on `main`; `boot-matrix` and `mttcg` run in the image instead of installing
  host packages per run. The development host itself has no Docker/Podman, so
  local image builds remain unavailable.
- Add per-instance port allocation, cgroup limits and an optional
  bubblewrap/container sandbox backend. (Two-console tmux sessions are already
  implemented for `x86-kvm` instances.)

## P5 — simulator CPU profiles and topology (M1–M5)

- [x] **M1** — CPU profile infrastructure and custom `rhetsim-rv64imac`:
  `RiscvCpuType`/`CpuProfile` with declared vs implemented extensions, `misa`
  derivation, compressed-instruction gating, and DTS/kernel alignment.
- [x] **M2** — SiFive U74 alignment: F/D, Zba/Zbb, Sscofpmf, DTS/kernel config and
  boot tests.
- [x] **M3** — T-Head C908 alignment: F/D, B, CMO/Svinval/Svnapot/Svpbmt, SSTC,
  Sscofpmf, Smepmp, XThead, and optional V; DTS/kernel config and boot tests. The
  base profile and the full profile (Smepmp + XThead) both boot Linux.
- [x] Boot regression matrix for `custom`, U74, C908 base and C908 full with
  golden signatures, interrupt-count checks and an interactive-shell probe
  (`./run.sh test boot-matrix`), plus nightly CI with artifact upload.
- [x] Randomised JIT/interpreter difftest plus a Svnapot page test
  (`components/cpu/rhetsim-cpu-riscv/tests/jit_difftest.rs`).
- [x] riscv-tests compliance run under both engines (`./run.sh test isa`);
  171 p-tests cover integer, M, A, F/D, bitmanip, Svnapot, S- and M-mode CSRs.
  Remaining IEEE FP flag/canonical-NaN gaps are tracked as a known-failure list.
- [x] IEEE FP compliance: exception flags (NV/DZ/OF/UF/NX), canonical NaN
  output, NaN boxing, `fcsr` rounding modes and the integer conversions are
  modelled in the interpreter and JIT; all 171 riscv-tests pass in both
  engines. (RMM ties and non-RNE int->FP rounding remain approximated.)
- [x] Spike instruction-level difftest (`./run.sh test difftest`): the
  interpreter replays every riscv-tests p-test and compares PC, privilege,
  raw instruction, integer/FP register writes and FP-CSR writes against
  Spike's commit log. 167/171 match; four implementation-defined differences
  are documented skips.
- [ ] riscv-arch-test integration and a QEMU cross-check.
- [x] **M4** — finalize the custom simulator CPU profile after U74/C908 work:
  `rhetsim-rv64imac` remains the stable Linux default and the new
  `rhetsim-rv64-advanced` declares every implemented standard extension
  (including F/D) and is the home for future standard extensions. The
  transitional `rhetsim-rv64ima` is now a test-only fixture. The
  `riscv-virt-advanced` reference platform is wired into the ISA/JIT/Spike
  tests, the boot matrix and dev-platform profile selection; README and
  build docs document the profile set.
- [x] **M5** — SoC / Board / Machine topology (last task):
  - Split simulator platform sources into three declarative layers:
    - **SoC** — chip-level units, buses, interrupt controllers, address map and CPU
      profile(s).
    - **Board** — DRAM/flash, external devices, clocks/resets, board DTS.
    - **Machine** — board selection plus firmware, kernel, initrd, DTB and bootargs.
  - Resolve/merge the layers into the single existing flat `Manifest` at load time;
    do not add three runtime topology object types.
  - Keep current flat manifests working as a compatibility path.
  - Validate duplicate unit IDs, address overlaps, dangling bus/IRQ references, and
    SoC CPU profile vs DTS/kernel ISA consistency.
  - Pilot on the existing `riscv-virt` platform, then add K230 (C908) and VisionFive 2
    (U74) compositions.

  Implemented on rhetsim `dev` (`77501d4`): the layered loader merges SoC and
  board units/buses into the flat `Manifest`, validates ids, references, memory
  overlaps, the CPU profile and the DTB `riscv,isa` string, and ships
  `riscv-virt`, `riscv-virt-advanced`, `k230` and `visionfive2` machines
  under `platforms/reference/{embedded,server}/`. Flat manifests are unchanged. Also
  fixed `riscv-virt-advanced.toml` to boot its own DTB. Verified with layered
  boots to `RHETSIM_INIT_OK` for all four compositions and the five-profile
  boot matrix; dev-platform pins `77501d4`.

M5 is intentionally last: it depends on stable CPU profiles, ISA coverage and
device models from M1–M4.

## P6 — quick CLI and generated device trees (done)

- [x] QEMU-style quick mode in `rhetsim-cli`: `-machine`
  (`virt`, `advanced`, `k230`, `visionfive2`), `-cpu`, `-m`, `-smp`,
  `-bios/-kernel/-initrd/-dtb/-append/-nographic`. The flat manifest is built
  from presets and a matching DTB is generated.
- [x] New `rhetsim-fdt` crate (lossless FDT tree, DTS printer, `/chosen`
  patcher) and `DtbBuilder` in `rhetsim-dtb`.
- [x] External-DTB validation (CPU count, memory size, initrd properties) and
  `-append` patching.
- [x] Migration path: `--print-manifest`, `--print-dtb`, `--dtb-out`.
- Verified with generated-DTB boots for all four compositions, an external DTB
  with `-append`, and the five-profile flat boot matrix.

## P7 — JIT performance (in progress)

- [x] Compile-time counters and a two-level TB cache (`4686a8d`).
- [x] Block tiering via `RHETSIM_JIT_HOT` (default 64): compile-on-first
  24.2 s → 3.1 s; the interpreter is 6.7 s. Five-profile matrix, JIT difftest,
  ISA and Spike pass (`43c3b6c`).
- [x] Fast TLB: 256 → 1024 entries with the mask derived from the size
  (`4fc489d`). slow loads -68%, slow stores -18%, boot wall unchanged
  (~3.1 s); verified with workspace tests, ISA 171/171 and the boot matrix.
- [x] WFI idle fast-forward (`b7c8b48`): parked harts skip the guest idle
  loop. Batch runs advance virtual time to the next enabled CLINT/Sstc
  deadline; interactive runs pace 10 ms slices with host sleeps. Bench
  3.55 s → 3.09 s, JIT execs 8.71M → 6.91M, interactive idle host CPU
  ~100% → ~19% of a core. Also fixed the Sstc idle hang (immediate IRQ poll
  after interrupt-enable CSR writes, exec stops at the WFI boundary).
- [x] Guest compute benchmarks (`./run.sh bench --compute`): BusyBox awk
  integer loop; JIT 1.25 s vs interpreter 7.6 s median (10k iterations,
  3 runs). `bench --intbench --harts N` adds a freestanding
  Dhrystone/CoreMark-style integer workload with checksum validation and
  per-hart pinning.
- [x] TB cache map merge (`61b29d0`): cold counters and compiled blocks share
  one FxHash map, so a fast-cache miss does one lookup instead of two.
  Same-window boot A/B 3.19 s → 3.01 s (-5.6%), compile 630-640 ms →
  600-620 ms; compute unchanged. A register-file-pointer experiment was
  neutral and was not kept.
- [x] Opt-in MTTCG (`3880516`, `e5eeb29`, `6c87b3d`, local dev): free-running
  hart threads on a work-driven clock, WakeHub WFI parking, CLINT/PLIC/UART/
  stdin wake hooks, and a shared AtomicMonitor for AMO/LR/SC. Fast mode keeps
  the direct-DRAM fast TLB and adds raw DRAM + host atomics; safe mode uses the
  locked bus. The `mttcg-8hart` branch adds the DTB CPU-count guard, 4-hart
  atomics and the **divided virtual clock** (`--mttcg-clock div`, default),
  which keeps the guest timer rate from scaling with N. Measured: 2-hart boot
  2920 ms ST -> 2122 ms MTTCG; two 50k awk loops 7536 ms ST -> 3519 ms MTTCG
  (1.29x a single loop); intbench 1/2/4/8 harts 319/441/583/989 ms
  (`scale_vs_1` 1.00/1.45/2.19/2.58; 4-hart also 2.59 in a 5-run table).
  4-hart ST/fast 5/5 and safe 2/2, 8-hart ST/fast 3/3; the five-profile MTTCG
  matrix, cross-hart atomics tests (2/4 harts, JIT/interpreter, safe/raw) and
  all default gates pass. Details in `docs/memory/mttcg.md`. The opt-in
  `mttcg.yml` CI job (dispatch/nightly) runs the workspace tests, the
  five-profile MTTCG matrix, a 4-hart quick-boot gate and report-only benches;
  the slice sweep kept the 1024 default.
- [ ] Page-level TB invalidation was attempted (`jit-page-invalidation`
  `d7edaa0`, not merged): ~1.2% boot win and -7.8% compiles, but code-VA
  remaps without a store are not covered and the correctness guard costs
  ~17% boot. Register residency and native AMO lowering also regressed.
  4/8-hart support and the integer benchmark are done; the remaining scaling
  candidates are PLIC context poll coalescing and AtomicMonitor sharding.
- Measured and not merged: long TB/chaining (~4% at chain=16, hangs at
  chain>=64), global/dual-module `opt_level=speed` (FP-flag and compile-time
  regressions), hot-block tier-up (no code-quality win). See
  `docs/memory/jit-perf-tuning.md`.

## P8 — x86 KVM and heterogeneous PCIe SoC (done)

The M5-A–E2 labels below belong to the heterogeneous-SoC task series and are
separate from the M5 SoC/Board/Machine topology milestone in P5.

- [x] x86 KVM backend: Linux bzImage boot, minimal ACPI, PCIe root complex with
  ECAM/MCFG, modern virtio-pci (blk/net/console/rng), MSI-X with INTx fallback,
  raw/qcow2 disks with COW overlays, null/loopback/socket/TAP net backends,
  ACPI reset/reboot and 1–64 vCPUs. Verified by `./run.sh test x86`.
- [x] Heterogeneous PCIe endpoint (`1af4:5256`) with a 4-hart RISC-V SoC, DMA
  engine and whitelist, PLIC job queues, request/completion rings and a
  guest-driver UAPI.
- [x] **M5-A/B** — bare-metal job dataplane, then inner OpenSBI/Linux boot in
  the endpoint SoC.
- [x] **M5-C/D** — endpoint virtio-blk function (`1af4:1042`) and an inner Linux
  dataplane service that executes the block I/O.
- [x] **M5-E1** — virtio-iommu PCI function, ACPI VIOT, `VIRTIO_F_ACCESS_PLATFORM`
  and IOVA translation for endpoint queues/descriptors.
- [x] **M5-E2** — host Linux vDPA: unbind virtio-pci, bind `vp_vdpa`, create the
  vDPA device and consume it through `virtio_vdpa` + `virtio_blk` (`/dev/vdb`).
- [x] Inner UART keyboard input via a host FIFO, so the inner Linux console is
  interactive next to the outer console.
- [x] `x86-kvm-dpu` instance: one build serves `virtio`, `inner`, `vdpa` and
  `shell` scenarios; `start` opens a tmux split with the outer x86 console and
  the inner RISC-V UART, and `test hetero-soc` runs the full-system gates.
- [x] CI: install `libslirp-dev`/glib/`pkg-config` for the user-net backend and
  tolerate libslirp Ethernet padding in the ICMP regression.

Details: `docs/memory/hetero-riscv-soc.md`,
`docs/memory/hetero-soc-instance.md` and `docs/memory/plans/m5e-vdpa-iommu.md`.
