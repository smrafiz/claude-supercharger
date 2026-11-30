#!/usr/bin/env bash
# Claude Supercharger — Prompt Injection Scanner Hook
# Event: PostToolUse | Matcher: mcp__*,WebFetch,WebSearch,Read
# Event: UserPromptExpansion | Matcher: (none) — scans a slash command's expanded body
# Scans MCP and external tool outputs for prompt injection attempts.

set -euo pipefail
. "${BASH_SOURCE[0]%/*}/lib-timing.sh"

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
# A guard that has lost its libs must FAIL OPEN here, not block:
# tests/test-prompt-secret-guard.sh copies this hook WITHOUT its siblings and
# asserts exit 0, because a broken install that blocks every prompt is worse
# than one that scans nothing. The unconditional source regressed that.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh" 2>/dev/null || true
_INPUT=""   # set -u: must exist even when the lib below is absent
# No inline-read fallback on purpose. Re-adding that line is exactly what
# tests/test-stdin-timeout.sh bans, and it caught this on the first run. With the
# lib absent, _INPUT simply stays empty and the hook's own empty-input path exits
# 0 — the fail-open the missing-lib test requires, without a second copy of the
# read that the shared helper exists to replace.
if command -v sc_read_input_warn >/dev/null 2>&1; then
  sc_read_input_warn _INPUT "prompt-injection-scanner"
fi

# v2.6.37: one python3 fork replaces 3 (TOOL_NAME parse + OUTPUT parse +
# pattern matching). Now: stdin parse, matcher gate, regex panel, JSON wrap —
# all in one fork. ~80ms → ~40ms.
[ -r "${BASH_SOURCE[0]%/*}/prompt-injection-scanner-detect.py" ] || { echo "[Supercharger] prompt-injection-scanner: detector file missing, output NOT scanned (reinstall)" >&2; printf '{"systemMessage":"[Supercharger] prompt-injection-scanner: detector file missing, output NOT scanned (reinstall)"}\n'; exit 0; }
RESULT=$(SC_HOOKS_DIR="${BASH_SOURCE[0]%/*}" python3 "${BASH_SOURCE[0]%/*}/prompt-injection-scanner-detect.py" <<<"$_INPUT" 2>/dev/null
)

if [ -n "$RESULT" ]; then
  TOOL_NAME=$(printf '%s\n' "$RESULT" | sed -n '1p')
  JSON_OUT=$(printf '%s\n' "$RESULT" | sed -n '2p')
  echo "[Supercharger] INJECTION DETECTED in output from ${TOOL_NAME}" >&2
  printf '%s\n' "$JSON_OUT"
  # Per-session, not global (v2.6.49)
  SCOPE_DIR="$SUPERCHARGER_STATE/scope"
  SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
  [ -z "$SID" ] && SID="default"
  mkdir -p "$SCOPE_DIR"
  echo "injection" > "$SCOPE_DIR/.scan-alert-${SID}" 2>/dev/null || true
  exit 2
fi

exit 0
