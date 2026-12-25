#!/usr/bin/env bash
# Claude Supercharger — MCP Profile Switcher
# Usage: bash tools/mcp-profile.sh [light|dev|research|full]
# Profiles:
#   light    — context7 only (~300 tokens)
#   dev      — light + playwright + github + magic-ui
#   research — light + deepwiki (remote, no key)
#   full     — everything (~3,500 tokens)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
: "${PYTHONIOENCODING:=utf-8}"; : "${PYTHONUTF8:=1}"; export PYTHONIOENCODING PYTHONUTF8
# Isolated python3. Run through a symlink there is no ../hooks: use the installed library.
if [ -f "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh" ]; then . "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh"
elif [ -f "$HOME/.claude/supercharger/hooks/lib-paths.sh" ]; then . "$HOME/.claude/supercharger/hooks/lib-paths.sh"; fi

source "$REPO_DIR/lib/utils.sh"
source "$REPO_DIR/lib/mcp.sh"

PROFILE="${1:-}"

if [ -z "$PROFILE" ]; then
  echo "Usage: mcp-profile.sh [light|dev|research|full]"
  echo ""
  echo "  light    — context7 only (~300 tokens of tool schemas)"
  echo "  dev      — light + playwright + github + magic-ui"
  echo "  research — light + deepwiki (ask about any public GitHub repo)"
  echo "  full     — everything"
  echo ""
  _CUR=""
  while IFS= read -r _sd; do
    if [ -f "$_sd/.mcp-profile" ]; then _CUR="$(cat "$_sd/.mcp-profile")"; break; fi
  done <<EOF
$(sc_scope_dirs)
EOF
  echo "Current profile: ${_CUR:-light (default)}"
  exit 0
fi

case "$PROFILE" in
  light|dev|research|full) ;;
  *) echo "Unknown profile: $PROFILE. Use: light | dev | research | full"; exit 1 ;;
esac

# Read installed roles from stamp
INSTALLED_ROLES="developer"
ROLES_STAMP="$HOME/.claude/supercharger/.roles"
if [ -f "$ROLES_STAMP" ]; then
  INSTALLED_ROLES=$(cat "$ROLES_STAMP" | tr -d '[:space:]')
fi

# Map profile to internal args
# lib/mcp.sh gives dev and full their Playwright, GitHub and Magic UI for any role.
ROLES="$INSTALLED_ROLES"
INTERNAL_PROFILE="$PROFILE"

echo "Switching to MCP profile: $PROFILE..."

if merge_mcp_into_settings "$ROLES" "$INTERNAL_PROFILE"; then
  COUNT=$(count_mcp_servers "$ROLES" "$INTERNAL_PROFILE")
  # Stamp the profile in EVERY scope dir a hook reads (classic + plugin).
  while IFS= read -r _sd; do
    [ -n "$_sd" ] || continue; mkdir -p "$_sd" 2>/dev/null || true
    echo "$PROFILE" > "$_sd/.mcp-profile" 2>/dev/null || true
  done <<EOF
$(sc_scope_dirs)
EOF
  echo "Done. $COUNT MCP server(s) configured. Restart Claude Code to apply."
else
  echo "Error: failed to write MCP config."
  exit 1
fi
