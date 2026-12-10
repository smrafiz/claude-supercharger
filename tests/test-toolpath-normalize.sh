#!/usr/bin/env bash
# The harness and `[ -f ]` must agree on what a path means (v4.0.29)
#
# Where they disagree, the TOOL acts on the real file and the GUARD stats
# something that cannot exist, takes its "nothing there, nothing to do" exit,
# and says nothing. Asked of the harness directly rather than reasoned about:
#
#   ~/path          EXPANDED by the harness, not by [ -f ]   -> bypass
#   "  /abs/path"   leading whitespace tolerated              -> bypass
#   $HOME/path      NOT expanded, the tool fails too          -> no bypass
#   ["/abs/path"]   coerced, the tool fails too               -> no bypass
#
# Only the first two are fixed. A fix for the other two would ask on calls that
# can never succeed, which is how a guard earns being switched off.
#
# The content scanners are not the worst case. path-guard resolves a
# non-absolute path against cwd, so `~/elsewhere/x` became
# `<project>/~/elsewhere/x` — INSIDE the boundary — and a write outside the
# project read as one within it. [[one-path-many-spellings]]
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

# SC_LIB_TOOLPATH overrides the file under test (mutation proofs point it at a copy).
LIB="${SC_LIB_TOOLPATH:-$REPO_DIR/hooks/lib-toolpath.sh}"

echo "=== Tool-Path Normalisation Tests ==="

begin_test "the shared normaliser exists"
[ -f "$LIB" ] && pass || fail "hooks/lib-toolpath.sh missing"

begin_test "it expands ~ and trims, and leaves ~user alone"
# Behavioural, not a grep over the source: the first version of this assertion
# matched the word "~user" in the lib's own comment EXPLAINING that it is not
# expanded, so it failed on correct code. A guard's documentation is not its
# behaviour. Guessing another user's home would silently retarget a security
# check at their file, so ~user must pass through untouched.
_TP_BAD=""
_tp_case() {  # input, expected, label — one pass/fail for the whole set
  local got
  got=$( . "$LIB"; _v="$1"; sc_norm_path _v; printf '%s' "$_v" )
  [ "$got" = "$2" ] || _TP_BAD="$_TP_BAD $3(got '$got')"
}
_tp_case "~/x"        "$HOME/x"     "tilde-slash"
_tp_case "  /a/b  "   "/a/b"        "trim"
_tp_case "~someone/x" "~someone/x"  "tilde-user-must-not-change"
_tp_case '$HOME/x'    '$HOME/x'     "dollar-HOME-must-not-change"
_tp_case "/plain/x"   "/plain/x"    "plain-absolute-unchanged"
[ -z "$_TP_BAD" ] && pass || fail "wrong normalisation:$_TP_BAD"

begin_test "every hook that stats a tool-supplied path normalises it first"
# Registration check: a new guard copying the old extraction would be bypassable
# again, and nothing else would say so.
_TP_MISSING=""
for _h in "$REPO_DIR"/hooks/*.sh; do
  grep -qE 'tool_input\.(file_path|notebook_path|path)' "$_h" || continue
  grep -qE '\[ -[fesr] "\$' "$_h" || continue          # only the ones that stat
  grep -q 'sc_norm_path' "$_h" || _TP_MISSING="$_TP_MISSING $(basename "$_h")"
done
# repetition-detector uses the path as a dedupe KEY and never stats it, so a
# spelling difference costs at most a missed dedupe.
_TP_MISSING="${_TP_MISSING// repetition-detector.sh/}"
[ -z "$_TP_MISSING" ] && pass || fail "stats a raw tool path:$_TP_MISSING"

# --- behavioural: a content scanner ------------------------------------------
# The fixture must live under $HOME — the whole point is tilde expansion.
_TP_D="$HOME/.sc-test-toolpath-$$"
mkdir -p "$_TP_D"
_TP_KEY="sk-ant-api03-$(printf 'D%.0s' $(seq 95))"
printf '<html>%s</html>' "$_TP_KEY" > "$_TP_D/secret.html"
printf '<p>ordinary</p>' > "$_TP_D/clean.html"
_TP_REL="~/.sc-test-toolpath-$$"
_tp_rc() {
  printf '{"tool_name":"Artifact","cwd":"/tmp","tool_input":{"file_path":"%s"}}' "$1" \
    | bash "$REPO_DIR/hooks/artifact-publish-guard.sh" >/dev/null 2>&1; echo $?
}

begin_test "A: an absolute path to a credential is denied (baseline)"
# Without this the rest prove nothing — silence could be no bug or no fixture.
[ "$(_tp_rc "$_TP_D/secret.html")" = "2" ] && pass \
  || fail "baseline is not a deny; the assertions below are meaningless"

begin_test "B: the same file spelled with ~ is denied too"
[ "$(_tp_rc "$_TP_REL/secret.html")" = "2" ] && pass \
  || fail "tilde path published unscanned — the harness would have read it"

begin_test "C: leading whitespace does not hide the file either"
[ "$(_tp_rc "   $_TP_D/secret.html")" = "2" ] && pass \
  || fail "whitespace-padded path published unscanned"

begin_test "D: a genuinely missing file is still a silent no-op"
[ "$(_tp_rc "$_TP_REL/nope.html")" = "0" ] && pass || fail "fired on a missing file"

begin_test "E: a clean page under ~ is still silent"
[ "$(_tp_rc "$_TP_REL/clean.html")" = "0" ] && pass || fail "false positive on clean content"

# --- behavioural: the project boundary ---------------------------------------
_tp_pg() {
  printf '{"tool_name":"Write","cwd":"%s","workspace":{"current_dir":"%s"},"session_id":"tp","tool_input":{"file_path":"%s","content":"x"}}' \
    "$REPO_DIR" "$REPO_DIR" "$1" | bash "$REPO_DIR/hooks/path-guard.sh" 2>/dev/null
}

begin_test "F: a write inside the project stays silent"
[ -z "$(_tp_pg "$REPO_DIR/README.md")" ] && pass || fail "path-guard fired inside the project"

begin_test "G: an absolute write outside the project fires (baseline)"
case "$(_tp_pg "$HOME/.sc-test-toolpath-$$/x.txt")" in
  *permissionDecision*) pass ;;
  *) fail "baseline does not fire; H below would prove nothing" ;;
esac

begin_test "H: a ~ write outside the project fires the same way"
case "$(_tp_pg "$_TP_REL/x.txt")" in
  *permissionDecision*) pass ;;
  '') fail "tilde escaped the project boundary — read as a write INSIDE it" ;;
  *) fail "unexpected path-guard output" ;;
esac

# --- trailing trim: linear, glob-only (KNOWN-ISSUES #10) ---------------------------------------------
# The old idiom X="${X%"${X##*[![:space:]]}"}" is quadratic on a long trailing run (bash 3.2: ~5 s at 16k).
# A hung path guard fails open. Each row: child bash sources LIB, normalises, prints "[result]".
_TP_CPU=2
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _TP_CPU=4 ;; esac
_tp_timed() { # name, kind (sp|tab|tilde|all)
  begin_test "T $1: 32000-char trailing run is exact and fast"
  local res
  res=$(LIB="$LIB" BASHBIN="$BASH" HOMEV="$HOME" KIND="$2" CPU="$_TP_CPU" LC_ALL=C python3 -I -c '
import os, subprocess, time
N = 32000
S, T = " " * N, "\t" * N
ins = {"sp": "/tmp/x" + S, "tab": "/tmp/x" + T, "tilde": "~/a" + S, "all": S}
# Ask the same bash for HOME: native Windows python sees the C:\ spelling of HOMEV, bash prints /c/...
home = subprocess.run([os.environ["BASHBIN"], "-c", "printf %s \"$HOME\""], capture_output=True).stdout.decode("utf-8", "replace")
wants = {"sp": "/tmp/x", "tab": "/tmp/x", "tilde": home + "/a", "all": ""}
k = os.environ["KIND"]
t0 = time.perf_counter()
try:
    r = subprocess.run([os.environ["BASHBIN"], "-c", "source \"$LIB\"; IFS= read -r v; sc_norm_path v; printf \"[%s]\" \"$v\""],
                       input=(ins[k] + "\n").encode(), capture_output=True, timeout=120)
except subprocess.TimeoutExpired:
    print("SLOW timeout"); raise SystemExit
dt = time.perf_counter() - t0
got = r.stdout.decode("utf-8", "replace")
if got != "[" + wants[k] + "]": print("WRONG", got[:60])
elif dt > float(os.environ["CPU"]): print("SLOW %.2fs" % dt)
else: print("OK")
' 2>&1)
  if [ "$res" = OK ]; then pass; else fail "$res"; fi
}
_tp_timed spaces sp
_tp_timed tabs tab
_tp_timed tilde-spaces tilde
_tp_timed all-whitespace all

# --- leading trim: linear, glob-only (KNOWN-ISSUES #10, T-L1..5); each row in C and a UTF-8 locale ---------------
_tp_lead() { # name, kind (sp|tab|both|all|tilde), locale
  begin_test "T-L $1 ($3): 131072-char leading run is exact and fast"
  local res
  res=$(LIB="$LIB" BASHBIN="$BASH" KIND="$2" CPU="$_TP_CPU" LCV="$3" python3 -I -c '
import os, subprocess, time
N = 131072
S, T = " " * N, "\t" * N
H = 65536 * " "
ins = {"sp": S + "/tmp/x", "tab": T + "/tmp/x", "both": H + "/tmp/x" + H, "all": S, "tilde": S + "~/a"}
home = subprocess.run([os.environ["BASHBIN"], "-c", "printf %s \"$HOME\""], capture_output=True).stdout.decode("utf-8", "replace")
wants = {"sp": "/tmp/x", "tab": "/tmp/x", "both": "/tmp/x", "all": "", "tilde": home + "/a"}
k = os.environ["KIND"]
env = dict(os.environ, LC_ALL=os.environ["LCV"])
t0 = time.perf_counter()
try:
    r = subprocess.run([os.environ["BASHBIN"], "-c", "source \"$LIB\"; IFS= read -r v; sc_norm_path v; printf \"[%s]\" \"$v\""],
                       input=(ins[k] + "\n").encode(), capture_output=True, timeout=120, env=env)
except subprocess.TimeoutExpired:
    print("SLOW timeout"); raise SystemExit
dt = time.perf_counter() - t0
got = r.stdout.decode("utf-8", "replace")
if got != "[" + wants[k] + "]": print("WRONG", got[:60])
elif dt > float(os.environ["CPU"]): print("SLOW %.2fs" % dt)
else: print("OK")
' 2>&1)
  if [ "$res" = OK ]; then pass; else fail "$res"; fi
}
_TP_UTF8=$(locale -a 2>/dev/null | grep -i -m1 'utf-\{0,1\}8')
for _lc in C ${_TP_UTF8:+"$_TP_UTF8"}; do
  _tp_lead lead-spaces sp "$_lc"
  _tp_lead lead-tabs tab "$_lc"
  _tp_lead both-ends both "$_lc"
  _tp_lead all-whitespace all "$_lc"
  _tp_lead lead-tilde tilde "$_lc"
done

begin_test "T-L lint: lib-toolpath.sh has no quadratic leading-trim idiom"
if grep -qE '#"\$\{[A-Za-z_][A-Za-z0-9_]*%%\[!\[:space:\]\]\*\}"' "$LIB"; then
  fail "old leading idiom present"; else pass; fi

_tp_bytes() { # name, input, expected, locale — compares "[result]"
  begin_test "T $1 ($4 locale)"
  local got
  got=$(LC_ALL="$4" LIB="$LIB" "$BASH" -c 'source "$LIB"; v="$1"; sc_norm_path v; printf "[%s]" "$v"' _ "$2" 2>&1)
  if [ "$got" = "[$3]" ]; then pass; else fail "got: $got want: [$3]"; fi
}
_NB=$'\302\240'
_TP_UTF=$(locale -a 2>/dev/null | grep -i -m1 'en_US.utf-\{0,1\}8')
for _lc in C ${_TP_UTF:+"$_TP_UTF"}; do
  # NBSP: only byte-exact in C; a UTF-8 glob may call it a space, as the old idiom does.
  [ "$_lc" = C ] && _tp_bytes nbsp-kept "/tmp/x$_NB" "/tmp/x$_NB" "$_lc"
  [ "$_lc" = C ] && _tp_bytes nbsp-then-space "/tmp/x$_NB " "/tmp/x$_NB" "$_lc"
  _tp_bytes lead-trail-ws "  /a/b  " "/a/b" "$_lc"
done

begin_test "T lint: lib-toolpath.sh has no quadratic trailing-trim idiom"
if grep -qE '%"\$\{[A-Za-z_][A-Za-z0-9_]*##\*\[!\[:space:\]\]\}"' "$LIB"; then
  fail "old idiom present"; else pass; fi

begin_test "T drift: _sc_np_rtrim_into body equals cmd-normalize.sh _sc_rtrim_into"
_fn() { awk -v n="$2" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$1"; }
_a=$(_fn "$LIB" _sc_np_rtrim_into | sed -e 's/_sc_np_rtrim_into/_sc_rtrim_into/g' -e 's/_SC_NP_RT/_SC_RT/g' -e 's/_nr_/_rt_/g')
_b=$(_fn "$REPO_DIR/hooks/cmd-normalize.sh" _sc_rtrim_into)
if [ -n "$_b" ] && [ "$_a" = "$_b" ]; then pass; else fail "helper copies differ or missing"; fi

begin_test "T drift: _sc_np_ltrim_into body equals cmd-normalize.sh _sc_ltrim_into"
_a=$(_fn "$LIB" _sc_np_ltrim_into | sed -e 's/_sc_np_ltrim_into/_sc_ltrim_into/g' -e 's/_SC_NP_LT/_SC_LT/g' -e 's/_nl_/_lt_/g')
_b=$(_fn "$REPO_DIR/hooks/cmd-normalize.sh" _sc_ltrim_into)
if [ -n "$_b" ] && [ "$_a" = "$_b" ]; then pass; else fail "helper copies differ or missing"; fi

rm -rf "$_TP_D"

report
