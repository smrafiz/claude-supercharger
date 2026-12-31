#!/usr/bin/env python3
"""Verdict rows for the add-only second reading (hooks/lib-cmd-extra.sh).

usage: lib-split-rows.py REPO_DIR BASH hook[,hook..] < rows
stdin is Python: it sets ROWS = [(id, command, want), ..]. `want` is one verdict for every
hook named, or a dict {hook: verdict}. Prints one line per run: got TAB want TAB hook TAB id.
SPLIT_WRAP: a script that changes PATH and execs the hook (no python, a broken awk).
SPLIT_HOOKS: another hooks folder (lib file removed).
SPLIT_CWD: the working directory of the payload and the hook.
"""
import json
import os
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

repo, bash, hooks = sys.argv[1], sys.argv[2], sys.argv[3].split(',')
ns = {}
exec(sys.stdin.buffer.read().decode('utf-8'), ns)
# Forward slashes: a hook finds its own folder with ${BASH_SOURCE%/*}, and os.path.join gives backslashes on Windows.
hookdir = (os.environ.get('SPLIT_HOOKS') or os.path.join(repo, 'hooks')).replace('\\', '/')
wrap = os.environ.get('SPLIT_WRAP')


def verdict(hook, cmd):
    with tempfile.TemporaryDirectory() as st:
        st = st.replace('\\', '/')
        cwd = os.environ.get('SPLIT_CWD') or st
        payload = json.dumps({"hook_event_name": "PreToolUse", "session_id": "split", "cwd": cwd,
                              "tool_name": "Bash", "tool_input": {"command": cmd}})
        env = dict(os.environ, HOME=st, SUPERCHARGER_STATE=st, SUPERCHARGER_NO_DEDUP='1',
                   SUPERCHARGER_STDIN_TIMEOUT_S='60')
        path = hookdir + '/' + hook + '.sh'
        argv = [bash, wrap, path] if wrap else [bash, path]
        try:
            r = subprocess.run(argv, input=payload.encode(), capture_output=True, env=env, cwd=cwd, timeout=240)
        except subprocess.TimeoutExpired:
            return 'timeout'
        out = r.stdout.replace(b'": "', b'":"')
        if r.returncode == 2 or b'"permissionDecision":"deny"' in out:
            got = 'deny'
        elif b'"permissionDecision":"ask"' in out:
            got = 'ask'
        else:
            got = 'allow'
        return got if r.returncode in (0, 2) else got + '/rc%d' % r.returncode


jobs = [(rid, cmd, want[h] if isinstance(want, dict) else want, h)
        for h in hooks for rid, cmd, want in ns['ROWS']]
with ThreadPoolExecutor(2) as ex:
    for rid, got, want, hook in ex.map(lambda j: (j[0], verdict(j[3], j[1]), j[2], j[3]), jobs):
        sys.stdout.write('%s\t%s\t%s\t%s\n' % (got, want, hook, rid))
