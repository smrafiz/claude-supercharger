#!/usr/bin/env bash
# Claude Supercharger — prompt source check (sourced by UserPromptSubmit hooks)
#
# The harness writes its own messages into the prompt slot: background-task
# notices, slash-command echoes, `!` shell output, subagent hand-backs, Stop
# hook feedback, the post-compaction summary. They are not what the user typed,
# so a hook that reads intent from the prompt must not read these. Measured
# 2026-09-29 on real transcripts: 3,000+ such prompts; they were routed as
# tasks, raised "destructive intent" on quoted commands, and logged Stop hook
# feedback as a user correction.
#
# Advisory hooks skip these. A SECURITY guard must not skip them silently: the
# text still reaches the model. prompt-secret-guard WARNS on them instead of
# blocking, since blocking only loses the message (2026-11-12).

# Leading-whitespace trim in O(n log n), glob-only (KNOWN-ISSUES #10 E3). This is a COPY of _sc_ltrim_into in
# cmd-normalize.sh (renamed _lt_ -> _pl_, _SC_LT -> _SC_PS_LT) so this lib stays standalone; a test keeps the two identical.
# Result in _SC_PS_LT.
_sc_ps_ltrim_into() {
  local _pl_v="$1" _pl_n=${#1} _pl_lo=0 _pl_hi=0 _pl_k=1 _pl_m
  case "$_pl_v" in [[:space:]]*) ;; *) _SC_PS_LT=$_pl_v; return 0 ;; esac
  while :; do
    if [ "$_pl_k" -gt "$_pl_n" ]; then _pl_hi=$((_pl_n + 1)); break; fi
    case "${_pl_v:0:_pl_k}" in *[![:space:]]*) _pl_hi=$_pl_k; break ;; esac
    _pl_lo=$_pl_k; _pl_k=$((_pl_k * 2))
  done
  while [ $((_pl_hi - _pl_lo)) -gt 1 ]; do
    _pl_m=$(( (_pl_lo + _pl_hi) / 2 ))
    case "${_pl_v:0:_pl_m}" in *[![:space:]]*) _pl_hi=$_pl_m ;; *) _pl_lo=$_pl_m ;; esac
  done
  _SC_PS_LT=${_pl_v:_pl_lo}
  return 0
}

# prompt_is_harness <prompt> — 0 when the prompt is a harness message.
prompt_is_harness() {
  # Leading whitespace first: a report delivered as "\nAnother Claude session..."
  # slipped past every prefix below and fired destructive-prompt-scanner on the
  # commands it quoted (3x on 2026-10-05). Linear glob-only ltrim (KNOWN-ISSUES #10 E3).
  local _p _rm _lo _hi _m; _sc_ps_ltrim_into "$1"; _p=$_SC_PS_LT
  # On invalid UTF-8 the fast-path case passes a leading ASCII space byte-wise, but the valid prefix slices in the
  # trim count NBSP/U+3000 as [[:space:]]; the old idiom stopped there. If the removed prefix holds a non-ASCII
  # space the WHOLE string does not treat as space (invalid UTF-8), it is not a plain pad: not harness (errs toward blocking).
  if [ "${#_p}" -lt "${#1}" ]; then
    _rm=${1:0:${#1}-${#_p}}
    case "$_rm" in *[!$' \t\n\r\v\f']*)
      # bisect to the first non-ASCII-whitespace character (glob-only, O(n log n); %% here is quadratic)
      _lo=0; _hi=${#_rm}
      while [ $((_hi - _lo)) -gt 1 ]; do
        _m=$(( (_lo + _hi) / 2 ))
        case "${_rm:0:_m}" in *[!$' \t\n\r\v\f']*) _hi=$_m ;; *) _lo=$_m ;; esac
      done
      case "${1:_lo}" in [[:space:]]*) ;; *) return 1 ;; esac ;;
    esac
  fi
  case "$_p" in
    "<task-notification"*|"<command-"*|"<local-command-"*|"<bash-"*|"<system-reminder"*|\
    "Another Claude session sent a message"*|"This session is being continued"*|"Stop hook feedback:"*)
      return 0 ;;
  esac
  return 1
}

# sc_strip_private VAR — remove every <private>…</private> span from the variable
# named VAR, in place, before anything is written to memory or lessons. An unclosed
# <private> drops the rest: when the end is missing, keeping less is the safe side.
# Idea from thedotmack/claude-mem (audited 2026-10-26). Fork-free.
sc_strip_private() {
  local _v="${!1}"
  while [[ "$_v" == *"<private>"* ]]; do
    if [[ "${_v#*<private>}" == *"</private>"* ]]; then
      _v="${_v%%<private>*}${_v#*</private>}"
    else
      _v="${_v%%<private>*}"
    fi
  done
  printf -v "$1" '%s' "$_v"
}
