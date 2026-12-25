#!/usr/bin/env python3
"""darwin_probe_check.py -- the real-macOS transcripts back the Darwin table's pins (#620 C6b).

tests/data/darwin_probe/*.txt are darwin_nums' stdout from passing macOS CI runs (one file per
runner: an `ir` block and a `legacy` block, each opened by `--- darwin_nums ARCH BE (rc=42):`).
Every darwin_sysnums.txt entry whose USED-BY names the probe (--probe, e.g. darwin_nums.kr) must
be pinned to them, PINNED-BY = `probe:L<n>@<run>[:<file>,<file>...]`: line n of every transcript
(or only of those whose file name contains one of the listed words) is the witness, and the
transcript's header names run <run>. The witness must be:

    kind bsd / mach  a probe line ending ` ok` whose name contains NAME_NUMBER (`wait4_7` in
                     `fork_2_wait4_7_store_faults`); `exit` is witnessed by the block header's
                     `(rc=42)`, the probe's own exit status;
    kind errno       a probe line ending ` ok` that shows `errno=NUMBER`;
    kind flag        a probe line ending ` ok` (the call the flag was passed to).

Line n is in the ir block; the same-named line (or the header) must also be in the legacy block,
` ok` / `rc=42` there too. A pin that does not hold, an entry with no pin, or a transcript with
no blocks is an error. Output: one line per problem, then `entries=N transcripts=N bad=N`; exit 1
when bad > 0, 2 on a usage or read error.

Usage:
    darwin_probe_check.py --table darwin_sysnums.txt --probe darwin_nums.kr TRANSCRIPT...
    darwin_probe_check.py --selftest
"""
import os
import re
import sys

PIN = re.compile(r'probe:L(\d+)@(\d+)(?::([\w,.-]+))?$')
HDR = re.compile(r'--- darwin_nums \S+ (ir|legacy) \(rc=(-?\d+)\):$')


class Bad(Exception):
    pass


def load_table(path, probe):
    out = []
    for ln, line in enumerate(open(path, encoding='utf-8'), 1):
        f = [] if line.lstrip().startswith('#') else line.split()
        if not f or f[0] in ('allow', 'floor', 'trap'):
            continue
        if len(f) != 5:
            raise Bad('%s:%d: NAME NUMBER KIND USED-BY PINNED-BY' % (path, ln))
        if probe in f[3].split(','):
            out.append((f[0], int(f[1], 0), f[2], f[4], ln))
    return out


def parse_transcript(name, text):
    """{'lines': [...] (1-based via index-1), 'run': id or None, 'blocks': {be: {probe name: line}}}"""
    lines = text.splitlines()
    run = None
    m = re.search(r'run (\d+)', '\n'.join(l for l in lines if l.startswith('#')))
    if m:
        run = m[1]
    blocks, cur = {}, None
    for l in lines:
        h = HDR.fullmatch(l)
        if h:
            cur = h[1]
            blocks[cur] = {'': l}
        elif cur and l.startswith('    ') and l.split():
            blocks[cur][l.split()[0]] = l
    if 'ir' not in blocks or 'legacy' not in blocks:
        raise Bad('%s: no ir and legacy blocks' % name)
    return {'lines': lines, 'run': run, 'blocks': blocks}


def witness_ok(name, number, kind, line):
    if kind in ('bsd', 'mach') and name == 'exit':
        h = HDR.fullmatch(line)
        return bool(h and h[2] == '42')
    if not line.startswith('    ') or not line.endswith(' ok'):
        return False
    if kind in ('bsd', 'mach'):
        return ('_%s_%d_' % (name, number)) in ('_' + line.split()[0] + '_')
    if kind == 'errno':
        return (' errno=%d ' % number) in line
    return True                                            # flag: the call it was passed to


def check(entries, transcripts, out):
    bad = 0
    for name, number, kind, pin, ln in entries:
        m = PIN.match(pin)
        if not m:
            out.append('BAD %s (table line %d): pinned-by %r is no probe:L<n>@<run> pin' % (name, ln, pin))
            bad += 1
            continue
        n, run, only = int(m[1]), m[2], (m[3].split(',') if m[3] else None)
        used = [(t, d) for t, d in transcripts if only is None or any(w in t for w in only)]
        if not used:
            out.append('BAD %s: no transcript matches %s' % (name, m[3]))
            bad += 1
        for tname, d in used:
            why = None
            if d['run'] != run:
                why = 'the transcript is run %s, the pin says %s' % (d['run'], run)
            elif n < 1 or n > len(d['lines']):
                why = 'no line %d' % n
            else:
                line = d['lines'][n - 1]
                key = '' if HDR.fullmatch(line) else (line.split() or [''])[0]
                if line not in d['blocks']['ir'].values():
                    why = 'line %d is not in the ir block' % n
                elif not witness_ok(name, number, kind, line):
                    why = 'line %d does not witness %s %d (%s): %r' % (n, name, number, kind, line.strip())
                elif key not in d['blocks']['legacy'] or not witness_ok(name, number, kind, d['blocks']['legacy'][key]):
                    why = 'the legacy block has no ok %r' % (key or 'header')
            if why:
                out.append('BAD %s %d in %s: %s' % (name, number, tname, why))
                bad += 1
    out.append('entries=%d transcripts=%d bad=%d' % (len(entries), len(transcripts), bad))
    return bad


def selftest():
    t = ('# run 7\n--- darwin_nums arm64 ir (rc=42):\n    fork_2_wait4_7_x rc=9 errno=0 ok\n'
         '    open_5_gone rc=-2 errno=2 ok\n    bad_9 rc=1 errno=0 FAIL\n'
         '--- darwin_nums arm64 legacy (rc=42):\n    fork_2_wait4_7_x rc=9 errno=0 ok\n'
         '    open_5_gone rc=-2 errno=2 ok\n    bad_9 rc=1 errno=0 FAIL\n')
    n = 0

    def case(label, entries, text, want_bad, tname='a-arm64.txt'):
        nonlocal n
        out = []
        got = check(entries, [(tname, parse_transcript(tname, text))], out)
        if (got > 0) != want_bad:
            raise Bad('selftest %s: bad=%d %s' % (label, got, out))
        n += 1
    case('bsd', [('wait4', 7, 'bsd', 'probe:L3@7', 1)], t, False)
    case('name_must_match', [('wait4', 8, 'bsd', 'probe:L3@7', 1)], t, True)
    case('no_substring_match', [('ait4', 7, 'bsd', 'probe:L3@7', 1)], t, True)
    case('exit_header', [('exit', 1, 'bsd', 'probe:L2@7', 1)], t, False)
    case('exit_header_rc', [('exit', 1, 'bsd', 'probe:L2@7', 1)], t.replace('ir (rc=42)', 'ir (rc=1)'), True)
    case('errno', [('ENOENT', 2, 'errno', 'probe:L4@7', 1)], t, False)
    case('errno_wrong', [('EBADF', 9, 'errno', 'probe:L4@7', 1)], t, True)
    case('fail_line', [('bad', 9, 'bsd', 'probe:L5@7', 1)], t, True)
    case('flag', [('O_X', 1, 'flag', 'probe:L4@7', 1)], t, False)
    case('run_mismatch', [('wait4', 7, 'bsd', 'probe:L3@8', 1)], t, True)
    case('no_pin', [('wait4', 7, 'bsd', 'none', 1)], t, True)
    case('legacy_missing', [('wait4', 7, 'bsd', 'probe:L3@7', 1)],
         t.replace('legacy (rc=42):\n    fork_2_wait4_7_x', 'legacy (rc=42):\n    fork_2_wait4_8_x'), True)
    case('line_deleted', [('wait4', 7, 'bsd', 'probe:L3@7', 1)], t.replace('# run 7\n', '# run 7\n#\n', 1), True)
    case('only_skips', [('wait4', 8, 'bsd', 'probe:L3@7:intel', 1)], t, True)          # no transcript matches
    case('only_selects', [('wait4', 7, 'bsd', 'probe:L3@7:arm64', 1)], t, False)
    return n


def main():
    a = sys.argv[1:]
    try:
        if a == ['--selftest']:
            print('selftest ok %d' % selftest())
            return
        table = probe = None
        files = []
        i = 0
        while i < len(a):
            if a[i] in ('--table', '--probe') and i + 1 < len(a):
                if a[i] == '--table':
                    table = a[i + 1]
                else:
                    probe = a[i + 1]
                i += 2
            elif a[i].startswith('--'):
                raise Bad('unknown option %s' % a[i])
            else:
                files.append(a[i])
                i += 1
        if not table or not probe or not files:
            sys.exit(__doc__)
        entries = load_table(table, probe)
        if not entries:
            raise Bad('no entry of %s names %s' % (table, probe))
        ts = [(os.path.basename(f), parse_transcript(os.path.basename(f), open(f, encoding='utf-8').read())) for f in files]
        out = []
        bad = check(entries, ts, out)
    except (Bad, OSError, ValueError) as e:
        print('darwin_probe_check: %s' % e, file=sys.stderr)
        sys.exit(2)
    print('\n'.join(out))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
