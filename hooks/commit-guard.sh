#!/usr/bin/env bash
# Claude Supercharger — Commit Guard (consolidated)
# Event: PreToolUse | Matcher: Bash
#
# ONE hook, three independent self-gating checks on `git commit`. Merged from the
# former commit-coauthor-guard.sh + commit-check.sh + commit-secret-guard.sh to
# remove 2 process forks from EVERY Bash call (they each fired + fast-exited).
# Behavior is identical — each check keeps its own opt-in/disable flag and its own
# block reason; any check can deny. Order: cheap → expensive (coauthor grep,
# conventional-format parse, then the staged-diff secret scan which forks git).
# Disable: SUPERCHARGER_COMMIT_SECRET_GUARD=0  |  SUPERCHARGER_FOCUSED_TEST_GUARD=0  |  SUPERCHARGER_COMMIT_CODE_SCAN=0
#          SUPERCHARGER_DEFAULT_BRANCH_GUARD=0
# The "Effect:" line of an ask: SUPERCHARGER_BLAST=0
set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh"

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
SECONDS=0   # the scan deadline counts from here, not from an exported value
. "${BASH_SOURCE[0]%/*}/lib-deny.sh"; sc_read_input _INPUT

# Shared fast-path: nothing here matters unless the command mentions a commit.
case "$_INPUT" in *commit*) ;; *) exit 0 ;; esac

# Extract the command once (jq, python fallback).
CMD=$(printf '%s\n' "$_INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
if [ -z "$CMD" ]; then
  CMD=$(printf '%s\n' "$_INPUT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('tool_input',{}).get('command',''))" 2>/dev/null || echo "")
fi
[ -z "$CMD" ] && exit 0

# Confirm a real `git commit` (word boundary — leaves commit-tree/commit-graph alone;
# leading boundary handles chained commands like `... && git commit`).
# A grep that cannot run is no answer: never report a finding nobody made. Remember it and
# ask only after the secret scan, so a weaker check never pre-empts a stronger one.
_CG_BLIND=""
_CG_AMEND=""   # set below when the commit amends one a remote already has
_cg_has() {  # TEXT GREP-ARGS... ; call it from this shell, not a subshell: it sets _CG_BLIND
  sc_text_grep "$@"
  case $? in 0) return 0 ;; 1) return 1 ;; esac
  _CG_BLIND=1; return 1
}
# Every ask of this hook goes through here. The effect line (lib-blast.sh) counts files
# with no deadline of its own, so it runs apart: 3 s at most, none from 8 s on, and the
# ask never waits longer for it.
_cg_ask() {  # REASON [REMEDY] ; returns the status of printing the ask
  local why="$1" tmp pid end=$((SECONDS + 3)) effect=""
  # Time and switch first: matching a very long command costs time too.
  if [ "${SUPERCHARGER_BLAST:-1}" != 0 ] && [ "$SECONDS" -lt 8 ]; then case "$CMD" in *"git push"*|*rm\ -*[rR]*|*rm\ --recursive*)
    if tmp=$(mktemp 2>/dev/null); then
      # No stdio of its own: whatever outlives the kill must not hold the pipe.
      ( . "$HOOKS_DIR/lib-blast.sh" && blast_summary "$CMD" && printf '%s' "$BLAST" > "$tmp" ) >/dev/null 2>&1 </dev/null &
      pid=$!
      while kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$end" ]; do sleep 0.1; done
      if kill -0 "$pid" 2>/dev/null; then
        kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
      else
        effect=$(cat "$tmp" 2>/dev/null)
      fi
      rm -f "$tmp" 2>/dev/null
    fi ;;
  esac; fi
  [ -z "$effect" ] || why="$why  Effect: $effect."
  # sc_decision must not run the summary again.
  SUPERCHARGER_BLAST=0
  sc_decision ask "$why" "${2:-}"
}
_cg_blind_ask() {
  _cg_ask "grep could not run, so this command, which may be a commit, has NOT been fully checked (secrets, amend, commit trailers).${_CG_AMEND:+ Also: $_CG_AMEND}" "check that grep works in this shell, or confirm if you know the commit is safe."
  exit 0
}
_cg_has "$CMD" -E '(^|[^a-zA-Z0-9_-])git[[:space:]]+commit([[:space:]]|$)' || {
  # Not even known to be a commit: ask only if it could be one.
  [ -n "$_CG_BLIND" ] && case "$CMD" in *git*commit*) _cg_blind_ask ;; esac
  exit 0
}

PROJECT_DIR=$(printf '%s\n' "$_INPUT" | jq -r '.cwd // .workspace.current_dir // empty' 2>/dev/null || true); [ -z "$PROJECT_DIR" ] && PROJECT_DIR="$PWD"
init_hook_suppress "$PROJECT_DIR"

_deny() {  # $1 = reason (plain text) → emit PreToolUse deny + exit 2
  sc_decision deny "$1"
  exit 2
}

# Staged diff for Check 3 and Check 4. Repo config (external diff, textconv,
# diff.relative) must not change what is scanned.
_CG_DIFF=(git -c diff.relative=false diff --cached --unified=0 --no-color --no-ext-diff)

# A configured textconv (UTF-16 is only readable that way) is a second diff, run after
# the raw one has been scanned, once per commit, under the scan deadline.
# GIT_CONFIG is unset because `git config` obeys it and `git diff` does not.
_CG_CONVD=""
( unset GIT_CONFIG; git -C "$PROJECT_DIR" config --get-regexp '^diff\..*\.textconv$' >/dev/null 2>&1 )
if [ $? -ne 1 ]; then
  _CG_CONVD=$(mktemp -d 2>/dev/null) || { _CG_CONVD="${TMPDIR:-/tmp}/commit-conv.$$"; mkdir "$_CG_CONVD" 2>/dev/null; }
  # Replaces the timing trap of lib-suppress, so it calls that too.
  trap 'rm -rf "$_CG_CONVD" 2>/dev/null; _emit_hook_timing' EXIT
  # shellcheck source=hooks/lib-bounded-run.sh
  . "$HOOKS_DIR/lib-bounded-run.sh"
fi
# Writes $_CG_CONVD/conv on the first call. Returns git's status, 124 when out of time.
_cg_convert() {
  local left=$((9 - SECONDS)) rc=124
  if [ ! -f "$_CG_CONVD/rc" ]; then
    : > "$_CG_CONVD/conv"
    if [ "$left" -gt 0 ]; then
      rc=0
      sc_bounded_run "$left" "${_CG_DIFF[@]}" --textconv > "$_CG_CONVD/conv" 2>/dev/null || rc=$?
    fi
    echo "$rc" > "$_CG_CONVD/rc"
  fi
  return "$(cat "$_CG_CONVD/rc")"
}
# `+++ ` is a file header only between `diff ` and `@@`; inside a hunk it is content.
_cg_added() {
  LC_ALL=C awk '/^diff /{h=1; next} /^@@/{h=0; next} !h && /^\+/{print substr($0, 2)}'
}

# ─── Amend of a commit a remote branch already holds ─────────────────────────
# Rewriting it forces a force-push and breaks every clone that pulled it (found
# 2026-10-26 from the OpenCode/MiMo prompts). The git fork runs only on --amend.
# Only noted here and asked after Check 3: asking now ended the hook, so a staged
# secret and an AI trailer were never looked for. Any other ask carries the note.
if _cg_has "$CMD" -E '(^|[^a-zA-Z0-9_-])git[[:space:]]+commit[[:space:]][^;&|]*--amend([[:space:]]|$)' \
   && ! check_hook_disabled "commit-amend-pushed"; then
  _CA_REMOTE=$(git -C "$PROJECT_DIR" branch -r --contains HEAD 2>/dev/null | head -1 | tr -d ' ')
  if [ -n "$_CA_REMOTE" ]; then
    _CG_AMEND="git commit --amend rewrites HEAD, which $_CA_REMOTE already has; pushing it then needs a force-push and breaks clones that pulled it."
  fi
fi

# ─── Check 1: AI co-author guard (default ON since 4.4) ──────────────────────
# A Co-Authored-By trailer naming an AI tool is denied; a human co-author is not.
# The message is read from the command (-m, a heredoc) and from a -F/--file file.
# Opt out: SUPERCHARGER_COAUTHOR_GUARD=0 or touch scope/.coauthor-guard-off.
# SUPERCHARGER_COAUTHOR_GUARD=1 (or scope/.coauthor-guard) also denies a HUMAN one,
# which was this check's only behaviour before 4.4.
if ! check_hook_disabled "commit-coauthor-guard"; then
  _ca_mode=ai
  case "${SUPERCHARGER_COAUTHOR_GUARD:-}" in
    0) _ca_mode=off ;;
    1) _ca_mode=all ;;
    *) if [ -f "$SUPERCHARGER_STATE/scope/.coauthor-guard-off" ]; then _ca_mode=off
       elif [ -f "$SUPERCHARGER_STATE/scope/.coauthor-guard" ]; then _ca_mode=all; fi ;;
  esac
  if [ "$_ca_mode" != off ]; then
    case "$CMD" in *"git commit --help"*|*"git commit -h"*) ;; *)
      _ca_msg="$CMD"
      # -F <file> / --file=<file>: the message lives in the file.
      if [[ "$CMD" =~ (^|[[:space:]])(-F|--file)[=[:space:]]+[\"\']?([^\"\'[:space:];&|]+) ]]; then
        _ca_f="${BASH_REMATCH[3]}"
        case "$_ca_f" in /*) ;; \~/*) _ca_f="${HOME:-}/${_ca_f#??}" ;; *) _ca_f="$PROJECT_DIR/$_ca_f" ;; esac
        # Both ends: trailers sit last, and a long message is not read whole.
        [ -f "$_ca_f" ] && _ca_msg="$_ca_msg"$'\n'"$(head -c 65536 "$_ca_f" 2>/dev/null)"$'\n'"$(tail -c 65536 "$_ca_f" 2>/dev/null)"
      fi
      _ca_ai='co-authored-by:[^[:cntrl:]]*(claude|anthropic|openai|chatgpt|gpt-?[0-9]|copilot|cursor|codeium|windsurf|gemini|codex|devin|aider|sourcegraph|cody|tabnine|codewhisperer|amazon q|jules|kiro|\[bot\]|noreply@(anthropic|openai)\.com)'
      if { [ "$_ca_mode" = all ] && _cg_has "$_ca_msg" -iE 'co-authored-by:'; } \
         || _cg_has "$_ca_msg" -iE "$_ca_ai"; then
        echo "[Supercharger] commit-coauthor-guard: blocked AI attribution trailer" >&2
        _deny 'This commit message contains a "Co-Authored-By:" trailer naming an AI tool. Commits here carry no AI attribution. Remove that line from the commit message and commit again. (Opt out: SUPERCHARGER_COAUTHOR_GUARD=0)'
      fi
    ;; esac
  fi
fi

# ─── Check 2: Conventional Commit format (opt-in via .conventional-commits) ──
if [ -f "$SUPERCHARGER_STATE/.conventional-commits" ] && ! check_hook_disabled "commit-check"; then
  # One parser call: normalising and splitting the command cost a fork per segment, and
  # a long chain outlasted the hook timeout before the secret scan ran.
  # The parser may take 3 s and the secret scan needs the rest of the 15 s: with 5 s
  # already gone, do not start it, and treat the subject as unknown.
  MSG=""
  if [ "$SECONDS" -lt 5 ]; then
    MSG=$(printf '%s\n' "$CMD" | python3 "$HOOKS_DIR/commit-message-detect.py" "$PROJECT_DIR" 2>/dev/null) || MSG=""
  fi
  if [ -n "$MSG" ]; then
    # Per-repo: `git config supercharger.commitTypes "words notes"` adds types for
    # this repo; the value `off` turns the check off for it. Tokens outside
    # [a-z0-9-] are dropped, so the value can't reshape the regex.
    _CC_REPO=$(git -C "$PROJECT_DIR" config --get supercharger.commitTypes 2>/dev/null || true)
    _CC_EXTRA=""; set -f
    for _t in ${_CC_REPO//[,|]/ }; do
      case "$_t" in off|*[!a-z0-9-]*) ;; *) _CC_EXTRA="${_CC_EXTRA:+$_CC_EXTRA|}$_t" ;; esac
    done
    set +f
    if [ "$_CC_REPO" != off ] && [[ "$MSG" != "Merge "* ]]; then
      _CC_TYPES="feat|fix|chore|docs|style|refactor|test|perf|ci|build|revert${_CC_EXTRA:+|$_CC_EXTRA}"
      if ! _cg_has "$MSG" -E "^(${_CC_TYPES})(\([^)]+\))?!?: .+" && [ -z "$_CG_BLIND" ]; then
        echo "" >&2
        echo "Supercharger blocked this commit (conventional-commit format)." >&2
        echo "  Command: $CMD" >&2
        _deny "commit message does not follow conventional commit format.
  Expected : type(scope): description  or  type: description  or  type!: description (breaking)
  Valid types: ${_CC_TYPES//|/, }
  This repo uses other types? git config supercharger.commitTypes \"type1 type2\" (or \"off\")
  Examples  : feat(auth): add OAuth support
              fix: resolve null pointer in parser
              feat!: drop Node 16 support (breaking change)"
      fi
    fi
  fi
fi

# ─── Check 3: secret in the staged diff (default ON) ─────────────────────────
# An ask ends the hook, so what is found here that does not end the scan is only noted,
# and one ask at the end names all of it.
_CG_FOCUSED=""
if [ "${SUPERCHARGER_COMMIT_SECRET_GUARD:-1}" != "0" ] || [ "${SUPERCHARGER_FOCUSED_TEST_GUARD:-1}" != "0" ]; then
  ( [ -n "$PROJECT_DIR" ] && [ -d "$PROJECT_DIR" ] && cd "$PROJECT_DIR" 2>/dev/null || exit 0
    git rev-parse --git-dir >/dev/null 2>&1 || exit 0
    # Exported: awk in a UTF-8 locale stops at the first byte that is not UTF-8.
    export LC_ALL=C
    # `wait` on the background scan must give grep's status: with pipefail a match that ends
    # grep early fails the writer, and the writer's status read as "no match".
    set +o pipefail
    # A failed git or awk is "not scanned", never "nothing staged". What it did print is
    # still scanned: a secret found there is a deny.
    _part=0
    _cg_scan() {  # DIFF-TEXT [timed] -> exits this subshell on a secret or an unfinished scan
      ADDED=$(printf '%s\n' "$1" | _cg_added) || _part=43
      [ -n "$ADDED" ] || return 0
      # shellcheck source=hooks/lib-secret-patterns.sh
      . "$HOOKS_DIR/lib-secret-patterns.sh"
      _CP=$(IFS='|'; echo "${SECRET_PATTERNS[*]}")
      # An empty pattern is not "no secrets", it is "no patterns" — and
      # `grep -qE ""` matches EVERY line, so a failed source would deny every
      # commit in the repo. The load failure is invisible here because the
      # command substitution above swallows it. Neither verdict is honest:
      # say the scan did not happen. (write-secret-guard takes `|| exit 0` on
      # the same lib and fails OPEN — noted, tracked separately.)
      if [ "${SUPERCHARGER_COMMIT_SECRET_GUARD:-1}" != "0" ]; then
        [ -n "$_CP" ] || exit 43
        if [ "${#ADDED}" -le 1000000 ] && [ -z "${2:-}" ]; then
          sc_text_grep "$ADDED" -E "$_CP"
        else
          # About 0.5 s per MB. Past the hook timeout (15 s) the hook is killed and says
          # nothing at all, so stop at 9 s and ask.
          printf '%s\n' "$ADDED" 2>/dev/null | grep -qE "$_CP" >/dev/null 2>&1 &
          _gp=$!
          while kill -0 "$_gp" 2>/dev/null; do
            [ "$SECONDS" -lt 9 ] || { kill "$_gp" 2>/dev/null; exit 45; }
            sleep 0.1
          done
          wait "$_gp"
        fi
        case $? in 0) exit 42 ;; 1) ;; *) exit 43 ;; esac
      fi
    }
    DIFF=$("${_CG_DIFF[@]}" --no-textconv 2>/dev/null) || _part=43
    [ -z "$DIFF" ] && exit "$_part"
    _cg_scan "$DIFF"
    if [ -n "$_CG_CONVD" ]; then
      _cg_convert
      case $? in 0) ;; 124) exit 45 ;; *) _part=43 ;; esac
      _conv=$(cat "$_CG_CONVD/conv")
      if [ -n "$_conv" ] && [ "$_conv" != "$DIFF" ]; then
        _cg_scan "$_conv" timed   # little of the deadline may be left
        DIFF="$DIFF"$'\n'"$_conv"
      fi
    fi
    [ "$_part" -eq 0 ] || exit "$_part"
    [ "${SUPERCHARGER_FOCUSED_TEST_GUARD:-1}" = "0" ] && exit 0
    # A focused test (it.only, describe.only, fit, fdescribe) left in a JS/TS test file
    # makes the runner skip every other test, and CI still goes green.
    # The path is the whole rest of the header: git appends a TAB to a name with a
    # space and quotes an unusual one.
    printf '%s\n' "$DIFF" | awk '/^diff /{h=1; f=0; next} /^@@/{h=0; next} h && /^\+\+\+ /{p=substr($0, 5); sub(/\t$/, "", p); sub(/"$/, "", p); f=(p ~ /(test|spec)[^\/]*\.(js|jsx|ts|tsx|mjs|cjs|mts|cts)$/ || p ~ /__tests__\//); next} !h && f && /^\+/' \
      | LC_ALL=C grep -qE '(^|[^A-Za-z0-9_.$])((describe|it|test|context|suite)(\.describe)?\.only|f(it|describe))[[:space:]]*\('
    # Decided by grep's own status.
    case "${PIPESTATUS[2]}" in 0) exit 44 ;; 1) exit 0 ;; *) exit 43 ;; esac )
  _CG_RC=$?
  if [ "$_CG_RC" -eq 43 ]; then
    echo "[Supercharger] commit-guard: the staged-diff checks could not run — commit NOT scanned" >&2
    _CG_R="Supercharger could not run its checks on these staged changes, so they have NOT been fully scanned for secrets and focused tests.

Committing is not reversible once pushed. Confirm the diff carries no credentials, or re-run once the installation is repaired.${_CG_AMEND:+

Also: $_CG_AMEND}"
    _cg_ask "$_CG_R"
    exit 0
  fi
  if [ "$_CG_RC" -eq 45 ]; then
    _cg_ask "the staged changes are too large to scan in time, so they have NOT been fully checked for secrets or focused tests.${_CG_AMEND:+ Also: $_CG_AMEND}" "commit large data files on their own and check them for credentials, or confirm if you know the content is safe."
    exit 0
  fi
  if [ "$_CG_RC" -eq 44 ]; then
    _CG_FOCUSED="the staged changes add a focused test (.only, fit or fdescribe). The runner then skips every other test and CI still passes."
  fi
  if [ "$_CG_RC" -eq 42 ]; then
    echo "[Supercharger] commit-secret-guard: SECRET in staged diff — blocking commit" >&2
    BLOG="$SUPERCHARGER_STATE/scope/.blocked-commands"; mkdir -p "$(dirname "$BLOG")" 2>/dev/null || true
    printf '[%s] secret in staged commit — blocked\n' "$(date '+%Y-%m-%d %H:%M')" >> "$BLOG" 2>/dev/null || true
    SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true); [ -z "$SID" ] && SID="default"
    echo "secrets" > "$SUPERCHARGER_STATE/scope/.scan-alert-${SID}" 2>/dev/null || true
    _deny 'The staged changes introduce a value matching a known secret/credential format (API key, token, private key, or wallet key). Blocking this commit to prevent leaking it into git history. Remove the secret from the staged files (use an env var or a secrets manager), re-stage, and commit again. If this is a false positive, run the commit yourself in the terminal.'
  fi
fi

# ─── Check 2b (runs AFTER the secret scan — see below) ───────────────────────
#
# ORDER IS BY SEVERITY, NOT BY COST. This block used to sit before Check 3, and
# because it emits an ask and RETURNS, a staged credential was never scanned on
# the first commit of a session on the default branch. Measured, same repo, same
# staged key:
#
#   1st commit attempt this session   ask   (branch advisory; secret not scanned)
#   2nd commit attempt this session   deny  (secret caught)
#
# The ask actively invites approval — "if that is deliberate ... go ahead" — so
# the likely outcome was the key landing in git history. A weaker advisory must
# never pre-empt a stronger check. The file comment said "cheap -> expensive",
# which is a perf ordering; both checks fork only after the `git commit` gate has
# already matched, so there is nothing to buy by going cheap-first here.
#
# The rule exists in prose and had no mechanism: guardrails.md and Claude Code's
# own instructions both say to branch first, and nothing enforced it. Measured
# before this: `git commit -m "wip"` on master was allowed by all 160 hooks.
# A rule stated in a description with no mechanism is the highest-yield hook
# candidate this project has found (see the coverage-diff research notes).
#
# ASK, never deny, and only when actually ON the default branch — so it is silent
# in the normal case of working on a feature branch. Measured across three local
# repos: two were on feature branches (silent), one was on master. That one is
# THIS repo, which is trunk-based on purpose, so the escape hatch is not
# theoretical — `"allowDefaultBranchCommits": true` in .supercharger.json turns it
# off for projects that commit to the trunk deliberately.
#
# Asks once per session per repo: a release cuts several commits in a row, and
# re-asking each time is how a guard gets switched off.
#
# The fork is paid ONLY here, after the `git commit` gate has already matched,
# so ordinary Bash calls are untouched.
_CG_BRANCH=""; _DB_ACK=""
if [ "${SUPERCHARGER_DEFAULT_BRANCH_GUARD:-1}" != "0" ] \
   && ! check_hook_disabled "commit-default-branch"; then
  _db_allow=false
  case "$CMD" in *"git commit --help"*|*"git commit -h"*) _db_allow=true ;; esac
  if [ -f "$PROJECT_DIR/.supercharger.json" ] \
     && grep -q '"allowDefaultBranchCommits"[[:space:]]*:[[:space:]]*true' "$PROJECT_DIR/.supercharger.json" 2>/dev/null; then
    _db_allow=true
  fi
  if [ "$_db_allow" = false ]; then
    _DB_BRANCH=$( (cd "$PROJECT_DIR" 2>/dev/null && git rev-parse --abbrev-ref HEAD 2>/dev/null) || true )
    # The default branch as the REMOTE reports it, falling back to the common
    # names. Never guess from the current branch — that would make every branch
    # its own default and the check vacuous.
    _DB_DEFAULT=$( (cd "$PROJECT_DIR" 2>/dev/null && git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|^origin/||') || true )
    if [ -z "$_DB_DEFAULT" ]; then
      case "$_DB_BRANCH" in main|master) _DB_DEFAULT="$_DB_BRANCH" ;; esac
    fi
    if [ -n "$_DB_BRANCH" ] && [ -n "$_DB_DEFAULT" ] && [ "$_DB_BRANCH" = "$_DB_DEFAULT" ]; then
      _DB_KEY=$(printf '%s' "$PROJECT_DIR" | tr -c 'A-Za-z0-9' '-' | tail -c 60)
      _DB_SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
      _DB_ACK="$SUPERCHARGER_STATE/scope/.default-branch-ack-${_DB_SID:-nosession}${_DB_KEY}"
      if [ ! -f "$_DB_ACK" ]; then
        # v4.1.10: the `if [ -n "$_RSN" ]` this replaces was a fail-open — when
        # the escaping fork failed the guard asked nothing at all and the commit
        # went to the default branch unremarked. No fork builds this note.
        _CG_BRANCH="this commit lands directly on $_DB_BRANCH, the default branch. Asked once per session per repo."
      fi
    fi
  fi
fi

# ─── Check 4: code-vulnerability patterns in the staged diff (default ON) ─────
# The write-time code-security-scanner only sees each single Write/Edit Claude
# makes; it misses vulns that emerge across several edits, in human edits, or in
# code that predates the hook. This is the commit-boundary backstop, reusing the
# SAME patterns (lib_code_patterns.py) so the two enforcement points can't drift.
# ASKS (not deny) — like the write-time scanner it may be intentional in a test or
# security tool. Disable: SUPERCHARGER_COMMIT_CODE_SCAN=0.
# The content goes to python on stdin: Linux caps one environment string at 128 KB and
# python then did not start. A scan that crashes or runs out of time is asked about.
_CV=""; _CG_LATE=""
if [ "${SUPERCHARGER_COMMIT_CODE_SCAN:-1}" != "0" ]; then
  _CV_TMP=$(mktemp 2>/dev/null) || _CV_TMP="${TMPDIR:-/tmp}/commit-codescan.$$"
  # In the background: git and awk have no deadline of their own, and a hook killed at
  # 15 s loses every note above. No stdio of its own, so nothing left over holds the pipe.
  ( [ -n "$PROJECT_DIR" ] && [ -d "$PROJECT_DIR" ] && cd "$PROJECT_DIR" 2>/dev/null || exit 0
    git rev-parse --git-dir >/dev/null 2>&1 || exit 0
    DIFF=$("${_CG_DIFF[@]}" --no-textconv 2>/dev/null || true)
    [ -z "$DIFF" ] && exit 0
    if [ -n "$_CG_CONVD" ]; then
      _cg_convert
      _conv=$(cat "$_CG_CONVD/conv")
      [ "$_conv" = "$DIFF" ] || DIFF="$DIFF"$'\n'"$_conv"
    fi
    ADDED=$(printf '%s\n' "$DIFF" | _cg_added)
    [ -z "$ADDED" ] && exit 0
    _left=$((10 - SECONDS))
    [ "$_left" -gt 0 ] || exit 47
    # The deadline is a C thread: it ends a regex that holds the GIL.
    printf '%s\n' "$ADDED" 2>/dev/null | HOOKS_DIR="$HOOKS_DIR" CV_LIMIT="$_left" python3 -c '
import faulthandler, os, sys
faulthandler.dump_traceback_later(float(os.environ["CV_LIMIT"]), exit=True, file=open(os.devnull, "w"))
sys.path.insert(0, os.environ.get("HOOKS_DIR", ""))
import lib_code_patterns
hits = lib_code_patterns.scan_content(sys.stdin.buffer.read().decode("utf-8", "replace"))
if hits:
    sys.stdout.buffer.write((" | ".join(hits[:3]) + "\n").encode("utf-8"))
' > "$_CV_TMP" 2>/dev/null
    # 126, 127 and 49 (the Windows Store stub, 9009): no python here to run it. Asking
    # would ask on every commit.
    case "${PIPESTATUS[1]}" in 0|49|126|127) exit 0 ;; *) exit 47 ;; esac ) >/dev/null 2>&1 </dev/null &
  _cv_pid=$!
  while kill -0 "$_cv_pid" 2>/dev/null; do
    # An ignored TERM is inherited from the caller; KILL follows so the wait ends.
    [ "$SECONDS" -lt 11 ] || { kill "$_cv_pid" 2>/dev/null; sleep 0.2; kill -9 "$_cv_pid" 2>/dev/null; break; }
    sleep 0.1
  done
  wait "$_cv_pid" 2>/dev/null \
    || _CG_LATE="insecure code not checked: the code scan crashed or ran out of time."
  _CV=$(cat "$_CV_TMP" 2>/dev/null); rm -f "$_CV_TMP" 2>/dev/null
  # Reached only with Check 3 off: it asks about a failed or slow textconv itself.
  _rc=""; [ -z "$_CG_CONVD" ] || _rc=$(cat "$_CG_CONVD/rc" 2>/dev/null)
  if [ -n "$_rc" ] && [ "$_rc" != 0 ]; then
    _CG_LATE="the staged changes could not be converted (textconv failed or took too long), so they have NOT been fully checked for insecure code."
  fi
fi

# ─── One ask: the most severe finding leads, every other one is appended ──────
_CG_ASK=""; _CG_WAY=""
_cg_note() {  # REASON REMEDY ; an empty reason is no finding
  [ -n "$1" ] || return 0
  if [ -z "$_CG_ASK" ]; then _CG_ASK="$1"; _CG_WAY="$2"; else _CG_ASK="$_CG_ASK Also: $1"; fi
}
if [ -n "$_CV" ]; then
  SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true); [ -z "$SID" ] && SID="default"
  mkdir -p "$SUPERCHARGER_STATE/scope" 2>/dev/null || true
  echo "code" > "$SUPERCHARGER_STATE/scope/.scan-alert-${SID}" 2>/dev/null || true
  echo "[Supercharger] commit-guard: code-vuln pattern in staged diff — ask" >&2
  _cg_note "The staged changes introduce potentially insecure code pattern(s): ${_CV}. These may be intentional (test fixtures, a security tool) — if so, confirm and commit. Otherwise review before it lands in git history. (Disable: SUPERCHARGER_COMMIT_CODE_SCAN=0)" ""
fi
_cg_note "$_CG_FOCUSED" "remove the .only (or the f prefix) before committing, or confirm if it is deliberate."
_cg_note "${_CG_BLIND:+grep could not run, so this command, which may be a commit, has NOT been fully checked (secrets, amend, commit trailers).}" "check that grep works in this shell, or confirm if you know the commit is safe."
_cg_note "$_CG_AMEND" "make a new commit instead, or confirm the amend if that remote branch is yours alone"
_cg_note "$_CG_BRANCH" 'if deliberate (trunk-based repo, release commit) go ahead; otherwise branch first with `git switch -c <name>`. Silence per project: "allowDefaultBranchCommits": true in .supercharger.json, or SUPERCHARGER_DEFAULT_BRANCH_GUARD=0 everywhere'
_cg_note "$_CG_LATE" "confirm if you know the content is safe."
if [ -n "$_CG_ASK" ]; then
  [ -z "$_CG_BRANCH" ] || mkdir -p "$SUPERCHARGER_STATE/scope" 2>/dev/null || true
  # Recorded as asked only once the ask is out: a hook killed before that asks again.
  if _cg_ask "$_CG_ASK" "$_CG_WAY" && [ -n "$_CG_BRANCH" ]; then
    : > "$_DB_ACK" 2>/dev/null || true
  fi
fi

exit 0
