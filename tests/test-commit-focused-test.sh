#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="${FOCUSED_TEST_HOOK:-$REPO_DIR/hooks/commit-guard.sh}"

echo "=== commit-guard: focused test in the staged diff ==="
export SUPERCHARGER_NO_DEDUP=1
setup_test_home

_verdict() { # <file> <line> [env assignment] [git config k=v] -> ask | deny | allow
  local d out; d=$(mktemp -d)
  ( cd "$d" && git init -q && git checkout -q -b feat/x && mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1" && git add -A && { [ -z "${4:-}" ] || git config "${4%%=*}" "${4#*=}"; } )
  out=$(printf '{"tool_name":"Bash","tool_input":{"command":"git commit -m \\"fix: x\\""},"cwd":"%s"}' "$d" | env ${3:-_SC_NONE=1} bash "$HOOK" 2>/dev/null)
  rm -rf "$d"
  case "$out" in *'"ask"'*'focused test'*) echo ask ;; *'"ask"'*) echo other-ask ;; *'"deny"'*) echo deny ;; *) echo allow ;; esac
}

_case() { # <want> <file> <line>
  begin_test "focused test: $2 :: $3 -> $1"
  local got; got=$(_verdict "$2" "$3")
  [ "$got" = "$1" ] && pass || fail "want $1, got $got"
}

_case ask   src/login.test.ts      'it.only("works", () => {})'
_case ask   src/login.spec.js      '  describe.only("x", () => {'
_case ask   src/__tests__/a.js     'fit("x", () => {})'
_case ask   e2e/a.spec.ts          'test.describe.only("x", async () => {})'
_case ask   src/a.test.tsx         'fdescribe ("x", () => {})'
_case allow src/login.test.ts      'it("works", () => {})'
_case allow src/login.ts           'it.only("x")'
_case allow src/login.test.ts      'const benefit = profit(3)'
_case allow src/login.test.ts      '// avoid it.only in commits'
_case allow tests/test-x.sh        'it.only('

begin_test "focused test: SUPERCHARGER_FOCUSED_TEST_GUARD=0 turns it off"
[ "$(_verdict src/a.test.ts 'it.only("x", () => {})' SUPERCHARGER_FOCUSED_TEST_GUARD=0)" = allow ] && pass || fail "expected allow"
begin_test "focused test: turning off the secret scan leaves it on"
[ "$(_verdict src/a.test.ts 'it.only("x", () => {})' SUPERCHARGER_COMMIT_SECRET_GUARD=0)" = ask ] && pass || fail "expected ask"

# ── File names git pads or quotes in the `+++ ` header, and `++ ` content lines ──
ONLY='it.only("a", () => {})'
_case ask   'a b.test.ts'          "$ONLY"
_case ask   $'caf\xc3\xa9.test.ts' "$ONLY"
begin_test "focused test: non-ASCII name with core.quotePath=false -> ask"
[ "$(_verdict $'caf\xc3\xa9.test.ts' "$ONLY" '' core.quotePath=false)" = ask ] && pass || fail "expected ask"
case "${OSTYPE:-}" in
  msys*|cygwin*) echo "    (skipped: NTFS cannot hold a quote, newline, tab or backslash in a file name)" ;;
  *)
    _case ask 'a"q.test.ts'   "$ONLY"
    _case ask $'a\nb.test.ts' "$ONLY"
    _case ask $'a\tb.test.ts' "$ONLY" ;;
esac
_case ask   a.test.ts              $'++ x\n'"$ONLY"
_case allow a.txt                  $'++ b.test.ts\n'"$ONLY"
begin_test "focused test: diff.noprefix -> ask"
[ "$(_verdict p.test.ts "$ONLY" '' diff.noprefix=true)" = ask ] && pass || fail "expected ask"
_case allow 'my notes.ts'          "$ONLY"


begin_test "focused test: UTF-16 test file read through textconv -> ask"
d=$(mktemp -d); git -C "$d" init -q; git -C "$d" checkout -q -b feat/x
printf 'a.test.ts diff=u\n' > "$d/.gitattributes"; printf '%s\n' "$ONLY" | iconv -f utf-8 -t utf-16 > "$d/a.test.ts"
git -C "$d" add -A; git -C "$d" config diff.u.textconv 'iconv -f utf-16 -t utf-8'
out=$(printf '{"tool_name":"Bash","tool_input":{"command":"git commit -m x"},"cwd":"%s"}' "$d" | bash "$HOOK" 2>/dev/null)
case "$out" in *'"ask"'*'focused test'*) pass ;; *) fail "got $out" ;; esac
rm -rf "$d"

teardown_test_home
report
