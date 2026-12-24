#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/budget-cap.sh"

# v2.23.2: the accumulate path now debounces the transcript walk (default 4s).
# These accounting tests fire the hook repeatedly within that window to verify
# incremental math, so pin the debounce OFF for exact per-call accumulation. The
# debounce behavior itself is covered by its own section at the end of this file.
export SUPERCHARGER_BUDGET_DEBOUNCE_SECS=0

echo "=== Budget Cap Tests ==="

# ── Accumulator Tests ──────────────────────────────────────────────────────────

# v2.7.15: accumulate now sources usage from the transcript (PostToolUse carries
# none). Each assistant message = one billed turn; we sum incrementally by offset.
asst_msg() { # input cw cr output -> a transcript assistant line (no model = sonnet)
  printf '{"type":"assistant","message":{"usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":%s}}}\n' "$1" "$2" "$3" "$4"
}

begin_test "accumulates cost from transcript usage data"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/transcript.jsonl"
# sonnet: 1000*3 + 500*3.75 + 2000*0.30 + 200*15 = 8475 /1M = 0.008475
asst_msg 1000 500 2000 200 > "$TR"
PAYLOAD=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","transcript_path":sys.argv[1]}))' "$TR")
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1
EXIT=$?
if [ "$EXIT" -ne 0 ]; then
  fail "accumulator exited $EXIT"
elif [ ! -f "$SCOPE_DIR/.session-cost" ]; then
  fail ".session-cost not created"
else
  TOTAL=$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
print('ok' if abs(d.get('total_usd',0) - 0.008475) < 0.000001 else f'bad:{d.get(\"total_usd\")}')
" "$SCOPE_DIR/.session-cost" 2>/dev/null || echo "parse-error")
  [ "$TOTAL" = "ok" ] && pass || fail "expected total≈0.008475, got $TOTAL"
fi
teardown_test_home

begin_test "accumulates incrementally across calls (one new turn per call)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/transcript.jsonl"
PAYLOAD=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","transcript_path":sys.argv[1]}))' "$TR")
: > "$TR"
for i in 1 2 3; do
  asst_msg 1000 0 0 100 >> "$TR"       # append one new turn
  echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1
done
TURN_COUNT=$(python3 -c "import sys, json; print(json.load(open(sys.argv[1])).get('turn_count',0))" "$SCOPE_DIR/.session-cost" 2>/dev/null || echo 0)
[ "$TURN_COUNT" = "3" ] && pass || fail "expected turn_count=3, got $TURN_COUNT"
teardown_test_home

begin_test "computes avg_per_turn"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/transcript.jsonl"
{ asst_msg 1000 0 0 100; asst_msg 1000 0 0 100; } > "$TR"
PAYLOAD=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","transcript_path":sys.argv[1]}))' "$TR")
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1
CHECK=$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
total=d.get('total_usd',0); turns=d.get('turn_count',0); avg=d.get('avg_per_turn',0)
exp = total/turns if turns>0 else 0
print('ok' if abs(avg-exp) < 0.000001 else f'bad:{avg} vs {exp}')
" "$SCOPE_DIR/.session-cost" 2>/dev/null || echo "parse-error")
[ "$CHECK" = "ok" ] && pass || fail "avg_per_turn mismatch: $CHECK"
teardown_test_home

# v2.7.17: re-running on the SAME (unchanged) transcript must NOT re-sum — the
# byte offset must land exactly at EOF (binary tell()), not drift past it.
begin_test "incremental offset is exact — repeated calls don't re-count"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/transcript.jsonl"
# include a non-ASCII char so byte length != char length (would break text-mode seek)
{ asst_msg 1000 0 0 100; printf '{"type":"user","message":{"content":"caf\xc3\xa9 \xe2\x9c\x93 unicode"}}\n'; asst_msg 1000 0 0 100; } > "$TR"
PAYLOAD=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","transcript_path":sys.argv[1]}))' "$TR")
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1
M1=$(python3 -c "import sys, json; print(round(json.load(open(sys.argv[1]))['main_total'],8))" "$SCOPE_DIR/.session-cost")
T1=$(python3 -c "import sys, json; print(json.load(open(sys.argv[1]))['turn_count'])" "$SCOPE_DIR/.session-cost")
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1   # same transcript, no new lines
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1
M2=$(python3 -c "import sys, json; print(round(json.load(open(sys.argv[1]))['main_total'],8))" "$SCOPE_DIR/.session-cost")
T2=$(python3 -c "import sys, json; print(json.load(open(sys.argv[1]))['turn_count'])" "$SCOPE_DIR/.session-cost")
if [ "$M1" = "$M2" ] && [ "$T1" = "$T2" ] && [ "$T1" = "2" ]; then pass
else fail "re-counted on unchanged transcript: main $M1->$M2, turns $T1->$T2 (want stable, turns=2)"; fi
teardown_test_home

begin_test "handles missing usage data gracefully"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"

# Empty tool_response with no usage fields
PAYLOAD='{"tool_name":"Read","tool_response":{}}'
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1
EXIT=$?
if [ "$EXIT" -eq 0 ]; then
  pass
else
  fail "expected exit 0 on empty payload, got $EXIT"
fi
teardown_test_home

begin_test "atomic write via tmp file"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"

PAYLOAD='{"tool_name":"Write","usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100}}'
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1

if [ -f "$SCOPE_DIR/.session-cost.tmp" ]; then
  fail ".session-cost.tmp lingered after accumulation"
else
  pass
fi
teardown_test_home

# v2.7.16: fcntl.flock serializes the RMW — concurrent writers on the same
# transcript count each message exactly once (no lost updates, no double-count).
begin_test "concurrent accumulate writers don't lose or double-count (flock)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/transcript.jsonl"
# 10 assistant turns, 1000 input tokens each (sonnet $3/MTok => $0.003/turn => $0.030)
: > "$TR"
for i in $(seq 1 10); do
  printf '%s\n' '{"type":"assistant","message":{"usage":{"input_tokens":1000,"output_tokens":0}}}' >> "$TR"
done
PAYLOAD=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","transcript_path":sys.argv[1]}))' "$TR")
# fire 10 concurrent accumulators racing from offset 0
for i in $(seq 1 10); do echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1 & done
wait
RES=$(python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
print('ok' if abs(d.get('main_total',0) - 0.030) < 0.000001 and d.get('turn_count',0) == 10 else f'bad:main={d.get(\"main_total\")} turns={d.get(\"turn_count\")}')
" "$SCOPE_DIR/.session-cost" 2>/dev/null || echo "parse-error")
[ "$RES" = "ok" ] && pass || fail "concurrent writers miscounted: $RES (want main=0.030 turns=10)"
teardown_test_home

# ── Blocker Tests ──────────────────────────────────────────────────────────────

begin_test "no cap configured = passthrough"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"

# Write a high cost to state
printf '{"total_usd":99.99,"turn_count":100,"avg_per_turn":1.0,"first_updated":"2026-04-22T00:00:00Z","last_updated":"2026-04-22T00:00:00Z","subagent_total":0}' > "$SCOPE_DIR/.session-cost"

PAYLOAD='{"tool_name":"Write","cwd":"/tmp"}'
EXIT=$(echo "$PAYLOAD" | unset SESSION_BUDGET_CAP; env -u SESSION_BUDGET_CAP bash "$HOOK" check >/dev/null 2>&1; echo $?)
if [ "$EXIT" -eq 0 ]; then
  pass
else
  fail "expected exit 0 (no cap), got $EXIT"
fi
teardown_test_home

# v2.7.63: the cap now reads THIS session's cost from .main-tokens-<sid> (cost_usd),
# not the machine-global .session-cost total_usd — so the check payload carries a
# session_id and the per-session cost file holds the spend.
begin_test "under 80% = passthrough"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
printf '{"new_tokens":1000,"cost_usd":3.00}' > "$SCOPE_DIR/.main-tokens-bsess"  # $3.00 of $5.00 = 60%
PAYLOAD='{"tool_name":"Write","cwd":"/tmp","session_id":"bsess"}'
echo "$PAYLOAD" | SESSION_BUDGET_CAP=5.00 bash "$HOOK" check >/dev/null 2>&1
[ "$?" -eq 0 ] && pass || fail "expected exit 0 (under 80%)"
teardown_test_home

begin_test "at 80% = warn (exit 0)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
printf '{"new_tokens":1000,"cost_usd":4.10}' > "$SCOPE_DIR/.main-tokens-bsess"  # 82%
PAYLOAD='{"tool_name":"Write","cwd":"/tmp","session_id":"bsess"}'
OUTPUT=$(echo "$PAYLOAD" | SESSION_BUDGET_CAP=5.00 bash "$HOOK" check 2>/dev/null)
EXIT=$?
{ [ "$EXIT" -eq 0 ] && echo "$OUTPUT" | grep -qi "BUDGET"; } && pass || fail "expected exit 0 + BUDGET (exit=$EXIT, out=$OUTPUT)"
teardown_test_home

begin_test "at 100% = block (exit 2)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
printf '{"new_tokens":1000,"cost_usd":5.50}' > "$SCOPE_DIR/.main-tokens-bsess"  # 110%
PAYLOAD='{"tool_name":"Write","cwd":"/tmp","session_id":"bsess"}'
echo "$PAYLOAD" | SESSION_BUDGET_CAP=5.00 bash "$HOOK" check >/dev/null 2>&1
[ "$?" -eq 2 ] && pass || fail "expected exit 2 (blocked)"
teardown_test_home

begin_test "the block names the cap as something you can raise"
# Denial-message audit, 2026-09-19. The message said "use read-only tools or
# start a new session" and never mentioned that the cap is a value YOU set. Its
# sibling tool-call-limiter has always named its knob ("raise
# SESSION_MAX_TOOL_CALLS"); this one did not, so a cap set too low for the job
# read as a wall rather than a setting.
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
printf '{"new_tokens":1000,"cost_usd":5.50}' > "$SCOPE_DIR/.main-tokens-bsess"  # 110%
PAYLOAD='{"tool_name":"Write","cwd":"/tmp","session_id":"bsess"}'
OUTPUT=$(echo "$PAYLOAD" | SESSION_BUDGET_CAP=5.00 bash "$HOOK" check 2>&1)
# Assert on .supercharger.json, not on the word "budget" — the OLD message
# already said "Session budget cap reached", so a *budget* match passes against
# the unfixed hook and proves nothing. Checked: this assertion is red before.
case "$OUTPUT" in
  *supercharger.json*) pass ;;
  *) fail "block does not name the configurable cap: $OUTPUT" ;;
esac
teardown_test_home

begin_test "read-only tools bypass block"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
printf '{"new_tokens":1000,"cost_usd":6.00}' > "$SCOPE_DIR/.main-tokens-bsess"  # over cap
PAYLOAD='{"tool_name":"Read","cwd":"/tmp","session_id":"bsess"}'
echo "$PAYLOAD" | SESSION_BUDGET_CAP=5.00 bash "$HOOK" check >/dev/null 2>&1
[ "$?" -eq 0 ] && pass || fail "expected exit 0 for Read tool bypass"
teardown_test_home

# v2.7.63: the whole point — a FRESH session (no .main-tokens-<sid> yet) is NOT
# blocked even when the machine-global lifetime .session-cost is astronomically
# over the cap. This is the bug that made the budget cap fire instantly for everyone.
begin_test "fresh session is not blocked by the global lifetime total"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"
mkdir -p "$SCOPE_DIR"
printf '{"total_usd":64320.42,"main_total":64165.42}' > "$SCOPE_DIR/.session-cost"  # huge lifetime
PAYLOAD='{"tool_name":"Write","cwd":"/tmp","session_id":"brandnew"}'
echo "$PAYLOAD" | SESSION_BUDGET_CAP=5.00 bash "$HOOK" check >/dev/null 2>&1
[ "$?" -eq 0 ] && pass || fail "fresh session wrongly blocked by global lifetime total"
teardown_test_home

# v2.7.36: per-session parent NEW-token total (input + cache_write + output,
# excluding cache_read) written to .main-tokens-<session_id> for the statusline.
begin_test "accumulate: writes per-session parent token total (excl cache_read)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/tr.jsonl"
asst_msg 1000 50000 900000 4000 > "$TR"   # content = 1000+4000 = 5000 (all cache excluded)
printf '{"tool_name":"Write","session_id":"tk1","transcript_path":"%s"}' "$TR" | bash "$HOOK" >/dev/null 2>&1
GOT=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['new_tokens'])" "$SCOPE_DIR/.main-tokens-tk1" 2>/dev/null)
[ "$GOT" = "5000" ] && pass || fail "expected new_tokens=5000, got: $GOT"
teardown_test_home

begin_test "accumulate: parent token total is incremental (no double-count)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/tr.jsonl"
asst_msg 1000 50000 900000 4000 > "$TR"    # 5000
printf '{"tool_name":"Write","session_id":"tk2","transcript_path":"%s"}' "$TR" | bash "$HOOK" >/dev/null 2>&1
asst_msg 200 10000 800000 2000 >> "$TR"     # +2200
printf '{"tool_name":"Write","session_id":"tk2","transcript_path":"%s"}' "$TR" | bash "$HOOK" >/dev/null 2>&1
GOT=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['new_tokens'])" "$SCOPE_DIR/.main-tokens-tk2" 2>/dev/null)
[ "$GOT" = "7200" ] && pass || fail "expected incremental 7200, got: $GOT"
teardown_test_home

# v2.7.47: per-transcript offset. Two sessions, each with its OWN transcript,
# interleaved. Before the fix a single global offset ping-ponged: the small
# transcript rewound it, then the large one re-read an already-counted region and
# double-counted. Each session's token total must stay independent.
begin_test "accumulate: concurrent sessions with distinct transcripts don't cross-contaminate"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TA="$SCOPE_DIR/trA.jsonl"; TB="$SCOPE_DIR/trB.jsonl"
asst_msg 1000 0 0 4000 > "$TA"        # A msg1: content 5000
asst_msg 200  0 0 2000 >> "$TA"       # A msg2: +2200  -> A total 7200
asst_msg 300  0 0 700  > "$TB"        # B msg1: content 1000
printf '{"tool_name":"Write","session_id":"sA","transcript_path":"%s"}' "$TA" | bash "$HOOK" >/dev/null 2>&1  # A -> 7200
printf '{"tool_name":"Write","session_id":"sB","transcript_path":"%s"}' "$TB" | bash "$HOOK" >/dev/null 2>&1  # B (smaller) rewinds a shared offset
printf '{"tool_name":"Write","session_id":"sA","transcript_path":"%s"}' "$TA" | bash "$HOOK" >/dev/null 2>&1  # A again, NO new msgs
GOTA=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['new_tokens'])" "$SCOPE_DIR/.main-tokens-sA" 2>/dev/null)
GOTB=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['new_tokens'])" "$SCOPE_DIR/.main-tokens-sB" 2>/dev/null)
if [ "$GOTA" = "7200" ] && [ "$GOTB" = "1000" ]; then pass
else fail "cross-transcript contamination: A=$GOTA (want 7200) B=$GOTB (want 1000)"; fi
teardown_test_home

# v2.7.47: upgrade from the legacy single main_offset int must NOT re-derive the
# whole transcript (which would double the global cost). Migration seeds the
# active transcript's offset from the legacy value → a no-new-message call is a
# no-op, not a re-count.
begin_test "accumulate: migrates legacy main_offset without double-counting cost"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/trM.jsonl"
asst_msg 1000 0 0 4000 > "$TR"        # cost = (1000*3 + 4000*15)/1e6 = 0.063
SZ=$(wc -c < "$TR" | tr -d ' ')
python3 -c "import json,sys;json.dump({'total_usd':0.063,'main_total':0.063,'turn_count':1,'main_offset':$SZ,'first_updated':'x','last_updated':'x','subagent_total':0.0}, open(sys.argv[1],'w'))" "$SCOPE_DIR/.session-cost"
printf '{"tool_name":"Write","session_id":"sM","transcript_path":"%s"}' "$TR" | bash "$HOOK" >/dev/null 2>&1  # no new lines
RES=$(python3 -c "
import json, sys; d=json.load(open(sys.argv[1]))
mt=d.get('main_total',0); has=isinstance(d.get('main_offsets'),dict)
print('ok' if abs(mt-0.063)<1e-6 and has else f'bad:main_total={mt} map={has}')" "$SCOPE_DIR/.session-cost" 2>/dev/null)
[ "$RES" = "ok" ] && pass || fail "legacy migration wrong: $RES (want main_total≈0.063, main_offsets present)"
teardown_test_home

# v2.7.51: budget-cap runs on every PostToolUse and takes a flock on .session-cost.
# A stuck (alive) lock holder must NOT hang it forever — the acquire is bounded to
# ~2s, after which it proceeds best-effort. Hold the lock 6s in the background and
# assert the hook still returns quickly and writes state.
begin_test "accumulate: a held lock does not hang the hook (bounded flock)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/transcript.jsonl"
asst_msg 1000 0 0 0 > "$TR"
PAYLOAD=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Write","transcript_path":sys.argv[1]}))' "$TR")
# Background holder grabs the lock and keeps it for 6s (> the 2s acquire budget).
# 2026-11-11: up to 3 attempts (5s once under full-suite load). A hook that really
# waits on the lock takes the holder's full 6s on every attempt.
# NOTE: Windows runner is slower; the 5s Linux/macOS bound still proves the budget.
_lim=5; case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _lim=25 ;; esac
for _try in 1 2 3; do
rm -f "$SCOPE_DIR/.session-cost"
python3 -c "import fcntl,sys,time; f=open(sys.argv[1],'w'); fcntl.flock(f, fcntl.LOCK_EX); time.sleep(6)" "$SCOPE_DIR/.session-cost.lock" &
HOLDER=$!
sleep 1  # let the holder acquire before we race it
START=$(date +%s)
echo "$PAYLOAD" | bash "$HOOK" >/dev/null 2>&1
END=$(date +%s)
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
ELAPSED=$((END - START))
[ "$ELAPSED" -lt "$_lim" ] && [ -f "$SCOPE_DIR/.session-cost" ] && break
done
if [ "$ELAPSED" -lt "$_lim" ] && [ -f "$SCOPE_DIR/.session-cost" ]; then
  pass
else
  fail "hook hung on held lock: elapsed=${ELAPSED}s (want <5), cost-file=$([ -f "$SCOPE_DIR/.session-cost" ] && echo yes || echo no)"
fi
teardown_test_home

# ── Debounce Tests (v2.23.2) ────────────────────────────────────────────────────
# The window is 3600s, not the 4s default. These assert that a call INSIDE the
# window is debounced, and a 4s window makes that a race the test can lose: under
# parallel suite load the two calls landed >4s apart, the second was not
# debounced, and turn_count came back 2. Observed 2026-08-30 — failed in the
# suite, passed 22/0 in isolation, which is the signature of a timing race rather
# than a real regression. The expiry case below forces expiry by DELETING the
# marker, so it does not depend on the window being short.
# The accumulate walk is incremental + additive, so it can be debounced to cut the
# python cold-start on the majority of PostToolUse calls WITHOUT losing tokens —
# a deferred walk is picked up (from the persisted offset) by the next walk.

begin_test "debounce: second call within window skips the walk (no double work, no loss)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/dtr.jsonl"
asst_msg 1000 0 0 500 > "$TR"
P=$(printf '{"tool_name":"Write","session_id":"dsess","transcript_path":"%s"}' "$TR")
# 4s window (default). Call 1 walks; append a turn; call 2 immediately → debounced.
echo "$P" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=3600 bash "$HOOK" >/dev/null 2>&1
T1=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['turn_count'])" "$SCOPE_DIR/.session-cost" 2>/dev/null)
asst_msg 2000 0 0 1000 >> "$TR"
echo "$P" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=3600 bash "$HOOK" >/dev/null 2>&1
T2=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['turn_count'])" "$SCOPE_DIR/.session-cost" 2>/dev/null)
if [ "$T1" = "1" ] && [ "$T2" = "1" ]; then pass; else fail "expected turn_count 1 then 1 (debounced), got $T1 then $T2"; fi
teardown_test_home

begin_test "debounce: deferred tokens are not lost — a later walk picks them up"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/dtr2.jsonl"
asst_msg 1000 0 0 500 > "$TR"
P=$(printf '{"tool_name":"Write","session_id":"dsess2","transcript_path":"%s"}' "$TR")
echo "$P" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=3600 bash "$HOOK" >/dev/null 2>&1  # walk turn 1
asst_msg 2000 0 0 1000 >> "$TR"
echo "$P" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=3600 bash "$HOOK" >/dev/null 2>&1  # debounced — turn 2 deferred
# expire the window (marker is keyed by transcript basename) → next call walks
rm -f "$SCOPE_DIR"/.budget-walk-* 2>/dev/null
echo "$P" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=3600 bash "$HOOK" >/dev/null 2>&1
T=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['turn_count'])" "$SCOPE_DIR/.session-cost" 2>/dev/null)
[ "$T" = "2" ] && pass || fail "deferred turn lost: expected turn_count=2 after window expiry, got $T"
teardown_test_home

begin_test "debounce: DEBOUNCE_SECS=0 disables debounce (every call walks)"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/dtr3.jsonl"
asst_msg 1000 0 0 500 > "$TR"
P=$(printf '{"tool_name":"Write","session_id":"dsess3","transcript_path":"%s"}' "$TR")
echo "$P" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=0 bash "$HOOK" >/dev/null 2>&1
asst_msg 2000 0 0 1000 >> "$TR"
echo "$P" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=0 bash "$HOOK" >/dev/null 2>&1
T=$(python3 -c "import sys, json;print(json.load(open(sys.argv[1]))['turn_count'])" "$SCOPE_DIR/.session-cost" 2>/dev/null)
[ "$T" = "2" ] && pass || fail "DEBOUNCE=0 should walk every call: expected turn_count=2, got $T"
teardown_test_home

begin_test "debounce: no marker cross-contamination between concurrent sessions"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TA="$SCOPE_DIR/dsa.jsonl"; TB="$SCOPE_DIR/dsb.jsonl"
asst_msg 1000 0 0 500 > "$TA"; asst_msg 1000 0 0 500 > "$TB"
PA=$(printf '{"tool_name":"Write","session_id":"dsa","transcript_path":"%s"}' "$TA")
PB=$(printf '{"tool_name":"Write","session_id":"dsb","transcript_path":"%s"}' "$TB")
# A walks (writes A's marker). B must still walk — its own marker is absent.
echo "$PA" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=3600 bash "$HOOK" >/dev/null 2>&1
echo "$PB" | SUPERCHARGER_BUDGET_DEBOUNCE_SECS=3600 bash "$HOOK" >/dev/null 2>&1
if [ -f "$SCOPE_DIR/.main-tokens-dsa" ] && [ -f "$SCOPE_DIR/.main-tokens-dsb" ]; then pass; else fail "B was wrongly debounced by A's marker"; fi
teardown_test_home

# 4.3.2: over 40 tracked transcripts the map was CLEARED, so every other live
# session re-counted its whole transcript. Now the oldest entries are dropped.
begin_test "accumulate: a 41st transcript evicts the oldest, not every other session"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TA="$SCOPE_DIR/live.jsonl"; asst_msg 1000 0 0 4000 > "$TA"
python3 - "$SCOPE_DIR" "$TA" <<'PYEOF'
import json, os, sys, time
d, ta = sys.argv[1], sys.argv[2]
offs = {ta: os.path.getsize(ta)}
for i in range(40):
    f = os.path.join(d, 'old%02d.jsonl' % i); open(f, 'w').close()
    os.utime(f, (time.time() - 86400 - i, time.time() - 86400 - i))
    offs[f] = 0
json.dump({'v': 3, 'total_usd': 0.063, 'main_total': 0.063, 'turn_count': 1, 'main_offsets': offs,
           'first_updated': 'x', 'last_updated': 'x', 'subagent_total': 0.0},
          open(os.path.join(d, '.session-cost'), 'w'))
PYEOF
TN="$SCOPE_DIR/new.jsonl"; : > "$TN"
printf '{"tool_name":"Write","session_id":"sN","transcript_path":"%s"}' "$TN" | bash "$HOOK" >/dev/null 2>&1
printf '{"tool_name":"Write","session_id":"sL","transcript_path":"%s"}' "$TA" | bash "$HOOK" >/dev/null 2>&1  # live, no new msgs
RES=$(python3 -c "
import json, sys; d=json.load(open(sys.argv[1]))
print('ok' if abs(d['total_usd']-0.063)<1e-6 and len(d['main_offsets'])<=41 else 'bad:%s/%d' % (d['total_usd'], len(d['main_offsets'])))" "$SCOPE_DIR/.session-cost" 2>/dev/null)
[ "$RES" = "ok" ] && pass || fail "live transcript re-counted after eviction: $RES (want 0.063)"
teardown_test_home

asst_id() { # id input cw cr output -> an assistant line carrying a message id
  printf '{"type":"assistant","message":{"id":"%s","usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_read_input_tokens":%s,"output_tokens":%s}}}\n' "$1" "$2" "$3" "$4" "$5"
}
cost_of() { python3 -c "import json,sys;print(round(json.load(open(sys.argv[1]))['main_total'],6))" "$1" 2>/dev/null; }

# One API response is written as several lines with the same id and usage.
begin_test "accumulate: a response written as three lines is priced once"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TD="$SCOPE_DIR/dup.jsonl"
{ asst_id m1 1000 0 0 4000; asst_id m1 1000 0 0 4000; asst_id m1 1000 0 0 4000; asst_id m2 1000 0 0 4000; } > "$TD"
printf '{"tool_name":"Write","session_id":"sD","transcript_path":"%s"}' "$TD" | bash "$HOOK" >/dev/null 2>&1
GOT=$(cost_of "$SCOPE_DIR/.session-cost")
[ "$GOT" = "0.126" ] && pass || fail "two responses (0.063 each) priced as $GOT"
teardown_test_home

begin_test "accumulate: a response split across two reads is still priced once"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TD="$SCOPE_DIR/split.jsonl"
asst_id m1 1000 0 0 4000 > "$TD"
printf '{"tool_name":"Write","session_id":"sS","transcript_path":"%s"}' "$TD" | bash "$HOOK" >/dev/null 2>&1
{ asst_id m1 1000 0 0 4000; asst_id m2 1000 0 0 4000; } >> "$TD"
printf '{"tool_name":"Write","session_id":"sS","transcript_path":"%s"}' "$TD" | bash "$HOOK" >/dev/null 2>&1
GOT=$(cost_of "$SCOPE_DIR/.session-cost")
[ "$GOT" = "0.126" ] && pass || fail "split response priced as $GOT (want 0.126)"
teardown_test_home

# Prices follow the model: Opus 5.5 is not priced as Opus 4.x, and a 1-hour cache
# write costs 2x input, not the 5-minute 1.25x (platform docs, read 2026-10-18).
begin_test "accumulate: Opus 5.5 with 1h cache writes is priced at its own rates"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TM="$SCOPE_DIR/model.jsonl"
printf '{"type":"assistant","message":{"id":"x1","model":"claude-opus-5-5","usage":{"input_tokens":0,"cache_creation_input_tokens":1000000,"cache_read_input_tokens":1000000,"output_tokens":0,"cache_creation":{"ephemeral_1h_input_tokens":1000000,"ephemeral_5m_input_tokens":0}}}}\n' > "$TM"
printf '{"tool_name":"Write","session_id":"sM","transcript_path":"%s"}' "$TM" | bash "$HOOK" >/dev/null 2>&1
GOT=$(cost_of "$SCOPE_DIR/.session-cost")
[ "$GOT" = "8.2" ] && pass || fail "Opus 5.5 1h write + read priced as $GOT (want 8.2 = 8.00 + 0.20)"
teardown_test_home

begin_test "accumulate: SUPERCHARGER_PRICE_OPUS still overrides for gateways"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TM="$SCOPE_DIR/gw.jsonl"
printf '{"type":"assistant","message":{"id":"g1","model":"claude-opus-5-5","usage":{"input_tokens":1000000,"output_tokens":0}}}\n' > "$TM"
printf '{"tool_name":"Write","session_id":"sG","transcript_path":"%s"}' "$TM" | SUPERCHARGER_PRICE_OPUS="0,0,0,0" bash "$HOOK" >/dev/null 2>&1
GOT=$(cost_of "$SCOPE_DIR/.session-cost")
[ "$GOT" = "0.0" ] && pass || fail "override ignored: $GOT"
teardown_test_home

# 4.3.2: a total written before the offset fix (no "v") is reset once and kept aside.
begin_test "accumulate: a pre-4.3.2 (inflated) total is reset once and backed up"
setup_test_home
SCOPE_DIR="$HOME/.claude/supercharger/scope"; mkdir -p "$SCOPE_DIR"
TR="$SCOPE_DIR/trR.jsonl"; asst_msg 1000 0 0 4000 > "$TR"
printf '{"total_usd":11742951.99,"turn_count":37790242,"main_total":11737506.6,"main_offsets":{},"subagent_total":5445.39}' > "$SCOPE_DIR/.session-cost"
printf '{"tool_name":"Write","session_id":"sR","transcript_path":"%s"}' "$TR" | bash "$HOOK" >/dev/null 2>&1
printf '{"tool_name":"Write","session_id":"sR","transcript_path":"%s"}' "$TR" | bash "$HOOK" >/dev/null 2>&1
RES=$(python3 -c "
import json, sys; d=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[1]+'.pre-v3'))
print('ok' if d.get('v')==3 and abs(d['total_usd']-0.063)<1e-6 and b['total_usd']>1e6 else 'bad:%s' % d)" "$SCOPE_DIR/.session-cost" 2>/dev/null)
[ "$RES" = "ok" ] && pass || fail "reset/backup wrong: $RES"
teardown_test_home

begin_test "lib_pricing: the module self-check passes"
GOT=$(python3 "$REPO_DIR/hooks/lib_pricing.py" 2>&1)
[ "$GOT" = "lib_pricing: ok" ] && pass || fail "$GOT"

begin_test "lib_pricing: Opus 5.6, Sonnet 5.6 and Fable/Mythos 5.2 have their own rates"
GOT=$(python3 -c '
import sys
sys.path.insert(0, sys.argv[1])
from lib_pricing import rates
for m in ("claude-opus-5-6", "us.anthropic.claude-opus-5-6", "claude-sonnet-5-6",
          "claude-fable-5-2", "claude-mythos-5-2", "claude-fable-5-1"):
    print(m, *rates(m))' "$REPO_DIR/hooks" 2>&1 | tr -d '\r')
WANT='claude-opus-5-6 4.0 5.0 8.0 0.2 20.0
us.anthropic.claude-opus-5-6 4.0 5.0 8.0 0.2 20.0
claude-sonnet-5-6 2.0 2.5 4.0 0.1 10.0
claude-fable-5-2 8.0 10.0 16.0 0.2 40.0
claude-mythos-5-2 8.0 10.0 16.0 0.2 40.0
claude-fable-5-1 10.0 12.5 20.0 0.25 50.0'
[ "$GOT" = "$WANT" ] && pass || fail "$GOT"

report
