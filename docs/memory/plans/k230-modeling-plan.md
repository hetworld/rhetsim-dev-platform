---
name: k230-modeling-plan
description: "K230 建模计划：machine=board=canmv-k230、soc=k230 的分层、模型清单、KPU/AI2D 接口、保真等级与 K0-K4 阶段"
status: draft
metadata:
  type: project
---

# K230 建模计划（2026-12-05）

**分层决策（已确认）**：遵循 `machine ⊃ board ⊃ soc` 契约。

- **SoC = `k230`**：芯片级单元与地址映射（CPU0/CPU1、PLIC、CLINT、KPU、
  AI2D、PDMA/SDMA、SRAM），不含板卡器件型号。
- **Board = `canmv-k230`**：CanMV-K230 V1.x 实体板（LPDDR3 512MB、TF、
  OSPI NOR、双调试 UART、USB、以太网、OV5647/HDMI、PMU/RTC、启动 strap）。
- **Machine = `canmv-k230`**：与 board 同名；`machine.toml` 引用
  `board.toml`，持有 firmware/OpenSBI、kernel、initrd、DTB、bootargs 与
  启动介质。

即：**machine 引用 board，board 引用 SoC；machine 与 board 同名同身份但
仍是两层，`k230` 只作为芯片名出现在 SoC 层。**

## 1. 目标与非目标

**目标**

- 功能：CanMV-K230 / K230 SDK 镜像能启动（CPU0 Linux + CPU1 RT-Smart），
  能加载 kmodel 并在 KPU 上完成一次推理（分类/人脸检测），能通过
  sharefs/IPCM 在大小核间交换文件与消息。
- 性能：KPU/AI2D/DRAM 给出 L1 分析式延迟/带宽，校准到 datasheet 典型
  FPS；CPU 保持功能级/宽松时序。
- 证据：`fast/balanced/accurate` 预设、JSON+Markdown 报告、可复现假设。

**非目标（首期）**

- CPU/KPU 周期精确、完整缓存一致性、功耗/热/电气模型；
- VICAP/ISP/DSI/DPU(Depth)/GPU/codec/audio 全量媒体链路；
- 完整 RVV 1.0（K3 用全 KPU offload + AI2D 绕开，K4 再补）；
- K230D-Zero/DEMO BOARD 等其它板卡（board 层可后续替换）。

## 2. 目录与分层

```text
platforms/reference/embedded/canmv-k230/
├── machine.toml        # name = "canmv-k230"; board = "board.toml"
├── board.toml          # name = "canmv-k230"; soc = "soc/k230.toml"
└── soc/
    ├── k230.toml       # name = "k230"; CPU0/CPU1、PLIC、CLINT、KPU、AI2D、PDMA、SRAM
    ├── k230.dts
    └── k230.dtb
```

| 层 | 归属 | 内容 |
|---|---|---|
| SoC `k230` | 芯片 | CPU0/CPU1 C908、PLIC 208、CLINT、KPU、AI2D、PDMA/SDMA、2MB 共享 SRAM + 2MB KPU SRAM、芯片地址映射、CPU profile/ISA、SoC DTS |
| Board `canmv-k230` | 板卡 | DRAM（LPDDR3 512MB）、OSPI NOR、TF/SD、UART0/UART3、USB0/1、以太网、OV5647/DSI/HDMI、PMU/RTC、GPIO/I2C/PWM/ADC、启动 strap、板级窗口与 board DTS |
| Machine `canmv-k230` | 可启动组合 | `board` 引用、OpenSBI/firmware、kernel、initrd、DTB、bootargs、启动介质（TF）、场景默认值 |

**迁移**：现有 `platforms/reference/embedded/k230/` 是占位（machine 名
`k230`、通用 virt board、`soc/c908-full`），迁到 `canmv-k230/`；`k230`
只保留为 SoC/CPU 配置档概念。同步更新 boot matrix、实例 profile 与文档中的
`k230/machine.toml` 引用。实例建议 `env/instances/canmv-k230/`（实例名与
machine 一致）。

> 2026-12-07：该占位目录已重命名为
> `platforms/reference/embedded/c908-full/`（machine 名仍为 `k230`），
> 与完整板级 `canmv-k230/` 区分；boot-matrix 的 `c908-full` profile
> 指向新路径。

## 3. 模型清单

| 模块 | K230 能力 | RhetSim 模型 | 层 | 保真 | 阶段 |
|---|---|---|---|---|---|
| CPU0 | C908 800MHz，rv64gcb | `rhetsim-cpu-riscv` 新 profile | SoC | L0/L1 | K1 |
| CPU1 | C908 1.6GHz + RVV1.0 | 同上；RVV 仅声明/桩，K4 子集 | SoC | L0/L1 | K1/K4 |
| CLINT | 定时器/IPI | 复用 `rhetsim-intc-clint` | SoC | L0 | K1 |
| PLIC | 208 外部源，ID 16–223 | 复用 `rhetsim-intc-plic`（`num_sources=223`） | SoC | L0 | K1 |
| KPU | INT8/INT16、稀疏、2MB SRAM | **新 `rhetsim-accel-kpu`** | SoC | L0+L1 | K3 |
| AI2D | Resize/Crop/Affine/Pad/CSC/Shift | **新 `rhetsim-accel-ai2d`** | SoC | L0+L1 | K3 |
| PDMA/SDMA | 8/4 通道 | 新 DMA 引擎（描述符+DMA+IRQ） | SoC | L0/L1 | K1/K2 |
| 共享/KPU SRAM | 2MB + 2MB | `rhetsim-mem-sram` 或专用 bank | SoC | L0 | K1/K3 |
| DRAM | LPDDR3 512MB | `rhetsim-mem-dram` + 带宽/延迟 timing | Board | L0/L1 | K1 |
| OSPI NOR | 32MB 级 | Flash 块设备 | Board | L0 | K2 |
| TF/SD | TF 启动/数据 | 块设备/镜像 | Board | L0 | K1/K2 |
| UART0/UART3 | 双调试串口 | 复用 `rhetsim-io-uart` | Board | L0 | K1 |
| USB0/1 | USB2.0 OTG | 功能模型（按需） | Board | L0 | K4 |
| 以太网 | 100M/1000M | 功能模型（按需） | Board | L0 | K4 |
| 摄像头/显示 | OV5647/DSI/HDMI | 功能占位（图片输入优先） | Board | L0 | K4 |
| PMU/RTC/GPIO/I2C/PWM/ADC | 低速外设 | 简单功能模型 | Board | L0 | K1/K4 |
| IPCM/mailbox | 大小核共享内存+邮箱 | 新小模型 | SoC/Board | L0 | K2 |
| 解压单元 | GZIP ≥400MB/s | 功能加速器（启动镜像） | SoC | L0 | K2 |
| DPU(Depth)/GPU/codec/audio/FFT/SHA | 可选加速器 | 按需增量 | SoC | L0 | K4 |

> 注意：K230 的 KPU 与现有 `rhetsim-accel-npu` 不是同一 ABI；新建
> `rhetsim-accel-kpu`，复用 NPU 的 GEMM/softmax 内核与 timing 模式，但
> 不复用其自定义 MMIO ABI。K230 的 “DPU” 是深度引擎，与平台里的
> “DPU=数据处理单元” 命名区分。

## 4. 接口建模

### 4.1 内存/寄存器

- **DRAM 基址 0x0**（K0 确认：`k230_canmv.dts` 的 `memory@0` + SDK
  `CONFIG_MEM_TOTAL_SIZE=0x20000000`），512MB 布局：PARAM 0x0、
  IPCM 0x0010_0000、RT-Smart 0x0020_0000、Linux 0x0800_0000、
  MMZ 0x1000_0000、AI_MODEL 0x1FC0_0000。
- CLINT 0xF_0400_0000、PLIC 0xF_0000_0000；PLIC source ID =
  TRM bit + 16，外部源 16–223（配置 `num_sources=223`）。
- UART0 0x9140_0000（Linux，IRQ 16）、UART3 0x9140_3000（RT-Smart，
  IRQ 19）；KPU 0x8040_0000、AI2D 0x8040_0C00、PDMA 0x8080_4000
  （IRQ 203）、IPCM 0x9110_4000（IRQ 109–112）、KPU L2 0x8000_0000、
  SRAM 0x8020_0000。
- 完整表与来源见 [[k230-kpu-spike]]。

### 4.2 CPU 与契约

- CPU0：rv64gcb，最高 800MHz；CPU1：RVV1.0（128-bit），最高 1.6GHz。
- **契约缺口**：当前 SoC 校验假定所有 `cpu_type` 与单一 `cpu_profile`
  一致；K230 大小核不同。K1 先用同构 `c908`（两核同 ISA）满足现有契约，
  K4 再扩展 per-CPU profile/RVV，或提前扩展 `cpu_profile` 为列表。
- **K0 确认**：CPU0 为 RV64GCB（无 V），CPU1 有 RVV 1.0；Linux 5.10.4
  CanMV defconfig 未启用 `VECTOR_1_0`，K1/K2a 可不带 V；RT-Smart 内核与
  AI demo 用 `-march=rv64imafdcv` 编译，**K2b 官方 RT-Smart 需要 RVV**，
  否则先自建 no-RVV RT-Smart。
- 频率是 timing 元数据（L1），不影响功能；SoC 层声明，machine 的 DTB
  `riscv,isa` 必须与 SoC 声明一致。

### 4.3 KPU / AI2D

**K0 结论**：KPU 走 **A/C**，AI2D 走 **A**。

- `nncase` 2.10.0 的 K230 runtime 包公开了 GNNE 寄存器布局、指令
  opcode 枚举和逐字段 serialize/deserialize；运行时通过
  `gnne_enable(text_start, text_end, 0)` 执行 kmodel `k230` 模块的
  `.text` 指令流。模拟器按寄存器 + 指令流解释器实现，功能单元语义
  参考 `k230_kernels.h`。
- AI2D 寄存器由 TRM 7.3 完整给出，按 128-bit 寄存器建模。
- **B 仅作降级方案**：官方 runtime 是闭源静态库，shim 需匹配 C++ ABI；
  若 GNNE 位流/重定位无法闭合再考虑。
- 未决项：首函数 `MFU.MEMSET` 后的位流对齐/DSP IL 分派、GNNE MMU/CCR
  语义，需在 K3 用 runtime trace 闭合（见 [[k230-kpu-spike]] 第 11 节）。

### 4.4 双系统与启动

- 启动介质：TF/SD（CanMV-K230）；K1 可先直接加载 kernel/initrd，K2
  再模型 SPL/U-Boot/OpenSBI/压缩镜像/分区。
- 双系统：CPU0 Linux、CPU1 RT-Smart；IPCM 共享内存 + mailbox IPI；
  sharefs 由 guest 协议实现，模拟器提供共享内存和块设备。
- 中断：KPU/AI2D/PDMA/UART 走 PLIC；大小核 IPI 走 CLINT/mailbox。

## 5. 保真与性能模型

- **L0**：所有启动/推理路径功能正确。
- **L1 分析式**：
  - KPU：MAC 阵列利用率、INT8/INT16、SRAM/DDR 带宽、DMA 延迟、队列深度；
    用 datasheet 的 ResNet50 ≥85fps、MobileNetV2 ≥670fps、YOLOv5S ≥38fps
    校准，报告校准误差。
  - AI2D：像素/周期 + 内存带宽；DRAM：3200Mbps 双通道/延迟。
- **L2/L3**：CPU/总线按需，不做全周期精确。
- 报告沿用 N4/D4：`fast/balanced/accurate`、JSON+Markdown、确定性 digest。

## 6. 阶段与验收

### K0 可行性 spike（1–2 周）

- 固定 `kendryte/k230_sdk`；研究 KPU 驱动、nncase runtime、kmodel、
  AI2D 配置、启动镜像/内存 map、RT-Smart sharefs/IPCM。
- 产出 `k230-kpu-spike.md`：接口清单、路线 A/B/C 结论、go/no-go。
- **出口**：确定 K3 第一模型与 KPU 建模路线。

### K1 双核最小平台（3–4 周）

- `canmv-k230` machine/board/soc 落地：CPU0/CPU1、512MB DRAM、PLIC 223
  （外部源 ID 16–223）、CLINT、双 UART；boot Linux 于 CPU0 + CPU1 桩。
- 验收：`test k230` 双核平台启动、两路串口、内存 map；boot matrix 加入
  `canmv-k230` 双核签名。
- **进展（2026-12-05，K1 完成）**：vendor K230 SDK little-core OpenSBI
  payload 内嵌内核，Linux 从 `0x08000000` 启动；vendor OpenSBI 无可用
  HSM，CPU1 留在 OpenSBI（即 CPU1 桩），Linux `maxcpus=1`。`test k230`
  已覆盖 OpenSBI 2 harts、PLIC 223/4 contexts、ttyS0/ttyS1、内存 map
  和 `RHETSIM_INIT_*` 标记。K1 未建模 PDMA/TF/SRAM（顺延 K2）；
  boot matrix 集成也推迟到 K2——K230 固件内嵌内核、initramfs 专用，
  与现有矩阵的共用工件模型不同。K1 期间修正了三个问题：PLIC
  `riscv,ndev` 用最大源 ID 223；CLINT 机器映射改为官方基址
  `0xF_0400_0000`（原误用 `0xF0400000`，导致 SBI timer 从未触发）；
  `idle_wait` 在“已有 pending IRQ”唤醒 WFI 时不再冻结虚拟时间，避免
  停在 OpenSBI 的 CPU1（MSIP pending）阻塞 guest 的 `sleep`。修正后标准
  initramfs 的 `sleep 1` 正常，timer 中断计数非零。

### K2 K230 SDK 镜像启动（3–4 周）

- K2a：TF 镜像/分区、SPL/U-Boot/OpenSBI、解压，官方镜像到 CPU0 Linux。
- K2b：RT-Smart、IPCM/mailbox/sharefs（自建 no-V 或 RVV 前移，见 10.4）。
- 验收：K2a Linux 控制台；K2b sharefs 双向可见。官方 RT-Smart 原样运行
  作为 K2c。
- **进展（2026-12-05，K2a 进行中）**：已解析官方 `linux_system.bin`
  （528 B 固件头 + 4 B 版本号 + legacy multi-uImage：`fw_payload.bin.gz`
  的压缩方法字节是厂商私有值，改成标准 8 后可解压）、`rd` 是 2 字节
  占位、DTB 加载到 `0x0A000000`；内核在 payload `+0x200000`。官方
  Linux 5.10.4 已能在模型上启动，跑过 PLIC/时钟源/SCSI/USB/media 和
  K230 powerdomain/clock 驱动，停在后续驱动初始化（缺 K230 PLL 锁定与
  SDHCI/DW-MSHC 模型）。为跑官方镜像补齐的模型：UART 支持 DesignWare
  APB 32-bit 寄存器布局（`reg_shift=2`、`reg-io-width=4`、earlycon
  `mmio32`）；T-Head PTE 属性位（59–63，含与 Svnapot 冲突的 bit 63）
  按 CPU profile 掩码；M-mode idle 启发式只在 WFI 时停止，避免大 DTB
  扫描被误判为卡死。下一步：SDHCI/DW-MSHC + 块设备、K230 clock/PLL
  桩，然后走 BootROM/SPL/U-Boot 完整链路。
- **进展（2026-12-05，K2a 完成）**：新增 SDHCI/DW-MSHC 主机模型
  `rhetsim-io-sdhci`（SDHCI 3.0 寄存器、PIO、SD 卡），CLI `--sd-image`
  以 MemoryDisk 挂载官方 513 MiB TF 镜像；官方 Linux 5.10.4 以 rw 挂载
  `/dev/mmcblk0p3` 的 ext4 rootfs，运行 `/sbin/init` 与 Buildroot rcS，
  到达 `canaan login:`。过程中补齐三个兼容点：R2（136-bit）响应按
  `sdhci_read_rsp_136()` 的移位做逆变换，CSD 容量按镜像扇区数生成；
  卡的写保护位按 `sdhci_check_ro()` 的语义置位（bit 19 = 可写），否则
  rootfs 只能只读挂载；K230 TRNG 模型 `rhetsim-io-rng`（读 0x2a0）配合
  bootargs `rng_core.default_quality=1024` 让 hwrng 线程为 CRNG 供熵，
  否则 ssh-keygen 的 getrandom() 无超时阻塞；16550 的 MCR 回环位反射到
  MSR（`MCR_LOOP|0x0A` → `MSR=0x90`），否则 5.10 的 8250 autoconfig 把
  DW 串口判为 `PORT_UNKNOWN`，ttyS0 控制台不注册、getty 无法启动。
  `test k230-image` 覆盖该链路。下一步：K2b（RT-Smart、IPCM/sharefs）。
- **进展（2026-12-05，K2b-0 完成）**：CPU1 运行自建 no-V RT-Smart。大核
  固件复用 SDK generic OpenSBI（`FW_TEXT_START=0x0020_0000`、payload
  offset `0x2_0000`、内嵌 K230 大核 DTB），RT-Smart 链接在 `0x22_0000`；
  RT-Smart 以 `-march=rv64imafdc`、关闭 `ENABLE_VECTOR`、改走
  `TICK_USE_SBI` 构建（补丁在
  `env/instances/canmv-k230/patches/rt-smart/`，构建脚本
  `scripts/build-k230-rt-smart.sh`），控制台经 SBI 输出到 UART3。CLI
  增加 `--big-core-firmware`/`--big-core-addr`/`--aux-uart <id>`/
  `--aux-uart-log`，支持大核固件与副 UART 捕获；`test k230-rtos` 同时
  检查 CPU0 的 Linux 登录提示与 CPU1 的 `RT-SMART Hello RISC-V`、
  `msh />`。下一步：IPCM mailbox（0x9110_4000，PLIC 109–112）与
  sharefs 双向可见。
- **进展（2026-12-05，K2b-1 完成）**：Linux CPU0 与 RT-Smart CPU1 经
  SDK IPCM 建立连接，sharefs 双向可见。新增 K230 mailbox 模型
  `rhetsim-io-mailbox`（`0x9110_4000`，4 组，每组双方向各 16 个 2-bit
  门铃计数，SET/CLEAR/STATUS 按通道；每组一条电平 PLIC 线 109–112；
  EN 写入的 soft-reset 位（bit1）不丢弃同一次写入的 enable 位）。
  `scripts/build-k230-rt-smart.sh` 增加 CDK 公共库构建
  （`PLATFORM=k230 CFG=k230_riscv_rtsmart_config`，产出
  `out/node_1/libipcm.a` 及 sharefs/virt-tty/rtt-ctrl），以 `CDK_SRC_DIR`
  链接进 RT-Smart；补丁打开 `RT_USING_IPCM`/`RT_USING_DFS_SHAREFS`。
  CLI 增加脚本化 UART 输入（按 DTB `timebase-frequency` 计的 guest
  时间）与 `--dump-mem`/`--dump-mem-at-ms` 内存转储。关键修复：SiFive
  test finisher 的 QEMU virt 地址 `0x100000` 恰是 IPCM 1→0 共享区；
  它把 DRAM 目标遮蔽后，slave 写的 magic/size 进不了 DRAM，master
  永远在 `ipcm_shared_zone_init` 报 `io mapping failed`。现在 manifest
  目标占用该窗口时不再映射 finisher。双核命名空间：K230 的两个 CPU
  子系统互不缓存一致、各有独立 hartid 命名空间（大核 `mhartid` 读出
  0），每个核访问同一地址的 CLINT/PLIC 时看到自己的本地视图；模型用
  `local_core_view`（按总线 initiator 路由本地 hart 0 / context 0–1）
  表达，RT-Smart 用 BSP 默认的 context 1 即可与 Linux 隔离（此前的
  context-3 补丁已移除）。K230 PLIC 的 claim 读不等待 completion 写
  （厂商 RT-Smart 的 `plic_handle_irq` 循环 claim 且从不 complete），
  PLIC 单元配置 `auto_complete_claims` 模拟该行为，否则 mailbox 门铃
  只会中断一次。`test k230-sharefs` 验证 Linux 写
  `/sharefs/linux.txt` → RT-Smart 读取并写 `/sharefs/rt.txt` → Linux
  读回。
- **进展（2026-12-05，K2c 内核级完成）**：官方 big-core 固件（镜像 p1
  的 `rtt` 组件，gzip 方法字节 9→8）原样运行到
  `RT-SMART Hello RISC-V` 与 `msh />`。`scripts/build-k230-big-core.sh`
  负责提取；CLINT 模型补上 K230/SiFive 风格 S 模式窗口（SSIP `0xC000`、
  STIMECMP `0xD000/0xD004`，`local_core_view` 下按核路由），CPU 增加
  STIP/SSIP 平台线（只清理由该线置的 mip 位，保留 OpenSBI 的软件
  STIP latch）。缺该窗口时官方内核第一次线程延时后 tick 永不返回，
  卡在 `rt_thread_idle_entry` 的 idle hook 循环。官方固件启动到 msh
  后拉起内嵌 `fastboot_app.elf`（nncase demo），其用户态使用 RVV
  （`scause=2`，sepc `0x20055F7D6`，指令 `0x058076D7`）被内核杀掉；
  内核与 msh 不受影响，RVV 子集留给 K3b。Linux 侧 `k_ipcm` 加载后，
  官方 RT-Smart 打出 `<ipcm> phys 0x180000, size 0x79000`，IPCM 共享区
  握手成功。`test k230-official-rt` 验收 UART0 Linux 登录 + UART3 官方
  OpenSBI/MPP/Hello/msh。

### K3 AI2D + KPU（4–6 周）

- 按 K0 实现 KPU/AI2D；跑通 `main.elf + .kmodel`（图片输入，先分类/
  人脸检测）；L1 性能报告。
- 验收：与 nncase PC Simulator 在量化误差内一致；`test k230-ai` 输出
  JSON/Markdown。
- **进展（2026-12-05，K3b 起步）**：CPU 实现 RVV 1.0 子集（VLEN=128），
  官方 `fastboot_app.elf` 可越过 libstdc++/nncase 的向量初始化，模型
  加载成功并持续运行到 `press 'q' to exit application!!`；RT-Smart 的
  IPCM 握手不受影响。关键语义：RT-Smart 靠 `stval` 的指令字做 VS 懒
  使能和重试，非法指令 trap 必须携带指令字；vector load/store 的
  lumop `0x10` 是 fault-only-first（不是保留值）；掩码逻辑（vmor 等）
  与 `vfirst.m` 必须按掩码位向量语义实现（否则 nncase 的模块名比较
  误判，表现为 `terminate:load_model failed`）；`vsetvl`（bit30 判别）
  是内核向量上下文恢复路径；段加载 `vlseg/vsseg` 用于 nncase kernel。
  详见 [[k230-rvv]]。
- **进展（2026-12-05，K3.0 平台/寄存器）**：新增
  `rhetsim-accel-kpu`/`rhetsim-accel-ai2d`（寄存器文件、ctrl 值+写掩码、
  status 握手、电平 IRQ、timeout/intr 影子），canmv-k230 清单加入
  KPU L2 `0x80000000`(2MiB)、SRAM `0x80200000`(2MiB)、KPU
  `0x80400000`(0xC00)、AI2D `0x80400C00`(0x400)，PLIC 189/191，并在
  `boot_riscv_linux` 手工装配；`MemBus` 增加 DMA 字节接口、
  `TraceCategory::Mmio`。guest 探针 `software/k230-ai/probe` 经
  `--romfs` 打入自建 RT-Smart，`test k230-probe` 验证 `/dev/mem` 映射、
  KPU handshake（IRQ 189）、AI2D 触发（IRQ 191）与 L2/SRAM 可写。
  Realizer 集成测试覆盖总线/IRQ 装配。
- **进展（2026-12-05，K3.1 ISA 编码闭环）**：从 nncase 2.10.0 的
  `Nncase.Modules.K230.dll` 反编译源码提取完整编码表：48 个 opcode、
  97 个编码类，16/32 位混合、7 位 opcode、字段 LSB-first、
  `funct3/4/5` selector；伪指令 `LoadImm`/`LoadDdrAddr` 在汇编期展开。
  新增 `components/accel/rhetsim-accel-kpu/src/isa.rs`（表 + `decode()`）
  与 `kpu-disasm` 工具；toy kmodel 340/340、官方 `test.kmodel` 31 函数
  43547 条全部解码（0 unknown），与 nncase `dump_asm` 的 `.sc` 汇编
  清单逐操作数 340/340 一致；97 条穷举往返单测保证每个 selector 可达。
  解释器核心（标量/分支/JAL/load-store/CCR/SS/MMU/END/INTR + 内部
  16×4MiB bank 内存 + L2_LOAD/L2_STORE/L2_LOAD_W + float16 转换，
  23 个单测）已落地；toy 模型首个 L2_LOAD/L2_LOAD_W 后的 L2 内容与
  厂商 `.sc` C-model 逐字节一致；`MFU_ACT1` 的逐通道 linefit 量化
  （每通道 7 个 fp16 参数、fp16 逐步舍入、RNE 转 u8）也已实现并与
  厂商输出 3072/3072 字节一致。DM/PU/ACT0/PDP0 量化卷积流水线
  （权重 24 字节行布局、zero point、ACT0 定点缩放、psum、max-pool、
  fp16 输出与最终 L2_STORE）已实现，toy 全程序 340 条指令可执行到
  `END`。官方 `test.kmodel` 的 31 个 k230 函数已全部抓取：实现 psum
  拆分卷积与精确 ACT0（截断转 fp16、逐卷积行移位、7 字段分段线性
  clamp）后，fn15 的 6400 个输出与厂商逐位一致，toy 全程序输出也逐位
  一致。
- **进展（2026-12-05，K3.1 官方模型全函数执行）**：补齐
  L2_LOAD/L2_STORE 的累计 stride（`rh`/`rc*rh`/`rn*rc*rh`）、
  L2_LOAD_W 与 DM_STORE_OF 的间隙保留、MFU 的 u8/i8/i16/fp16
  反量化与 u8/i8/i16/fp16 量化及 SRC1 空间复制、PDP0 mode 0
  （3×3 depthwise）与 mode 2（max-pool）、分组卷积的按权重块行宽，
  **31/31 个官方函数执行到 `END`**；**30/31 个函数的终态（16 个
  L2 bank × 4 MiB + 4 MiB DDR）与厂商 C-model 逐字节一致**，仅 fn4
  剩 4/25600 个 fp16 乘加舍入点（235/279 字节）。fn6 的非对称 fetch
  padding（sspad）修复同时解决了 fn5–fn31 的其余组卷积函数。
  **KPU 设备已接入解释器**：enable 时同步 L2 表窗口镜像并执行
  start/end PC 之间的程序，错误置位并拉中断；有 3 个总线级功能测试
  （成功作业、未知指令错误、L2 窗口镜像）。
  K3.2 的 AI2D 像素流水线与真实 KPU enable 路径接入仍待实现。
  详见 [[k230-kpu-isa]]。
- **进展（2026-12-05，K3.3 端到端 harness）**：
  `software/k230-ai/harness` 经 `--romfs` 打进自建 RT-Smart，启动时由
  `/bin/init.sh` 运行；`mmz_shim.c` 用 `/dev/mem` bump arena 替代 3 个
  MMZ 符号，arena 固定映射在 `4 GiB + 0x1000_0000` 以满足 runtime
  「KPU 文本指针低 32 位 == 物理地址」的约定（配套 `rt_dev_mem` 固定
  地址 mmap patch）；模型按官方 app 用 `load_model(istream)` 加载，使
  k230 text/rdata section 进入 MMZ。`./run.sh test k230-ai` 启动双核、
  自动跑 `/bin/harness.elf`，KPU 31 个作业全部完成，9 个输出与厂商
  simulator 金标对齐（3 个逐字节一致，其余 max abs diff ≤ 0.0137、
  cosine ≥ 0.9999994），报告 `k230-ai-report.{json,md}`。
  期间修复 CPU RVV 子集缺少 OPMVV `vmul.vv`/`vredsum.vs` 语义的问题
  （nncase CPU kernel 依赖，错误时输出合理但全错）。详见
  [[k230-kpu-isa]]。
- **进展（2026-12-05，K3.2 AI2D 功能路径）**：实现 AI2D 9×128 位寄存器
  窗口解码与 64×64 瓦片执行：tf_bilinear half_pixel（fp64 采样、边界
  clamp、.5 向上取整）与逐通道 constant padding（顶/底 pad 分别位于
  首/末行瓦片的 `w28` 低/高字段）。用 `.sc` 的 AI2D 引擎作为金标
  （KPU `EXTRW` 写寄存器 + 十进制 `--start` 驱动），`--full` 路径的
  AI2D 输出 307200 字节逐字节一致；模型输出与 AI2D 整链金标 3/9
  逐字节一致、其余 max abs diff ≤0.0137。期间补齐 CPU RVV 的
  `vid.v`、`vmvNr.v`、分数 LMUL（mf2/mf4/mf8）与 `vncvt.x.x.w`
  （libstdc++ locale 与 tensor_ops 内核依赖）。`test k230-ai --full`
  已加入报告。详见 [[k230-kpu-isa]]。
- **进展（2026-12-05，K3.3 收口）**：`test k230-ai` 的默认模式改为
  完整链路（720×1280×3 → AI2D → KPU；`--kpu-only` 保留为直接输入
  路径），新增 `--repeat N`：多次启动要求所有 `AI_IN`/`AI_AI2D`/
  `AI_OUT` 哈希一致，报告记录 `runs`/`deterministic`。验收运行
  `--repeat 2` 两次均 PASS 且张量哈希一致；最终报告
  `k230-ai-report.{json,md}`（schema `rhetsim-k230-ai-v1`）包含 AI2D
  逐字节一致与模型 ≤0.0137 的对比结论。K3 里程碑完成。

### K4 可选增强

- RVV 1.0 子集、VICAP/ISP/DSI、DPU(Depth)/GPU/codec/audio、
  K230D-Zero/DEMO BOARD、功耗/DVFS。

- **进展（2026-12-06，K4 契约 + RVV）**：选定并完成「契约 + RVV」线。
  - K4.0：profile 注册表抽为无依赖 `rhetsim-riscv-isa`；新增
    `thead-c908-v`；manifest 允许 per-CPU profile（`cpu_profile` 为默认值
    并物化），校验逐 CPU 有效 profile 与逐 hart DTB ISA（SoC `isa` 为公共
    基线、节点不得 over-claim）；DTB builder 逐 hart 输出；运行时向量
    指令/CSR 同时受 profile V 与 `mstatus.VS` 门控。canmv-k230 变为
    CPU0 `thead-c908-full` / CPU1 `thead-c908-v`，`k230.dtb` 为
    `rv64imac`/`rv64imafdcv`。
  - K4.1：`RHETSIM_RVV_CENSUS` 编码 census；先测基线再硬化，修掉 FP 向量
    误当整数、定点误当逻辑、vnsrl 误当 vncvt、`vl=0` 不 trap、跨步 segment
    静默降级等静默误译。最终构建：`k230-ai` 21 编码/0 trap，
    `k230-official-rt` 17 编码/0 trap（基线中的唯一 trap 是 VS=Off 的
    懒使能信号，已由 census 过滤）。
  - K4.2：补全 whole-register NREG/vlm/vsm、zext/sext、viota/gather/slide、
    div/rem、indexed load/store、跨步 segment、宽化整数；FP 向量、
    vwmulsu、vnsra/vnclip、SEW=64 宽化等显式 trap 留待后续。
  - 回归：`k230`、`k230-rtos`、`k230-official-rt`、`k230-ai` 全部 PASS；
    CPU crate 133 个单测、clippy `-D warnings` 干净。详见 [[k230-rvv]]。

- **进展（2026-12-06，K4.3 媒体链路）**：官方镜像的
  `fastboot_app.elf` 原样跑通 sensor → ISP → VICAP → VO/DSI →
  `dump_frame → model.run → dump_release`。
  - 新增 `rhetsim-io-i2c-dw`（DesignWare 主机 + OV5647/LT9611）、
    `rhetsim-misc-k230`（GPIO/SYSCTL）、`rhetsim-io-k230-media`
    （CSI/ISP/VSE/DSI）。
  - 帧源：ISP MI 输出通道 1（RGB888 三平面）在 sensor stream on 后写入
    确定性 pattern 到内核编程的 VB 缓冲，置 `0x16D0` 路径锁存并拉
    IRQ 127；内核 MI ISR 把锁存转成通道 buffer 事件，demo 的
    `kd_mpi_vicap_dump_frame` 返回并跑 nncase。VSE 保留为第二帧源
    （0x90008000，IRQ 204）。
  - 隐藏死锁：VO 线程 join 前必须完成 DSI 初始化；
    `0x908500B0==0x1FBD`、`0x908500B8==0x580` 两个 PHY 轮询未建模时
    读回 0，VO 线程死循环，主线程永远进不了推理循环。已加最小 DSI
    状态模型。
  - 停机：`--k230-media-frames N` + KPU 作业前进 + 小核
    `canaan login:` 出现，打印 frame limit/summary。
  - 验收：新增 `test k230-media`；实测 `frames=3 kpu_jobs=31
    first_sum=0x568bcdc5`，无 sensor/ISP/VICAP/dump 失败串，重复启动
    summary 一致。详见 [[k230-media]]。

- **进展（2026-12-06，K4.4 RVV 1.0 缺口补齐）**：审计范围内**合法**
  RVV 1.0 编码不再 trap。
  - Stage 0：修宽化整数 `.wv/.wx` 操作数颠倒、add.w 误判为 sub、
    `vwmaccsu/vwmaccus` 混合符号；补 EMUL 检查、整数归约 vstart trap 与
    VXSAT/VXRM CSR。
  - K4.4.0：单宽向量 FP（funct3 1/5 独立解码）；算术/FMA/比较/min-max/
    sgnj/sqrt/class/move/merge/slide/归约，FS 门控、动态 frm、canonical
    NaN、非活跃 lane 不置 flag。
  - K4.4.1：vfcvt/vfwcvt/vfncvt、宽化 FP 算术与归约、vfrec7/vfrsqrt7
    （移植 Spike fall_reciprocal）；按整数有效数实现正确舍入的 int↔FP
    转换（Rust cast 不服从 fenv）。
  - K4.4.2：VXRM/VXSAT 定点平均、vssrl/vssra、vnsrl/vnsra/vnclip/u
    （vncvt 别名自然覆盖），RNU/RNE/RDN/ROD 与粘性饱和。
  - K4.4.3：vwmulsu、vmulhu/vmulhsu/vmulh（128 位中间值）、
    vslide1up/down.vx。
  - 架构保留：SEW=64 宽化/窄化（2×SEW=128 > ELEN=64）、FP16/bf16、
    vrgatherei16、indexed segment、掩码 slide、LMUL>1 组寻址重构。
  - 回归：CPU 单测 161、`rhetsim-tcg` 60、clippy 干净；五个平台测试
    PASS；census 与基线一致（AI 21 HIT/0 TRAP、official 17 HIT/0 TRAP）。
    详见 [[k230-rvv]]。

- **进展（2026-12-06，K4 收口门禁）**：新增 `./run.sh test k230-k4`
  （`scripts/tests/k230-k4.sh`），把 K4.0–K4.4 的验收固化为单个可重复
  门禁：verify-lock、fmt、clippy、RVV 单测、实例构建、五个平台测试，并在
  official-rt/AI 两个负载上顺带采集 census 校验冻结基线（AI 21 HIT/0
  TRAP、official 17 HIT/0 TRAP，SHA 固定）。报告写到
  `<instance>/logs/k230-k4/k230-k4.{json,md}`，含逐步耗时、census 对照
  、K4 出口映射与 FNV digest；任一步或 census 漂移即非零退出。
  - 首次全量运行通过：rhetsim `c367e86`，digest
    `fnv1a64:1ff05306945dabc2`，约 13 分钟。
  - 门禁自身修复：census 期望值 argv 字符串需转 int；libslirp pkg-config
    缺失时提前报错（缓存构建也需要该变量）。
  - cargo target 默认独立为 `$SHARED_DIR/cargo-target-k230-k4`，避免跨
    worktree 的旧测试二进制。详见 [[k230-k4-closeout]]。

- **调研（2026-12-06，媒体加速器）**：官方标准镜像 + 验收负载不访问
  DPU(Depth)、2.5D GPU（GC8000UL）、VPU codec、audio codec。证据：
  标准镜像 DTS 无 DPU 节点；GPU/VPU/audio 的 Linux 驱动未内建或无配置，
  `vg_lite.ko` 虽存在但未被加载且 probe 不读写寄存器；`--trace mmio`
  完整运行 597 次未映射访问全部落在 VO、安全引擎（PUF/RSA/RNG）、USB、
  ADC、WDT/温度计、NOC、PDMA，目标四块零访问。决定不为它们建模型；
  重新评估条件见文档。详见 [[k230-media-accelerators]]。

- **进展（2026-12-06，K4.4 RVV 尾项）**：补齐 K4.4 列出的剩余 RVV 项。
  - 内存组寻址重构：编码宽度按形式区分（unit/strided 是数据 EEW，
    indexed 是 index EEW），数据/index EMUL=(EEW/SEW)×LMUL，段字段
    步进 max(1,EMUL)（修正分数 LMUL 字段折叠），新增 Emul/重叠/按字节
    访问助手、对齐/跨度/require_vm 检查、whole-register NREG 对齐、
    FF lane-0 故障语义。
  - indexed segment（vluxei/vsuxei nf>0，字段/掩码/vstart/重叠规则）、
    vrgatherei16.vv（16 位 index、index EMUL、掩码）、掩码 gather、
    整数/FP 掩码 slide（require_vm、up 形式 rd≠rs2）。
  - 向量 ALU 在 vstart≠0 时 trap；vta/vma 固定为 undisturbed 并用四种
    组合测试锁定。
  - 回归：CPU 单测 174、TCG 60、clippy 干净；`test k230-k4` 通过，
    census 基线不变。保留：vlm/vsm 整寄存器、同宽 ALU/FP 对齐校验、
    FP16/bf16、SEW=64 宽化/窄化。详见 [[k230-rvv]]。

- **进展（2026-12-06，官方 rootfs 用户态 ISA）**：用 `--trace int` 定位
  官方 Linux 用户态的非法指令，修复三类缺口。
  - `th.srriw`（XTheadBb 的 roriw 别名）未实现，导致 ssh-keygen/sshd
    SIGILL；按 funct7 0x0A、5 位 shamt、32 位循环右移+符号扩展补齐。
  - `vsll.vv/.vi/.vx` 与 `vmul` 共用 funct6 0x25，编码门误把整组拒绝；
    修正为 f3 0/2/3/4/6 合法，并更新误标“vmul.vi”的旧测试。
  - 移位立即数是 zimm5（零扩展），通用 VI 路径按 simm5 符号扩展，在
    SEW=64、imm≥16 时移位量错位（23→55）；移位臂改为取原始 5 位。
  - `k230-official-rt` 新增“Linux 日志不得出现 unhandled signal 4”的
    回归检查；修复后 ssh-keygen/sshd 正常。首次启动真正生成 SSH 主机
    密钥，而 SD 是内存副本、每次启动都重算；登录检查测试因此改用预置
    主机密钥的派生镜像（`scripts/k230-sd-ssh-keys.sh`），保持 12e9
    快速路径；`k230-ai` 保留原镜像并加同一 SIGILL 检查覆盖 keygen。
    CPU 单测 176。详见 [[k230-userspace-isa]]。

- **进展（2026-12-06，电源域/PLL/hardlock）**：K4 可选增强的保真收口。
  - `rhetsim-misc-k230`：SYSCTL power page 0x91103000（页偏移 0x3000）
    的 ctl/state 互斥锁存与 repair_status，消除 Linux
    `disp_domain power on fail`；sysctl_boot 0x91102000 的 PLL lock 位
    读作已锁定，并预置 BootROM/DDR init 的四个 PLL 分频值（pll0/3
    1.6 GHz、pll1 2.376 GHz、pll2 2.664 GHz），派生时钟速率按 TRM
    计算，消除 `[ERROR K230_CLK]`。
  - `rhetsim-io-mailbox`：0xA0 起 128 个 hardlock 读锁信号量（匹配
    RT-Smart 驱动 `0xA0 + base`）；Linux hardlock 驱动缺 `+0xA0` 的
    `unlock failed` 作为既有内核 bug 保留，不伪造 mailbox 状态。
  - 回归：official-rt/AI 新增电源/时钟负检查；`test k230-k4` 的单测/
    clippy 扩展到 misc/mailbox crate；详见 [[k230-power]]。

- **进展（2026-12-06，寄存器图完整性）**：启动期被驱动探测但未映射的
  VO/PDMA/WDT/tsensor/timer/PUF/RSA/NOC/ADC/USB 窗口改用通用
  `rhetsim-misc-k230-regs` 单元显式映射（默认读 0、忽略写，与未映射
  行为一致；`readback = true` 可按窗口回环）。地址图完整，
  `--trace mmio` 不再出现这些块的未映射访问。详见
  [[k230-register-map]]。

- **进展（2026-12-06，媒体停机确定性）**：媒体停机改为 KPU 作业数达到
  限定帧的推理总数（`--k230-media-jobs`，pinned kmodel 下 3 帧为 31）。
  demo 每次推理完成才 `dump_release`，作业计数是确定性的“最后一批受限帧
  已推理完”信号；带作业目标的运行以媒体链为成功判据并停在 Linux init
  之前。停机不再依赖登录/dump 超时的竞态，`kd_mpi_vicap_dump_frame
  failed` 重新作为致命失败串。详见 [[k230-media]]。

- **进展（2026-12-06，K5 KPU 性能设备）**：把性能模型做成与功能模型并列、
  **构建时二选一**的设备，二者实现同一套 KPU MMIO/IRQ 契约（窗口、
  ctrl/status/timeout、IRQ 189）。`rhetsim-perf-kpu` 从 `crates/` 移到
  `components/accel/`；`KpuPerf` 是纯性能设备：enable 时从 DDR 快照程序与
  tensor 表，做 count-only 独立重放，按 `KpuTiming` 折算时长并 arm 一个
  CLINT tick 截止点；启动循环在每轮顶部、每次 tick 后与 idle 后 poll，
  到期置 IDLE、拉电平 IRQ，作业只在完成时计数。选择键
  `[units.config] model = "functional" | "performance"`（默认
  functional），CLI `--k230-kpu-model` 供测试覆盖；功能模型新增
  `kpu_steps()`。报告 schema 2，`verification.source` 区分
  functional/performance（性能 source 的 functional_steps/match 为 null）。
  跨模型硬门禁：同一 workload 的功能 boot 与性能 boot 必须给出相同
  jobs/kpu_steps——media 与 AI 实测均为 `jobs=31`、`kpu_steps=43547`、
  `failed_jobs=0`。K4 门禁新增 `k230_ai_perf`/`k230_perf`/
  `k230_perf_device` 三步。退役内嵌计数与独立重放的 MAC 差 1.66%
  （步数/L2/DDR 完全一致）已定位：重放只带程序 + 512 B tensor 表，
  L2 传输只计字节、不填数据，也不跨作业保留 L2，标量 load 读表外数据
  得到的配置在重放中为 0；时长模型在该负载上访存受限，故建模时长不变。
  MAC 不是跨模型校对量，以重放定义冻结。详见 [[k230-perf]]。

- **进展（2026-12-06，K6 AI2D 性能设备）**：AI2D 复用 K5 的双模型模式。
  功能模型补 `Ai2dWork` 实际计数（行/像素/taps/字节/DMA 事务）、共享
  `TilePlan` 的 `measure`、`failed_jobs()`/`work()`；新
  `rhetsim-perf-ai2d` 解码 36 字窗口、按 800 MHz/2 px/cycle + line
  buffer/DDR 带宽 + 每瓦片延迟折算时长，在 CLINT 截止点写回
  `intr_num` 并拉 IRQ 191（纯性能、不写输出）。CLI 用
  `--k230-ai2d-model` 选择，启动循环对 KPU/AI2D 取最小 deadline 并
  同时 poll。独立 `k230-ai2d-perf` schema 1 报告与 checker；K4 增加
  `k230_ai2d_perf` 步骤，`k230_ai_perf`/`k230_perf_device` 扩展为
  两个性能设备。功能 AI 实测 15 个瓦片、172,800 内容像素、134,400
  pad、691,200 taps、1,371,600 源字节；AI2D 输出仍逐字节一致，KPU
  `31/43547` 不变。详见 [[k230-ai2d-perf]]。

- **进展（2026-12-06，K7 端到端流水线性能）**：CLI 侧合成
  `k230-pipeline-perf` 报告（AI2D→KPU 阶段分解、顺序总延迟、整数
  milli-FPS 与 FNV digest）；checker 重算两个 timing 分解并与两份阶段
  报告逐字段交叉校验；`k230-ai.sh` 在双性能模式产出该报告并纳入 repeat
  确定性；新增 `./run.sh test k230-perf-bench`（默认 repeat 2）；K4
  增加 `k230_pipeline_perf` 步骤与退出标准。实测单推理 balanced
  5,866,738 ns（170.452 FPS）、accurate 6,785,686 ns（147.369 FPS）。
  详见 [[k230-pipeline-perf]]。

- **进展（2026-12-06，K8 多帧稳态流水线）**：AI harness 支持
  `--frames N`（1..16，一次 boot 跑 N 次推理，复用 AI2D 源图/builder/
  输入张量，只有帧 0 写导出 scratch）；CLI 新增
  `--k230-pipeline-frames` 与 `--k230-ai-stop-at-done`（辅助 UART
  AI_DONE + Linux init + 设备静默后停机，N=3 从 12e9 步降到 2.33e9）。
  pipeline 报告升到 schema 2：阶段行保持 N 帧聚合，新增每帧行
  （`account(work/N)`，逐字段整除）、每帧顺序 `pipeline` 与
  `steady_state` 串行/重叠上下界；checker/bench/K4 扩展到 frames=3、
  聚合 45/93、每帧 15/31。实测每帧与 K7 相同，聚合 KPU 行含 2,900 ns
  队列 stall，重叠上界 balanced 5,652,388 ns/176.916 FPS、accurate
  6,463,336 ns/154.718 FPS。详见 [[k230-pipeline-steady-state]]。

- **收口（2026-12-06，K8）**：K230 性能建模主线到此完成——功能金标与
  跨模型 work 等价、阶段/流水线/稳态三层确定性报告、独立 checker、
  K4 门禁与可重复 bench 均已闭合并推送（rhetsim `34ed7ad`、platform
  `e5fc402`）。以下为**有明确触发条件才做**的 backlog，不再默认排期：
  1. **共享带宽稳态模型**：当需要 DDR 竞争精度（多核/多设备并发或
     带宽敏感负载）时，把 `overlapped = max(stage)` 细化为带宽感知的
     上下界，报告升 schema 3 并同步 checker/bench/K4。
  2. **性能回归门禁**：当模型参数或设备实现频繁变动、需要容差告警时，
     冻结报告基线并纳入 K4/CI。
  3. **实测重叠流水**：当需要验证理想重叠界（而不是接受双缓冲假设）时，
     在 RT-Smart 侧实现异步/双线程流水并记录设备时间线；风险较高，先做
     可行性验证再立项。
  4. **端到端媒体多帧性能**：当媒体吞吐成为目标时，把
     camera→ISP/VICAP→VSE→KPU 扩展为多帧性能报告。

## 7. 验证与证据

- 组件单测：寄存器行为、DMA/IRQ、AI2D 算子、KPU 算子。
- 平台：boot matrix `canmv-k230`；`test k230`（双核）、`test k230-ai`
  （推理）；全量 closeout 纳入 P2 门禁。
- 功能：kmodel 输出与 PC Simulator 对齐；sharefs 双向。
- 性能：延迟分解可复算；典型网络 FPS 与 datasheet 同量级；确定性报告。
- checker：DMA 越界/对齐、KPU tensor 范围等基础规则。

## 8. 风险

1. **KPU 位流闭合**：GNNE 寄存器与指令 opcode 已公开（K0 确认），但
   首函数 `MFU.MEMSET` 之后的位流对齐/DSP IL 分派/重定位尚未闭合；
   K3 先用 runtime trace 对齐，B（runtime shim）作降级。
2. **RT-Smart 不熟悉**：K1 先用桩/双 Linux；K2 拆 K2a（Linux）+ K2b
   （RT-Smart/分享内存），K2b 可先自建最小 RT-Smart。
3. **RVV 缺失（升级为关键风险）**：RT-Smart 内核/AI demo 以
   `-march=rv64imafdcv` 编译，官方 K2b/K3 二进制会执行向量指令；
   先自建 no-RVV RT-Smart/测试 app，官方二进制兼容需 RVV 子集前移。
4. **媒体链路**：K3 用图片输入，摄像头/显示 K4。
5. **启动镜像/分区复杂**：K2a 按 SPL/U-Boot/OpenSBI 配置逐步替换，
   可先用直接加载 U-Boot/OpenSBI 的快速路径。
6. **契约缺口**：per-CPU profile 仍需扩展（K1 同构、K4 列表）；
   DRAM 基址已确认 0x0；PLIC 208 源只需配置 `num_sources=223`
   （`MAX_SOURCES=1024`，无需改代码）。
7. **许可**：K230 SDK/nncase 的再分发条款需在集成/发布前确认；官方镜像
   与 kmodel 作为用户提供/下载资源，不提交仓库。

## 9. 待确认（K0 后更新）

1. ~~KPU 路线~~：已定 **A/C**（GNNE 寄存器 + 指令流解释器）；B 仅降级。
2. RT-Smart：K2a 官方镜像到 Linux；K2b 自建 no-V RT-Smart；官方
   RT-Smart 原样运行作为 K2c/K3b，需 RVV。
3. RVV：若“官方 RT-Smart/AI demo 原样运行”是硬需求，RVV 子集前移到
   K2b；否则按 no-V 先行走 K4 补 RVV。
4. 资产：官方镜像/kmodel 作为外部下载资源（记录 URL/sha256），
   不提交仓库；自建最小镜像作为可控测试资产。
5. ~~实例名~~：`env/instances/canmv-k230/`（与 machine 一致）。

## 10. 落地细化（2026-12-05）

### 10.1 文件级改动

**rhetsim（模拟器）**

- 新增 `platforms/reference/embedded/canmv-k230/`：
  - `machine.toml`：`name = "canmv-k230"`、`board = "board.toml"`、
    `boot.dtb = "soc/k230.dtb"`；
  - `board.toml`：`name = "canmv-k230"`、`soc = "soc/k230.toml"`，DRAM
    （512MB，基址 0x0）、UART0（Linux）+ UART3（RT-Smart）、TF、OSPI、
    PMU/RTC 等板级单元与窗口；
  - `soc/k230.toml`：`name = "k230"`、`isa`、`cpu_profile`、CPU0/CPU1、
    PLIC（`num_sources=223`，源 ID 16–223）、CLINT、KPU、AI2D、
    PDMA/SDMA、SRAM；
  - `soc/k230.dts`/`k230.dtb`：与 SoC/board 地址图一致，供 Linux 启动。
- 迁移 `platforms/reference/embedded/k230/`（占位）到上述目录；同步更新
  `crates/rhetsim-manifest/tests/topology.rs`、`rhetsim-fdt` 测试、
  `crates/rhetsim-compat/src/cli/machine_map.rs` 等遍历 reference 的代码。
- `tools/rhetsim-cli/src/quick.rs`：`-machine k230` 仍是 generic virt 的
  CPU 快捷方式（DRAM `0x8000_0000`、PLIC 64），**不是** K230 板级路径；
  新增 `canmv-k230` 名称时同步帮助文本，避免误用。
- 组件：
  - 新 `components/accel/rhetsim-accel-kpu`、`rhetsim-accel-ai2d`；
  - 扩展 `components/io/rhetsim-io-dma`（多通道/描述符）或新增 PDMA；
  - `components/io/rhetsim-io-mailbox` 当前只有空 `register()`，K2 前扩展为
    IPCM/mailbox；
  - `components/memory/rhetsim-mem-sram` 用于 2MB 共享 + 2MB KPU SRAM；
  - PLIC 不改代码：`MAX_SOURCES = 1024`，配置 `num_sources = 223`
    （源 ID 16–223）、`num_contexts = 4`（2 hart × M/S）。

**rhetsim-dev-platform**

- 新增 `env/instances/canmv-k230/`（`instance.toml`、`env.sh`、
  `kernel.fragment`、`patches/`），`profile = "canmv-k230"`。
- `scripts/lib/common.sh`：`platform_stem` 增 `canmv-k230 → k230`；
  `platform_machine_dir` 增
  `canmv-k230 → platforms/reference/embedded/canmv-k230`；错误串/usage
  同步；`c908-full` 是否保留为过渡别名由迁移提交决定。
- boot matrix 暂不加 `canmv-k230`（推迟到 K2，见 K1 进展）；K1 用专用的
  `scripts/tests/k230.sh`（双核平台/两路串口/内存 map/init 标记）覆盖，
  `run.sh test k230` 分发。`k230-ai.sh`（kmodel 推理）留给 K3。
- `docs/build.md`、实例 README、[[platform-support-plan]] 同步。

### 10.2 K0 任务清单

1. 只读拉取 `kendryte/k230_sdk`（固定 commit/tag，放 `repos/`，gitignored；
   不修改）。
2. 填表确认：
   - **地址/中断**：DDR 基址、UART0/3、PLIC、CLINT、KPU、AI2D、PDMA/SDMA、
     IPCM、SRAM；DTS 与 U-Boot/OpenSBI 配置交叉验证；
   - **KPU**：驱动 UAPI（ioctl/命令/描述符/中断/时钟复位）、命令缓冲格式、
     SRAM/DDR 访问方式、任务队列；
   - **nncase**：kmodel 加载、runtime task 提交、与驱动交界；
   - **AI2D**：配置寄存器/结构、算子清单（resize/crop/affine/pad/CSC/shift）；
   - **启动**：`sysimage-sdcard.img` 生成/分区/压缩、SPL/U-Boot/OpenSBI
     加载地址与职责；
   - **RT-Smart**：IPCM/sharefs 协议、是否启用 RVV（`-march`、librvv 使用点）。
3. 产出 `docs/memory/k230-kpu-spike.md`：接口表、A/B/C 路线结论、K3 第一
   模型、go/no-go。
4. 回填本计划：真实地址、K1 改动、K2 资产策略。

### 10.3 契约改动顺序

1. **K1 前**：per-CPU profile 暂不扩展；两核同用 `thead-c908-full`
   （CPU1 RVV 不启用），先满足 `validator.rs` 的单 profile 约束。
2. **K2 前**：确认官方 RT-Smart 早期启动是否执行 RVV；若是，二选一：
   最小 RVV 子集前移到 K2，或 K2 先用自建 no-RVV RT-Smart（官方镜像作为
   兼容性目标）。
3. **K4 前**：扩展 per-CPU `cpu_profile`（列表或 per-unit 覆盖），补 RVV 1.0
   子集与 DTB `riscv,isa` 一致性校验。

### 10.4 K2/K3 验收澄清（K0 后）

- **K2a**：官方镜像启动链（BootROM/SPL→U-Boot→OpenSBI）到 CPU0 Linux
  控制台；Linux defconfig 未启用 V，可作为 K2 出口。
- **K2b**：CPU1 RT-Smart + IPCM/sharefs；官方 RT-Smart 用
  `-march=rv64imafdcv`，先用自建 no-V RT-Smart（改 `rtconfig.py`）。
- **K2c/K3b**：官方 RT-Smart / `fastboot_app.elf` 原样运行，需要 RVV
  子集；作为兼容性目标，不阻塞 K2a/K2b/K3。
- **K3**：GNNE 解释器 + AI2D；用自建 no-V app 跑 `test.kmodel`，
  与 nncase K230 PC Simulator 对齐；官方 demo 的输出作为 golden 参考。

## 相关

- [[k230-reference]] — K230 文档学习笔记
- [[platform-support-plan]] — K230 经典板定位
- [[p1-dev-plan]] — NPU 锚点与 k230 参考
- [[npu-abi]] — 现有 NPU ABI（自定义，非 KPU 兼容）
- [[hetero-riscv-soc]] — 现有 RISC-V SoC/PCIe 设备模型
