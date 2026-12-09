---
name: manifest-authoring-model
description: Manifest 双层模型：作者面保持 units/buses/channels/attach 简单，Realizer 展开成 domains/boundaries/scopes；Domain 不是用户必填项
metadata:
  type: project
---

# Manifest 作者面与运行时展开（2026-12-07）

**决策：** Manifest 分两层：

1. **作者 manifest（简单）**：`units` / `buses` / `channels` / `attach` / `boot`；
   不需要写 `domains` / `execution` / `boundaries`。
2. **展开 manifest（运行时/高级）**：`domains` / `boundaries` / `execution` /
   `power_grants`；由 Realizer 生成，也可由高级用户手写覆盖。

Domain / ExecutionScope / Boundary 是**运行时契约概念**，不是日常配置概念。

## 默认与推导

- 所有 `units` 默认属于根 Domain；现有 v1 平铺 manifest 自动包成根域。
- Composite 的子域由 **ComponentClass 声明**，用户只实例化组件，不展开子域。
- `execution` 默认 `inherit`；`local` / `passive` 只在组件类或高级 manifest
  显式声明。
- 常见边界用 preset/声明生成：PCIe `attach` → `PcieFunction`；
  `[[channels]] kind = "mailbox" | "scmi"` → `ChannelBoundary`。
- 电源/复位授权默认最小权限或 preset；SCP/AP 等高级拓扑可显式。

## 渐进披露

| 层级 | 用户写什么 | 展开 |
|---|---|---|
| **L0 扁平** | `units` + `buses` + `boot` | 包成根 Domain；兼容现有平台 |
| **L1 组合** | 实例化 composite + `channels`/`attach` | 组件类声明子域；preset 生成 boundary |
| **L2 显式** | `domains` / `boundaries` / `power_grants` | 多 die、SCP、安全域、跨域语义 |

## 仍应显式

- 跨域通道：谁和谁通信；
- 电源/复位授权：谁能关谁；
- 安全/信任边界：不能靠猜；
- 多 die / chiplet 物理拓扑。

## 避免"魔法"

- `--print-expanded` / `--flatten` 显示展开后的 Domain/Boundary/Scope；
- preset 默认行为写入组件类文档；
- 用户可随时显式覆盖推导；
- 校验错误说明推导来源（例如 attach=pcie0 生成了 PcieFunction）。

**Why:** 如果要求每个用户手写 `[[domains]]`/`[[boundaries]]`/`execution`，
Manifest 会从"平台描述"变成"对象模型编程"，普通平台配置成本过高。
运行时模型可以丰富，作者面必须简单；Domain 是框架内部结构，不是必填项。

**How to apply:** Manifest 格式按两层设计；契约文档描述展开后的运行时模型；
文档与示例先展示 L0/L1 简单形式，再给 L2 高级用法。新增格式能力时先问：
"普通用户需要写吗？" 不需要就默认推导 + 可覆盖。

## F1.1–F1.4 实现状态（2026-12-08）

- L0 作者 manifest 保持 `units/buses/boot`；v2 `ExpandedManifest` 可手写为
  独立输入（`schema_version = 2` + `[[domains]]`），loader 自动识别。
- 域树规则：根 id 固定 `"root"`；非根域 id 为单段，`parent` 指向已存在域；
  路径由 `parent.child(id)` 组成；声明顺序不限，canonical 顺序为 root first、
  父先于子。域内 unit/bus id 唯一；所有引用必须本地解析，跨域引用报错并
  提示走 Boundary。
- `execution` 支持 `inherit` / `local = "<mode>"` / `passive`；沿 parent 链
  解析有效绑定；singleton 按域检查；Passive 域拒绝可执行 unit。
- CLI：`--list-domains` 打印域树、boot 角色与 scope；`--list-scopes` 打印
  分配表；`--print-expanded` 输出 canonical v2；`--flatten` 只接受单域。
- F1.2 起 boot 直接消费 `DomainView`（所选域的 units/buses），不再合成扁平
  Manifest；预检在读取固件/内核/DTB/initrd 之前检查单域和
  DRAM/CLINT/PLIC/CPU 必需单元。
- F1.3 起多域 boot 允许 root + 有效绑定为 `passive` 的子域：子域由 Realizer
  单独 realize 并隔离持有，不执行、不与 root 通信；active 子域在读取资产前
  报错。Passive 子域含可执行 unit 会被拒绝。
- F1.4 起 Platform 分配 `ExecutionScope`：root `inherit` 默认 Deterministic，
  `local` 新建 scope，`inherit` 共享父 scope，`passive` 无 scope；域和 unit 的
  `ResolvedExecution.scope/mode` 被填充。通用平台路径按 scope 分组 units 和
  sync buses，一个 Scheduler 按 scope 门控执行；生命周期支持
  create/start/pause/resume/stop。
- F1.4 的 pause 是“执行暂停、共享虚拟时钟继续”：Paused scope 的 unit 不执行，
  但其 SyncBus 仍随全局时间推进。HostDriven/FreeRunning scope 在通用路径上
  以确定性虚拟时间 best-effort 执行并产生 warning。
- boot 现在按 Expander 语义工作：作者清单的 `count` 会展开为 `id[i]`，
  非空 `templates`/`sub_units` 会被拒绝（之前 boot 忽略这些字段）；关键固定
  id（如 `uart0`/`uart3`）不要与 `count` 混用。
- F1.5 起 expanded v2 顶层可声明 `[[boundaries]]`，目前只有 `channel` kind：
  两侧 side 各有 domain、window 与可选 `irq`/`irq_sink`；side view 由
  Realizer 作为运行时 Unit 注入域 registry 和 MemBus（不写回
  `manifest.domains[].units`），共享状态由 boundary 唯一拥有。Channel 提供
  共享 data 寄存器、双向 doorbell/IRQ、ACK 与 reset 清理；
  `--list-boundaries` 显示声明和解析后的默认 view/bus/window。
- F1.5 先在通用平台路径实例化 boundary；F1.7 起 boot 路径也实例化
  root + passive 子域的 boundary（见下）。
- F1.6 起 expanded v2 可声明 `always_on` 与 `[[power_grants]]`（boundary、
  side、target、actions）。Platform 的 PowerManager 独占 Domain 电源状态
  `Off/On/Suspended/Resetting/Transitioning/Error`；`always_on` 目标禁止
  `off`，未授权请求返回 Denied，控制图必须无环。电源状态映射到
  ExecutionScope：On→Running、Suspended→Paused、Off/Resetting→Stopped；
  Off 后 On 通过 scope restart 完成。Channel 的 capability 增加
  `power_control`，请求经 `Platform::request_power(boundary, side, target,
  action)` 提交；`--list-power` 显示 always_on、初始 scope 与 grants。
- F1.6 的电源转换要求每域独立主 scope；inherit 共享 scope 的域返回
  NotSupported；组件本地 scope 随域一起切换。host `set_power` 可绕过
  grant，但仍受 always_on/状态检查。
- F1.7 起 Linux boot 路径也接受 `[[boundaries]]`/`[[power_grants]]`：
  `boot_plan` 为 root + passive 子域构建 boundary 与 PowerManager，
  child side view 正常注入子域，root side view 交给 boot 机器。boot 把
  root 窗口 map 进它唯一的 root MemBus（固定 `sys-bus`）、把 root IRQ
  接到 boot 主 PLIC，reboot 时 reset boundary 后重新 realize；首次 boot
  arm。PowerManager 在 boot 上只提供状态/授权元数据和日志，不执行电源
  转换。含 boundary 的 boot 要求 root 恰好一条 Mem bus，window 不得
  落在 DRAM。
- F1.8 起 boot DTB 为每个 root-side Channel 生成
  `compatible = "rhetsim,boundary-channel"` 节点（reg、可选 interrupts、
  boundary-id/side），guest 可用 busybox `devmem` 访问窗口；新增
  `./run.sh test boundary-guest` 验证 CHNL ID、共享 data 和 DTB 节点。
  详细 ABI 见 [[boundary-channel-abi]]。
- F1.9 起 expanded v2 可用 `[domains.boot]` 为 root/子域声明独立 boot
  资产（root 也可继续用顶层 `[boot]`，两者不能同时非空）；非 root
  不继承。`plan_boot_assets` 在读取资产前完成路径/地址解析和
  active-child 策略校验，`--print-boot-plan` 可内省。F1.9.2 在 Linux
  boot 顺序 loop 中执行 bare-metal active 子域：子域有独立
  CPU/DRAM/CLINT/PLIC/UART、local scope 和 child-side Channel view，
  子域 UART 可写独立日志；详见 [[active-child-boot]]。
- F1.10 起 Channel 窗口 `0x30..0x3C` 提供 guest PowerControl：
  POWER_REQ/POWER_STATUS/POWER_ACK/POWER_STATE。请求目标是对端域，按
  `[[power_grants]]` 授权后由 boot loop 应用到 active child 的 scope 和
  ChildMachine（off 停止、on/reset 重建、suspend/resume 保留）；结果
  轮询回写。always_on 的 off grant 仍由 validator 拒绝；root/passive
  目标在 boot 路径返回 NotSupported。ABI 见 [[boundary-channel-abi]]。
- F1.11 起 active child 可用 `[domains.boot]` 声明 firmware + kernel +
  initrd：显式 `dtb` 会校验 CPU 数并 patch `/chosen`；省略 `dtb` 时从
  child `DomainView` 生成，默认 bootargs 带 `rhetsim.domain=<path>`，
  不输出 SiFive test/poweroff 节点。child 使用自己的地址空间（标准
  virt 布局 fw `0x80000000`、kernel `0x80200000`、DTB `0x82000000`、
  initrd `0x83000000`），stock `fw_jump` 的 FDT landing zone 由 loader
  预留。F1.11.2 起支持多 hart：显式列多个 CPU unit，CLINT
  `num_harts >= N`、PLIC `num_contexts >= 2N`、所有 CPU 共享
  `mem_base`；boot 为每个 hart 设置 `a0=hartid`。`--child-uart-input-at
  <domain>:<ms>:<path>` 定时驱动 child 控制台，`--child-stop-marker
  <domain>:<marker>` 让 batch 以 child 输出行成功停止。详见
  [[active-child-boot]]。
- F1.12 起 DC-1 可用 v2 manifest 表达：root host 域 + `dpu` 子域
  （`execution = { local = ... }`）+ composite-owned
  `kind = "pcie_function"` boundary；dpu 域用一个 adapter unit 声明
  inner OS/UART/virtio 选项，CLI 将其折叠为现有 x86 unit 的
  `riscv_soc*` 配置，并把该域作为 reserved domain 保留在域树/scope/
  PowerManager 中。`pcie_function` 是声明式 boundary：side 以 unit 为
  锚点，不接受 bus/irq/window；config/BAR/MSI/DMA 数据面仍在设备内部。
  DPU 执行受绑定到该域的 `RunGate` 门控。详见 [[dc-1-x86-dpu]]。
- F1.13 起 EM-1 用 v2 manifest 表达 K230：root 承担契约的 `soc`
  （全部 K230 units/buses），`little`/`big` 是
  `execution = { local = "deterministic" }` 的空执行域，各自用
  `[domains.boot]` 声明镜像；两者之间用 `kind = "channel"` +
  `declarative = true` 的声明式 Channel 表达 IPCM，并声明
  little→big 的 power grant。声明式 channel 只宣称
  `sync + power_control`，side 不接受 bus/irq/irq_sink，也不生成
  side view；vendor IPCM/mailbox 数据面仍属设备模型。CLI 的 EM-1
  adapter 在运行时把 little boot 折叠到 root、把 little/big 改为
  passive，并从 big 域取得大核固件与地址；`--no-init-early-stop`
  防止 batch 在 root init marker 处截断第二个 console。详见
  [[em-1-k230-domains]]。
- 当前限制：guest 可见的 Linux 内核 boundary 驱动、active 子域
  RT-Smart、DmaPort、真实 SCP/MHU/SCMI、Scheduler 运行期电源切换、
  FLR/子域级联 reset、Off 期间 MMIO/IRQ/DMA 丢弃、PowerDomain 细分、
  PcieFunction 数据面/FLR、跨 scope Event/Handshake 与 Boundary
  Timeline 事件、
  per-scope 独立时钟、step、L1 composite 子域展开尚未实现；guest
  PowerControl 只在 boot 路径服务（generic Platform 未 drain），完成
  无 IRQ；active 子域没有 interactive child console attach、child
  MTTCG，也不支持 child-side DTB boundary 节点（Linux 尚不能通过
  驱动访问 Channel）；PcieFunction 目前只有声明式边界与电源门控，
  数据面/FLR 未重路由；声明式 Channel 只有 sync+power_control，
  IPCM 数据面仍是 vendor 设备；EM-1 的 little/big 运行时折叠为
  passive，big 电源门控未接；passive 子域仍不执行，root 仍必须有
  boot 资产。

**Why:** F1.1 先把“域树 + 多域 realize + 内省”做成正式接口；F1.2 让单域
boot 只依赖域视图和预检；F1.3 接通 passive 子域的 realize 管线；F1.4 在通用
平台路径上实现 scope 分配/生命周期/按 scope 调度；F1.5 把“跨域只能通过
Boundary”落成可运行的 Channel（窗口、共享状态、IRQ、reset）；F1.6 补上
Domain 电源状态、always_on、PowerGrant 授权和 scope 映射；F1.7 把 boundary/
PowerManager 接入 Linux boot 的 root 机器；F1.8 让 guest 通过 DTB + devmem
看到并使用 Channel 窗口；F1.9 加入 per-domain boot 资产和 bare-metal
active child；F1.10 让 guest 通过 Channel 发起 PowerControl；F1.11 让
active child 通过 OpenSBI 跑 Linux，F1.11.2 支持多 hart、child 控制台
输入和 batch child marker；F1.12 把 DC-1 的 x86+DPU 拓扑纳入域、
`pcie_function` 边界和 RunGate 电源门控（adapter-first）；F1.13 把
EM-1 的 K230 表达为 soc/little/big 域，用声明式 Channel 表达 IPCM，
再由 adapter 折叠回单台双核机器。

**How to apply:** 新增多域拓扑先用 v2 expanded manifest 表达；跨域
MMIO/IRQ 用显式 `[[boundaries]]`，电源授权用最小权限的
`[[power_grants]]`，不要通过 bus 引用绕过校验；Linux boot 可实例化
root + active/passive 子域的 Channel 和 PowerManager，guest 可用
`rhetsim,boundary-channel` DTB 节点、devmem 和 F1.10 POWER 寄存器验证
窗口与电源控制，但还没有内核驱动；active child 可声明 kernel/initrd
（显式或自动生成 DTB），多 hart 需显式 CPU unit 并同步 CLINT/PLIC
尺寸，仍要求标准 virt 地址布局；
per-domain 电源拓扑使用独立 Local/Passive 域；当多个执行域共享一台
机器的 DRAM/CLINT/PLIC 时（如 EM-1），把它们写成 units=0 的执行域 +
声明式 Channel，由 adapter 折叠，不要为每个核心复制设备树；不要假设
F1.4 的
pause 会冻结局部时钟，也不要依赖 Event/Handshake、Boundary Timeline 事件
或运行期 Scheduler 电源切换。

相关：[[component-platform-vision]]、[[simulator-review]]、
[[component-kit-naming]]、[[dev-platform-layout]]。
