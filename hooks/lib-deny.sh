#!/usr/bin/env bash
# Claude Supercharger — decision emitter (shared)
# Sourced by every hook that returns a PreToolUse decision.
# An ASK also carries an "Effect:" line from lib-blast.sh. Disable: SUPERCHARGER_BLAST=0
#
# WHY THIS EXISTS. What a hook prints as `permissionDecisionReason` is the ONLY
# part of a block the agent receives. The `Supercharger blocked …` banner and the
# "run it in your terminal" line that hooks write to stderr go to the human and
# never reach the model. Measured 2026-09-17 with a subagent probe: the subagent
# got `.env file access (.env) — credentials likely present` and nothing else —
# no attribution, no remedy. An agent that cannot tell a guard from a shell error
# retries blindly, which is the behaviour the guard exists to stop.
#
# So every decision goes through here and carries three things:
#   1. WHO   — "Supercharger:" so the agent knows this is policy, not a failure
#   2. WHAT  — the reason, unchanged from the calling hook
#   3. HOW   — a remedy naming the way through, when there is one
#
# Escaping is pure bash on purpose. The previous sites forked `python3 -c
# json.dumps` (~20ms) or `jq -Rs` (~6ms) to escape one short string; 85 and 49
# call sites respectively. A deny is rare, so this is not a hot path, but a guard
# that cannot emit its verdict because python is missing fails OPEN, and that is
# the outcome worth designing against.

# JSON-escape a string into $_SC_JSON. Handles the characters that actually turn
# up in a reason: quotes and backslashes from user-supplied paths and commands,
# and newlines from multi-line input. Other control characters are dropped rather
# than escaped — they carry no meaning in a reason and an unescaped one would
# produce invalid JSON, which the harness reads as "no decision" (fail-open).
_sc_json_escape() {
  local s="$1" out=""
  s="${s//\\/\\\\}"          # backslash FIRST, or it re-escapes the ones below
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  # strip remaining C0 control bytes
  out=$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037')
  _SC_JSON="$out"
}

# sc_decision <deny|ask|allow> <reason> [remedy] [event]
# A guard's ASK reaches Claude Code's permission prompt, and the PermissionRequest
# hook (smart-approve) answers that prompt. Under /sc-autopilot it approved every one,
# so a guard's confirm reached nobody (2026-10-28, randommonicle/claude-skills audit).
# Record this exact call; smart-approve declines a recorded call before autopilot runs.
# Key: session, tool and tool input, so the same call asked again is declined again.
sc_guard_ask_key() {  # $1 = hook input JSON; prints a checksum or nothing
  # The trailing "x" keeps jq's exact bytes: Git Bash's $(…) strips the CR of jq's Windows CRLF, and the key must stay byte-identical to the piped one.
  # Same normaliser as sc_read_input: the recorder holds fixed text, smart-approve holds the raw payload.
  declare -F sc_fix_surrogates_into >/dev/null || . "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
  local _sc_ki="$1"; sc_fix_surrogates_into _sc_ki || true; set -- "$_sc_ki"
  local j; j=$(printf '%s' "$1" | jq -c -S '[.session_id // "", .tool_name // "", .tool_input // {}]' 2>/dev/null && echo x) && j=${j%x} || j=""
  # jq rejects a lone surrogate escape. The recorder and the lookup see different payloads, so keying the raw bytes never matches: blank every surrogate escape (linear, BSD+GNU sed) and project the same fields.
  [ -n "$j" ] || { j=$(printf '%s' "$1" | LC_ALL=C sed -E 's/\\u[dD][89a-fA-F][0-9a-fA-F][0-9a-fA-F]/\\ufffd/g' | jq -c -S '[.session_id // "", .tool_name // "", .tool_input // {}]' 2>/dev/null && echo x) && j=${j%x} || j=""; }
  # Still unparseable: key the raw bytes ("r" prefix cannot collide with a jq key), so the ask is still recorded.
  if [ -n "$j" ]; then printf '%s' "$j" | cksum | cut -d' ' -f1; else printf 'r%s' "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"; fi
}
sc_mark_guard_ask() {
  [ -n "${_INPUT:-}" ] || return 0
  local k f
  k=$(sc_guard_ask_key "$_INPUT") && [ -n "$k" ] || return 0
  f="${SUPERCHARGER_STATE:-${CLAUDE_PLUGIN_DATA:-$HOME/.claude/supercharger}}/scope/.guard-asks"
  # SC_ASK_KEEP=1: an ask even `/sc-autopilot full` must not approve (money, turning
  # a guard off, autopilot renewing itself). Those also go to .guard-asks-keep.
  for f in "$f" ${SC_ASK_KEEP:+"$f-keep"}; do
    mkdir -p "${f%/*}" 2>/dev/null && printf '%s\n' "$k" >> "$f" 2>/dev/null || true
    # Asks are rare; keep the newest 500 once the file passes 1000 lines.
    if [ "$(wc -l < "$f" 2>/dev/null || echo 0)" -gt 1000 ]; then
      tail -n 500 "$f" > "$f.tmp.$$" 2>/dev/null && mv -f "$f.tmp.$$" "$f" 2>/dev/null || rm -f "$f.tmp.$$"
    fi
  done
}

# Text after the last / or \ (one trailing / dropped first): same result as ${fp%/} ${fp##*/} ${fp##*\\},
# which are quadratic on a long last component. Glob + slices only. Result in _SC_BN.
_sc_basename_into() {
  local _bn_v="$1" _bn_n=${#1} _bn_lo=0 _bn_hi=0 _bn_k=1 _bn_m
  case "$_bn_v" in */) _bn_n=$((_bn_n - 1)); _bn_v=${_bn_v:0:_bn_n} ;; esac
  case "$_bn_v" in *[/\\]*) ;; *) _SC_BN=$_bn_v; return 0 ;; esac
  while :; do
    if [ "$_bn_k" -ge "$_bn_n" ]; then _bn_hi=$_bn_n; break; fi   # load-bearing: without it k overshoots n and this never ends
    case "${_bn_v:_bn_n-_bn_k}" in *[/\\]*) _bn_hi=$_bn_k; break ;; esac
    _bn_lo=$_bn_k; _bn_k=$((_bn_k * 2))
  done
  while [ $((_bn_hi - _bn_lo)) -gt 1 ]; do
    _bn_m=$(( (_bn_lo + _bn_hi) / 2 ))
    case "${_bn_v:_bn_n-_bn_m}" in *[/\\]*) _bn_hi=$_bn_m ;; *) _bn_lo=$_bn_m ;; esac
  done
  _SC_BN=${_bn_v:_bn_n-_bn_lo}
  return 0
}

# A deny on a file-path tool (Read/Write/Edit...) records the file's name for the
# session. block-workaround-check.sh then warns when a later call names it again:
# a script, a redirect or a build step reaches the file past the guard that only
# saw the path (trackline's "workaround" check, yerinsabraham/trackline, Apache-2.0).
# Denies are rare, so the jq fork here is off the hot path.
sc_record_blocked_file() {
  [ -n "${_INPUT:-}" ] || return 0
  local sid fp f
  sid=$(printf '%s' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null | tr -cd 'A-Za-z0-9_-') || return 0
  fp=$(printf '%s' "$_INPUT" | jq -r '.tool_input | .file_path // .notebook_path // .path // empty' 2>/dev/null) || return 0
  [ -n "$sid" ] && [ -n "$fp" ] || return 0
  _sc_basename_into "$fp"; fp="$_SC_BN"
  [ -n "$fp" ] || return 0
  f="${SUPERCHARGER_STATE:-${CLAUDE_PLUGIN_DATA:-$HOME/.claude/supercharger}}/scope/.blocked-files-$sid"
  mkdir -p "${f%/*}" 2>/dev/null || return 0
  grep -qxF -- "$fp" "$f" 2>/dev/null || printf '%s\n' "$fp" >> "$f" 2>/dev/null || true
}

# A command a skill runs while loading (PreSkillShellCommand) has nobody to ask:
# Claude Code blocks it on "ask", and an ask nobody saw must not count as answered.
# The field is parsed, never searched for in the text: a command can contain the
# word. When jq cannot read the payload, the first "hook_event_name" in the raw
# text decides (Claude Code writes it before any tool data), and a payload without
# the name counts as nobody to ask.
# $_INPUT is the hook payload.
sc_no_one_can_answer() {
  local ev
  if ! ev=$(printf '%s' "${_INPUT:-}" | jq -r '.hook_event_name // empty' 2>/dev/null); then
    local LC_ALL=C _sc_re='"hook_event_name"[[:space:]]*:[[:space:]]*"([A-Za-z]+)"'
    [[ ${_INPUT:-} =~ $_sc_re ]] || return 0
    [ "${BASH_REMATCH[1]}" = PreSkillShellCommand ]
    return
  fi
  ev=${ev//$'\r'/}
  [ "$ev" = PreSkillShellCommand ]
}

# A hook that runs a second pass (sc_extra_pass) sets _SC_HOLD=1 once its own reading is done: its answer is then kept
# in _SC_HELD and printed at exit by sc_flush_held. Reset here, so the environment cannot swallow an answer.
_SC_HOLD="" _SC_HELD="" _SC_HELD_D=""
# Fails when the answer cannot be written (stdout closed): the caller must not then exit 0.
sc_flush_held() { if [ -n "$_SC_HELD" ]; then printf '%s\n' "$_SC_HELD" || { echo "Supercharger: the answer for this command could not be written, so it was not allowed to run. Way through: retry the command." >&2; return 1; }; _SC_HELD=""; fi; }

sc_decision() {
  local decision="$1" reason="$2" remedy="${3:-}" event="${4:-PreToolUse}" msg
  msg="Supercharger: $reason"
  local _sc_skill=""
  if [ "$decision" = ask ] && sc_no_one_can_answer; then decision=deny; _sc_skill=1; fi
  # On an ASK, say what the command touches (lib-blast.sh). The ask reason is the
  # one decision text Claude Code shows the user, so this is where it can be read.
  # A guard that already measured this command (blast-radius) has the line: reuse
  # it, a second count costs as much again. A skill deny never counts on its own.
  if { [ "$decision" = ask ] || [ -n "$_sc_skill" ]; } && [ -n "${CMD:-}" ] && [ "${SUPERCHARGER_BLAST:-1}" != 0 ]; then
    if ! { declare -F blast_summary >/dev/null && [ "${_SC_BLAST_FOR-}" = "$CMD" ]; }; then
      BLAST=""
      # shellcheck source=hooks/lib-blast.sh
      [ -n "$_sc_skill" ] || { . "${BASH_SOURCE[0]%/*}/lib-blast.sh" 2>/dev/null && blast_summary "$CMD"; }
    fi
    [ -n "$BLAST" ] && msg="$msg  Effect: $BLAST."
  fi
  [ -n "$remedy" ] && msg="$msg  Way through: $remedy"
  if [ -n "$_sc_skill" ]; then
    [ -n "$remedy" ] || msg="$msg  Way through:"
    msg="$msg This command belongs to a skill that is loading, where nobody can be asked. If the user wants it, run it as a normal Bash call; that asks."
  fi
  [ "$decision" = ask ] && sc_mark_guard_ask
  [ "$decision" = deny ] && sc_record_blocked_file
  _sc_json_escape "$msg"
  # Only an ask waits: a deny exits 2 right after this and is final.
  if [ -n "$_SC_HOLD" ] && [ "$1" = ask ]; then
    _SC_HELD_D=$decision
    printf -v _SC_HELD '{"hookSpecificOutput":{"hookEventName":"%s","permissionDecision":"%s","permissionDecisionReason":"%s"}}' \
      "$event" "$decision" "$_SC_JSON"
    return 0
  fi
  printf '{"hookSpecificOutput":{"hookEventName":"%s","permissionDecision":"%s","permissionDecisionReason":"%s"}}\n' \
    "$event" "$decision" "$_SC_JSON"
}

# sc_deny <reason> [remedy] [event]  — emits the decision AND exits 2.
# Exit 2 is what actually blocks; emitting without it is a decision the harness
# may not honour, and that split is how a guard ends up "firing" but allowing.
sc_deny() {
  sc_decision deny "$1" "${2:-}" "${3:-}"
  exit 2
}

# sc_ask <reason> [remedy] [event] — emits and exits 0. An ask must NOT exit 2:
# exit 2 is a hard block, and a confirm that blocks is a deny with extra steps.
sc_ask() {
  sc_decision ask "$1" "${2:-}" "${3:-}"
  exit 0
}
