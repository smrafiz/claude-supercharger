#!/usr/bin/env python3
# Prints the subject of the first `git commit` a shell command (stdin) runs, or nothing
# when there is none, it is an --amend, or the subject is only known at run time.
# Only that commit's own words and heredoc are read. argv[1] = directory for a -F file.
import faulthandler
import os
import re
import sys

HD = re.compile(r'''<<(-?)[ \t]*(\\?)(["']?)((?<=["'])[^"'\n]+|[^\s"'\\<>()|;&]+)\3''')
PLAIN = re.compile(r'''[^\s\\'"$`;&|()<>]+''')
DQPLAIN = re.compile(r'[^\\"$`]+')
SUBPLAIN = re.compile(r'''[^\\'"$`()<#\n]+''')
EXPANDS = re.compile(r'\$[A-Za-z0-9_{(*@#?$!-]')
ASSIGN = re.compile(r'[A-Za-z_]\w*(\[[^]]*\])?\+?=')
KEYWORDS = {'then', 'do', 'else', 'elif', 'if', 'while', 'until', '!', '{', 'coproc'}
# Commands that run the rest of their words; the value is their options taking an argument.
WRAPPERS = {
    'command': (), 'builtin': (), 'exec': ('-a',), 'nohup': (), 'setsid': (), 'time': (),
    'env': ('-u', '-C', '-S'), 'nice': ('-n',), 'ionice': ('-c', '-n'),
    'stdbuf': ('-i', '-o', '-e'), 'timeout': ('-k', '-s'), 'doas': ('-u', '-C'),
    'sudo': ('-u', '-g', '-h', '-p', '-C', '-D', '-R', '-T', '-U', '-r', '-t'),
}
SHELLS = {'sh', 'bash', 'zsh', 'dash', 'ksh'}
# git commit options whose next word is their value, never a message.
SKIP_VALUE = {'-C', '-c', '-t', '--author', '--date', '--template', '--trailer', '--cleanup',
              '--reuse-message', '--reedit-message', '--fixup', '--squash'}
MAX_DEPTH = 5
# Seconds. The secret scan runs after this parser and both share the hook timeout.
DEADLINE = 3.0


def body(s, i, dash, tag):
    """Heredoc body starting at line start i: (text, index after the terminator line)."""
    out, n = [], len(s)
    while i < n:
        e = s.find('\n', i)
        e = n if e < 0 else e
        line = s[i:e].rstrip('\r')
        if dash:
            line = line.lstrip('\t')
        i = e + 1
        if line == tag:
            break
        out.append(line)
    return '\n'.join(out), min(i, n)


def backtick(s, i):
    """i is just after a backtick: index just after the closing one."""
    n = len(s)
    while i < n:
        if s[i] == '\\':
            i += 2
        elif s[i] == '`':
            return i + 1
        else:
            i += 1
    return n


def sub(s, i):
    """i is just after `$(`: index just after its `)`."""
    n, depth, docs = len(s), 1, []
    while i < n:
        m = SUBPLAIN.match(s, i)
        if m:
            i = m.end()
            continue
        c = s[i]
        if c == '\\':
            i += 2
        elif c == "'":
            j = s.find("'", i + 1)
            i = n if j < 0 else j + 1
        elif c == '"':
            i = dq(s, i + 1, None)
        elif c == '`':
            i = backtick(s, i + 1)
        elif c == '#' and s[i - 1] in ' \t\n;(':
            j = s.find('\n', i)
            i = n if j < 0 else j
        elif c == '(':
            depth += 1
            i += 1
        elif c == ')':
            depth -= 1
            i += 1
            if not depth:
                return i
        elif s.startswith('<<<', i):
            i += 3
        elif c == '<' and HD.match(s, i):
            m = HD.match(s, i)
            docs.append((m.group(1), m.group(4)))
            i = m.end()
        elif c == '\n' and docs:
            i += 1
            for dash, tag in docs:
                i = body(s, i, dash, tag)[1]
            docs = []
        else:
            i += 1
    return n


def dq(s, i, subs):
    """i is just after an opening double quote: index just after the closing one."""
    n = len(s)
    while i < n:
        m = DQPLAIN.match(s, i)
        if m:
            i = m.end()
            continue
        c = s[i]
        if c == '\\':
            i += 2
        elif c == '"':
            return i + 1
        elif s.startswith('$(', i):
            j = sub(s, i + 2)
            if subs is not None:
                subs.append(s[i + 2:j - 1])
            i = j
        elif c == '`':
            j = backtick(s, i + 1)
            if subs is not None:
                subs.append(s[i + 1:j - 1])
            i = j
        else:
            i += 1
    return n


def commands(s, written):
    """Yield (raw words, heredocs, substitutions) for each simple command."""
    i, n, start, redirect = 0, len(s), None, ''
    cur, done, pending = ([], [], []), [], []
    while True:
        c = s[i] if i < n else ''
        if start is not None and (not c or c in ' \t\r\n;&|()<>'):
            word = s[start:i]
            start = None
            if redirect:
                if '>' in redirect:
                    written.add(unquote(word)[0])
                redirect = ''
            elif not (c and c in '<>' and word.isdigit()):
                cur[0].append(word)
        # NAME=( ... ) is an array: its words are not run.
        if c == '(' and s[i - 1:i] == '=' and cur[0] and ASSIGN.fullmatch(cur[0][-1]):
            i = sub(s, i + 1)
        elif c == '<' and s.startswith('<<<', i):
            redirect = '<'
            i += 3
        elif c == '<' and HD.match(s, i):
            m = HD.match(s, i)
            quoted = bool(m.group(2) or m.group(3))
            pending.append((m.group(1), m.group(4), quoted, cur))
            i = m.end()
        elif (c and c in '<>') or s.startswith('&>', i):
            j = i + 1
            while j < n and s[j] in '<>&|':
                j += 1
            redirect = s[i:j]
            i = j
        elif not c or c in '\n;&|()':
            redirect = ''
            if cur[0] or cur[2]:
                done.append(cur)
            if c == '\n' or not c:
                i += 1
                for dash, tag, quoted, owner in pending:
                    text, i = body(s, i, dash, tag)
                    owner[1].append((text, quoted))
                pending = []
                for record in done:
                    yield record
                done = []
                if not c:
                    return
            else:
                i += 1
            cur = ([], [], [])
        elif c in ' \t\r':
            i += 1
        elif c == '#' and start is None:
            j = s.find('\n', i)
            i = n if j < 0 else j
        elif s.startswith('\\\n', i) and start is None:
            i += 2
        else:
            if start is None:
                start = i
            m = PLAIN.match(s, i)
            if m:
                i = m.end()
            elif c == '\\':
                i += 2
            elif c == "'":
                j = s.find("'", i + 1)
                i = n if j < 0 else j + 1
            elif c == '"':
                i = dq(s, i + 1, cur[2])
            elif c == '`':
                j = backtick(s, i + 1)
                cur[2].append(s[i + 1:j - 1])
                i = j
            elif s.startswith('$(', i):
                j = sub(s, i + 2)
                cur[2].append(s[i + 2:j - 1])
                i = j
            else:
                i += 1


def unquote(raw):
    """(value of a word, offset of its first run-time expansion or None)."""
    out, size, first, i, n, quoted = [], 0, None, 0, len(raw), False
    while i < n:
        c = raw[i]
        piece, j = c, i + 1
        if c == '\\' and i + 1 < n:
            nxt = raw[i + 1]
            j = i + 2
            if nxt == '\n':
                piece = ''
            elif quoted and nxt not in '$`"\\':
                piece = c + nxt
            else:
                piece = nxt
        elif c == '"':
            quoted = not quoted
            piece = ''
        elif c == "'" and not quoted:
            e = raw.find("'", i + 1)
            e = n if e < 0 else e
            piece, j = raw[i + 1:e], e + 1
        elif c == '`' or (c == '$' and (EXPANDS.match(raw, i) or (not quoted and raw[i + 1:i + 2] in ('"', "'")))):
            if first is None:
                first = size
            if c == '`':
                j = backtick(raw, i + 1)
            elif raw.startswith('$(', i):
                j = sub(raw, i + 2)
            piece = raw[i:j]
        out.append(piece)
        size += len(piece)
        i = j
    return ''.join(out), first


def known(text, first):
    """text, or '' when an expansion could still change whether the subject is valid."""
    if first is None:
        return text
    head = text[:first].lstrip()
    if '\n' not in head and ':' not in head and re.match(r'[a-z0-9-]*(\(.*)?!?\Z', head):
        return ''
    return text


def heredoc(text, quoted):
    """A heredoc body as the message; an unquoted delimiter lets the shell expand it."""
    if quoted:
        return text
    out, size, first, last = [], 0, None, 0
    for m in re.finditer(r'\\([$`\\])|`|' + EXPANDS.pattern, text):
        out.append(text[last:m.start()])
        size += m.start() - last
        piece = m.group(1) or m.group(0)
        if first is None and not m.group(1):
            first = size
        out.append(piece)
        size += len(piece)
        last = m.end()
    out.append(text[last:])
    return known(''.join(out), first)


def readmsg(path, written):
    # A file this same command writes does not hold the message yet.
    if not path or path in written:
        return ''
    if path == '~' or path.startswith('~/'):
        path = os.environ.get('HOME', '') + path[1:]
    path = os.path.join(sys.argv[1] if len(sys.argv) > 1 else '.', path)
    try:
        # Regular files only: opening a FIFO would hang.
        if not os.path.isfile(path):
            return ''
        with open(path, 'rb') as handle:
            return handle.read(65536).decode('utf-8', 'replace')
    except (OSError, ValueError):
        return ''


def value(raw, written):
    """The message a -m word stands for, or ''."""
    start = re.match(r'"?\$\(\s*cat\s*', raw)
    if start:
        doc = HD.match(raw, start.end())
        if doc:
            end = raw.find('\n', doc.end())
            if end < 0 or raw[doc.end():end].strip():
                return ''
            text = body(raw, end + 1, doc.group(1), doc.group(4))[0]
            return heredoc(text, bool(doc.group(2) or doc.group(3)))
        named = re.match(r'''"?\$\(\s*cat\s+(["']?)([^\s"'()<$`]+)\1\s*\)"?\Z''', raw)
        if named:
            return readmsg(named.group(2), written)
    return known(*unquote(raw))


def message(args, docs, written):
    i, msg, source = 0, None, None
    while i < len(args):
        arg = args[i]
        i += 1
        if arg == '--':
            break
        if arg == '--amend':
            return ''
        if arg in SKIP_VALUE:
            i += 1
            continue
        m = re.match(r'--(message|file)(?:\Z|=)', arg) or re.match(r'-[aeinopqsvz]*([mF])', arg)
        if not m:
            continue
        val = arg[m.end():]
        if not val:
            val = args[i] if i < len(args) else ''
            i += 1
        if m.group(1) in ('message', 'm'):
            if msg is None:
                msg = val
        elif source is None:
            source = val
    if msg is not None:
        return value(msg, written)
    if source is None:
        return ''
    path, first = unquote(source)
    if first is not None:
        return ''
    if path == '-':
        return heredoc(*docs[-1]) if docs else ''
    return readmsg(path, written)


def name(word):
    return word.replace('\\', '').rsplit('/', 1)[-1]


def xargs_options(words, k):
    """xargs' own options from words[k]: (index of its command, placeholder or None)."""
    n, hold = len(words), None
    while k < n and (words[k].startswith('-') or re.match(r'\d+\Z', words[k])):
        word = unquote(words[k])[0]
        k += 1
        if word == '--':
            break
        if word == '--replace' or word.startswith('--replace='):
            hold = word[10:] or '{}'
            continue
        m = re.match(r'-[0oprtx]*([adEIiLnPs])(.*)\Z', word)
        if not m:
            continue
        val = m.group(2)
        # -i takes its value attached only.
        if not val and m.group(1) != 'i' and k < n:
            val = unquote(words[k])[0]
            k += 1
        if m.group(1) in 'Ii':
            hold = val or '{}'
    return k, hold


def program(words):
    """(Index of the word that is run, past keywords, assignments and wrappers;
    the xargs placeholders that its words are subject to)."""
    k, n, holds = 0, len(words), ()
    while k < n:
        word = words[k]
        if word in KEYWORDS or ASSIGN.match(word):
            k += 1
        elif word == 'function':
            k += 2
        elif name(word) == 'xargs':
            k, hold = xargs_options(words, k + 1)
            if hold:
                holds += (hold,)
        elif name(word) in WRAPPERS:
            takes = WRAPPERS[name(word)]
            k += 1
            while k < n and (words[k].startswith('-') or ASSIGN.match(words[k])
                             or re.match(r'\d+(\.\d+)?[smhd]?\Z', words[k])):
                k += 2 if words[k] in takes else 1
        else:
            break
    return k, holds


def find(s, written, depth=0, holds=()):
    """Subject of the first `git commit` run by s that has a known one, or ''."""
    if depth > MAX_DEPTH:
        return ''
    for words, docs, subs in commands(s, written):
        for inner in subs:
            found = find(inner, written, depth + 1, holds)
            if found:
                return found
        k, own = program(words)
        if k >= len(words):
            continue
        own = holds + own
        run = name(words[k])
        if run == 'git' and words[k + 1:k + 2] == ['commit']:
            found = message(words[k + 2:], docs, written)
            # xargs replaces its placeholder: such a message is known only at run time.
            if found and not any(h in found for h in own):
                return found
        elif run in SHELLS:
            for j in range(k + 1, len(words) - 1):
                if re.match(r'-[a-z]*c[a-z]*\Z', words[j]):
                    script, first = unquote(words[j + 1])
                    found = find(script, written, depth + 1, own)
                    # The outer shell expanded part of this text before the inner one read it.
                    if found and (first is None or ('$' not in found and '`' not in found)):
                        return found
                    break
    return ''


def main():
    # A C thread ends the process on time; a regex holds the GIL, so a Python timer cannot.
    limit = float(sys.argv[2]) if len(sys.argv) > 2 else DEADLINE
    faulthandler.dump_traceback_later(limit, exit=True, file=open(os.devnull, 'w'))
    s = sys.stdin.buffer.read().decode('utf-8', 'replace')
    for line in find(s, set()).splitlines():
        if line.strip():
            sys.stdout.buffer.write(line.strip().encode('utf-8', 'replace') + b'\n')
            return


main()
