---
name: active-child-boot
description: F1.9–F1.11 per-domain boot 资产、单/多 hart bare-metal/Linux active 子域：ChildMachine、scope 门控、Channel 子侧视图、guest PowerControl、child console/stop marker 与测试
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
- active child 策略（不满足时 plan 报原因，boot 前失败）：
  - root 的直接子域且无嵌套子域；
  - `execution = { local = "deterministic" }`（必须独占 scope）；
  - F1.9 初版只允许 firmware；F1.11 起允许 kernel/initrd/dtb/append
    （见下文），firmware 仍必需；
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

## F1.11.1 active child Linux（2026-12-09）

- 策略（`boot_plan.rs` 的 `active_child_reason`）：
  - active child 接受 `[domains.boot]` 的 kernel/initrd/dtb/append 及
    `*_addr`；firmware 仍必需（OpenSBI 是入口）。
  - 声明路径必须非空；`kernel_addr` 需要 kernel；`initrd` 需要 kernel；
    `initrd_addr` 需要 initrd；`append` 需要 kernel；`dtb_addr` 可单独
    存在（指定生成 DTB 的放置地址）。
  - firmware/kernel/DTB/initrd 的声明或默认地址必须落在 child DRAM 内。
  - Linux child（有 kernel）要求 UART IRQ < PLIC `num_sources`（默认
    64）且 PLIC contexts >= 2。
  - 仍要求恰好一个 CPU/DRAM/CLINT/PLIC/UART、只有 mem+irq bus；
    `plan_assets` 默认 offset 为 kernel +0x200000、DTB +0x2000000、
    initrd +0x3000000（DRAM base 0x80000000 时即标准 virt 布局）。
  - `DomainBootPlan.dtb_generated` 让 `--print-boot-plan` 打印
    `dtb generated from the domain view`。
- Child DTB（`tools/rhetsim-cli/src/child_boot.rs`）：
  - `DomainView::to_manifest()` 把 child units/buses/effective boot 投影
    为 flat manifest；缺 `cpu_type` 的 CPU 注入 `rhetsim-rv64imac`。
  - `DtbBuilder` 使用 `DtbOptions.include_test=false`（root quick 路径
    默认 true 不变），不输出 SiFive test/syscon/poweroff/reboot 节点。
  - 默认 bootargs `earlycon=sbi console=ttyS0 printk.time=1
    rhetsim.domain=<path>`；`boot.append` 非空时原样使用。
  - 显式 `[domains.boot] dtb`：读取后校验 CPU node 数等于 child CPU
    unit 数（F1.11.1 为 1），再 patch `/chosen` bootargs/initrd。
- 加载与执行：
  - `ChildBootAssets` 在 reboot loop 前只读取一次，boot/On/Reset 复用
    同一份字节；日志前缀 `  child 'dpu0' <kind>`。
  - 先做 pairwise 重叠和 DRAM 范围校验，再按 fw→kernel→DTB→initrd
    加载；DTB 校验 magic/totalsize。
  - stock `fw_jump.bin` 跳到绝对 `0x80200000` 并把 FDT 复制到
    `fw_addr+0x2200000`；loader 为
    `[landing, landing+dtb_len+0x1000)` 留空（DTB 正好加载在该地址时
    除外），避免覆盖 kernel/initrd。
  - 每个 hart `pc=fw entry`、`a0=hartid`、`a1=dtb_addr`；bare-metal
    child 仍 `a1=0`。child CPU 调用 `set_dram_direct`，与 root 一致。
- 测试 `scripts/tests/active-child-linux.sh`
  （`./run.sh test active-child-linux`）：
  - `dpu0` 在标准 virt 独立地址空间运行 fw_jump + Image + initramfs，
    DTB 从 DomainView 生成；root 在 7000ms 注入 `sleep 20`，child
    到达 `RHETSIM_INIT_OK` 后 root `poweroff -f`。
  - 必须用 interactive：batch 模式仍以 root 的 `RHETSIM_INIT_OK`
    提前停止，会截断 child Linux。
  - 默认 timeout 300s：虚拟时间推进约 3–4x wall，20s guest sleep 需要
    足够 wall 预算。
  - root 断言用整行匹配（`grep -qxF`），否则会匹配到注入脚本的
    命令回显 `~ # echo ROOT_CHILD_LINUX_OK`；child 日志用子串匹配。
  - 断言 child `OpenSBI v`/`Linux version`/`rhetsim.domain=dpu0`/
    `RHETSIM_INIT_BEGIN/SLEPT/OK`，simulator 的资产加载行和
    `machine=built`。

## F1.11.2 multi-hart + child console（2026-12-09）

- 策略：active child 允许 N 个 CPU unit（expanded v2 无 `count`，必须
  显式列出多个 `[[domains.units]]`），仍要求恰好一个
  DRAM/CLINT/PLIC/UART。
  - 所有 CPU 的 `mem_base`（默认 child DRAM base）必须相同；
  - CLINT `num_harts`（默认 1）`>= N`；
  - PLIC `num_contexts`（默认 2）`>= 2N`；
  - 错误在读取资产前报出，文案与 `DtbBuilder` 一致，便于预检 grep。
- `ChildMachine` 按 CPU unit 声明顺序逐 hart 构建：
  - `hartid=i`、`initiator=i`，各自 `cpu_type`/`mem_base`；
  - CLINT `MTimer`/`MSoft`/`SSoft`/`STimer` 按 hart；
  - PLIC `MExt`=context `2i`、`SExt`=`2i+1`；
  - CLINT/PLIC 尺寸取 `max(config, N/2N)`（与 root 的 auto-widen 一致）；
  - 每个 CPU 都 `set_dram_direct`；bare-metal `boot()` 也调用
    `boot_harts`，所有 hart 以 `a0=hartid`、`a1=0` 启动。
- 生成的 child DTB 已按 manifest 顺序输出 `cpu@i` 和 per-hart
  `interrupts-extended`；显式 `[domains.boot] dtb` 的 CPU 数校验保留。
- `--child-uart-input-at <domain>:<ms>:<path>`（repeatable）：
  - 启动时读取一次文件，ms 按 root DTB timebase 转 tick；
  - boot loop 中虚拟时间到达且 child machine 存在时
    `ConsoleIo::push_input`；Off 的 child 保留待发（On 后发送），
    Suspended 入 FIFO；sent 只在真正 push 后置位，每次 boot 重置；
  - 下一个未发送 tick 并入 idle deadline，batch idle jump 不会过冲；
  - 未知/root/passive domain 在启动前报错退出。
- `--child-stop-marker <domain>:<marker>`（repeatable）：
  - 配置后抑制 root `RHETSIM_INIT_OK` 提前停止；
  - 每个 child 的 UART 输出维护 tail，按**完整行**（去 `\r`）匹配
    marker，避免匹配 tty 回显的 `~ # echo ...`；
  - 所有配置 marker 命中才成功；batch 成功只认 child marker，root
    poweroff / “as init process” 不能掩盖未达成；
  - 未配置时 batch 行为不变。
- IRQ 驱动 bare-metal child：`active-child.sh --irq`（target
  `active-child-irq`）：
  - child 配置 PLIC source 2（priority=7、context 0 enable bit2、
    threshold=0）、`mtvec`、`mie.MEIE`、`mstatus.MIE`；
  - WFI 等中断；handler claim → 读 DATA0 → 写 DATA1 → IRQ_ACK →
    complete → 打印 `CHILD_IRQ_SEEN/OK` → ECALL halt；
  - root 写 DATA0 后写 DOORBELL `0x24` 触发 child IRQ；
  - 两个编码坑：M-mode ECALL 会跳 `mtvec`，halt 前需清零 `mtvec`
    （否则递归进 handler）；CSR 立即数置位用 CSRRSI（funct3=6），
    不是 CSRRS（funct3=2）。
- 测试：
  - `scripts/tests/active-child-linux-smp.sh`：2-hart child Linux，
    batch + timed child input + child stop marker；断言
    `smp: Brought up 1 node, 2 CPUs`、`CPU1` 列、整行
    `CHILD_CONSOLE_OK`、child marker 停止和 `Boot SUCCESS`。
  - `active-child-irq`：断言 `CHILD_IRQ_BOOT/SEEN/OK`、root reply
    `0x0D0C0DE0`、child halted。

## 限制

- active child 支持单/多 hart；仍无 child UART interactive attach
  （只有 timed 注入）、无 child MTTCG；child-side DTB 没有 boundary
  节点，child 尚不能通过 Linux 驱动访问 Channel。
- child Linux 只支持标准 virt 地址布局：stock `fw_jump.bin` 绝对跳
  `0x80200000`，换 DRAM base 需要重新构建 firmware。
- batch child-aware stop 是 opt-in；未配置时仍以 root
  `RHETSIM_INIT_OK` 提前停止，child 输出可能被截断。
- 配置 marker 但 child 断电/未启动时 marker 永远达不到，运行以
  INCOMPLETE 失败。
- guest PowerControl 只在 boot 路径服务；generic Platform/Scheduler
  仍未 drain guest 请求，且完成是轮询而非 IRQ。
- root 目标的 guest power 请求在 boot 路径返回 NotSupported；passive
  子域无执行效果。
- `BootDesc.sequence` 仍不解释；`BootSequencer` 执行器未实现。
- 不支持 child-only boot；root 必须可 boot。
- K230 特殊双核路径未迁移到 Domain；DC-1 x86+DPU 已用 adapter 表达
  （见 [[dc-1-x86-dpu]]），DPU 内层仍是设备内部 host 线程。

相关：[[manifest-authoring-model]]、[[boundary-channel-abi]]。
