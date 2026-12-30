#!/usr/bin/env bash
# Suite for commit-guard.sh's default-branch check (v4.0.18)
#
# The rule existed only in prose — guardrails.md and Claude Code's own operating
# instructions both say to branch first, and nothing enforced it. Measured before
# this check existed: `git commit -m "wip"` on master was allowed by all 160
# hooks. A rule stated in a description with no mechanism is the highest-yield
# hook candidate this project has found.
#
# The restraint half carries more weight than the detection half. This fires on a
# command developers run constantly, so it must be silent on a feature branch,
# silent when it cannot determine the default, and silent after the first ask.
# Measured across three local repos when it was written: two were on feature
# branches (silent), one was on master — this repo, which is trunk-based on
# purpose and therefore needs the documented escape hatch to be real.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/commit-guard.sh"

# A real git repo, optionally with a remote so `symbolic-ref origin/HEAD`
# resolves the way it does in a clone.
_mkrepo() {  # $1 = branch to end on, $2 = default branch, $3 = "noremote" to skip
  local d def; d=$(mktemp -d); def="${2:-main}"
  git -C "$d" init -q -b "$def" 2>/dev/null
  git -C "$d" config user.email t@example.com
  git -C "$d" config user.name t
  printf 'x\n' > "$d/f.txt"
  git -C "$d" add f.txt 2>/dev/null
  git -C "$d" commit -q -m init 2>/dev/null
  if [ "${3:-}" != "noremote" ]; then
    local r; r=$(mktemp -d)
    git init -q --bare -b "$def" "$r" 2>/dev/null
    git -C "$d" remote add origin "$r" 2>/dev/null
    git -C "$d" push -q origin "$def" 2>/dev/null
    git -C "$d" remote set-head origin "$def" 2>/dev/null
  fi
  [ "$1" != "$def" ] && git -C "$d" switch -q -c "$1" 2>/dev/null
  printf '%s' "$d"
}

# $1 = repo, $2 = command (default: a plain commit), $3 = shared state dir
_verdict() {
  local repo="$1" cmd="${2:-git commit -m \"wip\"}" st="${3:-$(mktemp -d)}" out
  out=$(printf '{"session_id":"b1","tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' \
        "$(printf '%s' "$cmd" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))')" "$repo" \
      | (cd "$repo" && HOME="$st" SUPERCHARGER_STATE="$st" bash "$HOOK" 2>/dev/null))
  case "$out" in
    *'"ask"'*)  printf 'ask' ;;
    *'"deny"'*) printf 'deny' ;;
    *)          printf 'allow' ;;
  esac
}

echo "=== commit-guard: default-branch check ==="

begin_test "default-branch: committing on the default branch asks"
R=$(_mkrepo main); ST=$(mktemp -d)
[ "$(_verdict "$R" "" "$ST")" = ask ] && pass || fail "commit on main was silent"

begin_test "default-branch: it asks ONCE per session per repo"
# A release cuts several commits in a row; re-asking each time is how a guard
# gets switched off.
[ "$(_verdict "$R" "" "$ST")" = allow ] && pass || fail "asked twice in one session"
rm -rf "$R" "$ST"

begin_test "default-branch: a feature branch is silent"
R=$(_mkrepo feat/x)
[ "$(_verdict "$R")" = allow ] && pass || fail "asked while on a feature branch"
rm -rf "$R"

begin_test "default-branch: master as the default also asks"
R=$(_mkrepo master master)
[ "$(_verdict "$R")" = ask ] && pass || fail "only recognised 'main'"
rm -rf "$R"

begin_test "default-branch: a project can opt out"
# Not theoretical — THIS repo is trunk-based and needs it. The agent cannot
# write that file itself (the selfmod guard denies it), which is the point:
# the escape hatch is a human decision.
R=$(_mkrepo main)
printf '{"allowDefaultBranchCommits": true}\n' > "$R/.supercharger.json"
[ "$(_verdict "$R")" = allow ] && pass || fail "opt-out was ignored"
rm -rf "$R"

begin_test "default-branch: the env kill switch is honoured"
R=$(_mkrepo main); ST=$(mktemp -d)
OUT=$(printf '{"session_id":"k","tool_name":"Bash","tool_input":{"command":"git commit -m \\"x\\""},"cwd":"%s"}' "$R" \
  | (cd "$R" && HOME="$ST" SUPERCHARGER_STATE="$ST" SUPERCHARGER_DEFAULT_BRANCH_GUARD=0 bash "$HOOK" 2>/dev/null))
case "$OUT" in *'"ask"'*) fail "kill switch ignored" ;; *) pass ;; esac
rm -rf "$R" "$ST"

begin_test "default-branch: git commit --help is not a commit"
R=$(_mkrepo main)
[ "$(_verdict "$R" "git commit --help")" = allow ] && pass || fail "asked on a help invocation"

begin_test "default-branch: an unrelated git command is silent"
[ "$(_verdict "$R" "git status")" = allow ] && pass || fail "asked on git status"
rm -rf "$R"

begin_test "default-branch: no remote, conventional name, still asks"
R=$(_mkrepo main main noremote)
[ "$(_verdict "$R")" = ask ] && pass || fail "fell back too conservatively"
rm -rf "$R"

begin_test "default-branch: no remote and an unconventional name stays SILENT"
# The restraint that keeps this honest: with no origin/HEAD there is no way to
# know `trunk` is the default, and guessing from the CURRENT branch would make
# every branch its own default and the check vacuous.
R=$(_mkrepo trunk trunk noremote)
[ "$(_verdict "$R")" = allow ] && pass || fail "guessed a default it could not know"
rm -rf "$R"

# --- v4.0.30: severity order, not cost order ---------------------------------
# The default-branch ASK sat before the staged-secret DENY and RETURNED, so on
# the first commit of a session on the default branch the diff was never scanned
# for credentials. Measured against the pre-fix hook, same repo, same staged key:
#
#   1st commit attempt this session   ask    (branch advisory; secret unscanned)
#   2nd commit attempt this session   deny   (secret caught)
#
# The ask invites approval in its own wording — "if that is deliberate ... go
# ahead" — so the likely outcome was the key reaching git history. A weaker
# advisory must never pre-empt a stronger check.
_CDB_KEY="sk-ant-api03-$(printf 'D%.0s' $(seq 95))"

begin_test "severity order: a staged credential DENIES on the very first attempt"
R=$(_mkrepo main); ST=$(mktemp -d)
printf 'k = "%s"\n' "$_CDB_KEY" > "$R/conf.py"; git -C "$R" add conf.py 2>/dev/null
[ "$(_verdict "$R" "" "$ST")" = deny ] && pass \
  || fail "branch advisory pre-empted the secret scan on the first commit"
rm -rf "$R" "$ST"

begin_test "severity order: the branch advisory still fires when the diff is clean"
# The control that keeps the fix from being "delete the advisory".
R=$(_mkrepo main); ST=$(mktemp -d)
printf 'x = 1\n' > "$R/ok.py"; git -C "$R" add ok.py 2>/dev/null
[ "$(_verdict "$R" "" "$ST")" = ask ] && pass || fail "default-branch ask was lost"
rm -rf "$R" "$ST"

# --- an empty pattern list is not "no secrets" -------------------------------
# `_CP=$(IFS='|'; echo "${SECRET_PATTERNS[*]}")` yields "" if the lib fails to
# source, and `grep -qE ""` matches EVERY line — so a load failure would deny
# every commit in the repo. The substitution swallows the error, so neither
# verdict is honest: say the scan did not happen.
begin_test "a missing pattern library asks, and does not deny everything"
R=$(_mkrepo main); ST=$(mktemp -d); H=$(mktemp -d)
cp -R "$REPO_DIR/hooks" "$H/hooks"; rm -f "$H/hooks/lib-secret-patterns.sh"
_CDB_OUT=$(printf '{"session_id":"cdb","tool_name":"Bash","tool_input":{"command":"git commit -m wip"},"cwd":"%s"}' "$R" \
  | (cd "$R" && HOME="$ST" SUPERCHARGER_STATE="$ST" bash "$H/hooks/commit-guard.sh" 2>/dev/null))
case "$_CDB_OUT" in
  *'"ask"'*)  pass ;;
  *'"deny"'*) fail "empty pattern list denied a clean commit — grep -qE '' matches everything" ;;
  *)          fail "unscanned commit allowed silently" ;;
esac
rm -rf "$R" "$ST" "$H"

# --- the branch advisory must not end the hook before the code scan -----------
_raw() { # <repo> <state>
  printf '{"session_id":"b3","tool_name":"Bash","tool_input":{"command":"git commit -m wip"},"cwd":"%s"}' "$1" \
    | (cd "$1" && HOME="$2" SUPERCHARGER_STATE="$2" bash "$HOOK" 2>/dev/null)
}
R=$(_mkrepo master master); ST=$(mktemp -d)
printf 'x = eval(y)\n' > "$R/a.py"; git -C "$R" add a.py
OUT=$(_raw "$R" "$ST")
begin_test "default-branch: B3 the first commit is still code-scanned, one ask"
[ "$(printf '%s' "$OUT" | jq -s 'length' 2>/dev/null)" = 1 ] || OUT="not one object: $OUT"
case "$OUT" in *'"ask"'*) case "$OUT" in *'eval()'*) case "$OUT" in *'default branch'*) pass ;; *) fail "$OUT" ;; esac ;; *) fail "$OUT" ;; esac ;; *) fail "$OUT" ;; esac
OUT=$(_raw "$R" "$ST")
begin_test "default-branch: B5 the second time asks about the code only"
case "$OUT" in *'default branch'*) fail "$OUT" ;; *'"ask"'*'eval()'*) pass ;; *) fail "$OUT" ;; esac
rm -rf "$R" "$ST"

# A hook killed while it builds the ask has asked nothing: it must ask next time.
R=$(_mkrepo master master); ST=$(mktemp -d); K=$(mktemp -d); mkdir -p "$K/blastdir" "$K/bin"; : > "$K/blastdir/a"
printf '#!/bin/sh\ncase "$*" in *blastdir*) : > "%s/reached"; sleep 8 ;; esac\nexec "%s" "$@"\n' "$K" "$(type -P find)" > "$K/bin/find"; chmod +x "$K/bin/find"
printf '{"session_id":"b4","tool_name":"Bash","tool_input":{"command":"rm -rf %s/blastdir; git commit -m wip"},"cwd":"%s"}' "$K" "$R" > "$K/p.json"
( cd "$R" && PATH="$K/bin:$PATH" HOME="$ST" SUPERCHARGER_STATE="$ST" exec bash "$HOOK" < "$K/p.json" > "$K/out" 2>/dev/null ) &
_hp=$!; _n=0
while [ ! -f "$K/reached" ] && [ "$_n" -lt 600 ]; do sleep 0.1; _n=$((_n + 1)); done
kill -9 "$_hp" 2>/dev/null; wait "$_hp" 2>/dev/null
begin_test "default-branch: B21 a hook killed before the ask leaves no ack"
[ -f "$K/reached" ] && [ ! -s "$K/out" ] && ! ls "$ST"/scope/.default-branch-ack-* >/dev/null 2>&1 \
  && pass || fail "reached=$([ -f "$K/reached" ] && echo y) out=$(cat "$K/out") $(ls -A "$ST/scope" 2>/dev/null)"
OUT=$(_raw "$R" "$ST")
begin_test "default-branch: B22 an ask that was sent leaves the ack"
case "$OUT" in *'default branch'*) ls "$ST"/scope/.default-branch-ack-* >/dev/null 2>&1 && pass || fail "no ack" ;; *) fail "$OUT" ;; esac
rm -rf "$R" "$ST" "$K"

report
