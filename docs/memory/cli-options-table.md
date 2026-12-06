---
name: cli-options-table
description: "rhetsim-cli 选项单一来源：tools/rhetsim-cli/options.toml + build.rs 生成 OPTIONS 表、--help、quick 模式检测与未知选项校验（阶段 1）；解析调用暂保留"
metadata:
  node_type: memory
  type: project
---

# rhetsim-cli 选项表（阶段 1，2026-12-07）

## 结论

参考 QEMU `qemu-options.hx`，CLI 的选项元数据从 `main.rs` 提取到
`tools/rhetsim-cli/options.toml`（rhetsim commit `1df3132`）：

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
  `main` 在 logging 初始化、`--help`/`--list-units` 之后调用，退出码 2。
  带值选项会跳过下一个 token（`--flag value`），支持 `--flag=value`；
  `--` 之后不再校验。

阶段 1 只收敛元数据/帮助/校验；`parse_str_opt`/`parse_opt` 等类型化解析
调用仍在各自代码里，选项名字符串仍出现在调用点。阶段 2（通用解析器 +
访问器）未做。

## 怎么加一个选项

1. 在 `options.toml` 加 `[[option]]`（写清 `arg`、`help`、`help_section`，
   quick 模式首参再加 `selects_quick = true`）；
2. 在 `main.rs`/`quick.rs` 里继续用现有 `parse_*` 读取；
3. 运行 `cargo test -p rhetsim-cli`（含 usage/校验/quick 检测单测）与
   `./run.sh test boot riscv-virt`、`./run.sh test k230`。

未知选项现在会被拒绝；如果脚本里用了未登记的历史 flag，会在 CLI 退出 2
（本次已核对全部 89 个长选项与短选项）。

## 验证

```bash
cargo test -p rhetsim-cli        # 30 单测 + 13 x86 集成
cargo clippy -p rhetsim-cli --all-targets --no-deps -- -D warnings
cargo run -p rhetsim-cli -- --help
cargo run -p rhetsim-cli -- --bogus   # exit 2
./run.sh test boot riscv-virt
./run.sh test k230
```

相关：[[rhetsim-rust-toolchain]]。
