#!/usr/bin/env bash
# Leading-whitespace trim in hooks/lib-prompt-source.sh (KNOWN-ISSUES #10, E3): prompt_is_harness used the quadratic
# idiom, and prompt-secret-guard.sh calls it after BLOCK_PATTERN matches, so a long whitespace run before a secret
# outlasted the 15 s hook timeout and the guard failed open. _sc_ps_ltrim_into is a copy of cmd-normalize.sh's
# _sc_ltrim_into (drift row D keeps them identical); glob-only, O(n log n).
# SC_PROMPT_SOURCE overrides the lib under test, SC_HOOKS_DIR the hooks directory for the end-to-end rows
# (mutation proofs point them at a copy of master).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
SRC="${SC_PROMPT_SOURCE:-$REPO_DIR/hooks/lib-prompt-source.sh}"
HOOKS="${SC_HOOKS_DIR:-$REPO_DIR/hooks}"

echo "=== lib-prompt-source.sh leading trim: prompt_is_harness correct and linear ==="

_CPU=2
_FLOOR_MS=3000
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _CPU=12; _FLOOR_MS=60000 ;; esac  # T5 took 4.47-4.71 s at cap 4 on a loaded runner (master 839d0742); the quadratic old trim needs 35.9 s, so 12 still catches it
_UTF=$(locale -a 2>/dev/null | grep -i -m1 'utf-\{0,1\}8')
_LCS="C ${_UTF:+$_UTF}"

# The function as it was before E3, kept here as the oracle for the fuzz and the UTF-8 NBSP row.
_OLD=$(mktemp "${TMPDIR:-/tmp}/psoldXXXXXX")
cat > "$_OLD" <<'EOF'
old_is_harness() {
  local _p="${1#"${1%%[![:space:]]*}"}"
  case "$_p" in
    "<task-notification"*|"<command-"*|"<local-command-"*|"<bash-"*|"<system-reminder"*|\
    "Another Claude session sent a message"*|"This session is being continued"*|"Stop hook feedback:"*)
      return 0 ;;
  esac
  return 1
}
EOF

# --- unit rows -------------------------------------------------------------------------------------------
_rc() { # locale, input; prints the return code of prompt_is_harness
  LC_ALL="$1" SRC="$SRC" "$BASH" -c 'source "$SRC"; prompt_is_harness "$1"; echo $?' _ "$2" 2>&1
}
_u() { # name, input, expected rc
  begin_test "U $1: prompt_is_harness rc"
  local lc bad=""
  for lc in $_LCS; do
    got=$(_rc "$lc" "$2"); [ "$got" = "$3" ] || bad="$bad $lc:$got"
  done
  if [ -z "$bad" ]; then pass; else fail "want $3, got:$bad"; fi
}
_u U1-empty '' 1
_u U2-notification '<task-notification>x' 0
_u U3-newline $'\n<task-notification>x' 0
_u U4-all-ws $' \t\n\r\v\f<command-name>' 0
_u U5-another-session '   Another Claude session sent a message: hi' 0
_u U6-continued $'\t\t\tThis session is being continued' 0
_u U7-stop-no-colon-match '  Stop hook feedback' 1
_u U8-prefix-not-leading 'hello <task-notification>' 1
_u U9-plain '   hello' 1
_u U10-only-spaces '    ' 1
_u U11-glob-char '  *' 1
_u U12-bracket '  [<bash-' 1
_u U13-e-acute-first $'\303\251<bash-' 1

NB=$'\302\240'
begin_test "U14 nbsp-first (C locale): NBSP + <task-notification is not trimmed, rc 1"
got=$(_rc C "$NB<task-notification>")
if [ "$got" = 1 ]; then pass; else fail "got: $got"; fi
if [ -n "$_UTF" ]; then
  begin_test "U14u nbsp-first (UTF-8 locale): equals the old function evaluated in the same shell"
  got=$(LC_ALL="$_UTF" SRC="$SRC" OLD="$_OLD" "$BASH" -c 'source "$SRC"; source "$OLD"; s="$1"; old_is_harness "$s"; o=$?; prompt_is_harness "$s"; n=$?; [ "$o" = "$n" ] && echo same || echo "differ old=$o new=$n"' _ "$NB<task-notification>" 2>&1)
  if [ "$got" = same ]; then pass; else fail "$got"; fi
fi

# E3 R1: invalid UTF-8 after a leading ASCII space + valid non-ASCII space must not be classed harness (old function: 1)
_u U15-sp-nbsp-invalid $' \xc2\xa0<task-notification>\xff' 1
_u U16-tab-nbsp-invalid $'\t\xc2\xa0<task-notification>token \xff' 1
_u U17-sp-u3000-invalid $' \xe3\x80\x80<bash-\xff' 1

# --- timed rows: prompt_is_harness over long inputs, exact rc and child CPU under the bound ------------------
_timed() { # name, locale, kind, want rc, description
  begin_test "T $1 ($2): $5"
  local res
  res=$(SRC="$SRC" BASHBIN="$BASH" LCV="$2" KIND="$3" WANT="$4" CPU="$_CPU" python3 -I -c '
import os, subprocess, time
try:
    import resource
except ImportError:
    resource = None
ins = {
  "t1": " " * 131072 + "<task-notification x",
  "t2": "\t" * 131072 + "hello",
  "t3": "\n" * 131072,
  "t4": " " * 32768 + "x" * 200000,
  "t5": "x" * 1000000,
}
k = os.environ["KIND"]
env = dict(os.environ, LC_ALL=os.environ["LCV"])
before = resource.getrusage(resource.RUSAGE_CHILDREN) if resource else None
t0 = time.perf_counter()
try:
    r = subprocess.run([os.environ["BASHBIN"], "-c", "source \"$SRC\"; IFS= read -r -d \"\" v; prompt_is_harness \"$v\"; printf \"[%s]\" $?"],
                       input=(ins[k] + "\0").encode(), capture_output=True, timeout=60, env=env)
except subprocess.TimeoutExpired:
    print("SLOW timeout"); raise SystemExit
if resource:
    a = resource.getrusage(resource.RUSAGE_CHILDREN)
    dt = (a.ru_utime - before.ru_utime) + (a.ru_stime - before.ru_stime)
else:
    dt = time.perf_counter() - t0
got = r.stdout.decode("utf-8", "replace")
if got != "[" + os.environ["WANT"] + "]": print("WRONG", got[:60])
elif dt > float(os.environ["CPU"]): print("SLOW %.2fs" % dt)
else: print("OK")
' 2>&1)
  if [ "$res" = OK ]; then pass; else fail "$res"; fi
}
for _lc in $_LCS; do
  _timed T1 "$_lc" t1 0 "131072 spaces + <task-notification is harness, fast"
  _timed T2 "$_lc" t2 1 "131072 tabs + hello is not harness, fast"
  _timed T3 "$_lc" t3 1 "131072 newlines is not harness, fast"
  # T5 is a fast-path guard (no leading whitespace): it passes on the old tree too.
  _timed T5 "$_lc" t5 1 "1000000 x is not harness (fast-path guard, passes on the old tree too)"
done
[ -n "$_UTF" ] && _timed T4 "$_UTF" t4 1 "32768 spaces + 200000 x is not harness, fast"

# --- fuzz F: new prompt_is_harness == old function ----------------------------------------------------------
_fz=$(mktemp "${TMPDIR:-/tmp}/psfuzzXXXXXX")
python3 -I -c '
import random, sys
random.seed(31)
al = [" ", "\t", "\n", "\r", "\v", "\f", " ", "　", " ", "﻿", "a", "é", "/", "\\", "*", "[", "?", "\u0085", " "]
ws = [" ", "\t", "\n", "\r", "\v", "\f", " "]
pre = ["<task-notification", "<command-", "<local-command-", "<bash-", "<system-reminder",
       "Another Claude session sent a message", "This session is being continued", "Stop hook feedback:"]
out = []
for _ in range(5000):
    if random.random() < 0.5:
        s = "".join(random.choice(ws) for _ in range(random.randint(0, 40))) + random.choice(pre) + "".join(random.choice(al) for _ in range(random.randint(0, 6)))
    else:
        s = "".join(random.choice(al) for _ in range(random.randint(0, 16)))
    out.append(s)
sys.stdout.buffer.write("\0".join(out).encode("utf-8") + b"\0")
' > "$_fz"
_fzl=$(mktemp "${TMPDIR:-/tmp}/pslongXXXXXX")
_fzl2=$(mktemp "${TMPDIR:-/tmp}/pslong2XXXXXX")
python3 -I -c '
import sys
out = []
lens = [1023, 1024, 1025] * 2 + [8191, 8192, 8193] * 2 + [65535, 65536, 65537] * 2 + [65536, 65537]
for i, n in enumerate(lens):
    tail = ["<task-notification x", "hello", "", "<bash-"][i % 4]
    out.append((" " if i % 2 else "\t") * n + tail)
assert len(out) == 20
# the 8 runs at 65535-65537 go to a second file and are checked against a literal rc, not the quadratic old function
sys.stdout.buffer.write("\0".join(out[:12]).encode("utf-8") + b"\0")
open(sys.argv[1], "wb").write("\0".join(out[12:]).encode("utf-8") + b"\0")
' "$_fzl2" > "$_fzl"
_fzi=$(mktemp "${TMPDIR:-/tmp}/psbadXXXXXX")
python3 -I -c '
import random, sys
random.seed(37)
pre = [b"<task-notification", b"<command-", b"<bash-", b"This session is being continued"]
junk = [b" ", b"\t", b"\n", b"\xc2", b"\xa0", b"\x80", b"\xff", b"\xe3\x80", b"a"]
out = []
for _ in range(1000):
    s = b"".join(random.choice(junk) for _ in range(random.randint(0, 12)))
    if random.random() < 0.5: s += random.choice(pre)
    out.append(s)
# E3 R1 shape: ASCII space or tab, a valid multibyte space, a prefix, a later invalid byte
for lead in (b" ", b"\t"):
    for sp in (b"\xc2\xa0", b"\xe3\x80\x80"):
        for p in pre:
            for tail in (b"\xff", b"x \xff", b""):
                out.append(lead + sp + p + tail)
sys.stdout.buffer.write(b"\0".join(out) + b"\0")
' > "$_fzi"
_fzrun() { # locale, file -> "n=<count> bad=<diffs>"
  LC_ALL="$1" SRC="$SRC" OLD="$_OLD" FZ="$2" "$BASH" -c '
source "$SRC"; source "$OLD"; n=0; bad=0
while IFS= read -r -d "" s; do
  n=$((n + 1))
  old_is_harness "$s"; o=$?
  prompt_is_harness "$s"; w=$?
  [ "$o" = "$w" ] || bad=$((bad + 1))
done < "$FZ"
echo "n=$n bad=$bad"' 2>&1
}
for _lc in $_LCS; do
  begin_test "F fuzz ($_lc): 5000 strings, prompt_is_harness equals the old function"
  got=$(_fzrun "$_lc" "$_fz")
  if [ "$got" = "n=5000 bad=0" ]; then pass; else fail "got: ${got: -80}"; fi
  begin_test "F long runs ($_lc): 12 runs at 1023-1025 and 8191-8193, equal to the old function"
  got=$(_fzrun "$_lc" "$_fzl")
  if [ "$got" = "n=12 bad=0" ]; then pass; else fail "got: ${got: -80}"; fi
  begin_test "F long runs ($_lc): 8 runs at 65535-65537 give the literal rc 0 1 1 0 0 1 1 0"
  got=$(LC_ALL="$_lc" SRC="$SRC" FZ="$_fzl2" "$BASH" -c '
source "$SRC"; r=""
while IFS= read -r -d "" s; do prompt_is_harness "$s"; r="$r$? "; done < "$FZ"
echo "$r"' 2>&1)
  if [ "$got" = "0 1 1 0 0 1 1 0 " ]; then pass; else fail "got: ${got: -80}"; fi
  begin_test "F invalid UTF-8 ($_lc): 1000 strings, diffs reported only (non-gating)"
  got=$(_fzrun "$_lc" "$_fzi")
  echo "    info: $got"
  pass
done
rm -f "$_fz" "$_fzl" "$_fzl2" "$_fzi"

# --- drift D and lint L -----------------------------------------------------------------------------------------
begin_test "D drift: _sc_ps_ltrim_into body equals cmd-normalize.sh _sc_ltrim_into"
_fn() { awk -v n="$2" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit}' "$1"; }
_a=$(_fn "$SRC" _sc_ps_ltrim_into | sed -e 's/_sc_ps_ltrim_into/_sc_ltrim_into/g' -e 's/_SC_PS_LT/_SC_LT/g' -e 's/_pl_/_lt_/g')
_b=$(_fn "$REPO_DIR/hooks/cmd-normalize.sh" _sc_ltrim_into)
if [ -n "$_b" ] && [ "$_a" = "$_b" ]; then pass; else fail "helper copies differ or missing"; fi

begin_test "L lint: no old leading-trim idiom in lib-prompt-source.sh"
_l=$(grep -nE '#"\$\{[A-Za-z0-9_]+%%\[!\[:space:\]\]\*\}"' "$SRC" || true)
if [ -z "$_l" ]; then pass; else fail "$_l"; fi

# --- end to end: the hooks that call prompt_is_harness, 131072-char run before the payload ------------------------
GH="gh""p_""0123456789abcdefghij0123456789abcdef"
rows=$(HOOKS="$HOOKS" BASHBIN="$BASH" FLOOR_MS="$_FLOOR_MS" UTF="${_UTF:-C}" GH="$GH" python3 -I -c '
import json, os, shutil, subprocess, tempfile, time
HOOKS, BASH, GH = os.environ["HOOKS"], os.environ["BASHBIN"], os.environ["GH"]
floor = float(os.environ["FLOOR_MS"])
UTF = os.environ["UTF"]
N = 131072
NS = 100000  # destructive-prompt-scanner takes the payload in one env string: Linux caps that at 131072 bytes (rc 126 above it)
root = os.path.realpath(tempfile.mkdtemp())
home = os.path.join(root, "home"); st = os.path.join(root, "st")
for d in (home, st):
    os.makedirs(d)
n = [0]
def run(hook, prompt):
    n[0] += 1
    payload = json.dumps({"prompt": prompt, "session_id": "e3%d" % n[0]})
    env = dict(os.environ, HOME=home, SUPERCHARGER_STATE=st, LC_ALL=UTF, SUPERCHARGER_NO_DEDUP="1")
    t0 = time.perf_counter()
    try:
        r = subprocess.run([BASH, HOOKS.replace("\\", "/") + "/" + hook], input=payload.encode(), capture_output=True, timeout=60, env=env, cwd=root)
    except subprocess.TimeoutExpired:
        return None, "", "", 60000.0
    return r.returncode, r.stdout.decode("utf-8", "replace"), r.stderr.decode("utf-8", "replace"), (time.perf_counter() - t0) * 1000
def row(name, hook, pre, post, check, n=None):
    n = n or N
    # check(rc, out, err) -> None when the verdict is the wanted one, else a reason; the unpadded baseline must satisfy it
    brc, bo, be, _ = run(hook, pre + post)
    why = check(brc, bo, be, None)
    if why: print(name, "bad:baseline %s" % why); return
    _, _, _, st_ms = run(hook, pre + " " * (n // 10) + post)
    limit = max(floor, 12 * st_ms)
    rc, o, e, ms = run(hook, pre + " " * n + post)
    why = check(rc, o, e, (bo, be))
    if why: print(name, "bad:%s (%.0f ms)" % (why, ms))
    elif ms > limit: print(name, "slow:%.0f ms, limit %.0f (small %.0f)" % (ms, limit, st_ms))
    else: print(name, "ok")
def c_block(rc, o, e, base): return None if rc == 2 else "rc %s want 2" % rc
def c_warn(rc, o, e, base): return None if rc == 0 and "Do not repeat" in o else "rc %s stdout %r" % (rc, o[:80])
def c_empty(rc, o, e, base): return None if rc == 0 and not o and not e else "rc %s out %r err %r" % (rc, o[:80], e[:80])
def c_same(rc, o, e, base):
    if base is None: return None if rc == 0 and "force" in (o + e).lower() else "baseline rc %s out %r" % (rc, (o + e)[:80])
    return None if rc == 0 and (o, e) == base else "rc %s out %r err %r differs from baseline" % (rc, o[:80], e[:80])
row("E1", "prompt-secret-guard.sh", "", "token " + GH, c_block)
row("E2", "prompt-secret-guard.sh", "", "<task-notification><result>token " + GH + "</result></task-notification>", c_warn)
row("E3", "destructive-prompt-scanner.sh", "", "<task-notification>rm -rf build</task-notification>", c_empty, NS)
row("E4", "destructive-prompt-scanner.sh", "", "git push --force origin main", c_same, NS)
shutil.rmtree(root, ignore_errors=True)
' 2>&1)

_row() { # row, description
  begin_test "$1 $2"
  got=$(printf '%s\n' "$rows" | sed -n "s/^$1 //p")
  if [ "$got" = ok ]; then pass; else fail "got: ${got:-<no row>} | $(printf '%s' "$rows" | tail -c 300)"; fi
}
_row E1 'prompt-secret-guard (UTF-8): 128k pad + a GitHub token still blocks (rc 2), under bound'
_row E2 'prompt-secret-guard (UTF-8): 128k pad + a task-notification quoting a token warns (rc 0, Do not repeat), under bound'
_row E3 'destructive-prompt-scanner (UTF-8): 100k pad + task-notification quoting rm -rf is silent, under bound'
_row E4 'destructive-prompt-scanner (UTF-8): 100k pad + git push --force warns like the unpadded prompt, under bound'

rm -f "$_OLD"
report
