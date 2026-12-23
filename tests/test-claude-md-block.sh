#!/usr/bin/env bash
# tools/claude_md_block.py — the one implementation of "find / replace / remove the
# Supercharger managed block in ~/.claude/CLAUDE.md".
#
# The block used to have no end marker, so every reader treated it as running to
# EOF and deleted whatever another tool appended after it (a Token Optimizer
# `<!-- TOKEN_OPTIMIZER:... -->` section, for one). These rows pin the end marker,
# the migration of marker-less blocks, and the blank-line rules.
#
# Fixtures are built with printf into a temp dir; the real ~/.claude is never read.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== CLAUDE.md block helper ==="

H="$REPO_DIR/tools/claude_md_block.py"
TPL="$REPO_DIR/configs/universal/CLAUDE.md"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

START9='# --- Claude Supercharger v9.9.9 ---'
START2='# --- Claude Supercharger v4.5.2 ---'
END='# --- End Claude Supercharger ---'
ANCHOR='| Git worktree | superpowers:using-git-worktrees |'

_hdr() { printf '%s\n# Do not edit below this line. Managed by Supercharger.\n# To remove: run uninstall.sh or delete this block.\n\n' "$1"; }
# S2 without end marker (what shipped before this fix); N = new block with end marker.
_s2() { _hdr "$START2"; cat "$TPL"; }
_n()  { _hdr "$START9"; cat "$TPL"; printf '%s\n' "$END"; }
_s2e() { _s2; printf '%s\n' "$END"; }

U=$'# My notes\nkeep\n'
TO=$'<!-- TOKEN_OPTIMIZER:MODEL_ROUTING -->\n## Model routing\nuse haiku\nmore\n<!-- /TOKEN_OPTIMIZER:MODEL_ROUTING -->\n'
OTHER=$'<!-- OTHER:X -->\nx\n<!-- /OTHER:X -->\n'

_n > "$T/block"
_run() { python3 "$H" "$@"; }   # replace FILE BLOCK | remove FILE | extract FILE | has FILE

# _case NAME INPUT_FILE EXPECT_FILE [replace|remove]
_case() {
  local name="$1" in="$2" exp="$3" op="${4:-replace}" f="$T/work"
  begin_test "$name"
  cp "$in" "$f"
  if [ "$op" = replace ]; then _run replace "$f" "$T/block" 2>/dev/null; else _run remove "$f" 2>/dev/null; fi
  if cmp -s "$f" "$exp"; then
    # idempotent: a second run must not change a thing
    cp "$f" "$T/once"
    if [ "$op" = replace ]; then _run replace "$f" "$T/block" 2>/dev/null; else _run remove "$f" 2>/dev/null; fi
    cmp -s "$f" "$T/once" && pass || fail "second run changed the file"
  else
    fail "got: $(cat -A "$f" 2>/dev/null | head -c 400)"
  fi
}
_mk() { printf '%s' "$1" > "$T/$2"; }   # _mk CONTENT NAME

# 3
_s2e > "$T/in"; cp "$T/block" "$T/exp"
_case "row3: block with end marker is replaced" "$T/in" "$T/exp"
# 4
{ printf '%s' "$U"; _s2e; } > "$T/in"; { printf '%s\n' "$U"; _n; } > "$T/exp"
_case "row4: user content above is kept, one blank separator" "$T/in" "$T/exp"
# 5 — the reported bug: content after the end marker survives
{ _s2e; printf '\n%s' "$TO"; } > "$T/in"; { _n; printf '\n%s' "$TO"; } > "$T/exp"
_case "row5: content appended after the end marker survives replace" "$T/in" "$T/exp"
# 6
{ printf '%s' "$U"; _s2e; printf '\n%s%s%s' "$TO" "$OTHER" ""; } > "$T/in"
{ printf '%s\n' "$U"; _n; printf '\n%s%s' "$TO" "$OTHER"; } > "$T/exp"
_case "row6: user above, two foreign blocks below, all verbatim" "$T/in" "$T/exp"
# 7 — legacy (start marker, no end marker, anchor), Token Optimizer after it
{ printf '%s' "$U"; _s2; printf '\n%s' "$TO"; } > "$T/in"; { printf '%s\n' "$U"; _n; printf '\n%s' "$TO"; } > "$T/exp"
_case "row7: end-marker-less block ends at its last template line, TO kept" "$T/in" "$T/exp"
# 8
{ _s2; } > "$T/in"; cp "$T/block" "$T/exp"
_case "row8: end-marker-less block alone" "$T/in" "$T/exp"
# 9
{ _s2; printf '\nmy plain note\n'; } > "$T/in"; { _n; printf '\nmy plain note\n'; } > "$T/exp"
_case "row9: plain text after an anchored block is kept" "$T/in" "$T/exp"
# 10 — pre-April body without the anchor, foreign opener right after
OB_BODY=$'# Claude Supercharger old\nold line 1\nold line 2\n'
{ _hdr "$START2"; printf '%s' "$OB_BODY"; printf '\n%s\n<!-- B -->\nb\n<!-- /B -->\n' "$(printf '%s' "$TO")"; } > "$T/in"
{ _n; printf '\n%s\n<!-- B -->\nb\n<!-- /B -->\n' "$(printf '%s' "$TO")"; } > "$T/exp"
_case "row10: foreign opener ends an anchor-less block" "$T/in" "$T/exp"
# 11
{ _hdr "$START2"; printf '%s' "$OB_BODY"; printf '\nmy plain note\n'; } > "$T/in"; cp "$T/block" "$T/exp"
_case "row11: anchor-less block with plain text runs to EOF (documented loss)" "$T/in" "$T/exp"
# 12 — stacked
{ _s2; _s2; printf '%s' "$TO"; } > "$T/in"; { _n; printf '\n%s' "$TO"; } > "$T/exp"
_case "row12: stacked duplicate blocks collapse to one" "$T/in" "$T/exp"
# 13
{ printf '%s\n' "$TO"; _s2e; } > "$T/in"; { printf '%s\n' "$TO"; _n; } > "$T/exp"
_case "row13: foreign block before ours is kept" "$T/in" "$T/exp"
# 14
{ for _i in $(seq 1 40); do echo; done; _s2e; } > "$T/in"; cp "$T/block" "$T/exp"
_case "row14: leading blank lines are dropped" "$T/in" "$T/exp"
# 15 — pre-v2.3 unmarked block
printf '# My notes\n\n# Claude Supercharger v2.2.0\nold\n' > "$T/in"; { printf '# My notes\n\n'; _n; } > "$T/exp"
_case "row15: pre-v2.3 unmarked block is stripped" "$T/in" "$T/exp"
# 17 — end marker without final newline
{ _s2; printf '%s' "$END"; } > "$T/in"; cp "$T/block" "$T/exp"
_case "row17: end marker without final newline" "$T/in" "$T/exp"
# 18 — CRLF foreign content preserved byte for byte
{ printf '# My notes\r\nkeep\r\n'; printf '\n'; _s2e; printf '\n'; printf '<!-- TO:X -->\r\nbody\r\n<!-- /TO:X -->\r\n'; } > "$T/in"
{ printf '# My notes\r\nkeep\r\n'; printf '\n'; _n; printf '\n'; printf '<!-- TO:X -->\r\nbody\r\n<!-- /TO:X -->\r\n'; } > "$T/exp"
_case "row18: CRLF foreign lines are not normalised" "$T/in" "$T/exp"

# 1/2 append when absent
begin_test "row2: no block, empty file -> block only"
: > "$T/f"; _run replace "$T/f" "$T/block" 2>/dev/null
cmp -s "$T/f" "$T/block" && pass || fail "got: $(head -c 200 "$T/f")"
begin_test "row2b: no block, user content -> content, blank, block"
printf '%s' "$U" > "$T/f"; _run replace "$T/f" "$T/block" 2>/dev/null
{ printf '%s\n' "$U"; cat "$T/block"; } > "$T/exp"; cmp -s "$T/f" "$T/exp" && pass || fail "got: $(head -c 200 "$T/f")"

# rows 19/20: static guards on the template
begin_test "row19: template has no HTML comment and ends with the migration anchor"
_c=$(grep -c '<!--' "$TPL"); _c=${_c:-0}
_a=$(grep -cxF "$ANCHOR" "$TPL"); _a=${_a:-0}
_last=$(grep -v '^[[:space:]]*$' "$TPL" | tail -1)
[ "$_c" = 0 ] && [ "$_a" = 1 ] && [ "$_last" = "$ANCHOR" ] && pass \
  || fail "comments=$_c anchor-count=$_a last-line=$_last"
begin_test "row20: nothing the installer writes looks like a foreign opener"
grep -nE '^<!--[[:space:]]*[A-Z][A-Z0-9_]*(:[A-Z0-9_]+)*[[:space:]]*-->$' "$T/block" >/dev/null \
  && fail "block contains an opener-shaped line" || pass

# U1-U5: remove
{ _s2e; } > "$T/in"; : > "$T/exp"
_case "U1: block only -> empty file" "$T/in" "$T/exp" remove
{ printf '%s' "$U"; _s2e; } > "$T/in"; printf '%s' "$U" > "$T/exp"
_case "U2: user content kept" "$T/in" "$T/exp" remove
{ _s2e; printf '\n%s' "$TO"; } > "$T/in"; printf '%s' "$TO" > "$T/exp"
_case "U3: content after the end marker survives remove" "$T/in" "$T/exp" remove
{ printf '%s' "$U"; _s2e; printf '\n%s' "$TO"; } > "$T/in"; { printf '%s\n%s' "$U" "$TO"; } > "$T/exp"
_case "U4: content on both sides, one blank between" "$T/in" "$T/exp" remove
{ printf '%s' "$U"; _s2; printf '\n%s' "$TO"; } > "$T/in"; { printf '%s\n%s' "$U" "$TO"; } > "$T/exp"
_case "U5: end-marker-less block removed up to its anchor, TO kept" "$T/in" "$T/exp" remove

# user text that merely LOOKS like a legacy header must not start a legacy block
# when a real marked block exists (the strip loop used to match it on pass 2)
TIPS=$'# My rules\n# Claude Supercharger v4 tips: use /sc off\nkeep A\n'
{ printf '%s\n' "$TIPS"; printf '# --- Claude Supercharger v4.5.3 ---\nx\n%s\n\nTOKEN OPT keep B\n' "$END"; } > "$T/in"
printf '%s\nTOKEN OPT keep B\n' "$TIPS" > "$T/exp"
_case "legacy-looking user line above a marked block survives remove" "$T/in" "$T/exp" remove
{ printf '%s\n' "$TIPS"; printf '# --- Claude Supercharger v4.5.3 ---\nx\n%s\n\nTOKEN OPT keep B\n' "$END"; } > "$T/in"
{ printf '%s\n' "$TIPS"; _n; printf '\nTOKEN OPT keep B\n'; } > "$T/exp"
_case "legacy-looking user line above a marked block survives replace" "$T/in" "$T/exp"

# a start marker QUOTED in the user's notes, above the real (closed) block, is text
QUOTE=$'notes\n```\n# --- Claude Supercharger v1 ---\n```\nmore notes\n'
{ printf '%s\n' "$QUOTE"; printf '# --- Claude Supercharger v2 ---\nx\n%s\ntail\n' "$END"; } > "$T/in"
printf '%s\ntail\n' "$QUOTE" > "$T/exp"
_case "a quoted start marker above the real block survives remove" "$T/in" "$T/exp" remove
{ printf '%s\n' "$QUOTE"; printf '# --- Claude Supercharger v2 ---\nx\n%s\ntail\n' "$END"; } > "$T/in"
{ printf '%s\n' "$QUOTE"; _n; printf '\ntail\n'; } > "$T/exp"
_case "a quoted start marker above the real block survives replace" "$T/in" "$T/exp"

# (a) quoted start marker BELOW the real block
FENCE_Q=$'notes\n```\n# --- Claude Supercharger v1 ---\n```\nkeep1\nkeep2\n'
{ printf 'mine\n# --- Claude Supercharger v4 ---\nbody\n%s\n\n%s' "$END" "$FENCE_Q"; } > "$T/in"
printf 'mine\n\n%s' "$FENCE_Q" > "$T/exp"
_case "(a) a quoted start marker below the real block survives remove" "$T/in" "$T/exp" remove
{ printf 'mine\n# --- Claude Supercharger v4 ---\nbody\n%s\n\n%s' "$END" "$FENCE_Q"; } > "$T/in"
{ printf 'mine\n\n'; _n; printf '\n%s' "$FENCE_Q"; } > "$T/exp"
_case "(a) a quoted start marker below the real block survives replace" "$T/in" "$T/exp"
# (b) two quoted start markers above the real block
FENCE_C=$'mine\n```\n# --- Claude Supercharger v1 ---\n```\nu1\n```\n# --- Claude Supercharger v2 ---\n```\nu2\n'
{ printf '%s# --- Claude Supercharger v4 ---\nbody\n%s\ntail\n' "$FENCE_C" "$END"; } > "$T/in"
printf '%s\ntail\n' "$FENCE_C" > "$T/exp"
_case "(b) two quoted start markers above the real block survive remove" "$T/in" "$T/exp" remove
{ printf '%s# --- Claude Supercharger v4 ---\nbody\n%s\ntail\n' "$FENCE_C" "$END"; } > "$T/in"
{ printf '%s\n' "$FENCE_C"; _n; printf '\ntail\n'; } > "$T/exp"
_case "(b) two quoted start markers above the real block survive replace" "$T/in" "$T/exp"
begin_test "(b) extract returns the real block, not a quoted fragment"
{ printf '%s# --- Claude Supercharger v4 ---\nbody\n%s\ntail\n' "$FENCE_C" "$END"; } > "$T/in"
_run extract "$T/in" > "$T/out" 2>/dev/null
printf '# --- Claude Supercharger v4 ---\nbody\n%s\n' "$END" > "$T/exp"
cmp -s "$T/out" "$T/exp" && pass || fail "got: $(cat "$T/out")"

# UNFENCED unmarked start next to a marked block: still user text (marked-only rule)
begin_test "an unfenced unmarked start below a closed block is not an old block"
{ printf 'mine\n# --- Claude Supercharger v4 ---\nbody\n%s\n\nnote\n# --- Claude Supercharger v1 ---\nkeepme\n' "$END"; } > "$T/f"
_run remove "$T/f" 2>/dev/null
[ "$(cat "$T/f")" = "$(printf 'mine\n\nnote\n# --- Claude Supercharger v1 ---\nkeepme')" ] && pass || fail "got: $(cat "$T/f")"

begin_test "a new file written by the helper is 0644 & ~umask, not mkstemp's 0600"
rm -f "$T/newf"; ( umask 022; python3 "$H" replace "$T/newf" "$T/block" 2>/dev/null )
_m=$(python3 -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$T/newf")
[ "$_m" = 0o644 ] && pass || fail "mode $_m"

begin_test "lossy: only an end-marker-less block with no known last line"
printf 'u\n\n# --- Claude Supercharger v1 ---\nold\n\nmy appended notes\n' > "$T/lo1"
{ printf 'u\n\n'; _s2; } > "$T/lo2"
_run lossy "$T/lo1" 2>/dev/null; _l1=$?
_run lossy "$T/lo2" 2>/dev/null; _l2=$?
_run lossy "$T/none" 2>/dev/null; _l3=$?
[ "$_l1" = 0 ] && [ "$_l2" != 0 ] && [ "$_l3" != 0 ] && pass || fail "lossy rc=$_l1/$_l2/$_l3"

# extract / has
begin_test "extract: prints the block; an anchor-terminated block gets an end marker"
{ printf '%s' "$U"; _s2; printf '\n%s' "$TO"; } > "$T/in"
_run extract "$T/in" > "$T/out" 2>/dev/null
{ _s2; printf '%s\n' "$END"; } > "$T/exp"
cmp -s "$T/out" "$T/exp" && pass || fail "got: $(tail -3 "$T/out")"
begin_test "has: exit 0 with a block, non-zero without"
_run has "$T/in" 2>/dev/null; _h1=$?
printf 'nothing\n' > "$T/none"; _run has "$T/none" 2>/dev/null; _h2=$?
[ "$_h1" = 0 ] && [ "$_h2" != 0 ] && pass || fail "has rc=$_h1/$_h2"

# B1: input-budget counts only start..end
begin_test "B1: input-budget does not count content after the end marker"
_bh="$T/home"; _bp="$T/proj"; mkdir -p "$_bh/.claude" "$_bp"
printf 'user notes\n@extra.md\n# --- Claude Supercharger v9 ---\nblock\n# --- End Claude Supercharger ---\ntail-bytes-not-counted-xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n' > "$_bh/.claude/CLAUDE.md"
printf 'imported\n' > "$_bh/.claude/extra.md"
_sc=$(printf '# --- Claude Supercharger v9 ---\nblock\n# --- End Claude Supercharger ---\n' | wc -c | tr -d ' ')
_out=$(HOME="$_bh" bash "$REPO_DIR/tools/input-budget.sh" --dir "$_bp" 2>&1)
printf '%s' "$_out" | grep -q "Supercharger-managed .*(~$(( _sc / 4 )) tok)" \
  && pass || fail "expected Supercharger $_sc B: $_out"

report
