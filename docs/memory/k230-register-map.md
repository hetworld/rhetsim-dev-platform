---
name: k230-register-map
description: "K230 启动期未映射 MMIO 窗口的寄存器桩：VO/PDMA/WDT/tsensor/timer/PUF/RSA/NOC/ADC/USB 显式映射为只读 0（可选回环），地址图完整且 --trace mmio 不再报这些块；boot_riscv_linux 与 Realizer 两条装配路径都要映射"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-06T14:30:00+08:00
---

# K230 寄存器图完整性（2026-12-06）

## 背景

`--trace mmio` 只记录未映射访问（CPU `phys_read/write` 在总线返回
`AddressNotMapped` 时打印）。电源/时钟修复后，官方启动仍有这些块被驱动
探测但未映射（完整清单见 [[k230-media-accelerators]]）：

| 窗口 | 设备 |
|---|---|
| 0x90840000 + 64 KiB | VO 显示控制器（canaan-drm 探测，页 0x90840000/0x90848000） |
| 0x80800000 + 32 KiB | gsdma / DMA (PDMA) |
| 0x91106000 / 0x91107000 | WDT0 / 温度传感器 |
| 0x91108000 | 定时器 |
| 0x91210000 | PUF/AES/hash 安全块 |
| 0x91211000 | RSA |
| 0x91302000 | NOC/QoS |
| 0x9140D000 | ADC |
| 0x91500000 / 0x91540000 | USB OTG0/1 |

这些块在验收负载里没有功能消费者，未映射读 0 一直被驱动容忍。现在用
通用 `rhetsim-misc-k230-regs` 单元显式映射，保持“读 0、忽略写”的行为
（与之前完全一致），只让地址图完整、trace 干净。`readback = true` 可按
窗口开启写值回环，供以后需要读回寄存器的驱动使用。

## 实现

- `components/misc/rhetsim-misc-k230/src/regs.rs`：`K230Regs`，配置
  `base/size/readback`；零模式读 0、忽略写；回环模式按字锁存并支持
  字节访问。
- `platforms/reference/embedded/canmv-k230/board.toml`：11 个单元与
  `[[buses.targets]]` 窗口。
- CLI 注册 `rhetsim-misc-k230-regs` kind，并注意 K230 启动走的是
  `boot_riscv_linux` 的**手工装配路径**：它只映射显式构造的设备，
  Realizer（`build_platform`）只用于不带 firmware 的调度/单元仿真。
  两条路径都需要映射（手工路径里按 manifest 遍历该 kind 构造并
  `bus.map`，日志打印 `REGS @ ...`）。

## RNG 映射缺口

`trng0@0x91213000` 本身是已有的 `rhetsim-io-rng` 单元，但启动路径
（`boot_riscv_linux`）此前没有映射它：页内 `0x912132C0` 的单次未映射
访问暴露了这一点，内核 hwrng 读数据寄存器 `0x2A0` 时也一直拿到总线错误
返回的 0。现在启动路径也映射 RNG，hwrng 读到确定性 xorshift 数据，
`--trace mmio` 不再有未映射访问。

## 边界

- DPU/GPU/VPU/audio 仍按 [[k230-media-accelerators]] 不建模。
- 桩不模拟设备行为；驱动若需要具体状态寄存器值，后续按块补。

## 验证

- `rhetsim-misc-k230` 单测 13 项（零窗口忽略写、回环锁存、reset）。
- 带 `--trace mmio` 的 4e9 步官方启动：unmapped 访问 **0 行**（修复前
  8814 行、9 个页），启动日志有 11 条 `REGS @ ...` 和 `RNG @ ...`；
  五个平台测试与 `test k230-k4` 保持 PASS。

相关：[[k230-media-accelerators]]、[[k230-power]]、[[k230-official-rt]]。
