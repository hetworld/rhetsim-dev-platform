---
name: k230-kpu-spike
description: "K0 可行性结论：K230 GNNE/KPU 指令集与寄存器、AI2D 寄存器、启动镜像和 IPCM 均可从公开 SDK/TRM 获得，KPU 路线 A/C 可行；RVV 是官方 RT-Smart/AI demo 的关键缺口"
status: active
metadata:
  type: project
---

# K230 K0 可行性 spike（2026-12-05）

**结论：Go。**

- **KPU：路线 A/C 可行。** TRM 的 KPU 章节只有功能描述、没有寄存器；
  但 nncase 2.10.0 的 K230 runtime 包公开了完整的 **GNNE 寄存器布局、
  指令 opcode 枚举、逐字段 serialize/deserialize、kmodel `k230` 模块
  `.text` 段**。闭源的是编译器/运行时实现，不是硬件 ABI。运行时通过
  `gnne_enable(pc_start, pc_end, 0)` 让 KPU 执行 `.text` 指令流，模拟器
  可以按寄存器 + 指令流实现功能模型。B（runtime shim）只作为备选。
- **AI2D：路线 A 可行。** TRM 7.3 给出完整寄存器表（128-bit 寄存器），
  runtime 的 `ai2d_builder` 提供配置/启动接口；逐寄存器功能模型可实现。
- **启动与双系统：可建模。** 官方 SD 镜像的分区、SPL/U-Boot/OpenSBI
  加载地址、双核分工、RT-Smart `fastboot_app + test.kmodel`、IPCM/sharefs
  均已定位。
- **最大风险：RVV。** CPU1 的 RT-Smart 内核和 AI demo 用
  `-march=rv64imafdcv` 编译，官方镜像/官方 AI demo 会执行向量指令。
  CPU0 的 Linux 5.10.4 CanMV defconfig 未启用 `VECTOR_1_0`，K1/K2a 可
  不带 RVV。K2b/K3 若跑官方 RT-Smart/AI demo 必须先补 RVV 子集，或先
  自建 no-RVV RT-Smart + 自建 demo/runtime。

## 1. 来源与固定版本（只读，均在 gitignored `repos/` 下）

| 来源 | 版本/提交 | 用途 |
|---|---|---|
| `kendryte/k230_sdk`（Gitee 镜像） | v2.0 `7e302f733311d284be255f0d81d3463b6ae6ee6d` | SDK 源码、DTS、U-Boot/OpenSBI、RT-Smart、MPP、IPCM |
| `kendryte/nncase` | v2.10.0 `0a12ef15a23c25b325b15acc5437d31673711b62` | 开源 kmodel 容器/runtime 头文件、stackvm |
| `nncase_k230_v2.10.0_runtime_rtos.tgz` | nncase v2.10.0 release asset | **K230 runtime 头文件 + 静态库**（GNNE ISA/AI2D） |
| `nncase_k230_v2.10.0_runtime_linux.tgz` | 同上 | Linux 侧 runtime 头文件/库（对照） |
| `nncase_kpu-2.10.0-*.whl` | 同上 | K230 编译器插件（闭源 codegen） |
| `CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img.gz` | 69,992,341 B → 536,887,808 B 镜像 | 官方 SD 镜像、`test.kmodel`、sample ELF |
| `kendryte/k230_trm_docs` `K230_TRM.md` | main `25777d1b6d5d385baa60f0dc7b06708c65df4586` | TRM：地址映射、中断表、AI2D 寄存器 |
| 本地文档 `docs/memory/k230-reference.md` | 2026-12-05 | 芯片/板级/教程摘要 |

> 网络备注：GitHub 直连 git clone/Release 在本机很慢或失败；Gitee 镜像
> 克隆 `k230_sdk`/`nncase` 很快，GitHub Release 资产用 `ghfast.top` 代理
> 下载。只读源码不要修改 `repos/`。

## 2. 地址映射（TRM 1.5 + SDK `board.h`）

| 区域 | 地址 | 大小 | 说明 |
|---|---|---|---|
| DDRC | `0x0000_0000` | 2GB 窗口；CanMV 512MB | 含 PARAM 0x0、IPCM 0x0010_0000、RT-Smart 0x0020_0000、Linux 0x0800_0000、MMZ 0x1000_0000、AI_MODEL 0x1FC0_0000 |
| KPU L2 Cache | `0x8000_0000` | 2MB | KPU 私有 L2 |
| SRAM | `0x8020_0000` | 2MB | CPU/KPU/decomp 共享 |
| KPU 配置 | `0x8040_0000` | 2KB | GNNE 寄存器窗口 |
| FFT | `0x8040_0800` | 1KB | |
| AI2D | `0x8040_0C00` | 1KB | |
| GSDMA | `0x8080_0000` | 16KB | |
| PDMA | `0x8080_4000` | 16KB | 8 通道，64B/通道缓冲 |
| decomp_gzip | `0x8080_8000` | 16KB | 硬件解压 |
| non_ai_2d | `0x8080_C000` | 16KB | |
| ISP / VPU / GPU / VO / DSI | `0x9000_0000` / `0x9040_0000` / `0x9080_0000` / `0x9084_0000` / `0x9085_0000` | | 媒体链路 |
| PMU / RTC | `0x9100_0000` / `0x9100_0C00` | | |
| CMU/RMU/BOOT/PWR | `0x9110_0000` … `0x9110_3000` | 各 4KB | |
| **IPCM/mailbox** | `0x9110_4000` | 4KB | 大小核通信 |
| timer / wdt / ts / STC | `0x9110_5800` / `0x9110_6000` / `0x9110_7000` / `0x9110_8000` | | |
| BootROM / Security | `0x9120_0000` / `0x9121_0000` | 64KB / 32KB | |
| UART0–4 | `0x9140_0000` + n×0x1000 | 各 4KB | UART0=小核 Linux，UART3=大核 RT-Smart |
| I2C0–4 / PWM / GPIO0/1 / ADC / CODEC / Audio | `0x9140_5000` … `0x9140_F000` | 各 4KB | |
| USB0/1 | `0x9150_0000` / `0x9154_0000` | 各 64KB | |
| SD0 / SD1 | `0x9158_0000` / `0x9158_1000` | 各 4KB | |
| SPI0 / SPI1 / SPI2 | `0x9158_4000` / `0x9158_2000` / `0x9158_3000` | | |
| DDRC 配置 / SPI XIP | `0x9800_0000` / `0xC000_0000` | | |
| **PLIC** | `0xF_0000_0000` | 64MB 窗口 | 两个核的 S-mode 上下文 |
| **CLINT** | `0xF_0400_0000` | 64MB 窗口 | timebase 27 MHz |

Linux DTS 的 `memory@0` 只暴露 Linux 窗口：
`<0x0 0x0820_0000 0x0 0x07DF_F000>`（0x0820_0000–0x0FFF_F000），
initrd `0x0A10_0000`，console `uart0`。

## 3. 中断号：TRM bit + 16

TRM 2.4 的“Interrupt Bit”是 0-based 源编号；PLIC source ID =
**TRM bit + 16**。208 个外部源对应 ID 16–223。

常用映射：

| 源 | TRM bit | PLIC ID |
|---|---|---|
| UART0 / UART1 / UART2 / UART3 / UART4 | 0–4 | 16–20 |
| GPIO0_0–31 / GPIO1_0–31 | 16–79 | 32–95 |
| TIMER0–5 | 85–90 | 101–106 |
| WDT0 / WDT1 | 91 / 92 | 107 / 108 |
| IPCM mailbox（CPU1→CPU0 / CPU0→CPU1） | 93–96 | 109–112 |
| PMU | 159 | 175 |
| **GNNE（KPU）** | **173** | **189** |
| **AI_2D** | **175** | **191** |
| PDMA 通道 1–7 / ALL | 180–187 | 196–203 |
| SD0 / SD1 | 126 / 128 | 142 / 144 |
| SPI0/1/2 | 130–172 | 146–188 |

注意：Linux DTS 写 `riscv,ndev = <200>`，但 PDMA 使用 ID 203，二者
不一致。Linux PLIC 驱动把 `riscv,ndev` 当作**最大 hwirq**（映射
hwirq 1..ndev），不是源数量。模拟器 PLIC 的 `num_sources` 需覆盖到
223（`MAX_SOURCES=1024`，无需改代码）；自建 DTB 写
`riscv,ndev = <223>` 并按实际 ID 连接（K1 已修正，早期写 208 会让
ID 209–223 被内核拒绝）。

## 4. KPU / GNNE

### 4.1 寄存器窗口

`GNNE_BASE_ADDR = 0x8040_0000`；runtime 的 `gnne_reg_file_t` 位于
`0x8040_00F0` 起（`GNNE_ICACHE_CFG_OFFSET = 0xf0`），每个字段为 16 字节
（两个 u64，第二字含写掩码）：

| 偏移 | 字段 | 说明 |
|---|---|---|
| `0x0F0` | `icache_cfg` | 指令 cache 预取配置 |
| `0x100` | `pc_cfg` | `start_pc` @0x100、`end_pc` @0x104、`breakpoint` @0x108 |
| `0x120` | `ctrl` | 控制字在 `0x128`：enable、CPU intr clear、debug、CG、resume |
| `0x130` | `status` | 队列/模块状态、`kpu_work_status`、`exception_status`、`intr_status`、`intr_num` |
| `0x140` | `dec_ld_st_mfu_pc` | dec/load/store/mfu PC |
| `0x150` | `pu_pc` | PU/DW/ACT0/ACT1 PC |
| `0x160` | `dm_pc` | DM W/IF/PSUM/ACT PC |
| `0x170` | `ccr_status` | 32 个 CCR |
| `0x180` | `ai2d_pc` | AI2D PC（GNNE 侧） |
| `0x190` | `time_out` | 超时 |
| `0x200` | `clk_gate_switch` | 各子模块时钟门控 |

RT-Smart `gnne_dev.c` 的清中断写：`*(u64 *)(base + 0x128) = 0x4_0000_0004`
（`GNNE_CTRL_CPU_INTR_CLEAR`）；AI2D 清中断在 `base + 0xCA0`（AI2D
窗口 `0x8040_0C00 + 0xA0`）。

### 4.2 执行接口

```c
void gnne_set_base(volatile void *addr);
int  gnne_enable(uint64_t pc_start, uint64_t pc_end, uint64_t pc_breakpoint);
int  gnne_resume(gnne_ctrl_function_t mode, uint64_t pc_start);
gnne_status gnne_get_status();
```

`k230_runtime_function::invoke_core`（`runtime_function.device.cpp.o`）
调用 `gnne_init`，随后把函数的 `.text` 地址/范围写入 PC 配置并启动；
中断由 PLIC ID 189 投递，`gnne_dev.c` 清 ctrl 位并唤醒 poll。KPU 是
总线主设备，从 DDR/L2/SRAM 取指令和数据。

### 4.3 GNNE 指令集（公开头文件）

`nncase/runtime/k230/gnne_instructions.hpp`（10,009 行）定义了：

- `opcode_t` 枚举（0x00–0x91，含空洞）：
  - 控制：`NOP 0x00`、`LI 0x01`、`INTR 0x02`、`END 0x03`、
    `FENCE 0x04`、`MMU_CONF 0x05`、`FENCE_CCR 0x08`
  - 搬运：`LOADIF_CONFIG 0x10`、`LOADIF 0x11`、`LOAD 0x12`、
    `LOAD_R 0x13`、`STORE 0x20`、`STORE_T 0x22` 等
  - TCU（张量计算）：`DM_BROADCAST 0x41`、`DM_CONF_IF 0x42`、
    `PU_CONF 0x47`、`PU_COMPUTE 0x49`、`DOT_* 0x4A–0x4F`
  - MFU（矩阵函数）：`MN_MAP 0x81`、`REDUCE 0x83`、`MN_CONF 0x87`、
    `PDP_* 0x89–0x8B`、`CROP 0x8D`、`MEMSET 0x8E`、`MEMCPY 0x8F`、
    `TRANS 0x90`、`MN_CONF2 0x91`
- 每个 `INST_<NAME>` 都带逐字段 `bw.write<W>(field)` /
  `br.read<T, W>()`，bit 序为 **LSB-first**（`runtime/bitio.h`）。
- 内存地址：`ADDR_GLB_8_WITH_BANK` = 21-bit 字节地址 + 4-bit MMU item；
  `UNION_ADDR` bit31=1 表示直接 DDR 地址，否则走 GNNE MMU。
- `MMU_CONF`：16 条规则，`start_bank`、宽度 1/2/4/8 bank、`start_depth`、
  `depth`，把逻辑 bank 映射到 L2/SRAM/DDR。
- 动态控制还有 `gnne_dsp_il.h` 的字节对齐 DSP IL（stack 机：
  `LDC_I4/ADD/MUL/BR/.../QUANTIZE_T/DEQUANTIZE_T/CLAMP_T`），以及
  `gnne_tile_utils.h` 的 tile 辅助；K3 需确认硬件流中 DSP IL 与硬件
  ISA 的交界（见未决项）。

### 4.4 kmodel 容器与真实样本

官方镜像 FAT16 `/APP/test.kmodel`（655,216 B）解析：

- 容器：`LDMK` v7，2 个 module。
- `stackvm` module：32 个函数，`.text` 0x631 B、`.rdata`、`.custom_calls`。
- `k230` module：**31 个函数**，`.text` **0x272DA B**、`.rdata`
  **0x7643C B**（INT8 权重/常量）。
- 函数头含 `entry`（进入 `.text` 的偏移）和 `text_size`，例如
  func0 `entry=0x0/text=0x5FA`，func5 `entry=0x2418/text=0x14E26`
  （大卷积层）。
- `k230` 模块的 `.text` 就是 GNNE 指令流；首函数以 `MFU.MEMSET`
  （opcode 0x8E）开始，后接 NOP 等。**首函数的完整位流解码尚未闭合**
  （见未决项），但 opcode 字段、struct 布局和 LSB-first 规则已确认。

### 4.5 功能参考

runtime 包自带 `k230_kernels.h`（Apache-2.0）的标量 C++ 实现：
`gnne_conv2d`、`gnne_transpose` 等，可作为 KPU 功能单元的语义参考；
`libfunctional_k230.a`/`librvv.a` 是闭源二进制，不直接复用。

## 5. AI2D

- 基址 `0x8040_0C00`，1KB；runtime 映射 `0x8040_0000 + 0xC00`，
  mmap 0x1000（`ai2d_builder.h`）。
- TRM 7.3 寄存器表（128-bit 寄存器，CPU 侧每次 32-bit 写 4 次，
  顺序低→高）：
  - `0x00/0x10`：源/目标 4 通道地址
  - `0x20`：源/目标行 stride
  - `0x30`：仿射系数 m0–m4
  - `0x40`：bound/smooth、src/dst format、shift、pad mode、interp mode
  - `0x50/0x60`：CSC 系数、signed、cmd id、pad value
  - `0x70`：CSC enable、intr mask、slice 尺寸、pad left/right
  - `0x80`：calc enable、slice offset、m5/m2
  - `0xA0`：`2d1_intr_clear`（RT-Smart 驱动写 1 清中断）
  - `0xB0`：`stop_busy`；`0xC0`：`disable_auto_cg`
- 功能：resize/affine/crop/pad/CSC/shift；输入输出支持
  YUV420_NV12/I420/YUV400/RGB_packed/RGB_planar/NCHW；DDR 地址 16B
  对齐；单边 pad ≤1023；最高 4K 源。
- 运行时 API：`ai2d_builder`（`create/build_schedule/invoke`），
  参数 `ai2d_datatype_t`、crop/shift/pad/resize/affine。

## 6. 启动镜像与流程

### 6.1 SD 镜像（GPT，512MiB）

| 偏移 | 内容 |
|---|---|
| 1M / 0x180000 | `fn_u-boot-spl.bin`（SPL，主/备） |
| 0x1E0000 | U-Boot env（0x20000） |
| 2M | `fn_ug_u-boot.bin`（U-Boot，gzip+uboot head+firmware head） |
| 10M（20MB） | `rtt_system.bin`：OpenSBI + RT-Smart（大核），加载 0x0020_0000 |
| 30M（50MB） | `linux_system.bin`：OpenSBI + Linux FIT（内核+DTB+initrd），加载 0x0800_0000 |
| 128M（128MB） | `rootfs.ext4`（Linux rootfs） |
| 256M（256MB） | `app.vfat`（FAT16，label `K230_APP`，RT-Smart `/app`） |

### 6.2 加载地址/编译

- U-Boot：`CONFIG_SYS_TEXT_BASE=0x0800_0000`、
  `CONFIG_SPL_TEXT_BASE=0x8030_0000`（SRAM）、`SYS_LOAD_ADDR=0x0C00_0000`、
  SPL max 0x80000；默认 quick boot（可直接启动系统）。
- `gen_linux_bin`：`mkimage -A riscv -O linux -T multi -C gzip
  -a 0x0800_0000 -e 0x0800_0000 -d fw_payload.bin.gz:rd:k230.dtb`。
- `gen_rtt_bin`：`-O opensbi -T multi -a 0x0020_0000 -e 0x0020_0000`。
- 启动链：BootROM → SPL（SRAM）→ U-Boot（DRAM 0x0800_0000）→
  OpenSBI → CPU0 Linux / CPU1 RT-Smart。
- 串口：UART0（Linux，`ttyS0` 115200）与 UART3（RT-Smart，
  `CONFIG_RTT_CONSOLE_ID=3`）。
- RT-Smart `init.sh`：`/bin/fastboot_app.elf /bin/test.kmodel`（人脸
  检测 demo），可注释以回控制台。

## 7. RT-Smart / IPCM / PDMA

- RT-Smart 内核与 app 工具链：`riscv64-unknown-linux-musl-rv64imafdcv`；
  `rtconfig.py`、`fastboot_app`、`sample_triple_camera_facedetect` 均用
  `-march=rv64imafdcv -mabi=lp64d`；另有 `librvv.a`/`rvvlib`。
- Linux 5.10.4：`arch/riscv/configs/k230_canmv_defconfig` 未启用
  `VECTOR_1_0`（另有 `k230_evb_linux_enable_vector_defconfig` 可选）；
  Linux 侧用户态/内核默认不要求 V。
- IPCM：`MAILBOX_REG_BASE 0x9110_4000`，共享区 `0x0010_0000`（1MB），
  PLIC 109–112；Linux `ipcm` 内核模块 + `ipcmsg` 用户库，RT-Smart
  `sharefs_client_init("/sharefs")`；sharefs 服务端/客户端在
  `src/common/cdk/kernel/ipcm/class/sharefs`。
- PDMA：8 通道，`0x8080_4000`，IRQ 203（ALL）/196–202（通道 1–7）；
  `drv_pdma.h` 提供 `request/config/start/done/callback`，`device_sel`
  覆盖 UART/I2C/AUDIO/JAMLINK/ADC/PDM。K230 TRM 2.5.1 有完整寄存器表，
  可按描述符/寄存器建模。

## 8. 保真与性能

- KPU：INT8/INT16、权重稀疏压缩、L2 2MB + 共享 SRAM 2MB + DDR；
  datasheet 典型目标 ResNet50 ≥85fps、MobileNetV2 ≥670fps、
  YOLOv5S ≥38fps @INT8。**无公开 TOPS/时钟/寄存器手册**；L1 用指令流
  的 MAC/搬运计数 + 假设的 KPU 频率/阵列利用率，按 FPS 校准并报告误差。
- AI2D：按像素/行/通道与 DDR/SRAM 带宽估算；resize/affine 的 SRAM
  系数表分配（runtime 有 `resize_sram_search`/`affine_sram_search`）。
- DRAM：LPDDR3 32-bit 2133Mbps / LPDDR4 双通道 3200Mbps；
  CanMV 板为 LPDDR3（以实物/DTB 为准）。
- 报告沿用 N4/D4：`fast/balanced/accurate`、JSON+Markdown、确定性 digest。

## 9. 路线结论与 K3 第一模型

- **AI2D：A（寄存器级功能模型）。**
- **KPU：A/C（GNNE 寄存器 + 指令流解释器 + 功能单元）。**
  - 先实现 `test.kmodel`/`fastboot_app` 用到的子集：`MFU.MEMSET/
    MEMCPY/TRANS/CROP`、`LOAD/STORE`、`TCU.DM/PU/DOT`、`MFU.REDUCE/
    PDP`、`FENCE/INTR/END`。
  - 指令流解码器先做“离机”验证：用 `gnne_instructions.hpp` 的
    opcode/位宽表解析 `test.kmodel` 的 `k230.text`；再用官方 runtime
    在模拟器中执行并 dump PC/指令 trace 对齐。
  - 功能语义参考 `k230_kernels.h`（标量 conv/transpose）和
    `libfunctional_k230.a` 的行为；数值以 nncase K230 PC Simulator 或
    官方 demo 输出为 golden。
- **K3 第一模型：`test.kmodel` + `fastboot_app.elf`（人脸检测）**，
  图片输入；先分类/检测单图，再谈视频链路。
- **不采用 B 作为主路线**：官方 runtime 是闭源静态库，shim 需要匹配
  C++ ABI 且要自己实现 kmodel 解释；既然 GNNE 硬件 ABI 公开，直接
  建模指令流更真实、对官方 runtime 透明。B 仅作为“位流/重定位无法
  闭合”时的降级方案。

## 10. 对 K1–K4 的调整建议

- **K1**：不变（CPU0 Linux、无 V）；用真实地图：DRAM base 0x0、
  PLIC `num_sources=223`、UART0 0x9140_0000 IRQ 16、CLINT
  0xF040_0000、SRAM/KPU L2 窗口；Linux DTB 用 0x0820_0000 窗口。
- **K2 拆两步**：
  - **K2a**：官方镜像启动链（SPL/U-Boot/OpenSBI）到 CPU0 Linux 控制台；
    Linux 不要求 V，优先做。
  - **K2b**：CPU1 RT-Smart。官方 RT-Smart 是 `rv64imafdcv`，需要 RVV；
    先自建 no-RVV RT-Smart（改 `-march=rv64imafdc`）+ IPCM/sharefs，
    官方 RT-Smart 作为 K2c/兼容性目标。
- **K3**：GNNE 解释器 + AI2D；用自建 no-V 的 `fastboot_app`/测试 app
  跑 `test.kmodel`；官方 `fastboot_app.elf` 需要 RVV，作为 K3b。
- **K4**：RVV 1.0 子集、VICAP/ISP/DSI、DPU(Depth)/GPU/codec、板卡变体。
- **新增决策点**：如果“官方 RT-Smart/官方 AI demo 原样运行”是硬需求，
  RVV 子集必须前移到 K2b；否则按 K2b(no-V)→K4(RVV) 推进。

## 11. 未决项/风险

1. **GNNE 位流闭合**：首函数 `MFU.MEMSET` 后出现 opcode 0x0E（硬件
   枚举未定义，可能是 DSP IL 或位流对齐问题）。需要在 K3 用 runtime
   trace/反汇编确认：指令是否逐条字节对齐、是否有函数 prologue/重定位、
   DSP IL 与硬件 ISA 如何分派。
2. **KPU MMU/CCR 语义**：16 条 MMU 规则、bank→L2/SRAM/DDR 映射、
   CCR 计数/屏障的确切行为需从 header/行为测试确认。
3. **KPU 时序**：无公开 TOPS/时钟；L1 只能用 FPS 校准，误差需明示。
4. **RVV**：官方 RT-Smart/AI demo 用 V；K2b/K3 的自建 no-V 是规避方案，
   官方二进制兼容需要 RVV。
5. **BootROM/SPL 建模**：K2a 需要最小 BootROM/SPL 行为（SD 读、SRAM
   加载、跳转），或先用模拟器直接加载 U-Boot/OpenSBI 的快速路径。
6. **资产/许可**：官方镜像与 kmodel 作为外部下载资源（记录 URL/sha256），
   不提交仓库；SDK BSD-2-Clause、nncase runtime 头 Apache-2.0，闭源
   静态库仅用于研究/兼容验证，再分发前确认条款。
7. **DTS/ndev 不一致**：官方 `riscv,ndev=200` 与 PDMA ID 203 冲突；
   自建 DTB 用 `riscv,ndev = <223>`（最大源 ID，K1 已修正）。

## 12. 关键文件索引（外部，只读）

- SDK：`repos/k230_sdk/`
  - `src/little/linux/arch/riscv/boot/dts/kendryte/k230.dtsi`
  - `src/little/linux/arch/riscv/boot/dts/kendryte/k230_canmv.dts`
  - `src/little/uboot/configs/k230_canmv_defconfig`
  - `src/big/rt-smart/kernel/bsp/maix3/board/board.h`（地址表）
  - `src/big/rt-smart/kernel/bsp/maix3/board/interdrv/gnne/`（GNNE/AI2D 驱动）
  - `src/big/rt-smart/kernel/bsp/maix3/board/interdrv/pdma/drv_pdma.h`
  - `src/common/cdk/kernel/ipcm/`（IPCM/sharefs）
  - `board/common/gen_image_cfg/genimage-sdcard.cfg`、`gen_image_comm_func.sh`
- nncase runtime：`repos/k230-ai/rtos/nncase_k230_v2.10.0_runtime_rtos/`
  - `include/nncase/runtime/k230/gnne.h`
  - `include/nncase/runtime/k230/gnne_instructions.hpp`
  - `include/nncase/runtime/k230/gnne_dsp_il.h`、`gnne_dsp_opcode.def`
  - `include/nncase/runtime/k230/runtime_types.h`
  - `include/nncase/functional/ai2d/ai2d_builder.h`
  - `lib/libnncase.rt_modules.k230.a`、`libfunctional_k230.a`
- 镜像/样本：`repos/k230-images/`
  - `CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img`
  - FAT app：`app/APP/test.kmodel`、`app/APP/sample_face_detect.elf` 等
  - `fastboot_app.elf` 由 RT-Smart `init.sh` 调用，位于压缩的 rtt 镜像/
    RT-Smart rootfs 中，FAT app 目录里不可见
- TRM：`repos/k230-docs/K230_TRM.md`（1.5 地址、2.4 中断、4 KPU、
  5.1 SRAM、7.3 AI2D）

## 相关

- [[k230-reference]] — K230 文档学习笔记
- [[k230-modeling-plan]] — K230 建模计划（本文回填其 K0 结论）
- [[platform-support-plan]] — K230 经典板定位
- [[npu-abi]] — 现有 NPU ABI（与 KPU 不同，仅复用实现模式）
