---
name: k230-kpu-isa
description: "K230 KPU（GNNE）内部 ISA 编码闭环（K3.1）：16/32 位混合、7 位 opcode、字段 LSB-first、97 个编码类、selector 枚举、伪指令展开、kpu-disasm 与 golden .sc 验证"
metadata:
  node_type: memory
  type: project
  modified: 2026-12-05T20:30:00+08:00
---

# K230 KPU 内部 ISA（K3.1 编码闭环）

## 结论

- kmodel v7 的 `k230` 模块 `.text` 是 nncase 私有 **16/32 位混合 ISA**：
  每条指令以 **7 位 opcode** 开头（bits[6:0]），其余字段按 **LSB-first**
  紧排；取指宽度只由 opcode 决定，与 RISC-V 的 16/32 位编码无关。
- 共 **48 个 opcode、97 个编码类**；同一 opcode 的多个类由 `funct3`/
  `funct4`/`funct5` 字段（selector）区分。
- 编码表来源是权威的：从 nncase 2.10.0 的 `Nncase.Modules.K230.dll`
  反编译源码中每个 `InstructionOp` 类的
  `Serialize(BinaryWriter, Call)` 提取 `BitWriter.Write<T>(field, width)`
  的顺序与宽度；selector 取自各指令静态工厂方法的默认枚举参数。
- 运行时**不重编码**：gmodel dump 的 `f30` 程序与 kmodel `.text` 字节
  一致，张量地址只在每次推理前 patch 进内存中的程序（K3.0 结论）。解释
  器必须执行 `enable` 时刻的内存映像，不能只预解码静态 kmodel。
- 验证：toy kmodel **340/340** 条、官方 `test.kmodel` **31 函数 43547
  条**全部解码（0 unknown、0 边界错误）；与 nncase `dump_asm` 的 `.sc`
  汇编清单按编译器伪指令规则展开后逐操作数比对 **340/340 一致**。

## 指令格式

- **16 位指令**（opcode）：`0x01 INTR`、`0x03 END`、`0x05 FENCE`、
  `0x07 FENCE_I`、`0x41 CCR_DECL`、`0x43 CCR_SET`、`0x45 CCR_CLR`、
  `0x49 MMU_SETID`、`0x4b DM_CONF_BROADCAST`、`0x4d PU_COMPUTE`、
  `0x4f PU_PDP0_COMPUTE`、`0x51 AI2D_COMPUTE`。
- **32 位指令**：opcode 之后从 bit 7 开始按字段顺序打包，字段宽度之和
  = 25。
- **字段类型**：`x` = GP 寄存器（x0..x31；枚举第 33 项 `invalid`），
  `ss` = shape 寄存器 ss0..ss7，`i` = 无符号位段/立即数，`e` = 枚举。
  编码层只存无符号位段；符号性由指令语义决定（如 ADDI 的 imm12 按有
  符号扩展，见伪指令展开）。
- **selector 字段**：opcode `0x06/0x08/0x0c/0x10/0x60` 用 `funct3`，
  `0x50/0x5a/0x5e` 用 `funct4`，`0x62` 用 `funct5`。
- Rust 表：`components/accel/rhetsim-accel-kpu/src/isa.rs`
  （`INSTRUCTIONS`、`Decoded`、`decode()`、`selector_field()`、
  `is_16bit()`；`Decoded.values` 上限 `MAX_FIELDS = 16`，因为
  `PU_COMPUTE_CONF` 有 9 个字段）。

## 完整编码表

保留字段（`reserved*`）未列出。`sel` 是该类在共享 opcode 中的 selector
值（独享 opcode 的类为类内默认值，不参与选择）。

| opcode | 助记符 | 位 | sel | 字段（宽:类型） |
|---|---|---|---|---|
| `0x01` | `INTR` | 16 |  | rs:5x |
| `0x02` | `LUI` | 32 |  | rd:5x imm:20i |
| `0x03` | `END` | 16 |  | rs:5x |
| `0x04` | `AUIPC` | 32 |  | rd:5x imm:20i |
| `0x05` | `FENCE` | 16 |  |  |
| `0x06` | `LB` | 32 | 3 | rd:5x rs:5x funct3:3e offset:12i |
| `0x06` | `LBU` | 32 | 4 | rd:5x rs:5x funct3:3e offset:12i |
| `0x06` | `LH` | 32 | 1 | rd:5x rs:5x funct3:3e offset:12i |
| `0x06` | `LHU` | 32 | 2 | rd:5x rs:5x funct3:3e offset:12i |
| `0x06` | `LW` | 32 | 0 | rd:5x rs:5x funct3:3e offset:12i |
| `0x07` | `FENCE_I` | 16 |  |  |
| `0x08` | `SB` | 32 | 2 | rd:5x rs:5x funct3:3e offset:12i |
| `0x08` | `SH` | 32 | 1 | rd:5x rs:5x funct3:3e offset:12i |
| `0x08` | `SW` | 32 | 0 | rd:5x rs:5x funct3:3e offset:12i |
| `0x0c` | `ADD` | 32 | 0 | rd:5x rs1:5x funct5:5e rs2:5x |
| `0x0c` | `DIV` | 32 | 3 | rd:5x rs1:5x funct5:5e rs2:5x |
| `0x0c` | `DIVU` | 32 | 4 | rd:5x rs1:5x funct5:5e rs2:5x |
| `0x0c` | `MUL` | 32 | 2 | rd:5x rs1:5x funct5:5e rs2:5x |
| `0x0c` | `REM` | 32 | 5 | rd:5x rs1:5x funct5:5e rs2:5x |
| `0x0c` | `REMU` | 32 | 6 | rd:5x rs1:5x funct5:5e rs2:5x |
| `0x0c` | `SUB` | 32 | 1 | rd:5x rs1:5x funct5:5e rs2:5x |
| `0x0e` | `ADDI` | 32 |  | rd:5x rs:5x funct5:3e imm:12i |
| `0x10` | `BEQ` | 32 | 0 | rs1:5x rs2:5x funct3:3e offset:12i |
| `0x10` | `BGE` | 32 | 4 | rs1:5x rs2:5x funct3:3e offset:12i |
| `0x10` | `BGEU` | 32 | 5 | rs1:5x rs2:5x funct3:3e offset:12i |
| `0x10` | `BLT` | 32 | 2 | rs1:5x rs2:5x funct3:3e offset:12i |
| `0x10` | `BLTU` | 32 | 3 | rs1:5x rs2:5x funct3:3e offset:12i |
| `0x10` | `BNE` | 32 | 1 | rs1:5x rs2:5x funct3:3e offset:12i |
| `0x12` | `JAL` | 32 |  | rd:5x offset:20i |
| `0x14` | `JALR` | 32 |  | rd:5x rs:5x offset:12i |
| `0x16` | `EXTRW` | 32 |  | extrd:10i rs:5x imm:10i |
| `0x18` | `EXTRAW` | 32 |  | extrd:10i rs:5x imm:10i |
| `0x40` | `SS_PACK_SHAPE` | 32 |  | rn:5x rc:5x rh:5x rw:5x rss:3ss |
| `0x41` | `CCR_DECL` | 16 |  | rnum:5x |
| `0x42` | `SS_PACK_STRIDE` | 32 |  | rn:5x rc:5x rh:5x rss:3ss |
| `0x43` | `CCR_SET` | 16 |  | ccr:5i value:4i |
| `0x44` | `MMU_CONF` | 32 |  | rstart:5x rdepth:5x mmu_id:4i |
| `0x45` | `CCR_CLR` | 16 |  | ccr:5i |
| `0x46` | `L2_LOAD_CONF` | 32 |  | rstride_d:3ss rstride_s:3ss l2_datatype:2e ddr_datatype:3e |
| `0x48` | `L2_LOAD_W_CONF` | 32 |  | rlen_compressed:5x rlen_decompressed:5x l2_datatype:2e ddr_datatype:3e enable_decompress:1i |
| `0x49` | `MMU_SETID` | 16 |  | rd:5x mmu_id:4i |
| `0x4a` | `L2_STORE_CONF` | 32 |  | rstride_d:3ss rstride_s:3ss l2_datatype:2e ddr_datatype:3e |
| `0x4b` | `DM_CONF_BROADCAST` | 16 |  | tcu_id:3i broadcast_if:1i broadcast_w:1i psum_cascade:1i |
| `0x4c` | `L2_LOAD` | 32 |  | raddr_d:5x raddr_s:5x rshape:3ss |
| `0x4d` | `PU_COMPUTE` | 16 |  | tcu_id:3i of_shift_mode:2e |
| `0x4e` | `L2_STORE` | 32 |  | raddr_d:5x raddr_s:5x rshape:3ss |
| `0x4f` | `PU_PDP0_COMPUTE` | 16 |  | tcu_id:3i raddr_s:5x |
| `0x50` | `DM_LOAD_L1_CONF` | 32 | 0 | tcu_id:3i pu_id:3i funct4:4e rstride_s:3ss datatype:2e l1_type:2e |
| `0x50` | `DM_LOAD_W_CONF` | 32 | 1 | tcu_id:3i pu_id:3i funct4:4e kernel_h:5i kernel_w:5i rstride_oc:5x |
| `0x50` | `DM_LOAD_W_CONF2` | 32 | 5 | tcu_id:3i pu_id:3i funct4:4e rgroups:5x rgoc:5x |
| `0x50` | `DM_LOAD_W_CONF_DEQ` | 32 | 2 | tcu_id:3i pu_id:3i funct4:4e quant_type:2e |
| `0x50` | `DM_STORE_OF_CONF` | 32 | 4 | tcu_id:3i pu_id:3i funct4:4e rstride_d:3ss datatype:2e |
| `0x51` | `AI2D_COMPUTE` | 16 |  |  |
| `0x52` | `DM_LOAD_L1` | 32 |  | tcu_id:3i pu_id:3i raddr_s:5x rhtoc_window:5x rshape:3ss l1_type:2e |
| `0x54` | `DM_LOAD_W` | 32 |  | tcu_id:3i pu_id:3i raddr_s:5x raddr_bw:5x r_iochannels:3ss dest_type:2e |
| `0x56` | `DM_LOAD_ACT0` | 32 |  | tcu_id:3i pu_id:3i raddr_s:5x rlen:5x dest_channel:1e is_by_channel:1i |
| `0x57` | `L2_LOAD_W` | 32 |  | raddr_d:5x raddr_s:5x rvalid_c_num:5x |
| `0x58` | `DM_STORE_OF` | 32 |  | tcu_id:3i pu_id:3i raddr_d:5x rshape:3ss src_channel:1e |
| `0x5a` | `PU_COMPUTE_CONF` | 32 | 8 | tcu_id:3i pu_id:3i funct4:4e load_psum:1i clr_psum:1i dest_target:1e release_if:1i mode:1e |
| `0x5a` | `PU_FETCHIF_CONF1` | 32 | 0 | tcu_id:3i pu_id:3i funct4:4e stride_w:5i stride_h:5i rstride_s:3ss |
| `0x5a` | `PU_FETCHIF_CONF2` | 32 | 1 | tcu_id:3i pu_id:3i funct4:4e rgic:5x rgic_last:5x |
| `0x5a` | `PU_FETCHIF_CONF3` | 32 | 2 | tcu_id:3i pu_id:3i funct4:4e raddr_s:5x rgroups:5x rshape:3ss |
| `0x5a` | `PU_FETCHIF_CONF4` | 32 | 3 | tcu_id:3i pu_id:3i funct4:4e rpad_value:5x sspad:3ss |
| `0x5a` | `PU_FETCHIF_CONF_DEQ` | 32 | 4 | tcu_id:3i pu_id:3i funct4:4e ric:5x rbx:5x quant_type:2e |
| `0x5a` | `PU_OF_CONF1` | 32 | 6 | tcu_id:3i pu_id:3i funct4:4e rgoc:5x rgoc_last:5x rstride_d:3ss |
| `0x5a` | `PU_OF_CONF2` | 32 | 7 | tcu_id:3i pu_id:3i funct4:4e raddr_d:5x rshape_d:3ss |
| `0x5a` | `PU_W_CONF` | 32 | 5 | tcu_id:3i pu_id:3i funct4:4e kernel_h:5i kernel_w:5i |
| `0x5c` | `PU_FORWARD_PSUM` | 32 |  | tcu_id:3i pu_id:3i raddr:5x rlen:5x |
| `0x5e` | `PU_PDP0_CONF_DEQ` | 32 | 5 | tcu_id:3i pu_id:3i funct4:4e rbx:5x quant_type:2e |
| `0x5e` | `PU_PDP0_FETCHIF_CONF1` | 32 | 1 | tcu_id:3i pu_id:3i funct4:4e stride_w:5i stride_h:5i |
| `0x5e` | `PU_PDP0_FETCHIF_CONF2` | 32 | 2 | tcu_id:3i pu_id:3i funct4:4e rgic:5x rgic_last:5x |
| `0x5e` | `PU_PDP0_FETCHIF_CONF3` | 32 | 3 | tcu_id:3i pu_id:3i funct4:4e rshape:3ss |
| `0x5e` | `PU_PDP0_FETCHIF_CONF4` | 32 | 4 | tcu_id:3i pu_id:3i funct4:4e rpad_value:5x sspad:3ss |
| `0x5e` | `PU_PDP0_MODE_CONF` | 32 | 0 | tcu_id:3i pu_id:3i funct4:4e mode:3e |
| `0x5e` | `PU_PDP0_OF_CONF` | 32 | 7 | tcu_id:3i pu_id:3i funct4:4e rstride_d:3ss rshape_d:3ss |
| `0x5e` | `PU_PDP0_W_CONF` | 32 | 6 | tcu_id:3i pu_id:3i funct4:4e kernel_h:5i kernel_w:5i |
| `0x60` | `ACT0_SRC1_CONF` | 32 | 0 | tcu_id:3i pu_id:3i funct3:3e channel:1e rshape:3ss rshift_bits:5i |
| `0x62` | `MFU_ACT1_CONF` | 32 | 14 | funct5:5e funct4:4e is_by_channel:1i is_16_segments:1i |
| `0x62` | `MFU_ACT1_CONF_DEQ` | 32 | 12 | funct5:5e rscale:5x rbias:5x quant_type:2e sid:1i rshift_bits:5i |
| `0x62` | `MFU_ACT1_CONF_DEST` | 32 | 11 | funct5:5e rlen:5x rshape:3ss |
| `0x62` | `MFU_ACT1_CONF_QUANT` | 32 | 13 | funct5:5e quant_type:2e rshift_bits:5i |
| `0x62` | `MFU_ACT1_CONF_SRC1` | 32 | 9 | funct5:5e rslice:5x rright_repeats:5x rslice_repeats:5x sid:1i slice_loc:1e |
| `0x62` | `MFU_ACT1_CONF_SRC2` | 32 | 10 | funct5:5e rleft_repeats:5x rshape:3ss sid:1i source_type:1e |
| `0x62` | `MFU_ACT1_CONF_STRIDE` | 32 | 8 | funct5:5e rstride_s1:3ss rstride_s2:3ss rstride_d1:3ss |
| `0x62` | `MFU_PDP1_CONF1` | 32 | 1 | funct5:5e stride_w:5i stride_h:5i rstride_s:3ss funct2:2e rstride_d:3ss |
| `0x62` | `MFU_PDP1_CONF2` | 32 | 2 | funct5:5e rcount_w:5x rcount_h:5x rpe_h:5x rpe_last_h:5x |
| `0x62` | `MFU_PDP1_CONF3` | 32 | 3 | funct5:5e rpe_channels:5x rpe_last_channels:5x rpad_value:5x sspad:3ss |
| `0x62` | `MFU_PDP1_CONF4` | 32 | 4 | funct5:5e rwindow_w:5x rwindow_h:5x rscale:5x enable_h2c:1i enable_bw:1i |
| `0x62` | `MFU_PDP1_CONF_DEQ` | 32 | 6 | funct5:5e rscale:5x rbias:5x quant_type:2e rshift_bits:5i |
| `0x62` | `MFU_PDP1_CONF_QUANT` | 32 | 7 | funct5:5e rscale:5x rbias:5x quant_type:2e rshift_bits:5i |
| `0x62` | `MFU_TRANSPOSE_CONF` | 32 | 0 | funct5:5e rstride_d:3ss rstride_s:3ss l2_datatype:2e permute:5e |
| `0x64` | `MFU_MEMCPY` | 32 |  | raddr_d:5x raddr_s:5x rstride_d:3ss rstride_s:3ss rshape:3ss |
| `0x66` | `MFU_MEMSET` | 32 |  | raddr_d:5x rv:5x rstride:3ss rshape:3ss l2_datatype:2e |
| `0x68` | `MFU_TRANSPOSE` | 32 |  | raddr_d:5x raddr_s:5x rshape:3ss |
| `0x6a` | `MFU_PDP1_COMPUTE` | 32 |  | raddr_d:5x raddr_s:5x rshape:3ss |
| `0x72` | `MFU_ACT1_COMPUTE` | 32 |  | raddr_d1:5x raddr_s1:5x raddr_s2:5x raddr_arg:5x |
| `0x74` | `ACT0_COMPUTE` | 32 |  | raddr_d:5x tcu_id:3i channel:1e target:2e dest_datatype:2e is_by_channel:1i |

## Selector 枚举（反编译源码）

- `LOAD_FUNCTION`: lw=0, lh=1, lhu=2, lb=3, lbu=4
- `STORE_FUNCTION`: sw=0, sh=1, sb=2
- `ARITHMETIC_FUNCTION`: add=0, sub=1, mul=2, div=3, divu=4, rem=5, remu=6
- `ARITHMETIC_IMM_FUNCTION`: addi=0
- `BRANCH_FUNCTION`: beq=0, bne=1, blt=2, bltu=3, bge=4, bgeu=5
- `DM_CONF_FUNCTION`: load_l1_conf=0, load_w_conf=1, load_w_conf_deq=2,
  load_act_params=3, store_of_conf=4, load_w_conf2=5
- `PU_CONF_FUNCTION`: fetchif1..4=0..3, fetchif_deq=4, w_conf=5,
  of_conf1=6, of_conf2=7, compute_conf=8
- `PU_PDP0_CONF_FUNCTION`: mode=0, fetchif1..4=1..4, fetchif_deq=5,
  w_conf=6, of_conf=7（注意类名是 `PU_PDP0_CONF_DEQ`，枚举成员是
  `pdp0_fetchif_conf_deq`）
- `ACT0_CONF_FUNCTION`: act_src1_conf=0
- `MFU_CONF_FUNCTION`: transpose_conf=0, pdp1_conf1..4=1..4,
  pdp1_conf_op_in=5, pdp1_conf_deq=6, pdp1_conf_quant=7,
  act1_conf_stride=8, src1=9, src2=10, dest=11, deq=12, quant=13, act1_conf=14
- `QUANT_TYPE`: disable=0, u8=1, i8=2, i16=3

## 伪指令与展开（汇编期）

`.text` 中不存在伪指令；编译器在 `Serialize` 时展开：

- `LoadImm(rd, value)`（`value` 为 u32）：
  - `rd == 0` → 不发射任何指令；
  - `value < 2048 && value != 0` → `ADDI rd, x0, value & 0x7FF`；
  - 否则 → `LUI rd, ((value>>12) + ((value>>11)&1)) & 0xFFFFF`，再
    `ADDI rd, rd, value & 0xFFF`。bit11 进位补偿证明 **ADDI imm12 在
    执行时按有符号扩展**。
- `LoadDdrAddr(rd_basement, rd_target, basement, offset)`：
  `LW rd_basement, x0, basement*4`（从 DDR 读表项），
  `LoadImm rd_target, offset`，`ADD rd_target, rd_basement, rd_target`。
- 其它常用伪指令：`Mov(rd, rs)` = `ADD rd, x0, rs`；
  `SUBI(rd, imm)` = `ADDI rd, rd, -imm`。

## 工具与验证

- `kpu-disasm`（`src/bin/kpu-disasm.rs`）：
  `cargo run -p rhetsim-accel-kpu --bin kpu-disasm -- MODEL [--all]
  [--function N]`。解析 LDMK v7：模型头 32B；模块头 40B（kind[16]、
  version@16、sections@20、functions@24、size@32）；函数头 32B
  （parameters@0、entry@8、text_size@16、size@24）；模块 section 为
  `[56B 头][体]`（size@24、body_start@32、body_size@40），body 在
  `头+56+body_start`。遇到未知 opcode 或函数边界不齐返回非零。
- 单测：`table_is_consistent`（字段总宽 = 指令宽）、
  `every_instruction_round_trips`（97 条逐条编码回读，保证每个
  selector 可达）、`selectors_are_unique_per_opcode`、
  `decodes_addi_and_mmu_conf`、`opcode_values_match_the_compiler`。
- golden 对账：对 toy 模型用 nncase `CompileOptions(dump_asm=True)` 生成
  `.../14_InstStage/.../End_TileLayerGroup_0.script`；脚本含伪指令，
  按上述规则展开后与 `kpu-disasm --all` 逐助记符/操作数比较。结果
  340 条对 340 条、0 mismatch（唯一的源值 `rgic_last: -1` 按 5 位截断
  为 31，属编码语义而非解码错误）。
- 语料覆盖：官方 `test.kmodel` 只用到 55/97 个类；未出现的主要是标量/
  分支/load-store（LB/SW/JAL/分支/MUL/DIV/REM…）、`MFU_TRANSPOSE*`、
  `MFU_PDP1*`、`MFU_MEMCPY/MEMSET`、`AI2D_COMPUTE`、`INTR`、`FENCE*`、
  `MMU_SETID`、`EXTRAW/EXTRW`、`PU_FORWARD_PSUM`、`DM_CONF_BROADCAST`。
  这些编码来自反编译的 `Serialize`（权威），解释器阶段要用合成程序或
  更多编译模型补行为验证。

## 提取来源与复现

- 反编译：`.NET 8 SDK` + `ilspycmd 8.2.0.7535` 解 `Nncase.Modules.K230.dll`
  → `Nncase.Modules.K230.decompiled.cs`；`OPCODE` 枚举给出 opcode 值，
  每个 `InstructionOp` 的 `Serialize` 给出字段顺序/宽度，静态工厂
  （`public static Call <NAME>(…)`）的默认枚举参数给出 selector。
- 陷阱：selector 不能按类名猜枚举成员（`PU_PDP0_CONF_DEQ` 对应
  `pdp0_fetchif_conf_deq=5`）；缺失时 `decode()` 会返回 `None`，玩具
  模型首次解码出现 2 个 unknown，修好后 0 个。
- 编码表也可用 `BitWriter` 语义直接验证：字段按 Write 顺序 LSB-first
  写入，`Flush` 后写 2 或 4 字节。

## 厂商 C-model（.sc）执行语义

- wheel 内 `nncase.simulator.k230.sc` 是未 strip 的 x86-64 可执行文件
  （2274 个符号），即逐指令 C-model；`libnncase.simulator.k230.so` 是
  Python/.NET 桥。类名如 `LbInstruction`/`AddiInstruction`，每类有
  `parser_operation()`（真正执行副作用）、`operation()`（分支/PC）、
  `get_next_pc()`（顺序 PC）。
- 状态：`g_gp_reg[32]`（u32）、`g_shape_reg[8]`（u64）、`basement` 与
  16 个内存 bank 基址（`0x9f2a60`）、`MMU::GetMMU(int)::MMUItem[16]`
  （`0x53a620`）。`set_g_gp_reg` 对 x0 写入直接清零丢弃。
- 取指宽度只由 opcode 决定：16 位类 PC+=2，其余 PC+=4。
- 分支 `target = pc + sext(offset12)`；`JAL` 用 sext20，基址都是指令
  自身 PC；`JAL`/`JALR` 链接 `pc+4`；`JALR` 目标
  `gpr[rs] + sext(offset12)`（C-model 不做 `& ~1`）。
- `ADDI` 的 imm12 按有符号扩展（与伪指令 LoadImm 的 bit11 进位补偿
  一致）；`LUI`/`AUIPC` 的 imm20 左移 12。
- `SS_PACK_SHAPE`：`(g[rn]<<48)|(g[rc]<<32)|(g[rh]<<16)|g[rw]`；
  `SS_PACK_STRIDE` 是另一种布局 `(g[rn]<<32)|(g[rc]<<16)|g[rh]`（与
  `L2_LOAD_CONF` 的 stride 解包一致）。写入 `shape[rss]`。
- `MMU_CONF` 记录 `(start, depth)`（单位 8 字节，用于 dump/检查点）；
  `MMU_SETID` 把 GPR 地址高 4 位设为 `mmu_id`（bank）。
- **标量 load/store 访问内部 bank 内存，不是 DDR**：C-model 以地址高
  4 位选 16 个 4 MiB bank 指针（`0x9f2a60`）、低 28 位为 bank 内偏移。
  DDR 只在 `L2_LOAD`/`L2_STORE`/`L2_LOAD_W` 的 DDR 侧经 `g_DDR`
  （SimulatorInit 的 2 GiB 映射）访问。运行时张量地址表放在 bank 0：
  `LW rd, x0, 4*tensor_id` 读到的值就是该张量在 DDR 中的字节偏移。
- `CCR_*` 在 C-model 中是 no-op（顺序解释下无并发等待），本仿真器只
  记录值；`EXTRW`/`EXTRAW` 是调试/外部配置指令，现有语料未使用。
- 内存读取带逐单元类型语义（`MemAccessor` 按 u8/i8/u16/i16/u32/fp16/
  bf16/fp32 转换），计算指令落地时需按 `L2_LOAD_CONF` 的 dtype 建模。
- 调试协议：`debug_cmd: +debug_pc_x +dump_L3_start_x +dump_L3_len_x
  +dump_L2_data +dump_reg [input other for end]`；`.sc` 经 `/tmp/ic_env`
  （插件创建后删除）与宿主通信，`debug_function`/`dump_data_proc`
  产出检查点，是 K3.1 逐阶段对账的 oracle。
- 已实现：`src/vm.rs` 解释标量/控制/配置子集（ALU、分支、JAL/JALR、
  bank 化 load/store、CCR/SS/MMU、`END`/`INTR`/fence、`L2_LOAD`/
  `L2_STORE`/`L2_LOAD_W`、`MFU_ACT1_*` 量化激活、DM/PU/ACT0/PDP0
  卷积流水线），故障集合 `Memory/UnknownInstruction/Unsupported/
  DivideByZero/L2OutOfRange`；23 个单测覆盖循环、符号/无符号比较、
  链接、除零、步数上限、PC 越界、float16 转换、L2 读写、linefit
  量化与 conv/pool 数学。

## 内部内存与 L2 指令语义

- **内部内存**：16 个 bank × 4 MiB，地址高 4 位选 bank、低 28 位为
  偏移。插件把 shm2（4 MiB）作为 bank0，其余 15 个 bank 在匿名映射中
  各 4 MiB；bank0 开头是运行时写的张量 DDR 偏移表。
- `L2_LOAD_CONF`/`L2_STORE_CONF`：两个 shape 寄存器操作数分别给出
  目的/源 stride，按 `SS_PACK_STRIDE` 解包为 (n,c,h)；`l2_datatype`
  枚举 i8=0/fp16=1/i16=2，`ddr_datatype` 枚举 i8=0/fp16=1/fp32=2/
  i4=3/i6=4/i16=5。
- `L2_LOAD(raddr_d, raddr_s, rshape)`：`raddr_d` 是内部 L2 地址、
  `raddr_s` 是 DDR 字节地址；`rshape` 解包为 (n,c,h,w)。按 n/c/h
  三重循环、每行 w 个元素复制：`l2=i8` 时 1 字节元素，否则 2 字节；
  特例 `l2=fp16, ddr=fp32` 时源按 4 字节元素并做 f32→f16（RNE，
  NaN→`0x7E00`）。`L2_STORE` 方向相反，特例 `l2=fp16, ddr=fp32`
  做 f16→f32。
- `L2_LOAD_W(raddr_d, raddr_s, rvalid_c_num)`：先用
  `L2_LOAD_W_CONF` 的 `len_decompressed` 把 DDR 权重原样复制到临时
  缓冲（元素大小按 ddr dtype），再按
  `dst_index = (i/(cnum+1))*24 + i%(cnum+1)` 写入 L2（权重行按 24
  元素对齐；cnum=23 时退化为顺序复制），随后按 l2 dtype 做 1/2 字节
  存储或 f32→f16 转换。压缩（`enable_decompress`）与 i4/i6 打包路径
  暂未建模，遇到返回 `Unsupported`。
- **交叉验证**：抓取厂商 `.sc` 的 `/dev/shm` 镜像（PATH 包装脚本在
  unlink 前复制）后，可用 gdb 在指定的 `*Instruction::operation`
  断点读取 L2Load/L2Store 单例（`0x54c440`/`0x53a6c0`）里的指针与
  配置并 dump bank 内容。toy 模型前 35 条指令（首个 `L2_LOAD`）后
  L2 的 6144 字节、前 47 条指令（首个 `L2_LOAD_W`）后 L2 的 48 字节
  与厂商 C-model **逐字节一致**。`kpu-vm-run` 支持
  `--l2-image ADDR:PATH` 预载 bank0 与 `--dump-l2`/`--dump-ddr`。

## MFU_ACT1（逐通道分段线性量化）

- 配置：`MFU_ACT1_CONF_STRIDE/SRC1/SRC2/DEST/DEQ/QUANT/CONF` 写入
  MeshNet 单例；本模型使用 `DEST(rlen, rshape)`、`QUANT(quant_type,
  rshift_bits)`、`DEQ(sid, quant_type)` 与 `CONF(funct4, is_by_channel,
  is_16_segments)`。`MFU_ACT1_COMPUTE(raddr_d1, raddr_s1, raddr_s2,
  raddr_arg)` 的四个操作数按 `vpshufd 0xc9` 重排为 (src1, src2, dst,
  arg) 存入单例 +0x106c..+0x1078。
- arg 是逐通道参数块，每通道 7 个 fp16，共 14 字节：
  `[threshold, slope_lo, slope_hi, intercept_lo, intercept_hi,
  clamp_min, clamp_max]`。通道号对连续 NCHW 张量为
  `(i / (h*w)) % c`；`is_by_channel=0` 时用块 0。厂商 C-model 由
  `act1_linefit(ptr, out, arg_addr, bank, channel, quant_type)` 按
  `base = channel * 14` 读取（`a5` 即通道号）。
- 计算（每个元素）：
  `y = fp16(fp16(x * slope + intercept) * 2^shift)`（乘法/加法/移位
  每一步都回舍到 fp16，`shift` 来自 `QUANT.rshift_bits`；C-model 的
  `fp16_2exp_shift` 在 shift=0 时为恒等），再 clamp 到
  `[clamp_min, clamp_max]`，最后按 RNE 取整并 clamp 到 `[0,255]`
  写成 u8。
- 验证：toy 第一条 `MFU_ACT1_COMPUTE`（输入 fp16 0x10000000 →
  目标 u8 0x10002000，3072 元素）的输出与厂商 C-model **3072/3072
  字节一致**；用 numpy 复刻同一公式也完全一致。`funct4=mul`、DEQ
  非 disable、`is_16_segments` 与非 u8 量化暂返回 `Unsupported`。
- 调试技巧：在 `MfuAct1ComputeInstruction::operation` 断点后
  `finish`，再 dump 16 个 bank；`bank1+0x2000` 即目标输出。用输入
  DDR 的 f32 张量与 arg（DDR 0x3000，经 `L2_LOAD_W` 进 bank6）
  做受控实验可快速拟合公式。

## DM/PU/ACT0/PDP0 量化卷积流水线

toy 模型是 3→8→16→16 的三段式量化 CNN，全部由“配置指令 + PU_COMPUTE
触发”的延迟执行模型实现：

- `DM_LOAD_L1` 把 L2 的 u8 张量平铺复制到 `_IF_L1`（0x9ec980），无重排；
  `DM_LOAD_W` 只记录 WeightsHelper 指针（权重仍在 L2）；`DM_STORE_OF`
  配置输出地址，`ACT0_COMPUTE` 配置量化参数，`PU_COMPUTE` 才同时执行
  conv + ACT0 + DM store。
- **权重布局**：`L2_LOAD_W` 按 `rvalid_c_num`（C-model 中 x12/x4 等）
  把每组 `cnum+1` 个源字节写到 24 字节行的开头，行内其余补零；
  第 g 个组 = `oc*kernel_h*kernel_w + kh*kernel_w + kw`，组内是输入
  通道。stage1 为 3 字节/行、stage2 为 8 字节/行、stage3 为 16 字节/行。
- **卷积**：3×3（stage1/2）或 1×1（stage3）互相关，stride 1/2，
  对称 padding = ceil((padded_dim - input_dim)/2)（padded 维来自
  `PU_FETCHIF_CONF3` 的 rshape）；每输出通道从 `raddr_bw` 缓冲取 1 字节
  zero point，`acc += act_u8 * (w_u8 - zp[oc])`（int32/int64），
  输入 act 的 zero point 为 0。
- **ACT0**：`y = acc * scale_fp16[oc] / 2^rshift`（scale 为 ACT0 参数块
  `[scale, scale, 0,0,0, clamp_min, clamp_max]` 的第 0 个 fp16）。
  - `target=dm` 且 `dest_datatype=u8`：RNE 取整并 clamp 0..255，写 L2
    （stage1 输出 8×32×32 @0x10000000）。
  - `target=psum`（u8）：量化结果留在内部 psum 缓冲（stage2 conv
    输出 16×16×16），供 PDP0 使用。
  - `dest_datatype=fp16`（stage3）：负值 clamp 到 0，再转 fp16 存储
    （16×8×8 @0x10000000）。
- **PDP0**：`PU_PDP0_MODE_CONF(max)` + 2×2 stride2 max-pool psum，
  再走一次 ACT0（shift 15、参数在 `DM_LOAD_ACT0` 的 pdp0 地址），
  u8 结果由 `DM_STORE_OF(src_channel=pdp0)` 写到 0x10002000。
- **收尾**：最终 `L2_STORE_CONF(fp16→fp32)` + `L2_STORE` 把 16×8×8
  fp16 输出转成 f32 写到 DDR 0x3E80。
- **验证**（toy 模型，全程序 340 条指令可在 VM 中执行到 `END`）：
  stage1 8159/8192 字节精确、其余 ±1；stage2 以厂商 stage1 输出为
  输入时 1019/1024 精确、其余 ±1；stage3 以厂商 stage2 输出为输入时
  最大误差 1 个 fp16 ulp（负数 clamp 后）；**全链路最终输出与厂商
  C-model cosine = 0.9999994，max abs = 0.03125，mean abs = 0.00143**。
  残余差异来自 C-model ACT0 定点乘法的舍入细节（PE/FP24 路径），
  在量化容差内。`kpu-vm-run` 现在可直接跑完整 gmodel 镜像并 dump
  任意 L2/DDR。

## 官方 test.kmodel 的拆分卷积（已闭环）

官方 kmodel 的 stackvm 入口逐函数调用 k230 模块的 31 个函数；可用 PATH
包装脚本抓取每次 `.sc` 调用的 shm1/shm2 镜像。实现 psum 拆分卷积与
精确 ACT0 后，31 个函数中 11 个可运行到 `END`；剩余缺口：8 个
`ACT0_COMPUTE.dest_datatype=3`（非 u8/fp16 输出）、4 个输入通道数大于
权重组（`rgroups>1`）、7 个非 u8 `MFU_ACT1` 量化、1 个 MFU dequant。

### fn15 的完整结构（20×20、16 通道、3×3 卷积）

- 运行时地址表：`table[2]=0x3200`（恰好是输入 6400 个 i16 的字节数）。
  常量不在 `table[2]+1324`，而在 `table[2]+0x67000+offset`（`LUI
  imm=103` 的高位之前被漏看）：zp 在 `+0x6752C`、ACT0 参数在
  `+0x6753C`、权重在 `+0x6761C` 起。gdb 在
  `L2LoadWInstruction::operation` 断点打印操作数可直接确认
  （dst=0x30000000/0x40000000/0x50000000，src=0x6A81C/0x6A73C/0x6A72C）。
- 权重长度：`L2_LOAD_W_CONF` 的 rlen 由 LUI 1（0x1000）加 ADDI 2304
  得到；ADDI 的 12 位立即数 0x900 按**有符号**解释为 -1792，故
  rlen = 0x1000 - 1792 = 2304（不是 6400）。2304 个 i8 经
  `L2_LOAD_W` 按“每 16 字节源组写入 24 字节行”变换为 3456 字节，
  在 L2 中按 `(oc*9 + kh*3 + kw)*24 + ic` 索引；每行第 16..23 字节
  为填充。zp 是 16 个无符号字节，`w_eff = w_u8 - zp_u8`。
- `DM_LOAD_L1(datatype=2)` 把 L2 的 i16 输入转成按通道的低/高字节
  平面：通道 stride 0x400，低字节平面 +0x000、高字节平面 +0x200
  （400 字节平面按 0x200 对齐）。两遍卷积用
  `PU_FETCHIF_CONF3.raddr_s`（0 或 0x200）选择平面，
  `PU_FETCHIF_CONF_DEQ.quant_type` 选择解释方式（1=u8，2=i8）。
- 卷积是 22×22 零填充输入上的 3×3 有效卷积。C-model 对**每个卷积行**
  单独做一次部分和，并对每行单独应用 `of_shift_mode`（0=不移位、
  1=左移 4、2=右移 4），然后累加进 psum：
  `psum = Σ_kh (partial_low[kh] >> 4) + Σ_kh (partial_high[kh] << 4)`。
  右移按行而不是按总和，会让低位余数不同（fn15 上差 0..45）。
  `load_psum=1` 时把本遍累加值加到已有 psum（i32）。
- ACT0 参数每通道 7 个 fp16：
  `[slope_lo, slope_hi, intercept_lo, intercept_hi, clamp_min,
  clamp_max, threshold]`。精确算法：
  1. `x = trunc_f16(acc * 2^-rshift)`（向零截断，不是 RNE）；
  2. `x < threshold` 选 lo 段（slope_lo/intercept_lo），否则 hi 段；
  3. `m = rne_f16(x * slope)`，`y = rne_f16(m + intercept)`（每步 fp16
     RNE）；
  4. clamp 到 `[clamp_min, clamp_max]`；u8 输出再 RNE 取整并 clamp
     0..255，fp16 输出直接存 16 位。
- **验证**：fn15 的两遍 psum 与厂商 `_PSUM_L1` 逐 i32 一致；最终
  6400 个 f32 输出与厂商**逐位一致**（max abs = 0）。toy 全程序
  1024 个输出 f32 逐位一致，stage3 的 fp16 L2 缓冲（1409 个非零字节）
  也逐字节一致。
- 调试技巧：在 `TCU::FillWeight` 入口打印 `ComputeInfo` 的
  field_30/38/3c/40 可确认权重来源与步长；用“每通道一个脉冲
  （i16=16）”的输入跑一次厂商模型，psum 即等于 `w_eff`，可一次
  测出全部 2304 个权重；`kpu-vm-run --dump-psum` 导出 VM 的
  i32 psum 便于对照。

### 剩余缺口的具体语义（已调研）

- **ACT0 `dest_datatype=3` = i16 输出**：Tensor4D 版 `Act0::Activate`
  在 fp16 结果后用 `vcvttss2si`（向零截断）转换，并以常量
  `32767`/`-32767` 做 `vpminsd`/`vpmaxsd` 饱和，再存 2 字节。
  参数 clamp `[p4,p5]` 仍应在 fp16 域先执行（待用“PU 前/后 L2
  对比”排除旧数据后确认）。
- **分组卷积**：`DM_LOAD_W_CONF2.rgroups` 是组数、`rgoc` 是每组
  输出通道数；组内输入通道数 = 最近一次 `L2_LOAD_W` 的
  `rvalid_c_num+1`。L2 权重行仍为 `oc*kernel + kpos`，行内字节为
  组内输入通道号；输出通道 `oc` 的组 = `oc / rgoc`，输入通道基址 =
  组号 * 组内通道数。深度卷积即 `rgroups = c_in, rgoc = 1,
  组内通道数 = 1`。
- **剩余 12 个 PU 函数的真正阻塞点是输入 fetch 布局**，不是分组
  本身：`PU_FETCHIF_CONF1.rstride_s` 与 `DM_LOAD_L1` 的 shape/stride
  描述的是非 NCHW 布局（fn2 首个 PU：DM_LOAD_L1 shape
  `1×24×24×40`、stride `(64,40,40)`，fetch shape `1×24×25×41`、
  stride 2）。需要先按 `TCU::FillIf`/fetch 的 slice/repeat 规则
  建模，否则分组路径会静默算错。
- **MFU 非 u8 量化/反量化**：`quant_new_MemSt` 中 `quant_type=0`
  直接存 fp16（2 字节），`=3` 走 fp16 路径，`=1` 存 u8，
  `=2` 存 i8（截断 + 饱和）。反量化
  `MFU::dequant_new_MemAt` 按 `quant_type` 读 u8(1)/i8(2)/i16(3)/
  fp16(0)，转 fp16 后乘 `2^-shift` 和 fp16 scale（bias 字段在该
  版本 helper 中未参与）。MFU 还支持 `CONF_SRC1` 的
  `rslice/rright_repeats/rslice_repeats` 复制（例如 10×10 源
  复制成 20×20 目标），这也是 fn4/fn10/fn19 等的必要语义。

### PU fetch/store 布局（fn2 首个 PU 的实测）

- shape/stride 寄存器堆在 `0x9f2a20`（8 个 u64）。`SS_PACK_STRIDE`
  打包 `(rn<<32)|(rc<<16)|rh`，`SS_PACK_SHAPE` 打包
  `(n<<48)|(c<<32)|(h<<16)|w`。fn2 首个 PU 的实测值：
  fetch stride `(24,24,40)`、fetch shape `1×24×25×41`、
  DM_LOAD_L1 shape `1×24×24×40`、OF stride `(24,12,20)`、
  DM store stride `(64,20,20)`、store shape `1×24×12×20`。
- `DM_LOAD_L1` 的布局映射用“两次斜坡图案”实测：L2 源
  `0x10032000` 的每通道平面 stride **1600**、行 stride 40
  （24×40），写入静态 IF L1 缓冲 `0x9f8c20` 后每通道 stride
  **1024**、行 stride 40；即只是通道 stride 的重排。
- `PU_FETCHIF_CONF_DEQ.rbx` 是输入 zero point：fn2 为 20、fn15 为 0；
  `TCU::FillIf` 在 `field_c0=0` 时按 `(char)src - (char)zp` 减零点。
  25×41 fetch 相对 24×40 输入的填充是**左上**（pad 1,1）。
- 结合分组/深度卷积（L2 权重行 `oc*9+kpos`、行内字节 0、zp 无符号）
  与 i16 ACT0，fn2 的输出通道 0 与厂商 **228/240 精确、max diff 1**
  （仅 fetch 右/下边界的 12 个点差 1），说明卷积主体已正确。
- **仍未闭环**：DM_STORE_OF / `Tensor4DHelper` 的地址布局。store
  stride `(64,20,20)` 与 shape `1×24×12×20` 的组合不符合简单的
  `oc*240 + oh*20 + ow`；缓冲中第二个平面（240 起）与任何
  (输入通道, 权重行, 参数块) 组合都无法匹配，说明还存在通道配对或
  存储步长语义。下一步：按 `Act0::Activate` Tensor4D 的
  `imul 0x14/0x18/0x1c/0x20(%rsi)` 地址公式解码 helper 字段，或用
  脉冲输入拟合 store 映射。

## 下一步（K3.1 计算语义）## 下一步（K3.1 计算语义）

- 按类移植 `parser_operation`：`L2_LOAD`/`L2_STORE`、DM/PU/MFU/ACT；
  用 `.sc` 检查点（`+debug_pc_x`/`+dump_L2_data`/`+dump_reg`）逐函数
  对齐。
- 打通 KPU `enable` → 执行内存程序 → 完成/IRQ 的路径（当前 MMIO 仍
  保持 K3.0 立即完成，避免官方 runtime 在计算模型缺失时挂死）。
- typed memory（按 dtype 的多态读写）与 bank/MMU 语义；未知 opcode 或
  超时置 error + IRQ，绝不挂死。

相关：[[k230-k3-kpu]]、[[k230-kpu-spike]]、[[k230-modeling-plan]]。
