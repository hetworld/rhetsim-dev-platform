---
name: npu-abi
description: NPU ABI v0.1 草案：MMIO 寄存器、命令环/描述符、IRQ、Linux firmware/KMD/UMD 接口与 DT 节点
status: draft
metadata:
  type: project
---

# NPU ABI v0.1（草案，2026-12-04）

> 状态：**草案**。P1 N1 的冻结目标；确认后版本号升为 v0.1 final，后续只加不改。
> 形态：`riscv-virt` 上的 MMIO platform device；`k230` 为 NPU 参考板；
> 固件从 Linux 侧开始，不做裸机/RTOS MCU 固件；P1 不做 PCIe NPU。
>
> 2026-12-05：平台设备/DT、KMD/UAPI、module-enabled guest kernel、DMA
> buffer 分配和 UMD 已落地。guest 加载 `npu.ko` 后 probe 成功，
> `NPU_IOC_QUERY` 返回 v0.1，GEMM/softmax 与标量 golden 一致；
> `./run.sh test npu` 覆盖 probe/QUERY/GEMM/softmax。

## 1. 分层与假设

```text
UMD / runtime / GEMM+softmax
        │  ioctl / mmap
        ▼
Linux KMD + Linux-hosted firmware（内核线程）
        │  MMIO + IRQ
        ▼
rhetsim-accel-npu 模型（队列/描述符/DMA/MAC）
```

- **Firmware**：v0.1 运行在 Linux 侧，由 KMD 启动一个内核线程作为命令处理器，
  负责队列消费、错误恢复和完成通知；不引入独立 MCU 域。若后续需要独立
  firmware，保持同一 MMIO/queue ABI，只替换队列消费者。
- **地址**：v0.1 不做 NPU IOMMU；描述符中的地址是 guest physical address。
  KMD 负责分配 DMA 可用缓冲（模拟器内无缓存模型，但契约按 coherent buffer 写）。
- **字节序**：little-endian；寄存器 32 位；队列/描述符 64 字节对齐。

## 2. MMIO 寄存器（BAR0，4 KiB）

| Offset | Name | Access | 说明 |
|---|---|---|---|
| 0x000 | VERSION | RO | `0x0001_0000`（v0.1） |
| 0x004 | CAPS | RO | bit0 GEMM_INT8, bit1 GEMM_FP16, bit2 SOFTMAX；bits 8–15 queue depth |
| 0x008 | CONTROL | RW | bit0 enable, bit1 reset (self-clear), bit2 irq_enable |
| 0x00C | STATUS | RO | 0 idle, 1 busy, 2 error |
| 0x010 | QUEUE_BASE_LO | RW | descriptor ring base, low 32 |
| 0x014 | QUEUE_BASE_HI | RW | descriptor ring base, high 32 |
| 0x018 | QUEUE_SIZE | RW | ring entries, power of two, 16–256 |
| 0x01C | QUEUE_TAIL | RW | driver producer index (monotonic) |
| 0x020 | QUEUE_HEAD | RO | device consumer index (monotonic) |
| 0x024 | IRQ_STATUS | RW1C | bit0 done, bit1 error, bit2 queue-empty |
| 0x028 | IRQ_ENABLE | RW | same bits as IRQ_STATUS |
| 0x02C | ERROR | RO | last error code（见 §5） |
| 0x030 | DOORBELL | WO | write 1 to notify the queue |
| 0x034–0x0FF | — | — | reserved |
| 0x100–0xFFF | — | — | reserved（未来 SRAM/DMA 窗口） |

## 3. 描述符（64 B）

| Offset | Size | Field | 说明 |
|---|---|---|---|
| 0x00 | u32 | opcode | §4 |
| 0x04 | u32 | flags | bit0 relu, bit1 bias；其余 0 |
| 0x08 | u64 | input_addr | A / input base |
| 0x10 | u64 | input_len | bytes；GEMM 覆盖 A+B（B 紧随 A） |
| 0x18 | u64 | output_addr | C / output base |
| 0x20 | u64 | output_len | bytes |
| 0x28 | u32 | m | GEMM M（softmax 用 1） |
| 0x2C | u32 | n | GEMM N / softmax 长度 |
| 0x30 | u32 | k | GEMM K |
| 0x34 | u32 | dtype | 0 INT8, 1 FP16, 2 BF16, 3 FP32 |
| 0x38 | u32 | scale | Q8.8；0 表示无缩放 |
| 0x3C | u32 | status | 0 pending, 1 done, 2.. error（device 写回） |

- 关联：描述符在环中的位置（index）就是 tag；KMD 用 `tail` 记录提交序号。
- 提交顺序：driver 写 descriptor → `wmb`/`fence(StoreStore)` → 写 `QUEUE_TAIL`
  → 写 `DOORBELL`。设备在 doorbell 后读取 tail，保证看到完整描述符。
- 完成顺序：device 写 descriptor.status → `fence` → 更新 `QUEUE_HEAD` →
  置 `IRQ_STATUS.done` → 按 `IRQ_ENABLE` 拉 IRQ。
- 环满：`tail - head >= QUEUE_SIZE`；driver 等待 IRQ 或轮询 head。

## 4. Opcode

| Opcode | Name | 语义 |
|---|---|---|
| 0 | NOP | 完成，无操作 |
| 1 | GEMM_INT8 | A[M,K] × B[K,N] → C[M,N]，INT8 输入，INT32 累加，按 scale/flags 输出 |
| 2 | GEMM_FP16 | FP16 输入，FP32 累加（v0.1 可选） |
| 3 | SOFTMAX | 输入 n 个 FP32，输出 n 个 FP32（max-subtract，行内） |
| 4 | SYNC | 完成屏障，用于队列/内存顺序测试 |

- GEMM 输入/输出 row-major；A 从 `input_addr` 开始，B 紧随 A
  （偏移 `M*K` bytes），`input_len >= M*K + K*N`；C 在 `output_addr`。
- INT8 输出默认 INT32；带 scale 时按 Q8.8 缩放到 INT8/FP32（v0.1 先固定 INT32）。
- Softmax 输入/输出 FP32；v0.1 不做 batch/axis 参数。

## 5. 错误码

| Code | Name | 说明 |
|---|---|---|
| 0 | OK | 成功 |
| 1 | INVALID_OPCODE | 未知 opcode |
| 2 | BAD_ADDRESS | 地址未映射/不可 DMA |
| 3 | OUT_OF_RANGE | 长度/形状越界 |
| 4 | QUEUE_ERROR | 队列状态非法（size/head/tail） |
| 5 | TIMEOUT | 设备/固件超时 |
| 6 | DEVICE_ERROR | 内部错误 |

错误写入 `ERROR` 寄存器，并置 `IRQ_STATUS.error`；对应 descriptor.status 同步写错误码。

## 6. Linux firmware / KMD / UMD 接口

### KMD

- platform driver matching `rhetsim,npu-v0`；probe 映射 BAR、申请 IRQ、初始化队列。
- 启动 Linux-hosted firmware 内核线程：消费队列、处理 reset/error、完成通知。
- `/dev/npu0` ioctl：
  - `NPU_IOC_SUBMIT`: `{desc_addr, count, timeout_ms, tag}`；
  - `NPU_IOC_WAIT`: `{tag, timeout_ms, status}`；
  - `NPU_IOC_QUERY`: `{version, caps, head, tail, error}`；
  - `NPU_IOC_RESET`；
  - `NPU_IOC_ALLOC`: `{size, phys, offset, slot}`，从 16×64 KiB DMA
    arena 分配一个 slot；`NPU_IOC_FREE`: `{slot}`。
- `mmap`：offset 0 为描述符环；`NPU_DMA_MMAP_OFFSET + slot*64K` 映射
  DMA buffer（v0.1 固定 slot 模型）；KMD 负责 cache/coherency 契约。
- debugfs：队列 head/tail、最后的描述符、错误计数。

### UMD / runtime

- `npu_open()` / `npu_submit_gemm()` / `npu_submit_softmax()` / `npu_wait()`；
- UMD 只依赖 ioctl/ABI，不包含模拟器内部头文件；
- GEMM/softmax 的 reference 实现与标量 golden 对拍。

## 7. 设备树

```dts
npu0: npu@10000000 {
    compatible = "rhetsim,npu-v0";
    reg = <0x0 0x10000000 0x0 0x1000>;
    interrupts = <0 16 4>;          /* PLIC: SPI 16, level-high */
    interrupt-parent = <&plic>;
    queue-size = <64>;
};
```

- `riscv-virt`：先加开发节点；
- `k230`：NPU 参考板，在 k230 SoC composition 中加同一节点（地址/中断按板级
  memory map 调整），DTB model 保持板名。

## 8. 版本与兼容

- `VERSION = 0x0001_0000`；ABI v0.1 冻结后只做向后兼容追加（新寄存器/新 opcode）。
- 破坏性变更必须升 major，并在 KMD/UMD 做版本协商。
- 描述符 status 写回与 IRQ 语义是 v0.1 的稳定契约。

## 9. 测试计划（N1/N2）

- N1 单元：描述符编解码、队列回绕、环满、IRQ_STATUS、错误码、GEMM INT8
  与标量 golden、softmax。
- N2 Linux：probe、`/dev/npu0`、submit/wait、mmap、reset、错误注入。
- E1 顺序：driver 在 tail/doorbell 前 fence；device 在 status/IRQ 前 fence；
  用 DMA/IRQ 可见性测试验证。

## 10. 待定

1. Linux-hosted firmware 的形态：KMD 内核线程（本文假设）还是用户态 daemon？
2. 完成通知：descriptor status 写回（本文）还是独立 completion ring？
3. 是否在 v0.1 就支持多队列/优先级？
4. INT8 GEMM 的输出类型与 scale 语义（INT32 vs INT8/FP32）。
5. k230 的 NPU 地址/中断号与真实板级 memory map 的对应。

## 相关

- [[p1-dev-plan]] — P1 N1/N2
- [[platform-support-plan]] — RISC-V + NPU 锚点
- [[simulator-platform-roadmap]] — B 线/A 线
- [[hetero-riscv-soc]] — 现有 MMIO/PCIe 加速器实现参考
