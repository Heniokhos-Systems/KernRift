#!/usr/bin/env python3
"""x86_asm_llvm_twin.py STRINGS WORKDIR KRC -- row x86_crc32_encoding_llvm.

An independent encoder for the x86_64 inline assembler: LLVM's. STRINGS holds
one asm string per line (no quotes; blank lines ignored). For each string,
`llvm-mc -triple=x86_64 -x86-asm-syntax=intel -show-encoding` gives the bytes
(it must accept the text without an error or a warning, else it is no
reference). KRC then builds two Linux executables, each holding one asm
block: the string itself, and its raw-hex twin written from llvm-mc's bytes
(`0xF2 0x48 ...`). The two files must be byte-identical, on the IR path and
on --legacy. The twin is written from llvm-mc's output at test time, so no
expected byte below is typed by hand.

Prints one line per string ("ok", or what differs) and a summary; exit 0
when every string agrees in both modes, 1 otherwise, 2 on a tool failure.
"""
import os
import re
import subprocess
import sys

FLAGS = ['--arch=x86_64', '--target=linux', '--asm-strict']


def llvm(s):
    p = subprocess.run(['llvm-mc', '-triple=x86_64', '-x86-asm-syntax=intel', '-show-encoding'],
                       input=s + '\n', capture_output=True, text=True)
    if p.returncode != 0 or 'error' in p.stderr or 'warning' in p.stderr:
        return None, (p.stderr.strip().splitlines() or ['rc %d' % p.returncode])[0][:160]
    enc = re.findall(r'encoding: \[([^\]]*)\]', p.stdout)
    if len(enc) != 1:
        return None, 'llvm-mc gave %d encodings, want 1' % len(enc)
    return [int(x, 16) for x in enc[0].split(',')], None


def build(krc_cmd, wd, name, text, legacy):
    kr, out = os.path.join(wd, name + '.kr'), os.path.join(wd, name + '.bin')
    open(kr, 'w').write('fn main() {\n    asm { "%s" }\n    exit(0)\n}\n' % text)
    if os.path.exists(out):
        os.unlink(out)
    cmd = [krc_cmd] + FLAGS + (['--legacy'] if legacy else []) + [kr, '-o', out]
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if p.returncode != 0 or not os.path.exists(out):
        return None, (p.stderr.strip().splitlines() or ['rc %d' % p.returncode])[0][:160]
    return open(out, 'rb').read(), None


def main(argv):
    if len(argv) != 4:
        print(__doc__)
        return 2
    strings = [l.strip() for l in open(argv[1]) if l.strip()]
    wd, krc_cmd = argv[2], argv[3]
    os.makedirs(wd, exist_ok=True)
    if not strings:
        print('x86_asm_llvm_twin: no strings in %s' % argv[1])
        return 2
    bad = 0
    for s in strings:
        ref, err = llvm(s)
        if ref is None:
            print('llvm-mc refused %r: %s' % (s, err))
            return 2
        twin = ' '.join('0x%02X' % b for b in ref)
        why = []
        for legacy in (False, True):
            mode = 'legacy' if legacy else 'ir'
            got, e1 = build(krc_cmd, wd, 'a', s, legacy)
            want, e2 = build(krc_cmd, wd, 'b', twin, legacy)
            if want is None:
                print('krc refused the raw twin %r: %s' % (twin, e2))
                return 2
            if got is None:
                why.append('%s: krc refused it (%s)' % (mode, e1))
            elif got != want:
                why.append('%s: output differs from llvm-mc %s' % (mode, twin))
        if why:
            bad += 1
            print('DIFF %s: %s' % (s, '; '.join(why)))
        else:
            print('ok %s == %s' % (s, twin))
    print('%d of %d strings == llvm-mc bytes, IR and --legacy' % (len(strings) - bad, len(strings)))
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
