---
name: em-1-k230-domains
description: F1.13 EM-1：K230 soc/little/big 域契约、声明式 IPCM Channel、EM-1 adapter 折叠与双 UART batch 测试
metadata:
  type: project
---

# EM-1 K230 域表达（F1.13，2026-12-09）

EM-1 把 canmv-k230 从“单一 flat RISC-V 机器 + CLI 资产参数”提升为
Domain/ExecutionScope/Boundary/Power 契约表达；与 DC-1 相同，用
adapter-first 折叠回现有双核机器，不重写 CPU/CLINT/PLIC/IPCM 设备。

## 契约映射

```text
Domain(root)          soc：全部 K230 units/buses（DRAM/CLINT/PLIC/…）
Domain(little)        Local(Deterministic)：C908 小核 + Linux
  [domains.boot]      fw_jump.bin / Image / initramfs.cpio / k230.dtb
Domain(big)           Local(Deterministic)：C908-V 大核 + RT-Smart
  [domains.boot]      big-core-fw_payload.bin @ 0x200000
Boundary(ipcm0)       Channel, declarative = true, little ↔ big
PowerGrant(ipcm0 a)   little → big, actions = ["off", "on"]（仅声明）
IrqRoute              仍由机器内 CLINT/PLIC local_core_view 承载
```

- v2 schema 要求根域 id 为 `root`；这里 root 同时承担契约里的 `soc`
  角色：K230 的 DRAM、CLINT、PLIC、外设和 CPU 都只属于这一个机器。
- little/big 是**执行域**，不是独立机器：它们不能声明 units/buses，
  boot 资产只描述各自镜像。`execution = { local = "deterministic" }`
  让 `--list-domains`/`--list-scopes` 显示两个独立 scope。
- IPCM 用**声明式 Channel**：`kind = "channel"` + `declarative = true`。
  它只宣称 `sync + power_control`（关系、生命周期、电源状态），不声称
  address_window/shared_state/irq_route 数据面；vendor IPCM 共享区
  （0x100000/0x180000/0x1fd000）与 mailbox（PLIC 109–112）仍由设备
  模型和 guest SDK 使用。声明式 channel 的 side 不接受 bus/irq/irq_sink，
  也不生成 side view。
- `[[power_grants]]` 表达 little 对 big 的电源授权；本轮只做声明与
  `--list-power` 可见，不把 big 域接到 RunGate。

## Manifest 生成

`scripts/tests/em-1.sh` 从构建出的 `bin/platform.toml` 执行
`--print-expanded`，删除 flat manifest 的顶层 `[boot]`（其 dtb 路径指向
源码树），再追加 little/big、ipcm0 和 grant。生成的
`bin/em-1.toml` 与 boot 资产同目录，因此 little/big 的 boot 路径都是
manifest 相对路径。

## Adapter 折叠

`tools/rhetsim-cli/src/em1_adapter.rs`：

- 触发条件：存在恰一个 little↔big 的声明式 channel（side a=little、
  side b=big）；否则文档原样返回。一旦命中，其余形状全部校验，缺
  little/big boot、带 units、缺 grant、root/顶层已有 boot 都报错，
  避免静默启动错误拓扑。
- 运行时克隆：`root.boot = little.boot`；清空 little/big 的 boot；
  把两者 execution 改为 `Passive`；保留声明式 channel 与 power grant。
  因此 boot path 的 `boot asset plan` 显示 3 个域，其中两个 passive
  child（realized, not executed），root 用 little 的 Linux 资产。
- `Em1Binding { little, big, boundary_id, big_firmware, big_addr }`：
  `boot_riscv_linux` 从 binding 取得大核固件（manifest 相对路径已按
  manifest 目录解析）和加载地址。显式 `--big-core-firmware` /
  `--big-core-addr` 仍优先。
- DTB CPU 数检查与 `local_core_view` 门控改用“解析后的 big firmware
  是否存在”，所以没有 CLI 资产参数时 EM-1 也能正确加载大核并开启
  per-core CLINT/PLIC 视图。
- 日志：`EM-1 adapter: little=little big=big boundary=ipcm0
  big-core-firmware=… @ 0x00200000`；loader 打印 `Big core … bytes`。

## 测试

`./run.sh test em-1 canmv-k230`：

1. 生成 manifest；
2. 预检：`Domains (3)`、little/big `local(deterministic)` 且 units=0、
   `ipcm0 kind=channel owner=platform caps=sync,power_control
   declarative=true`、两侧 `window=-`、`ipcm0 side a -> big
   actions=off,on`；
3. 直接调用 CLI（不经 instance-run，避免它注入 `--firmware` 等）：
   `--batch --no-init-early-stop --steps 2000000000 --uart-log
   <linux> --aux-uart-log <rt> --log-file <sim>`；
4. 门槛：UART0 `Linux version` + `RHETSIM_INIT_OK`；UART3 `msh />`；
   sim 日志有 `EM-1 adapter:`、`Big core`、`passive child domains: 2`、
   `boundaries: 1 (0 root side views)`、`Boot SUCCESS`。
   `Canaan K230 big core (RT-Smart)` / `RT-SMART Hello RISC-V` 只作诊断。

`--no-init-early-stop`（F1.13 CLI 小功能）让 batch 不在 root
`RHETSIM_INIT_OK` 处提前 break，否则 UART3 的 `msh />` 会被截断。
实测整轮 2B steps 约 23s wall。

## 限制

- 大核电源门控/RunGate 未接；grant 只表达。IPCM 数据面仍是 vendor
  设备，不是真实 Channel 数据面。
- 运行时 little/big 被 adapter 折叠为 Passive；Local scope 只存在于
  authored 文档与预检输出，不是两个独立执行机器。
- root 承担 `soc` 角色是 v2 root id 约束下的妥协；不要把 little/big
  当作可加 devices 的容器。

## 提交

- rhet-sim：F1.13.1 `0bd1876`（声明式 Channel）、F1.13.2 `e2667b8`
  （EM-1 adapter/boot）。
- dev-platform：`test(em-1): boot K230 through the domain contract`。

相关：[[dc-1-x86-dpu]]、[[manifest-authoring-model]]、
[[k230-dual-console]]、[[active-child-boot]]。
