# LM Small

LM Small is a small-area core for single-cycle SRAM. The default `core` remains fixed at RV32I_Zmmul.
Choose [Small DSP](dsp.md) for optional Zba, Zicond, draft Zilx 0.9 and
five instructions from P draft 0.61, including PACK. The [dual-port interface](ports.md) works with either
preset. The shared-port instructions below describe the original `core`.

After configuring LM with CMake, run
`ctest --test-dir build --no-tests=error --output-on-failure -R '^lm-small$'`.
This uses the same RISC-V GCC and objcopy as the other ISA tests.
For standalone use, run `bash target/small/test.sh` with Verilator 5.
LM Small does not require riscv-dbg. Set `CROSS` if the prefix differs from
`riscv64-unknown-elf-`.

Use [rtl.f](rtl.f) from this directory. It selects the single-entry LSU
and all three Small tops. LM.sv includes the 2R1W register file in src/rf_2r1w.sv directly.

```sh
cd target/small
verilator --lint-only -DSYNTHESIS -I../../src --top-module core -f rtl.f
```

Tang Nano 9K also uses [lsu_area.sv](lsu_area.sv) in its own board list.
The LSU alone does not enable one-cycle writeback. The board keeps its
normal response handshake with `LOCAL_RAM_1CYCLE=0`.

## ISA

[direct.sv](direct.sv) fixes ENABLE_MEXT=0 and ENABLE_ZMMUL=1. Multiplication
is available, DIV/REM instructions trap, and misa.M reads as zero. The top
has no ISA parameters. LM and its AXI and OBI wrappers remain configurable.
In the LM development tree, `lm-small-isa` tests the other three M/Zmmul
combinations on the same memory interface, including simultaneous divider
and load completion with the standard 2R2W register file.

The standalone package also builds `simx_axi_zmmul` for the queued LSU
and full CSR set. Run `ctest --test-dir build -R zmmul` after building.
The LM development tree additionally tests the OBI wrapper with Zmmul.

## Shared configuration

[CPU settings](../../src/lm_small_cpu.svh) are shared by both memory
interfaces. [Single-port arbitration](../../src/lm_small_shared_port.svh)
gives data priority. The memory timing parameter `LOCAL_RAM_1CYCLE` is unchanged.

### Migrating from v0.1.1

Users of `core` can update [rtl.f](rtl.f) and the sources together.
For custom wrappers that included `lm_local_port.svh`, replace the include
with the following block inside the module. Keep the existing ENABLE_MEXT
and ENABLE_ZMMUL values. See [direct.sv](direct.sv) for the fixed preset.

```systemverilog
localparam bit ENABLE_ZBA = 0, ENABLE_ZBB = 0, ENABLE_ZBS = 0, ENABLE_ZICOND = 0;
localparam bit ENABLE_PEXT_SMALL_DSP = 0, ENABLE_ZILX = 0;
`include "lm_small_shared_port.svh"
```

旧ヘッダーを直接使う場合は上記の設定と新しいファイル名に移行してください。
`core` のポートと既定の命令セットに変更はありません。

## Local memory contract

The direct top sets LOCAL_RAM_1CYCLE=1, ENABLE_RAS=0 and MINIMAL_CSR=1.
LM defaults to queued memory, RAS enabled and the normal CSR set.
Use the area LSU with precise memory and A disabled for this target.
The queued LSU in `src/lsu.sv` rejects `LOCAL_RAM_1CYCLE=1` at elaboration.
Its internal issue and forwarding paths can move a load response away from
the commit cycle even with a one-cycle external memory.

The core requires a grant on every shared port request and exactly one
response on the following clock, including stores. Do not connect a
variable-latency bus, errors, interrupts, debug or virtual memory.
The data port wins arbitration. This makes one fetch metadata slot
sufficient and lets loads write in their CM slot. With the divider absent,
the two write sources share a physical port. Verify RAM-to-register timing per target.

Only machine synchronous traps and the CSR subset in LM.sv are supported.
This is a restricted embedded target, not a full privileged platform.
compact.S covers load dependencies, traps, unsupported CSRs and redirects.
It checks all four byte stores and both aligned halfword stores by reading
back the full word, including untouched bytes. The bench requires all four
byte enables on the result store.
zmmul.S checks misa, results of supported instructions, and traps with
preserved rd for DIV, DIVU, REM and REMU.
The bench checks load destination and single-port write exclusivity.
For 2R1W it also checks both raw read ports against the two write sources
before forwarding, so bypassed data cannot mask a missing register update.
The test script also checks rejection of the queued LSU.
The fixtures are adapted from SoundV under Apache-2.0.
