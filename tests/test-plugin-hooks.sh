#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

GEN="$REPO_DIR/tools/gen-plugin-hooks.sh"
HOOKS_JSON="$REPO_DIR/hooks/hooks.json"

echo "=== Plugin hooks.json Emitter Tests ==="

begin_test "gen-plugin-hooks: committed hooks/hooks.json is up to date"
OUT=$(bash "$GEN" --check 2>&1)
if [ $? -eq 0 ]; then pass; else fail "stale — run gen-plugin-hooks.sh: $OUT"; fi

begin_test "hooks.json: valid JSON wrapped in top-level 'hooks' object"
if python3 -c "import sys, json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if isinstance(d.get('hooks'),dict) else 1)" "$HOOKS_JSON" 2>/dev/null; then
  pass
else
  fail "hooks.json is not {\"hooks\": {...}}"
fi

begin_test "hooks.json: every command uses \${CLAUDE_PLUGIN_ROOT}, none reference \$HOME"
BAD=$(python3 -c "
import json, sys
d=json.load(open(sys.argv[1]))
bad=[]
for ev,entries in d['hooks'].items():
    for e in entries:
        for h in e.get('hooks',[]):
            c=h.get('command','')
            if '\${CLAUDE_PLUGIN_ROOT}' not in c or '/.claude/supercharger' in c or '\$HOME' in c:
                bad.append(ev+': '+c)
print('\n'.join(bad))
" "$HOOKS_JSON" 2>/dev/null)
if [ -z "$BAD" ]; then pass; else fail "bad commands: $BAD"; fi

begin_test "hooks.json: \${CLAUDE_PLUGIN_ROOT} is double-quoted for space-safety"
UNQUOTED=$(python3 -c "
import json, sys
d=json.load(open(sys.argv[1]))
bad=[c for ev,es in d['hooks'].items() for e in es for h in e.get('hooks',[])
     for c in [h.get('command','')] if c and '\"\${CLAUDE_PLUGIN_ROOT}\"' not in c]
print('\n'.join(bad))
" "$HOOKS_JSON" 2>/dev/null)
if [ -z "$UNQUOTED" ]; then pass; else fail "unquoted plugin-root: $UNQUOTED"; fi

begin_test "hooks.json: registration count matches get_hooks_for_mode (no drift)"
# shellcheck source=lib/hooks.sh
. "$REPO_DIR/lib/hooks.sh"
# The installer-only PreSkillShellCommand entries are not part of the plugin file.
TUPLES=$(SUPERCHARGER_EMIT_ALL=1 get_hooks_for_mode "full" "true" '"${CLAUDE_PLUGIN_ROOT}"/hooks' | grep -v '^PreSkillShellCommand|' | grep -c .)
ENTRIES=$(python3 -c "import sys, json; d=json.load(open(sys.argv[1])); print(sum(len(v) for v in d['hooks'].values()))" "$HOOKS_JSON")
if [ "$TUPLES" = "$ENTRIES" ]; then pass; else fail "tuples=$TUPLES json=$ENTRIES"; fi

begin_test "R10 hooks.json has no PreSkillShellCommand entry and equals the generator's output"
# One fixed file cannot be version-gated, so the plugin edition leaves the event out.
if ! grep -q 'PreSkillShellCommand' "$REPO_DIR/hooks/hooks.json" \
   && bash "$REPO_DIR/tools/gen-plugin-hooks.sh" --check >/dev/null 2>&1; then pass
else fail "event present or hooks.json stale"; fi

begin_test "hooks.json: async / asyncRewake flags survive the emit"
if python3 -c "
import json, sys
d=json.load(open(sys.argv[1]))
flat=[h for es in d['hooks'].values() for e in es for h in e.get('hooks',[])]
assert any(h.get('async') for h in flat), 'no async'
assert any(h.get('asyncRewake') for h in flat), 'no asyncRewake'
" "$HOOKS_JSON" 2>/dev/null; then pass; else fail "a flag class was dropped in emit"; fi

begin_test "no registration uses 'if' with a bare glob — that dialect matches nothing"
# v2.26.85 dropped `if` from the two git registrations. v2.26.86 corrects WHY.
#
# Measured live: git-safety (force-push) and git-remote-guard (remote exfiltration)
# were inert on every classic install since 6fc897b. `git push --force origin main`
# was not blocked; the same installed hook invoked directly returns rc=2.
#
# The cause was OURS, not a broken feature. `if` takes PERMISSION RULE syntax —
# "Bash(git *)", "Edit(*.ts)" — and we passed the bare glob "git *". Same class as
# v2.24.5's bare `mcp__` matcher: a filter in the wrong dialect matches nothing,
# fires nothing, errors nothing.
#
# This asserts the SHAPE, not a ban: an `if` value must look like Tool(pattern).
# A bare glob is the specific mistake that cost two guards, and it is silent, so
# it gets a test. Anyone adding one must still verify on a LIVE session that the
# gated hook fires — reading the syntax off the docs is what produced the bug.
GATED=$(python3 -c "
import json, re, sys
d=json.load(open(sys.argv[1]))
bad=[]
for es in d['hooks'].values():
    for e in es:
        for h in e.get('hooks',[]):
            cond=h.get('if')
            # Permission rule syntax is Tool(pattern); anything else silently
            # matches nothing, which is the failure this pins.
            if cond and not re.match(r'^[A-Za-z_][A-Za-z0-9_]*\(.*\)$', cond.strip()):
                bad.append(h.get('command','?').split('/')[-1].split()[0] + '=' + cond)
print(' '.join(bad))
" "$HOOKS_JSON" 2>/dev/null)
[ -z "$GATED" ] && pass || fail "if not in Tool(pattern) form — matches nothing, hook is inert: $GATED"

begin_test "hooks.json: every hook carries a timeout (CC defaults to 600s)"
# The default is ten minutes, so an unbounded hook that wedges freezes a tool call
# for that long with no indication why. Asserting on EVERY entry, not on presence
# somewhere: one un-timed hook on the hot path is the whole problem.
if python3 -c "
import json, sys
d=json.load(open(sys.argv[1]))
flat=[h for es in d['hooks'].values() for e in es for h in e.get('hooks',[])]
missing=[h['command'] for h in flat if not isinstance(h.get('timeout'), int)]
assert not missing, 'no timeout on: %s' % missing[:3]
" "$HOOKS_JSON" 2>/dev/null; then pass; else fail "at least one hook has no timeout"; fi

begin_test "hooks.json: blocking hooks get the tight cap, async hooks the loose one"
# Two tiers because they fail differently — a blocking hook stalls the user, an
# async one stalls nobody. A single value would either strangle the async scanners
# or leave the hot path effectively unbounded.
if python3 -c "
import json, sys
d=json.load(open(sys.argv[1]))
flat=[h for es in d['hooks'].values() for e in es for h in e.get('hooks',[])]
for h in flat:
    want = 120 if (h.get('async') or h.get('asyncRewake')) else (30 if h.get('onFailure') == 'block' else 15)
    assert h.get('timeout') == want, (h['command'], h.get('timeout'), want)
assert any(h['timeout'] == 15 for h in flat) and any(h['timeout'] == 120 for h in flat)
" "$HOOKS_JSON" 2>/dev/null; then pass; else fail "timeout tier wrong for at least one hook"; fi

begin_test "hooks.json: onFailure block guards get 30s, other sync hooks 15s, async 120s"
if python3 -c "
import json, sys
d=json.load(open(sys.argv[1]))
flat=[h for es in d['hooks'].values() for e in es for h in e.get('hooks',[])]
sync=[h for h in flat if not (h.get('async') or h.get('asyncRewake'))]
assert set(h.get('timeout') for h in sync if h.get('onFailure') == 'block') == {30}
assert set(h.get('timeout') for h in sync if h.get('onFailure') != 'block') == {15}
assert set(h.get('timeout') for h in flat if h not in sync) == {120}
saf=[h.get('timeout') for h in flat if '/safety.sh' in h.get('command','')]
assert saf and set(saf) == {30}, saf
" "$HOOKS_JSON" 2>/dev/null; then pass; else fail "blocking guard tier is not 30/15/120"; fi

# The real CLI validator only runs where it is installed — but the ASSERTION is
# always emitted. v2.24.11: `begin_test` used to live inside the `if`, so on a
# machine without the CLI this test silently did not exist. That made the suite
# TOTAL environment-dependent (present on a dev mac, absent on the CI runner),
# and the README tests-badge check compares that total exactly — so CI could not
# be green on both platforms at once. Reporting the skip keeps the count stable
# and keeps the skip visible, which is the point of test-orphan-registration.
begin_test "claude plugin validate: hooks.json passes schema (warnings OK)"
if command -v claude >/dev/null 2>&1; then
  OUT=$(claude plugin validate "$REPO_DIR" 2>&1)
  if echo "$OUT" | grep -qiE 'hooks\.json.*(error|invalid)'; then
    fail "validator flagged hooks.json: $OUT"
  else
    pass
  fi
else
  echo "    (skipped: claude CLI not installed — schema not validated here)"
  pass
fi

echo ""
echo "=== Prompt-Layer Inject Tests (Phase 3) ==="

INJECT="$REPO_DIR/hooks/prompt-layer-inject.sh"

begin_test "prompt-layer-inject: plugin runtime emits additionalContext with the layer"
DATA=$(mktemp -d)
OUT=$(printf '{"session_id":"t","source":"startup"}' | CLAUDE_PLUGIN_ROOT="$REPO_DIR" CLAUDE_PLUGIN_DATA="$DATA" bash "$INJECT" 2>/dev/null)
if printf '%s' "$OUT" | python3 -c "
import sys,json
d=json.load(sys.stdin)
c=d['hookSpecificOutput']['additionalContext']
assert d['hookSpecificOutput']['hookEventName']=='SessionStart'
assert 'Claude Supercharger' in c and 'Token Economy' in c
assert '{{' not in c, 'unfilled placeholder'
" 2>/dev/null; then pass; else fail "bad/empty additionalContext: $OUT"; fi
rm -rf "$DATA"

begin_test "prompt-layer-inject: installer runtime (no CLAUDE_PLUGIN_ROOT) is a no-op"
OUT=$(printf '{"session_id":"t"}' | env -u CLAUDE_PLUGIN_ROOT -u CLAUDE_PLUGIN_DATA bash "$INJECT" 2>/dev/null || true)
if [ -z "$OUT" ]; then pass; else fail "expected no output under installer, got: $OUT"; fi

begin_test "prompt-layer-inject: SUPERCHARGER_TIER selects the tier snippet"
DATA=$(mktemp -d)
MARK=$(head -3 "$REPO_DIR/configs/economy/minimal.md" | tail -1)
OUT=$(printf '{"session_id":"t"}' | CLAUDE_PLUGIN_ROOT="$REPO_DIR" CLAUDE_PLUGIN_DATA="$DATA" SUPERCHARGER_TIER=minimal bash "$INJECT" 2>/dev/null \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['hookSpecificOutput']['additionalContext'])" 2>/dev/null)
if printf '%s' "$OUT" | grep -qF "$MARK"; then pass; else fail "minimal tier snippet not injected"; fi
rm -rf "$DATA"

# Regression: the active role's rules file must be injected, not just the role NAME
# (bug fixed 2.17: prompt-layer-inject only filled {{ROLES}} and never read configs/roles/<role>.md).
begin_test "prompt-layer-inject: injects the active role's rules (configs/roles/<role>.md)"
DATA=$(mktemp -d)
OUT=$(printf '{"session_id":"t"}' | CLAUDE_PLUGIN_ROOT="$REPO_DIR" CLAUDE_PLUGIN_DATA="$DATA" CLAUDE_PLUGIN_OPTION_ROLE=writer bash "$INJECT" 2>/dev/null \
  | python3 -c "import sys,json; print(json.load(sys.stdin)['hookSpecificOutput']['additionalContext'])" 2>/dev/null)
# "## Communication Style" is a stable, ASCII-only heading unique to configs/roles/writer.md.
if printf '%s' "$OUT" | grep -qF "## Communication Style"; then pass; else fail "writer role rules not injected (only the name?)"; fi
rm -rf "$DATA"

report
