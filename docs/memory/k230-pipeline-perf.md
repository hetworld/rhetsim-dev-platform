---
name: k230-pipeline-perf
description: "K230 端到端 AI2D→KPU 流水线性能报告（K7，schema 1）：合成两个纯性能设备的阶段分解、顺序总延迟与整数 milli-FPS，独立 checker 交叉校验两份阶段报告，K4 门禁步骤与 k230-perf-bench 基准；K8 已升级为 schema 2 多帧稳态报告"
metadata:
  node_type: memory
  type: project
---

# K230 端到端流水线性能报告（K7）

> **K8 更新**：报告已升级为 **schema 2**（多帧聚合行、每帧行与
> `steady_state` 上下界）。本文记录 K7 的 schema 1 单帧语义与数值；
> 当前结构与用法见 [[k230-pipeline-steady-state]]。schema 2 中
> `pipeline` 行仍是本文的单帧顺序延迟，N=1 的聚合行等于本文数值。

## 结论

K5 的 KPU 与 K6 的 AI2D 各自有纯性能设备和独立 L1 报告。K7 在 CLI 侧
把两个设备快照合成一个**确定性流水线报告** `k230-pipeline-perf.{json,md}`
（`report = "rhetsim-k230-pipeline-perf"`，schema 1）：

- 官方 AI 负载是单次推理的固定顺序：AI2D（15 个瓦片）→ KPU（31 个
  作业）；总延迟 = 两个阶段建模时长之和，`fps_milli =
  floor(1e12 / max(duration_ns,1))`（沿用 `KpuTiming::calibrate` 的整数
  约定）。
- 只在**两个性能模型同时启用**时产出；任一功能模型 → CLI 记录错误且
  不写文件。
- 报告复用 `KpuTiming`/`Ai2dTiming` 的 `for_fidelity`/`with_config`/
  `account`，与两份阶段报告逐字段一致；checker 既重算又从阶段报告
  交叉校验。

实测（2026-12-06，pinned kmodel，两个性能模型）：

| level | AI2D ns | KPU ns | 流水线 ns | fps_milli | FPS |
|---|---:|---:|---:|---:|---:|
| balanced | 214350 | 5652388 | **5866738** | 170452 | 170.452 |
| accurate | 322350 | 6463336 | **6785686** | 147369 | 147.369 |

阶段作业数：AI2D 15、KPU 31；`failed_jobs=0`、`pending=false`。
首份报告 digest `fnv1a64:0d586602bb607b32`。

## 报告结构

```json
{
  "report": "rhetsim-k230-pipeline-perf",
  "schema": 1,
  "label": "pipeline-full",
  "workload": "pipeline-full",
  "levels": ["fast", "balanced", "accurate"],
  "stage_order": ["ai2d", "kpu"],
  "models": {
    "ai2d": {"fast": null, "balanced": {参数}, "accurate": {参数}},
    "kpu":  {"fast": null, "balanced": {参数}, "accurate": {参数}}
  },
  "stages": {
    "ai2d": {"jobs": 15, "failed_jobs": 0,
             "timing": {"fast": null, "balanced": {完整 breakdown},
                        "accurate": {完整 breakdown}}},
    "kpu":  {"jobs": 31, "failed_jobs": 0, ...}
  },
  "pipeline": {
    "fast": null,
    "balanced": {"ai2d_ns": 214350, "kpu_ns": 5652388,
                 "duration_ns": 5866738, "fps_milli": 170452},
    "accurate": {"ai2d_ns": 322350, "kpu_ns": 6463336,
                 "duration_ns": 6785686, "fps_milli": 147369}
  },
  "verification": {
    "source": "performance",
    "stages": {"ai2d": {"jobs": 15, "failed_jobs": 0, "pending": false},
               "kpu":  {"jobs": 31, "failed_jobs": 0, "pending": false}}
  },
  "assumptions": ["...", "..."],
  "digest": "fnv1a64:..."
}
```

- `stages.*.timing[level]` 与 `k230-perf.json`（KPU schema 2）和
  `k230-ai2d-perf.json`（AI2D schema 1）的同 level 行逐字段相等；
  `models.*` 与阶段报告的 `models` 相等。
- `pipeline` 只含 ns 与 milli-FPS；`fast` 为 null（无功能计时）。

## Checker

`scripts/tests/k230-pipeline-perf-check.py`：

```bash
k230-pipeline-perf-check.py [--ai2d-report PATH] [--kpu-report PATH]
  [--expect-ai2d-jobs N] [--expect-kpu-jobs N] <pipeline.json>...
```

- digest/名称/schema/label/workload/levels/`stage_order`；
  `fast` 三处为 null。
- 参数为正（KPU `queue_depth` 允许 0）、balanced overlap / accurate
  串行。
- 阶段 jobs>0、failed_jobs=0、verification jobs 一致、pending 为
  false。
- 从参数+计数**精确重算** AI2D（px/sram/compute/transfer/memory/
  core/overhead/stall/duration）与 KPU（ops/issue/sram/compute/
  transfer/memory/core/overhead/stall/duration）的每个字段。
- 流水线行：阶段 ns 等于 stage breakdown 的 duration；
  `duration = ai2d + kpu`；`fps_milli = 1e12 // duration`；
  accurate ≥ balanced。
- 传入阶段报告时：校验其 digest/名称/schema/source；阶段
  `timing[level]` 与 `models.*` 必须与阶段报告逐字段相等；jobs 与
  报告的 verification/metrics 一致。

## 脚本与门禁

- `k230-ai.sh` 新增 `--pipeline-perf-report-dir` /
  `--pipeline-perf-label`（env `K230_AI_PIPELINE_PERF_DIR/_LABEL`）；
  仅当 `KPU_MODEL=performance` 且 `AI2D_MODEL=performance` 时传 CLI
  flag，默认目录 `logs/k230-ai/pipeline[-rN]`；解析
  `k230-pipeline:` 日志行核对阶段 jobs，并把 pipeline JSON 追加进
  `report_blob`，自动纳入 repeat 确定性。
- K4：`k230_ai_perf` 产出 pipeline 报告；新步骤
  `k230_pipeline_perf` 用 `--ai2d-report`/`--kpu-report`/
  `--expect-ai2d-jobs 15 --expect-kpu-jobs 31` 校验；exit criteria
  `pipeline_performance_model`。
- `./run.sh test k230-perf-bench`（`scripts/tests/k230-perf-bench.sh`）：
  默认 `--repeat 2`，复用/刷新功能参考，跑一次双性能 AI；逐 repeat
  `cmp` pipeline JSON，跑三个 checker，打印 balanced/accurate 表并写
  `logs/k230-perf-bench/k230-perf-bench.{json,md}`（运行记录，非
  digest 报告）。基准不进 K4（会成倍增加双性能 boot 时间）。实测
  repeat 2：两次 pipeline JSON 逐字节一致（digest
  `fnv1a64:0d586602bb607b32`），三次 checker 通过，表格与上表一致。

## 限制

- 本文的 schema 1 只描述**单次推理的顺序延迟**，不是跨帧稳态流水吞吐；
  K8 的 schema 2 增加每帧行与稳态上下界（重叠上界 balanced 5,652,388 ns/
  176.916 FPS、accurate 6,463,336 ns/154.718 FPS），见
  [[k230-pipeline-steady-state]]。
- 只建模分析式时间，不是墙钟；`fast` 没有计时。
- 只在手动 boot 路径产出（Realizer 无推进时钟）。
- 阶段汇总要求两个阶段都已完成（`pending=false`）；未完成的阶段不能
  求和。
- 报告依赖阶段报告的 schema（KPU 2、AI2D 1）；阶段报告改版时同步
  更新 checker。

## 测试

```bash
./run.sh test k230-ai --kpu-model performance --ai2d-model performance \
  --no-compare --reference-summary .../k230-kpu-functional.txt \
  --ai2d-reference-summary .../k230-ai2d-functional.txt --ai2d-jobs 15 \
  --pipeline-perf-report-dir .../pipeline --pipeline-perf-label pipeline-full
python3 scripts/tests/k230-pipeline-perf-check.py \
  --ai2d-report .../perf/k230-ai2d-perf.json \
  --kpu-report .../perf/k230-perf.json \
  --expect-ai2d-jobs 15 --expect-kpu-jobs 31 \
  .../pipeline/k230-pipeline-perf.json
./run.sh test k230-perf-bench --instance canmv-k230 --no-build --repeat 2
./run.sh test k230-k4
```

## 相关

- [[k230-perf]] — KPU 性能设备与报告
- [[k230-ai2d-perf]] — AI2D 性能设备与报告
- [[k230-k4-closeout]] — K7 门禁步骤与记录
- [[k230-modeling-plan]] — K7 进展
