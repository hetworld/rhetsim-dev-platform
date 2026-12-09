---
name: test-layout
description: 2026-12-10 测试布局：集成测试统一在根 tests/ 包（rhetsim-tests），单元测试内联在 src；target 命名、CLI 二进制定位与平台脚本映射
metadata:
  type: project
---

# 测试布局：根 tests/ 包（2026-12-10）

**决策：** 所有集成测试从各 crate/组件的 `tests/` 迁移到仓库根 `tests/`
（workspace 成员 `rhetsim-tests`）。单元测试仍内联在各 crate 的 `src`
（`#[cfg(test)]`），不再有组件级 `tests/` 文件夹。

```text
tests/
├── Cargo.toml          # rhetsim-tests；autotests = false，显式 [[test]]
├── support/            # repo_root()、cli_bin()
├── manifest/           # 19 个 target
├── runtime/            # 25 个 target
├── fdt/
├── cli/
└── components/         # 按组件分组
```

## target 命名

路径相对 `tests/`，`/` 换成 `-`：

```text
manifest-cross_cutting
runtime-boot_sequence
components-cpu-riscv-isa_compliance
components-accel-npu-dma_port
cli-x86_kvm
```

## 命令

- 全部集成测试：`cargo test -p rhetsim-tests`
- 单个 target：`cargo test -p rhetsim-tests --test manifest-profile`
- 全 workspace（含单元测试）：`cargo test --workspace` / `./run.sh test sim`
- 注意：`cargo test -p rhetsim-manifest` 现在只跑该 crate 的单元测试；
  集成测试统一在 `rhetsim-tests`。

## CLI e2e 的二进制定位

`CARGO_BIN_EXE_rhetsim-cli` 只对 CLI 自己的 tests 生效。`tests/support::cli_bin()`：

1. `RHETSIM_CLI_BIN` 环境变量；
2. `target/{debug,release}/rhetsim-cli`；
3. 都没有时在测试内执行一次 `cargo build -p rhetsim-cli --bin rhetsim-cli`。

`manifest_mode_enumerates_riscv_soc` 仍需要
`RHETSIM_RISCV_SOC_FIRMWARE=<platform>/software/hetero/firmware/hetero.bin`；
平台 closeout 脚本会导出。

## 平台脚本映射

`a3/a4/a5-closeout`、`evidence`、`dpu-bench`、`npu-bench`、`isa`、`difftest`
里的 `-p <crate> --test <name>` 已改为
`-p rhetsim-tests --test <area>-<name>`。新增/改名测试时同步更新这些脚本。

## 取舍

- 根级测试包让 `cargo test -p <crate>` 不再覆盖该 crate 的集成测试；这是
  单根测试布局的代价，已用 `cargo test -p rhetsim-tests` 和
  `cargo test --workspace` 覆盖。
- `rhetsim-component-test` 仍是测试支撑库，不是测试目录。
- x86/KVM 测试用测试包的默认 `kvm` feature + x86_64 target 依赖；
  其他平台编译为空测试。

## 提交

- rhetsim `de358c8`：集成测试迁移到根 `tests/`，新增 `rhetsim-tests` 包。
- dev-platform：pin `de358c8`，同步 closeout/bench/isa/difftest 脚本与文档。

相关：[[machine-profile]]、[[x86-kvm]]、[[mttcg]]、[[architecture-work-plan]]。
