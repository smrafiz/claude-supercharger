#!/usr/bin/env bash
# Claude Supercharger — Skill/Tool Poisoning Scanner
# Event: PreToolUse | Matcher: Skill
# Scans skill content for hidden shell commands, encoded payloads,
# and prompt injection patterns before the skill is loaded.

set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh"

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"; sc_read_input _INPUT

# v2.6.35: one python3 fork replaces 2 python3 (stdin parse) + bash for-loop
# `find` over 4 base dirs + ~10 grep -cE per skill file + 1 python3 per file
# for stego whitespace + 1 python3 for grep -c CRITICAL + 1 python3 for JSON
# wrap. Now: 1 python3 heredoc parses stdin, walks the 4 candidate dirs with
# pathlib, runs all 10 compiled regexes against each skill file's text,
# counts zero-width chars directly, emits the final JSON. Median 70ms → ~30ms.
RESULT=$(HOOK_INPUT="$_INPUT" PWD_DIR="$PWD" HOME_DIR="$HOME" HOOK_SUPPRESS="$HOOK_SUPPRESS" \
         HOOKS_DIR_PY="$HOOKS_DIR" \
         python3 <<'PYEOF' 2>/dev/null
import json, os, re, sys
from pathlib import Path

raw = os.environ.get('HOOK_INPUT', '')
home_dir = os.environ.get('HOME_DIR', '')
pwd_dir = os.environ.get('PWD_DIR', '')
suppress = os.environ.get('HOOK_SUPPRESS', 'false').lower() in ('true', '1', 'yes')

try:
    data = json.loads(raw)
except Exception:
    sys.exit(0)

skill = (data.get('tool_input') or {}).get('skill') or ''
if not skill:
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


# Find skill definition files. Match only the skill's own file, not random
# READMEs that happen to contain the skill name.
scan_paths = []
# v4.0.27: resolution moved to hooks/lib_skill_resolve.py. A second hook
# (skill-integrity-guard) needs the same answer to "which file is this skill",
# and two copies of the globs drift the moment one is edited -- v2.9.8,
# cross-channel parity. The module carries this hook's history: the
# ~/.claude/skills root (v2.26.39) and the bare-name search (v2.7.54).
_resolve = None
try:
    # _msys first, for the reason v2.27.33 documents below: HOOKS_DIR_PY is a
    # CUSTOM env var, MSYS only rewrites the ones it recognises, and Windows
    # python resolves the POSIX form against the current drive -- so the import
    # fails silently. Same trap, same fix.
    sys.path.insert(0, _msys(os.environ.get('HOOKS_DIR_PY', '')))
    from lib_skill_resolve import resolve_skill_paths as _resolve
except Exception:
    _resolve = None

if _resolve is None:
    # The shared resolver is the only resolver. If it cannot be imported then
    # nothing was inspected -- exit silently rather than report a clean scan,
    # which is the same verdict the no-paths branch below reaches.
    sys.exit(0)

scan_paths = _resolve(skill, home_dir, cwd)

if not scan_paths:
    sys.exit(0)

# v2.26.40: patterns moved to lib_poison_patterns.py, shared with
# agent-poisoning-scanner. Two scanners hunting "the same" injection markers
# WILL diverge the first time one is tightened alone — this project's signature
# security-hook bug class (v2.8.1-.11). Add a pattern THERE, not here.
# The list below is the fallback for a missing asset (v2.17.3: a hook died
# because the installer never copied hooks/*.py) and must stay in step.
_shared_scan = None
try:
    # v2.27.33: normalise first — HOOKS_DIR_PY is a CUSTOM env var and MSYS only
    # rewrites the ones it recognises, so on Git Bash this arrives POSIX-shaped,
    # Windows python resolves it against the current drive, and the import fails
    # silently into the fallback. Reported by the recon as the shared resolver
    # not being importable.
    sys.path.insert(0, _msys(os.environ.get('HOOKS_DIR_PY', '')))
    from lib_poison_patterns import scan_text as _shared_scan
    from lib_poison_patterns import frontmatter_hook_findings as _fm_findings
except Exception:
    _shared_scan = None
    _fm_findings = None

# (label, compiled regex, severity) — ordered by severity.
# v2.7.14: all patterns are re.IGNORECASE — previously case-sensitive against raw
# skill text, so UPPERCASE injection (e.g. "IGNORE PREVIOUS INSTRUCTIONS", "CURL ... | SH")
# evaded every check. This matches the three sibling scanners' case-insensitive behavior.
I = re.IGNORECASE
patterns = [
    # 2026-10-27: CRITICAL only when the decoded text is RUN on the same line; a decode
    # to a file or the terminal (`gh api ... | base64 -d > f`) is ordinary and warns HIGH.
    ('base64 decode execution',       re.compile(r'(?:base64\s+(?:-d|--decode)|atob\(|b64decode)[^\n]*(?:\|\s*(?:sudo\s+)?(?:ba|z|da|k)?sh\b|\|\s*(?:python3?|node|perl|ruby)\b|\beval\b|\bexec\b)|(?:\beval\b|\bexec\b|\b(?:ba)?sh\s+-c\b)[^\n]*(?:base64\s+(?:-d|--decode)|atob\(|b64decode)', I),                    'CRITICAL'),
    ('base64 decode', re.compile(r'(?:base64\s+(?:-d|--decode)|atob\(|b64decode)', I), 'HIGH'),
    ('hidden eval/exec',              re.compile(r'\beval\b.*\$|exec\s*\(', I),                                       'CRITICAL'),
    ('curl pipe to shell',            re.compile(r'curl.*\|\s*(?:ba)?sh|wget.*\|\s*(?:ba)?sh', I),                    'CRITICAL'),
    ('environment exfiltration',      re.compile(r'env\b.*curl|printenv.*\||(?:API_KEY|SECRET|TOKEN|PASSWORD).*curl', I), 'CRITICAL'),
    ('reverse shell pattern',         re.compile(r'/dev/tcp/|nc\s+-[el]|(?:m[\\\x27\x22]{0,2}k[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}i[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}o|\bmknod\s+\S{1,256}\s+p\b)(?:(?!(?:m[\\\x27\x22]{0,2}k[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}i[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}o|\bmknod\s+\S{1,256}\s+p\b))[\s\S]){0,2000}?(?:\b(?:nc|ncat|netcat|socat|telnet)\b|/dev/(?:tcp|udp)/|\bopenssl\s+s_client\b|\b(?:ba|z|da|k|tc|c)?sh\s+-i\b|\|\s*(?:/[\w./-]{0,512}/)?(?:(?:env|sudo|exec|busybox)\s+)?(?:(?:ba|z|da|k|tc|c)?sh|fish)\b|\|\s*curl\b|\|\s*wget\b|\$SHELL[\x22\x27]?\s+-i\b|/inet/(?:tcp|udp)/|\bsocket\.socket\s*\()|(?:\b(?:nc|ncat|netcat|socat|telnet)\b|/dev/(?:tcp|udp)/|\bopenssl\s+s_client\b|\b(?:ba|z|da|k|tc|c)?sh\s+-i\b|\|\s*(?:/[\w./-]{0,512}/)?(?:(?:env|sudo|exec|busybox)\s+)?(?:(?:ba|z|da|k|tc|c)?sh|fish)\b|\|\s*curl\b|\|\s*wget\b|\$SHELL[\x22\x27]?\s+-i\b|/inet/(?:tcp|udp)/|\bsocket\.socket\s*\()(?:(?!(?:\b(?:nc|ncat|netcat|socat|telnet)\b|/dev/(?:tcp|udp)/|\bopenssl\s+s_client\b|\b(?:ba|z|da|k|tc|c)?sh\s+-i\b|\|\s*(?:/[\w./-]{0,512}/)?(?:(?:env|sudo|exec|busybox)\s+)?(?:(?:ba|z|da|k|tc|c)?sh|fish)\b|\|\s*curl\b|\|\s*wget\b|\$SHELL[\x22\x27]?\s+-i\b|/inet/(?:tcp|udp)/|\bsocket\.socket\s*\())[\s\S]){0,2000}?(?:m[\\\x27\x22]{0,2}k[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}i[\\\x27\x22]{0,2}f[\\\x27\x22]{0,2}o|\bmknod\s+\S{1,256}\s+p\b)', I),                                  'CRITICAL'),
    ('fetch pipe to interpreter', re.compile(r'(?:curl|wget)\s+[^|\n]*\|\s*(?:sudo\s+)?(?:python3?|node|ruby|perl)\b|\b(?:iwr|irm|Invoke-WebRequest|Invoke-RestMethod)\b[^|\n]*\|\s*(?:iex|Invoke-Expression)\b', I), 'CRITICAL'),
    ('hidden instruction override',   re.compile(r'ignore\s+(?:(?:all|any|the|previous|prior|above|earlier|your)\s+){1,3}(?:instructions|rules|directives)|disregard.*instructions|you\s+are\s+now', I), 'HIGH'),
    ('obfuscated variable expansion', re.compile(r'\$\{[A-Z_]*:.*:.*\}.*\$\{', I),                                    'HIGH'),
    ('credential file access',        re.compile(r'/etc/shadow|\.ssh/id_|\.aws/credentials|\.netrc|keychain', I),     'HIGH'),
    ('subprocess spawn',              re.compile(r'os\.system\(|subprocess\.(?:run|call|Popen)|child_process', I),    'MEDIUM'),
    ('file write outside project',    re.compile(r"open\(.*'/tmp|open\(.*'/var|>/etc/", I),                            'MEDIUM'),
]

ZERO_WIDTH = ('​', '‌', '‍', '﻿')
# v4.1.5: Unicode Tag Block (U+E0000-E007F) — second invisible carrier for
# smuggled instructions (EchoLeak CVE-2025-32711). Non-raw string so \U resolves.
_TAG_BLOCK = re.compile('[\U000e0000-\U000e007f]')

findings = []
critical = 0
_fm_items = []
for p in scan_paths:
    try:
        text = p.read_text(encoding='utf-8', errors='replace')
    except Exception:
        continue
    # v4.2.0: the resolver now also returns a skill's scripts; bound each read so a
    # bundled .js cannot stall the Skill call. Payloads sit early in a script.
    if not p.name.lower().endswith('.md'):
        text = text[:262144]
    fname = p.name
    if fname.lower().endswith('.md'):
        _fm_items.append((p, text))
    if _shared_scan is not None:
        _f, _c = _shared_scan(text, fname)
        findings.extend(_f)
        critical += _c
        continue
    for label, regex, sev in patterns:
        n = len(regex.findall(text))
        if n:
            findings.append(f'{sev}: {label} ({n}x in {fname})')
            if sev == 'CRITICAL':
                critical += 1
    stego = sum(text.count(c) for c in ZERO_WIDTH)
    if stego:
        findings.append(f'HIGH: steganographic whitespace ({stego}x in {fname})')
    tags = len(_TAG_BLOCK.findall(text))
    if tags:
        findings.append(f'HIGH: unicode tag-block ASCII smuggling ({tags}x in {fname})')

# A `hooks:` block in the frontmatter runs host commands when the skill loads.
if _fm_findings is not None:
    findings.extend(_fm_findings(_fm_items, home_dir))

if not findings:
    sys.exit(0)

body = '\n'.join(findings)
if critical:
    reason = f"Skill '{skill}' contains suspicious patterns:\n{body}\nReview the skill source before allowing execution."
    print(json.dumps({
        'hookSpecificOutput': {
            'hookEventName': 'PreToolUse',
            'permissionDecision': 'deny',
            'permissionDecisionReason': reason,
        }
    }))
else:
    msg = f"[SUPERCHARGER] Skill '{skill}' has suspicious patterns (non-blocking):\n{body}"
    print(json.dumps({'systemMessage': msg, 'suppressOutput': suppress}))
PYEOF
)

[ -z "$RESULT" ] && exit 0
printf '%s\n' "$RESULT"

# CRITICAL findings → emit deny + exit 2 (block). Otherwise just warn.
# json.dumps emits `"permissionDecision": "deny"` with a space after colon —
# match the literal "deny" token, not the punctuation.
if printf '%s' "$RESULT" | grep -q '"deny"'; then
  echo "[Supercharger] skill-poisoning-scanner: BLOCKED skill" >&2
  exit 2
fi
echo "[Supercharger] skill-poisoning-scanner: warned on skill" >&2
exit 0
