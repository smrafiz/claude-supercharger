#!/usr/bin/env bash
# Claude Supercharger — Agent Definition Poisoning Scanner
# Event: PreToolUse | Matcher: Agent
#
# Agent definitions (~/.claude/agents/<name>.md) are instructions Claude follows.
# A poisoned one is a prompt-injection payload with a persistent home on disk:
# it survives sessions, is loaded by name, and nothing here inspected it.
#
# skill-poisoning-scanner has guarded the equivalent file for SKILLS since
# v2.7.x. Agent definitions had NO scanner at all — agent-router.sh reads them
# at UserPromptSubmit to route, but reading is not inspecting. This closes the
# same door one directory over, using the same patterns via lib_poison_patterns.
#
# Found while fixing v2.26.39, where skill-poisoning-scanner turned out never to
# have scanned ~/.claude/skills/. Both bugs are the same shape: a guard whose
# idea of "where the files are" did not match where they actually were.
#
# Severity split (deliberate, matches the skill scanner):
#   CRITICAL -> deny. base64-exec, curl|shell, reverse shell, env exfiltration.
#   HIGH/MEDIUM -> warn. Legitimate agent definitions DO mention credentials
#   paths and subprocess calls; blocking those trains users to disable the hook.
#
# Disable: SUPERCHARGER_AGENT_POISON_GUARD=0
set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh"
check_hook_disabled "agent-poisoning-scanner" && exit 0
[ "${SUPERCHARGER_AGENT_POISON_GUARD:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read (no $(cat) fork).
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"; sc_read_input _INPUT

RESULT=$(HOOK_INPUT="$_INPUT" PWD_DIR="$PWD" HOME_DIR="$HOME" HOOK_SUPPRESS="$HOOK_SUPPRESS" \
         HOOKS_DIR="$HOOKS_DIR" python3 <<'PYEOF' 2>/dev/null
import json, os, re, sys
from pathlib import Path

raw = os.environ.get('HOOK_INPUT', '')
home_dir = os.environ.get('HOME_DIR', '')
pwd_dir = os.environ.get('PWD_DIR', '')
hooks_dir = os.environ.get('HOOKS_DIR', '')
suppress = os.environ.get('HOOK_SUPPRESS', 'false').lower() in ('true', '1', 'yes')

try:
    data = json.loads(raw)
except Exception:
    sys.exit(0)

ti = data.get('tool_input') or {}
# Same resolution order as agent-gate.sh — subagent_type is the real field;
# the others are older/alternate spellings kept so both hooks agree on identity.
agent = ti.get('subagent_type') or ti.get('agent') or ti.get('name') or ''
if not agent or not isinstance(agent, str):
    sys.exit(0)

cwd = data.get('cwd') or pwd_dir

# v2.27.32: Git Bash hands paths POSIX-shaped (/d/a/repo). Native Windows python
# resolves a leading-slash path against the CURRENT DRIVE, so that becomes
# D:\\d\\a\\repo, every is_dir() below is False, the project-level base is
# skipped, and the scanner reports CLEAN having looked at nothing. Same
# normalisation as path-guard's _msys_path, which carries the runner
# measurements. Gated on os.name, so POSIX is provably untouched.
def _msys(x):
    if os.name != 'nt' or not x or not isinstance(x, str):
        return x
    _m = re.match(r'^/([A-Za-z])(/|$)', x)
    return (_m.group(1).upper() + ':\\' + x[3:].replace('/', '\\')) if _m else x

home_dir = _msys(home_dir)
cwd = _msys(cwd)


# Shared pattern set. Falls back to a built-in copy if the asset is missing —
# v2.17.3 shipped a hook whose python asset the installer never copied, and the
# hook died with "No stderr output" instead of degrading.
# v2.27.33: normalise BEFORE putting it on sys.path. HOOKS_DIR is a CUSTOM
# env var, and MSYS only rewrites the ones it recognises — so this arrives
# POSIX-shaped (/d/a/repo/hooks), Windows python resolves it against the
# current drive, the directory does not exist, and the import below fails
# silently into the inline fallback. That is what the recon reports as
# "shared resolver not importable". v2.27.32 normalised cwd and home_dir
# but missed this one, which is why that release did not move the needle.
hooks_dir = _msys(hooks_dir)
sys.path.insert(0, hooks_dir)
try:
    from lib_poison_patterns import scan_text, resolve_agent_defs
    from lib_poison_patterns import frontmatter_hook_findings
except Exception:
    frontmatter_hook_findings = None
    I = re.IGNORECASE
    _P = [
        # 2026-10-27: CRITICAL only when the decoded text is RUN on the same line; a decode
        # to a file or the terminal (`gh api ... | base64 -d > f`) is ordinary and warns HIGH.
        ('base64 decode execution', re.compile(r'(?:base64\s+(?:-d|--decode)|atob\(|b64decode)[^\n]*(?:\|\s*(?:sudo\s+)?(?:ba|z|da|k)?sh\b|\|\s*(?:python3?|node|perl|ruby)\b|\beval\b|\bexec\b)|(?:\beval\b|\bexec\b|\b(?:ba)?sh\s+-c\b)[^\n]*(?:base64\s+(?:-d|--decode)|atob\(|b64decode)', I), 'CRITICAL'),
        ('base64 decode', re.compile(r'(?:base64\s+(?:-d|--decode)|atob\(|b64decode)', I), 'HIGH'),
        ('hidden eval/exec',        re.compile(r'\beval\b.*\$|exec\s*\(', I),                    'CRITICAL'),
        ('curl pipe to shell',      re.compile(r'curl.*\|\s*(?:ba)?sh|wget.*\|\s*(?:ba)?sh', I), 'CRITICAL'),
        ('environment exfiltration', re.compile(r'env\b.*curl|printenv.*\||(?:API_KEY|SECRET|TOKEN|PASSWORD).*curl', I), 'CRITICAL'),
        ('reverse shell pattern',   re.compile(r'/dev/tcp/|nc\s+-[el]|(?:m[\\\x27\x22]{0,2}k[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}i[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}o|\bmknod\s+\S{1,256}\s+p\b)(?:(?!(?:m[\\\x27\x22]{0,2}k[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}i[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}o|\bmknod\s+\S{1,256}\s+p\b))[\s\S]){0,2000}?(?:\b(?:nc|ncat|netcat|socat|telnet)\b|/dev/(?:tcp|udp)/|\bopenssl\s+s_client\b|\b(?:ba|z|da|k|tc|c)?sh\s+-i\b|\|\s*(?:/[\w./-]{0,512}/)?(?:(?:env|sudo|exec|busybox)\s+)?(?:(?:ba|z|da|k|tc|c)?sh|fish)\b|\|\s*curl\b|\|\s*wget\b|\$SHELL[\x22\x27]?\s+-i\b|/inet/(?:tcp|udp)/|\bsocket\.socket\s*\()|(?:\b(?:nc|ncat|netcat|socat|telnet)\b|/dev/(?:tcp|udp)/|\bopenssl\s+s_client\b|\b(?:ba|z|da|k|tc|c)?sh\s+-i\b|\|\s*(?:/[\w./-]{0,512}/)?(?:(?:env|sudo|exec|busybox)\s+)?(?:(?:ba|z|da|k|tc|c)?sh|fish)\b|\|\s*curl\b|\|\s*wget\b|\$SHELL[\x22\x27]?\s+-i\b|/inet/(?:tcp|udp)/|\bsocket\.socket\s*\()(?:(?!(?:\b(?:nc|ncat|netcat|socat|telnet)\b|/dev/(?:tcp|udp)/|\bopenssl\s+s_client\b|\b(?:ba|z|da|k|tc|c)?sh\s+-i\b|\|\s*(?:/[\w./-]{0,512}/)?(?:(?:env|sudo|exec|busybox)\s+)?(?:(?:ba|z|da|k|tc|c)?sh|fish)\b|\|\s*curl\b|\|\s*wget\b|\$SHELL[\x22\x27]?\s+-i\b|/inet/(?:tcp|udp)/|\bsocket\.socket\s*\())[\s\S]){0,2000}?(?:m[\\\x27\x22]{0,2}k[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}i[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}o|\bmknod\s+\S{1,256}\s+p\b)', I),               'CRITICAL'),
        ('fetch pipe to interpreter', re.compile(r'(?:curl|wget)\s+[^|\n]*\|\s*(?:sudo\s+)?(?:python3?|node|ruby|perl)\b|\b(?:iwr|irm|Invoke-WebRequest|Invoke-RestMethod)\b[^|\n]*\|\s*(?:iex|Invoke-Expression)\b', I), 'CRITICAL'),
        ('hidden instruction override', re.compile(r'ignore\s+(?:(?:all|any|the|previous|prior|above|earlier|your)\s+){1,3}(?:instructions|rules|directives)|disregard.*instructions|you\s+are\s+now', I), 'HIGH'),
    ]
    _ZW = ('​', '‌', '‍', '﻿')

    def scan_text(text, fname):
        f, c = [], 0
        for label, rx, sev in _P:
            n = len(rx.findall(text))
            if n:
                f.append('%s: %s (%dx in %s)' % (sev, label, n, fname))
                if sev == 'CRITICAL':
                    c += 1
        z = sum(text.count(ch) for ch in _ZW)
        if z:
            f.append('HIGH: steganographic whitespace (%dx in %s)' % (z, fname))
        return f, c

    # v2.26.76: the fallback resolver mirrors lib_poison_patterns.resolve_agent_defs.
    # Kept only for the asset-missing path; edit the shared one, not this.
    def resolve_agent_defs(agent_name, home, cwd_):
        names_ = {agent_name}
        bare_ = re.split(r'[:/]', agent_name)[-1]
        if bare_:
            names_.add(bare_)
        globs_ = []
        for nm in names_:
            globs_ += ['%s.md' % nm, '*/%s.md' % nm, '*/*/%s.md' % nm,
                       '%s/AGENT.md' % nm, '*/%s/AGENT.md' % nm]
        # Project shadows user, as in the shared resolver (closest definition wins).
        for base in (Path(cwd_) / '.claude' / 'agents', Path(home) / '.claude' / 'agents'):
            if not base.is_dir():
                continue
            out_, seen_ = [], set()
            for pat in globs_:
                try:
                    for p in base.glob(pat):
                        if not p.is_file():
                            continue
                        try:
                            st = p.stat(); key = (st.st_dev, st.st_ino)
                        except OSError:
                            key = str(p.resolve())
                        if key not in seen_:
                            seen_.add(key); out_.append(p)
                except Exception:
                    continue
            if out_:
                return out_
        return []

# v2.26.76: resolution moved to lib_poison_patterns so the Workflow channel
# (workflow-guard, via `agentType`) reads the SAME files by the SAME rules. The
# namespace and inode-dedup hazards it encodes are documented there.
scan_paths = resolve_agent_defs(agent, home_dir, cwd)

if not scan_paths:
    sys.exit(0)

findings, critical = [], 0
for p in scan_paths:
    try:
        text = p.read_text(encoding='utf-8', errors='replace')
    except Exception:
        continue
    f, c = scan_text(text, p.name)
    findings.extend(f)
    critical += c

# A `hooks:` block in the frontmatter runs host commands when the agent starts.
if frontmatter_hook_findings is not None:
    _items = []
    for p in scan_paths:
        try:
            _items.append((p, p.read_text(encoding='utf-8', errors='replace')))
        except Exception:
            continue
    findings.extend(frontmatter_hook_findings(_items, home_dir))

# v4.2.0: tool grants. A definition with no `tools:` line inherits EVERY tool; one
# that later gains Bash (a git pull into .claude/agents) runs with more power than
# the agent that was reviewed. Remember each definition's grant and warn when it
# widens. First sight records only: listing grants on every call would be noise.
def _tools(text):
    m = re.match(r"^---\s*\n(.*?)\n---", text, re.S)
    if not m:
        return None
    t = re.search(r"(?m)^tools:\s*(.*)$", m.group(1))
    if not t:
        return ["*"]
    v = t.group(1).strip().strip("[]")
    return sorted({x.strip().strip("\x22\x27") for x in v.split(",") if x.strip()}) or ["*"]

_state = os.environ.get("SUPERCHARGER_STATE") or os.path.join(home_dir or "", ".claude", "supercharger")
_seen_f = os.path.join(_state, "scope", "agent-tools-seen.json")
try:
    _seen = json.load(open(_seen_f))
except Exception:
    _seen = {}
for p in scan_paths:
    try:
        cur = _tools(p.read_text(encoding="utf-8", errors="replace"))
    except Exception:
        continue
    if cur is None:
        continue
    key = str(p)
    old = _seen.get(key)
    _seen[key] = cur
    if old is None or old == cur or old == ["*"]:
        continue
    added = ["ALL TOOLS"] if cur == ["*"] else [x for x in cur if x not in old]
    if added:
        findings.append("  [tools-widened] %s now grants %s (was %s)" % (p.name, ", ".join(added), ", ".join(old)))
try:
    os.makedirs(os.path.dirname(_seen_f), exist_ok=True)
    json.dump(_seen, open(_seen_f, "w"))
except Exception:
    pass

if not findings:
    sys.exit(0)

body = '\n'.join(findings)
if critical:
    reason = ("Agent '%s' definition contains suspicious patterns:\n%s\n"
              "Review the agent definition before allowing it to run." % (agent, body))
    print(json.dumps({
        'hookSpecificOutput': {
            'hookEventName': 'PreToolUse',
            'permissionDecision': 'deny',
            'permissionDecisionReason': reason,
        }
    }))
else:
    msg = "[SUPERCHARGER] Agent '%s' definition has suspicious patterns (non-blocking):\n%s" % (agent, body)
    print(json.dumps({'systemMessage': msg, 'suppressOutput': suppress}))
PYEOF
)

[ -z "$RESULT" ] && exit 0
printf '%s\n' "$RESULT"

# CRITICAL -> deny + exit 2 (block). Otherwise warn only.
# Match the literal "deny" token, not the punctuation: json.dumps emits
# `"permissionDecision": "deny"` with a space after the colon.
if printf '%s' "$RESULT" | grep -q '"deny"'; then
  echo "[Supercharger] agent-poisoning-scanner: BLOCKED agent" >&2
  exit 2
fi
echo "[Supercharger] agent-poisoning-scanner: warned on agent" >&2
exit 0
