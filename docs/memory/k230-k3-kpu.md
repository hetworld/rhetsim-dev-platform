---
name: k230-k3-kpu
description: "K230 KPU（gnne）/AI2D 功能模型 K3.0：寄存器握手、IRQ 189/191、L2/SRAM 窗口、/dev/mem 用户态编程路径、guest 探针与 romfs 打包"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T17:41:00+08:00
---

# K230 KPU（gnne）/ AI2D（K3）

## 硬件/驱动事实

- **驱动只是壳**：RT-Smart 的 `/dev/gnne_device` 只有 lock/trylock/unlock
  ioctl 和 poll；`/dev/ai_2d_device` 的 ioctl 为空。全部寄存器编程来自
  用户态 nncase runtime：`open("/dev/mem")` + `mmap(物理地址)`（RT-Smart
  `rt_dev_mem.c` 的 `RT_FIOMMAP2`/`lwp_map_user_phy`），然后直接读写。
- **KPU 窗口** `0x8040_0000`（模型 0xC00）：GNNE 寄存器文件从 `+0xF0`
  开始；`start/end/bp PC` 在 `0x100/0x104/0x108`；`ctrl` 64 位在
  `0x120/0x128`，**高 32 位是写掩码**（runtime 写 `0x0000000900000009`
  启动；驱动写 `0x400000004` 清中断）；`status` 在 `0x130/0x138`
  （work_status[15:14] 0 idle/1 run/2 pending/3 error、reset_status[25:24]、
  intr_status bit31、intr_num[63:32]）；`ai2d_pc 0x180`、`time_out 0x190`、
  clk gate `0x200`。模型必须实现 idle→enable→完成→idle 的握手，否则
  runtime 的 `gnne_init`（disable + 轮询 reset_status）会挂死。
- **AI2D 窗口** `0x8040_0C00`（模型 0x400）：9 个 128 位寄存器，CPU 分
  四次 32 位从低到高写；`0x8C` bit31 是 `calc_enable` 触发；`0x90`
  intr_num（0 ok/1 timeout/2 exception）；`0xA0` bit0 写 1 清中断；`0xC0`
  wcd 超时。IRQ 分别接 PLIC **189（GNNE）/191（AI2D）**（TRM bit 173/175
  + BSP offset 16）。
- **内存**：KPU L2 `0x8000_0000`（2 MiB）、共享 SRAM `0x8020_0000`
  （2 MiB）；runtime 构造时经 `/dev/mem` mmap L2 512B 与 `0x80400000` 528B。
  硬锁寄存器 `0x9110_40A4` 读 0（mailbox 模型对越界组返回 0）。
- **demo 不会自己跑推理**：官方 `fastboot_app.elf` 在
  `kd_mpi_vicap_init` 就失败（日志 `k230-official-rt-rt.log`），
  `model.run` 从未调用；K3 需要自建 still-image harness。

## K3.0 实现

- 新 crate：`components/accel/rhetsim-accel-kpu`、`rhetsim-accel-ai2d`，
  均实现 `Unit + MemTarget + IRQ_SOURCE`；KPU 实现 ctrl 值+掩码、status
  镜像、timeout 影子与"立即完成"（K3.0），AI2D 实现寄存器字节镜像、
  触发/清中断/立即完成。IRQ 为电平线。
- `MemBus` 新增 `read_bytes/write_bytes(addr, …, initiator)`（按映射边界
  拆分，走 checker 与 `read_bulk/write_bulk`）；新增
  `TraceCategory::Mmio`。
- 清单 `platforms/reference/embedded/canmv-k230/soc/k230.toml`：新增
  `kpu-l2`/`sram0`（`rhetsim-mem-sram`）、`kpu0`/`ai2d0`，`sys-bus`
  initiators 增加两设备，IRQ 连接 189/191。
- 启动路径 `boot_riscv_linux`（`tools/rhetsim-cli/src/main.rs`）手工创建
  SRAM/KPU/AI2D、映射并挂 IRQ，总线 Arc 建好后 `set_bus`；CLI 注册表与
  `create_unit` 同步支持（generic Realizer 路径）。
- Realizer 集成测试 `crates/rhetsim-runtime/tests/k3_accel_platform.rs`
  验证总线映射与 IRQ 连线（mock sink 计数）。
- **guest 探针** `software/k230-ai/probe/main.c`：用户态打开
  `/dev/gnne_device`、`/dev/ai_2d_device`、`/dev/mem`，mmap
  L2/`0x8040_0000`/SRAM，执行 KPU ctrl/status/poll 握手、AI2D
  触发/poll、L2/SRAM 读写，打印 `PROBE: PASS` 等标记。
- **探针构建要点**（`scripts/build-k230-ai-probe.sh`）：
  `riscv64-unknown-linux-musl-gcc -static -O2 -mcmodel=medany -T
  <SDK>/src/big/rt-smart/userapps/linker_scripts/riscv64/link.lds`。
  缺 `link.lds` 时入口为 0（ELF 无法执行）；缺 `-mcmodel=medany` 时
  `R_RISCV_HI20` 重定位溢出（链接脚本把 .text 放到 `0x200000000`）。
- **romfs 打包**：`build-k230-rt-smart.sh --romfs DIR` 把目录复制进
  `$out/romfs-root` 后 mkromfs；build id 纳入 romfs 树哈希（变体并存）。
  `test k230-probe` 把探针打到 `/bin/probe.elf`，经
  `--aux-uart-input` 在 msh 执行并检查标记。
- **k230-image.sh 的清单手术**：原来从 `rv-core1` 一直删到 `dram0`，
  会把新增的 SoC 单元一起删掉；现改为只删 `rv-core1` 单元块，并用正则
  从 initiators 列表移除 `"rv-core1"`。

## 下一步（K3.1/K3.2）

- K3.1：闭源 32 位内部 ISA 的编码闭环已完成（97 个编码类、`kpu-disasm`、
  与 `.sc` 逐操作数一致，见 [[k230-kpu-isa]]）；下一步实现解释器
  （标量/CCR/MMU/DM/PU/MFU/END/INTR），官方 demo 不是推理 harness，
  需用 still-image app。
- K3.2：AI2D 像素流水线（bilinear half-pixel + constant pad 优先）。
- 验收：`test k230-ai` 与 nncase K230 x86 模拟器输出对齐。

相关：[[k230-kpu-spike]]、[[k230-rvv]]、[[k230-official-rt]]、
[[k230-kpu-isa]]、[[k230-modeling-plan]]。
