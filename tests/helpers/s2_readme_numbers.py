#!/usr/bin/env python3
"""s2_readme_numbers.py ROOT KRC SCRATCH -- README's size and count numbers against the tree (#403).

README.md states, rounded so ordinary commits do not move them:
  the Architecture paragraph: "About N lines of KernRift across the F source files the compiler is built from,
    plus M stdlib modules (about L lines). Self-compiles to a X MiB x86_64 native binary ..., a Y MiB ARM64
    binary";
  the Self-compilation heading: "(about T tokens, A AST nodes, B MiB of source)";
  its table: the x86_64 and arm64 ELF rows' legacy and IR sizes ("~... / S MiB") and the IR-vs-legacy size
    change ("**−P %**"), and the fat binary's size.
Measured here: F and N from $(SRCS) in the Makefile (wc -l of those files), M and L from std/*.kr; the rest from
KRC self-compiling the concatenated source (build/krc.kr's recipe: $(SRCS) minus column-0 import lines) for
x86_64 and arm64, IR and --legacy, and as the default fat binary (T and A are the counts KRC prints, B the
concatenated source's size). N and L must equal the measurement rounded to the nearest thousand, T and A to the
nearest ten thousand (they move with every compiler change); sizes in MiB rounded to one decimal; P = round(100 * (IR - legacy) / legacy); F and M exactly. The timings are
host-dependent and not checked."""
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
src_bytes = os.path.getsize(cat)
def lim(): resource.setrlimit(resource.RLIMIT_AS, (4000000 * 1024, 4000000 * 1024))
size, counts = {}, None
for key, flags in (('x86_64', ['--arch=x86_64']), ('arm64', ['--arch=arm64']), ('x86_64_leg', ['--arch=x86_64', '--legacy']),
                   ('arm64_leg', ['--arch=arm64', '--legacy']), ('fat', [])):
    out = os.path.join(SCR, 'krc_readme_' + key)
    r = subprocess.run([KRC] + flags + [cat, '-o', out], capture_output=True, text=True, preexec_fn=lim, timeout=600)
    if r.returncode != 0 or not os.path.exists(out): probs.append('self-compile %s failed' % key); continue
    size[key] = os.path.getsize(out); os.remove(out)
    c = re.search(r'(\d+) tokens, (\d+) nodes', r.stdout + r.stderr)
    if key == 'x86_64':
        if c: counts = (int(c.group(1)), int(c.group(2)))
        else: probs.append('the x86_64 self-compile printed no "N tokens, M nodes" line')
os.remove(cat)
num = lambda s: int(s.replace(' ', '').replace(' ', '').replace(' ', '').replace(',', ''))
k = lambda n: round(n / 1000) * 1000          # lines
k10 = lambda n: round(n / 10000) * 10000      # tokens and AST nodes: they move with every compiler change
mib = lambda b: '%.1f' % (b / 1048576)
def need(pat, what):
    mm = re.search(pat, readme, re.S)
    if not mm: probs.append('README does not state ' + what)
    return mm
mm = need(r'About ([\d   ,]+) lines of KernRift across the (\d+) source files the compiler is built from, plus (\d+) stdlib modules \(about ([\d   ,]+) lines\)\. Self-compiles to a ([\d.]+) MiB x86_64 native binary.*?a ([\d.]+) MiB ARM64 binary',
          '"About N lines of KernRift across the F source files ... plus M stdlib modules (about L lines). Self-compiles to a X MiB x86_64 ... a Y MiB ARM64 binary"')
if mm:
    n, f, mods, l, x, y = num(mm.group(1)), int(mm.group(2)), int(mm.group(3)), num(mm.group(4)), mm.group(5), mm.group(6)
    if n != k(lines): probs.append('README says about %d lines; $(SRCS) has %d (rounds to %d)' % (n, lines, k(lines)))
    if f != len(srcs): probs.append('README says %d source files; $(SRCS) lists %d' % (f, len(srcs)))
    if mods != len(std): probs.append('README says %d stdlib modules; std/ has %d' % (mods, len(std)))
    if l != k(std_lines): probs.append('README says about %d stdlib lines; std/*.kr has %d (rounds to %d)' % (l, std_lines, k(std_lines)))
    for a, said in (('x86_64', x), ('arm64', y)):
        if a in size and mib(size[a]) != said:
            probs.append('README says %s MiB for %s; the self-compile is %d bytes (rounds to %s)' % (said, a, size[a], mib(size[a])))
hh = need(r'### Self-compilation \(about ([\d   ,]+) tokens, ([\d   ,]+) AST nodes, ([\d.]+) MiB of source\)',
          '"### Self-compilation (about T tokens, A AST nodes, B MiB of source)"')
if hh and counts:
    for said, got, what in ((num(hh.group(1)), counts[0], 'tokens'), (num(hh.group(2)), counts[1], 'AST nodes')):
        if said != k10(got): probs.append('README says about %d %s; the self-compile has %d (rounds to %d)' % (said, what, got, k10(got)))
    if hh.group(3) != mib(src_bytes): probs.append('README says %s MiB of source; it is %d bytes (rounds to %s)' % (hh.group(3), src_bytes, mib(src_bytes)))
for a, label in (('x86_64', r'linux\s+x86_64 ELF'), ('arm64', r'linux\s+arm64\s+ELF')):
    t = re.search(r'^\|\s*' + label + r'\s*\|[^|/]*/\s*([\d.]+) MiB\s*\|[^|/]*/\s*([\d.]+) MiB\s*\|\s*\*\*\u2212(\d+) %\*\* size\s*\|',
                  readme, re.M)
    if not t: probs.append('README has no Self-compilation table row for %s ("| ... | ~t / S MiB | ~t / S MiB | **−P %%** size |")' % a); continue
    if a + '_leg' in size and t.group(1) != mib(size[a + '_leg']):
        probs.append('README says %s MiB for %s --legacy; it is %d bytes (rounds to %s)' % (t.group(1), a, size[a + '_leg'], mib(size[a + '_leg'])))
    if a in size and t.group(2) != mib(size[a]):
        probs.append('README\'s table says %s MiB for %s IR; it is %d bytes (rounds to %s)' % (t.group(2), a, size[a], mib(size[a])))
    if a in size and a + '_leg' in size:
        p = round(100 * (size[a + '_leg'] - size[a]) / size[a + '_leg'])
        if int(t.group(3)) != p: probs.append('README says −%s %% for %s; IR vs legacy is −%d %%' % (t.group(3), a, p))
ft = re.search(r'^\|\s*\*\*Fat binary \(all 8\)\*\*\s*\|[^|]*\|\s*\*\*[^/*]*/\s*([\d.]+) MiB\*\*', readme, re.M)
if not ft: probs.append('README has no "**Fat binary (all 8)**" table row with "/ S MiB"')
elif 'fat' in size and ft.group(1) != mib(size['fat']):
    probs.append('README says %s MiB for the fat binary; it is %d bytes (rounds to %s)' % (ft.group(1), size['fat'], mib(size['fat'])))
for p in probs: print('PROBLEM: ' + p)
print('measured: %d lines in %d files, %d modules / %d lines, %s tokens/nodes, %d B source, sizes %s' % (
    lines, len(srcs), len(std), std_lines, counts, src_bytes, ' '.join('%s=%d' % kv for kv in sorted(size.items()))))
sys.exit(1 if probs else 0)
