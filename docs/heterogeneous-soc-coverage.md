# 异构 SoC 建模覆盖矩阵（v0.1）

> 状态：draft · 2026-12-10（A5 v1 收口）
>
> 目的：把"模拟器要成为异构 SoC 建模第一选择"拆成可验证的覆盖矩阵。
> 每个参考拓扑是一列；每个能力是一行。任何 `✗` 是抽象缺口，任何 `◐` 是实现/扩展缺口。
> 新增拓扑时先填一列，再决定是否改核心抽象。

## 1. 参考拓扑

### DC-1：x86-KVM host + PCIe DPU（内部 RISC-V SoC）

```text
Domain(host)        x86 vCPU / host DRAM / PCIe RC / IOMMU-VIOT
  ExecScope         HostDriven (KVM)
Boundary            PcieFunction: config / BAR / MSI-X / DMA / FLR
Domain(dpu.soc)     4×RISC-V hart / local DRAM-SRAM / PLIC / CLINT / UART / virtio
  ExecScope         Local (FreeRunning/Deterministic)
```

- 当前实现：`x86-kvm-dpu` 已跑通 virtio/inner/vdpa/sriov。
- F1.12：DC-1 已用 v2 manifest 表达为 host/dpu 两个 Domain +
  composite-owned `pcie_function` boundary，DPU 绑定 Local scope 和
  `RunGate`；boundary 目前是声明式的（config/BAR/MSI/DMA/FLR 数据面仍
  由 `rhetsim-accel-dpu` 内部承载），见
  `docs/memory/dc-1-x86-dpu.md`。

### DC-2：ARM server + SCP + PCIe 加速器

```text
Domain(ap)          ARM clusters / GIC / SMMU / PCIe RC
  ExecScope         HostDriven 或 Deterministic
Domain(scp)         小核 + SCP-firmware + SRAM（always-on）
  ExecScope         FreeRunning / Local
Boundary            Channel: MHU doorbell + shared SRAM + SCMI
Boundary            PowerControl: AP power/clock/reset domains
Boundary            PcieFunction: GPU/NPU/DPU + SMMU/ATS/PRI/SR-IOV
```

- A5 实现：`platforms/reference/server/dc2-ap-scp/manifest.toml` 是该拓扑的
  结构化参考。root=AP（Arm CPU + GICv3 + DRAM，`initial_power = "off"`），
  `scp` 是可执行的 RISC-V 子域（always-on），`mhu0` Channel 完成
  `power_on scp → wait_ready → release root` 时序；`smmu0` 是
  TranslationDomain test double + boundary-owned DMA port，`its0` 是
  IrqDomain test double（ITS/vGIC 仅声明），`accel0` 是 Composite NPU
  （展开出 `accel0` 子域与 composite-owned `accel0.pf`/`accel0.mbox`）。
- 明确限制：没有 SCP firmware/SCMI/MHU 硬件模型，SMMU 无命令队列/ATS/PRI，
  ITS 无 LPI/vGIC；DC-2 不做整机启动。

### DC-3：Host + CXL 内存/加速器

```text
Domain(host)        CPU + PCIe/CXL host bridge
Domain(cxl.mem)     CXL-attached memory / HDM decoder
Domain(cxl.device)  CXL accelerator
Boundary            CxlBoundary: CXL.io / CXL.mem / CXL.cache
Domain              CoherencyDomain: home agent / snoop
```

- 当前实现：无 CXL；cache 仅有占位。
- 关键缺口：CxlBoundary、CoherencyDomain、HDM/decode、IDE/TSP。

### EM-1：K230（Linux 小核 + RT-Smart 大核 + KPU/AI2D）

```text
Domain(soc)         AXI/APB interconnect / SRAM / PLIC / CLINT / peripherals
Domain(little)      C908 small core + Linux
  ExecScope         Deterministic
Domain(big)         C908-V big core + RT-Smart
  ExecScope         Local / FreeRunning
Components          KPU / AI2D / CSI / ISP / VSE / DSI / IPCM
Boundary            Channel: IPCM / shared memory / mailbox
Boundary            IrqRoute: PLIC / per-core local view
Boundary            PowerControl: SYSCTL / PLL / hardlock
```

- 当前实现：K1–K4、K8 已跑通；IPCM、媒体链、AI 流水线、双控制台、电源/PLL 模型存在。F1.13 起该拓扑已用 v2 manifest 表达（root=soc + little/big 执行域 + 声明式 IPCM Channel + little→big power grant），CLI adapter 折叠回现有双核机器，`test em-1` 在无资产参数的情况下从 manifest 启动 Linux 与 RT-Smart（详见 `docs/memory/em-1-k230-domains.md`）。
- 现状问题：little/big 运行时折叠为 passive（Local scope 只存在于 authored 文档）；IPCM 是声明式边界，数据面仍是 vendor 设备；big 域电源门控未接；root 承担 soc 角色是 v2 root id 约束下的表达。

### EM-2：MCU + NPU（嵌入式异构；VisionFive2 是其单 ISA 子集）

```text
Domain(mcu)         Cortex-M/R 或 RISC-V MCU + NVIC/PLIC + SRAM
  ExecScope         Deterministic（BareMetal/RTOS 由 CPU 后端承载）
Domain(soc)         AXI/NoC / peripherals / shared SRAM
Component(npu)      NPU: MMIO / IRQ / DMA
Boundary            Channel: mailbox / shared SRAM
Boundary            Fabric: AXI/NoC window + QoS
Boundary            Translation: MPU/MMU
Boundary            PowerControl: PMU / retention / wake
```

- A5 实现：`platforms/reference/embedded/em2-mcu-soc/manifest.toml` 是结构化
  参考。root=SoC（应用核 + NPU + SRAM + DRAM），`mcu` 是
  `initial_power = "off"` 的 RISC-V 子域，root 序列
  `power_on mcu → wait_ready mbox0`；`noc0` FabricPort 声明窗口/QoS，
  `mpu0` TranslationDomain + identity DMA port。
- 明确限制：NoC 无仲裁/QoS 执行，MPU 无页表，MCU 固件不在 A5 交付；
  EM-2 不做整机启动。

## 2. 能力覆盖矩阵

图例：

- `R` = 该拓扑需要；`O` = 可选/未来；`–` = 不适用
- `✅` = 当前抽象 + 实现覆盖；`◐` = 部分/需扩展；`✗` = 缺失

| 能力 | 核心抽象 | DC-1 x86+DPU | DC-2 ARM+SCP | DC-3 CXL | EM-1 K230 | EM-2 MCU+NPU |
|---|---|---|---|---|---|---|
| 多 ISA / 多执行域 | Domain + ExecutionScope | R ✅ | R ◐ | R ◐ | R ◐ | R ◐ |
| 多 OS / 裸机 / RTOS | CPU backend + BootSequencer | R ✅ | R ◐ | R ◐ | R ✅ | R ◐ |
| 管理 / 常驻域 | PowerControl + always-on | O ◐ | R ◐ | O – | R ◐ | R ◐ |
| 加速器 + 本地 SoC | Component + Container | R ✅ | R ◐ | R ✗ | R ✅ | R ◐ |
| 宿主可见设备边界 | PcieFunction / CxlBoundary | R ◐ | R ✅ | R ✗ | – | – |
| Fabric / Interconnect / NoC | FabricBoundary | R ◐ | R ◐ | R ✗ | R ◐ | R ◐ |
| 地址翻译 | TranslationDomain | R ✅ | R ◐ | R ◐ | R ◐ | R ◐ |
| 一致性 | CoherencyDomain | R ◐ | R ◐ | R ✗ | R ◐ | R ◐ |
| 中断域 | IrqDomain | R ✅ | R ◐ | R ◐ | R ✅ | R ◐ |
| 跨域通道 | ChannelBoundary | R ◐ | R ✅ | R ◐ | R ✅ | R ✅ |
| DMA | DmaPort | R ✅ | R ✅ | R ◐ | R ✅ | R ✅ |
| 电源 / 时钟 / 复位 | PowerControl + Clock/Reset 域 | R ◐ | R ◐ | R ◐ | R ◐ | R ◐ |
| 安全 / 信任域 | SecurityDomain | R ◐ | R ◐ | R ✗ | R ◐ | R ◐ |
| 启动时序 | BootSequencer | R ✅ | R ✅ | R ◐ | R ✅ | R ✅ |
| 时序 / QoS / 保真 | Boundary QoS + ModelDesc | R ◐ | R ◐ | R ✗ | R ✅ | R ◐ |
| 确定性 / replay | Timeline + Coordinator | R ◐ | R ◐ | R ◐ | R ◐ | R ◐ |
| 可观测性 / checker / evidence | Checker + trace + metrics | R ✅ | R ◐ | R ◐ | R ✅ | R ◐ |
| 多实例 / 参数化 | Domain-scoped registry | R ✅ | R ✅ | R ✅ | R ✅ | R ✅ |

说明：A5 v1 后，DC-2/EM-2 的 P1 行已无 `✗`；矩阵中剩余的 `✗` 全部属于 DC-3
（CXL/chiplet 与相关一致性/安全能力），列入 A7/P2，不属于 A5 范围。

说明：DC-1 的 `pcie_function` 数据面仍由 adapter 设备承载（A5 增加了
function-level reset 路由与 composite-owned 边界）；EM-1 的 IPCM Channel
数据面仍是 vendor 设备。A5 的 boundary kinds/capabilities、DMA port、
FLR、Composite 展开与 BootSequencer 见 `docs/memory/a5-closeout.md`；
`✅`/`◐` 区分“结构性可表达 + test double”与“真实硬件模型”。

## 3. 缺口与优先级

| 优先级 | 缺口 | 影响拓扑 | 需要的抽象 |
|---|---|---|---|
| P0 | 通用 Fabric / Interconnect | DC-1/2/3、EM-1/2 | FabricBoundary：窗口、协议、QoS、firewall |
| P1 | TranslationDomain（SMMU/MPU/ATS/PRI） | DC-2/3、EM-1/2 | A5 已完成 Iommu-backed TranslationDomain + DMA port；真实 SMMU 命令队列/ATS/PRI 仍缺 |
| P1 | SCP/BMC 的 Channel + PowerControl 扩展 | DC-2、EM-1/2 | A5 已完成 Channel + 初始电源 + release 时序；MHU/SCMI 硬件与 PowerDomain 层次仍缺 |
| P1 | BootSequencer 多域 | 全部 | A5 已完成 typed steps、SCP-first、wait-ready、release AP；wake 执行与 reboot 持久化留后续 |
| P1 | IRQ domain（ITS/vGIC） | DC-2/3 | A5 已完成 IrqRemapTable-backed IrqDomain；ITS/LPI/vGIC 仅声明 |
| P1 | SecurityDomain | DC-2/3、EM-1/2 | A5 已完成 world/attribute 检查 test double；TrustZone/secure boot/firewall 仍缺 |
| P2 | CoherencyDomain | DC-2/3、EM-1/2 | ACE/CHI/CXL.cache |
| P2 | QoS / 时序 Boundary | 全部 | 带宽/延迟/队列/仲裁 |
| P2 | CxlBoundary / Chiplet | DC-3 | CXL.io/mem/cache、die-to-die |
| P2 | Always-on / retention / wake 细化 | DC-2、EM-1/2 | PowerDomain 层次 |
| P3 | Automotive（lockstep、safety island、deadline） | 未来 | SafetyDomain + 实时 ExecutionScope |

## 4. 设计结论

1. **核心骨架方向正确**：Domain + ExecutionScope + Boundary + Component 能表达全部 5 个拓扑的"域/边界/执行"结构；约 2/3 的能力已有位置。
2. **缺口集中在横切面**：Fabric、Translation、Coherency、Security、Power、Boot——不是"再补几个设备模型"能解决的。
3. **数据中心和嵌入式共享大部分能力**：差别在 profile（PCIe/CXL/SMMU/CHI vs AXI/NoC/MPU/mailbox），不是两套核心。
4. **先冻结核心契约，再补横切能力**：P0 是 Domain/ExecutionScope/Boundary；P1 是 Fabric/Translation/Channel+Power；P2 才是 Coherency/Security/CXL。
5. **新增拓扑先用矩阵评估**：任何 `✗` 先问"是缺 capability 还是缺模型"，避免把场景特例塞进核心。

## 5. 后续

1. 确认 5 个拓扑与矩阵状态。
2. ✅ 冻结 Domain / ExecutionScope / Boundary 的第一版契约（A0）。
3. 为 P0/P1 缺口各写一页设计（Fabric、Translation、Channel+Power）。
4. ✅ DC-1 和 EM-1 已作为第一批 conformance 拓扑（A2 v1，
   `./run.sh test a2-closeout`）；DC-2/EM-2 已在 A5 提供结构化参考
   （`./run.sh test a5-preflight`）；DC-3 仍待 CXL 能力。
5. ✅ A5 收口后，A2 遗留的 PcieFunction FLR、DmaPort、真实 Composite
   已落地；SMMU/ITS/vGIC/MHU/SCMI/MCU/NoC/TrustZone 明确为
   声明/test double，不做硬件模型。
