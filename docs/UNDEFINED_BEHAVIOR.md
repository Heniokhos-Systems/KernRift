# KernRift — Defined vs Undefined Behavior

This table lists every operation whose semantics a systems programmer might
reasonably want to rely on, and says whether KernRift gives it a defined
meaning, leaves it unspecified, or treats it as undefined.

- **Defined** — the compiler guarantees this behavior across all supported
  targets. Safe to rely on.
- **Implementation-defined** — the behavior is consistent within a target
  but may differ between x86_64, AArch64, Linux, macOS, Windows, Android.
- **Unspecified** — the compiler picks one of several reasonable behaviors.
  Don't rely on which one.
- **Undefined** — the program is invalid. The compiler makes no promise —
  including that "nothing happens." Do not write code that depends on it.

The tier table is the canonical reference; the notes beneath explain the
reasoning for anything non-obvious.

## Integer arithmetic

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| `u64` / `u32` / `u16` / `u8` add / sub / mul overflow | Defined | Two's-complement wrap in all modes. The default IR backend emits no overflow checks even under `--debug`; the `--legacy` backend's `--debug` add/sub guard tests the *signed*-overflow flag (`jno` / `b.vc`), so unsigned carry never traps. |
| `i64` / `i32` / `i16` / `i8`  add / sub / mul overflow | Defined in release; trap under `--legacy --debug` | Two's-complement wrap in release. Signed add/sub overflow traps with `exit(1)` only on the legacy backend under `--debug`; the default IR backend wraps in all modes. |
| Divide / modulo by zero                 | **Undefined** | x86 raises `#DE` (SIGFPE); ARM64 returns 0 for both `udiv` and `sdiv` (ARMv8 division never traps). Under `--debug`, the ARM64 IR backend and the legacy backend (both arches) emit an explicit `exit(1)` guard; the x86_64 IR backend has no check (you get the hardware SIGFPE). |
| Divide `INT_MIN / -1`                   | **Undefined** | x86 traps; ARM64 produces `INT_MIN`. |
| Shift by amount `>= bit-width`          | **Undefined** | x86 masks the count mod 64 / 32; ARM64 masks mod 64 / 32. Results differ between targets. The optimizer's 32-bit rotate rewrite does not change them: `(x >> n) \| (x << (32 - n))`, masked to 32 bits, gives the same result with and without `--O0` for any n, including n > 32 where `32 - n` is a negative count (#714). |
| Shift by negative amount                | **Undefined** | The count is treated as u64, so "negative" means a huge positive shift. |
| Signed right-shift of negative          | Defined  | Arithmetic shift (sign-extended). |
| Integer literal larger than its type    | Defined  | Truncated to the destination type at codegen. No diagnostic. |

## Floating-point

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| IEEE-754 round-to-nearest-even          | Defined  | Default rounding mode; not switched. |
| NaN / Inf / denormal                    | Defined  | Produced and propagated per IEEE-754. |
| f64 → i64 conversion overflow           | Implementation-defined | x86 produces `0x8000000000000000`; ARM64 saturates. |
| Division by zero (f32/f64)              | Defined  | Produces ±Inf or NaN per IEEE-754. No trap. |

## Memory access

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| `load8` / `load16` / `load32` / `load64` with valid address | Defined | Little-endian on all targets. |
| Unaligned load / store (non-atomic)     | Defined  | Both x86 and ARMv8 permit; a few microbenchmarks pay a penalty. |
| Unaligned atomic load / store           | **Undefined** | ARMv8 traps. x86 works but is not portable. |
| Load / store of an invalid pointer      | **Undefined** | No bounds tracking. Typically SIGSEGV. |
| Array indexing out-of-bounds            | **Undefined** in release; trap under `--debug` | Compile with `--debug` to turn every indexed access of a compile-time-sized array (stack or static) into a bounds check that `exit(1)`s on violation. Release builds elide the check. Applies to **all four** backend/arch configurations: the IR backend on x86_64 and arm64, and the legacy backend on x86_64 and arm64. The index is compared **unsigned**, so a negative-looking index from signed math becomes a huge positive and fails the check; the trap is silent (no message) and the exit status is 1 on every configuration. Both the read (`v = a[i]`) and the store (`a[i] = v`) are checked, and a constant out-of-range index is caught at **runtime** by this same check, not at compile time. Arrays whose element count is not known at compile time (a pointer, or a `T[N]` whose `N` the front end could not resolve) are not checked on any backend, and neither are arrays **of structs** — measured, `P[4] arr; arr[99].x` runs to completion on all four configurations, because a struct element goes through a separate stride-multiply path that no backend instruments. Until this landed, `codegen_aarch64.kr` had no such codegen and `--debug` was **refused** on every command line reaching it; that refusal is gone, along with the collateral loss of the overflow/divide-by-zero/null-pointer checks below, which always worked on legacy arm64. `--debug` remains refused with `--target=none`, for the unrelated reason that a failed check has no kernel to exit to on bare metal. |
| Use-after-free (`dealloc` then access)  | **Undefined** | The backing allocator is `mmap` / `HeapAlloc`; behavior varies. |
| Double `dealloc`                        | **Undefined** | Allocator-dependent. |
| Read of an uninitialized stack slot     | Unspecified | Whatever value happens to be on the stack. Not cleared by prologue. |
| Read of an uninitialized `static`       | Defined  | Zero-initialized by the loader (BSS). |
| `memcpy` with overlapping src/dst       | **Undefined** | Use `memmove` from `std/mem.kr` — it picks the right scan direction. |
| `memcpy` / `memset` with len 0          | Defined  | No-op even if the pointer is invalid. |
| Store of `bool` value other than 0/1    | **Undefined** | Only `true` (1) and `false` (0) are valid bit patterns. |

## Pointers

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| Pointer arithmetic (`ptr + offset`)     | Defined  | Byte-offset arithmetic; no type scaling. |
| Comparing pointers from different allocations | Defined | Raw u64 comparison — always well-defined. |
| Null pointer dereference (`load/store` at 0) | **Undefined** | Typically SIGSEGV on hosted targets; may be valid MMIO in freestanding. |
| Dangling pointer comparison             | Defined  | The u64 value remains. Dereferencing it is UB. |
| `unsafe { *(p as TYPE) }` outside an allocation | **Undefined** | Same as a raw deref. |

## Concurrency

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| `atomic_load` / `atomic_store` (aligned, same size) | Defined | Sequential consistency on both x86 and ARM64. ARM64 uses the acquire/release forms `LDAR` / `STLR` — **not** a `DMB ISH`, which earlier revisions of this table claimed; x86 uses an `xchg` store (implicitly locked: a full barrier) and a `mov` + `mfence` load. |
| `atomic_cas` success path               | Defined  | `atomic_cas(addr, expected, desired)` — three arguments, no out-parameter. Returns **1** when the swap happened and **0** when it did not; it does **not** return the previous value. Read the current value with a separate `atomic_load` if you need it. An earlier revision of this table described an out-param that has never existed. |
| `atomic_add` / `sub` / `and` / `or` / `xor` | Defined | Return the previous value. Sequentially consistent — an `LDAXR`/`STLXR` retry loop on ARM64, a `lock`-prefixed instruction on x86. (The `--emit=asm` disassembler labels those two encodings `ldxr`/`stxr`; the encodings themselves have the acquire/release bit set.) |
| Data race (non-atomic concurrent access) | **Undefined** | Torn reads / writes observable. |
| `dmb()` / `dsb()` / `isb()`              | Defined  | Emit the corresponding ARMv8 barrier; no-op on x86. |
| `volatile` load / store (naturally aligned) | Defined  | Not deleted, merged, hoisted or reordered across other volatiles or side effects. Which barriers an access carries depends on the backend (LANGUAGE.md §12): x86_64 (IR and `--legacy`) `mfence` after a load and before and after a store, so a store completes before anything after it; arm64 IR `LDAR` (acquire) for a load, `STLR` (release) then `dsb sy` for a store; arm64 `--legacy` `dsb sy` after a load and before and after a store, the `vstore*` builtins and the `volatile { }` block store alike; xtensa `memw` before every access and none after, so a store is ordered only before a later VOLATILE access; riscv32 a plain access with no fence, ordered only in the program order of the single in-order hart the backend assumes. These order the access itself; for ordering against another agent's non-volatile memory use `dmb/dsb/isb` or the atomics. |
| `volatile` load / store at an address not a multiple of its width | **Undefined** | As for hardware MMIO, a volatile access must be naturally aligned (u16 at an even address, u32/f32 at a multiple of 4, u64/f64 of 8). arm64 IR lowers it to `LDAR`/`STLR`, which take an alignment fault (SIGBUS) on a misaligned address; the other backends happen to complete it, riscv32 under qemu with a wrong value. No backend checks it. |

## Control flow

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| Evaluation order within an expression   | Defined  | **Left to right, address before value.** Both operands of a binary operator, all call arguments, and both sides of an assignment run in source order; for a store the whole destination address — including an indexed store's subscript — is evaluated before any of the value. `&&` / `\|\|` still short-circuit. See `docs/LANGUAGE.md` §4. This rule is newer than v2.9.0: before it, no order was specified and the backends disagreed — `arr[i()] = v()` ran the value first on all four configurations, while `*(a()) = v()` and `pts[i()].f = v()` ran the value first on the legacy backends only. |
| Calling a function pointer of wrong signature | **Undefined** | ABI mismatch — stack / regs trashed. |
| Missing `return` from a non-void function | Unspecified | The caller reads whatever register the ABI uses for the return value (usually garbage). |
| Calling a `@noreturn` function that returns | **Undefined** | Caller's frame is not restored. |
| Reaching `exit(code)`                   | Defined  | `code` is masked to 8 bits by the OS. |
| Infinite loop with no I/O               | Defined  | Not optimized away — KernRift has no "infinite loop without side-effects" UB rule. |

## Types

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| `bool` holding a value other than 0 / 1 | **Undefined** | The parser / sema accept only `true` / `false` / comparisons. `unsafe` can break this. |
| `char` holding a value outside 0..=255  | **Undefined** | Codegen narrows on store; `unsafe` can violate the invariant. |
| Enum value not in the declared set      | Defined  | Enums are plain `u64`. No tag-exhaustiveness check. |
| Struct field access via wrong struct type | **Undefined** | The compiler trusts the declared type. Reinterpretation via `unsafe` is permitted. |

## Program lifetime

| Operation                               | Status   | Notes |
|-----------------------------------------|----------|-------|
| Recursion                               | Defined  | Limited only by stack size. No tail-call elimination. |
| Stack overflow                          | Unspecified | Platform-dependent — usually SIGSEGV on the guard page. |
| Allocator exhaustion                    | Defined  | `alloc` returns 0. Callers must check. See [Allocation failure](#allocation-failure) for what each target tests. |
| `dealloc(0)`                            | Defined  | No-op. The guard precedes the size-header load, so freeing a failed allocation is safe. |
| `static` array initializer              | Defined  | A compile error at the token after `=` (`static array initialisers are not implemented ...`), like every other initializer the compiler cannot store: a struct static's, an integer into a float static, a float into an integer static, a list or `&name` on a scalar (#383). Before 2.11.1 an initializer on a static ARRAY was silently dropped, leaving every element 0. A scalar initializer folds as a constant expression (`static uint64 X = 16 * 1024` is 16384, LANGUAGE.md §10). Real array and struct initializers are #383b. |

### Allocation failure

`alloc` returns **0** when the underlying allocation fails, on every backend
and in every emit mode. It does not abort, and it never returns a non-null
pointer to nothing — in particular not `8`, which the old unconditional
"skip past the size header" arithmetic would have produced on a NULL return.

The failure is **silent by design**: a caller that ignores the return gets a
null dereference at first *use*, not a crash inside `alloc`. The null check
this table instructs you to write is what turns that into a recoverable
error. Through v2.9.0 it was unreachable code: `alloc` stored its 8-byte size
header through the raw failure value and segfaulted before returning.

`dealloc(0)` is a **no-op**. This matters more than it looks: `dealloc` reads
the size header at `[ptr-8]` before unmapping, so without the guard the
natural `alloc` / check / `dealloc` shape — or any unconditional cleanup path
— would fault on the *free* instead of on the *alloc*.

The failure signal is not the same on every target, and the four tests are
deliberately not unified:

| Target | How failure is signalled | Test emitted |
|---|---|---|
| Linux, Android (x86_64, arm64) | `mmap` returns `-errno` | unsigned `> 0xFFFFFFFFFFFFF000` |
| macOS (x86_64, arm64) | BSD ABI: **carry flag set** (and a positive errno, already negated) | `jc` / `b.cs` |
| Windows (x86_64, arm64) | `VirtualAlloc` returns NULL | `test`/`jz`, `cbz` |
| Linux riscv32, arm32, x86 | `mmap2` returns `-errno` in a **32-bit** register | unsigned `> 0xFFFFF000` |

On macOS the kernel leaves a positive `12` (`ENOMEM`) in `rax`/`x0`. The code
emitted after every trap there turns it into −errno (#164) and leaves the carry
flag as the kernel set it, so the carry test is still the kernel's own answer.

**What was executed, and what was only read.** Linux x86_64 and Linux arm64
(under `qemu-aarch64-static`) were **run through both the IR and `--legacy`
backends**, and x86_64 additionally through `--emit=obj`, which selects the
legacy codegen with no `--legacy` flag. Linux riscv32 was run under
`qemu-riscv32-static` through the **IR backend only — there is no legacy
riscv32 allocation lowering**, and `--legacy --arch=riscv32` emits a
byte-identical binary to the IR build. No
macOS or Windows host was available: those four paths (two arches × two
backends, plus their `dealloc` guards) were verified by **disassembling the
emitted instructions** with `llvm-mc` and confirming both the encoding and
that every branch displacement lands exactly past its block. They have not
been executed on real hardware.

**Kernel modules are excluded.** Under `--emit=lkm`, `alloc` is
`__kmalloc_noprof` and returns the slab pointer verbatim with no `+8` and no
size header; it already returned NULL on failure, and `kfree(NULL)` is
already safe. No guard is emitted there.

Bare-metal `--target=none` does not provide `alloc` at all, and freestanding
riscv32 refuses it.

The `std/alloc.kr` arena, pool and heap allocators sit *above* this and have
their own documented failure modes.

## Optimizer guarantees

The IR optimizer (on by default, off with `--O0`) performs:

- **Constant folding** — pure arithmetic on compile-time constants.
- **DCE** — dead value elimination for pure ops. A memory read (`load*`, a
  pointer, field or index read, `str_len`, `str_eq`, struct `==`) is never
  deleted except with an unreachable region; a read of a scalar `static` by
  name is the one pure read.
- **CSE** — common subexpression elimination for pure ops within a block.
- **Copy propagation / value numbering** within a basic block.

The optimizer is **conservative about side effects**: any op whose
side-effect flag is set (memory reads except scalar statics, stores, calls,
atomics, volatile, asm, barriers) is never moved, merged or deleted, and two
such ops are never reordered relative to each other — this is the
**compiler's** program order. The hardware may still reorder plain accesses;
`vload*`/`vstore*`, atomics and `dmb/dsb/isb` give hardware ordering.

What the optimizer does **not** do:

- No inlining across function boundaries.
- No loop unrolling or vectorization.
- No alias analysis — two loads from different pointers are not assumed
  to be independent.
- No "infinite-loop assumes progress" rule (see above).

## Strictness summary

- Strong: `bool` / `char` / `i*` / `u*` / `f*` are distinct at sema level;
  implicit conversions are limited and explicit casts are required between
  signed and unsigned.
- Weak: all pointer operations, everything behind `unsafe` / `asm`,
  everything that touches memory at a raw address.

The boundary between the two is the `unsafe` / `asm` / `volatile` keyword.
Any file that never uses those three can only invoke UB through:
- divide-by-zero,
- out-of-range shift count,
- array indexing out of bounds,
- memory-exhausting recursion,
- missing return from a non-void function.

Every other source of UB in this document requires at least one `unsafe`
block.

## Roadmap

Items tracked against the UB surface:

- ~~#53 — `static T x = expr` silently drops non-literal initializers.~~
  **Closed.** Initializers fold: `16 * 1024` is 16384, `A + 1` reads an earlier
  `static`, and `sizeof(uint64)`, comparisons, `&&` / `||` and `?:` all work.
  Two real defects sat behind this item and are fixed with it. The folder's
  precedence ladder nested C's way while the language binds `& | ^` tightest,
  so a constant expression could mean something different from the same text in
  a body — `static uint64 S = 2 + 3 & 4` folded to 4 where a body evaluates 2 —
  and the ladder stopped at `|`, leaving looser operators unconsumed instead of
  refused. An operator the folder cannot take is now an error. Comparisons fold
  **unsigned**, and folded `&&` / `||` evaluate both sides; see
  `docs/GRAMMAR.md` "Constant expressions".
- Bounds-checked slice indexing (opt-in `--safe` mode): not started; on
  the roadmap. Compile-time-sized array indexing already traps under
  `--debug` (both stack `T[N] name` and `static T[N] name`).
- Dedicated `--check=signed-overflow` flag: not started. Today overflow
  trapping exists only on the legacy backend under `--debug`, and its
  add/sub guard (`jno`/`b.vc`) catches signed overflow only — unsigned
  carry wraps silently. The default IR backend emits no overflow checks.
  This applies on both arches: the legacy arm64 overflow, null-pointer and
  divide-by-zero guards have always been correct, and they are reachable
  again now that the `--debug` refusal on legacy arm64 (which used to
  disable them as collateral) has been removed — see the array-indexing row
  above.
