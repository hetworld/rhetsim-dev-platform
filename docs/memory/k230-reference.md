---
name: k230-reference
description: "K230 平台学习笔记：双 C908 大小核、KPU/AI2D/DPU、512MB 内存布局、BootROM/SPL/OpenSBI/双系统启动、nncase/KPU 运行时、RVV CPU 与对 RhetSim 的映射"
metadata:
  node_type: memory
  type: reference
  modified: 2026-12-06T10:40:00+08:00
---

# K230 平台学习笔记

来源：<https://www.kendryte.com/k230/zh/main/>（2026-12 最新开发分支文档；
SDK 版本说明为 V2.1.0，nncase v2.11.0）。本文是阅读 datasheet、SDK 用户手册、
nncase 开发指南、RVV/内存/启动/大小核通信、AI demo 与板级/驱动文档后的摘要，
不替代原文档。

## 1. 芯片

- 嘉楠 Kendryte K230，AIoT SoC；K230（单 die，外置 DDR）与 **K230D**
  （封装内集成 1Gb LPDDR4，128MB）两个版本。
- **双核 RISC-V C908**：
  - CPU0（小核）：64-bit RISC-V，最高 **800 MHz**，RV64GCB，FPU，
    32KB I/D L1 + 128KB L2，MMU，PLIC（208 个外部中断源）。
  - CPU1（大核）：最高 **1.6 GHz**，**RVV 1.0**（128-bit 向量），FPU，
    32KB I/D L1 + 256KB L2，MMU，PLIC。
- **KPU**（Knowledge Process Unit）：INT8/INT16，权重稀疏压缩；
  典型网络 ResNet50 ≥85fps、MobileNetV2 ≥670fps、YOLOv5S ≥38fps；
  支持 ONNX/TFLite 经 nncase 编译；量化精度损失 <1%。
- **AI2D**（独立 2D 引擎）：Resize/Crop/Affine/Pad/CSC/Shift，常与 KPU
  串联做前处理。
- **DPU**（Depth Processing Unit）：3D 结构光深度，1920×1080 最大，
  Img_check/LCN/SAD/Post_proc/Align 流水线。
- 其他：D Engine GDMA、2.5D GPU、VICAP/ISP（8MP@30fps）、H.265/H.264/
  JPEG 编解码、MIPI DSI 显示、音频（2 DAC/2 ADC、PDM/I2S）、FFT、
  SHA256、GZIP 解压（≥400MB/s）、安全（PUF/OTP/TRNG、AES/SM4/RSA/ECC/
  SM2/SHA/SM3、安全启动）。
- **内存**：LPDDR4 双通道 16-bit，最高 3200Mbps，最大 2GB；LPDDR3 32-bit；
  **SRAM 2MB 共享 + 2MB KPU 专用**（共享 SRAM 分两组，KPU port0/port1 优先）。
- 外设：5×UART、5×I2C、6×PWM、64+8 GPIO、2×USB2.0 OTG、2×SD/eMMC
  （SD3.01/eMMC5.0）、1×OSPI + 2×QSPI、6×ADC、定时器/RTC/WDT/邮箱/
  温度传感器、3×MIPI CSI。
- 快速启动：3A 首帧 ≤400ms；门锁 POC 上电到开锁 <700ms。

## 2. 双系统与内存布局（SDK 默认 512MB）

SDK 是 **Linux + RT-Smart 双核异构**：

- **大核（CPU1，1.6GHz + RVV）跑 RT-Smart + MPP**（`src/big`）；
- **小核（CPU0，800MHz）跑 Linux + U-Boot**（`src/little`）；
- 公共组件：OpenSBI、CDK（`src/common`）。
- 两路调试串口：小核、大核各一路（115200 8N1）。

默认内存布局（`CONFIG_MEM_*`，可改）：

| 区域 | 基址 | 大小 |
|---|---|---|
| PARAM | 0x0000_0000 | 1 MiB |
| IPCM（核间通信） | 0x0010_0000 | 1 MiB |
| RTT_SYS（大核 RT-Smart） | 0x0020_0000 | 126 MiB |
| LINUX_SYS（小核 Linux，2MB 对齐） | 0x0800_0000 | 128 MiB |
| MMZ（多媒体共享内存） | 0x1000_0000 | 252 MiB |
| AI_MODEL | 0x1FC0_0000 | 4 MiB |
| BOUNDARY_RESERVED | — | 4 KiB |

门锁 POC 的 128MB 配置另有一套紧凑布局（quick boot 参数、sensor 参数、
RTT/Linux/MMZ/AI model/face/散斑分区）。

## 3. 启动流程

1. **BootROM** 从 SPI NOR/NAND、SD/eMMC 等启动介质加载 **SPL**；
2. **SPL（小核 U-Boot 第一阶段）** 做 DDR 初始化/training；
3. 快启（默认 `CONFIG_QUICK_BOOT`）：SPL 直接加载大小核系统镜像；
   非快启：SPL 加载完整 U-Boot，再由 U-Boot 加载；
4. 两个系统镜像都包含 **OpenSBI**：
   - `linux_system.bin` = OpenSBI + Linux Image + DTB（小核）；
   - `rtt_system.bin` = OpenSBI + rtthread.bin（大核）；
5. SDK 镜像使用**硬件解压单元**解压压缩镜像，加快启动；
6. 快启版本 U-Boot 不进命令行；可在菜单配置或 U-Boot 环境变量
   `quick_boot` 切换。

## 4. KPU / nncase 软件栈

- **nncase**：K230 的神经网络编译器 + runtime。
  - 输入 TFLite/ONNX，输出 **kmodel**（平坦模型，零拷贝加载，静态内存）；
  - 支持 PTQ（uint8/int8/int16 量化、校准集）、算子融合/优化、多输入输出；
  - Python API：`nncase.Compiler`、`CompileOptions(target="k230")`、
    `PTQTensorOptions`、`Simulator`（PC 上推理 kmodel）；
  - 需要 **nncase + nncase-kpu** 两个包（dotnet-7 依赖），版本必须与板端
    runtime 一致（SDK V2.1.0 对应 nncase v2.11.0）。
- **KPU runtime（C++）**：
  - `interpreter::load_model(kmodel)`、`inputs_size/outputs_size`、
    `input_shape/output_shape`、`input_tensor/output_tensor`、`run()`；
  - `hrt::create(datatype, shape, ...)` 创建 runtime tensor（共享内存池），
    `hrt::sync(tensor, sync_write_back/sync_invalidate)` 维护 cache；
  - 库：`libNncase.Runtime.Native.a`、`libnncase.rt_modules.k230.a`、
    `libfunctional_k230.a`、`librvv.a`（大核 RVV 数学库）。
- **AI2D runtime（C++）**：配置 crop/shift/pad/resize/affine 参数，
  `ai2d_builder::build_schedule()`/`invoke()`；与 KPU 输入 tensor 直接串联。
- 典型推理链路：VICAP/ISP → AI2D（硬件前处理）→ KPU → 后处理（CPU/RVV）；
  不支持的算子回落到 CPU（RVV 优化）。

## 5. 板级与 SDK

- 板卡：**CanMV-K230 V1.0/V1.1**、CanMV-K230 V2.x、**K230-USIP-LP3-EVB
  V1.0/V1.1**、**CanMV-K230D-Zero**（K230D，128MB）、CanMV GT6700
  （SDK V2.1.0 新增）。
- CanMV-K230：单板，USB Type-C 供电+双调试串口，HDMI（LT9611）、
  MIPI CSI（OV5647 等）、SD 卡启动；EVB 有 eMMC/SPI NOR、WiFi 子卡等。
- SDK：`k230_sdk`，Kconfig + defconfig（`k230_canmv_defconfig` 双系统、
  `k230_canmv_only_rtt_defconfig` RT-Smart 单系统）；Docker/Ubuntu 20.04
  编译；产物 `sysimage-sdcard.img`（及 aes/sm 安全镜像）、`big-core`/
  `little-core` 子目录；支持 SD/eMMC/SPI NOR/NAND 烧写。
- 大核 RT-Smart 启动后默认跑人脸检测 demo（可注释 `init.sh` 关闭）；
  大小核通过 **sharefs** 共享文件系统、IPCM 共享内存通信。
- RVV：大核 RT-Smart 上可用；nncase/OpenCV/OpenBLAS 有 RVV 优化路径。

### 5.1 硬件设计要点（Hardware Design Guide）

- **时钟/复位**：主时钟 24MHz、RTC 32.768kHz，均 20ppm/1.8V；可用无源或
  有源晶振。硬件复位 RSTN 低有效，按键复位建议 100nF 去抖。
- **启动方式**：BOOT0/BOOT1 选择：00=NOR FLASH、10=NAND FLASH、
  01=MMC0、11=MMC1；四种都失败时回退 USB/UART 启动。K230/K230D 相同。
  JTAG 只支持平头哥 CKLink。
- **DDR**：K230 外置 LPDDR3/LPDDR4，2 rank，16/32-bit；K230D 封装内
  1Gb LPDDR4。已验证 4/8/16Gb 颗粒（南亚、华邦、三星、钰创、晶存、兆易、
  佰维等）；VREF/校准电阻（DDR_ZN 240Ω）按参考设计。
- **Flash**：OSPI 4/8-bit NOR（DDR200/SDR166）；QSPI 1/2/4-bit NAND/NOR
  （SDR100）。QSPI 与 OSPI 的 CS/CLK/D0-D3 管脚复用。
- **MMC**：MMC0 支持 eMMC5.0（8/4/1-bit、HS200）和 SDIO3.0（3.3/1.8V
  切换）；MMC1 仅用于 SD/TF 卡（SDIO3.0、4/1-bit、SDR104）。
- **USB**：2×USB2.0 OTG（Host 480/12/1.5Mbps、Device 480/12Mbps）；
  VBUS 需串 30kΩ 到 5V，TXRTUNE 接 200Ω 到地，USB_ID 决定 Host/Slave。
- **音频**：1×I2S（2 入 2 出，8–384kHz），4 路 PDM 输入（8–384kHz），
  2×DAC + 2×ADC 模拟接口。
- **视频**：MIPI DSI 1/2/4 lane，最高 1.5Gbps；MIPI CSI 最多 3 路
  （3×2-lane 或 1×4 + 1×2-lane），最高 1.5Gbps。
- **低速外设**：5×I2C（主模式、7/10-bit、最高 3.4Mbps）、5×UART
  （2/4 线、RS485、最高 3.125Mbps）、6×PWM、3×MCLK、6×ADC
  （11-bit 有效、≥1MS/s、0–1.8V）、PMU 6 入 2 出（含 RTC/长按/边沿计数）。
- **电源/时序**：0.8V CORE/CPU/KPU/DDR_CORE，1.1V DDR IO，1.8V/3.3V IO，
  3.3V/1.8V USB，0.8/1.8V MIPI 等。上电顺序要求 VDD0P8_CORE 早于
  1.8V/3.3V IO，AVDD0P8_MIPI 早于 AVDD1P8_MIPI，RTC 不晚于 LDO；
  CPU/KPU 支持 DVFS（0.7/0.8/0.9/1.0V，DDR retention 0.48V）。
- **PCB**：DDR 走线/去耦、USB2.0、MIPI 差分阻抗与 ESD 按参考设计；
  本指南主要是原理图/PCB 建议，具体引脚见单独的 `K230_PINOUT` 文档。

### 5.2 K230 DEMO BOARD 资源

- **核心区**：K230-USIP；LPDDR3 `NT6CL128M32DM-H0`（南亚，4Gb=512MB，
  32-bit，2133Mbps）；eMMC `KLM4G1FETE-B041`（三星，4GB，8-bit，eMMC5.1，
  200MHz）；OSPI NOR `GD25LX256E`（兆易，256Mb=32MB）。
- **电源/启动**：SW1 拨码选择 BOOT0/BOOT1；K2 复位（低有效）；K3 开关机；
  K1 中断测试键；DC 5V/2A Type-C 供电；J1 PMU 扩展；LED1 电源指示。
  正常开机：SW1 选启动位置 → 5V 上电 → K3 ON → LED 亮 → 复位为高。
- **视频**：J4 MIPI DSI（30-pin FPC 接 DSI 触摸屏转接板）；J3 MIPI CSI
  （板对板接 IMX335 模组）。
- **音频**：J7 耳机、U29 麦克风（模拟）；数字音频经 J8（GPIO26–37，
  1.8V）接 I2S/PDM 子卡。
- **通用接口**：J11=USB0、J13=USB1（均 USB2.0 OTG）；U4=TF 卡槽/WiFi
  子卡复用；J6=Type-C UART 调试（115200）。
- **排针**：J5 USB/串口控制（短接 1-2 使 USB0 为 HOST，3-4 使 USB1 为
  HOST；8/10 可作额外 UART TX/RX）；J8 SDIO/I2S/PDM/IOMUX（GPIO26–37，
  1.8V）；J12 JTAG；J15 6 路 ADC（ADC5 与耳机复用）；J10 电源监测。
- 与 CanMV-K230/K230D-Zero 的区别：DEMO BOARD 是 512MB LPDDR3 + 4GB
  eMMC + 32MB OSPI NOR 的完整评估板；K230D-Zero 为 128MB 集成 DDR。

### 5.3 CanMV K230 教程流程

**快速上手**
1. 套件：CanMV-K230 主板、OV5647 摄像头、Type-C 线；自备 TF 卡、HDMI
   显示器、以太网。
2. 串口：板载 CH342 USB 转串口，两路 115200 8N1——小核 Linux、大核
   RT-Smart 各一路（Linux 下 `/dev/ttyACM0/1`）。
3. 固件：下载 `sysimage-sdcard.img`（`k230_canmv_defconfig` 双系统或
   `k230_canmv_only_rtt_defconfig` 单系统），用 dd/rufus 写 TF 卡。
4. 启动：TF 卡插入、Type-C 供电，默认运行人脸检测 demo（摄像头 + HDMI）。

**系统开发**
- 环境：Ubuntu 20.04 或官方 Docker；SDK 来自 GitHub/Gitee `k230_sdk`。
- 编译：`make prepare_sourcecode` 下载 toolchain/AI 包；`make CONF=
  k230_canmv_defconfig`（不支持 `-j` 多进程）；产物
  `output/.../images/sysimage-sdcard.img`。
- 示例：`sample_vicap`（VICAP/ISP/显示，源码 `src/big/mpp/userapps/
  sample/sample_vicap`）、`fastboot_app`（默认人脸检测）。

**nncase → 板上推理**
1. PC 安装 nncase + nncase-kpu（dotnet-7），版本需与板端 runtime 一致。
2. 编译 ONNX/TFLite：`CompileOptions(target="k230")` + PTQ 量化
   （uint8/int8/int16）→ `.kmodel`；可用 Python Simulator 在 PC 验证。
3. 板上 C++：AI2D 做 Pad/Resize 等前处理，输出 tensor 直接作为 KPU
   输入 tensor；`interpreter::load_model` + `hrt::create` 输入 tensor +
   `run()`，最后 CPU 后处理。

**端到端 AI 开发（以蔬菜分类为例）**
1. 训练环境：Linux + GPU + Anaconda + Docker + dotnet；数据按分类目录
   组织；`config.yaml` 设 image_size/mean/std/epochs、`deploy.chip=k230`；
   `python3 main.py` 产出 `best.kmodel`、`labels.txt`。
2. 镜像：Docker 拉 `ghcr.io/kendryte/k230_sdk`，编译 SDK 镜像并烧录。
3. C++ 部署：`k230_code`（`ai_base` 封装 nncase 加载/输入/推理/输出，
   `classification` 做前后处理，`utils`/`vi_vo` 辅助），`build_app.sh`
   交叉编译出 `main.elf`。
4. 传输与运行：小核用 tftp/scp 把 kmodel/labels/图片/ELF 放到
   `/sharefs`（大小核共享目录），**在大核 RT-Smart 上执行 `main.elf`**；
   文件拷贝在小核完成，推理在大核完成。

**关键约束**
- 小核 Linux（CPU0）+ 大核 RT-Smart（CPU1）；两路串口、sharefs、
  IPCM 是双系统交互基础。
- AI 推理链路：VICAP/ISP → AI2D → KPU → CPU/RVV 后处理 → VO；
  摄像头/显示是 demo 的外设依赖。
- 固件版本、nncase/nncase-kpu、板端 runtime 三者版本必须匹配。

## 6. 对 RhetSim 的映射与缺口

> 分层已确认（2026-12-05）：machine = board = `canmv-k230`，soc = `k230`，
> machine 引用 board、board 引用 SoC；详细建模计划见
> [[k230-modeling-plan]]。

**已有**：
- `riscv-virt` 的 `k230` 参考 machine（C908-full CPU 档）已用于 boot matrix；
- `rhetsim-accel-npu` 有自定义 NPU ABI、INT8 GEMM/softmax、分析式 timing；
- x86 DPU/PCIe、SR-IOV、IOMMU 等与 K230 无关的 P1 能力。

**缺口（按优先级）**：
1. **双核异构与内存布局**：目前是单核/同构 machine；K230 需要 CPU0
   （rv64gcb，800MHz）与 CPU1（RVV1.0，1.6GHz）两个不同 hart、两路 UART、
   PLIC 208 源、K230 内存 map、IPCM/sharefs。
2. **启动链**：BootROM → SPL → U-Boot/快启 → OpenSBI → Linux（小核）/
   RT-Smart（大核）；K230 SDK 镜像分区/压缩/硬件解压。当前 riscv-virt
   只跑单一 Linux，无 RT-Smart/双系统启动。
3. **KPU 兼容性（K0 已解）**：TRM 没有 KPU 寄存器，但 nncase 2.10.0 的
   K230 runtime 包公开了 **GNNE 寄存器布局、指令 opcode 与 kmodel
   `k230` 模块 `.text` 指令流**；运行时通过 `gnne_enable` 执行指令流，
   路线 A/C 可行。剩余未知是首函数位流对齐/DSP IL 分派/重定位，见
   [[k230-kpu-spike]]。
4. **RVV（关键）**：CPU1 的 RT-Smart 内核/AI demo 用
   `-march=rv64imafdcv` 编译，官方 K2b/K3 二进制会执行向量指令；
   Linux CanMV defconfig 未启用 VECTOR。先自建 no-V RT-Smart/测试
   app，官方二进制兼容需 RVV 子集前移。
5. **媒体/外设**：VICAP/ISP/DPU/GPU/codec/display/audio、USB/SD/SPI 等
   板级模型；P1 阶段只需最小 UART/PLIC/内存和启动，其余按场景增量。

**建议的 K230 支持切分**：
- **K1 板级最小系统**：双 C908 hart + K230 内存 map + 双 UART/PLIC/CLINT +
  512MB/128MB DDR；同一 Linux 在 CPU0 启动，CPU1 跑简单固件/空转；
  boot matrix 增加 k230 双核签名。
- **K2 K230 SDK 启动**：K2a 分区/镜像布局、BootROM/SPL/U-Boot 简化
  模型、OpenSBI + Linux（小核）；K2b RT-Smart（大核）+ IPCM/sharefs
  （官方 RT-Smart 需 RVV，先自建 no-V）。
- **K3 KPU 兼容**：按公开的 GNNE 寄存器/指令集实现指令流解释器 +
  AI2D 寄存器模型；用 `test.kmodel`/`fastboot_app` 跑一个人脸检测/
  MobileNet 模型，与 nncase K230 Simulator 对齐。
- **K4 媒体/外设与 RVV**：按 demo 需要补 AI2D/DPU/VICAP 或 RVV 子集。

## 相关

- [[k230-modeling-plan]] — K230 建模计划（machine/board/soc、K0–K4）
- [[k230-kpu-spike]] — K0 可行性结论与接口表（GNNE/AI2D/启动/IPCM）
- [[platform-support-plan]] — K230 经典板定位（P2 板级）
- [[p1-dev-plan]] — NPU 锚点与 k230 参考
- [[hetero-riscv-soc]] — 现有 RISC-V SoC/PCIe 设备模型
- [[npu-abi]] — 当前 NPU ABI（自定义，非 KPU 兼容）
