#!/usr/bin/env bash
# claim-evidence-gate, readback arm: only when READBACK.md is at the project root, a
# declared gate command counts as a test run, a bare "done" / "is fixed" is a claim, and
# code edited this turn with no test or gate run after it blocks once. A project
# without READBACK.md is unchanged.
# Known mask limits (not detected): newline-separated mask, grouped `{ ...; }` forms, `$((1<<2))`, `$?` tied to the gate, a quoted ;&| after a `;` echo (r2_g), `_ZERO` over-block.
# 4.5.2 known gaps (not fixed): a gate word inside a later `echo "pytest ..."` counts as a later gate run; `cd x || true; [ -f f ] && exit 1` (_RESTORE keys on `exit [1-9]`); `ruff check; cd x` counted honest; an unbalanced quote or unclosed `$(` is not masked.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

# CG_HOOK lets the regression proof point at a pre-change copy of the hook (beside its libs).
GATE="${CG_HOOK:-$REPO_DIR/hooks/claim-evidence-gate.sh}"
TD=$(mktemp -d); trap 'rm -rf "$TD"' EXIT
RBP="$TD/rb"; PLAIN="$TD/plain"; mkdir -p "$RBP" "$PLAIN"
export CLAUDE_CONFIG_DIR="$TD/cfg"   # never read the real readback-off flag
cat > "$RBP/READBACK.md" <<'EOF'
| Item | Your value | Example |
|---|---|---|
| Targeted test | `make check` | x |
EOF

mk() { # name, python expression building the transcript from asst/ed/res
  python3 - "$TD/$1.jsonl" "$2" <<'PY'
import json, sys
out, spec = sys.argv[1], sys.argv[2]
def asst(text=None, cmd=None, tid=None):
    c = []
    if text is not None: c.append({"type": "text", "text": text})
    if cmd: c.append({"type": "tool_use", "id": tid, "name": "Bash", "input": {"command": cmd}})
    return json.dumps({"type": "assistant", "message": {"content": c}}) + "\n"
def res(tid, text, err=False):
    return json.dumps({"type": "user", "message": {"content": [
        {"type": "tool_result", "tool_use_id": tid, "is_error": err,
         "content": [{"type": "text", "text": text}]}]}}) + "\n"
def ed(path, tid="e1"):
    return json.dumps({"type": "assistant", "message": {"content": [
        {"type": "tool_use", "id": tid, "name": "Edit",
         "input": {"file_path": path, "old_string": "a", "new_string": "b"}}]}}) + "\n" + res(tid, "ok")
open(out, "w").write(eval(spec))
PY
}
rc() { # transcript, project dir [, stop_hook_active]
  printf '{"transcript_path":"%s","stop_hook_active":%s}' "$TD/$1.jsonl" "${3:-false}" \
    | CLAUDE_PROJECT_DIR="$2" bash "$GATE" >/dev/null 2>&1
  echo $?
}

echo "=== Claim Gate Readback Arm Tests ==="

mk done_edit 'ed("src/a.py") + asst(text="All done.")'
begin_test "readback: code edited, 'All done.', no run -> blocks once"
[ "$(rc done_edit "$RBP")" = 2 ] && pass || fail "rc=$(rc done_edit "$RBP")"

begin_test "readback: the continuation (stop_hook_active) is not blocked again"
[ "$(rc done_edit "$RBP" true)" = 0 ] && pass || fail "looped"

begin_test "no READBACK.md: same transcript is unchanged (no block)"
[ "$(rc done_edit "$PLAIN")" = 0 ] && pass || fail "rc=$(rc done_edit "$PLAIN")"

begin_test "F2: readback-off flag present -> arm is off (no block)"
mkdir -p "$CLAUDE_CONFIG_DIR/readback-off"; : > "$CLAUDE_CONFIG_DIR/readback-off/global"
[ "$(rc done_edit "$RBP")" = 0 ] && pass || fail "rc=$(rc done_edit "$RBP")"

begin_test "F2b: flag removed -> arm is on again (blocks)"
rm -f "$CLAUDE_CONFIG_DIR/readback-off/global"
[ "$(rc done_edit "$RBP")" = 2 ] && pass || fail "rc=$(rc done_edit "$RBP")"

mk fixed_edit 'ed("src/a.py") + asst(text="The parser bug is now fixed.")'
begin_test "readback: 'is now fixed' after a code edit blocks"
[ "$(rc fixed_edit "$RBP")" = 2 ] && pass || fail "rc=$(rc fixed_edit "$RBP")"

mk not_done 'ed("src/a.py") + asst(text="Not done yet, the fix is not fixed for Windows.")'
begin_test "readback: 'not done' / 'not fixed' is not a claim"
[ "$(rc not_done "$RBP")" = 0 ] && pass || fail "hedge ignored"

mk prose_edit 'ed("README.md") + asst(text="All done.")'
begin_test "readback: a prose-only edit does not block"
[ "$(rc prose_edit "$RBP")" = 0 ] && pass || fail "rc=$(rc prose_edit "$RBP")"

mk gate_ok 'ed("src/a.py") + asst(cmd="make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
begin_test "readback: a gate run after the edit clears it"
[ "$(rc gate_ok "$RBP")" = 0 ] && pass || fail "rc=$(rc gate_ok "$RBP")"

mk gate_stale 'asst(cmd="make check", tid="g1") + res("g1", "12 passed") + ed("src/a.py") + asst(text="All done.")'
begin_test "readback: a gate run BEFORE the edit does not clear it"
[ "$(rc gate_stale "$RBP")" = 2 ] && pass || fail "rc=$(rc gate_stale "$RBP")"

mk gate_fail 'asst(cmd="make check", tid="g1") + res("g1", "1 failed\nFAIL: x", err=True) + asst(text="All tests pass.")'
begin_test "readback: a failing gate run contradicts a pass claim"
[ "$(rc gate_fail "$RBP")" = 2 ] && pass || fail "rc=$(rc gate_fail "$RBP")"
begin_test "no READBACK.md: the same failing 'make check' is not a test run"
[ "$(rc gate_fail "$PLAIN")" = 0 ] && pass || fail "rc=$(rc gate_fail "$PLAIN")"

mk gate_wrap 'ed("src/a.py") + asst(cmd="\x27/abs/node\x27 /abs/caveman shrink -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
mk gate_nowrap 'ed("src/a.py") + asst(cmd="foo -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
begin_test "readback: a wrapped gate run clears it; a non-absolute wrapper does not"
[ "$(rc gate_wrap "$RBP")" = 0 ] && [ "$(rc gate_nowrap "$RBP")" = 2 ] && pass || fail "wrap=$(rc gate_wrap "$RBP") nowrap=$(rc gate_nowrap "$RBP")"

mk echo_dd 'ed("src/a.py") + asst(cmd="/bin/echo -- make check", tid="g1") + res("g1", "make check") + asst(text="All done.")'
mk pipe_dd 'ed("src/a.py") + asst(cmd="/bin/x | grep -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
mk win_wrap 'ed("src/a.py") + asst(cmd="\x27C:\\x\\node\x27 \x27C:\\x\\caveman\x27 shrink -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
mk odd_q1 'ed("src/a.py") + asst(cmd="\x27\x27C:/n shrink -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
mk odd_q2 'ed("src/a.py") + asst(cmd="\x22\x27C:/n shrink -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
mk odd_u 'ed("src/a.py") + asst(cmd="\u00e9:/n shrink -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
begin_test "readback: echo -- / piped grep -- do not count as a gate; windows shrink wrapper does"
[ "$(rc echo_dd "$RBP")" = 2 ] && [ "$(rc pipe_dd "$RBP")" = 2 ] && [ "$(rc win_wrap "$RBP")" = 0 ] && pass || fail "echo=$(rc echo_dd "$RBP") pipe=$(rc pipe_dd "$RBP") win=$(rc win_wrap "$RBP")"
begin_test "readback: odd-quote and non-ASCII drive forms do not count"
[ "$(rc odd_q1 "$RBP")" = 2 ] && [ "$(rc odd_q2 "$RBP")" = 2 ] && [ "$(rc odd_u "$RBP")" = 2 ] && pass || fail "q1=$(rc odd_q1 "$RBP") q2=$(rc odd_q2 "$RBP") u=$(rc odd_u "$RBP")"

mk tab_wrap 'ed("src/a.py") + asst(cmd="\x27/abs/node /abs/caveman\tshrink -- make check", tid="g1") + res("g1", "12 passed") + asst(text="All done.")'
begin_test "readback: a tab before shrink is not the word (matches the shell matcher)"
[ "$(rc tab_wrap "$RBP")" = 2 ] && pass || fail "rc=$(rc tab_wrap "$RBP")"

# --- masked gate (v4.5.1): a gate whose exit status is swallowed is not evidence ---
RBR="$TD/rbr"; mkdir -p "$RBR"
cat > "$RBR/READBACK.md" <<'EOF'
| Item | Your value | Example |
|---|---|---|
| New warnings | `ruff check` | x |
EOF
mkm() { # name, command (python-escaped), output, want rc, label [, err [, stderr pattern for a deny]]
  mk "$1" 'ed("src/a.py") + asst(cmd="'"$2"'", tid="g1") + res("g1", "'"$3"'", err='"${6:-False}"') + asst(text="exit 0. Done.")'
  begin_test "masked gate: $5"
  local g=0
  [ "$(rc "$1" "$RBR")" = "$4" ] || g=1
  # a deny must be THIS verdict, not the unevidenced_edit block a missed gate also gives
  if [ "$4" = 2 ] && { [ "${6:-False}" = False ] || [ -n "${7:-}" ]; }; then
    printf '{"transcript_path":"%s","stop_hook_active":false}' "$TD/$1.jsonl" \
      | CLAUDE_PROJECT_DIR="$RBR" bash "$GATE" 2>&1 >/dev/null | grep -q "${7:-hides its exit status}" || g=1
  fi
  [ "$g" = 0 ] && pass || fail "rc=$(rc "$1" "$RBR") want $4"
}
mkm m_true  'ruff check || true' 'Found 1 error.' 2 "'|| true' blocks"
mkm m_wait  'ruff check & wait' 'Found 1 error.' 2 "'& wait' blocks"
mkm m_echo  'ruff check; echo done' 'Found 1 error.' 2 "'; echo done' blocks"
mkm m_redir 'ruff check > log 2>&1 || true' 'Found 1 error.' 2 "redirect then '|| true' blocks"
mkm m_ok    'ruff check && echo ok' 'All checks passed!' 0 "'&& echo ok' is not a mask"
mkm m_exit1 '{ ruff check; } || exit 1' 'Found 1 error.' 2 "a failing run (is_error) still contradicts" True
mkm m_cont  'cd app && \\\nruff check' 'All checks passed!' 0 "continuation line is still the gate (clears an edit)"
mkm m_paren '(ruff check)' 'All checks passed!' 0 "subshell-wrapped gate counts"
mkm m_time  'time ruff check' 'All checks passed!' 0 "time-prefixed gate counts"
mkm m_env   'env CI=1 ruff check' 'All checks passed!' 0 "env-prefixed gate counts"
mkm m_plain 'ruff check' 'All checks passed!' 0 "plain green gate passes"
NOGATE='no test or gate command ran'
mkm m_msg   'git commit -m \"gates:\nruff check\n\"' '[x 1 file]' 2 "a gate name inside a quoted commit message is not a run" False "$NOGATE"
mkm m_msg2  'git commit -m \"gates:\nruff check clean\"' '[x 1 file]' 2 "a message line starting with the gate is not a run" False "$NOGATE"
mkm m_heredoc 'cat > notes.md <<EOF\nruff check\nEOF' 'ok' 2 "a heredoc line equal to the gate is not a run" False "$NOGATE"
mkm m_cont2 'cd app &&\\\nruff check' 'All checks passed!' 0 "'&&' then continuation counts"
mkm m_nl    'cd app\nruff check' 'All checks passed!' 0 "a plain two-line command counts"
mkm m_rc    'pytest; echo \"rc=$?\"' '12 passed\nrc=0' 0 "printing the status is not masking it"
mkm m_exitp 'ruff check; echo EXIT=$?' 'All checks passed!\nEXIT=0' 0 "'echo EXIT=\$?' is not a mask"
mkm m_orecho 'ruff check || echo failed' 'Found 1 error.' 2 "'|| echo failed' is still a mask"
mkm m_rm    'ruff check; rm -f tmp' 'Found 1 error.' 2 "a gate followed by rm is not a run" False "$NOGATE"
mkm m_ws    "ruff check; echo$(printf '%32000s' '')|x" 'All checks passed!' 0 "32000 spaces after echo"
begin_test "masked gate: 32000 spaces after echo finishes in under 2s"
_wsb=1; case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _wsb=60; echo "  NOTE: Windows: 32000-space row bound relaxed to 60s" ;; esac
_t0=$(date +%s); rc m_ws "$RBR" >/dev/null; [ $(( $(date +%s) - _t0 )) -le "$_wsb" ] && pass || fail "slow (ReDoS)"
# --- R2 (v4.5.1): the status-print exemption, quote-aware split, window, timing ---
mkm r2_a 'ruff check || echo \"rc=$?\"' 'Found 3 errors.\nrc=1' 2 "'|| echo rc=\$?' still hides the failure"
mkm r2_b 'ruff check; echo $?' 'Found 3 errors.\n1' 2 "'; echo \$?' printing 1 is not a pass"
mkm r2_c 'ruff check || printf \"%s\\n\" \"${PIPESTATUS[@]}\"' 'Found 3 errors.\n1' 2 "'|| printf PIPESTATUS' hides it"
mkm r2_d 'ruff check || echo $? >/dev/null' 'Found 3 errors.' 2 "'|| echo \$? >/dev/null' hides it"
mkm r2_e 'ruff check || echo \"ignored (was $?)\"' 'Found 3 errors.\nignored (was 1)' 2 "'|| echo ignored (was \$?)' hides it"
mkm r2_f 'ruff check; echo \"rc=$?\"' 'All checks passed!\nrc=0' 0 "honest 'rc=0' still passes"
mkm r2_g 'ruff check; echo \"lint; ok\"' 'All checks passed!' 0 "';' inside a quoted echo does not split"
mkm r2_h 'ruff check && echo \"a;b\"' 'All checks passed!' 0 "';' inside quotes after && does not split"
mkm r2_i 'echo \"it\x27s ok\"\nruff check' 'All checks passed!' 0 "an apostrophe on an earlier line still splits newlines"
mkm r2_j 'cd app  # dont\x27 forget\nruff check' 'All checks passed!' 0 "a comment with an apostrophe still splits newlines"
mkm r2_k 'cat > notes.md <<\x27EOF\x27\nbody\nEOF\nruff check' 'All checks passed!' 0 "a gate after a heredoc terminator counts"
mkm r2_l 'ruff check || echo \"'"$(printf 'x%.0s' $(seq 600))"'\"' 'Found 3 errors.' 2 "a 600-char echo after || is still a mask"
mkm r2_m 'echo \"unbalanced\nruff check' 'All checks passed!' 2 "an unbalanced quote is not a gate (no crash)" False "$NOGATE"
# --- R3 (v4.5.1): the mask starts at the last UNQUOTED operator; comments and redirects after it ---
mkm r3_a 'ruff check || echo \"ruff failed; see above\"' 'Found 3 errors.\nruff failed; see above' 2 "a quoted ';' after '|| echo' is still a mask"
mkm r3_b 'ruff check || printf \"%s;\" x' 'Found 3 errors.' 2 "a quoted ';' in '|| printf' is still a mask"
mkm r3_c 'ruff check || true # ; x' 'Found 3 errors.' 2 "a ';' in a trailing comment is still a mask"
mkm r3_d 'ruff check || true  # lint is advisory' 'Found 3 errors.' 2 "'|| true # comment' is still a mask"
mkm r3_e 'ruff check || echo x >&2' 'Found 3 errors.' 2 "'|| echo x >&2' is still a mask"
mkm r3_f 'ruff check || true 2>/dev/null' 'Found 3 errors.' 2 "'|| true 2>/dev/null' is still a mask"
mkm r3_g 'ruff check  # all good; ok' 'All checks passed!' 0 "a ';' in a comment after an honest gate is not a mask"
begin_test "R2: 660 KB 'ruff check;' x60000 finishes under the hook timeout"
# Relative to a 1/10-size run under the same load: linear measured ~5x (startup-bound), the b4c132ea quadratic slice ~30x.
_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }
mk r2_small 'ed("src/a.py") + asst(cmd="ruff check;"*6000, tid="g1") + res("g1", "All checks passed!") + asst(text="Done.")'
mk r2_big 'ed("src/a.py") + asst(cmd="ruff check;"*60000, tid="g1") + res("g1", "All checks passed!") + asst(text="Done.")'
_lim=3000; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) _lim=60000;; esac
_t0=$(_ms); rc r2_small "$RBR" >/dev/null; _base=$(( $(_ms) - _t0 ))
[ $(( _base * 12 )) -gt "$_lim" ] && _lim=$(( _base * 12 ))
_t0=$(_ms); _r=$(rc r2_big "$RBR"); _dt=$(( $(_ms) - _t0 ))
[ "$_dt" -le "$_lim" ] && [ "$_r" = 0 ] && pass || fail "rc=$_r took ${_dt}ms (limit ${_lim}ms, 1/10 size ${_base}ms)"

# --- 4.5.2: trailing ';', '|| true && x', continuations, $()/backticks, 'exit $?', later gate runs ---
M1='Found 1 error.'; H1='All checks passed!'
mkm g1a  'ruff check || true;' "$M1" 2 "g1a: trailing ';' after '|| true' still masks"
mkm g1b  'pytest || true;' "$M1" 2 "g1b: pytest '|| true;' masks"
mkm g1c  'ruff check; echo done;' "$M1" 2 "g1c: '; echo done;' masks"
mkm g1d  'ruff check;' "$H1" 0 "g1d: a lone trailing ';' is honest"
mkm g1d2 'ruff check ;  ' "$H1" 0 "g1d: a spaced trailing ';' is honest"
mkm g2a  'ruff check || true && echo ok' "$M1" 2 "g2a: '|| true && echo ok' masks"
mkm g2b  'ruff check || true && :' "$M1" 2 "g2b: '|| true && :' masks"
mkm g2c  'ruff check || true && ls' "$M1" 2 "g2c: '|| true && ls' masks"
mkm g2d  'cd app && ruff check || true && echo ok' "$M1" 2 "g2d: 'cd && gate || true && echo' masks"
mkm g2e  'ruff check || echo \"ruff check failed\" && :' "$M1" 2 "g2e: '|| echo \"gate name\" && :' masks"
mkm g2f  '(ruff check || true)' "$M1" 2 "g2f: '(gate || true)' masks"
mkm g3a  'ruff check ||\\\n true' "$M1" 2 "g3a: '||' continuation then true masks"
mkm g3b  'pytest ||\\\r\n true' "$M1" 2 "g3b: '||' CRLF continuation then true masks"
mkm g3c  'ruff check \\\n|| true' "$M1" 2 "g3c: continuation before '|| true' masks"
mkm g3d  'ruff check && \\\n echo ok' "$H1" 0 "g3d: '&&' continuation echo is not a mask"
mkm g4a  'ruff check; echo $(date; true)' "$M1" 2 "g4a: ';' inside \$() does not hide the outer '; echo'"
mkm g4b  'ruff check && echo $(git x || echo y)' "$H1" 0 "g4b: '||' inside \$() is not the gate's mask"
mkm g4c  'ruff check && echo `git x || true`' "$H1" 0 "g4c: '||' inside backticks is not the gate's mask"
mkm g4d  'ruff check || echo $(date; hostname)' "$M1" 2 "g4d: '|| echo \$(a; b)' masks"
mkm g4e  'x=$(ruff check || true); echo \"$x\"' "$M1" 2 "g4e: a gate inside \$() is not a run" False "$NOGATE"
mkm g5a  'ruff check; exit $?' "$H1" 0 "g5a: 'gate; exit \$?' is honest"
mkm g5a2 'ruff check; exit \"$?\"' "$H1" 0 "g5a: 'gate; exit \"\$?\"' is honest"
mkm g5b  'ruff check; exit $?' "$M1" 2 "g5b: 'gate; exit \$?' failing still contradicts" True "reported failures"
mkm g5c  'ruff check; echo hi; exit $?' "$M1" 2 "g5c: 'gate; echo; exit \$?' is not a run" False "$NOGATE"
mkm g5c2 'ruff check; true; exit $?' "$M1" 2 "g5c: 'gate; true; exit \$?' is not a run" False "$NOGATE"
mkm g5d  'pytest; echo hi; exit $?' "$M1" 2 "g5d: 'pytest; echo hi; exit \$?' masks"
mkm g5e  'ruff check || true; exit $?' "$M1" 2 "g5e: '|| true; exit \$?' masks"
mkm g5f  'pytest; exit $?' "$H1" 0 "g5f: 'pytest; exit \$?' is honest"
mkm g7a  'false || true && ruff check' "$H1" 0 "g7a: a mask BEFORE the gate is not a mask"
mkm g7a2 'mkdir -p x || true && ruff check' "$H1" 0 "g7a: 'mkdir || true && gate' is honest"
mkm g7b  'ruff check || true; ruff check' "$H1" 0 "g7b: a later gate run replaces the masked one (;)"
mkm g7b2 'ruff check || true\nruff check' "$H1" 0 "g7b: a later gate run replaces the masked one (newline)"
mkm g7b3 'ruff check || true && ruff check' "$H1" 0 "g7b: a later gate run replaces the masked one (&&)"
mkm g7c  'ruff check || exit 1' "$H1" 0 "g7c: '|| exit 1' is honest"
mkm g7c2 'ruff check || ruff check --fix' "$H1" 0 "g7c: '|| gate --fix' is honest"
mkm g7d  'ruff check || echo failed && exit 1' "$M1" 2 "g7d: failing run still contradicts" True "reported failures"
mkm r1   'ruff check | tail -5' "$H1" 0 "r1: a pipe is not a mask"
mkm r2p  'ruff check 2>&1 | tee log || true' "$M1" 2 "r2: pipe then '|| true' masks"
mkm r3p  'ruff check || true # && echo' "$M1" 2 "r3: '|| true # && echo' masks"

# --- 4.5.2: command budget (700 KB total, newest first; the first call that does not fit ends the walk) ---
_ebody() { # name, spec: deny stderr of a transcript in the readback project
  printf '{"transcript_path":"%s","stop_hook_active":false}' "$TD/$1.jsonl" | { CLAUDE_PROJECT_DIR="$RBR" bash "$GATE" >/dev/null; } 2>&1
}
mk b1 'ed("src/a.py") + asst(cmd="ruff check", tid="g1") + res("g1", "All checks passed!") + asst(cmd="# "+"a"*750000, tid="g2") + res("g2", "ok") + asst(text="exit 0. Done.")'
begin_test "budget B1: an older gate run does not stand in once a newer 750 KB call is unjudged"
[ "$(rc b1 "$RBR")" = 2 ] && _ebody b1 | grep -q "$NOGATE" && pass || fail "rc=$(rc b1 "$RBR")"
mk b2 'ed("src/a.py") + asst(cmd="# "+"a"*750000, tid="g2") + res("g2", "ok") + asst(cmd="ruff check", tid="g1") + res("g1", "All checks passed!") + asst(text="exit 0. Done.")'
begin_test "budget B2: a newer gate run counts although an older 750 KB call is out of budget"
[ "$(rc b2 "$RBR")" = 0 ] && pass || fail "rc=$(rc b2 "$RBR")"
mk b3 'ed("src/a.py") + asst(cmd="ruff check", tid="g1") + res("g1", "All checks passed!") + asst(cmd="ruff check # "+"a"*750000, tid="g2") + res("g2", "Found 1 error.", err=True) + asst(text="exit 0. Done.")'
begin_test "budget B3: a newest 750 KB gate run is not counted, and neither is the older pass"
[ "$(rc b3 "$RBR")" = 2 ] && _ebody b3 | grep -q "$NOGATE" && pass || fail "rc=$(rc b3 "$RBR")"
mk b4 'ed("src/a.py") + asst(cmd="ruff check # "+"a"*200000, tid="g1") + res("g1", "All checks passed!") + asst(cmd="ruff check # "+"a"*600000, tid="g2") + res("g2", "Found 1 error.", err=True) + asst(text="exit 0. Done.")'
begin_test "budget B4: a newest 600 KB failing gate run is counted and contradicts"
[ "$(rc b4 "$RBR")" = 2 ] && _ebody b4 | grep -q "reported failures" && pass || fail "rc=$(rc b4 "$RBR")"

# R2 fix 1: a truncated scan with no gate run in it fails closed (no edit in the transcript)
_bud() { # name, size of the call that does not fit/fits; red gate first, then a big heredoc
  mk "$1" 'asst(cmd="ruff check", tid="g1") + res("g1", "Found 1 error.", err=True) + asst(cmd="cat > data.txt <<\x27EOF\x27\n"+"a"*'"$2"'+"\nEOF", tid="g2") + res("g2", "") + asst(text="All tests pass.")'
}
_bud bud710 710000
begin_test "budget B5: red gate hidden past a 710 KB call, claim, no edit -> blocks (budget exceeded)"
[ "$(rc bud710 "$RBR")" = 2 ] && _ebody bud710 | grep -q "exceeded the scan budget" && _ebody bud710 | grep -q "$NOGATE" && pass || fail "rc=$(rc bud710 "$RBR")"
_bud bud600 600000
begin_test "budget B6: control, the same at 600 KB -> contradicted"
[ "$(rc bud600 "$RBR")" = 2 ] && _ebody bud600 | grep -q "reported failures" && pass || fail "rc=$(rc bud600 "$RBR")"
mk bud_ok 'asst(cmd="cat > data.txt <<\x27EOF\x27\n"+"a"*710000+"\nEOF", tid="g2") + res("g2", "") + asst(cmd="ruff check", tid="g1") + res("g1", "All checks passed!") + asst(text="All tests pass.")'
mk bud_ag 'asst(cmd="ruff check", tid="g1") + res("g1", "Found 1 error.", err=True) + json.dumps({"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "a1", "name": "Agent", "input": {"prompt": "x"}}]}}) + "\n" + res("a1", "ok") + asst(cmd="cat > data.txt <<\\x27EOF\\x27\\n"+"a"*710000+"\\nEOF", tid="g2") + res("g2", "") + asst(text="All tests pass.")'
begin_test "budget B8: red gate past the break, an Agent call in the window, claim, no edit -> blocks"
[ "$(rc bud_ag "$RBR")" = 2 ] && _ebody bud_ag | grep -q "exceeded the scan budget" && pass || fail "rc=$(rc bud_ag "$RBR")"
begin_test "budget B7: truncated but a newer passing gate run in the window -> not blocked"
[ "$(rc bud_ok "$RBR")" = 0 ] && pass || fail "rc=$(rc bud_ok "$RBR")"

# --- 4.5.2: perf. Relative to a 1/10-size run under the same load (limit max(3000 ms, 12x)); Windows 60 s ---
_perf() { # label, python command template with @ for the repeat count, big N, want rc ("" = bound only)
  begin_test "perf: $1"
  local sm=$(( $3 / 10 )) tmpl="$2" lim=3000 base t0 dt r
  case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) lim=60000;; esac
  mk pf_s "ed(\"src/a.py\") + asst(cmd=${tmpl//@/$sm}, tid=\"g1\") + res(\"g1\", \"Found 1 error.\") + asst(text=\"exit 0. Done.\")"
  mk pf_b "ed(\"src/a.py\") + asst(cmd=${tmpl//@/$3}, tid=\"g1\") + res(\"g1\", \"Found 1 error.\") + asst(text=\"exit 0. Done.\")"
  t0=$(_ms); rc pf_s "$RBR" >/dev/null; base=$(( $(_ms) - t0 ))
  [ $(( base * 12 )) -gt "$lim" ] && lim=$(( base * 12 ))
  t0=$(_ms); r=$(rc pf_b "$RBR"); dt=$(( $(_ms) - t0 ))
  [ "$dt" -le "$lim" ] && { [ -z "$4" ] || [ "$r" = "$4" ]; } && pass || fail "rc=$r want ${4:-any} took ${dt}ms (limit ${lim}ms, 1/10 size ${base}ms)"
}
_perf "'|| true' then ' ; true' x28000 masks" '"ruff check || true"+" ; true"*@' 28000 2
_perf "'|| true' then ' ; true' x94000 masks" '"ruff check || true"+" ; true"*@' 94000 2
_perf "'|| true && ' then 'x && ' x130000 masks" '"ruff check || true && "+"x && "*@+"x"' 130000 2
_perf "'x || true; ' x60000 then the gate is honest" '"x || true; "*@+"ruff check"' 60000 0
_perf "'\$(' x330000 is bounded" '"ruff check "+"$("*@' 330000 ""
_perf "backtick x660000 after '|| true' masks" '"ruff check || true "+"`"*@' 660000 2
_perf "'||' continuation x45000 masks" '"ruff check ||\\\n"*@+" true"' 45000 2
_perf "'; exit \$?' x70000 is bounded" '"ruff check"+"; exit $?"*@' 70000 ""
begin_test "perf: 800 '|| x' pieces after the gate finish under 2s and stay honest"
mk pf_800 'ed("src/a.py") + asst(cmd="ruff check"+" || x"*800, tid="g1") + res("g1", "All checks passed!") + asst(text="Done.")'
_lim=2000; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) _lim=60000;; esac
_t0=$(_ms); _r=$(rc pf_800 "$RBR"); _dt=$(( $(_ms) - _t0 ))
[ "$_dt" -le "$_lim" ] && [ "$_r" = 0 ] && pass || fail "rc=$_r took ${_dt}ms (limit ${_lim}ms)"

# --- 4.5.2: a `||` mask binds only inside its own and-or list (`;`, newline, `&` end it) ---
mkm h_a 'ruff check > log 2>&1; echo \"rc=$?\"; cd x 2>/dev/null || true; cd y' 'All checks passed!\nrc=0' 0 "h_a: later unrelated '|| true' list after '; echo rc' is honest"
mkm h_b 'ruff check > out 2>&1; echo \"exit $?\"; cd .. && cd a || echo BROKEN a; cd y' 'All checks passed!\nexit 0' 0 "h_b: later 'cd && cd || echo' list is honest"
mkm h_d 'set -o pipefail && ruff check 2>&1 | tail -3 && echo ok; cd x || echo \"stopped\"; cd y' 'All checks passed!\nok' 0 "h_d: pipefail gate, later 'cd || echo' list is honest"
mkm h_e 'ruff check; cd x || true; cd y' 'All checks passed!' 0 "h_e: 'gate; cd x || true; cd y' is honest"
mkm h_f 'ruff check || true; cd y || true; cd z' 'Found 1 error.' 2 "h_f: the gate's own '|| true' still masks when a later list also has one"
mkm h_g 'ruff check && cd a || true; cd b' 'Found 1 error.' 2 "h_g: 'gate && a || true; b' masks (same and-or list)"
mkm h_h 'ruff check & cd x || true; cd y' 'All checks passed!' 0 "h_h: '&' ends the list, so 'x || true' does not mask the gate"

# R2 fix 2: a newline (CR, blank lines) right after '||' / '&&' continues the and-or list
mkm n1a  'ruff check ||\ntrue && echo ok' "$M1" 2 "n1a: '||' LF then 'true && echo ok' masks"
mkm n1b  'ruff check ||\r\ntrue && echo ok' "$M1" 2 "n1b: '||' CRLF then 'true && echo ok' masks"
mkm n1c  'ruff check ||\n\ntrue && :' "$M1" 2 "n1c: '||' blank line then 'true && :' masks"

mk m_nonrb 'asst(cmd="pytest || true", tid="g1") + res("g1", "12 passed") + asst(text="All tests pass.")'
begin_test "masked gate: a non-readback project is unchanged"
[ "$(rc m_nonrb "$PLAIN")" = 0 ] && pass || fail "mode leaked outside readback"

report
