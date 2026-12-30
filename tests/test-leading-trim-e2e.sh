#!/usr/bin/env bash
# End to end (KNOWN-ISSUES #10, E2): a Bash command padded with 128k whitespace must be judged like the unpadded
# one, fast, by the hooks that normalise it. The old leading-trim idiom was quadratic, so a padded command outran
# the 15 s hook timeout and the harness ran it unchecked. Each row: the unpadded baseline first (the expected
# verdict), then the same command at N/10 (the timing reference) and at N under max(3000 ms, 12 x the small run).
# SC_HOOKS_DIR overrides the hooks directory under test (a copy of master proves the rows fail before the fix).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
HOOKS="${SC_HOOKS_DIR:-$REPO_DIR/hooks}"

echo "=== padded Bash commands end to end ==="

_FLOOR_MS=3000
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _FLOOR_MS=60000 ;; esac
_UTF=$(locale -a 2>/dev/null | grep -i -m1 'utf-\{0,1\}8')

rows=$(HOOKS="$HOOKS" BASHBIN="$BASH" FLOOR_MS="$_FLOOR_MS" UTF="${_UTF:-C}" python3 -I -c '
import json, os, shutil, subprocess, tempfile, time
HOOKS, BASH = os.environ["HOOKS"], os.environ["BASHBIN"]
floor = float(os.environ["FLOOR_MS"])
UTF = os.environ["UTF"]
N = 131072
root = os.path.realpath(tempfile.mkdtemp())
proj = os.path.join(root, "proj"); home = os.path.join(root, "home"); st = os.path.join(root, "st")
for d in (proj, home, st):
    os.makedirs(d)
open(os.path.join(proj, "m.sql"), "w").write("DROP TABLE users;\n")
n = [0]
import signal
def pgrun(args, data, env, to, cwd):
    # subprocess.run(timeout=) kills only the direct child; a hook that outlives it holds the pipe and the harness hangs. Kill the whole group.
    if os.name == "nt":
        return subprocess.run(args, input=data, capture_output=True, timeout=to, env=env, cwd=cwd)
    p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, cwd=cwd, start_new_session=True)
    try:
        o, e = p.communicate(data, timeout=to)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL); p.communicate()
        raise
    return subprocess.CompletedProcess(args, p.returncode, o, e)
def run(hook, cmd, lc, extra=None):
    n[0] += 1
    payload = json.dumps({"tool_name": "Bash", "cwd": proj, "session_id": "e2e%d" % n[0], "tool_input": {"command": cmd}})
    env = dict(os.environ, HOME=home, SUPERCHARGER_STATE=st, LC_ALL=lc)
    env.update(extra or {})
    t0 = time.perf_counter()
    try:
        r = pgrun([BASH, HOOKS.replace("\\", "/") + "/" + hook], payload.encode(), env, 120, proj)
    except subprocess.TimeoutExpired:
        return "timeout", 120000.0
    so = r.stdout.decode("utf-8", "replace")
    if "too large" in so: v = "toolarge"
    elif r.returncode == 2 or "\"deny\"" in so: v = "deny"
    elif "\"ask\"" in so: v = "ask"
    elif "\"allow\"" in so: v = "approve"
    else: v = "pass"
    return v, (time.perf_counter() - t0) * 1000
def row(name, hook, lc, pre, post, base_want, extra=None, want=None, n_pad=N, pad=" ", tries=3):
    # base_want: verdicts the unpadded baseline may have (a baseline that passes would test nothing)
    base_cmd = pre + post
    bv, _ = run(hook, base_cmd, lc, extra)
    if bv not in base_want:
        print(name, "bad:baseline verdict %s, want one of %s" % (bv, sorted(base_want))); return
    want = want or bv
    # A slow run (never a wrong verdict) is measured again, small and full, against the same bound. A load spike
    # on a CI runner passes on a later try; a superlinear hook is slow on every one.
    for _ in range(tries):
        sv, st_ms = run(hook, pre + pad * (n_pad // 10 // len(pad)) + post, lc, extra)
        limit = max(floor, 12 * st_ms)
        v, ms = run(hook, pre + pad * (n_pad // len(pad)) + post, lc, extra)
        if v != want or ms <= limit: break
    if v != want: print(name, "bad:verdict %s want %s (%.0f ms)" % (v, want, ms))
    elif ms > limit: print(name, "slow:%.0f ms, limit %.0f (small %.0f)" % (ms, limit, st_ms))
    else: print(name, "ok")
BIG = {"SUPERCHARGER_GUARD_MAX_WORK": "10000000"}
row("E-G1", "git-safety.sh", "C", "", "git push --force origin main", {"deny"})
row("E-SA1", "smart-approve.sh", UTF, "", "ls", {"approve"})
row("E-SA2", "smart-approve.sh", UTF, "(", "ls)", {"approve"})
# 40000, not N: larger input to this gate is covered in test-human-approval-gate. At 40000 a single reverted site stays
# under 3 s, so this row guards the verdict and the sum of sites (the whole old tree), not any one site.
row("E-HG1", "human-approval-gate.sh", UTF, "kubectl -n", "prod delete namespace x", {"ask", "deny"}, n_pad=40000)
row("E-CC1", "cloud-cli-destructive-guard.sh", UTF, "kubectl -n", "prod delete namespace x", {"ask", "deny"})
# E-D1 is a behaviour row, not pinned to safety.sh:1375: normalize_cmd collapses the run before that grep, so the site is cold.
row("E-D1", "safety.sh", UTF, "psql -f", "m.sql", {"ask"}, dict(BIG, SUPERCHARGER_DETECT_BUDGET_S="0"))
row("E-S1", "safety.sh", "C", "", "rm -rf ~/", {"deny", "ask"}, BIG)
# per site in the git-safety chain (S1, M1): pad at the site, rest of the command after it. G423 is the wrapper-word strip
# (a 128k literal prefix pattern was quadratic), G425 the per-option trim after a dropped value, GT tab-separated -C values repeated
# (a missed ${v# } on a long rest was quadratic). Labels are cmd-normalize.sh line numbers at the time of writing.
GIT = "git push --force origin main"
for _n, _pre, _post in (("G296", "(", GIT + ")"), ("G365", "chroot", "/srv " + GIT), ("G367", "chroot -u", "bob /srv " + GIT),
        ("G379", "runuser", "-u bob " + GIT), ("G383", "runuser -u", "bob " + GIT), ("G423", "nice", GIT),
        ("G425", "nice -n 5", GIT), ("G435", "script -c", "\"" + GIT + "\" /dev/null"), ("G444", "xargs -a", "f " + GIT),
        ("G474", "nice -n", "5 " + GIT), ("G519", "git", "push --force origin main"), ("G524", "git -C", "/r push --force origin main"),
        ("G632", "", GIT), ("GT", "git -C\t/r" + "\t-C\t/r" * 39 + " push --force origin main \"", "\"")):
    row(_n, "git-safety.sh", UTF, _pre + " " if _pre else "", _post, {"deny"})
# R2: per-option walk with two-space gaps. A gap of 2+ chars skipped the one-char arm and paid the helper string copy per
# option: 2.4x the old walk, past the 15 s timeout at 45 KB. Reference: the old-idiom walk over the same string in the same
# Bash (C locale); the hook must stay within max(floor, 1.5 x walk). Measured macOS bash 3.2 at K=4500: walk ~2.9 s,
# old tree ~1.0x the walk, E2+M1 ~2.4x, fixed ~0.75x.
WALK = ("IFS= read -r -d \"\" s; c=${s#nice}; while :; do c=\"${c#\"${c%%[![:space:]]*}\"}\"; case \"$c\" in -*) t=\"${c%%[[:space:]]*}\"; "
        "c=\"${c#\"$t\"}\"; c=\"${c#\"${c%%[![:space:]]*}\"}\"; t=\"${c%%[[:space:]]*}\"; c=\"${c#\"$t\"}\" ;; *) break ;; esac; done; printf %s \"$c\"")
_cmd = "nice  " + "-n  5  " * 4500 + GIT
t0 = time.perf_counter()
_w = subprocess.run([BASH, "-c", WALK], input=(_cmd + "\0").encode(), capture_output=True, timeout=120, env=dict(os.environ, LC_ALL="C"))
wms = (time.perf_counter() - t0) * 1000
v, ms = run("git-safety.sh", _cmd, UTF)
lim = max(floor, 1.5 * wms)
if _w.stdout.decode() != GIT: print("G2SP", "bad:walk %r" % _w.stdout[:40])
elif v != "deny": print("G2SP", "bad:verdict %s (%.0f ms)" % (v, ms))
elif ms > lim: print("G2SP", "slow:%.0f ms, limit %.0f (old walk %.0f)" % (ms, lim, wms))
else: print("G2SP", "ok")
# R3: gaps of 1024 chars sent every option to the helper (a string copy per option): 1.9x the old walk, past the 15 s
# timeout at 555 KB. Same reference walk; measured macOS bash 3.2 at K=150 (309 KB): walk ~2.6 s, old tree 3.2 s,
# helper-per-option 6.2 s (fails), fixed 1.9 s.
_g = " " * 1024
_cmd = "nice" + _g + ("-n" + _g + "5" + _g) * 150 + GIT
t0 = time.perf_counter()
_w = subprocess.run([BASH, "-c", WALK], input=(_cmd + "\0").encode(), capture_output=True, timeout=120, env=dict(os.environ, LC_ALL="C"))
wms = (time.perf_counter() - t0) * 1000
v, ms = run("git-safety.sh", _cmd, UTF)
lim = max(floor, 1.5 * wms)
if _w.stdout.decode() != GIT: print("G1K", "bad:walk %r" % _w.stdout[:40])
elif v != "deny": print("G1K", "bad:verdict %s (%.0f ms)" % (v, ms))
elif ms > lim: print("G1K", "slow:%.0f ms, limit %.0f (old walk %.0f)" % (ms, lim, wms))
else: print("G1K", "ok")
# the default work cap must still turn a padded command into a "too large" ask, quickly
sv, st_ms = run("safety.sh", " " * (N // 10) + "ls", "C")
v, ms = run("safety.sh", " " * N + "ls", "C")
print("E-CAP", "ok" if v == "toolarge" and ms <= max(floor, 12 * st_ms) else "bad:%s %.0f ms (small %.0f)" % (v, ms, st_ms))
# G-PF: the three unanchored regexes in git-safety.sh (core.hooksPath, include.path, alias.) took ~9 s each on a 128k space run in
# a glibc UTF-8 locale on AWS runners (27 s, past the 15 s timeout). A glob prefilter keeps them from evaluating when their literal is
# absent. Platform-independent proof: the xtrace of the G435 payload must show no `=~` against any of the three patterns.
import re
_pf_cmd = "script -c " + " " * N + "\"" + GIT + "\" /dev/null"
_pf_env = dict(os.environ, HOME=home, SUPERCHARGER_STATE=st, LC_ALL=UTF, PS4="+ ")
_pf = subprocess.run([BASH, "-x", HOOKS.replace("\\", "/") + "/git-safety.sh"], input=json.dumps({"tool_name": "Bash", "cwd": proj, "session_id": "e2epf", "tool_input": {"command": _pf_cmd}}).encode(), capture_output=True, timeout=120, env=_pf_env, cwd=proj)
_pf_err = _pf.stderr.decode("utf-8", "replace")
_pf_hits = [m for m in (".hookspath[=", "include(if", "?alias") if any("=~" in l and m in l for l in _pf_err.splitlines())]
_pf_ok = ("deny" in _pf.stdout.decode("utf-8", "replace") or _pf.returncode == 2) and all(g_ in _pf_err for g_ in ("== *hookspath*", "== *.path=*", "== *alias.*"))
print("G-PF", "ok" if not _pf_hits and _pf_ok else "bad:regex evaluated %s, verdict rc=%d" % (_pf_hits, _pf.returncode))
# literal present, normal size: each guard still fires through the prefilter
_lit = [("hooksPath", "git -c core.hooksPath=/x commit", "deny"), ("include.path", "git -c include.path=/x status", "ask"), ("alias", "git -c alias.x=!rm status", "ask")]
_bad = [n_ for n_, c_, w_ in _lit if run("git-safety.sh", c_, UTF)[0] != w_]
print("G-PF-LIT", "ok" if not _bad else "bad:" + ",".join(_bad))
# whitespace collapse before the -c / alias regexes: a padded command that CARRIES the literals ran them on a ~131k operand (9 s each
# on AWS in UTF-8). Proof is the xtrace: every =~ line at the top level of git-safety.sh stays short and the three regexes still ran.
_XPS4 = "+${LINENO}:${FUNCNAME[0]:-main}: "
def _xt(cmd, sid, **env):
    e_ = dict(os.environ, HOME=home, SUPERCHARGER_STATE=st, LC_ALL=UTF, PS4=_XPS4, **env)
    hk_ = e_.pop("HOOK_", "git-safety.sh")
    r_ = pgrun([BASH, "-x", HOOKS.replace("\\", "/") + "/" + hk_], json.dumps({"tool_name": "Bash", "cwd": proj, "session_id": sid, "tool_input": {"command": cmd}}).encode(), e_, 120, proj)
    return r_, r_.stderr.decode("utf-8", "replace").splitlines()
def _main_rx(lines):
    # The segment rules of git-safety.sh live in _gs_judge (its exit trap runs them a second time): same lines, same limit.
    return [l for l in lines if re.match(r"^\++\d+:(?:main|_gs_judge): ", l) and " =~ " in l]
def _rxlen(name, cmd, need=(".hookspath[=", "include(if", "?alias")):
    r_, ls_ = _xt(cmd, "e2e" + name)
    mr = _main_rx(ls_)
    denied = r_.returncode == 2 or "deny" in r_.stdout.decode("utf-8", "replace")
    longest = max([len(l) for l in mr] or [0])
    miss = [m for m in need if not any(m in l for l in mr)]
    if not denied: print(name, "bad:not denied rc=%d" % r_.returncode)
    elif longest > 4096: print(name, "bad:main =~ line of %d chars" % longest)
    elif miss: print(name, "bad:regex never ran on the short copy: %s" % miss)
    else: print(name, "ok")
_LIT = " hookspath .path= alias."
_rxlen("G-RXLEN", "script -c " + " " * N + "\"" + GIT + "\" /dev/null" + _LIT)
_rxlen("G-RXLEN-C", "git -C " + " " * N + "/r push --force origin main" + _LIT)
_rxlen("G-RXLEN-T", "git -C" + "\t" * N + "/r push --force origin main" + _LIT)
# each collapse-gate literal alone: deleting either half of the `*hookspath* || *.path=*` gate must fail one of these
_rxlen("G-RXLEN-IP", "git -C " + " " * N + "/r push --force origin main" + " .path=", ("include(if",))
_rxlen("G-RXLEN-HP", "git -C " + " " * N + "/r push --force origin main" + " hookspath", (".hookspath[=",))
# G-NOFORK: a long git segment with none of the literals the regexes need must not fork the collapse (tr -s), and still passes.
_nf_r, _nf = _xt("git commit -m " + "ab " * 1700, "e2enofork")
_nf_tr = [l for l in _nf if "tr -s" in l]
_nf_pass = _nf_r.returncode == 0 and "deny" not in _nf_r.stdout.decode("utf-8", "replace") and "\"ask\"" not in _nf_r.stdout.decode("utf-8", "replace")
print("G-NOFORK", "ok" if not _nf_tr and _nf_pass else "bad:tr -s lines %d, pass=%s rc=%d" % (len(_nf_tr), _nf_pass, _nf_r.returncode))
row("G-HP", "git-safety.sh", UTF, "git -c ", "core.hooksPath=/x commit", {"deny"})
row("G-HP2", "git-safety.sh", UTF, "git ", "-c core.hooksPath=/x commit", {"deny"})
row("G-IP", "git-safety.sh", UTF, "git -c ", "include.path=/x status", {"ask"})
row("G-IIF", "git-safety.sh", UTF, "git -c ", "includeIf.gitdir:/r/.path=/x status", {"ask"})
row("G-AL", "git-safety.sh", UTF, "git -c ", "alias.x=!rm status", {"ask"})
row("G-ALG", "git-safety.sh", UTF, "", "git -calias.x=y status", {"ask"})
row("G-CE", "git-safety.sh", UTF, "git --config-env ", "alias.x=V status", {"ask"})
row("G-CFG", "git-safety.sh", UTF, "git config ", "core.hooksPath /x", {"deny"})
row("G-CFGGET", "git-safety.sh", UTF, "git config --get ", "core.hooksPath", {"pass"})
# G-HD: the heredoc-head finder in normalize_cmd (cmd-normalize.sh:627) ran its unanchored regex on the padded string; the `<<` and
# newline globs must run first, and the regex line must not appear for a command with neither.
_hd_r, _hd = _xt("script -c " + " " * N + "\"" + GIT + "\" /dev/null", "e2ehd")
# Line-independent: the regex is found by its text, not its line number. A command that really holds a heredoc must still reach it.
_hd_txt = "\n".join(_hd).replace("\\", "")
_hd_rx = "=~ (^|[^<])<<-?" in _hd_txt
_hd_gl = any(re.match(r"^\++\d+:normalize_cmd: ", l) and "== *<<*" in l.replace("\\", "").replace("\x27", "") for l in _hd)
_hi_r, _hi = _xt("git commit -F - <<EOF\nmsg\nEOF", "e2ehdi")
_hd_inst = "=~ (^|[^<])<<-?" in "\n".join(_hi).replace("\\", "")
print("G-HD", "ok" if not _hd_rx and _hd_gl and _hd_inst else "bad:rx=%s glob=%s inst=%s" % (_hd_rx, _hd_gl, _hd_inst))
# Tabs and quote-stripped space runs (squeezed once per segment, git-safety.sh): timing rows (verdict + bound), then xtrace rows.
T = "\t"
row("G-TPF", "git-safety.sh", UTF, "git push", " --force origin main", {"deny"}, pad=T)
row("G-TPP", "git-safety.sh", UTF, "git push", " origin feat", {"pass"}, pad=T)
row("G-TCL", "git-safety.sh", UTF, "git clean", " -fd", {"deny", "ask"}, pad=T)
row("G-TCO", "git-safety.sh", UTF, "git checkout", " -- .", {"deny", "ask"}, pad=T)
row("G-TAL", "git-safety.sh", UTF, "git config alias.x", " \x27!sh\x27", {"ask"}, pad=T)
row("G-TALM", "git-safety.sh", UTF, "git config user.name", " pushed", {"pass"}, pad=T)
row("G-SQNV", "git-safety.sh", UTF, "git commit ", "--no-verify -m x", {"deny"}, pad="\x27\x27 ")
row("G-SQN", "git-safety.sh", UTF, "git commit -m \x27\x27 ", "-n", {"deny"}, pad="\x27\x27 ")
row("G-SQPNV", "git-safety.sh", UTF, "git push ", "origin x --no-verify", {"deny"}, pad="\x27\x27 ")
row("G-SQP", "git-safety.sh", UTF, "git commit ", "-m x", {"pass"}, pad="\x27\x27 ")
row("G-TABGIT", "git-safety.sh", UTF, "git\tpush --force origin main", "", {"deny"}, n_pad=0)
row("G-TABGIT-L", "git-safety.sh", UTF, "git\tpush --force origin main", "", {"deny"}, n_pad=2000, pad=T)
row("G-WORDS", "git-safety.sh", UTF, "git push ", "origin feat", {"pass"}, pad="a ")
# xtrace rows: no main-level =~ line over 4096 chars except the anchored ^git / ^gh checks (line 532 runs on the whole $CMD).
def _main_rx_u(lines):
    return [l for l in lines if re.match(r"^\++\d+:main: ", l) and " =~ " in l and "=~ ^git" not in l and "=~ ^gh" not in l]
def _rxu(name, cmd, want, no_tr=False, no_alias_rx=False):
    r_, ls_ = _xt(cmd, "e2e" + name)
    o_ = r_.stdout.decode("utf-8", "replace")
    v_ = "deny" if (r_.returncode == 2 or "\"deny\"" in o_) else "ask" if "\"ask\"" in o_ else "pass"
    mr = _main_rx_u(ls_)
    longest = max([len(l) for l in mr] or [0])
    trs = [l for l in ls_ if "tr -s" in l]
    alr = [l for l in mr if "alias" in l]
    if v_ != want: print(name, "bad:verdict %s want %s" % (v_, want))
    elif longest > 4096: print(name, "bad:main =~ line of %d chars" % longest)
    elif no_tr and trs: print(name, "bad:%d tr -s lines" % len(trs))
    elif no_alias_rx and alr: print(name, "bad:alias regex evaluated %d" % len(alr))
    else: print(name, "ok")
_rxu("G-TPF-X", "git push" + T * N + " --force origin main", "deny")
_rxu("G-TPP-X", "git push" + T * N + " origin feat", "pass")
_rxu("G-TCL-X", "git clean" + T * N + " -fd", "deny")
_rxu("G-TCO-X", "git checkout" + T * N + " -- .", run("git-safety.sh", "git checkout -- .", UTF)[0])
_rxu("G-TAL-X", "git config alias.x" + T * N + "\x27!sh\x27", "ask")
_rxu("G-TALM-X", "git config user.name" + T * N + " pushed", "pass", no_alias_rx=True)
_rxu("G-SQNV-X", "git commit " + "\x27\x27 " * 43690 + "--no-verify -m x", "deny")
_rxu("G-SQPNV-X", "git push " + "\x27\x27 " * 43690 + "origin x --no-verify", "deny")
_rxu("G-SQP-X", "git commit " + "\x27\x27 " * 43690 + "-m x", "pass", no_tr=True)
def _badcap(name, cap):
    r_, ls_ = _xt("git push" + T * 2000 + " --force origin main", "e2e" + name, SUPERCHARGER_COLLAPSE_FORK_BYTES=cap)
    o_ = r_.stdout.decode("utf-8", "replace")
    den = r_.returncode == 2 or "\"deny\"" in o_
    trs = [l for l in ls_ if "tr -s" in l]
    loops = [l for l in ls_ if re.match(r"^\++\d+:main: ", l) and "== *\\ \\ *" in l]
    print(name, "ok" if den and trs and not loops else "bad:deny=%s tr-s=%d while-tests=%d" % (den, len(trs), len(loops)))
_badcap("G-CAP-ABC", "abc")
_badcap("G-CAP-OVF", "99999999999999999999")
_rxu("G-NOFORK-T", "git commit\t-m x", "pass", no_tr=True)
# short literal rows: the verdicts must not move with the squeeze
_short = [("git commit -m x --no-verify", "deny"), ("git commit -anm x", "deny"), ("git commit -m x -n", "deny"),
    ("git commit -m x\t-n", "deny"), ("git commit -m x\r-n", "deny"), ("git commit -m x \x27--no-verify\x27", "deny"),
    ("git push origin x --no-verify", "deny"), ("git commit -m x \\\n--no-verify", "deny"), ("git push --no-veri origin x", "deny"),
    ("git commit -m \"doc --no-verify\"", "pass"), ("git commit -m \x27-n\x27", "pass"), ("git push -n origin x", "pass"),
    ("git config alias.p \x27push -f\x27", "ask"), ("git config alias.lg log", "pass")]
_sbad = ["%r=%s" % (c_, run("git-safety.sh", c_, UTF)[0]) for c_, w_ in _short if run("git-safety.sh", c_, UTF)[0] != w_]
print("G-SHORT", "ok" if not _sbad else "bad:" + "; ".join(_sbad))
# Tab-separated and space-padded git option abbreviations (normalize_cmd): timing rows, then deterministic xtrace twins (a fast
# machine can pass a timing row on the old code, the xtrace rows cannot). Above the fork cap the expansions must run as one
# `sed` (not a bash loop per option) and a tab run must become spaces with one `tr`.
row("G-ABT", "git-safety.sh", UTF, "git commit", "\t--no-veri -m x", {"deny"}, pad=T)
row("G-ABS", "git-safety.sh", UTF, "git commit -m x", " --no-ver", {"deny"})
row("G-CAPABC-E", "safety.sh", UTF, "git push a", "b", {"pass"}, dict(BIG, SUPERCHARGER_COLLAPSE_FORK_BYTES="abc"))
def _abx(name, hook, cmd, want, need, forbid=(), **env):
    r_, ls_ = _xt(cmd, "e2e" + name, HOOK_=hook, **env)
    o_ = r_.stdout.decode("utf-8", "replace")
    v_ = "deny" if (r_.returncode == 2 or "\"deny\"" in o_) else "ask" if "\"ask\"" in o_ else "pass"
    miss = [m for m in need if not any(m in l for l in ls_)]
    bad_ = [m for m in forbid if any(m in l for l in ls_)]
    if v_ != want: print(name, "bad:verdict %s want %s" % (v_, want))
    elif miss: print(name, "bad:xtrace never showed %s" % miss)
    elif bad_: print(name, "bad:xtrace showed %s" % bad_)
    else: print(name, "ok")
_abx("G-ABT-X", "git-safety.sh", "git commit" + T * N + "--no-veri -m x", "deny", ("tr \x27\\t\x27 \x27 \x27",))
_abx("G-ABS-X", "git-safety.sh", "git commit -m x" + " " * N + " --no-ver", "deny", ("sed -e",))
# normalize_cmd sourced and called directly (the hooks run it in a substitution that discards its xtrace): a non-numeric cap
# must fall back to 1024, so 2000 spaces take the tr -s arm and never the bash squeeze loop.
_cx = subprocess.run([BASH, "-x", "-c", ". \"$1/cmd-normalize.sh\"; normalize_cmd \"$2\" >/dev/null", "_", HOOKS.replace("\\", "/"), "git push a" + " " * 2000 + "b"],
    capture_output=True, timeout=120, env=dict(os.environ, LC_ALL=UTF, PS4=_XPS4, SUPERCHARGER_COLLAPSE_FORK_BYTES="abc"))
_cxl = _cx.stderr.decode("utf-8", "replace").splitlines()
_cx_tr = [l for l in _cxl if "tr -s" in l]
_cx_lp = [l for l in _cxl if "== *\\ \\ *" in l]
print("G-CAPABC-X", "ok" if _cx_tr and not _cx_lp else "bad:tr -s lines %d, squeeze-loop tests %d" % (len(_cx_tr), len(_cx_lp)))
shutil.rmtree(root, ignore_errors=True)
' 2>&1)

_row() { # row, description
  begin_test "$1 $2"
  got=$(printf '%s\n' "$rows" | sed -n "s/^$1 //p")
  if [ "$got" = ok ]; then pass; else fail "got: ${got:-<no row>} | $(printf '%s' "$rows" | tail -c 300)"; fi
}
_row E-G1 'git-safety (C): 128k pad before git push --force denies like the bare command, under bound'
_row E-SA1 'smart-approve (UTF-8): 128k pad before ls is approved like ls, under bound'
_row E-SA2 'smart-approve (UTF-8): ( + 128k pad + ls) is approved like (ls), under bound'
_row E-HG1 'human-approval-gate (UTF-8): kubectl -n + 40k pad + prod delete namespace x denied like the bare form, under bound'
_row E-CC1 'cloud-cli-destructive-guard (UTF-8): kubectl -n + 128k pad + prod delete namespace x judged like the bare form, under bound'
_row E-D1 'safety (UTF-8, raised cap): psql -f + 128k pad + m.sql asks about the destructive file, under bound'
_row E-S1 'safety (C, raised cap): 128k pad before a recursive delete of ~/ judged like the bare command, under bound'
_row G296 'git-safety (UTF-8): ( + 128k pad + git push --force origin main) denies, under bound'
_row G365 'git-safety (UTF-8): chroot + 128k pad + /srv git push --force denies, under bound'
_row G367 'git-safety (UTF-8): chroot -u + 128k pad + bob /srv git push --force denies, under bound'
_row G379 'git-safety (UTF-8): runuser + 128k pad + -u bob git push --force denies, under bound'
_row G383 'git-safety (UTF-8): runuser -u + 128k pad + bob git push --force denies, under bound'
_row G423 'git-safety (UTF-8): nice + 128k pad + git push --force denies, under bound'
_row G425 'git-safety (UTF-8): nice -n 5 + 128k pad + git push --force denies, under bound'
_row G435 'git-safety (UTF-8): script -c + 128k pad + quoted git push --force denies, under bound'
_row G444 'git-safety (UTF-8): xargs -a + 128k pad + f git push --force denies, under bound'
_row G474 'git-safety (UTF-8): nice -n + 128k pad + 5 git push --force denies, under bound'
_row G519 'git-safety (UTF-8): git + 128k pad + push --force denies, under bound'
_row G524 'git-safety (UTF-8): git -C + 128k pad + /r push --force denies, under bound'
_row G632 'git-safety (UTF-8): 128k pad + git push --force denies, under bound'
_row GT 'git-safety (UTF-8): git -C<tab>/r + 39 x <tab>-C<tab>/r + push --force + quoted 128k pad denies, under bound'
_row G2SP 'git-safety (UTF-8): nice + (-n 5) x 4500 with two-space gaps + git push --force denies within 1.5x the old-idiom walk'
_row G1K 'git-safety (UTF-8): nice + (-n 5) x 150 with 1024-space gaps + git push --force denies within 1.5x the old-idiom walk'
_row G-PF 'git-safety (UTF-8, xtrace): script -c + 128k pad evaluates none of the core.hooksPath / include.path / alias. regexes and still denies'
_row G-PF-LIT 'git-safety: -c core.hooksPath denies, -c include.path asks, -c alias.x asks (literal present, normal size)'
_row G-RXLEN 'git-safety (UTF-8, xtrace): script -c + 128k pad + literals: every top-level =~ line <= 4096 chars, the three regexes ran, denies'
_row G-RXLEN-C 'git-safety (UTF-8, xtrace): git -C + 128k pad + literals: every top-level =~ line <= 4096 chars, denies'
_row G-RXLEN-T 'git-safety (UTF-8, xtrace): git -C + 128k tabs + literals: every top-level =~ line <= 4096 chars, denies'
_row G-RXLEN-IP 'git-safety (UTF-8, xtrace): git -C + 128k pad + only .path=: every top-level =~ line <= 4096 chars, include.path regex ran, denies'
_row G-RXLEN-HP 'git-safety (UTF-8, xtrace): git -C + 128k pad + only hookspath: every top-level =~ line <= 4096 chars, hooksPath regex ran, denies'
_row G-NOFORK 'git-safety (UTF-8, xtrace): git commit -m + 5000 unquoted chars, no hookspath/.path= literal: no tr -s collapse fork, passes'
_row G-HP 'git-safety (UTF-8): git -c + 128k pad + core.hooksPath denies like the bare form'
_row G-HP2 'git-safety (UTF-8): git + 128k pad + -c core.hooksPath denies'
_row G-IP 'git-safety (UTF-8): git -c + 128k pad + include.path asks'
_row G-IIF 'git-safety (UTF-8): git -c + 128k pad + includeIf path asks'
_row G-AL 'git-safety (UTF-8): git -c + 128k pad + alias.x asks'
_row G-ALG 'git-safety (UTF-8): 128k pad + git -calias.x asks'
_row G-CE 'git-safety (UTF-8): git --config-env + 128k pad + alias.x asks'
_row G-CFG 'git-safety (UTF-8): git config + 128k pad + core.hooksPath <dir> denies'
_row G-CFGGET 'git-safety (UTF-8): git config --get + 128k pad + core.hooksPath passes'
_row G-HD 'normalize_cmd (UTF-8, xtrace): padded command with no heredoc skips the head-finder regex behind << and newline globs'
_row G-TPF 'git-safety (UTF-8): git push + 128k tabs + --force denies, under bound'
_row G-TPF-X 'git-safety (UTF-8, xtrace): git push + 128k tabs + --force: no main =~ line over 4096 chars, denies'
_row G-TPP 'git-safety (UTF-8): git push + 128k tabs + origin feat passes, under bound'
_row G-TPP-X 'git-safety (UTF-8, xtrace): git push + 128k tabs + origin feat: no main =~ line over 4096 chars, passes'
_row G-TCL 'git-safety (UTF-8): git clean + 128k tabs + -fd blocked, under bound'
_row G-TCL-X 'git-safety (UTF-8, xtrace): git clean + 128k tabs + -fd: no main =~ line over 4096 chars, denies'
_row G-TCO 'git-safety (UTF-8): git checkout + 128k tabs + -- . judged like the bare form, under bound'
_row G-TCO-X 'git-safety (UTF-8, xtrace): git checkout + 128k tabs + -- .: no main =~ line over 4096 chars, bare-form verdict'
_row G-TAL 'git-safety (UTF-8): git config alias.x + 128k tabs + !sh asks, under bound'
_row G-TAL-X 'git-safety (UTF-8, xtrace): git config alias.x + 128k tabs + !sh: no main =~ line over 4096 chars, asks'
_row G-TALM 'git-safety (UTF-8): git config user.name + 128k tabs + pushed passes, under bound'
_row G-TALM-X 'git-safety (UTF-8, xtrace): git config user.name + 128k tabs: alias regex never evaluated, passes'
_row G-SQNV 'git-safety (UTF-8): git commit + 43k empty-quote pairs + --no-verify denies, under bound'
_row G-SQN 'git-safety (UTF-8): git commit -m + 43k empty-quote pairs + -n denies, under bound'
_row G-SQPNV 'git-safety (UTF-8): git push + 43k empty-quote pairs + --no-verify denies, under bound'
_row G-SQP 'git-safety (UTF-8): git commit + 43k empty-quote pairs + -m x passes, under bound'
_row G-SQNV-X 'git-safety (UTF-8, xtrace): git commit + 43k empty-quote pairs + --no-verify: no main =~ line over 4096 chars, denies'
_row G-SQPNV-X 'git-safety (UTF-8, xtrace): git push + 43k empty-quote pairs + --no-verify: no main =~ line over 4096 chars, denies'
_row G-SQP-X 'git-safety (UTF-8, xtrace): git commit + 43k empty-quote pairs + -m x: no tr -s fork, no long =~ line, passes'
_row G-NOFORK-T 'git-safety (UTF-8, xtrace): git commit<TAB>-m x passes with no tr -s fork'
_row G-TABGIT 'git-safety (UTF-8): git<TAB>push --force origin main denies'
_row G-TABGIT-L 'git-safety (UTF-8): git<TAB>push --force origin main + 2000 tabs denies'
_row G-WORDS 'git-safety (UTF-8): git push + 65536 words + origin feat passes, under bound'
_row G-SHORT 'git-safety (UTF-8): short --no-verify / -n / alias literals keep their verdicts'
_row G-CAP-ABC 'git-safety (UTF-8, xtrace): SUPERCHARGER_COLLAPSE_FORK_BYTES=abc + 2000 tabs: tr -s arm runs, no bash squeeze loop, denies'
_row G-CAP-OVF 'git-safety (UTF-8, xtrace): SUPERCHARGER_COLLAPSE_FORK_BYTES=20 digits + 2000 tabs: tr -s arm runs, no bash squeeze loop, denies'
_row G-ABT 'git-safety (UTF-8): git commit + 128k tabs + <TAB>--no-veri denies, under bound'
_row G-ABS 'git-safety (UTF-8): git commit -m x + 128k spaces + --no-ver denies, under bound'
_row G-CAPABC-E 'safety (UTF-8, cap=abc): git push a + 128k spaces + b passes, under bound'
_row G-ABT-X 'git-safety (UTF-8, xtrace): tab run before an abbreviation is converted with one tr, denies'
_row G-ABS-X 'git-safety (UTF-8, xtrace): padded abbreviation above the cap is expanded by one sed, denies'
_row G-CAPABC-X 'normalize_cmd (UTF-8, xtrace): cap=abc falls back to 1024: tr -s collapse runs, no bash squeeze loop'
_row E-CAP 'safety (C, default cap): 128k pad + ls is a "too large" ask, under bound'

report
