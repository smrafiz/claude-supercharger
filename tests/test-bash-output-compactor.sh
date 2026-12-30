#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/bash-output-compactor.sh"

echo "=== bash-output-compactor Tests ==="

export SUPERCHARGER_NO_DEDUP=1

begin_test "bash-output-compactor: hook exists and is executable"
[ -x "$HOOK" ] && pass || fail "hook missing or not executable"

begin_test "bash-output-compactor: short output passes through unchanged"
INPUT='{"tool_name":"Bash","tool_input":{"command":"git log --oneline -3"},"tool_response":{"stdout":"abc def\nghi jkl\nmno pqr"},"cwd":"/tmp"}'
OUT=$(echo "$INPUT" | bash "$HOOK" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "expected no compaction for 3-line output, got: $OUT"

begin_test "bash-output-compactor: long git log compacted with head + tail"
LONG_LOG=""
for i in $(seq 1 60); do LONG_LOG="$LONG_LOG abc${i} commit ${i}\n"; done
LONG_LOG=$(printf '%b' "$LONG_LOG")
LOG_JSON=$(printf '%s' "$LONG_LOG" | jq -Rs '.')
INPUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":{"stdout":%s},"cwd":"/tmp"}' "$LOG_JSON")
OUT=$(echo "$INPUT" | bash "$HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'updatedToolOutput' && echo "$OUT" | grep -q 'commits omitted' && pass || fail "expected git-log compaction, got: $OUT"

begin_test "bash-output-compactor: long pytest output compacted to summary"
LONG_TEST=""
for i in $(seq 1 60); do LONG_TEST="${LONG_TEST}tests/test_module.py::test_case_${i} ok\n"; done
LONG_TEST="${LONG_TEST}============================== 60 passed in 2.34s ==============================\n"
LONG_TEST=$(printf '%b' "$LONG_TEST")
TEST_JSON=$(printf '%s' "$LONG_TEST" | jq -Rs '.')
INPUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"pytest tests/"},"tool_response":{"stdout":%s},"cwd":"/tmp"}' "$TEST_JSON")
OUT=$(echo "$INPUT" | bash "$HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'Test summary' && echo "$OUT" | grep -q '60 passed' && pass || fail "expected test summary, got: $OUT"

begin_test "bash-output-compactor: failing test keeps failure excerpt"
FAIL_TEST="test_one PASSED\ntest_two FAILED\nAssertionError: expected 1 == 2\n"
for i in $(seq 1 50); do FAIL_TEST="$FAIL_TEST test_$i passed\n"; done
FAIL_TEST="$FAIL_TEST 1 failed, 50 passed in 1.5s"
FAIL_TEST=$(printf '%b' "$FAIL_TEST")
TEST_JSON=$(printf '%s' "$FAIL_TEST" | jq -Rs '.')
INPUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"pytest tests/"},"tool_response":{"stdout":%s},"cwd":"/tmp"}' "$TEST_JSON")
OUT=$(echo "$INPUT" | bash "$HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'Failure excerpt' && pass || fail "expected failure excerpt, got: $OUT"

begin_test "bash-output-compactor: long npm install compacted"
LONG_INSTALL=""
for i in $(seq 1 60); do LONG_INSTALL="$LONG_INSTALL added pkg-$i\n"; done
LONG_INSTALL="$LONG_INSTALL added 60 packages in 3.4s"
LONG_INSTALL=$(printf '%b' "$LONG_INSTALL")
INSTALL_JSON=$(printf '%s' "$LONG_INSTALL" | jq -Rs '.')
INPUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"npm install"},"tool_response":{"stdout":%s},"cwd":"/tmp"}' "$INSTALL_JSON")
OUT=$(echo "$INPUT" | bash "$HOOK" 2>/dev/null)
echo "$OUT" | grep -q 'Install summary' && pass || fail "expected install summary, got: $OUT"

begin_test "bash-output-compactor: skips non-Bash tools"
INPUT='{"tool_name":"Read","tool_input":{"file_path":"/tmp/foo"},"tool_response":{"stdout":"long output"},"cwd":"/tmp"}'
OUT=$(echo "$INPUT" | bash "$HOOK" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "expected silent on Read, got: $OUT"

begin_test "bash-output-compactor: skips unknown command patterns"
LONG=""
for i in $(seq 1 100); do LONG="${LONG}line $i\n"; done
LONG=$(printf '%b' "$LONG")
JSON=$(printf '%s' "$LONG" | jq -Rs '.')
INPUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"ls -la /usr/bin"},"tool_response":{"stdout":%s},"cwd":"/tmp"}' "$JSON")
OUT=$(echo "$INPUT" | bash "$HOOK" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "expected silent on ls (not in pattern list), got: $OUT"

begin_test "bash-output-compactor: SUPERCHARGER_BASH_COMPACTOR=0 disables hook"
LONG_LOG=""
for i in $(seq 1 60); do LONG_LOG="$LONG_LOG abc${i} commit ${i}\n"; done
LONG_LOG=$(printf '%b' "$LONG_LOG")
LOG_JSON=$(printf '%s' "$LONG_LOG" | jq -Rs '.')
INPUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":{"stdout":%s},"cwd":"/tmp"}' "$LOG_JSON")
OUT=$(SUPERCHARGER_BASH_COMPACTOR=0 bash -c "echo '$INPUT' | bash $HOOK" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "expected disabled output, got: $OUT"

# The summary is all the model sees, so the full output is saved and named: a
# commit in the omitted middle must be readable from the saved file.
begin_test "bash-output-compactor: full output is saved, 0600, and its path is in the summary"
ST=$(mktemp -d)
LONG_LOG=""
for i in $(seq 1 60); do LONG_LOG="$LONG_LOG abc${i} commit ${i}\n"; done
LOG_JSON=$(printf '%b' "$LONG_LOG" | jq -Rs '.')
INPUT=$(printf '{"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":{"stdout":%s},"cwd":"/tmp"}' "$LOG_JSON")
OUT=$(echo "$INPUT" | SUPERCHARGER_STATE="$ST" bash "$HOOK" 2>/dev/null)
SAVED=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.updatedToolOutput.stdout' | sed -n 's/.*saved to \([^;]*\);.*/\1/p')
MODE=$(stat -c '%a' "$SAVED" 2>/dev/null || stat -f '%Lp' "$SAVED" 2>/dev/null)  # GNU first: Linux 'stat -f' reports the filesystem and succeeds
# Git Bash on Windows has no POSIX modes: stat reports 644 for every file, so the
# owner-only check is meaningless there (master CI 432c049). The file must still exist.
case "${OSTYPE:-}" in msys*|cygwin*) [ -f "$SAVED" ] && MODE=600 ;; esac
{ [ -n "$SAVED" ] && grep -q 'abc30 commit 30' "$SAVED" && [ "$MODE" = 600 ]; } \
  && pass || fail "saved='$SAVED' mode='$MODE' out=$OUT"
rm -rf "$ST"

# 4.4.2: the excerpt is one 30-line window from the FIRST failure; later failures
# and pytest's short summary fell outside it.
_cview() { jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty'; }
PYT=$(python3 - <<'PY'
o = "============ test session starts ============\n"
o += "tests/test_a.py::test_one FAILED\n"
o += "    def test_one():\n>       assert get() == 5\nE       AssertionError: assert 4 == 5\n"
o += "".join("tests/test_m.py::test_%d PASSED\n" % i for i in range(80))
o += "    def test_late():\n>       load()\nE       KeyError: 'cfg'\n"
o += "========= short test summary info =========\n"
o += "FAILED tests/test_a.py::test_one - AssertionError: assert 4 == 5\n"
o += "FAILED tests/test_z.py::test_late - KeyError: 'cfg'\n"
o += "ERROR tests/test_z.py::test_setup - OSError: no db\n"
o += "======= 2 failed, 80 passed, 1 error in 3.2s =======\n"
print(o)
PY
)
V=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"pytest -q"},"tool_response":{"stdout":sys.stdin.read()},"cwd":"/tmp"}))' <<<"$PYT" \
  | SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" 2>/dev/null | _cview)

begin_test "bash-output-compactor: every failing test is listed, not just the first"
_lost=""
for want in 'FAILED tests/test_a.py::test_one' 'FAILED tests/test_z.py::test_late' 'ERROR tests/test_z.py::test_setup'; do
  printf '%s' "$V" | grep -qF "$want" || _lost="$_lost '$want'"
done
[ -z "$_lost" ] && pass || fail "lost:$_lost — got: $(printf '%s' "$V" | head -12)"

begin_test "bash-output-compactor: the totals come from the summary line, not a test name"
printf '%s' "$V" | grep -qF '[Test summary] 80 passed, 2 failed' && pass || fail "got: $(printf '%s' "$V" | head -1)"

begin_test "bash-output-compactor: omitted marker counts the lines and names the hidden exception types"
printf '%s' "$V" | grep -qE '^\[[0-9]+ lines omitted' && pass || fail "no omitted marker: $(printf '%s' "$V" | tail -4)"

begin_test "bash-output-compactor: install output says how many warning lines the cap dropped"
INST=$(python3 -c "print('\n'.join(['npm warn deprecated pkg%d@1.0.0' % i for i in range(60)] + ['added 900 packages in 12s']))")
V=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"npm install"},"tool_response":{"stdout":sys.stdin.read()},"cwd":"/tmp"}))' <<<"$INST" \
  | SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" 2>/dev/null | _cview)
printf '%s' "$V" | grep -qF '+45 more warning/error lines omitted' && printf '%s' "$V" | grep -qF 'Warnings/errors (60' \
  && pass || fail "got: $(printf '%s' "$V" | head -3)"

# 4.4.2 generic pass (ideas from headroom lossless_compaction / dense_line_elider).
_gen() { # command, output -> the rewritten view (empty when untouched)
  python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]},"tool_response":{"stdout":sys.stdin.read()},"cwd":"/tmp"}))' "$1" \
    | SUPERCHARGER_STATE="$(mktemp -d)" ${3:+env $3} bash "$HOOK" 2>/dev/null | jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty'
}
REP=$(python3 -c "print('starting build'); print('\n'.join(['waiting for lock on /var/cache/apt'] * 400)); print('build done')")

begin_test "generic: a long run of identical lines collapses to one line and a count"
V=$(_gen "./build.sh" <<<"$REP")
printf '%s' "$V" | grep -qF 'previous line repeated 399 more times' && printf '%s' "$V" | grep -qF 'build done' \
  && printf '%s' "$V" | grep -qF 'starting build' && pass || fail "got: $(printf '%s' "$V" | head -4)"

begin_test "generic: dense minified lines keep head and tail"
DENSE=$(python3 -c "import random; random.seed(1); print('<script>'); [print(''.join(random.choice('abcdef0123456789{}();=') for _ in range(4000))) for _ in range(5)]; print('</script>')")
V=$(_gen "curl -s https://example.com/app.js" <<<"$DENSE")
printf '%s' "$V" | grep -q 'chars elided' && printf '%s' "$V" | grep -qF '</script>' && pass || fail "got: ${V:0:120}"

begin_test "generic: a large output of distinct lines is left alone"
DIST=$(python3 -c "print('\n'.join('row %d: value %d status ok' % (i, i*7) for i in range(600)))")
V=$(_gen "./report.sh" <<<"$DIST")
[ -z "$V" ] && pass || fail "rewrote distinct lines: ${V:0:80}"

begin_test "generic: SUPERCHARGER_COMPACT_GENERIC=0 turns it off"
V=$(_gen "./build.sh" "" SUPERCHARGER_COMPACT_GENERIC=0 <<<"$REP")
[ -z "$V" ] && pass || fail "still rewrote: ${V:0:80}"

begin_test "install: warnings differing only in versions are grouped with a count"
# Only the part after the first ':' is normalised, so distinct packages
# (glob@7 vs rimraf@3) stay distinct while one message repeated per version folds.
INST=$(python3 -c "print('\n'.join(['npm warn ERESOLVE overriding peer dependency: react@18.%d.0' % i for i in range(30)] + ['npm warn deprecated rimraf@3.0.2: Rimraf versions prior to v4 are no longer supported'] + ['resolving %d' % i for i in range(30)] + ['added 900 packages in 12s']))")
V=$(_gen "npm install" <<<"$INST")
printf '%s' "$V" | grep -qF 'x30 similar]' && printf '%s' "$V" | grep -qF 'rimraf@3.0.2' && pass || fail "got: $(printf '%s' "$V" | head -5)"

# 4.4.3: with `pytest -v` the first FAILED line is a one-line progress entry, so
# the excerpt window filled with PASSED neighbours and never showed the assertion.
VERB=$(python3 - <<'PY'
o = "".join("tests/t.py::test_%d PASSED\n" % i for i in range(40))
o += "tests/t.py::test_login FAILED\n" + "".join("tests/u.py::test_%d PASSED\n" % i for i in range(40))
o += "=================================== FAILURES ===================================\n"
o += ">       assert login().status == 200\nE       AssertionError: assert 401 == 200\n"
o += "=========================== short test summary info ============================\n"
o += "FAILED tests/t.py::test_login - AssertionError: assert 401 == 200\n"
o += "========== 1 failed, 80 passed in 2.0s ==========\n"
print(o)
PY
)
begin_test "bash-output-compactor: a -v run's excerpt shows the assertion, not PASSED neighbours"
V=$(_gen "pytest -v" <<<"$VERB")
printf '%s' "$V" | grep -qF 'E       AssertionError: assert 401 == 200' && [ "$(printf '%s' "$V" | grep -c 'PASSED')" -lt 5 ] \
  && pass || fail "got: $(printf '%s' "$V" | head -8)"

# 4.5.x: Bash's updatedToolOutput must be the output OBJECT; a bare string is rejected by Claude Code.
begin_test "bash-output-compactor: updatedToolOutput is the Bash output object (stdout/stderr/interrupted/isImage)"
OUT=$(python3 -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":{"stdout":"".join("abc%d commit %d\n" % (i,i) for i in range(60)),"stderr":"boom","interrupted":False,"isImage":False},"cwd":"/tmp"}))' | SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" 2>/dev/null)
R=$(printf '%s' "$OUT" | jq -c '.hookSpecificOutput.updatedToolOutput | [type, (keys|sort|join(",")), .stderr, .interrupted, .isImage, (.stdout|contains("commits omitted"))]' 2>&1)
[ "$R" = '["object","interrupted,isImage,stderr,stdout","boom",false,false,true]' ] && pass || fail "got: $R"

begin_test "bash-output-compactor: interrupted=true, isImage=true, stderr carried over; junk types coerced"
OUT=$(python3 -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":{"stdout":"".join("abc%d commit %d\n" % (i,i) for i in range(60)),"stderr":"E","interrupted":True,"isImage":True},"cwd":"/tmp"}))' | SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" 2>/dev/null)
R=$(printf '%s' "$OUT" | jq -c '.hookSpecificOutput.updatedToolOutput | [.stderr, .interrupted, .isImage]' 2>&1)
OUT2=$(python3 -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":{"stdout":"".join("abc%d commit %d\n" % (i,i) for i in range(60)),"stderr":5,"interrupted":"yes","isImage":1},"cwd":"/tmp"}))' | SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" 2>/dev/null)
R2=$(printf '%s' "$OUT2" | jq -c '.hookSpecificOutput.updatedToolOutput | [.stderr, .interrupted, .isImage]' 2>&1)
{ [ "$R" = '["E",true,true]' ] && [ "$R2" = '["",false,false]' ]; } && pass || fail "got: $R / $R2"

begin_test "bash-output-compactor: string tool_response emits nothing, exit 0"
OUT=$(python3 -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":"".join("abc%d commit %d\n" % (i,i) for i in range(60)),"cwd":"/tmp"}))' | SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" 2>/dev/null); RC=$?
{ [ "$RC" = 0 ] && [ -z "$OUT" ]; } && pass || fail "rc=$RC out=${OUT:0:80}"

begin_test "bash-output-compactor: list tool_response emits nothing, exit 0"
OUT=$(python3 -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":["".join("abc%d commit %d\n" % (i,i) for i in range(60))],"cwd":"/tmp"}))' | SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" 2>/dev/null); RC=$?
{ [ "$RC" = 0 ] && [ -z "$OUT" ]; } && pass || fail "rc=$RC out=${OUT:0:80}"

# Pattern choice: the program the command RUNS, never a word in an argument.
# _case <label> <command> <python expr for stdout> <want: none|regex> [forbidden regex] [stderr] [interrupted]
_case() {
  begin_test "compactor: $1"
  local body v out rc
  body=$(python3 -c "print($3)")
  out=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]},"tool_response":{"stdout":sys.stdin.read(),"stderr":sys.argv[2],"interrupted":sys.argv[3]=="1"},"cwd":"/tmp"}))' "$2" "${6:-}" "${7:-0}" <<<"$body" \
    | SUPERCHARGER_STATE="$_CST" bash "$HOOK" 2>"$_CST/err"); rc=$?
  v=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty')
  if [ "$4" = none ]; then
    [ "$rc" = 0 ] && [ -z "$out" ] && [ ! -s "$_CST/err" ] && pass || fail "expected output left alone, rc=$rc err=$(head -3 "$_CST/err") got: $(printf '%s' "$v" | head -3)"
  elif printf '%s' "$v" | grep -qE -- "$4" && ! { [ -n "${5:-}" ] && printf '%s' "$v" | grep -qE -- "$5"; }; then
    pass
  else
    fail "want /$4/ without /${5:-}/, got: $(printf '%s' "$v" | head -8)"
  fi
}
_CST=$(mktemp -d)
P='"\n".join("line %d of notes" % i for i in range(200))'
T='"\n".join("ok case %d" % i for i in range(60))'
_case "cat of a javascript file is not AVA" "cat docs/javascript-notes.txt" "$P" none
_case "grep in src/java is not AVA" "grep -rn TODO src/java" "$P" none
_case "a path holding jest and mocha is not a test run" "cat /srv/jest/mocha-notes.txt" "$P" none
_case "heredoc containing npm test is not a test run" $'cat > ci.sh <<\'EOF\'\nnpm test\nEOF\nsh build.sh' "$P" none
_case "quoted text naming npx jest is not a test run" 'grep -rn "a; npx jest" docs' "$P" none
_case "comment naming pytest is not a test run" $'ls -R # then; pytest' "$P" none
_case "git log --grep=pytest is a git log" "git log --grep=pytest" "$P" 'commits omitted' 'Test summary'
_case "git log -p keeps its patch" "git log -p -3" "$P" none
_case "git log --stat keeps its content" "git log --stat" "$P" none
_case "git log then ls keeps the listing" "git log --oneline -1; ls -R" "$P" none
_case "pytest then cat keeps the file" "pytest -q && cat notes.txt" "$P+'\n200 passed in 1.0s'" none
_case "cd, env, redirect and tail around a test run" "cd app && CI=1 timeout 60 npm test 2>&1 | tail -100" "$T+'\nTests:       60 passed, 60 total'" 'no verdict' 'All passed'
_case "npx jest passing" "npx jest" "$T+'\nTests:       60 passed, 60 total\nTime: 3 s'" 'no verdict' 'All passed'
_case "npx jest failing" "npx jest" "$T+'\n  \u25cf sum \u203a adds\n    Expected: 2\n    Received: 3\nTests:       1 failed, 59 passed, 60 total'" 'Received: 3' 'no verdict|All passed'
_case "npx ava passing" "npx ava" "$T+'\n  60 tests passed'" 'no verdict' 'All passed'
_case "npx ava failing" "npx ava" "$T+'\n  \u2718 [fail]: adds numbers\n'+$T+'\n  1 test failed'" 'adds numbers' 'no verdict|All passed'
_case "python -m pytest passing" "FOO=1 python3 -m pytest -q" "$T+'\n60 passed in 1.20s'" 'no verdict' 'All passed'
_case "pnpm exec vitest passing" "pnpm exec vitest run" "$T+'\n      Tests  60 passed (60)'" 'no verdict' 'All passed'
_case "mocha failing keeps the failing line" "npx mocha" "$T+'\n  59 passing\n  1 failing\n  1) math adds'" '1 failing' 'no verdict|All passed'
_case "go test passing" "go test ./..." "$T+'\nPASS\nok  \texample.com/a\t0.3s'" 'no verdict' 'All passed'
_case "go test failing" "go test ./..." "$T+'\n--- FAIL: TestAdd (0.00s)\n    a_test.go:9: got 3\nFAIL\nFAIL\texample.com/a\t0.3s'" 'a_test.go:9: got 3' 'no verdict|All passed'
_case "cargo test passing" "cargo test" "$T+'\ntest result: ok. 60 passed; 0 failed; 0 ignored; 0 measured'" 'no verdict' 'All passed'
_case "cargo test failing: both far-apart panics stay" "cargo test" "\"thread 'a' panicked at src/a.rs:1:\\nfirst boom\\n\"+$T+\"\\nthread 'b' panicked at src/b.rs:2:\\n\"+$T+'\\ntest result: FAILED. 58 passed; 2 failed'" "src/b.rs:2" 'no verdict|All passed'
_case "go test with no summary gives no verdict" "go test ./..." "$T" 'no verdict' 'All passed'
_case "pytest with no summary never says All passed" "pytest -q" "$T" 'no verdict' 'All passed'
_case "npm test with no summary never says All passed" "npm test" "$P" 'no verdict' 'All passed'
_case "failure on stderr blocks All passed" "pytest -q" "$T+'\n60 passed in 1.20s'" 'no verdict' 'All passed' 'Error: teardown failed'
_case "npm ERR! lines survive an install" "npm install" "$T+'\nnpm ERR! code E404'" 'npm ERR! code E404'

# No verdict: whatever tells that the run went wrong stays on screen.
S='"\nTests:       60 passed, 60 total"'
_tell() { # label, command, telling line (appended after a pass summary)
  _case "$1 stays visible, no pass claim" "$2" "$T+$S+'\n'+'''$3'''" "$4" 'All passed'
}
_tell "jest coverage threshold" "npx jest" 'Jest: "global" coverage threshold for statements (90%) not met: 50%' 'coverage threshold'
_case "jest coverage threshold on stderr gives no pass claim" "npx jest" "$T+$S" 'no verdict' 'All passed' 'Jest: coverage threshold not met'
_tell "rc=1" "npm test" 'rc=1' '^rc=1'
_tell "exit code 1" "npm test" 'exit code: 1' 'exit code: 1'
_tell "Killed" "npm test" 'Killed' '^Killed'
_tell "timeout" "npm test" 'Command timed out' 'Command timed out'
_tell "Terminated" "npm test" 'Terminated' '^Terminated'
_tell "tsc error" "npm test" 'src/a.ts(3,1): error TS2322: bad type' 'error TS2322'
_case "interrupted run is left alone" "npm test" "$T+$S" none '' '' 1
_case "go test cut by head is left alone" "go test ./... | head -60" "$T" none
_case "KeyboardInterrupt before the summary is kept" "pytest -q" "'!!!!!!! KeyboardInterrupt !!!!!!!\n'+$T+'\n80 passed in 3.0s'" 'KeyboardInterrupt' 'All passed'
_case "bun (fail) line is kept" "npm test" "'(fail) adds numbers\n'+$T+'\n 60 pass'" '\(fail\) adds numbers' 'All passed'
_case "bun fail count is kept" "npm test" "' 1 fail\n'+$T+'\n 60 pass'" ' 1 fail' 'All passed'
for _f in --dirstat --summary --binary; do
  _case "git log $_f keeps its content" "git log $_f" "$P" none
done

# Failing detail: every title and every reason, repeats included.
M='"\n".join("  %d) Suite\n       case%d:\n\n      AssertionError: same message\n      at x (a.js:1)\n" % (i,i) for i in range(1,13))+"\n"+'"$T"'+"\n  12 failing"'
_case "mocha: all 12 titles stay" "npx mocha" "$M" 'case12:' 'All passed'
_case "mocha: the 7th title stays" "npx mocha" "$M" 'case7:' 'All passed'
begin_test "compactor: mocha keeps all 12 repeated assertion lines"
_n=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"npx mocha"},"tool_response":{"stdout":sys.stdin.read()},"cwd":"/tmp"}))' <<<"$(python3 -c "print($M)")" \
  | SUPERCHARGER_STATE="$_CST" bash "$HOOK" 2>/dev/null | jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty' | grep -c 'AssertionError: same message')
[ "$_n" = 12 ] && pass || fail "kept $_n of 12"
C='"".join("thread \x27t%d\x27 panicked at src/a.rs:%d:\nreason %d here\nnote: run with RUST_BACKTRACE\n" % (i,i,i) for i in range(15))+'"$T"'+"\ntest result: FAILED. 60 passed; 15 failed"'
for _r in 1 7 14; do
  _case "cargo: the reason of panic $_r stays" "cargo test" "$C" "^reason $_r here" 'All passed'
done
_case "more failure lines than the cap: left alone" "pytest -q" "'\n'.join('FAILED t.py::test_%d - boom' % i for i in range(200))" none

# A 200 KB line must not stall any regex. Wide bound: the suite runs on loaded machines.
begin_test "compactor: 200 KB single lines finish in time"
_bad=""
for _cmd in "pytest -q" "npm install" "git log"; do
  for _unit in '::' '1' 'in 1' '= ' ' ' 'Error' '1 passed ' 'at '; do
    _t0=$SECONDS
    python3 -c 'import json,sys; u=sys.argv[2]; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]},"tool_response":{"stdout":"FAIL x\n"+"ok\n"*60+u*(200000//len(u))+"\n"},"cwd":"/tmp"}))' "$_cmd" "$_unit" \
      | SUPERCHARGER_STATE="$_CST" bash "$HOOK" >/dev/null 2>"$_CST/err" || _bad="$_bad [$_cmd/$_unit rc]"
    [ $((SECONDS - _t0)) -lt 60 ] || _bad="$_bad [$_cmd/$_unit $((SECONDS - _t0))s]"
  done
done
[ -z "$_bad" ] && pass || fail "$_bad $(head -3 "$_CST/err")"
# An early failure line followed by 60 clean lines stays visible.
_early() { # label, failure line, wanted regex
  _case "early $1 line stays" "npm test" "'''$2'''+'\n'+$T" "$3" 'All passed'
}
_early "tsc error" 'src/a.ts(3,1): error TS2322: bad type' 'error TS2322'
_early "make error" 'make: *** [Makefile:3: test] Error 2' 'Makefile:3: test'
_early "jest coverage" 'Jest: "global" coverage threshold for statements (90%) not met: 50%' 'coverage threshold'
_early "rc=1" 'rc=1' '^rc=1'
_early "Killed" 'Killed' '^Killed'
_early "Terminated" 'Terminated' '^Terminated'
_early "eslint error" "  3:5  error  'x' is not defined  no-undef" 'no-undef'
_early "phpunit assertion" 'Failed asserting that false is true.' 'Failed asserting that'
E='"\n".join("src/f%d.ts(1,1): error TS2322: bad" % i for i in range(60))'
begin_test "compactor: all 60 tsc error lines stay"
_n=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"npm test"},"tool_response":{"stdout":sys.stdin.read()},"cwd":"/tmp"}))' <<<"$(python3 -c "print($E)")" \
  | SUPERCHARGER_STATE="$_CST" bash "$HOOK" 2>/dev/null | jq -r '.hookSpecificOutput.updatedToolOutput.stdout // empty' | grep -c 'error TS2322')
[ "$_n" = 60 ] && pass || fail "kept $_n of 60"

# Install: never a clean claim, failure lines stay.
_case "install with E404 on stderr claims nothing" "npm install" "$T" '^\[40 earlier lines omitted; no verdict\]' 'No warnings or errors' 'npm ERR! code E404'
_case "install keeps a final rc=1" "npm install" "$T+'\nrc=1'" '^rc=1' 'No warnings or errors'
_case "install keeps sh: not found" "npm install" "'sh: 1: node-gyp: not found\n'+$T" 'node-gyp: not found' 'No warnings or errors'
_case "yarn keeps a coloured error" "yarn install" "'\x1b[31merror\x1b[39m Couldn\x27t find package \"x\"\n'+$T" '^error Couldn.t find package "x"' 'No warnings or errors'
_case "install keeps a failure past the warning cap" "npm install" "'\n'.join('npm warn deprecated pkg%d@1.0.0' % i for i in range(60))+'\nrc=1'" '^rc=1'

begin_test "compactor: full output cannot be saved: left alone"
_f=$(mktemp)
_out=$(python3 -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"npm test"},"tool_response":{"stdout":sys.stdin.read()},"cwd":"/tmp"}))' <<<"$(python3 -c "print($T)")" \
  | SUPERCHARGER_STATE="$_f" bash "$HOOK" 2>/dev/null); _rc=$?
{ [ "$_rc" = 0 ] && [ -z "$_out" ]; } && pass || fail "rc=$_rc out=${_out:0:200}"
rm -f "$_f"

_case "several totals never hide a failed crate" "cargo test --no-fail-fast" "'test result: FAILED. 1 passed; 2 failed; 0 ignored\n'+$T+'\ntest result: ok. 5 passed; 0 failed; 0 ignored'" '^\[Test summary\]' '^\[Test summary\] 5 passed, 0 failed'
_case "excerpt is never negative" "pytest -q" "'FAIL early\n'+$T+'\n=== ERRORS ===\nboom detail\n'+$T" '^boom detail' 'excerpt — -'
_case "omitted line number" "npm test" "'rc=1\n'+$T" '^\[41 lines omitted\]'
_case "carriage-return updates are counted as lines" "npm test" "'FAIL a\n'+$T+'\n'+'\r'.join('progress %d' % i for i in range(300))+'\nend'" '^\[342 lines omitted\]'

begin_test "bash-output-compactor: other fields of the response object are kept"
OUT=$(python3 -c 'import json; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git log --all"},"tool_response":{"stdout":"".join("abc%d commit %d\n" % (i,i) for i in range(60)),"stderr":"","interrupted":False,"isImage":False,"returnCodeInterpretation":"No matches found","persistedOutputPath":"/tmp/p.txt","backgroundTaskId":"b1","later":{"a":1}},"cwd":"/tmp"}))' | SUPERCHARGER_STATE="$_CST" bash "$HOOK" 2>/dev/null)
R=$(printf '%s' "$OUT" | jq -c '.hookSpecificOutput.updatedToolOutput | [.returnCodeInterpretation, .persistedOutputPath, .backgroundTaskId, .later]' 2>&1)
[ "$R" = '["No matches found","/tmp/p.txt","b1",{"a":1}]' ] && pass || fail "got: $R"
rm -rf "$_CST"

report
