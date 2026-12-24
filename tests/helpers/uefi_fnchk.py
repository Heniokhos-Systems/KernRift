#!/usr/bin/env python3
# uefi_fnchk.py -- find every function of a krc --emit=uefi x86_64 image without a listing, and report, for each,
# whether its prologue ends in the --check-stack-align sequence and whether it pushes rsi then rdi (#160, the
# design note's §7.1; rows U1, U6, U8, U10 and the selftest row uefi_fnchk_selftest).
#
#   uefi_fnchk.py [--objdump=X] [--expect=any|none|check] [--naked-marker=HEX] [--fn-bytes] [--frames] [--norm]
#                 <efi> [naked RVA ...]
#   uefi_fnchk.py [--objdump=X] --selftest <krc> <fixture dir> <scratch dir>
#
# The rule (the note's §7.1 top, ported from its reference implementation fnchk.py rev 14):
# - krc's UEFI layout puts .text at file offset == RVA; the functions come first, in source order, then ONE literal
#   pool in first-use order, loaded with the same rip-relative lea as fn_addr.
# - The functions are the PE's AddressOfEntryPoint, every `call rel32` target and every rip-relative `lea` target
#   below the literal pool.
# - A lea target is LITERAL-SHAPED if its first byte is 00 (the empty string) or its bytes are printable ASCII (or
#   tab, CR, LF) up to a NUL. A krc IR function never is; a naked one can be (`push 0` = 6A 00). So the pool starts at
#   the lowest literal-shaped lea target that is not a named naked function and is loaded by a lea lying BELOW it
#   (all code lies below the pool; a lea the linear sweep decodes out of pool data may aim anywhere, e.g. at a 00 byte
#   inside code). The sweep stops there, and a call target in the pool fails the image.
# - A fixture's first-used literal must be a string (a byte array there would be enumerated as a function: closed,
#   never open), and every naked function of a fixture must be named, or an unnamed literal-shaped naked function
#   above every function is taken for the pool start (the selftest pins that hole).
# - Naked functions are named by RVA on the command line (a booted row prints fn_addr(n) - fn_addr("main"); under
#   --emit=uefi main IS the entry, so RVA = that + AddressOfEntryPoint), or by a marker: --naked-marker=004B4E makes
#   every enumerated function that STARTS with B8 ?? 00 4B 4E naked, and every such marker anywhere in .text (pool
#   included) must be an enumerated start. Every named RVA must be an enumerated start.
# - A function's prologue is its leading pushes and `sub $n,%rsp`; it has the check if the next instruction is
#   40 F6 C4 0F 74 02 0F 0B. Every check in .text must be owned that way by an enumerated function (else the
#   enumeration missed one). A BOUNDARY is a non-naked function whose prologue pushes rsi then rdi (hand-written
#   code may push the same pair, so naked functions are reported apart).
# - The one departure from rev 14: a boundary here is any non-naked rsi/rdi pusher, check or not. Rev 14 also
#   required the check, so an image built without --check-stack-align (U1's) could not be judged: it had no
#   boundaries at all. On an image whose naked functions are unnamed, hand-asm pushers count here too: ApexRift's flag
#   image (the note's §7.1 table) gives 38 = rev 14's 30 + the 8 unnamed hand-asm stubs. boundaries_nocheck= in the
#   summary is the part of the boundaries without the check, so rev 14's split reads straight off the output.
# --fn-bytes prints `bytes <rva> <hex>` (a function's bytes up to the next function or the pool); --frames prints
# `frame <rva> push=<regs> pop=<regs> last=<insn>` (the prologue's pushes in order, the pops right before the function's
# last instruction, in order, and that instruction); --norm prints `norm <rva> <insn>` for every instruction with branch
# targets and rip-relative displacements replaced (T, D), so two builds compare "modulo displacements" (U1).
# --expect=check: every non-naked function has the check and no naked one does (U8 (ii), U10); --expect=none: no
# check anywhere in .text (U8 (i)); --expect=any (default): no per-function requirement. Exit 0 when the image is
# consistent, 1 when it is not, 2 on a usage or format error. The last line is machine-readable:
#   uefi_fnchk: functions=N naked=N check=N boundaries=<rva,...|none> boundaries_nocheck=N sidi_naked=N pool=0x..
#   pool_strings=N pool_first_len=N checks=N stray=<rva,...|none> calls_in_pool=<...|none> naked_missing=<...|none>
#   marker_bad=<...|none> verdict=ok|bad
import os, re, struct, subprocess, sys

CHECK = bytes.fromhex('40F6C40F74020F0B')


class FormatError(Exception):
    pass


def text_section(d):
    if len(d) < 0x40 or d[:2] != b'MZ':
        raise FormatError('not an MZ/PE file')
    pe = struct.unpack_from('<I', d, 0x3c)[0]
    if d[pe:pe + 4] != b'PE\0\0':
        raise FormatError('no PE signature')
    nsec = struct.unpack_from('<H', d, pe + 6)[0]
    optsz = struct.unpack_from('<H', d, pe + 20)[0]
    ep = struct.unpack_from('<I', d, pe + 40)[0]
    text = None
    for i in range(nsec):
        o = pe + 24 + optsz + 40 * i
        vsz, va, rsz, raw = struct.unpack_from('<IIII', d, o + 8)
        if d[o:o + 8].rstrip(b'\0') == b'.text':
            text = (va, va + vsz, raw)
    if text is None:
        raise FormatError('no .text section')
    if text[2] != text[0]:
        raise FormatError('.text file offset 0x%x != RVA 0x%x (not krc\'s --emit=uefi layout)' % (text[2], text[0]))
    return ep, text[0], text[1]


def disassemble(objdump, path, va0, va1):
    # --insn-width=15: objdump otherwise wraps an instruction longer than 7 bytes (a REX movaps with a disp32 is 9)
    # onto a continuation line with no mnemonic, which would read as a bogus empty instruction at a false address
    r = subprocess.run([objdump, '-D', '-b', 'binary', '-m', 'i386:x86-64', '--insn-width=15',
                        '--start-address=0x%x' % va0, '--stop-address=0x%x' % va1, path],
                       capture_output=True, text=True)
    ins = []
    for line in r.stdout.split('\n'):
        m = re.match(r'\s*([0-9a-f]+):\s+((?:[0-9a-f]{2} )+)\s*(.*)$', line)
        if m and m.group(3).strip():
            ins.append((int(m.group(1), 16), m.group(3).strip()))
    if not ins:
        raise FormatError('%s produced no disassembly (rc %d): %s' % (objdump, r.returncode, r.stderr.strip()[:200]))
    return ins


def norm_insn(t):
    """An instruction with its branch target and rip-relative displacement replaced, whitespace collapsed."""
    t = re.sub(r'\s+#\s+0x[0-9a-f]+.*$', '', t)
    t = re.sub(r'^(call|jmp|j[a-z]+)\s+0x[0-9a-f]+(\s.*)?$', r'\1 T', t)
    t = re.sub(r'-?0x[0-9a-f]+\(%rip\)', 'D(%rip)', t)
    return re.sub(r'\s+', ' ', t).strip()


def analyse(path, objdump='objdump', naked=(), marker=None, naive_pool=False):
    """The image's functions, per the rule above. naive_pool drops the loaded-from-below condition (rev 13's rule):
    the selftest uses it to prove its trap image really is one."""
    d = open(path, 'rb').read()
    ep, va0, va1 = text_section(d)
    ins = disassemble(objdump, path, va0, va1)
    naked = set(naked)
    tag = bytes.fromhex(marker) if marker else None

    def refs(limit):
        st, ct, src = {ep}, set(), {}
        for a, t in ins:
            if a >= limit:
                break                         # the sweep decodes the literal pool as garbage: ignore it
            m = re.match(r'call\s+0x([0-9a-f]+)$', t)
            if m:
                st.add(int(m.group(1), 16)); ct.add(int(m.group(1), 16))
            m = re.match(r'lea\s+-?0x[0-9a-f]+\(%rip\),%\w+\s+#\s+0x([0-9a-f]+)', t)
            if m:
                st.add(int(m.group(1), 16)); src.setdefault(int(m.group(1), 16), []).append(a)
        return st, ct, src

    def is_str(a):
        i = a
        while i < len(d) and (0x20 <= d[i] < 0x7f or d[i] in (9, 10, 13)):
            i += 1
        return i < len(d) and d[i] == 0       # i == a: the empty string

    def marked(x):
        return tag is not None and d[x] == 0xB8 and d[x + 2:x + 5] == tag

    starts, callt, src = refs(va1)
    # `not marked(x)` is redundant with is_str(x), which rejects a first byte B8 (not literal-shaped): an equivalent
    # mutant, kept as belt and braces for the note's "not a named naked function" wording
    pool = min([x for x in starts if va0 <= x < va1 and x != ep and x not in naked and not marked(x) and is_str(x)
                and (naive_pool or any(a < x for a in src.get(x, [])))] or [va1])
    starts, callt, src = refs(pool)
    cand = [x for x in starts if va0 <= x < va1]
    strs = sorted(x for x in cand if x >= pool)
    starts = sorted(x for x in cand if x < pool)
    calls_in_pool = sorted(s for s in callt if s >= pool)
    marker_bad = []
    if tag is not None:
        hits = [m.start() for m in re.finditer(b'\xb8.' + re.escape(tag), d, re.S) if va0 <= m.start() < va1]
        for h in hits:
            if h in starts:
                naked.add(h)                  # the marker is the naked function's first instruction
            else:
                marker_bad.append(h)
        if not hits:
            marker_bad.append('no marker found')
    missing = sorted(n for n in naked if n not in starts)
    checks = [m.start() for m in re.finditer(re.escape(CHECK), d) if va0 <= m.start() < va1]
    idx = {a: i for i, (a, _) in enumerate(ins)}
    fns, owned = [], set()
    for n, s in enumerate(starts):
        end = starts[n + 1] if n + 1 < len(starts) else pool
        f = {'rva': s, 'end': end, 'naked': s in naked, 'check': False, 'sidi': False, 'insn_start': s in idx,
             'call_target': s in callt}
        if s in idx:
            i, pro = idx[s], []
            while i < len(ins) and (ins[i][1].startswith('push') or
                                    (ins[i][1].startswith('sub    $') and ins[i][1].endswith(',%rsp'))):
                pro.append(ins[i][1]); i += 1
            if i < len(ins) and ins[i][0] in checks:
                f['check'] = True; owned.add(ins[i][0])
            f['sidi'] = any(pro[j] == 'push   %rsi' and pro[j + 1] == 'push   %rdi' for j in range(len(pro) - 1))
            body = [t for a, t in ins[idx[s]:] if a < end]
            f['push'] = [t.split('%')[1] for t in pro if t.startswith('push') and '%' in t]
            f['last'] = re.sub(r'\s+', ' ', body[-1]) if body else ''
            k, pops = len(body) - 2, []
            while k >= 0 and re.match(r'pop\s+%\w+$', body[k]):
                pops.insert(0, body[k].split('%')[1]); k -= 1
            f['pop'] = pops
            f['norm'] = [norm_insn(t) for t in body]
        fns.append(f)
    pool_first_len = None
    if strs:
        e = d.index(b'\0', strs[0])
        pool_first_len = e - strs[0]
    return {'data': d, 'ep': ep, 'text': (va0, va1), 'fns': fns, 'pool': pool, 'strs': strs,
            'pool_first_len': pool_first_len, 'calls_in_pool': calls_in_pool, 'missing': missing,
            'marker_bad': marker_bad, 'checks': checks, 'stray': [c for c in checks if c not in owned]}


def judge(r, expect):
    """(per-function verdict lines, overall ok)"""
    ok, lines = True, []
    for f in r['fns']:
        good = f['insn_start']
        if expect == 'check':
            good = good and (f['check'] != f['naked'])
        elif expect == 'none':
            good = good and not f['check']
        ok = ok and good
        lines.append('0x%x %-6s %-8s %s%s%s' % (
            f['rva'], 'naked' if f['naked'] else 'fn', 'CHECK' if f['check'] else 'no-check',
            'rsi/rdi ' if f['sidi'] else '', '' if f['insn_start'] else 'NOT-AN-INSTRUCTION-START ',
            '' if good else '<-- WRONG'))
    if r['missing'] or r['calls_in_pool'] or r['marker_bad'] or r['stray']:
        ok = False
    if expect == 'none' and r['checks']:
        ok = False
    return lines, ok


def hx(v):
    return ','.join(x if isinstance(x, str) else '0x%x' % x for x in v) or 'none'


def summary(r, ok):
    fns = r['fns']
    return ('uefi_fnchk: functions=%d naked=%d check=%d boundaries=%s boundaries_nocheck=%d sidi_naked=%d pool=0x%x '
            'pool_strings=%d pool_first_len=%s checks=%d stray=%s calls_in_pool=%s naked_missing=%s marker_bad=%s '
            'verdict=%s'
            % (len(fns), sum(f['naked'] for f in fns), sum(f['check'] for f in fns),
               hx([f['rva'] for f in fns if f['sidi'] and not f['naked']]),
               sum(1 for f in fns if f['sidi'] and not f['naked'] and not f['check']),
               sum(1 for f in fns if f['sidi'] and f['naked']), r['pool'], len(r['strs']),
               'none' if r['pool_first_len'] is None else r['pool_first_len'], len(r['checks']), hx(r['stray']),
               hx(r['calls_in_pool']), hx(r['missing']), hx(r['marker_bad']), 'ok' if ok else 'bad'))


# ---------------------------------------------------------------------------------------------------------- selftest

def synth_pe(path, code, entry_off=0):
    """A minimal PE32+ that this tool can read: .text at RVA == file offset 0x1000 holding `code`."""
    hdr = bytearray(0x1000)
    hdr[0:2] = b'MZ'
    struct.pack_into('<I', hdr, 0x3c, 0x40)
    hdr[0x40:0x44] = b'PE\0\0'
    struct.pack_into('<HH', hdr, 0x44, 0x8664, 1)          # Machine, NumberOfSections
    struct.pack_into('<H', hdr, 0x54, 0xF0)                # SizeOfOptionalHeader
    struct.pack_into('<H', hdr, 0x58, 0x20B)               # PE32+ magic
    struct.pack_into('<I', hdr, 0x68, 0x1000 + entry_off)  # AddressOfEntryPoint (pe + 40)
    o = 0x40 + 24 + 0xF0
    hdr[o:o + 8] = b'.text\0\0\0'
    size = (len(code) + 0xFFF) & ~0xFFF
    struct.pack_into('<IIII', hdr, o + 8, size, 0x1000, size, 0x1000)
    open(path, 'wb').write(bytes(hdr) + code + bytes(size - len(code)))


def asm(parts):
    """parts: bytes, ('label', name), ('call', name), ('lea', reg_byte, name). Returns code at RVA 0x1000."""
    for _ in range(2):
        out, labels, fix = bytearray(), {}, []
        for p in parts:
            if isinstance(p, bytes):
                out += p
            elif p[0] == 'label':
                labels[p[1]] = 0x1000 + len(out)
            elif p[0] == 'call':
                out += b'\xe8'; fix.append((len(out), p[1])); out += bytes(4)
            elif p[0] == 'lea':
                out += bytes([0x48, 0x8D, p[1]]); fix.append((len(out), p[2])); out += bytes(4)
        for at, name in fix:
            struct.pack_into('<i', out, at, labels[name] - (0x1000 + at + 4))
    return bytes(out)


def synth_parts(f2_check=True, naked_check=False, stray=False, call_pool=False, marker_in_pool=False):
    chk = CHECK
    f1 = [('label', 'f1'), b'\x41\x57\x56\x57\x55\x48\x83\xec\x08', chk, ('call', 'f2'),
          ('lea', 0x05, 'f3'), ('lea', 0x0D, 'str0'), ('lea', 0x15, 'str1')]
    if call_pool:
        f1 += [('call', 'str1')]
    f1 += [b'\x48\x83\xc4\x08\x5d\x5f\x5e\x41\x5f\xc3']
    f2 = [('label', 'f2'), b'\x53\x48\x83\xec\x10'] + ([chk] if f2_check else []) + \
         [b'\x31\xc0'] + ([chk] if stray else []) + [b'\x48\x83\xc4\x10\x5b\xc3']
    f3 = [('label', 'f3')] + ([chk] if naked_check else []) + [b'\xb8\x01\x00\x4b\x4e\xc3']
    pool = [('label', 'str0'), b'\x00', ('label', 'str1'), b'hi\x00'] + \
           ([b'\xb8\x02\x00\x4b\x4e\x00'] if marker_in_pool else [])
    return f1 + f2 + f3 + pool


class Self:
    def __init__(self):
        self.bad = 0

    def t(self, name, cond, detail=''):
        print('selftest: %s: %s%s' % (name, 'ok' if cond else 'FAIL', '' if cond else ' (%s)' % detail))
        if not cond:
            self.bad += 1


def selftest(objdump, krc, fixdir, scratch):
    S = Self()
    os.makedirs(scratch, exist_ok=True)
    mk = '004B4E'

    # --- synthetic images: the per-function judgement, independent of any compiler
    def syn(name, **kw):
        p = os.path.join(scratch, 'syn_%s.efi' % name)
        synth_pe(p, asm(synth_parts(**kw)))
        return analyse(p, objdump, marker=mk)

    r = syn('good')
    lines, ok = judge(r, 'check')
    S.t('synthetic: 3 functions, f3 naked by marker, checks owned, f1 the one boundary',
        ok and len(r['fns']) == 3 and [f['naked'] for f in r['fns']] == [False, False, True]
        and [f['check'] for f in r['fns']] == [True, True, False]
        and [f['sidi'] for f in r['fns']] == [True, False, False] and r['pool_first_len'] == 0
        and len(r['strs']) == 2, summary(r, ok))
    S.t('synthetic: --expect=none fails an image that has checks', not judge(r, 'none')[1])
    f1 = r['fns'][0]
    S.t('synthetic: --frames: f1 pushes r15, rsi, rdi, rbp and pops them in reverse before its ret; --norm hides targets',
        f1.get('push') == ['r15', 'rsi', 'rdi', 'rbp'] and f1.get('pop') == ['rbp', 'rdi', 'rsi', 'r15']
        and f1.get('last') == 'ret' and 'call T' in f1.get('norm', []) and 'lea D(%rip),%rax' in f1.get('norm', []),
        '%s %s %s' % (f1.get('push'), f1.get('pop'), f1.get('norm')))
    r = syn('nochk', f2_check=False)
    S.t('synthetic: a non-naked function without the check fails --expect=check, passes --expect=any',
        not judge(r, 'check')[1] and judge(r, 'any')[1] and sum('WRONG' in l for l in judge(r, 'check')[0]) == 1)
    r = syn('nakedchk', naked_check=True)
    # the check is now f3's first instruction, so the marker no longer starts it: name f3 by RVA instead
    f3 = [f['rva'] for f in r['fns']][2]
    r = analyse(os.path.join(scratch, 'syn_nakedchk.efi'), objdump, naked=[f3])
    S.t('synthetic: a naked function (named by RVA) with the check fails --expect=check',
        not judge(r, 'check')[1] and r['fns'][2]['naked'] and r['fns'][2]['check'], summary(r, False))
    r = syn('stray', stray=True)
    S.t('synthetic: a check owned by no function fails every mode',
        len(r['stray']) == 1 and not judge(r, 'any')[1] and not judge(r, 'check')[1], summary(r, False))
    r = syn('callpool', call_pool=True)
    S.t('synthetic: a call into the literal pool fails', r['calls_in_pool'] and not judge(r, 'any')[1],
        summary(r, False))
    r = syn('mkpool', marker_in_pool=True)
    S.t('synthetic: a marker outside every function (in the pool) fails', r['marker_bad']
        and not judge(r, 'any')[1], summary(r, False))

    # --- krc-built fixtures: the shapes the note measured (§7.1's table), on whatever compiler the suite tests
    def build(src, out):
        p = os.path.join(scratch, out)
        c = subprocess.run([krc, '--emit=uefi', '--target=none', '--arch=x86_64', os.path.join(fixdir, src), '-o', p],
                           capture_output=True, text=True, timeout=120)
        if c.returncode != 0:
            S.t('build %s' % src, False, (c.stderr or c.stdout).strip()[:300])
            return None
        return p

    p = build('u8n.kr', 'u8n.efi')
    if p:
        d = open(p, 'rb').read()
        r = analyse(p, objdump, marker=mk)
        lines, ok = judge(r, 'none')
        mk_hits = sorted(m.start() for m in re.finditer(b'\xb8.\x00\x4b\x4e', d, re.S)
                         if r['text'][0] <= m.start() < r['text'][1])
        nk = [f['rva'] for f in r['fns'] if f['naked']]
        fn = [f for f in r['fns'] if not f['naked']]
        S.t('u8n: 5 functions, the 2 naked ones exactly the 2 markers, the entry first, no check',
            ok and len(r['fns']) == 5 and nk == mk_hits and len(mk_hits) == 2 and r['fns'][0]['rva'] == r['ep']
            and not r['checks'], summary(r, ok))
        S.t('u8n: the recursive walk survives the inliner as a call rel32 target',
            any(f['call_target'] and f['rva'] != r['ep'] for f in fn), summary(r, ok))
        S.t('u8n: the pool starts at the "" (a lone NUL), then "u8n fixture"',
            r['pool_first_len'] == 0 and len(r['strs']) == 2 and d[r['strs'][1]:r['strs'][1] + 12] == b'u8n fixture\0'
            and r['strs'][1] == r['pool'] + 1, summary(r, ok))
        # review 12 M-2's trap: a decodable `lea` written after the pool, aiming at a 00 byte inside the entry
        tail = d.index(b'u8n fixture\0', r['pool']) + 12
        zero = next((a for a in range(r['fns'][0]['rva'] + 1, r['fns'][0]['end']) if d[a] == 0), None)
        trap = None
        for at in range(tail + 4, tail + 24):
            b = bytearray(d)
            b[at:at + 3] = b'\x48\x8d\x05'
            struct.pack_into('<i', b, at + 3, zero - (at + 7))
            tp = os.path.join(scratch, 'u8n_ba.efi')
            open(tp, 'wb').write(bytes(b))
            if any(a == at and t.startswith('lea') for a, t in disassemble(objdump, tp, *r['text'])):
                trap = tp
                break
        if zero is None or trap is None:
            S.t('u8n_ba: build the trap image', False, 'no 00 byte in the entry or no decodable spot after the pool')
        else:
            rn = analyse(trap, objdump, marker=mk, naive_pool=True)
            rt = analyse(trap, objdump, marker=mk)
            S.t('u8n_ba: the trap is real (rev 13\'s rule cuts the pool inside the entry)',
                rn['pool'] < r['fns'][0]['end'] and len(rn['fns']) < 5, summary(rn, False))
            S.t('u8n_ba: the rule enumerates exactly as u8n.efi',
                [(f['rva'], f['naked']) for f in rt['fns']] == [(f['rva'], f['naked']) for f in r['fns']]
                and rt['pool'] == r['pool'] and judge(rt, 'none')[1], summary(rt, judge(rt, 'none')[1]))

    p = build('pe.kr', 'pe.efi')
    if p:
        r = analyse(p, objdump)
        lines, ok = judge(r, 'none')
        S.t('pe: str_len("") first: 2 functions, the pool starts at the ""',
            ok and len(r['fns']) == 2 and r['pool_first_len'] == 0 and len(r['strs']) == 2, summary(r, ok))

    p = build('lay.kr', 'lay.efi')
    if p:
        d = open(p, 'rb').read()
        stub = d.find(b'\x6a\x00\xb8\x01\x00\x4b\x4e\xc3', 0x1000)
        r = analyse(p, objdump, naked=[stub])
        lines, ok = judge(r, 'none')
        S.t('lay: the push-0 stub named by RVA: 4 functions, 1 naked, the pool starts at the "" above it',
            stub > 0 and ok and len(r['fns']) == 4 and [f['rva'] for f in r['fns'] if f['naked']] == [stub]
            and r['pool'] > stub and r['pool_first_len'] == 0, summary(r, ok))
        r = analyse(p, objdump)
        lines, ok = judge(r, 'none')
        S.t('lay: the stub unnamed is swallowed by the pool (the hole the naming rule closes): 3 functions, exit 0',
            ok and len(r['fns']) == 3 and r['pool'] == stub, summary(r, ok))
        r = analyse(p, objdump, marker=mk)
        S.t('lay: --naked-marker catches the swallowed stub\'s marker (not at its start)',
            r['marker_bad'] == [stub + 2] and not judge(r, 'none')[1], summary(r, False))

    p = build('lay2.kr', 'lay2.efi')
    if p:
        d = open(p, 'rb').read()
        stub = d.find(b'\xb8\x01\x00\x4b\x4e\x6a\x00\x58\xc3', 0x1000)
        r = analyse(p, objdump, marker=mk)
        lines, ok = judge(r, 'none')
        S.t('lay2: the stub starting with its marker: 4 functions, it the 1 naked one',
            stub > 0 and ok and len(r['fns']) == 4 and [f['rva'] for f in r['fns'] if f['naked']] == [stub],
            summary(r, ok))
        r = analyse(p, objdump)
        S.t('lay2: without --naked-marker the stub is an ordinary function (B8 is not literal-shaped)',
            len(r['fns']) == 4 and not any(f['naked'] for f in r['fns']) and not judge(r, 'check')[1],
            summary(r, False))

    print('selftest: %s' % ('PASS' if S.bad == 0 else '%d FAILED' % S.bad))
    return 0 if S.bad == 0 else 1


def main(argv):
    objdump, expect, marker, fn_bytes, pos = 'objdump', 'any', None, False, []
    frames = normp = False
    for a in argv:
        if a.startswith('--objdump='):
            objdump = a.split('=', 1)[1]
        elif a.startswith('--expect='):
            expect = a.split('=', 1)[1]
        elif a.startswith('--naked-marker='):
            marker = a.split('=', 1)[1]
        elif a == '--fn-bytes':
            fn_bytes = True
        elif a == '--frames':
            frames = True
        elif a == '--norm':
            normp = True
        elif a == '--selftest':
            pos.append(a)
        elif a.startswith('--'):
            print('uefi_fnchk: unknown option %s' % a, file=sys.stderr); return 2
        else:
            pos.append(a)
    if pos[:1] == ['--selftest']:
        if len(pos) != 4:
            print('usage: uefi_fnchk.py [--objdump=X] --selftest <krc> <fixture dir> <scratch dir>', file=sys.stderr)
            return 2
        return selftest(objdump, pos[1], pos[2], pos[3])
    if not pos or expect not in ('any', 'none', 'check') or (marker and not re.fullmatch(r'[0-9A-Fa-f]{6}', marker)):
        print(__doc__ or 'usage: see the header of uefi_fnchk.py', file=sys.stderr)
        return 2
    try:
        naked = [int(x, 16) for x in pos[1:]]
        r = analyse(pos[0], objdump, naked=naked, marker=marker)
    except (FormatError, ValueError, OSError) as e:
        print('uefi_fnchk: %s' % e, file=sys.stderr)
        return 2
    lines, ok = judge(r, expect)
    for l in lines:
        print(l)
    for f in r['fns']:
        if frames and 'push' in f:
            print('frame 0x%x push=%s pop=%s last=%s' % (f['rva'], ','.join(f['push']) or '-', ','.join(f['pop']) or '-',
                                                       f['last'].replace(' ', '_')))
        if normp and 'norm' in f:
            for t in f['norm']:
                print('norm 0x%x %s' % (f['rva'], t))
    if fn_bytes:
        for f in r['fns']:
            print('bytes 0x%x %s' % (f['rva'], r['data'][f['rva']:f['end']].hex()))
    print(summary(r, ok))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
