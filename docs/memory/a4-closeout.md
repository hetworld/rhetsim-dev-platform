---
name: a4-closeout
description: A4 收口（2026-12-10）：ModelDesc/guarantees/metrics、per-fidelity 工厂、统一 fidelity、TimingCoordinator、跨模型 metrics；a4-closeout 门禁与 digest
metadata:
  type: project
---

# A4 收口：ModelDesc / 功能-性能模型族（2026-12-10）

**决策：** A4 按 **v1 模型族** 收口。交付物全部落地：`ModelGuarantees`/
`MetricDesc`/per-fidelity factories、显式等级严格 + 预设降级、弃用
`config.model`/`timing_profile` 与 `--k230-*-model` 的 fidelity 映射、
K230 KPU/AI2D 的 `TimingModel` 与 `TimingCoordinator` 驱动、统一
`MetricsSource` 与 `cross_model` conformance。A5（横切能力）/A6（验证门禁）
是下一步。

## 门禁与证据

```bash
./run.sh test a4-closeout
```

- 报告：`workspace/instances/riscv-virt/logs/a4-closeout/a4-closeout.{json,md}`。
- 本轮（2026-12-10）：`result=passed`，
  digest `fnv1a64:8e4e865fe0f50d46`，
  rhetsim `431857d45ac9607d74a4ec2d243aa2f42a8457bb`，
  platform `14e69f2`（tree clean）。
- 步骤：status/verify-lock/source-pin、fmt/clippy、workspace tests、依赖规则、
  UART/PLIC/NPU/KPU/AI2D conformance、descriptor/model 列表、fidelity
  别名/`--fidelity-for`、boot/npu/k230/boot-matrix、K230 perf-device、
  AI functional/perf、alias smoke。
- 环境：`PKG_CONFIG_PATH`（libslirp）与 `dtc`（门禁会回退到 Linux 构建的
  dtc）；`RHETSIM_SRC` 固定到 riscv-virt worktree；conformance 报告写到
  `RHETSIM_CONFORMANCE_DIR`。开发期可用 `--source-ref` 跳过 pin 相等检查。

## 落地内容

- **Model API**：`ModelGuarantees { io_contract, preserves_invariant_metrics,
  latency_modeled, deferred_completion, deterministic }`；`ModelDesc`
  name/fidelity/guarantees/metrics；`ComponentClass.model_factories` +
  `factory_for(level)`；descriptor/`--list-units --json` 暴露声明；
  `--print-models [--json]` 列出模型族。
- **Fidelity**：`resolve_fidelity` 拆分到 `rhetsim-manifest::fidelity`；
  显式等级严格，预设取不超过请求 rank 的最高支持级别并告警；
  `normalize_legacy_fidelity` 把 `config.model`/`timing_profile` 映射到
  fidelity（仅当 fidelity 缺失）；`--fidelity-for kind=level` 按 kind 覆盖。
- **时序**：`TimingModel::take_events`；`SharedTimingModel`/`TimingBridge`/
  `TimingCoordinator`（薄封装 `SyncBus`）；KpuPerf/Ai2dPerf 实现
  `TimingModel`（ns `Clock`），boot 循环与 MTTCG 回调统一走 coordinator，
  CLI 私有 `poll_devices`/`next_device_deadline` 删除。
- **Metrics**：core `MetricsSource`/`MetricDesc`/`MetricSample`；KPU/AI2D
  功能与 perf 模型共享 metric 契约，NPU 计数常开而 MMIO 计数仍按 timing
  门控，GPGPU 计数/时长，DRAM 以 `Completion.work_units` 校验。
- **Conformance**：`cross_model` 每个 fidelity 跑同一负载、比较 invariant
  指标、校验模型 metric 定义与延迟保证；KPU/AI2D 套件、NPU GEMM、
  GPGPU 功能/时序计数。
- **报告**：K230 摘要/报告从 metrics 重建；KPU 报告 digest 保持
  `fnv1a64:30e9635a95df934d`（同一负载）。

## K230 验证

- 功能/性能切换：`--fidelity-for rhetsim-accel-kpu=loose,rhetsim-accel-ai2d=loose`
  与 `--k230-kpu-model performance` 均启动到 `RHETSIM_INIT_OK`。
- 性能交叉：KPU jobs=31 / kpu_steps=43547 与 functional 一致；
  AI2D jobs=15，output_pixels/pad_pixels/taps/bytes/DMA 计数一致；
  timed 运行 `last_duration_ns` 非零。
- `--fidelity balanced` 整机可用，UART 等功能-only 组件降级并告警。

## 提交与分支

- rhetsim：`a4-model-family`（= `dev` = `blocks-dev` = `431857d`）
  - `7152064` metrics 契约
  - `e87515c` ModelDesc guarantees/metrics
  - `2539ea7` per-fidelity factories
  - `854bf4a` K230/GPGPU model family
  - `7969bb3` listings / `--print-models`
  - `bbdeb35` fidelity 解析（预设降级）
  - `8d3746a` 弃用选择器归一化 / `--fidelity-for`
  - `e7acbbe` boot 按 fidelity 构建
  - `92e6989` K230 参考 manifest 改 fidelity
  - `1c180db` TimingModel、`1ca8ce1` TimingCoordinator + boot 驱动
  - `7b6b65f` metrics 报告、`763eac3` NPU/GPGPU/DRAM metrics
  - `19d445a` cross_model conformance、`431857d` 文档
- 平台 `main`：`302045b` a4-closeout 门禁、`c880afb` 门禁修复、
  `9ef72a9` pin + 状态、`14e69f2` 文档。
- `env/versions.toml` rhetsim ref 已由 `./run.sh pin` 更新到 `431857d`；
  `./run.sh fetch` + `verify-lock` 通过。
- **未推送**：pin 目前只在本地可复现；推送是后续独立决定。

## 限制（不阻塞 A5/A6）

- NPU/GPGPU/DRAM 仍是记账式（同步完成）；异步完成与 hold-off 留 A5。
- CycleAccurate 未声明；GPGPU 的 timed 完成不推进全局时间。
- DRAM 时序不影响 CPU/bus stall。
- 外部 crate 仍不能被 CLI 动态加载（A7）；`ip.toml` models 的动态绑定属 A7。
- 依赖规则只覆盖 allowlist 中的迁移组件。

相关：[[architecture-work-plan]]、[[current-plan]]、[[a3-closeout]]、
[[k230-perf]]、[[k230-ai2d-perf]]、[[ip-model]]、
[[domain-execution-boundary-contract]]。
