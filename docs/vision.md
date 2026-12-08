# RhetSim 初心与设计原则

> 状态：定稿 · 2026-12-07
>
> 目标：异构 SoC 建模的第一选择。
>
> 本文件是项目的"宪法"；其他设计文档以此为准。
> 配套：`docs/heterogeneous-soc-coverage.md`（覆盖矩阵）、
> `docs/domain-execution-boundary-contract.md`（Domain/ExecutionScope/Boundary 契约）、
> `docs/ip-model.md`（组件/插件/IP 模型）。

## 定位

RhetSim 是**异构 SoC 虚拟原型（Virtual Prototyping）平台**：用可组合的 IP
在芯片就绪之前跑真实软件、探索架构、产出验证证据。它与 EDA 的 RTL 仿真/
硬件仿真互补而不是替代——指令级/功能抽象，不做门级、周期精确签核；RTL
就绪后，同一份 IP 描述可映射到 RTL/VIP 接力。

组件、插件、IP 是同一个东西的三种视角：代码对象、加载单元、交付资产。
内置组件与外部插件没有语义差别，只有链接时刻差别（`=y` / `=m`）；加载
只是使 IP "可被选择"，显式选择才实例化。详见 `docs/ip-model.md`。

## 初心（8 条）

### 1. 组件积木化

每个硬件块都是 Component；平台由 Manifest 声明式组合，不写装配代码。
组合规则统一：Domain、Boundary、嵌套、多实例、版本化；Composite 也是 Component，不设特例。

**组件即插件即 IP**：每个组件都是可独立编译、可配置、可验证、可分发的
IP；内置组件与外部插件是同一种 ComponentClass，区别只有链接时刻。
详见 `docs/ip-model.md`。

### 2. 可插拔

组件可自注册、可替换、可多实例；新增组件不改模拟器核心，也不改 CLI。
组件注册表是唯一发现入口；依赖方向受约束，组件之间不靠隐式全局状态通信。
内置组件没有特权；加载只注册，选择才实例化。

### 3. 统一编程接口

贡献者只面对一套 Component API：描述符、注册宏、类型化配置、寄存器框架、
资源句柄（IRQ/DMA/Clock/Trace）、生命周期、conformance 测试和模板。
trait 只是底层契约；没有 SDK 的 trait 不算统一接口。

### 4. 原生异构

异构不是"支持多个 ISA"，而是"多域、多执行、多时间、多电源、多信任"：

- Domain + ExecutionScope + Boundary 作为核心；
- 多 ISA / 多 OS / 裸机 / RTOS；
- Fabric / Translation / Coherency / Security / Power 作为横切能力；
- 管理域、常驻域、被管理域的非对称生命周期。

### 5. 功能/性能无缝切换

功能模型和性能模型是同一组件的不同保真模型：

- 显式声明 `ModelDesc`（level、name、guarantees、metrics）；
- Manifest 只改 fidelity，不改 MMIO/IRQ/软件栈；
- 功能/性能结果可交叉校验；性能模型的"保证"必须显式声明，不能只换实现。

### 6. 验证与证据

可插拔的前提是可信：

- 每个组件有一致性测试（realize、MMIO、IRQ、DMA、reset、fidelity 切换、错误路径）；
- checker（DMA/时序/IOMMU）、golden trace、覆盖矩阵、difftest；
- 每次平台运行产生证据：manifest、日志、digest、metrics；
- **没有证据的能力，不算交付。**

### 7. 可观测与调试

异构 SoC 最大的痛点是调试，不是建模：

- Domain 树内省、逐组件 trace、统一时间线、跨域因果链；
- PMU/RAS、错误注入、确定性 replay；
- 可观测性是默认能力，不是后加插件。

### 8. 贡献者优先

写组件的人只需要读 Component API：

- 一个 crate + 一段 manifest，不改核心、不改 CLI；
- 注册宏、类型化配置、寄存器框架、资源句柄、conformance 测试、模板齐备；
- 如果贡献者必须读模拟器核心才能写组件，说明 API 失败了。

## 设计原则

1. **单一事实源**：Manifest + ComponentClass 元数据；不维护第二套状态。
2. **能力优先于类型**：category/roles/capability 组合，不做深的 trait 继承。
3. **显式边界**：跨域只能通过 Boundary；禁止全局静态和隐式句柄。
4. **无特例**：Composite 也是 Component；不允许"这类设备特殊处理"。
5. **确定性优先**：跨域事件显式排序；时间线可 replay、可 digest。
6. **可观测默认**：每个组件默认有 trace/metrics/checker 接入点。
7. **保真是契约**：functional/performance 是 guarantees，不是标签。
8. **增量兼容**：扁平 Manifest、现有平台、现有执行路径平滑过渡；新能力可加。
9. **可验证**：每个抽象有 conformance 用例；每个拓扑进覆盖矩阵。

## 达成标准

- 新增组件：**一个 crate + 一段 manifest，不改核心，conformance 通过**。
- 新增拓扑：**只写 manifest/边界，不改设备代码**。
- 功能/性能切换：**只改 fidelity，MMIO/IRQ/软件栈不变，结果可交叉校验**。
- 两个域：**不同 ISA/OS/时间模式，只通过 Boundary 交互，越界被 checker 拒绝**。
- 每次运行：**有确定性 digest 和证据报告**。
- 外部工具：**能作为一个 Domain 接进来，而不是被迫重写**。

## 与后续工作的关系

- IP 模型（`docs/ip-model.md`）回答"组件如何成为插件与 IP、如何加载与选择"；
- 平台模型（`docs/platform-model.md`）回答"两类用户、场景/实例与 monitor 控制面"；
- IP 保护（`docs/ip-protection.md`）回答"AI 时代如何保护资产并扩展生态"；
- 覆盖矩阵回答"还缺哪些能力"；
- Domain/ExecutionScope/Boundary 契约回答"核心怎么组合"；
- 架构工作计划（`docs/architecture-work-plan.md`）回答"先做什么、怎么验收"；
- 本文件回答"为什么做、什么算做成"。
