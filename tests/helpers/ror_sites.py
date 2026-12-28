#!/usr/bin/env python3
"""ror_sites.py ARCH ELF: count the IR_ROR lowerings in ELF's executable
segments (#711). One encoding per KernRift IR backend, as emitted by:
  x86_64  ir.kr op 137       ror r32, cl          D3 /1  (optional REX)
  x86     ir_x86.kr op 137   ror eax, cl          D3 C8
  arm64   emit_a64_ror_w     RORV Wd, Wn, Wm      0x1AC02C00, 4-aligned
  arm32   a32_ror_reg        MOV Rd, Rm, ROR Rs   0xE1A00070, 4-aligned
  riscv32 ir_riscv.kr op 137 sub a1, zero, a1     0x40B005B3, 2-aligned
The byte forms can also occur by chance in other code, so a row compares a
build against its own --O0 build (which has no IR_ROR) instead of trusting
an absolute count. Prints the count; exit 2 on a file it cannot read."""
import re
import struct
import sys


def exec_segments(data):
    if data[:4] != b"\x7fELF":
        raise ValueError("not an ELF file")
    is64 = data[4] == 2
    if is64:
        phoff, = struct.unpack_from("<Q", data, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
    else:
        phoff, = struct.unpack_from("<I", data, 0x1C)
        phentsize, phnum = struct.unpack_from("<HH", data, 0x2A)
    for i in range(phnum):
        o = phoff + i * phentsize
        if is64:
            ptype, flags, off, _, _, filesz = struct.unpack_from("<IIQQQQ", data, o)
        else:
            ptype, off, _, _, filesz, _, flags = struct.unpack_from("<IIIIIII", data, o)
        if ptype == 1 and flags & 1:
            yield data[off:off + filesz]


def count(arch, seg):
    if arch == "x86_64":
        return len(re.findall(rb"\xd3[\xc8-\xcf]", seg))
    if arch == "x86":
        return seg.count(b"\xd3\xc8")
    if arch in ("arm64", "arm32"):
        mask, want = (0xFFE0FC00, 0x1AC02C00) if arch == "arm64" else (0xFFF000F0, 0xE1A00070)
        n = 0
        for (w,) in struct.iter_unpack("<I", seg[:len(seg) & ~3]):
            if w & mask == want:
                n += 1
        return n
    if arch == "riscv32":
        n = 0
        for i in range(0, len(seg) - 3, 2):
            if struct.unpack_from("<I", seg, i)[0] == 0x40B005B3:
                n += 1
        return n
    raise ValueError("unknown arch " + arch)


def main():
    if len(sys.argv) != 3:
        sys.stderr.write("usage: ror_sites.py ARCH ELF\n")
        return 2
    try:
        with open(sys.argv[2], "rb") as f:
            data = f.read()
        print(sum(count(sys.argv[1], s) for s in exec_segments(data)))
    except (OSError, ValueError, struct.error) as e:
        sys.stderr.write("ror_sites.py: %s\n" % e)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
