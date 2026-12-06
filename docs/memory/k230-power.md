---
name: k230-power
description: "K230 SYSCTL 电源域/PLL/hardlock 建模：power page 0x91103000 的 ctl/state/repair、sysctl_boot 0x91102000 的 PLL lock 位、mailbox 0xA0 的 hardlock 读锁协议，以及 Linux hardlock 驱动缺 +0xA0 的既有告警"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-06T13:10:00+08:00
---

# K230 电源域、PLL 与 hardlock（2026-12-06）

## 电源页 0x91103000

`sysctl_power@91103000`（`SYSCTL_BASE + 0x3000`）。每个域一组
`*_lpi_ctl`（ctl）→ `*_lpi_state`（ctl + 4）：

| 域 | ctl | 域 | ctl |
|---|---|---|---|
| cpu0 | 0x08 | dpu | 0x108 |
| cpu1 | 0x18 | hi | 0x118 |
| ai | 0x28 | ls | 0x128 |
| disp | 0x3C | sec | 0x138 |
| shrm | 0x68 | isp | 0x148 |
| vpu | 0x7C | pmu | 0x158 |
| mctl | 0x9C | repair_status | 0x160 |

- 开/关：写 ctl 的 `BIT(1)`（on）/`BIT(0)`（off），同时带写使能
  `BIT(17)`/`BIT(16)`；状态位互斥。
- `repair_en = BIT(4) | BIT(20)` 写入同一 ctl 偏移；随后
  `repair_status & 0x7` 必须非 0，否则 `k230_power_on` 报 repair fail。
- 之前 `rhetsim-misc-k230` 只按小偏移（0x3C 等）锁存，漏了 0x3000
  页偏移：内核轮询 `0x91103040` 读回 0，每次启动打印
  `[K230_POWER]:Error: k230_power_on disp_domain power on fail`（每轮
  启动 10–14 次，DSI/DRM 绑定前后都有）。现在按页偏移建模，状态互斥
  锁存并补齐 repair_status。

## PLL lock 与分频启动值（sysctl_boot 0x91102000）

- pll0..3 的寄存器块：divide 0x00/0x10/0x20/0x30、bypass +4、gate +8、
  lock +0xC（bit0 = locked）。
- 内核 `k230_clk_pll_recalc_rate` 在 lock 位为 0 时打印
  `[ERROR K230_CLK]:pll pllN is unlock.` 并返回 0 速率。模型对四个 lock
  寄存器恒返回 bit0=1（视为已锁定）。
- 速率公式：`24MHz * (fb+1) / (ref+1) / (out+1)`。模型未写 divide
  寄存器时读回 0，四个 PLL 全按 24 MHz 计算，所有派生时钟都错。现在
  `new()`/`reset()` 预置与 BootROM/U-Boot DDR init 一致的启动值：

  | PLL | 频率 | cfg0 | 依据 |
  |---|---|---|---|
  | pll0 | 1.6 GHz | fb=199, ref=2 | TRM 默认 |
  | pll1 | 2.376 GHz | fb=98 | TRM 默认 |
  | pll2 | 2.664 GHz | fb=110 | U-Boot DDR init 写入值 |
  | pll3 | 1.6 GHz | fb=199, ref=2 | TRM 默认（CPU1/KPU DVFS） |

  gate 寄存器保持复位值（0）：实验表明把 bit2 置为已使能会改变自建
  RT-Smart 的时钟消费者行为，`k230-rtos` 复现 Linux 内核页表损坏
  （`Bad page map`，`S50sshd` 中崩溃）；只预置分频值即可让 Linux 与
  RT-Smart 两侧读到正确速率，gate 仍由 guest 按需写入。guest 对
  divide 的写入同样覆盖默认值。

## hardlock（mailbox 0x91104000 + 0xA0）

- 真实 hardlock 数组在 `MAILBOX_BASE + 0xA0 + num*4`；RT-Smart 驱动
  `kd_hardlock_lock` 用 `0xA0 + ioremap(MAILBOX_BASE)`。协议：读 0 获取
  （读的同时置位）、再读非 0、写 0 释放。
- 模型在 `rhetsim-io-mailbox` 的 `0xA0..0x29F` 实现 128 个信号量。
- Linux 的 `canaan-hardlock` 驱动**漏了 `+0xA0`**：`readl(base + num*4)`
  读的是 mailbox 寄存器。`hardlock-3` 读到 mailbox STATUS（通常 0），
  于是打印 `hardlock-3 unlock failed`。这是宿主机内核驱动的偏移 bug，
  真机同样会打印；模型不为此伪造 mailbox 状态（IPCM 握手依赖这些寄存器）。
  RT 侧使用正确偏移，不受影响。

## 验证

- 单测：`rhetsim-misc-k230` 10 项（电源 on/off 互斥、repair_done、PLL
  locked、按驱动公式复算四个 PLL 速率与 gate），`rhetsim-io-mailbox`
  7 项（hardlock 读锁、不影响 mailbox status）。
- `k230-official-rt`/`k230-ai` 新增负检查：Linux 日志不得出现
  `[K230_POWER]:Error` 或 `[ERROR K230_CLK]`。
- 实测 official-rt：电源域和 PLL 错误清零，DSI/DRM 正常绑定，登录、
  IPCM 握手与 demo 标记全部通过（细节见 [[k230-official-rt]]）。
- 因果实验（2026-12-06）：只去掉 PLL 默认值（保留 lock/power/hardlock）
  时 `k230-rtos` 通过；加回四个分频值、不加 gate 位仍通过；加回 gate
  位则 `k230-rtos` 失败（Linux 页表损坏）。因此 gate 位保持复位。

相关：[[k230-official-rt]]、[[k230-media]]、[[k230-reference]]。
