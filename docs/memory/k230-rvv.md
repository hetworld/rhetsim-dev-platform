---
name: k230-rvv
description: "K230 大核 RVV 1.0 子集：VLEN=128 向量状态/CSR、mstatus.VS 懒使能契约（stval 必须带指令字）、load/store lumop 编码、官方 demo 运行进度"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T15:30:00+08:00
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
- **load/store 编码**（opcode 0x07/0x27，funct3 000/101/110/111 =
  e8/e16/e32/e64，bit25=vm，bits24:20）：
  `0x00` 普通 vle/vse，`0x08` whole-register（转 16×LMUL 字节），
  `0x0B` mask load/store（vlm/vsm），`0x10` **fault-only-first**
  （vle*ff，fault 时截断 vl、不陷入）。mop=00 unit-stride、10 strided
  （bits24:20 是 stride GPR）、01/11 indexed（bits24:20 是 index 向量）。
  先实现 unit-stride/whole-register/strided/fault-only-first；indexed
  尚未实现。
- **已实现的运算**：vsetvli/vsetivli/vsetvl（含 vtype 合法化与 vill）、
  整数 vadd/vsub/vrsub/vmin(u)/vmax(u)/vand/vor/vxor/vsll/vsrl/vsra、
  比较（vmseq…vmsgt 写 mask 位向量）、vmerge/vmv.v.v/.x/.i、
  vmv.x.s/vmv.s.x；支持 vm=0 掩码（v0 位向量布局：元素 i 对应 v0 的
  bit i）。
- **JIT**：包含向量指令的块直接 `return None`，回落到解释器；性能后续
  再优化。
- **运行进度**：官方 demo 现在能执行到打印 `press 'q' to exit
  application!!`、`terminate:load_model failed`（模型加载失败是 RT 侧
  文件系统/资源路径问题，不是向量语义）。随后 terminate 路径有大量
  内核向量代码在 VS=0 下触发非法指令、由内核懒使能后重试（每次系统
  调用/切换都会发生），属当前实现的已知热路径开销。
- **验证**：`cargo test -p rhetsim-cpu-riscv` 含 4 个向量用例（vsetvli+
  vmv+vse8、vle8+vadd.vx+vse8、VS=Off 非法且 stval=指令字）。

相关：[[k230-official-rt]]、[[k230-modeling-plan]]、[[k230-ipcm]]。
