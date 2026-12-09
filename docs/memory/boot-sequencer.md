---
name: boot-sequencer
description: A5 executable BootSequencer: typed BootStep, initial domain power, SCP-first WaitReady via boundary probe, release AP before root execution
metadata:
  type: project
---

# 可执行 BootSequencer（A5）

- **typed steps**：`rhetsim-core::unit::BootStep`（serde tag=`step`）：
  `PowerOn/PowerOff/Reset/LoadFirmware { domain }`、`WaitReady { domain,
  boundary, side: a|b, register, value, timeout_steps }`、`Release
  { domain }`、`Delay { steps }`；`BootSide` A/B。
- **manifest**：`BootDesc.sequence: Vec<BootStep>`（默认空）；`DomainDesc`
  增加 `initial_power`（默认 on）与 `wake`（v1 仅 Channel 声明 + 告警）。
  `PowerManager::with_initial` 建立初始状态；`PowerManager::new` 仍全 On。
- **validator**：root Off 必须有 `Release { root }`；always_on 不能 off；
  WaitReady 必须是非声明式 Channel、side 属于该域、register<8、
  timeout>0；非 root sequence 验证 + 告警（不执行）。
- **runtime**：`BootBackend` + `BootSequencer::run`；超时返回
  `OmniError::Timeout`，空 sequence 为 no-op。CLI backend 在
  `prepare_boot_children`/boundary arm 之后、root 执行循环之前运行；
  WaitReady 只推进目标 child machine，轮询
  `Boundary::probe(DataRegister)`，并把 child UART 镜像到 console。
- **证据**：`boot-sequence.sh` 生成 SCP/root payload，断言 `SCP_READY`
  先于 `ROOT_RUNNING`；timeout 与缺 release 确定性失败。root 必须采用
  2-hart rv64imac 机器布局（OpenSBI 在 1-hart/DTB 不匹配时停住）。
- **限制**：wake 不执行；reboot 会重跑 sequence 但未做持久化/幂等专项；
  root 永远在 sequence 返回后才进入执行循环。详见 [[a5-closeout]]。
