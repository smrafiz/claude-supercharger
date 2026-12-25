#!/usr/bin/env bash
# Claude Supercharger — Hook Toggle Tool
# Usage: bash tools/hook-toggle.sh <hook-name> <on|off>
# Temporarily enable/disable a supercharger hook without editing JSON.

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

# v2.26.23: honour an explicit override so this can be exercised without touching live
# config. It was hardcoded to $HOME, and SUPERCHARGER_STATE does NOT redirect it — a
# probe run with an isolated state dir silently commented safety.sh, git-safety.sh and
# subagent-safety.sh out of the developer's real settings.json. A tool that mutates user
# config needs a testable seam, or it gets tested on the user.
SETTINGS_FILE="${SUPERCHARGER_SETTINGS_FILE:-$HOME/.claude/settings.json}"
SUPERCHARGER_TAG="#supercharger"

# Disabling these removes the security floor rather than tuning noise. Still permitted —
# a guard that misfires must have an escape hatch — but it is announced, and
# harness-tamper-guard raises a confirm the agent cannot pass unseen.
_SC_SECURITY_HOOKS="safety git-safety subagent-safety path-guard harness-tamper-guard env-file-guard code-security-scanner commit-secret-guard commit-guard prompt-injection-scanner bash-injection-scanner output-secrets-scanner mcp-egress-guard readonly-guard critical-infra-guard memory-write-guard notebook-exec-guard cloud-cli-destructive-guard bulk-exfil-guard"

usage() {
  echo "Usage: hook-toggle.sh <hook-name> <on|off>"
  echo ""
  echo "Available hooks:"
  echo "  safety, git-safety, notify, quality-gate, enforce-pkg-manager,"
  echo "  audit-trail, prompt-validator, compaction-backup, project-config,"
  echo "  scope-guard, update-check, session-complete"
  echo ""
  echo "Examples:"
  echo "  hook-toggle.sh prompt-validator off   # Disable prompt validator"
  echo "  hook-toggle.sh prompt-validator on    # Re-enable it"
  echo "  hook-toggle.sh                        # Show status of all hooks"
  exit 1
}

# Show status if no args
if [ $# -eq 0 ]; then
  if [ ! -f "$SETTINGS_FILE" ]; then
    echo "No settings.json found."
    exit 0
  fi
  echo "Hook Status:"
  SETTINGS_FILE="$SETTINGS_FILE" SUPERCHARGER_TAG="$SUPERCHARGER_TAG" python3 -c "
import json, os
with open(os.environ['SETTINGS_FILE']) as f:
    s = json.load(f)
hooks = s.get('hooks', {})
tag = os.environ['SUPERCHARGER_TAG']
for event, entries in sorted(hooks.items()):
    for entry in entries:
        for h in entry.get('hooks', []):
            cmd = h.get('command', '')
            if tag in cmd:
                name = cmd.split('/')[-1].split('.sh')[0].split(' ')[0]
                disabled = cmd.startswith('# ')
                status = 'OFF' if disabled else 'ON'
                symbol = '○' if disabled else '●'
                print(f'  {symbol} {name:25s} [{event}] {status}')
" 2>/dev/null
  exit 0
fi

if [ $# -ne 2 ]; then
  usage
fi

HOOK_NAME="$1"
ACTION="$2"

# Validate hook name
if [[ ! "$HOOK_NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
  echo "Error: Invalid hook name. Use only letters, numbers, hyphens, underscores."
  exit 1
fi

if [[ "$ACTION" != "on" && "$ACTION" != "off" ]]; then
  usage
fi

if [ ! -f "$SETTINGS_FILE" ]; then
  echo "Error: $SETTINGS_FILE not found. Run install.sh first."
  exit 1
fi

# Warn loudly when the target is a security guard. The confirm in harness-tamper-guard
# covers the AGENT invoking this; this covers a human doing it directly in a terminal,
# where no hook is involved at all.
case " $_SC_SECURITY_HOOKS " in
  *" $HOOK_NAME "*)
    if [ "$ACTION" = "off" ]; then
      echo "WARNING: $HOOK_NAME is a security guard." >&2
      echo "  Disabling it removes that protection for EVERY session until re-enabled." >&2
      echo "  Narrower alternatives: disableSecurityCategories, or customPatterns to add" >&2
      echo "  your own rules, in .supercharger.json." >&2
      echo "" >&2
    fi
    ;;
esac

SETTINGS_FILE="$SETTINGS_FILE" HOOK_NAME="$HOOK_NAME" ACTION="$ACTION" SUPERCHARGER_TAG="$SUPERCHARGER_TAG" python3 -c "
import json, sys, os

hook_name = os.environ['HOOK_NAME']
action = os.environ['ACTION']
tag = os.environ['SUPERCHARGER_TAG']
settings_file = os.environ['SETTINGS_FILE']

with open(settings_file) as f:
    settings = json.load(f)

found = False
hooks = settings.get('hooks', {})
for event, entries in hooks.items():
    for entry in entries:
        for h in entry.get('hooks', []):
            cmd = h.get('command', '')
            if tag in cmd and hook_name in cmd:
                found = True
                if action == 'off' and not cmd.startswith('# '):
                    h['command'] = '# ' + cmd
                    print(f'Disabled: {hook_name} ({event})')
                elif action == 'on' and cmd.startswith('# '):
                    h['command'] = cmd[2:]
                    print(f'Enabled: {hook_name} ({event})')
                elif action == 'on' and not cmd.startswith('# '):
                    print(f'Already enabled: {hook_name}')
                elif action == 'off' and cmd.startswith('# '):
                    print(f'Already disabled: {hook_name}')

if not found:
    print(f'Hook not found: {hook_name}', file=sys.stderr)
    sys.exit(1)

with open(settings_file, 'w') as f:
    json.dump(settings, f, indent=2)
" 2>&1

TOGGLE_RC=$?

# Override-feedback loop: track repeated disables, suggest project-level exception.
if [ "$TOGGLE_RC" -eq 0 ] && [ "$ACTION" = "off" ]; then
  SCOPE_DIR="$HOME/.claude/supercharger/scope"
  HISTORY="$SCOPE_DIR/.toggle-history"
  mkdir -p "$SCOPE_DIR" 2>/dev/null || true
  printf '%s|off|%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$HOOK_NAME" >> "$HISTORY"
  # Trim to last 200 entries
  if [ -f "$HISTORY" ]; then
    LINES=$(wc -l < "$HISTORY" | tr -d ' ')
    if [ "$LINES" -gt 200 ]; then
      tail -n 200 "$HISTORY" > "$HISTORY.$$.tmp" && mv "$HISTORY.$$.tmp" "$HISTORY"
    fi
  fi
  COUNT=$(HISTORY="$HISTORY" HOOK_NAME="$HOOK_NAME" python3 -c "
import os, datetime
path = os.environ['HISTORY']
hook = os.environ['HOOK_NAME']
cutoff = datetime.datetime.utcnow() - datetime.timedelta(days=7)
count = 0
try:
    with open(path) as f:
        for line in f:
            parts = line.strip().split('|')
            if len(parts) < 3: continue
            ts, action, name = parts[0], parts[1], parts[2]
            if action != 'off' or name != hook: continue
            try:
                t = datetime.datetime.strptime(ts, '%Y-%m-%dT%H:%M:%SZ')
            except Exception:
                continue
            if t >= cutoff:
                count += 1
except FileNotFoundError:
    pass
print(count)
" 2>/dev/null)
  if [ -n "$COUNT" ] && [ "$COUNT" -ge 3 ]; then
    printf '\n  ⚠ You have disabled %s %s times in the last 7 days.\n' "$HOOK_NAME" "$COUNT"
    printf '    Suggestion: add a per-project exception in .supercharger.json:\n'
    printf '      {"disabledHooks": ["%s"]}\n' "$HOOK_NAME"
    printf '    Or set the project-specific env var to suppress this hook permanently.\n\n'
  fi
fi

exit $TOGGLE_RC
