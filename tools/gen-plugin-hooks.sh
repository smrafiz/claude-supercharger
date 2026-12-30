#!/usr/bin/env bash
# Claude Supercharger — Plugin hooks.json generator
#
# Emits hooks/hooks.json for the PLUGIN runtime from the single source of truth
# (get_hooks_for_mode in lib/hooks.sh) — the same tuple list the installer merges
# into settings.json, so the two channels never drift.
#
# Differences from the installer's merge_hooks_into_settings:
#   - command paths use ${CLAUDE_PLUGIN_ROOT}/hooks/<name>.sh (not $HOME/...)
#   - no SUPERCHARGER_TAG suffix (every hook here belongs to the plugin)
#   - no statusLine / env / attribution side-writes (a plugin cannot set those;
#     they are the documented casualties in docs/PLUGIN-DISTRIBUTION-PLAN.md §5)
#   - the full hook set is emitted (SUPERCHARGER_EMIT_ALL=1): the plugin ships full
#     mode and optional hooks self-gate at runtime, per the plan's Phase 2 decision.
#
# Usage: bash tools/gen-plugin-hooks.sh          # writes hooks/hooks.json
#        bash tools/gen-plugin-hooks.sh --check   # verify committed file is current (CI)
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

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT="$REPO_DIR/hooks/hooks.json"

# shellcheck source=lib/hooks.sh
. "$REPO_DIR/lib/hooks.sh"

# Plugin ships the full set; developer hooks + opt-in hooks are included and
# self-gate at runtime. Literal ${CLAUDE_PLUGIN_ROOT} so the runtime expands it.
# Shell-form commands wrap the var in double quotes per the plugins-reference
# ("In shell-form hooks ... wrap it in double quotes") so a plugin install path
# containing spaces still resolves to a single argument.
HOOKS_LIST=$(SUPERCHARGER_EMIT_ALL=1 get_hooks_for_mode "full" "true" '"${CLAUDE_PLUGIN_ROOT}"/hooks')
# hooks.json is one fixed file, so it cannot be version-gated: the plugin edition
# does not register PreSkillShellCommand (Claude Code before 2.1.332 rejects it).
HOOKS_LIST=$(printf '%s\n' "$HOOKS_LIST" | grep -v '^PreSkillShellCommand|')

GENERATED=$(HOOKS_INPUT="$HOOKS_LIST" python3 <<'PYEOF'
import json, os, sys

hooks_input = os.environ['HOOKS_INPUT']
events = {}


def normalize_mcp_matcher(m):
    """v2.24.5 — MCP matchers must be regex, not exact.

    A matcher of only [A-Za-z0-9_,| -] is an EXACT match (optionally a list);
    anything else is an unanchored regex. "mcp__" therefore matched a tool named
    literally "mcp__" and never fired, silently disabling every MCP-matched hook.
    Real tool names are mcp__<server>__<tool>, so each prefix needs ".*".

    Runs AFTER the '|' split — alternation is also '|'. Non-mcp matchers are
    returned untouched so plain lists stay exact-match.

    Byte-identical to the copy in lib/hooks.sh; tests assert the emitters agree.
    """
    if 'mcp__' not in m:
        return m
    toks = [t for t in m.split(',') if t]
    return '|'.join(t + '.*' if t.startswith('mcp__') else t for t in toks)


EXACT_MATCHER_CHARS = set(
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_,| -')


def commas_to_pipes(event, m):
    """v2.29.2 — comma matcher lists are inert before Claude Code v2.1.191.

    Comma and pipe are the same exact-list mode, but the docs put a version
    floor on the comma form only ("Comma separators and the surrounding
    whitespace tolerance require Claude Code v2.1.191 or later"). Below that,
    every comma-list matcher we emit selects nothing and reports nothing —
    the guardrails vanish silently (anthropics/claude-code#69970).

    Rewriting to pipes is back-compat only; semantics are unchanged.

    PreToolUse/PostToolUse/PostToolUseFailure, plus FileChanged. v4.1.31: FileChanged was excluded on
    the belief that it "matches file PATHS"; the binary says otherwise. Claude Code
    splits a FileChanged matcher on "|" to build its watch list and tests it as a
    regex against the BASENAME, so a comma list watched one nonexistent path and
    matched nothing: file-watcher never fired. Notification keeps its own
    vocabulary. The charset test keeps tool matchers off regex forms, where | is
    alternation rather than a list separator.

    Logic-identical to the copy in lib/hooks.sh; tests assert the emitters agree.
    """
    if event == 'FileChanged' and ',' in m:
        return '|'.join(t.strip() for t in m.split(',') if t.strip())
    if event not in ('PreToolUse', 'PostToolUse', 'PostToolUseFailure', 'PreSkillShellCommand'):
        return m
    if ',' not in m or set(m) - EXACT_MATCHER_CHARS:
        return m
    return '|'.join(t.strip() for t in m.split(',') if t.strip())


for line in hooks_input.strip().split('\n'):
    if not line.strip():
        continue
    parts = line.split('|', 4)
    event = parts[0]
    matcher = commas_to_pipes(
        event, normalize_mcp_matcher(parts[1] if len(parts) > 1 else ''))
    command = parts[2] if len(parts) > 2 else ''
    flags = parts[3] if len(parts) > 3 else ''
    if_pattern = parts[4] if len(parts) > 4 else ''

    inner = {'type': 'command', 'command': command}
    flag_list = [f.strip() for f in flags.split(',') if f.strip()]
    if 'async' in flag_list:
        inner['async'] = True
    if 'asyncRewake' in flag_list:
        inner['asyncRewake'] = True
    # v2.26.8: cap every hook. Claude Code defaults command hooks to 600s, so one
    # wedged hook — hung network call, stuck python, slow NFS stat — freezes a tool
    # call for ten minutes with the agent unable to proceed and no indication why.
    # Two tiers because the two kinds fail differently: a BLOCKING hook stalls the
    # user, so its cap is deliberately tight (measured hook work is under 10ms, so
    # 15s is three orders of magnitude of headroom); an async hook stalls nobody and
    # some legitimately run long (update-check does network, code-security-scanner
    # runs a python scan). Kept in sync with lib/hooks.sh - a test asserts the two
    # emitters agree.
    # Guards registered with block get 30s, so a loaded machine does not time them out.
    inner['timeout'] = 120 if ('async' in flag_list or 'asyncRewake' in flag_list) else (
        30 if 'block' in flag_list else 15)
    if if_pattern:
        inner['if'] = if_pattern
    # Static file, so no version gate: `claude plugin validate` accepts an unknown hook
    # key, so a Claude Code older than 2.1.295 ignores the field. Verified live on
    # 2.1.302 (2026-10-20): a plugin hook exiting 1 with this field blocked the call.
    if 'block' in flag_list:
        inner['onFailure'] = 'block'

    entry = {'hooks': [inner]}
    if matcher:
        entry['matcher'] = matcher

    events.setdefault(event, []).append(entry)

doc = {'hooks': events}
# v2.27.39: write BYTES, not text. Windows python's text-mode stdout translates
# every newline to CRLF on the way out, so the generated form differed from the
# committed LF file on EVERY line — which is exactly what the runner's staleness
# diff showed (1,29c1,29 with visually identical content). The read side already
# normalises via universal newlines; it was only the write that re-added the CR.
sys.stdout.buffer.write((json.dumps(doc, indent=2) + '\n').encode('utf-8'))
PYEOF
)

if [[ "${1:-}" == "--check" ]]; then
  if [[ ! -f "$OUT" ]]; then
    echo "hooks/hooks.json is missing — run: bash tools/gen-plugin-hooks.sh" >&2
    exit 1
  fi
  # v2.27.37: show WHAT differs, not just that something does. This check
  # fails only on the Windows runner, where the diff is the whole question and
  # a bare 'stale' is unactionable from another platform. Bounded so a large
  # divergence cannot flood the log.
  _GPH_DIFF=$(diff <(printf '%s\n' "$GENERATED") "$OUT" 2>&1 | head -40 || true)
  if [ -n "$_GPH_DIFF" ]; then
    echo "hooks/hooks.json is stale — regenerate: bash tools/gen-plugin-hooks.sh" >&2
    echo "--- diff: generated (<) vs committed (>) , first 40 lines ---" >&2
    printf '%s\n' "$_GPH_DIFF" >&2
    exit 1
  fi
  echo "hooks/hooks.json is up to date."
  exit 0
fi

printf '%s\n' "$GENERATED" > "$OUT"
echo "Wrote $OUT ($(printf '%s\n' "$HOOKS_LIST" | grep -c . ) hook registrations)"
