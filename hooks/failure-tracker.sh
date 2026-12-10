#!/usr/bin/env bash
# Claude Supercharger — Repeated Failure Tracker
# Event: PostToolUse, PostToolUseFailure | Matcher: Bash,PowerShell
# Detects when the same command fails repeatedly and logs the pattern. With READBACK.md at the project root, also counts failures of its declared gate commands and nudges at the 2nd.

set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh"

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""; _INPUT="${_INPUT%"${_INPUT##*[!$'\n']}"}"

# v2.7.15: CC's PostToolUse Bash payload has NO exit_code (verified: tool_response
# = {interrupted,isImage,noOutputExpected,stderr,stdout}), so the old
# `.tool_response.exit_code` read was always empty → this hook exited on every
# command and never learned. Infer failure from the signals CC DOES provide:
# `interrupted=true` (cancelled/timed out), or a STRONG error marker in stderr/
# stdout. The markers are unambiguous failures (command not found, Traceback,
# fatal:, …) so benign tools that merely write progress/warnings to stderr (git,
# npm) don't trip a false "repeated failure" nudge.
FAIL_MARKERS='command not found|: not found|No such file or directory|Permission denied|fatal:|Traceback \(most recent call|Segmentation fault|core dumped|Cannot find module|ModuleNotFoundError|ImportError|ENOENT|EACCES|exited with (code )?[1-9]|exit code [1-9]|panic:|undefined reference|[a-zA-Z]*Error:|FAILED|assertion failed|cannot access|unknown command|No such command|is not recognized as (the name of a cmdlet|an internal or external command)|CommandNotFoundException|FullyQualifiedErrorId'

# readback mode: only when the project root has READBACK.md (one -f test, no fork
# otherwise). Gate strings are repo content — lib-readback.sh matches them literally.
# Every new command here is guarded: this file runs under set -e, and an errexit
# in the branch would be a fail-open.
. "$HOOKS_DIR/lib-readback.sh" 2>/dev/null || true
SC_RB_DIR=""
type sc_rb_dir >/dev/null 2>&1 && sc_rb_dir || true
if [ -n "$SC_RB_DIR" ] && sc_rb_off; then
  { . "$HOOKS_DIR/lib-readback-covers.sh" && sc_rb_clear_covers "$_INPUT"; } 2>/dev/null || true
  SC_RB_DIR="" # after the clear: the covers writer calls sc_rb_dir, which re-sets it
fi
_rb_ev_re='"hook_event_name"[[:space:]]*:[[:space:]]*"PostToolUseFailure"'
_rb_fail_event=false
if [[ $_INPUT =~ $_rb_ev_re ]]; then _rb_fail_event=true; fi
if [ -n "$SC_RB_DIR" ]; then
  _rb_emit() { # $1 event, $2 integer count
    printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"readback: the same gate command has failed %s times this session. Stop patching: write a handoff note (readback-handoff if installed) now and continue in a fresh session."}}\n' "$1" "$2"
  }
  _rb_arm() {
    local meta ev tool intr sid aid cmd key sf cur n tmp
    _load_disabled_hooks "$SC_RB_DIR" 2>/dev/null || true
    check_hook_disabled "failure-tracker" && return 0
    hook_profile_skip "failure-tracker" && return 0
    meta=$(printf '%s\n' "$_INPUT" | jq -r '[(.hook_event_name//""),(.tool_name//""),(((.tool_response|objects|.interrupted)//false)|tostring),((.session_id//"")|tostring|gsub("[^A-Za-z0-9-]";"")),((.agent_id//"")|tostring|gsub("[^A-Za-z0-9-]";""))]|join("\u001f")' 2>/dev/null) || return 0
    IFS=$'\037' read -r ev tool intr sid aid <<<"$meta" || true
    case "$tool" in Bash|PowerShell) ;; *) return 0 ;; esac
    cmd=$(printf '%s\n' "$_INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null) || return 0
    [ -z "$cmd" ] && return 0
    sc_rb_is_gate "$SC_RB_DIR" "$cmd" || return 0
    [ -z "$sid" ] && sid="nosession"
    key=$(printf '%s\n%s' "$aid" "$cmd" | cksum 2>/dev/null) || return 0
    key="${key%% *}"
    sf="$SUPERCHARGER_STATE/scope/.readback-fails-$sid"
    mkdir -p "$SUPERCHARGER_STATE/scope" 2>/dev/null || true
    tmp="$sf.tmp.$$"
    if [ "$ev" = "PostToolUseFailure" ] || { [ "$ev" = "PostToolUse" ] && [ "$intr" = "true" ]; }; then
      cur=0
      [ -f "$sf" ] && cur=$(awk -v k="$key" '$1==k{print $2; exit}' "$sf" 2>/dev/null) || true
      # a hand-edited or garbled count resets to 1 ("08" is not octal; >9 digits is junk)
      case "$cur" in ''|*[!0-9]*) cur=0 ;; esac
      [ "${#cur}" -gt 9 ] && cur=0
      n=$((10#$cur + 1))
      # shortcut: parallel gate runs can lose one count (read-modify-write, no lock); upgrade if parallel gates become common
      { [ -f "$sf" ] && awk -v k="$key" -v n="$n" '$1==k{print k, n; d=1; next} {print} END{if(!d) print k, n}' "$sf" || printf '%s %s\n' "$key" "$n"; } > "$tmp" 2>/dev/null || true
      mv "$tmp" "$sf" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
      # emit only from the failure event (the sync registration): an interrupted PostToolUse
      # is async and counts silently, so stdout never carries two JSON objects
      [ "$n" -ge 2 ] && [ "$ev" = "PostToolUseFailure" ] && _rb_emit "$ev" "$n"
    elif [ "$ev" = "PostToolUse" ] && [ -f "$sf" ]; then
      awk -v k="$key" '$1!=k' "$sf" > "$tmp" 2>/dev/null || true
      mv "$tmp" "$sf" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
    fi
    return 0
  }
  _rb_arm || true
fi
# A failure event is the readback branch's alone: never run the generic ledger on it.
[ "$_rb_fail_event" = "true" ] && exit 0

# v2.7.42 perf: most Bash commands SUCCEED — no failure signal in the payload.
# One cheap grep over the raw payload (markers OR interrupted:true) short-circuits
# BEFORE any jq fork; only actual failures pay for the 3 jq + logic below. The
# raw-JSON escaping doesn't hide these plain-text markers; the precise per-field
# check still runs afterward, so this only filters, never mis-records.
printf '%s' "$_INPUT" | LC_ALL=C grep -qiE "$FAIL_MARKERS"'|"interrupted":[[:space:]]*true' || exit 0

PROJECT_DIR=$(printf '%s\n' "$_INPUT" | jq -r '.cwd // .workspace.current_dir // empty' 2>/dev/null || true); [ -z "$PROJECT_DIR" ] && PROJECT_DIR="$PWD"
init_hook_suppress "$PROJECT_DIR"
hook_profile_skip "failure-tracker" && exit 0

INTERRUPTED=$(printf '%s\n' "$_INPUT" | jq -r '.tool_response.interrupted // false' 2>/dev/null || echo false)
ERRTEXT=$(printf '%s\n' "$_INPUT" | jq -r '(.tool_response.stderr // "") + "\n" + (.tool_response.stdout // "")' 2>/dev/null | head -c 4000 || true)

FAILED=false
[ "$INTERRUPTED" = "true" ] && FAILED=true
if [ "$FAILED" = "false" ] && printf '%s' "$ERRTEXT" | LC_ALL=C grep -qiE "$FAIL_MARKERS"; then
  FAILED=true
fi
[ "$FAILED" = "false" ] && exit 0

# Get the command
COMMAND=$(printf '%s\n' "$_INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
[ -z "$COMMAND" ] && exit 0

# Normalize command for comparison (first 100 chars, strip args that change)
# v2.26.64: collapse newlines/tabs BEFORE shortening (safety.sh got this in
# v2.26.17; this sibling never did). Two consequences, and the second is not
# cosmetic:
#   1. A multi-line failing command wrote a multi-line row, so its continuation
#      became an orphan entry in the ledger /sc-why and [FAILS] read.
#   2. The repeat-failure counter below is `awk index($0,k)` — a key containing a
#      newline can never match a single line, so FAIL_COUNT stayed 0 and the
#      "failed 3x, try a different approach" nudge NEVER FIRED for multi-line
#      commands. Measured: 3 identical multi-line failures produced 6 rows and no
#      nudge; the same command on one line produced 3 rows and nudged.
# Truncate BEFORE substituting: the key is cut to 100 characters on the next
# line, so running three global substitutions over a whole command rebuilt every
# byte past the cap for nothing. Bash substitution is superlinear (measured: 8KB
# 646ms, 32KB 57.5s), and a failing command can be long — a wide file list, a
# generated invocation. Replacement is 1:1 in length, so slicing first gives the
# identical key. Same defect as learn-from-prompts (v2.27.19).
CMD_KEY="${COMMAND:0:100}"
CMD_KEY="${CMD_KEY//$'\n'/ }"; CMD_KEY="${CMD_KEY//$'\r'/ }"; CMD_KEY="${CMD_KEY//$'\t'/ }"
CMD_KEY=$(printf '%.100s' "$CMD_KEY" | sed 's/[0-9]\{4,\}//g')

SCOPE_DIR="$SUPERCHARGER_STATE/scope"
# v2.7.15: key by project so a command that failed in repo A doesn't trip the
# nudge in repo B months later, and cap the file so it can't grow unbounded.
. "${BASH_SOURCE[0]%/*}/lib-hash.sh" 2>/dev/null || true
PROJ_HASH=$(printf '%s' "$PROJECT_DIR" | sc_md5 2>/dev/null | cut -c1-8 || true); [ -z "$PROJ_HASH" ] && PROJ_HASH="global"
FAILURES_LOG="$SCOPE_DIR/.failed-commands-${PROJ_HASH}"
mkdir -p "$SCOPE_DIR" 2>/dev/null || true

# Count how many times this command pattern failed recently
FAIL_COUNT=0
if [ -f "$FAILURES_LOG" ]; then
  # v2.6.42: awk emits exactly one number; `grep -c | || echo 0` doubled
  # output on zero matches and aborted `[ "$FAIL_COUNT" -ge 2 ]` under set -e.
  FAIL_COUNT=$(awk -v k="$CMD_KEY" 'index($0,k){c++} END{print c+0}' "$FAILURES_LOG" 2>/dev/null || echo 0)
fi

# Log the failure
printf '[%s] fail — %s\n' "$(date '+%Y-%m-%d %H:%M')" "$CMD_KEY" >> "$FAILURES_LOG" 2>/dev/null || true
# Cap the log at 200 lines (keep most recent) so it can't grow unbounded.
if [ -f "$FAILURES_LOG" ] && [ "$(wc -l < "$FAILURES_LOG" 2>/dev/null || echo 0)" -gt 200 ]; then
  tail -200 "$FAILURES_LOG" > "$FAILURES_LOG.tmp" 2>/dev/null && mv "$FAILURES_LOG.tmp" "$FAILURES_LOG" 2>/dev/null || true
fi

# If 3+ failures of same pattern, warn Claude
if [ "$FAIL_COUNT" -ge 2 ]; then
  CONTEXT="[LEARNING] The command pattern '$(printf '%.60s' "$CMD_KEY")' has failed ${FAIL_COUNT} times. Try a different approach instead of retrying the same command."
  CONTEXT_JSON=$(printf '%s' "$CONTEXT" | jq -Rs '.' 2>/dev/null || printf '"%s"' "$(printf '%s' "$CONTEXT" | tr -d '"\\' | tr '\n' ' ')")
  printf '{"systemMessage":%s,"suppressOutput":%s}\n' "$CONTEXT_JSON" "$HOOK_SUPPRESS"
  echo "[Supercharger] failure-tracker: command failed ${FAIL_COUNT}x — nudging Claude to try different approach" >&2
fi

exit 0
