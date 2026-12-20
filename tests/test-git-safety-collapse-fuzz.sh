#!/usr/bin/env bash
# git-safety.sh collapses ASCII whitespace runs before its -c / alias regexes. This file proves the collapse is exact:
#  1. pattern level: each of the 5 regexes gives the same answer on s and on tr -s ' \t\n\r\v\f' ' ' of s (C and UTF-8);
#     an instrument check (collapse to "x") must produce mismatches, or the fuzz could not fail.
#  2. end to end: the hook at 1b52e5d4 (before the collapse) vs the current hook forced to collapse every segment
#     (SUPERCHARGER_COLLAPSE_FORK_BYTES=0) gives the same verdict on random commands.
# Env: FUZZ_N (strings per locale, default 20000), FUZZ_E2E (commands per locale, default 2000).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
echo "=== git-safety whitespace collapse: differential fuzz ==="
_UTF=$(locale -a 2>/dev/null | grep -i -m1 'utf-\{0,1\}8')
_UTF="${_UTF:-C}"
_TMP=$(mktemp -d)
trap 'rm -rf "$_TMP"' EXIT

# evaluator: reads NUL-separated strings from two files (originals, collapsed), prints "<mismatches> <total>"
cat > "$_TMP/eval.sh" <<'EVAL'
r1='(^|[[:space:]])-c[[:space:]]+["'"'"']?core\.hookspath[=[:space:]]'
r2='(^|[[:space:]])-c[[:space:]]+["'"'"']?include(if\.[^=[:space:]]*)?\.path='
r3='(^|[[:space:]])core\.hookspath[[:space:]]+[^[:space:]]'
r4='(^|[[:space:]])(--get|--get-all|--get-regexp|get|--unset|--unset-all|unset|-l|--list|list)([[:space:]]|$)'
r5='(^|[[:space:]])(-c[[:space:]]*|--config-env[[:space:]=]+)["'"'"']?alias\.'
sig() { local s=$1 o=""
  [[ "$s" =~ $r1 ]] && o="${o}1"; [[ "$s" =~ $r2 ]] && o="${o}2"; [[ "$s" =~ $r3 ]] && o="${o}3"
  [[ "$s" =~ $r4 ]] && o="${o}4"; [[ "$s" =~ $r5 ]] && o="${o}5"; printf '%s' "$o"; }
exec 3< "$1"; exec 4< "$2"; bad=0; tot=0
while IFS= read -r -d '' a <&3 && IFS= read -r -d '' b <&4; do
  tot=$((tot+1)); [ "$(sig "$a")" = "$(sig "$b")" ] || bad=$((bad+1))
done
echo "$bad $tot"
EVAL

cat > "$_TMP/gen.py" <<'PY'
import random, re, subprocess, sys
tmp, n = sys.argv[1], int(sys.argv[2])
random.seed(429)
T = [b"-c", b"core.hookspath", b"include", b"includeif.", b".path=", b"alias.", b"--config-env", b"--config-env=", b"config", b"--get", b"get",
     b"list", b"--unset", b"\t", b"\n", b"\r", b"\x0b", b"\x0c", b"  ", b"     ", b"\xc2\xa0", b"\xe3\x80\x80", b"\xc3\xa9", b'"', b"'", b"=", b";",
     b"CORE.HOOKSPATH", b"-C", b"Alias.", b"$(", b")", b"`", b"x", b"/r", b"\xff", b"core.hooksPath"]
SP = [b" ", b"  ", b"\t", b" \t ", b"\n"]
def gen():
    out = []
    for _ in range(random.randint(2, 14)):
        out.append(random.choice(T)); out.append(random.choice(SP) if random.random() < 0.6 else b"")
    return b"".join(out).replace(b"\x00", b"")
S = [gen() for _ in range(n)]
# guarantee the interesting shapes appear
S += [b"git -c  core.hookspath=/x", b"git\t-c\tcore.hookspath=/x", b"git config  core.hookspath   /x", b"git config core.hookspath /x\n--get",
      b"git -c \n alias.x=y", b"git --config-env \t alias.x=V", b"git -c \xc2\xa0core.hookspath=/x"]
def w(name, rows):
    open(tmp + "/" + name, "wb").write(b"\0".join(rows) + b"\0")
w("orig", S)
w("py", [re.sub(rb"[ \t\n\r\x0b\x0c]+", b" ", s) for s in S])
w("bad", [re.sub(rb"[ \t\n\r\x0b\x0c]+", b"x", s) for s in S])
# the python collapse must equal tr -s byte for byte: in the C locale for every string, and in the UTF-8 locale for the strings that are
# valid UTF-8 (BSD tr aborts on an invalid byte there; the hook only sees JSON-decoded text, which is always valid)
import os
def trun(data, lc):
    return subprocess.run(["tr", "-s", " \t\n\r\v\f", " "], input=data, capture_output=True, env={"LC_ALL": lc}).stdout
py = open(tmp + "/py", "rb").read()
okC = trun(open(tmp + "/orig", "rb").read(), "C") == py
def valid(b):
    try: b.decode("utf-8"); return True
    except UnicodeDecodeError: return False
V = [s for s in S if valid(s)]
utf = os.environ.get("UTF", "C")
okU = trun(b"\0".join(V) + b"\0", utf) == b"\0".join(re.sub(rb"[ \t\n\r\x0b\x0c]+", b" ", s) for s in V) + b"\0"
print("TRSAME", "ok" if okC and okU else "bad C=%s UTF=%s" % (okC, okU), "valid_utf8=%d/%d" % (len(V), len(S)))
w("orig_v", V)
w("py_v", [re.sub(rb"[ \t\n\r\x0b\x0c]+", b" ", s) for s in V])
w("bad_v", [re.sub(rb"[ \t\n\r\x0b\x0c]+", b"x", s) for s in V])
print("N", len(S))
PY
_gen=$(UTF="$_UTF" python3 -I "$_TMP/gen.py" "$_TMP" "${FUZZ_N:-20000}")
echo "$_gen" | sed 's/^/    /'
begin_test "collapse: python model equals tr -s byte for byte (C all strings, UTF-8 valid strings)"
grep -q '^TRSAME ok' <<<"$_gen" && pass || fail "$_gen"
# UTF-8 runs use only strings that are valid UTF-8: the hook reads COMMAND through jq, which turns an invalid byte into U+FFFD, and
# the libc regex engines disagree with themselves on invalid input (86 of 20007 strings differed on macOS), which no input can reach.
for _lc in C "$_UTF"; do
  _sfx=""; [ "$_lc" != C ] && _sfx="_v"
  begin_test "pattern fuzz [$_lc]: 5 regexes agree on s and tr-collapsed s (0 mismatches)"
  _r=$(LC_ALL="$_lc" bash "$_TMP/eval.sh" "$_TMP/orig$_sfx" "$_TMP/py$_sfx")
  echo "    $_lc: mismatches/total = ${_r}"
  case "$_r" in "0 "[1-9]*) pass ;; *) fail "mismatches/total: $_r" ;; esac
  begin_test "instrument [$_lc]: collapsing to x instead of a space produces mismatches"
  _r=$(LC_ALL="$_lc" bash "$_TMP/eval.sh" "$_TMP/orig$_sfx" "$_TMP/bad$_sfx")
  echo "    $_lc: x-collapse mismatches/total = ${_r}"
  case "$_r" in "0 "*) fail "instrument cannot fail: $_r" ;; *) pass ;; esac
done

# end to end
mkdir -p "$_TMP/old" "$_TMP/home" "$_TMP/st" "$_TMP/proj"
cp -R "$REPO_DIR/hooks/." "$_TMP/old/"
if git -C "$REPO_DIR" show 1b52e5d4:hooks/git-safety.sh > "$_TMP/old/git-safety.sh" 2>/dev/null && [ -s "$_TMP/old/git-safety.sh" ]; then
  _e=$(HOOKS_NEW="$REPO_DIR/hooks" HOOKS_OLD="$_TMP/old" BASHBIN="$BASH" UTF="$_UTF" TMPD="$_TMP" E2E="${FUZZ_E2E:-2000}" python3 -I -c '
import json, os, random, subprocess
from concurrent.futures import ThreadPoolExecutor
random.seed(4290)
tmp = os.environ["TMPD"]
T = ["-c", "core.hookspath=/x", "core.hooksPath", "include.path=/x", "includeIf.gitdir:/r/.path=/x", "alias.x=!rm", "alias.y=z", "--config-env", "alias.x=V",
     "config", "--get", "--unset", "list", "status", "commit", "push", "-C", "/r", "\"", "\x27", "$(git -c core.hookspath=/x status)", "\xc3\xa9", "\xc2\xa0", "\u3000",
     "-calias.x=y", "-n", "--force", "origin", "main"]
SP = [" ", "  ", "\t", " \t ", "\n", "     "]
def gen():
    parts = ["git"]
    for _ in range(random.randint(1, 8)):
        parts.append(random.choice(SP)); parts.append(random.choice(T))
    return "".join(parts)
cmds = [gen() for _ in range(int(os.environ["E2E"]))]
def run(hooks, cmd, lc, extra):
    env = dict(os.environ, HOME=tmp + "/home", SUPERCHARGER_STATE=tmp + "/st", LC_ALL=lc); env.update(extra)
    p = json.dumps({"tool_name": "Bash", "cwd": tmp + "/proj", "session_id": "fz", "tool_input": {"command": cmd}})
    r = subprocess.run([os.environ["BASHBIN"], hooks + "/git-safety.sh"], input=p.encode(), capture_output=True, timeout=120, env=env, cwd=tmp + "/proj")
    so = r.stdout.decode("utf-8", "replace")
    return "deny" if r.returncode == 2 or "\"deny\"" in so else "ask" if "\"ask\"" in so else "pass"
for lc in ("C", os.environ["UTF"]):
    def one(c):
        return run(os.environ["HOOKS_OLD"], c, lc, {}), run(os.environ["HOOKS_NEW"], c, lc, {"SUPERCHARGER_COLLAPSE_FORK_BYTES": "0"})
    with ThreadPoolExecutor(4) as ex: res = list(ex.map(one, cmds))
    diff = [(c, a, b) for c, (a, b) in zip(cmds, res) if a != b]
    kinds = {k: sum(1 for a, _ in res if a == k) for k in ("deny", "ask", "pass")}
    print("E2E", lc, "cmds=%d diffs=%d verdicts=%s" % (len(cmds), len(diff), kinds), "bad:%r" % (diff[:3],) if diff else "")
' 2>&1)
  printf '%s\n' "$_e" | sed 's/^/    /'
  begin_test "e2e: old hook vs collapsed new hook give the same verdict in C and UTF-8"
  if printf '%s\n' "$_e" | grep -q '^E2E .* diffs=0 ' && [ "$(printf '%s\n' "$_e" | grep -c '^E2E ')" = 2 ] && ! printf '%s\n' "$_e" | grep -q 'diffs=[1-9]'; then pass; else fail "$(printf '%s' "$_e" | tail -c 400)"; fi
else
  begin_test "e2e: old hook vs collapsed new hook give the same verdict in C and UTF-8"
  fail "could not read 1b52e5d4:hooks/git-safety.sh (shallow clone?); the old hook is the baseline"
fi
report
