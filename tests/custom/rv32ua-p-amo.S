#define RVTEST_CODE_BEGIN           \
    .section .text.init;            \
    .align 6;                       \
    .globl _start;                  \
_start:

#define RVTEST_DATA_BEGIN           \
    .pushsection .tohost,"aw",@progbits; \
    .align 6;                       \
    .globl tohost;                  \
tohost:  .word 0;                   \
    .word 0;                        \
    .popsection;                    \
    .section .data;                 \
    .align 4;

#define CHECK(reg, value, code)     \
    li t4, value;                   \
    bne reg, t4, fail_ ## code;

RVTEST_CODE_BEGIN
  .option norvc
  la t4, trap_handler
  csrw mtvec, t4
  li s0, 0
  la t0, atomic_word

  li t1, 5
  li t2, 7
  sw t1, 0(t0)
  amoadd.w t3, t2, (t0)
  CHECK(t3, 5, 1)
  lw t3, 0(t0)
  CHECK(t3, 12, 2)

  li t2, 0x55aa00ff
  amoswap.w t3, t2, (t0)
  CHECK(t3, 12, 3)
  li t2, 0x0ff00ff0
  amoxor.w t3, t2, (t0)
  CHECK(t3, 0x55aa00ff, 4)
  li t2, 0x00aaff00
  amoor.w t3, t2, (t0)
  CHECK(t3, 0x5a5a0f0f, 5)
  li t2, 0x0ff00ff0
  amoand.w t3, t2, (t0)
  CHECK(t3, 0x5afaff0f, 6)
  lw t3, 0(t0)
  CHECK(t3, 0x0af00f00, 11)

  li t1, 5
  sw t1, 0(t0)
  li t2, -2
  amomin.w t3, t2, (t0)
  CHECK(t3, 5, 7)
  lw t3, 0(t0)
  CHECK(t3, -2, 12)

  li t1, -2
  sw t1, 0(t0)
  li t2, 1
  amomax.w t3, t2, (t0)
  CHECK(t3, -2, 8)
  lw t3, 0(t0)
  CHECK(t3, 1, 13)

  li t1, -2
  sw t1, 0(t0)
  amominu.w t3, t2, (t0)
  CHECK(t3, -2, 9)
  lw t3, 0(t0)
  CHECK(t3, 1, 14)

  li t1, 1
  sw t1, 0(t0)
  li t2, -2
  amomaxu.w t3, t2, (t0)
  CHECK(t3, 1, 10)
  lw t3, 0(t0)
  CHECK(t3, -2, 15)

  # aq/rl only affect ordering; all three encodings must remain legal.
  li t1, 10
  sw t1, 0(t0)
  li t2, 1
  amoadd.w.aq t3, t2, (t0)
  CHECK(t3, 10, 16)
  amoadd.w.rl t3, t2, (t0)
  CHECK(t3, 11, 17)
  amoadd.w.aqrl t3, t2, (t0)
  CHECK(t3, 12, 18)
  lw t3, 0(t0)
  CHECK(t3, 13, 19)

  # Detailed AMO legality is decided in EX.  Rejected candidates must trap
  # without touching rd or memory, and execution must resume after each trap.
  li t1, 0x13579bdf
  sw t1, 0(t0)

  li t3, 0x11111111
  .word 0x1012ae2f              # lr.w t3,(t0) with rs2=x1
  CHECK(t3, 0x11111111, 20)
  lw t2, 0(t0)
  CHECK(t2, 0x13579bdf, 21)

  li t3, 0x22222222
  .word 0x3072ae2f              # reserved funct5=00110
  CHECK(t3, 0x22222222, 22)
  lw t2, 0(t0)
  CHECK(t2, 0x13579bdf, 23)

  li t3, 0x33333333
  .word 0x0072be2f              # RV64A .d / unsupported funct3=011
  CHECK(t3, 0x33333333, 24)
  lw t2, 0(t0)
  CHECK(t2, 0x13579bdf, 25)

  CHECK(s0, 3, 26)

  li a0, 1
  la a2, tohost
  sw a0, 0(a2)
1: j 1b

fail_1: li a0, 2; j fail
fail_2: li a0, 3; j fail
fail_3: li a0, 4; j fail
fail_4: li a0, 5; j fail
fail_5: li a0, 6; j fail
fail_6: li a0, 7; j fail
fail_7: li a0, 8; j fail
fail_8: li a0, 9; j fail
fail_9: li a0, 10; j fail
fail_10: li a0, 11; j fail
fail_11: li a0, 12; j fail
fail_12: li a0, 13; j fail
fail_13: li a0, 14; j fail
fail_14: li a0, 15; j fail
fail_15: li a0, 16; j fail
fail_16: li a0, 17; j fail
fail_17: li a0, 18; j fail
fail_18: li a0, 19; j fail
fail_19: li a0, 20; j fail
fail_20: li a0, 21; j fail
fail_21: li a0, 22; j fail
fail_22: li a0, 23; j fail
fail_23: li a0, 24; j fail
fail_24: li a0, 25; j fail
fail_25: li a0, 26; j fail
fail_26: li a0, 27
fail:
  la a2, tohost
  sw a0, 0(a2)
1: j 1b

trap_handler:
  csrr t4, mcause
  li t5, 2
  bne t4, t5, fail_25
  addi s0, s0, 1
  csrr t4, mepc
  addi t4, t4, 4
  csrw mepc, t4
  mret

RVTEST_DATA_BEGIN
atomic_word: .word 0
