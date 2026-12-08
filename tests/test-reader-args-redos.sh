#!/usr/bin/env bash
# Detector regexes and bash trims that went quadratic (2026-12-08, KNOWN-ISSUES #10): _READER_ARGS on
# `"\` runs, _SENSITIVE_NAME_RE on a long name run, _ARCHIVE_STDOUT_RE on a whitespace run after tar,
# and the cmd-normalize.sh trailing-whitespace trims. Same verdicts, linear time.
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

# normalize_cmd CPU on a long trailing-whitespace run (was quadratic in the trailing trim).
_norm_cpu() { # shell snippet that sets C; the long command is built inside the child bash (tiny argv/env)
  # CPU = bash's own user+sys from its `time` keyword (portable: no resource module). "<rc> <cpu>"
  REPO="$REPO_DIR" BASHBIN="$BASH" BUILD="$1" FN="${2:-normalize_cmd}" python3 -I -c '
import os, subprocess
prog = "FN=" + os.environ["FN"] + "; source \"$REPO/hooks/cmd-normalize.sh\"; eval \"$BUILD\"; TIMEFORMAT=\"%U %S\"; time { $FN \"$C\" >/dev/null; }"
r = subprocess.run([os.environ["BASHBIN"], "-c", prog], capture_output=True, text=True, timeout=120)
try:
    u, s = r.stderr.strip().splitlines()[-1].split()
    print("%d %.2f" % (r.returncode, float(u) + float(s)))
except Exception:
    print("%d error %r" % (r.returncode, r.stderr[-200:]))
' 2>&1
}
_norm_ok() { # "<rc> <cpu>" -> pass/fail against the bound
  case "$1" in "0 "*) _s="${1#0 }"; if python3 -I -c "import sys; sys.exit(0 if float('$_s') < (1 if '$_CPU' == '0.5' else 4) else 1)"; then pass; else fail "cpu ${_s}s"; fi ;; *) fail "got: $1" ;; esac
}
begin_test "X5 normalize_cmd: cat + 32000 trailing spaces under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="cat$(printf "%32000s" "")"')"

# X6 is a Linux/glibc probe (regexec may be quadratic on [[:space:]]+$ with a long run in the MIDDLE);
# X6a is the regression row for the intermediate `[[:space:]]+$` trim on glibc (it failed ubuntu CI at
# 5.94 s CPU). X6a/X6b still pass on the pristine 6a2fc62f tree (old glob trim), so they guard against
# reintroducing a regex trim, not against the original quadratic glob.
begin_test "X6a normalize_cmd: cat + 32000 spaces + x (run in the middle) under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="cat$(printf "%32000s" "")x"')"
begin_test "X6b normalize_cmd: cat + 16000x(space,a) alternating under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="cat$(printf " a%.0s" $(seq 1 16000))"')"

# X7 pins the trailing-whitespace trim in split_segments (cmd-normalize.sh:1261). Not reachable via
# safety.sh because normalize_cmd trims first; defence in depth.
begin_test "X7 split_segments: cat x + 32000 trailing spaces under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="cat x$(printf "%32000s" "")"' split_segments)"

# X8 pins the group-prelude trims (cmd-normalize.sh:268-270): `( cmd` + a long trailing run.
# A flat `( cat x<spaces>` is trimmed earlier (line ~600), so each row nests the run inside a group
# to reach its own site.
begin_test "X8 normalize_cmd: ( cat x + 32000 trailing spaces under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="( cat x$(printf "%32000s" "")"')"
begin_test "X8a prelude site 268 ((  case: (( (( cat x )) + 32000 spaces + )) under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="(( (( cat x ))$(printf "%32000s" "")))"')"
begin_test "X8b prelude site 269 (  case: ( ( cat x ) + 32000 spaces + ) under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="( ( cat x )$(printf "%32000s" ""))"')"
begin_test "X8c prelude site 270 first trim ({ case: ( { cat x; } + 32000 spaces + ) under bound"
# shellcheck disable=SC2016  # snippet is eval'd by the child bash on purpose
_norm_ok "$(_norm_cpu 'C="( { cat x; }$(printf "%32000s" ""))"')"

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
  "E5": "{ cat x" + T * n + "}",
  "E6": "grep " + " " * n,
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

begin_test "E5 safety.sh: { cat x + 32000 tabs + } is allowed"
out=$(_e2e E5)
case "$out" in rc=0*) case "$out" in *deny*) fail "got: ${out:0:300}" ;; *) pass ;; esac ;; *) fail "got: ${out:0:300}" ;; esac

begin_test "E6 safety.sh: grep + 32000 spaces is allowed"
out=$(_e2e E6)
case "$out" in rc=0*) case "$out" in *deny*) fail "got: ${out:0:300}" ;; *) pass ;; esac ;; *) fail "got: ${out:0:300}" ;; esac

begin_test "E9 safety.sh: cat id_rsa.pub*x.pem still denies *x.pem (.pub branch of the name anchor)"
out=$(_e2e E9)
case "$out" in rc=2*deny*'*x.pem'*) pass ;; *) fail "got: ${out:0:300}" ;; esac

# T1 the linear trailing trims give identical normalize_cmd / split_segments output to the previous
# glob trim. The reference is the file under test with each new trim swapped for the old glob form.
_trim_dump() { # $1 = a cmd-normalize.sh; one line per input: both outputs, %q-quoted (shows tabs/NBSP)
  SRC="$1" "$BASH" -c '
source "$SRC"
sp() { printf "%*s" "$1" ""; }
set -- "" " " "   " $'"'"'\t\t'"'"' "(   " "{ x ;  " "x $(printf "\t\v\f\r") " "cat$(sp 40)" "cat$(sp 40)x" " a a a  " \
  $'"'"'x\n'"'"' $'"'"'x\n\n  '"'"' "$(printf "x\302\240 ")" "$(printf "\302\240")" "( cmd   )" "(( cmd  ))" "{ cmd ;  }" \
  "{ cmd   ;   }  " "(  )" "(( ))" "{ }" "{  ;  }" "cat x  ; ls   "
for c in "$@"; do printf "%q|%q\n" "$(normalize_cmd "$c")" "$(split_segments "$c")"; done' 2>&1
}
_old_src=$(mktemp "${TMPDIR:-/tmp}/cmdnorm-old.XXXXXX")
python3 -I -c '
import sys
s = open(sys.argv[1], newline="").read()
for v in ("cmd", "seg"):
    new = "if [[ \"$%s\" =~ [^[:space:]][[:space:]]*$ ]]; then %s=\"${%s:0:${#%s}-${#BASH_REMATCH[0]}+1}\"; else case \"$%s\" in *[![:space:]]*) ;; *) %s=\"\" ;; esac; fi" % ((v,) * 6)
    old = "%s=\"${%s%%\"${%s##*[![:space:]]}\"}\"" % (v, v, v)
    assert new in s
    s = s.replace(new, old)
open(sys.argv[2], "w", newline="").write(s)
' "$REPO_DIR/hooks/cmd-normalize.sh" "$_old_src"
begin_test "T1 trailing trims: normalize_cmd and split_segments equal the previous glob trim on 23 inputs"
_ta=$(_trim_dump "$_old_src"); _tb=$(_trim_dump "$REPO_DIR/hooks/cmd-normalize.sh")
if [ "$(printf '%s\n' "$_tb" | wc -l | tr -d ' ')" = 23 ] && [ "$_ta" = "$_tb" ]; then pass; else fail "old: $_ta new: $_tb"; fi
rm -f "$_old_src"

begin_test "T2 prelude ( cmd   ) (( cmd  )) { cmd ;  } and all-space normalize to literal values"
_t2=$(REPO="$REPO_DIR" "$BASH" -c 'source "$REPO/hooks/cmd-normalize.sh"; for c in "( cmd   )" "(( cmd  ))" "{ cmd ;  }" "   "; do printf "[%s]" "$(normalize_cmd "$c")"; done')
case "$_t2" in "[cmd ][cmd ][cmd ][]") pass ;; *) fail "got: $_t2" ;; esac

report
