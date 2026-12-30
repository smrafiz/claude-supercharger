#!/usr/bin/env bash
# git-safety.sh collapses ASCII whitespace runs before its -c / alias regexes. This file proves the collapse is exact:
#  1. pattern level: each of the 12 regexes gives the same answer on s and on tr -s ' \t\n\r\v\f' ' ' of s (C and UTF-8);
#     an instrument check (collapse to "x") must produce mismatches, or the fuzz could not fail.
#  2. end to end: the current hook forced to collapse every segment (SUPERCHARGER_COLLAPSE_FORK_BYTES=0) vs the same hook with the
#     collapse disabled (=999999999) gives the same verdict on random commands; plus, when 1b52e5d4 is in the clone, the hook at that
#     commit (before the collapse) vs the forced one (SKIP, counted as pass, in a shallow clone).
#  3. gate: seg-like strings without the literals (hookspath, .path=) judge the same gated and ungated.
# Env: FUZZ_N (strings per locale, default 20000; 4000 on Windows), FUZZ_E2E (commands per locale, default 2000; 400 on Windows).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
# shellcheck source=helpers.sh
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"
echo "=== git-safety whitespace collapse: differential fuzz ==="
case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) _WIN=1; _DN=4000; _DE=400 ;; *) _WIN=""; _DN=20000; _DE=2000 ;; esac
FUZZ_N="${FUZZ_N:-$_DN}"; FUZZ_E2E="${FUZZ_E2E:-$_DE}"
echo "  counts: FUZZ_N=$FUZZ_N FUZZ_E2E=$FUZZ_E2E windows=${_WIN:-0}"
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
r6='(^|[[:space:]])alias\.[^[:space:]]+[[:space:]]+["'"'"']?(!|[^"'"'"']*(push|reset|clean|checkout|restore|branch[[:space:]]+-[dDf]|update-ref|filter-))'
r7='(^|[[:space:]])--no-verify([[:space:]]|$)'
r8='(^|[[:space:]])-[a-zA-Z]*n[a-zA-Z]*([[:space:]]|$)'
r9='(^|[[:space:]])(--force-with-lease(=[^[:space:]]*)?|--force-if-includes|--force|-[a-zA-Z]*f[a-zA-Z]*)([[:space:]]|$)'
r10='[+]([^[:space:]]*:)?(refs/heads/)?(main|master|production|prod|release)(/[A-Za-z0-9._-]+)?([[:space:]]|$)'
r11='(^|[[:space:]]|:)(refs/heads/)?(main|master|production|prod|release)([[:space:]]|$)'
r12='[[:space:]]:[^[:space:]]+'
sig() { local s=$1 o=""
  [[ "$s" =~ $r1 ]] && o="${o}1"; [[ "$s" =~ $r2 ]] && o="${o}2"; [[ "$s" =~ $r3 ]] && o="${o}3"
  [[ "$s" =~ $r4 ]] && o="${o}4"; [[ "$s" =~ $r5 ]] && o="${o}5"; [[ "$s" =~ $r6 ]] && o="${o}6"
  [[ "$s" =~ $r7 ]] && o="${o}7"; [[ "$s" =~ $r8 ]] && o="${o}8"; [[ "$s" =~ $r9 ]] && o="${o}9"
  [[ "$s" =~ $r10 ]] && o="${o}a"; [[ "$s" =~ $r11 ]] && o="${o}b"; [[ "$s" =~ $r12 ]] && o="${o}c"; printf '%s' "$o"; }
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
     b"CORE.HOOKSPATH", b"-C", b"Alias.", b"$(", b")", b"`", b"x", b"/r", b"\xff", b"core.hooksPath",
     b"--no-verify", b"-anm", b"-n", b"alias.x", b"!sh", b"push", b"reset", b"+main", b"main", b":x", b"--force", b"-f", b"refs/heads/"]
SP = [b" ", b"  ", b"\t", b" \t ", b"\n"]
def gen():
    out = []
    for _ in range(random.randint(2, 14)):
        out.append(random.choice(T)); out.append(random.choice(SP) if random.random() < 0.6 else b"")
    return b"".join(out).replace(b"\x00", b"")
S = [gen() for _ in range(n)]
# guarantee the interesting shapes appear
S += [b"git -c  core.hookspath=/x", b"git\t-c\tcore.hookspath=/x", b"git config  core.hookspath   /x", b"git config core.hookspath /x\n--get",
      b"git -c \n alias.x=y", b"git --config-env \t alias.x=V", b"git -c \xc2\xa0core.hookspath=/x",
      b"git config alias.x\t'!sh'", b"git commit -m x\t-n", b"git\tpush --force origin main", b"git commit  --no-verify", b"git push origin :x"]
def w(name, rows):
    open(tmp + "/" + name, "wb").write(b"\0".join(rows) + b"\0")
w("orig", S)
w("py", [re.sub(rb"[ \t\n\r\x0b\x0c]+", b" ", s) for s in S])
w("bad", [re.sub(rb"[ \t\n\r\x0b\x0c]+", b"x", s) for s in S])
# the python collapse must equal tr -s byte for byte: in the C locale for every string, and in the UTF-8 locale for the strings that are
# valid UTF-8 (BSD tr aborts on an invalid byte there; the hook only sees JSON-decoded text, which is always valid)
import os
import shutil
TR = shutil.which("tr") or "tr"
def trun(data, lc):
    env = {"LC_ALL": lc}
    if os.environ.get("PATH"): env["PATH"] = os.environ["PATH"]
    if os.environ.get("SYSTEMROOT"): env["SYSTEMROOT"] = os.environ["SYSTEMROOT"]
    return subprocess.run([TR, "-s", " \t\n\r\v\f", " "], input=data, capture_output=True, env=env).stdout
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
_gen=$(UTF="$_UTF" python3 -I "$_TMP/gen.py" "$_TMP" "$FUZZ_N")
echo "$_gen" | sed 's/^/    /'
begin_test "collapse: python model equals tr -s byte for byte (C all strings, UTF-8 valid strings)"
grep -q '^TRSAME ok' <<<"$_gen" && pass || fail "$_gen"
# UTF-8 runs use only strings that are valid UTF-8: the hook reads COMMAND through jq, which turns an invalid byte into U+FFFD, and
# the libc regex engines disagree with themselves on invalid input (86 of 20007 strings differed on macOS), which no input can reach.
for _lc in C "$_UTF"; do
  _sfx=""; [ "$_lc" != C ] && _sfx="_v"
  begin_test "pattern fuzz [$_lc]: 12 regexes agree on s and tr-collapsed s (0 mismatches)"
  _r=$(LC_ALL="$_lc" bash "$_TMP/eval.sh" "$_TMP/orig$_sfx" "$_TMP/py$_sfx")
  echo "    $_lc: mismatches/total = ${_r}"
  case "$_r" in "0 "[1-9]*) pass ;; *) fail "mismatches/total: $_r" ;; esac
  begin_test "instrument [$_lc]: collapsing to x instead of a space produces mismatches"
  _r=$(LC_ALL="$_lc" bash "$_TMP/eval.sh" "$_TMP/orig$_sfx" "$_TMP/bad$_sfx")
  echo "    $_lc: x-collapse mismatches/total = ${_r}"
  case "$_r" in "0 "*) fail "instrument cannot fail: $_r" ;; *) pass ;; esac
done

# gate arm: strings (lowercased, as seg_lc is) without "hookspath" or ".path=" skip the collapse and the three regexes that need those
# literals; the ungated regexes must agree (no match), so skipping them changes no verdict.
cat > "$_TMP/gate.sh" <<'GATE'
r1='(^|[[:space:]])-c[[:space:]]+["'"'"']?core\.hookspath[=[:space:]]'
r2='(^|[[:space:]])-c[[:space:]]+["'"'"']?include(if\.[^=[:space:]]*)?\.path='
r3='(^|[[:space:]])core\.hookspath[[:space:]]+[^[:space:]]'
exec 3< "$1"; bad=0; tot=0
while IFS= read -r -d '' a <&3; do
  l=$(printf '%s' "$a" | tr '[:upper:]' '[:lower:]')
  [[ "$l" == *hookspath* || "$l" == *.path=* ]] && continue
  tot=$((tot+1))
  if [[ "$l" =~ $r1 || "$l" =~ $r2 || "$l" =~ $r3 ]]; then bad=$((bad+1)); fi
done
echo "$bad $tot"
GATE
for _lc in C "$_UTF"; do
  _sfx=""; [ "$_lc" != C ] && _sfx="_v"
  begin_test "gate fuzz [$_lc]: strings without the literals match none of the 3 gated regexes (0 of N)"
  _r=$(LC_ALL="$_lc" bash "$_TMP/gate.sh" "$_TMP/orig$_sfx")
  echo "    $_lc: gated-form vs ungated-form mismatches/total = ${_r}"
  case "$_r" in "0 "[1-9]*) pass ;; *) fail "mismatches/total: $_r" ;; esac
done

# gate arm 2: the globs in front of the alias (*alias.*), --no-verify (*--no-verify*) and -[a-zA-Z]*n (*-*n*) regexes. A string the glob
# rejects must not match its regex (case-sensitive, on the raw string, as the hook tests seg).
cat > "$_TMP/gate2.sh" <<'GATE'
r6='(^|[[:space:]])alias\.[^[:space:]]+[[:space:]]+["'"'"']?(!|[^"'"'"']*(push|reset|clean|checkout|restore|branch[[:space:]]+-[dDf]|update-ref|filter-))'
r7='(^|[[:space:]])--no-verify([[:space:]]|$)'
r8='(^|[[:space:]])-[a-zA-Z]*n[a-zA-Z]*([[:space:]]|$)'
exec 3< "$1"; bad=0; tot=0
while IFS= read -r -d '' a <&3; do
  tot=$((tot+1))
  [[ "$a" != *alias.* ]] && [[ "$a" =~ $r6 ]] && bad=$((bad+1))
  [[ "$a" != *--no-verify* ]] && [[ "$a" =~ $r7 ]] && bad=$((bad+1))
  [[ "$a" != *-*n* ]] && { [[ "$a" =~ $r7 ]] || [[ "$a" =~ $r8 ]]; } && bad=$((bad+1))
done
echo "$bad $tot"
GATE
for _lc in C "$_UTF"; do
  _sfx=""; [ "$_lc" != C ] && _sfx="_v"
  begin_test "gate fuzz 2 [$_lc]: strings failing the *alias.* / *--no-verify* / *-*n* globs match none of their regexes (0 of N)"
  _r=$(LC_ALL="$_lc" bash "$_TMP/gate2.sh" "$_TMP/orig$_sfx")
  echo "    $_lc: glob-vs-regex mismatches/total = ${_r}"
  case "$_r" in "0 "[1-9]*) pass ;; *) fail "mismatches/total: $_r" ;; esac
done

# end to end
mkdir -p "$_TMP/old" "$_TMP/home" "$_TMP/st" "$_TMP/proj"
_HAVE_OLD=""
if git -C "$REPO_DIR" cat-file -e 1b52e5d4 2>/dev/null; then
  cp -R "$REPO_DIR/hooks/." "$_TMP/old/"
  if git -C "$REPO_DIR" show 1b52e5d4:hooks/git-safety.sh > "$_TMP/old/git-safety.sh" 2>/dev/null && [ -s "$_TMP/old/git-safety.sh" ]; then _HAVE_OLD=1; fi
fi
cat > "$_TMP/e2e.py" <<'PY'
import json, os, random, subprocess
from concurrent.futures import ThreadPoolExecutor
random.seed(4290)
tmp = os.environ["TMPD"]
T = ["-c", "core.hookspath=/x", "core.hooksPath", "include.path=/x", "includeIf.gitdir:/r/.path=/x", "alias.x=!rm", "alias.y=z", "--config-env", "alias.x=V",
     "config", "--get", "--unset", "list", "status", "commit", "push", "-C", "/r", "\"", "'", "$(git -c core.hookspath=/x status)", "\xe9", "\xa0", "\u3000",
     "-calias.x=y", "-n", "--force", "origin", "main", "--no-verify", "-anm", "''", "alias.x", "'!sh'", "reset", "--hard", "clean", "-fd",
     "--no-veri", "--no-ver", "--no-v", "--for", "--ha", "--del", "--force=true", "stash", "drop", "branch", "-D", "gh", "pr", "merge"]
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
RANK = {"pass": 0, "ask": 1, "deny": 2}
def weaker(cs, pairs):
    return [(c, "weaker-than-old:" + o, n) for c, (o, n) in zip(cs, pairs) if RANK[n] < RANK[o]]
# the never-weaker comparator must bite: a synthetic case where new passes what old denies is reported, an equal or stronger one is not
_w = weaker(["git push --force origin main", "a", "b"], [("deny", "pass"), ("ask", "ask"), ("pass", "deny")])
print("WEAKER-BITES", "ok" if len(_w) == 1 and _w[0][0] == "git push --force origin main" else "bad %r" % (_w,))
FORCE = {"SUPERCHARGER_COLLAPSE_FORK_BYTES": "0"}
OFF = {"SUPERCHARGER_COLLAPSE_FORK_BYTES": "999999999"}
for label, ha, ea, hb, eb in (("self", os.environ["HOOKS_NEW"], OFF, os.environ["HOOKS_NEW"], FORCE), ("old", os.environ["HOOKS_OLD"], {}, os.environ["HOOKS_NEW"], FORCE)):
    if label == "old" and not os.environ["HAVE_OLD"]:
        print("E2E-SKIP old 1b52e5d4 not in this clone (shallow)"); continue
    for lc in ("C", os.environ["UTF"]):
        if label == "old":
            # (1) space-only contract: new(c') == old(c') where c' = c with tab/CR/VT/FF turned into spaces (unchanged since 1b52e5d4);
            # (2) new(c raw) is never weaker than old(c raw) (pass < ask < deny). Raw tab forms are judged differently by normalize_cmd
            # in both hooks, so raw equality is not claimed.
            # (1) runs without lib-cmd-extra.sh: the second reading (4.5.5) may only make a verdict stricter, so equality is a
            # contract of the first reading alone. (2) runs the complete hook.
            def one(c):
                c2 = c.translate({9: " ", 13: " ", 11: " ", 12: " "})
                return run(ha, c2, lc, ea), run(os.environ["HOOKS_REL"], c2, lc, eb), run(ha, c, lc, ea), run(hb, c, lc, eb)
            with ThreadPoolExecutor(4) as ex: res4 = list(ex.map(one, cmds))
            diff = [(c, a, b) for c, (a, b, _, _) in zip(cmds, res4) if a != b]
            diff += weaker(cmds, [(o, n) for _, _, o, n in res4])
            res = [(a, b) for a, b, _, _ in res4]
        else:
            def one(c):
                return run(ha, c, lc, ea), run(hb, c, lc, eb)
            with ThreadPoolExecutor(4) as ex: res = list(ex.map(one, cmds))
            diff = [(c, a, b) for c, (a, b) in zip(cmds, res) if a != b]
        kinds = {k: sum(1 for a, _ in res if a == k) for k in ("deny", "ask", "pass")}
        print("E2E", label, lc, "cmds=%d diffs=%d verdicts=%s" % (len(cmds), len(diff), kinds), "bad:%r" % (diff[:3],) if diff else "")
PY
cp -R "$REPO_DIR/hooks" "$_TMP/rel" && rm -f "$_TMP/rel/lib-cmd-extra.sh"
_e=$(HOOKS_REL="$_TMP/rel" HOOKS_NEW="$REPO_DIR/hooks" HOOKS_OLD="$_TMP/old" HAVE_OLD="$_HAVE_OLD" BASHBIN="$BASH" UTF="$_UTF" TMPD="$_TMP" E2E="$FUZZ_E2E" python3 -I "$_TMP/e2e.py" 2>&1)
printf '%s\n' "$_e" | sed 's/^/    /'
begin_test "e2e: collapse forced vs collapse disabled (same hook) give the same verdict in C and UTF-8"
if [ "$(printf '%s\n' "$_e" | grep -c '^E2E self .* diffs=0 ')" = 2 ] && ! printf '%s\n' "$_e" | grep '^E2E self ' | grep -q 'diffs=[1-9]'; then pass; else fail "$(printf '%s' "$_e" | tail -c 400)"; fi
begin_test "e2e: the never-weaker comparator reports a synthetic case where new passes what old denies"
if printf '%s\n' "$_e" | grep -q '^WEAKER-BITES ok'; then pass; else fail "$(printf '%s' "$_e" | head -c 400)"; fi
begin_test "e2e: hook at 1b52e5d4 vs collapsed hook: same verdict on space-only input, never weaker on raw input, in C and UTF-8 (SKIP when the commit is absent)"
if printf '%s\n' "$_e" | grep -q '^E2E-SKIP old'; then echo "    SKIP: 1b52e5d4 not available (shallow clone)"; pass
elif [ "$(printf '%s\n' "$_e" | grep -c '^E2E old .* diffs=0 ')" = 2 ] && ! printf '%s\n' "$_e" | grep '^E2E old ' | grep -q 'diffs=[1-9]'; then pass; else fail "$(printf '%s' "$_e" | tail -c 400)"; fi
report
