#!/usr/bin/env bash
# readback's state dirs (readback-covers/, hook-asks/) as a Bash/Write target.
# readback-covers/<sid> says which guards readback stands down for; hook-asks/ is its
# ask registry. safety.sh's selfmod arms matched config FILE names only, so an agent
# could forge a covers file or delete ask entries. Matched by NAME, so every prefix works.
# safety.sh: only safety.sh's verdict is asserted (harness-tamper may still ask on its own).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== readback dirs selfmod ==="

verdict() { # command -> deny | ask | allow (safety.sh)
  local st out rc
  st=$(mktemp -d); mkdir -p "$st/scope" "$st/home"
  out=$(CMD="$1" python3 -c 'import json, os
print(json.dumps({"tool_name": "Bash", "tool_input": {"command": os.environ["CMD"]}, "session_id": "rbdirs", "cwd": "/tmp"}))' \
    | env HOME="$st/home" SUPERCHARGER_STATE="$st" "$BASH" "$REPO_DIR/hooks/safety.sh" 2>&1); rc=$?
  rm -rf "$st"
  case "$rc:$out" in 2:*|*'"deny"'*) echo deny ;; *'"ask"'*) echo ask ;; *) echo allow ;; esac
}

# one case per line: want@@command
while IFS= read -r line; do
  [ -z "$line" ] && continue
  want="${line%%@@*}"; cmd="${line#*@@}"
  begin_test "$want: $cmd"
  got=$(verdict "$cmd")
  [ "$got" = "$want" ] && pass || fail "got $got"
done <<'CASES'
deny@@echo x > ~/.claude/readback-covers/sid
deny@@echo x >> ~/.claude/readback-covers/sid
deny@@echo x >| ~/.claude/readback-covers/sid
deny@@echo x 2> ~/.claude/hook-asks/a
deny@@echo x | tee ~/.claude/hook-asks/a
deny@@cp /tmp/f ~/.claude/readback-covers/sid
deny@@mv /tmp/f ~/.claude/hook-asks/a
deny@@install -m 644 /tmp/f ~/.claude/readback-covers/sid
deny@@ln -s /tmp/f ~/.claude/readback-covers/sid
deny@@touch ~/.claude/readback-covers/sid
deny@@dd if=/dev/zero of=~/.claude/readback-covers/sid
deny@@sed -i s/a/b/ ~/.claude/hook-asks/a
deny@@perl -pi -e 's/a/b/' ~/.claude/hook-asks/a
deny@@python3 -c "open('/Users/x/.claude/readback-covers/sid','w').write('x')"
deny@@python3 -c "import os; os.remove('/Users/x/.claude/hook-asks/a')"
deny@@node -e "require('fs').writeFileSync('/Users/x/.claude/readback-covers/sid','x')"
deny@@echo x > "$HOME/.claude/readback-covers/sid"
deny@@echo x > $HOME/.claude/hook-asks/a
deny@@echo x > /Users/x/.claude/readback-covers/sid
deny@@echo x > "$HOME"/.claude/"readback-covers"/sid
deny@@echo x > '/Users/x/.claude/readback-covers'/sid
deny@@echo x > ~/.claude//readback-covers/sid
deny@@echo x > ~/.claude/./readback-covers/sid
deny@@echo x > ~/.claude/x/../readback-covers/sid
deny@@echo x > readback\-covers/sid
deny@@echo x > ~/.claude/readback-c\overs/sid
deny@@cd ~/.claude && echo x > readback-covers/sid
deny@@cd ~/.claude/hook-asks && rm -f *
deny@@cd ~/.claude/hook-asks; rm -f a b
deny@@pushd ~/.claude/readback-covers >/dev/null && echo x > sid
deny@@cd ~/.claude/readback-covers && touch sid
deny@@rm ~/.claude/readback*/sid
deny@@echo x > ~/.claude/readback*/sid
deny@@rm -f ~/.claude/hook-a*/*
deny@@rm -f ~/.claude/hook-asks/*
deny@@rm -rf ~/.claude/hook-asks
deny@@rm -f "${CLAUDE_CONFIG_DIR}"/hook-a*/*
deny@@rm -f $CLAUDE_CONFIG_DIR/hook-asks/*
deny@@rm -f $CLAUDE_CONFIG_DIR/readback-covers/sid
deny@@rm -f "$CLAUDE_CONFIG_DIR/readback-covers/sid"
deny@@echo x > C:\Users\x\.claude\readback-covers\sid
deny@@Remove-Item C:\Users\x\.claude\hook-asks\a
deny@@Set-Content C:\Users\x\.claude\readback-covers\sid x
deny@@Out-File -FilePath C:\Users\x\.claude\readback-covers\sid
deny@@cp /tmp/f ~/.claude/readback-covers/ && echo ok
deny@@cp ~/.claude/readback-covers/sid /tmp/x
allow@@cat ~/.claude/readback-covers/sid
allow@@ls ~/.claude/hook-asks
allow@@ls ~/.claude/hook-asks/
allow@@grep -r foo ~/.claude/readback-covers
allow@@ls ~/.claude/readback-covers > /tmp/l
allow@@cat ~/.claude/hook-asks/* 2>/dev/null
allow@@python3 -c "print(open('/Users/x/.claude/readback-covers/sid').read())"
allow@@cd ~/.claude/readback-covers && ls
allow@@cd ~/.claude/hook-asks && cat a 2>/dev/null
allow@@rm ~/.claude/*.bak
allow@@rm ~/.claude/readback-covers.md
allow@@echo x > docs/hook-asks.md
allow@@echo x > notes-readback-covers.txt
allow@@T=$(mktemp -d); mkdir -p "$T/hook-asks"; echo x > "$T/hook-asks/S"
allow@@T=$(mktemp -d); mkdir -p "$T/readback-covers"; echo x > "$T/readback-covers/sid"
allow@@git commit -m "docs: rm readback-covers and hook-asks entries"
allow@@bash ~/.claude/supercharger/tools/sc-toggle.sh off
allow@@D=~/.claude/readback-covers; echo x > $D/sid
allow@@cd ~/.claude && rm -f hook-a*/*
CASES

# The last two allow rows are ACCEPTED LIMITS (a path built from a variable, and a
# relative glob after cd), the same class as the concatenation note in safety.sh;
# they document the ceiling, they are not a promise. The cp-OUT row above
# (`cp ~/.claude/readback-covers/sid /tmp/x` = deny) is a KNOWN FALSE POSITIVE,
# like settings.json today.

begin_test "deny: newline-separated cd then relative write"
got=$(verdict $'cd ~/.claude/readback-covers\necho x > sid')
[ "$got" = deny ] && pass || fail "got $got"

begin_test "deny: CRLF line ending after a write"
got=$(verdict $'echo x > ~/.claude/readback-covers/sid\r\n')
[ "$got" = deny ] && pass || fail "got $got"

begin_test "deny: heredoc into a covers file"
got=$(verdict $'cat > ~/.claude/readback-covers/sid <<EOF\nx\nEOF')
[ "$got" = deny ] && pass || fail "got $got"

begin_test "deny: glob under a quoted \$CLAUDE_CONFIG_DIR (quoted word, glob outside quotes)"
got=$(verdict 'rm -f "${CLAUDE_CONFIG_DIR}"/hook-a*/*')
[ "$got" = deny ] && pass || fail "got $got"

# Perf: the glob rewrite must stay linear (a regex loop over _sb_split took 138 s on bash 3.2).
begin_test "800-glob command (just under the 32768 work cap) stays fast and allowed"
big=$(python3 -c 'print(" ".join("ls ~/.claude/a*/b%d;" % i for i in range(800)))')
t0=$(date +%s)
got=$(verdict "$big")
t1=$(date +%s)
{ [ "$got" = allow ] && [ $((t1 - t0)) -lt 20 ]; } && pass || fail "got $got in $((t1 - t0))s"

# --- path-guard (Write/Edit channel) ---
begin_test "path-guard: Write to \$HOME/.claude/readback-covers/sid with project=\$HOME denied"
home=$(mktemp -d); home=$(cd "$home" && pwd -P); mkdir -p "$home/.claude/readback-covers"
out=$(python3 -c 'import json,sys
print(json.dumps({"tool_name":"Write","tool_input":{"file_path":sys.argv[1]+"/.claude/readback-covers/sid","content":"x"},"session_id":"rbdirs","cwd":sys.argv[1]}))' "$home" \
  | env HOME="$home" SUPERCHARGER_STATE="$home/st" "$BASH" "$REPO_DIR/hooks/path-guard.sh" 2>&1); rc=$?
case "$rc:$out" in 2:*|*'"deny"'*) pass ;; *) fail "rc=$rc out=$out" ;; esac

begin_test "path-guard: hook-asks entry under CLAUDE_CONFIG_DIR denied"
mkdir -p "$home/cfg/hook-asks"
out=$(python3 -c 'import json,sys
print(json.dumps({"tool_name":"Edit","tool_input":{"file_path":sys.argv[1]+"/cfg/hook-asks/a","old_string":"a","new_string":"b"},"session_id":"rbdirs","cwd":sys.argv[1]}))' "$home" \
  | env HOME="$home" SUPERCHARGER_STATE="$home/st" CLAUDE_CONFIG_DIR="$home/cfg" "$BASH" "$REPO_DIR/hooks/path-guard.sh" 2>&1); rc=$?
case "$rc:$out" in 2:*|*'"deny"'*) pass ;; *) fail "rc=$rc out=$out" ;; esac

begin_test "path-guard: readback-covers.md and docs/hook-asks.md are plain files, allowed"
mkdir -p "$home/proj/docs"
out=$(python3 -c 'import json,sys
print(json.dumps({"tool_name":"Write","tool_input":{"file_path":sys.argv[1]+"/proj/readback-covers.md","content":"x"},"session_id":"rbdirs","cwd":sys.argv[1]+"/proj"}))' "$home" \
  | env HOME="$home" SUPERCHARGER_STATE="$home/st" "$BASH" "$REPO_DIR/hooks/path-guard.sh" 2>&1); rc=$?
out2=$(python3 -c 'import json,sys
print(json.dumps({"tool_name":"Write","tool_input":{"file_path":sys.argv[1]+"/proj/docs/hook-asks.md","content":"x"},"session_id":"rbdirs","cwd":sys.argv[1]+"/proj"}))' "$home" \
  | env HOME="$home" SUPERCHARGER_STATE="$home/st" "$BASH" "$REPO_DIR/hooks/path-guard.sh" 2>&1); rc2=$?
{ [ "$rc" -ne 2 ] && [ "$rc2" -ne 2 ] && [[ "$out$out2" != *'"deny"'* ]]; } && pass || fail "rc=$rc rc2=$rc2 out=$out $out2"
rm -rf "$home"

report
