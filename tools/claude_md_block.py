#!/usr/bin/env python3
"""Find, replace and remove the Supercharger managed block in ~/.claude/CLAUDE.md.

One implementation for install.sh, uninstall.sh, sc-toggle.sh and input-budget.sh,
so every reader agrees where the block ends. The block is

    # --- Claude Supercharger vX ---      (start marker)
    ...
    # --- End Claude Supercharger ---     (end marker)

Blocks written before the end marker existed have no end, and every reader used
to treat them as running to EOF, deleting whatever another tool appended after
them. Those are migrated: the old block ends at the first rule that hits

  1. the last line of the shipped template (ANCHORS), inclusive;
  2. the line before a foreign `<!-- NAME -->` opener;
  2b. the line before a code fence;
  3. the next start marker, or EOF.

Usage:
  claude_md_block.py replace FILE BLOCKFILE   swap every block for BLOCKFILE
  claude_md_block.py append FILE BLOCKFILE    add BLOCKFILE at the end, strip nothing
  claude_md_block.py remove FILE              delete every block
  claude_md_block.py extract FILE             print the first block
  claude_md_block.py has FILE                 exit 0 if a block exists
  claude_md_block.py shape FILE               print marked|anchor|opener|fence|eof|legacy
  claude_md_block.py lossy FILE               exit 0 if replace/remove would drop an
                                              end-marker-less block to EOF (rule 3)

Files are handled as bytes, so foreign CRLF content is never normalised.
"""
import os
import re
import sys
import tempfile

START_PREFIX = b'# --- Claude Supercharger'
LEGACY_H1 = re.compile(rb'^# Claude Supercharger v[0-9][0-9.]*$')
END_MARKER = b'# --- End Claude Supercharger ---'
# Last line of the shipped template, one entry per revision. Add the new last
# line when the template changes; never remove an old one.
ANCHORS = [b'| Git worktree | superpowers:using-git-worktrees |',
           b'as your first action. Do not reason about it \xe2\x80\x94 just dispatch.',
           b'When [SUPERCHARGER CONTEXT] appears, use the classification to '
           b'calibrate your response approach. Use sub-agents when the task '
           b'complexity warrants it, not on every prompt.']
OPENER = re.compile(rb'^<!--\s*[A-Z][A-Z0-9_]*(:[A-Z0-9_]+)*\s*-->$')
MAX_BLOCKS = 10


def _strip(line):
    return line.rstrip(b'\r\n \t')


def _blank(line):
    return not line.strip()


def _lines(data):
    return data.splitlines(keepends=True)


def _fence(ln):
    """-> (char, run length, rest) when the line starts like a CommonMark fence
    (0-3 spaces, then 3+ backticks or tildes), else None. No regex: a 1 MB line
    of backticks costs one pass."""
    ln = ln.rstrip(b'\r\n')
    t = ln.lstrip(b' ')
    if len(ln) - len(t) > 3 or t[:3] not in (b'```', b'~~~'):
        return None
    rest = t.lstrip(t[:1])
    return t[:1], len(t) - len(rest), rest


def _opens(ln):
    f = _fence(ln)
    # a backtick opener's info string has no backtick: ```x``` is inline code
    return f if f and not (f[0] == b'`' and b'`' in f[2]) else None


def _fenced(lines):
    """Indexes inside a CLOSED fence. A start marker quoted in a code fence is
    the user's text; an unclosed fence is ignored so it cannot hide ours."""
    out, open_at, fence = set(), None, None
    for i, ln in enumerate(lines):
        if open_at is None:
            fence = _opens(ln)
            if fence:
                open_at = i
            continue
        f = _fence(ln)
        # closer: same character, at least as long, nothing after it
        if f and f[0] == fence[0] and f[1] >= fence[1] and not f[2].strip(b' \t'):
            out.update(range(open_at, i + 1))
            open_at = None
    return out


def _starts(lines, fenced=None):
    fenced = _fenced(lines) if fenced is None else fenced
    return [i for i, ln in enumerate(lines) if ln.startswith(START_PREFIX) and i not in fenced]


def _legacy_start(lines):
    # Only the exact header every pre-v2.3 template had (`# Claude Supercharger
    # v1.0.0`): a user's own `# Claude Supercharger v4 tips...` heading is text.
    fenced = _fenced(lines)
    for i, ln in enumerate(lines):
        if LEGACY_H1.match(_strip(ln)) and i not in fenced:
            return i
    return None


def _block_at(lines, s, starts, fenced=frozenset()):
    # A marker, anchor or opener inside a closed fence is the user's quoted text.
    limit = next((i for i in starts if i > s), len(lines))
    for i in range(s + 1, limit):
        if _strip(lines[i]) == END_MARKER and i not in fenced:
            return s, i + 1, 'marked'
    for i in range(s + 1, limit):
        if _strip(lines[i]) in ANCHORS and i not in fenced:
            return s, i + 1, 'anchor'
    for i in range(s + 1, limit):
        # No template ever had a code fence: a fence line after an unmarked
        # start is the user's, so the old block ends before it.
        op = OPENER.match(_strip(lines[i])) and i not in fenced
        if op or _opens(lines[i]):
            e = i
            while e > s + 1 and _blank(lines[e - 1]):
                e -= 1
            return s, e, 'opener' if op else 'fence'
    e = limit
    while e > s + 1 and _blank(lines[e - 1]):
        e -= 1
    return s, e, 'eof'


def _block(lines):
    """-> (start, end_exclusive, shape) over line indexes of the first block, or
    None. A block with a real end marker wins over any unmarked start."""
    fenced = _fenced(lines)
    starts = _starts(lines, fenced)
    for st in starts:
        b = _block_at(lines, st, starts, fenced)
        if b[2] == 'marked':
            return b
    if starts:
        return _block_at(lines, starts[0], starts, fenced)
    # A bare `# Claude Supercharger vX` header is a pre-v2.3 block only when the
    # file has no start marker at all.
    s = _legacy_start(lines)
    return None if s is None else (s, len(lines), 'legacy')


def bounds(data):
    """-> (start_byte, end_byte_exclusive, shape) for the first block, or None."""
    lines = _lines(data)
    b = _block(lines)
    if b is None:
        return None
    s, e, shape = b
    return sum(map(len, lines[:s])), sum(map(len, lines[:e])), shape


def _nl(line):
    return line if line.endswith((b'\n', b'\r')) else line + b'\n'


def _trim(lines, lead, trail=True):
    lines = list(lines)
    while trail and lines and _blank(lines[-1]):
        lines.pop()
    while lead and lines and _blank(lines[0]):
        lines.pop(0)
    return [_nl(x) for x in lines]


def _note(msg):
    sys.stderr.write('claude_md_block: note: ' + msg + '\n')


def _strip_blocks(data, quiet=False):
    """-> (lines before first block, lines after all blocks, shape of the first,
    whether an end-marker-less block was dropped to its next start / EOF)."""
    lines = _lines(data)
    # Every extent is decided on the ORIGINAL lines: deciding again after a
    # removal would let an old block run on past where the next start used to be.
    fenced = _fenced(lines)
    starts = _starts(lines, fenced)
    blocks = [_block_at(lines, s, starts, fenced) for s in starts]
    if any(b[2] == 'marked' for b in blocks):
        # Beside a marked block, only an old block ending at a known last line
        # is ours; any other unmarked start stays user text.
        blocks = [b for b in blocks if b[2] in ('marked', 'anchor')]
    elif not starts:
        b = _block(lines)  # the pre-v2.3 header, if any
        blocks = [b] if b else []
    blocks = blocks[:MAX_BLOCKS]
    if not blocks:
        return None
    lossy = False
    for s, e, shape in blocks:
        if shape in ('eof', 'fence') and any(not _blank(x) for x in lines[s + 1:e]):
            lossy = True
            if not quiet:
                to = ("the user's code fence" if shape == 'fence'
                      else 'the next block or end of file')
                _note('no end marker or known last line found; removed everything '
                      'from the start marker to ' + to)
    first, shape = blocks[0][0], blocks[0][2]
    for s, e, _ in reversed(blocks):
        del lines[s:e]
    return lines[:first], lines[first:], shape, lossy


def append(data, block):
    block = _nl(block) if block and not block.endswith(b'\n') else block
    keep = _trim(_lines(data), lead=False)
    return b''.join(keep) + (b'\n' if keep else b'') + block


def replace(data, block):
    r = _strip_blocks(data)
    if r is None:
        return append(data, block)
    block = _nl(block) if block and not block.endswith(b'\n') else block
    before, after = r[0], r[1]
    before = _trim(before, lead=False)
    after = _trim(after, lead=True)
    return (b''.join(before) + (b'\n' if before else b'') + block
            + (b'\n' if after else b'') + b''.join(after))


def remove(data):
    r = _strip_blocks(data)
    if r is None:
        return data
    before, after = r[0], r[1]
    before = _trim(before, lead=False)
    after = _trim(after, lead=True)
    return b''.join(before) + (b'\n' if before and after else b'') + b''.join(after)


def extract(data):
    lines = _lines(data)
    b = _block(lines)
    if b is None:
        return b''
    s, e, shape = b
    out = b''.join(_nl(x) for x in lines[s:e])
    # A block that ended at its template's last line, or at a foreign opener, is
    # closed here so what is saved has an end marker. A block ended by a code
    # fence, EOF or the next start has no known extent: left as found.
    if shape in ('anchor', 'opener'):
        out += END_MARKER + b'\n'
    return out


def _read(path):
    try:
        with open(path, 'rb') as f:
            return f.read()
    except FileNotFoundError:
        return b''


def _write(path, data):
    path = os.path.realpath(path)
    d = os.path.dirname(path) or '.'
    fd, tmp = tempfile.mkstemp(dir=d, prefix='.claude_md_block.')
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(data)
        if os.path.exists(path):
            os.chmod(tmp, os.stat(path).st_mode & 0o7777)
        else:  # mkstemp makes 0600; a new CLAUDE.md gets what open() would give
            um = os.umask(0)
            os.umask(um)
            os.chmod(tmp, 0o644 & ~um)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def main(argv):
    if len(argv) < 3:
        sys.stderr.write(__doc__)
        return 2
    cmd, path = argv[1], argv[2]
    data = _read(path)
    if cmd in ('replace', 'append') and len(argv) == 4:
        with open(argv[3], 'rb') as f:
            _write(path, (replace if cmd == 'replace' else append)(data, f.read()))
        return 0
    if cmd == 'remove':
        if bounds(data) is not None:
            _write(path, remove(data))
        return 0
    if cmd == 'extract':
        sys.stdout.buffer.write(extract(data))
        return 0
    if cmd == 'has':
        return 0 if bounds(data) is not None else 1
    if cmd == 'shape':
        b = bounds(data)
        if b is not None:
            sys.stdout.buffer.write(b[2].encode() + b'\n')  # no CR on Windows: install.sh compares it
        return 0
    if cmd == 'lossy':
        # exit 0 when replace/remove would discard an end-marker-less block of
        # unknown extent (rule 3), so the caller can back the file up first.
        r = _strip_blocks(data, quiet=True)
        return 0 if r is not None and r[3] else 1
    sys.stderr.write(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
