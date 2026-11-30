---
name: x86-kvm
description: "x86 KVM backend: bzImage/ACPI/SMP, PCI virtio-blk/net, raw and qcow2 rootfs images, and the non-obvious fixes behind each"
metadata:
  type: project
---

# x86 KVM backend

Implemented on rhetsim `dev` (`a22f5e8`); the `x86-kvm` task branch is merged
into local `dev` and pinned by dev-platform `e94113b`. Quick mode is
`-machine x86-kvm`; manifest units use `kind = "rhetsim-cpu-x86"`,
`backend = "kvm"`.

## Covered

- Flat payloads in real16/protected32/long64 and Linux bzImage (32-bit boot
  protocol, boot_params, E820, optional initrd).
- 16550 COM1 at 0x3F8/IRQ4, in-kernel PIC/IOAPIC/LAPIC and PIT, ACPI
  RSDP/RSDT/XSDT/FADT/MADT/DSDT/FACS with S5 poweroff and the FADT reset
  register (0xCF9), 1-64 vCPUs; `KVM_RUN` retries on EINTR/EAGAIN.
- Legacy CF8/CFC PCI host bridge with BAR sizing/assignment and MSI-X
  virtio-pci (common/notify/ISR/device capabilities, split virtqueue).
- virtio-blk through a `BlockDevice`: `MemoryDisk` (volatile), `RawFileDisk`
  (pread/pwrite, sync on flush, `VIRTIO_BLK_F_FLUSH`), and qcow2 v2/v3 images
  detected by magic and opened read-only behind a `CowDisk` overlay
  (`<image>.cow`: sector bitmap plus sparse raw data, persisted on flush and
  drop). Raw writes persist in place.
- virtio-net with a 12-byte header, TX gather and RX scatter; null/loopback/
  TCP-socket/TAP backends. Host RX threads kick the vCPU with SIGUSR1 and the
  run loop polls the RX queue on wake.
- ext4 rootfs from a raw image, no initrd:
  `root=/dev/vda rw rootwait rootfstype=ext4 init=/init`.

## Non-obvious fixes worth remembering

- Linux calibrates the TSC through port 0x61; the KVM PIT must be created with
  `KVM_PIT_SPEAKER_DUMMY` or boot intermittently hangs in
  `pit_hpet_ptimer_calibrate_cpu`.
- Linux requests config plus per-queue MSI-X vectors; a 1-entry MSI-X table
  fails with -ENOSPC. The virtio-pci function exposes 4 vectors.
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
- qcow2 L2 entry bit 62 marks compressed clusters; the rest of the entry is not
  a cluster offset, so reject compressed clusters instead of masking them. The
  zero flag (bit 0) is only defined for v3; unallocated entries read as zeros
  because there is no backing chain.
- The COW bitmap is persisted on flush/drop, not on every write. A clean guest
  sync (normal ext4 poweroff) survives an emulator restart; kill -9 may lose
  recent sectors, like a power cut.

## Next

- Optional: virtio-console/rng, virtio-9p host share, ECAM/64-bit BAR/INTx,
  and a self-hosted KVM CI smoke boot.
- qcow2 limits: no backing-file chains, compressed clusters, encryption or
  extended L2 entries; convert with `qemu-img convert -O qcow2` (no `-c`).
