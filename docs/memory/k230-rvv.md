---
name: k230-rvv
description: "K230 大核 RVV 1.0 子集：VLEN=128 向量状态/CSR、mstatus.VS 懒使能契约（stval 必须带指令字）、load/store lumop 编码、掩码逻辑/vfirst/vsetvl/段加载、官方 demo 运行进度"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T16:25:00+08:00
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
