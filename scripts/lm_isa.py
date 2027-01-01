"""Reference ISA preflight for static little-endian LM RV32 executables."""
import argparse
from pathlib import Path
import struct

SMALL = {"rv32i@2.1", "zmmul@1.0", "zicsr@2.0"}
ZILX = {"zilx@0.9:" + op for op in
        ("lxh", "lxw", "lxhu", "lxsb", "lxsh", "lxsw", "lxsbu", "lxshu")}
PACKED = {"p@0.61:" + op for op in
          ("padd.h", "pmulh.h", "psrli.h", "sati", "pack")}
SUPPLEMENTS = ZILX | PACKED | {"zicond@1.0"}
CPUS = {"small": SMALL,
        "small-dsp": SMALL | {"zba@1.0"} | SUPPLEMENTS}
ARCH = {"rv32i2p1": {"rv32i@2.1"}, "zmmul1p0": {"zmmul@1.0"},
        "zba1p0": {"zba@1.0"}, "zicond1p0": {"zicond@1.0"},
        "zicsr2p0": {"zicsr@2.0"}, "zilx0p9": ZILX}
EH = struct.Struct("<16sHHIIIIIHHHHHH")
PH = struct.Struct("<8I")
SH = struct.Struct("<10I")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_other_notes(data):
    """Walk every ELF32 note, including records after a foreign owner."""
    pos = 0
    while pos < len(data):
        require(len(data) - pos >= 12, "truncated note header")
        namesz, descsz, _ = struct.unpack_from("<III", data, pos)
        start = pos + 12
        pos = start + ((namesz + 3) & ~3) + ((descsz + 3) & ~3)
        require(pos <= len(data), "truncated note record")
        owner = data[start:start + namesz].partition(b"\x00")[0]
        require(owner != b"LM", "LM note outside .note.lm.isa")


def decode_note(data):
    require(len(data) >= 24, "short LM note")
    namesz, size, kind, owner, version = struct.unpack_from("<III4sI", data)
    require((namesz, kind, owner, version) == (3, 1, b"LM\0\0", 1),
            "unsupported LM note")
    end = 16 + size
    require(size > 5 and len(data) == (end + 3) & ~3 and
            not any(data[end:]) and data[end - 1] == 0, "bad LM note length")
    entries = data[20:end - 1].decode("ascii").split("\0")
    tokens = set(entries)
    require(len(tokens) == len(entries) and tokens <= SUPPLEMENTS,
            "duplicate or unsupported LM requirement")
    return tokens


def uleb(data, pos):
    value = 0
    for shift in range(0, 32, 7):
        require(pos < len(data), "short attribute")
        byte = data[pos]
        pos += 1
        value |= (byte & 127) << shift
        if byte < 128:
            require(value <= 0xffffffff, "attribute overflow")
            return value, pos
    raise ValueError("attribute overflow")


def decode_arch(data):
    # One GNU riscv vendor block containing one Tag_File subsection.
    require(len(data) >= 16 and data[:1] == b"A" and
            struct.unpack_from("<I6sBI", data, 1) ==
            (len(data) - 1, b"riscv\0", 1, len(data) - 11),
            "unsupported attribute layout")
    pos = 16
    arch = None
    seen = set()
    while pos < len(data):
        tag, pos = uleb(data, pos)
        require(tag not in seen, "duplicate RISC-V attribute")
        seen.add(tag)
        if tag == 5:
            end = data.index(0, pos)
            arch = data[pos:end].decode("ascii").split("_")
            pos = end + 1
        else:
            require(tag in (4, 6, 8, 10, 12, 14, 16), "unsupported attribute")
            _, pos = uleb(data, pos)
    require(arch and arch[0] == "rv32i2p1" and len(arch) == len(set(arch)),
            "missing or invalid RV32 architecture")
    result = set()
    for ext in arch:
        require(ext in ARCH, "unsupported ISA attribute: " + ext)
        result.update(ARCH[ext])
    return result


def requirements(elf):
    """Return the union of file attributes and optional LM requirements."""
    require(len(elf) >= EH.size, "short ELF header")
    (ident, kind, machine, version, _, phoff, shoff, flags, ehsize,
     phsize, phnum, shsize, shnum, names) = EH.unpack_from(elf)
    require(ident[:7] == b"\x7fELF\x01\x01\x01" and
            (kind, machine, version, flags) == (2, 243, 1, 0),
            "expected RV32 ILP32 executable")
    require((ehsize, phsize, shsize) == (EH.size, PH.size, SH.size) and
            0 < names < shnum and phnum and ehsize <= phoff and ehsize <= shoff,
            "invalid ELF tables")

    def region(off, size):
        require(off + size <= len(elf), "truncated ELF")
        return elf[off:off + size]

    loads = []
    for typ, off, _, _, size, mem, _, _ in PH.iter_unpack(region(phoff, phsize * phnum)):
        if typ == 1:
            require(size <= mem and off + size <= len(elf), "bad PT_LOAD")
            if size:
                loads.append((off, off + size))
    require(loads, "missing PT_LOAD")
    sections = list(SH.iter_unpack(region(shoff, shsize * shnum)))
    strings = sections[names]
    require(strings[1] == 3, "missing string table")
    table = region(strings[4], strings[5])
    standard = extra = None
    for name, typ, flags, addr, off, size, _, _, align, _ in sections:
        label = table[name:table.index(0, name)]
        if label == b".riscv.attributes" or typ == 0x70000003:
            require(standard is None and typ == 0x70000003 and
                    label == b".riscv.attributes", "invalid attributes")
            standard = decode_arch(region(off, size))
        if label == b".note.lm.isa":
            require(extra is None and (typ, flags, addr, align) == (7, 0, 0, 4)
                    and off % 4 == 0, "invalid LM section")
            require(all(off >= end or off + size <= start for start, end in loads),
                    "LM note overlaps PT_LOAD")
            extra = decode_note(region(off, size))
        elif typ == 7:
            check_other_notes(region(off, size))
    require(standard is not None, "missing RISC-V attributes")
    return standard | (extra or set())


def check(elf, available, minimum=()):
    """The caller supplies both target features and a trusted application floor."""
    declared = requirements(elf)
    for label, missing in (("undeclared", set(minimum) - declared),
                           ("unsupported", declared - set(available))):
        require(not missing, label + ": " + ", ".join(sorted(missing)))
    return declared


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("elf", type=Path)
    parser.add_argument("--cpu", choices=CPUS, required=True)
    parser.add_argument("--require", dest="minimum", action="append", default=[])
    args = parser.parse_args()
    try:
        print(*sorted(check(args.elf.read_bytes(), CPUS[args.cpu], args.minimum)))
    except (OSError, ValueError) as error:
        parser.error(str(error))
