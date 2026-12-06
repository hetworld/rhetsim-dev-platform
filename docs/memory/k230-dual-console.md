---
name: k230-dual-console
description: "canmv-k230 默认加载小核 Linux + 大核自建 RT-Smart，交互式 start 打开 tmux 双 console（UART0 Linux 可交互，UART3 RT-Smart 只读日志）；--no-big-core 保留 K1 小核 stub"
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
  - 右 pane：CPU1 RT-Smart 的 UART3 日志（`logs/big-core-uart.log`，只读 tail）；
  - pane 标题 `Linux (UART0)` / `RT-Smart (UART3)`。
- `--batch` 或非 tty 时不开 tmux，但大核固件仍会自动加载；UART3 输出需要
  显式 `--aux-uart-log <path>`。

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
tmux capture-pane -p -t rhetsim-canmv-k230:0.1   # RT-Smart msh
```

## 注意

- K1 测试（`scripts/tests/k230.sh`）显式传 `--no-big-core`，保持“CPU1 停在
  小核 OpenSBI”的原语义。
- K2b/official/AI/media/probe 测试都显式传 `--big-core-firmware`，不会被
  默认值重复覆盖。
- 右 pane 只读：`--aux-uart-input` 在 CLI 启动时一次性读入，不是流式输入；
  RT-Smart 的交互输入暂未接通。
- 大核固件构建失败时 build-all 只告警，不阻塞小核构建；此时 start 会告警并
  退回单核。
