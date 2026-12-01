# x86-kvm

Plain x86 KVM Linux VM: the running host's bzImage, a minimal BusyBox ext4
rootfs and virtio devices. It is the host-only counterpart of
`x86-hetero-soc` — there is no RISC-V PCIe endpoint, inner OS bundle or
split-console tmux view.

```bash
./run.sh create x86-kvm
./run.sh build  x86-kvm
./run.sh start  x86-kvm                           # interactive shell
./run.sh start  x86-kvm --scenario boot --batch   # boot check + ACPI poweroff
```

`[machine] variant = "plain"` selects the minimal build path and
`[machine] tmux = "false"` keeps `start` attached to the terminal instead of
opening the heterogeneous-instance split view.

## Scenarios

The definition ships two manifests under `scenarios/`; both are copied to
`workspace/instances/x86-kvm/bin/scenarios/` at build time.

- `shell` (default): mounts `/proc`, `/sys` and `/dev`, then starts an
  interactive BusyBox/dash shell. The kernel log is on COM1 (`ttyS0`); the
  shell relocates to `/dev/hvc0` because the simulator wires host stdin and
  stdout to the virtio console.
- `boot`: prints `RHETSIM_INSTANCE_BOOT`, checks for `/dev/vda` and
  `/dev/hvc0`, prints `RHETSIM_INSTANCE_STATUS=0|1`, and powers off through
  ACPI. With `--batch` the console lands in `logs/<run-id>/uart.log`.

```bash
./run.sh start x86-kvm --scenario boot --batch
grep RHETSIM_INSTANCE logs/latest/uart.log
```

## Artifacts and kernel

`build` materializes:

- `bin/rhetsim-cli` — the simulator (runs on the host, so this is the cached
  release build from the pinned rhetsim checkout);
- `bin/vmlinuz` — a copy of the host kernel resolved by
  `scripts/lib/x86.sh`: `RHETSIM_X86_KERNEL` when set, otherwise
  `/boot/vmlinuz-$(uname -r)`, the x86 kernel cache under
  `workspace/shared/resources/x86/`, or the installed `linux-image` package;
- `bin/rootfs.img` — a 64 MiB ext4 image with static BusyBox (and dash when
  available) built by `scripts/build-x86-rootfs.sh`;
- `bin/scenarios/*.toml` — the scenario manifests, plus
  `bin/runtime.manifest.json` recording the kernel release and scenario list.

The guest gets a 512 MiB machine with a virtio-blk root disk, virtio-console
and virtio-rng. Because it boots with `init=/init` and no systemd, use
`poweroff -f` / `reboot -f` from the shell.

## Customizing

Edit the manifests (memory, `vcpus`, additional `virtio_blk` disks,
`virtio_net = true` with `net_backend = "user"`, ...) and rebuild:

```bash
./run.sh update x86-kvm   # after editing env/instances/x86-kvm
./run.sh build  x86-kvm
```

`/dev/kvm` must be readable and writable; the build fails at boot time if the
host exposes no KVM.
