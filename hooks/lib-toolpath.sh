#!/usr/bin/env bash
# Claude Supercharger — tool-supplied path normalisation (v4.0.29)
#
# The harness accepts path spellings that bash's `[ -f ]` rejects. Where the two
# disagree, the TOOL acts on the real file and the GUARD sees nothing — it stats
# a path that cannot exist, takes its "no such file, nothing to do" exit, and
# says nothing. Measured against the deployed artifact guard, same file:
#
#   file_path "/Users/me/.probe/p.html"    rc=2, deny
#   file_path "~/.probe/p.html"            rc=0, silent    <- harness reads it
#
# Confirmed by asking the harness directly, not by reasoning about it:
#
#   ~/path            EXPANDED by the harness, not by [ -f ]   -> bypass
#   "  /abs/path"     leading whitespace tolerated              -> bypass
#   $HOME/path        NOT expanded — the tool fails too         -> no bypass
#   ["/abs/path"]     coerced, and the tool fails too           -> no bypass
#
# The last two matter as much as the first two: a fix for them would be a guess
# dressed as caution, and would ask on calls that can never succeed.
#
# Worst case is not the content scanners. path-guard resolves a non-absolute
# path against cwd, so `~/elsewhere/x` became `<project>/~/elsewhere/x` — INSIDE
# the project boundary — and a write outside the project read as a write within
# it. lib-smart-approve stats the same way to decide what autopilot may
# auto-approve.
#
# Normalise where the value is READ, not at each comparison, because these
# hooks then stat, glob and prefix-match it in several places each.
# [[one-path-many-spellings]] — fifth and sixth spellings on that list.

# Trailing-whitespace trim in O(n log n); copy of _sc_rtrim_into in cmd-normalize.sh (a test keeps them identical).
# Glob-only on purpose: the strip-by-glob idiom is quadratic, a regex [[:space:]] matches byte A0 on Windows. Result in _SC_NP_RT.
_sc_np_rtrim_into() {
  local _nr_v="$1" _nr_n=${#1} _nr_lo=0 _nr_hi=0 _nr_k=1 _nr_m
  case "$_nr_v" in *[[:space:]]) ;; *) _SC_NP_RT=$_nr_v; return 0 ;; esac
  while :; do
    if [ "$_nr_k" -gt "$_nr_n" ]; then _nr_hi=$((_nr_n + 1)); break; fi
    case "${_nr_v:_nr_n-_nr_k}" in *[![:space:]]*) _nr_hi=$_nr_k; break ;; esac
    _nr_lo=$_nr_k; _nr_k=$((_nr_k * 2))
  done
  while [ $((_nr_hi - _nr_lo)) -gt 1 ]; do
    _nr_m=$(( (_nr_lo + _nr_hi) / 2 ))
    case "${_nr_v:_nr_n-_nr_m}" in *[![:space:]]*) _nr_hi=$_nr_m ;; *) _nr_lo=$_nr_m ;; esac
  done
  _SC_NP_RT=${_nr_v:0:_nr_n-_nr_lo}
  return 0
}

# Leading-whitespace trim in O(n log n); copy of _sc_ltrim_into in cmd-normalize.sh (a test keeps them identical).
# Glob-only on purpose, see _sc_np_rtrim_into. Result in _SC_NP_LT.
_sc_np_ltrim_into() {
  local _nl_v="$1" _nl_n=${#1} _nl_lo=0 _nl_hi=0 _nl_k=1 _nl_m
  case "$_nl_v" in [[:space:]]*) ;; *) _SC_NP_LT=$_nl_v; return 0 ;; esac
  while :; do
    if [ "$_nl_k" -gt "$_nl_n" ]; then _nl_hi=$((_nl_n + 1)); break; fi
    case "${_nl_v:0:_nl_k}" in *[![:space:]]*) _nl_hi=$_nl_k; break ;; esac
    _nl_lo=$_nl_k; _nl_k=$((_nl_k * 2))
  done
  while [ $((_nl_hi - _nl_lo)) -gt 1 ]; do
    _nl_m=$(( (_nl_lo + _nl_hi) / 2 ))
    case "${_nl_v:0:_nl_m}" in *[![:space:]]*) _nl_hi=$_nl_m ;; *) _nl_lo=$_nl_m ;; esac
  done
  _SC_NP_LT=${_nl_v:_nl_lo}
  return 0
}

# sc_norm_path VARNAME — rewrite the named variable in place.
# Whitespace-trims, then expands a leading ~ or ~/ using $HOME. Everything else
# is left exactly as given: relative paths still belong to the caller, which
# already resolves them against the payload's cwd.
sc_norm_path() {
  local _sc_np_v="$1" _sc_np_p="${!1}"
  # Trim surrounding whitespace (bash 3.2: no ${var@Q}, no extglob assumed).
  _sc_np_ltrim_into "$_sc_np_p"; _sc_np_p="$_SC_NP_LT"
  _sc_np_rtrim_into "$_sc_np_p"; _sc_np_p="$_SC_NP_RT"
  # Only the HOME forms. `~user/...` is deliberately NOT expanded: resolving it
  # needs the passwd database, the harness was not observed to accept it, and a
  # wrong guess here silently retargets a security check at another user's file.
  case "$_sc_np_p" in
    '~')    _sc_np_p="$HOME" ;;
    '~/'*)  _sc_np_p="$HOME/${_sc_np_p#\~/}" ;;
  esac
  printf -v "$_sc_np_v" '%s' "$_sc_np_p"
}
