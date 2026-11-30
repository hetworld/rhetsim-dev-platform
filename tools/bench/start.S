# SPDX-License-Identifier: Apache-2.0
#
# Freestanding RV64 Linux entry point for rhetsim-bench.
# RISC-V Linux starts a static ELF with argc at 0(sp) and argv at 8(sp).

    .section .text.start,"ax",@progbits
    .globl _start
    .type _start,@function
_start:
    .option push
    .option norelax
    la gp, __global_pointer$
    .option pop
    mv a0, sp
    andi sp, sp, -16
    call bench_main
    li a7, 93
    ecall
1:
    j 1b
    .size _start, .-_start

    .section .sdata,"aw",@progbits
    .align 3
    .globl __global_pointer$
__global_pointer$:
    .dword 0
