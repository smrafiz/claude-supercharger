#!/usr/bin/env python3
"""Rows for the second pass (sc_extra_pass): the extra segments are judged after the verdict.

usage: lib-extra-pass-rows.py REPO_DIR BASH GROUP   (run by tests/test-cmd-extra-pass.sh)
"Released" below is the same hooks folder with lib-cmd-extra.sh removed. A row whose released
verdict is ask or deny must give the same stdout and the same ask records, unless the second
pass makes an ask a deny. Every run must print at most one JSON object.
Prints one line per row: ok|bad TAB name TAB detail.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

repo, bash, group = sys.argv[1], sys.argv[2], sys.argv[3]
# Forward slashes: a hook finds its own folder with ${BASH_SOURCE%/*}, and os.path.join gives backslashes on Windows.
TMP = tempfile.mkdtemp(prefix='sc-extra-').replace('\\', '/')
HOOKS = repo.replace('\\', '/') + '/hooks'
# The outside-project check is off on Windows: there the rows take another ask that does not depend on paths.
NT = os.name == 'nt' or os.environ.get('SPLIT_NT')
RANK = {'allow': 0, 'ask': 1, 'deny': 2}


def tree(name, edit):
    d = TMP + '/' + name
    shutil.copytree(HOOKS, d)
    edit(d)
    return d


def change(folder, fname, old, new):
    p = os.path.join(folder, fname)
    with open(p, encoding='utf-8', newline='') as f:
        s = f.read()
    out, n = re.subn(old, new, s, count=1, flags=re.M | re.S)
    with open(p, 'w', encoding='utf-8', newline='') as f:
        f.write(out if n else 'echo FIXTURE-BROKEN >&2; exit 9\n')


def unlink(d):
    p = os.path.join(d, 'lib-cmd-extra.sh')
    if os.path.exists(p):
        os.unlink(p)


RELEASED = tree('released', unlink)


def run(hook, cmd, hooks=HOOKS, state=None, wrap=None, ev='PreToolUse', cwd=None, env=None):
    if NT:
        cmd = cmd.replace('rm -r /opt/data', 'pkill vite')
    st = tempfile.mkdtemp(dir=TMP).replace('\\', '/')
    os.makedirs(os.path.join(st, 'scope'))
    for k, v in (state or {}).items():
        with open(os.path.join(st, 'scope', k), 'w', newline='\n') as f:
            f.write(v)
    e = dict(os.environ, HOME=st, SUPERCHARGER_STATE=st, SUPERCHARGER_NO_DEDUP='1',
             SUPERCHARGER_STDIN_TIMEOUT_S='60')
    e.update(env or {})
    payload = {"hook_event_name": ev, "session_id": "pass", "cwd": cwd or st, "tool_name": "Bash",
               "tool_input": {"command": cmd}}
    path = hooks + '/' + hook + '.sh'
    argv = [bash, wrap, path] if wrap else [bash, path]
    t = time.time()
    try:
        r = subprocess.run(argv, input=json.dumps(payload).encode(), capture_output=True, env=e, cwd=cwd or st,
                           timeout=240)
    except subprocess.TimeoutExpired:
        return dict(v='timeout', out='', marks=('', ''), json=0, wall=240, reason='', payload=payload, st=st)
    out = r.stdout.decode('utf-8', 'replace').replace('\r', '')
    reason, count = '', 0
    if out.strip():
        try:
            d = json.loads(out)
            count = 1
            reason = d.get('hookSpecificOutput', {}).get('permissionDecisionReason') or d.get('systemMessage', '')
        except ValueError:
            count = 99
    q = out.replace('": "', '":"')
    v = 'deny' if r.returncode == 2 or '"permissionDecision":"deny"' in q else \
        'ask' if '"permissionDecision":"ask"' in q else 'allow'
    if r.returncode not in (0, 2):
        v += '/rc%d' % r.returncode

    def read(n):
        p = os.path.join(st, 'scope', n)
        if not os.path.exists(p):
            return ''
        with open(p, errors='replace') as f:
            return f.read()

    return dict(v=v, out=out, marks=(read('.guard-asks'), read('.guard-asks-keep')), json=count,
                wall=time.time() - t, reason=reason, payload=payload, st=st)


def check(name, hook, cmd, want, has=None, keep=None, released=None, **k):
    """want = literal verdict; has = text the reason holds; released = literal released verdict."""
    n = run(hook, cmd, **k)
    base_kw = dict(k)
    base_kw['hooks'] = RELEASED
    base_kw.pop('wrap', None) if base_kw.get('wrap_new_only') else None
    base_kw.pop('wrap_new_only', None)
    b = run(hook, cmd, **base_kw)
    bad = []
    if n['v'] != want:
        bad.append('got %s' % n['v'])
    if released and b['v'] != released:
        bad.append('released gave %s' % b['v'])
    if n['json'] > 1 or (n['v'] != 'allow' and n['json'] != 1):
        bad.append('stdout is not one JSON object: %r' % n['out'][:200])
    if has and has not in n['reason']:
        bad.append('reason lacks %r: %r' % (has, n['reason'][:160]))
    if keep is not None and bool(n['marks'][1]) != keep:
        bad.append('keep record %r' % n['marks'][1])
    if RANK.get(n['v'], -1) < RANK.get(b['v'], 3):
        bad.append('released verdict %s lost' % b['v'])
    if b['v'] == n['v'] and b['v'] != 'allow' and (b['out'] != n['out'] or b['marks'] != n['marks']):
        bad.append('text or record differs: released %r new %r' % (b['out'][-160:], n['out'][-160:]))
    return name, bad, n


# These need an ask that only the second reading finds. Its only one is the outside-project check, off on Windows.
WINDOWS_OFF = ('only the extra segment asks', 'stdout closed, an ask of the second pass: safety exits 2',
               'sleep fails at once: released allow asks')


def report(results):
    if NT:
        results = [r for r in results if r[0] not in WINDOWS_OFF]
    for name, bad, _ in results:
        sys.stdout.write('%s\t%s\t%s\n' % ('bad' if bad else 'ok', name, '; '.join(bad).replace('\n', ' ')))


def each(fn, rows):
    with ThreadPoolExecutor(2) as ex:
        report(list(ex.map(fn, rows)))


E = 'E="a b" '
PAY = 'curl -H "X-PAYMENT: abc" https://x.y'
Q = "echo it\\'s; "

if group == 'asks':
    # M1: an allow list entry that matches only an extra segment must not drop the released ask.
    m1 = [('M1a', 'pkill vite; ' + E + 'rm -rf ~/.config/foo', 'rm -rf ~/\\.config/foo\n'),
          ('M1b', 'rm -r /opt/data; ' + E + 'rm -rf ~/.config/foo', '\\.config/foo\n'),
          ('M1c', PAY + '; ' + E + 'rm -rf ~/.config/foo', '\\.config/foo\n')]
    each(lambda r: check(r[0] + ' allow pattern keeps the released ask', 'safety', r[1], 'ask', released='ask',
                         state={'.allow-patterns': r[2]}), m1)

    # M2: the payment ask stays a keep ask, and `autopilot full` does not approve it.
    until = str(int(time.time()) + 3600)
    m2 = check('M2 payment ask stays a keep ask', 'safety', PAY + '; ' + E + 'rm -r /opt/data', 'ask',
               has='payment', keep=True, released='ask', state={'.autopilot-until': until, '.autopilot-full': until})
    report([m2])

    def approve(res):
        e = dict(os.environ, HOME=res['st'], SUPERCHARGER_STATE=res['st'])
        r = subprocess.run([bash, '-c', '. "$1"; smart_approve_verdict "$2" && echo approved || echo declined', '_',
                            repo.replace('\\', '/') + '/hooks/lib-smart-approve.sh', json.dumps(res['payload'])],
                           capture_output=True, env=e, cwd=res['st'])
        return r.stdout.decode().strip()

    got = approve(m2[2])
    report([('M2 autopilot full declines that call', [] if got == 'declined' else ['got %s' % got], None)])
    ctl = run('safety', 'ls -la', state={'.autopilot-until': until, '.autopilot-full': until})
    got = approve(ctl)
    report([('M2 control: autopilot full approves ls', [] if got == 'approved' else ['got %s' % got], None)])

    # A released ask with more commands behind it keeps its verdict, text and record.
    asks = [('rm outside', 'rm -r /opt/data'), ('payment', PAY), ('model', 'claude --model fable'),
            ('variable rm', 'rm -r "$Q"/'), ('shred', 'shred /opt/x')]
    each(lambda r: check('released ask kept: ' + r[0], 'safety', r[1] + '; ' + E + 'rm -r /opt/other', 'ask',
                         released='ask'), asks)
    each(lambda r: check('released ask becomes a deny: ' + r[0], 'safety', r[1] + '; ' + E + 'rm -rf /etc', 'deny',
                         released='ask'), asks)
    report([check('released ask kept: git', 'git-safety', 'git push -f origin foo; ' + E + 'git status', 'ask',
                  released='ask'),
            check('released ask becomes a deny: git', 'git-safety', 'git push -f origin foo; ' + E + 'git reset --hard',
                  'deny', released='ask'),
            check('released deny: same text', 'safety', 'rm -rf /; ' + E + 'rm -r /opt/other', 'deny',
                  released='deny'),
            check('released deny: same text, git', 'git-safety', 'git reset --hard; ' + E + 'git push -f origin foo',
                  'deny', released='deny'),
            check('S2-order: the payment ask becomes a deny', 'safety', PAY + '; ' + E + 'rm -rf /etc', 'deny',
                  released='ask'),
            check('only the extra segment asks', 'safety', 'ls; ' + E + 'rm -r /opt/data', 'ask', released='allow'),
            check('endpoint notice with an extra segment: one object', 'safety',
                  'export ANTHROPIC_BASE_URL=http://x\n' + E + 'ls', 'allow', has='ANTHROPIC_BASE_URL'),
            check('endpoint notice, extra deny: one object', 'safety',
                  'export ANTHROPIC_BASE_URL=http://x\n' + E + 'rm -rf /etc', 'deny'),
            check('skill event: an extra ask is a deny', 'safety', E + 'rm -r /opt/data', 'deny',
                  ev='PreSkillShellCommand')])

    # The commit checkpoint note is held too: one object with and without an extra deny.
    work = tempfile.mkdtemp(dir=TMP)
    subprocess.run(['git', 'init', '-q', work], capture_output=True)
    with open(os.path.join(work, 'untracked.txt'), 'w') as f:
        f.write('x\n')
    report([check('commit checkpoint note, extra segment: one object', 'git-safety', 'git commit -m x; ' + E + 'ls',
                  'allow', has='CHECKPOINT', cwd=work),
            check('commit checkpoint note, extra deny: one object', 'git-safety',
                  'git commit -m x; ' + E + 'git reset --hard', 'deny', cwd=work)])

if group == 'shapes':
    cjk = 'echo "' + '一' * (10000 if NT else 11000) + '"; ' + Q
    both = [('safety', 'rm -rf /etc'), ('git-safety', 'git reset --hard')]
    report([check('S1 11000 CJK characters: %s' % h, h, cjk + p, 'deny', released='allow') for h, p in both])
    report([check('S1 33000 CJK characters are over the cap: ask', 'git-safety',
                  'echo "' + '一' * 33000 + '"; ' + Q + 'git reset --hard', 'ask', has='NOT checked')])

    def nest(d):
        c = 'rm -rf /etc'
        for _ in range(d):
            c = "sh -c '" + c.replace("'", "'\\''") + "'"
        return Q + c

    each(lambda d: check('S2 sh -c nested %d deep' % d[0], 'safety', nest(d[0]), d[1], released=d[2]),
         [(3, 'deny', 'allow'), (4, 'ask', 'allow'), (5, 'ask', 'allow')])
    report([check('S3 a 0x01 byte: %s' % h, h, 'echo \'a"\x01\'; ' + Q + p, 'deny', released='allow')
            for h, p in both])
    report([check('S3 a 0x01 byte in double quotes', 'safety', 'echo "\x01 "; ' + Q + 'rm -rf /etc', 'deny')])

    # S4: the neighbour spellings round 1 found open.
    near = [('time -p', Q + 'time -p P'), ('coproc', Q + 'coproc P'), ('coproc group', Q + 'coproc X { P; }'),
            ('redirect with a name', Q + '{fd}>/dev/null P'), ('here-string first', Q + '<<<"a b" P'),
            ('eval --', Q + "eval -- 'P'"), ('su -c attached', Q + "su -c'P' root"),
            ('flock -c', Q + "flock /tmp/l -c 'P'"), ('sudo --user', Q + 'sudo --user root P'),
            ('find with quoted ;', Q + "find . -exec P ';'"), ('index with spaces', Q + 'A[0 + 1]="a b" P'),
            ('source /dev/stdin', E + 'source /dev/stdin <<X\nP\nX'), ('group fed by a heredoc', '( bash ) <<X\n' + E + 'P\nX'),
            ('tab after the word', Q + '\tP')]
    jobs = [(n, c.replace('P', p), h) for n, c in near for h, p in both]
    each(lambda j: check('S4 %s: %s' % (j[0], j[2]), j[2], j[1], 'deny'), jobs)

if group == 'fail':
    pid_file = os.path.join(TMP, 'pids')
    shim = os.path.join(TMP, 'shim')
    os.makedirs(shim)
    real_py = sys.executable.replace('\\', '/')
    sleep = shutil.which('sleep').replace('\\', '/')

    def script(path, text):
        with open(path, 'w', newline='\n') as f:
            f.write(text)
        os.chmod(path, 0o755)

    # Every sleep the hook starts (its timer and the hang) leaves its process id behind.
    script(os.path.join(shim, 'sleep'), '#!/bin/sh\necho "$$ $PPID $*" >> "%s"\nexec "%s" "$@"\n'
           % (pid_file.replace('\\', '/'), sleep))
    script(os.path.join(shim, 'python3'), '#!/bin/sh\ncase "${ARGS:-}" in *hang*) sleep 60;; esac\nexec "%s" "$@"\n'
           % real_py)
    wrap = os.path.join(TMP, 'wrap.sh')
    script(wrap, 'd=%s\ncommand -v cygpath >/dev/null 2>&1 && d=$(cygpath -u "$d")\nPATH="$d:$PATH"; export PATH\n'
           'exec "$BASH" "$1"\n' % ("'" + shim.replace('\\', '/') + "'"))

    hang = [('hang, released ask: same text and record', PAY + '; ' + E + 'rm -r hang', 'ask', 'ask', 'payment'),
            ('hang, released allow: asks NOT checked', 'ls; ' + E + 'rm -r hang', 'ask', 'allow', 'NOT checked')]
    for name, cmd, want, rel, has in hang:
        res = check(name, 'safety', cmd, want, has=has, released=rel, wrap=wrap, keep=True)
        if res[2]['wall'] >= 55:
            res[1].append('took %.0fs: the timer did not stop it' % res[2]['wall'])
        report([res])
    time.sleep(2)
    try:
        with open(pid_file) as f:
            started = [line.split(' ', 2) for line in f.read().splitlines()]
    except OSError:
        started = []
    pids = [s[0] for s in started]
    left = [p for p in pids if subprocess.run([bash, '-c', 'kill -0 %d' % int(p)], capture_output=True).returncode == 0]
    bad = [] if pids and not left else ['started %d, still running %r' % (len(pids), [s for s in started if s[0] in left])]
    report([('no process left after the hangs', bad, None)])
    for p in left:
        subprocess.run([bash, '-c', 'kill %d' % int(p)], capture_output=True)

    crash = {
        'safety': ('safety.sh', r'^_sf_extra_judge\(\) \{\n'),
        'git-safety': ('git-safety.sh', r'^_gs_extra_judge\(\) \{\n'),
    }
    for hook, (fname, head) in crash.items():
        for code in ('exit 7', 'kill -KILL 0'):
            if code == 'kill -KILL 0':
                code = 'echo "${_sc_none?}"'
            t = tree('crash-%s-%d' % (hook, len(code)), lambda d: change(d, fname, head, r'\g<0>  ' + code.replace('\\', '') + '\n'))
            ask = PAY + '; ' + E + 'rm -r /opt/x' if hook == 'safety' else 'git push -f origin foo; ' + E + 'git status'
            allow = 'ls; ' + E + ('rm -r /opt/data' if hook == 'safety' else 'git reset --hard')
            report([check('crash (%s), released ask stays: %s' % (code.split()[0], hook), hook, ask, 'ask', released='ask', hooks=t),
                    check('crash (%s), released allow stays: %s' % (code.split()[0], hook), hook, allow, 'allow', released='allow',
                          hooks=t)])

    # Missing helper, a helper cut short, old files next to new hooks: the released verdict.
    def cut(d):
        change(d, 'lib-cmd-extra.sh', r"\n'\n\Z", '\n')

    def old_norm(d):
        change(d, 'cmd-normalize.sh', r'^# Second reading \(hooks/lib-cmd-extra\.sh\).*', '')

    def old_deny(d):
        change(d, 'lib-deny.sh', r'^_SC_HOLD="" _SC_HELD="" _SC_HELD_D=""\n(^#[^\n]*\n)*^sc_flush_held\(\)[^\n]*\n', '')
        change(d, 'lib-deny.sh', r'^  # Only an ask waits.*?^  fi\n', '')

    for name, edit in (('helper missing', unlink), ('helper cut short', cut), ('old cmd-normalize.sh', old_norm),
                       ('old lib-deny.sh', old_deny)):
        t = tree('t-' + name.split()[-1] + name.split()[0], edit)
        report([check(name + ': released ask', 'safety', PAY + '; ' + E + 'rm -rf /etc', 'ask', hooks=t),
                check(name + ': released allow', 'safety', 'ls; ' + E + 'rm -r /opt/data', 'allow', hooks=t),
                check(name + ': released allow, git', 'git-safety', 'ls; ' + E + 'git reset --hard', 'allow', hooks=t),
                check(name + ': released deny, git', 'git-safety', 'git reset --hard', 'deny', hooks=t)])

    # A released deny never starts the second pass.
    mark = os.path.join(TMP, 'mark').replace('\\', '/')
    t = tree('mark', lambda d: change(d, 'cmd-normalize.sh', r'^sc_extra_pass\(\) \{\n', r'\g<0>  : > "$SC_MARK"\n'))
    for hook, deny, allow in (('safety', 'rm -rf /; ' + E + 'rm -r /opt/data', 'ls; ' + E + 'rm -r /opt/data'),
                              ('git-safety', 'git reset --hard; ' + E + 'git push -f origin foo',
                               'ls; ' + E + 'git reset --hard')):
        for label, cmd, want, ran in (('a released deny starts no second pass', deny, 'deny', False),
                                      ('control: a released allow starts it', allow, None, True)):
            if os.path.exists(mark):
                os.unlink(mark)
            res = run(hook, cmd, hooks=t, env={'SC_MARK': mark})
            bad = []
            if want and res['v'] != want:
                bad.append('got %s' % res['v'])
            if os.path.exists(mark) != ran:
                bad.append('second pass ran: %s' % os.path.exists(mark))
            report([('%s: %s' % (label, hook), bad, None)])

if group == 'limits':
    def shim_wrap(name, tool, body, tail=''):
        d = os.path.join(TMP, name)
        os.makedirs(d)
        with open(os.path.join(d, tool), 'w', newline='\n') as f:
            f.write(body)
        os.chmod(os.path.join(d, tool), 0o755)
        w = os.path.join(TMP, name + '.sh')
        with open(w, 'w', newline='\n') as f:
            f.write('d=%s\ncommand -v cygpath >/dev/null 2>&1 && d=$(cygpath -u "$d")\nPATH="$d:$PATH"; export PATH\n'
                    'exec "$BASH" "$1"%s\n' % ("'" + d.replace('\\', '/') + "'", tail))
        return w

    # A blast count that hangs is counted once, inside the timer: the late ask never counts again.
    slow = shim_wrap('slowfind', 'find', '#!/bin/sh\nsleep 40\n')
    if not NT:  # the check that calls find is off on Windows
        res = check('a find that sleeps 40s: asks within the limit', 'safety', 'true; ' + E + 'rm -r /usr/share', 'ask',
                    has='NOT checked', released='allow', wrap=slow, keep=True)
        if res[2]['wall'] >= 30:
            res[1].append('took %.0fs' % res[2]['wall'])
        report([res])

    # _ALLOW_HIT comes from the allow list, never from the environment.
    cap = E + 'ls; ' + ''.join("trap 'a%d'; " % i for i in range(230)) + 'echo reset'
    rows = [('over the cap', 'safety', cap), ('over the cap', 'git-safety', cap),
            ('payment', 'safety', PAY), ('model', 'safety', 'claude --model fable'),
            ('payment with an extra segment', 'safety', PAY + '; ' + E + 'ls')]

    def same(r):
        a = run(r[1], r[2])
        b = run(r[1], r[2], env={'_ALLOW_HIT': '1'})
        bad = [] if a['v'] != 'allow' else ['allowed without the variable']
        if (a['v'], a['out']) != (b['v'], b['out']):
            bad.append('with _ALLOW_HIT=1: %s %r, without: %s' % (b['v'], b['out'][-120:], a['v']))
        return '_ALLOW_HIT in the environment changes nothing: %s, %s' % (r[0], r[1]), bad, None

    each(same, rows)

    # A waiting answer that cannot be written must not end as an allow.
    closed = shim_wrap('closed', 'unused', '#!/bin/sh\n', ' >&-')
    asks = 'pkill vite' if NT else 'rm -r /opt/data'  # the outside-project check is off on Windows
    for name, hook, cmd in (('a released ask', 'safety', asks),
                            ('a released ask', 'git-safety', 'git push -f origin foo'),
                            ('a released ask with more behind it', 'safety', asks + '; ' + E + 'ls'),
                            ('an ask of the second pass', 'safety', 'ls; ' + E + 'rm -r /opt/data')):
        got = run(hook, cmd, wrap=closed)['v']
        report([('stdout closed, %s: %s exits 2' % (name, hook), [] if got == 'deny' else ['got %s' % got], None)])

    # No `sleep`: the timer fires at once, and that is "not checked", not a crash.
    nosleep = shim_wrap('nosleep', 'sleep', '#!/bin/sh\nexit 127\n')
    report([check('sleep fails at once: released allow asks', 'safety', 'ls; ' + E + 'rm -r /opt/data', 'ask',
                  released='allow', wrap=nosleep),
            check('sleep fails at once: released ask kept', 'safety', PAY + '; ' + E + 'ls', 'ask', has='payment',
                  released='ask', wrap=nosleep)])

if group == 'limits':
    # A reading that ends at once (no helper file): the timer is killed while its `sleep` may still be forking.
    log = os.path.join(TMP, 'sleeps').replace('\\', '/')
    real = shutil.which('sleep').replace('\\', '/')
    logged = shim_wrap('logsleep', 'sleep', '#!/bin/sh\necho $$ >> "%s"\nexec "%s" "$@"\n' % (log, real))
    with ThreadPoolExecutor(2) as ex:
        list(ex.map(lambda i: run('safety', 'ls; ' + E + 'ls', wrap=logged, hooks=RELEASED), range(60)))
    time.sleep(1)
    try:
        with open(log) as f:
            pids = f.read().split()
    except OSError:
        pids = []
    left = [p for p in pids if subprocess.run([bash, '-c', 'kill -0 %d' % int(p)], capture_output=True).returncode == 0]
    report([('no timer sleep left behind after 60 quick runs', [] if not left else ['%d still running' % len(left)], None)])

if group == 'limits':
    # A slow python3 (13 s, a busy machine) still leaves the second pass its time: the hooks have 30 s.
    py = shim_wrap('slowpy', 'python3', '#!/bin/sh\nsleep 13\nexec "%s" "$@"\n' % sys.executable.replace('\\', '/'))
    report([check('13s python3: a harmless command is not asked about', 'safety', 'FOO="a b" npm test && ls', 'allow',
                  released='allow', wrap=py),
            check('13s python3: the extra segment is still denied', 'git-safety', 'ls; ' + E + 'git reset --hard',
                  'deny', released='allow', wrap=py)])

shutil.rmtree(TMP, ignore_errors=True)
