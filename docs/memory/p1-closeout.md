---
name: p1-closeout
description: "P1 收口报告：13 步全量验证矩阵全绿、P1 出口证据、NPU initramfs/golden 修复与遗留项"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-06T01:30:00+08:00
---

# P1 收口报告（2026-12-05/06）

**结论**：P1 出口达成。rhetsim `dev` `7ac51b5` 上，`./run.sh test p1-closeout`
的 **13 个步骤全部通过**；两个 demo（NPU 全栈、DPU PF/VF + SR-IOV）和
checker/benchmark 证据层可用且可复现。收口后完成 crate 重命名，并在
rhetsim `9971c00` / platform `9c924ee` 上复跑同一矩阵，**仍 13/13 全绿**
（digest `fnv1a64:d11887231116b855`）。

## 验证矩阵

`./run.sh test p1-closeout riscv-virt`（每步日志在
`<instance>/logs/p1-closeout/`，汇总 `p1-closeout.{json,md}`）：

| 步骤 | 结果 | 说明 |
|---|---|---|
| verify-lock | ✅ | 4 个组件与 pin 一致 |
| clippy / fmt | ✅ | `-D warnings`；rustfmt 检查 |
| workspace tests | ✅ | `cargo test --workspace` |
| riscv-virt 构建 + 启动 | ✅ | 构建缓存命中；boot-linux 通过 |
| riscv-virt-advanced 构建 + 启动 | ✅ | Ubuntu distro 镜像 |
| boot matrix | ✅ | custom、U74、C908-full、advanced 四个签名全匹配 |
| x86 smoke | ✅ | quick/manifest/qcow2、virtio、slirp、ACPI |
| hetero-soc | ✅ | `virtio` / `inner` / `vdpa` / `sriov` 四场景 |
| NPU | ✅ | KMD probe、QUERY、GEMM、softmax 与 golden 一致 |
| evidence | ✅ | checker v1 + NPU N4 + DPU D4 + Spike 167/171 |

## P1 出口证据

1. **NPU 全栈**：`test npu` 通过；N4 `npu_benchmark` 的 fast/balanced/accurate
   结果一致、延迟分解可复算。
2. **DPU PF/VF**：`hetero_soc` 的 sriov 场景创建 VF `0000:04:00.2`
   (`1af4:1041`)，in-tree `virtio-pci` 绑定，`eth0` DHCP + ping 10.0.2.2，
   PF mailbox `vf_status` 返回 `num_vfs=1 enabled=1`；D4 benchmark 记录
   队列深度/延迟/带宽与隔离/FLR 证据（2 条预期违例、0 条未解释）。
3. **checker/benchmark**：`test evidence --with-difftest` 五 gate 全过；
   checker v1 覆盖 MemBus/IOMMU/IRQ/时序/DMA 共 18 个 case，fail 模式拒绝；
   P0 Spike 基线 167/171。
4. **可复现**：每步独立日志、实例 `runtime.manifest.json`、
   `p1-evidence.json` 与 `p1-closeout.json` 均含 commit、gate 状态和
   FNV-1a digest；无墙钟时间参与模型/报告。

## 收口修复

- **NPU initramfs 标记条件化**：`scripts/build-npu-initramfs.sh` 只在
  `/dev/npu0` 存在时打印 `RHETSIM_NPU_KMD_OK` 并跑 query/GEMM；无 NPU 的
  U74/C908/advanced 静默跳过，不再把 `RHETSIM_NPU_KMD_FAIL` 写进启动签名。
- **custom golden**：加入 NPU 四行（KMD_OK、QUERY、GEMM_OK、SOFTMAX_OK）；
  其余 profile golden 不变。
- **新增 `test p1-closeout`**：可复现的 13 步矩阵脚本，支持
  `--skip-x86/--skip-matrix/--skip-advanced/--skip-hetero/--skip-npu`
  与 `--step-timeout`，失败仍写报告并非零退出。

## 已知偶发

首次收口时 `sriov` 场景出现一次 host 内核启动 panic
`IO-APIC + timer doesn't work!`，同一命令立即复跑通过；后续两次完整矩阵
均通过。判定为 KVM 启动期定时器校准偶发，而非 D3/D4 功能回归；目前未复现，
未加自动重试，后续如再出现应单独排查 KVM PIT/IOAPIC 初始化时序。

## 遗留与下一步

- **重命名完成**：`rhetsim-accel-riscv-soc` → `rhetsim-accel-dpu`
  （rhetsim `9971c00`，收口后单独提交）；保留 `RiscvSocDevice` 类型名与
  guest `hetero_*` ABI。改名后在 `9971c00` / platform `9c924ee` 上复跑
  收口矩阵，13/13 通过（digest `fnv1a64:d11887231116b855`）。
- P1 范围外的补强：多 VF（2–4）场景、virtio-blk VF、VF virtio 队列走
  IOMMU、PF 控制队列；NPU k230 板级；E1 CPU litmus/E2 因果链；
  virtio-nvme 设计规范。
- P2：vfio-user、virtio-nvme 实现、嵌套虚拟化/VF 直通 VM、vIOMMU/SMMU、
  热插拔、CXL/NUMA、完整板级等（见 [[platform-support-plan]]）。

## 相关

- [[p1-checker-benchmark]] — checker v1 + benchmark v0 gate
- [[d4-dpu-benchmark]] — DPU 证据
- [[p1-dev-plan]] — P1/P2 计划
- [[current-plan]] — 当前状态
- [[platform-support-plan]] — 平台矩阵
