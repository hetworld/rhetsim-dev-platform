# x86-kvm-dpu

Full-system x86 KVM host with the heterogeneous RISC-V PCIe endpoint. The
definition lives here; `./run.sh create x86-kvm-dpu` materializes the
instance under `workspace/instances/x86-kvm-dpu/`, where all build
artifacts, run logs and session state live.

By default the x86 side boots **AlmaLinux** from a distribution image through
OVMF, while the RISC-V side boots the project's **self-built Linux** bundle
with the M5-D inner virtio service. The built BusyBox scenarios remain
available with `--platform`/`--scenario`.

```bash
./run.sh create x86-kvm-dpu
./run.sh build x86-kvm-dpu
./run.sh start x86-kvm-dpu                 # AlmaLinux + RISC-V DPU, tmux split
./run.sh start x86-kvm-dpu --platform --scenario shell
./run.sh test hetero-soc x86-kvm-dpu       # all platform scenarios
./run.sh test dpu-bench x86-kvm-dpu        # D4 benchmark + isolation report
./run.sh test evidence x86-kvm-dpu         # P1 checker + NPU/DPU evidence gate
```

## Default start: one full system, two terminals

`./run.sh start x86-kvm-dpu` opens a tmux session with:

- left pane: the outer **AlmaLinux** console (COM1, login
  `almalinux`/`rhetsim` or `rhetsim`/`rhetsim`);
- right pane: the inner RISC-V Linux UART (`logs/inner-uart.log`) with
  keyboard input. Keys typed while this pane is selected are written to
  `run/inner-uart.in`, which the simulator feeds to the inner UART. Use
  `C-b Left/Right` to switch between the outer and inner consoles.

The RISC-V endpoint appears in AlmaLinux as a co-processor at `04:00.0`
(`1af4:5256`) with the M5-D virtio-blk function at `04:00.1`
(`1af4:1042`, `/dev/vdb`, 16 MiB). The inner log shows
`M5D_SERVICE_READY` and one `M5D_SERVICE_CMD` line per request, so the disk
is served by the inner self-built Linux, not by a host fallback.

The PF uses the virtio vendor ID because Linux derives an SR-IOV VF's
vendor from its PF; the `sriov` scenario creates a VF (`04:00.2`,
`1af4:1041`) that the in-tree virtio-pci/virtio-net drivers bind to. The VF
netdev gets a slirp backend, DHCPs, and pings 10.0.2.2; the PF mailbox
`vf_status` sysfs attribute reports the VF count.

tmux is required for the split view. Use the system package, or install a
user-local copy without root:

```bash
scripts/install-tmux-local.sh
```

## Distribution boot ([distro])

`[run] boot = "distro"` makes `start` read `[distro]` and generate the
AlmaLinux + DPU manifest:

```toml
[distro]
image = "/home/leo/leo/file/img/AlmaLinux-9-GenericCloud-latest.x86_64.qcow2"
firmware = ".../workspace/shared/firmware/ovmf/OVMF.fd"
memory = "2G"
# DPU: bin/inner-os/m5d is built by ./run.sh build; "inner" selects the
# M5-D inner virtio service, "blk" the M5-C endpoint SRAM device, "none"
# disables the extra function.
dpu_inner_os = "m5d"
dpu_virtio = "inner"
```

The outer disk is attached before the RISC-V endpoint, so the DPU stays
outside any IOMMU scope. The qcow2 writes go to a persistent
`workspace/instances/x86-kvm-dpu/images/<image>.cow` overlay created next to a
symlink to the read-only base image (the shared overlay beside the base is
copied once on first use, preserving the cloud-init password `rhetsim`). Set
`firmware = ""` to boot the extracted kernel/initrd directly instead (kernel,
initrd and `append` are in the definition).

`dpu_inner_os` is a name under `bin/inner-os/` or an absolute path. The
simulator loads the bundle (OpenSBI + self-built Linux + initramfs),
attaches the endpoint and starts the inner harts alongside the outer
AlmaLinux boot. `--platform` (or `--scenario <name>`) selects the built
BusyBox scenarios instead.

## Scenarios (`--platform`)

| Scenario | Topology | Tested by `test hetero-soc` |
|---|---|---|
| `shell` | M5-E2 topology + interactive outer shell | no (interactive) |
| `virtio` | M5-C endpoint virtio-blk (host backend) | yes |
| `inner` | M5-D inner Linux virtio service | yes |
| `vdpa` | M5-E2 host vDPA (`vp_vdpa` + `virtio_vdpa`) | yes |
| `sriov` | D3 SR-IOV: virtio-net VF + DHCP/ping + PF mailbox query | yes |
| `baremetal` | M5-A bare-metal dataplane | no (not a full-system environment) |

The `sriov` scenario uses the host kernel (`RHETSIM_HOST_KERNEL` when
`/boot/vmlinuz-$(uname -r)` is not readable) so the host-built hetero
module with `sriov_configure` matches the running kernel.

`start --platform --scenario <name>` boots one scenario; `--batch` disables
tmux and writes the console to `logs/<run-id>/uart.log`.

## Build

The instance build resolves the running host kernel (or `RHETSIM_X86_KERNEL`),
builds a BusyBox ext4 rootfs with the hetero driver and the vDPA modules/tool
when available, builds the M5-D inner OS bundle, and copies the scenario
manifests into `bin/scenarios/`. The RISC-V toolchain, `dtc`, host kernel
modules and `/usr/sbin/vdpa` are required for the inner/vDPA scenarios. The
distribution image and OVMF are host-local runtime inputs and are not build
inputs; after editing them run `./run.sh update x86-kvm-dpu`.
