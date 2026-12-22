#!/usr/bin/env python3
"""s2_objcheck.py OBJ [--expect=bss] [--za=N] [--sizes=D,Z] -- where a -c object's statics live, read straight
from the file (#401).

The probe object (tests/fixtures/s2_bssp.kr, s2_bssp32.kr) refers to each static from a writer w_<name> and a
reader r_<name>: the zero statics zs, za (an array), sp (also read by r_spc) and gd (16 words, read by r_gd and
a_gd), the initialised iv, i2, i3 and i4,
and, except on riscv32, nz (f64 -0.0). Every static relocation inside a function's code is resolved to
(section, offset) -- ELF: the section symbol + addend (x86_64 PC32: + 4); COFF: the section-start symbol + the
addend held in the instruction (REL32 disp32; arm64 ADRP pages + 12A/12L low bits); Mach-O x86_64: the
non-external SIGNED relocation's section ordinal and the address encoded in the instruction (which must lie in
that section); Mach-O arm64: the PAGE21/PAGEOFF12 symbol + its ARM64_RELOC_ADDEND, in the symbol's own section
-- and the format's bookkeeping is checked:
  ELF    sh_info = the index of the first non-LOCAL symbol and every symbol before it is LOCAL; every r_info symbol
         index is in range; every symbol's st_shndx names a real section; a call relocation (PLT32 / CALL26 /
         CALL_PLT) names an undefined global (the extern), not a defined or local symbol.
  COFF   every symbol's SectionNumber is in range; each section-definition aux record's Length and
         NumberOfRelocations match its section; an uninitialised section has PointerToRawData = 0.
  Mach-O every n_sect and non-external r_symbolnum is a real section ordinal; every external r_symbolnum is in
         range, and a BRANCH / BRANCH26 one names an undefined symbol (the extern); LC_DYSYMTAB's local/extdef/undef ranges cover the symbol table in that order; the segment's
         vmsize covers its sections and its filesize excludes zero-fill sections.
--expect=bss: every reference to zs, za, sp and gd must refer to the zero section (ELF SHT_NOBITS .bss, COFF .bss with
IMAGE_SCN_CNT_UNINITIALIZED_DATA and no raw data, Mach-O S_ZEROFILL __bss), which must hold no file bytes, each
at an offset where the whole static (one word; za: --za=N words, default 8192) fits in the section and overlaps
no other; every reference to iv, i2, i3, i4 and (64-bit objects) nz, an f64 -0.0 that is zero by value but not by
bytes, must refer to .data / __data at an offset holding its bytes; all references to one static agree.
--sizes=D,Z: the data section holds D bytes and the zero-fill section Z (the odd-size leg, s2_bssodd.kr).
Without --expect or --sizes it prints what it found. Exit 0 = every check passed."""
ZA = 8192
import struct, sys

def u(fmt, b, o): return struct.unpack_from(fmt, b, o)

class Obj:
    def __init__(s):
        s.sections = []     # dicts: name, kind (data|zero|text|other), size, filebytes, off
        s.funcs = {}        # name -> (start, end) in .text
        s.refs = []         # (site, section name, offset)
        s.problems = []
    def sec(s, name): return next((x for x in s.sections if x['name'] == name), None)

def elf(b):
    o = Obj(); cls = b[4]; is64 = cls == 2
    e_machine = u('<H', b, 18)[0]
    if is64: shoff = u('<Q', b, 40)[0]; shentsize, shnum, shstrndx = u('<HHH', b, 58)
    else: shoff = u('<I', b, 32)[0]; shentsize, shnum, shstrndx = u('<HHH', b, 46)
    S = []
    for i in range(shnum):
        p = shoff + i * shentsize
        if is64: name, typ, flags, addr, off, size, link, info, al, ent = u('<IIQQQQIIQQ', b, p)
        else: name, typ, flags, addr, off, size, link, info, al, ent = u('<IIIIIIIIII', b, p)
        S.append(dict(name=name, type=typ, flags=flags, off=off, size=size, link=link, info=info, ent=ent))
    so = S[shstrndx]['off']
    for x in S:
        x['name'] = b[so + x['name']:b.index(b'\0', so + x['name'])].decode()
        kind = 'zero' if x['type'] == 8 else ('text' if x['flags'] & 4 else ('data' if x['flags'] & 1 and x['type'] == 1 else 'other'))
        o.sections.append(dict(name=x['name'], kind=kind, size=x['size'], filebytes=0 if x['type'] == 8 else x['size'], off=x['off']))
    st = next(x for x in S if x['type'] == 2); strs = S[st['link']]['off']
    syms = []
    esz = 24 if is64 else 16
    for i in range(st['size'] // esz):
        p = st['off'] + i * esz
        if is64: nm, info, other, shndx, val, sz = u('<IBBHQQ', b, p)
        else: nm, val, sz, info, other, shndx = u('<IIIBBH', b, p)
        syms.append(dict(name=b[strs + nm:b.index(b'\0', strs + nm)].decode(), bind=info >> 4, type=info & 15, shndx=shndx, value=val))
    first_global = next((i for i, x in enumerate(syms) if x['bind'] != 0), len(syms))
    if st['info'] != first_global: o.problems.append('ELF .symtab sh_info %d, want %d (first non-LOCAL symbol)' % (st['info'], first_global))
    if any(x['bind'] != 0 for x in syms[:st['info']]): o.problems.append('ELF a non-LOCAL symbol below sh_info')
    if any(x['bind'] == 0 for x in syms[st['info']:]): o.problems.append('ELF a LOCAL symbol at or above sh_info')
    for x in syms:
        if x['shndx'] not in (0, 0xFFF1, 0xFFF2) and x['shndx'] >= len(S): o.problems.append('ELF symbol %s names section %d' % (x['name'], x['shndx']))
    ti = next(i for i, x in enumerate(S) if x['name'] == '.text')
    fs = sorted((x['value'], x['name']) for x in syms if x['type'] == 2 and x['shndx'] == ti)
    for k, (v, nm) in enumerate(fs): o.funcs[nm] = (v, fs[k + 1][0] if k + 1 < len(fs) else S[ti]['size'])
    for r in S:
        if r['type'] not in (4, 9) or r['info'] != ti: continue
        rel = r['type'] == 4; ent = (24 if is64 else 12) if rel else (16 if is64 else 8)
        for i in range(r['size'] // ent):
            p = r['off'] + i * ent
            if is64: off, inf = u('<QQ', b, p); add = u('<q', b, p + 16)[0] if rel else 0; si, typ = inf >> 32, inf & 0xFFFFFFFF
            else: off, inf = u('<II', b, p); add = u('<i', b, p + 8)[0] if rel else 0; si, typ = inf >> 8, inf & 0xFF
            if si >= len(syms): o.problems.append('ELF r_info symbol index %d out of range' % si); continue
            sym = syms[si]
            if (e_machine, typ) in ((62, 4), (183, 283), (243, 19)) and (sym['shndx'] != 0 or sym['bind'] == 0):
                o.problems.append('ELF call relocation at %#x names %s, a %s symbol, not an undefined extern' % (off, sym['name'] or '(section)', 'defined' if sym['shndx'] else 'local'))
            if sym['type'] != 3: continue                        # only section-symbol (static) references
            if S[sym['shndx']]['flags'] & 4: continue             # into .text: a string literal, not a static
            if e_machine == 62 and typ == 2: tgt = sym['value'] + add + 4          # x86_64 PC32
            elif e_machine == 183 and typ == 275: tgt = sym['value'] + add          # arm64 ADR_PREL_PG_HI21
            elif e_machine == 243 and typ == 23: tgt = sym['value'] + add           # riscv PCREL_HI20
            else: continue
            o.refs.append((off, S[sym['shndx']]['name'], tgt))
    return o

def coff(b):
    o = Obj(); mach, nsec, _, symptr, nsym = u('<HHIII', b, 0); opt = u('<H', b, 16)[0]
    secs = []
    for i in range(nsec):
        p = 20 + opt + 40 * i
        nm = b[p:p + 8].rstrip(b'\0').decode(); vs, va, rs, rp, rlp, lnp, nrel, nln, ch = u('<IIIIIIHHI', b, p + 8)
        kind = 'zero' if ch & 0x80 else ('text' if ch & 0x20 else ('data' if ch & 0x40 else 'other'))
        secs.append(dict(name=nm, size=rs, rp=rp, rlp=rlp, nrel=nrel, ch=ch))
        o.sections.append(dict(name=nm, kind=kind, size=rs, filebytes=0 if (ch & 0x80) else rs, off=rp))
        if ch & 0x80 and rp != 0: o.problems.append('COFF %s is uninitialised but has PointerToRawData %#x' % (nm, rp))
    strtab = symptr + 18 * nsym
    syms = []; i = 0
    while i < nsym:
        p = symptr + 18 * i
        if u('<I', b, p)[0] == 0: nm = b[strtab + u('<I', b, p + 4)[0]:].split(b'\0')[0].decode()
        else: nm = b[p:p + 8].rstrip(b'\0').decode()
        val, secn, typ, sc, naux = u('<IhHBB', b, p + 8)
        syms.append(dict(name=nm, value=val, sec=secn, type=typ, sc=sc))
        if not (-2 <= secn <= nsec): o.problems.append('COFF symbol %s SectionNumber %d out of range' % (nm, secn))
        if sc == 3 and naux == 1 and 1 <= secn <= nsec and val == 0:
            ln, nr = u('<IH', b, p + 18)
            s_ = secs[secn - 1]
            if ln != s_['size']: o.problems.append('COFF %s aux Length %d, section size %d' % (s_['name'], ln, s_['size']))
            if nr != s_['nrel']: o.problems.append('COFF %s aux NumberOfRelocations %d, section has %d' % (s_['name'], nr, s_['nrel']))
        syms.extend([None] * naux)
        i += 1 + naux
    ti = next(k for k, x in enumerate(secs) if x['name'] == '.text') + 1
    fs = sorted((x['value'], x['name']) for x in syms if x and x['sec'] == ti and x['sc'] == 2)
    for k, (v, nm) in enumerate(fs): o.funcs[nm] = (v, fs[k + 1][0] if k + 1 < len(fs) else secs[ti - 1]['size'])
    t = secs[ti - 1]; code = b[t['rp']:t['rp'] + t['size']]
    pend = {}
    for i in range(t['nrel']):
        va, si, typ = u('<IIH', b, t['rlp'] + 10 * i)
        sym = syms[si] if si < len(syms) else None
        if sym is None: o.problems.append('COFF relocation symbol index %d is not a symbol' % si); continue
        if sym['name'] == '$krs' and 1 <= sym['sec'] <= nsec and secs[sym['sec'] - 1]['ch'] & 0x20:
            o.problems.append('COFF static reference at %#x (in %s): its $krs symbol names %s, a code section' % (va, fn_at(o, va), secs[sym['sec'] - 1]['name']))
            continue
        if not (1 <= sym['sec'] <= nsec) or secs[sym['sec'] - 1]['ch'] & 0x20: continue
        tsec = secs[sym['sec'] - 1]['name']
        if mach == 0x8664 and typ == 4:                                        # REL32: addend in the disp32
            o.refs.append((va, tsec, sym['value'] + u('<i', code, va)[0]))
        elif mach == 0xAA64 and typ == 4:                                      # PAGEBASE_REL21
            w = u('<I', code, va)[0]; pages = ((w >> 29) & 3) | (((w >> 5) & 0x7FFFF) << 2)
            pend[sym['sec']] = (va, pages << 12)
        elif mach == 0xAA64 and typ in (6, 7):                                 # PAGEOFFSET_12A / 12L
            w = u('<I', code, va)[0]; imm = (w >> 10) & 0xFFF
            if typ == 7: imm <<= (w >> 30) & 3
            page = pend.get(sym['sec'], (0, 0))[1]
            o.refs.append((va, tsec, sym['value'] + page + imm))
    return o

def macho(b):
    o = Obj(); cpu, _, ftype, ncmds = u('<IIII', b, 4); x86 = cpu == 0x01000007
    p = 32; secs = []; symoff = nsyms = stroff = 0; dys = None
    for i in range(ncmds):
        cmd, sz = u('<II', b, p) if p + 8 <= len(b) else (0, 0)
        if sz < 8 or p + sz > len(b):                       # #548: refuse on the spot (nothing later is meaningful)
            print('PROBLEM: Mach-O load command %d at %#x: cmdsize %d (file %d bytes)' % (i, p, sz, len(b))); sys.exit(1)
        if cmd == 0x19 and sz < 72:                        # before any segment field is read
            print('PROBLEM: Mach-O load command %d at %#x: LC_SEGMENT_64 cmdsize %d < 72' % (i, p, sz)); sys.exit(1)
        if cmd == 0x19:
            vmaddr, vmsize, fileoff, filesize = u('<QQQQ', b, p + 24); nsects = u('<I', b, p + 64)[0]
            if nsects > (sz - 72) // 80:
                print('PROBLEM: Mach-O load command %d at %#x: nsects %d in cmdsize %d' % (i, p, nsects, sz)); sys.exit(1)
            seg_secs = []
            for k in range(nsects):
                q = p + 72 + 80 * k
                sn = b[q:q + 16].rstrip(b'\0').decode(); gn = b[q + 16:q + 32].rstrip(b'\0').decode()
                addr, size = u('<QQ', b, q + 32); off, al, reloff, nreloc, flags = u('<IIIII', b, q + 48)
                zf = (flags & 0xFF) == 1
                d = dict(name=sn, seg=gn, addr=addr, size=size, off=off, reloff=reloff, nreloc=nreloc, zf=zf, flags=flags)
                secs.append(d); seg_secs.append(d)
                kind = 'zero' if zf else ('text' if flags & 0x80000000 else 'data')
                o.sections.append(dict(name=sn, kind=kind, size=size, filebytes=0 if zf else size, off=off))
                if zf and off != 0: o.problems.append('Mach-O %s is zero-fill but has file offset %#x' % (sn, off))
            if seg_secs:
                hi = max(x['addr'] + x['size'] for x in seg_secs)
                if vmaddr + vmsize < hi: o.problems.append('Mach-O segment vmsize %#x does not cover its sections' % vmsize)
                filed = [x for x in seg_secs if not x['zf']]
                fhi = max((x['addr'] + x['size'] for x in filed), default=vmaddr) - vmaddr
                if filesize < fhi: o.problems.append('Mach-O segment filesize %#x is short of its file-backed sections' % filesize)
                if any(x['zf'] for x in seg_secs) and filesize >= hi - vmaddr and hi - vmaddr > fhi:
                    o.problems.append('Mach-O segment filesize %#x counts its zero-fill section' % filesize)
        elif cmd == 2: symoff, nsyms, stroff, _ = u('<IIII', b, p + 8)
        elif cmd == 0xB: dys = u('<IIIIII', b, p + 8)
        p += sz
    syms = []
    for i in range(nsyms):
        q = symoff + 16 * i
        strx, typ, sect, desc, val = u('<IBBHQ', b, q)
        nm = b[stroff + strx:b.index(b'\0', stroff + strx)].decode()
        syms.append(dict(name=nm, type=typ, sect=sect, value=val))
        if sect and sect > len(secs): o.problems.append('Mach-O symbol %s n_sect %d out of range' % (nm, sect))
    if dys:
        il, nl, ie, ne, iu, nu = dys
        if not (il == 0 and ie == il + nl and iu == ie + ne and iu + nu == nsyms):
            o.problems.append('Mach-O LC_DYSYMTAB ranges %s do not tile %d symbols' % (dys, nsyms))
        for i, x in enumerate(syms):
            ext = x['type'] & 1
            if i < il + nl and ext: o.problems.append('Mach-O external symbol %s in the local range' % x['name'])
            if i >= ie and not ext: o.problems.append('Mach-O local symbol %s outside the local range' % x['name'])
    ti = next(k for k, x in enumerate(secs) if x['name'] == '__text')
    t = secs[ti]; code = b[t['off']:t['off'] + t['size']]
    fs = sorted((x['value'] - t['addr'], x['name'].lstrip('_')) for x in syms if x['sect'] == ti + 1 and x['type'] & 1)
    for k, (v, nm) in enumerate(fs): o.funcs[nm] = (v, fs[k + 1][0] if k + 1 < len(fs) else t['size'])
    pending_add = {}
    for i in range(t['nreloc']):
        addr, w = u('<iI', b, t['reloff'] + 8 * i)
        sym, pcrel, ln, ext, typ = w & 0xFFFFFF, (w >> 24) & 1, (w >> 25) & 3, (w >> 27) & 1, w >> 28
        if not x86 and typ == 10:                                             # ARM64_RELOC_ADDEND: r_symbolnum IS the addend
            pending_add[addr] = sym if sym < 0x800000 else sym - 0x1000000; continue
        if ext and sym >= nsyms: o.problems.append('Mach-O external r_symbolnum %d out of range' % sym); continue
        if ext and typ == 2 and (syms[sym]['type'] & 0x0E) != 0:       # BRANCH / BRANCH26 to an extern: N_UNDF
            o.problems.append('Mach-O call relocation at %#x names %s, a defined symbol, not an undefined extern' % (addr, syms[sym]['name']))
        if not ext and not (1 <= sym <= len(secs)): o.problems.append('Mach-O section r_symbolnum %d out of range' % sym); continue
        if x86:
            if ext or typ not in (1, 5, 6, 7): continue                       # SIGNED (and SIGNED_1/2/4), section-relative
            s_ = secs[sym - 1]
            if s_['name'] == '__text': continue
            extra = {1: 0, 5: 1, 6: 2, 7: 4}[typ]
            target = t['addr'] + addr + 4 + extra + u('<i', code, addr)[0]
            # the section is the relocation's ordinal (the linker's view), not a search by address: __bss starts
            # where __data ends, so an address at that boundary belongs to whichever section the ordinal names
            if not s_['addr'] <= target <= s_['addr'] + s_['size']:
                o.problems.append('Mach-O SIGNED at %#x: address %#x is outside its section %s (ordinal %d)' % (addr, target, s_['name'], sym))
            o.refs.append((addr, s_['name'], target - s_['addr']))
        else:
            if typ != 3 or not ext: continue                                   # PAGE21 only (PAGEOFF12 has the same target)
            sy = syms[sym]
            if sy['sect'] == ti + 1: continue
            target = sy['value'] + pending_add.pop(addr, 0)
            s_ = secs[sy['sect'] - 1] if 1 <= sy['sect'] <= len(secs) else None   # the symbol's own section
            if s_ is None or not s_['addr'] <= target <= s_['addr'] + s_['size']:
                o.problems.append('Mach-O PAGE21 at %#x: %s + addend = %#x is outside its symbol\'s section' % (addr, sy['name'], target))
                continue
            o.refs.append((addr, s_['name'], target - s_['addr']))
    return o

def fn_at(o, site):
    return next((f for f, (s, e) in o.funcs.items() if s <= site < e), '?')

def load(path):
    b = open(path, 'rb').read()
    if b[:4] == b'\x7fELF': o = elf(b)
    elif b[:4] == b'\xcf\xfa\xed\xfe': o = macho(b)
    else: o = coff(b)
    # every static reference must land inside the section its relocation names (one past its end allowed)
    for site, sec, off in o.refs:
        s_ = o.sec(sec)
        if s_ is not None and not 0 <= off <= s_['size']:
            o.problems.append('static reference at %#x (in %s) lands at %s+%#x, outside its relocation\'s section %s (%#x bytes)' % (site, fn_at(o, site), sec, off, sec, s_['size']))
    return o, b

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    expect = 'bss' if '--expect=bss' in sys.argv else None
    sizes = next((a.split('=', 1)[1] for a in sys.argv[1:] if a.startswith('--sizes=')), None)
    global ZA
    ZA = next((int(a[5:]) for a in sys.argv[1:] if a.startswith('--za=')), 8192)
    o, b = load(args[0])
    probs = list(o.problems)
    by = {}
    for site, sec, off in o.refs:
        fn = next((f for f, (s, e) in o.funcs.items() if s <= site < e), None)
        by.setdefault(fn, set()).add((sec, off))
    if sizes:
        # --sizes=D,Z: the data section (.data / __data) holds D bytes and the zero-fill section Z, nothing else
        D, Z = (int(x, 0) for x in sizes.split(','))
        dsec = [x for x in o.sections if x['name'] in ('.data', '__data')]
        zsec = [x for x in o.sections if x['kind'] == 'zero']
        if [x['size'] for x in dsec] != [D]: probs.append('data section sizes %s, want [%#x]' % ([hex(x['size']) for x in dsec], D))
        if [x['size'] for x in zsec] != [Z]: probs.append('zero-fill section sizes %s, want [%#x]' % ([hex(x['size']) for x in zsec], Z))
        for p in probs: print('PROBLEM: ' + p)
        print('%s: data %s, zero-fill %s, %d problems' % (args[0], [hex(x['size']) for x in dsec], [hex(x['size']) for x in zsec], len(probs)))
        sys.exit(1 if probs else 0)
    if not expect:
        for f in sorted(by, key=str): print('%s -> %s' % (f, sorted(by[f])))
        for s in o.sections: print('section %s kind %s size %d filebytes %d' % (s['name'], s['kind'], s['size'], s['filebytes']))
        for p in probs: print('PROBLEM: ' + p)
        sys.exit(1 if probs else 0)
    zero = [s for s in o.sections if s['kind'] == 'zero']
    if not zero: probs.append('no zero-fill section (.bss / __bss)')
    for z in zero:
        if z['filebytes']: probs.append('zero section %s holds %d file bytes' % (z['name'], z['filebytes']))
    zname = {z['name'] for z in zero}
    w = 4 if b[:5] == b'\x7fELF\x01' else 8
    # each static, the functions that refer to it (a writer and a reader at least), and its size
    zeros = {'zs': (('r_zs', 'w_zs'), w), 'za': (('r_za', 'w_za'), ZA * w), 'sp': (('r_sp', 'w_sp', 'r_spc'), w),
             'gd': (('r_gd', 'a_gd'), 16 * w)}
    iv = (('8877665544332211', '9887766554433221', '18f7e6d5c4b3a231', 'd8c7b6a574635241') if w == 8
          else ('44332211', '54433221', 'c4b3a231', '74635241'))
    inits = {'iv': (('r_iv', 'w_iv'), iv[0]), 'i2': (('r_i2', 'w_i2'), iv[1]), 'i3': (('r_i3', 'w_i3'), iv[2]),
             'i4': (('r_i4', 'w_i4'), iv[3])}
    if w == 8: inits['nz'] = (('r_nz', 'w_nz'), '0000000000000080')
    spans = []
    for st, (fns, sz) in zeros.items():
        offs = set()
        for fn in fns:
            if fn not in by: probs.append('%s: no static reference found (%s)' % (fn, st)); continue
            for sec, off in by[fn]:
                if sec not in zname: probs.append('%s refers to %s+%#x (%s is a zero static; want the zero section)' % (fn, sec, off, st)); continue
                if off + sz > o.sec(sec)['size']:
                    probs.append('%s refers to %s+%#x, %d bytes, past the section\'s %d' % (fn, sec, off, sz, o.sec(sec)['size']))
                offs.add(off)
        if len(offs) > 1: probs.append('%s: its references disagree: %s' % (st, sorted(offs)))
        for off in offs: spans.append((off, off + sz, st))
    spans.sort()
    for (a0, a1, fa), (b0, b1, fb) in zip(spans, spans[1:]):
        if fa != fb and b0 < a1: probs.append('%s (%#x..%#x) overlaps %s (%#x..%#x)' % (fa, a0, a1, fb, b0, b1))
    # the initialised statics, and (64-bit) nz = f64 -0.0, zero by value but not by bytes: in .data, holding their bytes
    for st, (fns, hexv) in inits.items():
        want = bytes.fromhex(hexv); offs = set()
        for fn in fns:
            if fn not in by: probs.append('%s: no static reference found (%s)' % (fn, st)); continue
            for sec, off in by[fn]:
                s_ = o.sec(sec); offs.add(off)
                if s_ is None or s_['kind'] != 'data': probs.append('%s refers to %s+%#x (%s is initialised; want .data)' % (fn, sec, off, st))
                elif b[s_['off'] + off:s_['off'] + off + len(want)] != want: probs.append('%s refers to %s+%#x, which does not hold %s\'s bytes %s' % (fn, sec, off, st, want.hex()))
        if len(offs) > 1: probs.append('%s: its references disagree: %s' % (st, sorted(offs)))
    for p in probs: print('PROBLEM: ' + p)
    print('%s: %d static references, %d problems' % (args[0], len(o.refs), len(probs)))
    sys.exit(1 if probs else 0)

if __name__ == '__main__':
    main()
