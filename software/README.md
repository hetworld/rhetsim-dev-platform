# software/

Guest and bare-metal software for the machines RhetSim models. None of it is
part of the simulator or linked into `rhetsim-cli`: the simulator consumes
these artifacts as inputs or runtime resources, and this platform builds and
stages them for guests.

- `hetero/firmware/` — the bare-metal RISC-V SoC endpoint firmware.
  `hetero.bin` is the prebuilt image the endpoint device model loads at
  runtime; `build.sh` rebuilds it from `hetero.c`, `start.S` and `link.ld`,
  and `build.sh --check` verifies the committed blob.
- `hetero/guest/` — the x86 guest PCI driver, examples and ABI assertions.
  The canonical UAPI header is not kept here: it lives with the device model
  in rhetsim at
  `components/accel/rhetsim-accel-riscv-soc/uapi/hetero_uapi.h` and
  `scripts/build-hetero-driver.sh` injects it into the cached build tree.

How the platform consumes this tree:

- `scripts/build-hetero-driver.sh` copies `hetero/guest/` into a
  content-addressed cache under `workspace/shared/guest-drivers/<id>/`, adds
  the UAPI header from the pinned rhetsim checkout (`RHETSIM_SRC`), and builds
  `hetero-test`, `uapi_assert` and `hetero_pci.ko`.
- `scripts/tests/x86-smoke.sh` and `scripts/instance-run.sh` point
  `RHETSIM_RISCV_SOC_FIRMWARE` at `hetero/firmware/hetero.bin` for x86 runs;
  the CLI and manifest also accept an explicit firmware path.

Keep the simulator (`repos/rhetsim`) and this software tree separate. The UAPI
header is the shared contract between them.
