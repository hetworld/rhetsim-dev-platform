---
name: p0-dev-plan
description: P0 开发计划：四步拿到“功能/性能积木互换”的 demo
status: completed
metadata:
  type: project
---

# P0 开发计划（2026-12-04，已完成）

> 完成状态：B1/B2/B3、GPGPU+DRAM 纵切、C3 checker、E1 基线均已落地并通过
> 收口验证，详见 [[current-plan]]。后续执行见 [[p1-dev-plan]]。

**目标**：用一个 GPGPU + DRAM 用例，证明“同一槽位换功能/性能积木，
功能结果一致、延迟可解释”。

只做这条线；P1/P2 见 [[simulator-platform-roadmap]]，进度记在
[[current-plan]]。

## 四步

### 1. fidelity 可选（B1）

- Manifest 增加 `fidelity` 字段；Realizer 校验组件支持的等级并选择实际
  等级；Platform 输出逐 unit 的 `requested / actual`。
- `fast/balanced/accurate` 映射到等级；旧 manifest 不带字段仍可用。
- **完成标准**：manifest 能选 L0/L2；不支持等级报 `InvalidConfig`；
  运行时报告能看到每个 unit 的实际等级。
- 触点：`rhetsim-core/backend/timing.rs`、
  `rhetsim-manifest/{manifest,realizer}.rs`。

### 2. 统一事务/完成接口（B2）

- `rhetsim-core` 定义 `Request` / `Completion` / `submit()`；memory、
  DMA、IRQ、GPGPU 共用同一完成语义；L0 保留同步 `read/write` 快路径。
- GPGPU 把当前“SIMT step 当 ns”改成 `submit_kernel -> completion`。
- 接口先冻结 v0.1，后面只加不改。
- **完成标准**：同一读写/内核走同步与异步路径结果一致；L0 现有测试不变。
- 触点：新增 `rhetsim-core/backend/transaction.rs`、
  `components/io/rhetsim-io-dma`、`components/accel/rhetsim-accel-gpgpu`。

### 3. 时序总线（B3）

- SyncBus 参与者实现 `next_event_ns` / `advance`；按最小 next-event 推进。
- Scheduler 只在存在 > L0 组件时走事件驱动，否则保持现有 quantum 循环。
- **完成标准**：两个 timed 组件按 0→10→25 ns 确定性推进；功能路径无回归。
- 触点：`rhetsim-core/bus/sync_bus.rs`、`rhetsim-runtime/scheduler.rs`。

### 4. 纵切 demo（GPGPU + DRAM）

- DRAM：`latency_ns` / `bandwidth_gbps` / `queue_depth`，输出延迟与带宽。
- GPGPU：分析式 SIMT 吞吐模型，与功能模型共用 kernel 结果。
- 同一用例跑 L0 和 L2/L3 两遍。
- **完成标准（P0 里程碑）**：功能校验和一致；性能运行给出延迟/带宽数字
  和明确假设；`fast/balanced/accurate` 能改变模型时间。
- 触点：`components/memory/rhetsim-mem-dram`、
  `components/accel/rhetsim-accel-gpgpu`、`rhetsim-runtime/tests/`。

## 收尾（不阻塞 demo）

- **C3 基础 checker**：未映射访问、越界/对齐、只读写；2–3 天。
- **E1 difftest 基线**：固化 Spike 167/171 + 4 个跳过原因；1–2 天。

## 不做

A3/A6、B4 完整调度、B6 RTL 校准、C4/C5、D 线、L5 真实实现、TLM。

## 约束

- 顺序 1 → 2 → 3 → 4；2 的接口不冻结不进入 3。
- L0 功能行为不变，所有现有测试保持绿。
- DRAM/GPGPU 性能模型是分析式近似，必须标注假设，不假装校准过。

预计 5–6 周（单人，不含评审等待）。

## 相关

- [[simulator-platform-roadmap]] — P0/P1/P2 与工作线定义
- [[current-plan]] — 当前状态与进度
- [[strategy]] — parked 产品/商业策略
- [[hetero-riscv-soc]] — 现有组件与 virtio/DPU 实现参考
