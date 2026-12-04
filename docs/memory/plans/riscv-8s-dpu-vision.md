---
name: riscv-8s-dpu-vision
description: 2026-12-04 方向备忘：新计算平台——CPU 微架构融合 GPGPU 并行（8S 为 scale-out 形态）+ 集成 DPU；执行模型、关键约束、分阶段路径与 RhetSim 验证
status: parked
metadata:
  type: project
---

# 新计算平台：CPU 融合 GPGPU 并行 + 集成 DPU（方向备忘，8S 为 scale-out 形态）

> 状态：**parked（讨论中的产品设想，不是已立项决策）**。不启动硅相关
> 工作；仅在需要多 VM / 多 socket Agent 混跑场景时作为输入。2026-12-04
> 由一次产品/架构讨论整理而成，保留结论、约束和待验证假设，不复述原文。

## 定位

用"CPU 架构原生隐式并行 + 统一地址空间 + 原生虚拟化"替代
"CPU + 独立 GPU"的异构设备模型，面向 **Agent / 在线推理 / 私有
多租户部署** 的细分市场；不碰大规模预训练，不追求替代 8 卡训练机。

## 定义：新计算平台，融合是核心，8S 是形态

- 这不是一颗 CPU，而是一个**新计算平台**：硬件（融合 CPU/并行阵列/
  DPU）+ 编译器/runtime/OS + 场景软件栈 + 工具链/证据。
- 新计算平台的核心 = **CPU 微架构原生融合 GPGPU 并行执行**，不是
  “CPU + 外挂加速器”，也不是“CPU 加向量指令”。
- 计算单元是 CPU 体系内的一部分：共享统一地址空间、统一一致性域；
  没有独立显存、没有跨设备 IO。
- 计算提交/分片/同步/结果回收不再走驱动/runtime/CUDA，而是 CPU
  硬件调度语义；编程模型看起来像普通 CPU 程序。
- 编译器仍负责算子切分、依赖分析；硬件负责把并行摊开。
- **8-Socket 是这个架构的 scale-out 形态**；单 socket/芯粒同样成立。
- ISA 仍是 RISC-V：定制 RVV + 私有 opcode（见 [[rvv-gpgpu-isa-draft]]）。

## 平台形态（设想）

- 8-Socket RISC-V 服务器：每 socket = 通用核簇 + 内置隐式并行计算
  阵列 + 片上 SRAM；无独立 GPU、无 NVLink、无显存。这是 scale-out
  形态；单 socket/芯粒同样成立，v0.1 可先做小形态。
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

## 执行模型

| 维度 | 设计 |
|---|---|
| 地址空间 | 统一虚拟/物理地址；CPU 核、计算阵列、DPU 共享；无显存 |
| 一致性 | 通用核强一致域 + 计算阵列宽松域；显式 fence/barrier；8S 跨 socket 一致是最大硬件坎 |
| 调度 | 硬件任务队列/描述符环；软件可编程；编译器做切分/依赖分析 |
| 并行 | SIMT/向量/张量；RVV + 私有 opcode；warp/block/barrier 语义 |
| 虚拟化 | RISC-V H + IOMMU + 中断重映射 + SR-IOV/virtio；每 VM/Agent 隔离 |
| 设备 | 集成 DPU：virtio-net/blk 默认，NVMe/vDPA 性能档；无独立 GPU |

## 历史视角：硬件卸载的趋势

计算机发展的一条主线是“把稳定、重复、标准化的软件功能下沉到硬件”：

| 卸载 | 从软件到硬件 |
|---|---|
| 图形管线 | 软件渲染 → GPU |
| 虚拟化 | 软件模拟 → VT-x/AMD-V |
| IO 虚拟化 | 软件 virtio → DPU/vDPA/SR-IOV |
| 网络/存储协议 | 软件栈 → checksum/TSO/RSS/NVMe |
| 加解密/压缩 | 软件库 → 专用引擎 |
| **GPGPU 执行模型** | **CUDA runtime/调度 → CPU 融合的并行执行** |

### 能卸载什么、不能卸载什么

| 层 | 能否卸载 | 说明 |
|---|---|---|
| GPGPU 执行模型（SIMT/warp/tensor） | ✅ 部分 | 硬件并行阵列、张量单元 |
| 调度/同步/内存管理 | ✅ 部分 | 硬件队列、统一地址空间、coherency |
| 固定功能算子 | ✅ | 矩阵乘加、卷积、激活 |
| 编译器/图优化/算子融合 | ❌ 主要靠软件 | CUDA 编译器、TVM/MLIR |
| 框架/模型语义/动态形状 | ❌ 软件 | PyTorch/ONNX runtime |
| 工具链/调试/profiling | ❌ 软件 | profiler、checker |

**结论**：卸载的是执行模型/调度/内存/固定功能，不是整个 CUDA
软件生态；CUDA 的编译器、图优化、算子库、工具链仍需软件层。

### 历史成功/失败的条件

成功案例（GPU、VT-x、DPU/virtio）都有：

1. 标准接口（OpenGL/DirectX、VT-x、virtio、PCIe）；
2. 稳定负载（图形、虚拟化、网络协议语义变化慢）；
3. 生态跟上（驱动、编译器、库、开发者）。

失败案例（Cell、Larrabee、Xeon Phi）通常缺一条：编程模型太复杂、
生态没起来、性能不够。

### 这个新计算平台在趋势中的位置

- 方向符合硬件卸载规律：把 GPGPU 执行模型下沉到 CPU；
- 形态更可能是混合：CPU 内建并行单元 + 更薄的 runtime/编译器；
  CUDA 的部分能力被硬件吸收，但软件栈仍在；
- 赢家不一定是第一个做出芯片的人，而是定义“新计算平台”标准并拿到
  生态的人；
- 因此除了芯片，还必须定义：RISC-V 扩展/ABI、编译器约定、runtime
  接口、场景 SDK；否则生态碎片化。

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

## 分阶段路径

1. **仿真参考实现**：RhetSim 里做单 socket/tile 的融合架构——统一
   地址空间、硬件调度、RVV/私有 opcode、DPU/virtio。
2. **Agent 负载 benchmark**：和独立 GPU/A100 推理集群比延迟、抖动、
   TCO，证明 measurable 优势。
3. **RTL/FPGA 原型**：并行阵列 + CPU 接口，不是完整 8S。
4. **lead customer / co-design**：Agent 推理服务商、云、芯片公司。
5. **单 Socket/芯粒产品**，再扩到 8-Socket。

## 推出条件（“适当的时机”）

至少满足 4 条：

- 平台定位：硬件 + 编译器/runtime/OS + 场景软件栈 + 工具链，不是单一芯片；
- 仿真/原型在目标负载上有 measurable 优势（延迟/抖动/TCO）；
- 有 lead customer / co-design 伙伴；
- 有硅团队 + EDA/foundry/封装 + 资金；
- 有软件生态承诺（Linux/KVM、toolchain、驱动、runtime）；
- 有窄 beachhead（Agent 推理/私有部署），不是通用 CPU；
- 平台业务有现金流/设计伙伴，能支撑长周期。

## 待验证假设 / 下一步

1. 在 RhetSim 里搭简化的多 socket / 多 VM Agent 混跑场景，量化
   "统一地址空间 + 无设备边界"相对独立加速卡的实际收益。
2. 定义集成 DPU 的默认设备契约（virtio 兼容面 + vDPA 数据面 +
   NVMe 性能档）和每 VM 隔离模型。
3. 评估 8S 一致性的替代方案（分区/宽松域）对 Agent 负载的影响，
   再决定是否需要自研全局一致性 fabric。
4. 单 socket/tile 融合原型的 benchmark：和独立 GPU/A100 推理集群
   比延迟、抖动、TCO，证明 measurable 优势。

## 相关

- [[strategy]] — parked 产品与商业策略
- [[hetero-riscv-soc]] — M1–M5E2 DPU/virtio/vDPA 实现
- [[hetero-soc-instance]] — x86-kvm-dpu 实例
- [[simulator-platform-roadmap]] — 组件契约与保真等级
- [[rvv-gpgpu-isa-draft]] — GPGPU 的 RVV + 私有 opcode 草案
- [[x86-kvm]] — 外层 KVM/OVMF/virtio 能力
- [[current-plan]] — 当前基线
