---
name: dc-1-x86-dpu
description: F1.12 DC-1：x86 host + DPU child Domain、composite PcieFunction boundary、riscv_soc adapter 折叠、RunGate 电源门控与 distro 测试
metadata:
  type: project
---

# DC-1 x86+DPU 域表达（F1.12，2026-12-09）

DC-1 把 x86-kvm-dpu 实例从“x86 unit 内联 riscv_soc* 配置”提升为
Domain/Boundary/Power 契约表达，同时用 adapter 保留现有 DPU 设备实现。

## Manifest

```toml
schema_version = 2
name = "x86-kvm-dpu-dc1"

[[domains]]
id = "root"
execution = { local = "host_driven" }
[[domains.units]]
id = "cpu0"; kind = "rhetsim-cpu-x86"; backend = "kvm"
[domains.units.config]        # OVMF/AlmaLinux/virtio 配置与旧路径相同
...

[[domains]]
id = "dpu"
parent = "root"
execution = { local = "free_running" }
[[domains.units]]
id = "soc0"; kind = "rhetsim-accel-dpu"
[domains.units.config]
inner_os = ".../bin/inner-os/m5d"
inner_uart_log = ".../logs/inner-uart.log"
inner_uart_input = ".../run/inner-uart.in"
virtio_inner = true

[[boundaries]]
id = "dpu-pf"
kind = "pcie_function"
owner = "composite"
[[boundaries.sides]]
domain = "root"; view = "cpu0"
[[boundaries.sides]]
domain = "dpu"; view = "soc0"
```

- `pcie_function` 是**声明式** boundary（F1.12 adapter-first）：两个 side
  以 unit 为锚点（host CPU 与 DPU adapter unit），不接受 bus/irq/window
  字段；config/BAR/MSI-X/DMA/FLR 数据面仍由 legacy `PciHost` /
  `RiscvSocDevice` 承载，boundary 只承载关系、生命周期与电源状态。
- `rhetsim-accel-dpu` 是 adapter 声明的 unit kind，不在 catalog 中；DC-1
  路径把它所在的 `dpu` 域标记为 reserved，不经过通用 Realizer 实例化。

## Adapter

- `tools/rhetsim-cli/src/dc1_adapter.rs`：
  - 检测唯一 `pcie_function` boundary（owner composite、side a root、
    side b 直接子域、子域 `execution = local`）；
  - 把子域 adapter config（inner_os/inner_uart_log/inner_uart_input/
    firmware/virtio_inner/virtio_blk/iommu/vdpa/vf_net）映射为 root x86
    unit 的 `riscv_soc*` 键；未知键、已有 riscv_soc 配置直接报错；
  - 折叠只作用于运行时克隆，`--print-expanded` 仍显示作者文档。
- `build_platform` 用 `Realizer::realize_expanded_reserved` realize 其余
  域；reserved 域保留在 `Platform.domains`、scope 和 PowerManager 中，
  但没有 units（不重复建 DPU）。
- realize 后从 root x86 unit 取 `RunGate`，绑定到 `dpu` 域；缺少 gate
  或 boundary 时硬失败。

## Scope / Power 门控

- core `RunGate`（phase/suspend/resume/quiesce/request_reset/
  reset_epoch/exec_slices）；`Unit::run_gate()` 向下转型。
- `DpuRunGate` 由 `RiscvSocDevice` 创建并通过 `Unit::run_gate` 暴露；
  hart loop 和 CLINT ticker 在非 Running 时停住，恢复后继续。
- `Platform::apply_power`：
  - Off → quiesce gate；Suspend → suspend；On/Resume → resume；
  - Reset → request_reset（epoch++），hart 在下一轮从复位向量重建
    （warm reset，DRAM/CLINT/UART 状态保留）；
  - 过渡成功后把每个 boundary side 的 peer 电源状态写入 boundary。
- host reboot：manifest 模式在 guest reset 时 drop/rebuild Platform，
  KvmCpu → PciHost → RiscvSocDevice drop，DPU 线程 join；下一轮重新
  attach。distro 控制台输入未接通，自动 reboot 仍由 Rust 测试/手工覆盖。

## 测试

- `./run.sh test dc-1 x86-kvm-dpu`（`scripts/tests/dc-1.sh`）：
  1. 无 KVM 预检：`--print-manifest-only --dc1` 生成 v2 manifest，
     `--list-domains`/`--list-boundaries` 断言 root/dpu、
     host_driven/free_running、`dpu-pf pcie_function composite`；
  2. 有 KVM/镜像时 distro 启动：`--distro --dc1 --batch --time ...`，
     断言 outer `Linux version` + `BdsDxe`、inner
     `M5D_SERVICE_READY`、sim `Execution scopes: 2`、
     `mode=host_driven/free_running`、`Boundaries: 1`、
     `DC-1 adapter: domain 'dpu'`。缺前置时 skip。
- Rust：validator（composite/root-side/unit-anchor/bus-irq 拒绝）、
  reserved realization、adapter fold、RunGate 电源映射、
  pause/resume 真实 hart slice。
- x86-kvm-dpu 实例源码旧；构建时必须 `RHETSIM_SRC=<rhetsim worktree>`
  （或更新 pin）。

## 限制

- PcieFunction 数据面未重路由；FLR 到 boundary、真实 config/BAR/MSI/DMA
  留给后续。
- Off 映射 quiesce（保状态），不是契约语义的“丢状态”；冷 Off 推迟。
- Reset 是 warm reset（保留 DRAM/CLINT/UART），不是级联冷复位。
- distro 测试只验证单次启动；host reboot/DPU 重启由 Rust 测试与手工
  `reboot -f` 覆盖。
- Composite owner 目前只是 manifest/运行时元数据，所有权仍由 adapter
  管理；真实 Composite 展开未实现。

相关：[[hetero-soc-instance]]、[[manifest-authoring-model]]、
[[domain-execution-boundary-contract]]、[[architecture-work-plan]]。
