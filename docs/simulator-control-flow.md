# 模拟器控制流：Request / MachineProvider / execute

> 状态：讨论稿 · 2026-12-10
>
> 本文只定义从命令行到运行的公共控制流，以及它和现有源码的映射。
> 产品面的场景/实例/monitor 见 `docs/platform-model.md`；Domain/Scope/
> Boundary 语义见 `docs/domain-execution-boundary-contract.md`。

## 1. 目标

把“命令行传什么 → 解析 → 执行”收敛成一条公共流程：

```text
argv
  → ParsedArgs（options.toml 驱动）
  → Request
  → MachineProvider
  → Manifest
  → execute
```

原则：

- **命令是模式**（quick / manifest / inspect），不是 machine。
- **machine 是配置/Provider**，不是公共流程里的 `if`。
- **Manifest 是组合的唯一事实源**；quick 和 manifest 只是 Manifest 的两种来源。
- **执行后端由 Manifest/ComponentClass 决定**，不由 machine 名字决定。
- 新增 machine 或组件不修改 CLI 公共流程（vision 第 2 条 / A3）。

## 2. 现状问题

当前公共流程里存在三处具体 machine 逻辑，以及三套执行路径：

| 位置 | 现状 | 问题 |
|---|---|---|
| `quick.rs::try_run` | `if config.machine == "x86-kvm" { return x86::run(...) }` | 公共 quick 流程里出现具体 machine |
| `QuickConfig::machine_name` | `match machine { "virt"…, "k230"…, "x86-kvm"… }` | 新增 machine 要改 CLI |
| `QuickConfig::cpu_profile` | 同一 `match` 决定默认 CPU | machine 和 CPU 策略写死在 CLI |
| `quick.rs` RISC-V 路径 | 合成 manifest → `boot_plan` → `boot_riscv_linux` | 正确方向，但只覆盖 RISC-V |
| `x86.rs` quick 路径 | 直接 `KvmCpu::new_*` → run | 绕过 Manifest/Realizer/ComponentClass |
| manifest 模式 x86 | `rhetsim-cpu-x86` ComponentClass | 与 quick x86 是两套构造 |
| `main.rs` | 同时做模式分发、machine 选择、manifest 加载和运行 | “命令”和“machine”混在一起 |

结果：`quick`、manifest、x86 quick 是三套动作；同一个 x86 单元有两套构造方式。

## 3. 目标控制流

### 3.1 Request

`ParsedArgs` 只负责按 `options.toml` 解析选项；随后转换成与 CLI 语法无关的
Request：

```rust
pub enum Request {
    /// QEMU 风格参数：选择一个 machine provider，再叠加覆盖项。
    Quick {
        machine: MachineRef,
        overrides: Overrides,
    },
    /// 直接加载 author/expanded manifest。
    Manifest {
        path: PathBuf,
        overrides: Overrides,
    },
    /// 只读检查：print/list/flatten/schema 等。
    Inspect {
        source: ManifestSource,
        action: InspectAction,
    },
}

pub enum ManifestSource {
    Quick { machine: MachineRef, overrides: Overrides },
    File(PathBuf),
    // 未来：Scenario(PathBuf)，见 docs/platform-model.md
}
```

`Overrides` 是 quick 参数对 machine 默认值的覆盖：

```rust
pub struct Overrides {
    pub cpu: Option<String>,
    pub memory: Option<u64>,
    pub smp: Option<usize>,
    pub sockets: Option<usize>,
    pub firmware: Option<PathBuf>,
    pub kernel: Option<PathBuf>,
    pub initrd: Option<PathBuf>,
    pub dtb: Option<PathBuf>,
    pub append: Option<String>,
    pub virtio_blk: Vec<PathBuf>,
    pub backend: Option<BackendKind>,
    pub fidelity: Option<FidelityRequest>,
    // x86 quick 的 flat payload / inner OS 等也在这里，而不是在公共流程里
}
```

### 3.2 MachineProvider

machine 的默认值（units、buses、CPU、地址、DTB、boot）由 Provider 提供：

```rust
pub trait MachineProvider {
    fn name(&self) -> &'static str;
    /// 产出 author manifest；不实例化、不执行。
    fn build(&self, overrides: &Overrides) -> Result<Manifest, Error>;
}
```

Provider 注册表：

```text
riscv-virt / riscv-virt-advanced / k230 / visionfive2 / x86-kvm / ...
```

每个 Provider 可以是：

- 引用 `platforms/reference/<machine>` 的声明式 machine；
- 或一个很小的 preset（例如 quick 模式的最小 units），但 preset 里也只
  产出 `Manifest`，不做执行；
- 未来 scenario provider 也是同一接口（`scenario.toml` → Manifest + 参数）。

`x86-kvm` 和 `virt` 是 peer，不存在“公共流程先判断 x86”的问题。

### 3.3 execute

所有 Manifest 来源最终进入同一个 `execute`：

```rust
pub fn execute(manifest: &Manifest, options: &RunOptions) -> Result<RunReport, Error>;
```

职责：

1. 展开/规范化（expander、composite）。
2. 校验（validator）。
3. Realize：按 ComponentClass 构建 units、Domain、Boundary、Power。
4. 选择执行后端。
5. 启动/推进/停止，产生日志、timeline、metrics、evidence。
6. 返回运行结果；错误和退出码由 CLI 前端统一处理。

后端的唯一选择依据是 Manifest/CPU class 的声明：

| Manifest 内容 | 后端 |
|---|---|
| `rhetsim-cpu-riscv`，deterministic scope | Deterministic（顺序 quantum 循环） |
| `rhetsim-cpu-riscv`，free-running scope | FreeRunning（MTTCG） |
| `rhetsim-cpu-x86`，`backend = "kvm"` | HostDriven（KVM） |
| Passive Domain | 无执行，仅 Boundary 同步 |

公共流程不出现 `if machine == ...`，也不出现 `if cpu == ...`；后端由配置决定。

## 4. 现有源码映射

| 现有位置 | 目标职责 |
|---|---|
| `apps/rhetsim-cli/options.toml` + `build.rs` | 保持不变：CLI 选项单一事实源 |
| `cli/args.rs` | `ParsedArgs`；不解析 machine 语义 |
| `main.rs` | argv → Request；`Inspect` 与 `execute` 分发；统一退出码 |
| `quick.rs` | quick flags → `Overrides`；向 Provider 要 Manifest；不再执行 |
| `x86.rs` | x86 MachineProvider / quick preset；产出带 `rhetsim-cpu-x86` 的 Manifest；不再直接 `KvmCpu::new_*` 跑 |
| `QuickConfig::machine_name` / `cpu_profile` | 移入对应 Provider，作为 machine 默认值 |
| `boot/root.rs` | 收敛为 `execute` 的 runner/编排；不判断 machine |
| `composition/catalog.rs` | 只做 catalog/registry 锚点；删除 `create_unit` 大 `match` |
| `boot/` 设备构造 | 迁移到 ComponentClass；`execute` 只按 class 装配 |
| `profiles/` | 平台策略；由 Manifest/profile 选择，不由 CLI 判断 |
| `rhetsim-manifest` | manifest 文档、expander、validator、boot asset plan |
| `rhetsim-platform`（建议） | Platform/Realizer/Domain/Boundary/Power |
| `rhetsim-runtime` | 执行后端 trait、scheduler、boot sequencer、MTTCG |
| `rhetsim-exec-riscv`（建议） | RISC-V 执行适配（`MttcgHart`/`MttcgPlatform`、顺序后端） |

`x86.rs` 的收敛是这条流程的关键验收：它不再是一个独立的执行器，而是
一个 provider + 后端配置；quick 和 manifest 的 x86 走同一个
`rhetsim-cpu-x86` ComponentClass。

## 5. 不变量（应进 CI）

1. `apps/rhetsim-cli` 的公共流程中禁止出现具体 machine 名字
   （`virt`、`k230`、`x86-kvm` 等）；只允许出现在 Provider 实现和
   reference manifest 中。
2. 禁止在 `cli/`/`boot/` 手写 argv 解析；选项只来自 `options.toml`。
3. quick 与 manifest 必须共享 `execute`；差异只在 Manifest 来源。
4. 设备构造必须经 ComponentClass；CLI/boot 不按 unit kind 直接 `new`。
5. 后端选择只看 Manifest/CPU class 的声明，不看 machine 名字。
6. 新增 machine：新增 Provider 或 reference manifest，不改 CLI 公共流程。

建议的 CI 检查（后续实现）：

```text
grep -R '"x86-kvm"\|"k230"\|"virt"' apps/rhetsim-cli/src \
  --include='*.rs' | grep -v 'providers/'  # 应为空
grep -R 'create_unit' apps/rhetsim-cli/src    # 目标为空
```

## 6. 迁移步骤

### Step 1 — Request / Provider 骨架

- 引入 `Request`、`ManifestSource`、`Overrides`、`MachineProvider`。
- 把 `machine_name` / `cpu_profile` 的 match 移入 Provider。
- quick RISC-V 行为不变；manifest 模式行为不变。
- 只做接线，不改执行路径。

### Step 2 — x86 quick 走同一 execute

- `x86-kvm` 变成 MachineProvider，产出带 `rhetsim-cpu-x86` unit 的 Manifest。
- quick 的 flat payload / bzImage / inner OS 参数变成 unit config。
- 删除 `quick::try_run` 里的 `if machine == "x86-kvm"` 和 `x86.rs` 的直接
  KVM 执行路径；KVM 作为 HostDriven 后端由 execute 选择。
- 验收：quick x86 与 manifest x86 使用同一个 ComponentClass 构造和同一个
  运行入口；现有 x86 测试保持通过。

### Step 3 — main/execute 收敛

- `main.rs` 只做 argv → Request 和 Inspect/execute 分发。
- `boot/root.rs` 收敛为 runner；machine 装配和循环拆分。
- `Inspect`（print/list/flatten/schema）与运行共享同一个 Manifest 来源。

### Step 4 — 组件化收尾（A3 欠账）

- 删除 `composition/catalog.rs` 的 `create_unit` 大 `match`。
- CLINT/PLIC/UART/DRAM/i2c/K230 媒体等迁成 ComponentClass。
- `execute` 完全由 catalog 驱动。

### Step 5 — 门禁

- 把第 5 节的不变量加入 CI/closeout。
- quick/manifest/x86/RISC-V 回归；A6 的证据门禁接在 `execute` 出口。

## 7. 待决策

1. `MachineProvider` 注册表放在哪：CLI composition root、`rhetsim-platform`
   还是独立的 `rhetsim-machines`/preset 模块？
2. `rhetsim-platform` 是否从 `rhetsim-manifest` 拆出（Realizer/Platform/
   Boundary/Power）。
3. x86 flat payload 是普通 unit config，还是单独的 provider/backend 变体？
4. scenario（`platform-model.md`）作为 Provider 的时间点：A6 还是 A7？
5. `rhetsim-exec-riscv` 的边界：只放 MTTCG 适配，还是也承接顺序后端。

## 8. 非目标

- 不在本文定义 monitor 命令表；它应与 `options.toml` 分开，按
  `docs/platform-model.md` 的 audience 模型设计。
- 不做动态插件 ABI（A7）。
- 不为“目录整齐”迁移文件；每一步都必须对应上面的一条不变量或验收。
