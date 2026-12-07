---
name: new-host-bootstrap
description: Archived new-host onboarding checklist: bootstrap, fetch, build, boot verification, and the A1 simulator worktree workflow
status: archived
metadata:
  type: reference
---

# New-host bootstrap checklist

> Archived from the repository root `new.md` on 2026-12-07.
> Active plan: `docs/architecture-work-plan.md`.

## 1. Clone and host check

```bash
git clone git@github.com:hetworld/rhetsim-dev-platform.git
cd rhetsim-dev-platform
./run.sh check-host
```

需要：Rust >=1.78、libslirp-dev、libglib2.0-dev、dtc、
riscv64-linux-gnu-{gcc,ar,objcopy,nm}、python3、cpio 等。

## 2. Fetch pinned sources

```bash
./run.sh fetch
./run.sh verify-lock
```

需要 GitHub 权限/SSH key。

## 3. Build and verify the default boot

```bash
./run.sh create riscv-virt
./run.sh build riscv-virt
./run.sh test boot riscv-virt
```

通过标准：UART 出现 `Linux version` 和 `RHETSIM_INIT_OK`。

## 4. x86-KVM (optional)

- x86_64 主机 + `/dev/kvm`；如果是虚拟机，需要 nested virtualization；
- `./run.sh test x86`、`./run.sh build x86-kvm-dpu`。

## 5. Container alternative

没有 Docker/Podman 的话，用宿主依赖；有的话可以用容器镜像：

```bash
./run.sh container build
./run.sh container
```

## 6. Start A1 simulator work

Design docs:

- `docs/architecture-work-plan.md`（A0–A7）
- `docs/domain-execution-boundary-contract.md`
- `docs/heterogeneous-soc-coverage.md`
- `docs/vision.md`

模拟器代码在实例 worktree 里改，不要编辑 `repos/`：

```bash
cd workspace/instances/riscv-virt/src/rhetsim

# 从 pinned commit 或最新 dev 建任务分支（A1）
git switch -c a1-component-model

cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace

# 回到平台侧验证
cd -
./run.sh test sim
./run.sh build riscv-virt
./run.sh test boot riscv-virt
```

如果从最新 `dev` 而不是 pin 开始，按 git-workflow：

```bash
cd workspace/instances/riscv-virt/src/rhetsim
git fetch origin
git switch dev
git pull --ff-only
git switch -c a1-component-model
```

任务落地后，用 `./run.sh pin rhetsim <commit>` 更新 `env/versions.toml`。

## 7. First-day order

1. `check-host` → `fetch` → `create` → `build` → `test boot`，确认新主机能跑通默认平台。
2. 打开 `docs/architecture-work-plan.md`，从 **A1** 开始：
   - `Component`/`ComponentClass`；
   - 自注册 + scoped registry；
   - 强类型配置；
   - Manifest 作者面 → 展开面；
   - 先迁 UART + NPU。
3. A1 接口稳定后再并行启动 A2（Domain/ExecutionScope/Boundary）。

## 8. Notes

- 不要跨主机复用 `repos/` 和 `workspace/` 的假设：它们都是 gitignored 的
  本地构建缓存。同架构同路径可以拷贝省时间，否则重新 fetch/rebuild。
- Claude 的 memory 符号链接是主机本地的：`docs/memory/` 已提交，内容不会丢；
  如果新主机上希望自动加载，按 `.claude/skills/memory-sync/SKILL.md` 重建
  symlink。

一句话：可以直接按计划开工，但先花半小时把新主机 bootstrap 和默认启动跑通，
再进 A1。
