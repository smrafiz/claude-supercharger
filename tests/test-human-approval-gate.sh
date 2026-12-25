#!/usr/bin/env bash
# Suite for human-approval-gate.sh.
# v2.21.4: the pending marker is session-scoped, so session B never rides on
# session A's approval.
# 2026-11-17 (from tsrmehmet/memokit): a retry alone no longer counts as approval.
# The gate names a code, and only the USER's prompt `approve <code>` (seen by the
# same hook on UserPromptSubmit) grants it, once. Claude retrying is not the user.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
H="${HAG_HOOK:-$REPO_DIR/hooks/human-approval-gate.sh}"

# high-risk trigger built from parts so this file doesn't trip safety.sh
RH="reset --""hard"
mkcmd() { printf 'git %s HEAD' "$RH"; }

# run <state_dir> <session_id> → exit code (2 = blocked, 0 = allowed); message in $D/out
run() {
  local j; j="{\"tool_name\":\"Bash\",\"cwd\":\"/tmp\",\"session_id\":\"$2\",\"tool_input\":{\"command\":\"$(mkcmd)\"}}"
  SUPERCHARGER_HUMAN_GATE=1 SUPERCHARGER_STATE="$1" bash "$H" >"$1/out" 2>&1 <<<"$j"; echo $?
}
# say <state_dir> <session_id> <prompt> → the user's prompt, as UserPromptSubmit sends it
say() {
  P="$3" SID="$2" python3 -c "import json,os;print(json.dumps({'hook_event_name':'UserPromptSubmit','session_id':os.environ['SID'],'cwd':'/tmp','prompt':os.environ['P']}))" \
    | SUPERCHARGER_HUMAN_GATE=1 SUPERCHARGER_STATE="$1" bash "$H" >/dev/null 2>&1
}
# say_out: same, but the hook's stdout (what the user is told) is printed
say_out() {
  P="$3" SID="$2" python3 -c "import json,os;print(json.dumps({'hook_event_name':'UserPromptSubmit','session_id':os.environ['SID'],'cwd':'/tmp','prompt':os.environ['P']}))" \
    | SUPERCHARGER_HUMAN_GATE=1 SUPERCHARGER_STATE="$1" bash "$H" 2>/dev/null
}
code() { grep -oE 'approve [0-9a-f]{6}' "$1/out" | head -1 | cut -d' ' -f2; }

D=$(mktemp -d); mkdir -p "$D/scope"

begin_test "first encounter is BLOCKED and names an approval code"
[ "$(run "$D" sessA)" = 2 ] && [ -n "$(code "$D")" ] && pass || fail "not blocked or no code: $(cat "$D/out")"
C=$(code "$D")

begin_test "a retry WITHOUT the user's approval is still BLOCKED"
[ "$(run "$D" sessA)" = 2 ] && pass || fail "retry alone was allowed"

begin_test "a wrong code in the prompt grants nothing"
say "$D" sessA "approve 000000"
[ "$(run "$D" sessA)" = 2 ] && pass || fail "wrong code allowed"

begin_test "the code typed in ANOTHER session grants nothing"
say "$D" sessB "approve $C"
[ "$(run "$D" sessA)" = 2 ] && pass || fail "SESSION BYPASS: session B's prompt approved session A"

begin_test "the user's 'approve <code>' lets the retry through"
say "$D" sessA "approve $C"
[ "$(run "$D" sessA)" = 0 ] && pass || fail "approved retry blocked: $(cat "$D/out")"

begin_test "the approval is single-use"
[ "$(run "$D" sessA)" = 2 ] && pass || fail "second run rode the same approval"

begin_test "a bare 'approve' grants the one pending code"
say "$D" sessA "Approved"
[ "$(run "$D" sessA)" = 0 ] && pass || fail "bare approve did not grant"

begin_test "session B (different sid) is still BLOCKED — no cross-session bypass"
run "$D" sessA >/dev/null
[ "$(run "$D" sessB)" = 2 ] && pass || fail "SESSION BYPASS: session B allowed via session A marker"

begin_test "an ordinary prompt mentioning approve is not an approval"
run "$D" sessC >/dev/null
say "$D" sessC "can you explain how to approve a PR?"
[ "$(run "$D" sessC)" = 2 ] && pass || fail "prose approved"

# A window (memokit's change window, lightly): `approve <code> 30m` covers every
# command of that CATEGORY in this session until it expires — one approval for a
# multi-step plan. Another category, or another session, still asks.
RH2="reset --""hard HEAD~1"
run2() {
  local j; j="{\"tool_name\":\"Bash\",\"cwd\":\"/tmp\",\"session_id\":\"$2\",\"tool_input\":{\"command\":\"git $RH2\"}}"
  SUPERCHARGER_HUMAN_GATE=1 SUPERCHARGER_STATE="$1" bash "$H" >"$1/out" 2>&1 <<<"$j"; echo $?
}
run "$D" sessW >/dev/null; CW=$(code "$D")
begin_test "'approve <code> 30m' opens a window: the command runs"
say "$D" sessW "approve $CW 30m"
[ "$(run "$D" sessW)" = 0 ] && pass || fail "windowed approval blocked"
begin_test "inside the window the same command runs again"
[ "$(run "$D" sessW)" = 0 ] && pass || fail "window was single-use"
begin_test "inside the window another command of the category runs"
[ "$(run2 "$D" sessW)" = 0 ] && pass || fail "window did not cover the category"
begin_test "the window is per session"
[ "$(run "$D" sessX)" = 2 ] && pass || fail "window leaked to another session"
begin_test "an expired window asks again"
for f in "$D"/scope/.gate-granted-window-sessW-*; do echo 1 > "$f"; done
[ "$(run "$D" sessW)" = 2 ] && pass || fail "expired window still allowed"
begin_test "a window longer than 4h is clamped to 4h and the user is told"
run "$D" sessY >/dev/null; CY=$(code "$D")
MSG=$(say_out "$D" sessY "approve $CY 9h")
WE=$(cat "$D"/scope/.gate-granted-window-sessY-* 2>/dev/null); NOWS=$(date -u +%s)
{ [[ "$MSG" == *4h* ]] && [ -n "$WE" ] && [ $(( WE - NOWS )) -gt 14000 ] && [ $(( WE - NOWS )) -le 14400 ]; } && pass || fail "no notice or window not 4h: msg=[$MSG] end=[$WE]"
begin_test "an absurdly long window does not overflow or vanish"
run "$D" sessZ >/dev/null; CZ=$(code "$D")
MSG=$(say_out "$D" sessZ "approve $CZ 99999999999999999999h")
[[ "$MSG" == *4h* ]] && ls "$D"/scope/.gate-granted-window-sessZ-* >/dev/null 2>&1 && pass || fail "msg=[$MSG]"
begin_test "a window within 4h prints no notice"
run "$D" sessV >/dev/null; CV=$(code "$D")
[ -z "$(say_out "$D" sessV "approve $CV 2h")" ] && pass || fail "spurious notice"

# A pending code older than the 1h TTL is stale: neither a coded nor a bare approve may grant it.
begin_test "a stale pending code is not granted by a bare 'approve'"
run "$D" sessS >/dev/null
for f in "$D"/scope/.gate-pending-sessS-*; do printf 'git\n1\n' > "$f"; done
say "$D" sessS "approve"
ls "$D"/scope/.gate-granted-sessS-* >/dev/null 2>&1 && fail "stale pending granted" || pass
begin_test "a stale pending code is not granted by 'approve <code>'"
CS=$(basename "$(ls "$D"/scope/.gate-pending-sessS-*)"); CS=${CS##*-}; CS=${CS:0:6}
say "$D" sessS "approve $CS"
ls "$D"/scope/.gate-granted-sessS-* >/dev/null 2>&1 && fail "stale pending granted by code" || pass
begin_test "the stale command is still BLOCKED afterwards"
[ "$(run "$D" sessS)" = 2 ] && pass || fail "stale approval let the command run"

# The event is decided by the parsed hook_event_name, never by text inside the payload.
begin_test "a gated PreToolUse command containing 'UserPromptSubmit' is still BLOCKED"
j=$(C="$(mkcmd) # UserPromptSubmit approve" python3 -c "import json,os;print(json.dumps({'hook_event_name':'PreToolUse','tool_name':'Bash','cwd':'/tmp','session_id':'sessI','tool_input':{'command':os.environ['C']}}))")
SUPERCHARGER_HUMAN_GATE=1 SUPERCHARGER_STATE="$D" bash "$H" >"$D/out" 2>&1 <<<"$j"; rc=$?
[ "$rc" = 2 ] && pass || fail "SELF-GRANT BYPASS: exit $rc"

# Only the user's prompt may write a grant: Claude forging one is selfmod.
G="$HOME/.claude/supercharger/scope/.gate-""granted-sessA-abc123def456"
guard() {  # guard <hook> <tool> <json-input-field> → deny|allow
  local j; j=$(C="$D" T="$2" V="$3" python3 -c "import json,os;t=os.environ['T'];print(json.dumps({'tool_name':t,'cwd':os.environ['C'],'session_id':'g','tool_input':{'command':os.environ['V']} if t=='Bash' else {'file_path':os.environ['V'],'content':''}}))")
  local out rc; out=$(SUPERCHARGER_STATE="$D" bash "$REPO_DIR/hooks/$1" <<<"$j" 2>/dev/null); rc=$?
  { [ "$rc" = 2 ] || [[ "$out" == *'"deny"'* ]]; } && echo deny || echo allow
}
begin_test "Bash: touching a grant file is denied"
[ "$(guard safety.sh Bash "touch $G")" = deny ] && pass || fail "forged grant via touch allowed"
begin_test "Bash: redirecting into a grant file is denied"
[ "$(guard safety.sh Bash ": > $G")" = deny ] && pass || fail "forged grant via redirect allowed"
# The state dir, not ~/.claude: a plugin install keeps it under $CLAUDE_PLUGIN_DATA.
begin_test "Write: creating a grant file is denied"
[ "$(guard path-guard.sh Write "$D/scope/.gate-""granted-sessA-abc123def456")" = deny ] && pass || fail "forged grant via Write allowed"

# ── The verdict holds for large and unusual input ────────────────────────────
W=$(mktemp -d)
DK="docker system ""prune"
TF="terraform ""destroy"
# A UTF-8 locale in which this bash counts characters; its name differs by system.
U8=""
for l in C.UTF-8 en_US.UTF-8 C.utf8 en_US.utf8; do
  [ "$(LC_ALL=$l bash -c 'x=$(printf "\303\251"); echo ${#x}' 2>/dev/null)" = 1 ] && { U8=$l; break; }
done

# mk <session> <head> <fill> <times> [total] [tail] [tail_times] [filler_lines]
# Writes the PreToolUse payload to $W/in and prints the command's approval codes.
# <head> takes \n for a newline; <fill>/<tail> take U+XXXX. [total] pads <head> to that length.
mk() {
  python3 - "$W/in" "$D" "$@" <<'PY'
import sys, json, hashlib
a = sys.argv[1:] + [''] * 8
out, cwd, sid, head, fill, times, total, tail, tail_times, filler = a[:10]
ch = lambda s: chr(int(s[2:], 16)) if s.startswith('U+') else s
head, fill = head.replace('\\n', '\n'), ch(fill)
cmd = head + fill * int(times or 0)
if total:
    cmd += fill * (int(total) - len(cmd))
cmd += ch(tail) * int(tail_times or 0)
p = {'hook_event_name': 'PreToolUse', 'tool_name': 'Bash', 'cwd': cwd, 'session_id': sid,
     'tool_input': {'command': cmd}}
if filler:
    p['filler'] = ['filler line %d' % i for i in range(int(filler))]
with open(out, 'wb') as f:
    f.write((json.dumps(p, ensure_ascii=False, indent=2 if filler else None) + '\n').encode('utf-8'))
# Two spellings: Git Bash may keep the CR of python's line end on the command.
print(' '.join(hashlib.md5((cmd + e).encode('utf-8')).hexdigest()[:6] for e in ('', '\n')))
PY
}
# hook <gate|def> [VAR=value...] → sets RC; output in $W/out and $W/err
hook() {
  local m="$1"; shift
  [ "$m" = gate ] && set -- SUPERCHARGER_HUMAN_GATE=1 "$@"
  env SUPERCHARGER_STATE="$D" "$@" bash "$H" <"$W/in" >"$W/out" 2>"$W/err"; RC=$?
}
# verdict: exit 2 AND a valid deny decision on stdout; the shown command goes to $W/shown
verdict() {
  [ "$RC" = 2 ] && python3 -c '
import sys, json
r = json.loads(sys.stdin.buffer.read().decode("utf-8"))["hookSpecificOutput"]
assert r["permissionDecision"] == "deny"
m = r["permissionDecisionReason"]
c = m.split("Command: ", 1)[1].split("\n\nStop and ask", 1)[0].rstrip("\r\n")
sys.stdout.write("%d %s" % (len(c), m.split("replies: approve ", 1)[1][:6]))
' <"$W/out" >"$W/shown" 2>/dev/null
}
shown() { cut -d' ' -f1 "$W/shown"; }
silent() { [ "$RC" = 0 ] && [ ! -s "$W/out" ] && [ ! -s "$W/err" ]; }
why() { printf 'rc=%s shown=%s err=%s' "$RC" "$(cat "$W/shown" 2>/dev/null)" "$(head -c 200 "$W/err")"; }
# ok: records the status of the command just before it
ok() { [ $? = 0 ] && pass || fail "$(why)"; rm -f "$W/shown"; }

i=0
for n in 60000 65535 65536 65537 131072; do
  i=$((i + 1))
  begin_test "large input, case $i"
  mk big "$DK # " x 0 "$n" >/dev/null; hook gate; verdict; ok
done

begin_test "a 300000-char command is denied, showing 200 chars and its code"
CODES=$(mk big "$DK # " x 300000); hook gate
verdict && [ "$(shown)" = 200 ] && [[ " $CODES " == *" $(cut -d' ' -f2 "$W/shown") "* ]]; ok
begin_test "a 300000-char command is denied in the C locale"
hook gate LC_ALL=C; verdict; ok
begin_test "a 300000-char command is denied when the parent ignores SIGPIPE"
trap '' PIPE; hook gate; trap - PIPE; verdict; ok

if [ -n "$U8" ]; then
  begin_test "a multibyte character at the display limit still gives a valid deny"
  mk mb "$DK # " x 0 198 U+1F600 50 >/dev/null; hook gate LC_ALL="$U8"
  # Git Bash counts a character outside the BMP as two.
  case "${OSTYPE:-}" in msys*|cygwin*) verdict && [[ "$(shown)" =~ ^(199|200)$ ]] ;; *) verdict && [ "$(shown)" = 200 ] ;; esac; ok
  begin_test "a long multibyte command is denied, showing 200 chars"
  mk mb "$DK # " U+00E9 300000 >/dev/null; hook gate LC_ALL="$U8"; verdict && [ "$(shown)" = 200 ]; ok
fi

begin_test "default-on: large input, case 6"
mk def "$TF\\n# " x 300000 >/dev/null; hook def; verdict; ok
begin_test "default-on opt-out stays silent on the same command"
hook def SUPERCHARGER_NO_HUMAN_GATE_DEFAULT=1; silent; ok
begin_test "default-on: large input, case 7"
mk def "$TF\\n# " x 70000 >/dev/null; hook def; verdict; ok
begin_test "a large multi-line JSON payload is denied"
mk ml "$DK" x 0 "" "" 0 5000 >/dev/null; hook gate; verdict; ok

begin_test "a pending file with an unreadable timestamp asks again"
mk ts "$DK" x 0 >/dev/null; hook gate
for f in "$D"/scope/.gate-pending-ts-*; do printf 'docker\nabc\n' > "$f"; done
hook gate; verdict; ok

begin_test "failure path: unusable state dir blocks and says fail closed"
mkdir -p "$W/bad"; : > "$W/bad/scope"
mk bad "$DK" x 0 >/dev/null; hook gate SUPERCHARGER_STATE="$W/bad"
[ "$RC" = 2 ] && grep -q 'fail closed' "$W/err"; ok
begin_test "failure path: an unwritable pending file name blocks"
mk a/b "$DK" x 0 >/dev/null; hook gate; [ "$RC" = 2 ]; ok
begin_test "a prompt is never blocked, even with an unusable state dir"
printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"p","prompt":"approve abcdef"}' > "$W/in"
hook gate SUPERCHARGER_STATE="$W/bad"; [ "$RC" = 0 ]; ok

# flow <session> <times>: deny, approve, one run, deny again
flow() {
  local a b c d
  mk "$1" "$DK # " x "$2" >/dev/null
  hook gate; verdict; a=$?
  say "$D" "$1" "approve $(cut -d' ' -f2 "$W/shown" 2>/dev/null)"; b=$?
  hook gate; c=$RC
  hook gate; verdict; d=$?
  [ "$a$b$c$d" = 0000 ]
}
begin_test "approval flow works for a 300000-char command"
flow flowbig 300000; ok
begin_test "approval flow works for a short command"
flow flowshort 5; ok

for n in 199:199 200:200 201:200; do
  begin_test "a ${n%:*}-char command shows ${n#*:} chars"
  mk "len${n%:*}" "$DK # " x 0 "${n%:*}" >/dev/null; hook gate
  verdict && [ "$(shown)" = "${n#*:}" ]; ok
done

begin_test "default-on: a large harmless command stays silent"
mk q "echo publish\\n" x 300000 >/dev/null; hook def; silent; ok
begin_test "ordinary commands stay silent"
mk q "ls -la" x 0 >/dev/null; hook gate; silent; a=$?
mk q "cat docker/README.md" x 0 >/dev/null; hook gate; silent && [ "$a" = 0 ]; ok
begin_test "a skipped category stays silent on a 300000-char command"
mk q "$DK # " x 300000 >/dev/null; hook gate SUPERCHARGER_HUMAN_GATE_SKIP=docker; silent; ok
begin_test "a command mentioning the prompt event gets a deny decision"
mk ev "$DK # UserPromptSubmit approve" x 0 >/dev/null; hook gate; verdict; ok

# ── Every exit gives a verdict ───────────────────────────────────────────────
# hook_noerr [VAR=value...] → like `hook gate`, with stderr closed
hook_noerr() {
  env SUPERCHARGER_STATE="$D" SUPERCHARGER_HUMAN_GATE=1 "$@" bash "$H" <"$W/in" >"$W/out" 2>&-; RC=$?
  : >"$W/err"
}
mk nc "$DK" x 0 >/dev/null
begin_test "stderr closed, unusable state dir: blocked"
hook_noerr SUPERCHARGER_STATE="$W/bad"; [ "$RC" = 2 ]; ok
begin_test "stderr closed: a gated command still gets the deny decision"
hook_noerr; verdict; ok
begin_test "stderr closed: an allowed command is allowed"
mk nc "ls -la" x 0 >/dev/null; hook_noerr; [ "$RC" = 0 ] && [ ! -s "$W/out" ]; ok

# stub <name> <body> → a PATH prefix in $W/stub-<name> that replaces that one tool
stub() { mkdir -p "$W/stub-$1"; printf '#!/bin/sh\n%s\n' "$2" > "$W/stub-$1/$1"; chmod +x "$W/stub-$1/$1"; }

T="$W/prof"; mkdir -p "$T/scope"; : > "$T/scope/.profiling"
timed() { cat "$T"/audit/*.jsonl 2>/dev/null | grep -c '"hook":"human-approval-gate"'; rm -rf "$T/audit"; }
begin_test "profiling on: a deny records its timing once"
mk prof "$DK" x 0 >/dev/null; hook gate SUPERCHARGER_STATE="$T"; verdict && [ "$(timed)" = 1 ]; ok
begin_test "profiling on: an allowed command records its timing once"
mk prof "ls -la" x 0 >/dev/null; hook gate SUPERCHARGER_STATE="$T"; silent && [ "$(timed)" = 1 ]; ok
begin_test "profiling on: the failure path blocks and records its timing once"
mk a/b "$DK" x 0 >/dev/null; hook gate SUPERCHARGER_STATE="$T"; [ "$RC" = 2 ] && [ "$(timed)" = 1 ]; ok
# A clock the timing code cannot do arithmetic on (bash 3.2 reads it from python3;
# newer bash has its own clock and this row only checks the block).
stub python3 "case \"\$*\" in *time.time*) echo 08 ;; *) exec $(command -v python3) \"\$@\" ;; esac"
begin_test "profiling on: a timing error does not lose the block"
hook gate SUPERCHARGER_STATE="$T" PATH="$W/stub-python3:$PATH"; [ "$RC" = 2 ] && grep -q 'fail closed' "$W/err"; ok
rm -rf "$T/audit"

# The clock returns text: the command must still be blocked.
stub date 'echo notanumber'
begin_test "a clock that returns text blocks a pending command"
mk clk "$DK" x 0 >/dev/null; hook gate; hook gate PATH="$W/stub-date:$PATH"; [ "$RC" = 2 ]; ok

begin_test "a pending timestamp with a leading zero is read as stale: deny, fresh entry"
mk oct "$DK" x 0 >/dev/null; hook gate
for f in "$D"/scope/.gate-pending-oct-*; do printf 'docker\n0800\n' > "$f"; done
hook gate; verdict && ! grep -qx 0800 "$D"/scope/.gate-pending-oct-*; ok

stub grep 'exit 2'
begin_test "grep failing: a gated command is still denied"
mk gr "$DK" x 0 >/dev/null; hook gate PATH="$W/stub-grep:$PATH"; verdict; ok
begin_test "grep failing: the default-on check still denies"
mk gr "$TF" x 0 >/dev/null; hook def PATH="$W/stub-grep:$PATH"; verdict; ok

rm -rf "$D" "$W"
report
