# See LICENSE for license details.

#*****************************************************************************
# st_ld_nonoverlap_correctness.S
#-----------------------------------------------------------------------------
#
# VF-045 / TC-117: Store → Load non-overlapping correctness on all backends.
#
# This is the non-cycle-count companion to rv32ui-p-st_ld_nonoverlap_throughput.
# It runs under the normal AXI-backed simx target as well as direct/OBI targets.
# It intentionally includes lhu/lbu external reads so the testbench dstrb
# assertions verify the unsigned sub-word byte-enable paths.
#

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
    .align 6;                       \
    .globl fromhost;                \
fromhost: .word 0;                  \
    .word 0;                        \
    .popsection;                    \
    .section .data;                 \
    .align 4;

#define RVTEST_PASS                 \
    fence;                          \
    li   a0, 1;                     \
    la   a2, tohost;                \
    sw   a0, 0(a2);                 \
1:  j    1b;

#define RVTEST_FAIL(reg)            \
    fence;                          \
    la   a2, tohost;                \
    sw   reg, 0(a2);                \
1:  j    1b;

RVTEST_CODE_BEGIN

  .align 2
  .option norvc

  la   t0, tdat_store
  la   t1, tdat_load
  li   t2, 0x12345678

  # Non-overlapping word pairs.
  sw   t2,  0(t0);  lw   a2,  0(t1)
  sw   t2,  4(t0);  lw   a3,  4(t1)
  sw   t2,  8(t0);  lw   a4,  8(t1)
  sw   t2, 12(t0);  lw   a5, 12(t1)
  li   s0, 0xdeadbeef
  bne  a2, s0, fail_data
  bne  a3, s0, fail_data
  bne  a4, s0, fail_data
  bne  a5, s0, fail_data

  # Non-overlapping halfword pairs.  lhu must drive a non-zero read dstrb.
  li   t2, 0x9abc
  sh   t2, 16(t0);  lhu  a2, 16(t1)
  sh   t2, 20(t0);  lhu  a3, 20(t1)
  li   s0, 0xbeef
  bne  a2, s0, fail_data
  bne  a3, s0, fail_data

  # Non-overlapping byte pairs.  lbu must drive a non-zero read dstrb.
  li   t2, 0xde
  sb   t2, 24(t0);  lbu  a2, 24(t1)
  sb   t2, 28(t0);  lbu  a3, 28(t1)
  li   s0, 0xef
  bne  a2, s0, fail_data
  bne  a3, s0, fail_data

  # Byte-lane precision within one aligned word.  A younger load may bypass
  # the uncommitted store only when their enabled byte lanes are disjoint.
  la   t3, tdat_lanes
  li   t2, 0xaa
  sb   t2, 0(t3);  lbu  a2, 1(t3)
  li   s0, 0x22
  bne  a2, s0, fail_data

  li   t2, 0x55aa
  sh   t2, 0(t3);  lhu  a3, 2(t3)
  li   s0, 0x4433
  bne  a3, s0, fail_data

  # An overlapping load must remain ordered after the store and observe the
  # newly stored value rather than bypassing to stale memory.
  li   t2, 0xbb
  sb   t2, 2(t3);  lbu  a4, 2(t3)
  li   s0, 0xbb
  bne  a4, s0, fail_data

  RVTEST_PASS

fail_data:
  li   s1, 3
  RVTEST_FAIL(s1)

  .align 6

RVTEST_DATA_BEGIN

  .align 4
tdat_load:  .word 0xdeadbeef, 0xdeadbeef, 0xdeadbeef, 0xdeadbeef
            .word 0xdeadbeef, 0xdeadbeef, 0xdeadbeef, 0xdeadbeef

  .align 4
tdat_store: .space 32

  .align 4
tdat_lanes: .word 0x44332211
