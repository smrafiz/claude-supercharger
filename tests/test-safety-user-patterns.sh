#!/usr/bin/env bash
# safety.sh: what a user's own .allow-patterns and .custom-patterns may change.
# An allowed pattern skips the rule it matched and the questions, never the
# self-modification rule; a custom pattern that does not match changes nothing.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
SAFETY="$REPO_DIR/hooks/safety.sh"
SP_T=$(mktemp -d); trap 'rm -rf "$SP_T"' EXIT

echo "=== safety.sh: allow and custom patterns ==="

rma() { # command expected
  begin_test "safety patterns: allow=make clean: $1 → $2"
  local g st; st=$(mktemp -d "$SP_T/st.XXXXXX"); mkdir -p "$st/scope"; printf 'make clean\n' > "$st/scope/.allow-patterns"
  g=$(printf '%s' "$(CMD="$1" CWD="$REPO_DIR" python3 -c '
import json, os
print(json.dumps({"tool_name": "Bash", "cwd": os.environ["CWD"],
                  "tool_input": {"command": os.environ["CMD"]}}))')" \
    | SUPERCHARGER_STATE="$st" bash "$SAFETY" 2>/dev/null \
    | grep -o '"permissionDecision":"[a-z]*"' | cut -d'"' -f4)
  [ "${g:-allow}" = "$2" ] && pass || fail "got ${g:-allow}"
}
rma "make clean; rm -rf \$BUILD; sed -i '' 's/a/b/' ~/.claude/settings.json" deny
rma "make clean; rm -rf \$BUILD; echo '{}' > ~/.claude/settings.json"        deny
rma "make clean; rm -rf /; sed -i '' 's/a/b/' ~/.claude/settings.json"       deny
rma "make clean; rm -rf /; echo '{}' > ~/.claude/settings.json"              deny
rma 'make clean; rm -rf $BUILD'                                              allow
rmx() { # cwd('' = none) allow-pattern custom-pattern command expected
  begin_test "safety patterns: [cwd=$1 allow=$2 custom=$3] $4 → $5"
  local g st; st=$(mktemp -d "$SP_T/st.XXXXXX"); mkdir -p "$st/scope"
  [ -z "$2" ] || printf '%s\n' "$2" > "$st/scope/.allow-patterns"
  [ -z "$3" ] || printf '%s\n' "$3" > "$st/scope/.custom-patterns"
  g=$(printf '%s' "$(CMD="$4" CWD="$1" python3 -c '
import json, os
d = {"tool_name": "Bash", "tool_input": {"command": os.environ["CMD"]}}
if os.environ["CWD"]:
    d["cwd"] = os.environ["CWD"]
print(json.dumps(d))')" \
    | SUPERCHARGER_STATE="$st" bash "$SAFETY" 2>/dev/null \
    | grep -o '"permissionDecision":"[a-z]*"' | cut -d'"' -f4)
  [ "${g:-allow}" = "$5" ] && pass || fail "got ${g:-allow}"
}
# A custom pattern that does not match changes nothing.
rmx "$REPO_DIR" ''   'deploy-x' 'cd x; make build'           allow
rmx "$REPO_DIR" ''   'deploy-x' 'rm -rf dist; ls -la'        allow
rmx "$REPO_DIR" ''   'deploy-x' 'cd x; deploy-x now'         deny
rmx "$REPO_DIR" 'zz' 'deploy-x' 'echo zz; rm -rf /'          allow
# A bad custom regex blocks as it did before: exit 2, with no decision object.
begin_test "safety patterns: a bad custom pattern still blocks"
SP_BAD=$(mktemp -d "$SP_T/st.XXXXXX"); mkdir -p "$SP_BAD/scope"; printf 'foo[unclosed\n' > "$SP_BAD/scope/.custom-patterns"
printf '{"tool_name":"Bash","tool_input":{"command":"ls -la; pwd"}}' | SUPERCHARGER_STATE="$SP_BAD" bash "$SAFETY" >/dev/null 2>&1; g=$?
[ "$g" = 2 ] && pass || fail "rc $g"
# No temp file can be written (full disk, imitated with a zero file-size limit):
# a matching custom pattern still blocks.
begin_test "safety patterns: a matching custom pattern blocks when no temp file can be written"
SP_FULL=$(mktemp -d "$SP_T/st.XXXXXX"); mkdir -p "$SP_FULL/scope"; printf 'zz\n' > "$SP_FULL/scope/.custom-patterns"
printf '{"tool_name":"Bash","tool_input":{"command":"zz now"}}' | (trap '' XFSZ; ulimit -f 0; SUPERCHARGER_STATE="$SP_FULL" bash "$SAFETY" >/dev/null 2>&1); g=$?
[ "$g" = 2 ] && pass || fail "rc $g"
# An exemption silences the ask rules too, never the self-modification rule.
rmx "$REPO_DIR" 'pkill -f node' '' 'pkill -f node'                       allow
rmx "$REPO_DIR" 'rm -rf /etc'   '' 'rm -rf /etc; rm -rf /opt/x'          allow
rmx "$REPO_DIR" 'pbpaste'       '' 'pbpaste; mv x ~/.claude/'            deny
rmx "$REPO_DIR" 'rm -rf /etc'   '' "rm -rf /etc; rm -rf /opt/x; echo '{}' > ~/.claude/settings.json" deny

# A deleted folder named by a variable matches no rule, so nothing is exempted there
# and the question of a later command still comes.
rmx "$REPO_DIR" 'make clean' '' 'make clean; rm -rf $BUILD; pkill next-server' ask
# The outside-project check is off on Windows (as in test-hooks.sh).
case "${OSTYPE:-}" in msys*|cygwin*) echo "    (skipped: the outside-project check is off on Windows)" ;; *)
rmx "$REPO_DIR" 'make clean' '' 'make clean; rm -rf $BUILD; rm -rf /opt/x'        ask ;; esac

report
