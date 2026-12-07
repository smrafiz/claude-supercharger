#!/usr/bin/env bash
# Work cap (2026-11-30). The linear scan still costs ~0.25 ms/segment + ~15-36 us/byte, so a huge
# command outruns the 15 s hook timeout and runs unchecked. safety.sh asks (KEEP ask) when
# W = length + 16 x (; & | newline) exceeds SUPERCHARGER_GUARD_MAX_WORK (default 32768).
# The cap fires before the scan, so these rows are cheap; no wall-clock asserts.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
HOOKS_DIR="${HOOKS_DIR:-$REPO_DIR/hooks}"
H="$HOOKS_DIR/safety.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export SUPERCHARGER_NO_DEDUP=1
unset SUPERCHARGER_GUARD_MAX_WORK

# run <hook> <state> <python expr for the command or notebook source> <kind: bash|nb> -> "deny|ask|allow|timeout|crash:N|reason"
cat > "$T/run.py" <<'PY'
import json, os, re, subprocess, sys
hook, state, expr, kind, sh = sys.argv[1:6]
v = eval(expr)
os.makedirs(state + "/scope", exist_ok=True)
if kind == "nb":
    d = {"tool_name": "NotebookEdit", "cwd": "/tmp", "tool_input": {"notebook_path": "/tmp/n.ipynb", "new_source": v}}
else:
    d = {"tool_name": "Bash", "session_id": "gwc", "cwd": "/tmp", "tool_input": {"command": v}}
env = dict(os.environ, SUPERCHARGER_STATE=state)
try:
    r = subprocess.run([sh, hook], input=json.dumps(d), capture_output=True, text=True, timeout=int(os.environ.get("GWC_TIMEOUT", "15")), env=env)
except subprocess.TimeoutExpired:
    print("timeout"); sys.exit()
o = r.stdout
if r.returncode not in (0, 2):
    print("crash:%d" % r.returncode); sys.exit()
dd = "deny" if r.returncode == 2 or re.search(r'"permissionDecision": *"deny"', o) else "ask" if re.search(r'"permissionDecision": *"ask"', o) else "allow"
m = re.search(r'"permissionDecisionReason": *"((?:[^"\\]|\\.)*)"', o)
print(dd + "|" + (m.group(1)[:400] if m else ""))
PY
# "$BASH" goes in as argv: it is a shell var, not exported, and on Windows a bare "bash" resolves to WSL's bash.exe
run() { python3 "$T/run.py" "$1" "$2" "$3" "${4:-bash}" "$BASH"; }
keepsize() { local n=0; [ -f "$1/scope/.guard-asks-keep" ] && n=$(wc -c < "$1/scope/.guard-asks-keep" | tr -d " "); echo "${n:-0}"; }
expect() {  # expect <label> <want verdict> <got>
  begin_test "work cap: $1: $2"
  [ "${3%%|*}" = "$2" ] && pass || fail "got $3"
}

echo "=== Guard work cap ==="
BIG="'a;'*65536"
S1="$T/s1"; g=$(run "$H" "$S1" "$BIG"); expect "128 KB of a; (separator weight)" ask "$g"
begin_test "work cap: the ask says NOT checked"
case "$g" in *"NOT checked"*) pass ;; *) fail "got $g" ;; esac
begin_test "work cap: the ask is a keep ask (.guard-asks-keep written)"
[ "$(keepsize "$S1")" -gt 0 ] && pass || fail "keep file empty"

g=$(run "$H" "$T/s2" "\"echo '\"+'x'*70000+\"' > /dev/null\""); expect "70 KB quoted blob, no separators (bytes alone)" ask "$g"
# boundary asserted with a cheap limit (a full 32 KB scan times out on slow Linux runners): W == limit passes, W == limit+1 asks
g=$(SUPERCHARGER_GUARD_MAX_WORK=2100 run "$H" "$T/s3" "'echo x > /dev/null #'+'x'*(2100-20)"); expect "W = limit exactly (limit 2100)" allow "$g"
g=$(SUPERCHARGER_GUARD_MAX_WORK=2100 run "$H" "$T/s3b" "'echo x > /dev/null #'+'x'*(2101-20)"); expect "W = limit + 1 (limit 2100)" ask "$g"
g=$(run "$H" "$T/s4" "'echo x > /dev/null #'+'x'*(32769-20)"); expect "W = 32769" ask "$g"
# separators: 2500 chars + 100 semicolons = 2600 + 1600 = 4200 work
CMD="'echo x > /dev/null #'+'x'*2000+';'*100"
g=$(run "$H" "$T/s5" "$CMD"); expect "4200 work under the default" allow "$g"
g=$(SUPERCHARGER_GUARD_MAX_WORK=1000 run "$H" "$T/s5" "$CMD"); expect "SUPERCHARGER_GUARD_MAX_WORK=1000" ask "$g"
for bad in abc 0 ""; do
  g=$(SUPERCHARGER_GUARD_MAX_WORK="$bad" run "$H" "$T/s5" "$CMD"); expect "MAX_WORK='$bad' falls back to the default" allow "$g"
done

# an invalid limit must fall back to the default 32768, not disable the cap
for bad in abc 0 ""; do
  g=$(SUPERCHARGER_GUARD_MAX_WORK="$bad" run "$H" "$T/s8" "'a;'*40000"); expect "MAX_WORK='$bad' with W > 32768 still asks" ask "$g"
done

# pre-existing quadratic paths that made the hook time out below the cap (bash 3.2): must FINISH
g=$(run "$H" "$T/q1" "'echo \$('+'a '*4000+'); rm -rf ~/'"); expect "4000-word \$( ) body finishes" deny "$g"
g=$(run "$H" "$T/q2" "'echo \$('+'a '*8000+'); rm -rf ~/'"); expect "8000-word \$( ) body finishes" deny "$g"
g=$(run "$H" "$T/q3" "'echo a\r\n'*1000+'rm -rf ~/'"); expect "1000 CRLF lines finish (W 24000; 2700 lines is over the cap now)" deny "$g"

# controls: under the cap, normal verdicts (same as the base commit)
g=$(run "$H" "$T/c1" "\"cat > f.py <<'EOF'\n\"+'x = 1\n'*500+'EOF'"); expect "500-line cat heredoc" allow "$g"
g=$(run "$H" "$T/c2" "\"cat > f.py <<'EOF'\n\"+'x = 1\n'*2000+'EOF'"); expect "2000-line cat heredoc (W 44000, over the cap: keep ask by design)" ask "$g"
g=$(run "$H" "$T/c2b" "\"cat > f.py <<'EOF'\n\"+'x = 1\n'*1000+'EOF'"); expect "1000-line cat heredoc (W 22000)" allow "$g"
g=$(run "$H" "$T/c3" "\"python3 <<'EOF'\n\"+('print(1)'+' '*990+'\n')*60+'EOF'"); expect "60 KB python3 heredoc (W 61000, over the cap: keep ask by design)" ask "$g"
g=$(run "$H" "$T/c3b" "\"python3 <<'EOF'\n\"+('print(1)'+' '*990+'\n')*30+'EOF'"); expect "30 KB python3 heredoc (W 30500)" allow "$g"
# git -c option loop is quadratic (known residual, see the shortcut note in safety.sh): over the cap asks at once, under it still denies in time
g=$(run "$H" "$T/g1" "'git '+'-c a=b '*5000+'; rm -rf ~/'"); expect "git -c x5000 (W 40k)" ask "$g"
g=$(run "$H" "$T/g2" "'git '+'-c a=b '*2000+'; rm -rf ~/'"); expect "git -c x2000 (16 KB) finishes" deny "$g"
g=$(run "$H" "$T/c4" "'rm -rf ~/'"); expect "small rm -rf ~/" deny "$g"
g=$(run "$H" "$T/c5" "'echo hi; rm -rf ~/'"); expect "small chained rm -rf ~/" deny "$g"

# notebook cell: a huge payload relayed as a keep ask; an ordinary relayed ask stays plain
N="$HOOKS_DIR/notebook-exec-guard.sh"
# Git Bash needs far longer than 15 s for a 128 KB payload (jq startup + stdin); the 15 s hook bound stays on Linux/macOS
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) export GWC_TIMEOUT=60; echo "  NOTE: Windows: notebook-row bound relaxed to ${GWC_TIMEOUT}s" ;; esac
S6="$T/s6"; g=$(run "$N" "$S6" "'!'+'a;'*65536" nb); expect "notebook cell with 128 KB of a;" ask "$g"
begin_test "work cap: the relayed notebook ask is a keep ask"
[ "$(keepsize "$S6")" -gt 0 ] && pass || fail "keep file empty (got $g)"
S7="$T/s7"; g=$(SUPERCHARGER_ASK_SQL_DELETE=1 run "$N" "$S7" "'!psql -c \"DELETE FROM t WHERE id=1\"'" nb)
expect "ordinary notebook ask" ask "$g"
begin_test "work cap: an ordinary notebook ask is NOT a keep ask"
[ "$(keepsize "$S7")" = 0 ] && pass || fail "keep file written"

# notebook detector: unterminated os.system( / subprocess.run( starts and blank lines were quadratic; must FINISH (detector alone, then the guard under the cap)
DET="$HOOKS_DIR/notebook-exec-detect.py"
cat > "$T/det.py" <<'PY'
import json, os, subprocess, sys, time
expr, want = sys.argv[1], sys.argv[2]
d = {"tool_name": "NotebookEdit", "cwd": "/tmp", "tool_input": {"notebook_path": "/tmp/n.ipynb", "new_source": eval(expr)}}
t0 = time.time()
try:
    r = subprocess.run([sys.executable, sys.argv[3]], input=json.dumps(d), capture_output=True, text=True, timeout=int(os.environ.get("GWC_TIMEOUT", "15")))
except subprocess.TimeoutExpired:
    print("timeout"); sys.exit()
print("ok" if time.time() - t0 < int(os.environ.get("GWC_TIMEOUT", "15")) / 3 and want in r.stdout else "slow-or-wrong")
PY
det() { python3 "$T/det.py" "$1" "$2" "$DET"; }
begin_test "work cap: detector, 15000 unterminated subprocess.run( keeps the !rm line, fast"
[ "$(det "'!rm -rf /\\n'+'subprocess.run(\"a\" '*15000" "rm -rf /")" = ok ] && pass || fail "slow, timed out or lost the rm line"
begin_test "work cap: detector, 16000 unterminated os.system(\"a starts, fast"
[ "$(det "'os.system(\"a'*16000" "")" = ok ] && pass || fail "slow or timed out"
begin_test "work cap: detector, 120000 blank lines, fast"
[ "$(det "'x\\n'+'\\n'*120000+'y'" "")" = ok ] && pass || fail "slow or timed out"
g=$(run "$N" "$T/n8" "'!rm -rf /\\n'+'subprocess.run(\"a\" '*1400" nb); expect "notebook, 1400 unterminated subprocess.run( under the cap" deny "$g"

report
