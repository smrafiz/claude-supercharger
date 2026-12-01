#!/usr/bin/env bash
# Statusline: a Fable main-thread model renders the whole line red; the render
# cache key includes the model so a switch is not served stale.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

SL="$REPO_DIR/hooks/statusline.sh"
export SUPERCHARGER_HOME="$REPO_DIR"
echo "=== Statusline Fable Banner Tests ==="

ST=$(mktemp -d); mkdir -p "$ST/scope"
# $1 = model json fragment (or empty for no model field)
_pay() { printf '{"session_id":"slfable","cwd":"%s","workspace":{"current_dir":"%s"}%s}' "$REPO_DIR" "$REPO_DIR" "$1"; }
_render() { printf '%s' "$1" | SUPERCHARGER_STATE="$ST" SUPERCHARGER_SL_NOW="${NOW:-1000}" bash "$SL" 2>/dev/null; }
# a line is red iff it starts with bold+red and holds no other colour code
_all_red() { python3 -c '
import sys,re
ls=[l for l in sys.stdin.read().split("\n") if l]
ok=len(ls)>=1 and all(l.startswith("\x1b[1m\x1b[31m") and re.findall(r"\x1b\[[0-9;]*m",l)==["\x1b[1m","\x1b[31m","\x1b[0m"] for l in ls)
sys.exit(0 if ok else 1)'; }

begin_test "fable model id renders every line red"
OUT=$(NOW=1 _render "$(_pay ',"model":{"id":"claude-fable-5","display_name":"Fable 5"}')")
printf '%s' "$OUT" | _all_red && pass || fail "not all red: $OUT"

begin_test "fable matched case-insensitively on display_name alone"
OUT=$(NOW=2 _render "$(_pay ',"model":{"id":"x","display_name":"FaBLe"}')")
printf '%s' "$OUT" | _all_red && pass || fail "not all red"

begin_test "opus and sonnet are not made red"
BAD=""
for M in 'claude-opus-5|Opus 5' 'claude-sonnet-5-5|Sonnet 5.5'; do
  OUT=$(NOW=3 _render "$(_pay ",\"model\":{\"id\":\"${M%|*}\",\"display_name\":\"${M#*|}\"}")")
  printf '%s' "$OUT" | _all_red && BAD="$BAD red:$M"
  case "$OUT" in *$'\033[36m['*) : ;; *) BAD="$BAD nocyan:$M" ;; esac
done
[ -z "$BAD" ] && pass || fail "$BAD"

begin_test "missing model field renders without crashing and is not red"
OUT=$(NOW=4 _render "$(_pay '')"); RC=$?
{ [ -n "$OUT" ] && ! printf '%s' "$OUT" | _all_red && [ "$RC" = 0 ]; } && pass || fail "rc=$RC out=$OUT"

begin_test "cache key includes the model: a switch within the same second is not stale"
A=$(NOW=5 _render "$(_pay ',"model":{"id":"claude-opus-5","display_name":"Opus 5"}')")
B=$(NOW=5 _render "$(_pay ',"model":{"id":"claude-fable-5","display_name":"Fable 5"}')")
{ [ "$A" != "$B" ] && printf '%s' "$B" | _all_red; } && pass || fail "model switch served stale line"

begin_test "cache stamp holds the model"
K=$(head -1 "$ST/scope/.statusline-cache-slfable")
case "$K" in 5\|*fable*) pass ;; *) fail "stamp lacks model: $K" ;; esac

begin_test "a 300000-char display_name payload finishes under 10s with rc 0, and a fable payload is still red"
BIG=$(python3 -c 'import sys;print("x"*300000)')
BIGPAY=$(_pay ",\"model\":{\"id\":\"o\",\"display_name\":\"$BIG\"}")
_T0=$SECONDS
# Strict 10 s bound everywhere except Windows Git Bash, where spawning is slow for a
# 300 KB payload for reasons unrelated to the bash 3.2 expansion this row guards:
# there it only has to terminate with rc 0 within 60 s.
_LIM=10
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _LIM=60; echo "  NOTE: Windows: big-payload bound relaxed to ${_LIM}s" ;; esac
# bounded with python (stock macOS runners have no `timeout`); prints the rc or TIMEOUT
# the payload goes through a file, never an env var (Linux caps one env string at 128 KB)
printf '%s' "$BIGPAY" > "$ST/big.json"
RC=$(SUPERCHARGER_STATE="$ST" SUPERCHARGER_SL_NOW=9 python3 -c '
import subprocess, sys
try:
    r = subprocess.run([sys.argv[1], sys.argv[2]], input=open(sys.argv[3]).read(), capture_output=True, text=True, timeout=float(sys.argv[4]))
    print(r.returncode)
except subprocess.TimeoutExpired:
    print("TIMEOUT")' "${BASH:-bash}" "${SL_UNDER_TEST:-$SL}" "$ST/big.json" "$_LIM")
_DT=$((SECONDS - _T0))
OUT=$(NOW=10 _render "$(_pay ',"model":{"id":"claude-fable-5","display_name":"Fable 5"}')")
{ [ "$RC" = 0 ] && [ "$_DT" -lt "$_LIM" ] && printf '%s' "$OUT" | _all_red; } && pass || fail "rc=$RC secs=$_DT"

rm -rf "$ST"
report
