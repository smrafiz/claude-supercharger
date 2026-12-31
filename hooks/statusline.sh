#!/usr/bin/env bash
# Claude Supercharger — Enhanced Statusline
# Helper: not a registered hook — Rendered by Claude Code as statusLine.command, not by a hook event.
# Registered via: settings.json → statusLine → { type: "command", command: "..." }
# Reads JSON from stdin, outputs 2-line status bar.

set -euo pipefail

# v2.9.2: honor the global kill-switch. When `/sc off` deactivates Supercharger,
# render NOTHING so the status bar looks like plain Claude Code. The statusLine
# command is re-run each turn, so this takes effect immediately; `/sc on` (removes
# the flag) brings the statusline back on the next render. This is why the toggle
# doesn't need to touch the settings.json statusLine key.
# Resolve state/code roots for both installer and plugin runtimes (see lib-paths.sh).
. "${BASH_SOURCE[0]%/*}/lib-paths.sh" 2>/dev/null || true
: "${SUPERCHARGER_STATE:=${CLAUDE_PLUGIN_DATA:-$HOME/.claude/supercharger}}"
: "${SUPERCHARGER_HOME:=${CLAUDE_PLUGIN_ROOT:-$HOME/.claude/supercharger}}"

[ -f "$SUPERCHARGER_STATE/scope/.supercharger-disabled" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""; _INPUT="${_INPUT%"${_INPUT##*[!$'\n']}"}"
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
LIB_DIR="$(cd "$HOOKS_DIR/../lib" && pwd)"

# --- v2.23.45: whole-line render cache -------------------------------------
# Measured: a render costs ~45ms, and it is almost entirely INTERPRETER STARTUP
# (bash + one python3) — not work; the expensive git lookups are already cached
# ~3s inside the python. Claude Code re-runs the statusLine on a 300ms debounce,
# so a burst pays that startup 3-4x/second for a line that barely changes.
# Serve a cached line within the same wall-clock second: repeat renders skip
# python entirely (~45ms -> ~10ms). Worst-case staleness is <1s on a status
# display whose git data is already 3s-stale by design.
# Everything here is a bash builtin — no fork on the cache-hit path, or the
# cache would cost as much as it saves. Fail-open: any problem renders normally.
# Extract "key": "value" tolerating any whitespace after the colon (json.dumps
# emits `"k": "v"`, compact encoders emit `"k":"v"` — must handle both). All
# parameter expansion: no subshell, since $(...) would fork and defeat the point.
_SL_SID=""; _SL_CWD=""
_SL_R="${_INPUT#*\"session_id\"}"
if [ "$_SL_R" != "$_INPUT" ]; then
  _SL_R="${_SL_R#*:}"; _SL_R="${_SL_R#"${_SL_R%%[![:space:]]*}"}"
  case "$_SL_R" in \"*) _SL_R="${_SL_R#\"}"; _SL_SID="${_SL_R%%\"*}" ;; esac
fi
_SL_R="${_INPUT#*\"cwd\"}"
if [ "$_SL_R" != "$_INPUT" ]; then
  _SL_R="${_SL_R#*:}"; _SL_R="${_SL_R#"${_SL_R%%[![:space:]]*}"}"
  case "$_SL_R" in \"*) _SL_R="${_SL_R#\"}"; _SL_CWD="${_SL_R%%\"*}" ;; esac
fi
# $EPOCHSECONDS is fork-free (bash 5+); `date` is one cheap fork on bash 3.2.
# SUPERCHARGER_SL_NOW pins the clock for tests: under heavy load two renders never share a second.
# Model object text (id + display_name) joins the key so a model switch is not served stale.
_SL_MODEL=""
_SL_R="${_INPUT#*\"model\"}"
# shortcut: payloads over 8 KB skip the model key (%% expansion is superlinear on bash 3.2); they still render, just uncached by model.
if [ "${#_INPUT}" -le 8192 ] && [ "$_SL_R" != "$_INPUT" ]; then _SL_MODEL="${_SL_R%%\}*}"; _SL_MODEL="${_SL_MODEL//$'\n'/ }"; fi
_SL_NOW="${SUPERCHARGER_SL_NOW:-${EPOCHSECONDS:-}}"; [ -z "$_SL_NOW" ] && _SL_NOW=$(date +%s 2>/dev/null || echo 0)
_SL_STAMP="${_SL_NOW}|${_SL_CWD}|${_SL_MODEL}"
_SL_CACHE=""
case "$_SL_SID" in
  ''|*[!A-Za-z0-9._-]*) : ;;                       # no/unsafe session id -> no cache
  *) _SL_CACHE="$SUPERCHARGER_STATE/scope/.statusline-cache-$_SL_SID" ;;
esac
if [ -n "$_SL_CACHE" ] && [ -r "$_SL_CACHE" ]; then
  _SL_ALL=""
  IFS= read -r -d '' _SL_ALL < "$_SL_CACHE" 2>/dev/null || true
  if [ -n "$_SL_ALL" ] && [ "${_SL_ALL%%$'\n'*}" = "$_SL_STAMP" ]; then
    printf '%s' "${_SL_ALL#*$'\n'}"
    exit 0
  fi
fi

_SL_OUT=$(SL_INPUT="$_INPUT" SL_LIB_DIR="$LIB_DIR" SL_STATE="$SUPERCHARGER_STATE" python3 <<'PYEOF' || true
import json, subprocess, os, sys, time
sys.path.insert(0, os.environ.get('SL_LIB_DIR', ''))

try:
 raw = os.environ.get('SL_INPUT', '') or '{}'
 try:
     data = json.loads(raw) if raw.strip() else {}
 except Exception:
     data = {}
 if not isinstance(data, dict):
     data = {}

 model = (data.get('model') or {}).get('display_name', '?')
 cwd = (data.get('workspace') or {}).get('current_dir', data.get('cwd', '') or '')
 dirname = os.path.basename(cwd) if cwd else '?'

 cost_data = data.get('cost') or {}
 cost = cost_data.get('total_cost_usd', 0) or 0
 duration_ms = cost_data.get('total_duration_ms', 0) or 0
 # v2.7.35: computed from the real uncommitted diff below (see git section),
 # NOT cost.total_lines_added/removed — that's CC's cumulative session edit
 # count, which never resets and reads misleadingly like a git stat.
 lines_added = 0
 lines_removed = 0
 mins = duration_ms // 60000
 secs = (duration_ms % 60000) // 1000

 ctx = data.get('context_window') or {}
 pct = int(ctx.get('used_percentage', 0) or 0)

 # 2026-11-09: modelSettings.<model id>.autoCompactWindow (set by /autocompact)
 # makes CC compact near that window, while the payload still reports the full
 # one: a 1M model compacted at 348K with the bar at 35 percent. Measure against
 # the effective window instead. Later files win: user, project, project local.
 # 2.1.336+ already counts used_percentage against that window, so only older
 # versions need the lookup.
 try:
     _cc_window = tuple(int(x) for x in str(data.get('version') or '').split('.')[:3]) >= (2, 1, 336)
 except ValueError:
     _cc_window = False
 acw = 0
 try:
     _mid = str((data.get('model') or {}).get('id') or '')
     _keys = [k for k in (_mid, _mid.split('[')[0]) if k]
     _home = os.environ.get('HOME') or os.path.expanduser('~')
     for _f in () if _cc_window else (os.path.join(_home, '.claude', 'settings.json'),
                os.path.join(cwd, '.claude', 'settings.json') if cwd else '',
                os.path.join(cwd, '.claude', 'settings.local.json') if cwd else ''):
         if not _f or not os.path.isfile(_f):
             continue
         with open(_f, encoding='utf-8') as _fh:
             _ms = (json.load(_fh) or {}).get('modelSettings') or {}
         for _k in _keys:
             _v = (_ms.get(_k) or {}).get('autoCompactWindow') if isinstance(_ms, dict) else None
             if isinstance(_v, int) and _v > 0:
                 acw = _v
                 break
 except Exception:
     pass
 _full = int(ctx.get('context_window_size', 0) or 0)
 if acw and (_full == 0 or acw < _full):
     _u0 = ctx.get('current_usage') or {}
     _used0 = sum(int(_u0.get(k, 0) or 0) for k in
                  ('input_tokens', 'cache_read_input_tokens', 'cache_creation_input_tokens'))
     if _used0 > 0:
         pct = min(100, _used0 * 100 // acw)
 else:
     acw = 0

 # v4.1.8: publish the percentage for the hooks that cannot see it.
 # `context_window` rides on the statusLine payload ONLY — no hook event carries
 # it, so adaptive-economy / context-advisor / auto-compact had nothing to read
 # and never fired. hooks/lib-ctx-pct.sh is the reader; see its header for why
 # this is a sidecar and not an upstream field.
 # Guarded independently: a failure here must never cost a statusline render.
 try:
     _sid = data.get('session_id') or ''
     _state = os.environ.get('SL_STATE', '')
     # used_percentage is null before the first API response and again right
     # after /compact. Writing 0 then would read as "context empty" rather than
     # "unknown", so publish nothing until it repopulates.
     if _sid and _state and ctx.get('used_percentage') is not None \
             and all(c.isalnum() or c in '._-' for c in _sid):
         _p = os.path.join(_state, 'scope', '.ctx-pct-' + _sid)
         _t = _p + '.' + str(os.getpid())
         with open(_t, 'w') as _fh:
             _u = ctx.get('current_usage') or {}
             _tok = sum(int(_u.get(k, 0) or 0) for k in
                        ('input_tokens', 'cache_read_input_tokens', 'cache_creation_input_tokens'))
             _fh.write('%d %d %d\n' % (int(time.time()), max(0, min(100, pct)), _tok))
         os.replace(_t, _p)
 except Exception:
     pass

 # Use official context_window_size if available (exact), else derive
 ctx_max = acw or ctx.get('context_window_size', 0) or 0

 # Cumulative session totals
 session_input = ctx.get('total_input_tokens', 0) or 0
 session_output = ctx.get('total_output_tokens', 0) or 0

 # Current context usage (last API call)
 usage = ctx.get('current_usage') or {}
 cache_read = usage.get('cache_read_input_tokens', 0) or 0
 cache_create = usage.get('cache_creation_input_tokens', 0) or 0
 cache_total = cache_read + cache_create
 cache_pct = int((cache_read / cache_total * 100)) if cache_total > 0 else 0

 input_tok = usage.get('input_tokens', 0) or 0
 output_tok = usage.get('output_tokens', 0) or 0

 # Context used = input only (matches used_percentage calculation per docs)
 # used_percentage = input_tokens + cache_creation + cache_read
 ctx_used = input_tok + cache_read + cache_create

 # For display: show session cumulative in/out
 display_input = session_input if session_input > 0 else ctx_used
 display_output = session_output if session_output > 0 else output_tok

 # Fallback: derive max from percentage if not provided
 if ctx_max == 0 and pct > 0 and ctx_used > 0:
     ctx_max = int(ctx_used / (pct / 100))

 # 2.1.336+: the percentage may be of a smaller auto-compact window that no field
 # names. When it disagrees with the full size, work the window out from tokens
 # and percentage, taking the roundest value the whole-number percentage allows.
 if _cc_window and pct > 0 and ctx_used > 0 and ctx_max > 0 and abs(ctx_used * 100 / ctx_max - pct) >= 1:
     if pct >= 100:      # clamped: the window cannot be recovered
         ctx_max = 0
     else:
         _est = ctx_used * 100 / pct
         _lo = ctx_used * 100 / (pct + 1)
         _hi = min(ctx_max, ctx_used * 100 / (pct - 1) if pct > 1 else ctx_max)
         ctx_max = next((w for w in (round(_est / s) * s for s in (100000, 50000, 25000, 10000, 5000, 1000))
                         if _lo <= w <= _hi), min(ctx_max, int(_est)))

 cache_saved = int(cache_read * 0.9) if cache_read > 0 else 0

 # Rate limits (Pro/Max subscribers only)
 rate_limits = data.get('rate_limits') or {}
 five_hour = rate_limits.get('five_hour') or {}
 seven_day = rate_limits.get('seven_day') or {}
 rl_5h_pct = five_hour.get('used_percentage', 0) or 0
 rl_5h_reset = five_hour.get('resets_at', 0) or 0
 rl_7d_pct = seven_day.get('used_percentage', 0) or 0

 # Colors
 CYAN = '\033[36m'
 GREEN = '\033[32m'
 YELLOW = '\033[33m'
 RED = '\033[31m'
 DIM = '\033[2m'
 BOLD = '\033[1m'
 RESET = '\033[0m'

 if pct >= 90:
     bar_color = RED
 elif pct >= 70:
     bar_color = YELLOW
 else:
     bar_color = GREEN

 filled = pct // 5
 empty = 20 - filled
 bar = '\u2588' * filled + '\u2591' * empty

 # v2.7.42 perf: the branch + uncommitted-diff (2 git forks, ~37ms) run on EVERY
 # render — including CC's rapid refresh timer. Cache them in a per-repo scope
 # file. The diff can't key on .git mtime (unstaged edits don't touch it), so the
 # key includes a ~3s time bucket: recompute at most once per bucket, serve cached
 # values to the intervening renders. Staleness is bounded at ~3s (fine for a WIP
 # gauge); branch is always fresh (HEAD mtime is in the key too).
 branch = ''
 wt_label = ''   # 'repo/worktree' when cwd is inside a LINKED worktree
 import time as _t
 try:
     _gdir = os.path.join(cwd or '.', '.git')
     _sig = []
     for _f in ('HEAD', 'index'):
         try: _sig.append(str(int(os.path.getmtime(os.path.join(_gdir, _f)))))
         except Exception: pass
     _key = '|'.join(_sig) + '|' + str(int(_t.time()) // 3)
     _cf = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope',
                        '.statusline-git-' + __import__('hashlib').md5((cwd or '.').encode()).hexdigest()[:8])
     _cached = None
     try:
         with open(_cf) as _f:
             _c = json.load(_f)
         if _c.get('key') == _key:
             _cached = _c
     except Exception:
         _cached = None
     if _cached is not None:
         _br = _cached.get('branch', '')
         if _br:
             branch = f' {DIM}|{RESET} {_br}'
         wt_label = _cached.get('wt', '')
         lines_added += int(_cached.get('added', 0) or 0)
         lines_removed += int(_cached.get('removed', 0) or 0)
     else:
         _br = ''
         try:
             _r = subprocess.run(['git', 'branch', '--show-current'],
                                 capture_output=True, text=True, timeout=2, cwd=cwd or None)
             if _r.returncode == 0:
                 _br = _r.stdout.strip()
         except Exception:
             pass
         # A linked worktree's directory name REPLACES the repo name in `dirname`
         # (basename of cwd), so the statusline read `wt-demo | branch` — neither
         # the parent repo nor the fact that it is a worktree was visible. One
         # extra fork, and only on the cache-miss path: at most once per ~3s
         # bucket, not per render (the whole point of the cache above).
         #
         # --git-common-dir points at the MAIN repo's .git from anywhere in the
         # tree and can come back relative, so resolve it against cwd before
         # comparing. Equal to the toplevel => ordinary checkout, label stays off.
         try:
             _rr = subprocess.run(['git', 'rev-parse', '--git-common-dir', '--show-toplevel'],
                                  capture_output=True, text=True, timeout=2, cwd=cwd or None)
             _ls = _rr.stdout.splitlines() if _rr.returncode == 0 else []
             if len(_ls) >= 2:
                 _main = os.path.dirname(os.path.realpath(os.path.join(cwd or '.', _ls[0])))
                 _top = os.path.realpath(_ls[1])
                 if _main and _top and _main != _top:
                     wt_label = os.path.basename(_main) + '/' + os.path.basename(_top)
         except Exception:
             pass
         _add = _rem = 0
         try:
             _dr = subprocess.run(['git', 'diff', 'HEAD', '--numstat'],
                                  capture_output=True, text=True, timeout=2, cwd=cwd or None)
             if _dr.returncode == 0:
                 for _ln in _dr.stdout.splitlines():
                     _p = _ln.split('\t')
                     if len(_p) >= 2 and _p[0].isdigit() and _p[1].isdigit():
                         _add += int(_p[0]); _rem += int(_p[1])
         except Exception:
             pass
         if _br:
             branch = f' {DIM}|{RESET} {_br}'
         lines_added += _add; lines_removed += _rem
         try:
             with open(_cf + '.tmp', 'w') as _f:
                 json.dump({'key': _key, 'branch': _br, 'wt': wt_label,
                            'added': _add, 'removed': _rem}, _f)
             os.replace(_cf + '.tmp', _cf)
         except Exception:
             pass
 except Exception:
     pass

 # Stack detection — scoped by project directory hash
 stack = ''
 try:
     import hashlib
     from detect_stack import detect_stack
     proj_hash = hashlib.md5(cwd.encode()).hexdigest()[:8] if cwd else 'default'
     cache_path = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope', f'.stack-cache-{proj_hash}')
     if os.path.isfile(cache_path):
         with open(cache_path) as f:
             cached = f.read().strip()
         if cached:
             stack = f' {DIM}|{RESET} ' + cached
     elif cwd:
         s = detect_stack(cwd)
         if s['detected']:
             parts = list(s['language'])
             if s['framework']:
                 parts.append(s['framework'][0])
             stack = f' {DIM}|{RESET} ' + ', '.join(parts)
 except Exception:
     pass

 session_id = data.get('session_id') or 'default'

 # Active agent — prefer supercharger classification over native CC agent type
 agent = ''
 try:
     scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
     agent_name = ''
     for fname in (f'.agent-dispatched-{session_id}', f'.agent-classified-{session_id}'):
         fpath = os.path.join(scope, fname)
         if os.path.isfile(fpath):
             with open(fpath) as f:
                 agent_name = f.read().strip()
             if agent_name:
                 break
     if not agent_name:
         # Fallback: native CC agent field (e.g. subagent context)
         agent_name = (data.get('agent') or {}).get('name', '')
     if agent_name:
         agent_name = ' '.join(w.capitalize() for w in agent_name.replace('-', ' ').replace('_', ' ').split())
         agent = f' {DIM}|{RESET} {DIM}Agent:{RESET} {CYAN}{agent_name}{RESET}'
 except Exception:
     pass

 # Active MCP server
 mcp = ''
 try:
     mcp_path = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope', f'.active-mcp-{session_id}')
     if os.path.isfile(mcp_path):
         mtime = os.path.getmtime(mcp_path)
         if time.time() - mtime < 60:
             with open(mcp_path) as f:
                 mcp_name = f.read().strip()
             if mcp_name:
                 mcp = f' {DIM}|{RESET} {GREEN}MCP: {mcp_name}{RESET}'
 except Exception:
     pass

 # Lines changed
 lines = ''
 if lines_added > 0 or lines_removed > 0:
     lines = f' {DIM}|{RESET} {GREEN}+{lines_added}{RESET}{DIM}/{RESET}{RED}-{lines_removed}{RESET}'

 # Economy tier
 eco = ''
 try:
     scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
     tier_file = os.path.join(scope, '.economy-tier')
     tier_file_fresh = os.path.isfile(tier_file) and (time.time() - os.path.getmtime(tier_file) < 604800)  # 7 days
     if os.path.isfile(tier_file):
         with open(tier_file) as f:
             tier = f.read().strip().lower()
         if tier:
             eco = f' {DIM}|{RESET} {DIM}Eco: {tier.capitalize()}{RESET}'
     if not eco and not tier_file_fresh:
         # Fallback: scan economy.md — only if .economy-tier is missing or very stale
         economy_md = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'rules', 'economy.md')
         if os.path.isfile(economy_md):
             with open(economy_md) as f:
                 for ln in f:
                     if ln.startswith('### Active Tier:'):
                         tier = ln.split(':', 1)[1].strip().split()[0]
                         eco = f' {DIM}|{RESET} {DIM}Eco: {tier}{RESET}'
                         break
 except Exception:
     pass
 # v4.2.0: the output style shapes reply length more than the tier (it changes the
 # system prompt), so show it beside the tier when one is set; the two can disagree.
 try:
     _os = str((data.get('output_style') or {}).get('name') or '')
     if _os and _os.lower() != 'default':
         eco += f' {DIM}· {_os}{RESET}' if eco else f' {DIM}|{RESET} {DIM}Style: {_os}{RESET}'
 except Exception:
     pass

 # Memory restore indicator (shown 5 min after compaction). v2.7.47: per-session
 # file — a global one lit the badge in every concurrent session, not just the
 # one that actually compacted.
 mem = ''
 try:
     mem_file = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope', f'.memory-restored-{session_id}')
     if os.path.isfile(mem_file):
         if time.time() - os.path.getmtime(mem_file) < 300:
             mem = f' {DIM}|{RESET} {CYAN}Mem: Restored{RESET}'
 except Exception:
     pass

 # Scan alert indicator (shown 2 min after scanner fires)
 scan = ''
 try:
     scan_file = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope', f'.scan-alert-{session_id}')
     if os.path.isfile(scan_file):
         if time.time() - os.path.getmtime(scan_file) < 120:
             with open(scan_file) as f:
                 scan_type = f.read().strip().capitalize()
             scan = f' {DIM}|{RESET} \033[33m\u26a0 Scan: {scan_type}{RESET}'
 except Exception:
     pass

 # Autopilot indicator — time-boxed auto-approve window (/sc-autopilot).
 # Shown while active (global or this-session flag) so an open window is never silent.
 auto = ''
 try:
     _ap_scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
     _ap_files = [os.path.join(_ap_scope, '.autopilot-until')]
     if session_id:
         _ap_files.append(os.path.join(_ap_scope, f'.autopilot-until-{session_id}'))
     _ap_now = int(time.time())
     _ap_best = 0
     for _apf in _ap_files:
         try:
             with open(_apf) as f:
                 _u = int((f.read().strip() or '0'))
         except Exception:
             continue
         if _u - _ap_now > _ap_best:
             _ap_best = _u - _ap_now
     if _ap_best > 0:
         # `/sc-autopilot <d> full` also approves guard confirms; say so where it is seen.
         _ap_full = ''
         for _apf in [p.replace('.autopilot-until', '.autopilot-full') for p in _ap_files]:
             try:
                 with open(_apf) as f:
                     if int((f.read().strip() or '0')) > _ap_now:
                         _ap_full = ' (full)'
             except Exception:
                 continue
         auto = f' {DIM}|{RESET} \033[33m⚡ Autopilot{_ap_full}: {_ap_best // 60}m left{RESET}'
 except Exception:
     pass

 # Read-only indicator — time-boxed "look, don't touch" window (/sc-readonly).
 ro = ''
 try:
     _ro_scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
     _ro_files = [os.path.join(_ro_scope, '.readonly-until')]
     if session_id:
         _ro_files.append(os.path.join(_ro_scope, f'.readonly-until-{session_id}'))
     _ro_now = int(time.time())
     _ro_best = 0
     for _rof in _ro_files:
         try:
             with open(_rof) as f:
                 _u = int((f.read().strip() or '0'))
         except Exception:
             continue
         if _u - _ro_now > _ro_best:
             _ro_best = _u - _ro_now
     if _ro_best > 0:
         ro = f' {DIM}|{RESET} \033[33m🔒 Read-only: {_ro_best // 60}m left{RESET}'
 except Exception:
     pass

 # Strict-mode indicator — time-boxed "ask me everything" window (/sc-strict).
 st = ''
 try:
     _st_scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
     _st_files = [os.path.join(_st_scope, '.strict-until')]
     if session_id:
         _st_files.append(os.path.join(_st_scope, f'.strict-until-{session_id}'))
     _st_now = int(time.time())
     _st_best = 0
     for _stf in _st_files:
         try:
             with open(_stf) as f:
                 _u = int((f.read().strip() or '0'))
         except Exception:
             continue
         if _u - _st_now > _st_best:
             _st_best = _u - _st_now
     if _st_best > 0:
         st = f' {DIM}|{RESET} \033[33m🛡 Strict: {_st_best // 60}m left{RESET}'
 except Exception:
     pass

 # Update indicator — persistent, unlike the SessionStart notice which scrolls
 # away after one line. Claude Code surfaces its own updates the same way.
 #
 # Reads a FLAG written by update-check.sh at SessionStart; it does not compare
 # versions here. This renders on every turn, and a colleague has already
 # uninstalled once over perceived slowness, so the render path gets one open()
 # and no arithmetic. install.sh removes the flag, so it disappears the moment
 # the update is actually applied rather than lingering until the next session.
 upd = ''
 try:
     _up_f = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')),
                          '.claude', 'supercharger', 'scope', '.update-available')
     with open(_up_f) as f:
         _up_v = f.read().strip()
     if _up_v:
         upd = f' {DIM}|{RESET} \033[33m⬆ v{_up_v} (run /sc-update){RESET}'
 except Exception:
     pass

 # Line 1: Model, project, branch, stack, eco, mem, scan, autopilot, read-only, strict, agent, mcp, lines
 if wt_label:
     dirname = wt_label
 # 2026-11-23: the session runs on a model from the user's ask list (model-ask-guard.sh).
 _ma_id = (str((data.get('model') or {}).get('id') or '') + ' ' + str(model)).lower()
 _ma_hit = [w for w in (os.environ.get('SUPERCHARGER_MODEL_ASK', 'fable') or '').replace(',', ' ').lower().split() if w in _ma_id]
 if _ma_hit and os.environ.get('SUPERCHARGER_MODEL_ASK_GUARD', '1') != '0':
     model = f'{model}{RESET}{BOLD}{RED} ⚠ {_ma_hit[0]}: switch with /model'
 line1 = f'{CYAN}[{model}]{RESET} {dirname}{branch}{stack}{eco}{upd}{mem}{scan}{auto}{ro}{st}{agent}{mcp}{lines}'

 # Token display
 def fmt_tokens(n):
     if n >= 1_000_000:
         return f'{n/1_000_000:.1f}M'
     elif n >= 1_000:
         return f'{n/1_000:.1f}K'
     return str(n)

 # Context: used/max
 if ctx_max > 0:
     ctx_str = f'{fmt_tokens(ctx_used)}/{fmt_tokens(ctx_max)}'
 elif ctx_used > 0:
     ctx_str = fmt_tokens(ctx_used)
 else:
     ctx_str = ''

 # v2.7.35: dropped the "N in / N out" segment — `in` just duplicated the context
 # figure and `out` was a tiny low-signal number. Context bar + cache% cover it.
 tok_seg = ''

 # Cache health coloring
 if cache_total == 0:
     cache_str = f'{DIM}cache: n/a{RESET}'
 elif cache_read == 0:
     cache_str = f'{DIM}cache: warming{RESET}'
 elif cache_pct < 50:
     cache_str = f'{RED}cache {cache_pct}%{RESET} {DIM}(~{fmt_tokens(cache_saved)} saved){RESET}'
 elif cache_pct < 70:
     cache_str = f'{YELLOW}cache {cache_pct}%{RESET} {DIM}(~{fmt_tokens(cache_saved)} saved){RESET}'
 elif cache_saved > 0:
     cache_str = f'cache {cache_pct}% {DIM}(~{fmt_tokens(cache_saved)} saved){RESET}'
 else:
     cache_str = f'cache {cache_pct}%'

 # 2026-10-15: CC 2.1.251+ sends prompt_cache with warm/expiry state, and 2.1.260+
 # the likely cause of the last miss. Show only what the user can act on: the
 # cache went cold, is about to, or just missed and why. Absent field = no change.
 pc = data.get('prompt_cache')
 if isinstance(pc, dict) and pc.get('caching_observed'):
     _now = time.time()
     _exp = pc.get('expires_at')
     if not pc.get('warm'):
         cache_str += f' {YELLOW}cold{RESET}'
     elif isinstance(_exp, (int, float)) and 0 < _exp - _now <= 300:
         cache_str += f' {DIM}cold in {max(1, int((_exp - _now) // 60))}m{RESET}'
     _lmc = pc.get('last_miss_cause')
     _causes = _lmc.get('causes') if isinstance(_lmc, dict) else None
     # A server-side miss (nothing on our side changed) is not something the user
     # can act on, so it shows nothing; only causes they can fix are listed.
     if isinstance(_causes, list):
         _causes = [c for c in _causes if c != 'likely_server_side']
     _at = pc.get('last_miss_at')
     if _causes and isinstance(_causes, list) and isinstance(_at, (int, float)) and _now - _at <= 600:
         cache_str += f' {YELLOW}miss: {",".join(str(c) for c in _causes[:2])}{RESET}'

 # v2.7.37: per-session token + cost totals for the unified line-3 block. Main
 # tokens from budget-cap's .main-tokens-<session>; sub tokens+cost from
 # .subagent-costs-<session> (deduped by agent_id, new-tokens basis).
 _main_tok = 0
 _sub_tok = 0
 _sub_cost = 0.0
 try:
     _scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
     _mtf = os.path.join(_scope, f'.main-tokens-{session_id}')
     if os.path.isfile(_mtf):
         with open(_mtf) as _f:
             _main_tok = int((json.load(_f) or {}).get('new_tokens', 0) or 0)
     _stf = os.path.join(_scope, f'.subagent-costs-{session_id}.jsonl')
     if os.path.isfile(_stf):
         _by = {}
         with open(_stf) as _f:
             for _ln in _f:
                 _ln = _ln.strip()
                 if not _ln:
                     continue
                 try:
                     _r = json.loads(_ln)
                 except Exception:
                     continue
                 _aid = _r.get('agent_id', '?')
                 _c = float(_r.get('cost_usd', 0) or 0)
                 # v2.7.39: content tokens = input + output (exclude ALL cache),
                 # same basis as main. Legacy rows w/o breakdown fall back to total.
                 _nw = (int(_r.get('input_tokens', 0) or 0) + int(_r.get('output_tokens', 0) or 0)) \
                       or int(_r.get('total_tokens', 0) or 0)
                 if _aid not in _by or _c >= _by[_aid][0]:
                     _by[_aid] = (_c, _nw)
         _sub_tok = sum(_t for _c, _t in _by.values())
         _sub_cost = sum(_c for _c, _t in _by.values())
 except Exception:
     pass

 # Rate limits (isolated — must not crash line 2)
 rl_str = ''
 try:
     # Session only when the 5-hour window is in use; Weekly on its own below. Weekly
     # used to be nested under this check, so accounts without a 5-hour limit saw neither.
     if rl_5h_pct and float(rl_5h_pct) > 0:
         rl_color = RED if rl_5h_pct >= 80 else YELLOW if rl_5h_pct >= 50 else DIM
         reset_label = ''
         if rl_5h_reset and float(rl_5h_reset) > 0:
             remaining = max(0, int(float(rl_5h_reset) - time.time()))
             rh, rm = remaining // 3600, (remaining % 3600) // 60
             reset_label = f' (resets: {rh}h {rm}m)' if rh > 0 else f' (resets: {rm}m)'
         # Burn rate projection
         burn_proj = ''
         try:
             scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
             cost_file = os.path.join(scope, '.session-cost')
             if os.path.isfile(cost_file) and float(rl_5h_pct) > 0:
                 with open(cost_file) as f:
                     sc = json.load(f)
                 start_str = sc.get('first_updated', '') or sc.get('last_updated', '')
                 if start_str:
                     import calendar
                     st = calendar.timegm(time.strptime(start_str, '%Y-%m-%dT%H:%M:%SZ'))
                     elapsed = (time.time() - st) / 60
                     if elapsed >= 5:
                         burn = float(rl_5h_pct) / elapsed
                         if burn > 0:
                             ttx = int((100 - float(rl_5h_pct)) / burn)
                             if ttx < 120:
                                 burn_proj = f' · ~{ttx}m left at this pace'
         except Exception:
             burn_proj = ''
         rl_str = f' {DIM}|{RESET} {rl_color}Session: {float(rl_5h_pct):.0f}%{reset_label}{burn_proj}{RESET}'
     if isinstance(seven_day, dict) and seven_day.get('used_percentage') is not None:
         _wc = RED if float(rl_7d_pct) >= 80 else YELLOW if float(rl_7d_pct) >= 50 else DIM
         rl_str += f' {DIM}{"·" if rl_str else "|"}{RESET} {_wc}Weekly: {float(rl_7d_pct):.0f}%{RESET}'
 except Exception:
     rl_str = ''
 # v4.2.0: rate_limits.spend_limit (CC 2.1.251+): a spend cap set by an org or a
 # gateway. Shown on its own, since API and gateway users have no 5h window.
 try:
     _sl = (rate_limits.get('spend_limit') or {}).get('used_percentage') or 0
     if float(_sl) > 0:
         _slc = RED if float(_sl) >= 80 else YELLOW if float(_sl) >= 50 else DIM
         rl_str += f' {DIM}|{RESET} {_slc}Spend cap: {float(_sl):.0f}%{RESET}'
 except Exception:
     pass

 # Plan-aware cost label.
 # Auto-detect: Anthropic API users have no weekly limit — only subscribers do.
 # If rl_7d_pct > 0, this is a subscriber (Max/Pro/Team) and the cost line is
 # API-equivalent burn, not invoiced. Override via .supercharger.json:
 #   {"plan": "max"|"pro"|"team"|"subscription"} → forces equiv label
 #   {"plan": "api"}                             → forces Cost label
 cost_label = 'Cost:'
 cost_suffix = ''
 _plan_override = ''
 try:
     _search = cwd or os.getcwd()
     for _ in range(5):
         _cfg = os.path.join(_search, '.supercharger.json')
         if os.path.isfile(_cfg):
             with open(_cfg) as _f:
                 _plan_override = (json.load(_f).get('plan') or '').lower()
             break
         _parent = os.path.dirname(_search)
         if _parent == _search:
             break
         _search = _parent
 except Exception:
     pass

 _is_subscriber = False
 if _plan_override == 'api':
     _is_subscriber = False
 elif _plan_override in ('max', 'pro', 'team', 'subscription'):
     _is_subscriber = True
 else:
     try:
         _is_subscriber = float(rl_7d_pct or 0) > 0
     except Exception:
         _is_subscriber = False

 if _is_subscriber:
     cost_label = 'Tokens:'
     cost_suffix = ' equiv'

 # Line 2: context bar + tokens
 cost_fmt = f'${cost:.2f}{cost_suffix}'
 pct_ctx = f'{pct}% ({ctx_str})' if ctx_str else f'{pct}%'
 # Duration (v2.7.37: on line 2 now, alongside context/cache/rate-limits)
 if mins >= 60:
     dur_str = f'{mins // 60}h {mins % 60}m'
 else:
     dur_str = f'{mins}m {secs}s'

 # Line 2 — "where am I": context, cache, elapsed time, rate limits.
 # v2.7.38: line 2 = context | time | cache; rate limits (Session/Weekly) move to line 3.
 line2 = f'{bar_color}{bar}{RESET} {DIM}Context:{RESET} {pct_ctx} {DIM}|{RESET} {DIM}Time:{RESET} {dur_str} {DIM}|{RESET} {cache_str}'

 # Budget cap display (cost line)
 budget_str = ''
 try:
     scope = os.path.join((os.environ.get('HOME') or os.path.expanduser('~')), '.claude', 'supercharger', 'scope')
     cost_file = os.path.join(scope, '.session-cost')
     if os.path.isfile(cost_file):
         with open(cost_file) as f:
             sc = json.load(f)
         sc_cost = sc.get('total_usd', 0)
         cap = float(os.environ.get('SESSION_BUDGET_CAP', '0') or '0')
         if cap > 0:
             budget_str = f' {DIM}|{RESET} {DIM}Budget:{RESET} {YELLOW}${sc_cost:.2f}/${cap:.2f}{RESET}'
 except Exception:
     budget_str = ''

 # Line 3: tokens AND cost together. `equiv` (plan-equivalent $) is shown once.
 # CC's cost.total_cost_usd ALREADY includes subagent spend (measured 2026-10-26:
 # a session with one subagent reported exactly main + subagent tokens), so it is
 # the total; our own subagent estimate is shown as the share inside it, never
 # added on top (v2.7.37 added it and every subagent session read ~40% high).
 # Main tokens come from budget-cap's per-session accumulator (0 until it runs).
 _ttok = _main_tok + _sub_tok
 if _sub_tok > 0 or _sub_cost > 0:
     line3 = (f'{DIM}{cost_label}{RESET} {fmt_tokens(_ttok)}{DIM}/{RESET}{YELLOW}${cost:.2f}{cost_suffix}{RESET}'
              f' {DIM}(incl. sub {fmt_tokens(_sub_tok)}/~${_sub_cost:.2f}){RESET}{budget_str}{rl_str}')
 else:
     line3 = f'{DIM}{cost_label}{RESET} {fmt_tokens(_main_tok)}{DIM}/{RESET}{YELLOW}${cost:.2f}{cost_suffix}{RESET}{budget_str}{rl_str}'

 # v2.26.71: line1 was printed OUTSIDE a try, so a single unencodable character in
 # it fell through to the outer handler and replaced ALL THREE lines with an error
 # string — which is exactly what a Windows console did with the autopilot bolt.
 # Lines 2 and 3 already degraded independently; line 1 now does too, so the worst
 # case is one blank line instead of a dead statusline.
 # Main-thread model is Fable: the whole statusline goes red (colours stripped first, so inner resets cannot break it).
 if 'fable' in (str((data.get('model') or {}).get('id') or '') + ' ' + str(model)).lower():
     import re as _re
     _red = lambda t: f'{BOLD}{RED}' + _re.sub(r'\x1b\[[0-9;]*m', '', t) + RESET
     line1, line2, line3 = _red(line1), _red(line2), _red(line3)
 try:
     print(line1)
 except Exception:
     print('')
 try:
     print(line2)
 except Exception:
     print('')
 try:
     print(line3)
 except Exception:
     print('')
except Exception as e:
 print(f'[statusline error: {e}]')
 print('')
 print('')
 print('')
PYEOF
)
[ -n "$_SL_OUT" ] || exit 0
printf '%s\n' "$_SL_OUT"
# Store for the rest of this wall-clock second. Write to a temp then mv, so a
# concurrent render never reads a half-written line. Failures are ignored.
if [ -n "$_SL_CACHE" ]; then
  { printf '%s\n%s\n' "$_SL_STAMP" "$_SL_OUT" > "$_SL_CACHE.$$" && mv -f "$_SL_CACHE.$$" "$_SL_CACHE"; } 2>/dev/null \
    || rm -f "$_SL_CACHE.$$" 2>/dev/null || true
fi
