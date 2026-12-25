#!/usr/bin/env bash
# Claude Supercharger — False-positive triage for the block ledger (maintainer tool)
#
# Every guard fix this month started the same way: read scope/.blocked-commands
# by hand, find the blocks where the trigger was TEXT (a commit message, a grep
# pattern, heredoc code, a quoted string) rather than a command, then replay.
# This does the first pass mechanically. For each ledger entry from the Bash
# guards it:
#
#   1. recovers the full command from the local transcripts (the ledger keeps
#      400 masked characters), falling back to the ledger text;
#   2. re-runs today's guards (safety, git-safety, harness-tamper) on it:
#      allowed now = already fixed;
#   3. re-runs them with quoted strings and heredoc bodies blanked. Blocks that
#      disappear depended on text alone: the likely false positives. Arguments
#      that EXECUTE (sh -c, python -c, eval, ssh, interpreter heredocs) are left
#      intact, because blanking them hides a real command.
#
# Output is a ranked list per rule. It is a triage list, not a verdict: every
# "text-only" entry still needs a human read, then a replay of the fix against
# the full transcript corpus (docs/HOOK_AUTHORING.md).
#
# Runs the guards in a throwaway state dir, so it never writes to the real
# ledger or telemetry. Printed commands are masked with the shared secret
# patterns (hooks/lib-secret-patterns.sh).
#
# Usage: tools/fp-triage.sh [--ledger FILE] [--projects DIR] [--examples N]
set -euo pipefail
# The engine prints commands; a Windows console would default Python to cp1252.
: "${PYTHONIOENCODING:=utf-8}"
: "${PYTHONUTF8:=1}"
export PYTHONIOENCODING PYTHONUTF8
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LEDGER="${SUPERCHARGER_STATE:-$HOME/.claude/supercharger}/scope/.blocked-commands"
# Isolated python3. Run through a symlink there is no ../hooks: use the installed library.
if [ -f "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh" ]; then . "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh"
elif [ -f "$HOME/.claude/supercharger/hooks/lib-paths.sh" ]; then . "$HOME/.claude/supercharger/hooks/lib-paths.sh"; fi
PROJECTS="$HOME/.claude/projects"
EXAMPLES=3
while [ $# -gt 0 ]; do
  case "$1" in
    --ledger) LEDGER="$2"; shift 2 ;;
    --projects) PROJECTS="$2"; shift 2 ;;
    --examples) EXAMPLES="$2"; shift 2 ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    *) echo "fp-triage: unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -f "$LEDGER" ] || { echo "fp-triage: no ledger at $LEDGER" >&2; exit 1; }

# shellcheck source=hooks/lib-secret-patterns.sh
. "$REPO_DIR/hooks/lib-secret-patterns.sh"
PATTERNS=$(mktemp)
trap 'rm -f "$PATTERNS"' EXIT
printf '%s\n' "${SECRET_PATTERNS[@]}" '[A-Fa-f0-9]{32,}' > "$PATTERNS"

# The guards must run under THIS bash, not whatever `bash` Python finds on PATH.
# Python here is a native Windows program under Git Bash: it cannot open an MSYS
# path (/tmp/..., /usr/bin/bash). Hand it Windows paths (Windows CI, 2026-09-30).
_w() { if command -v cygpath >/dev/null 2>&1; then cygpath -w -- "$1"; else printf '%s' "$1"; fi; }
FPT_REPO="$(_w "$REPO_DIR")" FPT_LEDGER="$(_w "$LEDGER")" FPT_PROJECTS="$(_w "$PROJECTS")" \
FPT_EXAMPLES="$EXAMPLES" FPT_PATTERNS="$(_w "$PATTERNS")" FPT_BASH="$(_w "${FPT_BASH:-${BASH:-bash}}")" \
python3 "$(_w "$REPO_DIR/tools/fp-triage.py")"
