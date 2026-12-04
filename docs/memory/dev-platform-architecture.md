---
name: dev-platform-architecture
description: 双仓库 RhetSim 平台架构：模拟器开发 vs 场景 SDK 分发；scenario/domain 模型、OBS/Yocto/固件后端路由、发布契约与激活条件
metadata:
  node_type: memory
  type: project
  originSessionId: e4bea1a5-f3ee-41f7-9ee4-07224a46e9f9
  modified: 2026-12-04T00:00:00.000Z
---

# 双仓库架构（2026-12-04 澄清）

## 结论

两个仓库的拆分成立，但第二个仓库是**场景 SDK / 产品分发层**，不是
“薄下载镜像”，也不是第二个模拟器开发仓库。

- `rhetsim-dev-platform`：开发模拟器。软件只作为**验证模拟器的夹具**
  （启动、回归、场景 smoke），不是长期面向客户的场景软件栈。
- `rhetsim-software-dev-platform`：模拟器发版后，按**应用场景**维护
  各自的软件栈，并发布对应版本的软件包。客户在这里选场景和版本，
  不碰模拟器源码。

## 职责边界

| 仓库 | 职责 | 不做什么 |
|---|---|---|
| `rhetsim-dev-platform` | 模拟器源码、构建、测试；核心 SDK 原语；模拟器 release + manifest/checksum/源码信息 | 不长期维护所有场景的客户软件栈 |
| `rhetsim-software-dev-platform` | 场景选择、场景软件栈、场景包、兼容矩阵、示例/文档、consumer CI | 不构建模拟器；不放模拟器源码；不手工拷贝产物 |

## 场景软件栈

| 场景 | 软件栈 / domain | 当前状态 |
|---|---|---|
| **DPU** | 外层 host 发行版（x86_64）+ 内层 RISC-V 发行版/最小镜像/bare-metal + 数据面固件；host 驱动/vDPA、virtio 服务 | 最成熟，第一个场景包候选 |
| **RISC-V virt** | OpenSBI/Linux、发行版或 Yocto 镜像、SDK | 成熟，第二个候选 |
| **VisionFive 2 / K230** | 板级 BSP、kernel/DTB、rootfs/发行版镜像、SDK | 参考平台已有 SoC 组合，板级待补 |
| **x86 KVM** | OVMF、发行版镜像、驱动/工具 | 部分镜像在平台外，先不做场景包 |
| **NPU** | firmware/KMD/UMD/runtime/编译器/算子 | 未就绪（P1） |
| **GPGPU** | host 驱动/runtime + 设备固件/kernel/RVV 工具链 | parked，独立立项 |

## 构建架构：编排层 + 后端

平台不是“OBS + Yocto 焊成一个系统”，而是**场景/domain 编排层**；
OBS/Yocto/固件构建是可替换的后端。

```text
场景 manifest（domains / OS / arch / 版本 pin）
        │
   backend router
   ├─ distro        → OBS-like：RPM/deb 仓库、元包、签名
   ├─ image         → Yocto-like：BSP layer、image、SDK
   └─ baremetal/RTOS → 固件构建
        │
   bundle / compose（repo + image + firmware + 示例 + manifest + 签名）
        │
   CLI / API / CI / 门户 / MCP
```

**场景按 domain 描述，而不是单一 profile**。DPU 示例：

```toml
[scenario.dpu]
domains = ["host-x86", "inner-riscv", "dataplane"]

[domain.host-x86]
arch = "x86_64"
os = "almalinux"        # distro -> RPM

[domain.inner-riscv]
arch = "riscv64"
os = "debian-riscv64"   # distro -> deb；也可 "yocto" / "baremetal"

[domain.dataplane]
arch = "riscv64"
os = "baremetal"        # 固件构建
```

**后端路由**：

| OS / 形态 | 后端 | 产物 |
|---|---|---|
| `distro`（AlmaLinux/Ubuntu/Debian RISC-V） | OBS-like | RPM/deb repo、元包、签名、依赖解析 |
| `image`（Yocto/Buildroot） | Yocto-like | BSP layer、image、SDK（toolchain/sysroot） |
| `baremetal` / `rtos` | 固件构建 | firmware binary、镜像 |
| `prebuilt` | artifact store | 外部发行版镜像/OVMF/模型 |

**平台层职责**：

| 层 | 职责 |
|---|---|
| 场景/domain 模型 | 声明每个 domain 的 arch、OS、软件栈、版本 pin |
| 后端路由 | 按 OS 选 OBS/Yocto/固件构建；统一日志、缓存、重试 |
| 组合/bundle | 把 repo、image、firmware、示例、manifest、签名组合成场景包 |
| 兼容矩阵 | 模拟器版本 × 场景 × domain × 软件栈版本 |
| 访问层 | CLI/API/CI/门户/MCP：触发构建、查询、下载、起环境 |
| 供应链 | 签名、SBOM、GPL 源码获取、可复现 |

## 发布契约

1. dev-platform 产出 **core SDK**：模拟器二进制、CLI、核心 firmware/
   kernel/DTB/rootfs、可选 toolchain/sysroot、`manifest.json`（组件版本、
   checksum、host 要求、许可证与源码获取方式）。
2. software-dev-platform 消费 core SDK，叠加场景软件栈，发布
   `rhetsim-sdk-<scenario>-<version>`。
3. 维护**兼容矩阵**：模拟器版本 × 场景 × 软件栈版本；每个场景包 pin
   模拟器版本与组件 commit。
4. 软件平台可以编译场景软件（驱动、runtime、kernel module），但
   **不构建模拟器**；模拟器只从 dev-platform release 来。
5. 大二进制不进 git：GitHub Releases / LFS / OCI；仓库只放清单、下载
   脚本、示例、文档。
6. GPL/LGPL 二进制随包提供源码获取信息。
7. consumer CI 在软件平台验证“下载 → 编译示例/模块 → 在模拟器上跑”；
   dev-platform 的集成测试也可以消费已发布的场景包，形成反馈闭环。
8. 场景包按 domain 组合：distro repo、image/SDK、firmware、示例、
   manifest；每个 domain 记录 arch、OS、版本、checksum。

## 构建落地（v0/v1/v2）

- **v0**：CI + 后端适配器（脚本/容器）。先把 DPU 的 host（RPM/deb）和
  inner（发行版或 Yocto）各跑通一次；不部署完整 OBS/Yocto。
- **v1**：distro 后端换成 OBS-like 服务，image 后端换成 Yocto；
  平台只做路由和组合；维护兼容矩阵与签名。
- **v2**：加 API/门户/多租户，支持“选场景 → 构建/下载 → 起环境”。
- 后端接口保持可替换：OBS、Yocto、Buildroot、CI 脚本都实现同一组
  `build/publish/query` 契约。

## 当前状态与激活条件

- `rhetsim-software-dev-platform` 远端仍是空仓库（无 ref）；现在不激活。
- **第一个场景包先做 DPU**（软件栈最成熟），其次 RISC-V virt；NPU 等
  P1 就绪；GPGPU parked。
- 激活触发条件（满足任一）：
  1. 外部 SDK 消费者不该拿到 dev-platform（或 dev-platform 保持内部）；
  2. SDK 需要独立发布节奏/权限；
  3. 多种场景包/渠道/变体；
  4. 客户或合作伙伴要求独立二进制 SDK 仓库。
- 激活时从单个 `scenarios/` 树开始，不要一开始就铺全部场景。

## 早期建议（保留）

- 发布契约自动化：dev-platform CI 产出 bundle + manifest；禁止手工拷贝。
- 大二进制走 Releases/LFS/OCI；仓库不放构建产物。
- GPL 合规：Linux/OpenSBI/BusyBox 等随包提供精确 commit/源码链接。
- SDK 范围尽早定：固定 Image + 用户态/initramfs + 内核模块，还是允许
  自定义内核；后者需要匹配的 headers、`.config`、`Module.symvers`。
- consumer-side CI 必须存在；发布包坏了要能被发现。
- 调试能力随 SDK 交付：UART log、`--trace`、`--no-jit`、`rhetsim-dbg`。
- 构建逻辑留在 dev-platform；软件平台只做“组合 + 分发”。

## 待定

- 场景包格式/manifest schema；
- 兼容矩阵由谁维护、放在哪个仓库；
- dev-platform 的验证夹具是否改为消费已发布场景包；
- 每个场景软件栈的 owner 与 CI；
- 两个仓库的公开/私有权限策略；
- 后端选型：OBS vs CI 自建、Yocto vs Buildroot；riscv64 worker 可用性；
- DPU 内层默认走发行版还是最小镜像；
- 后端 `build/publish/query` 接口的版本与测试。

## 相关

- [[platform-support-plan]] — 场景矩阵、P1 锚点与优先级
- [[simulator-platform-roadmap]] — P0/P1/P2 阶段
- [[p0-dev-plan]] — 当前执行计划
- [[strategy]] — parked 产品/商业策略
- [[hetero-riscv-soc]] — DPU 场景实现
