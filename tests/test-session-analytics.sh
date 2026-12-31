#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

TOOL="$REPO_DIR/tools/session-analytics.sh"

echo "=== Session Analytics Tests ==="

begin_test "session-analytics: script exists and is executable"
if [ -f "$TOOL" ] && [ -x "$TOOL" ]; then
  pass
else
  fail "expected $TOOL to exist and be executable"
fi

begin_test "session-analytics: --help exits 0"
bash "$TOOL" --help >/dev/null 2>&1
assert_exit_code 0 $? && pass

begin_test "session-analytics: missing projects dir exits 0 with message"
OUTPUT=$(bash "$TOOL" --projects /nonexistent/path 2>&1)
EXIT_CODE=$?
if [ "$EXIT_CODE" -eq 0 ] && echo "$OUTPUT" | grep -qi "no session data"; then
  pass
else
  fail "expected exit 0 and 'no session data' message, got exit $EXIT_CODE: $OUTPUT"
fi

begin_test "session-analytics: synthetic fixture produces correct cost"
TMPDIR_FIXTURE=$(mktemp -d)
mkdir -p "$TMPDIR_FIXTURE/proj-foo"
# 1 assistant turn: input=1,000,000 tokens, all others 0
# Expected cost: 1000000 * $3.00/1M = $3.00
cat > "$TMPDIR_FIXTURE/proj-foo/session1.jsonl" << 'JSONL'
{"type":"user","timestamp":"2026-04-21T10:00:00Z","message":{"content":"hello"}}
{"type":"assistant","timestamp":"2026-04-21T10:00:01Z","message":{"usage":{"input_tokens":1000000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}}
JSONL

OUTPUT=$(bash "$TOOL" --projects "$TMPDIR_FIXTURE" --days 7 2>&1)
if echo "$OUTPUT" | grep -qE '\$\s*3\.00'; then
  pass
else
  fail "expected \$3.00 in output, got: $OUTPUT"
fi
rm -rf "$TMPDIR_FIXTURE"

begin_test "session-analytics: cache hit rate calculation"
TMPDIR_FIXTURE=$(mktemp -d)
mkdir -p "$TMPDIR_FIXTURE/proj-bar"
# input=1,000,000  cache_read=1,000,000  → cache% = 50%
cat > "$TMPDIR_FIXTURE/proj-bar/session1.jsonl" << 'JSONL'
{"type":"user","timestamp":"2026-04-21T10:00:00Z","message":{"content":"hello"}}
{"type":"assistant","timestamp":"2026-04-21T10:00:01Z","message":{"usage":{"input_tokens":1000000,"cache_creation_input_tokens":0,"cache_read_input_tokens":1000000,"output_tokens":0}}}
JSONL

OUTPUT=$(bash "$TOOL" --projects "$TMPDIR_FIXTURE" --days 7 2>&1)
if echo "$OUTPUT" | grep -qE '50%'; then
  pass
else
  fail "expected 50% cache hit rate in output, got: $OUTPUT"
fi
rm -rf "$TMPDIR_FIXTURE"

begin_test "session-analytics: zero-turn sessions excluded"
TMPDIR_FIXTURE=$(mktemp -d)
mkdir -p "$TMPDIR_FIXTURE/proj-empty"
# File has only user turns, no assistant usage
cat > "$TMPDIR_FIXTURE/proj-empty/session1.jsonl" << 'JSONL'
{"type":"user","timestamp":"2026-04-21T10:00:00Z","message":{"content":"hello"}}
{"type":"user","timestamp":"2026-04-21T10:00:01Z","message":{"content":"world"}}
JSONL

OUTPUT=$(bash "$TOOL" --projects "$TMPDIR_FIXTURE" --days 7 2>&1)
# Should show "No session data found" (Python block exits when grand sessions == 0)
if echo "$OUTPUT" | grep -qi "no session data"; then
  pass
else
  fail "expected zero sessions excluded message, got: $OUTPUT"
fi
rm -rf "$TMPDIR_FIXTURE"

# With CDPATH set, `cd` to a relative folder prints it, which doubled the hooks
# path and priced every response at the flat rate ($3, not Opus 4.1's $15).
# token-report has no test file of its own, so its row is here too.
OPUS='{"type":"assistant","timestamp":"2026-04-21T10:00:01Z","message":{"id":"a","model":"claude-opus-4-1","usage":{"input_tokens":1000000,"output_tokens":0}}}'
TMPDIR_FIXTURE=$(mktemp -d)
mkdir -p "$TMPDIR_FIXTURE/.claude/projects/-x-proj"
printf '%s\n' "$OPUS" > "$TMPDIR_FIXTURE/.claude/projects/-x-proj/s.jsonl"

begin_test "session-analytics: CDPATH does not break model pricing"
OUTPUT=$(cd "$REPO_DIR" && HOME="$TMPDIR_FIXTURE" CDPATH="$REPO_DIR" \
  bash tools/session-analytics.sh --projects "$TMPDIR_FIXTURE/.claude/projects" 2>&1)
echo "$OUTPUT" | grep -qE '\$ *15\.00' && pass || fail "expected \$15.00, got: $OUTPUT"

begin_test "token-report: CDPATH does not break model pricing"
OUTPUT=$(cd "$REPO_DIR" && HOME="$TMPDIR_FIXTURE" CDPATH="$REPO_DIR" \
  bash tools/token-report.sh --project /x/proj 2>&1)
echo "$OUTPUT" | grep -qE '\$ *15\.00' && pass || fail "expected \$15.00, got: $OUTPUT"
rm -rf "$TMPDIR_FIXTURE"

report
