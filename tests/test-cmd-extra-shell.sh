#!/usr/bin/env bash
# The second reading (hooks/lib-cmd-extra.sh) against a real shell. 200 random harmless programs
# from fixed seeds; `mk N` only appends N to a log. Every command the shell ran must be a segment
# the reader printed (with no released segments, it prints them all), and a `mk` that only stands
# inside quotes must never become a segment.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== Second reading vs the shell ==="

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
printf '#!/bin/sh\necho "RAN$1" >> "$FZLOG"\n' > "$T/bin/mk"; chmod +x "$T/bin/mk"
( . "$REPO_DIR/hooks/lib-cmd-extra.sh" 2>/dev/null; printf '%s' "${_SC_XS_AWK:-}" ) > "$T/reader.awk"

cat > "$T/fuzz.py" <<'PY'
import os, random, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

W = os.getcwd()
V = ["a", "'a b'", '"a b"', '"a\\"b c"', "$'it\\'s a'", 'a\\ b', '`echo a b`', '"`echo a`"', '$(echo a b)',
     '"$(echo "a b")"', '"$(echo "it\'s")"', '${x:-a b}', '"${x:-a b}"', '"${x:-\'y\'}"', '"${x%\'a\'}"',
     "${x:-'a b'}", '$((1 + 2))', '(a "b c")', '"a;b"', "'a;b # c'", '"$x"', "''", '"\\\\"', "'\\'", 'x#y', '"#"',
     '$$', 'a"b c"d\'e f\'', '"$(echo \'a)b\')"', '"${x:-"q r"}"', '$(echo a # it\'s\n)', '"\n"', "'\n'"]
P = ['', '', 'A=%v ', 'A=%v B=%v ', 'env A=%v ', 'env -u Q A=%v ', 'nice -n 5 env A=%v ', '>/dev/null ', '! ',
     'A+=%v ', 'A[0]=%v ']
J = ['; ', ' && ', ' || true; ', '\n', ' | cat; ', ' & ', " # it's\n", ' # "x"; mk %n\n', '; # c\n']


def gen(rnd):
    c = [0]

    def val():
        return rnd.choice(V)

    def mk():
        c[0] += 1
        return 'mk %d' % c[0]

    def simple():
        r = rnd.random()
        if r < .5:
            p = rnd.choice(P)
            while '%v' in p:
                p = p.replace('%v', val(), 1)
            return p + mk()
        if r < .75:
            t = 'echo ' + ' '.join(rnd.choice([val(), "it\\'s", '\\"', '\\`', '\\\\',
                                               "'mk %d; mk %d'" % (900 + c[0], 901), '"; mk 902"', 'a#b'])
                                   for _ in range(rnd.randint(1, 3)))
            while re.search(r' \(', t):
                t = re.sub(r' \(a "b c"\)', ' z', t)
            return t
        if r < .8:
            return 'x=' + val()
        if r < .84:
            return '(( 1 + 2 ))'
        if r < .88:
            return '[[ a == "a;b" && b =~ (b|"c d") ]]'
        if r < .92:
            return "cat <<'E'\nit's \"mk 903\nmk 904; mk 905\nE\ntrue"
        return "echo $((1<<2))"

    def comp(d):
        r = rnd.random()
        if d > 2 or r < .62:
            return simple()

        def b():
            return seq(d + 1)
        k = rnd.choice(['sub', 'grp', 'if', 'for', 'case', 'fn', 'while', 'sh', 'eval', 'trap', 'dsub', 'bashhd',
                        'fordo', 'asub'])
        if k == 'sub':
            return '(' + b() + '\n)'
        if k == 'grp':
            return '{ ' + b() + '\n}'
        if k == 'if':
            return 'if true; then ' + b() + '\nfi'
        if k == 'for':
            return 'for i in 1; do ' + b() + '\ndone'
        if k == 'fordo':
            return 'for ((i=0;i<1;i++)) do ' + b() + '\ndone'
        if k == 'case':
            return 'case a in b) true;; A="q r"|a) ' + b() + '\n;; (c) true;; esac'
        if k == 'fn':
            return 'f() { ' + b() + '\n}; f'
        if k == 'while':
            return 'while true; do ' + b() + '\nbreak; done'
        if k == 'sh':
            return "sh -c 'echo \"a b\"; " + mk() + "'"
        if k == 'eval':
            return "eval '" + mk() + "'"
        if k == 'trap':
            return "trap '" + mk() + "; true' USR1; kill -USR1 $$; trap - USR1"
        if k == 'dsub':
            return 'echo "$(' + b() + '\n)"'
        if k == 'asub':
            return 'x="$(' + b() + '\n)" ' + mk()
        return "A=\"b c\" bash <<'E'\n" + mk() + "\nE\ntrue"

    def seq(d=0):
        s = ''
        n = rnd.randint(1, 3)
        for i in range(n):
            s += comp(d)
            if i < n - 1:
                s += rnd.choice(J).replace('%n', '906')
        return s
    return seq()


shell = sys.argv[1]
progs = []
for seed in (1, 2):
    rnd = random.Random(seed)
    progs += [gen(rnd) for _ in range(100)]


def one(k):
    i, p = k
    with open('p%d' % i, 'w', newline='\n') as f:
        f.write(p)
    log = 'p%d.log' % i
    open(log, 'w').close()
    # PATH is changed inside the shell, so Git Bash never rewrites it on the way through python.
    try:
        r = subprocess.run([shell, '-c', 'D=$(pwd -P); PATH="$D/bin:$PATH"; FZLOG="$D/%s"; export PATH FZLOG; . ./p%d' % (log, i)],
                           capture_output=True, timeout=30, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        r = None
    a = subprocess.run([shell, '-c', 'LC_ALL=C awk -f reader.awk'], input=('0\n' + p).encode(), capture_output=True)
    with open(log) as f:
        ran = set(re.findall(r'RAN(\d+)', f.read()))
    out = a.stdout.decode().replace('\r', '').split('\n')
    saw = {m.group(1) for line in out for m in [re.match(r'(?:>/dev/null )*mk (\d+)$', line)] if m}
    err = r is None or any(x in r.stderr for x in (b'syntax', b'unexpected', b'unmatched'))
    return p, ran, saw, out[0], err


miss = false = broken = marks = 0
with ThreadPoolExecutor(2) as ex:
    for p, ran, saw, status, err in ex.map(one, enumerate(progs)):
        marks += len(ran)
        # A program this shell cannot parse (bash 3.2 `case` inside "$( )") is not evidence.
        if err:
            broken += 1
            continue
        if status != 'K':
            print('STATUS %r %r' % (status, p))
            miss += 1
        if ran - saw:
            miss += 1
            if miss <= 6:
                print('MISS %s %r' % (sorted(ran - saw), p))
        if any(int(x) >= 900 for x in saw):
            false += 1
            if false <= 6:
                print('FALSE %r' % p)
print('%d %d %d %d %d' % (len(progs), miss, false, broken, marks))
PY

OUT=$(cd "$T" && python3 fuzz.py "$BASH" 2>&1)
read -r N MISS FALSE BROKEN MARKS <<<"$(printf '%s\n' "$OUT" | tail -1 | tr -d '\r')"
printf '%s\n' "$OUT" | sed '$d'
echo "  programs=$N missed=$MISS quoted-text-as-command=$FALSE shell-errors=$BROKEN markers-run=$MARKS"

begin_test "second reading vs shell: the programs really ran"
[ "${N:-0}" -eq 200 ] && [ "${MARKS:-0}" -gt 200 ] && [ "${BROKEN:-200}" -lt 20 ] && pass || fail "programs=$N markers=$MARKS errors=$BROKEN"
begin_test "second reading vs shell: every command the shell ran is a segment"
[ "${MISS:-x}" = 0 ] && pass || fail "$MISS programs with a miss"
begin_test "second reading vs shell: quoted text never becomes a command"
[ "${FALSE:-x}" = 0 ] && pass || fail "$FALSE programs"

report
