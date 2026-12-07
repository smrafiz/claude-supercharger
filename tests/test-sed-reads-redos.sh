#!/usr/bin/env bash
# _SED_READS_RE backtracked exponentially (2026-12-07, KNOWN-ISSUES #9): inside an s command
# `\\.` and `.` both matched a backslash, so a run of N backslashes had 2^N parses. Inside C
# the 0.5s watchdog cannot run, so safety.sh took 10-46s on a real `sed -i` command.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== sed-reads regex: no exponential backtracking, same verdicts ==="

# NOTE: Windows runner is slower; the Linux/macOS bounds still prove the regex is not exponential.
_KILL=5; _KILL_E2E=10
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _KILL=30; _KILL_E2E=60 ;; esac

# Each search runs in a child python with a hard kill; prints "<row> <result>" per row.
rows=$(F="$REPO_DIR/hooks/safety-detect.py" KILL="$_KILL" python3 -I -c '
import os, re, subprocess, sys
src = open(os.environ["F"]).read()
m = re.search(r"_SED_READS_RE = re\.compile\((r\"\"\".*?\"\"\")\)", src)
pat = eval(m.group(1))
code = "import re,sys; print(bool(re.compile(sys.argv[1]).search(sys.argv[2])))"
rows = {
    "R1": "s/x/cat f/e", "R2": "s/read the f/x/", "R3": "s/a\\/b/c/g",
    "R4": "s/a/b/ge", "R5": "s|a\\|b|c|e", "R6": "s/\\\\/x/e",
    "R7": "s/a\\\\\\/b/c/e", "R8": "s/a\\\\/b/c/e", "R9": "s/x\ny/z/e",
    "R10": "1r /etc/passwd", "R11": "p;e ls",
    "R12": "s/" + "\\" * 48 + "x", "R13": "s/a/" + "\\" * 40 + "/\x27",
}
for k, s in rows.items():
    try:
        r = subprocess.run([sys.executable, "-c", code, pat, s], timeout=float(os.environ["KILL"]),
                           capture_output=True, text=True)
        out = r.stdout.strip()
    except subprocess.TimeoutExpired:
        out = "timeout"
    if k in ("R12", "R13"):
        out = "ok" if out in ("True", "False") else out
    print(k, out)
' 2>&1)

_row() { # name, input description, expected
  begin_test "$2"
  got=$(printf '%s\n' "$rows" | sed -n "s/^$1 //p")
  if [ "$got" = "$3" ]; then pass; else fail "got: $got"; fi
}
_row R1  's/x/cat f/e reads'                     True
_row R2  's/read the f/x/ is not a read'         False
_row R3  's/a\/b/c/g escaped delimiter'          False
_row R4  's/a/b/ge flags then e'                 True
_row R5  's|a\|b|c|e alt delimiter'              True
_row R6  's/\\/x/e escaped backslash'            True
_row R7  's/a\\\/b/c/e escaped backslash+delim'  True
_row R8  's/a\\/b/c/e backslash ends segment'    False
_row R9  's/x<LF>y/z/e newline excluded'         False
_row R10 '1r /etc/passwd'                        True
_row R11 'p;e ls'                                True
_row R12 '48 backslashes finish under kill'      ok
_row R13 '40 backslashes in 2nd segment finish'  ok

begin_test "safety.sh: sed -i with 40 backslashes finishes (notes.key still denied)"
_E2E_WANT='rc=2 out={"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Supercharger: sensitive file access: notes.key — credentials likely present"}}'
out=$(REPO="$REPO_DIR" KILL="$_KILL_E2E" python3 -I -c '
import json, os, subprocess, sys
cmd = "sed -i \x27s/a/" + "\\" * 40 + "/\x27 notes.key"
payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}})
env = dict(os.environ, SUPERCHARGER_DETECT_BUDGET_S="0")
try:
    r = subprocess.run(["bash", os.environ["REPO"] + "/hooks/safety.sh"], input=payload, env=env,
                       capture_output=True, text=True, timeout=float(os.environ["KILL"]))
    print("rc=%d out=%s" % (r.returncode, r.stdout.strip()))
except subprocess.TimeoutExpired:
    print("timeout")
' 2>&1)
if [ "$out" = "$_E2E_WANT" ]; then pass; else fail "got: $out"; fi

report
