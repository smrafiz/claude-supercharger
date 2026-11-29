#!/usr/bin/env bash
# Claude Supercharger — Session End Hook
# Event: SessionEnd | Matcher: (none)
# Logs session stats and cleans up transient scope files.

set -euo pipefail

# v2.23.44: honor the global kill-switch — /sc off must silence EVERY hook. Sourcing
# lib-timing exits at source time when the disable flag is set (and adds /sc-perf timing).
# shellcheck source=hooks/lib-timing.sh
. "${BASH_SOURCE[0]%/*}/lib-timing.sh" 2>/dev/null || true

# Resolve state/code roots for both installer and plugin runtimes (see lib-paths.sh).
. "${BASH_SOURCE[0]%/*}/lib-paths.sh" 2>/dev/null || true
: "${SUPERCHARGER_STATE:=${CLAUDE_PLUGIN_DATA:-$HOME/.claude/supercharger}}"
: "${SUPERCHARGER_HOME:=${CLAUDE_PLUGIN_ROOT:-$HOME/.claude/supercharger}}"

SUPERCHARGER_DIR="$SUPERCHARGER_STATE"
SCOPE_DIR="$SUPERCHARGER_DIR/scope"
LOGS_DIR="$SUPERCHARGER_DIR/logs"
mkdir -p "$LOGS_DIR" 2>/dev/null || true

# Parse reason and session_id from stdin
# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""; _INPUT="${_INPUT%"${_INPUT##*[!$'\n']}"}"
REASON=$(printf '%s\n' "$_INPUT" | jq -r '.reason // empty' 2>/dev/null || true)
if [ -z "$REASON" ]; then
  REASON=$(printf '%s\n' "$_INPUT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('reason','unknown'))" 2>/dev/null || echo "unknown")
fi
[ -z "$REASON" ] && REASON="unknown"

SESSION_ID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
[ -z "$SESSION_ID" ] && SESSION_ID="default"

# Read transient scope stats
AGENT="none"
[ -f "$SCOPE_DIR/.agent-dispatched-${SESSION_ID}" ] && AGENT=$(cat "$SCOPE_DIR/.agent-dispatched-${SESSION_ID}" 2>/dev/null || echo "none")
[ "$AGENT" = "none" ] && [ -f "$SCOPE_DIR/.agent-classified-${SESSION_ID}" ] && AGENT=$(cat "$SCOPE_DIR/.agent-classified-${SESSION_ID}" 2>/dev/null || echo "none")

COST="none"
[ -f "$SCOPE_DIR/.prompt-cost-${SESSION_ID}" ] && COST=$(cat "$SCOPE_DIR/.prompt-cost-${SESSION_ID}" 2>/dev/null || echo "none")

# Log session end
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
echo "[$TIMESTAMP] Session ended: reason=$REASON agent=$AGENT cost=$COST" >> "$LOGS_DIR/sessions.log" 2>/dev/null || true

# Clean up transient scope files for this session
rm -f \
  "$SCOPE_DIR/.prompt-cost-${SESSION_ID}" \
  "$SCOPE_DIR/.prompt-tokens-${SESSION_ID}" \
  "$SCOPE_DIR/.last-prompt-tokens-${SESSION_ID}" \
  "$SCOPE_DIR/.agent-classified-${SESSION_ID}" \
  "$SCOPE_DIR/.agent-dispatched-${SESSION_ID}" \
  "$SCOPE_DIR/.active-mcp-${SESSION_ID}" \
  "$SCOPE_DIR/.denied-${SESSION_ID}" \
  "$SCOPE_DIR/.keep-going-${SESSION_ID}" \
  "$SCOPE_DIR/.ctx-advisor-peak-${SESSION_ID}" \
  "$SCOPE_DIR"/.dedup-${SESSION_ID}-* \
  "$SCOPE_DIR"/.gate-pending-${SESSION_ID}-* \
  "$SCOPE_DIR/.loop-history-${SESSION_ID}" \
  "$SCOPE_DIR/.compact-last-band-${SESSION_ID}" \
  "$SCOPE_DIR/.cache-health-${SESSION_ID}" \
  "$SCOPE_DIR/.cache-health-counter-${SESSION_ID}" \
  "$SCOPE_DIR/.cache-health-dedup-${SESSION_ID}" \
  "$SCOPE_DIR/.rate-limit-last-warn-${SESSION_ID}" \
  2>/dev/null || true

# Third-party-hook ask registry for this session (smart-approve reads it).
[ "$SESSION_ID" != "default" ] && rm -f "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/hook-asks/${SESSION_ID//[^A-Za-z0-9_-]/}" 2>/dev/null || true

# Periodic global cleanup (TTL-based) — at most once per day
TOOLS_DIR="$(cd "${BASH_SOURCE[0]%/*}/../tools" 2>/dev/null && pwd)"
if [ -z "$TOOLS_DIR" ] || [ ! -x "$TOOLS_DIR/scope-cleanup.sh" ]; then
  TOOLS_DIR="$SUPERCHARGER_HOME/tools"
fi
LAST_CLEAN_FILE="$SCOPE_DIR/.last-cleanup"
NOW=$(date +%s)
LAST_CLEAN=0
[ -f "$LAST_CLEAN_FILE" ] && LAST_CLEAN=$(cat "$LAST_CLEAN_FILE" 2>/dev/null || echo 0)
if [ $((NOW - LAST_CLEAN)) -gt 86400 ] && [ -x "$TOOLS_DIR/scope-cleanup.sh" ]; then
  bash "$TOOLS_DIR/scope-cleanup.sh" --apply >/dev/null 2>&1 &
  echo "$NOW" > "$LAST_CLEAN_FILE" 2>/dev/null || true
fi

echo "[Supercharger] session-end: cleaned up (reason=$REASON)" >&2

exit 0
