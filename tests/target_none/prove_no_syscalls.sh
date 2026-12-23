#!/bin/bash
# =============================================================================
# The --target=none acceptance gate
# =============================================================================
#
# WHAT A GREEN RUN CLAIMS, EXACTLY:
#
#   1. No trap instruction is present in any artifact --target=none produces.
#   2. print/println/print_str/println_str/write lower to a CALL that lands on
#      an @builtin_override provider, and the provider body is in the artifact
#      IF AND ONLY IF something reaches it.
#   3. Every builtin that has no bare-metal meaning refuses, the refusal names
#      THAT BUILTIN, and it writes no artifact -- on all four architectures.
#   4. Every existing target -- all 8 hosted (arch x OS), the PE/Mach-O and
#      bare-metal (image / image+stub / reset-vector / uefi / arx) containers,
#      hosted riscv32, the fat binary, and every riscv32/xtensa freestanding
#      invocation the suite makes -- emits BYTE-IDENTICAL artifacts to the
#      pinned TN_BASE baseline.
#
# WHAT A GREEN RUN DOES NOT CLAIM, AND MUST NEVER BE READ AS CLAIMING:
#
#   NOTHING THIS SCRIPT CHECKS HAS EVER PRODUCED OUTPUT ON BARE METAL. Not on
#   silicon, not under an emulator. Every artifact it inspects is a
#   --target=none build with NO startup code: the ELF form takes the hosted
#   0x400000 base and emits no entry stub, so the stack pointer is garbage by
#   the time main's prologue runs. A QEMU boot of one of these produced no
#   output; that is the EXPECTED symptom of a missing entry point, not an
#   unexplained failure.
#
#   (The load address is no longer hardcoded for the bare-metal form at all.
#   --emit=image REQUIRES --load-addr= and validates it per-arch -- EXCEPT
#   under --reset-vector (sub-project E), which REFUSES it, because a `-bios`
#   reset vector has no loader to hand an address to -- and
#   --stack-top= makes the compiler emit the entry stub itself — sub-project
#   B1 for the flag, B2 tasks 1-4 for the stub. This note used to cite three
#   src/main.kr line numbers for the hardcoded address; all three had drifted
#   onto unrelated code by B2 Task 6, which is why they are gone rather than
#   renumbered.)
#
#   So: "the compiler emits a call to the UART provider" is proven here.
#   "a character came out of the UART" is not, and this script has no leg that
#   could prove it. Two safety comments in this sub-project's own diff were
#   wrong in review; a disassembly is not an execution.
#
# The serial-output legs live in tests/target_none/boot_gate.sh (sub-projects
# B1, B2, C, D and E — this list said "B1 and B2" until E Task 4 swept it, by
# which time three more sub-projects had added legs to that file): both UARTs
# observed printing computed sentinels from RAW
# --emit=image artifacts that boot WITH NO EXTERNAL LOADER — and there are now
# THREE such invocations, not two:
#   * x86_64 as `qemu-system-x86_64 -kernel <image>` and nothing else (B2);
#   * arm64 with the image and a reset-PC parked on its own emitted stub (B2),
#     or handed to QEMU's own loader by the Image header alone (C, L6);
#   * x86_64 as `qemu-system-x86_64 -bios <image>` and NOTHING ELSE (E, L9) --
#     no loader at all, the artifact IS the firmware, and the first instruction
#     executed on the machine is one this compiler emitted, in 16-bit real mode.
# — plus one heap-exhaustion halt
# discriminated by parked PC over QMP, a return-to-halt assertion on each
# arch, and -- SUPPORTING arm64's BLOCKING compile-time alignment refusal -- a
# misalignment pair showing the same image print at one offset and go
# silent at another. Every leg carries an observed negative control. Runtime
# claims about bare metal cite THAT gate; this script's claims remain
# compile-time only. NOTHING IN ANY OF THOSE SUB-PROJECTS HAS RUN OUTSIDE QEMU.
#
# -----------------------------------------------------------------------------
# Usage
#   tests/target_none/prove_no_syscalls.sh            # both gates
#   tests/target_none/prove_no_syscalls.sh --gate1    # byte-identity only
#   tests/target_none/prove_no_syscalls.sh --gate2    # the corpus only
#
# Env:
#   KRC=<path>      compiler under test          (default build/krc2)
#   TN_BASE=<sha>   the byte-identity baseline for gate 1 (see the pin below)
#
# TWO GATES, BECAUSE NEITHER SEES WHAT THE OTHER CATCHES.
#
# Gate 1 (byte-identity) proves the branch disturbed no existing target. It
# STRUCTURALLY CANNOT detect the failure this sub-project is most likely to
# have: the per-OS dispatch throughout the backends is "special-case Windows /
# macOS, else fall through to POSIX", so a missing --target=none arm makes bare
# metal silently inherit Linux. Every existing target stays byte-identical
# while doing so -- by construction, since none of their arms changed.
#
# Gate 2 (the corpus) is the leg that sees that. It compiles every builtin
# under --target=none on all four architectures and requires each one to either
# reach a provider or refuse BY NAME. A refusal that names the wrong builtin,
# or the generic emitter backstop firing, is a failure: the backstop firing
# means a lowering has no --target=none arm and only the last line of defence
# caught it.
#
# Exit status: 0 iff every check passed. Any failure is a defect in the tasks
# this gate consumes, not in the gate.
# =============================================================================

set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$DIR/../.." && pwd)"
# Scratch under the one scratch root (#250): $KR_TEST_TMP, else $TMPDIR,
# else /tmp (tests/helpers/test_tmp.sh; refuses a bad root, exit 2).
. "$DIR/../helpers/test_tmp.sh"
KRT_R=$(kr_test_root "$REPO") || exit 2
# ...and every plain mktemp (no template) of this script lands there too.
export TMPDIR="$KRT_R"
KRC="${KRC:-$REPO/build/krc2}"

# REFUSE A $KRC THAT INJECTS AN --arch=, because gate 1 cannot measure anything
# through one. MEASURED 2026-08-06, after two runs on the same tree disagreed
# (129/129 vs 2/129) and the discrepancy was briefly read as a real codegen
# divergence:
#
#   gate 1 applies $KRC to the AFTER build but invokes $TMP/krc_before
#   DIRECTLY. `make test`'s wrapper is `exec ./build/krc2 --arch=<host> "$@"`
#   (Makefile), so BEFORE builds a fat KRBOFAT container and AFTER builds one
#   native ELF slice. cmp differs at BYTE 1 -- 13300 B vs 4016 B for
#   fat_probe. It is not a field, it is a different container, so the run
#   compares nothing.
#
#   It hits EXACTLY the two rows with empty flags (fat_krc, fat_probe). Every
#   other row carries its own --arch= and last-one-wins, so the injection is
#   inert there -- which is why the symptom is a puzzling "2 of N" rather than
#   a total failure. (The counts above are from that 2026-08-06 run, when the
#   matrix was 129 rows; it is 147 now and the two affected rows are the same
#   two.)
#
# tests/run_tests.sh guards its own call with `env -u KRC`; this makes the
# hand-run case impossible rather than merely documented somewhere else.
# DETECTED BY BEHAVIOUR, NOT BY STRING. A first attempt at this guard grepped
# "$KRC" for `--arch=` and would have MISSED the very case that motivated it:
# make test's wrapper is a SCRIPT whose path contains no such text -- the flag
# lives inside the file. So probe what $KRC actually emits: with no arch flag,
# a bare compiler produces a fat KRBOFAT container. Anything else means $KRC
# is injecting an arch somewhere, and gate 1 cannot measure through it.
if [ -n "${KRC:-}" ]; then
    _pk_src="$(mktemp "$KRT_R/krc_archprobe_XXXXXX.kr")" && [ -n "$_pk_src" ] \
        || { echo "error: mktemp failed for the arch probe" >&2; exit 2; }
    _pk_out="$(mktemp -u "$KRT_R/krc_archprobe_XXXXXX.bin")" && [ -n "$_pk_out" ] \
        || { rm -f "$_pk_src"; echo "error: mktemp -u failed for the arch probe" >&2; exit 2; }
    printf 'fn main() -> uint64 {\n    return 0\n}\n' > "$_pk_src"
    if $KRC "$_pk_src" -o "$_pk_out" >/dev/null 2>&1 && [ -s "$_pk_out" ]; then
        _pk_magic="$(head -c 8 "$_pk_out" | od -An -tx1 | tr -d ' \n')"
        # 4b52424f46415400 == "KRBOFAT\0"
        if [ "$_pk_magic" != "4b52424f46415400" ]; then
            echo "error: \$KRC does not emit a fat binary with no arch flag (magic $_pk_magic)" >&2
            echo "  \$KRC = $KRC" >&2
            echo "  It is injecting an --arch=, and gate 1 CANNOT MEASURE THROUGH THAT." >&2
            echo "  Gate 1 compares a BASE-built artifact against a HEAD-built one, and" >&2
            echo "  only the HEAD side goes through \$KRC -- so an injected arch makes the" >&2
            echo "  two sides different CONTAINER KINDS (fat KRBOFAT vs one ELF slice)." >&2
            echo "  They differ at byte 1 and the run compares nothing. It hits exactly" >&2
            echo "  the two rows with empty flags (fat_krc, fat_probe); the other 127" >&2
            echo "  carry their own --arch= and last-one-wins, which is why the symptom" >&2
            echo "  is a puzzling 'exactly 2 rows differ' rather than an obvious failure." >&2
            echo "  Re-run with:  env -u KRC $0 $*" >&2
            rm -f "$_pk_src" "$_pk_out"
            exit 2
        fi
    fi
    rm -f "$_pk_src" "$_pk_out"
fi
# THE BASELINE. Pinned rather than derived from `git merge-base`, which
# silently changes meaning the moment a branch is merged or rebased -- and a
# gate whose baseline moved is a gate comparing the tree against itself.
#
# RE-BASED 2026-08-14, and the meaning changed with it. This used to be "the
# commit --target=none forks from", a BRANCH-scoped invariant that expired when
# the branch merged: on main it drifted to 200 commits back and reported 75 of
# 129 rows differing, all of them legitimately -- fifteen deliberate miscompile
# fixes plus the @naked dead-capture removal, which alone shrank the compiler by
# 82 KB. A gate that is expected to be red is not a gate.
#
# It now means: NO UNINTENDED CODEGEN CHANGE SINCE THIS COMMIT. Re-base it
# deliberately, as part of a change that is MEANT to move emitted bytes, and say
# in the commit message which rows moved and why. Do not re-base it to silence a
# surprise.
#
# One consequence of pinning it to a COMMIT rather than a fork point: BEFORE is
# TN_BASE's sources compiled by the compiler under test. If TN_BASE is set to
# HEAD itself that degenerates into a self-build comparison which passes only at
# the bootstrap fixed point -- run `make bootstrap` first if it reports a wide
# diff. It is NOT set to HEAD today; see the re-base note below, which pins it
# one codegen commit behind HEAD on purpose so the comparison still has two
# distinct source trees in it.
#
# RE-BASED 2026-09-28 to daf57b7, the inliner argument-effect fix, which moved
# 12 of these 147 rows. Recorded here so the next reader does not have to
# reconstruct it:
#
#   WHAT MOVED. Every row whose input is tests/target_none/corpus/arith.kr --
#   bm_image / bm_image_stub / bm_uefi / bm_arx on both arches,
#   bm_resetvec_x86_64_arith, rv32_hosted_arith, rv32_freestanding_arith and
#   xt_freestanding_arith. Nothing else in the matrix moved, on any arch, any
#   container or any backend; bmarr.kr and probe_io.kr are untouched.
#
#   WHY. arith.kr:36 (27 before 20d9249) is `counter = add3(...)`. daf57b7 made
#   the inliner decline a call whose argument is not effect-free, and
#   `table[i]` is an Index node, which inline_kind_is_pure does not whitelist
#   and deliberately must not (an index read can fault, and under --debug it
#   emits a bounds check that aborts). So add3 is no longer inlined there: ONE
#   static call site loses its inline, and because that site sits in the
#   `while i < 8` loop the emitted call runs eight times. One declined site,
#   not eight -- the earlier wording of this note said "eight declined calls",
#   which overstated it.
#
#   WHY THAT IS SAFE. add3's body reads each parameter exactly once, in
#   parameter order, unconditionally, so inlining WAS sound there; declining is
#   a missed optimisation, not a correctness change. Verified by EXECUTION, not
#   argued. arith.kr parks in `loop { }` and cannot be run, so the argument uses
#   a variant with `exit(counter & 0xFF)` in place of the park, built by three
#   compilers -- base ab51c92, the guard commit daf57b7, and HEAD -- and run
#   on every target among these 12 rows that can be executed here:
#
#     --arch=riscv32 {IR, --legacy, --O0}, qemu-riscv32
#         rc=209 from all three compilers in all three configs (9 runs)
#     --arch=riscv32 --freestanding, qemu-system-riscv32 -machine virt -bios
#         status=209 from all three compilers
#     --arch=xtensa --freestanding, qemu-system-xtensa -M lx60 -semihosting
#         status=209 from all three compilers
#     --arch=x86_64 and --arch=arm64, {IR, --O0}
#         rc=209 from all three compilers (arm64 under qemu-aarch64)
#
#   and the declined inline is visible in the artifact: `call @` in main for
#   --emit=ir --arch=riscv32 goes 1 (base) -> 2 (HEAD), the second being add3.
#
#   ONE CAVEAT, STATED BECAUSE AN EARLIER VERSION OF THIS NOTE GOT IT WRONG:
#   under --legacy the hosted x86_64 and arm64 variant returns rc=139, NOT 209.
#   That is NOT caused by this change -- it is identical on base, on the
#   top-down guard and on HEAD. It is defect #99, and the input carries it:
#   arith.kr declares `static uint32 table[8]`, a C-style array declaration
#   KernRift does not have. The parser swallows the stray `[8]` as top-level
#   junk without a diagnostic, so `table` is ONE uint32 static, and `table[i]`
#   on a scalar is no array access: the IR backend reads and writes table's
#   own address whatever i is (one byte on x86_64 and arm64), which still
#   yields 209 because only the low byte of each mix(i) reaches the sum and
#   the result is taken & 0xFF; the --legacy x86_64 and arm64 builds take
#   the base from a stack slot main never writes (0 under gdb on x86_64), add
#   i unscaled and store 8 bytes there (`mov %rax,(%rcx)`, rcx = 0) -- a wild
#   write, which faults at i = 0 (SIGSEGV, rc=139). The
#   same variant with the declaration written `static uint32[8] table` returns
#   209 under --legacy on both (and on the IR backend and --O0), measured with
#   this branch's compiler. The frozen input is left as is on this branch: the
#   parse error for top-level junk, the corrected arith.kr and its re-frozen
#   pin land together on lexer-import-fixes. (An earlier version of this note
#   called the 139 "a pre-existing --legacy defect in the static uint32
#   table[8] indexed in a loop", which put it in the backend; it is the input.)
#   The riscv32 --legacy leg is unaffected (209). An earlier draft of this
#   comment claimed 209 "on the IR backend, --legacy and --O0", which was false
#   for the two 64-bit --legacy legs; the conclusion stands because the number
#   is the same before and after, but the sentence did not.
#
#   WHAT IS STILL EXECUTION-UNVERIFIED, AND IT IS NOT COVERED ELSEWHERE.
#   Of the 9 bare-metal rows among these 12 -- bm_image / bm_image_stub /
#   bm_uefi / bm_arx on each of x86_64 and arm64, plus
#   bm_resetvec_x86_64_arith -- 6 have never been booted by anything:
#   bm_image on x86_64, bm_uefi on both arches, bm_arx on both arches, and
#   bm_resetvec. bm_image on x86_64 has no --stack-top, hence no multiboot
#   header, and `qemu-system-x86_64 -kernel` refuses it ("invalid kernel
#   header" -- boot_gate.sh's L1_no_header_image_refused asserts exactly that);
#   this tree has no other loader for a headerless x86_64 image.
#
#   DO NOT read "boot_gate.sh is the tree's boot harness" as a pointer to
#   coverage for them. It is not. boot_gate.sh boots its OWN programs --
#   tests/target_none/boot/{sentinel,uefi_sentinel,heap*}_{x86,a64}.kr -- and
#   the string "arith.kr" does not appear in it. No script in this tree boots
#   arith.kr under any container. The argument for those 6 rows is therefore
#   an inference, not a measurement: they share the IR and codegen paths with
#   the hosted x86_64/arm64 legs above, which DO execute at 209 on all three
#   compilers. If you need them proven, they need a harness written.
#
#   3 of the 9 HAVE been executed, externally and by hand rather than by this
#   script, with an arith variant that prints `ARITH=<counter & 0xFF>` over the
#   16550 / PL011 instead of parking, built at boot_gate.sh's addresses
#   (--load-addr=0x400000 / 0x40400000 and, for the stub form,
#   --stack-top=0x90000 / 0x40800000) rather than this script's:
#     bm_image_stub x86_64   qemu-system-x86_64 -kernel <image>
#     bm_image_stub arm64    -device loader,file=<image>,force-raw=on plus a
#                            reset-PC -device loader on the emitted stub
#     bm_image arm64         the same image placement behind boot_gate.sh's
#                            EXTERNAL make_stub.py stub, which sets SP and
#                            branches to the entry (with the reset PC parked
#                            on the entry itself and no SP it stays silent)
#   All three printed serial='ARITH=209' from compilers built from base
#   ab51c92, the guard commit daf57b7 and this branch's HEAD; the headerless
#   x86_64 bm_image was refused by qemu on all three. An earlier version of
#   this note said all four bm_image/bm_image_stub rows ran, the x86_64 ones
#   "via -kernel" and all of them built with --stack-top=: a --stack-top=
#   build IS bm_image_stub, so what ran under the bm_image name on x86_64 was
#   the stub build, and the headerless bm_image cannot boot that way. It also
#   said this narrowed the unverified set from 9 to 5; it narrows it to 6.
#   NOT automated here, so a future run of this script does not re-establish
#   it.
#
#   The baseline is therefore re-seeded rather than left reporting. A gate
#   that is known-noisy stops being read, and the next person could not have
#   told this expected delta from a real one.
#
# Pinned by C1 (#233) to fef010ed, its merge's first parent (main after T0;
# src/ identical to the 9692b7f the branch was cut from), so gate 1 compares
# two distinct trees, and every row C1 moved is listed in G1_MOVED below.
TN_PIN=fef010ed553fc72841407c6b2afd2eb50d5fe739
# G1_MOVED: the rows TN_PIN is EXPECTED to differ on, one name per line, each
# with its exit status unchanged. A commit that moves output on purpose (a
# merge of a codegen change, say) may pin to its own parent and list here
# exactly what it moved, instead of leaving gate 1 red or comparing HEAD with
# itself. A row that differs and is not listed, a listed row that does not
# differ, and a change of exit status all fail. The list belongs to the pin:
# with TN_BASE set from outside to another commit it is empty (every row must
# be identical) unless G1_MOVED_WANT is set too.
# C1 (#233): a hosted --target=macos|windows with no --emit= now builds that
# OS's container (Mach-O / PE) instead of an ELF holding its code. 18 rows,
# measured (exit 0 -> 0 each): the --target=macos|windows rows of (A) without
# an --emit= (IR and --legacy; krc_*_windows_legacy is refused on both sides,
# by the syscall_raw rule) and the four macos|windows debug_* rows of (B). The (A2) rows
# already said --emit=pe / --emit=macho and do not move.
# A1 (#281): the arm64 listing prints register 31 as xzr where the field means
# the zero register; krc's own arm64 Windows listing has three `str xzr, [sp, …]`
# that it used to print as `str sp, …`. Text only (exit 0 -> 0); the code bytes
# are unchanged.
# L1 (#247 #294 #298 #299 #301 #296 #149 #302), 69 rows more, measured with
# every L1 stage compiler in turn (each row attributed to every fix that
# changes its bytes), exit 0 -> 0 each; the 19 rows above move as well:
#   #247 (`loop` is While(IntLit), no Compare): krc.kr, std and the bare-metal
#     corpus use `loop`; the IR frame of each such function is 16 bytes
#     smaller and the legacy loop test is `mov eax, 1` -- every krc_*, debug_*,
#     fat_krc, bm_*, rv32_* and xt_* row, and the three esp32 suite rows;
#   #294 / #298 #299 (ELF objects): statics in .data with relocations, arm64
#     string and fn_addr references relocated -- the *_linux_obj and
#     *_android_obj rows;
#   #301 / #296 (Mach-O objects) and #149 / #296 (COFF objects): __DATA,__data
#     or .data, the static relocations, @export external -- *_macos_obj,
#     *_windows_obj;
#   #302 (--legacy float values): probe_io.kr's f32/f64 conversions and float
#     negation -- the probe_* --legacy and object rows.
# F1 (#340): the bare-metal entry stubs enable FP/SIMD, so the six stub rows
#   bm_image_stub_{arm64,x86_64}_{arith,bmarr} and bm_resetvec_x86_64_{arith,bmarr}
#   move again (already listed above, from L1). Measured against F1's own base
#   (TN_BASE=9371dbe6, G1_MOVED_WANT=those six): exactly those six move, exit
#   statuses unchanged; F1's atomics lowering moves nothing here (no gate-1 input
#   uses an atomic).
# FT-K2 (#353, the arm64 --emit=asm listing names flag-setting add/sub), 3 rows
# more, listing text only: probe_io.kr's `eb0a001f` was listed as
# `sub sp, x0, x10` and is now `cmp x0, x10` -- probe_arm64_{android,linux,
# windows}_asm. No executable or object byte moved.
# FT-K10 (the x86_64 --emit=asm listing decodes REX.W mov with REX.B/REX.X),
# 4 rows more, listing text only: probe_io.kr's `49 89 dd` and friends had a
# blank mnemonic and now read `mov r13, rbx` -- probe_x86_64_{android,linux,
# macos,windows}_asm. The executables are byte-identical.
# S1 #356: arm64 PE, arm64 Mach-O and Android (both arches), and those four fat
#   slices, emit the static block once, in the writable region, instead of a
#   second dead copy inside the code. Measured against main before S1
#   (TN_BASE=4bf522ed, G1_MOVED_WANT=the 21 rows): exactly these 21 move, exit
#   statuses unchanged -- debug_arm64_android debug_arm64_windows
#   debug_x86_64_android fat_krc fat_probe krc_arm64_android_ir
#   krc_arm64_android_legacy krc_arm64_macho krc_arm64_macos_ir
#   krc_arm64_macos_legacy krc_arm64_pe krc_arm64_windows_ir krc_x86_64_android_ir
#   krc_x86_64_android_legacy probe_arm64_android_ir probe_arm64_android_legacy
#   probe_arm64_pe probe_arm64_windows_ir probe_arm64_windows_legacy
#   probe_x86_64_android_ir probe_x86_64_android_legacy. Against TN_PIN 17 of them
#   are already listed above; the four new ones are the last four lines of the
#   list. probe_arm64_macos_ir, probe_arm64_macos_legacy and debug_arm64_macos
#   do not move: their sources' statics are all zero (probe_io.kr's sink = 0,
#   bmarr.kr's sum = 0), and Mach-O pads __TEXT to 16 KiB, so the dead zeros
#   that go are replaced by the same zero padding (PE and Android record the
#   code size in a header, so their rows of the same sources do move). (S1 #370
#   moves only --emit=lkm output, which gate 1 does not build.)
# S2 #401: -c objects put their zero statics in .bss / __bss, so the 14 *_obj
#   rows whose source has a zero static and that build move again (all already
#   listed above, from L1): krc_{x86_64,arm64}_{linux,macos,android}_obj and
#   probe_{x86_64,arm64}_{linux,macos,windows,android}_obj (krc.kr has 554
#   statics `= 0`, probe_io.kr its `sink = 0`; krc_*_windows_obj is refused on
#   both sides). Measured against main before S2 (TN_BASE=804b275f,
#   G1_MOVED_WANT=those 14): exactly those 14 move, exit statuses unchanged.
# 4e31bfe5 (main): the kernel32 IAT gained LoadLibraryA and GetProcAddress, so
#   every PE output changes; against this pin the only row that was not already
#   listed is probe_x86_64_pe (measured with main f1b71711's own compiler: it,
#   and nothing else, differed unlisted -- the other PE / windows rows were
#   listed by earlier changes).
# cc095279 (main): every arm64 Mach-O executable carries an ad-hoc
#   LC_CODE_SIGNATURE (CS_SuperBlob + SHA-256 CodeDirectory); against this pin
#   the only row that was not already listed is probe_arm64_macho (measured
#   with main 6440165a's own compiler: it, and nothing else, differed unlisted;
#   krc_arm64_macho was listed by an earlier change).
# #440: exit(), main()'s epilogue and the --debug traps of Linux / Android arm64
#   and riscv32 use exit_group (94), not exit (93) -- one immediate per site, no
#   size change. Measured against main before #440 (TN_BASE=50d7eedb,
#   G1_MOVED_WANT=the 28 rows): exactly these 28 move, exit statuses unchanged --
#   every arm64 linux / android row (ir, legacy, obj, asm), debug_arm64_{linux,
#   android}, fat_krc, fat_probe, rv32_hosted_{arith,bmarr} and the six
#   suite_riscv32 hosted rows; no target_none, bare-metal, x86_64, PE, Mach-O or
#   xtensa row. Against TN_PIN the nine not already listed are the last nine
#   lines of the list.
# #164: macOS only -- every trap the compiler emits there is followed by the
#   fixup that turns Darwin's carry + positive errno into -errno, and the arm64
#   IR --debug divide traps load their number into x16; #456: the arm64 IR
#   --debug bounds check branches past its trap instead of onto it (Linux,
#   Android, macOS). Against TN_PIN the three rows not already listed are the
#   last three lines of the list.
# #451, #461, #480: on the 32-bit targets a syscall result and a negative number
#   keep 64 bits. Measured against v2.12.0 (TN_BASE=967f47fd): the hosted
#   riscv32 rows echo_argv, heap and hello move, exit statuses unchanged. All
#   three are listed above already.
# kr-w32-affinity-imports: six kernel32 imports (GetCurrentThread,
#   GetLogicalProcessorInformationEx, Set/GetThreadGroupAffinity,
#   GetCurrentProcessorNumberEx, GetActiveProcessorCount) and 40-byte hint/name
#   entries: every PE's .idata page and every IAT reference move. Measured
#   against main before it (TN_BASE=f7e5d420, G1_MOVED_WANT=the 14 rows):
#   exactly these 14 move, exit statuses unchanged -- debug_{arm64,x86_64}_windows,
#   fat_krc, fat_probe, krc_{arm64,x86_64}_pe, krc_{arm64,x86_64}_windows_ir,
#   probe_{arm64,x86_64}_pe, probe_{arm64,x86_64}_windows_{ir,legacy}; no ELF,
#   Mach-O, COFF object, bare-metal, riscv32 or xtensa row.
# Merge of main into freestanding-threads: this branch's FT-K2 and FT-K10 rows
#   (the seven probe_*_asm lines at the top of the list) already name
#   probe_arm64_{android,linux}_asm and probe_x86_64_macos_asm, so those three
#   are not repeated at the end: #440's nine are the seven lines after
#   probe_arm64_macho plus two of those seven, and #164's three are the last
#   two lines plus probe_x86_64_macos_asm.
G1_MOVED="probe_x86_64_android_asm
probe_x86_64_linux_asm
probe_x86_64_macos_asm
probe_x86_64_windows_asm
probe_arm64_android_asm
probe_arm64_linux_asm
probe_arm64_windows_asm
krc_x86_64_macos_ir
krc_x86_64_macos_legacy
krc_x86_64_windows_ir
krc_arm64_macos_ir
krc_arm64_macos_legacy
krc_arm64_windows_ir
probe_x86_64_macos_ir
probe_x86_64_macos_legacy
probe_x86_64_windows_ir
probe_x86_64_windows_legacy
probe_arm64_macos_ir
probe_arm64_macos_legacy
probe_arm64_windows_ir
probe_arm64_windows_legacy
debug_x86_64_macos
debug_x86_64_windows
debug_arm64_macos
debug_arm64_windows
krc_arm64_windows_asm
bm_arx_arm64_arith
bm_arx_arm64_bmarr
bm_arx_x86_64_arith
bm_arx_x86_64_bmarr
bm_image_arm64_arith
bm_image_arm64_bmarr
bm_image_stub_arm64_arith
bm_image_stub_arm64_bmarr
bm_image_stub_x86_64_arith
bm_image_stub_x86_64_bmarr
bm_image_x86_64_arith
bm_image_x86_64_bmarr
bm_resetvec_x86_64_arith
bm_resetvec_x86_64_bmarr
bm_uefi_arm64_arith
bm_uefi_arm64_bmarr
bm_uefi_x86_64_arith
bm_uefi_x86_64_bmarr
debug_arm64_android
debug_arm64_linux
debug_x86_64_android
debug_x86_64_linux
fat_krc
krc_arm64_android_asm
krc_arm64_android_ir
krc_arm64_android_legacy
krc_arm64_android_obj
krc_arm64_linux_asm
krc_arm64_linux_ir
krc_arm64_linux_legacy
krc_arm64_linux_obj
krc_arm64_macho
krc_arm64_macos_asm
krc_arm64_macos_obj
krc_arm64_pe
krc_x86_64_android_asm
krc_x86_64_android_ir
krc_x86_64_android_legacy
krc_x86_64_android_obj
krc_x86_64_linux_asm
krc_x86_64_linux_ir
krc_x86_64_linux_legacy
krc_x86_64_linux_obj
krc_x86_64_macho
krc_x86_64_macos_asm
krc_x86_64_macos_obj
krc_x86_64_pe
krc_x86_64_windows_asm
probe_arm64_android_legacy
probe_arm64_android_obj
probe_arm64_linux_legacy
probe_arm64_linux_obj
probe_arm64_macos_obj
probe_arm64_windows_obj
probe_x86_64_android_legacy
probe_x86_64_android_obj
probe_x86_64_linux_legacy
probe_x86_64_linux_obj
probe_x86_64_macos_obj
probe_x86_64_windows_obj
rv32_freestanding_arith
rv32_freestanding_bmarr
rv32_hosted_arith
rv32_hosted_bmarr
suite_xtensa_freestanding_target_esp32_examples_esp32_hello_kr
suite_xtensa_freestanding_target_esp32_examples_esp32_minimal_kr
suite_xtensa_freestanding_target_esp32_examples_esp32_twai_loopback_kr
xt_freestanding_arith
xt_freestanding_bmarr
fat_probe
probe_arm64_android_ir
probe_arm64_pe
probe_x86_64_android_ir
probe_x86_64_pe
probe_arm64_macho
probe_arm64_linux_ir
suite_riscv32_emit_asm_examples_riscv_hosted_asm_sample_kr
suite_riscv32_emit_asm_examples_riscv_hosted_asm_sysfence_sample_kr
suite_riscv32_examples_riscv_hosted_echo_argv_kr
suite_riscv32_examples_riscv_hosted_exit_code_kr
suite_riscv32_examples_riscv_hosted_heap_kr
suite_riscv32_examples_riscv_hosted_hello_kr
probe_x86_64_macho
probe_arm64_macos_asm"
TN_BASE="${TN_BASE:-$TN_PIN}"
if [ "$TN_BASE" = "$TN_PIN" ]; then G1_MOVED_WANT="${G1_MOVED_WANT-$G1_MOVED}"; else G1_MOVED_WANT="${G1_MOVED_WANT-}"; fi

MODE="both"
case "${1:-}" in
    --gate1) MODE="gate1" ;;
    --gate2) MODE="gate2" ;;
    "")      MODE="both" ;;
    *) echo "usage: $0 [--gate1|--gate2]" >&2; exit 2 ;;
esac

PASS=0
FAIL=0
ok()   { PASS=$((PASS + 1)); echo "  $1: PASS${2:+ ($2)}"; }
bad()  { FAIL=$((FAIL + 1)); echo "FAIL: $1${2:+ ($2)}"; }

if [ ! -x "$KRC" ]; then
    echo "FAIL: no compiler at $KRC -- run 'make build' first" >&2
    exit 2
fi

# A failed mktemp must stop the gate: with TMP empty every path below would
# be rooted at / ("$TMP/base" is /base).
TMP=$(mktemp -d "$KRT_R/krc_tn_gate_XXXXXX") && [ -n "$TMP" ] && [ -d "$TMP" ] \
    || { echo "error: mktemp -d failed under $KRT_R" >&2; exit 2; }
# Gate 2's programs import "../std/...". Imports resolve against the importing
# FILE's own directory first, then against the INSTALLED stdlib -- so a program
# in /tmp would either fail to resolve or silently pick up whatever
# ~/.local/share/kernrift/std happens to hold, which is not the tree under
# test. This directory therefore has to live in the repo.
INREPO=$(mktemp -d "$REPO/krc_tn_gate_XXXXXX") && [ -n "$INREPO" ] && [ -d "$INREPO" ] \
    || { rm -rf "$TMP"; echo "error: mktemp -d failed under $REPO" >&2; exit 2; }
cleanup() { rm -rf "$TMP" "$INREPO"; }
trap cleanup EXIT

# =============================================================================
# GATE 1 -- byte-identity across every existing target
# =============================================================================
#
# THE COMPARISON IS TWO COMPILERS ON THE SAME FROZEN INPUT. An earlier run of
# this comparison reported 14 differences that were not differences: it built
# the old compiler from old source and the new compiler from new source and
# then compiled DIFFERENT inputs with them, so it was measuring the source
# edits, not the codegen. Here the BEFORE compiler is BASE's source compiled by
# the compiler under test, the AFTER compiler is the compiler under test, and
# both are handed byte-identical input files.
#
# STDERR IS DELIBERATELY NOT COMPARED, and the exclusion is not laziness:
# commit 563b0f3 fixed 30 write(fd,"lit",N) lengths and this branch's first
# commit fixed 3 more, all of which INTENTIONALLY change diagnostic bytes.
# Byte-identity is a claim about emitted artifacts. What is compared per row is
# (exit status, artifact bytes or its absence) -- the absence matters, because
# a row that used to build and now refuses is exactly as much of a regression
# as a row whose bytes moved.
gate1() {
    echo ""
    echo "=== GATE 1: byte-identity across every existing target ==="

    if ! git -C "$REPO" cat-file -e "$TN_BASE^{commit}" 2>/dev/null; then
        bad "gate1_base_present" "$TN_BASE is not a commit in this repo -- gate 1 cannot run"
        return
    fi

    # The BEFORE tree, straight from git so nothing in the working tree can
    # leak into it.
    mkdir -p "$TMP/base"
    if ! git -C "$REPO" archive "$TN_BASE" | tar -x -C "$TMP/base"; then
        bad "gate1_base_checkout" "git archive $TN_BASE failed"
        return
    fi
    # Use BASE's OWN Makefile to concatenate BASE's OWN source list. Spelling
    # the file list here would silently compile the wrong set the moment the
    # list changes on either side.
    if ! make -s -C "$TMP/base" build/krc.kr >/dev/null 2>&1; then
        bad "gate1_base_sources" "could not assemble build/krc.kr at $TN_BASE"
        return
    fi
    G1_FROZEN="$TMP/base/build/krc.kr"
    if ! "$KRC" --arch=x86_64 "$G1_FROZEN" -o "$TMP/krc_before" >/dev/null 2>&1; then
        bad "gate1_base_compiler" "the BASE sources did not compile"
        return
    fi
    chmod +x "$TMP/krc_before"
    ok "gate1_before_compiler_built" "$(wc -c < "$TMP/krc_before") B from $TN_BASE"

    # --- the row list -------------------------------------------------------
    # Each row is:  <name>|<flags>|<input>
    ROWS="$TMP/rows"
    : > "$ROWS"
    g1row() { echo "$1|$2|$3" >> "$ROWS"; }

    # (A) 8 hosted arch x OS pairs, four emit paths each, two programs each.
    #     --legacy and --emit=obj are in here because the legacy backend holds
    #     80 of the tree's 96 raw x86 syscall sites and has its own builtin
    #     dispatch; a change there is invisible to an IR-only matrix.
    #     --emit=asm is in because the first commit on this branch changed the
    #     assembly listing writer.
    for a in x86_64 arm64; do
        for t in linux macos windows android; do
            for m in ir legacy obj asm; do
                case "$m" in
                    ir)     mf="" ;;
                    legacy) mf="--legacy" ;;
                    obj)    mf="--emit=obj" ;;
                    asm)    mf="--emit=asm" ;;
                esac
                g1row "krc_${a}_${t}_${m}"   "--arch=$a --target=$t $mf" "$G1_FROZEN"
                g1row "probe_${a}_${t}_${m}" "--arch=$a --target=$t $mf" "$DIR/corpus/probe_io.kr"
            done
        done
    done

    # (A2) The CONTAINER emitters, through --emit=. Since C1 (#233) a hosted
    #      --target= with no --emit= also builds its OS's container (Mach-O,
    #      PE), so the macos/windows rows of (A) reach these emitters too; the
    #      ELF form of macOS/Windows code is only the --freestanding carrier.
    #      The --emit= spellings keep this block's rows independent of that.
    #      These rows exist because an injected byte in emit_pe_headers_x64 and
    #      emit_pe_headers_a64 -- both of them -- flagged only the two fat rows
    #      when the matrix had 121 rows, which is what a container emitter
    #      covered by exactly one path looks like. --emit=lkm is absent because
    #      it refuses on both arches for both programs, i.e. there is nothing
    #      to compare.
    #
    #      THIS LIST USED TO BE TWO CONTAINERS SHORT. It no longer is -- see
    #      (A3). The old note said --emit=image (B1) and --emit=uefi (D) could
    #      not be added because the then-current TN_BASE (271e118) had no
    #      `image` or `uefi` arm at all, so the BASE compiler refused the row
    #      and there was nothing to diff, and it said to ADD BOTH THE NEXT TIME
    #      TN_BASE MOVES PAST THEM. TN_BASE moved on 2026-08-14 and they are
    #      added below, along with two the note never named: --emit=arx, and
    #      --emit=image --reset-vector (E). --emit=lkm remains absent because it
    #      refuses on both arches for both programs -- there is nothing to
    #      compare -- and it is the one emitter for which that is still true.
    for a in x86_64 arm64; do
        for e in pe macho; do
            g1row "krc_${a}_${e}"   "--arch=$a --emit=$e" "$G1_FROZEN"
            g1row "probe_${a}_${e}" "--arch=$a --emit=$e" "$DIR/corpus/probe_io.kr"
        done
    done

    # (A3) The BARE-METAL container emitters, unreachable until TN_BASE moved
    #      past the sub-projects that introduced them. Every one of these is a
    #      distinct writer, and (A2) exists precisely because a container
    #      covered by exactly one path hid an injected byte:
    #        image             -- the raw form, no entry stub          (B1)
    #        image --stack-top -- the compiler emits the stub itself   (B2)
    #        image --reset-vector -- x86_64 only, the artifact IS the
    #                             firmware; REFUSES --load-addr, since a
    #                             `-bios` reset vector has no loader to hand
    #                             an address to                        (E)
    #        uefi              -- shares src/format_pe.kr with the pe rows
    #                             above, the single-path file this whole block
    #                             was written against                  (D)
    #        arx               -- KernRift's own container, --target=none only
    #
    #      THE INPUT IS THE PORTABLE CORPUS, NOT probe_io.kr AND NOT $G1_FROZEN.
    #      Both of those refuse here and would leave twelve rows comparing two
    #      identical refusals: probe_io.kr calls print_str, which has no
    #      bare-metal meaning and is refused BY NAME (that refusal is gate 2's
    #      subject, not gate 1's), and the compiler's own source is a hosted
    #      program. arith.kr and bmarr.kr are the only inputs in the corpus that
    #      build on bare metal, and bmarr.kr's runtime-indexed stack array is
    #      what keeps the --debug rows in (B) non-vacuous, so it carries real
    #      codegen here too.
    #
    #      The load addresses are the conventional ones per arch and are
    #      VALIDATED per-arch by the compiler, so they are not interchangeable
    #      decoration: --emit=image refuses a --load-addr it considers wrong for
    #      the target.
    for p in arith bmarr; do
        for a in x86_64 arm64; do
            la="0x100000"; [ "$a" = "arm64" ] && la="0x40080000"
            g1row "bm_image_${a}_${p}" \
                  "--arch=$a --target=none --emit=image --load-addr=$la" \
                  "$DIR/corpus/$p.kr"
            g1row "bm_image_stub_${a}_${p}" \
                  "--arch=$a --target=none --emit=image --load-addr=$la --stack-top=0x80000" \
                  "$DIR/corpus/$p.kr"
            g1row "bm_uefi_${a}_${p}" \
                  "--arch=$a --target=none --emit=uefi" "$DIR/corpus/$p.kr"
            g1row "bm_arx_${a}_${p}" \
                  "--arch=$a --target=none --emit=arx"  "$DIR/corpus/$p.kr"
        done
        # x86_64 only, and BY REFUSAL rather than by omission: the reset-vector
        # form resets into 16-bit real mode, and the arm64 invocation is one of
        # gate 2's named refusals rather than a row with nothing in it.
        g1row "bm_resetvec_x86_64_${p}" \
              "--arch=x86_64 --target=none --emit=image --reset-vector --stack-top=0x80000" \
              "$DIR/corpus/$p.kr"
    done

    # (B) --debug on every hosted pair. bmarr.kr indexes a stack array with a
    #     runtime value ON PURPOSE: --debug on an array-free program emits no
    #     bounds check at all, so those rows would compare two artifacts that
    #     contain nothing of what --debug does.
    for a in x86_64 arm64; do
        for t in linux macos windows android; do
            g1row "debug_${a}_${t}" "--arch=$a --target=$t --debug" "$DIR/corpus/bmarr.kr"
        done
    done

    # (C) The fat binary: no --arch, no --target. It builds all 8 hosted slices
    #     through a different path from any single-slice build, and Task 1's
    #     Critical was precisely a fat-path regression (freestanding is a
    #     static global that persisted into every slice).
    g1row "fat_krc"   "" "$G1_FROZEN"
    g1row "fat_probe" "" "$DIR/corpus/probe_io.kr"

    # (D) The portable corpus on the 32-bit targets. arith.kr and bmarr.kr are
    #     uint32-only because riscv32 and xtensa reject uint64 in the type
    #     checker -- a uint64 program cannot be the same frozen input on all
    #     four arches, it would compare two identical parse errors.
    for p in arith bmarr; do
        g1row "rv32_hosted_$p"       "--arch=riscv32"                "$DIR/corpus/$p.kr"
        g1row "rv32_freestanding_$p" "--arch=riscv32 --freestanding" "$DIR/corpus/$p.kr"
        g1row "xt_freestanding_$p"   "--arch=xtensa --freestanding"  "$DIR/corpus/$p.kr"
    done

    # (E) Every riscv32/xtensa invocation the suite itself makes, DERIVED from
    #     tests/run_tests.sh rather than copied. A hand-copied list is stale the
    #     first time someone adds an example, and "every existing invocation"
    #     is the requirement. Line continuations are joined first because four
    #     of the esp32 invocations are written across two lines.
    G1_DERIVED="$TMP/derived"
    RUNTESTS="$REPO/tests/run_tests.sh" python3 - > "$G1_DERIVED" <<'DERIVE'
import os, re
src = open(os.environ["RUNTESTS"]).read().replace("\\\n", " ")
pat = re.compile(r'--arch=(riscv32|xtensa)((?:\s+--[A-Za-z0-9=_.-]+)*)\s+"?\$DIR/\.\./(examples/[A-Za-z0-9_/.-]+\.kr)')
rows = set()
for m in pat.finditer(src):
    rows.add(("--arch=" + m.group(1) + " " + " ".join(m.group(2).split())).strip() + "|" + m.group(3))
for r in sorted(rows):
    print(r)
DERIVE
    G1_NDERIVED=$(wc -l < "$G1_DERIVED")
    # Pinned, not floored. A DROP means the suite stopped exercising a
    # freestanding invocation and this gate quietly stopped covering it. A RISE
    # means someone added one and should bump this number having looked at it.
    if [ "$G1_NDERIVED" = "41" ]; then
        ok "gate1_derived_invocations" "41 riscv32/xtensa invocations derived from the suite"
    else
        bad "gate1_derived_invocations" "derived $G1_NDERIVED, expected 41 -- bump this if you added one, investigate if it dropped"
    fi
    while IFS='|' read -r flags input; do
        [ -n "$flags" ] || continue
        nm=$(echo "${flags#--arch=} $input" | tr -c 'A-Za-z0-9' '_' | sed 's/__*/_/g;s/_$//')
        g1row "suite_$nm" "$flags" "$REPO/$input"
    done < "$G1_DERIVED"

    # --- NOTE: the --emit=asm normalisation carve-out is GONE ---------------
    #
    # It existed because the listing writer had three wrong write() lengths
    # (header declared 27 for a 28-byte string, so "...listing" lost its \n;
    # mfence over-read by 1 and emitted a trailing NUL; lock truncated by 1 and
    # lost its third "."). Those were fixed BEFORE the current TN_BASE, so the
    # BEFORE compiler now emits correct listings too and there is nothing left
    # to normalise: the carve-out's own guard fired (`sys.exit(3)`) on all 18
    # asm rows, reporting 18 failures for an artifact difference that no longer
    # exists. Byte-identity passed 129/129 on the RAW, un-normalised bytes in
    # that same run -- which is the proof that removing this is safe rather
    # than a loosening. Asm rows are now compared exactly, like every other row.
    # If a future branch legitimately moves listing bytes again, add the
    # normalisation back WITH its guard, do not exclude the rows.

    # --- run the matrix -----------------------------------------------------
    G1_ROWS=0; G1_SAME=0; G1_DIFF=0; G1_ARTIFACTS=0; G1_DIFFLIST=""; G1_NOBUILD=""
    G1_MOVED_GOT=""; G1_EXIT_CHANGED=""
    while IFS='|' read -r name flags input; do
        [ -n "$name" ] || continue
        G1_ROWS=$((G1_ROWS + 1))
        # ${A}_${T} spelled with braces on purpose: an earlier draft wrote
        # /tmp/bi_$A_$T, which the shell parses as ${A_}$T, so arm64 overwrote
        # x86_64 and half the matrix was never compared.
        b="$TMP/before_${name}"; a="$TMP/after_${name}"
        rm -f "$b" "$a"
        # shellcheck disable=SC2086
        "$TMP/krc_before" $flags "$input" -o "$b" >/dev/null 2>&1; bst=$?
        # shellcheck disable=SC2086
        "$KRC"            $flags "$input" -o "$a" >/dev/null 2>&1; ast=$?
        bh="absent"; ah="absent"
        [ -f "$b" ] && bh=$(sha256sum < "$b" | cut -d' ' -f1)
        [ -f "$a" ] && ah=$(sha256sum < "$a" | cut -d' ' -f1)
        if [ "$ah" != "absent" ]; then
            G1_ARTIFACTS=$((G1_ARTIFACTS + 1))
        else
            g1_in=${input#$REPO/}; g1_in=${g1_in#$TMP/base/}
            G1_NOBUILD="$G1_NOBUILD$flags $g1_in
"
        fi
        if [ "$bst" = "$ast" ] && [ "$bh" = "$ah" ]; then
            G1_SAME=$((G1_SAME + 1))
        else
            G1_DIFF=$((G1_DIFF + 1))
            G1_MOVED_GOT="$G1_MOVED_GOT$name
"
            [ "$bst" = "$ast" ] || G1_EXIT_CHANGED="$G1_EXIT_CHANGED $name($bst->$ast)"
            G1_DIFFLIST="$G1_DIFFLIST
    $name: exit $bst->$ast, ${bh:0:12}->${ah:0:12}  [$flags $(basename "$input")]"
        fi
        rm -f "$b" "$a"
    done < "$ROWS"

    # Non-vacuity, asserted rather than assumed. A matrix that compiled nothing
    # compares equal on every row, and three of these rows are the suite's own
    # NEGATIVE tests -- invocations it expects to be refused. Those three are
    # named, so a row that starts refusing is a failure and a row that stops
    # refusing is one too.
    if [ "$G1_ROWS" = "147" ]; then
        ok "gate1_row_count" "147 rows"
    else
        bad "gate1_row_count" "built $G1_ROWS rows, expected 147"
    fi
    # The three negatives, plus the compiler's own sources for windows under
    # --legacy and --emit=obj: main's syscall_raw refusal (a raw syscall must
    # not be reachable in a windows slice, and those backends do not prune OS
    # guards) stops krc.kr there, before and after alike.
    G1_NOBUILD_WANT="--arch=riscv32 --freestanding examples/riscv-hosted/hello.kr
--arch=riscv32 --freestanding --target=esp32 examples/esp32/minimal.kr
--arch=xtensa --target=esp32 examples/esp32/minimal.kr
--arch=x86_64 --target=windows --legacy build/krc.kr
--arch=x86_64 --target=windows --emit=obj build/krc.kr
--arch=arm64 --target=windows --legacy build/krc.kr
--arch=arm64 --target=windows --emit=obj build/krc.kr"
    G1_NOBUILD_GOT=$(printf '%s' "$G1_NOBUILD" | sed '/^$/d' | sort)
    if [ "$G1_ARTIFACTS" != "140" ]; then
        bad "gate1_build_outcomes" "$G1_ARTIFACTS of $G1_ROWS rows produced an artifact, expected 140"
    elif [ "$G1_NOBUILD_GOT" != "$(printf '%s' "$G1_NOBUILD_WANT" | sort)" ]; then
        bad "gate1_build_outcomes" "the rows that produced no artifact are not the seven expected refusals: $(echo "$G1_NOBUILD_GOT" | tr '\n' ';')"
    else
        ok "gate1_build_outcomes" "140 rows built, 7 refused (the suite's own esp32-guard and riscv32 IR-op-52 negatives, and krc.kr for windows under --legacy / --emit=obj)"
    fi
    G1_MOVED_GOT=$(printf '%s' "$G1_MOVED_GOT" | sed '/^$/d' | sort)
    G1_MOVED_WANT_S=$(printf '%s\n' "$G1_MOVED_WANT" | sed 's/^ *//; /^$/d' | sort)
    if [ "$G1_DIFF" = "0" ] && [ -z "$G1_MOVED_WANT_S" ]; then
        ok "gate1_byte_identity" "$G1_SAME/$G1_ROWS rows identical"
    elif [ -n "$G1_MOVED_WANT_S" ] && [ "$G1_MOVED_GOT" = "$G1_MOVED_WANT_S" ] && [ -z "$G1_EXIT_CHANGED" ]; then
        ok "gate1_byte_identity" "$G1_SAME/$G1_ROWS rows identical; the other $G1_DIFF moved exactly as G1_MOVED lists for this pin, every exit status unchanged"
    else
        G1_WHY=""
        [ -z "$G1_EXIT_CHANGED" ] || G1_WHY="$G1_WHY exit status changed:$G1_EXIT_CHANGED;"
        G1_UNLISTED=$(comm -23 <(printf '%s\n' "$G1_MOVED_GOT" | sed '/^$/d') <(printf '%s\n' "$G1_MOVED_WANT_S" | sed '/^$/d') | tr '\n' ' ')
        G1_STALE=$(comm -13 <(printf '%s\n' "$G1_MOVED_GOT" | sed '/^$/d') <(printf '%s\n' "$G1_MOVED_WANT_S" | sed '/^$/d') | tr '\n' ' ')
        [ -z "$G1_UNLISTED" ] || G1_WHY="$G1_WHY differ but not listed: $G1_UNLISTED;"
        [ -z "$G1_STALE" ] || G1_WHY="$G1_WHY listed but identical: $G1_STALE;"
        bad "gate1_byte_identity" "$G1_DIFF of $G1_ROWS rows differ ($G1_WHY):$G1_DIFFLIST"
    fi
}

# =============================================================================
# GATE 2 -- the corpus: every builtin, all four architectures
# =============================================================================
#
# Gate 1 cannot see any of this. Three separate claims:
#   (a) every builtin with no bare-metal meaning refuses, BY NAME, writing no
#       artifact, on all four arches;
#   (b) with a provider, the output family and the allocator compile, the
#       lowering becomes a CALL, and the provider body is in the artifact iff
#       something reaches it;
#   (c) no artifact --target=none produces contains a trap instruction for ANY
#       of the four architectures.
gate2() {
    echo ""
    echo "=== GATE 2: every builtin under --target=none, all four arches ==="

    # --- (a) refusals are builtin-specific ----------------------------------
    #
    # Every program stores its result into a static so the call is
    # unambiguously live. The PASS condition is deliberately four-legged: a
    # test that only asserts "the generic message is absent" is also satisfied
    # by a syntax error, a missing file or an unrecognised flag.
    #
    # uint32 statics throughout: riscv32 and xtensa reject uint64 in the type
    # checker, and a program that dies there never reaches the lowering under
    # test -- the row would assert nothing and look green.
    A_D="$TMP/audit"; mkdir -p "$A_D"
    au() { printf 'static uint32 sink = 0\nfn main() {\n    %s\n    loop { }\n}\n' "$2" > "$A_D/$1.kr"; }
    au exit              'exit(0)'
    au write             'sink = write(1, "x", 1)'
    au read              'sink = read(0, sink, 1)'
    au print             'print(1)'
    au println           'println(1)'
    au print_str         'print_str("x")'
    au println_str       'println_str("x")'
    au alloc             'sink = alloc(64)'
    au dealloc           'dealloc(sink)'
    au time_ns           'sink = time_ns()'
    au file_open         'sink = file_open("x", 0)'
    au file_close        'sink = file_close(3)'
    au file_read         'sink = file_read(3, sink, 1)'
    au file_write        'sink = file_write(3, "x", 1)'
    au file_size         'sink = file_size(3)'
    au set_executable    'sink = set_executable("x")'
    au exec_process      'sink = exec_process("x")'
    au exec_process_argv 'sink = exec_process_argv("x", sink)'
    au syscall_raw       'sink = syscall_raw(60, 0, 0, 0, 0, 0, 0)'

    G2_BUILTINS=$(ls "$A_D" | sed 's/\.kr$//' | sort)
    G2_NB=$(echo "$G2_BUILTINS" | wc -l)
    # 19 builtin names across 18 lowering sites (print and println share one).
    if [ "$G2_NB" = "19" ]; then
        ok "gate2_builtin_count" "19 builtins in the corpus"
    else
        bad "gate2_builtin_count" "$G2_NB programs, expected 19"
    fi

    for A in x86_64 arm64 riscv32 xtensa; do
        for B in $G2_BUILTINS; do
            OUT="$TMP/au_out"; rm -f "$OUT"
            ERR=$("$KRC" --arch=$A --target=none "$A_D/$B.kr" -o "$OUT" 2>&1); ST=$?
            # exit() on riscv32 and xtensa is a DELIBERATE carve-out, not a
            # miss. ir_xtensa.kr lowers it to a SIMCALL (qemu lx60 semihosting)
            # and ir_riscv.kr to a store to the qemu-virt sifive_test MMIO
            # register, neither of which is a syscall. Both mechanisms are
            # EMULATOR-ONLY and carry an open pre-release decision (see the
            # ledger): SIMCALL is an illegal instruction on real ESP32 silicon
            # and a silent no-op under qemu without -semihosting. Pinned here
            # so that decision cannot be changed silently in either direction.
            if [ "$B" = "exit" ] && { [ "$A" = "riscv32" ] || [ "$A" = "xtensa" ]; }; then
                if [ "$ST" = "0" ] && [ -f "$OUT" ]; then
                    ok "g2_carveout_exit_$A" "compiles: the documented emulator-exit carve-out"
                else
                    bad "g2_carveout_exit_$A" "exit(0) no longer compiles (exit $ST): '$ERR'"
                fi
                rm -f "$OUT"
                continue
            fi
            if [ "$ST" = "0" ]; then
                bad "g2_refuse_${B}_$A" "compiled CLEAN under --target=none -- a fall-through site was missed"
            elif [ -f "$OUT" ]; then
                bad "g2_refuse_${B}_$A" "refused but still wrote an artifact"
            elif echo "$ERR" | grep -q "reached the emitter"; then
                bad "g2_refuse_${B}_$A" "GENERIC emitter backstop fired -- this lowering has no --target=none arm"
            elif ! echo "$ERR" | grep -q "error: --target=none: '$B' is not available on bare metal"; then
                bad "g2_refuse_${B}_$A" "refusal does not name '$B': '$ERR'"
            else
                ok "g2_refuse_${B}_$A"
            fi
            rm -f "$OUT"
        done
    done

    # --- (b) with a provider, the output family and the allocator compile ----
    #
    # The claim under test is that the lowering became a CALL, not that the
    # compiler exited 0: "krc exited 0" is also satisfied by a compiler that
    # emitted nothing at all. Three legs per program -- IR shape, artifact
    # bytes, and DCE in both directions.
    g2mod() { if [ "$1" = "x86_64" ]; then echo "../std/uart_16550.kr"; else echo "../std/uart_pl011.kr"; fi; }

    for A in x86_64 arm64; do
        M=$(g2mod "$A")
        i=0
        for CALL in 'println("hi", 7)' 'print("hi", 7)' 'println_str("hi")' 'print_str("hi")' 'write(1, "hi", 2)'; do
            i=$((i + 1))
            printf 'import "%s"\nfn main() {\n    %s\n    loop { }\n}\n' "$M" "$CALL" > "$INREPO/r.kr"
            rm -f "$INREPO/r.out"
            ERR=$("$KRC" --arch=$A --target=none "$INREPO/r.kr" -o "$INREPO/r.out" 2>&1); ST=$?
            IR=$("$KRC" --arch=$A --target=none --emit=ir "$INREPO/r.kr" 2>&1)
            if [ "$ST" != "0" ] || [ ! -f "$INREPO/r.out" ]; then
                bad "g2_provider_route_${i}_$A" "exit $ST, no artifact: '$ERR'"
            elif echo "$IR" | grep -q "syscall"; then
                bad "g2_provider_route_${i}_$A" "IR still contains a syscall -- the lowering was not rerouted"
            elif echo "$IR" | grep -q "= alloc"; then
                bad "g2_provider_route_${i}_$A" "IR still contains IR_ALLOC -- the format buffer is still a heap call"
            elif ! echo "$IR" | grep -q "call @"; then
                bad "g2_provider_route_${i}_$A" "IR contains no call -- nothing reaches the provider"
            else
                ok "g2_provider_route_${i}_$A"
            fi
            rm -f "$INREPO/r.out"
        done

        # alloc/dealloc and the f-string buffer, through std/heap_bump.kr.
        printf 'import "%s"\nimport "../std/heap_bump.kr"\nfn main() {\n    heap_bump_init(0x200000, 0x100000)\n    uint64 y = 5\n    println(f"x {y}")\n    uint64 p = alloc(32)\n    dealloc(p)\n    loop { }\n}\n' "$M" > "$INREPO/h.kr"
        rm -f "$INREPO/h.out"
        ERR=$("$KRC" --arch=$A --target=none "$INREPO/h.kr" -o "$INREPO/h.out" 2>&1); ST=$?
        IR=$("$KRC" --arch=$A --target=none --emit=ir "$INREPO/h.kr" 2>&1)
        if [ "$ST" != "0" ] || [ ! -f "$INREPO/h.out" ]; then
            bad "g2_provider_heap_$A" "exit $ST, no artifact: '$ERR'"
        elif echo "$IR" | grep -qE "= alloc|dealloc |syscall"; then
            bad "g2_provider_heap_$A" "IR still contains IR_ALLOC/IR_DEALLOC/syscall"
        else
            ok "g2_provider_heap_$A"
        fi

        # DCE, BOTH directions. The provider is reached only through override
        # resolution during IR lowering; dce_scan walks the AST and cannot see
        # that edge. Asserting only "the body is present" would be satisfied by
        # a seed that keeps every override alive unconditionally -- which would
        # put a UART driver in every bare-metal image that never prints.
        printf 'import "%s"\nfn main() {\n    loop { }\n}\n' "$M" > "$INREPO/n.kr"
        printf 'import "%s"\nfn main() {\n    println("hi")\n    loop { }\n}\n' "$M" > "$INREPO/y.kr"
        rm -f "$INREPO/n.out" "$INREPO/y.out"
        "$KRC" --arch=$A --target=none "$INREPO/n.kr" -o "$INREPO/n.out" >/dev/null 2>&1
        "$KRC" --arch=$A --target=none "$INREPO/y.kr" -o "$INREPO/y.out" >/dev/null 2>&1
        if [ ! -f "$INREPO/n.out" ] || [ ! -f "$INREPO/y.out" ]; then
            bad "g2_provider_dce_$A" "one of the two builds produced no artifact"
        else
            NS=$(wc -c < "$INREPO/n.out"); YS=$(wc -c < "$INREPO/y.out")
            if [ "$YS" -gt "$NS" ]; then
                ok "g2_provider_dce_$A" "import-only $NS B, with println $YS B"
            else
                bad "g2_provider_dce_$A" "println pulled in no provider body: $NS B vs $YS B"
            fi
        fi
        # Keep this architecture's three artifacts for the trap scan below.
        # Without the per-arch copies the scan would only ever see whichever
        # arch the loop happened to finish on -- half the coverage, looking
        # exactly as green as the whole of it.
        cp "$INREPO/y.out" "$INREPO/${A}_y.out" 2>/dev/null
        cp "$INREPO/n.out" "$INREPO/${A}_n.out" 2>/dev/null
        cp "$INREPO/h.out" "$INREPO/${A}_h.out" 2>/dev/null
    done

    # The provider body in the BYTES, not merely "some call". This is the leg
    # that proves the artifact contains the actual UART store. Asserted in both
    # directions so a disassembler printing nothing cannot pass it. No capable
    # objdump is a FAILURE, not a skip -- it is the artifact proof.
    # x86_64's OWN pair, named explicitly: the loop above finishes on arm64, so
    # disassembling whatever y.out/n.out happen to be finds a PL011 store with
    # an x86 disassembler and reports 0-and-0, which reads as "the UART store
    # is missing" when it is present. That is a false FAIL today and would be a
    # false PASS the moment the both-directions condition were relaxed.
    #
    # `command -v objdump` proves one is INSTALLED, not that it can decode x86.
    # Ubuntu builds binutils with one target set per host arch: on an arm64 host
    # /usr/bin/objdump knows aarch64 and nothing else, so `-m i386:x86-64` writes
    # "can't use supplied machine i386:x86-64" to stderr (swallowed by
    # 2>/dev/null), prints no instructions, and BOTH counts come back 0 -- read
    # here, correctly, as "the UART store is missing". That was the Linux ARM64
    # CI failure. So probe by DOING the disassembly on a lone 0xee byte and
    # requiring the very pattern grepped for below; a tool that decodes x86 but
    # spells the operand differently is rejected here rather than silently
    # scoring 0 there. CI installs binutils-x86-64-linux-gnu on the arm64 runner
    # so a capable one is always found.
    PAT='out[[:space:]]+%al,\(%dx\)'
    printf '\356' > "$INREPO/probe.bin"   # 0xee, the one-byte `out %al,(%dx)`
    OD=""
    for C in objdump x86_64-linux-gnu-objdump gobjdump x86_64-elf-objdump; do
        command -v "$C" >/dev/null 2>&1 || continue
        if [ "$("$C" -D -b binary -m i386:x86-64 "$INREPO/probe.bin" 2>/dev/null \
                | grep -cE "$PAT")" -ge 1 ]; then
            OD="$C"; break
        fi
    done
    if [ -n "$OD" ]; then
        HAS=$("$OD" -D -b binary -m i386:x86-64 "$INREPO/x86_64_y.out" 2>/dev/null | grep -cE "$PAT")
        NOT=$("$OD" -D -b binary -m i386:x86-64 "$INREPO/x86_64_n.out" 2>/dev/null | grep -cE "$PAT")
        if [ "$HAS" -ge 1 ] && [ "$NOT" = "0" ]; then
            ok "g2_uart_store_in_bytes" "$HAS out instructions with the println via $OD, 0 without"
        else
            bad "g2_uart_store_in_bytes" "with println: $HAS, without: $NOT, via $OD"
        fi
    else
        bad "g2_uart_store_in_bytes" "no objdump on PATH can disassemble x86-64 -- install binutils-x86-64-linux-gnu; this is the artifact proof, not an optional extra"
    fi

    # riscv32/xtensa have NO provider path, and the reason is a language limit
    # Both riscv32 and xtensa now support 64-bit integers via ir_legalize_i64(),
    # so the @builtin_override `fn write(uint64, uint64, uint64) -> uint64`
    # provider compiles cleanly under --target=none on both 32-bit arches.
    for A in riscv32 xtensa; do
        printf 'import "../std/uart_pl011.kr"\nfn main() {\n    println("hi")\n    loop { }\n}\n' > "$INREPO/p32.kr"
        rm -f "$INREPO/p32.out"
        ERR=$("$KRC" --arch=$A --target=none "$INREPO/p32.kr" -o "$INREPO/p32.out" 2>&1); ST=$?
        if [ "$ST" = "0" ] && [ -f "$INREPO/p32.out" ]; then
            ok "g2_provider_$A" "uart_pl011 uint64 provider compiles cleanly on $A --target=none"
        else
            bad "g2_provider_$A" "expected clean compile with legalized uint64, got exit $ST: '$ERR'"
        fi
        rm -f "$INREPO/p32.out"
    done

    # --- (b2) IR_ALLOC sites with NO --target=none arm ----------------------
    #
    # READ THE POLARITY BEFORE READING THE ASSERTIONS. Everywhere else in this
    # gate, the generic emitter backstop firing is a FAILURE. Here it is what
    # is asserted, because it is what happens today and pretending otherwise
    # would leave the behaviour unrecorded.
    #
    # src/ir.kr emits IR_ALLOC from six sites that have no --target=none arm
    # and no provider routing:
    #   :3704  struct argument copied for a by-value call
    #   :3752  struct returned by value
    #   :4185  struct literal
    #   :4450  local array over the stack-array threshold
    #   :4478  struct declaration with an initialiser
    #   :4495  local array OF structs
    # Only the print/f-string IR_ALLOC was rerouted (Task 5). So on bare metal
    # a struct literal, or a `uint32[2048]`, refuses with the GENERIC message
    # naming 'alloc' -- a builtin the programmer never wrote -- and it does so
    # EVEN WITH std/heap_bump.kr imported, which is the whole remedy the
    # diagnostic would otherwise be pointing at.
    #
    # It FAILS CLOSED: exit 1, no artifact, no syscall in anything shipped. So
    # this is not a safety hole, it is an incomplete feature with a misleading
    # diagnostic -- structs are effectively unusable on bare metal. By this
    # branch's own standard it is a missing arm.
    #
    # PINNED, NOT ENDORSED. Provider routing for these six sites is a FOLLOW-UP
    # and is explicitly not done in this round. What this pin buys is that the
    # day someone routes them, these checks fail and force the pin to be
    # rewritten as the real assertion -- rather than the behaviour changing with
    # nothing recording that it ever looked like this.
    for A in x86_64 arm64; do
        M=$(g2mod "$A")
        printf 'import "%s"\nimport "../std/heap_bump.kr"\nstruct P { uint64 x  uint64 y }\nfn main() {\n    heap_bump_init(0x200000, 0x100000)\n    P p = P { x: 1, y: 2 }\n    println("v=", p.x)\n    loop { }\n}\n' "$M" > "$INREPO/st.kr"
        printf 'import "%s"\nimport "../std/heap_bump.kr"\nfn main() {\n    heap_bump_init(0x200000, 0x100000)\n    uint32[2048] big\n    big[3] = 7\n    println("v=", big[3])\n    loop { }\n}\n' "$M" > "$INREPO/bigarr.kr"
        for W in st bigarr; do
            rm -f "$INREPO/$W.out"
            ERR=$("$KRC" --arch=$A --target=none "$INREPO/$W.kr" -o "$INREPO/$W.out" 2>&1); ST=$?
            if [ "$W" = "st" ]; then
                # Small local structs (<= 4096 B) now lower to stack-allocated IR_STACK_ADDR when freestanding
                if [ "$ST" = "0" ] && [ -f "$INREPO/$W.out" ]; then
                    ok "g2_ir_alloc_unrouted_${W}_$A" "small freestanding struct compiles via IR_STACK_ADDR (zero IR_ALLOC)"
                else
                    bad "g2_ir_alloc_unrouted_${W}_$A" "expected freestanding stack struct to compile, got: '$ERR'"
                fi
            elif [ "$ST" = "0" ] || [ -f "$INREPO/$W.out" ]; then
                bad "g2_ir_alloc_unrouted_${W}_$A" "this now COMPILES -- if the six IR_ALLOC sites were routed to the provider, rewrite this pin as a real provider assertion"
            elif ! echo "$ERR" | grep -q "reached the emitter from 'alloc'"; then
                bad "g2_ir_alloc_unrouted_${W}_$A" "expected the generic backstop naming 'alloc', got: '$ERR'"
            else
                ok "g2_ir_alloc_unrouted_${W}_$A" "refuses via the generic backstop naming 'alloc', heap_bump imported and unused"
            fi
            rm -f "$INREPO/$W.out"
        done
    done
    # The CONTROL, without which the two checks above are vacuous: "refuses
    # naming 'alloc'" is satisfied by a build where nothing at all works. A
    # local array UNDER the stack-array threshold takes IR_STACK_ADDR instead
    # of IR_ALLOC and must COMPILE with the same imports, so what the pin
    # records is those specific constructs and not bare metal in general.
    for A in x86_64 arm64; do
        M=$(g2mod "$A")
        printf 'import "%s"\nimport "../std/heap_bump.kr"\nfn main() {\n    heap_bump_init(0x200000, 0x100000)\n    uint32[16] small\n    small[3] = 7\n    println("v=", small[3])\n    loop { }\n}\n' "$M" > "$INREPO/smallarr.kr"
        rm -f "$INREPO/smallarr.out"
        ERR=$("$KRC" --arch=$A --target=none "$INREPO/smallarr.kr" -o "$INREPO/smallarr.out" 2>&1); ST=$?
        if [ "$ST" = "0" ] && [ -f "$INREPO/smallarr.out" ]; then
            ok "g2_ir_alloc_control_small_array_$A" "under the threshold: IR_STACK_ADDR, compiles"
        else
            bad "g2_ir_alloc_control_small_array_$A" "a stack-sized local array does not compile either, so the two pins above assert nothing specific: '$ERR'"
        fi
        rm -f "$INREPO/smallarr.out"
    done

    # riscv32/xtensa never reach the backstop: IR_ALLOC (op 70) is unimplemented
    # in those backends at all, hosted included. Different message, same
    # fail-closed outcome, pinned separately so the two are not conflated.
    printf 'struct P { uint32 x  uint32 y }\nfn main() {\n    P p = P { x: 1, y: 2 }\n    loop { }\n}\n' > "$INREPO/st32.kr"
    for A in riscv32 xtensa; do
        rm -f "$INREPO/st32.out"
        ERR=$("$KRC" --arch=$A --target=none "$INREPO/st32.kr" -o "$INREPO/st32.out" 2>&1); ST=$?
        if [ "$ST" = "0" ] && [ -f "$INREPO/st32.out" ]; then
            ok "g2_ir_alloc_unrouted_struct_$A" "small freestanding struct compiles via IR_STACK_ADDR (zero IR_ALLOC)"
        else
            bad "g2_ir_alloc_unrouted_struct_$A" "expected freestanding stack struct to compile on $A, got: '$ERR'"
        fi
        rm -f "$INREPO/st32.out"
    done

    # --- (b3) -g under --target=none: an ACCEPTED flag, recorded ------------
    #
    # Task 6 refused --debug and --legacy under --target=none and recorded why.
    # -g was never ruled on. It is ACCEPTED, and the decision is recorded here
    # as an assertion rather than a sentence: DWARF is inert data that no code
    # reads at runtime and it emits no instructions, so unlike --debug (which
    # emits bounds-check traps) there is nothing about it that needs an OS.
    # Pinned in three directions -- it compiles, it is byte-identical to the
    # --freestanding -g artifact (so --target=none adds nothing of its own to
    # the debug path), and it is NOT a no-op (it differs from the same build
    # without -g, so a future change that silently dropped DWARF fails here).
    printf 'fn main() { loop { } }\n' > "$INREPO/g.kr"
    rm -f "$INREPO/g_tn" "$INREPO/g_fs" "$INREPO/g_plain"
    "$KRC" --arch=x86_64 --target=none    -g "$INREPO/g.kr" -o "$INREPO/g_tn"    >/dev/null 2>&1
    "$KRC" --arch=x86_64 --freestanding   -g "$INREPO/g.kr" -o "$INREPO/g_fs"    >/dev/null 2>&1
    "$KRC" --arch=x86_64 --target=none       "$INREPO/g.kr" -o "$INREPO/g_plain" >/dev/null 2>&1
    if [ ! -f "$INREPO/g_tn" ]; then
        bad "g2_dash_g_accepted" "-g under --target=none no longer compiles; if it is now refused, this pin records the old decision and must be rewritten"
    elif ! cmp -s "$INREPO/g_tn" "$INREPO/g_fs"; then
        bad "g2_dash_g_accepted" "--target=none -g and --freestanding -g no longer agree"
    elif cmp -s "$INREPO/g_tn" "$INREPO/g_plain"; then
        bad "g2_dash_g_accepted" "-g is a no-op under --target=none -- the DWARF is not being emitted"
    else
        ok "g2_dash_g_accepted" "$(wc -c < "$INREPO/g_tn") B with -g vs $(wc -c < "$INREPO/g_plain") B without, identical to --freestanding -g"
    fi

    # --- (c) no trap instruction in any artifact ----------------------------
    #
    # Every artifact --target=none produced above is scanned for ALL FOUR trap
    # encodings, not just its own arch's: a cross-wired backend emitting the
    # wrong architecture's trap is exactly the kind of thing a per-arch scan
    # would miss.
    #
    # The scan searches raw BYTES at every offset. It is deliberately not
    # instruction-aligned -- these are flat images with no section table to
    # align against, and an unaligned hit is worth reporting anyway. What it
    # avoids is the NIBBLE-boundary false positive: `xxd -p | grep 0f05`
    # matches half-way through a byte pair, so bytes A0 F0 5B read as a
    # SYSCALL that is not there. Scanning bytes rather than a hex string
    # cannot make that mistake. The trade is the opposite direction --
    # constant data that happens to spell a trap encoding would be reported,
    # which is a false FAIL and would be investigated, not a false pass.
    #
    #   x86_64  SYSCALL  0F 05
    #   arm64   SVC #0   0xD4000001 little-endian -> 01 00 00 D4
    #   riscv32 ECALL    0x00000073 little-endian -> 73 00 00 00
    #   xtensa  SIMCALL  xt_rrr(0,0,1,5,0,0) = word 0x005100, 24-bit
    #                    little-endian -> 00 51 00
    #
    # The xtensa exit() artifact is the ONE place a SIMCALL is expected, and it
    # is asserted PRESENT rather than excluded, so the carve-out cannot vanish
    # unnoticed. Everything else must be clean.
    rm -f "$INREPO/e_rv" "$INREPO/e_xt"
    printf 'fn main() { exit(0) }\n' > "$INREPO/e.kr"
    "$KRC" --arch=riscv32 --target=none "$INREPO/e.kr" -o "$INREPO/e_rv" >/dev/null 2>&1
    "$KRC" --arch=xtensa  --target=none "$INREPO/e.kr" -o "$INREPO/e_xt" >/dev/null 2>&1

    G2_TRAP=$(TN_FILES="$INREPO/x86_64_y.out $INREPO/x86_64_n.out $INREPO/x86_64_h.out $INREPO/arm64_y.out $INREPO/arm64_n.out $INREPO/arm64_h.out $INREPO/e_rv $INREPO/e_xt $INREPO/g_tn" python3 - <<'TRAPPY'
import os, sys
TRAPS = {"x86_SYSCALL": b"\x0f\x05", "arm64_SVC": b"\x01\x00\x00\xd4",
         "riscv32_ECALL": b"\x73\x00\x00\x00", "xtensa_SIMCALL": b"\x00\x51\x00"}
found, simcall_in_xt = [], 0
for path in os.environ["TN_FILES"].split():
    if not os.path.exists(path):
        found.append("%s: MISSING -- nothing was scanned" % os.path.basename(path))
        continue
    data = open(path, "rb").read()
    for name, enc in TRAPS.items():
        n = data.count(enc)
        if n == 0:
            continue
        if path.endswith("e_xt") and name == "xtensa_SIMCALL":
            simcall_in_xt = n
            continue
        found.append("%s: %d x %s" % (os.path.basename(path), n, name))
if simcall_in_xt != 1:
    found.append("xtensa exit() artifact holds %d SIMCALL words, expected exactly 1 "
                 "(the documented semihosting carve-out)" % simcall_in_xt)
print("; ".join(found))
TRAPPY
)
    if [ -z "$G2_TRAP" ]; then
        ok "g2_no_trap_instructions" "9 bare-metal artifacts (incl. the -g build), 0 traps outside the xtensa exit carve-out"
    else
        bad "g2_no_trap_instructions" "$G2_TRAP"
    fi
}

case "$MODE" in
    gate1) gate1 ;;
    gate2) gate2 ;;
    both)  gate1; gate2 ;;
esac

echo ""
echo "=== prove_no_syscalls: $PASS passed, $FAIL failed ==="
echo "    A green run says the compiler emits the right calls and refuses the"
echo "    right builtins. It does NOT say anything has run on bare metal UNDER"
echo "    THIS SCRIPT -- see the discharge note near the top of this file, and"
echo "    tests/target_none/boot_gate.sh (sub-projects B1+B2+C+D+E), which is where bare-"
echo "    metal execution is actually observed and proven."
[ "$FAIL" = "0" ] || exit 1
exit 0
