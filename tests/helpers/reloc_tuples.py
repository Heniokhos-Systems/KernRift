#!/usr/bin/env python3
"""Relocations of an ELF / COFF / Mach-O object, each resolved to the symbol it
names, for the #649 rows (ext_unref_symbols, coff_unref_symbol_shift,
lkm_generated_relocs) and scripts/gen-ext-unref-goldens.sh.

  reloc_tuples.py relocs FILE   one line per relocation:
        SECTION OFFSET TYPE NAME|SYMSECTION|VALUE|BINDING ADDEND
  reloc_tuples.py und FILE      the undefined symbols with a name, sorted
  reloc_tuples.py coffaux FILE  COFF: no section has two section symbols, and
                                each section symbol has exactly one aux record,
                                whose Length and RelocationCount are its
                                section's; prints each problem, nothing if none
  reloc_tuples.py coffsecsyms FILE
                                COFF: the sections that have a section symbol
  reloc_tuples.py coffdropaux IN OUT
                                the mutant coffaux must reject: IN with the
                                .text section symbol's aux record removed

WHY A TUPLE AND NOT THE NAME. The symbol a relocation names is found through
its symbol INDEX, so a writer that drops an earlier symbol but keeps the old
index makes the relocation name a different symbol. For externs the name shows
that; for statics it does not -- every COFF static is called `$krs`, and ELF
section symbols have no name -- so the symbol's section, value and binding
(COFF: storage class) are part of the answer. The index itself is not: it is
exactly what is allowed to move.

Everything is read from `llvm-readobj --expand-relocs -r --symbols
--sections`; the symbol index printed next to each relocation (ELF and Mach-O
`Symbol: name (N)`, COFF `SymbolIndex: N`) is looked up in the symbol list,
counted the way each format counts (COFF: an aux record takes an index).
"""
import re
import subprocess
import sys


def readobj(path):
    out = subprocess.run(["llvm-readobj", "--expand-relocs", "-r", "--symbols", "--sections", path],
                         capture_output=True, text=True)
    if out.returncode != 0:
        sys.exit("llvm-readobj failed on %s: %s" % (path, out.stderr.strip()[:200]))
    return out.stdout


def blocks(text, head):
    """The top-level `head [` ... `]` block's direct children, as line lists."""
    lines = text.split("\n")
    try:
        start = next(i for i, l in enumerate(lines) if l.rstrip() == head + " [")
    except StopIteration:
        return []
    res, cur, depth = [], None, 0
    for l in lines[start + 1:]:
        s = l.strip()
        if depth == 0 and s == "]":
            break
        if s.endswith("{"):
            depth += 1
            if depth == 1:
                cur = [s]
                continue
        if s == "}":
            depth -= 1
            if depth == 0:
                res.append(cur)
                cur = None
                continue
        if cur is not None:
            cur.append(s)
    return res


def field(blk, key):
    for s in blk:
        if s.startswith(key + ":"):
            return s[len(key) + 1:].strip()
    return None


def fmt(text):
    m = re.search(r"^Format: (\S+)", text, re.M)
    f = m.group(1) if m else ""
    if f.startswith("COFF"):
        return "coff"
    if f.startswith("Mach-O"):
        return "macho"
    return "elf"


def symbols(text, kind):
    """index -> (name, section, value, binding) and the raw blocks."""
    table, idx = {}, 0
    blks = blocks(text, "Symbols")
    for b in blks:
        name = field(b, "Name") or ""
        if kind != "coff":
            name = re.sub(r"\s*\(\d+\)$", "", name)
        sect = field(b, "Section") or ""
        val = field(b, "Value") or ""
        if kind == "coff":
            bind = field(b, "StorageClass") or ""
        elif kind == "macho":
            bind = ("Extern " if "Extern" in b else "") + (field(b, "Type") or "")
        else:
            bind = field(b, "Binding") or ""
        if val.startswith("0x"):
            val = str(int(val, 16))
        table[idx] = "%s|%s|%s|%s" % (name, sect, val, bind)
        idx += 1
        if kind == "coff":
            idx += int(field(b, "AuxSymbolCount") or "0")
    return table, blks


def relocs(path):
    text = readobj(path)
    kind = fmt(text)
    table, _ = symbols(text, kind)
    res = []
    lines = text.split("\n")
    try:
        start = next(i for i, l in enumerate(lines) if l.rstrip() == "Relocations [")
    except StopIteration:
        return res
    sect, cur = None, None
    for l in lines[start + 1:]:
        s = l.strip()
        if s == "]" and l.startswith("]"):
            break
        m = re.match(r"Section (?:\(\d+\) )?(\S+) \{$", s)
        if m:
            sect = m.group(1)
            continue
        if s == "Relocation {":
            cur = {}
            continue
        if s == "}" and cur is not None:
            off = cur.get("Offset", "?")
            typ = re.sub(r"\s*\(\d+\)$", "", cur.get("Type", "?"))
            sym = cur.get("Symbol", "")
            if kind == "coff":
                si = int(cur.get("SymbolIndex", "-1"))
            else:
                mm = re.search(r"\((\d+)\)$", sym)
                si = int(mm.group(1)) if mm else -1
            tup = table.get(si, "?index %d" % si)
            res.append("%s %s %s %s %s" % (sect, off, typ, tup, cur.get("Addend", "-")))
            cur = None
            continue
        if cur is not None and ":" in s:
            k, v = s.split(":", 1)
            cur[k.strip()] = v.strip()
    return res


def und(path):
    text = readobj(path)
    kind = fmt(text)
    _, blks = symbols(text, kind)
    names = set()
    for b in blks:
        name = field(b, "Name") or ""
        if kind != "coff":
            name = re.sub(r"\s*\(\d+\)$", "", name)
        sect = field(b, "Section") or ""
        if kind == "coff":
            undef = sect.startswith("IMAGE_SYM_UNDEFINED")
        elif kind == "macho":
            undef = (field(b, "Type") or "").startswith("Undef")
        else:
            undef = sect.startswith("Undefined")
        if undef and name:
            names.add(name)
    return sorted(names)


def coff_section_syms(text):
    """[(section name, number, size, relocations, [its section symbols])]: a
    section symbol is one with the section's name, Static, value 0, in that
    section -- found by those fields, NOT by having an aux record, so one that
    lost its aux record is still found (and coffaux rejects it)."""
    secs = []
    for b in blocks(text, "Sections"):
        name = re.sub(r"\s*\(.*\)$", "", field(b, "Name") or "")
        secs.append((name, int(field(b, "Number") or "0"), int(field(b, "RawDataSize") or "0"),
                     int(field(b, "RelocationCount") or "0")))
    syms = blocks(text, "Symbols")
    return [(n, num, size, nrel, [b for b in syms if field(b, "Name") == n and field(b, "StorageClass") == "Static (0x3)"
                                  and field(b, "Value") == "0" and field(b, "Section") == "%s (%d)" % (n, num)])
            for n, num, size, nrel in secs]


def coffsecsyms(path):
    """The sections that have a section symbol, sorted (the row pins the set)."""
    return sorted(n for n, _, _, _, mine in coff_section_syms(readobj(path)) if mine)


def coffaux(path):
    """No section has more than one section symbol, and every section symbol
    carries exactly one aux record, whose Length and RelocationCount are its
    section's. A section symbol that lost its aux record is a problem, not a
    skip; which sections must have one is pinned by the row (coffsecsyms)."""
    text = readobj(path)
    probs = []
    for name, num, size, nrel, mine in coff_section_syms(text):
        if not mine:
            continue
        if len(mine) != 1:
            probs.append("%s: %d section symbols, want 1" % (name, len(mine)))
            continue
        b = mine[0]
        if field(b, "AuxSymbolCount") != "1" or not any(x.startswith("AuxSectionDef") for x in b):
            probs.append("%s: AuxSymbolCount %s, want one section-definition aux record" % (name, field(b, "AuxSymbolCount")))
            continue
        ln = int(field(b, "Length") or "-1")
        rc = int(field(b, "RelocationCount") or "-1")
        if ln != size:
            probs.append("%s: aux Length %d, section size %d" % (name, ln, size))
        if rc != nrel:
            probs.append("%s: aux RelocationCount %d, section has %d" % (name, rc, nrel))
    return probs


def coffdropaux(src, dst):
    """The coffaux check's own mutant: a copy of the COFF object SRC with the
    .text section symbol's aux record removed (NumberOfAuxSymbols 0, one
    fewer symbol; the string table, which follows the symbol table and is
    addressed from its own start, moves with it)."""
    import struct
    d = bytearray(open(src, "rb").read())
    ptr, nsym = struct.unpack_from("<II", d, 8)
    i = 0
    while i < nsym:
        o = ptr + i * 18
        name, value, secnum, _typ, cls, naux = struct.unpack_from("<8sIhHBB", d, o)
        if name == b".text\0\0\0" and cls == 3 and value == 0 and naux == 1:
            d[o + 17] = 0
            del d[o + 18:o + 36]
            struct.pack_into("<I", d, 12, nsym - 1)
            open(dst, "wb").write(bytes(d))
            return []
        i += 1 + naux
    return ["no .text section symbol with one aux record in %s" % src]


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "coffdropaux":
        bad = coffdropaux(sys.argv[2], sys.argv[3])
        for line in bad:
            print(line)
        sys.exit(1 if bad else 0)
    if len(sys.argv) != 3 or sys.argv[1] not in ("relocs", "und", "coffaux", "coffsecsyms"):
        sys.exit(__doc__.split("\n\n")[1])
    cmd, path = sys.argv[1], sys.argv[2]
    out = {"relocs": relocs, "und": und, "coffaux": coffaux, "coffsecsyms": coffsecsyms}[cmd](path)
    for line in out:
        print(line)
    if cmd == "coffaux" and out:
        sys.exit(1)
