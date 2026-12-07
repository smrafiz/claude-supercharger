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

# safety.sh end to end under a child kill; payload built in python from env CMD.
# Prints "rc=<n> out=<stdout>" or "timeout".
_e2e() {
  REPO="$REPO_DIR" KILL="$_KILL_E2E" CMD="$1" python3 -I -c '
import json, os, subprocess
payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": os.environ["CMD"]}})
env = dict(os.environ, SUPERCHARGER_DETECT_BUDGET_S="0")
try:
    r = subprocess.run(["bash", os.environ["REPO"] + "/hooks/safety.sh"], input=payload, env=env,
                       capture_output=True, text=True, timeout=float(os.environ["KILL"]))
    print("rc=%d out=%s" % (r.returncode, r.stdout.strip()))
except subprocess.TimeoutExpired:
    print("timeout")
' 2>&1
}

begin_test "R14 safety.sh: sed -i with 40 backslashes finishes (notes.key still denied)"
_bs=$(printf '%40s' '' | tr ' ' '\134')
out=$(_e2e "sed -i 's/a/${_bs}/' notes.key")
case "$out" in rc=2*deny*notes.key*) pass ;; *) fail "got: $out" ;; esac

begin_test "R15 safety.sh: unquoted s/a\\/cat\\ .env/e is a real e-flag command (deny)"
out=$(_e2e 'sed s/a\/cat\ .env/e x')
case "$out" in rc=2*deny*.env*) pass ;; *) fail "got: $out" ;; esac

begin_test "R16 safety.sh: unquoted sed -n s,a\\,cat\\ ~/.ssh/id_rsa,ep is a real e-flag command (deny)"
out=$(_e2e 'sed -n s,a\,cat\ ~/.ssh/id_rsa,ep x')
case "$out" in rc=2*deny*id_rsa*) pass ;; *) fail "got: $out" ;; esac

begin_test "R17 safety.sh: single-quoted 's/a\\/cat .env/e' (invalid sed) still denied as before, via the delimiter-unescape pass"
out=$(_e2e "sed 's/a\/cat .env/e' x")
case "$out" in rc=2*deny*.env*) pass ;; *) fail "got: $out" ;; esac

# R18: the two-step expression used in check_sensitive_read (raw OR delimiter-unescaped copy).
r18=$(F="$REPO_DIR/hooks/safety-detect.py" KILL="$_KILL" python3 -I -c '
import os, re, subprocess, sys
src = open(os.environ["F"]).read()
pat = eval(re.search(r"_SED_READS_RE = re\.compile\((r\"\"\".*?\"\"\")\)", src).group(1))
code = """import re,sys; p=re.compile(sys.argv[1]); a=sys.argv[2]
print(bool(p.search(a) or p.search(re.sub(r"\\\\([/|#,:@!])", r"\\1", a))))"""
rows = {"A": "s/a\\/cat .env/e", "B": "s/a/" + "\\" * 40 + "/\x27"}
for k, s in rows.items():
    try:
        r = subprocess.run([sys.executable, "-c", code, pat, s], timeout=float(os.environ["KILL"]),
                           capture_output=True, text=True)
        out = r.stdout.strip()
    except subprocess.TimeoutExpired:
        out = "timeout"
    if k == "B":
        out = "ok" if out in ("True", "False") else out
    print(k, out)
' 2>&1)
_row18() { begin_test "$2"; got=$(printf '%s\n' "$r18" | sed -n "s/^$1 //p"); if [ "$got" = "$3" ]; then pass; else fail "got: $got"; fi; }
_row18 A 'R18a two-step: s/a\/cat .env/e matches'    True
_row18 B 'R18b two-step: 40 backslashes finish'      ok

report
