#!/usr/bin/env bash
# sc_record_blocked_file in hooks/lib-deny.sh (KNOWN-ISSUES #10): the basename line
# fp="${fp%/}"; fp="${fp##*/}"; fp="${fp##*\\}" is quadratic on a long last component and runs before the
# deny JSON prints. _sc_basename_into is glob + slices only and O(n log n).
# SC_LIB_DENY overrides the file under test (mutation proofs point it at a copy).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
LIB="${SC_LIB_DENY:-$REPO_DIR/hooks/lib-deny.sh}"

echo "=== lib-deny.sh basename: _sc_basename_into correct and linear ==="

_CPU=2
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _CPU=4 ;; esac
_UTF=$(locale -a 2>/dev/null | grep -i -m1 'utf-\{0,1\}8')
_LCS="C ${_UTF:+$_UTF}"

# --- unit rows ----------------------------------------------------------------------------------------
_bn() { # input -> "[<result>]"
  # 60 s cap: a removed bound check in _sc_basename_into never ends, and CI must fail rather than hang
  # The input goes over stdin, never argv or env: Git Bash rewrites a bare / (to C:/Program Files/Git/) and
  # path-like values on the way to native python, and argv is not UTF-8 clean there.
  printf '%s' "$1" | LC_ALL=C LIB="$LIB" BASHBIN="$BASH" python3 -I -c '
import os, subprocess, sys
try:
    r = subprocess.run([os.environ["BASHBIN"], "-c", "source \"$LIB\"; IFS= read -r -d \"\" v; _sc_basename_into \"$v\"; printf \"[%s]\" \"$_SC_BN\""], input=sys.stdin.buffer.read(), capture_output=True, timeout=60)
    sys.stdout.buffer.write(r.stdout + r.stderr)  # raw bytes: native Windows python would re-encode text as cp1252
except subprocess.TimeoutExpired:
    sys.stdout.write("HANG")
' 2>&1
}
_u() { # name, input, expected
  begin_test "U $1: _sc_basename_into"
  got=$(_bn "$2")
  if [ "$got" = "[$3]" ]; then pass; else fail "got: $got want: [$3]"; fi
}
_u empty '' ''
_u slash '/' ''
_u plain a a
_u abs /a/b b
_u abs-trailing-slash /a/b/ b
_u abs-two-trailing-slashes /a/b// ''
_u windows 'C:\x\y' y
_u mixed-bs-last 'a\b/c' c
_u mixed-slash-last 'a/b\c' c
_u trailing-backslash 'dir\' ''
_u unicode '/é/ü' 'ü'
_u trailing-spaces-kept '/x/id_rsa   ' 'id_rsa   '
_u double-slash '//' ''
_u a-slash 'a/' a

# --- hang rows: '/' + 'a'*(2^k+d), k 4..17, d -1,0,1; and a padded key path -----------------------------------
_hang=$(mktemp "${TMPDIR:-/tmp}/bnhangXXXXXX")
python3 -I -c '
import sys
out = []
for k in range(4, 18):
    for d in (-1, 0, 1):
        n = (1 << k) + d
        out += ["/" + "a" * n, "a" * n]
out += ["/Users/me/.ssh/id_rsa" + " " * 65536, "id_rsa" + " " * 65536]
sys.stdout.buffer.write(b"\0".join(s.encode() for s in out) + b"\0")
' > "$_hang"
for _lc in $_LCS; do
  begin_test "H hang rows ($_lc): long last components terminate and are correct"
  # A removed bound check in _sc_basename_into never ends: cap it so CI fails instead of hanging.
  got=$(LC_ALL="$_lc" LIB="$LIB" HG="$_hang" BASHBIN="$BASH" python3 -I -c '
import os, subprocess
child = r"""
source "$LIB"; n=0; bad=""
while IFS= read -r -d "" in && IFS= read -r -d "" want; do
  n=$((n + 1)); _sc_basename_into "$in"
  [ "$_SC_BN" = "$want" ] || bad="$bad ${#in}"
done < "$HG"
echo "n=$n bad=[$bad]"
"""
try:
    r = subprocess.run([os.environ["BASHBIN"], "-c", child], capture_output=True, timeout=60)
    print((r.stdout + r.stderr).decode("utf-8", "replace").strip())
except subprocess.TimeoutExpired:
    print("HANG")
' 2>&1)
  case "$got" in "n=43 bad=[]") pass ;; *) fail "$got" ;; esac
done
rm -f "$_hang"

# --- fuzz F-B: helper == old three-expansion line -------------------------------------------------------------
_fz=$(mktemp "${TMPDIR:-/tmp}/bnfuzzXXXXXX")
python3 -I -c '
import random, sys
random.seed(13)
al = [b"/", b"\\", b" ", b"a", "\u00e9".encode(), b"\t", b".", "\u00a0".encode(), b"~", b"*", b"[", b"]", b"?", b"\n"]
out = []
for _ in range(15000):
    out.append(b"".join(random.choice(al) for _ in range(random.randint(0, 14))))
for b in (b"\xff", b"a/\xff", b"\xc3", b"/\xc3/a", b"\xfe\\\xff", b"a\x80b/c\xc0"):
    out.append(b)
sys.stdout.buffer.write(b"\0".join(out) + b"\0")
' > "$_fz"
for _lc in $_LCS; do
  begin_test "F-B fuzz ($_lc): 15000 strings + invalid bytes, helper equals the old line"
  got=$(LC_ALL="$_lc" LIB="$LIB" FZ="$_fz" BASHBIN="$BASH" python3 -I -c '
import os, subprocess
child = r"""
source "$LIB"; n=0; bad=0
while IFS= read -r -d "" s; do
  n=$((n + 1))
  fp="$s"; fp="${fp%/}"; fp="${fp##*/}"; fp="${fp##*\\}"
  _sc_basename_into "$s"
  [ "$fp" = "$_SC_BN" ] || bad=$((bad + 1))
done < "$FZ"
echo "n=$n bad=$bad"
"""
try:
    # script over stdin, not -c: Windows command-line quoting mangles the \\ and " in it
    r = subprocess.run([os.environ["BASHBIN"], "-s"], input=child.encode(), capture_output=True, timeout=120)
    print((r.stdout + r.stderr).decode("utf-8", "replace").strip())
except subprocess.TimeoutExpired:
    print("HANG")
' 2>&1)
  if [ "$got" = "n=15006 bad=0" ]; then pass; else fail "got: ${got: -80}"; fi
done
rm -f "$_fz"

# --- sc_record_blocked_file end to end (T-D1..3) ---------------------------------------------------------------
# The recorded name stays UNTRIMMED. Child: source LIB, read the payload from stdin, record, then python reads the list file.
_rec() { # name, locale, kind (pad|long|longslash)
  begin_test "T-D $1 ($2): sc_record_blocked_file records the exact name and is fast"
  local res
  res=$(LIB="$LIB" BASHBIN="$BASH" LCV="$2" KIND="$3" CPU="$_CPU" python3 -I -c '
import json, os, shutil, subprocess, tempfile, time
try:
    import resource
except ImportError:
    resource = None
N = 131072
cases = {
  "pad": ("/x/.ssh/id_rsa" + " " * N, "id_rsa" + " " * N),
  "long": ("/x/" + "a" * N, "a" * N),
  "longslash": ("/x/" + "a" * N + "/", "a" * N),
}
fp, want = cases[os.environ["KIND"]]
state = tempfile.mkdtemp()
try:
    payload = json.dumps({"session_id": "s1", "tool_name": "Read", "tool_input": {"file_path": fp}})
    env = dict(os.environ, LC_ALL=os.environ["LCV"], SUPERCHARGER_STATE=state)
    before = resource.getrusage(resource.RUSAGE_CHILDREN) if resource else None
    t0 = time.perf_counter()
    try:
        r = subprocess.run([os.environ["BASHBIN"], "-c", "source \"$LIB\"; _INPUT=$(cat); sc_record_blocked_file"],
                           input=payload.encode(), capture_output=True, timeout=120, env=env)
    except subprocess.TimeoutExpired:
        print("SLOW timeout"); raise SystemExit
    if resource:
        a = resource.getrusage(resource.RUSAGE_CHILDREN)
        dt = (a.ru_utime - before.ru_utime) + (a.ru_stime - before.ru_stime)
    else:
        dt = time.perf_counter() - t0
    try:
        got = open(os.path.join(state, "scope", ".blocked-files-s1"), "rb").read().decode("utf-8", "replace")
    except OSError:
        got = "<no file>"
    if got != want + "\n": print("WRONG", repr(got[:40]), len(got))
    elif dt > float(os.environ["CPU"]): print("SLOW %.2fs" % dt)
    else: print("OK")
finally:
    shutil.rmtree(state, ignore_errors=True)
' 2>&1)
  if [ "$res" = OK ]; then pass; else fail "$res"; fi
}
for _lc in $_LCS; do
  _rec D1-padded-key "$_lc" pad
  _rec D2-long-component "$_lc" long
  _rec D3-long-trailing-slash "$_lc" longslash
done

begin_test "L lint: sc_record_blocked_file has no ##*/ strip"
_body=$(awk '/^sc_record_blocked_file\(\) \{/ {p=1} p {print} p && /^}/ {exit}' "$LIB")
if [ -n "$_body" ] && ! printf '%s\n' "$_body" | grep -qF '##*/'; then pass; else fail "missing function or old strip present"; fi

report
