#!/usr/bin/env bash
# Autopilot must not approve a call the user's own permissions.ask/deny rules cover:
# not when the check itself fails (part A), and not for a rule shape Claude Code
# accepts but the check did not model (part B). "prompt" = normal prompt, "approve" = swallowed.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== autopilot vs the user's rules: failures and rule shapes ==="

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
BIN="$T/bin"              # goes on PATH, so it stays a POSIX path
T=$(native_path "$T")     # Claude Code on Windows sends C:/ paths, never /tmp/...
H="$T/h"; P="$T/p"; ST="$T/st"
mkdir -p "$H/.claude" "$P/.claude" "$P/sub" "$ST/scope" "$T/sp ace/.claude" "$T/bin"
echo $(( $(date +%s) + 3600 )) > "$ST/scope/.autopilot-until"
US="$H/.claude/settings.json"; PS="$P/.claude/settings.json"

ask() { jq -n --arg r "$1" '{permissions:{ask:[$r]}}' > "${2:-$US}"; }
clear_rules() { rm -f "$US" "$PS" "$P/.claude/settings.local.json" "$T/sp ace/.claude/settings.json"; }
# call TOOL INPUT-JSON [CWD] -> payload in $T/in
call() { printf '%s' "$2" | jq -c --arg t "$1" --arg d "${3:-$P}" '{tool_name:$t,session_id:"s1",cwd:$d,tool_input:.}' > "$T/in"; }
bcall() { printf '%s' "$1" | jq -Rsc --arg d "${2:-$P}" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"; }
verdict() {  # [PATH-PREFIX] [PROJECT-DIR]
  env -u CLAUDE_CONFIG_DIR -u CLAUDE_PLUGIN_DATA HOME="$H" USERPROFILE="$H" SUPERCHARGER_STATE="$ST" PATH="${1:-}$PATH" CLAUDE_PROJECT_DIR="${2:-}" "$BASH" -c '
    . "$1/hooks/lib-smart-approve.sh"
    smart_approve_verdict "$(cat "$2")" && echo approve || echo prompt' _ "$REPO_DIR" "$T/in" 2>/dev/null
}
want() {  # LABEL EXPECTED [PATH-PREFIX] [PROJECT-DIR]
  begin_test "$1"
  local r; r=$(verdict "${3:-}" "${4:-}")
  [ "$r" = "$2" ] && pass || fail "expected $2, got '$r'"
}
shim() { printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

# --- Part A: the check fails ---
clear_rules; ask 'Bash(terraform *)'
bcall 'terraform apply'
want "A0 control: the rule covers the call" prompt
for rc in 1 126 127 0; do
  shim python3 "exit $rc"
  want "A1-A3 python3 exits $rc without an answer" prompt "$BIN:"
done
rm -f "$T/bin/python3"
{ printf 'terraform apply '; head -c 1200000 /dev/zero | tr '\0' a; } | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"
begin_test "A4 a 1.2 MB command a rule covers"
# Too large for an argument: hand it over the way the hook gets it.
big() { env -u CLAUDE_CONFIG_DIR -u CLAUDE_PLUGIN_DATA HOME="$H" USERPROFILE="$H" SUPERCHARGER_STATE="$ST" "$BASH" "$REPO_DIR/hooks/smart-approve.sh" < "$T/in" 2>/dev/null; }
case "$(big)" in *'"allow"'*) fail "approved" ;; *) pass ;; esac
head -c 1200000 /dev/zero | tr '\0' a | jq -Rsc --arg d "$P" '{tool_name:"Write",session_id:"s1",cwd:$d,tool_input:{file_path:($d+"/a.txt"),content:.}}' > "$T/in"
begin_test "A5 a 1.2 MB Write no rule covers is still approved"
case "$(big)" in *'"allow"'*) pass ;; *) fail "not approved" ;; esac

clear_rules; ask 'Read(./k)'; call Read "{\"file_path\":\"$P/k\"}"
shim grep 'exit 2'
want "A6 the settings grep fails" prompt "$BIN:"
rm -f "$T/bin/grep"
bcall 'echo hi'; shim python3 'exit 1'
clear_rules
want "A7 python3 fails, no rules anywhere" approve "$BIN:"
printf '{"permissions":{"deny": [],\n"ask":[ ]}}' > "$US"
want "A8 python3 fails, only empty lists" approve "$BIN:"
rm -f "$T/bin/python3"
clear_rules
printf '%s' '{"session_id":"s1","workspace":"x","tool_name":"Bash","tool_input":{"command":"ls"}}' > "$T/in"
echo $(( $(date +%s) + 3600 )) > "$ST/scope/.strict-until-s1"
want "A9 a payload field of the wrong type does not lose the session id" prompt
rm -f "$ST/scope/.strict-until-s1"

# --- Part B: rule shapes ---
row() {  # LABEL RULE TOOL INPUT EXPECTED
  clear_rules; ask "$2"; call "$3" "$4"; want "$1" "$5"
}
brow() { clear_rules; ask "$2"; bcall "$3"; want "$1" "$4"; }
row "B1 mcp__gh__*"            'mcp__gh__*'   mcp__gh__del  '{}' prompt
row "B2 mcp__gh (whole server)" 'mcp__gh'     mcp__gh__del  '{}' prompt
row "B3 a hyphen in the name"  'mcp__a-b__del' mcp__a-b__del '{}' prompt
row "B4 mcp__gh is not mcp__ghost" 'mcp__gh'  mcp__ghost__x '{}' approve
row "B4b mcp__gh__* is not mcp__ghost" 'mcp__gh__*' mcp__ghost__x '{}' approve
row "B4c MCP parameter rule, value matches" 'mcp__gh__pr(repo:acme*)' mcp__gh__pr '{"repo":"acme-x"}' prompt
row "B4d MCP parameter rule, value differs" 'mcp__gh__pr(repo:acme*)' mcp__gh__pr '{"repo":"other"}' approve
row "B5 * covers every tool"   '*'            Bash '{"command":"echo hi"}' prompt
row "B6 WebFetch domain, any case" 'WebFetch(domain:x.example)' WebFetch '{"url":"https://X.example/a"}' prompt
row "B7 WebFetch subdomain"    'WebFetch(domain:*.x.example)' WebFetch '{"url":"https://a.b.x.example/"}' prompt
row "B8 the domain only in the query" 'WebFetch(domain:x.example)' WebFetch '{"url":"https://y.example/?u=x.example"}' approve
row "B8b a URL two parsers read differently" 'WebFetch(domain:y.example)' WebFetch '{"url":"https://y.example\\@x.example/"}' prompt
row "B9 Read(./.env)"          'Read(./.env)' Read "{\"file_path\":\"$P/.env\"}" prompt
row "B9b a relative file_path" 'Read(./.env)' Read '{"file_path":"sub/../.env"}' prompt
row "B10 Read(//abs)"          "Read(/$P/k)"  Read "{\"file_path\":\"$P/k\"}" prompt
row "B11 Read(~/k)"            'Read(~/k)'    Read "{\"file_path\":\"$H/k\"}" prompt
row "B11b Read(~/.ssh/**)"     'Read(~/.ssh/**)' Read "{\"file_path\":\"$H/.ssh/id\"}" prompt
row "B12 Edit(src/**) covers Write" 'Edit(src/**)' Write "{\"file_path\":\"$P/src/a\"}" prompt
row "B12b Edit(src/**) covers MultiEdit" 'Edit(src/**)' MultiEdit "{\"file_path\":\"$P/src/a\"}" prompt
row "B12c Edit(src/**) covers NotebookEdit" 'Edit(src/**)' NotebookEdit "{\"notebook_path\":\"$P/src/a.ipynb\"}" prompt
row "B12d Edit(/src/**/*.ts), no middle folder" 'Edit(/src/**/*.ts)' Write "{\"file_path\":\"$P/src/a.ts\"}" prompt
row "B12e Edit(docs) covers the folder" 'Edit(docs)' Write "{\"file_path\":\"$P/docs/x/a\"}" prompt
row "B12f bare Edit covers Write" 'Edit' Write "{\"file_path\":\"$P/a\"}" prompt
row "B13 a Read rule covers Edit" 'Read(.env)' Edit "{\"file_path\":\"$P/.env\"}" prompt
row "B13b a Read rule covers Grep in that folder" 'Read(secrets/**)' Grep "{\"pattern\":\"x\",\"path\":\"$P/secrets/a\"}" prompt
row "B14 another file"         'Read(./.env)' Read "{\"file_path\":\"$P/README.md\"}" approve
row "B14b another folder"      'Edit(src/**)' Write "{\"file_path\":\"$P/lib/a\"}" approve
row "B14c Agent type rule, other type" 'Agent(Explore)' Agent '{"subagent_type":"Plan"}' approve
row "B14d Agent type rule"     'Agent(Explore)' Agent '{"subagent_type":"Explore"}' prompt
ln -s "$P/real-secret" "$P/link" 2>/dev/null
# Git Bash may copy the file instead of linking to it.
[ -L "$P/link" ] && row "B14e a symlink to a covered file" 'Read(real-secret)' Read "{\"file_path\":\"$P/link\"}" prompt
brow "B15 the bare command"    'Bash(terraform *)' 'terraform' prompt
brow "B16 in a subshell"       'Bash(terraform *)' '(terraform apply)' prompt
brow "B16b in \$( )"           'Bash(terraform *)' 'echo $(terraform apply)' prompt
brow "B16c after then"         'Bash(terraform *)' 'if true; then terraform apply; fi' prompt
brow "B16d a tab for a space"  'Bash(terraform apply *)' $'terraform\tapply x' prompt
brow "B16e unrelated command"  'Bash(terraform *)' 'echo "(x)" && ls' approve
brow "B16f another program with the same start" 'Bash(terraform *)' 'terraformer x' approve
row "B17 a parameter rule, present" 'Bash(run_in_background:true)' Bash '{"command":"echo hi","run_in_background":true}' prompt
row "B17b a parameter rule, absent" 'Bash(run_in_background:true)' Bash '{"command":"echo hi"}' approve
clear_rules; ask 'Bash(terraform *)' "$PS"; bcall 'terraform apply' "$P/sub"
want "B18 a project rule from a subfolder" prompt "" "$P"
clear_rules; ask 'Bash(terraform *)' "$P/.claude/settings.local.json"
want "B18b a local rule from a subfolder" prompt "" "$P"
clear_rules; printf '{"permissions":{"ask":\n["Bash(terraform *)"]}}' > "$US"; bcall 'terraform apply'
want "B19 [ on the next line" prompt
clear_rules; printf '{"permissions":{"ask"\n:\n[\n"Bash(terraform *)"]}}' > "$US"
want "B19b : and [ on their own lines" prompt
clear_rules; printf '{"permissions":{"deny":[],"ask":["Bash(terraform *)"]}}' > "$US"
want "B19c an empty deny next to an ask on one line" prompt
clear_rules; printf '\xef\xbb\xbf{"permissions":{"ask":["Bash(terraform *)"]}}' > "$US"; bcall 'echo hi'
want "B19d a settings file with a BOM is read" approve
brow "B20 a rule that cannot be parsed" 'Bash(x' 'echo hi' prompt
clear_rules; ask 'Bash(terraform *)' "$T/sp ace/.claude/settings.json"; bcall 'echo hi' "$T/sp ace"
want "B21 a space in the project path, unrelated call" approve
bcall 'terraform apply' "$T/sp ace"
want "B21b a space in the project path, covered call" prompt
clear_rules; ask 'Bash(terraform *)' "$PS"; bcall 'terraform apply' "$P"$'\r'
want "B22 a CR after cwd (Windows jq)" prompt

# --- Review round 1 ---
# The covered command is not first and its own arguments hold brackets or separators.
brow "R1 brackets before the matched part"  'Bash(git push * --force)' 'git add . && git push origin $(git branch --show-current) --force' prompt
brow "R1b brackets in a quoted message"     'Bash(git commit * --amend)' 'cd x && git commit -m "feat(x): y" --amend' prompt
brow "R1c a brace expansion in an assignment" 'Bash(terraform *)' 'ls; A=${B}/x terraform apply' prompt
brow "R1d brackets in a quoted assignment"  'Bash(terraform *)' 'ls; A="p(q) r" terraform apply' prompt
brow "R1e a variable in a wrapper"          'Bash(terraform *)' 'ls; timeout ${T}s terraform apply' prompt
brow "R1f a separator inside quotes"        'Bash(git commit * --amend)' 'cd x && git commit -m "a;b" --amend' prompt
brow "R1g a line continuation"              'Bash(git push *)' $'git \\\n push origin' prompt
row "R1h PowerShell, brackets and case"     'PowerShell(Remove-Item * -Force)' PowerShell '{"command":"cd x; remove-item (Join-Path a b) -Force"}' prompt
row "R2 Skill(plugin:skill)"                'Skill(ponytail:review)' Skill '{"skill":"ponytail:review"}' prompt
row "R2b Skill(name:*)"                     'Skill(deploy:*)' Skill '{"skill":"deploy"}' prompt
row "R2c Skill(skill:name)"                 'Skill(skill:deploy)' Skill '{"skill":"deploy"}' prompt
row "R2d another skill"                     'Skill(deploy)' Skill '{"skill":"other"}' approve
row "R2e an unknown tool's rule"            'Newtool(a:b)' Newtool '{"x":1}' prompt
row "R3 bare Read covers Grep"              'Read' Grep '{"pattern":"x","path":"a"}' prompt
mkdir -p "$T/src/app"
clear_rules; ask 'Edit(src/**)'; call Write "{\"file_path\":\"$T/src/app/README.md\"}" "$T/src/app"
want "R4 a parent folder of the project shares the rule's name" approve
call Write "{\"file_path\":\"$T/src/app/src/a\"}" "$T/src/app"
want "R4b the rule still covers the project's own src" prompt
clear_rules; ask "Edit(/$T/src/**)"; call Write "{\"file_path\":\"$T/src/app/README.md\"}" "$T/src/app"
want "R4c an absolute rule above the project" prompt
clear_rules; ask 'Edit(../app/*.md)'; call Write "{\"file_path\":\"$T/src/app/README.md\"}" "$T/src/app"
want "R4d a ../ rule that comes back into the project" prompt
row "R4e a relative file_path outside the project" 'Read(secret/**)' Read '{"file_path":"../secret/a"}' prompt
clear_rules; printf '{"x":"\xe9","permissions":{"ask":["Bash(terraform *)"]}}' > "$US"; bcall 'terraform apply'
want "R5 an invalid byte in a one-line settings file" prompt
for c in 'timeout -k 5 30 terraform apply' 'timeout --signal=KILL 30 terraform apply' 'time -p terraform apply' \
         'nice -5 terraform apply' 'command -- terraform apply' 'stdbuf -o L -e L terraform apply' \
         'A="x y"z terraform apply' 'A="x\"y z" terraform apply' 'A+=1 terraform apply'; do
  brow "R6 $c" 'Bash(terraform *)' "$c" prompt
done
row "R7 an escaped host"                    'WebFetch(domain:x.example)' WebFetch '{"url":"https://x%2eexample/"}' prompt
row "R7b a host as one number"              'WebFetch(domain:127.0.0.1)' WebFetch '{"url":"http://2130706433/"}' prompt
row "R7c % and @ in the path only"          'WebFetch(domain:x.example)' WebFetch '{"url":"https://y.example/@me/a%20b"}' approve
row "R7d a port"                            'WebFetch(domain:x.example)' WebFetch '{"url":"https://x.example:8443/"}' prompt
row "R8 a Bash rule covers Monitor"         'Bash(terraform *)' Monitor '{"command":"terraform apply"}' prompt
row "R8b Task is Agent"                     'Task(Explore)' Agent '{"subagent_type":"Explore"}' prompt
brow "R9 ? in a Bash rule"                  'Bash(ls ?)' 'ls a' prompt
brow "R9b [..] in a Bash rule"              'Bash(rm -r [a-z]*)' 'rm -r foo' prompt
row "R10 NotebookEdit with both path fields" 'NotebookEdit(k)' NotebookEdit "{\"file_path\":\"$P/a\",\"notebook_path\":\"$P/k\"}" prompt
row "R10b repeated ** folders"              'Read(a/**/**/b)' Read "{\"file_path\":\"$P/a/b\"}" prompt
row "R10c an unexpanded ~"                  "Read(/$H/k)" Read '{"file_path":"~/k"}' prompt
clear_rules; printf '{"permissions":{"ask":[null]}}' > "$US"; bcall 'echo hi'
want "R11 a rule that is not a string" prompt
clear_rules; mkdir -p "$T/cfg"; ask 'Bash(terraform *)' "$T/cfg/settings.json"; bcall 'terraform apply'
begin_test "R12 rules in CLAUDE_CONFIG_DIR"
case "$(HOME="$H" USERPROFILE="$H" SUPERCHARGER_STATE="$ST" CLAUDE_CONFIG_DIR="$T/cfg" "$BASH" "$REPO_DIR/hooks/smart-approve.sh" < "$T/in" 2>/dev/null)" in
  *'"allow"'*) fail "approved" ;; *) pass ;; esac

# --- Review round 2 ---
row "S1 an MCP parameter named path"   'mcp__fs__w(path:/etc/x)' mcp__fs__w '{"path":"/etc/x"}' prompt
row "S1b an MCP parameter named url"   'mcp__b__go(url:*)' mcp__b__go '{"url":"https://a.example"}' prompt
row "S1c an MCP path that differs"     'mcp__fs__w(path:/etc/x)' mcp__fs__w '{"path":"/etc/y"}' approve
row "S2 a one-slash rule with the project's full path" "Edit($P/secret/**)" Write "{\"file_path\":\"$P/secret/k\"}" prompt
row "S2b **/ and the project's folder name" 'Read(**/p/secret/**)' Read "{\"file_path\":\"$P/secret/k\"}" prompt
row "S2c */ and the project's folder name" 'Read(*/p/.env)' Read "{\"file_path\":\"$P/.env\"}" prompt
row "S2d /../ back into the project"   'Edit(/../p/*.md)' Write "{\"file_path\":\"$P/a.md\"}" prompt
mkdir -p "$H/.claude/skills/a" "$H/work/app"
clear_rules; ask 'Edit(/skills/**)'; call Write "{\"file_path\":\"$H/.claude/skills/a/S.md\"}" "$H/.claude/skills/a"
want "S2e a user rule relative to ~/.claude, project below it" prompt
clear_rules; ask 'Edit(~/work/**)'; call Write "{\"file_path\":\"$H/work/app/a\"}" "$H/work/app"
want "S2f a ~/ rule on a folder above the project" prompt
clear_rules; ask 'Edit(sub/**)'; call Write "{\"file_path\":\"$P/sub/a\"}" "$P/sub"
want "S2g a rule relative to the session's root, from a subfolder" prompt "" "$P"
brow "S3 a comment that ends in a backslash" 'Bash(curl *)' $'# fetch it \\\ncurl http://x/' prompt
brow "S3b an escaped backslash at the line end" 'Bash(curl *)' $'echo a\\\\\ncurl http://x/' prompt
row "S5 Grep on the covered folder"    'Read(secrets/**)' Grep "{\"pattern\":\"x\",\"path\":\"$P/secrets\"}" prompt
row "S5b Glob on it, absolute rule"    "Read(/$P/secrets/**)" Glob '{"pattern":"*","path":"secrets"}' prompt
brow "S6 a pipe inside \$( )"          'Bash(git push * --force)' 'git add . && git push origin $(git branch | head -1) --force' prompt
brow "S6b an apostrophe in a comment"  'Bash(git commit * --amend)' $'# don\'t\ngit commit -m "fix; it\'s" --amend' prompt
brow "S6c an exact rule that holds a separator" 'Bash(echo "a;b")' 'cd x && echo "a;b"' prompt
brow "S6d an exact rule and a longer command" 'Bash(npm publish)' 'npm publish-dry; ls' approve
clear_rules; ask 'Read(src/**)'; call Grep '{"pattern":"x"}' "$T/src/app"
want "S7 a search of the whole project, a parent folder shares the name" approve
clear_rules; ask 'Read(**)'
want "S7b a rule for every file covers it" prompt
row "S8 Skill(/name)"                  'Skill(/deploy)' Skill '{"skill":"deploy"}' prompt
row "S8b Skill(name args)"             'Skill(deploy prod)' Skill '{"skill":"deploy","args":"prod"}' prompt
for c in 'stdbuf -i 0 -o 0 -e 0 terraform apply' 'timeout --foreground -k 5 -s KILL 30 terraform apply' 'nohup nice -n 5 terraform apply'; do
  brow "S11 $c" 'Bash(terraform *)' "$c" prompt
done
row "S12 a drive in the rule"          'Read(C:/Users/x/**)' Read '{"file_path":"C:\\Users\\x\\a"}' prompt
brow "S13 the word is an argument of the wrapped command" 'Bash(rm *)' 'ls | xargs grep -n rm src' approve
brow "S13b the same after time"        'Bash(curl *)' 'time npm run curl test' approve

# --- Review round 3 ---
_v=$(head -c 1500 /dev/zero | tr '\0' a)
brow "M1 a 1,500-character value before the command" 'Bash(terraform *)' "TOKEN=$_v terraform apply" prompt
brow "M1b the same value, quoted, with spaces" 'Bash(terraform *)' "A=\"${_v//aaaaa/word }\" terraform apply" prompt
brow "M1c a 1,500-character duration" 'Bash(terraform *)' "timeout ${_v//a/9} terraform apply" prompt
brow "M1d a long value before another command" 'Bash(terraform *)' "TOKEN=$_v ls" approve
brow "C3 a wrapper option with a quoted space" 'Bash(terraform *)' 'cat f | xargs -d " " terraform apply' prompt
for r in "Edit($P/secret)" "Edit($P/secret/)" 'Edit(**/p/secret)' 'Edit(*/p/secret)'; do
  row "S1d ${r/"$P"/PROJECT} covers what is in the folder" "$r" Write "{\"file_path\":\"$P/secret/k\"}" prompt
done
row "S1e not a folder with a longer name" "Edit($P/secret)" Write "{\"file_path\":\"$P/secrets/k\"}" approve
for r in "Read($P/secrets/**)" 'Read(**/p/secrets/**)'; do
  row "S5c Grep on the folder, ${r/"$P"/PROJECT}" "$r" Grep "{\"pattern\":\"x\",\"path\":\"$P/secrets\"}" prompt
done
mkdir -p "$T/cfg/skills/a"; clear_rules; printf '{"permissions":{"ask":["Edit(/skills/**)"]}}' > "$T/cfg/settings.json"
call Write "{\"file_path\":\"$T/cfg/skills/a/S.md\"}" "$T/cfg/skills/a"
begin_test "S2h a user rule relative to CLAUDE_CONFIG_DIR, project below it"
case "$(HOME="$H" USERPROFILE="$H" SUPERCHARGER_STATE="$ST" CLAUDE_CONFIG_DIR="$T/cfg" "$BASH" "$REPO_DIR/hooks/smart-approve.sh" < "$T/in" 2>/dev/null)" in
  *'"allow"'*) fail "approved" ;; *) pass ;; esac
clear_rules; printf '{"permissions":{"ask":["Edit(cfg/**)"]}}' > "$T/cfg/settings.json"; call Write "{\"file_path\":\"$T/cfg/a\"}"
begin_test "S2i a rule that names the CLAUDE_CONFIG_DIR folder itself"
case "$(HOME="$H" USERPROFILE="$H" SUPERCHARGER_STATE="$ST" CLAUDE_CONFIG_DIR="$T/cfg" "$BASH" "$REPO_DIR/hooks/smart-approve.sh" < "$T/in" 2>/dev/null)" in
  *'"allow"'*) fail "approved" ;; *) pass ;; esac
row "S1f a folder above the project shares the name" "Edit(**/$(basename "$T"))" Write "{\"file_path\":\"$P/src/a\"}" approve
row "S1g a path that ends in newlines" "Edit($P/secret*)" Write "{\"file_path\":\"$P/secret\\n\\n\"}" prompt

timed() {  # LABEL: prompt within 10 s of CPU-bound work
  begin_test "$1"; local s=$SECONDS o; o=$(big)
  case "$o" in *'"allow"'*) fail "approved"; return ;; esac
  [ $((SECONDS - s)) -le 10 ] && pass || fail "took $((SECONDS - s)) s"
}
clear_rules; ask 'Read(x)'
yes /a | head -n 100000 | tr -d '\n' | jq -Rsc --arg d "$P" '{tool_name:"Read",session_id:"s1",cwd:$d,tool_input:{file_path:.}}' > "$T/in"
timed "B23 a path of 100,000 parts"
clear_rules; ask 'Bash(terraform *)'
yes command | head -n 20000 | tr '\n' ' ' | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"
timed "B24 20,000 stacked wrappers"
clear_rules; ask 'Bash(*a*a*a*a*b)'
head -c 150000 /dev/zero | tr '\0' a | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"
begin_test "B25 many stars on a long command: linear, not covered"
_s=$SECONDS; _o=$(big)
case "$_o" in *'"allow"'*) [ $((SECONDS - _s)) -le 10 ] && pass || fail "took $((SECONDS - _s)) s" ;; *) fail "not approved" ;; esac

clear_rules; jq -n '{permissions:{deny:[range(400)|"Bash(tool\(.) *)"]}}' > "$US"
seq 1 3500 | sed 's/$/ ordinary heredoc line, with (words); and more/' | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:("cat > f <<X\n"+.+"X")}}' > "$T/in"
begin_test "R13 400 rules on a 175 KB heredoc: the command is read once"
_s=$SECONDS; _o=$(big)
case "$_o" in *'"allow"'*) [ $((SECONDS - _s)) -le 10 ] && pass || fail "took $((SECONDS - _s)) s" ;; *) fail "not approved" ;; esac
for _q in 'echo "' 'A="' "echo '" ''; do
  { printf '%s' "$_q"; yes '\"' | head -n 90000 | tr -d '\n'; } | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"
  begin_test "S4 180 KB of escaped quotes after '$_q'"
  _s=$SECONDS; _o=$(big)
  [ $((SECONDS - _s)) -le 10 ] && pass || fail "took $((SECONDS - _s)) s"
done
_v=$(for _i in 1 2 3 4 5 6 7 8 9 10 11 12; do printf 'time '; done)
_i=0; while [ $_i -lt 800 ]; do printf '%sa%s;' "$_v" $_i; _i=$((_i + 1)); done | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:(.+" tool7 x")}}' > "$T/in"
timed "R13b 100 rules on 800 wrapped commands"
clear_rules; ask 'Bash(terraform *)'
yes 'a=;a=;a=;a=;  ' | head -n 3500 | tr -d '\n' | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"
begin_test "M2 14,000 short assignments: each is read once, not covered"
_s=$SECONDS; _o=$(big)
case "$_o" in *'"allow"'*) [ $((SECONDS - _s)) -le 10 ] && pass || fail "took $((SECONDS - _s)) s" ;; *) fail "not approved" ;; esac
yes ' ' | head -n 99000 | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"
begin_test "M2c 99,000 blank lines: read once, not covered"
_s=$SECONDS; _o=$(big)
case "$_o" in *'"allow"'*) [ $((SECONDS - _s)) -le 10 ] && pass || fail "took $((SECONDS - _s)) s" ;; *) fail "not approved" ;; esac
yes 'a=;' | head -n 50000 | tr -d '\n' | jq -Rsc --arg d "$P" '{tool_name:"Bash",session_id:"s1",cwd:$d,tool_input:{command:.}}' > "$T/in"
timed "M2b 50,000 assignments without a space"

report
