#!/usr/bin/env python3
"""Which std/ modules compile for which architecture.

usage: std-arch-table.py KRC [--markdown]

Each module is compiled with `krc --arch=ARCH -c` from a file that only imports it. -c keeps every function of every
imported module, called or not; importing a module into a program that calls nothing compiles nothing and proves
nothing. A module that calls functions of a module it does not itself import gets that one imported beside it
(COMPANIONS). "Compiles" is all this says: whether the functions work on the architecture is not tested here.

A module whose first error is an x86_64 register in inline assembly is x86_64-only by design (port I/O, CR3, the
ApexRift syscalls) and is listed apart. The method is checked on the 64-bit targets: every module must compile for
x86_64, every module that is not x86_64-only for arm64, and the x86_64-only set must be the same everywhere; if not,
exit 1.

Default output: one line per module and a summary. --markdown: the table that README.md and docs/STDLIB.md carry
(the suite row std_arch_table_matches_docs compares them).
"""
import glob
import os
import re
import resource
import subprocess
import sys
import tempfile

ARCHES = ['x86_64', 'arm64', 'arm32', 'x86', 'riscv32']   # xtensa has no -c objects
COMPANIONS = {
    'alloc': ['string', 'math_float'],
    'fmt': ['string', 'math_float'],
    'font': ['fb'],
    'io': ['string', 'fmt', 'math_float'],
    'pci_core': ['pci_ecam'],            # or pci_port, which is x86_64-only
    'string': ['fmt', 'math_float'],
    'widget': ['fb', 'font'],
}
X86_REG = re.compile(r"inline-asm constraint register '(r[a-d]x|r[sd]i|r[bs]p|r\d+)'")


def limits():
    resource.setrlimit(resource.RLIMIT_AS, (2000000 * 1024, 2000000 * 1024))


def main(argv):
    if not argv or len(argv) > 2 or argv[1:] not in ([], ['--markdown']):
        sys.exit(__doc__)
    krc, root = os.path.abspath(argv[0]), os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    mods = sorted(os.path.basename(p)[:-3] for p in glob.glob(os.path.join(root, 'std', '*.kr')))
    res = {}
    with tempfile.TemporaryDirectory() as tmp:
        os.symlink(os.path.join(root, 'std'), os.path.join(tmp, 'std'))
        for m in mods:
            with open(os.path.join(tmp, 't.kr'), 'w') as f:
                f.writelines('import "std/%s.kr"\n' % d for d in [m] + COMPANIONS.get(m, []))
            for a in ARCHES:
                out = os.path.join(tmp, 't.o')
                if os.path.exists(out):
                    os.remove(out)
                p = subprocess.run([krc, '--arch=' + a, '-c', 't.kr', '-o', 't.o'], cwd=tmp, preexec_fn=limits,
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
                txt = p.stdout.decode('utf-8', 'replace')
                err = next((l.strip() for l in txt.split('\n') if 'error:' in l and '0 error(s)' not in l), None)
                if p.returncode == 0 and os.path.exists(out):
                    res[m, a] = 'ok'
                else:
                    res[m, a] = err or 'exit %d without an error line' % p.returncode
    only = {a: [m for m in mods if X86_REG.search(res[m, a])] for a in ARCHES}
    ok = {a: [m for m in mods if res[m, a] == 'ok'] for a in ARCHES}
    bad = {a: [m for m in mods if m not in ok[a] and m not in only[a]] for a in ARCHES}
    if argv[1:]:
        print('| Architecture | Modules that compile | x86_64-only | Do not compile |')
        print('|---|---|---|---|')
        for a in ARCHES:
            print('| `%s` | %d of %d | %d | %s |' % (a, len(ok[a]), len(mods), len(only[a]), ', '.join('`%s`' % m for m in bad[a]) or '—'))
        print()
        print('x86_64-only: %s.' % ', '.join('`%s`' % m for m in only['arm64']))
    else:
        for m in mods:
            cells = ['%s %s' % (a, 'ok' if res[m, a] == 'ok' else 'x86_64-only' if m in only[a] else 'FAILS') for a in ARCHES]
            print('%-14s %s' % (m, ' | '.join('%-19s' % c for c in cells)))
            for a in ARCHES:
                if m in bad[a]:
                    print('%14s %s: %s' % ('', a, res[m, a]))
        print()
        for a in ARCHES:
            print('%-8s %d of %d compile; x86_64-only: %d; fail: %s' % (a, len(ok[a]), len(mods), len(only[a]), ' '.join(bad[a]) or 'none'))
    wrong = ['%s: %s' % (a, ' '.join(bad[a])) for a in ('x86_64', 'arm64') if bad[a]]
    wrong += ['%s: other x86_64-only modules than arm64' % a for a in ARCHES[2:] if only[a] != only['arm64']]
    if wrong or only['x86_64'] or not mods:
        print('std-arch-table: the method or std/ is wrong: %s' % '; '.join(wrong or ['no module compiled']), file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
