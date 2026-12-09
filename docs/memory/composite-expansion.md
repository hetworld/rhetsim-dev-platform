---
name: composite-expansion
description: A5 component-declared composite expansion: child domain template + ports, composite-owned boundaries, SRAM catalog class, CLI/realizer expansion
metadata:
  type: project
---

# Composite 展开（A5）

- `ComponentClass.composite: Option<CompositeClassDesc>`：`child_domain`
  是 expanded v2 `DomainDesc` 模板（去掉 id/parent），`ports` 是
  `CompositePortDesc { suffix, kind, declarative, window_base,
  window_size, child_view }`。
- `rhetsim-manifest::composite::expand_composites`：每个实例生成一个子域
  （id=unit id，parent=所在域）+ 每个 port 一个 composite-owned boundary
  （id=`<domain>.<suffix>`，owner=composite，owner_unit=unit id）。生成域/
  边界已存在即报错（幂等保护）。
- 入口：`Expander::expand_with_catalog`、`ManifestDocument::
  to_expanded_with_catalog`、Realizer 三个 realize 入口自动展开、CLI
  listing 的 `expand_document`。
- v1 只支持 `pcie_function` 与声明式 Channel port（其他 kind 返回
  NotSupported）。`rhetsim-misc-composite-npu` 参考组件：passive 子域
  `npu0`+`sram0`、`accel0.pf` 与 `accel0.mbox`；`rhetsim-mem-sram` 新增
  catalog class（legacy 注册从 CLI 移除）。
- 已知限制：不支持嵌套 composite 的多层递归（按声明域快照一层展开）；
  composite-owned boundary 随子域 `reset_boundaries_touching` 复位。
  详见 [[a5-closeout]]。
