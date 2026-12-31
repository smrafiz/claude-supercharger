#!/usr/bin/env bash
# Claude Supercharger — Human Approval Gate
# Event: PreToolUse, PreSkillShellCommand | Matcher: Bash,PowerShell
# Soft gate: denies high-risk commands with an approval code; only the user's prompt grants.
# Also runs on UserPromptSubmit (the user's grant). Unlike safety.sh (permanent
# block), the user can allow it, but only by typing `approve <code> [30m|2h]` in a
# prompt. A retry alone is blocked again; Claude cannot grant itself.
#
# Opt-in (disabled by default). Enable via:
#   env var:            SUPERCHARGER_HUMAN_GATE=1
#   .supercharger.json: { "humanApprovalGate": true }
#
# How it works:
#   PreToolUse:       writes a pending file (category + timestamp), denies, names the code
#   UserPromptSubmit: `approve <code>` (or a bare `approve` with exactly one live
#                     code) writes a grant for pending codes younger than 1h; the
#                     next identical command runs once. `<N>m|<N>h` opens a
#                     per-category window, clamped to 4h with a visible notice.
#   The event is decided by the parsed .hook_event_name, never by text in the payload.
#
# Disable specific categories in .supercharger.json:
#   { "humanApprovalGate": true, "humanApprovalGateSkip": ["sql", "infra"] }

set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh"
# shellcheck source=hooks/lib-project-root.sh
. "$HOOKS_DIR/lib-project-root.sh"

# v2.6.77: drain stdin BEFORE check_hook_disabled. Previously an early exit
# left CC writing into a closed pipe → SIGPIPE on stricter shells (macOS).
# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
. "${BASH_SOURCE[0]%/*}/lib-deny.sh"; sc_read_input _INPUT

check_hook_disabled "human-approval-gate" && exit 0

# 2026-11-17 (from tsrmehmet/memokit): the same script runs on UserPromptSubmit,
# where the USER grants a pending code by starting a prompt with `approve <code>`
# (or a bare `approve` when exactly one code is pending). Only a prompt can write
# a grant, so Claude retrying is never mistaken for the user saying yes. A hook
# "ask" is no substitute: it does not reliably prompt in auto mode or `claude -p`.
# The substring is only a cheap pre-filter. The branch is decided by the parsed
# .hook_event_name: a PreToolUse command that merely CONTAINS the word must still be
# gated. A parse failure leaves _hev empty, so the PreToolUse path below gates.
case "$_INPUT" in
  *UserPromptSubmit*)
    _hp=$(printf '%s\n' "$_INPUT" | jq -r '(.hook_event_name // "") + "\n" + (.session_id // "nosession") + "\n" + (.prompt // "")' 2>/dev/null) || _hp=""
    # Windows jq ends lines with CRLF: a CR left on the session id names a grant file
    # the PreToolUse side never looks for (Windows CI). Drop every CR first.
    _hp=${_hp//$'\r'/}
    _hev=${_hp%%$'\n'*}
    if [ "$_hev" = UserPromptSubmit ]; then
    _hp=${_hp#*$'\n'}
    _hsid=${_hp%%$'\n'*}; _hl=${_hp#*$'\n'}; _hl=${_hl%%$'\n'*}
    _hl=$(printf '%s' "$_hl" | tr '[:upper:]' '[:lower:]')
    [[ "$_hl" =~ ^[[:space:]]*(approve|approved)([[:space:]]+([0-9a-f]{6}))?([[:space:]]+([0-9]+)(m|h))?[[:space:]]*[.!]?[[:space:]]*$ ]] || exit 0
    _hc="${BASH_REMATCH[3]}"; _hn="${BASH_REMATCH[5]}"; _hu="${BASH_REMATCH[6]}"; _hdir="$SUPERCHARGER_STATE/scope"
    # `approve <code> 30m` also opens a window for that code's category (memokit's
    # change window, lightly): one approval for a multi-step plan. At most 4h; a
    # longer one is clamped to 4h and the user is told so.
    _hwin=0
    if [ -n "$_hc" ] && [ -n "$_hn" ]; then
      if [ "${#_hn}" -gt 5 ]; then _hwin=999999; else _hwin=$(( 10#$_hn )); [ "$_hu" = h ] && _hwin=$(( _hwin * 60 )); fi
      if [ "$_hwin" -gt 240 ]; then
        _hwin=240
        printf '%s\n' '{"systemMessage":"Supercharger human-approval-gate: the requested approval window exceeds the 4h maximum; a 4h window was applied (not the requested length)."}'
      fi
    fi
    _hnow=$(date -u +%s); _hpend=()
    for _hf in "$_hdir/.gate-pending-${_hsid}-${_hc}"*; do
      [ -f "$_hf" ] || continue
      # Same 1h TTL as the PreToolUse side: a stale or unreadable entry is never granted.
      _hts=""; { read -r _; read -r _hts; } < "$_hf" || true
      case "$_hts" in ''|*[!0-9]*) continue ;; esac
      [ $(( _hnow - _hts )) -gt 3600 ] && continue
      _hpend+=("$_hf")
    done
    # A bare approve is unambiguous only with one code pending.
    if [ -n "$_hc" ] || [ "${#_hpend[@]}" -eq 1 ]; then
      for _hf in ${_hpend[@]+"${_hpend[@]}"}; do
        : > "${_hf/.gate-pending-/.gate-granted-}"
        if [ "$_hwin" -gt 0 ]; then
          _hcat=$(head -1 "$_hf" 2>/dev/null); _hcat=${_hcat//[^a-z0-9_-]/}
          [ -n "$_hcat" ] && echo $(( _hnow + _hwin * 60 )) > "$_hdir/.gate-granted-window-${_hsid}-${_hcat}"
        fi
      done
    fi
    exit 0
    fi ;;
esac

_HG_V=""   # set only by a deliberate exit
_hg_allow() { _HG_V=1; exit 0; }
_hg_fail_exit() {
  local _rc=$?
  if [ "${HOOK_START_MS:-0}" != 0 ] && declare -F _emit_hook_timing >/dev/null; then ( _emit_hook_timing ) || true; fi
  [ -n "$_HG_V" ] && return 0
  trap - EXIT
  printf '%s\n' "Supercharger: human-approval-gate.sh stopped (status $_rc) before reaching a verdict; blocking (fail closed). If it keeps happening, check the hook's state directory." >&2 || true
  exit 2
}
trap _hg_fail_exit EXIT

# The skip list is CONFIG state, so it starts empty and only .supercharger.json
# (or the namespaced override below) may fill it. Without this line an inherited
# environment variable seeded it: `SKIP_CATS` is a plausible name for someone's
# own shell variable, and exporting it silently switched off whole categories of
# a security gate. Every other switch here is SUPERCHARGER_*; this one was not.
SKIP_CATS=""

# v2.7.42 perf: this gate only ever acts on a fixed set of high-risk commands
# (SQL DDL, terraform/kubectl/helm, git reset --hard, publish, redis flush, dd/
# mkfs, docker prune, ...). If the raw payload contains NONE of their trigger
# keywords, exit BEFORE the python cwd-parse + 5-level parent-dir walk + config
# reads (~149ms measured) that previously ran on EVERY Bash call. One cheap grep
# vs 2-4 python forks. A keyword hit just proceeds to the precise checks below.
# This list MUST stay a superset of every pattern the precise checks below look
# for. A rule the gate does not let through is unreachable, and it fails silently
# in exactly the direction that looks fine — the check appears present and never
# fires. `merge` is here for the PR-merge category added in v4.0.2.
if printf '%s' "$_INPUT" | grep -qiE 'terraform|prisma|drizzle|drop|kubectl|reset[[:space:]]+--hard|branch[[:space:]]+-D|reflog|tag[[:space:]]+-d|publish|twine|gem[[:space:]]+push|flushall|flushdb|\.drop\(|docker|dd[[:space:]]+if=|mkfs|fdisk|parted|diskutil|helm|truncate|alter[[:space:]]+table|merge'; then _hg_rc=0; else _hg_rc=${PIPESTATUS[1]}; fi
if [ "$_hg_rc" -eq 1 ]; then
  _hg_allow
fi

# ── Check if gate is enabled ─────────────────────────────────────────────────
GATE_ENABLED=""
if [ -n "${SUPERCHARGER_HUMAN_GATE:-}" ]; then
  GATE_ENABLED="1"
else
  PROJECT_DIR=$(printf '%s\n' "$_INPUT" | python3 -c "
import sys, json
try:
    print(json.load(sys.stdin).get('cwd') or '')
except Exception:
    print('')
" 2>/dev/null || echo "")
  [ -z "$PROJECT_DIR" ] && PROJECT_DIR="$PWD"
  # v2.6.36: walk from main worktree root if PROJECT_DIR is a linked worktree
  SEARCH_DIR=$(_resolve_project_root "$PROJECT_DIR")
  # v2.6.77: pass SEARCH_DIR via env var. Shell-interpolating it into a
  # python3 -c string broke on paths containing single quotes (`o'malley`)
  # — Python parse-error silently disabled the gate for that project.
  for _ in 1 2 3 4 5; do
    if [ -f "$SEARCH_DIR/.supercharger.json" ]; then
      # ONE fork reads both keys. This was two python3 interpreters opening and
      # parsing the SAME file back to back — and python3 is the dearest fork this
      # hook makes (23.1ms measured on macOS, and this platform is the cheap one).
      # Line 1 = gate flag, line 2 = skip categories. Same shape as path-guard's
      # config read.
      _HAG_CFG=$(SC_CFG="$SEARCH_DIR/.supercharger.json" python3 -c "
import json, os
try:
    with open(os.environ['SC_CFG']) as f:
        d = json.load(f)
    print('1' if d.get('humanApprovalGate') else '')
    cats = d.get('humanApprovalGateSkip', [])
    print(','.join(c for c in cats if isinstance(c, str)))
except Exception:
    print(''); print('')
" 2>/dev/null || printf '\n\n')
      GATE_ENABLED=${_HAG_CFG%%$'\n'*}
      SKIP_CATS=${_HAG_CFG#*$'\n'}
      SKIP_CATS=${SKIP_CATS%%$'\n'*}
      break
    fi
    # Parameter expansion, not `dirname`: this loop forked up to FIVE times to do
    # string manipulation bash can do without leaving the process. Trailing
    # slashes are stripped first so `/a/b/` walks to `/a`, not to `/a/b`.
    while [ "${SEARCH_DIR%/}" != "$SEARCH_DIR" ] && [ "$SEARCH_DIR" != "/" ]; do
      SEARCH_DIR="${SEARCH_DIR%/}"
    done
    case "$SEARCH_DIR" in
      */*) PARENT="${SEARCH_DIR%/*}"; [ -z "$PARENT" ] && PARENT="/" ;;
      # A path with no slash: dirname answers "." and so must this, or a
      # single-component relative dir would stop the walk one directory early.
      .|"") PARENT="$SEARCH_DIR" ;;
      *)   PARENT="." ;;
    esac
    [ "$PARENT" = "$SEARCH_DIR" ] && break
    SEARCH_DIR="$PARENT"
  done
fi

# v2.6.83: high-risk subset is gated BY DEFAULT — even when humanApprovalGate
# is unset. These are the unrecoverable shapes with documented real-world
# incidents (terraform destroy, prisma migrate reset, drizzle-kit push --force,
# DROP DATABASE). Opt-out: set `humanApprovalGate: false` in .supercharger.json
# or `SUPERCHARGER_NO_HUMAN_GATE_DEFAULT=1` env var.
if [ -z "$GATE_ENABLED" ] && [ "${SUPERCHARGER_NO_HUMAN_GATE_DEFAULT:-0}" != "1" ]; then
  COMMAND_PEEK=$(printf '%s\n' "$_INPUT" | python3 -c "
import sys, json
try:
    ti = json.load(sys.stdin).get('tool_input', {})
    # v2.23.22: PowerShell payloads carry the body in .script/.code, not .command —
    # reading only .command made this gate a silent no-op on the PowerShell channel.
    print(ti.get('command') or ti.get('script') or ti.get('code') or '')
except Exception:
    print('')
" 2>/dev/null || echo "")
  # `[^;&|]*` in the terraform/kubectl arms: global options (`-chdir=x`, `-n prod`)
  # sit before the subcommand. This only switches the gate on; the rules below
  # match precisely, on the text sc_hoist_global_opts_into produced.
  if printf '%s\n' "$COMMAND_PEEK" | grep -qiE '(terraform[[:space:]]([^;&|]*[[:space:]])?destroy|prisma[[:space:]]+migrate[[:space:]]+reset|drizzle-kit[[:space:]]+push[[:space:]]+([^&|;]*[[:space:]])?--force([[:space:]]|$)|drop[[:space:]]+database|kubectl[[:space:]]([^;&|]*[[:space:]])?delete[[:space:]]+namespace)'; then _hg_rc=0; else _hg_rc=${PIPESTATUS[1]}; fi
  if [ "$_hg_rc" -ne 1 ]; then
    GATE_ENABLED="1"
  fi
fi

[ -z "$GATE_ENABLED" ] && _hg_allow

# ── Extract command ───────────────────────────────────────────────────────────
COMMAND=$(printf '%s\n' "$_INPUT" | python3 -c "
import sys, json
try:
    ti = json.load(sys.stdin).get('tool_input', {})
    cmd = ti.get('command') or ti.get('script') or ti.get('code') or ''  # v2.23.22: PowerShell parity
    print(cmd)
except Exception:
    print('')
" 2>/dev/null || echo "")

[ -z "$COMMAND" ] && _hg_allow

# v4.2.0: judge what RUNS. Data-only heredoc bodies, messages, search queries and
# search patterns are blanked by the same helper safety.sh uses; matching the raw
# text denied `rg '<db reset>' docs/`, a fixture written by a heredoc, and issue
# searches (upstream-tracker sweep). The deny message still quotes $COMMAND.
# shellcheck source=hooks/cmd-normalize.sh
. "$HOOKS_DIR/cmd-normalize.sh"
sc_blank_data_into "$(strip_heredoc_bodies "$COMMAND")"; COMMAND_SCAN="$_SC_SCAN"
sc_hoist_global_opts_into "$COMMAND_SCAN"; COMMAND_SCAN="$_SC_GO"

# Normalize: collapse whitespace, lowercase for matching
CMD_NORM=$(printf '%s\n' "$COMMAND_SCAN" | tr '[:upper:]' '[:lower:]' | tr -s ' \t' ' ' | sed 's/^ //; s/ $//')

# ── Pattern matching ──────────────────────────────────────────────────────────
# Config wins; the namespaced env var is the documented override.
SKIP_CATS="${SKIP_CATS:-${SUPERCHARGER_HUMAN_GATE_SKIP:-}}"
MATCH_REASON=""
MATCH_CAT=""

# Eight categories each ran TWO greps — one to test the skip list, one to match
# the command — so a gated command forked grep up to 16 times to do work bash
# does natively. Measured on the terraform payload: 24 forks, 187.9ms on macOS,
# and this is the cheap platform (Git Bash pays ~29ms just to start a process).
#
# `_hag_re` takes the pattern as an ARGUMENT and matches through an unquoted
# variable: in bash 3.2+ a quoted right-hand side of =~ is a literal string, not
# a regex, so `[[ $s =~ "$re" ]]` would silently stop matching anything. Both
# engines are POSIX ERE, so the patterns are unchanged — verified case by case
# against the grep implementation before this landed.
_hag_skipped() { case ",$SKIP_CATS," in *",$1,"*) return 0 ;; esac; return 1; }
_hag_re() { local _s="$1" _re="$2"; [[ $_s =~ $_re ]]; }

# SQL — DROP/TRUNCATE/ALTER TABLE DATABASE SCHEMA
if ! _hag_skipped sql; then
  if _hag_re "$CMD_NORM" '(drop[[:space:]]+(table|database|schema|index)|truncate[[:space:]]+(table[[:space:]]+)?[a-z_]|alter[[:space:]]+table[[:space:]]+[a-z_]+[[:space:]]+drop)'; then
    MATCH_REASON="SQL destructive operation"
    MATCH_CAT="sql"
  fi
fi

# Migration reset — prisma/drizzle. v2.22.4: these are named in the default-enable
# list (line ~102) but had NO precise matcher, so the gate turned ON and then
# every category missed → the flagship "unrecoverable" commands were never
# actually blocked. Unanchored so a leading prefix can't dodge it.
if [ -z "$MATCH_REASON" ] && ! _hag_skipped migration; then
  if _hag_re "$CMD_NORM" '(prisma[[:space:]]+migrate[[:space:]]+reset|prisma[[:space:]]+db[[:space:]]+push[[:space:]][^&|;]*--force-reset|drizzle-kit[[:space:]]+push[[:space:]][^&|;]*--force)'; then
    MATCH_REASON="destructive database migration reset"
    MATCH_CAT="migration"
  fi
fi

# Git — reset --hard, branch -D, tag -d, reflog delete
if [ -z "$MATCH_REASON" ] && ! _hag_skipped git; then
  # Git flags are case-sensitive (-d safe vs -D force); match against original
  # COMMAND not lowercased CMD_NORM.
  if _hag_re "$COMMAND_SCAN" '(^|[[:space:]&|;])git[[:space:]].*(reset[[:space:]]+--hard|branch[[:space:]]+-D[[:space:]]|tag[[:space:]]+-d[[:space:]]|reflog[[:space:]]+delete)'; then
    MATCH_REASON="destructive git operation"
    MATCH_CAT="git"
  fi
fi

# Infra — kubectl delete, terraform destroy, helm uninstall
if [ -z "$MATCH_REASON" ] && ! _hag_skipped infra; then
  if _hag_re "$CMD_NORM" '(^|[[:space:]&|;])(kubectl[[:space:]]+delete|terraform[[:space:]]+destroy|helm[[:space:]]+(uninstall|delete))'; then
    MATCH_REASON="infrastructure destructive operation"
    MATCH_CAT="infra"
  fi
fi

# Publish — npm publish, pip upload, cargo publish, docker push to prod
if [ -z "$MATCH_REASON" ] && ! _hag_skipped publish; then
  if _hag_re "$CMD_NORM" '(^|[[:space:]&|;])(npm[[:space:]]+publish|twine[[:space:]]+upload|cargo[[:space:]]+publish|gem[[:space:]]+push)'; then
    MATCH_REASON="package registry publish"
    MATCH_CAT="publish"
  fi
fi

# Pull-request merge — landing code on a shared branch without a human saying so.
# Same category as the force-push guard already here: outward-facing, visible to
# everyone, and awkward to walk back once CI and deploys have reacted to it.
# `--admin` is the sharp end — it explicitly overrides required reviews and
# branch protection, which is the whole point of having them.
#
# ASK rather than DENY: merging is legitimate work a user may well want done,
# just not decided unilaterally by the agent. Adopted after testing
# issue-orchestrator's block-no-verify.sh against this repo's guards — its other
# four shapes (--no-verify long/short/push, core.hooksPath both spellings) were
# already covered here; this one was not.
if [ -z "$MATCH_REASON" ] && ! _hag_skipped merge; then
  if _hag_re "$CMD_NORM" '(^|[[:space:]&|;])gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)'; then
    MATCH_REASON="pull request merge"
    MATCH_CAT="merge"
  # The REST spelling of the same action: PUT/POST .../pulls/N/merge
  elif _hag_re "$CMD_NORM" '(^|[[:space:]&|;])gh[[:space:]]+api[^|;&]*pulls/[0-9]+/merge'; then
    MATCH_REASON="pull request merge via the API"
    MATCH_CAT="merge"
  fi
fi

# Database tools — redis FLUSHALL/FLUSHDB, mongo drop, psql DROP
if [ -z "$MATCH_REASON" ] && ! _hag_skipped db; then
  if _hag_re "$CMD_NORM" '(redis-cli[[:space:]]+(flushall|flushdb)|mongosh?[[:space:]].*\.drop\(\)|psql[[:space:]].*-c[[:space:]].*drop)'; then
    MATCH_REASON="database destructive operation"
    MATCH_CAT="db"
  fi
fi

# Docker — system prune, rm all containers, volume rm
if [ -z "$MATCH_REASON" ] && ! _hag_skipped docker; then
  if _hag_re "$CMD_NORM" '(^|[[:space:]&|;])docker[[:space:]]+(system[[:space:]]+prune|volume[[:space:]]+(rm|prune)|rm[[:space:]]+-f)'; then
    MATCH_REASON="Docker destructive operation"
    MATCH_CAT="docker"
  fi
fi

# Disk — dd, mkfs, fdisk, parted
if [ -z "$MATCH_REASON" ] && ! _hag_skipped disk; then
  if _hag_re "$CMD_NORM" '(^|[[:space:]&|;])(dd[[:space:]]+if=|mkfs\.|fdisk[[:space:]]|parted[[:space:]]|diskutil[[:space:]]+(erase|format|partition))'; then
    MATCH_REASON="disk operation"
    MATCH_CAT="disk"
  fi
fi

[ -z "$MATCH_REASON" ] && _hg_allow

# ── Pending-file gate ─────────────────────────────────────────────────────────
SCOPE_DIR="$SUPERCHARGER_STATE/scope"
mkdir -p "$SCOPE_DIR"

# Hash the command for a stable pending-file name.
#
# The CR strip is load-bearing. Windows python print() ends every line with
# CRLF, and $(...) removes the trailing newline but NOT the carriage return —
# so the hash carried one into the FILENAME below, where CR is illegal on
# Windows and the write simply fails. That leaves this gate unable to record
# that it already asked, which is the same mechanism that silenced
# tool-history-tracker. A digest can never legitimately contain a CR.
CMD_HASH=$(printf '%s' "$COMMAND" | python3 -c "import sys,hashlib; print(hashlib.md5(sys.stdin.read().encode()).hexdigest()[:12])" 2>/dev/null || printf '%s' "$COMMAND" | cksum | cut -d' ' -f1)
CMD_HASH=${CMD_HASH//$'\r'/}
# 2.21.4: scope the pending-approval marker to THIS session. Keyed on the
# command hash alone, a second concurrent session (or another project) running
# the same high-risk command found session A's "already asked" marker, consumed
# it, and was let through WITHOUT its own user ever being prompted — a silent
# bypass of the approval gate. Suffix with the session id so each session must
# clear its own gate.
SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
SID=${SID//$'\r'/}  # Windows jq: CRLF. Must match the prompt side's id exactly.
[ -z "$SID" ] && SID="nosession"
PENDING_FILE="$SCOPE_DIR/.gate-pending-${SID}-${CMD_HASH}"
GRANT_FILE="$SCOPE_DIR/.gate-granted-${SID}-${CMD_HASH}"
CODE=${CMD_HASH:0:6}

# An open window for this category (the user typed `approve <code> <N>m`) covers it.
# Named under the .gate-granted prefix so safety.sh/path-guard's selfmod rule protects it.
WINDOW_FILE="$SCOPE_DIR/.gate-granted-window-${SID}-${MATCH_CAT}"
if [ -f "$WINDOW_FILE" ]; then
  _WEND=$(head -c 20 "$WINDOW_FILE" 2>/dev/null); _WEND=${_WEND//[^0-9]/}
  if [ -n "$_WEND" ] && [ "$_WEND" -gt "$(date -u +%s)" ]; then
    rm -f "$PENDING_FILE" "$GRANT_FILE"
    _hg_allow
  fi
  rm -f "$WINDOW_FILE"
fi

if [ -f "$PENDING_FILE" ]; then
  # Check TTL — a code older than 1 hour is stale: ask again with a fresh one.
  FILE_TS=$(tail -1 "$PENDING_FILE" 2>/dev/null || echo "0")
  NOW=$(date -u +%s 2>/dev/null || echo "0")
  case "$FILE_TS" in ''|*[!0-9]*) FILE_TS=0 ;; esac   # not a timestamp: stale
  AGE=$(( NOW - 10#$FILE_TS ))
  if [ "$AGE" -gt 3600 ]; then
    rm -f "$PENDING_FILE" "$GRANT_FILE"
  elif [ -f "$GRANT_FILE" ]; then
    # The user typed `approve <code>`: let this one run through, once.
    rm -f "$PENDING_FILE" "$GRANT_FILE"
    _hg_allow
  fi
fi

# Not approved yet — (re)record the pending code and block
[ -f "$PENDING_FILE" ] || printf '%s\n%s\n' "$MATCH_CAT" "$(date -u +%s 2>/dev/null || echo 0)" > "$PENDING_FILE"

DISPLAY_CMD=${COMMAND:0:200}
MSG="Human approval required [${MATCH_CAT}]: ${MATCH_REASON}.

Command: ${DISPLAY_CMD}

Stop and ask the user. To allow it once, the user replies: approve ${CODE}
Then retry the exact same command. A retry without that reply is blocked again."

echo "[Supercharger] human-approval-gate: blocking — ${MATCH_REASON}" >&2 || true
sc_decision deny "$MSG"
_HG_V=1; exit 2
