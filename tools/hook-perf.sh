#!/usr/bin/env bash
# Claude Supercharger — Hook Performance Profiler
# Usage: bash tools/hook-perf.sh [--slow] [--days N] [--json]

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

DAYS=1
SLOW=0
JSON=0
AUDIT_DIR="$HOME/.claude/supercharger/audit"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --slow)       SLOW=1; shift ;;
    --json)       JSON=1; shift ;;
    --days|-d)    DAYS="$2"; shift 2 ;;
    --audit)      AUDIT_DIR="$2"; shift 2 ;;
    --help|-h)
      echo "Usage: bash tools/hook-perf.sh [--slow] [--days N] [--json] [--audit DIR]"
      echo "  --slow        Only show hooks averaging >50ms"
      echo "  --days N      Lookback window in days (default: 1)"
      echo "  --json        Machine-readable JSON output"
      echo "  --audit DIR   Override audit directory"
      exit 0 ;;
    *) shift ;;
  esac
done

# The profiling sentinel must be enabled manually so data can accumulate across
# multiple sessions. Previous behavior touched + trap'd it on every /sc-perf run,
# meaning profiling was only ever active for the few seconds the report ran —
# no timing data could ever be captured. Sentinel is now user-controlled:
#   touch ~/.claude/supercharger/scope/.profiling   # start collecting
#   rm    ~/.claude/supercharger/scope/.profiling   # stop collecting
PROFILING_FILE="$HOME/.claude/supercharger/scope/.profiling"
mkdir -p "$(dirname "$PROFILING_FILE")"
if [ ! -f "$PROFILING_FILE" ] && [ "$JSON" = "0" ]; then
  echo "Profiling is OFF. To collect timing data:" >&2
  echo "  touch $PROFILING_FILE" >&2
  echo "Then use Claude normally for a session and re-run this report." >&2
  echo "" >&2
fi

SUPERCHARGER_AUDIT_DIR="$AUDIT_DIR" \
SUPERCHARGER_HOOKS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../hooks" 2>/dev/null && pwd)" \
SUPERCHARGER_DAYS="$DAYS" \
SUPERCHARGER_SLOW="$SLOW" \
SUPERCHARGER_JSON="$JSON" \
python3 << 'PYEOF'
import os, sys, json, glob, time
from collections import defaultdict

audit_dir = os.environ.get('SUPERCHARGER_AUDIT_DIR', '')
days      = int(os.environ.get('SUPERCHARGER_DAYS', '1'))
slow_only = os.environ.get('SUPERCHARGER_SLOW', '0') == '1'
json_out  = os.environ.get('SUPERCHARGER_JSON', '0') == '1'

cutoff = time.time() - days * 86400

# v2.7.70: only report REAL deployed hooks. The audit log can pick up junk — test
# artifacts (a test that sources lib-suppress under .profiling records timing under
# the TEST file's name, e.g. "test-lib-suppress-timing") and records with no hook
# field ("?"). Filter to names that have a matching hooks/<name>.sh, so /sc-perf never
# presents a test file (or noise) as a hook.
hooks_dir = os.environ.get('SUPERCHARGER_HOOKS_DIR', '')
if not hooks_dir and audit_dir:
    hooks_dir = os.path.join(os.path.dirname(audit_dir), 'hooks')  # .../supercharger/{audit,hooks}
def _is_real_hook(name):
    if not name:
        return False
    base = name[:-3] if name.endswith('.sh') else name  # accept "safety" and "safety.sh"
    return os.path.isfile(os.path.join(hooks_dir, base + '.sh'))

# Accumulate: hook -> [elapsed_ms, ...]
totals = defaultdict(list)

if os.path.isdir(audit_dir):
    for path in glob.glob(os.path.join(audit_dir, '*.jsonl')):
        try:
            if os.path.getmtime(path) < cutoff:
                continue
        except OSError:
            continue
        try:
            with open(path) as f:
                for line in f:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        d = json.loads(line)
                        hook = d.get('hook', '')
                        elapsed = d.get('elapsed_ms')
                        if elapsed is not None and _is_real_hook(hook):
                            totals[hook].append(float(elapsed))
                    except (json.JSONDecodeError, TypeError, ValueError):
                        pass
        except OSError:
            pass

if not totals:
    if json_out:
        print(json.dumps({
            "hooks": [],
            "total_overhead_s": 0,
            "total_calls": 0,
            "avg_per_call_ms": 0
        }))
    else:
        label = f"last {days} day{'s' if days != 1 else ''}"
        print(f"Hook Performance Report ({label})")
        print("No hook timing data found")
    sys.exit(0)

# Build rows
rows = []
for hook, samples in totals.items():
    calls    = len(samples)
    avg_ms   = sum(samples) / calls
    total_ms = sum(samples)
    total_s  = round(total_ms / 1000, 1)
    rows.append({
        "hook":    hook,
        "calls":   calls,
        "avg_ms":  round(avg_ms),
        "total_s": total_s,
        "_total_ms": total_ms,
    })

if slow_only:
    rows = [r for r in rows if r["avg_ms"] > 50]

rows.sort(key=lambda r: r["_total_ms"], reverse=True)

total_calls = sum(r["calls"] for r in rows)
total_ms    = sum(r["_total_ms"] for r in rows)
total_s     = round(total_ms / 1000, 1)
avg_per_call= round(total_ms / total_calls) if total_calls else 0

if json_out:
    out = {
        "hooks": [
            {"hook": r["hook"], "calls": r["calls"], "avg_ms": r["avg_ms"], "total_s": r["total_s"]}
            for r in rows
        ],
        "total_overhead_s": total_s,
        "total_calls":      total_calls,
        "avg_per_call_ms":  avg_per_call,
    }
    print(json.dumps(out))
    sys.exit(0)

# Text output
label = f"last {days} day{'s' if days != 1 else ''}"
W = max((len(r["hook"]) for r in rows), default=10)
W = max(W, 30)

SEP = "─" * (W + 30)
print()
print(f"Hook Performance Report ({label})")
print(SEP)
print(f"{'Hook':<{W}}  {'Calls':>6}  {'Avg(ms)':>8}  {'Total(s)':>9}")
print(SEP)

for r in rows:
    print(f"{r['hook']:<{W}}  {r['calls']:>6}  {r['avg_ms']:>8}  {r['total_s']:>9}")

print(SEP)
print(f"Total hook overhead: {total_s}s across {total_calls} calls (avg {avg_per_call}ms/call)")
print()
PYEOF

# On bash < 5 there is no cheap EPOCHREALTIME clock, so the profiler forks python once
# per hook fire to read the time — and that fork's OWN cost lands inside the measured
# avg_ms. The inflation is not uniform: some hooks over-report by 10-60x (observed:
# typecheck 3737ms in the table vs ~63ms measured independently). So on bash 3.2 the
# avg_ms / Total columns can point you at entirely the wrong target.
if [ "$JSON" = "0" ] && [ "${BASH_VERSINFO:-0}" -lt 5 ]; then
  echo "⚠  bash ${BASH_VERSINFO:-?}.x: avg_ms / Total are UNRELIABLE — the profiler's own"
  echo "   per-fire fork is counted, inflating some hooks 10-60x (not a uniform factor)."
  echo "   Rank by the Calls column; measure a specific hook independently before you"
  echo "   optimize it. (bash 5+ uses a fork-free clock and reports accurately.)"
  echo ""
fi
