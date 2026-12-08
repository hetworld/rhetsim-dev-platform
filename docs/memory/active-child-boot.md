---
name: active-child-boot
description: F1.9 per-domain boot 资产与 bare-metal active 子域：ChildMachine、scope 门控、Channel 子侧视图和 active-child 测试
metadata:
  type: project
---

# Active 子域执行（F1.9，2026-12-08）

## Per-domain boot 资产（F1.9.1）

- Expanded v2 的 `DomainDesc` 新增可选 `[domains.boot]`（严格的
  `BootDesc`，未知字段报错）。
- 有效 boot 规则：
  - root：优先 `[domains.boot]`，否则顶层 `[boot]`（非空时）；
  - 非 root：只认自己的 `[domains.boot]`，**不继承**顶层或父域；
  - 顶层非空 `[boot]` 与 root `[domains.boot]` 同时存在 → 错误；
  - author/L0 manifest 仍由 Expander 把 `[boot]` 放顶层，行为不变。
- `DomainView::boot()` / `ManifestDocument::boot()` 返回
  `Option<&BootDesc>`；`has_boot` 只看有效 root firmware（或
  `--firmware`）。
- `plan_boot_assets()` 是纯函数：解析 manifest 相对路径和 DRAM-relative
  地址，不读文件；`--print-boot-plan` 打印每个域的角色、boot 来源、
  解析路径/地址、runnable/reason。
- active child 第一版策略（不满足时 plan 报原因，boot 前失败）：
  - root 的直接子域且无嵌套子域；
  - `execution = { local = "deterministic" }`（必须独占 scope）；
  - 只允许 firmware（拒绝 kernel/initrd/dtb/append）；
  - 恰好一个 `rhetsim-cpu-riscv` / `rhetsim-mem-dram` /
    `rhetsim-intc-clint` / `rhetsim-intc-plic` / `rhetsim-io-uart`；
  - 只有 mem + irq bus，恰好一条 mem bus；
  - unit 不得覆盖 `execution`；
  - firmware 地址在子域 DRAM 内；地址-only 提示仍允许（K230）。
- Passive 子域可以声明 boot 资产，但 plan 标记不可执行并 warning；
  child-only boot 不会进入 boot 路径（root 必须有 firmware 或
  `--firmware`）。

## ChildMachine（F1.9.2）

- `tools/rhetsim-cli/src/child_boot.rs` 从子域 `DomainView` 直接构建
  `ChildMachine`：CPU/DRAM/CLINT/PLIC/UART + 子侧 boundary view。
  Root 的 `Box<dyn Unit>` CPU 没有 PC/firmware 接口，因此不复用
  Realizer 的 child runtime。
- `realize_child_domains_for_boot(booted)`：booted 子域不 realize，
  `BoundarySet` 把 child-side view 交给 `ChildDomains.boot_domains`；
  passive 兄弟仍正常 realize。
- 子侧 boundary view：检查 bus、窗口不与 DRAM/CLINT/PLIC/UART 重叠、
  IRQ sink 必须是子域 PLIC；`Unit::realize` 后映射进 child MemBus。
- firmware 支持 raw 和 ELF；段/入口必须在子域 DRAM 内；入口 PC、
  `a0=0`、`a1=0`（child DTB 后续）。
- boot loop：
  - 每轮 reboot 前重置 boundary；首轮 child scope
    `Created -> start()`，后续 `stop() -> restart()`；
  - 每轮重建 ChildMachine 并重新加载 firmware；
  - Running scope 才执行 child CPU；Paused 冻结执行但时钟继续；
  - child CLINT 与 root CLINT 同步 tick；idle 时合并 child timer
    deadline；
  - child UART 输出写入 `--child-uart-log <dir>/<domain>.log`；
  - root 是结束条件的主控；child halt 打一条日志。
- active child 禁止 MTTCG（强制顺序 loop）。
- 测试：`scripts/tests/active-child.sh` + `./run.sh test active-child`。
  子域轮询 Channel DATA0，root guest 写 `0xCAFEBABE`，子域回写
  DATA1 = `0x0D0C0DE0`；断言 root 窗口 ID/DTB/reply、child UART
  `CHILD_BOOT/CHILD_SEEN/CHILD_OK`、simulator 的 child entry/halt。
  `ACTIVE_CHILD_REBOOT=1` 额外验证 second boot 的 scope restart。
- 测试子域地址选在 0x4xxxxxxx（DRAM/CLINT/PLIC/UART/window），因为
  RV64 的 `lui` 会符号扩展 32 位立即数：0x9xxxxxxx 会变成
  0xffffffff9xxxxxxx，bare-metal SB/LW 访问落空。若必须用高位地址，
  payload 需要显式零扩展（slli/srli）或使用 `li` 的 64 位序列。

## F1.10 guest PowerControl（2026-12-08）

- Channel 窗口新增 `0x30 POWER_REQ` / `0x34 POWER_STATUS` /
  `0x38 POWER_ACK` / `0x3C POWER_STATE`，请求目标固定为对端域；编码见
  [[boundary-channel-abi]]。
- boot loop 在每批指令前 drain guest 请求，经 PowerManager 授权/状态机
  后应用到 active child：
  - Off：stop scope、drop machine；boundary/shared state 保留；
  - On：重建 ChildMachine、重载 firmware、restart scope；不 reset
    boundary，由新 firmware 自行清 DATA0；
  - Reset：quiesce/reset/re-arm 触及目标的 boundary，重建并 restart；
  - Suspend/Resume：只 pause/resume scope，保留 machine。
- `child_machines` 改为 `Vec<Option<ChildMachine>>`；root reboot 按
  PowerManager 状态准备子域：On→Running、Suspended→Paused、
  Off/Error→Stopped 且无 machine。Off 子域不会被 reboot 静默上电。
- 结果写回 POWER_STATUS（phase/result/action/sequence）和
  POWER_STATE；完成是轮询，不新增 IRQ。root/passive 目标返回
  NotSupported。
- 测试：`scripts/tests/power-control.sh` 一次启动 `dpu0`（off/on/reset
  授权）和 `mcu0`（always_on，仅 on/reset 授权），验证成功
  off/on/reset、未授权 suspend 与 always-on off 的 Denied、兄弟域
  隔离和每次 On/Reset 后的 child 重新启动。

## 限制

- 只有 bare-metal firmware；子域 Linux/RT-Smart、child DTB/initrd、
  per-domain DTB patching 未实现。
- 单 child hart；child 只允许固定五类 unit；child 无 UART 输入、
  无中断驱动 payload、无 MTTCG。
- guest PowerControl 只在 boot 路径服务；generic Platform/Scheduler
  仍未 drain guest 请求，且完成是轮询而非 IRQ。
- root 目标的 guest power 请求在 boot 路径返回 NotSupported；passive
  子域无执行效果。
- `BootDesc.sequence` 仍不解释；`BootSequencer` 执行器未实现。
- 不支持 child-only boot；root 必须可 boot。
- K230/DPU 特殊多 OS 路径未迁移到 Domain。

相关：[[manifest-authoring-model]]、[[boundary-channel-abi]]。
