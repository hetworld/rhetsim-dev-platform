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
  `L2_STORE`/`L2_LOAD_W`、`MFU_ACT1_*` 反量化/分段线性量化/空间复制、
  DM/PU/ACT0/PDP0 卷积与池化流水线），故障集合
  `Memory/UnknownInstruction/Unsupported/DivideByZero/L2OutOfRange`；
  27 个单测覆盖循环、符号/无符号比较、链接、除零、步数上限、PC 越界、
  float16 转换、L2 读写与累计 stride、权重行间隙保留、linefit 量化、
  MFU 复制 + i16 输出与 conv/pool 数学。
- **设备执行路径**：KPU 设备在 `ctrl.enable` 上升沿用解释器执行
  `start_pc..end_pc` 之间运行时 patch 过的程序；执行前把 CPU 可见的
  L2 表窗口（物理 `0x8000_0000` 起 512 字节，runtime 经 `/dev/mem`
  mmap 写入张量地址表）镜像到内部 bank0 偏移 0。`END`/`INTR`/
  越过 end PC 视为完成（idle + 中断）；未知指令、步数超限置
  `WORK_ERROR`+exception 并仍拉中断，绝不挂死。`time_out` 寄存器
  （µs）按 ×1000 转步数预算，上限 2e8。
- **31 个官方函数全部执行到 `END`**（`kpu-vm-run` 逐函数重放）。其中
  fn1–fn3、fn5–fn31（除 fn4）的**全量终态**（16 个 L2 bank 各 4 MiB + 4 MiB DDR）与
  厂商 C-model 逐字节一致；fn5 的首段 conv 边界一致。

## 内部内存与 L2 指令语义

- **内部内存**：16 个 bank × 4 MiB，地址高 4 位选 bank、低 28 位为
  偏移。插件把 shm2（4 MiB）作为 bank0，其余 15 个 bank 在匿名映射中
  各 4 MiB；bank0 开头是运行时写的张量 DDR 偏移表。
- `L2_LOAD_CONF`/`L2_STORE_CONF`：两个 shape 寄存器操作数分别给出
  目的/源 stride，按 `SS_PACK_STRIDE` 打包为 `(rn<<32)|(rc<<16)|rh`。
  **这三个字段是维度计数而不是元素 stride**：厂商 `L2Load::Load` /
  `L2Store::Store` 用累积乘积得到元素 stride——行 stride = `rh`，
  通道 stride = `rc*rh`，批量 stride = `rn*rc*rh`（因此连续 NCHW
  张量正好打包 `(c,h,w)`）。`l2_datatype` 枚举 i8=0/fp16=1/i16=2，
  `ddr_datatype` 枚举 i8=0/fp16=1/fp32=2/i4=3/i6=4/i16=5。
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
  存储或 f32→f16 转换。**未触及的行内间隙保持 L2 原值**（厂商只写
  变换后的元素，不清零目标缓冲）。压缩（`enable_decompress`）与
  i4/i6 打包路径暂未建模，遇到返回 `Unsupported`。
- **交叉验证**：抓取厂商 `.sc` 的 `/dev/shm` 镜像（PATH 包装脚本在
  unlink 前复制）后，可用 gdb 在指定的 `*Instruction::operation`
  断点读取 L2Load/L2Store 单例（`0x54c440`/`0x53a6c0`）里的指针与
  配置并 dump bank 内容。toy 模型前 35 条指令（首个 `L2_LOAD`）后
  L2 的 6144 字节、前 47 条指令（首个 `L2_LOAD_W`）后 L2 的 48 字节
  与厂商 C-model **逐字节一致**。`kpu-vm-run` 支持
  `--l2-image ADDR:PATH` 预载 bank0 与 `--dump-l2`/`--dump-ddr`。

## MFU_ACT1（逐通道分段线性量化）

- 配置：`MFU_ACT1_CONF_STRIDE/SRC1/SRC2/DEST/DEQ/QUANT/CONF` 写入
  MeshNet 单例；本模型使用 `DEST(rlen, rshape)`、
  `SRC1(rright_repeats, rslice_repeats, sid)`、
  `SRC2(rshape, sid)`、`QUANT(quant_type, rshift_bits)`、
  `DEQ(sid, quant_type, rscale, rbias, rshift_bits)` 与
  `CONF(funct4, is_by_channel, is_16_segments)`。
  `MFU_ACT1_COMPUTE(raddr_d1, raddr_s1, raddr_s2, raddr_arg)` 的四个
  操作数按 `vpshufd 0xc9` 重排为 (src1, src2, dst, arg) 存入单例。
- **反量化**（`sid=0`，`DEQ.quant_type`）：0=fp16 原样，1=u8，2=i8，
  3=i16；整数源按 `x = fp16(fp16(int) * 2^-shift * scale)` 转成 fp16
  （`scale` 取 `rscale` GPR 的低 16 位，C-model 存为 short）。
- **空间复制**：`SRC1.rright_repeats/rslice_repeats` 把源张量横向/
  纵向重复到 `DEST.rshape`：`src = (oh/slice)*w_src + ow/right`。
  fn5 用 2×2 复制把 20×20 上采样到 40×40。
- arg 是逐通道参数块，每通道 7 个 fp16，共 14 字节：
  `[threshold, slope_lo, slope_hi, intercept_lo, intercept_hi,
  clamp_min, clamp_max]`。通道号对连续 NCHW 张量为
  `(i / (h*w)) % c`；`is_by_channel=0` 时用块 0。厂商 C-model 由
  `act1_linefit` 按 `base = channel * 14` 读取。
- 计算（每个元素）：`x >= threshold` 取 hi 段
  `(slope_hi, intercept_hi)`，否则取 lo 段；
  `y = fp16(fp16(x * slope) * 2^shift + intercept)`（乘法/加法各回舍
  到 fp16），再 clamp 到 `[clamp_min, clamp_max]`。
- **输出类型**（`QUANT.quant_type`）：1=u8（RNE，clamp 0..255），
  2=i8（-127..127），3=i16（RNE，±32767），0=fp16 位模式直接存。
  fn5 的第二条 MFU 即 quant_type=3 的 i16 输出。
- 验证：toy 第一条 `MFU_ACT1_COMPUTE` 3072/3072 字节一致；fn2 第一段
  MFU（64 ch × 40×40，u8）38400 字节一致；fn5 第一段
  （u8→fp16 复制）262144 字节一致；fn5 第二段（i16 输出）在全 bank
  对账中间接验证。`funct4=mul`、`is_16_segments` 暂返回
  `Unsupported`。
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
- **PDP0**：toy 用 `PU_PDP0_MODE_CONF(max)` + 2×2 stride2 无填充
  max-pool psum，再走一次 ACT0（shift 15、参数在 `DM_LOAD_ACT0` 的
  pdp0 地址），u8 结果由 `DM_STORE_OF(src_channel=pdp0)` 写到
  0x10002000。官方 fn2 则用 `mode=0` 的 3×3 depthwise 分支（见下）。
- **收尾**：最终 `L2_STORE_CONF(fp16→fp32)` + `L2_STORE` 把 16×8×8
  fp16 输出转成 f32 写到 DDR 0x3E80。
- **验证**（toy 模型，全程序 340 条指令可在 VM 中执行到 `END`）：
  拆分卷积的逐行 psum 与厂商逐 i32 一致后，最终 DDR 输出与 stage3
  的 L2 fp16 缓冲均与厂商**逐字节一致**。`kpu-vm-run` 可直接跑完整
  gmodel 镜像并 dump 任意 L2/DDR。

## 官方 test.kmodel 的拆分卷积（已闭环）

官方 kmodel 的 stackvm 入口逐函数调用 k230 模块的 31 个函数；可用 PATH
包装脚本抓取每次 `.sc` 调用的 shm1/shm2 镜像。**31 个函数现在全部可
执行到 `END`**（`kpu-vm-run` 逐函数重放）；**30/31 个函数的终态
（16 个 L2 bank 各 4 MiB + 4 MiB DDR）与厂商 C-model 逐字节一致**，
仅 fn4 还剩 235 字节（bank1）/279 字节（DDR）的 fp16 舍入残差。
覆盖这些函数所需的语义：L2_LOAD/STORE 的累计 stride、L2_LOAD_W 的
行间隙保留、DM_STORE_OF 的步长窗口写入（间隙保留原值）、MFU 的
u8/i8/i16/fp16 反量化与 u8/i8/i16/fp16 量化、SRC1 复制、PDP0 的
max-pool(mode=2) 与 3×3 depthwise(mode=0)、以及 ACT0 的 i16 输出。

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

### 官方模型其它语义（已验证）

- **ACT0 `dest_datatype=3` = i16 输出**：fp16 结果按 **RNE** 取整，
  以 `32767`/`-32767` 饱和后存 2 字节。fn2 的 store 与厂商逐字节
  一致；此前“向零截断”的猜测被数据否定。
- **分组卷积**：`DM_LOAD_W_CONF2.rgroups` 是组数、`rgoc` 是每组
  输出通道数；组内输入通道数**取该权重块自己的 `L2_LOAD_W`**
  （`rvalid_c_num+1`）——同一个函数里会先后加载多个块（权重、
  zero point、ACT0 参数），不能用“最近一次 L2_LOAD_W”。L2 权重行
  仍为 `oc*kernel + kpos`，行内字节为组内输入通道号；输出通道
  `oc` 的组 = `oc / rgoc`，输入通道基址 = 组号 * 组内通道数。
  深度卷积即 `rgroups = c_in, rgoc = 1, 组内通道数 = 1`。
- **输入 fetch 布局**：`DM_LOAD_L1_CONF.rstride_s` 的累计语义给出
  源通道 stride = `rc*rh`、行 stride = `rh`；`PU_FETCHIF_CONF3` 的
  rshape 是**填充后**的 fetch shape，填充量取
  `PU_FETCHIF_CONF4.sspad`——其四个 shape 字段依次是
  `(top, bottom, left, right)`（conv 的 `(1,0,1,0)` = 左上各 1，
  PDP0 的 `(1,1,1,1)` = 四周各 1）。窗口起点 = `oh*stride - top`，
  越界读 0。fn6 证明 padding 必须按 `sspad` 的**非对称**字段
  （top/bottom/left/right）处理，不能假设左右对半。
- **PDP0 mode 0 = 3×3 depthwise 卷积**（不是池化）：输入是 ACT0
  量化后的 u8 psum（`DM_LOAD_ACT0 dest_channel=1` 之前由
  `ACT0_COMPUTE target=0` 写入），权重块由 `DM_LOAD_W dest_type=1`
  指向：每通道 `rstride_oc/kernel` 字节一行、行内第 `c` 字节是
  通道 `c` 的权重，权重 = `u8_byte - zp[c]`（zp 表来自
  `raddr_bw`），输入 = `u8_psum - fetch_zp`，补齐窗口贡献 0；
  累加 i64 后走 PDP 的 ACT0（shift 取自 `ACT0_SRC1_CONF
  channel=1`），由 `DM_STORE_OF(src_channel=1)` 按其 stride 存
  （datatype 2 / ACT0 datatype 3 = i16）。fn2/fn1/fn3 的该路径全部
  逐字节一致。
- **PDP0 mode 2 = max-pool**：toy 的 2×2 stride2、无填充版本保持
  原行为；fetch shape 同样含填充（`in = fetch - 2*pad`）。
- **MFU 双源加**：`MFU_ACT1_COMPUTE.raddr_s2 != 0` 时，单元把两个源
  各自反量化后的 fp16 值**逐元素相加**（funct4=0 的 add 路径；不是
  乘），再走 linefit。两侧的复制因子与 shape 各自由 sid0/sid1 配置
  给出；fn4 在 0xaf104 的该路径此前被忽略，补齐后终态差异从
  87619+67594 字节降到 **235+279 字节**（残余为 25600 个元素中
  4 个 fp16 乘加舍入差，待解）。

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
- **DM_STORE_OF 已闭环**：元素地址 = `oc*store_c_stride +
  oh*store_row_stride + ow`，store stride 同样按累计语义（`rh` 行
  步长、`rc*rh` 通道步长）；store 只写自己覆盖的 `h_out*w_out`
  窗口，**步长留出的间隙保持 L2 原值**（厂商不清零）。fn2 首个
  conv 的 20480 字节 store 区域（含间隙里的上一级 fp16 数据）与
  厂商逐字节一致。
- **本阶段验证方法**：对单个官方函数做完整重放（`run_fn.py` 方式
  准备 shm），在 `munmap` 断点 dump 16 个 bank 与 DDR，与
  `kpu-vm-run` 同一函数终态逐字节比较。fn1–fn3、fn5–fn31（除 fn4）
  全 0 差异。fn6 的差异根因是 **sspad 非对称 padding**（top=0,
  bottom=1, left=0, right=1）被旧的“取 fetch 差的一半”推导成了左
  padding，整幅输出左移一列并污染后续 psum 累加；改为直接使用
  `sspad` 的 top/left 作为窗口起点后逐字节一致。

## K3.3 端到端 harness（2026-12-05 闭环）

- **KPU 设备执行路径**：`enable` 时把 `0x8000_0000` 的 512 字节 CPU
  窗口镜像到内部 bank 0，然后同步执行 `[start_pc, end_pc]` 之间 runtime
  已 patch 的程序；内部 16 个 4 MiB bank 保存在设备状态中跨 job 持久
  （reset 清零），每个 job 只重写窗口对应的 bank 0 前 512 字节。
- **官方 `test.kmodel` 全模型**经自建 RT-Smart + nncase 2.10.0 RTOS
  runtime 跑通：31 次 `gnne_enable` 全部执行到 `End`（0 fault），9 个
  f32 输出与厂商 `nncase.simulator.k230.sc` 金标（Python
  `_nncase.Simulator`）对比：3 个输出逐字节一致，其余
  max abs diff ≤ 0.0137、cosine ≥ 0.9999994；残差即 fn4 的
  4/25600 fp16 舍入经量化网格放大。
- **MMZ 虚拟地址约束（关键）**：vendor runtime 的 `gnne_enable` 把文本
  指针 `sext.w` 截断成 32 位 PC，因此程序文本必须位于「virtual 低 32
  位 == physical」的共享缓冲。做法：
  - harness 按官方 fastboot_app 用 `load_model(std::istream&)`（不是
    span 重载）；stream 路径才把 k230 模块的 text/rdata section 以
    `HOST_BUFFER_ALLOCATE_SHARED` 读入 MMZ。span 路径下 section 直接
    引用 harness 的堆缓冲，截断后 PC 变成垃圾偏移。
  - MMZ shim 把 `/dev/mem` arena 映射在 `4 GiB + 0x1000_0000`（RV64
    user VA 从 4 GiB 起），低 32 位恰好等于物理地址；返回的
    phys/virt 都来自同一 bump 区。
  - RT-Smart `rt_dev_mem` patch 支持调用方指定固定 mmap 地址
    （把 `mmap_args->addr` 传给 `lwp_map_user_phy`）。
- **CPU RVV 子集缺口**：nncase 的 quantize/dequantize 等 CPU kernel 是
  RVV 向量化的，实际执行 `vmul.vv`（OPMVV funct6=0x25）与
  `vredsum.vs`（OPMVV funct6=0x00）。旧实现把前者当 `vsll`、后者当逐
  元素 `vadd`，输出“数值合理但全错”且不 trap。补上 OPMVV/OPMVX 乘法
  与 vred* 归约（只有 vd[0] 被写）后与金标对齐。
- **验证方法**：给 `execute_vector` 加临时的「首次出现编码 census」
  （opcode/funct3/funct6），从 sim.log 提取推理路径实际执行的 19 个
  向量编码；`--dump-mem-bin ADDR:LEN:PATH` 把 guest DRAM 区间写到
  文件；harness 用自描述头（magic/count/records）把 input/output
  复制到固定 scratch `0x1400_0000`，host `compare.py`（纯 stdlib）与
  `software/k230-ai/reference/test.kmodel.gold.bin` 对比（gold 由
  `gen_gold.py` 用厂商 simulator 生成，随 kmodel sha256 绑定）。
- **入口**：`./run.sh test k230-ai`（`--handshake-only` 转 K3.0 探针；
  默认完整链路，`--kpu-only` 为直接输入路径，见 K3.2 收口），报告写到
  `logs/k230-ai/k230-ai-report.{json,md}`。

## K3.2 AI2D 功能路径（2026-12-05 闭环）

- **寄存器窗口**：AI2D 在 `0x8040_0C00` 的 9×128 位配置。runtime 的
  `ai2d_builder` 把一次 resize 拆成 64×64 的瓦片（demo 的
  720×1280→320×320 为 5×3=15 次触发，最后一行 52 行高），每次写完整
  36 字后由 `0x8C` 的 bit31 触发。
- **字段解码**（字下标 = 偏移/4）：
  - `0..3`/`4..7`：源/目的通道物理地址；`8` 源行宽、`10` 目的行宽
    （16 位各两通道）；`18` channel/dst_channel、interpolation
    (1=tf_bilinear)、pad_mode、src/dst_format (3=NCHW)。
  - `12/15/32/33` = M0/M4/M2/M5（f32 位型，Q10）；纯 resize 时 M1=M3=0，
    缩放 = `M0/1024`、`M4/1024`。
  - `24` 的 bit24..31 = const_pad_ch0；`25` 的 byte0..2 =
    const_pad_ch1..3，bit26 = cmd_id；`28` 低 10 位 = 顶 padding（第一
    行瓦片），bit16..25 = 底 padding（最后一行瓦片），中间行两字段为 0；
    `29` 为水平 padding（demo 为 0，暂不支持）。
  - `30` 源瓦片跨度（13 位×2）；`31` 低 13 = 瓦片宽、bit16..28 =
    瓦片高；`34` 源瓦片原点 x/y；`35` 目的原点 x/y + bit31 calc_enable。
- **像素语义**（与厂商 C-model 逐字节一致）：内容坐标
  `src = (c + 0.5) * scale - 0.5`，fp64 双线性、边界 clamp、每通道
  uint8；四舍五入为 **.5 向上**（用 43,441 个随机平局点验证，ties-to-
  even 不符）。pad 区域按 const_pad 值填充：首行瓦片写内容上方
  `pad_top` 行、末行瓦片写内容下方 `pad_bottom` 行，x 范围 = 该瓦片列。
  demo 输出 = 320×320，内容 320×180（y=70..249），上下各 70 行常量 0。
- **厂商 oracle**：`.sc` 的 AI2D 引擎可由 KPU 程序驱动——每条寄存器字用
  `EXTRW`（opcode 22，字段 extrd=窗口字节偏移、rs=值所在 GPR）写入，
  引擎在写 `0x8C` 时执行；`--start` 参数按**十进制**解析
  （`strtol(...,10)`）。把 runtime 触发的 15 份 36 字配置 + 确定性
  720×1280×3 图像放入 shm1 运行，即得金标；guest 输出与其逐字节一致。
- **CPU RVV 缺口**（AI2D builder 路径暴露）：`vid.v`（funct6 0x14）、
  `vmv1r.v..vmv8r.v`（funct6 0x27/OPIVI，N=vs1+1）、分数 LMUL
  mf2/mf4/mf8（vtype 编码 7/6/5）与 `vncvt.x.x.w`（funct6 0x2C，
  截断窄化 2*SEW→SEW）。libstdc++ 的 locale widen 表和 nncase 的
  tensor_ops 内核依赖这些指令。
- **验收**：`./run.sh test k230-ai`（默认即完整链路）与
  `--repeat 2` 均通过——AI2D 输出 307200 字节
  与厂商引擎逐字节一致；模型输出与用该 AI2D 结果生成的金标对比：
  3/9 逐字节一致，其余 max abs diff ≤0.0137、cosine ≥0.9999993
  （fn4 残差经量化网格放大）；两次启动的所有张量哈希一致
  （报告 `deterministic: true`）。

## K5 纯性能设备（2026-12-06）

同一 MMIO/IRQ 契约下另有构建时可选的纯性能设备 `rhetsim-perf-kpu`：
enable 时用本 ISA 的 `decode()` 对 DDR 程序做 count-only 重放，不执行
conv/PDP/MFU 数学、不写 guest 内存，按 `KpuTiming` 折算作业时长并在
CLINT 截止点完成/拉 IRQ。功能模型新增 `kpu_steps()` 作为跨模型校对
（media 与 AI 均为 jobs=31、kpu_steps=43547）。重放只带程序 + 512 B
tensor 表，标量 load 读表外 L2/DDR 数据的配置会偏离（MAC 差 1.66%），
但步数/L2/DDR 字节/建模时长一致。详见 [[k230-perf]]。

AI2D 在 K6 复用同一模式：`rhetsim-perf-ai2d` 以 IRQ 191、0x8C bit31
触发和 CLINT 截止点延迟完成；功能/性能共用 36 字窗口的 `TilePlan`，
跨模型校对 15 个瓦片的像素/taps/字节/DMA 事务。详见
[[k230-ai2d-perf]]。

## 下一步（收尾）

- fn4 残余 4/25600 个 fp16 乘加舍入差（`.25/.5` 边界，`quant_type=3`
  的 i16 取整）；需要精确复刻厂商 `FP16::operator*` 的舍入。
- 其余 AI2D 配置（水平 padding、crop、shift、YUV、nearest/align_corner、
  affine）按需补齐；当前不支持的配置返回 `intr_num=2` 且正常完成中断。
- RVV 其余未建模的向量形式按需补（量化/反量化内核已覆盖）。

相关：[[k230-k3-kpu]]、[[k230-kpu-spike]]、[[k230-modeling-plan]]、
[[k230-perf]]。
