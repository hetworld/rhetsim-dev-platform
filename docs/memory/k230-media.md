---
name: k230-media
description: "K230 媒体链路（K4.3）：I2C/GPIO/SYSCTL、CSI/ISP、DSI、VSE 模型，合成帧注入与官方 fastboot_app 推理循环验收"
metadata:
  type: project
---

# K230 媒体链路（K4.3）

## 结论

官方 `CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img` 在模拟器上按原样运行：

- CPU0 Linux 启动到 `canaan login:`；
- CPU1 官方 big-core RT-Smart/MPP 启动，`fastboot_app.elf` 走完
  sensor → ISP → VICAP → VO/DSI 初始化；
- 进入 `kd_mpi_vicap_dump_frame → model.run → dump_release` 循环，
  nncase 模型持续在 KPU 上执行；
- 合成帧由 ISP MI 输出通道 1 注入（RGB888 三平面），内容确定、带 FNV
  校验和。

验收：`./run.sh test k230-media`（正/负标记 + 重复运行确定性）。
实测：`frames=3 kpu_jobs=31 first_sum=0x568bcdc5`，约 2.0e9 步停机。

## 地址图（SoC `soc/k230.toml`）

| unit | kind | base | size | IRQ |
|---|---|---|---|---|
| i2c0..4 | `rhetsim-io-i2c-dw` | `0x91405000 + i*0x1000` | 0x1000 | 21..25 |
| gpio0/1 | `rhetsim-io-gpio-k230` | `0x9140B000/0x9140C000` | 0x1000 | — |
| sysctl0 | `rhetsim-misc-k230-sysctl` | `0x91100000` | 0x4000 | — |
| isp0 | `rhetsim-io-k230-isp` | `0x90000000` | 0x8000 | mi=127 fe=128 irq=129 |
| vse0 | `rhetsim-io-k230-vse` | `0x90008000` | 0x1000 | dwe=130 irq=204 |
| csi0 | `rhetsim-io-k230-csi` | `0x90009000` | 0x7000 | — |
| dsi0 | `rhetsim-io-k230-dsi` | `0x90850000` | 0x1000 | — |

`sys-bus` initiators 含 `isp0`（initiator 5）和 `vse0`（initiator 4），
二者通过 `MemBus::write_bytes` 把合成帧写进 VB 物理缓冲。

## I2C（DesignWare，轮询模式）

`components/io/rhetsim-io-i2c-dw`：按 RT-Smart `drv_i2c.c` 的状态机实现，
`IC_ENABLE_STATUS` 一次轮询即跟随，`IC_STATUS` 的 TFE/TFNF/MA/RFNE、
`IC_DATA_CMD` 的读/写/STOP/RESTART、clear-on-read 寄存器均按驱动语义。
slave 为 `RegisterSlave`（OV5647 16 位指针/8 位数据，LT9611 8 位指针）。

- OV5647 预设 `0x300A=0x56`、`0x300B=0x47` 及曝光寄存器；
- LT9611 所有读返回 0（HPD 断开，显示链路允许失败）；
- OV5647 `0x0100`（stream on/off）写入可挂 `StreamHook`。CLI 把 hook
  接到 ISP：stream on 是合成帧的时钟源。

## ISP

`components/io/rhetsim-io-k230-media/src/isp.rs`。

寄存器语义：

| 偏移 | 语义 |
|---|---|
| `0x3D60` | 控制/状态；bit0 = MI pending，ISR 会改写回 `(v & ~3) \| 2` |
| `0x3D74` / `0x3D78` | MI/帧 pending 读 / 写清除 |
| `0x16D0` / `0x16D8` | MI 输出路径完成锁存（bit0..5 + bit12）/ 写清除 |
| `0x5C4` / `0x5C8` | 全局 ISP MI 状态（本路径不用） |
| `0x143C` | MI 输出通道 1（RGB888P）使能 |
| `0x1440/0x1444` | chn1 R 平面地址/字节数 |
| `0x145C/0x1460` | chn1 G 平面地址/字节数 |
| `0x1468/0x146C` | chn1 B 平面地址/字节数 |

内核 MI ISR（`isp_mi_irq_isr`）在 `0x3D60.bit0` 置位时读 `0x3D74`、写
`0x3D78` 清、并把 `0x16D0` 的位转成每通道 buffer 事件。模型在
sensor stream on 后、chn1 三平面已完整编程时：

1. 置 `0x3D60 = 0x103F`、`0x3D74 |= 0x1002`、`0x16D0 |= 0x3F`；
2. 向三个平面缓冲写入 `crate::frame::pattern(2, frame, plane, size)`；
3. 拉起 IRQ 127，内核 ISR 排事件、唤醒通道线程；
4. 记录帧计数和首帧 FNV 校验和。

关键约束（踩过的坑）：

- **IRQ 线只由 `0x3D74` pending 驱动**。把 `0x16D0` 也并入线判定会让
  ISR 在清 `0x3D74` 后、清 `0x16D0` 前仍保持高电平，导致同级中断重入
  风暴（trace 从 1.4 万行涨到 660 万行）。正确的时序是：pending 清掉
  即落线，ISR 继续在本次中断里排空路径锁存。
- **首帧必须在 sensor stream on 之后注入**，不能在 ISP 配置中途
  （chn1 使能写时）触发，否则会打断驱动配置。
- **注入有上限**：`--k230-media-frames N` 达到 N 帧后 ISP 完全静默。
  demo 会继续消费内核已排队的 VB 缓冲（实测 31 次推理）。不要每帧都
  写 2.7 MB 像素：那会把 guest 步进拖到 1 小时以上。

## DSI（显示链路）

VO 线程在 `sample_vivcap_init` 之后被 `pthread_join`，它必须能返回；
否则主线程永远进不了 dump 循环。DSI 驱动的两个轮询是本链路的隐藏
死锁点：

- `k230_dsi_config_4lan_phy`：轮询 `0x908500B0 == 0x1FBD`
  （lane-ready）；
- `k230_dsi_phy1_config`：轮询 `0x908500B8 == 0x580`
  （PHY lock）。

未建模时未映射读恒为 0，VO 线程死循环。`rhetsim-io-k230-dsi`
（0x1000 窗口）合成这两个状态，其余寄存器读回最后写入；VO/DSI 的
真实输出不建模，显示仍被视为"可失败、被忽略"。

## VSE

`vse.rs` 保留为第二条合成帧源：MI 控制 `0x800`、通道块
`0x810/0x8B0/0x950`、mask `0xA40`、status `0xA50`、clear `0xA58`，
按 plane 地址/大小写确定性 pattern 并拉 IRQ 204。官方 demo 的 chn1
dump 实际走 ISP MI 路径，VSE 未被编程（0 次访问）；VSE 模型用于
其他在线/离线输出路径和后续复用。

## 停机与验收

CLI `--k230-media-frames N`（0 = 不限）配置 ISP/VSE 的帧上限，
`--k230-media-jobs M` 给出限定帧对应的 KPU 作业总数（pinned kmodel
下 3 帧为 31）。停机条件（`boot_riscv_linux` 批循环）：

1. 合成帧计数 ≥ N；
2. KPU 作业数 ≥ M：demo 每次推理完成才调用 `dump_release`，
   因此该计数是“最后一批受限帧已推理完”的确定性信号。

满足后打印
`k230-media: frame limit reached: frames=N kpu_jobs=M` 并停机；退出时
打印 `k230-media: summary frames=N kpu_jobs=M first_sum=0x...`。
带作业目标的运行以媒体链本身为成功判据，停机发生在 Linux exec init
之前，CLI 记为 `Boot SUCCESS: media chain completed before the Linux
init process`；只给 `--k230-media-frames`（无作业目标）时保留旧的
`as init process` 停机条件。若帧上限已到但 1e9 步内 KPU 未达标，则打印
`without a KPU completion` 后兜底停机（测试会因作业数不符而失败）。

停机不再依赖 Linux 登录时序或 init 时刻，demo 也不会走到第 N+1 次
dump 的 1000 ms 超时，因此 `kd_mpi_vicap_dump_frame failed` 重新作为
致命失败串。

`scripts/tests/k230-media.sh` 的断言：

- 正标记：Linux kernel（`Linux version 5.10.4`，不要求登录/init）、
  `OpenSBI v0.9`、`RT-SMART Hello RISC-V`、`msh />`、
  `press 'q' to exit application!!`、frame limit/summary；
- 负标记：sensor/ISP/VICAP 初始化/启动、dump_frame 与 dump_release 的
  失败串均不得出现；
- `frames == N`、`kpu_jobs == M`、首帧校验和存在；
- `K230_MEDIA_REPEAT` 重复启动的 summary 必须完全一致。

## 相关

- [[k230-official-rt]] — 官方 RT-Smart/msh 与 RVV 子集
- [[k230-modeling-plan]] — K4 阶段与验收
- [[k230-rvv]] — RVV 子集（demo 用户态使用）
- [[k230-reference]] — K230 地址图与硬件资料
