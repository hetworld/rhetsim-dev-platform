---
name: k230-k4-closeout
description: "K4 收口门禁：./run.sh test k230-k4 串起 verify-lock/fmt/clippy/RVV 单测、canmv-k230 五个平台测试，并在 official-rt/AI 负载上校验冻结的 RVV census 基线，产出 JSON/Markdown 报告"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-07T01:10:00+08:00
---

# K4 收口门禁（2026-12-06）

`./run.sh test k230-k4`（`scripts/tests/k230-k4.sh`）把 K4.0–K4.4 的验收
固化为一个可重复门禁。任何一步失败或 census 与基线不一致都会让门禁非零
退出，报告标记 `result: failed`。

## 步骤

| 步骤 | 内容 |
|---|---|
| `verify_lock` | `./run.sh verify-lock`（4 个组件） |
| `fmt` | 实例源树的 `cargo fmt --all -- --check` |
| `clippy` | `-p rhetsim-cpu-riscv -p rhetsim-tcg -p rhetsim-misc-k230 -p rhetsim-io-mailbox -p rhetsim-io-k230-media -p rhetsim-accel-kpu -p rhetsim-perf-kpu -p rhetsim-accel-ai2d -p rhetsim-perf-ai2d --all-targets --no-deps -D warnings`（避开 workspace 旧 lint） |
| `unit_tests` | `cargo test` 同上九个 crate（CPU 176 + TCG 60 + misc 13 + mailbox 7 + media 17 + 功能 KPU + 性能 KPU + 功能 AI2D + 性能 AI2D） |
| `build` | `./run.sh build canmv-k230` |
| `k230` | K1 双核引导 |
| `k230_rtos` | K2b 自建 RT-Smart 双核 |
| `k230_official_rt` | K2c 官方 RT-Smart + demo（同时采集 census） |
| `k230_ai` | K3.2/K3.3 AI2D + KPU 推理 golden（同时采集 census，写功能参考 summary） |
| `k230_ai_perf` | 性能 KPU + 性能 AI2D 跑 3 帧 AI harness（`--kpu-model performance --ai2d-model performance --frames 3 --no-compare`），同时比对两份功能参考（按 3 倍缩放的 jobs/steps 与 AI2D 九项 work），并产出 `pipeline-full` 端到端报告 |
| `k230_perf` | `scripts/tests/k230-perf-check.py` 校验性能 AI 报告（KPU schema 2、`source=performance`、计时/标定） |
| `k230_ai2d_perf` | `scripts/tests/k230-ai2d-perf-check.py --expect-jobs 45` 校验 AI2D 报告（schema 1、work 恒等式、计时分解） |
| `k230_pipeline_perf` | `scripts/tests/k230-pipeline-perf-check.py` 校验 schema 2 流水线报告（frames=3、聚合 45/93、每帧 15/31、阶段重算 + 与两份阶段报告交叉、稳态上下界） |
| `k230_media` | K4.3 sensor → ISP/VICAP → VSE → model 链路（功能模型） |
| `k230_perf_device` | 功能 media 参考 + 性能 probe（KPU + AI2D 异常路径）/media 跨模型校对 |

平台测试都以 `--no-build` 运行；构建只在 `build` 步骤做一次。默认
`--step-timeout 1800`，可用 `K230_K4_STEP_TIMEOUT` 覆盖。

## Census 基线（门禁常量）

| 负载 | HIT | TRAP | SHA-256 |
|---|---:|---:|---|
| `k230-ai` | 21 | 0 | `04aec37ce0ea9c0febb6c5f493952c6f7bcc69adb5b0f92d3ceb2911ff81ae38` |
| `k230-official-rt` | 17 | 0 | `989392f3c0915d28535cb031b7abae8aa229d4f463a2be17314f18d06d135a70` |

census 文件在同一个 boot 中通过 `RHETSIM_RVV_CENSUS=<report_dir>/census-*.txt`
采集，不额外重跑负载。基线漂移（编码类别、行序或 hash 变化）视为失败。
official-rt 用预置 SSH 主机密钥的派生镜像
（`scripts/k230-sd-ssh-keys.sh`）采集，与 12e9 快速路径一致；AI 用原
镜像，因此仍覆盖真实 keygen 路径。

## 报告

`<instance>/logs/k230-k4/k230-k4.{json,md}`：

- JSON：commit、逐步状态/耗时、census 实际值与期望值、K4 exit criteria、
  FNV-1a64 digest（覆盖除 digest 外的全部字段）。
- Markdown：验证矩阵、census 对照表、K4 出口映射。
- 每一步的完整输出在 `logs/k230-k4/<step>.log`。

## 环境与实现细节

- **必须导出 `PKG_CONFIG_PATH`**（本机为 `/tmp/libslirp-prefix/lib`）：
  `build-simulator.sh` 在查缓存之前就探测 `pkg-config --exists slirp`，
  所以缓存命中也要该变量。`/tmp` 被清理后按 [[x86-kvm-dpu-host-prereqs]]
  重建 prefix；门禁在构建前会提前检查并给出明确错误。
- **cargo target 独立**：默认 `$SHARED_DIR/cargo-target-k230-k4`，避免
  跨 worktree 复用 `workspace/shared/cargo-target` 里的旧测试二进制；
  可用 `RHETSIM_K4_CARGO_TARGET` 覆盖。
- 首次全量运行暴露并修复了两个门禁自身的问题：census 期望值从 argv
  传入时是字符串，需转 int 再比较；libslirp 缺失时 build 步骤 0 秒失败，
  现在提前报错。
- `--no-build` 跳过构建步骤，但要求已有 `bin/rhetsim-cli`。

## 首次通过记录

- 代码：rhetsim `c367e86`，platform `b6c8607` 基础上运行。
- 结果：`passed`，digest `fnv1a64:1ff05306945dabc2`，总耗时约 13 分钟
  （official-rt 357s、rtos 153s、ai 153s、media 107s，其余 <3s）。
- 说明：报告里的 platform commit 是门禁运行时的树；门禁脚本本身的提交
  在报告生成之后。
- **K4.4 尾项后复跑（2026-12-06）**：rhetsim `e7f0659`、platform
  `5d5b247`；`result: passed`，digest `fnv1a64:bc1d2e379e87d359`，
  CPU 单测 174 + TCG 60，两路 census SHA 与基线一致（AI 21/0、
  official 17/0）。
- **用户态 ISA 修复后复跑（2026-12-06）**：rhetsim `fb7375b`、platform
  `63d3bfd`（报告树；本记录与脚本改动在报告之后提交）；`result:
  passed`，digest `fnv1a64:84caf80b64b9aa29`，CPU 单测 176 + TCG 60。
  official-rt/rtos/media 改用预置 SSH 主机密钥的派生镜像，回到 12e9
  快速路径；official-rt 的登录、IPCM 握手、demo 与 SIGILL 检查全部
  通过。media 的 `kd_mpi_vicap_dump_frame failed` 是合成帧环耗尽后的
  capture-loop 收尾，不再视为故障（summary 仍为 frames=3、
  kpu_jobs=31、first_sum=0x568bcdc5）。两路 census 与基线一致
  （AI 21/0、official 17/0）。耗时：official-rt 365s、ai 256s、
  rtos 157s、media 127s。
- **电源/时钟建模后复跑（2026-12-06）**：rhetsim `159fa54`、platform
  `1250791`（报告树；本记录与脚本改动在报告之后提交）；`result:
  passed`，digest `fnv1a64:dc81a51121060cee`，CPU 176 + TCG 60 +
  misc 9 + mailbox 7。official-rt/AI 新增电源/时钟负检查
  （`[K230_POWER]:Error`、`[ERROR K230_CLK]`），Linux 日志清零且
  DSI/DRM 正常绑定；两路 census 与基线一致（AI 21/0、official
  17/0）。耗时：official-rt 358s、ai 254s、rtos 154s、media 119s。
- **PLL 分频值后复跑（2026-12-06）**：rhetsim `d18cf4c`、platform
  `4e7a841`（报告树；本记录与 pin 在报告之后提交）；`result:
  passed`，digest `fnv1a64:4762f255bad1b7f3`，CPU 176 + TCG 60 +
  misc 10 + mailbox 7。四个 PLL 分频启动值使 Linux/RT 时钟速率与
  TRM 一致；gate 位保持复位（置位会扰动自建 RT-Smart、复现
  `Bad page map`，因果实验见 [[k230-power]]）。两路 census 与基线
  一致（AI 21/0、official 17/0）。耗时：official-rt 355s、ai 262s、
  rtos 156s、media 118s。
- **寄存器图完整性后复跑（2026-12-06）**：rhetsim `dd3ce7b`、platform
  `90de5eb`（报告树；本记录与 pin 在报告之后提交）；`result: passed`，
  digest `fnv1a64:cc0d339c1b738442`，CPU 176 + TCG 60 + misc 13 +
  mailbox 7。VO/PDMA/WDT/tsensor/timer/PUF/RSA/NOC/ADC/USB 由
  `rhetsim-misc-k230-regs` 映射，TRNG 补上启动路径映射；
  `--trace mmio` 未映射访问 0 行（修复前 8814 行、9 个页）。两路
  census 与基线一致（AI 21/0、official 17/0）。耗时：official-rt
  376s、ai 263s、rtos 159s、media 125s。
- **媒体停机确定性后复跑（2026-12-06）**：rhetsim `94dd16e`、platform
  `ec4f361`（报告树；本记录、脚本与 pin 在报告之后提交）；`result:
  passed`，digest `fnv1a64:475e786f9682ae9e`，CPU 176 + TCG 60 +
  misc 13 + mailbox 7 + media 17。媒体停机改为 pinned kmodel 的 KPU
  作业总数（`--k230-media-jobs 31`），在 Linux exec init 之前确定性
  停住 capture loop；`kd_mpi_vicap_dump_frame failed` 重新作为致命
  失败串，媒体步降到 43s（约 1.97e9 步）。两路 census 与基线一致
  （AI 21/0、official 17/0）。耗时：official-rt 369s、ai 259s、
  rtos 154s、media 43s。
- **K5 性能设备后复跑（2026-12-06）**：rhetsim `f827ede`、platform
  `db1b439`（报告树；本记录与文档在报告之后提交）；`result: passed`，
  digest `fnv1a64:88d99319214c655f`，13/13 步全过，单测 CPU 176 +
  TCG 60 + misc 13 + mailbox 7 + media 17 + 功能 KPU 34 +
  性能 KPU 28。新增三步：
  - `k230_ai_perf`（285s）：性能 KPU 跑 AI harness，与功能参考
    cross-model `jobs=31 kpu_steps=43547`；
  - `k230_perf`（0s）：报告 checker `source=performance`、
    jobs=31、instructions=43547、balanced=5,652,388 ns、
    accurate=6,463,336 ns；
  - `k230_perf_device`（328s）：功能参考 + 性能 probe/media
    跨模型，jobs=31/kpu_steps=43547、failed_jobs=0。
  media 46s，summary 仍为 frames=3、kpu_jobs=31、
  first_sum=0x568bcdc5；两路 census 与基线一致（AI 21/0、
  official 17/0）。耗时：official-rt 393s、ai 270s、ai_perf 285s、
  perf_device 328s、rtos 167s、media 46s。详见 [[k230-perf]]。
- **K6 AI2D 性能设备后复跑（2026-12-06）**：rhetsim `3064a68`、platform
  `6975198`（报告树；本记录、脚本修复与文档在报告之后提交）；
  `result: passed`，digest `fnv1a64:b75f691af987e5f9`，14/14 步全过，
  单测 CPU 176 + TCG 60 + misc 13 + mailbox 7 + media 17 + 功能 KPU
  34 + 性能 KPU 28 + 功能 AI2D 13 + 性能 AI2D 19。
  - `k230_ai_perf`（294s）：两个性能模型跑 AI；AI2D 九项 work 与功能
    参考完全一致（jobs=15、output_pixels=172800、pad=134400、
    taps=691200、src=1371600、dst=307200、reads=5400、writes=4800），
    KPU 仍 jobs=31/kpu_steps=43547。
  - `k230_ai2d_perf`（0s）：AI2D checker `jobs=15 pixels=307200
    balanced=214350ns accurate=322350ns`。
  - `k230_perf_device`（318s）：probe 同时验证 KPU 空程序与 AI2D 空
    窗口异常 IRQ（RT 日志 `AI2D: poll=1 intr_num=2`），media 跨模型
    jobs=31/kpu_steps=43547。
  - media 46s，summary 仍为 frames=3、kpu_jobs=31、
    first_sum=0x568bcdc5；两路 census 与基线一致（AI 21/0、
    official 17/0）。耗时：official-rt 391s、ai 275s、ai_perf 294s、
    perf_device 318s、rtos 170s、media 46s。详见 [[k230-ai2d-perf]]。
- **K7 端到端流水线性能后复跑（2026-12-06）**：rhetsim `824e5bb`、platform
  `ea7bd8f`（报告树；本记录、bench 结果与文档在报告之后提交）；
  `result: passed`，digest `fnv1a64:30186f571d7f05c9`，15/15 步全过。
  - `k230_ai_perf`（280s）：更新后的脚本产出 `pipeline-full` 报告；
    AI2D 15 瓦片、KPU 31/43547 的跨模型校验不变。
  - `k230_pipeline_perf`（0s）：流水线 checker 通过
    （ai2d_jobs=15、kpu_jobs=31、balanced=5,866,738 ns/170,452 mFPS、
    accurate=6,785,686 ns/147,369 mFPS），阶段行与两份阶段报告逐字段
    一致。
  - `k230_perf`/`k230_ai2d_perf`（0s）阶段 checker 仍通过；media 46s、
    perf_device 322s；两路 census 与基线一致（AI 21/0、official 17/0）。
  - `k230-perf-bench --repeat 2`：两次 pipeline JSON 逐字节一致，三次
    checker 通过；表格 balanced 5,866,738 ns/170.452 FPS、accurate
    6,785,686 ns/147.369 FPS；digest `fnv1a64:0d586602bb607b32`。
  - 耗时：official-rt 397s、ai 278s、ai_perf 280s、perf_device 322s、
    rtos 167s、media 46s。详见 [[k230-pipeline-perf]]。
- **K8 多帧稳态流水线后复跑（2026-12-06）**：rhetsim `34ed7ad`、platform
  `180ce38`（报告树；本记录与文档在报告之后提交）；`result: passed`，
  digest `fnv1a64:c26279d4137ca3ef`，15/15 步全过。
  - `k230_ai_perf`（29s）：3 帧双性能；`--k230-ai-stop-at-done` 在
    AI_DONE + Linux init + 设备静默后停机，boot 从 12e9 步降到 2.33e9。
    跨模型 jobs=93、kpu_steps=130641，AI2D 45 jobs 与九项 work 均为功能
    参考的 3 倍；pipeline 行 frames=3。
  - `k230_ai2d_perf`（0s）：`--expect-jobs 45` 通过。
  - `k230_pipeline_perf`（0s）：schema 2、frames=3、聚合 45/93、每帧
    15/31；每帧 balanced 5,866,738 ns/170,452 mFPS、accurate 6,785,686
    ns/147,369 mFPS；稳态重叠上界 balanced 5,652,388 ns/176,916 mFPS、
    accurate 6,463,336 ns/154,718 mFPS，bound=kpu。
  - census：official-rt 17/0 与基线一致；AI 21/0，冻结 SHA 更新为
    `04aec37c…`（v3 harness 只平移首次执行 PC，21 个编码类别/raw 与
    v2 缓存重放完全相同，见 [[k230-rvv]]）。
  - `k230-perf-bench --repeat 2 --frames 3`：两次 pipeline JSON 逐字节
    一致，三个 checker 通过；聚合阶段 AI2D 643,050/967,050 ns、KPU
    16,960,063/19,392,906 ns（含 2,900 ns 队列 stall）。
  - 耗时：official-rt 408s、ai 281s、ai_perf 29s、perf_device 327s、
    rtos 167s、media 45s。详见 [[k230-pipeline-steady-state]]。
- **CLI 阶段 2 后复跑（2026-12-07）**：rhetsim `ba31144`、platform
  `7570c6b`（报告树；本记录在报告之后提交）；`result: passed`，15/15
  步全过，digest `fnv1a64:d942a75a2055b5c6`。两路 census 与基线完全
  一致（AI 21/0 `04aec37c…`、official 17/0 `989392f3…`）。耗时：
  official-rt 375s、ai 265s、rtos 157s、media 43s、perf_device 321s。
  结论：finisher 重定位与 `ParsedArgs` 解析重构没有引入 RVV/media/AI
  漂移。

相关：[[k230-rvv]]、[[k230-media]]、[[k230-official-rt]]、
[[x86-kvm-dpu-host-prereqs]]。
