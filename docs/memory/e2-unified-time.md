---
name: e2-unified-time
description: "E2 统一时间与因果第一切片：时钟域、JSONL 时间线、--timeline/--seed、SyncBus/Scheduler 确定性、KVM/MTTCG/DPU 内外层桥接"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T17:10:00+08:00
---

# E2 统一时间与因果（第一切片）

2026-12-05 落地，rhetsim `dev` `142fc59`（core 时间/时间线）、`800e9e0`
（scheduler）、`7ff3fc8`（SoC 内层桥）、`a62048d`（CLI）。平台 pin 同步更新。

## 时钟域

| Domain | 驱动 | 说明 |
|---|---|---|
| `sim` | 调度器 / SyncBus | 外层模拟时间；riscv boot 用 CLINT mtime（10 MHz，1 tick = 100 ns） |
| `mttcg` | MTTCG 工作时钟 | start 规范化；idle advance/stop 是宿主线程调度相关观察 |
| `kvm_host` | 宿主单调时钟 | `HostTimeBridge` 1:1 映射；KVM `exec` 返回预算，调度时间仍确定 |
| `inner` | 内层 SoC CLINT | 10 MHz；在 host doorbell / DMA start 时采样 |

核心 API 在 `rhetsim-core::time`：`ClockDomain`、`VirtualClock`（拒绝倒流）、
`HostTimeBridge`（host→sim 映射）、`Timeline`（因果事件）。

## 时间线（JSONL）

```bash
./run.sh start riscv-virt --batch --timeline logs/tl.jsonl --seed 7
./run.sh test boot riscv-virt -- --timeline /tmp/tl.jsonl     # 透传
./run.sh start riscv-virt --batch --mttcg --timeline /tmp/tl-mttcg.jsonl
rhetsim-cli -machine x86-kvm -kernel payload.bin -nographic --timeline /tmp/kvm.jsonl
```

首行 header：`{"timeline":1,"seed":N,"digest":"<hex>"}`；随后每行一个事件：

```json
{"id":1,"time_ns":0,"domain_time_ns":0,"domain":"sim","kind":"boot.start","cause":null,"observed":false,"detail":"..."}
```

- `time_ns` 是统一模拟轴；`domain_time_ns` 是域本地时钟；跨域事件（内层采样）
  用 `time_ns`=外层观察时间、`domain_time_ns`=内层时钟。
- `observed=true` 的事件来自宿主时钟/线程调度（KVM host 样本、MTTCG idle/stop、
  inner 采样），不参与 canonical digest；同一输入 + 同一 seed 的正常路径
  digest 相同，可作回放判据。
- `cause` 是事件 id；`record_caused` 校验 cause 存在且时间不倒流。
- SyncBus `advance_to` 拒绝倒流；参与者按插入顺序通知（修复 HashMap 随机序）。
- Scheduler 在 quantum 与 event 两种模式都维护 `now_ns`；事件驱动记录
  `scheduler.start/advance/event/stop`，quantum 模式记录 `scheduler.quantum`。
  重启时用 `set_now_ns` 延续时间。

## 证据（2026-12-05）

- `riscv-virt` 非交互启动两次：digest `269cc8c860a41c7a` 相同，252 个事件，
  时间单调。
- 同一启动 `--seed 42`：digest 变为 `173af5a554c4e6ec`（seed 参与 digest）。
- MTTCG 启动：`boot.start` + `mttcg.start` + 506 个 `mttcg.idle_advance` +
  `mttcg.stop` + `boot.exit`，时间单调；idle/stop 为 observed。
- x86 KVM quick 模式两次：digest `5e8a9001a064fcac` 相同；`kvm.stop` 为
  observed，detail 含 host_elapsed_ns。
- 测试：`timing_sync` 覆盖 scheduler 重放、KVM-like 预算执行、量子和事件模式；
  SoC `inner_time_bridge_is_monotonic` 覆盖内层域单调。

## 限制与下一步

- KVM/MTTCG/内层 os ticker 本质由宿主时间驱动，这些事件是 observed；
  确定性 digest 只覆盖模拟时间事件。
- 内层采样目前挂在宿主 doorbell 和 DMA start；逐 job/逐中断的更细样本可扩展。
- DMA 完成 → IRQ → CPU 应答的因果链尚未把 cause id 串起来（E1/E3 后续）。
- 错误退出走 `process::exit` 的路径可能不落盘；正常完成路径都写。
- `--timeline` 在 boot 路径记录 idle 跳时与生命周期事件，不记录每条指令。

## 相关

- [[p1-dev-plan]] — E2 使能层
- [[platform-support-plan]] — 统一时间/因果能力行
- [[hetero-riscv-soc]] — DPU 内外层与 SoC 时钟
- [[mttcg]] — MTTCG 工作时钟
- [[memory-model]] — E1 内存序（相关但独立）
