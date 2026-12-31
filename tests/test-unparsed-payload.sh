#!/usr/bin/env bash
# A call nested too deeply for jq/python to read must ask, not pass silently as "nothing to check".
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
echo "=== unparsed-payload Tests ==="
TMP=$(mktemp -d); mkdir -p "$TMP/w"
HK="$REPO_DIR/hooks"
rep() { printf "%$1s" '' | tr ' ' "$2"; }   # tr, not ${x// /y}: that is quadratic on bash 3.2
nest() { rep "$1" '['; rep "$1" ']'; }
objs() { local a='' b='' i; for ((i=0;i<$1;i++)); do a="$a{\"a\":"; b="$b}"; done; printf '%s1%s' "$a" "$b"; }
wide() { local a='' i; for ((i=0;i<$1;i++)); do a="$a,{\"a\":[1]}"; done; printf '[%s]' "${a#,}"; }
pay() {  # pay <tool> <tool_input json> [event]
  printf '{"session_id":"s1","cwd":"%s","hook_event_name":"%s","tool_name":"%s","tool_input":%s}' "$TMP/w" "${3:-PreToolUse}" "$1" "$2"
}
hk() {  # hk <hook> <payload> [env...] -> decision/rc. "ask" is this feature's ask, "ownask" a guard's own.
  local h=$1 p=$2 o rc=0; shift 2
  [ -n "${KEEP:-}" ] || rm -rf "$TMP/h"
  mkdir -p "$TMP/h/.claude/supercharger/scope"
  o=$(cd "$TMP/w" && printf '%s' "$p" | env -u SUPERCHARGER_STATE -u CLAUDE_PLUGIN_DATA -u SUPERCHARGER_TOGGLE -u _SC_DEEP_RERUN HOME="$TMP/h" SUPERCHARGER_STDIN_TIMEOUT_S=30 "$@" "$BASH" "$HK/$h.sh" 2>"$TMP/e") || rc=$?
  o=${o//\": \"/\":\"}   # python prints a space after the colon
  case "$o" in
    *'"permissionDecision":"ask"'*'too deeply nested'*) o=ask ;;
    *'"permissionDecision":"ask"'*) o=ownask ;; *'"permissionDecision":"deny"'*) o=deny ;;
    *'"behavior":"allow"'*) o=allow ;; '') o=silent ;; *) o=other ;;
  esac
  echo "$o/$rc"
}
e() { begin_test "$1"; local g; g=$(hk "$3" "$4" "${@:5}"); [ "$g" = "$2" ] && pass || fail "want $2 got $g"; }

D300=$(nest 300); D1100=$(nest 1100); D11000=$(nest 11000)
Q='DR''OP TABLE users;'; M='http://169.254.''169.254/latest/meta-data/'; R='rm -r''f /'; P=mcp__postgres__query

# A newer jq (1.8) reads deeper than 1.7, and then the guard's own deny stands. Probed once.
reads() { if printf '%s' "$1" | jq -e . >/dev/null 2>&1; then echo deny/2; else echo ask/0; fi; }
J300=$(reads "$D300"); J1100=$(reads "$D1100")

# --- D: the gap, each with a control proving the flat call is caught ---
e "D1 sql: flat"                    deny/2   mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'"}')"
e "D2 sql: 300 arrays"              "$J300"    mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'","z":'"$D300"'}')"
e "D3 sql: 300 objects"             "$J300"    mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'","z":'"$(objs 300)"'}')"
e "D4 egress (python only): flat"   deny/2   mcp-egress-guard "$(pay mcp__x__y '{"url":"'"$M"'"}')"
e "D5 egress (python only): 1100"   ask/0    mcp-egress-guard "$(pay mcp__x__y '{"url":"'"$M"'","z":'"$D1100"'}')"
e "D6 safety, escaped command: flat" deny/2  safety "$(pay Bash '{"command":"'"$R"' # \"q\""}')"
e "D7 safety, escaped command: 1100" "$J1100"   safety "$(pay Bash '{"command":"'"$R"' # \"q\"","z":'"$D1100"'}')"
e "D8 safety: 11000"                ask/0    safety "$(pay Bash '{"command":"ls","z":'"$D11000"'}')"
e "D9 path-guard: 300"              "$J300"    path-guard "$(pay Write '{"file_path":"'"$TMP"'/w/node_modules/.bin/x","content":"a","z":'"$D300"'}')"
e "D10 spend guard sees every MCP tool" ask/0 mcp-spend-guard "$(pay mcp__any__thing '{"z":'"$D300"'}')"
e "D13 sql: 11000, past every jq"   ask/0    mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'","z":'"$D11000"'}')"

e "D11 egress still denies at 300 (python reads it)" deny/2 mcp-egress-guard "$(pay mcp__x__y '{"url":"'"$M"'","z":'"$D300"'}')"
e "D12 safety still denies at 300"  deny/2   safety "$(pay Bash '{"command":"'"$R"' # \"q\"","z":'"$D300"'}')"

# --- L: the limit and what is not nesting ---
e "L1 251 levels in all: read"      deny/2   mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'","z":'"$(nest 249)"'}')"
e "L2 252 levels, known-bad: the guard's own deny is kept" deny/2 mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'","z":'"$(nest 250)"'}')"
e "L2b 251 levels, harmless: silent" silent/0 mcp-sql-guard "$(pay $P '{"sql":"select 1","z":'"$(nest 249)"'}')"
e "L2c 252 levels, harmless: ask"   ask/0    mcp-sql-guard "$(pay $P '{"sql":"select 1","z":'"$(nest 250)"'}')"
e "L3 2000 brackets inside a string" silent/0 mcp-sql-guard "$(pay $P '{"sql":"select 1","z":"'"$(nest 1000)"'"}')"
e "L4 escaped quotes and brackets in a string" silent/0 mcp-sql-guard "$(pay $P '{"sql":"select 1","z":"\"'"$(nest 300)"'\\"}')"
e "L5 600 shallow siblings"         silent/0 mcp-sql-guard "$(pay $P '{"sql":"select 1","z":'"$(wide 300)"'}')"
e "L6 spaces and newlines between brackets" ask/0 mcp-sql-guard "$(pay $P '{"z":'"$(rep 300 '[' | sed $'s/\\[/[ \\\n/g')$(rep 300 ']')"'}')"
e "L7 cut off after 300 brackets"   ask/0    mcp-sql-guard "$(pay $P '{"z":'"$(rep 300 '[')")"
e "L8 a glob in the text is not expanded" silent/0 mcp-sql-guard "$(pay $P '{"sql":"select * from t","z":"'"$(nest 300)"' * /* ?"}')"

# --- N: nothing else starts to ask ---
e "N1 empty stdin"                  silent/0 mcp-sql-guard ''
e "N2 short text that is not JSON"  silent/0 mcp-sql-guard 'not json {'
e "N3 tool_input is a string"       silent/0 mcp-sql-guard "$(pay $P '"x"')"
e "N4 tool_input is an array"       silent/0 mcp-sql-guard "$(pay $P '["x"]')"
CRLF=$'\r\n'  # inline, Git Bash cannot parse the row and it is lost
e "N5 CRLF at the end"              deny/2   mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'"}')$CRLF"
e "N6 byte order mark"              deny/2   mcp-sql-guard $'\xef\xbb\xbf'"$(pay $P '{"sql":"'"$Q"'"}')"
# Git Bash reads a pipe byte by byte, about 1 MB in 30 s; there the row keeps the size above every argument limit only.
_BIG=1000000; case "${OSTYPE:-}" in msys*|cygwin*) _BIG=100000 ;; esac
big=$(rep "$_BIG" x)
e "N7 1 MB of flat text"            deny/2   mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'","z":"'"$big"'"}')"
mkdir -p "$TMP/jqf" "$TMP/count"
printf '#!/bin/sh\nexit 1\n' > "$TMP/jqf/jq"; chmod +x "$TMP/jqf/jq"
e "N8 jq cannot run: silent, as before" silent/0 mcp-sql-guard "$(pay $P '{"z":'"$D300"'}')" PATH="$TMP/jqf:$PATH"
printf '#!/bin/sh\nexit 137\n' > "$TMP/jqf/jq"
e "N9 jq killed: silent, as before" silent/0 mcp-sql-guard "$(pay $P '{"z":'"$D300"'}')" PATH="$TMP/jqf:$PATH"

# --- V: other events never get an answer meant for PreToolUse ---
for h in human-approval-gate:UserPromptSubmit peer-message-scanner:UserPromptSubmit disk-watch:PostToolUse \
         mcp-circuit-breaker:PostToolUse model-ask-guard:Stop subagent-circuit-breaker:SubagentStart; do
  e "V ${h%%:*} on ${h#*:}: no ask, rc 0" silent/0 "${h%%:*}" "$(pay mcp__x__y '{"z":'"$D300"'}' "${h#*:}")" SUPERCHARGER_HUMAN_GATE=1
done
# Controls: these read through sc_read_input_warn, so the event check is not what keeps them quiet.
for h in claim-evidence-gate:Stop output-secrets-scanner:PostToolUse prompt-secret-guard:UserPromptSubmit; do
  e "V control ${h%%:*} on ${h#*:}: rc 0" silent/0 "${h%%:*}" "$(pay mcp__x__y '{"z":'"$D300"'}' "${h#*:}")"
done
spaced() { printf '{"session_id":"s1", "hook_event_name": "%s", "tool_name":"%s","tool_input":{"z":%s}}' "$1" "$P" "$D300"; }
e "V12 spaced PreToolUse name: ask"      ask/0    mcp-sql-guard "$(spaced PreToolUse)"
e "V13 spaced Stop name: silent"         silent/0 model-ask-guard "$(spaced Stop)"
later() { local p; p=$(pay mcp__x__y '{"z":1}' "$1"); printf '%s,"tool_response":{"hook_event_name":"PreToolUse","z":%s}}' "${p%\}}" "$D300"; }
e "V14 the name in a tool response does not count, PostToolUse" silent/0 mcp-circuit-breaker "$(later PostToolUse)"
e "V15 the name in a tool response does not count, Stop"        silent/0 model-ask-guard "$(later Stop)"
e "V10 a forged event name inside the input does not stop the ask" ask/0 mcp-sql-guard "$(pay $P '{"hook_event_name":"Stop","z":'"$D300"'}')"
e "V11 no event name at all: ask"   ask/0    mcp-sql-guard '{"tool_name":"'$P'","tool_input":{"z":'"$D300"'}}'

# --- A: the permission prompt that follows ---
S="$TMP/h/.claude/supercharger/scope"; T=$(( $(date +%s) + 3600 ))
win() { rm -rf "$TMP/h"; mkdir -p "$S"; echo $T > "$S/.autopilot-until"; [ "$1" = full ] && echo $T > "$S/.autopilot-full"; return 0; }
KEEP=1
win plain; e "A1 autopilot: control, a flat call is approved"   allow/0  smart-approve "$(pay mcp__x__y '{"z":1}' PermissionRequest)"
win plain; e "A2 autopilot: 300 levels is not approved"         silent/0 smart-approve "$(pay mcp__x__y '{"z":'"$D300"'}' PermissionRequest)"
# 252 levels: jq can still read it, so only the shared limit stops the approval.
win plain; e "A3 autopilot: 252 levels is not approved"         silent/0 smart-approve "$(pay mcp__x__y '{"z":'"$(nest 250)"'}' PermissionRequest)"
win full;  e "A4 full autopilot: 252 levels is not approved"    silent/0 smart-approve "$(pay mcp__x__y '{"z":'"$(nest 250)"'}' PermissionRequest)"
win full;  e "A5 full autopilot: 251 levels is approved"        allow/0  smart-approve "$(pay mcp__x__y '{"z":'"$(nest 249)"'}' PermissionRequest)"
KEEP=

# --- S: switches, in a throwaway HOME ---
sw() { rm -rf "$TMP/h"; mkdir -p "$S"; printf '%s\n' "$2" > "$S/$1"; }
S="$TMP/h/.claude/supercharger/scope"; KEEP=1
deep_sql=$(pay $P '{"sql":"select 1","z":'"$D300"'}')
sw .supercharger-disabled off
e "S1 /sc off: silent"                                silent/0 mcp-sql-guard "$deep_sql"
e "S2 /sc off: silent, safety"                        silent/0 safety "$(pay Bash '{"command":"ls","z":'"$D300"'}')"
e "S3 /sc off: silent, hook that loads switches late" silent/0 critical-infra-guard "$(pay Write '{"file_path":"x","content":"a","z":'"$D300"'}')"
sw .disabled-hooks mcp-sql-guard
e "S4 disabled guard: flat call is silent (control)"  silent/0 mcp-sql-guard "$(pay $P '{"sql":"'"$Q"'"}')"
e "S5 disabled guard: deep call still asks"           ask/0    mcp-sql-guard "$deep_sql"
KEEP=

# --- R: the re-run marker and missing tools ---
e "R1 marker set from outside: still asks"            ask/0    mcp-sql-guard "$deep_sql" _SC_DEEP_RERUN=1
mkdir -p "$TMP/no"
printf '#!/bin/sh\nexit 127\n' > "$TMP/no/jq"; chmod +x "$TMP/no/jq"
e "R2 jq missing: deep call silent"                   silent/0 mcp-sql-guard "$deep_sql" PATH="$TMP/no:$PATH"
rm "$TMP/no/jq"; printf '#!/bin/sh\nexit 127\n' > "$TMP/no/python3"; chmod +x "$TMP/no/python3"
e "R3 python missing: ordinary call silent"           silent/0 mcp-sql-guard "$(pay $P '{"sql":"select 1"}')" PATH="$TMP/no:$PATH"

# --- C: cost ---
printf '#!/bin/sh\necho x >> "%s/count/n"\nexec %s "$@"\n' "$TMP" "$(command -v jq)" > "$TMP/count/jq"; chmod +x "$TMP/count/jq"
cnt() { rm -f "$TMP/count/n"; printf '%s' "$1" | PATH="$TMP/count:$PATH" "$BASH" -c '. "$1/lib-stdin.sh"; sc_read_input V' _ "$HK" >/dev/null 2>&1; [ -f "$TMP/count/n" ] && wc -l < "$TMP/count/n" | tr -d ' ' || echo 0; }
begin_test "C1 ordinary call: the reader starts no process"
g=$(cnt "$(pay Bash '{"command":"ls -la"}')"); [ "$g" = 0 ] && pass || fail "jq runs: $g"
begin_test "C2 1 MB of text without brackets: no process"
g=$(cnt "$(pay Bash '{"command":"'"$big"'"}')"); [ "$g" = 0 ] && pass || fail "jq runs: $g"
begin_test "C3 300 brackets: exactly one"
g=$(cnt "$(pay Bash '{"command":"'"$(nest 300)"'"}')"); [ "$g" = 1 ] && pass || fail "jq runs: $g"
begin_test "C4 the reader leaves IFS and globbing as they were"
g=$(printf '%s' "$(pay Bash '{"command":"'"$(nest 300)"'"}')" | "$BASH" -c 'set -euo pipefail; . "$1/lib-stdin.sh"; a=$-; sc_read_input V; [ "$a" = "$-" ] && [ "$IFS" = $'"' \\t\\n'"' ] && echo same' _ "$HK"); [ "$g" = same ] && pass || fail "changed"

rm -rf "$TMP"
report
