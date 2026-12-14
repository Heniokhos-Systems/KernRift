# KernRift — ABI Stability Policy

This document defines what "ABI compatibility" means in KernRift, which
versions are compatible with which, and what we promise not to break
between releases.

The current release is **v2.12.1**. KernRift is pre-1.0. The policy below
describes what we do today; it will tighten at 1.0.

## Scope of the ABI

"ABI" in KernRift covers five distinct interfaces. Each has its own
stability story.

### 1. Calling convention (between KernRift functions)

This is the contract between a caller and a callee compiled by the same
`krc` build. It includes register assignments, argument passing,
return values, stack layout, and struct packing.

All eight fat-binary targets, as `compile_fat` names its slices, plus the four
32-bit / embedded backends:

| Target                | Convention                                                | Stable? |
|-----------------------|-----------------------------------------------------------|---------|
| Linux x86_64          | System V AMD64                                            | Yes     |
| Linux AArch64         | AAPCS64                                                   | Yes     |
| macOS x86_64          | System V AMD64                                            | Yes     |
| macOS AArch64 (ARM64) | AAPCS64 (Apple variant — arg spill rules)                 | Yes     |
| Windows x86_64        | Microsoft x64                                             | Yes     |
| Windows AArch64       | Microsoft ARM64                                           | Yes     |
| Android AArch64       | AAPCS64                                                   | Yes     |
| Android x86_64        | System V AMD64                                            | Yes     |
| Linux / Android ARM32 | AAPCS32 softfp (4-byte word, even-slot 64-bit align, sret)| Yes     |
| Linux / Win32 x86     | i386 SysV cdecl (`ret 4` sret) / Win32 stdcall IAT, 4B    | Yes     |
| Linux / raw riscv32   | RV32 ILP32 (≤8B regs, >8B ptr/sret; #307 closed), 4B      | Yes     |
| Freestanding xtensa   | CALL0, 4-byte word                                        | Yes     |

**Their word size is 4 bytes, not 8.** 64-bit integers (`u64`/`i64`) and
hardware `f64` (`arm32`/`x86`/`riscv32`) are legalized into `(lo, hi)` 32-bit
register pairs following each platform's 32-bit C ABI (including AAPCS32
even-slot alignment on `arm32` and bidirectional struct-by-value C ABI verified
against `clang` + `ld.lld` on `arm32`, `x86`, and `riscv32`).

**One convention is chosen by the emit mode, not the target,** and it catches
people out: `call_ptr` uses System V on `--emit=image` and Microsoft x64 on
`--emit=uefi` for the same `--arch=x86_64`, because UEFI's own calling
convention is Microsoft's. A hand-built blob entered through `call_ptr` must
take its arguments from the right registers for the mode it was built in.

**Promise.** The calling convention for each target follows the platform
ABI exactly. A KernRift `fn foo(u64 a, u64 b) -> u64` can be called from
C, and vice versa, as long as the C signature matches.

**Not covered.** Types that the platform ABI treats specially (`_Complex`,
`long double`, C++-style non-trivial structs) are not representable in
KernRift. If you need them, use `extern "C"` wrappers on the C side.

### 2. Struct layout

| Rule                                                         | Status |
|--------------------------------------------------------------|--------|
| Fields laid out in declaration order.                        | Stable |
| No padding between fields.                                   | Stable — KernRift structs are packed by default. |
| `@packed` annotation is accepted but currently a no-op (packing is already the default). | Stable |
| Struct size = sum of field sizes.                            | Stable |
| Cross-language struct interop with C: add explicit padding fields to match C's natural alignment. | Documented in `docs/LANGUAGE.md`. |

### 3. IR bytecode

IR is the in-memory representation consumed by the IR backend. **IR is
not a stable interface.** We add, remove, and renumber opcodes between
minor releases. The current opcode catalog is documented in
`docs/IR_REFERENCE.md` for the release it ships with.

If you need a stable target-independent format, compile to object files
(`--emit=obj`) instead.

### 4. stdlib (`std/*.kr`)

Functions exported by `std/io.kr`, `std/mem.kr`, `std/string.kr`, etc.

**Additive changes** (new functions) — any release.

**Breaking changes** (signature or semantic change to an existing
function) — bump minor version (2.x.y → 2.(x+1).0). Deprecation notice
in one release before removal, when feasible.

Currently frozen: all helpers documented in `docs/ERROR_HANDLING.md`
(`opt_some`, `opt_none`, `opt_is_some`, `opt_unwrap`, `is_errno`,
`get_errno`).

### 5. Compiler flags and command-line interface

| Flag                     | Stability |
|--------------------------|-----------|
| `--emit=<format>`        | Stable — the accepted spellings are an additive set; none has ever been removed. `krc --emit=<garbage>` prints the whole list, and the suite pins that list against the compiler's own arms both ways (`emit_valid_list_is_complete`). This row used to read `--emit=exe/obj/asm/ir`, which named a spelling (`exe`) the compiler has never accepted and omitted the other 27 it does. |
| `--target=<name>`        | Stable — selects the OS and, absent `--emit=`, its container (ELF, Mach-O, PE, Android PIE; with `--freestanding`, macOS/Windows keep the ELF carrier) |
| `--legacy`               | Stable during the IR migration; may become a no-op later. |
| `--coalesce` / `--no-coalesce` | Stable surface — the heuristic may change. |
| `--O0`                   | Stable surface — the underlying optimizations may change. |
| `--check=<list>`         | Experimental — not yet present; reserved. |

`--target=` takes a **name**, not an LLVM-style triple. The accepted values
are exactly:

| Value | Meaning |
|-------|---------|
| `linux` | Linux (the default) |
| `macos`, `darwin` | macOS |
| `windows`, `win` | Windows |
| `android` | Android |
| `esp32` | ESP32 (Xtensa LX6) esp-image; requires `--arch=xtensa --freestanding` |
| `none` | Bare metal — no OS at all. `get_target_os()` answers `4`, `get_arch_id()` answers 9-12, and the OS-provided builtins are refused rather than silently lowered. Required by `--emit=image` and `--emit=uefi`. |

Anything else is a hard error. (`none` was missing from a table that said
"exactly" for the whole of its first release; the omission is recorded rather
than quietly patched, because a list claiming exactness is the shape that
hides an addition.) A triple such as `aarch64-linux-android` has
never been accepted — before v2.8 it matched nothing, fell through the
dispatch chain and was silently ignored, producing a default-target binary.
It is now rejected outright. Note that `--target=` selects the **OS** (or, for
`esp32`, the machine target); the instruction set is selected separately with
`--arch=`.

**Flag combinations.** An `--emit=` must agree with `--target=` (the OS it
builds for) and with `--arch=` (when its spelling names an architecture, such
as `win-arm64`); `--targets=` is exclusive of `--arch=`, a hosted `--target=`,
`--emit=` and `-c`, and an unknown, upper-case or empty `--targets=` name is an
error; `-g` is accepted only where DWARF is emitted (x86_64/arm64 ELF
executables). A combination that would silently drop a typed flag is refused
(exit 1) rather than built, and so is a flag `krc` does not know; LANGUAGE.md §20
has the rules.

Removing or renaming a flag requires a minor-version bump. Changing the
*default* value of a flag (e.g., `--coalesce` becoming `--no-coalesce`) also requires a
minor-version bump.

## Versioning scheme

KernRift uses MAJOR.MINOR.PATCH.

- **PATCH** (2.8.14 → 2.8.15) — bugfixes, new stdlib symbols, new IR opcodes
  (IR is not stable), doc fixes. No removals. Existing programs keep
  compiling and running unchanged.
- **MINOR** (2.8.x → 2.9.0) — intentional breaking changes: removed stdlib
  functions, changed defaults, changed struct layout rules, syntax tweaks,
  anything that could break an existing source file. Announced in the
  `CHANGELOG.md` "Breaking changes" section.
- **MAJOR** (2.x.y → 3.0.0) — reserved for the 1.0-equivalent stabilization
  milestone. At 1.0, the scope of "ABI" in this document becomes a hard
  contract.

## What is explicitly **not** stable

- **IR opcode numbers.** Don't hand-write IR.
- **Name mangling.** KernRift has none today; if we add it, it will not be
  retroactively stable.
- **Symbol visibility rules.** Currently, everything is global and
  externally visible. The `@export` annotation is accepted but does not
  change behavior. This will change.
- **Debug info format.** No DWARF / CodeView yet; the roadmap calls for
  DWARF 4 eventually. Format will stabilize separately from source.
- **Allocator behavior.** `alloc` / `dealloc` call through to
  `mmap` + a slab today. Programs must not rely on consecutive allocations
  returning nearby pointers, nor on freed memory being immediately
  reusable.
- **Error messages.** Both text and exit codes can change in any release.

## Cross-compilation compatibility

A KernRift program compiled for target A and a KernRift program compiled
for target B are fully ABI-compatible *only* when:

1. `A == B`, OR
2. Both targets share the same platform ABI (e.g., Linux x86_64 and
   Alpine x86_64), AND
3. Both were built by the same `krc` version, OR versions that share
   the same MINOR (2.8.x ↔ 2.8.y).

Fat binaries (KrboFat v2) work across targets by shipping one slice per
target; they do not attempt to unify the ABI.

## Breaking-change process

Breaking changes require, in order:

1. A discussion issue on GitHub with a "breaking" label.
2. A deprecation period of at least one MINOR release, when feasible.
3. A `CHANGELOG.md` entry under "Breaking changes" with migration notes.
4. A migration guide in `docs/migrations/` for non-trivial changes.

Emergency breakage (security, correctness) may skip step 2 with a
rationale in the changelog entry.

## Reporting ABI bugs

If a KernRift program calls into C (or vice versa) and the ABI appears
violated, that is a bug. Reproduce with:

```
$ krc --emit=asm file.kr -o file.s
$ # compare the generated prologue / epilogue against the ABI spec
```

File at https://github.com/Heniokhos-Systems/KernRift with the `.kr` source, the `.s`
output, and the `--arch=` / `--target=` flags you used.
