#!/usr/bin/env bash
# Claude Supercharger — Utility Functions

# Windows python defaults stdout to the ANSI codepage (cp1252) and raises
# UnicodeEncodeError on the box-drawing and arrow characters this script prints,
# losing ALL of its output. Hooks get this from hooks/lib-paths.sh; installer-side
# code never reaches that file, so it sets its own. `:=` honours an explicit setting.
: "${PYTHONIOENCODING:=utf-8}"
: "${PYTHONUTF8:=1}"
export PYTHONIOENCODING PYTHONUTF8

VERSION="4.5.4"

# Some hook registrations depend on the local Claude Code version. The installer
# and the updater both ask here, so they cannot disagree.
# Prints x.y.z, or nothing when claude is missing, gives no answer within 5 s, or
# its answer has no version.
sc_host_version() {
  declare -F sc_bounded_run >/dev/null || . "${BASH_SOURCE[0]%/*}/../hooks/lib-bounded-run.sh" 2>/dev/null || return 0
  local out rc=0
  # A claude that exits non-zero still told us the version, but only on its own
  # version line: any other x.y.z there belongs to an error message.
  out=$(sc_bounded_run 5 claude --version 2>/dev/null) || rc=$?
  [ "$rc" = 0 ] || out=$(printf '%s\n' "$out" | tr -d '\r' | grep -xE '[0-9]+\.[0-9]+\.[0-9]+ \(Claude Code\)' || true)
  printf '%s\n' "$out" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true
}

# What settings.json holds for OUR entries -> "<onfail> <skillshell>".
sc_registered_gates() {
  SETTINGS_PATH="$HOME/.claude/settings.json" python3 -I -c '
import json, os
h = json.load(open(os.environ["SETTINGS_PATH"], encoding="utf-8")).get("hooks", {})
def ours(es): return [x for e in es for x in e.get("hooks", []) if "#supercharger" in x.get("command", "")]
print(int(any(x.get("onFailure") == "block" for es in h.values() for x in ours(es))),
      int(bool(ours(h.get("PreSkillShellCommand", [])))))
' 2>/dev/null | tr -d '\r'
}

# sc_host_gates <version> -> "onfail=0|1 skillshell=0|1". Unknown version: what
# .host-gates records, so that a slow or missing claude at a reinstall removes
# nothing. No record at all (installed by 4.5.4 or older): what settings.json
# already holds. Off when the record is unreadable or malformed.
#   onfail     onFailure "block" on the core guards, 2.1.295+
#   skillshell the PreSkillShellCommand registrations, 2.1.332+
# SUPERCHARGER_ONFAILURE and SUPERCHARGER_SKILL_SHELL override.
sc_host_gates() {
  local onfail=0 skillshell=0 rec="" f="$HOME/.claude/supercharger/.host-gates"
  if [ -n "$1" ]; then
    sc_version_newer 2.1.295 "$1" || onfail=1
    sc_version_newer 2.1.332 "$1" || skillshell=1
  elif [ -f "$f" ] && [ -r "$f" ]; then
    rec=$(tr -d '\r' < "$f")
    case "$rec" in
      'onfail='[01]' skillshell='[01])
        onfail=${rec#onfail=}; onfail=${onfail%% *}; skillshell=${rec##*=}
        echo "  Claude Code version unknown: keeping the recorded guard hook gates ($rec)." >&2 ;;
    esac
  elif [ ! -e "$f" ]; then
    rec=$(sc_registered_gates || true)
    case "$rec" in
      [01]' '[01])
        onfail=${rec% *} skillshell=${rec#* }
        [ "$rec" = '0 0' ] || echo "  Claude Code version unknown: keeping the recorded guard hook gates (onfail=$onfail skillshell=$skillshell)." >&2 ;;
    esac
  fi
  printf 'onfail=%s skillshell=%s\n' "${SUPERCHARGER_ONFAILURE:-$onfail}" "${SUPERCHARGER_SKILL_SHELL:-$skillshell}"
}

# Every scope dir a HOOK might read state from — classic install + any plugin install.
# Hooks resolve the dir as ${CLAUDE_PLUGIN_DATA:-~/.claude/supercharger}/scope, but
# skill/CLI-invoked TOOLS run OUTSIDE any hook, so CLAUDE_PLUGIN_DATA is usually unset
# for them — trusting it silently falls back to the classic path and control flags
# (profile / readonly / strict / disabled-hooks / …) never reach the plugin's hooks.
# So glob the plugin data dirs directly and act on ALL of them. See memory
# sc-toggle-plugin-path-divergence. Usage: `while read -r d; do …; done < <(sc_scope_dirs)`
# (or a heredoc loop for bash 3.2 process-substitution safety).
# Is $1 a strictly NEWER version than $2? Numeric, field by field.
#
# Every version decision in this repo used to be a string test — `!=` to notify,
# `=` to decide "already up to date". Different is not the same as newer, and the
# gap has teeth: fetch_remote_version reads VERSION from lib/utils.sh on master
# through the GitHub contents API, which is CDN-cached and DOES lag. It served
# 2.27.14 while master was already ahead. Under a string test that made
# `update.sh` treat an OLDER remote as an update and proceed — silently
# DOWNGRADING the install and reverting shipped fixes — while the notifier
# announced "v2.27.20 -> v2.27.14".
#
# Lexical order is wrong for versions too: "2.27.9" sorts after "2.27.10", so a
# string compare hid real updates as readily as it invented fake ones.
#
# hooks/update-check.sh carries its own copy (_sc_newer_than) because hooks do not
# source lib/; tests/test-version-compare-parity.sh runs BOTH over one case table
# so the two cannot drift.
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

sc_scope_dirs() {
  # If CLAUDE_PLUGIN_DATA is explicitly set, that IS the state root — use only it.
  # Two reasons this is right, not a special case:
  #   1. Semantics: an explicit location beats discovery. Nothing should be writing
  #      outside a root the caller named.
  #   2. Isolation: the tests sandbox by setting this var (they do NOT override HOME).
  #      v2.23.40 made this function glob $HOME unconditionally, so `autopilot.sh off`
  #      inside a test deleted the developer's REAL autopilot/readonly/strict flags —
  #      a live session would silently lose its window minutes after granting it.
  # Tools invoked from a skill run outside any hook, where the var is unset, so they
  # still discover every scope dir — which is what the plugin-path fix needed.
  if [ -n "${CLAUDE_PLUGIN_DATA:-}" ]; then
    printf '%s\n' "$CLAUDE_PLUGIN_DATA/scope"
    return 0
  fi
  printf '%s\n' "$HOME/.claude/supercharger/scope"
  local _pd
  for _pd in "$HOME/.claude/plugins/data/"*supercharger*; do
    [ -d "$_pd" ] && printf '%s\n' "$_pd/scope"
  done
}

# Color codes — declared here, used across tools/* via `source lib/utils.sh`.
# shellcheck disable=SC2034
RED='\033[0;31m'
# shellcheck disable=SC2034
GREEN='\033[0;32m'
# shellcheck disable=SC2034
BLUE='\033[0;34m'
# shellcheck disable=SC2034
YELLOW='\033[1;33m'
# shellcheck disable=SC2034
CYAN='\033[0;36m'
# shellcheck disable=SC2034
BOLD='\033[1m'
# shellcheck disable=SC2034
NC='\033[0m'

info()    { echo -e "${BLUE}$1${NC}"; }
success() { echo -e "${GREEN}  ✓ $1${NC}"; }
warn()    { echo -e "${YELLOW}  ⚠ $1${NC}"; }
error()   { echo -e "${RED}  ✗ $1${NC}"; }

detect_platform() {
  case "$OSTYPE" in
    darwin*)        PLATFORM="macos" ;;
    linux*)         PLATFORM="linux" ;;
    msys*|cygwin*)  PLATFORM="windows" ;;
    *)              PLATFORM="unknown" ;;
  esac

  # Force Python to use UTF-8 on Windows (default cp1252 can't handle → and other unicode)
  export PYTHONUTF8=1

  # Ensure python3 is available.
  # On Windows Git Bash: 'python3' rarely exists, 'python' may be a Windows Store
  # alias stub (zero-byte exe that opens Microsoft Store instead of running Python).
  # The 'py' launcher (installed by python.org) is the most reliable candidate.
  if ! command -v python3 &>/dev/null || ! python3 -c "import sys" &>/dev/null 2>&1; then
    local py_cmd=""
    # Try candidates in order: py (Windows launcher), python, py3
    for candidate in py python py3; do
      if command -v "$candidate" &>/dev/null && "$candidate" -c "import sys" &>/dev/null 2>&1; then
        py_cmd="$candidate"
        break
      fi
    done
    if [[ -n "$py_cmd" ]]; then
      local shim_dir
      shim_dir=$(mktemp -d)
      printf '#!/usr/bin/env bash\nexec %s "$@"\n' "$py_cmd" > "$shim_dir/python3"
      chmod +x "$shim_dir/python3"
      export PATH="$shim_dir:$PATH"

      # The shim above is TEMPORARY: a mktemp dir on this process's PATH. It gets
      # the installer through, and then it is gone. Every hook forks `python3` as
      # its own process later, with the USER's PATH — which we cannot modify — so
      # on a Windows box that has `py`/`python` but no `python3`, the install
      # SUCCEEDS and then every python-forking hook fails afterwards. That failure
      # is silent-ish and ugly: see [[phantom-deny-unshipped-py]], where a missing
      # python3 produced exit 2 under `set -e` and read as a deny with no stderr.
      #
      # CI cannot catch this — windows-latest ships python3. Ported from the
      # feat/windows-support branch (PR #1), which is otherwise superseded.
      #
      # The only durable fix is a python3 that is already on the user's PATH, so:
      # put it NEXT TO the interpreter we just found. Best-effort — an all-users
      # install under Program Files is not writable from a normal shell, and that
      # is reported rather than failed on, because the installer itself is fine.
      if [[ "$PLATFORM" == "windows" ]]; then
        local real_py py_dir
        real_py=$("$py_cmd" -c 'import sys; print(sys.executable)' 2>/dev/null || true)
        if [[ -n "$real_py" && -f "$real_py" ]]; then
          py_dir=$(dirname "$real_py")
          if [[ ! -e "$py_dir/python3.exe" ]]; then
            if cp "$real_py" "$py_dir/python3.exe" 2>/dev/null; then
              hash -r 2>/dev/null || true
              echo "  Created a durable python3.exe next to $py_cmd — hooks fork python3 directly and cannot see this installer's PATH."
            else
              echo "  NOTE: could not create python3.exe in $py_dir (not writable)."
              echo "        The install will finish, but hooks that fork python3 will fail."
              echo "        Fix: run Git Bash as Administrator and re-run, or copy it by hand:"
              echo "          cp \"$real_py\" \"$py_dir/python3.exe\""
            fi
          fi
        fi
      fi
    else
      echo ""
      echo "Error: Python 3 is required but not found."
      echo ""
      echo "  Install from: https://python.org"
      echo ""
      if [[ "$PLATFORM" == "windows" ]]; then
        echo "  Windows users: if Python is installed but this still fails,"
        echo "  disable App Execution Aliases in:"
        echo "    Settings > Apps > Advanced app settings > App execution aliases"
        echo "    (turn off the 'python' and 'python3' entries)"
        echo ""
        echo "  Or install Python from python.org (not Microsoft Store)"
        echo "  and ensure 'Add to PATH' is checked during install."
      fi
      echo ""
      exit 1
    fi
  fi
}

show_banner() {
  echo -e "${CYAN}"
  echo "╔═══════════════════════════════════════════╗"
  echo "║    Claude Supercharger v${VERSION} Installer   ║"
  echo "╚═══════════════════════════════════════════╝"
  echo -e "${NC}"
}

resolve_script_dir() {
  local source="${BASH_SOURCE[1]:-$0}"
  local dir
  dir=$(cd "$(dirname "$source")" && pwd)
  if [[ "$(basename "$dir")" == "lib" ]]; then
    dir=$(dirname "$dir")
  fi
  echo "$dir"
}
