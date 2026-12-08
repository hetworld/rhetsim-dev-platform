---
name: boundary-channel-abi
description: Guest Channel ABI：DTB compatible/reg/interrupts、寄存器表、busybox devmem 验证；无 Linux 内核驱动，guest PowerControl 尚未实现
metadata:
  type: project
---

# Boundary Channel Guest ABI（2026-12-08，F1.8）

F1.7 的 boot boundary 接线让 root side 窗口进入模拟器；F1.8 把它暴露给
guest。ABI 目前是 **RhetSim 自定义 ABI**，没有 Linux 内核驱动，guest 用
`/dev/mem`（busybox `devmem`）验证。

## DTB 绑定

每个 root-side Channel 在 boot DTB 生成一个节点：

```dts
soc {
    channel@30000000 {
        compatible = "rhetsim,boundary-channel";
        reg = <0x0 0x30000000 0x0 0x1000>;
        interrupt-parent = <&plic>;
        interrupts = <1>;              // 仅 irq 配置时存在
        rhetsim,boundary-id = "mbox0";
        rhetsim,side = "a";
        status = "okay";
    };
};
```

- 节点名 `channel@<window_base:x>`；放在 `/soc`（存在时）否则 root。
- `reg` 是 root side 的窗口（base/size），地址/大小 cells 沿用 boot DTB
  的 2/2 布局。
- `interrupts` 是该 side 在 boot 主 PLIC 上的线号；不配置 irq 时不生成
  `interrupt-parent`/`interrupts`。
- `rhetsim,boundary-id` / `rhetsim,side` 用于 guest 驱动匹配；side 为
  `"a"`/`"b"`。
- child side 在 passive 子域，不生成 guest DTB 节点。

## 寄存器（side-local 窗口偏移）

| Offset | Name | 语义 |
|---|---|---|
| `0x00..0x1C` | DATA0..7 | 两侧共享的 32-bit 数据寄存器 |
| `0x20` | STATUS | bit0 = 本侧 pending doorbell |
| `0x24` | DOORBELL | 写任意值：置对侧 pending 并拉高对侧 IRQ |
| `0x28` | IRQ_ACK | 写任意值：清本侧 pending 并拉低本侧 IRQ |
| `0x2C` | ID | 只读，`0x43484E4C`（"CHNL"） |

其余窗口偏移读 0、写忽略。窗口默认 0x1000，最小 0x40。

## Guest 验证

initramfs 的 busybox 已包含 `devmem`/`hexdump`，无需重建 rootfs。
`./run.sh test boundary-guest <instance>` 会：

1. 从 `bin/platform.toml --print-expanded` 生成 root v2 manifest；
2. 追加 passive 子域、`dpu-bus` 和带 root IRQ 的 Channel；
3. 通过 `--uart-input-at` 注入：
   ```
   busybox devmem 0x3000002C 32          # 0x43484E4C
   busybox devmem 0x30000000 32 0x12345678
   busybox devmem 0x30000000 32          # 0x12345678
   cat /proc/device-tree/soc/channel@30000000/compatible
   ```
4. 断言 CHNL ID、共享 data 读写、DTB compatible/boundary-id 和完成 marker。

注意 busybox applet 不一定会创建 `/bin/devmem` 链接，使用
`busybox devmem ...`。

## 限制

- 没有内核驱动/UIO/中断 claim；`devmem` 只是 ABI 冒烟。
- child passive，doorbell 到 child 的 IRQ 无人消费；双向通信要等 active
  child 执行。
- Guest PowerControl MMIO/请求队列、结果回写、Scheduler 运行期电源联动
  尚未实现；F1.8 只覆盖 Channel 窗口 ABI。
- 窗口越界/IOMMU 检查未实现。

相关：[[manifest-authoring-model]]、[[domain-execution-boundary-contract]]。
