# cmd | pipe_has PATTERN -- as `grep -q`, for scripts that set pipefail.
#
# `grep -q` leaves at its first match. A writer that is not done yet is then
# killed by SIGPIPE, pipefail makes that the status of the pipeline, and a test
# reports FAIL for a correct output: `unzip -l x.apk | grep -q lib/x86/...`
# failed 82 times in 2000 on one CPU. Here grep counts, so it reads to the end.
# (Sending its output to /dev/null does not do: GNU grep then stops at the
# first match too.) Takes the options of grep; every script with pipefail must
# use it, and the suite row no_grep_q_under_pipefail looks for the ones that do
# not.
pipe_has() { [ "$(grep -c "$@")" -gt 0 ]; }
