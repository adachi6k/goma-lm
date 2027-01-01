# LM ELF instruction requirements

The LM ISA note is an optional project convention for RV32 firmware.
It supplements the [RISC-V ELF attributes](https://riscv-non-isa.github.io/riscv-elf-psabi-doc/)
when the assembler cannot describe all required instructions. For example,
`.insn` can encode a draft instruction without adding its extension to
`Tag_RISCV_arch`. Keep using the standard attributes wherever possible.

### Producer

1. Build with the actual base ISA and supported compiler extensions.
2. Identify all additional instructions that execution can require, including
   startup code and libraries. Link **one** [assembly note](examples/lm_isa_note.S)
   into the final executable. Edit the list to match the application. Omit the
   section if the attributes suffice. The example uses only two indexed
   loads even though [Small DSP](target/small/dsp.md) implements eight.
3. Preserve the section table, attributes and note in the distributed ELF.
   A linker script using garbage collection can use
   `.note.lm.isa 0 : { KEEP(*(.note.lm.isa)) } :NONE` with explicit PHDRS.
   Keep the note outside every loadable segment. Raw RAM transfers exclude it.

### Version 1

All integers are unsigned little-endian 32-bit values. The section is
`.note.lm.isa`, type SHT_NOTE, flags and address zero, aligned to four
bytes. It holds a single ELF note.

| Offset | Value |
| ---: | --- |
| 0 | namesz = 3 |
| 4 | descsz = 4 plus all token bytes including their terminators |
| 8 | type = 1 in the LM owner namespace |
| 12 | ASCII LM, NUL, one zero padding byte |
| 16 | descriptor version = 1 |
| 20 | one or more distinct NUL-terminated lowercase ASCII tokens |

Zero-pad to the next four-byte boundary. Exclude final padding from descsz.
Reserve owner LM for this section. Other ELF32 note sections may contain
multiple foreign records. Reject truncated records or an LM owner anywhere
in those sections, including after a foreign record.
Order does not matter. Reject malformed lengths, empty or duplicate tokens,
unknown required features, mismatched versions and ambiguous declarations.

| Supplement | Allowed values |
| --- | --- |
| Whole extension | `zicond@1.0` |
| Zilx draft | `zilx@0.9:` followed by one of `lxh lxw lxhu lxsb lxsh lxsw lxsbu lxshu` |
| P draft | `p@0.61:` followed by one of `padd.h pmulh.h psrli.h sati pack` |

Use one token per instruction. The five P operations do not imply full P.
PACK uses the shared encoding documented in the Small DSP guide. The P
version identifies the instruction semantics including the saturation flag.

### Consumer

Compute the union of standard and supplementary requirements. Identical
requirements across the two sources count once. No note can relax a
standard requirement. When a toolchain supports an entire extension,
use its versioned attribute and remove equivalent supplemental tokens.
The reference checker expands `zilx0p9` into the eight RV32 operations.
It rejects full P and unfamiliar versions. Do not assume draft compatibility.

Supply the target capabilities independently from the board configuration.
Require every declared feature to be present. Also pass the application's
known minimum requirements to catch removed or weakened declarations.
Without this external information an omitted note is indistinguishable
from an ordinary attributes-only program. The checker cannot infer the
intended ISA from instruction bytes.

### Try it

Run from the distribution root with Python 3 and GNU RISC-V tools.

```sh
printf '.text\n.globl _start\n_start: j _start\n' > loop.S
riscv64-unknown-elf-gcc -march=rv32i_zmmul_zba -mabi=ilp32 -nostdlib \
  -Wl,--build-id=none,-Ttext=0x80000000,-e,_start \
  loop.S examples/lm_isa_note.S -o example.elf
riscv64-unknown-elf-readelf -A -n example.elf
python3 scripts/lm_isa.py example.elf --cpu small-dsp \
  --require zilx@0.9:lxsw --require p@0.61:pack
python3 -B scripts/test_lm_isa.py riscv64-unknown-elf-gcc riscv64-unknown-elf-objcopy
```

This fixture declares extra requirements for demonstration. The loop
itself exercises no DSP instructions. Expect `rv32i2p1_zmmul1p0_zba1p0`,
owner LM and descriptor size 0x6f. GNU readelf may label type 1 NT_VERSION.
Changing the target to `--cpu small` must fail. Repeat `--require` for
each trusted minimum token, or call `check(elf_bytes, available, minimum)`
in [the Python module](scripts/lm_isa.py). Both presets accept
`rv32i@2.1`, `zmmul@1.0` and `zicsr@2.0`. Small DSP also accepts `zba@1.0`.
Zicsr describes the CSR instructions. Check the implemented CSR addresses
separately. Both presets use the minimal CSR set, and only Small DSP
includes xsat and xcsr.

The checker targets the GNU static little-endian ELF32 ILP32 layout used
by Small and Small DSP, with a single RISC-V file-attribute block. It checks
declared instruction compatibility only. The application loader remains
responsible for image authenticity, entry, RAM bounds, bank layout, ABI
generation, transport length and checksum.
