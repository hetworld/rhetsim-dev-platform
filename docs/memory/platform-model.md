---
name: platform-model
description: 2026-12-08 平台模型：两类用户（软件/组件开发者）、IP 库→场景→实例、QEMU 式单实例 + 双通道 monitor、run/stop/shutdown
metadata:
  type: project
---

# 平台模型（2026-12-08 定稿 v1 方向）

- **两类用户**：软件用户（场景、`run/stop/shutdown`、控制台、证据）与
  组件开发者（Component Kit、conformance、IP 安装、开发者 monitor）。
  硬规则：软件用户默认路径不出现 plugin/ABI/registry/domain/boundary。
- **对象模型**：IP 库 → 场景（模板）→ 实例（运行）。三个动作分开：
  install（持久入库）、load（注册为"可被选择"）、add（实例化并改拓扑）。
- **控制面**：QEMU 式单实例，不做 daemon；一条命令启动，
  `--monitor stdio`（用户）+ `--dev-monitor unix:...`（开发者，opt-in）；
  guest console 走 tmux / `Ctrl-a c`；两个 monitor 是同一命令引擎的两个
  前端，命令带 `audience = user | dev` 标签。
- **生命周期**：`run` = 创建/启动/恢复，`stop` = 冻结并保留状态，
  `shutdown` = 优雅关闭 + 落证据 + 销毁；实例有运行锁，命令幂等。
- **确定性**：install/load/add/del 写时间线 canonical event；场景锁定
  IP 版本；未通过 conformance 的 IP 不能进入实例。
- **v1 非目标**：daemon/多实例管理器、GUI/Web 优先、软件用户路径上的
  动态拓扑、CPU 核热插拔、场景市场。
- **评估结论**：方向合理（Linux 驱动/SystemC+IP-XACT/Renode/QEMU 均有
  先例）；人性化靠两个试金石——软件用户读 README 10 分钟跑起 demo、
  组件开发者读 Component API 一天写出 UART IP 过 conformance；用户可见
  词汇 ≤5（场景/实例/组件 IP/monitor/证据）。
- **分期**：v1 = 静态插件 + 场景/实例 + run/stop/shutdown + 用户 monitor
  + 证据；v2 = IP 包 + 本地 install/load、开发者 monitor、槽位级 add、
  时间线、HTML 证据；v3 = 动态 C ABI、分发/注册表、多实例、Web、agent API。
- **最大风险**：生态冷启动（先有 IP 还是先有用户），靠参考 IP + demo
  场景 + 外部作者 trial 打破。

**Why:** 防止平台变成"需要读架构文档才能起机"的模拟器；把复杂度收口到
组件开发者入口，软件用户只学一条命令。

**How to apply:** 以 `docs/platform-model.md` 为准；monitor 命令必须带
audience 标签；开发者 monitor 默认关闭；多实例管理只作为外层后加。

相关：[[ip-model]]、[[component-platform-vision]]、
[[component-kit-naming]]、[[architecture-work-plan]]。
