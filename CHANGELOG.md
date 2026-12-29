# Changelog

All notable changes to `kernriftc` are documented in this file.

## Unreleased (threads)

Changes on the freestanding-threads branch; not part of v2.13.0 or of the v2.13.1 notes below.

### Added

**`std/ctx.kr`: execution contexts (freestanding threads, FT-L1).** `ctx_make(stack, bytes, fn, arg,
on_exit)` builds a frame on a caller's stack whose first switch starts `fn(arg)` and hands its
result to `on_exit`; `ctx_switch(save_slot, new_sp)` saves the running context's callee-saved
registers (x86_64 `rbx` `rbp` `r12`-`r15`; arm64 `x19`-`x30` and `d8`-`d15`) and resumes another;
`ctx_tramp` is the frame's first return. Linux, Android and `--target=none`, x86_64 and arm64, IR
only. The core the fiber and thread modules are built on.

**`std/fiber.kr`, `std/thread.kr`, `std/sync.kr`: the threads library core (FT-L1).** Fibers
(`fib_create/yield/switch/exit/run`, caller stacks, no allocation). Threads: `thr_spawn/join/exit/
yield/self/cpu_count/park/wake` -- on Linux and Android raw `clone` + futex threads (join waits on
the CLONE_CHILD_CLEARTID tid word with a shared futex wait, so a stack is reused only after its
thread has left it; identity through `gs` on x86_64 and `tpidr_el0` on arm64, with a gettid slot
table when foreign TLS owns it); on `--target=none` cooperative fibers on the boot CPU
(`thr_bare_config`; every SMP mode records reason 8 until the SMP providers land). Windows and macOS
get the single-threaded fallback until their providers (Windows answers the #439 queries, below). MLRift's `thread_pool_*` API with its
statics: `wid >= tp_n` runs inline, `thread_pool_init(0)` is valid, and `thread_pool_shutdown` waits
for submitted jobs, then joins every worker before freeing anything (MLRift #343). A failed slot-array allocation leaves `tp_n = 0` (jobs run inline); a freed provider stack has its guard page made writable again first, so a user `@builtin_override` allocator may reuse it (if that fails, the stack is leaked rather than returned). Locks in caller
memory: ticket spin, 3-state futex mutex, sequence condvar, semaphore, sense-reversing barrier,
`once`. All IR-only, Linux/Android/bare x86_64 and arm64.

**`std/thread.kr`: P-core/E-core queries and CPU affinity (#439).** `thr_hybrid`, `thr_core_type(cpu)`
(`THR_CORE_UNKNOWN` / `PERF` / `EFF` / `UNIFORM`), `thr_core_count(kind)` and `thr_core_mask(kind, mask,
bytes)` (`THR_CORE_ALL` = every online CPU), `thr_core_type_here`. On Linux and Android the core types
come from sysfs: x86 the hybrid PMU lists (`cpu_core` / `cpu_atom`, both required), else the CPUID
leaf-0x1A type of the running CPU; arm64 `cpu_capacity` (one value UNIFORM, the minimum EFF, the rest
PERF), else MIDR (implementer and part number). The detection runs once, never moves the caller,
and reads the online set from `/sys/devices/system/cpu/online`. Affinity: `thr_set_affinity(h, mask,
bytes)` / `thr_get_affinity` (`h` 0 = the caller, else a live handle), `thr_current_cpu`, and
`thr_spawn_on(fn, arg, stack, bytes, mask, mask_bytes)`, whose new thread applies its own COPY of the
mask before its user function runs (the caller may reuse its buffer at once) and records the outcome
for `thr_affinity_status(h)` (pending until the thread starts; read it before `thr_join`). Errors are
Linux errno numbers, exactly `THR_EINVAL`, `THR_EPERM` and `THR_ENOSYS`. On `--target=none` (B0) there
is one CPU, 0: affinity {0} only, `thr_spawn_on` {0} is a fiber; none of it needs more than ~2.6 KB
of fiber stack. macOS reports UNKNOWN / `THR_ENOSYS` until its provider. IR only, x86_64 and arm64.

**`std/thread.kr` on Windows: core types and the caller's affinity (#439).** The core types come
from `GetLogicalProcessorInformationEx` (each core's EfficiencyClass: one value UNIFORM, the lowest
EFF, the rest PERF), read with the two-call pattern: a first call for the size, then at most three
sized calls if the records grow in between, each into one fresh allocation freed at once (no fixed
size limit; CPUs past 1024 are not mapped). CPU numbers are dense, in record order, over every processor
group. `thr_set_affinity(0, ...)` / `thr_get_affinity(0, ...)` move the calling thread through its
group affinity (a mask over two groups, or any handle until the Windows thread provider, is
`THR_EINVAL`; `GetLastError` 87/5/50 map to `THR_EINVAL`/`THR_EPERM`/`THR_ENOSYS`), `thr_current_cpu`
uses `GetCurrentProcessorNumberEx`, `thr_core_type_here` reads CPUID on x86_64, and `thr_cpu_count()`
is the mapped count (= `thr_core_count(THR_CORE_ALL)`, read from the online set's 16 words) although
only one thread runs until the provider; `thr_spawn_on` returns 0. If the topology call fails, every answer is the no-provider one
(`thr_cpu_count()` 1). Measured natively on a Core Ultra 9 275HX (one processor group): 24 CPUs, 8
PERF + 16 EFF, each agreeing with CPUID on that CPU (24/24), `thr_hybrid` 1; under Wine on a uniform
machine every CPU is UNIFORM. The Windows code has no static of its own and `std/thread.kr` imports
the new declarations-only `std/win32_threads.kr` instead of `std/win32.kr` (whose Winsock statics
the compiler would keep in every image), so a Linux, Android, macOS or `--target=none` image of a
threads program carries no Windows data. Its code grows by the jump each Windows arm leaves behind
when the compiler drops it (5 bytes on x86_64, 4 on arm64) plus a few bytes of register moves around
the folded arms (x86_64 `hybrid_all.kr`: nine jumps, 45 bytes, and two moves, 9); measured (code = entry-point shift, x86_64 / arm64): `tests/threads/hybrid_all.kr`
+54 / +48 bytes, `topo.kr` +33 / +32, `affinity.kr` +26 / +20, `spawn_on.kr` +10 (x86_64),
`noprov.kr` +5 / +4, `pool_hello.kr` and `stress_mutex.kr` byte-identical; the `--target=none`
`bare_all.kr` image +56 / +48 bytes of file; the Android and macOS images of `hybrid_all.kr` keep
their sizes. The Windows images carry the Windows code: `hybrid_all.kr` +6656 bytes (x86_64) and
+5120 (arm64), the #556 gate included. `std/win32.kr` imports `std/win32_threads.kr`, so its
names are declared there as before. IR only, x86_64 and arm64.

**`std/relax.kr`: `spin_relax()`**, the spin-loop hint (`pause` on x86_64, `yield` on arm64) in one
leaf module, so every module of the threads library shares one body.

**arm64 inline asm: `yield` (#333).** The spin-loop hint (`HINT #1`, `D503203F`) is an accepted
mnemonic with the usual exact-parse rules (`"yield x"` is the located trailing-text error, #245); it
was refused as "unrecognized asm instruction" and had to be written as raw hex.

**x86_64 inline asm: `mov r64, [r64]` and `mov [r64], r64` (#342).** A base register and nothing
else between the brackets, 64-bit data registers (`rsp` included, so a context switch can save and
restore its stack pointer through memory); `[rsp]`/`[r12]` take the SIB byte and `[rbp]`/`[r13]`
the explicit zero displacement the hardware needs. A displacement or index, a 32/16/8-bit data
register, an immediate store and text after the operand are located errors (all were "unrecognized
asm instruction"). On Windows `mov rbp, [r]` is still refused as a write of `rbp` (#143) and
`mov [rbp], r` is allowed.

**Windows: thirteen thread imports in the PE import table (FT-K1).** An x86_64 or ARM64 Windows
executable binds ten more kernel32 imports through the IAT -- `CreateThread`, `ExitThread`,
`SwitchToThread`, `TlsAlloc`, `TlsGetValue`, `TlsSetValue`, `ConvertThreadToFiber`, `CreateFiber`,
`SwitchToFiber`, `DeleteFiber` -- and `WaitOnAddress`, `WakeByAddressSingle` and `WakeByAddressAll`
from a fourth DLL, `api-ms-win-core-synch-l1-2-0.dll`. `std/win32_threads.kr` declares the 13 as
`_kr_w32_<Export>` (plain `extern fn CreateThread(...)` works too). The synch DLL is listed only
when the image calls one of its three imports, with or without `--minimal-imports`: that API set
needs Windows 8, so a program that calls none of them keeps loading on Windows 7. On `--legacy` a
call in an arm folded away by a compile-time OS branch still counts, because the arm is emitted
(#430). Every PE keeps its size; the `.idata` bytes and the ws2_32/bcrypt call displacements change
(the IAT moved to +672 in the page) and nothing else does. The page now holds 71 of at most 72
slots: the next import family needs a second `.idata` page.

**`std/thread.kr`, `std/fiber.kr` on Windows x64 and arm64: provider W (FT-L2).** Threads,
fibers, parking and the pool now run on Windows, replacing the single-threaded Windows fallback and
the handle / `thr_spawn_on` limits described above. `thr_spawn` starts a `CreateThread` thread
(on x64 through a `@naked` thunk that moves the parameter from `rcx` to `rdi`; on arm64 the entry
itself), which ends in `ExitThread`; `thr_join` waits on the thread's HANDLE and closes it;
`thr_self` reads one TLS index allocated at `thr_init`; `thr_park` / `thr_wake` use
`WaitOnAddress` / `WakeByAddress*` on the low 32 bits; `thr_yield` is `SwitchToThread`; the pool
runs on worker threads. The affinity calls take a live handle (an exited one is `THR_EINVAL`), and
`thr_spawn_on`'s thread applies its mask copy itself. Fibers are OS fibers (`ConvertThreadToFiber`,
`CreateFiber`, `SwitchToFiber`, `DeleteFiber`) with the same round-robin scheduler. Limits:
- a program that parks (any `std/sync.kr` primitive, or the pool) needs Windows 8 or later;
- Windows allocates every stack: `stack_bytes` (2 MiB when 0) is committed and a caller-provided
  stack is accepted and not used; with no stack probes, only the committed part is safe;
- IR only (`--legacy` is refused at `std/ctx.kr`, #143);
- `thr_join` returns all 64 bits of a result, returned or passed to `thr_exit(rc)`; the process exit
  code is 32 bits: when the last thread ends through `thr_exit(rc)` the process ends with `rc`'s low
  32 bits, and 259 (`STILL_ACTIVE`) there reads as "still running" to anything that asks Windows;
- affinity calls on a thread's own handle act on the calling thread, also before `thr_spawn` has
  returned in the parent;
- with no TLS index (`TlsAlloc` failed) the whole process runs serially;
- Windows arm64 is checked by building and by the decoded shape of the entry, not run (no arm64
  Windows host in the suite).
Every Windows change is an arm that other targets drop, so their behaviour is unchanged; their
code grows by the folded arms (#558). Measured, tip minus base (Linux = file size; Android and
macOS = the compiler's code size), x86_64 / arm64: `pool_hello.kr` +80 / +64 bytes,
`stress_mutex.kr` +72 / +48, `stress_cond.kr` +72 / +56, `spawn_on.kr` +72 / +56, `w32_fiber.kr`
+32 / +24; Android the same; macOS the same on x86_64 and +56 / +56 / +48 / +56 / +24 on arm64. With
the arms removed, every non-Windows image of every `tests/threads` program is byte-identical to the
base's. i386 Windows (id 15): behaviour and import table unchanged; the folded arms cost code
(`pool_hello.kr` +168 bytes, `stress_mutex.kr` +144, `w32_fiber.kr` +72; #558). The Windows images
carry the provider: `pool_hello.kr` 38400 -> 51712 bytes (x64) and 38912 -> 51712 (arm64),
`stress_mutex.kr` +12800 / +12288, `w32_fiber.kr` +512 / +512.

### Fixed — compiler

**`--asm-strict` skips asm that a compile-time OS/arch test removes for the slice (#639).** It checked
every asm string against every architecture of the build, including one inside `if get_arch_id() ==
3 { ... }`, which the backend drops for every other target: `std/thread.kr`'s Windows TEB read (#615)
failed every Linux `--asm-strict` build. A string is now checked for the first wanted slice, in fat
order, whose `if` arms around it survive — the rule the IR prunes by (a literal `==` / `!=` on
`get_target_os()` / `get_arch_id()`, `else` arms and `else if` chains included) — and an error names
that slice. A test of a variable, a ternary, or a `@builtin_override`'d `get_arch_id` is not a guard:
both arms are still checked. A string no wanted slice keeps is not checked.

**Relocatable outputs list only the externs they call (#649).** Every declared `extern fn` was
written as a global undefined symbol by every relocatable writer -- ELF `--emit=obj` (x86_64, arm64,
Android), `--emit=lkm`, Mach-O, COFF, and the i686, arm32 and riscv32 objects -- called or not. `ld`
and `lld` ignore such a symbol, but the kernel module loader resolves every undefined symbol of a
`.ko`, so a module that declared an extern it never called failed to load ("Unknown symbol"). Only
externs a relocation names are written now (for `--emit=lkm` that includes the ones its generated
misc-device and PCI-driver bodies call), with compact symbol indices; every other symbol is
unchanged, and so is every relocation's target.

### Fixed — standard library

**`thr_self` on Windows leaves the last error alone (#615).** It read the thread's handle through
`TlsGetValue`, which sets the calling thread's last error to 0, so `GetLastError` after `thr_self`
read 0. It now reads the TLS slot straight from the TEB (`gs:[0x30]` on x64, `x18` on arm64;
TlsSlots at +0x1480, TlsExpansionSlots at +0x1780), with no API call. The import table is unchanged.

**`std/thread.kr` builds for i386 Windows (#556).** A program that queries core types, affinity
or the CPU count did not build for `--arch=x86 --target=windows` (i386 PE32): the Windows arms
called `_kr_w32_` functions, and the PE32 writer routes none ("extern fn '_kr_w32_GetLastError' is
never defined"). Every Windows arm now also tests `get_arch_id() != 15`, so i386 Windows takes the
no-provider row: `thr_spawn` returns 0 and the pool runs its jobs inline, `thr_cpu_count()` is 1,
the core type is UNKNOWN, the affinity calls return `THR_ENOSYS` and `thr_current_cpu()` all ones;
`thr_exit` ends the process there. Rows build and run a check program and `pool_hello.kr` under
Wine, and check that every Windows arm of thread.kr, fiber.kr and sync.kr carries the test. The
gate adds 192 / 152 bytes of `.text` to the Windows x64 / arm64 images of `hybrid_all.kr` (file
+512 / +0) and leaves every Linux, Android, macOS, bare-metal and 32-bit image byte-identical,
except that a program calling `thr_exit` loses one dropped Windows arm: its Linux x86_64, arm64
and x86 files are 8 bytes smaller, and its Linux arm32, Android and macOS files keep their size
with different bytes. `thr_exit` on i386 Linux still returns (#559).

**`dmb()` on arm32, x86 and riscv32 (#544).** The 32-bit backends had no lowering for it, so once
`heap_bump_init` ended in a `dmb()` (#335, below) `std/heap_bump.kr` no longer compiled for arm32,
x86 or riscv32, as it did before. `dmb()` is now `dmb ish` on arm32, `mfence` on x86 and
`fence rw,rw` on riscv32 (the barriers their atomics already use); rows build heap_bump's hosted
test for each and run it under qemu-user. `dsb()` and `isb()` are still not lowered on those
backends.

**`std/heap_bump.kr` is safe with several CPUs (#335).** `alloc` moved the cursor with a plain
read-modify-write, so two CPUs could be handed the same block (measured with four CPUs under QEMU:
about 10000 of 16384 blocks overlapped, on x86_64 and arm64). It now installs each block with a
compare-and-swap on a snapshot of the cursor and retries when another CPU moved it; the single-CPU
checks and halts are unchanged. With several CPUs halting, the first one's reason and request are
kept. Call `heap_bump_init` on one CPU before starting the others. `heap_bump_next`,
`heap_bump_total` and `heap_bump_fail_reason` are now one-element arrays (the atomics need an
address). On arm64 with the MMU off the SMP claim is QEMU's, as the exclusives are not
architecturally guaranteed on Device memory.

### Changed — bare metal (refusals; rebuild flags if you used these values)

**An x86_64 `--load-addr=` must be a multiple of 8 (#334).** Every static is 8-aligned relative to
the image start (LANGUAGE.md §10), so an image placed off an 8-byte boundary put every static off
its alignment — fatal for an arm64-style exclusive, a split lock for x86 `lock cmpxchg`. The
multiboot stub embeds the address, so this is enforced for `--emit=image` and for
`--emit=fatimage`'s `--load-addr=x86_64:`. It was accepted before (measured: `0x100004` put every
static at an address ≡ 4 mod 8).

**An x86_64 `--stack-top=` must be 16-byte aligned (#352)**, under `--emit=image` (multiboot stub),
`--reset-vector` and `--emit=fatimage`'s `--stack-top=x86_64:`, as on arm64. The stub sets `rsp`
to the value and `call`s the entry function, and the ABI requires `rsp` to be a multiple of 16 at a
call; before this, x86_64 accepted any alignment and the entry function started misaligned. The
check runs after the range and payload checks, so those keep their messages; the lowest accepted
values above the page-table bands are now `0x4010` (stub) and `0x7010` (reset vector).

### Fixed — UEFI applications (x86_64)

**The UEFI entry and callbacks preserve the firmware's nonvolatile registers (#600, #160 stage 1).**
UEFI uses the Microsoft x64 ABI, where `rsi`, `rdi` and `xmm6`-`xmm15` are nonvolatile; KernRift's
own convention treats them as scratch, so an `--emit=uefi --arch=x86_64` entry function (and any
`fn_addr` target firmware calls back) returned to the firmware with them changed. Measured under
OVMF on the previous compiler: every one of four entered functions came back with `rsi` and `rdi`
changed, three of them with `xmm6`-`xmm10` or `xmm6`-`xmm8` as well. In x86_64 UEFI code (an
`--emit=uefi` build and the x86_64 UEFI slice of `--emit=fatimage`) the entry function and every
non-naked `fn_addr` target now push `rsi`/`rdi` with their other saved registers and save
`xmm6`-`xmm15` with `movaps` at the top of their frame (all ten when they call anything or hold an
`asm` block, else the ones they use). Calls between KernRift functions are unchanged, and so is
every other output: Windows, hosted and every other bare-metal image are byte-identical to the
previous compiler's (a fat image's other slices too, unless the larger UEFI slice pushes them past a
4 KiB boundary). Because the saves are aligned `movaps`, code that enters a KernRift function
off the ABI (RSP not 8 mod 16) now faults with #GP at the first such save instead of running on;
`std/idt.kr`'s stubs were fixed for this (#607, below), and LANGUAGE.md states the alignment rule.

### Added — UEFI applications (x86_64)

**`--check-stack-align` (off by default, #160).** In x86_64 UEFI code every non-naked function
starts its body with `test spl, 0x0F; jz +2; ud2`, so a function entered off the ABI stops with
#UD inside itself instead of faulting later below it -- for auditing hand-written entry code
(interrupt stubs, trampolines). On any output with no x86_64 UEFI code the flag changes nothing and
the compiler prints one warning (none under `-w`).

### Changed — standard library (breaking: custom exception handlers)

**`std/idt.kr`: the exception stubs enter the common handler at RSP ≡ 0 (mod 16), and the frame
moved 8 bytes up (#607).** The stubs subtracted `0x100`, which left the handler at RSP ≡ 8, so the
handler's plain `call` entered `idt_report` (or your handler's callee) at RSP ≡ 0 -- off the x86-64
ABI, which wants 8 mod 16 at every function entry, and fatal once a callee saves `xmm` registers
with `movaps` (#160). The stub now subtracts `0x108` (still 16 bytes long), so the handler's `call`
enters its callee at 8 mod 16. **Custom `idt_set_common_handler` handlers must add 8 to every
`[rsp+0x1xx]` offset:** vector `[rsp+0x108]`, error code `+0x110`, RIP `+0x118`, CS `+0x120`,
RFLAGS `+0x128`, RSP `+0x130`, SS `+0x138`. Row `idt_stub_alignment` pins it (a handler's callee
reads its own RSP); `idt_common_handler_hook` reads the moved frame.

### Fixed — tools

**The x86_64 `--emit=asm` listing decodes REX.W `mov` with REX.B or REX.X** (a base, index or
register operand in `r8`–`r15`): `49 8b 04 24`, `mov rax, [r12]`, and the compiler's own `49 89 dd`,
`mov r13, rbx`, were listed with a blank mnemonic.

**`--emit=asm` listed some arm64 instructions wrongly or not at all (#353).** `wfe`, `sev` and
`yield` had a blank mnemonic column. `adds`/`subs` were listed as `add`/`sub` — and with the zero
register as destination, i.e. `cmn`/`cmp`, as `sub sp, …` or not at all; the register form also
listed register 31 as `sp` (it is `xzr` there) and dropped the shift of its last operand, and the
32-bit immediate form listed `wsp` as `wzr`. The bytes were always right; only the listing was wrong.

### Documentation

**Appendix A gives KernRift's real Windows x64 convention (#342).** Calls between KernRift
functions use `rdi rsi rdx rcx r8 r9` with no shadow space under the IR backend and Win64
(`rcx rdx r8 r9`, shadow space) under `--legacy`/`-c`; the table said Win64 for both. It now states
the callback rule: a KernRift function Windows calls on x64 goes through a `@naked` thunk that moves
`rcx` to `rdi`, and never returns to Windows.

**LANGUAGE.md §10 states the static alignment rule (#334).** Every static begins 8-aligned on every
backend and container (measured, and now checked by rows on each); struct fields are packed, so a
`u64` field after a `u8` is not. The `--load-addr`/`--stack-top` messages and `--help` no longer say
x86_64 images "boot at any address" or that the load address is "never embedded".

**LANGUAGE.md §12 "Plain reads in loops" (#336).** Measured and now pinned by rows on x86_64 and
arm64 (IR, `--O0`, `--legacy`): a plain read in a loop is performed on every iteration — nothing
hoists a load. Repeated reads of one scalar static in a straight-line stretch may be merged, and a
call the compiler inlines does not separate them. A plain-read spin terminates, but it orders
nothing: shared words use `atomic_load`.

**The std/ architecture table covers the threads library.** `scripts/std-arch-table.py` compiles
`ctx`, `fiber`, `relax`, `sync` and `thread` as programs that take `fn_addr` of every function they
define, not with `-c`: they are IR-only, and `-c` is legacy codegen, which assembles every
`get_arch_id()` arm. All five compile for x86_64, arm64, arm32 and x86, not for riscv32.

**LANGUAGE.md §14 lists every x86_64 inline-asm form (#333).** The list had 20 of the 57 accepted
forms; `pause`, `mfence`, `lfence`, `sfence`, `rdtsc`, `rdrand`, `syscall`, `sysretq`, `clflush`,
`mov <reg>, cs`, the `gs:` and `[rsp+d]` moves and the rest were accepted but undocumented. A row
now checks the list against the assembler through a declared manifest.

**LANGUAGE.md's UEFI section: nonvolatile registers, the stack-alignment contract, and `call_ptr`
under `--emit=uefi` (#160, #601).** It said `call_ptr(p, 1, 2, 4, 8, 16, 32, 64)` returns 127 "on
x86_64"; under `--emit=uefi` every `call_ptr` is lowered as a firmware call while a KernRift callee
reads `rdi rsi rdx rcx r8 r9`, so a `call_ptr` with arguments into KernRift code, and a firmware
callback into a KernRift function, passes wrong arguments there (#601, unfixed; KernRift's own
`std/fiber.kr`, `std/sync.kr`, `std/thread.kr` pool and `std/pci_core.kr` callback make such calls in
a UEFI build). §14 adds x86_64 UEFI code to the `xmm6`-`xmm15` inline-asm rule.

### Tests / infrastructure

**Boot gate L13 and the DF sync-flood gate (#160).** Seven OVMF rows bring the boot gate to 96
checks: U2 (an in-image thunk calls the entry and three `fn_addr` targets as firmware would and
compares `rbx rbp rsi rdi r12`-`r15` and `xmm6`-`xmm15`), plain and with `--check-stack-align`; L7's
sentinel built with the flag; U3 (the same app through `--emit=fatimage`, its multiboot and arm64
slices pinned to the previous compiler's bytes); U4′ (a function entered at RSP ≡ 0 faults with #GP
at its `movaps`, with the flag #UD at its `ud2`), plain and with the flag; U10 (`std/fiber.kr` under
the flag). `tests/gates/df_syncflood_ovmf.sh` boots `examples/uefi/amd_df_syncflood.kr`'s
not-found, found and write branches against a seeded OVMF variable store
(`tests/fixtures/uefi_seed_amdsetup.kr`), with and without the flag. Suite rows:
`uefi_nv_listing_x64` (U1: the boundaries' saves, read from the image by `tests/helpers/uefi_fnchk.py`,
whose own `uefi_fnchk_selftest` pins it), `uefi_nv_image_unchanged`, `uefi_nv_naked_target` and
`uefi_nv_prepass_diagnostics` (U5-U7 controls) and `check_stack_align_flag` (U8).

**Boot gate L10's x86 SMP subject works without x2APIC; its waits are time-bounded (#617).**
On the Linux ARM64 CI job (ubuntu-24.04-arm, QEMU 8.2.2) both L10 x86 rows printed no HEAPSMP line.
QEMU 8.2's TCG has no x2APIC: it refuses `+x2apic` with a warning, leaves CPUID.1:ECX[21] at 0 and
ignores the EXTD write and the x2APIC MSRs without a #GP. `heap_smp_x86.kr` used x2APIC without
checking CPUID, so no AP started, and its 400M-spin bound took 58-163 s, past the leg's 60 s. The
subject now uses x2APIC only when CPUID reports it, and otherwise starts the APs through the xAPIC
ICR, mapping 0xFEE00000 uncached through a page directory of its own. It prints its CPUID bit and
APIC path, and the gate cross-checks them against the host's expectation from `-cpu` and QEMU's
stderr. A new row, `L_heap_bump_smp_no_overlap_x86_xapic`, boots `-cpu qemu64,-x2apic` on every
QEMU, which brings the gate to 89 checks. Both SMP subjects wait on time deadlines instead of spin
counts: READY 3 s per CPU and ARRIVE 6 s, on CNTVCT_EL0 (arm64) or on a TSC calibrated against
PIT channel 2 as the minimum of 10 one-sided 50 ms rounds (x86), so a failure prints its line within
about 17 s. Under TCG a `pause` loop slows 5-7x once the other CPUs spin, which is why spin counts
could not be sized. The gate also checks each image's end and the subjects' layout constants against
how it boots them, and every L10 row now ends in exactly one PASS or FAIL.

**L10's SMP subjects allocate in 64 lockstep rounds, so the control's planted race no longer
hinges on the image layout and holds up on a loaded host (#631).** Each CPU's 4096 allocations now run as 64 rounds of
64, and no CPU starts a round until every CPU has reached it. With a single start, how often the
control (the pre-S3 allocator) showed an overlap under a loaded host depended on the image layout:
when the allocator's statics shared a 4 KiB page with code the boot CPU was executing, every store
to them took TCG's self-modifying-code slow path. That made each CPU's allocation loop about 3x
longer and the race window wider. Under 2x host oversubscription the old subject overlapped in
11-16 of 25 boots in that layout and in 2/25 once the statics were moved to their own page. #617's
calibration code grew `main`, which moved the statics off that page, and the x86 control's rate
fell to 3/25. That made the 5-boot control row flaky on a busy host. With the rounds it overlapped
in 98 of 100 boots over both layouts and two runs. The arm64 subject gets the same rounds; its control
overlapped in every boot either way. A barrier that misses the 6 s ARRIVE deadline prints
`HEAPSMP FAIL barrier (round <r> in=<k> ms=<n>)`.

## v2.13.1 (unreleased)

### Added

**`krc --timings`: per-phase compile times on stderr.** A table of 23 phases (import, lex, parse, semantic,
infer, typecheck, inline, dce, IR lowering and each optimizer pass, liveness, colouring, emit, write) in ms and
% of the total, then the total. A fat build adds one line per slice and one for compress+wrap; `--emit=fatimage`
and the fat APK print one report per slice. Output files and stdout are unchanged byte for byte, and without the
flag nothing changes at all. Row `timings_flag_stderr_only` (six build kinds with and without the flag, a
misspelt `--timingsx` refused) and a step on each macOS runner; checked natively on Windows x86_64.

**`scripts/compiler-identity.sh`: does a compiler change move any program?** It builds every `.kr` under
`tests/`, `std/`, `examples/` and `benchmarks/` with two compilers on each Linux target. Each pair whose bytes
differ is reported with its rotate-instruction count, and both binaries are run in a bwrap sandbox: no network,
no `/sys`, no GPU device nodes, and a self-test that must pass before anything runs;
`--check-sandbox` shows the self-test refusing simulated leaks (ordinary files bound at the device paths),
and a corpus run does that first. Each target's runner must run a one-line program
BASE builds, inside the sandbox, or its target's pairs are reported
unverified; OUTDIR must be new or empty and may not hold the checkout or `$HOME`. Sources that touch GPU or
PCI hardware are compared but never run. Sources neither compiler builds are retried with `--freestanding`; the
summary says how many were rescued and how many are not covered. It exits non-zero when a run differs or only one
compiler builds a source. Used for #711; the suite does not run it.

**Inline asm: CRC32C instructions, x86_64 `crc32` and arm64 `crc32cb` / `crc32cx`.** `crc32 r64, r8`
(`F2 REX.W 0F 38 F0 /r`) and `crc32 r64, r64` (`F2 REX.W 0F 38 F1 /r`) take the 8-bit names `al`..`dil`,
`r8b`..`r15b` for the byte form; `ah`..`bh` (unencodable beside REX), 32/16-bit registers and memory operands
are refused, located. arm64 `crc32cb wD, wN, wM` (`0x1AC05000`) and `crc32cx wD, wN, xM` (`0x9AC05C00`) are
width-checked in every field, and `--emit=asm` names every form. ApexRift needs them for its filesystem block
checksums. Eight new suite rows (5643 tests): every form byte-compared against llvm-mc on the IR path and
`--legacy` (27 x86, 16 arm64; the x86 twin written from llvm-mc's bytes at run time by `tests/helpers/x86_asm_llvm_twin.py`; `a64_asm_reference.py`
now passes `-mattr=+crc`), the refusals, the wrong-architecture hint, and the standard check value
CRC32C("123456789") = `0xE3069283` computed by each instruction pair through `in()`/`out()` on both arches, and
the listing text (`crc32_listing_names_forms`).

**Six kernel32 imports for threads (kr-w32-affinity-imports).** `GetCurrentThread`,
`GetLogicalProcessorInformationEx`, `SetThreadGroupAffinity`, `GetThreadGroupAffinity`,
`GetCurrentProcessorNumberEx` and `GetActiveProcessorCount` are built-in PE imports on x86_64 and arm64, IR and
`--legacy` (callable as `extern fn <Export>`, and declared in std/win32.kr as `_kr_w32_<Export>`); the threads
library's Windows arms (#439, FT-K1) use them. Hint/name entries are now 40 bytes, so an import name may have up to
37 characters (`GetLogicalProcessorInformationEx` has 32), and every PE's import table is checked at emit time (each
DLL's run of slots contiguous and closed by its terminator, and every `IAT_<Export>` constant naming its own slot).
Every PE image therefore changes byte for byte against an older compiler's, with no change in behaviour: the whole
.idata page, and every IAT reference in the code -- a kernel32 reference moves +48 bytes (the IAT region starts
6 slots later), a ws2_32 / bcrypt reference +96 (those slots also shift by 6). `--minimal-imports` is unaffected:
the six are kernel32 imports.

### Changed — compiler performance (output unchanged)

Five changes from the kr-fatpar branch, re-derived on main. None changes any output: each was checked against
the previous main over 745 files x 12 targets x {executable, `--emit=asm`, `--emit=ir`} (26820 builds) plus the
compiler's own listings, a fat self-compile and 40 fat builds, with 0 differences in exit status, output,
stdout or stderr. Self-compile of `build/krc.kr`, best of 5, previous main -> now, both measured in one session
on the same box: x86_64 1.02 s -> 0.52 s (`--legacy` 0.87 s -> 0.33 s), arm64 1.03 s -> 0.52 s, fat 6.62 s ->
3.39 s, `--emit=asm` 6.60 s -> 0.62 s; max RSS 62.9 -> 75.9 MB single-target, 110 -> 163 MB fat (+49%, most of
it the arena), 185 -> 44 MB for `--legacy`.

- **Interned tokens and O(1) function lookup.** Identifier tokens are interned, so name compares are integer
  compares, and function lookup is a hash, not a scan.
- **IR dead-code elimination by table.** DCE reads three 256-entry opcode tables built from the predicates
  (side effect, src2 is a vreg, imm is a vreg) instead of calling them per instruction, and its function map
  is a hash.
- **Buffered listings and IR dumps.** `--emit=asm` and `--emit=ir` write through one 64 KiB buffer
  (`bwrite`), flushed before any raw write, before exit and before a file is closed (row
  `bwrite_no_raw_write_reachable`; listing order row `asm_listing_order`).
- **Buffered diagnostics.** The diagnostic report goes through the same buffer, flushed when each report
  entry point returns: a self-compile's warnings used to take about 2000 writes to stderr, now one.
- **An arena for small compiler allocations.** `cg_alloc` serves requests up to 1 MiB from 16 MiB slabs;
  `cg_dealloc` leaves arena blocks in place. The slab registry doubles from 1 entry, so a fat self-compile's 4
  slabs grow it twice (rows `cg_dealloc_is_the_only_dealloc`, `cg_arena_registry_grows`).

### Fixed — debug information (`-g`)

gdb now works by source line on `-g` builds: `break file.kr:N` (in imported files too), `next`, `step` and `list`,
and `break fn` stops on the body's first statement. Every `-g` build of the test corpus passes `llvm-dwarfdump
--verify`, and readelf reads its line table without a warning. Programs built without `-g` do not change by one byte.
What still does not work is listed in docs/DEBUGGING.md: no location lists (#804), wrong slots for some `--legacy`
parameters (#803), no CFI, every variable typed `u64`. Each fix was checked
against the previous commit over 745 files x 12 targets plus a `-g` leg on x86_64 and arm64, every changed byte
accounted for. One row per fix.

- **Backward line steps decode (#693a).** `emit_sleb128` shifted logically, so a negative `DW_LNS_advance_line` became
  a 10-byte LEB of a huge number; readelf ("read LEB value is too large") and llvm-dwarfdump dropped the rest of the
  table. krc's own `-g` build had 5504 of them. Row `dwarf_sleb128_negative_advance`.
- **The file table has entries 0 and 1 (#693b).** Rows and `DW_AT_decl_file` used file 1 of a one-entry table, so
  every row was `<corrupt>` to readelf. Row `dwarf_line_file_index_valid`; `debug_line_valid` now fails on any
  readelf or llvm-dwarfdump complaint.
- **Lines are per file (#118).** Line numbers counted from the start of the import-concatenated buffer and every row
  named the primary file: `tests/fixtures/time_basic.kr`'s `main`, on its line 12, was at line 513. Each imported file
  is now its own file-table entry with its own lines, and files are named by the path krc opened. Row
  `dwarf_per_file_lines`.
- **`break fn` stops at the body (#788).** The `prologue_end` flag went to whichever block was laid out after the
  entry, often the return block, so `break fn` never fired on the call. It is now the body's first row, after the
  parameter loads, on all four backends. Row `dwarf_prologue_end_at_body_entry`.
- **Register numbers are DWARF numbers (#790).** Register locations used the hardware encoding: on x86_64 a variable
  in `rsi`/`rdi`/`rbp` was described as `rbp`/`rsp`/`rdi`, and an `f64` in an xmm register (or arm64 `d8`-`d15`) as a
  stack slot or an x-register. Row `dwarf_var_register_numbers`.
- **No row reads a node index as a token (#791).** `loop`, `for`, `unsafe`/`volatile` pointer accesses and inlined
  conversions left no token, and the fallback read a body node index or an access size as one, mapping code to
  another function's or file's line. Row `dwarf_desugar_lines`.
- **Parameters are `DW_TAG_formal_parameter` (#797).** gdb's `info args` said "No arguments." Row
  `dwarf_formal_parameters`.
- **An expression statement has a line on the IR path (#799).** A bare call on its own line (`f(x)`) had no row, so
  `break file:N` on it could not resolve and stepping skipped it. A side effect: the `@naked`-on-Windows error now
  points at the rejected statement, not at the function name. Row `dwarf_call_statement_lines`.
- **No limit on variables (#800).** Variables past the 4096th had no DIEs (krc's own `-g` build: 4096 of 8802). The
  table grows, and the footer groups variables by function instead of scanning them all per function, which
  brings a 3000-function `-g` build from 2.14 s to 0.36 s. Row `dwarf_many_variables`.
- **Lines past 65535 (#693c, closes #376).** Lines were stored as 16 bits and `DW_AT_decl_line` was `data2`, so
  line 70001 was described as 4465. Row `dwarf_line_over_65535`.
- **No limit on line rows (#354).** Rows past the 65536th were dropped, so the last functions of a large program
  (krc's own `-g` build) had no line information. Row `dwarf_line_table_grows`.
- **The last function ends at the end of the code (#787, #789).** Its symbol had `st_size` 0, its `DW_AT_high_pc`
  ran over the strings and statics after the code, and the line sequence ended at its last row instead of its end.
  Row `dwarf_code_end`.

### Fixed

**`--emit=lkm`: static variables and device-mode calls keep their relocations (#805).** `.rela.text` was written
only when the module's own code made an extern call, but it also holds every static-variable reference and the
misc-device / PCI-driver init and cleanup calls. A module with a static, or a device mode, and no extern call
loaded with those fields still 0: a static's load read code bytes, its store wrote into `.text`, and
`misc_register` was called through displacement 0. `tests/helpers/lkm_check.py` now checks every `.rela.text`
entry (inside `.text`, on a RIP-relative or call field, the device-mode entries present); with it, two existing
suite modules turned out to be built without their relocations. Row `lkm_relocs_without_extern_call_x86_64`.

**`--emit=lkm`: PCI-driver mode without misc-device mode is refused (#811).** The registration calls live in the
generated misc-device init/cleanup bodies, so a PCI-only module never registered its driver, and (with #805
fixed) carried six relocations aimed past the end of `.text`. docs/LKM.md already required both; krc now says
so: `@module_register_pci_driver requires @module_register_misc_device`.

**`std/sha256.kr` allocates nothing and shares nothing (#806).** `sha256_hash` took an unchecked `alloc()` for its
context on every call, and the round-constant table one more; a refused allocation was then written through at
address 0. The table was also filled once behind a first-use flag with no ordering, so on arm64 two threads
hashing for the first time at once could read it half-filled. The context is now on the stack, and each block
fills its own table on the stack. The compiler hashes every Mach-O signature page and signs APKs with it; its
output does not change (APK outputs byte-identical over 2485 builds), with no measurable change in hashing speed. Row
`sha256_no_alloc` (alloc overridden to return 0: two FIPS digests, no fault; no static besides the context size).

**An inlined call keeps the parameter's and the result's declared type (#670, #683).** The inliner replaces
a call of a small function (`fn hi(u64 x) -> u64 { return x >> 32 }`) with the function's expression, and
the copy used to compute with the argument's type instead of the parameter's. On x86_64 and arm64 an `int32 n
= -1` passed to `hi` shifted arithmetically (18446744073709551615 instead of the call's 4294967295), and the
same went for `<`, `/`, `%` and every other signedness-directed operation, for a declared result type, for an
alias parameter and for a type parameter; a float argument stayed a float (`2.500000` where the call gives its
bits); a bool or char argument or result printed `true` / `A` where the call prints 1 / 65 (#683); and
`sh(64, c)` with an `i64 c` warned about a shift `sh` does not make. Every 64-bit back end was affected, the
IR path and `--legacy` -- and so are default `--emit=obj` / `-c` and `--emit=lkm` builds, which use the
legacy code generators. On the 32-bit targets (#451 already converted widths there) a type parameter now
takes one word, inlined or called, and the bool/char hint is gone too. The copy now converts where the call
does: each substituted argument, body local and result gets an IntCoerce node on every target; on a 64-bit
one it carries only the declared signedness, and it is left out where it provably changes nothing (an
unsigned literal, a variable declared with the same signedness, a comparison into an unsigned parameter), so
legacy builds stay byte-identical wherever nothing changes (the compiler's own source, and every
`--emit=lkm` build we have, compile to the same bytes as before). A variable an `asm` block writes through
`out()` keeps its wrapper, because the IR rebinds such a variable unsigned whatever its declaration (#699).
Callers that store through an index or a field (`a[i] = v`, `a[i] += v`, `p.f = v`) are covered like any
other, and so are `for` variables, destructured and `->`-bound names passed through a type parameter, and a
result the inliner could not prove scalar (a `for` variable returned through `fst<T>` compared signed,
unlike the call). The bool/char change also makes a program that passes a bool to an inlined function build on riscv32,
where printing the bool failed with "IR op 124 not yet implemented" (#684 remains for a bool printed
directly). Folded in: the IntCoerce clone case from Pantelis23's 9c052a11. Unchanged by this fix, as through
a call: 64-bit targets do not narrow 8/16/32-bit parameters (#210), and an alias is unsigned on a 64-bit
target (#516). Also unchanged, but NOT as through a call: a struct passed to an integer or type parameter, or
returned through an integer result, stays as the inliner left it before -- `same(s, t)` with two structs
compares their first eightbytes inlined, while the call compares their addresses (#690, #696). Open: #685
(should `-> bool` print `true`?), #687 (a `for` variable is signed in the IR, unsigned under `--legacy`),
#688 (a `--legacy` call of a float argument into an integer parameter) and #689 (an integer argument to an
`f64` parameter is not refused). Seven new suite rows (5658 tests), with programs in
`tests/fixtures/inline_types/`, and a type-parameter column in `tests/32bit_inline.sh` (without the `rot`
shape, whose body declares a local of the type parameter, which the compiler refuses: #700).

**The 32-bit rotate rewrite: wrong results on x86_64 and arm64, an optimizer-dependent answer, and an
xtensa build failure (#711, #714, #715).** The IR optimizer turns `((x >> n) & 0xFFFFFFFF) | ((x << (32 - n)) &
0xFFFFFFFF)` into one 32-bit rotate. It never checked that x fits in 32 bits: x86_64 and arm64 rotate x's low
half, while the source's `x >> n` also brings x's bits 32..31+n down, so `x = 0x1E1E1E1EE, n = 4` printed
3994951198 instead of 4263386654 (`--legacy` and `--O0` were right) (#711). Nor did it bound n: for n > 32,
`32 - n` is a negative count (undefined), and the rewrite made the result depend on the optimizer on x86_64,
arm64 and arm32 (#714). Xtensa has no rotate lowering, so any program with the idiom failed to build with
"IR op 137 not yet implemented" (#715). The rewrite now needs x proven 32-bit (on x86_64 and arm64 the
optimizer's existing 32-bit-clean flag; on riscv32, arm32 and x86 every value is a 32-bit register) and, on
x86_64, arm64 and arm32, n proven <= 32 (a constant, or `n & c` with c <= 32); x86 and riscv32 take shift
counts mod 32 exactly as their rotate does. It also accepts the bare-SHR form `(x >> n) | ((x << (32 - n)) &
0xFFFFFFFF)` when x is proven 32-bit, which is exact and is what code that masks x first looks like. It no
longer runs on xtensa. Cost: a rotate over a value the optimizer cannot prove 32-bit (a loop-carried variable,
a parameter) is no longer one instruction on x86_64/arm64, nor is a rotate by an unbounded count on
x86_64, arm64 and arm32 (benchmarks/sha256.kr: about 20% slower on x86_64, same digest).
`docs/UNDEFINED_BEHAVIOR.md` says the rewrite does not change results for n > 32. 66 new suite rows (5844 tests): fixtures in `tests/fixtures/rot711/`, each built with and
without `--O0` on x86_64, arm64, arm32, x86 and riscv32 and required to print the same (and the correct value
where the input is defined); `tests/helpers/ror_sites.py` counts rotate instructions to check the rewrite
still fires where it is sound and not where it is not; xtensa builds the idiom with and without `--O0`.

**`--emit=lkm`: two heap overflows in the .ko writer (#692).** The `.strtab` buffer was sized for
`init_module`, `cleanup_module` and `__this_module` only, while a misc-device module also writes
`_lkm_miscdev` / `_lkm_fops` / `_lkm_name_str`, a PCI module `_lkm_pci_drv` / `_lkm_pci_name`, and a module
calling `alloc()` / `dealloc()` `__kmalloc_noprof` / `kfree` (up to 87 bytes past the reservation's slack). The
`.modinfo` buffer was a fixed 1024 bytes for user strings of any length: a 4100-character
`@module_description` wrote into the module's `.text`, exit 0. On Linux each buffer is its own page-rounded
mapping, so an overrun inside the last page changed nothing; one that crossed it rewrote the neighbouring
buffer: the struct module in `.gnu.linkonce.this_module` (or, under the bottom-up mmap layout, the symbol
name offsets) and the saved code. Both buffers are now sized from what is written into them, every name and
key=value included, and the writer stops with an internal error if either is ever outgrown. Output is
byte-identical for every module that did not overflow. The vermagic scratch buffer also gets room for its
36-byte suffix. The strtab sizing for the misc and PCI names and the `x86_win_rbp_scan.py` fix below are
the user's (kr-fatpar 427b3aa7).

**`@module_name` longer than 55 bytes is refused (#698).** `struct module.name` is `char[56]`, so the
name was cut to 55 bytes there but written whole to `.modinfo` `name=`. It is now an error located at the
string.

**`-c` on riscv32, arm32 and x86: unbounded `.strtab` buffer (#697).** The three 32-bit ELF object
writers built `.strtab` in a fixed buffer (8 KB on riscv32, 16 KB on arm32 and x86) with no bound, so a
unit whose function and extern names passed it wrote name bytes over the neighbouring buffer: 300 functions
with 100-character names put names into the object's `.text` (exit 0), or crashed the compiler under the
bottom-up mmap layout. The buffer is now sized from the names, as the 64-bit writers' is, and each writer
stops with an internal error if it is ever outgrown; the ELF64, Mach-O and COFF writers get the same check.
Output is byte-identical for every unit that did not overflow.

**`-g`: the debug `.symtab`/`.strtab` footer overflowed (#709).** It kept the name offsets in a 512-entry
stack array (a unit with more than 512 functions crashed the compiler) and the names in `fn_count * 64 + 64`
bytes (longer names ran past it). Both are now sized from the functions, with the same internal-error bound.

**Mach-O `-c`: `.strtab` was sized 3 bytes short (#712).** The writer adds `ltmp0`, `ltmp1` and `ltmp2`
(18 bytes with their NULs) and the size left them out, so every Mach-O object wrote 3 bytes past the
reservation's slack. The overrun stayed in the buffer's last page and the output was right; the size now
counts them.

**`@module_*` and `@section` strings are decoded like string literals (#701).** Their escapes were written
as they appear in the source: `@module_license("G\x50L")` gave `license=G\x50L` (not GPL to the kernel),
`@section(".text.a\x62c")` the listing line `.section .text.a\x62c`. Every `@module_*` string (license,
author, description, name, misc device, PCI driver) and `@section` name is now decoded, and #698's 55-byte
limit counts the decoded bytes, the bytes written. A NUL (`\0`, `\x00`) in a `@module_*` string is refused
at the string (`.modinfo` entries and the struct module and device name strings end at the first NUL), and so is a NUL, line feed or
carriage return in a `@section` name (it is written on one line of the listing).

**`@section` past the 1024th was dropped (#710).** The table of function sections held 1024 entries and
ignored every later `@section` without a word, so the listing lost those functions' `.section` lines. It
grows now. `parser_init` now resets it for every parse. Only the default fat build reset it per slice before;
`--emit=fatimage` and the fat APK build compile once per slice with no reset, so their tables held every
`@section` function once per slice (harmless, since lookups found the first copy). `fn_section_set` now stops
with an internal error if an entry arrives out of source order -- what a parse without the reset produces.

**`--emit=so`: an import past the 256th is a hard error (#713).** The import table skipped imports past
256 without a word. That cannot happen today (externs are capped at 256), so it is now an internal error
rather than a silent skip.

**macOS `time_ns()` passes gettimeofday's third argument (#618).** Darwin's gettimeofday is `(tp, tzp, uint64_t
*mach_absolute_time)` and XNU writes the third pointer when it is non-NULL. Every macOS `time_ns()` -- IR and
`--legacy`, x86_64 and arm64, so `-c` objects too -- zeroed only the first two, leaving rdx / x2 holding whatever the
previous call put there: real XNU then wrote 8 bytes of mach_absolute_time through it (or returned EFAULT, ignored),
and iDroid's ikernel faulted on it. The third argument is now 0, the timeval is zeroed before the call, a failed call
returns 0 instead of whatever the timeval holds, and on arm64 tv_usec (an int32 followed by 4 padding bytes) is read
with a 32-bit load. Witnesses: the `macos_time_ns_*` rows (tests/helpers/macho_time_ns.py decodes the sequence, with
in-place mutants) and `mac_time_ns_*` on real macOS (tests/macos_errno/gtod.kr: arg 3 points at a sentinel that the
old code let the kernel overwrite).

**A called Windows import on `--arch=x86` is refused at its declaration.** A 32-bit PE binds no `extern fn`, but an
extern with the name of a built-in PE import (`send`, `WriteFile`, ...) was treated as bound and ended in `error: x86:
undefined function call` (or `fn_addr target not found`), with no location and no name. It now gets the usual
diagnostic at the `extern fn` line, as any other undefined extern does.

**Inline-asm registers on `--arch=x86` and `--arch=arm32` (#503, #550, #551).** An unknown constraint register on
either arch was refused with the x86_64 list (`(want rax rcx rdx rbx rbp rsi rdi r8-r15)`, on x86 even for `rax`). Each
now lists its own names, `(want eax ecx edx ebx esi edi` on x86 and `(want r0-r12, r14 or fp/ip/lr` on arm32, with a
hint: a 64-bit name or an r8-r15 sub-register does not exist on 32-bit x86, `ax`/`al` are 16/8-bit names, `xmm0` and
arm32's `s0`/`d1`/`q2` are not integer registers. x86 `ebp` and arm32 `pc`/`r15` were accepted, and the program then
crashed: x86 reads a function's locals through `ebp`, and writing `pc` is a jump. Both are refused at the register:
`the frame pointer ('ebp') cannot be an inline-asm in()/out()/clobbers() register on x86: ...` and `the program
counter ('pc') cannot be ... on arm32: writing it is a jump`.

**xtensa objects, listings and kernel modules are refused up front (#497, #553).** `--arch=xtensa -c` (or
`--emit=obj`) and `--emit=asm` failed by accident: `undefined function 'static'` (the file's first token, when the
file had a static, a string or an `fn_addr`), `xtensa fixup resolution not yet implemented`, or an IR-op message; and
`krc check` said OK. krc has no xtensa object writer and no xtensa disassembler, and now says so before compiling:
`error: -c has no xtensa form: objects are not supported on xtensa. Use --arch=xtensa --freestanding (lx60 boot ELF)
or --target=esp32 (esp-image) instead` and `error: --emit=asm has no xtensa form: krc has no xtensa disassembler.
...`. The `--targets=`, `--target=esp32`, `-g` and target-pair refusals keep their own messages.

**The `--emit=lkm` refusal names the arch (#552).** A kernel module is built for x86_64 only. arm64, arm32 and x86 were
refused with `krc: --emit=lkm currently supports x86_64 only` (no `error:`, arch not named), riscv32 and xtensa with
not-implemented messages. All now get `error: --emit=lkm has no <arch> form: a loadable kernel module (.ko) is built
for x86_64 only. Use --arch=x86_64 --target=linux (or android)` (xtensa before compiling, the others after it, so a
code error still comes first).

**A single-arch `.so` or `.apk` for macOS or Windows is refused (#469).** `--emit=so` and `--emit=apk` with
`--target=windows` or `--target=macos` built an ELF shared library with that OS's code paths in it, which neither that
OS nor Linux/Android can run (the x86_64 one crashed when Linux loaded it). They are now refused, also by `krc check`:
`error: --emit=so conflicts with --target=windows: an ELF shared library (.so) loads only on Linux or Android. ...`
(for apk: `an APK installs only on Android`). `--target=none` and fat APKs (`--apk-fat*`, whose slices are Android
whatever `--target=` says) build as before. On riscv32 and xtensa, which have no `.so` writer, the refusal now names
the flag that was typed (`error: --emit=apk supports x86_64, arm64, arm32 and x86 only`; it said `--emit=so` for an
APK) and comes before compiling, so `krc check` reports it too.

**Undefined functions are located on every arch (#460, #554).** On x86 and arm32 a call to an undefined function gave
`error: x86: undefined function call` (or `arm32:`), with no location and no name. It now gets the same diagnostic as
every other backend: `file.kr:4:16: error: undefined function 'helpr'; did you mean 'helper'?` with the source line.
`fn_addr("name")` of an undefined function names it on every arch (`error: fn_addr: undefined function 'name'`;
x86/arm32 said `fn_addr target not found`, xtensa gave no name). `--emit=asm` of a call to a declared `extern fn` on
x86, arm32 and riscv32 stopped with `undefined function`; the listing now shows the call as the `-c` object holds it.

**Line citations outside IR_REFERENCE.md are checked (#445).** `scripts/gen-ir-reference-citations.py` also
fingerprints and shape-checks the `src/` line citations of the other docs and of `tests/run_tests.sh` comments. The
wrong ones it found or that were reported are fixed (two in IR_REFERENCE.md, two in LANGUAGE.md, eight run_tests.sh comments).

**`read_line` and `scan_int` stop at end of input (#637, #644, #645, #655).** Both ignored what `file_read`
returned: at end of input `read_line` stored the previous byte again until `max_len` (`"ab"` came back 16 bytes
long), and `scan_int` after a line parsed stale bytes. They now stop on 0 or an errno. `read_line` returns 0 when
`max_len + 1` wraps or `alloc` returns 0 (it stored the terminator through address 0); `scan_int`'s buffer is a
stack `u8[65]`, so it no longer allocates (or leaks). `read_line` drops one CR when it is the last byte before LF
or end of input; `scan_int` reads through LF, so a CRLF line leaves nothing for the next read. docs/STDLIB.md
states the rules and `scan_int`'s 64-byte limit (#660). Rows `io_read_line_eof_cr_*` and
`io_read_line_alloc0_returns_0_*` on x86_64 and arm64 (IR and `--legacy`), arm32, x86, riscv32 and Windows x86_64
under Wine.

**The B-tree tutorial's pager uses each OS's syscall numbers (#650).** `examples/tutorial-btree/pager.kr` used the
arm64 Linux numbers when `get_arch_id() == 2` and the x86_64 ones otherwise, so the macOS slices made Linux calls and
Android arm64 used x86_64 numbers (its open failed). It now has macOS, arm64 Linux/Android and x86_64 Linux/Android
numbers, and on any other target `db_open` prints "pager: no syscall numbers for this target" and returns 0.
docs/tutorial-btree.md shows the same code. Rows `tutorial_btree_runs_{linux_arm64,android_arm64,android_x86_64}`
and `tutorial_btree_refuses_arm32`.

**Syscall-number tables stop on a number they have no entry for (#620, #646).** The compiler's five tables
(`ir_x86_syscall_nr`, `ir_a64_syscall_nr`, `ir_x86_32_syscall_nr`, `ir_arm32_syscall_nr`, `ir_rv32_syscall_nr`)
passed an unknown number through unchanged -- on macOS with the class bit added, so Linux numbers became other Darwin
syscalls; the macOS arms also mapped 228 to Darwin 228 (fgetattrlist) and 257 (openat) to open with the arguments
shifted. Those entries, abstract 15 (the arm64 macOS chmod now asks for 90 like every other caller) and the 32-bit
entries no caller passes are gone, the comments say 90 is chmod, and a missing number is "internal error: <table> has
no <OS> number for Linux syscall <n>". No program's output changes: old and new krc give byte-identical files (or the
same refusal) for the corpus, gtod.kr, std_together.kr and krc.kr on every target, IR and `--legacy`. Hidden test
switch, not in `--help`: `--selftest-syscall-nr` (every caller number through every table and OS, compared with
`tests/data/syscall_nr_selftest.txt`) and `--selftest-syscall-nr=<table>:<os>:<nr>` (one number; an unmapped one
exits 1 with the internal error).

**`--emit=ir` names both targets of a `br_cond` and the callee of a `call`.** A `br_cond` line showed only the
block taken when the condition is non-zero; the other one (the block's `succ0`) was not printed, so a dump could not
say where an `if` without an `else` went. It is now `br_cond vC, bbT, bbE`. A `call` printed only the callee's token
index (`call @62`); it is now `call @62 nr_x`. Row `ir_dump_names_both_targets_and_callee`
(tests/fixtures/ir_dump_cfg.kr). docs/IR_REFERENCE.md and docs/DEBUGGING.md show the new lines.

**`time_ns()` on macOS is monotonic (#621).** It was `gettimeofday`, a wall clock that jumps when the clock is set.
It is now `mach_absolute_time` scaled by the timebase, on all four backends (IR and `--legacy`, x86_64 and arm64), with
two raw traps: `gettimeofday(NULL, NULL, &mabs)`, which writes `mach_absolute_time` through its third argument, and
Mach trap 89 `mach_timebase_info_trap` (no errno fix-up after it: Mach traps have no carry convention). The result is
`(mabs / denom) * numer + ((mabs % denom) * numer) / denom`, unsigned, so it cannot overflow before the true value
does. It returns 0 when either trap fails or the denominator is 0, and on kernels before macOS 10.12, which do not
report `mach_absolute_time`. One helper per arch emits the arithmetic (`emit_x86_darwin_ticks_to_ns`,
`emit_a64_darwin_ticks_to_ns`). Hidden test switch, not in `--help`: `--test-darwin-ticks-to-ns` (refused without
`KRC_TEST__DARWIN_TICKS=1`) makes `__kr_darwin_ticks_to_ns(ticks, numer, denom)` a builtin that runs exactly that helper,
on x86_64 and arm64 only (elsewhere a located error). Rows: `macos_time_ns_*` (tests/helpers/macho_time_ns.py, rewritten,
decodes every field of the sequence; 12 mutants, each red in its own field; selftest 105), `macos_ticks_to_ns_*`
(tests/fixtures/darwin_ticks_to_ns.kr on Linux, natively and under qemu, against Python's exact integers, with a
spilled-operand case; refusals; the env gate) and `macos_time_ns_helper_link_*` (the fixture's helper bytes are the bytes
at every macOS site). tests/macos_errno/gtod.kr now checks on a real Mac that time_ns is non-zero, does not go back, and
moves within 10% of the wall clock over a 200 ms `select()` sleep.

**`std/time.kr` sleeps on macOS and on 32-bit Linux, and resumes after a signal (#619, #641, #642).** `time_now()`
passed Linux's `clock_gettime` number, and the sleeps Linux's `nanosleep`, on every target. On macOS 228 is another
call (arm64: `time_now()` was always 0; x86_64: the process died with SIGSYS) and 35 is not a sleep, so sleeps
returned at once; on Linux arm32 and x86, and on Android arm32, 35 is not a sleep either. `time_now()` is now the
`time_ns()` builtin on every target. A sleep makes one OS call per pass and then asks the clock what is left, so a
sleep cut short by a signal sleeps the rest (#642; it used to return early). The call per target: `nanosleep` on
Linux/Android x86_64 and arm64; `clock_nanosleep_time64` on Linux arm32 and x86, falling back to `nanosleep` on
`ENOSYS` (kernels before 5.1) or `EPERM` (a seccomp filter that does not know it); `clock_nanosleep` on Android arm32
(no fallback: a call outside Android's seccomp filter kills the app); `select` with a timeout in microseconds, rounded
up, on macOS. A sleep that can't sleep returns early: when the call fails with anything but `EINTR`, the sleep returns
at once instead of spinning, so on hosted riscv32, which has no sleep call yet (#462), every sleep returns at once. If
the clock reads 0 or goes backwards, the sleep makes one full-length call and stops. `time_sleep_ms` of a count whose
nanoseconds do not fit in 64 bits sleeps 2^64-1 ns instead of a wrapped count. docs/STDLIB.md describes the calls and
both early-return cases. Rows: `time_monotonic_and_sleep_{arm32,x86}` (IR and `--legacy`), `time_sleep_5s_{x86,arm32}`,
`time_sleep_next_*` (tests/fixtures/time_sleep_next.kr: the loop's two decisions on x86_64, arm64, arm32, x86 and
riscv32, IR and `--legacy`), `time_sleep_clock_{zero,drop}_one_pass*` (a clock supplied with `@builtin_override`),
`time_sleep_riscv32_returns_early`, and strace rows that inject `EINTR`, `ENOSYS`, `EPERM` and `EINVAL` into the sleep
call (`time_sleep_eintr_resumes_{x86_64,x86}`, `time_sleep_{enosys,eperm}_falls_back_x86`,
`time_sleep_both_enosys_returns_x86`, `time_sleep_einval_stops_x86`; on an x86_64 host they need `strace` and the
kernel's ia32 support, and fail without them). `syscall_nums_time_kr_per_target` pins each target's sleep numbers;
the allow-list entries for the old numbers are gone. On a real Mac, tests/macos_errno/run_macos.sh runs
`mac_time_basic_*` and `mac_w_sleep_*` (a 200 ms sleep timed by the wall clock and by `time_ns`).

**`call_ptr_f64` works on every backend (#672, #673, #674).** On arm32, x86 and riscv32 an `f64` comes back in the
`r0:r1` / `edx:eax` / `a0:a1` pair, as from a direct call, but `call_ptr_f64` read only the low register and took the
high half from a register nothing wrote: `call_ptr_f64(fn_addr("half"), 9.0)` was 0.0 on all three. It now reads the
pair. Under `--legacy` on x86_64 and arm64 `call_ptr_f64` was `undefined function` (#672); it is the same call as
`call_ptr`, with the result in `xmm0`/`d0` and flagged as a float, like a direct call to an `f64` function, and the
Windows pre-scan lists it. On xtensa, which has no `f64`, it compiled and returned the low word; it is now refused at
the call (#674). And under `--legacy` a plain `call_ptr` took its result's kind from its LAST argument (#673): with a
float last argument the integer result was read as a float, so `call_ptr(fl, 9.5) + 1` was 4194761 on x86_64 and 1 on
arm64 (10 on the IR backend), and `call_ptr(two, 3, 2.5) * 2` and `/ 5` were wrong the same way. The `call_ptr_f64`
entry in LANGUAGE.md said the result comes back in the float return register; it is the bit pattern in the integer
return register (the pair on 32-bit), `xmm0`/`d0` under `--legacy`, with the C-callee caveat (C matches only under
`--legacy` on x86_64 and arm64, where the IR backend passes and returns `f64` in integer registers, and only
soft-float C on 32-bit: not arm32 `gnueabihf`, riscv32 `ilp32d`, or x86's `st(0)` result). LANGUAGE.md now also
states what plain `call_ptr` does on a 32-bit target today -- the result is the low 32 bits, and an argument takes
its static type's width (a literal two slots only when it does not fit in 32 bits) -- pending #657/#671. Plain
`call_ptr`'s bytes do not change except under `--legacy` after a float last argument. Seven new suite rows (5651
tests): `call_ptr_f64_32bit` (arm32, x86, riscv32, IR and `--legacy`, which `cmp` equal), `call_ptr_f64_legacy` and
`call_ptr_legacy_float_arg_int_result` (x86_64 and arm64, IR and `--legacy`, the bare result in arithmetic, compares
and as an argument; win-arm64 `--legacy` builds), their Windows x86_64 IR and `--legacy` legs as
`call_ptr_f64_legacy_windows_wine` and `call_ptr_legacy_float_arg_int_result_windows_wine` (in the native Windows
corpus), `call_ptr_f64_xtensa_refused` and `builtin_shadow_call_ptr` (both names refused unannotated;
`@builtin_override` wins on six legs). `tests/32bit_differential_parity.sh` gains `diff_08_call_ptr_f64` against the
x86_64 oracle at -O1, --O0 and --no-coalesce.

### Tests / infrastructure

**Fourteen new rows (5885 tests).** One per debug-information fix (12), `lkm_relocs_without_extern_call_x86_64` and
`sha256_no_alloc`. `tests/helpers/lkm_check.py` now checks every `.rela.text` entry of every module it is given
(inside `.text`, a zero RIP-relative disp32 or call rel32 field, the misc-device and PCI-driver entries present) and
takes `dataN` / `nosyscall` tokens; `lkm_strtab_min_shapes_x86_64` expects its four PCI-only shapes to be refused.

**`cse_invalidate_set_pinned` strips `//` comments only (#782).** It also blanked everything from a `/*` to the
next `*/`, but KernRift has no block comments, so an edit placed between the two in a pinned window was hidden
from the pin. An in-row mutant (a `/* ... // */` pair around a changed line in `ir_opt_dce`) must now be refused.
The perf changes above add five rows (5871 tests).

**`no_grep_q_under_pipefail` ignores `set --` and `set -` argument lists (#669).** The scanner took any `set` line
that mentions pipefail as turning it on, so `set -- bash -eo pipefail "$1"`, which only sets the positional
parameters, made every later `| grep -q` a hit; and with pipefail on, `set -- +o pipefail` turned it off. From the
first `--` or `-` word after the `set` that is a command, the words are now ignored. New fixture cases: five that
must not be reported and three that must (one of them a `set` inside an `echo` argument, before the real one).

**LKM rows for #692 / #698 and a stricter `lkm_check.py`.** `tests/helpers/lkm_check.py` now requires
`.gnu.linkonce.this_module` to be zero except `name[56]`, that name to equal `.modinfo` `name=`, and every
`st_name` to index a NUL-terminated name inside `.strtab`; the asm callee-saved LKM row and the new
`lkm_structure_more_sources` (lkm_kmalloc_test, pci_driver_smoke, s1_lkm_naked_hook) run it too. New rows:
`lkm_strtab_page_cross_x86_64` (three misc+PCI modules whose `.strtab` ends near a page boundary, under the
default and the `setarch -L` layouts; red before), `lkm_strtab_min_shapes_x86_64` (the 12 smallest
misc/PCI/both x alloc/dealloc modules), `lkm_modinfo_long_strings_x86_64` (4100/20000-character description,
4100 author and license: same `.text`, whole strings in `.modinfo`; red before) and
`lkm_module_name_too_long_refused` (red before). Sources from `tests/helpers/lkm_gen.py`.

**Rows for #697 / #701 / #709 / #710 / #712.** `obj32_strtab_large_x86_riscv_arm` (300 x 100-character
names on each 32-bit arch: well-formed `.symtab`, no name bytes in `.text`, same `.text` as with 6-character
names; default and `setarch -L` layouts; red before), `debug_footer_many_and_long_names` (`-g` with 3000
functions, and with 40 x 200-character names; red before), `macho_obj_strtab_ltmp_arm64` (green before: it
guards the bound, which fires on it if the 18 bytes are dropped), `asm_listing_section_escapes`,
`asm_listing_section_past_1024`, `lkm_module_strings_escapes_decoded` and `lkm_module_string_nul_refused`
(red before); `lkm_module_name_too_long_refused` gains decoded-length legs. Sources from
`tests/helpers/obj_gen.py`, symbol names read by `tests/helpers/obj_check.py`. `fat_build_section_table_order`:
a default fat build of 20 `@section` functions builds (red with both table resets removed);
`fatimage_section_table_reset`: an x86_64+arm64 `--emit=fatimage` build of 3 `@section` functions builds (red
without the `parser_init` reset). Nine new rows (5853 tests).

**Linux ARM64 CI: the suite step's limit 35 -> 60 min, the job's 45 -> 70 (#755).** `ubuntu-24.04-arm` hands
out Neoverse-V3 and Neoverse-N2 machines; over 52 runs (2026-12-21..28) the step took 20-28 min on V3 and
30-35 min on N2, and the old 35 cut five N2 runs off with no failing row (an N2 run of 278e87d3 needed ~36.5).
The step now ends with a `::warning::` once it has run 45 min, so the next bump is planned rather than found
by a timeout. `tests/helpers/ci_timeout_check.py` and the row `ci_timeouts_have_margin` pin it: every
`timeout-minutes` key one the checker parsed (a workflow in another shape fails, not skipped), each an integer,
every job's own limit at least each of its steps' + 5 (else the job limit fires first), that step at least 60,
and its warning the last command before its `exit 0`, at most (limit - 10) min; eleven mutants of the real
workflows must each fail with exactly their own messages. Also
`threads_teb_read_disasm_615` greps the disassembly through here-strings, not `printf | grep -q`: with SIGPIPE
ignored, as CI runs the suite, printf outlived the matching grep and logged `printf: write error: Broken pipe`
(noise only; the verdict was grep's). One new row (5866 tests with S1c's).

**`x86_win_rbp_scan.py` ends the last function at the listing's `; uw-code-end` (427b3aa7).** It ran to the
end of the listing's bytes, so in an `--emit=asm` listing an SP-fixed last function took in the strings
after it: `]` (0x5d) read as `pop rbp`. Row `ir_x86_win_rbp_scan_stops_at_code_end`
(tests/fixtures/win_rbp_code_end.kr; red before) with a no-marker control. Six new rows (5658 tests with #661's).

**CI bootstraps from v2.13.0, and checks the download's sha256 (#661).** `make check`'s cap_headroom step was red
on main: the pinned v2.11.0 compiler, whose token cap is 524,288, saw 517,186 tokens of build/krc.kr (98.6 %, over
the 95 % alarm), and its recorded node margin was stale (8, not 6). The pin is now v2.13.0 (caps 2,097,152; 24.7 %,
margin 0 / 0) in ci.yml, cross-platform.yml, release.yml, macos-verify.yml and tests/helpers/token_caps.txt. From
v2.13.0 both bootstrap paths reach the same fixed point as before: `--legacy` then IR (ci, cross-platform, release)
and macos-verify's single IR compile, which from v2.11.0 did not. Every one of those workflows now runs the new
`tests/helpers/verify_bootstrap.sh` on the file it downloaded, against the sha256 recorded in token_caps.txt, so an
asset re-uploaded under the same tag can't become the bootstrap unnoticed. macos-verify's download gets ci.yml's
retries and ELF check. Row `cap_headroom_pin_matches_workflows` now finds the bootstrapping workflows by search,
`.yml` and `.yaml` (macos-verify was not checked), with four mutants. New row `bootstrap_download_sha_verified`
(5652 tests) requires each one to run the check on the downloaded file as a bare, unconditional command before
anything runs, copies or chmods it, under a shell that stops on failure, with fifteen mutants and three controls,
and runs the helper on fixtures: one changed byte, a malformed sha, a missing or unreadable file, a missing pin
file and a pin file with no pin line each fail. It also replays every download step for real, in a
GitHub-Actions-like environment, with a curl shim serving a file of the wrong sha: each must stop at the helper's
FAIL line, and nine edits that defuse the check (`set +e`, `( … ) || true`, `exit 0` before it, …) must not. The
`@export`s in src/format_apk.kr that only v2.11.0 needed stay for now (#666).

**`pe_helpers_bounded_on_malformed` no longer fails at random in CI (#616).** The GitHub runner starts the suite
with SIGPIPE ignored. A writer whose reader has exited then prints `tr: write error: Broken pipe` instead of dying.
The PE and Mach-O name decoders (`pe_slot_name`, `mi_dlls`, `mi_names`, `macho_imports`) read each name with
`dd bs=1 | tr '\0' '\n' | head -1`. `head` exits at the first line, and `tr` sometimes wrote again after that. One
CI log had 89 such lines. The row counts the helpers' stderr lines, so it failed whenever one landed on its
`pe_unterm` images: locally 12/60 runs with SIGPIPE ignored, 0/60 without. The decoders now end in `sed -n 1p`,
which reads to EOF and prints the same bytes. The same `tr … | head` shape built failure text in 47 more places
(`run_tests.sh`, `32bit_errno.sh`, `32bit_inline.sh`, `target_none/boot_gate.sh`, `helpers/pe_unwind_selftest.sh`).
Those now read `{ head -c N; cat > /dev/null; }`, which keeps head's exact bytes and drains the rest. A bash
substring would count characters, not bytes, in a UTF-8 locale. The malformed-image rows run their helpers under
`trap "" PIPE`. In CI that changes nothing, but a host started with SIGPIPE at its default now sees such a regression
too. `pe_helpers_bounded_on_malformed` also checks that SIGPIPE really is ignored there (`bp_sigign_probe` reads
SigIgn from a child's `/proc/self/status`). A failure now prints the first stderr lines. New row
`bp_helpers_no_early_exit_reader` reads the live bodies (`declare -f`) of every helper those rows export and
refuses an early-exiting reader: `head` in any form, `grep` with `-q`/`-m`/`-l`/`-L` anywhere in its options, a `sed`
`q` command, `awk … exit`, `dd count=` or `read`. It also catches one behind any number of `{` or `(`, or behind `VAR=`,
`command`, `env`, `exec`, `nice`, `stdbuf` or `timeout`. Only the first command of each pipe element (or of the groups
that open it) is checked. A later reader inside a group, or an `if`/`for` used as the element, is left to the SIGPIPE
trap above, which makes such a regression fail these rows locally too. The house drain form
`{ head -c N; cat > /dev/null; }` reads to EOF and is exempt, but only in exactly that form; the helpers themselves use
`sed -n 1p`. The row fails if a listed name is not defined. It checks its own pattern on 32 bad shapes and 16 safe ones,
and again on a bad and a safe throwaway function read through `declare -f`, the same path the real check takes. That path
reprints `$( )` and splits each top-level `| {` group after its brace (and the drain form over 3 lines), which the row
joins back.

**Wine rows never use `~/.wine` (#535, #421).** Every Wine row of the suite ran in the caller's own
`~/.wine` and could change it. Each Wine group now runs in a private prefix, cloned (PE files
hardlinked, the rest copied) from one template that the run builds with `wineboot` under a fake `HOME`;
a group gets it with `wine_prefix_new` and gives it back with `wine_prefix_done`, which stops its
wineserver and removes it, and the EXIT trap and `suite_abort` stop every prefix of the run. The Wine
helpers refuse (exit 126, Wine not started) an unset or relative `WINEPREFIX`, `~/.wine` or anything
under it, and any prefix outside the run's root, with no exemption. With the refusal on and no group
moved to the private prefixes, 224 Wine rows went red (222 of them on exit 126, among them
`no_display_no_gpu_for_pe_programs`; `pe_unwind_no_unwind_switch` and
`sys_net_ifaces_windows_wine_truncates_at_max` on what the refused start left), the known red
`pe_unwind_host_rsi_across_kr` skipped because its control failed, and no Wine row passed on exit 126.
New rows check the refusal, that every start of a run was in a private prefix
(`wine_starts_all_private`), that no row reaches a home (`wine_rows_never_use_home`), and that the
template is as built (`wine_template_untouched`). The helper also turns `winemenubuilder` off.

**A child of the Windows program outlives a normal exit or timeout (#532).** The original symptom, a
timed-out Windows program that kept running, was fixed by 00643fa7. What was left: a program the
Windows program started itself survived it. The Python Wine runners (`check_windows.py`,
`check_options.py`, `check_backup.py`) now run each program in its own process group, kill the group
when it ends, and stop the prefix's wineserver (`-k`, then `-w`) at exit; a suite group's
`wine_prefix_done` does the same. The failing row, `wine_group_stop_kills_orphans`, is the
`cmd /c start /b loop.exe` repro with a bounded loop (`sleeper.exe`, 120 s).

**The 32-bit suites leave nothing in `/tmp` (#534).** The two 32-bit scripts that start Wine removed
their scratch directory while its wineserver was still saving the registry, so `*.reg` files and the
prefix were left behind. They now make the prefix up front (`wineboot -i` under `timeout 300`) and stop
it (`-k`, then `-w`) in their EXIT trap before the `rm -rf`; all eight 32-bit scripts export `TMPDIR`
into their own scratch directory. Inside the main suite the F1, AL, WFE and ALI groups ran
`wineserver -k` without `-w` and could race the same save; their prefixes now go through
`wine_prefix_done`.

**`suite_tmp_headroom_reads_quota` no longer flakes (#536).** It compared a live free-space reading
against another one taken a moment later, so any other writer on `/tmp` could turn it red. It now
replays the helper's own `statvfs` and `quotactl` calls, checks the arithmetic with injected buffers,
and keeps a live comparison only inside a quiet window.

**The suite's image decoders stop on a malformed image (#548).** `macho_imports` and `mo_text` looped
over the header's ncmds with nothing else bounding the walk, so a load command of size 0, commands past
the end of the file or a 2^32−1 section count hung them (seen with krc-2.11.0 on the macho_extern
rows). The same class was in `pe_section` (65535 sections), `pe_slot_name` (an import table with no
null descriptor before EOF), `macho_errno_fixup.py`, `s2_objcheck.py`, the `s1_layout_py` check and
`tests/apk/check_backup.py` (an XML or table chunk of size 0). Every count read from the file is now
checked against the file, and a malformed image is reported, never walked:
- `macho_imports` prints `malformed` and `mo_text` nothing (a bad header, command, section count or
  chained-fixups table);
- `pe_slot_name` and `mi_dlls` print `<bad-eof>` (no null descriptor before EOF) or `<bad-cap>` (more
  than 16 descriptors, or more than 64 thunks in one; a krc image has 3 DLLs and 57 IAT slots), and
  `mi_names` returns 2 / 3 for the same two cases;
- `pe_section` and `pei_check` accept at most 96 sections, with the table inside the file, and
  `win_import_obj_keeps_relocations` needs its relocation table inside the object;
- the Python decoders print a `PROBLEM:` line or `refused: …`.

Three rows feed each decoder such images (`macho_helpers_bounded_on_malformed`,
`pe_helpers_bounded_on_malformed`, `parser_py_helpers_bounded_on_malformed`); each row hung on at least
one image before.

**Exit statuses are not read through a filter (#547).** `tests/x86/run_x86_tests.sh` rows 14 and 17 took
Wine's status from `$(wine … | tr -d '\r')`, which is Wine's only because the script sets `pipefail`. The
rows never passed falsely: without `pipefail` they would always have failed. Wine now writes to a file and
the status is read before `tr` runs. Of the four `tests/windows` scripts with the same shape, three get the
same change and `native_perf.sh` reads `${PIPESTATUS[0]}`. `cross-platform.yml`'s dyld diagnostic no longer
prints `head`'s status as the program's.

**The S2 rows that build an APK pass with `CI` set (#584).** GitHub sets `CI=true`, and then krc makes no APK
signing key (a build server would get a new identity on every run). The S2 block runs every build with its own
empty `HOME` and `XDG_CONFIG_HOME`, so `so_apk_none_still_builds`, `so_apk_fat_and_none_still_build`,
`so_apk_arch_message_names_flag` and `so_apk_linux_android_still_build` failed in CI and passed only where `CI` was
unset (there krc made a new random key on every run). The block now puts the suite's fixed test key in its own config
(`kr_apk_test_key_put` in `tests/helpers/apk_test_key.sh`) after the refusal row, which still checks that no key is
made. New row `s2_apk_rows_sign_under_ci` builds with `CI=1` and checks the APK is signed with that key. No other row
depends on `CI`: the compiler reads it in that one place, and every other APK build runs with the suite's key or
passes `--apk-key=`.

**The malformed-image helper rows no longer time out on a busy machine (#591).** `pe_helpers_bounded_on_malformed`
runs the shell PE and Mach-O parsers under a time limit that exists only to catch a hang. The shell helpers fork `od`/`dd`
for every field, and the slowest case (`pe_slot_name` on the 64-thunk image) took about 17 s at load 65 on 24 threads, past
the old 15 s limit, so the row failed with rc 124 while several suites ran. All four limits are now 60 s. A lost cap
still fails the row: it changes the output or runs for minutes.

**The Wine helper rows SKIP where the helper starts no program (#585).** `tests/helpers/wine/wine` starts Wine only
in bwrap's `/dev`, which has no GPU device, or, where bwrap does not work, on a host with no GPU device. Otherwise it
refuses every start (126), and that is right. The Linux ARM64 runner has no working bwrap and has a GPU device node,
so `wine_helper_refuses_home_prefix`, `wine_runner_kills_group` and `wine_prefix_new_unit` failed there. The suite now
asks the helper once (`wine_box_probe`: `true` as Wine, a prefix that is never created, nothing logged) and prints a
`wine sandbox:` header line. Only the helper's own bwrap refusal counts; any other result lets the rows run and fail.
Each of the three rows is split: the legs where the helper starts a program SKIP where it can start none
(`wine_helper_starts_and_logs`, `wine_runner_kills_group`, `wine_prefix_new_unit`), and are allowed skips on a full
run only then; the legs that start nothing run on every host (`wine_helper_refuses_home_prefix`: the prefix
refusals, the wineserver helper and `kr_wine_prefix_stop`; `wine_runners_use_run_group`: `stop_wine` and the three
runners' sources; `wine_prefix_state_unit`: a cur naming a removed clone, the template lock, the structural checks).
New row `wine_box_probe_unit` checks the probe: on the host as it is, with a bwrap that always fails in a `/dev` with
and without `/dev/dri`, and against stand-in helpers that refuse for another reason or with another status.

**`device_narrow_width` no longer maps a fixed address on macOS (#636, #648).** The diff-corpus program
used Linux's mmap number and flags on the macOS slices, and no map at 0x66666000 is possible there (`__PAGEZERO`
covers the low 4 GiB). The macOS slices now print "device access not supported on macOS" and exit 0, and the IR
leaves no raw syscall in them. The seven inline 0x66666000 rows lose their dead aid 4/6 lines and a false comment.
Rows `device_narrow_width_macos_message_*` and `device_narrow_width_macos_no_raw_trap_{x86_64,arm64}`.

**Syscall numbers are checked against tables (#620 L1/L2).** `tests/data/darwin_sysnums.txt` and
`tests/data/linux_sysnums.txt` list every number the compiler, std, the runner, `--emit=apk`, the tutorial and the
tests use, with who uses each. `tests/helpers/macho_trap_numbers.py` decodes the macOS images of a build set (the
corpus, gtod.kr, time_basic.kr, std_together.kr, the tutorial, darwin_nums.kr, krc and kr) and checks that every trap
the compiler emits takes a compiler entry's number; `tests/helpers/ir_syscall_raw_nums.py` runs a constant pass over
`--emit=ir` (it needs the C5 dump lines) and checks the numbers that reach `syscall_raw`, for macOS and for seven
Linux / Android targets. The compiler rows of the Linux table are compared with `--selftest-syscall-nr`. Known
wrong numbers are on allow lines with their bug: #619 / #641 (std/time.kr) and #662 (`save_proposal_override` in src/living.kr
passes Linux's mkdir, 83, on macOS). `tests/macos_errno/darwin_nums.kr` calls each Darwin number with `syscall_raw`
on a real Mac (run_macos.sh, both arches and, new, x86_64 under Rosetta); run_macos.sh also has the #619 row
`mac_time_basic_prefix_619_*` (until the fix: exit 2 on arm64, SIGSYS on x86_64, where 228 has no class bit). The C2 `device_narrow_width_macos_no_raw_trap_*` rows use the
same decoder. The table's pins are the transcripts of the first passing run (CI run 51704561526: macos-26 arm64,
Rosetta and Intel), checked in as tests/data/darwin_probe/macos-26-{arm64,arm64-rosetta,intel}.txt;
tests/helpers/darwin_probe_check.py checks each `probe:L<n>@<run>` pin against them (rows `darwin_probe_*`).

**Three more programs run on a real Mac.** run_macos.sh (cross-platform.yml's macOS jobs: arm64, x86_64 under
Rosetta, Intel) now also runs `device_narrow_width` (#636: the skip line, exit 0), the tutorial pager (#650: a 64 KiB
db that survives msync + reopen) and `io_read_line_eof.kr` with stdin a pipe (#637/#644/#645/#655: every case of the
suite's `IO637_CASES`), IR and `--legacy` (rows `mac_device_narrow_width_message_*`, `mac_tutorial_pager_*`,
`mac_read_line_pipe_*`; WANT 55 / 59 / 49). Until now the Linux suite only built them for macOS. The Windows ARM64
job also runs `time_basic.kr` (std/time.kr's Sleep). Row `macos_probes_build_and_runner_parses` checks the 42 probes
and that run_macos.sh's read_line cases equal `IO637_CASES`.

## v2.13.0 (2026-12-21)

### Added

**What Android backs up of an app (`--emit=apk`).** `--apk-backup-exclude=<path>` keeps a file or directory in `files/` out of
Android's backup, `--apk-backup-secret=<path>` backs one file outside `files/` up, but only encrypted, and
`--apk-backup-secret-transfer` also sends that file to a new phone in a direct transfer. With any of them only `files/` and
the secret are backed up: no databases, shared preferences or external files. Without them an APK is the same as before,
byte for byte.

### Fixed

**An unknown option is an error (#533).** `krc` took every argument it did not know for the source file, and the next one
replaced it without a word: `krc --legcy app.kr` built without `--legacy`, and a mistyped `--apk-key` signed with another
key. It now stops with `unknown option '--legcy'` and exit status 1, and writes nothing.
- **Behaviour change:** options that take no value are matched whole. `--debug=1`, `--irx`, `-g2` and `--promoted` used to
  work as `--debug`, `--ir`, `-g` and `--promote`. `--help=anything` still prints the help.
- **Behaviour change:** a second source file is refused; `krc check bad.kr good.kr` checked only the last one and said OK.
  So are an empty argument, `-`, `--`, and `-output=x`, which wrote a file named `utput=x`. `-ofile` and `-o./a=b` still
  work; a bare name with `=` in it needs a space: `-o a=b`.
- `--apk-keygen=` and `--apk-key-info=` run after all arguments have been read, and one of them can be given.
- Write `./-name.kr` for a source file whose name starts with `-`.
- `kr` refuses an option of its own that it does not know (`--vfoo` printed the version). The program's arguments are not
  touched.
- `krc` started through Android's `linker64`, or by Termux, where its own path is the first argument, skips that path.

## v2.12.1 (2026-12-14)

### Fixed

**A failing builtin syscall returns −errno on macOS, and `krc` works there again (#164).** Darwin reports a failure with the carry flag and a *positive* errno, and the builtins handed that on: a failed `file_open` returned 2, which looks like a valid fd, and `is_errno` never fired. `krc` itself took a `std/io.kr` that was not beside the source for fd 2, closed its own stderr and exited 1 without a word, so on macOS no installed `krc`, Homebrew's included, could compile a program that imports `std/` (a copy of `std/` beside the source hid it). Every trap the compiler emits for macOS is now followed by a negate-on-carry, on both arches and both backends, in objects and in the macOS slices of fat binaries.
- **Behaviour change on macOS:** `syscall_raw` and `exec_errno` follow the same rule, so code that tested for a *positive* errno there must test for a negative one. The numbers are Darwin's: 1 to 34 are the same as Linux's except 11 (`EDEADLK` there, `EAGAIN` on Linux), higher ones differ (`EAGAIN` is 35). A `syscall` / `svc` typed in inline `asm` is unchanged.
- `krc` finds `$HOME/.local/share/kernrift` on macOS, where `install.sh` puts the stdlib. It read `HOME` from `/proc/self/environ`, which macOS does not have.
- The arm64 `--debug` divide and modulo traps end the process with status 1 on macOS. They loaded the exit number into the wrong register, repeated the last syscall instead, and the program went on.

**An in-bounds array access under `--debug` no longer makes a syscall on arm64 (#456).** In IR-backend `--debug` builds for Linux, Android and macOS, the branch that skips the bounds-check trap landed on its `svc`, so every access that was *in* bounds repeated the last syscall: a `write` followed by one array store and one load wrote twice more. Present since v2.8.14, when the check was added. `--legacy` and non-`--debug` builds were not affected.

**`--legacy` builds a program whose function is called, or has its address taken, only in the arm of an OS or architecture test that never runs.** It stopped with "undefined function", although the function was there.

**A failed system call on a 32-bit target is an errno (#451).** On `x86`, `arm32` and `riscv32` the result of
`file_open`, `file_read`, `file_write`, `file_close`, `file_size`, `read`, `write` and `syscall_raw` arrived as a
32-bit number and was zero-extended, so a failed open gave 4294967294 instead of −2: `is_errno` was false, `get_errno`
0, and code that checks for errors carried on with a bad descriptor. The result is now the same 64-bit −errno as on
x86_64 and arm64. 0xFFFFF001 to 0xFFFFFFFF counts as an error, as in libc; a high `mmap` address is still an address.
- On x86 Windows a failed `file_open` and `file_size` are −1 as a 64-bit value. riscv32 `file_size` returns all 64 bits
  of a size above 4 GiB, and −errno when it fails.
- `krc` running on a 32-bit host reports a missing import again instead of `out of memory reading import`.

**Negative numbers keep their sign on 32-bit targets (#461, #480).** `uint64 x = 0 - 2`, `return 0 - 38` from a
`uint64` function, and `-E`, `~E`, `N - E` and sums of them, gave a value with a zero high half. They are now widened as on
a 64-bit target, and so is every `A - B` below zero (`uint64 i = n - 1` with `n` zero equals `0 - 1`), also without an
operating system: `uint64 x = ~0` is 64 ones, and `addr & ~0xFFF` no longer clears the high half of `addr`. `xtensa` is
unchanged.
- **Behaviour change:** some comparisons that were true are false now. Against a failed result `r`: `r == 0xFFFFFFFE`, as
  on x86_64, and `r == u` where `u` is a `uint32` copy of the result, which really is the 32-bit number here (compare two
  `uint32`s, or test `is_errno(r)`). Against `0 - 1`: a `uint64` that holds 0xFFFFFFFF, as on x86_64. `return ~k` from a
  `uint64` function with a `uint32 k`: a CRC computed that way no longer equals 0xCBF43926 but has 32 ones above it, as on
  x86_64; return `uint32` or store it in one.
- **Behaviour change:** adding up unchecked results. `off = off + file_read(...)` with a `uint64 off` moves back by the errno
  when the read fails, as on x86_64; it used to jump ahead by almost 4 GiB. Check the result first.
- **Behaviour change:** the difference of two `uint32` counters that wrapped around. With `now` = 0x10 and `start` =
  0xFFFFFFF0, `uint64 d = now - start` was 0x20 and is 0xFFFFFFFF00000020 now, as on x86_64. Write
  `(now - start) & 0xFFFFFFFF`, which is 0x20 on every target; a `uint32` variable is enough on a 32-bit target only.
- Still 32 bits wide: a `call_ptr(f)` result stored in a `uint64` (#466), and `>>`, `/` or `%` of a negative number: with
  `uint32 n = 1`, `uint64 x = (n - 3) / 2` is 0x7FFFFFFF, and 0x7FFFFFFFFFFFFFFF on a 64-bit target. Such a value no longer
  equals a failed result.
- Tuple results are still passed as 32-bit values (#466). Stored in `uint64` variables, only their low halves are right: the
  high half of the first one can be the low half of the second. Store them in `uint32` variables.
- `call_ptr(f, r)` with an I/O result `r` passes two argument slots, as for any `uint64`. For a `uint32` parameter store
  `r` in a `uint32` first.

**32-bit targets: an inlined call converts like a real one (#451).** Small functions are compiled into their caller, and
there a `uint32` argument stayed 32 bits wide for a `uint64` parameter and the other way round: with
`fn half(uint64 a) -> uint64 { return a / 2 }`, `half(-2)` was 0x7FFFFFFF instead of 0x7FFFFFFFFFFFFFFF, and a `uint32`
parameter kept the high half of a 64-bit argument. Arguments and results now have the declared width and sign, so a
function gives the same number whether it is inlined or not.

**32-bit targets: a `type` alias of `uint64`, `int64`, `f64` or `f32` is that type (#451).** With `type Big = uint64`, a
parameter, result, variable, `static` or field declared `Big` had 32 bits and lost the high half, without a message. An
alias of `int64` is signed now: with `type Sg = int64` and `Sg a` = −5, `a < 0` is true, and `>>` and `/` keep the sign. An
alias of `f32` or `f64` was an integer: a `static` or field of type `Real` (`type Real = f64`) lost half of its bits, and
`a > 2.0` in an exported function with a parameter `Real a` was false for 3.5. The checks for `f32` and `f64` apply to
their aliases as well, so `Real x = 1` is refused as `f64 x = 1` is. The alias may stand on the line before the name, and a
type parameter `T` of a generic function is not an alias `T`. Rebuild programs that use such an alias; a struct with one has
another layout and size now.

**32-bit targets: `a && b` and `a || b` took the wrong branch for some 64-bit `b` (#479).** The value of `&&` and `||` is
the right operand when that one is evaluated, and on `x86`, `arm32`, `riscv32` and `xtensa` only its low 32 bits were kept.
With `x` = 0x100000000, `if ok && x` was not taken and `if bad || x` was not either, although `x` is not zero; an `f64` right
operand such as 0.5 was false in the same way. v2.12.0 compiles such a condition without a message: rebuild. The left
operand was always tested whole. On `xtensa`, a ternary or `match` with a 64-bit arm lost the high half as well. A signed
right operand keeps its sign: `int64 v = ok && s` with `int32 s` = −7 was 4294967289.

**32-bit targets: printing a `uint64` or `int64` prints all of it (#451).** On `x86`, `arm32`, `riscv32` and `xtensa`,
`print`, `println`, `print_int`, f-strings and `fmt_uint` used the low 32 bits only: 0x500000001 was printed as 1,
2^64 − 1 as 4294967295, and an `int64` below −2^31 wrongly as well. They give the same digits as on a 64-bit
target now, also with `--target=none`.
- `fmt_uint` of a `uint64` writes up to 20 bytes now; a buffer of 10 was enough on a 32-bit target before.
- With `--target=none` on these targets, the program's own `write` and `alloc` got their arguments in the wrong places when
  declared with `uint64` parameters, as the reference has them: `println` wrote nothing or crashed. `uint32` parameters worked.
- Each printed 64-bit value takes more code (about 370 bytes on x86), and a function that prints very many of them can be
  refused where it was not: on riscv32 with `spill offset exceeds imm12 range`, from 80 to 500 values in one function
  depending on its other variables; on x86 and arm32 with `IR basic block overflow`, from about 1000. Split it.
- riscv32: a branch over more than 4 KiB of code is no longer refused with `B-type branch displacement out of range`.

**arm32: `syscall_raw` passes its fifth and sixth arguments (#463).** They were left on the stack, while the kernel reads
them from `r4` and `r5`, so a call such as `mmap2` with a file descriptor and an offset used whatever those registers held.

**x86: a `clone` through `syscall_raw` no longer crashes the new thread (#463).** Four registers were kept on the stack
during the call, and the child, which returns on its own stack, read them from above the top of it. Leave some room there
all the same: on x86 a call made by the child writes its arguments at the stack pointer.

**x86 Windows: the import address table is declared at its full size (#457).** The PE32 header gave 44 bytes for a table of
12 functions and its terminator, which is 52. Programs ran (checked under wine); a tool that goes by the directory missed the
last entries.

**The message for an unsupported target pair names `x86` and `arm32` (#452).** It listed only the other four architectures.

**`--target=android` for `x86` and `arm32` names the right architecture.** An executable is refused there; the message said
that `riscv32` was not implemented.

**`--arch=x86 --target=windows --emit=obj` is an error (#459).** There is no 32-bit COFF writer; the compiler wrote a Linux ELF
object instead and exited 0.

**riscv32: a long function is no longer refused for a few spilled values (#477).** `lw`/`sw` reach 496 spill
slots and every vreg owned one, spilled or not, so a function that spilled any vreg numbered past 496 failed
with `spill offset exceeds imm12 range`, even when it spilled only a handful. Such a function now gets one slot
per vreg that is really spilled, and only one that spills more than 496 is refused. `std/sha256.kr` and
`std/gzip.kr` build for riscv32 as a result. Functions that were accepted before keep their frame and their bytes.

**32-bit targets: wrong code in loops next to a 64-bit shift or division (#490).** On `x86`, `arm32`, `riscv32`
and `xtensa`, a 64-bit `<<`, `>>`, `/` or `%` with both halves in use is compiled into several blocks. Loop-invariant code
motion still used the block numbers from before that: in an outer loop it could move a computation above the
assignment it depends on, or take a value that changes on every pass for a constant one. Nothing was reported. A
loop nest with such an operation in it could compute wrong values or crash; `std/gzip.kr` wrote corrupt output for any
non-empty input, and a SHA-256 benchmark crashed. `--O0` was not affected, nor were the 64-bit targets. Rebuild
32-bit programs made with v2.12.0.

### Correctness fixes that stop a program from building

Emergency correctness breakage (ABI_POLICY.md), no deprecation period:

- **A 17th `--apk-asset` or `--apk-perm` is an error (#444)** — each holds at most 16 entries, and the 17th
  was dropped without a word (the APK lacked that asset or permission). The error names the flag, the limit
  and the refused entry, and no APK is written. The limit is the same for every `--apk-fat*` form.
- **An APK's buffer is the size of its contents (#454)** — the entries were written to a buffer of their data plus
  a fixed 65536 bytes. `--apk-fat-all --apk-min-sdk=21` with an icon of some sizes wrote about 1000 bytes past it,
  and with one 800-letter asset name as well the result was an APK with a broken `META-INF/CERT.EC` and exit
  code 0. APKs that were correct are byte-identical.
- **Long names and strings no longer break an APK (#453)** — the central directory, `MANIFEST.MF` and `CERT.SF`
  were fixed buffers of 8192 bytes: 16 asset names of 3000 bytes overran them and the APK was broken, with exit
  code 0. They are now sized from the entries. What the format cannot hold is an error that names the flag, and no
  APK is written: a name of more than 65489 bytes in the APK, an `--apk-pkg`, `--apk-label`, `--apk-version-name`
  or `--apk-perm` of more than 32767 bytes (its length was cut to 16 bits), and an `--apk-version-code` or
  `--apk-min-sdk` above 2147483647 (it was cut to 32 bits). The errors about an asset file name `--apk-asset`, not
  `--apk-icon`. APKs that were correct are byte-identical.

- **APK labels are read as UTF-8 (#486)** — each byte of `--apk-label`, `--apk-version-name` and `--apk-perm` became one
  character, so `Καφές` came out garbled. Bytes that are not UTF-8 are an error. On Windows `krc` now takes this text,
  the package name and the names of assets in the APK from the UTF-16 command line: in the ANSI code page `Ω` had
  become `O` and `日本` `??`. When a letter became a quote or a blank there, so that the arguments are split elsewhere, it
  stops. The new `--apk-label-file=<file>` takes the label from a UTF-8 file, on every system.
- **More APK inputs that gave a wrong result with exit 0 are errors** — two files of one name in the APK (two
  `--apk-asset`s, or one named like a file `krc` writes itself), an asset name that is not UTF-8, and an
  `--apk-version-code` or `--apk-min-sdk` that is not a decimal number (`12abc` was 12, an empty value the default) or is
  0 (it was replaced by the default, #498). A key file must hold one whole key: half a hex key was taken for a raw one,
  and what followed 64 hex characters was ignored. `krc` warns when others can read the file.
- **`--apk-asset` takes a Windows path with a drive** — `C:\art\a.png:assets/a.png` was read as the file `C`.
- **`--apk-pkg` must be a package name Android accepts (#492)** — others gave an APK that no device installs, with exit 0.

### APK signing

- **Security: APKs are no longer signed with a private key that is in this source (#483).** That was the default without
  `--apk-key`, so anyone could sign an update to such an app. `krc` now makes a key of your own on first use and keeps it
  outside your projects (`~/.config/kernrift/apk-signing.key`, on Windows `%APPDATA%\KernRift`); back it up. With `CI` set
  it never makes one. New: `--apk-keygen=<file>` and `--apk-key-info=<file>`. **An app already installed from an APK
  with the old default key must be uninstalled once** before one signed with your key installs.
- **An app can be renamed and still be updated (#484).** The signing certificate contained the app label, and Android
  refuses an update with another certificate. It now depends on the key alone. **The certificate of a given key
  changes once with this release**: to update an app published with v2.12.0, pass its old certificate with the new flag
  `--apk-cert=<file>` (LANGUAGE.md section 25 has the command).
- **The signature nonce is the one of RFC 6979 (#485)**; it was a hash of the key and the digest. A key file holding 0
  or a number not below the curve order is an error that says so.

### Diagnostics

**No debug line on stderr from a clean compile (#255).** A function with two parameters, two variable declarations
and a return printed `[rot] init1 not BinOp` when its first initialiser was not a binary operator -- 8 times in a
fat build, and for every program that imports `std/gc_init.kr`. The output is unchanged.

### Documentation and `--help`

**`krc --help` and LANGUAGE.md list the shared-library, APK and 32-bit forms.** `--help` named neither
`--emit=so` nor `--emit=apk` nor any `--apk-*` flag, and `--arch=`, `--emit=image`, `--stack-top=` and
`--image-header` left out `arm32` and `x86`; LANGUAGE.md section 25 listed neither `--emit=so` nor `--emit=apk`.
Both now describe them, with every `--apk-*` flag (`--apk-fat-arm32` and `--apk-fat-all` included), its default
and its limit. LANGUAGE.md also said that zero-initialised statics of an object file are stored as zero bytes;
they go to the zero-fill section (#401).

**Figures re-measured.** README and STDLIB.md counted 55 modules and 731 functions in `std/`: there are 56 and
781 (`std/android.kr` joined it). ABI_POLICY.md names the current release.

**Which `std/` modules compile for which architecture is measured.** `scripts/std-arch-table.py` compiles each module
with every function kept: 56 of 56 for x86_64, 43 for arm64 (the other 13 use x86_64 registers in inline assembly),
40 for arm32, 41 for x86 and 40 for riscv32. README and STDLIB.md carry its table, and the row
`std_arch_table_matches_docs` compares them with a fresh run. They said that `std/` as a whole targets 64-bit hosts,
and that `std/sha256.kr` compiles for no 32-bit target; it does for arm32, x86 and riscv32.

**A row compares `--help` and LANGUAGE.md with the flags the compiler parses.** The existing rows compare the two
texts with each other, so a flag missing from both passed; the new row (`parsed_flags_are_documented`) reads the
list from main.kr. 118 line citations of IR_REFERENCE.md and of source comments that had drifted point at the
lines they name again.

### Packaging and installation

**One install layout in every POSIX package (#395).** The `.deb`, the AUR package and the Homebrew formula now
install what `make install` does: `kr` is the wrapper `packaging/kr.sh` and the runner is `kr-bin` beside it. They
used to install the runner itself as `kr`, without the wrapper. Each depends on bash (the wrapper is a bash
script). The manifests come from the
same generator as before (`scripts/update-packaging.sh`), which now emits the layout. Scoop and winget still
install `kr.exe`: the wrapper is a POSIX script.

**The apt repository is checked before it is signed.** `packaging/deb/update-apt-repo.sh` (tracked; it was a
script on the apt host) refuses to sign unless every `.deb`'s control names its file, none is a local build, no
(Package, Version, Architecture) appears twice, the newest version exists for both amd64 and arm64, that version's
`krc` and `kr-bin` equal the GitHub release's `SHA256SUMS` and its `kr` the tag's `packaging/kr.sh`, the
`Packages` index lists every `.deb` with its real Size and SHA256, `Packages.gz` is `Packages` gzipped, and
`Release` matches them with the live `Release`'s header. The signing key must be exactly one secret key whose
fingerprint is the one key of the live `kernrift-archive-keyring.gpg` -- a wrong or ambiguous `--key=` is refused,
and the published public-key files are never rewritten. It builds and signs in a staging directory, verifies both
signatures with `gpgv` against the live keyring, and only then renames the files into place: a failure leaves the
published metadata as it was. `--check-only` runs the checks without writing anything or needing gpg. `build-deb.sh --local DIST VERSION`
builds from local binaries (marked `X-KernRift-Build: local`, which the publish script refuses), and both modes
refuse to write a package whose binaries are not of its architecture, whose `krc` reports another version, or
with fewer than 30 stdlib modules -- both packages or neither.

**The release installs and tests the Homebrew formula on macOS.** A release job (read-only; arm64 and Intel
runners, every step with a time limit) installs the generated formula through a local tap and runs `brew test`
(`krc` builds a program that imports `std/`; `krc --version`; `kr --version` through the wrapper). The manifests
are committed and published only after it passes.

Twenty-two rows pin this: the `.deb` control, layout and architecture refusal; the repository check on a read-only
good fixture and on one fixture per refusal; signing runs with two throwaway keys -- one that signs and verifies
against the live keyring, the other key, an ambiguous and an unknown one refused, a live keyring holding two keys
or none refused, a `Packages.gz` of other content refused (in staging and by `--check-only`), a `kr` that is not
the tag's `kr.sh` refused, and five failures (bad `.deb`, corrupt `Packages.gz`, changed `Release` header, gpg failing,
an unverifiable `InRelease`) leaving the live metadata byte-identical; no option or environment variable that
skips a check; no key material under `packaging/`; and the generator's manifests (run offline) installing the
wrapper.

**A release says when it did not publish a channel (#455).** Without the `TAP_TOKEN` or `AUR_SSH_KEY` secret the
Homebrew and AUR steps were skipped and shown as successful; v2.12.0 left both channels on 2.11.0. Each skip is now
a warning on the run and a line in the job summary, with the version, the channel and what to publish by hand. The
release still succeeds.

## v2.12.0 (2026-12-13)

### Added

**ARM32 backend (`--arch=arm32`, ARMv7-A A32 EABI5 + VFPv3-D16, self-hosting).** New IR backend (`src/ir_arm32.kr`, `src/codegen_arm32.kr`) emitting Linux ELF32 executables, `Elf32` `.o` relocatables (`R_ARM_CALL`), PIC `ET_DYN` `.so` (`R_ARM_GLOB_DAT`), zero-Java `armeabi-v7a` Android APKs (standalone, `--apk-fat-arm32`, `--apk-fat-all`), labeled A32 `--emit=asm` disassembly, and bare-metal `--target=none --emit=image` PIC flat binaries with ARM Linux zImage `--image-header` (`0x016F2818`) + VFPv3-enabling `--stack-top=` boot stub. Full `u64`/`i64` arithmetic, hardware VFPv3-D16 `f32`/`f64`, `ldrex`/`strex` hardware atomics, 64-bit `time_ns()`, and bidirectional AAPCS32 softfp C struct-by-value ABI. Verified live on `qemu-arm`, `qemu-system-arm -M virt`, and **4 independent physical ARM32 SoCs** hitting a 3-stage bit-exact self-compilation fixed point (`krc_arm32 == krc3 == krc4`): Raspberry Pi (`3.10 s`), Samsung Galaxy Watch 7 (`SM-L310`, Exynos W1000, Android 16, `3.65 s` + Bionic `dlopen()` + zero-Java APK), Motorola `moto g22` (`mt6765`, Android 12), and Lenovo `A6020a41` (`msm8916`, Android 5.1.1).

**x86 32-bit backend (`--arch=x86`, IA-32 / i686 + SSE2, self-hosting on Linux & Win32).** New IR backend (`src/ir_x86.kr`, `src/codegen_x86.kr`) emitting Linux ELF32 executables, `Elf32` `.o` relocatables (`R_386_PC32`), PIC `ET_DYN` `.so` (`R_386_GLOB_DAT`, native `dlopen()` verified), Android `x86` APKs (`--apk-fat-all`), labeled IA-32 `--emit=asm` disassembly, bare-metal `--target=none --emit=image` PIC flat binaries with 32-bit Multiboot1 + SSE2-enabling `--stack-top=` boot stub (booted live on `qemu-system-i386 -kernel`), and **Win32 PE32** (`--emit=pe`, `0x010B`, 12-import `KERNEL32.DLL` IAT with dynamic IAT fixups, `VirtualAlloc`/`VirtualFree`, file I/O, 64-bit `GetTickCount`, `GetModuleFileNameA`, and quote-aware `GetCommandLineA` CLI parser). Full `u64`/`i64` arithmetic, hardware SSE2 `f32`/`f64`, `lock` hardware atomics, and i386 SysV C struct-by-value ABI (`sret` + `ret 4`). Verified with **3-stage bit-exact self-compilation fixed points** on native Linux IA-32 (`1.96 s`) and Win32 PE32 under Wine (`6.07 s`).

**Target-independent 64-bit integer legalization (`ir_legalize_i64`) & 32-bit hardware `f64` (ops 149–154).** Splits 64-bit integers (`u64`/`i64`) and 32-bit `f64` vregs into `(lo, hi)` 32-bit register pairs right after function lowering, leaving 64-bit targets untouched. Adds `IR_MULHU (149)` (`umull`/`mul`/`mulhu`/`muluh`) on all four 32-bit targets and hardware `f64` (`150..154`) on `arm32` (VFPv3-D16), `x86` (SSE2), and `riscv32` (RV32D); `f64` on `xtensa` and `f16` on all four 32-bit targets remain hard compile errors. Includes full 64-bit `IR_TIME_NS` across `arm32`/`x86`/`riscv32` (eliminating 4.29 s 32-bit wraparound) and 2/3-tuple multi-return across all four 32-bit arches.

**32-bit C struct-by-value ABI (#307 closed).** Replaced `refuse_rv32_obj_struct_abi` with shared `ir_c32_*` lowering in `src/ir.kr`: `riscv32` ILP32 (≤8 B in regs, >8 B by ptr/sret), `arm32` AAPCS32 softfp (even-slot alignment for 64-bit scalars/structs, ≤4 B in `r0`, >4 B sret), and `x86` i386 SysV (sret + callee `ret 4`), including `call_ptr` (`IR_CALL_IND`) and nested struct literals. Verified bidirectionally against `clang` + `ld.lld` across all three arches.

**RISC-V 32 (RV32IMAFD) & Xtensa LX6 / ESP32 expansion.** Added RV32F (`f32`), RV32D (`f64`), RV32A hardware atomics (`amo*`/`lr.w`/`sc.w`), `SYS_clock_gettime64` `time_ns()`, and freestanding stack-allocated structs ≤ 4 KiB (`IR_STACK_ADDR`) on all four 32-bit targets. Added Xtensa LX6 hardware `f32` FPU (with IEEE-754 ±0.0f guards) and full `S32C1I` hardware atomics (`atomic_store`/`load`/`add`/`sub`/`and`/`or`/`xor`/`cas`), silicon-verified on ESP32, plus `examples/esp32/fpu_mandelbrot.kr`.

**32-bit test infrastructure & CI (`make test-32bit`, `ci.yml` `test-32bit`).** Added 5 dedicated 32-bit test suites (137 tests total: `arm32`, `x86`, `rv32f_structs`, negative/stress, and `x86_64`-oracle differential + bidirectional C ABI parity) with automatic `qemu-i386`/`qemu-x86_64` fallback on non-x86 hosts, wired into `Makefile` (`make test-32bit`) and GitHub Actions (`test-32bit`, including 3-stage `x86` self-hosting fixed point and `qemu-system-arm`/`qemu-system-i386` bare-metal boot checks).

**x86_64 inline asm: `wbinvd`, `invd`, `ud2`, and a general `clflush` operand (roadmap R7a).** `wbinvd`
(`0F 09`), `invd` (`0F 08`) and `ud2` (`0F 0B`) assemble as text, and `clflush [reg]` /
`clflush [reg+disp]` (`0F AE /7`) takes any 64-bit base register and a 0..0x7FFFFFFF displacement
(it accepted only `[rax]`..`[rdi]` minus rsp/rbp before). Unmodelled operand shapes are refused.
An arm64 build rejects them with the x86_64-assembly hint. Three new suite rows.

**`std/font.kr`: `font_init` split into eight parts to bound its stack frame.** KernRift gives every
expression its own frame slot and never reuses one, so the single function with 94 `font_set_glyph`
calls of 17 arguments reserved a 14432-byte frame on every call -- too much for a 16 KiB interrupt stack
(ApexRift's UI services run it on IST1). Each part now has at most twelve glyphs; statements and order are
unchanged and the 1536-byte table is byte-identical (pinned by sha256 in the new row
`font_init_split_table_unchanged`, 5093 tests).

### Fixed — correctness

**Nested struct literal fields copy by value (`StructLit`, IR).** Initializing a struct whose field is itself a struct (`Outer { Inner { ... }, ... }`) previously stored the inner struct's address rather than copying its bytes into the outer struct's field slot. `ir.kr` now emits `IR_MEMCPY` when `ftk >= 256`. Also fixed `IR_RET2`/`IR_RET3` register aliasing on `riscv32` (`t5`/`t6`) and `xtensa` (`a8`/`a9`/`a10`), 32-bit `call_ptr` (`IR_CALL_IND`) struct-by-value and 64-bit scalar arg lowering, and `krc --help` now lists `--minimal-imports`.

**`exit()` ends the process on Linux / Android arm64 and riscv32 (#440).** Every process exit there used syscall
93 (`exit`), which ends only the calling thread: with another thread alive (a thread library, a raw `clone`), the
program did not end -- or ended later with another thread's status. `exit()`, a return from `main` and every
`--debug` trap (status 1) now use `exit_group` (94), as x86_64 always did (231): 26 sites, both arm64 backends and
riscv32, one immediate each (no size or layout change). `syscall_raw` is unchanged and never remapped, so
`syscall_raw(93, …)` still ends one thread. A `--emit=so` library's `exit()` now ends the host process (as bionic's
does). LANGUAGE.md Appendix B states the rule; the perf ports' hand-written exits follow it.

**`atomic_cas` through a spilled pointer swapped at a wild address (#351, x86_64).** When the pointer
operand was not in a register -- a static's address hoisted out of a CAS loop, or plain register
pressure, also under `--O0` -- the default IR backend loaded it into rax and then overwrote rax with
the expected value, so `lock cmpxchg` operated on the expected value as an address (a crash, or a
write somewhere else). `--legacy`, `--emit=obj`/`lkm` and arm64 were correct.

**`atomic_add` changed its delta operand (#101, x86_64).** `lock xadd` returned the old value in
the delta's own register, so code that used the delta after the call read the old value instead
(`v = 6; old = atomic_add(p, v); v * 100 + old` was 4040, not 640). Also fixed in the same pass:
in a `@naked` function `atomic_sub`/`and`/`or`/`xor` destroyed a value held in rdi (and on Windows
clobbered rdi, which the caller owns); on arm64 every atomic read-modify-write and `atomic_cas` in a
`@naked` function used two of its four registers as scratch (a crash, measured); and an arm64
`atomic_cas` whose operands lived in stack slots more than 32 KiB up compared against an address
and reported failure. No atomic now changes any of its operands.

**`atomic_store` is sequentially consistent on x86_64 (#341).** It was a plain `mov`, so a later
`atomic_load` of another word could complete before it (the Dekker / store-buffering pattern),
contrary to LANGUAGE.md. It is now `xchg` through a scratch register: a full barrier, and the
register holding the stored value is unchanged. arm64 (`STLR` then `LDAR`) already was.

**Bare-metal entry stubs enable floating point (#340).** Images built with `--stack-top=` (both
arches), `--reset-vector`, `--image-header` or `--emit=fatimage` now enable SSE (x86_64:
`CR4.OSFXSR`/`OSXMMEXCPT`, `CR0.MP`, `CR0.EM`/`TS` cleared) or FP/SIMD (arm64: `CPACR_EL1` at EL1;
at EL2 `CPTR_EL2` in the layout `HCR_EL2.E2H` selects) before the entry function runs. Previously
the first floating-point instruction -- or any function saving `d8`-`d15` -- trapped (x86: a triple
fault). An arm64 image entered at EL3 now parks in its stub instead of running the entry function
in an unconfigured state. Rebuild bare-metal images; the arm64 stub's halt moved to `entry + 96`.

**Fixed: an unused memory read was silently deleted (#199).** On every architecture the default IR
backend removed a `load8`..`load64`, an `unsafe { *(p as T) -> v }` read, a struct-field or
array/slice read through a pointer, a `str_len`/`str_eq` or a struct `==` whenever its value was not
used — including when it was used only through `* 0` or `& 0`. A read done for its effect (a
read-to-clear status register, a FIFO pop) did not happen, and a read of a bad pointer did not
fault. Such reads are now always performed and kept in program order (LANGUAGE.md §11); a read of a
scalar `static` by name is the one exception. `vload*` is still what gives hardware ordering.
`--legacy`, `--emit=obj` and `--emit=lkm` were never affected. Rebuild freestanding images, ARX
programs and modules after upgrading. Code without unused reads compiles to the same bytes (the
compiler itself, the benchmarks and every ApexRift image are byte-identical).
Bootstrap fixed point at M0: 1501560 bytes.

**`unsafe { *(p as T) -> s }` now writes a `static` `s` (#203).** The default IR backend bound the
loaded value to a hidden local named `s` instead of storing it (unless a local or parameter `s`
existed): the function saw the value, every other function — and the next call — read the
static's old value. Also `volatile { … -> s }`, every architecture, `--O0` included; `--legacy`,
`--emit=obj` and `--emit=lkm` were correct. The destination now resolves like `s = …`. In `main`
the bug was usually hidden by the inliner (#189).

**Fixed: an inline-asm block could silently change a variable it did not name (#214).** The
register allocator did not know which registers an `asm` block writes, so a variable still needed
after the block — including a parameter and an `in()` variable — could be held in one of the
block's `out()`, `in()` or `clobbers()` registers and came back with the block's value. Every IR
backend (x86_64, arm64, riscv32, xtensa), every target, `--O0` included; on x86_64 `--legacy`,
`--emit=obj` and `--emit=lkm`, the first parameter when the block names `rbx` or writes it with
`out()`. `out()`/`in()` values in spill slots could be delivered from the wrong register (on
arm64 also through the address register of a large frame, `--legacy` and `-c` included, #219),
and on arm64 an `f64` kept in d8–d15 did not survive a block that uses those registers (#220). A
block must list every integer register it writes (LANGUAGE.md §14, which also drops the false
claim that pinned parameters were "handled correctly"). Programs whose blocks list their
registers compile to the same code, except where a value had to move out of a register the block
writes: 65 of 12879 surveyed downstream builds change (ApexRift ×4, Morgana_VM; KernRift's own
examples, benchmarks and tests, CarRift and Comp_in_KernRift do not) — 58 of 11171 in 20
configurations each (whose two `--target=windows` ones emitted ELF files, #230/#233) and 7 of 1708
PE builds (`--target=windows --emit=pe`, x86_64 and arm64; all 7 x86_64, in the same files) — and
none of them was miscompiled — a spilled `out()` value is now stored straight from its register,
and a value or pinned parameter moves off `rbx`/`r12` (Morgana_VM's `cpuid` fixtures record the
bug met in the field). Not every ApexRift kernel image is byte-identical (ApexRift-d0's `kernel.kr`
image/arx/uefi differ, harmlessly). The compiler itself is byte-identical. Rebuild anything with inline asm.

**Fixed: callee-saved registers an inline-asm block writes were not preserved by `--legacy`, `-c`/`--emit=obj`
and `--emit=lkm` code, nor `rsi`/`rdi` on Windows (#235, #226, #241).** On x86_64 those prologues saved only `rbx`
and `r12`: a block naming `rbp` or `r13`–`r15` — even in `clobbers()` — changed it for the caller (a C program
calling a `-c` object lost its `rbp`/`r13`). On arm64 they never saved `x21`–`x28`, and on Linux, macOS and
Android a leaf function saved nothing, so a block naming `x19`–`x30` changed the caller's register and one
writing `x30` crashed the function's return. On Windows x64 no backend saved `rsi`/`rdi` for a block naming them.
The legacy arm64 `file_size` built-in also destroyed the caller's `x19` when called from a leaf function. Those
registers are now saved and restored, with Windows unwind codes (PE and COFF). riscv32 and xtensa have no legacy
backend and were not affected. Only functions whose asm names one of these registers, and arm64 leaf functions
calling `file_size`, compile to different code: 135 of 13062 surveyed builds change (each gains exactly these saves) and none fails to build (KernRift's own tests and the downstream corpus); the
compiler itself is byte-identical. Rebuild `-c` objects, modules, Windows programs and `--legacy` programs
containing such asm.

**arm64 inline asm: pre- and post-index `ldr`/`str` now write back (#245).** `ldr x0, [x9], #8` assembled as
`ldr x0, [x9]` and `ldr x0, [x18, #8]!` lost its `!`: no writeback and, for post-index, no offset. They now
encode as written (imm9, −256..255). Also corrected: `svc #0x…` read hex digits as decimal and summed every digit
of the string (`svc #0x80` was `svc #80`, #273); `msr`/`mrs` with `xzr` used x0 and a following `;` could change
the system register (#274); the `--emit=asm` listing printed `ldp`/`stp` post-index as an offset form and register
31 as `sp` where it is `xzr` (#281). No surveyed program is affected.

**Fixed: whether a `loop { }` ran depended on unrelated code (#247).** The compiler built the `loop`
condition `1 == 1` with a placeholder where the `==` belongs, and every backend read that placeholder as
"the 36th token of the file". If that token was `!=`, `<` or `>` — anywhere in the file or an imported one —
the loop body never ran, on every architecture and backend; under `--legacy`, `-c` and `--emit=lkm` the body
did not run for almost any file. The same placeholder let a function ending in `while 1 < 1 { }` compile
without a return value when that `<` happened to be the 36th token (#291). A `loop` is now always infinite
until `break` or `return`. Rebuild objects, modules and `--legacy` programs that use `loop`. Programs without
`loop` compile to the same bytes; with the default backend a function using `loop` has a 16-byte smaller
stack frame.

**Fixed: `--legacy` crashed returning or assigning the result of some calls (#248).** On x86_64 and arm64
with `--legacy`, `-c` and `--emit=lkm`, a call whose last argument is a struct — `p.go()` on a struct `p`,
`g(p)`, `self.go()`, `p.mk().go()`, `load64(p)`, `call_ptr(fp, p)` — was treated as returning that struct when
it returned a scalar: `return …`, `v = …` and passing the result to another call read memory at the returned
value and crashed. Calls are now struct-valued only when the called function returns a struct.

**Fixed: `call_ptr` passed struct arguments wrongly (#293).** With `--legacy`, `-c` and `--emit=lkm`,
`call_ptr(fp, s)` with a struct `s` passed the struct's address where the called function expects the struct
itself (x86_64 and arm64; Windows x64 for structs of up to 8 bytes): the callee read garbage. On arm64 a float
argument to `call_ptr` was also passed in the wrong register. The default backend passed the caller's own
struct instead of a copy, so a callee that changed its parameter changed the caller's variable. `call_ptr` now
passes struct arguments exactly as a direct call does. A `call_ptr` target must still return a scalar
(LANGUAGE.md).

**Fixed: writing a `static` in a `-c` object crashed (#294).** ELF object files (`-c` / `--emit=obj`, x86_64,
arm64 and riscv32) placed `static` variables inside the read-only `.text` section, so the first write from a
linked program faulted. Statics now live in a writable `.data` section and are reached through relocations.
Rebuild object files that have statics. Objects without statics are unchanged.

**Fixed: object files for Windows and macOS (#149, #301, #296).** COFF (`--target=windows -c`) and Mach-O
(`--target=macos -c`) objects had the same problem as ELF ones: statics sat in the read-only code section.
They now get a writable `.data` / `__DATA,__data` section reached through relocations. Both formats also
exported only `main`: an `@export` function could not be called from C. It is now an external symbol, as in
ELF objects.

**Fixed: string literals and `fn_addr` in arm64 object files (#298, #299).** An arm64 object (ELF, COFF or
Mach-O) computed the address of a string literal or of `fn_addr("f")` as if its code would be loaded at a page
boundary: once linked, `"hello"` read other bytes and `call_ptr(fn_addr("f"), …)` jumped into garbage. These
references are now relocations. x86_64 objects were correct.

**Fixed: a struct passed after the register arguments (#295).** With `--legacy`, `-c` and `--emit=lkm`, a
struct argument that no longer fit in the remaining argument registers was passed wrongly on x86_64, Windows
x64 and arm64 (the callee read garbage or crashed): for example the 7th argument of a 7-argument function, or
a 16-byte struct after five integers. Such structs now follow the platform ABI (on the stack, whole), on the
caller and the callee side, also through `call_ptr`. `call_ptr` on x86_64 also passed only six `f64` arguments
in registers; it now passes eight.

**Fixed: Windows `--legacy` functions read float parameters from the wrong register (#297).** A Windows x64
function compiled with `--legacy`, `-c` or `--emit=lkm` read its first four `f64`/`f32` parameters from the
integer registers. KernRift's own direct calls fill both, so only `call_ptr` and C callers of a KernRift object
were affected: they passed `2.5` and the function saw garbage. The parameters are now read from xmm0–xmm3.

**Fixed: `--legacy` float values (#302).** With `--legacy`, `-c` and `--emit=lkm` (x86_64, arm64, Windows), an
`f32` variable, static, struct field or pointer store given an `f64` value (every float literal without `f` is
an `f64`) stored the wrong bits, so `f32 v = 2.5` read back as 0; a float `static` was read as an integer;
mixing `f32` and `f64` in arithmetic or a comparison used the wrong width; and `-x` on a float did not change
its sign (`f64` too). `--legacy` now converts at each of these points, as the default backend always did.
`benchmarks/mandelbrot.kr` built with `--legacy` printed a different image before; it now matches.

**Fixed: `f32` array elements (#305, with #302).** Storing an `f64` value into an element of an `f32` array —
`f32[4] a; a[1] = 2.5` — wrote the low 32 bits of the double, on every backend and architecture. The value is
now narrowed, as every other `f32` store already was, and an `f32` stored into an `f64` array is widened.

**Fixed: a large struct passed to a C function could be changed by it (#303).** On Windows x64 and arm64,
`--legacy`, `-c` and `--emit=lkm` passed the address of the caller's own struct, so a C function that modified
its parameter modified the caller's variable. The caller now passes a private copy, as both ABIs require — for
structs whose KernRift layout matches C's (see LANGUAGE.md §24, "Structs across the C boundary"; full C layout
handling is tracked as #315–#320). This applies on Windows x64 to structs whose size is not 1, 2, 4 or 8 bytes, and on
arm64 to structs over 16 bytes that are not HFAs.

**Changed: Windows x64 structs of 3, 5, 6 or 7 bytes are passed by reference (#315).** Windows x64 passes a
struct by value only when it is 1, 2, 4 or 8 bytes. `--legacy`, `-c` and `--emit=lkm` passed 3/5/6/7-byte
structs by value, which C does not read. The new rule follows both ABIs for structs whose KernRift layout
matches C's (see LANGUAGE.md §24, "Structs across the C boundary"; full C layout handling is tracked as #315–#320).
**Rebuild objects built by an older krc that define or call a function taking such a struct.**

**Fixed: calling an `extern fn` that returns a struct crashed (#308).** With `--legacy`, `-c` and
`--emit=lkm`, on x86_64 and arm64, the struct returned by a C function was treated as a pointer. It is now
received in the registers (or through the hidden result pointer) as the platform C ABI requires, for structs
whose KernRift layout matches C's (see LANGUAGE.md §24, "Structs across the C boundary"; full C layout
handling is tracked as #315–#320).

**Fixed: a call to a function returning a struct over 16 bytes passed the wrong first argument (#310).** On
x86_64 with `--legacy`, `-c` and `--emit=lkm`, `fn mk(u64 x) -> Big` received the address of the result in
place of `x`.

**Changed: Windows x64 struct returns follow the Win64 ABI (#309).** With `--legacy`, `-c` and `--emit=lkm` on
Windows x64, a returned struct of 1, 2, 4 or 8 bytes now comes back in `rax`. Any other size comes back
through a result pointer the caller passes as the first argument. Before, 9–16-byte structs came back in a
register pair, which C does not read, and a call to a function returning a struct over 16 bytes crashed even
between KernRift functions. **This changes the calling convention of KernRift Windows x64 functions that
return a struct whose size is not 1, 2, 4 or 8 bytes: rebuild every object built by an older krc that defines
or calls such a function.** A function returning a struct writes exactly the struct's size through the result
pointer, never past the end (#315, also on x86_64 Linux/macOS for structs over 16 bytes whose size is not a
multiple of 8).

**Changed: structs over 16 bytes are passed by value on the stack on x86_64 Linux and macOS (#306).**
`--legacy`, `-c` and `--emit=lkm` passed such a struct as a pointer, while the System V ABI (and therefore C)
passes its bytes in the stack argument area. KernRift functions now follow the ABI both as caller and callee,
so they link correctly with C in both directions for structs whose KernRift layout matches C's (see LANGUAGE.md
§24, "Structs across the C boundary"; full C layout handling is tracked as #315–#320). **This changes the calling
convention of KernRift functions that take a struct over 16 bytes: rebuild every object and module built by an
older krc that defines or calls such a function; mixing old and new objects passes garbage.**

**Fixed: a struct variable used as an integer (#312, #314).** With `--legacy`, `-c` and `--emit=lkm`, `return s`
from a function declared `-> u64`, `f(s)` into a `u64` parameter (also of a method), or `p = s` / `o.f = s` /
`g = s` into an integer, where `s` is a struct variable, returned, passed or stored the struct's contents (or
crashed) instead of its address, which is what the default backend does. `examples/linked_list.kr --legacy`
crashed for this reason.

**Programs past 524 288 tokens build; the caps are 2^21 and overflowing one is a located error
(#338).** One compilation unit (a file with all its imports) could hold 524 288 tokens and as many
AST nodes, and the compiler itself was at 79% of that. Both caps are now 2 097 152, defined once
(`KRC_TOKEN_CAP`, `src/lexer.kr`; `KRC_AST_NODE_CAP`, `src/ast.kr`). Going past either used to print
`error: too many tokens (lexer buffer full)` or `error: AST node arena exhausted` with no location.
It is now `file:line:col: error: too many tokens: ...` at the first token that does not fit, in the
imported file it is in, or `too many AST nodes: ...` at the parser's token. The cost is address
space, not memory: the arenas are mapped once and reused. A fat build used to map a fresh AST arena
per slice, never freed, and `--emit=fatimage` a fresh token buffer per slice. A fat build now needs
*less* address space than before (measured `ulimit -v` floors: a small program 229 -> 188 MB, the
self-compile 298 -> 257 MB). A single-arch compile needs ~72 MiB more (113 -> 188 MB), and RSS is
unchanged.

**The xtensa backend wrote one token slot past the token buffer at exactly the cap.**
`--arch=xtensa --freestanding` parks a synthetic `__xt_pcbase` token at index
`lexer_token_count()`. With a source of exactly the cap that index was one slot past the buffer, a
silent 16-byte write into a neighbouring mapping. The buffer now has one spare slot.

**Statics are emitted once in arm64 PE, arm64 Mach-O and Android output (#356).** These containers'
finalizers lay the statics out in their writable region (PE `.data`, Mach-O `__DATA`, Android's
`PF_W` `PT_LOAD`) and point every reference there, but the generic block after the code was emitted
too and stayed behind as a dead copy inside the read-only text. It is no longer emitted for them,
single-arch or in the win-arm64, mac-arm64, android-x64 and android-arm64 fat slices: each code
region is shorter by the static block. Every other output is byte-identical.

**Every `--emit=lkm` function starts with `endbr64` (#370).** A kernel built with
`CONFIG_X86_KERNEL_IBT` on a CPU that enforces it raises `#CP` when an indirect branch lands on
anything else, and the kernel reaches every module entry indirectly (`init_module`, the
`file_operations` handlers, PCI probe/remove). User functions (`@naked` included) and the generated
misc-device/PCI `init_module`/`cleanup_module` now begin with `f3 0f 1e fa`; the relocations inside
the generated bodies moved with it. Non-LKM output is unchanged. See docs/LKM.md.

**Signedness follows the declared type through every expression form (#399).** A value declared
`int8`..`int64` is signed wherever it comes from: a `static` read by name, a local or static array
element, a struct field (of a local, a static, a struct array element or a nested struct), the
target of a compound assignment, a function, method or `extern fn` declared to return one, and a
ternary or `match` with any signed arm. Before, many of these were unsigned in one backend or both:
`--legacy` and `-c` treated every call, method, ternary and match as unsigned (`(56 * s(x)) >> 8`
gave `SHR`), both backends treated statics and array elements as unsigned, IR read only a ternary's
then-arm, and `extern fn` returns were never registered -- so `>>`, `/`, `%` and the ordered
compares silently produced unsigned results for negative values. An `int8`, `int16` or `int32`
field, element or static is now also sign-extended when read; it was zero-extended (`-100` read back
as `156`). So is the result of an `extern fn` declared to return one: a C callee leaves the bits above
that width undefined (an `int`'s upper 32 are zero), and `-64` from an `int32` extern read back as
`4294967232`. That includes a Windows import called through the IAT (`connect` returning `-1` as an
`int32` read back as `4294967295` under `--legacy`). An extern returning `f16` is not signed (#428:
an unreleased change registered it as signed). A newly signed operand makes the whole expression
signed, as LANGUAGE.md §4 always said: with `static int64 g = -1000` and `uint64 n = 7`, `n < g` is
now a signed compare and false, and `u / s()` under `--legacy` divides signed. What stays unsigned
(`call_ptr` results, functions with no declared return type, the raw-memory built-ins) is listed in
LANGUAGE.md §4.

**A negated float zero in a static initialiser keeps its sign (#409).** `static f64 z = -0.0` (and
`-0.0e0`, `-0.0f`, `-0e0`, for f64 and f32) stored +0.0, because the initialiser computed `0.0 - v`.
It now flips the sign, so the static holds -0.0 (`0x8000000000000000`, f32 `0x80000000`); every
other value is unchanged.

**Zero-initialised statics go to `.bss` in `-c` objects (#401).** ELF (x86_64, arm64, riscv32),
COFF (x86_64, arm64) and Mach-O (x86_64, arm64) relocatable objects wrote every static, zero or
not, into `.data`, so a large zero array took its full size in the object and in the linked image.
Zero statics now go to a zero-fill section (`.bss`, COFF `.bss`, Mach-O `__DATA,__bss`) with no file
bytes, and their relocations name it. An object with no zero static is byte-identical; executables,
`.ko` and bare images are unchanged.

**`--minimal-imports` kept ws2_32 / bcrypt out of ARM64 PE images that use them (#424).** The flag drops the
ws2_32 and bcrypt import descriptors of an image that calls none of their imports, but only the x86_64 backends
recorded which import slots an image calls: an ARM64 image built with it lost both DLLs even when it called
`WSAStartup` or `BCryptGenRandom`, and the loader left those slots unbound (a call through one jumped to 0). Both
arches now record them, and the record is cleared per image, so the two Windows slices of a fat build each list
what that slice calls.

### Language change

**`>>` is arithmetic iff its left operand is signed (#406).** A signed shift count no longer makes `>>`
(or `>>=`) arithmetic: the value being shifted decides, as in C, Rust and Go. With `uint64 w = 0 -
16` and `int64 sh = 2`, `w >> sh` was `0xFFFFFFFFFFFFFFFC` and is now `0x3FFFFFFFFFFFFFFC`; `-16 >> c`
with an unsigned `c` stays `-4`. A shift's result has its left operand's signedness. Every
unsigned-by-signed shift prints, once per operator: `warning: '>>' shifts an unsigned value: the
shift is logical even though the count is signed -- make the left operand signed if you meant an
arithmetic shift`. Where the compiler folds a shift of constants nothing is printed. The warning is a
transition aid in 2.11.1 and 2.12 and goes away after 2.12. See LANGUAGE.md §4.

### Diagnostics

**The C-divergence warning names the operators and both groupings (#400).** It was one fixed string
("KernRift binds & | ^ tighter than + and <<") for every pair. It now names the pair that fired and
how KernRift and C each group it: `warning: '*' and '>>' group differently in C: KernRift reads 'a *
b >> c' as 'a * (b >> c)', C as '(a * b) >> c' -- add parentheses to say which you mean`. It also
fires inside a parenthesised expression (`r + (a | b & c)`). LANGUAGE.md §4 has a KernRift-vs-C
precedence table and the four common traps worked out with values.

### Correctness fixes that stop a program from building

Emergency correctness breakage (ABI_POLICY.md), no deprecation period:

- **A macOS executable calling an undefined `extern fn` is refused again, except on ARM64 with the IR
  backend (#423)** — since the macOS ARM64 libSystem binding, the "extern fn ... is never
  defined" check was skipped for every macOS executable, so macOS x86_64 (both backends) and ARM64
  `--legacy` built such a program (exit 0) whose extern call went nowhere: `--legacy` left a
  zero-displacement call, x86_64 IR called whatever function followed. Only ARM64 with the IR backend
  binds externs -- each from libSystem, at load time -- so only there is the check skipped; the others
  refuse it again, with a hint (`--emit=obj`, or drop `--legacy`). On ARM64 IR every name is accepted: a
  name libSystem does not export builds, and dyld refuses to launch the program ("Symbol not found"), not
  the compiler (LANGUAGE.md §24). An extern called only in a dead `get_target_os()` / `get_arch_id()` arm
  is still never refused; LANGUAGE.md §6 now says that `--legacy` keeps that arm as code that never runs
  (#430).
- **Assigning to a `const` is an error (#206)** — `C = v`, `C OP= v`, `*(p as T) -> C` and asm
  `out(r -> C)`. It used to write the constant's storage, so runtime reads changed while folded
  uses (e.g. `static u64 s = C + 1`) kept the old value. Migration: declare it `static`.
- **Storing into a whole static array or struct by name is an error (#207)** — `ga = v`,
  `ga OP= v`, `gp = q`, `-> gp`. It wrote the first word (`gp = struct_value` crashed on
  `--legacy`). Migration: assign elements/fields; whole-aggregate assignment is planned.
- **arm64 `--legacy` and `--emit=obj` (`-c`): an inline-asm `in()`/`out()` operand that is not a
  local variable, or a register name other than `x0`–`x30`, is an error (#204)**, as on every
  other backend; it used to be dropped silently.
- **IR: `asm … out(r -> s)` after `*(p as T) -> s` in the same function** is now the
  "constraint variable not found" error that `out(r -> s)` with a static `s` always was; it used
  to write the hidden local of #203.

The two new errors name the store's location (`file:line:col`). Like every code-generation error
they fire in each function the build compiles: the default executable build skips functions
nothing calls, `-c`, `--emit=lkm`, `--emit=asm` and `--emit=ir` compile all of them. No KernRift
program in the surveyed trees (KernRift, ApexRift ×4, CarRift, Morgana_VM, Comp_in_KernRift) and
no compiler output changes; one test fixture (`asmin.kr`, x86 asm) no longer builds for arm64
`--legacy`/`-c`, which nothing does. Bootstrap fixed point 1503600 bytes.

Inline asm (#214, #215, #218, #219), the same policy:

- **`clobbers()` names are checked (#214)**: a name that is not an integer register of the
  target (`memory`, `cc`, `eax`, `xmm0`, `w19`, `lr`) is an error at the name; it used to be
  ignored, so the compiler did not know the block wrote anything. Migration: list the 64-bit
  integer register, or drop `memory`/`cc` — an asm block is already ordered with the memory
  accesses around it and flags are never live across one. Unknown `in()`/`out()` names, already
  errors, now name their location and give the same hints.
- **The stack pointer cannot be an asm `in()`/`out()`/`clobbers()` register (#218)** — `rsp`,
  arm64 `sp`, riscv32 `sp`/`x2`, xtensa `a1`. Migration: move the value through another register.
- **xtensa asm constraints use xtensa register names `a0`, `a2`–`a15` (#215)**; they took the
  x86_64 names, so `in(x -> rcx)` wrote `a1`, the stack pointer. Migration: rename.
- **An arm64 asm `out()` into a variable in a far stack slot, whose block names every one of
  x9–x17 (xtensa: a8–a11), is an error (#219)**: no register is left to address the slot.
  Migration: leave one of them out of the block.
- **arm64 asm cannot use `x18` on macOS or Android (#242), nor write `x18` or the frame pointer `x29` past the
  Windows checks (#246, #249, #251)** — naming `x18` in `in()`/`out()`/`clobbers()`, or an instruction that writes
  it (destination, `stxr` status, second register of a pair/exchange/atomic, `[x18], #n` / `[x18, #n]!`
  writeback; any case; any instruction after a `;` or newline) is an error located at the asm. It is the platform register
  on macOS, the shadow-call-stack register on Android and the TEB on Windows; on Windows the same now holds for
  `x29`/`fp`, the frame pointer every unwind record relies on. Before, Windows refused only lower-case
  first-register and `ldp` writes, exempted `bic` as if it were a branch (#251), and wrongly refused an atomic whose
  first register is only read (#252: no longer refused by this check; the inline assembler does not
  accept `ldadd`/`swp`; it refuses them as not supported). Raw-byte asm cannot be checked and now gets a warning on macOS
  and Android, as on Windows. Linux and bare metal are unchanged. Migration: use another register. No surveyed
  program is affected.
- **An asm string holds exactly one instruction, in lower case, with no comment (#245, #277, #282, #283)** —
  everything after the first instruction (`;`, newline, `\n`, `, lsl #12`, a second operand list, a comment) was
  silently dropped on arm64, on x86_64 for the fixed forms (`mov cr3, rax`, `invlpg [rax]`, `in`/`out`,
  `lgdt`/`lidt`/`sidt`, `ltr`, `gs:` forms) and on riscv32 (`csrr`/`csrrw`); it is now an error at the string, as
  are upper-case letters (other than hex digits) and tabs inside an instruction. Also refused instead of
  mis-assembled: `dsb`/`dmb` options other than `sy`/`ish` (they assembled as `sy`/`ish`, #275); `sp`/`xzr` where
  the encoding means the other register (`add x0, xzr, #1` read SP, `and xzr, x0, #1` wrote SP, #276); writeback
  forms the architecture leaves UNPREDICTABLE and `[xN]!` (#278); immediates that do not fit in 64 bits (they
  wrapped, #279); **register names with leading zeros or more than two digits — `x018` and
  `x18446744073709551634` were x18, `x029` was x29, and they passed the macOS/Android/Windows register checks
  (#280, #287)**; x86_64 numbers that do not fit in 64 bits (#289) and displacements of 2^31 or more (`gs:` forms
  and `[rsp+d]`, #282); text inside a riscv32 operand (`csrr a0 junk, mstatus`, #288); riscv32 raw hex that is not
  exactly eight hex digits (#283). Forms the inline assembler does not encode (unscaled offsets, register offsets,
  literal loads, `w` registers, `fp`/`lr`, shifted operands, other barrier options, mnemonics such as
  `ldadd`/`swp`/`cmp`) now say so at the string. Migration: one string per instruction (`asm { "a"; "b" }`), lower
  case, the supported form, or a raw hex word. No surveyed program is affected.
- **A struct parameter or return type on a routed Windows import, or on an `extern fn` / `@export` fn of a
  riscv32 object, is an error (#307)** — a routed import (the kernel32/ws2_32/bcrypt names bound through the
  import table) was passed the struct in a way Windows does not expect, and riscv32 objects do not follow the
  ILP32 C ABI for struct arguments and returns yet (planned for v2.11.2). Located at the struct type.
  Migration: pass a pointer to the struct.
- **Windows arm64 `--legacy`: a by-value struct argument that overflows the argument registers is an error
  (#293, #295)** — in a `call_ptr` or a direct call; the outgoing argument area was sized for fewer stack
  arguments. Located at the call. Migration: pass a pointer, or fewer arguments before the struct.
- **A static initialiser the compiler would drop or misread is an error (#383)**, located at the
  token after `=`: an array or struct initialiser (`static u64[4] a = [1, 2]`, `= 5`; the static was
  zero-filled), an integer literal into a float static (`static f64 x = 5` read back the integer's
  bits as IEEE-754), a float literal into an integer static (`static u64 n = 7.0` stored the IEEE-754
  bits), and any other non-constant form (`&name`, a `[..]`/`{..}` list on a scalar). One form that
  worked is refused with them: `static f64 z = 0` (0's bits happen to be 0.0's). Migration: write
  `0.0`; set arrays and structs at startup. Real array and struct initialisers are #383b.

These are emergency correctness breakage under ABI_POLICY.md: an ignored or misread constraint
register is a silent miscompile. No surveyed program used `clobbers()`, named the stack pointer
or used xtensa constraints.

### Correctness fixes that can reject previously accepted command lines

**`--target=`, `--emit=`, `--arch=`, `--targets=` and `-g` can no longer silently disagree
(#233, #234/#129, #236, #237, #238).** Rationale (ABI_POLICY "correctness"): each combination
below either wrote a file no system could run or silently ignored a flag you typed.

- `--target=macos` / `--target=windows` without `--emit=` wrote an **ELF** containing macOS/Windows
  code (x86_64 crashed with SIGSEGV on Linux); without `--arch=`, they and `--target=linux|android`
  wrote the default 8-slice fat binary, ignoring the flag. They now build the single-target
  binary LANGUAGE.md §20 always described — Mach-O, PE, Linux ELF, Android PIE (arm64) — byte-
  identical to the matching `--emit=`. `--freestanding --target=macos|windows` keeps the ELF
  container (ABI tests).
- `--target=android` no longer overrides an `--emit=` written before it (`--emit=obj
  --target=android` wrote an Android executable; `--emit=lkm --target=android` failed).
- `--emit=win-arm64`, `mac-arm64`, `elf-arm64`, `linux-arm64` now build arm64 (they built x86_64);
  an `--emit=` spelling that names another architecture than `--arch=` is an error.
- **Stop building:** `--emit=` naming another OS than `--target=` (`--target=macos --emit=pe`,
  `--target=linux --emit=macho`, …); `--targets=` with an unknown, upper-case or empty name (was a
  warning; an all-unknown list built all 8 slices), with `--arch=`, `--target=`, `--emit=`, `-c` or
  `-g`, or given twice with different values; **`-g` wherever no debug information is written** —
  PE, Mach-O, Android, `.o`/`.obj`, `.ko`, `--emit=asm|ir`, fat builds, riscv32/xtensa (no debug
  information was written). `-g` works as before for x86_64/arm64 ELF executables;
  CodeView/PDB and DWARF/dSYM are planned for the next release.

- `--targets=` builds now compile only the slices they ship (#244): a program whose inline asm
  is arm64-only (or x86_64-only) can be fat-built with an arm64-only (x86_64-only) list; it used
  to fail in a slice it was not asked for. A fat build that fails names the failing slice in a
  `note:` line.
- `--asm-strict` is now honoured by fat builds (#253): it was silently ignored there.
- Programs with 9 or more `@builtin_override` functions, or 65 or more functions returning a signed
  integer, can now be fat-built (#254, #256): every fat build counted them once per slice and
  stopped at the limit.
- An explicit `-o a.krbo` is now honoured (#257); it was replaced by a name derived from the input
  file because it equals the internal default.
- **Stop working (they crashed or silently did nothing):** `-o`, `--min-fitness`, `--promote`,
  `--deprecate`, `--reject` with no value (`-o`/`--min-fitness` segfaulted) or with a value that is a
  flag (`krc p.kr -o --arch=arm64` wrote a file named `--arch=arm64`; name such a file `./--arch=arm64`);
  empty `--min-fitness=`, `--promote=`, `--deprecate=`, `--reject=`, `--test-listing=`,
  `--test-sp-site-log=`, `--test-a64-low-limit=`, `--dump-argv-parser=`, `--dump-argv-quoter=`;
  non-numeric or partly numeric `--min-fitness` and `--test-a64-low-limit=` (`12abc` was read as 12)
  (#258). `--mod-abi=`/`--mod-version=` errors now name their own flag
  (#259).
- `--emit=arxmod` errors now name `--emit=arxmod`, not `--emit=arx` (#240).

Migration: (1) a `--target=X` build is now a native binary, not a `.krbo` — run it directly,
not with `kr`; for a fat binary use `--targets=`. (2) `--target=macos` alone is an **x86_64**
Mach-O (Rosetta on Apple Silicon); the old fat output had a mac-arm64 slice — use
`--arch=arm64 --target=macos`. (3) Without `-o`, `krc f.kr --target=windows` writes `f.exe` and
`--target=macos|linux|android` write `f` (was `f.krbo`); `--arch=A --target=windows` writes
`f.exe` (was `f`). (4) Drop `-g` from non-ELF builds, or build an x86_64/arm64 ELF to debug.
(5) Drop `--arch=` next to `--targets=` (it was ignored). Survey: no build in KernRift,
ApexRift ×4, CarRift, Morgana_VM, Comp_in_KernRift or the web playground changes or stops
building.

### Tests / infrastructure

**`make` uses the host architecture (#394).** `build/krc2`, `build-import`, `test`, `check`'s
used-before-init step and `bootstrap` all passed `--arch=x86_64`, so on an ARM64 host `make
build/krc2` replaced the native compiler with an x86_64 one, `make test` built every row for x86_64
and `make check` stopped in `bootstrap`. They now use the host's architecture, and the first-build
seed is `dist/krc-linux-<host arch>`. `dist` builds `krc-linux-x86_64` from source with
`--arch=x86_64` on any host, so its file set does not depend on the host. On x86_64 every rule's
command text is unchanged.

**README's numbers are measured and pinned (#403).** The line counts, stdlib size, binary sizes and
the self-compilation figures were stale. They are now stated rounded, so ordinary commits do not move
them, and `readme_numbers_match_tree` measures each one from the tree. The self-compilation timings
are host-dependent and are no longer described as re-measured.

**`make check` runs every step and fails at the end (#373).** `test` was a prerequisite, so one red
suite row (a known red included) silently skipped the IR-vs-legacy differentials, the cap headroom
gate, the used-before-init invariant and the fuzz run. `check` now runs them all and fails naming the
steps that failed. Each step runs in its own process group: a TERM, INT or HUP to `make check` (a
timeout, a gate harness, a watchdog) stops the running step instead of leaving it, possibly a whole
suite, running after `check` is gone.

**The differential harnesses run each foreign leg under qemu, and count what they skip (#379).**
`tests/diff_ir_legacy.sh` and `diff_ir_legacy_stdout.sh` ran the x86_64 legs directly on every
host. On an arm64 host the kernel refused them, the shell's fallback printed a syntax error and
exited 2, and the stdout harness labelled that `<TIMEOUT/2>` although nothing timed out. Each
foreign leg now runs under qemu-user when it is installed. A leg with no way to run is a SKIP,
decided from the runner and never from an exit code or the program's output; each harness prints
how many legs and how many whole cases it skipped, and with `REQUIRE_FULL_RUN=1` any skip fails the
run. Every leg is bounded by a timeout, a leg that hangs is reported as `TIMEOUT` and always
diverges, and the stdout harness labels a nonzero exit `<RC n>`.

**LANGUAGE.md's reserved-word list is pinned to the lexer (#357).** §3 now also states the
built-in-name rule: a function may not be named after a built-in (unless `@builtin_override`
marks it deliberate), a variable may, and words that only mean something after `@` or inside `asm`
are not reserved. A row compares §3's reserved-word block with every `match_keyword` call in
`src/lexer.kr`, so a keyword added in any call shape and not documented (or documented and not
real) fails the suite.

**The cap headroom gate judges both caps and the bootstrap pin (#338).**
`tests/helpers/cap_headroom.sh` fails at 80% of the token or the node cap; before, only tokens were
gated, against a second copy of the number. CI and `release.yml` bootstrap from the v2.9.0 release,
whose own caps stay 524 288, so the gate also fails at 95% (warns at 80%) of those.
`tests/helpers/token_caps.txt` records the pin, its sha256 and the measured margin between its
counts and the current compiler's.

**A suite never starts inside a suite.** `tests/run_tests.sh` refuses at once (exit 2) when
`KR_SUITE_ACTIVE` is set, and sets it for everything it runs.


**The suite runs cleanly on an arm64 host and on hosts with an address that has no broadcast
(#211, #212, #213).** One helper (`arch_runner` in `tests/run_tests.sh`) now decides how a row
runs an x86_64 or arm64 program: natively on its own architecture, under qemu-user otherwise, and
a counted SKIP naming the missing qemu when neither works (still a FAIL under
`REQUIRE_FULL_RUN=1`). On an arm64 Linux host without qemu-x86_64, ~45 x86_64 rows used to FAIL
with "Exec format error" instead of skipping, and arm64 rows needed qemu-aarch64 even there;
they now skip and run natively respectively. The Linux `sys_net_ifaces_*_broadcast_is_directed`
rows wanted the directed broadcast for every broadcast-capable address and failed on any address
added without `brd`, for which Linux reports 0.0.0.0 — which is what `sys_net_ifaces` returns,
by design. They are now `sys_net_ifaces_*_broadcast_is_the_kernels` and check against
`ip -4 -o addr`; three new rows pin the no-`brd` case without depending on the host. No compiler
or library change.

**Every test script finds qemu under either name (#227).** `tests/helpers/qemu_bin.sh` is now
the one place a test script turns an arch into a qemu-user binary: `qemu-<arch>-static` if
present, else plain `qemu-<arch>` (all Ubuntu 26.04's `qemu-user` ships). Some 50 sites in
`tests/run_tests.sh` and the IR-vs-legacy diff scripts probed the `-static` name alone, so on such
a host their rows skipped or quietly ran one leg. `tests/perf/count_insns.sh` (the #143
instruction-count gate) had its own probe, which also asked for `qemu-arm64` rather than
`qemu-aarch64`; it uses the resolver too. Row `qemu_resolver_single_site` keeps it that way: no
literal `-static` name and no other qemu-user probe in a test script.

**`win_legacy_out_audit` outside a git checkout (#221).** The row counts the git-tracked corpus to
prove it audited all of it; from a `git archive` or tarball copy it now fails at once, naming
#221 and the reason, instead of running ~560 builds first and failing among unrelated reasons.

**The README test-count gate sees the qemu-user rows' tools.** It decides whether a run had every
tool (and so must count every row) from the `command -v <tool>` probes in `tests/run_tests.sh`;
the rows that find qemu through `qemu_bin` named no tool, so on a host without `qemu-aarch64` the
rows that skipped there were reported as unexplained skips of a full run instead of a partial
toolchain. Each `qemu_bin <name>` call now counts as a probe for `qemu-<name>` (row
`readme_count_gate_sees_qemu_bin`).

**The suite keeps all its scratch in one place, and checks there is room first (#250, #261–#264).**
`tests/run_tests.sh` wrote ~1600 literal `/tmp/<name>_<pid>` paths whatever `TMPDIR` said; on a
host whose `/tmp` is a tmpfs with a per-user quota (which `df` does not show) a full run stopped
with "Disk quota exceeded" part-way and lost the rows after it. Every scratch file now lives in
the run's private directory under one root — `KR_TEST_TMP`, else `TMPDIR`, else `/tmp` — removed
at exit and on an interrupt. The root must be absolute, outside the checkout, plain characters
and allow running programs; anything else stops the suite with a message (#262). Before a row
runs, the free space of the root — including a disk or user quota — is checked against
`tests/helpers/tmp_headroom_floor.txt` (measured); `KR_TEST_MIN_FREE_GIB` /
`KR_TEST_MIN_FREE_INODES` lower it on a small host; a filesystem without an inode limit
(btrfs, vfat, tmpfs with `nr_inodes=0`) is not refused for "0 inodes free" (#265), and a kernel
too old to read quotas (before 5.14) gets a warning. The `make check` / CI scripts and
`make bootstrap` (#264: no more fixed `/tmp/krc3_bs` names) use the same root and export it as
`TMPDIR` for their own temporary files (#266); with neither variable set, their paths are
unchanged. The qemu example checkers clean up their logs, dumps and sockets when a
time limit stops them (#261), and `examples/tutorial-btree` puts its database at `argv[1]`, else
`$TMPDIR` (#263).

**The suite and CI work on Ubuntu 26.04 (#228, #229, #260, #268, #272, #322, #323, #327).** No
compiler change: the compiler's output for these rows is byte-identical to v2.11.0's; the
environment changed. (The linked COFF probe's C host, `host.c`, changed, so the probe images that
row links are new.)
- *xtensa boots (#228).* QEMU 10.2.0 (its commit 18727804c065) writes the xtfpga `-kernel` boot
  trampoline before the CPU reset, so `qemu-system-xtensa -M lx60 -kernel <elf>` never reaches the
  image's entry point and the 14 xtensa boot rows timed out. They now boot through one helper,
  `tests/helpers/xtensa_boot.sh`, which adds `-device loader,addr=<e_entry>,cpu-num=0` (works on
  every QEMU from 2.9; checked on 8.2 and 10.2) and refuses, with status 99 and a message, a file
  that is not an Elf32 little-endian Xtensa image. `examples/xtensa/hello.kr` shows the new command
  line. `xtensa_lx60_exit_42` is now counted and skipped like its neighbours when qemu is missing
  (#322: it used to vanish from the run).
- *Wine 10 (#229).* Wine 10 renamed the `+unwind` trace line (`RtlVirtualUnwind2 … base … rva …`);
  `tests/helpers/wine_unwind_chain.py` reads both shapes and nothing looser. Wine 10's
  `RtlCaptureStackBackTrace` no longer appends Wine 9's four NULL slots: the linked COFF probe row
  now expects the native answer (7) and accepts Wine 9's (11 + 4 NULLs). The winedbg-override row
  pins what it exists to prove — the table-less image does not end with the fault status — instead
  of an exit code that varies between Wine builds. The probe row also named its frames by absolute
  address, which is only right at the preferred base; natively (ASLR) every frame came out as
  `main` (#327). The probe now prints each frame's module base and `tests/helpers/probe_chain.py`
  maps the frame relative to it, for the row and for `tests/windows/native_probe.sh`; the native
  `linkprobe` reclassification is gone.
- *Wine logs are never judged as native runs.* Under Wine 10 the fault rows failed with exactly the
  text the native judge accepts as the expected native failure. The suite now prints a
  `wine runner:` header; the Wine-trace helper only prints that text when the runner is native, and
  `tests/windows/native_judge.py` refuses (exit 2) a log whose header is not `native`. Native out
  dirs written before this change have no header and need the judge of their own era.
- *OpenSSH 10.2 (#268).* The native-run scripts take their ssh/scp options from
  `tests/windows/ssh_opts.sh`, which adds `-o WarnWeakCrypto=no-pq-kex` when the local ssh accepts
  it, so the post-quantum warning no longer lands in the rows' stderr.
- *CI (#272, #260, #323).* `ubuntu-latest` (26.04) has no `qemu-user-static`; CI installs
  `qemu-user --no-install-recommends` on both Linux jobs (no binfmt handlers), finds qemu through
  `tests/helpers/qemu_bin.sh`, fails loudly when it is missing, and fails a job on a foreign-arch
  binfmt handler (`tests/helpers/ci_binfmt_check.sh`). The stale `qemu-*-static` symlink step is
  gone. `qemu-system-riscv` is installed, so the x86_64 job runs the 11 riscv32 system rows it had
  been skipping since 26.04 split that package out.
- *Rows that relied on binfmt.* Three rows passed on CI only because the qemu packages registered
  binfmt handlers. The mutant compiler of `m2b_mutant_applies` was built for x86_64 and run directly;
  it is now built for the host. `c1_f244_run_arm64` and the arm64-runner half of
  `krbo_slices_selftest`, now its own row `krbo_slices_arm64_runner_matches`, run the arm64 kr runner
  under qemu, and the runner exec()s an arm64 slice that only the kernel can run: on a host whose
  kernel cannot run arm64 binaries (no arm64, no enabled qemu-aarch64 binfmt handler; tried with a
  tiny program, not read from `/proc`) they are a counted skip naming the reason (a FAIL under
  `REQUIRE_FULL_RUN=1`). The rest of `krbo_slices_selftest` runs everywhere.

## v2.11.0 — 2026-11-10

**Windows can unwind through KernRift code (#143).** PE images and Windows COFF
objects carry `.pdata`/`.xdata`, so a fault in KernRift code is reported with
its stack, and debuggers and `RtlCaptureStackBackTrace` see the callers. A
function sets up a frame pointer only where its stack pointer moves after the
prologue, so executed instruction counts are within 0.05 % of v2.10.0 on IR and
up to 6.4 % lower on `--legacy` (`tests/gates/pe_unwind_perf.sh`); native
timings on the laptop are within run-to-run noise. Checked natively on a
physical Windows 11 x86_64 laptop (a debugger's stack walk chains through each
fault fixture, and the suite's Windows rows run there) and, for arm64, on
GitHub's `windows-11-arm` runner, which walks the same fixtures;
`windows-latest` runs the table-carrying x86_64 binaries. Not fixed: KernRift
code does not preserve the Win64-nonvolatile `rsi`, `rdi` and `xmm6`-`xmm15`
(#160); the suite pins it with its one known red row,
`pe_unwind_host_rsi_across_kr`.

Also in this release: the Windows I/O builtins report failure (-5) instead of 0
or a stale value (#136, #138, #145, #163, #165, #167, #168); one **breaking**
change, a second `static` or `const` of the same name is an error and `@shared`
declares one variable across files; a sweep of silent failures made into errors
(oversized integer literals, multi-character character literals, running out of
stack on Linux and Android, two `kr` runs at once); and a test suite that counts
a skipped row as a skip. 2861 tests; bootstrap fixed point 1501304 bytes.

**CI: the macOS jobs run on `macos-26` and `macos-26-intel`.** GitHub retired the `macos-14` arm64 image. `ci.yml`'s `test-macos` and `cross-platform.yml`'s `test-macos-arm` move to `macos-26`; `cross-platform.yml`'s `test-macos-x64` moves to the native Intel `macos-26-intel`, so the x86_64 test binaries and self-compile no longer run under Rosetta there (the fat-binary job's x86_64 slice still does, on `macos-26`). README's macOS rows say so.

**Fixed: the Wine slot-lock rows no longer race Wine's start-up.**
`runner_windows_slots_are_claimed` waited up to 10 s for its lock holder's file
and then ran the runner whether or not the holder had the lock, and the holder
held it for a fixed 6 s; under load Wine took longer to start, the runner took
slot 0 and the row went red with nothing wrong (and its two-at-once half relied
on a 1 s sleep against a 2 s program).
`legacy_file_open_write_holds_the_file_wine` had the same race. Every overlap is
now a handshake: the holder creates `.\kr-held` once it holds the file and holds
until `.\kr-release` exists; the two-at-once half's first program lives until
`.\kr-go`. A holder that does not report in 60 s is an inconclusive FAIL, never
a run against an unheld slot. tests/windows/native_concurrent.sh runs the same
programs and handshake natively. An interrupted run releases and stops its
holders before the scratch directory is removed (make test's TERM never reaches
them: timeout has its own process group), through the new SUITE_ABORT_HOOK, and
native_concurrent.sh's cleanup releases them before removing the laptop's
directory.

**Fixed: the citation checker reads only files that are part of the tree.**
`scripts/gen-ir-reference-citations.py` walked docs/ and src/ on disk, so on a
working checkout it read the gitignored docs/superpowers/ planning notes, whose
citations are stale by design, and `make gate` failed `ir_reference_citations`
and `ir_reference_citations_refuses_bad_shapes` there while passing on every
fresh clone. When the root is the top of a git work tree it now takes the files
from `git ls-files --cached --others --exclude-standard`: every tracked file,
and the untracked ones git's standard ignore rules (the .gitignore files,
.git/info/exclude, the user's core.excludesFile) do not exclude, so a new doc
not yet added is still checked. An ignored file is neither scanned nor a valid
citation target: a citation of one says it does not exist, as it would in a
clone. git runs without the repo-location variables (a fixed list, the
`git rev-parse --local-env-vars` of git 2.43/2.53 minus its config entries plus
GIT_CEILING_DIRECTORIES and GIT_DISCOVERY_ACROSS_FILESYSTEM, together with
whatever the installed git's --local-env-vars adds), so a hook's GIT_DIR
cannot point it at another repo, while configuration given through the
environment (GIT_CONFIG_COUNT/KEY_n/VALUE_n and the like) still applies, as it
does to git. tests/run_tests.sh unsets the same variables once at the top, with
the four *_PATHSPECS variables, so no row depends on the caller's repo or on
how the caller wants pathspecs read. A root with a .git that git cannot list
(dubious ownership, a corrupt index, a dangling gitdir, no git) stops the
checker with git's message and exit status 2 instead of quietly walking the
disk again. A root without its own .git, alone or inside some other repo, is
walked as before. The refuses-bad-shapes row copies only those files
(NUL-separated) into its scratch tree, and a new row,
`ir_reference_citations_skips_ignored_files`, checks all of it in scratch
repos: ignored, tracked and untracked-not-ignored files, an ignored target, an
excludesFile from the environment, a corrupt index and a dangling gitdir, the
no-.git and nested fallbacks, every location variable git names being
stripped, the two fixed lists agreeing, and a decoy GIT_DIR left untouched and
restored.

**Fixed: a comment in one source file that cites a line of another is checked
too.** `scripts/gen-ir-reference-citations.py` fingerprinted the citations in
docs/IR_REFERENCE.md and the `<NAME>.md:<line>` ones in the prose, but not the
roughly 145 `<file>.kr:<line>` citations in comments under `src/`, and about a
dozen of those named the wrong line (a function's caller instead of the
function, an error path's neighbour instead of the error path, a blank line).
They are corrected and now pinned in `tests/ir_reference_citations.txt` with
the same checks (range, blank line, "the comment at" a line of code, a
backquoted function the line is not in). An example diagnostic in backquotes
and a line named "at <commit>" are not citations.

**Fixed: the `--legacy` Windows `file_open` opens a file for writing with
`FILE_SHARE_READ`, as the IR backend does.** It asked for
`FILE_SHARE_READ|FILE_SHARE_WRITE` on every open, so a second writer could
open a file this handle held. That made the Windows runner's
`.\kr-run-<n>.lock` no lock in a `--legacy` build: two runners could take the
same slot. The read path keeps `FILE_SHARE_READ|FILE_SHARE_WRITE`. Both arches
(x86_64, arm64); a new row checks under Wine that a second `--legacy` writer is
refused while the file is held.

**Fixed: a character literal holds exactly one character or one escape.** The
value used to be the first byte after the quote whatever followed: `'AB'` and
`'ABCDEFGHI'` compiled to 65, `''` to 39 (the closing quote) and a multi-byte
UTF-8 character to its first byte, all silently. Each is now a located error,
"a character literal holds exactly one character or one escape".

**Added: a row that builds the compiler itself for every target and mode.**
All 32 combinations of x86_64/arm64, linux/macos/windows/android and IR /
`--legacy` / `--emit=obj` / `--emit=asm` are built from the compiler's own
sources, so a change one backend cannot compile is caught when it is made.
The only tolerated failure is main's raw-syscall refusal for Windows
`--legacy` / `--emit=obj` (after the merge with main), with exactly its
message.

**Fixed: running out of stack is a clean error.** A source nested deeper
than the stack allows, a small `ulimit -s`, or a `ulimit -v` that stops the
stack from growing killed `krc` with SIGSEGV (status 139) and no message. On
Linux and Android a SIGSEGV handler on its own stack now prints
`krc: out of stack: ...` and exits 1; any other fault still ends in SIGSEGV.

**Fixed: `make test` no longer leaves files in the checkout.** The smoke
programs file_rw and file_size write a side file under a relative name, and
the suite ran them from the repository root, so `krc_smoke_rw.tmp` and
`krc_smoke_size.tmp` stayed there after every run. They now run in a scratch
directory (as `tests/smoke/run.sh` already did); a row checks the root.

**Fixed: an interrupted test run no longer leaves qemu images behind.** On
INT/TERM/HUP the suite removed only its `/tmp/krc_*` scratch paths, so the
qemu rows' `/tmp/uprov_<pid>.img`/`.log` and similar stayed. It now removes
every `/tmp/<name>_<pid>` name the suite uses, read from the suite itself.

**Fixed: the citation checker reads what a citation says, and covers .md
files.** A citation can point at a line that exists and has not moved and
still be wrong: IR_REFERENCE's "the comment at `src/ir.kr:N`" named a line of
code beside the comment it meant. `scripts/gen-ir-reference-citations.py` now
refuses "the comment at" a line that is not a comment, and a citation that is
neither inside nor mentions the function named in backquotes just before it.
It also fingerprints every `<NAME>.md:<line>` in the prose (top-level and
docs/ Markdown, src/, tests/run_tests.sh), so a citation into STDLIB.md or
LANGUAGE.md that goes stale fails `make test`. The citations it found wrong
were corrected first.

**Fixed: an integer literal that does not fit 64 bits is an error.** The
literal parser accumulated without a carry check, so `0b` followed by 65
ones, `0x1_0000_0000_0000_0000` or `18446744073709551616` compiled to a
wrapped, plausible, wrong value. Every base now stops the compile with a
located "integer literal does not fit in 64 bits". The largest value that
fits, written in any base, still compiles.

**Fixed: two `kr` runs at once no longer collide.** The runner wrote every
extracted program to one fixed path (`/tmp/.kr-exec`, `.\kr-run.exe`,
`/data/local/tmp/kr-exec`), so a second run failed with "kr: failed to
create temp file" (the first run's program was executing it) or replaced the
bytes the first was about to run. Linux and Android now execute from an
anonymous memfd, or else from a file created exclusively under `$TMPDIR` and
unlinked before the exec; macOS runs a per-run file under `$TMPDIR` as a
child and removes it; Windows uses the first of 64 names no running program
holds; the Termux wrapper hands the runner a per-run `mktemp` file and
removes it. See LANGUAGE.md §20.

**Fixed: the runner's child route, Windows route and allocations.** With
`SIGCHLD` ignored by whoever started `kr`, the child route (macOS, and Linux
without `execveat`) exited 0 whatever the program returned: the kernel reaped
the program and the failed wait read as success. `kr` now sets `SIGCHLD` to
its default while it waits, and a fork or wait that fails is an error (exit 1)
-- including a failed fork on macOS, which returns its errno where the pid
should be. On Windows a second run could rewrite `.\kr-run-<n>.exe` between
the first run writing it and its program starting; each slot is now claimed
by a lock file held until the run ends, and a short write is an error. Every
allocation in the runner is checked ("kr: out of memory"). The Termux
wrapper's per-run file now goes under `$TMPDIR`, else `/tmp`, never the
current directory.

**Fixed: a skipped test row is no longer counted as a pass, or not counted
at all.** `tests/run_tests.sh` had about 120 skip sites outside `skip_row`:
48 added to PASS while printing SKIP (every Wine row without Wine through
`wine_na`, the qemu, python3, readelf and x86-only rows, the README count gate
on a partial run, and the arm64-host duplicates), 4 passed a row one of whose
legs never ran (`os_prune_arch_hosted_runs`, `vga_attr_packs_bg_high_fg_low`,
`esp32_hello_image`, `call_args_25_arm64`), and 68 printed SKIP without
counting the row at all. A box without Wine or qemu therefore reported a clean
run. Every one now goes through `skip_row`, which counts it in a SKIP total
(the results line reads `P/T passed, F failed, S skipped`); `make gate`
(`REQUIRE_FULL_RUN=1 make test`) turns every skip into a FAIL that names the
missing tool, for merge and release gating; no CI workflow sets it. The alias rows that used to "skip" on an arm64 host now run
their second leg on x86_64 under qemu instead. A tripwire row,
`no_skip_counted_as_pass`, reads the suite as text (line by line, joining
`\` continuations; it is not a shell parser) and fails on output that says
skip anywhere but `skip_row`, unless it is a failure message (`FAIL: ...` or
`name: FAIL ...`), and on any assignment to PASS on the line of, or next to,
output saying a leg did not run. Output includes echo and printf (piped,
tee'd or redirected, also `\echo`, `/bin/echo`, behind `command`,
`builtin`, `env`, `xargs`, `timeout N`, `stdbuf`, `nice` or a leading
redirection, and, as a fallback, an echo or printf word anywhere in a
command's unquoted text), `cat`/`tee` heredocs not
written to a file and here-strings, the echo inside an `eval` or an `sh -c`,
and the arguments of helpers and aliases defined above that echo them
(loggers, and PASS helpers such as `t10_ok` and `c7_ok`, whose reason must not
say a leg did not run).
Its known misses include skip wording built in a variable, a PASS assignment
more than one line from that wording, a heredoc written to a file, and a line
marked `# tripwire: not a skip`; a second row,
`skip_tripwire_catches_each_bypass`, runs the scanner over a fixture for each
bypass review has found (44 so far) and a fixture of non-skips. (An earlier
version of this entry said thirty sites; the first commit converted 23.)

**Fixed: on Windows the I/O builtins report failure, and fds 0..2 are the
standard handles everywhere (#136, #138, #145, #163, #165, #167, #168).**
`read`/`file_read`, `write`/`file_write` and `file_size` used to report a
failed Win32 call as 0 -- which is also end of file and a 0-byte write -- or,
for `file_size`, as whatever the stack slot held, so no caller's error branch
was reachable. They now return the count (0 at end of file), or **-5 (-EIO)**
for every failure, on all four Windows backends (x86_64 and arm64, IR and
`--legacy`, which is also the `--emit=obj` path): a read or write that fails
after moving data returns the count, as `read(2)` returns a short count; a
read that ends with ERROR_BROKEN_PIPE -- the writer of an anonymous pipe has
closed, the end of every `type x | prog.exe` -- is still 0. The cause is left
in `GetLastError()`, so `sys_last_errno` still reports it. File descriptors 0,
1 and 2 are the standard handles for every I/O builtin on every backend:
`--legacy` used to read nothing from `file_read(0, ...)`, print nothing from
`file_write(1, ...)`, and send every `write()` fd -- a file handle included --
through GetStdHandle, so `write(h, ...)` to a file wrote nothing; `file_size(0)`
was a stale stack value on x86_64 and 0 on arm64. The import table is unchanged (GetLastError was
already imported), `print`/`println`/`print_str`/`println_str` output is
byte-identical, and non-Windows output is unchanged.

**Fixed: `--legacy` Windows `file_read` returned 0 for every read, and could
crash, in a function with a few reads or enough locals (#162).** Its
`lea r9, [rsp + bytesRead slot]` truncated the slot offset to a signed byte:
past 0x80 ReadFile wrote its count below the stack pointer or over a live
local, the read reported 0, and the corrupted frame could fault.

**Fixed: on Windows, `alloc` of a size within 7 of 2^64 returned a non-null
pointer to a few bytes (#171).** The size + 8 header add wrapped to a 1..7-byte
mapping; such a size now returns 0. The same wrap exists on Linux, macOS and
Android (mmap of 1..7 bytes succeeds) and is not changed in this release
(#172).

**Fixed: the compiler's `read_exact` counted a failed read, and `kr` crashed on
a `.krbo` it could not open (#170).** When `file_size` and `file_read` failed
with the same errno, the failure passed as a complete read; a missing `.krbo`
made the runner segfault. Now a failed read is a short read, and `kr` reports
`error: cannot open '<path>'` and exits 1.

**Changed: Windows unwind tables and frames (#143).** Windows can now unwind through every KernRift function, so a fault is reported with its stack, and `RtlCaptureStackBackTrace` and debuggers see the callers. Everything below except the listing fix applies only when `target_os == 2`; every other output is byte-identical to the previous compiler, apart from that fix in arm64 `--emit=asm` listings.
- PE images and the Windows slices of a fat build carry `.pdata` (one RUNTIME_FUNCTION per function) and `.xdata` after `.idata`, with DataDirectory[3] set; COFF objects (`--emit=obj --target=windows`) carry `.pdata`/`.xdata` with relocations, except a statics-only module, which stays one `.text` section.
- A function whose SP moves after its prologue sets up a frame pointer (`rbp` on x86_64, `x29` on arm64); every other function is described relative to SP, with `rbp` an ordinary callee-saved register in x86_64 IR code. arm64 Windows frames pad and pair their save area to 16 and restore in exact reverse order; legacy code folds the shadow space and outgoing arguments into the fixed frame. Windows `main`'s command-line block runs after the prologue. Instruction counts against the previous compiler: within +/-0.05 % on IR, unchanged to 6.4 % fewer on legacy (tests/gates/pe_unwind_perf.sh).
- New compile errors on Windows: a `@naked` body whose lowering moves RSP/SP or writes the frame register (on arm64: any call); `--legacy` `@naked`; inline asm that writes `rbp` (x86_64) or `x29`/`x18` (arm64), including `leave`, `pop rbp`, load pairs and constraints (raw-byte asm gets a warning); an arm64 function over 1 MiB or a frame area of 256 MiB. In a fat build they fire only when a Windows slice ships.
- A Windows `@naked fn main` gets no command-line sequence: `cli_argc` stays at the sentinel and `cli_argv` is 0 (was the raw command line).
- `--emit=asm` prints an arm64 add/sub immediate's `lsl #12` (it was dropped, so `sub sp, sp, #1, lsl #12` printed as `#1`), on every target; the machine code is unchanged.
- Documented, not fixed (#160): KernRift code does not preserve the Win64-nonvolatile `rsi`, `rdi` and `xmm6`-`xmm15`; C callers must treat them as clobbered (LANGUAGE.md, Appendix A). Pinned by the known-red row `pe_unwind_host_rsi_across_kr`.
- Hidden test switches, not in `--help`: `--test-no-unwind` (emit no tables, for negative controls), `--test-listing=`, `--test-sp-site-log=`, `--test-out-audit`, `--test-coff-reloc-limit=`, `--test-a64-low-limit=`, `--test-a64-pe-header-0x200`, and the selftests `--selftest-win-sp-neutral` and `--selftest-a64-win-sp`.

**Added (std): sys_net_ifaces and sys_ioctl** -- the IPv4 interface list (address, netmask, directed broadcast, UP/BROADCAST/LOOPBACK flags) on Linux/Android via SIOCGIFCONF and on Windows via `WSAIoctl(SIO_GET_INTERFACE_LIST)`, so a multi-homed client can send one directed broadcast per interface. macOS and none: -ENOSYS.

**Added: PE import ws2_32 `WSAIoctl` (slot 45).** bcrypt's `BCryptGenRandom` moves to 47; slots are internal to each binary and every row keys on the import NAME. The `.idata` table is 2371 of its 4096 bytes. It is the first nine-argument import: the suite pins its Win64 frame (80 bytes, stores at rsp+32..64) and its arm64 ninth argument at [sp].

**Added (std): sys_sendto, sys_recvfrom, SO_BROADCAST and sys_connect_timeout** -- datagrams with an address and a connect with a deadline that always leaves the socket blocking, for arsh discovery.

**Added (std): sys_getenv (args.kr), sys_mkdir, sys_rename, sys_chmod, sys_file_mode and sys_last_errno (sys.kr)** -- the file and environment calls arsh's profile store needs on Windows, with GetLastError() mapped to Linux errno values (32 sharing violation -> EBUSY, 183 already exists -> EEXIST, unknown -> EIO).

**Added: five PE imports for arsh Stage 1b and discovery -- kernel32
`GetLastError` (slot 22) and ws2_32 `sendto`, `recvfrom`, `ioctlsocket`,
`getsockopt` (41-44).** Every later ws2_32/bcrypt slot moves by one or five;
slots are internal to each binary and every row keys on the import NAME. The
`.idata` table is 2323 of its 4096 bytes. The externs are declared in
`std/win32.kr` under the `_kr_w32_` prefix.

**Fixed: `byte` and `addr` are real type aliases again -- `uint8` and
`uint64` -- in every type position, and still ordinary names everywhere else.**
LANGUAGE.md has listed them as aliases since they stopped being keywords (as
reserved words they broke every program with a variable named `addr`), but
nothing resolved them: `byte` was an UNKNOWN name, so it took 8 bytes in a
struct field, a static array element or a pointer cast
(`struct { byte a  uint8 b }` was 9 bytes, `*(p as byte)` read 8), and a
`byte` local was refused as an undeclared identifier. A pass in the parser now
rewrites a `byte`/`addr` written as a TYPE -- a local, static, field,
parameter, return, array element, slice element, cast, `sizeof`, `type`
alias target or device register type -- to exactly the token `u8`/`u64` lex
to, so every later stage sees the keyword; `addr` as a variable, parameter,
field (`p.addr`), function, array (`*(addr[i] as uint32)`), pointer-load
destination (`*(p as T) -> addr`) or a declaration's name followed by another
statement on the same line (`uint64 addr  x = 4`) or an f-string
interpolation (`f"{addr}{x}"`) is untouched. Neither name
can be declared as a type of your own (`type byte = ...`, `struct addr`,
`enum byte` are refused, located, as `type u8 = ...` is) -- otherwise the
alias would silently override the user's definition. The pointer-load
destination (`-> name`) must now be an identifier (it took any token). A
program spelled with the aliases now compiles to the same bytes as the one
spelled `u8`/`u64` (a test row compares them on both arches), and `@shared`
merges `byte` with `uint8` and `addr` with `uint64`. Compatibility: every
`.kr` file in KernRift (std, examples, tests) and in ApexRift that compiled
before compiles to the same bytes -- none wrote either word as a type -- and
both ApexRift kernel images are byte-identical. (`src/parser.kr`,
`p_alias_types`.)

**Breaking: a second `static` or `const` of the same name is now an error, and
`@shared` is how two files declare one variable.** Previously-compiling source
can stop compiling. Until now a second declaration of a name -- in another file
of the import graph or in the same file -- silently became the SAME variable as
the first: the first initializer was kept, the second dropped, and conflicting
types were accepted. ApexRift carried a live bug of exactly that shape (the
local console's escape-sequence state and the remote shell's were one variable,
because two files each declared `ansi_state`); a sweep of every KernRift and
ApexRift build input found 11 such duplicates, none deliberate. No
deprecation period: the silent merge was itself a correctness bug
(ABI_POLICY's emergency clause). Now:

```
b.kr:3:15: error: duplicate static `count` (first declared at a.kr:7); rename one, or mark EVERY declaration `@shared` if they are meant to be the same variable
k.kr:2:14: error: duplicate const `K` (first declared at k.kr:1); keep one definition
```

When two files really mean one variable, mark **every** declaration
`@shared static`. The set is accepted only if all declarations carry `@shared`,
all have the identical type (type, array size and array-ness, element size,
struct type) and at most one has a non-zero initializer, which is then the value
wherever it is written; a mixed set, a type mismatch or two initializers is an
error. Types compare as types, not spellings: every alias in LANGUAGE.md's
table is its type (`u64`/`uint64`/`addr`, `u8`/`uint8`/`byte`, `float`/`f32`),
while a type written as a name -- a struct or a `type` alias -- matches only the
same name.
`@shared` applies to `static` only: consts are never shared, and `@shared` on a
const or a function is refused. The consequence for the standard library:
`std/args.kr` declares `cli_argc`, `cli_argv` and `cli_envp` `@shared`, so a
program that imports it and also declares one of those names must write
`@shared` on its own declaration too -- a plain redeclaration is refused with
that advice. (`src/parser.kr`, `src/codegen.kr`; `docs/LANGUAGE.md` §10.)

**Fixed: a variable's declared type was ignored when its initializer was a float
(check C11).** Both directions were silently wrong:

```kr
f64 x = 3.5
uint64 n = x        // printed 3.500000; `n + 1` was a FLOAT add against an
                    // integer literal; `m + n` with a real integer m was an
                    // INTEGER add of the f64 bit pattern -- 4615063718147915776 + 7
f64 y = 5           // printed 0.000000 -- the integer 5 read as an f64 bit
                    // pattern is a denormal near zero
```

The variable inherited the initializer's float kind instead of taking its declared
one, so the same `n` behaved as a float in one expression and as an integer in the
next depending on what it was combined with. `n + 1` is the nastiest of the three:
the answer *looks* unchanged, because the integer `1` reinterpreted as an f64 is
almost zero. KernRift already refused this mix *inside* an expression — "Mixing
float and integer in one expression is a compile error" — and the declaration was
the same mistake in a position nothing checked.

**Only one direction is refused in general, deliberately.** `tc_expr_kind`
consults `fn_ret_float_lookup`, a table of *user* functions, so it reports
`int_to_f64(6)` as an integer; a general "declared float + integer initializer"
rule would reject `f64 a = int_to_f64(6)`, which is correct code and an example in
`docs/LANGUAGE.md`. So a float initializer in an integer variable is always
refused — a builtin misreported as integer merely means no error fires, a safe
false negative — while an integer initializer in a float variable is refused only
when it is literally an `IntLit`, which no call can be. The test row asserts the
six accepted forms as well as the three refused ones, because that asymmetry is
what stops the check being tightened into a false positive.
(`src/type_check.kr`.)

**Fixed: the `@naked` return-type refusal suggested an edit that could not be
made.** `@naked fn readctr() -> uint64 { asm { "mrs x0, cntvct_el0" } asm { "ret" } }`
was refused with *"function may not return a value on all paths — add a final
else/return after the conditional"*. There is no conditional: the all-paths-return
check runs before naked-ness is considered and its message assumes the ordinary
cause, so the only edit it named was impossible. The refusal itself stands —
nothing can verify that hand-written asm sets the return register — but it now
says which rule refused and points at the form that works, an ordinary function
with an `out()` constraint. The ordinary case keeps its own advice, and a test row
asserts both messages **and** that the recommended form compiles and runs, because
a diagnostic pointing at something that does not work is worse than one pointing
at nothing: arm64 `in`/`out` constraints were "documented, not implemented" for
weeks. (`src/analysis.kr`.)

**Fixed: `fn_addr(name)` blamed a function nobody had written.** The lowering took
`ast_data1` of whatever the argument was and handed that token to the resolver,
which strips the quotes it assumes are there — offset + 1, length − 2. So
`fn_addr(target)`, the spelling every other language would use, became the name
`arge`: the first and last characters of `target` removed. The compiler then said
`error: fn_addr: undefined function 'arge'` **with no location**, sending the
reader to look for a function that had never existed. It now refuses a
non-string-literal argument with a located error and a caret under the argument,
and says what to write instead. The string-literal form and the message for a
genuinely absent name are unchanged. (`src/ir.kr`.)

**Fixed: `krc check` rejected correct programs — the critical region did not end
at the `release`.** `crit_find_alloc` was handed one statement and then followed
`ast_next` from it, so a search started at one statement ran on through every
*later* statement in the same block. Its caller only asks while the region depth
is above zero, so an `alloc` written **after** the matching `release` was
reported as being inside the region, and a `defer` placed before an `alloc`
reported that one allocation **twice**. Both were fatal, because this pass stopped
being advisory: a program doing nothing wrong failed `krc check` with exit 1. The
sibling walk is still needed — `ast_child` and the data2/data3 slots are list
heads — so it moved to `crit_find_alloc_list`, and the entry point now examines
one node and the subtree below it. (`src/analysis.kr`.)

**Fixed: every `f32` built-in returned `0` for a float literal.** `sqrt_f32(16.0)`
answered `0.0` while `sqrt_f32(x)` for an `f32` `x` answered `4.0`, on both
backends. A float literal is materialised as an `f64`; handed straight to an
`f32` operation it was read as the low 32 bits of that pattern, which for
`16.0` are all zero — so the failure was a plausible number, not a crash.
`f32_to_f64` and `f32_to_int` had it too. The argument is now narrowed by its
own fkind, so an `f64` *variable* is converted rather than reinterpreted as
well. (`src/ir.kr`, `ir_lower_expr_as_f32`.)

**Fixed: parse errors said `got token` instead of naming the token.**
`tok_kind_name` covered 52 of the token kinds and fell through to the bare word
`"token"` for the rest — including `at` and `device`, which are the keywords
least likely to be recognised as keywords by whoever just used one as a variable
name. Every operator, every compound assignment, `extern`, `sizeof` and the
sized integer aliases were also anonymous. The table is now complete.

**Docs: the stale-claim sweep.** Every figure below was re-measured on this
tree rather than carried forward.

* `docs/GRAMMAR.md` said binary literals and `_` digit separators were **not
  implemented**. Both work — `0b101` is 5, `1_000` is 1000, `1_0.5` is 10.5 —
  and the lexical grammar now has `BIN_LIT`, the separator in every numeric
  production, and the error-token rules for a prefix with no digits. Octal and
  `\u{...}` really are still missing and now say so on their own. Its keyword
  list held 39 of the 51 keywords (`defer`, `import`, `loop`, `f16` and the
  eight long integer spellings were absent) and its built-in list named seven
  things that do not exist — `mmap`, `munmap`, `open`, `close`, `syscall`,
  `memcmp`, `memzero` — while omitting about thirty that do. Both lists are now
  checked to be byte-identical to `src/lexer.kr` and `src/analysis.kr`.
* `docs/EFFECT_SYSTEM.md` contradicted itself: a banner saying all five passes
  are implemented and fatal, and three paragraphs later four of them marked
  *Not implemented* with the fifth "advisory ... exit status stays 0". The
  banner was right. The body, the reproducer's transcript and the roadmap are
  rewritten against measured output, including which of the two documented
  escape hatches is now closed (a declaration) and which is still open (a
  nested block).
* `docs/ARCHITECTURE.md` put the self-compile at "near 48%" of the token cap.
  It is at **66%** — 350,849 of 524,288 — so the headroom to the 80% failure
  line is 14 points, not 32. `src/format_arx.kr` was missing from the source
  tree listing entirely, and the container list named four formats out of
  thirteen emit modes.
* `docs/STDLIB.md` and `README.md` said the standard library had 39 modules and
  590 functions; it has **52 and 704**. `README.md` contradicted itself, saying
  52 in one paragraph and 39 in three others. `std/sha256.kr` had a section but
  no row in the module index.
* `README.md`'s self-compilation figures were a stale run: 328,104 tokens and
  1.12 MB are now 350,849 and 1.22 MB, and the legacy/IR timing table is
  re-measured on the same machine it was first measured on.

**Docs.** `docs/LANGUAGE.md` gained a reserved-words list (all 51, checked
against `src/lexer.kr`), and the float/conversion built-ins, `bit_toggle` and
`call_ptr_f64` — which existed and were documented nowhere. The atomics section
no longer shows `atomic_cas`'s result as `old`: it returns 1 on success, not the
previous value, and the ARM64 lowering is `LDAXR`/`STLXR` (acquire/release), not
plain `LDXR`/`STXR`.

## v2.10.0 — 2026-08-14

**The release where bare metal stopped meaning QEMU.** A KernRift program,
compiled by KernRift, boots from a USB stick on a physical AMD Ryzen 9 7900X
with no operating system underneath it and prints to VGA text memory. It prints
the CPU's own brand string out of `CPUID`, so the result cannot have been
produced under emulation — under QEMU that line reads `QEMU Virtual CPU
version 2.5+`. See `tests/target_none/boot/hw_sentinel_x86.kr` and the "What is
actually proven" table in the README.

Three more results moved off "CI says so" and onto real devices: the compiler
**self-compiles to a bootstrap fixed point on a physical Android handset**
(Redmi Note 8 Pro, under bionic — CI can only run those binaries under the
glibc loader), the same on a physical Windows laptop, and a KernRift-emitted
**kernel module loads into a running Linux kernel** and executes in kernel
space. None of that is reproducible from CI, and the README says so per row.

### Silent miscompiles fixed

Every one of these produced a wrong answer with no diagnostic. Several had
been latent for a long time.

* **`bool` and `char` were treated as float classes on both IR backends** —
  the shipping default. `bool b = true; b * 2` gave **0**; `char c = 'A';
  c / 5` gave a 19-digit number. Hidden for years because `+` and `-` are
  bit-exact on two small integers reinterpreted as f64 denormals; only `*`
  and `/` expose it.
* **`@naked` bodies clobbered callee-saved registers** (IR). An interrupt
  stub silently destroyed `rbx`, `r12`, `r13` and `r14`. Reported from a
  downstream OS where it corrupted a filesystem lookup roughly 15% of the
  time and read as a filesystem bug.
* **Float pointer dereference moved nothing on legacy.** `*(p as f64) = 2.5`
  wrote **zero**; the loaded value never reached the float register class.
  Three separate causes, including compound `+=` emitting no arithmetic at all.
* **A stale internal float flag misfiled the next argument** (legacy). After
  any float statement, a following string-literal argument was passed in an
  XMM register, so arguments arrived shifted. Caused a SIGSEGV in a shipped
  example.
* **File-scope struct statics silently lost data**, and `static Point[10]`
  reserved 80 bytes instead of 160 — elements 5+ aliased other statics.
* **`/=`, `%=`, `<<=`, `>>=`** discarded their result or emitted nothing on
  the legacy backends.
* **Builtin and store scratch slots collided.** Nested calls overwrote each
  other's parked arguments; f-strings segfaulted.
* **`for i in a()..b()`** re-evaluated the end bound every iteration, and
  compound assignment evaluated its index twice — both observable through
  side effects.

### Language and semantics

* **Evaluation order is now defined**: left-to-right, address before value.
  Previously unspecified and divergent between backends. Documented in
  `LANGUAGE.md` and `UNDEFINED_BEHAVIOR.md`.
* **f-string literal segments now take a plain string's escape sequences.**
  `f"a\nb"` printed a literal backslash-n before. `{{` and `}}` never escaped
  a brace despite the docs saying so, and `\"` was a parse error.
* **`main`'s exit status is no longer whatever the last statement left
  behind** on the legacy backends — falling off the end, or a bare `return`,
  now exits 0. An explicit returned value is unchanged.

### Bare metal and the standard library

* Bare-metal `std/` modules: VGA text, PS/2, serial, PCI, IDT with fault
  reporting, mouse, framebuffer, fw_cfg, gzip, and an allocation-free `cstr`
  for `--target=none` where `alloc` is refused.
* The standard library is now **35 modules (~8,600 lines)**, up from 19.
* **`--emit=fatimage`: ONE boot image with several boot paths.** The same file
  boots as an x86_64 multiboot kernel, as a UEFI application, and as an arm64
  raw `Image` — verified by booting all three under QEMU from one artefact, not
  by inspecting it. The compiler drives its own codegen once per architecture
  and composes the result; `--slice=<arch>:<file>` adopts a prebuilt image for
  an architecture whose program is a different source, which is the case the
  real consumer has. The offset-0 collision between PE's `MZ` and arm64's
  executable first word is resolved with `0x91005A4D` — `MZ` to firmware,
  `add x13, x18, #0x16` to a CPU. See `examples/images/` and the
  `--emit=fatimage` section of `docs/LANGUAGE.md`, which also records what
  booting *cannot* prove (QEMU reads the whole file regardless of the header's
  `image_size` or the multiboot `load_addr`, so no boot here witnesses either).

### Honesty

* The README opens with a **"What is actually proven"** table: five statuses,
  per target, distinguishing real hardware from CI from emulation from
  deliberate scope boundaries. Where it and any other claim disagree, that
  table wins.
* A documentation audit removed a large number of false claims — block
  comments that were documented but never implemented, an effect system whose
  analyses have zero call sites, barrier guarantees the ARM64 backend does not
  emit, and stale counts throughout.
* **Six of those claims are now pinned by tests** and go red when they rot,
  which is the only reason the rest will stay true.

**1382 tests**, bootstrap fixed point, boot gate 59/0/0, and full IR-vs-legacy
differential parity.

## v2.9.0 — 2026-08-06

A bare-metal release. Six sub-projects take the compiler from "provably safe
under static analysis" (`--target=none`'s original static refusals) to
programs that actually boot: a raw-image emitter with a QEMU boot gate,
compiler-emitted entry stubs, an arm64 Linux `Image` header, a UEFI PE
application, and a from-scratch x86_64 reset-vector image.
**Everything bare-metal here is QEMU on one machine, emulated** — none of it
has run on real hardware or real firmware, and Secure Boot is measured
**incompatible**, not merely untested.

Alongside that: eight defect fixes that change what compiles, and a
correction to 17 sites that claimed the IR is SSA. It never has been.

### Bare metal

- **`--target=none`**, refusing every OS-bound construct (raw syscalls,
  `--legacy`, OS-bound `--emit=` modes) and routing `print`/`println`/
  f-strings/`alloc` through pluggable write/alloc providers (16550 UART,
  PL011, a bump heap) instead of a host OS.
- **`--emit=image`**, raw headerless flat-binary emission, plus a QEMU boot
  gate (`tests/target_none/boot_gate.sh`) that boots the compiler's own
  artifacts on x86_64 (multiboot long-mode loader + COM1 16550) and arm64
  (virt + PL011) and requires a computed sentinel value on the wire, not
  just "QEMU didn't crash".
- **Compiler-emitted entry stubs** (`--stack-top`), so a `--target=none`
  binary no longer needs a hand-written loader to set up a stack before
  jumping into `main`.
- **The arm64 Linux `Image` header** (`--image-header`), so an arm64
  `--target=none` build can be handed directly to a Linux boot loader's
  `Image` convention.
- **`--emit=uefi`**, producing PE32+ EFI applications that boot under QEMU's
  OVMF (x86_64) and AAVMF (arm64) — booting verified under emulated firmware
  only. Secure Boot is measured incompatible.
- **`--reset-vector`**, a 64 KiB x86_64 image that boots straight from the
  CPU reset vector under `qemu -bios`, with no external toolchain at all: no
  GNU `as`, `ld`, `objcopy`, no `--defsym`. The compiler emits the 16-bit
  real-mode entry, the 32-bit and 64-bit stage transitions, and the fixups
  itself.

### Fixed

- **`call_ptr` silently dropped arguments 7+, and their side effects with
  them.** `call_ptr(p, 1, 2, 3, 4, 5, 6, bump(77))`'s 7th argument was never
  collected on the IR backend (`bump`'s write never happened), and evaluated
  but never loaded into any register on `--legacy` (its side effect ran, the
  value just went nowhere). Both x86 backends now refuse a 7th `call_ptr`
  argument with a named diagnostic instead of silently dropping it. `>6`
  support is not implemented — that is separate, queued work. **arm64 is
  unaffected on either backend**: `codegen_aarch64.kr`'s `call_ptr` lowering
  already spills correctly past 6 arguments and was never capped.
- **An unresolved `extern fn` produced a running binary with a wrong answer,
  differently per backend, with no diagnostic.** The IR backend synthesized
  a stub that returns 0 for every call; `--legacy` fell through with the
  call's own argument still sitting in the return register, so the call
  silently returned its argument back to itself. Now a hard error wherever
  the extern is DCE-live and the output is directly executable
  (`elfexe`/`macho`/`pe`/`android`/`image`/`uefi`); `obj`/`asm`/`ir`/`lkm`
  stay exempt because those outputs are resolved by a later linker or
  loader.
- **`--image-header=`, `--reset-vector=`, `-c=`, `-h=` were silently
  ignored.** The `=value` form parsed as nothing and fell through to
  whatever the bare flag meant, so `--reset-vector=1` quietly produced a
  *multiboot* artifact instead of a reset-vector image, and `-c=1` an
  executable instead of a `.o`. All four now refuse instead of guessing.
- **`--debug` silently emitted no array bounds checks wherever arm64 legacy
  codegen was selected** — not just under `--legacy --arch=arm64`, but on
  every route that reaches that codegen (`--emit=obj`, `--emit=lkm`, and the
  fat-binary path's arm64 slices). `codegen_aarch64.kr` has no bounds-check
  machinery at all; `uint64[4] a; a[99]` printed a garbage value and exited
  0 with no diagnostic. The combination is now refused, derived from the
  actual codegen dispatch condition rather than enumerated by hand.
  **The cost is real and is stated, not hidden**: `codegen_aarch64.kr`'s
  overflow/null-pointer/divide-by-zero `--debug` guards DO work correctly on
  that backend, and refusing the combination makes those unreachable too —
  the checks are all-or-nothing per backend build, not selectable per
  check. Implementing arm64 legacy bounds checks stays queued; when it
  lands, this refusal comes out.
- **`IR_MODULE_PATH` (op 146) was dead-code-eliminated despite writing
  through its buffer argument.** `ir_opt_is_side_effect` didn't list it, so
  a `get_module_path()` call whose length result went unused was deleted —
  even though the call writes the resolved path the Windows stdlib search
  depends on. A `--target=windows` build with the result unused came out
  byte-identical to one with no call at all.
- **18 wrong `write()` byte lengths** (14 in `living.kr`'s `lc` report, 4 in
  `analysis.kr`'s kernel-safety diagnostics) — 7 of them over-read past the
  string's own NUL, writing a stray NUL byte into the output; the rest
  truncated by a byte, most often eating a leading newline or a trailing
  space in a report label.
- **`fn f() -> f32 { return 1.5f }` no longer fails type checking.** Sema
  reported every float literal as `f64` regardless of the `f` suffix, so the
  return-kind check saw f32-declared against f64-actual and rejected it —
  while the identical literal bound to an `f32` local first passed, because
  there the local's declared kind was consulted. The `f` suffix now types the
  literal as `f32`, matching what the IR already does (it lowers a suffixed
  literal with an explicit `IR_F64TOF32`).
  - As a consequence the check now also fires on the reverse mismatch,
    `fn f() -> f64 { return 1.5f }`, which previously compiled and was a
    silent miscompile: the callee left f32 bits in `xmm0` and a non-inlined
    caller read them as `f64` (returned `0.0` for `1.5f`).

### Honesty corrections

- **The IR is not SSA, and never has been.** `IR_PHI` has a declaration and
  a printer (arm64's case is a no-op, "handled by regalloc") and *zero*
  `ir_emit(IR_PHI...)` construction sites anywhere in the compiler: the IR
  is linear three-address code over unbounded vregs, and named variables
  reuse one vreg across assignments, so no phi is ever needed and none is
  built. 17 sites said otherwise and are now corrected — `--help`'s
  `--emit=ir` line, file-header comments, and the `docs/` tree, including
  two optimizer-pass comments that used "SSA" as an algorithm's
  *justification* rather than a restatement (the DCE mark phase and the ROR
  matcher actually depend on temporaries being single-assignment, not on
  canonical SSA form — both now state the narrower, true premise).

### Breaking

- **CLI flag values (`--arch=`, `--emit=`, `--target=`, `--target-arch=`) now
  match exactly instead of by prefix.** Previously `str_starts_with` accepted
  any value beginning with a known spelling, so `--arch=arm64BANANA` silently
  built for ARM64 instead of erroring. Every accepted value is now checked
  with `str_eq_full` against an explicit list of arms, with a hard error for
  anything else.
  - **`--arch=riscv64` is now a hard error**, with a message pointing at
    `--arch=riscv32`: this compiler targets RV32, and previously the prefix
    match let `riscv64` silently compile as RV32 with no indication that
    64-bit support wasn't actually being used.
  - **Bare `--arch=riscv` is gone.** It happened to work before only because
    it is a prefix of `riscv32`; there is no longer a partial-name arm to
    catch it.
  - **`--target=` no longer accepts the emit-style suffixed aliases**, e.g.
    `--target=linux-x86_64`. Those spellings previously worked by accident
    because `--target=linux` was prefix-matched; `--target=` now has its own
    exact arm list, disjoint from `--emit=`'s.
  - **All 24 `--emit=` aliases are preserved exactly as before**
    (`elf`, `elf-arm64`, `elf-x86_64`, `elfexe`, `linux`, `linux-x86_64`,
    `linux-arm64`, `linux-x86-64`, `macho`, `mac`, `macos`, `mac-x64`,
    `mac-arm64`, `darwin`, `windows`, `windows-x64`, `windows-arm64`, `win`,
    `win-x64`, `win-arm64`, `pe`, `obj`, `android`, `asm`) — this change is
    about rejecting garbage suffixes, not about narrowing the alias surface.

## v2.8.34 — 2026-07-30

A correctness release. Three of these fixes produce wrong output or a silently
missing artifact rather than a crash, so they are worth reading before you skip
an upgrade.

### Correctness

- **Signed integers printed as raw two's complement.** `i64 n = -42` rendered as
  `18446744073709551574` in both `println("n=", n)` and `f"n={n}"`. Since
  `std/fmt` is `u64`-only and there is no `print_int` builtin, there was in
  effect no way to print a negative number. Fixed on both the IR and `--legacy`
  backends, on x86_64 and ARM64, including `INT64_MIN` — whose absolute value
  does not fit in `i64`.
- **A failed output file reported success.** Compiling to a path whose directory
  does not exist printed the usual `N tokens, M nodes, K bytes -> path` line and
  exited 0, having written nothing: `file_open`'s failure return was unchecked,
  so the following write went to a bogus descriptor. A build script writing into
  a `dist/` it had not created yet got a green build and no artifact. Now fails
  loudly, checked at a single choke point so no future emit path can skip it.
- **`f64` → integer conversion now saturates on x86_64**, matching ARM64 and
  WebAssembly. Out-of-range and NaN conversions previously diverged between
  architectures.
- **RISC-V: one spill slot per vreg.** The previous mapping could underflow.
- **The project is Apache-2.0, and now says so.** The README's License section,
  the winget manifest and the winget-PR generator all claimed MIT while
  `LICENSE` has always been Apache-2.0.

### Performance

- **ARM64 shifted-index addressing** on loads and stores
  (`ldr Xd, [Xbase, Xidx, LSL #3]`), which the backend previously never emitted.
  On a Cortex-A72, best-of-9: matmul 67 → 58 ms, sha256 936 → 917 ms, sort
  352 → 334 ms.

### Tooling

- **The VS Code extension shipped a DoS-vulnerable `brace-expansion`.** It
  arrived via `vscode-languageclient` → `minimatch`, a *runtime* dependency that
  esbuild bundles into the published `.vsix`. Now on `vscode-languageclient`
  10.1.0; `engines.vscode` moves to `^1.91.0` accordingly.
- The `.kr` file icon is derived from the real logo instead of a hand-drawn
  approximation.
- Packaging and CI URLs now use the canonical `Heniokhos-Systems` org rather
  than a name that only resolved through a GitHub redirect.

## v2.8.33 — 2026-07-28

A correctness release with a large floating-point performance improvement.

> **Anyone who compiled for ARM64 with v2.8.26 through v2.8.32 should upgrade and
> recompile.** Those releases silently miscompile 32-bit rotations on ARM64.
> Rotations are the core primitive of SHA-2, MD5, ChaCha, most PRNGs and many
> checksums, so the visible symptom is *wrong hashes*, not a crash. x86_64 was
> never affected.

### Fixed

- **An unhandled IR opcode emitted nothing instead of failing the build.** This is
  the root cause of the ARM64 rotation bug above: `IR_ROR` had no ARM64 handler,
  and the instruction dispatch ended without a catch-all, so the destination
  register was simply never written and the program read garbage. The opcode is
  now implemented, and — more importantly — **every backend now aborts the build
  on an opcode it does not know.** x86_64 was the last one that could still fail
  silently; it now has the same guard ARM64, RISC-V and Xtensa carry. Auditing
  with the guard active found no further missing opcodes on any target.

- **Four compiler tables were fixed-size and could not grow.** `dce_fn_map` (1024
  entries), `dce_table` (2048), `dce_hash_tbl` (8192 slots) and `fn_table` (1024).
  Two were already load-bearing: the compiler's own source registered 1015
  `dce_fn_map` entries, nine short of being unable to build itself, and
  `fn_table`'s cap meant **no program with more than 1024 functions could be
  compiled at all**, regardless of the compiler's size. All four now grow on
  demand; the loud error remains only as a runaway backstop.

- **`make dist` could publish stale binaries.** Every cross-compile was silenced
  with `2>/dev/null` followed by an unconditional success message, so a failed
  build left the previous run's file in `dist/` to be released as though it were
  fresh. Artifacts are now removed before rebuild, errors are shown, and each
  result must exist and be non-empty before it counts as built.

### Performance

- **f64 values now live in XMM registers on x86_64.** Every floating-point
  operation previously kept its operands as bit patterns in general-purpose
  registers and bounced them through `xmm0`/`xmm1` for each individual op. A
  dedicated register class over `xmm2`–`xmm15` removes that round trip.

  | benchmark | before | after | |
  |---|---:|---:|---|
  | mandelbrot | 1771 ms | **551 ms** | **3.2× faster** |

  That closes the gap with `gcc -O2` on mandelbrot from 3.6× behind to **1.11×**.
  Integer benchmarks are unchanged. Note that unlike ARM64's callee-saved
  `d8`–`d15` bank, *every* x86-64 XMM register is caller-saved, so values live
  across a call deliberately keep their previous handling.

## v2.8.32 — 2026-07-26

A correctness release with a large 32-bit performance improvement.
**Anyone targeting riscv32 or xtensa should upgrade** — v2.8.31 and earlier
silently miscompile unsigned variables there.

### Fixed

- **A variable's signedness came from its value, not its declaration.** Two
  places let the signed flag leak from an initialiser or an assigned value onto
  an explicitly unsigned variable:

  ```
  u32 ux = <i32 expr>      // vardecl: copied the RHS's flag
  u32 ux = 7; ux = <i32>   // assign:  passed the rvalue's flag through
  ```

  `ux` and everything derived from it then used SIGNED operations: `ux >> 1`
  lowered to an arithmetic shift and comparisons became signed. Invisible on
  x86_64 and arm64, where a `u32` occupies a 64-bit slot and never reaches the
  sign bit — but wrong on the 32-bit backends, where `0x80000000 >> 31` produced
  `0xFFFFFFFF` instead of `1`. A declared type is now authoritative in both
  directions: a store cannot retype a variable.

- **Copy coalescing could approve a merge its own result could not satisfy**,
  judging the merge against the whole register file rather than the merged
  node's colour ceiling. Latent — the consequence was a spill, not wrong code.

### Performance

Measured end to end on real ESP32 silicon (YuNet face detection, 96px input),
with every output value byte-identical to the previous release at each step:

| change | cumulative |
|---|---|
| xtensa: 9 register colours instead of 4, in leaf functions | 1.44x |
| xtensa: extend that to functions that make calls | 1.58x |
| xtensa/riscv32: ADD/SUB immediate fusion (was x86-only) | 1.85x |
| all targets: stop staging loop back-edge copies through temps | 1.90x |

**1.90x overall** — 4.58s to 2.44s per inference. The back-edge copy change is
in shared IR and shrinks every target, including the compiler itself: `krc`
self-compiles to 1,334,832 bytes against 1,351,600.

## v2.8.31 — 2026-07-25

A correctness release. **Anyone using a signed return type in an expression
should upgrade** — v2.8.30 and earlier miscompile it silently.

### Fixed

- **Signed return types were lost at call sites.** Calling a function that
  returns a signed integer produced an *unsigned* result, so using it directly
  as an operand chose the wrong opcode:

  ```kr
  fn neg() -> i32 { return 0 - 32 }
  neg() >> 1     // 1152921504606846960, not -16   (SHR instead of SAR)
  neg() / 3      // wrong for negatives            (DIV  instead of SDIV)
  neg() % 3      // wrong for negatives            (MOD  instead of SMOD)
  ```

  No diagnostic; the wrong answer just propagates. Assigning to a typed local
  first (`i32 c = neg(); c >> 1`) was always correct, which is what hid it.

  There were two independent causes. Signedness was tracked only on the IR
  vreg and a call's result vreg was never tagged from the callee's declared
  return type; that is now recorded at parse time (so it does not depend on
  definition order) and applied at the call lowering. The larger cause was the
  inliner: a pure single-expression callee is spliced into the caller as an
  untyped expression, losing the return type before the IR ever sees a call —
  and inlining is not gated by `-O`, so this bit even at `--O0`. Callees
  returning a signed integer are no longer inlined.

  Consequence: programs that call signed-returning pure helpers change emitted
  bytes. Correctness beats the inline.

- **`install.sh` and `install.ps1` installed only 16 of the 19 standard-library
  modules** — `alloc`, `math_float` and `sha256` were missing, so any program
  importing them failed to compile after a `curl | sh` install.

### Changed

- Installer scripts, docs and packaging now reference the current
  `Heniokhos-Systems` repository path rather than relying on GitHub's rename
  redirect. The `Pantelis23.KernRift` winget identifier is unchanged.
- `install.sh` advertises the Homebrew tap form (`brew install
  heniokhos-systems/kernrift/kernrift`); a bare `brew install kernrift` is
  rejected by Homebrew 6.x.

## v2.8.30 — 2026-07-24

A packaging and build-hygiene release.

### Packaging

- **apt.** A signed Debian/Ubuntu repository is now published at
  `apt.kernrift.org` (amd64 + arm64). See the README for the one-line install.
- **Homebrew.** `krc` now searches the Homebrew prefixes — `/opt/homebrew` on
  Apple Silicon and `/home/linuxbrew/.linuxbrew` — for the standard library, so
  a `brew`-installed compiler finds `std/` without configuration. Intel-mac
  Homebrew already worked via `/usr/local`; `pacman`/AUR use `/usr/share` and
  Scoop resolves relative to `krc.exe`, so neither needed a change.

### Build

- The import-based compile of the compiler (`krc src/main.kr`) works again.
  `main.kr`'s import list had drifted out of sync with the concatenation build,
  omitting six backend sources, so it failed on the first cross-file reference.
  The import-built compiler is now byte-identical to the concatenated build.
  Also threads the Xtensa entry node as a parameter (matching RISC-V) instead of
  reaching across files for a global.

694 tests pass; the bootstrap fixed point holds.

## v2.8.29 — 2026-07-24

A small follow-up to the embedded release. It lifts the Xtensa stack-frame size
limit, hardens the release tooling, and — the reason this release exists — makes
the binaries actually report their own version: v2.8.28 shipped with both `krc`
and `kr` self-reporting `2.8.27`, because nothing tied the hardcoded strings to
the tag.

### Xtensa: large stack frames

The Xtensa backend no longer caps a function's stack frame at 1020/2047 bytes.
Frame setup and every spill/reload now go through `ADDMI` when the offset
exceeds the `l32i`/`s32i` immediate range, so large frames are addressed
directly with no literal-pool round trip — pre-scan and emit agree by
construction. A `main()` too large to compile before (it failed loudly rather
than miscompiling) now builds and runs. Covered by a large-frame boot test under
`qemu-system-xtensa` and a guard test asserting the old cap is genuinely gone.

### Release & build hardening

- **Version-drift guard.** A test now asserts the *built* `krc` and all three
  `kr` runner strings agree with this CHANGELOG's version. Grepping the source
  is exactly what missed the v2.8.28 drift, so the check runs the binaries.
- `make test` now depends on `build/kr-bin`, and the `kr` runner is built for the
  host architecture instead of always x86_64 — so the fat-binary round-trip and
  the version checks actually run on ARM64 hosts.
- The hardware-validated ESP32 TWAI loopback ships under `examples/` and doubles
  as a build guard keeping the ESP32 backend exercised.

### Fixed

- `krc` and `kr` now self-report **2.8.29** (was a stale `2.8.27` in v2.8.28).

694 tests pass; the bootstrap fixed point holds.

## v2.8.28 — 2026-07-21

The embedded release. Two new backends (Xtensa LX6, hosted RISC-V), the ESP32
machine target, and a batch of correctness fixes — several of which were silent
miscompiles rather than crashes. 688 tests pass; the bootstrap fixed point holds.

### New backend: Xtensa LX6

Freestanding feature-complete, fed by the same SSA IR as every other target.

- RRR/RRI8/RI16/CALL/BRI/RSR encoders plus the density (16-bit) forms,
  golden-diff verified against `xtensa-lx106-elf-objdump`.
- Literal pools and CALL0 frames; ALU ops with hardware `MULL` and
  synthesized `QUOS`/`QUOU`/`REMS`/`REMU`; loads/stores at widths 1/2/4;
  compares and branches with bounded-iterative branch relaxation.
- PIC address infrastructure, string constants, static globals, real `.bss`
  (`memsz > filesz`) with a `.bss`-zeroing entry preamble, stack arrays,
  function pointers, and inline asm (`IR_ASM_BLOCK`).
- `STRLEN` / `STR_EQ` / `FMT_UINT` / `MEMSET` / `MEMCPY` / `MEMCMP` intrinsics.
- Boots under `qemu-system-xtensa`; a capstone integration test exercises every
  freestanding op in one boot image.

### New machine target: ESP32 (M1, RAM-only)

`--arch=xtensa --freestanding --target=esp32` emits an esp-image that the ESP32
mask ROM loads directly from flash offset `0x1000` — no second-stage
bootloader, no flash XIP.

- esp-image container writer, byte-identical to the `esptool` / `elf2image`
  reference output.
- IRAM/DRAM segment split: code + literal pools in IRAM
  `0x40080400`–`0x400A0000` (127 KiB), data + `.bss` + stack in DRAM
  `0x3FFB0000`–`0x3FFE0000` (192 KiB), with 4 KiB reserved as stack headroom.
  Overflowing either window is a compile-time error.
- **IRAM byte-access guard.** IRAM is 32-bit-access-only, so any
  byte-addressable datum (string literal, `u8` static) that would land there is
  a hard compile error rather than a `LoadStoreError` on first touch.
- Startup stub: watchdog disable (RWDT/MWDT0/MWDT1), `PS` setup, `.bss` zero
  loop, and a trailing park loop.
- UART0 hello image writing the TX FIFO through its AHB mirror, per errata
  CPU-3.3 (an APB-side FIFO write intermittently drops characters).
- `@naked` on the entry function is now rejected on xtensa/esp32.
- Hardware-validated on an ESP32-D0WD-V3.

### RISC-V: hosted mode

v2.8.27 shipped the freestanding RV32IMC backend; this release adds the hosted
path.

- ELF32 executable header, `main` entry trampoline (argc/argv/envp), and
  auto-exit.
- Syscall lowering (`IR_SYSCALL` / `IR_SYSCALL_RAW`); on freestanding these are
  now gated to fail loudly instead of silently emitting an `ecall`.
- `IR_ALLOC` via `mmap2`, which is what makes structs and `alloc()` work on
  hosted riscv32 (they remain unavailable freestanding).
- Elf32 relocatable `.o` writer and an extern-call subsystem using
  `R_RISCV_CALL_PLT` for cross-object linking.
- RV32IMC disassembler for `--emit=asm`, objdump-verified.

### Correctness

- **IR basic-block instruction lists were silently truncated at 65536**,
  producing wrong code with no diagnostic. The lists now grow on demand.
- **Struct parameter passing.** Struct arguments are passed by value for *all*
  lvalue forms, not just bare identifiers; and mutating methods work again —
  writes through `self` persist, which had been broken since v2.7.0. A struct
  `VarDecl` initialized from an array element (`P c = arr[i]`) previously
  segfaulted.
- **Builtin shadowing is now a hard error.** Defining a function whose name
  matches a built-in silently won at every call site; it now fails the build,
  with `@builtin_override` as the deliberate opt-in. A follow-up closed the
  same hole for 15 built-ins that were left unguarded.
- **Windows `get_module_path()` returned 0**, and the Windows stdlib search
  paths were wrong. Both fixed; `set_executable` is now guarded.
- **A failed import no longer exits 0** — the process aborts with a non-zero
  status instead of continuing with a partial module set.
- AST null-node accesses are guarded.
- `analysis.kr` now counts store-statement operands as uses, so a variable used
  only as the value of a store is no longer reported unused.

### Growable buffers

Several hard caps that failed (or, worse, truncated) on large inputs now grow on
demand via the shared `grow_buf` helper:

- the IR instruction arena and its parallel source-token table (was fatal at
  65536 instructions),
- IR basic-block instruction lists (see above),
- the struct table and each struct's field list (were 64 structs / 16 fields),
- the import seen-set, search-path table, and path buffer (was a 255-character
  path cliff and a 64-import cap).

### Standard library

- **`std/sha256.kr`** — FIPS 180-4 SHA-256 with a streaming
  init/update/final API, vector-tested, plus coverage for the chunked-update
  path the esp-image writer uses. **Host-only**: every declaration is `u64`, so
  it does not compile for riscv32/xtensa. The esp-image hash is computed at
  compile time on the host; nothing hashes on the ESP32.

### Tests & tooling

- `--emit=lkm` had **no test coverage at all**; it now has some, via
  `tests/helpers/lkm_check.py`.
- The ten files in `tests/smoke/` were dead — nothing ran them. They are now
  discovered and executed by a loop keyed on the `expected: N` header each file
  already carried. Coverage is honest about its limit: this runs the host arch
  only, and every historical `time_ns` bug was on a cross-target that does not
  execute there.
- `--target=` argument validation is tested in both directions, and the ESP32
  image tests assert layout, `.bss` bounds, and a recomputed SHA-256.
- The `(X.XX ms)` compile-time tail works again on normal compiles; it had been
  dead for 20+ releases. (It is not printed on the `--target=esp32` or
  `--emit=lkm` paths.)

### Documentation

- The README, docs index, language reference, architecture doc, cheatsheet, and
  getting-started guide previously contained **zero** mentions of riscv32,
  xtensa, or ESP32. All now document the embedded targets, including the
  limitations: no floats, no 64-bit integers, and no structs or `alloc()` on
  the freestanding paths.
- `--target=` takes a name (`linux`, `macos`, `windows`, `android`, `esp32`),
  not an LLVM-style triple; `docs/ABI_POLICY.md` corrected.

## v2.8.27 — 2026-07-17

The RISC-V release, plus a large self-compile speedup. (This section was
missing from the changelog; reconstructed from the v2.8.26..v2.8.27 history.)

### New backend: RISC-V RV32IMC (freestanding)

The first non-64-bit target, and the change that made the compiler
word-size-parametric.

- `--arch=riscv32` plumbing with an explicit arch dispatch (no silent
  fall-through) and a clear error on unknown architectures.
- Arch-parameterized word/pointer size — 4 bytes on riscv32, 8 elsewhere.
- R/I/S/B/U/J encoders, an s0–s11 colour map, and `IR_NUM_REGS = 12`.
- RV32I ALU ops, loads/stores at widths 1/2/4, volatile MMIO load/store,
  signed and unsigned compares, branches with range-checked fixups, calls with
  argument marshalling, and RV32M `mul`/`div`/`divu`/`rem`/`remu`.
- The **C compressed extension** as a non-branch peephole (RV32IMC), with a
  non-compressible-region mechanism so address fixups remap correctly through
  compression.
- Raw flat-binary emit mode for freestanding, entry at offset 0.
- A UART hello that boots under `qemu-system-riscv32 -machine virt`.
- **64-bit integer and float types are rejected on riscv32** with explicit
  errors — there is no FPU and the word is 4 bytes.

### Performance

- **3.3× faster self-compile** — 1342 ms → 406 ms, via IR, register-allocator,
  and front-end fixes.

### Fixes

- Legacy codegen `call_ptr` passes `f64` arguments in xmm registers.

### Packaging

- Every distribution now bundles `LICENSE` and `NOTICE` (Apache 2.0 §4a/§4d).
- Debian packaging auto-fetches the latest version and ships a per-arch `kr`
  runner.
- CI bootstrap seed bumped v2.8.4 → v2.8.26 (the v2.8.4 parser can no longer
  build the current source).

## v2.8.26 — 2026-06-11

A large correctness, ergonomics, and tooling release. Every change preserves
the bootstrap fixed point (krc compiles itself bit-identically) and is gated
by `make check` (bootstrap + 587-test suite + IR-vs-legacy differential
harnesses + a deterministic fuzz run), green across x86_64 and arm64
(including native arm64 in CI).

### New language features
- **Ternary `cond ? then : else`** — lowest-precedence, right-associative,
  short-circuiting conditional expression. Works on all four backends.
- **`match` ergonomics** — arm bodies may be a single bare statement
  (`1 => exit(1)`, braces optional); the `_ =>` default arm is supported; and
  **`match` works as an expression** (`let r = match x { 1 => 10  _ => 0 }`).
- **`let` type inference** — `let name = expr` infers a local's type from its
  initializer (scalars, calls, arithmetic, comparisons, ternaries, match
  expressions; struct values still need an explicit type).
- **`continue` inside `for` loops** — previously rejected; the desugar now
  routes each `continue` through the loop increment so it can't spin.

### Diagnostics & static checks
- **Parser error recovery** — many syntax errors are reported per run instead
  of dying on the first (panic-mode recovery to synchronization tokens).
- **Source spans with carets** for the common parser and codegen errors.
- **"did you mean?"** suggestions (edit distance ≤ 2) on undeclared
  identifiers and undefined functions, on every backend.
- **Type checker is now default-on and fatal** — struct-field/return/argument/
  ordering-comparison misuse aborts the build (`--no-check-types` to opt out).
  The earlier struct/slice false positives that forced it to be advisory are
  fixed. `krc check` now runs the full checker (so the LSP surfaces them).

### Optimizer & codegen
- **Strength reduction** — unsigned `/` and `%` by a power-of-two literal lower
  to `shr`/`and` instead of a hardware `div`.
- **Range-checked AArch64 branch encoders** — every B/BL/B.cond/CBZ/CBNZ
  displacement is range-checked; an out-of-range branch fails loudly instead
  of silently masking into a wrong jump.

### Correctness (selected)
- IR: fixed a sticky w32-clean miscompile, match var-map snapshot restore,
  signed range patterns, signedness flow for params/struct fields, ternary/
  match-expr result kinds, and `let` resolution on every fat-binary slice.
- Legacy backends: scratch buffers no longer smash the return address; if/
  while/ternary conditions test the full 64 bits; arm64 NaN compares, imm12
  overflow, 2-byte fields, and signed `/ % >>`/comparisons are type-directed;
  re-declared same-name locals use the latest declaration's type; `break`
  inside `match` exits the loop; short-circuit `&&`/`||` and f-strings match
  the IR backend.
- Parser: enum hex initializers (`0x10`), range endpoints that are index/field
  expressions (`a[0]..a[1]`), exit()/exhaustive-match return paths.
- Arena overflow is now fatal (no silent truncation); caps raised 2×.

### Tooling & CI
- `make check` is the real gate: it can now actually fail, runs both
  differential harnesses, a deterministic fuzzer (with a regression DB), and a
  zero-spurious-warning invariant.
- CLI subcommands require an exact match; `krc fmt`/`--version` fixed.

### Standard library
- `map` grows + rehashes past 64 keys (was a fixed cap that looped forever);
  `read_file` returns 0 on a missing path (was a segfault); `exp(x)` is correct
  for negative `x`; `net.kr` compiles again.

### Documentation
- New `STDLIB.md` (full per-function reference), `LKM.md` (kernel modules),
  `DEBUGGING.md`, and a `docs/README.md` index. Corrected the operator-
  precedence table, the CLI flag reference (incl. `-g` DWARF), the type-checker
  rules, and the IR opcode list (107).

## Licensing — 2026-05-19

- Relicensed from MIT to Apache 2.0. See `LICENSE` and `NOTICE`.
- Copyright attribution updated: `Copyright (c) 2025–2026 Panteleimon-Panagiotis ("Pantelis") Christou`.
- All commits up to and including the previous one remain available under the MIT license under which they were originally published; everything from this commit forward is Apache 2.0.

## v2.8.25 — 2026-05-07

### Codegen correctness
- **`struct_var_table` reset per function.** The codegen's struct-var
  table is global and was never cleared between functions, so two
  functions in the same compilation unit declaring a variable of the
  same name but different struct types silently mis-resolved field
  offsets — `struct_var_lookup` walked linearly and returned the first
  registered match. Concretely:

  ```
  struct A { u64 a0; u64 a1; u64 a2 }
  struct B { u64 b0; u64 b1; u64 b2; u64 b3; u64 b4; u64 b5 }
  fn touch_a() -> u64 { A w = ...; return w.a2 }   // ok
  fn touch_b() -> u64 { B w = ...; return w.b5 }   // BUG: lookup wins A
  ```

  `touch_b`'s `w.b5` lowered as offset 8 (A's `a1`) — or returned
  `0xFFFFFFFF` for fields A doesn't have, garbage-reading from there.
  A second symptom: two consecutive return-by-value calls of
  *different* struct types from the same caller frame segfaulted on
  the second call because the wrong struct's size flowed into sret-
  slot allocation in the caller frame, scribbling saved registers /
  return address.

  Fix: reset `struct_var_count = 0` at the start of each function's
  codegen, in both backends — `var_reset()` for the legacy x86 path
  and `ir_lower_function()` for the IR backend (both x86 and aarch64).
  Per-function entries now live only for the duration of that
  function's lowering. Regression repro lives at
  `examples/codegen_struct_var_collision.kr` and
  `examples/codegen_consecutive_struct_returns.kr`.

- **IR Assign-alias clobber for bare-Ident RHS.** The Assign lowering
  in `src/ir.kr` aliased the LHS to the RHS's vreg whenever RHS was a
  bare Ident — Ident lowering returns the existing vreg without
  copying. Subsequent mutations to the LHS (e.g. `t = t + 1` inside a
  loop) then physically clobbered the source variable's storage via
  the back-edge IR_COPY emitted by `ir_emit_copy_to_snapshot`:

  ```
  u64 t_lo = 0
  u64 t = 999
  t = t_lo                  // Assign-alias: t and t_lo share vreg
  while t < N {
      t = t + 1             // back-edge IR_COPY clobbers t_lo
  }
  // t_lo is now N, not 0
  ```

  VarDecl already emitted a fresh vreg + IR_COPY on every init path;
  Assign was missing the mirror. Fix: after the existing ITOF /
  F64TOF32 / F32TOF64 cast paths (which already produce fresh vregs),
  check whether `val` still equals the local-vreg of the RHS Ident,
  and if so emit `IR_COPY fresh_val, val` and rebind the LHS. Statics
  on the RHS already produce a fresh vreg via IR_STATIC_LOAD, so the
  equality check naturally fails. Compound-assign / field / index /
  call-result LHS paths are all unaffected. Regression repro lives at
  `examples/codegen_bare_ident_repro.kr`.

Both fixes are also pulled in by the v0.1.1 MLRift port.

## v2.8.24 — 2026-05-04

### Optimizations
- **Briggs/George copy coalescing, on by default.** The graph-colouring
  register allocator now collapses `vN = copy vM` pairs whose live
  ranges don't interfere into a single colour, so the redundant
  `mov rN, rN` is dropped at emit time. The coalescer is conservative
  — Briggs counts neighbours of the merged class with degree ≥ K and
  refuses if ≥ K such neighbours would remain (would force a spill).
  When Briggs rejects, a George fallback (gated to K ≥ 8) tries either
  direction: every neighbour t of one node must already interfere with
  the other or have deg[t] < K. `--no-coalesce` disables.

  krc.kr self-compile vs `--no-coalesce`:
  - x86_64 (K=6, Briggs only): −72 B
  - arm64  (K=10, Briggs+George): −1592 B

  Two correctness items folded in:
  1. Union always points high → low, so the rep is the lower-numbered
     vreg and is coloured first in the sequential walk. Without this,
     a neighbour of a follower would look up `uf_find(follower) = rep`
     where rep ≥ vi and read an as-yet-unassigned colour, silently
     dropping the constraint and allowing collisions at runtime.
  2. Degree lookups consult `deg[ir_uf_find(n)]` since followers' own
     degree slots are zeroed at drop time. Without the redirect, both
     Briggs and George could accept merges that the rep's true degree
     should have rejected.

- **AST-level function inliner.** Pure single-expression callees
  (`fn add(a, b) -> uint64 { return a + b }`) are folded into their
  call sites via in-place `Call` node mutation. DCE then drops the
  unused originals. For `--emit=obj`, `--emit=asm`, and `--emit=ir`
  every top-level function is seeded as live so the original symbols
  still appear in the linker symbol table / asm listing / IR dump.
  Eligibility: param uses ≤ 1, no recursion, no `@section`, expression
  body uses only basic kinds (binop / cmp / call / ident / literals).

### Tooling
- **`--help` rewritten** to cover every flag the parser handles —
  output groups (`--arch` / `--target` / `--targets` / `--emit=…`),
  code-gen toggles (`--ir` / `--legacy` / `--coalesce` / `--no-coalesce`
  / `--O0` / `--freestanding` / `--debug` / `-g`), and the living
  compiler subcommands. Previously `--legacy`, `--coalesce`, `--O0`,
  and the `lc` proposal flags were undocumented.

## v2.8.23 — 2026-04-30

### Performance
- **Self-compile peak RSS drops 96–99 %.** Single-arch went from
  806 MB → 33 MB; fat (8 slices) went from 6.3 GB → 87 MB. Wall-clock
  improves ~30 % alongside (single-arch 1.52 s → 1.06 s, fat 11.9 s →
  8.4 s on a Ryzen 9 7900X), and Pi 400 fat self-compile now actually
  finishes — previously it triggered heavy swap and never completed.
  Three fixes:

  1. **`ir_emit_copy_to_snapshot` was leaking its `pairs` buffer**
     (`ir.kr:1190`). The function is called for every if/else, while,
     and match merge — across the self-host's ~700 functions, that
     was thousands of unfreed allocations. Added the missing
     `dealloc(pairs)`.

  2. **`ir_block_offsets` / `ir_br_fixups` / `ir_ret_fixups` were
     re-allocated per emitted function** without freeing the previous
     buffer (both `ir.kr` and `ir_aarch64.kr`). 52 KB × ~700 functions
     × 8 slices = ~290 MB leaked per fat self-compile. Fixed with
     grow-as-needed caps (`ir_block_offsets_cap`, etc.) so the
     buffers are reused and only realloc when a function needs more
     capacity than previously seen.

  3. **`ir_compute_liveness` allocated a per-BB scratch set
     (`tmp = alloc(set_bytes)`)** inside the dataflow loop and never
     freed it. The dataflow loop iterates until convergence (typically
     3–8 passes), each touching every BB, so total leak ≈
     `passes × bb_count × set_bytes` per function. Hoisted the
     allocation to a static `ir_live_tmp` (with a `_cap` companion);
     the scratch is now reused across BBs *and* across iterations,
     which also explains the wall-clock gain (no per-BB malloc/free
     overhead).

  Codegen output buffer's old 512 MB up-front cap was also reduced
  to 4 MB initial with a doubling growth path in `emit_byte`. On
  Linux this was mostly virtual reservation (lazy fault), but the
  growable form removes the surprise on RAM-tight platforms and is
  cleaner to reason about.

## v2.8.22 — 2026-04-29

### Infrastructure
- **Loop-Invariant Code Motion (LICM)** lands in the IR optimiser as
  correctness-first scaffolding for richer loop opts. Pure invariant
  computations (arith, logic, cmp, float ops) get hoisted out of every
  loop's body to its preheader; chains of invariants converge in up
  to 8 fixed-point iterations per function. fib/sort/sieve/matmul are
  all within noise of v2.8.21 (~0% to −3%) — the framework hoists the
  invariants it can prove safe and profitable, but with current
  conservatism the hot loops in these four benchmarks expose nothing
  it can win on without regressing register pressure. Bootstrap binary
  grows +0.5% (1,176,168 → 1,182,536 bytes); 439/439 tests pass; krc2
  == krc3 byte-identical.

  Two correctness/profitability tunings the implementation taught us:

  - **Hoistability is stricter than CSE-purity.** CSE treats
    `static_load` (op 77) as pure because intervening writes
    invalidate its hash table within a BB; LICM cannot, because the
    hoisted op runs *before* the loop ever observes those writes.
    Excluding op 77 from the hoistable set fixed a self-host
    miscompile where `dce_scan`'s inner loop (`while i < dce_count`,
    body calls `dce_add` which mutates `dce_count`) became infinite
    when the load of `dce_count` was hoisted to the preheader. (Found
    by binary-searching a per-function bisect: MAX=65 OK, MAX=66
    hangs → function 66 in LICM order = `dce_scan`.)
  - **`IR_CONST` (op 1) is rematerialize-cheap, so don't hoist it.**
    A `mov reg, imm32` is 5 bytes / 1 cycle inline; hoisting trades
    that for register pressure across the whole loop, and if the
    coloured set runs out (sort had ~6 small constants in a body
    with 6 colours available), every hoisted constant spills to a
    stack slot — strictly worse than rematerialization. (Found by
    A/B benchmark: sort regressed 108 → 152 ms after enabling LICM,
    disasm showed all the hoisted `mov rax, imm; mov [rsp+N], rax`
    stores. Excluding op 1 restored sort to baseline.)

  Implementation notes:
  - Per-vreg "defining BB" map with a `0xFFFFFFFE` multi-def sentinel
    — a vreg assigned in two or more BBs is conservatively treated as
    varying, since one of those BBs may be inside the loop region.
  - Per-loop body walk uses the BB linked-list (not an insn-index
    range), so it stays correct after a previous LICM pass appends
    hoisted insns at high indices.
  - Static `ir_walk_stack` (65 536 × 4 B) replaces per-BB
    alloc/dealloc, keeping LICM at O(insns) per pass.
  - Liveness and the interference-graph builder now walk the BB
    linked list rather than an insn-index range, so they stay correct
    after LICM appends hoisted insns at non-consecutive indices.

  Future profitability work (not in this release): hoist a constant
  only when it feeds a long invariant chain that *also* hoists; proper
  dominance analysis to cover CFG shapes the BB-index range model
  misses; rematerialization on spill so even the hoisted-spilled case
  isn't strictly worse than inline.

## v2.8.21 — 2026-04-29

### Performance
- **Self-host bootstrap shrinks 5.2%** (1,240,432 → 1,176,168 bytes) and
  the `sort` benchmark drops **30%** (153 → 108 ms — krc now beats
  gcc -O2 by 2.5×) from three IR-backend codegen wins:
  1. **6th register colour (rbp).** The graph-colouring regalloc gained
     one more callee-saved register, dropping spill rate across the
     compiler. rbp had been left out historically; the lz4 / fat-archive
     paths surfaced an off-by-one in stack-arg overflow loads (the old
     `+48` hardcoded "5 pushes + ret addr" — replaced with
     `ir_callee_save_bytes + 8`).
  2. **Per-function used-callee-save prologue.** Functions only push
     the colours regalloc actually assigned. fib's prologue dropped
     from 5 pushes to 3, and most leaf-ish helpers drop to 0 or 1.
     Variable alignment math (push_count parity decides whether
     frame_size needs +8) keeps SP 16-aligned at every CALL.
  3. **Cross-register spill-reload peephole.** `store rax,V` followed
     by `load rcx,V` (different register) now emits `mov rcx, rax`
     instead of a memory roundtrip. Catches the matmul-style pattern
     where intermediate vregs flow through different scratch regs.

  Runtime impact (Ryzen 9 7900X, AVX2-disabled bench programs):

  | Bench  | v2.8.20 | v2.8.21 | gcc -O2 | Δ |
  |---|---|---|---|---|
  | fib    | 442 ms  | 427 ms  | 78 ms   | -3% |
  | sort   | 153 ms  | **108 ms** | 270 ms | **-30%, 2.5× ahead of gcc -O2** |
  | sieve  | 3 ms    | 3 ms    | 2 ms    | tied |
  | matmul | 34 ms   | 33 ms   | 4 ms    | -3% |

## v2.8.20 — 2026-04-28

### Fixed
- **`return N` from `main` was silently ignored.** The auto-inserted
  exit syscall at the end of `main` clobbered the return register
  (`rax` on x86_64, `x0` on aarch64) with a hardcoded `0` immediately
  before the syscall — so `fn main() -> int32 { return 42 }` exited
  with status 0, not 42, on every backend (legacy and IR, both
  arches). Found while debugging `while 1 == 1 { ... if cond { return
  42 } }` which exhibited the same symptom for the obvious reason.
  Existing examples like `hello.kr` were unaffected because they call
  `exit(0)` explicitly. Fixed by removing the clobber and instead
  zeroing the return register at the start of `main`'s body (legacy
  backends) / inside `IR_RET_VOID` (IR backends), so the
  implicit-zero default is preserved for `fn main() { ... }` while
  explicit `return N` flows through to the exit status as expected.

## v2.8.19 — 2026-04-28

### Fixed
- **Termux on Android 14+ couldn't run `.krbo` fat binaries.** Three
  bugs stacked. (1) Termux's exec wrapper duplicates `argv[0]` and
  `argv[1]` (both = path-to-self), but the runner's linker-shift
  detection only matched `/system/bin/linker64` and Android's apex
  linker — so `--version` got parsed as a `.krbo` path, the runner
  fell through to file-open + exec of garbage data, and SIGBUS'd on
  the corrupted binary. The detection now also fires when
  `argv[0] == argv[1]` (a pattern no normal shell invocation can
  reproduce). (2) `runner.kr` references `filter_aarch64_bcj` and
  `filter_x86_64_bcj` from `bcj.kr`, but the source files weren't
  concatenated before compile when building the runner standalone, so
  the generated binary had unresolved BCJ calls. The "exec" of the
  undefined function landed somewhere arbitrary and silently corrupted
  every extracted slice (entry-point bytes clobbered → SIGBUS at
  startup). New `kr-runner` Make target concatenates the two
  explicitly. (3) Even with a correctly-extracted slice, raw `execve`
  from the runner's app SELinux context fails with `EACCES`: Termux's
  libc wraps `execve` via `LD_PRELOAD`, but our `svc 0` syscall
  bypasses the wrapper. Tested `execve`, `execveat(AT_FDCWD)`, and
  `execve` of bash — all denied. Solution: `kr` is now a small shell
  wrapper (`packaging/kr.sh`) that catches the runner's exit-120
  ("extract succeeded, exec was denied") and re-execs `./kr-exec`
  from its own shell context where `LD_PRELOAD` is engaged. Verified
  on Z Fold 5 / Android 16 / Termux: `kr program.krbo` now prints the
  program's output and exits 0.
- **Mixed f32/f64 arithmetic in `BinOp` and `Assign` paths.** When the
  two sides of a float op had different `fkind`s, codegen emitted
  `ADDSS/SUBSS/MULSS/DIVSS` against an f64 literal still in 64-bit
  XMM layout — the f32 instruction reads only the low 32 bits, which
  are `0x00000000` for round f64 values like `1.0`/`2.0`/`0.5`, so
  `a + 1.0`, `a - 1.0`, `a * 2.0` quietly produced 0 / a / +Inf for
  f32 vars. Now the narrower side is widened to f64 in float arith,
  matching the existing FCMP fix; the assign path round-trips
  `f32 t = ...; t = a - 1.0` via `F64TOF32` / `F32TOF64`.
- **Signed integer comparisons.** `int64 var < 0` always evaluated
  false (and the dual `>= 0` always true) because compare lowering
  unconditionally emitted `IR_CMP_LT` etc, which codegen rendered as
  unsigned `setb`/`setbe`/`seta`/`setae` on x86 (LO/LS/HI/HS on
  aarch64). Heavy infrastructure was already there — `IR_SCMP_*`
  opcodes wired through both backends, fused-cmp peephole maps,
  `signed_lt`/`le`/`gt`/`ge` builtins as escape hatches — but the
  frontend never reached them. Added a parallel byte-array
  `ir_vreg_signed_buf` (mirroring `ir_vreg_fkind_buf`), tagged from
  `int8`/`16`/`32`/`64` declarations, propagated through Assign and
  the int path of BinOp, and let the f64-truncating `f64_to_int`
  builtin emit it (cvttsd2si is signed). `uint*` stays unsigned, so
  pointer math comparing to `0xFFFFFFFFFFFFF000` is untouched. The
  legacy backend has no per-vreg metadata, so signedness is re-derived
  from the AST via `legacy_node_is_signed` (Ident → declared type;
  BinOp/UnaryNeg/Call recursing).
- **Signed `/`, `%`, `>>` for negative two's-complement values.**
  After the compare fix, `int64 a = -10; a / 3` still returned
  `(2^64 - 10) / 3` as unsigned because `IR_DIV` codegen always
  emitted `xor rdx, rdx; div r/m64`, and `>>` always emitted `shr`.
  Added `IR_SDIV = 132` (`mov rax, _; cqo; idiv` on x86; `sdiv` on
  aarch64), `IR_SMOD = 133` (the same plus `msub`), `IR_SAR = 134`
  (ModRM `/7` on x86; `asr` on aarch64). BinOp lowering picks the
  signed variant when either operand carries the signed flag from
  the previous fix. Mirrored in the legacy backend with inline
  `cqo + idiv` for div/mod and ModRM `0xF8` vs `0xE8` for SAR/SHR.

## v2.8.14 — 2026-04-19

### Fixed
- **`compile_fat` x86_64 slice buffer overflow.** The slice's temp
  buffer was a hardcoded 1 MB `alloc()` at the top of `compile_fat`,
  but the ELF x86_64 slice has been ~1.18 MB for months. The copy loop
  wrote ~180 KB past the buffer end every fat compile. Linux's mmap
  heap absorbed it silently; Windows's VirtualAlloc guard pages turned
  it into a SIGSEGV on every `krc *.kr -o *.krbo` on a Windows host.
  Fixed by allocating *after* codegen, sized to the actual slice
  length — the pattern every other slice already uses.
- **Windows x86_64 `file_open` read-then-write hardcoded jump.** After
  the compact-imm MOV optimisation landed in v2.8.13, `mov r64, imm64`
  dropped from 10 bytes to 5 bytes for uint32-fitting constants. A
  `jz +10` in the Windows `file_open` lowering that assumed the old
  size overshot by 5 bytes on every read-after-write. Fixed to patch
  the rel8 displacement after the mov emits.
- **macOS ARM64 `alloc()` SIGSEGV.** The IR ARM64 backend hardcoded
  Linux's `MAP_PRIVATE|MAP_ANON = 0x22` for every non-Windows target;
  macOS's value is `0x1002`. Every `alloc()` on native arm64 macOS
  CI was dereferencing a MAP_FAILED pointer. Legacy codegen already
  did this correctly; IR now matches.
- **Windows ARM64 `ReadFile` / `WriteFile` out-count pointer.** The IR
  ARM64 path passed `&lpNumberOfBytesRead = NULL` to the kernel32 IAT
  entry. ReadFile returned its BOOL success code in `x0`, which we
  then used as the "bytes read" count — so `file_read()` returned `1`
  regardless of how many bytes landed in the buffer. Fixed to allocate
  a DWORD scratch slot, pass its address, and load the real count
  back after the call.
- **Windows ARM64 `file_size()` scratchpad clobber.** The IR path
  computed `&scratch` into `x11`, called `GetFileSizeEx` through the
  IAT, then loaded the size back from `[x11]`. `x11` is caller-saved
  (x0..x18 per AAPCS64), so the IAT call legally trashed it and the
  follow-up LDR dereferenced kernel garbage. Fixed by recomputing
  `x11` from SP after the call. This was blocking every Windows ARM64
  self-compile.

### Changed
- **Fat-binary codegen defaults to IR.** `compile_fat` used to route
  every slice through the legacy direct-walking emitters; now it
  routes through IR by default, matching what direct `--arch=…`
  compiles already did. Legacy is retained behind `--legacy` for an
  explicit opt-out. Net fat-binary size: 4.09 MB → 3.82 MB (-6.7%).
  Per-slice wins are largest on ARM64 / PE / Mach-O (-15 to -18%).
- **Windows PE `time_ns()` implemented.** Previously a stub returning
  `0`, which silently disabled the parenthesised compile-time tail
  (`(X.XX ms)`) on Windows. Wired through the IAT as
  `QueryPerformanceCounter + QueryPerformanceFrequency`, with an
  overflow-safe split-and-recombine so counter × 1e9 doesn't wrap
  after ~29 days of uptime. ARM64 Windows is implemented too
  (`src/ir_aarch64.kr`, QueryPerformanceFrequency/Counter), but has
  never been executed — no Windows-on-ARM hardware is available.
- **Fat-binary compile also prints `(X.XX ms)`.** `compile_fat` now
  tail-reports its total wall time the same way single-file compile
  already did, so you don't need to wrap with external `time` /
  `Measure-Command` to measure fat output.

### Performance (IR x86_64 backend)
- **Compact imm encoding.** `mov r64, imm64` now uses 5-byte
  `B8+r imm32` (zero-extend) or 7-byte `REX.W C7 /0 imm32` (sign-
  extend) when the constant fits — a 10-byte `movabsq` was emitted
  unconditionally before. -9.1% on x86_64 ELF self-compile.
- **CMP + BR_COND fusion.** When a CMP's result is used solely as
  a branch condition (the common `if a == b { … }` pattern), emit
  `cmp; jcc disp32` directly instead of materialising the bool and
  testing it. 14 bytes → 6 bytes per conditional. Guarded by a
  per-vreg use-count so fusion only fires when safe. -6.6%.
- **BR_COND inversion on fallthrough-true.** Emit one inverted jcc
  to the false target and fall through to true when true-target
  is the next BB, instead of `jcc true; jmp false`. -1.5%.

Cumulative x86 self-compile deltas (dist/krc-linux-x86_64 v2.8.13
vs current):
  linux x86_64 ELF      1 422 772 → 1 184 947 B  (-16.7 %)
  macOS x86_64 Mach-O   1 429 504 → 1 191 936 B  (-16.6 %)
  windows x86_64 PE     1 479 168 → 1 244 672 B  (-15.9 %)
  android x86_64 ELF    1 507 328 → 1 310 720 B  (-13.0 %)

### CI
First fully-green cross-platform + ci since 2026-04-17. All 4
pipelines (Linux x86_64/ARM64, macOS x86_64/ARM64, Windows x86_64/
ARM64 native, cross-compile test matrix) pass on this release tag.

## v2.8.13 — 2026-04-18

### Added
- **Modern Greek case folding.** `utf8_lower_codepoint` and
  `utf8_upper_codepoint` now cover the Greek and Coptic block
  (U+0370..U+03FF) in addition to ASCII and Latin-1 Supplement:

  - Α-Ρ ↔ α-ρ and Σ-Ω ↔ σ-ω (+32 pattern, skipping the unassigned
    U+03A2 slot).
  - Accented pairs with tonos / dialytika: Ά↔ά, Έ-Ί↔έ-ί, Ό↔ό,
    Ύ-Ώ↔ύ-ώ, Ϊ-Ϋ↔ϊ-ϋ.
  - Final sigma ς upper-cases to Σ (the "end of word" information
    is lost, same way every Unicode case fold does it).

  `str_lower_utf8("Γειά σου Κόσμε")` → `"γειά σου κόσμε"`.
  `str_upper_utf8("ελληνικός")` → `"ΕΛΛΗΝΙΚΌΣ"`.
  Mixed Latin-1 + Greek text round-trips correctly
  (`"café Ωραία"` → `"CAFÉ ΩΡΑΊΑ"`).

### Out of scope (documented in `std/string.kr`)
- Polytonic Greek (U+1F00..U+1FFF — classical Greek with breathings
  and circumflexes, ~230 codepoints).
- Cyrillic, Armenian, Georgian, and other bicameral scripts.
- One-to-many folds (German ß→SS, Turkish İ→i̇, Dutch IJ).
- Locale-aware transforms.

## v2.8.12 — 2026-04-18

### Added (completion of the v2.8.11 string work)
- **String builder + sprintf-style fill-ins.** `sb_new` / `sb_reserve`
  / `sb_append_byte` / `sb_append_str` / `sb_append_int` /
  `sb_append_hex` / `sb_append_float` / `sb_append_bool` /
  `sb_append_codepoint` / `sb_len` / `sb_finish` / `sb_free`. Doubling
  growth policy, 16-byte header (capacity + length), O(1) amortised
  append. Fills the `sprintf`-shaped gap where f-strings aren't the
  right fit (per-line logger, serialisation, building hundreds of
  strings without allocating each one).
- **UTF-8-aware case folding for ASCII + Latin-1 Supplement.**
  `utf8_lower_codepoint(cp)` / `utf8_upper_codepoint(cp)` /
  `str_lower_utf8(s)` / `str_upper_utf8(s)`. Covers the A-Z / a-z plus
  the À-Þ / à-þ blocks — enough for common Western European text.
  Codepoints outside those ranges pass through unchanged; ASCII-only
  `str_lower` / `str_upper` are still available if you want
  guaranteed locale stability. We deliberately don't ship a full
  Unicode fold table (~1500 entries), one-to-many folds like ß→SS, or
  locale-sensitive transforms — tracked as future work.
- **Combining-mark detection + grapheme count.**
  `utf8_is_combining(cp)` recognises the two combining-diacritical
  blocks (U+0300–U+036F, U+20D0–U+20FF) plus ZWJ/ZWNJ/BOM.
  `str_grapheme_count(s)` counts base codepoints, so both `"café"` and
  `"cafe" + combining-acute` are 4 graphemes. Indic, Arabic joining
  forms, and emoji ZWJ sequences need the full Unicode break-property
  tables and aren't handled here.
- **`str_from_float(v, decimals)`** / **`str_from_bool(b)`** /
  **`str_from_codepoint(cp)`** — symmetric scalar-to-string helpers so
  callers don't have to thread a buffer themselves. Integer form
  already existed as `int_to_str`.

## v2.8.11 — 2026-04-18

### Added
- **`std/string.kr` rounded out** with ten missing functions. Each returns
  a fresh allocation owned by the caller; every one has a test in
  `tests/run_tests.sh` (18 new cases).

  | Function | Description |
  |----------|-------------|
  | `str_index_of(haystack, needle)` | First byte index of substring, or `0xFF..FF` when absent. Empty needle → 0. |
  | `str_compare(a, b) -> u64` | Signed `-1 / 0 / +1` (wrapping to `0xFF..FF` / `0` / `1` in u64). Pair with `signed_lt` / `signed_gt` for sorts. |
  | `str_lower(s)` / `str_upper(s)` | ASCII case conversion; non-ASCII bytes copied verbatim so valid UTF-8 passes through unchanged. |
  | `str_replace(haystack, from, to)` | Replaces every occurrence; empty `from` returns a copy (no infinite loop). |
  | `str_split(s, delim_byte, parts[], max) -> count` | Caller supplies a `u64[]` buffer; trailing delimiter produces an empty segment matching POSIX `strtok_r` semantics. |
  | `str_join(parts[], count, sep)` | Inverse of `str_split`. `count == 0` returns `""`. |
  | `str_to_float(s) -> f64` | Parses `-3.14e2` and friends. Accepts optional leading sign, integer / fractional / exponent parts; non-digit bytes terminate. No hex floats, no "inf" / "nan" literals (yet). |
  | `utf8_decode_at(s, i, out_width) -> codepoint` | Decodes one UTF-8 sequence starting at byte offset `i`; writes the byte width (1..4) through `out_width`. Invalid leading bytes decode as width-1 raw bytes so callers never loop forever on corrupt input. |
  | `utf8_encode(cp, buf) -> width` | Writes `cp` as UTF-8 into `buf`; out-of-range codepoints clamp to U+FFFD. |
  | `str_codepoint_count(s)` | Byte-length ≠ codepoint length once you have multi-byte chars; this returns the latter. |

  Byte-oriented operations (`str_eq`, `str_copy`, `str_cat`, `str_contains`, `str_replace`) are already UTF-8-safe because they work on raw bytes; the new `utf8_*` helpers only matter when you want to *iterate codepoints* (render text, truncate to N characters, uppercase non-ASCII, etc.).

## v2.8.10 — 2026-04-18

### Added
- **Full C-style escape table in string and char literals.** Previously
  only `\n` / `\t` / `\r` / `\0` / `\\` / `\"` / `\'` were translated;
  other backslash sequences silently passed through their *source byte*
  (so `'\b'` evaluated to the byte value of `'b'`, and `"\e[31m"`
  emitted `e[31m` instead of an ESC sequence). Now also handled:

  | Escape | Byte | Description |
  |--------|-----:|-------------|
  | `\b`   |    8 | backspace |
  | `\f`   |   12 | form feed |
  | `\v`   |   11 | vertical tab |
  | `\a`   |    7 | alert / bell |
  | `\e`   |   27 | ESC (handy for ANSI colour codes) |
  | `\xHH` | 0xHH | two-digit hex byte |

  The char lexer now scans up to the closing `'` so `'\xHH'` literals
  fit in a single token. Both the IR lowering and the legacy x86 / ARM64
  emitters share the same two helpers in `codegen.kr`
  (`escape_char_to_byte`, `hex_digit_pair_to_byte`) so the table stays
  in one place.

## v2.8.9 — 2026-04-18

### Added
- **`float` / `double` type aliases** — `float` is a synonym for `f32`,
  `double` for `f64`, matching the C/C++/Java convention. The IR
  backend sees them as identical to `f32` / `f64`; no runtime cost.
  Bootstrap fixed point holds; 335/335 tests pass.

  ```kr
  float pi = 3.14       // same as: f32 pi = 3.14
  double tau = 6.283    // same as: f64 tau = 6.283
  ```

## v2.8.8 — 2026-04-18

IR ARM64 codegen bug bash.

### Fixed
All bugs here are miscompiled ARM64 output from the IR backend — the
shipped krc binaries have been legacy-compiled as a workaround since
v2.8.7, but programs built *by* krc for ARM64 via the IR path
(the default for direct `--arch=arm64`) hit these:

- **`str_eq` returned garbage on equal strings, wrong bool on prefixes.**
  The hand-emitted `CMP w2, w3` had Rd=w2 instead of Rd=wZR, so SUBS
  destroyed the byte in w2 right before the `CBZ w2, equal` check —
  every matching byte looked like "end of string" and made the
  function claim `str_eq("ab","a") == 1`. The surrounding `B.NE`/`CBZ`
  offsets were also encoded with imm19 shifted by 6 bits instead of 5
  (both offsets doubled); those are now `0x540000A1`/`0x340000C2`.
- **`int_to_f32` / `f32_to_int` produced 0 for every value.** SCVTF was
  encoded as `SCVTF Dd, Wn` (double destination, 32-bit int source),
  so 64-bit ints got rounded into a double and the subsequent
  `fmov w, s` pulled garbage low bits. FCVTZS had the mirror bug.
- **`atomic_add` / `atomic_sub` / `atomic_and` / `atomic_or` /
  `atomic_xor` returned the NEW value** (matched neither the doc
  comment "returns old" nor the x86 xadd-based lowering). The retry
  loops now keep the pre-op value in x9 and write the computed result
  from x13 back via STLXR.
- **`atomic_cas` always reported success.** The `B.NE fail` offset
  landed on the `MOVZ d=1` success branch instead of the `MOVZ d=0`
  fail branch, because imm19=3 reached `MOVZ d=1` and skipped all
  three instructions in between. Now `imm19=5`.
- **`memcmp` / `struct ==` returned equal on mismatches.** The CMP
  inside the loop wrote to `w3` (same SUBS-clobber shape as str_eq),
  and the `B.NE not_equal` offset pointed at the `B done` branch
  instead of the `MOVZ d=0` a couple of instructions past it. Both
  fixed together.
- **`println(0.0)` printed `0.0000048`.** The fraction pad-loop
  repurposed x11 as the ASCII `'0'` scratch to feed STRB, but x11
  still held `frac_int` for the subsequent digit-extraction loop. It
  now uses x3 instead, and the per-iteration `x10++` (which
  double-counted the padding bytes) is gone — `add x10, x10, 6`
  after the digit copy handles the full fraction length.
- **`--debug` divide-by-zero didn't trap on ARM64.** ARM64's UDIV
  returns 0 for `x/0` instead of raising like x86 `div`. Added an
  explicit `CBNZ divisor, skip ; exit(1)` guard in debug builds.

### Tests
329/335 pass on an IR-compiled ARM64 krc under qemu-aarch64; the four
x86-only `asm_*` tests are (correctly) skipped on native aarch64 CI.
`device_block_read_write` and `custom_fat_smaller` still fail — the
former maps an absolute VA that qemu's user-mode translator can't
honour, and the latter hits the same compile_fat-on-IR-ARM64 segfault
tracked separately.

## v2.8.7 — 2026-04-18

Android/ARM64 fat-binary segfault fix.

### Fixed
- **`kr krc.krbo` segfaulted on every ARM64 platform (Android, Linux, macOS,
  Windows).** Every recently-released ARM64 krc was IR-compiled, but the IR
  ARM64 backend mis-compiles `compile_fat` itself — the machine code runs
  until it hits LZ4 pair compression, then segfaults inside the compressor.
  The bug survived testing because every prior ARM64 release was manually
  rebuilt with `--legacy` before upload. Now:
  - All four ARM64 slices inside `compile_fat` route through `gen_function_a64`
    (legacy) by default, so `krc.krbo`'s arm64 slice is functional for users.
    `--ir` still forces IR through the fat ARM64 path for backend testing.
  - `make dist` and `.github/workflows/release.yml` pass `--legacy --arch=arm64`
    when building `krc-linux-arm64` / `krc-windows-arm64.exe` /
    `krc-macos-arm64` / `krc-android-arm64` so CI-published binaries also
    boot correctly. The 13% size hit is the cost of correctness; the IR
    ARM64 regression is being isolated separately.
  - Single-architecture builds (`--arch=arm64`) stay on the IR default —
    only the fat-binary path and the shipped krc binaries themselves move
    to legacy.

### Known
- IR ARM64 code generation still mis-handles string compare, atomics,
  struct equality, f32 printing, and several other code patterns when the
  resulting binary is executed natively on ARM64. Tracked for a follow-up.
  Cross-compiled single-arch ARM64 targets that users ship from an x86_64
  host execute fine on ARM64 for the tests they pass locally.

## v2.8.6 — 2026-04-18

compile_fat memory regression fix.

### Fixed
- **`compile_fat` leaked ~4.5 million `alloc(8)` calls per self-compile**,
  pushing peak RSS to 18 GB and OOM-killing GitHub's 16 GB CI runners.
  The offender was `uint64[1]` slot arrays declared inside LZ4's
  match-search hot loop in `format_archive.kr` — KernRift compiles
  `uint64[N]` to a heap `alloc` with no scope-end free, so each of the
  ~1 M compress-loop iterations leaked a slot. Hoisting the two slots out
  of the loop drops the fat-binary build from 17 s / 18 GB to 2 s / 1 GB,
  so CI/release jobs finish well inside the runner budget.
- **IR control-flow snapshot buffers are now freed at their scope end**
  (`if` / `while` / `match` in `ir_lower_stmt` alloc'd per-statement
  bookkeeping and never called `dealloc` on it).

## v2.8.5 — 2026-04-18

Android runner robustness.

### Fixed
- **IR `main()` startup never populated `cli_envp`** — only `cli_argc` and
  `cli_argv` were wired up (legacy codegen set all three). As a result the
  `kr` runner forwarded `envp=NULL` to every child process it spawned; fine
  on plain Linux, but on Android bionic the loader expects a real envp
  vector. Both IR backends (x86_64 and ARM64) now compute envp the same
  way legacy codegen does.

### Added
- **`kr` runner prefers `memfd_create` + `execveat(AT_EMPTY_PATH)` on
  Android.** The extracted slice lives only in an anonymous kernel fd and
  `execveat` ignores the pathname arg, so nothing touches the filesystem —
  no chmod, no SELinux file-label transition, no noexec mount check, no
  leftover `kr-exec` file in the user's cwd. Falls back to the file-based
  path on kernels older than Linux 3.17.

## v2.8.4 — 2026-04-17

User-reported correctness fixes on top of v2.8.3.

### Fixed
- **`kr <prog>.krbo` SIGBUS on Android** — compile_fat's android-arm64 slice
  was missing the 8-byte static-data alignment that direct `--emit=android`
  applies. The resulting slice was 4 bytes shorter and every string/static
  reference shifted; bionic's loader SIGBUSed before main ran. Fat slice
  is now byte-identical to the direct emit output.
- **`println(f32_var)` printed garbage / `-0.000000`** — `f32 x = 6.9`
  took an f64 literal and relabeled the vreg as f32 without narrowing the
  bits; cvtss2sd then read the low 32 bits of the f64 pattern, producing
  a tiny negative number. VarDecl now emits `IR_F64TOF32` on f64→f32
  assignment (and symmetric `IR_F32TOF64` for `f64 x = 1.5f`).
- **Programs without explicit `exit()` segfaulted on return from main** —
  the IR path was missing the auto-insert `exit(0)` syscall that the
  legacy codegen has. Fixed for both x86_64 and ARM64 IR backends.
- **`--emit=linux-x86_64` / `--emit=linux` / `--emit=elf` / `--emit=windows` /
  `--emit=macos`** rejected as unknown formats. Added as aliases for
  `elfexe` / `pe` / `macho`.

## v2.8.3 — 2026-04-17

Language-level polish and Android correctness.

### Added
- **Strict `bool` type** — new keyword, typed `true`/`false`, stored as 1 byte.
  Sema rejects `uint64 x = true` / `bool b = some_int_literal` when the literal
  is tagged with a conflicting type (partial strictness; full strictness gated
  on a future `as` value-cast operator).
- **Strict `char` type + `'x'` literal** — character literal syntax with
  `\n` / `\t` / `\r` / `\0` / `\\` / `\'` / `\"` escapes.
- **Typed `print` / `println`** — routes to a new runtime pipeline:
  `fmt_uint` for integers, `fmt_f64` for floats, `fmt_bool` for bools,
  single-byte write for chars. No more IEEE-bit-pattern dumps when printing f64.
- **Variadic `print(a, b, c)` / `println(a, b, c)`** — strings and typed
  expressions, space-separated, optional trailing `\n` for `println`.
- **f-string interpolation** — `f"x = {expr}"`, with `{{` / `}}` escapes.
  Each `{expr}` routes through the type-directed formatter.
- **IR arena reuse** — `ir_init`, `ir_liveness_init`, `ir_graph_color`, and
  the regalloc inits lazy-allocate shared arenas instead of freshly `alloc`ing
  per function.

### Fixed
- **Android SIGBUS on programs with no static data** — PT_LOAD RW segment was
  being emitted with `p_memsz=0`, which Bionic's dynamic linker rejects by
  SIGBUSing the process before `main()` runs. Fix patches `p_memsz` with the
  page-aligned size (min 64 KB) while keeping `p_filesz=0` for the empty case.
  Applies to `--emit=android` in `compile()` and both android slices in
  `compile_fat()`.
- **Unary minus on floats** — `-3.14` was using integer two's-complement on
  the IEEE 754 bit pattern, yielding garbage. Now lowered as `IR_FSUB(0.0, x)`
  when the operand's fkind is float.
- **Token capacity bump** (196608 → 262144) — current `krc.kr` exceeds the old
  196608-token cap. Pre-2.8.3 bootstrap compilers SIGSEGV on this source.

### Verified
- 335/335 tests pass on Linux x86_64 with IR default.
- Bootstrap fixed point on x86_64 (1,491,135 B) and ARM64 under qemu.

## v2.8.2 — 2026-04-17

Multi-target IR backend complete. Self-compile works on all 8 platforms.

### Added
- **ARM64 IR emitter** (`src/ir_aarch64.kr`) — AArch64 machine-code backend fed by
  the same SSA IR as x86_64. Covers regalloc, arithmetic, comparisons, memory,
  control flow, calls, syscalls, floats, atomics, `asm{}`, and exec.
- **Cross-OS syscall abstraction** — the IR emits Linux-, macOS-, and
  Android-specific syscall conventions from one set of opcodes. `fchmodat`
  (ARM64 syscall 53), `openat` arg shifts, and the macOS entry ABI all resolve at
  emission time.
- **x86_64 and ARM64 Windows PE support in IR** — IR calls into the PE Import
  Address Table for Win32 APIs (`CreateProcessA`, `ReadFile`, `WaitForSingleObject`,
  `VirtualAlloc`, etc.); no syscalls on Windows.
- **macOS self-compile CI job** — validates stage-2 self-compile on
  macos-14 ARM64 with an explicit `.krbo` path.

### Fixed
- **macOS ARM64 `main()` entry ABI** — Mach-O passes `argc`/`argv` in `x0`/`x1`
  (function-call convention), not on the stack like Linux ELF. Both IR and legacy
  codegen now branch on `target_os == 1` to read registers instead of `[SP]`.
- **IR memset liveness** — `memset` was not recorded as defining its destination
  vreg, so the allocator could overwrite the pointer mid-fill.
- **ARM64 spill safety** — large-offset-safe `LDR`/`STR` sequences for spills and
  prologues; removed mid-function `SP` shifts that clashed with spill slots;
  disambiguated `SP` vs `XZR` in `ADD` register encoding.
- **`VarDecl` initializer aliasing** — variable declarations now COPY the init
  value into a fresh vreg so subsequent writes don't poison the source.
- **Liveness off-by-one** — reverse-walk interference construction corrected.
- Windows PE IR bugfixes — `ReadFile` lpOverlapped offset, valid `&bytesRead`
  pointer, `CreateProcessA`/`WaitForSingleObject`/`GetExitCodeProcess`/`ExitProcess`
  wiring for `IR_EXEC` / `IR_EXEC_ARGV`.

### Verified
- 311/311 tests pass on Linux x86_64 with IR as the default backend.
- Bootstrap fixed point (`krc3 == krc4`) holds on all 8 platform targets:
  Linux, macOS, Windows, Android × x86_64, ARM64.

## v2.8.0–v2.8.1 — 2026-04-15

IR backend promoted to default.

### Added
- **`--ir` default** — IR codegen replaces the direct AST walker for all new
  compiles. `--legacy` still falls back to the old path for parity checks.
- **IR coverage completed** — atomics, volatile, inline assembly with I/O
  constraints, 7+ argument calls, struct arrays, slices, device registers,
  static data, tuples, struct-by-value, signed comparisons, float arithmetic.
- Graph-coloring register allocator with interference graph and clobber
  handling on binary ops.

### Fixed
- 310 tests green on IR. Stage-2 self-compile verified.
- Multiple regalloc and liveness fixes discovered by self-compile.

## v2.7.0–v2.7.1 — 2026-04-14

IR scaffolding and float support.

### Added
- **SSA IR foundation** (`src/ir.kr`) — 90+ opcodes, basic block arena,
  AST→IR lowering, iterative liveness analysis, first x86_64 emission pipeline.
- **`--emit=ir`** dumps IR in human-readable form for debugging.
- **Float types `f16`/`f32`/`f64`** with arithmetic, comparisons, conversions,
  `sqrt`/`fma` intrinsics, and a `std/math_float.kr` math library. Full SSE /
  NEON ABI passing. FMA builtin and `f16`↔`f32` conversions on both targets.

## v2.6.2–v2.6.3 — 2026-04-12

Compression and 8th platform slice.

### Added
- **LZ-Rift compression** replaces LZ4 for `.krbo` payloads.
- **BCJ (branch/call/jump) filter** before compression improves ratio on
  machine-code slices.
- **8th target slice**: Android x86_64 joins Android ARM64, so `.krbo` fat
  binaries now cover all 8 OS × arch combinations.

## v2.6.1 - 2026-04-11

Living compiler fully realized + cross-platform verification.

### Added

**Living compiler — all five blueprint stages now implemented:**

- **Migration engine** (`krc lc --fix`, `krc lc --fix --dry-run`):
  source-to-source rewriter that applies auto-fixes in place. Currently
  handles `legacy_ptr_ops` — converts `unsafe { *(addr as T) -> v }` to
  `v = loadN(addr)` and `unsafe { *(addr as T) = val }` to
  `storeN(addr, val)`. `--dry-run` previews without writing.
- **Proposal engine**: 7-proposal registry covering both implemented
  features (slice params, device blocks, load/store builtins, short
  aliases) and planned ones (versioned profiles, tail_call, extern fn).
  Proposals with satisfied triggers fire in the normal lc report with
  before/after snippets and rationale.
- **Governance layer**: each proposal has a lifecycle state
  (`experimental` / `stable` / `deprecated`). `krc lc --list-proposals`
  prints the full registry with current states.
- **Versioned language profiles**: `#lang stable` and
  `#lang experimental` directives parsed at the start of a file. The
  lexer records the profile for downstream feature gating.

### Fixed

- **compile_fat re-parse corruption**: the for-loop parser destructively
  mutates source bytes and tokens to synthesize the `1` literal for its
  desugared while-loop. `compile_fat` re-parses the source up to 7 times
  (once per platform slice), so on the second parse everything was
  corrupted. Files with for loops failed fat binary builds with
  `expected token, got integer '1'`. Fix: snapshot source and tokens at
  the top of `compile_fat` and restore before each subsequent parse.
- **`byte` and `addr` keywords removed**: they were documented as short
  aliases but making them reserved words broke any program using them
  as variable names (very common). `u8/u16/u32/u64/i8/i16/i32/i64`
  remain as aliases.

### Verified

- **64/64 platform cross-compile matrix** — every example compiles and
  runs correctly for every target: Linux x86_64, Linux ARM64, Windows
  x86_64, Windows ARM64, macOS x86_64, macOS ARM64, Android ARM64, plus
  fat binaries (7-slice `.krbo`).
- Bootstrap fixed point holds, 131/131 tests pass.

## v2.6.0 - 2026-04-11

Major language expansion — pointers, arrays, and MMIO made first-class.

### Added
- **Short type aliases**: `u8/u16/u32/u64`, `i8/i16/i32/i64`, `byte`, `addr`.
  All map to the same storage as the long forms (`uint8`..`int64`).
- **Pointer load/store builtins**: `load8/16/32/64(addr)` and
  `store8/16/32/64(addr, val)` — the clean way to read/write memory.
  Much shorter than `unsafe { *(addr as u32) = val }`.
- **Volatile pointer builtins**: `vload8/16/32/64` and `vstore8/16/32/64`
  emit the load/store plus a memory barrier (`mfence` on x86_64, `DSB SY`
  on ARM64) — for MMIO.
- **`print_str(s)` / `println_str(s)`**: print the contents of a
  null-terminated string from a variable pointer. Fixes the long-standing
  issue where `println(int_to_str(42))` printed the pointer address.
- **Static arrays**: `static u8[N] name` at module level — allocates N
  bytes in the data section.
- **Struct arrays**: `Point[10] pts` with `pts[i].field` read/write syntax.
- **Slice parameters**: `fn foo([u8] data)` takes a (ptr, len) fat pointer.
  Inside the function, `data.len` reads the length. Callers pass two
  arguments (pointer and length).
- **Device blocks for MMIO**: `device UART0 at 0x3F201000 { Data at 0x00 : u32 ... }`.
  Reads and writes to device fields compile to volatile load/store with
  the appropriate barrier.
- **`examples/` directory**: runnable programs for every feature.

### Fixed
- **Method calls**: `p.method()` now parses correctly (was a parser error).
- **Struct-by-value parameters**: `fn foo(Point p)` now registers `p` as
  a struct variable, so `p.field` inside the function works.
- **`std/io.kr` `print_line` and `print_kv`**: previously called
  `println(s)` which printed pointer addresses. Now use `print_str`.

### Docs
- **LANGUAGE.md**: rewritten to match what the compiler actually does.
  Removed the kernel-safety sections (`@ctx`, `@eff`, `lock`, `percpu`,
  `tail_call`, `critical`, etc.) that were documented but not implemented.
- **README.md** and **getting-started.md**: updated with the new pointer
  syntax, corrected built-in list, and real examples.

### Deferred
- `extern fn` declarations with ELF relocation emission — planned, not
  implemented yet. Requires adding `.rela.text` relocations for
  `R_X86_64_PLT32` and `R_AARCH64_CALL26`.

## v2.5.2 - 2026-04-10

### Added
- **`scan_int()` in std/io.kr**: reads a line from stdin and parses it as an integer (handles whitespace and negative sign).
- **`scan_str()` in std/io.kr**: reads a line from stdin (up to 1024 bytes).

### Fixed
- **ARM64 volatile barriers**: changed `DMB ISH` to `DSB SY` for MMIO correctness (ensures write completion, not just ordering).
- **x86_64 LEA optimization**: `pinned_param ± imm` emits `lea rax, [rbx ± imm]` (4 bytes vs 18).
- **Buffer size increases**: `fn_table`, `static_table`, `fnaddr_fixup_table` increased to 1024; `ret_fixups` to 256.

## v2.5.0 - 2026-04-09

### Added
- **`syscall_raw` builtin**: raw syscalls on all platforms.
- **ARM64 >8 parameter support**: AAPCS64 stack overflow for functions with more than 8 arguments.
- **`krc fmt` auto-formatter**: `krc fmt <file.kr>` auto-formats KernRift source.
- **`--emit=asm` improved decoders**: x86_64 and ARM64 disassembly now includes full operands.
- **std/time.kr**: `clock_gettime`, `nanosleep` for time operations.
- **std/log.kr**: structured logging with levels.
- **std/net.kr**: raw socket operations.

### Tested
- for-loop, enum, string escape tests (125 total).

### Fixed
- **`str_fixups` buffer overflow**: increased from 1024 to 4096; fixes Windows PE generation for large programs.
- **for-loop parser and Block node codegen**: correct parsing and code generation for `for` loops.

## v2.4.1 - 2026-04-08

### Added
- **Atomic builtins**: `atomic_sub`, `atomic_and`, `atomic_or`, `atomic_xor` — arithmetic and bitwise atomic operations on x86_64 (`LOCK` prefix) and ARM64 (`LDXR`/`STXR`).
- **Signed pointer cast types**: `int16`, `int32`, `int64` now work in `unsafe`/`volatile` pointer operations (was uint-only).
- **`--emit=asm` disassembly**: `--emit=asm` now produces a disassembled listing with function labels.
- **`krc --help` / `krc -h`**: compiler prints usage information instead of crashing.
- **`kr --version` / `kr --help` / `kr` (no args)**: runner prints proper output instead of crashing.

### Fixed
- **Android `kr` runner**: tries `/data/local/tmp` first for adb push, falls back to cwd for Termux.
- **Termux SELinux**: `kr` uses a shell wrapper to bypass SELinux `execve` restriction on Termux.
- **Android linker argv shift**: detects and skips injected exe path from the Android linker.
- **`exec_process` robustness**: restores SP on failure and saves `errno`.
- **`exec_process` environment**: passes environment to `execve`.
- **Functions with >6 parameters**: overflow args now correctly passed on the stack (SysV x86_64 ABI). Fixes `panel_new`, `button_new`, `progress_new`.
- **`--emit=asm` MRS/MSR decoder**: fixed bitmask `0xFFE00000` to `0xFFF00000`.

## v2.4.0 - 2026-04-08

### Added
- **uint16 pointer operations**: read/write through `u16` pointers in `unsafe`/`volatile` blocks (both x86_64 and ARM64).
- **ARM64 MSR/MRS system register access**: inline `asm` blocks can now read/write 20+ kernel-mode system registers via MRS/MSR instructions.
- **Volatile memory barriers**: `volatile { ... }` blocks now emit hardware memory barriers (`mfence` on x86_64, `DMB ISH` on ARM64).
- **Atomic builtins**: `atomic_load`, `atomic_store`, `atomic_cas`, `atomic_add` — emits `LOCK` prefix on x86_64 and `LDXR`/`STXR` sequences on ARM64.
- **Builtin argument count validation**: semantic analyzer now checks argument counts for all builtin functions at compile time.
- **std/color.kr**: `rgb`, `rgba`, `alpha_blend`, `color_lerp`, `darken`/`lighten`, 11 named color constants.
- **std/fixedpoint.kr**: 16.16 fixed-point math — `mul`, `div`, `sqrt`, `lerp`, `clamp`.
- **std/memfast.kr**: `memcpy32`/`memcpy64`, `memset32`/`memset64`.
- **std/fb.kr**: framebuffer primitives — `pixel`, `rect`, `line`, `blit`, `clear`, `rect_outline`.
- **std/font.kr**: complete 8x16 bitmap font covering ASCII 32–126 (95 characters).
- **std/widget.kr**: UI widgets — `panel`, `label`, `button`, `progress_bar`, `text_input`.

### Tested
- 13 new tests for uint16, atomics, volatile, and MSR/MRS (119 total).

## v2.3.0 - 2026-04-05

### Fixed
- **kr runner execution**: `kr` runner now executes extracted binaries via `set_executable` + `exec_process`.
- **exec_process Windows crash**: `exec_process` uses `lpApplicationName` to avoid read-only string crash.
- **kr runner Windows args**: `kr` runner correctly parses Windows command line via `win_init_args_r`.
- **Android kr temp path**: Android `kr` uses `/data/local/tmp/.kr-exec` (no `/tmp` on Android).
- **exec_process argv**: `exec_process` passes proper `argv` array to `execve`.

### Changed
- **Release workflow**: add macOS and Android binaries to release workflow (17 total assets).

## v2.2.0 - 2026-04-03

### Added
- **Android ARM64 support**: PIE ELF format for Android `aarch64` targets.
- **Semantic analysis pass**: argument count checking, missing return detection, duplicate function detection.

### Fixed
- **ARM64 codegen fixes**: SP encoding, large stack frames, and bit operation correctness.
- **Windows PE fixes**: stack alignment and digit buffer overflow.

## v2.1.1 - 2026-04-02

### Added
- **Universal fat binary**: `.krbo` now contains 7 slices — Linux ELF (x86_64 + arm64), Windows PE (x86_64 + arm64), macOS Mach-O (x86_64 + arm64). One binary runs everywhere.
- **BCJ compression filters**: x86_64 and AArch64 Branch/Call/Jump filters normalize instruction offsets before LZ4 compression, yielding ~9% better compression on real binaries.
- **Loader-resolved IAT**: Windows PE binaries have all 13 API imports (ExitProcess, GetStdHandle, WriteFile, CreateFileA, ReadFile, CloseHandle, VirtualAlloc, GetCommandLineA, GetFileSizeEx, CreateProcessA, WaitForSingleObject, GetExitCodeProcess, GetModuleFileNameA) resolved directly by the Windows PE loader at startup — no runtime GetProcAddress resolver needed.
- **Windows `kr` runner**: `kr.exe` extracts and executes Windows PE slices from `.krbo` fat binaries using CreateProcessA.
- **Windows stdlib support**: `install.ps1` downloads the standard library to `%LOCALAPPDATA%\KernRift\std\`. The compiler discovers stdlib via `GetModuleFileNameA` relative to its own path.
- **New built-in functions**: `get_target_os()`, `get_arch_id()`, `exec_process(path)`, `get_module_path(buf, size)` — compile-time platform detection and cross-platform process execution.
- **VS Code file icon**: `.kr` files show a minimal blue cracked K icon (auto-enabled via `languages[].icon`, no theme selection needed).
- **macOS Mach-O in fat binary**: Cross-compiled from Linux using existing `--emit=macho` support, tested via GitHub Actions macOS runners.

### Fixed
- **Undeclared identifier detection**: Using an undeclared variable (e.g., `cli_argv` without `static` declaration) now produces `error: use of undeclared identifier 'cli_argv'` at compile time instead of silently compiling to a null pointer dereference (SIGSEGV at runtime).
- **Fat binary buffer overflow**: Output buffer was 1MB but 6-slice compressed data exceeded it, causing silent truncation. Increased to 4MB.
- **Cross-platform CI tests**: `|| true` in test harness was swallowing exit codes, making all non-zero exit tests appear to fail on macOS.
- **Windows install script**: `install.ps1` now downloads from GitHub releases (was looking for local `dist/` binary that doesn't exist).
- **Release CI**: Bootstraps from previous release binary instead of outdated Rust `kernriftc`.

## Unreleased

### Added
- **Kernel-first features**: 10 features for bare-metal and kernel development:
  - **Inline assembly**: `asm("nop")` and `asm { "cli"; "sti" }` with x86_64 privileged instructions (cr0/cr3/cr4, lgdt, lidt, invlpg, cpuid, wrmsr, rdmsr, in/out, swapgs, iretq) and ARM64 system instructions (wfi, wfe, sev, isb, dsb, dmb, svc, eret). Raw hex byte emission for arbitrary encodings.
  - **@naked functions**: No prologue/epilogue — pure assembly bodies for ISR entry points.
  - **@noreturn functions**: Marks diverging functions (epilogue omitted).
  - **@packed structs**: No alignment padding between fields.
  - **@section attribute**: Place functions in specific linker sections (stored for future linker script support).
  - **Signed comparisons**: `signed_lt()`, `signed_gt()`, `signed_le()`, `signed_ge()` builtins using x86 setl/setg and ARM64 CSET LT/GT.
  - **Bitfield operations**: `bit_get()`, `bit_set()`, `bit_clear()`, `bit_range()`, `bit_insert()` builtins for hardware register manipulation.
  - **Volatile blocks**: `volatile { ... }` as explicit MMIO intent (same codegen as unsafe, forward-compatible with future optimizer).
  - **Stack size warnings**: Compile-time warning when a function's stack frame exceeds 4096 bytes.
  - **Freestanding mode**: `--freestanding` flag disables _start trampoline, auto-exit, and OS-specific syscall wrappers.
- **Self-contained toolchain**: `kernriftc` now produces native executables for all major platforms without any external tools.
  - Native ELF executable writer (`--emit=elfexe`) — no longer needs `ld`.
  - Native `.a` archive writer (`--emit=staticlib`) — no longer needs `ar`.
  - PE32+ executable writer for Windows x86_64 and AArch64 (with import directories).
  - Mach-O executable writer for macOS x86_64 and AArch64 (with dyld/libSystem linkage).
  - Native host executable emitter (`--emit=hostexe`) — no longer needs `cc`/`gcc`/`clang` on any platform.
- **6 platform runtime blobs**: hand-assembled machine code for Linux/macOS/Windows x86_64 and AArch64. Implements `_start`, `__kr_exit`, `__kr_write`, `__kr_mmap_alloc`, `__kr_alloc`, `__kr_dealloc`, `__kr_getenv`, `__kr_exec`, `__kr_str_copy`, `__kr_str_cat`, `__kr_str_len`.
- **Port I/O intrinsics**: `inb(port)`, `outb(port, val)`, `inw`, `outw`, `ind`, `outd` — x86_64 built-in intrinsics that emit native `IN`/`OUT` instructions. AArch64 produces a clear compile-time error (ARM has no port-mapped I/O).
- **`@syscall(nr, args...)` intrinsic**: generic syscall for Linux/macOS on both x86_64 and AArch64.
- **9 built-in host functions**: `write`, `alloc`, `dealloc`, `getenv`, `exec`, `exit`, `str_copy`, `str_cat`, `str_len` — available in `@ctx(host)` code without `extern fn` declarations, mapped to `__kr_*` runtime symbols.
- **Slice indexing**: `buf[i]` read and `buf[i] = val` write syntax for array element access.
- **KrboFat v2**: format version bumped with `runtime_offset`/`runtime_len` fields per entry.

### Changed
- **ApexRift drivers migrated**: all 7 driver `.kr` files now use built-in `inb`/`outb` intrinsics instead of `extern fn aos_inb/outb`.
- **`build.kr` migrated**: build script uses built-in host functions (`write`, `getenv`, `exec`, `str_len`, `exit`) instead of libc externs (`puts`, `system`, `getenv`, `exit`).
- Relaxed canonical-exec validation: general-purpose code with multiple variables and computed returns now compiles without rejection.

## v1.0.0 - 2026-03-24

### Added
- AArch64 (ARM64) backend: `aarch64-sysv` (Linux), `aarch64-macho` (macOS), `aarch64-win` (Windows).
- `KRBOFAT` fat binary container: 8-byte magic `KRBOFAT\0`, LZ4-compressed per-arch slices, fat-first detection (checked before single-arch `KRBO` magic).
- Default `kernriftc <file.kr>` output is now a fat binary (`.krbo`) containing x86_64 and ARM64 slices.
- `--arch x86_64|arm64|aarch64` flag: routes compilation to the specified target; output is still a fat binary. `aarch64` is an accepted alias for `arm64`.
- `--emit=krbofat` explicit fat binary emit mode (equivalent to default compile).
- `--emit=krboexe` for single-arch x86_64 KRBO (unchanged from prior behavior when requesting single-arch output explicitly).
- Dual-file output for `--emit=elfobj`, `--emit=asm`, `--emit=staticlib` without `--arch`.
- `kernrift` runner: fat-first detection reads 8-byte magic before the 4-byte single-arch check; extracts host-arch slice and executes it.
- ARM64 I-cache flush: `kernrift` flushes the instruction cache after writing ARM64 code to executable memory (required for AArch64 coherence on all Linux/macOS ARM64 hosts).
- New `krir` crate constants and APIs: `KRBO_ARCH_AARCH64` (`0x02`), `KRBO_FAT_MAGIC`, `KRBO_FAT_VERSION`, `KRBO_FAT_ARCH_X86_64`, `KRBO_FAT_ARCH_AARCH64`, `KRBO_FAT_COMPRESSION_NONE`, `KRBO_FAT_COMPRESSION_LZ4`, `emit_aarch64_executable_bytes()`, `emit_aarch64_elf_object_bytes()`, `emit_aarch64_macho_object_bytes()`, `emit_aarch64_coff_object_bytes()`, `emit_krbofat_bytes()`, `parse_krbofat_slice()`.
- New `krir` types: `TargetArch::AArch64`, `TargetAbi::Aapcs64`/`Aapcs64Win`, `BackendTargetId::Aarch64Sysv`/`Aarch64MachO`/`Aarch64Win`, `AArch64IntegerRegister` (X0–X15, X19–X30, Sp, Xzr; X16/X17/X18 excluded), `lower_executable_krir_to_aarch64_asm()`.
- New `kernriftc` CLI: `BackendArtifactKind::KrboFat` ("krbofat").
- New spec docs in `docs/spec/`: `aarch64-asm-linear-subset-v0.1.md`, `aarch64-object-linear-subset-v0.1.md`, `backend-target-model-aarch64-sysv-v0.1.md`, `backend-target-model-aarch64-macho-v0.1.md`, `backend-target-model-aarch64-win-v0.1.md`, `krbofat-container-v0.1.md`.

### Fixed
- `kernrift` runner: `map_uart_buffer` falls back to a kernel-chosen address when `mmap(MAP_FIXED)` at `0x10000000` is rejected (macOS CI ARM64 and Windows CI return `ENOMEM`/`null` for fixed mappings); programs with no MMIO (e.g. `examples/smoke_noop.kr`) are unaffected.
- `kernrift` runner (Unix): `map_executable` now maps `PROT_READ|PROT_WRITE` first, copies code, then `mprotect`s to `PROT_READ|PROT_EXEC`; avoids rejection of `PROT_WRITE|PROT_EXEC` on macOS CI (W^X enforcement).
- `kernrift` runner (Windows): `map_executable` calls `FlushInstructionCache` after writing JIT code; fixes SIGILL (exit 132) on Windows ARM64 where the I-cache and D-cache are incoherent.
- `krir` tests: 9 ELF-link tests now compile-gated with `#[cfg(all(unix, target_arch = "x86_64"))]`; `ld` on Windows emits PE (MZ magic), not ELF — those tests no longer run on Windows.

### Platform notes
- **macOS x86_64**: CI builds and ships the binary but execution on Intel Mac hardware has not been independently verified. Use with caution and report any issues.

### Tested
- `examples/smoke_noop.kr` compiled on Pi 400 (aarch64 Linux), fat binary pulled and run on x86_64 — exit 0.
- `examples/smoke_noop.kr` compiled on x86_64, fat binary run on Pi 400 — exit 0.

## v0.3.1 - 2026-03-23

### Added
- `kernrift` split into its own crate so `cargo install` tracks both binaries independently.
- `elfexe` emit target: `kernriftc --emit=elfexe` links an ELF ET_EXEC binary using `ld.lld`/`ld`.
- Dead function elimination pass: strips functions unreachable from `@export`/`@ctx(boot)`.
- Link-time lock graph merge: `kernriftc link` detects cross-module lock-order cycles.
- `kernriftc lc` alias: short form for `kernriftc living-compiler` (alias kept).
- Three new living-compiler patterns: `irq_raw_mmio`, `high_lock_depth`, `mmio_without_lock`.
- `lc --ci`: exit 1 if any suggestion fitness ≥ 50 (override with `--min-fitness N`).
- `lc --diff <file>`: show only new/worsened suggestions vs git HEAD.
- `lc --diff <before> <after>`: two-file local diff, no git dependency.
- `lc --fix --dry-run`: preview tail-call fixes as a unified diff.
- `lc --fix --write`: apply tail-call fixes in place, atomically.

### Improved
- **Syntax error messages** — all TokParser diagnostics now show human-readable token names
  instead of Rust debug format (e.g. `got '{'` instead of `got LBrace`).
  Specific improvements:
  - Missing return type after `->`: suggests valid types and `-> u64` example.
  - `if` without a condition: points at the `{` and suggests a boolean expression.
  - `let` keyword: directs to typed declaration syntax (`u64 x = ...`).
  - Undeclared variable assignment: names the variable and suggests declaration syntax.
  - Duplicate symbol: includes source location in the error.
  - Missing comma between call arguments: flags the unexpected token.
  - `mmio`/`mmio_reg` inside a function body: reports module-scope restriction.
  - `expect_kind` and all inner parser helpers use readable token names.
- `token_kind_to_str` is now exhaustive — every `TokenKind` variant maps to a display string.

## v0.2.10 - 2026-02-27

### Changed
- KRIR v0.1 acceptance script added: `tools/acceptance/krir_v0_1.sh`.
- Verify-report schema documentation tightened and strictness negative tests added for unknown keys/invalid enum values.
- KRIR spec updated with explicit verify-report ABI strictness table.

### Notes
- Product-only release.
- No infra/release workflow changes.
- `v0.2.9` remains frozen.

## v0.2.9 - 2026-02-27

### Changed
- KRIR v0.1: added schema-validated verify report ABI v1 (`docs/schemas/kernrift_verify_report_v1.schema.json`).
- `verify --report` now validates emitted report JSON against embedded schema with deterministic canonicalization.
- Expanded golden matrix for verify/report edge cases:
  - invalid UTF-8 contracts
  - schema-invalid contracts
  - signature mismatch
  - invalid signature/public key parsing
  - report overwrite refusal
- Aligned verify report output writing to guarded safe-write behavior (no overwrite + staged write flow).

### Notes
- User-visible product update: verify report format and coverage are now regression-locked in golden tests.

## v0.2.8 - 2026-02-23

### Changed
- Infra-only: release pipeline now signs/verifies archives only (`.tar.gz`, `.zip`).
- `.sha256` files remain unsigned convenience artifacts.

### Notes
- No compiler behavior changes vs v0.2.7.

## v0.2.7 - 2026-02-23

### Changed
- Fixed Windows cosign self-verification identity regex in release workflow.

### Notes
- `v0.2.6` introduced portable Linux checksums + signature self-verify, but release failed on Windows identity regex mismatch; use `v0.2.7`.

## v0.2.6 - 2026-02-23

### Changed
- Linux release checksum files now use archive basenames (portable `sha256sum -c` outside CI workspace layout).
- Release pipeline now self-verifies cosign signatures/certificates before uploading artifacts.

### Notes
- Infra-only release: no compiler behavior changes vs v0.2.5.

## v0.2.5 - 2026-02-23

### Changed
- Added `kernriftc --version` / `kernriftc -V` output (`kernriftc <semver>`) for release automation checks.

### Notes
- `v0.2.4` introduced release gating/signing workflow changes but failed release execution due missing CLI `--version`; use `v0.2.5`.

## v0.2.4 - 2026-02-23

### Changed
- Release pipeline now runs `fmt`/`clippy`/`test` gates before packaging artifacts.
- Release pipeline now signs artifacts with cosign keyless and publishes `.sig` + `.cert` files.
- Release build uses `--locked` and enforces tag/version match (`vX.Y.Z` == `kernriftc --version`).

### Notes
- This release is product-aligned and supersedes infra-only release tags (`v0.2.1`, `v0.2.2`).

## v0.2.3 - 2026-02-23

### Changed
- Infra: CI guards + release automation; no compiler behavior changes since v0.2.0.
- Versioning policy: tags/releases now track `kernriftc --version` (product-aligned).

### Notes
- v0.2.1 and v0.2.2 were infra-only tags; v0.2.3 is the aligned product tag.

## v0.2.0 - 2026-02-22

### Added
- Integrated policy gate in `check`:
  - `kernriftc check --policy <policy.toml> <file.kr>`
  - `kernriftc check --policy <policy.toml> --contracts-out <contracts.json> <file.kr>`
- Policy evaluator command:
  - `kernriftc policy --policy <policy.toml> --contracts <contracts.json>`
- Canonical contracts artifact outputs from `check`:
  - `--contracts-out`, `--hash-out`, `--sign-ed25519`, `--sig-out`
- Artifact verification command:
  - `kernriftc verify --contracts <contracts.json> --hash <contracts.sha256> [--sig <contracts.sig> --pubkey <pubkey.hex>]`

### Changed
- Policy diagnostics are now deterministic and code-prefixed:
  - `policy: <CODE>: <message>`
- Policy `max_lock_depth` is evaluated from `report.max_lock_depth`.
- Exit code split is enforced:
  - `0` success
  - `1` policy/verification deny
  - `2` invalid input/config/schema/decode/tooling errors

### Safety Hardening
- Embedded contracts schema is used for validation (distro-safe, no repo path dependency).
- `check` refuses overwriting existing output files.
- Output writes use staged temp files before commit.
- `verify` now requires UTF-8 contracts content and schema/version-valid contracts payload (not only hash/signature match).
