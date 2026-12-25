#!/usr/bin/env bash
# Leading-whitespace trim in hooks/cmd-normalize.sh (KNOWN-ISSUES #10): the old idiom
# X="${X#"${X%%[![:space:]]*}"}" is quadratic on a long leading run. _sc_ltrim_into is glob-only
# (a regex [[:space:]] matches byte A0 on Windows, the glob does not) and O(n log n).
# Covers the helper definition and its call sites (E2). SC_HOOKS_DIR-style override: SC_CMD_NORMALIZE points at a copy;
# the L2 lint reads safety.sh and agent-allowlist-guard.sh from the same directory.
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

# --- call sites (KNOWN-ISSUES #10, E2): each site that trimmed with the old idiom, 131072-char run -----------------
# Child shell per row: source SRC; read the NUL-terminated input from stdin; run the entry; exact output, child CPU under _CPU.
_site_rows() { # locale -> "name ok|bad:...|slow:..." per row
  SRC="$SRC" BASHBIN="$BASH" LCV="$1" CPU="$_CPU" python3 -I -c '
import os, subprocess
try:
    import resource
except ImportError:
    resource = None
N = 131072
S = " " * N
T = "\t" * N
ENT = {
  "pre": "_sc_wrapper_prelude_into \"$v\"; printf %s \"$_SC_WP\"",
  "norm": "normalize_cmd \"$v\"",
  "hoist": "sc_hoist_global_opts_into \"$v\"; printf %s \"$_SC_GO\"",
  "split": "split_segments \"$v\"",
}
K = " ; kubectl get pods"
rows = [
  ("P1", "pre", "(" + S + "cat x)", "cat x"),
  ("P1b", "pre", "if" + S + "cat x", "cat x"),
  ("P2", "pre", "chroot" + S + "/srv cat x", "cat x"),
  ("P3", "pre", "chroot -u" + S + "bob /srv cat x", "cat x"),
  ("P4", "pre", "runuser" + S + "-u bob cat x", "cat x"),
  ("P5", "pre", "runuser -u" + S + "bob cat x", "cat x"),
  ("P6", "pre", "sudo -E" + S + "cat x", "cat x"),
  ("P7", "pre", "script -c" + S + "\x27cat x\x27 /dev/null", "cat x  /dev/null"),
  ("P8", "pre", "xargs -a" + S + "f cat x", "cat x < f"),
  ("P9", "pre", "nice -n" + S + "5 cat x", "cat x"),
  ("P10", "pre", "git" + S + "status", "git status"),
  ("P11", "pre", "git -C" + S + "/r status", "git status"),
  ("N1", "norm", S + "cat x", "cat x\n"),
  ("H1", "hoist", "kubectl --insecure-skip-tls-verify" + S + "get pods", "kubectl --insecure-skip-tls-verify" + S + "get pods" + K),
  ("H2", "hoist", "kubectl -n" + S + "prod get pods", "kubectl -n" + S + "prod get pods" + K),
  ("H2t", "norm", "kubectl -n" + T + "prod get pods", None),
  ("S1", "split", S + "cat x", "cat x\n"),
]
for name, kind, inp, want in rows:
    cmd = "source \"$SRC\"; IFS= read -r -d \"\" v; " + ENT[kind]
    env = dict(os.environ, LC_ALL=os.environ["LCV"])
    before = resource.getrusage(resource.RUSAGE_CHILDREN) if resource else None
    try:
        r = subprocess.run([os.environ["BASHBIN"], "-c", cmd, "_"], env=env, input=(inp + "\0").encode(), capture_output=True, timeout=20)
    except subprocess.TimeoutExpired:
        print(name, "slow:timeout"); continue
    if resource:
        a = resource.getrusage(resource.RUSAGE_CHILDREN)
        cpu = (a.ru_utime - before.ru_utime) + (a.ru_stime - before.ru_stime)
    else:
        cpu = 0
    out = r.stdout.decode("utf-8", "replace")
    if want is None:
        ok = out.endswith(K + "\n") and out.startswith(inp)
    else:
        ok = out == want
    if not ok: print(name, "bad:" + repr(out[:60]))
    else: print(name, "ok" if cpu < float(os.environ["CPU"]) else "slow:%.2f" % cpu)
' 2>&1
}
_SITE_DESC="P1 (( + run + cat x)|P1b if + run|P2 chroot + run|P3 chroot -u + run|P4 runuser + run|P5 runuser -u + run|P6 sudo -E + run|P7 script -c + run|P8 xargs -a + run|P9 nice -n + run|P10 git + run|P11 git -C + run|N1 normalize_cmd run + cat x|H1 hoist kubectl flag + run|H2 hoist kubectl -n + run|H2t normalize_cmd kubectl -n + tabs|S1 split_segments run + cat x"
for _lc in $_LCS; do
  _srows=$(_site_rows "$_lc")
  _oldifs=$IFS; IFS='|'
  for _d in $_SITE_DESC; do
    IFS=$_oldifs
    _id=${_d%% *}
    begin_test "CS $_id ($_lc): ${_d#* }: exact output, CPU under bound"
    got=$(printf '%s\n' "$_srows" | sed -n "s/^$_id //p")
    if [ "$got" = ok ]; then pass; else fail "got: ${got:-<no row>} | ${_srows:0:200}"; fi
    IFS='|'
  done
  IFS=$_oldifs
done

# differential: the old idiom and the helper at the shape each site uses, in the same child shell
NBSP=$'\302\240'
_diff() { # name, input
  for _lc in $_LCS; do
    begin_test "CD $1 ($_lc): helper equals the old idiom"
    got=$(printf '%s\0' "$2" | LC_ALL="$_lc" SRC="$SRC" "$BASH" -c 'source "$SRC"; IFS= read -r -d "" s; old="${s#"${s%%[![:space:]]*}"}"; _sc_ltrim_into "$s"; [ "$old" = "$_SC_LT" ] && echo same || echo "differ old=[$old] new=[$_SC_LT]"' 2>&1)
    if [ "$got" = same ]; then pass; else fail "$got"; fi
  done
}
_diff nbsp-slash "$NBSP/a"
_diff tabs $'\t\t\tx'
_diff newlines $'\n\nx'
_diff cr-vt-ff $'\r\v\f x'
_diff empty ''
_diff all-whitespace $' \t\n\r\v\f '
_diff ideographic-space $'\343\200\200x'
_diff nel $'\302\205x'
begin_test "CD lone-xA0 (report only): lone byte A0 + x, old idiom vs helper"
for _lc in $_LCS; do
  got=$(printf '\240x\0' | LC_ALL="$_lc" SRC="$SRC" "$BASH" -c 'source "$SRC"; IFS= read -r -d "" s; old="${s#"${s%%[![:space:]]*}"}"; _sc_ltrim_into "$s"; [ "$old" = "$_SC_LT" ] && echo same || echo differ' 2>&1)
  echo "    ($_lc: lone A0 $got)"
done
pass

# hoist: an all-whitespace rest keeps the run in `used` and leaves tok empty (literal expectations, taken from the old tree)
_hoist() { # name, locale, input, expected
  begin_test "CH $1 ($2): hoist output exact"
  got=$(printf '%s\0' "$3" | LC_ALL="$2" SRC="$SRC" "$BASH" -c 'source "$SRC"; IFS= read -r -d "" v; sc_hoist_global_opts_into "$v"; printf "[%s]" "$_SC_GO"' 2>&1)
  if [ "$got" = "[$4]" ]; then pass; else fail "got: $got want: [$4]"; fi
}
for _lc in $_LCS; do
  _hoist ws-value "$_lc" 'kubectl -n     ' 'kubectl -n      ; kubectl '
  _hoist ws-flag "$_lc" 'kubectl --foo     ' 'kubectl --foo      ; kubectl '
  _hoist tab-value "$_lc" $'kubectl -n\t\t\tprod get pods' $'kubectl -n\t\t\tprod get pods ; kubectl get pods'
done
begin_test "CH used+= shape: all-whitespace and mixed rest, helper form equals the old form"
got=$(SRC="$SRC" "$BASH" -c '
source "$SRC"; bad=""
for rest in "" "   " $'"'"'\t \n'"'"' "  x" "x" $'"'"'\r\v\f y z'"'"'; do
  tok="${rest#"${rest%%[![:space:]]*}"}"; used="${rest%"$tok"}"
  _sc_ltrim_into "$rest"; tok2=$_SC_LT; used2="${rest%"$tok2"}"
  [ "$tok|$used" = "$tok2|$used2" ] || bad="$bad [$rest]"
done
echo "bad=[$bad]"' 2>&1)
if [ "$got" = "bad=[]" ]; then pass; else fail "$got"; fi

# --- per-option loops (M1, R2, R3): an ASCII gap under 8192 chars must not reach the helper, and the walk costs no more than the old idiom ---
# The helper copies its argument; per option on a long command that doubled the cost of the loop. Each row counts helper
# calls (a wrapper around the real one) on a single-separator command: any call means a site lost its one-char arm.
_cn_rows() { # locale -> "id n=<calls> out=[...]" per row
  LC_ALL="$1" SRC="$SRC" "$BASH" -c '
source "$SRC"
eval "_lt_orig() $(declare -f _sc_ltrim_into | sed 1d)"
_sc_ltrim_into() { _n=$((_n + 1)); _lt_orig "$@"; }
r() { _n=0; _sc_wrapper_prelude_into "$2"; printf "%s n=%s out=[%s]\n" "$1" "$_n" "$_SC_WP"; }
r CN1 "( cat x)"
r CN2 "chroot /srv cat x"
r CN3 "chroot -u bob /srv cat x"
r CN4 "runuser -u bob cat x"
r CN5 "nice -n 5 cat x"
r CN6 "script -c '"'"'cat x'"'"' /dev/null"
r CN7 "xargs -a f cat x"
r CN8 "$(printf "git -C\t/r\tstatus")"
g8=$(printf " \t \t \t \t"); s1023=$(printf "%1023s" ""); s1024=$(printf "%1024s" "")
r CN9 "nice  -n  5  cat x"
r CN10 "nice${g8}-n${g8}5${g8}cat x"
r CN11 "git        -C        /r        status"
r CN12 "chroot  -u  bob  /srv  cat x"
r CN13 "runuser  -u  bob  cat x"
r CN14 "(  cat x)"
r CN15 "script  -c  '"'"'cat x'"'"' /dev/null"
r CN16 "xargs  -a  f  cat x"
r CN17 "nice -n${s1023}5 cat x"
r CN18 "nice -n${s1024}5 cat x"
s1025=$(printf "%1025s" ""); s2000=$(printf "%2000s" ""); s8191=$(printf "%8191s" ""); s8192=$(printf "%8192s" "")
r CN19 "nice -n${s1025}5 cat x"
r CN20 "nice -n${s2000}5 cat x"
r CN21 "nice -n${s8191}5 cat x"
r CN22 "nice -n${s8192}5 cat x"
r CN23 "nice${s2000}-n${s2000}5${s2000}cat x"
r CN24 "git${s2000}-C${s2000}/r${s2000}status"
r CN25 "chroot${s1025}-u${s1025}bob${s1025}/srv${s1025}cat x"
r CN26 "(${s8191}cat x)"
' 2>&1
}
_CN_WANT='CN1 n=0 out=[cat x]
CN2 n=0 out=[cat x]
CN3 n=0 out=[cat x]
CN4 n=0 out=[cat x]
CN5 n=0 out=[cat x]
CN6 n=0 out=[cat x  /dev/null]
CN7 n=0 out=[cat x < f]
CN8 n=0 out=[git status]
CN9 n=0 out=[cat x]
CN10 n=0 out=[cat x]
CN11 n=0 out=[git status]
CN12 n=0 out=[cat x]
CN13 n=0 out=[cat x]
CN14 n=0 out=[cat x]
CN15 n=0 out=[cat x  /dev/null]
CN16 n=0 out=[cat x < f]
CN17 n=0 out=[cat x]
CN18 n=0 out=[cat x]
CN19 n=0 out=[cat x]
CN20 n=0 out=[cat x]
CN21 n=0 out=[cat x]
CN22 n=1 out=[cat x]
CN23 n=0 out=[cat x]
CN24 n=0 out=[git status]
CN25 n=0 out=[cat x]
CN26 n=0 out=[cat x]'
_CN_DESC="CN1 ( cat x|CN2 chroot /srv|CN3 chroot -u bob /srv|CN4 runuser -u bob|CN5 nice -n 5|CN6 script -c|CN7 xargs -a f|CN8 git -C<tab>/r<tab>|CN9 nice -n 5, 2-space gaps|CN10 nice -n 5, 8-char space/tab gaps|CN11 git -C /r, 8-space gaps|CN12 chroot -u bob /srv, 2-space gaps|CN13 runuser -u bob, 2-space gaps|CN14 ( cat x), 2-space gap|CN15 script -c, 2-space gaps|CN16 xargs -a f, 2-space gaps|CN17 nice -n + 1023-space gap (under the probe)|CN18 nice -n + 1024-space gap (second probe, no helper)|CN19 nice -n + 1025-space gap|CN20 nice -n + 2000-space gap|CN21 nice -n + 8191-space gap (under the second probe)|CN22 nice -n + 8192-space gap (helper once)|CN23 nice -n 5, 2000-space gaps|CN24 git -C /r, 2000-space gaps|CN25 chroot -u bob /srv, 1025-space gaps|CN26 ( + 8191 spaces + cat x)"
for _lc in $_LCS; do
  _cn=$(_cn_rows "$_lc")
  _oldifs=$IFS; IFS='|'
  for _d in $_CN_DESC; do
    IFS=$_oldifs
    _id=${_d%% *}
    begin_test "CN $_id ($_lc): ${_d#* }: exact output, helper call count"
    got=$(printf '%s\n' "$_cn" | grep "^$_id ")
    want=$(printf '%s\n' "$_CN_WANT" | grep "^$_id ")
    if [ "$got" = "$want" ]; then pass; else fail "got: ${got:-<no row>} want: $want"; fi
    IFS='|'
  done
  IFS=$_oldifs
done

# Timing: `nice ` + `-n 5 ` x K through the prelude vs the old idiom walking the same string, CPU of each child.
# The walk is quadratic in K for both (each step copies the rest), so the bound is relative: prelude <= max(0.3 s, 1.5 x old).
# Measured macOS bash 3.2: fixed 0.97x the old walk, the E2 helper-per-option form 2.0x.
_tl() { # locale, K [, gap: default one space]
  begin_test "TL nice -n 5 x $2 ($1)${3:+, ${#3}-space gaps}: prelude CPU within 1.5x the old-idiom walk"
  local res
  res=$(SRC="$SRC" BASHBIN="$BASH" LCV="$1" K="$2" SEP="${3:- }" python3 -I -c '
import os, subprocess
try:
    import resource
except ImportError:
    resource = None
body = "source \"$SRC\"; s=\"nice$SEP\"; i=0; while [ $i -lt $K ]; do s+=\"-n${SEP}5${SEP}\"; i=$((i+1)); done; s+=\"cat x\"; "
pre = body + "_sc_wrapper_prelude_into \"$s\"; printf %s \"$_SC_WP\""
ref = body + ("c=${s#nice$SEP}; while :; do c=\"${c#\"${c%%[![:space:]]*}\"}\"; case \"$c\" in -*) t=\"${c%%[[:space:]]*}\"; c=\"${c#\"$t\"}\"; "
              "c=\"${c#\"${c%%[![:space:]]*}\"}\"; t=\"${c%%[[:space:]]*}\"; c=\"${c#\"$t\"}\" ;; *) break ;; esac; done; printf %s \"$c\"")
def cpu(cmd):
    env = dict(os.environ, LC_ALL=os.environ["LCV"])
    b = resource.getrusage(resource.RUSAGE_CHILDREN) if resource else None
    r = subprocess.run([os.environ["BASHBIN"], "-c", cmd], env=env, capture_output=True, timeout=120)
    if not resource: return r.stdout, 0.0
    a = resource.getrusage(resource.RUSAGE_CHILDREN)
    return r.stdout, (a.ru_utime - b.ru_utime) + (a.ru_stime - b.ru_stime)
# Median of 3 pairs against the bound, for CPU noise on CI runners (C.utf8, 1.78 s against 1.76 s). Not best of 3: the
# 1024-gap regressions sit near 1.5x, and any-pass would let them through; 2 of 3 must be within the bound.
runs = []
for _ in range(3):
    po, pt = cpu(pre); ro, rt = cpu(ref)
    if po != b"cat x" or ro != b"cat x": break
    runs.append((pt / max(0.3, 1.5 * rt), pt, rt))
else: _, pt, rt = sorted(runs)[1]
if po != b"cat x" or ro != b"cat x": print("WRONG pre=%r ref=%r" % (po[:40], ro[:40]))
elif pt > max(0.3, 1.5 * rt): print("SLOW prelude %.2fs old walk %.2fs" % (pt, rt))
else: print("OK")
' 2>&1)
  if [ "$res" = OK ]; then pass; else fail "$res"; fi
}
_tl C 3000
[ -n "$_UTF" ] && _tl "$_UTF" 1000
# R2: a gap of 2+ chars skipped the one-char arm and paid the helper's copy per option (2.2-2.7x the old walk).
_tl C 3000 '  '
[ -n "$_UTF" ] && _tl "$_UTF" 1000 '  '
# R3: a gap of 1024+ called the helper per option (1.8x the old walk in C at 1024-1025, past the 15 s timeout end to end).
_tl C 120 "$(printf '%1024s' '')"
_tl C 85 "$(printf '%2048s' '')"
# Non-ASCII gaps of 1000-1399 take the old two-step strip (exact; the helper was 1.56x the walk at 1024 x U+3000).
_u=$(printf '%1024s' ''); _u=${_u// /$'\343\200\200'}
[ -n "$_UTF" ] && _tl "$_UTF" 40 "$_u"
# --- per-option arm (R2): the first cmd arm equals the old idiom for every run under 1024 chars, and all 11 sites share it --
# The arm decides on a 1024-char probe, which can be valid UTF-8 while the whole string is not; a short non-ASCII run therefore
# keeps the old two-step strip. Corpus: runs at 0-3, 8, 63/64, 1022-1025 of ASCII, NBSP, U+3000, U+0085, lone A0, then tails with
# multibyte and invalid bytes near and past the probe. Runs of 1024+ with non-ASCII spaces go to the helper (R1 C1, not claimed here).
_fa=$(mktemp "${TMPDIR:-/tmp}/ltfaXXXXXX")
python3 -I -c '
import random, sys
random.seed(13)
A = [b" ", b"\t", b"\n", b"\r", b"\v", b"\f"]
M = [" ".encode(), "　".encode(), "\u0085".encode(), b"\xa0"]
T = [b"", b"x", b"\xc3\xa9b", "　y".encode(), b"\xa0z", b"\xffq", b"-n 5"]
out = []
for _ in range(3000):
    L = random.choice([0, 1, 2, 3, 8, 63, 64, 1022, 1023, 1024, 1025])
    p = random.choice([0, 0, 0.1, 1.0]) if L < 1024 else 0
    run = b"".join(random.choice(M) if random.random() < p else random.choice(A) for _ in range(L))
    s = run + random.choice(T if L < 1023 else T[:3] + T[5:]) + b"b" * random.choice([0, 70, 1100])
    if random.random() < 0.4: s += random.choice([b"\xff", b"\xa0", b"\xc3", b"\xe3\x80"])
    out.append(s)
sys.stdout.buffer.write(b"\0".join(out) + b"\0")
' > "$_fa"
_arm=$(grep -m1 '^ *_lp=\${cmd:0:1024}' "$SRC" | sed 's/^ *//')
for _lc in $_LCS; do
  begin_test "F-A arm fuzz ($_lc): 3000 strings, the per-option arm equals the old idiom"
  got=$(LC_ALL="$_lc" SRC="$SRC" FA="$_fa" ARM="${_arm//cmd/X}" "$BASH" -c '
source "$SRC"; [ -n "$ARM" ] || { echo "no arm"; exit; }
eval "_fa_arm() { local _lp; $ARM; }"
n=0; bad=0
while IFS= read -r -d "" X; do
  n=$((n + 1)); old="${X#"${X%%[![:space:]]*}"}"; _fa_arm
  [ "$old" = "$X" ] || bad=$((bad + 1))
done < "$FA"
echo "n=$n bad=$bad"' 2>&1)
  if [ "$got" = "n=3000 bad=0" ]; then pass; else fail "got: ${got:0:120}"; fi
done
rm -f "$_fa"
# --- second probe (R3): runs at the edges of both probes (1023-1025, 8191-8193 chars), multibyte and invalid tails -------
# A run of 1024+ is probed again on 8192 chars. Invalid bytes put bash 3.2 in byte mode, where the probe can split a
# multibyte char at its end (\xc3\xa9 after 8191 spaces). Deterministic: 8k runs with invalid bytes cost ~1.7 s each
# under the old idiom in UTF-8, so the random F-A corpus stays under 1024 and these 48 strings pin the window edges.
_fw=$(mktemp "${TMPDIR:-/tmp}/ltfwXXXXXX")
python3 -I -c '
import sys
b = b"b" * 9000
V = (b"", b"x", b"-n 5", u"\u3000y".encode(), u"\u00a0y".encode())
out = []
for L in (1023, 1024, 1025, 8191, 8192, 8193):
    r = b" " * (L - 1) + b"\t"
    I = (b"\xffq", b"\xc3\xa9b\xff", b"\xe3\x80\xff", b"x" + b + b"\xff") if L < 8191 else (b"\xffq", b"\xc3\xa9b\xff") if L == 8191 else ()
    out += [r + t for t in V + I]
m = b" " * 1000 + u"\u00a0".encode() * 100
out += [m + b"x", m + b"x\xff", m + b"x" + b + b"\xff", b" " * 1000 + u"\u3000".encode() * 100 + b"y\xff"]
sys.stdout.buffer.write(b"\0".join(out) + b"\0")
' > "$_fw"
for _lc in $_LCS; do
  begin_test "F-W window edges ($_lc): 48 runs at 1023-1025 and 8191-8193 chars, and 1100 with NBSP/U+3000, the per-option arm equals the old idiom"
  got=$(LC_ALL="$_lc" SRC="$SRC" FW="$_fw" ARM="${_arm//cmd/X}" "$BASH" -c '
set -u; source "$SRC"; [ -n "$ARM" ] || { echo "no arm"; exit; }
eval "_fw_arm() { local _lp; $ARM; }"
n=0; bad=0
while IFS= read -r -d "" X; do
  n=$((n + 1)); old="${X#"${X%%[![:space:]]*}"}"; _fw_arm
  [ "$old" = "$X" ] || bad=$((bad + 1))
done < "$FW"
echo "n=$n bad=$bad"' 2>&1)
  if [ "$got" = "n=48 bad=0" ]; then pass; else fail "got: ${got:0:120}"; fi
done
rm -f "$_fw"
begin_test "L3 lint: the 11 per-option arms are the first cmd arm with only the variable changed (cmd x5, _cr x4, _g_rest x2)"
got=$(SRC="$SRC" ARM="$_arm" python3 -I -c '
import os
s, a = open(os.environ["SRC"]).read(), os.environ["ARM"]
print(" ".join("%s=%d" % (v, s.count(a.replace("cmd", v))) for v in ("cmd", "_cr", "_g_rest")) if a else "no arm")
' 2>&1)
if [ "$got" = "cmd=5 _cr=4 _g_rest=2" ]; then pass; else fail "got: $got"; fi
# --- lint: the old leading-trim idiom is gone from every hook that sources the helper --------------------------------
begin_test "L2 lint: no old leading-trim idiom in cmd-normalize.sh, safety.sh, agent-allowlist-guard.sh"
_hd=$(dirname "$SRC")
_l=$(grep -nE '#"\$\{[A-Za-z_][A-Za-z0-9_]*%%\[!\[:space:\]\]\*\}"' "$SRC" "$_hd/safety.sh" "$_hd/agent-allowlist-guard.sh" || true)
if [ -z "$_l" ]; then pass; else fail "$_l"; fi

report
