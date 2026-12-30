#!/usr/bin/env bash
# Claude Supercharger — Bash Output Compactor
# Event: PostToolUse | Matcher: Bash,PowerShell
# Compresses verbose Bash output (git log, pytest/vitest/jest, npm install)
# before it enters Claude's context. Uses updatedToolOutput (v2.1.121 schema)
# to replace what Claude sees with a structured summary.
#
# Trigger: tool output > 50 lines AND command matches a known verbose pattern.
# Disable: SUPERCHARGER_BASH_COMPACTOR=0

set -euo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
. "$HOOKS_DIR/lib-suppress.sh"

[ "${SUPERCHARGER_BASH_COMPACTOR:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""; _INPUT="${_INPUT%"${_INPUT##*[!$'\n']}"}"

# v2.6.25: bash fast-path before any fork. Most Bash commands aren't verbose
# patterns (git log / pytest / vitest / jest / mocha / ava / npm test / npm
# install / cargo test). Scan the raw stdin once — if no trigger token is
# present, exit immediately. Median 110ms → ~0ms on the common case.
case "$_INPUT" in
  # Dedup note: shell glob substring rules collapse several "obvious" entries:
  #   *'npm i'*    catches "npm i", "npm install", AND "pnpm install"  (pnpm install contains "npm i")
  #   *'npm test'* catches "npm test" AND "pnpm test"                  (pnpm test contains "npm test")
  #   *'go test'*  catches "go test" AND "cargo test"                  (cargo test contains "go test")
  # Removing the redundant longer forms eliminates shellcheck SC2221/SC2222
  # and changes nothing functionally — all four callsites verified by smoke
  # test (npm install, pnpm install, yarn install, pytest, cargo test).
  *'git log'*|*'npm test'*|*'yarn test'*|*vitest*|*jest*|*mocha*|*ava*|\
  *pytest*|*'go test'*|*'yarn install'*|*'pnpm add'*|*'npm i'*) ;;
  # 4.4.2: any other command gets the generic pass, but only for big output (the
  # payload length is a cheap upper bound; python re-checks the output itself) and unless SUPERCHARGER_COMPACT_GENERIC=0.
  *) { [ "${#_INPUT}" -ge 8000 ] && [ "${SUPERCHARGER_COMPACT_GENERIC:-1}" != 0 ]; } || exit 0 ;;
esac

# Single jq fork extracts all four fields at once — replaces the previous
# four sequential jq calls (~50ms × 4 = ~200ms saved per invocation when bash
# output is short). Fields are joined with US separator (\x1f) so they can
# never appear in command/output.
# v2.7.59: .cwd // .workspace.current_dir — CC 2.1.176+ sometimes sends the CWD in
# workspace.current_dir instead of .cwd (the v2.6.57 drift). This consolidated
# @tsv extraction (added in the perf sweep) had dropped the fallback → empty
# PROJECT_DIR → wrong project-scoped debug/profile detection.
# v2.27.29: the 4th field was the ENTIRE stdout and was never read. @tsv escapes
# newlines, so it could not be used as output anyway — which is why the raw
# stdout is re-extracted with its own jq below. Meanwhile every byte of a long
# test run was escaped by jq, copied into a shell variable, and then piped
# through THREE separate awk forks that only ever wanted fields 1 to 3. Dropping
# it leaves FIELDS a few hundred bytes instead of the whole run.
FIELDS=$(printf '%s\n' "$_INPUT" | jq -r '[.cwd // .workspace.current_dir // "", .tool_name // "", .tool_input.command // ""] | @tsv' 2>/dev/null || true)
# Split with parameter expansion instead of three awk forks. `%%` and `#` are
# single scans and stay linear; `//` is deliberately not used here. @tsv has
# already escaped any literal tab or newline inside the values, so splitting on
# the raw tabs is lossless.
_rest="$FIELDS"
PROJECT_DIR="${_rest%%$'\t'*}"; _rest="${_rest#*$'\t'}"
TOOL_NAME="${_rest%%$'\t'*}";   _rest="${_rest#*$'\t'}"
CMD="${_rest%%$'\t'*}"
# jq emits 2 tabs for 3 columns; none at all means jq failed and FIELDS is empty
# or garbage — blank the fields rather than mirroring it into every one.
case "$FIELDS" in *$'\t'*) ;; *) PROJECT_DIR=""; TOOL_NAME=""; CMD="" ;; esac
[ -z "$PROJECT_DIR" ] && PROJECT_DIR="$PWD"
init_hook_suppress "$PROJECT_DIR"
check_hook_disabled "bash-output-compactor" && exit 0
hook_profile_skip "bash-output-compactor" && exit 0

case "$TOOL_NAME" in Bash|PowerShell) ;; *) exit 0 ;; esac

[ -z "$CMD" ] && exit 0

# Candidate pattern only — fast glob, no fork. A word anywhere in the command
# (argument, path, heredoc) lands here; the python below confirms that the
# program is one the command actually runs, else it falls back to generic.
# Same substring-coverage rules as the fast-path case above:
#   *npm\ test* covers pnpm\ test, *pytest* covers python\ -m\ pytest,
#   *go\ test* covers cargo\ test, *npm\ i* covers npm/pnpm install.
PATTERN=""
case "$CMD" in
  *git\ log*) PATTERN="git-log" ;;
  *npm\ test*|*yarn\ test*|*vitest*|*jest*|*mocha*|*ava*|*pytest*|*go\ test*) PATTERN="test" ;;
  *yarn\ install*|*pnpm\ add*|*npm\ i*) PATTERN="install" ;;
  *) [ "${SUPERCHARGER_COMPACT_GENERIC:-1}" != 0 ] || exit 0; PATTERN="generic" ;;
esac

# Get tool output (stdout). Bash hook payloads include it under tool_response.stdout.
# The first output character says whether the run was interrupted.
RAW=$(printf '%s\n' "$_INPUT" | jq -r '(if .tool_response.interrupted == true then "1" else "0" end) + (.tool_response.stdout // .tool_response.output // "" | tostring)' 2>/dev/null || true)
INTERRUPTED="${RAW:0:1}"
OUTPUT="${RAW:1}"
[ -z "$OUTPUT" ] && exit 0

LINE_COUNT=$(printf '%s\n' "$OUTPUT" | wc -l | tr -d ' ')
# The generic pass judges by size in python: a few minified lines can be 100 KB.
[ "$LINE_COUNT" -lt 50 ] && [ "$PATTERN" != generic ] && exit 0

# CMD is capped to stay under the per-variable env limit; a runner named past
# the cap just gets the generic pass.
# Read the program with a builtin, not inside $(...): bash 3.2 quote-scans a heredoc
# nested there and trips on the quotes and backtick in the tokeniser.
IFS= read -r -d '' _PY <<'PYEOF' || true
import os, re, sys

pattern = os.environ.get('PATTERN', '')
output = sys.stdin.buffer.read().decode('utf-8', 'replace')
line_count = int(os.environ.get('LINE_COUNT', 0))
lines = output.splitlines()
line_count = len(lines)

# ---- which program does the command run? One linear scan, no backtracking.
TOKEN = re.compile(r'''[ \t\r]+|'[^']*'?|"(?:[^"\\]|\\[\s\S])*"?|\\[\s\S]|<<<|<<-?|\d*[<>]+&?[\d-]*|&>+|[;&|()`\n]|[^ \t\r\n'"\\;&|()<>`]+|[\s\S]''')

def segments(cmd):
    # -> [(words, follows_a_pipe)]; quoted text stays one word, heredoc bodies and comments are dropped.
    segs, words, word, heredocs = [], [], '', []
    piped = skip_target = want_delim = False
    pos, n = 0, len(cmd)
    while pos <= n:
        m = TOKEN.match(cmd, pos) if pos < n else None
        t = m.group() if m else ';'
        pos = m.end() if m else n + 1
        sep = t in (';', '&', '|', '(', ')', '`', '\n')
        redirect = t[0] in '<>' or t.startswith('&>') or (t[0].isdigit() and ('>' in t or '<' in t))
        if sep or redirect or t[0] in ' \t\r':
            if word:
                if want_delim:
                    heredocs.append(word.strip('\'"\\')); want_delim = False
                elif skip_target:
                    skip_target = False
                else:
                    words.append(word)
                word = ''
            if redirect:
                if t in ('<<', '<<-'):
                    want_delim = True
                else:
                    skip_target = not (t[-1].isdigit() or t[-1] == '-')
            if sep:
                if words:
                    segs.append((words, piped)); words = []
                    piped = False
                if t == '|':
                    piped = not piped  # '||' flips it back
                elif t in (';', '&', '\n'):
                    piped = False
                if t == '\n' and heredocs:
                    for d in heredocs:
                        while pos < n:
                            end = cmd.find('\n', pos)
                            end = n if end < 0 else end
                            line, pos = cmd[pos:end], end + 1
                            if line.strip() == d:
                                break
                    heredocs = []
        elif t == '#' or (t[0] == '#' and not word):
            end = cmd.find('\n', pos)
            pos = n if end < 0 else end
        else:
            word += t
    return segs

ASSIGN = re.compile(r'[A-Za-z_]\w*\+?=')
RUNNERS = ('pytest', 'py.test', 'jest', 'vitest', 'mocha', 'ava')
WRAPPERS = ('!', '{', '}', 'then', 'do', 'else', 'if', 'while', 'until', 'time', 'env', 'command', 'exec',
            'nice', 'nohup', 'sudo', 'stdbuf', 'timeout', 'gtimeout', 'npx', 'bunx', 'cross-env')
# Print nothing of their own, or (after a pipe) only pass the output on.
QUIET = ('cd', 'pushd', 'popd', 'export', 'set', 'unset', 'source', '.', 'true', ':', 'mkdir', 'sleep',
         'umask', 'ulimit', 'echo', 'fi', 'done', '}')
FILTERS = ('tail', 'tee', 'cat')  # not head: it can cut the failure off

def classify(words, piped):
    i, n = 0, len(words)
    while i < n:
        w = words[i]
        base = w.rsplit('/', 1)[-1]
        nxt = words[i + 1] if i + 1 < n else ''
        if ASSIGN.match(w):
            i += 1
        elif base in WRAPPERS:
            i += 1
            while i < n and (words[i].startswith('-') or words[i][:1].isdigit()):
                i += 1
        elif base in ('pnpm', 'yarn', 'npm', 'poetry', 'uv', 'pipenv', 'bundle') and nxt in ('exec', 'dlx', 'run') \
                and i + 2 < n and (nxt != 'run' or base in ('poetry', 'uv', 'pipenv')):
            i += 2
            while i < n and words[i].startswith('-'):
                i += 1
        elif base in ('pnpm', 'yarn') and nxt in RUNNERS:
            i += 1
        elif re.match(r'python[\d.]*$', base) and nxt == '-m':
            i += 2
        else:
            break
    if i >= n:
        return None
    base = words[i].rsplit('/', 1)[-1]
    args = words[i + 1:]
    first = next((a for a in args if not a.startswith('-')), '')
    if base in QUIET or (piped and base in FILTERS):
        return None
    if base in RUNNERS:
        return 'test'
    if base in ('npm', 'pnpm', 'yarn', 'bun', 'go', 'cargo') and first == 'test':
        return 'test'
    if (base == 'npm' and first in ('i', 'install')) or (base == 'pnpm' and first in ('i', 'install', 'add')) \
            or (base == 'yarn' and first == 'install'):
        return 'install'
    if base == 'git':
        j = 0
        while j < len(args) and args[j].startswith('-'):
            j += 2 if args[j] in ('-C', '-c', '--git-dir', '--work-tree') else 1
        if args[j:j + 1] == ['log']:
            content = re.compile(r'-[pucL]|-U|--(patch|stat|numstat|shortstat|name-only|name-status|raw|cc|unified|compact-summary|remerge-diff|diff-merges|dirstat|summary|binary)')
            return 'other' if any(content.match(a) for a in args[j + 1:]) else 'git-log'
    return 'other'

if pattern != 'generic':
    # @tsv escaped the command; put newlines, tabs and backslashes back.
    cmd = re.sub(r'\\([ntr\\])', lambda m: {'n': '\n', 't': '\t', 'r': '\r'}.get(m.group(1), '\\'), os.environ.get('CMD', ''))
    kinds = {classify(w, p) for w, p in segments(cmd)} - {None}
    # Several programs, or one we do not know: the generic pass loses least.
    pattern = kinds.pop() if len(kinds) == 1 else 'other'
    # A cut-off run has no totals to summarise: keep it all.
    if pattern in ('test', 'install') and os.environ.get('INTERRUPTED') == '1':
        pattern = 'other'
    if pattern == 'other':
        if os.environ.get('SUPERCHARGER_COMPACT_GENERIC', '1') == '0':
            raise SystemExit(0)
        pattern = 'generic'

# ---- what the output itself says about a test run
FAILSIGN = re.compile(
    r'\bFAIL(ED|URES?)?\b|\bERRORS?\b|[✗✘✖❌✕]|\b[1-9]\d* (\w+ )?(failed|failing|failures?|errors?)\b'
    r'|^\s*not ok\b|^# fail +[1-9]|\bpanic(ked at|:)|^Traceback|(Error|Exception):|AssertionError'
    r'|\berror(\[E\d+\])?:|\b[Ff]ailed to\b|● |ELIFECYCLE|[Ee]xit(ed)?( with)? (status|code) [1-9]'
    r'|[Uu]nhandled|Segmentation fault|command not found|KeyboardInterrupt|^\(fail\)|^\s*[1-9]\d* fail$'
    r'|\berror TS\d+:|^g?make(\[\d+\])?: \*\*\* |coverage threshold.{0,100}not met|\brc=[1-9]'
    r'|^(Killed|Terminated)\b|^\s+\d+:\d+\s+error\s|Failed asserting that|^sh: (\d+: )?[^:]{1,100}: not found')
# Assertion detail that belongs to a failure but does not name one.
FAILDETAIL = re.compile(r'^E\s|^\s+\S+_test\.go:\d+:|^\s*(Expected|Received|left|right)\b *:|^assertion\b')
if pattern == 'test':
    plain = [re.sub(r'\x1b\[[0-9;]*m', '', l) for l in lines]
    failing = [i for i, l in enumerate(plain) if FAILSIGN.search(l)]

if pattern == 'git-log':
    head = lines[:5]
    tail = lines[-5:] if line_count > 10 else []
    summary = '\n'.join(head)
    if tail:
        summary += f'\n... [{line_count - 10} commits omitted] ...\n' + '\n'.join(tail)
    print(summary)

elif pattern == 'test':
    # Extract pass/fail counts. The LAST match: runners print the totals last, and
    # the first match was often a test name ("test_0 PASSED" read as "0 passed").
    def _last(rx):
        ms = list(re.finditer(rx, output, re.IGNORECASE))
        return ms[-1] if ms else None
    pass_match = _last(r'\b(\d+)\s+passed')
    fail_match = _last(r'\b(\d+)\s+failed')
    skip_match = _last(r'\b(\d+)\s+skipped')
    err_match  = _last(r'\b(\d+)\s+errors?\b')
    duration   = re.search(r'(?:in|took|finished in)\s+([\d.]+\s*[ms]+)', output, re.IGNORECASE)

    several = max(len(re.findall(rx, output, re.IGNORECASE))
                  for rx in (r'\b\d+[ \t]+passed', r'\b\d+[ \t]+failed', r'\b\d+[ \t]+errors?\b')) > 1
    if several and re.search(r'\b[1-9]\d*[ \t]+(failed|errors?)\b', output, re.IGNORECASE):
        pass_match = fail_match = skip_match = err_match = None

    parts = []
    if pass_match: parts.append(f'{pass_match.group(1)} passed')
    if fail_match: parts.append(f'{fail_match.group(1)} failed')
    if skip_match: parts.append(f'{skip_match.group(1)} skipped')
    if err_match:  parts.append(f'{err_match.group(1)} errors')
    summary_line = ', '.join(parts) if parts else f'{line_count} lines of test output'
    if duration: summary_line += f' (in {duration.group(1)})'

    # Find failure block — keep last 25 lines around 'FAIL' / 'failed' / 'Error'
    fail_indices = [i for i, l in enumerate(lines) if re.search(r'(FAIL|✗|❌|Error:|AssertionError|expect)', l)]
    if failing:
        fail_indices = fail_indices or failing
        start = max(0, fail_indices[0] - 5)
        # 4.4.3: start where the failure DETAIL is. `pytest -v` prints a progress line
        # per test ("tests/x.py::test_a FAILED"), so the first match was usually that
        # line and the 30-line window filled with PASSED neighbours, never reaching
        # the assertion. Prefer pytest's FAILURES/ERRORS section; else the first
        # match that is not a one-line progress entry.
        detail = [i for i, l in enumerate(lines) if re.match(r'=+ (FAILURES|ERRORS) =+\s*$', l.strip())]
        verdict = re.compile(r'\s(PASSED|FAILED|ERROR|SKIPPED|XFAIL|XPASS)\b')
        def progress(l):
            return '::' in l and verdict.search(l)
        if detail:
            start = detail[0]
        else:
            real = [i for i in fail_indices if not progress(lines[i])]
            if real:
                start = max(0, real[0] - 5)
        end = min(len(lines), fail_indices[-1] + 20)
        if end <= start:
            end = min(len(lines), start + 30)
        # Cap excerpt at 30 lines
        if end - start > 30:
            end = start + 30
        excerpt = '\n'.join(lines[start:end])
        # 4.4.2 (ideas from headroomlabs-ai/headroom log_compressor.rs): the excerpt
        # is one window from the FIRST failure, so later failures and pytest's
        # "short test summary info" fell outside it. Every per-test failure line is
        # now kept (pytest FAILED/ERROR, go --- FAIL, jest ✕/●, vitest FAIL), and the
        # omitted marker names the exception types the excerpt does not show, so
        # Claude can tell whether the saved full output is worth opening.
        in_excerpt = set(range(start, end))
        ids = [i for i, l in enumerate(lines) if i not in in_excerpt
               and re.match(r'(FAILED|ERROR) \S|--- FAIL: |FAIL \S|[✕×] |● ', l.strip())]
        # Every other failing line stays too, by position so that repeats are kept:
        # also a mocha-style numbered title (with the more-indented lines under it)
        # and the reason on the line after a Rust "panicked at".
        want = set()
        for i, l in enumerate(plain):
            if FAILSIGN.search(l) or FAILDETAIL.search(l):
                want.add(i)
            if 'panicked at' in l:
                want.add(i + 1)
            if re.match(r'\s*\d+\) \S', l):
                want.add(i)
                indent = len(l) - len(l.lstrip())
                for j in range(i + 1, min(i + 6, len(plain))):
                    if not plain[j].strip() or len(plain[j]) - len(plain[j].lstrip()) <= indent:
                        break
                    want.add(j)
        extra = [i for i in sorted(want - in_excerpt - set(ids))
                 if i < len(lines) and not (ids and progress(plain[i]))]
        # Too many to list: leave the output as it is.
        if len(ids) + len(extra) > 80:
            raise SystemExit(0)
        all_failures = (f'\n[All failing tests — {len(ids)}]\n' + '\n'.join(lines[i].strip() for i in ids)) if ids else ''
        if extra:
            all_failures += f'\n[Other failure lines — {len(extra)}]\n' + '\n'.join(lines[i] for i in extra)
        kept = in_excerpt | set(ids) | set(extra)
        types = []
        for i, l in enumerate(lines):
            if i in kept:
                continue
            for t in re.findall(r'\b([A-Z]\w*(?:Error|Exception))\b', l):
                if t not in types and t not in excerpt:
                    types.append(t)
        omitted = max(0, line_count - len(kept))
        detail = f'; other exception types: {", ".join(types[:5])}' if types else ''
        print(f'[Test summary] {summary_line}\n[Failure excerpt — {end-start} lines]\n{excerpt}'
              f'{all_failures}\n[{omitted} lines omitted{detail}]')
    else:
        # No failure sign is not a pass: show the end as it is and give no verdict.
        print(f'[Test summary] {summary_line}\n' + '\n'.join(lines[-20:])
              + f'\n[{len(lines) - 20} earlier lines omitted; no verdict]')

elif pattern == 'install':
    # Find "added N packages" / "X packages installed"
    added = re.search(r'\b(\d+)\s+packages?(?:\s+(?:added|installed|updated))?', output, re.IGNORECASE)
    duration = re.search(r'(?:in|took)\s+([\d.]+\s*[ms]+)', output, re.IGNORECASE)
    summary_line = []
    if added: summary_line.append(f'{added.group(1)} packages')
    if duration: summary_line.append(f'in {duration.group(1)}')

    # Show only warnings/errors from output
    plain = [re.sub(r'\x1b\[[0-9;]*m', '', l) for l in lines]
    relevant = [l for l in plain if re.search(r'\b(warn|error|failed|deprecated|peer dep)|ERR[!_]', l, re.IGNORECASE)
                or FAILSIGN.search(l)]
    total = len(relevant)
    # 4.4.2 (headroom log_compressor.rs): fold lines that differ only in numbers,
    # hex or paths AFTER their first ':' or '=', so distinct packages stay distinct
    # and the same message repeated for many versions shows once with a count. A
    # line with neither is kept as is: normalising all of it would merge packages.
    groups, order = {}, []
    for l in relevant:
        m = re.match(r'([^:=]*[:=])(.*)', l)
        key = m.group(1) + re.sub(r'0x[0-9a-fA-F]+|\d+(?:\.\d+)*|/\S+', '#', m.group(2)) if m else l
        if key not in groups:
            groups[key] = [l, 0]; order.append(key)
        groups[key][1] += 1
    relevant = [groups[k][0] + (f'  [x{groups[k][1]} similar]' if groups[k][1] > 1 else '') for k in order]
    shown_total = len(relevant)
    # The cap never cuts a failure line.
    late = [l for l in relevant[15:] if FAILSIGN.search(l)]
    if len(late) > 80:
        raise SystemExit(0)
    relevant = relevant[:15] + late

    base = '[Install summary] ' + (', '.join(summary_line) if summary_line else f'{line_count} lines')
    if relevant:
        # Say what the cap dropped, so 15 shown out of 200 does not read as "all of them".
        errs = sum(1 for l in relevant if re.search(r'\berr', l, re.IGNORECASE))
        hidden = shown_total - len(relevant)
        more = f'\n[+{hidden} more warning/error lines omitted]' if hidden > 0 else ''
        more += f'\n[{len(lines) - len(relevant)} lines omitted; no verdict]'
        base += f'\n[Warnings/errors ({total}, {errs} of the shown are errors)]\n' + '\n'.join(relevant) + more
    else:
        base += '\n' + '\n'.join(plain[-20:]) + f'\n[{max(0, len(lines) - 20)} earlier lines omitted; no verdict]'
    print(base)

if pattern == 'generic':
    # 4.4.2 (ideas from headroom lossless_compaction.py and dense_line_elider.py):
    # for any other command, only steps that keep the meaning: colour codes go,
    # a run of 3+ identical lines becomes one line and a count, and lines that are
    # long and nearly space-free (minified JS, base64) keep their head and tail
    # when such lines add up to 2000+ chars, so a lone token or URL is spared.
    # Rewritten only when that saves at least 1000 chars and a fifth of the output.
    # 8000+ chars only: replaying 1421 real outputs, 4000 cost ~120 ms on 5x more
    # calls for 13% more saving.
    if len(output) < 8000:
        raise SystemExit(0)
    text = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', output)
    ls, out, i = text.split('\n'), [], 0
    while i < len(ls):
        j = i
        while j + 1 < len(ls) and ls[j + 1] == ls[i]:
            j += 1
        if j - i >= 2 and ls[i].strip():
            out += [ls[i], f'[... previous line repeated {j - i} more times]']
        else:
            out += ls[i:j + 1]
        i = j + 1
    dense = [k for k, l in enumerate(out) if len(l) >= 300 and l.count(' ') <= 0.06 * len(l)]
    if sum(len(out[k]) for k in dense) >= 2000:
        for k in dense:
            l = out[k]
            out[k] = l[:160] + f'[... {len(l) - 240} chars elided]' + l[-80:]
    new = '\n'.join(out)
    if len(output) - len(new) >= max(1000, len(output) // 5):
        print(new)
PYEOF
# Output goes by stdin: Linux caps a single env variable at 128 KB.
COMPACTED=$(printf '%s' "$OUTPUT" | CMD="${CMD:0:20000}" INTERRUPTED="$INTERRUPTED" PATTERN="$PATTERN" LINE_COUNT="$LINE_COUNT" python3 -c "$_PY")

[ -z "$COMPACTED" ] && exit 0
# Keep the full output recoverable: the summary is all the model sees.
NOTE="$(printf '%s' "$OUTPUT" | SC_HOOKS_DIR="$HOOKS_DIR" python3 -c 'import os,sys; sys.path.insert(0, os.environ["SC_HOOKS_DIR"]); from lib_fulloutput import save; sys.stdout.write(save(sys.stdin.read()))' 2>/dev/null || true)"
[ -z "$NOTE" ] && exit 0
COMPACTED="$COMPACTED$NOTE"

# Bash's PostToolUse output shape is an object; a bare string is rejected by Claude Code
# ("does not match Bash's output shape") and the compaction never lands. The object is
# copied and stdout replaced; stderr/interrupted/isImage are type-checked. Non-object
# tool_response => emit nothing.
OUT_JSON=$(printf '%s\n' "$_INPUT" | jq -c --arg s "$COMPACTED" 'select((.tool_response | type) == "object") | .tool_response as $r | {hookSpecificOutput:{hookEventName:"PostToolUse",updatedToolOutput:(($r | if .stdout == null then del(.output) else . end) + {stdout:$s,stderr:(if ($r.stderr|type)=="string" then $r.stderr else "" end),interrupted:($r.interrupted==true),isImage:($r.isImage==true)})}}' 2>/dev/null || true)
[ -z "$OUT_JSON" ] && exit 0

# Use v2.1.121 updatedToolOutput to replace Claude's view with the compacted summary.
# Original output is preserved in transcript log; only context-injected version is compacted.
printf '%s\n' "$OUT_JSON"
echo "[Supercharger] bash-output-compactor: compressed $LINE_COUNT-line $PATTERN output" >&2

exit 0
