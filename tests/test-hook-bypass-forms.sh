#!/usr/bin/env bash
# Spellings that skip or re-point git hooks, from ECC's block-no-verify corpus
# (affaan-m/ECC tests/hooks/block-no-verify.test.js, re-audited 2026-10-26).
# Thirteen of them passed safety.sh AND git-safety.sh before this file existed.
# Every case runs through both hooks; a case passes if either denies (or, for an
# inline config include, asks).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== Git hook-bypass forms ==="

TMP=$(mktemp -d)
python3 - "$TMP/cases" <<'PY'
import json, sys
NV = '--no-' + 'verify'
HP = 'core.' + 'hooksPath'
B = '`'
cases = [
    ("quoted flag", "git push '" + NV + "'", "DENY"),
    ("quote splice in the verb", "git com''mit " + NV, "DENY"),
    ("line continuation in the word", "g\\\nit push " + NV, "DENY"),
    ("quoted interpreter name", "'bash' -c 'git push " + NV + "'", "DENY"),
    ("piped into sudo -u root bash", "printf '%s' 'git push " + NV + "' | sudo -u root bash", "DENY"),
    ("backticks in an unquoted heredoc", "cat <<EOF\n" + B + "git push " + NV + B + "\nEOF", "DENY"),
    ("$() in an unquoted heredoc", "cat <<EOF\n$(git push " + NV + ")\nEOF", "DENY"),
    ("exec -a git", "exec -a git /usr/bin/git commit " + NV + " -m x", "DENY"),
    ("-c hooksPath inside a quoted $()", 'git commit -m "$(git -c ' + HP + '=/dev/null push)"', "DENY"),
    ("-c include.path", "git -c include.path=/tmp/x push", "ASK"),
    ("-c includeIf.*.path", "git -c includeIf.onbranch:main.path=/tmp/x push", "ASK"),
    ("GIT_CONFIG_KEY_n env trio", "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=" + HP + " GIT_CONFIG_VALUE_0=/dev/null git push", "DENY"),
    ("git config core.hooksPath <dir>", "git config " + HP + " /dev/null", "DENY"),
    ("absolute git path", "/usr/bin/git push " + NV, "DENY"),
    # still allowed
    ("message mentioning the flag", 'git commit -m "docs: explain ' + NV + '"', "ALLOW"),
    ("message that is a flag", "git commit -m '-n'", "ALLOW"),
    ("push -n is a dry run", "git push -n origin main", "ALLOW"),
    ("reading hooksPath", "git config --get " + HP, "ALLOW"),
    ("unsetting hooksPath", "git config --unset " + HP, "ALLOW"),
    ("other git config", "git config user.name x", "ALLOW"),
    ("quoted heredoc is data", "cat <<'EOF' > notes.md\ngit push " + NV + "\nEOF", "ALLOW"),
    ("heredoc commit message", "git commit -m \"$(cat <<'EOF'\nfix: x\n\nmentions " + NV + "\nEOF\n)\"", "ALLOW"),
    ("message naming the hooksPath flag beside a $", 'git commit -m "costs $5: never run git -c ' + HP + '=x"', "ALLOW"),
    ("sed -i '' keeps working", "sed -i '' 's/a/b/' f.txt && git push", "ALLOW"),
    # 4.4.2: an arithmetic $((n+1)) gave grep no $(...) body to extract; grep exit 1
    # + pipefail + set -e crashed git-safety, and onFailure:block denied the push.
    ("push then a counter loop", "git push --force-with-lease; n=0; until ! gh pr checks 1 | grep -q pending; do n=$((n+1)); [ $n -gt 40 ] && break; sleep 30; done", "ALLOW"),
]
with open(sys.argv[1], "w") as f:
    for name, cmd, want in cases:
        f.write(json.dumps({"name": name, "want": want,
                            "payload": {"tool_name": "Bash", "cwd": "/tmp", "tool_input": {"command": cmd}}}) + "\n")
PY

_one() {  # hook, payload-file -> DENY | ASK | ALLOW
  local st out rc; st=$(mktemp -d)
  out=$(SUPERCHARGER_STATE="$st" SUPERCHARGER_NO_DEDUP=1 bash "$REPO_DIR/hooks/$1" < "$2" 2>/dev/null); rc=$?
  rm -rf "$st"
  # Any exit other than 0 or 2 is a crash: live, onFailure:block turns it into a
  # silent deny, so it must never be read as ALLOW here.
  case "$rc:$out" in 2:*|*'"permissionDecision":"deny"'*) echo DENY ;; 0:*'"permissionDecision":"ask"'*) echo ASK ;; 0:*) echo ALLOW ;; *) echo "CRASH(rc=$rc)" ;; esac
}

i=0
while IFS= read -r line; do
  i=$((i+1))
  name=$(printf '%s' "$line" | python3 -c 'import json,sys;print(json.load(sys.stdin)["name"])')
  want=$(printf '%s' "$line" | python3 -c 'import json,sys;print(json.load(sys.stdin)["want"])')
  printf '%s' "$line" | python3 -c 'import json,sys;print(json.dumps(json.load(sys.stdin)["payload"]))' > "$TMP/p$i.json"
  a=$(_one safety.sh "$TMP/p$i.json"); b=$(_one git-safety.sh "$TMP/p$i.json")
  case "$a $b" in *CRASH*) got="CRASH" ;; *DENY*) got=DENY ;; *ASK*) got=ASK ;; *) got=ALLOW ;; esac
  begin_test "bypass: $name -> $want"
  [ "$got" = "$want" ] && pass || fail "got $got (safety=$a git-safety=$b)"
done < "$TMP/cases"

rm -rf "$TMP"

# Windows jq hands the command over with CRLF, so a continuation arrives as
# backslash-CR-LF. This passed on macOS/Linux and failed only on the Windows runner;
# check the normalizer directly with that spelling so every OS exercises it.
begin_test "bypass: normalizer joins a backslash-CR-LF continuation"
NORM=$(source "$REPO_DIR/hooks/cmd-normalize.sh"; normalize_cmd "g\\"$'\r\n'"it push --no-verify")
case "$NORM" in *"git push --no-verify"*) pass ;; *) fail "not joined: $(printf '%q' "$NORM")" ;; esac

# git-safety.sh starts its flag sed only for commit/push segments and builds the
# inline-config view of the command once per call. These rows run git-safety.sh
# ALONE, so safety.sh cannot cover for a rule it lost, and assert the deny REASON,
# so a crash (also exit 2) is never read as the rule firing.
_gsa() {  # command -> "DENY <reason>" | ALLOW | "OTHER rc=N"
  local st out rc pay; st=$(mktemp -d)
  pay=$(python3 -c 'import json,sys;print(json.dumps({"tool_name":"Bash","cwd":"/tmp","tool_input":{"command":sys.argv[1]}}))' "$1")
  out=$(printf '%s' "$pay" | SUPERCHARGER_STATE="$st" SUPERCHARGER_NO_DEDUP=1 bash "$REPO_DIR/hooks/git-safety.sh" 2>&1); rc=$?
  rm -rf "$st"
  case "$rc:$out" in
    2:*"Reason : git commit --no-verify/-n"*) echo "DENY commit-no-verify" ;;
    2:*"Reason : git push --no-verify"*) echo "DENY push-no-verify" ;;
    2:*"Reason : git -c core.hooksPath="*) echo "DENY inline-hookspath" ;;
    0:*'"permissionDecision":"ask"'*|0:*'"permissionDecision":"deny"'*) echo "OTHER decision" ;;
    0:*) echo ALLOW ;;
    *) echo "OTHER rc=$rc" ;;
  esac
}
_gsrow() {  # name, command, literal expected
  begin_test "git-safety alone: $1 -> $3"
  local got; got=$(_gsa "$2")
  [ "$got" = "$3" ] && pass || fail "got $got"
}
_NV='--no-'"verify"
_HPC='git -c core.'"hooksPath=/dev/null"
_gsrow "commit long flag" "git commit $_NV -m x" "DENY commit-no-verify"
_gsrow "commit short flag" "git commit -n -m x" "DENY commit-no-verify"
_gsrow "commit quoted flag" "git commit '$_NV' -m x" "DENY commit-no-verify"
_gsrow "quoted push flag in the second segment" "echo a; git push '$_NV'" "DENY push-no-verify"
_gsrow "tabs between the words" $'git\tcommit\t-n' "DENY commit-no-verify"
_gsrow "message that is a flag" "git commit -m '-n'" "ALLOW"
_gsrow "inline hooksPath after another git segment" "git add a && $_HPC commit -m x" "DENY inline-hookspath"
_gsrow "inline hooksPath in the second git segment" "git add a && $_HPC add b && git add c" "DENY inline-hookspath"
_gsrow "inline hooksPath in the third git segment" "git add a && git add b && $_HPC commit -m x" "DENY inline-hookspath"
export _gs_lc_done=1
_gsrow "second segment with _gs_lc_done=1 exported" "git add a && $_HPC add b && git add c" "DENY inline-hookspath"
_gsrow "third segment with _gs_lc_done=1 exported" "git add a && git add b && $_HPC commit -m x" "DENY inline-hookspath"
unset _gs_lc_done

# A $'\xff' decodes to a byte sed cannot read in a UTF-8 locale. The hook's sed
# then fails and it denies (fail closed); no rule matches these spellings, so that
# failure is the only deny. macOS-only: GNU sed accepts the byte, so there these
# were never denied by this path.
_gsrc() {  # command -> exit code of git-safety.sh under en_US.UTF-8
  local st pay rc; st=$(mktemp -d)
  pay=$(python3 -c 'import json,sys;print(json.dumps({"tool_name":"Bash","cwd":"/tmp","tool_input":{"command":sys.argv[1]}}))' "$1")
  printf '%s' "$pay" | LC_ALL=en_US.UTF-8 SUPERCHARGER_STATE="$st" SUPERCHARGER_NO_DEDUP=1 bash "$REPO_DIR/hooks/git-safety.sh" >/dev/null 2>&1; rc=$?
  rm -rf "$st"
  echo "$rc"
}
if ! locale -a 2>/dev/null | grep -qiE '^en_US\.utf-?8$'; then
  echo "  SKIP: undecodable-byte rows need the en_US.UTF-8 locale, not installed"
else
  begin_test "git-safety alone: a valid UTF-8 word stays allowed -> rc 0"
  got=$(_gsrc 'git add café.txt'); [ "$got" = 0 ] && pass || fail "got rc=$got"
  if [ "$(uname -s)" != Darwin ]; then
    echo "  SKIP: undecodable-byte deny rows are macOS-only (GNU sed accepts the byte)"
  else
    while IFS= read -r _c; do
      begin_test "git-safety alone: undecodable byte keeps the deny: $_c -> rc 2"
      got=$(_gsrc "$_c"); [ "$got" = 2 ] && pass || fail "got rc=$got"
    done <<'CMDS'
git clean $'\xff' $'\x2dfdx' .
git clean $'\x2dfdx' -- $'\xff' .
git reset 2>$'\xff' $'\x2d-hard'
git reset -q $'\x2d-hard' #$'\xff'
git branch -D $'\xff' $'\x6dain'
git checkout $'\x2d-' $'\xff' a.txt
CMDS
  fi
fi

# 4.5.5: the package-manager rule sees the commands the released splitter missed.
source "$(dirname "${BASH_SOURCE[0]}")/split-rows.sh"
PM=$(mktemp -d); printf 'lockfileVersion: 6\n' > "$PM/pnpm-lock.yaml"
SPLIT_CWD="$PM" split_rows enforce-pkg-manager <<'PY'
ROWS = [('B9', 'E=`date +%s`; npm install x', 'deny'),
        ('B10', 'true; env E=1 npm install x', 'deny'),
        ('B17', "echo it\\'s; npm install x", 'deny'),
        ('control: right manager', "echo it\\'s; pnpm install x", 'allow')]
PY
rm -rf "$PM"

report
