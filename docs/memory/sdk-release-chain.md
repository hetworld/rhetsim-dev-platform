---
name: sdk-release-chain
description: "SDK 0.3.0 两仓发布链：dev-platform 发布 rhetsim-cli 与 rhetsim-sdk-env 资产并打 v0.3.0 tag；software-dev-platform 消费资产、按 env 构建开发环境、发布 rhet-sim-<instance>-env<env>-sdk-<scenario>-v<sdk> 场景 SDK"
metadata:
  node_type: memory
  type: project
---

# SDK 0.3.0 两仓发布链（2026-12-06）

## 结论

`rhetsim-dev-platform` 不再发布完整 SDK，只发布两个资产并打源码 tag：

- `rhetsim-cli-0.3.0-x86_64.tar.gz` → `hetworld/rhetsim` Release
  `v0.3.0`（sha256 `098fa71a…d04aced`，rhetsim `34ed7ad`，
  build id `f38f2b344978ab4b`）；
- `rhetsim-sdk-env-0.3.0.tar.gz` → rhet-sim-dev-platform Release
  `v0.3.0`（sha256 `11a25ca9…da9c496`，dev-platform `9293fc4`）。

dev-platform tag `v0.3.0` 打在 `9293fc4`；release gate digest
`fnv1a64:02a13c30f754b592`。实际 `gh release create` 未执行（本机
未登录 gh），打包脚本只做 dry-run。

`rhetsim-software-dev-platform`（本地
`/home/leo/leo/workspace/rhetsim-software-dev-platform`）消费两个资产：
校验并解包 → 用 env 自带脚本构建开发环境（模拟器用下载的二进制，
`RHETSIM_CLI`）→ 编译并启动 `hello` 场景 → 打包场景 SDK
`rhetsim-riscv-virt-env0.3.0-sdk-hello-v0.0.1.tar.gz`（sha256
`4317dbf4…0489ed`）→ dry-run 发布。本地闭环 digest
`fnv1a64:ab867a653f8d0922`，所有步骤 passed；SDK 包两次打包字节一致。

## dev-platform 资产内容

**CLI**：`rhetsim-cli` + README + manifest（commit/build id、host
arch/glibc/runtime deps、artifact checksums、license、source）。

**env**：
- `env/` 全部实例定义（riscv-virt、riscv-virt-advanced、canmv-k230、
  x86-kvm、x86-kvm-dpu；instances/configs/patches/sdk.toml/versions.toml）；
- `scripts/`（去掉 `tests/` 与已迁移的 package/publish 脚本）、`tools/`、
  `software/npu/`（默认构建的 KMD overlay 源）、`platforms/reference/`
  （rhetsim 参考 manifest/DTB，custom profile 构建需要）；
- `run.sh`；manifest 记录组件 pins、每个实例的 config digest 与外部资源
  引用 + sha256（x86 镜像/OVMF、advanced 的 ubuntu 镜像/vmlinuz；镜像与
  固件不打进包）；
- 不发布 `workspace/instances/*/config`（由 `./run.sh create` 从
  `env/instances/` 动态生成）。

## 关键机制

- `scripts/build-all.sh` 支持 `RHETSIM_CLI`（跳过模拟器构建）与
  `RHETSIM_CLI_BUILD_ID`；software 仓库还设置 `RHETSIM_SRC=<env 根>`，
  让参考 platform 文件无需模拟器源码。
- release gate `./run.sh test sdk-release --version 0.3.0 --instance
  riscv-virt --tag`：干净树 → verify-lock → 用 pin 源重建 → boot →
  两个资产各打包两次并 `cmp` → 解包校验（manifest/artifact/instances/
  资源/owner/mode）→ provenance（CLI commit=pin，env commit=HEAD）→
  发布 dry-run → annotated tag → JSON/MD evidence。
- 确定性打包：`SOURCE_DATE_EPOCH`（默认产出 commit 时间）、tar 排序/
  owner 0/mtime 固定/`gzip -n`、文件 mode 644/755。
- 外部实例资源只发布引用与 checksum；`workspace/instances` 的物化配置
  不发布。

## 踩过的坑

- 实例 `workspace/instances/<name>/src/rhetsim` worktree 会落后于 pin，
  build-all 优先用它；gate 必须 `RHETSIM_SRC=repos/rhetsim`，否则
  provenance 拒绝过期模拟器（本次先构建出 dd9cd5b 失败）。
- custom profile 构建仍读 rhetsim 的 `platforms/reference/.../soc/*.dtb`；
  env 资产必须带 `platforms/reference`。
- 默认内核 `CONFIG_MODULES=y`，build-all 会 overlay `software/npu`；
  env 资产必须带该目录，否则软件仓库构建失败。
- `scripts/lib/release_pack.sh` 的 epoch 在无 HEAD 的新仓库上会返回空，
  已加 fallback 到当前时间。
- SDK 命名：`rhetsim-<instance>-env<env-version>-sdk-<scenario>-v<sdk-version>`；
  software release tag 按场景：`riscv-virt-sdk-hello-v0.0.1`。

## 验证

```bash
# dev-platform
./run.sh test sdk-release --version 0.3.0 --instance riscv-virt --tag
# software
cd /home/leo/leo/workspace/rhetsim-software-dev-platform
./scripts/tests/local-loop.sh --refresh \
  --rhetsim-tarball .../workspace/dist/releases/rhetsim-cli-0.3.0-x86_64.tar.gz \
  --env-tarball .../workspace/dist/releases/rhetsim-sdk-env-0.3.0.tar.gz
```

## 标签后验证重跑（2026-12-07）

release gate 新增 `--allow-existing-tag`（platform `7570c6b`）：当
`v<version>` 已指向原始发布提交时，允许在新 HEAD 上做验证重跑；标签仍须
是 annotated，`--tag` 与之互斥，发布 dry-run 步骤按设计跳过，报告记录
`validation_only` 与原 tag commit。

在 rhetsim `ba31144` / platform `7570c6b` 上运行：

```bash
./run.sh test sdk-release --version 0.3.0 --allow-existing-tag
```

结果 `passed`，10 步全过，digest `fnv1a64:2f334a0ca435376c`。新资产：

- CLI `rhetsim-cli-0.3.0-x86_64.tar.gz` sha
  `a669d0517bd7dbc389d331922db173ab8455c00ddfddf4938641ddf693048e3e`，
  build id `b6267345e64b77d2`，rhetsim commit `ba31144`；
- env `rhetsim-sdk-env-0.3.0.tar.gz` sha
  `8bc929be21d4bb4fb012c0937ee67721b0f221a9f779f659b2e6b717e7894d18`，
  dev-platform commit `7570c6b`。

这些资产与 `v0.3.0` 标签不配套，只用于验证 CLI 阶段 2 后发布链仍可用，
不能发布到该 tag。真实发布仍需用户 `gh auth login`。

输出隔离：验证重跑的资产写入
`workspace/dist/releases/validation-<platform-commit>/`，不再使用正式
`releases/` 目录（首次验证重跑发生在隔离修复之前，曾覆盖正式目录；发布
0.3.0 前需从 `v0.3.0` 树重新生成标签资产）。隔离修复后复跑
（platform `d4116e9`）：`result: passed`，digest
`fnv1a64:c67178b3a9c390cf`，输出在 `validation-d4116e93044d/`；运行前后
正式目录两个归档的 SHA-256 完全不变。

## 非目标/后续

- 未 push 两个仓库，未执行 `gh release create`；发布需要用户 `gh auth login`。
- P4：CI 自动打包、远端 software 仓库的 consumer CI；OCI/devcontainer 镜像
  已加入（`docs/container.md`，本机无 docker/podman，由 `container.yml`
  首次构建验证）。
- 后续场景：在 software 仓库加 scenario 源与构建，复用同一 env。

相关：[[dev-platform-architecture]]、[[dev-platform-layout]]、
[[k230-modeling-plan]]。
