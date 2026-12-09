---
name: x86-kvm
description: "x86 KVM backend: bzImage/ACPI/SMP, PCI virtio-blk/net/console/rng, raw and qcow2 rootfs images, and the non-obvious fixes behind each"
metadata:
  type: project
---

# x86 KVM backend

Implemented on rhetsim `dev` (KVM base `a22f5e8`, virtio-console `510db69`,
virtio-rng `ad9e046`, console input `f2c2377`, MCFG/ECAM + 64-bit BARs
`0cb4a19`, INTx fallback `c31911a`, guest reboot `abe8530`, compressed qcow2
`4bbafdc`, shared disk-image crate `f510a21`, multiple virtio-blk disks
`e5ac009`, libslirp user-mode networking `6ef0ef4`, PCIe root complex
`6640ac5`, PNP0A08 + `_OSC` `3c85488`, heterogeneous RISC-V SoC M1
`f08fcef`, SoC ring `aef102b`, compressed-qcow2 tail fix `ea43032`, SoC
driver M3 `2bef7d7`, SoC DMA M4 `9e24483`/`7def98e`, SoC four-hart inner
dataplane M5-A `5de78da`/`ea405f8`, inner OpenSBI/Linux M5-B `7391aca`,
merged into `dev` and pushed, endpoint virtio-blk M5-C `46c14d6`, M5-D inner
virtio service `b539f67`, virtio-iommu M5-E1 `2f4c654` and host vDPA M5-E2
`5780c12`, all merged into `dev` and pushed; OVMF/UEFI boot `581d2cf`,
manifest-mode reboot loop `fb57edb`, fw_cfg ACPI injection `f36e9cd`,
console resize filter `33932a3`, leading screen-clear filter `99a2d66`,
virtio-pci unmapped-vector fix `0bf0e3a`, configurable virtio-iommu
`99d7b3b`, and the dev-platform pin is `99d7b3b`);
the `x86-kvm` task branch is merged into `dev`. Quick mode is
`-machine x86-kvm`; manifest units use `kind = "rhetsim-cpu-x86"`,
`backend = "kvm"`.

## Covered

- Flat payloads in real16/protected32/long64 and Linux bzImage (32-bit boot
  protocol, boot_params, E820, optional initrd).
- 16550 COM1 at 0x3F8/IRQ4, in-kernel PIC/IOAPIC/LAPIC and PIT, ACPI
  RSDP/RSDT/XSDT/FADT/MADT/DSDT/FACS with S5 poweroff and the FADT reset
  register (0xCF9), 1-64 vCPUs; `KVM_RUN` retries on EINTR/EAGAIN.
- A minimal PCIe root complex: a conventional CF8/CFC host bridge plus seven
  PCIe root ports at 00:04.0-00:1c.0 (type-1 functions with a PCIe capability,
  link up at 5 GT/s x1, one secondary bus each). virtio-pci endpoints attach
  behind them on buses 1-7 with a PCIe endpoint capability and a 16 KiB
  64-bit BAR; config and MMIO routing follow the guest-programmed secondary
  bus. ECAM covers 16 buses and MSI-X virtio-pci works as before. When MSI-X
  is disabled the functions fall back to INTA# through `_PRT` (GSIs 16-22, one
  per root port) and KVM_IRQ_LINE.
- Disk images live in the transport-independent `storage/rhetsim-disk-image`
  crate (`BlockDevice`, `MemoryDisk`, `RawFileDisk`, `Qcow2Disk`, `CowDisk`,
  `open_disk()`), shared with future virtio-scsi/NVMe models. virtio-blk
  exposes `MemoryDisk` (volatile), raw files (pread/pwrite, sync on flush,
  `VIRTIO_BLK_F_FLUSH`) and qcow2 v2/v3 images opened read-only behind a
  `<image>.cow` overlay (sector bitmap plus sparse data, persisted on flush
  and drop). Raw writes persist in place; compressed qcow2 clusters are
  inflated on read, so distribution cloud images boot without conversion.
  The platform stages a per-instance symlink at
  `workspace/instances/<name>/images/<image>`; the simulator appends `.cow`
  to that path, so each instance gets its own writable layer and a shared
  base image can back several instances. The overlay beside the shared base
  is copied once (sparse) as a seed on first use.
- virtio-blk disks are repeatable: quick mode accepts repeated
  `--virtio-blk` flags and manifest `virtio_blk` accepts a string or an array.
  Each image becomes a separate virtio-pci function in argument order
  (`vda`, `vdb`, ...), so a root disk plus a cloud-init NoCloud seed can be
  attached.
- virtio-net with a 12-byte header, TX gather and RX scatter; null/loopback/
  TCP-socket/TAP and libslirp user-mode backends. `user` (alias `slirp`) gives
  the guest 10.0.2.0/24 (DHCP 10.0.2.15, gateway/host alias 10.0.2.2, DNS proxy
  10.0.2.3), NATs TCP to the host network, forwards 10.0.2.2:<port> to the
  host's 127.0.0.1, and proxies DNS to the host resolver. Host RX threads kick
  the vCPU with SIGUSR1 and the run loop polls the RX queue on wake.
- virtio-console (single port, `/dev/hvc0`): TX buffers mirror to stdout and
  host stdin is queued in a bounded `ConsoleInput`, delivered to RX buffers
  with a vCPU kick. virtio-rng fills guest buffers from `/dev/urandom`.
- ext4 rootfs from a raw image, no initrd:
  `root=/dev/vda rw rootwait rootfstype=ext4 init=/init`.
- A PCIe endpoint can embed a four-hart RISC-V SoC with a shared-memory
  BAR, a host doorbell, MSI-X, a request/completion ring, a DMA engine with
  an IOMMU-lite whitelist, four per-hart inner job queues with PLIC
  doorbells and a versioned `/dev/hetero` guest driver package (ring,
  coherent buffers, H2D/D2H jobs, batch, CHECKSUM64/COPY64); see
  [[hetero-riscv-soc]]. The same endpoint has an opt-in `--inner-os <bundle>`
  mode that boots OpenSBI + Linux with its own CLINT/UART/PLIC and a
  64 MiB inner DRAM; M5-A bare metal remains the default. M5-C adds an
  opt-in second PCIe function on the same root port exposing virtio-blk
  backed by 16 MiB of endpoint SRAM (`--riscv-soc-virtio-blk`). M5-D adds
  `--riscv-soc-virtio-inner`: after an inner Linux service becomes ready,
  virtio-blk requests are processed by the inner SoC over a host-memory
  aperture and shared-window command channel; the host backend is a boot
  fallback.
- ACPI tables: FACS at 0xe1000 and MCFG at 0xe1100 leave room for the larger
  DSDT at 0xe0c00 (399 bytes); the MCFG end bus is 15 and the DSDT `_CRS`
  bus range is 0-15.
- ACPI reset is reported separately from poweroff. Quick mode rebuilds the VM
  and reloads the bzImage up to `--max-reboots N` (default 0 ends the run),
  keeping the console stdin queue and UART sink; devices and disk files are
  recreated. Manifest mode rebuilds the platform on a guest reset up to
  `--max-reboots` (the instance sets `[run] max_reboots = "3"`); a poweroff
  ends the run with exit 0.
- UEFI firmware boot (`--firmware`, manifest `firmware`): the flash image is
  mapped at 4 GiB, the vCPU starts at the architectural reset vector and the
  disk's own GRUB/kernel boots. The emulation adds the Q35 LPC at 00:1f.0
  (`8086:2918`, PMBASE 0x600), CMOS memory-size registers 0x34/0x35, COM1
  input, and QEMU-compatible virtio PCI details (prefetchable 64-bit BARs,
  subsystem vendor 0x1AF4 / ID 0x40+device type, zeroed unimplemented config
  space). Firmware boots also expose fw_cfg (`0x510` selector, `0x511` data)
  with `etc/acpi/tables` and `etc/table-loader`; OVMF's ACPI platform driver
  allocates the tables, patches the linker/loader pointers and checksums and
  installs FADT/DSDT/MADT/MCFG, so Linux uses the PM timer at 0x608, SMP
  topology, ECAM and ACPI S5/reset. Verified with OVMF -> GRUB -> AlmaLinux
  9.9 systemd login, cloud-init `poweroff` (exit 0) and `reboot` (reset
  honored, second boot).
- An optional generic virtio-iommu (`virtio_iommu = true`; `[distro] iommu`
  for x86-kvm) adds a `1af4:1057` function and a VIOT table via boot_params
  or fw_cfg. The boot disk is attached before the IOMMU and stays outside the
  VIOT range; virtio-rng/net are attached after it with ACCESS_PLATFORM and
  translated per endpoint/domain. Verified with OVMF: VIOT installed, rng and
  net in separate IOMMU groups, DHCP/ping and `/dev/hwrng` work, and the boot
  disk is not in any group.

## Non-obvious fixes worth remembering

- Linux calibrates the TSC through port 0x61; the KVM PIT must be created with
  `KVM_PIT_SPEAKER_DUMMY` or boot intermittently hangs in
  `pit_hpet_ptimer_calibrate_cpu`.
- Linux requests config plus per-queue MSI-X vectors; a 1-entry MSI-X table
  fails with -ENOSPC. The virtio-pci function exposes 4 vectors.
- ACPI tables live in 0xe0000-0xfffff. The XSDT grew to 68 bytes when the
  MCFG entry was added, overlapping the FADT at 0xe00c0 and panicking the
  kernel at boot. Keep the layout spread out: FADT 0xe0100, MADT 0xe0240,
  DSDT 0xe0c00, FACS 0xe0d00, MCFG 0xe0e00.
- OVMF needs the Q35 LPC at 00:1f.0 with PMBASE 0x600 and ACPI_CNTL 0x10;
  without it the firmware spins in PCI config probing. Virtio 64-bit BARs must
  be prefetchable (type bits 0xC) so OVMF assigns them above 4 GiB, the virtio
  functions need subsystem vendor 0x1AF4 and subsystem ID 0x40+device type for
  the Virtio10 driver to bind, and unimplemented PCI config bytes must read 0
  (0xFF makes 0xFFFF look like an extended capability and parsing fails).
- fw_cfg integers are big-endian on the wire: signature directory count, file
  size and selector, and the revision. A little-endian directory makes OVMF
  read the count as 0x02000000 and issue millions of REP INSB reads. Directory
  entries are 64 bytes (size, select, reserved, 56-byte name); file selectors
  start at 0x20 after the built-ins (signature 0, revision 1, directory 0x19).
- The QEMU ACPI linker/loader uses 128-byte commands: Allocate (type 1, zone,
  alignment), AddPointer (type 2, pointer file/offset/size and pointee file)
  and AddChecksum (type 3). OVMF allocates `etc/acpi/tables` in
  EfiACPIMemoryNVS, resolves the relative offsets in the XSDT entries and FADT
  X_DSDT, fixes checksums and installs the tables; checksum fields must start
  zeroed.
- EDK2 `edk2-stable202611` builds OVMF with `-t GCC` (GCC5 was removed),
  `PYTHON_COMMAND=python3`, and user-local nasm/iasl/uuid-dev. The release
  OVMF.fd is a shared uncommitted artifact under
  `workspace/shared/firmware/ovmf/`.
- A firmware reboot rebuilds the VM from the same flash image; the pflash
  variable store is not preserved yet, so UEFI variables reset on each boot.
- OVMF starts its serial console with repeated `ESC[2J` + cursor-home and a
  132-column mode set (`ESC[=3h`), then an xterm text-area resize request
  (`ESC[8;rows;colst`, observed as 56x240). Terminals archive the cleared
  (mostly empty) screen into the scrollback, so a full screen of blank lines
  appears before `BdsDxe`. `ConsoleFilter` drops the leading screen-control
  sequences until the first printable byte and drops resize requests
  anywhere, from every console mirror path (manifest `run_smp`, single-vCPU
  `flush_console`, CLI quick-mode streams); later clear/cursor/colour
  sequences pass through. The raw UART log has no blank lines; the blank
  area is purely terminal rendering.
- VIOT endpoint IDs are not sequential per device: Linux derives
  `endpoint_start + ((bus - start_bus) << 8) + devfn`. With the IOMMU on bus 2
  and rng/net on buses 3/4 the ATTACH requests use 0 and 256; the device model
  must use the same formula or the second device's IOVAs have no domain.
- Linux gives each device behind the IOMMU its own group and domain. IOVA
  translation must filter by the endpoint's attached domain; one global map
  lets another device's mapping satisfy the lookup (seen as `/dev/hwrng`
  returning zeros and virtio-net never probing until ATTACH endpoint->domain
  tracking was added).
- A queue whose driver did not request an MSI-X vector programs
  `VIRTIO_MSI_NO_VECTOR` (0xffff). Never fall back to MSI-X table entry 0:
  that is the config vector, and every request completion becomes a
  "virtio_iommu: config changed" message (the virtio-iommu request queue is
  polled, so it has no queue vector).
- OVMF does not drive virtio-iommu. Attach the boot disk before the IOMMU and
  start the VIOT PCI range at the IOMMU's bus + 1; otherwise firmware disk
  access is translated and boot fails.
- The 64-bit PCI window is a QWordMemory descriptor in the PCI0 `_CRS`;
  without it Linux keeps 64-bit BARs below 4G. The ECAM range also needs an
  E820 reserved entry ("reserved as E820 entry" in dmesg).
- Linux does not program the PCI Interrupt Line register (0x3C) by itself;
  initialize it from the `_PRT` GSI (16 + device) when the function is
  created. KVM_IRQ_LINE with level true/false matches the IOAPIC
  level/active-low entry once the guest has programmed it; reading the virtio
  ISR deasserts the line.
- A reboot rebuilds the whole VM, so every device's MSI sender and the console
  kicker point at dead state. `ConsoleInput` keeps a replaceable kicker and the
  CLI owns the stdin reader; the KVM attach method re-points it before each
  boot. Drop the old KvmCpu before creating the next one so COW overlays and
  socket/TAP backends release their files and ports.
- A guest reboot test needs its marker in the persistent rootfs; check the
  kernel command line (for example `rhetsim.reboot=1`) so other boots do not
  reset.
- Linux uses the 12-byte `virtio_net_hdr_mrg_rxbuf` whenever
  `VIRTIO_F_VERSION_1` is negotiated, even without MRG_RXBUF; a 10-byte header
  breaks RX.
- Raw AF_PACKET tests must bring the interface up (IFF_UP/IFF_RUNNING via
  SIOCSIFFLAGS) before sending, or RX_FAIL follows.
- Without an initramfs, kernel 6.8 resolves `root=/dev/vda` through
  `early_lookup_bdev` (a private devtmpfs mount), so neither an initrd nor a
  device node inside the image is required. `init=/init` bypasses /sbin/init.
- An unprivileged rootfs can be built with `mke2fs -q -t ext4 -d <dir> -F
  <img> 64M` plus a static BusyBox. `init` mounts devtmpfs/proc/sysfs,
  redirects stdio to /dev/ttyS0 and powers off with `poweroff -f` (ACPI S5).
  Check persistence from the host with `debugfs -R "cat /path" img`.
- TAP needs CAP_NET_ADMIN; an unprivileged host gets a clear error. TCP socket
  backends frame Ethernet packets with a 32-bit big-endian length.
- The final compressed qcow2 cluster's L2 entry reserves whole 512-byte
  sectors, but qemu-img can leave the file end at the actual DEFLATE stream,
  so the padded size extends past EOF. Read `min(csize, file_len - offset)`
  rather than rejecting the cluster (seen with a larger rootfs and /init).
- qcow2 L2 entry bit 62 marks compressed clusters. The entry packs the
  compressed data offset and sector count using cluster_bits-dependent fields:
  `shift = 62 - (cluster_bits - 8)`, `offset = entry & ((1 << shift) - 1)`,
  `sectors = ((entry >> shift) & ((1 << (cluster_bits - 8)) - 1)) + 1`. The
  stream is raw DEFLATE (inflate with `wbits = -15`), not zlib-wrapped; a
  `ZlibDecoder` fails with "incorrect header check". The decompressed output
  is exactly one cluster (64 KiB for typical images). The zero flag (bit 0) is
  only defined for v3; unallocated entries read as zeros because there is no
  backing chain.
- The COW bitmap is persisted on flush/drop, not on every write. A clean guest
  sync (normal ext4 poweroff) survives an emulator restart; kill -9 may lose
  recent sectors, like a power cut.
- Ubuntu's 6.8 generic kernel builds virtio-console in
  (`CONFIG_VIRTIO_CONSOLE=y`) but virtio-rng as a module
  (`CONFIG_HW_RANDOM_VIRTIO=m`). A minimal rootfs needs
  `/lib/modules/<release>/virtio-rng.ko` (it has no dependencies) for
  `/dev/hwrng`.
- virtio-rng has no request header or status byte; the used-ring length is the
  number of bytes filled. virtio-console TX reports used length 0, like
  virtio-net TX.
- virtio-console output goes straight to process stdout, independent of the
  COM1 `--uart-log`/mirror path; log interleaving is expected. The smoke init
  does the hvc0 handshake before emitting ttyS0 markers and then sleeps, so
  the UART FIFO drains first.
- Host input is delivered as soon as guest RX buffers exist, which is before
  userspace opens `/dev/hvc0`; the tty layer drops bytes received before the
  open. Tests that feed input must wait for a guest marker written to hvc0
  after the port is open (a FIFO plus a log-watching writer works).
- libslirp is not thread safe. The `user` backend owns one worker thread:
  guest frames arrive over a channel, the worker calls `slirp_input`, runs
  `slirp_pollfds_fill`/`slirp_pollfds_poll`, fires libslirp timers and hands
  `send_packet` frames to the RX queue. A nonblocking pipe wakes the poll loop
  on TX and shutdown. The `SlirpCb` table and the callback context are boxed
  and live for the whole `Slirp` lifetime because libslirp stores pointers to
  them. The 4.6.1 API uses config version 1; the `libslirp-sys` 4.2.1 struct
  has a trailing `disable_dhcp` field that 4.6.1 ignores.
- libslirp emits an IP frame to the guest only after resolving the guest MAC
  in its ARP table; a guest that sends IP traffic without any prior ARP
  exchange gets an ARP request and a queued packet instead. Unit tests must
  prime the table with a gateway ARP request (real guests do this naturally).
- libslirp timers: `clock_get_ns` is nanoseconds but `timer_mod` takes
  milliseconds (libslirp divides the clock by `SCALE_MS`). The timer callbacks
  only drive the IPv6 RA timer in 4.6.1; in6 is disabled here.
- PCIe root ports must be separate *devices*, not functions of one device:
  Linux's `_PRT` parser (`acpi_pci_irq_check_entry`) matches the `_PRT` address
  by device number and ignores the function, so per-function entries would all
  collapse to the first GSI. The root ports are at 00:04.0, 00:08.0, ...,
  00:1c.0; all device numbers are multiples of four so an endpoint's INTA#
  swizzles to the root port's INTA#. Also set the multifunction bit when
  functions are used, or Linux never scans functions 1-7.
- The host bridge uses `_HID PNP0A08` with `_CID PNP0A03` and a minimal
  `_OSC`. Linux's ACPI PCI root scan handler matches only PNP0A03, so a
  PNP0A08 bridge without the compatible `_CID` is created by the non-ACPI
  x86 root path; the root bus then has no ACPI companion and `_PRT` lookups
  fail with "can't derive routing for PCI INT A". The `_OSC` method (PCIe
  UUID, revision 1, grants only PCIe capability control) succeeds and dmesg
  shows `_OSC: OS now controls [PCIeCapability]`; the ACPI root bridge covers
  bus 00-0f and the `_PRT` GSIs resolve.
- A 64-bit non-prefetchable BAR placed behind a root port lands inside the
  root bus's 32-bit MMIO window (0x80000000): the type-1 non-prefetchable
  bridge window is 32-bit only. The 64-bit `_CRS` window is not used by these
  BARs.
- The `/proc` PCI scan test payload in `apps/rhetsim-cli/tests/x86_kvm.rs`
  reads bus 1 (`0x8001_0000`) now that endpoints live behind root ports.
- The simulator links libslirp, so `pkg-config`, `libslirp-dev` and
  `libglib2.0-dev` are host prerequisites for every build (the net crate is
  part of rhetsim-cli). `slirp.pc` has `Requires: glib-2.0`, so the glib
  development package is needed for pkg-config even though linking only uses
  `-lslirp`.
- Static busybox 1.30.1's `wget -T 10` segfaults in the guest before
  connecting (a null write in its timeout path); plain `wget`, `nc` and
  `ping` work. The smoke test omits `-T` and checks the HTTP body fetched via
  10.0.2.2.

## Smoke test

`./run.sh test x86` (dev-platform `5ae20cb`) builds the pinned simulator,
creates a 64 MiB ext4 rootfs with a static BusyBox, and boots the host kernel
bzImage in quick and manifest modes. The M5-B run adds two inner-OS boots
(quick and manifest) when `--inner-os <dir>` or `--build-inner-os` is given;
the outer init waits 90 s and the inner UART is checked for OpenSBI, Linux,
4 CPUs and `RHETSIM_INIT_OK`. The M5-C boots additionally check
`/dev/vdb` (32768 sectors), a 64 KiB vda→vdb→readback comparison and the
`virtio_blk ... vdb ... 32768` dmesg line. The M5-D quick/manifest boots
wait 90 s and require `M5D_SERVICE_READY` plus at least one
`M5D_SERVICE_CMD` in the inner UART log. It asserts `/dev/vda`, hvc0 output and
host stdin (a FIFO writer waits for the guest's READY marker), `/dev/hwrng`
when the host virtio-rng module exists, persistence across boots, and ACPI
poweroff. A further `pci=nomsi` boot checks the INTx fallback, and a
`rhetsim.reboot=1` boot with `--max-reboots 1` checks that the guest resets and
boots twice, and a multi-disk boot (a 1 MiB scratch image, in quick and
manifest modes) checks `/dev/vdb`. When
`qemu-img` is available it also converts the rootfs to
qcow2, boots it twice through the `<image>.cow` overlay, and verifies that the
base image checksum is unchanged and the overlay was created; a third boot uses
`qemu-img convert -c` to exercise compressed clusters. The kernel comes
from `/boot` or is extracted from the
installed `linux-image` package and cached under
`workspace/shared/resources/x86/kernel/<release>`; logs are kept under
`workspace/shared/test/x86-smoke` with `--keep`. A user-mode network boot
(`--virtio-net --net-backend user`) runs busybox `udhcpc`, pings 10.0.2.2 and
fetches `http://10.0.2.2:<port>/hello.txt` from a Python HTTP server on the
host loopback, asserting `NET_DHCP_OK`, `NET_PING_OK` and `NET_HTTP_OK`. The
quick boot also asserts `PCIe Root Port` and `PCIe Endpoint` in dmesg. A
heterogeneous boot (`--riscv-soc`, quick and manifest) maps the RISC-V SoC
BAR and asserts the four hart slots and the doorbell echo. The M5-B inner bundle is built by `scripts/build-inner-os.sh` and cached
under `workspace/shared/inner-os/<id>`; the M5-A hetero guest
driver is now built from the dev-platform `software/hetero/guest/` through
`scripts/build-hetero-driver.sh` (content-addressed under
`workspace/shared/guest-drivers/<id>`), and the boot runs `ring`, `ioctl`,
`dma`, `batch` and `inner`; a private image copy adds a hetero reboot boot
that runs the suite on both sides of an ACPI reset (the inner batch/match
markers must appear twice). `--require-driver` /
`X86_SMOKE_REQUIRE_DRIVER=1` makes missing gcc-12 or kernel headers fatal
instead of silently skipping the module. The test skips without `/dev/kvm`.
The `x86-smoke` workflow (dev-platform
`02ed010`) runs it on a self-hosted runner labeled `self-hosted, linux,
x86_64, kvm`; the nightly schedule is gated by the repository variable
`X86_SMOKE_ENABLED=true`, and manual dispatch can validate a newly registered
runner. The runner needs `libslirp-dev`/`libglib2.0-dev` (checked by a
workflow step).

## Construction layering (2026-12-10)

Manifest-mode construction moved out of the CLI (rhetsim `a6f9d5f`):

- `components/cpu/rhetsim-cpu-x86/src/manifest.rs` owns flat/bzImage/firmware
  construction, virtio attachment, the RISC-V SoC endpoint and FLR sink
  resolution. It is registered as the `rhetsim-cpu-x86` `ComponentClass` in
  the builtin catalog; the CLI's legacy registry entry is gone.
- `apps/rhetsim-cli/src/x86_manifest.rs` was deleted. `apps/rhetsim-cli/src/
  x86.rs` remains the quick-mode front-end (flags, stdout, timeline) and
  re-exports the bzImage constants from the component.
- `ComponentBuildCtx` / `Realizer` now carry an optional process timeline;
  `build_platform` passes `--timeline` through to the class factory.
- KVM remains a component feature; on hosts without it the class still
  exists, but realization reports `NotSupported`.
- Verified with `cargo test -p rhetsim-tests --test cli-x86_kvm` (synthetic
  bzImage manifest boot through the class), the moved component tests
  (`cargo test -p rhetsim-tests --test components-cpu-x86-*`),
  `cargo test -p rhetsim-components`, and the x86 smoke quick + manifest
  boots (both reach init and poweroff; the optional hetero driver package is
  unavailable on this host, so the smoke gate stops at its HETERO marker).
  `dc-1 --no-boot` passes with the class-built x86 host.

## Next

- M5-E1 (merged locally as `2f4c654`) adds virtio-iommu, ACPI VIOT and
  `VIRTIO_F_ACCESS_PLATFORM` IOVA translation for the endpoint virtio-blk
  function. M5-E2 (`5780c12`) hands the function to the host Linux vDPA
  subsystem (`vdpa`/`vp_vdpa`/`virtio_vdpa`/`virtio_blk`), so the smoke
  stages the guest modules and `/usr/sbin/vdpa` and checks the vDPA
  control plane plus the vdb data path. Follow-ups: broader inner-owned
  virtqueues and multi-queue endpoints.
- Deferred: virtio-9p host share. Optional follow-ups: hostfwd CLI flags
  (libslirp already supports them) and a `RHETSIM_SLIRP_DNS`-style resolver
  override for offline DNS tests. The next product milestone is the P3 SDK.
- qcow2 limits: no backing-file chains, encryption or extended L2 entries;
  compressed clusters are supported. `qemu-img check`/`convert` are still the
  quick way to detect truncated downloads.
