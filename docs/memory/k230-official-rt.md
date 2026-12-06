---
name: k230-official-rt
description: "官方 CanMV big-core RT-Smart 原样启动：p1 固件提取、UART3 控制台、K230 CLINT S 模式定时器扩展（STIMECMP/SSIP）、nncase demo 已能加载模型"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T16:25:00+08:00
---

# 官方 CanMV big-core RT-Smart（K2c）

- **固件提取**：SD 镜像 p1（偏移 10 MiB）是 K230 容器（528 B 头 + 4 B
  版本）；其 legacy uImage（load/entry `0x20_0000`）只有单组件 `rtt`，
  是 gzip 流但厂商把压缩方法字节写成 9。把该方法字节改成标准值 8 后
  解压得到 OpenSBI v0.9 + RT-Smart + MPP 的 20,259,032 字节镜像。脚本
  `scripts/build-k230-big-core.sh` 输出到
  `workspace/shared/resources/k230-big-core/<build_id>/official-rt-smart.bin`。
- **控制台**：内嵌 FDT（物理 `0x210000` 起）写 `serial@91400000`，但官方
  BSP 的 `drv_uart.c` 把 `UART_ADDR` 硬编码为 `0x91403000`（UART3，
  IRQ 19），所有 `rt_kprintf` 走 UART3；Linux 的 UART0 是另一路。
- **S 模式定时器**：官方 `tick.c` 默认（无 `TICK_USE_SBI`）直接写 CLINT
  扩展窗口 `STIMECMPL0/H0 = 0xD000/0xD004`（SSIP0 在 `0xC000`），由
  硬件置 `mip.STIP`。模型必须实现这个 SiFive 风格 S 模式窗口（含
  `local_core_view` 下的按核路由）；CPU 的 `mip.STIP`/`SSIP` 由平台线
  驱动，但只清理由该线自己置的位（保留 OpenSBI 通过 CSR 写的 STIP
  latch）。缺了它，官方固件在第一次 `rt_thread_delay` 后
  tick 永不返回，CPU1 永久停在 `rt_thread_idle_entry` 的 idle hook
  循环（PC `0x33DFAC/0x33DFB2`，mip=0，日志停在 `vicap_mcm_init`）。
  自建 RT-Smart 用 `TICK_USE_SBI`，所以 K2b 没暴露这个问题。
  注意 `local_core_view`（mhartid 恒 0）只在传 `--big-core-firmware`、
  两核各跑独立固件时启用；标准多 hart 集群启动单个 OpenSBI 镜像时
  必须保持 hartid 0..N-1，否则 little-core OpenSBI 双 hart 都当自己是
  启动 hart，在打 banner 前就挂死。
- **修复后的官方启动**：UART3 依次出现 `OpenSBI v0.9` → MPP 版本探测
  告警（未建模外设版本寄存器读回 0）→ `mpp built ...` →
  `vicap_mcm_init` → `RT-SMART Hello RISC-V.` → `msh />`；Linux 侧
  `k_ipcm` 初始化后，官方 RT-Smart 打出 `<ipcm> phys 0x180000,
  size 0x79000`，即与 Linux 的 IPCM 共享区握手成功。厂商固件自身带
  `thread_stats_scheduler_hook <addr>` 高频调度器 hook 输出（模拟器
  的 mtime 按批次推进，同一次 tick 内的多次调度会走该 hook 的
  "时间未前进" 分支），日志会很大，测试脚本按标记匹配。
- **RVV**：固件内嵌的 `fastboot_app.elf`（nncase AI demo）使用 RVV 1.0。
  最初用户态在 vaddr `0x20055F7D6` 执行 `0x058076D7`（vsetvli）触发
  非法指令并被内核杀掉；实现 RVV 子集（见 [[k230-rvv]]）后，demo 可
  运行到 `press 'q' to exit application!!`。之后曾出现
  `terminate:load_model failed`，根因不是资源路径，而是
  `runtime_module::create` 的自动向量化 strncmp 用到的 `vmor.mm`/
  `vfirst.m` 未被正确建模，导致模块名误判；补齐掩码逻辑、归约、
  段加载（vlseg/vsseg）和 `vsetvl`（寄存器形式，内核向量上下文恢复
  用）后，模型加载成功、demo 持续运行，IPCM 握手也照常完成。此前
  "官方固件无 RVV"的结论只对内核段成立，demo 用户程序有向量。
- **主机密钥与派生 SD 镜像（2026-12-06）**：SD 镜像以内存副本挂载
  （guest 写入不落盘），每次启动 `ssh-keygen -A` 都重新生成主机密钥；
  RSA/DSA 生成在模拟器里很重（12e9 步时 DSA 仍未完成）。Linux 侧
  `k_ipcm` 也被推到 253 s，RT-Smart 的 IPCM 握手要等 RT 发现线程轮询
  到 alive 位，14e9 步内不一定出现。因此检查登录的三个平台测试
  （official-rt、rtos、media）改用 `scripts/k230-sd-ssh-keys.sh` 生成
  的派生镜像：只把与首次启动同类的 SSH 主机密钥预置进 /etc/ssh
  （0600、root:root），镜像其余内容不变，启动走“已初始化设备”的
  快速路径，12e9 步即可到登录。派生镜像按源镜像 SHA-256 缓存，依赖
  主机 `ssh-keygen`（需支持 DSA；OpenSSH 9.8+ 已移除）和 `debugfs`
  （e2fsprogs）。`k230-ai` 继续用原镜像，并新增 `unhandled signal 4`
  检查覆盖真实 keygen 路径（见 [[k230-userspace-isa]]）。实测派生镜像
  下 12e9 步 PASS：登录、IPCM 握手、demo 提示与 SIGILL 检查全部通过，
  census 与冻结基线一致（17 HIT/0 TRAP，`989392f3…135a70`）。
- **验收**：`./run.sh test k230-official-rt` 检查 UART0 的 Linux 登录和
  UART3 的官方 OpenSBI/MPP/Hello/msh 标记、IPCM 共享区握手的
  `<ipcm> phys 0x180000`，以及 nncase demo 打印
  `press 'q' to exit application!!` 且不出现 `terminate:load_model failed`。
  Linux 日志还要求不出现用户态 `unhandled signal 4`、电源域
  `[K230_POWER]:Error` 和时钟 `[ERROR K230_CLK]`（见 [[k230-power]]、
  [[k230-userspace-isa]]）。
- **媒体链路（K4.3）**：在 I2C/GPIO/SYSCTL、CSI/ISP、DSI、VSE 模型接入后，
  `fastboot_app.elf` 不只停在 `press 'q'`，而是继续完成 sensor/ISP/VICAP/
  VO-DSI 初始化并进入 `dump_frame → model.run → dump_release` 推理循环；
  合成帧由 ISP MI 通道注入，`./run.sh test k230-media` 验收。详见
  [[k230-media]]。

相关：[[k230-ipcm]]、[[k230-modeling-plan]]、[[k230-reference]]、
[[k230-media]]。
