#!/usr/bin/env python3
"""ir_syscall_raw_nums.py -- the numbers that reach syscall_raw, read from `krc --emit=ir` (L2b).

A syscall_raw call takes its number from a register, so no decoder of the binary can say which
syscall a site makes: the number is computed in KernRift (std/time.kr, the tutorial pager's nr_*()
helpers, runner.kr's kx_nr, format_apk.kr's apk_nr). This reads the IR dump instead and runs a small
constant pass over it:

  * a value is a set of constants (at most 64) or "unknown";
  * const, copy, copy param[i], add, sub, and, or, xor, mul, shl, shr and the cmp_* ops are evaluated
    on the sets; everything else (load, static_load, ...) is unknown. Only the registers defined more
    than once (the named variables: the IR is not SSA) are carried along the edges; a value that
    keeps changing at a block joined into more than 4 times goes unknown (loops end);
  * `br_cond vC, bbT, bbE` follows only bbT when every value of vC is non-zero and only bbE when every
    value is zero -- so the literal get_target_os() / get_arch_id() compares the compiler leaves in a
    slice prune the other OSes' arms;
  * `vD = call @N name` evaluates name's `ret` values with its params bound to the `arg`s before the
    call, memoised, when name has a syscall_raw site or calls one that has (a function of more than
    2000 instructions is evaluated once, with unknown params) or is small (at most 1000
    instructions, small callees only); any other call's value is unknown. Recursion and a depth
    over 12 give unknown. On a 32-bit target `ret2 lo, hi` returns a pair and `extract_rdx` after a
    call reads its high word;
  * the program starts at main and at every function a --src file takes the address of
    (fn_addr("NAME")); a dump without main starts at every function nothing calls;
  * a builtin exit (`syscall #60` / `syscall #231`) ends the path: the IR does not mark exit()
    noreturn, so a guard like `if !have_mmap() { exit(1) }` would otherwise fall through;
  * a syscall_raw site's number is the union over every evaluation that reaches it. A site nothing
    reaches is listed as `unreached` (its call was in an arm pruned for this target) and not judged.

It needs the dump format with both br_cond targets and the callee name (`br_cond vC, bbT, bbE`,
`call @N name`): an older dump is refused with exit 2, never passed.

Usage:
    ir_syscall_raw_nums.py --table FILE --os darwin --arch x86_64|arm64 [--src FILE]... DUMP...
    ir_syscall_raw_nums.py --table FILE --os linux --arch x86_64|arm64|arm32|x86 [--src FILE]... DUMP...
    ir_syscall_raw_nums.py --selftest

Every resolved number must be a table entry of kind bsd or mach (darwin) or a number in the arch's
column (linux). On darwin x86_64 a BSD number carries the class bit 0x2000000 and a Mach trap
0x1000000; on arm64 a BSD number has no class bit and a Mach trap is negative. When --src names the
.kr files the dumps were built from, a site's function is looked up there and the entry's used-by
must name one of the files that define a function of that name (or `any`). A site whose number is
unknown, or a number not in the table, must be on an `allow` line for its function. The count of
resolved sites must reach the `floor` line for the arch. Output: one line per site, then
`sites=N resolved=N allowed=N unreached=N bad=N floor=N`; exit 1 when bad > 0 or the floor is not
met, 2 on a usage, table or dump-format error.

Table lines (both files; a line starting with `#` is a comment):
    darwin:  NAME NUMBER KIND USED-BY PINNED-BY          KIND = bsd | mach | flag | errno
    linux:   NAME X86_64 ARM64 ARM32 X86 USED-BY PINNED-BY   (`-` = no entry for that arch)
    allow [ARCH,...:]FUNCTION unresolved|N[,N...] REASON...   (N as the dump prints it;
                                          with ARCHs, only for those columns / arches)
    floor ARCH N
    trap ARCH N[,N...] REASON            (darwin; read by macho_trap_numbers.py, skipped here)
"""
import os
import re
import sys

MASK = (1 << 64) - 1
CAP = 64
DEPTH = 12
NORETURN = ('#60', '#231')                  # IR_SYSCALL exit and exit_group never return
SMALL = 1000                                     # instructions: a return value worth computing
WIDEN = 4                                        # joins into one block before a changing value goes unknown
BIG = 2000                                       # instructions: evaluated once, unknown params
UNK = None                                       # the unknown value


class Bad(Exception):
    pass


# ---------------------------------------------------------------------------------------- tables
def load_table(path, osname):
    nums, allow, floor = {}, {}, {}
    for ln, line in enumerate(open(path, encoding='utf-8'), 1):
        f = [] if line.lstrip().startswith('#') else line.split()
        if not f:
            continue
        if f[0] == 'allow':
            if len(f) < 4:
                raise Bad('%s:%d: allow FUNCTION unresolved|N[,N] REASON' % (path, ln))
            spec = 'unresolved' if f[2] == 'unresolved' else {int(x, 0) for x in f[2].split(',')}
            archs, fn = (f[1].split(':', 1)[0].split(','), f[1].split(':', 1)[1]) if ':' in f[1] else (None, f[1])
            allow.setdefault(fn, []).append((archs, spec))
            continue
        if f[0] == 'trap':                       # macho_trap_numbers.py's (inline-asm traps)
            if len(f) < 4:
                raise Bad('%s:%d: trap ARCH N[,N] REASON' % (path, ln))
            continue
        if f[0] == 'floor':
            if len(f) != 3:
                raise Bad('%s:%d: floor ARCH N' % (path, ln))
            floor[f[1]] = int(f[2])
            continue
        if osname == 'darwin':
            if len(f) != 5 or f[2] not in ('bsd', 'mach', 'flag', 'errno'):
                raise Bad('%s:%d: NAME NUMBER KIND USED-BY PINNED-BY' % (path, ln))
            nums.setdefault(f[0], []).append((f[2], int(f[1], 0), f[3].split(',')))
        else:
            if len(f) != 7:
                raise Bad('%s:%d: NAME X86_64 ARM64 ARM32 X86 USED-BY PINNED-BY' % (path, ln))
            for col, v in zip(('x86_64', 'arm64', 'arm32', 'x86'), f[1:5]):
                if v != '-':
                    nums.setdefault(f[0], []).append((col, int(v, 0), f[5].split(',')))
    return nums, allow, floor


def wanted(nums, osname, arch):
    """{encoded number: [(name, used-by)]} for this OS and arch."""
    out = {}
    for name, ents in nums.items():
        for kind, n, used in ents:
            if osname == 'darwin':
                if kind == 'bsd':
                    enc = (0x2000000 | n) if arch == 'x86_64' else n
                elif kind == 'mach':
                    enc = (0x1000000 | n) if arch == 'x86_64' else (-n) & MASK
                else:
                    continue
            else:
                if kind != arch:
                    continue
                enc = n
            out.setdefault(enc, []).append((name, used))
    return out


# ------------------------------------------------------------------------------------------ dump
INSN = re.compile(r'^    (?:(v\d+) = )?([a-z_0-9]+)(?: (.*))?$')


def parse(text):
    """{function: {block: [(dest, op, operands)]}}, plus refusal of an old dump format."""
    fns, cur, blk = {}, None, None
    for ln, line in enumerate(text.split('\n'), 1):
        if not line.strip():
            continue
        m = re.match(r'^function ([A-Za-z_][A-Za-z0-9_]*):$', line)
        if m:
            cur, blk = {}, None
            fns[m[1]] = cur
            continue
        m = re.match(r'^  bb(\d+):$', line)
        if m and cur is not None:
            blk = int(m[1])
            cur[blk] = []
            continue
        m = INSN.match(line)
        if m and blk is not None:
            dest, op, rest = m[1], m[2], (m[3] or '')
            if op == 'br_cond' and not re.fullmatch(r'v\d+, bb\d+, bb\d+', rest):
                raise Bad('line %d: dump format too old (needs the br_cond else target, C5): %s'
                          % (ln, line.strip()))
            if op == 'call' and not re.fullmatch(r'@\d+ [A-Za-z_][A-Za-z0-9_]*', rest):
                raise Bad('line %d: dump format too old (needs the callee name, C5): %s' % (ln, line.strip()))
            cur[blk].append((dest, op, rest, tuple(re.findall(r'\bv(\d+)\b', rest))))
    if not fns:
        raise Bad('no `function NAME:` in the dump')
    return fns


# -------------------------------------------------------------------------------------- the pass
# A value is a frozenset of constants, or UNK (None). A register with no entry is UNK.
def join(a, b):
    if a is UNK or b is UNK:
        return UNK
    s = a | b
    return UNK if len(s) > CAP else s


BIN = {
    'add': lambda x, y: (x + y) & MASK, 'sub': lambda x, y: (x - y) & MASK,
    'and': lambda x, y: x & y, 'or': lambda x, y: x | y, 'xor': lambda x, y: x ^ y,
    'mul': lambda x, y: (x * y) & MASK,
    'shl': lambda x, y: (x << (y & 63)) & MASK, 'shr': lambda x, y: x >> (y & 63),
    'cmp_eq': lambda x, y: int(x == y), 'cmp_ne': lambda x, y: int(x != y),
    'cmp_lt': lambda x, y: int(x < y), 'cmp_le': lambda x, y: int(x <= y),
    'cmp_gt': lambda x, y: int(x > y), 'cmp_ge': lambda x, y: int(x >= y),
}


def join_env(old, env, widen):
    """(joined state, changed); with widen, a register whose value changes goes to unknown"""
    new, changed = {}, False
    for k in set(old) | set(env):
        j = join(old.get(k), env.get(k)) if k in old and k in env else UNK
        if widen and k in old and old[k] != j:
            j = UNK
        new[k] = j
        if k not in old or old[k] != j:
            changed = True
    return new, changed


class Pass:
    def __init__(self, fns):
        self.fns, self.memo, self.sites, self.stack = fns, {}, {}, []
        self.calls, self.size, has = {}, {}, set()
        for fn, blocks in fns.items():
            self.calls[fn] = {rest.split()[1] for ins in blocks.values() for _, op, rest, _ in ins if op == 'call'}
            self.size[fn] = sum(len(ins) for ins in blocks.values())
            if any(op == 'syscall_raw' for ins in blocks.values() for _, op, _, _ in ins):
                has.add(fn)
        # relevant: has a syscall_raw site or calls (transitively) a function that has one
        self.relevant, grew = set(has), True
        while grew:
            grew = False
            for fn, cs in self.calls.items():
                if fn not in self.relevant and cs & self.relevant:
                    self.relevant.add(fn)
                    grew = True
        self.small_memo = {}
        # Registers with more than one definition are the named variables (the IR is not SSA): only
        # they are carried along the edges. A register defined once is kept per evaluation, its value
        # joined over every time its definition runs.
        self.multi = {}
        for fn, blocks in fns.items():
            cnt = {}
            for ins in blocks.values():
                for dest, _, _, _ in ins:
                    if dest is not None and dest != 'v0':
                        cnt[dest[1:]] = cnt.get(dest[1:], 0) + 1
            self.multi[fn] = {r for r, c in cnt.items() if c > 1}

    def small(self, fn, seen=()):
        """a function whose return value is worth computing: few instructions, only small callees"""
        if fn in self.small_memo:
            return self.small_memo[fn]
        if fn not in self.fns or fn in seen or self.size[fn] > SMALL:
            return False
        r = all(self.small(c, seen + (fn,)) for c in self.calls[fn])
        self.small_memo[fn] = r
        return r

    def callee_params(self, name, args):
        """the params a call is evaluated with, or None when it is not evaluated (result unknown).
        Calls into a relevant function are always followed (its sites need the context); a large one
        is evaluated once, with unknown params. A small function is followed for its return value."""
        n = (max(args) + 1) if args else 0
        p = tuple(args.get(i, UNK) for i in range(n))
        if name in self.relevant:
            return p if self.size.get(name, 0) <= BIG else ()
        if self.small(name):
            return p
        return None

    def run(self, fn, params):
        """(lo, hi): the values fn returns with these params (a tuple of values); hi is the high word
        a 32-bit target's ret2 returns (extract_rdx reads it after the call), unknown elsewhere"""
        key = (fn, params)
        if key in self.memo:
            return self.memo[key]
        if fn not in self.fns or fn in self.stack or len(self.stack) >= DEPTH:
            return (UNK, UNK)
        self.stack.append(fn)
        r = self.body(fn, params)
        self.stack.pop()
        self.memo[key] = r
        return r

    def block(self, fn, b, env, single, params, sites):
        """run block b over env (the multi-def registers, changed in place) and single (the others);
        (successors, returned value or 'none')"""
        args, multi, last_hi = {}, self.multi[fn], UNK

        def val(r):
            if r == '0':
                return UNK
            return env.get(r, UNK) if r in multi else single.get(r, UNK)
        for idx, (dest, op, rest, rs) in enumerate(self.fns[fn][b]):
            v = UNK
            if op == 'const':
                v = frozenset([int(rest) & MASK])
            elif op == 'copy':
                m = re.fullmatch(r'param\[(\d+)\]', rest)
                if m:
                    i = int(m[1])
                    v = params[i] if i < len(params) else UNK
                elif rs:
                    v = val(rs[0])
            elif op in BIN and len(rs) == 2:
                x, y = val(rs[0]), val(rs[1])
                if x is not UNK and y is not UNK and len(x) * len(y) <= CAP * CAP:
                    s = frozenset(BIN[op](i, j) for i in x for j in y)
                    v = s if len(s) <= CAP else UNK
            elif op == 'arg':
                m = re.fullmatch(r'v(\d+) \[(\d+)\]', rest)
                if m:
                    args[int(m[2])] = val(m[1])
            elif op == 'call':
                name = rest.split()[1]
                p = self.callee_params(name, args)
                v, last_hi = (UNK, UNK) if p is None else self.run(name, p)
                args = {}
            elif op == 'extract_rdx':
                v = last_hi
            elif op == 'syscall_raw':
                k = (b, idx)
                sites[k] = join(sites[k], val(rs[0]) if rs else UNK) if k in sites else (val(rs[0]) if rs else UNK)
                args = {}
            elif op == 'syscall':
                if rest.strip() in NORETURN:
                    return [], 'none'                # exit / exit_group: the path ends here
                args = {}
            elif op == 'ret':
                return [], ((val(rs[0]) if rs else UNK), UNK)
            elif op == 'ret2':
                # a 32-bit target returns a 64-bit value as lo, hi
                return [], (val(rs[0]) if rs else UNK, val(rs[1]) if len(rs) > 1 else UNK)
            elif op == 'ret_void':
                return [], 'none'
            elif op == 'br':
                return [int(rest[2:])], 'none'
            elif op == 'br_cond':
                m = re.fullmatch(r'v(\d+), bb(\d+), bb(\d+)', rest)
                c, t, e = val(m[1]), int(m[2]), int(m[3])
                if c is not UNK and all(x != 0 for x in c):
                    return [t], 'none'
                if c is not UNK and all(x == 0 for x in c):
                    return [e], 'none'
                return [t, e], 'none'
            if dest is not None and dest != 'v0':
                r = dest[1:]
                if r in multi:
                    env[r] = v
                else:
                    single[r] = join(single[r], v) if r in single else v
        return [], 'none'

    def body(self, fn, params):
        blocks = self.fns[fn]
        if not blocks:
            return (UNK, UNK)
        entry = min(blocks)
        state = {entry: {}}
        work, lo, hi, sites, steps, single, visits = [entry], frozenset(), frozenset(), {}, 0, {}, {}
        while work:
            steps += 1
            if steps > 50000:
                lo = hi = UNK
                break
            b = work.pop()
            env = dict(state[b])
            succ, rv = self.block(fn, b, env, single, params, sites)
            if rv != 'none':
                lo = join(lo, rv[0]) if lo is not UNK else UNK
                hi = join(hi, rv[1]) if hi is not UNK else UNK
            for s in succ:
                if s not in blocks:
                    continue
                if s not in state:
                    state[s] = dict(env)
                    work.append(s)
                    continue
                visits[s] = visits.get(s, 0) + 1
                new, changed = join_env(state[s], env, visits[s] > WIDEN)
                if changed:
                    state[s] = new
                    work.append(s)
        for k, v in sites.items():
            key = (fn, k)
            self.sites[key] = join(self.sites[key], v) if key in self.sites else v
        return (lo, hi)


def callers(fns):
    called = set()
    for blocks in fns.values():
        for insns in blocks.values():
            for _, op, rest, _ in insns:
                if op == 'call':
                    called.add(rest.split()[1])
    return called


def analyse(fns, addressed=()):
    """{(function, (block, index)): set of numbers or UNK} for every syscall_raw site reached.
    The program starts at main and at every function whose address it takes (fn_addr("NAME") in
    the sources: a handler or thread entry). A dump with no main (the selftest's) starts at every
    function nothing calls. A function the dump does not call is not a start otherwise: the call
    to it was in an arm the compiler pruned for this target (darwin_nums.kr's dn_run on Linux)."""
    p = Pass(fns)
    called = callers(fns)
    for fn in fns:
        start = fn == 'main' or fn in addressed if 'main' in fns else fn not in called
        if start and fn in p.relevant:
            p.run(fn, ())
    # a site no live path reaches is listed as unreached: it is in the binary but nothing runs it
    for fn, blocks in fns.items():
        for b, insns in blocks.items():
            for i, (_, op, _, _) in enumerate(insns):
                if op == 'syscall_raw' and (fn, (b, i)) not in p.sites:
                    p.sites[(fn, (b, i))] = 'unreached'
    return p.sites


# ------------------------------------------------------------------------------------ the check
def src_files_of(paths):
    """({function: {files defining it}}, {functions whose address a source takes})"""
    where, addressed = {}, set()
    for path in paths:
        for line in open(path, encoding='utf-8', errors='replace'):
            m = re.match(r'^\s*(?:pub\s+)?(?:@\w+(?:\([^)]*\))?\s+)*fn\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(', line)
            if m:
                where.setdefault(m[1], set()).add(os.path.basename(path))
            addressed.update(re.findall(r'fn_addr\(\s*"([A-Za-z_][A-Za-z0-9_]*)"', line))
    return where, addressed


def check(dumps, nums, allow, floor, osname, arch, srcmap, out):
    """dumps: [(label, fns)], each analysed on its own (two programs both have a main)."""
    want = wanted(nums, osname, arch)
    where, addressed = srcmap
    sites = {}
    for label, fns in dumps:
        for (fn, k), v in analyse(fns, addressed).items():
            sites[(label, fn, k)] = v
    n_res = n_allow = n_bad = n_unr = 0
    for (label, fn, (b, i)), v in sorted(sites.items()):
        specs = [sp for archs, sp in allow.get(fn, []) if archs is None or arch in archs]
        tag = '%s:%s bb%d #%d' % (label, fn, b, i)
        if v == 'unreached':
            n_unr += 1
            out.append('unreached %s' % tag)
            continue
        if v is UNK or not v:
            if 'unresolved' in specs:
                n_allow += 1
                out.append('allowed  %s unresolved' % tag)
            else:
                n_bad += 1
                out.append('BAD      %s: number not resolved, and no `allow %s unresolved` line' % (tag, fn))
            continue
        n_res += 1
        bad = []
        for n in sorted(v):
            ok_allow = any(isinstance(s, set) and n in s for s in specs)
            if n in want:
                f = where.get(fn)
                if f is None or any('any' in u or f & set(u) for _, u in want[n]):
                    continue
                if ok_allow:
                    continue
                bad.append('%d is %s, used-by %s, not %s' % (n, want[n][0][0], ','.join(want[n][0][1]), ','.join(sorted(f))))
            elif ok_allow:
                continue
            else:
                bad.append('%d (%#x) is not in the %s %s table' % (n, n, osname, arch))
        if bad:
            n_bad += 1
            out.append('BAD      %s: %s' % (tag, '; '.join(bad)))
        else:
            out.append('ok       %s %s' % (tag, ','.join(str(n) for n in sorted(v))))
    fl = floor.get(arch)
    out.append('sites=%d resolved=%d allowed=%d unreached=%d bad=%d floor=%s'
               % (len(sites), n_res, n_allow, n_unr, n_bad, fl))
    if fl is None or n_res < fl:
        out.append('BAD      %d resolved sites, floor %s' % (n_res, fl))
        n_bad += 1
    return n_bad


# --------------------------------------------------------------------------------------- selftest
def selftest():
    darwin = {'exit': [('bsd', 1, ['any'])], 'open': [('bsd', 5, ['pager.kr'])],
              'trap89': [('mach', 89, ['any'])]}
    pick = ('function nr:\n  bb0:\n    v1 = copy param[0]\n    v2 = const 1\n    v3 = const 1\n'
            '    v4 = cmp_eq v2, v3\n    br_cond v4, bb1, bb2\n  bb1:\n    v0 = ret v1\n'
            '  bb2:\n    v5 = const 257\n    v0 = ret v5\n')
    main = ('function main:\n  bb0:\n    v1 = const 5\n    arg v1 [0]\n    v2 = call @9 nr\n'
            '    v3 = const 33554432\n    v4 = or v2, v3\n    v5 = syscall_raw v4, v0\n    ret_void\n')
    n = 0

    def case(name, text, arch, want_bad, allow=None, floor=1, where=None, osname='darwin', nums=None,
             addressed=()):
        nonlocal n
        out = []
        bad = check([('t', parse(text))], nums or darwin, allow or {}, {arch: floor}, osname, arch, (where or {}, addressed), out)
        if (bad > 0) != want_bad:
            raise Bad('selftest %s: bad=%d\n  %s' % (name, bad, '\n  '.join(out)))
        n += 1

    case('call_and_fold_x86', pick + main, 'x86_64', False)
    case('arm64_needs_no_class', pick + main, 'arm64', True)          # 0x2000005 is no arm64 number
    case('fold_else_arm', pick.replace('v3 = const 1', 'v3 = const 2') + main, 'x86_64', True)  # 257
    case('allow_number', pick.replace('v3 = const 1', 'v3 = const 2') + main, 'x86_64', False,
         allow={'main': [(None, {0x2000000 | 257})]})
    unres = 'function f:\n  bb0:\n    v1 = load v2, v0\n    v3 = syscall_raw v1, v0\n    ret_void\n'
    case('unresolved_red', unres, 'x86_64', True, floor=0)
    case('unresolved_allowed', unres, 'x86_64', False, floor=0, allow={'f': [(None, 'unresolved')]})
    case('floor', pick + main, 'x86_64', True, floor=2)
    case('used_by_red', pick + main, 'x86_64', True, where={'main': {'time.kr'}})
    case('used_by_ok', pick + main, 'x86_64', False, where={'main': {'pager.kr', 'x.kr'}})
    mach = 'function m:\n  bb0:\n    v1 = const 18446744073709551527\n    v2 = syscall_raw v1, v0\n    ret_void\n'
    case('mach_negative_arm64', mach, 'arm64', False)
    case('mach_negative_not_x86', mach, 'x86_64', True)
    loop = ('function l:\n  bb0:\n    v1 = const 0\n    v2 = copy v1\n    br bb1\n  bb1:\n'
            '    v3 = const 1\n    v4 = add v2, v3\n    v2 = copy v4\n    v5 = load v9, v0\n'
            '    br_cond v5, bb1, bb2\n  bb2:\n    v6 = syscall_raw v2, v0\n    ret_void\n')
    case('loop_goes_unknown', loop, 'x86_64', True, floor=0)
    guard = ('function g:\n  bb0:\n    v1 = const 1\n    br_cond v1, bb1, bb2\n  bb1:\n'
             '    v2 = const 1\n    arg v2 [0]\n    v3 = syscall #231\n    br bb2\n  bb2:\n'
             '    v4 = const 999\n    v5 = syscall_raw v4, v0\n    ret_void\n')
    case('exit_ends_the_path', guard, 'x86_64', False, floor=0)
    case('no_exit_falls_through', guard.replace('#231', '#1'), 'x86_64', True, floor=0)
    stray = 'function dead:\n  bb0:\n    v1 = const 999\n    v2 = syscall_raw v1, v0\n    ret_void\n'
    case('uncalled_is_unreached', pick + main + stray, 'x86_64', False)      # its call was pruned
    case('fn_addr_is_a_start', pick + main + stray, 'x86_64', True, addressed={'dead'})
    linux = {'openat': [('x86_64', 257, ['any']), ('arm64', 56, ['any'])]}
    lmain = ('function main:\n  bb0:\n    v1 = const 56\n    v2 = syscall_raw v1, v0\n    ret_void\n')
    case('linux_arm64', lmain, 'arm64', False, osname='linux', nums=linux)
    case('linux_x86_64_wrong', lmain, 'x86_64', True, osname='linux', nums=linux)
    for old, what in (('    br_cond v4, bb1\n', 'else target'), ('    v2 = call @9\n', 'callee name')):
        try:
            parse('function f:\n  bb0:\n' + old)
        except Bad as e:
            if 'too old' not in str(e) or what not in str(e):
                raise Bad('selftest old_format: %s' % e)
            n += 1
        else:
            raise Bad('selftest old_format: %r accepted' % old)
    return n


def main():
    a = sys.argv[1:]
    try:
        if a == ['--selftest']:
            print('selftest ok %d' % selftest())
            return
        table = osname = arch = None
        srcs, dumps = [], []
        i = 0
        while i < len(a):
            if a[i] in ('--table', '--os', '--arch', '--src') and i + 1 < len(a):
                v = a[i + 1]
                if a[i] == '--table':
                    table = v
                elif a[i] == '--os':
                    osname = v
                elif a[i] == '--arch':
                    arch = v
                else:
                    srcs.append(v)
                i += 2
            elif a[i].startswith('--'):
                raise Bad('unknown option %s' % a[i])
            else:
                dumps.append(a[i])
                i += 1
        if not table or osname not in ('darwin', 'linux') or not dumps or \
                arch not in (('x86_64', 'arm64') if osname == 'darwin' else ('x86_64', 'arm64', 'arm32', 'x86')):
            sys.exit(__doc__)
        nums, allow, floor = load_table(table, osname)
        parsed = [(os.path.basename(d), parse(open(d, encoding='utf-8', errors='replace').read())) for d in dumps]
        out = []
        bad = check(parsed, nums, allow, floor, osname, arch, src_files_of(srcs), out)
    except (Bad, OSError, ValueError) as e:
        print('ir_syscall_raw_nums: %s' % e, file=sys.stderr)
        sys.exit(2)
    print('\n'.join(out))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
