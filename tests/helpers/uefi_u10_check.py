#!/usr/bin/env python3
# uefi_u10_check.py [--objdump=X] <efi> <tramp off> <switch off> <body off> -- the image half of boot-gate check
# U10_uefi_fiber_check_stack_align (#160 U10). <efi> is tests/target_none/boot/uefi_fiber_x86.kr built --emit=uefi
# --arch=x86_64 --target=none --check-stack-align; the offsets are what the booted app printed on COM1:
# fn_addr("ctx_tramp"), fn_addr("ctx_switch") and fn_addr("body") minus fn_addr("main"), decimal, as unsigned 64-bit
# (main is the entry, so a function's RVA is AddressOfEntryPoint + its offset, mod 2^64).
# Functions are found by uefi_fnchk.py's rule (the design note's §7.1 top), the two naked ones named by RVA. Required:
#   - the image is consistent and every non-naked function has the check right after its prologue, neither naked
#     one has it, and every check in .text belongs to a function (uefi_fnchk --expect=check);
#   - the boundary set (non-naked functions pushing rsi then rdi) is exactly the entry plus the non-naked functions
#     whose address the image takes (rip-relative lea targets below the literal pool: fn_addr), and that is four
#     functions, the entry and body among them -- the entry, body, _kr_fib_entry and fib_exit (std/fiber.kr's
#     ctx_make arguments); ctx_tramp is fn_addr'd too, but naked.
# Prints nothing when the image is right, else the reasons, ' | '-separated. Exit 2 on a usage or format error.
import os, re, sys

sys.dont_write_bytecode = True                # no __pycache__ in the source tree
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uefi_fnchk as F  # noqa: E402


def main(argv):
    objdump, pos = 'objdump', []
    for a in argv:
        if a.startswith('--objdump='):
            objdump = a.split('=', 1)[1]
        else:
            pos.append(a)
    if len(pos) != 4:
        print('usage: uefi_u10_check.py [--objdump=X] <efi> <tramp off> <switch off> <body off>', file=sys.stderr)
        return 2
    try:
        d = open(pos[0], 'rb').read()
        ep, va0, va1 = F.text_section(d)
        offs = [int(x) for x in pos[1:]]
        tramp, switch, body = [(ep + o) & 0xFFFFFFFFFFFFFFFF for o in offs]
        r = F.analyse(pos[0], objdump, naked=[tramp, switch])
        ins = F.disassemble(objdump, pos[0], va0, va1)
    except (F.FormatError, ValueError, OSError) as e:
        print('uefi_u10_check: %s' % e, file=sys.stderr)
        return 2
    why = []
    ok = F.judge(r, 'check')[1]
    if not ok:
        why.append('flag placement: %s' % F.summary(r, ok))
    fns = {f['rva']: f for f in r['fns']}
    for name, a in (('ctx_tramp', tramp), ('ctx_switch', switch), ('body', body)):
        if a not in fns:
            why.append('%s at 0x%x is not an enumerated function' % (name, a))
    lea = set()
    for a, t in ins:
        if a >= r['pool']:
            break
        m = re.match(r'lea\s+-?0x[0-9a-f]+\(%rip\),%\w+\s+#\s+0x([0-9a-f]+)', t)
        if m and int(m.group(1), 16) in fns:
            lea.add(int(m.group(1), 16))
    want = sorted({ep} | {a for a in lea if not fns[a]['naked']})
    got = sorted(a for a, f in fns.items() if f['sidi'] and not f['naked'])
    if got != want or len(got) != 4 or ep not in got or body not in got:
        why.append('boundaries %s, want the entry 0x%x plus the non-naked fn_addr targets %s: four, body 0x%x among them'
                   % (F.hx(got), ep, F.hx(want), body))
    if why:
        print(' | '.join(why))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
