#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

DET="$REPO_DIR/hooks/commit-message-detect.py"

echo "=== commit-message parser Tests ==="

T=$(mktemp -d)
_get() { printf '%s' "$1" | python3 "$DET" "$T" 2>/dev/null; }
_is() { # <name> <command> <expected subject>
  local out rc
  begin_test "commit-message: $1"
  out=$(_get "$2"); rc=$?
  [ "$rc" = 0 ] && [ "$out" = "$3" ] && pass || fail "rc=$rc got: $out"
}

_is "C24 herestring is not a heredoc message" 'git commit -F - <<< "wip"' ""
_is "C25 an earlier herestring is skipped" $'cat <<<foo\ngit commit -m "wip"' wip
_is "C26 echo of a commit command" 'echo git commit -m "wip"' ""
_is "C27 commit text inside quotes" 'echo "git commit -m x"; git commit -m "fix: y"' "fix: y"
_is "C28 after timeout" 'timeout 5 git commit -m "wip"' wip
_is "C28 in a subshell" '(git commit -m "wip")' wip
_is "C28 after then" 'if true; then git commit -m "wip"; fi' wip
_is "C28 after an assignment" 'A="x y" git commit -m "wip"' wip
_is "C29 --amend inside the message" 'git commit -m "wip --amend"' "wip --amend"
_is "C29 --amend as an option" 'git commit -m "wip" --amend' ""
_is "C30 line continuation" $'git commit \\\n  -m "wip"' wip
_is "C31 a dollar sign after the type" 'git commit -m "fix: $5 off"' 'fix: $5 off'
_is "C31 a subject that starts with a variable" 'git commit -m "$X y"' ""
_is "C32 empty input" "" ""
_is "C32 empty message" 'git commit -m ""' ""
_is "C32 no closing quote" 'git commit -m "wip' wip

begin_test "commit-message: C33 a byte that is not UTF-8"
out=$(printf 'git commit -m "w\351"' | python3 "$DET" "$T" 2>/dev/null); rc=$?
[ "$rc" = 0 ] && [ "$out" = $'w\357\277\275' ] && pass || fail "rc=$rc got: $out"

_big() { python3 -c 'import sys; u=sys.argv[1]; sys.stdout.write(u * (1048576 // len(u)))' "$1" > "$T/big"; }
for unit in ' ' '<<a ' "'" 'git commit;' '$A '; do
  begin_test "commit-message: C34 1 MB of [$unit] ends in time"
  _big "$unit"; SECONDS=0
  python3 "$DET" "$T" 60 < "$T/big" >/dev/null 2>&1; rc=$?
  [ "$rc" = 0 ] && [ "$SECONDS" -lt 30 ] && pass || fail "rc=$rc ${SECONDS}s"
done

begin_test "commit-message: C35 1 MB of nested substitutions does not hang"
_big '"$('; SECONDS=0
out=$(python3 "$DET" "$T" 60 < "$T/big" 2>/dev/null); rc=$?
case "$rc" in 0|1) [ -z "$out" ] && [ "$SECONDS" -lt 30 ] && pass || fail "${SECONDS}s: $out" ;; *) fail "rc=$rc" ;; esac

# Every subject must come back unchanged, however the command quotes it.
begin_test "commit-message: C36 subjects survive three ways of quoting"
python3 - "$DET" "$T" > "$T/c36" <<'PY'
import subprocess, sys
subjects = [
    'fix: plain', 'feat(ui): new shelf', 'feat!: drop Node 16', 'chore: release v4.5.4',
    "fix: it's done", 'fix: say "hello"', "docs: the 'quoted' word", 'fix: $HOME is kept',
    'fix: costs $5', 'fix: `uname` is text', 'fix: $(date) is text', 'fix: a\\b path',
    'fix: trailing \\', 'fix: a; b && c || d | e', 'fix: (parens) and {braces}',
    'fix: <<EOF in text', 'fix: # not a comment', 'fix: --amend in text', 'fix: -m "wip"',
    'words: chapter 3', 'wip', 'fixed stuff', 'Merge branch x', "it's broken",
    '"quoted" subject', '$5 off', '`ls` output', 'fix:no space', 'fix: caf\u00e9',
    'fix: two  spaces', 'fix: a>b <c', 'fix: !bang', 'fix: ~ tilde *',
]
def single(s):
    return "'" + s.replace("'", "'\\''") + "'"
def double(s):
    return '"' + ''.join('\\' + c if c in '\\"$`' else c for c in s) + '"'
def doc(s):
    return '"$(cat <<\'EOF\'\n' + s + '\n\nbody\nEOF\n)"'
bad = 0
for s in subjects:
    for quote in (single, double, doc):
        cmd = 'git commit -m ' + quote(s)
        got = subprocess.run([sys.executable, '-I', sys.argv[1], sys.argv[2]],
                             input=cmd.encode(), capture_output=True).stdout.decode().rstrip('\r\n')
        if got != s:
            bad += 1
            print(quote.__name__, repr(s), repr(got))
print('checked', len(subjects) * 3, 'differ', bad)
PY
out=$(cat "$T/c36")
case "$out" in "checked 99 differ 0") pass ;; *) fail "$out" ;; esac

# Forms the check caught before the parser, and three that must not be a finding.
begin_test "commit-message: C37 wrapped commits are read; unknown text is not"
bad=""
for c in '/usr/bin/git commit -m "wip"' '\git commit -m "wip"' "bash -c 'git commit -m \"wip\"'" \
         'x=$(git commit -m "wip")' 'sudo -u x git commit -m "wip"' 'xargs -0 git commit -m "wip"' \
         '>log git commit -m "wip"' 'f() { git commit -m "wip"; }'; do
  [ "$(_get "$c")" = wip ] || bad="$bad [$c]"
done
printf 'old\n' > "$T/m.txt"
for c in $'cat > m.txt <<\'EOF\'\nfix: x\nEOF\ngit commit -F m.txt' 'bash -c "git commit -m '\''$T: x'\''"' \
         'git commit -m `cat m.txt`'; do
  [ -z "$(_get "$c")" ] || bad="$bad [$c]"
done
[ -z "$bad" ] && pass || fail "$bad"

_is "C38 a commit with no message does not hide the next" 'git commit --no-edit; git commit -m "wip"' wip
printf 'fix: ok\n' > "$T/good.txt"
_is "C38 a good -F file does not stop the search for the next" 'git commit --no-edit && git commit -m "wip"' wip
_is "C39 the xargs placeholder is not a subject" "echo 'fix: x' | xargs -I % git commit -m %" ""
_is "C39 attached and long placeholder options" 'ls | xargs -I{} git commit -m {}; ls | xargs --replace git commit -m {}; ls | xargs -i git commit -m {}' ""
_is "C40 cat with no space before the heredoc" $'git commit -m "$(cat<<\'EOF\'\nwip\nEOF\n)"' wip
_is "C41 an array is not a commit" 'cmd=(git commit -m "wip")' ""
_is "C42 a heredoc tag with a space" $'cat <<\'END MSG\'\ngit commit -m "wip"\nEND MSG' ""

begin_test "commit-message: C43 the parser stops at its deadline"
_big 'a;'; { cat "$T/big"; printf '\ngit commit -m "wip"'; } > "$T/late"
out=$(python3 "$DET" "$T" 0.01 < "$T/late" 2>/dev/null); rc=$?
[ "$rc" != 0 ] && [ -z "$out" ] && pass || fail "rc=$rc got: $out"

_is "C38 the good -F file is read, then a commit with no message" 'git commit -F good.txt && git commit --no-edit' "fix: ok"
_is "C38 the first commit with a known subject wins" 'git commit -F good.txt && git commit -m "wip"' "fix: ok"

# xargs puts its input only where its own placeholder is.
_is "C44 -I{}, a subject without the placeholder" 'ls | xargs -I{} git commit -m "wip"' wip
_is "C44 env -i after xargs is not a placeholder option" 'ls | xargs env -i git commit -m "wip"' wip
_is "C44 sudo -i after xargs is not a placeholder option" 'ls | xargs sudo -i git commit -m "wip"' wip
_is "C44 sh -c under -I{}" "ls | xargs -I{} sh -c 'git commit -m \"wip\"'" wip
for form in '-I {}' '-I%' '-0I {}' '-i' '--replace' '--replace=X'; do
  _is "C45 $form, a known subject" "ls | xargs $form git commit -m \"wip\"" wip
done
for c in '-I{} git commit -m "{}"' '-I {} git commit -m "{}"' '-I% git commit -m "%"' '-0I {} git commit -m "{}"' \
         "-I '{}' git commit -m \"{}\"" '-i git commit -m "{}"' '--replace git commit -m "{}"' \
         '--replace=X git commit -m "X"' "-I{} sh -c 'git commit -m \"{}\"'" '-I{} env -i git commit -m "{}"'; do
  _is "C46 the placeholder is not a subject: $c" "ls | xargs $c" ""
done

begin_test "commit-message: C47 the default deadline ends a parser that waits for input"
SECONDS=0
python3 "$DET" "$T" < <(sleep 12) >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && [ "$SECONDS" -lt 10 ] && pass || fail "rc=$rc ${SECONDS}s"

# The hook starts the parser only while less than 5 s of its own time have passed.
HOOK="$REPO_DIR/hooks/commit-guard.sh"
mkdir -p "$T/st" "$T/repo"; : > "$T/st/.conventional-commits"
git -C "$T/repo" init -q -b feat
_late() { # <command>: the payload reaches the hook after 6 s
  local p
  p=$(printf '%s' "$1" | jq -Rs --arg d "$T/repo" '{tool_name:"Bash",tool_input:{command:.},cwd:$d,session_id:"late"}')
  OUT=$({ sleep 6; printf '%s' "$p"; } | SUPERCHARGER_STATE="$T/st" bash "$HOOK" 2>/dev/null); RC=$?
}
begin_test "commit-message: C48 with 5 s gone the subject is unknown"
_late 'git commit -m "wip"'
[ "$RC" = 0 ] && [ -z "$OUT" ] && pass || fail "rc=$RC $OUT"
printf 'k = "%s%s"\n' AKIA IOSFODNN7EXAMPLE > "$T/repo/k.py"; git -C "$T/repo" add k.py
begin_test "commit-message: C49 with 5 s gone the secret scan still denies"
_late 'git commit -m "wip"'
case "$RC:$OUT" in 2:*secret/credential*) pass ;; *) fail "rc=$RC $OUT" ;; esac

rm -rf "$T"
echo ""
echo "Results: $TESTS_PASSED passed, $TESTS_FAILED failed"
[ "$TESTS_FAILED" -eq 0 ]
