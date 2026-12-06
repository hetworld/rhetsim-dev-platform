---
name: k230-dual-console
description: "canmv-k230 默认加载小核 Linux + 大核自建 RT-Smart，交互式 start 打开 tmux 双 console（UART3 经 FIFO 可输入）；SiFive finisher 迁到 0x91200000 使 guest poweroff/reboot 生效；--no-big-core 保留 K1 小核 stub"
metadata:
  node_type: memory
  type: project
---

# K230 大小核与双 console（2026-12-07）

## 行为

- `./run.sh build canmv-k230` 除小核 OpenSBI/kernel/initramfs 外，还会用
  `scripts/build-k230-rt-smart.sh` 构建自建大核 RT-Smart 固件，并 stage 为
  `workspace/instances/canmv-k230/bin/big-core-fw_payload.bin`（runtime
  manifest 记录其 build id）。
- `env/instances/canmv-k230/instance.toml [run] big_core =
  "big-core-fw_payload.bin"`；platform boot 时 `instance-run.sh` 自动追加
  `--big-core-firmware <ws>/bin/big-core-fw_payload.bin`。显式传入
  `--big-core-firmware` 时以显式值为准；`--no-big-core` 抑制默认值。
- 交互式 `./run.sh start canmv-k230`（tty、非 `--batch`、`RHETSIM_NO_TMUX` 未置位）
  会 exec `scripts/instance-k230-tmux.sh`：
  - 左 pane：CPU0 Linux，UART0，可交互；
  - 右 pane：CPU1 RT-Smart 的 UART3，可交互；输出 tail
    `logs/big-core-uart.log`，键盘经 `run/big-core-uart.in` FIFO 送入
    aux UART；
  - pane 标题 `Linux (UART0)` / `RT-Smart (UART3)`。
- `--batch` 或非 tty 时不开 tmux，但大核固件仍会自动加载；UART3 输出需要
  显式 `--aux-uart-log <path>`。

## Poweroff / reboot

K230 的 DTB 自带 `test@100000`（syscon）与 `/poweroff`、`/reboot` 节点，
但 0x100000 在 DRAM 里是 IPCM 共享窗口，CLI 不能在该地址映射 SiFive test
finisher。rhetsim `86d8f7f` 起：当 manifest 占用 0x100000 时，CLI 把
finisher 搬到 **0x91200000**（K230 外设区空洞，PUF 0x91210000 之下），并在
启动时把 DTB 的 `test@...` 节点 `reg` 重定位过去；`/poweroff`、`/reboot`
的 phandle 不变。OpenSBI generic 由此注册 SBI SRST，Linux 的
`poweroff -f` 会走到 finisher，模拟器输出 `guest poweroff requested` 并以
0 退出。

- Linux 日志里的 `syscon-poweroff: probe of poweroff failed with error -16`
  是正常的：`pm_power_off` 已被 `sbi_srst_power_off` 占用，实际关机走
  SBI SRST。
- riscv-virt 的 0x100000 没有被占用，finisher 仍在原地址；行为不变。
- 已实测：K1（`--no-big-core`）与默认双核启动都能 poweroff；boot layout
  打印 `TEST @ 0x91200000 (poweroff/reboot (relocated syscon))`。

## 验证

```bash
PKG_CONFIG_PATH=/tmp/libslirp-prefix/lib ./run.sh build canmv-k230
./run.sh start canmv-k230 --batch --steps 300000000 \
  --uart-log /tmp/u0.log --aux-uart-log /tmp/u3.log
# u0: Linux + RHETSIM_INIT_OK; u3: "Canaan K230 big core (RT-Smart)" + msh
./run.sh test k230 --no-build      # K1：CPU1 保持小核 stub
```

tmux 实测（非 tty 直接跑脚本会 attach 失败，但会话保留）：

```bash
./scripts/instance-k230-tmux.sh canmv-k230 --platform
tmux capture-pane -p -t rhetsim-canmv-k230:0.0   # Linux shell
# 向右侧 RT-Smart 控制台输入，RT-Thread msh 会回显并执行
tmux send-keys -t rhetsim-canmv-k230:0.1 'help' Enter
grep -a "RT-Thread shell commands" \
  workspace/instances/canmv-k230/logs/big-core-uart.log

# 自动化门禁（detached 会话 + 自定义 aux log/FIFO）
./run.sh test k230-console --no-build
```

`k230-console` 门禁用 `RHETSIM_TMUX_SESSION` 建立独立会话、以
`RHETSIM_TMUX_DETACH=1` 跳过 attach，传入自定义 `--aux-uart-log` 与
`--aux-uart-input-fifo`，等待 msh、`send-keys help`，断言回显和
`RT-Thread shell commands`，并校验默认 `logs/big-core-uart.log` 未被修改
（启动器现在会从参数中提取自定义路径，左右窗格共用）。

## 注意

- K1 测试（`scripts/tests/k230.sh`）显式传 `--no-big-core`，保持“CPU1 停在
  小核 OpenSBI”的原语义。
- K2b/official/AI/media/probe 测试都显式传 `--big-core-firmware`，不会被
  默认值重复覆盖。
- 右 pane 输入：模拟器新增 `--aux-uart-input-fifo <fifo>`（须配合
  `--aux-uart-log`，否则 aux UART 不会实例化）；reader 线程把 FIFO 字节
  `push_input` 到当前 boot 的 aux UART，reboot 时 slot 更新。tmux 右 pane
  运行 `scripts/uart-relay.py`（原 x86-inner-uart-relay.py 泛化），把 pane
  的原始按键写入 FIFO，同时 tail 日志。`--aux-uart-input` 仍是启动时一次性
  读入。实测输入 `help` 后 RT-Thread 回显并打印 `RT-Thread shell commands`。
- 大核固件构建失败时 build-all 只告警，不阻塞小核构建；此时 start 会告警并
  退回单核。
