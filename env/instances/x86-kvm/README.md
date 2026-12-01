# x86-kvm

Plain x86 KVM Linux VM. It boots a distribution qcow2 by default; the built
BusyBox platform (host bzImage + a minimal ext4 rootfs + virtio devices) is
available with `--platform`. It is the host-only counterpart of
`x86-hetero-soc` — there is no RISC-V PCIe endpoint, inner OS bundle or
split-console tmux view.

```bash
./run.sh create x86-kvm
./run.sh build  x86-kvm
./run.sh start  x86-kvm                           # [distro] qcow2 (AlmaLinux)
./run.sh start  x86-kvm --platform                # built BusyBox shell
./run.sh start  x86-kvm --platform --scenario boot --batch
```

`[machine] variant = "plain"` selects the minimal build path and
`[machine] tmux = "false"` keeps `start` attached to the terminal instead of
opening the heterogeneous-instance split view.

## Distribution boot ([distro])

`[run] boot = "distro"` makes `./run.sh start x86-kvm` boot the host-local
inputs declared in `[distro]`:

```toml
[run]
boot = "distro"

[distro]
image  = "/home/leo/leo/file/img/AlmaLinux-9-GenericCloud-latest.x86_64.qcow2"
kernel = "/home/leo/leo/file/img/almalinux-boot/vmlinuz-5.14.0-741.22.1.el9_9.x86_64"
initrd = "/home/leo/leo/file/img/almalinux-boot/initramfs-5.14.0-741.22.1.el9_9.x86_64.img"
memory = "2G"
append = "root=UUID=a5b96a44-a273-44af-9517-d2e57b4e87ad rw console=ttyS0,115200n8 console=hvc0 rd.driver.pre=virtio_console init=/bin/bash selinux=0 ..."
```

At start the run materializes a manifest under
`run/sessions/<run-id>/manifest.toml` with the `[distro]` kernel, initrd,
memory and cmdline, attaches the qcow2 as virtio-blk, and optionally adds a
virtio-pci NIC when `[net] backend` is set (`user` uses slirp's user-mode
network). qcow2 writes go to a persistent `<image>.cow` overlay next to the
image; raw images are written in place.

The AlmaLinux `/boot` and root filesystems are XFS, so the kernel and
initramfs are not readable from the host without root. They were copied out of
a temporary QEMU/NoCloud boot of the image into
`/home/leo/leo/file/img/almalinux-boot/`. The cmdline keeps the image's
`root=UUID`, adds `console=hvc0` (the simulator wires host stdin/stdout to the
virtio console; COM1 output is display-only) and boots `/bin/bash` as PID 1.
Guest input therefore arrives through `hvc0`.

With `init=/bin/bash` there is no systemd, cloud-init or login. Networking is
manual; the NIC is `eth0` because the cmdline sets `net.ifnames=0`:

```bash
ip link set eth0 up
ip addr add 10.0.2.15/24 dev eth0
ip route add default via 10.0.2.2
ping -c 1 10.0.2.2
```

Remove `init=/bin/bash` for a normal systemd boot; a cloud image then needs a
NoCloud seed disk for login credentials/SSH keys. `[distro]` paths are
host-local and are not read by `build`; after editing them run
`./run.sh update x86-kvm`.

## Built platform (`--platform`)

The definition ships two manifests under `scenarios/`; both are copied to
`workspace/instances/x86-kvm/bin/scenarios/` at build time.

- `shell` (default platform scenario): mounts `/proc`, `/sys` and `/dev`, then
  starts an interactive BusyBox/dash shell. The kernel log is on COM1
  (`ttyS0`); the shell relocates to `/dev/hvc0` for host input.
- `boot`: prints `RHETSIM_INSTANCE_BOOT`, checks for `/dev/vda` and
  `/dev/hvc0`, prints `RHETSIM_INSTANCE_STATUS=0|1`, and powers off through
  ACPI. With `--batch` the console lands in `logs/<run-id>/uart.log`.

```bash
./run.sh start x86-kvm --platform --scenario boot --batch
grep RHETSIM_INSTANCE workspace/instances/x86-kvm/logs/latest/uart.log
```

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
systemd, use `poweroff -f` / `reboot -f` from the shell. In distro mode the
same applies while `init=/bin/bash` is set.

## Customizing

Edit the manifests (memory, `vcpus`, additional `virtio_blk` disks,
`virtio_net = true` with `net_backend = "user"`, ...) and rebuild the platform:

```bash
./run.sh update x86-kvm   # after editing env/instances/x86-kvm
./run.sh build  x86-kvm
```

`/dev/kvm` must be readable and writable; the build fails at boot time if the
host exposes no KVM.
