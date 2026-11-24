# tests/helpers/diff_runner.sh -- the leg runners of tests/diff_ir_legacy.sh
# and tests/diff_ir_legacy_stdout.sh (#379). Sourced after qemu_bin.sh.
#
# Each harness builds every case four ways (IR / --legacy x x86_64 / arm64)
# and runs each binary. A leg whose arch is the host's runs directly; the
# other arch runs under its qemu-user (qemu_bin, the one resolver); with no
# qemu for it the leg is SKIP -- counted and printed, never silently agreeing.
# The x86_64 legs used to run directly on every host: on an aarch64 host that
# exec'd an x86_64 ELF, the kernel refused it, execvp fell back to /bin/sh and
# the "result" was a shell syntax error, rc 2.
#
# Every leg runs under `timeout 10` (DIFF_LEG_TIMEOUT); a leg that times out
# reports TIMEOUT, which diverges from any real result. The slowest leg
# measured is 0.012 s (qemu-x86_64 on the Pi).
#
# Test-only inputs, read once here and unset (the suite's S1 rows use them):
#   KR_DIFF__HOST_ARCH   stands in for `uname -m` (x86_64 / aarch64)
#   KR_DIFF__RUNNER_X86  the x86_64 legs' runner: direct, SKIP or a path
#   KR_DIFF__RUNNER_A64  the arm64 legs' runner: direct, SKIP or a path
#   KR_DIFF__ROUTES=1    print `route x86_64 <runner>` and `route arm64
#                        <runner>`, then exit 0 before compiling anything
#   KR_DIFF__ONLY=<case> run that one case and skip every other
DIFF_LEG_TIMEOUT=10
diff_host=${KR_DIFF__HOST_ARCH:-$(uname -m)}
case "$diff_host" in aarch64|arm64) diff_host=arm64 ;; x86_64|amd64) diff_host=x86_64 ;; esac
diff_runner_for() {   # arch -> direct | SKIP | runner path
    if [ "$1" = "$diff_host" ]; then echo direct; return; fi
    if [ "$1" = arm64 ]; then diff_q=$(qemu_bin aarch64); else diff_q=$(qemu_bin x86_64); fi
    echo "${diff_q:-SKIP}"
}
DIFF_RUN_X86=${KR_DIFF__RUNNER_X86:-$(diff_runner_for x86_64)}
DIFF_RUN_A64=${KR_DIFF__RUNNER_A64:-$(diff_runner_for arm64)}
DIFF_ONLY=${KR_DIFF__ONLY:-}
if [ "${KR_DIFF__ROUTES:-}" = 1 ]; then
    echo "route x86_64 $DIFF_RUN_X86"
    echo "route arm64 $DIFF_RUN_A64"
    exit 0
fi
unset KR_DIFF__HOST_ARCH KR_DIFF__RUNNER_X86 KR_DIFF__RUNNER_A64 KR_DIFF__ROUTES KR_DIFF__ONLY
DIFF_SKIPPED=0       # legs skipped
DIFF_ALLSKIP=0       # cases with every leg skipped
diff_why_skipped() {
    diff_w=""
    [ "$DIFF_RUN_X86" = SKIP ] && diff_w="no x86_64 runner on this $diff_host host"
    [ "$DIFF_RUN_A64" = SKIP ] && diff_w="${diff_w:+$diff_w, }no arm64 runner on this $diff_host host"
    echo "${diff_w:-skipped}"
}
# diff_exec ARCH BINARY: run it with ARCH's runner; prints SKIP, or runs it
# (its stdout passes through) and returns its exit status, 124 on timeout.
diff_exec() {
    if [ "$1" = arm64 ]; then diff_r=$DIFF_RUN_A64; else diff_r=$DIFF_RUN_X86; fi
    case "$diff_r" in
        SKIP) return 200 ;;
        direct) timeout "$DIFF_LEG_TIMEOUT" "$2" ;;
        *) timeout "$DIFF_LEG_TIMEOUT" "$diff_r" "$2" ;;
    esac
}
# diff_summary_skips: the shared tail of both summaries.
diff_summary_skips() {
    if [ "$DIFF_SKIPPED" != 0 ]; then echo "$DIFF_SKIPPED legs skipped ($(diff_why_skipped))"; fi
    if [ "$DIFF_ALLSKIP" != 0 ]; then echo "$DIFF_ALLSKIP cases with every leg skipped"; fi
}
# diff_skip_fails: under REQUIRE_FULL_RUN=1 a skipped leg fails the harness.
diff_skip_fails() {
    [ "${REQUIRE_FULL_RUN:-0}" = 1 ] && [ "$DIFF_SKIPPED" != 0 ]
}
