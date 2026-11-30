#!/usr/bin/env python3
"""s2_readme_numbers.py ROOT KRC SCRATCH -- README's size and line numbers against the tree (#403).

README.md states, rounded so ordinary commits do not move them:
  "about N lines of KernRift across the F source files the compiler is built from, plus M stdlib modules
   (about L lines). Self-compiles to a X MiB x86_64 native binary ..., a Y MiB ARM64 binary"
N and L are thousands (written like 91 000), X and Y one decimal. Measured here: F and N from $(SRCS) in the
Makefile (wc -l of those files), M and L from std/*.kr, X and Y from KRC self-compiling the concatenated source
(build/krc.kr's recipe: $(SRCS) minus column-0 import lines) for x86_64 and arm64. N and L must equal the
measurement rounded to the nearest thousand, X and Y to one decimal of a MiB, F and M exactly."""
import os, re, subprocess, sys, glob, resource
ROOT, KRC, SCR = sys.argv[1:4]
probs = []
readme = open(os.path.join(ROOT, 'README.md'), encoding='utf-8').read()
mk = open(os.path.join(ROOT, 'Makefile')).read()
m = re.search(r'^SRCS\s*=\s*((?:.*\\\n)*.*)$', mk, re.M)
srcs = m.group(1).replace('\\\n', ' ').split() if m else []
if not srcs: probs.append('no SRCS in the Makefile')
lines = sum(open(os.path.join(ROOT, f), encoding='utf-8', errors='replace').read().count('\n') for f in srcs)
std = sorted(glob.glob(os.path.join(ROOT, 'std', '*.kr')))
std_lines = sum(open(f, encoding='utf-8', errors='replace').read().count('\n') for f in std)
cat = os.path.join(SCR, 'krc_readme_src.kr')
with open(cat, 'w') as o:
    for f in srcs:
        for l in open(os.path.join(ROOT, f), encoding='utf-8', errors='replace'):
            if not l.startswith('import "'): o.write(l)
def lim(): resource.setrlimit(resource.RLIMIT_AS, (4000000 * 1024, 4000000 * 1024))
size = {}
for a in ('x86_64', 'arm64'):
    out = os.path.join(SCR, 'krc_readme_%s' % a)
    r = subprocess.run([KRC, '--arch=' + a, cat, '-o', out], capture_output=True, text=True, preexec_fn=lim, timeout=300)
    if r.returncode != 0 or not os.path.exists(out): probs.append('self-compile for %s failed' % a); continue
    size[a] = os.path.getsize(out); os.remove(out)
os.remove(cat)
num = lambda s: int(s.replace(' ', '').replace(' ', '').replace(',', ''))
pat = re.compile(r'about ([\d  ,]+) lines of KernRift across the (\d+) source files the compiler is built from, plus (\d+) stdlib modules \(about ([\d  ,]+) lines\)\. Self-compiles to a ([\d.]+) MiB x86_64 native binary.*?a ([\d.]+) MiB ARM64 binary', re.S)
mm = pat.search(readme)
if not mm:
    probs.append('README does not state "about N lines of KernRift across the F source files ... plus M stdlib modules (about L lines). Self-compiles to a X MiB x86_64 ... a Y MiB ARM64 binary"')
else:
    n, f, mods, l, x, y = num(mm.group(1)), int(mm.group(2)), int(mm.group(3)), num(mm.group(4)), mm.group(5), mm.group(6)
    want = dict(n=round(lines / 1000) * 1000, f=len(srcs), m=len(std), l=round(std_lines / 1000) * 1000)
    if n != want['n']: probs.append('README says about %d lines; $(SRCS) has %d (rounds to %d)' % (n, lines, want['n']))
    if f != want['f']: probs.append('README says %d source files; $(SRCS) lists %d' % (f, want['f']))
    if mods != want['m']: probs.append('README says %d stdlib modules; std/ has %d' % (mods, want['m']))
    if l != want['l']: probs.append('README says about %d stdlib lines; std/*.kr has %d (rounds to %d)' % (l, std_lines, want['l']))
    for a, said in (('x86_64', x), ('arm64', y)):
        if a in size and '%.1f' % (size[a] / 1048576) != said:
            probs.append('README says %s MiB for %s; the self-compile is %d bytes = %.2f MiB (rounds to %.1f)' % (said, a, size[a], size[a] / 1048576, size[a] / 1048576))
for p in probs: print('PROBLEM: ' + p)
print('measured: %d lines in %d files, %d modules / %d lines, x86_64 %s B, arm64 %s B' % (lines, len(srcs), len(std), std_lines, size.get('x86_64'), size.get('arm64')))
sys.exit(1 if probs else 0)
