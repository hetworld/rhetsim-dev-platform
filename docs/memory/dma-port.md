---
name: dma-port
description: A5 boundary-owned DMA port: core lookup contract, component DmaPort/registry/client, realizer target-bus binding, NPU dma_port routing
metadata:
  type: project
---

# Boundary-owned DMA ports（A5）

- **契约分层**：`rhetsim-core::dma_port` 定义 `DmaPortLookup`（按 port id
  读/写/reset）与 `DmaFault`；`RealizeCtx.dma_ports:
  Option<Arc<dyn DmaPortLookup>>` 让组件不依赖 component crate。
- **实现**：`rhetsim-component::dma_port` 的 `DmaPort`（identity 或
  `Arc<TranslationState>` 翻译；requester side/domain/unit/stream）、
  `DmaPortRegistry`（实现 core trait）、`DmaPortClient`（组件侧句柄）。
  访问使用 stream 作为 initiator 做 `visible_to` 过滤，并实际执行
  `MemBus::check_security(world, mapping.security)`。
- **绑定**：`BoundarySet` 在第二轮 pass 构建 port（可用任意 Translation
  Domain state），域 realize 后 `bind_dma_buses` 把目标域 `MemBus` 注入；
  未 realize 的目标域（预留/root boot）保持 NotReady 并告警。
- **NPU**：`NpuConfig.dma_port`；`NpuDma::{Local, Port}`；realize 时优先
  port，回退本地 bus。`rhetsim-accel-npu/tests/dma_port.rs` 证明 GEMM 的
  队列/输入/输出全部经翻译 port。
- **限制**：同步完成；无 CMDQ/ATS/PRI；reset 只失效该 stream 并禁用 port
  （`enable` 恢复）。异步完成留 A6。详见 [[a5-closeout]]。
