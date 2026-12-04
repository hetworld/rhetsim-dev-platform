---
name: d3-virtio-net
description: "D3 第一切片：virtio-net VF 数据面——per-VF VirtioPci、VF BAR aperture 路由、in-tree virtio-pci/virtio-net 绑定、DHCP/ping 证据、PF 控制面查询"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T22:40:00+08:00
---

# D3 virtio-net VF 数据面（第一切片）

2026-12-05 落地：rhetsim `dev` `f1bdd9c`（VF virtio-net 模型、PciHost VF BAR
路由、manifest 后端选择）；平台侧 `sriov` 场景改为 VF virtio-net 数据面。

## 模型

- **per-VF VirtioPci**：`RiscvSocOptions.vf_net: Option<VfNetConfig>`（backend
  kind + RxKicker）。设置且存在 outer guest memory 时，每个 VF 由独立的
  `VirtioPci` + `VirtioNet` 承载；`State.vf_virtio: [Option<VirtioPci>; 4]`。
  `None` 保留 D1/D2 的通用 VF（仅配置空间，`0x5257`）。
- **VF 身份**：Linux `pci_iov_add_virtfn()` 设置
  `virtfn->vendor = dev->vendor`、`virtfn->device = iov->vf_device`，不读 VF
  config 的 vendor。因此 PF 必须采用 virtio vendor `0x1af4`（`hetero_uapi.h`
  从 `0x1b36` 改为 `0x1af4`），VF Device ID 用 `0x1041`（`0x1040 + type 1`）；
  `virtio_pci_modern_probe()` 由 `device - 0x1040` 得到 virtio net ID 1。
  PF 自身 device ID `0x5256` 不在 `0x1000..0x107f`，virtio-pci 探测失败后由
  `hetero_pci` 绑定。
- **配置/MMIO 委托**：SoC 的 `sriov_vf_config_read/write` 在存在 VirtioPci
  时委托给它（VF0 的 class/subsystem/header 由 `pci_read_vf_config_common()`
  缓存并供所有 VF 复用）；`sriov_vf_mmio_read/write` 委托到 VirtioPci。
- **VF BAR aperture**：guest 资源分配器把 PF 的 VF BAR0 资源写到 SR-IOV cap
  0x124；`PciConfig::sriov_vf_bar0_aperture(i)` 返回
  `base + i*VF_BAR0_SIZE`。`PciHost::mmio_read/write` 在普通 BAR 之后按
  aperture 路由到 `sriov_vf_mmio_*`。
- **FLR**：VF 的 PCIe cap 在 0xa0（Device Control 0xa8），与通用 VF 的 0x58
  不同；检测到 bit 15 后自清、调用 `VirtioPci::reset_vf()`（队列/feature/
  status/ISR 复位），再走 `reset_vf_locked()` 清理 D2 的 IOMMU domain/IRQ。
- **RX**：`PciFunction::poll_rx()` 轮询所有 VF 的 VirtioPci；slirp/kicker 路径
  与 x86 quick virtio-net 相同。
- **manifest**：`riscv_soc_vf_net = "user" | "loopback" | "null" | ...`
  （`NetBackendKind`）；KVM 侧 `set_riscv_soc_vf_net()` 注入 backend 和
  `RxKickerState`。

## 证据

- 模型测试 `virtio_net_vfs_expose_virtio_config_and_route_mmio`：VF config
  `1af4:1041`、subsystem `0x41`、MSI-X/PCIe cap；aperture
  `(0xE2000000, 0x10000)`；common config 读 `num_queues=2`；FLR 0xa8 清
  status；`PciHost` 按 aperture 路由 MMIO。
- guest `sriov` 场景（主机 6.8 内核，in-tree virtio-pci/virtio-net）：
  - VF `0000:04:00.2` `0x1041`，driver `virtio-pci`，`virtio4` 出现；
  - netdev `eth0`，MAC `52:54:00:01:00:01`（每 VF 独立 MAC）；
  - `RHETSIM_INSTANCE_SRIOV_PF_QUERY=status=1 num_vfs=1 enabled=1`
    （hetero 驱动新增 `vf_status` sysfs，PF mailbox QUERY）；
  - `RHETSIM_INSTANCE_SRIOV_NET_DHCP_OK` + `..._NET_PING_OK`（slirp
    10.0.2.2）。
- 完整 hetero 套件 `virtio inner vdpa sriov` 通过；workspace tests/clippy/fmt
  全绿。

## 非显然点

- **netdev 不在 PCI 设备的 `net/` 下**：virtio-net 的 netdev 父设备是
  virtio 设备，`/sys/bus/pci/devices/<vf>/net/` 不存在；应扫描
  `/sys/class/net/*/device` 的 symlink（含 `virtio`）或用 `$vfdir/virtio*/net`。
- PF 用 `0x1af4` 后，启动时 in-tree `virtio-pci` 会尝试探测 PF 并失败
  （device 0x5256 越界），不占用设备；`hetero_pci` 之后仍能绑定。
- VF config 的 BAR0 保持 VirtioPci 自己的 16 KiB 模型；内核的 VF resource
  由 PF IOV resource 复制（`res->start + size*id`），所以配置里的 BAR0 值
  不参与地址路由，aperture 路由必须由 PF cap 的 VF BAR0 决定。
- `VirtioPci::reset_device()` 原先不清 `common.status`，FLR 后 status 仍为
  1；D3 修复为清零。

## 限制与下一步

- KVM SoC 仍固定 `sriov_vfs = 1`；多 VF（2–4）模型参数已支持，场景未展开。
- per-VF virtio 队列未接入 E3/D2 的 IOMMU 翻译：D2 的 `submit_vf_dma` 是
  独立的模型 API，vDPA/VIOT 路径仍按 PF endpoint 处理。VF 直通 VM、
  嵌套虚拟化、VF QoS 不在 P1。
- PF/VF mailbox 只是寄存器控制面（PING/QUERY/RESET），没有 virtio 控制
  queue；VF 数据面走标准 virtio-pci，不经过 PF mailbox 配置。
- D4：队列深度/延迟/带宽 benchmark、VF 隔离/FLR 证据——已在
  [[d4-dpu-benchmark]] 完成（`ed2f96e`）。

## 相关

- [[d1-sriov]] — PF/VF 配置空间、VF 创建、mailbox
- [[d2-vf-iommu]] — per-VF domain、VF FLR 清理
- [[e3-iommu-irq]] — IOMMU/remap 基础
- [[p1-dev-plan]] — D3/D4
- [[hetero-riscv-soc]] — DPU endpoint 与 virtio-blk
- [[x86-kvm]] — slirp、virtio-pci、host 内核
