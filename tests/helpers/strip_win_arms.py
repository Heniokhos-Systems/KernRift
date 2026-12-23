#!/usr/bin/env python3
"""strip_win_arms.py -- remove the Windows x64/arm64 arms of the threads library (FT-L2, P2-L).

Every Windows code arm of std/thread.kr, std/fiber.kr and std/sync.kr has the form

    if get_target_os() == 2 { if get_arch_id() != 15 { ... } }

(the inner arm may stand on its own line inside a multi-line outer arm). This tool removes the inner
`if get_arch_id() != 15 { ... }` arms, so a non-Windows image built from the stripped tree shows what the
library costs OUTSIDE its Windows arms. Rules (row strip_win_arms_selftest pins each one):

  - an inner arm is removed from `if get_arch_id() != 15 {` through its matching `}`; everything else on the
    line stays: the spaces on both sides of the removed text and any trailing comment;
  - when the enclosing `if get_target_os() == 2 { ... }` then holds nothing but whitespace and comments, the
    outer arm is removed WHOLE instead, from `if get_target_os() == 2 {` through its matching `}` (what follows
    that `}` on its line stays); an outer arm that keeps another statement stays, with that statement;
  - a line left holding only spaces and a comment stays (comments and line shifts cost no image bytes);
  - it REFUSES (exit 2, a named reason on stderr) an inner arm followed by `else`, an unbalanced brace, a brace
    inside a string or comment that would change an arm's pairing, and an inner arm that is not directly
    inside a `get_target_os() == 2` arm.

  strip_win_arms.py IN OUT          strip one file
  strip_win_arms.py --tree SRC DST  copy the std directory SRC to DST, stripping thread.kr, fiber.kr, sync.kr
  strip_win_arms.py --count FILE    print `arms=<n> shells=<m>` (inner arms removed; outer arms removed whole)
  strip_win_arms.py --selftest      the built-in snippets
"""
import os
import re
import shutil
import sys

INNER = re.compile(r'if\s+get_arch_id\(\)\s*!=\s*15\s*\{')
OUTER = re.compile(r'if\s+get_target_os\(\)\s*==\s*2\s*\{')
FILES = ('thread.kr', 'fiber.kr', 'sync.kr')


class Refuse(Exception):
    pass


def scan(s):
    """code[i] is True for each character of s that is code (not inside a string, char literal or comment)."""
    code = [True] * len(s)
    i, n = 0, len(s)
    while i < n:
        c = s[i]
        if c == '/' and s.startswith('//', i):
            j = s.find('\n', i)
            j = n if j < 0 else j
            for k in range(i, j):
                code[k] = False
            i = j
        elif c == '"':
            j = i + 1
            while j < n and s[j] != '"' and s[j] != '\n':
                j += 2 if s[j] == '\\' else 1
            for k in range(i, min(j + 1, n)):
                code[k] = False
            i = j + 1
        elif c == "'":
            m = re.match(r"'(\\.|[^'\\\n])'", s[i:i + 4])
            if m:
                for k in range(i, i + len(m.group(0))):
                    code[k] = False
                i += len(m.group(0))
            else:
                i += 1
        else:
            i += 1
    return code


def pairs(s, code):
    """{open index: close index} over code braces; Refuse on an unbalanced brace."""
    st, out = [], {}
    for i, c in enumerate(s):
        if not code[i]:
            continue
        if c == '{':
            st.append(i)
        elif c == '}':
            if not st:
                raise Refuse('unbalanced brace: a } at line %d has no {' % (s.count('\n', 0, i) + 1))
            out[st.pop()] = i
    if st:
        raise Refuse('unbalanced brace: the { at line %d is never closed' % (s.count('\n', 0, st[-1]) + 1))
    return out


def naive_close(s, o):
    """The } that a brace count blind to strings and comments would pair with the { at o."""
    d = 0
    for i in range(o, len(s)):
        if s[i] == '{':
            d += 1
        elif s[i] == '}':
            d -= 1
            if d == 0:
                return i
    return -1


def only_blank(s, code, a, b):
    """True when s[a:b] holds only whitespace and comments."""
    return all((not code[i]) or s[i].isspace() for i in range(a, b))


def strip(s):
    """(stripped text, inner arms removed, outer arms removed whole)."""
    code = scan(s)
    pr = pairs(s, code)
    opener = {}                       # { index -> the index of the `if` that opens it, for OUTER/INNER matches
    inners = []
    for rx, kind in ((INNER, 'inner'), (OUTER, 'outer')):
        for m in rx.finditer(s):
            if not code[m.start()]:
                continue
            o = m.end() - 1
            opener[o] = (kind, m.start())
            if kind == 'inner':
                inners.append((m.start(), o))
    # the innermost enclosing code { of every position
    enclosing = {}
    st = []
    events = sorted([(o, 0) for o in pr] + [(c, 1) for c in pr.values()])
    open_at = {}
    for idx, ev in events:
        if ev == 0:
            open_at[idx] = st[-1] if st else None
            st.append(idx)
        else:
            st.pop()
    spans = []                        # (start, end) half-open spans to delete
    outers = {}                       # outer { -> [inner spans]
    for start, o in inners:
        c = pr[o]
        if naive_close(s, o) != c:
            raise Refuse('a brace inside a string or comment changes the pairing of the arm at line %d'
                         % (s.count('\n', 0, start) + 1))
        rest = s[c + 1:]
        if re.match(r'\s*else\b', rest):
            raise Refuse('an inner arm followed by else at line %d' % (s.count('\n', 0, start) + 1))
        enc = open_at.get(o)
        if enc is None or opener.get(enc, ('', 0))[0] != 'outer':
            raise Refuse('an `if get_arch_id() != 15` arm not nested in a `get_target_os() == 2` arm at line %d'
                         % (s.count('\n', 0, start) + 1))
        outers.setdefault(enc, []).append((start, c + 1))
    shells = 0
    for enc, ins in outers.items():
        oc = pr[enc]
        if naive_close(s, enc) != oc:
            raise Refuse('a brace inside a string or comment changes the pairing of the arm at line %d'
                         % (s.count('\n', 0, enc) + 1))
        # the outer body with its inner arms removed
        keep = [True] * len(s)
        for a, b in ins:
            for k in range(a, b):
                keep[k] = False
        body_blank = all((not keep[i]) or (not code[i]) or s[i].isspace() for i in range(enc + 1, oc))
        if body_blank:
            spans.append((opener[enc][1], oc + 1))
            shells += 1
        else:
            spans.extend(ins)
    out, last = [], 0
    for a, b in sorted(spans):
        out.append(s[last:a])
        last = b
    out.append(s[last:])
    return ''.join(out), len(inners), shells


SELFTEST = [
    # (name, input, expected output) -- or (name, input, None, refusal substring)
    ('one-line outer+inner arm with a trailing comment: only the leading spaces and the comment stay',
     'fn f() {\n    if get_target_os() == 2 { if get_arch_id() != 15 { g() } }   // #556: c\n    h()\n}\n',
     'fn f() {\n       // #556: c\n    h()\n}\n'),
    ('multi-line outer arm holding only an inner arm: removed whole',
     'fn f() {\n    if get_target_os() == 2 {\n        if get_arch_id() != 15 {\n            g()\n'
     '            return\n        }\n    }\n    h()\n}\n',
     'fn f() {\n    \n    h()\n}\n'),
    ('outer arm with an own-line inner arm and another statement (as at 718): the inner arm goes, the statement '
     'and its comment stay',
     'fn f(u64 rc) {\n    if get_target_os() == 2 {\n        if get_arch_id() != 15 { exit(rc) }   // W\n'
     '        exit(rc)                              // #556: id 15\n    }\n}\n',
     'fn f(u64 rc) {\n    if get_target_os() == 2 {\n           // W\n'
     '        exit(rc)                              // #556: id 15\n    }\n}\n'),
    ('the same with statements after the inner arm (as at 1176)',
     'fn f() {\n    if get_target_os() == 2 {\n        if get_arch_id() != 15 { t() }   // #556: keeps\n'
     '        atomic_store(st, 2)\n        return\n    }\n}\n',
     'fn f() {\n    if get_target_os() == 2 {\n           // #556: keeps\n'
     '        atomic_store(st, 2)\n        return\n    }\n}\n'),
    ('one-line and multi-line inner arms both stripped; nothing else changes',
     'fn f() {\n    a()\n    if get_target_os() == 2 { if get_arch_id() != 15 { return g() } }\n    b()\n'
     '    if get_target_os() == 2 {\n        if get_arch_id() != 15 {\n            c()\n        }\n'
     '        d()\n    }\n}\n',
     'fn f() {\n    a()\n    \n    b()\n    if get_target_os() == 2 {\n        \n        d()\n    }\n}\n'),
    ('a brace inside a string that does not change the pairing is fine',
     'fn f() {\n    if get_target_os() == 2 { if get_arch_id() != 15 { print_str("{x}") } }\n}\n',
     'fn f() {\n    \n}\n'),
    ('refuse: an inner arm followed by else',
     'fn f() {\n    if get_target_os() == 2 { if get_arch_id() != 15 { g() } else { h() } }\n}\n',
     None, 'followed by else'),
    ('refuse: an unbalanced brace',
     'fn f() {\n    if get_target_os() == 2 { if get_arch_id() != 15 { g() }\n}\n',
     None, 'unbalanced brace'),
    ('refuse: a brace inside a string that changes the pairing',
     'fn f() {\n    if get_target_os() == 2 { if get_arch_id() != 15 { print_str("}") } }\n}\n',
     None, 'changes the pairing'),
    ('refuse: a brace inside a comment that changes the pairing',
     'fn f() {\n    if get_target_os() == 2 {\n        if get_arch_id() != 15 { g() // }\n        }\n    }\n}\n',
     None, 'changes the pairing'),
    ('refuse: an inner arm not nested in a get_target_os() == 2 arm',
     'fn f() {\n    if get_arch_id() != 15 { g() }\n}\n',
     None, 'not nested'),
    ('refuse: an inner arm inside another arm inside the outer arm',
     'fn f() {\n    if get_target_os() == 2 { if x { if get_arch_id() != 15 { g() } } }\n}\n',
     None, 'not nested'),
]


def selftest():
    bad = 0
    for t in SELFTEST:
        name, src, want = t[0], t[1], t[2]
        try:
            got = strip(src)[0]
            if want is None:
                print('FAIL: %s: not refused' % name)
                bad += 1
            elif got != want:
                print('FAIL: %s: got %r, want %r' % (name, got, want))
                bad += 1
            else:
                print('ok: %s' % name)
        except Refuse as e:
            if want is None and t[3] in str(e):
                print('ok: %s (refused: %s)' % (name, e))
            else:
                print('FAIL: %s: refused (%s)' % (name, e))
                bad += 1
    print('selftest: %d/%d' % (len(SELFTEST) - bad, len(SELFTEST)))
    return 1 if bad else 0


def main(argv):
    try:
        if argv[1:] == ['--selftest']:
            return selftest()
        if len(argv) == 3 and argv[1] == '--count':
            _, a, sh = strip(open(argv[2]).read())
            print('arms=%d shells=%d' % (a, sh))
            return 0
        if len(argv) == 4 and argv[1] == '--tree':
            src, dst = argv[2], argv[3]
            if os.path.exists(dst):
                shutil.rmtree(dst)
            shutil.copytree(src, dst)
            for f in FILES:
                p = os.path.join(dst, f)
                if os.path.exists(p):
                    out = strip(open(p).read())[0]
                    open(p, 'w').write(out)
            return 0
        if len(argv) == 3:
            out = strip(open(argv[1]).read())[0]
            open(argv[2], 'w').write(out)
            return 0
    except Refuse as e:
        print('strip_win_arms: refused: %s' % e, file=sys.stderr)
        return 2
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
