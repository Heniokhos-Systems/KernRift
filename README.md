# KernRift

**KernRift is a bare-metal systems programming language and compiler created by Pantelis Christou.**

A self-hosted systems language compiler for kernel-first development. KernRift compiles itself — no Rust, no C, no LLVM, no external toolchain. It produces native executables for x86_64 and AArch64 on Linux, Windows, macOS, and Android, with BCJ+LZ-Rift-compressed fat binaries as the default output (8 platform slices per `.krbo`). The `kr` runner executes `.krbo` fat binaries on any supported platform. The compiler self-hosts on all 8 targets, with the per-target caveats in [What is actually proven](#what-is-actually-proven) — read that before relying on any of them. The compiler ships with an **optimising IR backend** — not SSA; linear three-address code over unbounded vregs, with named variables reusing one vreg across assignments — with liveness analysis, graph-coloring register allocation, an AST-level function inliner, Briggs/George copy coalescing, LICM, constant folding, DCE, and CSE — producing native machine code for all targets directly from the IR, no assembler in the loop.

Beyond the eight 64-bit hosted platform targets, the same IR feeds **five 32-bit
backends** — hosted/mobile **ARM32** (`--arch=arm32`, ARMv7-A A32 EABI5 + VFPv3-D16 `f32`/`f64`) and
**x86** (`--arch=x86`, IA-32 / i686 + SSE2 `f32`/`f64`), plus the **embedded backends**
32-bit RISC-V (`--arch=riscv32`, RV32IMAFD + ILP32), Xtensa LX6 (`--arch=xtensa`), and the
**ESP32** machine target (`--target=esp32`), which emits a direct-boot image the
mask ROM loads straight from flash. All 32-bit backends support full 64-bit integer
arithmetic (`u64`/`i64`) via target-independent IR legalization (`ir_legalize_i64`)
and hardware `f32`, plus hardware `f64` on `arm32` (VFPv3-D16), `x86` (SSE2), and
`riscv32` (RV32D); see
[32-bit & embedded targets](#32-bit--embedded-targets--arm32-x86-riscv32-and-xtensaesp32)
for exact per-target status and caveats.

## What is actually proven

![KernRift running bare metal on an AMD Ryzen 9 7900X, booted from USB, printing to VGA text memory](docs/images/baremetal-ryzen-2026-08-13.jpg)

*2026-08-13. A KernRift program, compiled by KernRift, booted from a USB stick
on a physical AMD Ryzen 9 7900X with no operating system underneath it. The
values are computed at runtime, not printed literals. The `cpu` line is read
out of `CPUID` leaves `0x80000002`–`0x80000004` by the program itself — under
emulation that line reads `QEMU Virtual CPU version 2.5+`, so the photograph
authenticates itself. Source:
[`tests/target_none/boot/hw_sentinel_x86.kr`](tests/target_none/boot/hw_sentinel_x86.kr).*

Read this table before anything else in this README. It is the honest version
of every capability claim below it, and where the two disagree, this table
wins.

| Status | Meaning |
|---|---|
| 🟢 **Real hardware** | Ran on physical silicon, with evidence that could not have been produced under emulation. |
| 🔵 **CI-verified** | Runs on every push, on a real runner of that OS/arch. |
| 🟡 **Emulated, translated, or partial** | Nothing outside an emulator has run it, or it runs natively but is only partly exercised. The row says which. |
| 🟠 **Experimental** | Usable, but a deliberate subset with limits that will stop you quickly. |
| 🔴 **Not implemented** | Refused at compile time. |
| ⚪ **Out of scope** | A deliberate boundary or an inherent property of the output — not a TODO, and not something to be fixed by trying again. |

### Hosted targets — this is where the real coverage is

| Target | Status | What was actually run |
|---|---|---|
| Linux x86_64 | 🔵 CI-verified | Self-compiles to a bootstrap fixed point; the full **5885-test** suite runs, and every row passes but the 1 known red row listed in `tests/pe_unwind_known_reds.lst` (#160). This is the primary development target. |
| Linux ARM64 | 🔵 CI-verified | Self-compiles to a fixed point; suite runs on a native ARM64 runner. |
| Windows x86_64 | 🔵 CI-verified + hardware | Self-compile chain on a `windows-latest` runner every push. Also verified 2026-08-14 on a physical **Intel Core Ultra 9 275HX / Windows 11 Pro** laptop: the compiler rebuilt its own source twice on the machine and stages 1-3 are byte-identical (`sha256 5b21ae16…`), with the laptop-built compiler then compiling and running a program correctly. |
| Windows ARM64 | 🔵 CI-verified | Self-compile chain through a fixed point on a `windows-11-arm` runner. |
| macOS x86_64 | 🔵 CI-verified | `cross-platform.yml` runs the x86_64 test binaries and the x86_64 self-compile on a native Intel `macos-26-intel` runner. `ci.yml`'s fat-binary job runs on `macos-26` (ARM64) and executes the x86_64 slice through `arch -x86_64`, i.e. **Rosetta translation**. |
| macOS ARM64 | 🔵 CI-verified (partial self-host) | `macos-verify.yml` cross-compiles `krc` and a dynamic `dlopen`/`dlsym`/`objc_msgSend` smoke binary on Linux and verifies both on a real Apple Silicon `macos-15` runner: `codesign --verify --strict --verbose=2` passes on `krc`-emitted ad-hoc `LC_CODE_SIGNATURE` blobs without invoking `codesign`, `LC_DYLD_CHAINED_FIXUPS` resolves `libSystem`/`Foundation`/`CoreGraphics`/`libobjc`, and `krc_macos_arm64 --version` runs natively. Full self-compile on ARM Macs is still not run in CI. |
| Android ARM64 | 🟢 Real hardware | **Self-compiles to a bootstrap fixed point on a physical phone, and emits signed installable APKs.** Verified 2026-08-14 on a Redmi Note 8 Pro (Android 11, arm64-v8a) under bionic (`/system/bin/linker64`): stage-2 and stage-3 binaries are byte-identical (`sha256 8a39f8f6…`). `--emit=apk` (binary AXML, `resources.arsc`, 16 KiB ZIP alignment, v1 PKCS#7 + v2 ECDSA P-256 signing, `--apk-asset=`, and `--apk-media-service` 1,760-byte Dalvik DEX v035 bridge) verified live on physical Android 5.1.1 (SDK 22), Android 12 (SDK 31), and Android 17 (SDK 37, Galaxy Z Fold 5) handsets with zero Java/Gradle/Android SDK/NDK. |
| Android x86_64 | 🟡 Emulated in CI | The Android artifact is executed by invoking `/lib64/ld-linux-x86-64.so.2` directly on the x86_64 Linux CI box. **No bionic, no device.** |

### Bare metal

| Capability | Status | What was actually run |
|---|---|---|
| **x86_64, GRUB multiboot** | 🟢 **Real hardware (2026-08-13)** | Booted from USB on an **AMD Ryzen 9 7900X** desktop and printed to VGA text memory. The artifact prints the CPU's own brand string from `CPUID` leaves `0x80000002–4`, so the screen is self-authenticating: under emulation that line reads `QEMU Virtual CPU version 2.5+`, and on the desktop it read the AMD part. Source: [`tests/target_none/boot/hw_sentinel_x86.kr`](tests/target_none/boot/hw_sentinel_x86.kr). This is the project's strongest single claim. |
| arm64 bare metal (`--emit=image`) | 🟢 Real hardware | The boot gate's sentinel runs under `qemu-system-aarch64`, but the interesting result is downstream: a **KernRift Phone OS** boots on a Redmi Note 8 Pro (MediaTek MT6785) and drives real peripherals — MMU on with caches, the full 1080×2340 framebuffer, MT6360 PMIC over I2C5, MTK SPI5, and a Novatek NT36672A touchscreen whose ~110 KB firmware the KernRift code downloads into the chip's SRAM each boot. A zero-Rust variant emits the boot image from `krc --emit=image --image-header --stack-top --load-addr` alone — no rustc, no linker script — with the required gzip done by `std/gzip.kr`. That artifact carries a valid arm64 `Image` header (`ARMd` magic, `image_size 0x5780`, flags `0xa`), byte-shaped exactly as `krc` emits today. I have booted this on my own handset; it is not reproducible from this repo alone. |
| UEFI (`--emit=uefi`) | 🟡 QEMU only | Loads and prints under OVMF (x86_64) and AAVMF (arm64) — emulated firmware, not a vendor's. |
| UEFI + Secure Boot | ⚪ Incompatible (measured) | An MS-key OVMF **refuses** the identical artifact that runs with Secure Boot off. The images are unsigned, so a firmware that checks signatures rejects them — that is the system working, not a compile-time refusal or a defect. Signing would need a key, an `sbsign` equivalent, and a `.reloc`-free image the signer accepts; none of that exists here and none is planned. |
| `--reset-vector` | 🟡 QEMU only, by design | A 64 KiB image boots from the CPU reset vector under `qemu -bios`, reaching real → protected → long mode. It *replaces* firmware, so running it on a real board means flashing a BIOS; that is deliberately out of scope. |
| Linux kernel modules (`--emit=lkm`) | 🟢 Real hardware | `examples/hello_lkm.kr` **loads into a running Linux kernel** and executes in kernel space. Verified 2026-08-14 on 7.0.0-28-generic: `insmod` succeeds, `lsmod` shows `hello_kr` resident, `modinfo` reads the license/author/name, and the kernel log carries both the init and exit prints — `Hello from KernRift` at load, `Bye from KernRift` at `rmmod`, which then unloads cleanly. Requires Secure Boot off, since the module is unsigned (it taints `OE`). The `.ko` build is in CI; the load/unload cycle is not, so that part is manual. |

The bare-metal boot gate has **97 legs, all passing**, and runs on every push
— but with the single exception of the multiboot row above, every leg of it is
QEMU.

### 32-bit & embedded targets — ARM32, x86, riscv32, and Xtensa/ESP32

| Target | Status | Detail |
|---|---|---|
| ARM32 (`--arch=arm32`) | 🟢 Real hardware + CI (self-hosting) | ARMv7-A A32 EABI5 + VFPv3-D16 (`f32` and hardware `f64`) + `ldrex`/`strex` atomics + `u64`/`i64` legalization (`umull`) + AAPCS32 C struct-by-value ABI. Emits Linux ELF32 executables, headerless bare-metal flat binaries (`--target=none --emit=image`, PIC, optional ARM Linux zImage `--image-header` + VFPv3-enabling `--stack-top=` boot stub), `Elf32` `.o` (`R_ARM_CALL`), `ET_DYN` `.so` (`R_ARM_GLOB_DAT`), and zero-Java `armeabi-v7a` APKs (standalone or via `--apk-fat-arm32` / `--apk-fat-all`). Verified **15/15** under `qemu-arm` + `qemu-system-arm -M virt` (bare-metal zImage boot with VFPv3 `f64` over PL011) + `ld.lld` + `apksigner`, bidirectional `clang`+`ld.lld` AAPCS32 C ABI, CI `test-32bit` (`make test-32bit` + cross-compiled `krc_arm32 --version`), AND live on physical **Raspberry Pi** and **Samsung Galaxy Watch 7 (`SM-L310`, Exynos W1000, Android 16 / SDK 36)**: 3-stage bit-exact self-compilation fixed point (`krc_arm32 == krc3 == krc4`, `3.10 s` on Pi / `3.65 s` on Watch 7), Android 16 Bionic 32-bit `dlopen()` of `--emit=so`, and a zero-Java `armeabi-v7a` `ANativeActivity` APK rendering `480×480` RGBA frames in 3 ms/frame. `f16` refused. |
| x86 (`--arch=x86`) | 🟢 Native Linux + Wine + CI (self-hosting) | IA-32 / i686 + SSE2 (`f32` and hardware `f64`) + hardware `lock` atomics + `u64`/`i64` legalization (`mul`) + Linux i386 SysV C struct-by-value ABI (`sret` + `ret 4`). Emits Linux ELF32 executables, headerless bare-metal flat binaries (`--target=none --emit=image`, PIC, optional 32-bit Multiboot1 + SSE2-enabling `--stack-top=` boot stub), `Elf32` `.o` (`R_386_PC32`), PIC `ET_DYN` `.so` (`R_386_GLOB_DAT`), zero-Java Android `lib/x86/libmain.so` APKs (`--apk-fat-all`), and Win32 `PE32` (`0x010B`, 12-import `KERNEL32.DLL` IAT: `VirtualAlloc`, `CreateFileA`, `ReadFile`, `WriteFile`, `GetFileSize`, `CloseHandle`, `GetTickCount`, `GetCommandLineA`, `GetModuleFileNameA`, `ExitProcess`). Verified **18/18** natively on Linux 7.0 (`CONFIG_IA32_EMULATION=y`) + `qemu-i386` + `qemu-system-i386 -kernel` (bare-metal Multiboot1 boot with SSE2 `f64` over COM1) + `ld.lld -m elf_i386` + live native `dlopen()` + live Win32 PE32 execution under Wine + bidirectional `clang`+`ld.lld` i386 SysV C ABI, plus **3-stage bit-exact self-compilation fixed points on both Linux IA-32** (`1.96 s`, enforced in CI `test-32bit`) **and Win32 PE32 under Wine** (`krc_win32.exe == krc3 == krc4`, `6.36 MiB`, `6.07 s`). Android `x86` APK is verified with `readelf` + `apksigner` (**no physical x86 Android device**); `f16` refused. |
| ESP32 (`--target=esp32`) | 🟢 Real hardware | `examples/esp32/hello.kr` boots from flash on an ESP32-D0WD-V3 and prints over UART0. Hardware LX6 FPU `f32` (with IEEE-754 `±0.0f` guards), hardware `S32C1I` dual-core SMP atomics (200k concurrent Core 0 + Core 1 `atomic_add` + 100k CAS spinlock verified with zero lost updates), `u64`/`i64` legalization (`muluh`, `fib64(50)` verified live), and freestanding stack-allocated `struct`s verified live on a physical `ESP32-D0WD-V3 (rev v3.1)` over UART0. |
| Xtensa LX6 | 🟢 Real hardware | The backend behind the ESP32 row. Freestanding blobs flashed to real boards have carried downstream projects — including **CarRift**, an ESP32 CAN interface whose KernRift firmware drives a real TI VP230 transceiver, putting actual CANH/CANL on the wire at 500 kbit/s and round-tripping frames, verified 9 resets out of 9 on an ESP32-D0WD-V3. (Bench-validated at the target vehicle's bit rate; it has not yet been attached to a live vehicle bus.) Hosted ELF emission and `-c` relocatables are refused (`not yet implemented`), and neither is on the path to an MCU: you flash a blob, you do not link objects against an OS that isn't there. `f16`/`f64` refused. |
| riscv32 (RV32IMAFD) | 🟡 QEMU + `clang` C ABI + CI | Hosted Linux ELF32, `--freestanding` flat blobs, and `Elf32` `.o` relocatables. Supports RV32M/A/F/D (hardware `f32` + hardware `f64` + `amoswap`/`amoadd`/`lr.w`/`sc.w` atomics), `u64`/`i64` legalization (`mulhu`), `SYS_clock_gettime64` `time_ns()`, and full ILP32 C struct-by-value ABI (**#307 closed**, verified bidirectionally against `clang` + `ld.lld` under `qemu-riscv32`). Differential-tested 68/68 across the default, `--O0` and `--no-coalesce` against the `x86_64` oracle plus 8/8 in `run_rv32f_structs_tests.sh` (`make test-32bit`, CI `test-32bit`). Verified under `qemu-riscv32` only (**no physical RV32 hardware**); `--emit=so` and `f16` refused. |
| **The standard library on 32-bit targets** | 🟡 Partial | Of the 62 `std/` modules, 46 compile for `arm32`, 47 for `x86` and 41 for `riscv32` ([table](#standard-library)). That is a compile check: on 32-bit targets `std/sys.kr`, for one, returns `-ENOSYS` for most of its calls. `xtensa` is not measured (it has no `-c` objects); `std/uart_pl011.kr` compiles there. |

So the general-purpose, library-backed, CI-gated coverage of this compiler is
**x86_64 and ARM64**. The 32-bit backends cover **ARM32** (self-hosting on
physical Raspberry Pi and Galaxy Watch 7 silicon, hardware VFPv3-D16 `f64`,
Android/Wear OS `.so`/APK), **x86** (native Linux IA-32 + `dlopen()` `.so` +
live Wine Win32 PE32 + Android `x86` APK), **riscv32** (RV32IMAF + ILP32 C ABI
under `qemu-riscv32`), and **Xtensa/ESP32** (real dual-core MCU firmware flashed
to real boards).

**v2.11.0 highlights** (full details in [CHANGELOG.md](CHANGELOG.md)):

**Windows can unwind through KernRift code (#143).** PE images and Windows COFF objects now carry `.pdata`/`.xdata` unwind tables, so a fault in KernRift code is reported with its stack, and debuggers and `RtlCaptureStackBackTrace` see the callers. A function sets up a frame pointer only where its stack pointer moves after the prologue, so executed instruction counts are within 0.05 % of v2.10.0 on IR and up to 6.4 % lower on `--legacy`; native timings are within run-to-run noise. Checked natively on a physical Windows 11 x86_64 laptop (a debugger's stack walk chains through each fault fixture) and, for arm64, on GitHub's `windows-11-arm` runner, which walks the same fixtures; `windows-latest` runs the table-carrying x86_64 binaries. Not fixed: KernRift code does not preserve the Win64-nonvolatile `rsi`, `rdi` and `xmm6`-`xmm15` (#160), so C callers must treat them as clobbered; the suite pins this with its one known red row.

- **Windows I/O reports failure.** `read`/`write`, `file_read`/`file_write` and `file_size` return **-5** on a failed Win32 call instead of 0 (which also meant end of file) or a stale stack value (a read from a closed pipe is still end of file), on all four Windows backends, and fds 0..2 are the standard handles everywhere.
- **Breaking:** a second `static` or `const` of the same name is now an error; `@shared` is how two files declare one variable. Until now the second declaration silently became the same variable as the first.
- **Silent failures made errors:** integer literals that overflow 64 bits, character literals with more than one character, running out of stack on Linux and Android (was a bare SIGSEGV), and two `kr` runs at once overwriting each other's program.
- **An honest test count:** skipped rows are counted as skips, not passes, so a box without Wine or qemu no longer reports a clean run.

**v2.10.0 highlights:**

**The release where bare metal stopped meaning QEMU.** A KernRift program, compiled by KernRift, boots from a USB stick on a physical AMD Ryzen 9 7900X with no operating system underneath it — and prints the CPU's own brand string out of `CPUID`, so the photograph above cannot have been produced under emulation. Three more results moved onto real devices in v2.10.0: the compiler self-compiles to a bootstrap fixed point on a physical Android handset under bionic and on a physical Windows laptop, and a KernRift-emitted kernel module loads into a running Linux kernel. Everything else bare-metal — arm64 images, UEFI under OVMF, the reset-vector path — is still QEMU, and [What is actually proven](#what-is-actually-proven) says so per row. Secure Boot is **incompatible** by construction: the images are unsigned. The boot gate has 59 legs and runs in CI on every push, including on a native ARM64 runner.

v2.10.0 also fixed a long list of silent miscompiles, the worst of which made `bool b = true; b * 2` evaluate to **0** on the default backend. See the changelog.

- **`--target=none`** — freestanding, no libc, no host OS. Refuses every OS-bound construct and routes `print`/`println`/f-strings/`alloc` through pluggable write/alloc providers instead.
- **`--emit=image`** — raw flat binary, no container, plus a QEMU boot gate in the test suite that requires a computed sentinel value on the wire, not just "QEMU didn't crash".
- **Compiler-emitted entry stubs** (`--stack-top`) — a `--target=none` binary no longer needs a hand-written loader to set up a stack before jumping into `main`; images are self-sufficient on both arches.
- **`--image-header`** — prefixes the arm64 Linux `Image` header (64 bytes, magic `0x644d5241`) so an arm64 build can be handed directly to a Linux boot loader.
- **`--emit=uefi`** — PE32+ EFI applications that load and print under QEMU's OVMF (x86_64) and AAVMF (arm64). Booting verified under emulated firmware only; unsigned, so Secure Boot refuses it.
- **`--reset-vector`** — a 64 KiB x86_64 image that boots straight from the CPU reset vector under `qemu -bios`, reaching 16-bit real → 32-bit protected → long mode and running its payload, with no GNU `as`, `ld`, `objcopy`, or `--defsym` anywhere in the build.
- **Defect fixes that change behaviour.** `call_ptr` silently dropped arguments 7+ *and their side effects*; now refused on both x86 backends. An unresolved `extern fn` produced a running binary with a wrong answer, differently per backend; now a hard error in executable emit modes. `--image-header=`, `--reset-vector=`, `-c=`, `-h=` were silently ignored — `--reset-vector=1` produced a *multiboot* artifact, `-c=1` an executable instead of a `.o`; now refused. `--debug` silently emitted no array bounds checks wherever arm64 legacy codegen was selected; now refused on every such path — and that refusal also disables the overflow/null/divide-by-zero checks that DO work there, because the checks are all-or-nothing per backend. 18 wrong `write()` byte lengths, 7 of which over-read past a NUL.
- **Honesty correction.** The IR is not, and never has been, SSA — it is linear three-address code over unbounded vregs; named variables reuse one vreg across assignments, so no phi is ever needed and none is built. 17 sites said otherwise and are now corrected.

## Features

- **Self-hosting** — the compiler compiles itself to a fixed point. No Rust, no C, no LLVM in the build.
- **Optimising IR backend** — target-independent intermediate representation (not SSA — linear three-address code over unbounded vregs; named variables reuse one vreg across assignments, so no phi is needed) with liveness analysis, graph-coloring register allocation with Briggs/George copy coalescing, an AST-level function inliner, LICM, constant folding, DCE, and CSE. Emits x86_64 and AArch64 machine code directly — no assembler, no linker in the loop. `--legacy` falls back to the original direct codegen.
- **Cross-platform** — Linux, Windows, macOS, Android on x86_64 and ARM64 from a single source tree.
- **32-bit & embedded backends** — ARM32 (ARMv7-A A32 EABI5 + VFPv3-D16 `f32`/`f64`, self-hosting), x86 (IA-32 / i686 + SSE2 `f32`, Linux ELF32 + `.so` + Win32 PE32), 32-bit RISC-V (RV32IMAF + ILP32 C ABI), and Xtensa LX6 from the same IR, plus an ESP32 direct-boot image writer. Full `u64`/`i64` via `ir_legalize_i64`; see [32-bit & embedded targets](#32-bit--embedded-targets--arm32-x86-riscv32-and-xtensaesp32).
- **Linux kernel modules** — `--emit=lkm` produces a loadable `.ko` relocatable object. See [docs/LKM.md](docs/LKM.md).
- **Shared libraries & Android APKs (`--emit=so`, `--emit=apk`)** — emits dynamic ELF `.so` libraries (`R_X86_64_GLOB_DAT` / `R_AARCH64_GLOB_DAT` / `R_ARM_GLOB_DAT` / `R_386_GLOB_DAT` + indirect stubs) and complete, installable Android APKs (single-ABI, `--apk-fat` dual-ABI, `--apk-fat-arm32` tri-ABI, or `--apk-fat-all` quad-ABI: `arm64-v8a` + `armeabi-v7a` + `x86_64` + `x86`) with binary AXML, `resources.arsc`, 16 KiB-aligned ZIP, pure-KernRift v1 PKCS#7 + v2 ECDSA P-256 signing, signed `--apk-asset=` bundling, and `--apk-media-service` (pure-KernRift 1,760-byte Dalvik DEX v035 emitter for `FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK`, `MediaSession.Callback`, and `AUDIO_BECOMING_NOISY`). Zero Java, Gradle, Android SDK/NDK, or OpenSSL.
- **macOS Apple Silicon self-signing & dynamic binding** — `--arch=arm64 --target=macos` emits Apple Silicon ad-hoc `LC_CODE_SIGNATURE` (`CS_SuperBlob` + v`0x20400` 4 KiB SHA-256 `CodeDirectory`) and `LC_DYLD_CHAINED_FIXUPS` for `extern fn` imports from `libSystem.B.dylib` (`dlopen`, `dlsym`, POSIX), verified with `codesign --verify --strict` on `macos-15`.
- **Floating-point** — `f32` and `f64` types with full arithmetic, comparisons, conversions, and a math library (`sin`, `cos`, `exp`, `log`, `pow`, `sqrt`, `fmt_f64`). `f16` for storage. Hardware `sqrt`, software trig/exp/log.
- **Multi-return** — `return (a, b)` and `(u64 x, u64 y) = call()` for 2-tuple destructuring.
- **Inline asm I/O** — `asm { "rdtsc" } out(rax -> lo, rdx -> hi)` with in/out/clobbers clauses.
- **Fat binaries** — default output is a `.krbo` with 8 platform slices (BCJ+LZ-Rift compressed). The `kr` runner extracts and executes the right slice at startup.
- **Zero dependencies at runtime** — static executables, no libc, no dynamic linker on Linux and bare metal; a
  64-bit Windows executable imports kernel32, ws2_32 and bcrypt (with `--minimal-imports`, only those it calls) and
  a Win32 (`--arch=x86`) one only kernel32, bound by the system loader.
  A `.so`, an APK and a macOS executable that calls an `extern fn` are bound by the platform's own dynamic linker.
- **Windows imports** — on x86_64 and arm64, a call to a known kernel32 / ws2_32 / bcrypt function is bound by the Windows loader
  through the import table (no linker); `LoadLibraryA` / `GetProcAddress` load any other DLL at run time;
  `--minimal-imports` lists only the DLLs an image calls.
- **Kernel-first primitives** — `device` blocks for typed MMIO, `load/store/vload/vstore` builtins for clean pointer access, inline assembly with a large instruction table, signed comparisons, bitfield ops, atomic operations, `--freestanding` mode.
- **Clean pointer syntax** — `store32(addr, val)` and `load64(addr)` instead of the verbose `unsafe { *(addr as uint32) = val }` form.
- **Slice parameters** — `fn foo([u8] data)` with `data.len` for buffer-processing functions. It is sugar for a `(ptr, len)` pair, so the **caller passes two arguments**: `foo(buf, 4)`.
- **Fixed arrays** — `u8[256] buf` locally, `static u8[4096] page` at module level, and `Point[10] pts` with `pts[i].field` syntax for struct arrays.
- **Volatile blocks and the `vload*`/`vstore*` builtins** — a width-correct
  load/store with `mfence` after a load and before and after a store on x86_64;
  `LDARB/H/W/X` for a load and `STLRB/H/W/X` then `DSB SY` for a store on ARM64,
  so a volatile store has completed before anything after it. A volatile LOAD
  on ARM64 is ordered, not waited for. (The `--legacy` ARM64 backend brackets a
  plain access with `DSB SY` instead.)
- **ARM64 system registers** — MSR/MRS access in inline asm (20+ registers including SCTLR_EL1, VBAR_EL1, MPIDR_EL1).
- **Semantic analysis** — argument count checking, missing return detection, undeclared identifier detection.
- **`--emit=asm`** — disassembled listing with function labels.
- **Cross-compilation** — compile for any target from any host.

## Quickstart

```bash
# Install (gets krc compiler, kr runner, and stdlib)
curl -sSf https://raw.githubusercontent.com/Heniokhos-Systems/KernRift/main/install.sh | sh

# Compile to fat binary (default: 8 platform slices, BCJ+LZ-Rift-compressed)
krc hello.kr -o hello.krbo

# Run on any platform
kr hello.krbo

# Single architecture — native ELF executable
krc --arch=x86_64 hello.kr -o hello
krc --arch=arm64 hello.kr -o hello
krc --arch=arm32 hello.kr -o hello-arm32
krc --arch=x86 hello.kr -o hello-i386
krc --arch=x86 --emit=pe hello.kr -o hello-win32.exe

# Embedded: 32-bit RISC-V, hosted (Linux ELF32) and freestanding (flat blob)
krc --arch=riscv32 hello.kr -o hello-rv32
krc --arch=riscv32 --freestanding kernel.kr -o kernel.bin

# Embedded: Xtensa LX6 (freestanding only) and a bootable ESP32 flash image
krc --arch=xtensa --freestanding blink.kr -o blink.bin
krc --arch=xtensa --freestanding --target=esp32 hello.kr -o hello.bin

# Linux loadable kernel module (.ko)
krc --emit=lkm driver.kr -o driver.ko

# Dynamic shared library (.so) and standalone signed Android APK (zero SDK/Gradle/javac)
krc --arch=x86_64 --target=linux --emit=so lib.kr -o libfoo.so
krc --emit=apk --apk-fat --apk-pkg=org.example.app --apk-label="MyApp" \
    --apk-media-service --apk-asset=data.bin:assets/data.bin app.kr -o MyApp.apk
# The first APK makes your signing key, ~/.config/kernrift/apk-signing.key. Back it up: without it you cannot update your apps.

# macOS Apple Silicon (self-signed LC_CODE_SIGNATURE + DYLD_CHAINED_FIXUPS)
krc --arch=arm64 --target=macos app.kr -o app_macos_arm64

# Multi-file projects — imports resolved automatically
krc main.kr -o program    # main.kr can import "utils.kr", etc.

# Safety analysis
krc check module.kr

# Living compiler
krc lc program.kr
```

### Self-compilation (about 530 000 tokens, 340 000 AST nodes, 4.6 MiB of source)

The compiler emits binaries for all 8 targets. CI verifies the **bootstrap fixed point (krc3 == krc4) and the full suite natively on Linux x86_64 and Linux ARM64** (**5885 tests**; on this tree every row passes but the 1 known red row listed in `tests/pe_unwind_known_reds.lst` (#160)). Windows and macOS are exercised on real `windows-latest`, `windows-11-arm`, `macos-26` and `macos-26-intel` runners. The **Android** jobs are the weak link: they run PIE ELFs under the **glibc** loader on Linux, never bionic and never a device. See the per-target table for what each one actually ran. The sizes below are measured from this commit and pinned by a test row (rounded so ordinary commits do not move them); the timings are host-dependent, from an AMD Ryzen 9 7900X (best of 5, re-measured for the kr-fatpar perf changes), and not pinned — see [`benchmarks/BENCHMARKS.md`](benchmarks/BENCHMARKS.md) for the gcc / rustc comparisons — note that file is a **v2.8.33 run from 2026-07-28** and has not been re-run for v2.12.0 either.

| Target | Legacy codegen | IR codegen (default) | IR vs legacy |
|--------|---------------:|---------------------:|-------------:|
| linux   x86_64 ELF    |  ~330 ms / 3.1 MiB | ~520 ms / 2.0 MiB | **−37 %** size |
| linux   arm64  ELF    |  ~310 ms / 2.7 MiB | ~520 ms / 1.7 MiB | **−39 %** size |
| **Fat binary (all 8)**| — | **~3.39 s / 7.4 MiB** | (IR all 8 slices) |

The IR path now produces smaller binaries than legacy on both architectures. Two things landed since v2.8.8 to flip the size story: a partial used-callee-save prologue + cross-register spill-reload peephole (v2.8.21 RA work), and v2.8.24's Briggs/George copy coalescer. The function inliner (v2.8.24) also folds pure single-expression callees so DCE can drop the originals.

`--legacy` is now an explicit opt-out, not a fallback. `--ir` forces IR (the default). `--no-coalesce` turns off the copy coalescer.

## Install

**Linux / macOS / Android (Termux)** — install script:
```bash
curl -sSf https://raw.githubusercontent.com/Heniokhos-Systems/KernRift/main/install.sh | sh
```

**Debian / Ubuntu** — `apt` (signed repository, amd64 + arm64):
```bash
curl -fsSL https://apt.kernrift.org/kernrift-archive-keyring.gpg \
  | sudo tee /usr/share/keyrings/kernrift-archive-keyring.gpg >/dev/null
echo "deb [signed-by=/usr/share/keyrings/kernrift-archive-keyring.gpg] https://apt.kernrift.org/ ./" \
  | sudo tee /etc/apt/sources.list.d/kernrift.list
sudo apt update && sudo apt install kernrift
```

From v2.12.0 the package also provides `krc` and `kr`, so `sudo apt install krc` installs the same package.

(If you previously used the install script above, its copies in
`~/.local/bin` will **shadow** the packaged ones — `apt install` succeeds and
`krc --version` still reports the older version. Run `which krc` and
`which kr` to check: both should print `/usr/bin/…`. If they point at
`~/.local/bin`, remove `~/.local/bin/krc`, `~/.local/bin/kr` (and
`~/.local/bin/kr-bin`, if there is one) and `~/.local/share/kernrift/` so the package's binaries and its
`/usr/share/kernrift/std` are the ones in use.)

**Arch Linux** — AUR (amd64 + arm64):
```bash
yay -S kernrift
```

**macOS / Linux** — Homebrew:
```bash
brew install heniokhos-systems/kernrift/kernrift
```

From v2.12.1 the packages (apt, AUR, Homebrew) install the `make install` layout: `kr` is a small
bash wrapper (`packaging/kr.sh`) that runs the runner, `kr-bin`, installed beside it. The Windows packages install
`kr.exe`.

**Windows** — `winget` (recommended):
```powershell
winget install Pantelis23.KernRift
```

**Windows** — `scoop`:
```powershell
scoop bucket add kernrift https://github.com/Heniokhos-Systems/KernRift
scoop install kernrift
```

**Windows** — install script (alternative):
```powershell
powershell -ExecutionPolicy Bypass -File install.ps1
```

**From source** (requires [bootstrap compiler](https://github.com/Heniokhos-Systems/KernRift-bootstrap)):
```bash
cargo install --git https://github.com/Heniokhos-Systems/KernRift-bootstrap kernriftc
make build && make install
```

This installs `krc`, `kr` (the wrapper) and `kr-bin` (the runner) to `~/.local/bin/` and the standard library to `~/.local/share/kernrift/`. On Windows, the installer puts `krc.exe` and `kr.exe` into `%LOCALAPPDATA%\KernRift\bin\`.

## Language

```kr
import "std/string.kr"
import "std/io.kr"

struct Point {
    u64 x
    u64 y
}

fn Point.sum(Point self) -> u64 {
    return self.x + self.y
}

fn fib(u64 n) -> u64 {
    if n <= 1 { return n }
    return fib(n - 1) + fib(n - 2)
}

fn main() {
    Point p
    p.x = fib(10)
    p.y = 42

    // int_to_str returns a pointer — use print_str, not println
    u64 s = int_to_str(p.sum())
    print_str("sum = ")
    println_str(s)

    exit(0)
}
```

```kr
import "std/math_float.kr"

fn main() {
    f64 x = int_to_f64(2)
    println_str(fmt_f64(sqrt(x), 6))  // "1.414213"

    (u64 q, u64 r) = divmod(17, 5)
    println(q)  // 3
    exit(0)
}

fn divmod(u64 a, u64 b) -> u64 {
    return (a / b, a % b)
}
```

Types: `u8/u16/u32/u64`, `i8/i16/i32/i64`, `f16/f32/f64` (long forms `uint8`..`int64` also work), structs, enums, fixed-size arrays, device blocks. Control: `if/else`, `while`, `for..in`, `break/continue`, `match`, recursion. Functions with method syntax (`fn Struct.method`), slice parameters (`fn foo([u8] data) { u64 n = data.len; ... }`, called as `foo(buf, n)` — two arguments), imports with recursive resolution.

**New to KernRift?** Start with [Getting Started](docs/getting-started.md) (install → first program → running tests), then the [one-page cheatsheet](docs/CHEATSHEET.md). Deeper references: [docs/LANGUAGE.md](docs/LANGUAGE.md), [docs/GRAMMAR.md](docs/GRAMMAR.md), the [standard library](docs/STDLIB.md), and the tutorials ([B-tree](docs/tutorial-btree.md), [UART driver](docs/tutorial-uart-driver.md)). The full documentation index is [docs/README.md](docs/README.md).

## Kernel Features

KernRift is designed for kernel and driver development. The two most
important primitives:

```kr
// Typed MMIO register blocks — compile to the same volatile load/store the
// vload*/vstore* builtins emit (see the barrier table below this block)
device UART0 at 0x3F201000 {
    Data at 0x00 : u32
    Flag at 0x18 : u32
    Ctrl at 0x30 : u32
}

fn putc(u8 c) {
    while (UART0.Flag & 0x20) != 0 { }
    UART0.Data = c
}

// Clean pointer builtins (no unsafe blocks required)
// x86_64: a width-correct mov; mfence after a load, before and after a store.
// arm64 (default IR backend): LDAR; STLR then DSB SY for a store.
// arm64 --legacy: a plain LDR/STR with DSB SY. See the note after this block.
u32 status = vload32(0xFEE000B0)        // volatile load
vstore32(0xFEE000B0, 0x1)                // volatile store
store8(buf + offset, byte_value)         // plain store
u64 value = load64(addr)                 // plain load

// Inline assembly — raw instructions when you need them
@naked fn isr_entry() {
    asm { "cli"; "0x48 0x89 0xE5" }
    asm("iretq")
}

// Signed comparisons (default < > <= >= are unsigned)
if signed_lt(offset, 0) { panic() }

// Bitfield manipulation for hardware registers
u64 flags = bit_range(cr0, 0, 16)
cr0 = bit_insert(cr0, 0, 16, new_flags)

// Freestanding mode — no main trampoline, no auto-exit
// krc --freestanding kernel.kr -o kernel.elf
```

**On the `vload*` / `vstore*` barrier, precisely.** Compiling the two lines
above and counting instructions in `krc --emit=asm` output:

| Backend | `vload32` + `vstore32` emit |
|---|---|
| x86_64, IR (default) | 3 × `mfence` (one after the load, one before and one after the store) |
| x86_64, `--legacy` | 3 × `mfence` |
| **arm64, IR (default — this is what ships)** | **1 × `DSB SY`**, after the store: `LDAR W20,[X19]`, `STLR W21,[X19]`, `DSB SY` |
| arm64, `--legacy` | 3 × `DSB SY`, after the plain `LDR` and around the plain `STR` |
| arm32 | `DMB SY` after a load, before and after a store |
| x86 (32-bit) | `mfence` after a load, before and after a store |
| riscv32 | no fence: a plain `lw` / `sw` (the backend relies on the single in-order hart) |
| xtensa | 2 × `memw`, one before the `l32i` and one before the `s32i`, none after either |

So on ARM64 a volatile store has *completed* before anything after it; a
volatile load is acquire-ordered but not waited for — add an explicit
`dsb()` if you need a device read to have completed before something that is
not itself a memory access. (Caveat for anyone re-checking this against a listing
from an older compiler: the `--emit=asm` disassembler used to print
`LDAR`/`STLR` with a blank mnemonic, so grepping such a listing for `stlr`
finds nothing; decode the `88dffe..` / `889ffe..` words instead. The current
listing prints `ldar` / `stlr` at every width.)

Annotations: `@export`, `@noreturn`, `@naked` (no prologue/epilogue), `@packed` (structs are already packed), `@section(".text.init")`. Stack frames >4KB emit a compile-time warning.

## Built-in Functions

Compiler intrinsics — no imports needed.

| Category | Functions |
|----------|-----------|
| Core | `alloc(size)`, `dealloc(ptr)`, `exit(code)` |
| Output | `print(literal_or_int)`, `println(literal_or_int)`, `print_str(s)`, `println_str(s)` — use `*_str` for string pointers in variables |
| I/O | `write(fd, buf, len)`, `file_open(path, flags)`, `file_read(fd, buf, len)`, `file_write(fd, buf, len)`, `file_close(fd)`, `file_size(fd)` |
| Memory | `memcpy(dst, src, len)`, `memset(dst, val, len)`, `str_len(s)`, `str_eq(a, b)` |
| Pointer load | `load8(addr)`, `load16(addr)`, `load32(addr)`, `load64(addr)` — zero-extended to `u64` |
| Pointer store | `store8(addr, v)`, `store16(addr, v)`, `store32(addr, v)`, `store64(addr, v)` |
| Volatile (MMIO) | `vload8/16/32/64(addr)`, `vstore8/16/32/64(addr, v)` — x86_64: `mfence` after a load, before and after a store. arm64: `LDAR` for a load, `STLR` then `DSB SY` for a store; `--legacy` brackets a plain access with `DSB SY`. riscv32: no fence. xtensa: `memw` before each access |
| Atomic | `atomic_load(ptr)`, `atomic_store(ptr, v)`, `atomic_cas(ptr, exp, des)`, `atomic_add/sub/and/or/xor(ptr, v)` |
| Bitfield | `bit_get(v, n)`, `bit_set(v, n)`, `bit_clear(v, n)`, `bit_range(v, start, width)`, `bit_insert(v, start, width, bits)` |
| Signed cmp | `signed_lt(a, b)`, `signed_gt(a, b)`, `signed_le(a, b)`, `signed_ge(a, b)` |
| Float | `int_to_f64(v)`, `f64_to_int(v)`, `int_to_f32(v)`, `f32_to_int(v)`, `f32_to_f64(v)`, `f64_to_f32(v)`, `sqrt(v)`, `sqrt_f32(v)`, `fma_f64(a,b,c)` |
| Syscall | `syscall_raw(nr, a1, a2, a3, a4, a5, a6)` |
| Platform | `get_target_os()`, `get_arch_id()`, `exec_process(path)`, `set_executable(path)`, `get_module_path(buf, size)`, `fmt_uint(buf, val)` |
| Function ptrs | `fn_addr(name)`, `call_ptr(addr, ...)` |

## Standard Library

62 modules, 939 functions, 15 645 lines in `std/`. The table below covers the
19 general-purpose ones; the other 43 are the bare-metal drivers added for the
boot work (`vga_text`, `serial`, `uart_16550`, `uart_pl011`, `ps2`, `mouse`,
`pci`, `pci_core`, `pci_ecam`, `pci_port`, `idt`, `x86`, `ramfb`, `fw_cfg`,
`fw_cfg_mmio`, `console`, `cstr`, `heap_bump`, `gzip`), the thirteen AMD GPU
bring-up modules (`gc_init`, `gmc`, `gmc_constants`, `gpu_activate`,
`gpu_cp_load`, `gpu_imu_load`, `gpu_mes_load`, `gpu_mes_queue`, `gpu_navi32`,
`gpu_pm4`, `gpu_portable`, `gpu_queue`, `gpu_rlc_load`), the portable system
layer (`sys`, `args`, `win32`, `win32_threads`), `apexrift`, `android` (the NDK / EGL / AAudio
bindings `--emit=apk` programs use) and the freestanding threads library
(`thread`, `sync`, `ctx`, `fiber`, `relax`), and are
**not yet written up** in
[docs/STDLIB.md](docs/STDLIB.md) — read the source for those.

| Module | Functions |
|--------|-----------|
| `std/string.kr` | `str_cat`, `str_copy`, `str_starts`, `str_ends`, `str_find_byte`, `str_contains`, `str_sub`, `str_at`, `str_to_int`, `int_to_str`, `str_repeat`, `str_trim`, `str_index_of`, `str_compare`, `str_lower`, `str_upper`, `str_replace`, `str_split`, `str_join`, `str_to_float`, `str_from_float`, `str_from_bool`, `str_from_codepoint`, `utf8_decode_at`, `utf8_encode`, `utf8_lower_codepoint`, `utf8_upper_codepoint`, `utf8_is_combining`, `str_lower_utf8`, `str_upper_utf8`, `str_codepoint_count`, `str_grapheme_count`, `sb_new`, `sb_append_{str,int,hex,float,bool,byte,codepoint}`, `sb_finish`, `sb_free` |
| `std/io.kr` | `read_file`, `write_file`, `append_file`, `read_line`, `print_int`, `print_line`, `print_kv`, `print_indent`, `scan_int`, `scan_str` |
| `std/math.kr` | `min`, `max`, `abs`, `clamp`, `pow`, `sqrt_int`, `gcd`, `is_prime` |
| `std/fmt.kr` | `fmt_dec`, `fmt_hex`, `fmt_bin`, `pad_left`, `pad_right` (the two `pad_*` also need `std/string.kr` imported) |
| `std/mem.kr` | `realloc`, `memcmp`, `memzero`, `arena_init`, `arena_alloc`, `arena_reset` |
| `std/alloc.kr` | Bump arenas (`arena_new`, `arena_alloc`, `arena_reset`, `arena_free`) and fixed-block pools (`pool_new`, `pool_alloc`, `pool_free`) |
| `std/vec.kr` | `vec_new`, `vec_push`, `vec_get`, `vec_set`, `vec_pop`, `vec_remove`, `vec_contains`, `vec_len`, `vec_cap`, `vec_last`, `vec_clear`, `vec_free` |
| `std/map.kr` | `map_new`, `map_set`, `map_get`, `map_has`, `map_len`, `map_keys`, `map_vals`, `map_free` |
| `std/color.kr` | Color utilities: `rgb`, `rgba`, `alpha_blend` |
| `std/fixedpoint.kr` | 16.16 fixed-point math |
| `std/memfast.kr` | Fast block memory ops |
| `std/fb.kr` | Framebuffer primitives |
| `std/font.kr` | 8x16 bitmap font renderer. Does not compile for `arm32`, `x86` and `riscv32`. |
| `std/widget.kr` | UI widgets: panel, label, button, progress bar, text field. Does not compile for `arm32`, `x86` and `riscv32`. |
| `std/time.kr` | `time_now`, `time_sleep_ns`, `time_sleep_ms`, `time_elapsed` |
| `std/log.kr` | `log_set_level`, `log_debug`, `log_info`, `log_warn`, `log_error`, `log_info_kv`, `log_error_int` |
| `std/math_float.kr` | `sqrt`, `sin`, `cos`, `tan`, `exp`, `log`, `pow`, `floor`, `ceil`, `abs_f`, `fmt_f64`, `fmt_f32`, `f64_pi`, `f64_e` |
| `std/net.kr` | `net_socket`, `net_bind`, `net_listen`, `net_accept`, `net_connect`, `net_send`, `net_recv`, `net_close`, `net_setsockopt`, `net_htons`, `net_htonl`, `net_addr_ipv4` (Linux, Android, Windows; delegates to `sys.kr`) |
| `std/sha256.kr` | `sha256_init`, `sha256_update`, `sha256_final`, `sha256_hash` — FIPS 180-4, streaming. |

**Which modules compile for which architecture.** "Compiles", not "works": no function is run by this check.

| Architecture | Modules that compile | x86_64-only | Do not compile |
|---|---|---|---|
| `x86_64` | 62 of 62 | 0 | — |
| `arm64` | 49 of 62 | 13 | — |
| `arm32` | 46 of 62 | 13 | `font`, `gc_init`, `widget` |
| `x86` | 47 of 62 | 13 | `font`, `widget` |
| `riscv32` | 41 of 62 | 13 | `ctx`, `fiber`, `font`, `gc_init`, `relax`, `sync`, `thread`, `widget` |

x86_64-only: `apexrift`, `console`, `fw_cfg`, `idt`, `mouse`, `pci`, `pci_port`, `ps2`, `ramfb`, `serial`, `uart_16550`, `vga_text`, `x86`.

Measured by `scripts/std-arch-table.py`: each module compiled to an object file (`-c`) with every function kept,
together with the modules whose functions it calls. The x86_64-only ones use x86_64 registers in inline assembly.
The threads library (`ctx`, `fiber`, `relax`, `sync`, `thread`) is IR-only, and `-c` is legacy codegen, so each of
those is compiled as a program whose `main` takes `fn_addr` of every function it defines.

Import with `import "std/string.kr"` etc. The compiler searches `~/.local/share/kernrift/` automatically.

## Editor Support

A VS Code extension (v2.9.0; it is released separately from the compiler and was last published with v2.9.0) is available on the VS Code Marketplace:

- Syntax highlighting (TextMate grammar)
- LSP server with diagnostics (`krc check`), completions, hover docs, and go-to-definition

## Examples

See the [`examples/`](examples/) directory for runnable programs covering every feature — pointers, slices, struct arrays, device blocks, recursion, stdin input, and more.

## Architecture

About 109 000 lines of KernRift across the 37 source files the compiler is built from, plus 62 stdlib modules (about 16 000 lines). Self-compiles to a 2.0 MiB x86_64 native binary in ~0.52 s (IR, default), a 1.7 MiB ARM64 binary, or an 8-slice fat binary (BCJ + LZ-Rift compression) in ~3.39 s on an AMD Ryzen 9 7900X. **5885 tests** run on this tree; every row passes but the 1 known red row listed in `tests/pe_unwind_known_reds.lst` (#160). Bootstrap fixed point is verified **natively on Linux x86_64, Linux ARM64, and a physical Android ARM64 handset**; Windows and macOS run their own chains on real runners. Android x86_64 is the one target executed only under a glibc loader on Linux. See [`benchmarks/BENCHMARKS.md`](benchmarks/BENCHMARKS.md) for micro-benchmarks vs gcc / rustc and peak-memory numbers (a v2.8.33 run, not re-measured for v2.12.0 either).

| File | Purpose |
|------|---------|
| `lexer.kr` | Tokenizer (95 `TokenKind` members) |
| `parser.kr` | Recursive descent + Pratt precedence |
| `ir.kr` | IR (not SSA) + x86_64 emitter (Linux / macOS / Windows / Android), liveness, graph-colour RA, Briggs/George coalescer, LICM, CF/DCE/CSE |
| `ir_aarch64.kr` | AArch64 emitter fed from the same IR |
| `ir_arm32.kr` / `codegen_arm32.kr` | ARMv7-A A32 EABI5 emitter (VFPv3 `f32`, `ldrex`/`strex` atomics, ELF32 + `.o`) |
| `ir_x86.kr` / `codegen_x86.kr` | 32-bit IA-32 / i686 + SSE2 emitter (PIC `.so`, ELF32 + `.o`, Win32 PE32) |
| `ir_riscv.kr` / `codegen_riscv.kr` | RV32IMC emitter + C-compression peephole and RV32IMC disassembler |
| `ir_xtensa.kr` / `codegen_xtensa.kr` | Xtensa LX6 emitter (literal pools, CALL0 frames) + ESP32 layout guards |
| `format_espimage.kr` | ESP32 esp-image container writer (byte-identical to `esptool`) |
| `inliner.kr` | AST-level pass that folds pure single-expression callees into call sites |
| `codegen.kr` | Legacy direct x86_64 codegen (`--legacy` fallback) |
| `codegen_aarch64.kr` | Legacy direct AArch64 codegen |
| `analysis.kr` | Safety passes (incl. undeclared identifier detection) |
| `living.kr` | Pattern detection + fitness |
| `formatter.kr` | `krc fmt` source formatter |
| `bcj.kr` | BCJ filters (x86_64 + AArch64) for compression |
| `format_*.kr` | ELF, Mach-O, PE, AR, KRBO, KrboFat, esp-image, ARX |
| `runner.kr` | `kr` — fat-binary slice extractor / launcher |
| `std/*.kr` | Standard library (62 modules, 939 functions, 15 645 lines) |

## Bootstrap

```
released krc binary → krc (stage 1, from source)
krc → krc2 → krc3 → krc4
krc3 == krc4 ✓ (bit-identical fixed point)
```

A released `krc` binary compiles the current source into the next `krc`. No Rust, no C, no LLVM involved. CI verifies the fixed point on every push across all 8 platform targets.

## Platforms

The "How it is checked" column is the point of this table — the ✅ columns say
a thing works, that column says who watched it work.

| Platform | Compile | Run | Self-host | File I/O | How it is checked |
|----------|---------|-----|-----------|----------|-------------------|
| Linux x86_64 | ✅ | ✅ | ✅ | ✅ | CI, native runner; bootstrap fixed point + full 5885-test suite |
| Linux ARM64 | ✅ | ✅ | ✅ | ✅ | CI, native ARM64 runner; bootstrap fixed point |
| Windows x86_64 | ✅ | ✅ | ✅ | ✅ | CI, `windows-latest`; self-compile chain |
| Windows ARM64 | ✅ | ✅ | ✅ | ✅ | CI, `windows-11-arm`; self-compile chain to fixed point |
| macOS x86_64 | ✅ | ✅ | ✅ | ✅ | CI, `macos-26-intel` (native); self-compile. The fat-binary job's x86_64 slice runs on `macos-26` **under Rosetta** |
| macOS ARM64 | ✅ | ✅ | ⚠️ | ✅ | CI, `macos-26`: runs cross-compiled binaries, **no self-compile step** |
| Android ARM64 | ✅ | ✅ | ✅ | ✅ | **Self-compiles to a fixed point on a physical Redmi Note 8 Pro under bionic** (verified 2026-08-14). CI is weaker: it runs the artifact under `qemu-aarch64-static` with the glibc loader standing in for `linker64` |
| Android x86_64 | ✅ | ⚠️ | ⚠️ | ✅ | CI runs the artifact via `/lib64/ld-linux-x86-64.so.2` on the Linux box — **no bionic, no device** |

⚠️ = the capability is claimed but nothing on that actual platform has been
observed doing it. Everything Android is emulated or loader-substituted.

## 32-bit & embedded targets: arm32 / x86 / riscv32 / xtensa / ESP32

The same IR that feeds the eight 64-bit hosted platforms also drives five 32-bit
backends. Every cell in the support matrix below was established by compiling
and running (or linking against `clang` + `ld.lld` and running) a program that
exercises the feature.

| | x86_64 / arm64 | arm32 (ARMv7-A) | x86 (IA-32 / i686) | riscv32 (RV32IMAFD) | xtensa (freestanding) |
|---|---|---|---|---|---|
| Arithmetic, control flow, calls | Yes | Yes | Yes | Yes | Yes |
| 64-bit integers (`u64` / `i64`) | Native | Yes (`ir_legalize_i64` + `umull`) | Yes (`ir_legalize_i64` + `mul`) | Yes (`ir_legalize_i64` + `mulhu`) | Yes (`ir_legalize_i64` + `muluh`, ESP32 HW verified) |
| String literals, `str_len`/`str_eq` | Yes | Yes | Yes | Yes | Yes |
| Static globals, MMIO `device` blocks | Yes | Yes | Yes | Yes | Yes |
| Structs / struct arrays (hosted & `--freestanding` ≤ 4 KiB) | Yes | Yes | Yes | Yes | Yes |
| `alloc()` / `dealloc()` (hosted) | Yes | Yes (`mmap2`) | Yes (`mmap2` / `VirtualAlloc`) | Yes (`mmap2`) | **No** |
| Hardware atomics | Yes | Yes (`ldrex`/`strex`) | Yes (`lock xadd`/`cmpxchg`) | Yes (RV32A `amo*`/`lr.w`/`sc.w`) | Yes (`s32c1i`, ESP32 dual-core SMP verified) |
| `f32` (hardware FPU, incl. `sqrt_f32`) | Yes | Yes (VFPv3) | Yes (SSE2) | Yes (RV32F) | Yes (LX6 FPU, ESP32 HW verified) |
| `f64` | Yes | **Yes** (hardware VFPv3-D16) | **Yes** (hardware SSE2) | **Yes** (hardware RV32D) | **No** |
| `f16` | Yes | **No** | **No** | **No** | **No** |
| `ET_DYN` `.so` + Android APK | Yes | Yes (`armeabi-v7a`, Watch 7 Bionic `dlopen` + APK verified) | Yes (`x86`, native `dlopen` verified) | **No** | **No** |
| Win32 `PE32` (`--emit=pe`) | Yes (PE32+) | **No** | **Yes** (`0x010B`, 12-import IAT, live Wine verified + 3-stage Win32 self-host fixed point) | **No** | **No** |
| `.o` relocatable (`-c`) + C struct-by-value ABI | Yes | Yes (`R_ARM_CALL`, AAPCS32 verified vs `clang`) | Yes (`R_386_PC32`, i386 SysV verified vs `clang`) | Yes (ILP32 **#307 closed**, verified vs `clang`) | **No** |
| Bare-metal flat binary (`--emit=image` / raw) | Yes (Multiboot1 / arm64 Image / UEFI / reset-vector) | **Yes** (`--emit=image` PIC + zImage `--image-header` + VFPv3 stub, `qemu-system-arm` verified) | **Yes** (`--emit=image` PIC + Multiboot1 + SSE2 stub, `qemu-system-i386` verified) | **Yes** (`--freestanding` raw flat binary, `qemu-system-riscv32` verified) | **Yes** (`--freestanding` lx60 ELF / `--target=esp32` esp-image) |
| Self-hosting fixed point (`krc3 == krc4`) | Yes (CI + HW) | **Yes** (Pi `3.10 s`, Watch 7 `3.65 s`, Moto G22, Lenovo A6020a41) | **Yes** (Linux `1.96 s` + Win32 Wine `6.07 s` + CI `test-32bit`) | Not yet tested | **No** (320 KiB SRAM) |
| `std/` modules that compile ([table](#standard-library)) | 62 / 49 of 62 | 46 of 62 | 47 of 62 | 41 of 62 | Not measured (`std/uart_pl011.kr` compiles) |

The remaining limitations are hard compile errors, not silent miscompiles:

- **Floating-point precision:** All four 32-bit targets support hardware `f32`
  arithmetic, comparisons, `int_to_f32`/`f32_to_int`, and `sqrt_f32`. **`arm32`**
  (VFPv3-D16), **`x86`** (SSE2), and **`riscv32`** (RV32D) also support hardware
  `f64` (arithmetic, `sqrt_f64`, NaN-safe comparisons, `i32`/`u32`/`f32`
  conversions, and 64-bit `(lo, hi)` call/return ABI). `f64` on `xtensa` and
  `f16` on all four 32-bit targets are refused at compile time.
- **64-bit integers (`u64` / `i64`):** Legalized target-independently via
  `ir_legalize_i64()` into `(lo, hi)` 32-bit register pairs (plus 1-instruction
  `IR_MULHU`) on all four 32-bit backends, with zero impact on 64-bit codegen.
  Because `u64` is no longer refused, 41 to 47 of the 62 `std/` modules compile for
  `arm32`, `x86` and `riscv32` ([table](#standard-library)).
- **No `alloc()` when freestanding (structs ≤ 4 KiB work on the stack).** Local
  structs, struct literals, and struct arrays up to 4096 bytes lower to
  stack-allocated `IR_STACK_ADDR` when `--freestanding` is active, so they work
  on all four freestanding 32-bit targets (`arm32`, `x86`, `riscv32`, `xtensa`).
  Explicit `alloc()` still requires a hosted OS (`mmap2` / `VirtualAlloc`) and
  is refused under `--freestanding`.
- **Xtensa is freestanding-only.** `--arch=xtensa` without `--freestanding`
  reports `xtensa ELF image emission not yet implemented`.

### The freestanding programming model

Freestanding targets have no operating system underneath them, so there is no
`exit()` to call — it lowers to a syscall that these backends deliberately
refuse to emit. A freestanding program is instead shaped as a function that
**returns** its result, or one that never returns at all:

```kr
// Returns a value — the harness/debugger reads it out of the return register.
fn main() -> uint32 {
    return 42
}
```

```kr
// Or: never return. On real silicon there is nothing to return *to*.
fn main() {
    loop { }
}
```

Hosted RISC-V uses the same `fn main() -> uint32` shape, but there the return
value becomes the process exit status:

```sh
krc --arch=riscv32 examples/riscv-hosted/exit_code.kr -o exit_code
qemu-riscv32-static ./exit_code ; echo $?    # 42
```

### ESP32

`--target=esp32` is a **machine** target, not just an architecture. It emits an
esp-image container that the ESP32 mask ROM loads directly from flash offset
`0x1000` — there is no second-stage bootloader and no flash XIP. It requires
`--arch=xtensa --freestanding`; any other combination is a hard error.

```sh
krc --arch=xtensa --freestanding --target=esp32 examples/esp32/hello.kr -o hello.bin
esptool --port /dev/ttyUSB0 write-flash 0x1000 hello.bin
```

This is the **M1 (RAM-only)** milestone. The whole program must fit in RAM:

| Region | Window | Size | Holds |
|---|---|---|---|
| IRAM | `0x40080400`–`0x400A0000` | 127 KiB | code + literal pools |
| DRAM | `0x3FFB0000`–`0x3FFE0000` | 192 KiB | data, `.bss`, stack |

4 KiB of the DRAM window is reserved as stack headroom; the compiler fails the
build rather than emit an image whose statics leave less than that.

**IRAM is 32-bit-access-only.** Any byte-addressable datum — a string literal,
a `u8` static — must live in DRAM, and the compiler enforces this at compile
time rather than letting the chip raise `LoadStoreError` at first touch:

```
error: xtensa/esp32: byte-addressable data (string/static) would land in IRAM,
which is 32-bit-access-only — refusing to emit an image that dies with
LoadStoreError on first byte access
```

Hardware-validated on an ESP32-D0WD-V3: `examples/esp32/hello.kr` boots from
flash and prints over UART0 at 115200. See [`examples/esp32/`](examples/esp32/)
for the annotated source, including why the UART FIFO is written through its
AHB mirror (errata CPU-3.3).

## License

Apache-2.0 — see [LICENSE](LICENSE).
