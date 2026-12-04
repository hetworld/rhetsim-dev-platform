---
name: riscv-8s-dpu-vision
description: 2026-12-04 方向备忘：RISC-V 8-Socket 同构隐式并行 + 集成 DPU 的产品设想、关键约束与 RhetSim 验证路径
status: parked
metadata:
  type: project
---

# RISC-V 8-Socket 同构算力 + 集成 DPU（方向备忘）

> 状态：**parked（讨论中的产品设想，不是已立项决策）**。不启动硅相关
> 工作；仅在需要多 VM / 多 socket Agent 混跑场景时作为输入。2026-12-04
> 由一次产品/架构讨论整理而成，保留结论、约束和待验证假设，不复述原文。

## 定位

用"CPU 架构原生隐式并行 + 统一地址空间 + 原生虚拟化"替代
"CPU + 独立 GPU"的异构设备模型，面向 **Agent / 在线推理 / 私有
多租户部署** 的细分市场；不碰大规模预训练，不追求替代 8 卡训练机。

## 产品形态（设想）

- 8-Socket RISC-V 服务器：每 socket = 通用核簇 + 内置隐式并行计算
  阵列 + 片上 SRAM；无独立 GPU、无 NVLink、无显存。
- 计算提交/数据搬移/同步/结果回收不再是跨设备 IO，而是 CPU 硬件
  调度语义；程序员看到的仍是普通 CPU 程序。
- **集成 DPU**：guest 默认设备为 virtio-net、virtio-blk（性能档用
  NVMe），负责网络/存储数据面、IOMMU 隔离、QoS、迁移脏页。
- 原生虚拟化做多 Agent 隔离：KVM/容器边界即 Agent 边界，不需要
  vGPU/MIG/显存分片。

## 三个核心主张

1. **真异构 → 同构大一统**：把 CUDA 隐藏的跨设备 IO 边界摊进 CPU
   架构，统一地址空间和编程模型，消除驱动/runtime/拷贝/同步分层。
2. **性能模型可替换**：功能模型与性能模型同一槽位互换，仿真先行，
   对应 RhetSim 的 L0–L5 保真等级。
3. **全链软件**：firmware → kmd → umd → runtime → AI 编译器 → 模型
   全栈自控，RISC-V 自定义扩展 + LLVM 定制通道，不背 CUDA 兼容包袱。

## 关键约束（必须验证，决定成败）

1. **8-Socket 缓存一致性是最大硬件坎**：RISC-V 没有标准化多 socket
   一致性协议，8 路 mesh 需自研，延迟/功耗/面积非线性上升。现实折中
   是"局部强一致 + 计算阵列宽松一致性域"或按 socket 分区，而非全局
   强一致。
2. **内存带宽墙**：无 HBM、纯 DDR5 时，长上下文/高并发推理的 KV
   Cache 带宽会先撞墙；片上 SRAM 规模与成本是核心取舍。
3. **硬件调度 vs 编译器**：算子切分、依赖分析仍由编译器完成；硬件
   调度下沉会固化策略、迭代变慢，队列/描述符环必须保留软件可编程性。
4. **软件生态是最大成本项**：RISC-V 的 PyTorch/推理栈/profiler/K8s
   适配远弱于 x86/CUDA；"生态都适配好"是投入目标，不是前提。
5. **成本数字只作目标值**：~100 万整机是量产 BOM 目标，不含 NRE、
   掩膜、良率、软件生态；首代样机 130 万+ 都算乐观。
6. **术语**：没有 "virtio-nvme" 标准；virtio 是 guest ABI，硬件实现
   走 vDPA；存储三选一为 virtio-blk（简单）/ virtio-scsi（功能多）/
   NVMe 控制器（原生语义、性能档）。

## 市场边界

- **主力**：Agent 平台、企业知识库/代码智能体、多模型混部、私有
  部署、低延迟交互、无 CUDA 专家团队的研发组织。
- **不换**：纯预训练、大规模离线微调、极致吞吐算力农场。
- **竞争对手**：全新/二手 A100 推理集群、国产 NPU、CXL 内存池 +
  推理卡；差异化是统一地址空间、原生虚拟化隔离、低抖动、运维简单，
  不是峰值 TFLOPS。

## 与 RhetSim 的关系

- DPU + virtio 部分已被 M5 系列验证：virtio-blk/net/console/rng、
  virtio-iommu/VIOT、host vDPA、inner Linux service，以及
  x86-kvm-dpu 实例的外层 KVM + 内层 RISC-V DPU 形态。见
  [[hetero-riscv-soc]]、[[hetero-soc-instance]]。
- 8S 拓扑、集成 DPU、多 VM Agent 混跑都可以先仿真验证，不需要等硅；
  [[simulator-platform-roadmap]] 的组件契约、事务/完成接口、
  L0–L5 保真等级正是"先模拟、再流片"的基础设施。
- 上次定位的"硅前全栈平台"在此语境下是该产品线的验证载体。

## 待验证假设 / 下一步

1. 在 RhetSim 里搭简化的多 socket / 多 VM Agent 混跑场景，量化
   "统一地址空间 + 无设备边界"相对独立加速卡的实际收益。
2. 定义集成 DPU 的默认设备契约（virtio 兼容面 + vDPA 数据面 +
   NVMe 性能档）和每 VM 隔离模型。
3. 评估 8S 一致性的替代方案（分区/宽松域）对 Agent 负载的影响，
   再决定是否需要自研全局一致性 fabric。

## 相关

- [[strategy]] — parked 产品与商业策略
- [[hetero-riscv-soc]] — M1–M5E2 DPU/virtio/vDPA 实现
- [[hetero-soc-instance]] — x86-kvm-dpu 实例
- [[simulator-platform-roadmap]] — 组件契约与保真等级
- [[x86-kvm]] — 外层 KVM/OVMF/virtio 能力
- [[current-plan]] — 当前基线
