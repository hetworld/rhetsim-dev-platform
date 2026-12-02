# x86-kvm

Plain x86 KVM Linux VM. It boots a distribution qcow2 through OVMF (UEFI) by
default; the built BusyBox platform (host bzImage + a minimal ext4 rootfs +
virtio devices) is available with `--platform`. It is the host-only
counterpart of `x86-kvm-dpu` — there is no RISC-V PCIe endpoint, inner OS
bundle or split-console tmux view.

```bash
./run.sh create x86-kvm
./run.sh build  x86-kvm
./run.sh start  x86-kvm                           # [distro] qcow2 via OVMF
./run.sh start  x86-kvm --platform                # built BusyBox shell
./run.sh start  x86-kvm --platform --scenario boot --batch
```

`[machine] variant = "plain"` selects the minimal build path and
`[machine] tmux = "false"` keeps `start` attached to the terminal instead of
opening the heterogeneous-instance split view.

## Distribution boot ([distro])

`[run] boot = "distro"` makes `./run.sh start x86-kvm` read the host-local
inputs in `[distro]`. With `firmware` set (the default), the simulator maps the
UEFI flash image at 4 GiB, starts the vCPU at the x86 reset vector, and the
disk's own GRUB/kernel boots:

```toml
[distro]
image    = "/home/leo/leo/file/img/AlmaLinux-9-GenericCloud-latest.x86_64.qcow2"
firmware = "/home/leo/leo/workspace/rhetsim-dev-platform/workspace/shared/firmware/ovmf/OVMF.fd"
memory   = "2G"
```

The simulator supplies the Q35 LPC (ACPI PM base), CMOS memory-size registers,
prefetchable 64-bit virtio BARs and the modern virtio PCI subsystem IDs, so
OVMF's Virtio10 driver binds the virtio-blk disk and boots the ESP. It also
exposes QEMU's fw_cfg interface with `etc/acpi/tables` and
`etc/table-loader`; OVMF installs the FADT, DSDT, MADT and MCFG, so Linux gets
the ACPI PM timer, SMP topology, PCIe ECAM and standard S5 poweroff/reset
instead of falling back to legacy probing. The guest console is COM1 (`ttyS0`)
and host stdin feeds the UART, so the systemd getty and the firmware UI are
interactive. The AlmaLinux cloud image has no default
password; use a cloud-init seed or an injected SSH key if you need to log in.

The OVMF image under `workspace/shared/firmware/ovmf/` is built from EDK2
`edk2-stable202611` (`OvmfPkg/OvmfPkgX64.dsc`, `RELEASE`, `GCC`); its
`manifest.txt` records the build. It is a shared artifact and is not committed.

At start the run materializes `run/sessions/<run-id>/manifest.toml` with the
`[distro]` firmware (or kernel/initrd), attaches the qcow2 as virtio-blk, and
optionally adds a virtio-pci NIC when `[net] backend` is set (`user` uses
slirp's user-mode network). qcow2 writes go to a persistent
`workspace/instances/x86-kvm/images/<image>.cow` overlay created next to a
symlink to the read-only base image; the overlay already beside the base is
copied once on first use. Raw images are written in place.

For a **direct-kernel** boot, set `firmware = ""`: start then uses the
extracted `kernel`/`initrd` and `append`, which keeps the image's root UUID,
moves the console to `hvc0`, and boots `/bin/bash` as PID 1. The kernel and
initramfs were copied out of the image's XFS `/boot` partition into
`/home/leo/leo/file/img/almalinux-boot/`. In this mode there is no systemd or
login; networking is manual (`eth0` at `10.0.2.15/24`, gateway `10.0.2.2`).
`[distro]` paths are host-local and are not build inputs; after editing them
run `./run.sh update x86-kvm`.

## Virtio-IOMMU

`[distro] iommu = "true"` (the default) exposes a virtio-iommu PCI function
(`1af4:1057`) and a VIOT ACPI table. The boot disk is attached before the
IOMMU, so it stays outside the VIOT range — OVMF does not drive the IOMMU and
must keep using physical addresses. `virtio-rng` and `virtio-net` are attached
after it with `VIRTIO_F_ACCESS_PLATFORM`; Linux gives each device its own
IOMMU group and domain, and the simulator translates IOVAs per VIOT endpoint
(`endpoint_start + (bus - start_bus) << 8 + devfn`). In the guest:

```bash
lspci -nn | grep 1057              # 02:00.0 Virtio 1.0 IOMMU
ls /sys/kernel/iommu_groups/*/devices   # rng and net, not the boot disk
```

Set `iommu = "false"` (or remove the key) to boot without it. Custom manifests
use `virtio_iommu = true`; bzImage boots also need `acpi = true` because the
VIOT is how Linux discovers the IOMMU.

## Built platform (`--platform`)

The definition ships three manifests under `scenarios/`; all are copied to
`workspace/instances/x86-kvm/bin/scenarios/` at build time.

- `shell` (default platform scenario): mounts `/proc`, `/sys` and `/dev`, then
  starts an interactive BusyBox/dash shell. The kernel log is on COM1
  (`ttyS0`); the shell relocates to `/dev/hvc0` for host input.
- `boot`: prints `RHETSIM_INSTANCE_BOOT`, checks for `/dev/vda` and
  `/dev/hvc0`, prints `RHETSIM_INSTANCE_STATUS=0|1`, and powers off through
  ACPI. With `--batch` the console lands in `logs/<run-id>/uart.log`.
- `reboot`: prints `RHETSIM_INSTANCE_REBOOT` and calls `reboot -f`; the
  manifest runner rebuilds the machine up to `[run] max_reboots` times.

```bash
./run.sh start x86-kvm --platform --scenario boot --batch
grep RHETSIM_INSTANCE workspace/instances/x86-kvm/logs/latest/uart.log
```

## Poweroff and reboot

x86 guests use the QEMU-compatible PM/reset interfaces. Platform and
direct-kernel boots pass the ACPI tables in `boot_params`; firmware boots
publish the same tables through fw_cfg, and OVMF's ACPI platform driver
installs them for the OS. Linux then powers off by writing S5 + SLP_EN to
PM1a_CNT (`0x604`) and reboots through the FADT reset register (`0xCF9`) or
the keyboard controller (`0x64`/`0xFE`); OVMF's own `ResetSystem` uses the
same ports for firmware-initiated resets. The manifest runner treats a guest
reset as a machine reboot: it rebuilds the platform (new KVM VM,
firmware/kernel, devices) and continues, up to `[run] max_reboots` (default
`"3"` in this instance); a poweroff ends the run with exit 0. `--max-reboots
N` on the command line overrides the configured value.

The reboot currently rebuilds the VM from the firmware file, so OVMF/UEFI
variables are reset on each reboot; preserving the pflash variable store
across reboots is a follow-up.

## Platform artifacts and kernel

`build` materializes:

- `bin/rhetsim-cli` — the simulator (runs on the host, so this is the cached
  release build from the pinned rhetsim checkout);
- `bin/vmlinuz` — a copy of the host kernel resolved by
  `scripts/lib/x86.sh`: `RHETSIM_X86_KERNEL` when set, otherwise
  `/boot/vmlinuz-$(uname -r)`, the x86 kernel cache under
  `workspace/shared/resources/x86/`, or the installed `linux-image` package;
- `bin/rootfs.img` — a 64 MiB ext4 image with static BusyBox (and dash when
  available) built by `scripts/build-x86-rootfs.sh`;
- `bin/scenarios/*.toml` — the platform scenario manifests, plus
  `bin/runtime.manifest.json` recording the kernel release and scenario list.

The platform guest gets a 512 MiB machine with a virtio-blk root disk,
virtio-console and virtio-rng. Because it boots with `init=/init` and no
systemd, use `poweroff -f` / `reboot -f` from the shell. In direct-kernel
distro mode the same applies while `init=/bin/bash` is set.

## Customizing

Edit the manifests (memory, `vcpus`, additional `virtio_blk` disks,
`virtio_net = true` with `net_backend = "user"`, ...) and rebuild the platform:

```bash
./run.sh update x86-kvm   # after editing env/instances/x86-kvm
./run.sh build  x86-kvm
```

`/dev/kvm` must be readable and writable; the build fails at boot time if the
host exposes no KVM.

`[run] max_reboots` and `--max-reboots` control how many guest resets are
honored before the run stops.
