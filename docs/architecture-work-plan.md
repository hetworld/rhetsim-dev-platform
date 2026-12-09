# 架构工作计划（2026-12-07）

> **方向调整：从"增加设备"转向"搭建架构"。**
>
> 依据：`docs/vision.md`（8 条初心）、`docs/heterogeneous-soc-coverage.md`
> （覆盖矩阵）、`docs/domain-execution-boundary-contract.md`（核心契约）、
> `docs/ip-model.md`（组件/插件/IP 模型）、
> `docs/platform-model.md`（用户/场景/实例与控制面）、
> `docs/memory/manifest-authoring-model.md`（作者面/展开面）。
>
> 在 A1–A3 完成前，**不新增设备功能**；现有设备模型只作为迁移和
> conformance 的参考组件。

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
| **A3** | CK / Component API + conformance | L | 下一步 |
| **A4** | ModelDesc / 功能-性能模型族 | M | 待启动 |
| **A5** | 异构横切能力（Fabric/Translation/Power/IRQ/Security/Boot） | L | 待启动 |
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
  展开转 A3/A5。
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
  PcieFunction 数据面/FLR → A5；DmaPort → A5；真实 Composite 展开 → A3/A5。
  详见 `docs/memory/a2-closeout.md`。

### A3 — CK / Component API + conformance

**目标：** 贡献者只读 Component API 就能写组件。

交付：

- `rhetsim-component` façade + `register_component!` 等宏。
- **ABI-friendly 约束**：Component API 使用对象安全 trait、plain-data
  配置和能力位图，不把泛型/闭包泄漏到契约里，为 A7 的 C ABI 插件保留
  薄封装空间（见 `docs/ip-model.md`）。
- 强类型配置 derive + schema。
- `RegisterBank` / `regs!` + MMIO 分发。
- 资源句柄：IrqOutput、DmaClient、Clock、Trace。
- 生命周期钩子、错误模型、文档、模板。
- `rhetsim-component-test` conformance harness：realize、MMIO、IRQ、DMA、
  reset、fidelity 切换、错误路径、多实例。
- 依赖规则：组件只依赖 CK；CI 强制。

**验收：**

- 外部作者照模板写一个 timer/UART：一个 crate + 一段 manifest，
  不改核心/CLI，conformance 通过。
- 参考组件 UART/PLIC/NPU 迁到 CK。

### A4 — ModelDesc / 功能-性能模型族

**目标：** 功能/性能无缝切换，且"保证"显式。

交付：

- `ModelDesc`：level、name、guarantees、metrics、factory；ComponentClass 声明。
- 统一 `model` 字符串与 `fidelity`；删除并行轴（保留 deprecated alias）。
- per-fidelity 工厂/model family 注册。
- `TimingModel`/SyncBus 生产接入；迁移 K230 KPU/AI2D perf、NPU/GPGPU/DRAM。
- 统一 metrics 契约；功能/性能交叉校验。

**验收：**

- 同一组件只改 fidelity 切换 functional/performance；
  MMIO/IRQ/软件栈不变；结果可交叉校验（计数/延迟/guarantees）。
- K230 perf 不再依赖 CLI 私有 poll loop（或至少由框架驱动）。

### A5 — 异构横切能力

**目标：** 补覆盖矩阵 P1 缺口。

交付：

- Fabric/Interconnect boundary：窗口、协议、QoS、firewall；Fabric Domain。
- TranslationDomain：IOMMU/SMMU/MPU/ATS/PRI 一等公民。
- IRQ domain：GIC ITS/vGIC/MSI remap。
- BootSequencer：多域启动、SCP 先启动、release AP。
- SecurityDomain / secure channel（TrustZone；CCA 预留）。
- Clock/Reset/PowerDomain 层次。

**验收：**

- DC-2（ARM server + SCP + PCIe 加速器）可表达：SCP/AP channel + power、
  SMMU、ITS、boot。
- EM-2（MCU+NPU）可表达：NoC/MPU/mailbox。
- 覆盖矩阵 P1 `✗` 消除或列入计划。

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

A1 与 A2 已完成（A2 为 v1 验收）；A3 是下一步；A4/A5 依赖 A2 的边界/域；
A6 依赖 A3 的 conformance。A2 遗留（产品 lifecycle、PcieFunction 数据面/FLR、
DmaPort、真实 Composite）不阻塞 A3。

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

1. **A3**：CK façade + conformance harness；完成外部作者 trial。
2. **A2 遗留**（按需并行）：产品 `run/stop/shutdown` 与证据落盘
   （platform-model v1）；A5 的 PcieFunction 数据面/FLR 与 DmaPort；
   A3/A5 的真实 Composite 展开。
