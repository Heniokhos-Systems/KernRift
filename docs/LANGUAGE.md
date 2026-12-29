# KernRift Language Reference

**KernRift** is a bare-metal systems programming language and compiler created
by Pantelis Christou. It compiles itself. It runs on Linux, Windows, macOS,
and Android across x86_64 and ARM64 without any C toolchain, runtime, or libc.

This document describes what the language actually is. Every feature listed
here is implemented in the compiler you just installed — if you hit
something that doesn't work, it's a bug, not a typo in the docs.

---

## Table of Contents

1. [File structure and comments](#1-file-structure-and-comments)
2. [Types](#2-types)
3. [Variables and assignment](#3-variables-and-assignment)
4. [Operators](#4-operators)
5. [Control flow](#5-control-flow)
6. [Functions](#6-functions)
7. [Structs, methods, and enums](#7-structs-methods-and-enums)
8. [Arrays](#8-arrays)
9. [Slice parameters](#9-slice-parameters)
10. [Static variables and constants](#10-static-variables-and-constants)
11. [Pointer operations](#11-pointer-operations)
12. [Volatile and atomic](#12-volatile-and-atomic)
13. [Device blocks (MMIO)](#13-device-blocks-mmio)
14. [Inline assembly](#14-inline-assembly)
15. [Floating-point types](#15-floating-point-types)
16. [Allocators and memory management](#16-allocators-and-memory-management)
17. [Imports](#17-imports)
18. [Built-in functions](#18-built-in-functions)
19. [Annotations](#19-annotations)
20. [Compiler CLI](#20-compiler-cli)
21. [Living compiler](#21-living-compiler)
22. [Language profiles (#lang)](#22-language-profiles-lang)
23. [Freestanding mode](#23-freestanding-mode)
24. [Extern functions](#24-extern-functions)
25. [Binary formats](#25-binary-formats)

---

## 1. File structure and comments

KernRift source files use the `.kr` extension. One file is one module. A
program starts execution at `fn main()` (unless you pass `--freestanding`).

```kr
// Line comment

// There are no block comments; use `//` on each line. `/* ... */` is not
// a comment: it is a parse error, in a function body and between
// declarations alike (see below).

fn main() {
    println("Hello, KernRift!")
    exit(0)
}
```

**Anything between declarations that cannot start one is a parse error.** At
top level the parser accepts declarations (`fn`, `static`, `const`, `struct`,
`enum`, `type`, `extern`, `device`, `import`), annotations (`@...`), and `;`
as a separator (ignored, as between statements -- but not right after an
annotation, which it would detach), and nothing else: `error: expected a
declaration at top level (...), got <token>`. One error is reported per run of
such tokens (`foo bar baz` is one), and the compile stops before anything is
generated. That includes text the lexer does not skip: a `#!` first line
(there is no shebang support), a vertical tab or form feed, a trailing
Ctrl-Z (0x1A). This used to be skipped one token at a time without a word
(register item 99), which compiled a `fn` written inside a top-level
`/* ... */`, silently dropped an annotation (`@naked`, `@export`) separated
from its `fn` by such text, and turned a C-style `static uint32 table[8]`
into one scalar -- write `static uint32[8] table`.

**Which annotations are accepted where.** Each is accepted only before the
declarations listed; some of those uses have no effect on the output at all:

- **fn**: `@noreturn`, `@naked`, `@builtin_override`, `@module_init`,
  `@module_exit`, `@lkm_ioctl_handler`, `@lkm_mmap_handler`,
  `@pci_probe_handler`, `@pci_remove_handler` and `@section(...)` change the
  generated code or object. `@ctx(...)`, `@eff(...)`, `@caps(...)` and
  `@acquires(...)` change nothing in the output; `krc check` reads them
  (EFFECT_SYSTEM.md). `@releases(...)` is accepted and has no effect at all:
  the parser records nothing for it.
- **fn, static or const**: `@export`. On a fn it marks the symbol exported;
  on a static or a const it is accepted and changes nothing (statics in the
  compiler's own sources, and in other shipped code, carry it).
- **struct**: `@packed`, accepted and changes nothing, because every struct
  is already packed: fields are laid out in declaration order with no
  padding, each at the sum of the sizes before it (`struct_add_field`,
  src/codegen.kr). A field takes 1 byte for `u8`/`i8`/`bool`/`char`, 2 for
  `u16`/`i16`, 4 for `u32`/`i32`, 8 for `u64`/`i64` and for `f16`/`f32`/`f64`
  (an 8-byte slot), the size of the struct for a nested struct, and the
  target's word size for anything else.
- **module-wide** (they take effect where they stand, so they may precede
  anything, or end the file): `@module_license`, `@module_author`,
  `@module_description`, `@module_name`, `@module_register_misc_device`,
  `@module_register_pci_driver`; they change only an `--emit=lkm` module.

The no-effect uses are pinned byte-identical by the suite
(`annotation_noops_are_byte_identical`), so a change in their meaning is
noticed.

Anything else is an error rather than an annotation silently dropped: one
before a declaration it does not apply to (`annotation '@naked' applies only
to fn, not to 'static'`), an unknown name (`unknown annotation '@nakd'`), `@`
not followed by a name, a declaration-bound annotation at the end of a file
(`... at end of file applies to nothing`), and arguments whose `(` is never
closed.

Statements do not require trailing semicolons. Semicolons are accepted and
ignored — useful when you want to write multiple statements on one line.

---

## 2. Types

### Scalar types

| Type      | Width | Alias | Notes                         |
|-----------|-------|-------|-------------------------------|
| `uint8`   | 1 B   | `u8`, `byte` | Unsigned byte          |
| `uint16`  | 2 B   | `u16` | Unsigned 16-bit               |
| `uint32`  | 4 B   | `u32` | Unsigned 32-bit               |
| `uint64`  | 8 B   | `u64`, `addr` | Unsigned 64-bit, pointer-sized |
| `int8`    | 1 B   | `i8`  | Signed byte                   |
| `int16`   | 2 B   | `i16` | Signed 16-bit                 |
| `int32`   | 4 B   | `i32` | Signed 32-bit                 |
| `int64`   | 8 B   | `i64` | Signed 64-bit                 |
| `f16`     | 2 B   |              | IEEE 754 half-precision (storage only on ARM64) |
| `f32`     | 4 B   | `float`      | IEEE 754 single-precision — full arithmetic, literals `1.5f` |
| `f64`     | 8 B   | `double`     | IEEE 754 double-precision — full arithmetic, default for float literals (`1.5`, `2e10`, `3.14`) |
| `bool`    | 1 B   |       | `true` / `false` (strict, since v2.8.3) |
| `char`    | 1 B   |       | Single byte holding a character literal (`'A'`, `'\n'`, …); strict since v2.8.3 |

All integer values are stored as 64-bit words in variable slots. The specific
width matters for pointer load/store and for struct field layout. The short
aliases (`u8`, `u64`, `i32`, …) are exact synonyms for the long form.

`byte` and `addr` are aliases too, but **not reserved words**: they mean
`uint8` / `uint64` only where a type is written — a declaration's type
(`byte b`, `addr[4] table`, a struct field, a parameter, a return type
`-> addr`), a slice element `[byte] data`, a cast `*(p as byte)`,
`sizeof(byte)`, a `type` alias target and a device register's type.
Elsewhere they are names: a variable, parameter, field or function can be
called `addr` or `byte` — `uint64 addr = base`, `unsafe { *(addr as uint32) -> v }`,
`*(addr[i] as uint32)` for an array named `addr`, `*(p as uint64) -> addr`,
`p.addr`, and a declaration named `addr` sharing its line with others
(`uint64 addr  x = 4`, `struct P { uint64 addr  P2 next }`,
`struct Q { uint64 n  S addr  T m }`) all work: the words of the declarations
on a line alternate type, name, type, name, and that position decides.
Inside an f-string interpolation they are always values (`f"{addr}{x}"`),
except in an explicit type position such as `f"{sizeof(byte)}"`. The limits:

- they cannot name a type of your own — `type byte = …`, `struct addr`,
  `enum byte` are refused (`` `byte` is a built-in type alias of uint8 and
  cannot be redefined``), as `type u8 = …` is;
- a bare `addr`/`byte` used as a whole statement and followed by another
  statement on the same line (`addr  x = 1`) reads as a declaration (measured:
  a `redefinition` error, or a new variable with the same value). Such a
  statement does nothing; put the next statement on its own line.

A `type` alias of your own (`type Big = uint64`) may stand on one line and the
name it declares on the next, as a built-in type may. In a function body, once
the alias is declared, its name followed by another name is always a
declaration, line break or not: `Big` on a line and `x = 1` on the next declare
`x`, even where a variable is called `Big` too.

Floating-point types keep their declared width (f32 in 32-bit slots, f64 in
64-bit slots) and are tracked through the IR with a per-vreg "fkind" tag so
the emitter picks the right load/store/convert instructions.

Full floating-point details (operators, conversions, the `std/math_float.kr`
library) live in §15.

### `bool` (strict since v2.8.3)

```kr
bool ok = true            // ok
bool done = false         // ok
bool b = 1                // compile error — int literal not assignable to bool
```

Inside `if`/`while`, the compiler still accepts any integer (`0` false,
non-zero true), so `if str_eq(a, b) { ... }` works even though `str_eq`
returns `u64`. The type strictness only bites on variable declarations and
struct fields — it stops `uint64 flag = true` being silently coerced.

### `char` (strict since v2.8.3)

```kr
char c = 'A'               // stored as byte 65
char nl = '\n'             // stored as byte 10
if c == 'A' { ... }        // mixing char with its int value works
char bad = 97              // compile error — int literal not assignable
```

### Literals

- Decimal: `42`, `1000000`
- Hex: `0x1000`, `0xDEADBEEF` — a capital `0X` prefix works too
- Binary: `0b1010` (10), `0B1111_0000` (240)
- **`_` is a digit separator** and may appear anywhere among the digits of a
  decimal, hex, binary or float literal: `1_000_000`, `0xFF_FF`,
  `0b1010_1010`, `1_0.5` (which is 10.5, not 10.05).
- A **prefix with no digits** — `0x`, `0X`, `0b`, `0B`, `0x_` — is malformed
  (`error: malformed number literal '0x': a base prefix needs at least one
  digit`), not a number. There are **no octal (`0o`) literals** and no
  `\u{...}` escape: `0o17` is `0` glued to `o17` (malformed, below), and
  `'\u{41}'` is an invalid escape (below).
- **A number ends where its digits end.** A letter, a digit that does not
  belong to the base, or a quote glued straight onto a literal makes the whole
  run ONE malformed literal, refused by the lexer: `5x`, `42exit`, `0x1Fg`,
  `0b1012`, `10.5fx`, and `1_f"x"` / `0b1f"x"` (which used to lex as a number
  followed by an f-string) all give
  `error: malformed number literal '<text>': a number must not be followed
  directly by a letter, a stray digit or a quote`. The `f` of a float literal
  (`1.5f`, `1e3f`) is part of the literal, not a glued letter; `10f` (no
  fraction or exponent) is not a float literal and is refused.
- An integer literal must **fit in 64 bits**: anything above
  18446744073709551615 (`0xFFFFFFFFFFFFFFFF`, 64 binary ones) -- a 65th
  binary digit, a 17th significant hex digit, a decimal value of 2^64 or more
  -- is a compile error at the literal ("integer literal does not fit in 64
  bits"), never a wrapped value. Leading zeros add no value and are fine.
- **Negative numbers on 32-bit targets.** `-E`, `~E`, `A - B`, and `+ * & | ^`
  and `<<` on one of those are computed in the width of their operands, and the
  high half is kept for a place that needs 64 bits: a `uint64`/`int64` variable,
  argument or return, or a comparison whose other side is 64 bits wide, gets the
  same value as on a 64-bit target (`uint64 x = 0 - 2` is 0xFFFFFFFFFFFFFFFE, and
  so is `uint64 x = n - 2` with `n` zero). A comparison with a 32-bit value or a
  small literal is done in 32 bits: with `uint32 now = 0x10` and
  `uint32 start = 0xFFFFFFF0`, `now - start < 100` is true on a 32-bit target and
  false on a 64-bit one. Storing the number in a `uint32`, or passing it through
  a `uint32` parameter or return, makes it that 32-bit value. For counters that
  can wrap around write `(now - start) & 0xFFFFFFFF`, which is 0x20 here on every
  target; `uint64 d = now - start` is 0xFFFFFFFF00000020, and on a 64-bit target
  a `uint32 d` keeps those upper bits too. Not covered: `>>`, `/` and `%` of such
  a number, which see 32 bits: with `uint32 n = 1`, `uint64 x = (n - 3) / 2` is
  0x7FFFFFFF, and 0x7FFFFFFFFFFFFFFF on a 64-bit target. Use a `uint64` or
  `int64` operand there. On `xtensa` a negative number of 32-bit operands stays
  32 bits wide throughout.
- Float: `1.5`, `-3.14`, `2e10`, `1.5f` (f32 suffix)
- Bool: `true`, `false` (strict `bool` type)
- Char: `'A'`, `'\n'`, `'\t'`, `'\r'`, `'\0'`, `'\\'`, `'\''`, `'\x41'` —
  evaluates to the byte value of the character (e.g. `'A'` is 65, `'\n'` is
  10); use them directly in comparisons and arithmetic: `if c == 'a' { ... }`.
  Exactly one character or one escape: `'AB'`, `''` and a multi-byte UTF-8
  character are errors ("a character literal holds exactly one character or
  one escape"); use a string for more than one byte.
- **Escapes are checked.** A string, character or f-string literal takes
  exactly `\n \t \r \0 \\ \' \" \a \b \f \v \e` and `\xHH`, where `\x` is
  followed by EXACTLY two hex digits (an f-string also takes `\{` and `\}`).
  Anything else after a backslash -- `\q`, `\u{41}`, `\x4]`, a `\x4` just
  before the closing quote -- is a lexical error, `file:line:col: error:
  invalid escape '<text>'`, at the backslash. (Before, `\x` took the next two
  bytes whatever they were, so `"\x4]"` swallowed the bracket and a short
  `\x4` printed `x4`, and an unknown letter silently became the letter.)
- String: `"hello"` with `\n`, `\t`, `\\`, `\"`, `\0` escapes. A string,
  character or f-string literal still open at the end of its file is an error
  at its opening quote (`file:line:col: error: unterminated string literal`).
  Each imported file is lexed on its own, so a literal can never run on into
  the file that imported it.
- f-string: `f"pi = {3.14}, answer = {x}"` — `{expr}` interpolates with type-directed
  formatting (integers, floats, bools, chars, `@string` slots), `{{`/`}}` escape.
  The literal segments take exactly the string escapes above (`f"a\"b"` is one
  f-string containing a quote) — see §18.

---

## 3. Variables and assignment

```kr
TYPE name = initializer
TYPE name                    // uninitialized — garbage contents
name = new_value
```

The type precedes the name (C-style, not Rust-style).

```kr
u32 status = 0
u64 base   = 0x3F000000
u8  byte   = 0xFF
```

### `let` (type inference)

`let name = expr` declares a local whose type is inferred from the
initializer, so you don't repeat the type:

```kr
let count = 0              // u64
let total = a + b          // type of a
let ok    = x < limit      // bool
let value = lookup(key)    // the function's return type
let pi    = 3.14159        // f64
```

An initializer is required — there is nothing to infer from otherwise, so
`let x` is a compile error. Inference covers integer/float/bool literals,
identifiers, calls, arithmetic, comparisons, ternaries and match
expressions. For a struct value, declare it with an explicit type (`Point p
= ...`) rather than `let` for now. `let` is a local-only convenience;
parameters, fields and statics still spell out their types.

### Compound assignment

| Op | Meaning        |
|----|----------------|
| `+=` | add            |
| `-=` | subtract       |
| `*=` | multiply       |
| `/=` | divide         |
| `%=` | remainder      |
| `&=` | bitwise AND    |
| `\|=` | bitwise OR     |
| `^=` | bitwise XOR    |
| `<<=` | left shift     |
| `>>=` | right shift    |

### Reserved words

These 51 words are keywords and **cannot be used as identifiers**. The list is
the one `src/lexer.kr` actually matches, not a curated subset:

```
asm      at       bool     break    char     const    continue defer
device   double   else     enum     extern   f16      f32      f64
false    float    fn       for      i8       i16      i32      i64
if       import   in       int8     int16    int32    int64    let
loop     match    return   sizeof   static   struct   true     type
u8       u16      u32      u64      uint8    uint16   uint32   uint64
unsafe   volatile while
```

A function also may not be named after a built-in -- one of the compiler's own
intrinsics (`alloc`, `write`, `load64`, …; GRAMMAR.md "Reserved / built-in
identifiers" lists them all, as `is_builtin` in `src/analysis.kr` defines them).
That is an error at the definition, unless `@builtin_override` marks the
shadowing as deliberate. A *variable* may use a built-in's name. Words that only
mean something after `@` or inside `asm` -- `naked`, `section`, `packed`,
`export`, `out`, `clobbers` and the like -- are not reserved at all: they work as
variable and function names.

Most of these look like keywords. A few do not, and they are the ones that
cost time: **`at`** (used by `device` blocks), **`in`**, **`let`**, **`type`**,
**`match`**, **`char`**, **`float`** and **`double`**. Naming a variable after
one produces `expected identifier, got '<word>'` at the declaration, followed
by a cascade of downstream errors — including errors in *other* files, because
an `import` after the broken declaration is no longer at the top level.

**When a parse error points at a line that looks obviously correct, check the
variable name against this list before reading anything else.** Rename and
recompile; the follow-on errors are noise.

---

## 4. Operators

Expressions are parsed with a Pratt parser. Precedence from tightest to
loosest (matching `binop_precedence` in `src/parser.kr` and the table in
`docs/GRAMMAR.md`):

| Precedence | Operators                        | Notes                    |
|------------|----------------------------------|--------------------------|
| (prefix)   | `!`, `~`, `-`                    | Logical not, bitwise not, negation |
| 8          | `&`, `\|`, `^`                   | Bitwise AND / OR / XOR   |
| 7          | `<<`, `>>`                       | Shift                    |
| 6          | `*`, `/`, `%`                    | Multiply, divide, remainder |
| 5          | `+`, `-`                         | Add, subtract            |
| 4          | `<`, `<=`, `>`, `>=`             | Comparison (signedness follows operand types) |
| 3          | `==`, `!=`                       | Equality                 |
| 2          | `&&`                             | Logical AND              |
| 1          | `\|\|`                           | Logical OR               |
| 0          | `?:`                             | Ternary (right-assoc, see §5) |

> **This differs from C.** Bitwise operators and shifts bind *tighter*
> than arithmetic and comparisons: `1 << 2 * 3` is `(1 << 2) * 3` = 12,
> `6 & 1 == 0` is `(6 & 1) == 0` (true), and `2 + 3 & 4` is `2 + (3 & 4)`
> = 2. Parenthesize when porting C code.

### KernRift and C group differently

The same text can mean something else in C. Side by side, tightest first:

| KernRift                           | C                         |
|------------------------------------|---------------------------|
| `&`, `\|`, `^` (one level, left to right) | `*`, `/`, `%`     |
| `<<`, `>>`                         | `+`, `-`                  |
| `*`, `/`, `%`                      | `<<`, `>>`                |
| `+`, `-`                           | `<`, `<=`, `>`, `>=`      |
| `<`, `<=`, `>`, `>=`               | `==`, `!=`                |
| `==`, `!=`                         | `&`                       |
| `&&`                               | `^`                       |
| `\|\|`                             | `\|`                      |
|                                    | `&&`, then `\|\|`          |

The traps, worked out with values (each one compiles as written in both
languages and gives these results):

| C trap | values | KernRift reads | KernRift | C reads | C |
|---|---|---|---|---|---|
| `a * b >> 8` | a = 3, b = 1000 | `a * (b >> 8)` | 9 | `(a * b) >> 8` | 11 |
| `a \| b & c` | a = 4, b = 2, c = 3 | `(a \| b) & c` | 2 | `a \| (b & c)` | 6 |
| `x + n - 1 & mask` | x = 13, n = 8, mask = 7 | `x + n - (1 & mask)` | 20 | `(x + n - 1) & mask` | 4 |
| `x & 1 == 0` | x = 4 | `(x & 1) == 0` | 1 | `x & (1 == 0)` | 0 |

- `a * b >> 8` is the fixed-point multiply: in KernRift it shifts `b` first,
  so write `(a * b) >> 8`.
- `a | b & c`: `&`, `|` and `^` share one level here and group left to right,
  so the `|` happens first; C does the `&` first.
- `x + n - 1 & mask` (rounding up to a power of two): KernRift masks only the
  `1`; write `(x + n - 1) & mask`.
- `x & 1 == 0`: KernRift reads it as you meant, `(x & 1) == 0`; C does not,
  it reads `x & (1 == 0)`. The warning still fires, because the same text
  means something else in C.

**Porting rule:** parenthesise every mix of a bit operator or a shift with
arithmetic, with a comparison, or with another bit operator.

The compiler warns wherever a pair of operators would group differently in
C, naming the two operators and both groupings, with the operands written
`a`, `b` and `c` (the caret points at the expression):

```
p.kr:3:18: warning: '*' and '>>' group differently in C: KernRift reads 'a * b >> c' as 'a * (b >> c)', C as '(a * b) >> c' -- add parentheses to say which you mean
```

It also warns inside parentheses that group a whole expression
(`r + (a | b & c)`), and stays silent once the pair itself is parenthesised
(`(a | b) & c`) and on compound assignments (`x &= a + b`).

`<`, `<=`, `>`, `>=` are **type-directed**: when either operand has a
signed type (`i8`..`i64`) the comparison is signed; otherwise it is
unsigned. The `signed_lt` / `signed_gt` / `signed_le` / `signed_ge`
built-ins force a signed comparison regardless of operand types (useful
on raw `u64` bit patterns).

`/` and `%` follow the same rule: signed division and remainder (rounding
toward zero) when either operand is signed, unsigned otherwise. A value is
signed when its **declared** type is `int8`..`int64`, wherever it comes from:

- a local, a parameter, a `static` read by name;
- an element of a local or `static` array declared with a signed element type;
- a struct field declared signed (of a local, a `static`, a struct array
  element or a nested struct);
- the result of a function, method or `extern fn` declared `-> int8`..`-> int64`;
- a ternary or `match` value when **any** of its arms is signed;
- the target of a compound assignment (`g >>= 4`, `a[i] /= 7` and `s.f %= 3`
  read their target with its declared type).

A parameter has its declared type whatever the argument: in `fn hi(u64 x) ->
u64 { return x >> 32 }`, `hi(n)` with an `int32 n = -1` shifts an unsigned
`x` and gives 4294967295, and so does the copy the compiler inlines in place
of a small function's call (#670). A type parameter is one unsigned word.

An `int8`, `int16` or `int32` field, array element or static is
sign-extended when it is read, so `-100` stored in an `int8` reads back as
`-100`. These stay unsigned: a `call_ptr(...)` result, the result of a
function with no declared return type, and the raw-memory built-ins
(`load8`..`load64`, the `vload` family and the atomics), which are unsigned
by definition. Use `signed_lt` and friends, or a signed variable, to force
signedness there. A newly signed operand makes the whole expression
signed: with `static int64 g = -1000` and `uint64 n = 7`, `n < g` is a
signed compare and is false.

`>>` is **arithmetic iff its left operand is signed**. The value being
shifted decides; the signedness of the count never matters, as in C, Rust
and Go. So with `uint64 w = 0 - 16` and `int64 sh = 2`, `w >> sh` is a
logical shift (`0x3FFFFFFFFFFFFFFC`), and with `int64 x = -16` and `uint64 c = 2`,
`x >> c` is `-4`. `>>=` follows the same rule, and a shift's result has
its left operand's type, so `(w >> sh) < 0` stays an unsigned compare.
Before 2.11.1 a signed count also made the shift arithmetic. Where an
unsigned value is shifted by a signed count, the compiler prints, at the
operator:

```
p.kr:5:10: warning: '>>' shifts an unsigned value: the shift is logical even though the count is signed -- make the left operand signed if you meant an arithmetic shift
```

The warning is printed once per operator, also in a fat build. It can be
missed but never added: where the compiler folds a shift of constants, no
shift is generated and nothing is printed. It is a transition aid for 2.11.1
and 2.12, and goes away after 2.12.

### Evaluation order

**Evaluation is left to right, and in an assignment the destination
address is evaluated before the value.** Both operands of a binary
operator, every call argument, and both sides of a store run in source
order, on every backend and every target:

```kr
arr[ai()] = fv()          // ai() then fv()
arr[a()]  = fv() + b()    // a(), then fv(), then b()
unsafe { *(fa() as uint32) = fv() }   // fa() then fv()
pts[ai()].x = fv()        // ai() then fv()
f(p(), q(), r())          // p(), q(), r()
```

"Destination address" includes the subscript of an indexed store and the
address expression of an `unsafe` deref store — the *whole* address, before
*any* of the value. `arr[i] OP= v` follows the same rule and evaluates `i`
exactly once. `&&` and `||` still short-circuit, so the right operand of
those may not run at all (§5). When it does run, it is the value of the whole
expression, at its full width; otherwise `&&` is 0 and `||` is 1.

This is a language guarantee, not an artifact: `tests/diff_ir_legacy.sh`
pins the order on all four backend configurations.

---

## 5. Control flow

### if / else

```kr
if x > 10 {
    println("big")
} else {
    println("small")
}
```

Parentheses around the condition are optional. `else if` works as a chain:

```kr
if n < 0 {
    println("negative")
} else if n == 0 {
    println("zero")
} else if n < 10 {
    println("small")
} else {
    println("big")
}
```

### ternary (`? :`)

`cond ? then_value : else_value` is an expression that picks one of two
values. It has the lowest precedence (below `||`) and is right-associative,
so it nests cleanly in either arm:

```kr
let max = a > b ? a : b
let sign = n < 0 ? 0 - 1 : n > 0 ? 1 : 0
exit(ok ? 0 : 1)
```

Only the chosen arm is evaluated — the other is short-circuited, so calls in
the unused arm don't run.

### while

```kr
u64 i = 0
while i < 10 {
    println(i)
    i = i + 1
}
```

### for (range)

```kr
for i in 0..n {
    println(i)
}
```

`0..n` is an **exclusive** range — `i` takes values `0, 1, ..., n-1`. The
inclusive form `0..=n` visits `n` as well. The `in` keyword is optional:
`for i 0..10` also parses.

**Both bounds are evaluated exactly once, before the first iteration**, start
then end. `for i in 0..len(x)` calls `len` once, not once per iteration, and a
bound with a side effect runs that side effect once. The loop iterates over the
range that snapshot describes, so assigning to a variable the end bound was
computed from does not lengthen or shorten the loop:

```kr
uint64 n = 3
for i in 0..n { n = 100 }   // 3 iterations, not 100
```

Use `while` when the condition genuinely has to be re-tested every trip.

### break and continue

```kr
while true {
    if done { break }
    if skip { continue }
    // ...
}
```

### loop

`loop { ... }` is an infinite loop, and the infinite-loop form the compiler
knows: a function ending in `loop { }` does not fall through (it needs no final
`return`), which is not true of `while true` or any other `while`. Exit with
`break` or `return`:

```kr
u64 n = 0
loop {
    n = n + 1
    if n == 3 { break }
}
```

### defer

`defer { ... }` schedules a block to run at every function exit — each
`return` (including tuple returns) and the implicit fall-through — in
LIFO order when there are several. `exit(n)` bypasses defers. Requires
the IR backend (the default); `--legacy` rejects it.

```kr
fn demo() {
    defer { println_str("done") }   // runs at every exit point
    println_str("working")          // prints "working" then "done"
}
```

### match

```kr
match opcode {
    1 => { println("one") }
    2 => { println("two") }
    3 => { println("three") }
    _ => { println("other") }      // default arm: matches anything
}
```

Arms are tested top-to-bottom. A pattern is an integer literal, a named
integer constant, a comma-separated list (`1, 2, 3 => ...`), a range
(`0..=31 => ...`, IR backend only), or `_` for a catch-all default arm. If
no arm matches and there is no `_`, the match is a no-op.

An arm body can be a brace block or a single bare statement — the braces are
optional for one statement:

```kr
match code {
    0 => return ok()
    1 => exit(1)
    _ => log("unknown")
}
```

**`match` as an expression.** When used in value position, each arm is a
single expression and the whole `match` yields the matching arm's value (or
`0` if nothing matches and there is no `_`):

```kr
let name = match day {
    0 => "Sun"
    6 => "Sat"
    _ => "weekday"
}
exit(match status { 0 => 0  _ => 1 })
```

### return

```kr
fn get_value() -> u64 {
    return 42
}

fn do_thing() {
    return    // void return — also fine to just fall off the end
}
```

---

## 6. Functions

```kr
fn name(TYPE param1, TYPE param2) -> RETURN_TYPE {
    // body
    return value
}
```

The return type after `->` is optional; omitting it means the function
returns void. Parameters are `TYPE name` — type first.

```kr
fn add(u64 a, u64 b) -> u64 {
    return a + b
}

fn greet(u64 name) {
    print("Hello, ")
    print_str(name)
    println("!")
}
```

Recursion and mutual recursion work — function order within a file doesn't
matter.

### Calling functions

```kr
u64 r = add(2, 3)
greet("world")
```

Up to 6 arguments are passed in registers on x86_64 (`rdi rsi rdx rcx r8
r9`, on every OS) and up to 8 on arm64 (`x0..x7`). Functions with more
arguments pass the overflow on the stack.

### Type parameters (generics)

A function may declare type parameters with `<T>` or `<T, U>`:

```kr
fn max_t<T>(T a, T b) -> T {
    if a > b { return a }
    return b
}

fn main() {
    exit(max_t(3, 42))   // 42
}
```

Type parameters are **syntactic only** in the current implementation:
every scalar is a 64-bit slot, so `T` is effectively `u64` at codegen
time. There is no monomorphization and no type checking across
instantiations — `max_t(3, 42)` and `max_t(struct_ptr_a, struct_ptr_b)`
compile to the same machine code. Use the syntax when it makes the
caller clearer; don't rely on it for type safety. In its function, a type
parameter hides a `type` alias of the same name. A `T` is unsigned, and on a
32-bit target a generic, called or inlined, takes and returns one 32-bit word
per `T`.

### Tuple return and destructure (2 or 3 elements)

A function can return two or three values and the caller can destructure
them in one statement — `return (a, b)` / `return (a, b, c)` paired with
`(u64 x, u64 y) = call()` / `(u64 x, u64 y, u64 z) = call()`. Tuples are
limited to exactly two or three elements — four or more requires a struct
(or an out-pointer parameter).

```kr
fn divmod(u64 x, u64 y) -> u64 {
    return (x / y, x % y)
}

fn main() {
    (u64 q, u64 r) = divmod(17, 5)
    println(q)    // 3
    println(r)    // 2
    exit(0)
}
```

Runtime convention:
- **x86_64** — first value in `rax`, second in `rdx`, third in `r8`.
  All three are caller-saved on the SysV ABI, so the extra values flow
  through the epilogue untouched.
- **arm64** — first in `x0`, second in `x1`, third in `x2`. Same
  AAPCS64 reasoning.

The function's declared return type stays scalar (`-> u64` above) —
the tuple shape lives entirely in the `return (a, b)` expression and
the `(T1 a, T2 b) = call(…)` destructure. If you `return (a, b)` from
a function but only call it as a scalar expression, you get the first
value and the second is silently discarded. Calling a scalar-returning
function as a destructure picks up whatever the callee happened to
leave in `rdx` / `x1` (likely garbage). There is no arity check yet —
match the two sides yourself.

Destructuring is only recognised at statement position, and both
element types must be type keywords (`u8`..`u64`, `i8`..`i64`). You
can't destructure a struct field or an element of a literal tuple;
the RHS must be an expression whose tail evaluates into the two
return registers — in practice, a call to a tuple-returning function.

---

## 7. Structs, methods, and enums

### Structs

```kr
struct Point {
    u64 x
    u64 y
}
```

Field layout is packed — no alignment padding. Fields are stored in
declaration order at increasing offsets. Field sizes are determined by
their type (`u8` = 1 byte, `u32` = 4 bytes, `u64` = 8 bytes, etc.).

```kr
Point p            // stack-allocated struct value
p.x = 10
p.y = 20
println(p.x)
```

### Heap-allocated structs

A struct variable can also be initialized with an expression that
returns a pointer — typically `alloc(size)`. When written this way,
the variable holds the pointer and field access dereferences it:

```kr
struct Node {
    u64 value
    u64 next
}

fn main() {
    Node a = alloc(16)        // a holds the heap pointer
    Node b = alloc(16)
    a.value = 10
    a.next  = b               // field store on a pointer-backed struct
    b.value = 20
    b.next  = 0

    Node cur = a
    while cur != 0 {
        println(cur.value)
        cur = cur.next        // reassign pointer variable
    }
    exit(0)
}
```

This is the idiomatic form for linked lists, BSTs, graph nodes, and
any tree-shaped data. Field size is inferred from the struct
declaration just like stack structs; the only difference is that the
variable's slot holds a pointer to heap memory instead of stack
memory. Reassigning the pointer variable is allowed, so traversal
patterns like `cur = cur.next` work as expected.

### Methods

Attach a function to a struct with `fn StructName.method_name(StructName self, ...)`:

```kr
struct Point {
    u64 x
    u64 y
}

fn Point.sum(Point self) -> u64 {
    return self.x + self.y
}

fn main() {
    Point p
    p.x = 10
    p.y = 20
    u64 total = p.sum()   // 30
    println(total)
    exit(0)
}
```

The method receives `self` as a reference to the struct on the caller's
stack — `self.field` reads and writes work normally, and writes through
`self` are visible to the caller after the method returns. This also
holds when the receiver is a nested struct field (`w.p.set(…)`) or a
struct array element (`arr[i].set(…)`).

### Struct parameters are passed by value

A *plain* struct parameter (any parameter other than a method's `self`)
receives a **copy** of the argument — C-style value semantics:

```kr
fn poke(Point p) {
    p.x = 99          // writes the callee's local copy
}

fn main() {
    Point a
    a.x = 1
    poke(a)
    println(a.x)      // 1 — the caller's struct is unchanged
    exit(0)
}
```

Writes to the parameter work normally *inside* the callee, but are
never visible to the caller. This holds uniformly for every argument
form — a struct variable, a nested struct field (`o.inner`), a struct
array element (`arr[i]`), and heap-backed struct variables (the
*contents* are copied, so the callee cannot mutate the heap object
through a plain parameter either).

To let a function mutate a struct, make it a method — `self` is the
language's by-reference struct parameter.

### Enums

```kr
enum Color {
    Red = 0
    Green = 1
    Blue = 2
}
```

`Color.Red`, `Color.Green`, `Color.Blue` are named integer constants usable
in any integer context (assignments, comparisons, match arms, switch bases,
etc.). Enums are a compile-time convenience; no runtime object is created.

> **Reminder**: `<`, `<=`, `>`, `>=` follow the operand types (see §4):
> signed when an operand is `i8`..`i64`, unsigned otherwise. Values that
> can go negative — an AVL balance factor, a graph distance — should be
> declared with a signed type (`i64`), or compared with the
> `signed_lt`/`signed_le`/`signed_gt`/`signed_ge` builtins when they
> live in unsigned slots. This trips people up in tree and heap code
> surprisingly often.

---

## 8. Arrays

### Local arrays

```kr
u8[256]  buffer         // byte buffer
u16[16]  samples        // 16 × 2-byte values
u32[10]  pixels         // 10 × 4-byte values
u64[10]  numbers        // 10 × 8-byte values

buffer[0]  = 0xAA
numbers[2] = 300
u64 first  = numbers[0]
```

Local arrays are allocated on the stack. The element size follows the
declared type — `u64[10]` reserves 80 bytes, `u32[10]` reserves 40, etc.
Indexing is scaled automatically (`numbers[2]` loads 8 bytes from offset
`2*8`). The variable holds a pointer to the first element, so `buffer`
alone evaluates to the base address. Indexing is unchecked.

### Static arrays

At module level, a static array gets storage in the data section:

```kr
static u8[1024]  message_buf      // 1024 bytes
static u16[16]   sensor_samples   // 32 bytes
static u32[10]   pixel_row        // 40 bytes
static u64[10]   counters         // 80 bytes

fn main() {
    message_buf[0] = 72   // 'H'
    message_buf[1] = 105  // 'i'
    message_buf[2] = 0
    counters[0] = 1000000
    counters[9] = 2000000
    print_str(message_buf)
    exit(0)
}
```

All integer element widths (`u8`/`u16`/`u32`/`u64`, `i8`/`i16`/`i32`/`i64`)
are supported and indexing is scaled automatically — `counters[5]` reads
8 bytes from offset `5*8`. (In compilers older than 2.6.3, wider element
types silently miscompiled; upgrade if you see garbage reads.)

Static arrays are zero-initialized by the loader. They have no initializer
form: `static u64[4] a = [1, 2, 3, 4]` is a compile error (§10), so assign the
elements in code.

### Struct arrays

Fixed-size arrays of struct instances work both locally and statically:

```kr
struct Point { u64 x; u64 y }

fn main() {
    Point[10] pts
    pts[0].x = 1
    pts[0].y = 2
    pts[5].x = 50
    println(pts[5].x)
    exit(0)
}
```

Element indexing uses the struct's full size as stride. `pts[i].field` is
a first-class syntax that reads and writes the `field` at the correct
offset within element `i`.

---

## 9. Slice parameters

A slice parameter `[TYPE] name` is sugar for a fat pointer: a `(ptr, len)`
pair passed as two separate arguments. Inside the function, `data.len`
reads the length, and `data` is a plain pointer for indexing.

```kr
fn sum_bytes([u8] data) -> u64 {
    u64 total = 0
    u64 i = 0
    u64 n = data.len
    while i < n {
        total = total + load8(data + i)
        i = i + 1
    }
    return total
}

fn main() {
    u8[6] buf
    buf[0] = 10
    buf[1] = 20
    buf[2] = 30
    // Caller passes (pointer, length) — two arguments
    u64 t = sum_bytes(buf, 3)
    println(t)
    exit(0)
}
```

The caller side explicitly passes the length as a normal second argument.
This is the classic C `(ptr, len)` pattern with a nicer symbolic name for
the length inside the callee.

---

## 10. Static variables and constants

### static

```kr
static u64 counter = 0
static u64 gpio_base = 0x3F200000

fn tick() {
    counter = counter + 1
}
```

Static variables live in the data section for the lifetime of the program.
Without an initializer the slot is zero (BSS).

A whole static array or struct cannot be assigned as one value (`ga = v`,
`gp = q`, `-> gp`); assign its elements or fields. (Whole-aggregate assignment
is planned.) Such a store is a compile error at the name, on every backend —
before 2.11.1 it silently wrote the first word (#207).

**The initializer is a constant expression, not merely a literal.** This
section said the opposite for a long time — that `= 5 + 3` stored `5` and the
rest was silently dropped, tracked as issue #53. It is not so, and the wrong
sentence cost real work downstream: it is the kind of claim that makes people
write `16777216` by hand with a comment saying `// 16 * 1024 * 1024`.

```kr
static u64 a = 5 + 3               // 8
static u64 b = 16 * 1024 * 1024    // 16777216
static u64 c = 1 << 12             // 4096
static u64 d = a + 1               // 9 -- an earlier static or const by name
static u64 e = sizeof(uint64)      // 8
static u64 f = a > 2               // 1
static u64 g = a > 2 ? 10 : 20     // 10
static u8[sizeof(u64)] buf         // sizes fold too, and always did
```

Literals with a leading `-` or `~` still work, as do `'A'` and `true` /
`false`. The full grammar and its precedence ladder are in
[GRAMMAR.md](GRAMMAR.md) under "Constant expressions"; two points matter at the
call site:

* the ladder is **the same** as the expression grammar, so `2 + 3 & 4` folds to
  `2` exactly as a body evaluates it. That is newer than it sounds — the folder
  used to nest C's way and quietly disagree with the language;
* comparisons fold **unsigned**, and an operator the folder cannot take is an
  **error** rather than a silent truncation.

What an initializer still cannot be is a **function call** or a string literal —
a call has no compile-time value, and a string initializer has its own separate
fixup. Set those at startup.

**Everything else is a compile error at the token after `=`**, never a silently
dropped value (#383; before 2.11.1 each of these compiled and left the static
0, or worse -- except `static f64 z = 0`, which happened to work, because 0's
bits are 0.0's, and is refused now with the rest):

| Initializer | Error |
|---|---|
| on a static array, `static u64[4] a = [1, 2, 3, 4]` (or `= 1`) | `static array initialisers are not implemented (the array would be silently zero-filled)` |
| on a struct static, `static Point p = [1, 2]` (or `= 5`) | `struct static initialisers are not implemented (the struct would be silently zero-filled)` |
| an integer into a float static, `static f64 x = 5`, including `0`: write `0.0` | `an integer literal cannot initialise a float static (its bits would be read back as IEEE-754); write 5.0, not 5` |
| a float into an integer static, `static u64 n = 7.0` | `a float literal cannot initialise an integer static (its IEEE-754 bits would be stored verbatim)` |
| anything else: a `[..]` or `{..}` list on a scalar, `&name`, … | `a static initialiser must be an integer, character or float literal, or a constant expression of them` |

Arrays and structs are zero-filled; assign their elements and fields in code.

### Alignment

Every static begins at a multiple of 8 bytes in memory, on every backend and
container — scalars of any type (each scalar static occupies an 8-byte slot),
arrays of any element type, and struct statics. The elements of an array are at
its base plus `i × sizeof(element)`, so a `u64[]`, `f64[]` or pointer array has
every element 8-aligned and a `u32[]` every element 4-aligned. Struct fields are
packed (§7): a `u64` field after a `u8` field is **not** aligned, and neither is
a struct-array element whose struct size is not a multiple of 8 — pad the struct
by hand when the field is used with `atomic_*` or as MMIO. There is no `@align`;
for a larger alignment, over-allocate and round the address up.

The guarantee needs the program loaded where its container says, which is
automatic for every OS executable, `-c` object (its data section is 8-aligned),
`.ko`, UEFI application and ARX container. For `--emit=image` the load address
must be a multiple of 8 on x86_64 (refused otherwise, §20) and of 4096 on arm64.
Rows `static_u64_naturally_aligned_*` check it on every backend and container.

### const

```kr
const u64 BAUD = 115200
const u64 UART_BASE = 0x3F201000
```

`const` creates a compile-time integer constant. At use sites the value is
inlined — there is no runtime storage. Assigning to a const — `C = v`,
`C += v`, `*(p as T) -> C`, or an asm `out(r -> C)` — is a compile error
(before 2.11.1 it wrote the constant's storage, so runtime reads changed while
folded uses kept the declared value, #206).

### One declaration per name, and `@shared`

A name may be declared as a `static` or a `const` **once** per compilation —
the whole import graph of one `krc` invocation, the same file included. A second
declaration is a compile error naming both sites:

```
b.kr:3:15: error: duplicate static `count` (first declared at a.kr:7); rename one, or mark EVERY declaration `@shared` if they are meant to be the same variable
k.kr:2:14: error: duplicate const `K` (first declared at k.kr:1); keep one definition
```

(Until this was an error, the second declaration silently became the SAME
variable as the first — first initializer kept, conflicting types accepted.)

When two files really are meant to share one variable — the `cli_argc` /
`cli_argv` convention, where a library and the program both name the static
the startup code fills — mark **every** declaration `@shared`:

```kr
// args.kr                          // main.kr
@shared                             import "args.kr"
static u64 cli_argc                 @shared
                                    static u64 cli_argc
```

`@shared` declarations of one name are accepted only when all of them carry
it, all have the identical type (type name, array size, element size, struct
type; array-ness counts too, so `P[1] x` and `P x` differ just as `u64[1] x`
and `u64 x` do) and at most one has a non-zero initializer — that one is the value,
whichever file it is in. A mixed set, a type mismatch or two initializers is an
error. `@shared` applies to `static` only: consts are never shared (keep one
definition), and `@shared` on anything else is refused.

The type comparison is by type, not spelling: every alias in the §2 table is
its type (`u64`/`uint64`/`addr`, `u8`/`uint8`/`byte`, `float`/`f32`), so
`@shared static byte v` and `@shared static uint8 v` are one variable. A type
written as a name — a struct or a `type` alias — matches only the same name.

---

## 11. Pointer operations

KernRift has no dedicated pointer type. Addresses are just `u64` values. To
read or write memory at an address, use the pointer built-ins:

### The easy way

```kr
u64 v = load64(addr)          // read a 64-bit value
u32 x = load32(addr)          // read a 32-bit value
u16 h = load16(addr)          // read a 16-bit value
u8  b = load8(addr)           // read a single byte

store64(addr, 0xDEADBEEF)     // write 64 bits
store32(addr, 0x1234)         // write 32 bits
store16(addr, 0x5678)         // write 16 bits
store8(addr, 0xAA)            // write 1 byte
```

The load builtins zero-extend the read into a full `u64`. The store
builtins write exactly the specified width.

**A read is always performed.** Every read you write — `load8`..`load64`,
`unsafe { *(p as T) -> v }`, a struct field read through a pointer, an array
or slice index read, `str_len`, `str_eq`, and struct `==` — is executed even
when its value is never used, so a read done only for its effect (a status
register that clears on read, a FIFO pop) or a read meant to fault still
happens. The compiler drops it only with the whole region around it, when that
region can never run (a compile-time-false `get_target_os()` arm, an
unreachable function). The compiler also keeps plain reads in program order
with every other memory access and side effect: it never merges two reads of
one address and never moves a read out of a loop. What a plain read does
**not** carry is a hardware barrier — the CPU may still reorder it — so for
device registers use `vload*`/`vstore*` or a `device` block (§12, §13). The one
exception is reading a scalar `static` by name (`x = g`): it cannot fault, and
the compiler may remove it, or reuse an earlier read of the same static in the
same straight-line stretch — but it, too, is performed on every loop iteration
(§12, "Plain reads in loops"). (Before 2.11.1 the default IR backend
deleted any unused plain read on every architecture; `--legacy`, `--emit=obj`
and `--emit=lkm` never did.)

### The verbose way (unsafe blocks)

You can also write the raw pointer syntax:

```kr
u64 val = 0
unsafe { *(addr as u32) -> val }     // load
unsafe { *(addr as u8)  = some_byte } // store
```

`-> dest` stores the loaded value into `dest`, resolving the name the way an
assignment does: a local or parameter of that name, otherwise a `static` (from
this file or an imported one), otherwise it declares a new local. `dest` is a
name — not `arr[i]` or `s.field` — and it may not be a `const` or a whole static
array or struct (§10). (Before 2.11.1 the default IR backend never wrote a
static here: it bound a hidden local of that name instead, so other functions
kept reading the static's old value, #203.)

The cast type determines access width. Supported cast types:
`u8`, `u16`, `u32`, `u64`, `i8`, `i16`, `i32`, `i64` (plus the long
forms `uint8`..`int64`, and `f16`/`f32`/`f64` for float-typed access).
`unsafe { ... }` is just a marker block — it accepts exactly **one**
pointer statement (one load or one store). Use a separate `unsafe` block
for each additional access.

The `load*` / `store*` builtins are equivalent and much easier to read —
prefer them unless you have a reason to use `unsafe` blocks.

---

## 12. Volatile and atomic

### Volatile: MMIO-safe loads and stores

A plain `load*` is never elided, merged or moved by the compiler either (§11);
what `vload*` and `vstore*` add is **hardware ordering**: the barriers below, so
the access is also ordered by the CPU and the memory system against its
neighbours. How strongly the access is ordered against its neighbours, and
whether it is waited for, depends on the architecture and the backend (the
list below).

```kr
u32 v = vload32(mmio_addr)     // volatile load
vstore32(mmio_addr, 0x01)      // volatile store
```

All widths are available:
`vload8`, `vload16`, `vload32`, `vload64`, `vstore8`..`vstore64`.

What is emitted depends on the architecture **and the backend**:

On x86_64 (both backends) and ARM64 `--legacy` a load has a full barrier after
it and a store one on each side, so the access has completed before anything
after it. ARM64's IR backend makes a load an acquire, which orders it but does
not wait for it, and follows a store with `DSB SY`. The barrier after a store
is what keeps `vstore64(x, 1); r = vload64(y)` in order: without it x86 lets
the load pass the store in the store buffer, and two CPUs running the mirror
image both read 0 (the `store_buffering_litmus` rows measure it). riscv32
emits no fence at all and xtensa only a `MEMW` before each access; see their
entries.

- **x86_64**, both backends: `mfence` after a load, `mfence` before and after
  a store, alongside a width-correct `mov`.
- **ARM64, IR backend (the default)**: a load is an acquire form
  (`LDARB`/`LDARH`/`LDAR`), which orders but does not wait; a store is a
  release form (`STLRB`/`STLRH`/`STLR`) followed by `DSB SY`.
- **ARM64, `--legacy`**: a plain `LDR` followed by `DSB SY`; a plain `STR`
  bracketed by `DSB SY`.
- **riscv32**: a plain access, no fence. The ordering above is NOT provided
  by a fence there: the backend relies on the target's single in-order hart
  (see `src/ir_riscv.kr`), so the promise holds only for that hart's own
  program order, not against another hart or a bus master.
- **xtensa**: `MEMW` before each access (a load or a store), none after: a
  volatile store is ordered before a later VOLATILE access (whose `MEMW`
  waits for it), not before a later plain one.

The two exceptions are measured on the same program: riscv32 emits a plain
`lw`/`sw` with no `fence` (IR and `--legacy` alike), and xtensa emits one
`memw` immediately before each `l32i`/`s32i` and none after it.

Measured by compiling `vload32` + `vstore32` and counting in `--emit=asm`:
x86_64 IR 3 × `mfence`, x86_64 legacy 3 × `mfence`, arm64 IR 1 × `DSB SY`
(`LDAR W20,[X19]` / `STLR W21,[X19]` then `DSB SY`), arm64 legacy 3 × `DSB SY`.

A volatile LOAD on ARM64 with the default backend is ordered, not waited
for; if you need a device read to have completed before something that is
not itself a memory access, add an explicit `dsb()`.

Note when checking this yourself: the `--emit=asm` listing prints these as
`ldar` / `stlr` (with `b`/`h` for the narrow widths). Listings from compilers
before the decoder fix printed the `LDAR`/`STLR` encodings with a blank
mnemonic, so grepping one of those for `stlr` reports nothing; decode the raw
words (`88dffe..`, `889ffe..`) instead.

`volatile { *(addr as u32) = val }` is the equivalent block form and does
the same thing, at the width of its `as TYPE` (`u8`..`u64`, `f32`, `f64`),
with the same barriers as the builtins on every backend (on ARM64 `--legacy`
a block store used to get `DMB ISH` instead of the builtin's `DSB SY`).

**A volatile access must be naturally aligned** — a u16 at an even
address, a u32/f32 at a multiple of 4, a u64/f64 at a multiple of 8 — as
hardware MMIO registers are. A misaligned volatile access is undefined
behaviour on every backend (UNDEFINED_BEHAVIOR.md): ARM64's `LDAR`/`STLR`
fault on it, and nothing checks it.

### Plain reads in loops

**A plain read is re-executed on every loop iteration.** No optimization moves
a memory read out of a loop, on any backend or at any optimization level: a
`while` condition or loop body that reads a static, an array element,
`load64(p)` or `*(p as T) ->` performs that read each time round (#336; rows
`spin_loop_plain_read_*` check it). **Within one straight-line stretch, repeated
plain reads of the same scalar static may be merged into one** when no store,
call, atomic or `asm` lies between them; a loop iteration always starts a new
stretch. **A call to a function the compiler inlines does not separate reads**:
a function whose body is a single `return` of an expression with no calls, no
loads through a pointer, no indexing and no asm (`fn ready() -> u64 { return
flag }`) is expanded in place, so its static read merges with the caller's like
any other. A call that is not inlined (its body does anything else) separates
them. Reads through a pointer or an array index are not merged today, but do not
rely on that.

So a plain-read spin *terminates* once another thread's store becomes visible,
but it is not a synchronization primitive: a plain read has no ordering — on
arm64 it can be satisfied before earlier loads, and nothing orders the data the
flag publishes. Shared words use `atomic_load` / `atomic_store` or an RMW (below);
a spin on a word another CPU writes uses `atomic_load` and the spin hint
(`pause` on x86_64, `yield` on arm64, §14).

### Atomic operations

Lock-free atomic primitives are available as builtins. The address must be
8-aligned: arm64's exclusives fault on an unaligned word, and an x86_64 `lock`
across a cache line is a split lock. Every static begins 8-aligned (§10), so a
`static u64[1]` word qualifies; a packed struct field may not.

```kr
u64 v   = atomic_load(addr)
atomic_store(addr, v)
u64 ok  = atomic_cas(addr, expected, desired)   // 1 if swapped, 0 if not
u64 old = atomic_add(addr, delta)               // returns the OLD value
u64 old = atomic_sub(addr, delta)
u64 old = atomic_and(addr, mask)
u64 old = atomic_or(addr, mask)
u64 old = atomic_xor(addr, mask)
```

**`atomic_cas` does not return the previous value.** It returns `1` when the
compare matched and the swap happened, `0` when it did not — so it is a
condition, not a value. The read-modify-write family (`atomic_add` and the
four below it) *does* return the old value. Getting these two conventions the
wrong way round turns a spin loop into a function that returns immediately,
which no single-threaded test can see.

What is emitted, measured with `--emit=asm` and by decoding the raw words:

- **x86_64**, IR backend (the default):
  - `atomic_store` is **`xchg [ptr], reg`** through a scratch register. An
    `xchg` with memory is implicitly locked, i.e. a full barrier, so a later
    load cannot pass the store (the `store_buffering_litmus atomic` row measures
    it). The register holding the value you stored is not changed.
  - `atomic_load` is a `mov` followed by `mfence`.
  - `atomic_add` / `atomic_sub` are `lock xadd`; `atomic_cas` is
    `lock cmpxchg`; `atomic_and` / `or` / `xor` are a `lock cmpxchg` retry loop.
- **x86_64, `--legacy`** (and therefore `--emit=obj`/`--emit=lkm`): the same
  instructions (`lock xchg`, `mov` + `mfence`, `lock xadd`, `lock cmpxchg`).
- **ARM64**: `atomic_cas` and the read-modify-writes become **`LDAXR`/`STLXR`**
  retry loops — the *acquire/release* exclusive forms, not plain `LDXR`/`STXR`.
  `atomic_load` and `atomic_store` become **`LDAR`** and **`STLR`**.

That the ARM64 forms carry acquire/release ordering is not incidental: it is
what lets a lock built from `atomic_cas` and `atomic_store` publish the writes
made inside its critical section without an explicit `dmb`.

**Every atomic is sequentially consistent on both architectures**, including
the store→load pattern (store your flag, then load another thread's): on
x86_64 because `atomic_store` is an `xchg`, on ARM64 because a later `LDAR`
cannot pass an earlier `STLR`. **No atomic changes its value operand**: after
`atomic_store(p, v)` or `old = atomic_add(p, v)` the variable `v` still holds
what it held before the call.

**What the `mfence` after an x86_64 `atomic_load` does — and does not.** For
ordinary (write-back) memory it adds nothing: x86 never reorders a load with a
later load or a later store. What it still orders is a load from
write-combining or otherwise weakly-ordered memory before the accesses after
it. It does **not** make an earlier plain store (`store64`, or a store inside
an `asm` block) visible before the load — the fence comes after the load. If a
plain store must be ordered before a later load, make the store an
`atomic_store` or put `dmb()` between them.

---

## 13. Device blocks (MMIO)

For driver code, a `device` block describes a hardware register set at a
fixed base address. Field reads and writes compile directly to volatile
loads and stores of the right width — that is, to exactly what `vload*` /
`vstore*` emit, with the same per-backend caveat: `mfence` on x86_64, but
`LDAR`/`STLR` acquire/release **ordering** on ARM64's default IR backend,
verified by compiling a `device` block and finding 0 `DSB` in the listing.
See §12 above.

```kr
device UART0 at 0x3F201000 {
    Data   at 0x00 : u32
    Flag   at 0x18 : u32
    IBRD   at 0x24 : u32
    FBRD   at 0x28 : u32
    LCRH   at 0x2C : u32
    Ctrl   at 0x30 : u32 rw
}

fn putc(u8 c) {
    // Spin until TX FIFO has room
    while (UART0.Flag & 0x20) != 0 { }
    UART0.Data = c
}
```

Syntax:

- `device NAME at ADDR { ... }` declares a device rooted at `ADDR`.
- `FIELD at OFFSET : TYPE [rw|ro|wo]` declares a register. The access
  specifier (`rw`, `ro`, `wo`) is currently optional and parsed-but-ignored
  — future versions will enforce it.
- Supported field types: `u8`, `u16`, `u32`, `u64` (and signed variants).

A read like `UART0.Data` emits a `vloadN` of the right width at
`0x3F201000 + 0x00`. A write like `UART0.Ctrl = 1` emits a `vstoreN` with
the appropriate barrier.

Device blocks sit on top of the volatile builtins — there is no hidden
mechanism, just a convenient named-register syntax.

---

## 14. Inline assembly

The `asm` keyword emits raw machine instructions at the call site.

### Single instruction

```kr
asm("nop")
asm("cli")
asm("sti")
```

### Multi-instruction block

```kr
asm {
    "cli";
    "mov rax, cr0";
    "sti"
}
```

Each string is **exactly one instruction**, written in **lower case** (hex
digits may be either case: `#0x3C5`, `0xD503201F`), operands separated by
spaces, with no comment inside the string. A `;`, a newline, a carriage
return, `\n` / `\r` (asm text is not escape-processed, so these are two
characters), a tab inside the instruction, a comment (`//`, `/*`, `@`; `#` on
x86_64, riscv32 and xtensa, and on arm64 a `#` that does not start an
immediate) or any text after the instruction is an error at the string
(#245; before 2.11.1 everything after the first instruction was silently
dropped, so `"mov x0, #5; mov x0, #9"` assembled as `mov x0, #5`). Trailing
spaces and tabs are allowed. The `;` *between* strings is a separator of the
block, outside any string. Comments go outside the string:

```kr
asm {
    "str x9, [sp, #-16]!";   // push
    "ldr x0, [sp], #16"      // pop
} in(v -> x9) out(x0 -> v)
```

### Raw hex bytes

When the assembler doesn't recognize a mnemonic, drop to hex:

```kr
asm("0x0F 0x01 0xD9")    // vmmcall (x86_64)
asm("0xD503201F")        // nop (ARM64)
```

### Supported instructions

**x86_64** (`<reg>` is a 64-bit register, `rax` … `r15`; this is the whole
list -- row `lang_doc_x86_asm_list_complete` checks it against the assembler):
- `nop`, `ret`, `hlt`, `int3`, `int 0xNN`, `iretq`, `cli`, `sti`, `cld`,
  `std`, `pushfq`, `popfq`, `cpuid`, `rdtsc`, `rdmsr`, `wrmsr`, `swapgs`,
  `syscall`, `sysret` (returns to 32-bit compatibility mode), `sysretq`
  (returns to 64-bit mode), `ud2` (the guaranteed invalid opcode);
- `pause` (the spin-loop hint, `F3 90`; a no-op on cores without it) and the
  fences `mfence` (full: no load or store passes it), `lfence`, `sfence`;
- `rdrand <reg>` / `rdseed <reg>` (CF = 1 when the register holds a value; CF
  = 0 means the hardware declined and the register is zero), `setc <reg>`
  (writes the register's low byte);
- `lgdt [rax]`, `lidt [rax]`, `sidt [rax]`, `ltr ax`, `invlpg [rax]`;
- caches: `clflush [<reg>]` and `clflush [<reg>+d]` (any 64-bit base, d
  0..0x7FFFFFFF in decimal or 0x hex, no spaces inside the brackets; an index,
  a negative displacement or a 32-bit base is a located error), `wbinvd`, and
  `invd` (discards every cache line without writing it back);
- control registers: `mov cr0|cr2|cr3|cr4, rax`, `mov rax, cr0|cr2|cr3|cr4`;
- port I/O: `in al, dx`, `in ax, dx`, `in eax, dx`, `out dx, al`,
  `out dx, ax`, `out dx, eax`, and the operand-less spellings of the same six,
  `inb`, `inw`, `ind`, `outb`, `outw`, `outd` (port in `dx`);
- registers: `mov <reg>, <reg>`, `mov <reg>, cs`, `push <reg>`, `pop <reg>`,
  and **`call <reg>` / `jmp <reg>`** (indirect, `FF /2` and `FF /4`);
- CRC32C (SSE4.2): **`crc32 <reg>, <reg8>`** (`F2 REX.W 0F 38 F0 /r`; `<reg8>`
  is `al` … `dil` or `r8b` … `r15b`) and **`crc32 <reg>, <reg>`**
  (`F2 REX.W 0F 38 F1 /r`): the source register's name picks the width,
  `crc32 rax, bl` or `crc32 rax, rbx`; `ah` … `bh`, 32/16-bit registers and
  memory operands are refused; check CPUID.1:ECX bit 20 before running
  `crc32`;
- memory: `mov <reg>, [<reg>]` and `mov [<reg>], <reg>` (a base register and
  nothing else between the brackets; 64-bit data registers only, `rsp`
  included), `mov <reg>, [rsp+d]` (a load from the stack, e.g. an interrupt
  frame), `mov <reg>, gs:[d]`, `mov gs:[d], <reg>`, `push gs:[d]`.

A base-register `mov` memory operand takes no displacement or index (`[rcx+8]`,
`[rax+rbx*8]`), no 32/16/8-bit data register (`mov eax, [rcx]`) and no
immediate (`mov [rcx], 5`): each is a located error, as is text after the
closing bracket. `[rsp]`/`[r12]` and `[rbp]`/`[r13]` are encoded with the SIB
byte and the explicit zero displacement the hardware requires.

Every form is matched exactly: `mov cr3, rax junk` or `invlpg [rax]; nop` is
an error, not the first instruction. A `gs:` displacement (`mov rax, gs:[d]`,
`mov gs:[d], rax`, `push gs:[d]`) and `[rsp+d]` are 0 … `0x7FFFFFFF` (a disp32
is sign-extended; larger values used to be truncated to 32 bits), a negative
`gs:` displacement is not supported, and a number that does not fit in 64
bits is an error (#282, #289).

`call <reg>` exists for the one thing `call_ptr` cannot do: enter a function
after changing `rsp` yourself. `call_ptr` is framed normally by the compiler,
and a compiler-managed frame does not survive `rsp` moving underneath it, so a
stack-switching trampoline has to make the call from inline asm. A trampoline
can save and restore its state through memory (`mov [rdi], rsp`,
`mov rsp, [rsi]`), but a form that **writes `rsp`** is sound only in a
`@naked` function, or where the asm also does its own stack switch and never
lets compiled code run on the old frame: a compiler-managed frame does not
survive `rsp` moving underneath it. There is still no immediate arithmetic
(`and rsp, -16`), so the caller does any alignment.

**ARM64** (64-bit forms, except the `crc32c*` forms below; registers `x0` …
`x30`, `sp`, `xzr`, with no leading zeros):
- `nop`, `ret`, `eret`, `wfi`, `wfe`, `sev`, `yield` (the spin-loop hint,
  `D503203F`), `isb`; barriers `dsb sy|ish`, `dmb sy|ish`;
- `dc cvac|cvau|civac|cvap|ivac|isw|csw|cisw, xN`, `ic ivau, xN`,
  `ic iallu|ialluis`, `tlbi vmalle1|vmalle1is|alle1|alle2|alle3`;
- `msr daifset|daifclr, #imm` (0 … 15); `svc`, `smc`, `hvc`, `brk #imm`
  (0 … 65535, decimal or `0x`);
- `msr <sysreg>, xN` / `mrs xN, <sysreg>` for 20+ system registers, written in
  lower case: `sctlr_el1`, `vbar_el1`, `tcr_el1`, `mair_el1`, `mpidr_el1`,
  `currentel`, …;
- `mov xD, xN` (an `sp` operand gives the `add #0` form), `mov xD, #0..65535`,
  `movz`/`movk xD, #imm{, lsl #0|16|32|48}`;
- `and`/`orr`/`eor`/`bic xD, xN, xM` or `#imm` (any 64-bit value with an
  AArch64 logical-immediate encoding, e.g. `#0xffff0000ffff0000`), `orn xD,
  xN, xM`; `add`/`sub xD, xN, xM` or `#0..4095`; `br`/`blr xN`;
- `ldr`/`str xT, [xN{, #0..32760}]` (a multiple of 8), pre-index `[xN,
  #-256..255]!` and post-index `[xN], #-256..255` (they write back, #245);
  `ldp`/`stp xA, xB, [xN{, #imm}]`, `[xN, #imm]!`, `[xN], #imm` (imm a
  multiple of 8 from -512 to 504);
- `crc32cb wD, wN, wM` and `crc32cx wD, wN, xM` (CRC32C, the CRC extension:
  mandatory from ARMv8.1, optional in ARMv8.0 -- check ID_AA64ISAR0_EL1.CRC32).
  These are the one place `w` registers are written: every field is
  register-width checked (`wzr`/`xzr` for register 31; `sp`/`wsp` refused).
  `crc32b`/`crc32x` (the IEEE polynomial) are not encoded.

Register 31 must be spelled as the register the field means: `sp` as a
load/store base, in `add`/`sub` with an immediate, as the destination of a
logical immediate and in `mov` to or from `sp`; `xzr` everywhere else (`add
x0, xzr, #1` and `and xzr, x0, #1` are errors, #276). Refused, located: a
writeback whose base is also a transfer register and an `ldp` naming one
register twice (the architecture leaves them UNPREDICTABLE, #278), `[xN]!`,
an out-of-range offset or an immediate past 2^64. Forms the assembler does
not encode are refused as "not supported by the inline assembler" -- `w`
registers (outside `crc32cb`/`crc32cx`), the `fp`/`lr` aliases (write `x29`/`x30`), shifted or extended
operands (`, lsl #12`), unscaled and register offsets, literal loads, other
barrier options (`dsb ishst`), other `dc`/`ic`/`tlbi` operations and other
mnemonics (`ldadd`, `swp`, `cmp`, `ldur`, …): use a raw hex word for them.

A writeback writes its base register: name it in `in()`/`out()`/`clobbers()`
like any register the block writes. An `sp` writeback must leave SP as it
found it (`str x9, [sp, #-16]!` … `ldr x0, [sp], #16`) and, in Linux user
space, keep it 16-byte aligned.

**riscv32**: `csrr` / `csrrw` check every field (text inside or after one is
an error, #288) and raw hex is exactly eight hex digits after `0x`, one word
per string (#283). **xtensa**: `nop`, `memw`, `simcall`.

For anything not in the built-in table, use the raw hex form.

### I/O constraints

Any `asm(...)` or `asm { ... }` may be followed by `in(...)`, `out(...)`,
and/or `clobbers(...)` clauses that describe how registers flow between
the block and KernRift's local variables.

```kr
import "std/fmt.kr"

fn rdtsc_ns() -> u64 {
    u64 lo = 0
    u64 hi = 0
    asm { "rdtsc" } out(rax -> lo, rdx -> hi)
    return (hi << 32) | lo
}

fn main() {
    println_str(fmt_dec(rdtsc_ns()))
    exit(0)
}
```

A `cpuid` helper with both inputs and outputs:

```kr
fn cpuid_signature() -> u64 {
    u64 leaf = 0
    u64 zero = 0
    u64 a = 0
    u64 b = 0
    u64 c = 0
    u64 d = 0
    asm { "cpuid" }
        in(leaf -> rax, zero -> rcx)
        out(rax -> a, rbx -> b, rcx -> c, rdx -> d)
    return (b << 32) | c
}
```

**Clause semantics**:
- `in(<var> -> <reg>, ...)` — before the block runs, KernRift moves each
  variable's value into its register. The variable keeps its value: the
  block may overwrite the register, the variable is not affected. `<var>`
  must be a local variable — a `static` is rejected on every backend (arm64
  `--legacy` and `-c`/`--emit=obj` used to drop it silently, #204).
- `out(<reg> -> <var>, ...)` — after the block runs, KernRift stores each
  register into its variable. Outputs are store-only — a `static` or `const`
  is rejected on every backend (arm64 `--legacy` and `-c`/`--emit=obj` used
  to drop it silently, #204). The same variable may be an input and an
  output (`in(a -> rbx) out(rbx -> a)`).
- `clobbers(<reg>, ...)` — registers the block overwrites without returning
  a value. No variable is kept in one across the block. Names are checked
  like `in()`/`out()` names.

**The contract** (#214). A variable keeps its value across an asm block
unless it is named in that block's `out()`. So **every integer register the
block writes must be listed** in `out()` or `clobbers()`, or be one of its
`in()` registers; a write to any other register is undefined behaviour — the
compiler may be keeping a live value there. KernRift keeps every variable
that is live across the block out of all the registers it names (a value
that cannot fit elsewhere moves to the stack). The block must also leave as
it found them:
- the stack pointer (which no clause may name, #218);
- the frame pointer and platform registers where the target uses them:
  Windows x86_64 `rbp` and arm64 `x29` (`fp`); Windows arm64 `x18` (the TEB);
  macOS arm64 `x18` (the platform register) and Android arm64 `x18` (the
  shadow call stack). A block that names one of them, or whose instruction
  text writes one — as a destination (any instruction that writes its first
  register, `bic` included), the status register of `stxr`, the second
  register of a pair, exchange or atomic, or by base-register writeback
  (`[x18], #8`, `[x29, #8]!`), in any letter case and in any instruction of
  the string (after a `;` or a newline too) — is refused on those systems
  (#143, #242, #246, #249, #251; raw-byte asm cannot be checked and gets a
  warning). Reading them is allowed. On Linux and bare metal
  (`--target=none`), `rbp`, `x29` and `x18` are ordinary registers for this
  rule;
- the callee-saved SIMD registers: arm64 `d8`–`d15` (`v8`–`v15`), and on
  Windows x64 and in x86_64 UEFI code (`--emit=uefi`, the UEFI slice of
  `--emit=fatimage`) `xmm6`–`xmm15`. The constraint language names integer
  registers only, so `clobbers(v8)` is an error and cannot ask for a save. In
  UEFI code a function firmware can enter saves all ten around its body when
  it holds an `asm` block (*Nonvolatile registers* in the UEFI applications
  section), but a write to one is still undefined behaviour: the compiler may
  be keeping a live value in it across the block;
- on Windows x64, `rsi` and `rdi` unless the block names them (then the
  function saves them). KernRift's own code does not otherwise preserve them
  for a C caller (#160).

In an `@naked` function nothing is saved at all: a block that writes the
return-address register (arm64 `x30`, xtensa `a0`) loses the return address,
as does any other write the naked body does not undo.

There is no `memory` or `cc` clobber, and none is needed: an asm block is
already ordered with the memory accesses around it (a value read before the
block is read again after it), and flags are never live across one. Writing
`clobbers(memory)` is an error that says so.

**Register names** (an unknown name, in any clause, is an error at the name):
- **x86_64**: `rax` `rcx` `rdx` `rbx` `rbp` `rsi` `rdi` `r8` … `r15`. No
  32-bit or 8-bit aliases yet — use the 64-bit form even if the
  instruction operates on a sub-register.
- **ARM64**: `x0` … `x30`. No `w` (32-bit) aliases, no `lr`/`fp` (write
  `x30`/`x29`). Any other name is an error on every arm64 backend
  (`--legacy` and `-c`/`--emit=obj` used to drop it silently, #204).
  `x18` cannot be named on macOS (the platform register), Android (the
  shadow call stack) or Windows (the TEB); on Linux and bare metal it is an
  ordinary temporary (#242, #143).
- **riscv32**: `x0` … `x31` and the ABI names `zero` `ra` `gp` `tp`
  `t0`–`t6` `s0`–`s11` `a0`–`a7` `fp`.
- **xtensa**: `a0`, `a2` … `a15` (#215; until 2.11.1 xtensa took the x86_64
  names, so `in(x -> rcx)` wrote `a1`, the stack pointer).
- **The stack pointer** — `rsp`, arm64 `sp`, riscv32 `sp`/`x2`, xtensa `a1`
  — cannot be an `in()`, `out()` or `clobbers()` register (#218).

**Limitations** (V1):
- Clauses must come immediately after the closing `)` or `}` of the
  asm form, before any other statement.
- `clobbers()` adds no code of its own: what keeps the caller's registers
  is the function's prologue. On every backend — the IR backends, `--O0`,
  `--legacy`, `-c`/`--emit=obj` and `--emit=lkm` — a function whose asm
  names a callee-saved register (in `in()`, `out()` or `clobbers()`) saves
  and restores it: x86_64 `rbx`, `rbp`, `r12`–`r15` and on Windows
  `rsi`/`rdi`, arm64 `x19`–`x28`, `x29` and `x30`, riscv32 `s0`–`s11`,
  xtensa `a12`–`a15`. (Until 2.11.1 the x86_64 legacy prologue saved only
  `rbx` and `r12`, no backend saved `rsi`/`rdi` on Windows, and arm64
  `--legacy`/`-c` saved none of `x21`–`x28` and — except on Windows — a
  leaf function saved nothing at all; #226, #235.) A register the block
  writes **without naming it** is still undefined behaviour, and an `@naked`
  function still saves nothing.
- Only integer GPRs are accepted; no SSE/NEON register constraints.
- No memory-operand constraints (Rust's `in("rax") [ptr]` — not yet).
- On x86_64 `--legacy`, `--emit=obj` and `--emit=lkm`, parameter 0 is kept
  in `rbx` when the function never assigns it — but not when an asm block
  names `rbx` or writes the parameter with `out()` (#214: a block naming
  `rbx` used to destroy it). No other parameter is ever kept in a register.

---

## 15. Floating-point types

KernRift supports IEEE 754 floating-point types: `f32` (single, 32-bit),
`f64` (double, 64-bit), and `f16` (half, 16-bit, storage-only — no
arithmetic, use `f16_to_f32` / `f32_to_f16` for conversion).

### Literals

```kr
f64 x = 3.14          // f64 (default)
f64 y = 0.001
f32 w = 3.14f         // f32 (suffix)
```

### Arithmetic

```kr
f64 a = int_to_f64(6)
f64 b = int_to_f64(7)
f64 c = a * b         // 42.0
f64 d = a + b - c / a
```

Operators `+`, `-`, `*`, `/` work on matching float types. Mixing
float and integer in one expression is a compile error — use the
explicit conversion builtins.

**The same applies to a declaration's initializer** (check C11). `uint64 n = x`
where `x` is an `f64` is refused, and so is `f64 y = 5` — an integer literal's
*bits* read as a float give approximately zero, not the number you wrote. Write
`f64 y = 5.0`, or convert explicitly:

```kr
f64 a = int_to_f64(6)      // 6.0
uint64 b = f64_to_int(3.9) // 3, truncating
```

Both of those were accepted silently before: the variable inherited the
initializer's float kind rather than its declared type, so it formatted as a
float, added as a float against an integer literal, and added as an integer
against a real integer — the bit pattern, not the value.

### Comparisons

```kr
if a < b { ... }
if a == b { ... }
```

All comparison operators (`<`, `>`, `<=`, `>=`, `==`, `!=`) work.
NaN follows IEEE 754: `NaN == NaN` is false. Test for NaN with
`x != x` (true only for NaN).

### Conversions (explicit, no implicit coercion)

| Builtin | Description |
|---|---|
| `int_to_f64(u64) -> f64` | Integer to double |
| `int_to_f32(u64) -> f32` | Integer to single |
| `f64_to_int(f64) -> u64` | Double to integer (truncates toward zero) |
| `f32_to_int(f32) -> u64` | Single to integer |
| `f32_to_f64(f32) -> f64` | Widen single to double |
| `f64_to_f32(f64) -> f32` | Narrow double to single |
| `f32_to_f16(f32) -> f16` | Single to half (storage) |
| `f16_to_f32(f16) -> f32` | Half to single |

### Math library (`std/math_float.kr`)

```kr
import "std/math_float.kr"

f64 r = sqrt(int_to_f64(49))   // 7.0 (hardware)
f64 s = sin(f64_pi())           // ~0.0
f64 e = exp(int_to_f64(1))     // ~2.718
println_str(fmt_f64(e, 6))     // "2.718281"
```

| Function | Description |
|---|---|
| `sqrt(f64) -> f64` | Square root (hardware) |
| `abs_f(f64) -> f64` | Absolute value |
| `neg_f(f64) -> f64` | Negation |
| `sin(f64) -> f64` | Sine |
| `cos(f64) -> f64` | Cosine |
| `tan(f64) -> f64` | Tangent |
| `exp(f64) -> f64` | Exponential (e^x) |
| `log(f64) -> f64` | Natural logarithm |
| `pow(f64, f64) -> f64` | Power (x^y) |
| `floor(f64) -> f64` | Floor |
| `ceil(f64) -> f64` | Ceiling |
| `fmt_f64(f64, u64) -> u64` | Format as decimal string |
| `fmt_f32(f32, u64) -> u64` | Format f32 as decimal string |

### Function ABI

Float arguments use the float register file independently from
integer arguments:

- **x86_64 SysV**: `xmm0`–`xmm7` for float args, return in `xmm0`
- **ARM64 AAPCS**: `d0`–`d7` for float args, return in `d0`

```kr
fn lerp(f64 a, f64 b, f64 t) -> f64 {
    return a + (b - a) * t
}
```

### Precision

| Type | Reliable decimal digits | Range |
|---|---|---|
| `f16` | ~3 | ±65504 |
| `f32` | ~7 | ±3.4 × 10³⁸ |
| `f64` | ~15 | ±1.8 × 10³⁰⁸ |

---

## 16. Allocators and memory management

```kr
import "std/alloc.kr"
```

KernRift ships three allocators in the standard library. All are backed
by `mmap`/`VirtualAlloc` with no libc dependency.

### Low-level: `alloc` / `dealloc`

`alloc(size)` maps a new region and stores an 8-byte size header before
the returned pointer. `dealloc(ptr)` reads that header and calls
`munmap` (Linux/macOS) or `VirtualFree` (Windows) to release the pages.
Previous releases left `dealloc` as a no-op; it now frees for real.

### Arena allocator

Bump-pointer allocator. Fast, no per-object free. Good for
request-scoped or phase-scoped work where you free everything at once.

```kr
u64 a = arena_new(65536)          // 64 KiB slab
u64 p1 = arena_alloc(a, 128)     // bump 128 bytes
u64 p2 = arena_alloc(a, 256)     // bump 256 bytes
arena_reset(a)                    // rewind to start (no munmap)
(u64 total, u64 live) = arena_stats(a)
arena_destroy(a)                  // munmap; warns if bytes still live
```

### Pool allocator

Fixed-size slot allocator with an embedded free list. Constant-time
alloc and free. Ideal for many same-sized objects (nodes, handles).

```kr
u64 pool = pool_new(64, 1024)     // 1024 slots of 64 bytes each
u64 obj = pool_alloc(pool)
pool_free(pool, obj)
(u64 capacity, u64 used) = pool_stats(pool)
pool_destroy(pool)                // warns if slots still in use
```

### Heap allocator

General-purpose variable-size allocator. First-fit with forward
coalescing on free. Use when allocation sizes vary.

```kr
u64 h = heap_new(1048576)         // 1 MiB slab
u64 buf = heap_alloc(h, 4096)
heap_free(h, buf)
(u64 total, u64 freed, u64 live) = heap_stats(h)
heap_destroy(h)                   // warns if blocks still allocated
```

### API summary

| Function | Returns | Description |
|---|---|---|
| `arena_new(capacity)` | arena handle | Create arena with `capacity` bytes |
| `arena_alloc(arena, size)` | pointer | Bump-allocate `size` bytes (8-byte aligned) |
| `arena_reset(arena)` | — | Rewind used offset to 0 |
| `arena_destroy(arena)` | — | Release slab; leak warning if bytes live |
| `arena_stats(arena)` | `(total, live)` | Cumulative allocated bytes, currently live bytes |
| `pool_new(obj_size, count)` | pool handle | Create pool of `count` fixed-size slots |
| `pool_alloc(pool)` | pointer | Pop a slot from the free list |
| `pool_free(pool, ptr)` | — | Return slot; poisons + sets canary |
| `pool_destroy(pool)` | — | Release slab; leak warning if slots in use |
| `pool_stats(pool)` | `(capacity, used)` | Total slots, currently used slots |
| `heap_new(capacity)` | heap handle | Create heap with `capacity` bytes |
| `heap_alloc(heap, size)` | pointer | First-fit allocate (8-byte aligned) |
| `heap_free(heap, ptr)` | — | Free + forward coalesce; poisons + canary |
| `heap_destroy(heap)` | — | Release slab; leak warning if blocks allocated |
| `heap_stats(heap)` | `(total, freed, live)` | Bytes allocated, bytes freed, bytes live |

### Safety features

All three allocators share the same hardening:

- **Guard pages** — A `PROT_NONE` page is mapped at the end of every
  slab. Buffer overruns hit an immediate `SIGSEGV` instead of silently
  corrupting adjacent memory.
- **Double-free detection** — Pool and heap write a `0xDEADBEEFDEADBEEF`
  canary into freed slots/blocks. A second free of the same pointer
  prints a diagnostic and calls `exit(1)`.
- **Use-after-free poison** — Freed memory is filled with `0xEF` bytes
  (pool) or the canary pattern (heap). Reads of freed data return
  obviously wrong values instead of stale data.
- **Leak warnings** — `arena_destroy`, `pool_destroy`, and
  `heap_destroy` walk their metadata and print to stderr if any
  allocations were not freed (or not reset, for arenas).

---

## 17. Imports

Bring functions and declarations from another file into the current
compilation unit:

```kr
import "std/io.kr"
import "std/string.kr"
import "utils.kr"
```

**Every `import` must come before every declaration in its file.** Comments and
blank lines may precede them; a `fn`, `static`, `const`, `struct`, `enum`,
`type` or `device` may not. The import scanner reads only the leading run and
stops at the first declaration, so an import placed after one is never opened —
a misplaced `import` is a hard error naming the rule, not a silently dropped
line.

Import paths are resolved:

1. Relative to the importing file's directory
2. Then in the standard library location: `~/.local/share/kernrift/`
   (or `%LOCALAPPDATA%\KernRift\share\` on Windows)

An **absolute** path (one starting with `/`) is used as written, with no
search. It used to be joined to the importing file's directory too, so it
worked from `krc m.kr` and failed from `krc sub/m.kr` (`cannot open import:
sub//...`).

Every file the import system reads -- the one named on the command line and
each import -- may start with a `#lang` line (§22) before its imports; the
import scanner skips it exactly as the lexer does. A file that starts with a
UTF-8 byte-order mark is refused (`file:1:1: error: this file starts with a
UTF-8 byte-order mark (bytes EF BB BF), which is not accepted; save it as
UTF-8 without a BOM`): it is not skipped, so every reader of a file sees the
same bytes. An import that names a directory, or anything else that is not a
regular file, is refused as such (`error: cannot import '<path>': it is a
directory or another non-regular file, not a source file`). Each file is also
parsed within its own bounds: a declaration cut off at the end of an imported
file (`fn tail` and nothing after it) is reported as `expected '(', got end of
file` at the end of THAT file, not against the file that imported it.

**An import path is a plain path, not an escaped string.** It is the bytes
between the quotes, on the same line as `import`, and is written with `/` on
every host (Windows accepts `/` too). The import scanner opens exactly those
bytes, so anything on which it and the string lexer could read the line
differently is refused before any file is opened, at the offending `line:col`:

| Import line | Diagnostic |
|---|---|
| `import "a\"b.kr"` (any backslash) | `import path contains a backslash; escapes are not decoded in an import path, so write it with '/' (which every host accepts)` |
| `import "a.kr` (no closing quote on the line, or end of file) | `unterminated import path: the closing '"' must be on the same line as the opening one` |
| `import ""` | `empty import path` |
| a NUL byte in the path | `import path contains a NUL byte` |
| `import` with no `"` after it on its line | `` `import` needs a quoted path on the same line, as in import "std/io.kr" `` |

Before this, `import "q\" "` opened a file named `q\` while the parser saw a
different string, and an unclosed path ran on across lines to the next quote.

**KernRift and MLRift scan imports and lex source identically** — the same
path rules, the same per-file lexing, the same number and string forms, and the
same text for every lexer and import-scanner diagnostic (MLRift's own extension,
`.mlr`, aside; parser and semantic diagnostics keep each compiler's own frame). The two
deliberate differences are listed in MLRift's `docs/LANGUAGE.md` §17: MLRift
has no `let` keyword, and under `--target=amdgpu-native` it redirects a
`std/hip.mlr` import to `std/hip_kfd.mlr`.

Circular imports are detected and rejected. Each file is compiled at most
once regardless of how many files import it.

**A compilation unit -- the file named on the command line with everything it
imports -- holds at most 2 097 152 tokens and 2 097 152 AST nodes**
(`KRC_TOKEN_CAP` in `src/lexer.kr`, `KRC_AST_NODE_CAP` in `src/ast.kr`). Going
past either is a located error, never a truncated program: `file:line:col:
error: too many tokens: the compiler holds 2097152 per compilation unit (this
file with all its imports); ...` at the first token that does not fit, in the
imported file it is in, and `too many AST nodes: ...` at the token the parser
had reached. The compiler itself is about a fifth of that.

---

## 18. Built-in functions

All of these are compiler intrinsics — no runtime library, no imports
needed.

### I/O

| Function | Description |
|---|---|
| `print(a, b, ...)` | Typed, variadic (v2.8.3). Each arg is formatted according to its type: string literals emitted as-is, integers as decimal, floats via `fmt_f64`/`fmt_f32`, bools as `true`/`false`, chars as a single byte. Args are space-separated; no trailing newline. |
| `println(a, b, ...)` | Same, plus a newline. |
| `print_str(s)` | Print a null-terminated string from a pointer variable (for results of `int_to_str`, `fmt_hex`, etc.). |
| `println_str(s)` | Same, plus a newline. |
| `write(fd, buf, len)` | Write `len` bytes from `buf` to file descriptor `fd`. Returns bytes written, or a negative errno (Windows: −5 for every failure). |
| `read(fd, buf, len)` | Read up to `len` bytes into `buf` (IR backend only; `--legacy` has no `read`). Same results as `file_read`. |
| `file_open(path, flags)` | Open a file. Returns a descriptor. |
| `file_read(fd, buf, len)` | Read up to `len` bytes. Returns the count, 0 at end of file, or a negative errno (Windows: −5 for every failure, the cause in `sys_last_errno`; a pipe whose writer has closed is end of file, 0). |
| `file_write(fd, buf, len)` | Write `len` bytes. Returns bytes written, or a negative errno (Windows: −5 for every failure). |
| `file_close(fd)` | Close a descriptor. |
| `file_size(fd)` | Size of an open file, or a negative errno (Windows: −5). Linux, Android and macOS rewind the file to offset 0 (two `lseek`s); Windows leaves the position unchanged. On a pipe or console the result is not a file size (Linux −ESPIPE; Windows −5, 0, or the bytes currently buffered). |

On every target, descriptors 0, 1 and 2 are the standard input, output and
error for every I/O builtin (`read`, `file_read`, `write`, `file_write`,
`file_size`); on Windows they become `GetStdHandle(−(10 + fd))`, and any other
value is a handle from `file_open`. A Windows failure is reported as −5 (EIO)
whatever its cause; `sys_last_errno` (`std/sys.kr`) gives the cause, mapped to a
Linux errno, if called immediately after the failing builtin. On **x86
Windows** (`--arch=x86`) a failed `file_open` or `file_size` is −1, which
`is_errno` recognises, and a failed `read`, `file_read`, `write` or
`file_write` returns 0, not −5 (#468).

On the 32-bit targets the kernel answers in a 32-bit register. The builtins
read it as libc does: 0xFFFFF001 to 0xFFFFFFFF is an error and becomes the
negative errno as a full 64-bit value, the same one as on a 64-bit target
(v2.12.1, #451); every other value, such as an address above 0x80000000, is a
result and is zero-extended. The low 32 bits are always the kernel's.

**macOS:** the result is −errno too (since v2.12.1, #164), but the NUMBERS are
Darwin's: 1 to 34 (`ENOENT`, `EBADF`, `EACCES`, ...) are the same as Linux's
except 11 (`EDEADLK`; `EAGAIN` is 35), and higher ones differ (`ENOSYS` 78, not 38).

**f-strings** (v2.8.3): `f"x = {x}, pi ≈ {3.14}"` interpolates each
`{expr}` with the same type-directed formatter `print` uses. The literal
segments between the interpolations take **exactly the escape sequences a
plain `"..."` literal takes** — `\n \t \r \0 \\ \" \' \b \f \v \a \e` and
`\xHH` (exactly two hex digits; any other escape is an error) — so
`f"a\nb={n}\n"` is two lines, not a backslash and an `n`. A
literal brace is written `{{` or `}}` (`\{` and `\}` also work). f-strings
compose with variadic `println`:

```kr
println(f"result = {answer} ({percent}%)")
```

**When to prefer `*_str`:** `print(variable)` formats the variable as a
decimal integer (or float/bool/char, based on its static type). If your
variable holds a string *pointer* — e.g. the return of `int_to_str` or a
manually-built buffer — reach for `print_str` / `println_str`.

### Memory

| Function | Description |
|---|---|
| `alloc(size)` | Heap-allocate `size` bytes. Returns a pointer. |
| `dealloc(ptr)` | Free a previously allocated block. |
| `memcpy(dst, src, len)` | Copy `len` bytes. |
| `memset(dst, val, len)` | Fill `len` bytes with `val`. |
| `str_len(s)` | Length of a null-terminated string. |
| `str_eq(a, b)` | 1 if two null-terminated strings are equal, 0 otherwise. |
| `sizeof(T)` | Compile-time byte size of a scalar type or struct. `sizeof(u64)` is 8; `sizeof(SomeStruct)` is its packed size (fields are laid out with no padding — see §7). Folds to a constant at compile time. |

### Pointer load/store

| Function | Description |
|---|---|
| `load8/16/32/64(addr)` | Read a value of the given width, zero-extended to `u64`. Always performed, even if the result is unused; kept in program order by the compiler but no hardware barrier (use `vload*` for MMIO). |
| `store8/16/32/64(addr, val)` | Write a value of the given width. |
| `vload8/16/32/64(addr)` | Volatile load for MMIO — `mfence` on x86_64, `LDAR*` acquire on arm64 IR (§12). |
| `vstore8/16/32/64(addr, val)` | Volatile store for MMIO — `mfence` on x86_64, `STLR*` release on arm64 IR (§12). |

### Atomic

| Function | Description |
|---|---|
| `atomic_load(ptr)` | Sequentially-consistent load. |
| `atomic_store(ptr, val)` | Sequentially-consistent store. |
| `atomic_cas(ptr, exp, new)` | Compare-and-swap. Returns 1 on success. |
| `atomic_add/sub/and/or/xor(ptr, val)` | RMW, returns old value. |

### Bit manipulation

| Function | Description |
|---|---|
| `bit_get(v, n)` | Bit `n` of `v` (0 or 1). |
| `bit_set(v, n)` | Return `v` with bit `n` set. |
| `bit_clear(v, n)` | Return `v` with bit `n` cleared. |
| `bit_range(v, start, width)` | Extract `width` bits starting at `start`. |
| `bit_insert(v, start, width, bits)` | Insert `bits` into `v` at position `start`. |
| `bit_toggle(v, n)` | Return `v` with bit `n` flipped. |

### Signed comparison

The normal `<`, `<=`, `>`, `>=` operators are type-directed — signed when
an operand is `i8`..`i64`, unsigned otherwise (see §4). To force a signed
comparison on unsigned operands (raw `u64` bit patterns):

```kr
signed_lt(a, b)    signed_gt(a, b)
signed_le(a, b)    signed_ge(a, b)
```

### Platform and process

| Function | Description |
|---|---|
| `exit(code)` | Terminate the process with an exit code. |
| `get_target_os()` | Target OS: `0`=Linux, `1`=macOS, `2`=Windows, `3`=Android, `4`=none (bare metal, `--target=none`). |
| `get_arch_id()` | Compile-time arch ID: `1` Linux x86_64, `2` Linux arm64, `3` Win x86_64, `4` Win arm64, `5` macOS x86_64, `6` macOS arm64, `7` Android arm64, `8` Android x86_64, `9` bare-metal x86_64, `10` bare-metal arm64, `11` bare-metal riscv32, `12` bare-metal xtensa, `13` arm32 (Linux and bare metal), `14` Android arm32, `15` x86 (every OS). Hosted riscv32 returns `1` (#462). |
| `exec_process(path)` | Spawn and wait for a process (argv = `{path, NULL}`). Returns exit code. If the program declares `static u64 exec_errno`, a failed `execve` (Linux, Android, macOS) returns with −errno in it. Not on the 32-bit targets: there the call is a compile error. |
| `exec_process_argv(path, argv)` | Like `exec_process` but with an explicit NULL-terminated `argv` pointer array. On Windows the arguments are quoted into one command line that the child's parse (UCRT rules, see *Command-line arguments on Windows* below) returns unchanged, except that every `"` in `argv[0]` is dropped (UCRT's `argv[0]` rule has no escape for one; `argv[1..]` always arrive intact; an `argv[0]` of nothing but `"` arrives as an empty string, quoted as `""` so the command line is never empty -- Windows would substitute the program path). The quoting honours the ANSI code page's lead bytes the same way, so a trail byte `0x5C` is never doubled as a backslash before a quote; a lead byte that ends an argument (not a whole character) is dropped and the argument quoted, since passed through it would swallow the separator or closing quote after it. A line over 32767 bytes exits 122, and a child that cannot be started (`CreateProcessA` fails) exits 124 where Linux would return with `exec_errno` set ([RUNTIME_EXIT_CODES.md](RUNTIME_EXIT_CODES.md)). |
| `set_executable(path)` | `chmod +x` equivalent. |
| `time_ns()` | Monotonic clock reading in nanoseconds (`CLOCK_MONOTONIC`). On macOS: `mach_absolute_time` scaled by the timebase (#621), so it also stops while the machine sleeps, like `CLOCK_MONOTONIC`; it needs macOS 10.12 or later (an older kernel does not report `mach_absolute_time`, and time_ns returns 0), and it returns 0 if either trap fails. `std/time.kr`'s `time_now()` is this same clock. |
| `get_module_path(buf, size)` | Write the current binary's path into `buf`. Returns the length, or `0` if no path is available — which is the answer on Linux, macOS, Android and `--target=none`; only Windows resolves a real path. |
| `fmt_uint(buf, val)` | Format `val` as decimal into `buf`. Returns length. |
| `syscall_raw(nr, a1, a2, a3, a4, a5, a6)` | Raw syscall with up to 6 args. The number is passed as it is; a failure is −errno on every Unix target, macOS included. On a 32-bit target 0xFFFFF001 to 0xFFFFFFFF is sign-extended to the 64-bit −errno and any other value zero-extended, as for the I/O builtins. |

**Command-line arguments on Windows.** A program reads its arguments through `static u64 cli_argc` / `static u64 cli_argv` (and `cli_envp`), which the `main` prologue fills. On Windows there is no argv from the loader, so the emitted prologue parses `GetCommandLineA()` itself, with the current MSVC CRT's (UCRT's) rules, into a fresh buffer: `argc` counts `argv[0]`, `argv[argc]` is 0, `cli_envp` stays 0, and the result matches what a C program built with MSVC sees. Whitespace is space or tab; `argv[0]` runs to the first whitespace outside quotes with every `"` dropped and no backslash rule; in later arguments `2n` backslashes before a `"` give `n` backslashes and the `"` delimits, `2n+1` give `n` and a literal `"`, other backslashes are literal, `""` inside quotes is a literal `"`, and `""` alone is an empty argument. Lead bytes are honoured as UCRT honours them: the prologue asks `GetCPInfo(CP_ACP)` for the ANSI code page's lead-byte ranges, and a lead byte takes the byte after it verbatim, so on a DBCS code page (932, 936, 949, 950 -- Japanese, Chinese, Korean) a trail byte `0x5C` is part of a character, not a backslash: `"C:\データ\表"` is one argument even though `表` is `95 5C` in code page 932. A lead byte with nothing after it ends the argument there (UCRT itself reads past the terminating NUL in that case). If `GetCPInfo` fails the parse has no lead bytes, as UCRT's own does when it cannot read a code page; single-byte and UTF-8 code pages have none either. A `@naked fn main` gets no parse (it sees `cli_argc = 0xFFFFFFFF` and the raw command line in `cli_argv`), and so does a `--legacy` build. If the argv buffer cannot be allocated the program exits 121 ([RUNTIME_EXIT_CODES.md](RUNTIME_EXIT_CODES.md)).

**Compile-time OS branches.** An `if` (or `else if`) whose condition is exactly `get_target_os()` or `get_arch_id()` compared with `==` or `!=` against an integer literal, in either order, is decided at compile time: the arm that cannot run on this target does not count, so it may call an `extern fn` that only another target can resolve (e.g. a Windows import in the `get_target_os() == 2` arm of a Linux build) on every backend, and functions that only that arm calls, or takes the address of with `fn_addr`, are not compiled. The default (IR) backend also drops the arm from the program; `--legacy` still emits it as code that never runs, including those calls (to an extern left unresolved, to a function of the program a trap instruction) and addresses (#430) — harmless (the branch is never taken; for an extern that only another target can resolve, such as a Windows import in a Linux build, no relocation, import or binding is made), but a call to a name in the Windows import table, in the other Windows architecture's arm (the ARM64 arm of an x86_64 build, or the reverse), is routed and bound under `--legacy` like any call: its DLL is imported, which for the synch DLL brings the Windows 8 floor (see "Windows executables need no linker for the built-in import table" below). Portable code that wants the dead arm gone from the binary builds with the IR backend. Nothing else qualifies, and those cases keep both arms, so an unresolvable extern in either arm is still refused: the value passed through a variable (`u64 o = get_target_os()  if o == 2`), a comparison against a non-literal, any other operator (`<`, `>=`, ...), a `@builtin_override` of either function, a ternary (`get_target_os() == 2 ? a() : b()`), and a `while` condition.

### Function pointers

| Function | Description |
|---|---|
| `fn_addr("name")` | Get the address of a named function. **The name is a string literal**, resolved at link time — `fn_addr(name)` with a bare identifier is refused, because the resolver strips the quotes it expects and would otherwise look up a name two characters shorter than the one you wrote. |
| `call_ptr(addr, ...)` | Call a function by address with any number of arguments. The caller's signature must match the target's or the result is undefined. A struct argument is passed by value, exactly as in a direct call. The target must return a scalar: `call_ptr` cannot know its target's return type, so a struct-returning target is undefined. On a 32-bit target a `uint64`/`int64` argument takes two argument slots, and the result of an I/O builtin or `syscall_raw` is one: for a `uint32` parameter, store it in a `uint32` first. **Current 32-bit behaviour (arm32, x86, riscv32, xtensa; see #657/#671, which will replace this):** the result is the low 32 bits of what the target returns, so a target returning `uint64`/`int64` loses its high half (0x100000005 comes back as 5; on a 64-bit target the whole value comes back). An argument takes the width of its static type, not of the target's parameter: a `uint64`/`int64` variable or expression takes two slots, a `uint32`/`int32` one, and an integer literal takes two slots only when its value does not fit in 32 bits. So `call_ptr(p, 7)` to a `uint64` parameter fills one slot, the target reads garbage in the high half, and every later argument is read from the wrong slot; pass a `uint64` variable instead. On arm32 a two-slot argument starts at an even slot. |
| `call_ptr_f64(addr, ...)` | As `call_ptr`, for a callee returning `f64`: the result is an `f64`, so arithmetic and comparisons on it are float operations. KernRift returns an `f64` as its bit pattern in the integer return register (`rax`, `x0`), or the register pair on a 32-bit target (`r0:r1` on arm32, `edx:eax` on x86, `a0:a1` on riscv32), and that is what `call_ptr_f64` reads; under `--legacy` (x86_64, arm64), where a function returns an `f64` in `xmm0`/`d0`, it reads that. Calling C code: on x86_64 and arm64 the IR backend passes `f64` arguments in integer registers too (`rdi`.., `x0`..), while C passes and returns `double` in `xmm0`../`d0`..; only `--legacy`, which uses the float registers as C does, matches C there, for the arguments and the result. On the 32-bit targets KernRift matches soft-float C only: arm32 `gnueabi` (`r0:r1` pairs) and riscv32 `ilp32` (`a0:a1`). Hard-float C -- arm32 `gnueabihf` (`d0`..) and riscv32 `ilp32d` (`fa0`..) -- does not match, and on x86 a C function returns `double` in `st(0)` (its stack arguments do match). Refused on xtensa, which has no `f64`. |

Example — passing a comparator to a generic sort-ish loop:

```kr
fn asc(u64 a, u64 b) -> u64 { return a < b }
fn desc(u64 a, u64 b) -> u64 { return a > b }

fn sorted(u64 a, u64 b, u64 cmp) -> u64 {
    if call_ptr(cmp, a, b) != 0 { return a }
    return b
}

fn main() {
    u64 c = fn_addr("asc")
    exit(sorted(3, 7, c))        // → 3
}
```

### Cache and memory-ordering builtins (ARM64 / x86)

| Function | Description |
|---|---|
| `sqrt(x)` / `sqrt_f64(x)` | Square root of an `f64`. The same operation under two names. |
| `sqrt_f32(x)` | Square root of an `f32`. |
| `fma_f64(a, b, c)` | Fused multiply-add: `a * b + c`, rounded once. |
| `f32_to_f64(x)` / `f64_to_f32(x)` | Widen and narrow between the two float widths. |
| `f32_to_int(x)` / `f64_to_int(x)` | Truncate a float to an integer. |
| `int_to_f32(n)` / `int_to_f64(n)` | Convert an integer to a float. |
| `f16_to_f32(bits)` / `f32_to_f16(x)` | Half-precision conversion. `f32_to_f16` yields the 16 bits as an integer; `f16_to_f32` takes them back. |
| `signed_lt/le/gt/ge(a, b)` | Signed comparison of two `u64`-typed values, for when the bits are known to be a signed quantity. |

A float literal is an `f64`, and passing one to an `f32` built-in narrows it
automatically. **That was not true up to and including v2.10.0**, where
`sqrt_f32(16.0)` answered `0.0` while `sqrt_f32(x)` for an `f32` `x` answered
`4.0` — the literal's f64 bit pattern was read as an f32, and the low half of
`16.0` (`0x4030000000000000`) is all zeros, so the wrong answer was a clean,
plausible zero rather than a crash. `f32_to_f64` and `f32_to_int` had it too.
On a compiler that old, narrow explicitly with `f64_to_f32`.

| Function | ARM64 | x86_64 | Description |
|---|---|---|---|
| `isb()` | `ISB` | nop | Instruction-sync barrier. |
| `dsb()` | `DSB SY` | `MFENCE` | Full data-sync barrier — waits for completion. |
| `dmb()` | `DMB ISH` | `MFENCE` | Data-memory barrier (inner-shareable). |
| `dcache_flush(addr)` | `DC CIVAC + DSB ISH + ISB` | `CLFLUSH + MFENCE` | Writeback + invalidate one cache line. |
| `icache_invalidate(addr)` | `IC IVAU + DSB ISH + ISB` | nop (coherent) | Invalidate one I-cache line. |

---

## 19. Annotations

Annotations appear immediately before a function or struct declaration.

### `@export`

Marks a function for inclusion in the output binary's symbol table (for
linking or ELF object introspection).

```kr
@export
fn my_entry() { }
```

In an object file (`-c` / `--emit=obj`: ELF, COFF and Mach-O alike) an
`@export` function is an external symbol a C program can call; the other
functions stay local.

**Calling KernRift from C on Windows** (a COFF object linked into a C
program, Appendix C): KernRift code does not preserve `rsi`, `rdi` or `xmm6`–`xmm15`,
which Win64 makes nonvolatile (#160) — nor does an asm block that writes
them (§14). The C caller must treat every call into
KernRift as clobbering them (for example, call through a small wrapper that
saves them) — see the
[Windows notes](#windows-unwind-tables-frames-and-what-they-require-of-you).

### `@section("name")`

Places the function in a named section for kernel / bare-metal
layouts. Under `--emit=asm` the listing emits a gas-style directive
(`.section .text.init,"ax",@progbits`) before the function's label,
so the output round-trips through GNU as + ld with a user-supplied
linker script. The name is a string literal, escapes decoded
(`".text.a\x62c"` is `.text.abc`); a NUL, line feed or carriage
return in it is refused, since it is written on one line of the listing.

```kr
@section(".text.init")
fn _start() { }   // placed in a separate section
```

Under `--emit=obj` the name is captured but the ELF relocatable still
groups all code into `.text` — full multi-section object emit is on
the roadmap.

### `@naked`

Emits a function with no prologue/epilogue. Useful for interrupt handlers
and low-level entry points that manage their own stack.

```kr
@naked fn isr() {
    asm { "cli"; "nop"; "iretq" }
}
```

**A `@naked` function may not declare a return type**, and this is a real limit
rather than an oversight: the all-paths-return check cannot see into an asm body,
and nothing in the compiler can verify that the asm leaves a value in the return
register. `@naked fn f() -> uint64 { ... }` is refused.

**The way to get a register into a variable is an `out()` constraint on an
ordinary function**, which needs no `@naked` at all:

```kr
fn readctr() -> uint64 {
    u64 r = 0
    asm { "mrs x0, cntvct_el0" } out(x0 -> r)
    return r
}
```

That compiles on arm64 and returns the counter. The older workaround — store the
register to memory from asm and read it back with `load64` — is no longer
necessary; it rested on an unchecked assumption about which register was still
live.

**On Windows a naked body may not move the stack pointer or write the frame
register**, an arm64 naked function cannot call anything, `--legacy` `@naked` is
refused, and a naked `main` gets `cli_argv` = 0 — see the
[Windows notes](#windows-unwind-tables-frames-and-what-they-require-of-you).

**And `@naked` binds to the NEXT function declaration, with nothing in
between.** An attribute separated from its function by an inserted declaration
silently attaches to that declaration instead, which for a hand-written stack
frame means the frame and the annotation end up on different functions. The
parser refuses a detached `@naked` for exactly this reason.

### `@noreturn`

Marks a function that never returns (e.g. `panic`, infinite loops).
The compiler omits the epilogue.

```kr
@noreturn fn panic() {
    write(2, "panic\n", 6)
    while true { asm("hlt") }
}
```

### `@builtin_override`

Defining a function whose name matches a recognized built-in (`str_len`,
`time_ns`, `memcpy`, ...) is a **compile error**: the user body would win
at every call site, and silent shadowing has produced invisible bugs.
Annotating the definition with `@builtin_override` declares the shadowing
deliberate — calls then resolve to the user body on every backend.

```kr
@builtin_override
fn str_len(uint64 s) -> uint64 {
    // custom implementation; calls to str_len() use this body,
    // not the built-in
    ...
}
```

`extern fn` declarations are exempt and keep their documented behavior:
`extern fn write(...)` shadows the built-in without any annotation
(see section 24). Struct methods (`fn Type.name`) never collide with
built-ins — they dispatch via dot syntax — so they need no annotation.

### `@shared`

Placed on a `static`: the static is deliberately declared in more than one file
and every declaration is the same variable. Every declaration of the name must
carry it, with the identical type and at most one non-zero initializer. See
[One declaration per name, and `@shared`](#one-declaration-per-name-and-shared)
in section 10.

```kr
@shared
static u64 cli_argc
```

### `@packed`

Accepted on struct declarations. KernRift structs are *already* packed
(no alignment padding), so this annotation is currently a no-op that
documents intent.

```kr
@packed struct Header {
    u8  kind
    u32 length
    u8  flags
}
```

### Analysis annotations: `@ctx`, `@eff`, `@caps`, `@acquires` / `@releases`

A separate family of annotations feeds the optional effect / capability /
lock analysis passes (`krc check`): `@ctx(...)` declares an execution
context, `@eff(...)` the effects a function may perform, `@caps(...)` the
capabilities it requires, and `@acquires(...)` / `@releases(...)` track
lock ownership for the deadlock-cycle check. They are advisory pre-1.0
and do not affect codegen. See [EFFECT_SYSTEM.md](EFFECT_SYSTEM.md) for
the full model.

---

## 20. Compiler CLI

```sh
krc <file.kr>                        # compile to <stem>.krbo (fat binary, all 8 slices)
krc <file.kr> -o out                 # specify output name
krc <file.kr> --arch=x86_64 -o out   # single-arch native ELF
krc <file.kr> --arch=arm64 -o out    # single-arch ARM64 ELF
krc <file.kr> --arch=arm32 -o out    # 32-bit ARM (ARMv7-A) ELF
krc <file.kr> --arch=x86 -o out      # 32-bit x86 (IA-32) ELF; --emit=pe for a Win32 .exe
krc <file.kr> --targets=linux-x64,macos-arm64 -o out.krbo   # custom fat subset (v2.8.x)

# Single target (one platform, host or cross) instead of a fat binary,
# in that OS's own container:
krc <file.kr> --target=linux -o out              # Linux ELF, x86_64
krc <file.kr> --target=macos -o out              # Mach-O, x86_64 (Rosetta on Apple Silicon)
krc <file.kr> --arch=arm64 --target=macos -o out # Mach-O, arm64
krc <file.kr> --target=windows -o out.exe        # PE, x86_64
krc <file.kr> --target=android -o out            # Android PIE ELF, arm64

# Emit format (aliased since v2.8.4):
#   elfexe / elf                                        → Linux ELF
#   pe                                                  → Windows PE
#   macho                                               → macOS Mach-O
#   android                                             → Android PIE ELF
#   obj   (or -c)                                       → ELF relocatable (.o / .obj)
#   lkm                                                 → Linux kernel module (.ko) — see docs/LKM.md
#   asm                                                 → annotated assembly listing (to -o path)
#   ir                                                  → IR dump per function (to stdout; not SSA -- linear three-address code, see src/ir.kr)
#   image                                               → raw flat binary, no container (bare metal; --image-header prefixes an arm64 or arm32 boot header; --reset-vector selects the x86_64 QEMU -bios form — emits the stage and boots, see below)
#   uefi                                                → UEFI application (PE32+) that firmware loads and enters directly
#   fatimage                                            → ONE boot image with several boot paths: x86_64 multiboot + UEFI and arm64 Image in one file (needs --arch=x86_64,arm64 — see below)
krc <file.kr> --emit=pe -o out.exe
krc <file.kr> --emit=macho -o out
krc <file.kr> --emit=android -o out
krc <file.kr> -c -o out.o            # shorthand for --emit=obj
krc <file.kr> --emit=lkm -o mod.ko   # Linux loadable kernel module (x86_64 only)
```

### How `--target=`, `--emit=`, `--arch=`, `--targets=` and `-g` combine

The flags are read first and resolved once, so their order on the line never
matters, and a combination that would silently drop one of them is an error
(exit 1, no output file) rather than a build:

* **Fat or single.** The output is the 8-slice fat binary when `--targets=` is
  given, or when none of `--arch=`, `--emit=`/`-c` or a hosted `--target=`
  (`linux`, `macos`/`darwin`, `windows`/`win`, `android`) is. Anything else
  builds one binary. `--freestanding` alone stays fat; `--target=none` alone
  is refused ("cannot build a fat binary").
* **`--target=` without `--emit=` chooses the container:** linux → ELF
  executable, macos → Mach-O, windows → PE, android → Android PIE —
  byte-identical to the matching `--emit=`. **The ELF carrier:** with
  `--freestanding`, `--target=macos` and `--target=windows` keep the ELF
  container (code with that OS's ABI in an ELF, for ABI tests run on Linux).
* **`--target=` and `--emit=` must agree.** An `--emit=` that builds an
  executable for another OS than `--target=` names is refused, in either
  order and under every alias (`--target=macos --emit=pe`,
  `--target=linux --emit=macho`, …); only the last `--emit=` counts. The ELF
  family is accepted next to `--freestanding --target=macos|windows` (the
  carrier). The OS-neutral emits — `obj`/`-c`, `asm`, `ir`, `lkm` and the
  bare-metal ones — take their OS from `--target=`.
* **Architecture.** `--arch=` if given; else the architecture an `--emit=`
  spelling names; else arm64 for the Android PIE; else x86_64 (on every host).
  The spellings that name an architecture **select it**, and refuse an
  `--arch=` naming another one (riscv32 and xtensa included):

  | spelling | architecture |
  |---|---|
  | `elf-arm64`, `linux-arm64`, `mac-arm64`, `windows-arm64`, `win-arm64` | arm64 |
  | `elf-x86_64`, `linux-x86_64`, `linux-x86-64`, `mac-x64`, `windows-x64`, `win-x64` | x86_64 |

  Write the plain spelling (`--emit=elfexe`, `macho`, `pe`) to keep any
  `--arch=`.
* **`--targets=` is a list of slice names**, exact and lower-case:
  `linux-x64`, `linux-x86_64`, `linux-arm64`, `linux-aarch64`, `win-x64`,
  `windows-x64`, `win-arm64`, `windows-arm64`, `mac-x64`, `macos-x64`,
  `mac-arm64`, `macos-arm64`, `android-arm64`, `android-x64`,
  `android-x86_64`, and `all`. An unknown, upper-case or empty name, an empty
  list, and a second `--targets=` with a different value are errors;
  duplicates are fine. Every name already chooses an OS and an architecture,
  so `--targets=` cannot be combined with a hosted `--target=`, an `--arch=`,
  an `--emit=` or `-c` (or `-g`). A `--targets=` build compiles only the
  slices it lists — a program whose inline asm is arm64-only builds with an
  arm64-only list — and when a slice fails, a `note:` line after the error
  names it; `--asm-strict` checks each listed architecture, each asm string
  for the first listed slice whose compile-time OS/arch tests keep it.
* **`-g` writes DWARF only into an x86_64 or arm64 ELF executable** — hosted
  Linux, `--freestanding`, the ELF carrier, `--target=none`. It is refused for
  PE, Mach-O and Android PIE (by `--emit=` or by `--target=`), objects (`-c`,
  `--emit=obj`), `--emit=lkm`, `--emit=asm`, `--emit=ir`, fat binaries
  (default or `--targets=`), and riscv32/xtensa, until those containers get
  debug information.
* **Output names without `-o`:** `--target=windows` (or `--emit=pe`) writes
  `<stem>.exe`, `-c` `<stem>.o`, any other single build `<stem>`, a fat build
  `<stem>.krbo`. A typed `-o` is always used as given, `-o a.krbo` included.

### Bare-metal flat images (`--emit=image`)

```
krc prog.kr --arch=arm64 --target=none --emit=image --load-addr=0x40400000 -o prog.img
```

Emits a raw flat binary: there is no container, and nothing is truncated
(`memsz == filesz`). Byte 0 is the first code byte unless something is
prefixed, and this format has **three** such front-of-file forms, never more
than one at a time:

* **arm64 and arm32, `--image-header`** (below) — the 64-byte Linux `Image` header, or on arm32 the zImage header.
* **x86_64 and x86, `--stack-top=`** (below) — a multiboot header.
* **x86_64, `--reset-vector`** (below) — not a header at all but a whole
  16→32→64-bit stage, several hundred bytes of it, with the compiler's
  payload placed *after* it.

They occupy the same slot and cannot combine: `--image-header` is refused on
x86_64 and x86, and `--reset-vector` is refused on arm64 and never emits
`--stack-top=`'s multiboot stub. So at most one thing ever precedes code.
The build prints a report line the boot tooling parses:

```
image: arch=arm64 entry=620 filesz=1048 memsz=1048 load=1077936128
```

`entry` is a **file offset**, because a flat image has no `e_entry` and this
report line is the only place it is recorded. Which offset depends on the
flags: the entry function is a live `_start` if the program has one and
`main` otherwise, and with `--stack-top=` (below) `entry` is instead the
offset of the **emitted entry stub**, which is what a loader or a reset
vector must start at. Two forms override that, both to `0`: under
`--image-header` the header's first word branches to the stub, and under
`--reset-vector` the stage *is* the first byte of the file, so in both cases
the address to start at is file offset 0. All values are decimal.

`--load-addr=` is **required, validated, and reported**, and embedded only by
the `--stack-top=` stub below (the x86_64 and x86 multiboot headers and their
entry addresses): x86_64 images are fully RIP-relative and run at any
**8-aligned** address, so an x86_64 `--load-addr` that is not a multiple of 8
is refused — every static is 8-aligned relative to the image start (§10), and
a loader that places a stub-less image itself must place it 8-aligned too;
arm64 images are position-independent modulo 4 KiB, so a non-4096-aligned
`--load-addr` is refused on arm64. Requires `--target=none` (a hosted OS would
put its syscalls in the blob), an explicit `--arch=x86_64|arm64|arm32|x86`
(`arm32` and `x86` flat images are position-independent and require `< 2^32`;
`arm32` supports `--image-header` ARM Linux zImage + VFPv3 `--stack-top=`, and
`x86` supports 32-bit Multiboot1 + SSE2 `--stack-top=`; `riscv32`/`xtensa`
already own their raw paths via `--freestanding`). `-g` is refused.
**`--reset-vector` is the one exception to "required":** it *refuses*
`--load-addr=` outright and reports `load=0` — see its own section below.

#### Self-booting images (`--stack-top=`)

```
krc prog.kr --arch=x86_64 --target=none --emit=image \
    --load-addr=0x400000 --stack-top=0x90000 -o prog.img
qemu-system-x86_64 -kernel prog.img          # and nothing else
```

Without `--stack-top=` the image has no startup code at all: SP is whatever
reset left behind, so the entry function faults in its own prologue and
something else has to set up the stack and branch to `load + entry`.

`--stack-top=` opts into an emitted entry stub, and the image becomes
self-sufficient:

* **arm64** — first enables FP/SIMD (below), then `movz`/`movk` the stack top
  into `x0`, `mov sp, x0`, `bl` the entry function, then `b .` — which sits at
  `entry + 96`. Boot it by parking the reset PC on `load + entry`.
* **x86_64** — a multiboot header followed by a 32-bit trampoline that builds
  an identity map of the first 1 GiB, enables PAE + long mode and SSE (below),
  loads a 64-bit GDT, sets RSP and calls the entry function, then `hlt; jmp .`.
  The header carries the load and entry addresses, so
  `qemu-system-x86_64 -kernel` is the whole command line.
* **arm32** — masks interrupts, enables VFPv3 (CPACR and FPEXC), loads the stack
  top into `sp`, calls the entry function, then `b .`.
* **x86** — a multiboot header, then a 32-bit stub that enables SSE, loads `%esp`
  and calls the entry function, then parks.

**Floating point in a bare image.** Both stubs enable the FP/SIMD unit before
the entry function runs, so `f32`/`f64` code — and any function the compiler
gives a `d8`–`d15` save — works from the first instruction:

* **x86_64** sets `CR4.OSFXSR` and `CR4.OSXMMEXCPT` and, in the same `CR0`
  write that enables paging, sets `CR0.MP` and clears `CR0.EM` and `CR0.TS`.
  **Nothing else**: `CR0.NE`, the x87 control word (no `fninit`), `MXCSR` (no
  `ldmxcsr`) and `XCR0` / AVX are left as reset or the loader left them. KR
  emits no x87 and no VEX instructions, and its SSE code assumes `MXCSR`'s
  reset value (round to nearest, every exception masked).
* **arm64** reads `CurrentEL`:
  * **EL1** — sets `CPACR_EL1.FPEN` to `0b11`.
  * **EL2** — reads `HCR_EL2.E2H` (its reset value is architecturally UNKNOWN,
    and VHE cores exist), and then sets `CPTR_EL2.FPEN` to `0b11` when E2H = 1
    (`CPTR_EL2` has the `CPACR_EL1` layout then) or clears `CPTR_EL2.TFP` when
    E2H = 0. `HCR_EL2` is never written, `CPACR_EL1` is not set at EL2, and the
    entry function runs at EL2.
  * **EL3** — unsupported, and refused loudly rather than run in an
    unconfigured state: the stub parks on its own `wfe` loop at
    `entry + 0x38` with `x9` = `0xc` (`CurrentEL`) and never calls the entry
    function.

  Every write is a read-modify-write, so reserved and unknown fields keep the
  values found. The stub uses `x9` only, so `x0` is untouched until the stack
  setup. **Validated under QEMU** (`virt`, Cortex-A57 and `max`; EL1, EL2 with
  E2H = 0 and 1, EL3 — boot gate leg L11); real hardware is reasoned from the
  architecture, not run.

`--emit=uefi` needs neither: UEFI firmware enters with FP/SSE (x86_64) and
FP/SIMD (AArch64) already enabled. An image built **without** `--stack-top=`
has no stub, so enabling FP is whoever-loads-it's job.

The stub's trailing halt is the entry function's **return** site: when the
entry function returns, the machine parks there rather than running off the
end of the image.

The value is refused if it is zero, and validated per arch. **The x86_64 row
is this section's stub only** — `--reset-vector` reads the same flag and
applies a different, wider set of rules to it, listed in its own section
below:

| | accepted `--stack-top=` | accepted `--load-addr=` |
|---|---|---|
| **arm64** | 16-byte aligned, below 2^32 | 4096-aligned (unchanged by this flag) |
| **x86_64** | **16-byte aligned**, **at most `0x40000000`**, and **at most `0x1000` or at least `0x4010`** | **`0x4000` … below `0x40000000`**, a multiple of 8 |
| **arm32** | 8-byte aligned, below 2^32 | 4-byte aligned, below 2^32 (with or without this flag) |
| **x86** | 16-byte aligned, below 2^32 | below 2^32 (with or without this flag) |

All four arches additionally refuse a stack top that starts **inside the image**
(again, this section's stubs only — `--reset-vector` refuses `--load-addr=`,
so there is no load address for this rule to be computed from and it is not
applied there):
the stack grows down, so the first push writes the eight bytes below it, and
those must not be the program's own. The refused band is everything strictly
above `--load-addr` and below `load + filesz + 8` — so a stack top *at* or
below the load address is fine (its first push lands under the image), and
`load + filesz + 8` is the lowest accepted value above it. How far the stack
grows afterwards is not knowable at compile time and is not checked: a stack
placed just above the image will still collide eventually.

The x86_64 numbers all come from the trampoline it emits. Its identity map is
a single 512-entry page directory of 2 MiB pages, so it maps exactly the first
1 GiB — hence the `0x40000000` ceiling on the stack, on the load address, and
on the image's *end* (a load address that fits but whose image runs past 1 GiB
is refused too). The page tables themselves are built at physical
`0x1000–0x4000` and that range is zeroed, so neither the stack nor the image
may live there. The stack bound is stated on the **first push**, not on the
pointer: the trampoline's `call` writes the eight bytes below the stack top, so
`0x1000` is accepted (its push lands at `0xFF8`, under the tables) and `0x4000`
is refused (its push at `0x3FF8` would overwrite the last page-directory entry,
which maps the top 2 MiB of the mapped GiB). `0x4008` is the lowest value whose
push clears the tables, and `0x4010` the lowest accepted one, because an
x86_64 stack top must also be **16-byte aligned** (#352, refused otherwise,
after the range checks so an out-of-range value keeps its own message): the
stub sets `rsp` to it and then `call`s the entry function, and the ABI wants
`rsp` a multiple of 16 at a call. Before this rule x86_64 accepted any
alignment and the entry function started misaligned. Passing `--stack-top=` is what makes the two
`--load-addr` bounds apply: without it no trampoline is emitted and the image is
a blob for a loader of your own, which is subject to none of this.

**Declare the entry function with no parameters.** No stub on any of the three
paths sets up arguments, and none is refused for taking them: `fn main(uint64
argc, uint64 argv) -> uint64` compiles clean into an image and reads whatever
the stub happened to leave in the argument registers. What it reads is *stable
and plausible-looking*, which is worse than garbage — measured under QEMU by
booting an entry that spins iff its first parameter equals a candidate, and for
the reset-vector row by booting one that **prints** its parameters:

* **arm64** — the first parameter is the **stack top**. The stub materialises
  it in `x0` (`movz`/`movk`), copies it to `sp`, and never clobbers `x0`
  before the `bl`, so `argc` is exactly the `--stack-top=` value.
* **x86_64** — the first parameter is **`0x4000`**, the address one past the
  identity-map page tables: the trampoline leaves `%edi` there after filling
  the page directory and does not touch it again before `call *%rax`.
* **x86_64 under `--reset-vector`** — the first parameter is **`0x7000`**, one
  past *that* stage's six pages of tables, for the same reason and with a
  different number. Measured under `qemu-system-x86_64 -bios`, two payloads of
  different sizes, both printing `28672`.

Second and later parameters are true garbage — under `--reset-vector` `%rsi`
came back as the end of the stage's copy source (`0xFFFF05A8` and `0xFFFF06B0`
for those same two payloads), i.e. a value that moves with the program. `@builtin_override fn _start` is
likewise a no-op here: the stub calls the entry function directly, not through
any trampoline an override could replace.

**Nothing zeroes a BSS tail, by design.** The image is never truncated, so
its statics are carried as real zero bytes and there is nothing left for a
zeroing loop to do. Do not assume RAM outside the image is zero — QEMU
zero-fills it, real silicon does not.

#### arm64 boot header (`--image-header`)

```
krc prog.kr --arch=arm64 --target=none --emit=image \
    --load-addr=0x40400000 --stack-top=0x40800000 --image-header -o prog.img
```

`--image-header` prefixes the artifact with the 64-byte arm64 Linux `Image`
header (magic `0x644d5241`), so that a real arm64 boot chain (U-Boot, UEFI
stub, and similar) can recognize and load it, the same way `--stack-top=`
above adds x86_64's multiboot header. That last part is a **design claim
about the format, not a tested one** — read *What this is verified against*
at the end of this section before relying on it. `file(1)` reports the
result as
*"Linux kernel ARM64 boot executable Image, little-endian, 4K pages"*.

The header's first word is a branch to the entry stub, so **the artifact
boots from its first byte**: a loader jumps to the load address and needs to
know nothing else about the layout. `image_size` carries the whole file size,
header included; `text_offset` is 0 and `flags` is `0xA` (little-endian,
4 KB pages, load anywhere).

The header is emitted *before* code generation, so every page-relative
reference is laid out around it. That is why the artifact grows by exactly 64
bytes and not by 64 plus padding, and why a header cannot be bolted onto an
already-emitted image after the fact — the `adrp` page arithmetic would be
64 bytes stale and the image would boot to silence.

Without the flag no byte of the output changes.

`--image-header` requires all three of:

* `--emit=image` — a flat image is the only thing to prefix.
* `--arch=arm64` (or `--arch=arm32`, which gets the ARM Linux zImage header, magic
  `0x016f2818`, instead) — the header is arm64's Linux `Image` format; x86_64
  `--emit=image` already has its own front-of-file forms — the multiboot
  header `--stack-top=` adds, and the stage `--reset-vector` adds — so
  `--image-header` there has nothing to attach to.
* `--stack-top=` — a header on a stub-less image validates under `file(1)`
  and is accepted by a loader, but the image has no entry stub to jump to
  and faults instantly. Requiring `--stack-top=` keeps that combination —
  a header making a false claim about the bytes behind it — unrepresentable.

##### What this is verified against — and what it is not

Two oracles exercise the header and no others: `file(1)`, and a real
`qemu-system-aarch64 -M virt -cpu cortex-a57 -kernel <image>` boot in
`tests/target_none/boot_gate.sh` (leg L6), where QEMU is the thing that
parses the 64 bytes and decides both where to place the image and where to
start it. Everything below is a limit of *that evidence*.

* **No real boot chain has run any of this.** No U-Boot `booti`, no EFI stub,
  no Android `boot.img` tooling was available. Nor has anything run on
  hardware: QEMU 8.2.2 on one developer machine is the whole of the boot
  evidence.
* **The header's own boot legs now DO run in CI** — this bullet said they did
  not, and that stopped being true when sub-project C merged. Re-checked at
  E Task 4: `origin/main` is `07e0422`, that tree's `boot_gate.sh` contains
  `L6_kernel_boots`, and GitHub Actions run **30989294535** on that sha
  concluded *success* with both suite jobs (Linux x86_64 and Linux ARM64)
  green. The gate is a counted test inside `tests/run_tests.sh` and the suite
  exits non-zero on any FAIL, so a green suite job on that sha is L5 and L6
  passing on the runners. (The run's log body was no longer retrievable, so
  the per-leg lines are not quoted here — the job conclusions are.)
* **The load-base result is QEMU's behaviour, not the specification's.** L6
  shows the image landing at an address nothing on the command line named,
  and moving when `text_offset` moves. That is QEMU's `load_aarch64_image`
  reading our header — it proves the header *is read*. It does **not** prove
  the header is conformant to the Linux `Image` specification, and nothing
  in this tree does.
* **QEMU does not reject a bad magic.** A corrupted magic still boots and
  still prints, because this compiler's arm64 output is position-independent:
  QEMU silently abandons the header and falls back to its own default offset.
  So no boot *failure* ever witnesses the magic. Its oracles are `file(1)`
  and that shift in load base.
* **Several fields are checked by nothing.** `code1`, `res2`–`res5` are
  written as zero and read by nothing observable. The emitted **`flags` value
  is uncovered too.** `file(1)` reads only bit 0 (endianness) and bits 1–2
  (page size); nothing reads **bit 3**, the physical-placement bit, and
  measuring it in isolation confirms that twice over — `0xA` vs `0x2` and
  `0x8` vs `0x0` each differ in bit 3 alone and each give an identical
  `file(1)` line *and* an identical parked PC. The compiler-side rows in
  `tests/run_tests.sh` assert what was *written*; they cannot assert that
  anything reads it.
* **Whether `text_offset` is legacy is not settled here.** We write
  `text_offset = 0` and declare 2 MiB-relative placement through `flags`
  bit 3, the form current kernel documentation describes. QEMU honours
  `text_offset` *verbatim* (measured: `0x300000` → base `0x40300000`, with a
  +2 MiB bump only below 4 KiB), so it does not treat the field as legacy —
  but whether a modern loader prefers the flags bit, the field, or neither is
  **unverified**, because exactly one loader has ever been tried.
* **The entry stub discards `x0`.** The arm64 boot protocol requires the
  loader to pass the device tree blob's physical address in `x0`. The stub
  `--stack-top=` emits materialises the stack top *in `x0`* before moving it
  to `sp`, so a real loader's FDT pointer is overwritten before any KernRift
  code runs and cannot be recovered. Measured, not inferred: with the stub's
  first three instructions skipped, a plain `qemu -M virt -kernel` boot parks
  with `x0 = 0x44000000`, whose first guest word is `0xd00dfeed` — the FDT
  magic; the same image unpatched parks with `x0 = 0`. Nothing in a KernRift
  image can read a device tree today.
* **`--load-addr=` does not survive a header-parsing loader.** Under
  `-kernel` QEMU chose `0x40200000` regardless of what `--load-addr=` said.
  The value is still required, still validated, and the stack-vs-image
  refusal above is **still computed from it** — so with `--image-header` you
  can be refused for an overlap the real load makes irrelevant, or accepted
  into one it creates. Set it to where you actually expect the image to land
  and treat that refusal as advisory.

#### The reset-vector form (`--reset-vector`)

```
krc prog.kr --target=none --arch=x86_64 --emit=image --reset-vector \
    --stack-top=0x90000 -o bios.bin
qemu-system-x86_64 -bios bios.bin          # and nothing else
```

**Status: the stage is emitted and the artifact boots.** This is no longer
the flag surface only: `--reset-vector` now emits a self-contained
16-bit → 32-bit → 64-bit stage at file offset 0, places the compiler's own
payload after it, zero-fills to exactly 65536 bytes and plants the 3-byte
reset `jmp` at `0xFFF0`. The artifact has been booted with
`qemu-system-x86_64 -bios` on one machine and printed `RPL` followed by its
payload's own computed output. The stage enables SSE exactly as the
`--stack-top=` stub does (`CR4.OSFXSR`/`OSXMMEXCPT`, `CR0.MP`, `CR0.EM` and
`CR0.TS` clear — see *Floating point in a bare image* above). It does
**not claim** real hardware, real firmware, or any BIOS other than QEMU's
`-bios` mapping behaviour.

The build prints a second report line:

```
image: arch=x86_64 entry=0 filesz=65536 memsz=65536 load=0
reset-vector: payoff=320 paylen=1016 kentoff=676 stack=589824
```

`entry=0` is the stage's own first byte — the CPU resets to `CS=f000:IP=fff0`
and the `jmp` there transfers to `CS:0`, so file offset 0 is where execution
begins. `load=0` because `--load-addr=` is refused for this form (below).
The `reset-vector:` line is the layout contract: `payoff` is the payload's
file offset (and therefore the stage's length), `paylen` the number of bytes
copied to physical `0x100000`, `kentoff` the entry function's offset *within*
the payload — so the guest is entered at `0x100000 + kentoff` — and `stack`
the value loaded into `rsp`.

`--reset-vector` is x86_64-only and is **unrelated to `--stack-top=`'s
entry stub above**: it does not reuse, extend, or modify the multiboot
header + long-mode trampoline `--stack-top=` alone opts into, and building
with both present never emits that trampoline. The two stages share no code
and are deliberately different: this one's GDT selector `0x08` is *32-bit*
code (a 16-bit stage has to enter protected mode before it can enter long
mode), and it identity-maps the full 4 GiB rather than 1 GiB, because the
stage itself runs at `0xFFFF0000`. What the two flags share is only the
underlying value — `--reset-vector` reads the `--stack-top=` number for its
own `rsp` — not the stub that number otherwise gates.

Three characters are written to COM1 as the stage advances: `R` once 16-bit
real mode is running at the reset vector, `P` once 32-bit protected mode is
entered, `L` once long mode is. They are not debug leftovers — without them a
fault anywhere in the sequence is an indistinguishable silent reboot.

This form is for `qemu-system-x86_64 -bios`: QEMU maps the file so its last
byte sits at the top of the 32-bit address space and the CPU resets into it
directly, with no loader, no multiboot header, and no `-kernel` convenience
in between. Because of that, the geometry differs from every other
`--emit=image` form in three ways this flag surface already enforces:

* **`--load-addr=` is refused, not merely unnecessary.** A `-bios` reset
  vector has no loader to hand an address to, and measurement backs this up:
  a plain `--emit=image` x86_64 payload is byte-identical whether
  `--load-addr=` says `0x100000` or `0x20000000`. There is nothing for the
  flag to choose here, so it is refused rather than silently ignored.
* **`--stack-top=` is required, with no default — same rule as
  `--stack-top=` itself states, extended to a form that cannot fall back to
  "no stub, whatever SP reset left behind."** The stage sets `esp` and `rsp` from this value; an unset stack means "no value,"
  never "guess one."
* **`--stack-top=` has its own x86_64 range rule, wider than `--stack-top='s
  existing one.** The existing self-boot trampoline (above) keeps its
  identity-map page tables at physical `0x1000`–`0x4000`. The reset-vector
  form's own page tables need more room — `0x1000`–`0x7000`, six pages:
  PML4, PDPT and four page directories — so a
  stack top whose first push (the stack grows down, so the first push writes
  the eight bytes *below* the stack top — same convention as the existing
  rule) would land in that wider band is refused: at most `0x1000`, or at
  least `0x7008` — `0x7010` in practice, because of the next rule. This bound
  is checked today, from the flag value alone.
* **`--stack-top=` must be 16-byte aligned (#352)** — the one rule this form
  shares with the self-boot stub: the stage sets `rsp` to it and `call`s the
  entry function. It is checked last, so a value the band, ceiling or payload
  rules refuse keeps their message.
* **`--stack-top=` also has its own, wider ceiling: `0x100000000` (4 GiB),
  not the existing trampoline's `0x40000000` (1 GiB).** The existing
  self-boot trampoline's identity map is a single GiB; the reset-vector
  stage's own map is `PDPT[0..3]`, 2048 x 2 MiB, the full 4 GiB, so a stack
  top at or above that ceiling is refused too — checked from the flag value
  alone, before the stage that ceiling is about is even emitted.

**That 4 GiB ceiling is the *map* bound, and it is not the only bound. The
other one cannot be checked, and exceeding it is a silent reboot loop.**
The page tables say an address is *mapped*; they do not say there is RAM
behind it. The stack has to land in **memory the machine actually has**, and
the compiler has no way to know how much that is — so this is documented
rather than refused. Measured on `qemu-system-x86_64`, same image, same
sentinel payload, varying only `--stack-top` and `-m`:

| `--stack-top` | default RAM (128 MiB) | `-m 4096` |
|---|---|---|
| `0x90000` | `RPL2000000016` | `RPL2000000016` |
| `0x10000000` (256 MiB) | **`RPLRPLRPL…`** | `RPL2000000016` |
| `0x80000000` (2 GiB) | **`RPLRPLRPL…`** | `RPL2000000016` |
| `0xF0000000` | **`RPLRPLRPL…`** | **`RPLRPLRPL…`** (PCI hole) |
| `0x100000` | `RPL`, then dies | `RPL`, then dies (legacy hole) |
| `0xFFFFFFF8` | `RPL`, then hangs | `RPL`, then hangs (inside the image) |

Two things to read off it. First, **the command this section prints —
`qemu-system-x86_64 -bios bios.bin`, and nothing else — is the 128 MiB
column**, so a stack top above about 128 MiB reboots under exactly the
invocation documented here, with no diagnostic from anything. Second, the
symptom is **`RPL` repeating**, not `RP` repeating: `L` *does* print, because
long mode is reached and the map is fine; the fault is the payload's first
push landing on an address with nothing behind it, which triple-faults and
resets the CPU back into the stage. `RPRPRP…` (no `L`) means something else
entirely — a bad map or a bad GDT.

**"Mapped" is not "backed by RAM", and the holes are not all at the top.**
The last three rows are the same hazard in three places: `0xF0000000` is the
PCI hole below 4 GiB, `0xFFFFFFF8` is inside the region `-bios` maps the image
itself into, and `0x100000` is the *low* one — the stack grows down out of
`0x100000` straight into `0xA0000`–`0xFFFFF`, the legacy VGA/option-ROM
window, which is not writable RAM on a PC. `0x100000` is worth calling out
because the payload-overlap refusal below **accepts** it: the first push lands
below the payload, which is all that rule claims, and the address is still
unusable for an unrelated reason. None of the three is refused, for the same
reason the RAM bound is not: which physical addresses are backed by writable
memory is a property of the machine, not of the program. Keep `--stack-top`
inside installed RAM, below `0xA0000`, clear of `0x1000`–`0x7000`, and clear
of the payload at `0x100000`; `0x90000` satisfies all four, which is why it is
the example.

**Refused at flag-parse time, each with its own message:**

| condition | why |
|---|---|
| `--arch` other than `x86_64` | arm64 resets directly into AArch64 state; riscv32/xtensa already have raw paths via `--freestanding` |
| `--target` other than `none` | same rule every `--emit=image` build follows — no hosted OS in a flat image |
| `--emit` other than `image` | the flag selects a form of the flat image and needs one to select |
| `--stack-top=` absent | no default stack, ever |
| `--load-addr=` given | measured meaningless for this form (above) |
| `--stack-top=`'s first push lands in `0x1000`–`0x7000` | this form's own, wider page-table band |
| `--stack-top=` at or above `0x100000000` | this form's own, wider (4 GiB) identity-map ceiling |

**Refused at the end of the build, not at flag-parse time —** two rules, both
needing `paylen`, which does not exist until code generation has run:

* **A payload that will not fit.** The file is exactly 65536 bytes, of which
  the stage takes `payoff` and the reset vector's own window takes the last
  16, so the payload has `65536 - payoff - 16` bytes. The message names
  **both** the payload's actual size and the space available. It never
  truncates: a truncated image boots, prints `RPL`, and then runs half a
  program.
* **`--stack-top=`'s first push landing inside the payload.** The payload is
  copied to physical `0x100000`, so it occupies
  `0x100000 .. 0x100000 + paylen`, and a stack top inside that band means the
  stage's own `call` writes its return address over the program it is about to
  enter. Measured before this was checked: `--stack-top=0x100008` exited 0,
  wrote a valid-looking 65536-byte image, printed `RPL`, and then **wedged
  silently** — no message and no exit code, because `0x100008` is inside the
  4 GiB map, inside installed RAM and clear of the page tables, so no other
  rule saw it.

Both of these, and the `0x1000`–`0x7000` rule in the table above, use the same
convention as `--stack-top=`'s own existing check: they compare the band the
**first push** writes, `[stack_top-8, stack_top)`. How far down the stack
travels afterwards is not knowable at compile time and is not refused — a
stack top eight bytes past the payload's end is accepted and will still
collide once the program's own frames walk down into it (measured:
`--stack-top=0x100400` against a 1016-byte payload boots to `RPL` and dies).

**What a green result claims, and what it does not.** *A reset-vector image
built by `krc` alone reaches 16-bit real mode, 32-bit protected mode and
64-bit long mode, and runs its payload, under QEMU on one machine.* It does
**not claim** real hardware, real firmware, or any BIOS other than QEMU's
`-bios` mapping behaviour — which the whole geometry above depends on. That
bound was written while there was nothing to boot, and it still holds now
that there is.

##### What this is verified against — and what it is not

One oracle exercises this form and no others: a real
`qemu-system-x86_64 -bios <image>` boot in `tests/target_none/boot_gate.sh`
(leg L9) — nine checks, eight boots, every one of them with an observed
negative control. Everything below is a limit of *that evidence*, and each
number names the command that produced it.

* **One emulator, one version, one machine.** QEMU 8.2.2
  (`1:8.2.2+ds-0ubuntu1.17`) on one developer machine is the whole of the
  boot evidence for this flag. Nothing here has run on silicon, and nothing
  here has been loaded by firmware that anyone else wrote.
* **This is the leg where "QEMU only" matters most, not least.** `-bios`
  maps the file so its last byte lands at the top of the 32-bit address
  space — exactly the window a real chipset write-protects, shadow-copies
  into RAM, and hands to a descriptor-driven SPI controller. Getting these
  bytes onto a board is not "the same thing with a different loader": it is
  flashing SPI, which is a separate problem this sub-project does not touch.
  So no real hardware has run this, and no plan for it is implied.
* **The geometry itself is QEMU's behaviour, not a specification.** That the
  file is mapped ending at `0xFFFFFFFF`, that the reset vector therefore sits
  at `filesz - 16`, and that `CS=f000:IP=fff0` reaches it — those are things
  this QEMU does. The stage is *designed around them*. They are not read out
  of a chipset datasheet anywhere in this tree.
* **The 64 KiB size is fixed, and the rule behind it is an inference.**
  Measured on this QEMU, same image padded at the front so the reset vector
  stays last: 32768 B, 65535 B, 66000 B and 98304 B are all **refused**
  (`qemu: could not load PC BIOS`), while 65536 B, 131072 B, 196608 B and
  262144 B all **boot**. Those eight points are the measurement. *"`-bios`
  requires a multiple of 64 KiB"* is the **inference** that fits them — it is
  not quoted from QEMU's source or documentation, and it is not what the
  compiler enforces. The compiler emits exactly 65536, always.
* **`--stack-top`'s real bound is installed guest RAM, and it is unchecked
  and undiagnosable.** The 4 GiB refusal above is the *map* bound. The RAM
  bound is measured in the table earlier in this section, the compiler cannot
  know it, and exceeding it is a **silent reboot loop with no diagnostic from
  anything** — no message, no exit code, just `RPL` repeating. The two
  failure modes are told apart by one letter: a bad map or a bad GDT never
  prints `L`; RAM exhaustion prints `L` and then dies on the payload's first
  push. The same is true of every other *mapped but not backed by writable
  RAM* address — the PCI hole, the legacy `0xA0000`–`0xFFFFF` window, and the
  region `-bios` maps the image into. All are measured in the table earlier in
  this section and none is refused, because the physical memory map belongs to
  the machine and not to the program.
* **The payload-overlap and page-table refusals bound the FIRST push only.**
  Both compare `[stack_top-8, stack_top)`. A stack top clear of both bands
  still collides with the payload once the program's own frames walk down far
  enough, and nothing refuses or diagnoses that — measured,
  `--stack-top=0x100400` against a 1016-byte payload. What the refusals rule
  out is the configuration that is corrupt before a single instruction of the
  program runs, which is the same bound `--stack-top=`'s own
  stack-inside-the-image check has always carried.
* **L9 has run in CI — on x86_64 only.** Until `4390d48` this bullet read "L9
  has never run in CI", which was true while the branch was unpushed. Run
  **31024409854** on `4390d48` concluded *success* with `boot gate: 59 pass,
  0 FAIL, 0 SKIP` on the **Linux x86_64** job, whose test step is **not**
  `continue-on-error` — so all nine L9 legs, including the eight TCG boots,
  are now re-run on every push by a machine that is not the developer's.
  `L9_reset_vector_boots` logged `RPL2000000016` there.
  **What that still does not cover:** every L9 result is QEMU/TCG on a
  GitHub-hosted x86_64 runner. There is no second emulator, no arm64 host for
  this leg (it is x86_64-only by construction), and **no hardware** — see the
  first bullet of this block, which the CI result does not weaken.
* **What is deliberately absent.** No `include_bytes`, no assembly symbol
  references, no settable BIOS size, no arm64 form (arm64 resets straight into
  AArch64 state and needs none of this), no riscv32/xtensa form, and no change
  of any kind to the multiboot path `--stack-top=` alone emits.

#### UEFI applications (`--emit=uefi`)

```
krc app.kr --arch=x86_64 --target=none --emit=uefi -o BOOTX64.EFI
```

A UEFI application is a PE32+ image that the firmware loads, places at an
address of its own choosing, and enters directly. *Places*, not *relocates*:
there is no `.reloc` section and no fixup is ever applied to the image — see
`ImageBase` below.
Unlike `--emit=image` it needs no loader of yours and no
entry stub: firmware enters in long mode with paging on, FP/SSE enabled and a
stack already set up, so there is nothing for a trampoline to do. Consequently
`--load-addr=`, `--stack-top=` and `--image-header` are all **refused** with
this mode — they describe a flat image somebody else has to place, and
firmware places this one itself. The build prints a report line:

```
uefi: arch=x86_64 entry=4096 filesz=8192 memsz=8192 hdr=4096
```

`entry` and `hdr` are **file offsets**, decimal, like the `--emit=image`
report's. `hdr` is the size of the header region at the front of the file;
`entry` is the entry function — a live `_start` if the program has one and
`main` otherwise, the same bare-metal rule `--emit=image` uses. Because the
geometry below makes file offset equal RVA, `entry` is also the header's
`AddressOfEntryPoint`, and `filesz` is its `SizeOfImage`.

`filesz` includes **file-alignment padding**: `FileAlignment` is 0x1000, and
a PE section's `SizeOfRawData` is spec-required to be a multiple of it.
Padding to that boundary is a choice, not something firmware forces: an
unaligned `SizeOfRawData`, with the file ending exactly there and nothing
past EOF, is out-of-spec but was **measured to run under both OVMF and
AAVMF**. Padding is kept anyway, for PE-spec conformance and because it lets
`FileAlignment` and `SectionAlignment` share one value instead of two. So a
56-byte program still produces an 8192-byte application. The padding is zero
and is not BSS: the payload carries its zero statics as real bytes, because
firmware zero-fills nothing.

**Required flags, and why each is refused rather than defaulted:**

* `--target=none` — a new emit mode does *not* get a bare-metal target for
  free. Without this flag the resolved OS is the default, `linux`, and the
  application would carry Linux syscalls that firmware does not provide.
* `--arch=x86_64` or `--arch=arm64`, **explicitly** — a PE names the CPU in
  its `Machine` field, so a silently defaulted arch produces an application
  declaring a processor you did not ask for. riscv32 and xtensa are refused
  outright: neither has a `Machine` value here, and both already own a raw
  boot path through `--freestanding`.
* `-g` is refused, as it is for `--emit=image`: the DWARF footer is laid out
  from an ELF geometry this container does not have.

`--target=android` is refused by the `--target=none` rule above, in either
order: `--target=` names an OS, and an `--emit=` keeps the container it
names.

**The header region is 4096 bytes and that is a correctness constraint, not
a formatting choice.** arm64 `adrp` page arithmetic is baked during code
generation from the *file* offset of each datum, while a PE loader places the
payload at `SectionRVA + (file offset − PointerToRawData)`. The two agree on
page boundaries only when that difference is a multiple of 4096. This
compiler takes the strongest form: `PointerToRawData == SectionRVA == 0x1000`,
so file offset equals RVA for every byte in the artifact. A conventional
0x200 file alignment with the section at RVA 0x1000 gives a difference of
0xE00 instead — and the resulting image loads, is accepted by `file(1)`, and
faults with no diagnostic. x86_64 output is RIP-relative and immune to this,
and is held to the same geometry anyway.

**The header, and the fields that are load-bearing.** One section, `.text`,
carrying code and statics together, with characteristics `0xE0000020` —
`CODE|EXECUTE|READ|`**`WRITE`**. The write bit is arm64's: measured under
AAVMF, a read-only code section loads and starts, then takes a *Synchronous
Exception* on the first store to a static. x86_64 does not enforce it.

* `Subsystem` is **10**, `EFI_APPLICATION`. Subsystems 0, 3, 11, 12 and 13 are
  all refused by the boot manager — including 11 and 12, which are perfectly
  valid EFI subsystems. It is also the field `file(1)` keys its
  *"(EFI application)"* phrase on.
* `ImageBase` is 0 and `IMAGE_FILE_RELOCS_STRIPPED` is **never** set, so
  firmware places the image where it likes. There is no `.reloc` section and
  none is needed: the payload is position-independent.
* There is **no import directory**. That is the whole difference between this
  and `--emit=pe`, whose entry instruction calls through a `kernel32` import
  slot only the Windows loader fills.
* `SizeOfOptionalHeader` is 240 with 16 data directories. What firmware
  actually validates is the *consistency* `SizeOfOptionalHeader − 112 ==
  NumberOfRvaAndSizes × 8`, not the count.

**Status: this has booted.** Sub-project D Task 2 emits the header, and the
resulting applications were run under **QEMU's OVMF 2024.02 firmware on q35
and AAVMF 2024.02 on `virt`** — emulated, not real hardware or vendor
firmware, and with no Secure Boot — where each printed its sentinel and
returned control to the boot manager. An application that returns hands
control back and the
firmware then runs its setup UI; that is a normal return, not a failure.

**`make test` re-runs those boots.** Task 3 put them in
`tests/target_none/boot_gate.sh` as legs **L7** (x86_64/OVMF, ten checks) and
**L8** (arm64/AAVMF, four), so the evidence is a counted test rather than prose
in a report. Both legs boot the pristine application off a FAT ESP as
`EFI/BOOT/BOOTX64.EFI` / `BOOTAA64.EFI` and then boot deliberately corrupted
copies of it.

**L7** carries the header-rejection set: `Subsystem 3`, `Magic 0x10b`, a wrong
`Machine`, an inconsistent `NumberOfRvaAndSizes` and an undersized `SizeOfImage`
are all **refused**; an undersized `VirtualSize` and a zero `SizeOfRawData`
**load and then fault**; and an `AddressOfEntryPoint` moved to the section start
**loads, runs and says nothing**. **L8** carries three of those — `Subsystem 3`
and `VirtualSize`, plus the case that exists only on arm64: a read-only code
section, which prints both markers and *then* aborts on its first store (x86_64
runs the same artifact unharmed, which is L7's tenth check).

The firmware images (Debian/Ubuntu `ovmf` and `qemu-efi-aarch64`, or the
equivalent paths on other distributions) are a hard dependency of those two
legs. Absence is a **counted failure** naming every path tried — never a silent
pass — though the checks downstream of it in the same leg are then reported as
SKIP rather than run: a missing OVMF gives 1 FAIL and 9 SKIP on L7, a missing
AAVMF 1 FAIL and 3 SKIP on L8.

##### Limits, as measured

Everything in this section was measured on **one machine**, with **edk2
2024.02** (Ubuntu `ovmf` / `qemu-efi-aarch64` 2024.02-2ubuntu0.8) under **QEMU
8.2.2**, Secure Boot off unless stated. No real hardware and no vendor firmware
has run any of it. Where a field is described as not being checked, that is a
statement about *this* build: **"not guaranteed to be caught" is what was
observed, and it never means "safe to get wrong."**

**Secure Boot rejects this output. That is a property of the artifact, not a
gap in the tooling.** The applications are unsigned and nothing here signs
them. Measured with the *identical* file — one variable changed, the firmware
pair:

| what booted | firmware | result |
|---|---|---|
| the x86_64 sentinel | `OVMF_CODE_4M.fd` + `OVMF_VARS_4M.fd` | **ran** — both sentinel markers on COM1 |
| the same bytes | `OVMF_CODE_4M.ms.fd` + `OVMF_VARS_4M.ms.fd` (Microsoft keys) | `BdsDxe: failed to load Boot0001 …: **Access Denied**` — nothing of ours ran |
| Microsoft-signed `shimx64.efi.dualsigned` | that same MS-key firmware | `loading` → **`starting`** — so the firmware does boot an image it trusts |
| the arm64 sentinel | `AAVMF_CODE.no-secboot.fd` | **ran** — both markers on the PL011 |
| the same bytes | `AAVMF_CODE.ms.fd` + `AAVMF_VARS.ms.fd` | `failed to load Boot0001 …: **Access Denied**` |

The third row is the control that makes the second mean something: without it,
`Access Denied` could have been the ESP rather than the signature. Note also
that `Access Denied` is a *different* status from the `Not Found` an empty or
misnamed ESP produces, so this rejection is a positive observation and not an
absence. Signing is out of scope for this mode; a signed application would need
a key, an `sbsign`-equivalent, and a `.reloc`-free image the signer accepts —
none of which exist here.

**Boot services.** These applications take the firmware's entry, drive a
UART directly and return; none of them calls a boot service. Two things this
paragraph used to name as blockers are gone. The x86_64 entry function now
receives `ImageHandle` in rcx and `SystemTable` in rdx under the Win64 ABI
(`src/main.kr:5575`–`5582`; arm64's AAPCS64 already matches UEFI). And `call_ptr`
no longer drops every argument past the sixth: its argument array is
`uint64[64]` (`src/ir.kr:3847`), and `call_ptr(p, 1, 2, 4, 8, 16, 32, 64)`
into a seven-parameter callee returns **127** in x86_64 hosted and image
builds, on arm64 and on the legacy backend — every argument arrives (measured
on this tree). **Not under `--emit=uefi` x86_64 (#601):** there every
`call_ptr` is lowered as a firmware call (Microsoft x64: `rcx rdx r8 r9`,
32 bytes of shadow space, then the stack), a call to a KernRift function
included, while every KernRift function except the entry reads its parameters
from `rdi rsi rdx rcx r8 r9`. So a `call_ptr` with arguments into KernRift code
— and a firmware callback into a KernRift function, such as
`EFI_EVENT_NOTIFY(Event, Context)` — passes wrong arguments; until #601 is
fixed, hand a UEFI callback its data through a static. KernRift's own std makes
such calls in a UEFI build: `std/fiber.kr` (a fiber body's argument),
`std/sync.kr`'s `once`, the `std/thread.kr` pool and `std/pci_core.kr`'s
enumeration callback. Calling a boot service from KernRift code is still not
shown working here; runtime services are —
`examples/uefi/amd_df_syncflood.kr` calls `GetVariable` and `SetVariable`,
and `tests/gates/df_syncflood_ovmf.sh` boots it under OVMF.

**Nonvolatile registers (#160).** UEFI uses the Microsoft x64 ABI, which makes
`rbx`, `rbp`, `rdi`, `rsi`, `r12`–`r15` and `xmm6`–`xmm15` nonvolatile. In
x86_64 UEFI code — an `--emit=uefi --arch=x86_64` build, or the x86_64 UEFI
slice of `--emit=fatimage` — every non-naked function firmware can enter
preserves all of them: the entry function and every `fn_addr` target (every
callback you can hand the firmware). Such a function pushes `rsi` and `rdi`
with its other saved registers, and saves `xmm6`–`xmm15` with `movaps` in an
area at the top of its frame: all ten when it calls anything or contains an
`asm` block, otherwise the ones it uses. Calls between KernRift functions keep
KernRift's own convention, in which `rsi`, `rdi` and every `xmm` register are
scratch, so no other function pays for this. A `@naked` function saves
nothing. Boot gate L13 checks it under OVMF: an in-image thunk calls the entry
and three `fn_addr` targets as firmware would and compares all eighteen
registers (rows U2, U3).

**Stack alignment, and `--check-stack-align` (off by default).** In a
`--emit=uefi` build, and on Windows, a KernRift function must be entered as a
Microsoft x64 callee: RSP ≡ 8 (mod 16) at its first instruction. Code KernRift
generates always does this. Hand-written assembly that calls or jumps into a
KernRift function — an interrupt stub, a trampoline, a SYSCALL entry — must
too; an `fn_addr` target reached from such code is the common case. Breaking
the rule makes the callee's register save fault (#GP), and a firmware call made
from a misaligned frame can fault inside the firmware. `std/idt.kr`'s stubs
comply. To audit your own entry code, build with `--check-stack-align`: every
function then checks RSP on entry and executes `ud2` (#UD) at the first
function entered misaligned. If that function is reached from an exception
handler, the #UD re-enters the same handler and the machine hangs or resets
without output; audit handler paths with the handler's own entry check (e.g. a
serial print before the call) or under a debugger.

A `jmp` into a KernRift function (a runtime-built stub, a kexec-style handoff)
must leave RSP ≡ 8, as if a `call` had pushed a return address. The fault the
rule prevents need not be in the function entered off the ABI: every frame
below it is off by 8 as well, and the first function down that path that saves
`xmm` registers takes the #GP at its first `movaps`. Precisely, the flag acts on
x86_64 UEFI code — an `--emit=uefi --arch=x86_64` build, or the x86_64 UEFI
slice of `--emit=fatimage`: every non-naked function then starts its body with
`test spl, 0x0F; jz +2; ud2` (`40 F6 C4 0F 74 02 0F 0B`), right after its
`sub rsp` (or, in a function with no frame, right after its last push) and
before anything it saves there, so the #UD is raised inside the first KernRift
function entered off the ABI instead of somewhere below it (#160). Boot gate
L13 boots both outcomes (row U4′): entered at RSP ≡ 0, a function that saves
`xmm` registers faults with #GP at its `movaps`, and with the flag with #UD at
its `ud2`. A fat image's other slices are unchanged and unchecked. On Windows
the flag does nothing yet — the `movaps` saves the rule protects arrive there
with #160's second stage; on any build with no x86_64 UEFI code the flag
changes nothing and the compiler prints one warning saying so (none under
`-w`).

**Also deliberately absent:** `--emit=uefi` for riscv32 or xtensa (neither has
a PE `Machine` value here, and both already own a raw boot path through
`--freestanding`), and any new `--target=` value — a UEFI application is
`--target=none` like every other bare-metal artifact.

#### Fat boot images (`--emit=fatimage`)

```
krc prog.kr --target=none --arch=x86_64,arm64 --emit=fatimage -o fat.img
```

**ONE file with several boot paths**, so the same artefact boots on more than
one machine. The default composition has **three**: x86_64 multiboot, x86_64
UEFI, and arm64 raw `Image`. The same source is compiled once per
architecture, internally, in one `krc` process — this is the only emit mode
that runs codegen more than once and writes a file none of those runs
produced.

**This is not polyglot machine code**, and it does not need to be. Of the
formats involved only arm64's `Image` executes from offset 0, and even there
byte 0 is a branch:

* **arm64 `Image`** — the loader places the file and jumps to its first byte.
  `code0` is a branch, so it can reach anywhere in the file.
* **x86 multiboot** — the loader never looks at byte 0. It *scans* the first
  8 KiB for a magic and honours the `entry_addr` beside it.
* **PE / UEFI** — firmware reads `MZ` at byte 0 and follows `e_lfanew` at
  byte 60.

So a fat image is several *entry indirections* into several complete,
independently compiled slices, each architecture carrying the other's bytes as
dead weight — which is precisely what a fat binary is.

```
offset 0x0000   DOS stub / arm64 Image header -- THE SAME 64 BYTES
                  code0 = 0x91005A4D, code1 = b <arm64 entry>
                  image_size at 16, flags at 24, "ARM\x64" at 56,
                  e_lfanew at 60
offset 0x0040   PE headers, byte-for-byte from --emit=uefi
offset 0x0400   a standalone multiboot header, inside the 8 KiB scan window
offset 0x1000   UEFI .text, untouched (PointerToRawData is 0x1000)
offset ...      the x86_64 multiboot slice   (4096-aligned)
offset ...      the arm64 raw slice          (4096-aligned)
```

**The offset-0 collision, and the constant that dissolves it.** PE demands
`MZ` at byte 0; arm64 *executes* byte 0. The resolution is the 32-bit word
`0x91005A4D`: its low two bytes are `4D 5A` = `MZ`, and as AArch64 it decodes
to `add x13, x18, #0x16` — `sf=1`, family `0b100010` (ADD immediate),
`imm12=0x016`, `Rn=18`, `Rd=13`, and `x13` is scratch because the arm64 boot
protocol hands over only `x0` (the DTB pointer). arm64 executes it and falls
through to the branch at byte 4; a PE loader reads two characters and jumps to
`e_lfanew`. With `--fat-uefi=none` there is no `MZ` to preserve, so the branch
moves to `code0` and byte 0 is a branch and nothing else — the compiler does
not write two characters of PE that no firmware will read.

**Why the UEFI slice is the base file.** `--emit=uefi` already emits
`e_lfanew = 0x40` and one section at `PointerToRawData = 0x1000`, so building
the composite *on top of* that output leaves every PE file offset correct with
no section-table rewriting. Only the DOS stub is overwritten, and `e_lfanew`
is put back byte-for-byte.

**UEFI is one architecture, and that is PE's property rather than a
shortcut.** The COFF header carries exactly one `Machine` value and firmware
checks it, so a single file cannot be a UEFI application for two processors.
`--fat-uefi=` therefore takes **one** architecture, and a list is refused with
that sentence rather than the last name silently winning. The default is
`x86_64`; if x86_64 came from `--slice=` there is nothing to compile into a
PE, so `arm64` is tried, and if both slices were supplied the image simply has
no UEFI path. The report line prints which was chosen, because a boot path
silently not being there is the kind of absence you otherwise discover from
firmware.

The build prints one summary line per boot path, after each internal pass's
own `uefi:` / `image:` line. All values are decimal, like every other
bare-metal report here:

```
fatimage: fat.img bytes=13264
  x86_64 uefi     : pe_at=64 text_at=4096 bytes=8192
  x86_64 multiboot: file=8192 bytes=1064 hdr=1024 entry=4202528 load=4194304  (compiled from the source on the command line)
  arm64 image     : file=12288 bytes=976 entry=13124 load=1073741824  (compiled from the source on the command line)
```

##### `--slice=<arch>:<file>` — adopt a prebuilt image

```
krc kernel.kr --target=none --arch=x86_64,arm64 --emit=fatimage \
    --slice=arm64:build/arm64.img -o fat.img
```

Substitutes an already-built raw image for one architecture instead of
compiling it. This exists because the real consumer has a **different program
per architecture** — ApexRift's kernel is x86-only while its arm64 slice is a
separate source entirely — so pure multi-pass cannot express its actual case.
Compiling one architecture and adopting the other is the normal shape; both
may be adopted, in which case nothing is compiled from the input file at all
and the UEFI path resolves to `none`.

**A `--slice=` file must record its own entry point**, because nothing here
saw the build that produced it:

* **x86_64** — a multiboot header in the first 8 KiB, i.e. built with
  `--emit=image --stack-top=`. The entry *offset* is derived as
  `entry_addr − header_addr + <the header's offset in the slice>`, in which
  the slice's own load address cancels out.
* **arm64** — a 64-byte `Image` header whose `code0` is a branch, i.e. built
  with `--emit=image --image-header --stack-top=`. A headerless arm64 image
  records its entry *nowhere*: the `image:` report line is the only place that
  number ever existed and it is gone by the time a file is named on a command
  line.

The same derivation is used for slices this compiler just built, and the
result is then **cross-checked against what `compile()` reported**. A
disagreement is a hard error: it would mean every `--slice=` build was placing
its entry wrongly too, and only the compiled case can notice.

**An x86_64 `--slice=` must have been built for the address it will land at,
and this is the one thing in the container that does not relocate.** Everything
else does: x86_64 code is RIP-relative, arm64 code is position-independent
modulo 4 KiB and every slice lands on a page boundary, and `--load-addr=` is
validated and reported, and embedded only by the `--stack-top=` stub. One
immediate of that stub breaks it — the x86_64 self-boot trampoline ends in
`movabs $entry,%rax; call *%rax`, and a 32-bit trampoline cannot form a
RIP-relative reference to a 64-bit target, so that address is baked in from
`--load-addr` at build time. **Measured:** a slice built at `0x20000000` and
composed at `0x402000` produced a fat image whose arm64 path booted normally
and whose x86_64 path went silent — exit 0, a valid-looking artifact, a `call`
into unmapped memory. The composer therefore compares the slice's declared
load address against where it is about to land and **refuses**, naming the
exact address to rebuild at. The offset depends on how long the UEFI slice
turned out to be, so the workflow is: run the command, read the number out of
the refusal, rebuild the slice with that `--load-addr=`, run it again. An arm64
`--slice=` has no such constraint.

##### Per-slice addresses and their defaults

A fat image has one load address and one stack top **per slice**, so the bare
`--load-addr=` and `--stack-top=` are refused here and the per-architecture
forms are used instead:

```
krc prog.kr --target=none --arch=x86_64,arm64 --emit=fatimage \
    --load-addr=x86_64:0x400000 --stack-top=x86_64:0x3f0000 \
    --load-addr=arm64:0x40000000 --stack-top=arm64:0x40800000 -o fat.img
```

The load address is where the **whole file** lands for that architecture; each
slice's own address is that base plus its offset in the file, which only the
composer knows. All four have defaults, and this is the one place in the
bare-metal flag surface where a defaulted address is allowed: `--emit=image`
builds a blob for *somebody else's* loader on a board the compiler has never
seen, so a defaulted stack there would be a guess. A fat image names its own
loaders, each of which fixes where the file lands, so the addresses are
derivable.

| flag | default | why |
|---|---|---|
| `--load-addr=x86_64:` | `0x400000` | the classic multiboot kernel address: above the 1 MiB hole, at least `0x4000` (below that the trampoline zeroes its page tables over the image), and far enough under `0x40000000` that the image ends inside the trampoline's 1 GiB identity map |
| `--stack-top=x86_64:` | `0x3f0000` | 64 KiB *below* the load base, so the stack grows down away from the image; clear of the page tables at `0x1000`–`0x4000`; under both the 2^31 encoding bound and the 1 GiB map |
| `--load-addr=arm64:` | `0x40000000` | RAM base on QEMU `virt` and the conventional DRAM base for the arm64 boot protocol; 4096-aligned, which arm64 requires |
| `--stack-top=arm64:` | `0x40800000` | 8 MiB into RAM, above any slice this container has carried; 16-byte aligned; below 2^32, which the stub's `movz`/`movk` pair bounds |

Every per-architecture rule `--emit=image` enforces is enforced here too, on
each slice separately and with the architecture named in the message. Two of
them — the 1 GiB image fit and "the stack must not start inside the image" —
run inside the per-slice compile, because they need the emitted size.

##### What the composition asserts about itself

None of these are assumed:

* the first multiboot magic **in the finished file** is the one this compiler
  wrote, at offset 1024. A loader takes the first 4-byte-aligned magic in the
  first 8 KiB, and the arm64 header, the DOS stub and the PE headers all sit
  in front of it;
* the 32 bytes that header occupies were **zero before it was written**, which
  is how the composer knows it is writing into PE padding and not over a live
  structure — checked as bytes rather than reasoned from the PE layout, since
  the section table's end is the PE writer's choice;
* `e_lfanew ≥ 64`, or the PE header overlaps the arm64 `Image` header, which
  owns bytes 0–63 and keeps `e_lfanew` itself in its reserved word at 60;
* the arm64 branch target is 4-byte aligned and inside B's ±128 MiB range;
* each slice's entry, derived from its own header, lies inside that slice —
  and, for a slice compiled here, equals what the compiler reported.

##### Required flags, and what is refused

* `--target=none` — a new emit mode does *not* get a bare-metal target for
  free. Without it the resolved OS is the default, `linux`, and every slice
  would carry Linux syscalls with no kernel behind any of the boot paths.
* `--arch=x86_64,arm64`, as a comma list, **exactly those two**. A
  one-architecture fat image is an ordinary `--emit=image` build wearing a
  name that promises more, and riscv32/xtensa are refused because this
  container has two entry indirections and neither is theirs. The list form is
  itself refused outside this mode, where the second name would be silently
  discarded.
* `-g` is refused, as it is for `--emit=image` and `--emit=uefi`: the DWARF
  footer is laid out from an ELF geometry none of the slices have, and here it
  would land inside the composite at offsets belonging to whichever slice
  follows.
* `--image-header` is refused as **redundant rather than ignored**: a fat
  image always writes an arm64 `Image` header at offset 0 — that shared header
  *is* the arm64 boot path — so accepting the flag would suggest there is a
  form of this mode without one.
* `--reset-vector` is refused: it owns file offset 0 exactly, and offset 0 is
  already the shared header. Two file-offset-0 constructs cannot share a file.

##### Status: this has booted

`examples/images/` is the worked example, and its `make check` boots the
artefacts rather than merely building them: **`fat.img` under
`qemu-system-x86_64 -kernel` (multiboot), under `qemu-system-aarch64 -M virt
-kernel` (arm64 `Image`), and under OVMF as `EFI/BOOT/BOOTX64.EFI`** — one
file, three boot paths, each asserted on its own banner. A second image built
with `--slice=arm64:` is booted on both architectures too, and the arm64 leg
greps for the *prebuilt slice's own* banner, which is what proves the
substitution happened rather than the source having been compiled for arm64
anyway.

**What booting cannot prove**, stated rather than implied away: QEMU reads the
whole file regardless of the `Image` header's `image_size` and regardless of
the multiboot `load_addr` patch, so no boot here witnesses either field. They
are written because they are what the formats specify and what U-Boot and the
arm64 boot protocol do honour — a file that only works on a lenient loader is
a file that breaks on real hardware. The fields booting *does* witness are
`code0`/`code1` and the multiboot `entry_addr`. Nothing in this section has
run on real silicon or on vendor firmware.

**Also not checked:** whether a `--slice=` file was built at a 4096-aligned
load address. arm64 code is position-independent modulo a page and every slice
lands on a page boundary, so a slice built for an unaligned address would have
baked `adrp` arithmetic that does not survive placement — and a finished raw
image records nothing this compiler could test that against.

```

# Codegen backend & optimization
krc <file.kr> --arch=arm64           # default: IR (not SSA -- optimizer + regalloc)
krc --legacy --arch=arm64 <file.kr>  # legacy direct-walking codegen
krc --ir <file.kr>                   # force IR even where a recipe falls back to legacy
krc --no-coalesce <file.kr>          # disable Briggs/George copy coalescing (default on)
krc --coalesce <file.kr>             # ...and its explicit positive form (the default)
krc --no-check-types <file.kr>       # disable the type checker (default on)
krc --check-types <file.kr>          # ...and its explicit positive form (the default)
krc -w <file.kr>                     # suppress warnings (errors are unaffected)
krc --asm-strict <file.kr>           # arch-check every asm block, even unreachable ones (not arms an OS/arch test removes)
krc --O0 <file.kr>                   # disable the IR optimizer (CF/DCE/CSE/LICM)
krc --debug <file.kr>                # runtime safety checks (bounds, null, some div-by-zero)
krc --arch=x86_64 -g <file.kr> -o out   # DWARF (x86_64/arm64 ELF executables only)
#   -g is refused for PE, Mach-O, Android, objects, listings, fat binaries and riscv32/xtensa until those containers get debug info
krc --timings <file.kr>              # per-phase compile times on stderr; output unchanged

# Non-compile modes
krc --freestanding <file.kr> -o out  # no main trampoline, no auto-exit
krc check <file.kr>                  # static checks only (semantic + type checker)
krc fmt   <file.kr>                  # auto-format: prints formatted source to stdout
krc lc <file.kr>                     # living compiler report (section 21)
krc lc --fix <file.kr>               # apply auto-fixes in place
krc lc --fix --dry-run <file.kr>     # preview auto-fixes without writing
krc lc --ci <file.kr>                # CI gate: exit non-zero if patterns fire
krc lc --min-fitness=N <file.kr>     # filter: only patterns with fitness >= N
krc lc --list-proposals              # print the proposal registry
krc lc --promote <name>              # promote a proposal to stable
krc lc --deprecate <name>            # mark a proposal as deprecated
krc lc --reject <name>               # revert a proposal to experimental
krc --emit=ir <file.kr>              # dump the IR per function, not SSA
krc --version                        # print the compiler version
krc --help                           # usage info (also -h)
```

An option `krc` does not know is an error, and nothing is written; so are an empty argument and a second source file.
An option without `=` in its name here takes no value. A source file whose name starts with `-` is written `./-name.kr`.
`kr` refuses an unknown option of its own in the same way, but only before the program's name: the rest belongs to the
program.

For debugging — `-g` DWARF in gdb, the `--debug` trap table, and the
`--O0` → `--no-coalesce` → `--legacy` miscompile bisection ladder — see
[docs/DEBUGGING.md](DEBUGGING.md).

`--debug` emits array bounds checks on **all four** backend/arch
configurations — the IR backend on x86_64 and arm64, and the legacy backend
on x86_64 and arm64. Earlier versions **refused** `--debug` on every command
line that would reach legacy arm64 codegen, because that backend had no
bounds-check codegen and would otherwise have compiled clean while silently
shipping `--debug` unmet. `codegen_aarch64.kr` now emits the check at the
same two subscript sites the legacy x86_64 backend uses, so the refusal is
gone: `--legacy --arch=arm64 --debug`, `--arch=arm64 --emit=obj --debug`,
`--emit=android --legacy --debug`, and a fat (`.krbo`) build carrying an
arm64 slice (including plain `krc prog.kr --legacy --debug` with no
`--arch`) all build again, and all check. Legacy arm64's
overflow/null-pointer/divide-by-zero `--debug` checks, which that refusal
also made unreachable, work on those command lines again too. See
[docs/DEBUGGING.md](DEBUGGING.md) for the per-backend table.

`--debug` is still refused with `--target=none`, for an unrelated reason: a
failed check has no kernel to exit to on bare metal.

### Static checks: the type checker

A static type checker runs by default on every compile (and under
`krc check`). Its errors are **fatal** — they abort the build with a
### `--asm-strict`

Inline `asm` is arch-checked **when it is lowered**, and krc only lowers what it
reaches. So a module may carry x86_64 port I/O beside portable helpers, and an
arm64 program that calls only the helpers builds and runs — `std/vga_text.kr` is
exactly that shape, and it is deliberate. The cost is a blind spot: a file full
of assembly for another machine can sit in a build indefinitely looking healthy,
and the error arrives only when something first calls into it.

`--asm-strict` checks every `asm` block in the module, reachable or not, against
the target architecture. It answers "does this program contain assembly for a
machine it is not being built for" before that first call rather than after, and
it is meant for CI rather than for the default path — turning it on will reject
the `std/vga_text.kr` pattern above, which is legitimate.

The one exception is code the compiler itself removes for the target: an `if`
arm whose condition is a literal `==` / `!=` test of `get_target_os()` or
`get_arch_id()` that is false for the target (or, for an `else` arm, true) is
not that target's code, and the backend drops it — so `--asm-strict` does not
check it either. Nested tests and `else if` chains count; a test of a variable,
a ternary, or a `@builtin_override`'d `get_arch_id` does not, and both of its
arms are checked. A fat build checks each string for the first wanted slice, in
fat order (Linux, Windows, macOS, Android), that keeps it, and an error carries
that slice's `note:`; a string no wanted slice keeps is not checked.

```kr
fn teb() -> u64 {
    u64 t = 0
    if get_arch_id() == 3 { asm { "mov rax, gs:[0x30]" } out(rax -> t) }  // win-x64 only
    if get_arch_id() == 4 { asm { "mov x0, x18" } out(x0 -> t) }          // win-arm64 only
    return t
}
```

When the text looks like the other architecture's assembly, the error says so
outright instead of reporting an unknown mnemonic.

`file:line:col` message, source line, and caret. Pass `--no-check-types`
to disable it (e.g. to compile a file it rejects while you investigate).

It is a focused checker centred on struct/float/void misuse, not a full
Hindley–Milner system — integer-width mismatches, for instance, are not
flagged. What it catches:

| Category | Example that is rejected |
|----------|--------------------------|
| Field access on a non-struct | `u64 n = 5` then `n.x` |
| Unknown field on a struct | `p.nope` where `nope` isn't a field of `p`'s type |
| Two different struct types mixed | `Q q = some_P` (init, assignment, argument, return, or match pattern) |
| Arithmetic on a struct value | `p + q` |
| Ordering comparison on a struct | `p < q` (`==`/`!=` are allowed — field-by-field equality) |
| Void function used as a value | `u64 x = print_str(s)` |
| Return value/void mismatch | `return x` in a void fn, or bare `return` in a value fn |
| Float-kind mismatch on return | returning an `f32` from an `-> f64` function |
| `match` on a float scrutinee | `match some_f64 { ... }` |
| Ternary / `match`-expr arms mixing float and int | `c ? 1.5 : 2` |

Because KernRift treats a struct-typed variable as a typed pointer, a
struct and a raw pointer/`u64` mix freely (`P p = alloc(16)` is fine);
only two *different* struct types clash.

### `kr` runner

```sh
kr program.krbo                      # run a fat binary on any platform
kr program.krbo arg1 arg2            # forward args to the child
kr --version
kr --help
```

The `kr` runner auto-detects the host architecture (x86_64 / arm64 / Linux
/ Windows / macOS / Android), extracts the matching slice from `.krbo`,
BCJ-unfilters the decompressed code, and executes it -- through a name no
other run shares, so any number of `kr` runs can happen at once:

- Linux and Android: from an anonymous `memfd_create` descriptor with
  `execveat(AT_EMPTY_PATH)`, so no file is written. Failing that, from a
  file created exclusively under `$TMPDIR` (else `/tmp`, or
  `/data/local/tmp` on Android) as `.kr-exec.<pid>.<n>`, which is unlinked
  before the exec. Where no descriptor exec works (a kernel without
  `execveat`, or qemu-user), the macOS route below.
- macOS: the same exclusive file under `$TMPDIR`, run as a child; `kr`
  waits, removes the file, and exits with the program's status (or dies of
  its signal). `SIGCHLD` is set to its default in `kr` while it waits (the
  program gets the disposition it inherited back), so an ignored `SIGCHLD`
  cannot turn the program's status into 0; a fork or wait that fails is an
  error (exit 1), never a status.
- Windows: `.\kr-run-<n>.exe` for the first of 64 slots whose lock,
  `.\kr-run-<n>.lock`, `kr` can open for writing. `kr` holds the lock until
  it exits -- after the program does -- so no other run can rewrite the
  `.exe` before the program has started. Neither file is removed
  afterwards: the runner has no way to delete a file there, and
  `exec_process` ends the runner with the child's exit code; the next runs
  reuse the slots.
- Termux, where SELinux refuses the runner's own exec: the `kr` shell
  wrapper (`packaging/kr.sh`) makes a per-run file with `mktemp` and names
  it in `KR_EXEC_FALLBACK`; the runner writes the slice there and exits
  120, and the wrapper runs the file and removes it.

`KR_RUNNER_EXEC=file` or `=fork` forces the file or the child route on
Linux, and `KR_RUNNER_TRACE=1` makes `kr` name each route on stderr as it
tries it (the last one named is the one that ran); the suite uses both to
test the routes.

---

## 21. Living compiler

`krc lc` analyses KernRift source and produces a two-layer report. The
living compiler separates concerns into a **stable semantic core**
(correctness and structural issues) and an **adaptive surface layer**
(ergonomic migrations that lower to the same IR). This lets the language
evolve without destroying compatibility.

### Basic report

```sh
krc lc file.kr
```

Output has three sections: a telemetry summary, a fitness score
(layer-weighted, 0–100), and the patterns detected in each layer.
Patterns tagged `(auto-fix available)` can be rewritten mechanically.

### CI gating

```sh
krc lc --min-fitness=60 file.kr     # filter: only patterns with fitness >= 60
krc lc --ci file.kr                 # exit non-zero if any pattern fires
krc lc --ci --min-fitness=50 file.kr  # gate only on patterns >= 50
```

### Migration engine (auto-fix)

```sh
krc lc --fix file.kr                # rewrite in place
krc lc --fix --dry-run file.kr      # preview the rewritten source
```

The migration engine currently handles the `legacy_ptr_ops` pattern:

- `unsafe { *(addr as T) -> dest }`  →  `dest = loadN(addr)`
- `unsafe { *(addr as T) = val }`    →  `storeN(addr, val)`

The rewrite is exact only when `dest` is already declared and the cast type
is unsigned; see #209.

### Proposal registry

The living compiler ships with a registry of candidate syntax evolutions,
each tagged with a lifecycle state (`experimental`, `stable`, or
`deprecated`):

```sh
krc lc --list-proposals
```

Proposals with triggers that match the current file fire inline in the
report. Under `#lang stable` (the default), only stable proposals fire.
Under `#lang experimental`, experimental proposals also fire as
"coming-soon" hints.

### Governance: persistent per-project state

Each project can override the compiler's baseline proposal states and
store them in a `.kernrift/proposals` file at the project root:

```sh
krc lc --promote <name>     # move a proposal to `stable`
krc lc --deprecate <name>   # move a proposal to `deprecated`
krc lc --reject <name>      # revert to `experimental`
```

The first invocation creates `.kernrift/proposals`. Subsequent runs of
`krc lc` in that directory automatically load the overrides. The format
is one line per proposal:

```
slice_for_buffer_params stable
tail_call_intrinsic experimental
extern_fn_decls deprecated
```

This is how the governance layer actually works — the compiler has a
baseline, each project can pin its own decisions, and everything is
version-controlled alongside the source.

See [`docs/LIVING_COMPILER.md`](LIVING_COMPILER.md) for the full
blueprint and the pipeline design.

---

## 22. Language profiles (`#lang`)

A source file may pin its required language profile on the first line:

```kr
#lang stable

fn main() {
    // only features promoted to the stable surface are allowed
    println("hello")
    exit(0)
}
```

```kr
#lang experimental

fn main() {
    // experimental features are also allowed
    exit(0)
}
```

Recognized profiles:

| Profile | Meaning |
|---|---|
| `stable` | Default. All stable features. Safe for production code. |
| `experimental` | Also allows features under active development. |

The directive must be the **very first line** of the file, starting at its first
byte -- not after a blank line or a comment, where `#lang` is not a directive
and is a parse error like any other text between declarations (§1). Every
file may carry one, imported files included, and the import scanner reads past
it to the file's imports; the profile is set by the file named on the command
line alone. If absent, the profile defaults to `stable`.

Profiles are part of the Living Compiler's two-layer model: the stable
semantic core doesn't change, but the adaptive surface layer may gate
certain features (like `tail_call()` or `extern fn` when those are added)
behind `#lang experimental`. This lets the language evolve without
breaking existing files — pin a file to `stable` and it keeps compiling
forever, even as new experimental features enter the language.

---

## 23. Freestanding mode

`krc --freestanding` produces a binary suitable for bare-metal:

- No automatic `exit(0)` at the end of `main`.
- No OS-specific syscall wrappers injected.
- The ELF entry point (`e_entry`) still points at `main` — you must
  provide `fn main()`. If you want a different name (e.g. `_start`),
  keep `fn main()` as the trampoline and have it call into your
  entry function.

```sh
krc --freestanding --arch=arm64 kernel.kr -o kernel.elf
```

Use this for kernel entry points, bootloaders, and embedded firmware.
The programmer is responsible for setting up the stack and handling
any return from `main`. Mark functions that never return with
`@noreturn` so the compiler skips the return-path check; annotate
interrupt handlers with `@naked` to suppress the prologue/epilogue.

Freestanding example:

```kr
@noreturn
fn main() {
    // kernel entry — set up your own state, never returns
    u64 vga = 0xB8000
    store16(vga + 0, 0x0F48)  // 'H' bright white
    store16(vga + 2, 0x0F69)  // 'i'
    while true { }
}
```

### Stack size warnings

The legacy backend (`--legacy`) prints a warning to stderr when a
function's stack frame exceeds 49152 bytes (the default IR backend does
not currently implement this warning):

```
warning: large stack frame (60032 bytes) in function 'parse_module'
```

This catches accidental large local arrays that could overflow a kernel
stack. Big dispatch functions with many mutually exclusive branches
legitimately allocate slots across branches; the threshold is set high
enough to let those pass.

### 32-bit & embedded targets: arm32, x86, riscv32, and xtensa

On x86_64 and arm64, `--freestanding` only removes the startup glue — the whole
language is still available. On the 32-bit targets (`--arch=arm32`,
`--arch=x86`, `--arch=riscv32`, `--arch=xtensa`), the native word size is 4
bytes (`sizeof(word) == 4`), 64-bit integers (`u64`/`i64`) are legalized into
`(lo, hi)` 32-bit register pairs via `ir_legalize_i64()`, hardware `f32` works
on all four targets, and hardware `f64` works on `arm32` (VFPv3-D16), `x86`
(SSE2), and `riscv32` (RV32D). Remaining restrictions are hard compile errors:

| Construct | `arm32` / `x86` hosted | `riscv32` hosted | `--freestanding` (`arm32`/`x86`/`riscv32`) | `xtensa` |
|---|---|---|---|---|
| Arithmetic, control flow, calls, `device` blocks | Yes | Yes | Yes | Yes |
| `u64` / `i64` (IR legalized) | Yes | Yes | Yes | Yes |
| Hardware atomics | Yes | Yes (RV32A) | Yes | Yes (`s32c1i`) |
| Hardware `f32` (incl. `sqrt_f32`) | Yes | Yes (RV32F) | Yes | Yes (LX6 FPU) |
| Hardware `f64` (incl. `sqrt_f64`) | Yes (VFPv3 / SSE2) | Yes (RV32D) | Yes | **No** |
| `f16` | **No** | **No** | **No** | **No** |
| Structs (≤ 4 KiB on stack when freestanding) | Yes | Yes | Yes | Yes |
| `alloc()`, `exit()`, `syscall_raw` | Yes | Yes | **No** | **No** |
| `-c` object C struct-by-value ABI | Yes (AAPCS32 / i386 SysV) | Yes (ILP32, #307 closed) | Yes | **No** |
| `--emit=image` bare-metal flat binary | Yes (zImage / Multiboot1) | — (`--freestanding` raw) | Yes | `--target=esp32` |

In `-c` / `--emit=obj` objects, `extern fn` and `@export` functions support
struct-by-value parameters and returns following each platform's 32-bit C ABI
(RV32 ILP32 **#307 closed**, ARM32 AAPCS32 softfp, x86 i386 SysV with `ret 4`
sret), verified bidirectionally against `clang` + `ld.lld`.

### The `fn main() -> uint32` shape

Because a freestanding program has no OS beneath it, there is nothing for
`exit()` to talk to, and the embedded backends refuse to emit it. A freestanding
program instead **returns** its result, or never returns at all:

```kr
// Return a value. The harness or debugger reads it from the return register.
fn main() -> uint32 {
    return 42
}
```

```kr
// Or never return — on real silicon there is nothing to return to.
fn main() {
    loop { }
}
```

Hosted riscv32 uses the same shape, but there the returned value becomes the
process exit status:

```sh
krc --arch=riscv32 examples/riscv-hosted/exit_code.kr -o exit_code
qemu-riscv32-static ./exit_code ; echo $?    # 42
```

Note that `@noreturn fn main()` (the x86/arm64 kernel idiom shown above) still
applies to the embedded targets — it is the `loop { }` form.

### Talking to hardware

MMIO is the same on every target: declare a `device` block (§13) and read/write
its fields, which lower to volatile accesses with the appropriate barriers
(§12). Nothing about `device` blocks is target-specific, and they are fully
supported on riscv32 and xtensa:

```kr
device UART0 at 0x3FF40000 {
    status at 0x1C : u32
}

fn wait_tx_ready() {
    while (UART0.status & 0xFF0000) == 0 { }
}
```

For the ESP32 machine target (`--target=esp32`), its flash-image layout, and its
IRAM/DRAM budget, see the
[README](../README.md#32-bit--embedded-targets-arm32--x86--riscv32--xtensa--esp32) and the annotated
[`examples/esp32/hello.kr`](../examples/esp32/hello.kr).

---

## 24. Extern functions

`extern fn` declares a function that is resolved by the platform linker at
link time. It has no body — the signature names an external symbol (typically
from libc or another static library):

```kr
extern fn strlen(u64 s) -> u64
extern fn write(u64 fd, u64 buf, u64 len) -> u64

fn main() {
    u64 msg = "hello from KernRift via libc!\n"
    write(1, msg, strlen(msg))
    exit(0)
}
```

Compile to a relocatable object and link with the platform toolchain:

```sh
# Linux
krc --emit=obj extern_libc.kr -o extern_libc.o
gcc extern_libc.o -o extern_libc -no-pie

# macOS
krc --target=macos --emit=obj extern_libc.kr -o extern_libc.o
clang extern_libc.o -o extern_libc

# Windows
krc --target=windows --emit=obj extern_libc.kr -o extern_libc.obj
link extern_libc.obj msvcrt.lib /ENTRY:main /SUBSYSTEM:console
```

The compiler emits relocations in the native format of each target:

| Target        | Format  | Relocation                |
|---------------|---------|---------------------------|
| Linux x86_64  | ELF     | `R_X86_64_PLT32`          |
| Linux ARM64   | ELF     | `R_AARCH64_CALL26`        |
| macOS x86_64  | Mach-O  | `X86_64_RELOC_BRANCH`     |
| macOS ARM64   | Mach-O  | `ARM64_RELOC_BRANCH26`    |
| Windows x64   | COFF    | `IMAGE_REL_AMD64_REL32`   |
| Windows ARM64 | COFF    | `IMAGE_REL_ARM64_BRANCH26`|

**Only the externs the object calls are in it.** Every relocatable output
(`-c` / `--emit=obj` for ELF, Mach-O and COFF, the i686, arm32 and riscv32
objects, and `--emit=lkm`) lists an `extern fn` as an undefined symbol only
when a relocation names it -- a call in the program, or for `--emit=lkm` a call
in a generated module body (`misc_register`/`misc_deregister`,
`__pci_register_driver`/`pci_unregister_driver`). An extern that is declared
but never called is left out (#649): `ld` and `lld` ignore one, but the kernel
module loader resolves every undefined symbol of a `.ko` and refuses to load
it over a name the kernel does not export, and `ld64` is not expected to
accept one either.

**Windows executables need no linker for the built-in import table.** On a
Windows build that produces an executable (`--target=windows --emit=pe`, and
the two Windows slices of a fat build), an `extern fn` whose name is one of the
imports every x86_64 and ARM64 KernRift PE carries — the kernel32 set (`ExitProcess`,
`GetStdHandle`, `WriteFile`, `CreateFileA`, `ReadFile`, `CloseHandle`,
`VirtualAlloc`, `VirtualFree`, ..., and for threads `GetCurrentThread`,
`GetLogicalProcessorInformationEx`, `SetThreadGroupAffinity`,
`GetThreadGroupAffinity`, `GetCurrentProcessorNumberEx`,
`GetActiveProcessorCount`, `CreateThread`, `ExitThread`, `SwitchToThread`,
`TlsAlloc`, `TlsGetValue`, `TlsSetValue`, `ConvertThreadToFiber`,
`CreateFiber`, `SwitchToFiber`, `DeleteFiber`), the ws2_32 set (`WSAStartup`,
`socket`, `connect`, `send`, `recv`, `bind`, `listen`, `accept`, `select`,
...), `BCryptGenRandom`, and `WaitOnAddress`, `WakeByAddressSingle` and
`WakeByAddressAll` from `api-ms-win-core-synch-l1-2-0.dll` — is bound by the
Windows loader: each call is an indirect
call through that import's IAT slot, using the Windows calling convention
(x86_64: Microsoft x64 — `rcx`/`rdx`/`r8`/`r9`, the rest on the stack above a
32-byte shadow area; ARM64: AAPCS64, `x0`–`x7` then the stack). Routed imports
take integer/pointer arguments only: every argument travels in a
general-purpose register or stack slot, so declaring one with an `f32`/`f64`
parameter or return type is a compile error at the declaration; a struct
parameter or return type is refused the same way (#307). The result is
the raw `rax`/`x0`: a Win32 `BOOL` or `DWORD` return only defines the low 32
bits, so mask it (`ok & 0xFFFFFFFF`) before testing it. The name must be
declared `extern fn` — a function you define yourself with the same name
(`fn send(...) { ... }`) is an ordinary call to your body — and any other
unresolved `extern fn` is still refused when building an executable. The
reserved prefix `_kr_w32_` names the same imports: `extern fn
_kr_w32_send(...)` routes to ws2_32's `send` (the loader binds the real
export name). KernRift's std declares its Win32 externs this way, so they
never claim `send`, `select`, ... in your program. The prefix is exact and
case-sensitive and strips once (`_kr_w32__kr_w32_send` is not `send`). A routed
import has no KernRift address: `fn_addr("WSAStartup")` is refused with an
error saying it is bound through the IAT. Routing happens only when an
executable is produced, so `--emit=asm` and `--emit=ir` dumps for
`--target=windows` show the pre-routing form (a stub body for the extern and
a direct call to it), while the `.exe` calls through the IAT; `--emit=obj`
keeps ordinary linker relocations. Every such PE lists kernel32, ws2_32 and
bcrypt; with `--minimal-imports` it lists ws2_32 and bcrypt only when the image
calls one of their imports (on x86_64 and ARM64 alike, and per slice in a fat
build). It lists the synch DLL (`api-ms-win-core-synch-l1-2-0.dll`) only when
the image calls `WaitOnAddress`, `WakeByAddressSingle` or `WakeByAddressAll`,
with or without `--minimal-imports`: that API set exists from Windows 8 on, so
a program that calls one of them does not load on Windows 7, and one that calls
none of them carries no such dependency. A `--legacy` build counts a call in
an arm folded away by a compile-time OS branch (for example the ARM64 arm of an
x86_64 build), because it still emits that arm (#430): the synch DLL, and with
it the Windows 8 floor, is then listed for a call that can never run; the IR
backend drops the arm and the import with it.
A 32-bit x86 PE (`--arch=x86 --emit=pe`) binds no `extern fn`: it imports only
the kernel32 functions the compiler itself calls, and a called extern is
refused there, whatever its name (importing `std/win32.kr` is fine as long as
nothing in it is called).

**macOS executables: ARM64 binds externs from libSystem, at load time.** A
macOS ARM64 executable built with the default (IR) backend (`--target=macos`
or `--emit=macho`, `--arch=arm64`) binds every called `extern fn` as an import
from `/usr/lib/libSystem.B.dylib`: the call goes through a GOT slot that dyld
fills when the program starts (LC_DYLD_CHAINED_FIXUPS). Any name is accepted
at compile time — the compiler has no list of what libSystem exports — so a
name libSystem does not define builds, and dyld refuses to launch the program
("Symbol not found: _name ... Expected in: /usr/lib/libSystem.B.dylib"). A
macOS x86_64 executable, and an ARM64 one built with `--legacy`, bind no
imports at all: a called `extern fn` with no definition is refused there,
with a hint (use `--emit=obj` and link with the system linker; on ARM64, drop
`--legacy`). The slices of a fat build bind no imports either.

**What an object file holds.** `static` variables live in a writable data
section of the object — `.data` in ELF and COFF, `__DATA,__data` in Mach-O —
reached through relocations, so a linked program can read and write them.
Zero-initialised statics go to the zero-fill section instead — `.bss` in ELF
and COFF, `__DATA,__bss` in Mach-O — which takes no bytes in the object file
(#401). Every `@export` function is an external symbol in all three formats;
the others are local (riscv32 objects export every function). String literals
stay in the code section.

**Structs across the C boundary.** In an object file (`-c` / `--emit=obj`,
which always use the legacy backends) and `--emit=lkm`, by-value struct
arguments and returns of `extern fn` and `@export` functions follow the
platform C ABI (x86_64 System V, Windows x64, AAPCS64) for structs whose
KernRift layout equals C's — no `f16`/`f32` fields (they take an 8-byte slot
in KernRift) and every field naturally aligned — when the struct is 1–8
bytes of integer members (on Windows x64 the 3-, 5-, 6- and 7-byte ones go by
reference to a caller-owned copy, as Win64 requires), 8 or 16 bytes of `f64`
members, 9–16 bytes of integer members, or larger than 16 bytes.
Not yet: structs mixing `f64` and integer members in one 16-byte struct, `f64`
HFAs of 3–4 members on arm64, and any struct with `f32`/`f16` members or
alignment padding. Pass those by pointer; tracked as #315–#320, which will
refuse the non-C-compatible ones at compile time. In 32-bit objects
(`riscv32` ILP32 **#307 closed**, `arm32` AAPCS32 softfp, `x86` i386 SysV with
`ret 4` sret), `extern fn` and `@export` struct-by-value parameters and returns
follow each platform's 32-bit C ABI (verified bidirectionally against `clang` +
`ld.lld`).

`extern fn` names shadow built-ins: if you declare `extern fn write(...)`,
calls to `write` resolve to the libc symbol instead of the `write` syscall
built-in. This lets you opt into the platform runtime on demand.

Note that programs that call buffered libc functions (like `printf` or
`puts`) from `main()` should exit via a libc `exit()` rather than the
built-in `exit()` — the built-in uses a raw syscall that bypasses libc's
stdio flush on exit. The safest pattern is to declare `extern fn exit`
and use that:

```kr
extern fn exit(u64 code)
extern fn puts(u64 s) -> u64

fn main() {
    puts("flushed through stdio")
    exit(0)
}
```

---

## 25. Binary formats

All fourteen `--emit=` modes, and the two formats that are reached by other flags:

| Format | Produced by | Use |
|---|---|---|
| ARX container | `--emit=arx` | A program ApexRift loads from its own filesystem (hosted; the OS supplies the stack) |
| ARX kernel module | `--emit=arxmod` | The same container plus header flag bit 2 and a MODINFO table: an ApexRift **loadable kernel module**. Requires `--mod-name=` and `--mod-abi=`; see below |
| `.krbo` fat binary | default (no `--arch`) | Cross-platform distribution — `kr` picks the right slice |
| ELF executable | `--emit=elfexe` (the default), `--arch=x86_64` / `--arch=arm64` on Linux | Native Linux binary |
| ELF relocatable | `--emit=obj` (or `-c`) | Link into an external object (`.o`) |
| Mach-O | `--emit=macho` | macOS executable (x86_64 or arm64) |
| PE | `--emit=pe` | Windows `.exe` |
| Android PIE ELF | `--emit=android` | Android ARM64 (default) or x86_64 (`--arch=x86_64`) |
| ELF shared library | `--emit=so` | A dynamic `.so` (x86_64, arm64, arm32 or x86; Linux or Android) exporting every `@export` fn; see below |
| Android APK | `--emit=apk` | A signed, installable Android package; see below |
| Loadable kernel module | `--emit=lkm` | Linux `.ko`, x86_64 only; every function starts with `endbr64` for IBT kernels — see [LKM.md](LKM.md) |
| Assembly listing | `--emit=asm` | Human-readable disassembly with labels |
| IR dump | `--emit=ir` | Text on **stdout**; no file is written |
| Raw flat image | `--emit=image` | Bare metal, no container — needs `--target=none` |
| UEFI application | `--emit=uefi` | PE32+ image firmware loads and enters — needs `--target=none` |
| Fat boot image | `--emit=fatimage` | ONE file, several boot paths (x86_64 multiboot + UEFI, arm64 `Image`) — needs `--target=none` and `--arch=x86_64,arm64` |
| ESP32 flash image | `--arch=xtensa --freestanding --target=esp32` | Not an `--emit=` mode: the machine target selects it |

### `--emit=so` and `--emit=apk`

`--emit=so` writes a dynamic ELF shared library (`ET_DYN`). Every `@export` function is a dynamic symbol; each
`extern fn` it calls is bound by the dynamic linker through a GOT slot (`R_X86_64_GLOB_DAT` / `R_AARCH64_GLOB_DAT` /
`R_ARM_GLOB_DAT` / `R_386_GLOB_DAT`) and an indirect stub. `DT_NEEDED` names libc; on Android only the libraries the code references (libdl,
libandroid, liblog).

`--emit=apk` writes a complete, signed, installable Android APK: a binary AXML manifest, the program as
`lib/<abi>/libmain.so` (`x86_64`, `arm64-v8a`, `armeabi-v7a` or `x86`), a 16 KiB-aligned ZIP and an APK signature scheme v2 block (ECDSA P-256 over a self-signed
X.509v3 certificate). Its options:

| Flag | Effect | Default |
|---|---|---|
| `--apk-pkg=<name>` | The package name: two or more parts joined by dots, each a letter followed by letters, digits or `_`, at most 127 characters. Another name is an error: no device would install the APK | `org.heniokhos.app` |
| `--apk-label=<text>` | The app label, in UTF-8 (at most 32767 UTF-16 units) | `KernRiftApp` |
| `--apk-label-file=<file>` | The label from a file: one line of UTF-8 | |
| `--apk-version-name=<text>` | `versionName`, at most 32767 UTF-16 units | `1.0` |
| `--apk-version-code=<n>` | `versionCode`, decimal, 1 to 2147483647 | `1` |
| `--apk-min-sdk=<n>` | `minSdkVersion`, decimal, 1 to 2147483647; below 24 also turns on v1 signing, below 23 native libraries are extracted at install | `24` |
| `--apk-v1` | Also sign with the v1 (JAR / PKCS#7) scheme, for Android before 7.0 | off |
| `--apk-key=<file>` | The P-256 private key: 32 raw bytes or 64 hex characters | your own key, see below |
| `--apk-cert=<file>` | The certificate to sign with, in DER form; it must belong to the key. See below | one made from the key |
| `--apk-keygen=<file>` | Make a new key file, print the SHA-256 of its certificate and stop. An existing file is never overwritten | |
| `--apk-key-info=<file>` | Check a key file, print the SHA-256 of its certificate and stop | |
| `--apk-icon=<png>` | `res/drawable/icon.png` plus a `resources.arsc` naming it | none |
| `--apk-perm=<name>` | A `uses-permission`; a name without a `.` gets `android.permission.` in front; at most 32767 UTF-16 units. Repeatable, at most 16 (a 17th is an error) | none |
| `--apk-asset=<host path>:<apk path>` | Bundle a file of 1 to 16777216 bytes (DEFLATE-compressed when smaller). The path in the APK is at most 65489 bytes, and not one the APK has already. Repeatable, at most 16 (a 17th is an error) | none |
| `--apk-fat` | Two slices: arm64-v8a and x86_64 (without it: the one `--arch` selects, x86_64 by default) | off |
| `--apk-fat-arm32` | Three slices: arm64-v8a, x86_64 and armeabi-v7a | off |
| `--apk-fat-all` | Four slices: arm64-v8a, x86_64, armeabi-v7a and x86 | off |
| `--apk-backup-exclude=<path>` | Keep this file or directory out of Android's backup; the path is relative to the app's `files/`. Repeatable, at most 8. See below | none |
| `--apk-backup-secret=<path>` | Back this file up only in encrypted form; the path is relative to the app's data directory, and outside `files/`. One | none |
| `--apk-backup-secret-transfer` | The secret also goes along when the user moves from one device to another directly; needs `--apk-backup-secret` | off |
| `--apk-media-service` | Add a `classes.dex` (Dalvik v035, built by krc) declaring a foreground `mediaPlayback` service, a `MediaSession.Callback` and an audio-noisy / focus receiver that forward to native code, plus the permissions they need | off |

On Windows, the text that goes into the APK is read from the UTF-16 command line, so every letter arrives. A file path
is not: it goes through the ANSI code page, where a letter the page lacks becomes another one, so `krc` can read another
file than the one you named. Use paths of ASCII letters there. When a letter turned into a quote or a blank, the
arguments are no longer the ones you wrote, and `krc` stops.

**The signing key** is the app's identity: you need the same key for every update, and whoever has it can publish one.
Without `--apk-key`, `krc` signs with a key of your own, which it makes on the first `--emit=apk` and keeps for all your
projects in `$XDG_CONFIG_HOME/kernrift/apk-signing.key` (`~/.config/kernrift/apk-signing.key` when that variable is not
set, `%APPDATA%\KernRift\apk-signing.key` on Windows), readable only by you. 32-bit Windows and riscv32 builds of `krc` cannot
make a key; make it elsewhere. Every such build prints the key's path and
its certificate's SHA-256. **Back the file up**, and never commit it to a repository. When the environment variable `CI`
is set, `krc` uses an existing key but does not make one, since a build server would make a different one on every run:
make a key with `--apk-keygen`, store it as a secret and pass it with `--apk-key`.

Up to v2.12.0, APKs built without `--apk-key` were signed with a private key that is part of the published source. Anyone
can sign an update to such an app. Publish it again with your own key: Android refuses to install that over the old app,
so its users must uninstall the old one first, which deletes its data. (You can still update it as it is, with that
public key and `--apk-cert` as below, but so can anyone else.) `krc` warns when it is given that key.

**Updating an app.** Android installs an update only if it carries the same certificate as the installed app, byte for
byte: the same key is not enough. `krc` makes the certificate from the key alone, so as long as you keep the key, every
APK you build with it can update the previous one, whatever its label, version or package name. Up to v2.12.0 the
certificate also contained the label. To go on updating an app published with one of those versions, take its
certificate out of the old APK once and pass it on every build:

```bash
unzip -p old.apk META-INF/CERT.EC | openssl pkcs7 -inform DER -print_certs | openssl x509 -outform DER -out app.der
krc --emit=apk --apk-key=my.key --apk-cert=app.der ... app.kr -o new.apk
```

An APK without v1 signing has no `CERT.EC`, and `openssl` cannot read the certificate of an app whose label was cut
inside a letter. `apksigner`, from Android's build tools, prints it in both cases:

```bash
apksigner verify --print-certs-pem old.apk | sed -n '/BEGIN/,/END/p' | grep -v CERTIFICATE | base64 -d > app.der
```

**Android's backup.** Unless the user turns it off, Android copies an app's data to the user's Google account and, when they
change phones, to the new one. Without options, an APK made by `krc` leaves that as it is: everything except the cache and
`no_backup/`, encrypted or not. Any of the three options above writes rules into the APK:

```bash
krc --emit=apk --apk-backup-exclude=downloads --apk-backup-secret=private/login.key --apk-backup-secret-transfer app.kr -o app.apk
```

- **Only `files/`, without the excluded paths, and the secret are backed up then.** Databases, shared preferences and files
  on external storage are not any more.
- The secret goes into a cloud backup only when that is encrypted with the user's screen lock. On Android 9 to 11 an
  unencrypted backup leaves the secret out. From Android 12 on the app has no cloud backup at all without encryption. Android
  6 to 8.1 cannot tell the difference, so the secret is never backed up there.
- Android 5 knows no such rules: `adb backup` copies everything there, `no_backup/` included.
- A secret in `files/` would be backed up like the rest of it, and one in `no_backup/`, `cache/`, `code_cache/` or `lib/`
  never, so both are errors: give it a directory of its own in the data directory. `databases` and `shared_prefs` as a
  whole are errors too, since Android does not back them up by this rule; a file in them is fine.
- A path is at most 200 printable ASCII characters, without `<`, `>`, `&`, `"`, `'`, `\` and `..`. There are no wildcards:
  Android would look for a file named `*.apk`, so a `*` is an error.
- The rules are in `res/xml/backup.xml`, `res/xml-v28/backup.xml` and `res/xml/extraction.xml`. A phone maker's own transfer
  app may not follow them. A transfer to another platform (Android 17) takes nothing.

Signatures use the deterministic nonce of RFC 6979, so the same input gives the same APK.

`std/android.kr` gives the NativeActivity / ANativeWindow ABI an APK's native code uses.

### `--emit=arxmod` and its three flags

A module is not a second format. The payload, the two-segment R-X/R-W split, the
4096 alignment and the checksum are byte-for-byte what `--emit=arx` produces;
what a module adds is **header flag bit 2** and a **MODINFO table** (kind 6,
MANDATORY) that the loader reads *before it enters anything*.

| Flag | Required | Meaning |
|---|---|---|
| `--mod-name=NAME` | yes | The module's name, 1–63 characters. The loader stores it before entering the module, so a module that fails to initialise can still be named by `lsmod` and `rmmod`; there is no other handle on it |
| `--mod-abi=N` | yes | The kernel module ABI this was built against. **No default**: a module with no stated ABI would load against any kernel and be right only by luck, which is the failure the field exists to prevent |
| `--mod-version=N` | no | The module's own version. Informational — the loader records and reports it, and never decides anything on it |

All three are **refused outside `--emit=arxmod`** rather than ignored: a build
line carrying them has asked for a module, and quietly emitting a plain program
from it produces an artifact that loads as a program and can never load as a
module.

Module-ness is a flag rather than an inference from the source, unlike
`WANTS_SERVICES` — that one is derivable, because the entry either takes an
argument or it does not, and module-ness is not derivable from anything the
compiler can see: a module's init and a services program's `main` have the same
signature.

The entry function is still named `main` or `_start`, and for a module it **is**
the init: `main(services) -> descriptor`. The container format's own contract is
specified outside this tree, in ApexRift's `docs/MODULE_FORMAT.md`.

The last **three** have no place on a hosted OS, and the two bare-metal
`--emit=` modes **require** `--target=none` rather than merely accepting it.
`--emit=ir` is not one of them: it is a text dump and runs perfectly well
hosted (`krc --arch=x86_64 --target=linux --emit=ir prog.kr` exits 0 and
prints the IR).

A `.krbo` fat binary packs up to 8 platform slices (Linux x86_64, Linux
ARM64, Windows x86_64, Windows ARM64, macOS x86_64, macOS ARM64, Android
ARM64, Android x86_64), each BCJ+LZ4 compressed. The `kr` runner
extracts and executes the slice matching the current host at startup.

---

## Appendix A. ABI reference

This is a quick reference for anyone reading the code `krc` generates or
linking it against other toolchains. It's the minimum you need to
reason about register allocation, interoperate with C, or write
`@naked` functions.

### x86_64

| Target  | Arg regs (1..6/8)                   | Return | Callee-saved                    | Stack align at CALL |
|---------|-------------------------------------|--------|---------------------------------|---------------------|
| Linux   | `rdi rsi rdx rcx r8 r9` (then stack) | `rax`  | `rbx rbp r12 r13 r14 r15 rsp`   | 16                  |
| macOS   | same (System V)                     | `rax`  | same                            | 16                  |
| Windows | `rcx rdx r8 r9` (then stack, +32 shadow) | `rax` | `rbx rbp rdi rsi rsp r12..r15 xmm6..xmm15` | 16 |

The Windows row is the platform ABI, used for every call to a Win32 import.
**Calls between KernRift functions on Windows x64 follow the backend's own
convention** (#342; measured, not a choice made per program):

| Windows x64, KernRift → KernRift | Arg regs | Return | Stack args |
|---|---|---|---|
| IR backend (the default) | `rdi rsi rdx rcx r8 r9` | `rax` | at `[rsp]`, `[rsp+8]` … at the call, no shadow space |
| `--legacy` and `-c` | `rcx rdx r8 r9` | `rax` | after 32 bytes of shadow space, as Win64 |

So a KernRift function compiled by the IR backend is **not Win64-callable**:
Windows passes the first argument in `rcx` and it expects it in `rdi`.
**The callback rule:** a KernRift function handed to Windows as a callback on
x64 — a thread start routine, a fiber start routine, a window procedure, any
function Windows calls — goes through a `@naked` thunk that moves the argument
(`mov rdi, rcx`) and `jmp`s to the KernRift function, keeping RSP at its entry
value; and that function never returns to Windows (it ends a thread with
`ExitThread`, a fiber with `SwitchToFiber`), because with either backend it
does not preserve `rsi`, `rdi` or `xmm6`–`xmm15` (#160). On Windows arm64 the
first argument is `x0` for both ABIs, so the function can be passed directly;
the no-return rule still applies. `std/thread.kr` and `std/fiber.kr` follow
this rule: on x64 their start routines are the thunks `_kr_thr_win_start` and
`_kr_fib_win_start`; a thread ends in `ExitThread`, a fiber in `fib_exit`.

- The table gives each platform's ABI. KernRift's own code does **not**
  preserve `rsi`, `rdi` or `xmm6`–`xmm15` on Windows (#160); an inline-asm
  block that writes `rsi`/`rdi` is undone only when it names them, and one
  that writes `xmm6`–`xmm15` never is (§14): a C caller must
  treat them as clobbered by any KernRift function — see
  [Windows: unwind tables, frames and what they require of you](#windows-unwind-tables-frames-and-what-they-require-of-you).
- On Windows, the first 32 bytes of the stack below `rsp` at call time
  are a **shadow** area owned by the callee. `krc` allocates it for you.
- `@naked` functions get no prologue/epilogue — you're responsible for
  stack alignment if you call into user code.
  On Windows a naked body may not move RSP or write `rbp` (see the Windows
  notes below).

### arm64 (AArch64)

| Target       | Arg regs  | Return | Callee-saved       | Syscall nr in |
|--------------|-----------|--------|--------------------|---------------|
| Linux        | `x0..x7`  | `x0`   | `x19..x28 sp fp lr` | `x8`          |
| macOS        | `x0..x7`  | `x0`   | same               | `x16`         |
| Android      | `x0..x7`  | `x0`   | same               | `x8`          |
| Windows arm64| `x0..x7`  | `x0`   | same               | (no syscalls; uses kernel32 IAT) |

### Windows: unwind tables, frames and what they require of you

Every Windows build (`--target=windows`, x86_64 and arm64, IR and `--legacy`)
lays out each function's frame so that Windows can unwind through it — that is
what lets the OS walk the stack when a program faults, `RtlCaptureStackBackTrace`
and debuggers name the callers, and a crash be reported instead of the process
silently vanishing.

- **Tables.** A PE image (`--emit=pe`, and the Windows slices of a fat build)
  carries a `.pdata` section (one `RUNTIME_FUNCTION` per function) and an
  `.xdata` section (the unwind codes) after `.idata`, with data directory 3
  pointing at `.pdata`. A COFF object (`--emit=obj --target=windows`) carries
  the same two sections, with relocations against `.text` (Appendix C). The
  Windows-ABI ELF that `--target=windows` produces without `--emit=pe` has the
  same frames but no tables.
- **Frame pointer only where the stack pointer moves.** A function whose
  RSP/SP changes after its prologue (calls with stack arguments, temporaries
  pushed around a call, `asm` blocks, …) sets up a frame pointer — `rbp` on
  x86_64 (`mov rbp, rsp` ends the prologue), `x29` on arm64 — and its unwind
  record is relative to it. Every other function gets none and is described
  relative to the stack pointer, as MSVC does: there `rbp` is an ordinary
  callee-saved register (IR backend); on arm64 `x29`/`x30` are still saved as a
  pair but `x29` is not linked into a frame chain (the unwinder does not need
  the chain). In `--legacy` code the per-call shadow space and outgoing
  arguments are part of the fixed frame, so most legacy functions do not move SP.
- **Limits.** An arm64 function longer than 1 MiB, or whose frame below the
  save area reaches 256 MiB, is a compile error naming it: its unwind record
  cannot describe it.
- **Registers the tables do not describe: rsi, rdi and xmm6–xmm15 (#160).**
  Win64 makes them nonvolatile (the table above), but KernRift code uses them as
  scratch: the IR backend's register file includes `rsi`/`rdi` and `xmm2`–`xmm15`,
  and `--legacy` built-ins (f-strings, for one) use `rsi`/`rdi`; an inline-asm
  block that writes `rsi`/`rdi` is undone only when it names them, and one
  that writes `xmm6`–`xmm15` never is (§14). Calls
  between KernRift functions are unaffected. **A C or other foreign caller must
  treat every KernRift function as clobbering rsi, rdi and xmm6–xmm15**, and a
  debugger shows stale values for them in callers' frames. The walk itself
  (RSP, RIP and the registers the records describe) is correct.

**`@naked` on Windows.** A naked function gets an unwind record that describes
no frame, which is true only if its body never moves RSP/SP and never writes the
frame register. On Windows the compiler therefore refuses, with an error at the
construct, any naked body whose own lowering moves the stack pointer or writes
`rbp`/`x29`: calls that pass stack arguments, built-ins that call through the
import table (`write`, `alloc`, `file_*`, …), and other stack-moving operations.
The contract for the asm you write in a naked body is the same: no stack-pointer
or frame-register motion that you do not undo, and RSP at its entry value
wherever the body can fault or call.

- **On arm64 a naked function cannot call anything.** A call overwrites `x30`,
  and saving `x30` first moves SP, so the only describable naked arm64 bodies are
  leaves that keep SP and `x30` intact.
- **`--legacy` `@naked` is refused on Windows** (its lowering spills into the
  caller's frame and cannot be described); build it with the IR backend.
- **A naked `main` is accepted**, but it gets no command-line sequence:
  `cli_argc` is left at the `0xFFFFFFFF` sentinel and `cli_argv` at **0** (not
  the raw command line). `sys_argc()`/`sys_arg()` return 0 for it; call
  `GetCommandLineA` yourself if you need the line. It still runs two static
  stores at entry, which clobber `rax` on x86_64 and `x0`, `x16`, `x17` on arm64.
- In a fat build these refusals fire only when a Windows slice actually ships:
  `--targets=linux-x64` is never refused because of a Windows rule.

**Inline asm on Windows** (any function, naked or not) may not write the frame
register, because the unwind records rely on it:

- x86_64: any write to `rbp`/`ebp`/`bp`/`bpl`, `leave`, `pop rbp`, and an
  `in(x -> rbp)` / `out(rbp -> x)` constraint or a clobber naming `rbp` are
  compile errors.
- arm64: any write to `x29`/`fp`, or to `x18` (the TEB pointer), including a
  load pair and constraints, is a compile error.
- asm given as raw bytes (`"0x…"`) cannot be checked and gets a warning.
- Moving RSP/SP inside asm is allowed: the function then gets a frame pointer,
  which covers it.

## Appendix B. Syscall numbers

`krc`'s builtins lower to real kernel syscalls. The table below is the
number used by each builtin on each supported (OS × arch) target.
Useful when reading `--emit=asm` output, stepping through with a
debugger, or writing portable code that uses `syscall_raw`.

**Process exit.** On every hosted Linux and Android arch, `exit(code)`,
a return from `main` (its implicit exit) and a `--debug` trap (status 1)
end the WHOLE process — `exit_group` — whatever other threads are running.
The same holds inside a `--emit=so` library: its `exit()` ends the host
process, as bionic's and glibc's `exit` do. riscv32 has no `--debug`
traps. `syscall_raw` is never remapped: the number you pass is the syscall
made, so `syscall_raw` with Linux's `exit` number (60 x86_64, 93 arm64 and
riscv32) ends only the calling thread — the threads library relies on it.
Its RESULT is −errno on failure on macOS too, where the kernel itself reports
a positive errno and the carry flag; a trap typed in inline `asm` stays raw.

### Linux x86_64

| Builtin    | nr  | C name          |
|------------|-----|-----------------|
| `write`    | 1   | `write`         |
| `read`     | 0   | `read`          |
| `exit`     | 231 | `exit_group`    |
| `alloc`    | 9   | `mmap`          |
| `dealloc`  | 11  | `munmap`        |
| `file_open`| 2   | `open`          |
| `file_read`| 0   | `read`          |
| `file_write`|1   | `write`         |
| `file_close`|3   | `close`         |
| `time_ns`  | 228 | `clock_gettime` |
| `set_executable` | 90 | `chmod` |

`syscall_raw(nr, a1, a2, a3, a4, a5, a6)` passes `nr` in `rax` and the
arguments in `rdi rsi rdx r10 r8 r9` (standard Linux x86_64 ABI). The
table above covers every `krc` builtin that lowers to a syscall — for
anything else you're calling directly, get the number from the kernel's
own table at
[`arch/x86/entry/syscalls/syscall_64.tbl`](https://github.com/torvalds/linux/blob/master/arch/x86/entry/syscalls/syscall_64.tbl).
Example: `getpid` is syscall 39 — `uint64 pid = syscall_raw(39, 0, 0, 0, 0, 0, 0)`.

### Linux arm64

| Builtin    | nr  |
|------------|-----|
| `write`    | 64  |
| `read`     | 63  |
| `exit`     | 94 (`exit_group`) |
| `alloc`    | 222 (`mmap`)  |
| `dealloc`  | 215 (`munmap`) |
| `file_open`| 56  (`openat`) |
| `time_ns`  | 113 (`clock_gettime`) |
| `set_executable` | 53 (`fchmodat`) |

`syscall_raw` passes nr in `x8` and args in `x0..x5`. Complete numbering
list: Linux kernel
[`include/uapi/asm-generic/unistd.h`](https://github.com/torvalds/linux/blob/master/include/uapi/asm-generic/unistd.h)
(arm64 uses the generic table).

### macOS x86_64

macOS syscall numbers use the high nibble to encode the syscall class
(2 = Unix class). The numbers below are the full 32-bit values passed
in `rax`; arguments go in `rdi rsi rdx rcx r8 r9` like Linux.

| Builtin    | nr          | C name   |
|------------|-------------|----------|
| `exit`     | `0x2000001` | `exit`   |
| `write`    | `0x2000004` | `write`  |
| `read`     | `0x2000003` | `read`   |
| `alloc`    | `0x20000C5` | `mmap`   |
| `time_ns`  | `0x2000074`, then `0x1000059` | `gettimeofday(NULL, NULL, &mach_absolute_time)`, then Mach trap 89 `mach_timebase_info_trap` |

A Mach trap is class 1 (`0x1000000 | n`) and reports failure as a non-zero
`kern_return_t` in `rax`, without the carry flag, so the compiler adds no
errno fix-up after it.

### macOS arm64

On arm64 macOS, the syscall number goes in **`x16`** (not `x8` as on
Linux). Numbers are the plain Darwin numbers, not the class-tagged form.

| Builtin    | nr  |
|------------|-----|
| `exit`     | 1   |
| `write`    | 4   |
| `read`     | 3   |
| `alloc`    | 197 |
| `time_ns`  | 116 (`gettimeofday`), then -89 (Mach trap 89, `mach_timebase_info_trap`) |

A Mach trap's number is negative in `x16` (`movn x16, #88` is -89).

Darwin syscall table (both arches): xnu
[`bsd/kern/syscalls.master`](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/syscalls.master).
On x86_64 macOS, OR the base number with `0x2000000` to form the `rax`
value (e.g. `exit` = `1 | 0x2000000 = 0x2000001`).

### Windows

Windows x86_64 and arm64 do not use direct syscalls — every I/O and
process-control builtin lowers to a call through the binary's Import
Address Table (IAT) against `kernel32.dll`:

| Builtin            | kernel32 import            |
|--------------------|----------------------------|
| `exit`             | `ExitProcess`              |
| `write`            | `GetStdHandle` (fd 0–2) + `WriteFile` |
| `read`             | `GetStdHandle` (fd 0–2) + `ReadFile` (+ `GetLastError` on failure) |
| `alloc`            | `VirtualAlloc`             |
| `dealloc`          | `VirtualFree`              |
| `file_open`        | `CreateFileA`              |
| `file_read`        | `GetStdHandle` (fd 0–2) + `ReadFile` (+ `GetLastError` on failure) |
| `file_write`       | `GetStdHandle` (fd 0–2) + `WriteFile` |
| `file_size`        | `GetStdHandle` (fd 0–2) + `GetFileSizeEx` |
| `file_close`       | `CloseHandle`              |
| `exec_process`     | `CreateProcessA` + `WaitForSingleObject` + `GetExitCodeProcess` + `ExitProcess` |
| `set_executable`   | no-op (Windows has no executable bit) |

`syscall_raw` is **not supported** on Windows — the platform has no
stable syscall numbering. The `--target=windows` PE output uses IAT
imports exclusively. A `syscall_raw` reachable in a Windows build (a
`--target=windows` build, or a Windows slice that a fat build ships) is a
compile error naming its `file:line:col`. One inside the not-taken arm of a
literal `if get_target_os() != 2 { ... }` is never lowered for Windows and
compiles (the `--legacy` backend does not prune such arms and refuses it).

The threads library (`std/thread.kr`, `std/fiber.kr` and `std/sync.kr` on
them) runs on Windows x64 and arm64 through `CreateThread`, one TLS index,
`WaitOnAddress` and OS fibers (the provider W of `std/thread.kr`'s header):

- A program that parks — any `std/sync.kr` primitive, or the pool — needs
  Windows 8 or later (`WaitOnAddress` lives in
  `api-ms-win-core-synch-l1-2-0.dll`).
- Windows allocates every thread's and every fiber's stack: `stack_bytes`
  (2 MiB when 0) is committed, and a caller-provided stack is accepted and not
  used. KernRift emits no stack probes, so only the committed part is safe.
- The library is IR-only on Windows: `--legacy` is refused at `std/ctx.kr`'s
  `@naked` functions (#143).
- `thr_join` gives back all 64 bits of a thread's result, returned or passed
  to `thr_exit(rc)`. The process exit code is 32 bits: when the last thread
  ends through `thr_exit(rc)`, the process ends with the low 32 bits of `rc`,
  and an exit code of 259 (`STILL_ACTIVE`) reads as "still running" to
  anything that asks Windows for it.
- A thread's affinity calls on its own handle (`thr_self()`) act on the
  calling thread, even before `thr_spawn` has returned in the parent.
- If `TlsAlloc` fails, the library runs serially for the whole process
  (`thr_spawn` returns 0, the pool runs every job inline).

## Appendix C. `--emit=obj` section layout

A relocatable object file (`.o` on Linux/macOS, `.obj` on Windows) produced
by `--emit=obj` contains the minimum set of sections the platform linker
needs. No `.rodata`: string literals are placed at the end of `.text` and
referenced PC-relatively. `static` variables live in a writable data section
(`.data`; Mach-O `__DATA,__data`) and are reached through relocations (v2.12.0:
they used to sit in `.text`, so a write faulted, #294 #149 #301); zero-initialised
ones go to the zero-fill section (`.bss`; Mach-O `__DATA,__bss`), with no file
bytes (#401). An object with no zero static has no zero-fill section.

### Linux x86_64 / arm64 (ELF)

| Index | Name              | Type      | Purpose |
|-------|-------------------|-----------|---------|
| 0     | (null)            | NULL      | required by ELF |
| 1     | `.text`           | PROGBITS  | code + string literals |
| 2     | `.data`           | PROGBITS (WA, align 8) | the `static` variables (empty when there are none) |
| 3     | `.symtab`         | SYMTAB    | every `fn` is a symbol; `main` and `@export` functions are `GLOBAL`, others `LOCAL` (riscv32: every function `GLOBAL`); a `LOCAL` section symbol for `.data` when there are statics, and on arm64 for `.text` when a string or `fn_addr` is referenced |
| 4     | `.strtab`         | STRTAB    | symbol name strings |
| 5     | `.shstrtab`       | STRTAB    | section header names |
| 6     | `.note.GNU-stack` | PROGBITS (flags=0) | marks the binary as non-exec-stack so `ld` doesn't warn |
| 7     | `.rela.text`      | RELA      | `extern fn` calls, static references, and arm64 string / `fn_addr` references |

Relocation types for `extern fn` call sites:
- **x86_64**: `R_X86_64_PLT32` (disp32 = -4 addend)
- **arm64**: `R_AARCH64_CALL26` (addend 0)

Relocation types for static references (against the `.data` section symbol,
addend = the static's offset; on arm64 also string literals and `fn_addr`,
against `.text`):
- **x86_64**: `R_X86_64_PC32` (addend = offset - 4)
- **arm64**: `R_AARCH64_ADR_PREL_PG_HI21` on the `adrp`, then
  `R_AARCH64_ADD_ABS_LO12_NC` (`add`) or `R_AARCH64_LDST64_ABS_LO12_NC`
  (`ldr`/`str`)
- **riscv32**: `R_RISCV_PCREL_HI20` on the `auipc`, `R_RISCV_PCREL_LO12_I` on
  the `addi` (against a local label at the `auipc`)

### macOS x86_64 / arm64 (Mach-O)

A `__TEXT,__text` section containing code + string literals and, when there
are statics, a `__DATA,__data` section right after it. Symbol names are
prefixed with an underscore (`_main`, `_write`) as required by the Darwin C
ABI; `_main` and every `@export` function are external. `extern fn` call sites
use relocations `X86_64_RELOC_BRANCH` (x86_64) and `ARM64_RELOC_BRANCH26`
(arm64). Static references use `X86_64_RELOC_SIGNED` (x86_64, against the
section) or `ARM64_RELOC_ADDEND` + `ARM64_RELOC_PAGE21` / `ARM64_RELOC_PAGEOFF12`
(arm64, against the local symbol `ltmp1`, the start of `__data`; a string
literal or `fn_addr` names the function symbol at or before its target plus an
offset, as clang does). The ADDEND is a signed 24-bit field, so a target 4 MiB
or more past that symbol gets its own local label: `_krd<offset>` every 4 MiB
of `__data` that is referenced, `_krt<offset>` at a far `__text` target.

### Windows x86_64 / arm64 (COFF `.obj`)

There is no COFF writer for `--arch=x86`: `--emit=obj` with `--target=windows`
is refused there (an ELF object or a PE32 executable can be built).

A `.text` section, then `.pdata` and `.xdata` (each function's unwind record,
with relocations against `.text`) when the module has any function, then a
writable `.data` section when there are statics, and one COFF symbol table.
No underscore prefix on x86_64. `extern fn` call sites use relocations
`IMAGE_REL_AMD64_REL32` (x86_64) and `IMAGE_REL_ARM64_BRANCH26` (arm64).
Static references use `IMAGE_REL_AMD64_REL32` (x86_64) or
`IMAGE_REL_ARM64_PAGEBASE_REL21` + `PAGEOFFSET_12A` / `PAGEOFFSET_12L` (arm64)
against one STATIC symbol per referenced offset (`$krs…` in `.data`; `$krt…` in
`.text` for arm64 strings and `fn_addr`).

**Linking into a C program:** `main` and every `@export` function are global
symbols. The object's
code does not preserve `rsi`, `rdi` or `xmm6`–`xmm15` (#160), nor does an
inline-asm block that writes them (§14): the C side must
treat a call into it as clobbering them — see the
[Windows notes](#windows-unwind-tables-frames-and-what-they-require-of-you).

### Linking with gcc or clang

```sh
# Linux
krc --emit=obj prog.kr -o prog.o
gcc prog.o -o prog -no-pie

# No more "missing .note.GNU-stack" warning as of v2.6.3 — the compiler
# emits the section by default so linked binaries get a non-executable
# stack.
```

## Appendix D. `.krbo` fat-binary format (v2)

The runtime format for `.krbo` files — directly parseable without any
KernRift toolchain.

**Layout**:
```
offset  size  field
0x00    8     magic:        "KRBOFAT\0"
0x08    4     version:      u32 = 2
0x0C    4     arch_count:   u32 (currently emitted as 8)
0x10    (arch_count × 48)   arch descriptor table
...     compressed slice blobs (per arch)
```

> **Note**: the descriptor reserves `runtime_offset` / `runtime_len`
> for per-arch kr-runner blobs, but the current emitter writes them
> as `0` and the runner ignores them. Decoders should treat those
> fields as informational only.

**Arch descriptor** (48 bytes each, one per slice):
```
offset  size  field
+0x00   4     arch_id:           u32 (see table below)
+0x04   4     compression:       u32 (1 = LZ4 frame, preceded by BCJ filter)
+0x08   8     slice_offset:      u64 (from start of file)
+0x10   8     slice_comp_size:   u64
+0x18   8     slice_uncomp_size: u64
+0x20   8     runtime_offset:    u64 (reserved, emitted as 0)
+0x28   8     runtime_len:       u64 (reserved, emitted as 0)
```

**Arch IDs**:

| id | OS       | arch   |
|----|----------|--------|
| 1  | Linux    | x86_64 |
| 2  | Linux    | arm64  |
| 3  | Windows  | x86_64 |
| 4  | Windows  | arm64  |
| 5  | macOS    | x86_64 |
| 6  | macOS    | arm64  |
| 7  | Android  | arm64  |
| 8  | Android  | x86_64 |

**Decompression**: each slice is LZ4-compressed with a BCJ filter
applied *before* compression. On extraction the runner first LZ4-
decompresses, then runs the matching BCJ filter in reverse to restore
the original call/jmp offsets. BCJ filter selection:
- x86-family arch_ids (1, 3, 5, 8): x86_64 BCJ filter (rewrites `E8`/`E9`
  disp32 offsets to absolute, for better compression).
- arm-family arch_ids (2, 4, 6, 7): AArch64 BCJ filter (rewrites `BL`
  imm26 fields).

Edge case: the x86_64 BCJ filter is a no-op when the slice is shorter
than 5 bytes (the minimum length of an `E8`/`E9` disp32 instruction),
and the arm64 filter is a no-op on slices shorter than 4 bytes. Both
conditions happen only for pathologically tiny test programs and are
safe — there is nothing to rewrite in either direction, so
encode+decode remains a perfect round-trip.

**Minimal Python decoder**:
```python
import struct, lz4.frame

def parse_krbo(path):
    d = open(path, 'rb').read()
    assert d[:8] == b'KRBOFAT\0'
    ver, n = struct.unpack_from('<II', d, 8)
    assert ver == 2
    slices = []
    for i in range(n):
        off = 16 + i * 48
        (arch_id, compression,
         slice_off, comp_sz, uncomp_sz,
         rt_off, rt_len) = struct.unpack_from('<IIQQQQQ', d, off)
        raw_lz4 = d[slice_off:slice_off + comp_sz]
        # NOTE: you still need to reverse the BCJ filter after lz4 decode
        decompressed = lz4.frame.decompress(raw_lz4)
        slices.append((arch_id, decompressed))
    return slices
```

`arch_count` is currently 8 (Linux x86_64, Linux arm64, Windows x86_64,
Windows arm64, macOS x86_64, macOS arm64, Android arm64, Android x86_64).
The descriptor table is fixed-stride so decoders can skip ahead by
`16 + arch_count × 48` to locate the first compressed blob. Future
targets (e.g. FreeBSD) can be added by bumping `arch_count` without
format-version changes.

---

*See the `examples/` directory for runnable programs demonstrating every
feature in this reference.*
