#!/usr/bin/env python3
# uefi_u8_check.py [--objdump=X] <plain.efi> <flag.efi> -- the judge of row check_stack_align_flag's parts (i) and (ii)
# (#160 U8). Both images are tests/fixtures/uefi_nv/u8n.kr built --emit=uefi --arch=x86_64 --target=none, the first
# without --check-stack-align, the second with it. Functions are found by uefi_fnchk.py's rule (the design note's §7.1
# top), the naked ones by their B8 nn 00 4B 4E marker.
#   (i)  the plain image has the check sequence 40 F6 C4 0F 74 02 0F 0B nowhere in .text;
#   (ii) the flag image: the same 5 functions (2 naked); every non-naked function has the check right after its
#        prologue (its pushes and its `sub rsp`), no naked one has it, and every check in .text is owned that way; the
#        check comes before the function's first xmm save (movaps to the stack); the recursive `walk` is a `call rel32`
#        target with the check (a call-only function, not only the entry and the fn_addr target); the pool's first
#        literal is the "" (the pool cut at a lone NUL); the naked functions' bytes are the plain image's; and with the
#        three check instructions taken out each function's instructions equal the plain image's modulo branch
#        targets and rip-relative displacements (the check adds nothing else and moves no stack slot).
# Prints nothing when both images are right, else the reasons, ' | '-separated. Exit 2 on a usage or format error.
import os, sys

sys.dont_write_bytecode = True                # no __pycache__ in the source tree
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import uefi_fnchk as F  # noqa: E402

CHECK_INSNS = ['test $0xf,%spl', 'je T', 'ud2']


def main(argv):
    objdump, pos = 'objdump', []
    for a in argv:
        if a.startswith('--objdump='):
            objdump = a.split('=', 1)[1]
        else:
            pos.append(a)
    if len(pos) != 2:
        print('usage: uefi_u8_check.py [--objdump=X] <plain.efi> <flag.efi>', file=sys.stderr)
        return 2
    try:
        p = F.analyse(pos[0], objdump, marker='004B4E')
        f = F.analyse(pos[1], objdump, marker='004B4E')
    except (F.FormatError, OSError) as e:
        print('uefi_u8_check: %s' % e, file=sys.stderr)
        return 2
    why = []
    ok_p = F.judge(p, 'none')[1]
    if not ok_p or p['checks']:
        why.append('(i) the plain image: %s' % F.summary(p, ok_p))
    ok_f = F.judge(f, 'check')[1]
    if not ok_f:
        why.append('(ii) the flag image: %s' % F.summary(f, ok_f))
    pn, fn = p['fns'], f['fns']
    if len(fn) != 5 or sum(x['naked'] for x in fn) != 2 or [x['naked'] for x in fn] != [x['naked'] for x in pn]:
        why.append('(ii) functions %s, want the plain image\'s 5 with 2 naked %s' % (
            [(hex(x['rva']), x['naked']) for x in fn], [(hex(x['rva']), x['naked']) for x in pn]))
        print(' | '.join(why))
        return 0
    if len(f['checks']) != 3:
        why.append('(ii) %d checks in .text, want 3 (main, cb, walk)' % len(f['checks']))
    if not any(x['call_target'] and x['check'] and not x['naked'] and x['rva'] != f['ep'] for x in fn):
        why.append('(ii) no call-only function (walk, a call rel32 target) with the check')
    if f['pool_first_len'] != 0 or len(f['strs']) != 2:
        why.append('(ii) pool: first literal length %s, %d literals (want the "" then "u8n fixture")' % (
            f['pool_first_len'], len(f['strs'])))
    for a, b in zip(pn, fn):
        if a['naked']:
            if p['data'][a['rva']:a['end']] != f['data'][b['rva']:b['end']]:
                why.append('(ii) naked 0x%x: bytes differ from the plain image\'s' % b['rva'])
            continue
        nb = b.get('norm', [])
        k = len(b.get('push', []))
        if k < len(nb) and nb[k].startswith('sub $') and nb[k].endswith(',%rsp'):
            k += 1                                # a frameless function has none: the check follows its pushes
        if nb[k:k + 3] != CHECK_INSNS:
            why.append('(ii) 0x%x: instructions %d-%d are %s, want the check %s right after the prologue' % (
                b['rva'], k, k + 2, nb[k:k + 3], CHECK_INSNS))
            continue
        sv = [i for i, t in enumerate(nb) if t.startswith('movaps %xmm') and '(%rsp)' in t]
        if sv and sv[0] < k + 3:
            why.append('(ii) 0x%x: an xmm save (instruction %d) before the check' % (b['rva'], sv[0]))
        if nb[:k] + nb[k + 3:] != a.get('norm', []):
            d = next((i for i, (x, y) in enumerate(zip(nb[:k] + nb[k + 3:], a.get('norm', []))) if x != y), None)
            why.append('(ii) 0x%x: without the check, differs from the plain image at instruction %s' % (b['rva'], d))
    if why:
        print(' | '.join(why))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
