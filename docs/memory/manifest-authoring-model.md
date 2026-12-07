---
name: manifest-authoring-model
description: Manifest 双层模型：作者面保持 units/buses/channels/attach 简单，Realizer 展开成 domains/boundaries/scopes；Domain 不是用户必填项
metadata:
  type: project
---

# Manifest 作者面与运行时展开（2026-12-07）

**决策：** Manifest 分两层：

1. **作者 manifest（简单）**：`units` / `buses` / `channels` / `attach` / `boot`；
   不需要写 `domains` / `execution` / `boundaries`。
2. **展开 manifest（运行时/高级）**：`domains` / `boundaries` / `execution` /
   `power_grants`；由 Realizer 生成，也可由高级用户手写覆盖。

Domain / ExecutionScope / Boundary 是**运行时契约概念**，不是日常配置概念。

## 默认与推导

- 所有 `units` 默认属于根 Domain；现有 v1 平铺 manifest 自动包成根域。
- Composite 的子域由 **ComponentClass 声明**，用户只实例化组件，不展开子域。
- `execution` 默认 `inherit`；`local` / `passive` 只在组件类或高级 manifest
  显式声明。
- 常见边界用 preset/声明生成：PCIe `attach` → `PcieFunction`；
  `[[channels]] kind = "mailbox" | "scmi"` → `ChannelBoundary`。
- 电源/复位授权默认最小权限或 preset；SCP/AP 等高级拓扑可显式。

## 渐进披露

| 层级 | 用户写什么 | 展开 |
|---|---|---|
| **L0 扁平** | `units` + `buses` + `boot` | 包成根 Domain；兼容现有平台 |
| **L1 组合** | 实例化 composite + `channels`/`attach` | 组件类声明子域；preset 生成 boundary |
| **L2 显式** | `domains` / `boundaries` / `power_grants` | 多 die、SCP、安全域、跨域语义 |

## 仍应显式

- 跨域通道：谁和谁通信；
- 电源/复位授权：谁能关谁；
- 安全/信任边界：不能靠猜；
- 多 die / chiplet 物理拓扑。

## 避免"魔法"

- `--print-expanded` / `--flatten` 显示展开后的 Domain/Boundary/Scope；
- preset 默认行为写入组件类文档；
- 用户可随时显式覆盖推导；
- 校验错误说明推导来源（例如 attach=pcie0 生成了 PcieFunction）。

**Why:** 如果要求每个用户手写 `[[domains]]`/`[[boundaries]]`/`execution`，
Manifest 会从"平台描述"变成"对象模型编程"，普通平台配置成本过高。
运行时模型可以丰富，作者面必须简单；Domain 是框架内部结构，不是必填项。

**How to apply:** Manifest 格式按两层设计；契约文档描述展开后的运行时模型；
文档与示例先展示 L0/L1 简单形式，再给 L2 高级用法。新增格式能力时先问：
"普通用户需要写吗？" 不需要就默认推导 + 可覆盖。

相关：[[component-platform-vision]]、[[simulator-review]]、
[[component-kit-naming]]、[[dev-platform-layout]]。
