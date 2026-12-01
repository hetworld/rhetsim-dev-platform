---
name: hetero-soc-instance
description: "x86-hetero-soc dev-platform instance: design, scenarios, tmux two-console UX, inner UART keyboard input, validation and commit map"
metadata:
  type: project
---

# x86-hetero-soc dev-platform instance

Status (2026-12-01): implemented, verified and pushed.

- rhetsim `dev` = `origin/dev` = `b2a1092`; pin = `b2a1092`.
- dev-platform `origin/main` = `221718f`.
- Scenario suite `virtio`, `inner`, `vdpa` passes; M5-A baremetal is
  manual-only by design.
- Design archived here; device/protocol details stay in
  [[hetero-riscv-soc]] and [[x86-kvm]].

## Why an instance

The heterogeneous SoC used to be launched by hand: a cached host bzImage,
a smoke-only ext4 rootfs, and a long list of `--riscv-soc-*` flags. The
instance makes it a reproducible platform object:

- `env/instances/x86-hetero-soc/` is the committed definition;
- `./run.sh create x86-hetero-soc` materializes it under
  `workspace/instances/x86-hetero-soc/` (config, `src/rhetsim` worktree,
  `bin/`, `logs/`, `run/`);
- `./run.sh build` produces the simulator, host bzImage, BusyBox ext4
  rootfs, M5-D inner bundle and scenario manifests;
- `./run.sh start` runs the full system.

## Commands

```bash
./run.sh create x86-hetero-soc
./run.sh build  x86-hetero-soc
./run.sh start  x86-hetero-soc                 # tmux split, interactive
./run.sh start  x86-hetero-soc --scenario vdpa # one automated scenario
./run.sh test   hetero-soc x86-hetero-soc      # virtio/inner/vdpa regression
```

`--scenario` selects `shell`, `virtio`, `inner`, `vdpa` or `baremetal`;
`--batch` disables tmux and writes the console to
`logs/<run-id>/uart.log`.

## Two-console tmux UX

`start` opens a tmux session with:

- left pane: the outer x86 Linux console (COM1 kernel log + dash shell);
- right pane: the inner RISC-V Linux UART, with keyboard input;
- pane titles `outer Linux` / `inner RISC-V`, status hints for
  `C-b Left/Right`, `C-b q` and `C-b d`.

The outer shell is `dash` staged into the rootfs. BusyBox ash queried the
terminal cursor position and tmux's late CPR response was echoed as
`ESC[..R` garbage after every Enter; dash avoids the query. BusyBox applet
links are installed at boot so `ls`, `dd`, `insmod`, `/usr/sbin/vdpa` etc.
work. The remaining `can't access tty; job control turned off` message is
cosmetic (no controlling tty on hvc0).

## Inner UART keyboard input

The inner UART was output-only. The current path is:

1. `scripts/x86-inner-uart-relay.py` runs in the right pane, tails
   `logs/inner-uart.log`, and reads raw keyboard bytes;
2. the relay writes the bytes to `run/inner-uart.in` (a FIFO);
3. the simulator option `--inner-uart-input <fifo>` (manifest
   `riscv_soc_inner_uart_input`) starts a thread that opens the FIFO with
   `O_NONBLOCK` and calls the inner 16550's `push_input`;
4. the UART raises its PLIC line and wakes parked harts, so the inner
   Linux console executes the command and writes its output to the UART
   log, which the relay displays in the same pane.

Verified with `echo final-inner` → `final-inner` and `uname -m` →
`riscv64`. The outer virtio-console input path is unchanged.

## Scenarios

| Scenario | Topology |
|---|---|
| `shell` | M5-E2 topology + interactive outer shell (default) |
| `virtio` | M5-C endpoint virtio-blk (host backend) |
| `inner` | M5-D inner Linux virtio service |
| `vdpa` | M5-E2 host Linux vDPA (`vp_vdpa` + `virtio_vdpa`) |
| `baremetal` | M5-A bare-metal dataplane (manual only) |

The automated suite asserts the 64 KiB vda→vdb readback plus the inner
`M5D_SERVICE_READY`/`M5D_SERVICE_CMD` markers. The baremetal scenario is
not part of the suite because it is not a full-system environment.

## Files

- `env/instances/x86-hetero-soc/instance.toml` (`[machine] type =
  "x86-kvm"`), `init.sh`, `scenarios/*.toml`, `README.md`;
- `scripts/build-x86-instance.sh`, `scripts/build-x86-rootfs.sh`,
  `scripts/lib/x86.sh` (host bzImage resolution), `scripts/lib/tmux.sh`;
- `scripts/instance-x86-tmux.sh`, `scripts/x86-inner-uart-relay.py`,
  `scripts/install-tmux-local.sh`;
- `scripts/tests/hetero-soc.sh`, wired as `./run.sh test hetero-soc`;
- x86 branches in `scripts/instance-build.sh` / `scripts/instance-run.sh`
  and `run.sh`.

## Validation and commit map

- M5-E1 IOMMU: `2f4c654`; M5-E2 vDPA: `5780c12`.
- CI fixes: `1d66331` (libslirp dev packages), `3c3bead`/`178935e`/
  `6e83a66` (test diagnostics), `45b4e55` (padded-frame IPv4 test fix).
- Inner UART keyboard input: `b2a1092`.
- Instance: `ca926db`; dash/tmux UX: `86d2ba7`, `27b6c90`; keyboard
  forwarding + pin: `221718f`.
- Full 21-boot x86 smoke with `--iommu --vdpa --m5d` passed; repo smoke
  and RISC-V `test boot` still pass.

## Known limits

- The inner UART uses a FIFO relay, not a host pty; no flow control or
  terminal resizing.
- The right pane is interactive only when the scenario has an inner OS;
  otherwise it shows a read-only log notice.
- Baremetal M5-A remains a manual scenario.
- vDPA scenarios need host `vdpa`/`vp_vdpa`/`virtio_vdpa` modules,
  `/usr/sbin/vdpa` and its libraries; M5-D needs the RISC-V toolchain,
  `dtc` and the musl sysroot.
- Device-model fidelity is functional, not cycle-accurate; see the
  caveats in [[hetero-riscv-soc]].
