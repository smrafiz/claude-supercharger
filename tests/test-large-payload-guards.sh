#!/usr/bin/env bash
# The content guards give the same verdict for a payload of any size.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
HK="$REPO_DIR/hooks"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null

# mk <guard> <shape> <total bytes> <position> -> $T/in.json (and the published/staged file)
cat > "$T/mk.py" <<'PY'
import json, os, sys
t, guard, shape, n, pos = sys.argv[1:6]; n = int(n)
S = {'secret': 'gh' + 'p_' + 'aB3dE' * 8, 'clean': 'nothing here', 'only': 'it.only("a", f)',
     'hex': '0x' + 'ab12' * 16, 'example': 'AKIA' + 'IOSFODNN7EXAMPLE',
     'trailer': 'Co-Authored-' + 'By: Claude <noreply@anthropic.com>',
     'human': 'Co-Authored-' + 'By: Ann <ann@example.com>', 'harness': '<task-notification>\n' + 'gh' + 'p_' + 'aB3dE' * 8,
     'both': 'gh' + 'p_' + 'aB3dE' * 8}[shape]
line = 'x' * 63 + '\n'
fill = (line * (n // 64 + 1))[:max(0, n - len(S) - 2)]
if pos == 'first': txt = S + '\n' + fill + 'z'
elif pos == 'mid': txt = fill[:len(fill) // 2] + '\n' + S + '\n' + fill[len(fill) // 2:]
elif pos == 'last': txt = fill + 'z\n' + S
else: txt = S                                   # small
if shape == 'both': txt = txt[:-68] + '\n0x' + 'ab12' * 16 + '\n'
if pos != 'small': assert len(txt) == n, (len(txt), n)
d = {'session_id': 's1', 'cwd': t + '/proj'}
def w(name, body): open(os.path.join(t, 'proj', name), 'w', newline='').write(body)
if guard == 'write': d.update(tool_name='Write', tool_input={'file_path': t + '/proj/p.ts', 'content': txt})
elif guard == 'prompt': d.update(hook_event_name='UserPromptSubmit', prompt=txt)
elif guard == 'output': d.update(tool_name='Bash', tool_input={'command': 'cat f'}, tool_response={'stdout': txt})
elif guard == 'display': d.update(hook_event_name='MessageDisplay', delta=txt)
elif guard == 'reply': d.update(tool_name='Artifact', tool_input={'action': 'reply', 'text': txt})
elif guard == 'publish':
    w('p.html', txt); d.update(tool_name='Artifact', tool_input={'action': 'publish', 'file_path': 'p.html'})
elif guard == 'commit':
    w('a.test.ts', txt); d.update(tool_name='Bash', tool_input={'command': 'git commit -m x'})
elif guard == 'message':
    w('a.test.ts', 'a'); d.update(tool_name='Bash', tool_input={'command': "git commit -m 'x\n\n" + txt + "'"})
elif guard == 'amend':
    d.update(tool_name='Bash', tool_input={'command': "git commit --amend -m 'x\n\n" + txt + "'"})
json.dump(d, open(t + '/in.json', 'w'))
PY

# run <guard> -> $V: ask | deny | block (exit 2, no decision) | redact | note | silent
run() {
  local hook rc out pre="${2:-}"
  case "$1" in write) hook=write-secret-guard ;; prompt) hook=prompt-secret-guard ;; output) hook=output-secrets-scanner ;;
    display) hook=display-secret-redactor ;; reply|publish) hook=artifact-publish-guard ;; *) hook=commit-guard ;; esac
  case "$1" in commit|message) (cd "$T/proj" && git init -q -b feat . && git add a.test.ts) >/dev/null 2>&1 ;; esac
  [ "$1" != amend ] || (cd "$T/proj" && git init -q -b feat . && git -c user.name=t -c user.email=t@e.invalid commit -q --allow-empty -m a \
    && git update-ref refs/remotes/origin/feat HEAD) >/dev/null 2>&1
  rm -rf "$T/home"; mkdir -p "$T/home"
  out=$(cd "$T/proj" && { [ "$pre" != nosigpipe ] || trap '' PIPE; } && PATH="${FAKE:+$FAKE:}$PATH" HOME="$T/home" \
    SUPERCHARGER_STATE="$T/home/st" SUPERCHARGER_STDIN_TIMEOUT_S=30 bash "$HK/$hook.sh" < "$T/in.json" 2>/dev/null); rc=$?
  case "$rc:$out" in *'"permissionDecision":"ask"'*) V=ask ;; 2:*'"permissionDecision":"deny"'*) V=deny ;; 2:*) V=block ;;
    0:*displayContent*) V=redact ;; 0:?*) V=note ;; 0:) V=silent ;; *) V="rc$rc" ;; esac
}
ROW=0
row() {  # guard shape size position expected [nosigpipe]
  ROW=$((ROW + 1)); begin_test "content-guards: $1 -> $5 [$ROW]"
  rm -rf "$T/proj"; mkdir -p "$T/proj"; python3 "$T/mk.py" "$T" "$1" "$2" "$3" "$4" || { fail "fixture"; return; }
  run "$1" "${6:-}"; [ "$V" = "$5" ] && pass || fail "got $V"
}

echo "=== content guards: payload verdicts ==="
for g in write:ask prompt:block output:block display:redact reply:deny publish:deny commit:deny; do
  e=${g#*:}; g=${g%:*}
  row $g secret 0 small $e
  for n in 65535 65536 65537 200000; do row $g secret $n first $e; done
  row $g secret 200000 mid $e
  row $g secret 200000 last $e
  row $g clean 200000 first silent
  row $g secret 200000 first $e nosigpipe
done
row commit only 0 small ask
row commit only 200000 first ask
row commit only 200000 last ask
row message trailer 200000 first deny
row message clean 200000 first silent
row prompt hex 200000 first note
row prompt example 200000 first silent
row write secret 1500000 first ask
row amend clean 200000 first ask
SUPERCHARGER_COAUTHOR_GUARD=1; export SUPERCHARGER_COAUTHOR_GUARD
row message human 200000 first deny
unset SUPERCHARGER_COAUTHOR_GUARD
row prompt both 200000 first block
row prompt harness 200000 first note
row output secret 200000 first block
begin_test "content-guards: output -> pattern is recorded"
grep -q 'pattern=[0-9]' "$T/home/st/scope/.scan-alert-s1" 2>/dev/null && pass || fail "no pattern recorded"
row display secret 1500000 first redact

# A check that cannot run is never a clean result. A prompt is allowed, with a visible note.
REAL=$(command -v grep); FAKE="$T/bin"; mkdir -p "$FAKE"
printf '#!/bin/sh\ncase "$*" in *AKIA*|*EVM*) exit 2 ;; esac\nexec "%s" "$@"\n' "$REAL" > "$FAKE/grep"; chmod +x "$FAKE/grep"
for g in write:ask prompt:note output:block reply:deny publish:deny commit:ask display:silent; do
  row "${g%:*}" clean 0 small "${g#*:}"
done
row display secret 0 small redact
printf '#!/bin/sh\ncase "$*" in *describe*) exit 2 ;; esac\nexec "%s" "$@"\n' "$REAL" > "$FAKE/grep"
row commit clean 0 small ask
# Only an early, weaker check cannot run: the staged secret is still denied; without one, ask.
for w in amend anthropic; do
  printf '#!/bin/sh\ncase "$*" in *%s*) exit 2 ;; esac\nexec "%s" "$@"\n' "$w" "$REAL" > "$FAKE/grep"
  row commit secret 0 small deny
  row commit clean 0 small ask
done
# No grep works at all: ask or say so, never claim a finding that nobody made.
printf '#!/bin/sh\nexit 2\n' > "$FAKE/grep"
row message clean 0 small ask
nogrep_bash() { # command -> rc, out
  printf '{"hook_event_name":"PreToolUse","session_id":"ng","cwd":"%s","tool_name":"Bash","tool_input":{"command":"%s"}}' "$T" "$1" > "$T/in.json"
  out=$(PATH="$FAKE:$PATH" HOME="$T/home" SUPERCHARGER_STATE="$T/home/st" bash "$HK/commit-guard.sh" < "$T/in.json" 2>/dev/null); rc=$?
}
begin_test "content-guards: no working grep -> the commit ask says NOT checked, not a trailer"
nogrep_bash "git commit -m x"
case "$out" in *"NOT been fully checked"*) case "$out" in *Co-Authored*) fail "$out" ;; *) pass ;; esac ;; *) fail "$out" ;; esac
begin_test "content-guards: no working grep -> a command without git is not touched"
nogrep_bash 'echo commit'; [ "$rc:$out" = "0:" ] && pass || fail "rc=$rc $out"
begin_test "content-guards: no working grep -> a non-commit git command is not denied"
nogrep_bash 'git log --grep commit'; case "$rc:$out" in 0:*'"deny"'*|2:*) fail "rc=$rc $out" ;; *) pass ;; esac
begin_test "content-guards: no working grep -> output notice says NOT scanned, once per session"
rm -rf "$T/home/st/scope"
printf '{"hook_event_name":"PostToolUse","session_id":"ng","cwd":"%s","tool_name":"Bash","tool_input":{"command":"ls"},"tool_response":{"stdout":"hello world nothing"}}' "$T" > "$T/in.json"
ngo() { PATH="$FAKE:$PATH" HOME="$T/home" SUPERCHARGER_STATE="$T/home/st" bash "$HK/output-secrets-scanner.sh" < "$T/in.json" 2>&1; }
o1=$(ngo); r1=$?; o2=$(ngo); r2=$?
case "$r1:$o1" in 2:*"NOT scanned"*) case "$o1" in *SECURITY*|*matched*) fail "claims a hit: $o1" ;; *) [ "$r2" = 0 ] && [ ! -f "$T/home/st/scope/.scan-alert-ng" ] && pass || fail "second rc=$r2 or alert file" ;; esac ;; *) fail "rc=$r1 $o1" ;; esac
begin_test "content-guards: no working grep and no session id -> every notice is shown"
sed 's/"session_id":"ng",//' "$T/in.json" > "$T/in2.json"; mv "$T/in2.json" "$T/in.json"
ngo >/dev/null; r1=$?; ngo >/dev/null; r2=$?; [ "$r1$r2" = 22 ] && pass || fail "rc $r1 $r2"
FAKE=""

report
