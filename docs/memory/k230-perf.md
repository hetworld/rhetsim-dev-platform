---
name: k230-perf
description: "K230 KPU 双模型：功能设备与纯性能设备（同 MMIO、延迟完成、跨模型 kpu_steps 校对），构建时用 manifest model 键选择"
metadata:
  node_type: memory
  type: project
---

# K230 KPU 性能设备（K5）

## 结论

K230 的 KPU 现在有两个**可构建时选择**的实现，二者实现同一套 MMIO/IRQ
契约（窗口 `0x8040_0000`、ctrl/status/timeout、IRQ 189）：

- **功能模型** `rhetsim-accel-kpu`：执行真实 GNNE 计算、写输出张量，作为
  golden 参考；新增 `kpu_steps()`（成功作业执行指令数之和）用于跨模型
  校对。
- **性能模型** `rhetsim-perf-kpu`（`KpuPerf`）：**纯性能**，不执行
  conv/PDP/MFU 数学、不写 guest 内存；在 enable 时快照程序/tensor 表，做
  独立 count-only 重放，按 `KpuTiming` 折算时长并 arm 一个截止点；
  `TimingModel::advance` 在截止点置 IDLE、拉 IRQ。guest 能看到建模延迟，
  runtime 的 `poll(fd, POLLIN, -1)` 正常返回。

选择方式（A4）：KPU 是一个 class（`rhetsim-accel-kpu`）的两个模型，
manifest 用 `fidelity = "functional" | "loose" | "approximate"`
（`analytical` 也可）选择；`--fidelity-for rhetsim-accel-kpu=loose`
按 kind 覆盖，整机 `--fidelity balanced` 也可。旧的
`[units.config] model = "functional" | "performance"` 和
`--k230-kpu-model` 仍可用但会告警：functional→functional，
performance→balanced（`timing_profile = "accurate"` 时→accurate）。

## 设备状态机

| 事件 | 行为 |
|---|---|
| enable 上升沿 | 读 start/end PC、`REG_TIME_OUT`；从 DDR 快照程序 `[start,end+4]`（≤4 MiB）与 512 B tensor 表；`replay_job`（超步数上限→失败）；`duration = KpuTiming::account(work{ jobs:1 })`；`deadline_tick = mtime + ceil(duration/ns_per_tick)`；置 RUNNING，不拉 IRQ |
| 快照/重放失败 | ERROR + exception + IRQ 立即拉高，`failed_jobs++`，不计 `jobs`（probe 的空程序走此路径） |
| `poll(now)` | pending 且 `now >= deadline`：累计 work/steps，IDLE + intr，`jobs++`，锁外 raise 电平 IRQ；幂等 |
| disable | 取消 pending，IDLE、`reset_status=0`，不计作业 |
| `INTR_CLEAR` | 清 intr、lower 线 |
| double enable | 忽略（runtime 先读 work_status busy） |
| reset | 默认状态并 lower |

`reset_status` 恒 0，保证 `gnne_init` 的 spin 立即结束。`REG_TIME_OUT`
仅作为重放步数上限（`timeout*1000`，0→50M，cap 200M），与功能模型一致；
不做墙钟 cap（runtime 写 200000，建模时长 ~µs 级）。

## 启动循环集成（A4：框架驱动）

- boot 循环持有 `TimingCoordinator`（薄封装 `SyncBus`），通过
  `SharedTimingModel`/`TimingBridge` 绑定 KPU/AI2D；CLI 私有
  `poll_devices`/`next_device_deadline` 已删除。
- 每轮顶部、`idle_wait` 之后、每次 `clint.tick` 之后调用
  `advance_ticks(mtime, ns_per_tick)`；`events > 0` 时唤醒 WFI。有 pending
  deadline 时 `step = min(batch, deadline - mtime)`，保持 100 ns/指令的
  时间比例，并以 100 ns 分辨率命中截止点。
- 设备共享一个 `Clock`（ns），`KpuPerf`/`Ai2dPerf` 的 `advance` 推进它；
  `next_idle_delta`/`idle_wait` 把 coordinator 的 `next_event_ns` 纳入最小值。
- MTTCG 的 `device_poll`/`device_next` 也走 coordinator。有运行中 hart 时
  按 host 轮询节拍，可能晚于精确时刻；K230 验收不走 MTTCG。
- `jobs` 只在完成时 ++（media stop 依赖此语义）；1e9 步兜底保留。
- 结束日志：
  `k230-kpu: model=<functional|performance> jobs=... failed_jobs=... kpu_steps=... last_duration_ns=...`

## 报告与跨模型校对

- 报告 schema 升到 **2**，`verification.source = "functional" |
  "performance"`；性能 source 的 `functional_steps` 与 `match` 为 null，
  并带 `failed_jobs`；`replay_steps == metrics.instructions`。功能 oracle
  模式（库单测/旧 trace 路径）仍校验 functional/replay 步数相等。
- 跨模型硬门禁：同一 workload 的功能 boot 与性能 boot 必须给出相同的
  `jobs` 与 `kpu_steps`。media 是设备验收（31 个异构 GNNF 函数、无输出
  compare）；AI 是 L1 报告验收（功能 boot 写参考 summary，性能 boot 用
  `--no-compare` 跑 harness 并比对）。
- 实测（2026-12-06）：media 与 AI 均为 `jobs=31`、`kpu_steps=43547`、
  `failed_jobs=0`；media 最后作业建模时长 3012 ns；media summary
  `frames=3/kpu_jobs=31/first_sum=0x568bcdc5` 与功能模型一致。
- 报告由性能设备在 boot 结束时写 `k230-perf.{json,md}`（FNV-1a64
  digest）。AI 性能报告见 K4 日志。

## 已知差异（已定位，2026-12-06）

- 退役的内嵌计数（commit `5c4c108`）在 AI workload 上给出
  `macs=477980544`；独立重放给出 `macs=470185986`（差 1.66%），但
  `instructions=43547`、`l2=723307188`、`ddr=6462780` 完全一致，
  `balanced_ns` 两版也相同（5,652,388；该负载访存受限，MAC 不进关键路径）。
- 根因：重放只带**程序 + 512 字节 tensor 表**。`L2_LOAD`/`L2_STORE`/
  `L2_LOAD_W` 只做字节计数，**不把数据填入重放的 L2 映射**，且每个作业从
  空 L2 开始（功能设备的 L2 跨作业保留）。程序若用标量 load 从 L2/DDR
  数据（tensor 表之外）取卷积配置（如 `sspad` 的 group/padding），重放
  读到 0；同一路径下的指令数与按配置解析的 L2/DDR 字节仍精确，只有依赖
  这些数据的 MAC 计数会偏。
- 因此 MAC 不是跨模型校对量：跨模型硬门禁是 `jobs`/`kpu_steps`。性能
  设备的 work 定义以独立重放为准并在此冻结；若以后需要逐位 MAC 对齐，
  需要在 trace 里携带初始 L2 内容或让重放镜像 L2 数据，代价是 trace 体积。

## 测试

```bash
./run.sh test k230-probe                     # 功能 golden 握手
./run.sh test k230-media                     # 功能媒体链
./run.sh test k230-ai                        # 功能 AI golden（写参考 summary）
RHETSIM_ARGS="--k230-kpu-model performance" ./run.sh test k230-probe
./run.sh test k230-perf-device               # 功能参考 + 性能 media/probe 跨模型
./run.sh test k230-ai --kpu-model performance --no-compare \
  --reference-summary workspace/instances/canmv-k230/logs/k230-ai/k230-kpu-functional.txt
python3 scripts/tests/k230-perf-check.py \
  workspace/instances/canmv-k230/logs/k230-ai/perf/k230-perf.json
./run.sh test k230-k4                        # 全量门禁（含性能设备步骤）
```

## 相关

- [[k230-kpu-isa]] — GNNE 指令集与 K3 运行
- [[k230-ai2d-perf]] — K6 AI2D 性能设备（同一套构建时选择/延迟完成模式）
- [[k230-pipeline-perf]] — K7 端到端 AI2D→KPU 流水线性能报告与基准
- [[k230-pipeline-steady-state]] — K8 多帧聚合与稳态上下界
- [[k230-k4-closeout]] — K4 门禁与新的性能设备步骤
- [[k230-modeling-plan]] — K5 性能设备进展
- [[k230-media]] — 官方 demo 与媒体停机
