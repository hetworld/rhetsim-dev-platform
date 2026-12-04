---
name: simulator-platform-roadmap
description: 2026-12-03 模拟器平台规划：积木组件 + 建模等级 + AI 验证基础设施
status: active
metadata:
  type: project
---

# 模拟器平台规划（2026-12-03 存档）

> 执行约定：只有 **P0** 是 active 执行队列；P1/P2 是 backlog，不排期。
> 状态与当前进度见 [[current-plan]]。Last synced: 2026-12-04.

## 结论

RhetSim 的下一阶段不是"再加功能"，而是把已有的 25 个组件 crate 变成
**可任意拼装的积木**，并把性能模型做成**显式的保真等级**；最终服务于
"AI 芯片软件与 AI 编程的可验证基础设施"这个定位，而不是做 QEMU 替代品。

**计划基线（2026-12-03，历史）**：rhetsim `dev` 锁定 `6cfeb90`（OVMF/fw_cfg ACPI、
可配置 virtio-iommu、firmware boot 挂 RISC-V DPU）；实例已改名
`riscv-virt` 和 `x86-kvm-dpu`，两边重新构建，smoke、RISC-V boot、
hetero-soc 三场景通过。当前 pin 与进度见 [[current-plan]]。

## 设计目标

1. **积木组件**：统一契约（生命周期、执行后端、内存/中断/DMA、时序、
   统计、快照），能力协商 + 接口版本 + 一致性测试 + 模型 SDK；组件通过
   Registry 被发现，Realizer 按 Manifest 通用装配。
2. **建模等级**：L0 functional、L1 analytical、L2 loose、L3 approx、
   L4 cycle、L5 RTL。组件声明"支持哪些"，Manifest 选"这次用哪个"，
   运行时报告"实际等级 + 校准误差"；用户面对 `fast/balanced/accurate`
   预设，而不是手填等级。
3. **事务/完成接口**：`submit(request) -> completion(time)` 是核心；
   没有它，功能/性能模型互换只是换名字。内存/DMA/IRQ 都必须落在同一
   完成语义上。
4. **Rust 核心 + TLM 插件**：第一方性能模型用 Rust；SystemC/TLM 作为
   可选协仿真插件，单一时间主控（RhetSim 为 master），独立进程/ABI，
   不把 SystemC 内核变成第二个模拟器。
5. **AI 验证基础设施**：结构化观测 API/MCP、严格 checker、公开
   benchmark、RL 环境、专家轨迹；核心开源，性能模型/checker/云服务
   作为商业层。

## 当前差距（2026-12-03 快照；进度以 [[current-plan]] 为准）

> 2026-12-04 复核：A1/A2/A4/A5 已推进（Realizer 装配、总线注入、组合
> 测试），下列部分条目已过时；仍有效的至少包括 TimingModel/SyncBus 未
> 接线、无事务/完成接口、GPGPU exec 语义、snapshot/restore/hotplug 未
> 完成。

- `Realizer::realize` 只实例化 Unit：`BusSet::new()`，不建总线、不调用
  `realize()`、不接 IRQ（`crates/rhetsim-manifest/src/realizer.rs`）。
- CLI `KNOWN_KINDS` + `create_unit` 硬编码约 15 种 kind；25 个组件中多数
  `register()` 为空；组件构造器接收具体 `Arc<MemBus>`。
- `TimingModel`/`SyncBus` 有定义、无实现、无接线；Scheduler 只调
  `ExecutionBackend::exec(quantum_ns)`。
- 无事务/完成接口；GPGPU `exec` 把 SIMT step 当 ns 返回；无完成 IRQ。
- `Platform::snapshot/restore/hot_add/hot_remove` 是桩。
- KVM 是执行后端，不是保真等级：功能 L0、宿主时序，不能当性能模型。

## 五条工作线

### A. 组件契约与装配（平台底座）

**状态（2026-12-04）**：A1/A2/A4/A5 已完成；A3/A6 待做。

- A1 组件描述符 + 注册表：kind、版本、接口、能力、保真等级、配置 schema。
- A2 Realizer 真正装配：按 Manifest 建 Mem/Irq/Sync/PCIe 总线，调用
  `realize()`，接中断；CLI 退化为客户端。
- A3 25 个组件上架：virtio 子设备、DPU、RISC-V SoC、cache、DMA、
  mailbox、disk-image 暴露为可装配 kind。
- A4 通用总线注入：去掉 `Arc<MemBus>` 硬编码，通过 `RealizeCtx`/通用
  总线接口注入。
- A5 一致性 + 组合测试：instantiate → realize → connect → reset → run →
  snapshot；至少三个不同来源的组件组合。
- A6 快照/恢复/热插拔：确定性回放、组件替换、状态迁移。

### B. 建模等级与性能模型（核心差异化）

**状态（2026-12-04）**：B1 完成（`ac6634b` + `230888c`），B2 完成
（`0845df9`），B3 完成（`2a9f6ea`），纵切完成（`fdeed13`）；B4/B5 的
分析式部分已完成，B6/B7 待做。

- B1 `FidelityLevel` + Manifest 字段 + 运行时报告；`fast/balanced/accurate`
  预设。
- B2 事务/完成接口：memory/DMA/IRQ 接入，功能/性能模型同一槽位互换。
- B3 `TimingModel` + `SyncBus` 接线：`advance`/`next_event_ns`/事件驱动调度。
- B4 GPGPU `ComputeEngine`：调度功能、计算功能/性能切换；同一 kernel
  结果一致。**部分完成**：分析式 SIMT 模型已随纵切落地，完整调度待做。
- B5 内存/缓存/DMA 松散时序：延迟、带宽、队列深度统计。**部分完成**：
  `MemoryTiming` + `DramTransaction` 已落地，cache/DMA 待做。
- B6 校准框架：calibration 元数据、RTL/实测误差报告。
- B7 保真升级：失败用例自动从 L0/L1 升级到 L3/L4。

### C. AI 验证基础设施（商业目标）

**状态（2026-12-04）**：C3 完成（`7e589dc`）；C1/C2/C4/C5/C6 待做。

- C1 结构化观测 API：设备状态、MMIO/IRQ/DMA trace、条件断点、因果链。
- C2 MCP server：agent 的 run/step/query/snapshot/fork。
- C3 Checker 框架：声明式规则、非法访问/时序违例、pedantic 模式。
- C4 Benchmark v0：开源硬件 + 合成芯片，10 个任务、评分与排行榜。
- C5 RL 环境：并行实例、快速 verifier、性能 reward、防作弊。
- C6 专家轨迹/数据授权：适配轨迹、调试轨迹、合同模板与脱敏释放规则。

### D. 工具链与生态

**状态（2026-12-04）**：未开始。

- D1 CLI 生命周期命令：list/describe/validate/graph/run/inspect/
  snapshot/serve/lock。
- D2 模型 SDK：trait 模板、测试 harness、示例、文档。
- D3 TLM 适配器：`b_transport`/`nb_transport`、单一时间主控、独立进程。
- D4 QEMU 兼容前端：参数翻译成 Manifest、兼容性矩阵、QEMU difftest。
- D5 版本/发布：组件版本解析、SDK 打包、可复现实例。

### E. 验证与性能

**状态（2026-12-04）**：E1 完成（`7e589dc`，167/171 基线由测试断言）；
QEMU difftest/benchmark、确定性回放待做。

- E1 Spike/QEMU difftest：功能等价基线。
- E2 Benchmark vs QEMU：启动、计算、MTTCG 对比。
- E3 确定性/回放测试：同输入同结果、快照兼容。

## 优先级

- **P0（0–3 个月，已完成）**：A1/A2/A5、B1/B2/B3、一个纵切
  （GPGPU + DRAM）、C3 基础 checker、E1 基线。当前：A1/A2/A4/A5、
  B1/B2/B3、纵切、C3/E1 全部完成；P0 已完成并通过收口验证。
  里程碑：同一槽位插两个积木（功能/性能），跑同一用例，功能结果一致、
  延迟可解释。执行细节、工作包与验收标准见 [[p0-dev-plan]]。
- **P1（3–6 个月，规划中）**：RISC-V + NPU 全栈锚点、DPU PF/VF + SR-IOV、
  内存模型/统一时间、完整 IOMMU/中断重映射、验证/benchmark、性能模型；
  执行草案见 [[p1-dev-plan]]，开放决策确认后转 active；
  原 A3、B4/B5/B6、C1/C2/C4、D1/D2、TLM 按需并入。主线细节见
  [[platform-support-plan]]。
  里程碑：NPU 全栈 demo + DPU VF demo + 可演示的 AI 验证 + 第三方 SDK。
- **P2（6–12 个月）**：A6/B7、C5/C6、D3/D4/D5、云端/多租户、插件 ABI、
  虚拟化/迁移、板级/BSP、RAS/安全、产品化；GPGPU/RVV parked。
  细节见 [[platform-support-plan]]。
  里程碑：生态和商业化闭环。

## 明确不做

- 不追 QEMU 的设备数量；
- 不做全 CPU 周期精确，只做关键组件；
- 不从零造 AI 编译器，用 MLIR/TVM；
- 不把 TLM 当核心，只做插件；
- 不在契约和一致性测试之前堆模型。

## 关键原则

- **组件声明能力，Manifest 选择等级，运行时报告实际等级 + 误差。**
- **等级 ≠ 精度**：`fidelity` 之外必须有 calibration 元数据。
- **用户不感知等级**：默认 `fast/balanced/accurate` 预设，高级用户可覆盖。
- **第一个证明**：同一槽位、两个不同来源的积木、同一套用例、结果可复现。
- **开源核心 + 商业验证层**：核心契约开源，性能模型/checker/云服务收费。

## 相关

- [[current-plan]] — 当前实现与历史进度
- [[p0-dev-plan]] — P0 四步开发计划
- [[platform-support-plan]] — 平台支持矩阵与能力阶段
- [[dev-platform-architecture]] — 开发平台分层
- [[hetero-riscv-soc]] — 异构 SoC 与 x86-kvm-dpu
- [[x86-kvm]] — KVM 后端能力与已知修复
- [[m5e-vdpa-iommu]] — M5-E 计划归档
