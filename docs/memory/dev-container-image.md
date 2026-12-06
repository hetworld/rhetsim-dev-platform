---
name: dev-container-image
description: "P4 OCI/devcontainer 镜像：containers/Containerfile 基于 Ubuntu 22.04 + Rust 1.100.1，装好 libslirp/dtc/交叉工具链；./run.sh container build|run、./run.sh test container；本机无 docker/podman，镜像构建由 CI 工作流验证"
metadata:
  node_type: memory
  type: project
---

# 开发容器镜像（P4，2026-12-07）

## 结论

新增可选的稳定宿主镜像，目标是让 SDK/CI 不再依赖宿主手工前置
（`/tmp/libslirp-prefix`、user-local dtc、glibc 版本）：

- `containers/Containerfile`：`ubuntu:22.04`，apt 安装 libslirp-dev、
  libglib2.0-dev、device-tree-compiler、gcc/binutils-riscv64-linux-gnu、
  flex/bison、libssl/libelf、tmux、scons、shellcheck、Spike 的 boost 依赖；
  rustup 固定工具链 **1.100.1** + rustfmt/clippy。镜像不含仓库、凭据、
  K230 SD 镜像或 x86 发行版镜像。
- 构建期用 `--build-arg USER_UID/USER_GID`（脚本默认取当前用户），
  `/usr/local/rustup` 与 `/usr/local/cargo` chown 给该用户，bind mount 的
  `workspace/` 可写。
- `.dockerignore` 排除 `repos/`、`workspace/`、`.git/`；镜像完全由
  apt/rustup 构建，不需要构建上下文内容。
- glibc 基线为 22.04 的 2.35；发布/CI 二进制以此为准。

## 用法

```bash
./run.sh container build [--tag IMAGE] [--rust-toolchain VERSION]
./run.sh container [--kvm] [--] [COMMAND...]   # 挂载仓库到
                                               # /workspaces/rhetsim-dev-platform
./run.sh test container [--no-build] [--with-build]
```

- `container-run.sh` 透传 `SSH_AUTH_SOCK`；`--kvm` 传 `/dev/kvm` 并加入
  宿主 kvm 组（x86 实例需要）。
- 冒烟门禁检查：无 `PKG_CONFIG_PATH` 时 `./run.sh check-host`、rustc/cargo/
  rustfmt/clippy、slirp/dtc/tmux/glibc 版本；无 docker/podman 时打印 skip
  并退出 0；日志在 `workspace/logs/container-test.log`。
- `.devcontainer/devcontainer.json` 用同一 Containerfile，`remoteUser=dev`，
  `updateRemoteUserUID`；没有 SSH agent 时把 GitHub SSH URL 改写为 HTTPS
  便于 `./run.sh fetch`。KVM 默认不传（Docker Desktop 无 `/dev/kvm`）。
- `.github/workflows/container.yml` 在 push/PR 构建镜像并跑冒烟门禁；`main`
  上还用 `GITHUB_TOKEN`（`packages: write`）发布
  `ghcr.io/hetworld/rhetsim-dev-platform:latest` 与 `:sha-<short>`。GHCR
  package 需在 GitHub 设置里改为 public，外部无凭据才能拉取；同仓库
  workflow 可用 `GITHUB_TOKEN` 登录拉私有包。
- `boot-matrix` 与 `mttcg` 已改为 `container:` 使用该镜像（`--user root`、
  `GITHUB_TOKEN` credentials），删除了每轮的 apt 安装和 rustup 步骤。
  `build`/`hetero-uapi` 仍留在宿主 runner 上，保持一个不依赖镜像的独立
  信号。
- 镜像内构建并安装软浮点 musl 工具链到 `/opt/rhetsim/toolchain`，并设置
  `NPU_CC`；默认构建因此包含 NPU overlay，boot-matrix golden 的 NPU 标记
  在 CI 中也能匹配。宿主没有该工具链时仍会 warning + 跳过 overlay。
- 容器 job 的 `run` 步骤默认使用镜像的 `sh`（dash）；不要写
  `set -o pipefail`，否则会在构建开始前 exit 2。

## 验证状态

- CI 验证：2026-12-07 的 `container` 工作流（run 47685298136，commit
  `6a5e01c`）构建并发布了含 musl 工具链的镜像；此前的 run 47679113365
  （`51bdb4e`）验证了基础镜像和冒烟门禁。本机仍无 docker/podman，无法本地
  重建镜像。
- 镜像工具链层首次构建暴露了两个问题：`gcc-12-source` 的干净图层没有
  `sysroot/bin/`，以及 musl 源优先走 GitHub 可达的 `musl.libc.org`
  （阿里云兜底）。修复后工具链构建通过（`6a5e01c`）。
- 接下来用新 `:latest` 重跑 boot-matrix，验证 custom golden 的 NPU 标记。
- 静态验证：新增脚本 `bash -n`、devcontainer JSON 解析、`run.sh container
  build --dry-run`、`./run.sh test container` 的 skip 路径；Containerfile
  中全部 apt 包名在 Ubuntu 22.04（本机 `apt-cache policy`）存在。
- 首次 CI（run 47678816724）暴露冒烟脚本 `ldd | head` 在 `pipefail` 下的
  SIGPIPE（exit 141）；改为 `sed -n '1p'` 后通过（`51bdb4e`）。

## 与宿主前置的关系

直接宿主构建仍可用 [[x86-kvm-dpu-host-prereqs]] 的 user-local recipes；
容器路径优先，因为它把这些前置固化且可复现。相关：[[sdk-release-chain]]。
