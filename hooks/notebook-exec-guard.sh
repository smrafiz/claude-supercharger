#!/usr/bin/env bash
# Claude Supercharger — Notebook Exec Guard
# Event: PreToolUse | Matcher: NotebookEdit
#
# A Jupyter cell executes through the kernel, not the shell — so a cell that
# shells out (`!rm -rf …`, `%%bash` body, `%pip install …`, `os.system(…)`,
# `subprocess.run(…)`) NEVER passes the Bash matcher, and safety.sh / git-safety /
# enforce-pkg-manager never see it. This closes that channel: shell content
# extracted from the edited cell is routed through safety.sh (so it inherits the
# EXACT same destructive/network/credential rules — no pattern drift), and a
# package install in a cell is surfaced for confirmation.
# Fail-closed: a cell that cannot be checked (too large, detector or safety.sh failure) asks.
# Disable: SUPERCHARGER_NOTEBOOK_EXEC_GUARD=0
set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh" 2>/dev/null || true

[ "${SUPERCHARGER_NOTEBOOK_EXEC_GUARD:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
. "${BASH_SOURCE[0]%/*}/lib-deny.sh"; sc_read_input _INPUT
check_hook_disabled "notebook-exec-guard" 2>/dev/null && exit 0

# Size cap BEFORE python/safety.sh/jq: Git Bash took >15 s on a 128 KB cell and a killed hook runs the cell unchecked.
_NB_MAX="${SUPERCHARGER_NOTEBOOK_MAX_INPUT:-}"; case "$_NB_MAX" in ''|*[!0-9]*|0) _NB_MAX=32768 ;; esac
if [ "${#_INPUT}" -gt "$_NB_MAX" ]; then
  SC_ASK_KEEP=1 sc_decision ask "this notebook edit is too large to check in time (${#_INPUT} characters, over $_NB_MAX), so the cell was NOT checked." "split the cell, or review its shell lines yourself"
  exit 0
fi

# Detector (notebook-exec-detect.py, stdin in, bytes out) prints <len> TAB <shell-payload-json-or-dash> TAB <install-reason-or-dash>,
# or nothing when there is nothing to scan. Any failure (missing file, crash, no python3) is an ask, never a silent allow.
EXTRACT=$(printf '%s' "$_INPUT" | python3 "${BASH_SOURCE[0]%/*}/notebook-exec-detect.py" 2>/dev/null); _NB_RC=$?
[ -z "$EXTRACT" ] && [ "$_NB_RC" = 0 ] && exit 0

_NB_HEAD="${EXTRACT:0:24}"; _NB_LEN="${_NB_HEAD%%$'\t'*}"
case "$_NB_LEN" in ''|*[!0-9]*) [ "$_NB_RC" = 0 ] && _NB_RC=bad ;; esac   # junk on stdout is not "nothing to scan"
if [ "$_NB_RC" != 0 ]; then
  SC_ASK_KEEP=1 sc_decision ask "the notebook-exec detector failed (exit $_NB_RC), so this notebook cell was NOT checked." "check that python3 runs, or reinstall Supercharger"
  exit 0
fi
SHELL_PAYLOAD="${EXTRACT:$((${#_NB_LEN}+1)):_NB_LEN}"
INSTALL_REASON="${EXTRACT:$((${#_NB_LEN}+2+_NB_LEN))}"

# 1. Route extracted shell through safety.sh — inherits its full rule set (parity,
#    no drift). If it denies (exit 2), relay its decision verbatim.
if [ "$SHELL_PAYLOAD" != "-" ] && [ -f "$HOOKS_DIR/safety.sh" ]; then
  SAFE_OUT=$(printf '%s' "$SHELL_PAYLOAD" | bash "$HOOKS_DIR/safety.sh" 2>/dev/null)
  SAFE_RC=$?
  case "$SAFE_RC" in 0|2) ;; *) SC_ASK_KEEP=1 sc_decision ask "the safety check on this notebook cell's shell failed (exit $SAFE_RC), so the cell was NOT checked."; exit 0 ;; esac
  if [ "$SAFE_RC" = 2 ]; then
    echo "[Supercharger] notebook-exec-guard: DENY on shell in notebook cell" >&2
    [ -n "$SAFE_OUT" ] && printf '%s\n' "$SAFE_OUT" || sc_decision deny "a shell command in this notebook cell is blocked by the safety check."
    exit 2
  fi
  # an ASK from safety.sh (rc 0) is relayed too, never dropped. Re-emitted through sc_decision (the
  # contract test bans raw decision JSON in hooks); the "Supercharger: " prefix is stripped so it is not doubled.
  case "$SAFE_OUT" in *'"permissionDecision":"'ask'"'*|*'"permissionDecision": "'ask'"'*)
    echo "[Supercharger] notebook-exec-guard: ASK on shell in notebook cell" >&2
    _NB_REASON=$(printf '%s' "$SAFE_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)
    _NB_REASON="${_NB_REASON:-Supercharger: a shell command in this notebook cell needs confirmation}"
    case "$_NB_REASON" in *'NOT checked'*) SC_ASK_KEEP=1 ;; esac
    sc_decision ask "${_NB_REASON#Supercharger: }"
    exit 0 ;; esac
fi

# 2. Package install in a cell → ask (safety.sh does not treat installs as
#    destructive, but an unvetted install in a notebook still warrants a look).
if [ "$INSTALL_REASON" != "-" ] && [ -n "$INSTALL_REASON" ]; then
  sc_decision ask "$INSTALL_REASON"
  echo "[Supercharger] notebook-exec-guard: ASK on notebook install" >&2
  exit 0
fi

exit 0
