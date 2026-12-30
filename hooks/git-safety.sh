#!/usr/bin/env bash
# Claude Supercharger — Git Safety Hook
# Event: PreToolUse, PreSkillShellCommand | Matcher: Bash (git *)
set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh"
# 2026-11-23: under `set -e` any failing step exited 1 with no output, and onFailure:block
# showed "failed ... No stderr output" on `git commit` (noorjar session, load ~300). Still
# fail closed, but say why. Replaces lib-suppress's timing trap, so call it here.
_gs_fail_exit() {
  local _rc=$?
  # The verdict stands. Only now are segments judged that this reading missed, in a pass of their own.
  if [ "$_rc" = 0 ] && [ -n "$_GS_READY" ]; then _GS_READY=""; sc_extra_pass _gs_extra_judge "$_GS_T0" || _rc=2; fi
  if [ -n "${HOOK_START_MS:-}" ] && declare -F _emit_hook_timing >/dev/null; then _emit_hook_timing || true; fi
  case "$_rc" in 0) return 0 ;; 2) trap - EXIT; exit 2 ;; esac
  trap - EXIT
  printf '%s\n' "Supercharger: git-safety.sh exited $_rc (line ${_GS_LINE:-?}) before reaching a verdict; blocking (fail closed). Retry the command." >&2
  exit 2
}
# _ALLOW_HIT is read by sc_extra_pass: never from the environment.
_GS_READY="" _GS_T0=$SECONDS _ALLOW_HIT=""
trap '_GS_LINE=$LINENO' ERR
trap _gs_fail_exit EXIT

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
. "${BASH_SOURCE[0]%/*}/lib-deny.sh"; sc_read_input _INPUT

# v2.6.16: bash fast-path before jq + sourcing cmd-normalize. Only the
# destructive git verbs (push/reset/checkout/restore/clean/branch -D/
# stash drop|clear) and `git commit` (for the checkpoint message at the
# bottom) can trigger any output. If none of those tokens appears in the
# raw stdin, exit immediately — no jq, no python, no source.
# v2.26.30: the work-destroying family below adds verbs. A rule the gate does not
# admit never runs — the gate is the first thing to extend, not the last.
case "$_INPUT" in
  *push*|*reset*|*checkout*|*restore*|*clean*|*"branch -"*|*"branch --delete"*|\
  *"stash drop"*|*"stash clear"*|*switch*|*reflog*|*prune*|*filter-branch*|\
  *filter-repo*|*worktree*|*rebase*|*"git replace"*|*update-ref*|*commit*|\
  *"branch -f"*|*"branch --force"*|*read-tree*|*alias.*|*send-pack*|*" -B "*|*"pr merge"*|*/merge*|*[hH]ooks[pP]ath*|\
  *branch[\ \\]*-*|*stash[\ \\]*|*git[\ \\]*replace*|*pr[\ \\]*merge*|*[\ t]-B[\ \\]*|*$'\t'*|\
  *[iI][nN][cC][lL][uU][dD][eE][.iI]*|*GIT_CONFIG*) ;;  # include.path / includeIf, not grep --include=
  # A spliced or continued word (`com''mit`, `g\<newline>it`) hides every verb
  # above from this raw-text gate; normalize_cmd joins it, so let those through.
  # Word characters on both sides, so `sed -i ''` keeps the fast path.
  *[[:alnum:]]"''"[[:alnum:]]*|*[[:alnum:]]'\"\"'[[:alnum:]]*|*'\\\n'*) ;;
  *) exit 0 ;;
esac

PROJECT_DIR=$(printf '%s\n' "$_INPUT" | jq -r '.cwd // .workspace.current_dir // empty' 2>/dev/null || true); [ -z "$PROJECT_DIR" ] && PROJECT_DIR="$PWD"
init_hook_suppress "$PROJECT_DIR"
COMMAND=$(printf '%s\n' "$_INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
if [ -z "$COMMAND" ]; then
  COMMAND=$(printf '%s\n' "$_INPUT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('tool_input',{}).get('command',''))" 2>/dev/null || echo "")
fi

if [ -z "$COMMAND" ]; then
  exit 0
fi

# A non-numeric cap makes every `[ n -gt cap ]` below error to false, so each segment takes the
# superlinear pure-bash squeeze. >18 digits overflows `-gt` on bash 3.2 too. Both fall back to 1024.
case ${SUPERCHARGER_COLLAPSE_FORK_BYTES:-} in ''|*[!0-9]*) SUPERCHARGER_COLLAPSE_FORK_BYTES=1024 ;; esac
[ "${#SUPERCHARGER_COLLAPSE_FORK_BYTES}" -gt 18 ] && SUPERCHARGER_COLLAPSE_FORK_BYTES=1024
source "${BASH_SOURCE[0]%/*}/cmd-normalize.sh"
CMD=$(normalize_cmd "$COMMAND")

# Per-segment view for ^-anchored git checks — protects against compound bypass
# like `safe && git push --force origin main`. Falls back to CMD if split fails.
SEGMENTS=$(split_segments "$CMD")
[ -z "$SEGMENTS" ] && SEGMENTS="$CMD"
# From here on an ask waits for the exit trap (sc_extra_pass). Both functions are tested: an update replaces
# the hook files one by one.
if declare -F sc_extra_pass >/dev/null && declare -F sc_flush_held >/dev/null; then _GS_READY=1; _SC_HOLD=1; fi

block() {
  echo "" >&2
  echo "Supercharger blocked this git operation." >&2
  echo "  Reason : $1" >&2
  echo "  Command: $COMMAND" >&2
  echo "  Override: if this is intentional, run it in your terminal directly. Git-safety" >&2
  echo "            blocks are absolute by design — destructive git ops have no per-project" >&2
  echo "            opt-out (the whole point is they should never run from an agent)." >&2
  echo "" >&2
  local blocks_log="$SUPERCHARGER_STATE/scope/.blocked-commands"
  mkdir -p "$(dirname "$blocks_log")" 2>/dev/null || true
  # v2.26.17: collapse newlines/tabs BEFORE shortening. The ledger is line-based —
  # /sc-why reads the last N lines and learn-from-blocks parses it into the [BLOCKS]
  # summary injected into every session. A multi-line command wrote a multi-line
  # entry, so a fragment like `rm -rf .` appeared as its own row and read as a real
  # destructive block. Shortening alone would still leave an embedded newline.
  # v4.0.9: slice FIRST — see the note in safety.sh. The substitutions rebuild the
  # whole string, so capping afterwards rewrote every byte past 400 for nothing
  # (5256.2ms vs 22.5ms on a real 17.5KB command). Output is byte-identical: the
  # replacements are 1:1 in length and per-character. No redaction step here, so
  # nothing has to run on the full text first.
  local safe_cmd="${COMMAND:0:1000}"
  # Mask secrets before the ledger sees them (e.g. a token inside a push URL).
  # shellcheck source=hooks/lib-secret-patterns.sh
  . "${BASH_SOURCE[0]%/*}/lib-secret-patterns.sh" 2>/dev/null && ledger_redact "$safe_cmd" && safe_cmd="$LEDGER_SAFE"
  safe_cmd="${safe_cmd:0:400}"   # v2.26.67: 120 starved /sc-why, not context
  safe_cmd="${safe_cmd//$'\n'/ }"; safe_cmd="${safe_cmd//$'\r'/ }"; safe_cmd="${safe_cmd//$'\t'/ }"
  printf '[%s] %s — %s\n' "$(date '+%Y-%m-%d %H:%M')" "$1" "$safe_cmd" >> "$blocks_log" 2>/dev/null || true
  # v2.7.23: cap the log (was unbounded append — grew to 3.4MB). Keep last 500.
  if [ "$(wc -l < "$blocks_log" 2>/dev/null || echo 0)" -gt 600 ]; then
    tail -n 500 "$blocks_log" > "$blocks_log.tmp" 2>/dev/null && mv "$blocks_log.tmp" "$blocks_log" 2>/dev/null || true
  fi
  sc_decision deny "$1" "${2:-}"
  exit 2
}

# v2.26.30: ASK, not deny, for operations that destroy work but have a real
# legitimate use (deleting a merged branch, rewriting history to strip a secret).
# Denying those trades one class of lost work for daily friction, and friction is
# what makes people uninstall a guard layer.
#
# The reason is RECORDED, not emitted, and the decision is issued after every
# segment has been examined. Emitting on the spot would exit the loop early, so
# `git gc --prune=now && git reflog expire --expire=now` would ask (soft) instead
# of blocking (hard) on the second half. block() still exits immediately, so a
# hard rule found in any later segment always wins over a recorded ask.
ASK_REASON=""
ask() {
  if [ -z "$ASK_REASON" ]; then ASK_REASON="$1"; fi
  return 0
}

# 2026-09-13 (from AhmadShayan/claude-code-guardrails): protect force-push and
# remote-deletion of the repo's ACTUAL default branch, not only the hardcoded
# names — a repo that deploys from `develop`/`trunk`/`staging` was unprotected.
# ADDITIVE and never fail-closed: the recorded default of `origin` is read at
# most once (only for a push command), and on ANY failure — no origin/HEAD, a
# fresh repo, git absent — the alternation stays the unchanged hardcoded list.
# `origin` only (the common remote); a push to another remote with a different
# default is a documented residual, not silently claimed as covered.
_PROT_ALT="main|master|production|prod|release"
case "$CMD" in
  *push*)
    _def=$(cd "$PROJECT_DIR" 2>/dev/null && git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) || _def=""
    _def="${_def#origin/}"
    case "$_def" in
      ""|main|master|production|prod|release) ;;
      *)
        _def_esc=$(printf '%s' "$_def" | sed 's/[^A-Za-z0-9_/-]/\\&/g')
        _PROT_ALT="${_PROT_ALT}|${_def_esc}" ;;
    esac
    ;;
esac

# COMMAND does not change between segments: collapse it once for the alias regex (see _gs_lc_rx below).
_gs_cmd_rx=$COMMAND
if [ "${#COMMAND}" -gt "${SUPERCHARGER_COLLAPSE_FORK_BYTES:-1024}" ]; then
  case "$COMMAND" in *alias.*) _gs_cmd_rx=$(printf '%s' "$COMMAND" | tr -s ' \t\n\r\v\f' ' ') ;; esac
fi

# Also depends on COMMAND only: built at the first git segment, reused after. Reset here so an inherited value cannot skip it.
_gs_lc_done=""
# A function: the exit trap runs it again for the segments of the second reading.
_gs_judge() {
while IFS= read -r seg; do
  [ -z "$seg" ] && continue
  # normalize_cmd squeezes runs of SPACES only, so tabs/CR/VT/FF and the space runs seg_flags builds
  # from stripped quotes reach the ~50 regexes below as one huge run (AWS padded-literal slowdown).
  # Squeeze once here; every pattern spells whitespace as [[:space:]], so no verdict can shrink.
  # Short segs stay pure bash (no fork); long ones use one LC_ALL=C tr.
  case "$seg" in
    *[$'\t\r\v\f']*|*"  "*)
      if [ "${#seg}" -gt "${SUPERCHARGER_COLLAPSE_FORK_BYTES:-1024}" ]; then
        seg=$(printf '%s' "$seg" | LC_ALL=C tr -s ' \t\n\r\v\f' ' ')
      else
        seg=${seg//[$'\t\r\v\f']/ }
        while [[ "$seg" == *"  "* ]]; do seg=${seg//  / }; done
      fi ;;
  esac
  # 2026-10-28: send-pack is push's plumbing, with the same --force and +refspec;
  # judge it as push (randommonicle/claude-skills push-gate).
  case "$seg" in "git send-pack "*) seg="git push ${seg#git send-pack }" ;; esac

  # v2.9.6: block git hook-bypass — an agent must not skip the repo's
  # pre-commit/pre-push verification (lint/test/format). Two vectors:
  #   (a) --no-verify / -n (commit) and --no-verify (push)
  #   (b) `-c core.hooksPath=<x>` inline-config override that disables ALL git hooks
  # Test flags on a quote-stripped copy so a commit MESSAGE mentioning "-n" or
  # "--no-verify" (e.g. -m "document --no-verify") is not falsely blocked. NOTE:
  # `git push -n` is --dry-run (harmless), so -n is blocked for commit only.
  # A flag in quotes is still a flag to git (`git push '--no-verify'`), so a
  # quoted word that is only a flag is unquoted first; a message argument is
  # emptied before that so `-m '-n'` stays prose.
  # Only the commit and push flag checks below read seg_flags, both anchored on these prefixes; a sed per segment timed out.
  case "$seg" in
    "git commit"*|"git push"*)
      seg_flags=$(printf '%s' "$seg" | sed -E \
        -e 's/((^|[[:space:]])(-[a-zA-Z]*m|--message|-F|--file)([[:space:]]+|=))("[^"]*"|'\''[^'\'']*'\'')/\1/g' \
        -e 's/(^|[[:space:]])["'\''](-[-a-zA-Z]+)["'\'']([[:space:]]|$)/\1\2\3/g' \
        -e 's/"[^"]*"//g; s/'\''[^'\'']*'\''//g') ;;
    *) seg_flags="" ;;
  esac
  if [[ "$seg" =~ ^git[[:space:]] ]]; then
    # v4.2.0: normalize_cmd now drops git's global options (so `git -C x reset --hard`
    # reaches the reset rule), which removes `-c` from the segment: read the RAW
    # command for the inline-config checks instead.
    # Quoted text is prose, except a $(...) or backtick inside double quotes, which
    # the shell runs (`git commit -m "$(git -c core.hooksPath=/dev/null push)"`).
    # Append just those bodies, so a message that merely MENTIONS the flag passes.
    if [ -z "$_gs_lc_done" ]; then
      seg_lc=$(printf '%s' "$COMMAND" | sed -E 's/"[^"]*"//g; s/'\''[^'\'']*'\''//g' | tr '[:upper:]' '[:lower:]')
      case "$COMMAND" in
        *'$('*|*'`'*)
          # `|| true`: no match (an arithmetic $((n+1)) has no $(...) body) exits grep 1,
          # which pipefail + set -e turned into a crash, and onFailure:block into a
          # silent deny of any push command holding a counter loop.
          seg_lc="$seg_lc ; $(printf '%s' "$COMMAND" | { grep -oE '\$\([^()]*\)|`[^`]*`' || true; } | tr '\n' ' ' | tr '[:upper:]' '[:lower:]')" ;;
      esac
      # A padded literal still re-arms the regexes below (they run once the glob matches), so a large operand is collapsed first:
      # the patterns use whitespace only as [[:space:]], so one space per ASCII run (tr, never ${v//}: quadratic) judges the same.
      _gs_lc_rx=$seg_lc
      # Only when a literal the regexes need is present (a long commit message with none of them skips the fork).
      if [ "${#seg_lc}" -gt "${SUPERCHARGER_COLLAPSE_FORK_BYTES:-1024}" ] && [[ "$seg_lc" == *hookspath* || "$seg_lc" == *.path=* ]]; then
        _gs_lc_rx=$(printf '%s' "$seg_lc" | tr -s ' \t\n\r\v\f' ' ')
      fi
      _gs_lc_done=1
    fi
    # glob prefilter: glibc UTF-8 regex on a 128k space run took ~9 s per match on AWS runners (27 s total); the literal must be present first.
    if [[ "$seg_lc" == *hookspath* ]] && [[ "$_gs_lc_rx" =~ (^|[[:space:]])-c[[:space:]]+[\"\']?core\.hookspath[=[:space:]] ]]; then
      block "git -c core.hooksPath= disables git hooks — verification bypass"
    fi
    # An included config file can set core.hooksPath where no rule reads it.
    # glob prefilter: glibc UTF-8 regex on a 128k space run took ~9 s per match on AWS runners (27 s total); the literal must be present first.
    if [[ "$seg_lc" == *.path=* ]] && [[ "$_gs_lc_rx" =~ (^|[[:space:]])-c[[:space:]]+[\"\']?include(if\.[^=[:space:]]*)?\.path= ]]; then
      ask "git -c include.path / includeIf.*.path loads a config file inline, which can turn off git hooks. Confirm what that file sets."
    fi
    # `git config core.hooksPath <dir>` re-points hooks for every later command;
    # reading it (--get, get) or unsetting it stays allowed.
    if [[ "$seg" =~ ^git[[:space:]]+config[[:space:]] ]] && [[ "$seg_lc" == *hookspath* ]] && [[ "$_gs_lc_rx" =~ (^|[[:space:]])core\.hookspath[[:space:]]+[^[:space:]] ]] && \
       ! [[ "$_gs_lc_rx" =~ (^|[[:space:]])(--get|--get-all|--get-regexp|get|--unset|--unset-all|unset|-l|--list|list)([[:space:]]|$) ]]; then
      block "git config core.hooksPath <dir> re-points git hooks away from the repo's own — verification bypass"
    fi
  fi
  # The same override through the environment: GIT_CONFIG_COUNT/KEY_n/VALUE_n or
  # GIT_CONFIG_PARAMETERS, which git reads exactly like -c.
  if [[ "$seg" =~ ^git[[:space:]] ]] && [[ "$COMMAND" == *GIT_CONFIG_* ]]; then
    case "$(printf '%s' "$COMMAND" | tr '[:upper:]' '[:lower:]')" in
      *git_config_key_*core.hookspath*|*git_config_parameters*core.hookspath*)
        block "GIT_CONFIG_KEY_n / GIT_CONFIG_PARAMETERS set core.hooksPath — verification bypass" ;;
      *git_config_key_*include*|*git_config_parameters*include*)
        ask "GIT_CONFIG_KEY_n / GIT_CONFIG_PARAMETERS load a config file inline, which can turn off git hooks. Confirm what it sets." ;;
      # 2026-11-15: the -c alias.<name> ask below, reached through the environment.
      *git_config_key_*alias.*|*git_config_parameters*alias.*)
        ask "GIT_CONFIG_KEY_n / GIT_CONFIG_PARAMETERS define a git alias inline; its body is not checked by the git rules. Confirm what it runs." ;;
    esac
  fi
  if [[ "$seg" =~ ^git[[:space:]] ]]; then
    # An inline alias runs whatever its value says, under a name no rule knows.
    # 2026-10-27: `-calias.x=...` glued is the same option (cc-safety-net corpus).
    # 2026-11-15: `--config-env alias.<name>=VAR` takes the body from $VAR, same ask.
    # glob prefilter: glibc UTF-8 regex on a 128k space run took ~9 s per match on AWS runners (27 s total); the literal must be present first.
    if [[ "$COMMAND" == *alias.* ]] && [[ "$_gs_cmd_rx" =~ (^|[[:space:]])(-c[[:space:]]*|--config-env[[:space:]=]+)[\"\']?alias\. ]]; then
      ask "git -c alias.<name>=... defines a command inline; its body is not checked by the git rules. Confirm what it runs."
    fi
    # 2026-10-28: a SAVED alias whose body pushes, resets, cleans, checks out or runs
    # a shell is checked by no rule when it is later run by its new name (claude-skills
    # push-gate). Read-only aliases (`alias.lg log`) stay allowed.
    if [[ "$seg" =~ ^git\ config[[:space:]] ]] && [[ "$seg" == *alias.* ]] && [[ "$seg" =~ (^|[[:space:]])alias\.[^[:space:]]+[[:space:]]+[\"\']?(!|[^\"\']*(push|reset|clean|checkout|restore|branch[[:space:]]+-[dDf]|update-ref|filter-)) ]]; then
      ask "git config alias.<name> saves a command that later runs under a name no git rule recognises. Confirm what it does."
    fi
  fi
  # seg_flags can hold a long space run (stripped quotes): collapse it only when a flag regex
  # could match (-*n* covers -[a-zA-Z]*n and --no-verify), fork-free otherwise.
  _gs_fl_rx=$seg_flags
  if [ "${#seg_flags}" -gt "${SUPERCHARGER_COLLAPSE_FORK_BYTES:-1024}" ] && [[ "$seg_flags" == *-*n* ]] && [[ "$seg_flags" == *"  "* ]] && [[ "$seg" =~ ^git\ (commit|push)([[:space:]]|$) ]]; then
    _gs_fl_rx=$(printf '%s' "$seg_flags" | LC_ALL=C tr -s ' \t\n\r\v\f' ' ')
  fi
  if [[ "$seg" =~ ^git\ commit([[:space:]]|$) ]] && [[ "$seg_flags" == *-*n* ]] && \
     { { [[ "$seg_flags" == *--no-verify* ]] && [[ "$_gs_fl_rx" =~ (^|[[:space:]])--no-verify([[:space:]]|$) ]]; } || \
       [[ "$_gs_fl_rx" =~ (^|[[:space:]])-[a-zA-Z]*n[a-zA-Z]*([[:space:]]|$) ]]; }; then
    block "git commit --no-verify/-n skips pre-commit hooks — verification bypass"
  fi
  if [[ "$seg" =~ ^git\ push([[:space:]]|$) ]] && [[ "$seg_flags" == *--no-verify* ]] && \
     [[ "$_gs_fl_rx" =~ (^|[[:space:]])--no-verify([[:space:]]|$) ]]; then
    block "git push --no-verify skips pre-push hooks — verification bypass"
  fi

  if [[ "$seg" =~ ^git\ push[[:space:]] ]]; then
    has_force=false
    has_protected=false

    # v2.6.77: also match --force-with-lease=<ref> form. Previously the
    # trailing `([[:space:]]|$)` required a space/EOL after the flag, so
    # `git push --force-with-lease=origin/main main` was not detected and
    # force-push to protected branches bypassed the gate.
    # 2026-09-13: +--force-if-includes (from AhmadShayan/claude-code-guardrails).
    # It is a real force flag — --force-with-lease plus a reflog-include check —
    # and still REPLACES remote history. It was unrecognised, so
    # `git push --force-if-includes origin main` force-overwrote main unguarded.
    # v4.2.0: combined short flags (`-uf`, `-fu`) force-pushed past the bare `-f` arm
    # (self-audit: 1 of 46 spellings). Same shape the rm/clean rules already use.
    if [[ "$seg" =~ (^|[[:space:]])(--force-with-lease(=[^[:space:]]*)?|--force-if-includes|--force|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]]|$) ]]; then
      has_force=true
    fi
    # v2.7.41: `git push origin +main` / `+HEAD:master` — the leading-`+` refspec
    # is git's native force-push and needs no --force flag, so it slipped past the
    # flag check above and force-pushed to protected branches.
    if [[ "$seg" =~ push ]] && [[ "$seg" =~ (^|[[:space:]])[+][A-Za-z0-9_/.:-]+([[:space:]]|$) ]]; then
      has_force=true
      # v2.8.8: parity with mcp-github-write-gate's protected set — the leading-`+`
      # refspec is a native force-push the de-force rewrite CAN'T neutralize (it
      # strips flags, not the `+`), so `git push origin +production` slipped through
      # while `+main`/`+master` were caught. Match production/prod/release too.
      if [[ "$seg" =~ [+]([^[:space:]]*:)?(refs/heads/)?(${_PROT_ALT})(/[A-Za-z0-9._-]+)?([[:space:]]|$) ]]; then
        has_protected=true
      fi
    fi

    # 2.21.10: match the SAME protected set as the leading-`+` refspec path above,
    # so `git push --force origin production` is blocked, not just `+production`.
    # Previously this bare-name check was main|master only, so a `--force`/`-f`
    # push to production/prod/release slipped through (de-forced, but the parity
    # gap meant the deliberate-block intent didn't fire).
    # 2.22.3: also treat a `:`-prefixed target as protected — `git push --force
    # origin HEAD:main` put `main` after a colon, so the space-anchored check
    # missed it and the (single-command-only) de-force rewrite let the compound
    # `git fetch && git push --force origin HEAD:main` through unmodified.
    # 2026-10-28: also the full ref spelling, `HEAD:refs/heads/main`.
    if [[ "$seg" =~ (^|[[:space:]]|:)(refs/heads/)?(${_PROT_ALT})([[:space:]]|$) ]]; then
      has_protected=true
    fi

    if $has_force && $has_protected; then
      block "force push to protected branch"
    elif $has_force; then
      # Non-protected branch: ASK. This used to rewrite the command without the
      # force flag (updatedInput), but updatedInput is last-write-wins across hooks
      # and Caveman's shrink-hook also rewrites every Bash command (verified
      # 2026-10-26), so the de-forced version could silently lose. An ask cannot be
      # overridden that way, and a de-forced push usually failed non-fast-forward.
      # --force-with-lease alone is the safe spelling the reason recommends: allowed.
      if [[ "$seg" =~ (^|[[:space:]])(--force|--force-if-includes|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]]|$) ]]; then
        ask "force push to non-protected branch: it replaces the remote branch's history. Confirm the branch is yours alone, or use --force-with-lease."
      fi
    fi
  fi

  if [[ "$seg" =~ ^git\ reset[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])--hard([[:space:]]|$) ]]; then
    block "git reset --hard can destroy uncommitted work" "to undo your own edits recoverably, use git stash push -- <paths> (the stash keeps them); to discard them for good, ask the user to run the command in their terminal"
  fi

  if [[ "$seg" =~ ^git\ (checkout|restore)[[:space:]]+(--[[:space:]]+)?\.([[:space:]]|$) ]]; then
    block "discards all unstaged changes"
  fi

  # git checkout <ref> -- .   /   git checkout <ref> .  → overwrites working tree from <ref>,
  # silently destroying unstaged work. Real-world loss reported in claude-code#55024.
  if [[ "$seg" =~ ^git\ checkout[[:space:]]+[^[:space:]-][^[:space:]]*[[:space:]]+(--[[:space:]]+)?\.([[:space:]]|$) ]]; then
    block "git checkout <ref> -- . overwrites all working-tree files from <ref>, destroying unstaged work" "to undo your own edits recoverably, use git stash push -- <paths> (the stash keeps them); to discard them for good, ask the user to run the command in their terminal"
  fi

  # v2.10.8: git checkout -- <path>  (NO ref before `--`) → discards uncommitted
  # changes to a specific file. This is pure local-work destruction with no
  # constructive intent, unlike `git checkout <ref> -- <path>` (grab a file from
  # another ref), which is deliberately left allowed above. The `--[[:space:]]`
  # requirement stays clear of `--patch`/`--theirs` (no space after `--`) and of
  # branch ops (`checkout -b`, `checkout <branch>`). From kenryu42/cc-safety-net.
  if [[ "$seg" =~ ^git\ checkout[[:space:]]+--[[:space:]]+[^[:space:]] ]]; then
    block "git checkout -- <path> discards uncommitted changes to those files" "to undo your own edits recoverably, use git stash push -- <paths> (the stash keeps them); to discard them for good, ask the user to run the command in their terminal"
  fi

  # 2026-10-28: when the ref IS the current commit (HEAD, @), "grab a file from a
  # ref" is just a discard of local edits, same as `checkout -- <path>` (claude-skills
  # lesson 10). Other refs stay allowed.
  # 2026-11-15: `--` is optional — with HEAD/@ as the ref, a following word that is
  # not an option can only be a pathspec (`git checkout HEAD file.txt`). A redirect
  # (`HEAD 2>/dev/null`, `HEAD >log`) is not a path.
  if [[ "$seg" =~ ^git\ checkout[[:space:]]+(HEAD|@)[[:space:]]+(--[[:space:]]+)?([^-<>[:space:]0-9]|[0-9]+[^<>0-9[:space:]]) ]] \
     || { [[ "$seg" =~ ^git\ restore[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])(--source[=[:space:]]|-s[[:space:]]*)(HEAD|@)([[:space:]]|$) ]] \
          && ! [[ "$seg" =~ (^|[[:space:]])--staged([[:space:]]|$) ]]; }; then
    block "restoring a file from HEAD discards its uncommitted changes" "to undo your own edits recoverably, use git stash push -- <paths> (the stash keeps them); to discard them for good, ask the user to run the command in their terminal"
  fi

  # git restore --source=<ref> .   → overwrites the WHOLE working tree from <ref>
  # (whole-tree form stays blocked; `--source=<ref> <file>` grab is allowed below).
  if [[ "$seg" =~ ^git\ restore[[:space:]] ]] && [[ "$seg" =~ --source[=[:space:]] ]] && [[ "$seg" =~ [[:space:]]\.([[:space:]]|$) ]]; then
    block "git restore --source=<ref> . overwrites working tree from <ref>, destroying unstaged work"
  fi

  # v2.10.8: git restore <path>  (no --source, no --staged) → the modern form of
  # `checkout -- <path>`: discards working-tree changes. `--source=<ref>` (grab from
  # a ref, mirrors the allowed checkout <ref> -- <path>) and `--staged` (unstage,
  # worktree untouched) are both left allowed; whole-tree `.` forms are caught above.
  if [[ "$seg" =~ ^git\ restore[[:space:]] ]] \
     && ! [[ "$seg" =~ (^|[[:space:]])--staged([[:space:]]|$) ]] \
     && ! [[ "$seg" =~ (^|[[:space:]])--source[=[:space:]] ]]; then
    block "git restore <path> discards uncommitted working-tree changes" "to undo your own edits recoverably, use git stash push -- <paths> (the stash keeps them); to discard them for good, ask the user to run the command in their terminal"
  fi

  # v4.2.0: -n / --dry-run only lists what would go.
  # 2026-11-17 (memokit review): `-e`/`--exclude` takes the next word as a pattern, so
  # `git clean -fdx -e -nx` really cleans; its `-nx` read as a dry run. Drop each
  # exclude and its pattern before looking for -n. git parses `-e` like any short
  # option: the FIRST e in a group ends it, the rest of the group is the pattern
  # (`-enx`), and an e last in the group takes the next word (`-nde tmp`). Letters
  # before that e stay flags, so `-nde tmp -f` is still a dry run.
  if [[ "$seg" =~ ^git\ clean[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])(--force|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]]|$) ]]; then
    _gc_seg="$seg"
    while [[ "$_gc_seg" =~ (^|[[:space:]])(-[a-df-zA-Z]*)e[^[:space:]]+ ]] \
       || [[ "$_gc_seg" =~ (^|[[:space:]])(-[a-df-zA-Z]*e|--exclude)[[:space:]]+[^[:space:]]+ ]]; do
      _gc_keep="${BASH_REMATCH[2]}"
      case "$_gc_keep" in --*) _gc_keep="" ;; *e) _gc_keep="${_gc_keep%e}" ;; esac
      _gc_seg="${_gc_seg%%"${BASH_REMATCH[0]}"*}${BASH_REMATCH[1]}${_gc_keep} ${_gc_seg#*"${BASH_REMATCH[0]}"}"
    done
    [[ "$_gc_seg" =~ (^|[[:space:]])(--dry-run|-[a-zA-Z]*n[a-zA-Z]*)([[:space:]]|$) ]] \
      || block "git clean with force permanently removes untracked files"
  fi

  # 2026-11-17 (memokit review): -d with -f is -D, in any spelling: `-df`, `-fd`,
  # `-d -f`, `--delete -f`. Only the fused `-D` and the two long forms were seen.
  if [[ "$seg" =~ ^git\ branch[[:space:]] ]] \
     && { [[ "$seg" =~ (^|[[:space:]])(-[a-zA-Z]*D[a-zA-Z]*|--delete[[:space:]]+--force|--force[[:space:]]+--delete)([[:space:]]|$) ]] \
          || { [[ "$seg" =~ (^|[[:space:]])(-[a-zA-Z]*d[a-zA-Z]*|--delete)([[:space:]]|$) ]] \
               && [[ "$seg" =~ (^|[[:space:]])(-[a-zA-Z]*f[a-zA-Z]*|--force)([[:space:]]|$) ]]; }; }; then
    if [[ "$seg" =~ (^|[[:space:]])(main|master)([[:space:]]|$) ]]; then
      block "force-deleting a protected branch (main/master)"
    fi
    # v2.26.30: -D was only guarded for main/master. On any other branch it still
    # deletes unmerged commits — which is the entire difference from -d, since -d
    # refuses exactly that case.
    ask "git branch -D deletes the branch even if it holds unmerged commits (-d refuses in that case). Use -d unless you mean to discard them."
  fi

  if [[ "$seg" =~ ^git\ stash\ (drop|clear)([[:space:]]|$) ]]; then
    block "git stash drop/clear permanently removes stashed changes"
  fi

  # v4.2.0 (sweep 5): more spellings of the same outcomes.
  # restore --staged --worktree discards the working tree too (--staged alone does not).
  if [[ "$seg" =~ ^git\ restore[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])(--worktree|-W)([[:space:]]|$) ]] \
     && ! [[ "$seg" =~ (^|[[:space:]])--source[=[:space:]] ]]; then
    block "git restore --worktree discards uncommitted working-tree changes" "to undo your own edits recoverably, use git stash push -- <paths> (the stash keeps them); to discard them for good, ask the user to run the command in their terminal"
  fi
  # Moving main/master to another commit rewrites the branch without a push.
  if [[ "$seg" =~ ^git\ branch[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])(-f|--force)([[:space:]]|$) ]] \
     && [[ "$seg" =~ (^|[[:space:]])(main|master)([[:space:]]|$) ]]; then
    block "git branch -f moves a protected branch (main/master) to another commit"
  fi
  # 2026-10-28: `checkout -B main <start>` / `switch -C main <start>` reset main the
  # same way, and so does `update-ref refs/heads/main <commit>`.
  if [[ "$seg" =~ ^git\ (checkout|switch)[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])(-B|-C|--force-create)[[:space:]]+(refs/heads/)?(main|master)([[:space:]]|$) ]]; then
    block "git checkout -B / switch -C moves a protected branch (main/master) to another commit"
  fi
  if [[ "$seg" =~ ^git\ update-ref[[:space:]]+(-m[[:space:]]+[^[:space:]]+[[:space:]]+)?refs/heads/(main|master)[[:space:]]+[^[:space:]] ]]; then
    block "git update-ref moves a protected branch (main/master) to another commit"
  fi
  if [[ "$seg" =~ ^git\ read-tree[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])--reset([[:space:]]|$) ]]; then
    block "git read-tree --reset overwrites the index (and with -u the working tree), discarding changes"
  fi
  # A computed pathspec can overwrite any number of files from <ref> at once.
  if [[ "$seg" =~ ^git\ checkout[[:space:]]+[^[:space:]-][^[:space:]]*[[:space:]]+--[[:space:]]+[^[:space:]]*(\$\(|\`) ]]; then
    ask "git checkout <ref> -- \$(...) overwrites every file the substitution lists with its <ref> version, discarding local changes to them. Confirm the list."
  fi

  # ---------------------------------------------------------------------------
  # v2.26.30: the rest of the work-destroying family. git-safety already owned
  # "do not destroy uncommitted work" (reset --hard, checkout -- ., restore,
  # stash drop, clean -f) but only some arms of it — these are the siblings that
  # reach the same outcome by another spelling.
  # ---------------------------------------------------------------------------

  # 2026-10-27: --pathspec-from-file with no ref restores the listed paths from the
  # index, the same discard as `git checkout -- <path>` (cc-safety-net corpus).
  # 2026-11-15: HEAD/@ before it restores from the current commit — the same discard.
  if [[ "$seg" =~ ^git\ checkout[[:space:]]+((-[^[:space:]]+|HEAD|@)[[:space:]]+)*--pathspec-from-f ]]; then
    block "git checkout --pathspec-from-file discards unstaged changes to every listed path" "to keep the edits, git stash push -- <paths> first"
  fi
  # Force checkout/switch — identical effect to `git checkout -- .` (blocked
  # above), reached with a flag instead of a pathspec.
  if [[ "$seg" =~ ^git\ (checkout|switch)[[:space:]] ]] \
     && [[ "$seg" =~ (^|[[:space:]])(--f(o(r(c(e)?)?)?)?|--di[a-z-]*|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]]|$) ]]; then
    block "git checkout/switch --force overwrites the working tree, discarding all uncommitted changes"
  fi

  # THE recovery net. reset --hard, branch -D and a bad rebase are all survivable
  # because the reflog still points at the old commits. This is the command that
  # takes that away — and it is why blocking reset --hard alone was never enough.
  if [[ "$seg" =~ ^git\ reflog[[:space:]]+expire ]] \
     && [[ "$seg" =~ --expire(-unreachable)?=(now|all) ]]; then
    block "git reflog expire --expire=now destroys the reflog — the safety net that makes reset --hard, branch -D and a bad rebase recoverable"
  fi

  # v2.29.31: `reflog delete` is `reflog expire`'s sibling and removes individual
  # entries -- the same recovery net, taken away one entry at a time. The rule above
  # covered only `expire`, so this was open. From kenryu42/cc-safety-net's
  # git.reflog-delete rule.
  if [[ "$seg" =~ ^git\ reflog[[:space:]]+delete ]]; then
    block "git reflog delete removes reflog entries — the safety net that makes reset --hard, branch -D and a bad rebase recoverable"
  fi

  # v2.29.31: `push --mirror` makes the remote match local EXACTLY -- every remote
  # branch and tag absent locally is DELETED, without --force appearing anywhere, so
  # the force-push rules above never saw it. One command, every colleague's branches.
  # From kenryu42/cc-safety-net's git.push-mirror rule.
  # 2026-10-27: git takes any unambiguous prefix of a long option, so `--mir` is
  # --mirror and `--de` is --delete (cc-safety-net corpus; `--fo`, `--forc` are
  # ambiguous and git refuses them).
  if [[ "$seg" =~ ^git\ push ]] && [[ "$seg" =~ (^|[[:space:]])--m(i(r(r(o(r)?)?)?)?)?([[:space:]]|$) ]]; then
    block "git push --mirror force-updates the remote to match local exactly — every remote branch and tag you do not have locally is DELETED"
  fi

  # Deleting a ref by hand bypasses every branch-deletion check above.
  if [[ "$seg" =~ ^git\ update-ref[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])-d([[:space:]]|$) ]]; then
    block "git update-ref -d deletes a ref directly, bypassing branch-deletion safety"
  fi

  # 2026-10-28, randommonicle/claude-skills push-gate and lesson 40:
  # merging a PR publishes it to the default branch for everyone;
  if [[ "$seg" =~ ^gh[[:space:]]+(pr[[:space:]]+merge([[:space:]]|$)|alias[[:space:]]+set[[:space:]][^;&|]*pr[[:space:]]+merge) ]] \
     || { [[ "$seg" =~ ^gh[[:space:]]+api[[:space:]] ]] && [[ "$seg" =~ (-X|--method)[[:space:]=]*PUT ]] && [[ "$seg" =~ /pulls/[0-9]+/merge ]]; }; then
    ask "this merges a pull request into its base branch, publishing it for everyone on the repo."
  fi
  # a worktree in a temp folder is lost when the folder is cleaned, uncommitted work with it;
  if [[ "$seg" =~ ^git\ worktree[[:space:]]+add[[:space:]]+(-[^[:space:]]+[[:space:]]+([^-/$][^[:space:]]*[[:space:]]+)?)*[\"\']?(/tmp/|/private/tmp/|/var/folders/|\$TMPDIR|\$\{TMPDIR) ]]; then
    ask "this creates a git worktree inside a temp folder, which the system or a cleanup can empty, taking uncommitted work with it. Prefer a folder inside the project (e.g. .claude/worktrees/)."
  fi
  # and, opt-in (SUPERCHARGER_ASK_EVERY_PUSH=1), any push at all.
  if [ "${SUPERCHARGER_ASK_EVERY_PUSH:-0}" = 1 ] && [[ "$seg" =~ ^git\ push([[:space:]]|$) ]] \
     && ! [[ "$seg" =~ (^|[[:space:]])(-n|--dry-run)([[:space:]]|$) ]]; then
    ask "this pushes to a remote (SUPERCHARGER_ASK_EVERY_PUSH is on)."
  fi

  # Remote branch deletion — affects everyone else on the repo, not just here.
  if [[ "$seg" =~ ^git\ push[[:space:]] ]]; then
    if [[ "$seg" =~ (^|[[:space:]])(--de(l(e(t(e)?)?)?)?|-d)([[:space:]]|$) ]]; then
      ask "git push --delete removes that branch on the remote, for everyone."
    elif [[ "$seg" =~ [[:space:]]:[^[:space:]]+ ]]; then
      # `git push origin :branch` is the older spelling of --delete. Anchored on a
      # LEADING space so `git push origin HEAD:main` (a normal push) is untouched.
      ask "git push origin :<branch> is the old spelling of --delete — it removes that branch on the remote."
    fi
  fi

  # Prunes unreachable objects immediately instead of after the grace period.
  if [[ "$seg" =~ ^git\ gc([[:space:]]|$) ]] && [[ "$seg" =~ --prune= ]]; then
    ask "git gc --prune=<now> discards unreachable objects immediately — anything not on a branch or in the reflog stops being recoverable."
  fi

  if [[ "$seg" =~ ^git\ (filter-branch|filter-repo)([[:space:]]|$) ]]; then
    ask "history rewrite: every downstream commit is replaced, and collaborators' clones diverge permanently."
  fi

  if [[ "$seg" =~ ^git\ worktree[[:space:]]+remove ]] \
     && [[ "$seg" =~ (^|[[:space:]])(--force|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]]|$) ]]; then
    ask "git worktree remove --force discards uncommitted changes in that worktree."
  fi

  if [[ "$seg" =~ ^git\ rebase[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])--skip([[:space:]]|$) ]]; then
    ask "git rebase --skip drops the current commit from the rebase entirely."
  fi

  if [[ "$seg" =~ ^git\ replace[[:space:]] ]] && [[ "$seg" =~ (^|[[:space:]])(--graft|-g)([[:space:]]|$) ]]; then
    ask "git replace --graft rewrites what history looks like without changing the objects — easy to forget it is in effect."
  fi
done <<< "$SEGMENTS"
}
# errtrace: the ERR trap above has to see a failing line inside the function too.
set -E; _gs_judge; set +E
# Judges the segments only the second reading found (sc_extra_pass), in a subshell with a time limit.
_gs_extra_judge() {
  SEGMENTS=$_SC_XS; ASK_REASON=""
  _gs_judge
  if [ -n "$ASK_REASON" ] && [ -z "$_SC_HELD_D" ]; then
    echo "[Supercharger] git-safety: $ASK_REASON" >&2
    sc_decision ask "$ASK_REASON"
  fi
  return 0
}

# A sed per segment used to fail (and so deny) on a byte it cannot decode (`$'\xff'` on macOS). Keep that deny with one
# sed over every segment; its failure exits through _gs_fail_exit. After the loop, so a rule's own deny keeps its reason,
# and before the ask and the allow.
# shellcheck disable=SC2034
_gs_bytes_ok=$(printf '%s' "$SEGMENTS" | sed -E 's/"[^"]*"//g')

# Issued only after every segment has been checked, so a hard block anywhere in a
# compound command still wins over an ask recorded earlier.
if [ -n "$ASK_REASON" ]; then
  echo "[Supercharger] git-safety: $ASK_REASON" >&2
  sc_decision ask "$ASK_REASON"
  exit 0
fi


# Checkpoint before commit — warn if unstaged/untracked work exists
if [[ "$CMD" =~ ^git\ commit([[:space:]]|$) ]]; then
  UNSTAGED=$(git diff --name-only 2>/dev/null | grep -v '^$' || true)
  UNTRACKED=$(git ls-files --others --exclude-standard 2>/dev/null | grep -v '^$' | head -10 || true)
  WARNINGS=()
  [ -n "$UNSTAGED" ] && WARNINGS+=("Unstaged changes: $(printf '%s' "$UNSTAGED" | tr '\n' ' ' | sed 's/ *$//')")
  [ -n "$UNTRACKED" ] && WARNINGS+=("Untracked files: $(printf '%s' "$UNTRACKED" | tr '\n' ' ' | sed 's/ *$//')")
  if [ ${#WARNINGS[@]} -gt 0 ]; then
    MSG="[CHECKPOINT] Committing with uncommitted work present. ${WARNINGS[*]} — confirm these are intentionally excluded."
    CONTEXT_JSON=$(printf '%s' "$MSG" | python3 -c "import sys,json; print(json.dumps(sys.stdin.read()))" 2>/dev/null \
      || printf '"%s"' "$(printf '%s' "$MSG" | tr -d '"\\' | tr '\n' ' ')")
    MSG="{\"systemMessage\":$CONTEXT_JSON,\"suppressOutput\":$HOOK_SUPPRESS}"
    if [ -n "$_GS_READY" ]; then _SC_HELD=$MSG; else printf '%s\n' "$MSG"; fi
    echo "[Supercharger] git-safety: checkpoint — unstaged/untracked work at commit time" >&2
  fi
fi

exit 0
