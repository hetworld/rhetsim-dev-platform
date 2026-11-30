---
name: cpu-topology
description: Optional socket grouping in the generated DTB and how Linux maps it; no die level in the DT binding
metadata:
  type: project
---

The generated `/cpus` tree is flat by default. A `rhetsim-cpu-riscv` unit may
declare `socket = <id>` in `[units.config]`; `DtbBuilder` then emits a standard
`cpu-map`. This is opt-in: without `socket` keys the DTB is byte-compatible
with the previous flat output and Linux keeps its fallback topology.

Rules enforced at DTB generation:

- every CPU declares a socket, or none does (a partial declaration is an
  error);
- ids are contiguous from 0 because the binding names nodes `socketN`;
- multiple sockets → `cpu-map/socketN/cluster0/coreN`, each core's `cpu`
  property pointing at its `cpu@N` phandle;
- one socket → `cpu-map/cluster0/coreN` directly under `cpu-map` (the binding's
  canonical single-socket form);
- CPU phandles exist only when a cpu-map is generated.

Linux 6.1 with `GENERIC_ARCH_TOPOLOGY` (RISC-V selects it) maps `socketN` to
`physical_package_id`, `clusterN` to `cluster_id`, `coreN` to `core_id` and
`threadN` to `thread_id`. There is no die node in the DT binding: `die_id` is a
generic topology field that only x86/ACPI populates, and RISC-V does not even
expose the sysfs attribute.

Without a cpu-map, `store_cpu_topology()` falls back to `package_id = 0`
(NUMA off), `core_id = cpuid`, `thread_id = -1`, `cluster_id = -1`.

Verified with a quick-mode 4-hart/2-socket MTTCG fast boot:

```text
physical_package_id: 0 0 1 1
core_id:             0 1 0 1
cluster_id:          0 0 0 0
```

Quick mode uses `-smp <n>,sockets=<n>` (sockets must divide the hart count;
both caps are 64). The shared kernel variant and the default instance kernel
carry `CONFIG_NR_CPUS=64`, so changing the hart count does not rebuild the
kernel. `test smp --sockets S` passes the option through; `./run.sh test smp
--harts 4 --sockets 2 --mttcg --mttcg-mode fast` exercises it.

Landed in rhetsim `dev` `9a6aa08`; dev-platform `test smp --sockets` in
`89b47d9`; pin bump `7a2e4d2`. Manifest-mode boots that pass an external DTB
keep that tree; regenerate it (`--dtb-out`) to pick up the cpu-map.

See also [[current-plan]], [[linux-boot-smp]], [[mttcg]].
