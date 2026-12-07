---
name: component-kit-naming
description: 组件开发套件的命名决策：正式名 RhetSim Component Kit（RCK），日常 CK，接口 Component API；不用 Component SDK / CPK
metadata:
  type: project
---

# 组件开发套件命名（2026-12-07 决策）

**正式名：** RhetSim Component Kit（**RCK**）
**日常简称：** Component Kit / **CK**
**对外接口：** **Component API**
**Rust crate：** `rhetsim-component`（façade）、`rhetsim-component-macros`、
`rhetsim-component-test`
**发布资产：** `rhetsim-component-kit-<version>`（不要用 `rck-<version>`）

**禁用：**

- **Component SDK** —— `SDK` 已被软件/场景侧占用（`env/sdk.toml`、
  `docs/sdk-spec.md`、`./run.sh test sdk-release`、`rhetsim-sdk-env-*`、
  `rhetsim-software-dev-platform` 的 scenario SDK）。第二个 SDK 会迫使所有
  文档加限定词（"软件 SDK / 组件 SDK"），命名不合格。
- **CPK** —— `Component Kit` 的自然缩写是 `CK`，`P` 没有来源；且 `CPK`
  与制造业/芯片语境的 `Cpk`（过程能力指数）以及医学术语撞车，搜索唯一性差。
- **RCK API** —— 缩写叠加；API 就叫 Component API。

**Why:** 两个受众必须用两个名字：写 guest 软件/场景的人用 SDK，写硬件模型/
组件的人用 Component Kit。`R` 只挂在产品名上，解决检索唯一性和归属；
`rhetsim-` crate 前缀已经解决代码命名空间，不需要让 API 再叫 RCK。
保留 `R` 的代价是耦合 RhetSim 品牌，所以只用于产品名，不用于接口名。

**How to apply:** 文档首次出现写 "RhetSim Component Kit (RCK)"，之后用
"Component Kit" 或 "CK"；代码/API 一律用 `rhetsim-component` 与
"Component API"；发布资产用全名。不要在任何新文档、crate 或 release 里
引入 "Component SDK" 或 "CPK"。若未来这套接口要跨模拟器复用，再评估
去掉 `R`。

相关：[[sdk-release-chain]]、[[dev-platform-architecture]]、
[[simulator-review]]、[[dev-platform-layout]]。
