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

# append: add at the end and strip nothing, whatever the file looks like
_app() {  # _app NAME : append block to $T/work, compare with $T/exp
  begin_test "$1"
  _run append "$T/work" "$T/block" 2>/dev/null; _rc=$?
  [ "$_rc" = 0 ] && cmp -s "$T/work" "$T/exp" && pass || fail "rc=$_rc got: $(head -c 400 "$T/work" 2>/dev/null)"
}
printf 'mine\n# --- Claude Supercharger tips ---\nMY TIP\n' > "$T/work"
{ printf 'mine\n# --- Claude Supercharger tips ---\nMY TIP\n\n'; _n; } > "$T/exp"
_app "append: user text, start-like line kept"
: > "$T/work"; _n > "$T/exp"
_app "append: empty file -> block only"
rm -f "$T/work"; _n > "$T/exp"
_app "append: missing file -> block only"
printf 'no newline' > "$T/work"; { printf 'no newline\n\n'; _n; } > "$T/exp"
_app "append: last line without newline"

# two older template last lines
AN1='as your first action. Do not reason about it \xe2\x80\x94 just dispatch.'
AN2='When [SUPERCHARGER CONTEXT] appears, use the classification to calibrate your response approach. Use sub-agents when the task complexity warrants it, not on every prompt.'
_old_anchor() {  # _old_anchor NAME LASTLINE(%b)
  printf '# --- Claude Supercharger v3.0.0 ---\nold\n%b\n\nMY NOTES\n\n<!-- TO:X -->\nt\n<!-- /TO:X -->\n' "$2" > "$T/in"
  printf 'MY NOTES\n\n<!-- TO:X -->\nt\n<!-- /TO:X -->\n' > "$T/exp"
  _case "$1: remove keeps notes and opener block" "$T/in" "$T/exp" remove
  begin_test "$1: shape is anchor"
  _s=$(_run shape "$T/in" 2>/dev/null)
  case "$_s" in anchor*) pass ;; *) fail "got: $_s" ;; esac
}
_old_anchor "anchor v2.0.10" "$AN1"
_old_anchor "anchor v3.0.0" "$AN2"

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
_m=$(python3 -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$T/newf" | tr -d '\r')
# Windows has only a read-only bit: any writable file reads as 0666 there.
case "$(uname -s)" in MINGW*|MSYS*) _want=0o666 ;; *) _want=0o644 ;; esac
[ "$_m" = "$_want" ] && pass || fail "mode $_m"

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

# --- fence handling --------------------------------------------------------
# Literal bytes, expanded by printf '%b'.
F='```'
A='| Git worktree | superpowers:using-git-worktrees |\n'
E='# --- End Claude Supercharger ---\n'
S1='# --- Claude Supercharger v1 ---\n'
S2='# --- Claude Supercharger v2 ---\n'
S4='# --- Claude Supercharger v4 ---\n'
S5='# --- Claude Supercharger v5 ---\n'
S400='# --- Claude Supercharger v4.0.0 ---\n'
S440='# --- Claude Supercharger v4.4.0 ---\n'
S453='# --- Claude Supercharger v4.5.3 ---\n'
CE='# --- End Claude Supercharger ---\r\n'
CS1='# --- Claude Supercharger v1 ---\r\n'
CS4='# --- Claude Supercharger v4 ---\r\n'
TOX='<!-- TO:X -->\nt\n<!-- /TO:X -->\n'

_w() { printf '%b' "$2" > "$T/$1"; }                       # _w NAME BYTES
_wn() { { printf '%b' "$2"; _n; printf '%b' "$3"; } > "$T/$1"; }  # NAME BEFORE AFTER, new block between
_out() {  # _out NAME CMD EXPECT_BYTES : literal stdout of CMD on $T/in
  begin_test "$1"
  _run "$2" "$T/in" > "$T/out" 2>/dev/null; _rc=$?
  printf '%b' "$3" > "$T/exp"
  [ "$_rc" = 0 ] && cmp -s "$T/out" "$T/exp" && pass || fail "rc=$_rc got: $(head -c 400 "$T/out")"
}
_rcis() {  # _rcis NAME CMD RC
  begin_test "$1"
  _run "$2" "$T/in" >/dev/null 2>&1; _rc=$?
  [ "$_rc" = "$3" ] && pass || fail "rc=$_rc, want $3"
}

R3="top\n\n${S440}old body\n${A}\n${F}md\n${S453}x\n${E}${F}\ntail\n"
_w in "$R3"; _w exp "top\n\n${F}md\n${S453}x\n${E}${F}\ntail\n"
_case "F1: fenced marked sample survives remove beside an old block" "$T/in" "$T/exp" remove
_wn exp 'top\n\n' "\n${F}md\n${S453}x\n${E}${F}\ntail\n"
_case "F1b: same, replace" "$T/in" "$T/exp"
_out "F1c: shape is anchor" shape 'anchor\n'
_rcis "F1d: not lossy" lossy 1
_out "F1e: extract takes the old block only" extract "${S440}old body\n${A}${E}"
begin_test "F1f: bounds ignores the fenced end marker"
_b=$(PYTHONDONTWRITEBYTECODE=1 python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from claude_md_block import bounds; print(bounds(open(sys.argv[2], "rb").read()))' "$REPO_DIR/tools" "$T/in" 2>&1 | tr -d '\r')
[ "$_b" = "(5, 102, 'anchor')" ] && pass || fail "got: $_b"

_w in "${S1}old\n\n${F}\n${E}${F}\nmine\n"
_rcis "F2: fenced end marker after an old block is lossy" lossy 0
_out "F2b: shape is fence" shape 'fence\n'
_w exp "${F}\n${E}${F}\nmine\n"
_case "F2c: remove keeps the whole fence" "$T/in" "$T/exp" remove
_wn exp '' "\n${F}\n${E}${F}\nmine\n"
_case "F2d: replace keeps the whole fence" "$T/in" "$T/exp"
_w in "${S1}old\n<!-- TO -->\nt\n${F}\n${A}${F}\n"; _w exp "<!-- TO -->\nt\n${F}\n${A}${F}\n"
_case "F3: a fenced anchor does not end the block" "$T/in" "$T/exp" remove
_w in "${S1}old\n${F}\n<!-- TO -->\n${F}\nmine\n"
_out "F4: fenced opener, shape is fence" shape 'fence\n'
_w exp "${F}\n<!-- TO -->\n${F}\nmine\n"
_case "F4b: remove keeps the fence" "$T/in" "$T/exp" remove
_out "F4c: extract adds no end marker to a fence-ended block" extract "${S1}old\n"

_w in "${F}js${F} inline\n\n${S453}x\n${E}\n${F}\ncode\n${F}\n"
_w exp "${F}js${F} inline\n\n${F}\ncode\n${F}\n"
_case "F5: inline triple backticks do not open a fence, remove" "$T/in" "$T/exp" remove
_wn exp "${F}js${F} inline\n\n" "\n${F}\ncode\n${F}\n"
_case "F5b: same, replace" "$T/in" "$T/exp"
_rcis "F5c: same, has" has 0
_out "F5d: same, extract" extract "${S453}x\n${E}"
_w in "    ${F}\n\n${S453}x\n${E}\n${F}\ncode\n${F}\n"
_w exp "    ${F}\n\n${F}\ncode\n${F}\n"
_case "F6: 4-space indented backticks are not a fence, remove" "$T/in" "$T/exp" remove
_wn exp "    ${F}\n\n" "\n${F}\ncode\n${F}\n"
_case "F6b: same, replace" "$T/in" "$T/exp"
_w in "\t${F}\n\n${S453}x\n${E}\n${F}\ncode\n${F}\n"
_w exp "\t${F}\n\n${F}\ncode\n${F}\n"
_case "F7: tab-indented backticks are not a fence" "$T/in" "$T/exp" remove
_w in "n\n   ${F}\n${S1}q\n${E}   ${F}\n\n${S4}x\n${E}tail\n"
_w exp "n\n   ${F}\n${S1}q\n${E}   ${F}\n\ntail\n"
_case "F8: a 3-space fence quoting a marker is kept" "$T/in" "$T/exp" remove
_w in "${S4}x\n${E}\n~~~\n${S1}q\n${E}~~~\nk\n"; _w exp "~~~\n${S1}q\n${E}~~~\nk\n"
_case "F9: a tilde-fenced sample below is kept" "$T/in" "$T/exp" remove
_w in "~~~\n${F}\n${S1}q\n${E}~~~\n\n${S4}x\n${E}"; _w exp "~~~\n${F}\n${S1}q\n${E}~~~\n"
_case "F10: backticks do not close a tilde fence" "$T/in" "$T/exp" remove
_w in "\`${F}\n${F}\n${S1}q\n${E}${F}\n\`${F}\n\n${S4}x\n${E}"
_w exp "\`${F}\n${F}\n${S1}q\n${E}${F}\n\`${F}\n"
_case "F11: a 4-tick fence holding a 3-tick sample" "$T/in" "$T/exp" remove
_w in "${F}\n${S1}q\n${E}\`\`${F}\n\n${S4}x\n${E}"; _w exp "${F}\n${S1}q\n${E}\`\`${F}\n"
_case "F12: a longer closer closes" "$T/in" "$T/exp" remove
_w in "${F}\n${S1}q\n${E}${F}md\n${F}\n\n${S4}x\n${E}"; _w exp "${F}\n${S1}q\n${E}${F}md\n${F}\n"
_case "F13: a line with an info string does not close" "$T/in" "$T/exp" remove
_w in "${F}\ncode\n${F}md\n${S1}q\n${E}${F}\n\n${S4}x\n${E}"; _w exp "${F}\ncode\n${F}md\n${S1}q\n${E}${F}\n"
_case "F13b: an info-string line does not close, sample after it kept" "$T/in" "$T/exp" remove
_w in "notes\n${F}\nunfinished\n\n${S4}x\n${E}"; _w exp "notes\n${F}\nunfinished\n"
_case "F14: unclosed fence above does not hide the block, remove" "$T/in" "$T/exp" remove
_wn exp "notes\n${F}\nunfinished\n\n" ''
_case "F14b: same, replace" "$T/in" "$T/exp"
_w in "${S4}x\n${E}\n${F}\nunfinished\n"; _w exp "${F}\nunfinished\n"
_case "F15: unclosed fence below" "$T/in" "$T/exp" remove
: > "$T/in"; : > "$T/exp"
_case "F16: empty file, remove" "$T/in" "$T/exp" remove
_rcis "F16b: empty file, has" has 1
_w in "${F}\n${F}\n~~~\n"; cp "$T/in" "$T/exp"
_case "F17: only fences, remove" "$T/in" "$T/exp" remove
_rcis "F17b: only fences, has" has 1
_w in "${S4}x\n${E}\r\n${F}md\r\n${CS1}q\r\n${CE}${F}\r\nk\r\n"
_w exp "${F}md\r\n${CS1}q\r\n${CE}${F}\r\nk\r\n"
_case "F18: CRLF fenced sample kept byte for byte" "$T/in" "$T/exp" remove
_w in "${F}\n${S1}a\n${E}${F}\n\n${S4}x\n${E}\n${F}\n${S2}b\n${E}${F}\n"
_w exp "${F}\n${S1}a\n${E}${F}\n\n${F}\n${S2}b\n${E}${F}\n"
_case "F19: fenced samples above and below are kept" "$T/in" "$T/exp" remove
_out "F19b: same, extract" extract "${S4}x\n${E}"
_w in "${S4}x\n${E}\nmid\n\n${S5}y\n${E}end\n"; _wn exp '' '\nmid\n\nend\n'
_case "F20: two marked blocks collapse" "$T/in" "$T/exp"

# Known limit (accepted, not a goal): an UNCLOSED fence below our block is ignored,
# so a full marked sample quoted inside it is removed with no backup.
_w in "${S4}x\n${E}\n${F}\n${S1}sample\n${E}more\n"; _w exp "${F}\nmore\n"
_case "U2: known limit, unclosed fence below quoting a marked sample" "$T/in" "$T/exp" remove
_rcis "U2b: known limit, not reported lossy" lossy 1
_w in "a\n${F}\nunfinished\n\n${S4}x\n${E}\n${F}md\ncode\n${F}\n"
_wn exp "a\n${F}\nunfinished\n\n${S4}x\n${E}\n${F}md\ncode\n${F}\n\n" ''
_case "MP: mis-paired fences append one block, once" "$T/in" "$T/exp"

_w in "n\r\n${F}\r\n${CS1}${CE}${F}\r\n\r\n${CS4}x\r\n${CE}tail\r\n"
_w exp "n\r\n${F}\r\n${CS1}${CE}${F}\r\n\ntail\r\n"
_case "CR: whole-CRLF file, fenced sample kept" "$T/in" "$T/exp" remove
_w in "${F}x${F}\r\n\r\n${CS4}x\r\n${CE}\r\n${F}\r\nc\r\n${F}\r\n"
_w exp "${F}x${F}\r\n\n${F}\r\nc\r\n${F}\r\n"
_case "CR2: CRLF inline backticks do not open a fence" "$T/in" "$T/exp" remove
_w in "    ${F}\n    ${S1}\n${S4}x\n${E}    ${F}\nk\n"; _w exp "    ${F}\n    ${S1}\n    ${F}\nk\n"
_case "IN: indented backticks and marker" "$T/in" "$T/exp" remove
_w in "a\n${F}\n# Claude Supercharger v2.2.0\nold\n${F}\nb\n"
_rcis "LG: a fenced legacy header is text" has 1
_w in "${F}x${F}\n# Claude Supercharger v2.2.0\nold\n${F}\nz\n"
_out "LG2: inline backticks do not hide a legacy header" shape 'legacy\n'
_w in "~~~ a\`b\n${S1}${E}~~~\n\n${S4}x\n${E}"; _w exp "~~~ a\`b\n${S1}${E}~~~\n"
_case "TI: a tilde info string may hold a backtick" "$T/in" "$T/exp" remove
_w in "u\n\n${S440}old\n${A}\n${S453}x\n${E}\ntail\n"; _w exp 'u\n\ntail\n'
_case "M1: stale anchored block beside a marked one, remove" "$T/in" "$T/exp" remove
_wn exp 'u\n\n' '\ntail\n'
_case "M1b: same, replace" "$T/in" "$T/exp"
_out "M1c: extract returns the current block" extract "${S453}x\n${E}"
_out "M1d: shape is marked" shape 'marked\n'
# One run only: what a first run leaves as text, a second may read as an old
# block (no marked block left, or no later start to end it).
_once() {  # _once NAME [remove|replace]
  begin_test "$1"
  cp "$T/in" "$T/work"
  if [ "${2:-remove}" = replace ]; then _run replace "$T/work" "$T/block" 2>/dev/null; else _run remove "$T/work" 2>/dev/null; fi
  cmp -s "$T/work" "$T/exp" && pass || fail "got: $(head -c 400 "$T/work")"
}
_w in "${S453}x\n${E}\n${S400}old\n\n${TOX}"; _w exp "${S400}old\n\n${TOX}"
_once "M2: opener-ended block beside a marked one is text, remove"
_wn exp '' "\n${S400}old\n\n${TOX}"
_case "M2b: same, replace" "$T/in" "$T/exp"
S350='# --- Claude Supercharger v3.5.0 ---\n'
_w in "${S5}y\n${E}\n${S350}old\n\nMY NOTES\n\n${TOX}"; _w exp "${S350}old\n\nMY NOTES\n\n${TOX}"
_once "M2c: everything after the marked block stays"

# Extents come from the original lines: removing a later block must not let an
# old one run on over the user's text to an anchor or opener.
N() { # N ID FIRST_END TAIL
  _w in "${S4}x\n$2${S2}old\n${S5}y\n${E}MY NOTES\n$3"; _w exp "${S2}old\nMY NOTES\n$3"
  _once "$1: old block is not extended over user text, remove"
  _wn exp '' "\n${S2}old\nMY NOTES\n$3"
  if [ "$3" = "$A" ]; then _once "$1b: same, replace" replace
  else _case "$1b: same, replace" "$T/in" "$T/exp"; fi
}
N N1 "$E" "$TOX"
N N2 "$A" "$TOX"
N N3 "$E" "$A"

# loose bound: slow Windows / shared runners
begin_test "P1: a 1 MB backtick line is handled quickly"
python3 -c 'import sys; open(sys.argv[1], "wb").write(b"`" * 1048576 + b"x`\n")' "$T/exp"
{ cat "$T/exp"; printf '%b' "${S4}x\n${E}"; } > "$T/in"
_t0=$SECONDS; _run remove "$T/in" 2>/dev/null; _rc=$?; _dt=$(( SECONDS - _t0 ))
[ "$_rc" = 0 ] && [ "$_dt" -lt 10 ] && cmp -s "$T/in" "$T/exp" && pass || fail "rc=$_rc took ${_dt}s"

begin_test "F1g: input-budget counts the old block only, not the fenced sample"
_gh="$T/home-g"; _gp="$T/proj-g"; mkdir -p "$_gh/.claude" "$_gp"
printf '%b' "$R3" > "$_gh/.claude/CLAUDE.md"
_out_g=$(HOME="$_gh" bash "$REPO_DIR/tools/input-budget.sh" --dir "$_gp" 2>&1)
printf '%s' "$_out_g" | grep -q "Supercharger-managed .*(~24 tok)" \
  && pass || fail "expected ~24 tok: $_out_g"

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
