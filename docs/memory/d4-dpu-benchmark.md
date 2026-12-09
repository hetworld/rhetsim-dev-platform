---
name: d4-dpu-benchmark
description: "D4 第一切片：DPU VF 数据面 benchmark（队列深度/延迟/带宽、分析式 NetTiming）与 per-VF IOMMU/FLR 证据"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T23:40:00+08:00
---

# D4 DPU benchmark/evidence（第一切片）

2026-12-05 落地：rhetsim `dev` `ed2f96e`（VF 数据面计数器、NetTiming、
D4 benchmark 测试）；平台 `./run.sh test dpu-bench`。

## 模型

- **计数器**：`VirtioBackend::stats()` 返回可选 `BackendStats`
  （frames/bytes TX/RX）；`VirtioNet` 在成功发送/接收时累加，设备 reset 清零；
  `VirtioPci::backend_stats()` 与 SoC `vf_net_stats(vf)` 暴露。
- **NetTiming**（`components/net/rhetsim-virtio-net/src/timing.rs`）：
  `link_rate_bps`（默认 10 Gb/s，TX+RX 共享）、`per_frame_overhead_ns`
  （120 ns）、`notify_overhead_ns`（500 ns/batch）、`overlap`。
  `FidelityLevel::Functional → None`；`Analytical|Loose → overlap`；
  `Approximate|CycleAccurate → 串行`（因此 accurate ≥ balanced）。
  纯分析式、无墙钟，报告可复现。
- **benchmark 驱动**：在 guest 内存中搭 split virtqueue（desc/avail/used），
  通过 VF 的 virtio-pci common config（0x00–0x38）协商 feature/status、设置
  两个 queue，向 TX queue 1 提交 N 个含 12 B virtio-net header 的帧、向
  RX queue 0 提交 N 个可写 buffer，kick notify（BAR+0x1004）。后端用
  loopback：每帧从 TX 回到 RX，计数与 used ring 都验证。
- **矩阵**：帧长 64/512/1514 B × 队列深度 1/8/32/64 × 8 batch；
  fast/balanced/accurate 三个 level，共 36 行。同一 case 三 level 的
  frames/bytes 必须完全一致。
- **隔离/FLR 证据**（同报告）：2 VF 的 SoC 上编程 VF0/VF1 私有 domain；
  VF0 使用 VF1 的 IOVA 被 checker 拒绝（`iommu_unmapped`，initiator
  0x102）；VF0 FLR（VF PCIe Device Control 0xa8）后 status 15→0、domain 清空、
  VF0 DMA 失败；VF1 status 保持 15、DMA 仍成功。预期违例 2 条（跨 VF +
  FLR 后 VF0 访问），unexplained = 0。

## 证据

- `cargo test -p rhetsim-tests --test runtime-dpu_benchmark`：36 行全部通过；
  balanced duration > 0；accurate ≥ balanced；计数跨 level 一致。
- `./run.sh test dpu-bench [instance]` 写
  `<instance>/logs/dpu-bench/dpu-benchmark.{json,md}`（JSON 可解析）。
- 模型测试补充：`VirtioNet` loopback 计数断言；`NetTiming` 的 wire/serial/
  overlap 单测。
- 完整 hetero 套件 `virtio inner vdpa sriov` 在 `ed2f96e` 重建后通过；
  workspace tests/clippy/fmt 全绿。

## 非显然点

- split virtqueue 引擎把 **0 地址视为“队列未配置”**（desc/avail/used 任一为
  0 则跳过）；benchmark 的 guest 内存窗口从 0x10000 开始，避免 TX desc 在 0。
- VF 的 virtio **status 在 common config 0x14（MMIO）**，不是 PCI config；
  FLR 用 VF PCIe cap 0xa8（通用 VF 是 0x58）。
- FLR 后再次 `submit_vf_dma` 会重新 attach 一个空 domain 并产生第二条预期
  violation；报告按 rule+initiator 区分预期/非预期。
- 计数器是功能模型的一部分，`fast` level 也计数，只是 duration=0；报告说明
  该 level 不做时间建模。

## 限制与下一步

- 时序是分析式的，不是 wire-accurate；loopback 衡量的是模型路径，不是 slirp
  实际吞吐。假设写在报告 assumptions 中。
- 未做多 VF 聚合带宽/公平性、per-VF 队列经 IOMMU 翻译、virtio-blk VF；
  VF 直通 VM/嵌套虚拟化不在 P1。
- P1 收口（P2 计划）可把 `test dpu-bench` 纳入全量验证矩阵。

## 相关

- [[d3-virtio-net]] — VF 数据面与 in-tree 驱动
- [[d2-vf-iommu]] — per-VF domain / FLR
- [[p1-dev-plan]] — D4 与 P1 收口
- [[hetero-riscv-soc]] — SoC DMA/IOMMU 模型
