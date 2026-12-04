---
name: p1-checker-benchmark
description: "P1 证据层：checker v1（MemBus/IOMMU/IRQ/时序/DMA 规则、fail 模式、违例汇总）与统一的 benchmark v0 evidence gate（NPU N4 + DPU D4 + Spike 基线）"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-06T00:30:00+08:00
---

# P1 checker v1 + benchmark v0（证据层）

2026-12-05 落地：rhetsim `dev` `7ac51b5`（checker v1 + checker_v1 测试）；
平台 `./run.sh test evidence` 统一 gate。D1–D4、N1–N4 和 P0 C3/E1 基线
汇总为一份可复现报告。

## Checker v1

- **MemBus**（P0 C3）：`unmapped`、`misaligned`、`out_of_bounds`、
  `read_only`、`unreadable`。
- **IOMMU/IRQ**（E3/D2）：`iommu_no_domain`、`iommu_unmapped`、
  `iommu_permission`、`iommu_irq_unmapped`、`iommu_irq_masked`。
- **时序**（新）：`SyncBus::set_checker()`；`advance_to` 倒退时记录
  `timing_backwards`（仍返回错误）。
- **DMA**（新）：SoC 的 `DmaContext` 记录
  `dma_no_guest`、`dma_len_zero`、`dma_bad_op`、
  `dma_host_out_of_bounds`、`dma_not_whitelisted`、
  `dma_inner_out_of_bounds`、`dma_range_overflow`、`dma_copy_error`，
  不改变原有 `DMA_STATUS_*` 状态码语义；`RiscvSocDevice::dma_violations()`
  读取。
- **汇总**：`ViolationSummary::from_violations()` 按规则名排序计数；
  `CheckerMode::Warn` 记录后继续，`Fail` 记录并拒绝。
- **证据测试** `crates/rhetsim-runtime/tests/checker_v1.rs`：18 个 case
  （MemBus 5、IOMMU/IRQ 5、时序 1、DMA 7），每个规则至少触发一次，
  fail 模式断言 `CheckerViolation`；写
  `checker-v1.{json,md}`（`RHETSIM_CHECKER_BENCH_DIR` 或目标临时目录）。

## Benchmark v0 / 统一 gate

`./run.sh test evidence [instance] [--with-difftest] [--full]`：

- 默认 gate：`checker_v1` + `npu_benchmark`（N4）+ `dpu_benchmark`（D4）。
- `--with-difftest`：加 `spike_difftest`（P0 E1 冻结基线 167/171）。
- `--full`：再加 `workspace_tests`（`./run.sh test sim`）。
- 报告：`<instance>/logs/p1-evidence/p1-evidence.{json,md}`，包含
  instance、rhetsim/platform commit、每个 gate 的 passed/failed、
  checker 规则汇总、NPU balanced/accurate 行、DPU balanced 深度 1/64 行、
  DPU 隔离/FLR 证据、全部 assumptions，以及
  `fnv1a64` 内容摘要（对去掉 digest 的规范 JSON 计算）。
- 任一 gate 失败仍写出报告，最后以非零退出。

## 证据

- `./run.sh test evidence --full`：5 个 gate 全 passed
  （checker_v1、npu_benchmark、dpu_benchmark、spike_difftest、
  workspace_tests），rhetsim `7ac51b5`。
- checker_v1 报告：18 case、18 recorded、17 个规则。
- workspace tests、clippy `-D warnings`、fmt 全绿；hetero 套件
  `virtio inner vdpa sriov` 在 `7ac51b5` 重建后通过。

## 非显然点

- DMA 的 checker 是**旁路记录**：状态码/SEQ/中断行为不变，避免破坏
  guest 驱动和现有错误路径测试。
- `SyncBus` 先记录违例再返回原来的 `Internal` 错误，调用方语义不变。
- digest 包含 commit，因此同一 commit 的输入可复现，不同 commit 的
  digest 不同；报告不含墙钟时间。
- `test evidence` 默认实例是 `riscv-virt`；对 x86 实例可传
  `x86-kvm-dpu`（DPU 报告来自模型，不依赖 guest 启动）。
- `--full` 的 `test sim` 需要 `PKG_CONFIG_PATH`（libslirp）和
  `RHETSIM_RISCV_SOC_FIRMWARE`，与 workspace 测试一致。

## 限制与下一步

- checker 覆盖的是已建模路径（MemBus/IOMMU/IRQ/SyncBus/DMA），没有
  ISA 级 litmus、缓存一致性或覆盖率/fuzzing。
- benchmark v0 是组件级分析模型报告；guest 数据面证据在 D3 场景中，
  没有把 guest 观测吞吐并入性能模型。
- P2 收口可把 `test evidence --full` 作为 P1 exit 的统一门禁，并补
  riscv-virt-advanced、boot matrix、x86 smoke 的全量矩阵。

## 相关

- [[d4-dpu-benchmark]] — DPU 报告来源
- [[e3-iommu-irq]] — IOMMU/IRQ 规则
- [[e2-unified-time]] — SyncBus 时间线
- [[d2-vf-iommu]] — per-VF 违例
- [[p1-dev-plan]] — P1 证据层与 P2 收口
