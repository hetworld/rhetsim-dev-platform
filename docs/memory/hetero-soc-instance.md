---
name: hetero-soc-instance
description: "x86-kvm-dpu dev-platform instance: design, scenarios, tmux two-console UX, inner UART keyboard input, validation and commit map"
metadata:
  type: project
---

# x86-kvm-dpu dev-platform instance

Status (2026-12-02): distro boot on the x86 side plus the self-built inner
Linux; verified locally.

- rhetsim `dev` = `6cfeb90`; pin = `6cfeb90`.
- The instance defaults to `[run] boot = "distro"`: AlmaLinux through OVMF on
  the x86 side and the M5-D inner Linux on the RISC-V side. The original
  BusyBox scenarios remain available with `--platform --scenario <name>`.
- Scenario suite `virtio`, `inner`, `vdpa` passes in platform mode; M5-A
  baremetal is manual-only by design.
- Design archived here; device/protocol details stay in
  [[hetero-riscv-soc]] and [[x86-kvm]].

## Why an instance

The heterogeneous SoC used to be launched by hand: a cached host bzImage,
a smoke-only ext4 rootfs, and a long list of `--riscv-soc-*` flags. The
instance makes it a reproducible platform object:

- `env/instances/x86-kvm-dpu/` is the committed definition;
- `./run.sh create x86-kvm-dpu` materializes it under
  `workspace/instances/x86-kvm-dpu/` (config, `src/rhetsim` worktree,
  `bin/`, `logs/`, `run/`);
- `./run.sh build` produces the simulator, host bzImage, BusyBox ext4
  rootfs, M5-D inner bundle and scenario manifests;
- `./run.sh start` runs the full system.

## Commands

```bash
./run.sh create x86-kvm-dpu
./run.sh build  x86-kvm-dpu
./run.sh start  x86-kvm-dpu                        # AlmaLinux + DPU
./run.sh start  x86-kvm-dpu --platform --scenario vdpa # built scenario
./run.sh test   hetero-soc x86-kvm-dpu             # platform regression
```

## Distribution boot with the DPU (2026-12-02)

`[run] boot = "distro"` makes the outer side boot the AlmaLinux qcow2 through
OVMF (the same image/seed as x86-kvm), while the RISC-V endpoint loads the
self-built inner Linux bundle with the M5-D service:

```toml
[distro]
image = "/home/leo/leo/file/img/AlmaLinux-9-GenericCloud-latest.x86_64.qcow2"
firmware = ".../workspace/shared/firmware/ovmf/OVMF.fd"
memory = "2G"
dpu_inner_os = "m5d"   # bin/inner-os/m5d, built by ./run.sh build
dpu_virtio = "inner"   # M5-D inner service
```

`instance-run.sh` emits `riscv_soc`, `riscv_soc_inner_os`,
`riscv_soc_inner_uart_log/input` and `riscv_soc_virtio_inner` into the
generated manifest. `x86_manifest.rs` now shares the `riscv_soc*` parsing and
attach path between bzImage and firmware boots (rhetsim `6cfeb90`); with
`riscv_soc_iommu` the firmware path republishes the fw_cfg ACPI tables with a
VIOT entry. The boot disk is attached before the endpoint, so the DPU stays
outside any IOMMU scope.

Verified with the cleaned split view: outer AlmaLinux 9.9 login; `04:00.0`
`1af4:5256` co-processor; `04:00.1` `1af4:1042` virtio-blk; `/dev/vdb`
16 MiB with reads succeeding; inner log `M5D_SERVICE_READY` plus
`M5D_SERVICE_CMD` for each request. Occasional readahead I/O errors on vdb
sectors 144/376 were observed; the requested data path succeeds.

`--platform` (or `--scenario <name>`) keeps the original built scenarios.
`--batch` disables tmux and writes the console to `logs/<run-id>/uart.log`.
The distro image is staged as a symlink under `images/`, so the COW overlay
is per instance even when `x86-kvm` and `x86-kvm-dpu` share the AlmaLinux
base; the shared overlay beside the base is copied once as a seed.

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

1. `scripts/uart-relay.py` runs in the right pane, tails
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

- `env/instances/x86-kvm-dpu/instance.toml` (`[machine] type =
  "x86-kvm"`), `init.sh`, `scenarios/*.toml`, `README.md`;
- `scripts/build-x86-instance.sh`, `scripts/build-x86-rootfs.sh`,
  `scripts/lib/x86.sh` (host bzImage resolution), `scripts/lib/tmux.sh`;
- `scripts/instance-x86-tmux.sh`, `scripts/uart-relay.py`,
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
- Distro + DPU firmware attach: `6cfeb90`; platform distro/tmux plumbing:
  the 2026-12-02 x86-kvm-dpu feature commit.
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

## DC-1 域表达（F1.12，2026-12-09）

`./run.sh start x86-kvm-dpu --distro --dc1 --batch` 生成 v2 manifest：
root host 域 + `dpu` 子域 + composite `pcie_function` boundary；adapter
把子域配置折叠回现有 `riscv_soc*` 附着路径，并把 DPU 的 `RunGate`
绑定到子域，电源动作经 `Platform::set_power` 门控内层执行。
`./run.sh test dc-1 x86-kvm-dpu`（`scripts/tests/dc-1.sh`）先做无 KVM
的契约预检，再在本机有 KVM/AlmaLinux/OVMF 时启动 distro，断言 outer
Linux、inner `M5D_SERVICE_READY` 与 scope/boundary 日志；缺前置时 skip。
实例源码需用 `RHETSIM_SRC=<rhetsim worktree>` 重建才能带上 F1.x。
详见 [[dc-1-x86-dpu]]。
