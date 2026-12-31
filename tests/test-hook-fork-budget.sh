#!/usr/bin/env bash
# Hooks must not reintroduce avoidable forks on the hot path (v2.26.35)
#
# 18 blocking hooks fire on every Bash tool call, so a fork added to one hook is
# paid ~18 times per tool call and hundreds of times per session. Measured on an
# M-series mac:
#
#   bash process start   3.2 ms   <- irreducible, one process per hook
#   /bin/cat             2.2 ms
#   grep                 2.4 ms
#   jq                   3.0 ms
#   python3             20.6 ms   <- never on a common path
#
# `_INPUT=$(cat)` forked /bin/cat in 115 hooks. Removing it took the PreToolUse
# chain from 130ms to 93ms per Bash call. These assertions keep it gone: the
# saving is invisible day to day, so nothing else would catch its return.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== Hook Fork Budget Tests ==="

begin_test "no hook reads stdin with \$(cat) — that is a fork per hook per call"
OFFENDERS=$(grep -lE '^[A-Za-z_][A-Za-z0-9_]*=\$\(cat\)$' "$REPO_DIR"/hooks/*.sh 2>/dev/null | xargs -n1 basename 2>/dev/null || true)
[ -z "$OFFENDERS" ] && pass || fail "forking cat to read stdin: $(printf '%s' "$OFFENDERS" | tr '\n' ' ')"

begin_test "the fork-free read is the one actually in use"
# The read gained a `-t` bound in v2.27.10 (see test-async-safety.sh) — the
# variable no longer follows the flags, so match the two halves separately.
#
# v4.0.28: gates read through sc_read_input in hooks/lib-stdin.sh, so the
# builtin moved out of safety.sh. The property under test is "the builtin, not
# a fork" — assert THAT, wherever it lives, rather than pinning a line to a
# file. A location-pinned assertion fails on a refactor that preserves exactly
# what it exists to protect, and tempts you to weaken it.
_FB_READER="$REPO_DIR/hooks/safety.sh"
grep -q 'sc_read_input' "$REPO_DIR/hooks/safety.sh" && _FB_READER="$REPO_DIR/hooks/lib-stdin.sh"
grep -q "IFS= read -r -d ''" "$_FB_READER" \
  && grep -q "read -r -d '' .*-t" "$_FB_READER" && pass \
  || fail "safety.sh no longer reaches a builtin read (checked $(basename "$_FB_READER"))"

# The read must stay byte-identical to $(cat), including trailing-newline
# handling — several hooks do exact substring matching on the raw payload.
begin_test "the builtin read reproduces \$(cat) trailing-newline behaviour"
TD=$(mktemp -d)
printf 'A=$(cat)\nprintf "%%s" "${#A}"\n' > "$TD/a.sh"
{
  printf "IFS= read -r -d '' A || true\n"
  printf 'A="${A%%"${A##*[!$'"'"'\\n'"'"']}"}"\n'
  printf 'printf "%%s" "${#A}"\n'
} > "$TD/b.sh"
IN=$'{"x":1}\n\n\n'
CAT_LEN=$(printf '%s' "$IN" | bash "$TD/a.sh")
RD_LEN=$(printf '%s' "$IN" | bash "$TD/b.sh")
[ "$CAT_LEN" = "$RD_LEN" ] && pass || fail "cat=$CAT_LEN read=$RD_LEN — payload bytes differ"
rm -rf "$TD"

# python3 costs ~20ms to start — 7x any other fork. It is fine as a FALLBACK
# (jq failed) or on a block path (already exiting), but never unconditionally on
# a hook that fires for every command.
begin_test "no hot-path hook forks python3 unconditionally at top level"
BAD=""
for h in safety.sh git-safety.sh path-guard.sh harness-tamper-guard.sh; do
  f="$REPO_DIR/hooks/$h"
  [ -f "$f" ] || continue
  # Top level = column 0, not indented inside an if/case/function body, and not
  # part of an `||` fallback chain.
  if grep -nE '^[A-Za-z_][A-Za-z0-9_]*=\$\(printf[^|]*\| *python3' "$f" | grep -qv '||'; then
    BAD="$BAD $h"
  fi
done
[ -z "$BAD" ] && pass || fail "unconditional python3 fork in:$BAD"

begin_test "safety.sh keeps a fork-free clock on bash 5, and still stamps on 3.2"
grep -q "printf -v _sfx_ts '%(" "$REPO_DIR/hooks/safety.sh" \
  && grep -q "date '+%Y-%m-%dT%H:%M:%SZ'" "$REPO_DIR/hooks/safety.sh" && pass \
  || fail "the trace timestamp lost either its fork-free path or its bash 3.2 fallback"

begin_test "the forensic trace still records a timestamp"
TD=$(mktemp -d); mkdir -p "$TD/scope"
printf '{"tool_name":"Bash","cwd":"/tmp/p","tool_input":{"command":"grep -rn foo src/"}}' \
  | SUPERCHARGER_STATE="$TD" bash "$REPO_DIR/hooks/safety.sh" >/dev/null 2>&1
grep -qE '^\[[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\] cwd=' "$TD/scope/.safety-trace.log" \
  && pass || fail "trace line lost its timestamp: $(head -1 "$TD/scope/.safety-trace.log" 2>/dev/null)"
rm -rf "$TD"

# prompt-secret-guard partitions the pattern list and runs two greps. That work
# must sit behind a single combined grep — before v2.26.35 it ran on every
# prompt, including the vast majority with nothing secret-shaped in them, and
# cost +6.6ms per prompt (a 50% regression introduced in 2.26.29).
begin_test "prompt-secret-guard pre-filters before partitioning the pattern list"
awk '/COMBINED_PATTERN=/{seen=1} /_psg_has "\$COMBINED_PATTERN"/{if(seen) hit=1} /BLOCK_LIST=\(\)/{if(!hit) bad=1} END{exit bad?1:0}' \
  "$REPO_DIR/hooks/prompt-secret-guard.sh" && pass \
  || fail "the partition loop runs before the combined-pattern pre-filter"

# auto-compact is registered on PostToolUse with NO matcher, so it fires on every
# tool call — but the percentage it reads only rides along on payloads carrying a
# context_window. Before v2.27.26 it forked jq (session id) AND python3 (the
# percentage) on every call, then read an empty value and exited two lines later:
# +35ms on the hottest event in the system to learn there was nothing to do.
# Asserted by BEHAVIOUR through a PATH shim, not by grepping for the guard — a
# grep passes just as happily when the guard has been moved below the forks.
begin_test "auto-compact reads no percentage without forking when the payload has none"
SHIM=$(mktemp -d); FORKLOG="$SHIM/calls.log"
for _t in python3 jq; do
  _real=$(command -v "$_t" 2>/dev/null || true)
  [ -n "$_real" ] || continue
  printf '#!/bin/bash\necho %s >> "%s"\nexec %s "$@"\n' "$_t" "$FORKLOG" "$_real" > "$SHIM/$_t"
  chmod +x "$SHIM/$_t"
done
TD=$(mktemp -d); mkdir -p "$TD/scope"; : > "$FORKLOG"
printf '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"x"}}' \
  | PATH="$SHIM:$PATH" SUPERCHARGER_STATE="$TD" bash "$REPO_DIR/hooks/auto-compact.sh" >/dev/null 2>&1
FORKS=$(wc -l < "$FORKLOG" | tr -d ' ')
[ "$FORKS" -eq 0 ] && pass || fail "auto-compact forked $FORKS time(s) on a payload with no context_window"

# The other half of the contract: the bail-out must not swallow the real case.
begin_test "auto-compact still advises when the payload does carry a percentage"
: > "$FORKLOG"
OUT=$(printf '{"session_id":"s1","tool_name":"Bash","context_window":{"used_percentage":85}}' \
  | PATH="$SHIM:$PATH" SUPERCHARGER_STATE="$TD" bash "$REPO_DIR/hooks/auto-compact.sh" 2>/dev/null || true)
case "$OUT" in *systemMessage*compact*) pass ;; *) fail "no compact advice at 85%: $OUT" ;; esac
rm -rf "$SHIM" "$TD"

# tool-history-tracker cannot be pre-gated — confidence-gate needs every call
# recorded — so its python fork was paid on EVERY PostToolUse, for every tool:
# 42ms against a 2ms floor, the most expensive hook on the chain. v2.27.27 added
# a fork-free path for the success case and left python as the authority for
# anything failure-shaped. Both halves are asserted, because either one silently
# ceasing to hold is a real defect: no fast path means the cost is back, and a
# fast path that swallows failures would feed confidence-gate a clean history
# forever and quietly disable it.
begin_test "tool-history-tracker records an ordinary success without forking python"
SHIM=$(mktemp -d); FORKLOG="$SHIM/calls.log"
for _t in python3 jq; do
  _real=$(command -v "$_t" 2>/dev/null || true)
  [ -n "$_real" ] || continue
  printf '#!/bin/bash\necho %s >> "%s"\nexec %s "$@"\n' "$_t" "$FORKLOG" "$_real" > "$SHIM/$_t"
  chmod +x "$SHIM/$_t"
done
TD=$(mktemp -d); mkdir -p "$TD/scope"; : > "$FORKLOG"
printf '{"session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"a","stderr":"","interrupted":false}}' \
  | PATH="$SHIM:$PATH" SUPERCHARGER_STATE="$TD" bash "$REPO_DIR/hooks/tool-history-tracker.sh" >/dev/null 2>&1
FORKS=$(grep -c python3 "$FORKLOG" 2>/dev/null | tr -d ' '); FORKS=${FORKS:-0}
ENTRY=$(cat "$TD/scope/.tool-history-s1" 2>/dev/null || true)
case "$FORKS:$ENTRY" in
  0:*'"session_id": "s1"'*'"tool": "Bash"'*'"success": true'*) pass ;;
  *) fail "forks=$FORKS entry=$ENTRY" ;;
esac

# The entry format is a CONTRACT, not a detail: confidence-gate substring-matches
# the literal '"success": false', so json.dumps spacing has to be reproduced.
begin_test "a failure still routes through python and is recorded as success:false"
: > "$FORKLOG"
printf '{"session_id":"s1","tool_name":"Bash","tool_response":{"stderr":"bash: x: command not found"}}' \
  | PATH="$SHIM:$PATH" SUPERCHARGER_STATE="$TD" bash "$REPO_DIR/hooks/tool-history-tracker.sh" >/dev/null 2>&1
LAST=$(tail -1 "$TD/scope/.tool-history-s1" 2>/dev/null || true)
case "$LAST" in
  *'"success": false'*) pass ;;
  *) fail "failure not recorded as success:false: $LAST" ;;
esac

begin_test "an interrupted call is recorded as a failure too"
printf '{"session_id":"s1","tool_name":"Bash","tool_response":{"interrupted":true}}' \
  | PATH="$SHIM:$PATH" SUPERCHARGER_STATE="$TD" bash "$REPO_DIR/hooks/tool-history-tracker.sh" >/dev/null 2>&1
LAST=$(tail -1 "$TD/scope/.tool-history-s1" 2>/dev/null || true)
case "$LAST" in
  *'"success": false'*) pass ;;
  *) fail "interrupted not recorded as a failure: $LAST" ;;
esac
rm -rf "$SHIM" "$TD"

# bash-output-compactor's @tsv extraction carried a 4th field holding the ENTIRE
# stdout, which no line ever read — @tsv escapes newlines, so it was unusable as
# output anyway and the raw stdout is re-extracted separately. Every byte of a
# long test run was therefore escaped by jq, copied into a shell variable, and
# piped through three awk forks that only wanted fields 1 to 3. Cost scaled with
# output size: 1.10x on 80 lines, 1.35x on 3000 (158ms to 117ms).
begin_test "bash-output-compactor splits its fields without forking awk"
SHIM=$(mktemp -d); FORKLOG="$SHIM/calls.log"
for _t in awk; do
  _real=$(command -v "$_t" 2>/dev/null || true)
  [ -n "$_real" ] || continue
  printf '#!/bin/bash\necho %s >> "%s"\nexec %s "$@"\n' "$_t" "$FORKLOG" "$_real" > "$SHIM/$_t"
  chmod +x "$SHIM/$_t"
done
TD=$(mktemp -d); mkdir -p "$TD/scope"; : > "$FORKLOG"
BOC_PAY=$(python3 -c "
import json,os
print(json.dumps({'session_id':'v1','cwd':os.getcwd(),'tool_name':'Bash',
 'tool_input':{'command':'git log --oneline'},
 'tool_response':{'stdout':'\n'.join('commit %d msg'%i for i in range(80))}}))")
BOC_OUT=$(printf '%s' "$BOC_PAY" | PATH="$SHIM:$PATH" SUPERCHARGER_STATE="$TD" \
  bash "$REPO_DIR/hooks/bash-output-compactor.sh" 2>/dev/null || true)
AWKF=$(grep -c awk "$FORKLOG" 2>/dev/null | tr -d ' '); AWKF=${AWKF:-0}
[ "$AWKF" -eq 0 ] && pass || fail "awk forked $AWKF time(s) to split a 3-field tsv"

# The other half: dropping the field must not stop the hook compacting.
begin_test "and still compacts a long git log"
case "$BOC_OUT" in
  *hookSpecificOutput*|*systemMessage*) pass ;;
  *) fail "no compaction emitted for an 80-line git log: $BOC_OUT" ;;
esac

# The unread field is the whole point — pin it so it cannot drift back in.
begin_test "the tsv extraction does not carry tool_response.stdout"
if grep -q 'tool_response.stdout // .tool_response.output // ""\] | @tsv' "$REPO_DIR/hooks/bash-output-compactor.sh"; then
  fail "the whole stdout is back in the @tsv field list"
else pass; fi
rm -rf "$SHIM" "$TD"

# git-safety.sh ran a sed pipeline for EVERY segment, so a long compound command
# outran the hook timeout and was denied. Counted in programs, not seconds: the
# count does not depend on load.
SHIM=$(mktemp -d); SEDLOG="$SHIM/calls.log"
_real=$(command -v sed)
# One line per start: W for the whole-command quote strip, S for any other sed.
cat > "$SHIM/sed" <<SHIMEOF
#!/bin/bash
k=S
[ "\$#" -eq 2 ] && [ "\$1" = -E ] && case "\$2" in 's/"[^"]*"//g; s/'*) k=W ;; esac
echo \$k >> "$SEDLOG"
exec "$_real" "\$@"
SHIMEOF
chmod +x "$SHIM/sed"
_gsf_run() {  # command -> sets GSF_RC, GSF_OUT, GSF_SED, GSF_WHOLE
  local st pay; st=$(mktemp -d); : > "$SEDLOG"
  pay=$(python3 -c 'import json,sys;print(json.dumps({"tool_name":"Bash","cwd":"/tmp","tool_input":{"command":sys.argv[1]}}))' "$1")
  GSF_OUT=$(printf '%s' "$pay" | PATH="$SHIM:$PATH" SUPERCHARGER_STATE="$st" SUPERCHARGER_NO_DEDUP=1 \
    bash "$REPO_DIR/hooks/git-safety.sh" 2>/dev/null); GSF_RC=$?
  GSF_SED=$(wc -l < "$SEDLOG" | tr -d ' ')
  GSF_WHOLE=$(grep -c W "$SEDLOG" | tr -d ' ')
  rm -rf "$st"
}
_gsf_lines() {  # n -> a checkout followed by n echo lines
  local i=0 c='git checkout main && '
  while [ "$i" -lt "$1" ]; do i=$((i+1)); c="${c}echo step $i"$'\n'; done
  printf '%s' "$c"
}

begin_test "git-safety starts at most 10 seds for 100 non-commit segments"
_gsf_run "$(_gsf_lines 100)"
GSF_100=$GSF_SED
case "$GSF_RC:$GSF_OUT" in
  0:*permissionDecision*) fail "not allowed: $GSF_OUT" ;;
  0:*) [ "$GSF_SED" -ge 1 ] && [ "$GSF_SED" -le 10 ] && pass || fail "$GSF_SED sed starts" ;;
  *) fail "rc=$GSF_RC" ;;
esac

begin_test "git-safety starts the same number of seds for 400 segments as for 100"
_gsf_run "$(_gsf_lines 400)"
case "$GSF_RC:$GSF_OUT" in
  0:*permissionDecision*) fail "not allowed: $GSF_OUT" ;;
  0:*) [ "$GSF_SED" = "$GSF_100" ] && pass || fail "400 lines: $GSF_SED, 100 lines: $GSF_100" ;;
  *) fail "rc=$GSF_RC" ;;
esac

begin_test "git-safety strips the whole command once, not once per git segment"
_gsf_run "git add a && git add b && git add c && git commit -m x"
[ "$GSF_RC" -eq 0 ] && [ "$GSF_WHOLE" -eq 1 ] && pass || fail "rc=$GSF_RC whole-command sed ran $GSF_WHOLE time(s)"
rm -rf "$SHIM"

report
