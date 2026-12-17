#!/usr/bin/env bash
# Suite for trace-compactor.sh (v2.21.11).
# The hook's scope is Python/Node tracebacks. Its old generic else-branch
# silently rewrote ANY >=2000-char Bash output (first-2000 + last-500) via
# updatedToolOutput, hiding the middle so Claude acted on it as if complete.
# Now generic truncation is opt-in; tracebacks still compact.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
H="$REPO_DIR/hooks/trace-compactor.sh"

# build a >2000-char python traceback
PY_TB=$(python3 - <<'PY'
tb = "Traceback (most recent call last):\n"
for i in range(60):
    tb += '  File "/app/mod%d.py", line %d, in fn%d\n    do_something_%d()\n' % (i, i*7, i, i)
tb += "ValueError: something broke\n"
print(tb)
PY
)
# build a >2000-char plain output (NOT a traceback)
PLAIN=$(python3 -c "print(chr(10).join('data line %d with content here' % i for i in range(200)))")

jout() { python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':{'stdout':sys.stdin.read()}}))"; }

begin_test "trace-compactor: python traceback is still compacted"
OUT=$(printf '%s' "$PY_TB" | jout | bash "$H" 2>/dev/null)
echo "$OUT" | grep -q 'frames collapsed' && pass || fail "traceback not compacted: ${OUT:0:80}"

# 4.4.2: the old hook replaced the WHOLE output with one line when it held a
# traceback, so the rest of a test run vanished. Frames collapse; the rest stays.
_view() { python3 -c "import json,sys; d=sys.stdin.read().strip(); print(json.loads(d)['hookSpecificOutput']['updatedToolOutput']['stdout'] if d else '')"; }
RUN=$(python3 - <<'PY'
out = "tests/test_a.py::test_one PASSED\ntests/test_a.py::test_two PASSED\n"
out += "Traceback (most recent call last):\n"
out += '  File "/repo/app/main.py", line 10, in run\n    handle(req)\n'
for i in range(40):
    out += '  File "/usr/lib/python3.12/site-packages/fw/core%d.py", line %d, in call\n    return self.next(x)\n' % (i, i)
out += '  File "/repo/app/handler.py", line 42, in handle\n    raise KeyError(key)\n'
out += "KeyError: 'user_id'\n\n"
out += "During handling of the above exception, another exception occurred:\n\n"
out += "Traceback (most recent call last):\n"
out += '  File "/repo/app/main.py", line 12, in run\n    report(e)\n'
out += "RuntimeError: report failed\n"
out += "tests/test_b.py::test_three PASSED\nFAILED tests/test_a.py::test_four - KeyError: 'user_id'\n"
print(out)
PY
)
V=$(printf '%s' "$RUN" | jout | bash "$H" 2>/dev/null | _view)

begin_test "trace-compactor: the rest of a test run survives a traceback"
_lost=""
for want in 'test_one PASSED' 'test_two PASSED' 'test_three PASSED' 'FAILED tests/test_a.py::test_four'; do
  printf '%s' "$V" | grep -qF "$want" || _lost="$_lost '$want'"
done
[ -z "$_lost" ] && pass || fail "lost:$_lost"

begin_test "trace-compactor: exception lines and chained-exception lines are kept"
_lost=""
for want in "KeyError: 'user_id'" 'During handling of the above exception' 'RuntimeError: report failed'; do
  printf '%s' "$V" | grep -qF "$want" || _lost="$_lost '$want'"
done
[ -z "$_lost" ] && pass || fail "lost:$_lost"

begin_test "trace-compactor: library frames collapse, app frames and the innermost frame stay"
printf '%s' "$V" | grep -q 'library frames collapsed' \
  && printf '%s' "$V" | grep -qF '/repo/app/handler.py", line 42' \
  && printf '%s' "$V" | grep -qF '/repo/app/main.py", line 10' \
  && [ "$(printf '%s' "$V" | grep -c 'site-packages')" -le 5 ] && pass \
  || fail "got: $(printf '%s' "$V" | head -20)"

begin_test "trace-compactor: node_modules frames collapse, the error message stays"
NODE=$(python3 - <<'PY'
out = "TypeError: Cannot read properties of undefined (reading 'id')\n"
out += "    at getUser (/repo/src/users.js:12:9)\n"
for i in range(40):
    out += "    at Layer.handle (/repo/node_modules/express/lib/router/layer%d.js:95:5)\n" % i
out += "    at main (/repo/src/index.js:3:1)\n"
print(out)
PY
)
V=$(printf '%s' "$NODE" | jout | bash "$H" 2>/dev/null | _view)
printf '%s' "$V" | grep -qF "TypeError: Cannot read properties" && printf '%s' "$V" | grep -q 'library frames collapsed' \
  && printf '%s' "$V" | grep -qF '/repo/src/users.js:12:9' && pass || fail "got: $(printf '%s' "$V" | head -8)"

begin_test "trace-compactor: a short stack is left alone even in a long output"
SHORT=$(python3 -c "
print(chr(10).join('log line %d' % i for i in range(150)))
print('Traceback (most recent call last):')
print('  File \"/repo/a.py\", line 1, in f')
print('    g()')
print('ValueError: x')")
OUT=$(printf '%s' "$SHORT" | jout | bash "$H" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "rewrote a 1-frame traceback: ${OUT:0:80}"

begin_test "trace-compactor: generic large output is NOT rewritten by default (no updatedToolOutput)"
OUT=$(printf '%s' "$PLAIN" | jout | bash "$H" 2>/dev/null)
echo "$OUT" | grep -q 'updatedToolOutput' && fail "generic output silently truncated (middle hidden): ${OUT:0:80}" || pass

begin_test "trace-compactor: generic truncation works when opted in"
OUT=$(printf '%s' "$PLAIN" | jout | SUPERCHARGER_TRACE_COMPACT_GENERIC=1 bash "$H" 2>/dev/null)
echo "$OUT" | grep -q 'updatedToolOutput' && pass || fail "opt-in generic truncation did not fire: ${OUT:0:80}"

# 4.5.x: the hook's own EXIT trap replaced lib-suppress's timing trap, so a compacting run wrote no timing record.
begin_test "trace-compactor: a compacting run still writes its hook-timing record (EXIT trap chains it)"
_TS=$(mktemp -d); mkdir -p "$_TS/scope"; : >"$_TS/scope/.profiling"
_tc_lines() { cat "$_TS"/audit/*.jsonl 2>/dev/null | wc -l | tr -d ' '; }
_B=$(_tc_lines)
printf '%s' "$PY_TB" | jout | SUPERCHARGER_STATE="$_TS" bash "${TC_HOOK:-$H}" >/dev/null 2>&1
_A=$(_tc_lines)
[ $((_A - _B)) -eq 1 ] && pass || fail "timing records delta=$((_A - _B)) (want 1)"
rm -rf "$_TS"

begin_test "trace-compactor: short output is ignored (exit 0, no output)"
OUT=$(printf '%s' "hello short" | jout | bash "$H" 2>/dev/null)
[ -z "$OUT" ] && pass || fail "short output produced hook output: ${OUT:0:80}"

# 4.5.x: Bash's updatedToolOutput must be the output OBJECT; a bare string is rejected by Claude Code.
begin_test "trace-compactor: updatedToolOutput is the Bash output object (stdout/stderr/interrupted/isImage)"
OUT=$(printf '%s' "$PY_TB" | python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':{'stdout':sys.stdin.read(),'stderr':'boom','interrupted':False,'isImage':False}}))" | bash "$H" 2>/dev/null)
R=$(printf '%s' "$OUT" | jq -c '.hookSpecificOutput.updatedToolOutput | [type, (keys|sort|join(",")), .stderr, .interrupted, .isImage, (.stdout|contains("frames collapsed"))]' 2>&1)
[ "$R" = '["object","interrupted,isImage,stderr,stdout","boom",false,false,true]' ] && pass || fail "got: $R"

begin_test "trace-compactor: string tool_response emits nothing, exit 0"
OUT=$(printf '%s' "$PY_TB" | python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':sys.stdin.read()}))" | bash "$H" 2>/dev/null); RC=$?
{ [ "$RC" = 0 ] && [ -z "$OUT" ]; } && pass || fail "rc=$RC out=${OUT:0:80}"

begin_test "trace-compactor: list tool_response emits nothing, exit 0"
OUT=$(printf '%s' "$PY_TB" | python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':[sys.stdin.read()]}))" | bash "$H" 2>/dev/null); RC=$?
{ [ "$RC" = 0 ] && [ -z "$OUT" ]; } && pass || fail "rc=$RC out=${OUT:0:80}"

# Strict field types: interrupted/isImage carry over as real booleans, stderr as a string.
begin_test "trace-compactor: interrupted=true, isImage=true, stderr carried over; junk types coerced"
OUT=$(printf '%s' "$PY_TB" | python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':{'stdout':sys.stdin.read(),'stderr':'E','interrupted':True,'isImage':True}}))" | bash "$H" 2>/dev/null)
R=$(printf '%s' "$OUT" | jq -c '.hookSpecificOutput.updatedToolOutput | [.stderr, .interrupted, .isImage]' 2>&1)
OUT2=$(printf '%s' "$PY_TB" | python3 -c "import json,sys; print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':{'stdout':sys.stdin.read(),'stderr':5,'interrupted':'yes','isImage':1}}))" | bash "$H" 2>/dev/null)
R2=$(printf '%s' "$OUT2" | jq -c '.hookSpecificOutput.updatedToolOutput | [.stderr, .interrupted, .isImage]' 2>&1)
{ [ "$R" = '["E",true,true]' ] && [ "$R2" = '["",false,false]' ]; } && pass || fail "got: $R / $R2"

# Linux caps ONE env/arg string at 131072 bytes (execve E2BIG, rc 126). A wrapper python3
# on PATH reproduces that cap on any OS: it fails like execve if any env string is >= 131072.
_CAPDIR=$(mktemp -d)
_REALPY=$(command -v python3)
cat >"$_CAPDIR/python3" <<WRAP
#!/bin/sh
if "$_REALPY" -c 'import os,sys; sys.exit(1 if any(len(k)+len(v)+2>131072 for k,v in os.environ.items()) else 0)'; then
  exec "$_REALPY" "\$@"
fi
echo 'Argument list too long' >&2
exit 126
WRAP
chmod +x "$_CAPDIR/python3"

_capped() { PATH="$_CAPDIR:$PATH" bash "$H" 2>/dev/null; }

begin_test "trace-compactor: ~124000-byte plain traceback output (payload JSON > 131072) still compacts under the env cap"
python3 - >"$_CAPDIR/plain.json" <<'PY'
import json
out = "Traceback (most recent call last):\n"
i = 0
# 124000, not 128000: on Windows the hook's python fallback prints CRLF, adding one byte per line
# (about 4.4k here), and 128k + CRLF = 132384 overran the emulated cap (Windows run 49996294532).
while len(out) < 124000:
    out += '  File "/app/m%d.py", line %d, in f%d\n    call_%d()\n' % (i, i, i, i); i += 1
out += "ValueError: boom\n"
print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':{'stdout':out,'stderr':'','interrupted':False,'isImage':False}}))
PY
SZ=$(wc -c <"$_CAPDIR/plain.json" | tr -d ' ')
OUT=$(_capped <"$_CAPDIR/plain.json"); RC=$?
T=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.updatedToolOutput | type' 2>&1)
{ [ "$RC" = 0 ] && [ "$T" = object ] && [ "$SZ" -gt 131072 ]; } && pass || fail "rc=$RC type=$T payload=$SZ"

begin_test "trace-compactor: <131072-byte-raw escape-heavy (tabs/quotes/ANSI) traceback output still compacts under the env cap"
python3 - >"$_CAPDIR/esc.json" <<'PY'
import json
out = "Traceback (most recent call last):\n"
i = 0
while len(json.dumps(out)) < 131500:
    out += '  File "/app/m%d.py", line %d, in f%d\n    call("\t\x1b[31m\t\"\t\"\t\"")\n' % (i, i, i); i += 1
assert len(out) < 131072
out += "ValueError: boom\n"
print(json.dumps({'tool_name':'Bash','cwd':'/tmp','tool_response':{'stdout':out,'stderr':'','interrupted':False,'isImage':False}}))
PY
SZ=$(wc -c <"$_CAPDIR/esc.json" | tr -d ' ')
OUT=$(_capped <"$_CAPDIR/esc.json"); RC=$?
T=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.updatedToolOutput | type' 2>&1)
{ [ "$RC" = 0 ] && [ "$T" = object ] && [ "$SZ" -gt 131072 ]; } && pass || fail "rc=$RC type=$T payload=$SZ"
rm -rf "$_CAPDIR"


report
