---
name: machine-profile
description: 机器 profile 分层（2026-12-10）：reference 目录只放声明式 profile.toml，K230 策略代码在 CLI profiles/k230.rs；pin/构建边界与 A7 插件迁移
metadata:
  type: project
---

# 机器 profile：数据在 reference，代码在 handler（2026-12-10）

**决策：** 平台专有启动策略既不放进 `platforms/reference/<platform>/`
的 Rust 源码，也不散落在通用 boot machine 里。分层如下：

```text
platforms/reference/embedded/canmv-k230/
├── machine.toml          profile = "k230"; profile_file = "profile.toml"
├── profile.toml          纯数据：aux_uart、stop markers、perf labels
└── board.toml / soc/…

apps/rhetsim-cli/src/profiles/
├── mod.rs                MachineProfile + BootHooks + resolve
├── generic.rs            默认 no-op
└── k230.rs               K230 媒体/AI 停止规则、AI_DONE latch、perf 报告
```

> 注意：dev-platform 的 `[platform] profile = "canmv-k230"` 是“选哪个
> reference machine”；rhetsim `machine.toml` 的 `profile = "k230"` 是
> “选哪个代码 handler”。两者不同层，名字也不必相同。

## 为什么 reference 下不放 .rs

- `platforms/reference` 是平台描述：可复制、可被第三方当样例。混入
  编译期源码后，CLI 内部类型变化会批量破坏所有平台目录。
- **pin/复现边界**：模拟器二进制由 `env/versions.toml` 锁定的 rhetsim
  commit 构建。若编译期读取 reference 目录，同一个 pin 会因平台目录
  不同而产出不同二进制，`verify-lock` 失去意义。
- 策略需要代码时，v1 放在 CLI 的 handler 注册表；A7 插件 ABI 就绪后
  再把 handler 变成随平台发布的插件，那时实现文件可以真正放在
  `platforms/reference/<platform>/plugin/`。

## Manifest 流动

- `MachineDef` 新增 `profile`（名字）+ `profile_file`（相对 machine
  文件）；loader 解析并校验 `profile.toml` 的 `name` 与选择器一致。
- 解析结果 `ProfileDesc` 嵌入 flat `Manifest` 和 `ExpandedManifest`，
  因此 `--flatten` 生成的 `platform.toml` 自包含（含 `[profile]`），
  run 阶段不再依赖源码树或 `profile.toml`。
- `--print-expanded` 同样保留 `[profile]`，EM-1 生成的 v2 manifest
  因此继续选中 k230 handler。
- 无 profile 的 manifest → `generic`，行为与之前一致；未知 handler
  在 boot 前报错。

## 运行时 seam

- `MachineProfile`：`aux_uart_id`、`local_core_view`、`hooks`。
- `BootHooks`：`begin_boot`（每次重启重置平台状态）、`frame_limit`、
  `before_exec`（媒体帧/KPU 完成停止）、`after_uart`（AI_DONE latch）、
  `finish`（K230 汇总与 perf 报告）、`completed_without_init`。
- CLINT/PLIC/UART/DRAM/ISP/GPIO/SYSCTL 等仍是 `components/` 的通用
  模型，由 manifest 的 unit kind + config 选择和配置；profile 只做策略，
  不拥有设备。
- `--k230-*-model` 兼容映射仍在 main 的 fidelity 预处理里（后续可并入
  profile 的 fidelity override）。

## 验证

- `cargo test -p rhetsim-tests --test manifest-profile`
- `cargo test -p rhetsim-tests --test cli-domains --test cli-x86_kvm`（需
  `RHETSIM_RISCV_SOC_FIRMWARE`）
- `./run.sh build canmv-k230` 后 `bin/platform.toml` 含 `[profile]`
- `test k230 canmv-k230`：sim 日志出现 `machine profile: k230`，PASS
- `test k230-media canmv-k230`：`k230-media: summary frames=3 …`，PASS
- `test k230-ai canmv-k230 --full --no-compare --kpu-model performance
  --ai2d-model performance --frames 2 --reference-summary … --ai2d-reference-summary …`：
  `k230-ai: done marker reached` 且 KPU/AI2D 交叉模型校验通过，PASS

## 提交

- rhetsim `b36dda1`：manifest/profile schema 与 C908-K230 profile.toml。
- rhetsim `5178475`：profiles/ 模块与 K230 策略抽取。
- rhetsim `78655f9`：conformance 测试 manifest 补充 profile 字段。
- dev-platform：pin `78655f9` + status/memory。

相关：[[em-1-k230-domains]]、[[k230-reference]]、
[[architecture-work-plan]]。
