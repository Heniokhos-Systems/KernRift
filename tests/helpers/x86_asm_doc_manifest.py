#!/usr/bin/env python3
"""x86_asm_doc_manifest.py <codegen.kr> <LANGUAGE.md> -- row lang_doc_x86_asm_list_complete.

Every form the x86_64 inline assembler accepts must be in LANGUAGE.md section
14's x86_64 list (#333). Extracting the keywords of `fn asm_emit_x86` alone
cannot say which forms exist: some asm_match calls test at a non-zero offset
(a sub-form of an earlier keyword), the single keyword `mov ` hides several
forms, and `clflush` has one keyword per register. So this file DECLARES the
mapping, keyword (with the offset expression it is matched at) -> the doc
form(s) it implements, and the check is:

  1. every `asm_match(sptr, <off>, "<kw>"` inside asm_emit_x86 has an entry
     in MANIFEST, and every entry is still in the function: anything unmapped
     or stale is exit 2 -- the table is extended deliberately, never guessed;
  2. a keyword argument that is not a string literal is exit 2 (it would drop
     out of the extraction silently);
  3. every doc form of every entry appears, verbatim and in backticks, in the
     x86_64 part of section 14's "Supported instructions" (from `**x86_64**`
     to `**ARM64**`): exit 1 naming the missing ones.

Entries mapped to () are sub-checks of another form (a refusal), not forms.
Prints one summary line; exit 0 = complete.
"""
import re
import sys

MANIFEST = {
    ('0', 'nop'): ('`nop`',), ('0', 'ret'): ('`ret`',), ('0', 'hlt'): ('`hlt`',),
    ('0', 'cli'): ('`cli`',), ('0', 'sti'): ('`sti`',), ('0', 'int3'): ('`int3`',),
    ('0', 'int 0x'): ('`int 0xNN`',), ('0', 'pause'): ('`pause`',),
    ('0', 'push '): ('`push <reg>`',), ('0', 'pop '): ('`pop <reg>`',),
    ('0', 'call '): ('`call <reg>`',), ('0', 'jmp '): ('`jmp <reg>`',),
    # `mov ` opens six forms; the gs: load is the asm_contains(", gs:[") arm
    # and the two base-register memory forms are asm_x86_mem_mov's (FT-K10)
    ('0', 'mov '): ('`mov <reg>, <reg>`', '`mov <reg>, cs`', '`mov <reg>, [rsp+d]`', '`mov <reg>, gs:[d]`',
                    '`mov <reg>, [<reg>]`', '`mov [<reg>], <reg>`'),
    ('cs_s', 'cs'): ('`mov <reg>, cs`',),
    ('m_s', '[rsp+'): ('`mov <reg>, [rsp+d]`',),
    ('0', 'rdrand '): ('`rdrand <reg>`',), ('0', 'rdseed '): ('`rdseed <reg>`',),
    ('0', 'setc '): ('`setc <reg>`',),
    ('0', 'cpuid'): ('`cpuid`',), ('0', 'rdtsc'): ('`rdtsc`',),
    ('0', 'rdmsr'): ('`rdmsr`',), ('0', 'wrmsr'): ('`wrmsr`',),
    ('0', 'iretq'): ('`iretq`',), ('0', 'sysretq'): ('`sysretq`',), ('0', 'sysret'): ('`sysret`',),
    ('0', 'sfence'): ('`sfence`',), ('0', 'lfence'): ('`lfence`',), ('0', 'mfence'): ('`mfence`',),
    ('0', 'clflush [rax]'): ('`clflush [rax|rbx|rcx|rdx|rsi|rdi]`',),
    ('0', 'clflush [rcx]'): ('`clflush [rax|rbx|rcx|rdx|rsi|rdi]`',),
    ('0', 'clflush [rdx]'): ('`clflush [rax|rbx|rcx|rdx|rsi|rdi]`',),
    ('0', 'clflush [rbx]'): ('`clflush [rax|rbx|rcx|rdx|rsi|rdi]`',),
    ('0', 'clflush [rsi]'): ('`clflush [rax|rbx|rcx|rdx|rsi|rdi]`',),
    ('0', 'clflush [rdi]'): ('`clflush [rax|rbx|rcx|rdx|rsi|rdi]`',),
    ('0', 'syscall'): ('`syscall`',), ('0', 'pushfq'): ('`pushfq`',), ('0', 'popfq'): ('`popfq`',),
    ('0', 'cld'): ('`cld`',), ('0', 'std'): ('`std`',),
    ('0', 'in al, dx'): ('`in al, dx`',), ('0', 'in ax, dx'): ('`in ax, dx`',), ('0', 'in eax, dx'): ('`in eax, dx`',),
    ('0', 'out dx, al'): ('`out dx, al`',), ('0', 'out dx, ax'): ('`out dx, ax`',), ('0', 'out dx, eax'): ('`out dx, eax`',),
    ('0', 'inb'): ('`inb`',), ('0', 'inw'): ('`inw`',), ('0', 'ind'): ('`ind`',),
    ('0', 'outb'): ('`outb`',), ('0', 'outw'): ('`outw`',), ('0', 'outd'): ('`outd`',),
    ('0', 'mov cr0, rax'): ('`mov cr0|cr2|cr3|cr4, rax`',), ('0', 'mov cr2, rax'): ('`mov cr0|cr2|cr3|cr4, rax`',),
    ('0', 'mov cr3, rax'): ('`mov cr0|cr2|cr3|cr4, rax`',), ('0', 'mov cr4, rax'): ('`mov cr0|cr2|cr3|cr4, rax`',),
    ('0', 'mov rax, cr0'): ('`mov rax, cr0|cr2|cr3|cr4`',), ('0', 'mov rax, cr2'): ('`mov rax, cr0|cr2|cr3|cr4`',),
    ('0', 'mov rax, cr3'): ('`mov rax, cr0|cr2|cr3|cr4`',), ('0', 'mov rax, cr4'): ('`mov rax, cr0|cr2|cr3|cr4`',),
    ('0', 'lgdt [rax]'): ('`lgdt [rax]`',), ('0', 'lidt [rax]'): ('`lidt [rax]`',), ('0', 'sidt [rax]'): ('`sidt [rax]`',),
    ('0', 'invlpg [rax]'): ('`invlpg [rax]`',), ('0', 'ltr ax'): ('`ltr ax`',),
    ('0', 'push gs:['): ('`push gs:[d]`',), ('9', '-'): (),
    ('0', 'mov gs:['): ('`mov gs:[d], <reg>`',), ('8', '-'): (),
    ('0', 'swapgs'): ('`swapgs`',),
}


def main(argv):
    if len(argv) != 3:
        print(__doc__)
        return 2
    src = open(argv[1], encoding='utf-8', errors='replace').read()
    m = re.search(r'^fn asm_emit_x86\(.*?^}', src, re.S | re.M)
    if not m:
        print('x86_asm_doc_manifest: no fn asm_emit_x86 in %s' % argv[1])
        return 2
    body = m.group(0)
    found, nonlit = set(), []
    for cm in re.finditer(r'asm_match\(\s*sptr\s*,\s*([^,]+?)\s*,\s*("(?:[^"\\]|\\.)*"|[^,"]+?)\s*,', body):
        off, kw = cm.group(1), cm.group(2)
        if not (kw.startswith('"') and kw.endswith('"')):
            nonlit.append(kw)
            continue
        found.add((off, kw[1:-1]))
    if nonlit:
        print('x86_asm_doc_manifest: NON-LITERAL KEYWORD: %s' % ', '.join(nonlit))
        return 2
    unmapped = sorted(found - set(MANIFEST))
    stale = sorted(set(MANIFEST) - found)
    if unmapped or stale:
        if unmapped:
            print('x86_asm_doc_manifest: UNMAPPED: %s' % ', '.join('%s@%s' % (k, o) for o, k in unmapped))
        if stale:
            print('x86_asm_doc_manifest: STALE: %s' % ', '.join('%s@%s' % (k, o) for o, k in stale))
        return 2
    doc = open(argv[2], encoding='utf-8', errors='replace').read()
    s14 = doc.find('## 14. Inline assembly')
    a = doc.find('**x86_64**', s14)
    b = doc.find('**ARM64**', a)
    if s14 < 0 or a < 0 or b < 0:
        print('x86_asm_doc_manifest: no section-14 x86_64 list in %s' % argv[2])
        return 2
    sect = doc[a:b]
    forms = sorted({f for v in MANIFEST.values() for f in v})
    missing = [f for f in forms if f not in sect]
    if missing:
        print('x86_asm_doc_manifest: %d of %d forms missing from section 14: %s' % (len(missing), len(forms), ' '.join(missing)))
        return 1
    print('x86_asm_doc_manifest: %d keywords, %d doc forms, all in section 14' % (len(found), len(forms)))
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
