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

# MSYS_NO_PATHCONV: Git Bash would rewrite the /work/p argv to C:/Program Files/Git/work/p
# (see test-trust-receipts.sh); ignored on Linux/macOS.
payload() {  # $1=sid $2=path $3=permission_mode(optional) $4=tool(optional)
  MSYS_NO_PATHCONV=1 python3 -c '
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

begin_test "control: no registry, Write under an open window approved"
clean; echo "$FUTURE" > "$ST/scope/.autopilot-until"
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
clean; reg "Write${TAB}${P}\n"; echo "$FUTURE" > "$ST/scope/.autopilot-until"
[ "$(verdict "$(payload T $P)")" = approved ] && pass || fail "leaked across sessions"

begin_test "4b line for another file -> approved"
[ "$(verdict "$(payload S /work/p/tests/b.test.js)")" = approved ] && pass || fail "matched another file"

begin_test "5 permission_mode acceptEdits / auto / bypass / plan -> all declined"
clean
a=$(verdict "$(payload S $P acceptEdits)"); b=$(verdict "$(payload S $P auto)")
c=$(verdict "$(payload S $P bypassPermissions)"); d=$(verdict "$(payload S $P plan)")
[ "$a $b $c $d" = "declined declined declined declined" ] && pass || fail "got: $a $b $c $d"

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

begin_test "9 relative spelling normalizes and matches"
clean; reg "Write${TAB}${P}\n"
[ "$(verdict "$(payload S tests/a.test.js)")" = declined ] && pass || fail "relative spelling approved"

begin_test "9c control: a .. spelling is declined by the pre-existing traversal rule (not the registry)"
clean
[ "$(verdict "$(payload S /work/p/src/../tests/a.test.js)")" = declined ] && pass || fail "dotdot approved"

begin_test "10 verbatim ./ spelling registered by the hook"
clean; reg "Write${TAB}/work/p/./tests/a.test.js\n"
[ "$(verdict "$(payload S /work/p/./tests/a.test.js)")" = declined ] && pass || fail "./ spelling approved"

begin_test "11 verbatim // spelling registered by the hook"
clean; reg "Write${TAB}/work/p//tests/a.test.js\n"
[ "$(verdict "$(payload S /work/p//tests/a.test.js)")" = declined ] && pass || fail "// spelling approved"

begin_test "12 verbatim ~ spelling, cwd under HOME"
clean; reg "Write${TAB}~/p/tests/a.test.js\n"
tilde=$(MSYS_NO_PATHCONV=1 python3 -c '
import json,sys
print(json.dumps({"session_id":"S","cwd":sys.argv[1]+"/p","tool_name":"Write","tool_input":{"file_path":"~/p/tests/a.test.js"}}))' "$H")
[ "$(verdict "$tilde")" = declined ] && pass || fail "~ spelling approved"

begin_test "13 verbatim Windows drive spelling"
clean; printf 'Write\tC:\\p\\a.test.js\n' > "$CC/hook-asks/S"
[ "$(verdict "$(payload S 'C:\p\a.test.js')")" = declined ] && pass || fail "drive spelling approved"

begin_test "14 oversize (70 KB) registry with no matching line -> declined quickly"
clean; python3 -c 'print(("Write\t/x/y\n"*7000),end="")' > "$CC/hook-asks/S"
# NOTE: Windows runner is slower; the 3s Linux/macOS bound still proves the budget.
_lim=3; case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _lim=15 ;; esac
t0=$(date +%s); r=$(verdict "$(payload S /work/p/other.js)"); t1=$(date +%s)
{ [ "$r" = declined ] && [ $((t1 - t0)) -lt "$_lim" ]; } && pass || fail "verdict=$r secs=$((t1 - t0))"

begin_test "15 registry with a relative src/../ payload (folding loop)"
clean; reg "Write${TAB}${P}\n"
[ "$(verdict "$(payload S src/../tests/a.test.js)")" = declined ] && pass || fail ".. folding did not reach the registry line"

# --- Windows jq ends output lines with CRLF. On Git Bash $(...) drops that CR but
# `read` from a here-string keeps it (the Windows run passed the no-registry control yet
# failed every session/permission_mode row), so the shim appends CR to the multi-line
# session/permission_mode/cwd extraction only.
SHIM=$(mktemp -d); REALJQ=$(command -v jq)
printf '#!/usr/bin/env bash\ncase "$*" in *permission_mode*) "%s" "$@" | while IFS= read -r l; do printf "%%s\\r\\n" "$l"; done ;; *) exec "%s" "$@" ;; esac\n' "$REALJQ" "$REALJQ" > "$SHIM/jq"
chmod +x "$SHIM/jq"
verdict_crlf() { PATH="$SHIM:$PATH" verdict "$1"; }

begin_test "16 CRLF jq: registry line declines"
clean; reg "Write${TAB}${P}\n"
[ "$(verdict_crlf "$(payload S $P)")" = declined ] && pass || fail "approved under CRLF jq"

begin_test "17 CRLF jq: keep line under autopilot full declines; plain line approves"
clean; echo "$FUTURE" > "$ST/scope/.autopilot-until"; echo "$FUTURE" > "$ST/scope/.autopilot-full"
reg "keep${TAB}Write${TAB}${P}\n"; k=$(verdict_crlf "$(payload S $P)")
reg "Write${TAB}${P}\n"; pl=$(verdict_crlf "$(payload S $P)")
[ "$k $pl" = "declined approved" ] && pass || fail "keep=$k plain=$pl"

begin_test "18 CRLF jq: permission_mode acceptEdits declines"
clean
[ "$(verdict_crlf "$(payload S $P acceptEdits)")" = declined ] && pass || fail "acceptEdits approved under CRLF jq"

begin_test "20 CRLF jq: relative payload resolves against a CR-carrying cwd and still matches"
clean; reg "Write${TAB}${P}\n"
[ "$(verdict_crlf "$(payload S tests/a.test.js)")" = declined ] && pass || fail "cwd CR broke the relative match"

begin_test "19 CRLF jq: control, no registry still approves"
clean; echo "$FUTURE" > "$ST/scope/.autopilot-until"
[ "$(verdict_crlf "$(payload S $P)")" = approved ] && pass || fail "shim broke the baseline"


# --- 2026-12-27: without a window every edit is declined, so rows 1 and 7-16 above no
# longer reach the registry. The same checks under an open (not full) window.
win() { clean; echo "$FUTURE" > "$ST/scope/.autopilot-until"; }
declines() { [ "$(verdict "$1")" = declined ] && pass || fail "approved: $1"; }

begin_test "window: registry line declines";            win; reg "Write${TAB}${P}\n";   declines "$(payload S $P)"
begin_test "window: .disabled-hooks smart-approve";     win; printf 'smart-approve\n' > "$ST/scope/.disabled-hooks"; declines "$(payload S $P)"
begin_test "window: CRLF registry";                     win; reg "Write${TAB}${P}\r\n"; declines "$(payload S $P)"
begin_test "window: relative spelling";                 win; reg "Write${TAB}${P}\n";   declines "$(payload S tests/a.test.js)"
begin_test "window: verbatim ./ spelling";              win; reg "Write${TAB}/work/p/./tests/a.test.js\n"; declines "$(payload S /work/p/./tests/a.test.js)"
begin_test "window: verbatim // spelling";              win; reg "Write${TAB}/work/p//tests/a.test.js\n";  declines "$(payload S /work/p//tests/a.test.js)"
begin_test "window: verbatim ~ spelling";               win; reg "Write${TAB}~/p/tests/a.test.js\n";       declines "$tilde"
begin_test "window: verbatim Windows drive spelling";   win; printf 'Write\tC:\\p\\a.test.js\n' > "$CC/hook-asks/S"; declines "$(payload S 'C:\p\a.test.js')"
begin_test "window: oversize registry";                 win; python3 -c 'print(("Write\t/x/y\n"*7000),end="")' > "$CC/hook-asks/S"; declines "$(payload S /work/p/other.js)"
begin_test "window: folded src/../ spelling";           win; reg "Write${TAB}${P}\n";   declines "$(payload S src/../tests/a.test.js)"
begin_test "window: CRLF jq, registry line";            win; reg "Write${TAB}${P}\n";   [ "$(verdict_crlf "$(payload S $P)")" = declined ] && pass || fail "approved under CRLF jq"
begin_test "window: CRLF jq, relative payload";         win; reg "Write${TAB}${P}\n";   [ "$(verdict_crlf "$(payload S tests/a.test.js)")" = declined ] && pass || fail "approved under CRLF jq"

rm -rf "$H" "$ST" "$CC" "$SHIM"
report
