#!/usr/bin/env python3
"""Convert an ELF binary to $readmemh hex for the LM testbench.

Uses objcopy -O binary to extract a flat binary image, then writes
32-bit words in little-endian order, one per line, as 8-digit hex values.
This produces a plain hex file (no @address markers) compatible with the
testbench $readmemh call, matching the existing dhrystone.hex format.

The lowest PT_LOAD virtual address in the ELF maps to mem[0]
(= 0x80000000 in the LM testbench address space).

The objcopy binary can be overridden via the OBJCOPY env var or, for
consistency with build_riscv_tests.sh, via RISCV_PREFIX (e.g.
RISCV_PREFIX=riscv64-unknown-elf-).
"""

import argparse
import os
import struct
import subprocess
import sys
import tempfile


def elf_to_hex(elf_path: str, out, objcopy: str) -> None:
    with tempfile.NamedTemporaryFile(suffix=".bin", delete=False) as tmp:
        tmp_path = tmp.name

    try:
        subprocess.run(
            [objcopy, "-O", "binary", elf_path, tmp_path],
            check=True,
        )

        # Stream the binary 4 bytes at a time so very large binaries never
        # require the whole file in memory at once.
        with open(tmp_path, "rb") as f:
            while True:
                chunk = f.read(4)
                if not chunk:
                    break
                # Zero-pad the final chunk if the binary size is not a
                # multiple of 4.  This is safe because the testbench memory
                # array is initialized to zero and any padding lies beyond
                # the program's intended footprint.
                if len(chunk) < 4:
                    chunk = chunk + b"\x00" * (4 - len(chunk))
                # struct.unpack('<I') reads 4 bytes as a little-endian
                # uint32, yielding the correct word value for RISC-V
                # (little-endian) targets.
                word = struct.unpack("<I", chunk)[0]
                out.write(f"{word:08x}\n")

    finally:
        os.unlink(tmp_path)


def main() -> None:
    # Allow overriding the objcopy binary via env vars, consistent with
    # build_riscv_tests.sh which honours RISCV_PREFIX.
    default_objcopy = os.environ.get(
        "OBJCOPY",
        os.environ.get("RISCV_PREFIX", "riscv64-unknown-elf-") + "objcopy",
    )

    parser = argparse.ArgumentParser(
        description="Convert ELF to $readmemh hex for LM testbench"
    )
    parser.add_argument("elf", help="Input ELF file")
    parser.add_argument("-o", "--output", help="Output .hex file (default: stdout)")
    parser.add_argument(
        "--objcopy",
        default=default_objcopy,
        help=(
            "objcopy binary to use (default: $OBJCOPY, or ${RISCV_PREFIX}objcopy, "
            "or riscv64-unknown-elf-objcopy)"
        ),
    )
    args = parser.parse_args()

    if args.output:
        with open(args.output, "w") as f:
            elf_to_hex(args.elf, f, args.objcopy)
    else:
        elf_to_hex(args.elf, sys.stdout, args.objcopy)


if __name__ == "__main__":
    main()
