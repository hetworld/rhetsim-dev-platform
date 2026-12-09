---
name: a2-closeout
description: A2 收口（2026-12-09）：Domain/ExecutionScope/Boundary v1 验收通过，a2-closeout 门禁、digest 与四项遗留的后续归属
metadata:
  type: project
---

# A2 收口：Domain / ExecutionScope / Boundary v1（2026-12-09）

**决策：** A2 按 **Done（v1 验收）** 收口。五条验收标准全部通过
`./run.sh test a2-closeout` 取证；交付清单中四项未实现的内容显式转后续，
不阻塞 A3。A1 同时标记完成，A3（CK/Component API + conformance）为下一步。

## 门禁与证据

```bash
./run.sh test a2-closeout
```

- 报告：`workspace/instances/riscv-virt/logs/a2-closeout/a2-closeout.{json,md}`。
- 本轮（2026-12-09）：`result=passed`，
  digest `fnv1a64:c6a8de0dad7479a1`，
  rhetsim `645497d63fd9092ca35d40dc71f60ec2225fac57`，
  platform `06275f5850e71c2a584ad527c80ae182dcdcaf0b`（tree clean）。
- 环境：`PKG_CONFIG_PATH`（libslirp）和 `dtc` 必须在环境里；
  DC-1 需要 `/dev/kvm`、AlmaLinux 镜像与 OVMF。缺 DC-1 前置或
  `--skip-dc1`/`--no-build` 只能得到 `partial`，需要 `--allow-partial` 才以 0 退出。
- 源固定为 `workspace/instances/riscv-virt/src/rhetsim`（可用 `RHETSIM_SRC`
  覆盖），门禁先校验 source HEAD == pin 且 worktree clean，再用
  `RHETSIM_SRC` 构建三个实例；`CARGO_TARGET_DIR` 默认用该 worktree 的
  `target/`，避免共享 target 的陈旧测试二进制。

## 验收矩阵

| 验收 | 证据步骤 | 结果 |
|---|---|---|
| DC-1/EM-1 用契约表达并启动 | `dc1_boot`、`em1` | passed |
| 双域 mailbox：双向 IRQ、共享状态、reset 无残留 | `boundary_guest`、`active_child`、`active_child_irq`、`power_control` + Rust reset 测试 | passed |
| PowerControl：off/on、越权 Denied、always-on 不可断电 | `power_control` | passed |
| 域隔离：无跨域直接句柄、checker 拒绝越界 | `workspace_tests`、`evidence` | passed |
| 现有平台兼容启动 | `k230_flat`、`boot`、`boot_matrix` | passed |

新增的 Rust 测试（rhetsim `645497d`）：

- `crates/rhetsim-component/src/boundary.rs`：
  `reset_lowers_pending_irqs_on_both_sides`。
- `crates/rhetsim-manifest/tests/boundary_runtime.rs`：
  `reset_with_pending_irqs_on_both_sides_clears_state`。
- `crates/rhetsim-manifest/tests/domains.rs`：
  `scoped_registries_reject_other_domains_units`、
  `checker_rejects_out_of_bounds_access_through_a_domain_bus`。

## 分支与 pin

- rhetsim：`dev` = `blocks-dev` = `a2-closeout` = `645497d`；
  `a2-closeout` 由 `dev`（原 `377f697`）快进 `blocks-dev` 后创建，
  只新增测试。
- 平台 `main`：`e4cc7fb`（a2-closeout 门禁）、`8de5a9f`（pin + 状态）、
  `06275f5`（dtc 预检）；随后是本收口文档提交。
- `env/versions.toml` 的 rhetsim ref 已由 `./run.sh pin` 更新到 `645497d`。
- **未推送**：该 pin 目前只在本地可复现；推送是用户后续的独立决定。

## 转后续的交付项

| 交付项 | 归属 | 说明 |
|---|---|---|
| 产品实例生命周期 `run/stop/shutdown`、monitor、shutdown 证据落盘 | 产品面（platform-model v1）/ A6 | dev-platform 的 `run/lock` 是构建实例锁，不是产品 lifecycle |
| PcieFunction 数据面/FLR | A5 | 当前是声明式 boundary，config/BAR/MSI-X/DMA/FLR 仍在 adapter 设备内 |
| DmaPort | A5 | capability 预留，无数据面 |
| 真实 Composite/Container 展开 | A3/A5 | passive/active child、reserved domain 已实现，真实 Composite 未实现 |

其他 A2 v1 语义边界：EM-1 little/big 运行时折叠为 Passive；IPCM 是声明式
Channel（sync+power_control）；big 域 RunGate 未接；DeclarativeBoundary 的
`reset()` 回到 `Created`（Channel 保持 `Armed`）。详见
[[dc-1-x86-dpu]]、[[em-1-k230-domains]]、[[manifest-authoring-model]]
的限制章节。

## 文档同步

- `docs/architecture-work-plan.md`：A0–A2 完成、A3 下一步、A2 逐项交付状态与
  本证据。
- `docs/status.json` / `README.md` / `docs/roadmap.md` / `docs/memory/current-plan.md`：
  架构焦点；`phases[]` 增加 A0–A7（A0–A2 Done、A3 Planned）。
- `docs/domain-execution-boundary-contract.md` §11、
  `docs/platform-model.md` 头部：非规范性实现状态说明。
- `docs/heterogeneous-soc-coverage.md`：EM-1/DC-1 声明式/折叠语义的矩阵注记。

相关：[[architecture-work-plan]]、[[current-plan]]、[[dc-1-x86-dpu]]、
[[em-1-k230-domains]]、[[manifest-authoring-model]]。
