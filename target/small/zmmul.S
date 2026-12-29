/* Use full M encodings even for instructions expected to trap. */
.section .text.init,"ax"
.global _start
_start:
    li s0, 0
    la t0, trap
    csrw mtvec, t0
    csrr t0, misa
#if defined(TEST_WRAPPER) && defined(TEST_M)
    li t1, 0x40001103  # Direct and AXI with A, B and M
#elif defined(TEST_WRAPPER)
    li t1, 0x40000103  # AXI and OBI with A, B and Zmmul
#elif defined(TEST_M)
    li t1, 0x40001100
#else
    li t1, 0x40000100
#endif
    bne t0, t1, fail

    li a0, -3
    li a1, 7
#ifndef TEST_I
    mul t0, a0, a1
    li t1, -21
    bne t0, t1, fail
    mulh t0, a0, a1
    li t1, -1
    bne t0, t1, fail
    mulhsu t0, a0, a1
    bne t0, t1, fail
    mulhu t0, a0, a1
    li t1, 6
    bne t0, t1, fail

    # Interpret the same high-bit operand as signed and unsigned.
    li t2, -2
    mulh t0, a0, t2
    bnez t0, fail
    mulhsu t0, a0, t2
    bne t0, a0, fail

#endif
#ifdef TEST_M
    li a0, 31
    div s1, a0, a1
    li t0, 4
    bne s1, t0, fail
    divu s1, a0, a1
    bne s1, t0, fail
    rem s1, a0, a1
    li t0, 3
    bne s1, t0, fail
    remu s1, a0, a1
    bne s1, t0, fail

    # Signed quotient truncates toward zero. Remainder follows the dividend.
    li a0, -31
    div s1, a0, a1
    li t0, -4
    bne s1, t0, fail
    rem s1, a0, a1
    li t0, -3
    bne s1, t0, fail

    # Division by zero and signed overflow both produce defined results.
    li t0, -1
    div s1, a0, zero
    bne s1, t0, fail
    rem s1, a0, zero
    bne s1, a0, fail
    divu s1, a0, zero
    bne s1, t0, fail
    remu s1, a0, zero
    bne s1, a0, fail
    li a0, 0x80000000
    # 2^31 = 7 * 0x12492492 + 2. Signed division gives negative results.
    divu s1, a0, a1
    li t1, 0x12492492
    bne s1, t1, fail
    remu s1, a0, a1
    li t1, 2
    bne s1, t1, fail

    div s1, a0, t0
    bne s1, a0, fail
    rem s1, a0, t0
    bnez s1, fail
    bnez s0, fail

    # Align the load's CM slot with the 33-cycle divider result.
    # The bench requires both RF writes at the same edge.
    la t2, load_value
    li a0, 100
    li t3, 0
    div a2, a0, a1
    .rept 30
    addi t3, t3, 1
    .endr
    lw a3, 0(t2)
    li t0, 30
    bne t3, t0, fail
    li t0, 14
    bne a2, t0, fail
    li t0, 0x5a5
    bne a3, t0, fail
#else
    li s1, 123
    la s2, first
first:
#ifdef TEST_I
    mul s1, a0, a1
    mulh s1, a0, a1
    mulhsu s1, a0, a1
    mulhu s1, a0, a1
#endif
    div s1, a0, a1
    divu s1, a0, a1
    rem s1, a0, a1
    remu s1, a0, a1
#ifdef TEST_I
    li t0, 8
#else
    li t0, 4
#endif
    bne s0, t0, fail
    li t0, 123
    bne s1, t0, fail
#endif
    li a2, 1
    j report

trap:
#ifdef TEST_M
    j fail
#else
    li t0, 123
    bne s1, t0, fail
    csrr t0, mcause
    li t1, 2
    bne t0, t1, fail
    csrr t0, mepc
    bne t0, s2, fail
    addi s0, s0, 1
    addi s2, s2, 4
    csrw mepc, s2
    mret
#endif
fail:
#ifdef TEST_WRAPPER
    li a2, 3
report:
    li t0, 0x80001000
#else
    li a2, 0
report:
    li t0, 0x10000000
#endif
    sw a2, 0(t0)
    j .

#ifdef TEST_M
.section .rodata
.balign 4
load_value:
    .word 0x5a5
#endif
