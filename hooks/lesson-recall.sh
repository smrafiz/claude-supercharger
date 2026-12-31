#!/usr/bin/env bash
# Claude Supercharger — Lesson Recaller (Reflexion Memory)
# Event: UserPromptSubmit | Matcher: (none)
# Injects every rule the user recorded with /sc-learn (newest 10), then tokenizes
# the prompt and adds the top 3 auto-captured lessons by Jaccard overlap
# (threshold 0.35). Auto-lesson output is tier-scaled; user rules print in full.
# Disable: SUPERCHARGER_LESSONS=0
# Tune:    SUPERCHARGER_LESSON_THRESHOLD=0.5  (default 0.35; raise to reduce noise)

set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh"
# shellcheck source=hooks/lib-json-fast.sh
. "${BASH_SOURCE[0]%/*}/lib-json-fast.sh" 2>/dev/null || true

[ "${SUPERCHARGER_LESSONS:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""; _INPUT="${_INPUT%"${_INPUT##*[!$'\n']}"}"
PROJECT_DIR=$(printf '%s\n' "$_INPUT" | jq -r '.cwd // .workspace.current_dir // empty' 2>/dev/null || true); [ -z "$PROJECT_DIR" ] && PROJECT_DIR="$PWD"
init_hook_suppress "$PROJECT_DIR"
check_hook_disabled "lesson-recall" && exit 0
hook_profile_skip "lesson-recall" && exit 0

# Pre-initialised: if lib-json-fast is absent _json_get is undefined, and

# under `set -u` an unset var here is FATAL — which turned a missing lib

# into a fail-CLOSED block. Empty keeps the fail-open contract.

PROMPT=""

_json_get PROMPT prompt "$_INPUT" '.prompt // empty'
if [ -z "$PROMPT" ]; then
  PROMPT=$(printf '%s\n' "$_INPUT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('prompt',''))" 2>/dev/null || echo "")
fi
[ -z "$PROMPT" ] && exit 0

DIR="$PROJECT_DIR"
LESSONS_FILE=""
while [ "$DIR" != "/" ] && [ -n "$DIR" ]; do
  if [ -f "$DIR/.claude/supercharger/lessons.jsonl" ]; then
    LESSONS_FILE="$DIR/.claude/supercharger/lessons.jsonl"
    break
  fi
  # "." and a drive root are their own parent and never reach "/".
  PARENT=$(dirname "$DIR"); [ "$PARENT" = "$DIR" ] && break; DIR="$PARENT"
done
[ -z "$LESSONS_FILE" ] && exit 0

TIER="${SUPERCHARGER_TIER:-standard}"

THRESHOLD="${SUPERCHARGER_LESSON_THRESHOLD:-0.35}"
OUT=$(PROMPT="$PROMPT" LESSONS_FILE="$LESSONS_FILE" TIER="$TIER" THRESHOLD="$THRESHOLD" python3 <<'PYEOF'
import os, re, json

prompt = os.environ.get('PROMPT', '')
path = os.environ.get('LESSONS_FILE', '')
tier = os.environ.get('TIER', 'standard')
try:
    threshold = float(os.environ.get('THRESHOLD', '0.35'))
except ValueError:
    threshold = 0.35

def tokenize(text):
    return {w for w in re.findall(r'[a-zA-Z0-9_]+', text.lower()) if len(w) >= 3}

p_tokens = tokenize(prompt)  # may be empty ("ok") — user rules still apply

scored = []
# v4.1.14: a rule the user recorded with /sc-learn is a standing instruction, not a
# keyword hint, so it is injected on every prompt. Scoring buried it: "always use
# pnpm in this project" scored 0.00 against "add lodash as a dependency" — the one
# moment it applies. Capped, newest last, so a long list cannot flood the context.
rules = []
try:
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                rec = json.loads(line)
            except Exception:
                continue
            if rec.get('source') == 'user-explicit':
                if rec.get('lesson') and rec['lesson'] not in rules:
                    rules.append(rec['lesson'])
                continue
            r_tokens = tokenize(rec.get('recall', ''))
            if not r_tokens or not p_tokens:
                continue
            inter = len(p_tokens & r_tokens)
            union = len(p_tokens | r_tokens)
            score = inter / union if union else 0
            if score >= threshold:
                scored.append((score, rec))
except FileNotFoundError:
    raise SystemExit(0)

scored.sort(key=lambda x: x[0], reverse=True)
top = [r for _, r in scored[:3]]
rules = rules[-10:]
if not top and not rules:
    raise SystemExit(0)

# User rules print in full at every tier: a rule collapsed to a count is not followed.
if rules:
    print('Project rules (recorded by the user):')
    for r in rules:
        print('- ' + r)
if not top:
    raise SystemExit(0)
if tier == 'minimal':
    print('[lessons: ' + str(len(top)) + ' matched]')
elif tier == 'lean':
    for r in top:
        print('- ' + r.get('lesson', ''))
else:
    parts = []
    for r in top:
        block = '- ' + r.get('lesson', '')
        if r.get('fix'):
            block += '\n  fix: ' + r['fix']
        if r.get('files'):
            block += '\n  files: ' + ', '.join(r['files'])
        parts.append(block)
    print('\n'.join(parts))
PYEOF
)

[ -z "$OUT" ] && exit 0

# v2.7.8: jq -Rs replaces a python3 fork for JSON string-escaping on the
# per-prompt path (fires on lesson match); python fallback kept for jq-less hosts.
OUT_JSON=$(printf '%s' "$OUT" | jq -Rs '.' 2>/dev/null \
  || printf '%s' "$OUT" | python3 -c "import sys,json; print(json.dumps(sys.stdin.read()))" 2>/dev/null)
printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":%s}}\n' "$OUT_JSON"
exit 0
