#!/usr/bin/env bash
set -euo pipefail
: "${PYTHONIOENCODING:=utf-8}"; : "${PYTHONUTF8:=1}"; export PYTHONIOENCODING PYTHONUTF8
umask 077

# Resolve source directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ -f "$SCRIPT_DIR/hooks/lib-paths.sh" ]; then . "$SCRIPT_DIR/hooks/lib-paths.sh"; fi   # isolated python3

# Source modules
source "$SCRIPT_DIR/lib/utils.sh"
source "$SCRIPT_DIR/lib/hooks.sh"
source "$SCRIPT_DIR/lib/mcp.sh"

echo -e "${CYAN}"
echo "╔═══════════════════════════════════════════╗"
echo "║  Claude Supercharger v${VERSION} Uninstaller   ║"
echo "╚═══════════════════════════════════════════╝"
echo -e "${NC}"

echo -e "${CYAN}  Just want to pause Supercharger — not remove it?${NC}"
echo -e "  Run ${BOLD}/sc off${NC} instead: it switches to plain default Claude Code (guards, memory,"
echo -e "  economy, statusline all off), and ${BOLD}/sc on${NC} restores everything. Nothing to reinstall."
echo

read -rp "Still want to fully uninstall Claude Supercharger? (y/N): " -n 1
echo
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
  echo -e "${BLUE}Uninstall cancelled.${NC}"
  exit 0
fi

# Find most recent backup
BACKUP_DIR=""
if [ -d "$HOME/.claude/backups" ]; then
  for d in "$HOME/.claude/backups"/*/; do
    [ -d "$d" ] && BACKUP_DIR="$d"
  done
fi

RESTORE="false"
if [ -n "$BACKUP_DIR" ]; then
  echo -e "${BLUE}Found backup: $BACKUP_DIR${NC}"
  read -rp "Restore from this backup? (Y/n): " -n 1
  echo
  if [[ ! $REPLY =~ ^[Nn]$ ]]; then
    RESTORE="true"
  fi
fi

echo ""
echo -e "${BLUE}Removing Supercharger...${NC}"

# Remove hooks from settings.json (uses lib/hooks.sh)
if [ -f "$HOME/.claude/settings.json" ]; then
  remove_supercharger_hooks 2>/dev/null && echo -e "  ${GREEN}✓${NC} Hooks removed from settings.json"
  # Drop the Concise output style only if the minimal tier set it.
  source "$SCRIPT_DIR/hooks/lib-output-style.sh" 2>/dev/null && sync_output_style standard
fi

# Remove MCP servers from both config files (uses lib/mcp.sh)
remove_supercharger_mcp 2>/dev/null && echo -e "  ${GREEN}✓${NC} MCP servers removed"

# Remove Supercharger block from CLAUDE.md
# The block ends at its end marker (or, for blocks written before there was one,
# at its last template line), so content another tool appended after it stays.
# tools/claude_md_block.py does the work. No python: leave the file alone rather
# than fall back to "delete to EOF", which is the bug the end marker fixes.
if [ -f "$HOME/.claude/CLAUDE.md" ] && grep -qE "^# --- Claude Supercharger|^# Claude Supercharger v" "$HOME/.claude/CLAUDE.md" 2>/dev/null; then
  detect_platform || true
  if [ -f "$SCRIPT_DIR/hooks/lib-paths.sh" ]; then . "$SCRIPT_DIR/hooks/lib-paths.sh"; fi   # again: python3 may only exist now
  if command -v python3 >/dev/null 2>&1 \
     && python3 "$SCRIPT_DIR/tools/claude_md_block.py" remove "$HOME/.claude/CLAUDE.md"; then
    # A block under an unclosed code fence is not found, so check what is left.
    if grep -q "^# --- Claude Supercharger" "$HOME/.claude/CLAUDE.md" 2>/dev/null; then
      echo -e "  ${YELLOW}⚠${NC} A Supercharger section, or a line that looks like one, is still in ~/.claude/CLAUDE.md; delete it by hand if it isn't your own text"
    else
      echo -e "  ${GREEN}✓${NC} Supercharger block removed from CLAUDE.md"
    fi
  else
    echo -e "  ${YELLOW}⚠${NC} Could not remove the Supercharger block from CLAUDE.md (needs python3); delete it by hand"
  fi
fi

# Remove Supercharger rule files
for f in supercharger.md guardrails.md economy.md developer.md writer.md student.md data.md pm.md designer.md devops.md researcher.md anti-patterns.md anti-patterns.yml; do
  rm -f "$HOME/.claude/rules/$f"
done
echo -e "  ${GREEN}✓${NC} Rule files removed"

# Remove shared assets (current and legacy paths)
rm -f "$HOME/.claude/shared/anti-patterns.yml"
rm -f "$HOME/.claude/shared/guardrails-template.yml"
rmdir "$HOME/.claude/shared" 2>/dev/null || true
echo -e "  ${GREEN}✓${NC} Shared assets removed"

# Remove hook scripts, roles, economy tiers, and summaries
rm -rf "$HOME/.claude/supercharger"
echo -e "  ${GREEN}✓${NC} Hook scripts, roles, economy tiers, and summaries removed"

# Remove agents installed by Supercharger (only known ones — preserve user-added agents)
for agent in code-helper debugger writer reviewer researcher planner data-analyst general architect; do
  rm -f "$HOME/.claude/agents/$agent.md"
done
rmdir "$HOME/.claude/agents" 2>/dev/null || true
echo -e "  ${GREEN}✓${NC} Agents removed"

# Remove commands installed by Supercharger
for cmd_file in "$SCRIPT_DIR/configs/commands/"*.md; do
  cmd=$(basename "$cmd_file" .md)
  rm -f "$HOME/.claude/commands/$cmd.md"
done
# Pre-4.3.0 names, redirect stubs, dropped commands — only unmodified copies of ours.
python3 "$SCRIPT_DIR/tools/commands-migrate.py" uninstall "$HOME/.claude/commands" "$SCRIPT_DIR" 2>/dev/null || true
rmdir "$HOME/.claude/commands" 2>/dev/null || true
echo -e "  ${GREEN}✓${NC} Commands removed"
# 4.3.0 macOS notifier app (built by install.sh). Ours by bundle id, never a lookalike.
_scn="$HOME/Applications/Claude Supercharger.app"
if [ -f "$_scn/Contents/Info.plist" ] && grep -q 'dev.supercharger.notifier' "$_scn/Contents/Info.plist" 2>/dev/null; then
  rm -rf "$_scn" && echo -e "  ${GREEN}✓${NC} Notifier app removed"
fi

# Remove claude-check
rm -f "$HOME/.claude/claude-check.sh"

# Restore backup if requested
if [[ "$RESTORE" == "true" ]]; then
  echo ""
  cp "${BACKUP_DIR}"*.md "$HOME/.claude/" 2>/dev/null || true
  if [ -d "${BACKUP_DIR}rules" ]; then
    cp -r "${BACKUP_DIR}rules" "$HOME/.claude/" 2>/dev/null || true
  fi
  if [ -d "${BACKUP_DIR}shared" ]; then
    cp -r "${BACKUP_DIR}shared" "$HOME/.claude/" 2>/dev/null || true
  fi
  if [ -f "${BACKUP_DIR}settings.json" ]; then
    cp "${BACKUP_DIR}settings.json" "$HOME/.claude/" 2>/dev/null || true
    # The backup was taken at install time and carries our hooks/statusLine/MCP: strip again.
    remove_supercharger_hooks >/dev/null 2>&1 || true
    remove_supercharger_mcp >/dev/null 2>&1 || true
  fi
  echo -e "  ${GREEN}✓${NC} Backup restored"
fi

echo ""
echo -e "${GREEN}Uninstall complete.${NC}"
echo -e "${YELLOW}Note: Backup preserved at ${BACKUP_DIR:-'(no backup)'}${NC}"
echo ""
