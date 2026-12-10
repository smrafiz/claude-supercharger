#!/usr/bin/env bash
# End to end: a tool path padded with 128k whitespace (KNOWN-ISSUES #10) must be judged like the unpadded path,
# fast, by the hooks that normalise it. Plus the decoy-symlink pre-filter in critical-infra-guard.sh: a padded,
# ~ or backslash spelling used to skip the symlink check on the RAW capture and read as "nothing there".
# SC_HOOKS_DIR overrides the hooks directory under test (a copy of master proves the rows fail before the fix).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
HOOKS="${SC_HOOKS_DIR:-$REPO_DIR/hooks}"

echo "=== padded tool paths end to end ==="

_BOUND=5
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _BOUND=20 ;; esac

rows=$(HOOKS="$HOOKS" BASHBIN="$BASH" BOUND="$_BOUND" python3 -I -c '
import json, os, shutil, subprocess, tempfile, time
HOOKS, BASH = os.environ["HOOKS"], os.environ["BASHBIN"]
bound = float(os.environ["BOUND"])
N = 131072
PAD = " " * N
root = os.path.realpath(tempfile.mkdtemp())  # no symlinked parent (macOS /var): the decoy must be the only link in the path
proj = os.path.join(root, "proj"); out = os.path.join(root, "out"); home = os.path.join(root, "home"); st = os.path.join(root, "st")
for d in (proj, out, home, st, os.path.join(home, ".ssh")):
    os.makedirs(d)
wf = os.path.join(proj, ".github", "workflows"); os.makedirs(wf)
open(os.path.join(wf, "ci.yml"), "w").write("name: x\n")
open(os.path.join(proj, "in.txt"), "w").write("x")
open(os.path.join(home, ".ssh", "id_rsa"), "w").write("not a key\n")
decoy = os.path.join(root, "decoy"); os.makedirs(decoy)
os.makedirs(os.path.join(decoy, ".github", "workflows"))
open(os.path.join(decoy, ".github", "workflows", "ci.yml"), "w").write("name: y\n")
os.symlink(os.path.join(decoy, ".github", "workflows", "ci.yml"), os.path.join(decoy, "notes.txt"))
n = [0]
def run(hook, args, tool, fp, cwd, hm=home, fix=None):
    n[0] += 1
    ti = {"file_path": fp}
    if tool == "Write": ti["content"] = "x"
    payload = json.dumps({"tool_name": tool, "cwd": cwd, "session_id": "e2e%d" % n[0], "tool_input": ti})
    if fix: payload = payload.replace(*fix)
    env = dict(os.environ, HOME=hm, SUPERCHARGER_STATE=st, LC_ALL="C")
    t0 = time.perf_counter()
    try:
        r = subprocess.run([BASH, HOOKS.replace("\\", "/") + "/" + hook] + args, input=payload.encode(), capture_output=True, timeout=120, env=env)
    except subprocess.TimeoutExpired:
        return None, "", 120.0
    return r.returncode, r.stdout.decode("utf-8", "replace"), time.perf_counter() - t0
def emit(name, ok, why, dt):
    print(name, "ok" if ok and dt < bound else ("slow:%.2f" % dt if ok else "bad:" + why))
outside = os.path.join(out, "x.txt")
# baselines: the unpadded spellings, so a padded row cannot pass by the hook being off
rc, so, dt = run("path-guard.sh", [], "Write", outside, proj); emit("PG-base", rc == 2, "rc=%s" % rc, dt)
rc, so, dt = run("path-guard.sh", [], "Write", PAD + outside, proj); emit("PG-lead", rc == 2, "rc=%s" % rc, dt)
rc, so, dt = run("path-guard.sh", [], "Write", outside + PAD, proj); emit("PG-trail", rc == 2, "rc=%s" % rc, dt)
rc, so, dt = run("path-guard.sh", [], "Write", PAD + os.path.join(proj, "in.txt") + PAD, proj); emit("PG-inside", rc == 0 and so == "", "rc=%s out=%r" % (rc, so[:40]), dt)
ci = os.path.join(proj, ".github", "workflows", "ci.yml")
rc, so, dt = run("critical-infra-guard.sh", [], "Edit", ci, proj); emit("CI-base", "\"ask\"" in so, so[:40], dt)
rc, so, dt = run("critical-infra-guard.sh", [], "Edit", PAD + ci, proj); emit("CI-lead", "\"ask\"" in so, so[:40], dt)
rc, so, dt = run("critical-infra-guard.sh", [], "Edit", ci + PAD, proj); emit("CI-trail", "\"ask\"" in so, so[:40], dt)
note = os.path.join(decoy, "notes.txt")
rc, so, dt = run("critical-infra-guard.sh", [], "Edit", note, decoy); emit("E6-base", "\"ask\"" in so, "no ask on plain decoy: " + so[:40], dt)
rc, so, dt = run("critical-infra-guard.sh", [], "Edit", "  " + note, decoy); emit("E6-lead", "\"ask\"" in so, "no ask: " + so[:40], dt)
rc, so, dt = run("critical-infra-guard.sh", [], "Edit", note + "  ", decoy); emit("E6-trail", "\"ask\"" in so, "no ask: " + so[:40], dt)
rc, so, dt = run("critical-infra-guard.sh", [], "Edit", "~/notes.txt", decoy, hm=decoy); emit("E6-tilde", "\"ask\"" in so, "no ask: " + so[:40], dt)
# decoy names whose JSON spelling carries an escape (\" \\ \t \u0001 \/): the raw capture is not the on-disk name
target = os.path.join(decoy, ".github", "workflows", "ci.yml")
for row, nm in (("E6-quote", "a\"b.txt"), ("E6-bslash", "a\\b.txt"), ("E6-tab", "a\tb.txt"), ("E6-ctl", "x\x01y")):
    try:
        os.symlink(target, os.path.join(decoy, nm))
    except OSError:
        print(row, "skip"); continue
    rc, so, dt = run("critical-infra-guard.sh", [], "Edit", os.path.join(decoy, nm), decoy); emit(row, "\"ask\"" in so, "no ask: " + so[:40], dt)
if "/notes.txt" not in json.dumps(note): print("E6-fslash skip")
else:
    rc, so, dt = run("critical-infra-guard.sh", [], "Edit", note, decoy, fix=("/notes.txt", "\\/notes.txt")); emit("E6-fslash", "\"ask\"" in so, "no ask: " + so[:40], dt)
# A Windows drive path (JSON C:\\Users\\...) must keep the no-fork fast path: exit 0, silent, and jq never runs.
import shutil as _sh
_rj = _sh.which("jq")
if _rj:
    _sd = os.path.join(root, "shim"); os.makedirs(_sd)
    _log = os.path.join(root, "jq.calls")
    open(os.path.join(_sd, "jq"), "w").write("#!/bin/sh\necho x >> \"" + _log + "\"\nexec \"" + _rj + "\" \"$@\"\n")
    os.chmod(os.path.join(_sd, "jq"), 0o755)
    _pt = json.dumps({"tool_name": "Edit", "cwd": "C:\\proj", "session_id": "e2ew", "tool_input": {"file_path": "C:\\Users\\x\\f.txt", "old_string": "a", "new_string": "b"}})
    _env = dict(os.environ, HOME=home, SUPERCHARGER_STATE=st, LC_ALL="C", PATH=_sd + os.pathsep + os.environ["PATH"])
    _r = subprocess.run([BASH, HOOKS.replace("\\", "/") + "/critical-infra-guard.sh"], input=_pt.encode(), capture_output=True, timeout=120, env=_env)
    emit("W-nofork", _r.returncode == 0 and _r.stdout == b"" and not os.path.exists(_log), "rc=%s out=%r jq-called=%s" % (_r.returncode, _r.stdout[:40], os.path.exists(_log)), 0)
else:
    print("W-nofork skip")
rc, so, dt = run("scope-guard.sh", ["check"], "Edit", PAD + os.path.join(proj, "in.txt") + PAD, proj); emit("SG-check", rc == 0, "rc=%s" % rc, dt)
key = os.path.join(home, ".ssh", "id_rsa")
rc, so, dt = run("env-file-guard.sh", [], "Read", key, proj); emit("EF-base", rc == 2, "rc=%s" % rc, dt)
rc, so, dt = run("env-file-guard.sh", [], "Read", key + PAD, proj); emit("EF-trail", rc == 2 and "\"deny\"" in so, "rc=%s out=%r" % (rc, so[:40]), dt)
shutil.rmtree(root, ignore_errors=True)
' 2>&1)

_row() { # row, description
  begin_test "$1 $2"
  got=$(printf '%s\n' "$rows" | sed -n "s/^$1 //p")
  if [ "$got" = ok ]; then pass; elif [ "$got" = skip ]; then echo "    (skipped: this filesystem or platform cannot build the case; not exercised)"; pass; else fail "got: ${got:-<no row>} | $(printf '%s' "$rows" | tail -c 300)"; fi
}
_row PG-base 'path-guard: Write outside the project denied (baseline)'
_row PG-lead 'path-guard: 128k leading pad, outside the project: deny rc 2, under bound'
_row PG-trail 'path-guard: 128k trailing pad, outside the project: deny rc 2, under bound'
_row PG-inside 'path-guard: padded both ends, inside the project: allow, no output'
_row CI-base 'critical-infra-guard: workflow edit asks (baseline)'
_row CI-lead 'critical-infra-guard: 128k leading pad on a workflow edit still asks, under bound'
_row CI-trail 'critical-infra-guard: 128k trailing pad on a workflow edit still asks, under bound'
_row E6-base 'E-6 decoy symlink: plain spelling asks (baseline)'
_row E6-lead 'E-6 decoy symlink: leading-space spelling asks'
_row E6-trail 'E-6 decoy symlink: trailing-space spelling asks'
_row E6-tilde 'E-6 decoy symlink: ~ spelling (temporary HOME) asks'
_row E6-quote 'E-6 decoy symlink: name with a double quote (JSON \") asks'
_row E6-bslash 'E-6 decoy symlink: name with a backslash (JSON \\) asks'
_row E6-tab 'E-6 decoy symlink: name with a tab (JSON \t mid-name) asks'
_row E6-ctl 'E-6 decoy symlink: name with a control char (JSON \u0001 mid-name) asks'
_row E6-fslash 'E-6 decoy symlink: mid-path JSON \/ spelling asks'
_row W-nofork 'critical-infra-guard: a Windows drive path keeps the no-fork path (exit 0, silent, jq never called)'
_row SG-check 'scope-guard check: padded path exits 0 under bound'
_row EF-base 'env-file-guard: Read of the credential file denied (baseline)'
_row EF-trail 'env-file-guard: 128k trailing pad on the credential path: rc 2 and a deny, under bound'

report
