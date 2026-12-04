---
name: m5e-vdpa-iommu
description: M5-E IOMMU/vDPA plan archive with outcome and corrections
status: archived
metadata:
  type: project
---

# M5-E plan archive

This is the original M5-E plan (IOMMU + vDPA), kept as the design archive.
Outcome (2026-12-01): E1 `2f4c654`, E2 `5780c12`, both merged into `dev`
and pushed; the plan's "virtio-iommu device type 40 / PCI ID 1af4:1068"
was wrong and was implemented as virtio type 23 / `1af4:1057`. Linux
delivers IOMMU requests as an out descriptor plus a writable status tail,
which the device handles as a split chain. A follow-up added the
`x86-kvm-dpu` dev-platform instance and inner-UART keyboard input
(`b2a1092`, dev-platform `221718f`); see
[[hetero-soc-instance]].

---

# M5-E：完整 vDPA/IOMMU（两个独立任务）

## Context

M5-D 已把 virtio-blk 数据面移入 M5-B 内层 Linux，但仍使用宿主内存 aperture 直连，没有面向 outer Linux 的 IOMMU，也没有接入宿主 vDPA 子系统。M5-E 要补齐：

1. **IOMMU 任务**：virtio-iommu PCI 设备 + ACPI VIOT + `VIRTIO_F_ACCESS_PLATFORM`，让 outer Linux 通过标准 IOMMU 子系统管理 endpoint virtio-blk 的 IOVA。
2. **vDPA 任务**：让 outer Linux 的 vDPA 子系统识别 endpoint，使用 `vp_vdpa` 管理设备，并通过 `virtio_vdpa` + `virtio_blk` 得到可用块设备。

按用户要求拆成两个任务、分别提交；IOMMU 先行，vDPA 依赖 IOMMU。

**基线**：本地 `hetero-m5d-inner-virtio`（`b539f67`）先合并到本地 `dev`（不 push）。E1 从该 `dev` 建立任务分支并提交；E1 合并到本地 `dev` 后，E2 再从 `dev` 建立任务分支并提交。两个任务分别保持可独立验证、独立提交。

## 任务 E1：virtio-iommu + VIOT + ACCESS_PLATFORM

### 设计

- 在 endpoint 所属 root port 前增加一个独立的 **virtio-iommu PCI function**：
  - 作为第一个 PCI device 挂到 root port bus 1，BDF `01:00.0`。
  - 复用 `VirtioPci`/`VirtioBackend`，device type 40，PCI ID `1af4:1068`，2 个 virtqueue（request 0、event 1），4 个 MSI-X 向量。
- ACPI 增加 **VIOT** 表：
  - VIOT 位于 `0x000e_1200`，RSDT/XSDT 增加一项。
  - PCI range node：segment 0，BDF `0x0200..0x0fff`（bus 2-15），`endpoint_start=0`，`output_node` 指向 IOMMU node。
  - Virtio-iommu PCI node：segment 0，BDF `0x0100`（bus 1 function 0）。
  - 这样 outer Linux 的 VIOT parser 把 bus 2-15 的所有 PCI device 关联到该 virtio-iommu；virtio-iommu 自己位于 bus 1，不在自己的 range 内。
- virtio-iommu backend：
  - features：`VIRTIO_F_VERSION_1 | VIRTIO_IOMMU_F_MAP_UNMAP`。
  - device config：`page_size_mask=1<<12`，`probe_size=0`，`bypass=0`。
  - request queue 0：处理 ATTACH/DETACH/MAP/UNMAP；event queue 1 不做数据。
  - ATTACH 记录 endpoint/domain；MAP/UNMAP 更新共享 `IovaMap`；status 写回 request 的 tail。
  - 不支持 PROBE（不广告该 feature）。
- IOVA 翻译：
  - 新增 `IovaMap`（区间表）和 `IovaGuestMem`（实现 `GuestMem`），将 IOVA 范围翻译为 outer GPA。
  - endpoint virtio-blk function 的 `VirtioPci` 使用 `IovaGuestMem`；它的 queue 地址、descriptor、used ring 都走翻译。
  - endpoint backend features 增加 `VIRTIO_F_ACCESS_PLATFORM`（bit 33）。
  - M5-C host `VirtioBlk` 直接使用 `IovaGuestMem` 完成数据面；M5-D `InnerVirtioBlk` 在提交 inner command 前用 `IovaMap` 把 descriptor 地址翻译成 GPA。
- 启动顺序：
  - `build_bzimage_cpu` 在 `BzImage::load` 前先 attach virtio-iommu（占用 bus 1），把 VIOT BDF 传给 `BzImageOptions`；`acpi::install` 构建 VIOT。
  - 之后 attach root disk/console/rng 和 endpoint（bus 2+），它们落在 VIOT range 内。
  - `--riscv-soc-iommu` / manifest `riscv_soc_iommu` 启用；要求 `--riscv-soc` 且至少启用 M5-C 或 M5-D virtio-blk。
- 兼容性：
  - 未启用 IOMMU 时，`VirtioPci` 仍使用原始 `GuestMem`，M5-A/B/C/D 行为不变。
  - VIOT/ACPI 只在 E1 模式构建。

### 关键文件

- `components/cpu/rhetsim-cpu-x86/src/acpi.rs`：VIOT 表、RSDT/XSDT、`install` 签名。
- `components/cpu/rhetsim-cpu-x86/src/bzimage.rs`：`BzImageOptions` 增加 VIOT IOMMU BDF。
- `components/cpu/rhetsim-cpu-x86/src/kvm.rs`：
  - `add_virtio_iommu()`（在 bzimage load 前调用）
  - `iommu_map` 状态、attach 顺序、endpoint backend wrapper
  - 新增 `iommu.rs`（`IovaMap`、`IovaGuestMem`、`VirtioIommu` backend）
- `components/virtio/rhetsim-virtio/src/pci.rs`：如需暴露 feature/queue 或 `GuestMem` 适配。
- `tools/rhetsim-cli/src/{quick.rs,x86.rs,x86_manifest.rs,main.rs}`：`--riscv-soc-iommu`、`riscv_soc_iommu`。
- `scripts/tests/x86-smoke.sh`：E1 boot/断言。

### E1 验证

- E1 quick boot：`--riscv-soc --riscv-soc-virtio-blk --riscv-soc-iommu`（M5-C host backend，避免依赖内层启动）。
  - outer dmesg 出现 `virtio-iommu`，`/sys/kernel/iommu_groups` 非空；
  - endpoint virtio-blk 使用 ACCESS_PLATFORM，`/dev/vdb` 数据读写匹配；
  - `RHETSIM_X86_SMOKE_RISCV_VIRTIO_{VDB_OK,MATCH,STATUS=0}`。
- 单元测试：
  - VIOT 表字节布局/校验和；
  - `IovaMap` 映射/UNMAP/越界；
  - virtio-iommu 请求解析和 status；
  - `IovaGuestMem` 翻译。
- E1 独立提交，提交信息以 `feat(iommu): ...` 开头。

## 任务 E2：宿主 Linux vDPA 子系统

### 设计

- 复用 E1 的 virtio-iommu/ACCESS_PLATFORM。
- outer Linux rootfs 增加 vDPA 运行件（仅 vDPA smoke boot）：
  - 模块：`vdpa.ko`、`vp_vdpa.ko`、`virtio_vdpa.ko`；`virtio_blk` 已 built-in。
  - `/usr/sbin/vdpa` 及其 `libmnl`/`libcap`/libc/动态 loader；或使用等价静态测试工具。
- 启动流程：
  1. 内层 M5-D 服务先启动（`M5D_SERVICE_READY`）。
  2. outer Linux 定位 endpoint function 1（hetero function 0 的 sibling，`1af4:1042`）。
  3. 从 `virtio-pci` unbind，加载 vDPA 模块，使用 `driver_override=vp-vdpa` 或 `new_id` 绑定 `vp-vdpa`。
  4. `vdpa mgmtdev show` / `vdpa dev add name blk0 mgmtdev pci/<bdf>` 创建 vDPA device。
  5. `virtio_vdpa` 绑定，`virtio_blk` 得到 `/dev/vdb`。
  6. 复用 64 KiB `/dev/vda`→`/dev/vdb`→readback 测试；ACPI poweroff。
- 数据面：`virtio_blk`→`virtio_vdpa`→`vp_vdpa`→endpoint `VirtioPci`→M5-D `InnerVirtioBlk`→内层 Linux 服务；IOMMU 翻译由 E1 负责。
- 选项：
  - `--riscv-soc-vdpa` / manifest `riscv_soc_vdpa`。
  - 要求 `--riscv-soc-iommu`、`--riscv-soc-virtio-inner`、`--inner-os`（M5-D）。
  - 未启用 vDPA 时 M5-A/B/C/D 不变。
- smoke 选项：
  - `--vdpa` / `X86_SMOKE_VDPA_DIR` 或 `--build-vdpa`；
  - rootfs 只在 vDPA boot 时附加模块/tool/libs；
  - cmdline `rhetsim.riscv_vdpa=1`；
  - 断言 `vdpa mgmtdev show`、`vdpa dev show`、`/dev/vdb` 数据匹配、内层 `M5D_SERVICE_CMD`。
- CI 单独变量 `X86_SMOKE_VDPA_ENABLED`；runner 需有对应 host kernel 模块、`/usr/sbin/vdpa` 和 libs。

### 关键文件

- `scripts/tests/x86-smoke.sh`：vDPA rootfs staging、BDF 定位、模块加载、vdpa 命令和断言。
- `tools/rhetsim-cli/src/{quick.rs,x86.rs,x86_manifest.rs,main.rs}`：`--riscv-soc-vdpa` / manifest。
- `.github/workflows/x86-smoke.yml`：opt-in vDPA gate。
- `docs/memory/hetero-riscv-soc.md`、`x86-kvm.md`、`current-plan.md`、`MEMORY.md`。
- E2 依赖 E1 的 IOMMU 代码；不重复实现翻译。

### E2 验收

- outer Linux：
  - endpoint function 1 由 `vp-vdpa` 绑定，不再由 `virtio-pci` 绑定；
  - `vdpa mgmtdev show` 有 `pci/<bdf>`；
  - `vdpa dev show` 有 `blk0`；
  - `virtio_vdpa` + `virtio_blk` 创建 `/dev/vdb`；
  - 64 KiB 写入/读回匹配，ACPI poweroff。
- 内层 UART：`M5D_SERVICE_READY` 和至少一条 `M5D_SERVICE_CMD`，证明数据面在内层。
- IOMMU 仍启用；`/sys/kernel/iommu_groups` 包含 endpoint。
- E2 独立提交，提交信息以 `feat(vdpa): ...` 开头。

## 里程碑与提交

| 任务 | 内容 | 提交 |
|---|---|---|
| 前置 | M5-D `b539f67` 合并到本地 `dev`（不 push） | — |
| E1.1 | VIOT/ACPI + virtio-iommu function + IOVA map | — |
| E1.2 | ACCESS_PLATFORM + host/inner endpoint 翻译 + smoke | `feat(iommu): ...` |
| E1 合并 | E1 合并到本地 `dev`（不 push） | — |
| E2.1 | rootfs vDPA 模块/tool staging、vp_vdpa bind、vdpa 控制面 | — |
| E2.2 | virtio_vdpa/virtio_blk 数据面 + smoke/docs | `feat(vdpa): ...` |

两个任务分别有独立提交、独立验证记录；推送/pin 在用户要求时按批次进行。

## 验证

```bash
SIM=/home/leo/leo/workspace/rhetsim-dev-platform/workspace/instances/riscv-virt/src/rhetsim
cd "$SIM"
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace

# E1
cd /home/leo/leo/workspace/rhetsim-dev-platform
RHETSIM_SRC="$SIM" scripts/build-simulator.sh
X86_SMOKE_REQUIRE_DRIVER=1 ./run.sh test x86 --sim <cli> --iommu --keep

# E2（需 M5-D bundle）
M5D="$(scripts/build-inner-os.sh --m5d)"
X86_SMOKE_M5D_DIR="$M5D" X86_SMOKE_VDPA=1 \
  X86_SMOKE_REQUIRE_DRIVER=1 ./run.sh test x86 --sim <cli> --keep

# 额外
cd /home/leo/leo/workspace/rhetsim-dev-platform/software/hetero/firmware && ./build.sh --check
cd /home/leo/leo/workspace/rhetsim-dev-platform && ./run.sh test smoke
```

日志断言：

```text
E1: virtio-iommu / iommu_groups / /dev/vdb match
E2: vdpa mgmtdev show contains pci/<bdf>
    vdpa dev show contains blk0
    vp-vdpa bound to endpoint BDF
    virtio_blk ... vdb ... 32768
    M5D_SERVICE_READY / M5D_SERVICE_CMD
    RHETSIM_X86_SMOKE_RISCV_VIRTIO_{VDB_OK,MATCH,STATUS=0}
```

## 风险与缓解

- **VIOT/ACPI 布局错误**：VIOT node_offset/output_node 是 byte offset；unit test 精确校验表字节；先以 E1 quick boot 验证 `virtio-iommu` probe。
- **virtio-iommu 不关联 endpoint**：VIOT 只覆盖 bus 2-15，IOMMU 自身 bus1；检查 `iommu_groups` 和 endpoint fwspec；必要时缩小 BDF range。
- **IOVA 翻译不完整**：`IovaGuestMem` 覆盖 queue/descriptor/used ring；`IovaMap` 支持 MAP/UNMAP 和越界错误；数据 smoke 验证。
- **vp_vdpa 绑定失败**：先 unbind virtio-pci；`driver_override=vp-vdpa`/`new_id`；检查 `vp_modern_probe` 的 modern capabilities 和 notify mapping。
- **vDPA 模块/工具依赖**：rootfs 只在该 boot staging 模块和 libs；缺依赖时 smoke 明确 SKIP/失败；CI 用独立 gate。
- **virtio_vdpa 数据面不走内层**：断言 `M5D_SERVICE_CMD` 和 `/dev/vdb` 数据同时成立；否则只算控制面。
- **两个任务互相污染**：E1 不依赖 E2；E1 单独提交/验证，E2 从 E1 合并后的 dev 派生。
- **M5-D 未推送**：前置合并只在本地；push/pin 等用户指示。

## 不在范围

- 真正的 vhost-user/VM 消费者（E2 使用 `virtio_vdpa`/`virtio_blk` 标准路径）。
- virtio-net vDPA、多队列、SR-IOV/VF、动态热插拔。
- 完整 ACPI IORT/ARM SMMU；只实现 virtio-iommu + VIOT。
- 改写 M5-A/B/C/D 默认 ABI 或模式。
