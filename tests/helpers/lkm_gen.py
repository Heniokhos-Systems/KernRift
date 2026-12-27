#!/usr/bin/env python3
"""lkm_gen.py SHAPE ARGS... -- print an --emit=lkm source for the #692 rows.

  pagecross L KM   misc-device + PCI module whose one extra function has an
                   L-character name; KM=1 makes it call alloc()/dealloc()
                   (__kmalloc_noprof / kfree). The name sets the size of the
                   emitter's .strtab buffer, R = L + 149 bytes (row comment).
  min M P A D      the smallest module with misc-device mode M, PCI mode P,
                   alloc() A and dealloc() D (each 0 or 1): the required
                   externs and handlers and nothing else.
  desc N [FIELD]   a @module_init/@module_exit module whose
                   @module_description (or @module_author / @module_license
                   for FIELD author / license) is N 'd' characters.
"""
import sys


def head(misc, pci):
    out = ['@module_license("GPL")', '@module_name("t")']
    if misc:
        out.append('@module_register_misc_device("t")')
    if pci:
        out.append('@module_register_pci_driver("p")')
    if misc:
        out.append('extern fn misc_register(uint64 dev) -> int32')
        out.append('extern fn misc_deregister(uint64 dev) -> int32')
    if pci:
        out.append('extern fn __pci_register_driver(uint64 drv, uint64 owner, uint64 name) -> int32')
        out.append('extern fn pci_unregister_driver(uint64 drv) -> int32')
    return out


def body(a, d):
    lines = []
    if a:
        lines.append('    uint64 p = alloc(8)')
        lines.append('    unsafe { *(p as uint8) = 1 }')
    if d:
        lines.append('    dealloc(%s)' % ('p' if a else '0'))
    return lines


def handlers(misc, pci, a, d):
    out = []
    first = True

    def fn(sig):
        nonlocal first
        out.append(sig + ' {')
        if first:
            out.extend(body(a, d))
            first = False
        out.append('    return 0' if '->' in sig else '    return')
        out.append('}')
    if misc:
        out.append('@lkm_ioctl_handler')
        fn('fn a(uint64 f, uint64 c, uint64 x) -> int64')
    if pci:
        out.append('@pci_probe_handler')
        fn('fn c(uint64 dv, uint64 id) -> int32')
        out.append('@pci_remove_handler')
        fn('fn d(uint64 dv)')
    if not misc:
        out.append('@module_init')
        fn('fn i() -> int32')
        out.append('@module_exit')
        fn('fn e()')
    return out


def main():
    shape = sys.argv[1]
    if shape == 'pagecross':
        n, km = int(sys.argv[2]), int(sys.argv[3])
        pad = 'q' + 'x' * (n - 1)
        out = head(1, 1)
        out.append('fn %s(uint64 n) -> uint64 {' % pad)
        if km:
            out += ['    uint64 p = alloc(n)', '    dealloc(p)', '    return 0']
        else:
            out.append('    return n')
        out.append('}')
        out += ['@lkm_ioctl_handler',
                'fn a(uint64 f, uint64 c, uint64 x) -> int64 { return %s(x) }' % pad,
                '@lkm_mmap_handler',
                'fn b(uint64 f, uint64 v) -> int64 { return 0 }',
                '@pci_probe_handler',
                'fn c(uint64 dv, uint64 id) -> int32 { return 0 }',
                '@pci_remove_handler',
                'fn d(uint64 dv) { return }']
    elif shape == 'min':
        m, p, a, d = (int(x) for x in sys.argv[2:6])
        out = head(m, p) + handlers(m, p, a, d)
    elif shape == 'desc':
        field = sys.argv[3] if len(sys.argv) > 3 else 'description'
        val = 'd' * int(sys.argv[2])
        out = ['@module_license("%s")' % (val if field == 'license' else 'GPL'),
               '@module_name("t")']
        if field == 'author':
            out.append('@module_author("%s")' % val)
        elif field == 'description':
            out.append('@module_description("%s")' % val)
        elif field != 'license':
            sys.exit('lkm_gen.py: desc FIELD is description, author or license')
        out += ['@module_init', 'fn i() -> int32 { return 0 }',
                '@module_exit', 'fn e() { return }']
    else:
        sys.exit('lkm_gen.py: unknown shape %r' % shape)
    print('\n'.join(out))


main()
