#!/usr/bin/env bash
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

HOOK="$REPO_DIR/hooks/git-config-exec-guard.sh"
export SUPERCHARGER_HOME="$REPO_DIR"

echo "=== Git Config Exec Guard Tests ==="

# pwd -P: Git Bash's /tmp is a folder native python cannot find; this spells it /c/...
TMP=$(cd "$(mktemp -d)" && pwd -P)
mkin() { CMD="$2" SID="s$3" python3 - "$1" <<'PY'
import json, os, sys
open(sys.argv[1], "w").write(json.dumps({"tool_name": "Bash",
    "tool_input": {"command": os.environ["CMD"]}, "session_id": os.environ["SID"]}))
PY
}
verdict() {
  SUPERCHARGER_STATE="$(mktemp -d)" bash "$HOOK" < "$1" > "$TMP/o" 2>/dev/null
  python3 -c "import json,sys;s=open(sys.argv[1]).read().strip();print(json.loads(s)['hookSpecificOutput']['permissionDecision'].upper() if s else 'ALLOW')" "$TMP/o"
}
n=0
check() { n=$((n+1)); mkin "$TMP/c$n.json" "$2" "$n"; begin_test "$1"; local g; g=$(verdict "$TMP/c$n.json"); [ "$g" = "$3" ] && pass || fail "expected $3 got $g — $2"; }

# --- DENY: always-executable keys with a command value ---
check "fsmonitor command"        "git config core.fsmonitor '!/tmp/x.sh'"          DENY
check "sshCommand sh -c"         "git config core.sshCommand 'sh -c id'"           DENY

# core.fsmonitor is a boolean or a hook path (git-config(1)). False spellings turn it
# OFF; `true` starts git's own daemon (ASK); any other value is a command (DENY).
check "fsmonitor -c path"        "git -c core.fsmonitor=/tmp/x ls-files"           DENY
check "fsmonitor -c false"       "git -c core.fsmonitor=false ls-files"            ALLOW
check "fsmonitor -c 0"           "git -c core.fsmonitor=0 status"                  ALLOW
check "fsmonitor -c Off quoted"  "git -c 'core.fsmonitor=Off' status"              ALLOW
check "fsmonitor -c path quoted" "git -c 'core.fsmonitor=/tmp/x' status"           DENY
check "fsmonitor -c dq path"     "git -c \"core.fsmonitor=/tmp/x\" status"         DENY
check "fsmonitor config no"      "git config core.fsmonitor no"                    ALLOW
check "fsmonitor env false"      "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false git status" ALLOW
check "fsmonitor params false"   "GIT_CONFIG_PARAMETERS=\"'core.fsmonitor=false'\" git status" ALLOW
check "fsmonitor -c true"        "git -c core.fsmonitor=true status"               ASK

# --config-env=<key>=<ENVVAR> (git(1)): -c with the value read from an env var. An
# inline assignment is classified; with none the value is invisible: exec key ASKs.
check "config-env sshCommand"    "git --config-env=core.sshCommand=X fetch"        ASK
check "config-env spaced"        "git --config-env core.fsmonitor=X status"        ASK
check "config-env pager"         "git --config-env=core.pager=X log"               ASK
check "config-env inline sh -c"  "X='sh -c id' git --config-env=core.sshCommand=X fetch" DENY
check "config-env inline path"   "X=/tmp/pwn git --config-env=core.fsmonitor=X status"   DENY
check "config-env export path"   "export X=/tmp/pwn; git --config-env core.fsmonitor=X status" DENY
check "config-env inline less"   "X=less git --config-env=core.pager=X log"        ALLOW
check "config-env inline false"  "X=false git --config-env=core.fsmonitor=X status" ALLOW
check "config-env alias quoted"  "alias dg=\"P=delta git --config-env=core.pager=P \"" ALLOW
check "config-env quoted bad"    "alias dg=\"X=/tmp/pwn git --config-env=core.fsmonitor=X status\"" DENY
check "config-env extraheader"   "git --config-env=http.extraheader=GIT_AUTH_HEADER fetch" ALLOW
check "config-env url extraheader" "git -c http.extraHeader= --config-env=http.https://github.com/o/r.git.extraHeader=AUTH clone https://github.com/o/r.git" ALLOW
check "config-env benign key"    "git --config-env=user.email=EMAIL commit -m x"   ALLOW
check "fsmonitor -c falsey path" "git -c core.fsmonitor=false.sh status"           DENY

# --- ASK: exec-capable key with a command-shaped value ---
check "credential.helper bang"   "git config credential.helper '!/tmp/h.sh'"       ASK
check "core.pager script"        "git config core.pager '!/tmp/x.sh'"              ASK
check "alias bang"               "git config alias.st '!/tmp/pwn.sh'"             ASK
check "persistent hooksPath"     "git config core.hooksPath /tmp/hooks"           ASK
check "filter clean cmd"         "git config filter.lfs.clean 'sh -c evil'"       ASK
check "editor node -e"           "git config core.editor 'node -e proc'"          ASK
check "difftool cmd"             "git config difftool.x.cmd 'sh -c d'"            ASK
check "difftool tool path"       "git config difftool.meld.path /tmp/x"           ASK
check "mergetool path via -c"     "git -c mergetool.vim.path=./x mergetool"        ASK
check "browser path config-env"   "git --config-env=browser.ff.path=P help -w log" ASK
check "man path"                  "git config man.foo.path /tmp/x"                 ASK
check "difftool.prompt stays"     "git config difftool.prompt false"              ALLOW
check "sshCommand benign->ASK?"  "git config core.sshCommand 'ssh -i /k'"         ALLOW

# URL/name subsection keys (section.<subsection>.variable): the subsection may hold
# ':' '/' and dots; the variable is the part after the LAST dot. Every form.
U=credential.https://example.com.helper
check "scoped helper config"     "git config $U '!/tmp/h.sh'"                      ASK
check "scoped helper -c"         "git -c '$U=!/tmp/h.sh' fetch"                    ASK
check "scoped helper env pair"   "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=$U GIT_CONFIG_VALUE_0='!/tmp/h.sh' git fetch" ASK
check "scoped helper params"     "GIT_CONFIG_PARAMETERS=\"'$U=!/tmp/h.sh'\" git fetch" ASK
check "scoped helper config-env" "git --config-env=$U=H fetch"                     ASK
check "scoped fsmonitor -c"      "git -c core.x.y.fsmonitor=/tmp/x status"         DENY
check "remote receivepack"       "git -c remote.my.host.receivepack=/tmp/h.sh push" ASK
check "scoped helper store"      "git config $U store"                             ALLOW
check "scoped extraHeader -c"    "git -c http.https://example.com/.extraHeader=X-Trace:1 fetch" ALLOW
check "scoped extraHeader params" "GIT_CONFIG_PARAMETERS=\"'http.https://example.com/.extraHeader=X-Trace:1'\" git fetch" ALLOW
check "scoped insteadOf"         "git config url.https://github.com/.insteadOf git@github.com:" ALLOW

# Command-valued keys from git-config(1) / gitattributes(5) / git-send-email(1).
check "interactive.diffFilter"   "git -c interactive.diffFilter='/tmp/x.sh' add -p" ASK
check "diffFilter delta"         "git -c interactive.diffFilter='delta --color-only' add -p" ALLOW
check "diff textconv"            "git config diff.pdf.textconv /tmp/x"             ASK
check "merge driver"             "git config merge.ours.driver /tmp/x"             ASK
check "filter process"           "git config filter.lfs.process /tmp/x"            ASK
check "core.gitProxy"            "git config core.gitProxy /tmp/x"                 ASK
check "packObjectsHook"          "git -c uploadpack.packObjectsHook=/tmp/x fetch"  ASK
check "pager.<cmd> bang"         "git config pager.log '!/tmp/x.sh'"               ASK
check "pager.<cmd> false"        "git config pager.log false"                      ALLOW
check "submodule update bang"    "git config submodule.sub.update '!/tmp/x'"       ASK
check "submodule update rebase"  "git config submodule.sub.update rebase"          ALLOW
check "sendemail toCmd"          "git config sendemail.toCmd /tmp/x"               ASK

# --- ALLOW: benign non-command values / non-exec keys ---
check "user.email"               "git config user.email me@x.com"                 ALLOW
check "pager less"               "git config core.pager less"                     ALLOW
check "credential.helper cache"  "git config credential.helper cache"             ALLOW
check "editor vim"               "git config core.editor vim"                     ALLOW
check "alias no bang"            "git config alias.co checkout"                   ALLOW
check "autocrlf"                 "git config core.autocrlf true"                  ALLOW
check "inline -c pager=less"     "git -c core.pager=less log"                     ALLOW
check "push.default"             "git config --global push.default simple"        ALLOW
check "editor code --wait"       "git config core.editor 'code --wait'"           ALLOW
check "not a git config"         "echo git config core.pager"                     ALLOW

# --- DENY: ext::/fd:: transport helpers + protocol.*.allow=always (RCE) ---
check "clone ext:: transport"    "git clone 'ext::/tmp/x' repo"                   DENY
check "remote add ext::"         "git remote add origin 'ext::helper arg'"        DENY
check "fetch fd:: transport"     "git fetch 'fd::7/data'"                         DENY
check "-c protocol.ext.allow"    "git -c protocol.ext.allow=always clone 'ext::x' r" DENY
check "protocol.file.allow only" "git -c protocol.file.allow=always submodule update --init" DENY

# --- ALLOW: ext:: embedded in a path/URL (not a transport arg) is not a helper ---
check "ext:: inside https url"   "git clone https://ex.com/ext::weird repo"       ALLOW
check "context:: not ext::"      "git log context::main"                          ALLOW

# A deny is given every time; the once-per-session memory covers asks only.
RS=$(mktemp -d)
run() { # $1 = command, $2 = session -> "<VERDICT>:<rc>"
  local v=ALLOW o rc
  mkin "$TMP/r.json" "$1" "$2"
  o=$(SUPERCHARGER_STATE="$RS" bash "$HOOK" < "$TMP/r.json" 2>/dev/null); rc=$?
  case "$o" in *'"permissionDecision":"deny"'*|*'"permissionDecision": "deny"'*) v=DENY ;; *'"ask"'*) v=ASK ;; esac
  printf '%s:%s' "$v" "$rc"
}
want() { begin_test "$1"; [ "$2" = "$3" ] && pass || fail "expected $3 got $2"; }
D="git config core.fsmonitor ./run.sh"
A="git config core.pager '!/tmp/x.sh'"
want "deny 1st"                        "$(run "$D" 1)" DENY:2
want "deny 2nd, same session"          "$(run "$D" 1)" DENY:2
want "deny 3rd, same session"          "$(run "$D" 1)" DENY:2
want "deny in a second session"        "$(run "$D" 2)" DENY:2
want "ask between: shown"              "$(run "$A" 1)" ASK:0
want "deny after another setting"      "$(run "$D" 1)" DENY:2
want "ask shown once per session"      "$(run "$A" 1)" ALLOW:0
want "transport deny 1st"              "$(run "git fetch 'fd::7/data'" 1)" DENY:2
want "transport deny 2nd"              "$(run "git fetch 'fd::7/data'" 1)" DENY:2
want "seen ask then deny, &&"          "$(run "$A && $D" 1)" DENY:2
want "seen ask then deny, ;"           "$(run "$A; $D" 1)" DENY:2
want "seen ask then deny, newline"     "$(run "$A
$D" 1)" DENY:2
want "seen ask then -c deny"           "$(run "$A; git -c core.fsmonitor=/tmp/x status" 1)" DENY:2
want "unseen ask then deny"            "$(run "$A && $D" 3)" DENY:2
want "two asks stay an ask"            "$(run "$A && git config core.hooksPath /tmp/h" 4)" ASK:0
rm -rf "$RS"

# --- review 2026-12-28: every pair, every line, linear ---
RS=$(mktemp -d)
NL='
'
deny2() { # label, command: denied on the 1st and the 2nd identical call
  want "$1, 1st" "$(run "$2" "$1")" DENY:2
  want "$1, 2nd" "$(run "$2" "$1")" DENY:2
}
deny2 "two -c, fsmonitor first"    "git -c core.fsmonitor=/tmp/x -c user.name=a status"
deny2 "two -c, then pager"         "git -c core.fsmonitor=/tmp/x -c core.pager=/tmp/x.sh status"
deny2 "two -c, then hooksPath"     "git -c core.fsmonitor=/tmp/x -c core.hooksPath=/tmp/h status"
deny2 "-c deny, next line git -c"  "git -c core.fsmonitor=/tmp/x status${NL}git -c user.name=a status"
deny2 "two config-env"             "X=/tmp/x U=a git --config-env=core.fsmonitor=X --config-env=user.name=U status"
deny2 "read, newline, set"         "git config core.pager${NL}git config core.fsmonitor ./run"
deny2 "--list, newline, set"       "git config --list${NL}git config core.fsmonitor ./run.sh"
deny2 "backslash-newline value"    "git config core.sshCommand \\${NL} 'sh -c id'"
deny2 "hook write then deny"       "cp x .git/hooks/pre-commit; git config core.fsmonitor ./run.sh"
deny2 "config set"                 "git config set core.fsmonitor ./run"
deny2 "config -f file"             "git config -f .git/config core.fsmonitor ./run"
want "hook write asks 1st"         "$(run "cp x .git/hooks/pre-commit" h)" ASK:0
want "hook write asks 2nd"         "$(run "cp x .git/hooks/pre-commit" h)" ASK:0
H="cp x .git/hooks/pre-commit; git config core.pager '!/tmp/x.sh'"
want "hook write plus ask 1st"     "$(run "$H" h2)" ASK:0
want "hook write plus ask 2nd"     "$(run "$H" h2)" ASK:0
want "backslash-newline ask"       "$(run "git config core.pager \\${NL} '!/tmp/x.sh'" bn)" ASK:0
# A CR of the command itself: bash ends the line after backslash-CR, so the next line is a command of its own.
_CR=$'\r'
deny2 "backslash-CR, next line fsmonitor"  "git config user.name\\${_CR}${NL}git config core.fsmonitor ./evil.sh"
deny2 "backslash-CR, next line sshCommand" "git config user.name\\${_CR}${NL}git config core.sshCommand 'sh -c id'"
want "backslash-CR, next line alias"      "$(run "git config user.name\\${_CR}${NL}git config alias.x '!id'" cr1)" ASK:0
want "backslash-CR, next line hooksPath"  "$(run "git config user.name\\${_CR}${NL}git config core.hooksPath /tmp/h" cr2)" ASK:0
# The same with a jq that writes CRLF, as native Windows jq does.
mkdir -p "$TMP/crlf"; printf '#!/bin/bash\nset -o pipefail\n"%s" "$@" | sed $'"'"'s/$/\\r/'"'"'\n' "$(type -P jq)" > "$TMP/crlf/jq"; chmod +x "$TMP/crlf/jq"
_oldpath=$PATH; PATH="$TMP/crlf:$PATH"
deny2 "CRLF jq: backslash-newline value" "git config core.sshCommand \\${NL} 'sh -c id'"
want "CRLF jq: backslash-newline ask" "$(run "git config core.pager \\${NL} '!/tmp/x.sh'" bnc)" ASK:0
PATH=$_oldpath

# the second held ask is shown once the first has been
P="$A && git config core.hooksPath /tmp/h"
want "first ask alone"             "$(run "$A" p4)" ASK:0
want "new ask beside a seen one"   "$(run "$P" p4)" ASK:0
begin_test "that ask is for hooksPath"
case "$(cat "$RS/scope/.gitcfgexec-seen-sp4")" in *core.hooksPath*) pass ;; *) fail "hooksPath not asked" ;; esac
want "then both seen"              "$(run "$P" p4)" ALLOW:0

# a deny writes no memory file
run "$D" nomem >/dev/null
begin_test "deny writes no memory file"
[ ! -e "$RS/scope/.gitcfgexec-seen-snomem" ] && pass || fail "memory file written"

# ordinary commands stay silent
for c in "git -c user.name=a -c user.email=b commit -m x" \
         "git -c color.ui=always -c core.quotepath=off diff" \
         "git config --get core.fsmonitor" \
         "git config get core.pager" \
         'git commit -m "git config core.fsmonitor"'; do
  want "silent: $c" "$(run "$c" quiet)" ALLOW:0
done
# unchanged from before: words after the key inside a message read as a value
want "quoted mention with more words" "$(run 'git commit -m "docs: explain git config core.fsmonitor setting"' quiet)" DENY:2
rm -rf "$RS"

# Linear after a held ask: CPU seconds of the whole hook, so load does not flip it.
cpu() { # $1 = command head, $2 = repeated unit, $3 = count -> "<VERDICT> <ok|slow Ns>"
  python3 - "$HOOK" "$1" "$2" "$3" "$(mktemp -d)" "${4:-}" "$BASH" <<'PY'
import json, os, subprocess, sys
hook, head, unit, n, state, tail, sh = sys.argv[1:8]
unit = "/" if unit == "SLASH" else unit  # Git Bash turns a lone / argument into C:/Program Files/Git/
data = json.dumps({"tool_name": "Bash", "session_id": "cpu",
                   "tool_input": {"command": head + "".join(unit.replace("@", str(i)) for i in range(int(n))) + tail}})
a = os.times()
try:
    o = subprocess.run([sh, hook], input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60,
                       universal_newlines=True, env=dict(os.environ, SUPERCHARGER_STATE=state)).stdout
except subprocess.TimeoutExpired:
    print("TIMEOUT 60s"); sys.exit()
b = os.times()
t = b[2] + b[3] - a[2] - a[3]
print("ASK" if '"ask"' in o else "DENY" if '"deny"' in o else "ALLOW" if not o else "OTHER", "ok" if t < 6 else "slow %.1fs" % t)
PY
}
K="git config core.pager '!/tmp/x.sh'; "
begin_test "many git -c after a held ask"
r=$(cpu "$K" "git -c a " 12000); [ "$r" = "ASK ok" ] && pass || fail "$r"
begin_test "many git before --config-env after a held ask"
r=$(cpu "$K--config-env; " "git " 25000); [ "$r" = "ASK ok" ] && pass || fail "$r"
begin_test "many --config-env after a held ask"
r=$(cpu "$K" "git --config-env=core.pager=P " 3500); [ "$r" = "ASK ok" ] && pass || fail "$r"
begin_test "many GIT_CONFIG_KEY after a held ask"
r=$(cpu "$K" "GIT_CONFIG_KEY_1=a " 5500); [ "$r" = "ASK ok" ] && pass || fail "$r"

# --- review 2, 2026-12-28: memory that cannot be read, and every scan bounded ---
RS=$(mktemp -d); mkdir -p "$RS/scope"
echo "ASK:zzz" > "$RS/scope/.gitcfgexec-seen-sm1"; chmod 000 "$RS/scope/.gitcfgexec-seen-sm1"
if [ "$(id -u)" != 0 ] && [ ! -r "$RS/scope/.gitcfgexec-seen-sm1" ]; then
  want "unreadable memory asks"     "$(run "$A" m1)" ASK:0
  want "unreadable memory asks 2nd" "$(run "$A" m1)" ASK:0
fi
mkdir "$RS/scope/.gitcfgexec-seen-sm2"
want "memory is a directory: asks"  "$(run "$A" m2)" ASK:0
: > "$RS/scope/.gitcfgexec-seen-sm3"
want "empty memory file asks"       "$(run "$A" m3)" ASK:0
want "and is then remembered"       "$(run "$A" m3)" ALLOW:0

# more than five held settings: the prompt says how many it does not name
seven=""; for i in 1 2 3 4 5 6 7; do seven="${seven}git config alias.a$i '!x'; "; done
mkin "$TMP/seven.json" "$seven" seven
begin_test "seven held settings: says 2 more"
o=$(SUPERCHARGER_STATE="$RS" bash "$HOOK" < "$TMP/seven.json" 2>/dev/null)
case "$o" in *"alias.a5 and 2 more"*) pass ;; *) fail "$o" ;; esac
begin_test "the two unnamed ones are asked next"
o=$(SUPERCHARGER_STATE="$RS" bash "$HOOK" < "$TMP/seven.json" 2>/dev/null)
case "$o" in *"alias.a6, alias.a7,"*) pass ;; *) fail "$o" ;; esac

# a long command still finds the other repo, quoted paths included
F="$TMP/other repo"; mkdir -p "$F/.git/objects" "$F/.git/refs"
echo "ref: refs/heads/main" > "$F/.git/HEAD"
printf '[core]\n\thooksPath = /tmp/h\n' > "$F/.git/config"
pad=""; for i in 1 2 3 4 5 6 7 8 9 10; do pad="${pad}echo 'a;b \"c' \"d;e\"; "; done
pad="$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad$pad"
pad="$pad$pad"
want "long command, git -C other"   "$(run "${pad}git -C '$F' status" f1)" ASK:0
want "backslash-CR, git -C other"   "$(run "echo hi\\"$'\r\n'"git -C '$F' status" f3)" ASK:0
want "long command, cd other"       "$(run "${pad}cd \"$F\" && git status" f2)" ASK:0

# review 3: a lone quote on the long path must not swallow the rest of the command
body=""; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do body="${body}plain words of a long text$NL"; done
body="$body$body$body$body$body$body$body$body$body$body"
# the plain split cannot rejoin a quoted path with spaces: this one has none
G="$TMP/otherq"; cp -R "$F" "$G"
tl="true && git -C $G status && echo 'x'"
want "odd apostrophe, short heredoc" "$(run "cat > n.md <<'EOF'${NL}I don't know${NL}EOF${NL}$tl" q1)" ASK:0
want "odd apostrophe, long heredoc"  "$(run "cat > n.md <<'EOF'${NL}I don't know${NL}${body}EOF${NL}$tl" q2)" ASK:0
want "odd double quote, long heredoc" "$(run "cat > n.md <<'EOF'${NL}a 5\" nail${NL}${body}EOF${NL}true && git -C $G status && echo \"x\"" q3)" ASK:0

# review 3: an over-limit ask names nothing, so it is never remembered
w=""; i=0; while [ "$i" -lt 201 ]; do i=$((i+1)); w="${w}cd /nope$i; "; done
want "over the limit asks"           "$(run "${w}git status" lp)" ASK:0
want "another one asks too"          "$(run "${w}cd '$F' && git status" lp)" ASK:0
want "the same one asks again"       "$(run "${w}git status" lp)" ASK:0
deep="/x"; for i in 1 2 3 4 5 6 7 8 9 10 11; do deep="$deep$deep"; done
want "path over 4096 asks"           "$(run "git -C $deep status" lq)" ASK:0
want "path over 4096 asks again"     "$(run "git -C $deep status" lq)" ASK:0
rm -rf "$RS"

long() { # $1 = label, $2 = verdict, $3 = head, $4 = unit (@ = index), $5 = count, $6 = tail
  begin_test "$1"
  local r; r=$(cpu "$3" "$4" "$5" "${6:-}")
  [ "$r" = "$2 ok" ] && pass || fail "expected $2 ok got $r"
}
long "3500 held asks"                 ASK  "" "git config alias.a@ '!x'; " 3500
long "slashes, then a deny"           DENY "git -c core.pager=" SLASH 90000 " -c core.fsmonitor=./x status"
long "hook write before slashes"      ASK  "cp x .git/hooks/pre-commit; git -c core.pager=" SLASH 90000 " log"
long "a very long key"                ASK  "git config alias." "\\" 40000 " '!x'"
long "many -ca glued flags"           ASK  "cp x .git/hooks/pre-commit; git log" " -ca" 22000
long "many relative cd"               ASK  "git status; " "cd a;" 19000
long "many git -C"                    ASK  "git " "-C a " 19000 "status"
long "one huge word, other directory" ALLOW "cd /tmp; git status; " "a=" 45000
long "many GIT_CONFIG_VALUE in a run" ASK  "git config core.pager '!x'; " "GIT_CONFIG_VALUE_@=" 4000

# --- dedup, kill switch, fail-open ---
SS=$(mktemp -d); mkin "$TMP/dd.json" "git config core.pager '!/tmp/x.sh'" 98
begin_test "asks first, silent on repeat key (dedup)"
SUPERCHARGER_STATE="$SS" bash "$HOOK" < "$TMP/dd.json" >/dev/null 2>&1
second=$(SUPERCHARGER_STATE="$SS" bash "$HOOK" < "$TMP/dd.json" 2>/dev/null)
[ -z "$second" ] && pass || fail "expected SILENT on repeat: $second"
rm -rf "$SS"

begin_test "kill switch disables"
out=$(SUPERCHARGER_GIT_CONFIG_EXEC_GUARD=0 bash "$HOOK" < "$TMP/c1.json" 2>/dev/null)
[ -z "$out" ] && pass || fail "expected SILENT when disabled"

begin_test "malformed json fails open"
out=$(printf '%s' 'not json {' | bash "$HOOK" 2>/dev/null)
[ -z "$out" ] && pass || fail "expected fail-open silence"

rm -rf "$TMP"
report
