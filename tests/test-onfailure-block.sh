#!/usr/bin/env bash
# onFailure "block" on the core guards (Claude Code 2.1.295+): a guard that crashes,
# times out or prints bad JSON denies the call instead of letting it through. The
# installer writes the field only when the local Claude Code is new enough.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

# Every security guard that replayed clean on real calls (tools/guard-replay.py,
# 2026-10-20: 43,427 runs, 0 failures). Bookkeeping and advisory hooks stay off the
# list: a crash in a cost counter must not block work.
CORE="agent-poisoning-scanner.sh ansi-escape-guard.sh artifact-publish-guard.sh bulk-exfil-guard.sh cloud-cli-destructive-guard.sh code-security-scanner.sh critical-infra-guard.sh env-exec-guard.sh env-file-guard.sh git-config-exec-guard.sh git-remote-guard.sh git-safety.sh harness-tamper-guard.sh human-approval-gate.sh install-script-guard.sh lockfile-integrity-guard.sh mcp-egress-guard.sh memory-write-guard.sh notebook-exec-guard.sh package-source-guard.sh path-guard.sh pth-persistence-guard.sh readonly-guard.sh redirect-clobber-guard.sh safety.sh sendmessage-guard.sh skill-integrity-guard.sh skill-poisoning-scanner.sh test-integrity-guard.sh test-mask-guard.sh webfetch-egress-guard.sh workflow-pwn-guard.sh write-secret-guard.sh"
ADVISORY="budget-cap.sh tool-call-limiter.sh cost-forecast.sh design-context.sh tool-preferences.sh confidence-gate.sh"

emit() { # claude-version ("" = no claude on PATH), override -> sorted hooks carrying onFailure
  local ver="$1" override="$2" bin out
  setup_test_home >/dev/null 2>&1
  mkdir -p "$HOME/.claude"; echo '{}' > "$HOME/.claude/settings.json"
  bin=$(mktemp -d)
  [ -n "$ver" ] && printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$ver" > "$bin/claude" && chmod +x "$bin/claude"
  (
    PATH="$bin:$(dirname "$(command -v python3)"):/usr/bin:/bin"
    [ -n "$override" ] && SUPERCHARGER_ONFAILURE="$override"
    export PATH SUPERCHARGER_ONFAILURE
    source "$REPO_DIR/lib/hooks.sh"
    merge_hooks_into_settings "full" "true"
  ) >/dev/null 2>&1
  out=$(python3 -c "
import json, sys, re
d=json.load(open(sys.argv[1]))['hooks']
s=sorted({re.search(r'([\w-]+\.sh)', h['command']).group(1)
          for es in d.values() for e in es for h in e.get('hooks',[]) if h.get('onFailure')=='block'})
print(' '.join(s))" "$HOME/.claude/settings.json" 2>/dev/null)
  rm -rf "$bin"; teardown_test_home >/dev/null 2>&1
  printf '%s' "$out"
}

echo "=== onFailure block on core guards ==="

begin_test "onFailure: 2.1.295 marks exactly the replayed security guards"
R=$(emit "2.1.295" "")
[ "$R" = "$CORE" ] && pass || fail "got: [$R]"

begin_test "GAP CHECK: no bookkeeping or advisory hook is marked"
R=$(emit "2.1.302" ""); hit=""
for a in $ADVISORY; do case " $R " in *" $a "*) hit="$hit $a" ;; esac; done
[ -z "$hit" ] && pass || fail "marked:$hit"

begin_test "onFailure: a newer build marks them too"
R=$(emit "2.2.10" "")
[ "$R" = "$CORE" ] && pass || fail "got: [$R]"

begin_test "onFailure: 2.1.294 writes no onFailure field"
R=$(emit "2.1.294" "")
[ -z "$R" ] && pass || fail "got: [$R]"

begin_test "onFailure: no claude on PATH writes no onFailure field"
R=$(emit "" "")
[ -z "$R" ] && pass || fail "got: [$R]"

begin_test "onFailure: SUPERCHARGER_ONFAILURE=0 turns it off on a new build"
R=$(emit "2.1.302" "0")
[ -z "$R" ] && pass || fail "got: [$R]"

# --- PreSkillShellCommand registration (Claude Code 2.1.332+) ---
SKILL12="blast-radius-guard.sh bulk-exfil-guard.sh cloud-cli-destructive-guard.sh env-exec-guard.sh git-config-exec-guard.sh git-remote-guard.sh git-safety.sh harness-tamper-guard.sh human-approval-gate.sh package-source-guard.sh readonly-guard.sh safety.sh"
SKILL8="blast-radius-guard.sh bulk-exfil-guard.sh cloud-cli-destructive-guard.sh env-exec-guard.sh git-config-exec-guard.sh harness-tamper-guard.sh readonly-guard.sh safety.sh"

# with_bin <claude-version | "" | junk> <override> <commands...>: runs them in this HOME with a fake claude
with_bin() {
  local ver="$1" override="$2" bin; shift 2
  bin=$(mktemp -d)
  [ -n "$ver" ] && printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$ver" > "$bin/claude" && chmod +x "$bin/claude"
  (
    PATH="$bin:$(dirname "$(command -v python3)"):$(dirname "$(command -v jq)"):/usr/bin:/bin"
    unset SUPERCHARGER_SKILL_SHELL SUPERCHARGER_ONFAILURE
    [ -n "$override" ] && export SUPERCHARGER_SKILL_SHELL="$override"
    export PATH
    source "$REPO_DIR/lib/hooks.sh"
    "$@"
  ) >/dev/null 2>&1
  rm -rf "$bin"
}
merge() { with_bin "$1" "$2" merge_hooks_into_settings "${3:-full}" "true"; }
fresh() { setup_test_home >/dev/null 2>&1; mkdir -p "$HOME/.claude"; echo '{}' > "$HOME/.claude/settings.json"; }
done_home() { teardown_test_home >/dev/null 2>&1; }

# summary -> "absent", or "<count> <matchers> <timeouts> <blocked>|<our script names>"
summary() {
  python3 -c "
import json, re, sys
es = json.load(open(sys.argv[1])).get('hooks', {}).get('PreSkillShellCommand')
ours = [(e.get('matcher'), h) for e in (es or []) for h in e['hooks'] if '#supercharger' in h['command']]
if not ours:
    print('absent'); sys.exit()
print(len(ours), ','.join(sorted({m for m, h in ours})), ','.join(sorted({str(h['timeout']) for m, h in ours})),
      sum(h.get('onFailure') == 'block' for m, h in ours), end='|')
print(' '.join(sorted(re.search(r'([\w-]+\.sh)', h['command']).group(1) for m, h in ours)))
" "$HOME/.claude/settings.json" 2>/dev/null | tr -d '\r'
}
reg() { fresh; merge "$1" "$2" "${3:-full}"; summary; done_home; }
is() { [ "$2" = "$3" ] && { begin_test "$1"; pass; } || { begin_test "$1"; fail "want [$3] got [$2]"; }; }
export SUPERCHARGER_SYNC_TIMEOUT=15   # the default is 60 on Windows
FULL="12 Bash|PowerShell 15 11|$SKILL12"

is "R1 full mode, 2.1.332: 12 entries" "$(reg 2.1.332 "")" "$FULL"
is "R2 safe mode, 2.1.358: 8 entries" "$(reg 2.1.358 "" safe)" "8 Bash|PowerShell 15 7|$SKILL8"
is "R3a 2.1.331: absent" "$(reg 2.1.331 "")" absent
is "R3b 2.1.99: absent" "$(reg 2.1.99 "")" absent
is "R3c no claude: absent" "$(reg "" "")" absent
is "R3d unparsable version: absent" "$(reg nightly "")" absent
is "R4a 2.2.0: 12 entries" "$(reg 2.2.0 "")" "$FULL"
is "R4b 3.0.0: 12 entries" "$(reg 3.0.0 "")" "$FULL"
is "R5a 2.1.331 forced on" "$(reg 2.1.331 1)" "$FULL"
is "R5b 2.1.358 forced off" "$(reg 2.1.358 0)" absent

# user_hook: add the user's own hook on the event
user_hook() {
  python3 -c "
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d.setdefault('hooks', {}).setdefault('PreSkillShellCommand', []).append({'matcher': 'Bash', 'hooks': [{'type': 'command', 'command': '/u/mine.sh'}]})
json.dump(d, open(p, 'w'))" "$HOME/.claude/settings.json"
}
# state -> "<ours>/<user's own>/<tagged hooks anywhere>"
state() {
  python3 -c "
import json, sys
h = json.load(open(sys.argv[1])).get('hooks', {})
cs = [x['command'] for e in h.get('PreSkillShellCommand', []) for x in e['hooks']]
print(sum('#supercharger' in c for c in cs), sum(c == '/u/mine.sh' for c in cs),
      sum('#supercharger' in x.get('command', '') for es in h.values() for e in es for x in e['hooks']) > 0, sep='/')
" "$HOME/.claude/settings.json" 2>/dev/null | tr -d '\r'
}

fresh; user_hook
merge 2.1.358 ""; a=$(state); merge 2.1.331 ""; b=$(state); done_home
is "R6 upgrade adds, downgrade removes, the user's hook stays" "$a $b" "12/1/True 0/1/True"

fresh; merge 2.1.358 ""; merge 2.1.358 ""; a=$(state); done_home
is "R7 merge twice: still 12" "$a" "12/0/True"

fresh; user_hook; merge 2.1.358 ""; a=$(state)
with_bin 2.1.358 "" remove_supercharger_hooks; b=$(state); with_bin 2.1.358 "" remove_supercharger_hooks; c=$(state); done_home
is "R8 uninstall, twice: no tagged hook, the user's stays" "$a $b $c" "12/1/True 0/1/False 0/1/False"
unset SUPERCHARGER_SYNC_TIMEOUT

begin_test "a .host-gates that cannot be written is said out loud"
fresh; mkdir -p "$HOME/.claude/supercharger/.host-gates"
OUT=$( ( source "$REPO_DIR/lib/hooks.sh"; merge_hooks_into_settings full true ) 2>&1 ); rc=$?
done_home
[ "$rc" = 0 ] && [[ "$OUT" == *"WARNING: could not write"*".host-gates"* ]] && pass || fail "rc=$rc $OUT"

# --- an unknown version at a reinstall removes nothing ---
# bin_merge <fake claude script body | ""> [fake timeout body] -> merges; OUT holds the output
bin_merge() {
  local bin; bin=$(mktemp -d)
  [ -z "$1" ] || { printf '#!/bin/sh\n%s\n' "$1" > "$bin/claude"; chmod +x "$bin/claude"; }
  [ -z "${2:-}" ] || { printf '#!/bin/sh\n%s\n' "$2" > "$bin/timeout"; chmod +x "$bin/timeout"; cp "$bin/timeout" "$bin/gtimeout"; }
  OUT=$( ( PATH="$bin:$(dirname "$(command -v python3)"):/usr/bin:/bin"; export PATH
    unset SUPERCHARGER_ONFAILURE; source "$REPO_DIR/lib/hooks.sh"; merge_hooks_into_settings full true ) 2>&1 )
  rm -rf "$bin"
}
# kept -> "<our PreSkillShellCommand entries>/<onFailure marks>/<record>"
kept() {
  python3 -c '
import json, sys
h = json.load(open(sys.argv[1]))["hooks"]
print(sum("#supercharger" in x["command"] for e in h.get("PreSkillShellCommand", []) for x in e["hooks"]),
      sum(x.get("onFailure") == "block" for es in h.values() for e in es for x in e["hooks"]), sep="/", end="")' "$HOME/.claude/settings.json" | tr -d '\r'
  printf '/%s' "$(tr -d '\r' < "$HOME/.claude/supercharger/.host-gates" 2>/dev/null)"
}
GOOD='echo "2.1.358 (Claude Code)"'
ALL="12/45/onfail=1 skillshell=1"
NONE="0/0/onfail=0 skillshell=0"
SAID='Claude Code version unknown: keeping the recorded guard hook gates'
# after_good <label> <claude body> <want state> <line printed: yes|no> [timeout body]
after_good() {
  fresh; bin_merge "$GOOD"; bin_merge "$2" "${5:-}"
  local got said=no; got=$(kept); done_home
  [[ "$OUT" == *"$SAID"* ]] && said=yes
  begin_test "$1"
  [ "$got $said" = "$3 $4" ] && pass || fail "want [$3 $4] got [$got $said] $OUT"
}
after_good "R15a claude answers after the limit: everything kept, and said" "sleep 60; $GOOD" "$ALL" yes
after_good "R15b no claude at all: everything kept, and said" "" "$ALL" yes
after_good "R15c a fast older answer still removes them" 'echo "2.1.200 (Claude Code)"' "$NONE" no
after_good "R15d a version printed with a non-zero exit counts" "$GOOD; exit 1" "$ALL" no
after_good "R15e a timeout that is not coreutils (System32) is not used" "$GOOD" "$ALL" no \
  'echo "ERROR: Invalid syntax." >&2; exit 1'

fresh; bin_merge "$GOOD"; echo 'onfail=1 skill' > "$HOME/.claude/supercharger/.host-gates"; bin_merge ""; got=$(kept); done_home
is "R15f a damaged record counts as none" "$got" "$NONE"
fresh; bin_merge "$GOOD"; export SUPERCHARGER_SKILL_SHELL=0; bin_merge ""; got=$(kept); unset SUPERCHARGER_SKILL_SHELL; done_home
is "R15g a forced variable still wins over the record" "$got" "0/34/onfail=1 skillshell=0"

after_good "R15h a version-like number in an error is not a version" 'echo "error: needs glibc 2.0.17"; exit 1' "$ALL" yes

# --- no record (an update from 4.5.4) and no version: what settings.json holds decides ---
# unrecorded <label> <first claude body> <edit of settings, python> <want state> <line printed: yes|no>
unrecorded() {
  fresh; bin_merge "$2"
  [ -z "$3" ] || python3 -c "
import json, sys
p = sys.argv[1]; d = json.load(open(p)); h = d.setdefault('hooks', {})
$3
json.dump(d, open(p, 'w'))" "$HOME/.claude/settings.json"
  rm -f "$HOME/.claude/supercharger/.host-gates"; bin_merge ""
  local got said=no; got=$(kept); done_home
  [[ "$OUT" == *"$SAID"* ]] && said=yes
  begin_test "$1"
  [ "$got $said" = "$4 $5" ] && pass || fail "want [$4 $5] got [$got $said] $OUT"
}
unrecorded "R16a no record: our marks and skill entries are kept, said, recorded" "$GOOD" "" "$ALL" yes
unrecorded "R16b no record: marks only (4.5.4) are kept" 'echo "2.1.302 (Claude Code)"' "" "0/34/onfail=1 skillshell=0" yes
unrecorded "R16c no record: skill entries only are kept" "$GOOD" \
  "[x.pop('onFailure', None) for es in h.values() for e in es for x in e['hooks']]" "12/0/onfail=0 skillshell=1" yes
unrecorded "R16d no record: a user's own hooks do not count as ours" 'echo "2.1.200 (Claude Code)"' \
  "[h.setdefault(ev, []).append({'matcher': 'Bash', 'hooks': [{'type': 'command', 'command': '/u/mine.sh', 'onFailure': 'block'}]}) for ev in ('PreToolUse', 'PreSkillShellCommand')]" \
  "0/2/onfail=0 skillshell=0" no
export SUPERCHARGER_SKILL_SHELL=0
unrecorded "R16e no record: a forced variable still wins" "$GOOD" "" "0/34/onfail=1 skillshell=0" yes
unset SUPERCHARGER_SKILL_SHELL

fresh; bin_merge "$GOOD"; rm -f "$HOME/.claude/supercharger/.host-gates"
# Git Bash keeps jq and git outside /usr/bin, and the installer stops without them. Not on other systems: the
# folder that holds jq there can hold a real claude too.
_WINBIN=""; case "${OSTYPE:-}" in msys*|cygwin*) _WINBIN=":$(dirname "$(command -v jq)"):$(dirname "$(command -v git)")" ;; esac
_b=$(mktemp -d)
OUT=$(PATH="$_b:$(dirname "$(command -v python3)")$_WINBIN:/usr/bin:/bin" bash "$REPO_DIR/install.sh" --mode full \
  --roles developer --config deploy --settings replace --economy lean 2>&1 </dev/null)
got=$(kept); rm -rf "$_b"; done_home
is "R16f no record: replacing settings.json keeps them too" "$got" "$ALL"

begin_test "onFailure: plugin hooks.json marks exactly the replayed security guards"
R=$(python3 -c "
import json, re, sys
d=json.load(open(sys.argv[1]))['hooks']
print(' '.join(sorted({re.search(r'([\w-]+\.sh)', h['command']).group(1)
  for es in d.values() for e in es for h in e.get('hooks',[]) if h.get('onFailure')=='block'})))" "$REPO_DIR/hooks/hooks.json")
[ "$R" = "$CORE" ] && pass || fail "got: [$R]"

report
