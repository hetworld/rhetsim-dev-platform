---
name: ip-model
description: 2026-12-08 组件即插件即 IP：两段式生命周期、插件 C ABI、IP 交付包、EDA 虚拟原型定位
metadata:
  type: project
---

# 组件/插件/IP 模型（2026-12-08 定稿）

决策：**组件 = 插件 = IP**。内置组件（链接期自注册）与外部插件（运行时
`dlopen`，稳定 C ABI）共用同一 `ComponentRegistry` 与 `ComponentDesc`，
内置组件无特权。生命周期是两段式：**load 只注册为"可被选择"，select
（manifest/控制面）才实例化**；unload 在有活实例时拒绝（busy）。IP 交付包
= `ip.toml` + models + regs + conformance + docs；A1 是其静态镜像，A7 是
动态加载器。

定位：RhetSim 是异构 SoC **虚拟原型平台**，形态像 EDA 虚拟原型
（SystemC/IP-XACT/VIP 对应 Component API/`ip.toml`/conformance），但加载
更动态、生态更开放、验证面向软件场景；与 RTL 仿真互补，不是 VCS 或 QEMU
的同位替代。

**Why:** 平台价值在契约、注册表、验证门禁和分发，而不是内置设备数量；
同时把"外部作者独立编译组件、运行时加载、按需选择"变成正式承诺。

**How to apply:** 以 `docs/ip-model.md` 为准。A1 交付静态插件加载器并移除
`create_unit` 中央 match；A3 的 Component API 必须 ABI-friendly（对象安全、
plain-data 配置、能力位图）；A7 交付 C ABI v1（设备类优先）与控制面。
任何设计不得给内置组件开特权路径。

相关：[[component-platform-vision]]、[[architecture-work-plan]]、
[[manifest-authoring-model]]、[[component-kit-naming]]、[[platform-model]]。
