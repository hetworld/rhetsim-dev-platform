# x86-hetero-soc

Full-system x86 KVM host with the heterogeneous RISC-V PCIe endpoint. The
definition lives here; `./run.sh create x86-hetero-soc` materializes the
instance under `workspace/instances/x86-hetero-soc/`, where all build
artifacts, run logs and session state live.

```bash
./run.sh create x86-hetero-soc
./run.sh build x86-hetero-soc
./run.sh start x86-hetero-soc                 # tmux split, interactive full system
./run.sh test hetero-soc x86-hetero-soc       # all full-system scenarios
```

## Default start: one full system, two terminals

`./run.sh start x86-hetero-soc` opens a tmux session with:

- left pane: the outer x86 Linux console (COM1 kernel log + virtio-console
  shell);
- right pane: the inner RISC-V Linux UART (`logs/inner-uart.log`) with
  keyboard input. Keys typed while this pane is selected are written to
  `run/inner-uart.in`, which the simulator feeds to the inner UART; the
  inner Linux console stays interactive. Use `C-b Left/Right` to switch
  between the outer shell and the inner console.

The default `shell` scenario uses the M5-E2 topology (`riscv_soc_vdpa` plus
the M5-D inner OS): the endpoint is already visible as `/dev/vdb` through
virtio-pci and the inner Linux service, and the user can unbind it and set up
`vp_vdpa`/`virtio_vdpa` from the shell. The environment therefore supports
the full-system virtio, inner-service and vDPA flows from a single boot.

The interactive outer shell is `dash`, staged into the rootfs by the build;
BusyBox applet links are installed at boot. This avoids BusyBox ash's
cursor-position queries leaking escape sequences into the console. The tmux
status bar shows the pane-switch/detach keys, and pane titles mark the outer
and inner consoles.

tmux is required for the split view. Use the system package, or install a
user-local copy without root:

```bash
scripts/install-tmux-local.sh
```

## Scenarios

| Scenario | Topology | Tested by `test hetero-soc` |
|---|---|---|
| `shell` | M5-E2 topology + interactive outer shell | no (interactive) |
| `virtio` | M5-C endpoint virtio-blk (host backend) | yes |
| `inner` | M5-D inner Linux virtio service | yes |
| `vdpa` | M5-E2 host vDPA (`vp_vdpa` + `virtio_vdpa`) | yes |
| `baremetal` | M5-A bare-metal dataplane | no (not a full-system environment) |

`start --scenario <name>` boots one scenario; `--batch` disables tmux and
writes the console to `logs/<run-id>/uart.log`.

## Build

The instance build resolves the running host kernel (or `RHETSIM_X86_KERNEL`),
builds a BusyBox ext4 rootfs with the hetero driver and the vDPA modules/tool
when available, builds the M5-D inner OS bundle, and copies the scenario
manifests into `bin/scenarios/`. The RISC-V toolchain, `dtc`, host kernel
modules and `/usr/sbin/vdpa` are required for the inner/vDPA scenarios.
