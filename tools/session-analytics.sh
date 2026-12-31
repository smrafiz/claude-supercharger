#!/usr/bin/env bash
# Claude Supercharger — Session Analytics
# Usage: bash tools/session-analytics.sh [--days N] [--projects PATH]

set -euo pipefail

# Windows python defaults stdout to the ANSI codepage (cp1252) and raises
# UnicodeEncodeError on the box-drawing and arrow characters this tool prints,
# losing ALL of its output. Hooks get this from hooks/lib-paths.sh; tools do not
# reach that file, so they set it themselves. `:=` honours an explicit setting.
: "${PYTHONIOENCODING:=utf-8}"
: "${PYTHONUTF8:=1}"
export PYTHONIOENCODING PYTHONUTF8
# Isolated python3. Run through a symlink there is no ../hooks: use the installed library.
if [ -f "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh" ]; then . "${BASH_SOURCE[0]%/*}/../hooks/lib-paths.sh"
elif [ -f "$HOME/.claude/supercharger/hooks/lib-paths.sh" ]; then . "$HOME/.claude/supercharger/hooks/lib-paths.sh"; fi

DAYS=7
PROJECTS_DIR="$HOME/.claude/projects"
SCOPE_DIR="$HOME/.claude/supercharger/scope"
SHOW_SUBAGENTS=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --days|-d)       DAYS="$2"; shift 2 ;;
    --projects|-p)   PROJECTS_DIR="$2"; shift 2 ;;
    --subagents|-s)  SHOW_SUBAGENTS=true; shift ;;
    --help|-h)
      echo "Usage: bash tools/session-analytics.sh [--days N] [--projects PATH] [--subagents]"
      echo "  --days N        Lookback window in days (default: 7)"
      echo "  --projects PATH Override projects directory (default: ~/.claude/projects/)"
      echo "  --subagents     Show per-agent cost breakdown from subagent JSONL data"
      exit 0 ;;
    *) shift ;;
  esac
done

# v2.27.39: report what was actually inspected when the answer is "nothing".
# There are THREE exits that print "No session data found" — two here and
# one inside the python block below (zero counted sessions). v2.27.38
# instrumented only the second — the Windows runner takes the FIRST, so the
# release produced no new information at all. Both call this now.
_sa_why_empty() {
  [ -n "${SUPERCHARGER_ANALYTICS_DEBUG:-}" ] || [ -n "${CI:-}" ] || return 0
  {
    echo "  projects arg   : ${PROJECTS_DIR}"
    echo "  test -d        : $([ -d "$PROJECTS_DIR" ] && echo yes || echo NO)"
    echo "  test -e        : $([ -e "$PROJECTS_DIR" ] && echo yes || echo NO)"
    echo "  test -r        : $([ -r "$PROJECTS_DIR" ] && echo yes || echo NO)"
    echo "  ls -d          : $(ls -d "$PROJECTS_DIR" 2>&1 | head -1)"
    echo "  subdirs seen   : $(find "$PROJECTS_DIR" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')"
    echo "  jsonl seen     : $(find "$PROJECTS_DIR" -maxdepth 2 -name '*.jsonl' 2>/dev/null | wc -l | tr -d ' ')"
    echo "  jsonl nonempty : $(find "$PROJECTS_DIR" -maxdepth 2 -name '*.jsonl' -not -empty 2>/dev/null | wc -l | tr -d ' ')"
  } >&2
}

# v2.27.43: convert to a native path BEFORE find runs, so every path it emits is
# one python can stat. find is an MSYS binary and resolves /c/... or /tmp/... just
# fine, but the file list it produces is handed to python through an environment
# variable holding MANY paths, and MSYS only rewrites SINGLE-path variables — so
# python received MSYS paths, os.path.getmtime skipped every one of them, and the
# report came back with zero sessions. That is a real defect for Windows users,
# not just the suite: the default projects directory is under $HOME, which Git
# Bash spells /c/Users/... . Converting the root once is cheaper and safer than
# converting N file paths afterwards. No-op wherever cygpath does not exist.
if command -v cygpath >/dev/null 2>&1; then
  PROJECTS_DIR=$(cygpath -m "$PROJECTS_DIR" 2>/dev/null || printf '%s' "$PROJECTS_DIR")
fi

SESSION_SKIP=false
if [ ! -d "$PROJECTS_DIR" ]; then
  if [ "$SHOW_SUBAGENTS" = false ]; then
    echo "No session data found"
    _sa_why_empty
    exit 0
  fi
  SESSION_SKIP=true
fi

# Collect all JSONL files across all project dirs (maxdepth 1 per project = skip subagent subdirs)
FILE_LIST=""
if [ "$SESSION_SKIP" = false ]; then
  while IFS= read -r -d '' proj_dir; do
    proj_slug=$(basename "$proj_dir")
    while IFS= read -r -d '' f; do
      FILE_LIST="${FILE_LIST}${proj_slug}|${f}"$'\n'
    done < <(find "$proj_dir" -maxdepth 1 -name "*.jsonl" -not -empty -print0 2>/dev/null)
  done < <(find "$PROJECTS_DIR" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
fi

if [ -z "$FILE_LIST" ] && [ "$SHOW_SUBAGENTS" = false ]; then
  echo "No session data found"
  _sa_why_empty
  exit 0
fi

if [ -n "$FILE_LIST" ]; then
# A list that starts with a dash-led slug (-x-proj|C:/...) is rewritten by Git
# Bash on its way to native python. The paths are already native: leave it alone.
SC_HOOKS="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")/../hooks" 2>/dev/null && pwd || printf %s "$HOME/.claude/supercharger/hooks")" \
MSYS2_ENV_CONV_EXCL="SUPERCHARGER_FILE_LIST${MSYS2_ENV_CONV_EXCL:+;$MSYS2_ENV_CONV_EXCL}" \
SUPERCHARGER_FILE_LIST="$FILE_LIST" SUPERCHARGER_DAYS="$DAYS" python3 << 'PYEOF'
import os, json, sys, time
from datetime import datetime

PRICE = {
    'input':       3.00,
    'cache_write': 3.75,
    'cache_read':  0.30,
    'output':     15.00,
}

# Model-aware prices from hooks/lib_pricing.py (the table the cost hooks use). The
# flat PRICE above is the fallback when the module is missing.
try:
    import sys as _sys
    if os.environ.get('SC_HOOKS'):   # an empty entry would be the current folder
        _sys.path.insert(0, os.environ['SC_HOOKS'])
    from lib_pricing import usage_cost as _uc, rates as _rt
except Exception:
    _uc = _rt = None

def _price(d, u, t):
    """Add this response's cost and cache saving to t, priced for its own model."""
    if _uc is None:
        return
    m = (d.get('message') or {}).get('model') or ''
    t['cost'] = t.get('cost', 0.0) + _uc(m, u)
    r = _rt(m)
    t['saved'] = t.get('saved', 0.0) + (u.get('cache_read_input_tokens', 0) or 0) / 1e6 * (r[0] - r[3])

days      = int(os.environ.get('SUPERCHARGER_DAYS', '7'))
file_raw  = os.environ.get('SUPERCHARGER_FILE_LIST', '')
cutoff    = time.time() - days * 86400

def slug_to_name(slug):
    path = slug.replace('-', '/')
    return os.path.basename(path.rstrip('/')) or slug

def parse_session(path):
    t = dict(input=0, cache_write=0, cache_read=0, output=0, turns=0)
    ts_start = ''
    seen = set()  # One API response can be written as several transcript lines with the same id and identical usage (2.04x on a real transcript); count each id once.
    try:
        with open(path) as f:
            for line in f:
                try:
                    d = json.loads(line)
                    ts = d.get('timestamp', '')
                    if ts and not ts_start:
                        ts_start = ts
                    if d.get('type') == 'assistant':
                        u = d.get('message', {}).get('usage', {})
                        mid = d.get('message', {}).get('id')
                        if mid and mid in seen:
                            u = None
                        elif mid:
                            seen.add(mid)
                        if u:
                            inp  = u.get('input_tokens', 0)
                            cw   = u.get('cache_creation_input_tokens', 0)
                            cr   = u.get('cache_read_input_tokens', 0)
                            out  = u.get('output_tokens', 0)
                            if inp + cw + cr + out > 0:
                                t['input']       += inp
                                t['cache_write'] += cw
                                t['cache_read']  += cr
                                t['output']      += out
                                t['turns']       += 1
                                _price(d, u, t)
                except:
                    pass
    except:
        pass
    return t, ts_start

def total_cost(t):
    if 'cost' in t:
        return t['cost']
    return (t['input']       / 1e6 * PRICE['input'] +
            t['cache_write'] / 1e6 * PRICE['cache_write'] +
            t['cache_read']  / 1e6 * PRICE['cache_read'] +
            t['output']      / 1e6 * PRICE['output'])

def cache_savings(t):
    if 'saved' in t:
        return t['saved']
    return t['cache_read'] / 1e6 * (PRICE['input'] - PRICE['cache_read'])

def cache_pct(t):
    denom = t['cache_read'] + t['input']
    return int(t['cache_read'] / denom * 100) if denom > 0 else 0

def ts_to_date(ts):
    if not ts:
        return 'unknown'
    try:
        return datetime.fromisoformat(ts.replace('Z', '+00:00')).strftime('%Y-%m-%d')
    except:
        return ts[:10]

def new_row():
    return dict(input=0, cache_write=0, cache_read=0, output=0, turns=0, sessions=0, cost=0.0, saved=0.0)

def add_to(row, t, cost, saved):
    for k in ('input', 'cache_write', 'cache_read', 'output', 'turns'):
        row[k] += t[k]
    row['sessions'] += 1
    row['cost']     += cost
    row['saved']    += saved

by_date    = {}
by_project = {}

# v2.27.43: count what gets dropped. An unstat-able file was silently skipped,
# which is how a report of zero sessions gave no hint that python could not see
# the files at all — the case that cost two releases of guessing.
_n_seen = _n_unstatable = _n_too_old = 0
for line in file_raw.splitlines():
    line = line.strip()
    if not line or '|' not in line:
        continue
    slug, path = line.split('|', 1)
    _n_seen += 1
    try:
        if os.path.getmtime(path) < cutoff:
            _n_too_old += 1
            continue
    except OSError:
        _n_unstatable += 1
        continue
    t, ts_start = parse_session(path)
    if t['turns'] == 0:
        continue
    date = ts_to_date(ts_start)
    name = slug_to_name(slug)
    cost = total_cost(t)
    saved = cache_savings(t)
    if date not in by_date:
        by_date[date] = new_row()
    add_to(by_date[date], t, cost, saved)
    if name not in by_project:
        by_project[name] = new_row()
    add_to(by_project[name], t, cost, saved)

# Grand totals (sum from by_date to avoid double-count)
grand = new_row()
for r in by_date.values():
    for k in ('input', 'cache_write', 'cache_read', 'output', 'turns', 'sessions'):
        grand[k] += r[k]
    grand['cost']  += r['cost']
    grand['saved'] += r['saved']

if grand['sessions'] == 0:
    print('No session data found')
    if os.environ.get('SUPERCHARGER_ANALYTICS_DEBUG') or os.environ.get('CI'):
        sys.stderr.write(
            '  files in list  : %d\n'
            '  unstat-able    : %d   <- python cannot see these paths at all\n'
            '  older than cut : %d\n'
            '  cutoff (days)  : %d\n' % (_n_seen, _n_unstatable, _n_too_old, days))
    sys.exit(0)

label = f"last {days} day{'s' if days != 1 else ''}"

# ── Section 1: Daily Rollup ──────────────────────────────────────────
print()
print(f"  Daily Summary — {label}")
print(f"  {'─'*55}")
print(f"  {'Date':<12}  {'Sessions':>8}   {'Turns':>5}    {'Cost':>6}  {'Saved':>7}   {'Cache%':>6}")
print(f"  {'─'*11}  {'─'*8}   {'─'*5}    {'─'*6}  {'─'*7}   {'─'*6}")

for date in sorted(by_date.keys(), reverse=True):
    r   = by_date[date]
    pct = cache_pct(r)
    print(f"  {date:<12}  {r['sessions']:>8}   {r['turns']:>5}    ${r['cost']:>5.2f}  ${r['saved']:>6.2f}   {pct:>5}%")

print(f"  {'─'*11}  {'─'*8}   {'─'*5}    {'─'*6}  {'─'*7}   {'─'*6}")
print(f"  {'TOTAL':<12}  {grand['sessions']:>8}   {grand['turns']:>5}    ${grand['cost']:>5.2f}  ${grand['saved']:>6.2f}   {cache_pct(grand):>5}%")
print()

# ── Section 2: Per-Project Breakdown ────────────────────────────────
if not by_project:
    sys.exit(0)

W = max((len(n) for n in by_project), default=10) + 2
W = max(W, 20)

print(f"  Per-Project — {label}")
print(f"  {'─'*(W + 42)}")
print(f"  {'Project':<{W}}  {'Sessions':>8}   {'Turns':>5}    {'Cost':>6}   {'Cache%':>6}")
print(f"  {'─'*W}  {'─'*8}   {'─'*5}    {'─'*6}   {'─'*6}")

for name in sorted(by_project.keys(), key=lambda n: by_project[n]['cost'], reverse=True):
    r   = by_project[name]
    pct = cache_pct(r)
    print(f"  {name:<{W}}  {r['sessions']:>8}   {r['turns']:>5}    ${r['cost']:>5.2f}   {pct:>5}%")

print(f"  {'─'*W}  {'─'*8}   {'─'*5}    {'─'*6}   {'─'*6}")
print(f"  {'TOTAL':<{W}}  {grand['sessions']:>8}   {grand['turns']:>5}    ${grand['cost']:>5.2f}   {cache_pct(grand):>5}%")
print()
PYEOF
fi  # end: if FILE_LIST non-empty

if [ "$SHOW_SUBAGENTS" = true ]; then
  SUPERCHARGER_SCOPE_DIR="$SCOPE_DIR" python3 << 'SUBPYEOF'
import os, json, glob, sys
from collections import defaultdict

scope_dir = os.environ.get('SUPERCHARGER_SCOPE_DIR', '')
pattern   = os.path.join(scope_dir, '.subagent-costs-*.jsonl')
files     = glob.glob(pattern)

if not files:
    print("  No subagent data found")
    sys.exit(0)

agents = defaultdict(lambda: dict(calls=0, tokens=0, cost_usd=0.0, duration_s=0.0))

for fpath in files:
    try:
        with open(fpath) as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    d = json.loads(line)
                    name = d.get('agent_name') or d.get('agent_id', 'unknown')
                    agents[name]['calls']      += 1
                    agents[name]['tokens']     += d.get('tokens', 0)
                    agents[name]['cost_usd']   += d.get('cost_usd', 0.0)
                    agents[name]['duration_s'] += d.get('duration_s', 0.0)
                except:
                    pass
    except:
        pass

if not agents:
    print("  No subagent data found")
    sys.exit(0)

W = max((len(n) for n in agents), default=10) + 2
W = max(W, 14)

def fmt_tokens(n):
    return f"{n//1000}K" if n >= 1000 else str(n)

print()
print(f"  Subagent Cost Breakdown")
print(f"  {'─'*(W + 42)}")
print(f"  {'Agent':<{W}}  {'Calls':>5}   {'Tokens':>7}    {'Cost':>7}   {'Avg Time':>8}")
print(f"  {'─'*W}  {'─'*5}   {'─'*7}    {'─'*7}   {'─'*8}")

total_calls = 0
total_tokens = 0
total_cost = 0.0

for name in sorted(agents.keys(), key=lambda n: agents[n]['cost_usd'], reverse=True):
    r    = agents[name]
    avg  = r['duration_s'] / r['calls'] if r['calls'] else 0
    tok  = fmt_tokens(r['tokens'])
    total_calls  += r['calls']
    total_tokens += r['tokens']
    total_cost   += r['cost_usd']
    print(f"  {name:<{W}}  {r['calls']:>5}   {tok:>7}    ${r['cost_usd']:>6.2f}   {avg:>7.0f}s")

print(f"  {'─'*W}  {'─'*5}   {'─'*7}    {'─'*7}   {'─'*8}")
print(f"  {'Total':<{W}}  {total_calls:>5}   {fmt_tokens(total_tokens):>7}    ${total_cost:>6.2f}")
print()
SUBPYEOF
fi
