#!/usr/bin/env bash
# Detector regexes and bash trims that went quadratic (2026-12-08, KNOWN-ISSUES #10): _READER_ARGS on
# `"\` runs, _SENSITIVE_NAME_RE on a long name run, _ARCHIVE_STDOUT_RE on a whitespace run after tar,
# Same verdicts, linear time.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== reader-args / name / archive regexes and normalize trims: linear, same verdicts ==="

# NOTE: Windows runner is slower; the Linux/macOS bounds still prove the work is not quadratic.
_CPU=0.5; _KILL_E2E=10
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _CPU=2; _KILL_E2E=60 ;; esac

# Regex-level rows: each runs in a child python; CPU time via time.process_time. Patterns are
# read out of the source under test. Prints "<row> <result>".
rows=$(F="$REPO_DIR/hooks/safety-detect.py" CPU="$_CPU" python3 -I -c '
import json, os, re, subprocess, sys
src = open(os.environ["F"]).read()
def lit(name):
    m = re.search(r"^" + name + r" = (r\"\"\".*?\"\"\")$", src, re.M)
    return eval(m.group(1))
reader = r"\b(?P<tool>cat|grep|sed|head)\b" + lit("_READER_ARGS")
k = src.index("_SENSITIVE_NAME_RE = re.compile(")
i = src.find("_NAME_ANCHOR = ")
j = src.index("\n)\n", k)
g = {"re": re}
if 0 <= i < k:
    exec(src[i:k], g)
sens = eval("(" + src[k + len("_SENSITIVE_NAME_RE = re.compile("):j] + ")", g)
k = src.index("_ARCHIVE_STDOUT_RE = re.compile(")
arch = eval("(" + src[k + len("_ARCHIVE_STDOUT_RE = re.compile("):src.index("\")\n", k) + 1] + ")")
code = (
  "import re,sys,time,json\n"
  "pat,s,mode=json.loads(sys.stdin.read())\n"
  "rx=re.compile(pat); t=time.process_time()\n"
  "if mode==\"reader\": r=[(m.span(),m.span(2)) for m in rx.finditer(s)]\n"
  "elif mode==\"search\": r=bool(rx.search(s))\n"
  "else: r=[m.span() for m in rx.finditer(s)]\n"
  "print(round(time.process_time()-t,3), json.dumps(r))\n")
def run(pat, s, mode):
    try:
        # input goes over stdin: a Windows command line caps at 32,767 chars
        r = subprocess.run([sys.executable, "-c", code], input=json.dumps([pat, s, mode]), timeout=60, capture_output=True, text=True)
        cpu, res = r.stdout.strip().split(" ", 1)
        return float(cpu), res
    except Exception:
        return 999.0, "error"
cpu_max = float(os.environ["CPU"])
def timed(row, pat, s, mode):
    cpu, res = run(pat, s, mode)
    print(row, "ok" if cpu < cpu_max else "slow:%.2f" % cpu)
timed("X1", reader, "cat " + "\"\\" * 16000, "reader")
timed("X2", sens, "cat " + "." * 8000 + " k", "search")
timed("X3", arch, "tar" + "\t" * 32000, "finditer")
' 2>&1)

_row() { # name, description, expected
  begin_test "$2"
  got=$(printf '%s\n' "$rows" | sed -n "s/^$1 //p")
  if [ "$got" = "$3" ]; then pass; else fail "got: $got"; fi
}
_row X1 'X1 _READER_ARGS on cat + 16000x(quote,backslash): CPU under bound' ok
_row X2 'X2 _SENSITIVE_NAME_RE on 8000 dots: CPU under bound'               ok
_row X3 'X3 _ARCHIVE_STDOUT_RE on tar + 32000 tabs: CPU under bound'        ok

# Fixed equality: the previous _READER_ARGS (embedded) and the shipped one give the same match
# spans and group(2) on each string. Prints "<n> same|DIFF ..." per string.
eq=$(F="$REPO_DIR/hooks/safety-detect.py" python3 -I -c '
import os, re
src = open(os.environ["F"]).read()
m = re.search(r"^_READER_ARGS = (r\"\"\".*?\"\"\")$", src, re.M)
new = eval(m.group(1))
old = r"""[ \t]+((?:"(?:[^"\\\n]|\\.)*"|\x27[^\x27\n]*\x27|\\\n|&(?!&)|[^|;&"\x27\n)]|["\x27])*)"""
R = r"\b(?P<tool>cat|grep|sed|head)\b"
ro, rn = re.compile(R + old), re.compile(R + new)
cases = [
  "cat a b", "cat \x27a b\x27 c", "cat \"a b\" c", "cat a\\\nb", "cat a\\\r\nb", "cat a & b", "cat a && b",
  "echo $(cat a b)", "cat \"unterminated", "cat \x27unterminated", "cat a\"b", "cat \"a\\\"b\" c",
  "cat \"\\", "cat \"\\\"\\", "cat \"a\nb\" c", "grep -r \"x\" \x27y\x27 z.pem", "sed \"s/a/b/\" f \"g",
  "cat \"a\\\nb\"", "cat \"a\" \"b", "head -n1 \"a\x27b\" c; cat d",
]
for n, s in enumerate(cases, 1):
    a = [(x.span(), x.span(2), x.group("tool")) for x in ro.finditer(s)]
    b = [(x.span(), x.span(2), x.group("tool")) for x in rn.finditer(s)]
    print(n, "same" if a == b else "DIFF %r %r" % (a, b))
' 2>&1)
begin_test "Q1 _READER_ARGS: 20 fixed strings give the same spans and group(2) as the previous pattern"
case "$(printf '%s\n' "$eq" | grep -c ' same$')" in 20) pass ;; *) fail "got: $eq" ;; esac

# The cmd-normalize.sh trailing-whitespace trims are NOT covered here: every anchored/regex trim tried
# for them (PR #412) failed on glibc (quadratic) or on Windows Git Bash (multibyte torn); the trims keep
# their original glob form and are follow-up work (KNOWN-ISSUES #10). Their rows (X5, X6, X7, X8, E5,
# E6, T1) are in the handoff of 2026-12-08, not here.

# safety.sh end to end under a child kill; payload built in python from env CMD / CMDKIND.
# E1 (grep + tabs + zz.pem) is not here: it needs the masked-grep rewrite (KNOWN-ISSUES #10, PR-B).
# Prints "rc=<n> out=<stdout>" or "timeout". The long command is built in python, never in shell.
_e2e() { # kind
  # BASHBIN: a bare "bash" resolves to the WSL stub on Windows runners; use this shell's own.
  REPO="$REPO_DIR" BASHBIN="$BASH" KILL="$_KILL_E2E" KIND="$1" python3 -I -c '
import json, os, subprocess
n = 32000; T = "\t"
cmds = {
  "E3": "cat " + "." * n + " zz.pem",
  "E4": "tar" + T * n + "-xOf a.tar zz.pem",
  "E4b": "tar" + T * n + "-xf a.tar zz.pem",
  "E9": "cat id_rsa.pub*x.pem",
}
payload = json.dumps({"tool_name": "Bash", "tool_input": {"command": cmds[os.environ["KIND"]]}})
env = dict(os.environ, SUPERCHARGER_DETECT_BUDGET_S="0")
try:
    r = subprocess.run([os.environ["BASHBIN"], os.environ["REPO"] + "/hooks/safety.sh"], input=payload, env=env,
                       capture_output=True, text=True, timeout=float(os.environ["KILL"]))
    print("rc=%d out=%s" % (r.returncode, r.stdout.strip()))
except subprocess.TimeoutExpired:
    print("timeout")
' 2>&1
}

begin_test "E3 safety.sh: cat + 32000 dots + zz.pem finishes and denies zz.pem"
out=$(_e2e E3)
case "$out" in rc=2*deny*zz.pem*) pass ;; *) fail "got: ${out:0:300}" ;; esac

begin_test "E4 safety.sh: tar + 32000 tabs + -xOf a.tar zz.pem denies the archive member printed to stdout"
out=$(_e2e E4)
case "$out" in rc=2*deny*"archive member printed to stdout"*) pass ;; *) fail "got: ${out:0:300}" ;; esac

begin_test "E4b safety.sh: tar + 32000 tabs + -xf a.tar zz.pem (extract, no stdout) is allowed"
out=$(_e2e E4b)
case "$out" in rc=0*) case "$out" in *deny*) fail "got: ${out:0:300}" ;; *) pass ;; esac ;; *) fail "got: ${out:0:300}" ;; esac

begin_test "E9 safety.sh: cat id_rsa.pub*x.pem still denies *x.pem (.pub branch of the name anchor)"
out=$(_e2e E9)
case "$out" in rc=2*deny*'*x.pem'*) pass ;; *) fail "got: ${out:0:300}" ;; esac

begin_test "T2 prelude ( cmd   ) (( cmd  )) { cmd ;  } and all-space normalize to literal values"
_t2=$(REPO="$REPO_DIR" "$BASH" -c 'source "$REPO/hooks/cmd-normalize.sh"; for c in "( cmd   )" "(( cmd  ))" "{ cmd ;  }" "   "; do printf "[%s]" "$(normalize_cmd "$c")"; done')
case "$_t2" in "[cmd ][cmd ][cmd ][]") pass ;; *) fail "got: $_t2" ;; esac

report
