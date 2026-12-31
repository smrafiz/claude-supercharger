#!/usr/bin/env bash
# Claude Supercharger — Smart Approve
# Event: PermissionRequest | Matcher: (none)
# Auto-approves reads and known commands, never file edits (except under autopilot).
# Emits a PermissionRequest decision (hookSpecificOutput.decision.behavior=allow).
#
# RELATIONSHIP TO CC's BUILT-IN AUTO-MODE CLASSIFIER:
# CC ships an LLM-based auto-mode rule reviewer (categories: allow / soft_deny /
# hard_deny / environment) that reads user-defined rules at runtime and may
# pre-decide PermissionRequest events. This shell hook runs ADDITIVELY in the
# same pipeline — not as a replacement. Per Piebald-AI/claude-code-system-prompts
# auto-mode-rule-reviewer (v2.1.x), the two are independent decision sources:
# tightening here does not loosen CC's classifier, and vice versa. Treat this
# hook as a fast deterministic allow-list for known-safe shapes; let CC's LLM
# classifier handle the fuzzy, intent-based decisions.
#
# Disable: SUPERCHARGER_SMART_APPROVE=0 (read in lib-smart-approve.sh; every call then
# falls through to the normal prompt), or list `smart-approve` in .disabled-hooks.
#
# v2.7.32: the allow-list decision lives in lib-smart-approve.sh so that
# notify-permission.sh can consult the SAME verdict and skip its desktop
# notification for anything auto-approved here (no "permission needed" ping for
# permissions the user never has to act on).

set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
. "$HOOKS_DIR/lib-timing.sh"
. "$HOOKS_DIR/lib-smart-approve.sh"

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""; _INPUT="${_INPUT%"${_INPUT##*[!$'\n']}"}"
# Read it as the guards do. If that cannot run, leave the normal prompt.
[ -r "$HOOKS_DIR/lib-stdin.sh" ] && . "$HOOKS_DIR/lib-stdin.sh" 2>/dev/null && sc_fix_surrogates_into _INPUT || exit 0

if smart_approve_verdict "$_INPUT"; then
  TOOL_NAME=$(printf '%s\n' "$_INPUT" | jq -r '.tool_name // "?"' 2>/dev/null || echo "?")
  echo "[Supercharger] smart-approve: auto-approved ${TOOL_NAME}" >&2
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
fi

# Everything else: pass through, let Claude Code / its classifier decide.
exit 0
