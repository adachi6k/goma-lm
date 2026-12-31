# One fixed-width instruction per slot. Check every PC against ports_tb.sv.
.section .init,"ax"
.global _start
_start:
    auipc s0, 0
    addi t0, s0, 0x80
    csrw mtvec, t0
    lui s1, 0x80003
    lui a0, 0x12345             # 10
    addi a0, a0, 0x678
    addi a1, zero, 0xab
    sw a0, 0(s1)
    sb a1, 1(s1)                # 20
    lw a2, 0(s1)
    add a3, a2, a1              # load-use stall
    lw a4, 0x44(s0)             # read the same word as the fetch port
    sw a3, 4(s1)                # 30
    addi t1, zero, 1
    addi t2, zero, 2
    add t3, t1, t2
    addi a5, zero, 3            # 40
    beq a5, t3, taken
    sw zero, 8(s1)              # killed by branch
taken:
    sw a4, 12(s1)
    lw a6, 2(s1)                # 50 misaligned, no data transaction
    sw zero, 16(s1)             # skipped by trap return
    lw a7, 4(s1)
    sw a7, 20(s1)
    addi t4, zero, 1            # 60
    sw t4, 24(s1)
    j .
.org 0x80
trap:
    csrr t0, mcause
    sw t0, 28(s1)
    csrr t0, mepc
    addi t0, t0, 8
    csrw mepc, t0               # 90
    mret
