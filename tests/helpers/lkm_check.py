#!/usr/bin/env python3
"""Structural checks on an --emit=lkm .ko. Pure-python ELF parsing on purpose:
gating on readelf/objdump would make this SKIP silently on a bare CI runner,
which is exactly how the ESP32 disasm checks lost coverage."""
import sys, struct

path, mode = sys.argv[1], sys.argv[2]
# MODE is basic, misc, pci, or misc+pci (both struct families checked), plus
# optional tokens: dataN = exactly N R_X86_64_PC32 entries in .rela.text against
# the .data section symbol (one per static access, #805); nosyscall = no 0f 05
# byte pair in .text (a byte scan, for small fixtures: a module must not make
# syscalls).
modes = set(mode.split('+'))
f = open(path, 'rb').read()

def die(msg):
    print("FAIL: %s" % msg)
    sys.exit(1)

if f[:4] != b'\x7fELF':      die("not an ELF")
if f[4] != 2:                die("not ELF64")
e_type    = struct.unpack_from('<H', f, 16)[0]
e_machine = struct.unpack_from('<H', f, 18)[0]
if e_type != 1:              die("e_type=%d, expected 1 (ET_REL) — a .ko must be relocatable" % e_type)
if e_machine != 0x3e:        die("e_machine=0x%x, expected 0x3e (x86-64)" % e_machine)

e_shoff     = struct.unpack_from('<Q', f, 0x28)[0]
e_shentsize = struct.unpack_from('<H', f, 0x3a)[0]
e_shnum     = struct.unpack_from('<H', f, 0x3c)[0]
e_shstrndx  = struct.unpack_from('<H', f, 0x3e)[0]

def sh(i):
    o = e_shoff + i * e_shentsize
    name, typ, flags, addr, off, size, link, info, align, entsize = \
        struct.unpack_from('<IIQQQQIIQQ', f, o)
    return dict(name=name, typ=typ, off=off, size=size, link=link, info=info, entsize=entsize)

shstr = sh(e_shstrndx)
def sname(off):
    base = shstr['off'] + off
    return f[base:f.index(b'\0', base)].decode()

sections = {}
sec_by_idx = []
for i in range(e_shnum):
    s = sh(i)
    sections[sname(s['name'])] = s
    sec_by_idx.append(sname(s['name']))

# Sections the kernel module loader actually requires.
for req in ('.text', '.modinfo', '.gnu.linkonce.this_module', '.symtab', '.strtab'):
    if req not in sections:
        die("missing section %s (have: %s)" % (req, ' '.join(sorted(sections))))

modinfo = f[sections['.modinfo']['off']:sections['.modinfo']['off'] + sections['.modinfo']['size']]
if b'license=' not in modinfo:
    die(".modinfo carries no license= key — the kernel taints/refuses without it")

# Symbols
symtab = sections['.symtab']
strtab = sh(symtab['link'])
syms = {}
sym_names = []    # by symbol index; '' for unnamed (e.g. section symbols)
sym_info = []     # by symbol index: (st_type, st_shndx)
# #692: every st_name must index a NUL-terminated name inside .strtab. An
# overrun of the emitter's .strtab buffer that lands on its name-offset table
# (bottom-up mmap layout, `setarch -L`) shows up here as st_name values made
# of name bytes, far past the section's end.
strtab_bytes = f[strtab['off']:strtab['off'] + strtab['size']]
for i in range(symtab['size'] // 24):
    o = symtab['off'] + i * 24
    st_name, st_info, st_other, st_shndx, st_value, st_size = struct.unpack_from('<IBBHQQ', f, o)
    if st_name >= strtab['size']:
        die("symbol %d: st_name %d (0x%x) is past the end of .strtab (%d bytes)"
            % (i, st_name, st_name, strtab['size']))
    end = strtab_bytes.find(b'\0', st_name)
    if end < 0:
        die("symbol %d: name at .strtab+%d has no NUL inside .strtab" % (i, st_name))
    nm = strtab_bytes[st_name:end].decode('latin-1')
    if nm:
        syms[nm] = dict(size=st_size, bind=(st_info >> 4), shndx=st_shndx)
    sym_names.append(nm)
    sym_info.append((st_info & 0xf, st_shndx))

for req in ('init_module', 'cleanup_module', '__this_module'):
    if req not in syms:
        die("missing symbol %s — insmod resolves these by name" % req)
    if syms[req]['bind'] != 1:
        die("%s must be GLOBAL (bind=1), got bind=%d" % (req, syms[req]['bind']))

# #692: .gnu.linkonce.this_module is struct module, which the compiler
# leaves zero except name[56] at offset 24 (init/exit are filled by
# .rela.gnu.linkonce.this_module, not by bytes). name must equal .modinfo's
# name=. An overrun of the .strtab buffer that lands on this struct's buffer
# (the default top-down mmap layout) shows up here as nonzero bytes.
tm = sections['.gnu.linkonce.this_module']
tmb = f[tm['off']:tm['off'] + tm['size']]
if len(tmb) != 1280:
    die(".gnu.linkonce.this_module is %d bytes, struct module is 1280" % len(tmb))
stray = [k for k in range(len(tmb)) if tmb[k] and not (24 <= k < 24 + 56)]
if stray:
    die(".gnu.linkonce.this_module has %d nonzero bytes outside name[56] (first at +%d: %r)"
        % (len(stray), stray[0], bytes(tmb[stray[0]:stray[0] + 16])))
if 0 not in tmb[24:24 + 56]:
    die("struct module name[56] has no NUL")
tm_name = tmb[24:24 + 56].split(b'\0')[0]
mi_names = [e[5:] for e in modinfo.split(b'\0') if e.startswith(b'name=')]
if len(mi_names) != 1:
    die(".modinfo has %d name= entries, want 1" % len(mi_names))
if mi_names[0] != tm_name:
    die("struct module name %r differs from .modinfo name=%r" % (tm_name, mi_names[0]))

if 'misc' in modes:
    # Kernel ABI struct sizes. struct file_operations is 272 bytes; note that
    # codegen.kr ALSO uses 272 as the struct-table entry stride for an unrelated
    # reason, so this assertion is what stops those two being conflated.
    if '_lkm_fops' not in syms:
        die("misc-device module has no _lkm_fops object")
    if syms['_lkm_fops']['size'] != 272:
        die("_lkm_fops is %d bytes, kernel struct file_operations is 272"
            % syms['_lkm_fops']['size'])
    if '_lkm_miscdev' not in syms:
        die("misc-device module has no _lkm_miscdev object")
    if syms['_lkm_miscdev']['size'] != 80:
        die("_lkm_miscdev is %d bytes, kernel struct miscdevice is 80"
            % syms['_lkm_miscdev']['size'])
    for ext in ('misc_register', 'misc_deregister'):
        if ext not in syms:
            die("missing extern %s" % ext)
        if syms[ext]['shndx'] != 0:
            die("%s must be UNDEFINED (resolved by the kernel at load)" % ext)

if 'pci' in modes:
    # struct pci_driver is 288 bytes on kernel 7.0 x86_64 -- BTF,
    # /sys/kernel/btf/vmlinux: STRUCT 'pci_driver' size=288. It was 280 on 6.17,
    # and the examples were ported to 7.0's layout in 6368c04 while this pin
    # stayed behind, so the check failed a correct module. file_operations (272)
    # and miscdevice (80) are unchanged on 7.0. Same reasoning as above: kernel
    # ABI sizes, pinned so a codegen change cannot drift them.
    if '_lkm_pci_drv' not in syms:
        die("PCI module has no _lkm_pci_drv object")
    if syms['_lkm_pci_drv']['size'] != 288:
        die("_lkm_pci_drv is %d bytes, kernel 7.0 struct pci_driver is 288"
            % syms['_lkm_pci_drv']['size'])
    for ext in ('__pci_register_driver', 'pci_unregister_driver'):
        if ext not in syms:
            die("missing extern %s" % ext)
        if syms[ext]['shndx'] != 0:
            die("%s must be UNDEFINED (resolved by the kernel at load)" % ext)

# #805: .rela.text. Every entry must patch a 4-byte field inside .text: a
# PC32 the disp32 of a RIP-relative operand (ModRM mod=00 rm=101 just before
# it), a PLT32 the rel32 of an e8 call. Then what each mode requires of it:
# the misc-device and PCI init/cleanup sites, and dataN static accesses. The
# emitter used to drop the whole section when the module had no extern call,
# leaving those fields 0 in a module that still loaded.
text = sections['.text']
tb = f[text['off']:text['off'] + text['size']]
rel = []   # (type, symbol name or section name)
rt = sections.get('.rela.text')
if rt is not None:
    if rt['typ'] != 4:
        die(".rela.text is section type %d, want 4 (SHT_RELA)" % rt['typ'])
    for i in range(rt['size'] // 24):
        r_off, r_info, r_add = struct.unpack_from('<QQq', f, rt['off'] + i * 24)
        r_type, r_sym = r_info & 0xffffffff, r_info >> 32
        if r_sym >= len(sym_names):
            die(".rela.text entry %d: symbol %d past the symbol table" % (i, r_sym))
        st_type, st_shndx = sym_info[r_sym]
        nm = sym_names[r_sym]
        if st_type == 3 and st_shndx < len(sec_by_idx):
            nm = sec_by_idx[st_shndx]
        if r_off < 1 or r_off + 4 > len(tb):
            die(".rela.text entry %d (%s): offset 0x%x is not inside .text" % (i, nm, r_off))
        if r_type == 2 and (tb[r_off - 1] & 0xc7) != 0x05:
            die(".rela.text entry %d: PC32 against %s at 0x%x is not a RIP-relative disp32 (ModRM 0x%02x)"
                % (i, nm, r_off, tb[r_off - 1]))
        if r_type == 4 and tb[r_off - 1] != 0xe8:
            die(".rela.text entry %d: PLT32 against %s at 0x%x does not follow a call (0x%02x)"
                % (i, nm, r_off, tb[r_off - 1]))
        if tb[r_off:r_off + 4] != b'\0\0\0\0':
            die(".rela.text entry %d (%s): the field at 0x%x is not zero" % (i, nm, r_off))
        rel.append((r_type, nm))

def need(r_type, nm, n):
    got = sum(1 for t, x in rel if t == r_type and x == nm)
    if got != n:
        die("%d %s entries against %s in .rela.text, want %d (have %d entries%s)"
            % (got, {2: 'R_X86_64_PC32', 4: 'R_X86_64_PLT32'}[r_type], nm, n, len(rel),
               '' if rt is not None else '; no .rela.text section'))

if 'misc' in modes:
    need(2, '_lkm_miscdev', 2)
    need(4, 'misc_register', 1)
    need(4, 'misc_deregister', 1)
if 'pci' in modes:
    need(2, '_lkm_pci_drv', 2)
    need(2, '__this_module', 1)
    need(2, '_lkm_pci_name', 1)
    need(4, '__pci_register_driver', 1)
    need(4, 'pci_unregister_driver', 1)
for m in modes:
    if m.startswith('data'):
        need(2, '.data', int(m[4:]))
if 'nosyscall' in modes and b'\x0f\x05' in tb:
    die(".text holds a 0f 05 (syscall) byte pair at 0x%x" % tb.index(b'\x0f\x05'))

print("OK")
