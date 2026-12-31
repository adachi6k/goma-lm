"""Emit an RV32 assembly fixture using unbounded integer reference arithmetic."""

from random import Random


def signed(x, bits):
    sign = 1 << (bits - 1)
    return (x ^ sign) - sign


def pair(a, b, op):
    def apply(x, y):
        return op(signed(x & 65535, 16), signed(y & 65535, 16)) & 65535

    return (apply(a >> 16, b >> 16) << 16) | apply(a, b)


def word(x):
    return f"0x{x & 0xffffffff:08x}"


# Each immediate is part of an instruction, so emit unrolled checks.
for shift in range(16):
    val = (0x8001 >> shift) * 65536 + (0xfffe >> shift)
    print(f"check_shift {shift}, {word(val)}")

for n in range(32):
    lo = -(1 << n)
    hi = (1 << n) - 1
    for value in (lo - 1, lo, hi, hi + 1):
        if -(1 << 31) <= value < (1 << 31):
            flag = "zero" if lo <= value <= hi else "s6"
            print(f"check_sat {n}, {word(value)}, {word(min(hi, max(lo, value)))}, {flag}")

# Make both signs in each lane vary independently. In particular, a
# low-lane carry must not enter the high sum or the cross products.
rng = Random(509)
edge = (0, 1, 0xffffffff, 0x80008000, 0x7fff7fff, 0x80017fff, 0x0001ffff, 0xffff8000)
vectors = [(a, b) for a in edge for b in edge]
vectors.extend((rng.getrandbits(32), rng.getrandbits(32)) for _ in range(64))

print(".pushsection .rodata\n.balign 4\nvectors:")
for a, b in vectors:
    x, y = signed(a, 32), signed(b, 32)
    row = (a, b, a * b, (x * y) >> 32, (x * b) >> 32, (a * b) >> 32,
           pair(a, b, lambda p, q: (p * q) >> 16),
           pair(a, b, lambda p, q: p + q), ((b & 65535) << 16) | (a & 65535))
    print("    .word " + ", ".join(map(word, row)))
print("vectors_end:\n.popsection")
