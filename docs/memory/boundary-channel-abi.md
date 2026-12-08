---
name: boundary-channel-abi
description: Guest Channel ABI：DTB compatible/reg/interrupts、DATA/DOORBELL 与 F1.10 PowerControl 寄存器、busybox devmem 验证；无 Linux 内核驱动
metadata:
  type: project
---

# Boundary Channel Guest ABI（2026-12-08，F1.8/F1.10）

F1.7 的 boot boundary 接线让 root side 窗口进入模拟器；F1.8 把它暴露给
guest，F1.10 增加 guest PowerControl 寄存器。ABI 目前是 **RhetSim
自定义 ABI**，没有 Linux 内核驱动，guest 用 `/dev/mem`（busybox
`devmem`）验证。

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
| `0x30` | POWER_REQ | 写：bits[2:0] action（0=on,1=off,2=suspend,3=resume,4=reset），bits[15:8] sequence |
| `0x34` | POWER_STATUS | 读：bits[1:0] phase（0=idle,1=pending,2=done），bits[4:2] result（0=ok,1=denied,2=busy,3=invalid_state,4=not_supported,5=bad_target,6=error），bits[7:5] action，bits[15:8] sequence |
| `0x38` | POWER_ACK | 写 bit0=1：清除 latched Done；pending 请求不取消 |
| `0x3C` | POWER_STATE | 读：bits[2:0] 对端域状态（0=off,1=on,2=suspended,3=resetting,4=transitioning,5=error） |

STATUS 编码：`phase | result<<2 | action<<5 | sequence<<8`。Power 请求
side-local，目标固定为 Channel 的**对端域**；只有 manifest 的
`[[power_grants]]` 授权后才执行。`POWER_STATE` 初始/复位为 On，boot
协调器在每次转换后发布真实 PowerManager 状态。重复写请求会返回
Busy；非法 action code 返回 NotSupported。窗口最小仍为 0x40。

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

F1.10 的 `./run.sh test power-control <instance>` 使用两个 active child：
root 写 `0x30` 发起 off/on/reset，读 `0x34` 的状态和 `0x3C` 的目标
状态；示例：

```
busybox devmem 0x30000030 32 0x00000201   # seq2, off
busybox devmem 0x30000034 32             # 0x00000222（done/ok/off/seq2）
busybox devmem 0x3000003C 32             # 0（Off）
```

未授权 action 返回 Denied（例如 `0x00000146` = done/denied/suspend/seq1）；
always_on 目标的 off grant 会被 manifest validator 拒绝。

## 限制

- 没有内核驱动/UIO/中断 claim；`devmem` 只是 ABI 冒烟。
- child side 不生成 guest DTB 节点；child-side power request 暂无 guest
  路径（active child payload 只能轮询共享数据）。
- PowerControl 完成是轮询，不产生完成 IRQ；POWER_STATUS bit1 保留。
- root 目标的 power 请求在 boot 路径返回 NotSupported（root 执行不受
  scope 门控）。
- 窗口越界/IOMMU 检查未实现。

相关：[[manifest-authoring-model]]、[[domain-execution-boundary-contract]]。
