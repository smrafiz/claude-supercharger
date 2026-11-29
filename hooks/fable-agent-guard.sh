#!/usr/bin/env bash
# Claude Supercharger — Fable Agent Guard
# Event: PreToolUse | Matcher: Agent
# Denies an Agent call whose tool_input.model names a Fable model (any case,
# any alias: fable, claude-fable-5-2, fable[1m]). When no model is passed, the
# subagent_type's definition (~/.claude/agents/<name>.md or <cwd>/.claude/agents/)
# is checked: a `model:` line in its first 30 lines that names Fable is denied too.
# Fails open on unparseable input: there is nothing to match.
# Known gaps (not closed): plugin agents (plug:name), subdirectories of agents/,
# project agents when cwd is below the project root, `model: inherit` while the session
# itself runs Fable, the CLAUDE_CODE_SUBAGENT_MODEL env override, `--agents` JSON, and
# Unicode lookalikes (fullwidth letters are not normalised).
# Disable: SUPERCHARGER_FABLE_GUARD=0
set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh" 2>/dev/null || true
check_hook_disabled "fable-agent-guard" 2>/dev/null && exit 0
[ "${SUPERCHARGER_FABLE_GUARD:-1}" = "0" ] && exit 0

. "$HOOKS_DIR/lib-stdin.sh"; sc_read_input _INPUT
. "$HOOKS_DIR/lib-deny.sh" 2>/dev/null || exit 0

# One jq fork. The model verdict is computed INSIDE jq (punctuation and newlines
# stripped before matching) so no field can split the output and hide the model.
# Output is exactly 3 single-line fields: verdict, charset-filtered subagent_type, cwd.
_F=$(printf '%s' "$_INPUT" | jq -r '
  (.tool_input.model // "" | tostring) as $m
  | (if (.tool_name | IN("Agent","Task")) | not then "SKIP"
     elif $m == "" then "NOMODEL"
     elif ($m | ascii_downcase | gsub("[^a-z0-9]"; "") | contains("fable")) then "DENY"
     else "ALLOW" end),
    (.tool_input.subagent_type // "" | tostring | gsub("[^A-Za-z0-9_-]"; "")),
    (.cwd // "" | tostring | gsub("[\r\n]"; " "))' 2>/dev/null) || exit 0
{ read -r _V; read -r _AGENT; read -r _CWD; } <<<"$_F" || true

_deny() {
  sc_deny "Fable models are blocked in this setup: the user must ask for Fable in that request."
}
_is_fable() { case "$1" in *[Ff][Aa][Bb][Ll][Ee]*) return 0 ;; esac; return 1; }

case "$_V" in DENY) _deny ;; NOMODEL) ;; *) exit 0 ;; esac
[ -n "$_AGENT" ] || exit 0

# No explicit model: the agent definition's frontmatter decides. An agent is named by
# its frontmatter name: (file name when absent), so match either.
# _fm <file>: sets _FN (name:) and _FM (model:), top-level keys only, up to the closing ---.
_fm() {
  local n=0 line seen=0
  _FN=""; _FM=""
  while [ "$n" -lt 200 ] && IFS= read -r line; do
    n=$((n + 1))
    line="${line%$'\r'}"
    case "$line" in
      ---*) seen=$((seen + 1)); [ "$seen" -ge 2 ] && return 0 ;;
      name:*) _FN="${line#name:}"; _FN="${_FN%% #*}"; _FN="${_FN//[\"\' ]/}" ;;
      model:*) _FM="${line#model:}"; _FM="${_FM%% #*}" ;;
    esac
  done < "$1"
}
for _d in "${HOME:-}/.claude/agents" "${_CWD:-.}/.claude/agents"; do
  for _f in "$_d"/*.md; do
    [ -f "$_f" ] || continue
    _b="${_f##*/}"; _b="${_b%.md}"
    _fm "$_f"
    if [ "$_b" = "$_AGENT" ] || [ "$_FN" = "$_AGENT" ]; then
      _is_fable "$_FM" && _deny
    fi
  done
done
exit 0
