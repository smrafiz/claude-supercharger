#!/usr/bin/env bash
# smart-approve must decline a call a THIRD-PARTY PreToolUse hook asked about
# (hook-asks registry), infer an ask from permission_mode acceptEdits/auto, and
# honour SUPERCHARGER_SMART_APPROVE=0 and .disabled-hooks. HOOKS_DIR overrides
# the hooks under test (red-before runs point it at master's copy).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
HOOKS_DIR="${HOOKS_DIR:-$REPO_DIR/hooks}"

echo "=== smart-approve vs third-party hook asks ==="

H=$(mktemp -d); ST=$(mktemp -d); CC=$(mktemp -d)
mkdir -p "$ST/scope" "$CC/hook-asks" "$H/.claude"
TAB=$'\t'
P=/work/p/tests/a.test.js

payload() {  # $1=sid $2=path $3=permission_mode(optional) $4=tool(optional)
  python3 -c '
import json,sys
d={"session_id":sys.argv[1],"cwd":"/work/p","tool_name":sys.argv[4] or "Write","tool_input":{"file_path":sys.argv[2]}}
if sys.argv[3]: d["permission_mode"]=sys.argv[3]
print(json.dumps(d))' "$1" "$2" "${3:-}" "${4:-}"
}
verdict() {  # $1=payload -> approved|declined
  HOME="$H" SUPERCHARGER_STATE="$ST" CLAUDE_CONFIG_DIR="$CC" bash -c '
    . "$1/lib-smart-approve.sh"
    smart_approve_verdict "$2" && echo approved || echo declined
  ' _ "$HOOKS_DIR" "$1"
}
reg() { printf '%b' "$1" > "$CC/hook-asks/S"; }
clean() { rm -f "$CC/hook-asks/S" "$ST/scope/.autopilot-until" "$ST/scope/.autopilot-full" "$ST/scope/.disabled-hooks"; }
FUTURE=$(( $(date +%s) + 3600 ))

begin_test "control: no registry, in-project Write approved"
clean
[ "$(verdict "$(payload S $P)")" = approved ] && pass || fail "vacuous: baseline not approved"

begin_test "1 registry line, default mode -> declined"
clean; reg "Write${TAB}${P}\n"
[ "$(verdict "$(payload S $P)")" = declined ] && pass || fail "approved a third-party ask"

begin_test "2 same under autopilot -> declined"
echo "$FUTURE" > "$ST/scope/.autopilot-until"
[ "$(verdict "$(payload S $P)")" = declined ] && pass || fail "autopilot approved a third-party ask"

begin_test "3a plain line under autopilot full -> approved"
clean; reg "Write${TAB}${P}\n"; echo "$FUTURE" > "$ST/scope/.autopilot-until"; echo "$FUTURE" > "$ST/scope/.autopilot-full"
[ "$(verdict "$(payload S $P)")" = approved ] && pass || fail "full did not approve plain ask"

begin_test "3b keep line under autopilot full -> declined"
reg "keep${TAB}Write${TAB}${P}\n"
[ "$(verdict "$(payload S $P)")" = declined ] && pass || fail "full approved a keep ask"

begin_test "4a line for another session -> approved"
clean; reg "Write${TAB}${P}\n"
[ "$(verdict "$(payload T $P)")" = approved ] && pass || fail "leaked across sessions"

begin_test "4b line for another file -> approved"
[ "$(verdict "$(payload S /work/p/tests/b.test.js)")" = approved ] && pass || fail "matched another file"

begin_test "5 permission_mode acceptEdits / auto -> declined; bypass and plan -> approved"
clean
a=$(verdict "$(payload S $P acceptEdits)"); b=$(verdict "$(payload S $P auto)")
c=$(verdict "$(payload S $P bypassPermissions)"); d=$(verdict "$(payload S $P plan)")
[ "$a $b $c $d" = "declined declined approved approved" ] && pass || fail "got: $a $b $c $d"

begin_test "6 SUPERCHARGER_SMART_APPROVE=0 -> declined, notify-permission still notifies"
clean
v=$(SUPERCHARGER_SMART_APPROVE=0 HOME="$H" SUPERCHARGER_STATE="$ST" CLAUDE_CONFIG_DIR="$CC" bash -c '
  . "$1/lib-smart-approve.sh"; smart_approve_verdict "$2" && echo approved || echo declined' _ "$HOOKS_DIR" "$(payload S $P)")
MOCK=$(mktemp -d)
for b in osascript notify-send; do printf '#!/bin/sh\necho fired >> "%s/notified"\n' "$MOCK" > "$MOCK/$b"; chmod +x "$MOCK/$b"; done
printf '{"tool_name":"Read","tool_input":{"file_path":"/tmp/x"},"cwd":"/tmp","session_id":"N"}' \
  | env -u SUPERCHARGER_NO_NOTIFY SUPERCHARGER_SMART_APPROVE=0 PATH="$MOCK:$PATH" HOME="$H" SUPERCHARGER_STATE="$ST" bash "$HOOKS_DIR/notify-permission.sh" >/dev/null 2>&1
n=$([ -f "$MOCK/notified" ] && echo yes || echo no); rm -rf "$MOCK"
{ [ "$v" = declined ] && [ "$n" = yes ]; } && pass || fail "verdict=$v notified=$n"

begin_test "7 .disabled-hooks smart-approve -> declined"
clean; printf 'smart-approve\n' > "$ST/scope/.disabled-hooks"
[ "$(verdict "$(payload S $P)")" = declined ] && pass || fail "disabled hook still approved"

begin_test "8 CRLF registry still declines"
clean; reg "Write${TAB}${P}\r\n"
[ "$(verdict "$(payload S $P)")" = declined ] && pass || fail "CRLF line did not match"

begin_test "9 relative and .. spellings normalize and match"
clean; reg "Write${TAB}${P}\n"
r1=$(verdict "$(payload S tests/a.test.js)"); r2=$(verdict "$(payload S /work/p/src/../tests/a.test.js)")
{ [ "$r1" = declined ] && [ "$r2" = declined ]; } && pass || fail "relative=$r1 dotdot=$r2"

rm -rf "$H" "$ST" "$CC"
report
