#!/usr/bin/env bash
# Claude Supercharger — shared stdin read for guards (v4.0.28)
#
# Every hook read its payload with this line:
#
#   IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""
#
# `read` returns >128 ONLY on the -t timeout, so the distinction between "the
# payload arrived" and "the payload did not arrive" was available and thrown
# away: on timeout the variable was blanked, every guard hit its fast path,
# exited 0 — and the tool ran anyway, unchecked and unmentioned. Measured
# against the deployed artifact guard, same payload both times:
#
#   writer faster than the timeout   rc=2   deny
#   writer slower than the timeout   rc=0   no stdout, no stderr
#
# That is [[failure-modes-collapse-to-one-verdict]]: the error path and the
# all-clear path shared an exit. Unlike the EACCES case in v4.0.26, this one is
# not self-limiting — a stalled read does not stop the tool, it only stops the
# check.
#
# For a GUARD the honest answer to "I could not read the call" is ASK, not
# silence. `sc_read_input` emits that itself and exits, so a call site is one
# line and cannot forget the failure branch. Recorders and formatters keep the
# inline read: blocking a log write on a slow pipe helps nobody.
#
# Sourced BEFORE the read, which is otherwise the first thing a hook does. That
# ordering is a fast-path decision, and this keeps it cheap: a source of a small
# file is a read, not a fork ([[perf-fork-budget]] — the fork prices are what
# matter, python3 at 20.6ms).

# sc_fix_surrogates_into VARNAME: in raw JSON text, replace each UNPAIRED surrogate escape
# with \ufffd, which is what UTF-8 encoding of such a string yields, so parsers accept it.
# Pairs and literal `\\ud800` text are kept. No fork unless a surrogate escape is present.
# Order matters: hide `\\` first, then valid pairs, then replace.
# rc 1 = the filter could not run; VARNAME is unchanged and the caller must not trust it.
_sc_s1=$'\001'; _sc_s2=$'\002'
sc_fix_surrogates_into() {
  case "${!1}" in *'\u'[dD][89a-fA-F]*) ;; *) return 0 ;; esac
  # The filter uses these two bytes as placeholders; raw ones are not valid JSON anyway.
  case "${!1}" in *"$_sc_s1"*|*"$_sc_s2"*) return 1 ;; esac
  local _sc_fx
  _sc_fx=$(printf '%s' "${!1}" | LC_ALL=C sed -E \
    -e "s/\\\\\\\\/$_sc_s1/g" \
    -e "s/\\\\(u[dD][89abAB][0-9a-fA-F]{2})\\\\(u[dD][c-fC-F][0-9a-fA-F]{2})/$_sc_s2\\1$_sc_s2\\2/g" \
    -e 's/\\u[dD][89a-fA-F][0-9a-fA-F]{2}/\\ufffd/g' \
    -e "s/$_sc_s2/\\\\/g" -e "s/$_sc_s1/\\\\\\\\/g" 2>/dev/null) || return 1
  [ -n "$_sc_fx" ] || return 1
  printf -v "$1" '%s' "$_sc_fx"
}

# sc_read_input VARNAME — read the hook payload into VARNAME.
# On the -t timeout: emit a PreToolUse ask and exit 0. Never returns blank
# because the read timed out.
sc_read_input() {
  local _sc_var="$1" _sc_val="" _sc_rc=0
  local _sc_to="${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _sc_t0=$SECONDS
  IFS= read -r -d '' -t "$_sc_to" _sc_val || _sc_rc=$?
  # DO NOT key this on `$? > 128`. That is bash 4+ behaviour; bash 3.2 — which
  # is /bin/bash on every macOS — returns 1 on a -t timeout, indistinguishable
  # from a clean EOF by exit code alone. Measured: 3.2.57 gives rc=1 len=0 after
  # burning the full timeout, and it DISCARDS the bytes it had already read.
  # That is why the old `[ $? -le 128 ] || _INPUT=""` line never fired and the
  # blanking happened anyway. [[two-gate-trap]] — the rule was there and
  # unreachable.
  #
  # Elapsed time is the discriminator that works on both: an empty read that
  # returned instantly is genuinely empty stdin (a test, a manual run) and stays
  # silent as before; an empty or partial read that consumed the whole timeout
  # is a payload that did not arrive.
  if [ $((SECONDS - _sc_t0)) -ge "$_sc_to" ] || [ "$_sc_rc" -gt 128 ]; then
    # No jq, no python: this path exists because the process is already starved,
    # and the reason is a fixed string with nothing to escape.
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"Supercharger could not read this tool call within %ss, so it has NOT been checked for anything — secrets, destructive commands, protected paths. Approve only if you already know this call is safe."}}\n' \
      "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}"
    echo "[Supercharger] stdin read timed out after ${SUPERCHARGER_STDIN_TIMEOUT_S:-5}s — call NOT checked" >&2
    exit 0
  fi
  # Strip trailing newlines, as every inline copy did.
  _sc_val="${_sc_val%"${_sc_val##*[!$'\n']}"}"
  if ! sc_fix_surrogates_into _sc_val; then
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"ask","permissionDecisionReason":"Supercharger could not decode this tool call, so it has NOT been checked for anything: secrets, destructive commands, protected paths. Approve only if you already know this call is safe."}}\n'
    echo "[Supercharger] payload normalisation failed: call NOT checked" >&2
    # Record the ask so it is not auto-approved if the filter works again a moment later.
    # (No key matches for a lone HIGH surrogate, which jq rejects; for the rest it does.)
    # Subshell: nothing leaks to the caller.
    ( _INPUT=$_sc_val; . "${BASH_SOURCE[0]%/*}/lib-deny.sh" && sc_mark_guard_ask ) >/dev/null 2>&1 || true
    exit 0
  fi
  printf -v "$_sc_var" '%s' "$_sc_val"
}

# sc_read_input_warn VARNAME HOOKNAME — the same read, for hooks that CANNOT ask.
#
# v4.0.47. sc_read_input above emits a PreToolUse `ask`, which is the right answer
# only for a PreToolUse gate. Five blockers run on other events —
# prompt-secret-guard (UserPromptSubmit), output-secrets-scanner /
# prompt-injection-scanner / mcp-provenance (PostToolUse), claim-evidence-gate
# (Stop) — where a PreToolUse decision is meaningless: the harness ignores it, and
# emitting one would be a lie about what was checked. They kept the pre-v4.0.28
# inline read and so failed open SILENTLY. Measured on bash 3.2, same
# secret-bearing payload, SUPERCHARGER_STDIN_TIMEOUT_S=1:
#
#   fast writer -> rc=2, blocks, message shown
#   slow writer -> rc=0, NO stdout, NO stderr   <- prompt passes unchecked
#
# On these events the honest failure is not a block but a VISIBLE one: the tool
# already ran (PostToolUse), or blocking the user's prompt outright is worse than
# the risk. Silence is the actual defect — a guard that says nothing reads as
# "nothing to report". So this says something, every time, and still exits 0.
sc_read_input_warn() {
  local _sc_var="$1" _sc_hook="${2:-hook}" _sc_val="" _sc_rc=0
  local _sc_to="${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _sc_t0=$SECONDS
  IFS= read -r -d '' -t "$_sc_to" _sc_val || _sc_rc=$?
  # Same elapsed-time discriminator as above — see the note there for why the
  # `$? > 128` convention cannot be used on bash 3.2.
  if [ $((SECONDS - _sc_t0)) -ge "$_sc_to" ] || [ "$_sc_rc" -gt 128 ]; then
    echo "[Supercharger] ${_sc_hook}: stdin read timed out after ${_sc_to}s — this payload was NOT scanned" >&2
    # 2026-10-15: stderr from a non-blocking hook lands in a debug log nobody reads,
    # so the miss is also written where /sc-status looks. One `date` fork, on a path
    # that only runs when the read already failed.
    local _sc_st="${SUPERCHARGER_STATE:-${CLAUDE_PLUGIN_DATA:-$HOME/.claude/supercharger}}/scope"
    mkdir -p "$_sc_st" 2>/dev/null && printf '%s %s\n' "$(date +%s 2>/dev/null || echo 0)" "$_sc_hook" >> "$_sc_st/.unscanned" 2>/dev/null
    exit 0
  fi
  _sc_val="${_sc_val%"${_sc_val##*[!$'\n']}"}"
  sc_fix_surrogates_into _sc_val || echo "[Supercharger] ${_sc_hook}: payload normalisation failed; it may NOT be scanned" >&2
  printf -v "$_sc_var" '%s' "$_sc_val"
}

# sc_text_grep TEXT GREP-ARGS... - does TEXT match? Returns grep's own status: 0 match,
# 1 no match, >1 grep could not run. Use it instead of piping payload text into `grep -q`:
# the answer comes from grep alone, whatever happens to the writer. Do not replace it with
# `<<<` (bash 3.2 writes the text to a temp file) or with `grep >/dev/null`.
sc_text_grep() {
  printf '%s\n' "$1" 2>/dev/null | LC_ALL=C grep -q "${@:2}"
  return "${PIPESTATUS[1]}"
}
# sc_text_hit - the same for a DETECTION: a grep that could not run counts as a hit.
# Use sc_text_grep for an exemption, where any failure must mean "not exempt".
sc_text_hit() { sc_text_grep "$@"; [ $? -ne 1 ]; }
