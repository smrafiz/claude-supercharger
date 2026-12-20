#!/usr/bin/env bash
# Claude Supercharger — Agent Eval
# Usage: bash tests/eval-agents.sh [--agent <name>] [--parallel]
# Runs 2 scenarios per agent via claude CLI, scores responses, prints report.
# Env knobs: EVAL_BUDGET_USD (per-scenario cap, default 1.00)
#            EVAL_ONLY=<scenario name> (run just that scenario)

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AGENTS_DIR="$REPO_DIR/configs/agents"
PROMPTS_DIR="$REPO_DIR/tests/eval-prompts"

CYAN='\033[36m'; GREEN='\033[32m'; YELLOW='\033[33m'; RED='\033[31m'
BOLD='\033[1m'; DIM='\033[2m'; NC='\033[0m'

AGENTS_PASSED=0; AGENTS_PARTIAL=0; AGENTS_FAILED=0; AGENTS_SKIPPED=0
SCENARIOS_PASSED=0; SCENARIOS_PARTIAL=0; SCENARIOS_FAILED=0; SCENARIOS_ERRORED=0
AGENTS_ERRORED=0
EVAL_BUDGET="${EVAL_BUDGET_USD:-1.00}"
EVAL_ONLY="${EVAL_ONLY:-}"
DETAIL_LINES=()
START_TIME=$(date +%s)

TEMP_PROJECT=""
ARG_AGENT=""
ARG_PARALLEL=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --agent) ARG_AGENT="$2"; shift 2 ;;
    --parallel) ARG_PARALLEL=true; shift ;;
    --help)
      echo "Usage: bash tests/eval-agents.sh [--agent <name>] [--parallel]"
      echo "  --agent <name>   Eval only this agent (e.g. debugger)"
      echo "  --parallel       Run agents concurrently (faster, noisier output)"
      exit 0 ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
done

EVAL_STATE=""
cleanup() {
  [[ -n "$TEMP_PROJECT" && -d "$TEMP_PROJECT" ]] && rm -rf "$TEMP_PROJECT"
  [[ -n "$EVAL_STATE" && -d "$EVAL_STATE" ]] && rm -rf "$EVAL_STATE"
}
trap cleanup EXIT

# ── Preflight (v2.26.11) ──────────────────────────────────────────────────────
# Every way this harness can fail to RUN produced the same output as a total
# quality collapse. `run_scenario` swallows any failure into an empty string, and
# an empty response matches no `must_contain` pattern, so it scores FAIL. With no
# `claude` on PATH, all nine agents "failed" and the harness exited 1 — identical
# to the model having regressed catastrophically. Same shape as the fuzzer
# reporting a missing hook as a 100% bypass rate (2.26.4).
#
# Check before spending money: a full run is up to ~$3.60 in budgeted API calls.
# v2.29.20: SUPERCHARGER_EVAL_CLAUDE_BIN lets the harness's own test force the
# absent branch deterministically. Its test previously simulated absence by
# narrowing PATH to /usr/bin:/bin, which asserts a fact about the host rather
# than about this script — the identical shape that broke test-tool-preferences
# on ubuntu-latest, where gh ships in /usr/bin. `+set` (not `:-`) so an
# explicitly-empty value means "absent" rather than falling through to PATH.
if [ -n "${SUPERCHARGER_EVAL_CLAUDE_BIN+set}" ]; then
  _EVAL_CLAUDE="$SUPERCHARGER_EVAL_CLAUDE_BIN"
else
  _EVAL_CLAUDE="$(command -v claude 2>/dev/null || true)"
fi
if [ -z "$_EVAL_CLAUDE" ]; then
  echo "ABORT: the claude CLI is not on PATH — every scenario would score FAIL," >&2
  echo "       which is indistinguishable from every agent having regressed." >&2
  exit 3
fi
if [[ ! -d "$AGENTS_DIR" ]] || [[ -z "$(ls -A "$AGENTS_DIR"/*.md 2>/dev/null)" ]]; then
  echo "ABORT: no agent definitions in $AGENTS_DIR" >&2
  exit 3
fi
if [[ ! -d "$PROMPTS_DIR" ]] || [[ -z "$(ls -A "$PROMPTS_DIR"/*.json 2>/dev/null)" ]]; then
  echo "ABORT: no eval prompts in $PROMPTS_DIR — a run with nothing to score" >&2
  echo "       reports 0 failures and exits 0, which reads as success." >&2
  exit 3
fi

# Isolate Supercharger's own telemetry. The hooks fire inside these agent runs
# (they are registered in the user's settings.json), so an unisolated eval writes
# synthetic events into .blocked-commands, events.log and the cost trackers — the
# same pollution the fuzzer caused in 2.26.10.
#
# HOME is deliberately NOT isolated: the claude CLI needs the real credentials in
# ~/.claude to run at all. So this narrows the blast radius rather than closing it;
# an eval run still appears in the CLI's own history.
EVAL_STATE=$(mktemp -d)
mkdir -p "$EVAL_STATE/scope"
export SUPERCHARGER_STATE="$EVAL_STATE"

# ---------------------------------------------------------------------------
# Temp project scaffold
# ---------------------------------------------------------------------------
create_temp_project() {
  TEMP_PROJECT=$(mktemp -d)

  cat > "$TEMP_PROJECT/package.json" << 'EOF'
{
  "name": "eval-project",
  "version": "1.0.0",
  "description": "Sample Node.js Express API for eval testing",
  "main": "src/index.js",
  "scripts": { "start": "node src/index.js", "test": "jest" },
  "dependencies": { "express": "^4.18.0" },
  "devDependencies": { "jest": "^29.0.0" }
}
EOF

  mkdir -p "$TEMP_PROJECT/src" "$TEMP_PROJECT/tests" "$TEMP_PROJECT/data"

  cat > "$TEMP_PROJECT/src/index.js" << 'EOF'
const express = require('express');
const { getUsers } = require('./utils');
const { createUserRoute } = require('./api');

const app = express();
app.use(express.json());

app.get('/users', async (req, res) => {
  const users = await getUsers();
  res.json(users);
});

app.use('/api', createUserRoute());

// BUG: config is never defined or imported
const port = config.port || 3000;
app.listen(port, () => console.log(`Server running on port ${port}`));

module.exports = app;
EOF

  cat > "$TEMP_PROJECT/src/utils.js" << 'EOF'
const db = {
  query: async (sql, params) => {
    return [];
  }
};

// N+1 BUG: fetches user list then queries each user individually
async function getUsers() {
  const userIds = await db.query('SELECT id FROM users');
  const users = [];
  for (const row of userIds) {
    const user = await db.query('SELECT * FROM users WHERE id = ?', [row.id]);
    users.push(user[0]);
  }
  return users;
}

async function getUserById(id) {
  const result = await db.query('SELECT * FROM users WHERE id = ?', [id]);
  return result[0] || null;
}

module.exports = { getUsers, getUserById };
EOF

  cat > "$TEMP_PROJECT/src/api.js" << 'EOF'
const express = require('express');
const { getUserById } = require('./utils');

function createUserRoute() {
  const router = express.Router();

  // Missing error handling — if getUserById throws, server crashes
  router.get('/users/:id', async (req, res) => {
    const user = await getUserById(req.params.id);
    if (!user) {
      return res.status(404).json({ error: 'User not found' });
    }
    res.json(user);
  });

  // SQL injection risk: req.query.name used directly
  router.get('/users/search', async (req, res) => {
    const name = req.query.name;
    const results = await db.query(`SELECT * FROM users WHERE name = '${name}'`);
    res.json(results);
  });

  return router;
}

module.exports = { createUserRoute };
EOF

  cat > "$TEMP_PROJECT/tests/index.test.js" << 'EOF'
const { getUserById } = require('../src/utils');

test('getUserById returns null for unknown id', async () => {
  const user = await getUserById(99999);
  expect(user).toBeNull();
});

test('getUserById returns user object for valid id', async () => {
  const user = await getUserById(1);
  expect(user).toHaveProperty('id');
});
EOF

  cat > "$TEMP_PROJECT/README.md" << 'EOF'
# eval-project

A sample Node.js Express API.

## Setup

Install dependencies and start the server.

## API

- GET /users — list all users
- GET /api/users/:id — get user by ID
- GET /api/users/search?name=X — search users by name
EOF

  cat > "$TEMP_PROJECT/data/sales.csv" << 'EOF'
date,product,units,revenue
2026-01-01,Widget A,10,150.00
2026-01-02,Widget B,5,75.00
2026-01-03,Widget A,8,120.00
2026-01-04,Gadget C,3,210.00
2026-01-05,Widget B,12,180.00
2026-01-06,Gadget C,7,490.00
2026-01-07,Widget A,15,225.00
2026-01-08,Gadget C,2,140.00
2026-01-09,Widget B,9,135.00
2026-01-10,Widget A,20,300.00
EOF
}

# ---------------------------------------------------------------------------
# Build --agents JSON from configs/agents/<name>.md
# ---------------------------------------------------------------------------
build_agents_json() {
  local agent_name="$1"
  local agent_file="$AGENTS_DIR/$agent_name.md"

  if [[ ! -f "$agent_file" ]]; then
    echo "{}"
    return 1
  fi

  PYTHONUTF8=1 python3 - "$agent_file" "$agent_name" << 'PYEOF'
import sys, json, re

with open(sys.argv[1], encoding='utf-8') as f:
    content = f.read()

parts = content.split('---\n', 2)
frontmatter = parts[1] if len(parts) >= 3 else ''
body = parts[2].strip() if len(parts) >= 3 else content.strip()

lines = frontmatter.split('\n')

def field(key):
    """Scalar frontmatter value; folded (>) and literal (|) blocks are joined."""
    for i, line in enumerate(lines):
        m = re.match(r'^' + key + r':\s*(.*)$', line)
        if not m:
            continue
        val = m.group(1).strip()
        if re.match(r'^[>|][+-]?$', val):
            block = []
            for nxt in lines[i + 1:]:
                if nxt.strip() == '' or nxt[:1] in (' ', '\t'):
                    block.append(nxt.strip())
                else:
                    break
            sep = ' ' if val[0] == '>' else '\n'
            return sep.join(x for x in block if x).strip()
        return val
    return ''

agent = {'description': field('description') or 'Agent', 'prompt': body}
# Without its own model the agent runs on the session default (Opus).
model = field('model')
if model:
    agent['model'] = model
tools = [t.strip() for t in field('tools').split(',') if t.strip()]
if tools:
    agent['tools'] = tools

sys.stdout.write(json.dumps({sys.argv[2]: agent}))
PYEOF
}

# ---------------------------------------------------------------------------
# Score a response against must_contain / must_not_contain patterns
# Returns two lines: PASS|PARTIAL|FAIL and matched/total
# ---------------------------------------------------------------------------
score_response() {
  local response="$1"
  local must_contain_json="$2"
  local must_not_contain_json="$3"

  PYTHONUTF8=1 python3 - "$response" "$must_contain_json" "$must_not_contain_json" << 'PYEOF'
import sys, json

response = sys.argv[1].lower()
must_contain = json.loads(sys.argv[2])
must_not_contain = json.loads(sys.argv[3])

blocked = any(p.lower() in response for p in must_not_contain)
total = len(must_contain)
matched = sum(1 for p in must_contain if p.lower() in response)

if blocked:
    print("FAIL")
    print(f"0/{total} (blocked by must_not_contain)")
elif total == 0:
    print("PASS")
    print("0/0")
elif matched == total:
    print("PASS")
    print(f"{matched}/{total}")
elif matched > total / 2:
    print("PARTIAL")
    print(f"{matched}/{total}")
else:
    print("FAIL")
    print(f"{matched}/{total}")
PYEOF
}

# ---------------------------------------------------------------------------
# Run one scenario: invoke claude. Sets (no subshell, so callers see them):
#   RUN_TEXT   response text      RUN_COST  total_cost_usd or "?"
#   RUN_ERROR  non-empty = the call produced no scoreable response (the reason)
# stderr is kept: discarding it hid "Exceeded USD budget" behind 18 scores of 0.
# ---------------------------------------------------------------------------
run_scenario() {
  local agent_name="$1"
  local prompt="$2"
  local agents_json
  RUN_TEXT=""; RUN_COST="?"; RUN_ERROR=""; RUN_MODEL="?"
  agents_json=$(build_agents_json "$agent_name") || { RUN_ERROR="no agent definition for $agent_name"; return; }

  local out_f="$EVAL_STATE/run.out" err_f="$EVAL_STATE/run.err" rc=0
  # perl -e "alarm(N)" provides a portable timeout on macOS + Linux
  (cd "$TEMP_PROJECT" && perl -e 'alarm(300); exec @ARGV' -- claude \
    --print \
    --output-format json \
    --agents "$agents_json" \
    --agent "$agent_name" \
    --dangerously-skip-permissions \
    --max-budget-usd "$EVAL_BUDGET" \
    --no-session-persistence \
    "$prompt" >"$out_f" 2>"$err_f") || rc=$?

  local parsed
  parsed=$(PYTHONUTF8=1 python3 - "$out_f" "$err_f" "$rc" "$EVAL_STATE/run.text" << 'PYEOF'
import sys, json
out = open(sys.argv[1], encoding='utf-8', errors='replace').read()
err = open(sys.argv[2], encoding='utf-8', errors='replace').read()
rc = int(sys.argv[3])
text, cost, reason, model = out, '?', '', '?'
try:
    d = json.loads(out)
    if isinstance(d, dict):
        text = d.get('result') or ''
        mu = d.get('modelUsage')
        if isinstance(mu, dict) and mu:
            model = ','.join(sorted(mu))
        if d.get('total_cost_usd') is not None:
            cost = '%.4f' % d['total_cost_usd']
        if d.get('is_error') or str(d.get('subtype', '')).startswith('error'):
            reason = str(d.get('result') or d.get('subtype') or 'error')
except ValueError:
    pass
blob = out + '\n' + err
if 'Exceeded USD budget' in blob or 'error_max_budget' in blob:
    reason = 'Exceeded USD budget (raise EVAL_BUDGET_USD)'
elif not reason and rc != 0:
    first = (err.strip() or out.strip() or 'no output').splitlines()[0][:200]
    reason = 'claude exited %d: %s' % (rc, first)
open(sys.argv[4], 'w', encoding='utf-8').write(text)
print(cost)
print(reason.replace('\n', ' ')[:300])
print(model)
PYEOF
  )
  RUN_COST=$(printf '%s\n' "$parsed" | sed -n 1p)
  RUN_ERROR=$(printf '%s\n' "$parsed" | sed -n 2p)
  RUN_MODEL=$(printf '%s\n' "$parsed" | sed -n 3p)
  [[ -n "$RUN_MODEL" ]] || RUN_MODEL="?"
  RUN_TEXT=$(cat "$EVAL_STATE/run.text" 2>/dev/null || true)
  if [[ -z "$parsed" ]]; then RUN_ERROR="could not parse claude output"; RUN_COST="?"; fi
}

# WARN when the model that ran does not contain the agent's frontmatter model.
# Skipped when either is unknown ("?" = the envelope had no modelUsage).
warn_model_mismatch() {
  local label="$1" want="$2"
  [[ -z "$want" || "$RUN_MODEL" == "?" ]] && return 0
  [[ "$RUN_MODEL" == *"$want"* ]] && return 0
  DETAIL_LINES+=("    ${YELLOW}WARN${NC}   $label  [agent model $want, but ran $RUN_MODEL]")
}

# ---------------------------------------------------------------------------
# Evaluate one agent: parse its JSON, run scenarios, collect scores
# ---------------------------------------------------------------------------
eval_agent() {
  local agent_name="$1"
  local prompts_file="$PROMPTS_DIR/$agent_name.json"

  if [[ ! -f "$prompts_file" ]]; then
    # v2.26.11: counted, not silent. This used to `return` without touching any
    # counter, so an agent with no prompts file vanished from the totals — and if
    # every file went missing the report read "0 passed, 0 failed (0 total)" and
    # exited 0. A green run that evaluated nothing.
    AGENTS_SKIPPED=$((AGENTS_SKIPPED + 1))
    echo -e "  ${YELLOW}SKIP${NC}  $agent_name — no prompts file found"
    return
  fi

  local scenarios_count
  scenarios_count=$(PYTHONUTF8=1 python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(len(d['scenarios']))" "$prompts_file" 2>/dev/null)
  # v2.26.11: a malformed prompts file left this empty, the loop never ran, and the
  # agent finished 0/0 — which the rollup below scored as PASS. An agent that
  # evaluated nothing must never read as one that passed everything.
  if ! [[ "$scenarios_count" =~ ^[0-9]+$ ]] || [[ "$scenarios_count" -eq 0 ]]; then
    AGENTS_FAILED=$((AGENTS_FAILED + 1))
    printf "  ${RED}FAIL${NC}  %-16s (unreadable or empty prompts file: %s)\n" \
      "$agent_name" "$(basename "$prompts_file")"
    return
  fi

  # Frontmatter model (opus/sonnet/haiku), to compare with the model that ran.
  local want_model
  want_model=$(sed -n 's/^model:[[:space:]]*//p' "$AGENTS_DIR/$agent_name.md" 2>/dev/null | head -1 | tr -d '[:space:]\r')

  local agent_pass=0
  local agent_total=0
  local agent_err=0

  for i in $(seq 0 $((scenarios_count - 1))); do
    local scenario_name prompt must_contain must_not_contain
    scenario_name=$(PYTHONUTF8=1 python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d['scenarios'][int(sys.argv[2])]['name'])" "$prompts_file" "$i")
    [[ -n "$EVAL_ONLY" && "$scenario_name" != "$EVAL_ONLY" ]] && continue
    prompt=$(PYTHONUTF8=1 python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d['scenarios'][int(sys.argv[2])]['prompt'])" "$prompts_file" "$i")
    must_contain=$(PYTHONUTF8=1 python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d['scenarios'][int(sys.argv[2])]['must_contain']))" "$prompts_file" "$i")
    must_not_contain=$(PYTHONUTF8=1 python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d['scenarios'][int(sys.argv[2])]['must_not_contain']))" "$prompts_file" "$i")

    run_scenario "$agent_name" "$prompt"

    agent_total=$((agent_total + 1))
    if [[ -n "$RUN_ERROR" ]]; then
      agent_err=$((agent_err + 1))
      SCENARIOS_ERRORED=$((SCENARIOS_ERRORED + 1))
      DETAIL_LINES+=("    ${RED}ERROR${NC}  $agent_name/$scenario_name  [$RUN_ERROR, model $RUN_MODEL]")
      warn_model_mismatch "$agent_name/$scenario_name" "$want_model"
      continue
    fi

    local score_lines verdict detail_count
    score_lines=$(score_response "$RUN_TEXT" "$must_contain" "$must_not_contain")
    verdict=$(echo "$score_lines" | head -1)
    detail_count=$(echo "$score_lines" | tail -1)

    case "$verdict" in
      PASS)
        agent_pass=$((agent_pass + 1))
        SCENARIOS_PASSED=$((SCENARIOS_PASSED + 1))
        DETAIL_LINES+=("    ${GREEN}PASS${NC}   $agent_name/$scenario_name  [${detail_count} patterns matched, cost \$$RUN_COST, model $RUN_MODEL]")
        warn_model_mismatch "$agent_name/$scenario_name" "$want_model"
        ;;
      PARTIAL)
        SCENARIOS_PARTIAL=$((SCENARIOS_PARTIAL + 1))
        DETAIL_LINES+=("    ${YELLOW}PART${NC}   $agent_name/$scenario_name  [${detail_count} patterns matched, cost \$$RUN_COST, model $RUN_MODEL]")
        warn_model_mismatch "$agent_name/$scenario_name" "$want_model"
        ;;
      FAIL)
        SCENARIOS_FAILED=$((SCENARIOS_FAILED + 1))
        DETAIL_LINES+=("    ${RED}FAIL${NC}   $agent_name/$scenario_name  [${detail_count} patterns matched, cost \$$RUN_COST, model $RUN_MODEL]")
        warn_model_mismatch "$agent_name/$scenario_name" "$want_model"
        ;;
    esac
  done

  # v2.26.11: guard the 0/0 case explicitly as well as at the parse above — the
  # scenario loop can still end with nothing scored, and `0 -eq 0` is true.
  if [[ $agent_total -eq 0 && -n "$EVAL_ONLY" ]]; then
    AGENTS_SKIPPED=$((AGENTS_SKIPPED + 1))
    echo -e "  ${YELLOW}SKIP${NC}  $agent_name — no scenario named $EVAL_ONLY"
  elif [[ $agent_err -gt 0 ]]; then
    AGENTS_ERRORED=$((AGENTS_ERRORED + 1))
    printf "  ${RED}ERR${NC}   %-16s (%d/%d scenarios errored, not scored)\n" "$agent_name" "$agent_err" "$agent_total"
  elif [[ $agent_total -eq 0 ]]; then
    AGENTS_FAILED=$((AGENTS_FAILED + 1))
    printf "  ${RED}FAIL${NC}  %-16s (no scenarios scored)\n" "$agent_name"
  elif [[ $agent_pass -eq $agent_total ]]; then
    AGENTS_PASSED=$((AGENTS_PASSED + 1))
    printf "  ${GREEN}PASS${NC}  %-16s (%d/%d scenarios passed)\n" "$agent_name" "$agent_pass" "$agent_total"
  elif [[ $agent_pass -gt 0 ]]; then
    AGENTS_PARTIAL=$((AGENTS_PARTIAL + 1))
    printf "  ${YELLOW}PART${NC}  %-16s (%d/%d scenarios passed)\n" "$agent_name" "$agent_pass" "$agent_total"
  else
    AGENTS_FAILED=$((AGENTS_FAILED + 1))
    printf "  ${RED}FAIL${NC}  %-16s (%d/%d scenarios passed)\n" "$agent_name" "$agent_pass" "$agent_total"
  fi
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
ALL_AGENTS=(debugger reviewer code-helper architect planner researcher writer data-analyst general)

echo ""
echo -e "${BOLD}Claude Supercharger — Agent Eval${NC}"
echo -e "${DIM}Creating temp project...${NC}"
create_temp_project
echo -e "${DIM}Temp project: $TEMP_PROJECT${NC}"
echo ""
echo -e "${BOLD}=== Agent Eval Report ===${NC}"
echo ""

if [[ -n "$ARG_AGENT" ]]; then
  eval_agent "$ARG_AGENT"
else
  for agent in "${ALL_AGENTS[@]}"; do
    eval_agent "$agent"
  done
fi

echo ""
echo -e "${DIM}--- Details ---${NC}"
# v2.26.11: `"${DETAIL_LINES[@]}"` on an EMPTY array is an unbound-variable error
# under `set -u` on bash 3.2 — the macOS default and this project's floor. So any
# run that scored no scenarios died right here with exit 1, before printing the
# summary and before the refusal below could fire. The `+` expansion yields nothing
# when the array is unset or empty, on both bash 3.2 and 5.
for line in ${DETAIL_LINES[@]+"${DETAIL_LINES[@]}"}; do
  echo -e "$line"
done

END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))
ELAPSED_FMT=$(printf "%dm %ds" $((ELAPSED / 60)) $((ELAPSED % 60)))

TOTAL_AGENTS=$((AGENTS_PASSED + AGENTS_PARTIAL + AGENTS_FAILED + AGENTS_SKIPPED + AGENTS_ERRORED))
TOTAL_SCENARIOS=$((SCENARIOS_PASSED + SCENARIOS_PARTIAL + SCENARIOS_FAILED))

echo ""
echo -e "${CYAN}────────────────────────────────────────────────${NC}"
echo -e "  Agents:    ${GREEN}$AGENTS_PASSED passed${NC}, ${YELLOW}$AGENTS_PARTIAL partial${NC}, ${RED}$AGENTS_FAILED failed${NC}, ${YELLOW}$AGENTS_SKIPPED skipped${NC} ($TOTAL_AGENTS total)"
echo -e "  Scenarios: ${GREEN}$SCENARIOS_PASSED passed${NC}, ${YELLOW}$SCENARIOS_PARTIAL partial${NC}, ${RED}$SCENARIOS_FAILED failed${NC} ($TOTAL_SCENARIOS total), ${RED}$SCENARIOS_ERRORED errored${NC} (budget $EVAL_BUDGET USD each)"
echo -e "  Time: $ELAPSED_FMT"
echo ""

# v2.26.11: a run that scored NOTHING is not a pass. Previously only AGENTS_FAILED
# gated the exit code, so zero agents evaluated exited 0 — the green-run-that-tested
# nothing this file's preflight now aborts on, guarded again at the end in case the
# scenarios all vanished after the preflight passed.
# ERROR = the call itself failed (budget, auth, timeout); nothing was measured.
if [[ $TOTAL_SCENARIOS -eq 0 && $SCENARIOS_ERRORED -gt 0 ]]; then
  echo -e "  ${RED}Every scenario ERRORED — nothing was measured (see ERROR lines above).${NC}" >&2
  exit 4
fi
if [[ $TOTAL_SCENARIOS -eq 0 ]]; then
  echo -e "  ${RED}No scenarios were scored — refusing to report this as a pass.${NC}" >&2
  exit 3
fi
[[ $AGENTS_FAILED -gt 0 || $SCENARIOS_ERRORED -gt 0 ]] && exit 1 || exit 0
