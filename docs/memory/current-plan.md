# Current plan and progress

<!-- status:begin: generated from docs/status.json; run ./run.sh status render -->
> **Status snapshot (generated).** Platform release `v0.3.1` · simulator
> pinned `78655f98f7a7` · updated 2026-12-10. Current focus: A5 cross-cutting
> capabilities closed; A6 next.
>
> Source of truth: `docs/status.json`; rendered by `./run.sh status render`
> into `README.md` and `docs/roadmap.md`.
<!-- status:end -->

> This file is the execution queue; the detailed backlog lives in
> [[simulator-platform-roadmap]].

> **2026-12-07 方向调整：** 从"增加设备"转向"搭建架构"。设备模型冻结为
> 迁移/conformance 参考组件。执行计划见 `docs/architecture-work-plan.md`。

> **2026-12-09 A2 收口：** A0–A2 已完成（A2 为 v1 验收）。DC-1 与 EM-1
> 已用 v2 域 manifest 表达并启动；`./run.sh test a2-closeout` 是门禁，本轮
> digest `fnv1a64:c6a8de0dad7479a1`（rhetsim `645497d` / platform
> `06275f5`）。A2 遗留（产品实例生命周期、PcieFunction 数据面/FLR、DmaPort、
> 真实 Composite）不阻塞后续，详见 [[a2-closeout]]。

> **2026-12-09 A3 收口：** A3 Component API 完成（v1）。类型化配置
> derive/schema、RegisterBank/regs!、IrqOutput/DmaClient/Clock/Trace、
> UART/PLIC/NPU 迁移、`rhetsim-component-test` conformance harness、
> 独立模板 `templates/component-timer` 和依赖规则都已落地；
> `./run.sh test a3-closeout` 本轮 digest `fnv1a64:1a24a37070e05ec9`
> （rhetsim `f34477c` / platform `49f38b1`）。平台 pin 指向本地 `dev`
> （未推送）。A4/A5 是下一步；A3 限制见 [[a3-closeout]]。

> **2026-12-10 A4 收口：** A4 ModelDesc/功能-性能模型族完成（v1）。
> ModelDesc/guarantees/metrics、per-fidelity 工厂、统一 fidelity（别名保留
> 并告警）、TimingCoordinator 驱动的 K230 perf、统一 metrics 与跨模型
> conformance 都已落地；KPU/AI2D/GPGPU 成为模型族，NPU/GPGPU/DRAM 记账式
> 暴露延迟。`./run.sh test a4-closeout` 本轮 digest
> `fnv1a64:8e4e865fe0f50d46`（rhetsim `431857d` / platform `14e69f2`）。
> 平台 pin 指向本地 `dev`（未推送）。A5/A6 是下一步；限制见
> [[a4-closeout]]。

> 2026-12-04 update: released `v0.2.0` — rhetsim `16e0f4a`, platform `6faaabf`.
> Validated: `riscv-virt`, `x86-kvm-dpu` (virtio/inner/vdpa), workspace tests,
> x86 smoke, boot matrix, SMP; `riscv-virt-advanced` platform and distro boot
> (`--steps 4000000000`). No SDK bundle in this release.
>
> 2026-12-06 update: SDK release chain split across two repositories.
> dev-platform publishes `rhetsim-cli-<version>-x86_64.tar.gz` (to
> `hetworld/rhetsim`) and `rhetsim-sdk-env-<version>.tar.gz` (env definitions +
> build recipes + per-instance resource references) via
> `./run.sh test sdk-release`, and tags the producing commit `v0.3.0`. SDK
> assembly moves to `rhetsim-software-dev-platform`; the old
> `package-sdk.sh`/`publish-sdk.sh`/`sdk/` tree/consumer test left this
> repository. First release: tag `v0.3.0` @ `9293fc4`, gate digest
> `fnv1a64:02a13c30f754b592`; `rhetsim-cli-0.3.0-x86_64` sha
> `098fa71a…`, `rhetsim-sdk-env-0.3.0` sha `11a25ca9…`. The software
> repository's local loop built the env from the assets, booted `hello` and
> packaged `rhetsim-riscv-virt-env0.3.0-sdk-hello-v0.0.1` (sha
> `4317dbf4…`, loop digest `fnv1a64:ab867a653f8d0922`). GitHub release
> creation remains manual (gh unauthenticated).
>
> **编号说明：** 下面这段里的 A1/A2/A4/A5 是旧
> `simulator-platform-roadmap` 的里程碑编号，不是当前架构工作计划的
> A1/A2；当前架构的 A1/A2 见上面的 2026-12-09 更新。
>
> The composable-component P0 has started: A1 (component descriptors) and A2
> (generic Realizer assembly for the flat CLI path) landed in rhetsim
> `75fa424`; IRQ/PCIe bus wiring followed in `1074e4c`, the PLIC sink and the
> reference `uart0`->`plic0` IRQ bus in `c98f904`, A4 addressable-unit bus
> injection in `e86c15f`, the GICv3 sink in `bc1cfdd`, and the PCIe root-complex
> provider in `dc6a15c`, the A5 composition/lifecycle tests in `38cc63d`, and
> B1 fidelity selection/reporting in `ac6634b` (per-unit Manifest `fidelity`,
> capability validation, explicit requested-level reporting), and B2 unified
> transaction/completion in `0845df9` (`Request`/`Completion`/`submit()` in
> `rhetsim-core`, wired through `MemTransaction`, `IrqTransaction`, DMA and
> GPGPU; sync and async paths share one completion contract), and B3
> `TimingModel`/`SyncBus` wiring in `2a9f6ea` (Unit timing views, SyncBus
> participant binding, minimum-next-event advancement, event-driven scheduler
> only when a non-Untimed participant exists; the CLI registers all units and
> attaches manifest sync buses), B1 presets/`requested`+`actual` reporting and
> fidelity-aware factories in `230888c`, and the GPGPU + DRAM vertical slice in
> `fdeed13` (`MemoryTiming` latency/bandwidth/queue-depth, `DramTransaction`,
> analytical SIMT GPGPU model; functional/balanced/accurate models produce the
> same checksum with explainable durations), and C3/E1 in `7e589dc` (MemBus
> checker with off/warn/fail modes, `--checker`; Spike baseline frozen at
> 167/171 with four documented skips and asserted by the test). **P0 feature
> work is complete**; closeout validation passed at rhetsim `7e589dc` /
> platform `458ce6f`: workspace tests, clippy/fmt, `riscv-virt` and
> `riscv-virt-advanced` boots, the four-profile boot matrix, x86 smoke
> (quick/manifest/hetero/qcow2), hetero-soc virtio/inner/vdpa, Spike 167/171
> and `verify-lock`.
>
> 2026-12-03 update: the instances were renamed to `riscv-virt` and
> `x86-kvm-dpu`. The platform roadmap is archived in
> [[simulator-platform-roadmap]].

## Current queue（architecture P1，2026-12-09）

> 当前架构队列：A4 ModelDesc/模型族 + A5 横切能力（下一步）；
> A6 在 A3 conformance 基础上前进。
> A1–A3 已完成（A2/A3 为 v1 验收），证据见 [[a2-closeout]]、[[a3-closeout]]。
> 下面的 P0 列表使用旧 roadmap 编号，保留作历史记录。

- [x] 架构 A1 组件对象模型 + 自注册 + Manifest 展开
- [x] 架构 A2 Domain/ExecutionScope/Boundary 运行时（v1 验收）
- [x] 架构 A3 CK/Component API + conformance harness（v1 验收）
- [x] 架构 A4 ModelDesc / 功能-性能模型族（v1 验收）

> 旧 roadmap P0（历史）：执行细节、依赖与验收标准见 [[p0-dev-plan]]。

- [x] A1 组件描述符 + A2 Realizer 装配（`75fa424`）
- [x] A4 通用总线注入（`e86c15f`）、A5 组合/生命周期测试（`38cc63d`）
- [x] B1 fidelity levels（`ac6634b` + `230888c`）：Manifest 逐单元选择与能力校验，
  `fast/balanced/accurate` 预设、`requested`/`actual` 报告、组件工厂可见等级；
  L5 RTL 仍待后续
- [x] B2 事务/完成接口（`0845df9`）：`Request`/`Completion`/`submit()`；
  memory/DMA/IRQ/GPGPU 共用完成语义，L0 同步快路径保留；同步/异步结果一致
- [x] B3 `TimingModel`/`SyncBus` 接线（`2a9f6ea`）：Unit `timing_model()`/
  `TIMED`；SyncBus 绑定参与者、按最小 `next_event_ns` 推进；Scheduler 仅在
  存在非 Untimed 参与者时事件驱动，否则保持量子循环
- [x] 纵切：GPGPU + DRAM（`fdeed13`）：`MemoryTiming` 延迟/带宽/队列深度、
  `DramTransaction`、GPGPU 分析式 SIMT 模型；功能/balanced/accurate 校验和
  一致，延迟分别为 14/103/110 ns（测试值）
- [x] C3 基础 checker（`7e589dc`）：未映射/越界/对齐/只读规则，
  `off|warn|fail` 模式与 `--checker` CLI；未启用时只多一次原子读
- [x] E1 difftest 基线（`7e589dc`）：Spike 167/171 + 4 个跳过原因冻结并由测试断言；
  QEMU difftest 待后续
- [x] P0 收口验证（2026-12-04）：workspace tests/clippy/fmt、riscv-virt +
  advanced 启动、四 profile boot matrix、x86 smoke、hetero-soc
  virtio/inner/vdpa、Spike 167/171、verify-lock 全部通过

## P1（active，2026-12-04）

> 规划见 [[p1-dev-plan]]；决策已确认：MMIO NPU（k230 参考板）、
> INT8 GEMM + softmax、Linux 固件、宿主 VF、virtio-net、总线级内存序、
> JSON/Markdown 证据。P1 出口：NPU 全栈 demo + DPU PF/VF demo +
> checker/benchmark + 可解释性能证据。

- [ ] E1/E2/E3 使能层：内存序、统一时间/因果、per-VF IOMMU/中断重映射
  - [x] E1 第一切片（`1277bb7`）：`MemoryModel`/`FenceKind`、`MemBus` fence、
    DMA 完成对 IRQ 可见性、store-buffer litmus；CPU 级 litmus 待后续
  - [x] E2 第一切片（`a62048d`）：统一时钟域 + 确定性 JSONL 时间线
    （`--timeline`/`--seed`、canonical/observed、digest）、SyncBus/Scheduler
    确定性顺序与单调时间、KVM/MTTCG/DPU 内外层桥接；两次启动 digest 一致
  - [x] E3 第一切片（`a98c3d2`）：core per-device IOMMU domain（权限/默认拒绝/
    FLR/域复位 + checker 违例）、MSI-X remap 表与按设备失效；virtio-iommu 改用
    统一模型，SoC MSI-X remap/FLR 落地；hetero-soc 三场景通过
- [ ] N1–N4 NPU 锚点：ABI/功能模型 → Linux 固件/KMD → UMD/runtime/GEMM → 性能模型
  - [x] N2a 平台设备（`1db94e8`）：`riscv-virt` NPU MMIO/PLIC/DT、CLI 注册、
    `RealizeCtx` MemBus 注入、Realizer GEMM 测试；启动通过
  - [x] N2b KMD/UAPI 脚手架：`software/npu/{uapi,kmd}`，host 头文件编译通过
  - [x] N2c module-enabled guest kernel + initramfs：`CONFIG_MODULES`/devtmpfs、
    `build-npu-driver.sh`、`build-npu-initramfs.sh`、`./run.sh test npu`；
    guest probe 成功，QUERY 返回 `version=00010000 caps=00004005`
  - [x] N3 UMD/runtime/算子：KMD `NPU_IOC_ALLOC`/`FREE` + DMA arena mmap；
    UMD open/alloc/submit/wait；guest GEMM/softmax 与标量 golden 一致，
    `./run.sh test npu` 覆盖
  - [x] N4 性能模型（`a928a73`）：MAC/SRAM/DMA/队列深度分析式模型、指标寄存器
    0x040–0x097、`fast/balanced/accurate` 预设；3 个 GEMM + softmax 在 L0/L2/L3
    下结果一致，延迟分解可复算；`./run.sh test npu-bench` 输出 JSON/Markdown 报告
  - [x] N1 ABI 草案 [[npu-abi]]（v0.1，待评审）
  - [x] N1 功能模型（`3b5586e`）：MMIO 寄存器/队列/描述符、INT8 GEMM、
    softmax、completion/IRQ、错误路径；GEMM/softmax golden 与队列回绕测试通过
- [ ] D1–D4 DPU PF/VF + SR-IOV：配置空间 → per-VF IOMMU → virtio-net 数据面 → benchmark
  - [x] D1 第一切片（`a6a0adf`）：PF SR-IOV Extended Capability、VF config 路由、
    VF BAR sizing、FLR（失效 E3 remap）、PF/VF mailbox；guest `sriov_numvfs=1`
    创建 VF `0000:04:00.2`（device `0x5257`）；hetero 四场景通过
  - [x] D2 第一切片（`8da9fbd`）：per-VF IOMMU domain（默认拒绝 + checker 违例）、
    VF DMA 翻译隔离、per-VF MSI-X remap；VF FLR 只清理自身 domain/remap，
    PF FLR 复位所有 VF；hetero 四场景与 NPU 门禁通过
  - [x] D3 第一切片（`f1bdd9c`）：VF 改为现代 virtio-pci 网络函数（per-VF
    VirtioPci/VirtioNet，VF config/MMIO 委托、BAR aperture 路由、FLR 复位）；
    PF vendor `0x1af4` + VF DID `0x1041` 使 in-tree virtio-pci/virtio-net 绑定；
    guest `sriov` 场景 VF driver `virtio-pci`、eth0 DHCP + ping 10.0.2.2、
    PF mailbox QUERY 返回 `num_vfs=1 enabled=1`；hetero 四场景通过
    （详见 [[d3-virtio-net]]）
  - [x] D4 第一切片（`ed2f96e`）：VF TX/RX 计数器 + `NetTiming` 分析式模型；
    loopback 驱动 split virtqueue，64/512/1514 B × 深度 1/8/32/64 × 8 batch，
    fast/balanced/accurate 计数一致、accurate ≥ balanced；VF0/VF1 隔离、
    跨 VF DMA 拒绝、VF0 FLR 清理、VF1 存活，unexplained=0；
    `./run.sh test dpu-bench` 输出 JSON/Markdown（详见 [[d4-dpu-benchmark]]）
- [x] P1 证据层（checker v1 + benchmark v0，`7ac51b5`）：DMA 8 条规则 +
  `timing_backwards` + `ViolationSummary`；`checker_v1` 18 case（MemBus/
  IOMMU/IRQ/时序/DMA，fail 模式拒绝）；`./run.sh test evidence` 统一 gate
  合并 checker + NPU N4 + DPU D4，`--with-difftest` 加 Spike 基线，
  `--full` 加 workspace tests；`p1-evidence.{json,md}` 含 commits/gates/
  assumptions/digest。`--full` 五 gate 全通过（详见 [[p1-checker-benchmark]]）
- [x] P2 P1 收口（`7ac51b5`）：`./run.sh test p1-closeout` 13 步全绿——
  verify-lock、clippy/fmt、workspace tests、riscv-virt + advanced 启动、
  boot matrix 四 profile、x86 smoke、hetero 四场景、NPU、evidence
  （checker v1 + NPU N4 + DPU D4 + Spike 167/171）。收口修复：NPU
  initramfs 标记仅在有 `/dev/npu0` 时输出、custom golden 更新；
  `p1-closeout.{json,md}` 含每步日志/状态/digest。P1 exit 达成
  （详见 [[p1-closeout]]）。收口后已完成 crate 重命名：
  `rhetsim-accel-riscv-soc` → `rhetsim-accel-dpu`（rhetsim `9971c00`），
  改名后同一矩阵在 `9971c00` / platform `9c924ee` 上复跑 13/13 通过；
  其它遗留：P1 范围外补强/P2 项。

## Snapshot (2026-12-01)

- rhetsim `dev` = `origin/dev` = `b2a1092` (M5-A `5de78da`/`ea405f8`
  merged from `hetero-m5-inner`; M5-B `7391aca` merged from `hetero-m5-os`;
  M5-C `46c14d6` merged from `hetero-m5-virtio`; M5-D `b539f67` merged
  from `hetero-m5d-inner-virtio`; M5-E1 `2f4c654` merged from
  `hetero-m5e-iommu`; M5-E2 `5780c12` merged from `hetero-m5e-vdpa`).
  Dev-platform `main` is pushed and pins `b2a1092`. The `x86-kvm`,
  `hetero-m5-os`, `hetero-m5-virtio`, `hetero-m5d-inner-virtio`,
  `hetero-m5e-iommu` and `hetero-m5e-vdpa` task branches are kept.
- `env/instances/x86-kvm-dpu/` is the full-system heterogeneous-SoC
  instance: `./run.sh create/build x86-kvm-dpu`, `start` opens a tmux
  split with the outer Linux console and the keyboard-enabled inner
  RISC-V UART, and `./run.sh test hetero-soc x86-kvm-dpu` runs the
  `virtio`, `inner` and `vdpa` scenarios. The M5-A bare-metal scenario is
  manual-only. Design archive: [[hetero-soc-instance]]; original plan:
  [[m5e-vdpa-iommu]].
- The x86 KVM line is through the heterogeneous PCIe RISC-V SoC M5-E2: the
  machine boots a 4-hart bare-metal SoC behind a PCIe root port, with the
  M1-M3 shared window/ring/MSI-X ABI unchanged plus a DMA engine, a
  64-slot IOMMU-lite whitelist, a versioned `/dev/hetero` guest driver
  package (coherent buffers, H2D/D2H jobs, batch), and four per-hart inner
  job queues with PLIC doorbells, CHECKSUM64/COPY64 and a shared DMA/job
  completion vector. `./run.sh test x86` covers quick/manifest, libslirp
  user-net, PCIe topology, INTx, reboot, multi-disk, qcow2 (incl.
  compressed), the hetero ring/driver/DMA/inner suite, two M5-B
  inner-OpenSBI/Linux boots, two M5-C endpoint virtio-blk boots and two
  M5-D inner-service virtio boots and two M5-E1 virtio-iommu boots in
  19 boots (with `--iommu`) plus two M5-E2 vDPA boots (with
  `--vdpa --m5d`) in 21 boots; the suite passes with
  `X86_SMOKE_REQUIRE_DRIVER=1`. M5-B uses a
  64 MiB inner DRAM, CLINT/UART/64-source PLIC, MTTCG, a reserved shared
  window and a `0xff000` DMA range; the OpenSBI/Linux bundle is built by
  `scripts/build-inner-os.sh`. M5-C adds a second PCIe function on the
  endpoint root port, a standard virtio-blk device (`1af4:1042`) over 16 MiB
  of endpoint SRAM, and `/dev/vdb` round-trip smoke coverage. M5-D adds the
  `0x98000000` host-memory aperture, a shared-window command channel, an
  M5-B Linux `/m5d-service`, a pre-ready host fallback, and an M5-D bundle
  built with `scripts/build-inner-os.sh --m5d`; the inner log proves service
  readiness and command processing. This is vDPA-style, not full vDPA.
  M5-E1 adds an opt-in virtio-iommu PCI function (`1af4:1057`, type 23),
  an ACPI VIOT covering buses 2-15, `VIRTIO_F_ACCESS_PLATFORM` on the
  endpoint virtio-blk function, and IOVA translation through a shared
  `IovaMap` (including M5-D descriptor translation); the endpoint lands
  in an IOMMU group and the vdb round-trip still matches. M5-E2 unbinds
  the endpoint function from virtio-pci, binds `vp-vdpa`, creates a
  vDPA device (`vdpa dev add name blk0`) and lets
  `virtio_vdpa`/`virtio_blk` recreate `/dev/vdb`; the 64 KiB readback
  still matches and the inner service still processes the commands.
- Host prerequisites added this cycle: `libslirp-dev` + `libglib2.0-dev`
  for the simulator build, gcc-12 (or `HETERO_CC`), host kernel headers for
  `hetero_pci.ko`, the RV64 cross compiler for `firmware/build.sh`, and
  `dtc` for the inner-OS DTB. The smoke is fail-fast only with
  `--require-driver`; otherwise it builds the example and skips module
  checks.
- Remote state: rhetsim `origin/dev` = `b2a1092` and local `dev` =
  `b2a1092`; dev-platform `main` `221718f` is pushed and pins `b2a1092`. rhetsim
  `main` remains the stable line and was not moved with `dev`. The M5 task
  branches stay local after their fast-forward merges.
- CI fixes on 2026-12-01: the GitHub-hosted Clippy/Build steps now install
  `libslirp-dev`/`libglib2.0-dev` (libslirp-sys panics without `slirp.pc`),
  boot-matrix/mttcg install the same packages, and the user-net IPv4 test
  parser honors the IP total length so libslirp's Ethernet minimum-frame
  padding in short ICMP replies no longer breaks the test. The Test step
  publishes failing test names and panic lines to the job summary and
  annotations.

## Follow-up plan (after hetero M5-B, historical)

> Historical (2026-12-01): kept for traceability; not the current priority.

1. **M5-E: full vDPA/IOMMU**. E1 (virtio-iommu + VIOT +
   `VIRTIO_F_ACCESS_PLATFORM` + IOVA translation) is `2f4c654`; E2
   (host Linux vDPA via `vdpa`/`vp_vdpa`/`virtio_vdpa`/`virtio_blk`) is
   `5780c12`, both merged into `dev`, pushed and pinned. Follow-ups: broader
   inner-owned virtqueues, multiple in-flight DMA/job queues, per-queue
   completion vectors and transform opcodes.
2. **x86 parallel small items**: NoCloud full cloud-init boot with the real
   Alma image and a seed disk (validates systemd/NetworkManager over
   libslirp); a libslirp `--net-forward` hostfwd flag plus a host-to-guest
   smoke check; virtio-scsi (the disk-image crate is ready); CI close-out
   (`libslirp-dev`, `libglib2.0-dev`, gcc-12, kernel headers on the runner
   and `X86_SMOKE_ENABLED=true`).
3. **SDK/release** after the M5 interface stabilizes: SDK bundle
   (sysroot, kernel config/headers), `sdk/examples/hello`, release
   manifest/checksums, then release automation.
4. virtio-9p stays deferred. CI and virtio-scsi can be inserted whenever
   convenient; they are not on the M5 critical path.

Completed: ISA/JIT baseline (XThead/Smepmp/C908 full profile, FP/bitmanip
JIT lowering), difftest baseline (JIT/interpreter difftest, riscv-tests
compliance 171/171 under both engines, boot matrix + CI, Spike
instruction-level difftest 167/171 with four documented skips),
M4 custom CPU profile finalization: `rhetsim-rv64imac`
stays the stable Linux default, `rhetsim-rv64-advanced` carries every
implemented standard extension (growing with new ones), and the transitional
`rhetsim-rv64ima` became a test-only fixture. The advanced reference platform
is used by the ISA/JIT/Spike tests and the five-profile boot matrix.

M5 SoC / Board / Machine topology is complete on rhetsim `dev` (`77501d4`):
machine files select a board, the board contains its SoC, and the loader merges
the three layers into the existing flat `Manifest` at load time. Same-id buses
merge their
initiators, participants, targets and connections. The loader validates
duplicate ids, dangling bus/IRQ references, memory-map overlaps, the SoC CPU
profile and the board DTB `riscv,isa` string (with `g`/`b` alias expansion).
Reference compositions `riscv-virt`, `riscv-virt-advanced`, `k230` (C908-full)
and `visionfive2` (U74) live under `platforms/reference/{embedded,server}/`
as machine directories; flat manifests keep working as the runtime format.
Also fixed `riscv-virt-advanced.toml` to boot its own DTB.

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
host atomics; safe mode routes everything through the locked bus. Task branch
`mttcg-8hart` adds the DTB CPU-count guard, 4-hart atomics and the **divided
virtual clock** (`--mttcg-clock div`, now the default): each worker adds
`slice_steps / active_harts`, so the guest timer rate no longer grows with N;
`aggregate` restores the old semantics. Dev-platform `main` adds the
`CONFIG_NR_CPUS=64` kernel variant, `./run.sh test smp`, the freestanding
integer benchmark (`bench --intbench --harts N`) and the 4/8-hart tests.
Measured on the 8-vCPU host: 2-hart boot 2920 ms ST -> 2122 ms MTTCG; two 50k
awk loops 7536 ms ST -> 3519 ms MTTCG (1.29x a single loop, 2.14x sequential);
intbench (200k/worker, 7 runs) job wall 361/464/638/1105 ms (`scale_vs_1`
1.00/1.56/2.26/2.61) and timed-loop window 169/180/124/162 ms. The 8-hart wall
is dominated by per-round process startup (`--iterations 1`: 194 ms at 1 hart
vs 830 ms at 8); the compute loop is near-linear. PLIC asserted caching and
AtomicMonitor sharding were measured and reverted (no gate win). 4-hart
ST/fast 5/5 and safe 2/2; 8-hart ST/fast 3/3; the five-profile MTTCG matrix
passes with `div`. Dev-platform `main` (`96ffd12`, `1ef5d92`, `999e39d`,
`59b3a98`) adds the bench/matrix flags and the pin is `03dd65c`.
job (dispatch/nightly) runs the workspace tests, the five-profile MTTCG matrix,
the 4-hart quick-boot gate and report-only benches; the slice sweep
(512/1024/2048/4096/8192) showed no robust compute gain, so the default stays
1024.

Platform integration (dev-platform) is also complete: an instance selects
`[platform] profile = custom | advanced | u74 | c908-full` in
`instance.toml`; `build` materializes the profile manifest/DTB into `bin/` and
`start` uses them by default (`RHETSIM_MANIFEST`/`RHETSIM_DTB` still override).
`boot-matrix` resolves every profile through the same helpers, and SDK packaging
follows the selected profile. Verified with instance-selected u74 and c908-full
boots plus the full five-profile boot matrix.

State when this note was written: rhetsim `dev` = `9a6aa08` (optional socket
cpu-map on top of the merged `mttcg-8hart` work: DTB CPU-count guard, divided
MTTCG clock, 4-hart atomics); dev-platform `main` carries the max-hart
(`CONFIG_NR_CPUS=64`) kernel variants, `test smp` (including `--sockets`), the
freestanding integer benchmark, `bench --intbench` and the 4/8-hart
CI/documentation changes; the pin is `9a6aa08`. `repos/` was fetched and
`./run.sh verify-lock` passes.
`cargo fmt/clippy/test --workspace`, ISA 171/171, Spike 167/171, layered boots,
quick-mode generated-DTB boots, the five-profile ST boot matrix and the
five-profile MTTCG matrix pass. The tiered JIT with the fast TLB, WFI
fast-forward and merged TB cache benchmarks at ~2.9 s ST boot; MTTCG boot is
2.12 s. Two concurrent 50k awk loops run in 3.52 s MTTCG vs 7.54 s sequential;
the integer benchmark scales 1.45x/2.19x/2.58x at 2/4/8 harts in the 7-run
table (4-hart also measured 2.59x in a 5-run table). 4-hart ST/fast 5/5 and
safe 2/2; 8-hart ST/fast 3/3. The boot-matrix shell check anchors its markers
because the echoed command line used to match an unanchored grep.

x86 KVM is now a second execution backend on rhetsim `dev` (raw disk support
`a22f5e8`, dev-platform pin `e94113b`; qcow2 COW images `f892a49`, pin
`2c75114`; virtio-console `510db69`, virtio-rng `ad9e046`, console input
`f2c2377`, MCFG/ECAM + 64-bit BARs `0cb4a19`, INTx fallback `c31911a`, guest
reboot `abe8530`, compressed qcow2 `4bbafdc`, shared disk-image crate
`f510a21`, multiple virtio-blk disks `e5ac009`, libslirp user-mode
networking `6ef0ef4`, PCIe root complex `6640ac5`, PNP0A08 + `_OSC`
`3c85488`, heterogeneous RISC-V SoC M1 `f08fcef` / M2 `aef102b` / M3
`2bef7d7`, compressed qcow2 tail fix `ea43032`):
real16/protected32/long64 flat payloads, a Linux
bzImage boot path (boot_params/E820/initrd), 16550 COM1 with IRQ4, in-kernel
PIC/IOAPIC/PIT, ACPI S5 poweroff and FADT reset, and 1-64 vCPUs with
ACPI/MADT. Quick mode reports ACPI reset separately and rebuilds the VM up to
`--max-reboots N` times (default: end the run); manifest mode still ends the
run on reset. A CF8/CFC + MCFG/ECAM PCI host bridge assigns 64-bit MMIO BARs
(above 4G through a QWordMemory `_CRS` window), now with seven PCIe root
ports at 00:04.0-00:1c.0 and virtio-pci endpoints behind them on buses 1-7
(PCIe capabilities, ECAM over 16 buses, INTx fallback through `_PRT` to GSIs
16-22 when MSI-X is disabled): virtio-blk, backed by a persistent raw image
or a qcow2 v2/v3 image (disk formats live in the transport-independent
`storage/rhetsim-disk-image` crate shared with future virtio-scsi; read-only
base plus a persisted `<image>.cow` COW overlay, `VIRTIO_BLK_F_FLUSH`;
compressed clusters are inflated on read, so distribution cloud images boot
directly; repeated `--virtio-blk`/array `virtio_blk` attaches several disks,
enabling a root disk plus a NoCloud seed): virtio-net with null/loopback/TCP-socket/TAP
RX backends plus a libslirp `user` backend (DHCP 10.0.2.15, gateway/host alias
10.0.2.2, DNS proxy 10.0.2.3, TCP NAT, 10.0.2.2 -> host loopback); single-port virtio-console (`/dev/hvc0`, TX mirrored to stdout,
host stdin delivered to RX); and virtio-rng (`/dev/urandom`). A 64 MiB ext4
rootfs built with `mke2fs -d`
and a static
BusyBox boots without an initrd via `root=/dev/vda rw rootwait
rootfstype=ext4 init=/init`, and guest writes survive reboots. The non-obvious
KVM/ACPI/virtio/qcow2 fixes and the test recipe are in [[x86-kvm]]. The x86
boot checks are scripted as `./run.sh test x86` (dev-platform `5ae20cb`,
qcow2 COW case `eeb0473`): quick plus manifest boots of a generated ext4
rootfs with virtio-blk, hvc0
stdin/stdout, virtio-rng and ACPI poweroff, a `pci=nomsi` INTx boot, an ACPI
reboot boot (`--max-reboots 1`), a multi-disk `/dev/vdb` boot, plus qcow2
conversion with base
checksum checks, a COW-overlay reopen and a compressed-cluster boot. The
`x86-smoke` workflow
(`02ed010`) schedules it on a self-hosted KVM runner (opt-in nightly via
`X86_SMOKE_ENABLED=true`, plus manual dispatch). The smoke test also boots
the libslirp `user` backend and checks udhcpc, ping 10.0.2.2 and an HTTP GET
through the 10.0.2.2 host alias (`050a23b`). A PCIe endpoint with a 4-hart
bare-metal RISC-V SoC attaches with `--riscv-soc` and is covered in quick and
manifest boots: M1 (`f08fcef`) shares a memory window and doorbell/MSI-X, M2
(`aef102b`) adds a request/completion ring and an optional guest module that
enables MSI-X, and M3 (`2bef7d7`) turns it into a `/dev/hetero` misc driver
with a submit ioctl, an mmap of the shared window and ADD/SUM operations;
see [[hetero-riscv-soc]]. Hostfwd CLI flags and a resolver override are optional
follow-ups; the next product milestone was SDK/release (virtio-9p deferred).

Next work (historical, 2026-12-01):

> The items below predate the roadmap; the current queue is at the top.

- **Performance**: tiering, the fast TLB, WFI idle fast-forward, the merged
  TB cache, MTTCG, 4/8-hart support and the Dhrystone/CoreMark-style integer
  benchmark landed. Current medians: ~2.9 s ST boot, 2.12 s MTTCG boot,
  two 50k awk loops 3.52 s MTTCG vs 7.54 s sequential, intbench job wall
  361/464/638/1105 ms (`scale_vs_1` 1.00/1.56/2.26/2.61) and timed-loop window
  169/180/124/162 ms. The 8-hart wall is dominated by per-round process
  startup; the compute loop is near-linear. PLIC asserted caching and
  AtomicMonitor sharding were measured and reverted; WakeHub lock removal was
  neutral. A persistent-worker intbench is optional for an exact compute
  number. Page-level TB invalidation remains on branch
  `jit-page-invalidation` (`d7edaa0`): ~1.2% boot win and -7.8% compiles, but
  code-VA remaps without a store are not covered and the correctness guard
  costs ~17% boot, so it was not merged. Unmerged experiment branches and
  their status are catalogued in [[jit-branches]]. Measure with
  `./run.sh bench --runs N`, `bench --compute[-smp]` and
  `bench --intbench --harts N`, and `RHETSIM_JIT_HOT`. Long TB/chaining
  remains blocked on the chain>=64 hang and had only ~4% upside at chain=16.
- **SDK/release** is the next product milestone: first SDK bundle with
  sysroot and kernel config/headers, the `sdk/examples/hello` consumer, and
  release automation.
- **CPU topology**: optional socket grouping landed on rhetsim `dev`
  (`9a6aa08`). A CPU unit may declare `socket = <id>`; `DtbBuilder` emits a
  standard `cpu-map` (`socketN/cluster0/coreN`, or `cluster0/coreN` for a single
  socket), quick mode exposes `-smp <n>,sockets=<n>`, and dev-platform
  `test smp --sockets` covers the boot path (`89b47d9`, dev-platform pin bump
  `7a2e4d2`). Verified
  in-guest: `physical_package_id` 0,0,1,1 and `core_id` 0,1,0,1 for 4 harts /
  2 sockets. Details in [[cpu-topology]]. Next: cluster grouping (the DT binding
  has no die level), guest topology assertions in `test smp`, and socket-aware
  benchmarks.
- Optional: embedded DTB source (`FW_FDT_PATH`/kernel built-in DTB) with the
  planned embedded > external > generated precedence, plus `-device`-style
  quick-mode extensions.
- Optional: riscv-arch-test integration and a QEMU cross-check (the Spike
  difftest covers this area); the CI cache key currently uses the lock hash, so
  cache hits never refresh the stored cache (a run-id suffix would fix that).

## 待办备忘（2026-11-30，历史）

> Historical: superseded by the roadmap P0 queue at the top.

状态：4/8-hart MTTCG + 整数基准、内核 `CONFIG_NR_CPUS=64`、socket cpu-map
已完成并推送（rhetsim `dev` `9a6aa08`，dev-platform `main` `7a2e4d2`，pin
`9a6aa08`）。以下按优先级排列。

### 立即（低风险）

- [x] 内核 `CONFIG_NR_CPUS` 统一为平台最大值 64（defconfig、smp-2hart、
  smp-8hart、实例 kernel.fragment）；`test smp --harts` 上限同步到 64；
  16-hart MTTCG fast 启动已验证。
- [x] rhetsim socket cpu-map（`9a6aa08`：manifest `socket`、quick mode
  `-smp N,sockets=S`）；dev-platform `test smp --sockets`（`89b47d9`）；
  pin `7a2e4d2`；已 push。
- [ ] 本次 lock pin 变更会让 CI 缓存失效、首次全量重建；留意构建时长与失败。
- [ ] 在 GitHub Actions 手动 dispatch `mttcg`（或等 nightly 04:47），确认
  workspace tests（含 4-hart atomics）、4-hart quick-boot gate
  （ST/fast/safe + DTB guard）、五 profile MTTCG matrix 和 report-only
  intbench 全绿。当前环境没有 `gh`，用 Actions UI；失败按 job 日志修。
- [ ] 确认 push 触发的 boot-matrix（ST）仍是绿的。

### SDK/release（下一产品里程碑，历史）

> 已被 2026-12-06 的两仓发布链取代：dev-platform 只发布 rhetsim-cli 与 env
> 资产（`./run.sh test sdk-release`）；SDK 组装、场景开发与发布迁到
> `rhetsim-software-dev-platform`。以下清单保留为历史。

- [ ] 盘点并跑通：`scripts/package-sdk.sh`、`sdk/layout.md`、
  `env/sdk.toml`、`sdk/examples/hello`、`scripts/tests/consumer-ci.sh`、
  `.github/workflows/release.yml`。
- [ ] 修复 `tools/toolchain/build-toolchain.sh` 的 specs 路径 bug（它读
  `$ENV_DIR/configs/musl/musl-gcc.specs.in`，模板实际在
  `tools/toolchain/configs/musl/musl-gcc.specs.in`），验证 musl sysroot
  可重建；决定 SDK 是否强制包含工具链（CI 目前没有 sysroot）。
- [ ] 补齐 SDK bundle：simulator、`fw_jump.bin`、`Image`、manifest/DTB、
  initramfs、SDK 脚本；若 consumer 需要，加 kernel config/headers。
- [ ] 验收：`package-sdk` 产出 manifest/checksums；`sdk/scripts/run.sh`
  能启动；`consumer-ci` 能编译 hello；版本号/发布说明/文档更新。
- [ ] release 自动化：打包、校验和、可复现；保持 2-hart 实例为默认。
  8-hart SDK 打包暂不做。

### 8-hart 扩展性（已测，2026-11-30；结论：不需要热路径改动）

- [x] 空闲主机 7-run 复测：intbench job wall 361/464/638/1105 ms
  （`scale_vs_1` 1.00/1.56/2.26/2.61），timed-loop window
  169/180/124/162 ms。
- 关键发现：8-hart 的 ~1.1 s wall 中大部分是每轮 8 个 guest 进程的
  exec/mmap/fault（`--iterations 1`：1 hart 194 ms vs 8 hart 830 ms）；
  计算循环接近线性。主机纯 C 8 线程扩展正常（44 ms vs 38 ms），
  不是 host 容量问题。

| 实验 | 4-hart | 8-hart | 决定 |
|---|---:|---:|---|
| PLIC asserted 原子缓存 | -4% | -3% | 回退 |
| AtomicMonitor 地址分片 | -12% | +7% | 回退（4-hart 门禁） |
| WakeHub `min_deadline` 去锁 | 0% | 0% | 回退 |

- [x] PLIC per-context asserted 原子缓存：已回退。
- [x] AtomicMonitor 按物理地址分片：已回退。
- [x] WakeHub `min_deadline` 去锁：已回退。
- [ ] 可选：persistent-worker intbench（跨轮复用进程），用于测精确的
  计算吞吐；当前 per-round 进程启动使 wall 不是好的 scaling 指标。
  不影响 MTTCG 正确性。

### 可选：page-level TB invalidation

- [ ] rebase `jit-page-invalidation`（`d7edaa0`，基于 `6c87b3d`）到
  `dev` `9a6aa08`（落后 4 个提交）。
- [ ] 解决 code-VA remap-without-store 缺口；评估 correctness guard 的
  ~17% 启动成本；重测 boot/compiles。
- [ ] 只有覆盖面可接受且收益稳定才合并；否则保留分支并记录。

### 可选：CPU 拓扑扩展

- [ ] cluster 分组（manifest `cluster` key → `clusterN`）；DT binding 没有
  die 层级，die 不建议建模（嵌套 cluster 内核会告警）。
- [ ] `test smp --sockets` 断言 guest `physical_package_id`/`core_id`。
- [ ] socket-aware intbench（单 socket / 跨 socket 对比）。

### 维护

- [ ] CI 缓存键只用 `env/versions.toml` 哈希，命中后不会刷新；加 run-id
  后缀或改为仅在 miss 时保存。
- [ ] 8-hart 测试内核（`CONFIG_NR_CPUS=64`）可能被 `cache-gc` 回收；
  `test smp`/`bench --intbench` 会按需重建，文档已说明。
- [ ] 可选：embedded DTB source、riscv-arch-test/QEMU 交叉验证。

> **2026-12-10 A5 收口：** A5 异构横切能力完成（v1）。boundary kinds/
> capabilities + typed schema/validator、boundary-owned DmaPort、PCIe
> function-level reset、组件声明的 Composite 展开、可执行 BootSequencer
> （typed steps、initial power、SCP-first、wait-ready、release AP），以及
> DC-2/EM-2 参考 manifest + a5-preflight 都已落地；SMMU/ITS/vGIC/MHU/
> SCMI/MCU/NoC/TrustZone 为声明/test double。`./run.sh test a5-closeout`
> 本轮 `result=passed`，digest `fnv1a64:9b290fda53f5be95`（rhetsim
> `cc62f4d` / platform `3347a99`）。A6（验证/可观测/证据门禁）是下一步。
