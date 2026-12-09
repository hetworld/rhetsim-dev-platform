---
name: k230-ai2d-perf
description: "K230 AI2D 双模型：功能设备与纯性能设备（同一 MMIO/IRQ 191 契约、0x8C bit31 触发、CLINT 截止点延迟完成），构建时 model 选择与跨模型 work 校对"
metadata:
  node_type: memory
  type: project
---

# K230 AI2D 性能设备（K6）

## 结论

K230 的 AI2D 现在与 KPU 一样有两个**构建时可选择**的实现，二者实现同一
套 MMIO/IRQ 契约（窗口 `0x8040_0C00`、36 字配置、IRQ 191）：

- **功能模型** `rhetsim-accel-ai2d`：执行真实双线性 resize + 常量
  padding 并写输出张量，作为逐字节金标；新增 `Ai2dWork` 实际计数、
  `failed_jobs()` 与 `work()`。
- **性能模型** `rhetsim-perf-ai2d`（`Ai2dPerf`）：**纯性能**，不执行
  数学、不写 guest 内存；在 `calc_enable` 触发时快照 36 字窗口、解码并
  解析计算 work，按 `Ai2dTiming` 折算时长并 arm 一个 CLINT tick 截止点；
  启动循环在截止点写回 `intr_num` 并拉 IRQ 191。guest 的
  `ai2d_builder::invoke` 每瓦片 `poll(fd, POLLIN, -1)` 正常返回。

选择方式（A4）：AI2D 是一个 class（`rhetsim-accel-ai2d`）的两个模型，
manifest 用 `fidelity = "functional" | "loose" | "approximate"` 选择；
`--fidelity-for rhetsim-accel-ai2d=loose` 按 kind 覆盖，整机
`--fidelity balanced` 也可。旧的 `[units.config] model = "functional" |
"performance"` 和 `--k230-ai2d-model` 仍可用但会告警
（performance→balanced，`timing_profile = "accurate"` 时→accurate）。
AI 全链路（720×1280×3 → 320×320）每次 15 个 64×64 瓦片作业；media 链路
不用 AI2D。

## 设备状态机

| 事件 | 行为 |
|---|---|
| 写 0x8C 且该 u32 bit31 置位 | 快照 36 字 → `decode` + `measure`；成功则算 `duration = Ai2dTiming::account` 并**入队**（队首立即 arm `deadline = clock + ceil(duration/100 ns).max(1)`，其余等前一个完成）；失败（如 probe 的空窗口）→ `intr_num=2`、`failed_jobs++`、清空队列并立即拉 IRQ |
| 队列非空时再次触发 | 追加到队尾，**不丢弃**（vendor builder 会先提交整批瓦片窗口再 poll 一次） |
| `poll(now)` 到期 | 串行完成所有 `deadline <= now` 的瓦片：累计 work、`jobs++`；`intr_mask==0`（word31 bit30）且非 cmd_id 时写回 `intr_num=0` 并拉 IRQ，中间瓦片静默完成；下一瓦片的 `deadline = 前一个 deadline + duration`；幂等 |
| `0xA0` bit0 | 清中断/拉低 |
| reset | 清状态（含队列）并拉低 |
| `0xB0`/`0xC0` | 仅存（watchdog 不超时建模） |

### 批次与中断

厂商 `ai2d_builder::invoke` 按 `split_pos_` **分批**：一个批次里连续写多个
瓦片窗口（每个都重写 0x8C 且 bit31=1），然后**只 poll 一次**并读一次
`0x90`；15 个瓦片的 `--full` 负载通常落在同一批（144 + 14×32 = 592 B
< 1024 B）。因此：
- 触发是**电平**而非边沿：每次写 0x8C（bit31 置位）都是一个作业，不能
  在 busy 时丢弃；
- `intr_mask`（word31 bit30）在中间瓦片为 1、批次边界/最后瓦片为 0；
  性能设备只在 `intr_mask==0` 的完成点拉 IRQ，guest 的这一次 poll 等到
  整批完成；
- 驱动事件位会被消费且合并；builder 不依赖 IRQ 次数，只读全局
  `intr_num`（0/1/2）。

设备从不访问 DMA 总线；`set_bus`/`realize` 仅保持契约兼容。`kind()`
仍为 `rhetsim-accel-ai2d`，`model()` 返回 performance。

## 启动循环集成（A4：框架驱动）

- boot 循环持有 `TimingCoordinator`（薄封装 `SyncBus`），KPU/AI2D 通过
  `SharedTimingModel`/`TimingBridge` 绑定；CLI 私有 `poll_devices`/
  `next_device_deadline` 已删除。
- 循环顶部、`idle_wait` 的 deadline 与返回后、每次 `clint.tick` 后调用
  `advance_ticks(mtime, ns_per_tick)`；有 pending 截止点时
  `step = min(batch, deadline - mtime)`，tick 与 exec 同步长；`events > 0`
  时唤醒 WFI hart。
- `idle_wait` 取 coordinator `next_event_ns` 的最小值。
- MTTCG 的两个闭包同样走 coordinator（有运行中 hart 时按 host 轮询节拍，
  K230 验收不走 MTTCG）。
- 结束日志：
  `k230-ai2d: model=... jobs=... failed_jobs=... output_pixels=...
  pad_pixels=... taps=... src_bytes=... dst_bytes=... dma_reads=...
  dma_writes=... last_duration_ns=...`（functional 时长为 0）。

## 跨模型校对

- 功能 `execute` 在循环中**实际计数**：每次行读的 span 字节、每像素 4
  taps、内容/pad 行写与 DMA 事务；`measure` 用共享的 `TilePlan` 解析
  计算，二者在普通/pad 边/边界 clamp 配置上逐字段相等。
- 功能 AI 实测：
  `jobs=15 failed_jobs=0 output_pixels=172800 pad_pixels=134400
  taps=691200 src_bytes=1371600 dst_bytes=307200 dma_reads=5400
  dma_writes=4800`。
- 性能 AI（两个性能设备）用 `--no-compare` 跑同一 harness，脚本要求
  AI2D 九项与功能参考完全一致，同时 KPU 仍 `jobs=31 kpu_steps=43547`。
- 性能 probe（`--k230-ai2d-model performance`）触发空窗口：RT 日志
  `AI2D: poll=1 intr_num=2`、`AI2D: probe PASS`，不悬挂。

## 报告与时序模型

- 独立 `k230-ai2d-perf.{json,md}`（`report="rhetsim-k230-ai2d-perf"`，
  schema 1）：`ai2d.metrics`（九项 work + total/dma_ops/failed_jobs）、
  `ai2d.timing.{balanced,accurate}`、`models.ai2d` 参数、assumptions、
  DRAM、FNV-1a64 digest。KPU 的 schema 2 报告不动。
- `Ai2dTiming` 默认假设：800 MHz、每周期 2 个输出像素、line buffer
  64 B/ns、DDR 8 B/ns、每瓦片 100 ns DMA 延迟 + 200 ns 触发开销；
  balanced 重叠 compute/memory，accurate 串行。
  `px_ns = ceil(pixels×1e9/(clock×ppc))`、
  `sram_ns = ceil((src+dst)/64)`、`compute = max(px,sram)`、
  `transfer = ceil((src+dst)/8)`、
  `memory = jobs×100 + transfer`、
  `core = max|sum`、`duration = core + overhead`（stall=0；队列按
  模型时间串行完成）。
- `k230-ai2d-perf-check.py` 校验 digest、名称/schema、work 恒等式
  （`taps==4×output_pixels`、`dst_bytes==output+pad`、`total_*`、
  `dma_ops`）、verification、参数为正、balanced overlap / accurate
  串行、逐字段重算计时分解、accurate≥balanced、DRAM 一致。
- 该负载实测 balanced 约 214,350 ns、accurate 约 322,350 ns（访存受
  限：源+目的 1,678,800 字节）。

## 已知限制

- 纯性能模式不写 AI2D 输出；AI 金标/逐字节比较只在功能模型跑，
  `k230-ai` 的 `--full` 金标检查不变。
- 性能设备把整批触发排队并串行完成；IRQ 只在 `intr_mask==0` 的批次
  边界拉高，中间瓦片静默完成。
- Realizer（`create_unit`）路径用 dummy clock，没有启动循环推进，
  性能设备不会完成；K230 验收走手动 boot 路径，与 perf KPU 相同。
- cmd_id 瓦片完成时不拉 CPU 中断（契约与功能模型一致）；本 AI 负载
  使用 IRQ 191。

## 测试

```bash
./run.sh test k230-probe                              # 功能 probe（AI2D 异常路径也接受）
RHETSIM_ARGS="--k230-ai2d-model performance" ./run.sh test k230-probe
./run.sh test k230-ai                                 # 功能金标（AI2D 逐字节一致）
./run.sh test k230-ai --kpu-model performance --ai2d-model performance \
  --no-compare \
  --reference-summary .../k230-kpu-functional.txt \
  --ai2d-reference-summary .../k230-ai2d-functional.txt --ai2d-jobs 15
python3 scripts/tests/k230-ai2d-perf-check.py --expect-jobs 15 \
  .../perf/k230-ai2d-perf.json
./run.sh test k230-perf-device                        # probe 两模型 + media KPU 跨模型
./run.sh test k230-k4                                 # 全量门禁（含 AI2D 步骤）
```

## 相关

- [[k230-perf]] — K5 KPU 性能设备（同一套构建时选择/延迟完成模式）
- [[k230-pipeline-perf]] — K7 端到端 AI2D→KPU 流水线性能报告与基准
- [[k230-pipeline-steady-state]] — K8 多帧聚合与稳态上下界
- [[k230-kpu-isa]] — AI2D 寄存器与像素语义
- [[k230-ai2d]] — K3.2 AI2D 功能路径（若无独立笔记见 k230-kpu-isa）
- [[k230-k4-closeout]] — K6 门禁步骤与记录
- [[k230-modeling-plan]] — K6 进展
