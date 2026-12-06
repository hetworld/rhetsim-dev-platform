---
name: k230-pipeline-steady-state
description: "K230 多帧稳态流水线：AI harness --frames N 一次 boot 跑 N 次推理，pipeline 报告 schema 2（聚合/每帧阶段行、每帧顺序延迟、稳态串行/重叠上下界），checker/bench/K4 与 AI_DONE 停机钩子"
metadata:
  node_type: memory
  type: project
---

# K230 多帧稳态流水线（K8）

## 结论

K7 的 `k230-pipeline-perf` 只描述单次推理的顺序延迟。K8 让 AI harness
在一次 boot 内跑 N 帧（`--frames N`，1..16），把报告升到 schema 2：

- `stages.*.timing` 仍是整次运行的聚合分解（AI2D jobs=15N、KPU jobs=31N）；
- `stages.*.per_frame.timing = account(aggregate_work / frames)`，每个
  work/指令类别计数必须被 N 整除；每帧行与 N 无关，恒等于 K7 数值；
- `pipeline` = 每帧顺序延迟（与 K7 相同）；
- `steady_state` = 串行下界（AI2D+KPU）与理想跨帧重叠上界（max 阶段），
  含 milli-FPS 与 `bound` 阶段。

实测（2026-12-06，pinned kmodel，N=3）：

| 量 | balanced | accurate |
|---|---:|---:|
| AI2D 每帧 ns | 214350 | 322350 |
| KPU 每帧 ns | 5652388 | 6463336 |
| serialized ns / mFPS | 5866738 / 170452 | 6785686 / 147369 |
| overlapped ns / mFPS | 5652388 / 176916 | 6463336 / 154718 |
| bound | kpu | kpu |

聚合阶段（N=3）：AI2D 45 jobs、643,050/967,050 ns；KPU 93 jobs、
16,960,063/19,392,906 ns，聚合 KPU 行含 `stall_ns=2900`
（(93-64)×100），每帧行 stall=0。N=1 的聚合行等于 K7 数值。
N=3 pipeline digest `fnv1a64:b143eb25a51b1faa`。

## Harness `--frames`

- `--frames N` / `--frames=N`（1..16，默认 1）；N=1 时不打印 `AI_FRAME`，
  调用顺序/分配/哈希与旧 harness 完全一致（功能金标不变）。
- AI2D 源图/builder/输入张量只建一次；每帧 `AI_FRAME <i>`（仅 N>1）、
  AI2D invoke、`interp.run()`，打印每帧 `AI_IN`/`AI_AI2D`/`AI_OUT`。
- 只有帧 0 写导出 scratch（8 MiB/64 条记录；每帧约 11 条 883 KB），
  `AI_BIN`/`AI_DONE` 各一次。
- 性能 KPU 不写输出，帧间输出缓冲内容可能不同；逐帧不变量是
  AI_IN/AI_AI2D 哈希。脚本按帧块校验这些标记，并核对每帧 AI_OUT 数量。

## 停机钩子

`--k230-ai-stop-at-done`（需 `--aux-uart-log`）：辅助 UART 里滚动匹配
`AI_DONE`（锁存：单块可能包含标记之后 >64 B 的输出），再等 Linux 控制台
出现 `as init process` 且 KPU/AI2D 都没有 pending 截止点，置 `boot_stop`
并打印 `k230-ai: done marker reached; stopping (steps=...)`。N=3 实测
2.33e9 步（原 12e9 上限），约 5 倍加速。

## Census

v3 harness（`--frames`）改变了 `k230-ai` census 中每个编码类别的首次执行
PC（行内含 PC），但 21 个编码类别与 raw 编码完全不变。用缓存的 v2
harness 重放精确复现旧 SHA `1619e8e8…` 后，冻结基线上调为
`04aec37ce0ea9c0febb6c5f493952c6f7bcc69adb5b0f92d3ceb2911ff81ae38`
（21 HIT/0 TRAP）。

## Checker / 脚本 / 门禁

- `k230-pipeline-perf-check.py`：schema 2；`--expect-frames`、
  `--expect-ai2d-jobs-per-frame`、`--expect-kpu-jobs-per-frame`（聚合
  `--expect-*-jobs` 不变）；校验聚合与每帧行各自重算、`aggregate ==
  frames × per_frame`（全部 work 字段）、稳态上下界/FPS/bound；不断言
  聚合时长 = N×每帧（ceil/stall）。
- `k230-ai.sh`：`--frames N`（env `K230_AI_FRAMES`）；N>1 只允许 `--full`
  且两个性能模型；跨模型期望 = 功能参考 ×N（KPU jobs/steps 与 AI2D 七项
  work）；`--ai2d-jobs` 仍为每帧值；N>1 自动传停机钩子与
  `--k230-pipeline-frames`。
- `k230-perf-bench`：默认 `--frames 3`；checker 45/93、每帧 15/31、
  frames=3；打印每帧、稳态、聚合三张表；记录 schema 2。实测 repeat 2 ×
  frames 3：两次 pipeline JSON 逐字节一致（digest `b143eb25a51b1faa`），
  三个 checker 通过。
- K4：`k230_ai_perf --frames 3`；`k230_ai2d_perf --expect-jobs 45`；
  `k230_pipeline_perf` frames=3、聚合 45/93、每帧 15/31；退出标准
  `steady_state_pipeline_performance_model`。

## 限制

- 多帧只走双性能路径；功能/金标仍为 N=1（scratch 只记录帧 0）。
- 稳态重叠是**理想上界**（双缓冲、无共享带宽竞争），不是实测重叠调度；
  当前 harness 串行执行 AI2D 与 KPU。
- 聚合时长 ≠ N×每帧（ceil 与 KPU 队列 stall）。
- 每个 work/指令类别字段必须被 N 整除，否则报告构造失败（CLI 记录错误、
  不写文件）。
- Realizer 无推进时钟，报告仍只在手动 boot 路径产出。

## 测试

```bash
./run.sh test k230-ai --full        # 功能 N=1 金标不变
./run.sh test k230-ai --kpu-model performance --ai2d-model performance \
  --no-compare --frames 3 --ai2d-jobs 15 \
  --reference-summary .../k230-kpu-functional.txt \
  --ai2d-reference-summary .../k230-ai2d-functional.txt \
  --pipeline-perf-report-dir .../pipeline --pipeline-perf-label pipeline-full
python3 scripts/tests/k230-pipeline-perf-check.py \
  --ai2d-report .../perf/k230-ai2d-perf.json --kpu-report .../perf/k230-perf.json \
  --expect-frames 3 --expect-ai2d-jobs 45 --expect-kpu-jobs 93 \
  --expect-ai2d-jobs-per-frame 15 --expect-kpu-jobs-per-frame 31 \
  .../pipeline/k230-pipeline-perf.json
./run.sh test k230-perf-bench --instance canmv-k230 --no-build --repeat 2 --frames 3
./run.sh test k230-k4
```

## 相关

- [[k230-pipeline-perf]] — K7 单帧报告（schema 1 → 2 的基线）
- [[k230-ai2d-perf]] — AI2D 性能设备
- [[k230-perf]] — KPU 性能设备
- [[k230-k4-closeout]] — K8 门禁记录
- [[k230-modeling-plan]] — K8 进展
