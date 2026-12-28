# Contributing to KernRift

## Prerequisites

- **Bootstrap compiler** — needed only once to go from nothing to a
  working `krc`: `cargo install --git https://github.com/Heniokhos-Systems/KernRift-bootstrap kernriftc`
- After the first build, `krc` compiles itself — no Rust, C, or LLVM
  needed for any subsequent build.

## Build

```sh
make build       # use the existing self-hosted krc2 to recompile the sources
```

`make build` concatenates the `src/*.kr` files (in the order in the
Makefile's `SRCS`) into `build/krc.kr` and self-compiles it to
`build/krc2`. All sources are one compilation unit, so every function is
globally visible across files.

## The pre-PR check: `make check`

Run **`make check`** before submitting anything. It is the CI check (the
merge and release gate is `make gate`, below) and runs every step below,
even after one has failed, then fails naming the steps that did (a red suite
row no longer hides the later gates). A TERM, INT or HUP to `make check` stops
the running step too:

1. **Bootstrap fixed point** — `krc3 == krc4` byte-for-byte (the compiler
   compiles itself to a stable fixed point).
2. **Test suite** — run it as `make test`, never as bare `bash
   tests/run_tests.sh` (which defaults `KRC` to `build/krc3` with no `--arch`
   and reports mass failures on a healthy tree). 5724 tests on this tree.
   Its scratch files live in one private directory under `KR_TEST_TMP`
   (else `TMPDIR`, else `/tmp`), which must be absolute, outside the
   checkout and exec-capable; the suite first checks the free space there
   against `tests/helpers/tmp_headroom_floor.txt` -- a user or group quota
   included where the kernel lets it be read (Linux 5.14+; older kernels and
   hosts without python3 get a warning that the headroom may be overstated) --
   and stops
   if it is short (`KR_TEST_MIN_FREE_GIB` / `KR_TEST_MIN_FREE_INODES` lower
   the floor on a small host).
   Wine rows never use `~/.wine`: each Wine group of the suite runs in a
   private prefix, cloned from one template the run builds with `wineboot`
   (`wine_prefix_new GROUP` at the group's top, outside any row `timeout`,
   since the first call builds the template; `WINEPREFIX="$(wine_prefix_cur
   GROUP)"` on every start; `wine_prefix_done GROUP` at its end, which stops
   the prefix's wineserver and removes it). `tests/helpers/wine/wine` and
   `wineserver` refuse (exit 126) an unset or relative `WINEPREFIX`,
   `~/.wine` or anything under it, and any prefix outside
   `KR_WINE_PREFIX_ROOT`, with no exemption: a caller that only needs
   `--version` passes a prefix path that is never created. The helper turns
   `winemenubuilder` off. The 32-bit scripts export `TMPDIR` into their own
   scratch directory, and the two that start Wine stop their prefix before
   removing it.
3. **IR-vs-legacy differential** — `tests/diff_ir_legacy.sh` and
   `diff_ir_legacy_stdout.sh` compile+run each probe on all four backends
   (IR/legacy × x86_64/arm64; arm64 natively on an arm64 host, else under
   `qemu-aarch64-static` or `qemu-aarch64`) and compare exit codes and
   stdout. Any divergence fails.
4. **Self-host invariants** — `tests/helpers/cap_headroom.sh`: the
   self-compile stays under 80% of the token and AST node caps
   (`KRC_TOKEN_CAP`, `KRC_AST_NODE_CAP`) and under 95% of the caps of the
   release compiler CI bootstraps from (`tests/helpers/token_caps.txt`);
   and the self-compile emits zero spurious used-before-init warnings.
5. **Differential fuzz** — a deterministic-seed run of `tests/fuzz/run.sh`
   plus replay of every recorded regression in `tests/fuzz/regressions/`.

`make test` runs only step 2; `make bootstrap` only step 1.

**Host requirements of the full suite** (what a `make gate` run needs, beyond a C toolchain):
QEMU 8.2 or newer for the xtensa rows (they boot through `tests/helpers/xtensa_boot.sh`; a plain
`qemu-system-xtensa -M lx60 -kernel <elf>` does not boot on QEMU 10.2, its commit 18727804c065);
`qemu-user` (plain names, installed `--no-install-recommends` if foreign-arch binfmt handlers are
unwanted) or `qemu-user-static` (which registers binfmt handlers on install) -- but a full
`REQUIRE_FULL_RUN=1` run on an x86_64 host also needs an enabled qemu-aarch64 binfmt handler (or an
arm64 host): `c1_f244_run_arm64` and `krbo_slices_arm64_runner_matches` run the arm64 kr runner under
qemu, and the runner exec()s an arm64 slice, which only the kernel can run (without the handler
they are skipped, so the gate fails); `qemu-system-riscv`
on Ubuntu 26.04, where it left `qemu-system-misc`; Wine 9 or 10 (both `+unwind` trace formats and
both `RtlCaptureStackBackTrace` counts are known to the rows). The native Windows scripts
(`tests/windows/native_*.sh`) work with any OpenSSH: the post-quantum warning option of 10.2 is
probed, never assumed. Their judge, `tests/windows/native_judge.py`, only judges a log whose
`wine runner:` header says `native`; a native out dir written before that header existed must be
judged by the judge of its own era (`git show <commit>:tests/windows/native_judge.py`).

`make test` reports a skipped row as SKIP, never as a pass, so a partial
toolchain still gives a usable answer. **For merge and release gating run
`make gate`** (`REQUIRE_FULL_RUN=1 make test`; no CI workflow sets it, so a
release is gated by running it by hand on a host with every tool): in that
mode every skip is a FAIL -- a missing tool (wine, qemu, objdump, the
xtensa/riscv toolchains, python3), a precondition the suite cannot satisfy
itself, or a sub-check that did not run -- and the failure names what is
missing, so the gate passes only when every row ran and passed.

### Local merge gates: `make pe-gate` (and `make gate`)

CI may skip rows whose tools its runner lacks (Wine, qemu, LLVM, clang), so a
green CI run does not prove every row ran. Two local gates do:

- **`make pe-gate`** — the gate of the Windows unwind-table work (#143): it
  runs the suite as `make gate` does (`make test` under `REQUIRE_FULL_RUN=1`,
  so any row that cannot run is a FAIL) to `build/pe-gate.log`
  (`PE_GATE_LOG=...` to change it) and then `tests/helpers/require_rows.sh`
  on that log. It passes only when every row of `tests/pe_unwind_rows.lst`
  PASSes exactly once, nothing is skipped, every known red in
  `tests/pe_unwind_known_reds.lst` FAILs exactly once (and nothing else
  fails), and no checker rule was switched off. The
  suite itself reports the known reds as failures, so read the
  `require_rows:` line, not the suite's exit status. It needs Wine,
  qemu-user, python3, clang, lld-link, llvm-dlltool, llvm-readobj,
  llvm-objdump and llvm-mc installed.
- **`make gate`** (`REQUIRE_FULL_RUN=1 make test`, above): it makes any
  skip of a required row a failure across the whole suite. The two are
  complementary: `make gate` refuses skips; `make pe-gate` also pins the
  #143 rows by name and checks the known reds both ways.

## Source structure

All compiler source is in `src/` (one compilation unit; see the Makefile
`SRCS` for the canonical order):

| File | Purpose |
|------|---------|
| `lexer.kr` | Tokenizer |
| `ast.kr` | AST node arena + accessors (32-byte nodes) |
| `parser.kr` | Parser (recursive descent + Pratt expressions) |
| `analysis.kr` | Semantic checks + diagnostics (`diag_*`) |
| `type_check.kr` | Type checker (default-on, fatal) + `let` inference |
| `ir.kr` | IR (not SSA): lowering, optimizer passes, register allocation, x86_64 emit |
| `ir_aarch64.kr` | IR AArch64 emit |
| `codegen.kr` | Legacy direct x86_64 codegen (`--legacy`) |
| `codegen_aarch64.kr` | Legacy direct AArch64 codegen |
| `inliner.kr` | AST-level function inliner |
| `bcj.kr` | BCJ filters for fat-binary slice compression |
| `format_macho.kr` / `format_pe.kr` / `format_archive.kr` / `format_android.kr` | Output container formats (ELF is in the codegen/ir emit) |
| `living.kr` | Living compiler (`lc` mode: patterns, proposals, CI gating) |
| `runtime.kr` | Runtime/startup support |
| `formatter.kr` | `krc fmt` source formatter |
| `runner.kr` | The `kr` `.krbo` fat-binary runner (built separately) |
| `main.kr` | CLI argument parsing + compilation driver |

The default backend is the **IR** path (`ir.kr` + `ir_aarch64.kr`); the
**legacy** direct backend (`codegen*.kr`) is kept as an independent
second implementation and a differential oracle — see the IR vs legacy
harnesses. New language features should land on the IR path.

The standard library is in `std/` (62 modules, 939 functions) — see
[docs/STDLIB.md](docs/STDLIB.md) for the per-function reference, which
currently covers 19 of them.

## Adding a test

Tests live in `tests/run_tests.sh`. The common helpers:

- `run_test "name" 'SOURCE' EXPECTED_EXIT` — compile + run on the default
  (IR) backend, assert the exit code.
- `run_test_legacy "name" 'SOURCE' EXPECTED_EXIT` — same on `--legacy`
  (must appear **after** the `run_test_legacy` definition in the file).
- `run_test_output "name" 'SOURCE' 'EXPECTED_STDOUT' [exit]` — assert
  stdout.
- `diag_span_test "name" 'SOURCE' 'substring'` — assert the program does
  **not** compile and the error contains the substring plus a source
  span and `^` caret.

For a behavior that could differ between backends, also add a case to
`tests/diff_ir_legacy.sh` / `diff_ir_legacy_stdout.sh`.

For a compiler change, `scripts/compiler-identity.sh kr CHECKOUT BASE_COMPILER NEW_COMPILER OUTDIR` builds
the corpus with both compilers and runs, in a sandbox, every program whose bytes differ (`OUTDIR` outside the
checkout; the header lists the outcomes). It is a review aid, not part of the suite.

## Architecture & internals

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the pipeline and
[docs/IR_REFERENCE.md](docs/IR_REFERENCE.md) for the IR, optimizer, and
register allocator (including the "adding an opcode" surface).

## Guidelines

- The compiler must always self-compile to a fixed point — run
  `make check` (or at least `make bootstrap`) before submitting.
- No external dependencies — the compiler stays fully self-contained.
- Keep the IR and legacy backends in agreement (the differential
  harnesses enforce this); prefer adding features to the IR path.
