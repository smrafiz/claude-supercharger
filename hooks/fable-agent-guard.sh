#!/usr/bin/env bash
# Claude Supercharger — Fable Agent Guard
# Event: PreToolUse | Matcher: Agent
# Denies an Agent call whose tool_input.model names a Fable model (any case,
# any alias: fable, claude-fable-5-2, fable[1m]). When no model is passed, the
# subagent_type's definition (~/.claude/agents/<name>.md or <cwd>/.claude/agents/)
# is checked: a `model:` line in its first 30 lines that names Fable is denied too.
# Fails open on unparseable input: there is nothing to match.
# Disable: SUPERCHARGER_FABLE_GUARD=0
set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh" 2>/dev/null || true
check_hook_disabled "fable-agent-guard" 2>/dev/null && exit 0
[ "${SUPERCHARGER_FABLE_GUARD:-1}" = "0" ] && exit 0

. "$HOOKS_DIR/lib-stdin.sh"; sc_read_input _INPUT
. "$HOOKS_DIR/lib-deny.sh" 2>/dev/null || exit 0

# One jq fork; a non-object tool_input or bad JSON makes jq fail -> allow.
_F=$(printf '%s' "$_INPUT" | jq -r '[.tool_name // "", (.tool_input.subagent_type // "" | tostring), .cwd // "", (.tool_input.model // "" | tostring)] | join("|")' 2>/dev/null) || exit 0
# model is last so a "|" inside it stays in it.
IFS='|' read -r _TOOL _AGENT _CWD _MODEL <<<"$_F" || true
case "$_TOOL" in Agent|Task) ;; *) exit 0 ;; esac

_deny() {
  sc_deny "Fable models are blocked in this setup: the user must ask for Fable in that request."
}
_is_fable() { case "$1" in *[Ff][Aa][Bb][Ll][Ee]*) return 0 ;; esac; return 1; }

if [ -n "$_MODEL" ]; then
  _is_fable "$_MODEL" && _deny
  exit 0
fi

# No explicit model: the agent definition's frontmatter decides. Names are
# restricted to a safe charset so the value can never form a path.
case "$_AGENT" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
for _d in "${HOME:-}/.claude/agents" "${_CWD:-.}/.claude/agents"; do
  _f="$_d/$_AGENT.md"
  [ -f "$_f" ] || continue
  _n=0
  while [ "$_n" -lt 30 ] && IFS= read -r _line; do
    _n=$((_n + 1))
    case "$_line" in
      model:*) _is_fable "$_line" && _deny ;;
    esac
  done < "$_f"
done
exit 0
