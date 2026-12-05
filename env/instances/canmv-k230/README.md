# canmv-k230

K1 CanMV-K230 bring-up: the simulator's `canmv-k230` reference machine (the
CanMV-K230 board over the `k230` SoC) with two T-Head C908 harts, 512 MiB
DRAM at `0x0`, a PLIC at `0xf00000000` with 223 sources (external IDs
16–223, 208 sources) and four M/S contexts, CLINT at `0xf0400000`, and
UART0/UART3 at `0x91400000`/`0x91403000`.

Linux boots on CPU0 through the vendor K230 SDK little-core OpenSBI; CPU1
stays in OpenSBI as the big-core stub. The vendor firmware has no usable
HSM, so the kernel runs with `maxcpus=1`, and the DTB still describes both
harts for the topology checks.

## Prerequisites

- `repos/k230_sdk` v2.0 (not part of `./run.sh fetch`) or `RHETSIM_K230_SDK`
  pointing at a checkout. Only `src/common/opensbi` is built.
- The usual RISC-V cross toolchain (`riscv64-linux-gnu-*`), `cpio`, and the
  simulator build dependencies (libslirp).

## Build and run

```bash
./run.sh create canmv-k230
./run.sh build  canmv-k230
./run.sh start  canmv-k230 --batch --steps 300000000
./run.sh test k230
```

`build` installs the vendor OpenSBI payload (with the kernel embedded at
`0x08000000 + 0x200000`) as `bin/fw_jump.bin`, copies the SoC DTB to
`bin/k230.dtb`, and flattens
`platforms/reference/embedded/canmv-k230/machine.toml` to
`bin/platform.toml`. `start` loads firmware at `0x08000000`, kernel at
`0x08200000`, DTB at `0x0a000000` and initramfs at `0x0a100000`.

## K1 limitations

- The S-mode timer interrupt is not delivered under the vendor firmware, so
  the base initramfs' `sleep 1` would wait forever. The build overlays a
  simple `/init` that keeps the `RHETSIM_INIT_*` markers without sleeping.
- No PDMA, TF/SD or SRAM models yet (K2); KPU/AI2D are K3.
- `syscon-poweroff` cannot claim `pm_power_off` (SBI SRST owns it); this
  warning is harmless.

`test k230` checks the OpenSBI banner (`Platform HART Count: 2`), PLIC
223/4 contexts, `ttyS0`/`ttyS1`, the Linux memory map, the interrupt
tables, and the init markers.
