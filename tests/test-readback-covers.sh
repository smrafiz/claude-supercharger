#!/usr/bin/env bash
# readback covers file: project-config.sh writes ~/.claude/readback-covers/<sid> listing
# the guards still active for the project; sc-toggle empties it. Isolated HOME + state.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
PC="$REPO_DIR/hooks/project-config.sh"
ALL=$'test-integrity-guard\ntest-mask-guard\nclaim-evidence-gate\nfailure-tracker'

echo "=== Readback Covers Tests ==="

# fresh HOME with all four guards registered; P = project dir (READBACK.md unless arg 0)
_setup() {
  setup_test_home
  export SUPERCHARGER_STATE="$HOME/state"; mkdir -p "$SUPERCHARGER_STATE/scope"
  unset CLAUDE_PLUGIN_ROOT CLAUDE_PLUGIN_DATA SUPERCHARGER_PROFILE CLAUDE_CODE_SESSION_ID CLAUDE_CONFIG_DIR
  unset SUPERCHARGER_TEST_INTEGRITY_GUARD SUPERCHARGER_TEST_MASK_GUARD SUPERCHARGER_CLAIM_EVIDENCE_GATE SUPERCHARGER_CLAIM_READBACK_ARM
  python3 - <<'PY'
import json, os
h = os.environ["HOME"]
names = ["test-integrity-guard", "test-mask-guard", "claim-evidence-gate", "failure-tracker"]
s = {"hooks": {"PreToolUse": [{"hooks": [{"type": "command",
     "command": "bash %s/.claude/supercharger/hooks/%s.sh #supercharger" % (h, n)}]} for n in names]}}
json.dump(s, open(h + "/.claude/settings.json", "w"), indent=2)
PY
  P="$HOME/proj"; mkdir -p "$P"; : > "$P/READBACK.md"
  export CLAUDE_PROJECT_DIR="$P"
}
# run SID [TRANSCRIPT_ID]
_run() {
  local tp=""; [ -n "${2:-}" ] && tp="$HOME/$2.jsonl"
  printf '{"session_id":"%s","cwd":"%s","transcript_path":"%s"}' "$1" "$P" "$tp" | bash "$PC" >/dev/null 2>&1
}
_covers() { cat "$HOME/.claude/readback-covers/$1" 2>/dev/null; }

begin_test "all four active -> all four listed"
_setup; _run s1
[ "$(_covers s1)" = "$ALL" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "no READBACK.md -> no covers dir"
_setup; rm "$P/READBACK.md"; _run s1
[ ! -e "$HOME/.claude/readback-covers" ] && pass || fail "dir exists"; teardown_test_home

begin_test "env toggles drop only their guard"
_setup; SUPERCHARGER_TEST_MASK_GUARD=0 SUPERCHARGER_CLAIM_EVIDENCE_GATE=0 _run s1
[ "$(_covers s1)" = $'test-integrity-guard\nfailure-tracker' ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "READBACK_ARM=0 drops claim-evidence-gate"
_setup; SUPERCHARGER_CLAIM_READBACK_ARM=0 _run s1
[ "$(_covers s1)" = $'test-integrity-guard\ntest-mask-guard\nfailure-tracker' ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test ".supercharger.json disableHooks drops that guard (not claim-evidence-gate's env-only path)"
_setup; echo '{"disableHooks":["failure-tracker","test-integrity-guard"]}' > "$P/.supercharger.json"; _run s1
[ "$(_covers s1)" = $'test-mask-guard\nclaim-evidence-gate' ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "CRLF disabled-hooks file (python text-mode write on Windows) still drops every listed guard"
_setup; : > "$P/.supercharger.json"; _run s1   # seeds scope key
. "$REPO_DIR/hooks/lib-paths.sh"; sc_project_key "$P"
printf 'failure-tracker\r\ntest-integrity-guard\r\n' > "$SUPERCHARGER_STATE/scope/.disabled-hooks-$SC_PROJECT_KEY"
_run s1
[ "$(_covers s1)" = $'test-mask-guard\nclaim-evidence-gate' ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "profile minimal drops failure-tracker"
_setup; echo '{"profile":"minimal"}' > "$P/.supercharger.json"; _run s1
[ "$(_covers s1)" = $'test-integrity-guard\ntest-mask-guard\nclaim-evidence-gate' ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "hook commented out by hook-toggle -> not listed; absent from settings -> not listed"
_setup
sed -i.bak 's|"command": "bash \(.*/test-mask-guard.sh\)|"command": "# bash \1|; /claude-evidence-gate/d' "$HOME/.claude/settings.json"
python3 - <<'PY'
import json, os
p = os.environ["HOME"] + "/.claude/settings.json"; s = json.load(open(p))
s["hooks"]["PreToolUse"] = [e for e in s["hooks"]["PreToolUse"] if "claim-evidence-gate" not in e["hooks"][0]["command"]]
json.dump(s, open(p, "w"), indent=2)
PY
_run s1
[ "$(_covers s1)" = $'test-integrity-guard\nfailure-tracker' ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "plugin runtime counts as registered"
_setup; rm "$HOME/.claude/settings.json"; CLAUDE_PLUGIN_ROOT="$REPO_DIR" _run s1
[ "$(_covers s1)" = "$ALL" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "disableAllHooks -> empty file"
_setup; mkdir -p "$P/.claude"; echo '{"disableAllHooks": true}' > "$P/.claude/settings.local.json"; _run s1
[ -f "$HOME/.claude/readback-covers/s1" ] && [ ! -s "$HOME/.claude/readback-covers/s1" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "sid is sanitised; resume writes payload and transcript ids"
_setup; _run 'a/../b' tid-9
[ -f "$HOME/.claude/readback-covers/ab" ] && [ -f "$HOME/.claude/readback-covers/tid-9" ] \
  && [ "$(ls "$HOME/.claude/readback-covers" | wc -l | tr -d ' ')" = 2 ] && pass || fail "$(ls -A "$HOME/.claude/readback-covers")"; teardown_test_home

begin_test "files older than 7 days are pruned, fresh ones kept"
_setup; mkdir -p "$HOME/.claude/readback-covers"; : > "$HOME/.claude/readback-covers/old"
touch -t 200001010000 "$HOME/.claude/readback-covers/old"; _run s1
[ ! -e "$HOME/.claude/readback-covers/old" ] && [ -f "$HOME/.claude/readback-covers/s1" ] && pass || fail "$(ls -A "$HOME/.claude/readback-covers")"; teardown_test_home

begin_test "/sc off and /sc on empty existing covers files"
_setup; mkdir -p "$HOME/.claude/supercharger/scope" "$HOME/.claude/backups"; _run s1
SUPERCHARGER_STATE="$HOME/.claude/supercharger"
bash "$REPO_DIR/tools/sc-toggle.sh" off >/dev/null 2>&1
a=$([ -f "$HOME/.claude/readback-covers/s1" ] && [ ! -s "$HOME/.claude/readback-covers/s1" ] && echo y)
printf 'x\n' > "$HOME/.claude/readback-covers/s1"
bash "$REPO_DIR/tools/sc-toggle.sh" on >/dev/null 2>&1
b=$([ -f "$HOME/.claude/readback-covers/s1" ] && [ ! -s "$HOME/.claude/readback-covers/s1" ] && echo y)
[ "$a$b" = yy ] && pass || fail "off=[$a] on=[$b]"; teardown_test_home

# C6: readback-off flag dir. Any non-dot entry => covers file written empty.
_flag() { mkdir -p "$HOME/.claude/readback-off"; : > "$HOME/.claude/readback-off/$1"; }
_isempty() { [ -f "$HOME/.claude/readback-covers/$1" ] && [ -z "$(_covers "$1")" ]; }

begin_test "F1: flag file 'global' -> covers file exists and is empty"
_setup; _flag global; _run s1
_isempty s1 && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F1b: no flag -> all; flag added, next run -> empty (stale list overwritten)"
_setup; _run s1; a="$(_covers s1)"; _flag global; _run s1
[ "$a" = "$ALL" ] && _isempty s1 && pass || fail "a=[$a] b=[$(_covers s1)]"; teardown_test_home

begin_test "F3: no readback-off dir -> all"
_setup; _run s1
[ "$(_covers s1)" = "$ALL" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F4: empty readback-off dir -> all"
_setup; mkdir -p "$HOME/.claude/readback-off"; _run s1
[ "$(_covers s1)" = "$ALL" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F5: only dot names (.tmp.abc123, .DS_Store) -> all"
_setup; _flag .tmp.abc123; _flag .DS_Store; _run s1
[ "$(_covers s1)" = "$ALL" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F6: entry named 'a b*' -> empty"
_setup; _flag 'a b*'; _run s1
_isempty s1 && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F7: dangling symlink p-1 -> /nonexistent -> empty"
_setup; mkdir -p "$HOME/.claude/readback-off"; ln -s /nonexistent "$HOME/.claude/readback-off/p-1" 2>/dev/null; _run s1
# Git Bash without symlink rights makes no real link (the entry is absent or a copy): nothing to test there.
if [ ! -L "$HOME/.claude/readback-off/p-1" ]; then pass
else _isempty s1 && pass || fail "got [$(_covers s1)]"; fi; teardown_test_home

begin_test "F8: subdirectory entry -> empty"
_setup; mkdir -p "$HOME/.claude/readback-off/sub"; _run s1
_isempty s1 && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F9: CLAUDE_CONFIG_DIR flag counts, ~/.claude flag absent -> empty"
_setup; mkdir -p "$HOME/cfg/readback-off"; : > "$HOME/cfg/readback-off/global"; CLAUDE_CONFIG_DIR="$HOME/cfg" _run s1
_isempty s1 && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F10: CLAUDE_CONFIG_DIR set, flag only under ~/.claude -> all"
_setup; mkdir -p "$HOME/cfg"; _flag global; CLAUDE_CONFIG_DIR="$HOME/cfg" _run s1
[ "$(_covers s1)" = "$ALL" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "F11: unreadable readback-off dir (chmod 000) -> all"
_setup; _flag global; chmod 000 "$HOME/.claude/readback-off"
if ls "$HOME/.claude/readback-off" >/dev/null 2>&1; then
  chmod 755 "$HOME/.claude/readback-off"; pass # skipped: dir still readable (root/Windows)
else
  _run s1; r="$(_covers s1)"; chmod 755 "$HOME/.claude/readback-off"
  [ "$r" = "$ALL" ] && pass || fail "got [$r]"
fi
teardown_test_home

# MID-SESSION flag: SessionStart listed the guards; a flag created afterwards must empty the file.
_TBL=$'| Item | Your value | Example |\n|---|---|---|\n| Targeted test | `pytest <file>` | `npm test` |'
_FAILP='{"hook_event_name":"PostToolUseFailure","session_id":"s1","tool_name":"Bash","tool_input":{"command":"pytest x"},"error":"Exit code 1"}'
_ft() { printf '%s' "$_FAILP" | SUPERCHARGER_HOME="$REPO_DIR" bash "$REPO_DIR/hooks/failure-tracker.sh" >/dev/null 2>&1; }
RBH="${READBACK_REPO:-$REPO_DIR/../readback}/hooks"

begin_test "M1: flag created mid-session -> failure-tracker empties the stale covers file"
_setup; printf '%s\n' "$_TBL" > "$P/READBACK.md"; _run s1
[ "$(_covers s1)" = "$ALL" ] || fail "precondition [$(_covers s1)]"
_flag global; _ft; _ft
_isempty s1 && [ -z "$(find "$HOME" -name '.readback-fails-*' 2>/dev/null)" ] && pass || fail "got [$(_covers s1)] ledger [$(find "$HOME" -name '.readback-fails-*' 2>/dev/null)]"; teardown_test_home

begin_test "M2: flag created mid-session -> claim-evidence-gate empties the stale covers file"
_setup; _run s1; _flag global; : > "$HOME/t.jsonl"
printf '{"session_id":"s1","transcript_path":"%s/t.jsonl"}' "$HOME" | bash "$REPO_DIR/hooks/claim-evidence-gate.sh" >/dev/null 2>&1
_isempty s1 && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "M3: no flag -> covers file untouched by both hooks"
_setup; printf '%s\n' "$_TBL" > "$P/READBACK.md"; _run s1; _ft; : > "$HOME/t.jsonl"
printf '{"session_id":"s1","transcript_path":"%s/t.jsonl"}' "$HOME" | bash "$REPO_DIR/hooks/claim-evidence-gate.sh" >/dev/null 2>&1
[ "$(_covers s1)" = "$ALL" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "M4: unsafe session id is sanitised, never a path"
_setup; _run s1; _flag global
printf '{"hook_event_name":"PostToolUseFailure","session_id":"../../evil","tool_name":"Bash","tool_input":{"command":"pytest x"}}' | SUPERCHARGER_HOME="$REPO_DIR" bash "$REPO_DIR/hooks/failure-tracker.sh" >/dev/null 2>&1
[ "$(_covers s1)" = "$ALL" ] && [ ! -e "$HOME/.claude/evil" ] && [ ! -e "$HOME/evil" ] && [ ! -e "$HOME/.claude/readback-covers/evil" ] && pass || fail "got [$(_covers s1)]"; teardown_test_home

begin_test "M5: after the flag, readback's gate-count x2 nudges (no stale stand-down)"
if [ -f "$RBH/gate-count.sh" ]; then
  _setup; printf '%s\n' "$_TBL" > "$P/READBACK.md"; _run s1; _flag global; _ft
  rbk() { printf '%s' "$_FAILP" | CLAUDE_PROJECT_DIR="$P" CLAUDE_PLUGIN_DATA="$HOME/rbdata" bash "$RBH/gate-count.sh" 2>/dev/null; }
  a=$(rbk); b=$(rbk)
  case "$a$b" in *"failed 2 times"*) pass ;; *) fail "got [$a$b]" ;; esac
  teardown_test_home
else pass; fi

begin_test "H1: HOME and CLAUDE_CONFIG_DIR unset -> failure-tracker rc 0, generic ledger still nudges on run 3"
_setup; _hs="$HOME/st"; mkdir -p "$_hs"
_h1() { printf '%s' '{"hook_event_name":"PostToolUse","session_id":"h1","tool_name":"Bash","tool_input":{"command":"nosuchcmd_zz"},"tool_response":{"stdout":"","stderr":"bash: nosuchcmd_zz: command not found"}}' \
  | env -u HOME -u CLAUDE_CONFIG_DIR SUPERCHARGER_STATE="$_hs" SUPERCHARGER_HOME="$REPO_DIR" CLAUDE_PROJECT_DIR="$P" bash "$REPO_DIR/hooks/failure-tracker.sh" 2>/dev/null; }
o1=$(_h1); r1=$?; o2=$(_h1); o3=$(_h1); r3=$?
[ "$r1" = 0 ] && [ "$r3" = 0 ] && [ -z "$o1$o2" ] && [ -n "$o3" ] && pass || fail "r1=$r1 r3=$r3 o3=[$o3]"; teardown_test_home

begin_test "H2: HOME unset, flag under CLAUDE_CONFIG_DIR -> failure-tracker rc 0 (covers clear skipped)"
_setup; mkdir -p "$HOME/cfg/readback-off"; : > "$HOME/cfg/readback-off/global"; : > "$HOME/t.jsonl"
printf '%s' "$_FAILP" | env -u HOME CLAUDE_CONFIG_DIR="$HOME/cfg" SUPERCHARGER_STATE="$HOME/st" SUPERCHARGER_HOME="$REPO_DIR" CLAUDE_PROJECT_DIR="$P" bash "$REPO_DIR/hooks/failure-tracker.sh" >/dev/null 2>&1; r1=$?
[ "$r1" = 0 ] && pass || fail "r1=$r1"; teardown_test_home

begin_test "syntax: bash -n lib-readback-covers.sh"
bash -n "$REPO_DIR/hooks/lib-readback-covers.sh" && pass || fail "syntax"

report
