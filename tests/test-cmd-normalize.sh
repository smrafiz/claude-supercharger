#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

LIB="$REPO_DIR/hooks/cmd-normalize.sh"

echo "=== Command Normalize Tests ==="

# shellcheck source=hooks/cmd-normalize.sh
. "$LIB"

# --- normalize_cmd ---

begin_test "normalize_cmd: trims leading whitespace"
OUT=$(normalize_cmd "   ls -la")
[ "$OUT" = "ls -la" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: trims trailing whitespace"
OUT=$(normalize_cmd "ls -la   ")
[ "$OUT" = "ls -la" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: strips leading backslash (PS1 escape)"
OUT=$(normalize_cmd '\ls -la')
[ "$OUT" = "ls -la" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: strips single sudo prefix"
OUT=$(normalize_cmd "sudo rm -rf /tmp/x")
[ "$OUT" = "rm -rf /tmp/x" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: strips command prefix"
OUT=$(normalize_cmd "command ls")
[ "$OUT" = "ls" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: strips env prefix AND inline env-vars (v2.6.80)"
OUT=$(normalize_cmd "env FOO=bar ls")
[ "$OUT" = "ls" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: strips bare inline env-var prefix (v2.6.80)"
OUT=$(normalize_cmd "PATH=/usr/bin ls")
[ "$OUT" = "ls" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: strips multiple chained inline env-vars (v2.6.80)"
OUT=$(normalize_cmd "FOO=bar PATH=/usr/bin BAZ=qux ls -la")
[ "$OUT" = "ls -la" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: strips nested sudo+command prefixes"
OUT=$(normalize_cmd "sudo command rm -rf /tmp/x")
[ "$OUT" = "rm -rf /tmp/x" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: collapses repeated spaces"
OUT=$(normalize_cmd "ls   -la    /tmp")
[ "$OUT" = "ls -la /tmp" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: leaves benign commands alone"
OUT=$(normalize_cmd "git status")
[ "$OUT" = "git status" ] && pass || fail "got: '$OUT'"

# --- backslash-newline parity ---
BS2='\\'; BS3='\\\'
begin_test "split_segments: 2 backslashes + LF is a separator, not a join"
OUT=$(split_segments "echo a ${BS2}"$'\n'"ls -la")
[ "$(printf '%s\n' "$OUT" | grep -c .)" = "2" ] && printf '%s\n' "$OUT" | grep -qx "ls -la" && pass || fail "got: $OUT"
begin_test "split_segments: 3 backslashes + LF joins"
OUT=$(split_segments "echo a ${BS3}"$'\n'"ls -la")
[ "$(printf '%s\n' "$OUT" | grep -c .)" = "1" ] && pass || fail "got: $OUT"
begin_test "normalize_cmd: 3 backslashes + CR-LF joins (drops one backslash)"
OUT=$(normalize_cmd "echo a ${BS3}"$'\r\n'"b")
[ "$OUT" = 'echo a \\b' ] && pass || fail "got: $OUT"
begin_test "normalize_cmd: 2 backslashes + LF keeps the newline"
OUT=$(normalize_cmd "echo a ${BS2}"$'\n'"b")
[ "$OUT" = "echo a ${BS2}"$'\n'"b" ] && pass || fail "got: $OUT"
begin_test "sc_join_cont_into: one line of 1000000 backslashes stays linear (BSD awk per-char loop was quadratic)"
# bytes via .buffer: a text-mode print() writes CR LF for the newline on Windows, and the length check below would differ by one
_BIG=$(python3 -c 'import sys; sys.stdout.buffer.write(b"a " + bytes([92]) * 1000000 + b"\nb")')
_BL=3; case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _BL=12 ;; esac
_t0=$SECONDS; sc_join_cont_into "$_BIG" ''; _el=$((SECONDS - _t0))
[ "$_el" -lt "$_BL" ] && [ "$_SC_JC" = "$_BIG" ] && pass || fail "took ${_el}s (limit ${_BL}s), len ${#_SC_JC} vs ${#_BIG}"
begin_test "sc_join_cont_into: real trailing X survives the awk path"
sc_join_cont_into "a ${BS2}"$'\n'"bX" ''
[ "$_SC_JC" = "a ${BS2}"$'\n'"bX" ] && pass || fail "got: $_SC_JC"

# --- split_segments ---

begin_test "split_segments: splits on &&"
OUT=$(split_segments "cd /tmp && ls -la")
LINES=$(printf '%s' "$OUT" | awk 'END{print NR}')
[ "$LINES" = "2" ] && echo "$OUT" | grep -qx "cd /tmp" && echo "$OUT" | grep -qx "ls -la" && pass || fail "got: $OUT"

begin_test "split_segments: splits on ||"
OUT=$(split_segments "a || b")
LINES=$(printf '%s' "$OUT" | awk 'END{print NR}')
[ "$LINES" = "2" ] && pass || fail "expected 2 segs, got: $OUT"

begin_test "split_segments: splits on ;"
OUT=$(split_segments "a ; b ; c")
LINES=$(printf '%s' "$OUT" | awk 'END{print NR}')
[ "$LINES" = "3" ] && pass || fail "expected 3 segs, got: $OUT"

begin_test "split_segments: splits on | (pipe)"
OUT=$(split_segments "cat foo | grep bar")
LINES=$(printf '%s' "$OUT" | awk 'END{print NR}')
[ "$LINES" = "2" ] && pass || fail "expected 2 segs, got: $OUT"

begin_test "split_segments: does NOT split on && inside single quotes"
OUT=$(split_segments "echo 'a && b' ; ls")
LINES=$(printf '%s' "$OUT" | awk 'END{print NR}')
[ "$LINES" = "2" ] && pass || fail "expected 2 segs (quote-aware), got: $OUT"

begin_test "split_segments: does NOT split on ; inside double quotes"
OUT=$(split_segments "echo \"a ; b\" ; ls")
LINES=$(printf '%s' "$OUT" | awk 'END{print NR}')
[ "$LINES" = "2" ] && pass || fail "expected 2 segs (quote-aware), got: $OUT"

begin_test "split_segments: strips sudo from each segment"
OUT=$(split_segments "sudo rm -rf /tmp/a && sudo rm -rf /tmp/b")
echo "$OUT" | grep -qx "rm -rf /tmp/a" && echo "$OUT" | grep -qx "rm -rf /tmp/b" && pass || fail "got: $OUT"

begin_test "split_segments: single command returns 1 segment"
OUT=$(split_segments "ls -la")
LINES=$(printf '%s' "$OUT" | awk 'END{print NR}')
[ "$LINES" = "1" ] && pass || fail "got: $OUT"

begin_test "split_segments: empty input returns no segments"
OUT=$(split_segments "")
[ -z "$OUT" ] && pass || fail "got: $OUT"

# Regression (2.17.1): the split_segments python was passed via `python3 -c "..."`
# (double-quoted), and a comment held a literal-backtick example `...rm -rf /...`,
# so the SHELL command-substituted it and ran `rm -rf /` on EVERY compound command.
begin_test "split_segments: no shell command-substitution side effect (does not run rm)"
ERR=$(split_segments 'echo a; echo b' 2>&1 >/dev/null)
[ -z "$ERR" ] && pass || fail "split_segments produced stderr (cmd-subst side effect?): $ERR"

begin_test "cmd-normalize: no UNESCAPED backtick inside the python3 -c \"...\" block"
RAW=$(python3 -c "
import re, sys
s=open(sys.argv[1]).read()
bad=0
for b in re.findall(r'python3 -c \"(.*?)\"\s', s, re.S):
    bad += sum(1 for i,ch in enumerate(b) if ch=='\`' and (i==0 or b[i-1]!='\\\\'))
print(bad)
" "$REPO_DIR/hooks/cmd-normalize.sh" 2>/dev/null)
[ "$RAW" = "0" ] && pass || fail "unescaped backtick(s) in a -c block: $RAW (shell will command-substitute them)"

# --- v4.0.9: the space-collapse loop is size-gated -----------------------------
#
# `${cmd//  / }` rebuilds the whole string on every pass, and the passes multiply
# with the length. On a real 17.5KB command (a 276-line python heredoc, kept
# because python is an executor) that loop cost 147.94s against 0.03s for the
# `tr -s ' '` it claims to match — and four guards source this helper, so the
# command spent minutes in a PreToolUse hook and simply looked frozen.
#
# Both arms must produce the SAME answer, or the gate is a correctness bug rather
# than an optimisation. These pin the equivalence at sizes either side of the
# threshold, and the timing bound catches a reintroduced loop without being
# flaky: the fixed path is milliseconds, the broken one is minutes.

_collapse_ref() { printf '%s' "$1" | tr -s ' '; }

begin_test "normalize_cmd: collapses space runs identically below the fork gate"
SMALL="echo     a     b        c"
OUT=$(normalize_cmd "$SMALL")
[ "$OUT" = "echo a b c" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: both arms of the gate agree on the same input"
# Same string, forced down each path by moving the threshold, not by changing the
# input — otherwise the two runs would not be comparable.
PADDED="echo $(printf 'x     y     %.0s' 1 2 3 4 5 6 7 8 9 10)"
VIA_BASH=$(SUPERCHARGER_COLLAPSE_FORK_BYTES=999999 normalize_cmd "$PADDED")
VIA_TR=$(SUPERCHARGER_COLLAPSE_FORK_BYTES=1 normalize_cmd "$PADDED")
[ "$VIA_BASH" = "$VIA_TR" ] && pass \
  || fail "gate arms disagree: bash='$VIA_BASH' tr='$VIA_TR'"

begin_test "normalize_cmd: tabs survive the collapse (spaces only, not tabs)"
# tr -s ' ' squeezes spaces alone; the pure-bash loop did too. A tab-squeezing
# replacement would silently change what every guard matches against.
OUT=$(normalize_cmd "echo$(printf '\t\t')a  b")
case "$OUT" in
  *"$(printf '\t\t')"*) pass ;;
  *) fail "tabs were collapsed: $(printf '%s' "$OUT" | od -c | head -2)" ;;
esac

begin_test "normalize_cmd: a large space-heavy command finishes promptly"
# 8KB of two-space runs. Pre-fix this took minutes; the bound is deliberately
# loose (15s) so it fails on a reintroduced quadratic loop, never on a slow box.
BIG="echo $(awk 'BEGIN{for(i=0;i<800;i++) printf "aa  bb  cc  dd  "}')"
_T0=$(date +%s)
OUT=$(normalize_cmd "$BIG")
_T1=$(date +%s)
_ELAPSED=$(( _T1 - _T0 ))
REF="echo $(_collapse_ref "$(awk 'BEGIN{for(i=0;i<800;i++) printf "aa  bb  cc  dd  "}')")"
REF="${REF%"${REF##*[![:space:]]}"}"
if [ "$_ELAPSED" -ge 15 ]; then
  fail "took ${_ELAPSED}s — the collapse loop is quadratic again"
elif [ "$OUT" != "$REF" ]; then
  fail "output differs from tr -s ' ' at ${#BIG} bytes"
else
  pass
fi

begin_test "normalize_cmd: script -qc BODY exposes BODY, keeps what follows"
OUT=$(normalize_cmd "script -qc 'make test' /dev/null && ls")
[ "$OUT" = "make test /dev/null && ls" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: flock -c BODY exposes BODY"
OUT=$(normalize_cmd "flock -c \"cat notes\" /tmp/l")
[ "$OUT" = "cat notes /tmp/l" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: xargs -a FILE keeps FILE as input"
OUT=$(normalize_cmd "xargs -a list.txt cat")
[ "$OUT" = "cat < list.txt" ] && pass || fail "got: '$OUT'"

# 2026-11-22 (#341 review): the attached spellings.
begin_test "normalize_cmd: script --command=BODY exposes BODY"
OUT=$(normalize_cmd "script --command='cat notes' /dev/null")
[ "$OUT" = "cat notes /dev/null" ] && pass || fail "got: '$OUT'"

begin_test "normalize_cmd: xargs -aFILE and -0a FILE keep FILE as input"
OUT=$(normalize_cmd "xargs -alist.txt cat"); OUT2=$(normalize_cmd "xargs -0a list.txt cat")
[ "$OUT|$OUT2" = "cat < list.txt|cat < list.txt" ] && pass || fail "got: '$OUT' '$OUT2'"


# --- 4.5.5: sc_extra_into, the add-only second reading (lib-cmd-extra.sh) ------------------------
X=$(mktemp -d)
cp -R "$REPO_DIR/hooks" "$X/nolib"; rm -f "$X/nolib/lib-cmd-extra.sh"
# both <hooks folder> <command> -> released segments, the missed ones on lines of their own, then _SC_XC
both() {
  ( . "$1/cmd-normalize.sh"
    c=$(normalize_cmd "$2"); s=$(split_segments "$c")
    sc_extra_into "$2" "$s" "$c"
    printf '%s%s|%s' "$s" "${_SC_XS:+$'\n'$_SC_XS}" "$_SC_XC" )
}
xrow() { # hooks folder, name, command, literal expected
  begin_test "second reading: $2"
  local got; got=$(both "$1" "$3")
  [ "$got" = "$4" ] && pass || fail "got: $(printf '%q' "$got")"
}
H1="$REPO_DIR/hooks"

# Helper missing: byte for byte what the released splitter gives.
xrow "$X/nolib" "no helper file: plain command" 'ls -la' 'ls -la|'
xrow "$X/nolib" "no helper file: wrapper after a separator" 'true; env E=1 rm -r /etc' $'true\nE=1 rm -r /etc|'
xrow "$X/nolib" "no helper file: escaped quote" "echo it\\'s; rm -r /etc" "echo it\\'s; rm -r /etc|"
xrow "$X/nolib" "no helper file: backtick value" 'E=`date +%s`; git reset --hard' $'+%s`; git reset --hard ; date +%s|'
xrow "$X/nolib" "no helper file: quoted separators" 'git commit -m "don'\''t; rm -rf /" && git status' $'git commit -m "don\'t; rm -rf /"\ngit status|'
xrow "$X/nolib" "no helper file: loop" 'for f in a b; do echo "$f"; done' $'f in a b\necho "$f"\ndone|'

# Helper present: the released segments come first and unchanged, the missed ones follow.
xrow "$H1" "nothing to add: same bytes" 'ls -la' 'ls -la|'
xrow "$H1" "nothing to add: quoted separators" 'git commit -m "don'\''t; rm -rf /" && git status' $'git commit -m "don\'t; rm -rf /"\ngit status|'
xrow "$H1" "appends the command behind an escaped quote" "echo it\\'s; rm -r /etc" "echo it\\'s; rm -r /etc"$'\n'"echo it\\'s"$'\n''rm -r /etc|'
xrow "$H1" "appends the command behind a wrapper" 'true; env E=1 rm -r /etc' $'true\nE=1 rm -r /etc\nrm -r /etc|'
# Windows: python writes CRLF and awk drops the CR on input. The second reading keeps every character.
mkdir -p "$X/crlf"
printf '#!/bin/bash\nset -o pipefail\n"%s" "$@" | sed $'"'"'s/$/\\r/'"'"'\n' "$(type -P python3)" > "$X/crlf/python3"
printf '#!/bin/bash\nset -o pipefail\ntr -d "\\r" | "%s" "$@"\n' "$(type -P awk)" > "$X/crlf/awk"; chmod +x "$X/crlf/python3" "$X/crlf/awk"
_oldpath=$PATH; PATH="$X/crlf:$PATH"
xrow "$H1" "CRLF python: the command behind a wrapper" 'true; env E=1 rm -r /etc' $'true\nE=1 rm -r /etc\nrm -r /etc|'
PATH=$_oldpath

# Anything wrong with awk: nothing is appended.
for _b in 'no awk:return 127' 'awk crashes:return 2' 'awk prints nothing:return 0' 'awk prints garbage:echo hello; echo "rm -rf /"' \
          'awk is killed:return 137' 'awk prints part and fails:echo K; echo ls; return 1'; do
  begin_test "second reading: ${_b%%:*}: nothing appended, returns 0"
  got=$( . "$H1/cmd-normalize.sh"
         eval "awk() { ${_b#*:}; }"
         sc_extra_into "echo it\\'s; rm -r /etc" "echo it\\'s; rm -r /etc" "echo it\\'s; rm -r /etc"; printf '%s|%s|%s' $? "$_SC_XS" "$_SC_XC" )
  [ "$got" = '0||' ] && pass || fail "got: $(printf '%q' "$got")"
done

# Caps: _SC_XC says the reading is incomplete.
cap() { # command -> "<_SC_XC>:<number of appended segments>"
  ( . "$H1/cmd-normalize.sh"; sc_extra_into "$1" "$1" "$1"
    n=0; while IFS= read -r l; do [ -n "$l" ] && n=$((n + 1)); done <<< "$_SC_XS"; printf '%s:%s' "$_SC_XC" "$n" )
}
many() { local i=0; while [ "$i" -lt "$2" ]; do printf "$1" "$i"; i=$((i + 1)); done; }
crow() { # name, command, literal expected
  begin_test "second reading cap: $1"
  local got; got=$(cap "$2")
  [ "$got" = "$3" ] && pass || fail "got $got"
}
_H="echo it\\'s; "
crow "16 rm segments are kept" "$_H$(many 'rm f%d; ' 16)" ':17'
crow "the 17th rm is a cap" "$_H$(many 'rm f%d; ' 17)" '1:17'
crow "the 81st git is a cap" "$_H$(many 'git log -%d; ' 81)" '1:81'
crow "the 301st segment is a cap" "$_H$(many 'true a%d; ' 301)" '1:300'
crow "over 32768 characters: not read, the cap flag is set (git-safety.sh asks)" "$_H$(printf '%033000d' 0)" '1:0'
begin_test "second reading cap: a raised SUPERCHARGER_GUARD_MAX_WORK is read to that size"
got=$(SUPERCHARGER_GUARD_MAX_WORK=40000 cap "$_H$(printf '%033000d' 0); ls")
[ "$got" = ':3' ] && pass || fail "got $got"
rm -rf "$X"

report
