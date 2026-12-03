#!/usr/bin/env bash
# claim-evidence-gate, readback arm: only when READBACK.md is at the project root, a
# declared gate command counts as a test run, a bare "done" / "is fixed" is a claim, and
# code edited this turn with no test or gate run after it blocks once. A project
# without READBACK.md is unchanged.
# Known mask limits (not detected): newline-separated mask, grouped `{ ...; }` forms, `$((1<<2))`, `$?` tied to the gate, a quoted ;&| after a `;` echo (r2_g), `_ZERO` over-block, a pipeline mask (`| tail`), `exit $?` after a pipe.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

# CG_HOOK lets the regression proof point at a pre-change copy of the hook (beside its libs).
GATE="${CG_HOOK:-$REPO_DIR/hooks/claim-evidence-gate.sh}"
TD=$(mktemp -d); trap 'rm -rf "$TD"' EXIT
RBP="$TD/rb"; PLAIN="$TD/plain"; mkdir -p "$RBP" "$PLAIN"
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
  if [ "$4" = 2 ] && [ "${6:-False}" = False ]; then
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
_t0=$(date +%s); rc m_ws "$RBR" >/dev/null; [ $(( $(date +%s) - _t0 )) -le 1 ] && pass || fail "slow (ReDoS)"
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
# --- R4 (v4.5.1): trailing operators, `|| true &&`, continuation, substitutions, redirect operators ---
mkm r4_a 'ruff check || echo \"lint failed\";' 'Found 3 errors.' 2 "a trailing ';' does not hide '|| echo'"
mkm r4_b 'ruff check || true;' 'Found 3 errors.' 2 "'|| true;' is a mask"
mkm r4_c 'ruff check || exit 0;' 'Found 3 errors.' 2 "'|| exit 0;' is a mask"
mkm r4_d 'ruff check || echo failed 1>&2;' 'Found 3 errors.' 2 "'|| echo failed 1>&2;' is a mask"
mkm r4_e 'ruff check || true ; ' 'Found 3 errors.' 2 "'|| true ; ' (trailing space) is a mask"
mkm r4_f 'ruff check || true && echo ok' 'Found 3 errors.' 2 "'|| true && echo ok' is a mask"
mkm r4_g 'ruff check || \\\n  echo \"ruff failed\"' 'Found 3 errors.' 2 "backslash-newline after '||' is still a mask"
mkm r4_h 'ruff check || echo failed $(git log -1 | head -1)' 'Found 3 errors.' 2 "a pipe inside \$(...) is not the last operator"
mkm r4_i 'ruff check || echo `date | cut -c1`' 'Found 3 errors.' 2 "a pipe inside backticks is not the last operator"
mkm r4_j 'ruff check || true >|/dev/null' 'Found 3 errors.' 2 "'>|' is a redirect, not an operator"
mkm r4_k 'ruff check; echo done &>/dev/null' 'Found 3 errors.' 2 "'; echo done &>/dev/null' is a mask"
mkm r4_l 'ruff check; echo $(date | cut -c1)' 'Found 3 errors.' 2 "'; echo \$(a | b)' is a mask"
mkm r4_m 'ruff check && wait' 'All checks passed!' 0 "'&& wait' is not '& wait'"
mkm r4_n 'ruff check 2>&1 | tee /dev/null; exit ${PIPESTATUS[0]}' 'All checks passed!' 0 "an honest 'exit \${PIPESTATUS[0]}' tail still counts as the gate"
mkm r4_o 'ruff check && echo \"x || true\"' 'All checks passed!' 0 "'|| true' inside quotes is not a mask"
mkm r4_p 'ruff check || true; ruff check' 'All checks passed!' 0 "a second gate after '|| true;' is the evidence"
begin_test "R2: 660 KB 'ruff check;' x60000 finishes under the hook timeout"
# Relative to a 1/10-size run under the same load: linear measured ~5x (startup-bound), the b4c132ea quadratic slice ~30x.
_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }
mk r2_small 'ed("src/a.py") + asst(cmd="ruff check;"*6000, tid="g1") + res("g1", "All checks passed!") + asst(text="Done.")'
mk r2_big 'ed("src/a.py") + asst(cmd="ruff check;"*60000, tid="g1") + res("g1", "All checks passed!") + asst(text="Done.")'
_lim=0; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) _lim=60000;; esac
_t0=$(_ms); rc r2_small "$RBR" >/dev/null; _base=$(( $(_ms) - _t0 ))
[ $(( _base * 12 )) -gt "$_lim" ] && _lim=$(( _base * 12 ))   # no fixed floor: a fast runner must not let a quadratic through
_t0=$(_ms); _r=$(rc r2_big "$RBR"); _dt=$(( $(_ms) - _t0 ))
[ "$_dt" -le "$_lim" ] && [ "$_r" = 0 ] && pass || fail "rc=$_r took ${_dt}ms (limit ${_lim}ms, 1/10 size ${_base}ms)"

begin_test "R4: 40 Bash calls of 100 KB (4 MB) cost about as much as the 1 MB work budget admits (10 of them)"
mk r4_40x 'ed("src/a.py") + "".join(asst(cmd="ruff check;"*9000, tid="g%d" % i) + res("g%d" % i, "All checks passed!") for i in range(40)) + asst(text="Done.")'
mk r4_10x 'ed("src/a.py") + "".join(asst(cmd="ruff check;"*9000, tid="g%d" % i) + res("g%d" % i, "All checks passed!") for i in range(10)) + asst(text="Done.")'
_lim=0; case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) _lim=60000;; esac
_t0=$(_ms); rc r4_10x "$RBR" >/dev/null; _one=$(( $(_ms) - _t0 ))     # 1 MB, all admitted; 4 MB should cost about the same, unbudgeted ~4x
[ $(( _one * 2 + 300 )) -gt "$_lim" ] && _lim=$(( _one * 2 + 300 ))
_t0=$(_ms); _r=$(rc r4_40x "$RBR"); _dt=$(( $(_ms) - _t0 ))
[ "$_dt" -le "$_lim" ] && [ "$_r" = 0 ] && pass || fail "rc=$_r took ${_dt}ms (limit ${_lim}ms, 1 MB run ${_one}ms)"

mk m_nonrb 'asst(cmd="pytest || true", tid="g1") + res("g1", "12 passed") + asst(text="All tests pass.")'
begin_test "masked gate: a non-readback project is unchanged"
[ "$(rc m_nonrb "$PLAIN")" = 0 ] && pass || fail "mode leaked outside readback"

report
