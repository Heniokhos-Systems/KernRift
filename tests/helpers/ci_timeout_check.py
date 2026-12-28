#!/usr/bin/env python3
"""ci_timeout_check.py WORKFLOW_DIR -- the workflows' timeout-minutes leave real margin (#755).

Exit 0 and print "ok N" (N = timeouts read) when every rule holds; else print one
"FAIL: ..." line per broken rule and exit 1.

The workflows are read by a small line parser, not PyYAML (not every host has
it): jobs are the 2-space keys under `jobs:`, a job's own keys sit at 4 spaces,
steps are the `- ` items of its `steps:` list. Rule 0 makes that safe: a file
in any other shape fails instead of being skipped.

Rules, for every .yml/.yaml file in WORKFLOW_DIR:
  0. Every `timeout-minutes:` key in the file (outside comments) is one the
     parser read. A 4-space-indented file, a flow mapping (`{timeout-minutes:
     ..}`), or the key inside a run script would otherwise be skipped and
     rules 1-2 pass on it unseen; instead the file fails, naming both counts.
  1. Every timeout-minutes (job or step) is a positive integer literal. An
     expression or a typo would make the rules below unreadable, so it fails.
  2. A job with its own timeout-minutes J gives each of its steps' limits S
     room: J >= S + JOB_SLACK. Otherwise the job limit fires first: the step's
     continue-on-error never applies and the log just ends ("The job has
     exceeded the maximum execution time"). JOB_SLACK covers the job's other
     steps (setup, checkout, artifact up/downloads, apt installs): up to 2.0 min
     measured on the Linux ARM64 job over 52 runs (2026-12-21..28).
  3. ci.yml's Linux ARM64 job (build-test-linux-arm64) has one step named
     "Self-compile + tests ..." whose timeout-minutes is at least ARM64_FLOOR.
     #755: that step took 20-28 min on Neoverse-V3 runners (CPU part 0xd84) and
     30-35 min on Neoverse-N2 runners (0xd49); the old 35 cut five N2 runs off
     with no failing row (runs 51427603173, 51548959179, 52225122342,
     52256784100, 52282067016). One of them reached its last row 1.7 min later
     than the passing rerun of the same tree, so ~36.5 min was needed.
     ARM64_FLOOR = 60 is ~1.65x that.
  4. That step warns before it times out: its script's last command before the
     final `exit 0` is exactly one line
         if [ "$SECONDS" -ge N ]; then echo "::warning ...::..."; fi
     with N <= (its timeout-minutes - WARN_ROOM) * 60, and nothing in the step
     assigns, declares or unsets SECONDS (that would make the warning measure
     something other than the step's age). N2 times grew ~10 min in
     the week measured, so the next bump should come from this warning, not
     from a timeout.

Step names are read as YAML reads a plain scalar: a trailing ` #comment` is
dropped and surrounding quotes removed.
"""
import os
import re
import sys

JOB_SLACK = 5
ARM64_FLOOR = 60
WARN_ROOM = 10
ARM64_JOB = 'build-test-linux-arm64'
ARM64_STEP = 'Self-compile + tests'

KEY = re.compile(r'^(\s*)(- )?timeout-minutes:\s*(.*?)\s*$')
ANYKEY = re.compile(r'(?<![\w-])timeout-minutes\s*:')
STEP = re.compile(r'^(\s*)- ')
NAME = re.compile(r'^\s*(?:- )?name:\s*(.*?)\s*$')
# anything that moves or drops bash's $SECONDS: `SECONDS=0`, `SECONDS+=9`, `(( SECONDS = 0 ))`, `let SECONDS=0`,
# `unset SECONDS`, `declare/typeset/local/readonly ... SECONDS`, and the builtins that assign a named variable:
# `read [opts] SECONDS`, `mapfile`/`readarray ... SECONDS`, `printf -v SECONDS`, `for SECONDS in`. Loud the other
# way: `echo SECONDS=0` or `env SECONDS=0 cmd` (no change to this shell's SECONDS) fail too.
RESET = re.compile(r'(?<![\w$])SECONDS\s*[-+*/%]?=(?!=)'
                   r'|\b(?:unset|declare|typeset|local|readonly|read|mapfile|readarray)\b[^#]*(?<![\w$])SECONDS\b'
                   r'|\bprintf\s+(?:-[^\s]*\s+)*-v\s*SECONDS\b|\bfor\s+SECONDS\b')
WARN = re.compile(r'^if \[ "\$SECONDS" -ge ([0-9]+) \]; then echo "::warning[ :][^"]*::[^"]+"; fi$')


def scalar(raw):
    v = raw.strip()
    m = re.match(r'^"((?:[^"\\]|\\.)*)"|^\'((?:[^\']|\'\')*)\'', v)
    if m:   # a quoted scalar ends at its closing quote; a # inside it is text
        return m.group(1) if m.group(1) is not None else m.group(2).replace("''", "'")
    return re.sub(r'(^|\s+)#.*$', '', v).strip()


def value(raw):
    v = scalar(raw)
    return int(v) if re.fullmatch(r'[1-9][0-9]*', v) else None


def parse(text):
    """-> {job: {'line': n, 'timeout': (n, raw) or None,
                 'steps': [[name, line, (n, raw) or None, [body lines]]]}}"""
    jobs, job, in_jobs, steps_ind, step = {}, None, False, None, None
    for i, l in enumerate(text.split('\n'), 1):
        if step is not None:
            step[3].append(l)
        if not l.strip() or l.lstrip().startswith('#'):
            continue
        ind = len(l) - len(l.lstrip(' '))
        if ind == 0:
            in_jobs = l.rstrip() == 'jobs:'
            job, step = None, None
            continue
        if not in_jobs:
            continue
        m = re.match(r'^  ([A-Za-z0-9_-]+):\s*(#.*)?$', l)
        if m:
            job = jobs[m.group(1)] = {'line': i, 'timeout': None, 'steps': []}
            steps_ind, step = None, None
            continue
        if job is None:
            continue
        sm = STEP.match(l)
        if ind == 4 and not (sm and steps_ind is not None):   # a job key (a step list may sit at 4 too)
            steps_ind, step = None, None
            if l.strip() == 'steps:':
                steps_ind = -1
        if steps_ind is not None and sm and (steps_ind == -1 or len(sm.group(1)) == steps_ind):
            steps_ind = len(sm.group(1))
            if step is not None:
                step[3].pop()   # this line opens the new step, not the old one's body
            step = ['', i, None, [l]]
            job['steps'].append(step)
        km = KEY.match(l)
        if km:
            if ind == 4 and not sm:
                job['timeout'] = (i, km.group(3))
            elif step is not None and (sm or ind == steps_ind + 2):
                step[2] = (i, km.group(3))
        nm = NAME.match(l)
        if nm and step is not None and (sm or ind == steps_ind + 2) and not step[0]:
            step[0] = scalar(nm.group(1))
    return jobs


def raw_keys(text):
    """timeout-minutes keys anywhere in the file outside comments (rule 0)."""
    n = 0
    for l in text.split('\n'):
        if l.lstrip().startswith('#'):
            continue
        n += len(ANYKEY.findall(re.sub(r'\s#.*$', '', l)))
    return n


def warn_check(step, limit):
    """rule 4 -> None when the tripwire is in place, else what is wrong."""
    body = [l.strip() for l in step[3]]
    code = [l for l in body if l and not l.startswith('#')]
    exits = [k for k, l in enumerate(code) if l == 'exit 0']
    if not exits:
        return 'has no final `exit 0`'
    resets = [l for l in code if RESET.search(l)]
    if resets:
        return 'changes $SECONDS, so the warning no longer measures the step (%s)' % resets[0][:60]
    hits = [k for k, l in enumerate(code) if WARN.match(l)]
    if len(hits) != 1:
        return 'has %d `if [ "$SECONDS" -ge N ]; then echo "::warning ..."; fi` lines, want 1' % len(hits)
    if hits[0] != exits[-1] - 1:
        return 'warning is not the last command before the final `exit 0`'
    n = int(WARN.match(code[hits[0]]).group(1))
    if limit is not None and n > (limit - WARN_ROOM) * 60:
        return 'warns at %d s, past (timeout-minutes %d - %d) * 60 = %d' % (n, limit, WARN_ROOM, (limit - WARN_ROOM) * 60)
    return None


def check(wdir):
    bad, seen = [], 0
    files = sorted(f for f in os.listdir(wdir) if f.endswith(('.yml', '.yaml')))
    if 'ci.yml' not in files:
        return ['FAIL: %s has no ci.yml' % wdir], 0
    for f in files:
        text = open(os.path.join(wdir, f), encoding='utf-8').read()
        jobs = parse(text)
        parsed = 0
        for jn, j in jobs.items():
            jt = None
            if j['timeout']:
                parsed += 1
                jt = value(j['timeout'][1])
                if jt is None:
                    bad.append('FAIL: %s:%d job %s timeout-minutes %r is not a positive integer'
                               % (f, j['timeout'][0], jn, j['timeout'][1]))
            for sname, sline, st, _ in j['steps']:
                if not st:
                    continue
                parsed += 1
                sv = value(st[1])
                if sv is None:
                    bad.append('FAIL: %s:%d step "%s" timeout-minutes %r is not a positive integer'
                               % (f, st[0], sname, st[1]))
                elif jt is not None and jt < sv + JOB_SLACK:
                    bad.append('FAIL: %s:%d job %s timeout-minutes %d < step "%s" %d + %d: the job limit fires first'
                               % (f, j['timeout'][0], jn, jt, sname, sv, JOB_SLACK))
        seen += parsed
        nraw = raw_keys(text)
        if nraw != parsed:
            bad.append('FAIL: %s has %d timeout-minutes keys but the checker read %d: a form it does not parse '
                       '(2-space job keys, 4-space job settings, block steps)' % (f, nraw, parsed))
        if f == 'ci.yml':
            j = jobs.get(ARM64_JOB)
            hits = [s for s in (j['steps'] if j else []) if s[0].startswith(ARM64_STEP)]
            if not j:
                bad.append('FAIL: ci.yml has no job %s' % ARM64_JOB)
            elif len(hits) != 1:
                bad.append('FAIL: ci.yml job %s has %d steps named "%s ...", want 1' % (ARM64_JOB, len(hits), ARM64_STEP))
            else:
                s = hits[0]
                lim = value(s[2][1]) if s[2] else None
                if not s[2]:
                    bad.append('FAIL: ci.yml:%d step "%s" has no timeout-minutes' % (s[1], s[0]))
                elif lim is not None and lim < ARM64_FLOOR:
                    bad.append('FAIL: ci.yml:%d step "%s" timeout-minutes %d < %d (#755: N2 runners need ~36.5 min)'
                               % (s[2][0], s[0], lim, ARM64_FLOOR))
                why = warn_check(s, lim)
                if why:
                    bad.append('FAIL: ci.yml:%d step "%s" %s (#755 tripwire)' % (s[1], s[0], why))
    return bad, seen


if __name__ == '__main__':
    if len(sys.argv) != 2:
        print('usage: ci_timeout_check.py WORKFLOW_DIR')
        sys.exit(2)
    bad, seen = check(sys.argv[1])
    for b in bad:
        print(b)
    if not bad:
        print('ok %d' % seen)
    sys.exit(1 if bad else 0)
