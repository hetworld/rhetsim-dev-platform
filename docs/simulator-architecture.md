# 模拟器架构索引

> 状态：索引 · 2026-12-11
>
> 本文原来是架构讨论稿；现在改为索引。具体决策以各决策文档为准，
> 本文不重复细节。
>
> 范围：**rhetsim 模拟器仓库**。dev-platform 的 `env/`、`scripts/`、
> `software/`、`sdk/`、`repos/`、`workspace/` 不在本文内。

## 1. 先看哪份文档

| 主题 | 文档 |
|---|---|
| 总体分层、依赖规则、crate 映射、测试布局、迁移阶段 | `docs/layering.md` |
| 控制流：argv → Request → Provider → Manifest → execute | `docs/simulator-control-flow.md`（提案） |
| Monitor / control plane / Session / 命令与事件 | `docs/control-plane.md` |
| CPU 模型、config、执行契约、内存、IRQ/time、backend、debug | `docs/cpu-design.md` |
| Memory / DMA / IOMMU / fabric / 一致性 | `docs/memory-dma-iommu.md` |
| x86 / KVM：启动资产、quick/manifest 收敛、machine core、DPU endpoint、GSI 路由 | `docs/x86-kvm.md` |
| Security / TrustZone / PMP / world 检查 | `docs/security.md` |
| 热插拔 H1/H2、ready gate、root release | `docs/hotplug-design.md` |
| Evidence / 可观测 / A6 门禁 | `docs/evidence.md` |
| 中断 / MSI / INTx / remap | `docs/interrupt.md` |
| Power / Clock / Reset / wake | `docs/power-clock-reset.md` |
| Component Kit ABI（A7） | `docs/component-kit-abi.md` |
| Domain / ExecutionScope / Boundary 冻结契约 | `docs/domain-execution-boundary-contract.md` |
| Component / 插件 / IP 模型 | `docs/ip-model.md` |
| 平台产品模型、场景/实例/monitor | `docs/platform-model.md` |
| A0–A7 计划与收口 | `docs/architecture-work-plan.md` |
| 覆盖矩阵 | `docs/heterogeneous-soc-coverage.md` |
| 路线图/状态 | `docs/roadmap.md`、`docs/status.json` |
| 发布 / SDK | `docs/release.md`、`docs/sdk-spec.md` |
| 容器 / 实例 | `docs/container.md` |

## 2. 顶层分层

```text
foundation/     # 稳定契约 + 可复用基础/机制（组件/SDK 可依赖）
simulator/      # 模拟器产品机制（组件不可依赖）
components/     # IP / 设备模型
entry/          # 入口 / 组合根（原 apps/）
tests/          # L0 内联；L1/L2/L3 + fixtures
tools/          # 维护/调试工具
platforms/      # 声明式平台数据（TOML）
scripts/  docs/  templates/
```

依赖方向：

```text
entry/       -> simulator/ + components/ -> foundation/
simulator/   -> foundation/
components/  -> foundation/
foundation/  -> 不依赖 simulator/、components/、entry/
```

详见 `docs/layering.md`。

## 3. 已收口的架构决策

- **CPU**：ISA 轴、container/hart、HartTable、config schema、`CpuExec`/
  `CpuContainer`、内存/IRQ/time、TCG/KVM backend、quantum、debug。
  见 `docs/cpu-design.md`（CPU-*）。
- **Ready gate / root release**：G-B、O1、A、L1/M1、RELEASE-R2/R1。
  见 `docs/hotplug-design.md`。
- **热插拔 H1/H2**：container-owned child、slot 模型、MSI/INTx、
  manifest templates、H2-P1/H2-U1。见 `docs/hotplug-design.md`（HP-*）。
- **分层 / crate 边界**：foundation/simulator/components/entry、依赖规则、
  crate 映射、tests L1/L2/L3、迁移 Phase 0–7。见 `docs/layering.md`
  （LAYER-*）。
- **A6 evidence**：bundle、canonical timeline、SHA-256、metrics、
  checker、replay、lifecycle、gates、exit criteria。见 `docs/evidence.md`
  （A6-*）。
- **中断 / MSI**：CPU LineId、CLINT/PLIC/GICv3、functional MSI/MSI-X、
  IrqDomain/remap、level/edge latch、INTx。见 `docs/interrupt.md`
  （IRQ-*）。
- **Power / Clock / Reset**：ClockDomain、reset 作用域、域级电源状态机、
  Channel wake、Suspend/Off、失败策略。见
  `docs/power-clock-reset.md`（PWR-*）。
- **Component Kit ABI（A7）**：设备类组件 ABI、opaque handle/vtable、
  load/unload、所有权、panic/线程、版本、host API、IP package、
  conformance、信任模型、控制面集成。见 `docs/component-kit-abi.md`
  （CK-*）。
- **x86 / KVM**：boot 资产归 domain、quick/manifest 收敛、KVM machine
  core、DPU endpoint、GSI 路由。见 `docs/x86-kvm.md`（X86-*）。
- **Security**：platform world 模型、MemBus 统一检查、RISC-V PMP、
  设备/中断安全面、TrustZone 声明契约、checker/evidence。见
  `docs/security.md`（SEC-*）。
- **控制面**：Session、命令队列、typed registry、双前端、生命周期、
  scenario source、事件流、run dir、准入矩阵、local-only 安全。见
  `docs/control-plane.md`（CP-*）。
- **Memory / DMA / IOMMU**：平台级 SC、functional TranslationDomain、
  memory security 接入、同步 DMA、functional fabric。见
  `docs/memory-dma-iommu.md`（MEM-*）。

## 4. 尚未成文 / 未收口

- **Timing / performance**：CPI、cache coherence、async DMA、clock
  gating 等明确延后。
- **迁移 Phase 1–7**：见 `docs/layering.md`，尚未执行。
- **CPU/exec 动态 ABI**：A7 v1 不做，留以后。
- **release SDK / 下游场景**：见 `docs/sdk-spec.md`/`docs/release.md`；
  不在本索引的架构决策范围。

## 5. 使用约定

- 决策文档是**决策记录**；代码/评审引用文档里的 ID（CPU-*、X86-*、
  SEC-*、CP-*、MEM-*、HP-*、LAYER-*、A6-*、IRQ-*、PWR-*、CK-*）。
- 新决策：先讨论 → 写决策文档 → 再实现；不要先写代码再补文档。
- 变更决策时同步更新对应文档和本索引。
- 历史讨论稿（本文件旧内容）已被上述决策文档取代；不要再引用旧结论。
