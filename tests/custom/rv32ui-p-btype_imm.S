# See LICENSE for license details.

#*****************************************************************************
# btype_imm.S
#-----------------------------------------------------------------------------
#
# Verify B-type immediate bit placement for a forward branch with imm[11] set
# and imm[12] clear.  This catches decode bugs that treat instruction bit 7 as
# imm[12], turning a +0x880 branch into +0x1080.
#

    .section .text.init
    .globl _start
_start:
    .option push
    .option norvc
    j main
    .option pop

    .section .text
main:
    .option push
    .option norvc

    li a2, 0
    beqz a2, branch_target
    j fail
    .rept 542
        j fail
    .endr

branch_target:
    li t0, 1
    lui t1, %hi(tohost)
    addi t1, t1, %lo(tohost)
    sw t0, 0(t1)

    .rept 512
        j fail
    .endr

fail:
    li t0, 2
    lui t1, %hi(tohost)
    addi t1, t1, %lo(tohost)
    sw t0, 0(t1)
1:
    j 1b

    .option pop

    .section .tohost,"aw",@progbits
    .align 3
    .globl tohost
    .globl fromhost
tohost:
    .dword 0
fromhost:
    .dword 0
