#!/usr/bin/env bash
# Claude Supercharger — MCP Provenance Check (OWASP ASI04: Tool Misuse / Hijacking)
# Event: PostToolUse | Matcher: mcp__
# Complements prompt-injection-scanner (which catches "ignore instructions"-style
# persuasion). This hook catches *structural* provenance attacks: an MCP tool
# RESULT that impersonates the framing of a tool DEFINITION or system turn, embeds
# fake function-call blocks to chain a privileged tool, or directs the agent to
# invoke another tool/server. Result text is data, never a control channel — any
# tool-call or system framing inside it is an attempt to forge provenance.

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
  sc_read_input_warn _INPUT "mcp-provenance"
fi

[ -r "${BASH_SOURCE[0]%/*}/mcp-provenance-detect.py" ] || { echo "[Supercharger] mcp-provenance: detector file missing, output NOT scanned (reinstall)" >&2; printf '{"systemMessage":"[Supercharger] mcp-provenance: detector file missing, output NOT scanned (reinstall)"}\n'; exit 0; }
RESULT=$(python3 "${BASH_SOURCE[0]%/*}/mcp-provenance-detect.py" <<<"$_INPUT" 2>/dev/null
)

if [ -n "$RESULT" ]; then
  TOOL_NAME=$(printf '%s\n' "$RESULT" | sed -n '1p')
  JSON_OUT=$(printf '%s\n' "$RESULT" | sed -n '2p')
  echo "[Supercharger] mcp-provenance: PROVENANCE VIOLATION in output from ${TOOL_NAME}" >&2
  printf '%s\n' "$JSON_OUT"
  SCOPE_DIR="$SUPERCHARGER_STATE/scope"
  SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
  [ -z "$SID" ] && SID="default"
  mkdir -p "$SCOPE_DIR"
  echo "mcp-provenance" > "$SCOPE_DIR/.scan-alert-${SID}" 2>/dev/null || true
  exit 2
fi

exit 0
