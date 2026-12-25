#!/usr/bin/env bash
# Claude Supercharger — Capability Overview
# Shows everything Supercharger can do in one screen.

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
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

VERSION="4.5.3"
RULES_DIR="$HOME/.claude/rules"
SUPERCHARGER_DIR="$HOME/.claude/supercharger"
SETTINGS="$HOME/.claude/settings.json"

mark_active() { echo -e "${GREEN}●${NC}"; }
mark_off()    { echo -e "${DIM}○${NC}"; }

# ── Header ──────────────────────────────────────────────────────────────
echo -e "${CYAN}"
echo "╔═══════════════════════════════════════════╗"
echo "║    Claude Supercharger v${VERSION} — What's On   ║"
echo "╚═══════════════════════════════════════════╝"
echo -e "${NC}"

# Safe Mode detection (Claude Code v2.1.169+)
if [ "${CLAUDE_CODE_SAFE_MODE:-}" = "1" ]; then
  echo -e "${RED}${BOLD}⚠  CLAUDE_CODE_SAFE_MODE=1 — guardrails DISABLED in current session.${NC}"
  echo -e "${YELLOW}  Hooks, MCP, skills, and rules below are listed as INSTALLED but are not ACTIVE.${NC}"
  echo ""
fi

# ── 1. Your Setup ────────────────────────────────────────────────────────
echo -e "${BLUE}${BOLD}Your Setup${NC}"

# Active roles (files in rules/ excluding non-role files)
ACTIVE_ROLES=""
for role in developer writer student data pm designer devops researcher; do
  if [ -f "$RULES_DIR/${role}.md" ]; then
    LABEL="$(echo "${role:0:1}" | tr '[:lower:]' '[:upper:]')${role:1}"
    ACTIVE_ROLES="${ACTIVE_ROLES:+$ACTIVE_ROLES, }$LABEL"
  fi
done
if [ -n "$ACTIVE_ROLES" ]; then
  echo -e "  Roles:    ${GREEN}${ACTIVE_ROLES}${NC}"
else
  echo -e "  Roles:    ${YELLOW}none${NC}"
fi

# Economy tier — grep for "Active Tier:" in economy.md
ECONOMY_TIER="unknown"
if [ -f "$RULES_DIR/economy.md" ]; then
  DETECTED=$(grep -m1 "^### Active Tier:" "$RULES_DIR/economy.md" 2>/dev/null | sed 's/.*Active Tier: *//' | awk '{print $1}')
  [ -n "$DETECTED" ] && ECONOMY_TIER="$DETECTED"
fi
echo -e "  Economy:  ${GREEN}${ECONOMY_TIER}${NC}"

# Active persona profile
ACTIVE_PROFILE="$SUPERCHARGER_DIR/.active-profile"
if [ -f "$ACTIVE_PROFILE" ]; then
  echo -e "  Profile:  ${GREEN}$(cat "$ACTIVE_PROFILE")${NC}"
else
  echo -e "  Profile:  ${YELLOW}none${NC}"
fi

# Performance profile
PERF_PROFILE_FILE="$SUPERCHARGER_DIR/scope/.profile"
if [ -n "${SUPERCHARGER_PROFILE:-}" ]; then
  echo -e "  Perf:     ${GREEN}${SUPERCHARGER_PROFILE}${NC} ${DIM}(env var)${NC}"
elif [ -f "$PERF_PROFILE_FILE" ]; then
  echo -e "  Perf:     ${GREEN}$(cat "$PERF_PROFILE_FILE")${NC}"
else
  echo -e "  Perf:     ${DIM}standard (default)${NC}"
fi

# Project config
if [ -f ".supercharger.json" ]; then
  echo -e "  Project:  ${GREEN}.supercharger.json detected${NC}"
else
  echo -e "  Project:  ${DIM}no .supercharger.json in current dir${NC}"
fi

echo ""

# ── 2. Mid-Conversation Commands ─────────────────────────────────────────
echo -e "${BLUE}${BOLD}Mid-Conversation Commands${NC}"
echo -e "  ${DIM}Say these in any Claude Code chat:${NC}"
echo ""

echo -e "  ${BOLD}Role switching${NC} — changes active persona + rules"
for role in developer writer student data pm designer devops researcher; do
  LABEL="$(echo "${role:0:1}" | tr '[:lower:]' '[:upper:]')${role:1}"
  if [ -f "$RULES_DIR/${role}.md" ]; then
    echo -e "    $(mark_active) \"as ${role}\"  ${DIM}(active)${NC}"
  elif [ -f "$SUPERCHARGER_DIR/roles/${role}.md" ]; then
    echo -e "    $(mark_off) \"as ${role}\"  ${DIM}(available, not active)${NC}"
  fi
done

echo ""
echo -e "  ${BOLD}Economy switching${NC} — controls response verbosity"
for tier in standard lean minimal; do
  LABEL="$tier"
  if [ "$tier" = "$ECONOMY_TIER" ] || echo "$ECONOMY_TIER" | grep -qi "$tier"; then
    echo -e "    $(mark_active) \"eco ${tier}\"  ${DIM}(active)${NC}"
  else
    echo -e "    $(mark_off) \"eco ${tier}\""
  fi
done

echo ""
echo -e "  ${BOLD}Workflow commands${NC}"
echo -e "    ${CYAN}»${NC} \"session summary\"     — generate handoff block for next session"
echo -e "    ${CYAN}»${NC} \"interview me\"        — scored clarification mode, one Q at a time"
echo -e "    ${CYAN}»${NC} \"deep interview\"      — same, with deeper assumption surfacing"
echo -e "    ${CYAN}»${NC} /cd <dir>              — change working dir without breaking prompt cache (v2.1.169+)"

echo ""

# ── 3. Installed Hooks ───────────────────────────────────────────────────
# The curated list below is a featured subset — not the full hook roster.
# Compute the real registered count from settings.json so the user knows
# the difference between "headline hooks" and "everything actually wired up".
REGISTERED_COUNT=0
if [ -f "$SETTINGS" ]; then
  REGISTERED_COUNT=$(SETTINGS_PATH="$SETTINGS" python3 -c "
import json, os
with open(os.environ['SETTINGS_PATH']) as f:
    s = json.load(f)
n = 0
for entries in s.get('hooks', {}).values():
    for entry in entries:
        for h in entry.get('hooks', []):
            if '#supercharger' in (h.get('command','') + h.get('prompt','')):
                n += 1
print(n)
" 2>/dev/null || echo 0)
fi
echo -e "${BLUE}${BOLD}Featured Hooks${NC} ${DIM}(curated subset of ${REGISTERED_COUNT} registered)${NC}"
HOOKS_DIR="$SUPERCHARGER_DIR/hooks"

HOOK_DESCS="safety:Blocks dangerous commands before execution
notify:Sends webhook notification on task completion
git-safety:Warns on force-push and destructive git ops
quality-gate:Runs linter/tests and blocks commit if failing
enforce-pkg-manager:Prevents wrong package manager (e.g. npm in pnpm project)
audit-trail:Logs all file writes and deletions to .claude/audit/
project-config:Loads .supercharger.json overrides at session start
prompt-validator:Flags ambiguous or high-risk prompts before execution
compaction-backup:Saves context snapshot before /compact runs
scope-guard:Prevents writes outside declared scope during a session
update-check:Checks for Supercharger updates at session start
session-complete:Saves session summary on Stop event
detect-stack:Detects project language, framework, and package manager
reentry-detector:Catches system-echo loops (hook output pasted as input)
skill-poisoning-scanner:Scans skills for hidden shell commands and prompt injection"

if [ -d "$HOOKS_DIR" ]; then
  FOUND_HOOKS=0
  for hook in safety notify git-safety quality-gate enforce-pkg-manager audit-trail project-config scope-guard update-check prompt-validator compaction-backup session-complete reentry-detector skill-poisoning-scanner; do
    if [ -f "$HOOKS_DIR/${hook}.sh" ]; then
      DESC=$(echo "$HOOK_DESCS" | grep "^${hook}:" | cut -d: -f2-)
      if [ -f "$SETTINGS" ] && grep -q "${hook}.sh" "$SETTINGS" 2>/dev/null; then
        echo -e "  $(mark_active) ${BOLD}${hook}${NC} — ${DESC}"
        if [[ "$hook" == "notify" ]]; then
          NO_NOTIFY_FLAG="$SUPERCHARGER_DIR/.no-desktop-notify"
          if [ -f "$NO_NOTIFY_FLAG" ]; then
            echo -e "    ${DIM}↳ desktop popup: off  (bash tools/notify-toggle.sh on to re-enable)${NC}"
          else
            echo -e "    ${DIM}↳ desktop popup: on   (bash tools/notify-toggle.sh off to disable)${NC}"
          fi
        fi
      else
        echo -e "  $(mark_off) ${hook} — ${DESC} ${YELLOW}(installed, not active)${NC}"
      fi
      FOUND_HOOKS=$((FOUND_HOOKS + 1))
    fi
  done
  if [ "$FOUND_HOOKS" -eq 0 ]; then
    echo -e "  ${YELLOW}○${NC} No hooks installed — run ${BOLD}install.sh${NC} to add them"
  fi
else
  echo -e "  ${YELLOW}○${NC} Hooks directory not found — run ${BOLD}install.sh${NC}"
fi

echo ""

# ── 4. Available Tools ───────────────────────────────────────────────────
echo -e "${BLUE}${BOLD}Available Tools${NC}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TOOL_DESCS="cache-clear.sh:Clear typecheck and quality-gate hash caches (forces full re-check)
claude-check.sh:Health check — verify installation & config
compress-memory.sh:Compress markdown files to reduce input tokens (preserves code/URLs/structure)
economy-switch.sh:Permanently change economy tier (standard/lean/minimal)
export-preset.sh:Export current config as a .supercharger file for sharing
hook-new.sh:Scaffold a new hook with standard boilerplate
hook-toggle.sh:Enable or disable individual hooks without reinstalling
import-preset.sh:Apply a teammate's .supercharger preset file
mcp-setup.sh:Install and configure MCP servers (Brave, Notion, Sentry, Figma, Slack)
profile-switch.sh:Switch active persona profile
resume.sh:Restore session from a saved summary
supercharger.sh:This screen — capability overview
webhook-setup.sh:Configure Slack/Discord/Telegram notifications
hook-doctor.sh:Diagnose broken hook installs
release.sh:Automated release workflow (version bump, tag, push)"

for tool in cache-clear.sh claude-check.sh compress-memory.sh economy-switch.sh export-preset.sh hook-doctor.sh hook-new.sh hook-toggle.sh import-preset.sh mcp-setup.sh profile-switch.sh release.sh resume.sh supercharger.sh webhook-setup.sh; do
  if [ -f "$SCRIPT_DIR/${tool}" ]; then
    DESC=$(echo "$TOOL_DESCS" | grep "^${tool}:" | cut -d: -f2-)
    echo -e "  ${GREEN}✓${NC} ${BOLD}tools/${tool}${NC} — ${DESC}"
  fi
done

echo ""

# ── 5. Features Not In Use ───────────────────────────────────────────────
echo -e "${BLUE}${BOLD}Features You're Not Using${NC}"
NOT_USING=0

# Webhook
WEBHOOK_CFG="$SUPERCHARGER_DIR/webhook.json"
if [ ! -f "$WEBHOOK_CFG" ]; then
  echo -e "  ${YELLOW}○${NC} Webhook notifications — run ${BOLD}tools/webhook-setup.sh${NC}"
  NOT_USING=$((NOT_USING + 1))
else
  WEBHOOK_ENABLED=$(WEBHOOK_PATH="$WEBHOOK_CFG" python3 -c "
import json,os
try:
    with open(os.environ['WEBHOOK_PATH']) as f:
        c=json.load(f)
    print('yes' if c.get('enabled') else 'no')
except:
    print('no')
" 2>/dev/null)
  if [ "$WEBHOOK_ENABLED" != "yes" ]; then
    echo -e "  ${YELLOW}○${NC} Webhook notifications — configured but disabled"
    NOT_USING=$((NOT_USING + 1))
  fi
fi

# Profiles
if [ ! -f "$ACTIVE_PROFILE" ]; then
  echo -e "  ${YELLOW}○${NC} Profiles — run ${BOLD}tools/profile-switch.sh${NC} to activate one"
  NOT_USING=$((NOT_USING + 1))
fi

# Hooks not active
if [ -f "$SETTINGS" ] && [ -d "$HOOKS_DIR" ]; then
  for hook in safety notify git-safety quality-gate; do
    if [ -f "$HOOKS_DIR/${hook}.sh" ] && ! grep -q "${hook}.sh" "$SETTINGS" 2>/dev/null; then
      echo -e "  ${YELLOW}○${NC} Hook ${BOLD}${hook}${NC} — installed but not wired in settings.json"
      NOT_USING=$((NOT_USING + 1))
    fi
  done
fi

# Available roles not active
for role in developer writer student data pm designer devops researcher; do
  if [ -f "$SUPERCHARGER_DIR/roles/${role}.md" ] && [ ! -f "$RULES_DIR/${role}.md" ]; then
    echo -e "  ${YELLOW}○${NC} Role ${BOLD}${role}${NC} — available but not active (copy to ~/.claude/rules/)"
    NOT_USING=$((NOT_USING + 1))
  fi
done

# MCP servers
if [ -f "$SETTINGS" ]; then
  MCP_COUNT=$(SETTINGS_PATH="$SETTINGS" python3 -c "
import json,os
with open(os.environ['SETTINGS_PATH']) as f:
    s=json.load(f)
print(len(s.get('mcpServers',{})))
" 2>/dev/null || echo "0")
  if [ "$MCP_COUNT" -eq 0 ]; then
    echo -e "  ${YELLOW}○${NC} MCP servers — none configured (run ${BOLD}tools/mcp-setup.sh${NC})"
    NOT_USING=$((NOT_USING + 1))
  fi
fi

# Project config
if [ ! -f ".supercharger.json" ]; then
  echo -e "  ${YELLOW}○${NC} Project config — add ${BOLD}.supercharger.json${NC} for per-project overrides"
  NOT_USING=$((NOT_USING + 1))
fi

if [ "$NOT_USING" -eq 0 ]; then
  echo -e "  ${GREEN}✓${NC} You're using everything — nice."
fi

# ── Footer ───────────────────────────────────────────────────────────────
echo ""
echo -e "${CYAN}────────────────────────────────────────────${NC}"

# Inline update check (non-blocking, best-effort)
REMOTE_VERSION=$(python3 -c "
import urllib.request, json, base64
try:
    url = 'https://api.github.com/repos/smrafiz/claude-supercharger/contents/lib/utils.sh'
    req = urllib.request.Request(url, headers={'User-Agent': 'claude-supercharger'})
    with urllib.request.urlopen(req, timeout=3) as r:
        data = json.load(r)
    content = base64.b64decode(data['content']).decode()
    for line in content.splitlines():
        if line.startswith('VERSION='):
            print(line.split('=')[1].strip('\"'))
            break
except Exception:
    print('')
" 2>/dev/null)

# Newer, not merely different — a string test announced downgrades too.
# sc_version_newer, defined here rather than assumed: this script does not source
# lib/utils.sh, and calling an undefined function inside `if !` silently makes the
# condition true — which is how update.sh came to HIDE a real update while
# reporting "up to date". Same numeric comparison as lib/utils.sh; the parity test
# keeps the copies honest.
if ! command -v sc_version_newer >/dev/null 2>&1; then
  sc_version_newer() {
    [ "$1" = "$2" ] && return 1
    local _a="$1" _b="$2" _x _y
    while [ -n "$_a$_b" ]; do
      _x="${_a%%.*}"; _y="${_b%%.*}"
      case "$_x" in ''|*[!0-9]*) _x=0 ;; esac
      case "$_y" in ''|*[!0-9]*) _y=0 ;; esac
      [ "$_x" -gt "$_y" ] && return 0
      [ "$_x" -lt "$_y" ] && return 1
      case "$_a" in *.*) _a="${_a#*.}" ;; *) _a="" ;; esac
      case "$_b" in *.*) _b="${_b#*.}" ;; *) _b="" ;; esac
    done
    return 1
  }
fi

if [ -n "$REMOTE_VERSION" ] && sc_version_newer "$REMOTE_VERSION" "$VERSION"; then
  echo -e "${YELLOW}  Update available: v${VERSION} → v${REMOTE_VERSION}${NC}"
  echo -e "${DIM}  Run: bash ~/.claude/supercharger/tools/update.sh${NC}"
  echo ""
fi

echo -e "${DIM}Health check: tools/claude-check.sh  |  v${VERSION}${NC}"
