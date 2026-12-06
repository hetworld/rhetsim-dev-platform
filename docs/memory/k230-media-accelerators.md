---
name: k230-media-accelerators
description: "K230 媒体加速器调研：DPU(Depth)/2.5D GPU/VPU codec/audio codec 在官方标准镜像与验收负载中的 DTS、驱动和运行时证据；结论是不建模型（无可验证触发路径），并列出实际被访问的未映射块"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-06T23:59:00+08:00
---

# K230 媒体加速器调研（2026-12-06）

## 结论

对官方 CanMV-K230 v2.0 + nncase 镜像（`56aac66e…`）的验收负载——Linux
小核 + 官方 RT-Smart/`fastboot_app` 大核——**DPU(Depth)、2.5D GPU
（GC8000UL）、VPU codec（linlon-v5/v8）、audio codec（inno-codec）都没有
可验证的运行时触发路径**，因此本轮不为它们建最小模型。加模型只会得到
无人访问的寄存器桩，无法进入门禁。

## 静态证据

| 设备 | 官方标准镜像 DTS | Linux 驱动 | RT-Smart/MPP | 运行时访问 |
|---|---|---|---|---|
| DPU(Depth) | **无节点**（只有 SDK 的 `k230_canmv_dpu.dts` 深度相机板配置） | 无 | 固件含 `dpu_device_init` 等字符串，但 demo 不调用 | 无 |
| 2.5D GPU `verisilicon,gc8000ul` @0x90800000 IRQ135 | 节点存在且默认启用 | Image 未内建；rootfs 有 `vg_lite.ko` 模块，modules.alias 匹配该 compatible | 不使用 | 无 |
| VPU `armChina,linlon-v5/v8` @0x90400000 IRQ132 | 节点启用 | 内核配置无对应驱动，Image 无字符串，无模块 | 不使用 | 无 |
| audio `canaan,k230-audio` @0x9140f400 / `k230,inno-codec` @0x9140e000 | 节点 okay，但 `sound` 卡 `status = "disable"` | 配置无 SND/SOC/audio，无模块 | 固件含 audio/acodec 代码，但 demo 不初始化 | 无 |

补充：

- 官方内核 config（`extract-ikconfig` 从 `official-Image` 提取）里没有
  VGLITE/GC8000、SND_SOC/audio、VPU/codec 选项；`CONFIG_DRM_CANAAN` 与
  `CONFIG_DRM_CANAAN_DSI` 是显示驱动。
- GPU 模块的 probe（`drivers/gpu/vglite/vg_lite_hal.c`）只做 ioremap、
  clock/reset 获取和 request_irq，不读写 GPU 寄存器；真正访问要等用户态
  打开 `/dev/vg_lite` 并初始化。当前 Linux 停在 login，mdev 没有自动加载
  该模块，也没有 VGLite 消费者。
- DPU 驱动只存在于 RT-Smart 大核 MPP；标准镜像使用的
  `k230.dtsi` 没有 DPU 节点，demo 走的是 VICAP/ISP/VSE/VO/DSI 路径。

## 运行时证据

方法：用与 `test k230-media` 相同的启动参数，额外加
`--trace mmio --trace-file /tmp/k230-mmio-probe.log`，跑 `--k230-media-frames 1`。
`--trace mmio` 只记录**未映射**的 MMIO 访问（读/写），因此任何访问目标
加速器块的事件都会出现；平台 manifest 也没有映射这些块。

完整运行（demo 到达 `press 'q' to exit application!!`、Linux 到达
`canaan login:`、KPU 前进 `kpu_jobs=31`）共 597 次未映射访问、436 个
唯一地址。**2026-12-06 起这些窗口已由 `rhetsim-misc-k230-regs` 显式映射
（默认读 0），官方启动的 `--trace mmio` 未映射访问为 0；见
[[k230-register-map]]。** 调研时（映射前）的分布如下：

| 页范围 | 次数 | 设备 |
|---|---:|---|
| 0x90840000 / 0x90848000 | 120 + 320 | VO（显示控制器，canaan-drm 探测） |
| 0x91213000 | 101 | RNG |
| 0x9140d000 | 16 | ADC |
| 0x91210000 | 12 | PUF/安全引擎 |
| 0x91108000 | 8 | 定时器 |
| 0x91106000 / 0x91107000 | 4 + 2 | WDT0 / 温度传感器 |
| 0x91211000 | 3 | RSA |
| 0x80800000 | 2 | PDMA |
| 0x91302000 | 1 | NOC/QoS |
| 0x91500000 / 0x91540000 | 4 + 4 | USB OTG0/1 |

**没有** 0x90800000（GPU）、0x90400000（VPU）、0x9140e000/0x9140f400
（codec/audio），也没有未知的 DPU 访问块。

## 建议

1. **不实现**这四个加速器的最小模型；当前验收负载不访问它们。
2. 如果后续提升显示保真度，VO（0x90840000 与 0x90848000 页）是唯一
   媒体相关且被实际读写的未映射块；但 K4.3 媒体验收已经通过，VO 读回 0
   不影响 demo 进入推理循环。
3. 重新评估条件：
   - 出现 K230 深度相机板镜像或 DPU sample（`k230_canmv_dpu_depth_camera`）
     的真实运行需求；
   - 出现 VGLite 用户态消费者（可 `insmod vg_lite.ko`、打开
     `/dev/vg_lite`，届时需要 GPU 寄存器/IRQ 模型和端到端测试）；
   - 出现 VPU/audio 的用户态 workload。

## 复现

```bash
IMAGE=repos/k230-images/CanMV-K230_sdcard_v2.0_nncase_v2.10.0.img
linux_bundle=$(./scripts/build-k230-image.sh --image "$IMAGE" | tail -n1)
big_bundle=$(./scripts/build-k230-big-core.sh --image "$IMAGE" | tail -n1)
RHETSIM_FIRMWARE="$linux_bundle/fw_payload.bin" \
RHETSIM_KERNEL="$linux_bundle/official-Image" \
RHETSIM_DTB="$linux_bundle/official-patched.dtb" RHETSIM_INITRD= \
./run.sh start canmv-k230 --batch --steps 12000000000 --sd-image "$IMAGE" \
  --big-core-firmware "$big_bundle/official-rt-smart.bin" \
  --k230-media-frames 1 --trace mmio --trace-file /tmp/k230-mmio-probe.log
```

相关：[[k230-media]]、[[k230-reference]]、[[k230-official-rt]]。
