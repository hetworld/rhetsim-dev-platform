---
name: p1-dev-plan
description: P1 开发计划（草案）：RISC-V+NPU 全栈锚点、DPU PF/VF+SR-IOV、使能层与证据层
status: active
metadata:
  type: project
---

# P1 开发计划（2026-12-04，决策已确认）

**目标**：从 P0 的“积木可换”推进到**一个真实场景闭环**：

1. **锚点：RISC-V + NPU 全栈**——firmware → KMD → UMD → runtime → 一个算子，
   功能结果与标量 golden 一致，并给出可解释的性能证据；
2. **第二 demo：DPU PF/VF + SR-IOV**——PF 创建 VF、VF 驱动 probe、数据面
   round-trip、per-VF 隔离；
3. **使能层**：内存序、统一时间/因果、完整 IOMMU/中断重映射；
4. **证据层**：checker v1、benchmark v0、DRAM/NPU 性能模型、可复现报告。

P1 出口标准与平台矩阵见 [[platform-support-plan]]；技术背景见
[[simulator-platform-roadmap]]；当前状态见 [[current-plan]]。

> 状态：**active**（2026-12-04 决策确认）。执行顺序按 E → N / D → P，
> N1 的 ABI 可以在 E1 期间并行启动。

## P1 范围与非目标

**做**：

- 一个 NPU 功能模型 + ABI + Linux 固件/驱动/UMD/runtime + INT8 GEMM；
  NPU 先作为 `riscv-virt` 的 MMIO platform device，`k230` 是 NPU 参考板；
- 一个 DPU PF/VF + SR-IOV 数据面 demo（单 PF、少量 VF、宿主/容器消费者）；
- 支撑两个 demo 的内存序、统一时间、IOMMU/中断重映射；
- checker/benchmark/性能模型与证据报告。

**不做**（明确排除）：

- RVV/GPGPU/8S（parked，等立项）；
- 完整缓存一致性协议；只做总线级内存序与 DMA/IRQ 可见性；
- 嵌套虚拟化、VF 直通 VM（P2）；P1 的 VF 消费者是宿主用户态/容器；
- vfio-user、CXL/NUMA、经典板级 BSP、ARM 升级、热迁移；
- virtio-nvme（连设计规范也暂缓；2026-12-05 决定先不做）。
- LLM/MCP/云/多租户（P2）；
- 完整 SR-IOV QoS/大规模 VF；P1 只做单 PF + 1–4 VF。

## 总体节奏

```text
E 使能层（6 周）
  → N NPU 锚点（12 周，E 后半段开始并行）
  → D DPU PF/VF（8–10 周，E3 完成后开始）
  → P 证据层 + 收口（最后 4 周）
```

单人约 **22–24 周**；若 NPU 软件栈或 SR-IOV 有伙伴/外包，可压到 16–18 周。

## E. 使能层（第 1–6 周）

### E1 内存序模型（2 周）

> 状态（2026-12-04）：第一切片完成（`1277bb7`）——`MemoryModel`（TSO/RVWMO）、
> `FenceKind`、`MemBus` fence 契约、DMA 完成对 IRQ 的可见性、store-buffer
> litmus；CPU 级完整 litmus 与更多 fence 语义待后续。

- `rhetsim-core` 增加 `MemoryModel`（TSO / RVWMO）与 fence/barrier 语义；
- DMA 完成、IRQ 投递、CPU 访问之间的可见性规则；
- 用 litmus 风格测试覆盖 x86 TSO 与 RISC-V RVWMO 的关键差异；
- **验收**：TSO/RVWMO litmus 通过；DMA 完成对 IRQ handler 可见；
  P0 全部测试不回归。
- 触点：`crates/rhetsim-core/src/mem.rs`、`bus/mem_bus.rs`、DMA/GPGPU 事务路径。

### E2 统一时间与因果（2 周）

> 状态（2026-12-05）：**第一切片完成**（`a62048d`）。统一时钟域
> （`sim`/`mttcg`/`kvm_host`/`inner`）、`HostTimeBridge`、确定性 JSONL 时间线
> （canonical/observed、cause、digest）与 `--timeline`/`--seed`；SyncBus 参与者
> 按插入顺序通知并拒绝倒流，Scheduler 两种模式维护统一时间；KVM 宿主映射、
> MTTCG 时钟事件、DPU 内外层采样接入。两次启动 digest 一致、前后层时间单调；
> 详见 [[e2-unified-time]]。DMA→IRQ→CPU 因果链与更细粒度事件留待 E1/E3。

- 统一虚拟时钟：KVM 宿主时间 ↔ 模拟时间、MTTCG、DPU 内外层；
- SyncBus 跨内/外层桥接，事件顺序与因果关系可观测；
- 确定性回放种子与时间线记录；
- **验收**：KVM + 模拟设备的事件顺序确定性；内外层时间单调；
  同一输入重放结果一致。
- 触点：`rhetsim-runtime/src/scheduler.rs`、`bus/sync_bus.rs`、x86 KVM 时间源。

### E3 IOMMU + 中断重映射 v1（2 周）

> 状态（2026-12-05）：**第一切片完成**（`a98c3d2`）。core `Iommu` 提供
> per-device domain、读写权限、默认拒绝、unmap 拆分、FLR/域复位与
> `iommu_*` checker 违例；`IrqRemapTable` 提供 `(device, vector)` 重映射、
> 屏蔽与按设备失效。x86 virtio-iommu 的 `IovaMap` 已改用该模型（per-endpoint
> domain 不变）；SoC MSI-X 支持主机侧 remap 与 FLR 失效（remap 表存在时覆盖
> guest 表）。Virtio/iommu 的 per-VF domain 与 SR-IOV 在 D1/D2 复用。
> 详见 [[e3-iommu-irq]]。

- 现有 IOMMU-lite 扩展为 per-VF domain；
- MSI-X remap table；FLR 时失效对应 domain/中断；
- **验收**：VF DMA 只能访问自己的 domain；重映射中断到达正确 VF；
  负向测试（越权 DMA/错误 vector）被 checker 拦截。
- 触点：`components/bus/rhetsim-bus-pci`、`rhetsim-accel-dpu`、
  `rhetsim-intc-*`、checker。

## N. NPU 锚点（第 5–16 周）

### N1 NPU ABI + 功能模型（3 周）

> 状态（2026-12-04）：功能模型完成（`3b5586e`）——MMIO 寄存器、64 B
> 描述符队列、INT8 GEMM、softmax、completion/IRQ、错误路径；ABI v0.1
> 草案 [[npu-abi]] 已按 A||B 布局更新，待评审冻结。

- 新组件 `components/accel/rhetsim-accel-npu`，先作为 `riscv-virt` 的
  MMIO platform device；`k230`（C908-full）是 NPU 参考板，后续把同一
  ABI/设备树节点接入 k230 composition；P1 不做 PCIe NPU。
  - MMIO 寄存器：控制、状态、队列基址/深度、中断；
  - 命令环/描述符：kernel 描述、输入/输出地址、形状、dtype、完成状态；
  - 本地 SRAM + DMA + MAC 阵列（INT8 GEMM；FP16 可选）；
  - IRQ 完成通知，错误码与超时。
- ABI 文档：[[npu-abi]]（v0.1 草案），寄存器/队列/描述符/错误码/版本，
  确认后冻结 v0.1；
- **验收**：bare-metal 测试提交 GEMM，结果与标量 golden 一致；
  DMA/IRQ/错误路径通过。
- 触点：新 crate、`platforms/reference/embedded/riscv-virt`（DT 节点）。

### N2 NPU Linux 固件 + KMD（3 周）

> 状态（2026-12-05）：**N2 完成**。平台侧集成（`1db94e8`）——`riscv-virt`
> SoC MMIO 窗口/PLIC line 11/DT 节点、CLI 组件注册、`RealizeCtx` MemBus
> 注入、Realizer GEMM 测试通过；KMD/UAPI（`software/npu/`）落地；
> module-enabled guest kernel（`CONFIG_MODULES` + devtmpfs）与 NPU initramfs
> overlay 打通，guest 加载 `npu.ko` 后 probe 成功，`NPU_IOC_QUERY` 返回
> `version=00010000 caps=00004005`；`./run.sh test npu` 作为回归门禁。

- 固件从 Linux 侧开始：不做裸机/RTOS MCU 固件；先定义 Linux firmware/KMD
  接口（队列初始化、doorbell、完成回收、固件加载/版本），在 Linux 下实现
  最小 firmware 服务；
- KMD：platform driver、probe、ioctl（submit/wait）、mmap（SRAM/DMA）、IRQ、
  sysfs/debugfs 状态；
- 设备树节点与 `compatible` 字符串；
- **验收**：`riscv-virt` Linux 启动后驱动 probe；用户态可打开设备并提交；
  `dmesg`/debugfs 能看到队列状态。
- 触点：`software/npu/`（平台侧夹具）、`env/instances/riscv-virt`、
  `env/patches/`。

### N3 UMD + runtime + 算子（3 周）

> 状态（2026-12-05）：**完成**。KMD 增加 `NPU_IOC_ALLOC`/`NPU_IOC_FREE`
> 和 16×64 KiB DMA arena 的 mmap；UMD 提供 open/alloc/free/submit/wait；
> guest 测试 `RHETSIM_NPU_GEMM_OK` + `RHETSIM_NPU_SOFTMAX_OK`；
> `./run.sh test npu` 覆盖 probe/QUERY/GEMM/softmax。

- 用户态库：open/ioctl/mmap/submit/wait/错误处理；
- runtime：buffer 分配、kernel 参数、同步；
- 第一个算子：INT8 GEMM（M/N/K 可配）；第二个算子（stretch）：softmax；
- 测试程序：加载输入、提交、校验输出；
- **验收**：端到端跑通 GEMM，结果与标量 golden 一致；错误码可读；
  UMD/runtime 不依赖模拟器内部头文件（只依赖 ABI）。
- 触点：`software/npu/`、SDK 侧 consumer 示例（后续进
  `rhetsim-software-dev-platform`）。

### N4 NPU 性能模型 + benchmark（2 周）

> 状态（2026-12-05）：**完成**（`a928a73`）。分析式模型（MAC 发射、SRAM/DMA
> 带宽与延迟、启动/完成开销、队列深度）与只读指标寄存器 0x040–0x097 落地；
> `fast/balanced/accurate` 通过 CLI/manifest fidelity 选择；3 个 GEMM 尺寸 +
> softmax 在 L0/L2/L3 下结果与标量 golden 一致，延迟分解逐项可复算；
> `./run.sh test npu-bench` 生成确定性 JSON + Markdown 报告。

- 分析式模型：MAC 吞吐、SRAM/DMA 带宽、队列深度、启动/完成开销；
- 与功能模型共用 kernel 结果；`fast/balanced/accurate` 改变时间；
- benchmark：2–3 个 GEMM 尺寸 + softmax，记录延迟/吞吐/假设；
- **验收**：L0 与 L2/L3 结果一致；延迟分解可解释；报告可复现。
- 触点：`rhetsim-accel-npu`、`rhetsim-runtime/tests/`、benchmark harness。

## D. DPU PF/VF + SR-IOV（第 13–22 周）

### D1 PF/VF 配置空间 + SR-IOV（3 周）

> 状态（2026-12-05）：**第一切片完成**（`a6a0adf`）。`PciConfig` 4 KiB +
> SR-IOV Extended Capability（NumVFs/VF Enable/VF BAR/Page Size）；per-VF
> type-0 配置视图与 PciHost VF 路由；VF FLR（清 command + 失效 E3 remap）；
> SoC 默认 1 VF（offset/stride 2/2 避开 virtio-blk 的 function 1）与
> PF/VF mailbox（PING/QUERY/RESET）。guest 场景通过 `sriov_numvfs=1` 创建
> `0000:04:00.2`；hetero 四场景通过。详见 [[d1-sriov]]。

- PF 的 SR-IOV Extended Capability、VF BAR、VF Enable、VF Migration 状态；
- VF config space、FLR、PF/VF mailbox（最小命令集）；
- 单 PF + 1–4 VF；
- **验收**：guest 枚举 PF，创建 VF；VF 配置空间可读写；FLR 复位 VF；
  mailbox 往返成功。
- 触点：`components/accel/rhetsim-accel-dpu`、`components/bus/rhetsim-bus-pci`。

### D2 per-VF IOMMU + 中断重映射（2 周）

> 状态（2026-12-05）：**第一切片完成**（`8da9fbd`）。每个 VF 私有 IOMMU
> domain（默认拒绝、checker 违例）、`submit_vf_dma` 翻译路径、
> `program_vf_irq`/`raise_vf_msi` per-VF remap；VF FLR 只清理自己的 domain/
> remap，PF FLR 复位所有 VF。VF MMIO 数据面留到 D3。详见 [[d2-vf-iommu]]。

- 复用 E3：每 VF 一个 domain，VF DMA 隔离；
- MSI-X 重映射到正确 VF/vector；FLR 清理；
- **验收**：VF DMA 越权被拦截；中断只到目标 VF；checker 报告违例。
- 触点：D1 + E3。

### D3 virtio-net/blk PF/VF 数据面（4 周）

> 状态（2026-12-05）：**第一切片完成**（`f1bdd9c`）。VF 变为现代 virtio-pci
> 网络函数（`VfNetConfig` + per-VF `VirtioPci`/`VirtioNet`）：VF config/MMIO
> 委托、BAR aperture 在 `PciHost` 路由、FLR 0xa8 复位 virtio 状态并清理
> D2 domain/IRQ。PF 采用 virtio vendor `0x1af4`（Linux 由 PF 继承 VF
> vendor），VF device ID `0x1041`，in-tree `virtio-pci`/`virtio-net` 直接
> probe；manifest `riscv_soc_vf_net` 选择 backend。guest `sriov` 场景：
> VF driver `virtio-pci`、`eth0` + MAC、DHCP 和 ping 10.0.2.2 通过，
> PF mailbox `QUERY` 经新增 `vf_status` sysfs 返回 `num_vfs=1 enabled=1`。
> 详见 [[d3-virtio-net]]。多 VF 场景、VF 队列接入 IOMMU 与 D4 benchmark 留待
> 后续。

- PF 控制队列 + VF 数据队列；virtio-net 与 virtio-blk 二选一先做
  （建议 **virtio-net**，数据面更容易观测）；
- guest VF 驱动 probe，PF mailbox 配置；
- 数据面 round-trip（ping/HTTP 或 blk read/write）；
- **验收**：VF 驱动 probe；数据面 round-trip 正确；PF 控制面可查询 VF 状态。
- 触点：`rhetsim-virtio-net` / `rhetsim-virtio-blk`、SoC endpoint、guest 驱动。

### D4 DPU benchmark/evidence（1 周）

> 状态（2026-12-05）：**第一切片完成**（`ed2f96e`）。`VirtioBackend` 增加可选
> `BackendStats` 计数器，`VirtioNet` 统计 TX/RX frames/bytes，SoC 暴露
> `vf_net_stats(vf)`；`NetTiming` 分析式模型（10 Gb/s、120 ns/帧、500 ns/kick，
> balanced 重叠 / accurate 串行）。benchmark 用 loopback 后端驱动 VF 的
> virtio-pci common config + split virtqueue，扫 64/512/1514 B × 深度
> 1/8/32/64 × 8 batch，fast/balanced/accurate 结果计数一致、accurate ≥
> balanced；同一报告含 VF0/VF1 IOMMU 隔离、跨 VF DMA 拒绝、VF0 FLR 清理与
> VF1 存活（预期违例 2、unexplained 0）。`./run.sh test dpu-bench` 生成
> JSON + Markdown。详见 [[d4-dpu-benchmark]]。

- 队列深度/延迟/带宽 benchmark；VF 隔离与 FLR 证据；
- **验收**：报告含延迟/带宽/假设；checker 无未解释违例。

## P. 证据层与收口（第 21–24 周）

### P1 Checker v1 + benchmark v0（2 周）

> 状态（2026-12-05）：**完成**（`7ac51b5`）。checker 扩展到 DMA（8 条规则，
> 旁路记录、不改变状态码）和时序（`timing_backwards`），新增
> `ViolationSummary`；`checker_v1` 证据测试覆盖 MemBus/IOMMU/IRQ/时序/DMA
> 共 18 个 case（fail 模式断言拒绝）。`./run.sh test evidence` 统一 gate
> 合并 checker v1 + NPU N4 + DPU D4，`--with-difftest` 加 P0 Spike 基线
> 167/171，`--full` 再加 workspace tests；输出
> `<instance>/logs/p1-evidence/p1-evidence.{json,md}`（commits、gate 状态、
> assumptions、FNV-1a digest）。`--full` 五个 gate 全通过。详见
> [[p1-checker-benchmark]]。P2 收口的全量矩阵与 P1 报告待做。

- checker 扩展到 DMA/IOMMU/时序规则；
- benchmark harness：NPU GEMM/softmax + DPU 数据面，JSON + Markdown 报告；
- 与 P0 的 C3/E1 基线合并为统一 gate；
- **验收**：基础违例可拦截；benchmark 有基线；报告可复现。

### P2 P1 收口（2 周）

> 状态（2026-12-05）：**完成**（rhetsim `7ac51b5`）。新增
> `./run.sh test p1-closeout`：13 步全量矩阵全绿——verify-lock、
> clippy/fmt、workspace tests、riscv-virt + advanced 构建/启动、boot matrix
> 四 profile、x86 smoke、hetero 四场景、NPU、evidence（checker v1 + NPU N4
> + DPU D4 + Spike 167/171）。收口修复：NPU initramfs 标记改为仅在有
> `/dev/npu0` 时输出，custom golden 加入 NPU 行；其余 profile golden 不变。
> P1 exit 四项验收均有证据；报告在 `<instance>/logs/p1-closeout/`
> （JSON/Markdown + 每步日志 + digest）。详见 [[p1-closeout]]。收口后已完成
> `rhetsim-accel-riscv-soc` → `rhetsim-accel-dpu` 重命名（`9971c00`），
> 公开类型与 guest ABI 不变。

- 全量验证矩阵：workspace tests/clippy/fmt、riscv-virt + advanced 启动、
  x86 smoke、hetero-soc、NPU demo、DPU VF demo、boot matrix；
- 文档、pin、P1 报告；
- **验收（P1 exit）**：
  1. NPU 全栈 demo 端到端跑通，结果与标量 golden 一致；
  2. DPU PF/VF 能创建 VF、VF 驱动 probe、数据面 round-trip；
  3. checker 拦截基础违例，benchmark 有基线，性能模型给出可解释延迟；
  4. 所有 run 有 manifest、日志、证据，可复现。

## 依赖关系

```text
E1 内存序 ─┐
E2 统一时间 ─┼→ N2/N3 正确性、D2/D3 隔离与因果
E3 IOMMU/中断重映射 ─┴→ D1 → D2 → D3
N1 → N2 → N3 → N4
P1 checker/benchmark → N4/D4/P2 验收
```

- E3 必须先于 D1/D2；
- N1 的 ABI 冻结后才能写 KMD/UMD；
- N4 可以并行于 N3 后段；
- D 线不阻塞 N 线，但共用 E3/checker。

## 里程碑

| 里程碑 | 时间 | 内容 |
|---|---|---|
| M1 使能基线 | 第 6 周 | 内存序、统一时间、IOMMU/中断重映射 v1 通过测试 |
| M2 NPU 驱动可用 | 第 12 周 | Linux probe、用户态提交、队列状态可见 |
| M3 NPU 全栈 demo | 第 16 周 | GEMM 端到端 + 性能报告 |
| M4 DPU VF demo | 第 22 周 | PF 创建 VF、VF 数据面、per-VF 隔离 |
| M5 P1 收口 | 第 24 周 | 两个 demo + checker/benchmark + 证据包 |

## 风险与缓解

1. **NPU 软件栈是最大未知**：KMD/UMD/runtime 的工作量可能超过模型本身。
   缓解：先 bare-metal 固件 + 最小 char driver，再逐步加 mmap/queue；
   UMD 只依赖冻结 ABI。
2. **SR-IOV 复杂度高**：VF BAR/FLR/mailbox/per-VF IOMMU/中断重映射相互牵连。
   缓解：单 PF + 1 VF 先跑通，再扩到 4 VF；复用 E3。
3. **内存序/统一时间容易变成研究项目**：只实现两个 demo 需要的语义，
   用 litmus/因果测试兜底，不做完整缓存一致性。
4. **单人带宽**：N 线与 D 线并行度有限；如有可能，D 线用伙伴/外包，
   或把 D 线推到 P1 后段。
5. **scope 蔓延**：RVV/GPGPU/8S/云/LLM 全部 parked；每加一项都要重排 P1。

## 已确认决策（2026-12-04）

| 决策 | 结论 |
|---|---|
| NPU 形态 | `riscv-virt` 上的 MMIO platform device；`k230` 为 NPU 参考板，后续接入同一 ABI；P1 不做 PCIe NPU |
| 锚点算子 | INT8 GEMM + softmax |
| NPU 固件 | 从 Linux 侧开始，不做裸机/RTOS MCU 固件 |
| DPU VF 消费者 | 宿主用户态/容器；VF 直通 VM 推迟到 P2 |
| D3 数据面 | 先做 virtio-net |
| 内存序 | 总线级 TSO/RVWMO + DMA/IRQ 可见性，不做缓存一致性 |
| 证据格式 | JSON + Markdown 报告 |

## 相关

- [[platform-support-plan]] — 平台矩阵、P1 锚点与出口标准
- [[simulator-platform-roadmap]] — P1 工作线与技术路线
- [[p0-dev-plan]] — 已完成的 P0
- [[current-plan]] — 当前状态
- [[ai-chip-platform-vision]] — P1 在愿景中的位置
- [[hetero-riscv-soc]] — DPU/virtio/vDPA 现有实现
- [[x86-kvm]] — KVM 后端与 ACPI/PCIe 基础
