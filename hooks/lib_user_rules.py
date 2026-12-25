#!/usr/bin/env python3
"""Do the user's own permissions.deny/ask rules cover this tool call?

Usage: lib_user_rules.py SETTINGS-FILE... < payload.json
Exit 3 = no rule covers it. ANY other exit = treat it as covered: a crash, a missing
interpreter or an unreadable file must never read as "no rules" (lib-smart-approve.sh
would then auto-approve a call the user asked to be prompted for).

Rule syntax: code.claude.com/docs/en/permissions. Where it cannot be modelled exactly
the match is wider on purpose: a wrong match costs one ordinary prompt.
"""
import functools
import ipaddress
import json
import os
import posixpath
import re
import sys

NOT_COVERED = 3
MAX_COMMAND = 200000   # characters; more counts as covered, unmatched
MAX_CANDIDATES = 20000
MAX_PATH = 8192
MAX_PARTS = 100        # path components (every run of them is compared)
MAX_READ = 3000000     # characters read to find the starts of the subcommands

EDIT_TOOLS = ('Edit', 'Write', 'MultiEdit', 'NotebookEdit')
READ_TOOLS = ('Read', 'Grep', 'Glob', 'LS')
COMMAND_TOOLS = ('Bash', 'PowerShell', 'Monitor')
PATH_FIELDS = ('file_path', 'notebook_path', 'path')
ALIAS = {'Task': 'Agent'}
# A tool's primary text field.
SUBJECT = {'WebSearch': 'query', 'Agent': 'subagent_type', 'Skill': 'skill'}

SEPARATOR = re.compile(r'[;|&\n(){}`]')
BEGIN = re.compile(r'(?:\A|[;|&\n(){}`])\s*')      # up to the first word after a separator
PIECE = re.compile(r'[^;|&\n(){}`]+')
ASSIGN = re.compile(r'[A-Za-z_]\w*\+?=')
# One word as the shell reads quotes, and the simple reading that also takes a word cut in half
# by a separator.
WORDS = (re.compile(r'(?:"(?:\\.|[^"\\])*"|\'[^\']*\'|\\.|[^\s"\'\\])*', re.S), re.compile(r'\S*'))
SPACE = re.compile(r'\s*')
KEYWORD = re.compile(r'(?:if|then|elif|else|while|until|do|!)\s+')
WRAPPER = re.compile(r'(timeout|time|nice|nohup|stdbuf|command|builtin|noglob|xargs)\s+')


def glob(text, pattern):
    """`*` matches anything, `/` included. Linear: no backtracking."""
    parts = pattern.split('*')
    if len(parts) == 1:
        return text == pattern
    if not text.startswith(parts[0]):
        return False
    pos = len(parts[0])
    for part in parts[1:-1]:
        pos = text.find(part, pos)
        if pos < 0:
            return False
        pos += len(part)
    return len(text) - len(parts[-1]) >= pos and text.endswith(parts[-1])


def widen(pattern):
    """`?` and `[...]` as `*`: wider than either reading of them."""
    return re.sub(r'\[[!^]?\]?[^\]]*\]|\?', '*', pattern)


def star(pattern):
    return pattern[:-2] + '*' if pattern.endswith(':*') else pattern


def text_covered(texts, pattern):
    pattern = star(pattern)
    # `ls *` also matches a bare `ls`.
    bare = pattern[:-2] if pattern.endswith(' *') else None
    return any(glob(t, p) or t == bare for p in {pattern, widen(pattern)} for t in texts)


def starts(text):
    """Every place a command can start: after a separator, and again once assignments, keywords
    and wrappers with their options come off. Each place is read once. None = too much."""
    seen, read = set(), 0
    todo = [(m.end(), '') for m in BEGIN.finditer(text)]
    todo.append((0, ''))

    def after_word(at):
        """Where the text goes on after the word at `at`, in both readings."""
        nonlocal read
        ends = set()
        for rx in WORDS:
            stop = rx.match(text, at).end()
            end = SPACE.match(text, stop).end()
            # A quote left open was searched for up to the end of the text.
            read += (len(text) if text[stop:stop + 1] in ('"', "'") else end) - at
            if end > stop:
                ends.add(end)
        return ends

    while todo:
        at = todo.pop()
        if at in seen:
            continue
        seen.add(at)
        if len(seen) > MAX_CANDIDATES or read > MAX_READ:
            return None
        pos, wrapper = at
        m = ASSIGN.match(text, pos)
        if m:
            todo += [(end, '') for end in after_word(m.end())]
        m = KEYWORD.match(text, pos)
        if m:
            todo.append((m.end(), ''))
        m = WRAPPER.match(text, pos)
        if m:
            todo.append((m.end(), m.group(1)))
        if wrapper and text[pos:pos + 1] == '-':
            for end in after_word(pos):
                todo.append((end, wrapper))
                todo += [(e, wrapper) for e in after_word(end)]    # the option's value
        elif wrapper == 'timeout':
            todo += [(end, '') for end in after_word(pos)]         # the duration
    return sorted({pos for pos, _ in seen})


@functools.lru_cache(maxsize=2)
def commands(cmd):
    """[(text, sorted starts, {subcommand})] for each reading of the command; None = too much."""
    # A backslash-newline joins lines, but not after a comment or another backslash: keep both.
    joined = re.sub(r'\\\r?\n', ' ', cmd)
    out = []
    for text in {cmd, joined, re.sub(r'[ \t]+', ' ', joined)}:
        offsets = starts(text)
        if offsets is None:
            return None
        exact, read = {text.strip()}, 0
        for pos in offsets:
            m = PIECE.match(text, pos)
            if m:
                exact.add(m.group().strip())
                read += m.end() - pos
                if read > MAX_READ:
                    return None
        out.append((text, offsets, exact))
    return out


def command_covered(tool, cmd, pattern):
    if not isinstance(cmd, str) or len(cmd) > MAX_COMMAND:
        return True
    if tool == 'PowerShell':             # case-insensitive
        cmd, pattern = cmd.casefold(), pattern.casefold()
    readings = commands(cmd)
    if readings is None:
        return True
    pattern = star(pattern)
    bare = pattern[:-2] if pattern.endswith(' *') else pattern
    for text, offsets, exact in readings:
        if bare in exact:
            return True
        for pat in {pattern, widen(pattern)}:
            # Where a subcommand ENDS depends on quotes and nesting, so do not decide it: the
            # pattern may match anywhere from a start onward. Too wide only when its later
            # words come from the next subcommand.
            if '*' not in pat and not SEPARATOR.search(pat):
                continue
            head = pat.split('*')[0]
            for pos in offsets:
                if text.startswith(head, pos):
                    # Later starts see less text: if this one fails, they all do.
                    if glob(text[pos:], pat + '*'):
                        return True
                    break
    return False


def flat(path):
    """Lower case, forward slashes, no drive colon: one spelling for one place."""
    return re.sub(r'^/*([A-Za-z]):', r'/\1', path.replace('\\', '/')).casefold()


@functools.lru_cache(maxsize=16)
def path_runs(path, cwd, inside):
    """(the path and the folders above it, every run of consecutive components), of the path as
    given and resolved; None = too much. inside: a path below the project counts from the
    project folder down."""
    if path.startswith('~/'):
        path = os.path.expanduser(path)
    if not re.match(r'[\\/]|[A-Za-z]:', path):
        path = cwd + '/' + path
    if len(path) > MAX_PATH:
        return None
    roots = [r for r in (cwd, os.environ.get('CLAUDE_PROJECT_DIR')) if r]
    # What `/x` in the user settings is relative to.
    config = [r for r in (os.path.expanduser('~/.claude'), os.environ.get('CLAUDE_CONFIG_DIR')) if r]
    roots, config = ({posixpath.normpath(flat(r)) for r in rs + [os.path.realpath(r) for r in rs]}
                     for rs in (roots, config))
    runs = {''}
    whole = {posixpath.normpath(flat(path)), flat(os.path.realpath(path))}
    above = set(whole)
    for p in whole:
        def under(rs):
            return [r for r in rs if (p + '/').startswith(r.rstrip('/') + '/')]
        project = under(roots)
        # Not the folders above the project: a rule on one of those names would cover it all.
        least = min(map(len, project), default=0)
        above |= {p[:m.start()] for m in re.finditer('/', p) if m.start() >= max(least, 1)}
        for q in ([p[len(r):] for r in project + under(config)] if inside else []) + ([] if inside and project else [p]):
            parts = [c for c in q.split('/') if c]
            if len(parts) > MAX_PARTS:
                return None
            for i in range(len(parts)):
                for j in range(i + 1, len(parts) + 1):
                    runs.add('/'.join(parts[i:j]))
    return above, runs


def path_covered(path, pattern, cwd):
    """gitignore-style rule that matches at any depth, anchored or not: wider than Claude
    Code, meant never to be narrower."""
    if not isinstance(path, str) or pattern.startswith('!') or '\\' in pattern:
        return True
    pattern = re.sub(r'^/*([a-z]):/', r'//\1/', pattern.casefold())
    # As written, against the whole path: a rule that spells out the project's own folder.
    raw = re.sub(r'^//', '/', re.sub(r'(?:/\*\*)+/', '/*', widen(pattern))).rstrip('/')
    # `//x`, `~/x` and `../x` can name a place above the project; the others cannot.
    inside = not re.match(r'//|~|/?(?:\./+)*\.\.', pattern)
    pattern = re.sub(r'^(?:~|\.{1,2})?/+', '', pattern)
    while re.match(r'(?:\.{1,2}|\*\*)/', pattern):
        pattern = pattern.split('/', 1)[1].lstrip('/')
    pattern = re.sub(r'(?:/\*\*)+/', '/*', widen(pattern)).rstrip('/')
    if pattern in ('', '.', '..', '~') or '/../' in pattern or '/./' in pattern:
        return True
    got = path_runs(path, cwd, inside)
    if got is None:
        return True
    above, runs = got
    # `x/**` covers a search of the folder x itself.
    def folder(p):
        return {p, re.sub(r'/\*+$', '', p)}
    # `above` is compared with the rule as written.
    return (any(glob(w, p) for p in folder(raw) for w in above)
            or any(glob(r, p) for p in folder(pattern) for r in runs))


def url_covered(url, pattern):
    if not isinstance(url, str):
        return True
    if not pattern.lower().startswith('domain:'):
        return text_covered([url], pattern)
    m = re.match(r'[a-z][a-z0-9+.-]*:/*([^/?#]*)', url.strip(), re.I)
    # URL parsers disagree on these; do not guess the host.
    if not m or not m.group(1) or re.search(r'[\\\s@%]|[^\x21-\x7e]', m.group(1)):
        return True
    host = re.sub(r':\d*$', '', m.group(1)).rstrip('.').lower()
    if re.search(r'(?:^|\.)(?:\d+|0x[0-9a-f]*)$', host):
        try:
            ipaddress.IPv4Address(host)
        except ValueError:
            return True                  # another spelling of some IP address
    return glob(host, pattern[7:].strip().lower())


def rule_covers(rule, tool, ti, cwd):
    name, paren, spec = rule.strip().partition('(')
    name = name.strip()
    name = ALIAS.get(name, name)
    # mcp__server = all its tools. An Edit rule covers every file writer, a Read rule
    # searches and edits too, a Bash rule the commands Monitor runs.
    if not (glob(tool, name) or (name.startswith('mcp__') and tool.startswith(name + '__'))
            or (name == 'Edit' and tool in EDIT_TOOLS)
            or (name == 'Read' and tool in READ_TOOLS + EDIT_TOOLS)
            or (name == 'Bash' and tool == 'Monitor')):
        return False
    if not paren or not spec.endswith(')'):   # the bare name, or unparseable
        return True
    spec = spec[:-1].strip()
    if spec in ('', '*'):
        return True
    primary = SUBJECT.get(tool)
    # Tool(param:value)
    m = re.match(r'([A-Za-z_]\w*)\s*:\s*(.*)$', spec, re.S)
    builtin = tool in EDIT_TOOLS + READ_TOOLS + COMMAND_TOOLS + ('WebFetch',)
    if m and m.group(1) in ti and not (builtin and m.group(1) in PATH_FIELDS + ('command', 'url')):
        value = ti[m.group(1)]
        if isinstance(value, (dict, list)) or value is None:
            return True
        return text_covered([value if isinstance(value, str) else json.dumps(value)], m.group(2).strip())
    if tool in EDIT_TOOLS + READ_TOOLS:
        paths = [ti[k] for k in PATH_FIELDS if ti.get(k) is not None]
        if not paths and tool in EDIT_TOOLS + ('Read',):
            return True
        return any(path_covered(p, spec, cwd) for p in paths or ['.'])
    if tool in COMMAND_TOOLS:
        return command_covered(tool, ti.get('command'), spec)
    if tool == 'WebFetch':
        return url_covered(ti.get('url'), spec)
    if primary:
        value = ti.get(primary)
        if not isinstance(value, str):
            return True
        value = value.lstrip('/')
        return text_covered([value, '%s %s' % (value, ti.get('args'))], spec.lstrip('/'))
    # An MCP parameter the call does not carry never matches. Anything else is unknown.
    return not (m and tool.startswith('mcp__'))


def main(files):
    call = json.loads(sys.stdin.buffer.read().decode('utf-8', 'surrogateescape'))
    tool = ALIAS.get(call['tool_name'], call['tool_name'])
    ti = call.get('tool_input') or {}
    cwd = call.get('cwd') or (call.get('workspace') or {}).get('current_dir') or os.getcwd()
    cwd = cwd.replace('\r', '')
    for path in files:
        try:
            with open(path, encoding='utf-8-sig') as fh:
                perms = json.load(fh).get('permissions') or {}
            rules = [r.strip() for k in ('deny', 'ask') for r in (perms.get(k) or [])]
        except Exception as e:
            # Bash could read this file, so silence would turn an environment fault into
            # "autopilot declines everything" with nothing to diagnose it by.
            sys.stderr.write("[Supercharger] smart-approve: cannot read %s (%s)"
                             " — declining to auto-approve\n" % (path, type(e).__name__))
            return 0
        if any(rule_covers(r, tool, ti, cwd) for r in rules):
            return 0
    return NOT_COVERED


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
