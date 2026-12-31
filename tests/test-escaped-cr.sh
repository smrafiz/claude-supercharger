#!/usr/bin/env bash
# A CR after a backslash is not a line continuation: bash reads an escaped CR, so a newline after it ends the
# command. safety.sh denies such a shell command; smart-approve does not approve it.
# Commands are written as they stand in the JSON payload: `\\` = one backslash, `\r` = CR, `\n` = newline.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
echo "=== escaped CR Tests ==="
TMP=$(mktemp -d); mkdir -p "$TMP/w" "$TMP/crlf" "$TMP/none"
command -v cygpath >/dev/null 2>&1 && TMP=$(cygpath -m "$TMP")
HK="$REPO_DIR/hooks"
command -v cygpath >/dev/null 2>&1 && HK=$(cygpath -m "$HK")

# As on Windows: jq and python3 write CR LF.
printf '#!/bin/bash\nset -o pipefail\n"%s" "$@" | sed $'"'"'s/$/\\r/'"'"'\n' "$(type -P jq)" > "$TMP/crlf/jq"
printf '#!/bin/bash\nset -o pipefail\n"%s" "$@" | sed $'"'"'s/$/\\r/'"'"'\n' "$(type -P python3)" > "$TMP/crlf/python3"
# Neither can run.
printf '#!/bin/sh\nexit 127\n' > "$TMP/none/jq"; cp "$TMP/none/jq" "$TMP/none/python3"
chmod +x "$TMP/crlf/"* "$TMP/none/"*

# pay <command> [event] [tool] [field]
pay() { printf '{"session_id":"s1","cwd":"%s","hook_event_name":"%s","tool_name":"%s","tool_input":{"%s":"%s"}}' "$TMP/w" "${2:-PreToolUse}" "${3:-Bash}" "${4:-command}" "$1"; }
fresh() { rm -rf "$TMP/h"; mkdir -p "$TMP/h/.claude/supercharger/scope"; }
hk() {  # hk <hook> <payload> [env...] -> verdict/rc ; keeps the state made by fresh
  local h=$1 p=$2 o rc=0; shift 2
  o=$(cd "$TMP/w" && printf '%s' "$p" | env -u SUPERCHARGER_STATE -u CLAUDE_PLUGIN_DATA -u SUPERCHARGER_TOGGLE HOME="$TMP/h" "$@" "$BASH" "$HK/$h.sh" 2>/dev/null) || rc=$?
  o=${o//\": \"/\":\"}
  case "$o" in
    *'"permissionDecision":"deny"'*'plain line breaks'*) o=crdeny ;;
    *'"permissionDecision":"deny"'*) o=deny ;; *'"permissionDecision":"ask"'*) o=ask ;; '') o=silent ;; *) o=other ;;
  esac
  echo "$o/$rc"
}
e() { begin_test "$1"; fresh; local g; g=$(hk "$3" "$4" "${@:5}"); [ "$g" = "$2" ] && pass || fail "want $2 got $g"; }
d() { e "$1" crdeny/2 safety "$(pay "$2" "${@:3}")"; }
both() { e "$1" "$2" "$3" "$4"; e "$1 (CRLF tools)" "$2" "$3" "$4" PATH="$TMP/crlf:$PATH"; }

# --- D: denied ---
d "D1"                         'true\\\r\nrm -rf /'
d "D2 CR CR LF"                'true \\\r\r\nrm -rf /'
d "D3"                         'true\\\r\\\n\nrm -rf /'
d "D4"                         'true\\\r\\\n\\\n\nrm -rf /'
d "D5"                         'true\\\r\\\n\r\nrm -rf /'
d "D6 three backslashes"       'true\\\\\\\r\nrm -rf /'
d "D7 CR as \\u000d"           'true\\\u000d\nrm -rf /'
d "D7 upper case hex"          'true\\\u000D\u000arm -rf /'
d "D7 backslash as \\u005c"    'true\u005c\r\nrm -rf /'
d "D8 harmless, same answer"   'ls \\\r\nls'
begin_test "D9 an allow pattern does not exempt it"
fresh; echo 'rm' > "$TMP/h/.claude/supercharger/scope/.allow-patterns"
g=$(hk safety "$(pay 'true\\\r\nrm -rf /')"); [ "$g" = crdeny/2 ] && pass || fail "want crdeny/2 got $g"
begin_test "D9 a category switched off does not exempt it"
fresh; echo 'destructive' > "$TMP/h/.claude/supercharger/scope/.disabled-security-categories"
g=$(hk safety "$(pay 'true\\\r\nrm -rf /')"); [ "$g" = crdeny/2 ] && pass || fail "want crdeny/2 got $g"
d "D10 PreSkillShellCommand"   'true\\\r\nrm -rf /' PreSkillShellCommand
d "D11 MCP shell"              'true\\\r\nrm -rf /' PreToolUse mcp__shell__execute_command
d "D11 MCP shell, cmd field"   'true\\\r\nrm -rf /' PreToolUse mcp__cli-mcp-server__run cmd
d "D  Monitor script field"    'true\\\r\nrm -rf /' PreToolUse Monitor script
e "D  CRLF tools" crdeny/2 safety "$(pay 'true\\\r\nrm -rf /')" PATH="$TMP/crlf:$PATH"

d "D  MCP shell, a Windows path before CR LF: denied too, on purpose" 'cd C:\\tmp\\\r\ndir' PreToolUse mcp__windows-cli__execute_command

# --- K: as before ---
both "K1 plain CR LF"            silent/0 safety "$(pay 'ls -la\r\npwd\r\n')"
both "K2 LF continuation"        silent/0 safety "$(pay 'git push \\\n origin main')"
both "K3 the text backslash-r"   silent/0 safety "$(pay 'printf '\''a\\r\\n'\''')"
both "K3 tr -d"                  silent/0 safety "$(pay 'tr -d '\''\\r'\'' < f')"
both "K4 CR not escaped"         silent/0 safety "$(pay 'echo a\\\\\r\nls')"
both "K5 PowerShell"             silent/0 safety "$(pay 'cd C:\\tmp\\\r\nls' PreToolUse PowerShell)"
both "K6 only in description"    silent/0 safety '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls","description":"true\\\r\nrm -rf /"}}'
W=$(printf '{"session_id":"s1","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"%s/w/a.txt","content":"%s"}}' "$TMP/w" "$TMP" 'true\\\r\nrm -rf /')
for h in path-guard code-security-scanner memory-write-guard write-secret-guard readonly-guard; do
  [ -f "$HK/$h.sh" ] && both "K7 Write content, $h" silent/0 "$h" "$W"
done

# --- A: autopilot does not answer ---
ap() { mkdir -p "$TMP/st/scope"; echo $(( $(date +%s) + 3600 )) > "$TMP/st/scope/.autopilot-until"; cp "$TMP/st/scope/.autopilot-until" "$TMP/st/scope/.autopilot-full"
  HOME="$TMP/h" SUPERCHARGER_STATE="$TMP/st" "$BASH" -c '. "$1/lib-smart-approve.sh"; smart_approve_verdict "$2" && echo approved || echo declined' _ "$HK" "$1" 2>/dev/null; }
begin_test "A1 autopilot full: declined"; g=$(ap "$(pay 'ls \\\r\nls' PermissionRequest)"); [ "$g" = declined ] && pass || fail "got $g"
begin_test "A1 control: an LF continuation is approved"; g=$(ap "$(pay 'ls \\\n -l' PermissionRequest)"); [ "$g" = approved ] && pass || fail "got $g"

# --- L: linear ---
# big <unit> <count> -> a payload of about 1 MB, in a file
big() { { printf '{"tool_name":"Bash","tool_input":{"command":"'; U="$1" awk -v n="$2" 'BEGIN { s = ENVIRON["U"]; for (i = 1; i < n; i *= 2) s = s s; printf "%s", s }'; printf '"}}'; } > "$TMP/big"; }
cpu() {  # CPU seconds of the helper on $TMP/big, then its status
  { TIMEFORMAT='%U %S'; time "$BASH" -c '. "$1/lib-stdin.sh"; IFS= read -r -d "" p < "$2"; sc_escaped_cr "$p"; echo $? > "$2.rc"' _ "$HK" "$TMP/big" >/dev/null 2>&1; } 2>&1; }
linear() {  # linear <name> <unit> <want rc> <copies, rounded up to a power of two>
  begin_test "$1"
  big "$2" "$4"; [ "$(wc -c < "$TMP/big")" -gt 1000000 ] || { fail "payload too small"; return; }
  local t r; t=$(cpu); r=$(cat "$TMP/big.rc")
  [ "$r" = "$3" ] && awk -v t="$t" 'BEGIN { split(t, a, " "); exit !(a[1] + a[2] < 2) }' && pass || fail "rc=$r cpu=$t"
}
linear "L1 1 MB of backslash-backslash-CR: under 2 s CPU" '\\\r' 0 262144
linear "L1 1 MB of backslashes: under 2 s CPU" '\\' 1 524288
linear "L1 1 MB of CRs that are not escaped: under 2 s CPU" '\\\\\r' 1 174763

# --- F, O: failure paths ---
e "F1 jq and python missing" crdeny/2 safety "$(pay 'true\\\r\nrm -rf /')" PATH="$TMP/none:$PATH"
printf '#!/bin/sh\nexit 1\n' > "$TMP/none/jq"; chmod +x "$TMP/none/jq"
e "F2 a jq that exits 1 is not a no" crdeny/2 safety "$(pay 'true\\\r\nrm -rf /')" PATH="$TMP/none:$PATH"
mkdir -p "$TMP/jq1"; cp "$TMP/none/jq" "$TMP/jq1/jq"
e "F2 the same with python there: denied" crdeny/2 safety "$(pay 'true\\\r\nrm -rf /')" PATH="$TMP/jq1:$PATH"
e "F2 the same, only in description: python answers no" silent/0 safety '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"ls","description":"true\\\r\nrm -rf /"}}' PATH="$TMP/jq1:$PATH"
begin_test "R1 one ledger line, without the command"
fresh; hk safety "$(pay 'true\\\r\nrm -rf /')" >/dev/null; L="$TMP/h/.claude/supercharger/scope/.blocked-commands"
[ "$(wc -l < "$L" 2>/dev/null | tr -d ' ')" = 1 ] && grep -q '\] CR after a backslash — (command not logged)$' "$L" && pass || fail "$(cat "$L" 2>&1 | head -3)"
begin_test "O1 stdout closed: exit 2"
fresh; rc=0; printf '%s' "$(pay 'true\\\r\nrm -rf /')" | HOME="$TMP/h" "$BASH" "$HK/safety.sh" >&- 2>"$TMP/err" || rc=$?
[ "$rc" = 2 ] && ! grep -q 'fail closed' "$TMP/err" && pass || fail "rc=$rc $(head -3 "$TMP/err")"

rm -rf "$TMP"
report
