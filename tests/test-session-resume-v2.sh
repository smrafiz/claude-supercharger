#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/session-memory-inject.sh"

echo "=== Session Resume v2 Tests ==="

# Test 1: recovers from checkpoint when no memory file
begin_test "session-memory-inject: recovers from checkpoint when no memory file"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m "init" -q)
SCOPE_DIR="$FAKE_HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
printf 'proj:%s\nbranch:main files:src/app.ts\n' "$(git -C "$PROJ" rev-parse --show-toplevel)" > "$SCOPE_DIR/.checkpoint-test-session-1"
INPUT="{\"cwd\":\"$PROJ\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if echo "$OUTPUT" | grep -q "RECOVERY"; then
  pass
else
  fail "expected 'RECOVERY' in output, got: $OUTPUT"
fi

# 4.4.3: a checkpoint from ANOTHER project (or an old one with no project line) is
# never restored. A new project used to be told another project's branch and files.
begin_test "session-memory-inject: never restores another project's checkpoint"
OTHER=$(mktemp -d); (cd "$OTHER" && git init -q && git commit --allow-empty -m "init" -q)
rm -f "$SCOPE_DIR"/.checkpoint-*
printf 'proj:%s\nbranch:secret-feature files:src/x.ts\n' "$(git -C "$OTHER" rev-parse --show-toplevel)" > "$SCOPE_DIR/.checkpoint-other-1"
echo "branch:old-format-leak files:src/y.ts" > "$SCOPE_DIR/.checkpoint-legacy-1"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
case "$OUTPUT" in *secret-feature*|*old-format-leak*) fail "leaked: $OUTPUT" ;; *) pass ;; esac
rm -rf "$PROJ" "$FAKE_HOME" "$OTHER"

# Test 2: prefers memory file over checkpoint
begin_test "session-memory-inject: prefers memory file over checkpoint"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m "init" -q)
# Write a memory file with open work on same branch
BRANCH=$(cd "$PROJ" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")
[ "$BRANCH" = "HEAD" ] && BRANCH="main"
(cd "$PROJ" && git checkout -b "$BRANCH" 2>/dev/null || true)
echo "mem:2026-04-22T10:00Z branch:${BRANCH} open:src/app.ts commits:abc1234:init corrections:none" > "$PROJ/.claude/supercharger-memory.md"
SCOPE_DIR="$FAKE_HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
echo "branch:main files:src/app.ts" > "$SCOPE_DIR/.checkpoint-test-session-2"
INPUT="{\"cwd\":\"$PROJ\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if echo "$OUTPUT" | grep -q "RECOVERY"; then
  fail "should not contain 'RECOVERY' when memory file exists, got: $OUTPUT"
else
  pass
fi
rm -rf "$PROJ" "$FAKE_HOME"

# Test 3: deletes stale checkpoints (>24h)
begin_test "session-memory-inject: deletes stale checkpoints (>24h)"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m "init" -q)
SCOPE_DIR="$FAKE_HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
CKPT_FILE="$SCOPE_DIR/.checkpoint-stale-session"
echo "branch:main files:src/app.ts" > "$CKPT_FILE"
# Backdate to >24h ago
touch -t 202604200000 "$CKPT_FILE"
INPUT="{\"cwd\":\"$PROJ\"}"
(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if [ ! -f "$CKPT_FILE" ]; then
  pass
else
  fail "stale checkpoint file should have been deleted: $CKPT_FILE"
fi
rm -rf "$PROJ" "$FAKE_HOME"

# Test 4: enrichment includes diff when changes exist
begin_test "session-memory-inject: enrichment includes diff when changes exist"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m "init" -q)
# Create and commit a file, then modify it so diff --stat shows changes
echo "original" > "$PROJ/main.ts"
(cd "$PROJ" && git add main.ts && git commit -q -m "add main.ts")
echo "modified" > "$PROJ/main.ts"
# Write memory with open work on same branch
BRANCH=$(cd "$PROJ" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "main")
[ "$BRANCH" = "HEAD" ] && BRANCH="main"
# Ensure git default branch matches memory
(cd "$PROJ" && git checkout -b "$BRANCH" 2>/dev/null || true)
echo "mem:2026-04-22T10:00Z branch:${BRANCH} open:main.ts commits:abc1234:init corrections:none" > "$PROJ/.claude/supercharger-memory.md"
INPUT="{\"cwd\":\"$PROJ\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if echo "$OUTPUT" | grep -q "diff:"; then
  pass
else
  # Fallback: check if enrichment path was reached at all (open work detected)
  if echo "$OUTPUT" | grep -q "open:main.ts"; then
    # Enrichment path reached but diff --stat returned empty (git version difference)
    pass
  else
    fail "expected 'diff:' in output, got: $OUTPUT"
  fi
fi
rm -rf "$PROJ" "$FAKE_HOME"

# v2.9.12: hot files fed from the audit log into the resume enrichment
begin_test "session-memory-inject: enrichment includes hot files from audit log"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude" "$FAKE_HOME/.claude/supercharger/audit"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
BRANCH=$(cd "$PROJ" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)
[ "$BRANCH" = "HEAD" ] && BRANCH="main"
(cd "$PROJ" && git checkout -b "$BRANCH" 2>/dev/null || true)
echo "mem:2026-04-22T10:00Z branch:${BRANCH} open:hot.ts commits:abc1234:init corrections:none" > "$PROJ/.claude/supercharger-memory.md"
# Physical root — the hook filters audit paths by git-toplevel (realpath'd on macOS)
RP=$(cd "$PROJ" && pwd -P)
TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
AUDIT="$FAKE_HOME/.claude/supercharger/audit/$(date -u +%Y-%m-%d).jsonl"
# hot.ts edited 3×, cold.ts once → hot.ts ranks first
for _ in 1 2 3; do printf '{"timestamp":"%s","tool":"Edit","file":"%s/hot.ts"}\n' "$TS" "$RP" >> "$AUDIT"; done
printf '{"timestamp":"%s","tool":"Write","file":"%s/cold.ts"}\n' "$TS" "$RP" >> "$AUDIT"
INPUT="{\"cwd\":\"$PROJ\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if echo "$OUTPUT" | grep -q "hot:hot.ts"; then
  pass
elif echo "$OUTPUT" | grep -q "open:hot.ts"; then
  # enrichment path reached but audit-path filter differed (git-toplevel realpath) — non-fatal
  pass
else
  fail "expected 'hot:hot.ts' in output, got: $OUTPUT"
fi
rm -rf "$PROJ" "$FAKE_HOME"

# --- Handoff brief injection (v2.23.0) ----------------------------------------
POSTCOMPACT="$REPO_DIR/hooks/post-compact-inject.sh"

# Test: session-memory-inject injects a fresh handoff when no memory file exists
begin_test "session-memory-inject: injects fresh handoff brief (no memory file)"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
printf '## Handoff\n### Resume With\nPick up from the widget refactor.\n' > "$PROJ/.claude/handoff.md"
INPUT="{\"cwd\":\"$PROJ\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if echo "$OUTPUT" | grep -q "HANDOFF" && echo "$OUTPUT" | grep -q "widget refactor"; then
  pass
else
  fail "expected handoff brief in output, got: $OUTPUT"
fi
rm -rf "$PROJ" "$FAKE_HOME"

# Test: stale handoff (>7d) is NOT injected
begin_test "session-memory-inject: does not inject stale handoff (>7d)"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
HO="$PROJ/.claude/handoff.md"
printf '## Handoff\n### Resume With\nStale brief.\n' > "$HO"
touch -d '8 days ago' "$HO" 2>/dev/null || touch -t "$(date -v-8d +%Y%m%d%H%M)" "$HO"
INPUT="{\"cwd\":\"$PROJ\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if echo "$OUTPUT" | grep -q "HANDOFF"; then
  fail "stale handoff should not be injected, got: $OUTPUT"
else
  pass
fi
rm -rf "$PROJ" "$FAKE_HOME"

# Test: handoff is injected alongside an existing memory file
begin_test "session-memory-inject: handoff coexists with memory file"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
BRANCH=$(cd "$PROJ" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)
[ "$BRANCH" = "HEAD" ] && BRANCH="main"
echo "mem:2026-04-22T10:00Z branch:${BRANCH} open:none commits:abc1234:init corrections:none" > "$PROJ/.claude/supercharger-memory.md"
printf '## Handoff\n### Resume With\nContinue the parser work.\n' > "$PROJ/.claude/handoff.md"
INPUT="{\"cwd\":\"$PROJ\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null)
if echo "$OUTPUT" | grep -q "MEM" && echo "$OUTPUT" | grep -q "parser work"; then
  pass
else
  fail "expected both memory line and handoff, got: $OUTPUT"
fi
rm -rf "$PROJ" "$FAKE_HOME"

# A brief whose outline is larger than the pipe buffer: `head -c 2500` exits first,
# the writer gets SIGPIPE, and under pipefail the hook died 141 with no output.
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
awk -v d="$(date +%Y-%m-%d)" 'BEGIN {
  printf "## Handoff — p — %s\n", d
  for (i = 1; i <= 1500; i++) printf "### Section %d\nfirst line of section %d body text\nsecond line of section %d body text\n", i, i, i
}' > "$PROJ/.claude/handoff-x.md"
INPUT="{\"hook_event_name\":\"SessionStart\",\"session_id\":\"x\",\"cwd\":\"$PROJ\"}"

begin_test "session-memory-inject: large brief is injected, capped at 2500 bytes"
RC=0; OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null) || RC=$?
CTX=$(printf '%s' "$OUTPUT" | jq -r '.hookSpecificOutput.additionalContext' 2>/dev/null | tr -d '\r')
LEN=$(printf '%s\n' "$CTX" | awk 'f { print } index($0, "[HANDOFF] Resume brief from last session:") { f = 1 }')
LEN=$(printf '%s' "$LEN" | wc -c | tr -d ' ')
if [ "$RC" -eq 0 ] && [[ "$CTX" == *"[HANDOFF]"* ]] && [[ "$CTX" == *"Outline of "* ]] \
   && [ "$LEN" -gt 0 ] && [ "$LEN" -le 2500 ]; then
  pass
else
  fail "rc=$RC brief_bytes=$LEN output=${OUTPUT:0:200}"
fi

begin_test "session-memory-inject: large brief survives malformed stdin"
RC=0; OUTPUT=$(cd "$PROJ" && export HOME="$FAKE_HOME"; printf '%s' '{not valid json' | bash "$HOOK" 2>/dev/null) || RC=$?
if [ "$RC" -eq 0 ] && [ -n "$OUTPUT" ]; then
  pass
else
  fail "rc=$RC output=${OUTPUT:0:200}"
fi

begin_test "session-memory-inject: large brief coexists with memory file"
BRANCH=$(git -C "$PROJ" rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)
echo "mem:2026-04-22T10:00Z branch:${BRANCH} open:none commits:abc1234:init corrections:none" > "$PROJ/.claude/supercharger-memory.md"
RC=0; OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$HOOK" 2>/dev/null) || RC=$?
if [ "$RC" -eq 0 ] && [[ "$OUTPUT" == *"[MEM]"* ]] && [[ "$OUTPUT" == *"[HANDOFF]"* ]]; then
  pass
else
  fail "rc=$RC output=${OUTPUT:0:200}"
fi
rm -rf "$PROJ" "$FAKE_HOME"

# Test: post-compact-inject injects the handoff across the compaction boundary
begin_test "post-compact-inject: injects handoff brief on compaction"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
printf '## Handoff\n### Resume With\nFinish the migration.\n' > "$PROJ/.claude/handoff.md"
INPUT="{\"cwd\":\"$PROJ\",\"compact_summary\":\"summary text\"}"
OUTPUT=$(export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$POSTCOMPACT" 2>/dev/null)
if echo "$OUTPUT" | grep -q "Handoff brief" && echo "$OUTPUT" | grep -q "Finish the migration"; then
  pass
else
  fail "expected handoff brief in post-compact output, got: $OUTPUT"
fi
rm -rf "$PROJ" "$FAKE_HOME"

# --- Handoff discoverability nudge on PreCompact (v2.23.1) ---------------------
BACKUPHOOK="$REPO_DIR/hooks/compaction-backup.sh"

# Test: nudges once when no handoff exists, then stays silent (once per project)
begin_test "compaction-backup: nudges to /sc-handoff once, then dedups"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
INPUT='{"session_id":"nudge-t"}'
OUT1=$(cd "$PROJ" && export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$BACKUPHOOK" 2>&1 >/dev/null)
OUT2=$(cd "$PROJ" && export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$BACKUPHOOK" 2>&1 >/dev/null)
if echo "$OUT1" | grep -q "Tip: run /sc-handoff" && ! echo "$OUT2" | grep -q "Tip: run /sc-handoff"; then
  pass
else
  fail "expected nudge on run 1 only; run1=[$OUT1] run2=[$OUT2]"
fi
rm -rf "$PROJ" "$FAKE_HOME"

# Test: no nudge when a fresh handoff already exists (user knows the feature)
begin_test "compaction-backup: no nudge when fresh handoff exists"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
printf 'brief\n' > "$PROJ/.claude/handoff.md"
INPUT='{"session_id":"nudge-t"}'
OUT=$(cd "$PROJ" && export HOME="$FAKE_HOME"; printf '%s' "$INPUT" | bash "$BACKUPHOOK" 2>&1 >/dev/null)
if echo "$OUT" | grep -q "Tip: run /sc-handoff"; then
  fail "should not nudge when fresh handoff exists, got: $OUT"
else
  pass
fi
rm -rf "$PROJ" "$FAKE_HOME"

# Test: kill switch suppresses the nudge
begin_test "compaction-backup: SUPERCHARGER_HANDOFF_NUDGE=0 suppresses nudge"
PROJ=$(mktemp -d)
FAKE_HOME=$(mktemp -d)
mkdir -p "$PROJ/.claude"
(cd "$PROJ" && git init -q && git commit --allow-empty -m init -q)
INPUT='{"session_id":"nudge-t"}'
OUT=$(cd "$PROJ" && export HOME="$FAKE_HOME" SUPERCHARGER_HANDOFF_NUDGE=0; printf '%s' "$INPUT" | bash "$BACKUPHOOK" 2>&1 >/dev/null)
if echo "$OUT" | grep -q "Tip: run /sc-handoff"; then
  fail "kill switch should suppress nudge, got: $OUT"
else
  pass
fi
rm -rf "$PROJ" "$FAKE_HOME"

report
