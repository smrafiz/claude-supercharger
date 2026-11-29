#!/usr/bin/env bash
# stop-verify must honour SUPERCHARGER_VERIFY=0 (advertised in its own message, was never read)
# and the .disabled-hooks scope file. HOOK_UNDER_TEST overrides the hook path (red proof on old code).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== stop-verify kill switch ==="

HOOK="${HOOK_UNDER_TEST:-$REPO_DIR/hooks/stop-verify.sh}"
PROJ=$(mktemp -d)
git -C "$PROJ" init -q 2>/dev/null
git -C "$PROJ" config user.email t@t.t 2>/dev/null
git -C "$PROJ" config user.name t 2>/dev/null
echo "seed" > "$PROJ/seed.txt"
git -C "$PROJ" add -A 2>/dev/null; git -C "$PROJ" commit -qm init 2>/dev/null
echo "work in progress" > "$PROJ/wip.txt"
mkdir -p "$PROJ/.claude"
CANARY="$PROJ/canary"
printf '#!/usr/bin/env bash\ntouch "%s"\necho "verify is broken here"\nexit 1\n' "$CANARY" > "$PROJ/.claude/verify.sh"
chmod +x "$PROJ/.claude/verify.sh"

fresh_state() { ST=$(mktemp -d); mkdir -p "$ST/scope"; rm -f "$CANARY"; }
# run_stop [VAR=val ...]: runs the hook with a fresh-or-current $ST
run_stop() {
  ( cd "$PROJ" && printf '{"session_id":"s1","stop_hook_active":false}' \
      | env SUPERCHARGER_STATE="$ST" "$@" bash "$HOOK" 2>/dev/null )
}
blocked() { printf '%s' "$1" | grep -q '"decision":"block"'; }

begin_test "R1 control: env unset -> verify runs and blocks"
fresh_state; OUT=$(run_stop)
{ [ -f "$CANARY" ] && blocked "$OUT"; } && pass || fail "control broken (canary/block missing); later rows vacuous"

begin_test "R2 SUPERCHARGER_VERIFY=0 -> no run, no block"
fresh_state; OUT=$(run_stop SUPERCHARGER_VERIFY=0)
{ [ ! -f "$CANARY" ] && ! blocked "$OUT"; } && pass || fail "kill switch ignored"

begin_test "R3 cached FAIL then SUPERCHARGER_VERIFY=0 -> no block"
fresh_state; run_stop >/dev/null; OUT=$(run_stop SUPERCHARGER_VERIFY=0)
blocked "$OUT" && fail "cached FAIL re-emitted despite =0" || pass

begin_test "R4 .disabled-hooks has stop-verify -> no run"
fresh_state; echo "stop-verify" > "$ST/scope/.disabled-hooks"; OUT=$(run_stop)
{ [ ! -f "$CANARY" ] && ! blocked "$OUT"; } && pass || fail ".disabled-hooks ignored"

for V in 1 yes; do
  begin_test "R5 SUPERCHARGER_VERIFY=$V behaves like unset"
  fresh_state; OUT=$(run_stop SUPERCHARGER_VERIFY=$V)
  { [ -f "$CANARY" ] && blocked "$OUT"; } && pass || fail "=$V disabled the hook"
done

rm -rf "$PROJ" "$ST"
report
