#!/usr/bin/env bash
# Claude Supercharger — Scored Installation Health Check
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

HOOKS_DIR="$HOME/.claude/supercharger/hooks"
TOOLS_DIR="$HOME/.claude/supercharger/tools"
SETTINGS="$HOME/.claude/settings.json"
# Admin-managed settings files, colon-separated (managed-settings.md).
MANAGED_FILES="${SUPERCHARGER_MANAGED_SETTINGS:-/Library/Application Support/ClaudeCode/managed-settings.json:/etc/claude-code/managed-settings.json}"
SCORE=0
ISSUES=()

# Checkmark symbols
PASS="✓"
FAIL="✗"

score_hooks() {
  local pts=0
  local marks=""

  # settings.json exists and has hooks key
  if [ -f "$SETTINGS" ] && python3 -c "
import json, sys
with open(sys.argv[1]) as f: s = json.load(f)
sys.exit(0 if 'hooks' in s else 1)
" "$SETTINGS" 2>/dev/null; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("settings.json missing or has no hooks key")
  fi

  # At least 10 hooks registered
  local hook_count=0
  if [ -f "$SETTINGS" ]; then
    hook_count=$(python3 -c "
import json, sys
with open(sys.argv[1]) as f: s = json.load(f)
total = sum(len(v) for v in s.get('hooks', {}).values())
print(total)
" "$SETTINGS" 2>/dev/null || echo 0)
  fi
  if [ "$hook_count" -ge 10 ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("Fewer than 10 hooks registered (found ${hook_count})")
  fi

  # safety.sh is registered
  if [ -f "$SETTINGS" ] && grep -q "safety.sh" "$SETTINGS" 2>/dev/null; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("safety.sh not registered in settings.json")
  fi

  # git-safety.sh is registered
  if [ -f "$SETTINGS" ] && grep -q "git-safety.sh" "$SETTINGS" 2>/dev/null; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("git-safety.sh not registered in settings.json")
  fi

  SCORE=$((SCORE + pts))
  printf "  Hooks:     %2d/20  %s\n" "$pts" "$marks"
}

score_config() {
  local pts=0
  local marks=""

  if [ -f "$HOME/.claude/CLAUDE.md" ] && grep -q "Supercharger" "$HOME/.claude/CLAUDE.md" 2>/dev/null; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("$HOME/.claude/CLAUDE.md missing or does not contain 'Supercharger'")
  fi

  if [ -f "$HOME/.claude/rules/economy.md" ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("$HOME/.claude/rules/economy.md not found")
  fi

  if [ -f "$HOME/.claude/rules/supercharger.md" ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("$HOME/.claude/rules/supercharger.md not found")
  fi

  # At least 1 role file in ~/.claude/rules/
  local role_count=0
  for role in developer writer student data pm designer devops researcher; do
    [ -f "$HOME/.claude/rules/${role}.md" ] && role_count=$((role_count + 1))
  done
  if [ "$role_count" -ge 1 ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("No role files found in ~/.claude/rules/")
  fi

  SCORE=$((SCORE + pts))
  printf "  Config:    %2d/20  %s\n" "$pts" "$marks"
}

score_agents() {
  local pts=0
  local marks=""

  # agents/ exists and has .md files
  local agent_count=0
  if [ -d "$HOME/.claude/agents" ]; then
    agent_count=$(ls "$HOME/.claude/agents/"*.md 2>/dev/null | wc -l | tr -d ' ')
  fi
  if [ "$agent_count" -ge 1 ]; then
    pts=$((pts + 10)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("$HOME/.claude/agents/ missing or contains no .md files")
  fi

  # At least 5 agent files
  if [ "$agent_count" -ge 5 ]; then
    pts=$((pts + 10)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("Fewer than 5 agent files found (found ${agent_count})")
  fi

  SCORE=$((SCORE + pts))
  printf "  Agents:    %2d/20  %s\n" "$pts" "$marks"
}

score_tools() {
  local pts=0
  local marks=""

  if [ -d "$TOOLS_DIR" ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("$HOME/.claude/supercharger/tools/ directory not found")
  fi

  if [ -f "$TOOLS_DIR/economy-switch.sh" ] && [ -x "$TOOLS_DIR/economy-switch.sh" ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("economy-switch.sh not found or not executable in tools/")
  fi

  if [ -f "$TOOLS_DIR/update.sh" ] && [ -x "$TOOLS_DIR/update.sh" ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("update.sh not found or not executable in tools/")
  fi

  if [ -f "$HOME/.claude/supercharger/lib/utils.sh" ]; then
    pts=$((pts + 5)); marks="${marks}${PASS}"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("lib/utils.sh not deployed to ~/.claude/supercharger/lib/")
  fi

  SCORE=$((SCORE + pts))
  printf "  Tools:     %2d/20  %s\n" "$pts" "$marks"
}

score_security() {
  local pts=0
  local marks=""

  # Behavioural, not presence: a guard file can exist and be registered while its
  # matcher selects nothing. guard-canary runs each core guard through the command
  # settings.json registers and expects a deny/ask (5 pts per guard stopped).
  local canary="$TOOLS_DIR/guard-canary.sh" out line
  [ -f "$canary" ] || canary="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/guard-canary.sh"
  if [ -f "$canary" ]; then
    out=$(bash "$canary" --settings "$SETTINGS" 2>&1 || true)
    while IFS= read -r line; do
      case "$line" in
        *"$PASS"*) pts=$((pts + 5)); marks="${marks}${PASS}" ;;
        *"$FAIL"*" hook "*) marks="${marks}${FAIL}"; pts=$((pts > 5 ? pts - 5 : 0)); ISSUES+=("guard canary:${line#*"$FAIL"}") ;;
        *"$FAIL"*) marks="${marks}${FAIL}"; ISSUES+=("guard canary:${line#*"$FAIL"}") ;;
      esac
    done <<< "$out"
  else
    marks="${marks}${FAIL}"
    ISSUES+=("guard-canary.sh not found; core guards not checked")
  fi

  # The canary runs guards directly, so it stays green when Claude Code itself runs
  # no hooks: IS_DEMO set (anthropics/claude-code#92911) or disableAllHooks.
  local demo
  demo=$(jq -r '.env.IS_DEMO // empty' "$SETTINGS" 2>/dev/null || true)
  case "${IS_DEMO:-$demo}" in ''|0|false) ;; *)
    pts=0; marks="${marks}${FAIL}"
    ISSUES+=("IS_DEMO is set: Claude Code runs no hooks, so no guard is active. Unset it") ;;
  esac
  if [ "$(jq -r '.disableAllHooks // false' "$SETTINGS" 2>/dev/null)" = true ]; then
    pts=0; marks="${marks}${FAIL}"
    ISSUES+=("disableAllHooks is true in settings.json: no guard is active")
  fi
  # A project file outranks the user file, so a cloned repo can switch every hook off
  # in its folder. settings.local.json outranks both; the first file that sets it decides.
  local f v
  for f in "$PWD/.claude/settings.local.json" "$PWD/.claude/settings.json"; do
    v=$(jq -r 'if has("disableAllHooks") then .disableAllHooks else empty end' "$f" 2>/dev/null || true)
    [ -n "$v" ] || continue
    if [ "$v" = true ]; then
      pts=0; marks="${marks}${FAIL}"
      ISSUES+=("disableAllHooks is true in ${f#"$PWD/"}: no hook runs in this folder, yours included, so no guard is active here")
    fi
    break
  done
  # allowManagedHooksOnly is read only from managed settings (managed-settings.md); there it
  # blocks user, project and plugin hooks unless the admin force-enables the plugin.
  local mf
  local IFS_OLD="$IFS"; IFS=:
  for mf in $MANAGED_FILES; do
    IFS="$IFS_OLD"
    if [ "$(jq -r '.allowManagedHooksOnly // false' "$mf" 2>/dev/null)" = true ]; then
      pts=0; marks="${marks}${FAIL}"
      ISSUES+=("allowManagedHooksOnly is true in $mf: only admin-managed hooks run, so no Supercharger guard runs unless your admin force-enables the Supercharger plugin")
    fi
  done
  IFS="$IFS_OLD"

  SCORE=$((SCORE + pts))
  printf "  Security:  %2d/20  %s\n" "$pts" "$marks"
}

echo "Claude Supercharger Health Check"
echo "================================"
score_hooks
score_config
score_agents
score_tools
score_security
echo "  ─────────────────"
printf "  Total:     %d/100\n" "$SCORE"

# Opt-in Claude Code hardening (env-vars.md, settings-reference.md); not scored.
scrub="${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB:-$(jq -r '.env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB // empty' "$SETTINGS" 2>/dev/null || true)}"
bypass=$(jq -r '.permissions.disableBypassPermissionsMode // empty' "$SETTINGS" 2>/dev/null || true)
[ "$scrub" = 1 ] && scrub="on" || scrub="off (set CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 to strip credentials from commands Claude runs)"
[ "$bypass" = disable ] && bypass="blocked" || bypass="allowed (set permissions.disableBypassPermissionsMode to \"disable\" to block it)"
echo ""
echo "Hardening (optional):"
echo "  Subprocess credential scrub: $scrub"
echo "  Bypass-permissions mode:     $bypass"
# Read only from managed settings; it makes the admin's allowedMcpServers the only allowlist.
mcp="not enforced (an admin can set allowManagedMcpServersOnly with allowedMcpServers in managed settings)"
IFS=: read -r -a _mfs <<<"$MANAGED_FILES"
for _mf in "${_mfs[@]}"; do
  [ "$(jq -r '.allowManagedMcpServersOnly // false' "$_mf" 2>/dev/null)" = true ] && mcp="managed only ($_mf)"
done
echo "  MCP server allowlist:        $mcp"

if [ ${#ISSUES[@]} -gt 0 ]; then
  echo ""
  echo "Issues:"
  for issue in "${ISSUES[@]}"; do
    echo "  ${FAIL} ${issue}"
  done
fi
