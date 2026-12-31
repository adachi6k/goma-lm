# LM Small DSP

**Small DSP** is an optional configuration of LM Small. Its standard ISA is
RV32I with Zmmul, Zba and Zicond. It also
selects all eight RV32 loads from Zilx draft 0.9 and five instructions
from P draft 0.61, including PACK.
This configuration does not claim full P support. The name describes a CPU configuration,
not an ISA extension or the number of FPGA DSP blocks.

Small DSP は LM Small の選択構成です。RV32I と Zmmul・Zba・Zicond に、
Zilx 草案 0.9 の RV32 添字付きロード全8種と、P 草案 0.61 から PACK を含む5命令を追加します。
Zilx と P は批准前の仕様で、変更される可能性があります。試作時の命令語を含むプログラムは
下記の符号化で再ビルドしてください。既定の Small は従来どおりです。

## Select a top

Use [rtl.f](rtl.f) from this directory. All tops retain 32 integer registers,
a 2R1W register file and fixed one-cycle SRAM.

| Top | SRAM | Default ISA |
| --- | --- | --- |
| `core` | Shared | Fixed RV32I_Zmmul |
| `core_dsp` | Shared | Small DSP |
| `core_dual` | [Separate instruction/data](ports.md) | RV32I_Zmmul, or Small DSP with `DSP=1` |

On the two configurable tops, override any of `ENABLE_ZBA`,
`ENABLE_ZBB`, `ENABLE_ZBS`, `ENABLE_ZICOND`, `ENABLE_PEXT_SMALL_DSP`, `ENABLE_ZILX` independently.
For instance, `core_dsp #(.ENABLE_PEXT_SMALL_DSP(0), .ENABLE_ZILX(0))`
selects standard instructions only. Use the same memory and trap constraints
as [Small](README.md). Verify timing for the actual FPGA and RAM.

```sh
cd target/small
verilator --lint-only -DSYNTHESIS -I../../src --top-module core_dsp -f rtl.f
verilator --lint-only -DSYNTHESIS -I../../src --top-module core_dual "-GDSP=1'b1" -f rtl.f
```

Zba enables SH1ADD, SH2ADD and SH3ADD. Zicond enables CZERO.EQZ and
CZERO.NEZ. Both presets leave Zbb and Zbs off. Enable either independently,
for example `core_dual #(.DSP(1), .ENABLE_ZBB(1))` adds Zbb to Small DSP.
All subsets use the same bitmanip unit. A disabled subset traps even if
another subset shares the instruction's funct7. The misa.B bit is set only
when Zba, Zbb and Zbs are all enabled. Division stays off and misa.M stays
clear. Select the target explicitly when building firmware because multiple
subsets have the same misa value.

## Indexed loads (draft Zilx 0.9, RV32)

[Specification snapshot](https://github.com/riscv/riscv-zilx/blob/4f69b86bf3b2cf6af52261cbd9370e971d0cdb3b/src/unpriv/zilx.adoc)
and [encoding definitions](https://github.com/riscv/riscv-opcodes/blob/a97ddb2afb310d34f681ef0e41845a4130b5decb/extensions/unratified/rv_zilx).
These encodings are subject to change. Order operands as `rd, (rs2), rs1`
in draft notation. **rs2 is the base, rs1 is the index.** Arithmetic wraps
at 32 bits and neither source is updated. Ordinary load alignment, access
checks and exceptions apply even for rd=x0.

| Mode | funct7 | Byte | Halfword | Word | Unsigned byte | Unsigned halfword |
| --- | --- | --- | --- | --- | --- | --- |
| Unscaled | 0x48 | reserved | LXH | LXW | reserved | LXHU |
| Scaled | 0x68 | LXSB | LXSH | LXSW | LXSBU | LXSHU |
| funct3 | | 0 | 1 | 2 | 4 | 5 |

The 7-bit opcode is 0x2f (AMO space). Both aq and rl must be zero.
Unscaled loads add the byte offset directly. Scaled loads multiply the
index by 1, 2 or 4 according to the access width. RV64-only forms,
reserved combinations and disabled Zilx instructions trap as illegal.
The decode is independent of A. No atomic lock or reservation is required.
Reassemble code written for the previous custom-0 prototype with the
new opcode, function fields and register order.

## Five selected instructions from P draft 0.61

`ENABLE_PEXT_SMALL_DSP` selects PADD.H, PMULH.H, PSRLI.H, SATI and PACK from
[P draft 0.61](https://github.com/riscv/riscv-p-spec/blob/c05879ad6580863837b03aebec954ca0f4efde36/P-ext-proposal.adoc).
This switch controls only these instructions and xsat/xcsr. It leaves Zba,
Zicond, Zilx and the memory interface unchanged. It requires Zmmul or M. The full draft also depends on Zbb,
which Small DSP leaves disabled by default. LM keeps misa.P clear.
On RV32, PPAIRE.H is an alias for PACK. Reassemble programs that used the old custom-1 encodings.

| Operation | Opcode | funct3 | funct7 or imm12 | Result on RV32 |
| --- | --- | --- | --- | --- |
| PADD.H | 0x3b | 0 | 0x40 | Add each pair of 16-bit lanes modulo 65536 |
| PMULH.H | 0x3b | 7 | 0x40 | Upper 16 bits of each signed 16×16 product |
| PSRLI.H | 0x1b | 4 | 0x810 + n | Logical right shift per lane by n (0–15) |
| SATI | 0x1b | 4 | 0xe20 + n | Clamp signed rs1 to [−2ⁿ, 2ⁿ−1] for n=0–31 |
| PACK | 0x33 | 4 | 0x04 | Low 16 bits of rs2 above low 16 bits of rs1 |

All five use the low-product completion path and forwarding. PMULH.H
shares the diagonal products of Zmmul. PACK with rs2=x0 is also Zbb
ZEXT.H and remains available with Zbb alone.

SATI encodes width minus one. A clamp sets bit 0 of `xsat` (0x019) at
commit, even for rd=x0. `xcsr` (0x01f) aliases the same writable bit.
It resets to zero and stays set until explicitly cleared. All other bits
read as zero. Both addresses trap if the subset is absent. A following
access to either CSR waits for outstanding SATI updates. Consecutive
SATI instructions need no flag interlock. Software can ignore the flag
when only the clamped result matters. Save and restore xcsr on context
switches if the state must be preserved.

### Software and verification

Use a compiler that supports the enabled standard extensions, or target
`-march=rv32i_zmmul -mabi=ilp32` and use GNU assembler `.insn` for extra
operations. Use the draft encodings below if the assembler lacks Zilx support.

```asm
.insn r 0x3b, 7, 0x40, a0, a1, a2   # two signed high products
.insn i 0x1b, 4, a0, a0, -465      # signed clamp to 16 bits
.insn r 0x2f, 2, 0x68, a0, a2, a1 # lxsw a0, (a1), a2
```

Run `bash target/small/test_dsp.sh` from the repository root or run
`ctest --test-dir build -R '^lm-small-dsp$' --output-on-failure`.
This compares scalar and packed multiplication, tests each feature alone,
all eight Zba/Zbb/Zbs combinations, the DSP preset and the fixed baseline,
then compares both dual-port histories.
The DSP bench accepts `+trace` with `+hex=...` to print the
commit-stage PC and original instruction word. Generic disassemblers
may display draft words as unknown. Trace the raw word using the table above.
