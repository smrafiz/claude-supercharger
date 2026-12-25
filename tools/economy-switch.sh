#!/usr/bin/env bash
# Claude Supercharger — Economy Tier Switcher
# Switch the active token-economy tier (standard | lean | minimal).
set -euo pipefail

# Windows python defaults stdout to the ANSI codepage (cp1252) and raises
# UnicodeEncodeError on the box-drawing and arrow characters this tool prints,
# losing ALL of its output. Hooks get this from hooks/lib-paths.sh; tools do not
# reach that file, so they set it themselves. `:=` honours an explicit setting.
: "${PYTHONIOENCODING:=utf-8}"
: "${PYTHONUTF8:=1}"
export PYTHONIOENCODING PYTHONUTF8

# Resolve source directory (tools/ → repo root)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
# Resolved before lib-paths.sh, which would take it from CLAUDE_PLUGIN_DATA.
SCOPE_DIR="${SUPERCHARGER_STATE:-$HOME/.claude/supercharger}/scope"
# Isolated python3. Run through a symlink there is no ../hooks: use the installed library.
if [ -f "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh" ]; then . "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh"
elif [ -f "$HOME/.claude/supercharger/hooks/lib-paths.sh" ]; then . "$HOME/.claude/supercharger/hooks/lib-paths.sh"; fi

source "$REPO_DIR/lib/utils.sh"
source "$REPO_DIR/lib/economy.sh"

ECONOMY_FILE="$HOME/.claude/rules/economy.md"
ECONOMY_DIR="$HOME/.claude/supercharger/economy"
ROLES_DIR="$HOME/.claude/rules"

show_usage() {
  echo "Usage: economy-switch.sh [standard|lean|minimal]"
  echo ""
  echo "Switches the active token economy tier."
  echo "Takes effect on next Claude Code session."
  exit 0
}

# Get currently active roles from rules/
get_active_roles() {
  local roles=""
  for role in developer writer student data pm designer devops researcher; do
    if [ -f "$ROLES_DIR/${role}.md" ]; then
      if [ -n "$roles" ]; then
        roles="$roles,$role"
      else
        roles="$role"
      fi
    fi
  done
  echo "$roles"
}

# --- Main ---
if [ $# -eq 0 ] || [[ "$1" == "--help" ]]; then
  show_usage
fi

TIER=$(echo "$1" | tr '[:upper:]' '[:lower:]')

# Validate tier name
if [[ "$TIER" != "standard" && "$TIER" != "lean" && "$TIER" != "minimal" ]]; then
  error "Unknown tier: $TIER"
  echo "  Valid tiers: standard, lean, minimal"
  exit 1
fi

# Check economy.md exists
if [ ! -f "$ECONOMY_FILE" ]; then
  error "economy.md not found at $ECONOMY_FILE"
  echo "  Run install.sh first."
  exit 1
fi

# Check tier template exists (pre-check on requested tier)
TIER_FILE="$ECONOMY_DIR/${TIER}.md"
if [ ! -f "$TIER_FILE" ]; then
  error "Tier template not found: $TIER_FILE"
  echo "  Re-run install.sh to restore economy files."
  exit 1
fi

# Validate against active roles
ACTIVE_ROLES=$(get_active_roles)
if [ -n "$ACTIVE_ROLES" ]; then
  VALIDATED_TIER=$(validate_tier_for_roles "$TIER" "$ACTIVE_ROLES")
else
  VALIDATED_TIER="$TIER"
fi

# Read new tier content (use validated tier, not original)
TIER_FILE="$ECONOMY_DIR/${VALIDATED_TIER}.md"
if [ ! -f "$TIER_FILE" ]; then
  error "Tier template not found: $TIER_FILE"
  exit 1
fi
NEW_TIER_CONTENT=$(cat "$TIER_FILE")

# Replace active tier block in economy.md
ECONOMY_FILE_PATH="$ECONOMY_FILE" NEW_CONTENT="$NEW_TIER_CONTENT" python3 -c "
import re, os

with open(os.environ['ECONOMY_FILE_PATH'], 'r') as f:
    content = f.read()

pattern = r'### Active Tier:.*?(?=\n## |\Z)'
replacement = os.environ['NEW_CONTENT'].strip()

result = re.sub(pattern, replacement, content, count=1, flags=re.DOTALL)

with open(os.environ['ECONOMY_FILE_PATH'], 'w') as f:
    f.write(result)
"

# v4.1.9: write the scope file too. This tool rewrote the Active Tier block in
# economy.md and nothing else, while every HOOK resolves the tier from
# scope/.economy-tier and only falls back to parsing economy.md when that file
# is missing. install.sh:595 always creates it, so the fallback never ran and
# this tool's switch was invisible to economy-reinforce and adaptive-economy:
# the rules text said one tier, the reinforcement injected another.
#
# One owner: scope/.economy-tier is what the hooks read, so every writer updates
# it. The other writers are install.sh:595, adaptive-economy.sh:131 and the
# "eco <tier>" phrase in economy-reinforce.sh.
mkdir -p "$SCOPE_DIR" 2>/dev/null || true
printf '%s\n' "$VALIDATED_TIER" > "$SCOPE_DIR/.economy-tier"

# Minimal also sets the Concise output style when none is set; leaving minimal
# removes it only if Supercharger set it. hooks/lib-output-style.sh.
source "$REPO_DIR/hooks/lib-output-style.sh"
sync_output_style "$VALIDATED_TIER"

success "Economy tier switched to $(capitalize "$VALIDATED_TIER")"
info "Active now for hooks; the rules text in economy.md applies next session."
