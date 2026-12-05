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

## 下一步（K3.1 解释器）

- 顺序执行 + PC（16/32 位取指）；GPR/shape/CCR/MMU 状态模型。
- 地址解析：DDR 直接地址、MMU bank/depth 规则；L2 `0x80000000`、SRAM
  `0x80200000` 经 K3.0 的 `MemBus` 字节接口访问。
- DM/PU/MFU/AI2D 计算语义按 `.sc` checkpoint 逐阶段对齐；未知 opcode/
  超时置 error + IRQ，绝不挂死。

相关：[[k230-k3-kpu]]、[[k230-kpu-spike]]、[[k230-modeling-plan]]。
