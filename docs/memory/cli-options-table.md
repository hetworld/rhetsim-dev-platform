---
name: cli-options-table
description: "rhetsim-cli 选项单一来源：apps/rhetsim-cli/options.toml + build.rs 生成 OPTIONS 表、--help、quick 模式检测、未知选项校验；args::ParsedArgs 统一解析与类型化访问（阶段 2，rhetsim ba31144）"
metadata:
  node_type: memory
  type: project
---

# rhetsim-cli 选项表（阶段 1/2，2026-12-07）

## 结论

参考 QEMU `qemu-options.hx`，CLI 的选项元数据从 `main.rs` 提取到
`apps/rhetsim-cli/options.toml`（rhetsim commit `1df3132`）：

- `[[option]]`：`name`、`aliases`、`arg`（帮助里的 metavar）、`help`、
  `help_section`、`selects_quick`、`repeatable`（后两项供生成器/后续阶段用）；
- `[usage].lines`：usage 前导文本；
- `[[static_section]]`：Quick mode、x86 KVM quick mode、x86 manifest units
  的静态帮助（含 `config.*` 键说明）。

`build.rs`（build-dependency `toml = "0.8"`）生成 `OUT_DIR/options_generated.rs`：

- `OPTIONS: &[OptDef]`（名称/别名/参数/help/quick 选择）；
- `usage_text()`/`print_usage()`：Manifest options 自动对齐渲染 + 静态段；
- `is_quick_flag()`：由 `selects_quick` 生成，`quick.rs` 只做转发；
- `validate_args()`：未知长/短选项返回 `unknown option '...' (try --help)`，
  `ParsedArgs::parse` 会先调用它，`main` 在 logging 初始化后构建 parser，
  出错退出码 2。带值选项会跳过下一个 token（`--flag value`），支持
  `--flag=value`；`--` 之后不再校验。

阶段 1 收敛元数据/帮助/校验（`1df3132`）。阶段 2（`ba31144`）新增
`apps/rhetsim-cli/src/args.rs`：

- `ParsedArgs::parse(&args)`：按 OPTIONS 一次扫描，别名归一化到 canonical
  name，记录每次出现；支持 `--flag value` 与 `--flag=value`；拒绝未知选项、
  缺值、以及 flag 带内联值。`main` 在 logging 初始化后构建一次，manifest
  路径取自 `positionals()`。
- 访问器：`flag()`、`str()`/`str_all()`/`str_last()`、`num()`、`addr()`、
  `addr_checked()`、`positionals()`。`str/num/addr` 取首次出现（沿用原
  `parse_str_opt/parse_opt/parse_addr_opt`），quick 模式标量用 `str_last`
  保持原 match 的“后者覆盖”；`addr_checked` 非法地址退出 2。
- 旧的 `parse_str_opt/parse_str_all/parse_opt/parse_addr_opt` 已删除；
  `main`、`boot_riscv_linux`、`quick`、`mttcg`、`timeline`、`x86` 均改为
  访问器。`-bios/--bios` 合并为 `--firmware` 的别名。
- `quick::parse(args)` 仅测试用；运行路径为 `quick::run(&ParsedArgs)` →
  `parse_parsed()`。x86 quick/manifest 所需 `--riscv-soc-firmware` 现在
  也能通过 quick 解析（此前会被 quick match 拒绝）。

## 怎么加一个选项

1. 在 `options.toml` 加 `[[option]]`（写清 `arg`、`help`、`help_section`，
   quick 模式首参再加 `selects_quick = true`）；
2. 在 `main.rs`/`quick.rs` 里用 `ParsedArgs` 访问器读取，例如
   `parsed.str("--foo")`（首次）、`parsed.str_last("--foo")`（quick 标量）、
   `parsed.flag("--foo")`、`parsed.str_all("--foo")`（可重复）；
3. 运行 `cargo test -p rhetsim-cli --lib`（ParsedArgs 单测）与
   `cargo test -p rhetsim-tests --test cli-domains`，以及
   `./run.sh test boot riscv-virt`、`./run.sh test k230`。

未知选项由生成的 `validate_args()` 拒绝（`ParsedArgs::parse` 会先调用它），
退出码 2；如果脚本里用了未登记的历史 flag，会在 CLI 退出 2
（阶段 1 已核对全部长选项与短选项）。`--` 之后不再当作选项。

## 验证

```bash
cargo test -p rhetsim-cli --lib  # ParsedArgs 单测
cargo test -p rhetsim-tests --test cli-domains --test cli-x86_kvm
cargo clippy -p rhetsim-cli --all-targets --no-deps -- -D warnings
cargo run -p rhetsim-cli -- --help
cargo run -p rhetsim-cli -- --bogus   # exit 2
./run.sh test boot riscv-virt
./run.sh test k230
```

x86 集成测试中的 `manifest_mode_enumerates_riscv_soc` 需要
`RHETSIM_RISCV_SOC_FIRMWARE` 指向任意可读文件（如 `/bin/true`），否则该
用例会因缺固件失败；这是既有环境要求，与本次解析重构无关。

相关：[[rhetsim-rust-toolchain]]。
