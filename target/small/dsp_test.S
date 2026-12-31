# All encodings are assembled with rv32im_zicsr, even the trap cases.
.section .init,"ax"
.global _start

.macro check reg, value
    li t0, \value
    bne \reg, t0, fail
.endm

# Require one synchronous trap at the instruction, with unchanged a2.
.macro fault cause, insn:vararg
    li a2, 123
    li s0, 0
    li s1, \cause
    la s2, 1f
1:  \insn
    check s0, 1
    check a2, 123
.endm

.macro check_shift n, expected
    .insn i 0x1b, 4, a2, a0, (0x810 + \n - 4096)
    check a2, \expected
.endm

.macro check_sat n, value, expected, flag
    li a0, \value
    .insn r 0x1b, 4, 0x71, a2, a0, x\n
    csrrci t1, 0x019, 1
    bne t1, \flag, fail
    check a2, \expected
.endm

_start:
    li s0, 0x123             # First write on restart, checked by the bench
    la t0, trap
    csrw mtvec, t0
    csrr a2, misa
#ifdef TEST_STANDARD_LM
    # Standard LM retains M and A regardless of the selected B subsets.
    # Verify those bits before reusing the Small checks for every other bit.
    li t0, 0x1001
    and t1, a2, t0
    bne t1, t0, fail
    xor a2, a2, t0
#endif
#if defined(TEST_ZBA) && defined(TEST_ZBB) && defined(TEST_ZBS)
    check a2, 0x40000102
#else
    check a2, 0x40000100
#endif
    li a0, 0x80000003
    li a1, 9
#ifdef TEST_ZBA
    .insn r 0x33, 2, 0x10, a2, a0, a1   # sh1add
    .insn r 0x33, 4, 0x10, a3, a0, a2   # sh2add uses rs2 bypass
    .insn r 0x33, 6, 0x10, a4, a3, a1   # sh3add uses rs1 bypass
    check a2, 15
    check a3, 27
    check a4, 225
    xor a3, a0, a1
    check a3, 0x8000000a
    slt a2, a0, a1
    check a2, 1
    or a2, a0, a1
    check a2, 0x8000000b
#else
    fault 2, .insn r 0x33, 2, 0x10, a2, a0, a1
    fault 2, .insn r 0x33, 4, 0x10, a2, a0, a1
    fault 2, .insn r 0x33, 6, 0x10, a2, a0, a1
#endif
    # ORC.B and REV8 share funct7 with Zbs operations. Exercise both
    # sides of the split, including the independent CPOP writeback path.
#ifdef TEST_ZBB
    .insn r 0x33, 7, 0x20, a2, a0, a1  # andn
    check a2, 0x80000002
    .insn i 0x13, 5, a2, a0, 0x287     # orc.b
    check a2, 0xff0000ff
    .insn i 0x13, 5, a2, a0, 0x698     # rev8
    check a2, 0x03000080
    .insn i 0x13, 1, a2, a0, 0x602     # cpop
    addi a3, a2, 1
    check a3, 4
    .insn r 0x33, 4, 5, a2, a0, a1    # min
    check a2, 0x80000003
#else
    fault 2, .insn r 0x33, 7, 0x20, a2, a0, a1
    fault 2, .insn i 0x13, 5, a2, a0, 0x287
    fault 2, .insn i 0x13, 5, a2, a0, 0x698
    fault 2, .insn i 0x13, 1, a2, a0, 0x602
    fault 2, .insn r 0x33, 4, 5, a2, a0, a1
#endif
#ifdef TEST_ZBS
    .insn r 0x33, 1, 0x14, a2, a0, a1  # bset
    check a2, 0x80000203
    .insn i 0x13, 1, a2, a0, 0x287     # bseti
    check a2, 0x80000083
    .insn i 0x13, 1, a2, a0, 0x698     # binvi
    check a2, 0x81000003
    .insn i 0x13, 5, a2, a0, 0x49f     # bexti
    check a2, 1
    .insn i 0x13, 1, a2, a0, 0x481     # bclri
    check a2, 0x80000001
#else
    fault 2, .insn r 0x33, 1, 0x14, a2, a0, a1
    fault 2, .insn i 0x13, 1, a2, a0, 0x287
    fault 2, .insn i 0x13, 1, a2, a0, 0x698
    fault 2, .insn i 0x13, 5, a2, a0, 0x49f
    fault 2, .insn i 0x13, 1, a2, a0, 0x481
#endif
#ifdef TEST_ZICOND
    .insn r 0x33, 5, 7, a2, a0, a1      # czero.eqz
    .insn r 0x33, 7, 7, a3, a0, a2      # czero.nez
    .insn r 0x33, 7, 7, a4, a0, a3
    .insn r 0x33, 5, 7, a5, a4, zero
    bne a2, a0, fail
    bnez a3, fail
    bne a4, a0, fail
    bnez a5, fail
#else
    fault 2, .insn r 0x33, 5, 7, a2, a0, a1
    fault 2, .insn r 0x33, 7, 7, a2, a0, a1
#endif

    # The previous custom-1 words are illegal in every profile.
    .irp op, 0, 1, 2, 3, 4
        fault 2, .insn r 0x2b, \op, 0, a2, a0, a1
    .endr
    # Neighbouring encodings are outside the selected RV32 subset.
    fault 2, .insn r 0x1b, 4, 0x40, a2, a0, x0   # PSRLI.H needs bit 24
    fault 2, .insn r 0x1b, 4, 0x70, a2, a0, x15  # SATI needs bit 25
    fault 2, .insn r 0x3b, 0, 0x41, a2, a0, a1
    fault 2, .insn r 0x3b, 7, 0x41, a2, a0, a1
    fault 2, .insn r 0x0b, 1, 0, a2, a0, a1
    fault 2, .insn r 0x0b, 4, 0, a2, a0, a1
    fault 2, .insn r 0x0b, 2, 1, a2, a0, a1

    # PACK with rs2=x0 is also the RV32 Zbb ZEXT.H encoding. A nonzero
    # register containing zero is still PACK and needs the selected subset.
    li a0, 0x8123abcd
    li a1, 0
#if defined(TEST_PEXT_SMALL_DSP) || defined(TEST_ZBB)
    .insn r 0x33, 4, 4, a2, a0, zero
    check a2, 0xabcd
#else
    fault 2, .insn r 0x33, 4, 4, a2, a0, zero
#endif
#ifdef TEST_PEXT_SMALL_DSP
    .insn r 0x33, 4, 4, a2, a0, a1
    check a2, 0xabcd
    # P 0.61 xsat and xcsr alias bit 0. Check reset, read-only zeros
    # and back-to-back CSR operations, including returned old values.
    li a0, -1
    csrrw a2, 0x019, a0
    csrrci a3, 0x01f, 1
    csrrsi a4, 0x019, 2
    csrrwi a5, 0x01f, 31
    csrrc a6, 0x019, a0
    csrr a7, 0x01f
    check a2, 0
    check a3, 1
    check a4, 0
    check a5, 0
    check a6, 1
    check a7, 0

    # SATI width 16 (encoded 15). Discarding rd must not discard xsat.
    # The immediately following non-saturating SATI must preserve it.
    li a0, 32768
    csrwi 0x01f, 0
    .insn r 0x1b, 4, 0x71, zero, a0, x15
    .insn r 0x1b, 4, 0x71, a2, zero, x15
    csrrwi a3, 0x01f, 0
    csrr a4, 0x019
    check a2, 0
    check a3, 1
    check a4, 0

    # A taken branch must squash both the result and the saturation.
    li a2, 123
    beq a2, a2, 6f
    .insn r 0x1b, 4, 0x71, a2, a0, x15
6:  csrr a3, 0x019
    check a3, 0
    check a2, 123

    # Clear immediately after a saturating result (no stale OR), then
    # set through SATI after an explicit clear (no dropped update).
    .insn r 0x1b, 4, 0x71, a2, a0, x15
    csrwi 0x019, 0
    csrr a3, 0x01f
    csrwi 0x019, 0
    .insn r 0x1b, 4, 0x71, a4, a0, x15
    csrrci a5, 0x01f, 1
    check a2, 32767
    check a3, 0
    check a4, 32767
    check a5, 1

    # Independent SATIs must not serialize on the implicit sticky bit.
    # The Small bench checks that these four reach EX in four cycles.
    li a0, 32768
    .insn r 0x1b, 4, 0x71, a2, a0, x15
    .insn r 0x1b, 4, 0x71, a3, a0, x15
    .insn r 0x1b, 4, 0x71, a4, a0, x15
    .insn r 0x1b, 4, 0x71, a5, a0, x15
    csrrci a6, 0x019, 1
    check a2, 32767
    check a3, 32767
    check a4, 32767
    check a5, 32767
    check a6, 1

    li s6, 1
    li a0, 0x8001fffe
#include "vectors.inc"
    # On Small, the bench interrupts the first packed multiply with reset.
    # Leave the flag set so the startup CSR checks detect a stale flag.
    csrwi 0x019, 1
    la s4, vectors
    la s5, vectors_end
2:  lw a0, 0(s4)
    lw a1, 4(s4)
    .insn r 0x3b, 7, 0x40, a2, a0, a1      # packed signed high
    mul a3, a0, a1
    .insn r 0x3b, 7, 0x40, a4, a1, a0
    mulh a5, a0, a1
    .insn r 0x3b, 7, 0x40, a6, a0, a1
    mulhsu a7, a0, a1
    .insn r 0x3b, 7, 0x40, t1, a0, a1
    mulhu t2, a0, a1
    .insn r 0x3b, 0, 0x40, t3, a0, a1      # independent sums
    .insn r 0x33, 4, 4, t4, a0, a1      # pack
    lw t0, 8(s4)
    bne a3, t0, fail
    lw t0, 12(s4)
    bne a5, t0, fail
    lw t0, 16(s4)
    bne a7, t0, fail
    lw t0, 20(s4)
    bne t2, t0, fail
    lw t0, 24(s4)
    bne a2, t0, fail
    bne a4, t0, fail
    bne a6, t0, fail
    bne t1, t0, fail
    lw t0, 28(s4)
    bne t3, t0, fail
    lw t0, 32(s4)
    bne t4, t0, fail
    addi s4, s4, 36
    bne s4, s5, 2b

    li a0, 0x80007fff
    .insn r 0x3b, 7, 0x40, a1, a0, a0
    .insn r 0x3b, 0, 0x40, a2, a1, a1
    .insn r 0x33, 4, 4, a3, a2, zero
    check a1, 0x40003fff
    check a2, 0x80007ffe
    check a3, 0x7ffe
    .insn r 0x3b, 7, 0x40, zero, a0, a0
    beq a2, a2, 3f
    .insn r 0x3b, 7, 0x40, a3, a0, a0
3:  check a3, 0x7ffe
    csrrwi a2, 0x01f, 0
    check a2, 1
    # Packed wrap and negative products do not report saturation.
    li a0, 0x7fff7fff
    .insn r 0x3b, 0, 0x40, a2, a0, a0
    .insn r 0x3b, 7, 0x40, a3, a0, a2
    csrr a4, 0x019
    check a2, 0xfffefffe
    check a3, -1
    check a4, 0
#else
    fault 2, .insn r 0x3b, 0, 0x40, a2, a0, a1
    fault 2, .insn r 0x3b, 7, 0x40, a2, a0, a1
    fault 2, .insn r 0x1b, 4, 0x40, a2, a0, x23
    fault 2, .insn r 0x33, 4, 4, a2, a0, a1
    fault 2, .insn r 0x1b, 4, 0x71, a2, a0, x15
    fault 2, csrr a2, 0x019
    fault 2, csrrwi a2, 0x01f, 1
#endif

    # Zilx 0.9 uses AMO, rs1=index and rs2=base. Use a sentinel base
    # for illegal words so the bench can also catch a stray transaction.
    li a0, 0x80003ffc
    li a1, 0
    fault 2, .insn r 0x0b, 0, 0, a2, a0, a1   # previous custom-0 LBX
    fault 2, .insn r 0x0b, 2, 0, a2, a0, a1   # previous custom-0 LWX
    # All 88 reserved RV32 combinations of these three modes, aq/rl and
    # funct3. No byte form in lx, no doubleword, unsigned word or lxsuw.
    .irp mode, 0x49, 0x4a, 0x4b, 0x69, 0x6a, 0x6b, 0x78, 0x79, 0x7a, 0x7b
        .irp width, 0, 1, 2, 3, 4, 5, 6, 7
            fault 2, .insn r 0x2f, \width, \mode, a2, a1, a0
        .endr
    .endr
    .irp width, 0, 3, 4, 6, 7
        fault 2, .insn r 0x2f, \width, 0x48, a2, a1, a0
    .endr
    .irp width, 3, 6, 7
        fault 2, .insn r 0x2f, \width, 0x68, a2, a1, a0
    .endr
#ifdef TEST_ZILX
    la a0, samples
    li a1, 1
    .insn r 0x2f, 0, 0x68, a2, a1, a0    # lxsb
    addi a3, a2, 1
    check a3, -127
    .insn r 0x2f, 4, 0x68, a2, a1, a0    # lxsbu
    check a2, 128
    lw a1, 8(a0)
    .insn r 0x2f, 2, 0x68, a2, a1, a0    # lxsw, index from load
    addi a3, a2, 1
    check a3, 0x81234568
    li a1, 3
    .insn r 0x2f, 1, 0x68, a2, a1, a0    # lxsh
    .insn r 0x2f, 5, 0x68, a3, a1, a0    # lxshu
    check a2, 0xffff8123
    check a3, 0x8123
    li a1, 6
    .insn r 0x2f, 1, 0x48, a2, a1, a0    # lxh
    .insn r 0x2f, 5, 0x48, a3, a1, a0    # lxhu
    check a2, 0xffff8123
    check a3, 0x8123
    li a1, 4
    .insn r 0x2f, 2, 0x48, a2, a1, a0    # lxw
    check a2, 0x81234567
    li a1, 0x40000001
    .insn r 0x2f, 2, 0x68, a1, a1, a0    # wrap, rd == index
    check a1, 0x81234567
    .insn r 0x2f, 0, 0x68, a1, zero, a0
    check a1, 0x34
    addi a0, a0, 4
    li a1, -1
    .insn r 0x2f, 2, 0x68, a2, a1, a0
    check a2, 0x7fff8034
    .insn r 0x2f, 0, 0x68, a2, a1, a0
    check a2, 127
    addi s3, a0, -1
    fault 4, .insn r 0x2f, 5, 0x48, a2, a1, a0
    addi s3, a0, -3
    addi a0, a0, 1
    fault 4, .insn r 0x2f, 2, 0x68, a2, a1, a0
    fault 4, .insn r 0x2f, 2, 0x68, zero, a1, a0
    li a0, 0x80003ffc
    .insn r 0x2f, 2, 0x68, zero, a1, a0
    li a0, 0x80004000
    beq a1, a1, 4f
    .insn r 0x2f, 2, 0x68, a2, a1, a0
4:  check a2, 123
#ifdef TEST_STANDARD_LM
    # A and Zilx coexist in the AMO major opcode. A real atomic read and
    # update must still work, then a Zilx read must see the updated word.
    li a0, 0x80003ff0
    li a1, 7
    .insn r 0x2f, 2, 0x08, a2, a0, zero  # lr.w
    .insn r 0x2f, 2, 0x0c, a3, a0, a1    # sc.w
    check a2, 5
    check a3, 0
    .insn r 0x2f, 2, 0x48, a4, zero, a0
    check a4, 7
#endif
#else
    .irp width, 1, 2, 5
        fault 2, .insn r 0x2f, \width, 0x48, a2, a1, a0
    .endr
    .irp width, 0, 1, 2, 4, 5
        fault 2, .insn r 0x2f, \width, 0x68, a2, a1, a0
    .endr
#endif
    li a2, 1
    j report
trap:
    csrr t0, mcause
    bne t0, s1, fail
    csrr t0, mepc
    bne t0, s2, fail
    csrr t1, mtval
    li t2, 2
    bne s1, t2, 5f
    lw s3, 0(s2)
5:  bne t1, s3, fail
    addi t0, t0, 4
    csrw mepc, t0
    addi s0, s0, 1
    mret
fail:
    li a2, 0
report:
    li t0, 0x10000000
    sw a2, 0(t0)
    j .

.section .rodata
.balign 4
samples:
    .word 0x7fff8034, 0x81234567, 1
