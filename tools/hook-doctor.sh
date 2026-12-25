#!/usr/bin/env bash
# Claude Supercharger — Hook Doctor
# Diagnoses broken hook installations by inspecting settings.json
# and validating each registered hook script.
#
# Usage: bash tools/hook-doctor.sh [--quiet]
#   --quiet   Exit 1 if any issues found, no output (for CI)

set -euo pipefail

# Windows python defaults stdout to the ANSI codepage (cp1252) and raises
# UnicodeEncodeError on the box-drawing and arrow characters this tool prints,
# losing ALL of its output. Hooks get this from hooks/lib-paths.sh; tools do not
# reach that file, so they set it themselves. `:=` honours an explicit setting.
: "${PYTHONIOENCODING:=utf-8}"
: "${PYTHONUTF8:=1}"
export PYTHONIOENCODING PYTHONUTF8
# Isolated python3. Run through a symlink there is no ../hooks: use the installed library.
if [ -f "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh" ]; then . "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh"
elif [ -f "$HOME/.claude/supercharger/hooks/lib-paths.sh" ]; then . "$HOME/.claude/supercharger/hooks/lib-paths.sh"; fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

QUIET=false
[ "${1:-}" = "--quiet" ] && QUIET=true

SETTINGS="$HOME/.claude/settings.json"
ISSUES=0
CHECKED=0

print_header() {
  $QUIET && return
  echo -e "${CYAN}${BOLD}"
  echo "╔═══════════════════════════════════╗"
  echo "║   Claude Supercharger Hook Doctor  ║"
  echo "╚═══════════════════════════════════╝"
  echo -e "${NC}"
}

ok()   { $QUIET || echo -e "  ${GREEN}✓${NC}  $1"; }
warn() { $QUIET || echo -e "  ${YELLOW}⚠${NC}  $1"; ISSUES=$((ISSUES + 1)); }
fail() { $QUIET || echo -e "  ${RED}✗${NC}  $1"; ISSUES=$((ISSUES + 1)); }
info() { $QUIET || echo -e "  ${DIM}→${NC}  $1"; }

# ── Pre-flight ────────────────────────────────────────────────────────────────
print_header

if [ ! -f "$SETTINGS" ]; then
  fail "settings.json not found at $SETTINGS — Supercharger may not be installed"
  exit 1
fi

HOOK_COUNT=$(python3 -c "
import json, sys
with open(sys.argv[1]) as f:
    s = json.load(f)
hooks = s.get('hooks', {})
count = sum(1 for event in hooks.values() for entry in event
            for h in entry.get('hooks', [])
            if '#supercharger' in h.get('command', '') or '#supercharger' in h.get('prompt', ''))
print(count)
" "$SETTINGS" 2>/dev/null || echo "0")

$QUIET || echo -e "${BOLD}Checking $HOOK_COUNT registered supercharger hooks...${NC}"
$QUIET || echo ""

if [ "$HOOK_COUNT" -eq 0 ]; then
  fail "No supercharger hooks found in settings.json — run install.sh"
  exit 1
fi

# ── Extract and check each hook command ──────────────────────────────────────
_HOOK_ISSUE_FILE=$(mktemp)

python3 -c "
import json, sys

with open(sys.argv[1]) as f:
    s = json.load(f)

hooks = s.get('hooks', {})
for event, entries in hooks.items():
    for entry in entries:
        for h in entry.get('hooks', []):
            cmd = h.get('command', '')
            if '#supercharger' not in cmd:
                continue
            script_and_args = cmd.replace(' #supercharger', '').strip()
            script = script_and_args.split()[0]
            print(f'{event}|{script}')
" "$SETTINGS" 2>/dev/null | tr -d '\r' | sort -u | while IFS='|' read -r event script; do
  CHECKED=$((CHECKED + 1))
  NAME=$(basename "$script")

  if [ ! -e "$script" ]; then
    fail "MISSING: $NAME ($event) — expected at $script"
    echo "issue" >> "$_HOOK_ISSUE_FILE"
    continue
  fi

  if [ ! -f "$script" ]; then
    fail "NOT A FILE: $NAME ($event) — $script"
    echo "issue" >> "$_HOOK_ISSUE_FILE"
    continue
  fi

  # NTFS carries no executable bit, and Claude Code invokes every hook as
  # `bash <script>` regardless — so -x means nothing on Git Bash. Unguarded it
  # warned for EVERY registered hook, which pushed ISSUES above zero and made
  # the doctor exit 1 on a perfectly healthy Windows install. The `continue`
  # then skipped the shebang check for all of them too, so the one check that
  # IS meaningful there never ran.
  case "$OSTYPE" in
    msys*|cygwin*|win32*) : ;;
    *)
      if [ ! -x "$script" ]; then
        warn "NOT EXECUTABLE: $NAME ($event) — run: chmod +x $script"
        echo "issue" >> "$_HOOK_ISSUE_FILE"
        continue
      fi
      ;;
  esac

  SHEBANG=$(head -1 "$script" 2>/dev/null || echo "")
  if ! printf '%s\n' "$SHEBANG" | grep -qE '^#!.*(bash|sh|python|python3)'; then
    warn "BAD SHEBANG: $NAME — got: $SHEBANG"
    echo "issue" >> "$_HOOK_ISSUE_FILE"
    continue
  fi

  ok "$NAME ($event)"
done

ISSUES=$((ISSUES + $(wc -l < "$_HOOK_ISSUE_FILE" 2>/dev/null || echo 0)))
rm -f "$_HOOK_ISSUE_FILE"

# ── Supercharger directory check ──────────────────────────────────────────────
$QUIET || echo ""
$QUIET || echo -e "${BOLD}Checking installation directories...${NC}"
$QUIET || echo ""

SC_DIR="$HOME/.claude/supercharger"
HOOKS_DIR="$SC_DIR/hooks"
TOOLS_DIR="$SC_DIR/tools"
LIB_DIR="$SC_DIR/lib"

for dir in "$SC_DIR" "$HOOKS_DIR" "$TOOLS_DIR" "$LIB_DIR"; do
  if [ -d "$dir" ]; then
    COUNT=$(find "$dir" -maxdepth 1 -name "*.sh" 2>/dev/null | wc -l | tr -d ' ')
    ok "$(basename "$dir")/ ($COUNT scripts)"
  else
    fail "MISSING directory: $dir"
  fi
done

# ── Stale pending gate files ──────────────────────────────────────────────────
SCOPE_DIR="$SC_DIR/scope"
if [ -d "$SCOPE_DIR" ]; then
  STALE_COUNT=0
  NOW=$(date -u +%s 2>/dev/null || echo "0")
  for pf in "$SCOPE_DIR"/.gate-pending-*; do
    [ -f "$pf" ] || continue
    FILE_TS=$(tail -1 "$pf" 2>/dev/null || echo "0")
    AGE=$(( NOW - FILE_TS ))
    if [ "$AGE" -gt 3600 ]; then
      STALE_COUNT=$((STALE_COUNT + 1))
    fi
  done
  if [ "$STALE_COUNT" -gt 0 ]; then
    warn "$STALE_COUNT stale approval-gate pending file(s) — will auto-clear on next hook run"
  else
    ok "No stale approval-gate pending files"
  fi
fi

# ── Summary ───────────────────────────────────────────────────────────────────
$QUIET || echo ""
if [ "$ISSUES" -eq 0 ]; then
  $QUIET || echo -e "${GREEN}${BOLD}All hooks look healthy.${NC}"
else
  $QUIET || echo -e "${RED}${BOLD}$ISSUES issue(s) found.${NC} Run install.sh to repair."
  exit 1
fi
