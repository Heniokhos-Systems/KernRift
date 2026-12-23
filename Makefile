# KernRift Self-Hosted Compiler
# Usage:
#   make              - build the compiler
#   make test         - run test suite
#   make test-32bit   - run all 32-bit architecture suites (arm32, x86, riscv32, xtensa)
#   make gate         - run test suite with REQUIRE_FULL_RUN=1 (every skip fails): merge/release gate
#   make install      - install to ~/.local/bin
#   make dist         - create distribution binaries for all platforms
#   make clean        - remove build artifacts
#   make bootstrap    - verify bootstrap (krc3 == krc4)

KERNRIFTC ?= kernriftc
INSTALL_DIR ?= $(HOME)/.local/bin
DIST_DIR = dist

SRCS = src/lexer.kr src/ast.kr src/parser.kr src/codegen.kr \
       src/codegen_aarch64.kr src/ir.kr src/ir_aarch64.kr src/ir_riscv.kr src/codegen_riscv.kr src/ir_xtensa.kr src/codegen_xtensa.kr src/ir_arm32.kr src/codegen_arm32.kr src/ir_x86.kr src/codegen_x86.kr src/format_macho.kr src/format_pe_unwind.kr src/format_pe.kr src/format_arx.kr \
       src/format_archive.kr src/format_android.kr src/format_elf_so.kr src/format_axml.kr src/format_dex.kr src/apk_p256.kr src/format_apk.kr src/bcj.kr src/analysis.kr src/type_check.kr src/inliner.kr src/living.kr \
       std/sha256.kr src/format_espimage.kr \
       src/runtime.kr src/formatter.kr src/x86_len_tables.kr src/main.kr

.PHONY: all build kr-runner test test-32bit gate install dist clean bootstrap check check-test-fake-red check-test-fake-sleep pe-gate apk-gate

all: build kr-runner

# Build from the self-hosted compiler (no Rust needed)
build: build/krc2

# Build the .krbo runner. runner.kr references filter_aarch64_bcj /
# filter_x86_64_bcj from bcj.kr, so the two must be concatenated before
# compile — otherwise the runner builds with unresolved BCJ calls and
# silently corrupts every extracted slice (entry-point bytes get
# clobbered, slice bus-errors at startup).
#
# `kr` is a shell wrapper (packaging/kr.sh) that catches exit 120 from
# kr-bin and runs the slice kr-bin wrote to the wrapper's own per-run file
# ($KR_EXEC_FALLBACK) — needed on Termux/Android where raw execve from app
# data dirs is SELinux-denied. Other hosts hit the wrapper's `exit $status`
# line as a no-op since the runner exec's the slice directly.
kr-runner: build/kr build/kr-bin

build/kr-runner.kr: src/runner.kr src/bcj.kr
	@mkdir -p build
	cat src/runner.kr src/bcj.kr > build/kr-runner.kr

# Host architecture for the native runner. This rule hardcoded --arch=x86_64
# while claiming to build a "host-native" binary, so on an ARM64 host it
# produced an x86_64 binary that could not execute at all. CI's native ARM64
# job surfaced it once the suite started running `kr --version`.
# Every rule that builds, tests or checks the compiler for this machine uses
# it too (#394): build/krc2 (and its dist/ seed), build-import, test's
# krc-test wrapper, check's used-before-init step and bootstrap. Before, they
# all said x86_64, so on an ARM64 host `make build/krc2` replaced the native
# compiler with an x86_64 one. `dist` names each target explicitly.
HOST_UNAME_M := $(shell uname -m)
KR_HOST_ARCH := $(if $(filter aarch64 arm64,$(HOST_UNAME_M)),arm64,x86_64)

build/kr-bin: build/kr-runner.kr build/krc2
	./build/krc2 --arch=$(KR_HOST_ARCH) build/kr-runner.kr -o build/kr-bin
	chmod +x build/kr-bin
	@echo "Built build/kr-bin ($(KR_HOST_ARCH) native runner binary)"

build/kr: packaging/kr.sh
	@mkdir -p build
	cp packaging/kr.sh build/kr
	chmod +x build/kr
	@echo "Built build/kr (shell wrapper for kr-bin)"

# $(SRCS) is main.kr's import list, hand-inlined in dependency order, so
# main.kr's own `import` lines are dead text once concatenated -- and they
# land MID-FILE, past the leading run that import_process() reads. They were
# tolerated only because the parser used to discard a stray top-level `import`
# without a word; it now rejects one, because that silence is what made a
# misplaced import present itself as "undefined function" at the use site.
#
# Dropping them costs nothing: `krc src/main.kr` (imports, no concat) and the
# stripped concat compile to byte-identical output. The anchored pattern
# matches only column-0 `import "`, which in $(SRCS) is exactly main.kr's own
# `import` lines (no count here: it goes stale whenever a source file is
# added) -- an indented or otherwise-shaped import would survive the filter and then
# fail the build loudly, which is the outcome we want.
build/krc.kr: $(SRCS)
	@mkdir -p build
	cat $(SRCS) | grep -v '^import "' > build/krc.kr

# Use the pre-built self-hosted compiler to self-compile
build/krc2: build/krc.kr
	@if [ -f build/krc2 ]; then \
		./build/krc2 --arch=$(KR_HOST_ARCH) build/krc.kr -o build/krc2.new && \
		mv build/krc2.new build/krc2 && chmod +x build/krc2; \
	elif [ -f $(DIST_DIR)/krc-linux-$(KR_HOST_ARCH) ]; then \
		cp $(DIST_DIR)/krc-linux-$(KR_HOST_ARCH) build/krc2 && chmod +x build/krc2 && \
		./build/krc2 --arch=$(KR_HOST_ARCH) build/krc.kr -o build/krc2.new && \
		mv build/krc2.new build/krc2; \
	else \
		echo "No self-hosted compiler found. Bootstrap from Rust:"; \
		echo "  cargo install --git https://github.com/Heniokhos-Systems/KernRift-bootstrap kernriftc"; \
		echo "  $(KERNRIFTC) --emit=hostexe build/krc.kr -o build/krc"; \
		echo "  cp build/krc.kr test_input.kr && ./build/krc && mv a.out build/krc2"; \
		exit 1; \
	fi

# Build using the import system (no cat needed)
build-import: build/krc2
	./build/krc2 --arch=$(KR_HOST_ARCH) src/main.kr -o build/krc-import
	chmod +x build/krc-import

# Run test suite
# How the suite is run (review rounds 9-10):
# - Refused up front if the checkout path or TMPDIR contains whitespace: the
#   suite passes paths unquoted in hundreds of places and does not support
#   it.
# - The compiler wrapper is build/krc-test, inside this checkout (build/ is
#   ignored): no shared /tmp name, nothing to clean up. It is written to
#   build/krc-test.<pid> and renamed into place, and it execs
#   build/krc2 next to it by its own absolute path, so a row that cds
#   elsewhere still finds the compiler.
# - KRC_RAW is build/krc2 itself, by absolute path: the compiler under test
#   with no flags injected, for the rows that pass their own flags (the
#   lexer / import-scanner parity block). Those rows use KRC_RAW, else $KRC
#   when it is a bare compiler binary, and fail when neither is one; they never
#   fall back to a build/ compiler on their own.
# - The suite runs in the background in its own session (setsid, where
#   available), so INT, TERM and HUP reach this recipe's traps at once (a
#   foreground child would defer them until the whole suite ended), and each
#   trap sends TERM to every process in the suite's session -- the running
#   row's children included, even those `timeout` put in a process group of
#   their own (pkill -s; the group and the pid as a fallback) -- and exits
#   130, 143 or 129. The suite's own TERM trap then removes its private
#   TMPDIR and the files its rows name after its pid. The traps read $$! rather
#   than a variable set after `&`, so there is no window where the suite has
#   started but cannot be found.
# - Measured (round 11): Ctrl-C, or INT/TERM/HUP sent to make's process
#   group, ends the run within a second, no suite process left; TERM sent to
#   make alone does the same (make passes TERM on to the recipe); INT or HUP
#   sent to make alone is NOT passed on, so make waits and the suite runs to
#   its end.
# Depends on build/kr-bin because the suite asserts the RUNNER's reported
# version matches the changelog. That check deliberately fails rather than
# skips when the binary is absent, so the binary has to be built here --
# otherwise the check silently never runs, which is the failure mode it exists
# to prevent.
test: build/krc2 build/kr-bin
	@echo "=== Running test suite ==="
	@case "$(CURDIR)" in *[[:space:]]*) echo "error: make test: the checkout path '$(CURDIR)' contains whitespace, which the suite does not support; move the checkout" >&2; exit 2 ;; esac; \
	 t="build/krc-test.$$$$"; \
	 trap 'rm -f "$$t"' EXIT; \
	 trap 'p=$$!; [ -z "$$p" ] || { pkill -TERM -s "$$p" 2>/dev/null; kill -TERM -"$$p" 2>/dev/null; kill -TERM "$$p" 2>/dev/null; }; exit 130' INT; \
	 trap 'p=$$!; [ -z "$$p" ] || { pkill -TERM -s "$$p" 2>/dev/null; kill -TERM -"$$p" 2>/dev/null; kill -TERM "$$p" 2>/dev/null; }; exit 143' TERM; \
	 trap 'p=$$!; [ -z "$$p" ] || { pkill -TERM -s "$$p" 2>/dev/null; kill -TERM -"$$p" 2>/dev/null; kill -TERM "$$p" 2>/dev/null; }; exit 129' HUP; \
	 printf '%s\n' '#!/bin/bash' 'exec "$${0%/*}/krc2" --arch=$(KR_HOST_ARCH) "$$@"' > "$$t" && chmod +x "$$t" && mv -f "$$t" build/krc-test || exit 1; \
	 S=; command -v setsid > /dev/null 2>&1 && S=setsid; \
	 KRC="$(CURDIR)/build/krc-test" KRC_RAW="$(CURDIR)/build/krc2" $$S bash tests/run_tests.sh & \
	 wait $$!; st=$$?; exit $$st

# The local merge gate of #143 (Windows unwind tables): the full suite, run as
# `make gate` runs it (make test under REQUIRE_FULL_RUN=1), to a log, then
# tests/helpers/require_rows.sh on it. CI does not run this, because CI may
# legitimately SKIP rows whose tools it lacks; here any SKIP fails, every
# manifest row must PASS once, and every known red
# (tests/pe_unwind_known_reds.lst) must FAIL once. The suite's
# own exit status counts the known reds as failures, so require_rows.sh alone
# decides. Named pe-gate so that it does not clash with `make gate`
# (REQUIRE_FULL_RUN=1 make test), defined below.
PE_GATE_LOG ?= build/pe-gate.log
pe-gate: build/krc2 build/kr-bin
	@echo "=== #143 gate: test suite -> $(PE_GATE_LOG), then require_rows ==="
	@REQUIRE_FULL_RUN=1 $(MAKE) --no-print-directory test > $(PE_GATE_LOG) 2>&1; tail -1 $(PE_GATE_LOG)
	@bash tests/helpers/require_rows.sh $(PE_GATE_LOG) tests/pe_unwind_rows.lst tests/pe_unwind_known_reds.lst

apk-gate: build/krc2
	@bash tests/test_so_apk.sh ./build/krc2

# Run the 8 dedicated 32-bit suites: arm32, x86, riscv32, negative/stress,
# x86_64-oracle differential + bidirectional C ABI parity, loop-invariant code
# motion (32bit_licm.sh, #490), failed syscalls and negative numbers
# (32bit_errno.sh, #451, #461) and inlined against real calls (32bit_inline.sh).
test-32bit: build/krc2
	@echo "=== Running 32-bit test suites ==="
	@bash tests/arm32/run_arm32_tests.sh ./build/krc2
	@bash tests/x86/run_x86_tests.sh ./build/krc2
	@bash tests/riscv32/run_rv32f_structs_tests.sh ./build/krc2
	@bash tests/32bit_stress_and_negative.sh ./build/krc2
	@bash tests/32bit_differential_parity.sh ./build/krc2
	@bash tests/32bit_licm.sh ./build/krc2
	@bash tests/32bit_errno.sh ./build/krc2
	@bash tests/32bit_inline.sh ./build/krc2
	@echo "=== All 32-bit test suites passed ==="

# Merge and release gate: the suite with REQUIRE_FULL_RUN=1, so a row that
# could not run (no wine, no qemu, ...) is a FAIL naming what is missing,
# not a SKIP. `make test` stays usable on a partial toolchain.
gate:
	@REQUIRE_FULL_RUN=1 $(MAKE) --no-print-directory test

# The pre-PR check: bootstrap fixed point, the suite, both IR-vs-legacy
# differential harnesses (x86_64 + arm64 via qemu), the token/AST cap
# headroom gate, the used-before-init invariant and the differential fuzz.
# It runs the suite as `make test` does, so a row that cannot run is a SKIP;
# for merge and release gating use `make gate`, which makes every skip a FAIL.
#
# EVERY step runs, and check fails at the end naming the steps that failed
# (#373): `test` used to be a prerequisite, so one red suite row (a known red
# included) silently skipped every gate after it. One shell for the whole
# sequence, set +e, each step's status read right after it. `bootstrap` stays
# a prerequisite: without a fixed point the later steps mean nothing.
#
# Each step runs through st(): in the background, in a session of its own
# (setsid, where available, as `test` runs the suite), and waited for. A
# TERM, INT or HUP -- from a terminal, a timeout, a gate harness or a watchdog
# signalling make's pid (make passes it on to this shell) -- interrupts the
# wait at once, and the trap signals the running step's whole process group
# before exiting. A step run in the foreground would instead keep running
# after check is gone, because the shell defers its trap until the foreground
# command ends: with the suite as that step, an orphaned suite holding the
# box's only slot. (`kill -TERM -PGID`, not `kill -TERM -- -PGID`: dash, the
# /bin/sh make uses here, has no `--` in its kill.)
#
# CHECK_TEST_TARGET is an internal hook for the suite's
# make_check_runs_every_step row, which runs check with the check-test-fake-*
# targets below instead of the suite (a suite must not start another suite;
# tests/run_tests.sh also refuses that on its own, KR_SUITE_ACTIVE).
CHECK_TEST_TARGET ?= test
check: build/krc2 bootstrap
	@set +e; failed=; pid=; S=; command -v setsid > /dev/null 2>&1 && S=setsid; \
	 stop() { [ -z "$$pid" ] || kill -TERM -$$pid 2> /dev/null || kill -TERM $$pid 2> /dev/null; exit $$1; }; \
	 trap 'stop 130' INT; trap 'stop 143' TERM; trap 'stop 129' HUP; \
	 st() { n=$$1; shift; $$S "$$@" & pid=$$!; wait $$pid; rc=$$?; pid=; [ $$rc -eq 0 ] || failed="$$failed $$n"; }; \
	 st test $(MAKE) --no-print-directory $(CHECK_TEST_TARGET); \
	 echo "=== IR vs legacy differential (exit codes) ==="; \
	 st diff_ir_legacy env KRC=./build/krc2 bash tests/diff_ir_legacy.sh; \
	 echo "=== IR vs legacy differential (stdout) ==="; \
	 st diff_ir_legacy_stdout env KRC=./build/krc2 bash tests/diff_ir_legacy_stdout.sh; \
	 echo "=== Token/AST cap headroom (fail at 80% of a cap, 95% of the bootstrap pin's) ==="; \
	 st cap_headroom bash tests/helpers/cap_headroom.sh ./build/krc2 build/krc.kr; \
	 echo "=== Self-host warning invariant (no spurious used-before-init) ==="; \
	 st used_before_init sh -c 'n=$$(./build/krc2 --arch=$(KR_HOST_ARCH) build/krc.kr -o /dev/null 2>&1 | grep -c "used before initialization"); echo "used-before-init warnings on self-compile: $$n"; [ "$$n" -eq 0 ] || { echo "FAIL: spurious used-before-init warnings -- a working compiler never reads an uninitialized local"; exit 1; }'; \
	 echo "=== Differential fuzz (deterministic seed, 20 programs + regressions) ==="; \
	 if command -v python3 > /dev/null 2>&1; then \
	     st fuzz env KRC=./build/krc2 FUZZ_COUNT=20 bash tests/fuzz/run.sh; \
	 else echo "  (skipped: python3 not found)"; fi; \
	 if [ -n "$$failed" ]; then echo "check: FAILED steps:$$failed"; exit 1; fi; \
	 echo "=== check: all gates passed ==="

# Internal (make_check_runs_every_step): stand-ins for `test` in check. The
# sleeping one carries CHECK_FAKE_MARKER on its command line, so the row can
# see whether a TERM to make left it running.
check-test-fake-red:
	@echo "check-test-fake-red ran"; exit 1
check-test-fake-sleep:
	@echo "check-test-fake-sleep ran"; sh -c 'sleep 600; :' "$(CHECK_FAKE_MARKER)"

# Verify bootstrap convergence
# One recipe line (#264): a private mktemp -d directory under the test
# scratch root (tests/helpers/test_tmp.sh: KR_TEST_TMP, else TMPDIR, else
# /tmp), removed by the EXIT trap on the PASS and the FAIL path alike. The
# fixed /tmp/krc3_bs names it used collided between two checkouts.
bootstrap: build/krc2
	@echo "=== Bootstrap verification ==="
	@. tests/helpers/test_tmp.sh && R=$$(kr_test_root "$(CURDIR)") && B=$$(mktemp -d "$$R/krc_bs.XXXXXX") || exit 2; trap 'rm -rf "$$B"' EXIT; \
	 cp build/krc.kr "$$B/src.kr"; ./build/krc2 --arch=$(KR_HOST_ARCH) "$$B/src.kr" -o "$$B/krc3" 2>/dev/null; chmod +x "$$B/krc3" 2>/dev/null; \
	 "$$B/krc3" --arch=$(KR_HOST_ARCH) "$$B/src.kr" -o "$$B/krc4" 2>/dev/null; \
	 if [ -s "$$B/krc3" ] && cmp -s "$$B/krc3" "$$B/krc4"; then echo "PASS: fixed point at $$(wc -c < "$$B/krc3") bytes"; else echo "FAIL: krc3 != krc4"; exit 1; fi

# Install to INSTALL_DIR
# Installs `kr` alongside `krc` because the compiler's own default output now
# says "run it with: kr <file>" -- a bare `krc` emits a fat binary, which the
# shell cannot execute, and `kr` is what runs it. Installing only krc left a
# source-built user being told to run a command they did not have.
install: build/krc2 build/kr build/kr-bin
	@mkdir -p $(INSTALL_DIR)
	cp build/krc2 $(INSTALL_DIR)/krc
	chmod +x $(INSTALL_DIR)/krc
	cp build/kr-bin $(INSTALL_DIR)/kr-bin
	chmod +x $(INSTALL_DIR)/kr-bin
	cp build/kr $(INSTALL_DIR)/kr
	chmod +x $(INSTALL_DIR)/kr
	@echo "Installed: $(INSTALL_DIR)/krc"
	@echo "Installed: $(INSTALL_DIR)/kr (fat-binary runner)"
	@echo "Ensure $(INSTALL_DIR) is in your PATH"

# Create distribution binaries
# Build a release artifact and PROVE it was produced.
#
# Every cross-compile here used to end in `2>/dev/null` with an unconditional
# success echo on the next line. A failed build was therefore invisible: the
# error went to /dev/null, make carried on, and the previous run's file was
# still sitting in dist/ to be shipped as though it were fresh. That is how a
# release ends up carrying a stale binary. Errors are now shown, the artifact
# must exist and be non-empty, and dist_build removes the old file FIRST so a
# stale one can never survive a failure.
define dist_build
	@rm -f $(2)
	@$(1) || { echo "FAIL: $(2) — compile error above"; exit 1; }
	@test -s $(2) || { echo "FAIL: $(2) — no artifact produced (or empty)"; exit 1; }
	@echo "  $(notdir $(2))  ($$(stat -c%s $(2)) bytes)"
endef

dist: build/krc2
	@mkdir -p $(DIST_DIR)
	@echo "=== Building distribution ==="
	@# x86_64 Linux ELF, built from source like every other line: build/krc2
	@# is the HOST's compiler (#394), so copying it would ship an arm64
	@# compiler under this name on an ARM64 host. On x86_64 the two are
	@# byte-identical (build/krc2 is the fixed point).
	$(call dist_build,./build/krc2 --arch=x86_64 build/krc.kr -o $(DIST_DIR)/krc-linux-x86_64 && chmod +x $(DIST_DIR)/krc-linux-x86_64,$(DIST_DIR)/krc-linux-x86_64)
	@# ARM64 Linux ELF (cross-compiled). R1 fix landed — IR ARM64 now
	@# handles 9+ arg calls correctly so the previous --legacy override
	@# is no longer needed. Validated natively on Redmi Note 8 Pro.
	$(call dist_build,./build/krc2 --arch=arm64 build/krc.kr -o $(DIST_DIR)/krc-linux-arm64 && chmod +x $(DIST_DIR)/krc-linux-arm64,$(DIST_DIR)/krc-linux-arm64)
	@# Windows PE (cross-compiled)
	$(call dist_build,./build/krc2 --arch=x86_64 --emit=pe build/krc.kr -o $(DIST_DIR)/krc-windows-x86_64.exe,$(DIST_DIR)/krc-windows-x86_64.exe)
	$(call dist_build,./build/krc2 --arch=arm64 --emit=pe build/krc.kr -o $(DIST_DIR)/krc-windows-arm64.exe,$(DIST_DIR)/krc-windows-arm64.exe)
	@# Fat binary (default)
	$(call dist_build,./build/krc2 build/krc.kr -o $(DIST_DIR)/krc.krbo,$(DIST_DIR)/krc.krbo)
	@# Source distribution
	$(call dist_build,cp build/krc.kr $(DIST_DIR)/krc-source.kr,$(DIST_DIR)/krc-source.kr)
	@# License + attribution (Apache 2.0 §4a/§4d — travel with every copy)
	cp LICENSE NOTICE $(DIST_DIR)/
	@echo "  LICENSE + NOTICE"
	@echo ""
	@ls -la $(DIST_DIR)/
	@echo ""
	@echo "=== Distribution complete ==="

# Clean all build artifacts
clean:
	rm -rf build/krc build/krc2 build/krc.kr
	rm -rf $(DIST_DIR)
	rm -f a.out output.elf test_input.kr
	rm -f krc2 krc3 krc4 krc_arm64
	rm -f *.elf *.out
	@echo "Cleaned."
