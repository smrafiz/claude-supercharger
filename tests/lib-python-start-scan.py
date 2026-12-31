#!/usr/bin/env python3
"""Report python starts that would import from the current directory.

Usage: lib-python-start-scan.py <repo-root> [hooks|user]
  hooks  hooks/*.sh: an isolated `python3` function must be in scope first
         (lib-paths.sh, or lib-suppress.sh / lib-timing.sh which source it).
  user   tools/, lib/, installers and the command markdown. Also: a tools/*.py that
         starts programs must set NoDefaultCurrentDirectoryInExePath before it does.
Prints `path:line reason` per finding, nothing when clean.
"""
import ast
import glob
import os
import re
import sys

LOAD = re.compile(r"(^|[\s;])(\.|source)\s+[^;|&]*lib-(paths|suppress|timing)\.sh")
# python3, python3.11, /usr/bin/python3, "$PY" -c ... in a position where it is run, not named in prose.
PY = r"(?:(?<![\w.$/-])(?:[\w.~-]*/)*python(?:3(?:\.\d+)?)?(?:\.exe)?|\"?\$\{?\w*PY\w*\}?\"?(?=\s+-))"
START = re.compile(PY + r"(\s+(-|<|>|\d>|\"|'|\$|~|/|\\$|[\w./]+\.py\b)|\s*$)|\|\s*python3?\s*\)")
ISO = re.compile(r"python[\d.]*\s+(-\w+\s+)*-I\b")
# The function is only reached by the bare word python3.
BYPASS = re.compile(r"\b(sudo|setsid|(?:ba|z)?sh\s+-c|timeout|gtimeout|env|xargs|nohup|exec|command|nice|sc_bounded_run)\s+[^|;&#]*(?<![\w.-])python[\d.]*(\s|$)"
                    r"|/python[\d.]*(\s|$)|(?<![\w.-])python(3\.\d+)?\s|\$\{?\w*PY\w*\}?\"?\s+-")
LIB = re.compile(r"(^|[\s;])(\.|source)\s+[^;|&]*(lib/(economy|hooks|mcp|webhook)|lib-output-style)\.sh")
PROBE = re.compile(r"command -v python3?(?=[\s)])|\*'[^']*'\*")  # and case patterns: *'text'*
HEREDOC = re.compile(r"(?<!<)<<-?\s*['\"\\]?(\w+)")
# Sourced by scripts that have already loaded lib-paths. Part "user" adds lib/*.sh to these
# and reports a script that sources one that starts python (LIB) without loading it first.
HELPERS = {"cmd-normalize.sh", "lib-git-remote.sh", "lib-hash.sh", "lib-output-style.sh",
           "lib-smart-approve.sh", "lib-paths.sh"}
USER_HELPERS = {"lib/%s.sh" % n for n in ("economy", "hooks", "mcp", "utils", "webhook")}


def shell(path, rel, helper, libs=False):
    loaded, end = helper, None
    with open(path, encoding="utf-8") as fh:
        lines = fh.readlines()
        for n, line in enumerate(lines, 1):
            if end:
                end = None if line.strip() == end else end
                continue
            code = "" if line.lstrip().startswith("#") else line
            if LOAD.search(code):
                loaded = True
            if libs and not loaded and LIB.search(code):
                yield "%s:%d library that starts python3 sourced before lib-paths.sh" % (rel, n)
            probe = PROBE.sub("", code)
            # compress-memory.sh: -I cannot import compress/, and it changes to tools/ first.
            if rel == "tools/compress-memory.sh" and "python3 -m compress " in probe:
                probe = ""
            probe = ISO.sub("isolated", probe)
            if START.search(probe):
                if BYPASS.search(probe) and os.path.basename(path) != "lib-paths.sh":
                    yield "%s:%d wrapper bypasses the isolated python3 function" % (rel, n)
                elif not loaded:
                    yield "%s:%d python3 before lib-paths.sh is sourced" % (rel, n)
            m = HEREDOC.search(code)
            # `<<` in a string or in arithmetic has no terminator line: not a heredoc.
            if m and any(x.strip() == m.group(1) for x in lines[n:]):
                end = m.group(1)


def markdown(path, rel):
    fence = False
    with open(path, encoding="utf-8") as fh:
        for n, line in enumerate(fh, 1):
            if line.lstrip().startswith("```"):
                fence = not fence
            # A script file puts its own directory first, not the cwd.
            if (fence or "!`" in line) and re.search(r"python3?\s+(-(?!-)|<)|\|\s*python3?\s*$", ISO.sub("isolated", line)):
                yield "%s:%d command needs python3 -I" % (rel, n)


LAUNCH = {"subprocess": ("run", "Popen", "call", "check_call", "check_output", "getoutput", "getstatusoutput"),
          "os": ("system", "popen"),
          "asyncio": ("create_subprocess_exec", "create_subprocess_shell")}
# Tools that need no line of their own, and why.
SAFE_START = {"tools/fp-triage.py": "fp-triage.sh loads lib-paths.sh first",
              "tools/compress/compress.py": "compress-memory.sh changes to tools/ before starting it"}


def current_folder(path, rel):
    """Windows: a tool must say "not the current folder" before it starts a program."""
    with open(path, encoding="utf-8") as fh:
        tree = ast.parse(fh.read())
    want = ast.dump(ast.parse("os.environ['NoDefaultCurrentDirectoryInExePath'] = '1'").body[0])
    safe = next((s.lineno for s in tree.body if ast.dump(s) == want), None)
    mods, bare, imports, calls = {}, set(), [], []
    for x in ast.walk(tree):
        if isinstance(x, ast.Import):
            for a in x.names:
                mods[a.asname or a.name] = a.name
                if a.name == "subprocess":
                    imports.append(x.lineno)
        elif isinstance(x, ast.ImportFrom):
            bare.update(a.asname or a.name for a in x.names if a.name in LAUNCH.get(x.module, ()))
            if x.module == "subprocess":
                imports.append(x.lineno)
    for x in ast.walk(tree):
        if not isinstance(x, ast.Call):
            continue
        f = x.func
        if isinstance(f, ast.Name):
            dyn = f.id == "__import__" and x.args and getattr(x.args[0], "value", getattr(x.args[0], "s", "")) == "subprocess"
            if f.id in bare or dyn:
                calls.append(x.lineno)
        elif isinstance(f, ast.Attribute) and isinstance(f.value, ast.Name):
            if f.attr in LAUNCH.get(mods.get(f.value.id), ()):
                calls.append(x.lineno)
    early = [n for n in calls if safe is None or n < safe]
    if early or (safe is None and imports):
        yield "%s:%d program lookup may use the current folder on Windows" % (rel, min(early or imports))


def main():
    root = sys.argv[1]
    part = sys.argv[2] if len(sys.argv) > 2 else "hooks"

    def files(*pats):
        for p in pats:
            yield from sorted(glob.glob(os.path.join(root, p), recursive=True))

    if part == "hooks":
        for p in files("hooks/*.sh"):
            for x in shell(p, os.path.relpath(p, root), os.path.basename(p) in HELPERS):
                print(x)
    else:
        for p in files("tools/**/*.sh", "lib/*.sh", "install.sh", "uninstall.sh"):
            rel = os.path.relpath(p, root).replace(os.sep, "/")
            helper = rel in USER_HELPERS
            for x in shell(p, rel, helper, not helper):
                print(x)
        for p in files("tools/**/*.py"):
            rel = os.path.relpath(p, root).replace(os.sep, "/")
            if rel not in SAFE_START:
                for x in current_folder(p, rel):
                    print(x)
        for p in files("commands/*.md", "configs/commands/*.md"):
            for x in markdown(p, os.path.relpath(p, root)):
                print(x)


main()
