---
name: docs-status-single-source
description: docs/status.json is the single source of repository status; scripts/status.py renders README/roadmap/current-plan blocks and enforces a pin-review latch
metadata:
  type: project
---

# 文档状态单一事实源（2026-12-07）

`docs/status.json` 是仓库状态的唯一手写来源。`scripts/status.py` 把它渲染
到三个带标记的块：`README.md`、`docs/roadmap.md`、
`docs/memory/current-plan.md`。机器可读字段：`release.tag`、
`platform.headline/summary/focus`、`phases[]`、`pinned{}`、`updated`。

命令（`run.sh`）：

- `./run.sh status render` — 重新生成三个块。
- `./run.sh status check` — 块过期则失败并打印 diff；`pinned` 快照与
  `env/versions.toml` 不一致也失败（pin-review latch）。
- `./run.sh status accept-pins` — 审阅状态后记录当前 pin 并把 `updated`
  设为当天，然后自动渲染。

`status check` 已接入 `scripts/tests/smoke.sh`（CI `build.yml` 每个
push/PR 都跑）和收口门禁（`scripts/tests/p1-closeout.sh`、
`scripts/tests/a2-closeout.sh`、`scripts/tests/a3-closeout.sh`、
`scripts/tests/a4-closeout.sh`），因此 README/roadmap/记忆三方不会再静默分叉。

**Why:** 2026-12-07 的模拟器评审发现三处状态源开始漂移：
rhetsim 的 `docs/05-roadmap.md` 停在 2026-12-01、README 声称组件自注册
但实现不是、dev-platform 的 current-plan 也另记一份 "Last synced"。
手工维护多份状态在高速迭代下必然过期；pin 变化是最容易触发漂移的动作。

**How to apply:** 只编辑 `docs/status.json`，不要手改三个生成块；改完跑
`./run.sh status render`。升级任何组件 pin 后，先复核 README/roadmap 的
状态描述，再跑 `./run.sh status accept-pins`；不要绕过 latch 直接改
`pinned`。新增组件时 `pinned` 缺项会让 check 失败，按提示补审。

相关：[[simulator-review]]、[[current-plan]]、[[dev-platform-layout]]。
