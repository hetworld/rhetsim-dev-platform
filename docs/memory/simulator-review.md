---
name: simulator-review
description: 2026-12-07 review of the pinned rhet-sim simulator (377f697) — capability, test health, architecture claims vs implementation, risks and positioning
metadata:
  type: project
---

# 模拟器评审（2026-12-07，rhetsim `377f697`）

**结论：** 野心、覆盖面与验证意识明显高于一般早期项目；真实系统能跑、
性能工程有数据、核心接口干净。但它仍是高速长出来的 pre-1.0 平台：
"声明—实现—验证"没有完全对齐，bus factor 为 1，文档与 CI 的可信度
需要补强。

**范围与方法：** 通读 `repos/rhetsim` 的代码、文档、CI、测试，并在本机
运行 `cargo test --workspace`（pinned `377f697`，4 个组件版本锁）。

## 实测与规模

- 232 个 Rust 文件、约 96,200 行；161 个依赖；40 个 workspace crate。
- `cargo test --workspace`：**842 passed / 0 failed / 2 ignored**，
  编译约 54s。2 个 ignored 是需要 inner-OS bundle 的 DPU 测试。
- **但这次"全绿"有水分**：`linux_boot`、`opensbi_boot`、`isa_compliance`、
  `spike_difftest` 在缺少外部工件/环境变量时静默 no-op
  （`crates/rhetsim-runtime/tests/linux_boot.rs:53` 等），KVM 测试因
  feature gate 未编译、本机也无 `/dev/kvm`。仓库 CI 绿 ≠ 启动链路已验证；
  真正的 boot gate 在 dev-platform 的 13 步收口矩阵。

## 做得好的地方

1. **真实系统，不是玩具。** OpenSBI + Linux 6.1 在 1/2/4/8 hart 启动；
   U74 / C908 / C908-V profile；x86 KVM 跑 bzImage + ACPI + virtio-pci；
   PCIe endpoint 内嵌 4-hart RISC-V SoC 并启动 inner Linux，服务
   virtio-blk / virtio-iommu / vDPA；K230 官方 RT-Smart 与 AI demo 可跑。
2. **验证体系。** 171 个 riscv-tests 双引擎通过；Spike difftest 冻结
   167/171 基线且跳过项必须写理由；随机 JIT/interpreter difftest；
   checker + 确定性 timeline digest；NPU/DPU/checker 统一证据门禁。
3. **性能工程有数据。** JIT tiering 24.2s → 3.1s；fast TLB、WFI
   fast-forward、TB cache merge、MTTCG 4/8 hart（div 虚拟时钟）均有
   前后对比。
4. **框架核心干净。** `rhetsim-core` 零业务依赖，仅一处受控 unsafe
   （`DirectMemory` 裸指针视图）；`manifest`/`runtime` 零 unsafe；89 处
   unsafe 集中在 JIT/KVM/libslirp 等必要位置。
5. **接口与文档投入大。** 约 12k 行双语文档、3300 行接口规范、组件开发
   指南、用例手册。

## 问题与风险（按严重度）

1. **"组件自注册"名不副实。** `README.md:20` 声称新增模型不需要改框架，
   但组件 `register()` 是空函数（`components/cpu/rhetsim-cpu-riscv/src/lib.rs:19`），
   真正注册表在 CLI 的 `component_registry()`（`tools/rhetsim-cli/src/main.rs:3675`）
   和大 `create_unit` match 里；每加一种模型仍要改 CLI。
2. **"组件不允许互相依赖"未执行。** `deny.toml:9` 声称 CI 用 cargo-deny
   强制，但 `.github/workflows/ci.yml` 没有 cargo-deny；实际
   `rhetsim-cpu-x86` → `accel-dpu` + virtio/plic/...，`accel-dpu` →
   一整套内嵌 SoC。分层在虚拟化/加速器路径上倒挂。
3. **文档漂移。** `docs/05-roadmap.md:20` 状态停在 2026-12-01，
   第 213 行仍写 "No SR-IOV"，代码已有 D1–D4；README 说 8 种 bus，
   架构文档说 10 种，核心实际实现 8 种。三处知识源（rhetsim docs /
   dev-platform docs/memory / README）已开始分叉。**已用
   [[docs-status-single-source]] 在 dev-platform 侧建立单一事实源。**
4. **可维护性恶化。** `components/cpu/rhetsim-cpu-riscv/src/cpu.rs` 9,935 行；
   `tools/rhetsim-cli/src/main.rs` 4,439 行；21 处 `too_many_arguments`
   放行。功能增速快于文件边界。
5. **测试门禁含静默跳过。** 缺工件时 boot/ISA/Spike 测试以成功退出；
   无覆盖率/fuzz/nextest；少量 host sleep（checker、DPU service）有
   flake 面。
6. **模型深度仍是原型级。** GPGPU 是功能 SIMT 原型（无 PCIe 端到端/
   软件栈）；NPU/KPU/DPU 为分析式时序，未与硅片或第三方模拟器系统
   校准（K230 流水线记录 1.66% MAC 差异）；RVV 为子集，ARM 无 EL2/EL3，
   x86 仅 KVM 无 TCG。
7. **成熟度/维护风险。** 312 个提交、305 个来自同一作者；96k 行集中在
   2026-11/12；crate 全 0.1.0；无 CHANGELOG/semver/API 稳定性承诺；
   发布部分手工。**bus factor = 1 是最大现实风险。**

## 定位

- 与 QEMU 不是替代关系：设备生态/成熟度差距大，QEMU 也不为
  "组件化异构拓扑 + 统一时间线 + checker/证据"优化。
- 差异化真实：声明式 SoC/Board/Machine、异构单元同平台、确定性时间线、
  Transaction/Completion 与 fidelity 分级、加速器模型与证据门禁。
- 最合适：SoC/加速器 pre-silicon 验证、软件 bring-up、分析式性能建模、
  SDK/场景分发。不适合：生产级虚拟化、多租户（guest 与模拟器同进程，
  无沙箱）、硬周期精度。

## 后续优先级

1. 让"绿"可信：显式 SKIP 统计 + 带真实工件的 boot job；cargo-deny 落地。
2. 收敛架构叙事：真注册或改文档；明确允许的依赖方向。
3. 拆 `cpu.rs` / CLI 平台装配。
4. 文档单一事实源（已做 dev-platform 侧，见 [[docs-status-single-source]]）。
5. 选一个垂直（K230 或 DPU）校准性能模型，建立 CHANGELOG+semver。

相关：[[current-plan]]、[[dev-platform-architecture]]、[[licensing]]。
