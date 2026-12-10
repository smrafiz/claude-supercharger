#!/usr/bin/env bash
# Leading-whitespace trim in hooks/cmd-normalize.sh (KNOWN-ISSUES #10): the old idiom
# X="${X#"${X%%[![:space:]]*}"}" is quadratic on a long leading run. _sc_ltrim_into is glob-only
# (a regex [[:space:]] matches byte A0 on Windows, the glob does not) and O(n log n).
# This file covers the helper definition; call-site rows belong to the PR that wires them in.
# SC_CMD_NORMALIZE overrides the file under test (mutation proofs point it at a copy).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
SRC="${SC_CMD_NORMALIZE:-$REPO_DIR/hooks/cmd-normalize.sh}"

echo "=== cmd-normalize.sh leading trim: _sc_ltrim_into correct and linear ==="

_CPU=2
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _CPU=4 ;; esac
_UTF=$(locale -a 2>/dev/null | grep -i -m1 'utf-\{0,1\}8')
_LCS="C ${_UTF:+$_UTF}"

# --- helper unit rows -------------------------------------------------------------------------------
_trim() { # locale, input; prints "[<result>]"; the brackets keep trailing newlines
  LC_ALL="$1" SRC="$SRC" "$BASH" -c 'source "$SRC"; _sc_ltrim_into "$1"; printf "[%s]" "$_SC_LT"' _ "$2" 2>&1
}
_u() { # name, input, expected
  begin_test "U $1: _sc_ltrim_into"
  got=$(_trim C "$2")
  if [ "$got" = "[$3]" ]; then pass; else fail "got: $got want: [$3]"; fi
}
_u empty '' ''
_u no-leading-ws 'abc' 'abc'
_u all-spaces '   ' ''
_u all-tabs $'\t\t\t' ''
_u all-mixed $' \t\n\r\v\f' ''
_u leading-spaces '  ab' 'ab'
_u trailing-kept 'ab  ' 'ab  '
_u mid-and-ends '  a  b  ' 'a  b  '
_u single-space ' ' ''
_u e-acute $'\303\251' $'\303\251'
_u lead-e-acute $'  \303\251' $'\303\251'
_u lead-path '  /a' '/a'

# NBSP: byte-exact in C; in a UTF-8 locale the glob may call it a space, so compare to the old idiom in the same shell.
NB=$'\302\240'
begin_test "U nbsp-kept (C locale): NBSP + /a is not trimmed"
got=$(_trim C "$NB/a")
if [ "$got" = "[$NB/a]" ]; then pass; else fail "got: $got"; fi
if [ -n "$_UTF" ]; then
  begin_test "U nbsp (UTF-8 locale): helper equals the old idiom evaluated in the same shell"
  got=$(LC_ALL="$_UTF" SRC="$SRC" "$BASH" -c 'source "$SRC"; s="$1"; old="${s#"${s%%[![:space:]]*}"}"; _sc_ltrim_into "$s"; [ "$old" = "$_SC_LT" ] && echo same || echo "differ old=[$old] new=[$_SC_LT]"' _ "$NB/a" "$NB" 2>&1)
  if [ "$got" = same ]; then pass; else fail "$got"; fi
fi

# --- run lengths: ' '*N + 'ab' and ' '*N, N around every power of two up to 2^17 --------------------------
_runs=$(mktemp "${TMPDIR:-/tmp}/ltrunsXXXXXX")
python3 -I -c '
import sys
ns = {1,2,3,4,5,7,8,9,15,16,17}
for k in range(0, 18):
    for d in (-1, 0, 1):
        if (1 << k) + d >= 1: ns.add((1 << k) + d)
out = []
for n in sorted(ns):
    out += [" " * n + "ab", "ab", " " * n, ""]
sys.stdout.buffer.write(b"\0".join(s.encode() for s in out) + b"\0")
' > "$_runs"
for _lc in $_LCS; do
  begin_test "R run lengths 1..2^17+1 ($_lc): ' '*N+ab -> ab and ' '*N -> empty"
  got=$(LC_ALL="$_lc" SRC="$SRC" RUNS="$_runs" "$BASH" -c '
source "$SRC"; n=0; bad=""
while IFS= read -r -d "" in && IFS= read -r -d "" want; do
  n=$((n + 1)); _sc_ltrim_into "$in"
  [ "$_SC_LT" = "$want" ] || bad="$bad ${#in}"
done < "$RUNS"
echo "n=$n bad=[$bad]"' 2>&1)
  case "$got" in "n="[1-9]*" bad=[]") pass ;; *) fail "$got" ;; esac
done
rm -f "$_runs"

# --- timed rows: 131072 leading spaces / tabs, correct and under the CPU bound ----------------------------
_timed() { # name, locale, kind
  begin_test "T $1 ($2): 131072-char leading run is exact and fast"
  local res
  res=$(SRC="$SRC" BASHBIN="$BASH" LCV="$2" KIND="$3" CPU="$_CPU" python3 -I -c '
import os, subprocess, time
try:
    import resource
except ImportError:
    resource = None
N = 131072
ins = {"sp": " " * N + "ab", "tab": "\t" * N + "ab", "all": " " * N}
wants = {"sp": "ab", "tab": "ab", "all": ""}
k = os.environ["KIND"]
env = dict(os.environ, LC_ALL=os.environ["LCV"])
before = resource.getrusage(resource.RUSAGE_CHILDREN) if resource else None
t0 = time.perf_counter()
try:
    r = subprocess.run([os.environ["BASHBIN"], "-c", "source \"$SRC\"; IFS= read -r v; _sc_ltrim_into \"$v\"; printf \"[%s]\" \"$_SC_LT\""],
                       input=(ins[k] + "\n").encode(), capture_output=True, timeout=120, env=env)
except subprocess.TimeoutExpired:
    print("SLOW timeout"); raise SystemExit
if resource:
    a = resource.getrusage(resource.RUSAGE_CHILDREN)
    dt = (a.ru_utime - before.ru_utime) + (a.ru_stime - before.ru_stime)
else:
    dt = time.perf_counter() - t0
got = r.stdout.decode("utf-8", "replace")
if got != "[" + wants[k] + "]": print("WRONG", got[:60])
elif dt > float(os.environ["CPU"]): print("SLOW %.2fs" % dt)
else: print("OK")
' 2>&1)
  if [ "$res" = OK ]; then pass; else fail "$res"; fi
}
for _lc in $_LCS; do
  _timed spaces "$_lc" sp
  _timed tabs "$_lc" tab
  _timed all-whitespace "$_lc" all
done

# --- fuzz F-L: helper == old idiom -------------------------------------------------------------------------
_fz=$(mktemp "${TMPDIR:-/tmp}/ltfuzzXXXXXX")
python3 -I -c '
import random, sys
random.seed(11)
al = [" ", "\t", "\n", "\r", "\v", "\f", " ", "　", " ", "﻿", "a", "é", "/", "\\", "*", "[", "?", "\u0085", " "]
out = []
for _ in range(20000):
    out.append("".join(random.choice(al) for _ in range(random.randint(0, 16))))
sys.stdout.buffer.write("\0".join(out).encode("utf-8") + b"\0")
' > "$_fz"
for _lc in $_LCS; do
  begin_test "F-L fuzz ($_lc): 20000 strings, helper equals the old idiom"
  got=$(LC_ALL="$_lc" SRC="$SRC" FZ="$_fz" "$BASH" -c '
source "$SRC"; n=0; bad=0
while IFS= read -r -d "" s; do
  n=$((n + 1))
  old="${s#"${s%%[![:space:]]*}"}"
  _sc_ltrim_into "$s"
  [ "$old" = "$_SC_LT" ] || bad=$((bad + 1))
done < "$FZ"
echo "n=$n bad=$bad"' 2>&1)
  if [ "$got" = "n=20000 bad=0" ]; then pass; else fail "got: ${got: -80}"; fi
done
rm -f "$_fz"

report
