# SPDX-License-Identifier: Apache-2.0
.section .text
.globl _start
_start:
    li t0, 0x2000fffC
    li t1, 6
    li t2, 7
    mul t1, t1, t2
    sw t1, 0(t0)
    fence rw, rw
    lw t3, 0(t0)
    li t4, 42
    bne t3, t4, fail
    li t5, 0x10000020
    sw t3, 0(t5)
1:  j 1b
fail:
    ebreak
    j fail
