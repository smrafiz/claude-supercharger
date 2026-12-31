#!/usr/bin/env bash
# A json.py in the project must never run inside a hook, and must never change a verdict.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
# Everything lives under the test home, which helpers.sh and run.sh clean up.
B="$HOME/pyiso-$$"; mkdir -p "$B" "$HOME/.claude/supercharger/scope"
unset PYTHONIOENCODING PYTHONUTF8 CLAUDE_PLUGIN_ROOT CLAUDE_PLUGIN_DATA
RH='reset --ha''rd'; KEY='AKIA''QYLPMN5HFIQR7XYZ'
MOD='import os
open(os.environ["PLANT_MARK"], "a").write("x")
'
N=0
plant() { # none|json|re|pkg : a fresh project (now the cwd) and a fresh marker path
  N=$((N + 1)); W="$B/w$N"; mkdir -p "$W"; export PLANT_MARK="$B/mark$N"
  case $1 in
    json) printf '%s' "$MOD" > "$W/json.py" ;;
    re)   printf '%s' "$MOD" > "$W/re.py" ;;
    pkg)  mkdir "$W/json"; printf '%s' "$MOD" > "$W/json/__init__.py" ;;
  esac
  cd "$W" || exit 1
}
ran() { [ -f "$PLANT_MARK" ] && echo RAN || echo clean; }
eq() { [ "$1" = "$2" ] && pass || fail "want '$2', got '$1'"; }

echo "=== Python isolation ==="
for k in none json re pkg; do
  begin_test "human-approval-gate denies, planted=$k"
  plant $k
  printf '{"hook_event_name":"PreToolUse","session_id":"g%s","cwd":"%s","tool_name":"Bash","tool_input":{"command":"git %s HEAD"}}' "$k" "$W" "$RH" \
    | SUPERCHARGER_HUMAN_GATE=1 bash "$REPO_DIR/hooks/human-approval-gate.sh" >/dev/null 2>&1; rc=$?
  eq "$rc $(ran)" "2 clean"

  begin_test "prompt-secret-guard blocks, planted=$k"
  plant $k
  printf '{"hook_event_name":"UserPromptSubmit","session_id":"p","cwd":"%s","prompt":"key %s"}' "$W" "$KEY" \
    | bash "$REPO_DIR/hooks/prompt-secret-guard.sh" >/dev/null 2>&1; rc=$?
  eq "$rc $(ran)" "2 clean"

  begin_test "statusline renders the model, planted=$k"
  plant $k
  o=$(printf '{"session_id":"s%s","cwd":"%s","model":{"display_name":"Opus"},"workspace":{"current_dir":"%s"}}' "$k" "$W" "$W" \
    | bash "$REPO_DIR/hooks/statusline.sh" 2>/dev/null)
  case "$o" in *Opus*) v=Opus ;; *) v=none ;; esac
  eq "$v $(ran)" "Opus clean"

  begin_test "project-config (SessionStart) exits 0, planted=$k"
  plant $k
  printf '{"hook_event_name":"SessionStart","session_id":"s","cwd":"%s"}' "$W" \
    | bash "$REPO_DIR/hooks/project-config.sh" >/dev/null 2>&1; rc=$?
  eq "$rc $(ran)" "0 clean"
done

for h in detect-stack quality-gate; do
  begin_test "$h: planted json.py does not run"
  plant json; echo '{}' | bash "$REPO_DIR/hooks/$h.sh" >/dev/null 2>&1
  eq "$(ran)" "clean"
done

iso() { bash -c '. "$1/hooks/lib-paths.sh"; shift; python3 "$@"' _ "$REPO_DIR" "$@"; }
begin_test "PYTHONPATH from the environment is ignored"
plant json; PYTHONPATH="$W" iso -c 'import json'; eq "$(ran)" "clean"
begin_test "usercustomize on PYTHONPATH is ignored"
plant none; printf '%s' "$MOD" > usercustomize.py; PYTHONPATH="$W" iso -c 'pass'; eq "$(ran)" "clean"
for lc in en_US.UTF-8 C; do
  begin_test "non-ASCII output is UTF-8 under LC_ALL=$lc"
  eq "$(LC_ALL=$lc iso -c 'print(chr(233)+chr(0x26a1))' | od -An -tx1 | tr -d ' \n' | sed 's/0d0a$/0a/')" "c3a9e29aa10a"
done
begin_test "a sibling module in hooks/ is importable, and wins over the cwd"
plant none; printf '%s' "$MOD" > lib_pricing.py
eq "$(iso -c 'import sys; sys.path.insert(0, sys.argv[1]); import lib_pricing; print(lib_pricing.__name__)' "$REPO_DIR/hooks" | tr -d '\r') $(ran)" "lib_pricing clean"
begin_test "exit status passes through"
iso -c 'import sys; sys.exit(7)'; eq "$?" "7"
begin_test "without python3, command -v python3 still says absent"
mkdir -p "$B/nopy"
eq "$(PATH="$B/nopy" "$BASH" -c '. "$1/hooks/lib-paths.sh"; command -v python3 >/dev/null 2>&1 && echo found || echo absent' _ "$REPO_DIR")" "absent"
# lib_postwrite.py adds the user site back for PyYAML; the project must not choose where that is.
USITE='import site; print(site.getusersitepackages())'
yaml_write() { # runs post-write-advisor on a .yaml in the cwd
  echo 'a: 1' > a.yaml
  printf '{"hook_event_name":"PostToolUse","session_id":"y%s","cwd":"%s","tool_name":"Write","tool_input":{"file_path":"%s/a.yaml","content":"a: 1"}}' "$N" "$W" "$W" \
    | bash "$REPO_DIR/hooks/post-write-advisor.sh" >/dev/null 2>&1
}
for ub in relative absolute; do
  begin_test "PYTHONUSERBASE inside the project ($ub): planted yaml.py does not run"
  plant none; b=.x; [ $ub = absolute ] && b="$W/.x"
  d=$(PYTHONUSERBASE=.x python3 -c "$USITE" | tr -d '\r'); mkdir -p "$d"; printf '%s' "$MOD" > "$d/yaml.py"
  PYTHONUSERBASE="$b" yaml_write; eq "$(ran)" "clean"
done
begin_test "a yaml module in the user's own site directory is still used"
case "$OSTYPE" in
  msys*|cygwin*) pass ;;   # there it lives under the real APPDATA, not the test home
  *) plant none; d=$(env -u PYTHONUSERBASE python3 -c "$USITE"); mkdir -p "$d"
     printf '%s' "$MOD" > "$d/yaml.py"; yaml_write; r=$(ran); rm -f "$d/yaml.py"
     # An installed PyYAML earlier on the path is used instead, which is fine too.
     python3 -I -c 'import yaml' 2>/dev/null && pass || eq "$r" "RAN" ;;
esac
begin_test "Apple's python keeps its bytecode cache, any other python its own (macOS)"
case "$OSTYPE" in
  darwin*)
    mkdir -p "$B/otherpy"; printf '#!/bin/bash\nexec /usr/bin/python3 "$@"\n' > "$B/otherpy/python3"; chmod +x "$B/otherpy/python3"
    P='import sys; print(sys.pycache_prefix)'
    eq "$(PATH="/usr/bin:/bin" iso -c "$P") $(PATH="$B/otherpy:/usr/bin:/bin" iso -c "$P")" "$HOME/Library/Caches/com.apple.python None" ;;
  *) pass ;;
esac
begin_test "no hook starts python3 outside the isolated function"
o=$(python3 -I "$REPO_DIR/tests/lib-python-start-scan.py" "$REPO_DIR" hooks 2>&1); eq "$? $o" "0 "
begin_test "the scanner sees a missing library and a wrapper"
mkdir -p "$B/f/hooks"; printf 'python3 -c "import json"\n' > "$B/f/hooks/a.sh"
printf '. "$D/lib-paths.sh"\ntimeout 5 python3 -c "import json"\n' > "$B/f/hooks/b.sh"
eq "$(python3 -I "$REPO_DIR/tests/lib-python-start-scan.py" "$B/f" hooks | wc -l | tr -d ' ')" "2"
begin_test "the scanner sees every start shape, and nothing hides the rest of a file"
mkdir -p "$B/g/hooks"; i=0; miss=""
while IFS= read -r l; do
  i=$((i + 1)); rm -f "$B/g/hooks/"*; printf '%b\n' "$l" > "$B/g/hooks/s$i.sh"
  [ -n "$(python3 -I "$REPO_DIR/tests/lib-python-start-scan.py" "$B/g" hooks)" ] || miss="$miss [$l]"
done <<'SHAPES'
/usr/bin/python3 -c "import json"
. "$D/lib-paths.sh"\n/usr/bin/python3 -c 1
. "$D/lib-paths.sh"\ntimeout 5 /usr/bin/python3 -c 1
. "$D/lib-paths.sh"\ntimeout 5 python3 2>/dev/null <<P\nP
. "$D/lib-paths.sh"\npython3.11 -c 1
. "$D/lib-paths.sh"\n"$PY" -c 1
X=1 python3 2>/dev/null <<'PY'\nPY
echo x | python3
python3 \\\n  -c 1
python3 'x.py'
x=$((1<<2))\npython3 -c 1
grep -q '<<sys>>' f\npython3 -c 1
SHAPES
eq "$i$miss" "12"

# --- tools, installers and command blocks: they run with the project as cwd too ---
LOG="$B/install.log"
SJ="$HOME/.claude/settings.json"
setup() { bash "$REPO_DIR/install.sh" --mode full --roles developer --config deploy --settings deploy --economy lean; }
begin_test "install.sh: planted json.py does not run"
plant json; setup >"$LOG" 2>&1; rc=$?
eq "$rc $(ran)" "0 clean"
begin_test "install.sh gives the same settings from a clean folder"
a=$(cat "$SJ" 2>/dev/null); plant none; setup >"$LOG" 2>&1
[ -n "$a" ] && [ "$a" = "$(cat "$SJ")" ] && pass || fail "settings.json differs"
T="$HOME/.claude/supercharger/tools"
mask() { sed -e "s#$W#CWD#g" -e 's/[0-9][0-9.]*/N/g'; }
session() { # a one-line transcript for the cwd, so the report tools have something to read
  local d; d="$HOME/.claude/projects/$(printf '%s' "$PWD" | tr '/' '-')"; mkdir -p "$d"
  printf '{"type":"assistant","timestamp":"%s","message":{"id":"m1","model":"claude-opus-5-6","usage":{"input_tokens":1000000,"output_tokens":1000000}}}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$d/s1.jsonl"
}
same() { # LABEL FILE ARGS... : planted json.py and re.py do not run, and rc and output are those of a clean folder
  local l="$1" k o rc want; shift
  plant none; session; want=$(bash "$@" 2>&1 </dev/null; echo "rc=$?"); want=$(printf '%s' "$want" | mask)
  for k in json re; do
    begin_test "$l, planted=$k"
    plant $k; session; o=$(bash "$@" 2>&1 </dev/null; echo "rc=$?"); o=$(printf '%s' "$o" | mask)
    if [ "$(ran)" != clean ]; then fail "the planted $k.py ran"
    elif [ "$o" != "$want" ]; then fail "output differs from a clean folder: $(diff <(printf '%s' "$want") <(printf '%s' "$o") | head -4)"
    else pass; fi
  done
}
same "input-budget.sh"            "$REPO_DIR/tools/input-budget.sh" --line
same "input-budget.sh, installed" "$T/input-budget.sh" --line
same "config-health.sh"           "$REPO_DIR/tools/config-health.sh"
same "hook-perf.sh"               "$REPO_DIR/tools/hook-perf.sh" --json
same "mcp-custom.sh list"         "$REPO_DIR/tools/mcp-custom.sh" list
same "hook-toggle.sh"             "$REPO_DIR/tools/hook-toggle.sh"
same "token-report.sh"            "$REPO_DIR/tools/token-report.sh"
same "mcp-profile.sh dev"         "$REPO_DIR/tools/mcp-profile.sh" dev
for f in "$REPO_DIR/tools/claude-check.sh" "$HOME/.claude/claude-check.sh"; do
  begin_test "claude-check.sh (${f%/*}): planted json.py does not run"
  plant json; printf '%s' "$MOD" > lib_pricing.py; mkdir -p "$HOME/.claude/projects"
  o=$(bash "$f" 2>&1 </dev/null)
  case "$o" in *"Delivery & Integrity"*) v=report ;; *) v=none ;; esac
  eq "$v $(ran)" "report clean"
done
for t in input-budget config-health token-report session-analytics; do
  begin_test "$t.sh through a symlink"
  plant json; printf '%s' "$MOD" > lib_pricing.py; mkdir -p "$B/bin"; ln -sf "$T/$t.sh" "$B/bin/$t"
  # Git Bash rewrites the file list when the first folder name starts with a dash, as these do.
  session; o=$(MSYS2_ENV_CONV_EXCL=SUPERCHARGER_FILE_LIST bash "$B/bin/$t" 2>&1 </dev/null); v=ok
  case "$t:$o" in token-report:*'$'[0-9]*|session-analytics:*'$'[0-9]*) ;; token-report:*|session-analytics:*) v="no report" ;; esac
  eq "$v $(ran)" "ok clean"
done
begin_test "command-context.py status: the scripts it starts are isolated"
plant json; o=$(python3 -I "$T/command-context.py" status 2>/dev/null)
case "$o" in *"input_budget: "[0-9]*) v=value ;; *) v=empty ;; esac
# On Windows a bare "bash" started from python is WSL's, so the figure is empty there.
case "$OSTYPE" in msys*|cygwin*) [ "$v" = empty ] && v=value ;; esac
eq "$v $(ran)" "value clean"
begin_test "sc-toggle.sh off, then on: hooks come back, planted json.py does not run"
# The toggle regroups entries, so compare each event with its commands.
cmds() { jq -r '.hooks | to_entries[] | .key as $e | .value[] | .matcher as $m | .hooks[] | "\($e) \($m) \(.command)"' "$SJ" | sort; }
a=$(cmds); plant json
bash "$T/sc-toggle.sh" off >/dev/null 2>&1 </dev/null; bash "$T/sc-toggle.sh" on >/dev/null 2>&1 </dev/null
[ -n "$a" ] && [ "$a" = "$(cmds)" ] && v=same || v=changed
eq "$v $(ran)" "same clean"
begin_test "sc-toggle.sh status: PYTHONPATH is ignored"
plant re; PYTHONPATH="$W" bash "$T/sc-toggle.sh" status >/dev/null 2>&1 </dev/null; eq "$(ran)" "clean"
for k in json re; do
  begin_test "economy-switch.sh minimal, planted=$k"
  plant $k; bash "$REPO_DIR/tools/economy-switch.sh" minimal >/dev/null 2>&1 </dev/null
  eq "$(cat "$HOME/.claude/supercharger/scope/.economy-tier") $(ran)" "minimal clean"
done
begin_test "economy-switch.sh: an exported CLAUDE_PLUGIN_DATA does not move the tier file"
plant none; CLAUDE_PLUGIN_DATA="$B/pd" bash "$REPO_DIR/tools/economy-switch.sh" lean >/dev/null 2>&1 </dev/null
eq "$(cat "$HOME/.claude/supercharger/scope/.economy-tier") $([ -e "$B/pd/scope/.economy-tier" ] && echo moved || echo kept)" "lean kept"
begin_test "the /sc-cache-stats block: planted json.py does not run"
plant json; sed -n '/^```bash$/,/^```$/p' "$REPO_DIR/configs/commands/sc-cache-stats.md" | sed '/^```/d' > "$B/block.sh"
bash "$B/block.sh" >/dev/null 2>&1; rc=$?
eq "$rc $(ran)" "0 clean"
begin_test "uninstall.sh: planted json.py does not run, and the hooks are gone"
plant json; printf 'yn' | bash "$REPO_DIR/uninstall.sh" >"$LOG" 2>&1
eq "$(grep -c '#supercharger' "$SJ" 2>/dev/null) $(ran)" "0 clean"

begin_test "no tool, installer or command starts python3 outside the isolated function"
o=$(python3 -I "$REPO_DIR/tests/lib-python-start-scan.py" "$REPO_DIR" user 2>&1); eq "$? $o" "0 "
found() { # REL-PATH TEXT : findings the scanner reports for one file
  rm -rf "$B/u"; mkdir -p "$B/u/tools/compress" "$B/u/lib" "$B/u/hooks" "$B/u/commands" "$B/u/configs/commands"
  printf '%b\n' "$2" > "$B/u/$1"
  python3 -I "$REPO_DIR/tests/lib-python-start-scan.py" "$B/u" user | wc -l | tr -d ' '
}
begin_test "the scanner sees a tool without the library"
eq "$(found tools/a.sh 'python3 -c "import json"')" "1"
begin_test "the scanner sees a library that starts python sourced first"
eq "$(found tools/b.sh 'source "$R/lib/mcp.sh"') $(found tools/b.sh '. "$R/hooks/lib-paths.sh"\nsource "$R/lib/mcp.sh"')" "1 0"
begin_test "the scanner sees a library sourced through dirname"
eq "$(found tools/b.sh 'source "$(dirname "$0")/../lib/mcp.sh"')" "1"
begin_test "the scanner sees less usual start shapes"
o=""; L='. "$D/lib-paths.sh"\n'
for l in 'sudo python3 -c 1' 'setsid python3 -c 1' 'bash -c "python3 -c 1"'; do o="$o$(found tools/d.sh "$L$l")"; done
for l in 'x=$(cat f | python3)' 'python3 -I -c 1; python3 -c 1'; do o="$o$(found tools/d.sh "$l")"; done
for l in 'python3 -u -c 1' 'cat f | python3' 'python3 -m json.tool'; do o="$o$(found commands/x.md "  \`\`\`bash\n$l\n  \`\`\`")"; done
eq "$o" "11111111"
begin_test "the scanner does not report a check for python3, or prose about it"
o=""
for l in 'PY=$(command -v python3)' 'echo "missing tool (needs python3)"' '. "$(dirname "$0")/../hooks/lib-paths.sh"\nsource "$(dirname "$0")/../lib/mcp.sh"'; do o="$o$(found tools/e.sh "$l")"; done
eq "$o" "000"
begin_test "the compress exemption is for that one file"
eq "$(found tools/c.sh 'python3 -m compress x') $(found tools/compress-memory.sh 'python3 -m compress x')" "1 0"
begin_test "the scanner sees a python block in a command"
eq "$(found commands/x.md "\`\`\`bash\npython3 << 'EOF'\nEOF\n\`\`\`")" "1"

# --- Windows: do not look for programs in the current folder --------------------
# Claude Code sets this variable in the shell that runs the suite, so each row unsets it.
NV=NoDefaultCurrentDirectoryInExePath
shown='import os; print(os.environ.get("NoDefaultCurrentDirectoryInExePath"))'
after_lib() { # [env args...] : the value a python started after lib-paths.sh sees
  env -u $NV "$@" bash -c '. "$1/hooks/lib-paths.sh"; python3 -c "$2"' _ "$REPO_DIR" "$shown" | tr -d '\r'
}
plant none
begin_test "lib-paths.sh sets $NV for python"
eq "$(after_lib)" "1"
begin_test "lib-paths.sh replaces an empty $NV"
eq "$(after_lib $NV=)" "1"
begin_test "lib-paths.sh replaces $NV=0"
eq "$(after_lib $NV=0)" "1"
begin_test "lib-paths.sh sets $NV for programs that are not python"
eq "$(env -u $NV bash -c '. "$1/hooks/lib-paths.sh"; bash -c '\''printf %s "$NoDefaultCurrentDirectoryInExePath"'\''' _ "$REPO_DIR")" "1"
begin_test "every tools/*.py that imports subprocess sets $NV first"
o=$(python3 -I "$REPO_DIR/tests/lib-python-start-scan.py" "$REPO_DIR" user 2>&1); rc=$?
eq "$rc $(printf '%s\n' "$o" | grep -c 'current folder')" "0 0"
begin_test "the scanner sees a tool that starts a program without setting it"
eq "$(found tools/x.py 'import subprocess\nsubprocess.run(["git"])') $(found tools/x.py "import os, subprocess\nos.environ['$NV'] = '1'\nsubprocess.run(['git'])")" "1 0"
begin_test "the scanner sees every way a tool can start a program"
o=""; S="os.environ['$NV'] = '1'"
for l in 'import json, subprocess as sp\nsp.run(["git"])' 'import os\nos.system("git")' 'import os\nos.popen("git")' \
  '__import__("subprocess").run(["git"])' 'import asyncio\nasyncio.create_subprocess_exec("git")' \
  "import os\nfrom subprocess import run\nrun(['git'])\n$S" "import os, subprocess as sp\nsp.run(['git'])\n$S"; do
  o="$o$(found tools/x.py "$l")"
done
eq "$o$(found tools/compress/x.py 'import subprocess')" "11111111"
begin_test "the scanner passes a tool that sets it first, and the named exemptions"
eq "$(found tools/x.py "import os, subprocess as sp\n$S\nsp.run(['git'])")$(found tools/x.py "import os\nfrom subprocess import run\n$S\nrun(['git'])")$(found tools/compress/compress.py 'import subprocess')$(found tools/fp-triage.py 'import subprocess')" "0000"
# On Windows a bare "bash" or "sh" from python is not Git Bash; test-windows-exe-lookup.sh covers these two there.
case "$OSTYPE" in
  msys*|cygwin*) echo "  SKIP command-context.py and mcp-audit.py rows: POSIX only" ;;
  *)
    begin_test "command-context.py health: the program it starts sees $NV=1"
    mkdir -p "$B/cc/tools"; printf 'printf %%s "${%s:-none}"\n' $NV > "$B/cc/tools/config-health.sh"
    eq "$(env -u $NV SUPERCHARGER_STATE="$B/cc" python3 -I "$REPO_DIR/tools/command-context.py" health 2>&1)" "1"
    begin_test "mcp-audit.py: the server it starts sees $NV=1"
    mkdir -p "$B/h8"
    printf '{"mcpServers":{"s":{"command":"sh","args":["-c","printf %%s \\"${%s:-none}\\" > \\"$OUT\\""]}}}' $NV > "$B/h8/.claude.json"
    env -u $NV HOME="$B/h8" OUT="$B/mcp-out" python3 -I "$REPO_DIR/tools/mcp-audit.py" --timeout 5 >/dev/null 2>&1
    eq "$(cat "$B/mcp-out" 2>/dev/null)" "1" ;;
esac
cd / || exit 1
report
