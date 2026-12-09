---
name: a5-closeout
description: A5 收口（2026-12-10）：横切 boundary kinds/capabilities、DmaPort、PCIe FLR、Composite 展开、可执行 BootSequencer、DC-2/EM-2 参考拓扑；a5-closeout 门禁与 digest
metadata:
  type: project
---

# A5 收口：异构横切能力（2026-12-10）

**决策：** A5 按 **框架 + 参考拓扑 v1** 收口。新增 boundary kinds/
capabilities 与 typed schema/validator、boundary-owned DMA port、PCIe
function-level reset、组件声明的 composite 展开、可执行 BootSequencer
（typed steps、initial power、SCP-first、wait-ready、release AP），并以
DC-2/EM-2 参考 manifest + a5-preflight 证明拓扑可表达。SMMU/ITS/vGIC/
MHU/SCMI/MCU/NoC/TrustZone 是声明/test double，不是硬件模型；NPU/GPGPU
异步完成与 CycleAccurate 留 A6。

## 门禁与证据

```bash
./run.sh test a5-closeout
```

- 报告：`workspace/instances/riscv-virt/logs/a5-closeout/a5-closeout.{json,md}`。
- 本轮（2026-12-10）：`result=passed`，digest `fnv1a64:9b290fda53f5be95`，
  rhetsim `cc62f4d1ab736e31ddc595d00f02036dbeac7d08`，
  platform `3347a99ca3079029dae4b2d09a07b2223d0cb53f`（tree clean）。
- 步骤：status/verify-lock/source-pin、fmt/clippy、workspace tests、依赖
  规则、A5 crate 定向测试（manifest cross_cutting/dma_port/composite/
  boot_sequence、runtime boot_sequence、component DMA/boundary、PCIe FLR、
  DPU FLR、NPU DMA port、composite 组件）、a5-preflight、boot-sequence、
  build riscv/k230、boot/boundary-guest/power-control/active-child/npu/
  boot-matrix/dc-1 预检/em-1/k230。
- 环境：`RHETSIM_SRC` 固定到 riscv-virt worktree；DC-1 构建需要
  `dtc`+`fdtget`，门禁优先使用 `~/.local/opt/dtc-*/usr/bin`，否则回退到
  Linux 构建的 dtc；DC-1/EM-1 分别使用 `x86-kvm-dpu`/`canmv-k230` 实例。
- 开发期可用 `--source-ref` 指定 worktree HEAD；`--no-build` 复用现有
  二进制并把构建步骤记为 skipped（partial）。

## 落地内容

- **Boundary 框架**：`BoundaryKind::{FabricPort, TranslationDomain,
  IrqDomain, SecurityDomain}`；`BoundaryCapabilities` 扩到 `u16`
  （`FUNCTION_RESET`/`FABRIC_WINDOW`/`QOS`/`TRANSLATION`/`IRQ_REMAP`/
  `SECURITY`/`DECLARATIVE_PATH`）；`BoundaryProbe::DataRegister`、
  `reset_function`、`security_world`。PcieFunction 能力修正为
  `FUNCTION_RESET|SYNC|POWER_CONTROL|DECLARATIVE_PATH`（声明 DMA port
  时加 `DMA_PORT`）。
- **Manifest/validator**：`owner_unit`、`dma_ports`、`fabric`、
  `translation`、`irq_domain`、`security`、`pcie` 块；block/kind 匹配、
  stream 唯一、route 范围、DMA 二选一、owner_unit 直接子域约束；
  ITS/vGIC/ATS/PRI/QoS “declaration only” 告警。
- **DmaPort**：core `DmaPortLookup` + component `DmaPort`/registry/
  client；identity/translated、`visible_to` 过滤、`MemBus::check_security`
  实际执行、`DmaStatus` 区分 translation/permission/target/reset；
  realizer 在域 realize 后绑定目标 bus；NPU `dma_port` 配置走 port。
- **PCIe FLR**：`PciConfig` 广告 FLR、Device Control bit15 自清并
  `take_flr`；DPU config_write 触发 `reset_function` + `FunctionResetSink`；
  `PcieFunctionRouting` 与 manifest Translation/Irq state 共享；
  DC-1 adapter 只折叠 x86 host + DPU adapter 成对拓扑。
- **Composite**：`ComponentClass.composite`（子域模板 + ports）；展开生成
  子域与 composite-owned boundary（幂等保护）；realizer/CLI listings 自动
  展开；`rhetsim-misc-composite-npu`（NPU+SRAM 子域、PCIe function +
  declarative channel）和 `rhetsim-mem-sram` catalog class。
- **BootSequencer**：core typed `BootStep`/`BootSide`；`DomainDesc`
  `initial_power`/`wake`；`PowerManager::with_initial`；runtime
  `BootBackend`/`BootSequencer`；CLI backend 构建/运行 child machine、
  轮询 boundary DATA 寄存器、镜像 UART；root 在 sequence 之后才进入执行
  循环。DC-2 用 SCP-first 证明 `SCP_READY` 先于根输出。
- **参考拓扑**：`platforms/reference/server/dc2-ap-scp` 与
  `platforms/reference/embedded/em2-mcu-soc`；`a5-preflight` 覆盖正向
  断言与 6 个负例（block/kind、declarative wait、owner_unit、always_on
  Off、缺 release、grant 环）。

## 已知限制

- SMMU/ITS/vGIC/MHU/SCMI/MCU/NoC/TrustZone 仅声明/test double；无命令
  队列、LPI、world switch 或 NoC 仲裁。
- DC-2/EM-2/DC-2 加速器不做整机启动；参考 manifest 的固件路径是占位。
- BootSequencer 只执行 root sequence；子域 sequence 仅验证 + 告警。
  wake 是声明。reboot 时 sequence 会重跑，但未做持久化/幂等专项。
- PcieFunction 的 live DC-1 KVM FLR 证据是设备级（config latch +
  DPU reset + boundary routing 共享状态），不声称整机 FLR。
- NPU/GPGPU 异步完成与 CycleAccurate 模型留 A6。

## 提交与分支

- rhetsim：`a5-cross-cutting`（= 本地 `dev`，未推送）
  - A5.1 `0baefef` kinds/caps、`3a69228` schema、`cf1739d` validator、
    `eb5db79` tests
  - A5.2 `bfa0e56` DmaPort、`b6dba8f` binding、`f9245e5` NPU、`f5acc2f` tests
  - A5.3 `002f809` FLR latch、`9696c1d` FLR routing、`50b9d1b` Composite、
    `69549f2` tests
  - A5.4 `e46c866` typed steps/initial power、`c6dfa99` sequencer、
    `65f2232` CLI integration
  - A5.5 `cc62f4d` reference manifests（+ platform gate/docs 提交）
- 平台：`3013b66` 门禁脚本、`5bd31af` 文档+pin、`4d1371f` DC-1/EM-1
  实例修复、`7a56246` dtc、`cd4bfb5` 覆盖矩阵说明、`3347a99` fdtget；
  本文件与 final digest 的收口提交随后。
