# Local SRAM only. Exercise consecutive producers, redirects, and trap return.
.section .init,"ax"
.global _start
# Check the entire word after each store, including the untouched lanes.
.macro check_store op, offset, expected
    sw a0, 12(s3)
    \op t2, 12+\offset(s3)
    lw t0, 12(s3)
    li t1, \expected
    bne t0, t1, fail
.endm

.macro expect_fault cause, insn:vararg
    li s0, 0
    li s1, \cause
    la s2, 1f
1:  \insn
    beqz s0, fail
.endm

_start:
    la t0, trap
    csrw mtvec, t0
    li s3, 0x80003000
    li a0, 0xfedc8001
    sw a0, 0(s3)
    li a1, 7
    sw a1, 4(s3)
    li t2, 0x12345678
    check_store sb, 0, 0xfedc8078
    check_store sb, 1, 0xfedc7801
    check_store sb, 2, 0xfe788001
    check_store sb, 3, 0x78dc8001
    check_store sh, 0, 0xfedc5678
    check_store sh, 2, 0x56788001
    li s4, 32
loop:
    lw a2, 0(s3)
    addi a3, a1, 4
    bne a2, a0, fail
    li t0, 11
    bne a3, t0, fail

    lw a2, 4(s3)
    mul a4, a3, a1
    add a5, a2, a4
    li t0, 84
    bne t0, a5, fail
    lw a2, 0(s3)
    li a2, 9
    addi a2, a2, -2
    bne a2, a1, fail
    lw a2, 0(s3)
    lw a2, 4(s3)
    bne a2, a1, fail
    lw zero, 0(s3)
    bnez zero, fail
    lb t0, 1(s3)
    lbu t1, 1(s3)
    add t2, t0, t1
    bnez t2, fail
    lh t0, 0(s3)
    lhu t1, 0(s3)
    add t2, t0, t1
    li t3, 2
    bne t2, t3, fail
    lw a2, 0(s3)
    sw a2, 8(s3)
    lw t0, 8(s3)
    bne a0, t0, fail
    jal ra, outer
    bne a2, a1, fail
    addi s4, s4, -1
    bnez s4, loop
    csrw mscratch, a0
    lw a2, 4(s3)
    csrr a3, mscratch
    bne a2, a1, fail
    bne a3, a0, fail
    expect_fault 4, lw a2, 2(s3)
    bne a2, a1, fail
    expect_fault 6, sw a1, 1(s3)
    lw t0, 0(s3)
    bne t0, a0, fail
    expect_fault 3, ebreak
    expect_fault 11, ecall
    expect_fault 2, csrr a2, 0x7b0
    expect_fault 2, csrr a2, cycle
    expect_fault 2, csrr a2, time
    expect_fault 2, csrr a2, instret
    expect_fault 2, csrr a2, mcycleh
    expect_fault 2, csrw minstret, a1
    expect_fault 2, csrw mcountinhibit, a1
    bne a2, a1, fail
#ifndef REPORT_VALUE
#define REPORT_VALUE 1
#endif
    li a2, REPORT_VALUE
    j report
outer:
    mv s5, ra
    jal ra, inner
    mv ra, s5
    ret
    j fail
inner:
    lw a2, 4(s3)
    ret
    j fail
trap:
    csrr t0, mcause
    bne t0, s1, fail
    csrr t0, mepc
    bne t0, s2, fail
    addi t0, t0, 4
    csrw mepc, t0
    li s0, 1
    mret
fail:
    li a2, 0
report:
    li t0, 0x10000000
#ifndef REPORT_STORE
#define REPORT_STORE sw
#endif
    REPORT_STORE a2, 0(t0)
    j .
