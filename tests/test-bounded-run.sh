#!/usr/bin/env bash
# A subprocess bound that only exists where GNU coreutils does is not a bound.
#
# quality-gate and typecheck both wrapped their toolchain in `$TIMEOUT_CMD`,
# resolved from gtimeout → timeout → "". macOS ships neither (verified: `command
# -v timeout gtimeout` is empty on a stock Mac), and neither does Git Bash — so
# on two of the three supported platforms the wrapper expanded to nothing and
# eslint/prettier/ruff/tsc ran with no limit at all. The source read as protected
# the whole time.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== Bounded Run Tests ==="

# shellcheck source=hooks/lib-bounded-run.sh
. "$REPO_DIR/hooks/lib-bounded-run.sh"

begin_test "a fast command returns its own exit status"
sc_bounded_run 5 true && RC=0 || RC=$?
[ "$RC" -eq 0 ] && pass || fail "expected 0, got $RC"

begin_test "a failing command's status is passed through, not swallowed"
sc_bounded_run 5 sh -c 'exit 7' && RC=0 || RC=$?
[ "$RC" -eq 7 ] && pass || fail "expected 7, got $RC"

begin_test "stdout is passed through so a call site can capture it"
OUT=$(sc_bounded_run 5 printf 'hello')
[ "$OUT" = "hello" ] && pass || fail "captured '$OUT'"

begin_test "stderr is passed through"
ERR=$(sc_bounded_run 5 sh -c 'printf oops >&2' 2>&1 >/dev/null)
[ "$ERR" = "oops" ] && pass || fail "captured '$ERR'"

# The reason the fallback backgrounds a killer instead of polling: a
# `while kill -0; do sleep 1; done` loop charges every call up to a full second,
# and quality-gate makes several per edit. This pins that it does not.
begin_test "a fast command adds no polling latency"
# 2026-11-11: re-measured up to 3 times (278ms once under full-suite load). A polling
# loop charges ~1s per call on every attempt; contention rarely lasts three.
for _try in 1 2 3; do
_T0=$(python3 -c 'import time; print(time.time())')
for _ in 1 2 3 4 5; do sc_bounded_run 30 true; done
_T1=$(python3 -c 'import time; print(time.time())')
_PER=$(python3 -c 'import sys; print("%.0f" % ((float(sys.argv[2]) - float(sys.argv[1])) * 1000 / 5))' "$_T0" "$_T1")
_OK=$(python3 -c 'import sys; print("1" if float(sys.argv[1]) < 250 else "0")' "$_PER")
[ "$_OK" = "1" ] && break
done
[ "$_OK" = "1" ] && pass || fail "${_PER}ms per call on 3 attempts — the bound is charging fast commands (polling?)"

begin_test "an overrunning command is killed and reports 124"
_T0=$(python3 -c 'import time; print(time.time())')
sc_bounded_run 1 sleep 20 && RC=0 || RC=$?
_T1=$(python3 -c 'import time; print(time.time())')
_EL=$(python3 -c 'import sys; print("%.1f" % (float(sys.argv[2]) - float(sys.argv[1])))' "$_T0" "$_T1")
_FAST=$(python3 -c 'import sys; print("1" if float(sys.argv[1]) < 8 else "0")' "$_EL")
if [ "$RC" -eq 124 ] && [ "$_FAST" = "1" ]; then
  pass
else
  fail "rc=$RC after ${_EL}s (expected 124 in ~1s)"
fi

# Killing the direct child is NOT enough, and this is the test that proves it:
# the shim below spawns a grandchild that holds the capture pipe, exactly like a
# linter wrapper does. Before the process-group kill, `issues=$(sc_bounded_run 2
# eslint …)` sat for the grandchild's full 20s with a 2s budget — the bound was
# reported as working by every simpler test.
#
# The liveness check uses a marker FILE, never `pgrep`/`pkill` on a command
# pattern: `pkill -f 'sleep 20'` matches any command LINE containing that text,
# which during development killed an unrelated background watcher in another
# session whose loop body was `sleep 20`. A test must not be able to do that.
begin_test "a grandchild holding the pipe is killed too, not just the direct child"
_BD=$(mktemp -d)
printf '#!/bin/sh\n( sleep 20; touch "%s/GRANDCHILD_LIVED" ) &\nwait\n' "$_BD" > "$_BD/wrapper.sh"
chmod +x "$_BD/wrapper.sh"
_T0=$(python3 -c 'import time; print(time.time())')
OUT=$(sc_bounded_run 1 "$_BD/wrapper.sh" 2>&1) || true
_T1=$(python3 -c 'import time; print(time.time())')
_EL=$(python3 -c 'import sys; print("%.1f" % (float(sys.argv[2]) - float(sys.argv[1])))' "$_T0" "$_T1")
_FAST=$(python3 -c 'import sys; print("1" if float(sys.argv[1]) < 8 else "0")' "$_EL")
if [ "$_FAST" != "1" ]; then
  fail "capture blocked ${_EL}s — the grandchild still held the pipe"
else
  sleep 1
  [ -f "$_BD/GRANDCHILD_LIVED" ] && fail "grandchild outlived the bound" || pass
fi
rm -rf "$_BD"

# --- a bound must not cost the budget on SUCCESS ----------------------------
# The killer subshell used to inherit the caller's stdout. When that stdout is a
# command-substitution pipe — which is how quality-gate calls this,
# issues=$(sc_bounded_run 30 eslint "$f") — bash cannot see EOF until every fd
# holder closes, and killing the subshell leaves its `sleep` orphaned to init,
# still holding the pipe. So a command that exited instantly stalled the capture
# for the ENTIRE budget: 30.2s at budget 30, 5.2s at budget 5.
#
# The existing latency test above called sc_bounded_run DIRECTLY and passed
# throughout, because without a capture there is no pipe to hold. Anything that
# only manifests through $( ) has to be tested through $( ).
begin_test "a captured call returns as soon as the command does, not at the budget"
_T0=$(python3 -c 'import time; print(time.time())')
_OUT=$(sc_bounded_run 20 echo captured-ok)
_T1=$(python3 -c 'import time; print(time.time())')
_EL=$(python3 -c 'import sys; print("%.2f" % (float(sys.argv[2]) - float(sys.argv[1])))' "$_T0" "$_T1")
_FAST=$(python3 -c 'import sys; print("1" if float(sys.argv[1]) < 5 else "0")' "$_EL")
if [ "$_FAST" = "1" ] && [ "$_OUT" = "captured-ok" ]; then
  pass
else
  fail "captured call took ${_EL}s with a 20s budget (out='$_OUT') — the killer is holding the pipe"
fi

begin_test "the same holds when the bound wraps a silent command"
_T0=$(python3 -c 'import time; print(time.time())')
_OUT=$(sc_bounded_run 20 true)
_T1=$(python3 -c 'import time; print(time.time())')
_EL=$(python3 -c 'import sys; print("%.2f" % (float(sys.argv[2]) - float(sys.argv[1])))' "$_T0" "$_T1")
_FAST=$(python3 -c 'import sys; print("1" if float(sys.argv[1]) < 5 else "0")' "$_EL")
[ "$_FAST" = "1" ] && pass || fail "captured silent call took ${_EL}s with a 20s budget"

# --- the timeout verdict must not depend on scheduling ----------------------
# v2.27.11 decided "did the bound fire?" by asking whether the killer subprocess
# was still alive: alive => still sleeping => the command finished on its own.
# That is a race. On a loaded macOS CI runner the killer had already SIGTERMed
# the command and simply had not exited yet, so an overrun was reported as the
# command's own status — rc=143 instead of 124 — and callers cannot tell a
# timeout from a command that happened to be signalled.
#
# It passed 15/15 on an idle laptop even under eight CPU loaders, so a plain
# repetition test would not have caught it and does not protect against its
# return. Instead this INJECTS the losing schedule: a copy of the library whose
# killer lingers after firing. Against the old liveness check that fails every
# time; against the marker it is irrelevant, which is the property being pinned.
begin_test "an overrun still reports 124 when the killer outlives the signal"
_INJ=$(mktemp -d)
# The injection point moved when the killer gained its own redirections; the test
# FAILED LOUDLY rather than passing vacuously, which is the property it was given.
sed 's|kill -TERM "$_cpid" 2>/dev/null ) \\|kill -TERM "$_cpid" 2>/dev/null; sleep 0.3 ) \\|' \
  "$REPO_DIR/hooks/lib-bounded-run.sh" > "$_INJ/lib.sh"
if ! grep -q 'sleep 0.3' "$_INJ/lib.sh"; then
  rm -rf "$_INJ"
  fail "injection point missing — this test no longer exercises the race"
else
  # A fresh shell: the real library is already sourced in this one, and the
  # double-source guard would ignore the injected copy.
  cat > "$_INJ/run.sh" <<'INJEOF'
. "$1/lib.sh"
sc_bounded_run 1 sleep 9 >/dev/null 2>&1
echo $?
INJEOF
  _RC1=$(bash "$_INJ/run.sh" "$_INJ")
  _RC2=$(bash "$_INJ/run.sh" "$_INJ")
  rm -rf "$_INJ"
  if [ "$_RC1" = "124" ] && [ "$_RC2" = "124" ]; then
    pass
  else
    fail "timeout misreported when the killer lingers: got $_RC1, $_RC2 (want 124)"
  fi
fi

# --- which `timeout` is used, and what reaches the command ------------------
# Each row runs in a fresh shell, because the probe result is kept per process.
# _fake_timeout <body> -> a directory holding it as both timeout and gtimeout
_fake_timeout() {
  local d; d=$(mktemp -d)
  printf '#!/bin/sh\n%s\n' "$1" > "$d/timeout"; chmod +x "$d/timeout"; cp "$d/timeout" "$d/gtimeout"
  printf '%s' "$d"
}
# _fresh <bin dir> <script> — the script sees the library as sourced
_fresh() { PATH="$1:/usr/bin:/bin" bash -c 'set -euo pipefail; . "$1"; eval "$2"' _ "$REPO_DIR/hooks/lib-bounded-run.sh" "$2"; }
_BSD=$(_fake_timeout '[ "$1" = --version ] && exit 1
echo "$*" >> "$(dirname "$0")/log"
shift; exec "$@"')
_WIN=$(_fake_timeout 'echo "ERROR: Invalid syntax." >&2; exit 1')

begin_test "a timeout without --version that runs commands is used, and probed once"
OUT=$(_fresh "$_BSD" 'for i in 1 2 3; do sc_bounded_run 9 echo x; done' 2>&1) || true
LOG=$(tr '\n' '|' < "$_BSD/log" 2>/dev/null) || true
[ "$LOG" = "5 true|9 echo x|9 echo x|9 echo x|" ] && pass || fail "calls [$LOG] out [$OUT]"

begin_test "stdin reaches the command under a real timeout"
OUT=$(_fresh "$_BSD" 'printf hi | sc_bounded_run 5 cat') || true
[ "$OUT" = "hi" ] && pass || fail "got '$OUT'"

begin_test "stdin reaches the command in the shell fallback"
OUT=$(_fresh "$_WIN" 'printf hi | sc_bounded_run 5 cat') || true
[ "$OUT" = "hi" ] && pass || fail "got '$OUT'"
rm -rf "$_BSD" "$_WIN"

# --- the hooks that had the empty fallback ----------------------------------
begin_test "no hook resolves its timeout wrapper to an empty string"
BAD=""
for f in "$REPO_DIR"/hooks/*.sh; do
  grep -qE '^\s*(TIMEOUT_CMD|_TIMEOUT)=""' "$f" && BAD="$BAD $(basename "$f")"
done
[ -z "$BAD" ] && pass || fail "timeout wrapper expands to nothing (no bound on macOS/Git Bash):$BAD"

begin_test "quality-gate and typecheck bound their toolchain through the lib"
MISSING=""
for h in quality-gate typecheck; do
  grep -q 'sc_bounded_run' "$REPO_DIR/hooks/$h.sh" || MISSING="$MISSING $h"
  grep -q 'lib-bounded-run.sh' "$REPO_DIR/hooks/$h.sh" || MISSING="$MISSING $h(unsourced)"
done
[ -z "$MISSING" ] && pass || fail "not bounded:$MISSING"

begin_test "quality-gate still runs and stays silent on a clean file"
TD=$(mktemp -d)
printf 'x = 1\n' > "$TD/clean.py"
OUT=$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$TD/clean.py" \
  | bash "$REPO_DIR/hooks/quality-gate.sh" 2>&1) || true
rm -rf "$TD"
printf '%s' "$OUT" | grep -q 'sc_bounded_run: command not found' \
  && fail "the lib is not reaching the linter call sites: $OUT" || pass

report
