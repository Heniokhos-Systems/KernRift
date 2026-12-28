#!/usr/bin/env python3
"""ci_timeout_check.py WORKFLOW_DIR -- the workflows' timeout-minutes leave real margin (#755).

Exit 0 and print "ok N" (N = timeouts read) when every rule holds; else print one
"FAIL: ..." line per broken rule and exit 1.

Rules, for every .yml/.yaml file in WORKFLOW_DIR:
  1. Every timeout-minutes (job or step) is a positive integer literal. An
     expression or a typo would make the rules below unreadable, so it fails.
  2. A job with its own timeout-minutes J gives each of its steps' limits S
     room: J >= S + JOB_SLACK. Otherwise the job limit fires first: the step's
     continue-on-error never applies and the log just ends ("The job has
     exceeded the maximum execution time"). JOB_SLACK covers the job's other
     steps (setup, checkout, artifact up/downloads, apt installs): up to 2.0 min
     measured on the Linux ARM64 job over 52 runs (2026-12-21..28).
  3. ci.yml's Linux ARM64 job (build-test-linux-arm64) has a step named
     "Self-compile + tests ..." whose timeout-minutes is at least ARM64_FLOOR.
     #755: that step took 20-28 min on Neoverse-V3 runners (CPU part 0xd84) and
     30-35 min on Neoverse-N2 runners (0xd49); the old 35 cut five N2 runs off
     with no failing row (runs 51427603173, 51548959179, 52225122342,
     52256784100, 52282067016). One of them reached its last row 1.7 min later
     than the passing rerun of the same tree, so ~36.5 min was needed.
     ARM64_FLOOR = 60 is ~1.65x that.
"""
import os
import re
import sys

JOB_SLACK = 5
ARM64_FLOOR = 60
ARM64_JOB = 'build-test-linux-arm64'
ARM64_STEP = 'Self-compile + tests'

KEY = re.compile(r'^(\s*)(- )?timeout-minutes:\s*(.*?)\s*$')
STEP = re.compile(r'^(\s*)- ')
NAME = re.compile(r'^\s*(?:- )?name:\s*(.*?)\s*$')


def value(raw):
    v = re.sub(r'\s+#.*$', '', raw).strip()
    if len(v) >= 2 and v[0] == v[-1] and v[0] in '"\'':
        v = v[1:-1]
    return int(v) if re.fullmatch(r'[1-9][0-9]*', v) else None


def parse(text):
    """-> {job: {'line': n, 'timeout': (n, raw) or None, 'steps': [[name, line, (n, raw) or None]]}}"""
    jobs, job, in_jobs, steps_ind, step = {}, None, False, None, None
    for i, l in enumerate(text.split('\n'), 1):
        if not l.strip() or l.lstrip().startswith('#'):
            continue
        ind = len(l) - len(l.lstrip(' '))
        if ind == 0:
            in_jobs = l.rstrip() == 'jobs:'
            job = None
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
            step = ['', i, None]
            job['steps'].append(step)
        km = KEY.match(l)
        if km:
            if ind == 4 and not sm:
                job['timeout'] = (i, km.group(3))
            elif step is not None and (sm or ind == steps_ind + 2):
                step[2] = (i, km.group(3))
        nm = NAME.match(l)
        if nm and step is not None and (sm or ind == steps_ind + 2) and not step[0]:
            step[0] = nm.group(1)
    return jobs


def check(wdir):
    bad, seen = [], 0
    files = sorted(f for f in os.listdir(wdir) if f.endswith(('.yml', '.yaml')))
    if 'ci.yml' not in files:
        return ['FAIL: %s has no ci.yml' % wdir], 0
    for f in files:
        jobs = parse(open(os.path.join(wdir, f), encoding='utf-8').read())
        for jn, j in jobs.items():
            jt = None
            if j['timeout']:
                seen += 1
                jt = value(j['timeout'][1])
                if jt is None:
                    bad.append('FAIL: %s:%d job %s timeout-minutes %r is not a positive integer'
                               % (f, j['timeout'][0], jn, j['timeout'][1]))
            for sname, sline, st in j['steps']:
                if not st:
                    continue
                seen += 1
                sv = value(st[1])
                if sv is None:
                    bad.append('FAIL: %s:%d step "%s" timeout-minutes %r is not a positive integer'
                               % (f, st[0], sname, st[1]))
                elif jt is not None and jt < sv + JOB_SLACK:
                    bad.append('FAIL: %s:%d job %s timeout-minutes %d < step "%s" %d + %d: the job limit fires first'
                               % (f, j['timeout'][0], jn, jt, sname, sv, JOB_SLACK))
        if f == 'ci.yml':
            j = jobs.get(ARM64_JOB)
            hits = [s for s in (j['steps'] if j else []) if s[0].startswith(ARM64_STEP)]
            if not j:
                bad.append('FAIL: ci.yml has no job %s' % ARM64_JOB)
            elif len(hits) != 1:
                bad.append('FAIL: ci.yml job %s has %d steps named "%s ...", want 1' % (ARM64_JOB, len(hits), ARM64_STEP))
            elif not hits[0][2]:
                bad.append('FAIL: ci.yml:%d step "%s" has no timeout-minutes' % (hits[0][1], hits[0][0]))
            elif value(hits[0][2][1]) is not None and value(hits[0][2][1]) < ARM64_FLOOR:
                bad.append('FAIL: ci.yml:%d step "%s" timeout-minutes %d < %d (#755: N2 runners need ~36.5 min)'
                           % (hits[0][2][0], hits[0][0], value(hits[0][2][1]), ARM64_FLOOR))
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
