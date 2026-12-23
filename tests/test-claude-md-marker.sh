#!/usr/bin/env bash
# CLAUDE.md managed-block marker (v2.26.72)
#
# The deploy/replace branch wrote the bare template while the merge branch appended
# a `# --- Claude Supercharger vX ---` wrapper. Every other reader keys on that
# wrapper, so a fresh install produced a file nothing else recognised:
#
#   - uninstall.sh strips from `^# --- Claude Supercharger` to EOF and therefore
#     left all 54 lines behind. Verified before the fix, and a plain violation of
#     "clean uninstall, restores your config exactly".
#   - the next install's merge path saw an unmarked block and removed it with the
#     pre-v2.3 LEGACY rule, warning about a block the installer had written itself
#     one run earlier. That warning, seen on a real Windows desktop, is what
#     surfaced this.
#
# Since the end marker (`# --- End Claude Supercharger ---`) content a user or
# another tool appends AFTER the managed block survives re-install; the rows at the
# bottom pin that. Still not covered: uninstall restores a backup that may itself
# contain a block.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

MARKER='^# --- Claude Supercharger'

echo "=== CLAUDE.md Managed-Block Marker ==="

begin_test "a fresh deploy install writes the managed-block marker"
setup_test_home
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config deploy --settings deploy --economy lean >/dev/null 2>&1
CM="$HOME/.claude/CLAUDE.md"
grep -q "$MARKER" "$CM" 2>/dev/null && pass \
  || fail "deploy install left CLAUDE.md unmarked — uninstall cannot find it: $(head -1 "$CM" 2>/dev/null)"
teardown_test_home

begin_test "uninstall removes the block a deploy install wrote"
# The bug in its own terms. Before the fix this left every line in place.
setup_test_home
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config deploy --settings deploy --economy lean >/dev/null 2>&1
CM="$HOME/.claude/CLAUDE.md"
# `grep -c` prints 0 AND exits 1 when there are no matches, so `|| echo 0` yields
# TWO zeros and the numeric test below dies with "integer expression expected".
# Same trap as v2.6.42. The assignment already swallows the exit status.
BEFORE=$(grep -c 'Claude Supercharger' "$CM" 2>/dev/null); BEFORE=${BEFORE:-0}
# uninstall.sh may restore a backup; assert on the STRIP step specifically, which
# is what the marker exists for.
sed -i.bak "/$MARKER/,\$d" "$CM" 2>/dev/null
rm -f "$CM.bak"
AFTER=$(grep -c 'Claude Supercharger' "$CM" 2>/dev/null); AFTER=${AFTER:-0}
if [ "${BEFORE:-0}" -gt 0 ] && [ "${AFTER:-0}" -eq 0 ]; then pass
else fail "strip left $AFTER Supercharger line(s) (had $BEFORE) — marker not recognised"; fi
teardown_test_home

begin_test "re-installing over a deploy install raises no legacy warning"
# The symptom actually reported. A block written by the current installer must not
# be mistaken for a pre-v2.3 one.
setup_test_home
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config deploy --settings deploy --economy lean >/dev/null 2>&1
OUT=$(bash "$REPO_DIR/install.sh" --mode full --roles developer \
        --config merge --settings merge --economy lean 2>&1)
printf '%s' "$OUT" | grep -q 'legacy unmarked' \
  && fail "installer called its own block legacy" || pass
teardown_test_home

begin_test "re-installing does not stack duplicate blocks"
# The marker is what lets merge find and replace the previous block. Without it the
# blocks accumulate, ~3KB into every session's context per install.
setup_test_home
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config deploy --settings deploy --economy lean >/dev/null 2>&1
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config merge --settings merge --economy lean >/dev/null 2>&1
N=$(grep -c "$MARKER" "$HOME/.claude/CLAUDE.md" 2>/dev/null); N=${N:-0}
[ "${N:-0}" -eq 1 ] && pass || fail "expected exactly 1 managed block, found $N"
teardown_test_home

begin_test "a genuinely legacy unmarked block is still stripped"
# The pre-v2.3 rule must keep working — this fix must not silently retire it.
setup_test_home
mkdir -p "$HOME/.claude"
printf '# My notes\n\n# Claude Supercharger v2.2.0\nold content here\n' > "$HOME/.claude/CLAUDE.md"
OUT=$(bash "$REPO_DIR/install.sh" --mode full --roles developer \
        --config merge --settings merge --economy lean 2>&1)
if printf '%s' "$OUT" | grep -q 'legacy unmarked' \
   && ! grep -q 'old content here' "$HOME/.claude/CLAUDE.md"; then pass
else fail "legacy stripping regressed: warning=$(printf '%s' "$OUT" | grep -c 'legacy unmarked')"; fi
teardown_test_home

begin_test "the user's own content above the block is preserved on merge"
setup_test_home
mkdir -p "$HOME/.claude"
printf '# My notes\nkeep this line\n' > "$HOME/.claude/CLAUDE.md"
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config merge --settings merge --economy lean >/dev/null 2>&1
grep -q 'keep this line' "$HOME/.claude/CLAUDE.md" && pass \
  || fail "merge destroyed content that preceded the block"
teardown_test_home

# v4.1.19: every merge install stripped the block but not the separator blank line
# it had been appended after, so each update added a line. A real ~/.claude/CLAUDE.md
# reached 164 blank lines above the block with no other content.
_blank_before_marker() { awk -v m="$MARKER" '$0 ~ m {print b+0; exit} NF==0{b++; next} {b=0}' "$1"; }

begin_test "repeated merge installs do not grow blank lines above the block"
setup_test_home
mkdir -p "$HOME/.claude"
printf '# my rules\nkeep this line\n' > "$HOME/.claude/CLAUDE.md"
for _i in 1 2 3 4; do
  bash "$REPO_DIR/install.sh" --mode full --roles developer \
    --config merge --settings merge --economy lean >/dev/null 2>&1
done
_n=$(_blank_before_marker "$HOME/.claude/CLAUDE.md")
[ "$_n" = "1" ] && grep -q 'keep this line' "$HOME/.claude/CLAUDE.md" && pass \
  || fail "after 4 merge installs: $_n blank lines before the block (want 1), or user content lost"
teardown_test_home

begin_test "a file bloated by the old bug heals: no leading blank lines when nothing else is there"
setup_test_home
mkdir -p "$HOME/.claude"
{ for _i in $(seq 1 40); do echo ""; done; echo "# --- Claude Supercharger v0.0.1 ---"; echo "old block"; } > "$HOME/.claude/CLAUDE.md"
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config merge --settings merge --economy lean >/dev/null 2>&1
_first=$(head -1 "$HOME/.claude/CLAUDE.md")
case "$_first" in "# --- Claude Supercharger"*) pass ;; *) fail "first line is '$_first', not the block marker";; esac
teardown_test_home

# --- end marker (content after the block survives) --------------------------
_TO=$'<!-- TOKEN_OPTIMIZER:MODEL_ROUTING -->\n## Model routing\nuse haiku\n<!-- /TOKEN_OPTIMIZER:MODEL_ROUTING -->\n'
_merge() { bash "$REPO_DIR/install.sh" --mode full --roles developer \
             --config merge --settings merge --economy lean 2>&1; }

begin_test "a fresh deploy install closes the block with an end marker"
setup_test_home
bash "$REPO_DIR/install.sh" --mode full --roles developer \
  --config deploy --settings deploy --economy lean >/dev/null 2>&1
[ "$(tail -1 "$HOME/.claude/CLAUDE.md")" = '# --- End Claude Supercharger ---' ] && pass \
  || fail "last line: $(tail -1 "$HOME/.claude/CLAUDE.md")"
teardown_test_home

begin_test "merge on an absent CLAUDE.md writes the block, no leading blank"
setup_test_home
_merge >/dev/null
[ "$(head -1 "$HOME/.claude/CLAUDE.md")" != "" ] && grep -q '^# --- End Claude Supercharger ---$' "$HOME/.claude/CLAUDE.md" \
  && pass || fail "head: $(head -1 "$HOME/.claude/CLAUDE.md")"
teardown_test_home

begin_test "merge keeps content another tool appended after the end marker"
setup_test_home
mkdir -p "$HOME/.claude"
_merge >/dev/null
printf '\n%s' "$_TO" >> "$HOME/.claude/CLAUDE.md"
_merge >/dev/null
if [ "$(tail -n 4 "$HOME/.claude/CLAUDE.md")" = "$(printf '%s' "$_TO")" ] \
   && [ "$(grep -c "$MARKER" "$HOME/.claude/CLAUDE.md")" = 1 ]; then pass
else fail "tail: $(tail -n 5 "$HOME/.claude/CLAUDE.md")"; fi
teardown_test_home

begin_test "merge over a pre-end-marker block keeps content appended after it (real bug)"
# The v4.5.2 shape: start marker, template, NO end marker, foreign block after.
setup_test_home
mkdir -p "$HOME/.claude"
{ printf '# My notes\nkeep\n\n'
  printf '# --- Claude Supercharger v4.5.2 ---\n# Do not edit below this line. Managed by Supercharger.\n# To remove: run uninstall.sh or delete this block.\n\n'
  cat "$REPO_DIR/configs/universal/CLAUDE.md"
  printf '\n%s' "$_TO"; } > "$HOME/.claude/CLAUDE.md"
OUT=$(_merge)
if grep -q 'TOKEN_OPTIMIZER:MODEL_ROUTING' "$HOME/.claude/CLAUDE.md" \
   && grep -q '^keep$' "$HOME/.claude/CLAUDE.md" \
   && [ "$(grep -c "$MARKER" "$HOME/.claude/CLAUDE.md")" = 1 ] \
   && ! printf '%s' "$OUT" | grep -q 'legacy unmarked'; then pass
else fail "foreign block lost or block stacked: $(tail -n 6 "$HOME/.claude/CLAUDE.md")"; fi
teardown_test_home

begin_test "merge keeps a user line that starts like a legacy header, and raises no legacy warning"
setup_test_home
mkdir -p "$HOME/.claude"
printf '# My rules\n# Claude Supercharger v4 tips: use /sc off\nkeep A\n\n# --- Claude Supercharger v4.5.3 ---\nx\n# --- End Claude Supercharger ---\n\nTOKEN OPT keep B\n' > "$HOME/.claude/CLAUDE.md"
OUT=$(_merge)
if grep -q 'tips: use /sc off' "$HOME/.claude/CLAUDE.md" && grep -q '^keep A$' "$HOME/.claude/CLAUDE.md" \
   && grep -q '^TOKEN OPT keep B$' "$HOME/.claude/CLAUDE.md" \
   && [ "$(grep -c "$MARKER" "$HOME/.claude/CLAUDE.md")" = 1 ] \
   && ! printf '%s' "$OUT" | grep -q 'legacy unmarked' && [ ! -e "$HOME/.claude/CLAUDE.md.legacy-bak" ]; then pass
else fail "lost user lines: $(cat "$HOME/.claude/CLAUDE.md" | head -n 8)"; fi
teardown_test_home

begin_test "merge backs up a file whose old block had to be dropped to EOF"
setup_test_home
mkdir -p "$HOME/.claude"
printf 'u\n\n# --- Claude Supercharger v1 ---\nold\n\nmy appended notes\n' > "$HOME/.claude/CLAUDE.md"
_merge >/dev/null
if grep -q 'my appended notes' "$HOME/.claude/CLAUDE.md.pre-end-marker-bak" 2>/dev/null; then pass
else fail "no backup holding the dropped text"; fi
teardown_test_home

begin_test "a second merge changes nothing (idempotent) with foreign content present"
setup_test_home
mkdir -p "$HOME/.claude"
printf '# My notes\nkeep\n' > "$HOME/.claude/CLAUDE.md"
_merge >/dev/null
printf '\n%s' "$_TO" >> "$HOME/.claude/CLAUDE.md"
_merge >/dev/null; cp "$HOME/.claude/CLAUDE.md" "$HOME/once"
_merge >/dev/null
cmp -s "$HOME/once" "$HOME/.claude/CLAUDE.md" && pass || fail "second merge altered the file"
teardown_test_home

report
