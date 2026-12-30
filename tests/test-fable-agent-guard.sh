#!/usr/bin/env bash
# Claude Supercharger — Fable agent guard
#
# The user must say "Fable" in a request for a Fable model to run. An Agent call
# that picks one itself (model param, or an agent definition's model: line) is denied.

set -uo pipefail
. "${BASH_SOURCE[0]%/*}/helpers.sh"

REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# Overridable so the suite can point at a missing path: an absent hook counts as fail.
HOOK="${FABLE_GUARD_HOOK:-$REPO_DIR/hooks/fable-agent-guard.sh}"
echo "=== Fable agent guard ==="
setup_test_home

# _run <stdin-json> [VAR=val ...] -> sets OUT and RC (no subshell, or RC is lost)
_run() {
  local in="$1"; shift
  [ -f "$HOOK" ] || { RC=127; OUT="hook missing"; return; }
  OUT=$(printf '%s' "$in" | env "$@" bash "$HOOK" 2>/dev/null); RC=$?
}
_agent() { printf '{"tool_name":"Agent","tool_input":{"model":%s,"prompt":"x"}}' "$1"; }

_expect_deny() {  # $1 = label, $2 = json model literal
  begin_test "deny: model $1"
  _run "$(_agent "$2")"; local o="$OUT"
  if [ "$RC" -eq 2 ] && printf '%s' "$o" | grep -q '"permissionDecision":"deny"' \
     && printf '%s' "$o" | grep -q 'Fable models are blocked in this setup'; then pass
  else fail "rc=$RC out=$o"; fi
}
_expect_allow() {  # $1 = label, $2 = full stdin json, rest = env
  begin_test "allow: $1"
  local label="$1" in="$2"; shift 2
  _run "$in" "$@"; local o="$OUT"
  [ "$RC" -eq 0 ] && [ -z "$o" ] && pass || fail "rc=$RC out=$o"
}

_expect_deny fable '"fable"'
_expect_deny claude-fable-5-2 '"claude-fable-5-2"'
_expect_deny FABLE '"FABLE"'
_expect_deny ' fable[1m] ' '" fable[1m] "'

for m in sonnet opus claude-opus-5-5 haiku; do
  _expect_allow "model $m" "$(_agent "\"$m\"")"
done
_expect_allow "model missing" '{"tool_name":"Agent","tool_input":{"prompt":"x"}}'
_expect_allow "model null" "$(_agent null)"
_expect_allow "tool_input missing" '{"tool_name":"Agent"}'
_expect_allow "malformed JSON" '{not json'
_expect_allow "non-Agent tool mentioning fable" '{"tool_name":"Bash","tool_input":{"command":"echo fable"}}'
_expect_allow "kill switch with model fable" "$(_agent '"fable"')" SUPERCHARGER_FABLE_GUARD=0

# Agent definition lookup (no explicit model).
mkdir -p "$HOME/.claude/agents"
printf -- '---\nname: fab\nmodel: claude-fable-5-2\n---\nbody\n' > "$HOME/.claude/agents/fab.md"
printf -- '---\nname: ok\nmodel: sonnet\n---\nbody\n' > "$HOME/.claude/agents/ok.md"
begin_test "deny: agent definition with model: fable"
_run '{"tool_name":"Agent","tool_input":{"subagent_type":"fab","prompt":"x"}}' "HOME=$HOME"; O="$OUT"
[ "$RC" -eq 2 ] && printf '%s' "$O" | grep -q 'Fable models are blocked' && pass || fail "rc=$RC out=$O"
_expect_allow "agent definition with model: sonnet" '{"tool_name":"Agent","tool_input":{"subagent_type":"ok","prompt":"x"}}' "HOME=$HOME"
_expect_allow "explicit sonnet overrides a fable definition" '{"tool_name":"Agent","tool_input":{"subagent_type":"fab","model":"sonnet"}}' "HOME=$HOME"
_expect_allow "path-shaped subagent_type is never opened" '{"tool_name":"Agent","tool_input":{"subagent_type":"../x/fab"}}' "HOME=$HOME"

# R1 bypasses: a newline in any field must not hide the model.
_expect_deny_raw() {  # $1 = label, $2 = stdin json
  begin_test "deny: $1"
  _run "$2"
  [ "$RC" -eq 2 ] && printf '%s' "$OUT" | grep -q '"permissionDecision":"deny"' && pass || fail "rc=$RC out=$OUT"
}
_expect_deny_raw "newline in subagent_type" '{"tool_name":"Agent","cwd":"/x","tool_input":{"subagent_type":"x\ny","model":"fable"}}'
_expect_deny_raw "newline in cwd" '{"tool_name":"Agent","cwd":"/x\ny","tool_input":{"model":"fable"}}'
_expect_deny_raw "newline inside model" '{"tool_name":"Agent","tool_input":{"model":"opus\nfable"}}'
_expect_deny_raw "leading newline in model" '{"tool_name":"Agent","tool_input":{"model":"\nfable"}}'
_expect_deny_raw "punctuation inside the word" '{"tool_name":"Agent","tool_input":{"model":"fa-ble"}}'

# Definitions: named by frontmatter name:, long frontmatter, trailing comment.
printf -- '---\nname: fabler\nmodel: fable\n---\nbody\n' > "$HOME/.claude/agents/renamed.md"
{ printf -- '---\nname: longfm\n'; for _i in $(seq 1 30); do printf 'tools: t%s\n' "$_i"; done; printf -- 'model: fable\n---\n'; } > "$HOME/.claude/agents/longfm.md"
printf -- '---\nname: cmt\nmodel: sonnet # not fable\n---\n' > "$HOME/.claude/agents/cmt.md"
printf -- '---\nname: ind\nmeta:\n  model: fable\n---\n' > "$HOME/.claude/agents/ind.md"
_expect_deny_raw "definition named by frontmatter name: not file name" '{"tool_name":"Agent","tool_input":{"subagent_type":"fabler"}}'
_expect_deny_raw "model: fable after 30 frontmatter lines" '{"tool_name":"Agent","tool_input":{"subagent_type":"longfm"}}'
_expect_allow "model: sonnet with a trailing comment naming fable" '{"tool_name":"Agent","tool_input":{"subagent_type":"cmt"}}'
_expect_allow "indented model: fable is not top-level" '{"tool_name":"Agent","tool_input":{"subagent_type":"ind"}}'
_expect_allow "explicit opus with a fable definition" '{"tool_name":"Agent","tool_input":{"subagent_type":"fab","model":"opus"}}'

# R2: frontmatter reader edge cases.
_agentcall() { printf '{"tool_name":"Agent","tool_input":{"subagent_type":"%s"}}' "$1"; }
printf -- '---\nname: dup\nmodel: fable\nmodel: sonnet\n---\n' > "$HOME/.claude/agents/dup.md"
printf -- '---\nname: fence\n---x: 1\nmodel: fable\n---\n' > "$HOME/.claude/agents/fence.md"
printf -- '---\nname:\ttab1\nmodel: fable\n---\n' > "$HOME/.claude/agents/f1.md"
printf -- '---\nname: tab2\t\nmodel: fable\n---\n' > "$HOME/.claude/agents/f2.md"
printf -- '---\nname: tab3\t# c\nmodel: fable\n---\n' > "$HOME/.claude/agents/f3.md"
printf -- '---\nname: a.g\nmodel: fable\n---\n' > "$HOME/.claude/agents/f4.md"
printf -- '---\nname: body\nmodel: sonnet\n---\nmodel: fable\n' > "$HOME/.claude/agents/body.md"
{ printf -- '---\nname: deep\n'; for _i in $(seq 1 210); do printf 'tools: t%s\n' "$_i"; done; printf -- 'model: fable\n---\n'; } > "$HOME/.claude/agents/deep.md"
_expect_deny_raw "duplicate model: fable then sonnet" "$(_agentcall dup)"
_expect_deny_raw "'---x: 1' is not the closing fence" "$(_agentcall fence)"
_expect_deny_raw "name: with a leading tab" "$(_agentcall tab1)"
_expect_deny_raw "name: with a trailing tab" "$(_agentcall tab2)"
_expect_deny_raw "name: with a tab-comment" "$(_agentcall tab3)"
_expect_deny_raw "name: a.g matches subagent_type a.g" "$(_agentcall a.g)"
_expect_allow "model: fable in the body after the closing ---" "$(_agentcall body)"
_expect_allow "model: fable past line 200 is not read (documented cap)" "$(_agentcall deep)"
begin_test "deny: 300-deep nested payload (jq refuses it) naming fable"
_DEEP=$(MSYS_NO_PATHCONV=1 python3 -c 'print("{\"tool_name\":\"Agent\",\"tool_input\":{\"model\":\"fable\",\"x\":" + "["*300 + "]"*300 + "}}")')
_run "$_DEEP"
[ "$RC" -eq 2 ] && printf '%s' "$OUT" | grep -q '"permissionDecision":"deny"' && pass || fail "rc=$RC out=$OUT"
_DEEP2=$(MSYS_NO_PATHCONV=1 python3 -c 'print("{\"tool_name\":\"Agent\",\"tool_input\":{\"model\":\"opus\",\"x\":" + "["*300 + "]"*300 + "}}")')
begin_test "ask: 300-deep nested payload without fable"
_run "$_DEEP2"
[ "$RC" -eq 0 ] && printf '%s' "$OUT" | grep -q '"permissionDecision":"ask"' && pass || fail "rc=$RC out=$OUT"

# cwd may arrive only as workspace.current_dir.
_P=$(mktemp -d); mkdir -p "$_P/.claude/agents"
printf -- '---\nname: ag\nmodel: fable\n---\n' > "$_P/.claude/agents/ag.md"
_expect_deny_raw "project agent found via workspace.current_dir (no cwd)" "{\"tool_name\":\"Agent\",\"workspace\":{\"current_dir\":\"$_P\"},\"tool_input\":{\"subagent_type\":\"ag\"}}"
rm -rf "$_P"

# Windows jq prints CRLF line ends. Re-run the definition-lookup rows with a shim jq that does the same.
_REALJQ=$(command -v jq)
_SHIM=$(mktemp -d)
printf '#!/bin/bash\n"%s" "$@" | while IFS= read -r l; do printf "%%s\\r\\n" "$l"; done\n' "$_REALJQ" > "$_SHIM/jq"; chmod +x "$_SHIM/jq"
_P2=$(mktemp -d); mkdir -p "$_P2/.claude/agents"; printf -- '---\nname: pa\nmodel: fable\n---\n' > "$_P2/.claude/agents/pa.md"
for _c in fab:fab fabler:fabler dup:dup fence:fence tab1:tab1 tab2:tab2 tab3:tab3 a.g:a.g longfm:longfm; do
  begin_test "deny under CRLF jq: definition ${_c%%:*}"
  _run "$(_agentcall "${_c%%:*}")" "PATH=$_SHIM:$PATH"
  [ "$RC" -eq 2 ] && pass || fail "rc=$RC out=$OUT"
done
begin_test "deny under CRLF jq: project agent via cwd"
_run "{\"tool_name\":\"Agent\",\"cwd\":\"$_P2\",\"tool_input\":{\"subagent_type\":\"pa\"}}" "PATH=$_SHIM:$PATH"
[ "$RC" -eq 2 ] && pass || fail "rc=$RC out=$OUT"
begin_test "deny under CRLF jq: explicit model fable"
_run "$(_agent '"fable"')" "PATH=$_SHIM:$PATH"
[ "$RC" -eq 2 ] && pass || fail "rc=$RC out=$OUT"
rm -rf "$_SHIM" "$_P2"

begin_test "registered in lib/hooks.sh and hooks/hooks.json"
python3 - "$REPO_DIR" <<'PY' && pass || fail "not registered"
import json,re,sys,pathlib
r=pathlib.Path(sys.argv[1])
a=bool(re.search(r'PreToolUse\|Agent\|\$\{hooks_dir\}/fable-agent-guard\.sh', (r/"lib/hooks.sh").read_text()))
d=json.loads((r/"hooks/hooks.json").read_text())["hooks"]
b=any(g.get('matcher')=='Agent' and any('fable-agent-guard' in h.get('command','') for h in g.get('hooks',[]))
      for g in d.get('PreToolUse',[]))
sys.exit(0 if a and b else 1)
PY

teardown_test_home
report
