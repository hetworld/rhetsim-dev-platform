---
name: architecture-work-plan
description: 2026-12-07 架构工作计划：从增加设备转向搭建平台；A0–A4 完成（A2 v1 验收、A3 Component API、A4 模型族），A5/A6 下一步
metadata:
  type: project
---

# 架构工作计划（2026-12-07）

**方向调整：** 2026-12-07 起从增加设备转为搭建架构；设备模型冻结为
迁移/conformance 参考组件，直到 A1–A3 完成（2026-12-09 已完成）。

阶段（详见 `docs/architecture-work-plan.md`）：

- **A0（完成）**：8 条初心、覆盖矩阵、Domain/ExecutionScope/Boundary v1
  契约、Manifest 双层作者模型。
- **A1（完成）**：Component/ComponentClass、自注册（静态插件加载器）、
  域内 scoped registry、强类型配置、execution 绑定、Manifest 展开
  （作者面→运行时）。
  验收：新增 UART 只加 crate，不改核心/CLI；扁平 manifest 兼容；多实例。
- **A2（完成，v1 验收）**：Domain/ExecutionScope/Boundary 运行时、
  PcieFunction/Channel 参考边界、PowerControl/PowerManager、Composite 子域。
  验收：DC-1（x86+DPU）与 EM-1（K230）可表达并启动；双域 mailbox；
  电源控制；域隔离。收口门禁 `./run.sh test a2-closeout`；产品实例生命周期、
  PcieFunction 数据面/FLR、DmaPort、真实 Composite 转后续（见
  [[a2-closeout]]）。
- **A3（完成，v1 Component API）**：CK/Component API、注册宏、类型化配置、
  RegisterBank、资源句柄、conformance harness、模板、依赖 CI。
  验收：外部作者一个 crate + manifest，不改核心/CLI，conformance 通过；
  UART/PLIC/NPU 已迁移。收口门禁 `./run.sh test a3-closeout`，详见
  [[a3-closeout]]；NPU 状态寄存器仍由 NpuState 持有、Clock 未绑定调度器、
  外部 kind 暂不能由 CLI 动态加载（A7）。
- **A4（完成，v1 模型族）**：ModelDesc/guarantees/metrics、per-fidelity
  工厂、统一 fidelity、TimingModel/TimingCoordinator、metrics 契约与跨模型
  校验。收口门禁 `./run.sh test a4-closeout`，详见 [[a4-closeout]]；
  NPU/GPGPU/DRAM 记账式、异步完成留 A5。
- **A5（P1）**：Fabric/Translation/IRQ domain/BootSequencer/Security/
  Clock-Reset-Power 横切能力。
- **A6（P1）**：组件 conformance、多实例、覆盖矩阵 gate、Domain 树内省、
  metrics/PMU/RAS、确定性 replay/证据。
- **A7（P2）**：动态插件 ABI（`dlopen` + C ABI v1，加载=注册、选择=实例化）、
  IP 包格式与分发/注册表、控制面、外部模拟器 Domain（QEMU/SystemC/RTL）、
  CXL/chiplet；Automotive 为 P3。详见 `docs/ip-model.md`。

**Why:** 模拟器已经能跑真实异构原型，但组合/注册/执行域/边界/验证仍是
ad-hoc；继续加设备只会放大特例。先把平台骨架和贡献者接口做出来，后续
设备与拓扑才有稳定挂载点。

**How to apply:** 以 `docs/architecture-work-plan.md` 为执行计划；P0 的
A1–A4 已完成（A2/A3/A4 均为 v1 验收）；A5/A6 是后续。新组件必须走
Component API + ModelDesc + conformance；设备工作以迁移和 conformance 为
入口。

相关：[[a4-closeout]]、[[a3-closeout]]、[[a2-closeout]]、[[dc-1-x86-dpu]]、
[[em-1-k230-domains]]、
[[component-platform-vision]]、[[manifest-authoring-model]]、
[[simulator-review]]、[[component-kit-naming]]。
