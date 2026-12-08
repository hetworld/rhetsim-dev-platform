---
name: component-platform-vision
description: 2026-12-07 初心定稿：8 条目标（积木化/可插拔/统一接口/原生异构/功能性能切换/验证证据/可观测调试/贡献者优先）与设计原则；2026-12-08 补充组件即插件即 IP
metadata:
  type: project
---

# 异构 SoC 建模平台初心（2026-12-07）

目标：让 RhetSim 成为异构 SoC 建模的第一选择。初心定稿为 **8 条**：

1. **组件积木化**：Component + Manifest 声明式组合；Domain/Boundary/嵌套/
   多实例/版本；Composite 也是 Component，无特例。
2. **可插拔**：自注册、可替换、多实例；新增组件不改核心/CLI；依赖受约束。
3. **统一编程接口**：Component API + 注册宏 + 类型化配置 + 寄存器框架 +
   资源句柄 + conformance + 模板。
4. **原生异构**：Domain + ExecutionScope + Boundary；多 ISA/OS/时间/电源/
   信任；Fabric/Translation/Coherency/Security/Power 为横切能力。
5. **功能/性能无缝切换**：ModelDesc（level/name/guarantees/metrics）；只改
   fidelity；MMIO/IRQ/软件栈不变；结果可交叉校验。
6. **验证与证据**：组件 conformance、checker、golden、覆盖矩阵、difftest；
   每次运行有 manifest/日志/digest/metrics；没有证据的能力不算交付。
7. **可观测与调试**：Domain 树内省、逐组件 trace、统一时间线、跨域因果、
   PMU/RAS、错误注入、确定性 replay；可观测是默认能力。
8. **贡献者优先**：写组件只读 Component API；一个 crate + 一段 manifest，
   不改核心/CLI；必须读核心才能写组件说明 API 失败。

**2026-12-08 补充（组件即插件即 IP）：** 组件、插件、IP 是同一对象的三
视角：内置组件（链接期注册）与外部插件（加载期注册）共用同一
ComponentRegistry/ComponentDesc，内置无特权；加载只使 IP "可被选择"，
选择才实例化。RhetSim 定位为异构 SoC 虚拟原型平台，与 EDA RTL 仿真互补。
详见 `docs/ip-model.md`。

另附 9 条设计原则：单一事实源、能力优先于类型、显式边界、无特例、
确定性优先、可观测默认、保真是契约、增量兼容、可验证。

**Why:** 原初心只有前 5 条，停留在架构层；可插拔需要可信（验证/证据），
异构系统最大痛点是调试（可观测），API 成败应由外部贡献者检验（贡献者优先）。
这三条决定"别人愿不愿意用、敢不敢贡献"。

**How to apply:** 以 `docs/vision.md` 为项目宪法；新设计/新组件对照 8 条初心
和 9 条原则；覆盖矩阵（`docs/heterogeneous-soc-coverage.md`）回答缺什么，
`docs/domain-execution-boundary-contract.md` 回答核心怎么组合。

相关：[[simulator-review]]、[[component-kit-naming]]、
[[docs-status-single-source]]、[[dev-platform-architecture]]。
