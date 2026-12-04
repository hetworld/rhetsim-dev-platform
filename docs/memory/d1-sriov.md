---
name: d1-sriov
description: "D1 第一切片：PCI SR-IOV PF/VF 配置空间、VF 路由/FLR、PF/VF mailbox 与 guest VF 创建场景"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T18:50:00+08:00
---

# D1 PF/VF + SR-IOV（第一切片）

2026-12-05 落地：rhetsim `dev` `6c08450`（PCI SR-IOV）、`7f9a3b5`（SoC VF/FLR/
mailbox），修复 `52901e6`（Supported Page Size）、`5d5f80e`（VF header）、
`a6a0adf`（VF layout）。平台 pin 同步。

## 模型

- **PF 配置空间**：`PciConfig` 扩到 4 KiB；SR-IOV Extended Capability 位于 0x100
  （ID 0x0010，version 1）：InitialVFs/TotalVFs、NumVFs、VF Enable、VF Offset/Stride、
  VF Device ID、Supported/System Page Size（4 KiB）、VF BAR0 尺寸探测。
- **VF 配置**：per-VF type-0 视图（单功能 header），VF BAR0 = `base + index*size`；
  VF Enable 清除后 VF 配置读 0xFFFFFFFF。VF RID =
  `PF RID + offset + index*stride`。
- **路由**：`PciHost` 对没有直接挂载的 BDF 回退到 PF 的 `sriov_vf_bdf()` 与
  `sriov_vf_config_read/write()`。
- **FLR**：VF Device Control bit 15（0x58）触发；清 VF command，并调用 SoC
  `reset_function()`，失效 E3 的 MSI-X remap + PBA。
- **SoC**：默认 1 个 VF（通用 personality `VF_DEVICE_ID = 0x5257`），VF
  offset/stride = 2/2，避开 virtio-blk 占用的 function 1。新增 PF/VF mailbox
  （0x180–0x188）：`PING` 回显、`QUERY` 返回 NumVFs/enabled、`RESET` 清 VF
  状态；无效 VF/op 返回 `ERROR`。
  > D3 起 `sriov` 场景的 VF 改为 virtio-net personality（device ID
  > `0x1041`，PF vendor 改为 `0x1af4`）；`0x5257` 的通用 VF 仍用于
  > 配置空间测试（`vf_net = None`），见 [[d3-virtio-net]]。
- **Guest 驱动**：`software/hetero/guest/hetero_pci.c` 增加 `sriov_configure`
  （`pci_enable_sriov` / `pci_disable_sriov`），使 PF 可被 sysfs 配置。

## 证据

- bus-pci：SR-IOV cap 字段、NumVFs 钳制、VF Enable 可见性、VF config 读写、
  FLR 清 command、VF BAR0 尺寸/分配、PciHost VF 路由。
- SoC：VF config、FLR 失效 E3 remap、mailbox PING/QUERY/RESET、坏 VF 错误。
- guest `sriov` 场景：`sriov_totalvfs=1` → 写 `sriov_numvfs=1` 创建
  `0000:04:00.2`，D1 时为通用 VF（device `0x5257`）；D3 起该场景改为
  virtio-net VF（`0x1041`，driver `virtio-pci`，DHCP/ping 数据面），
  `RHETSIM_INSTANCE_SRIOV_OK` 仍保留。
- 完整 hetero 套件 `virtio inner vdpa sriov` 通过；`./run.sh test npu` 通过；
  workspace tests/clippy/fmt 全绿。

## 注意与下一步

- AlmaLinux 5.14 guest 的内核要求 PF 绑定驱动且驱动实现 `sriov_configure`
  才能写 `sriov_numvfs`；匹配 5.14 的模块需要对应的 kernel-devel。当前
  `sriov` 场景使用主机 6.8 内核（virtio/ext4/PCI_IOV 内建）和主机头文件构建的
  模块；`/boot/vmlinuz` 不可读时用 `RHETSIM_HOST_KERNEL=<vmlinuz>` 传入镜像。
- VF MMIO BAR 目前只有配置空间/资源语义；VF 数据队列与 virtio 在 D3。
- per-VF IOMMU / 中断重映射在 D2；当前 FLR 失效的是 PF 设备级 E3 remap。
- 不支持 VF Migration；单 PF、最多 4 个 VF。

## 相关

- [[p1-dev-plan]] — D1–D4
- [[e3-iommu-irq]] — FLR 失效的 remap/domain 模型
- [[hetero-riscv-soc]] — DPU endpoint、virtio-blk function 1
- [[x86-kvm]] — x86 guest、host 内核与驱动构建
