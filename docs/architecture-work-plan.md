# 架构工作计划（2026-12-07）

> **方向调整：从"增加设备"转向"搭建架构"。**
>
> 依据：`docs/vision.md`（8 条初心）、`docs/heterogeneous-soc-coverage.md`
> （覆盖矩阵）、`docs/domain-execution-boundary-contract.md`（核心契约）、
> `docs/ip-model.md`（组件/插件/IP 模型）、
> `docs/platform-model.md`（用户/场景/实例与控制面）、
> `docs/memory/manifest-authoring-model.md`（作者面/展开面）。
>
> A1–A4 已完成；此前的设备冻结解除，但新增设备仍以 Component API +
> ModelDesc/conformance 为入口。

## 0. 目标

把"能跑异构原型的模拟器"变成"可组合、可验证、可贡献的异构 SoC 平台"：

- 组件积木化、可插拔、统一 Component API；组件即插件即 IP
  （`docs/ip-model.md`）；
- Domain/ExecutionScope/Boundary 契约落地；
- 功能/性能模型无缝切换；
- 验证/证据、可观测/调试、贡献者优先成为默认能力。

## 1. 阶段总览

| 阶段 | 主题 | 规模 | 状态 |
|---|---|---|---|
| **A0** | 契约与基线 | S | 已完成 |
| **A1** | 组件对象模型 + 自注册 + Manifest 展开 | L | 已完成 |
| **A2** | Domain / ExecutionScope / Boundary 运行时 | L | 已完成（v1 验收；遗留转后续） |
| **A3** | CK / Component API + conformance | L | 已完成 |
| **A4** | ModelDesc / 功能-性能模型族 | M | 已完成（v1） |
| **A5** | 异构横切能力（Fabric/Translation/Power/IRQ/Security/Boot） | L | 已完成（v1） |
| **A6** | 验证/可观测/证据门禁 | M | 待启动 |
| **A7** | 生态与互操作（动态插件 ABI、IP 分发、外部模拟器 Domain、CXL/chiplet） | M/L | 后续 |

## 2. 阶段详情

### A0 — 契约与基线（已完成）

- 8 条初心 + 9 条设计原则（`docs/vision.md`）。
- 5 参考拓扑覆盖矩阵（`docs/heterogeneous-soc-coverage.md`）。
- Domain/ExecutionScope/Boundary v1 契约
  （`docs/domain-execution-boundary-contract.md`）。
- Manifest 作者面/展开面双层模型（`docs/memory/manifest-authoring-model.md`）。
- 验收：文档冻结；核心不变量、所有权、生命周期、确定性语义不再改。

### A1 — 组件对象模型 + 自注册 + Manifest 展开（已完成）

**目标：** 把"trait + 中央注册表"变成"Component/ComponentClass + 自注册
+ 域内 scoped registry"。这是**静态插件加载器**：组件在链接期注册，与 A7
的动态插件加载共用同一注册表和同一份 ComponentDesc。

交付：

- `Component` / `ComponentClass`：kind、category、roles、models、schema、
  factory、singleton。
- 自注册（inventory/linkme 或等价机制）；移除 CLI 中央 kind 列表和
  `create_unit` 大 `match`。内置组件与未来外部插件走同一契约，内置组件
  不保留特权路径。
- 域内 scoped `UnitRegistry`；层次化 ID；多实例；`singleton` 声明。
- 强类型配置/schema 校验；`UnitBuildCtx` 提供 typed config。
- Execution 绑定：`inherit`（默认）/ `local` / `passive`；Realizer 绑 scope。
- Manifest 双层：作者 manifest → 展开 manifest；v1 扁平自动包成根 Domain；
  `--print-expanded`。
- 迁移参考组件：UART、NPU、一个 memory kind。

**验收：**

- 新增一个 UART 变体：只加一个 crate，不改核心/CLI，能实例化。
- 现有扁平 manifest 照常启动；`--print-expanded` 显示根 Domain。
- 同一 kind 两个实例互不影响（多实例 conformance）。

### A2 — Domain / ExecutionScope / Boundary 运行时（已完成，v1 验收）

**目标：** 按 v1 契约实现域、执行域、边界。

交付（2026-12-09 收口状态）：

- Domain 树：命名、地址、IRQ、clock ref、reset、生命周期、子域。
  **完成（v1）**；per-scope 独立 clock、级联 reset/FLR、PowerDomain 细分转 A5。
- ExecutionScope：Deterministic / HostDriven / FreeRunning / Passive；
  一个 scope 驱动多个 Domain；默认 inherit。**完成**（HostDriven/FreeRunning
  在通用路径上仍是确定性虚拟时间 best-effort）。
- Boundary 运行时：恰好两侧、view、shared state、capability
  （AddressWindow / IrqRoute / DmaPort / Sync）。**完成（v1）**；
  DmaPort 预留，转 A5。
- 参考实现：`PcieFunction` boundary、`Channel` boundary。Channel 完整；
  PcieFunction 为声明式边界，数据面/FLR 转 A5。
- PowerControl / PowerManager：电源状态机、always-on、授权、FLR。
  **完成（v1）**；FLR 未接到 boundary，转 A5。
- Composite/Container：子域、realize/reset/power 顺序。**部分**：passive/
  active child、reserved domain 与边界 reset 顺序已实现；真实 Composite
  展开转 A5。
- 实例生命周期：`run/stop/shutdown` 的状态机、运行锁与证据落盘点
  （产品面定义见 `docs/platform-model.md`）。**未实现**，转产品面 /
  A6；dev-platform 的 `run/lock` 是构建实例锁，不等同产品 lifecycle。
- 迁移 DC-1：把 DPU 内层 SoC 包成 child Domain（先用 adapter，不重写内部）。
  **完成（adapter-first）**。

**验收：**

- DC-1（x86+DPU）和 EM-1（K230）能用契约表达并启动。
  — `a2-closeout` 的 `dc1_boot`/`em1`；DC-1 需要 `/dev/kvm`、AlmaLinux 镜像
  和 OVMF，缺一不可，否则门禁只能 partial。
- 双域 mailbox：双向 IRQ、共享状态、reset 后无残留。
  — `boundary_guest`、`active_child`、`active_child_irq`、`power_control`，
  以及 Rust `boundary_runtime` 的双向 pending reset 测试。
- PowerControl：AP off/on；越权 `Denied`；always-on 不可断电。
  — `power_control` + `power_runtime` Rust 测试。
- 域隔离：无跨域直接句柄；越界被 checker 拒绝。
  — `workspace_tests` 中的 realized domain-bus checker `out_of_bounds`、
  scoped registry 跨域拒绝，以及 `evidence`。
- 现有平台走兼容路径启动。
  — `k230_flat`、`boot`、`boot_matrix`。

**A2 收口证据（2026-12-09）：**

- 门禁：`./run.sh test a2-closeout`，报告
  `<instance>/logs/a2-closeout/a2-closeout.{json,md}`；本轮
  `result=passed`，digest `fnv1a64:c6a8de0dad7479a1`，
  rhetsim `645497d`，platform `06275f5`。
- Rust 测试：`crates/rhetsim-component/src/boundary.rs`
  （双向 pending reset）、`crates/rhetsim-manifest/tests/boundary_runtime.rs`
  （reset 清状态、checker 越界、域总线隔离）、
  `crates/rhetsim-manifest/tests/domains.rs`（scoped registry 负测试）。
- pin：`env/versions.toml` 指向本地 `dev` 的 `645497d`；该提交尚未推送，
  远端复现需等推送。
- 遗留（不阻塞 A3）：产品实例生命周期 → platform-model v1 / A6；
  PcieFunction 数据面/FLR → A5；DmaPort → A5；真实 Composite 展开 → A5。
  详见 `docs/memory/a2-closeout.md`。

### A3 — CK / Component API + conformance（已完成）

**目标：** 贡献者只读 Component API 就能写组件。

交付（2026-12-09 收口状态）：

- `rhetsim-component` façade + `register_component!` 等宏。**完成**：
  prelude、`ComponentDescriptor`、`--list-units --json --schema`；宏已
  隐藏 `linkme`（`linkme(crate = ...)`）。
- **ABI-friendly 约束**：对象安全 trait、plain-data 配置和能力位图。**完成
  （v1 子集）**：`Unit`/`MemTarget`/`Boundary`/句柄均对象安全；
  `ComponentDescriptor` 为 plain data；配置是 JSON 可表示的结构体；
  C ABI 细节仍归 A7。
- 强类型配置 derive + schema。**完成**：`#[derive(ComponentConfig)]`
  生成 draft-07 schema（primitives/Option/Vec/serde 属性/`validate` 钩子），
  `schema_json` 进入 descriptor。
- `RegisterBank` / `regs!` + MMIO 分发。**完成（v1）**：标量寄存器、子字访问、
  RO/WO/RW/W1C/W1S/RC、reset/事件掩码/strict、`RegisterMap`（含数组）；
  UART 已迁移。NPU 的状态型寄存器文件保留在 `NpuState`，以 descriptor
  register map 发布（每个寄存器都有副作用，未强行套 bank）。
- 资源句柄：IrqOutput、DmaClient、Clock、Trace。**完成（v1）**：UART 用
  IrqOutput/Trace，NPU 用 DmaClient/IrqOutput/Clock/Trace，PLIC 用 Trace；
  Clock 是确定性手动时钟，调度器绑定留给 A4/A5。
- 生命周期钩子、错误模型、文档、模板。**完成（v1）**：factory →
  realize → reset/unrealize；错误沿用 `OmniError`；模板
  `templates/component-timer`；文档在模拟器仓库的 Component API 指南。
- `rhetsim-component-test` conformance harness：realize、MMIO、IRQ、DMA、
  reset、fidelity 切换、错误路径、多实例。**完成**：TestPlatform +
  自动检查 + 作者 case + 确定性 JSON/Markdown digest；UART/PLIC/NPU 套件。
- 依赖规则：组件只依赖 CK；CI 强制。**完成（迁移子集）**：UART/NPU/DRAM/
  PLIC 的依赖脚本 + CI；其余 legacy 组件保留在 allowlist，随迁移推进。

**验收：**

- 外部作者照模板写一个 timer/UART：一个 crate + 一段 manifest，
  不改核心/CLI，conformance 通过。**完成**：
  `templates/component-timer`（独立嵌套 workspace）同时通过 conformance
  与 manifest realize；CLI 动态发现外部 kind 属于 A7。
- 参考组件 UART/PLIC/NPU 迁到 CK。**完成**（DRAM 也一并迁移）。

**A3 收口证据（2026-12-09）：**

- 门禁：`./run.sh test a3-closeout`；本轮 `result=passed`，
  digest `fnv1a64:1a24a37070e05ec9`，rhetsim `f34477c`，
  platform `49f38b1`。
- 步骤：fmt/clippy（含模板）、workspace tests、依赖规则、三个 conformance
  套件、模板 trial、`--list-units --json --schema`、riscv-virt NPU smoke、
  K230 K1、boot matrix。
- 提交：`beb9a79` A3.1、`2bc5df9`/`d3cdb51`/`4dca342` A3.2、
  `fe61548`/`f34477c` A3.3；平台 gate/pin 提交见 docs/memory/a3-closeout.md。
- 已知限制：NPU 的状态寄存器仍由 `NpuState` 持有（descriptor 发布）；
  Clock 未绑定调度器；外部 crate 尚不能被 CLI 动态加载（A7）。

### A4 — ModelDesc / 功能-性能模型族（已完成，v1）

**目标：** 功能/性能无缝切换，且"保证"显式。

交付（2026-12-10 收口状态）：

- `ModelDesc`：level、name、guarantees、metrics；ComponentClass 声明。
  **完成**：`ModelGuarantees`（io/invariant/latency/deferred/deterministic）
  与 `MetricDesc` 进入 descriptor；factory 在运行时
  `ComponentClass.model_factories`，descriptor 只含声明。
- 统一 `model` 字符串与 `fidelity`；删除并行轴（保留 deprecated alias）。
  **完成**：显式等级严格、预设降级并告警；`config.model`/
  `timing_profile` 与 `--k230-*-model` 映射到 fidelity 且告警；
  新增 `--fidelity-for kind=level`。
- per-fidelity 工厂/model family 注册。**完成**：KPU/AI2D（perf crate 持有
  class）与 GPGPU 成为单 class 多模型；`factory_for(level)` 选择。
- `TimingModel`/SyncBus 生产接入；迁移 K230 KPU/AI2D perf、NPU/GPGPU/DRAM。
  **完成（v1）**：KPU/AI2D perf 实现 `TimingModel`，boot 由
  `TimingCoordinator`（薄封装 SyncBus）驱动，CLI 私有 poll 已删除。
  NPU/GPGPU/DRAM 为记账式（同步完成，`Completion`/metrics 暴露延迟），
  异步完成留给 A5。`ModelGuarantees.deferred_completion` 显式标注。
- 统一 metrics 契约；功能/性能交叉校验。**完成**：
  `MetricsSource`/`MetricDesc`，KPU/AI2D/NPU/GPGPU 实现；conformance
  `cross_model` 比较 invariant 计数并检查延迟保证；K230 报告由 metrics
  重建，KPU 报告 digest 保持不变。

**验收：**

- 同一组件只改 fidelity 切换 functional/performance；MMIO/IRQ/软件栈
  不变；结果可交叉校验。**完成**：K230 用 `fidelity`/`--fidelity-for`
  在 functional/loose/approximate 间切换，guest 与软件栈不变；
  functional-vs-performance 的 jobs/steps 与 AI2D work 计数一致，
  timed 模型报告非零延迟。
- K230 perf 不再依赖 CLI 私有 poll loop。**完成**：boot 循环只推进
  `TimingCoordinator`，MTTCG 回调同样走 coordinator。

**A4 收口证据（2026-12-10）：**

- 门禁：`./run.sh test a4-closeout`；`result=passed`，
  digest `fnv1a64:8e4e865fe0f50d46`，rhetsim `431857d`，
  platform `14e69f2`（tree clean）。
- 步骤：status/verify-lock/source-pin、fmt/clippy、workspace tests、依赖规则、
  UART/PLIC/NPU/KPU/AI2D conformance、descriptor/model 列表与 fidelity
  别名/覆盖检查、boot/npu/k230/boot-matrix、K230 perf-device、
  AI functional/perf 与 alias smoke。
- 提交（rhetsim `a4-model-family`）：`7152064` metrics 契约、`e87515c`
  ModelDesc guarantees/metrics、`2539ea7` per-fidelity factories、
  `854bf4a` K230/GPGPU model family、`7969bb3` listings、
  `bbdeb35` fidelity 解析、`8d3746a` 别名归一化、`e7acbbe` boot fidelity、
  `92e6989` 参考 manifest、`1c180db`/`1ca8ce1` TimingModel/Coordinator、
  `7b6b65f` metrics 报告、`763eac3` NPU/GPGPU/DRAM metrics、
  `19d445a` cross_model、`431857d` 文档。
- 已知限制（不阻塞 A5）：NPU/GPGPU/DRAM 仍同步完成（异步完成留 A5）；
  CycleAccurate 未声明；外部 kind 动态加载仍属 A7；DRAM 时序不影响
  CPU stall。

### A5 — 异构横切能力（已完成，v1）

**目标：** 补覆盖矩阵 P1 缺口。

交付（v1）：

- Boundary kinds/capabilities：`FabricPort`/`TranslationDomain`/
  `IrqDomain`/`SecurityDomain` + `FUNCTION_RESET`/`FABRIC_WINDOW`/`QOS`/
  `TRANSLATION`/`IRQ_REMAP`/`SECURITY`/`DECLARATIVE_PATH`；
  manifest schema、validator、`--list-boundaries`。
- FabricPort：路由窗口 + QoS 声明（无仲裁数据面）。
- TranslationDomain：Iommu-backed stream/mapping + boundary-owned
  `DmaPort`（identity/translated、权限与目标错误、reset 失效）。
- IrqDomain：`IrqRemapTable` + route/deliver/reset（无 ITS/LPI/vGIC）。
- SecurityDomain：world/attribute 检查 test double（无 TrustZone）。
- PcieFunction：PF FLR latch、boundary routing、DPU 内部 reset、
  composite-owned FLR 路由。
- Composite：组件声明的子域模板 + ports 展开为 composite-owned
  boundary（`rhetsim-misc-composite-npu` 参考）。
- BootSequencer：typed steps、initial power、SCP-first、wait-ready、
  release AP；空 sequence 保持原行为。
- DC-2/EM-2 参考 manifest、a5-preflight、a5-closeout 门禁。

**验收：**

- DC-2（ARM server + SCP + PCIe 加速器）参考 manifest 通过 preflight：
  SCP/AP channel + power、SMMU test double、ITS 声明、boot sequence、
  composite NPU。
- EM-2（MCU+NPU）参考 manifest 通过 preflight：NoC/MPU/mailbox、
  MCU 从 Off 启动。
- 覆盖矩阵 P1 `✗` 消除或标 `◐` + 计划；SMMU/ITS/vGIC/MHU/SCMI/
  NoC/TrustZone 明确为声明/test double。

### A6 — 验证 / 可观测 / 证据门禁

**目标：** 把"验证与证据、可观测与调试"变成默认能力。

交付：

- 组件 conformance gate；多实例 gate；覆盖矩阵 gate。
- Domain 树内省（`--list-domains --tree`）；逐组件 metrics；
  跨域因果 trace；PMU/RAS；错误注入。
- 确定性 replay/evidence：canonical digest、证据报告。
- CI/closeout 集成。

**验收：**

- 新增 gate 进入 CI 和 closeout。
- 覆盖矩阵 P0 无 `✗`；P1 有明确计划。
- 每次运行有 digest/证据。

### A7 — 生态与互操作（后续）

**目标：** 把组件变成可分发的 IP，并支持运行时动态加载（`docs/ip-model.md`）。

- **动态插件 ABI v1（设备类组件优先）**：`dlopen` + 稳定 C ABI，入口
  注册 ComponentClass；加载只使 IP "可被选择"，实例化仍由 manifest/
  控制面决定。版本协商、内存所有权、panic 隔离、线程安全规则见
  `docs/ip-model.md`。
- **IP 包格式与分发**：`ip.toml` + models + regs + conformance + docs；
  组件注册表/模板/贡献 CI。
- **控制面**：用户/开发者双通道 monitor（同一命令引擎，命令带
  audience 标签，见 `docs/platform-model.md`）；`plugin load/unload/list`、
  实例 `add/del`；拓扑变更写入统一时间线，保证 replay/证据成立。
- 外部模拟器 Domain（QEMU/SystemC/RTL）通过 Boundary 接入。
- CXL/Chiplet boundary；CPU 核热插拔暂不承诺（执行契约单独演进）。
- Automotive（lockstep/safety/deadline）暂列 P3。

## 3. 优先级与依赖

```text
A0 ── A1 ── A2 ── A3 ── A4
        │      │      │
        │      └──────┴── A5
        │             │
        └─────────────┴── A6
A7 依赖 A3/A5
```

- **P0（必须先行）**：A1、A2、A3。
- **P1**：A4、A5、A6。
- **P2**：A7。
- **P3**：Automotive。

A1–A4 已完成（A2 为 v1 验收，A3 为 v1 Component API，A4 为 v1 模型族）；
A5/A6 是下一步，依赖 A2 的边界/域与 A3/A4 的 conformance。A2 遗留（产品
lifecycle、PcieFunction 数据面/FLR、DmaPort、真实 Composite）与 A4 限制
不阻塞 A5/A6。

## 4. 验收与度量

- 新增组件：一个 crate + manifest，不改核心/CLI，conformance 通过。
- 外部 IP：独立编译为插件，加载后"可被选择"，选择后实例化并通过
  conformance；加载本身不产生 MMIO/IRQ。
- 新增拓扑：只写 manifest/边界，不改设备代码。
- 功能/性能切换：只改 fidelity，MMIO/IRQ/软件栈不变，可交叉校验。
- 双域：不同 ISA/OS/时间模式，只通过 Boundary；越界被拒绝。
- 覆盖矩阵：P0 无 `✗`；P1 有计划。
- 每次运行：确定性 digest + 证据。
- 外部工具：能作为 Domain 接入（A7）。

## 5. 风险与对策

| 风险 | 对策 |
|---|---|
| 大重写破坏现有启动/JIT/KVM/MTTCG | 增量 adapter；Domain 作为 facade；保留执行后端 |
| 强制 KVM/MTTCG/inner 线程进 scope | Scope 模式化；Domain 不承担执行；协调器排序 |
| CK API 设计脱离实际 | 先迁 UART/NPU；外部作者 trial；conformance 先行 |
| 组件依赖失控 | 依赖规则 + CI；组件只依赖 CK |
| 插件 ABI 变成第二套接口 | ABI 只是 Component API 的 C 绑定；版本化、只暴露能力面、不另起抽象 |
| 动态加载破坏确定性 | 拓扑变更进时间线；插件走宿主时钟；能力声明 + checker 归因 |
| 覆盖广度拖垮进度 | 先 DC-1/EM-1；A5 按覆盖矩阵 P1 排序 |
| bus factor | ADR/契约/文档；参考组件与模板 |
| 推导/默认值变魔法 | `--print-expanded`；preset 文档化；可覆盖 |

## 6. 立即启动

1. **A5 / A6**（P1）：Fabric/Translation/IRQ/Power/Security 横切能力；
   在 A3/A4 conformance 基础上补验证/可观测/证据门禁。
2. **遗留**（按需并行）：A2 的产品 `run/stop/shutdown` 与证据落盘；
   PcieFunction 数据面/FLR 与 DmaPort；真实 Composite 展开（A5）；
   NPU/GPGPU 异步完成与 CycleAccurate 模型（A5）。
