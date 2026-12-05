---
name: platform-support-plan
description: 平台支持矩阵与能力计划：业务场景、当前状态、缺口与 P0–P2 阶段
status: active
metadata:
  type: project
---

# 平台支持矩阵与能力计划（2026-12-04）

**我的理解**：你要的不是一份功能清单，而是一张**平台支持矩阵**——
底层是 RISC-V 经典核/虚拟核 + x86 KVM；上层是四类异构组合
（x86+DPU、RISC-V+NPU、x86+GPGPU）；再叠加设备虚拟化能力
（SR-IOV、vfio-user、virtio-nvme、virtio-GPGPU）。每一格都要有
“当前状态 + 缺口 + 阶段”，否则无法排期。

**执行约定**：本文件是平台/能力矩阵，不是新的执行队列；当前执行仍按
[[p0-dev-plan]] 与 [[simulator-platform-roadmap]] 的 P0。

**状态**：✅ 已支持；🟡 部分支持；❌ 未支持；📋 计划中。

## 已确认决策（2026-12-04）

- `riscv-irt` 是 `riscv-virt` 的笔误。
- “两款经典 CPU”指 **VisionFive 2 + K230** 两块经典板。
- DPU 的 virtio-net/blk 需要 **PF + VF**，即 **SR-IOV 是 DPU 的必需能力**。
- `virtio-nvme` 先不做（2026-12-05 决定；设计规范与实现都暂缓）。
- GPGPU 的“RISC-V 指令扩展”指**定制化 RVV（向量扩展）+ 私有指令
  扩展（custom opcodes）**，需要 RVV 基础实现、编译器/工具链和私有
  opcode 规范。
- `virtio-GPGPU` 的 ABI 仍待设计。
- GPGPU 的 RVV 子集按 [[rvv-gpgpu-isa-draft]] v0.1：**VLEN=256**、
  **私有 MMA 低精度（INT8/FP16/BF16 + FP32 累加）**、**hart-array**、
  **custom-0/1/2/3 分配**。
- **ARM 场景保留，但降为低优先级/客户触发**：冻结在当前 AArch64 功能级
  整数子集，只维护编译与 `arm_boot` 测试，不投入 F/D、MMU/Linux、
  虚拟化等新功能；有设计伙伴要求时再升级。

## 一、平台/场景矩阵

| 场景 | 现状 | 缺口 | 阶段 |
|---|---|---|---|
| RISC-V ISA（rv64imac / rv64-advanced） | ✅ | — | 已支持 |
| XuanTie C908（CPU 配置档） | ✅ | — | 已支持 |
| SiFive U74（CPU 配置档） | ✅ | — | 已支持 |
| VisionFive 2 经典板（U74） | 🟡 | 目前是 SoC 组合，不是完整板级（PMIC/USB/HDMI/以太网/GPIO/I2C/SPI） | P2 |
| K230 经典板（C908-full） | 🟡 | 同上 | P2 |
| riscv-virt 虚拟嵌入式 | ✅ | — | 已支持 |
| riscv-virt-advanced 虚拟 server | ✅ | — | 已支持 |
| x86 KVM + PCIe/root complex | ✅ | — | 已支持 |
| ARM（AArch64 功能级整数子集） | 🟡 | 无 F/D/NEON、Linux 启动栈、虚拟化；当前 EL1/GICv3/裸机 | P2+/客户触发 |
| x86-KVM + RISC-V DPU | 🟡 | DPU 的 virtio-net PF/VF + SR-IOV + guest 数据面 + D4 延迟/带宽/隔离证据（D1–D4）已通；virtio-blk VF、多队列、多 VF 场景、PCI 热插拔未做 | P1 |
| RISC-V + NPU 端侧 AI | 🟡 | riscv-virt MMIO NPU + Linux KMD/UMD/runtime + INT8 GEMM/softmax + 分析式性能模型/benchmark 已通；k230 板级接入、更多算子/编译器、DPU 联动未做 | P1 |
| x86-KVM + GPGPU（RISC-V 扩展） | 🟡 | 功能级 SIMT 原型；无 PCIe；**定制化 RVV + 私有 opcode**、工具链/软件栈未做 | 单独立项 |
| 多 VM / 多租户 | ❌ | VF 可先给宿主/容器；VF 直通 VM 需嵌套虚拟化（RISC-V H / x86 VMX） | P1/P2 |
| CXL / NUMA / 多 socket | 🟡 | 有 InterconnectBus 抽象；无 CXL/NUMA 模型与验证 | P2 |

## 二、设备/虚拟化能力

| 能力 | 现状 | 缺口 | 阶段 |
|---|---|---|---|
| virtio-blk | ✅ | — | 已支持 |
| virtio-net | ✅（x86/RISC-V virt） | DPU endpoint 上的 PF/VF virtio-net 与 guest 数据面（D3）已通；virtio-blk VF 未接 | P1（D4 证据） |
| virtio-console / rng | ✅ | — | 已支持 |
| virtio-nvme | ❌ | 暂不做（2026-12-05 决定；设计规范与实现均延后） | parked |
| virtio-GPGPU | ❌ | 新设计；命令 ABI/队列/内存/中断待定 | P2（先规范） |
| SR-IOV | 🟡 | D1 + D2 + D3 + D4：PF SR-IOV cap、VF BAR sizing、VF config/路由、FLR、PF/VF mailbox、guest 创建 VF、per-VF IOMMU/中断重映射与 VF DMA 隔离、virtio-net VF 数据面（in-tree virtio-pci/virtio-net、DHCP/ping）、VF 队列深度/延迟/带宽 benchmark 与隔离/FLR 证据；virtio-blk VF、多 VF/多队列、VF QoS 未做 | P1 |
| vfio-user | ❌ | 外部 VMM 接入、DMA map/unmap、IRQ、region | P2 |
| vhost-user / vDPA | 🟡 | M5-E2 是模拟器内 host Linux vDPA；无外部 VMM 消费者 | P2 |
| PCIe root complex / endpoint | ✅ | 多 function 已有；PF/VF 层次未建 | 已支持 |
| 完整 IOMMU/SMMU | 🟡 | E3 第一切片 + D2：per-device/per-VF domain、IOVA 权限/默认拒绝、checker 违例、FLR/域复位、VF DMA 翻译；virtio-iommu 已用统一模型；无 SMMU/ATS/PASID/两阶段翻译 | P1 |
| 中断重映射（MSI-X remap） | 🟡 | E3 + D2 + D3：core `(device, vector)` remap 表 + 屏蔽/失效，SoC PF/VF MSI-X remap/FLR；VF 的 MSI-X 已端到端投递到 guest（D3 virtio-net）；多 VM 投递待 P2 | P1 |
| PCI 热插拔 | ❌ | vfio-user/多租户需要 | P2 |

## 三、使能与验证能力（横向能力）

| 能力 | 现状 | 缺口 | 阶段 |
|---|---|---|---|
| 性能模型/时序/校准 | 🟡 | B3 `TimingModel`/`SyncBus`、NPU N4 分析式模型 + 确定性 benchmark、DPU D4 VF `NetTiming`（队列深度/延迟/带宽）+ 隔离/FLR 报告已落地；校准、DRAM 全链路与 RTL 对齐未做 | P1 |
| RVV / 向量 ISA | ❌ | CPU 无 V 扩展（`rv64gcv` 解析失败，C908 不含 Vector unit）；GPGPU 需要**定制化 RVV 子集 + 私有 opcode**，RVV 是其前置 | P1（GPGPU 前置） |
| 内存模型与一致性 | ❌ | x86 TSO vs RISC-V RVWMO、缓存一致性、DMA/IRQ 顺序、原子/屏障；DPU 共享窗口非一致 | P1 |
| 统一时间与因果 | 🟡 | 第一切片：统一时钟域（sim/mttcg/kvm_host/inner）、确定性 JSONL 时间线 + seed、SyncBus/Scheduler 确定性顺序、KVM/MTTCG/DPU 内外层桥接；DMA→IRQ→CPU 因果链、逐事件 trace、跨主机回放未做 | P1 |
| 软件栈与工具链 | 🟡 | 自定义 opcode/向量扩展的 LLVM/GCC；NPU 编译器/runtime/算子库；VFIO/UIO/accel 驱动框架；BSP/交叉工具链 | P1/P2 |
| 验证与可观测性 | 🟡 | checker v1（MemBus/IOMMU/IRQ/时序/DMA 规则、fail 模式）、NPU N4 + DPU D4 + checker + Spike 基线的统一 `test evidence` gate（JSON/Markdown + digest）、`test p1-closeout` 13 步全量矩阵、hetero guest 数据面门禁；结构化观测 API/MCP、因果 trace、条件断点、coverage/fuzzing、QEMU/RTL difftest、快照/fork/replay 未做 | P1 |
| 虚拟化与隔离 | ❌ | 嵌套虚拟化（RISC-V H/x86 VMX）、vIOMMU、中断重映射、ATS/PASID/ACS、热迁移、PCI 热插拔、多租户 QoS | P1/P2 |
| RAS 与安全 | ❌ | AER/ECC/错误注入、DMA 隔离、secure boot、TEE/attestation | P2 |
| 板级/BSP 与互连 | ❌/🟡 | 经典板 PMIC/boot media/pinmux/DT overlay/U-Boot/UEFI/RTOS；NoC/CXL/NUMA/QoS | P2 |
| 产品化与数据 | 🟡 | SDK/打包/CI/云编排/计量；模型/组件注册与版本兼容；AI benchmark/模型库/trace/校准数据 | P1/P2 |

## 四、阶段主线（以 [[simulator-platform-roadmap]] 为准）

> 本节只列 P1 主线和依赖；批次与日期以 roadmap 为准，不重复维护第二套。

### P0（进行中，不变）

- B1 fidelity 选择 + B2 事务/完成接口 + B3 TimingModel/SyncBus；
- GPGPU + DRAM 纵切；
- 详见 [[p0-dev-plan]]。

### P1（3–6 个月）——锚点 demo

**锚点**：RISC-V + NPU 跑通一个算子/小模型：
firmware → KMD → UMD → runtime → kernel 结果正确。

**三波推进**：

1. **使能层**：内存模型/一致性（TSO/RVWMO、DMA/IRQ 顺序、屏障）+
   统一时间/因果（KVM vs 模拟、MTTCG、内外层）+ 完整 IOMMU/中断重映射。
2. **两个 demo**：
   - RISC-V + NPU：NPU 功能模型 + firmware/KMD/UMD/runtime + 一个算子；
   - DPU PF/VF + SR-IOV：virtio-net/blk 按 PF+VF 建模，VF BAR/FLR/
     mailbox/per-VF IOMMU。
3. **证明层**：验证与可观测性 v0（结构化观测/checker/benchmark）+
   DRAM/NPU 性能模型。

**出口标准**：

- NPU demo 端到端跑通，功能与标量 golden 一致；
- DPU PF/VF 能创建 VF、VF 驱动 probe、数据面 round-trip；
- checker 拦截基础违例，benchmark 有基线，性能模型给出可解释延迟。

### GPGPU / RVV（parked，独立立项）

- 不作为 P1 主线；只有 GPGPU 立项后才启动 RVV 基础子集与 Xgpu。
- 规范草案见 [[rvv-gpgpu-isa-draft]]，不占 P1 人力。

### 依赖关系

- 内存模型/统一时间 → NPU/DPU/VF 的正确性；
- 完整 IOMMU/中断重映射 → DPU PF/VF + SR-IOV；
- NPU 模型 → 软件栈 → benchmark；
- 验证/性能模型 → 两个 demo 的验收；
- RVV → GPGPU（parked，不阻塞 P1）。

### P2（6–12 个月，建议）

- vfio-user 实现、virtio-GPGPU（先定 ABI 再实现）；virtio-nvme 暂缓（2026-12-05 决定）；
- 虚拟化/隔离：嵌套虚拟化（RISC-V H/x86 VMX）、vIOMMU、ATS/PASID、
  热迁移、PCI 热插拔、多租户 QoS；
- 经典板级/BSP：VisionFive 2 / K230 外设、boot media、PMIC、pinmux、
  DT overlay、U-Boot/UEFI/RTOS；
- 互连/QoS：NoC、CXL、NUMA、多 socket；
- RAS/安全：AER/ECC/错误注入、DMA 隔离、secure boot、TEE/attestation；
- 产品化/数据：SDK/打包/CI/云编排/计量、模型注册、AI benchmark/模型库/
  trace/校准数据；
- **ARM 升级仅在客户/设计伙伴要求时启动**（F/D、MMU/Linux、GICv3/virt、
  DT/ACPI）；否则维持当前功能级子集。

## 五、优先级判断

- **P1 锚点：RISC-V + NPU 全栈**（firmware → KMD → UMD → runtime →
  一个算子）；DPU PF/VF + SR-IOV 是第二个 demo。
- **Beachhead 1：RISC-V virt + DPU**（现有优势，最快可交付）；DPU 的
  PF/VF + SR-IOV 是 P1 硬需求。
- **Beachhead 2：RISC-V + NPU**（AI 客户软件栈最真实）。
- x86-KVM + DPU 已有基础，补 virtio-net PF/VF 即可。
- **GPGPU 最难且最不标准**：parked，独立立项；RVV 只在立项后启动，
  不进 P1 主线。
- vfio-user、CXL/NUMA、经典板级是“客户触发”项；SR-IOV 已因 DPU
  升级为 P1，不再是可选项。

## 六、待确认

1. `virtio-GPGPU` 的命令 ABI、队列、内存和中断模型怎么定？
2. DPU 的 VF 消费者是谁：宿主用户态/容器，还是模拟器内的 VM？后者
   需要先补嵌套虚拟化。
3. `virtio-nvme`：已决定暂缓（2026-12-05），设计规范与实现都不在 P1/P2 计划内。
4. NPU 软件栈先做哪几层：firmware/KMD/UMD/runtime/编译器/算子。
5. `xgpu.mma` 的舍入/饱和/NaN/次正规语义与 `tensor_cfg` 位布局
   （草案 S0 冻结）。
6. kernel ABI 与 global/shared/DMA 的 fence 语义（草案第 4.5/5.3 节）。
7. 经典板是 SoC 级还是完整板级（外设范围）。

## 相关

- [[p0-dev-plan]] — 当前执行计划
- [[rvv-gpgpu-isa-draft]] — GPGPU RVV + 私有 opcode 草案
- [[simulator-platform-roadmap]] — P0/P1/P2 与技术路线
- [[current-plan]] — 当前状态
- [[strategy]] — parked 产品/商业策略
- [[hetero-riscv-soc]] — DPU 实现参考
