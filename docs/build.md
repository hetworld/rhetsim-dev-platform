# Building

## Host prerequisites

Run:

```bash
./run.sh check-host
```

Required: `git`, `make`, `gcc`, `bison`, `flex`, `bc`, `python3` (3.8+), Rust
(`cargo`, `rustc` 1.78+, needed to read the simulator's `Cargo.lock` v4),
`flock`, `cpio`, `file`, `sha256sum`, `tar`, `curl`, `pkg-config`, and the
RISC-V cross toolchain (`riscv64-linux-gnu-{gcc,ar,objcopy,nm}`).

The simulator links libslirp for the x86 KVM user-mode network backend, so the
library's development files are required even for RISC-V-only builds. On
Ubuntu 22.04 install `libslirp-dev` and `libglib2.0-dev` (the latter provides
the `glib-2.0` pkg-config file that `slirp.pc` requires).

If the `cargo` on `PATH` is older than 1.78 (for example Ubuntu 22.04's 1.75)
and rustup is installed under `$CARGO_HOME` (default `~/.cargo`), the project
scripts automatically prefer the rustup toolchain. A suitable system `cargo` is
never shadowed.

On Ubuntu 22.04 the cross toolchain comes from `gcc-riscv64-linux-gnu` and
`binutils-riscv64-linux-gnu`.

To skip the host setup entirely, use the pinned container image described in
[`container.md`](container.md): it provides libslirp, dtc, the cross toolchain
and Rust, and `./run.sh test container` verifies the environment.

## Fetch sources

```bash
./run.sh fetch
```

This reads `env/versions.toml` and populates `repos/` with the pinned simulator,
OpenSBI, Linux and initramfs sources. Git components are cloned and checked out at
the pinned commit (detached HEAD). The lock format also supports tarball resources
(download + SHA-256 + extract), but the default platform does not use any.

`repos/` is a build cache and a git worktree parent. Do not edit it directly.

## Lock file

`env/versions.toml` is a committed lock file; builds only read it.

- Update a git component pin:
  ```bash
  ./run.sh pin <component> <commit-or-branch>
  ./run.sh pin rhetsim dev --from-local /home/leo/leo/workspace/rhet/rhetsim
  ```
  `--from-local` resolves the ref from a checkout (default `HEAD`), which is useful
  right after committing a component.
- Update a tarball SHA-256 (when a resource component uses a tarball):
  ```bash
  ./run.sh pin <component> --file <archive>
  ```
- Verify the fetched sources against the lock:
  ```bash
  ./run.sh verify-lock
  ```
  It checks git HEAD/commit/clean state and tarball checksums. Run it in CI after
  `fetch`.

## Instance lifecycle

```bash
./run.sh create riscv-virt
./run.sh build  riscv-virt
./run.sh start  riscv-virt
```

- `create` copies `env/instances/<name>/` into
  `workspace/instances/<name>/config/` and creates a `rhetsim` git worktree under
  `src/` when `repos/rhetsim` is available.
- An instance selects its CPU/platform profile with `[platform] profile` in
  `instance.toml`: `custom` (default, uses the instance's `platform.toml`),
  `advanced` (the simulator's complete standard profile), `u74` or
  `c908-full`. Reference profiles resolve to a machine directory in the
  simulator source (`platforms/reference/embedded/riscv-virt`,
  `embedded/visionfive2`, `embedded/c908-full`, or `server/riscv-virt-advanced`);
  `build` flattens the machine to `bin/<manifest>` and copies its SoC DTB to
  `bin/<dtb>`. `start` uses those by default, and `RHETSIM_MANIFEST` /
  `RHETSIM_DTB` still override. Change the profile with `./run.sh update` after
  editing the definition, then rebuild.
- The boot target comes from `[run] boot` in `instance.toml`: `platform`
  (default) boots the built Image/initramfs, while `distro` boots the host-local
  `[distro] image`/`kernel` as a disk using `memory`, `fdt_addr` and `append`
  (plus optional `initrd`). `[distro] transport = "mmio"` (default) attaches
  the disk through virtio-mmio; `"pci"` uses virtio-pci instead. `build` also
  materializes
  `bin/fw_jump.distro.bin` with `FW_JUMP_FDT_ADDR=$fdt_addr`; `start` applies
  the `[distro]` flags unless an explicit simulator flag or `RHETSIM_*`
  override is given. `start --platform` / `--distro` (or `RHETSIM_BOOT`)
  overrides the configured mode. The `[distro]` inputs are runtime resources,
  not build inputs; edit them and run `./run.sh update`, rebuilding if
  `fdt_addr` changed.
- `[run] max_reboots` (string, optional) is passed to the simulator as
  `--max-reboots`: the reference DTB describes the QEMU-virt SiFive test
  finisher at `0x100000`, so a guest `poweroff`/`reboot` reaches OpenSBI's SBI
  SRST path, and a reboot rebuilds the simulated machine up to that many times.
  The simulator default is 0 (stop on the first reset request).
- `[net] backend` attaches one NIC when present: `user`/`slirp`, `null`,
  `loopback`, `socket-connect:HOST:PORT`, `socket-listen:HOST:PORT` or
  `tap[:NAME]`. `[net] transport` selects `mmio` (default) or `pci`; `start`
  passes `--virtio-net --net-backend` or `--pci-virtio-net
  --pci-net-backend` unless the caller already provided NIC flags. User mode
  exposes `10.0.2.0/24` (guest `10.0.2.15`, gateway `10.0.2.2`) on top of
  libslirp.
- The QEMU-virt PCIe host bridge (ECAM `0x3000_0000`, 32-bit memory window
  `0x4000_0000`) exists automatically when a device uses the `pci` transport
  (`[distro] transport = "pci"`, `[net] transport = "pci"`, or the
  `--pci-virtio-blk`/`--pci-virtio-net` flags). Each virtio-pci function gets
  its own root port (`00:04.0`, `00:08.0`, ...); the first uses INTx base
  PLIC 32, the second 36, and so on. The DTB describes no MSI controller, so
  guests use legacy INTx.
- The simulator source ships layered SoC / Board / Machine machines under
  `platforms/reference/{embedded,server}/` (`riscv-virt`, `visionfive2`,
  `k230`, `riscv-virt-advanced`). Dev-platform builds flatten the selected
  `machine.toml` into the instance manifest; a layered machine can also be
  passed directly to the simulator.
- For a QEMU-style boot, `rhetsim-cli -machine virt -m 64M -smp 2 -bios ...
  -kernel ... -initrd ... -nographic` builds the manifest from presets and
  generates the DTB; see the simulator's `docs/quick-mode.md`.
- `build` builds the simulator from `workspace/instances/<name>/src/rhetsim` when
  present (falling back to `repos/rhetsim`), builds OpenSBI/Linux from `repos/`,
  and links all artifacts into the instance `bin/` by default. Use `--copy` for
  independent copies.
- During migration, skip a full rebuild by linking an existing `rhet/` tree:

  ```bash
  ./run.sh build riscv-virt \
      --reuse-existing /home/leo/leo/workspace/rhet
  ```

  This is a bootstrap convenience; it records `reused_from` in
  `bin/runtime.manifest.json`. It copies by default; pass `--link` to point at the
  existing tree instead. It consumes the legacy tree as-is, so an old
  embedded-initramfs kernel stays embedded; use `./run.sh build` for the
  external-initrd layout.
- The underlying implementations remain in `scripts/instance-*.sh`; `./run.sh` is
  the single command entry.

### x86 heterogeneous SoC instance

`env/instances/x86-kvm-dpu/` defines a full-system x86 KVM host with the
heterogeneous RISC-V PCIe endpoint. `[machine] type = "x86-kvm"` selects the
x86 build/run path and `[machine] variant = "hetero"` enables the endpoint
staging: the build resolves the running host bzImage, builds a BusyBox ext4
rootfs with the hetero driver and vDPA staging when available, builds the M5-D
inner OS bundle, and copies the scenario manifests into `bin/scenarios/`. The
definition is materialized under `workspace/instances/x86-kvm-dpu/` like any
other instance.

```bash
./run.sh create x86-kvm-dpu
./run.sh build  x86-kvm-dpu
./run.sh start  x86-kvm-dpu                        # AlmaLinux + RISC-V DPU, tmux split
./run.sh start  x86-kvm-dpu --platform --scenario vdpa # one built scenario, automated
./run.sh test hetero-soc x86-kvm-dpu               # virtio, inner, vdpa and sriov scenarios
./run.sh test dpu-bench x86-kvm-dpu                # D4 VF benchmark + isolation evidence
```

`start` without flags boots the `[distro]` AlmaLinux image through OVMF with
the RISC-V DPU attached (`dpu_inner_os = "m5d"`, `dpu_virtio = "inner"`): the
left tmux pane is the AlmaLinux console and the right pane the inner UART.
The endpoint appears as `1af4:5256` plus the M5-D virtio-blk function
(`1af4:1042`, `/dev/vdb`, 16 MiB), served by the self-built inner Linux. The
distro manifest generator emits `riscv_soc`, `riscv_soc_inner_os`,
`riscv_soc_inner_uart_log/input` and `riscv_soc_virtio_inner`; the firmware
path attaches the endpoint after loading OVMF. Use `--platform --scenario
<name>` for the built BusyBox scenarios (`shell`, `virtio`, `inner`, `vdpa`,
`sriov`, `baremetal`); `--batch` disables tmux and writes the console to
`logs/<run-id>/uart.log`. The `sriov` scenario creates a virtio-net VF and
checks DHCP, ping and the PF mailbox query; `test dpu-bench` writes the D4
VF benchmark and isolation report to `logs/dpu-bench/`. System tmux is used
when present;
`scripts/install-tmux-local.sh` extracts a user-local copy without root. The
M5-A bare-metal scenario is kept for manual use but is not part of
`test hetero-soc`, which covers full-system scenarios only.

### x86 KVM instance

`env/instances/x86-kvm/` is the host-only x86 KVM instance:
`[machine] variant = "plain"` builds just the simulator, the running host
bzImage and a minimal BusyBox ext4 rootfs, then copies its scenario manifests
into `bin/scenarios/`. There is no RISC-V endpoint, inner OS bundle or tmux
split view (`[machine] tmux = "false"`), so `start` attaches the simulator
directly to the terminal.

The instance defaults to `[run] boot = "distro"`: `start` reads `[distro]
image/kernel/initrd/memory/append`, or—when `[distro] firmware` is set—maps
that UEFI flash image (OVMF.fd) at 4 GiB and starts the vCPU at the x86 reset
vector. It materializes a manifest under
`run/sessions/<run-id>/manifest.toml`, attaches the image as virtio-blk and
optionally adds a virtio-pci NIC from `[net] backend`. The firmware path also
provides the Q35 LPC/PM base, CMOS memory-size registers, prefetchable 64-bit
virtio BARs and the modern virtio subsystem IDs that OVMF's Virtio10 driver
needs; the disk's own GRUB/kernel then boots. Firmware boots also get a
minimal QEMU fw_cfg carrying the ACPI tables and the table linker/loader
script, so OVMF installs FADT/DSDT/MADT/MCFG and Linux uses the ACPI PM
timer, SMP topology, PCIe ECAM and the standard S5/reset paths.
`[distro] iommu = "true"` adds a virtio-iommu and a VIOT entry: the boot disk
is attached before the IOMMU and stays outside its range (OVMF), while
virtio-rng/net use `ACCESS_PLATFORM` and per-endpoint domain translation.
Distribution images are staged as a per-instance symlink under
`workspace/instances/<name>/images/`, so the COW overlay lives with the
instance and a shared base image can back several instances at once; an
existing `<image>.cow` beside the base is copied once on first use.
`--platform` selects the built BusyBox scenarios instead.

```bash
./run.sh create x86-kvm
./run.sh build  x86-kvm
./run.sh start  x86-kvm                                  # [distro] qcow2 via OVMF
./run.sh start  x86-kvm --platform                       # interactive BusyBox shell
./run.sh start  x86-kvm --platform --scenario boot --batch
```

The OVMF image lives in `workspace/shared/firmware/ovmf/` (built from EDK2
`edk2-stable202611`, `OvmfPkg/OvmfPkgX64.dsc`, `RELEASE`, `GCC`; shared and
uncommitted). Set `[distro] firmware = ""` to boot the extracted kernel and
initramfs directly instead. Guest resets rebuild the platform up to
`[run] max_reboots` (or `--max-reboots`); a poweroff ends the run with exit 0.
The `shell` platform scenario runs an interactive BusyBox shell on the virtio
console; `boot` checks `/dev/vda` and `/dev/hvc0`, prints
`RHETSIM_INSTANCE_STATUS=0|1`, and powers off; `reboot` exercises the reset
loop. Kernel resolution for
the platform build follows `scripts/lib/x86.sh`: `RHETSIM_X86_KERNEL`, then
`/boot/vmlinuz-$(uname -r)`, then the cached linux-image package. See
[env/instances/x86-kvm/README.md](../env/instances/x86-kvm/README.md).

### K230 CanMV-K230 instance (K1)

`env/instances/canmv-k230/` defines the K1 board bring-up: the simulator
machine `canmv-k230` layers the CanMV-K230 board over the `k230` SoC with two
T-Head C908 harts, 512 MiB DRAM at `0x0`, a 223-source PLIC at `0xf00000000`
and CLINT at `0xf04000000`, and UART0/UART3 at `0x91400000`/`0x91403000`.
The UARTs are DesignWare APB UARTs with 32-bit-spaced registers
(`reg-shift=2`, `reg-io-width=4`), so the kernel uses
`earlycon=uart8250,mmio32,0x91400000`; the UART model takes its register
stride from the board manifest's `reg_shift`. The definition selects
`[platform] profile = "canmv-k230"`, which flattens
`platforms/reference/embedded/canmv-k230/machine.toml` to `bin/platform.toml`
and copies `soc/k230.dtb` to `bin/k230.dtb`.

The boot chain uses the vendor K230 SDK little-core OpenSBI (upstream OpenSBI
rejects the K230 device tree during domain sanitization).
`scripts/build-k230-firmware.sh` builds `fw_payload.bin` from
`repos/k230_sdk` (or `RHETSIM_K230_SDK`) with `K230_LITTLE_CORE=1` and the
kernel embedded at `0x08000000 + 0x200000`; the build installs it as
`bin/fw_jump.bin`. The K230 SDK is not part of `./run.sh fetch` (it is a
large vendor tree): place a v2.0 checkout at `repos/k230_sdk` or point
`RHETSIM_K230_SDK` at it. Only `src/common/opensbi` is built. Linux runs on
CPU0 with `maxcpus=1` because the vendor firmware has no usable HSM for SMP,
so CPU1 remains in OpenSBI as the big-core stub; the DTB still describes both
harts.

The K230 CLINT sits at `0xf04000000` (above 4 GiB), which the two-cell `soc`
node encodes as `<0xf 0x04000000>`; the machine manifest must map the CLINT
unit and its bus target at the same base. Mapping it at `0xf0400000` leaves
the SBI timer unprogrammed and stalls any `sleep`. The simulator also keeps
virtual time moving when an already-pending interrupt wakes WFI, so a parked
secondary hart cannot freeze the clock.

The K2a official-image boot is driven by `scripts/build-k230-image.sh` +
`scripts/tests/k230-image.sh`: the former caches a boot bundle from the
official SD image's firmware head, legacy multi-uImage payload, Linux 5.10
Image and DTB and rewrites the DTB bootargs; the latter boots it with the
full SD image attached to the SDHCI model. The machine also models the K230
TRNG (`rhetsim-io-rng` at `0x91213000`, data register `0x2a0`); the bootargs
pass `rng_core.default_quality=1024` so the hwrng core seeds the CRNG,
otherwise `ssh-keygen` blocks in `getrandom()`. The 16550 model reflects MCR
loopback bits into MSR, which the vendor 5.10 8250 autoconfig needs to detect
the DesignWare ports as real UARTs; without it `ttyS0` is never registered
as a console and getty cannot start.

The K2b big-core boot builds a no-V RT-Smart from the SDK source with
`scripts/build-k230-rt-smart.sh`: the script copies the RT-Smart kernel tree,
applies `env/instances/canmv-k230/patches/rt-smart/k230-rt-smart.patch`
(drop RVV, select the SBI timer path, enable IPCM/sharefs), links RT-Smart
at `0x0022_0000` and wraps it in a generic OpenSBI payload
(`FW_TEXT_START=0x0020_0000`, payload offset `0x2_0000`, embedded
`env/instances/canmv-k230/rt-smart.dts`). It also builds the SDK's common
CDK for the RT-Smart node (`PLATFORM=k230 CFG=k230_riscv_rtsmart_config`,
producing `out/node_1/libipcm.a` and the sharefs/virt-tty/rtt-ctrl
libraries) and passes `CDK_SRC_DIR` to the kernel build. On first use it
downloads the RT-Thread musl toolchain (108 MiB, MD5-checked) and fetches
scons from the distribution package when it is not installed. The CLI
supports the dual-firmware boot with `--big-core-firmware`,
`--big-core-addr` and `--aux-uart-log`, and models the K230 mailbox
(`rhetsim-io-mailbox` at `0x9110_4000`: four groups, 16 two-bit doorbell
channels per direction, one level-sensitive PLIC line per group on sources
109..112). `--uart-input`/`--aux-uart-input` inject scripted console input
after a guest-time delay (`--uart-input-at ms:path` adds later chunks, which
login needs because it flushes pending input when handing the tty to the
shell) and `--dump-mem`/`--dump-mem-at-ms` hex-dump DRAM.
RT-Smart owns CPU1, so its supervisor external-interrupt context is PLIC
context 3; the vendor BSP's FPGA default (`CPU0`, context 1) belongs to the
Linux hart, so the RT-Smart patch retargets `plic_init()` at context 3. The
K230 PLIC also re-arms a source after a claim read without waiting for a
completion write (the vendor RT-Smart handler claims in a loop and never
completes), which the PLIC unit models with `auto_complete_claims`.

One address conflict matters for IPCM: the implicit SiFive test finisher
inherits the QEMU `virt` address `0x100000`, which is exactly the K230
IPCM `1->0` shared zone. The boot code now leaves the finisher unmapped
when a platform target owns that window; otherwise the zone's magic and
size never reach DRAM and the Linux master loops forever in
`ipcm_shared_zone_init` with `io mapping failed`.

```bash
./run.sh create canmv-k230
./run.sh build  canmv-k230
./run.sh start  canmv-k230 --batch --steps 300000000
./run.sh test k230                         # OpenSBI 2 harts, PLIC 223, ttyS0/1, init markers
./run.sh test k230-image                   # official image to the Buildroot login
./run.sh test k230-rtos                    # Linux on CPU0 + self-built RT-Smart on CPU1
./run.sh test k230-official-rt             # Linux + the official big-core RT-Smart from p1
./run.sh test k230-sharefs                 # Linux <-> RT-Smart sharefs round trip
./run.sh test k230-probe                   # K3.0 KPU/AI2D register handshake guest probe
```

`test k230` boots the instance and checks the OpenSBI banner, the 223-source
PLIC (208 external sources) with four contexts, `ttyS0`/`ttyS1`, the Linux
memory map, and the `RHETSIM_INIT_*` markers. `test k230-image` extracts the
official image bundle and checks the Linux 5.10.4 boot, the SDHCI host, the
`mmcblk0p3` ext4 mount, `/sbin/init` and the `canaan login:` prompt.
`test k230-rtos` runs the official Linux image on CPU0 and the self-built
no-V RT-Smart firmware on CPU1 and checks both consoles, including
RT-Smart's `msh />` shell on UART3. `test k230-official-rt` does the same
with the unmodified big-core firmware extracted from the image's p1
partition (OpenSBI + RT-Smart + MPP, console on UART3); the firmware's
built-in `fastboot_app.elf` demo uses RVV, and the modelled RVV subset
runs it through model loading to its input prompt (K3b).
`test k230-sharefs` scripts both consoles: the
Linux login writes `/sharefs/linux.txt`, RT-Smart reads it and writes
`/sharefs/rt.txt`, and Linux reads that file back; the markers
`SHAREFS_LINUX_OK`/`SHAREFS_RT_OK` prove both directions.
`test k230-probe` bakes the K3.0 guest probe into the RT-Smart romfs and
runs `/bin/probe.elf` from msh: it maps the KPU/AI2D windows through
`/dev/mem`, completes the KPU ctrl/status handshake via `/dev/gnne_device`
(IRQ 189), triggers AI2D through `/dev/ai_2d_device` (IRQ 191), and
checks the KPU L2/shared SRAM windows.

Simulator validation:

```bash
./run.sh test sim                              # cargo test --workspace in src/rhetsim
./run.sh test boot riscv-virt -- --no-jit # boot test with simulator flags
./run.sh test boot-matrix riscv-virt     # custom, U74, C908 base/full
./run.sh test isa riscv-virt             # riscv-tests through JIT + interpreter
./run.sh test difftest riscv-virt        # instruction-level diff against Spike
./run.sh test smp riscv-virt --harts 4   # quick-mode 4-hart boot (shared max-hart kernel)
./run.sh test smp riscv-virt --harts 8 --mttcg --mttcg-mode fast
./run.sh test smp riscv-virt --harts 4 --sockets 2 --mttcg --mttcg-mode fast
./run.sh test x86                              # x86 KVM smoke boot (needs /dev/kvm)
./run.sh test npu-bench                        # N4 NPU benchmark report
./run.sh test k230                             # CanMV-K230 K1 boot (vendored little-core OpenSBI)
./run.sh test dpu-bench x86-kvm-dpu            # D4 DPU VF benchmark + isolation report
./run.sh test evidence x86-kvm-dpu             # P1 checker v1 + NPU/DPU evidence gate
./run.sh test evidence --full                  # + workspace tests + Spike difftest baseline
./run.sh test p1-closeout                      # P1 closeout: full 13-step matrix + report
./run.sh test a2-closeout                      # A2 closeout: domain/boundary acceptance matrix + report
./run.sh test a3-closeout                      # A3 closeout: Component API/conformance matrix + report
./run.sh test a4-closeout                      # A4 closeout: model family/fidelity/timing/metrics matrix + report
./run.sh bench --runs 3                        # boot wall time + JIT counters
./run.sh bench --compute --runs 3              # guest compute workload (add --no-jit to compare)
./run.sh bench --compute-smp --runs 3 [--mttcg] # two concurrent guest loops
./run.sh bench --intbench --harts 1,2,4,8 --runs 5 --iterations 200000 --mttcg
BOOT_MATRIX_MTTCG=1 ./run.sh test boot-matrix --no-shell # five profiles on MTTCG
```

`test sim` uses the instance worktree when present. The rhetsim `linux_boot`
integration test skips when its sibling firmware/kernel artifacts are absent; use
`test boot` for the platform-level boot check.

`test x86` builds a 64 MiB ext4 rootfs with a static BusyBox and boots the host
kernel bzImage in quick and manifest modes, checking virtio-blk,
virtio-console (hvc0 output and host stdin), virtio-rng (`/dev/hwrng` when the
host module is present) and ACPI poweroff. When `qemu-img` is available the
rootfs is converted to qcow2, booted twice through a COW overlay, and the base
image checksum is verified to stay unchanged. The kernel comes from `/boot` or
is extracted from the installed `linux-image-<release>` package and cached
under `workspace/shared/resources/x86/kernel/`; use `--kernel <bzImage>` to
override it and `--keep` to retain logs under
`workspace/shared/test/x86-smoke`. Without `/dev/kvm` the test skips with exit
code 0.

The `x86-smoke` workflow (`.github/workflows/x86-smoke.yml`) runs this test on
a self-hosted runner labeled `self-hosted, linux, x86_64, kvm`, because
GitHub-hosted runners do not expose `/dev/kvm`. The nightly schedule is
opt-in through the repository variable `X86_SMOKE_ENABLED=true`; manual
dispatch always queues so a new runner can be validated. The runner user must
be able to read and write `/dev/kvm` and have `mke2fs`, `qemu-img`,
`dpkg-deb`, a static BusyBox and the Rust toolchain installed. Smoke logs are
uploaded as the `x86-smoke-logs` artifact.

JIT tiering is controlled by `RHETSIM_JIT_HOT` (default 64): a block start is
interpreted until it has been seen that many times, then compiled. Set it to
`1` for compile-on-first. `./run.sh bench --runs N` reports wall time and the
per-hart counters (`compiles`, `compile_ms`, `fast_hits/misses`, `tier_skips`).

`./run.sh bench --compute` boots the instance interactively, waits for the
guest shell and runs a BusyBox awk integer loop (10,000 iterations by default,
`--iterations N` to change it). It reports host wall time per run and the
median, plus the JIT counters; add `--no-jit` to measure the interpreter.
Two-hart scheduling and per-hart JIT caches add run-to-run variance, so compare
medians. For a compute-bound integer benchmark, use `bench --intbench` (see
below) instead of the awk loop.

`--mttcg` opts the boot into the free-running MTTCG runtime (one host thread per
hart, a work-driven CLINT clock, WFI parking and CLINT/PLIC/UART/stdin wake
hooks). It is off by default; the sequential loop is unchanged. The default
`fast` mode on x86-64 with the JIT keeps the direct-DRAM fast TLB and uses a raw
shared DRAM with host atomics; `--mttcg-mode safe` keeps the locked-bus memory
path (the non-x86 fallback and correctness reference). `--mttcg-slice N` sets
the scheduling slice (default 1024 instructions). `--mttcg-clock div` (default)
divides each slice's clock contribution by the number of running harts so the
guest timer rate does not grow with N; `--mttcg-clock aggregate` restores the
original shared-IPC clock. `--trace exec|cpu` and single-hart manifests fall
back to the sequential loop.

`./run.sh bench --compute-smp` boots the instance, starts two concurrent BusyBox
awk loops (one per guest hart), waits for both markers and checks both sums;
combine it with `--mttcg` to measure SMP scaling. `BOOT_MATRIX_MTTCG=1` (or
`test boot-matrix --mttcg`) boots every profile on the MTTCG runtime; use
`--no-shell` there because the interactive shell probe is timing-sensitive.
Design, limits and measured numbers are in `docs/memory/mttcg.md`. The opt-in
`.github/workflows/mttcg.yml` job (workflow_dispatch or nightly) runs the
workspace tests including the atomics, the five-profile MTTCG matrix and a
report-only single/two-loop bench.

`./run.sh test smp` builds the shared `CONFIG_NR_CPUS=64` kernel variant
(`scripts/build-smp-kernel.sh`, cached by fragment content) and boots quick-mode
guests with `-smp N` for each N in `--harts`. `--sockets S` passes
`-smp N,sockets=S` instead, so the generated DTB carries a socket-level
`cpu-map` (S must divide every N); the boot checks are unchanged. It checks the
`smp: Brought up ... N CPUs` line, N `/proc/interrupts` columns, non-decreasing
timer/PLIC counts and INIT_OK. `--check-dtb-guard` also boots an N-CPU manifest
against the 2-CPU instance DTB and expects the CPU-count guard to reject it.
The variant does not change the 2-hart instance kernel, reference DTBs or
`./run.sh build`.

`./run.sh bench --intbench --harts 1,2,4,8 --runs 5 --iterations 200000
[--mttcg]` runs the freestanding integer benchmark (`tools/bench/`) one pinned
worker per hart. It boots quick mode directly (not `run.sh start`, which always
passes a manifest), stages `/bench/bench` in an appended cpio, checks the guest
selftest against `tools/bench/selftest.expected`, runs one unrecorded warmup
round, and reports job-wall and timed-loop medians, aggregate/per-hart
throughput and `scale_vs_1`/`loop_scale`. Job wall (command send to all DONE)
includes one process start per worker; the guest serializes exec/mmap for
concurrent starts, so the 8-hart wall is startup-heavy. The timed-loop window
(last BEGIN to last DONE) excludes startup but can look superlinear because
starts are staggered; use it as a diagnostic. The guest `guest_ns` uses the
shared virtual clock and is also diagnostic only. `--no-pin` skips the BusyBox
`taskset` pinning.

`test isa` fetches the pinned `riscv-tests` repository into
`workspace/shared/isa-tests/<ref>/`, builds the `rv64*-p-*` tests with the Linux
RISC-V cross toolchain, and runs each test through both the JIT and the
interpreter. The covered groups are `rv64ui/uc/um/ua/uf/ud`, `rv64uzba/zbb/zbc/zbs`,
`rv64ssvnapot`, `rv64si` and `rv64mi`, and all of them pass under both engines.
`KNOWN_FP_GAPS` in `components/cpu/rhetsim-cpu-riscv/tests/isa_compliance.rs`
is an empty escape hatch for future documented gaps; a listed test that starts
passing fails the run so the list cannot go stale.

`test difftest` builds a pinned Spike into `workspace/shared/spike/<ref>/`
(commit logging is built in), reuses the p-test ELFs from `test isa`, and
replays each test in the interpreter one instruction at a time. For every
retired instruction it compares the privilege level, PC, raw instruction,
integer/FP register writes and `fflags`/`frm`/`fcsr` writes against Spike's
`--log-commits` output; instructions that trap are absent from Spike's log and
are consumed separately. 167 of the 171 p-tests match instruction by
instruction. Four documented skips cover implementation-defined differences:
Spike lacks Sdtrig triggers, stores the instruction word in `mtval` for illegal
instructions, honours writes that clear bits in `misa`, and its `time` CSR does
not advance in the default configuration.

`test boot-matrix` boots every CPU profile (`custom`, `u74`, `c908-full`,
`advanced`) with the reference machine/DTB from the simulator source tree and
checks each run for:

- the `Linux version` and `RHETSIM_INIT_*` markers,
- two-CPU `/proc/interrupts` snapshots whose PLIC and local-interrupt counts are
  non-zero and do not go backwards,
- a signature (`Linux version` + `RHETSIM_*` lines) matching
  `env/configs/golden/boot/<profile>.txt`,
- an interactive shell (`RHETSIM_SHELL_OK` and the `/proc/cpuinfo` ISA line).

New reference profiles resolve to machine directories in the instance
worktree: `embedded/riscv-virt`, `embedded/visionfive2` (u74),
`embedded/c908-full` and `server/riscv-virt-advanced`, each with its
SoC files under `soc/`. The `custom` profile always runs the instance's own
manifest with the reference `riscv-virt` SoC DTB, independent of the profile
the instance selected.
Pass `--profiles "custom u74"` to narrow the matrix, `--no-shell` to
skip the interactive check, and `--update-golden` to refresh signatures after an
intentional boot change. CI runs the full matrix nightly and on pull requests that
touch the platform scripts or lock file
(`.github/workflows/boot-matrix.yml`); a simulator push can trigger it through a
`repository_dispatch` of type `rhetsim-dev`.

`bench` runs the boot to `RHETSIM_INIT_OK` with `RHETSIM_JIT_STATS=1`, printing
per-run wall time, guest steps, steps/s and the hart-0 JIT counters. Use
`--no-jit` for an interpreter A/B baseline.

## Shared artifacts and the root filesystem

`./run.sh create` never builds anything; it only materializes config and optional
worktrees. `./run.sh build` builds the simulator, OpenSBI and Linux, reusing
content-addressed artifacts under `workspace/shared/build/`, then assembles the
prebuilt rootfs:

- Instance `bin/` entries are symlinks into the shared cache by default. Use
  `--copy` to materialize independent copies for a self-contained instance.
- The root filesystem is a **prebuilt resource** from `rhetsim-initramfs`
  (`initramfs.cpio` at the pinned commit). The default build does not run BusyBox
  or `gen_init_cpio`; rebuilds are optional maintainer tools under `tools/initramfs/`.
- The rootfs is copied into `workspace/shared/resources/initramfs/<id>/` so every
  instance with the same input shares it.
- The kernel is built **without** an embedded initramfs. The rootfs is an external
  initrd: `instance-run.sh` passes `--initrd`, and the simulator writes
  `linux,initrd-start/end` into the DTB `/chosen` node. Changing the rootfs does not
  rebuild the kernel; the kernel and rootfs are independent artifacts.
- `./run.sh export` dereferences the symlinks, so an exported instance is
  self-contained.
- The 4/8-hart tests and the integer benchmark use a separate
  `CONFIG_NR_CPUS=64` kernel variant built on demand by
  `scripts/build-smp-kernel.sh` (fragment `smp-8hart.config`, merged after the
  instance fragment). 64 is the platform maximum: the simulator's `-smp` cap
  and the Kconfig max with `CONFIG_RISCV_SBI_V01=y` on 64-bit, so any hart
  count up to 64 works without rebuilding. It is cached like any kernel build,
  is not part of `./run.sh build`, and may be reclaimed by `cache-gc`; callers
  rebuild it. The 2-hart instance kernel now carries the same platform-max
  `NR_CPUS`; reference DTBs and goldens are unchanged.

## Build pipeline

`scripts/build-all.sh --instance <name>` runs, in order:

1. `build-simulator.sh` — `cargo build --release --bin rhetsim-cli`.
2. `build-firmware.sh` — OpenSBI `fw_jump.bin` for `generic`/RV64.
3. `build-kernel.sh` — Linux 6.1 with the instance config, no embedded initramfs.
4. Rootfs — copy the pinned/prebuilt `initramfs.cpio` from `rhetsim-initramfs`
   into the shared resource cache; no BusyBox build.

Every build stage is cached by a build ID derived from its inputs. Re-running is
cheap unless a pinned commit, config or patch changed.

## Patches

Component patches are applied without touching `repos/`:

- Global patches: `env/patches/<component>/*.patch` (all instances).
- Instance patches: `env/instances/<name>/patches/<component>/*.patch` (one
  instance).

`<component>` is `rhetsim`, `opensbi` or `linux`. Patches are named
`NNNN-short-description.patch` and applied in lexical order, global layer first.
The build scripts create a temporary git worktree at the pinned commit, apply
the patches there, build, and remove the worktree. The ordered patch set is
included in the component build ID, so only that component rebuilds when a patch
changes.

Patches cannot be combined with uncommitted tracked changes in the component
source worktree; commit or stash them first. Instance patches are copied into
`workspace/instances/<name>/config/patches/` by `./run.sh create`/`update` and
refreshed from the definition by `./run.sh update`.

Optional maintainer tools (not part of `./run.sh build`):

- `tools/toolchain/build-toolchain.sh` — soft-float musl sysroot (for an SDK that
  should carry a toolchain).
- `tools/initramfs/build-initramfs.sh` — rebuild BusyBox/initramfs from source.

When the guest kernel has `CONFIG_MODULES=y`, the default build overlays the
NPU KMD and its userspace tools into the initramfs **only if** a soft-float
`musl-gcc` exists under `workspace/shared/toolchain` (or `NPU_CC` is set; the
container image provides it at `/opt/rhetsim/toolchain`). Without that
optional toolchain the build logs a warning and keeps the base initramfs;
`./run.sh test npu`/`npu-bench` still require the toolchain.

## Important details

- The default CPU is `rhetsim-rv64imac` (I/M/A/C + S/U + Zicsr/Zifencei/Sstc,
  no F/D), so user space must use the `lp64` soft-float ABI. RISC-V CPU units
  choose a profile with `cpu_type`: `rhetsim-rv64imac` (default),
  `rhetsim-rv64-advanced` (every implemented standard extension, including
  F/D; grows as new standard extensions land), `sifive-u74`, `thead-c908`, or
  `thead-c908-full` (C908 plus Smepmp and the XThead vendor extensions).
  All registered profiles are fully implemented; the CLI rejects any profile
  whose declared extensions are not implemented.
  A distro `riscv64-linux-gnu` toolchain defaults to `lp64d` and will fault.
  Always use the sysroot's `musl-gcc` for target programs.
  `rhetsim-rv64-advanced` advertises F/D, but the default kernel is built with
  `CONFIG_FPU=n`; enable FPU in the kernel (and use an lp64d userland) before
  expecting floating-point code to run.
- The optional sysroot built by `tools/toolchain/` is static-only
  (`make install SHARED_LIBS=`); it has no `libc.so`, matching the static user
  space. `musl-gcc` generates its specs file from `lib/musl-gcc.specs.in` at run
  time, so sysroots and SDKs are relocatable.
- The kernel is built **without** an embedded initramfs. `CONFIG_INITRAMFS_SOURCE`
  stays empty; `instance-run.sh` passes the rootfs via `--initrd`, and the simulator
  writes `linux,initrd-start/end` into the DTB `/chosen` node.
- Kernel builds are out-of-tree (`make O=...`), which requires a clean source tree
  (no in-tree `.config`). Use a clean clone or a detached `git worktree`; the build
  script rejects a source tree that already has `.config`.
- Build the kernel with `make ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu-`. A bare
  `make` reconfigures the tree for the host architecture.
- The kernel defconfig is a full config captured from the working bring-up.
  Fragments are merged with the kernel's `scripts/kconfig/merge_config.sh`, so
  they can override defconfig values without duplicate-symbol
  `override: reassigning` warnings.

## Cleaning

```bash
./run.sh clean riscv-virt          # remove bin/logs/run
./run.sh clean riscv-virt --all    # remove the whole workspace
./run.sh destroy riscv-virt --yes  # remove workspace + worktrees
./run.sh gc --days 7                     # dry-run shared cache GC
```
