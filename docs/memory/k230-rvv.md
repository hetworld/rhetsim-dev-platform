---
name: k230-rvv
description: "K230 大核 RVV 1.0 子集：VLEN=128 向量状态/CSR、mstatus.VS 懒使能契约（stval 必须带指令字）、load/store lumop 编码、掩码逻辑/vfirst/vsetvl/段加载、官方 demo 运行进度；K4 per-CPU profile/DTB 一致性、RVV 编码 census 与解码硬化、覆盖面补全"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-06T00:55:00+08:00
---

# K230 大核 RVV 1.0 子集（K3b）

官方 CanMV big-core 的 `fastboot_app.elf`（含 libstdc++/nncase runtime）以
`-march=rv64imafdcv` 编译，RVV 1.0、VLEN=128；用户态从第一个
`std::ios_base` 构造函数起就会执行向量指令。模型实现要点：

- **状态**：32 个 128-bit 向量寄存器（每组 2×u64）、`vstart`、`vl`、
  `vtype`（bit63=vill；vsew[5:3]、vlmul[2:0]、vta/vma）、`vcsr`
  （vxsat/vxrm）；`vlenb` 只读 = 16。`vtype`/`vl`/`vlenb` 的 CSR 地址
  是只读区（0xC20–0xC22），写会触发非法指令。
- **mstatus.VS 懒使能契约**：RT-Smart 的 trap 处理在
  `illegal_inst_recoverable(stval, sp)` 里按 **stval 的低 7 位 opcode**
  判断（0x57/0x27/0x07/0x73），若 `sstatus.VS==0` 则把 VS 置 Initial 后
  重试。因此模拟器的非法指令 trap 必须把**指令字本身**放进
  `stval`/`mtval`（此前填 0 导致内核误判为不可恢复并杀掉进程）。
  执行任何向量指令后把 VS 置 Dirty（0x600）；VS=Off 时向量指令和向量
  CSR 访问都按非法指令处理（这是内核懒切换依赖的语义）。
  JIT 以 `EXIT_TRAP` 退出时 `cur_raw` 还是旧值，现在退出路径会重新取指
  （`fetch_raw_insn`），否则解释器与 JIT 的 `mtval` 不一致（JIT
  difftest 的 seed 10 暴露过）。
- **vsetvl 编码陷阱**：三种形式用 **bit30** 区分（bit31=0 → vsetvli；
  bit31=1 且 bit30=1 → vsetivli，vtypei 在 bits[29:20]、uimm 在 rs1
  字段；bit31=1 且 bit30=0 → vsetvl，vtype 取 rs2 寄存器）。最初误用
  bit25 判别，把内核恢复向量上下文的 `vsetvl x0, xVl, xVtype` 当成
  vsetivli（寄存器号变 vtype）→ vill → 后续 vse32 非法。RT-Smart 的
  `vector_encoding.h` 用 `vsetvl` 做 context restore，这个 bug 只在
  发生向量上下文切换后才会出现。
- **load/store 编码**（opcode 0x07/0x27，funct3 000/101/110/111 =
  e8/e16/e32/e64，bit25=vm，bits24:20）：
  `0x00` 普通 vle/vse，`0x08` whole-register（转 16×LMUL 字节），
  `0x0B` mask load/store（vlm/vsm），`0x10` **fault-only-first**
  （vle*ff，fault 时截断 vl、不陷入）。mop=00 unit-stride、10 strided
  （bits24:20 是 stride GPR）、01/11 indexed（bits24:20 是 index 向量）。
  **段访问**（bits31:29 = nf，nf+1 个字段）已支持 unit-stride 的
  `vlseg*/vsseg*`（含 fault-only-first）：元素 i 的字段 f 在内存
  `base + i*SEW*(nf+1) + f*SEW`，目标寄存器组起始于
  `vd + f*LMUL`。indexed/strided 段形式尚未实现。
- **掩码逻辑与归约**：OPMVV funct6=0x18..0x1F、funct3=2 是
  vmandn/vmand/vmor/vmxor/vmorn/vmnand/vmnor/vmxnor（操作数是掩码
  位向量，不是元素）；funct6=0x10、funct3=2 由 **vs1 字段**区分
  0=vmv.x.s、16=vcpop.m、17=vfirst.m。最初把这些当成普通比较/
  vmv.x.s，导致 `runtime_module::create` 的 GCC 自动向量化 strncmp
  （vle8ff/vmseq.vi/vmsne.vv/**vmor.mm**/**vfirst.m**）误判模块名
  "stackvm"，走了 activator 分支构造 k230 runtime，再用错配的模块头
  去 `find_section` → ENOENT → `terminate:load_model failed`。
- **已实现的运算**：vsetvli/vsetivli/vsetvl（含 vtype 合法化与 vill）、
  整数 vadd/vsub/vrsub/vmin(u)/vmax(u)/vand/vor/vxor/vsll/vsrl/vsra、
  比较（vmseq…vmsgt 写 mask 位向量）、vmerge/vmv.v.v/.x/.i、
  vmv.x.s/vmv.s.x、vcpop.m/vfirst.m、8 种掩码逻辑、段加载/存储；
  支持 vm=0 掩码（v0 位向量布局：元素 i 对应 v0 的 bit i）。
- **JIT**：包含向量指令的块直接 `return None`，回落到解释器；性能后续
  再优化。
- **运行进度**：修复掩码逻辑/vfirst 后模型加载成功，官方 demo 能打印
  `press 'q' to exit application!!` 并持续运行（推理/等待输入），不再
  出现 `terminate:load_model failed`；RT-Smart 的 IPCM 握手
  `<ipcm> phys 0x180000` 也能正常完成。之前把 load_model 失败误判为
  "RT 侧文件系统/资源路径问题"，实际是向量语义错误。
- **验证**：`cargo test -p rhetsim-cpu-riscv` 含 6 个向量用例
  （vsetvli+vmv+vse8、vle8+vadd.vx+vse8、掩码逻辑+vcpop/vfirst、
  vlseg2/vsseg2 段访问、vsetvl/vsetivli 三种形式、VS=Off 非法且
  stval=指令字）；JIT difftest 与 TCG 单测全过。

相关：[[k230-official-rt]]、[[k230-modeling-plan]]、[[k230-ipcm]]。

# K4.0 契约：per-CPU profile 与 DTB 一致性（2026-12-06 闭环）

- **profile 注册表独立**：`crates/rhetsim-riscv-isa`（无依赖）持有
  `IsaExtensions`/`CpuProfile`/`RiscvCpuType`；`rhetsim-tcg` 的
  `frontends/riscv/profile.rs` 只剩 re-export，manifest/DTB 层不再依赖
  Cranelift。
- **新 profile `thead-c908-v`**：`thead-c908-full` + `V`（declared 与
  implemented 都含 V），misa bit21 置位，`dts_isa` 为 full 串在 c 后加 v。
  `rhetsim-rv64-advanced` 刻意不含 V。
- **manifest 语义**：`cpu_profile` 是默认值，`merge()` 会把它物化进未显式
  声明 `cpu_type`/`isa` 的 CPU unit；每个 CPU 的**有效 profile**按
  `cpu_type → isa → 层默认 → rhetsim-rv64imac` 解析，必须 `parse` +
  `ensure_implemented`。不同 CPU 可用不同 profile。
- **DTB 校验**：SoC `isa` 是公共基线（normalize 后必须 ⊆ 每个 CPU 节点的
  `riscv,isa`）；每个节点的 ISA 必须 ⊆ 该核有效 profile 的 `dts_isa`
  （不允许 over-claim；少报允许）。节点按 `reg` 映射到 unit，缺 reg 时按
  位置并警告；重复 reg 报错；节点少于 unit 时逐项警告。`normalize_isa`
  支持 `g`/`b` 展开、首 token 的 x/z 多字母尾段、`NpM` 版本后缀。
- **平台数据**：`canmv-k230` 的 `rv-core0 = thead-c908-full`、
  `rv-core1 = thead-c908-v`；`k230.dts` cpu@0 `rv64imac`、cpu@1
  `rv64imafdcv`，`k230.dtb` 用 Linux 构建树的 dtc 重新生成（可复现原
  2548 字节布局）。RT-Smart 私有 `rt-smart.dts` 暂不改（固件按无 V 编译、
  `ENABLE_VECTOR` 关闭）。
- **运行时 V 门控**：`require_vector()` 与向量 CSR 访问同时要求
  profile 实现 V 且 `mstatus.VS != 0`；非 V profile 的 `mstatus`/`sstatus`
  VS 写入按 WARL 清零。单测覆盖非 V profile 强制 VS 后仍 trap、
  V profile misa.V 与 VS 写入。
- **验证**：`test k230`、`k230-rtos`、`k230-official-rt`、`k230-ai`
  全部 PASS；扁平 `platform.toml` 两核 profile 分别为 full/v，
  `bin/k230.dtb` 反编译为 `rv64imac`/`rv64imafdcv`。

# K4.1 census 与解码硬化（2026-12-06 闭环）

- **Census**：`RHETSIM_RVV_CENSUS=<path>`（未设置零开销）记录首次出现的
  编码类别与非法 trap。key 含 opcode/funct3/funct6/vm，并按需加入
  opcode-extension selector（funct6 0x10/0x12/0x14/0x27 的 vs1）与
  unit-stride 的 lumop/somop；stride/index 寄存器号归一化。`TRAP` 只在
  `mstatus.VS != 0` 时记录——VS=Off 的向量 trap 是内核懒使能信号，重试
  仍会再 trap 并记录。
- **基线结果（硬化后构建）**：`k230-ai` 执行 21 个唯一向量编码、0 trap；
  `k230-official-rt` 18 行 census，唯一 TRAP 是 `0x003073d7`（vsetvli）在
  VS=Off 时的懒使能信号。census 文件 SHA-256：
  ai `1619e8e8fe334717d695a65c16d59c440fdc44c714001d0d3a50a477f7d797ca`，
  official `49d6c4c11f9e8927155fb01faf1dc5655f01a02f48095b40df4fc1852a7d5acf`。
- **最终构建（含 K4.2 与 trap 过滤）**：`k230-ai` 21 HIT/0 TRAP（SHA
  `1619e8e8…d797ca`）；`k230-official-rt` 17 HIT/0 TRAP（SHA
  `989392f3c0915d28535cb031b7abae8aa229d4f463a2be17314f18d06d135a70`）。
  四个平台测试 `k230`/`k230-rtos`/`k230-official-rt`/`k230-ai` 全部 PASS。
- **静默误译（已修）**：旧实现按 funct6 单独分派，导致 FP 向量
  （OPFVV/OPFVF, funct3 1/5）被当整数执行（vfadd→vadd、vmfeq→vmseq 等）、
  定点 vaadd/vasub（0x09–0x0B, f3 2/6）被当逻辑运算、vnsrl.wv/wx 被当
  vncvt 截断、跨步 segment 静默按非 segment 执行；且未知 funct6 的非法
  检查在逐 lane 循环内，`vl==0`/全 mask 时不 trap。
- **硬化**：`alu_encoding_supported`/`ls_encoding_supported` 在逐 lane
  循环前校验（funct3 类别、funct6 合法表、selector、vm），保证未知编码
  任何 vl 下都 trap。精确修正：vncvt 仅 f3=4/vs1=0、vnsrl 显式 trap、
  vmvNr 需 vm=1、vid 仅 vs1=17、viota 为 vs1=16、whole-register 需
  vm=1 且 nf ∈ {0,1,3,7}、strided/indexed 的段形式未实现前 trap。
- **回归**：每个误译类都有 `mcause=2`/`mtval=raw` 用例（含 vl=0、全 mask
  与 FP/定点/保留操作数类别）。

# K4.2 覆盖面补全（2026-12-06 闭环）

- **whole-register / mask**：`vl<N>re*/vs<N>r*` 传输
  `(nf+1)*VLEN/8` 字节、跨寄存器组、与 LMUL/SEW 无关；
  `vlm.v/vsm.v` 为 e8、vm=1 的单寄存器掩码移动。
- **扩展与排列**：`vzext/vsext.vf2/vf4/vf8`（vs1 2/3=vf8、4/5=vf4、
  6/7=vf2，源 EEW=SEW/factor，源宽 <8 位 trap）；`viota.m`（vs2 掩码位
  的独占前缀和）；`vrgather.vv/vx/vi`（越界写 0）；`vslideup/vslidedown`
  `.vx/.vi`（处理 vd==vs2 别名）。gather/slide 为 unmasked。
- **整数**：`vdiv/vdivu/vrem/vremu .vv/.vx`（除零全 1、rem 除零返回被
  除数、INT_MIN/-1 溢出语义）。
- **内存**：indexed `vluxei/vsuxei` e8/e16/e32/e64（mop 1/3，index 与
  data 同 EEW）；跨步 segment `vlsseg/vssseg`（mop=2，nf>0，字段 f 在
  `vd+f*LMUL`，地址加 `f*EEW`）。
- **宽化整数**：`vwadd(u)/vwsub(u)` 的 vv/vx/wv/wx、`vwmulu/vwmul`、
  `vwmaccu/vwmacc/vwmaccus/vwmaccsu`，目标 EEW=2*SEW；SEW=64
  （结果 >64 位）与 `vwmulsu`（0x39/0x3A）显式 trap。
- **仍显式 trap 并记录为后续**：全部 FP 向量（OPFVV/OPFVF）、定点饱和、
  `vnsra/vnclip`、`vrgatherei16`、`vslide1*`、indexed segment、
  `vwmulsu`、SEW=64 宽化（需要 128 位中间值）、LMUL>1 的寄存器组寻址
  （现有 vreg 访问按单寄存器 16 字节布局）。
- **验证**：`cargo test -p rhetsim-cpu-riscv` 133 项、clippy
  `-D warnings` 干净；`k230-ai`/`k230-official-rt` 在最终构建上重跑
  PASS 且 census 无新增 trap。
