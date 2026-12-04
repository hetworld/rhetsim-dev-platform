---
name: d2-vf-iommu
description: "D2 第一切片：per-VF IOMMU domain、VF DMA 隔离与 checker 违例、per-VF MSI-X remap、VF FLR 清理"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T19:30:00+08:00
---

# D2 per-VF IOMMU + 中断重映射（第一切片）

2026-12-05 落地：rhetsim `dev` `8da9fbd`（SoC per-VF IOMMU/IRQ/FLR）。
平台 pin 同步。

## 模型

- **per-VF domain**：每个启用的 VF 在首次访问时附着到私有
  `DomainId(vf_device_id)`（device id = `(bus<<8)|(dev<<3)|fn`），默认拒绝。
  `program_vf_mapping(vf, iova_start, iova_end, pa_start, perms)` 编程映射。
- **VF DMA**：`submit_vf_dma(vf, host_iova, inner_addr, len, op)` 先在 VF 域内
  翻译 IOVA（H2D 读 / D2H 写），再通过 `DmaContext::copy_translated` 拷贝到
  内层 DMA 窗口；越权/未映射由 E3 `Iommu` 拒绝并记录 checker 违例
  （`iommu_unmapped`、`iommu_no_domain` 等，initiator = VF device id）。
- **per-VF IRQ**：`program_vf_irq(vf, vector, desc)` / `vf_irq` /
  `raise_vf_msi`，复用 E3 `IrqRemapTable`，键为 VF device id + vector。
- **FLR**：VF 的 Device Control bit 15 或 mailbox `RESET` 调用
  `reset_vf()`：`reset_domain()` 清空该 VF 的映射并解绑、失效该 VF 的
  remap 条目、清 VF command；不影响其它 VF 或 PF。PF FLR 会复位所有 VF。

## 证据

- `per_vf_domains_isolate_dma`：VF0/VF1 各自映射；VF0 使用 VF1 的 IOVA 被拒，
  checker 记录 initiator `0x104` 的 `iommu_unmapped`；VF0 FLR 后只有 VF0
  失效，VF1 DMA 仍成功。
- `vf_irq_remap_targets_the_right_vf_and_flr_is_per_vf`：VF0 → data `0xA0`、
  VF1 → `0xB0`；VF0 FLR 只清除 VF0 的 remap。
- D1 测试更新：VF FLR 不再使 PF 的 remap 失效。
- 完整 hetero 套件 `virtio inner vdpa sriov` 通过；`./run.sh test npu`、
  workspace tests/clippy/fmt 全绿。

## 限制与下一步

- VF MMIO BAR 路由与 VF 数据队列（virtio-net）已在 D3 完成：VF 是
  per-VF `VirtioPci`，BAR aperture 由 `PciHost` 路由，FLR 0xa8 复位 virtio
  并调用本切片的 `reset_vf_locked`。见 [[d3-virtio-net]]。
- virtio-iommu 的 per-endpoint domain 已存在（E3 重构），但 VF virtio 队列
  尚未走 IOMMU 翻译；D2 的 `submit_vf_dma` 是独立模型 API。
- 不做 VF 直通 VM、嵌套虚拟化、SR-IOV QoS；per-VF IRQ 仍是主机侧 remap 表。

## 相关

- [[d1-sriov]] — PF/VF 配置空间、VF 创建、mailbox
- [[e3-iommu-irq]] — IOMMU domain/remap/checker 基础
- [[p1-dev-plan]] — D2/D3
- [[hetero-riscv-soc]] — SoC DMA 与 MSI-X
