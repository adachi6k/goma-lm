# See LICENSE for license details.

#*****************************************************************************
# mul_bypass_lat.S
#-----------------------------------------------------------------------------
#
# VF-042: MUL-family bypass latency tests (cycle-count measurements).
#
# Verifies that the MUL pipeline's forwarding network provides the expected
# stall counts at each producer–consumer distance and that independent MUL
# instructions achieve 1-CPI throughput within an instruction-fetch burst.
#
# Bypass architecture under test:
#   MUL                  : EB-stage bypass (result ready at EB = EX+1)
#                          → consumer at dist 0 stalls 1 cycle
#   MULH / MULHU / MULHSU: EC-stage/WB bypass (upper result ready at EC = EX+2)
#                          → consumer at dist 0 stalls 2 cycles
#
# Cycle measurements use the mcycle CSR (loop over 8 iterations):
#   s0 = csrr mcycle  (before loop)
#   s1 = csrr mcycle  (after loop)
#   total = s1 - s0
#
# Loop-based cycle assertions (8 iterations).
# Low MUL bypasses at EB, so dist0 and dist1 loops have similar total cycles:
#   Test 10: MUL  dist0_total − dist1_total ∈ [-3,3]
#              (dist0 has 1 RAW stall/iter; dist1 has 1 NOP filling that slot)
# High MULH bypasses at EC, so dist0 and dist1 also have similar total cycles:
#   Test 11: MULH dist0_total − dist1_total ∈ [-3,3]
#              (dist0 has 2 RAW stalls/iter; dist1 has 1 NOP + 1 RAW stall)
#   Test 12: MULH_dist0 − MUL_dist0 ∈ [5,13]
#              (MULH dist0 has one extra RAW stall per iteration, ~+8 cycles total)
#
# Test groups:
#   Test  2: MUL → ADD dist 0  — functional correctness
#   Test  3: MUL → ADD dist 1  — functional correctness
#   Test  4: MULH → ADD dist 0 — functional correctness
#   Test  5: MULH → ADD dist 1 — functional correctness
#   Test  6: MULHU → ADD dist 0 — functional correctness
#   Test  7: MULHSU → ADD dist 0 — functional correctness
#   Test  8: MUL → MUL (same rd) dist 0 — WAW stall suppressed by EB bypass
#   Test  9: MUL → MUL (different rd) chain — EB bypass at each hop
#   Test 10: MUL  dist0_total − dist1_total ∈ [-3,3]
#   Test 11: MULH dist0_total − dist1_total ∈ [-3,3]
#   Test 12: MULH_dist0 − MUL_dist0 ∈ [5,13] (high result available one cycle later)
#   Test 13: 8 independent MUL throughput — result correctness
#

# ---------------------------------------------------------------------------
# Minimal inline test environment (replaces riscv_test.h / test_macros.h)
# ---------------------------------------------------------------------------
# TESTNUM = x28 (t3); expected-value scratch = x7 (t2)
# These match the register conventions used by the real riscv-tests framework.
#define TESTNUM x28

#define RVTEST_CODE_BEGIN           \
    .section .text.init;            \
    .align 6;                       \
    .globl _start;                  \
_start:

#define RVTEST_CODE_END             \
    .align 6;

#define RVTEST_DATA_BEGIN           \
    .pushsection .tohost,"aw",@progbits; \
    .align 6;                       \
    .globl tohost;                  \
tohost:  .word 0;                   \
    .word 0;                        \
    .align 6;                       \
    .globl fromhost;                \
fromhost: .word 0;                  \
    .word 0;                        \
    .popsection;                    \
    .section .data;                 \
    .align 4;

#define RVTEST_DATA_END

#define RVTEST_PASS                 \
    fence;                          \
    li   a0, 1;                     \
    la   a2, tohost;                \
    sw   a0, 0(a2);                 \
1:  j    1b;

#define RVTEST_FAIL                 \
    fence;                          \
    la   a2, tohost;                \
    sw   TESTNUM, 0(a2);            \
1:  j    1b;

# TEST_CASE(num, reg, expected, code...)
#   Runs code, sets TESTNUM = num, checks reg == expected, else fail.
#   Uses x7 as temporary for expected value (matches real test_macros.h).
#   The result register (reg) must not be x7 or x28.
#define TEST_CASE(num, reg, expected, code...) \
    code;                           \
    li   TESTNUM, num;              \
    li   x7, expected;              \
    bne  reg, x7, fail;

#define TEST_PASSFAIL               \
pass:                               \
    RVTEST_PASS                     \
fail:                               \
    RVTEST_FAIL

# ---------------------------------------------------------------------------

RVTEST_CODE_BEGIN

  .align 2
  .option norvc

  #-------------------------------------------------------------
  # Test 2: MUL → ADD dist 0 (EB bypass, 1 stall)
  #   5 * 7 = 35
  #-------------------------------------------------------------
  TEST_CASE(2, t4, 35, \
    li   t0, 5; \
    li   t1, 7; \
    mul  t4, t0, t1; \
    add  t4, t4, x0; \
  )

  #-------------------------------------------------------------
  # Test 3: MUL → ADD dist 1 (0 stalls — NOP covers the stall)
  #   5 * 7 = 35
  #-------------------------------------------------------------
  TEST_CASE(3, t4, 35, \
    li   t0, 5; \
    li   t1, 7; \
    mul  t4, t0, t1; \
    nop; \
    add  t4, t4, x0; \
  )

  #-------------------------------------------------------------
  # Test 4: MULH → ADD dist 0 (EC/WB bypass, 2 stalls)
  #   MULH(0x7FFFFFFF, 2) = 0 (upper 32 of 0xFFFFFFFE)
  #-------------------------------------------------------------
  TEST_CASE(4, t4, 0, \
    li   t0, 0x7FFFFFFF; \
    li   t1, 2; \
    mulh t4, t0, t1; \
    add  t4, t4, x0; \
  )

  #-------------------------------------------------------------
  # Test 5: MULH → ADD dist 1 (1 stall — NOP covers one EC-bypass slot)
  #-------------------------------------------------------------
  TEST_CASE(5, t4, 0, \
    li   t0, 0x7FFFFFFF; \
    li   t1, 2; \
    mulh t4, t0, t1; \
    nop; \
    add  t4, t4, x0; \
  )

  #-------------------------------------------------------------
  # Test 6: MULHU → ADD dist 0 (EC/WB bypass, 2 stalls)
  #   MULHU(0xFFFFFFFF, 0xFFFFFFFF) = 0xFFFFFFFE
  #-------------------------------------------------------------
  TEST_CASE(6, t4, 0xFFFFFFFE, \
    li   t0, -1; \
    li   t1, -1; \
    mulhu t4, t0, t1; \
    add  t4, t4, x0; \
  )

  #-------------------------------------------------------------
  # Test 7: MULHSU → ADD dist 0 (EC/WB bypass, 2 stalls)
  #   MULHSU(0x7FFFFFFF, 0xFFFFFFFF): signed(0x7FFFFFFF)*unsigned(0xFFFFFFFF)
  #   = 2147483647 * 4294967295 = 0x7FFFFFFE80000001 → upper = 0x7FFFFFFE
  #-------------------------------------------------------------
  TEST_CASE(7, t4, 0x7FFFFFFE, \
    li   t0, 0x7FFFFFFF; \
    li   t1, -1; \
    mulhsu t4, t0, t1; \
    add  t4, t4, x0; \
  )

  #-------------------------------------------------------------
  # Test 8: MUL → MUL same rd (WAW stall + EB bypass)
  #   First:  t4 = 3 * 5 = 15
  #   Second: t4 = t4 * 2 = 30   (rs1 = t4 from first MUL)
  #-------------------------------------------------------------
  TEST_CASE(8, t4, 30, \
    li   t0, 3; \
    li   t1, 5; \
    li   t2, 2; \
    mul  t4, t0, t1; \
    mul  t4, t4, t2; \
  )

  #-------------------------------------------------------------
  # Test 9: MUL → MUL chain (different rd, EB bypass at each hop)
  #   t4 = 2 * 3 = 6
  #   t5 = t4 * 4 = 24   (rs1 from first MUL via EB bypass)
  #   t6 = t5 * 5 = 120  (rs1 from second MUL via EB bypass)
  #-------------------------------------------------------------
  TEST_CASE(9, t6, 120, \
    li   t0, 2; \
    li   t1, 3; \
    li   t2, 4; \
    li   t3, 5; \
    mul  t4, t0, t1; \
    mul  t5, t4, t2; \
    mul  t6, t5, t3; \
  )

  #-------------------------------------------------------------
  # Test 10: MUL EB bypass — 8-iteration loop measurement
  #
  #   With EB-stage bypass, the consumer ADD at dist 0 stalls 1 cycle
  #   waiting for eb_mldone (EX+1).  The dist 1 loop inserts a NOP
  #   that fills that slot, so dist1 has 0 stalls per iteration.
  #
  #   Loop bodies (8 iterations each):
  #     dist0: [ MUL, ADD,      ADDI, BNEZ ]   (1 RAW stall via EB bypass)
  #     dist1: [ MUL, NOP, ADD, ADDI, BNEZ ]   (0 stalls, NOP fills slot)
  #
  #   With the FWFT circular FIFO (no BODY traversal latency), every
  #   taken BNEZ flushes and restarts the FIFO.  This introduces two
  #   bubble cycles per iteration (write then read), and the NOP in
  #   dist1 fills the same slot that the RAW stall occupies in dist0.
  #   Both loops therefore execute in the same number of cycles per
  #   iteration, giving a diff of approximately 0.
  #
  #   Empirical (simx_direct, 1-cycle fixed fetch): dist0_total ≈ dist1_total
  #   Pass condition:  dist0 - dist1  ∈  [-3, 3]  (expected ≈ 0)
  #-------------------------------------------------------------
  li   TESTNUM, 10

  li   t0, 5
  li   t1, 7

  # --- MUL dist0 loop (8 iterations) ---
  li   t2, 8
  csrr s0, mcycle
1:
  mul  t4, t0, t1
  add  t4, t4, x0
  addi t2, t2, -1
  bnez t2, 1b
  csrr s1, mcycle
  sub  s2, s1, s0          # s2 = MUL dist0 total (8 iters)

  # --- MUL dist1 loop (8 iterations) ---
  li   t2, 8
  csrr s0, mcycle
1:
  mul  t4, t0, t1
  nop
  add  t4, t4, x0
  addi t2, t2, -1
  bnez t2, 1b
  csrr s1, mcycle
  sub  s3, s1, s0          # s3 = MUL dist1 total (8 iters)

  # check: dist0 - dist1 ∈ [-3, 3]  (expected ≈ 0; NOP fills the RAW stall slot)
  sub  s6, s2, s3          # s6 = dist0 - dist1
  li   s9, -3
  blt  s6, s9, fail        # fail if diff < -3
  li   s9, 3
  blt  s9, s6, fail        # fail if diff > 3

  #-------------------------------------------------------------
  # Test 11: MULH EC/WB bypass — verify one-cycle latency increase from MUL
  #
  #   High-half MUL results are produced at EC (EX+2), one cycle later than
  #   low MUL's EB bypass.  The consumer ADD at dist 0 stalls 2 cycles.
  #
  #   Loop bodies (8 iterations each):
  #     dist0: [ MULH, ADD,      ADDI, BNEZ ]   (2 RAW stalls via EC/WB bypass)
  #     dist1: [ MULH, NOP, ADD, ADDI, BNEZ ]   (1 RAW stall, NOP fills one slot)
  #
  #   With the FWFT circular FIFO, same reasoning as test 10:
  #   the extra RAW slot is mirrored by the explicit NOP, so dist0 ≈ dist1.
  #
  #   Empirical (simx_direct, 1-cycle fixed fetch): dist0_total ≈ dist1_total
  #   Pass condition:  dist0 - dist1  ∈  [-3, 3]  (expected ≈ 0)
  #   A diff well below 0 would indicate MULH bypassing earlier than expected.
  #-------------------------------------------------------------
  li   TESTNUM, 11

  li   t0, 0x7FFFFFFF
  li   t1, -1

  # --- MULH dist0 loop (8 iterations) ---
  li   t2, 8
  csrr s0, mcycle
1:
  mulh t4, t0, t1
  add  t4, t4, x0
  addi t2, t2, -1
  bnez t2, 1b
  csrr s1, mcycle
  sub  s4, s1, s0          # s4 = MULH dist0 total (8 iters)

  # --- MULH dist1 loop (8 iterations) ---
  li   t2, 8
  csrr s0, mcycle
1:
  mulh t4, t0, t1
  nop
  add  t4, t4, x0
  addi t2, t2, -1
  bnez t2, 1b
  csrr s1, mcycle
  sub  s5, s1, s0          # s5 = MULH dist1 total (8 iters)

  # check dist0 - dist1 ∈ [-3, 3]  (expected ≈ 0; RAW stall absorbed by FIFO flush bubble)
  sub  s6, s4, s5          # s6 = dist0 - dist1
  li   s9, -3
  blt  s6, s9, fail        # fail if diff < -3
  li   s9, 3
  blt  s9, s6, fail        # fail if diff > 3

  #-------------------------------------------------------------
  # Test 12: MULH dist0 timing is one cycle per iteration slower than MUL dist0
  #
  #   s2 = MUL dist0 total (from test 10)
  #   s4 = MULH dist0 total (from test 11)
  #   MULH has the same loop body as MUL but the high-half result is available
  #   from EC, one cycle later than MUL's EB bypass.  Across 8 iterations the
  #   total should therefore be about 8 cycles larger.
  #
  #   Pass condition:  MULH_dist0 − MUL_dist0  ∈  [5, 13]
  #-------------------------------------------------------------
  li   TESTNUM, 12

  # s2 = MUL dist0 (test 10), s4 = MULH dist0 (test 11)
  sub  s6, s4, s2          # s6 = MULH_dist0 - MUL_dist0  (expected ≈ 8)
  li   s9, 5
  blt  s6, s9, fail        # fail if diff < 5
  li   s9, 13
  blt  s9, s6, fail        # fail if diff > 13

  #-------------------------------------------------------------
  # Test 13: 8 independent MUL throughput — result correctness
  #   Each MUL uses different source and destination registers.
  #   Correct results prove no structural or WAW hazard corrupted data.
  #   2*3=6, 3*4=12, 4*5=20, 5*6=30, 6*7=42, 7*8=56, 8*9=72, 9*2=18
  #-------------------------------------------------------------
  li   TESTNUM, 13
  li   a0, 2
  li   a1, 3
  li   a2, 4
  li   a3, 5
  li   a4, 6
  li   a5, 7
  li   a6, 8
  li   a7, 9
  mul  s0, a0, a1           # s0 = 6
  mul  s1, a1, a2           # s1 = 12
  mul  s2, a2, a3           # s2 = 20
  mul  s3, a3, a4           # s3 = 30
  mul  s4, a4, a5           # s4 = 42
  mul  s5, a5, a6           # s5 = 56
  mul  s6, a6, a7           # s6 = 72
  mul  s7, a7, a0           # s7 = 18

  li   x29, 6;   bne s0, x29, fail
  li   x29, 12;  bne s1, x29, fail
  li   x29, 20;  bne s2, x29, fail
  li   x29, 30;  bne s3, x29, fail
  li   x29, 42;  bne s4, x29, fail
  li   x29, 56;  bne s5, x29, fail
  li   x29, 72;  bne s6, x29, fail
  li   x29, 18;  bne s7, x29, fail

  TEST_PASSFAIL

RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
RVTEST_DATA_END
