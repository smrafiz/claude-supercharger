#!/usr/bin/env bash
# Trailing-whitespace trim in hooks/cmd-normalize.sh (KNOWN-ISSUES #10, bash trims): the old idiom
# X="${X%"${X##*[![:space:]]}"}" is quadratic on a long trailing run. _sc_rtrim_into is glob-only
# (a regex [[:space:]] matches byte A0 on Windows, the glob does not) and linear. Same results on valid input (invalid UTF-8 may differ: the helper never tears a character), linear time.
# SC_CMD_NORMALIZE overrides the file under test (mutation proofs point it at a copy).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
SRC="${SC_CMD_NORMALIZE:-$REPO_DIR/hooks/cmd-normalize.sh}"

echo "=== cmd-normalize.sh trailing trim: _sc_rtrim_into correct and linear ==="

_CPU=2
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _CPU=4 ;; esac

# --- helper unit rows -------------------------------------------------------------------------------
# LC_ALL=C: normalize_cmd runs in C; in a UTF-8 locale the glob may treat NBSP as space, as the old idiom does (F1).
_trim() { # prints "[<result>]"; the brackets keep trailing newlines
  LC_ALL=C SRC="$SRC" "$BASH" -c 'source "$SRC"; _sc_rtrim_into "$1"; printf "[%s]" "$_SC_RT"' _ "$1" 2>&1
}
_u() { # name, input, expected
  begin_test "U $1: _sc_rtrim_into"
  got=$(_trim "$2")
  if [ "$got" = "[$3]" ]; then pass; else fail "got: $got want: [$3]"; fi
}
NB=$'\302\240'
_u empty ''  ''
_u no-trailing-ws 'abc' 'abc'
_u all-spaces '     ' ''
_u all-tabs $'\t\t\t' ''
_u all-mixed $' \t \n\r ' ''
_u trailing-spaces 'ab   ' 'ab'
_u trailing-tabs $'ab\t\t\t' 'ab'
_u trailing-newlines $'ab\n\n\n' 'ab'
_u trailing-cr $'ab\r\r' 'ab'
_u trailing-mixed $'ab \t\r\n ' 'ab'
_u single-char 'a' 'a'
_u single-space ' ' ''
_u mid-ws-kept 'a  b  c  ' 'a  b  c'
_u nbsp-end "x$NB" "x$NB"
_u nbsp-then-space "x$NB " "x$NB"
_u multibyte-e 'caf'$'\303\251'' ' 'caf'$'\303\251'
_u multibyte-ja $'\346\227\245\346\234\254  ' $'\346\227\245\346\234\254'
_u leading-ws-kept '  ab  ' '  ab'
_u len2 'a ' 'a'
_u len2b '  ' ''
_u len3 'a  ' 'a'
_u len3b 'ab ' 'ab'
_u len3c '   ' ''
for _n in 1 2 3 4 5 7 8 9 15 16 17; do
  _sp=$(printf '%*s' "$_n" '')
  _u "run-$_n" "ab$_sp" 'ab'
  _u "run-$_n-allws" "$_sp" ''
done

# --- fuzz: helper == old idiom ------------------------------------------------------------------------
begin_test "F1 fuzz: 2000 strings over {a, space, tab, LF, CR, NBSP}: helper equals the old idiom"
_fz=$(mktemp "${TMPDIR:-/tmp}/trimfuzz.XXXXXX")
python3 -I -c '
import random, sys
random.seed(7)
al = ["a", " ", "\t", "\n", "\r", " "]
out = []
for _ in range(2000):
    out.append("".join(random.choice(al) for _ in range(random.randint(0, 24))))
sys.stdout.buffer.write("\0".join(out).encode("utf-8") + b"\0")
' > "$_fz"
_f=$(SRC="$SRC" FZ="$_fz" "$BASH" -c '
source "$SRC"; n=0; bad=0
while IFS= read -r -d "" s; do
  n=$((n + 1))
  old="${s%"${s##*[![:space:]]}"}"
  _sc_rtrim_into "$s"
  [ "$old" = "$_SC_RT" ] || bad=$((bad + 1))
done < "$FZ"
echo "n=$n bad=$bad"' 2>&1)
rm -f "$_fz"
if [ "$_f" = "n=2000 bad=0" ]; then pass; else fail "got: ${_f: -80}"; fi

# --- site rows: a 32000-char trailing run, output + CPU time of the child --------------------------------
# Entry points (hooks/cmd-normalize.sh): normalize_cmd (trim near the "Trim leading, then trailing"
# comment), split_segments (per-segment trim in its no-separator fast path), _sc_wrapper_prelude_into
# (the '((' '(' '{' arms). The unclosed rows (no `)`/`}`) are the ones whose trim sees the long run.
rows=$(SRC="$SRC" BASHBIN="$BASH" CPU="$_CPU" python3 -I -c '
import os, subprocess, time
try:
    import resource
except ImportError:
    resource = None  # native Windows python: no resource module, use wall time
N = 32000
S = " " * N
T = "\t" * N
SEG = "cat x\n"
rows = [
  ("S1", "norm", "cat x" + S, "cat x\n"),
  ("S2", "seg", "cat x" + S, "cat x\n"),
  ("S3", "pre", "(cat x" + S + ")", "cat x" + S),
  ("S4", "pre", "((cat x" + S + "))", "cat x" + S),
  ("S5", "pre", "{ cat x" + S + ";}", "cat x" + S),
  ("S6", "pre", "{ cat x" + T + "}", "cat x"),
  ("S7", "pre", "((cat x" + S, "cat x"),
  ("S8", "pre", "(cat x" + S, "cat x"),
  ("S9", "pre", "{ cat x" + S, "cat x"),
]
body = {
  "norm": "normalize_cmd \"$c\"",
  "seg": "split_segments \"$c\"",
  "pre": "_sc_wrapper_prelude_into \"$c\"; printf %s \"$_SC_WP\"",
}
cpu_max = float(os.environ["CPU"])
for name, kind, cmd, want in rows:
    script = "source \"$SRC\"; IFS= read -r -d \"\" c; " + body[kind]
    before = resource.getrusage(resource.RUSAGE_CHILDREN) if resource else None
    t0 = time.perf_counter()
    try:
        r = subprocess.run([os.environ["BASHBIN"], "-c", script], input=cmd.encode(), capture_output=True,
                           timeout=120, env=dict(os.environ))
        out = r.stdout.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        print(name, "slow:timeout"); continue
    if resource:
        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        cpu = (after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime)
    else:
        cpu = time.perf_counter() - t0
    if out != want:
        print(name, "bad:" + repr(out[:40]))
    else:
        print(name, "ok" if cpu < cpu_max else "slow:%.2f" % cpu)
' 2>&1)
_site() { # row, description
  begin_test "$1 $2: correct output, CPU under bound"
  got=$(printf '%s\n' "$rows" | sed -n "s/^$1 //p")
  if [ "$got" = ok ]; then pass; else fail "got: $got"; fi
}
_site S1 'normalize_cmd cat x + 32000 spaces'
_site S2 'split_segments cat x + 32000 spaces'
_site S3 'prelude (cat x + 32000 spaces + )'
_site S4 'prelude ((cat x + 32000 spaces + ))'
_site S5 'prelude { cat x + 32000 spaces + ;}'
_site S6 'prelude { cat x + 32000 tabs + }'
_site S7 'prelude ((cat x + 32000 spaces, unclosed'
_site S8 'prelude (cat x + 32000 spaces, unclosed'
_site S9 'prelude { cat x + 32000 spaces, unclosed'

# --- static lint ---------------------------------------------------------------------------------------
begin_test "L1 lint: no old trailing-trim idiom in cmd-normalize.sh or agent-allowlist-guard.sh"
_l=$(grep -nE '%"\$\{[A-Za-z_][A-Za-z0-9_]*##\*\[!\[:space:\]\]\}"' "$SRC" "$(dirname "$SRC")/agent-allowlist-guard.sh" || true)
if [ -z "$_l" ]; then pass; else fail "$_l"; fi

report
