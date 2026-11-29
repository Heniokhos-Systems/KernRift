#!/usr/bin/env python3
"""Boot-gate leg L11 (F1, #340): an arm64 EL2 pre-stage that PUTS THE CPU INTO
THE FP-TRAPPING STATE, then branches to the image's emitted stub.

usage: make_fp_trapper.py <tfp|e2h> <stub_addr> <mailbox> <out.bin>

QEMU enters EL2 (-M virt,virtualization=on) with HCR_EL2.E2H = 0 and
CPTR_EL2 = 0, i.e. nothing traps, so the stub's EL2 FP enable cannot go red on
a plain boot (re-measured for F1). This blob creates the trap itself:
  tfp  CPTR_EL2.TFP = 1                       (the E2H = 0 layout)
  e2h  HCR_EL2.E2H = 1, then CPTR_EL2.FPEN = 0 (the CPACR layout; -cpu max only)
and records what it created -- CPTR_EL2 at <mailbox>, HCR_EL2 at <mailbox>+8 --
so the subject can print it and a harness that failed to create the trap is a
red check, not a green one. Words are hard-coded (llvm-mc -triple=aarch64
disassembly in the comments); no assembler is a gate dependency.
"""
import struct, sys

def movz(r, imm, sh): return 0xD2800000 | ((sh // 16) << 21) | ((imm & 0xFFFF) << 5) | r
def movk(r, imm, sh): return 0xF2800000 | ((sh // 16) << 21) | ((imm & 0xFFFF) << 5) | r

SETUP = {
    "tfp": [0xD53C1149,   # mrs  x9, cptr_el2
            0xB2760129,   # orr  x9, x9, #0x400          TFP
            0xD51C1149,   # msr  cptr_el2, x9
            0xD5033FDF],  # isb
    "e2h": [0xD53C1109,   # mrs  x9, hcr_el2
            0xB25E0129,   # orr  x9, x9, #0x400000000    E2H (bit 34)
            0xD51C1109,   # msr  hcr_el2, x9
            0xD5033FDF,   # isb
            0xD53C1149,   # mrs  x9, cptr_el2            now the CPACR layout
            0x926AF529,   # and  x9, x9, #0xffffffffffcfffff   FPEN = 0
            0xD51C1149,   # msr  cptr_el2, x9
            0xD5033FDF],  # isb
}

def main():
    if len(sys.argv) != 5 or sys.argv[1] not in SETUP:
        sys.exit("usage: make_fp_trapper.py <tfp|e2h> <stub_addr> <mailbox> <out.bin>")
    stub, mbox = int(sys.argv[2], 0), int(sys.argv[3], 0)
    if stub >= 1 << 32 or mbox >= 1 << 32 or stub & 3:
        sys.exit("make_fp_trapper.py: addresses must be < 2^32 and the stub word-aligned")
    w = list(SETUP[sys.argv[1]])
    w += [movz(10, mbox >> 16, 16), movk(10, mbox & 0xFFFF, 0),
          0xD53C1149,   # mrs  x9, cptr_el2
          0xF9000149,   # str  x9, [x10]
          0xD53C1109,   # mrs  x9, hcr_el2
          0xF9000549,   # str  x9, [x10, #8]
          movz(11, stub >> 16, 16), movk(11, stub & 0xFFFF, 0),
          0xD61F0160]   # br   x11
    open(sys.argv[4], "wb").write(struct.pack("<%dI" % len(w), *w))

main()
