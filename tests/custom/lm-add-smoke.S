# SPDX-License-Identifier: Apache-2.0
.section .text
.globl _start
_start:
    addi t0, zero, 19
    addi t1, zero, 23
    add  t2, t0, t1
#ifndef EXPECTED_SUM
#define EXPECTED_SUM 42
#endif
    addi t3, zero, EXPECTED_SUM
    bne  t2, t3, fail
    addi t2, zero, 1
    jal  zero, report
fail:
    addi t2, zero, 3
report:
    lui  t0, 0x80001
#ifndef REPORT_STORE
#define REPORT_STORE sw
#endif
    REPORT_STORE t2, 0(t0)
halt:
    jal  zero, halt
