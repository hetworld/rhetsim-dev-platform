---
name: e3-iommu-irq
description: "E3 第一切片：IOMMU per-device domain、IOVA 权限/默认拒绝、checker 违例、MSI-X 重映射表与 FLR 失效"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T18:20:00+08:00
---

# E3 IOMMU + 中断重映射（第一切片）

2026-12-05 落地：core `061e318`（IOMMU/IR 模型）、x86 `cc5528c`
（virtio-iommu 重构）、SoC `a98c3d2`（MSI-X remap/FLR）。平台 pin 同步。

## 模型（`rhetsim-core::iommu`）

- `DeviceId` / `DomainId`；`Iommu`：
  - `attach`/`detach`，未绑定设备默认拒绝（`iommu_no_domain`）；
  - 每域 IOVA 映射 `[iova_start, iova_end) → pa_start`，带读写权限；
  - `unmap` 在边界处拆分；`reset_device`（FLR）解绑并失效该设备中断重映射；
    `reset_domain` 清空映射、解绑设备并失效其重映射；
  - 翻译失败按 `iommu_unmapped` / `iommu_permission` 上报 checker；
    `CheckerMode::Fail` 返回 `CheckerViolation`，`Warn` 记录后仍拒绝访问。
- `IrqRemapTable`：`(device, index) → MsiDesc`，支持 mask/unmask、按设备失效；
  失败规则 `iommu_irq_unmapped` / `iommu_irq_masked`；默认拒绝。

## 集成

- **x86 virtio-iommu**：`IovaMap` 内部改为 core `Iommu`，保留原
  ATTACH/MAP/UNMAP 协议与 per-VIOT-endpoint domain；`IovaGuestMem` 的
  `write_guest` 现在按写权限翻译，读按读权限。
- **SoC MSI-X**：`State` 增加 BDF `device_id` 与 `IrqRemapTable`；
  `RiscvSocDevice::program_irq_remap` / `irq_remap` / `raise_msi_vector` /
  `reset_function`。一旦该设备有 remap 条目，就以 remap 表为准（缺失/屏蔽
  的向量保持 PBA 置位，不回落 guest 表）；FLR 清 remap + PBA，并记录
  E2 时间线的 `soc.flr` 观察事件。
- SoC 的 DMA whitelist 仍是现有 IOMMU-lite；per-VF domain 在 D1/D2 接 SR-IOV
  时复用同一 `Iommu` API。

## 证据

- core：域隔离、读写权限、unmap 拆分、checker warn/fail、FLR 只失效目标设备、
  域复位、IR remap 投递/屏蔽/错误向量共 8 个测试。
- x86（`--features kvm`）：18 个测试全过，含 endpoint 域隔离与 virtio-iommu
  split-chain。
- SoC：remap 覆盖 guest 表投递 → FLR 失效 → 回落 guest 表；越界向量被拒绝。
- `cargo test --workspace`、clippy `-D warnings`、fmt 全绿；
  `./run.sh test hetero-soc x86-kvm-dpu` 的 virtio/inner/vdpa 场景全部通过。

## 限制与下一步

- SR-IOV VF 尚未实现（D1）；per-VF domain 将复用本模型。
- SoC DMA 检查仍走 whitelist，未改成 domain 映射；D2 接 per-VF IOMMU。
- virtio-iommu MAP flags 仍统一按 RW 处理；SMMU/ATS/PASID/完整两阶段翻译未做。
- 中断重映射目前挂在 SoC 主机侧注入路径；virtio-blk 的 MSI-X 仍在
  `VirtioPci`，D2/D3 再统一。

## 相关

- [[p1-dev-plan]] — E3 使能层与 D1/D2
- [[hetero-riscv-soc]] — SoC DMA/whitelist/MSI-X
- [[x86-kvm]] — VIOT 与 virtio-iommu
- [[e2-unified-time]] — FLR/时间线观察
