---
name: a3-closeout
description: A3 收口（2026-12-09）：Component API/类型化配置/RegisterBank/资源句柄/conformance/模板落地，a3-closeout 门禁与 digest
metadata:
  type: project
---

# A3 收口：CK / Component API + conformance（2026-12-09）

**决策：** A3 按 **v1 Component API** 收口。交付物全部落地：类型化配置
derive + schema、`ComponentDescriptor`、`RegisterBank`/`regs!`、
`IrqOutput`/`DmaClient`/`Clock`/`Trace`、UART/PLIC/NPU 迁移、
`rhetsim-component-test` conformance harness、独立模板/外部作者 trial、
组件仅依赖 CK 的依赖规则。A4（模型族）/A5（横切能力）是下一步。

## 门禁与证据

```bash
./run.sh test a3-closeout
```

- 报告：`workspace/instances/riscv-virt/logs/a3-closeout/a3-closeout.{json,md}`。
- 本轮（2026-12-09）：`result=passed`，
  digest `fnv1a64:1a24a37070e05ec9`，
  rhetsim `f34477c949e837cea612e17a80d6f566ad548661`，
  platform `49f38b1f1a1f66df3866b0ccb43e2fb270fa02c4`（tree clean）。
- 步骤：fmt/clippy（含模板）、workspace tests、依赖规则、UART/PLIC/NPU
  conformance、模板 trial、`--list-units --json --schema`、riscv-virt NPU
  smoke、K230 K1、boot matrix。
- 环境：`PKG_CONFIG_PATH`（libslirp）与 `dtc`；`RHETSIM_SRC` 固定到
  riscv-virt worktree；conformance 报告写到 `RHETSIM_CONFORMANCE_DIR`。

## 落地内容

- **宏与配置**：新 `rhetsim-component-macros`；`#[derive(ComponentConfig)]`
  生成 draft-07 schema（primitives/Option/Vec/Box/serde 属性/`validate`
  钩子）。`register_component!` 通过 `linkme(crate = ...)` 隐藏 linkme，
  UART/NPU/DRAM/PLIC 不再直接依赖 linkme/rhetsim-core。
- **Façade/描述符**：`ComponentDescriptor`（kind/version/category/roles/
  caps/fidelities/models/singleton/source/config_type/schema/registers）、
  `prelude`、catalog `descriptors()/schema()`、`--list-units --json
  [--schema]`；manifest validator 现在调用 `validate_config`。
- **RegisterBank/regs!**：Ro/Wo/Rw/W1c/W1s/Rc、子字访问、reset、事件掩码、
  strict、`RegisterMap`（数组）、`describe()`。UART 已迁移；PLIC 用
  `regs!` 常量 + 数组描述；NPU 保留 `NpuState`（每个寄存器都有副作用），
  以 descriptor register map 发布。
- **句柄**：`IrqOutput`（raise/lower 转发、set 去重）、`DmaClient`
  （initiator-aware）、`Clock`（确定性手动）、`Trace`（tracing 或
  recording sink）。Clock/Trace 在 `ComponentBuildCtx` 注入；IrqOutput/
  DmaClient 在 `Unit::realize` 从 `RealizeCtx` 解析。Realizer 增加
  `with_clock`/`with_trace_sink`。
- **Conformance**：`rhetsim-component-test` 的 `TestPlatform`（DUT + 记录
  IRQ sink + DMA test RAM，正常 catalog/Realizer 路径）和自动检查
  （metadata/config/realize/reset/fidelity/unrealize/多实例）+ 作者
  MMIO/IRQ/DMA case；报告确定性 JSON/Markdown + FNV digest。UART/PLIC/NPU
  套件覆盖 MMIO/IRQ/DMA。
- **模板/外部 trial**：`templates/component-timer` 是独立嵌套 workspace，
  运行时只依赖 `rhetsim-component`，dev 依赖 component-test/manifest；
  一个 timer manifest + conformance/manifest 测试。CI 与 a3-closeout 以
  out-of-tree 方式构建。CLI 动态发现外部 kind 仍属 A7。
- **依赖规则**：模拟器 `scripts/check-component-deps.sh` +
  `component-deps-migrated.txt`（UART/NPU/DRAM/PLIC），CI 执行；legacy
  组件保留 allowlist，随迁移推进。

## 迁移与行为

- UART：RegisterBank 保存普通寄存器，DLAB 别名与计算型 RBR/LSR/MSR/IIR
  逻辑保留；IrqOutput 保持 level 语义。
- NPU：DmaClient 保持 initiator 0 与错误码映射；IrqOutput 的 raise 仍
  转发（两次 doorbell = 两次 raise）；QUEUE_SIZE reset 保留。
- PLIC：`PlicConfig` 默认值与原 `create_unit` 一致；矩阵/claim 逻辑不变；
  `Unit::kind` 改为 `rhetsim-intc-plic`；legacy registry/create_unit 项在
  同一提交删除，避免 `DuplicateKind`。

## 提交与分支

- rhetsim：`a3-ck-api`（= `dev` = `blocks-dev` = `f34477c`）
  - `beb9a79` A3.1 宏/schema/描述符
  - `2bc5df9` RegisterBank/句柄 + UART
  - `d3cdb51` NPU
  - `4dca342` PLIC
  - `fe61548` conformance harness + 套件
  - `f34477c` 模板/外部 trial
- 平台 `main`：`814c20e` a3-closeout 门禁、`49f38b1` pin + 状态，
  随后是收口文档提交。
- `env/versions.toml` rhetsim ref 已由 `./run.sh pin` 更新到 `f34477c`。
- **未推送**：pin 目前只在本地可复现；推送是后续独立决定。

## 限制（不阻塞 A4/A5）

- NPU 的状态寄存器仍由 `NpuState` 持有，descriptor 只发布 register map；
  未强行套标量 bank。
- Clock 是手动确定性时钟，未绑定 Scheduler/CLK；调度器时间接线留给 A4/A5。
- 外部 crate 不能被 `rhetsim-cli` 动态加载（A7）；trial 走独立 test binary
  的 catalog + Realizer 路径。
- 依赖规则只覆盖 allowlist 中的迁移组件；其余 legacy 组件在迁移前不受
  强制约束。
- 真实 Composite 展开仍是 A5（A2/A3 文档已修正为 A5）。

相关：[[architecture-work-plan]]、[[current-plan]]、[[a2-closeout]]、
[[component-kit-naming]]、[[ip-model]]、[[domain-execution-boundary-contract]]。
