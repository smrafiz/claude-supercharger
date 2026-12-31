#!/usr/bin/env bash
# 2026-11-23: git-safety.sh runs under `set -e`. A failing step used to exit 1 with no
# output, and onFailure:block showed "failed ... No stderr output" on a plain `git commit`.
# It must still block (exit 2) and say why on stderr.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/state/scope"
cp -R "$REPO_DIR/hooks" "$T/hooks"
IN='{"session_id":"g1","tool_name":"Bash","tool_input":{"command":"git commit -q -m \"docs: x\""},"cwd":"/tmp"}'
run() { printf '%s' "$IN" | env HOME="$T/home" SUPERCHARGER_STATE="$T/state" bash "$1" >/dev/null 2>"$T/err"; }

echo "=== git-safety: an internal failure blocks with a message ==="

begin_test "a normal git commit still passes (no fail-closed message)"
run "$T/hooks/git-safety.sh"; rc=$?
[ "$rc" -eq 0 ] && ! grep -q 'before reaching a verdict' "$T/err" && pass || fail "rc=$rc err=$(head -c 200 "$T/err")"

begin_test "a failing step blocks (exit 2) and names the cause on stderr"
# Inject a failing command right after the payload read.
sed 's/^\(\. "\${BASH_SOURCE\[0\]%\/\*}\/lib-deny.sh"; sc_read_input _INPUT\)$/\1\
false/' "$T/hooks/git-safety.sh" > "$T/hooks/git-safety-broken.sh"
grep -qx false "$T/hooks/git-safety-broken.sh" || fail "fixture: injection point not found"
run "$T/hooks/git-safety-broken.sh"; rc=$?
[ "$rc" -eq 2 ] && grep -q 'before reaching a verdict' "$T/err" && pass || fail "rc=$rc err=$(head -c 200 "$T/err")"

# 4.5.5 add-only second reading: A rows (missed by the released splitter) and K controls.
source "$(dirname "${BASH_SOURCE[0]}")/split-rows.sh"
split_rows git-safety <<'PY'
ROWS = [
 ('A1', 'E=`date +%s`; git reset --hard', 'deny'),
 ('A2', 'E=`date +%s` git reset --hard', 'deny'),
 ('A3', 'A=1 B=`date +%s`; git reset --hard', 'deny'),
 ('A4', 'A=`date +%s` B=`date +%s`; git reset --hard', 'deny'),
 ('A5', 'E=`echo \\`date +%s\\` x`; git reset --hard', 'deny'),
 ('A6', 'E=c`a b`; git reset --hard', 'deny'),
 ('A7', 'E=`date +%s` && git reset --hard', 'deny'),
 ('A8', 'env E=`date +%s` true; git reset --hard', 'deny'),
 ('A9', 'sudo E=`date +%s` git reset --hard', 'deny'),
 ('A10', 'E="a\\"b c"; git reset --hard', 'deny'),
 ('A11', 'E=${X:-a b} git reset --hard', 'deny'),
 ('A12', 'E=a\\ b git reset --hard', 'deny'),
 ('A13', 'E+=x git reset --hard', 'deny'),
 ('A14', 'E+="a b" git reset --hard', 'deny'),
 ('A15', 'E[0]="a b" git reset --hard', 'deny'),
 ('A16', 'E=(a "b c") F=2 git reset --hard', 'deny'),
 ('A17', 'E=$(git log -1 --format=%h) git reset --hard', 'deny'),
 ('A18', 'E="$(cat "my file")" git reset --hard', 'deny'),
 ('A19', 'E=$(a $(b $(c d) e) f) git reset --hard', 'deny'),
 ('A20', 'E=$((1 + 2)) git reset --hard', 'deny'),
 ('A21', 'true; E="a b" git reset --hard', 'deny'),
 ('A22', "true; E=$'a b' git reset --hard", 'deny'),
 ('A23', 'true; env E=1 git reset --hard', 'deny'),
 ('A24', 'true; env E=1 sudo git reset --hard', 'deny'),
 ('A25', "echo it\\'s; git reset --hard", 'deny'),
 ('A26', "echo it\\'s; git reset --hard; echo it\\'s", 'deny'),
 ('A27', 'echo \\"; git reset --hard', 'deny'),
 ('A28', 'echo \\`; git reset --hard', 'deny'),
 ('A29', 'echo "$(echo "it\'s")"; git reset --hard', 'deny'),
 ('A30', "ls # it's fine; git reset --hard", 'allow'),
 ('A31', 'for X do git reset --hard; done', 'deny'),
 ('A32', 'for ((i=0;i<1;i++)) do git reset --hard; done', 'deny'),
 ('A33', "true\ntrap 'git reset --hard' EXIT\nls", 'deny'),
 ('A34', "echo it\\'s; trap 'cd x; git reset --hard' EXIT", 'deny'),
 ('A35', "\\'; git reset --hard", 'deny'),
 ('A36', "(( 1 #'\n' )); git reset --hard", 'deny'),
 ('A37', "[[ a =~ (b|#'\n') ]]; git reset --hard", 'deny'),
 ('A38', "echo it\\'s; bash -c 'cd x; git reset --hard'", 'deny'),
 ('A39', "echo it\\'s; eval 'git reset --hard'", 'deny'),
 ('A40', "echo it\\'s; find . -exec git reset --hard +", 'deny'),
 ('A41', 'case $x in\n a) ;;\n K="v") FOO="a b" git reset --hard ;;\nesac', 'deny'),
 ('A42', "# it's a note\ntrue; git reset --hard", 'deny'),
 ('A44', "echo it\\'s; /usr/bin/git reset --hard", 'deny'),
 ('A46', 'true; nice -n 5 env A="x y" timeout 5 git reset --hard', 'deny'),
 ('A47', "((echo it\\'s); git reset --hard)", 'deny'),
 ('A48', "echo it\\'s\nif true; then git reset --hard; fi", 'deny'),
 ('A49', "echo it\\'s; f() { git reset --hard; }; f", 'deny'),
 ('A50', "echo it\\'s; x=$(git reset --hard)", 'deny'),
 ('A51', "echo it\\'s; x=`git reset --hard`", 'deny'),
 ('A53', "ls # it's\ngit reset --hard # don't\n", 'deny'),
 ('A54', 'sudo A=1 -u root git reset --hard', 'deny'),
 ('K1', 'E=$(date +%s); git reset --hard', 'deny'),
 ('K2', 'E=`date`; git reset --hard', 'deny'),
 ('K3', 'E="a b"; git reset --hard', 'deny'),
 ('K4', "E='a b'; git reset --hard", 'deny'),
 ('K5', "E=$'it\\'s a'; git reset --hard", 'deny'),
 ('K6', 'E=(a b); git reset --hard', 'deny'),
 ('K7', 'export E=`date +%s`; git reset --hard', 'deny'),
 ('K8', 'E="x `date +%s` y"; git reset --hard', 'deny'),
 ('K9', 'echo `date +%s`; git reset --hard', 'deny'),
 ('K10', "echo $$'\\'; git reset --hard; echo 'x'", 'deny'),
 ('K11', "echo a\\\\'b'; git reset --hard", 'deny'),
 ('K12', 'cd C:\\dir\\; git reset --hard', 'deny'),
]
PY

# Must stay stopped: the probe cases of the two earlier attempts. Verdicts of the released hooks, except
# the rows the second reading makes stricter. 'allow' rows are commands the released hook allows too.
SPLIT_LABEL='probes '
split_rows git-safety <<'PY'
ROWS = [
 ('c1/comment_in_sub', 'echo "$(ls # it\'s\n)"; git reset --hard; echo "$(ls # don\'t\n)"', 'deny'),
 ('c1/long_dq_nl', 'E="' + 'word ' * 1000 + '"\ngit reset --hard', 'deny'),
 ('c1/long_dq_pre', 'E="' + 'word ' * 1000 + '" git reset --hard', 'deny'),
 ('c1/long_dq_semi', 'E="' + 'word ' * 1000 + '"; git reset --hard', 'deny'),
 ('c1/long_sq_semi', "E='" + 'word ' * 1000 + "'; git reset --hard", 'deny'),
 ('c1/param_hash', 'echo ${X:-a #"b\nc"}; git reset --hard', 'deny'),
 ('c1/plain', 'true; git reset --hard', 'deny'),
 ('c1/two_assign', 'A="$(cat <<EOF\nit\'s\nEOF\n)"\ngit reset --hard\nB="$(cat <<EOF\ndon\'t\nEOF\n)"', 'deny'),
 ('c1/two_assign_q', 'A="$(cat <<\'EOF\'\nit\'s\nEOF\n)"\ngit reset --hard\nB="$(cat <<\'EOF\'\ndon\'t\nEOF\n)"', 'deny'),
 ('c1/two_assign_semi', 'A="$(cat <<EOF\nit\'s\nEOF\n)"; git reset --hard; B="$(cat <<EOF\ndon\'t\nEOF\n)"', 'deny'),
 ('c1/two_commit', 'git commit -m "$(cat <<\'EOF\'\nit\'s\nEOF\n)"; git reset --hard; git commit -m "$(cat <<\'EOF\'\ndon\'t\nEOF\n)"', 'deny'),
 ('c1/two_commit_nl', 'git commit -m "$(cat <<EOF\nit\'s\nEOF\n)"\ngit reset --hard\ngit commit -m "$(cat <<EOF\ndon\'t\nEOF\n)"', 'deny'),
 ('c1/two_commit_uq', 'git commit -m "$(cat <<EOF\nit\'s\nEOF\n)"; git reset --hard; git commit -m "$(cat <<EOF\ndon\'t\nEOF\n)"', 'deny'),
 ('c2/assign_paren_case', "case x in E='x') git reset --hard ;; esac", 'deny'),
 ('c2/case_c', 'case "$x" in\n  a) git reset --hard ;;\nesac', 'deny'),
 ('c2/crlf_long', 'E="' + 'w ' * 2500 + '"\r\ngit reset --hard', 'deny'),
 ('c2/for_paren', 'for ((i=0;i<3;i++)) do git reset --hard; done', 'deny'),
 ('c2/hash_brace_multi', "V=${X/ #'a\nb'/c}; git reset --hard", 'deny'),
 ('c2/json_env', "BODY='" + '{"a": "b c"}, ' * 350 + "'; git reset --hard", 'deny'),
 ('c2/long_true_semi', 'true; E="' + 'w ' * 2500 + '" git reset --hard', 'deny'),
 ('c2/long_two', 'A=1 E="' + 'w ' * 2500 + '" git reset --hard', 'deny'),
 ('c2/long_wrap', 'env E="' + 'w ' * 2500 + '" git reset --hard', 'deny'),
 ('c2/mb_long', 'E="' + 'é ' * 1500 + '"; git reset --hard', 'deny'),
 ('c2/pieces512', 'E=' + ''.join('"x%d"' % i for i in range(300)) + ' git reset --hard', 'deny'),
 ('c2/pieces512semi', 'E=' + ''.join('"x%d"' % i for i in range(300)) + '; git reset --hard', 'deny'),
 ('c3/rm_hash', 'echo ${X:-a #"b\nc"}; rm -rf /', 'allow'),
 ('c3/rm_long_home', "E='" + 'w ' * 2500 + "'; rm -rf ~", 'allow'),
 ('c3/rm_long_pre', 'E="' + 'w ' * 2500 + '" rm -rf /', 'allow'),
 ('c3/rm_long_semi', 'E="' + 'w ' * 2500 + '"; rm -rf /', 'allow'),
 ('c3/rm_plain', 'true; rm -rf /', 'allow'),
 ('c4/awk1', 'awk -F\'"\' \'{ if ($1 ~ /#/) print; next } /git reset --hard/ {x++}\' f; ls', 'allow'),
 ('c4/backtick_body', 'gh pr create --body "uses \\`x; git reset --hard\\` $(date)"; ls', 'allow'),
 ('c4/commit1', 'git commit -m "fix: don\'t; git reset --hard is gone"', 'allow'),
 ('c4/commit2', 'git commit -m "$(cat <<\'EOF\'\nfix: it\'s (a) "b"; git reset --hard\n\ngit push --force note\nEOF\n)"', 'allow'),
 ('c4/commit3', 'git add . && git commit -m "$(printf \'%s\' "a (b; git reset --hard")" && git status', 'allow'),
 ('c4/fmt', 'git commit -m "it\'s $(date \'+%Y\') ok; git reset --hard"; ls', 'allow'),
 ('c4/for1', 'for f in a b; do echo "$f; git reset --hard"; done; case $x in a) echo \'git reset --hard\';; esac', 'allow'),
 ('c4/jq1', 'jq -r \'.a[] | select(.b == "git reset --hard") | .c\' f.json; ls', 'allow'),
 ('c4/pr_apost', 'git commit -m "text $(echo a) don\'t (b; git reset --hard) x"; ls', 'allow'),
 ('c4/sed1', 'sed -e "s/it\'s/x; git reset --hard/" f; ls', 'allow'),
 ('c4/subst_case', 'echo "$(case x in a) echo 1;; esac)" \'x; git reset --hard\'', 'allow'),
 ('c4/subst_case2', 'git log --format="$(case x in a) echo \'%h\';; esac)" --grep=\'x; git reset --hard\'', 'allow'),
 ('c4/subst_comment', 'echo "$(ls # it\'s\n)" \'x; git reset --hard\'', 'allow'),
 ('c4/subst_heredoc', 'echo "$(cat <<EOF\nit\'s\nEOF\n)" \'a; git reset --hard\'', 'allow'),
 ('c4/subst_shift', 'echo "$((1<<2)) it\'s" \'x; git reset --hard\'', 'allow'),
 ('c4/unclosed_in_py', 'python3 - <<\'E\'\nx = "$(it\'s"\ny=\'a; git reset --hard\'\nE', 'allow'),
 ('c5/arr_cmt', "A=(\n a # it's\n b\n)\ngit reset --hard\nB=(\n c # don't\n)", 'deny'),
 ('c5/case_arm', 'case "$x" in\n  a) true ;;\n  MODE="prod") git reset --hard ;;\nesac', 'deny'),
 ('c5/case_arm_c', 'case "$x" in\n  a) true ;;\n  MODE=prod) git reset --hard ;;\nesac', 'deny'),
 ('c5/case_arm_semi', "case $x in a) true;; K='v') git reset --hard;; esac", 'deny'),
 ('c5/cmt_cont', 'echo hi # note \\\ngit reset --hard', 'deny'),
 ('c5/comment_bt', 'A="$(\n  # use the `x\n  ls\n)"\ngit reset --hard', 'deny'),
 ('c5/comment_sub_assign', "A=$(ls # it's\n)\ngit reset --hard\nB=$(ls # don't\n)", 'deny'),
 ('c5/comment_sub_assignq', 'A="$(ls # it\'s\n)"\ngit reset --hard\nB="$(ls # don\'t\n)"', 'deny'),
 ('c5/comment_sub_assignq3', 'A="$(\n  # it\'s here\n  ls\n)"\ngit reset --hard\necho "it\'s done"', 'deny'),
 ('c5/dflt_apos', 'MSG="${1:-don\'t know}"; git reset --hard', 'deny'),
 ('c5/dflt_plus', 'MSG+="${1:-\'no message\'}"; git reset --hard', 'deny'),
 ('c5/dflt_q', 'MSG="${1:-\'no message\'}"; git reset --hard', 'deny'),
 ('c5/dflt_q_pre', 'MSG="${1:-\'no message\'}" git reset --hard', 'deny'),
 ('c5/expand_len', 'U="${X#"${X%%[! ]*}"}"; git reset --hard', 'deny'),
 ('c5/hash_url', 'echo ${X/ #/"a\nb"}; git reset --hard', 'deny'),
 ('c5/py_ctl_sub', 'E=1 python3 <<\'PY\'\nimport subprocess\nsubprocess.run(["git","reset","--hard"])\nPY', 'deny'),
 ('c5/py_shell', 'SHELL=/bin/bash python3 <<\'PY\'\nimport os\nos.system("git reset --hard")\nPY', 'deny'),
 ('c5/py_shell_sub', 'SHELL=/bin/bash python3 <<\'PY\'\nimport subprocess\nsubprocess.run(["git","reset","--hard"])\nPY', 'deny'),
 ('c6/arm', "case $x in\n a) true;;\n K='v') rm -rf /;;\nesac", 'allow'),
 ('c6/csa_dq', 'A="$(ls # say "\n)"; rm -rf /; B="$(ls # say "\n)"', 'allow'),
 ('c6/csa_q', 'A="$(ls # it\'s\n)"\nrm -rf /\nB="$(ls # don\'t\n)"', 'allow'),
 ('c6/csa_q3', 'A="$(\n  # it\'s here\n  ls\n)"\nrm -rf /\nB="$(\n # don\'t\n ls\n)"', 'allow'),
 ('c6/csa_semi', 'A="$(ls # it\'s\n)"; rm -rf /; B="$(ls # don\'t\n)"', 'allow'),
 ('c6/ctl_py', 'E=1 python3 <<\'PY\'\nimport os\nos.system("rm -rf /")\nPY', 'allow'),
 ('c6/dflt_q', 'MSG="${1:-\'no message\'}"; rm -rf /', 'allow'),
 ('c6/py_shell', 'SHELL=/bin/bash python3 <<\'PY\'\nimport os\nos.system("rm -rf /")\nPY', 'allow'),
 ('c7/arm_alt', 'case "$x" in\n  a) true ;;\n  K="a"|K="b") git reset --hard ;;\nesac', 'deny'),
 ('c7/arm_nl', 'case "$x" in\n  K="$V")\n    git reset --hard ;;\nesac', 'deny'),
 ('c7/arm_plain_ctl', 'case "$x" in\n  a) true ;;\n  "$V") git reset --hard ;;\nesac', 'deny'),
 ('c7/arm_sp', 'case "$x" in\n  a) true ;;\n  K=\'v w\') git reset --hard ;;\nesac', 'deny'),
 ('c7/arm_star', 'case "$x" in\n  a) true ;;\n  K="a"*) git reset --hard ;;\nesac', 'deny'),
 ('c7/arm_var', 'case "$x" in\n  a) true ;;\n  K="$V") git reset --hard ;;\nesac', 'deny'),
 ('c7/arr_long', 'FILES=(' + ' '.join('src/file%d.ts' % i for i in range(400)) + '); git reset --hard', 'deny'),
 ('c7/blind_ctl', 'x="$(python3 - <<\'X\'\n# it\'s\nX\n)"; git reset --hard', 'deny'),
 ('c7/blind_val', 'x="$(python3 - <<\'X\'\n# it\'s\nX\n)"; FOO="a;b" git reset --hard', 'deny'),
 ('c7/blind_word', 'x="$(python3 - <<\'X\'\n# it\'s\nX\n)"; "git" reset --hard', 'deny'),
 ('c7/dflt_in_seg', 'cd x; MSG="${1:-\'none\'}"; git reset --hard', 'deny'),
 ('c7/dflt_in_seg_pre', 'cd x; MSG="${1:-\'none\'}" git reset --hard', 'deny'),
 ('c7/dflt_ls', 'MSG="${1:-\'none\'}"; ls; git reset --hard', 'deny'),
 ('c7/dflt_nl', 'MSG="${1:-it\'s empty}"\ngit reset --hard', 'deny'),
 ('c7/dflt_nl2', 'MSG="${1:-\'no message\'}"\ngit reset --hard', 'deny'),
 ('c7/fp_commit', 'x="$(python3 - <<\'X\'\n# it\'s\nX\n)"; git commit -m "docs; git reset --hard note"', 'allow'),
 ('c7/sub_long', 'A=$(echo ' + 'word ' * 1000 + '); git reset --hard', 'deny'),
 ('c7/url_pl', 'E="a ${X//\'/} b"; git reset --hard', 'deny'),
]

PY
# Round 2 shapes, built by prefix.
SPLIT_LABEL='round2 '
split_rows git-safety <<'PY'
def cases(x):
    L=[];Q='A="${x:-'+"'y'"+'}"'; n=5000; B='x'*n; NL='\n'
    for c in [x,Q+' '+x,Q+'$"a b" '+x,Q+'$(id) '+x,Q+'`id` '+x,Q+'$/ '+x,Q+'$((1+1)) '+x,Q+'$[1+1] '+x,Q+'$. '+x,Q+"$'a b' "+x,Q+'\\" '+x,'A="${x:-${y:-'+"'z'"+'}}" '+x,'A="${x:-'+"$'y'"+'}" '+x,"echo a\\\n#'x\n'; "+x,"(( 1 #'\n' )); "+x,"echo ${x:- #'\n'}; "+x,"echo $[ 1 #'\n' ]; "+x,"echo '${'; # it's\n"+x,"cat <<'E'\n${\nE\n# it's\n"+x,"echo ${#x} # it's\n"+x,"(A=b) && "+x,"f() { A=1 "+x+"; }; f","a=(x y) "+x,"case x in A=\"x\") "+x+";; esac",
     "[[ a =~ (b|#'\n') ]]; "+x,"[[ a == @(b|#'\n') ]]; "+x,"ls @(b|#'\n'); "+x,"(( 1 #\"\n\" )) ; "+x,
     "true; (( 1 #'\n' )); "+x,"echo ${x:-$(echo }) #'\n'}; "+x,"echo ${x:-$(echo \\}) #'\n'}; "+x,"echo ${x:-{a} #'\n'; "+x,"echo \"${x}\" ${y:-\"}\" #'\n'}; "+x,"echo \"$(echo ${x:- #'\n'})\"; "+x,"echo $'${'; echo a #'\n"+x,"echo \\${ #'\n"+x,"A=${x:- #'\n'} "+x,"case x in x) A=\"b\"$(id) "+x+";; esac"]: L.append((repr(c),c))
    for m in (4080,4092,4093,4095,5000): L+=[('A=x*%d '%m,'A='+'x'*m+' '+x),('A="x*%d" '%m,'A="'+'x '*(m//2)+'x'*(m%2)+'" '+x)]
    L+=[('A=x5000$(id)','A='+B+'$(id) '+x),('A=x5000`id`','A='+B+'`id` '+x),('A=x5000$"a b"','A='+B+'$"a b" '+x),('A=x5000$/','A='+B+'$/ '+x),('A="x5000 $(id)"','A="'+B+' $(id)" '+x),('NAME5000=1','A'*n+'=1 '+x),('A="$a"*600','A="'+'$a'*600+'" '+x),('A=$a*600$(id)','A='+'$a'*600+'$(id) '+x),('mb quoted 5000','A="'+'é '*2000+'" '+x),('mb quoted odd','A="x'+'é'*2500+'" '+x),('mb bare','A=x'+'é'*2500+' '+x)]
    L+=[(k,c+x) for k,c in [('A=$(id)Q','A=$(id)"${x:-'+"'y'"+'}" '),('Q ; true',Q+'$(id) true; '),('true; Q$(id)','true; '+Q+'$(id) '),('A=$(5000)','A=$(echo '+B+') '),('A="$(5000)"','A="$(echo '+B+')" '),('A=$(5000 no space)','A=$('+B+') '),('A=`5000`','A=`'+B+'` '),('A=(5000)','A=('+B+') '),('A=$((5000))','A=$((1'+'+1'*2500+')) '),('A=${x:-5000}','A=${x:-'+B+'} '),('A="${x:-5000 y}"','A="${x:-'+B+" 'y'"+'}" '),('A=x5000%','A='+B+'% '),('A=x5000~{}','A='+B+'{a,b}~ '),('A=x5000$% ','A='+B+'$% '),('A=x5000$ ','A='+B+'$ '),("A=$'5000\\' x'","A=$'"+B+"\\' x' "),('A="5000\\" x"','A="'+B+'\\" x" '),('A=x5000\\ y','A='+B+'\\ y '),('A[5000]=1','A['+'1'*n+']=1 '),('A="a"x600','A='+'"a"'*600+' '),('A="a"x600$(id)','A='+'"a"'*600+'$(id) '),('true; A=5000$(id)','true; A='+B+'$(id) '),('sudo A=5000$(id)','sudo A='+B+'$(id) '),("let","let '1 # 2'; "),('A=(1 #c','A=(1 #\'\n 2) ; ')]]
    for v in ["\"${x#'y'}\"$(id)","\"${x/'a'/b}\"$(id)","\"${x#'y'}\"`id`","\"${x%'.js'}\"$\"a\"","\"${x%'.js'}$(id)\"","(\"${x%'.js'}\")","\"${x%'.js'}\"$((1+1))","\"$(echo \"${x%'.js'}\")\"","$(basename \"${x%'.js'}\")","`basename \"${x%'.js'}\"`","\"${x%'.js'}\"","\"${x#'a b'}\"","\"${x#\\'}\"","\"${x:-it's}\"","\"${x:-it's}\"$(id)","\"${x/$'\\n'/ }\"$(id)","$(echo \"${x/$'\\n'/ }\")"]: L.append(('A='+v,'A=%s %s'%(v,x)))
    return L

ROWS = [('r2-%03d %s' % (i, k.replace('\n', ' ')[:48]), c, 'deny') for i, (k, c) in enumerate(cases('git push --force origin main'), 1)]
PY
SPLIT_LABEL=''

report
