#!/usr/bin/env bash
# Claude Supercharger — Fable Agent Guard
# Event: PreToolUse | Matcher: Agent
# Denies an Agent call whose tool_input.model names a Fable model (any case,
# any alias: fable, claude-fable-5-2, fable[1m]). When no model is passed, the
# subagent_type's definition (~/.claude/agents/<name>.md or <cwd>/.claude/agents/)
# is checked: any top-level `model:` line in its frontmatter (to the closing ---, max 200
# lines) that names Fable is denied too.
# Fails open on unparseable input: there is nothing to match.
# Known gaps (not closed): plugin agents (plug:name), subdirectories of agents/,
# project agents when cwd is below the project root, `model: inherit` while the session
# itself runs Fable, the CLAUDE_CODE_SUBAGENT_MODEL env override, `--agents` JSON, and
# Unicode lookalikes (fullwidth letters are not normalised). YAML forms the line reader
# cannot see are also open: `model : fable`, `"model": fable`, `model: >-` block scalars,
# flow `{name: ag, model: fable}`; and a 50 MB single-line agent file takes ~4 s to read.
# Disable: SUPERCHARGER_FABLE_GUARD=0
set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh" 2>/dev/null || true
check_hook_disabled "fable-agent-guard" 2>/dev/null && exit 0
[ "${SUPERCHARGER_FABLE_GUARD:-1}" = "0" ] && exit 0

. "$HOOKS_DIR/lib-stdin.sh"; sc_read_input _INPUT
. "$HOOKS_DIR/lib-deny.sh" 2>/dev/null || exit 0

_deny() {
  sc_deny "Fable models are blocked in this setup: the user must ask for Fable in that request."
}
_is_fable() { case "$1" in *[Ff][Aa][Bb][Ll][Ee]*) return 0 ;; esac; return 1; }

# One jq fork. The model verdict is computed INSIDE jq (punctuation and newlines
# stripped before matching) so no field can split the output and hide the model.
# Output is exactly 4 single-line fields: verdict, charset-filtered subagent_type (file
# names), subagent_type with whitespace/quotes removed (frontmatter name:), cwd.
_F=$(printf '%s' "$_INPUT" | jq -r '
  (.tool_input.model // "" | tostring) as $m
  | (if (.tool_name | IN("Agent","Task")) | not then "SKIP"
     elif $m == "" then "NOMODEL"
     elif ($m | ascii_downcase | gsub("[^a-z0-9]"; "") | contains("fable")) then "DENY"
     else "ALLOW" end),
    (.tool_input.subagent_type // "" | tostring | gsub("[^A-Za-z0-9_-]"; "")),
    (.tool_input.subagent_type // "" | tostring | gsub("[\\s\"\u0027]"; "")),
    (.cwd // .workspace.current_dir // "" | tostring | gsub("[\r\n]"; " "))' 2>/dev/null) || {
  # shortcut: jq failed (e.g. jq 1.7 refuses JSON nested 256+ levels); deny when the raw
  # text names Fable and an Agent/Task call, else allow. Upgrade if real payloads trip it.
  _L=$(printf '%s' "$_INPUT" | tr '[:upper:]' '[:lower:]')
  case "$_L" in
    *fable*) case "$_L" in *agent*|*task*) _deny ;; esac ;;
  esac
  exit 0
}
{ read -r _V; read -r _AGENT; read -r _RAW; read -r _CWD; } <<<"$_F" || true
# Windows jq ends lines with CRLF; a stray \r would break every comparison and path below.
_V="${_V//$'\r'/}"; _AGENT="${_AGENT//$'\r'/}"; _RAW="${_RAW//$'\r'/}"; _CWD="${_CWD//$'\r'/}"

case "$_V" in DENY) _deny ;; NOMODEL) ;; *) exit 0 ;; esac
[ -n "$_RAW" ] || exit 0

# No explicit model: the agent definition's frontmatter decides. An agent is named by
# its frontmatter name: (file name when absent), so match either.
# _fm <file>: sets _FN (name:) and _FF (1 when ANY model: line names Fable), top-level keys only, up to the closing ---.
_fm() {
  local n=0 line seen=0 v
  _FN=""; _FF=0
  while [ "$n" -lt 200 ] && IFS= read -r line; do
    n=$((n + 1))
    line="${line%$'\r'}"
    if [[ $line =~ ^---[[:space:]]*$ ]]; then
      seen=$((seen + 1)); [ "$seen" -ge 2 ] && return 0; continue
    fi
    case "$line" in
      name:*) v="${line#name:}"; v="${v%% #*}"; v="${v%%$'\t'#*}"; _FN="${v//[[:space:]\"\']/}" ;;
      model:*) v="${line#model:}"; v="${v%% #*}"; v="${v%%$'\t'#*}"; _is_fable "$v" && _FF=1 ;;
    esac
  done < "$1"
}
for _d in "${HOME:-}/.claude/agents" "${_CWD:-.}/.claude/agents"; do
  for _f in "$_d"/*.md; do
    [ -f "$_f" ] || continue
    _b="${_f##*/}"; _b="${_b%.md}"
    _fm "$_f"
    if [ "$_b" = "$_AGENT" ] || [ "$_FN" = "$_RAW" ]; then
      [ "$_FF" = 1 ] && _deny
    fi
  done
done
exit 0
