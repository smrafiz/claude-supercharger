#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/commit-guard.sh"

echo "=== commit-guard code-scan (Check 4) Tests ==="
export SUPERCHARGER_NO_DEDUP=1

# Absolute HOOK path so $HOOKS_DIR survives the subshell `cd $PROJECT_DIR`.
_run() { # <repo-cwd> <command> [enabled=1]
  local cwd="$1" cmd="$2" en="${3:-1}"
  printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"cwd":"%s","session_id":"cs1"}' "$cmd" "$cwd" \
    | SUPERCHARGER_STATE="$(mktemp -d)" SUPERCHARGER_COMMIT_CODE_SCAN="$en" bash "$HOOK" 2>/dev/null
}
_newrepo() { local d; d=$(mktemp -d); ( cd "$d" && git init -q && git config user.email t@t && git config user.name t ); echo "$d"; }
_stage() { printf '%s' "$2" > "$1/f"; ( cd "$1" && git add f ); }

begin_test "code-scan: staged os.popen asks on commit"
D=$(_newrepo); _stage "$D" "import os
out = os.popen(command_str).read()"
OUT=$(_run "$D" "git commit -m feat-x")
echo "$OUT" | grep -q 'permissionDecision.*ask' && echo "$OUT" | grep -qi 'os.popen\|insecure' && pass || fail "expected ASK, got: $OUT"
rm -rf "$D"

begin_test "code-scan: staged Node execSync asks on commit"
D=$(_newrepo); _stage "$D" "const cp = require('child_process');
cp.execSync(userInput);"
OUT=$(_run "$D" "git commit -m feat-y")
echo "$OUT" | grep -q 'permissionDecision.*ask' && pass || fail "expected ASK, got: $OUT"
rm -rf "$D"

begin_test "code-scan: staged yaml.load asks on commit"
D=$(_newrepo); _stage "$D" "import yaml
cfg = yaml.load(open(p))"
OUT=$(_run "$D" "git commit -m feat-z")
echo "$OUT" | grep -q 'permissionDecision.*ask' && pass || fail "expected ASK, got: $OUT"
rm -rf "$D"

begin_test "code-scan: clean staged code does not ask"
D=$(_newrepo); _stage "$D" "def add(a, b):
    return a + b"
OUT=$(_run "$D" "git commit -m feat-clean")
[ -z "$OUT" ] && pass || fail "expected SILENT on clean code, got: $OUT"
rm -rf "$D"

begin_test "code-scan: kill switch disables the scan"
D=$(_newrepo); _stage "$D" "import os
out = os.popen(command_str).read()"
OUT=$(_run "$D" "git commit -m feat-x" 0)
[ -z "$OUT" ] && pass || fail "expected SILENT when disabled, got: $OUT"
rm -rf "$D"

begin_test "code-scan: non-commit command is ignored"
D=$(_newrepo); _stage "$D" "import os
out = os.popen(command_str).read()"
OUT=$(_run "$D" "git status")
[ -z "$OUT" ] && pass || fail "expected SILENT on non-commit command, got: $OUT"
rm -rf "$D"

_asks_eval() { # <name> <content>
  local d out
  begin_test "code-scan: $1 asks"
  d=$(_newrepo); _stage "$d" "$2"
  out=$(_run "$d" "git commit -m feat-x")
  echo "$out" | grep -q 'permissionDecision.*ask.*eval()' && pass || fail "expected ASK for eval(), got: $out"
  rm -rf "$d"
}
_asks_eval "an added line starting '++ '" '++ eval(x)'
_asks_eval "a line after a non-UTF-8 byte" $'# caf\xe9\nx = eval(y)\n'

# UTF-16 code is only readable through the repo's textconv.
D=$(_newrepo); printf '*.ps1 diff=u\n' > "$D/.gitattributes"; printf 'x = eval(y)\n' | iconv -f utf-8 -t utf-16 > "$D/a.ps1"
git -C "$D" add -A; git -C "$D" config diff.u.textconv 'iconv -f utf-16 -t utf-8'
begin_test "code-scan: UTF-16 code read through textconv asks"
OUT=$(_run "$D" "git commit -m feat-x")
echo "$OUT" | grep -q 'permissionDecision.*ask.*eval()' && pass || fail "expected ASK for eval(), got: $OUT"
rm -rf "$D"


D=$(_newrepo); printf '*.ps1 diff=u\n' > "$D/.gitattributes"; printf 'x\n' > "$D/a.ps1"
git -C "$D" add -A; git -C "$D" config diff.u.textconv 'sleep 120; cat'
begin_test "code-scan: slow textconv with the other diff checks off asks"
OUT=$(SUPERCHARGER_COMMIT_SECRET_GUARD=0 SUPERCHARGER_FOCUSED_TEST_GUARD=0 _run "$D" "git commit -m feat-x")
echo "$OUT" | grep -q 'permissionDecision.*ask.*textconv' && pass || fail "expected ASK, got: $OUT"
rm -rf "$D"

D=$(_newrepo); printf '*.ps1 diff=u\n' > "$D/.gitattributes"; printf 'x = eval(y)\n' | iconv -f utf-8 -t utf-16 > "$D/a.ps1"
git -C "$D" add -A; git -C "$D" config diff.u.textconv 'iconv -f utf-16 -t utf-8; false'
begin_test "code-scan: failing textconv with the other diff checks off asks"
OUT=$(SUPERCHARGER_COMMIT_SECRET_GUARD=0 SUPERCHARGER_FOCUSED_TEST_GUARD=0 _run "$D" "git commit -m feat-x")
echo "$OUT" | grep -q 'permissionDecision.*ask.*textconv' && pass || fail "expected ASK, got: $OUT"
rm -rf "$D"

# --- one ask for everything, and a scan that cannot be skipped silently -------
T=$(mktemp -d); mkdir -p "$T/bin"
_PY=$(type -P python3)
_one() { # <name> <text the reason must hold>... ; reads $OUT: exactly one JSON ask
  local name="$1" w; shift
  begin_test "code-scan: $name"
  [ "$(printf '%s' "$OUT" | jq -s 'length' 2>/dev/null)" = 1 ] && [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] \
    && [ "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision' 2>/dev/null)" = ask ] \
    || { fail "not one ask: $OUT"; return; }
  for w in "$@"; do case "$OUT" in *"$w"*) ;; *) fail "no '$w' in: $OUT"; return ;; esac; done
  pass
}
EVAL='x = eval(y)'

D=$(_newrepo); git -C "$D" switch -q -c feat; git -C "$D" commit -q --allow-empty -m a
git -C "$D" update-ref refs/remotes/origin/feat HEAD; _stage "$D" "$EVAL"
OUT=$(_run "$D" "git commit --amend --no-edit")
_one "B1 a pushed amend is still code-scanned" 'eval()' 'rewrites HEAD'
printf 'it.only("a", () => {})\n' > "$D/a.test.js"; git -C "$D" add a.test.js
OUT=$(_run "$D" "git commit -m feat-x")
_one "B14 a focused test does not hide the code scan" 'eval()' 'focused test'
rm -rf "$D"

D=$(_newrepo); git -C "$D" switch -q -c feat; _stage "$D" "$EVAL"
printf '#!/bin/sh\ncase "$*" in *co-authored*) exit 2 ;; esac\nexec "%s" "$@"\n' "$(type -P grep)" > "$T/bin/grep"; chmod +x "$T/bin/grep"
OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x")
_one "B6 a grep that cannot run does not hide the code scan" 'eval()' 'grep could not run'
rm -f "$T/bin/grep"

# One environment string is capped at 128 KB on Linux; the shim gives macOS the same cap.
printf '#!/bin/sh\n[ "${#ADDED_CODE}" -le 131070 ] || exit 126\nexec "%s" "$@"\n' "$_PY" > "$T/bin/python3"; chmod +x "$T/bin/python3"
{ yes '# filler line' | head -c 156000; echo; echo "$EVAL"; } > "$D/f"; git -C "$D" add f
OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x")
_one "B7 156 KB ending in eval" 'eval()'
rm -f "$T/bin/python3"
{ yes '# filler line' | head -c 1200000; echo; echo "$EVAL"; } > "$D/f"; git -C "$D" add f
# With the secret and focused-test checks off, their own "too large" ask cannot pass this row.
OUT=$(SUPERCHARGER_COMMIT_SECRET_GUARD=0 SUPERCHARGER_FOCUSED_TEST_GUARD=0 _run "$D" "git commit -m feat-x")
begin_test "code-scan: B8 1.2 MB ending in eval asks"
case "$OUT" in *'"ask"'*'eval()'*|*'"ask"'*'not checked'*) pass ;; *) fail "$OUT" ;; esac

# 13400 repeats took 5 s of CPU, which a fast runner finishes inside the 10 s limit. The time grows with the square.
python3 -c 'print("subprocess.run(" * 40000)' > "$D/f"; git -C "$D" add f
SECONDS=0; OUT=$(_run "$D" "git commit -m feat-x"); _S=$SECONDS
_one "B9 a line the patterns cannot finish" 'insecure code not checked'
case "${OSTYPE:-}" in msys*|cygwin*) ;; *)
  begin_test "code-scan: B9 answers inside the 15 s hook timeout"
  [ "$_S" -lt 15 ] && pass || fail "${_S}s" ;;
esac

_stage "$D" "$EVAL"
printf '#!/bin/sh\nexit 127\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x")
begin_test "code-scan: B10 a python3 that cannot start is silent"
[ -z "$OUT" ] && pass || fail "$OUT"
# The Windows Store python3 stub exits 9009, which bash sees as 49.
printf '#!/bin/sh\nexit 49\n' > "$T/bin/python3"
OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x")
begin_test "code-scan: B17 the Windows Store python3 stub is silent"
[ -z "$OUT" ] && pass || fail "$OUT"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/python3"
OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x")
_one "B11 a scan that crashes says so" 'not checked'
# The deadline inside python does not cover a python that never gets that far.
printf '#!/bin/sh\ncase "$*" in *faulthandler*) exec sleep 40 ;; esac\nexec "%s" "$@"\n' "$_PY" > "$T/bin/python3"
SECONDS=0; OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x"); _S=$SECONDS
_one "B15 a scan that never ends asks" 'not checked'
begin_test "code-scan: B15 answers inside the 15 s hook timeout"
[ "$_S" -lt 15 ] && pass || fail "${_S}s"
# A caller that ignores TERM hands that on to the scan.
SECONDS=0; OUT=$(trap '' TERM; PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x"); _S=$SECONDS
_one "B18 an ignored TERM does not keep the scan running" 'not checked'
begin_test "code-scan: B18 answers inside the 15 s hook timeout"
[ "$_S" -lt 15 ] && pass || fail "${_S}s"

# The effect line of an ask counts files with no deadline: a late ask goes without it.
mkdir -p "$T/blastdir"; : > "$T/blastdir/a"
printf '#!/bin/sh\ncase "$*" in *blastdir*) sleep 20 ;; esac\nexec "%s" "$@"\n' "$(type -P find)" > "$T/bin/find"; chmod +x "$T/bin/find"
printf '#!/bin/sh\ncase "$*" in *faulthandler*) sleep 9; exit 1 ;; esac\nexec "%s" "$@"\n' "$_PY" > "$T/bin/python3"
SECONDS=0; OUT=$(PATH="$T/bin:$PATH" _run "$D" "rm -rf $T/blastdir; git commit -m feat-x"); _S=$SECONDS
_one "B19 a slow scan, then a slow effect summary" 'not checked'
begin_test "code-scan: B19 answers inside the 15 s hook timeout, without the effect line"
[ "$_S" -lt 15 ] && case "$OUT" in *Effect:*) fail "$OUT" ;; *) pass ;; esac || fail "${_S}s"
rm -f "$T/bin/find"
printf '#!/bin/sh\ncase "$*" in *faulthandler*) exit 1 ;; esac\nexec "%s" "$@"\n' "$_PY" > "$T/bin/python3"
OUT=$(PATH="$T/bin:$PATH" _run "$D" "rm -rf $T/blastdir; git commit -m feat-x")
_one "B20 an early ask still says what the command deletes" 'Effect: deletes 1 file'
begin_test "code-scan: B23 a quick effect summary reads as before"
case "$OUT" in *'Effect: deletes 1 file(s).  Way through: confirm if you know the content is safe."'*) pass ;; *) fail "$OUT" ;; esac

# The summary has its own deadline, so a slow one cannot take the ask with it.
_REAL_FIND=$(type -P find); _REAL_MKTEMP=$(type -P mktemp)
printf '#!/bin/sh\ncase "$*" in *blastdir*) sleep 9 ;; esac\nexec "%s" "$@"\n' "$_REAL_FIND" > "$T/bin/find"; chmod +x "$T/bin/find"
printf '#!/bin/sh\nf=$("%s" "$@") || exit 1\n[ $# -gt 0 ] || echo "$f" >> "%s/made"\necho "$f"\n' "$_REAL_MKTEMP" "$T" > "$T/bin/mktemp"; chmod +x "$T/bin/mktemp"
printf '#!/bin/sh\ncase "$*" in *faulthandler*) sleep 3 ;; esac\nexec "%s" "$@"\n' "$_PY" > "$T/bin/python3"
SECONDS=0; OUT=$(PATH="$T/bin:$PATH" _run "$D" "rm -rf $T/blastdir; git commit -m feat-x"); _S=$SECONDS
_one "B24 a slow scan and a 9 s effect summary still ask" 'eval()'
begin_test "code-scan: B24 answers inside the 15 s hook timeout, without the effect line"
[ "$_S" -lt 15 ] && case "$OUT" in *Effect:*) fail "$OUT" ;; *) pass ;; esac || fail "${_S}s"
printf '#!/bin/sh\ncase "$*" in *AKIA*) exit 2 ;; esac\nexec "%s" "$@"\n' "$(type -P grep)" > "$T/bin/grep"; chmod +x "$T/bin/grep"
SECONDS=0; OUT=$(PATH="$T/bin:$PATH" _run "$D" "rm -rf $T/blastdir; git commit -m feat-x"); _S=$SECONDS
_one "B25 the early not-scanned ask with a 9 s effect summary" 'NOT been fully scanned'
begin_test "code-scan: B25 does not wait for the effect summary"
[ "$_S" -lt 15 ] && case "$OUT" in *Effect:*) fail "${_S}s $OUT" ;; *) pass ;; esac || fail "${_S}s"
printf '#!/bin/sh\ncase "$*" in *"+commit([[:space:]]"*) exit 2 ;; esac\nexec "%s" "$@"\n' "$(type -P grep)" > "$T/bin/grep"
SECONDS=0; OUT=$(PATH="$T/bin:$PATH" _run "$D" "rm -rf $T/blastdir; git commit -m feat-x"); _S=$SECONDS
_one "B26 the grep-could-not-run ask with a 9 s effect summary" 'grep could not run'
begin_test "code-scan: B26 does not wait for the effect summary"
[ "$_S" -lt 15 ] && case "$OUT" in *Effect:*) fail "${_S}s $OUT" ;; *) pass ;; esac || fail "${_S}s"
rm -f "$T/bin/grep" "$T/bin/find"
begin_test "code-scan: B27 no temporary file is left behind"
_left=""; while IFS= read -r f; do [ ! -e "$f" ] || _left="$_left $f"; done < "$T/made"
[ -s "$T/made" ] && [ -z "$_left" ] && pass || fail "left:$_left"
rm -f "$T/bin/mktemp"

printf '#!/bin/sh\ncase "$*" in *faulthandler*) echo "$CV_LIMIT" > "%s/limit" ;; esac\nexec "%s" "$@"\n' "$T" "$_PY" > "$T/bin/python3"
OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit -m feat-x")
begin_test "code-scan: B28 the code scan is given at most 10 s"
[ -s "$T/limit" ] && [ "$(cat "$T/limit")" -le 10 ] && pass || fail "limit=$(cat "$T/limit" 2>/dev/null)"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/python3"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/python3"
git -C "$D" switch -q -c main 2>/dev/null; git -C "$D" commit -q -m a; git -C "$D" update-ref refs/remotes/origin/main HEAD
_stage "$D" "$EVAL z"
OUT=$(PATH="$T/bin:$PATH" _run "$D" "git commit --amend --no-edit")
_one "B16 every note is carried" 'rewrites HEAD' 'default branch' 'not checked'
rm -f "$T/bin/python3"

rm -rf "$D"; D=$(_newrepo); git -C "$D" switch -q -c feat
yes '{"id": 1, "name": "row"}' | head -c 300000 > "$D/f"; git -C "$D" add f
OUT=$(_run "$D" "git commit -m feat-x")
begin_test "code-scan: B13 300 KB of ordinary lines is silent"
[ -z "$OUT" ] && pass || fail "$OUT"
rm -rf "$D" "$T"

report
