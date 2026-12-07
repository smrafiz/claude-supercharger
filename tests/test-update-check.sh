#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/update-check.sh"

echo "=== Update Check Tests ==="

# Run a command and return only once every process it spawned has exited, the
# backgrounded fetch included: they all inherit fd 9, the write end of a pipe, and
# `cat` sees EOF only when the last holder exits. A "did not fetch" assertion after
# this cannot pass merely because a wrong fetch had not started yet.
_uc_settled() { { "$@" 9>&1 >/dev/null 2>&1; } | cat >/dev/null; }

begin_test "update-check: respects SUPERCHARGER_NO_UPDATE_CHECK=1"
setup_test_home
mkdir -p "$HOME/.claude/supercharger"
echo "2.6.77" > "$HOME/.claude/supercharger/.version"
OUT=$(SUPERCHARGER_NO_UPDATE_CHECK=1 bash "$HOOK" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && [ -z "$OUT" ] && pass || fail "expected silent exit, exit=$EXIT out=$OUT"

begin_test "update-check: exits 0 with no .version file"
setup_test_home
mkdir -p "$HOME/.claude/supercharger"
OUT=$(bash "$HOOK" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

begin_test "update-check: uses cache when fresh (<6h)"
setup_test_home
mkdir -p "$HOME/.claude/supercharger"
echo "2.6.77" > "$HOME/.claude/supercharger/.version"
echo "2.6.77" > "$HOME/.claude/supercharger/.update-cache"
# Force cache freshness — touch to now
touch "$HOME/.claude/supercharger/.update-cache"
# No network: a python3 shim records any fetch. Counting calls, not wall-clock
# time, so a loaded machine cannot fail this.
mkdir -p "$HOME/shim"
printf '#!/bin/sh\ncase "$*" in *api.github.com*) echo x >> "$HOME/fetches" ;; esac\n' > "$HOME/shim/python3"
chmod +x "$HOME/shim/python3"
_uc3() { SUPERCHARGER_NO_UPDATE_CHECK=0 PATH="$HOME/shim:$PATH" bash "$HOOK" > "$HOME/out" 2>&1; echo $? > "$HOME/rc"; }
_uc_settled _uc3
OUT=$(cat "$HOME/out"); EXIT=$(cat "$HOME/rc")
NF=$(cat "$HOME/fetches" 2>/dev/null | wc -l | tr -d ' ')
teardown_test_home
# Should not fetch — and silent (LOCAL == REMOTE)
[ "$EXIT" -eq 0 ] && [ -z "$OUT" ] && [ "$NF" = 0 ] && pass || fail "exit=$EXIT out=$OUT fetches=$NF"

begin_test "update-check: prints banner when cache shows newer version"
setup_test_home
mkdir -p "$HOME/.claude/supercharger"
echo "2.6.77" > "$HOME/.claude/supercharger/.version"
echo "9.9.9" > "$HOME/.claude/supercharger/.update-cache"
touch "$HOME/.claude/supercharger/.update-cache"
OUT=$(bash "$HOOK" 2>&1)
EXIT=$?
teardown_test_home
# v4.0.34: the notice is a systemMessage payload, not a raw banner — that is
# the only channel a SessionStart hook renders through. Assert the FIELD, not
# the words, so the test fails if it regresses to an echo.
[ "$EXIT" -eq 0 ] && printf '%s' "$OUT" | python3 -c "
import sys, json
d = json.loads(sys.stdin.read())
assert 'Update available' in d['systemMessage'], d
" 2>/dev/null && pass || fail "no systemMessage notice, exit=$EXIT out=$OUT"

# The background fetch must not hold the hook's stdout open: a reader of the
# pipe (Claude Code, or $(...) here) waits for EOF, i.e. for the whole fetch.
# A python3 stub that sleeps 3s stands in for a slow network.
begin_test "update-check: stale path does not hold stdout open during the fetch"
setup_test_home
mkdir -p "$HOME/.claude/supercharger" "$HOME/stubbin"
echo "2.6.77" > "$HOME/.claude/supercharger/.version"
echo "2.6.77" > "$HOME/.claude/supercharger/.update-cache"
touch -t 202001010000 "$HOME/.claude/supercharger/.update-cache" 2>/dev/null
printf '#!/bin/sh\nsleep 3\n' > "$HOME/stubbin/python3"; chmod +x "$HOME/stubbin/python3"
START=$(date +%s)
# No `timeout`: macOS has none, so `timeout 6 bash` exits 127 without running the
# hook and the check passes vacuously. The stub's 3s sleep is the upper bound.
OUT=$(PATH="$HOME/stubbin:$PATH" bash "$HOOK" 2>&1)
END=$(date +%s)
teardown_test_home
# NOTE: Windows runner is slower; the 2s Linux/macOS bound still proves the budget.
_lim=2; case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _lim=10 ;; esac
[ "$((END - START))" -lt "$_lim" ] && pass || fail "reader waited for the background fetch: $((END - START))s"

# --- v4.0.32: the banner must land on STDOUT ---------------------------------
# For the life of this hook the banner went to stderr and was never delivered to
# anyone. The check ran, the network call completed, the cache was written, the
# comparison took the banner branch — and the output went nowhere. Proven on
# 2026-09-07 against a live install: the cache regenerated to 4.0.31 against an
# installed 4.0.30 and the user saw nothing.
#
# Twelve tests above assert the banner is PRODUCED. Every one of them captured
# both streams together, so all twelve passed while the feature did nothing.
# That is the whole lesson: assert the CHANNEL, not just the content.
# [[diagnostic-must-reach-observer]]
_UCS_TD=$(mktemp -d); mkdir -p "$_UCS_TD/state"
printf '4.0.20\n' > "$_UCS_TD/state/.version"
printf '4.0.31\n' > "$_UCS_TD/state/.update-cache"
_ucs() { SUPERCHARGER_STATE="$_UCS_TD/state" SUPERCHARGER_HOME="$REPO_DIR" \
           bash "$REPO_DIR/hooks/update-check.sh" "$@"; }

begin_test "update-check: the notice payload is on STDOUT"
[ -n "$(_ucs 2>/dev/null)" ] && pass || fail "nothing on stdout — the notice is undeliverable"

begin_test "update-check: and NOT on stderr"
# The control. Without it the test above also passes when the banner is on both.
[ -z "$(_ucs 2>&1 1>/dev/null)" ] && pass || fail "still writing to stderr, which SessionStart does not deliver"

begin_test "update-check: no stderr writes remain in the source"
! grep -q '>&2' "$REPO_DIR/hooks/update-check.sh" && pass \
  || fail "a >&2 came back — SessionStart stderr is not delivered"
rm -rf "$_UCS_TD"

begin_test "the /sc-memory-prune nudge is a nudge, not a trace, so it is on stdout"
# Second instance of the same defect, found by auditing siblings rather than
# assuming one. The two "injected ..." lines in that hook stay on stderr on
# purpose — they are traces. A blanket stderr ban would be the wrong fix.
grep -q 'run /sc-memory-prune to archive\."$' "$REPO_DIR/hooks/session-memory-inject.sh" && pass \
  || fail "the memory-prune nudge is back on stderr"

# --- v4.0.33: the banner must be rendered, not merely written ----------------
# v4.0.32 moved it from stderr to stdout and it STILL did not appear. Measured
# 2026-09-07 on a live install (cache 4.0.33 vs installed 4.0.32, so the banner
# branch provably fired): an ASYNC hook's stdout is not rendered in the
# terminal. In the same session, config-scan.sh and project-config.sh — both
# SYNC — rendered as "SessionStart:startup says: ...".
#
# Sync costs nothing here: the cache-hit path is a file read, and the cache-MISS
# path backgrounds its own network call, so the foreground never waits on the
# network.
#
# The earlier reasoning that exonerated `async` was wrong for an instructive
# reason: learn-from-blocks.sh is async and its [BLOCKS] output reaches the
# MODEL. Model-visible is not terminal-visible. [[diagnostic-must-reach-observer]]

begin_test "update-check is NOT registered async — async stdout is never rendered"
grep -q 'update-check.sh|async' "$REPO_DIR/lib/hooks.sh" \
  && fail "registered async again; the banner will print and render nowhere" || pass

begin_test "and the generated hooks.json carries no async flag for it"
python3 - "$REPO_DIR/hooks/hooks.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
for ev,arr in d.get('hooks',{}).items():
    for e in arr:
        for h in e.get('hooks',[]):
            if 'update-check' in str(h.get('command','')) and h.get('async'):
                sys.exit(1)
sys.exit(0)
PY
[ $? -eq 0 ] && pass || fail "hooks.json still marks update-check async"

begin_test "the backgrounded fetch does not try to print a banner"
# Its stdout is orphaned by `} &`, so a print there is unreachable either way.
# Match any notice wording, not one phrase — a re-added banner with different
# words would be just as unreachable and just as invisible.
_UCA=$(sed -n '/^{$/,/^} &$/p' "$REPO_DIR/hooks/update-check.sh" | grep -cE 'systemMessage|Update available|Supercharger update')
[ "$_UCA" = "0" ] && pass || fail "unreachable banner is back inside the backgrounded block"

# --- v4.0.34: use the channel that actually renders --------------------------
# Three releases each fixed the wrong layer: stderr -> stdout (v4.0.32), then
# async -> sync (v4.0.33). Neither rendered, because raw stdout from a
# SessionStart hook is not shown in the terminal AT ALL. The channel that
# produces "SessionStart:startup says: ..." is a `systemMessage` JSON field.
#
# The proof was a clean A/B inside this repo, same event, all along:
#   config-scan.sh:369     systemMessage  -> renders
#   project-config.sh:442  systemMessage  -> renders
#   update-check.sh        echo           -> did not
# Nothing asserted the parity, so nothing caught it.

begin_test "the user-facing notice uses systemMessage, like every hook that renders"
grep -q 'systemMessage' "$REPO_DIR/hooks/update-check.sh" && pass \
  || fail "back to raw stdout, which SessionStart does not render"

begin_test "and it emits ONE valid JSON object, not a JSON-ish string"
# A malformed payload is silently dropped, which looks exactly like the bug
# this whole arc was about.
_UCJ_TD=$(mktemp -d); mkdir -p "$_UCJ_TD/s"
printf '1.0.0\n' > "$_UCJ_TD/s/.version"; printf '9.9.9\n' > "$_UCJ_TD/s/.update-cache"
SUPERCHARGER_STATE="$_UCJ_TD/s" SUPERCHARGER_HOME="$REPO_DIR" \
  bash "$REPO_DIR/hooks/update-check.sh" 2>/dev/null \
  | python3 -c "import sys,json; json.load(sys.stdin)" 2>/dev/null && pass \
  || fail "output is not a single valid JSON object"
rm -rf "$_UCJ_TD"

begin_test "every SessionStart hook that speaks to the USER uses systemMessage"
# Guard the class, not the instance. A hook whose whole job is a user notice
# and which echoes instead will never be seen, and nothing else would say so.
_UCP_BAD=""
for _h in config-scan project-config version-floor-check update-check; do
  grep -q 'systemMessage' "$REPO_DIR/hooks/$_h.sh" || _UCP_BAD="$_UCP_BAD $_h"
done
[ -z "$_UCP_BAD" ] && pass || fail "user-facing SessionStart hooks not on the rendering channel:$_UCP_BAD"

begin_test "the notice tells the reader to run /sc-update, not a shell path"
# The notice is only ever seen INSIDE a Claude Code session, where the slash
# command exists and handles the non-interactive flag itself. A shell path is
# worse advice in the one context the reader is guaranteed to be in.
_UCU_TD=$(mktemp -d); mkdir -p "$_UCU_TD/s"
printf '1.0.0\n' > "$_UCU_TD/s/.version"; printf '9.9.9\n' > "$_UCU_TD/s/.update-cache"
_UCU_MSG=$(SUPERCHARGER_STATE="$_UCU_TD/s" SUPERCHARGER_HOME="$REPO_DIR" \
  bash "$REPO_DIR/hooks/update-check.sh" 2>/dev/null \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['systemMessage'])" 2>/dev/null)
rm -rf "$_UCU_TD"
case "$_UCU_MSG" in
  *"/sc-update"*) pass ;;
  *) fail "notice does not point at /sc-update: $_UCU_MSG" ;;
esac

# Backoff: a failed fetch must not be retried on every session start. A python3
# shim stands in for the network: it counts calls and prints nothing (= a failure).
begin_test "update-check: after a failed fetch, the next session does not retry for 6h"
setup_test_home
mkdir -p "$HOME/.claude/supercharger" "$HOME/shim"
echo "4.3.26" > "$HOME/.claude/supercharger/.version"
cat > "$HOME/shim/python3" <<'SH'
#!/bin/sh
case "$*" in *api.github.com*) echo x >> "$HOME/fetches" ;; esac
SH
chmod +x "$HOME/shim/python3"
# The fetch is backgrounded: poll for its result (up to 10s) rather than sleeping a
# fixed 2s, which a loaded full suite overran. The window is set by mtime, not waited.
_uc() { PATH="$HOME/shim:$PATH" SUPERCHARGER_STATE="$HOME/.claude/supercharger" bash "$HOOK" >/dev/null 2>&1; }
_ucn() { cat "$HOME/fetches" 2>/dev/null | wc -l | tr -d ' '; }
_ucw() { local i=0; while [ "$i" -lt 100 ] && ! eval "$1"; do sleep 0.1; i=$((i+1)); done; }
_ucf="$HOME/.claude/supercharger/.update-check-failed"
_uc; _ucw '[ -f "$_ucf" ]'; N1=$(_ucn)
_uc_settled _uc; N2=$(_ucn)  # negative: wait out the whole process tree, not a fixed 1s
python3 -c 'import os,sys,time; t=time.time()-25200; os.utime(sys.argv[1],(t,t))' "$_ucf"
_uc; _ucw '[ "$(_ucn)" -ge 2 ]'; N3=$(_ucn)
teardown_test_home
{ [ "$N1" = 1 ] && [ "$N2" = 1 ] && [ "$N3" = 2 ]; } && pass \
  || fail "fetches: first=$N1 (want 1), retried-at-once=$N2 (want 1), 7h-after-failure=$N3 (want 2)"

# The lag fix: a release published just after a fetch went unseen for 24h, then
# one more session (the fetch is backgrounded and only the NEXT session rendered).
# A python3 shim stands in for GitHub and answers 9.9.9.
_ucl_setup() {
  setup_test_home
  mkdir -p "$HOME/.claude/supercharger" "$HOME/shim"
  echo "4.4.3" > "$HOME/.claude/supercharger/.version"
  echo "4.4.3" > "$HOME/.claude/supercharger/.update-cache"
  printf '#!/bin/sh\ncase "$*" in *api.github.com*) echo 9.9.9 ;; esac\n' > "$HOME/shim/python3"
  chmod +x "$HOME/shim/python3"
}
_ucl_age() { python3 -c 'import os,sys,time; t=time.time()-float(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$HOME/.claude/supercharger/.update-cache" "$1"; }
_ucl_run() { PATH="$HOME/shim:$PATH" SUPERCHARGER_STATE="$HOME/.claude/supercharger" bash "$HOOK" >/dev/null 2>&1; }
_ucl_got() { _uclf="$1"; _ucw '[ "$(cat "$_uclf" 2>/dev/null)" = 9.9.9 ]'; }  # positive: poll, do not sleep

begin_test "update-check: a 7h-old cache is refetched (TTL is 6h, not 24h)"
_ucl_setup; _ucl_age 25200; _ucl_run; _ucl_got "$HOME/.claude/supercharger/.update-cache"
GOT=$(cat "$HOME/.claude/supercharger/.update-cache")
teardown_test_home
[ "$GOT" = "9.9.9" ] && pass || fail "cache=$GOT, want 9.9.9 (7h-old cache was trusted)"

begin_test "update-check: a 5h-old cache is still trusted"
_ucl_setup; _ucl_age 18000; _uc_settled _ucl_run
GOT=$(cat "$HOME/.claude/supercharger/.update-cache")
teardown_test_home
[ "$GOT" = "4.4.3" ] && pass || fail "cache=$GOT, want 4.4.3 (fetched inside the TTL)"

begin_test "update-check: the fetch that finds a release flags the statusline in the same session"
_ucl_setup; _ucl_age 25200; _ucl_run; _ucl_got "$HOME/.claude/supercharger/scope/.update-available"
GOT=$(cat "$HOME/.claude/supercharger/scope/.update-available" 2>/dev/null)
teardown_test_home
[ "$GOT" = "9.9.9" ] && pass || fail "flag='$GOT', want 9.9.9 (notice waits for the next session)"

report
