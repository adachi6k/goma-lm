.option norvc
.section .text.init
.globl _start
_start:
    la t0, trap
    csrw mtvec, t0
    li s0, 0

    li t1, -1
    csrr t1, mconfigptr
    bnez t1, fail
    li t1, -1
    csrrci t1, mconfigptr, 0
    bnez t1, fail

    la s1, 1f
1:  csrw mconfigptr, zero
    j fail

    # A zero register value still requests a write when rs1 is not x0.
    li t0, 0
    la s1, 1f
1:  csrrs t1, mconfigptr, t0
    j fail

#ifdef TEST_SMODE
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1f
    csrw pmpcfg0, t0
    la t0, lower_privilege
    csrw mepc, t0
    li t0, 0x800
    csrw mstatus, t0
    li s3, 1
    mret
#elif defined(TEST_UMODE)
    la t0, lower_privilege
    csrw mepc, t0
    csrw mstatus, zero
    mret
#endif
#if defined(TEST_UMODE) || defined(TEST_SMODE)
lower_privilege:
    la s1, 1f
1:  csrr t1, mconfigptr
    j fail
#ifdef TEST_SMODE
    beqz s3, user_done
    li s3, 0
    la t0, lower_privilege
    csrw sepc, t0
    sret
user_done:
    li t0, 4
#else
    li t0, 3
#endif
#else
    li t0, 2
#endif
    bne s0, t0, fail
    li gp, 1
    j finish

.align 2
trap:
    csrr t0, mcause
    li t1, 2
    bne t0, t1, fail
    csrr t0, mepc
    bne t0, s1, fail
    addi s0, s0, 1
    addi t0, t0, 8
    csrw mepc, t0
    mret

fail:
    li gp, 3
finish:
    la t0, tohost
    sw gp, 0(t0)
1:  j 1b

.section .tohost,"aw",@progbits
.balign 8
.globl tohost
tohost: .dword 0
