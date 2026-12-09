# RhetSim 开发平台

[RhetSim](https://github.com/hetworld/rhetsim) 的源码/构建域：拉取固定版本的组件源码，
构建交叉工具链、模拟器、固件、内核和 initramfs，运行相互隔离的实例，并发布
rhetsim-cli 与 SDK env 发布资产，供 `rhetsim-software-dev-platform` 消费。

> **当前状态：P1 已完成 / P2 进行中。** 默认构建（模拟器 + OpenSBI + Linux +
> 预构建 rootfs）、实例生命周期、实例锁、发布资产打包和外部 initrd 启动均已验证；
> 工具链和 rootfs 重建是 `tools/` 下的可选维护工具。迁移期间仍可以用
> `./run.sh build <instance> --reuse-existing` 链接现有的 `rhet/` 构建产物。
>
> **当前重点：模拟器开发和验证。** SDK 发布链已实现；SDK 组装与场景开发
> 归 `rhetsim-software-dev-platform`。

## 目录

```text
env/        声明式环境定义（版本、配置、补丁、实例）
scripts/    可执行编排（构建、实例、发布、测试）
tools/      可选维护工具（工具链、initramfs 重建）
software/   客户机/裸机软件（端点固件、客户机驱动）
repos/      拉取的组件源码（gitignored；worktree 母体）
workspace/  实例与构建产物（gitignored）
docs/       架构/构建/SDK/发布文档以及 docs/memory/ 知识库
.claude/    项目 skill 和共享 Claude 配置
```

这里的 `tools/` 是可选的维护工具；rhetsim 仓库的 `tools/` 是模拟器产品入口。

构建输入只放在 `env/`；`scripts/` 把定义变成 `workspace/` 下的产物。`repos/` 和
`workspace/` 永远不提交。

## 快速开始

```bash
./run.sh check-host
./run.sh fetch
./run.sh verify-lock
./run.sh create riscv-virt
./run.sh build riscv-virt
./run.sh start riscv-virt
```

迁移阶段复用现有构建产物：

```bash
./run.sh create riscv-virt
./run.sh build riscv-virt --reuse-existing /home/leo/leo/workspace/rhet
./run.sh start riscv-virt --batch
```

`--reuse-existing` 会原样使用旧目录树（包括内嵌 initramfs 的旧内核）；要验证
外部 initrd 布局请用 `./run.sh build`。

`./run.sh help` 列出所有命令；`make` 只是薄别名。默认实例是 `riscv-virt`。

## 实例模型

每个实例都是一个可丢弃、自包含的环境：

```text
workspace/instances/<name>/
├── bin/      模拟器、固件、内核、DTB、initramfs
├── logs/     每次运行的 UART/sim/trace 日志（logs/latest 指向最近一次）
├── src/      按需为要修改的组件创建的 git worktree
├── config/   从 env/instances/<name>/ 物化而来
└── run/      持久磁盘 overlay 和每次运行的状态
```

- 实例定义版本化在 `env/instances/<name>/`。
- 同一实例默认只允许一个 active run（`run/lock`）；不同实例可以并行。
- 昂贵的构建产物放在 `workspace/shared/`，内容寻址、只读；实例 `bin/` 默认链接过去，
  `--copy` 则物化成独立副本。根文件系统是来自 `rhetsim-initramfs` 的**预构建资源**，
  平台不再构建它；OpenSBI 和 Linux 仍在本地构建，方便调试时模拟器与软件同步。
- 内核不再内嵌根文件系统。rootfs 作为独立 initrd 通过模拟器的 `--initrd` 加载，
  修改 rootfs 不会触发内核重编。

## 构建与运行

- `./run.sh build <name>`：构建 `rhetsim-cli`、OpenSBI 和 Linux，再组装预构建 rootfs；
  模拟器源码优先使用实例 worktree `workspace/instances/<name>/src/rhetsim`。
- `./run.sh start <name>`：交互式启动模拟器。
- `./run.sh start <name> --batch`：非交互运行，日志写入
  `workspace/instances/<name>/logs/<run-id>/uart.log`。
- `./run.sh test boot <name>`：启动 Linux 并检查 `RHETSIM_INIT_OK` 标记；`--` 后可传
  模拟器参数，例如 `./run.sh test boot <name> -- --no-jit`。
- `./run.sh test sim`：在实例 `src/rhetsim` worktree 里跑
  `cargo test --workspace`。
- `./run.sh test a2-closeout`：跑 A2 验收矩阵（DC-1/EM-1 契约启动、双域
  mailbox、PowerControl、域隔离/checker、兼容启动），生成
  `logs/a2-closeout/a2-closeout.{json,md}` 证据；DC-1 启动需要 `/dev/kvm`、
  AlmaLinux 镜像和 OVMF 固件，`--skip-dc1` 只能得到 partial。
- `./run.sh test a4-closeout`：模型族门禁（ModelDesc/guarantees/metrics、
  per-fidelity 工厂、fidelity 选择与弃用别名、K230 functional/perf 跨模型
  校验、扩展 conformance 与兼容启动），证据在 `logs/a4-closeout/`。
- `./run.sh test a3-closeout`：Component Kit 门禁（类型化配置/schema、
  RegisterBank/regs!、IrqOutput/DmaClient/Clock/Trace、UART/PLIC/NPU
  conformance、外部作者模板 trial、组件仅依赖 CK 的规则、兼容启动），
  证据在 `logs/a3-closeout/`。
- `./run.sh bench --runs 3`：测量 Linux 启动耗时并打印 JIT 统计；`--no-jit`
  可跑解释器基线。
- 实例级组件补丁放在 `env/instances/<name>/patches/<component>/`；构建时在临时
  worktree 中应用，并计入组件 build ID。

详见 [docs/build.md](docs/build.md)、[docs/architecture.md](docs/architecture.md)。

## SDK 发布

发布链产出两个资产：

- `rhetsim-cli-<version>-<arch>.tar.gz`（模拟器二进制 + manifest），发布到
  `hetworld/rhetsim` 的 GitHub Release；
- `rhetsim-sdk-env-<version>.tar.gz`（env 定义、构建脚本、每实例配置摘要与
  外部资源引用），发布到 rhet-sim-dev-platform 的 Release。

`./run.sh test sdk-release --version 0.3.1 --instance riscv-virt --tag` 会重建并
启动实例、确定性打包两个资产、校验解包内容并创建 annotated tag。脚本不调用
`gh`；打包脚本的 `--dry-run-publish` 打印手动发布命令。

`rhetsim-software-dev-platform` 下载这两个资产，用同一套构建脚本搭出 SDK 开发
环境并发布场景 SDK。参见 [docs/sdk-spec.md](docs/sdk-spec.md) 和
[docs/release.md](docs/release.md)。

不要把大二进制提交进 git：通过 GitHub Releases 或软件平台的下载脚本分发。

## Claude 资产

- 提交规范和工作边界：[CLAUDE.md](CLAUDE.md)。
- 项目 skill：`.claude/skills/`（`bootstrap`、`build`、`run-debug`、`release`、
  `memory-sync`）。
- 项目知识库：[docs/memory/MEMORY.md](docs/memory/MEMORY.md)。

本机 Claude memory 目录软链到 `docs/memory/`，因此记忆更新会随仓库版本化。

## 许可证

Apache-2.0。Copyright 2026 OpenFunTech。RhetSim 在
[HetWorld 社区](https://github.com/hetworld) 中开发；见 [NOTICE](NOTICE)。
