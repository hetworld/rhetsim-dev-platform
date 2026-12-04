---
name: rvv-gpgpu-isa-draft
description: 草案 v0.1：GPGPU 的定制化 RVV 子集 + 私有 Xgpu 指令扩展（已定 VLEN/低精度/执行模型/opcode 分配）
status: draft
metadata:
  type: project
---

# GPGPU RVV + 私有指令扩展草案（v0.1）

> 状态：**草案，不是冻结规范**。2026-12-04 已定四项 v0.1 决策：
> 1. **VLEN=256**（Zvl256b），代码保持 VLEN 无关；
> 2. **混合低精度**：私有 `xgpu.mma` 做 INT8/FP16/BF16（FP32 累加），
>    标准 Zvfh 后补；
> 3. **v0.1 用 hart-array**；warp-as-vector 推迟到 S6 评估；
> 4. **custom-0 张量 / custom-1 SIMT+同步 / custom-2 DMA+内存序 /
>    custom-3 保留**。
>
> 关联：[[platform-support-plan]]、[[simulator-platform-roadmap]]。

## 1. 目标与范围

- GPGPU 指令基础：**标准 RVV 子集**（可执行、可编译）+ **私有 Xgpu
  扩展**（张量、SIMT 控制、DMA、同步）。
- v0.1 冻结 RVV-G0 与首批 Xgpu 编码；不冻结全部指令。
- 不追求 CUDA 兼容；编程模型 = RISC-V + RVV intrinsics + Xgpu intrinsics。

## 2. 设计原则

1. **RVV 尽量标准**：编码、CSR、ABI 都用标准；定制只进私有 opcode。
2. **私有 opcode 只补 RVV 不擅长的**：矩阵乘加、warp/CTA 同步、异步
   DMA、张量搬运；通用算术/访存继续用 RVV。
3. **功能模型先行**：先保证 kernel 结果正确，再做性能模型。
4. **工具链可落地**：LLVM RVV 通道 + Xgpu intrinsic/inline asm。

## 3. RVV 基础子集（RVV-G0）

### 3.1 固定参数（v0.1 决策）

| 参数 | 值 | 说明 |
|---|---|---|
| 规范版本 | RVV 1.0 | 已 ratified |
| VLEN | **256**（Zvl256b） | 32 lane × SEW32 用 LMUL=4；代码按 `vlenb` 动态处理 |
| ELEN | 64 | 支持 8/16/32/64 位元素 |
| SEW | 8/16/32/64 | INT8/INT16/FP16/FP32/FP64 |
| LMUL | 1/2/4/8 + 分数 | 标准约束 |
| FP16/BF16 | 私有 `xgpu.mma` | 标准 Zvfh 作为后续可选 |

### 3.2 必选指令组（RVV-G0）

- 配置：`vsetvli` / `vsetivli` / `vsetvl`；
- 整数算术：`vadd`/`vsub`/`vand`/`vor`/`vxor`/`vsll`/`vsrl`/`vsra`/
  `vmul`；
- 比较/掩码：`vmseq`/`vmsne`/`vmslt`/`vmsle`/`vmsgt`，`vmand`/`vmor`/
  `vmxor`/`vcpop`/`vfirst`；
- 重排：`vrgather`/`vslideup`/`vslidedown`；
- 归约：`vredsum`/`vredmax`/`vredmin`/`vredand`/`vredor`/`vredxor`；
- 访存：单位步长 `vle8/16/32/64`、`vse8/16/32/64`；strided/indexed 可选；
- 扩展/窄化：`vwmul`/`vwmacc`/`vnclip`（INT8 点积关键）；
- 浮点（启用 F/D 时）：`vfadd`/`vfsub`/`vfmul`/`vfmacc`/`vfcvt`。

### 3.3 低精度与 FP 语义

- **INT8/FP16/BF16 矩阵乘加走 `xgpu.mma`**，不走标准向量 FP16；
- 默认语义（S0 冻结）：FP16/BF16 输入、FP32 累加、RN 舍入；
  INT8 输入、INT32 累加、默认饱和（可由 `tensor_cfg` 改 wrap）；
- FTZ/NaN/次正规行为在 S0 明确；v0.1 默认不 FTZ；
- 标准 Zvfh（FP16 向量元素运算）作为后续可选扩展；BF16 先只走
  `xgpu.mma`。

### 3.4 CSR 与异常

- 标准 RVV CSR：`vstart`、`vxsat`、`vxrm`、`vcsr`、`vl`、`vtype`、`vlenb`；
- 未实现指令按 illegal instruction；
- 访存越界/非对齐按标准异常；v0.1 不做向量原子。

## 4. 私有指令扩展（Xgpu）

### 4.1 空间分配（v0.1 决策）

| 空间 | 编码 | 用途 | 内容 |
|---|---|---|---|
| custom-0 | `0x0B` | 张量/矩阵 | `xgpu.mma`、`tld`、`tst`、`tcnv` |
| custom-1 | `0x2B` | SIMT 控制 + 同步 | `tid/wid/laneid`、`shfl`、`ballot`、`bar.*`、`sem.*` |
| custom-2 | `0x5B` | 异步 DMA + 内存序 | `dma.*`、`fence.tensor` |
| custom-3 | `0x7B` | 保留 | 后续 atomics/crypto/vendor |

每个空间用 `funct3` 分子类、`funct7` 分变体；v0.1 只冻结下表首批指令。

### 4.2 首批编码表（草案，待汇编器/ABI 评审）

| 空间 | 指令 | funct3 | funct7 | 操作数 / 语义 |
|---|---|---|---|---|
| custom-0 | `xgpu.mma.int8` | 0 | 0x00 | `vd`(INT32 累加), `vs1`/`vs2`(INT8)，形状见 `tensor_cfg` |
| custom-0 | `xgpu.mma.fp16` | 0 | 0x01 | `vd`(FP32), `vs1`/`vs2`(FP16) |
| custom-0 | `xgpu.mma.bf16` | 0 | 0x02 | `vd`(FP32), `vs1`/`vs2`(BF16) |
| custom-0 | `xgpu.tld` | 1 | 0x00 | `rd`=目的 vector group，`rs1`=地址，配置见 `tensor_cfg` |
| custom-0 | `xgpu.tst` | 2 | 0x00 | `rs1`=地址，`vs2`=源 vector group |
| custom-0 | `xgpu.tcnv` | 3 | 0x00 | `vd`=目的，`vs1`=源；转置/类型转换由 `tensor_cfg` 选 |
| custom-1 | `xgpu.tid` | 0 | 0x00 | `rd`=线程 ID |
| custom-1 | `xgpu.wid` | 0 | 0x01 | `rd`=warp ID |
| custom-1 | `xgpu.laneid` | 0 | 0x02 | `rd`=lane ID（0..31） |
| custom-1 | `xgpu.shfl` | 1 | 0x00 | `rd`=结果，`rs1`=值，`rs2`=lane |
| custom-1 | `xgpu.ballot` | 2 | 0x00 | `rd`=32-bit mask，`rs1`=谓词 |
| custom-1 | `xgpu.bar.warp` | 3 | 0x00 | warp 屏障 |
| custom-1 | `xgpu.bar.cta` | 3 | 0x01 | CTA 屏障 |
| custom-1 | `xgpu.sem.arrive` | 4 | 0x00 | `rs1`=信号量地址 |
| custom-1 | `xgpu.sem.wait` | 4 | 0x01 | `rs1`=信号量地址，`rs2`=期望值 |
| custom-2 | `xgpu.dma.copy` | 0 | 0x00 | `rs1`=目的，`rs2`=源，`rd`=大小/描述符 |
| custom-2 | `xgpu.dma.prefetch` | 0 | 0x01 | `rs1`=地址，`rs2`=大小 |
| custom-2 | `xgpu.dma.commit` | 1 | 0x00 | `rd`=token |
| custom-2 | `xgpu.dma.wait` | 1 | 0x01 | `rs1`=token |
| custom-2 | `xgpu.fence.tensor` | 2 | 0x00 | 张量/共享内存屏障 |
| custom-3 | 保留 | — | — | 不分配 |

> 编码是**草案**：字段语义可能随 ABI 评审调整；汇编器/反汇编器与
> 模拟器必须共用同一张表。

### 4.3 张量状态与寄存器

- **复用 RVV 向量寄存器**作为 tensor fragment（一个或多个 LMUL group），
  不引入独立 tile 寄存器文件；
- tile 形状/数据类型/转置位放在 `xgpu.tensor_cfg`（0x800–0x80F）；
- `xgpu.mma`：`vd` 累加器，`vs1`/`vs2` 操作数；dtype 由 funct7 选；
- 低精度语义见 3.3；S0 冻结舍入/饱和细节。

### 4.4 自定义 CSR（草案）

| CSR | 名称 | 权限 | 说明 |
|---|---|---|---|
| 0x800 | `xgpu.tensor_cfg0` | RW | dtype/layout/转置 |
| 0x801 | `xgpu.tensor_cfg1` | RW | M/N/K 形状 |
| 0x802 | `xgpu.barrier_state` | RW | 屏障状态/epoch |
| 0x803 | `xgpu.dma_desc` | RW | DMA 描述符扩展 |
| 0xC00 | `xgpu.ctaid` | RO | CTA ID |
| 0xC01 | `xgpu.nctaid` | RO | CTA 数量 |
| 0xC02 | `xgpu.grid_dim` | RO | 网格维度 |
| 0xC03 | `xgpu.block_dim` | RO | block 维度 |
| 0xC04 | `xgpu.version` | RO | Xgpu 版本 |

线程/warp/lane ID 用 `xgpu.tid/wid/laneid` 指令，不重复占 CSR。

### 4.5 ABI / kernel 约定（草案）

- kernel 入口：`a0` = 参数指针，`a1` = 网格/块描述符；
- grid/block 维度通过描述符或 `xgpu.*` CSR 传递；
- 每线程栈/共享内存由 runtime 分配，地址窗口区分 global/shared；
- 屏障/完成：`xgpu.bar.*` + `xgpu.sem.*`；
- 错误返回：`a0` 返回状态码，异常走 trap；
- Xgpu 版本写入 ELF note/元数据，加载器校验。

## 5. 执行模型与 SIMT 映射

### 5.1 v0.1 决策：hart-array

- 沿用现有 `SimtHart`：一个 lane/线程 = 一个轻量 RISC-V hart；
- `WARP_SIZE` 默认 32，warp = 32 个 hart；`xgpu.shfl/ballot/bar.*`
  在 warp 范围内由模拟器实现；
- RVV 是每 hart 的向量能力；Xgpu 负责 warp/CTA 级操作；
- 优点：功能模型简单，普通 RISC-V 线程可编译；与现有代码一致；
- 缺点：性能和面积模型不像真实 GPU；用分析式性能模型补偿。

### 5.2 warp-as-vector（S6 评估，不在 v0.1）

- 一个 warp 映射到一组 RVV 寄存器（VLEN=256、SEW=32、LMUL=4 =
  32 lane）；
- 需要编译器把线程代码向量化，Xgpu 补 shuffle/barrier/发散；
- 优点：更接近 GPU，性能模型自然；缺点：编译器和发散处理复杂。

### 5.3 发散与内存

- v0.1：每个 hart 自然发散；warp 屏障由 runtime/模拟器同步；
- 内存：global DRAM + shared scratchpad；DMA 显式搬运；
- 内存序：`xgpu.fence.tensor` + 标准 fence；S0 明确 global/shared/DMA
  的可见性规则。

## 6. 工具链与运行时

- 编译器：LLVM RVV 后端 + Xgpu intrinsic（或 inline asm）；可选轻量
  pass 识别 tensor op；
- 汇编器/反汇编器：支持 `xgpu.*` 和自定义 CSR；
- 运行时：kernel launch、参数/网格、shared memory、屏障、DMA、错误码；
- 驱动：v0.1 先 bare-metal/RTOS；Linux KMD/UMD 后续；
- 编译选项：`-march=rv64gcv...`、`-mrvv-vector-bits=...`；
- 低精度：MMA 用私有 intrinsic；Zvfh 后补。

## 7. 模拟器实现计划

| 阶段 | 内容 | 验收 |
|---|---|---|
| S0 | 评审并冻结 RVV-G0、Xgpu 首批编码、低精度语义 | 本文档 v0.1 冻结 |
| S1 | 解释器实现 RVV-G0 + 新 CPU profile（含 `v`） | RVV 单测/小型 kernel 通过 |
| S2 | JIT 支持 RVV-G0（可分批） | JIT/解释器结果一致 |
| S3 | Xgpu 解码 + 汇编器/反汇编 + CSR | 私有指令单测 |
| S4 | 工具链 intrinsic + kernel ABI + runtime | 编译并运行 GEMM/conv/softmax |
| S5 | GPGPU 集成（SimtHart 执行 RVV/Xgpu） | 功能结果与标量 golden 一致 |
| S6 | 性能模型（分析式）+ warp-as-vector 评估 | 延迟/吞吐可解释；评估结论 |

## 8. 验证与基准

- RVV 合规子集：标准 RVV 测试 + 自定义单测；
- 微型 kernel：GEMM（INT8/FP16/BF16）、conv、softmax、layernorm；
- golden：标量 C 参考实现；
- 私有 opcode：编码/解码往返、异常、版本兼容；
- 性能：算子延迟/吞吐、DMA 带宽、屏障开销；
- 与 CPU 标量/RVV 路径对比，确认加速比来源。

## 9. 风险

- **RVV 实现成本**：解释器 + JIT + 测试是数月级；
- **工具链碎片化**：私有 opcode 需要 LLVM intrinsic/inline asm 与版本管理；
- **hart-array 性能失真**：功能正确但性能模型需要校准；
- **低精度语义**：FP16/BF16 舍入、饱和、NaN 要早定；
- **生态**：客户可能要求 CUDA/OpenCL 兼容，明确不做。

## 10. 剩余待定

1. `xgpu.mma` 的舍入/饱和/NaN/次正规细节（S0 冻结）。
2. `tensor_cfg` 的位布局（M/N/K、dtype、layout、transpose）。
3. kernel ABI 细节：参数结构、grid/block、shared memory 分配。
4. 工具链维护方式：LLVM intrinsic 还是自定义 dialect；谁维护补丁。
5. global/shared/DMA 的 fence 语义与可见性。
6. v0.1 是否只做 bare-metal/RTOS，还是同步做 Linux KMD。
7. warp-as-vector 的评估标准与 S6 时间点。

## 相关

- [[platform-support-plan]] — GPGPU 场景与优先级
- [[simulator-platform-roadmap]] — B2/B3 事务与时序接口
- [[hetero-riscv-soc]] — 现有 RISC-V/加速器实现
