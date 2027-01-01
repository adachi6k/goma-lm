"""Build real GNU ELF files, then exercise the LM requirements checker."""
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from pathlib import Path

import lm_isa as lm

ROOT = Path(__file__).resolve().parents[1]
BASE = {"rv32i@2.1", "zmmul@1.0"}
EXTRA = {"zicond@1.0", "zilx@0.9:lxsb", "zilx@0.9:lxsw",
         "p@0.61:padd.h", "p@0.61:pmulh.h", "p@0.61:psrli.h",
         "p@0.61:sati", "p@0.61:pack"}
EXPECTED = BASE | {"zba@1.0"} | EXTRA
DSP = lm.CPUS["small-dsp"]


def build(work, name, arch, note, body="j _start"):
    src = work / "start.S"
    src.write_text(f".text\n.globl _start\n_start:\n  {body}\n")
    elf = work / (name + ".elf")
    raw = elf.with_suffix(".bin")
    sources = [src]
    if note:
        sources.append(ROOT / "examples/lm_isa_note.S")
    subprocess.run([GCC, "-march=" + arch, "-mabi=ilp32", "-nostdlib",
                    "-Wl,--build-id=none,-Ttext=0x80000000,-e,_start",
                    *sources, "-o", elf], check=True)
    subprocess.run([OBJCOPY, "-O", "binary", elf, raw], check=True)
    return elf.read_bytes(), raw.read_bytes()


class TestISA(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp)
            cls.small, _ = build(work, "small", "rv32i_zmmul", False)
            cls.base, cls.before = build(work, "base", "rv32i_zmmul_zba", False)
            cls.image, cls.after = build(work, "image", "rv32i_zmmul_zba", True)

    def test_csr_startup(self):
        with tempfile.TemporaryDirectory() as tmp:
            csr, _ = build(Path(tmp), "csr", "rv32i_zmmul_zicsr", False,
                           "csrr a0, misa")
        for cpu in lm.CPUS.values():
            self.assertEqual(lm.check(csr, cpu), BASE | {"zicsr@2.0"})
        with self.assertRaisesRegex(ValueError, "unsupported"):
            lm.check(csr, BASE)

    def test_profiles(self):
        self.assertEqual(lm.check(self.small, lm.SMALL), BASE)
        self.assertEqual(lm.check(self.image, DSP, EXPECTED), EXPECTED)
        self.assertEqual(len(lm.ZILX), 8)
        self.assertEqual(len(lm.PACKED), 5)
        self.assertEqual(self.before, bytes.fromhex("6f000000"))
        self.assertEqual(self.after, self.before)
        self.assertEqual(zlib.crc32(self.before), zlib.crc32(self.after))
        with self.assertRaisesRegex(ValueError, "undeclared"):
            lm.check(self.base, DSP, EXPECTED)
        with self.assertRaisesRegex(ValueError, "unsupported"):
            lm.check(self.image, lm.SMALL)
        for token in EXPECTED:
            with self.subTest(token=token), self.assertRaisesRegex(ValueError, "unsupported"):
                lm.check(self.image, DSP - {token})

    def test_note(self):
        start = self.image.index(b"LM\0\0\x01\0\0\0") - 12
        note = self.image[start:start + 128]
        self.assertEqual(lm.decode_note(note), EXTRA)
        for size in range(len(note)):
            with self.subTest(size=size), self.assertRaises(ValueError):
                lm.decode_note(note[:size])
        for pos in (0, 4, 8, 12, 15, 16, 20, 126, 127):
            bad = bytearray(note)
            bad[pos] ^= 1
            with self.subTest(pos=pos), self.assertRaises(ValueError):
                lm.decode_note(bad)
        for old, new in [(b"p@0.61", b"p@0.62"), (b"zilx@0.9", b"zilx@0.1"),
                         (b"lxsb", b"lxsw"), (b"pack", b"xxxx")]:
            with self.subTest(new=new), self.assertRaises(ValueError):
                lm.check(self.image.replace(old, new), DSP)
        # A valid but weaker declaration must not pass a known application floor.
        weaker = self.image.replace(b"lxsw", b"lxsh")
        with self.assertRaisesRegex(ValueError, "undeclared"):
            lm.check(weaker, DSP, EXPECTED)

    def test_other_notes(self):
        foreign = struct.pack("<III4s4s", 4, 3, 1, b"GNU\0", b"abc\0")
        alias = struct.pack("<III4s", 3, 0, 1, b"LM\0\0")
        lm.check_other_notes(foreign + foreign)
        for records in (alias, foreign + alias):
            with self.assertRaisesRegex(ValueError, "LM note outside"):
                lm.check_other_notes(records)
        for fragment in (alias[:8], alias[:-4]):
            with self.assertRaisesRegex(ValueError, "truncated note"):
                lm.check_other_notes(foreign + fragment)
        renamed = self.image.replace(b".note.lm.isa", b".note.other1")
        with self.assertRaisesRegex(ValueError, "LM note outside"):
            lm.check(renamed, DSP)

    def test_sections(self):
        header = lm.EH.unpack_from(self.image)
        shoff, shnum = header[6], header[12]
        sections = list(lm.SH.iter_unpack(self.image[shoff:shoff + shnum * lm.SH.size]))
        index = next(i for i, s in enumerate(sections) if s[1] == 7)
        pos = shoff + index * lm.SH.size
        for field, value in ((1, 1), (2, 2), (3, 4), (8, 1)):
            bad = bytearray(self.image)
            fields = list(sections[index])
            fields[field] = value
            lm.SH.pack_into(bad, pos, *fields)
            with self.subTest(field=field), self.assertRaises(ValueError):
                lm.check(bad, DSP, EXPECTED)
        bad = bytearray(self.image)
        lm.SH.pack_into(bad, shoff, *sections[index])
        with self.assertRaisesRegex(ValueError, "invalid LM section"):
            lm.check(bad, DSP)
        bad = bytearray(self.image)
        lm.PH.pack_into(bad, header[5], 1, sections[index][4], 0, 0, 128, 128, 4, 4)
        with self.assertRaisesRegex(ValueError, "overlaps"):
            lm.check(bad, DSP)

    def test_arch(self):
        def attributes(suffix, stack=b"\x04\x10"):
            arch = b"rv32i2p1_zmmul1p0_" + suffix.encode("ascii") + b"\0"
            tags = stack + bytes([5]) + arch
            vendor = b"riscv\0\x01" + struct.pack("<I", 5 + len(tags)) + tags
            return b"A" + struct.pack("<I", 4 + len(vendor)) + vendor

        self.assertEqual(lm.decode_arch(attributes("zilx0p9")), BASE | lm.ZILX)
        with self.assertRaisesRegex(ValueError, "duplicate RISC-V attribute"):
            lm.decode_arch(attributes("zba1p0", b"\x04\x10\x04\x08"))
        for suffix in ("p0p61", "zilx0p1", "zba2p0"):
            with self.subTest(suffix=suffix), self.assertRaisesRegex(
                    ValueError, "^unsupported ISA attribute: " + suffix + "$"):
                lm.decode_arch(attributes(suffix))

    def test_invalid_elf(self):
        for data in (self.image[:51], self.image[:-1], self.image.replace(
                b".riscv.attributes", b".riscv.attributeX")):
            with self.assertRaises(ValueError):
                lm.check(data, DSP)


if __name__ == "__main__":
    GCC, OBJCOPY = sys.argv[1:3]
    unittest.main(argv=sys.argv[:1], verbosity=2)
