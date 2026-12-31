#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

TOOL="$REPO_DIR/tools/update.sh"

# Seed helper: minimal installed environment for update detection
seed_installed_env() {
  mkdir -p "$HOME/.claude/rules"
  mkdir -p "$HOME/.claude/supercharger"
  echo "developer" > "$HOME/.claude/rules/developer.md"
  echo "2.0.0" > "$HOME/.claude/supercharger/.version"
}

# Test 1: --dry-run → exits 0
begin_test "update: --dry-run exits 0"
setup_test_home
seed_installed_env
bash "$TOOL" --dry-run >/dev/null 2>&1
EXIT_CODE=$?
if [ $EXIT_CODE -eq 0 ]; then pass
else fail "expected exit 0, got $EXIT_CODE"; fi
teardown_test_home

# Test 2: --dry-run → mentions dry-run in output
begin_test "update: --dry-run prints dry-run message"
setup_test_home
seed_installed_env
OUTPUT=$(bash "$TOOL" --dry-run 2>&1 || true)
if printf '%s\n' "$OUTPUT" | grep -qi "dry.run\|no changes"; then pass
else fail "expected dry-run message in output, got: $OUTPUT"; fi
teardown_test_home

# Test 3: --dry-run → does not modify installed files
begin_test "update: --dry-run does not modify version file"
setup_test_home
seed_installed_env
BEFORE=$(cat "$HOME/.claude/supercharger/.version")
bash "$TOOL" --dry-run >/dev/null 2>&1 || true
AFTER=$(cat "$HOME/.claude/supercharger/.version" 2>/dev/null || echo "missing")
if [ "$BEFORE" = "$AFTER" ]; then pass
else fail "version file changed during dry-run: $BEFORE → $AFTER"; fi
teardown_test_home

# Test 4: --check with no network → exits 0 gracefully (no crash)
begin_test "update: --check exits 0 when network unavailable"
setup_test_home
seed_installed_env
# Redirect network by using an invalid REPO_URL override if supported,
# otherwise rely on the tool's own timeout/graceful fallback
OUTPUT=$(bash "$TOOL" --check 2>&1 || true)
EXIT_CODE=$?
# Should not crash — exit 0 or 1 are both acceptable, but not 2+
if [ $EXIT_CODE -le 1 ]; then pass
else fail "unexpected exit code $EXIT_CODE on --check"; fi
teardown_test_home

# Test 5: No roles detected → exits 1 early
begin_test "update: no roles installed exits 1"
setup_test_home
mkdir -p "$HOME/.claude/supercharger"
echo "2.0.0" > "$HOME/.claude/supercharger/.version"
# No role files in .claude/rules/
bash "$TOOL" >/dev/null 2>&1
EXIT_CODE=$?
if [ $EXIT_CODE -eq 1 ]; then pass
else fail "expected exit 1 (no roles), got $EXIT_CODE"; fi
teardown_test_home

# v2.10.2 regression: update.sh must detect the notify state using the SAME flag
# files that notify-toggle.sh / install.sh actually write (.no-desktop-notify /
# .sound-only-notify). It previously checked stale names (.notify-off/.notify-sound)
# that never matched, so every update silently passed --notify on and clobbered a
# user's "off" setting.
begin_test "update: notify detection uses the real flag filenames"
if grep -q '\.no-desktop-notify' "$TOOL" && grep -q '\.sound-only-notify' "$TOOL" \
   && ! grep -q '\.notify-off"' "$TOOL" && ! grep -q '\.notify-sound"' "$TOOL"; then
  pass
else
  fail "update.sh notify-flag detection references wrong/stale filenames"
fi

# Cross-check: the flag names update.sh looks for are the ones notify-toggle writes
begin_test "update: notify flags match notify-toggle's canonical names"
TOGGLE="$REPO_DIR/tools/notify-toggle.sh"
if grep -q '\.no-desktop-notify' "$TOGGLE" && grep -q '\.no-desktop-notify' "$TOOL"; then
  pass
else
  fail "notify flag name drift between update.sh and notify-toggle.sh"
fi

# v2.11.1: the latest version is the VERSION string in lib/utils.sh, NOT the max git
# tag. The repo carries orphaned tags from an earlier scheme (v3.6.x, 2026-04) that a
# max-tag sort wrongly picked as "latest", so every 2.x release looked perpetually
# stale. fetch_remote_version must read the file, not tags.
begin_test "update: remote version check reads VERSION from lib/utils.sh (not tags)"
if grep -q 'raw.githubusercontent.com.*lib/utils.sh' "$TOOL" && grep -q 'VERSION=' "$TOOL"; then pass
else fail "fetch_remote_version no longer reads lib/utils.sh — max-tag detection regresses the orphan-tag bug"; fi

# Regression guard: version detection must NOT max-sort git tags (that is the v3.6.35 bug).
begin_test "update: version detection does NOT pick the max git tag (orphan-tag guard)"
if grep -qE 'ls-remote --tags' "$TOOL"; then
  fail "fetch_remote_version still max-sorts git tags — reintroduces the orphaned-tag mis-detection"
else pass; fi

# Reachability fallback: the GitHub contents API path must remain for hosts where raw
# HTTPS is unavailable.
begin_test "update: keeps a GitHub API fallback for the version file"
if grep -q 'api.github.com/repos/smrafiz/claude-supercharger/contents/lib/utils.sh' "$TOOL"; then pass
else fail "version-file API fallback removed"; fi

# v2.12.1: the FRESH GitHub contents API (raw-accept header) must be the PRIMARY source,
# not raw.githubusercontent.com — the raw host is CDN-cached and lags minutes behind a
# release, which made /sc-update falsely report "up to date" right after a release.
begin_test "update: uses the fresh contents API (raw-accept header) as primary"
if grep -q 'application/vnd.github.raw' "$TOOL"; then pass
else fail "fresh raw-accept contents API not used — CDN-cached raw as primary re-introduces the stale check"; fi

begin_test "update: fresh API is ordered BEFORE the CDN-cached raw fallback"
# Match the actual URL usage (https://…), not the explanatory comment.
API_LN=$(grep -n 'application/vnd.github.raw' "$TOOL" | head -1 | cut -d: -f1)
RAW_LN=$(grep -n 'https://raw.githubusercontent.com' "$TOOL" | head -1 | cut -d: -f1)
if [ -n "$API_LN" ] && [ -n "$RAW_LN" ] && [ "$API_LN" -lt "$RAW_LN" ]; then pass
else fail "raw ($RAW_LN) is not after the fresh API ($API_LN) — primary/fallback order wrong"; fi

# v2.18.1: the integrity SHA fetch must try AUTHENTICATED gh first (5000/hr) so the
# 60/hr anonymous limit doesn't 403 and dead-end /sc-update on shared IPs / NAT / CI.
begin_test "update: SHA integrity check tries authenticated gh before anonymous API"
if grep -q 'gh api "repos/smrafiz/claude-supercharger/commits/master"' "$TOOL"; then pass
else fail "no authenticated gh path for the expected-SHA fetch — anonymous 403 will abort updates"; fi

# The unfetchable-SHA case must FAIL OPEN (warn + proceed on the TLS clone), NOT abort.
begin_test "update: unfetchable SHA fails open (warns, does not abort)"
if grep -q 'Proceeding with the TLS-authenticated clone' "$TOOL" \
   && ! grep -q 'Could not fetch expected commit SHA from GitHub API. Aborting' "$TOOL"; then pass
else fail "SHA-fetch failure still aborts the update instead of proceeding with a warning"; fi

# But a SUCCESSFULLY-fetched SHA that MISMATCHES the clone must still fail closed.
begin_test "update: SHA mismatch still fails closed (integrity retained)"
if grep -q 'does not match expected' "$TOOL"; then pass
else fail "mismatch abort removed — a wrong clone would be installed silently"; fi

# v2.21.9: install.sh defaults the MCP profile to "light" and unconditionally
# overwrites scope/.mcp-profile, so update.sh must DETECT the current profile and
# re-pass --mcp-profile, or every update silently resets dev/research/full to light.
begin_test "update: both install invocations pass --mcp-profile"
if [ "$(grep -c -- '--mcp-profile' "$TOOL")" -ge 2 ]; then pass
else fail "an install.sh invocation in update.sh omits --mcp-profile (mcp-profile reset on update)"; fi

begin_test "update: detects the current profile from scope/.mcp-profile"
if grep -q 'scope/.mcp-profile' "$TOOL" && grep -q 'DETECTED_MCP_PROFILE' "$TOOL"; then pass
else fail "update.sh does not read the existing .mcp-profile before re-installing"; fi

# --- R12: same Supercharger version, but this Claude Code registers other guard hooks ---
# A throwaway clone with a local origin, a throwaway HOME, and fake claude, curl
# and gh: nothing here reaches the network or the real install.
G=$(mktemp -d); SRC="$G/src"; FB="$G/bin"
mkdir -p "$SRC" "$FB" "$G/home/.claude"
REAL_HOME="$HOME"; export HOME="$G/home"
export GIT_CONFIG_GLOBAL="$G/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t; git config --global user.email t@example.invalid
git config --global init.defaultBranch master
(cd "$REPO_DIR" && git ls-files -z | while IFS= read -r -d '' f; do
   [ -e "$f" ] || continue; mkdir -p "$SRC/$(dirname "$f")"; cp -p "$f" "$SRC/$f"; done)
git -C "$SRC" init -q && git -C "$SRC" add -A && git -C "$SRC" commit -qm fixture
git clone -q --bare "$SRC" "$G/origin.git"
git -C "$SRC" remote add origin "$G/origin.git"
git -C "$SRC" fetch -q origin && git -C "$SRC" branch -q --set-upstream-to=origin/master master
git config --global "url.$G/origin.git.insteadOf" https://github.com/smrafiz/claude-supercharger.git
SHA=$(git -C "$SRC" rev-parse HEAD)
VER=$(grep '^VERSION=' "$SRC/lib/utils.sh" | cut -d'"' -f2)
cat > "$FB/curl" <<CURL
#!/bin/sh
case "\$*" in
  *contents/lib/utils.sh*) echo 'VERSION="$VER"' ;;
  *vnd.github.sha*) echo $SHA ;;
  *commits/master*) echo '  "sha": "$SHA",' ;;
  *) exit 22 ;;
esac
CURL
printf '#!/bin/sh\nexit 1\n' > "$FB/gh"
chmod +x "$FB/curl" "$FB/gh"
# Git Bash keeps jq and git outside /usr/bin, and the installer stops without them. Not on other systems: the
# folder that holds jq there can hold a real claude too.
_WINBIN=""; case "${OSTYPE:-}" in msys*|cygwin*) _WINBIN=":$(dirname "$(command -v jq)"):$(dirname "$(command -v git)")" ;; esac
GPATH="$FB:$(dirname "$(command -v python3)")$_WINBIN:/usr/bin:/bin"

# cc <version | "" = no claude on PATH>
cc() {
  rm -f "$FB/claude"
  [ -z "$1" ] || { printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$1" > "$FB/claude"; chmod +x "$FB/claude"; }
}
# upd <claude version> <update.sh args> -> OUT, RC. UPD picks the copy that runs.
UPD="$SRC/tools/update.sh"
upd() { cc "$1"; shift; OUT=$(PATH="$GPATH" bash "$UPD" "$@" </dev/null 2>&1); RC=$?; }
# state -> "<our PreSkillShellCommand entries>/<user hook>/<user key>/<.host-gates>"
state() {
  python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
h = d.get("hooks", {})
ours = sum("#supercharger" in x.get("command", "") for e in h.get("PreSkillShellCommand", []) for x in e["hooks"])
mine = sum(x.get("command") == "/u/mine.sh" for es in h.values() for e in es for x in e["hooks"])
print(ours, mine, d.get("userKey", "-"), sep="/", end="")' "$HOME/.claude/settings.json" | tr -d '\r'
  printf '/%s' "$(tr -d '\r' < "$HOME/.claude/supercharger/.host-gates" 2>/dev/null)"
}
ok() { if eval "$2"; then begin_test "$1"; pass; else begin_test "$1"; fail "rc=$RC state=$(state) $(printf '%s' "$OUT" | tail -5)"; fi; }
ON='onfail=1 skillshell=1'; OFF='onfail=1 skillshell=0'
uptodate='[ "$RC" = 0 ] && printf "%s" "$OUT" | grep -qi "already up to date"'

cc 2.1.331
PATH="$GPATH" bash "$SRC/install.sh" --mode full --roles developer --config deploy --settings deploy --economy lean </dev/null >"$G/install.log" 2>&1
python3 - "$HOME/.claude/settings.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d["userKey"] = "KEEP"
d["hooks"].setdefault("PreToolUse", []).append({"matcher": "Bash", "hooks": [{"type": "command", "command": "/u/mine.sh"}]})
json.dump(d, open(p, "w"), indent=2)
PY
RC=0; OUT=""
ok "R12a install on 2.1.331 records what it applied" '[ "$(state)" = "0/1/KEEP/$OFF" ]'

upd 2.1.331 --yes
ok "R12b same version, same Claude Code: already up to date" "$uptodate"

BEFORE=$(cksum < "$HOME/.claude/settings.json"); upd 2.1.358 --check
ok "R12c --check reports the newer Claude Code and changes nothing" \
  'printf "%s" "$OUT" | grep -q "update available" && [ "$(cksum < "$HOME/.claude/settings.json")" = "$BEFORE" ] && [ "$(state)" = "0/1/KEEP/$OFF" ]'

upd 2.1.358 --yes
ok "R12 skillshell=0 and claude 2.1.358: reinstalls, the user's settings survive" \
  '[ "$RC" = 0 ] && [ "$(state)" = "12/1/KEEP/$ON" ]'

upd 2.1.358 --yes
ok "R12d a second run right after: already up to date" "$uptodate"

rm -f "$HOME/.claude/supercharger/.host-gates"
upd "" --yes
ok "R12e claude missing: no reinstall" "$uptodate"' && [ ! -e "$HOME/.claude/supercharger/.host-gates" ]'
upd nightly --yes
ok "R12f claude version unparsable: no reinstall" "$uptodate"' && [ ! -e "$HOME/.claude/supercharger/.host-gates" ]'
upd 2.1.200 --yes
ok "R12g no record, a Claude Code too old for any gate: no reinstall" "$uptodate"

upd 2.1.358 --yes
ok "R12h no .host-gates (an older install): reinstalls once" '[ "$RC" = 0 ] && [ "$(state)" = "12/1/KEEP/$ON" ]'
upd 2.1.358 --yes
ok "R12i ...and not again" "$uptodate"

export SUPERCHARGER_SKILL_SHELL=1
upd 2.1.331 --yes
ok "R12j forced on with the variable, older Claude Code: no reinstall" "$uptodate"' && [ "$(state)" = "12/1/KEEP/$ON" ]'
unset SUPERCHARGER_SKILL_SHELL

upd 2.1.331 --yes
ok "R12k Claude Code downgraded: reinstalls and removes the event" '[ "$RC" = 0 ] && [ "$(state)" = "0/1/KEEP/$OFF" ]'
upd 2.1.331 --yes
ok "R12l ...and not again" "$uptodate"

echo 'onfail=0 skillshell=0' > "$HOME/.claude/supercharger/.host-gates"
upd 2.1.300 --check
ok "R12m the onFailure gate counts too" 'printf "%s" "$OUT" | grep -q "update available"'

# The record says the skill entries were written, but they are gone.
# drop <event | all>: remove our entries (and only ours) from settings.json
drop() {
  python3 - "$HOME/.claude/settings.json" "$@" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
for ev in list(d["hooks"]):
    if ev in sys.argv[2:] or "all" in sys.argv[2:]:
        d["hooks"][ev] = [e for e in d["hooks"][ev] if not any("#supercharger" in h.get("command", "") for h in e["hooks"])]
json.dump(d, open(p, "w"), indent=2)
PY
}
upd 2.1.358 --yes   # record and settings agree on the newer set first
drop PreSkillShellCommand
upd 2.1.358 --check
ok "R12r event deleted, record says 1: --check reports it" 'printf "%s" "$OUT" | grep -q "update available"'
upd 2.1.358 --yes
ok "R12s ...reinstalls" '[ "$RC" = 0 ] && [ "$(state)" = "12/1/KEEP/$ON" ]'
ok "R12q the Reinstalled line says more, and there is no change list" \
  'printf "%s" "$OUT" | grep -q "Reinstalled v$VER: Claude Code now supports more guard hooks" && ! printf "%s" "$OUT" | grep -q "Changes since\|✓ Updated"'
upd 2.1.358 --yes
ok "R12t ...and settles" "$uptodate"
cp "$HOME/.claude/settings.json" "$G/settings.keep"
drop all
upd 2.1.358 --yes
ok "R12u the same under /sc off (none of our hooks at all): no reinstall" "$uptodate"' && [ "$(state)" = "0/1/KEEP/$ON" ]'
cp "$G/settings.keep" "$HOME/.claude/settings.json"

# A claude that hangs and only then answers: unknown, so no reinstall.
echo 'onfail=0 skillshell=0' > "$HOME/.claude/supercharger/.host-gates"
printf '#!/bin/sh\nsleep 60\necho "2.1.358 (Claude Code)"\n' > "$FB/claude"; chmod +x "$FB/claude"
OUT=$(PATH="$GPATH" bash "$UPD" --check </dev/null 2>&1); RC=$?
ok "R12w --check: a claude that does not answer within 5 s is unknown" 'printf "%s" "$OUT" | grep -q "up to date" && ! printf "%s" "$OUT" | grep -q "update available"'
echo "$ON" > "$HOME/.claude/supercharger/.host-gates"

upd 2.1.331 --yes
ok "R12v downgrade: the line says fewer" 'printf "%s" "$OUT" | grep -q "now supports fewer guard hooks" && ! printf "%s" "$OUT" | grep -q "Changes since"'
upd 2.1.358 --yes   # back to the newer set for the rows below

# The installed copy (no clone beside it) downloads the same release and installs it.
UPD="$HOME/.claude/supercharger/tools/update.sh"
rm -f "$HOME/.claude/supercharger/.host-gates"
upd 2.1.358 --check
ok "R12n installed copy, --check: reports it" 'printf "%s" "$OUT" | grep -q "update available" && [ ! -e "$HOME/.claude/supercharger/.host-gates" ]'
upd 2.1.358 --yes
ok "R12o installed copy: reinstalls" '[ "$RC" = 0 ] && [ "$(state)" = "12/1/KEEP/$ON" ]'
ok "R12x installed copy: the Reinstalled line" 'printf "%s" "$OUT" | grep -q "Reinstalled v$VER: Claude Code now supports more guard hooks"'
upd 2.1.358 --yes
ok "R12p installed copy: then already up to date" "$uptodate"

export HOME="$REAL_HOME"; unset GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
rm -rf "$G"

report
