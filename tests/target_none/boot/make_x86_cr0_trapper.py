#!/usr/bin/env python3
"""Boot-gate leg L11 (F1, #340): an x86 multiboot pre-stage that sets CR0.TS or
CR0.EM, then enters the KernRift image's own multiboot trampoline.

usage: make_x86_cr0_trapper.py <ts|em> <image> <load> <out.bin>

QEMU's multiboot loader enters with CR0.EM = CR0.TS = 0, so the stub's
`and $~(EM|TS)` cannot go red on a plain boot. This blob is itself a multiboot
kernel (a.out kludge, loaded at 0x200000) that sets the bit and then does what
a multiboot loader does -- EAX = 0x2BADB002, still in 32-bit protected mode --
and jumps to the image's header entry_addr. The image is loaded separately
(-device loader,file=<image>,addr=<load>,force-raw=on), so the image MUST have
been built for <load>: the script REFUSES (exit 1, reason on stderr) unless
offset 0 holds the multiboot magic, the header's load_addr (offset 16) equals
<load>, and entry_addr (offset 28) lies inside [load, load + filesz).
"""
import struct, sys

TRAP_LOAD = 0x200000
BIT = {"ts": 0x08, "em": 0x04}

def main():
    if len(sys.argv) != 5 or sys.argv[1] not in BIT:
        sys.exit("usage: make_x86_cr0_trapper.py <ts|em> <image> <load> <out.bin>")
    d = open(sys.argv[2], "rb").read()
    load = int(sys.argv[3], 0)
    if len(d) < 32:
        sys.exit("make_x86_cr0_trapper.py: %s is %d bytes, too short for a multiboot header" % (sys.argv[2], len(d)))
    magic, flags, ck, hdr_addr, load_addr, load_end, bss_end, entry = struct.unpack_from("<8I", d, 0)
    if magic != 0x1BADB002:
        sys.exit("make_x86_cr0_trapper.py: no multiboot magic at offset 0 (found 0x%08x)" % magic)
    if load_addr != load:
        sys.exit("make_x86_cr0_trapper.py: header load_addr 0x%x != the loader address 0x%x the row passes"
                 % (load_addr, load))
    if not (load <= entry < load + len(d)):
        sys.exit("make_x86_cr0_trapper.py: entry_addr 0x%x is outside the image [0x%x, 0x%x)"
                 % (entry, load, load + len(d)))
    code = bytes([0xFA,                     # cli
                  0x0F, 0x20, 0xC0,         # mov %cr0,%eax
                  0x83, 0xC8, BIT[sys.argv[1]],  # or $TS|$EM,%eax
                  0x0F, 0x22, 0xC0,         # mov %eax,%cr0
                  0xB8]) + struct.pack("<I", 0x2BADB002) + \
           bytes([0xB9]) + struct.pack("<I", entry) + \
           bytes([0xFF, 0xE1])              # jmp *%ecx
    m, f = 0x1BADB002, 0x00010000
    hdr = struct.pack("<8I", m, f, (-(m + f)) & 0xFFFFFFFF, TRAP_LOAD, TRAP_LOAD, 0, 0, TRAP_LOAD + 32)
    open(sys.argv[4], "wb").write(hdr + code)

main()
