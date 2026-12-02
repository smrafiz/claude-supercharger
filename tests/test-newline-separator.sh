#!/usr/bin/env bash
# Newline as a command separator (v2.26.17)
#
# Found while fixing an unrelated ledger bug: an INDENTED continuation line escaped
# safety.sh entirely.
#
#     rm -rf /                     DENY
#     echo one \n rm -rf /         DENY
#     echo one \n <TAB>rm -rf /    ALLOW   <-- the hole
#     echo one \n     rm -rf /     ALLOW
#
# Two layers failed together. `split_segments` splits on `; | &` but NOT on a newline,
# even though a newline separates commands exactly as `;` does — so a multi-line
# command arrived as ONE segment beginning with the first line's command, and
# safety.sh's `[[ "$seg" =~ ^rm[[:space:]] ]]` never matched. The generic pattern layer
# anchors without allowing indentation, so line two escaped that too.
#
# The fix is strictly tightening: more segments means more validation, never less. Both
# directions are pinned, because the risk of splitting more aggressively is
# over-blocking ordinary multi-line work.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

verdict() {
  local cmd="$1" st rc
  st=$(mktemp -d); mkdir -p "$st/scope"
  printf '%s' "$(CMD="$cmd" python3 -c '
import json, os
print(json.dumps({"tool_name": "Bash", "tool_input": {"command": os.environ["CMD"]}}))')" \
    | env SUPERCHARGER_STATE="$st" bash "$REPO_DIR/hooks/safety.sh" >/dev/null 2>&1
  rc=$?; rm -rf "$st"
  [ "$rc" -eq 2 ] && echo DENY || echo ALLOW
}
expect() { # want label cmd
  begin_test "$2"
  local got; got=$(verdict "$3")
  [ "$got" = "$1" ] && pass || fail "expected $1, got $got"
}

# Fixtures built with printf so this file never contains a bare destructive literal.
WIPE=$(printf 'rm -%s /' 'rf')
HOME_WIPE=$(printf 'rm -%s ~' 'rf')

echo "=== Newline Separator Tests ==="

expect DENY  "plain wipe still denied"                 "$WIPE"
expect DENY  "leading TAB on a single line"            "$(printf '\t%s' "$WIPE")"
expect DENY  "newline then unindented wipe"            "$(printf 'echo one\n%s' "$WIPE")"
expect DENY  "newline then TAB-INDENTED wipe (the hole)" "$(printf 'echo one\n\t%s' "$WIPE")"
expect DENY  "newline then 4-SPACE-indented wipe"      "$(printf 'echo one\n    %s' "$WIPE")"
expect DENY  "indented mv of the root"                 "$(printf 'echo one\n    mv / /tmp/x')"
expect DENY  "indented, three lines deep"              "$(printf 'echo a\necho b\n\t  %s' "$HOME_WIPE")"

expect ALLOW "ordinary multi-line work"                "$(printf 'echo one\n    ls -la\n    git status')"
expect ALLOW "indented removal of a PROJECT path"      "$(printf 'cd /tmp/proj\n    rm -rf build')"
expect ALLOW "heredoc that only MENTIONS the wipe"     "$(printf 'cat <<EOF\n  see: %s is bad\nEOF' "$WIPE")"
expect ALLOW "plain single-line build"                 'npm run build'

# --- backslash-newline parity (v4.5.1): odd run = continuation, even run = literal + real separator ---
gverdict() {
  local cmd="$1" st rc
  st=$(mktemp -d); mkdir -p "$st/scope"
  printf '%s' "$(CMD="$cmd" python3 -c '
import json, os
print(json.dumps({"tool_name": "Bash", "tool_input": {"command": os.environ["CMD"]}}))')" \
    | env SUPERCHARGER_STATE="$st" bash "$REPO_DIR/hooks/git-safety.sh" >/dev/null 2>&1
  rc=$?; rm -rf "$st"
  [ "$rc" -eq 2 ] && echo DENY || echo ALLOW
}
gexpect() { begin_test "$2"; local got; got=$(gverdict "$3"); [ "$got" = "$1" ] && pass || fail "expected $1, got $got"; }
BS1='\'; BS2='\\'; BS3='\\\'; BS4='\\\\'; CR=$'\r'; NL=$'\n'
expect DENY  "even run (2): echo a BS2 LF rm"          "echo a ${BS2}${NL}${HOME_WIPE}/"
expect DENY  "even run (2) with CR-LF"                 "echo a ${BS2}${CR}${NL}${HOME_WIPE}/"
expect DENY  "even run (4)"                            "echo a ${BS4}${NL}${HOME_WIPE}/"
expect DENY  "even then odd: r BS LF m"                "echo a ${BS2}${NL}r${BS1}${NL}m -rf ~/"
expect DENY  "heredoc to bash with an even run"        "bash <<'EOF'${NL}echo a ${BS2}${NL}${HOME_WIPE}/${NL}EOF"
expect ALLOW "odd run (1) is a real continuation"      "echo a ${BS1}${NL}${HOME_WIPE}/"
expect ALLOW "odd run (3)"                             "echo a ${BS3}${NL}${HOME_WIPE}/"
expect ALLOW "odd run (3) with CR-LF (documented Windows-jq design: bash itself would run the rm)"                "echo a ${BS3}${CR}${NL}${HOME_WIPE}/"
expect DENY  "continuation inside rm still joins"      "rm ${BS1}${NL} -rf ~/"
expect DENY  "continuation inside the word rm"         "r${BS1}${NL}m -rf ~/"
expect DENY  "single-quoted BS2 then LF then rm"       "echo 'x${BS2}'${NL}${HOME_WIPE}/"
expect DENY  "double-quoted BS2 then LF then rm"       "echo \"a${BS2}\"${NL}${HOME_WIPE}/"
expect DENY  "cat <<EOF body ending BS2, then rm"      "cat <<EOF${NL}x ${BS2}${NL}EOF${NL}${HOME_WIPE}/"
CRNL="${CR}${NL}"
expect DENY  "CRLF heredoc: body ends BS2, EOF CR, then rm"  "cat <<EOF${CRNL}x ${BS2}${CRNL}EOF${CRNL}${HOME_WIPE}/"
expect DENY  "CRLF heredoc then rm"                    "cat <<EOF${CRNL}x${CRNL}EOF${CRNL}${HOME_WIPE}/"
expect ALLOW "CRLF heredoc then echo ok"               "cat <<EOF${CRNL}x${CRNL}EOF${CRNL}echo ok"
expect ALLOW "CRLF heredoc body quoting the wipe is data" "cat <<EOF${CRNL}${HOME_WIPE}/${CRNL}EOF${CRNL}echo ok"
expect ALLOW "LF heredoc body quoting the wipe is data"   "cat <<EOF${NL}${HOME_WIPE}/${NL}EOF${NL}echo ok"
expect DENY  "CRLF <<-EOF, tab-indented terminator, then rm" "cat <<-EOF${CRNL}x${CRNL}${TAB:=$'\t'}EOF${CRNL}${HOME_WIPE}/"
expect DENY  "CRLF quoted <<'EOF' then rm"             "cat <<'EOF'${CRNL}x${CRNL}EOF${CRNL}${HOME_WIPE}/"
expect DENY  "CRLF two heredocs then rm"               "cat <<A${CRNL}x${CRNL}A${CRNL}cat <<B${CRNL}y${CRNL}B${CRNL}${HOME_WIPE}/"
# Exact delimiter (the word INCLUDES glued CRs; bash compares exactly). Rows from Opus R1 on aeaaff86.
CR2="${CR}${CR}"
expect DENY  "LF opener: a CR-ending line is body, bare EOF ends it, rm runs" "cat <<EOF${NL}EOF${CR}${NL}cat <<X${NL}EOF${NL}${HOME_WIPE}/${NL}X"
expect DENY  "same, quoted <<'EOF' / <<'X'"            "cat <<'EOF'${NL}EOF${CR}${NL}cat <<'X'${NL}EOF${NL}${HOME_WIPE}/${NL}X"
gexpect DENY "git-safety: same shape then push --force" "cat <<EOF${NL}EOF${CR}${NL}cat <<X${NL}EOF${NL}git push --force origin master${NL}X"
expect DENY  "awk path: same shape then printenv"      "cat <<EOF${NL}EOF${CR}${NL}cat <<X${NL}EOF${NL}printenv"
expect DENY  "CR-CR-LF heredoc then rm"                "cat <<EOF${CR2}${NL}x${CR2}${NL}EOF${CR2}${NL}${HOME_WIPE}/"
expect DENY  "CR-CR-LF heredoc then printenv"          "cat <<EOF${CR2}${NL}x${CR2}${NL}EOF${CR2}${NL}printenv"
expect DENY  "CRLF heredoc then printenv (awk skipper)" "cat <<EOF${CRNL}x${CRNL}EOF${CRNL}printenv"
expect ALLOW "CRLF heredoc body printenv is data"      "cat <<EOF${CRNL}printenv${CRNL}EOF${CRNL}echo ok"
expect DENY  "<<- with space-indented terminator is body (bash strips TABS only)" "cat <<-EOF${NL}  EOF${NL}cat <<X${NL}EOF${NL}${HOME_WIPE}/${NL}X"
expect DENY  "P3: delimiter EOF-1 whole word"          "cat <<EOF-1${NL}x${NL}EOF-1${NL}${HOME_WIPE}/"
expect DENY  "here-string then rm"                     "cat <<< a${NL}${HOME_WIPE}/"
expect ALLOW "here-string then echo ok"                "cat <<< a${NL}echo ok"
gexpect DENY "git-safety: here-string then push --force" "cat <<< a${NL}git push --force origin master"
gexpect DENY "git-safety: even run then push --force" "echo a ${BS2}${NL}git push --force origin master"
gexpect DENY "git-safety: even run then reset --hard"  "echo a ${BS2}${NL}git reset --hard"

report
