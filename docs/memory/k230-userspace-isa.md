---
name: k230-userspace-isa
description: "官方 CanMV Linux rootfs 用户态 ISA 缺口：ssh-keygen/sshd 的 th.srriw SIGILL、vsll 编码门误拒与 zimm5 移位立即数；用 --trace int 定位并修复"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-07T01:30:00+08:00
---

# 官方 rootfs 用户态 ISA 缺口（2026-12-06 闭环）

官方 CanMV-K230 v2.0 镜像的 Linux 小核在启动 ~73 s 时，
`ssh-keygen` 和 `sshd` 各因 `unhandled signal 4` 崩溃。内核打印的
`badaddr` 是故障指令字；用 `--trace int` 跑官方媒体负载，过滤
`cause=0x2` 且 `from=U` 的 trap，得到用户态实际执行到的全部非法指令。

## 定位方法

```bash
# 与 test k230-media 相同的启动参数，额外：
--trace int --trace-file /tmp/k230-int.log
# 汇总用户态非法指令：
grep 'cause=0x2' /tmp/k230-int.log | grep 'from=U'
```

修复前的唯一用户态非法指令（除内核 vlenb 懒使能）是：

| tval | 解码 | 结论 |
|---|---|---|
| `0x1503130b` | `th.srriw x6, x6, 16` | XTheadBb 未实现；ssh-keygen/sshd 各一次 |
| `0x968bb457` | `vsll.vi v8, v8, 23` | RVV 编码门误拒 `vsll` |
| `0xc22028f3` | `csrr a7, vlenb` | 内核懒使能 VS 后重试成功，不是缺口 |

Linux 日志（修复前）：

```
ssh-keygen[136]: unhandled signal 4 code 0x1 at ... in ssh-keygen
sshd[137]: unhandled signal 4 code 0x1 at ... in sshd
```

## 修复 1：th.srriw（XTheadBb）

- 编码：opcode `0x0B`（custom-0）、funct3=1、funct7=`0x0A`（bits31:26
  = `0b000101`，bit25=0），5 位 shamt 在 bits24:20。
- 语义：`rd = sext32(ror32(rs1[31:0], shamt))`，即 `roriw` 的 T-Head
  别名。原有 `execute_thead_alu` 只实现了 `th.srri`（6 位 shamt）；
  现在按 hi6 分开，srriw 额外检查 bit25 必须为 0。
- 单测用官方镜像里的原始字 `0x1503130b` 验证（shamt=16）。
- 修复后重跑官方镜像：Linux 日志不再出现 `unhandled signal 4`，
  ssh-keygen/sshd 正常启动。
- 副作用：ssh-keygen 以前在生成主机密钥时直接 SIGILL，现在真的开始
  生成（RSA/DSA/ECDSA/ED25519）。SD 镜像按内存副本挂载，guest 写入
  不落盘，所以每次启动都重算；14e9 步内能到登录提示，但官方
  RT-Smart 的 IPCM 握手要等 RT 侧发现线程轮询到 Linux 的 alive 位，
  12e9→14e9 的预算在 keygen 完成得太晚时不够。因此检查登录的三个
  平台测试（official-rt、rtos、media）改为启动预置主机密钥的派生
  镜像（`scripts/k230-sd-ssh-keys.sh`，只向 /etc/ssh 写入与首次启动
  同类的密钥，0600/root），保持 12e9 的快速路径；`k230-ai` 仍用原
  镜像并新增 `unhandled signal 4` 检查，覆盖真实 keygen 路径。见
  [[k230-official-rt]]。

## 修复 2：vsll 编码门（RVV）

`funct6 0x25` 同时承载 `vsll.vv/.vi/.vx`（funct3 0/3/4）和
`vmul.vv/.vx`（funct3 2/6）。`alu_encoding_supported` 曾写成
`0x24..=0x26 => funct3 2|6`，把整组 vsll 拒绝；旧测试还把
`0x25/f3=3` 误标成“vmul.vi 不存在”。修正为：

```rust
0x24 | 0x26 => matches!(funct3, 2 | 6),          // vmulhu / vmulhsu
0x25 => matches!(funct3, 0 | 2 | 3 | 4 | 6),     // vsll + vmul
```

## 修复 3：移位立即数是 zimm5

`vsll.vi/vsrl.vi/vsra.vi` 的 5 位立即数是**零扩展**（zimm5），而通用
VI 操作数路径按 simm5 符号扩展。对 SEW≤32 掩码后恰好等价，但 SEW=64
时 imm≥16 会把 bit5 也置 1：`vsll.vi ...,23` 实际按 55 移位。修复在
通用循环里为移位臂单独取 `(raw>>15)&0x1F`；官方 rootfs 的
`vsll.vi v8, v8, 23` 现在按 23 移位。单测覆盖 vsll 三种形式、
SEW=64 的 vsll/vsrl/vsra.vi 和该原始字。

## 验证与保留

- CPU 单测 176 项（新增 th.srriw 与移位测试），clippy `-D warnings`
  干净。
- `k230-official-rt` 新增回归检查：Linux 日志出现 `unhandled signal 4`
  即失败。
- 修复后重测两路 RVV census：AI 21 HIT/0 TRAP、official 17 HIT/0 TRAP，
  SHA 与冻结基线逐字节一致（`vsll.vi` 出现在媒体负载的用户态路径，
  不在 census 覆盖的 AI/official-rt 两个负载内）。
- 预置主机密钥的派生镜像下，`k230-official-rt` 以 12e9 步 PASS：
  Linux 登录、`<ipcm> phys 0x180000` 握手、demo、无 `unhandled
  signal 4` 全部通过，census 仍是同一 SHA（`989392f3…135a70`）。
- 保留：`disp_domain power on fail` 属于电源域/时钟建模缺口（另立
  任务）；rootfs 里未执行到的二进制可能还有 XThead 指令，静态扫描受
  .text 中数据噪声影响，后续可用动态 trace + 覆盖率扩展。
EOF
grep -c "" /home/leo/leo/workspace/rhetsim-dev-platform/docs/memory/k230-userspace-isa.md