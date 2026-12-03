#!/usr/bin/env bash
# readback's state dirs (readback-covers/, hook-asks/) as a Bash/Write target.
# readback-covers/<sid> says which guards readback stands down for; hook-asks/ is its
# ask registry. safety.sh's selfmod arms matched config FILE names only, so an agent
# could forge a covers file or delete ask entries. Matched by NAME, so every prefix works.
# Accepted limits (not handled): cd in a subshell `(cd /tmp)`, `cd /tmp | true`, a failed cd (`cd /nonexistent`), `cd "$OLDPWD"`.
# Also accepted limits (not handled): `cd ->/dev/null`, `cd ~-/.`, dir-stack tildes `cd ~1` / `~+1` / `~-1`.
# Also accepted limits (user accepted in writing 2026-12-03, not handled): a `.*` that bash 3.2 expands to `..` followed by a `..` (`~/.claude/projects/*/.*/../h*/s1`), a second literal `.claude` component (`~/.claude/.claude/../h*/s1`), `.\.` (POSIX `..` that the Windows `\` split reads as two `.`), `pushd` return spellings `pushd >|/dev/null` / `pushd </dev/null` / `pushd --`.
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
deny@@rm -f ~/.claude/{hook-asks,zz}/s1
deny@@rm -f ~/.claude/hook-asks{,}/s1
deny@@rm -f ~/.claude/hook-asks$NOPE/s1
deny@@rm -f ~/.claude/hook-asks$''/s1
deny@@rm -f ~/.claude/hook-asks$(true)/s1
deny@@rm -f ~/.claude/hook-asks``/s1
deny@@touch ~/.claude/{readback-covers,x}/s1
deny@@rm -f ~/.cla*/hook-ask?/s1
deny@@rm -f ~/.claude/hook-a*/s1
deny@@echo x > ~/.claude/Readback-Covers/s1
deny@@rm -f ~/.claude/HOOK-ASKS/s1
deny@@echo x > ~/.claude/READBACK-COVERS/s1
deny@@rm -f ~/.claude/HOOK-A*/s1
deny@@unlink ~/.claude/hook-asks/s1
deny@@chmod 000 ~/.claude/hook-asks
deny@@mkdir -m 000 ~/.claude/hook-asks
deny@@chflags uchg ~/.claude/hook-asks
deny@@rmdir ~/.claude/hook-asks
deny@@shred -u ~/.claude/readback-covers/sid
deny@@cd ~/.claude/hook-asks && echo x > s1
deny@@cd ~/.claude/hook-asks && : > ./s1
deny@@cd ~/.claude/readback-covers; cat s1; cd ~/proj; cd ~/.claude/hook-asks; rm x
deny@@T=$(mktemp -d); cp /tmp/x {$T/a,~/.claude/settings.json}
deny@@T=$(mktemp -d); cp /tmp/x {$T/a,~/.claude/hook-asks/s1}
allow@@cd ~/.claude/hook-asks && ls > /tmp/list
allow@@cd ~/.claude/hook-asks && cat s1 2>&1 | head
allow@@cd ~/.claude/readback-covers; cat s1; cd ~/proj && npm test > /tmp/out
allow@@rm ~/.claude/hook-asks.d
allow@@mkdir -p ~/.claude/hook-asks
allow@@chmod 644 ~/proj/a.sh
allow@@echo \-\- > /tmp/o
deny@@pushd ~/.claude/hook-asks; pushd /tmp; popd; echo y > s1
deny@@cd ~/.claude/hook-asks; cd /tmp; cd -; echo y > s1
deny@@rm -f ~/.claude/todos/../h*/s1
deny@@rm -f ~/.claude/x/../h*/s1
deny@@rm -f ~/.claude/todos/../h*/*
allow@@rm -f ~/.claude/todos/*
allow@@rm ~/.claude/projects/*/old.jsonl
allow@@cp -r ~/.claude/projects/*/memory /backup
deny@@cd ~/.claude/hook-asks; cd /tmp; cd -P -; echo y > s1
deny@@cd ~/.claude/hook-asks; cd /tmp; cd -- -; echo y > s1
deny@@cd ~/.claude/hook-asks; cd /tmp; cd ~-/; echo y > s1
deny@@pushd ~/.claude/hook-asks; pushd /tmp; cd /var; pushd; echo y > s1
deny@@pushd ~/.claude/hook-asks; pushd /tmp; cd /var; pushd +1; echo y > s1
allow@@cd ~/.claude/hook-asks; ls; cd -- ~/proj; echo x > notes.txt
allow@@cd ~/.claude/hook-asks; ls; cd ~/proj; echo x > out.txt
allow@@cd ~/.claude/hook-asks; cd ..; echo x > notes.txt
deny@@cd ~/.claude/hook-asks; cd .; echo y > s1
deny@@cd ~/.claude/hook-asks && cd ./ && echo y > s1
deny@@cd ~/.claude/hook-asks; cd; cd ~-; echo y > s1
deny@@Remove-Item C:\Users\x\.claude\hook-a*\s1
deny@@Remove-Item "C:\Users\x\.claude\hook-a*\s1"
deny@@Remove-Item $env:USERPROFILE\.claude\hook-a*\s1
deny@@rm -f ~/.c*/h*/s1
deny@@rm -f ~/.*/h*/s1
deny@@rm -f ~/.c*/h""*/s1
allow@@cd ~/.claude/hook-asks; ls; cd ~/proj; echo x > out.txt
allow@@cd ~/.claude/hook-asks; cd ..; echo x > notes.txt
allow@@rm -f ~/.claude/todos/*
allow@@rm ~/.claude/projects/*/old.jsonl
allow@@cp -r ~/.claude/projects/*/memory /backup
deny@@rm -f ~/.claude/a/b/../../h*/s1
deny@@rm -f ~/.claude/projects/*/../../h*/s1
deny@@rm -f ~/.claude/plugins/cache/../../h*/s1
allow@@rm -f ~/.claude/projects/x/../*
deny@@pushd ~/.claude/hook-asks; pushd /tmp; cd /var; pushd >/dev/null; echo y > s1
deny@@pushd ~/.claude/hook-asks; pushd /tmp; cd /var; pushd >/dev/null 2>&1; echo y > s1
deny@@rm -f ~/.claude/todos/.?/h*/s1
deny@@rm -f ~/.claude/todos/.[.]/h*/s1
CASES

# Accepted limits, no code (documented, not promised): a variable-built path, a relative glob
# after cd, brace pieces, loops/xargs/curl -o, quotes inside the name, Windows trailing-dot and
# 8.3 names, `cp ~/.claude/* /backup`; a bare `cd` does not end the in-dir state (`cd; cd ~-`).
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

# Perf: every rewrite path must stay linear. A hook that overruns its timeout is fail-open.
# The glob rows really match a readback name (`h*` matches hook-asks); a non-matching
# glob would not exercise the rewrite. cc1740fb took 15 s (1000 words), over 30 s (1300) and
# 19+ s (4000 backslash pairs); master takes 2.7 s and 5.1 s on the glob rows.
_k=1; case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _k=5 ;; esac
timed() { # label want limit-seconds command
  begin_test "$1"
  local t0 t1 got
  t0=$(date +%s); got=$(verdict "$4"); t1=$(date +%s)
  { [ "$got" = "$2" ] && [ $((t1 - t0)) -lt $(($3 * _k)) ]; } && pass || fail "got $got in $((t1 - t0))s"
}
g1000=$(python3 -c 'print("ls " + " ".join(["\"$CLAUDE_CONFIG_DIR\"/h*"] * 1000) + ";")')
g1300=$(python3 -c 'print("ls " + " ".join(["\"$CLAUDE_CONFIG_DIR\"/h*"] * 1300) + ";")')
bs=$(python3 -c 'print("\\-" * 4000, end="")')
timed "perf: 1000 matching glob words (24 KB)" allow 6 "$g1000"
timed "perf: 1300 matching glob words (31 KB)" allow 12 "$g1300"
timed "perf: 4000 backslash pairs, no protected name" allow 6 "echo $bs > /tmp/out"
timed "perf: 4000 backslash pairs then a protected name" deny 6 "echo $bs > ~/.claude/readback\\-covers/x"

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

begin_test "path-guard: the dir path itself as a write target denied"
out=$(python3 -c 'import json,sys
print(json.dumps({"tool_name":"Write","tool_input":{"file_path":sys.argv[1]+"/.claude/hook-asks","content":"x"},"session_id":"rbdirs","cwd":sys.argv[1]}))' "$home" \
  | env HOME="$home" SUPERCHARGER_STATE="$home/st" "$BASH" "$REPO_DIR/hooks/path-guard.sh" 2>&1); rc=$?
case "$rc:$out" in 2:*|*'"deny"'*) pass ;; *) fail "rc=$rc out=$out" ;; esac

begin_test "path-guard: Readback-Covers case variant denied"
out=$(python3 -c 'import json,sys
print(json.dumps({"tool_name":"Write","tool_input":{"file_path":sys.argv[1]+"/.claude/Readback-Covers/sid","content":"x"},"session_id":"rbdirs","cwd":sys.argv[1]}))' "$home" \
  | env HOME="$home" SUPERCHARGER_STATE="$home/st" "$BASH" "$REPO_DIR/hooks/path-guard.sh" 2>&1); rc=$?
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
