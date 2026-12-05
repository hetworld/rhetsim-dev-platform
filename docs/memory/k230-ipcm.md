---
name: k230-ipcm
description: "K230 双系统 IPCM/mailbox/sharefs：共享区与 test finisher 冲突、双核独立 hartid 命名空间与本地 CLINT/PLIC 视图、auto-complete claim、mailbox 寄存器语义"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T14:00:00+08:00
---

# K230 双系统 IPCM / 共享内存

- 拓扑：Linux 在 CPU0（小核），RT-Smart 在 CPU1（大核）。厂商 IPCM
  共享区在物理地址 `0x100000`（1→0，0x80000）和 `0x180000`（0→1，
  0x79000），节点描述符页在 `0x1fd000`。Linux 为 master（LOCAL_ID 0），
  RT-Smart 为 slave（1）。
- **0x100000 冲突**：QEMU `virt` 继承来的隐式 SiFive test finisher 也在
  `0x100000`。它在 DRAM 之后注册，总线按后注册优先解析，于是 1→0 共享区
  落到 finisher 上，slave 写的 zone magic/size 全部丢失，master 在
  `ipcm_shared_zone_init` 永久报 `io mapping failed`。现在平台 manifest
  目标占用该窗口时不再映射 finisher。
- **双核命名空间**：K230 的两个 CPU 子系统互不缓存一致，各有独立的
  hartid 命名空间：厂商文档称 1.6GHz 带向量的大核为 CPU1，但它的
  `csr.mhartid` 读出 0（上游 k230.dtsi 因此只把它写成 `cpu@0`）。每个核
  访问同一地址的 CLINT/PLIC 时看到的是自己的本地视图：本地 hart 0 的
  timer/MSIP、context 0/1（M/S）。模拟器用 CLINT/PLIC 单元的
  `local_core_view` 表达：CPU 以总线 initiator id（非 mhartid）区分，
  initiator i 对 hart 0/context 0-1 的访问被路由到模型 hart i/context
  2i、2i+1；guest 可见的 mhartid 恒为 0。此前"RT-Smart 用 context 3"
  的补丁是共享视图模型下的权宜做法，已随本地视图模型移除。
- **auto-complete claim**：K230 PLIC 的 claim 读不等待 completion 写就
  重新允许该源。厂商 RT-Smart 的 `plic_handle_irq()` 循环 claim 且从不
  complete；PLIC 单元需配置 `auto_complete_claims = true`（canmv-k230
  manifest），否则 mailbox 门铃只会中断一次。
- **Mailbox** `0x91104000`：4 组 × 0x28 字节；每个方向有 EN/SET/CLEAR/
  STATUS/ERR 与 16 个 2-bit 门铃通道。SET 写通道号并 +1，CLEAR -1；
  每组一条电平 PLIC 线（源 109–112），两个方向共享。EN bit0 是中断使能；
  厂商驱动初始写 `0x10003`（raw-en | soft-reset | enable），所以 EN 写
  带 bit1 时仍要保存 enable 位。
- **调试手段**：`--dump-mem addr:len` 在退出时、`--dump-mem-at-ms n` 在
  guest 时间点把 DRAM 十六进制转储；`--uart-input`/`--aux-uart-input`
  按 guest 时间（DTB `timebase-frequency` 换算）注入控制台输入，
  `--uart-input-at ms:path` 追加后续分片（login 交棒给 shell 时会 flush
  掉已排队输入，所以登录和命令必须分批发送）。
- `test k230-sharefs` 验证链路：Linux 写 `/sharefs/linux.txt`，RT-Smart
  读回并写 `/sharefs/rt.txt`，Linux 再读回。

相关：[[k230-reference]]、[[k230-modeling-plan]]、[[plic-sstc-timer]]。
