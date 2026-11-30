#!/usr/bin/env bash
# Claude Supercharger — Memory Write Guard (OWASP ASI06: Memory & Context Poisoning)
# Event: PreToolUse | Matcher: Write,Edit
# Blocks writes to AUTO-LOADED files (persistent memory AND agent-instruction files)
# when the content carries instruction-override markers, persona hijacks,
# token-injection framing, or credential-exfil directives. Both memory and
# instruction files are re-loaded into context at every SessionStart, so a single
# poisoned write = persistent compromise across all future sessions.
# v2.23.23: extended beyond memory to the auto-loaded INSTRUCTION files — project
# CLAUDE.md, .claude/**/*.md rules, AGENTS.md/GEMINI.md, .cursorrules/.cursor/rules/
# *.mdc, .clinerules, .windsurfrules, .github/copilot-instructions.md. The 2026
# rules-poisoning class (TrapDoor / Injective-SDK) writes injected directives into
# these files so the dev's own assistant runs them next session — same threat as
# memory poisoning, previously unguarded on the write path (config-scan only READS
# CLAUDE.md at the next SessionStart, a delayed warning).

set -euo pipefail
. "${BASH_SOURCE[0]%/*}/lib-timing.sh"

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
. "${BASH_SOURCE[0]%/*}/lib-deny.sh"; sc_read_input _INPUT

# Fast-path: skip the python fork unless the path looks memory-related. Persistent
# memory lives in MEMORY.md, **/memory/*.md, or .claude/supercharger-memory.md.
case "$_INPUT" in
  *MEMORY*|*memory*|*CLAUDE.md*|*AGENTS*|*GEMINI*|*cursorrules*|*.cursor/rules*|*clinerules*|*windsurfrules*|*copilot-instructions*|*.claude/*) ;;
  *) exit 0 ;;
esac

[ -r "${BASH_SOURCE[0]%/*}/memory-write-guard-detect.py" ] || { SC_ASK_KEEP=1 sc_decision ask "the memory-write detector file is missing, so this write was NOT checked." "reinstall Supercharger"; exit 0; }
RESULT=$(python3 "${BASH_SOURCE[0]%/*}/memory-write-guard-detect.py" <<<"$_INPUT" 2>/dev/null
) || RESULT=""
# ^ 2.21.1: fail open, never phantom-deny (2.17.3 class). 2>/dev/null hides
# stderr but the non-zero exit still trips set -e without this guard.

if [ -n "$RESULT" ]; then
  sc_decision deny "$RESULT"
  echo "[Supercharger] memory-write-guard: BLOCKED memory poisoning attempt" >&2
  # Per-session alert breadcrumb (mirrors prompt-injection-scanner)
  SCOPE_DIR="$SUPERCHARGER_STATE/scope"
  SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
  [ -z "$SID" ] && SID="default"
  mkdir -p "$SCOPE_DIR"
  echo "memory-poisoning" > "$SCOPE_DIR/.scan-alert-${SID}" 2>/dev/null || true
  exit 2
fi

exit 0
