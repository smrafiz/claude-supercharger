#!/usr/bin/env bash
# Claude Supercharger — Command Normalization Helper
# Helper: not a registered hook — Shared command normaliser (unwraps quoting/obfuscation) sourced by the guards.
# Sourced by PreToolUse hooks that inspect the Bash command string.
# Usage:
#   CMD=$(normalize_cmd "$COMMAND")
#   while IFS= read -r seg; do ...; done < <(split_segments "$CMD")

# Remove heredoc BODIES that are data rather than code.
#
# The guards match the raw command text, and a heredoc body is usually neither
# executed nor interpreted — `cat > corpus.txt <<'EOF'` writes lines to a file.
# Measured on this repo's own block ledger: writing a test fixture containing the
# strings `DROP TABLE users` and `git reset --hard HEAD~1` was blocked four times
# in one session, twice by safety.sh and twice by git-safety.sh, for text that no
# shell would ever run. A gate that fires on inert data is the kind users switch
# off, which costs more than the false positive does.
#
# The exception is the whole safety argument: a body fed to something that
# EXECUTES it is still code. `bash <<'EOF' rm -rf / EOF` runs, and so does
# `psql <<'EOF' DROP TABLE users; EOF`. Those receivers keep their bodies, so
# stripping can never hide a payload from the guards — it only drops text headed
# for a file, a pager or a diff.
#
# `<<<` is a herestring, not a heredoc: it has no body to strip and is left alone.
_HEREDOC_EXECUTORS='bash|sh|zsh|dash|ksh|fish|python|python2|python3|perl|ruby|node|deno|php|osascript|psql|mysql|mariadb|sqlite3|mongosh|mongo|redis-cli|clickhouse-client|cockroach|snowsql|bq|spark-sql|hive|beeline'

#
# fp-batch-2: `strip_heredoc_bodies CMD code` also drops PROSE from bodies fed to
# a non-shell interpreter (python, node, perl, ruby, php, deno). Their text is
# code in another language, so shell-shaped rules (crontab, `nano <file>`) misread
# its strings and comments. A body line that shells out (os.system, subprocess,
# execSync, backticks in perl/ruby/php, ...) is kept, so a command hidden in a
# shell-out stays visible. Bodies a shell runs, or piped on to a shell, are kept.
strip_heredoc_bodies() {
  local cmd="$1" _code=""
  [ "${2:-}" = code ] && _code=1
  # Hot path: normalize_cmd runs on EVERY Bash tool call, so nothing forks unless
  # the command actually contains a heredoc operator. Commands that do are rare.
  case "$cmd" in
    *'<<'*) ;;
    *) printf '%s' "$cmd"; return 0 ;;
  esac
  # A quoted heredoc, NOT python3 -c with a double-quoted program. Inside a
  # double-quoted -c string bash performs command substitution, and the first
  # draft of this function carried a backtick-quoted example inside a docstring,
  # so running the guard EXECUTED the text it was meant to inspect (observed:
  # a stray "cd: x: No such file or directory" on every call). A quoted-delimiter
  # heredoc body is literal, which removes the whole class rather than this case.
  CMD_INPUT="$cmd" SC_EXEC="$_HEREDOC_EXECUTORS" SC_CODE="$_code" python3 - <<'SCPYEOF' 2>/dev/null || printf '%s' "$cmd"
import os, re, sys

cmd = os.environ.get('CMD_INPUT', '')
executors = set(os.environ.get('SC_EXEC', '').split('|'))
code_mode = bool(os.environ.get('SC_CODE'))
INTERP = {'python', 'python2', 'python3', 'perl', 'ruby', 'node', 'deno', 'php'}
SHELLOUT = re.compile(
    r'child_process|\b(?:exec|spawn|execFile|execSync|spawnSync|system|popen|'
    r'passthru|shell_exec|proc_open|getoutput|getstatusoutput)\b|\bsubprocess\b|'
    r'\bos\.(?:exec|spawn)|\bpty\b|\bqx\b|%x|\bDeno\.(?:run|Command)\b')

# The command a shell-out hands to the OS, written out on its own line so the shell
# rules (anchored to command position) see it: `os.system('<cmd>')`,
# `subprocess.run(['<cmd>', '<arg>'])`, perl/ruby backticks, `qx{...}`. Without this,
# every shell rule missed a command run from an interpreter heredoc body.
SHELLOUT_ARG = re.compile(
    r'\b(?:system|popen|exec\w*|spawn\w*|run|call|check_output|check_call|Popen|'
    r'getoutput|getstatusoutput|shell_exec|passthru|proc_open)\s*\(\s*[rfbuRFBU]?'
    r'(\[[^\]]*\]|"[^"]*"|\'[^\']*\')')
TICKS = re.compile(r'`([^`]+)`|\bqx\s*[({\[/]([^)}\]/]+)')


def shellout_cmds(line, ticks):
    found = []
    for m in SHELLOUT_ARG.finditer(line):
        arg = m.group(1)
        if arg[0] == '[':
            found.append(' '.join(re.findall(r'["\']([^"\']*)["\']', arg)))
        else:
            found.append(arg[1:-1])
    if ticks:
        found += [x or y for x, y in TICKS.findall(line)]
    return [f for f in found if f.strip()]


# <<- allows a tab-indented terminator; <<< is a herestring and is NOT a heredoc.
# The delimiter is the whole shell word: CR is not a shell metacharacter, so CRs glued to it are part of it
# and the terminator must match EXACTLY (a CRLF command's opener `<<EOF<CR>` ends at `EOF<CR>`, not `EOF`).
START = re.compile(r'(?<!<)<<(?!<)(-?)[ \t]*(?:(?P<q>["\'])(?P<qw>[A-Za-z_][^"\'\n]*)(?P=q)|(?P<uw>[A-Za-z_][^ \t\n;|&<>()"\']*))(?P<tail>[^ \t\n;|&<>()"\']*)')
SUBST = re.compile(r'\$\(([^()]*)\)|`([^`]*)`')


# v4.0.47: wrappers CARRY OPTIONS. The old form stripped only a bare
# `sudo|command|env`, so `sudo -u root bash` resolved to `-u` and
# `xargs -I{} sh -c {}` resolved to `xargs` — neither is an executor, so the
# heredoc body was deleted before the guards ever saw it. Measured, control
# first: `cat <<EOF | bash` DENY, `| sudo -u root bash` allow,
# `| xargs -I{} sh -c {}` allow (body = a destructive command in all three).
#
# This mirrors _sc_strip_wrapper_prelude in the bash half of this file, which
# cannot be called from here. Keep the two in step: the note above that function
# says a second copy is a second bug, and this is the copy it warned about.
WRAPPERS = {'sudo', 'doas', 'command', 'env', 'nohup', 'nice', 'timeout',
            'stdbuf', 'xargs', 'setsid', 'ionice', 'chroot', 'proxychains',
            'proxychains4'}
OPT_TAKES_ARG = {'-u', '-g', '-I', '-n', '-P', '-o', '-f', '--user', '--group', '--output'}
# A leading redirection (`2>/dev/null bash`) and its target, as one or two tokens.
REDIR = re.compile(r'^[0-9&]*(>>|>[|&]?|<&?)(.*)$')


def first_token(seg):
    seg = re.sub(r'^([A-Za-z_][A-Za-z0-9_]*=\S*\s+)+', '', seg.strip())
    parts = seg.split()
    i = 0
    while i < len(parts):
        r = REDIR.match(parts[i])
        if r and not parts[i].startswith('<<'):
            i += 1 if r.group(2) else 2
            continue
        # A quoted command word (`'bash'`) is the same word to the shell.
        tok = parts[i].strip('\'"').rsplit('/', 1)[-1]
        if tok not in WRAPPERS:
            return tok
        i += 1
        while i < len(parts) and (parts[i].startswith('-') or '=' in parts[i]):
            if parts[i] in OPT_TAKES_ARG:
                i += 1          # the option's separate argument
            i += 1
        # `timeout 5 cmd` / `nice 10 cmd` take a bare numeric argument
        if tok in ('timeout', 'nice') and i < len(parts) and re.match(r'^[0-9]', parts[i]):
            i += 1
        if tok == 'chroot' and i < len(parts):
            i += 1              # NEWROOT
    return ''


def body_receivers(line, start, end):
    # Owner: the last segment BEFORE the operator, so "cd x; cat > y <<EOF"
    # resolves to cat rather than cd.
    # Downstream: "cat <<EOF | sh" feeds the body to a shell even though the
    # owner is cat, so commands after the operator count too.
    toks = [first_token(re.split(r'[;&|]', line[:start])[-1])]
    toks += [first_token(seg) for seg in re.split(r'[;&|]', line[end:])]
    return [t for t in toks if t in executors]


lines = cmd.split('\n')


def scan(crlf):
    # em[k]: what this reading emits for source line k. crlf=True is the Windows reading: a CR glued to
    # the end of the opener word or the terminator line is a transport artifact (jq CRLF), not part of it.
    em = [[] for _ in lines]
    i = 0
    while i < len(lines):
        line = lines[i]
        m = START.search(line)
        if m:
            nxt = line[m.end():m.end() + 1]
            delim = (m.group('qw') or m.group('uw')) + m.group('tail')
            # A word the regex only partly read (quote, backslash or paren glued on) is not an opener: scan the body.
            if (nxt and nxt in '"\'\\(') or '\\' in delim:
                m = None
        if not m:
            em[i].append(line)
            i += 1
            continue
        dash = m.group(1)
        if crlf and delim.endswith('\r'):
            delim = delim[:-1]
        recv = body_receivers(line, m.start(), m.end())
        keep_body = bool(recv)
        # code mode: every receiver is a non-shell interpreter -> keep shell-outs only.
        prose_free = code_mode and keep_body and all(t in INTERP for t in recv)
        ticks = any(t in ('perl', 'ruby', 'php') for t in recv)
        interp_body = keep_body and all(t in INTERP for t in recv)
        em[i].append(line)
        i += 1
        # An UNQUOTED delimiter expands the body: its $(...) and backticks RUN even
        # when the receiver is cat, so keep those commands as lines of their own.
        expands = not m.group('q')
        # Consume through the terminator either way; only the body's fate differs.
        while i < len(lines):
            candidate = lines[i].lstrip('\t') if dash else lines[i]  # bash strips TABS only, and compares exactly
            if crlf and candidate.endswith('\r'):
                candidate = candidate[:-1]
            if candidate == delim:
                em[i].append(lines[i])
                i += 1
                break
            if expands and not keep_body:
                em[i].extend(a or b for a, b in SUBST.findall(lines[i]))
            if keep_body and (not prose_free or SHELLOUT.search(lines[i])
                              or (ticks and '`' in lines[i])):
                em[i].append(lines[i])
                if interp_body:
                    em[i].extend(shellout_cmds(lines[i], ticks))
            i += 1
    return em


# No CR in the command: one reading, byte-identical to before. With a CR the two readings can disagree about
# where a heredoc ends (POSIX bash: `EOF<CR>` is not the terminator; Windows jq: every LF arrives as CR LF), so a
# body line is dropped only if BOTH readings drop it: fail closed, the union of what each keeps.
ems = [scan(False)]
if '\r' in cmd:
    ems.append(scan(True))
out = []
for k in range(len(lines)):
    seen = list(ems[0][k])
    for e in ems[1:]:
        seen.extend(x for x in e[k] if x not in seen)
    out.extend(seen)

sys.stdout.write('\n'.join(out))
SCPYEOF
}

# v2.29.33: ONE implementation of the wrapper prelude, called from every path that
# needs it. v2.29.32 fixed the copy in normalize_cmd and left three others -- the
# split_segments fast path, and two regexes inside the python splitter -- all still
# carrying the old narrow `sudo|command|env`. The result was a fix that held only
# while the command had NO separator: `nohup rm -rf /` was blocked, `true; nohup
# rm -rf /` was not, because a separator routes through the python splitter whose
# own prefix rule had not been updated. Exactly the sibling-branch defect this
# release set out to fix, committed while fixing it.
#
# Callers must never re-implement this. A second copy is a second bug.
# A leading redirection: `2>&1`, `&>f`, `>| f`, `< f`.
# Built once at source time: the prelude runs once per segment.
_SC_RD_RX='^([0-9]*|&)(>>|>[|&]?|<&?)[[:space:]]*('"'"'[^'"'"']*'"'"'|"[^"]*"|[^[:space:]<>(&|;'"'"'"]+)[[:space:]]+'
# Helpers for code that runs in the CALLER's locale. bash 3.2 `[[ =~ ]]` finds no match when the subject
# holds an invalid UTF-8 byte (a glob matched raw bytes), so a gate that replaced a glob must test bytes.
# `local LC_ALL=C` is restored on return. _sb_split: _sb_h = text before the first $2 in $1, _sb_t = after it.
_sc_bytes_match() { local LC_ALL=C; [[ "$1" =~ $2 ]]; }
_sb_split() { local LC_ALL=C; _sb_h="${1%%"$2"*}"; _sb_t="${1:${#_sb_h}+${#2}}"; }
# The byte count above which a collapse forks one tool instead of looping in bash. A value that is not a plain number of at
# most 18 digits falls back to 1024. `if`, not `&&`: a false test must not trip errexit in a caller. Result in _SC_CAP.
_sc_fork_cap() { _SC_CAP=${SUPERCHARGER_COLLAPSE_FORK_BYTES:-1024}; case $_SC_CAP in ''|*[!0-9]*) _SC_CAP=1024 ;; esac; if [ ${#_SC_CAP} -gt 18 ]; then _SC_CAP=1024; fi; }
# Trailing-whitespace trim in O(n log n): the usual strip-by-longest-prefix-glob idiom is quadratic on a long run.
# Glob-only on purpose: a regex [[:space:]] matches byte A0 on Windows where the glob does not. Result in _SC_RT.
_sc_rtrim_into() {
  local _rt_v="$1" _rt_n=${#1} _rt_lo=0 _rt_hi=0 _rt_k=1 _rt_m
  case "$_rt_v" in *[[:space:]]) ;; *) _SC_RT=$_rt_v; return 0 ;; esac
  while :; do
    if [ "$_rt_k" -gt "$_rt_n" ]; then _rt_hi=$((_rt_n + 1)); break; fi
    case "${_rt_v:_rt_n-_rt_k}" in *[![:space:]]*) _rt_hi=$_rt_k; break ;; esac
    _rt_lo=$_rt_k; _rt_k=$((_rt_k * 2))
  done
  while [ $((_rt_hi - _rt_lo)) -gt 1 ]; do
    _rt_m=$(( (_rt_lo + _rt_hi) / 2 ))
    case "${_rt_v:_rt_n-_rt_m}" in *[![:space:]]*) _rt_hi=$_rt_m ;; *) _rt_lo=$_rt_m ;; esac
  done
  _SC_RT=${_rt_v:0:_rt_n-_rt_lo}
  return 0
}
# Leading-whitespace trim in O(n log n): mirror of _sc_rtrim_into, same reasons (glob + ${#v} + ${v:a:b} only). Result in _SC_LT.
# Per-option loop sites probe the first 1024 chars (_lp) and call this only for a longer run: the call copies the string,
# which per option more than doubled the walk (M1, R2). Shorter ASCII runs are cut by length; other spaces take the old
# two-step strip on that short run, so a run under 1024 chars strips exactly like the old idiom in every locale.
# A run of 1024+ is probed again on 8192 chars (R3: a call per option at 1024-2000-char gaps was 1.8x the old walk): an
# ASCII run under 8192 is cut by length, a non-ASCII run of 1000-1399 takes the two-step strip, anything else calls this.
_sc_ltrim_into() {
  local _lt_v="$1" _lt_n=${#1} _lt_lo=0 _lt_hi=0 _lt_k=1 _lt_m
  case "$_lt_v" in [[:space:]]*) ;; *) _SC_LT=$_lt_v; return 0 ;; esac
  while :; do
    if [ "$_lt_k" -gt "$_lt_n" ]; then _lt_hi=$((_lt_n + 1)); break; fi
    case "${_lt_v:0:_lt_k}" in *[![:space:]]*) _lt_hi=$_lt_k; break ;; esac
    _lt_lo=$_lt_k; _lt_k=$((_lt_k * 2))
  done
  while [ $((_lt_hi - _lt_lo)) -gt 1 ]; do
    _lt_m=$(( (_lt_lo + _lt_hi) / 2 ))
    case "${_lt_v:0:_lt_m}" in *[![:space:]]*) _lt_hi=$_lt_m ;; *) _lt_lo=$_lt_m ;; esac
  done
  _SC_LT=${_lt_v:_lt_lo}
  return 0
}
_sc_wrapper_prelude_into() {
  local cmd="$1"
  local _before_struct _cr _crt _lp
  # v2.29.34: STRUCTURAL PRELUDE. A segment only had its verb recognised when the
  # verb came first, so any shell structure hid it: `( rm -rf / )`, `{ rm -rf /; }`,
  # `if true; then rm -rf /; fi`, for/while/case bodies, and function bodies. The
  # segment then began with `(`, `{`, `then`, `do` or `name() {` and every rule in
  # the segment-based guards missed. Measured before this change: 256 of 288
  # structure x wrapper x separator x payload combinations bypassed -- only the
  # bare-structure column blocked at all.
  #
  # These are shell KEYWORDS and grouping operators, never command names, so
  # consuming them cannot hide a real command: whatever follows is the command that
  # actually runs. Interleaved with the wrapper pass below in one loop because the
  # two nest in both orders.
  # v2.29.34: ONE outer loop, not two hand-copied passes. The first cut had a
  # full structural pass before the wrapper pass and a SHORTENED copy after it,
  # missing the case-arm and function rules -- so a wrapper sitting OUTSIDE a
  # group (nohup, then a case arm) stripped the wrapper and stopped. Duplicated
  # logic drifting apart is the same defect this release exists to fix, so the
  # passes now alternate over one implementation until the string stabilises.
  local _before_all _xa=""
  while :; do
    _before_all="$cmd"
    while :; do
      _before_struct="$cmd"
      _lp=${cmd:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${cmd:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; esac ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac
      # v4.2.0: also drop the group's CLOSING token. Stripping only the opener left
      # `)` glued to the last word, so `(rm -rf /)` was checked as `rm -rf /)` and
      # every target and end-anchored flag rule missed it.
      case "$cmd" in
        '(('*)  cmd="${cmd#??}"; _sc_rtrim_into "$cmd"; cmd="$_SC_RT"; cmd="${cmd%))}" ;;
        '('*)   cmd="${cmd#?}";  _sc_rtrim_into "$cmd"; cmd="$_SC_RT"; cmd="${cmd%)}" ;;
        '{'*)   cmd="${cmd#?}";  _sc_rtrim_into "$cmd"; cmd="$_SC_RT"; cmd="${cmd%\}}"; _sc_rtrim_into "$cmd"; cmd="$_SC_RT"; cmd="${cmd%;}" ;;
      esac
      # v2.29.36: a `case` GLOB, not a regex. The regex form
      #   [[ "$cmd" =~ ^(if|then|...|!)[[:space:]]+ ]]
      # worked on macOS and ubuntu and did NOT fire on Git Bash: the Windows job
      # failed on exactly the keyword structures (if/then, for/do, while/do) while
      # the sibling rules below -- which are also =~ -- kept working, so it is this
      # pattern and not the construct. The alternation contains bash RESERVED WORDS
      # (`time`, `!`), which is the difference between this rule and its siblings.
      #
      # Rather than keep guessing at a platform I cannot run, this drops the regex
      # for the one rule that needs none: glob-match the keyword, then cut through
      # the first space. Same behaviour, no alternation to misparse.
      case "$cmd" in
        'if '*|'then '*|'elif '*|'else '*|'do '*|'while '*|'until '*|'for '*|\
        'fi '*|'done '*|'time '*|'! '*)
          cmd="${cmd#* }" ;;
      esac
      # A case ARM puts its command after the pattern: `case x in pat) cmd` when the
      # segment is unsplit, or a bare `pat) cmd` once ;; has split it. Only a case arm
      # puts a close-paren before a command, so consuming it cannot hide anything.
      if [[ "$cmd" =~ ^case[[:space:]][^\)]*\)[[:space:]]* ]]; then
        cmd="${cmd#"${BASH_REMATCH[0]}"}"
      elif [[ "$cmd" =~ ^[^\(\)[:space:]\;\&\|]+\)[[:space:]]+ ]]; then
        cmd="${cmd#"${BASH_REMATCH[0]}"}"
      fi
      # A function definition puts the body's first command after `name() {`.
      if [[ "$cmd" =~ ^[A-Za-z_][A-Za-z0-9_]*\(\)[[:space:]]*\{[[:space:]]* ]]; then
        cmd="${cmd#"${BASH_REMATCH[0]}"}"
      fi
      # 2026-11-12 (lodeline shell_norm audit): three spellings of the command word
      # the shell resolves before it runs, each of which hid the verb from every rule.
      case "$cmd" in
        # A redirection may come first: `> /dev/null rm -rf /` runs rm. Never `<<`
        # (a heredoc) or `<(`/`>(` (a process substitution): the target class bars them.
        [\<\>]*|[0-9][\<\>]*|[0-9][0-9][\<\>]*|\&\>*)
          # An INPUT redirect is not dropped, it moves behind the verb: `< ~/.aws/credentials
          # cat` is `cat < ~/.aws/credentials`, and the file is what the rules must see.
          if [[ "$cmd" =~ $_SC_RD_RX ]]; then
            _cr="${BASH_REMATCH[2]}"; _crt="${BASH_REMATCH[3]}"; cmd="${cmd#"${BASH_REMATCH[0]}"}"
            # Only behind a verb: a rest that is empty or opens another redirect (`< a < b`) has
            # none, and appending there swaps the two forever. The shell keeps the LAST stdin anyway.
            case "$cmd" in
              ''|[\<\>]*|[0-9][\<\>]*|[0-9][0-9][\<\>]*|\&\>*) ;;
              *) [ "$_cr" = "<" ] && cmd="$cmd < $_crt" ;;
            esac
          fi ;;
        # A fully quoted command word: `'rm' -rf /` runs rm. Plain word chars only.
        # Slices, not a regex: a quote opens many heredoc body lines, and each is a segment.
        [\'\"]*)
          _cr="${cmd:0:1}"; _crt="${cmd:1}"; _crt="${_crt%%"$_cr"*}"
          case "$_crt" in
            ''|*[![:alnum:]_./+-]*) ;;
            *) if [ "${cmd:${#_crt}+1:1}" = "$_cr" ]; then
                 case "${cmd:${#_crt}+2:1}" in ''|[[:space:]]) cmd="$_crt${cmd:${#_crt}+2}" ;; esac
               fi ;;
          esac ;;
        # `chroot [opts] NEWROOT cmd` runs cmd. `chroot /host` is kept whole: that
        # container-escape spelling is denied by name in safety.sh.
        'chroot '*)
          _cr="${cmd#chroot}"
          while :; do
            _lp=${_cr:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${_cr:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; esac ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac
            case "$_cr" in
              -[ugG][[:space:]]*) _cr="${_cr#-?}"; _lp=${_cr:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${_cr:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; esac ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac; _cr="${_cr#"${_cr%%[[:space:]]*}"}" ;;
              -*) _cr="${_cr#"${_cr%%[[:space:]]*}"}" ;;
              *) break ;;
            esac
          done
          _crt="${_cr%%[[:space:]]*}"
          case "$_crt" in ''|/host|/host/*) ;; *) cmd="${_cr#"$_crt"}" ;; esac ;;
        # `runuser -u USER [--] cmd` runs cmd. Its `-c BODY` form keeps the name for
        # the -c scan in normalize_cmd, so only the -u form is peeled here.
        'runuser '*)
          _cr="${cmd#runuser}"; _crt=""
          while :; do
            _lp=${_cr:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${_cr:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; esac ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac
            case "$_cr" in
              -u[[:space:]]*|--user[[:space:]]*|-[gGsw][[:space:]]*|--group[[:space:]]*|--shell[[:space:]]*)
                case "$_cr" in -u*|--user*) _crt=1 ;; esac
                _cr="${_cr#"${_cr%%[[:space:]]*}"}"; _lp=${_cr:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${_cr:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _sc_ltrim_into "$_cr"; _cr=$_SC_LT ;; esac ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${_cr%%[![:space:]]*}; _cr=${_cr#"$_lp"} ;; *) _cr=${_cr:${#_lp}} ;; esac ;; esac; _cr="${_cr#"${_cr%%[[:space:]]*}"}" ;;
              --user=*) _crt=1; _cr="${_cr#"${_cr%%[[:space:]]*}"}" ;;
              -*) _cr="${_cr#"${_cr%%[[:space:]]*}"}" ;;
              *) break ;;
            esac
          done
          [ -n "$_crt" ] && cmd="$_cr" ;;
      esac
      [ "$cmd" = "$_before_struct" ] && break
    done
  # v2.29.32: WRAPPER PRELUDE. This loop used to be `^(sudo|command|env)[[:space:]]+`
  # and that was two defects at once, both found by probing the live hooks against
  # kenryu42/cc-safety-net's wrapper-prelude analyzer:
  #
  #   1. The set was too small. `nohup rm -rf /`, `timeout 5 rm -rf /`,
  #      `setsid git push --force` -- none were stripped, so the first token seen
  #      was the wrapper and EVERY pattern in every guard sourcing this helper
  #      missed. Not one rule bypassed: all of them, uniformly.
  #   2. Of the three it did know, it only matched the BARE form. `sudo` stripped,
  #      `sudo -u root` did not. `env` stripped, `env -i` did not. Measured: 21 of
  #      21 wrapper/rule combinations bypassed on the option-carrying forms.
  #
  # Options are consumed per wrapper, because an option that TAKES A VALUE would
  # otherwise leave the value behind as the apparent command (`sudo -u root rm` ->
  # `root rm`). Value-taking sets mirror sudo(8)/env(1)/nice(1)/timeout(1).
  # Fork-free: this runs on every Bash tool call in the most-fired hook.
  #
  # NOT a weakening: no rule in the four guards that source this helper matches on
  # a wrapper word, so removing one can only expose the real command underneath.
  local _w _tok
  # v4.1.14: an absolute path to the verb hid it from every verb-anchored rule —
  # `/bin/rm -rf /` passed the whole chain while `rm -rf /` was denied. Reduce the
  # first word to its basename; the directory never changes what the verb does.
  local _t0="${cmd%%[[:space:]]*}"
  case "$_t0" in
    /*/?*) [ -n "${_t0##*/}" ] && cmd="${_t0##*/}${cmd#"$_t0"}" ;;
  esac
  # v4.1.14: busybox is a multi-call launcher — `busybox rm -rf /` runs rm.
  while [[ "$cmd" =~ ^(sudo|command|builtin|exec|env|doas|nohup|setsid|nice|ionice|timeout|stdbuf|chrt|taskset|xargs|parallel|busybox|caffeinate|xcrun|arch|chronic|unbuffer|flock|watch|script|wsl|proxychains|proxychains4)[[:space:]]+ ]]; do
    _w="${BASH_REMATCH[1]}"
    cmd="${cmd:${#BASH_REMATCH[0]}}"
    while :; do
      _lp=${cmd:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${cmd:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; esac ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac
      case "$cmd" in
        -*)
          _tok="${cmd%%[[:space:]]*}"
          cmd="${cmd#"$_tok"}"
          # 2026-11-19: `script -qc BODY` / `flock -c BODY` run BODY, so BODY is the
          # command: unquote it in place (what follows it stays). Dropping it as an
          # option value hid `script -qc 'cat <secret>' /dev/null` from every rule.
          case "${_w}:${_tok}" in
            script:-*c|flock:-*c|script:--command|flock:--command)
              _lp=${cmd:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${cmd:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; esac ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac
              case "$cmd" in
                \'*\'*) _tok="${cmd#\'}"; cmd="${_tok%%\'*} ${_tok#*\'}" ;;
                \"*\"*) _tok="${cmd#\"}"; cmd="${_tok%%\"*} ${_tok#*\"}" ;;
              esac
              break ;;
            # `xargs -a FILE` feeds FILE's lines to the command: keep FILE visible as
            # an input redirect instead of dropping it with the option.
            xargs:-a|xargs:--arg-file|xargs:-[0rtxp]*a)
              _lp=${cmd:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${cmd:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; esac ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac
              _tok="${cmd%%[[:space:]]*}"
              cmd="${cmd#"$_tok"}"
              _xa="${_xa:+$_xa }< $_tok"
              continue ;;
            xargs:--arg-file=*) _xa="${_xa:+$_xa }< ${_tok#*=}"; continue ;;
            # 2026-11-22 (#341 review): the attached spellings of the same two options.
            xargs:-a?*) _xa="${_xa:+$_xa }< ${_tok#-a}"; continue ;;
            script:--command=*|flock:--command=*)
              cmd="${_tok#*=}$cmd"
              case "$cmd" in
                \'*\'*) _tok="${cmd#\'}"; cmd="${_tok%%\'*} ${_tok#*\'}" ;;
                \"*\"*) _tok="${cmd#\"}"; cmd="${_tok%%\"*} ${_tok#*\"}" ;;
              esac
              break ;;
          esac
          # An option that takes a SEPARATE value: drop the value too, or it reads
          # as the command. `--opt=value` is one token and needs no second drop.
          case "${_w}:${_tok}" in
            exec:-a|sudo:-u|sudo:-g|sudo:-C|sudo:-D|sudo:-h|sudo:-p|sudo:-r|sudo:-t|sudo:-T|sudo:-U|\
            env:-u|env:--unset|env:-C|env:--chdir|env:-P|\
            nice:-n|ionice:-c|ionice:-n|ionice:-p|\
            timeout:-s|timeout:--signal|timeout:-k|timeout:--kill-after|\
            stdbuf:-i|stdbuf:-o|stdbuf:-e|chrt:-p|taskset:-c|taskset:-p|\
            xargs:-n|xargs:-P|xargs:-d|xargs:-a|xargs:-E|xargs:-s|xargs:-L|xargs:-I|\
            xargs:--process-slot-var|xargs:--max-procs|xargs:--max-args|xargs:--delimiter|xargs:--arg-file|xargs:--max-chars|\
            parallel:-j|parallel:--jobs|parallel:-n|parallel:-P|parallel:-S|\
            caffeinate:-t|caffeinate:-w|watch:-n|watch:--interval|flock:-w|flock:-E|\
            xcrun:--sdk|xcrun:--toolchain|wsl:-d|wsl:--distribution|wsl:-u|wsl:--user|wsl:--cd|\
            proxychains:-f|proxychains4:-f)
              _lp=${cmd:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${cmd:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) _sc_ltrim_into "$cmd"; cmd=$_SC_LT ;; esac ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${cmd%%[![:space:]]*}; cmd=${cmd#"$_lp"} ;; *) cmd=${cmd:${#_lp}} ;; esac ;; esac
              _tok="${cmd%%[[:space:]]*}"
              cmd="${cmd#"$_tok"}"
              ;;
          esac
          continue
          ;;
      esac
      # Positional numeric argument: `timeout 5 cmd`, `nice 10 cmd`, `taskset 0x3 cmd`.
      # Only for wrappers that take one -- never for sudo/env, where the next token
      # IS the command and dropping it would hide what actually runs.
      case "$_w" in
        # v4.2.0: these take a lock or log FILE before the command it runs.
        flock|script)
          _tok="${cmd%%[[:space:]]*}"
          [ -n "$_tok" ] && { cmd="${cmd#"$_tok"}"; _w=done; continue; }
          ;;
        timeout|nice|ionice|chrt|taskset)
          _tok="${cmd%%[[:space:]]*}"
          # v4.1.14: a duration starts with a digit or a dot. Without that, `sh` —
          # made only of the suffix letters s and h — was eaten as a duration in
          # `timeout 5 sh -c '…'`, taking `-c` with it and leaving a quoted body
          # that no rule matched.
          case "$_tok" in
            ''|[!0-9.]*|*[!0-9smhdx.+-]*) : ;;
            *) cmd="${cmd#"$_tok"}"; continue ;;
          esac
          ;;
      esac
      break
    done
  done
    [ "$cmd" = "$_before_all" ] && break
  done
  [ -n "$_xa" ] && cmd="$cmd $_xa"
  # v4.2.0: git's global options sit between `git` and the subcommand, and the git
  # rules anchor on `git <subcommand>`. Drop them (with their values) so the rules
  # see the subcommand.
  case "$cmd" in
    'git '*|git$'\t'*)
      local _g_rest="${cmd#git}" _g_tok _g_q="'"
      # 2026-11-15: a value is one shell WORD, not one whitespace token: `-C "a b"`
      # and `-C $(printf /tmp)` left `b"` / `/tmp)` behind as the subcommand.
      local _g_vrx='^('"$_g_q"'[^'"$_g_q"']*'"$_g_q"'|"[^"]*"|\$\([^)]*\)|[^[:space:]'"$_g_q"'"$]+|\$)+'
      while :; do
        _lp=${_g_rest:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${_g_rest:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$_g_rest"; _g_rest=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${_g_rest%%[![:space:]]*}; _g_rest=${_g_rest#"$_lp"} ;; *) _sc_ltrim_into "$_g_rest"; _g_rest=$_SC_LT ;; esac ;; *) _g_rest=${_g_rest:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${_g_rest%%[![:space:]]*}; _g_rest=${_g_rest#"$_lp"} ;; *) _g_rest=${_g_rest:${#_lp}} ;; esac ;; esac
        _g_tok="${_g_rest%%[[:space:]]*}"
        case "$_g_tok" in
          -C|-c|--git-dir|--work-tree|--namespace|--exec-path|--config-env|--super-prefix)
            _g_rest="${_g_rest#"$_g_tok"}"
            _lp=${_g_rest:0:1024}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 0) ;; 1024) _lp=${_g_rest:0:8192}; _lp=${_lp%%[![:space:]]*}; case ${#_lp} in 8192) _sc_ltrim_into "$_g_rest"; _g_rest=$_SC_LT ;; *) case $_lp in *[!$' \t\n\v\f\r']*) case ${#_lp} in 1[0-3]??) _lp=${_g_rest%%[![:space:]]*}; _g_rest=${_g_rest#"$_lp"} ;; *) _sc_ltrim_into "$_g_rest"; _g_rest=$_SC_LT ;; esac ;; *) _g_rest=${_g_rest:${#_lp}} ;; esac ;; esac ;; *) case $_lp in *[!$' \t\n\v\f\r']*) _lp=${_g_rest%%[![:space:]]*}; _g_rest=${_g_rest#"$_lp"} ;; *) _g_rest=${_g_rest:${#_lp}} ;; esac ;; esac
            if [[ "$_g_rest" =~ $_g_vrx ]]; then _g_tok="${BASH_REMATCH[0]}"; else _g_tok="${_g_rest%%[[:space:]]*}"; fi
            _g_rest="${_g_rest:${#_g_tok}}" ;;
          -*) [ -z "${_g_tok#-}" ] && break; _g_rest="${_g_rest#"$_g_tok"}" ;;
          *) break ;;
        esac
      done
      cmd="git $_g_rest"
      # git accepts any unambiguous prefix of a long option, and `--force=<bool>`.
      # Spell the ones the rules key on out in full.
      case "$cmd" in
        *[$' \t']--*)
          local _g_pad=" $cmd " _g_p _g_full _g_t0
          _sc_fork_cap
          # A tab separates words for git as a space does: expand the options after one too.
          if [ ${#_g_pad} -le "$_SC_CAP" ]; then _g_pad="${_g_pad//$'\t'/ }"; else _g_pad=$(printf '%s' "$_g_pad" | LC_ALL=C tr '\t' ' '); fi
          _g_t0="$_g_pad"
          if [ ${#_g_pad} -le "$_SC_CAP" ]; then
            for _g_p in ha:hard har:hard for:force forc:force del:delete dele:delete delet:delete \
                        no-v:no-verify no-ve:no-verify no-ver:no-verify no-veri:no-verify no-verif:no-verify; do
              _g_full="${_g_p#*:}"; _g_p="${_g_p%%:*}"
              _g_pad="${_g_pad// --$_g_p / --$_g_full }"
            done
            while [[ "$_g_pad" =~ [[:space:]]--force=[^[:space:]]* ]]; do
              _sb_split "$_g_pad" "${BASH_REMATCH[0]}"; _g_pad="$_sb_h --force$_sb_t"
            done
          else
            # Above the cap: the same literal expansions in one fork instead of a bash loop per option.
            _g_pad=$(printf '%s' "$_g_pad" | LC_ALL=C sed -e 's/ --ha / --hard /g' -e 's/ --har / --hard /g' \
              -e 's/ --for / --force /g' -e 's/ --forc / --force /g' \
              -e 's/ --del / --delete /g' -e 's/ --dele / --delete /g' -e 's/ --delet / --delete /g' \
              -e 's/ --no-v / --no-verify /g' -e 's/ --no-ve / --no-verify /g' -e 's/ --no-ver / --no-verify /g' \
              -e 's/ --no-veri / --no-verify /g' -e 's/ --no-verif / --no-verify /g' \
              -e 's/\([[:space:]]\)--force=[^[:space:]]*/ --force/g')
          fi
          if [ "$_g_pad" != "$_g_t0" ]; then _g_pad="${_g_pad# }"; cmd="${_g_pad% }"; fi
          ;;
      esac
      ;;
  esac
  # Same bytes $(...) would hand back: command substitution strips trailing newlines.
  while [[ "$cmd" == *$'\n' ]]; do cmd="${cmd%$'\n'}"; done
  _SC_WP="$cmd"
}

# Result in $_SC_WP, no subshell. split_segments called the printing form once
# per segment: a 105-line python heredoc paid 110 forks (587ms at load 50).
_sc_strip_wrapper_prelude() { _sc_wrapper_prelude_into "$1"; printf '%s' "$_SC_WP"; }

# 2026-11-15: one shell word is every adjacent quoted and unquoted piece:
# `'echo "it'"'"'s" && rm …'` is ONE argument. Reading only the first quoted piece
# as a `-c` body hid the rest. Joins the word at the start of $1, quotes removed,
# into _SC_JW; _SC_JW_EXP gets the pieces the shell expands (double-quoted and bare).
# An unterminated quote, or more than 64 pieces, keeps the rest as is, so nothing
# is dropped from view. Fork-free, linear in the word.
sc_join_word_into() {
  local _r="$1" _i=0 _rs="^'([^']*)'" _rd='^"([^"]*)"' _ru='^([^[:space:];&|'"'"'"]+)'
  _SC_JW=""; _SC_JW_EXP=""
  while [ -n "$_r" ]; do
    _i=$((_i + 1))
    if [ "$_i" -gt 64 ]; then _SC_JW="$_SC_JW$_r"; _SC_JW_EXP="$_SC_JW_EXP$_r"; break; fi
    case "$_r" in
      "'"*) [[ "$_r" =~ $_rs ]] || { _SC_JW="$_SC_JW${_r:1}"; break; }
            _SC_JW="$_SC_JW${BASH_REMATCH[1]}" ;;
      '"'*) [[ "$_r" =~ $_rd ]] || { _SC_JW="$_SC_JW${_r:1}"; _SC_JW_EXP="$_SC_JW_EXP${_r:1}"; break; }
            _SC_JW="$_SC_JW${BASH_REMATCH[1]}"; _SC_JW_EXP="$_SC_JW_EXP${BASH_REMATCH[1]}" ;;
      *) [[ "$_r" =~ $_ru ]] || break
         _SC_JW="$_SC_JW${BASH_REMATCH[1]}"; _SC_JW_EXP="$_SC_JW_EXP${BASH_REMATCH[1]}" ;;
    esac
    _r="${_r:${#BASH_REMATCH[0]}}"
  done
}

# A backslash-newline is a continuation only when the backslash run before the newline
# is ODD: `\\<newline>` is a literal backslash and then a real command separator.
# Fast path (no `\\` before a newline): every backslash-newline is a continuation.
# Otherwise one awk pass counts each line's trailing run (linear; ${v//x/y} is quadratic on bash 3.2).
# Result in $_SC_JC. $2 is what a continuation becomes ('' or ' ').
sc_join_cont_into() {
  _SC_JC="$1"
  local _jc_k="$1"
  [ "${#1}" -gt 3000 ] && _jc_k="\\\\"$'\n'
  case "$_jc_k" in
    *\\\\$'\n'*|*\\\\$'\r\n'*)
      _SC_JC=$(printf '%sX' "$1" | LC_ALL=C awk -v j="$2" '{ l=$0; c=""; if (sub(/\r$/,"",l)) c="\r"; n=0
        if (match(l, /\\+$/)) n=RLENGTH
        if (n%2) printf "%s%s", substr(l,1,length(l)-1), j; else printf "%s%s\n", l, c }') && _SC_JC="${_SC_JC%X}" || _SC_JC="$1" ;;
    *\\$'\n'*|*\\$'\r\n'*) _SC_JC="${_SC_JC//\\$'\r\n'/$2}"; _SC_JC="${_SC_JC//\\$'\n'/$2}" ;;
  esac
}

normalize_cmd() {
  # Bytes, not characters: in a UTF-8 locale bash 3.2's ${v/pat/} and =~ walk
  # multibyte, ~10-16x slower; a 57KB command with 1600 $( ) took 158s against 16s
  # (load-inflated), past the 15s hook timeout. Every pattern here is ASCII. Local:
  # the caller's locale returns with the function.
  local LC_ALL=C
  local cmd="$1" _sc_rest _sc_tails _sc_sub _sc_prev _sc_i
  # Data-only heredoc bodies come out before any matching happens, so every guard
  # sourcing this helper (safety, git-safety, enforce-pkg-manager, commit-guard)
  # gets the same answer — one place, no cross-guard drift.
  cmd=$(strip_heredoc_bodies "$cmd")
  # The shell deletes backslash-newline before it splits words, so `g\<newline>it`
  # runs git. Guarded by a case: ${v//x/y} is not free on a large command.
  # Windows jq emits CRLF, so the continuation can arrive as backslash-CR-LF.
  # The case must admit that spelling too, or the CR-LF removal never runs.
  sc_join_cont_into "$cmd" ''; cmd="$_SC_JC"
  # Pre-prelude text for the substitution scan below. A heredoc body still here is
  # CODE for another language (python, node), where `$(` and backticks are not
  # shell: replaying real commands showed 3 python heredocs newly denied when it
  # was scanned. Keep only the text before the first heredoc body.
  local _sb_src="$cmd" _sb_h
  if [[ "$_sb_src" == *'<<'* ]] && [[ "$_sb_src" == *$'\n'* ]] && [[ "$_sb_src" =~ (^|[^<])\<\<-?[[:space:]]*[\'\"]?[A-Za-z_] ]]; then
    local _sb_head="${_sb_src%%"${BASH_REMATCH[0]}"*}"
    local _sb_rest="${_sb_src#"$_sb_head"}"
    _sb_src="$_sb_head${_sb_rest%%$'\n'*}"
  fi
  # v2.8.12: pure-bash — was 4×sed + 1×tr (~10ms of forks per call). This helper
  # is sourced by safety.sh, git-safety.sh, enforce-pkg-manager.sh and runs on
  # EVERY Bash tool call, so the forks compounded on the hot path. Parameter
  # expansion is behavior-identical (verified by fuzz-safety + cmd-normalize tests).
  # Trim leading, then trailing whitespace (any [[:space:]] run).
  _sc_ltrim_into "$cmd"; cmd=$_SC_LT
  _sc_rtrim_into "$cmd"; cmd="$_SC_RT"
  # Strip one leading backslash (was sed 's/^\\//').
  #
  # v4.0.47: `case` to TEST, slice to CUT. The plain `${cmd#\\}` is O(n²) on
  # bash 3.2 WHEN THE PATTERN DOES NOT MATCH — and a command starting with a
  # backslash is vanishingly rare, so this line took the miss path on every Bash
  # tool call. Measured on /bin/bash 3.2.57, pattern absent vs present:
  #
  #   payload   ${v#pat} MISS   ${v#pat} HIT   case-glob
  #    8 KB       0.039 s         0.027 s       0.038 s
  #   32 KB       0.214 s         0.028 s       0.026 s
  #  108 KB       2.137 s         0.025 s       0.025 s
  #
  # This falsifies the rule stated in the v4.0.9 note above and in memory —
  # "##/% strips stay linear" is true only on a HIT. Through safety.sh end to
  # end, 128 KB command: 2856 -> 879 cpu-ms. `case` and `${v:1}` are both flat.
  case "$cmd" in \\*) cmd="${cmd:1}" ;; esac
  _sc_wrapper_prelude_into "$cmd"; cmd="$_SC_WP"
  # v2.6.80: strip leading POSIX inline env-var assignments (VAR=value cmd ...).
  # Fuzz harness found this bypass: `env FOO=bar rm -rf /` stripped to
  # `FOO=bar rm -rf /` and the first token check saw `FOO=bar` instead of `rm`,
  # so the rm-deny rules never fired. Same applies to bare `PATH=/usr/bin rm`
  # without `env`. Loop until no leading assignment remains.
  # 2026-10-27: a quoted value is one word. `[^[:space:]]*` cut `W='rm -rf ~'; $W`
  # at its first space, leaving a dangling quote that hid the rest from the splitter.
  local _as_q="'" _as_rx
  _as_rx='^[A-Za-z_][A-Za-z0-9_]*=('"$_as_q"'[^'"$_as_q"']*'"$_as_q"'|"[^"]*"|[^[:space:];&|'"$_as_q"'"])*[[:space:]]+'
  while [[ "$cmd" =~ $_as_rx ]]; do
    cmd="${cmd#"${BASH_REMATCH[0]}"}"
  done
  # Collapse runs of spaces to one (matches `tr -s ' '` — spaces only, not tabs).
  #
  # v4.0.9: size-gated, because `${cmd//  / }` REBUILDS the whole string on every
  # pass and the passes multiply with the length. Measured on a real 17.5KB
  # command (a 276-line python heredoc, whose body is deliberately kept because
  # python is an executor):
  #
  #     step                    time
  #     strip_heredoc_bodies    0.06s
  #     _sc_strip_wrapper_prel  0.03s
  #     env-assignment loop     0.02s
  #     THIS LOOP             147.94s   (4 passes)
  #     tr -s ' ' equivalent    0.03s   <- byte-identical output
  #
  # Four guards source this helper, so that command cost the session four minutes
  # of a PreToolUse hook and simply looked frozen. Crossover measured on prefixes
  # of the same command (clock noise ~25ms, so read the trend, not the floor):
  # 1KB 37ms/27ms, 2KB 196ms/27ms, 4KB 1699ms/25ms, 6KB 5197ms/24ms.
  #
  # The pure-bash form stays for the common case: it was written to kill a fork on
  # a path that runs on EVERY Bash tool call, and below ~1KB it wins. Above that
  # one `tr` fork (~2ms) is the cheaper of the two by orders of magnitude.
  #
  # Fifth instance of the same class in this repo, and like the other four it
  # shipped AS an optimisation — see the fork-count note above this function.
  # Trailing whitespace is already gone by here, so the command substitution
  # cannot eat a newline the pure-bash arm would have kept.
  case "$cmd" in
    *"  "*)
      _sc_fork_cap
      if [ "${#cmd}" -gt "$_SC_CAP" ]; then
        cmd=$(printf '%s' "$cmd" | tr -s ' ')
      else
        while [[ "$cmd" == *"  "* ]]; do cmd="${cmd//  / }"; done
      fi
      ;;
  esac
  # v4.0.47: `find -exec CMD +` carries a whole command with NO shell separator,
  # so every rule in every guard missed it. Measured before this, controls
  # behaving (`rm -rf /` DENY, `echo hello` allow):
  #
  #   find . -maxdepth 0 -exec bash -c "rm -rf /" +  -> ALLOWED (and auto-approved)
  #   find / -name id_rsa -exec cp {} /tmp/leak +    -> ALLOWED
  #
  # `-exec` IS a separator in the only sense that matters here: what follows runs
  # as its own command. Rewriting it to `;` is a one-line change that makes every
  # downstream rule work — the segment-anchored ones AND the `(^|;|&&)`-anchored
  # ones — instead of teaching each guard about find. The first attempt added a
  # second segment-emitting mechanism alongside the splitter; two mechanisms for
  # one problem is exactly the drift that produced the four-copies-of-the-prelude
  # bug above, so this replaced it.
  #
  # Display is unaffected: block() reports "$COMMAND", the raw text, not this.
  # APPEND, never replace. The first cut rewrote ` -exec ` to ` ; `, which split
  # the find's own predicates away from the exec'd command and BROKE an existing
  # guard: a `find -name <dotenv> -exec cat {} +` case had been blocked by a rule
  # that sees the filename and `cat` in ONE string, and after the rewrite each
  # lived in a different segment. The suite caught it. Appending is strictly
  # additive — every rule still sees the original text, and the exec'd command
  # ALSO appears as its own segment for the separator-anchored rules.
  case "$cmd" in
    *' -exec '*|*' -execdir '*|*' -ok '*|*' -okdir '*)
      _sc_rest="$cmd"; _sc_tails=""
      for _sc_i in 1 2 3 4 5; do
        _sc_prev="$_sc_rest"
        case "$_sc_rest" in
          *' -execdir '*) _sc_rest="${_sc_rest#* -execdir }" ;;
          *' -exec '*)    _sc_rest="${_sc_rest#* -exec }" ;;
          *' -okdir '*)   _sc_rest="${_sc_rest#* -okdir }" ;;
          *' -ok '*)      _sc_rest="${_sc_rest#* -ok }" ;;
          *) break ;;
        esac
        [ "$_sc_rest" = "$_sc_prev" ] && break
        _sc_sub="${_sc_rest%% \\;*}"; _sc_sub="${_sc_sub% +}"; _sc_sub="${_sc_sub%% + *}"
        [ -n "$_sc_sub" ] && _sc_tails="$_sc_tails ; $_sc_sub"
      done
      [ -n "$_sc_tails" ] && cmd="$cmd$_sc_tails"
      ;;
  esac
  # v4.1.14: a shell's -c body is a command too (upstream claude-code#96300).
  # Nothing scanned it: `sh -c` was denied only by a blunt wrapper rule, so any
  # spelling that rule missed — `bash -lc`, `/bin/sh -c`, `busybox sh -c` — ran
  # its body unchecked. APPEND the unquoted body as its own segment, exactly as
  # the -exec block above does, so every segment rule sees it. The original text
  # stays in place for the rules that match on it.
  # Regex, not `*sh\ *-*c*`: a 3-literal glob is O(n^3) on a miss in bash 3.2 (16KB: 22s).
  local _sc_g="" _sc_grx="(sh['\"]? |[sS][hH]\\.[eE][xX][eE]|SHELL|su |runuser ).*-.*c"
  [[ "$cmd" =~ $_sc_grx ]] && _sc_g=1
  case "$_sc_g" in
    1)
      local _sc_scan="$cmd" _sc_body
      # A -c body quoted inside a commit/PR/release MESSAGE is prose, not a
      # command: blank those values first, exactly as safety.sh's CMD_SCAN does,
      # or `git commit -m "note: bash -c 'rm -rf /' is now denied"` is denied.
      case "$_sc_scan" in
        *m\ *|*--message\ *|*--body\ *|*--notes\ *)
          _sc_scan=$(printf '%s' "$_sc_scan" | tr '\n' '\036' | LC_ALL=C sed -E \
            -e "s/((^|[[:space:]])(-[aqsvnS]*m|--message|--body|--notes)[[:space:]]+)'[^']*'/\1''/g" \
            -e 's/((^|[[:space:]])(-[aqsvnS]*m|--message|--body|--notes)[[:space:]]+)"[^"]*"/\1""/g' | tr '\036' '\n')
          ;;
      esac
      local _sc_q="'" _sc_shc
      # v4.2.0: also a Windows spelling: `.exe`, a drive or backslash path, a quoted path.
      # The opening quote sits outside the path group: `'bash' -c` (quoted name,
      # no path) was not unwrapped and ran its body unchecked.
      _sc_shc='(^|[[:space:];&|(`])["'"$_sc_q"']?(([A-Za-z]:)?[/\\][^"'"$_sc_q"';&|]*[/\\])?(bash|sh|zsh|dash|ksh|ash|\$SHELL|\$\{SHELL\})(\.[eE][xX][eE])?["'"$_sc_q"']?[[:space:]]+(-[[:alpha:]-]+[[:space:]]+)*-[[:alpha:]]*c[[:alpha:]]*[[:space:]]+('"$_sc_q"'[^'"$_sc_q"']*'"$_sc_q"'|"[^"]*"|[^[:space:];&|]+)'
      _sc_tails=""; local _sc_scan0="$_sc_scan"
      # Only a shell spelling enters this loop: _sc_shc is slow to FAIL on a long
      # command, and an su-only command has nothing for it to find.
      _sc_grx="(sh['\"]? |[sS][hH]\\.[eE][xX][eE]|SHELL).*-.*c"; [[ "$cmd" =~ $_sc_grx ]] || _sc_scan=""
      for _sc_i in 1 2 3 4 5; do
        [[ "$_sc_scan" =~ $_sc_shc ]] || break
        _sc_body="${BASH_REMATCH[7]}"
        _sb_h="${_sc_scan%%"${BASH_REMATCH[0]}"*}"; _sc_scan="${_sc_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
        case "$_sc_scan" in
          # More pieces of the same word follow: join them all (sc_join_word_into).
          [!\;\&\|[:space:]]*) sc_join_word_into "$_sc_body$_sc_scan"; _sc_body="$_SC_JW" ;;
          *)
            case "$_sc_body" in
              "'"*"'"|'"'*'"') _sc_body="${_sc_body:1:${#_sc_body}-2}" ;;
            esac ;;
        esac
        [ -n "$_sc_body" ] && _sc_tails="$_sc_tails ; $_sc_body"
      done
      # 2026-11-12: `su [opts] [user] -c BODY` and `runuser ... -c BODY` run BODY in
      # a shell too, and the user name may sit before -c. Two anchored steps, not one
      # regex: a repeated `( +word)*` group before -c was quadratic (3.5s at 32KB).
      local _su_rx='^([^;&|]*[[:space:]])?(-[[:alpha:]]*c|--command=?)[[:space:]]*('"$_sc_q"'[^'"$_sc_q"']*'"$_sc_q"'|"[^"]*"|[^[:space:];&|]+)'
      _sc_scan="$_sc_scan0"
      for _sc_i in 1 2 3; do
        [[ "$_sc_scan" =~ (^|[[:space:]\;\&\|\(\`])(su|runuser)[[:space:]] ]] || break
        _sb_h="${_sc_scan%%"${BASH_REMATCH[0]}"*}"; _sc_scan="${_sc_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
        [[ "$_sc_scan" =~ $_su_rx ]] || continue
        _sc_body="${BASH_REMATCH[3]}"
        # A slice, not ${v#match}: that strip is quadratic in the match length on bash 3.2.
        _sc_scan="${_sc_scan:${#BASH_REMATCH[0]}}"
        case "$_sc_body" in
          "'"*"'"|'"'*'"') _sc_body="${_sc_body:1:${#_sc_body}-2}" ;;
        esac
        [ -n "$_sc_body" ] && _sc_tails="$_sc_tails ; $_sc_body"
      done
      # The body also feeds the spelling passes below (quote joins, case, $IFS...),
      # which read _sb_src: `sh -c "r''m -rf /"` must join like a bare `r''m -rf /`.
      [ -n "$_sc_tails" ] && { cmd="$cmd$_sc_tails"; _sb_src="$_sb_src$_sc_tails"; }
      ;;
  esac
  # 2026-11-15: `trap 'ACTION' SIGNAL` is a deferred eval: the shell runs ACTION
  # when the signal (or EXIT) fires. Append ACTION as its own segment, like a -c
  # body. Runs after the -c block so `bash -c "trap '…' EXIT"` is seen too. `trap -`
  # and `trap -p` start with a dash and carry no action.
  case "$cmd" in
    *trap\ *)
      local _tr_scan="$cmd" _tr_rx='(^|[;&|(`{]|[[:space:]](then|do|else))[[:space:]]*trap[[:space:]]+(--[[:space:]]+)?([^-[:space:];&|][^[:space:];&|]*)' _tr_tails=""
      for _sc_i in 1 2 3; do
        [[ "$_tr_scan" =~ $_tr_rx ]] || break
        _sb_h="${_tr_scan%%"${BASH_REMATCH[0]}"*}"; _tr_scan="${_tr_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
        sc_join_word_into "${BASH_REMATCH[4]}$_tr_scan"
        case "$_SC_JW" in *[![:space:]]*) _tr_tails="$_tr_tails ; $_SC_JW" ;; esac
      done
      [ -n "$_tr_tails" ] && { cmd="$cmd$_tr_tails"; _sb_src="$_sb_src$_tr_tails"; }
      ;;
  esac
  # v4.2.0: command and process SUBSTITUTION bodies run too. `echo $(<cmd>)`,
  # `x=$(<cmd>)`, a backtick body and `<(<cmd>)` all execute <cmd>, and nothing
  # emitted them as segments, so every segment rule missed them. A here-string
  # or process substitution of echo/printf FED TO A SHELL runs its text as a
  # script. Same append-never-replace rule as -exec and -c above; single-quoted
  # text is inert and is blanked before looking. Fork-free; entered only when
  # one of these forms is present.
  case "$_sb_src" in
    *'$('*|*'`'*|*'<('*|*'>('*|*'<<<'*)
      local _sb_scan="" _sb_r="$_sb_src" _sb_body _sb_q="'" _sb_c
      # A placeholder, not a space: `cut -d'"'` blanked to `cut -d ` read as curl's -d.
      # 2026-11-15: only a single-quoted span OUTSIDE double quotes is inert. In
      # `"x'$(cmd)'y"` the ' are literal and $(cmd) runs; masking '…' there hid it.
      # Walk the quotes left to right: '…' -> _Q_, "…" kept, an escaped quote is text.
      local _sb_rx='^([^'"$_sb_q"'"]*)(['"$_sb_q"'"])' _sb_rs="^[^$_sb_q]*$_sb_q" _sb_rd='^([^"\\]|\\.)*"'
      # Each =~ costs O(length) on bash 3.2, so the walk is quadratic in quotes: 6000
      # '…' spans took 344s and timed the hook out (fail open). Over 4KB nothing is
      # masked, which scans MORE text, never less. Once no ' is left, the rest is as is.
      # shortcut: no masking over 4KB may over-block a huge command; upgrade to a linear awk walk if the FP log shows it.
      [ "${#_sb_r}" -gt 4096 ] && { _sb_scan="$_sb_r"; _sb_r=""; }
      while [[ "$_sb_r" == *"$_sb_q"* ]] && [[ "$_sb_r" =~ $_sb_rx ]]; do
        _sb_scan="$_sb_scan${BASH_REMATCH[1]}"; _sb_c="${BASH_REMATCH[2]}"
        _sb_r="${_sb_r:${#BASH_REMATCH[0]}}"
        case "${BASH_REMATCH[1]}" in
          *\\) _sb_scan="$_sb_scan$_sb_c"; continue ;;
        esac
        if [ "$_sb_c" = "$_sb_q" ]; then
          [[ "$_sb_r" =~ $_sb_rs ]] || { _sb_scan="$_sb_scan$_sb_c"; continue; }
          _sb_scan="${_sb_scan}_Q_"
        else
          [[ "$_sb_r" =~ $_sb_rd ]] || { _sb_scan="$_sb_scan$_sb_c"; continue; }
          _sb_scan="$_sb_scan\"${BASH_REMATCH[0]}"
        fi
        _sb_r="${_sb_r:${#BASH_REMATCH[0]}}"
      done
      _sb_scan="$_sb_scan$_sb_r"
      _sc_tails=""
      for _sc_i in 1 2 3 4 5 6 7 8; do
        # 2026-10-27: `>(cmd)` runs cmd too, and `$( (cmd) )` wraps it in a subshell
        # whose parens the [^()] body refused (cc-safety-net corpus). The space after
        # `$(` is required: `$((...))` is arithmetic, and its backticks are found below.
        if [[ "$_sb_scan" =~ (\$|<|>)\(([[:space:]]+\()?([^()]*)\)?[[:space:]]*\) ]]; then
          _sb_body="${BASH_REMATCH[3]}"
        elif [[ "$_sb_scan" =~ \`([^\`]*)\` ]]; then
          _sb_body="${BASH_REMATCH[1]}"
        else
          break
        fi
        _sb_h="${_sb_scan%%"${BASH_REMATCH[0]}"*}"; _sb_scan="$_sb_h ${_sb_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
        case "$_sb_body" in *[![:space:]]*) _sc_tails="$_sc_tails ; $_sb_body" ;; esac
        # 2026-11-15: a backtick inside a $( ) body was taken with it and never
        # scanned again. Re-queue a body that still holds a substitution.
        case "$_sb_body" in *'$('*|*'`'*|*'<('*|*'>('*) _sb_scan="$_sb_scan ; $_sb_body" ;; esac
      done
      local _sb_sh='(^|[[:space:];&|(])(/[^[:space:]]*/)?(bash|sh|zsh|dash|ksh)[[:space:]]+(<<<|<\((echo|printf)[[:space:]]+)[[:space:]]*('"$_sb_q"'[^'"$_sb_q"']*'"$_sb_q"'|"[^"]*"|[^[:space:];&|)]+)'
      if [[ "$_sb_src" =~ $_sb_sh ]]; then
        _sb_body="${BASH_REMATCH[6]}"
        case "$_sb_body" in
          "'"*"'"|'"'*'"') _sb_body="${_sb_body:1:${#_sb_body}-2}" ;;
        esac
        [ -n "$_sb_body" ] && _sc_tails="$_sc_tails ; $_sb_body"
      fi
      [ -n "$_sc_tails" ] && cmd="$cmd$_sc_tails"
      ;;
  esac
  # 4.3.1: the shell joins a word that quotes or backslashes split, so rules
  # matching the word missed it. APPEND the joined spelling, as above. Entered only
  # when a quote or backslash touches a word character; one sed fork, size-capped.
  # Shell text only: a heredoc body is another language's code (_sb_src stops there).
  case "$_sb_src" in
    *[[:alnum:]_/=][\'\"\\]*)
      if [ "${#_sb_src}" -le 4096 ]; then
        local _sc_j
        # 2026-11-25: two quoted pieces glued together, `"r"'m'` / `'r'"m"`, are one word too.
        _sc_j=$(printf '%s' "$_sb_src" | LC_ALL=C sed -E \
          -e "s/\"([[:alnum:]_./-]*)\"'([[:alnum:]_./-]*)'/\\1\\2/g" -e "s/'([[:alnum:]_./-]*)'\"([[:alnum:]_./-]*)\"/\\1\\2/g" \
          -e "s/([[:alnum:]_])''([[:alnum:]_])/\\1\\2/g" -e 's/([[:alnum:]_])""([[:alnum:]_])/\1\2/g' \
          -e 's/([[:alnum:]_])\\([[:alnum:]_])/\1\2/g' \
          -e "s/([[:alnum:]_/=])'([[:alnum:]_./-]*)'/\\1\\2/g" \
          -e 's/([[:alnum:]_/=])"([[:alnum:]_./-]*)"/\1\2/g' \
          -e "s/(^|[[:space:];&|])'([[:alnum:]_./-]+)'([[:alnum:]_])/\\1\\2\\3/g" \
          -e 's/(^|[[:space:];&|])"([[:alnum:]_./-]+)"([[:alnum:]_])/\1\2\3/g')
        [ -n "$_sc_j" ] && [ "$_sc_j" != "$_sb_src" ] && cmd="$cmd ; $_sc_j"
      fi
      ;;
  esac
  # 2026-11-17 (memokit review): two more spellings the joins above miss. A word
  # quoted WHOLE, `git "push" "--force"`, has no word character touching its quote;
  # a redirect glued to a word, `git push -f>/dev/null` or `origin main>/dev/null`,
  # made the flag `-f>/dev/null` and the branch `main>/dev/null`, so a force push to
  # main fell from deny to ask. APPEND the spelling with both undone. Regex gates
  # (fork-free); the sed runs only when one matches. `->` and `=>` are not redirects
  # worth a fork, so a `-` or `=` before the `>` does not open the gate.
  local _uq_rx="(^|[[:space:];&|])['\"][-[:alnum:]_./+:=]+['\"]([[:space:];&|]|$)" _gr_rx='[^[:space:]<>&|=0-9-]&?[0-9]*>'
  if [ "${#_sb_src}" -le 4096 ] && { [[ "$_sb_src" =~ $_uq_rx ]] || [[ "$_sb_src" =~ $_gr_rx ]]; }; then
    local _sc_u
    # A message value is data, not a flag: `git commit -m '-n'` must not become
    # `-m -n` (--no-verify) in the copy. Blank it first, as sc_blank_data_into does.
    _sc_u=$(printf '%s' "$_sb_src" | LC_ALL=C sed -E \
      -e "s/((^|[[:space:]])(-[aqsvnS]*m|--message|--body|--notes|--title)[[:space:]]+)'[^']*'/\\1''/g" \
      -e 's/((^|[[:space:]])(-[aqsvnS]*m|--message|--body|--notes|--title)[[:space:]]+)"[^"]*"/\1""/g' \
      -e "s/(^|[[:space:];&|])'([-[:alnum:]_./+:=]+)'([[:space:];&|]|$)/\\1\\2\\3/g" \
      -e 's/(^|[[:space:];&|])"([-[:alnum:]_./+:=]+)"([[:space:];&|]|$)/\1\2\3/g' \
      -e "s/(^|[[:space:];&|])'([-[:alnum:]_./+:=]+)'([[:space:];&|]|$)/\\1\\2\\3/g" \
      -e 's/(^|[[:space:];&|])"([-[:alnum:]_./+:=]+)"([[:space:];&|]|$)/\1\2\3/g' \
      -e 's/([^[:space:]<>&|=0-9-])(&?[0-9]*>)/\1 \2/g')
    [ -n "$_sc_u" ] && [ "$_sc_u" != "$_sb_src" ] && cmd="$cmd ; $_sc_u"
  fi
  # 2026-11-15: a QUOTED path as the command word, `"C:\Program Files\Git\bin\git.exe"`
  # or `"/opt/my tools/git"`: the space keeps it one word for the shell but split it
  # here, so the basename rule never saw it. APPEND the bare, lower-case, .exe-less name.
  # Two one-class globs, not `*["']*[/\\]*["']*`: with a / only before the first of
  # 12000 quotes that glob rescans from every quote (3s); the regex below is exact.
  local _qp_gate=""
  case "$_sb_src" in *[/\\]*) case "$_sb_src" in *[\"\']*) _qp_gate=1 ;; esac ;; esac
  case "$_qp_gate" in
    1)
      if [ "${#_sb_src}" -le 16384 ]; then
        local _qp_q="'" _qp_rx _qp_scan=";$_sb_src" _qp_out=";$_sb_src" _qp_w _qp_hit=""
        _qp_rx='([;&|(`{][[:space:]]*)["'"$_qp_q"'][^"'"$_qp_q"']*[/\\]([[:alpha:]][[:alnum:]_-]*)(\.[eE][xX][eE])?["'"$_qp_q"']([[:space:]]|$)'
        for _sc_i in 1 2 3 4 5 6 7 8; do
          [[ "$_qp_scan" =~ $_qp_rx ]] || break
          _sb_h="${_qp_scan%%"${BASH_REMATCH[0]}"*}"; _qp_scan="${_qp_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
          _qp_w="${BASH_REMATCH[2]}"
          case "$_qp_w" in *[[:upper:]]*) _qp_w=$(printf '%s' "$_qp_w" | tr '[:upper:]' '[:lower:]') ;; esac
          # Prefix + suffix, not ${v/x/y}: a quoted y keeps its quotes on bash 3.2,
          # an unquoted one expands `&` on 5.2.
          _sb_h="${_qp_out%%"${BASH_REMATCH[0]}"*}"; _qp_out="$_sb_h${BASH_REMATCH[1]}$_qp_w${BASH_REMATCH[4]}${_qp_out:${#_sb_h}+${#BASH_REMATCH[0]}}"; _qp_hit=1
        done
        [ -n "$_qp_hit" ] && cmd="$cmd ; ${_qp_out#;}"
      fi
      ;;
  esac
  # 2026-10-27, from kenryu42/cc-safety-net's verdict corpus (6983 commands, each
  # passed every guard here): three more spellings the shell resolves before it runs.
  # APPEND the resolved form, as above. Entered only when the form is present.
  #
  # A command word in another case or with .exe: macOS file names ignore case, so
  # `RM -rf /` runs rm, and Git Bash runs `git.exe`. Only known command words are
  # lowercased, and only at command position, so arguments keep their case.
  case "$_sb_src" in
    *[[:upper:]]*|*.[eE][xX][eE]*)
      if [ "${#_sb_src}" -le 16384 ]; then
        local _cf_scan=";$_sb_src" _cf_out=";$_sb_src" _cf_w _cf_l _cf_hit="" _cf_rep
        local _cf_rx='[;&|(`{][[:space:]]*([[:alpha:]][[:alnum:]_-]*)(\.[eE][xX][eE])?([[:space:]]|$)'
        for _sc_i in 1 2 3 4 5 6 7 8; do
          [[ "$_cf_scan" =~ $_cf_rx ]] || break
          _sb_h="${_cf_scan%%"${BASH_REMATCH[0]}"*}"; _cf_scan="${_cf_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
          _cf_w="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"; _cf_l="${BASH_REMATCH[1]}"
          case "$_cf_l" in *[[:upper:]]*) _cf_l=$(printf '%s' "$_cf_l" | tr '[:upper:]' '[:lower:]') ;; esac
          [ "$_cf_l" = "$_cf_w" ] && continue
          case "$_cf_l" in
            rm|git|dd|find|xargs|shred|truncate|chmod|chown|mv|cp|curl|wget|bash|sh|zsh|dash|ksh|\
python|python3|perl|ruby|node|sudo|doas|env|kill|pkill|killall|docker|kubectl|psql|mysql|mkfs|\
wipefs|fdisk|diskutil|crontab|launchctl|rsync|scp|ssh|tar|gh|npm|npx) ;;
            *) continue ;;
          esac
          _cf_rep="${BASH_REMATCH[0]/"$_cf_w"/$_cf_l}"
          _sb_h="${_cf_out%%"${BASH_REMATCH[0]}"*}"; _cf_out="$_sb_h$_cf_rep${_cf_out:${#_sb_h}+${#BASH_REMATCH[0]}}"; _cf_hit=1
        done
        [ -n "$_cf_hit" ] && cmd="$cmd ; ${_cf_out#;}"
      fi
      ;;
  esac
  # `env -S 'cmd args'` splits its string into the command it runs.
  case "$_sb_src" in
    *env*-S*|*env*--split-string*)
      local _es_q="'" _es_rx _es_b
      _es_rx='(^|[[:space:];&|(`])env[[:space:]]+(-[^[:space:]S]*[[:space:]]+)*(-S|--split-string=?)[[:space:]]*('"$_es_q"'[^'"$_es_q"']*'"$_es_q"'|"[^"]*"|[^[:space:];&|]+)([^;&|]*)'
      if [[ "$_sb_src" =~ $_es_rx ]]; then
        _es_b="${BASH_REMATCH[4]}"
        case "$_es_b" in "'"*"'"|'"'*'"') _es_b="${_es_b:1:${#_es_b}-2}" ;; esac
        [ -n "$_es_b" ] && cmd="$cmd ; $_es_b${BASH_REMATCH[5]}"
      fi
      ;;
  esac
  # ANSI-C quoting: `$'\x72\x6d' -rf /` is rm. Decoded with the printf builtin.
  case "$_sb_src" in
    *"\$'"*\\*)
      local _ac_q="'" _ac_scan="$_sb_src" _ac_out="$_sb_src" _ac_rx _ac_d _ac_hit=""
      _ac_rx='\$'"$_ac_q"'([^'"$_ac_q"']*\\[^'"$_ac_q"']*)'"$_ac_q"
      for _sc_i in 1 2 3 4; do
        [[ "$_ac_scan" =~ $_ac_rx ]] || break
        _sb_h="${_ac_scan%%"${BASH_REMATCH[0]}"*}"; _ac_scan="${_ac_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
        printf -v _ac_d '%b' "${BASH_REMATCH[1]}" 2>/dev/null || continue
        _sb_h="${_ac_out%%"${BASH_REMATCH[0]}"*}"; _ac_out="$_sb_h$_ac_d${_ac_out:${#_sb_h}+${#BASH_REMATCH[0]}}"; _ac_hit=1
      done
      [ -n "$_ac_hit" ] && cmd="$cmd ; $_ac_out"
      ;;
  esac
  # `${NAME:-default}` runs as its default when NAME is unset: `cat ${CODEX_HOME:-~/.codex}/auth.json`.
  local _pd_g="" _pd_grx='\$\{.*[-=].*\}'
  [[ "$_sb_src" =~ $_pd_grx ]] && _pd_g=1
  case "$_pd_g" in
    1)
      local _pd_scan="$_sb_src" _pd_out="$_sb_src" _pd_hit=""
      local _pd_rx='\$\{[A-Za-z_][A-Za-z0-9_]*:?[-=]([^{}$]*)\}'
      for _sc_i in 1 2 3 4; do
        [[ "$_pd_scan" =~ $_pd_rx ]] || break
        _sb_h="${_pd_scan%%"${BASH_REMATCH[0]}"*}"; _pd_scan="${_pd_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
        _sb_h="${_pd_out%%"${BASH_REMATCH[0]}"*}"; _pd_out="$_sb_h${BASH_REMATCH[1]}${_pd_out:${#_sb_h}+${#BASH_REMATCH[0]}}"; _pd_hit=1
      done
      [ -n "$_pd_hit" ] && cmd="$cmd ; $_pd_out"
      ;;
  esac
  # A command held in a variable: `W='rm -rf ~'; $W` runs the quoted text.
  case "$_sb_src" in
    *=[\'\"]*\$*)
      local _va_q="'" _va_scan="$_sb_src" _va_rx _va_use _va_n _va_v
      _va_rx='(^|[[:space:];&|(])([A-Za-z_][A-Za-z0-9_]*)=('"$_va_q"'[^'"$_va_q"']*'"$_va_q"'|"[^"]*")'
      for _sc_i in 1 2 3 4; do
        [[ "$_va_scan" =~ $_va_rx ]] || break
        _va_n="${BASH_REMATCH[2]}"; _va_v="${BASH_REMATCH[3]}"
        _sb_h="${_va_scan%%"${BASH_REMATCH[0]}"*}"; _va_scan="${_va_scan:${#_sb_h}+${#BASH_REMATCH[0]}}"
        _va_v="${_va_v:1:${#_va_v}-2}"
        _va_use='(^|[;&|({`][[:space:]]*)\$(\{'"$_va_n"'\}|'"$_va_n"')([^[:alnum:]_]|$)'
        [ -n "$_va_v" ] && [[ "$_sb_src" =~ $_va_use ]] && cmd="$cmd ; $_va_v"
      done
      ;;
  esac
  # $IFS expands to whitespace at run time, so `rm$IFS-rf$IFS/` runs `rm -rf /`
  # while no rule sees a space (GuardFall class B, 2026-07). APPEND the spelling
  # with each $IFS / ${IFS...} (and a trailing empty $1-$9, the usual padding) as a
  # space, like the joins above.
  case "$_sb_src" in
    *'$IFS'*|*'${IFS'*)
      if [ "${#_sb_src}" -le 4096 ]; then
        local _sc_i
        _sc_i=$(printf '%s' "$_sb_src" | LC_ALL=C sed -E \
          -e 's/\$\{IFS[^}]*\}(\$[1-9])?/ /g' -e 's/\$IFS(\$[1-9])?/ /g')
        [ -n "$_sc_i" ] && [ "$_sc_i" != "$_sb_src" ] && cmd="$cmd ; $_sc_i"
      fi
      ;;
  esac
  # Global options before a subcommand (`terraform -chdir=x destroy`): see below.
  sc_hoist_global_opts_into "$cmd"; cmd="$_SC_GO"
  printf '%s\n' "$cmd"
}

# Data in a command -- commit/PR messages, search queries, a search tool's quoted
# pattern, a --help request -- blanked so pattern rules judge only what runs.
# Moved here from safety.sh (v4.2.0): human-approval-gate.sh matched the raw
# command and kept denying data that safety.sh had stopped denying in v4.1.17.
# Result in $_SC_SCAN (no subshell).
sc_blank_data_into() {
  local CMD_SCAN="$1"
  case "$CMD_SCAN" in
    *m\ *|*--message\ *|*--body\ *|*--notes\ *|*--search\ *|*--title\ *)
      # v4.1.19: newlines are folded to \036 around the sed, so a MULTI-LINE
      # message (`git commit -m "subject<newline><newline>body"`) is blanked too;
      # line-by-line sed never saw its closing quote and scanned the body as shell.
      # Clustered short flags too (`git commit -am "..."`, `-qm`). Only
      # git commit's no-argument letters may precede the m, so `sh -cm '...'` can
      # never blank a script body.
      CMD_SCAN=$(printf '%s' "$CMD_SCAN" | tr '\n' '\036' | LC_ALL=C sed -E \
        -e "s/((^|[[:space:]])(-[aqsvnS]*m|--message|--body|--notes|--search|--title)[[:space:]]+)'[^']*'/\1''/g" \
        -e 's/((^|[[:space:]])(-[aqsvnS]*m|--message|--body|--notes|--search|--title)[[:space:]]+)"[^"]*"/\1""/g' | tr '\036' '\n')
      ;;
  esac
  # v4.1.17: a search tool's quoted PATTERN is data too. `grep -E '\.(cs|py|sh)$'`
  # read as a pipe into sh, `grep 'prisma migrate reset' docs` as a DB reset,
  # `grep -E 'blkdiscard|...' hooks/` as a disk wipe - all real commands, all denied.
  # Only a quoted pattern directly after the tool name and its flags (or -e) is
  # blanked; files, pipes and anything chained after stay scanned, and an unquoted
  # or unterminated pattern is left intact. An unquoted pattern is blanked only when
  # it is a plain word (letters, digits, _ . -): `grep -i dropdb $f` was denied, and a
  # word with no $, backtick, glob or quote cannot expand into a command.
  case "$CMD_SCAN" in
    *grep*|*rg\ *|*ag\ *|*ack\ *)
      CMD_SCAN=$(printf '%s' "$CMD_SCAN" | LC_ALL=C sed -E \
        -e "s/((^|[;&|(]|[[:space:]])(e|f)?grep|(^|[;&|(]|[[:space:]])(rg|ag|ack))(([[:space:]]+-[^[:space:]'\"]+)*[[:space:]]+)'[^']*'/\1\6''/g" \
        -e 's/((^|[;&|(]|[[:space:]])(e|f)?grep|(^|[;&|(]|[[:space:]])(rg|ag|ack))(([[:space:]]+-[^[:space:]'"'"'"]+)*[[:space:]]+)"[^"]*"/\1\6""/g' \
        -e 's/((^|[;&|(]|[[:space:]])(e|f)?grep|(^|[;&|(]|[[:space:]])(rg|ag|ack))(([[:space:]]+-[^[:space:]'"'"'"]+)*[[:space:]]+)[A-Za-z0-9_.][A-Za-z0-9_.-]*([[:space:];&|)]|$)/\1\6""\8/g')
      # 4.4.3: with several -e patterns only the first was blanked, so the next one was
      # scanned as a command (block log 2026-11-02, a grep for SQL text). Repeat for a
      # quoted pattern right after -e/--regexp, stepping over flags and patterns already
      # blanked, until nothing changes (at most 8). File operands stay scanned.
      local _gp_prev="" _gp_n=0
      case "$CMD_SCAN" in *" -e "*|*" --regexp "*) : ;; *) _gp_n=8 ;; esac
      while [ "$_gp_prev" != "$CMD_SCAN" ] && [ "$_gp_n" -lt 8 ]; do
        _gp_prev="$CMD_SCAN"; _gp_n=$((_gp_n + 1))
        CMD_SCAN=$(printf '%s' "$CMD_SCAN" | LC_ALL=C sed -E \
          -e "s/((^|[;&|(]|[[:space:]])(e|f)?grep|(^|[;&|(]|[[:space:]])(rg|ag|ack))(([[:space:]]+(-[^[:space:]'\"]+|''|\"\"))*[[:space:]]+(-e|--regexp)[[:space:]]+)'[^']+'/\1\6''/g" \
          -e 's/((^|[;&|(]|[[:space:]])(e|f)?grep|(^|[;&|(]|[[:space:]])(rg|ag|ack))(([[:space:]]+(-[^[:space:]'"'"'"]+|'"''"'|""))*[[:space:]]+(-e|--regexp)[[:space:]]+)"[^"]+"/\1\6""/g')
      done
      ;;
  esac

  # 2026-10-15: an echo whose output goes to the terminal is data. A lone echo was
  # already exempt (safety.sh fast path), but chained to a grep its quoted text was
  # scanned: `echo "=== DROP TABLE ===" && grep ...` denied (block log, twice).
  # Only a quoted argument directly followed by &&, ||, ; or the end is blanked, so
  # `echo "..." | psql`, `echo "..." > f.sql`, and echo inside $() or backticks
  # (closed by ) or `) stay scanned. A double-quoted body holding $, a backtick or
  # a backslash is left alone: the shell still expands "$(rm ...)" inside it.
  case "$CMD_SCAN" in
    *echo\ *)
      CMD_SCAN=$(printf '%s' "$CMD_SCAN" | LC_ALL=C sed -E \
        -e "s/((^|[;&]|[[:space:]])echo([[:space:]]+-[neE]+)*[[:space:]]+)'[^']*'([[:space:]]*(&&|\|\||;|$))/\1''\4/g" \
        -e 's/((^|[;&]|[[:space:]])echo([[:space:]]+-[neE]+)*[[:space:]]+)"[^"$`\\]*"([[:space:]]*(&&|\|\||;|$))/\1""\4/g')
      ;;
  esac

  # v4.2.0: a `gh search <kind> "<query>"` query is data, and a gh command asking for
  # --help runs nothing. Both were denied by the patterns their text happened to name.
  # 4.4.3: the same query sent as `gh api …search/… -f q='…'` is data too. Only the q
  # field of a search endpoint, and a double-quoted one only with no $, backtick or
  # backslash (the shell would still expand those).
  case "$CMD_SCAN" in
    *gh\ *)
      CMD_SCAN=$(printf '%s' "$CMD_SCAN" | LC_ALL=C sed -E \
        -e "s/(gh[[:space:]]+search[[:space:]]+[a-z]+[[:space:]]+)'[^']*'/\1''/g" \
        -e 's/(gh[[:space:]]+search[[:space:]]+[a-z]+[[:space:]]+)"[^"]*"/\1""/g' \
        -e "s/(gh[[:space:]]+api[[:space:]][^;&|]*search\/[^;&|]*(-f|-F|--field|--raw-field)[[:space:]]+)q='[^']*'/\1q=''/g" \
        -e "s/(gh[[:space:]]+api[[:space:]][^;&|]*search\/[^;&|]*(-f|-F|--field|--raw-field)[[:space:]]+)'q=[^']*'/\1''/g" \
        -e 's/(gh[[:space:]]+api[[:space:]][^;&|]*search\/[^;&|]*(-f|-F|--field|--raw-field)[[:space:]]+)q="[^"$`\\]*"/\1q=""/g' \
        -e 's/(gh[[:space:]]+api[[:space:]][^;&|]*search\/[^;&|]*(-f|-F|--field|--raw-field)[[:space:]]+)"q=[^"$`\\]*"/\1""/g' \
        -e 's/(^|[;&|(]|[[:space:]])gh[[:space:]][^;&|]*[[:space:]](--help|-h)([[:space:]][^;&|]*)?$/\1gh help/' \
        -e 's/(^|[;&|(]|[[:space:]])gh[[:space:]][^;&|]*[[:space:]](--help|-h)([[:space:]][^;&|]*)?([;&|])/\1gh help \4/g')
      ;;
  esac
  # 2026-11-17 (memokit review): `eval "$(ssh-agent -s)"` evals the env setup a local
  # tool prints, and the blanket eval rule denied it. Only these emitters, only plain
  # arguments: the eval word becomes `:`. The substitution body is still appended by
  # normalize_cmd and checked by every rule; `eval "$(curl …)"` stays denied. The
  # substitution must be eval's WHOLE argument list (eval runs every argument): a
  # second argument after it keeps the eval, so it stays denied.
  case "$CMD_SCAN" in
    *eval*'$('*)
      CMD_SCAN=$(printf '%s' "$CMD_SCAN" | LC_ALL=C sed -E \
        -e 's/(^|[;&|(]|[[:space:]])eval([[:space:]]+"?\$\((ssh-agent|brew[[:space:]]+shellenv|(pyenv|rbenv|nodenv|jenv|zoxide|starship|direnv|fnm|mise|rtx)[[:space:]]+(init|env|hook|activate))([[:space:]]+[-[:alnum:]_.]+)*\)"?[[:space:]]*([;&|)]|$))/\1:\2/g')
      ;;
  esac
  # 2026-11-17: a `|` inside SINGLE quotes is a literal, not a pipe. The pipe-into-shell
  # rule read `git log --format='%s|bash|%h'`, a sed expression naming `PostToolUse|Bash|`
  # and `printf 'a|sh|b'` as a pipe into bash. Mask those pipes in the scan copy only.
  # A real quote-state scan, not a regex: `echo "it's" | sh` must keep its pipe. It
  # gives up (no masking) on an unbalanced quote and on a heredoc, whose body is another
  # language's text, and on `$(`, backticks and an unquoted `#` comment, which it does not
  # model (a nested quote or a comment apostrophe would flip its state and mask a real pipe).
  # `sh -c '…'` bodies are judged on the unquoted copy normalize_cmd appends, so masking the quoted original hides nothing that runs.
  case "$CMD_SCAN" in
    *"<<"*) ;;
    *"'"*"|"*[sS][hH]*)
      # Fork only when a `|` is followed by a shell name: the one shape the rule reads.
      if [ "${#CMD_SCAN}" -le 16384 ] && [[ "$CMD_SCAN" =~ \|[[:space:]]*[bBzZdDkK]?[aA]?[sS][hH] ]]; then
        local _qm
        _qm=$(printf '%s' "$CMD_SCAN" | python3 -c '
import sys
s = sys.stdin.read(); out = []; q = None; i = 0
while i < len(s):
    c = s[i]
    if q != chr(39) and q != "$" and (c == chr(96) or (c == "$" and s[i+1:i+2] == "(")):
        sys.exit(1)
    if q is None:
        if c == "#" and (i == 0 or s[i-1] in " \t\n;&|("): sys.exit(1)
        if c == "\\": out.append(s[i:i+2]); i += 2; continue
        if c == "$" and s[i+1:i+2] == chr(39): q = "$"; out.append("$" + chr(39)); i += 2; continue
        if c in (chr(39), chr(34)): q = c
    elif q == chr(39):
        if c == chr(39): q = None
        elif c == "|": c = " "
    elif q == "$":
        if c == "\\": out.append(s[i:i+2]); i += 2; continue
        if c == chr(39): q = None
    elif q == chr(34):
        if c == "\\": out.append(s[i:i+2]); i += 2; continue
        if c == chr(34): q = None
    out.append(c); i += 1
if q is not None:
    sys.exit(1)
sys.stdout.write("".join(out))
' 2>/dev/null) && CMD_SCAN="$_qm"
      fi
      ;;
  esac
  _SC_SCAN="$CMD_SCAN"
}

# 2026-11-07 (applygate review): a global option between a CLI and its subcommand
# hid the subcommand from every rule anchored on `<tool> <subcommand>`:
# `terraform -chdir=envs/prod destroy` was allowed while `terraform destroy` was
# denied. A sweep found 14 of 23 such forms weaker than their bare spelling (git
# already had this, in _sc_wrapper_prelude_into). APPENDS a copy with the global
# options dropped (`cmd ; copy`), as the other normalizations do, so a rule matches
# either spelling. Options that take a separate value are listed per tool; any other
# `-x` / `-x=v` is one token. Result in $_SC_GO, no subshell.
# ponytail: a quoted value with a space (`--context "a b"`) ends the scan early, so
# that one spelling stays hidden; shlex-grade parsing if it ever shows up.
sc_hoist_global_opts_into() {
  _SC_GO="$1"
  case "$1" in
    *terraform[[:space:]]-*|*tofu[[:space:]]-*|*terragrunt[[:space:]]-*|*kubectl[[:space:]]-*|*helm[[:space:]]-*|\
    *az[[:space:]]-*|*docker[[:space:]]-*|*npm[[:space:]]-*|*pnpm[[:space:]]-*|*yarn[[:space:]]-*|*aws[[:space:]]-*|*gcloud[[:space:]]-*|\
    *pulumi[[:space:]]-*|*gh[[:space:]]-*) : ;;
    *) return 0 ;;
  esac
  local scan="$1" out="$1" tool rest used tok vals _i
  local rx='(^|[[:space:];&|(`])(terraform|tofu|terragrunt|kubectl|helm|az|docker|npm|pnpm|yarn|aws|gcloud|pulumi|gh)([[:space:]]+-.*)$'
  for _i in 1 2 3 4; do
    [[ "$scan" =~ $rx ]] || break
    tool="${BASH_REMATCH[2]}"; rest="${BASH_REMATCH[3]}"; used=""
    case "$tool" in
      terraform|tofu) vals=" " ;;
      terragrunt) vals=" --terragrunt-working-dir --working-dir " ;;
      kubectl) vals=" -n --namespace --context --cluster --kubeconfig -s --server --user --token --as --as-group --as-uid --certificate-authority --client-certificate --client-key --cache-dir --request-timeout --tls-server-name -v --v " ;;
      helm) vals=" -n --namespace --kube-context --kubeconfig --kube-apiserver --kube-token --kube-as-user --kube-as-group --kube-ca-file --registry-config --repository-config --repository-cache --burst-limit --qps " ;;
      aws) vals=" --profile --region --output --endpoint-url --query --cli-connect-timeout --cli-read-timeout --ca-bundle --color " ;;
      gcloud) vals=" --project --account --configuration --verbosity --impersonate-service-account --format --billing-project --flags-file " ;;
      az) vals=" --subscription --output -o --query " ;;
      docker) vals=" --context -c -H --host --config -l --log-level --tlscacert --tlscert --tlskey " ;;
      npm|pnpm|yarn) vals=" --prefix -C --dir --cwd --workspace -w --filter " ;;
      pulumi) vals=" -C --cwd --color -v --verbose --profiling --tracing " ;;
      gh) vals=" -R --repo " ;; # cobra: `gh -R o/r release delete` runs (verified 2026-11-09)
    esac
    while :; do
      _sc_ltrim_into "$rest"; tok=$_SC_LT; used+="${rest:0:${#rest}-${#tok}}"; rest="$tok"
      tok="${rest%%[[:space:];&|)]*}"
      case "$tok" in
        --|-|'') break ;;
        -*) used+="$tok"; rest="${rest#"$tok"}"
            case "$vals" in *" $tok "*)
              _sc_ltrim_into "$rest"; tok=$_SC_LT; used+="${rest:0:${#rest}-${#tok}}"; rest="$tok"
              tok="${rest%%[[:space:];&|)]*}"; used+="$tok"; rest="${rest#"$tok"}" ;;
            esac ;;
        *) break ;;
      esac
    done
    # Replacement via a variable: bash 3.2 keeps the quotes of a quoted literal one.
    tok="$tool "; [ -n "$used" ] && out="${out/"$tool$used"/$tok}"
    scan="$rest"
  done
  [ "$out" != "$1" ] && _SC_GO="$1 ; $out"
  return 0
}

# Split a shell command on &&, ||, ;, |  into individual segments.
# Quote-aware: separators inside ' " ` are not split on.
# Each segment is normalized (sudo/command/env stripped).
# Output: one segment per line.
split_segments() {
  local cmd="$1"
  # v4.2.0: a backslash-newline is a line continuation: the shell joins the lines, so
  # `rm \<newline> -rf /` IS `rm -rf /`. Unjoined, the newline split cut it into
  # `rm \` and `-rf /`, neither a complete rm (self-audit). Joined HERE, for the
  # segment rules only (here, with a space). normalize_cmd also joins (with ''), by parity: an even
  # backslash run before the newline is literal backslashes plus a real separator (sc_join_cont_into).
  # Windows python prints CRLF, so the continuation can arrive as backslash-CR-LF,
  # and a CRLF already in the command doubles to CR-CR-LF. Drop CRs before LF.
  # Past 3000 chars ${v//x/y} is quadratic on bash 3.2 (16 KB of CRLF lines took 30 s): one sed pass
  # drops every CR run before an LF. The X sentinel keeps the last line's own trailing CRs and newlines.
  if [ "${#cmd}" -gt 3000 ]; then
    case "$cmd" in *$'\r\n'*) _crlf=$(printf '%sX' "$cmd" | LC_ALL=C sed $'s/\r*$//') && cmd="${_crlf%X}" ;; esac
  fi
  while :; do case "$cmd" in *$'\r\n'*) cmd="${cmd//$'\r\n'/$'\n'}" ;; *) break ;; esac; done
  sc_join_cont_into "$cmd" ' '; cmd="$_SC_JC"
  # v2.8.12: fork-free fast-path. The python splitter only earns its ~31ms fork
  # when the command actually contains a shell separator (&& || ; |). Most Bash
  # calls (npm test, git status, cat x) have none → a single segment. Any of
  # those chars ANYWHERE (even inside quotes) falls through to the quote-aware
  # python splitter, so this can never mis-split a quoted separator.
  case "$cmd" in
    # v2.29.33: newline added. It is a shell separator like the rest, and
    # omitting it sent `true<newline>nohup rm -rf /` down the single-segment
    # path, where only the FIRST command had its wrapper stripped.
    *'&'*|*'|'*|*';'*|*$'\n'*) ;;
    *)
      local seg="$cmd"
      # Mirror the python per-segment logic (strip() first, THEN prefixes) so the
      # fast-path is self-contained and order-identical to the fork path.
      _sc_ltrim_into "$seg"; _sc_rtrim_into "$_SC_LT"; seg="$_SC_RT"
      _sc_wrapper_prelude_into "$seg"; seg="$_SC_WP"
      while [[ "$seg" =~ ^[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+ ]]; do seg="${seg#"${BASH_REMATCH[0]}"}"; done
      [ -n "$seg" ] && printf '%s\n' "$seg"
      return ;;
  esac
  CMD_INPUT="$cmd" python3 -c "
import os, re
cmd = os.environ.get('CMD_INPUT', '')

# Walk char-by-char, track quote state, split on shell separators outside quotes.
segments = []
buf = []
i = 0
n = len(cmd)
quote = None  # current quote char or None

while i < n:
    c = cmd[i]
    if quote:
        # Inside a quoted region — include verbatim, watch for closing quote
        buf.append(c)
        if c == '\\\\' and i + 1 < n and quote == '\"':
            # In double quotes, backslash escapes next char
            buf.append(cmd[i + 1])
            i += 2
            continue
        if c == quote:
            quote = None
        i += 1
        continue
    if c in ('\"', \"'\", '\`'):
        quote = c
        buf.append(c)
        i += 1
        continue
    # Two-char operators
    if c == '&' and i + 1 < n and cmd[i + 1] == '&':
        segments.append(''.join(buf)); buf = []; i += 2; continue
    if c == '|' and i + 1 < n and cmd[i + 1] == '|':
        segments.append(''.join(buf)); buf = []; i += 2; continue
    # Single-char separators. '\n' included in v2.26.17 because a newline separates
    # commands exactly as ';' does; reached only outside quotes, so a newline inside a
    # quoted string still does not split. NOTE (2.26.18): this was NOT what fixed the
    # indented-continuation evasion -- safety.sh's read loop already split segment
    # output on newlines. The fix was allowing leading whitespace in the ^-anchored
    # rm/mv checks. This stays as defence in depth for 'a && b' plus newline shapes.
    # (No backticks in this block: it lives inside python3 -c "...", where bash would
    #  treat them as command substitution and RUN them.)
    if c == ';' or c == '|' or c == '&' or c == '\n':
        segments.append(''.join(buf)); buf = []; i += 1; continue
    buf.append(c)
    i += 1
segments.append(''.join(buf))

# Strip leading sudo/command/env (mirrors normalize_cmd)
prefixes = re.compile(r'^(sudo|command|env)\s+')
# v2.6.80: strip leading POSIX inline env-var assignments (VAR=value cmd ...).
# Same bypass class found in normalize_cmd — segments after a separator can
# also start with FOO=bar (a chained segment after a separator).
env_var = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*=\S*\s+')
for seg in segments:
    seg = seg.strip()
    # v2.29.33: prefix stripping REMOVED here on purpose. It handled only the
    # bare forms, so an option-carrying wrapper came out with its OPTIONS left at
    # the front -- no longer starting with a wrapper word, so the shared bash
    # stripper below could not recognise it either. One stripper, one place:
    # _sc_strip_wrapper_prelude. (No backticks in this block: bash would
    # command-substitute them, as it did when this comment was first written.)
    while True:
        m = env_var.match(seg)
        if not m:
            break
        seg = seg[m.end():].lstrip()
    if seg:
        print(seg)
" 2>/dev/null | while IFS= read -r _seg; do
    # Windows python ends each line with CRLF. The CR counts in the length sc_extra_into sends to awk, which
    # drops it, so the second reading lost the first characters of the command.
    _seg="${_seg%$'\r'}"
    # The python splitter strips only sudo/command/env (its own historical copy).
    # Re-run every segment through the shared stripper so the separator path and
    # the fork-free path cannot drift apart again.
    _sc_wrapper_prelude_into "$_seg"; _seg="$_SC_WP"
    [ -n "$_seg" ] && printf '%s\n' "$_seg"
  done
}

# Second reading (hooks/lib-cmd-extra.sh). $1 = the raw command, $2 = split_segments output,
# $3 = the normalized command (equal to $2 when the splitter gave nothing: no python).
# $4 = 1: only the commands of the line itself, not text run by eval, trap or -c (the allow list).
# _SC_XS = the segments $2 misses, one per line, or empty. _SC_XC = 1: a cap was hit, the reading is incomplete.
# Never append _SC_XS to the segments of a hook that asks: judge it apart, after the verdict (sc_extra_pass).
# Missing file, missing awk, a crash: _SC_XS stays empty. Always returns 0.
_SC_XS="" _SC_XC="" _SC_XS_AWK="" _SC_XV="" _SC_XO=""
# $1, $2, $3 as for sc_extra_into. 0 = a second reading can differ.
_sc_extra_gate() {
  local LC_ALL=C _x_q="" _x_go=""
  # Gate, no fork: a second reading can only differ when one of these is present.
  case "$1" in *[\'\"]*) _x_q=1 ;; esac
  case "$1" in
    *\`*|*=*|*\\[\'\"\`]*|*' do '*|*' do'$'\n'*) _x_go=1 ;;
    *'#'*) case "$_x_q$1" in 1*|*\\*) _x_go=1 ;; esac ;;
    *'$('*|*'${'*|*'(('*) _x_go=$_x_q ;;
    *$'\n'*) case "$1" in *trap*) _x_go=1 ;; esac ;;
  esac
  # The splitter gave nothing back but the whole line (no python): read it here.
  if [ -z "$_x_go" ] && [ "$2" = "${3:-}" ]; then case "$1" in *[\;\&\|]*|*$'\n'*) _x_go=1 ;; esac; fi
  [ -n "$_x_go" ]
}
sc_extra_into() {
  _SC_XS=""; _SC_XC=""
  # Characters, as safety.sh counts them, so before the C locale below.
  local _x_c=${#1} _x_t=$SECONDS
  _sc_extra_gate "$1" "$2" "${3:-}" || return 0
  local LC_ALL=C _x_o _x_l _x_h _x_n=0 _x_max=32768
  # Longer than safety.sh reads at all.
  case "${SUPERCHARGER_GUARD_MAX_WORK:-}" in ''|*[!0-9]*|??????????*) ;; *) if [ "$SUPERCHARGER_GUARD_MAX_WORK" -gt "$_x_max" ]; then _x_max=$SUPERCHARGER_GUARD_MAX_WORK; fi ;; esac
  if [ "$_x_c" -gt "$_x_max" ]; then _SC_XC=1; return 0; fi
  if [ -z "$_SC_XS_AWK" ]; then
    # Read as text, not sourced: a half-written file must not be a syntax error inside an exit trap.
    _x_o=""; [ ! -r "${BASH_SOURCE[0]%/*}/lib-cmd-extra.sh" ] || _x_o=$(<"${BASH_SOURCE[0]%/*}/lib-cmd-extra.sh") || return 0
    case "$_x_o" in *"_SC_XS_AWK='"*"'") ;; *) return 0 ;; esac
    _x_o="${_x_o#*_SC_XS_AWK=\'}"; _SC_XS_AWK="${_x_o%\'}"
  fi
  _x_o=$(printf '%s\n%s%s' "${#2}" "$2" "$1" | LC_ALL=C awk -v noq="${4:-}" "$_SC_XS_AWK" 2>/dev/null) || return 0
  case "$_x_o" in K) return 0 ;; C*) _SC_XC=1 ;; K$'\n'*) ;; *) return 0 ;; esac
  while IFS= read -r _x_l; do
    _x_n=$((_x_n + 1)); [ "$_x_n" -gt 1 ] || continue
    if [ $((SECONDS - _x_t)) -ge 4 ]; then _SC_XC=1; break; fi
    # The shared stripper does what is left (script -c, git options, `chroot`), on the head only: one
    # long segment must not cost a second full pass.
    _x_h="${_x_l:0:2048}"; _sc_wrapper_prelude_into "$_x_h"; _x_l="$_SC_WP${_x_l:2048}"
    [ "${#_x_l}" -gt 1024 ] || while [[ "$_x_l" == *"  "* ]]; do _x_l="${_x_l//  / }"; done
    [ -n "$_x_l" ] || continue
    if [ "${#2}" -le 8192 ]; then case $'\n'"$2"$'\n' in *$'\n'"$_x_l"$'\n'*) continue ;; esac; fi
    _SC_XS="${_SC_XS:+$_SC_XS$'\n'}$_x_l"
  done <<< "$_x_o"
  return 0
}

# The extra pass of a hook that can ask (safety.sh, git-safety.sh). Called from its EXIT trap, only when the hook
# ends with rc 0, so the verdict of the released reading is complete: a deny never gets here, and an ask is held in
# _SC_HELD (lib-deny.sh), already recorded. $1 = the function that judges $_SC_XS, $2 = $SECONDS at hook start.
# The reader and $1 run in a killed-on-time subshell: no variable, trap or exit of it reaches the hook. Returns 2 when
# the hook has to deny, or when a waiting answer cannot be written. An ask of the hook can only stay or become a deny.
sc_extra_pass() {
  local _p_r=0 _p_n
  # An ask that nobody can answer became a deny (a skill that is loading): final.
  if [ "$_SC_HELD_D" = deny ]; then sc_flush_held || return 2; return 0; fi
  # No fork for a command the reader has nothing to say about.
  if ! _sc_extra_gate "$COMMAND" "$SEGMENTS" "$CMD"; then sc_flush_held || return 2; return 0; fi
  _SC_XV=""; _SC_XO=""; _SC_XC=""
  # Only safety.sh and git-safety.sh call this, both registered with 30 s, so everything ends by about 24 s.
  _p_n=$((24 - (SECONDS - $2))); [ "$_p_n" -le 8 ] || _p_n=8
  if [ "$_p_n" -lt 1 ]; then _SC_XV=late; else
    _SC_XO=$(_sc_extra_run "$1" "$_p_n") || _p_r=$?
    # First line: `X`, or `X1` when a cap was hit. Missing: the reading did not finish.
    case "$_SC_XO" in X1*) _SC_XC=1 ;; esac
    case "$_p_r:$_SC_XO" in
      2:*|*'"permissionDecision":"'deny'"'*) _SC_XV=deny ;;
      0:*'"permissionDecision":"'ask'"'*) _SC_XV=ask ;;
      # Killed: by the timer, or by one that could not wait (no `sleep`). Either way not checked.
      137:*) _SC_XV=late ;;
    esac
    case "$_SC_XO" in *$'\n'*) _SC_XO=${_SC_XO#*$'\n'} ;; *) _SC_XO="" ;; esac
  fi
  if [ "$_SC_XV" = deny ]; then [ -z "$_SC_XO" ] || printf '%s\n' "$_SC_XO"; return 2; fi
  if [ -z "$_SC_HELD_D" ]; then
    if [ "$_SC_XV" = ask ]; then _SC_HELD=$_SC_XO
    elif [ -n "$_SC_XC" ] || [ "$_SC_XV" = late ]; then
      # No blast count here: it walks directories, and this is outside the timer.
      [ "${_ALLOW_HIT:-0}" = 1 ] || SUPERCHARGER_BLAST=0 SC_ASK_KEEP=1 sc_decision ask "this command holds commands that could not all be checked in time (too many, too deeply nested, or the machine is busy), so part of it was NOT checked." "split the command into smaller ones"
    fi
  fi
  sc_flush_held || return 2
  return 0
}
# What runs under the timer: the reading, then the rules of the hook on what it found.
_sc_extra_body() {
  sc_extra_into "$COMMAND" "$SEGMENTS" "$CMD"
  printf 'X%s\n' "$_SC_XC"
  [ -n "$_SC_XS" ] || return 0
  # shellcheck disable=SC2034
  if [ -n "$_SC_XC" ]; then SC_ASK_KEEP=1; fi
  "$1"
}
# _sc_extra_body $1 in a process group of its own, killed after $2 seconds (rc 137).
_sc_extra_run() {
  local _r_p _r_k _r_c=0
  trap - EXIT ERR; set +e
  exec 3>&2 2>/dev/null
  set -m
  ( _SC_HOLD=""
    # The verdict of the hook is an ask: nothing here may record or word another one.
    # shellcheck disable=SC2034
    if [ -n "$_SC_HELD_D" ]; then SUPERCHARGER_BLAST=0; sc_mark_guard_ask() { :; }; fi
    _sc_extra_body "$1" ) 2>&3 3>&- &
  _r_p=$!
  ( sleep "$2"; kill -KILL -- "-$_r_p" || kill -KILL "$_r_p" ) >/dev/null </dev/null 3>&- &
  _r_k=$!
  set +m
  wait "$_r_p" || _r_c=$?
  kill -KILL -- "-$_r_k" || kill -KILL "$_r_k"
  wait "$_r_k"
  # Again: a `sleep` that was being forked at the first kill was not in the group yet (1 run in 10).
  kill -KILL -- "-$_r_k"
  exit "$_r_c"
}
