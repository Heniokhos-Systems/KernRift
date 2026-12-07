#!/usr/bin/env python3
"""x86_asm_reference.py STRINGS WORKDIR KRC -- FT-K10 rows asm_x86_mem_*_base_<reg>.

An independent encoder for the x86_64 inline assembler: two of them. STRINGS
holds one asm string per line (no quotes; blank lines ignored). Each string is
built twice by KRC -- the IR path and --legacy -- as the only instruction
between two marker instructions (`mov r11, r11` = 4d 89 db and `mov r10, r10`
= 4d 89 d2) of a @naked function referenced through fn_addr, with
--emit=asm; the bytes between the markers must equal what
`llvm-mc -triple=x86_64 -x86-asm-syntax=intel -output-asm-variant=1
-show-encoding` gives for the same text, AND what GNU as (`as -msyntax=intel
-mnaked-reg`, then objcopy) gives. The two references must agree with each
other first: a disagreement between them is exit 2, never a pass.

Prints one line per string ("ok", or what differs) and a summary; exit 0 when
every string agrees in both modes, 1 otherwise, 2 on a tool failure or a
reference disagreement.
"""
import os
import platform
import re
import shutil
import subprocess
import sys

# GNU as and objcopy for x86_64: the cross binutils (x86_64-linux-gnu-*) where
# installed, else the plain tools -- but those only on an x86_64 host, where
# they ARE x86 tools. On an arm64 host the plain `as` is the aarch64 assembler
# and cannot take `--64` (which once made every reference None on the Pi).
def x86_tool(name):
    t = shutil.which('x86_64-linux-gnu-' + name)
    if t:
        return t
    if platform.machine() in ('x86_64', 'AMD64'):
        return shutil.which(name)
    return None

AS = x86_tool('as')
OBJCOPY = x86_tool('objcopy')

M1, M2 = '4d89db', '4d89d2'
LINE = re.compile(r'^\s+[0-9a-f]{8}: ((?:[0-9a-f]{2} )*[0-9a-f]{2})(?:\s|$)')


def llvm(s):
    p = subprocess.run(['llvm-mc', '-triple=x86_64', '-x86-asm-syntax=intel', '-output-asm-variant=1', '-show-encoding'],
                       input=s + '\n', capture_output=True, text=True)
    if p.returncode != 0 or 'error' in p.stderr or 'warning' in p.stderr:
        return None
    m = re.findall(r'encoding: \[([^\]]*)\]', p.stdout)
    if len(m) != 1:
        return None
    return ''.join('%02x' % int(x, 16) for x in m[0].split(','))


def gnu(s, wd):
    src, obj, out = (os.path.join(wd, n) for n in ('g.s', 'g.o', 'g.bin'))
    open(src, 'w').write('.intel_syntax noprefix\n' + s + '\n')
    for f in (obj, out):
        if os.path.exists(f):
            os.unlink(f)
    if AS is None or subprocess.run([AS, '--64', '-o', obj, src], capture_output=True).returncode != 0:
        return None
    if OBJCOPY is None or subprocess.run([OBJCOPY, '-O', 'binary', '-j', '.text', obj, out], capture_output=True).returncode != 0:
        return None
    return open(out, 'rb').read().hex()


def krc(krc_cmd, wd, s, legacy):
    src = ('@naked fn g() {\n    asm { "mov r11, r11"; "%s"; "mov r10, r10"; "ret" }\n}\n'
           'fn main() { exit(fn_addr("g") & 0) }\n') % s
    kr, out = os.path.join(wd, 'f.kr'), os.path.join(wd, 'o.s')
    open(kr, 'w').write(src)
    if os.path.exists(out):
        os.unlink(out)
    cmd = [krc_cmd, '--arch=x86_64', '--target=linux'] + (['--legacy'] if legacy else []) + ['--emit=asm', kr, '-o', out]
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if p.returncode != 0 or not os.path.exists(out):
        return None, (p.stderr.strip().splitlines() or ['rc %d' % p.returncode])[0][:160]
    hexes, on = [], False
    for line in open(out):
        m = LINE.match(line)
        if not m:
            continue
        b = m.group(1).replace(' ', '')
        if b == M1:
            on = True
            continue
        if b == M2:
            break
        if on:
            hexes.append(b)
    return ''.join(hexes), None


def main(argv):
    if len(argv) != 4:
        print(__doc__)
        return 2
    strings = [l.strip() for l in open(argv[1]) if l.strip()]
    wd, krc_cmd = argv[2], argv[3]
    os.makedirs(wd, exist_ok=True)
    bad = 0
    for s in strings:
        ref, ref2 = llvm(s), gnu(s, wd)
        if ref is None or ref2 is None:
            print('TOOL: %r: llvm-mc=%s as=%s' % (s, ref, ref2))
            return 2
        if ref != ref2:
            print('REFERENCES DISAGREE: %r: llvm-mc %s, as %s' % (s, ref, ref2))
            return 2
        msgs = []
        for legacy in (False, True):
            got, err = krc(krc_cmd, wd, s, legacy)
            mode = 'legacy' if legacy else 'ir'
            if got is None:
                msgs.append('%s: %s' % (mode, err))
            elif got != ref:
                msgs.append('%s: %s want %s' % (mode, got, ref))
        if msgs:
            bad += 1
            print('BAD %r: %s' % (s, '; '.join(msgs)))
        else:
            print('ok %r %s' % (s, ref))
    print('%d of %d strings agree with llvm-mc and GNU as, IR and --legacy' % (len(strings) - bad, len(strings)))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
