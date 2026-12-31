#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/commit-guard.sh"

echo "=== commit-secret-guard Tests ==="
export SUPERCHARGER_NO_DEDUP=1

# Build a throwaway git repo, stage some content, run the hook against `git commit`.
# Echoes hook stdout; deny path exits 2.
_run() { # <repo-cwd> <command> [enabled=1]
  local cwd="$1" cmd="$2" en="${3:-1}"
  printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"cwd":"%s"}' "$cmd" "$cwd" \
    | SUPERCHARGER_COMMIT_SECRET_GUARD="$en" bash "$HOOK" 2>/dev/null
}
_newrepo() { local d; d=$(mktemp -d); ( cd "$d" && git init -q && git config user.email t@t && git config user.name t ) ; echo "$d"; }

begin_test "commit-secret-guard: hook exists and is executable"
[ -x "$HOOK" ] && pass || fail "hook missing or not executable"

begin_test "commit-secret-guard: staged AWS key blocks the commit"
D=$(_newrepo); printf 'AWS_KEY = "AKIAIOSFODNN7EXAMPLE"\n' > "$D/config.py"; ( cd "$D" && git add config.py )
OUT=$(_run "$D" "git commit -m add-config")
echo "$OUT" | grep -q 'permissionDecision.*deny' && echo "$OUT" | grep -qi 'secret' \
  && pass || fail "expected block on staged AWS key, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: staged private key block is blocked"
D=$(_newrepo); printf -- '-----BEGIN RSA PRIVATE KEY-----\nMIIabc\n' > "$D/id_rsa"; ( cd "$D" && git add id_rsa )
OUT=$(_run "$D" "git commit -m key")
echo "$OUT" | grep -q 'permissionDecision.*deny' && pass || fail "expected block on private key, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: staged Ethereum wallet key is blocked (wallet pattern)"
D=$(_newrepo); printf 'PK=0x%064d\n' 1 > "$D/w.env"; ( cd "$D" && git add w.env )
OUT=$(_run "$D" "git commit -m wallet")
echo "$OUT" | grep -q 'permissionDecision.*deny' && pass || fail "expected block on eth key, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: staged BIP-32 xprv key is blocked (v2.9.10)"
D=$(_newrepo); printf 'k=xprv9s21ZrQH143K3QTDL4LXw2F7HEK3wJUD2nW2nRk4stbPy6cq3jPPqjiChkVvvNKmPGJxWUtg6LnF5kejMRNNU3TGtRBeJgk33yuGBxrMPHi\n' > "$D/w.txt"; ( cd "$D" && git add w.txt )
OUT=$(_run "$D" "git commit -m xprv")
echo "$OUT" | grep -q 'permissionDecision.*deny' && pass || fail "expected block on xprv key, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: staged Bitcoin WIF key is blocked (v2.9.10)"
D=$(_newrepo); printf 'wif=5HueCGU8rMjxEXxiPuD5BDku4MkFqeZyd4dZ1jvhTVqvbTLvyTJ\n' > "$D/w.txt"; ( cd "$D" && git add w.txt )
OUT=$(_run "$D" "git commit -m wif")
echo "$OUT" | grep -q 'permissionDecision.*deny' && pass || fail "expected block on WIF key, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: clean staged diff commits fine"
D=$(_newrepo); printf 'export function add(a,b){return a+b}\n' > "$D/util.js"; ( cd "$D" && git add util.js )
OUT=$(_run "$D" "git commit -m util")
[ -z "$OUT" ] && pass || fail "expected clean commit allowed, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: secret only in UNSTAGED file is ignored (staged-only)"
D=$(_newrepo); printf 'ok=1\n' > "$D/a.txt"; ( cd "$D" && git add a.txt )
printf 'AKIAIOSFODNN7EXAMPLE\n' > "$D/secret.txt"   # present but NOT staged
OUT=$(_run "$D" "git commit -m a")
[ -z "$OUT" ] && pass || fail "expected unstaged secret ignored, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: non-commit git command is ignored"
D=$(_newrepo); printf 'AKIAIOSFODNN7EXAMPLE\n' > "$D/s.txt"; ( cd "$D" && git add s.txt )
OUT=$(_run "$D" "git status")
[ -z "$OUT" ] && pass || fail "expected git status ignored, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: git commit-tree plumbing is not matched"
D=$(_newrepo)
OUT=$(_run "$D" "git commit-tree HEAD^{tree} -m x")
[ -z "$OUT" ] && pass || fail "expected commit-tree ignored, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: chained '&& git commit' with staged secret is blocked"
D=$(_newrepo); printf 'token: ghp_%036d\n' 1 > "$D/c.yml"; ( cd "$D" && git add c.yml )
OUT=$(_run "$D" "echo done && git commit -m c")
echo "$OUT" | grep -q 'permissionDecision.*deny' && pass || fail "expected block on chained commit, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: disabled via env still allows"
D=$(_newrepo); printf 'AKIAIOSFODNN7EXAMPLE\n' > "$D/x.txt"; ( cd "$D" && git add x.txt )
OUT=$(_run "$D" "git commit -m x" 0)
[ -z "$OUT" ] && pass || fail "expected no block when disabled, got: $OUT"
rm -rf "$D"

begin_test "commit-secret-guard: fail-open on malformed JSON"
OUT=$(printf 'not json' | bash "$HOOK" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "expected fail-open, got: $OUT"

begin_test "commit-secret-guard: non-git dir commit is ignored (fail-open)"
D=$(mktemp -d)   # NOT a git repo
OUT=$(_run "$D" "git commit -m x")
[ -z "$OUT" ] && pass || fail "expected non-git ignored, got: $OUT"
rm -rf "$D"

# ── The diff itself: added `++ ` lines, repo diff settings, merges and renames ──
K='AK''IAIOSFODNN7EXAMPLE'
_repo() { local d; d=$(_newrepo); git -C "$d" checkout -q -b feat/x; echo "$d"; }
_save() { git -C "$1" add -A && git -C "$1" commit -q -m i; }
_row() { # <name> <DENY|ASK|SILENT> <repo> [cwd]
  local out rc got
  begin_test "staged diff: $1 -> $2"
  out=$(_run "${4:-$3}" 'git commit -m x'); rc=$?
  case "$rc:$out" in 2:*'"deny"'*) got=DENY ;; 0:*'"ask"'*) got=ASK ;; 0:) got=SILENT ;; *) got="rc=$rc $out" ;; esac
  [ "$got" = "$2" ] && pass || fail "got $got"
  rm -rf "$3"
}
_file() { # <name> <want> <printf format> [printf args] -> one staged a.txt
  local n="$1" w="$2" d; shift 2; d=$(_repo)
  # shellcheck disable=SC2059
  printf "$@" > "$d/a.txt"; git -C "$d" add -A
  _row "$n" "$w" "$d"
}

_file "added line starting '++ '" DENY '++ %s\n' "$K"
_file "added line starting '++'" DENY '++%s\n' "$K"
_file "'++ ' line with CRLF" DENY '++ %s\r\n' "$K"
_file "'++ ' line after a non-UTF-8 line" DENY '\377\n++ %s\n' "$K"

D=$(_repo); printf 'a\nb\nc\nd\ne\nf\ng\nh\n' > "$D/old.txt"; _save "$D"
git -C "$D" mv old.txt new.txt; printf '++ %s\n' "$K" >> "$D/new.txt"; git -C "$D" add -A
_row "rename with an appended '++ ' line" DENY "$D"

D=$(_repo); printf 'a\nb\nc\n' > "$D/old.txt"; printf '%s\n' "$K" > "$D/del.txt"; _save "$D"
git -C "$D" mv old.txt new.txt; git -C "$D" rm -q del.txt
_row "pure rename and a deleted key file" SILENT "$D"

_conflict() { # -> repo stopped in a merge conflict on a
  local d; d=$(_repo)
  printf '1\n' > "$d/a"; _save "$d"
  git -C "$d" checkout -q -b other; printf '2\n' > "$d/a"; _save "$d"
  git -C "$d" checkout -q feat/x; printf '3\n' > "$d/a"; _save "$d"
  git -C "$d" merge other >/dev/null 2>&1
  echo "$d"
}
D=$(_conflict); printf '++ %s\n' "$K" > "$D/a"; git -C "$D" add a
_row "resolved merge with a '++ ' line" DENY "$D"
D=$(_conflict)
_row "unresolved merge" SILENT "$D"

D=$(_repo); : > "$D/e.txt"; git -C "$D" add -A
_row "empty staged file" SILENT "$D"

_cfg() { # <name> <git config key> <value> [gitattributes line]
  local d; d=$(_repo)
  [ -z "${4:-}" ] || printf '%s\n' "$4" > "$d/.gitattributes"
  printf '%s\n' "$K" > "$d/a.txt"; git -C "$d" add -A; git -C "$d" config "$2" "$3"
  _row "$1" DENY "$d"
}
_cfg "diff.external set" diff.external true
export GIT_EXTERNAL_DIFF=true
_file "GIT_EXTERNAL_DIFF set" DENY '%s\n' "$K"
unset GIT_EXTERNAL_DIFF
_cfg "textconv driver" diff.h.textconv 'wc -c' '*.txt diff=h'
_cfg "external diff driver" diff.h.command true '*.txt diff=h'

D=$(_repo); mkdir "$D/sub"; printf '%s\n' "$K" > "$D/a.txt"; printf 'x\n' > "$D/sub/b"
git -C "$D" add -A; git -C "$D" config diff.relative true
_row "diff.relative with the session in a subfolder" DENY "$D" "$D/sub"

_cfg "diff.noprefix" diff.noprefix true
_cfg "diff.mnemonicPrefix" diff.mnemonicPrefix true
_cfg "color.ui=always" color.ui always

D=$(_repo); printf 'diff --git a/x b/x\n++ %s\n' "$K" > "$D/a b.txt"; git -C "$D" add -A
_row "content that looks like a diff header, then '++ '" DENY "$D"

D=$(_repo); printf '++ item one\n+++ b/x\n@@ -1 +1 @@\n' > "$D/notes.md"; git -C "$D" add -A
_row "a pasted patch without a key" SILENT "$D"


# A textconv must add to the scan, never replace the file's own text.
_cfg "textconv that prints nothing" diff.h.textconv true '*.txt diff=h'
_cfg "textconv that fails" diff.h.textconv false '*.txt diff=h'
_utf16() { # <name> <want> <textconv> <text> -> one staged UTF-16 a.ps1
  local d; d=$(_repo)
  printf '*.ps1 diff=u\n' > "$d/.gitattributes"; printf '%s\n' "$4" | iconv -f utf-8 -t utf-16 > "$d/a.ps1"
  git -C "$d" add -A; git -C "$d" config diff.u.textconv "$3"
  _row "$1" "$2" "$d"
}
_utf16 "UTF-16 key, readable through textconv" DENY 'iconv -f utf-16 -t utf-8' "$K"
_utf16 "UTF-16 file, textconv fails" ASK false "$K"

# diff.submodule=diff puts the submodule's own lines in the diff.
D=$(_repo); git init -q "$D/sub"; git -C "$D/sub" config user.email t@t; git -C "$D/sub" config user.name t
printf 'x\n' > "$D/sub/f"; _save "$D/sub"; _save "$D" >/dev/null 2>&1
printf '%s\n' "$K" > "$D/sub/f"; _save "$D/sub"; git -C "$D" add sub; git -C "$D" config diff.submodule diff
_row "key in a submodule commit, diff.submodule=diff" DENY "$D"


# ── A slow textconv: the raw text is scanned first, the converter has a deadline ──
S=$(mktemp -d)
printf '#!/bin/sh\necho run >> "%s/runs"\nsleep 120 &\necho $! > "%s/pid"\nwait\ncat "$1"\n' "$S" "$S" > "$S/slow"
printf '#!/bin/sh\necho run >> "%s/runs"\nexec iconv -f utf-16 -t utf-8 "$1"\n' "$S" > "$S/count"
chmod +x "$S/slow" "$S/count"
_slow() { # -> repo whose b.ps1 goes through the slow converter
  local d; d=$(_repo); rm -f "$S/runs" "$S/pid"
  printf '*.ps1 diff=u\n' > "$d/.gitattributes"; printf 'x\n' > "$d/b.ps1"
  git -C "$d" config diff.u.textconv "'$(native_path "$S/slow")'"
  echo "$d"
}
D=$(_slow); printf '%s\n' "$K" > "$D/a.txt"; git -C "$D" add -A
_row "key beside a slow textconv" DENY "$D"
begin_test "staged diff: a key in the raw text is denied without running the converter"
[ ! -f "$S/runs" ] && pass || fail "converter ran"

D=$(_slow); git -C "$D" add -A
_t=$SECONDS
_row "slow textconv, no key" ASK "$D"
_t=$((SECONDS - _t))
# 120 s is the converter; the bound leaves room for a loaded machine.
begin_test "staged diff: the slow converter is not waited for"
[ "$_t" -lt 60 ] && pass || fail "took $_t s"
# Known limit: on Git Bash the converter runs under a native git.exe, which the deadline
# kill does not reach, so the converter ends on its own there.
case "${OSTYPE:-}" in
msys*|cygwin*) echo "    (skipped on Windows: the converter process is not stopped)" ;;
*)
begin_test "staged diff: no converter process is left behind"
_left=""
if [ -f "$S/pid" ]; then
  for _i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$(cat "$S/pid")" 2>/dev/null || break; sleep 1; done
  kill -0 "$(cat "$S/pid")" 2>/dev/null && { _left=1; kill "$(cat "$S/pid")"; }
fi
[ -z "$_left" ] && pass || fail "converter still running" ;;
esac

D=$(_repo); rm -f "$S/runs"
printf '*.ps1 diff=u\n' > "$D/.gitattributes"; printf 'ok\n' | iconv -f utf-8 -t utf-16 > "$D/a.ps1"
git -C "$D" add -A; git -C "$D" config diff.u.textconv "'$(native_path "$S/count")'"
_row "clean UTF-16 file" SILENT "$D"
begin_test "staged diff: one conversion serves every check"
[ "$(wc -l < "$S/runs" | tr -d ' ')" = 1 ] && pass || fail "ran $(cat "$S/runs" 2>/dev/null | wc -l) times"
# The converted text is scanned under the same deadline. This grep hangs on the second
# secret scan, which is the one over the converted text.
printf '#!/bin/sh\ncase "$*" in *AKIA*) echo g >> "%s/greps"; [ "$(wc -l < "%s/greps")" -lt 2 ] || exec sleep 60 ;; esac\nexec "%s" "$@"\n' "$S" "$S" "$(command -v grep)" > "$S/grep"; chmod +x "$S/grep"
D=$(_repo); printf '*.ps1 diff=u\n' > "$D/.gitattributes"; printf 'ok\n' | iconv -f utf-8 -t utf-16 > "$D/a.ps1"
git -C "$D" add -A; git -C "$D" config diff.u.textconv 'iconv -f utf-16 -t utf-8'
_t=$SECONDS
PATH="$S:$PATH" _row "a scan of converted text that does not end" ASK "$D"
_t=$((SECONDS - _t))
begin_test "staged diff: the converted-text scan stops at the deadline"
[ "$_t" -lt 45 ] && pass || fail "took $_t s"
rm -rf "$S"

export GIT_CONFIG=/dev/null
D=$(env -u GIT_CONFIG bash -c 'd=$(mktemp -d); git -C "$d" init -q; git -C "$d" checkout -q -b feat/x; echo "$d"')
printf '*.ps1 diff=u\n' > "$D/.gitattributes"; printf '%s\n' "$K" | iconv -f utf-8 -t utf-16 > "$D/a.ps1"
git -C "$D" add -A; env -u GIT_CONFIG git -C "$D" config diff.u.textconv 'iconv -f utf-16 -t utf-8'
_row "UTF-16 key with GIT_CONFIG set" DENY "$D"
unset GIT_CONFIG

report
