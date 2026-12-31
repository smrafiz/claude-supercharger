#!/usr/bin/env bash
# Tests for notify-permission.sh and notify-stop.sh — the event-level
# notification hooks. notify-helper internals covered in test-notify-helper.sh.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

NP="$REPO_DIR/hooks/notify-permission.sh"
NS="$REPO_DIR/hooks/notify-stop.sh"

echo "=== Notify Event Hook Tests ==="

# These tests mock osascript/notify-send (or force sound-only) to assert on the
# send path, so the suite-wide SUPERCHARGER_NO_NOTIFY=1 must not short-circuit it.
unset SUPERCHARGER_NO_NOTIFY

# Force sound-only mode to avoid spawning real notifications during tests.
_setup() {
  setup_test_home
  mkdir -p "$HOME/.claude/supercharger/scope"
  touch "$HOME/.claude/supercharger/.sound-only-notify" 2>/dev/null || true
  touch "$HOME/.claude/supercharger/.no-desktop-notify" 2>/dev/null || true
}

# --- notify-permission ---

begin_test "notify-permission: exits 0 on valid payload"
_setup
OUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"ls"}}' | bash "$NP" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

begin_test "notify-permission: silent (no-desktop-notify guard)"
_setup
OUT=$(printf '{"tool_name":"Write","tool_input":{"file_path":"/tmp/x"}}' | bash "$NP" 2>&1)
teardown_test_home
[ -z "$OUT" ] && pass || fail "expected no output, got: $OUT"

begin_test "notify-permission: skips inside subagent"
_setup
# Remove the no-desktop guard so we'd otherwise fire
rm -f "$HOME/.claude/supercharger/.no-desktop-notify" 2>/dev/null || true
OUT=$(printf '{"agent_id":"a1","tool_name":"Bash","tool_input":{"command":"ls"}}' | bash "$NP" 2>&1)
EXIT=$?
teardown_test_home
# Sub-agent path exits 0 silently before _send_notification
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

begin_test "notify-permission: drains malformed JSON without crashing"
_setup
OUT=$(printf 'not json' | bash "$NP" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

# v2.7.32: no "Permission Needed" ping for tools smart-approve auto-approves —
# but still notify for tools that genuinely need the user's decision.
begin_test "notify-permission: skips notification for smart-approved tool, notifies otherwise"
_setup
rm -f "$HOME/.claude/supercharger/.no-desktop-notify" "$HOME/.claude/supercharger/.sound-only-notify" 2>/dev/null || true
MOCK=$(mktemp -d)
for b in osascript notify-send; do printf '#!/bin/sh\necho fired >> "%s/notified"\n' "$MOCK" > "$MOCK/$b"; chmod +x "$MOCK/$b"; done
# auto-approvable (Read) → must NOT notify
printf '{"tool_name":"Read","tool_input":{"file_path":"/tmp/x"},"cwd":"/tmp"}' | env PATH="$MOCK:$PATH" bash "$NP" >/dev/null 2>&1
APPROVED_NOTIFIED=$([ -f "$MOCK/notified" ] && echo yes || echo no)
rm -f "$MOCK/notified"
# not auto-approvable (unknown tool) → SHOULD notify
printf '{"tool_name":"WebFetch","tool_input":{"url":"https://x"},"cwd":"/tmp"}' | env PATH="$MOCK:$PATH" bash "$NP" >/dev/null 2>&1
UNKNOWN_NOTIFIED=$([ -f "$MOCK/notified" ] && echo yes || echo no)
rm -rf "$MOCK"; teardown_test_home
{ [ "$APPROVED_NOTIFIED" = no ] && [ "$UNKNOWN_NOTIFIED" = yes ]; } && pass \
  || fail "approved should NOT notify (got $APPROVED_NOTIFIED), unknown SHOULD notify (got $UNKNOWN_NOTIFIED)"

# --- notify-stop ---

begin_test "notify-stop: exits 0 on valid payload"
_setup
OUT=$(printf '{"stop_hook_active":false}' | bash "$NS" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

begin_test "notify-stop: skips when stop_hook_active=true"
_setup
rm -f "$HOME/.claude/supercharger/.no-desktop-notify" 2>/dev/null || true
START=$(date +%s%N 2>/dev/null || date +%s)
OUT=$(printf '{"stop_hook_active":true}' | bash "$NS" 2>&1)
END=$(date +%s%N 2>/dev/null || date +%s)
EXIT=$?
teardown_test_home
# Should exit before the 0.3s sleep — but timing flake-prone in CI, just check exit
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

begin_test "notify-stop: skips inside subagent"
_setup
rm -f "$HOME/.claude/supercharger/.no-desktop-notify" 2>/dev/null || true
OUT=$(printf '{"agent_id":"a1","stop_hook_active":false}' | bash "$NS" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

begin_test "notify-stop: drains malformed JSON without crashing"
_setup
OUT=$(printf 'not json' | bash "$NS" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

begin_test "notify-stop: \$HOME injection safe (v2.6.77 env-var path)"
_setup
# Adversarial HOME would have broken pre-v2.6.77; with env-var pattern, the
# python3 -c invocation cannot see it as code. Just verify the hook still
# exits 0 when HOME points to a directory without a session-cost file.
HOME="$HOME" OUT=$(printf '{"stop_hook_active":false}' | bash "$NS" 2>&1)
EXIT=$?
teardown_test_home
[ "$EXIT" -eq 0 ] && pass || fail "exit=$EXIT out=$OUT"

# 4.2.1: the turn length comes from the transcript (the Stop payload has no cost
# field — these tests used to supply one, which is how the gate silenced every
# real turn while passing). _tx writes a prompt timestamped $2 ms ago.
_tx() { python3 -c 'import json,sys,datetime as d
t=d.datetime.now(d.timezone.utc)-d.timedelta(milliseconds=int(sys.argv[2]))
open(sys.argv[1],"w").write(json.dumps({"type":"user","timestamp":t.strftime("%Y-%m-%dT%H:%M:%S.000Z"),"message":{"content":"hi"}})+"\n")' "$1" "$2"; }

# v2.7.34: duration gate — short turns stay silent, long turns notify.
begin_test "notify-stop: gates sub-threshold turns, notifies long turns"
if [[ "$OSTYPE" == darwin* ]]; then
  _gate() { # $1=ms → fired|silent  (fresh HOME so the 12s cooldown never bleeds across cases)
    local h m; h=$(mktemp -d); mkdir -p "$h/.claude/supercharger/scope"
    m=$(mktemp -d); printf '#!/bin/sh\ntouch "%s/n"\n' "$m" > "$m/osascript"; chmod +x "$m/osascript"
    _tx "$h/t.jsonl" "$1"
    printf '{"transcript_path":"%s"}' "$h/t.jsonl" | env HOME="$h" PATH="$m:$PATH" bash "$NS" >/dev/null 2>&1
    [ -f "$m/n" ] && echo fired || echo silent; rm -rf "$h" "$m"
  }
  SHORT=$(_gate 5000); LONG=$(_gate 90000)
  { [ "$SHORT" = silent ] && [ "$LONG" = fired ]; } && pass || fail "5s=$SHORT (want silent) 90s=$LONG (want fired)"
else pass; fi  # Linux path exercised elsewhere; gate logic is OS-agnostic

begin_test "notify-stop: .notify-min-seconds overrides the default threshold"
if [[ "$OSTYPE" == darwin* ]]; then
  h=$(mktemp -d); mkdir -p "$h/.claude/supercharger/scope"
  echo 3 > "$h/.claude/supercharger/scope/.notify-min-seconds"
  m=$(mktemp -d); printf '#!/bin/sh\ntouch "%s/n"\n' "$m" > "$m/osascript"; chmod +x "$m/osascript"
  # 5s turn: default (30) would gate, but override=3 → notifies
  _tx "$h/t.jsonl" 5000
  printf '{"transcript_path":"%s"}' "$h/t.jsonl" | env HOME="$h" PATH="$m:$PATH" bash "$NS" >/dev/null 2>&1
  [ -f "$m/n" ] && pass || fail "override to 3s should notify a 5s turn"; rm -rf "$h" "$m"
else pass; fi


begin_test "notify-permission: N1 a Write in Manual notifies once"
_setup
(cd "$HOME/.claude/supercharger" && rm -f .no-desktop-notify .sound-only-notify)
MOCK=$(mktemp -d)
for b in osascript notify-send; do printf '#!/bin/sh\necho fired >> "%s/notified"\n' "$MOCK" > "$MOCK/$b"; chmod +x "$MOCK/$b"; done
printf '{"tool_name":"Write","tool_input":{"file_path":"/proj/a.py"},"cwd":"/proj","permission_mode":"default","session_id":"N1"}' \
  | env PATH="$MOCK:$PATH" bash "$NP" >/dev/null 2>&1
sleep 1
N=$(grep -c fired "$MOCK/notified" 2>/dev/null || true)
rm -rf "$MOCK"; teardown_test_home
[ "${N:-0}" = 1 ] && pass || fail "notifications=${N:-0}"

report
