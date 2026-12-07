# KernRift Roadmap — Next Features

Post-v2.8.27. Items below are listed roughly in priority order; "Status" records
what's currently blocking each one.

---

## R0: Embedded backends — ✅ SHIPPED (v2.8.27 / v2.8.28)

Three backends landed and are merged. All three are driven by the same IR
(not SSA) as x86_64/arm64 — no second front end.

- **RISC-V RV32IMC** (v2.8.27) — encoders, s0–s11 colour map, ALU/loads/stores/
  compares/branches/calls, RV32M mul-div, the C compressed extension as a
  non-branch peephole, and a UART hello that boots under `qemu-system-riscv32
  -machine virt`. v2.8.28 added the hosted path: ELF32 executables, syscall
  lowering, `mmap2`-backed `IR_ALLOC`, an Elf32 relocatable `.o` writer,
  `R_RISCV_CALL_PLT` cross-object linking, and an RV32IMC disassembler for
  `--emit=asm`.
- **Xtensa LX6** (v2.8.28) — encoders with density forms, literal pools, CALL0
  frames, PIC address infra, real `.bss`, inline asm, function pointers, and
  the `STRLEN`/`STR_EQ`/`FMT_UINT`/`MEMSET`/`MEMCPY`/`MEMCMP` intrinsics.
  Freestanding feature-complete; boots under `qemu-system-xtensa`.
- **ESP32 machine target, M1** (v2.8.28) — `--target=esp32` emits an esp-image
  the mask ROM loads directly from flash `0x1000`. RAM-only: 127 KiB IRAM for
  code, 192 KiB DRAM for data/bss/stack with 4 KiB reserved stack headroom, and
  a compile-time guard that refuses to place byte-addressable data in
  32-bit-access-only IRAM. Hardware-validated on an ESP32-D0WD-V3.

**Known gaps, tracked not hidden:** no floating point (no FPU on either
target), no 64-bit integers (4-byte word), and no `IR_ALLOC` on the
freestanding paths — so structs and `alloc()` work only on hosted riscv32.
`--emit=lkm` also gained its first test coverage in v2.8.28
(`tests/helpers/lkm_check.py`).

**Also tracked: arm64 `in`/`out` asm constraints — ✅ NOW IMPLEMENTED; the
`@naked` half is still open.** Re-measured 2026-09-26. The constraints work:

    fn add_via_asm(u64 a, u64 b) -> u64 {
        u64 r = 0
        asm { "add x9, x0, x1" } in(a -> x0, b -> x1) out(x9 -> r)
        return r
    }

returns 42 for `(40, 2)` under `qemu-aarch64`, and the rejection message is
arm64-aware rather than x86-only — `unknown arm64 inline-asm constraint register
'zz9' (want x0-x30)`. So the doc/implementation mismatch below is closed, and
LANGUAGE.md's list of `x0`…`x30` is now simply correct.

**What is still open is the `@naked` escape hatch**, and it no longer matters
much now that the constraints work — but the diagnostic is actively misleading:

    @naked
    fn readctr() -> uint64 { asm { "mrs x0, cntvct_el0" }  asm { "ret" } }

    error: function may not return a value on all paths — add a final
    else/return after the conditional

There is no conditional. The all-paths-return check runs before naked-ness is
considered, and its message assumes the ordinary cause. Whether `@naked` *should*
be allowed on a value-returning body is a real question — the compiler cannot
verify that the asm sets `x0` — but the message should say which rule refused and
why, not suggest an edit that cannot apply.

The original report follows, kept because it records what the workaround in
ApexRift was and why.

**(Historic) arm64 `in`/`out` asm constraints are documented, not
implemented.** Found porting ApexRift's crash record to native arm64 (not an
embedded target, but the same IR). `docs/LANGUAGE.md:1593` lists `x0`…`x30` as
valid ARM64 register names for `in`/`out` clauses, and that section's own
Limitations list does not exclude them — but `krc2 --arch=arm64` rejects any
such constraint with `unknown inline-asm constraint register 'x0' (want rax
rcx rdx rbx rsp rbp rsi rdi r8-r15)`: the accepted set is x86-only regardless
of `--arch`. This is a doc/implementation mismatch, not just a missing
feature. The natural escape hatch, `@naked` on a value-returning function, is
also blocked — the all-paths-return check runs before naked-ness is
considered, so `@naked fn f() -> uint64 {...}` fails "may not return a value
on all paths" even when the body is one asm block that sets the return
register (`docs/CHEATSHEET.md:257` shows only the void form). Net effect: no
supported way to read an arm64 system register into a KernRift variable —
`arch/arm64/a64_sysreg.kr` in ApexRift works around it by storing the
register to memory from asm and reading it back with `load64`, an unchecked
x0-liveness assumption verified once by disassembly rather than by the
language. Cheapest fix first: correct LANGUAGE.md's Limitations list; then
allow `@naked` on an all-asm value-returning body; then implement the ARM64
constraint registers already documented. **Status: the third item shipped and
the first is moot; only the `@naked` item remains** — see the note above. Filed
2026-08-21 (KernRift @ 466a2e7); full repro in ApexRift's
`.superpowers/sdd/2026-08-21-crash-record-on-phone/kernrift-gap-report.md`.

### R0-next: ESP32 M2 — second-stage bootloader

M1 is RAM-only, which caps a program at the 127 KiB IRAM window. M2 is the
flash-XIP path: a second-stage bootloader, a partition table, and cache-mapped
execution from flash.

**Status:** Not started.

---

## R1: Fix IR ARM64 `compile_fat` miscompile — ✅ RESOLVED 2026-04-19

**Root cause:** The IR ARM64 backend never implemented passing the 9th+
function argument on the caller's stack under AAPCS64. `compress_pair_best`
takes 9 parameters; the 9th (`out_pair_len_ptr`) landed on an
uninitialized caller-stack slot, and storing through it segfaulted.
The bug was silent on x86_64 (stack-spill is emitted there) and on
qemu-arm64 (different stack layout) — it only surfaced natively on
ARM64 hardware.

**Fix:** `src/ir_aarch64.kr` now reserves `IR_A64_OVERFLOW_RESERVE = 128`
bytes at the bottom of every function's frame. Spill slots, scratchpad
and saved-register regions shift up by that amount so spill offsets
stay stable across calls. IR_ARG for the 9th+ parameter STRs directly
to `[SP + (idx-8)*8]` — no SUB/ADD SP around the call, which was what
broke every earlier attempt (SUB SP would invalidate every spill slot
the same instruction needed to read from). Callee reads via the
unchanged `[SP + frame_size + (idx-8)*8]` and gets the right value.

**Validated:** Redmi Note 8 Pro, Android 11, arm64-v8a, via ADB.
Default 8-slice fat compile of `hello.kr` and full krc self-compile
both succeed (was SIGSEGV before). Deterministic 3/3. 433/433 tests
pass on x86_64; bootstrap fixed-point held at 1395040 bytes.

**Follow-up done:** Makefile and `.github/workflows/release.yml` no
longer pass `--legacy --arch=arm64` for any slice — all krc ARM64
variants now ship built through the IR backend. krc-linux-arm64
dropped from 996 KB → 879 KB (-12%).

---

## R2: IR x86_64 size regression — ✅ RESOLVED v2.8.24

IR-compiled x86_64 krc was 10–34 % larger than legacy. Three landings
closed and reversed the gap:

- **v2.8.21 RA work:** partial used-callee-save prologue (only push the
  callee-saves a function actually colors into) plus a cross-register
  spill-reload peephole (`mov rax, [rsp+8] ; mov rcx, rax` →
  `mov rcx, [rsp+8]`).
- **v2.8.24 inliner:** AST-level pass folds pure single-expression
  callees into call sites; DCE drops the unused originals (with a
  `dce_keep_all` flag for `--emit=obj/asm/ir` so symbols still appear).
- **v2.8.24 Briggs/George coalescer:** the graph-coloring RA collapses
  `vN = copy vM` whose live ranges don't interfere; the redundant
  `mov rN, rN` is dropped at emit time. Briggs is the conservative
  gate; George is a less-conservative fallback gated to K ≥ 8.

Net result on krc.kr self-compile: IR is **smaller** than legacy on
both architectures (linux x86_64: 1.15 MB IR vs 1.20 MB legacy;
linux arm64: 0.83 MB IR vs 1.04 MB legacy).

---

## R3: IR ARM64 runtime misfeatures

v2.8.8 closed str_eq, atomic_*, memcmp, f32 conversion, fmt_f64 padding,
and div-by-zero. Residual native-ARM64 CI failures suggest at least:

- `device_block_read_write` — uses `syscall_raw(mmap, 0x66666000, ...)`
  at an absolute VA that qemu-user can't honor; verify on real hardware.
- Compile-time fat-binary `custom_fat_smaller` — part of R1 above.

**Status:** waiting on hardware.

---

## R4: Compiler Diagnostics — self-aware error detection

Now that `cli_envp` / `--debug` div-by-zero / typed `bool` / typed
`char` / f-strings are in, the remaining diagnostics polish:

- **Type mismatch** — reject f64 assigned to u64 without explicit
  conversion (partial: strict `bool`/`char` already catch this class).
- **Uninitialized variables** — warning when a local is read before
  any write on all paths.
- **Array bounds checking** — opt-in runtime check for `arr[i]`
  under `--debug`.
- **Null pointer dereference** — opt-in runtime check for
  `load*`/`store*` under `--debug`.
- **Implicit truncation** — warning on `u8 b = some_u64`.
- **Unused variables** — warning for declared-but-never-read locals.

Existing diagnostics already in place: undeclared identifier,
missing-return path, unreachable code after return/break/exit,
argument count, stack-frame-over-4 KB warning.

**Status:** Not started (post-R1).

---

## R5-next: Mach-O / PE debug info

ELF DWARF 5 is fully complete now. IR backend wires vregs into
DW_OP_reg<N> / DW_OP_fbreg locations; legacy backend uses
DW_OP_fbreg from named stack slots. Both backends produce the same
DWARF sections (line table, compile_unit DIE, base types,
subprograms, variables).

Remaining: the two non-ELF executable formats. Each is its own
multi-day project because neither writer was designed for dynamic
section addition — header offsets are hand-patched at fixed layout.

### Mach-O — estimated 2-3 days

The existing emit_macho_headers_{x64,a64} produces a tightly-packed
header with __PAGEZERO + __TEXT + __DATA + __LINKEDIT segments at
fixed LC offsets (the patch offsets in main.kr are 136/216/280/...).
Adding __DWARF requires either:

  1. A new LC_SEGMENT_64 after __LINKEDIT with __debug_{line,info,
     abbrev,str} sections. Involves re-packing the load-command
     table and re-patching every offset in main.kr's Mach-O branch.
  2. Writing a separate .dSYM bundle (a Mach-O with only the
     __DWARF segment) — preferred by the Apple toolchain.

Content bytes can reuse `emit_elf_debug_footer` exactly — just the
segment / load-command wrapping differs.

### PE — estimated 1-2 days

Windows native is PDB (multi-megabyte MSF container, multi-week).
Practical path: embed DWARF in PE sections named `.debug_info` etc.
with `IMAGE_SCN_LNK_INFO | IMAGE_SCN_MEM_DISCARDABLE` flags. GDB on
Wine and MinGW-side tooling read this fine; MSVC's debugger does
not — if MSVC support matters, PDB is the only path.

The existing emit_pe_headers_{x64,a64} layout also uses hand-patched
section-table offsets; adding 4 debug sections means resizing the
section table and re-offsetting .text / .data / .idata RVAs.

### IR-backend variable locations — DONE

Landed in 7c1d0d4. ir_snapshot_debug_vars walks ir_var_map after
regalloc; each var records a DW_OP_reg<N> location if it has a
physical register, or DW_OP_fbreg <spill-offset> if spilled. GDB
reads both forms correctly on the default backend.

## R5: Debug symbols (DWARF + PDB) — ELF MVP RESOLVED 2026-04-19

Landed in a450a76..c1accfa:
- `.debug_line` / `.debug_abbrev` / `.debug_str` / `.debug_info` for ELF
- IR backend wired to record source tokens per instruction
- `DW_TAG_subprogram` DIEs per function with low_pc/high_pc/decl_line
- `DW_LNS_set_prologue_end` flag on first real statement
- `DW_TAG_base_type` DIEs for u8/u16/u32/u64/i8/i16/i32/i64/f32/f64/bool
- `DW_TAG_variable` DIEs for legacy backend locals + params
- GDB `info functions`, `info locals`, `break <fn>` all work

Gaps tracked in "R5-next" above (Mach-O/PE, IR-backend variable
locations). ELF is the default target and fully debuggable now.

---

## R6: JIT / "living compiler" mode

Currently `krc lc` analyses source and reports patterns. A next step is
a REPL-ish mode that lowers and executes expressions immediately using
the IR backend's in-memory buffer.

**Status:** Not started.

---

## Completed since earlier drafts

- ~~F6: Custom fat binary pairs~~ — shipped in v2.8.x via `--targets=`
- ~~F4: IR Optimizer + Register Allocator~~ — shipped in v2.8.2;
  constant folding, DCE, CSE, graph-coloring regalloc, liveness
- ~~Strict `bool` type~~ — v2.8.3
- ~~Strict `char` type and `'x'` literals~~ — v2.8.3
- ~~Typed `print` / `println` pipeline (fmt_f64, fmt_bool)~~ — v2.8.3
- ~~Variadic `print` / `println`~~ — v2.8.3
- ~~f-string interpolation~~ — v2.8.3
- ~~`compile_fat` 18 GB RSS leak~~ — v2.8.6
- ~~LICM (loop-invariant code motion)~~ — v2.8.22
- ~~Partial used-callee-save prologue + spill-reload peephole~~ — v2.8.21
- ~~Three IR memory leaks (RSS −96–99 %)~~ — v2.8.23
- ~~AST-level function inliner~~ — v2.8.24
- ~~Briggs/George copy coalescing~~ — v2.8.24
- ~~3.3× faster self-compile (1342 → 406 ms)~~ — v2.8.27
- ~~RISC-V RV32IMC backend~~ — v2.8.27 (freestanding) / v2.8.28 (hosted, `.o`, disasm)
- ~~Xtensa LX6 backend~~ — v2.8.28
- ~~ESP32 machine target (M1, RAM-only)~~ — v2.8.28
- ~~Builtin shadowing is a hard error, `@builtin_override` to opt in~~ — v2.8.28
- ~~Growable buffers (IR arena, BB lists, struct/field tables, import paths)~~ — v2.8.28

---

## Known small issues

- ARM64 f16 conversions not implemented (test gated on x86_64 only).
- `naked_fn` / `asm_*` tests are x86-only (inline asm uses raw x86
  opcodes); already gated on `$ARCH != aarch64` in `tests/run_tests.sh`.

## R7: inline asm — missing x86 cache instructions, and raw hex is not arch-checked

Found while giving ApexRift's crash record a durable write path
(`arch/x86_64/x86_cache.kr`, `arch/arm64/a64_sysreg.kr`). Two separate
problems, both measured against the pinned `krc2`.

### R7a — the x86 textual assembler knows no cache-maintenance instruction

**DONE (branch x86-cache-mnemonics).** Measured against current main, the premise
below was already partly stale: `sfence`, `lfence`, `mfence` and `clflush [rax|rcx|rdx|rbx|rsi|rdi]`
were assembled. Added: `wbinvd` (0F 09), `invd` (0F 08), `ud2` (0F 0B), and a general
`clflush [reg]` / `clflush [reg+disp]` (0F AE /7; every 64-bit base incl. r8-r15, rsp/r12 SIB,
rbp/r13 forced disp8, disp8 or disp32 chosen by size). Index/scale, negative
displacements and 32-bit bases are refused. An `--arch=arm64` build refuses every one with the
"LOOKS LIKE x86_64 ASSEMBLY" hint. Still open: `clflushopt`, `clwb` (not requested), and R7b.
The text below is the original report, kept for history.

```
$ cat t.kr
fn p(uint64 a) { asm { "clflush [rax]" } in(a -> rax) }
$ krc2 --arch=x86_64 --target=none --freestanding --emit=image ... t.kr
error: unrecognized asm instruction 'clflush [rax]'
  hint: use raw hex bytes instead, e.g. asm("0x48 0xD3 0xE0")
```

`clflush`, `sfence`, `mfence` and `wbinvd` are all rejected. Every one of them
is required by any program that has to make a store outlive a reset — which for
a freestanding target is not a niche case, it is what a crash record, a
persistent log and a DMA descriptor ring all need. The workaround is raw hex
(`0x0F 0xAE 0x38` for `clflush (%rax)`, from llvm-mc), which works and is what
ApexRift ships, but it moves the encoding out of the compiler's sight — see
R7b for why that matters more than it sounds.

`clflushopt`, `clwb` and `lfence` are in the same family and presumably also
missing; only the four above were measured.

### R7b — raw hex bypasses the arch check, silently

Textual instructions are validated against `--arch`. Raw hex is not, and the
result is not even a faithful byte copy:

```
$ cat m.kr
fn p(uint64 a) { asm { "0x0F 0xAE 0x38" } in(a -> rax)  asm { "0x0F 0xAE 0xF8" } }
fn main() -> uint64 { p(0x1000)  return 0 }
$ krc2 --arch=arm64 --target=none --freestanding --emit=image --image-header ... m.kr
image: arch=arm64 entry=204 filesz=224 memsz=224     # no error, no warning
```

The emitted arm64 bytes are `38 00 ae 00  f8 00 ae 00` — the x86 backend takes
space-separated bytes while the arm64 backend takes one 32-bit word per token,
so the same source text means different things per target and neither says so.
A file of x86 raw hex built for arm64 produces a working binary full of
nonsense.

The `in(...)`/`out(...)` constraints do not help: x86 register names are the
only names accepted on any target (`in(a -> rax)` above compiles clean for
arm64, and `x0` is rejected for arm64 — the mirror-image complaint already
recorded in `docs/LANGUAGE.md:1593` vs. what the compiler implements). So there
is no way to write a raw-hex asm block that refuses to build for the wrong
architecture.

Either fix resolves it: make the textual assembler cover these instructions
(R7a), or tag raw-hex blocks with the architecture they were written for and
reject a mismatch. The second is the more general fix — raw hex will always be
the escape hatch for something.

## R8: a local array over 4096 bytes silently becomes a heap allocation

Measured with the pinned `krc2`, `--arch=x86_64 --target=none --freestanding`:

```c
fn f() -> uint64 { u8[4096] b  uint64 p = b  store8(p, 1)  return load8(p) }   // builds
fn f() -> uint64 { u8[4097] b  uint64 p = b  store8(p, 1)  return load8(p) }   // fails
```

The threshold is exactly 4096; 4097, 5000, 6144, 8191 and 8192 all fail. Above
it the local is lowered to `alloc()`, and in a freestanding image the failure
surfaces as:

```
error: --target=none: SYSCALL reached the emitter from 'alloc': there is no
operating system to trap into on bare metal.
```

The lowering itself is defensible — a 64 KB stack frame in a kernel is worse
than a heap allocation. **The diagnostic is not.** It names neither the array,
nor the function, nor the size, nor the threshold, so the message a user gets
for writing one array one byte too large is a claim about `alloc` and system
calls, which is not a thing their code mentions. Found while writing ApexRift's
USB pipe tests (`u8[8192]` for a drain buffer); the cause took a threshold
bisection to establish.

Either fix works:

- report it at the declaration — "local array `tbuf` is 8192 bytes, over the
  4096-byte limit for stack locals; declare it `static`" — which is a message
  that names the fix;
- or, for `--freestanding`, refuse the implicit heap lowering outright with that
  same wording, since there is no heap on that target and the allocation could
  never have worked.

The second is the better default: silently moving a freestanding kernel's buffer
to a heap that does not exist is not a lowering, it is a build that cannot link.
