#!/usr/bin/env bash
# A lone surrogate escape in the payload is read as U+FFFD, so guards see the rest of the call.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
echo "=== lone-surrogate Tests ==="
TMP=$(mktemp -d); mkdir -p "$TMP/w"
# shellcheck source=hooks/lib-stdin.sh
. "$REPO_DIR/hooks/lib-stdin.sh"

# --- the normaliser: literal in -> literal out, under C and a UTF-8 locale ---
UTF=$(locale -a 2>/dev/null | grep -iE '^(en_US|C)\.utf-?8$' | sed -n 1p)
[ -n "$UTF" ] || echo "  SKIP UTF-8 locale rows: neither en_US.UTF-8 nor C.UTF-8 is installed"
u() {
  local loc got
  for loc in C $UTF; do
    begin_test "$1 ($loc)"
    got=$(LC_ALL=$loc "$BASH" -c 'set -euo pipefail; . "$1/hooks/lib-stdin.sh"; v=$2; sc_fix_surrogates_into v; printf "%s" "$v"' _ "$REPO_DIR" "$2" 2>/dev/null)
    [ "$got" = "$3" ] && pass || fail "want [$3] got [$got]"
  done
}
u "U1 no escape"             'ls -la'                    'ls -la'
u "U2 lone high at end"      'x\ud800'                   'x\ufffd'
u "U3 lone low"              'x\udc00y'                  'x\ufffdy'
u "U4 valid pair"            '\ud83d\ude00'              '\ud83d\ude00'
u "U5 reversed pair"         '\ude00\ud83d'              '\ufffd\ufffd'
u "U6 high high"             '\ud83d\ud83d'              '\ufffd\ufffd'
u "U7 high high low"         '\ud83d\ud83d\ude00'        '\ufffd\ud83d\ude00'
u "U8 pair then low"         '\ud83d\ude00\ude00'        '\ud83d\ude00\ufffd'
u "U9 uppercase hex"         '\uD83D\uDE00 \uD800'       '\uD83D\uDE00 \ufffd'
u "U10 escaped backslash"    '\\ud800'                   '\\ud800'
u "U11 backslash then lone"  '\\\ud800'                  '\\\ufffd'
u "U12 two backslashes"      '\\\\ud800'                 '\\\\ud800'
u "U13 high, literal low"    '\ud83d\\ude00'             '\ufffd\\ude00'
u "U14 high then \\u0041"    '\ud800\u0041'              '\ufffd\u0041'
u "U15 high then newline"    '\ud800\n'                  '\ufffd\n'
u "U16 neighbours of range"  '\ud7ff\ue000'              '\ud7ff\ue000'
u "U17 short escape"         '\ud8'                      '\ud8'
u "U18 raw emoji beside it"  '😀\ud800é'                 '😀\ufffdé'
u "U19 sed specials"         '\ud800 & a/b \/'           '\ufffd & a/b \/'
u "U20 raw newline in JSON"  $'{\n"a":"\\ud800"\n}'      $'{\n"a":"\\ufffd"\n}'

# --- guards: <hook> <tool_input json> -> decision/rc ---
v() {  # v <hook> <tool> <tool_input json> [env...]
  local h=$1 t=$2 i=$3 o rc; shift 3
  rm -rf "$TMP/h"; mkdir -p "$TMP/h/.claude/supercharger/scope"
  # Run from the empty work dir: git-safety also reports on the repository it runs in.
  o=$(cd "$TMP/w" && printf '{"session_id":"s1","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":%s}' "$TMP/w" "$t" "$i" \
    | env HOME="$TMP/h" SUPERCHARGER_HUMAN_GATE=1 "$@" "$BASH" "$REPO_DIR/hooks/$h.sh" 2>/dev/null); rc=$?
  case "$o" in *'"permissionDecision":"deny"'*) o=deny ;; *'"permissionDecision":"ask"'*) o=ask ;; '') o=silent ;; *) o=other ;; esac
  echo "$o/$rc"
}
e() { local g; begin_test "$1"; g=$(v "$2" "$3" "$4"); [ "$g" = "$5" ] && pass || fail "want $5 got $g"; }
R='rm -r''f /'; DOT='.e''nv'; M='http://169.254.''169.254/latest/meta-data/'; PR='docker system pr''une'; Q='DR''OP TABLE users;'
e "G1 safety: control"                    safety Bash '{"command":"'"$R"' # x"}' deny/2
e "G2 safety: lone high"                  safety Bash '{"command":"'"$R"' # \ud800"}' deny/2
e "G3 safety: lone low"                   safety Bash '{"command":"'"$R"' # \udc00"}' deny/2
e "G4 safety: reversed pair"              safety Bash '{"command":"'"$R"' # \ude00\ud83d"}' deny/2
e "G5 safety: high high"                  safety Bash '{"command":"'"$R"' # \ud83d\ud83d"}' deny/2
e "G6 safety: uppercase"                  safety Bash '{"command":"'"$R"' # \uD800"}' deny/2
e "G7 safety: in the description, command escaped" safety Bash '{"command":"'"$R"' # \"q\"","description":"\ud800"}' deny/2
e "G8 safety: in a key"                   safety Bash '{"command":"'"$R"' # \"q\"","a\ud800":"b"}' deny/2
e "G9 git-safety"                         git-safety Bash '{"command":"git push --fo''rce origin master # \ud800"}' deny/2
e "G10 human-approval-gate"               human-approval-gate Bash '{"command":"'"$PR"' # \ud800"}' deny/2
e "G11 env-file-guard"                    env-file-guard Bash '{"command":"cat '"$DOT"' # \ud800"}' deny/2
e "G12 path-guard: in the content"        path-guard Write '{"file_path":"'"$TMP"'/w/node_modules/.bin/x","content":"\ud800"}' deny/2
e "G13 mcp-sql-guard: in another field"   mcp-sql-guard mcp__postgres__query '{"sql":"'"$Q"'","note":"\ud800"}' deny/2
e "G14 mcp-github-write-gate: in the body" mcp-github-write-gate mcp__github__merge_pull_request '{"body":"\ud800"}' deny/2
e "G15 mcp-playwright-guard"              mcp-playwright-guard mcp__playwright__browser_navigate '{"url":"'"$M"'","q":"\ud800"}' deny/2
e "G16 mcp-destructive-guard"             mcp-destructive-guard mcp__aws__terminate_instances '{"q":"\ud800"}' ask/0
e "G17 exitworktree-guard"                exitworktree-guard ExitWorktree '{"action":"remove","discard_changes":true,"q":"\ud800"}' ask/0
# --- ordinary text stays as it was ---
e "F1 emoji pair, harmless"               safety Bash '{"command":"echo \"\ud83d\ude00\" > a.txt"}' silent/0
e "F2 raw emoji, harmless"                safety Bash '{"command":"echo \"😀\" > a.txt"}' silent/0
e "F3 truncated emoji, harmless"          safety Bash '{"command":"echo \"ok \ud83d\" > a.txt"}' silent/0
e "F4 literal escape text, harmless"      safety Bash '{"command":"echo \"\\\\ud800\" > a.txt"}' silent/0
e "F5 binary-looking, harmless"           safety Bash '{"command":"printf \"\u0001\u007f\ud83d\" > a.bin"}' silent/0
e "F6 git with truncated emoji message"   git-safety Bash '{"command":"git commit -m \"ok \ud83d\""}' silent/0

# --- other channels ---
PAT='gh''p_a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8'
o() { rm -rf "$TMP/h"; mkdir -p "$TMP/h/.claude/supercharger/scope"; printf '%s' "$2" | HOME="$TMP/h" "$BASH" "$REPO_DIR/hooks/$1.sh" >"$TMP/o" 2>"$TMP/e"; echo $?; }
begin_test "C1 prompt-secret-guard blocks a prompt holding a truncated emoji"
[ "$(o prompt-secret-guard '{"session_id":"s","cwd":"/tmp","hook_event_name":"UserPromptSubmit","prompt":"use '"$PAT"' \ud83d"}')" = 2 ] && pass || fail "not blocked"
begin_test "C2 output-secrets-scanner reports a secret beside a truncated emoji"
[ "$(o output-secrets-scanner '{"session_id":"s","cwd":"/tmp","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"x"},"tool_response":{"stdout":"'"$PAT"' \ud83d","stderr":""}}')" = 2 ] && pass || fail "silent"
begin_test "C3 display-secret-redactor still redacts"
o display-secret-redactor '{"session_id":"s","cwd":"/tmp","hook_event_name":"MessageDisplay","delta":"key '"$PAT"' done \ud83d"}' >/dev/null
[ -s "$TMP/o" ] && ! grep -q "$PAT" "$TMP/o" && pass || fail "not redacted"

# --- the recorded ask and smart-approve's lookup must agree ---
for c in 'ls \ud800' 'x \ud83d\ude00 \ud800' '\\ud800 \ud800'; do
  begin_test "K: guard-ask key matches the raw PermissionRequest payload: $c"
  P='"session_id":"s1","tool_name":"Bash","tool_input":{"command":"'"$c"'"}}'
  a=$(printf '%s' "{$P" | "$BASH" -c '. "$1/hooks/lib-stdin.sh"; . "$1/hooks/lib-deny.sh"; sc_read_input _INPUT; sc_guard_ask_key "$_INPUT"' _ "$REPO_DIR")
  b=$("$BASH" -c '. "$1/hooks/lib-deny.sh"; sc_guard_ask_key "$2"' _ "$REPO_DIR" "{\"hook_event_name\":\"PermissionRequest\",$P")
  [ -n "$a" ] && [ "$a" = "$b" ] && pass || fail "record=$a lookup=$b"
done

# --- cost and failure ---
mkdir -p "$TMP/bin"; printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/sed"; chmod +x "$TMP/bin/sed"
begin_test "X1 no surrogate escape: the filter is never started"
[ "$(PATH="$TMP/bin:$PATH" "$BASH" -c '. "$1/hooks/lib-stdin.sh"; v="a\\u0041"; sc_fix_surrogates_into v; echo "$? $v"' _ "$REPO_DIR")" = '0 a\u0041' ] && pass || fail "forked or failed"
begin_test "X2 filter failure on a gate asks, never silent"
g=$(printf '%s' '{"tool_input":{"command":"ls \ud800"}}' | PATH="$TMP/bin:$PATH" "$BASH" -c '. "$1/hooks/lib-stdin.sh"; sc_read_input _INPUT; echo PASSED' _ "$REPO_DIR" 2>/dev/null)
case "$g" in *PASSED*) fail "went on: $g" ;; *'"permissionDecision":"ask"'*) pass ;; *) fail "got: $g" ;; esac
begin_test "X3 400 KB with a lone surrogate finishes in time"
big=$(python3 -c 'print("word \\n"*57000+"\\ud800",end="")'); SECONDS=0; sc_fix_surrogates_into big 2>/dev/null
[ "$SECONDS" -le 15 ] && [ "${big: -6}" = '\ufffd' ] && pass || fail "${SECONDS}s tail=${big: -6}"

# --- the permission prompt: smart-approve under an open autopilot window ---
# Each call is tried as plain text, with an unpaired escape, and with raw bytes that are not UTF-8.
ESC=' \ud800'; RAW=$(printf ' \377\376'); CUT=$(printf ' \340')
W="$TMP/proj"; CI="$W/.github/workflows/ci.yml"; mkdir -p "$W/.claude" "${CI%/*}"
printf '{"permissions":{"ask":["Bash(npm publish:*)"]}}\n' > "$W/.claude/settings.json"
pl() {  # pl <tool> <tool_input json>
  printf '{"session_id":"s1","cwd":"%s","hook_event_name":"PermissionRequest","tool_name":"%s","tool_input":%s}' "$W" "$1" "$2"
}
fresh() {  # a new home with a global autopilot window
  rm -rf "$TMP/h"; mkdir -p "$TMP/h/.claude/supercharger/scope" "$TMP/h/.claude/hook-asks"
  echo $(( $(date +%s) + 3600 )) > "$TMP/h/.claude/supercharger/scope/.autopilot-until"
}
HK="$REPO_DIR/hooks"
hk() {  # hk <hook> <payload> [env args...] -> stdout
  local h=$1 p=$2; shift 2
  (cd "$TMP/w" && printf '%s' "$p" | env "$@" HOME="$TMP/h" "$BASH" "$HK/$h.sh" 2>/dev/null)
}
allowed() { case "$1" in *'"behavior":"allow"'*) return 0 ;; esac; return 1; }
no() { begin_test "$1"; local o; o=$(hk smart-approve "$2"); allowed "$o" && fail "approved" || pass; }
yes_() { begin_test "$1"; local o; o=$(hk smart-approve "$2"); allowed "$o" && pass || fail "not approved"; }
S="$TMP/h/.claude/supercharger/scope"
for k in plain escape raw cut; do
  case $k in plain) x='' ;; escape) x=$ESC ;; raw) x=$RAW ;; cut) x=$CUT ;; esac
  fresh; echo $(( $(date +%s) + 3600 )) > "$S/.strict-until-s1"
  no "A1 $k: per-session strict window" "$(pl Bash '{"command":"ls'"$x"'"}')"
  fresh; echo $(( $(date +%s) + 3600 )) > "$S/.autopilot-full"
  printf 'keep\tWrite\t%s/a.txt\n' "$W" > "$TMP/h/.claude/hook-asks/s1"
  no "A2 $k: third-party keep ask" "$(pl Write '{"file_path":"'"$W"'/a.txt","content":"c'"$x"'"}')"
  fresh
  no "A3 $k: project ask rule, hook run from another directory" "$(pl Bash '{"command":"npm publish # a'"$x"'"}')"
  fresh; P=$(pl Edit '{"file_path":"'"$CI"'","old_string":"a","new_string":"b'"$x"'"}')
  g=$(hk critical-infra-guard "${P/PermissionRequest/PreToolUse}")
  begin_test "A4 $k: first CI workflow edit asks"
  case "$g" in *'"permissionDecision":"ask"'*) pass ;; *) fail "got: $g" ;; esac
  no "A4 $k: second CI workflow edit after that ask" "$P"
  fresh
  no "A5 $k: sandbox disable request" "$(pl Bash '{"command":"ls'"$x"'","dangerouslyDisableSandbox":true}')"
done
fresh; yes_ "A6 control: ordinary command"          "$(pl Bash '{"command":"ls -la"}')"
fresh; yes_ "A7 control: valid emoji pair"          "$(pl Bash '{"command":"echo \ud83d\ude00"}')"
fresh; yes_ "A8 control: unpaired escape, harmless" "$(pl Bash '{"command":"echo ok'"$ESC"'"}')"
fresh; yes_ "A9 control: raw emoji"                 "$(pl Bash '{"command":"echo 😀"}')"

# A payload that is not one JSON object is never approved.
nv() {  # nv <label> <payload> [PATH]
  begin_test "$1"; fresh
  local r; r=$(env HOME="$TMP/h" PATH="${3:-$PATH}" "$BASH" -c '. "$1/hooks/lib-smart-approve.sh"; smart_approve_verdict "$2" && echo approved || echo declined' _ "$REPO_DIR" "$2" 2>/dev/null)
  [ "$r" = declined ] && pass || fail "$r"
}
OK_P=$(pl Bash '{"command":"ls"}')
nv "N1 empty payload"            ''
nv "N2 truncated JSON"           "${OK_P%\}}"
nv "N3 not an object"            '["ls"]'
nv "N4 text after the object"    "$OK_P x"
nv "N5 two objects"              "$OK_P$OK_P"
DEEP=$(python3 -c 'print("["*20000+"]"*20000,end="")'); DEEP_P="${OK_P%\}},\"d\":$DEEP}"
nv "N6 nested too deeply"        "$DEEP_P"
NJ="$TMP/nojq"; mkdir -p "$NJ"
for tool in bash cat date grep sed tr head wc cksum cut python3 dirname; do p=$(command -v "$tool") && ln -sf "$p" "$NJ/$tool"; done
nv "N7 jq not installed"         "$OK_P" "$NJ"
mkdir -p "$TMP/jqf"; printf '#!/bin/sh\nexit 1\n' > "$TMP/jqf/jq"; chmod +x "$TMP/jqf/jq"
nv "N8 jq fails"                 "$OK_P" "$TMP/jqf:$PATH"

# --- the two permission hooks when the normaliser cannot run ($TMP/bin holds a failing sed) ---
mkdir -p "$TMP/nolib" "$TMP/note"
cp "$REPO_DIR"/hooks/*.sh "$TMP/nolib/"; rm "$TMP/nolib/lib-stdin.sh"
for tool in osascript notify-send; do printf '#!/bin/sh\necho fired >> "%s/note/fired"\n' "$TMP" > "$TMP/note/$tool"; chmod +x "$TMP/note/$tool"; done
fresh
begin_test "F-A1 smart-approve, filter fails: silent, rc 0"
o=$(hk smart-approve "$(pl Bash '{"command":"echo ok'"$ESC"'"}')" PATH="$TMP/bin:$PATH"); rc=$?
[ -z "$o" ] && [ "$rc" = 0 ] && pass || fail "rc=$rc $o"
begin_test "F-A2 smart-approve, library missing: silent, rc 0"
HK="$TMP/nolib"; o=$(hk smart-approve "$(pl Bash '{"command":"ls"}')"); rc=$?; HK="$REPO_DIR/hooks"
[ -z "$o" ] && [ "$rc" = 0 ] && pass || fail "rc=$rc $o"
np() {  # np <label> <yes|no: notified> <command> [PATH prefix]
  begin_test "$1"; fresh; rm -f "$TMP/note/fired"
  hk notify-permission "$(pl Bash '{"command":"'"$3"'"}')" -u SUPERCHARGER_NO_NOTIFY PATH="${4:+$4:}$TMP/note:$PATH" >/dev/null
  local n=no; [ -f "$TMP/note/fired" ] && n=yes; [ "$n" = "$2" ] && pass || fail "notified=$n"
}
np "F-N1 notify: approved call stays quiet"       no  "echo ok$ESC"
# Here only the normaliser's sed call fails: the notification itself needs sed.
mkdir -p "$TMP/bin2"; printf '#!/bin/sh\n[ "$1" = -E ] && exit 1\nexec %s "$@"\n' "$(command -v sed)" > "$TMP/bin2/sed"; chmod +x "$TMP/bin2/sed"
np "F-N2 notify: filter fails, still notifies"    yes "echo ok$ESC" "$TMP/bin2"
HK="$TMP/nolib"; np "F-N3 notify: library missing, still notifies" yes "ls"; HK="$REPO_DIR/hooks"

# --- other callers of the normaliser ---
begin_test "M1 package-credibility-guard reads a command holding an unpaired escape"
mkdir -p "$TMP/pc"; cp "$REPO_DIR"/hooks/*.sh "$TMP/pc/"; printf 'print("stub report")\n' > "$TMP/pc/package-credibility.py"
fresh; HK="$TMP/pc"; o=$(hk package-credibility-guard "$(pl Bash '{"command":"npm install x'"$ESC"'"}')"); HK="$REPO_DIR/hooks"
case "$o" in *'stub report'*) pass ;; *) fail "got: $o" ;; esac
begin_test "M2 warn-only read reports a filter failure"
o=$(printf '%s' '{"a":"\ud800"}' | env HOME="$TMP/h" PATH="$TMP/bin:$PATH" "$BASH" -c '. "$1/hooks/lib-stdin.sh"; sc_read_input_warn V myhook; printf "%s" "$V"' _ "$REPO_DIR" 2>&1)
case "$o" in *'myhook: payload normalisation failed'*'{"a":"\ud800"}'*) pass ;; *) fail "got: $o" ;; esac
fx() {  # fx <value> -> "<rc> same|changed"
  "$BASH" -c '. "$1/hooks/lib-stdin.sh"; v=$2; o=$v; sc_fix_surrogates_into v; r=$?; [ "$v" = "$o" ] && echo "$r same" || echo "$r changed"' _ "$REPO_DIR" "$1" 2>/dev/null
}
for b in 1 2; do
  c=$(printf "\\00$b")
  begin_test "M3 raw byte 00$b beside an escape: reported as undecodable, unchanged"
  got=$(fx "a$c \\ud800"); [ "$got" = '1 same' ] && pass || fail "got $got"
  begin_test "M4 raw byte 00$b without a surrogate escape: unaffected"
  got=$(fx "a$c \\u0041"); [ "$got" = '0 same' ] && pass || fail "got $got"
done
begin_test "M5 gate filter failure asks, once"
fresh
printf '%s' "$(pl Bash '{"command":"ls'"$ESC"'"}')" | env HOME="$TMP/h" PATH="$TMP/bin:$PATH" "$BASH" -c 'set -euo pipefail; . "$1/hooks/lib-stdin.sh"; sc_read_input _INPUT' _ "$REPO_DIR" >"$TMP/o" 2>/dev/null
grep -q '"permissionDecision":"ask"' "$TMP/o" && [ "$(wc -l < "$TMP/o")" -eq 1 ] && pass || fail "no single ask"
# Valid pair, literal backslash-u and lone low surrogate: jq reads these, so only the filter's own result can stop them.
m6() { printf '%s' "$1" | env HOME="$TMP/h" SUPERCHARGER_STATE="$TMP/h6" PATH="$2" bash "$REPO_DIR/hooks/smart-approve.sh" 2>/dev/null; }
for e in '\ud83d\ude00' '\\ud83d' '\ude00'; do
  rm -rf "$TMP/h6"; mkdir -p "$TMP/h6/scope"; echo $(( $(date +%s) + 600 )) > "$TMP/h6/scope/.autopilot-until"
  P6=$(pl Bash '{"command":"ls '"$e"'"}')
  begin_test "M6 $e: approval side with a failing filter does not approve (control: it approves with a working one)"
  case "$(m6 "$P6" "$PATH")" in *'"allow"'*) [ -z "$(m6 "$P6" "$TMP/bin:$PATH")" ] && pass || fail "approved with a broken filter" ;; *) fail "control: autopilot did not approve" ;; esac
  begin_test "M7 $e: filter fails in the gate only -> its ask is not auto-approved a moment later"
  printf '%s' "$P6" | env HOME="$TMP/h" SUPERCHARGER_STATE="$TMP/h6" PATH="$TMP/bin:$PATH" "$BASH" -c 'set -euo pipefail; . "$1/hooks/lib-stdin.sh"; sc_read_input _INPUT' _ "$REPO_DIR" >"$TMP/o" 2>/dev/null
  grep -q '"permissionDecision":"ask"' "$TMP/o" && [ -z "$(m6 "$P6" "$PATH")" ] && pass || fail "auto-approved"
done

rm -rf "$TMP"
report
