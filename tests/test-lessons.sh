#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

RECORD_HOOK="$REPO_DIR/hooks/lesson-record.sh"
RECALL_HOOK="$REPO_DIR/hooks/lesson-recall.sh"

echo "=== Reflexion Memory Tests ==="

export SUPERCHARGER_NO_DEDUP=1
export SUPERCHARGER_TIER=standard

begin_test "lessons: lesson-record.sh exists and is executable"
[ -x "$RECORD_HOOK" ] && pass || fail "lesson-record.sh missing or not executable"

begin_test "lessons: lesson-recall.sh exists and is executable"
[ -x "$RECALL_HOOK" ] && pass || fail "lesson-recall.sh missing or not executable"

begin_test "lessons: record appends jsonl when marker present"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
TRANSCRIPT="$PROJ/.transcript.jsonl"
cat > "$TRANSCRIPT" <<'EOF'
{"type":"user","message":{"content":"npm test fails"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"The issue was a missing dependency. Fixed by adding foo to package.json."}]}}
EOF
INPUT=$(printf '{"cwd":"%s","transcript_path":"%s"}' "$PROJ" "$TRANSCRIPT")
echo "$INPUT" | bash "$RECORD_HOOK" >/dev/null 2>&1 || true
LESSONS_FILE="$PROJ/.claude/supercharger/lessons.jsonl"
[ -s "$LESSONS_FILE" ] && pass || fail "lessons.jsonl not written"
rm -rf "$PROJ"
teardown_test_home

# v2.7.57: lesson-record reads only the transcript TAIL (was a full-file jq -rs
# slurp costing ~550ms/turn on a long session). The last user+assistant must still
# be found and extracted correctly from a LARGE transcript with lots of prior noise.
begin_test "lessons: extracts the last pair from a large transcript (tail-read)"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
TRANSCRIPT="$PROJ/.transcript.jsonl"
: > "$TRANSCRIPT"
for i in $(seq 1 600); do
  printf '%s\n' '{"type":"user","message":{"content":"unrelated earlier chatter no marker here"}}' >> "$TRANSCRIPT"
  printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"just talking, nothing diagnostic in this line at all"}]}}' >> "$TRANSCRIPT"
done
printf '%s\n' '{"type":"user","message":{"content":"the deploy 500s"}}' >> "$TRANSCRIPT"
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"The root cause was a stale env var. Fixed by reloading config."}]}}' >> "$TRANSCRIPT"
INPUT=$(printf '{"cwd":"%s","transcript_path":"%s"}' "$PROJ" "$TRANSCRIPT")
echo "$INPUT" | bash "$RECORD_HOOK" >/dev/null 2>&1 || true
LESSONS_FILE="$PROJ/.claude/supercharger/lessons.jsonl"
if [ -s "$LESSONS_FILE" ] && grep -q "stale env var" "$LESSONS_FILE" && grep -q "the deploy 500s" "$LESSONS_FILE"; then
  pass
else
  fail "tail-read missed the last pair in a large transcript: $(tail -1 "$LESSONS_FILE" 2>/dev/null)"
fi
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: record skipped when no marker"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
TRANSCRIPT="$PROJ/.transcript.jsonl"
cat > "$TRANSCRIPT" <<'EOF'
{"type":"user","message":{"content":"hello"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"Hi there. How can I help?"}]}}
EOF
INPUT=$(printf '{"cwd":"%s","transcript_path":"%s"}' "$PROJ" "$TRANSCRIPT")
echo "$INPUT" | bash "$RECORD_HOOK" >/dev/null 2>&1 || true
LESSONS_FILE="$PROJ/.claude/supercharger/lessons.jsonl"
[ ! -s "$LESSONS_FILE" ] && pass || fail "lessons.jsonl unexpectedly written without marker"
rm -rf "$PROJ"
teardown_test_home

# v2.7.18: quality gate — reject parenthetical asides, fragments, and the
# assistant NARRATING about debugging; accept declarative findings.
_lesson_rec() {  # $1=assistant text -> echoes "recorded" or "skipped"
  local proj; proj=$(mktemp -d); mkdir -p "$proj/.claude/supercharger"
  local tr="$proj/.transcript.jsonl"
  python3 -c 'import json; print(json.dumps({"type":"user","message":{"content":"debug q"}}))' > "$tr"
  python3 -c 'import json,sys; print(json.dumps({"type":"assistant","message":{"content":[{"type":"text","text":sys.argv[1]}]}}))' "$1" >> "$tr"
  printf '{"cwd":"%s","transcript_path":"%s"}' "$proj" "$tr" | bash "$RECORD_HOOK" >/dev/null 2>&1 || true
  [ -s "$proj/.claude/supercharger/lessons.jsonl" ] && echo recorded || echo skipped
  rm -rf "$proj"
}

begin_test "lessons: rejects parenthetical aside '(root cause)'"
setup_test_home
[ "$(_lesson_rec 'The offset drifted past EOF (root cause).')" = "skipped" ] && pass || fail "parenthetical aside should be skipped"
teardown_test_home

begin_test "lessons: rejects assistant narration (first-person)"
setup_test_home
[ "$(_lesson_rec "I cannot pin the root cause down from inside the live session without making it worse.")" = "skipped" ] && pass || fail "first-person narration should be skipped"
teardown_test_home

begin_test "lessons: records a declarative finding (full sentence)"
setup_test_home
[ "$(_lesson_rec 'Root cause: Claude Code sends the session cwd in workspace.current_dir, not cwd.')" = "recorded" ] && pass || fail "declarative finding should be recorded"
teardown_test_home

begin_test "lessons: does not false-reject sentences containing it/is/in"
setup_test_home
[ "$(_lesson_rec 'The problem was that it is reading the wrong field and the value is empty in every call.')" = "recorded" ] && pass || fail "case-sensitive I check must not catch it/is/in"
teardown_test_home

# v4.1.15: junk found in a real lessons.jsonl — a fenced /sc-status dashboard
# (self-feeding: it prints lessons containing "root cause"), a markdown table,
# a conversational "turns out", and versions/prices recorded as files.
begin_test "lessons: ignores a marker inside a fenced block (dashboard self-feed)"
setup_test_home
_FENCE=$(printf '\140\140\140')  # backticks built at runtime: literal ones in "..." would run
[ "$(_lesson_rec "$_FENCE
=== Claude Supercharger === Tier : minimal
  - Memory trimmed and the index-bloat root cause fixed and verified today
$_FENCE")" = "skipped" ] && pass || fail "fenced dashboard recorded as a lesson"
teardown_test_home

begin_test "lessons: ignores a marker inside a table row"
setup_test_home
[ "$(_lesson_rec "Standing state:
| item | state |
|---|---|
| root cause | normalize_cmd space-collapse loop in the hot path |")" = "skipped" ] && pass || fail "table row recorded as a lesson"
teardown_test_home

begin_test "lessons: 'turns out' hedge is not a finding"
setup_test_home
[ "$(_lesson_rec "Say the word if that turns out to be one too many for this release.")" = "skipped" ] && pass || fail "conversational hedge recorded"
teardown_test_home

begin_test "lessons: sentence stops at a line break; versions are not files"
setup_test_home
PROJ=$(mktemp -d); mkdir -p "$PROJ/.claude/supercharger"; TR="$PROJ/.t.jsonl"
python3 -c 'import json; print(json.dumps({"type":"user","message":{"content":"q"}}))' > "$TR"
python3 -c 'import json; print(json.dumps({"type":"assistant","message":{"content":[{"type":"text","text":"Session net: v4.1.2 shipped, cost 243.79\n- **Root cause**: update.sh compared the repo to itself on every run"}]}}))' >> "$TR"
printf '{"cwd":"%s","transcript_path":"%s"}' "$PROJ" "$TR" | bash "$RECORD_HOOK" >/dev/null 2>&1 || true
L=$(cat "$PROJ/.claude/supercharger/lessons.jsonl" 2>/dev/null)
if echo "$L" | jq -e '(.lesson | startswith("Root cause")) and (.files == ["update.sh"])' >/dev/null 2>&1; then pass
else fail "bad record: $L"; fi
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: SUPERCHARGER_LESSONS=0 disables record"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
TRANSCRIPT="$PROJ/.transcript.jsonl"
cat > "$TRANSCRIPT" <<'EOF'
{"type":"user","message":{"content":"test failing"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"The issue was a missing import. Fixed by adding it."}]}}
EOF
INPUT=$(printf '{"cwd":"%s","transcript_path":"%s"}' "$PROJ" "$TRANSCRIPT")
SUPERCHARGER_LESSONS=0 bash -c "echo '$INPUT' | bash $RECORD_HOOK" >/dev/null 2>&1 || true
LESSONS_FILE="$PROJ/.claude/supercharger/lessons.jsonl"
[ ! -s "$LESSONS_FILE" ] && pass || fail "lessons.jsonl written despite SUPERCHARGER_LESSONS=0"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: recall injects matching lesson at standard tier"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"npm test fails: missing module foo","fix":"added foo to package.json","files":["package.json"],"lesson":"STANDARD_MARKER new imports require explicit dep add","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "npm test cannot find module foo")
OUT=$(SUPERCHARGER_TIER=standard bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'STANDARD_MARKER' && pass || fail "no lesson in standard recall output: $OUT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: recall outputs nothing when no match"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"npm test fails","fix":"x","files":[],"lesson":"y","recall":"npm test fails missing","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "completely unrelated database query optimization")
OUT=$(SUPERCHARGER_TIER=standard bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "recall emitted output without match: $OUT"
rm -rf "$PROJ"
teardown_test_home

# v4.1.14: a rule the user recorded with /sc-learn is a standing instruction, not a
# keyword hint. Word-overlap scoring buried it: "always use pnpm in this project"
# scored 0.00 against "add lodash as a dependency" — the exact moment it applies —
# and 0.07 against a normal-length prompt that even contains "pnpm".
begin_test "lessons: a /sc-learn rule (source user-explicit) is injected with no keyword overlap"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"always use pnpm in this project","fix":"Always use pnpm in this project.","files":[],"lesson":"USER_RULE_MARKER always use pnpm in this project","recall":"always pnpm project this use","ts":"2026-09-24T00:00:00Z","source":"user-explicit"}
{"sig":"npm test fails","fix":"x","files":[],"lesson":"AUTO_MARKER","recall":"npm test fails missing","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "add lodash as a dependency")
OUT=$(SUPERCHARGER_TIER=standard bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
if echo "$OUT" | grep -q 'USER_RULE_MARKER' && ! echo "$OUT" | grep -q 'AUTO_MARKER'; then pass
else fail "user rule not injected, or unmatched auto lesson leaked: $OUT"; fi
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: user rules are shown at the minimal tier too (not collapsed to a count)"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"r","fix":"r","files":[],"lesson":"MIN_RULE_MARKER never edit generated files","recall":"edit files generated never","ts":"2026-09-24T00:00:00Z","source":"user-explicit"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "refactor the checkout handler")
OUT=$(SUPERCHARGER_TIER=minimal bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'MIN_RULE_MARKER' && pass || fail "minimal tier hid the user rule: $OUT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: minimal tier emits count tag"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"x","fix":"y","files":[],"lesson":"npm dep lesson","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "npm test cannot find module foo")
OUT=$(SUPERCHARGER_TIER=minimal bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
echo "$OUT" | grep -qi 'lessons:' && pass || fail "minimal tag missing: $OUT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: lean tier emits one-line lesson"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"x","fix":"y","files":[],"lesson":"npm dep lesson","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "npm test cannot find module foo")
OUT=$(SUPERCHARGER_TIER=lean bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'npm dep lesson' && pass || fail "lean output missing lesson text: $OUT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: standard tier includes fix line"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"x","fix":"add foo to deps","files":["package.json"],"lesson":"npm dep lesson","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "npm test cannot find module foo")
OUT=$(SUPERCHARGER_TIER=standard bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'fix:' && pass || fail "standard output missing fix line: $OUT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: recall caps output at 3 matches"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"a","fix":"x","files":[],"lesson":"lesson one","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
{"sig":"b","fix":"x","files":[],"lesson":"lesson two","recall":"npm test cannot find module bar","ts":"2026-04-30T00:00:00Z"}
{"sig":"c","fix":"x","files":[],"lesson":"lesson three","recall":"npm test cannot find module baz","ts":"2026-04-30T00:00:00Z"}
{"sig":"d","fix":"x","files":[],"lesson":"lesson four","recall":"npm test cannot find module qux","ts":"2026-04-30T00:00:00Z"}
{"sig":"e","fix":"x","files":[],"lesson":"lesson five","recall":"npm test cannot find module quux","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "npm test cannot find module")
OUT=$(SUPERCHARGER_TIER=lean bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
COUNT=$(echo "$OUT" | grep -c '^- lesson')
[ "$COUNT" -le 3 ] && pass || fail "expected ≤3 lessons, got $COUNT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: SUPERCHARGER_LESSONS=0 disables recall"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"x","fix":"y","files":[],"lesson":"l","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s","prompt":"%s"}' "$PROJ" "npm test cannot find module foo")
OUT=$(SUPERCHARGER_LESSONS=0 bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "recall emitted output despite disable: $OUT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: recall walks up to find lessons.jsonl"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger" "$PROJ/sub/dir"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"x","fix":"y","files":[],"lesson":"walkup_marker","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
EOF
INPUT=$(printf '{"cwd":"%s/sub/dir","prompt":"%s"}' "$PROJ" "npm test cannot find module foo")
OUT=$(SUPERCHARGER_TIER=lean bash -c "echo '$INPUT' | bash $RECALL_HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'walkup_marker' && pass || fail "walk-up didn't find lessons.jsonl: $OUT"
rm -rf "$PROJ"
teardown_test_home

begin_test "lessons: record rotates at 1000 entries"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger"
LESSONS_FILE="$PROJ/.claude/supercharger/lessons.jsonl"
for i in $(seq 1 1000); do
  echo "{\"sig\":\"old$i\",\"fix\":\"x\",\"files\":[],\"lesson\":\"l\",\"recall\":\"old\",\"ts\":\"2026-04-29T00:00:00Z\"}"
done > "$LESSONS_FILE"
TRANSCRIPT="$PROJ/.transcript.jsonl"
cat > "$TRANSCRIPT" <<'EOF'
{"type":"user","message":{"content":"new error"}}
{"type":"assistant","message":{"content":[{"type":"text","text":"The issue was a new bug. Fixed by patching."}]}}
EOF
INPUT=$(printf '{"cwd":"%s","transcript_path":"%s"}' "$PROJ" "$TRANSCRIPT")
echo "$INPUT" | bash "$RECORD_HOOK" >/dev/null 2>&1 || true
COUNT=$(wc -l < "$LESSONS_FILE" | tr -d ' ')
[ "$COUNT" -eq 1000 ] && pass || fail "expected 1000 entries after rotation, got $COUNT"
rm -rf "$PROJ"
teardown_test_home

# v2.7.14: Stop re-fires (stop_hook_active) must NOT record a duplicate lesson
begin_test "lessons: stop_hook_active re-fire records nothing"
setup_test_home
PROJ=$(mktemp -d); mkdir -p "$PROJ/.claude/supercharger"
TR="$PROJ/t.jsonl"
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"The issue was a null pointer. Root cause: missing guard. Fixed by adding a check."}]}}' > "$TR"
printf '{"transcript_path":"%s","cwd":"%s","stop_hook_active":true}' "$TR" "$PROJ" | bash "$RECORD_HOOK" >/dev/null 2>&1
RC=$?
LF="$PROJ/.claude/supercharger/lessons.jsonl"
if [ "$RC" -eq 0 ] && [ ! -f "$LF" ]; then pass
else fail "re-fire should record nothing; rc=$RC lessons_exists=$([ -f "$LF" ] && echo yes || echo no)"; fi
rm -rf "$PROJ"
teardown_test_home

# The walk-up must end on paths that never reach "/". The watchdog kills a hung
# hook so the suite cannot hang with it (macOS has no `timeout`).
# _recall_limited CWD_JSON -> hook stdout; returns the hook's exit code
_recall_limited() {
  local run pid dog rc
  run=$(mktemp -d)
  printf '{"cwd":"%s","prompt":"npm test cannot find module foo","session_id":"z"}' "$1" > "$run/in.json"
  ( cd "$run" && SUPERCHARGER_TIER=lean exec bash "$RECALL_HOOK" < in.json 2>/dev/null ) &
  pid=$!
  ( i=0; while [ "$i" -lt 30 ]; do sleep 1; kill -0 "$pid" 2>/dev/null || exit 0; i=$((i + 1)); done
    kill -9 "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  dog=$!
  wait "$pid" 2>/dev/null; rc=$?
  wait "$dog" 2>/dev/null
  rm -rf "$run"
  return "$rc"
}

# Each cwd is JSON-escaped, as it arrives in the payload.
for CWD in 'C:/Users/x' 'C:\\Users\\x' 'rel/dir' '.'; do
  begin_test "lessons: recall ends for cwd $CWD"
  setup_test_home
  mkdir -p "$HOME/.claude/supercharger/scope"
  _recall_limited "$CWD" >/dev/null; RC=$?
  if [ "$RC" -eq 0 ]; then pass; else fail "hook did not exit 0 within the limit: rc=$RC"; fi
  teardown_test_home
done

begin_test "lessons: recall finds lessons.jsonl two folders up from an absolute cwd"
setup_test_home
PROJ=$(mktemp -d)
mkdir -p "$PROJ/.claude/supercharger" "$PROJ/a/b"
cat > "$PROJ/.claude/supercharger/lessons.jsonl" <<'EOF'
{"sig":"x","fix":"y","files":[],"lesson":"two_up_marker","recall":"npm test cannot find module foo","ts":"2026-04-30T00:00:00Z"}
EOF
OUT=$(_recall_limited "$PROJ/a/b"); RC=$?
if [ "$RC" -eq 0 ] && echo "$OUT" | grep -q 'two_up_marker'; then pass
else fail "walk-up missed the parent lessons file: rc=$RC out=$OUT"; fi
rm -rf "$PROJ"
teardown_test_home

report
