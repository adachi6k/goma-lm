#define BEGIN .section .text.init; .align 6; .globl _start; _start:
#define PASS li a0,1; la a2,tohost; sw a0,0(a2); 1: j 1b
#define FAIL(n) li a0,n; la a2,tohost; sw a0,0(a2); 1: j 1b

BEGIN
  .option norvc
  la t0, words
  li t1, 0x12345678
  sw t1, 0(t0)

  lr.w t2, (t0)
  bne t2, t1, fail1
  li t3, 0x55aa55aa
  sc.w t4, t3, (t0)
  bnez t4, fail2
  lw t5, 0(t0)
  bne t5, t3, fail3

  # SC without a reservation fails and performs no store.
  li t3, 0xdeadbeef
  sc.w t4, t3, (t0)
  beqz t4, fail4
  lw t5, 0(t0)
  li t6, 0x55aa55aa
  bne t5, t6, fail5

  # A store to another word preserves the reservation.
  lr.w t2, (t0)
  sw zero, 4(t0)
  sc.w t4, t1, (t0)
  bnez t4, fail6

  # An overlapping local store invalidates it.
  lr.w t2, (t0)
  sw zero, 0(t0)
  sc.w t4, t3, (t0)
  beqz t4, fail7
  lw t5, 0(t0)
  bnez t5, fail8
  PASS
fail1: FAIL(2)
fail2: FAIL(3)
fail3: FAIL(4)
fail4: FAIL(5)
fail5: FAIL(6)
fail6: FAIL(7)
fail7: FAIL(8)
fail8: FAIL(9)

  .pushsection .tohost,"aw",@progbits
  .align 6
tohost: .word 0,0
  .popsection
  .section .data
  .align 4
words: .word 0,0
