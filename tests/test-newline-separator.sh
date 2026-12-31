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
# Windows: the jq that builds the hook payload turns every LF in the command into CR LF, so a row that already
# holds a CR would arrive as CR CR LF. On MINGW/MSYS/CYGWIN the transport supplies the CR: CRNL is a bare LF there
# and CR2 a single CR (still two CRs on the wire). On POSIX the bytes are exactly what the row says.
case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*) CRNL="${NL}"; CR2="${CR}"; _WIN=1; ECR=ALLOW ;;
  *) CRNL="${CR}${NL}"; CR2="${CR}${CR}"; _WIN=0; ECR=DENY ;;
esac
expect DENY  "even run (2): echo a BS2 LF rm"          "echo a ${BS2}${NL}${HOME_WIPE}/"
expect DENY  "even run (2) with CR-LF"                 "echo a ${BS2}${CRNL}${HOME_WIPE}/"
expect DENY  "even run (4)"                            "echo a ${BS4}${NL}${HOME_WIPE}/"
expect DENY  "even then odd: r BS LF m"                "echo a ${BS2}${NL}r${BS1}${NL}m -rf ~/"
expect DENY  "heredoc to bash with an even run"        "bash <<'EOF'${NL}echo a ${BS2}${NL}${HOME_WIPE}/${NL}EOF"
expect ALLOW "odd run (1) is a real continuation"      "echo a ${BS1}${NL}${HOME_WIPE}/"
expect ALLOW "odd run (3)"                             "echo a ${BS3}${NL}${HOME_WIPE}/"
# The CR is escaped, so bash runs the rm (4.5.5: denied). On Windows this payload holds no CR: a real continuation.
expect "$ECR" "odd run (3) with CR-LF"                "echo a ${BS3}${CRNL}${HOME_WIPE}/"
expect DENY  "continuation inside rm still joins"      "rm ${BS1}${NL} -rf ~/"
expect DENY  "continuation inside the word rm"         "r${BS1}${NL}m -rf ~/"
expect DENY  "single-quoted BS2 then LF then rm"       "echo 'x${BS2}'${NL}${HOME_WIPE}/"
expect DENY  "double-quoted BS2 then LF then rm"       "echo \"a${BS2}\"${NL}${HOME_WIPE}/"
expect DENY  "cat <<EOF body ending BS2, then rm"      "cat <<EOF${NL}x ${BS2}${NL}EOF${NL}${HOME_WIPE}/"
expect DENY  "CRLF heredoc: body ends BS2, EOF CR, then rm"  "cat <<EOF${CRNL}x ${BS2}${CRNL}EOF${CRNL}${HOME_WIPE}/"
expect DENY  "CRLF heredoc then rm"                    "cat <<EOF${CRNL}x${CRNL}EOF${CRNL}${HOME_WIPE}/"
expect ALLOW "CRLF heredoc then echo ok"               "cat <<EOF${CRNL}x${CRNL}EOF${CRNL}echo ok"
expect ALLOW "CRLF heredoc body quoting the wipe is data" "cat <<EOF${CRNL}${HOME_WIPE}/${CRNL}EOF${CRNL}echo ok"
expect ALLOW "LF heredoc body quoting the wipe is data"   "cat <<EOF${NL}${HOME_WIPE}/${NL}EOF${NL}echo ok"
expect DENY  "CRLF <<-EOF, tab-indented terminator, then rm" "cat <<-EOF${CRNL}x${CRNL}${TAB:=$'\t'}EOF${CRNL}${HOME_WIPE}/"
expect DENY  "CRLF quoted <<'EOF' then rm"             "cat <<'EOF'${CRNL}x${CRNL}EOF${CRNL}${HOME_WIPE}/"
expect DENY  "CRLF two heredocs then rm"               "cat <<A${CRNL}x${CRNL}A${CRNL}cat <<B${CRNL}y${CRNL}B${CRNL}${HOME_WIPE}/"
# Exact delimiter (the word INCLUDES glued CRs; bash compares exactly). Rows from Opus R1 on aeaaff86.
expect DENY  "LF opener: a CR-ending line is body, bare EOF ends it, rm runs" "cat <<EOF${NL}EOF${CR}${NL}cat <<X${NL}EOF${NL}${HOME_WIPE}/${NL}X"
# Documents POSIX bash semantics: a GENUINE CR on the terminator means `EOF<CR>` is body and the bare EOF ends it, so
# the rm runs. Windows jq rewrites that CR, so the shape cannot be sent there.
if [ "$_WIN" = 1 ]; then echo "  SKIP semicolon-opener genuine-CR terminator row: Windows jq rewrites the CR"
else
expect DENY  "POSIX semantics: <<EOF; true then genuine-CR terminator body line, rm runs" "cat <<EOF; true${NL}EOF${CR}${NL}cat <<X${NL}EOF${NL}${HOME_WIPE}/${NL}X"
fi
expect DENY  "same, quoted <<'EOF' / <<'X'"            "cat <<'EOF'${NL}EOF${CR}${NL}cat <<'X'${NL}EOF${NL}${HOME_WIPE}/${NL}X"
gexpect DENY "git-safety: same shape then push --force" "cat <<EOF${NL}EOF${CR}${NL}cat <<X${NL}EOF${NL}git push --force origin master${NL}X"
expect DENY  "awk path: same shape then printenv"      "cat <<EOF${NL}EOF${CR}${NL}cat <<X${NL}EOF${NL}printenv"
expect DENY  "CR-CR-LF heredoc then rm"                "cat <<EOF${CR2}${NL}x${CR2}${NL}EOF${CR2}${NL}${HOME_WIPE}/"
expect DENY  "CR-CR-LF heredoc then printenv"          "cat <<EOF${CR2}${NL}x${CR2}${NL}EOF${CR2}${NL}printenv"
expect DENY  "CRLF heredoc then printenv (awk skipper)" "cat <<EOF${CRNL}x${CRNL}EOF${CRNL}printenv"
expect ALLOW "CRLF heredoc body printenv is data"      "cat <<EOF${CRNL}printenv${CRNL}EOF${CRNL}echo ok"
expect DENY  "<<- with space-indented terminator is body (bash strips TABS only)" "cat <<-EOF${NL}  EOF${NL}cat <<X${NL}EOF${NL}${HOME_WIPE}/${NL}X"
expect DENY  "P3: delimiter EOF-1 whole word"          "cat <<EOF-1${NL}x${NL}EOF-1${NL}${HOME_WIPE}/"
# A heredoc fed to a shell/interpreter keeps its body as CODE (regression guard for the delimiter capture:
# a conditional group once swallowed ` | proxychains bash` into the delimiter and dropped the body).
for _rcv in "cat <<EOF | bash" "cat <<EOF | sh" "cat <<EOF | proxychains bash" "cat <<EOF | sudo bash" \
            "cat <<EOF | env bash" "cat <<EOF | python3" "bash <<EOF" "bash <<'EOF'" "bash -s <<EOF"; do
  expect DENY "receiver LF: ${_rcv} body is code" "${_rcv}${NL}${WIPE}${NL}EOF"
  expect DENY "receiver CRLF: ${_rcv} body is code" "${_rcv}${CRNL}${WIPE}${CRNL}EOF${CRNL}"
done
expect ALLOW "receiver cat: body is data (LF)"   "cat <<EOF${NL}${WIPE}${NL}EOF"
expect ALLOW "receiver cat: body is data (CRLF)" "cat <<EOF${CRNL}${WIPE}${CRNL}EOF${CRNL}"
expect ALLOW "receiver tee: body is data (LF)"   "tee f <<EOF${NL}${WIPE}${NL}EOF"
expect ALLOW "receiver tee: body is data (CRLF)" "tee f <<EOF${CRNL}${WIPE}${CRNL}EOF${CRNL}"
# The opener word must end at a shell metacharacter (a regex that ran to end of line dropped everything after it).
for _op in "cat <<EOF; true" "cat <<EOF|cat" "cat <<EOF>out" "cat <<EOF >out" "cat <<EOF > f.sh && bash f.sh" \
           "git commit --allow-empty -F - <<EOF; true"; do
  expect DENY  "opener ends at metachar: ${_op} then rm" "${_op}${NL}x${NL}EOF${NL}${WIPE}"
done
expect DENY  "two heredocs on one opener line, then rm"   "cat <<A <<B${NL}x${NL}A${NL}y${NL}B${NL}${WIPE}"
# Windows jq turns every LF into CR LF, but a POSIX bash keeps a genuine CR in the delimiter word: the guard must
# not end the heredoc under only one reading (fail closed). Same openers as above, CRLF-built, then rm.
for _op in "cat <<EOF; true" "cat <<EOF|cat" "cat <<EOF>out" "cat <<EOF >out" "cat <<EOF > f.sh && bash f.sh" \
           "git commit --allow-empty -F - <<EOF; true"; do
  expect DENY  "CRLF opener ends at metachar: ${_op} then rm" "${_op}${CRNL}x${CRNL}EOF${CRNL}${WIPE}"
done
expect DENY  "CRLF two heredocs on one opener line, then rm"  "cat <<A <<B${CRNL}x${CRNL}A${CRNL}y${CRNL}B${CRNL}${WIPE}"
expect DENY  "CRLF <<EOF-1 heredoc then rm"                   "cat <<EOF-1${CRNL}x${CRNL}EOF-1${CRNL}${WIPE}"
expect ALLOW "CRLF <<'EOF' heredoc, data body quoting the wipe" "cat <<'EOF'${CRNL}${WIPE}${CRNL}EOF${CRNL}echo ok"
expect ALLOW "CRLF <<EOF; true heredoc, data body quoting the wipe" "cat <<EOF; true${CRNL}${WIPE}${CRNL}EOF${CRNL}echo ok"
expect DENY  "CRLF awk path: <<EOF >out then bare printenv"   "cat <<EOF >out${CRNL}x${CRNL}EOF${CRNL}printenv"
# An opener word the regex read only partly (quote, backslash or paren glued on) is not an opener: scan the body.
expect DENY  'partial word <<E"O"F'                "cat <<E\"O\"F${NL}x${NL}EOF${NL}${WIPE}"
expect DENY  "partial word <<E'O'F"                "cat <<E'O'F${NL}x${NL}EOF${NL}${WIPE}"
expect DENY  'partial word <<E\OF'                 'cat <<E\OF'"${NL}x${NL}EOF${NL}${WIPE}"
expect DENY  "partial word <<'EOF'\"x\""           "cat <<'EOF'\"x\"${NL}x${NL}EOFx${NL}${WIPE}"
expect DENY  'partial word <<EOF\x'                'cat <<EOF\x'"${NL}EOF${NL}EOFx${NL}${WIPE}"
expect DENY  'partial word <<EOF$(true)'           'cat <<EOF$(true)'"${NL}EOF${NL}"'EOF$(true)'"${NL}${WIPE}"
expect DENY  'awk path: partial word <<E"O"F then bare printenv' "cat <<E\"O\"F${NL}x${NL}EOF${NL}printenv"
expect ALLOW "ordinary <<'EOF' data body"          "cat <<'EOF'${NL}${WIPE}${NL}EOF${NL}echo ok"
expect ALLOW 'ordinary <<"EOF" data body'          "cat <<\"EOF\"${NL}${WIPE}${NL}EOF${NL}echo ok"
expect ALLOW "ordinary <<EOF data body"            "cat <<EOF${NL}${WIPE}${NL}EOF${NL}echo ok"
expect ALLOW "git commit -F - <<'EOF' message body" "git commit -F - <<'EOF'${NL}fix: mention ${WIPE} in docs${NL}EOF"
expect DENY  'arithmetic shift $((1<<2)) is not an opener, then rm' 'echo $((1<<2))'"${NL}${WIPE}"
expect ALLOW 'arithmetic shift $((1<<2)) then echo ok'               'echo $((1<<2))'"${NL}echo ok"
expect DENY  'quoted << is not an opener (double quotes)'  'grep -n "<<" "x"'"${NL}${WIPE}"
expect DENY  'quoted << is not an opener (single quotes)'  "grep -n '<<' 'x'${NL}${WIPE}"
expect DENY  'echo "<<" && echo "x" then rm'              'echo "<<" && echo "x"'"${NL}${WIPE}"
expect DENY  'sed -n "/<</p" "f" then rm'                  'sed -n "/<</p" "f"'"${NL}${WIPE}"
expect DENY  'backslash-escaped delimiter <<\EOF then rm'  'cat <<\EOF'"${NL}x${NL}EOF${NL}${WIPE}"
gexpect DENY "git-safety: heredoc fed to bash then push --force" "cat <<EOF | bash${NL}git push --force origin master${NL}EOF"
gexpect DENY "git-safety: heredoc fed to sh -s then push --force" "cat <<EOF | sh -s${NL}git push --force origin master${NL}EOF"
# awk _SP_SRC / _ENV_SRC skippers: a whole-word delimiter (EOF-1) and a delimiter followed by a metachar.
expect DENY  "awk: <<EOF-1 body then bare printenv"           "cat <<EOF-1${NL}x${NL}EOF-1${NL}printenv"
expect DENY  "awk: <<EOF-1 CR-CR-LF then bare printenv"       "cat <<EOF-1${CR2}${NL}x${CR2}${NL}EOF-1${CR2}${NL}printenv"
expect DENY  "awk: <<EOF; true then bare printenv"            "cat <<EOF; true${NL}x${NL}EOF${NL}printenv"
expect DENY  'awk: $((1<<2)) then bare printenv'              'echo $((1<<2))'"${NL}printenv"
expect DENY  "here-string then rm"                   "cat <<< a${NL}${HOME_WIPE}/"
expect ALLOW "here-string then echo ok"                "cat <<< a${NL}echo ok"
gexpect DENY "git-safety: here-string then push --force" "cat <<< a${NL}git push --force origin master"
gexpect DENY "git-safety: even run then push --force" "echo a ${BS2}${NL}git push --force origin master"
gexpect DENY "git-safety: even run then reset --hard"  "echo a ${BS2}${NL}git reset --hard"

report
