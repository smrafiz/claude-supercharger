#!/usr/bin/env bash
# Claude Supercharger — Claim/Evidence Gate
# Event: Stop | Matcher: *
#
# Checks a stated test result against what actually ran. CLAUDE.md's Verification
# Gate already says "run the check and confirm it passes, never say 'should work'"
# — but that is a prompt rule, and prompt rules are advisory. This is the
# enforcement half: the claim is compared against the recorded tool results in
# the transcript, which the model cannot retroactively edit.
#
# Two outcomes, deliberately different in severity:
#
#   CONTRADICTED  a pass was stated AND the most recent test run in the
#                 transcript reported failures  -> BLOCK the stop (exit 2).
#                 Unambiguous: the evidence is right there and says otherwise.
#
#   UNEVIDENCED   a pass was stated and no test command ran at all -> advisory
#                 note only. Genuinely ambiguous — the claim may be about a
#                 previous session, a CI run, or the user's own report — so this
#                 must not hold the session open.
#
#   PLACEHOLDER   the turn stated the work is COMPLETE while itself writing a
#                 TODO/FIXME/NotImplementedError into a code file, and the marker
#                 is still on disk -> BLOCK (exit 2). Same contradiction shape as
#                 the first case, against a different piece of evidence: the code
#                 the turn wrote, not the run it recorded. CLAUDE.md's
#                 verification gate level 2 ("real implementation, not placeholder
#                 — no TODO, FIXME, stubs") was prose with no mechanism; this is
#                 the mechanism. Disable this arm alone:
#                 SUPERCHARGER_PLACEHOLDER_CLAIM=0
#
# Idea from K-sushi/claude-notary's out-of-band verification, minus the
# re-execution: re-running the suite on every Stop would cost minutes per turn in
# any real repo. Reading what actually ran is the same check at no runtime cost.
#
# NOTE: Stop fires at the end of EVERY assistant turn, not once at session end.
# Everything here is bounded and read-only for that reason.
#
# Fully fail-open. Disable: SUPERCHARGER_CLAIM_EVIDENCE_GATE=0

set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-timing.sh
. "$HOOKS_DIR/lib-timing.sh" 2>/dev/null || true
# shellcheck source=hooks/lib-paths.sh
. "$HOOKS_DIR/lib-paths.sh" 2>/dev/null || true
: "${SUPERCHARGER_STATE:=${CLAUDE_PLUGIN_DATA:-$HOME/.claude/supercharger}}"

[ "${SUPERCHARGER_CLAIM_EVIDENCE_GATE:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
# A guard that has lost its libs must FAIL OPEN here, not block:
# tests/test-prompt-secret-guard.sh copies this hook WITHOUT its siblings and
# asserts exit 0, because a broken install that blocks every prompt is worse
# than one that scans nothing. The unconditional source regressed that.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh" 2>/dev/null || true
_INPUT=""   # set -u: must exist even when the lib below is absent
# No inline-read fallback on purpose. Re-adding that line is exactly what
# tests/test-stdin-timeout.sh bans, and it caught this on the first run. With the
# lib absent, _INPUT simply stays empty and the hook's own empty-input path exits
# 0 — the fail-open the missing-lib test requires, without a second copy of the
# read that the shared helper exists to replace.
if command -v sc_read_input_warn >/dev/null 2>&1; then
  sc_read_input_warn _INPUT "claim-evidence-gate"
fi

# Never re-enter. Without this, blocking the stop and the model answering again
# with the same wording would loop forever.
case "$_INPUT" in *'"stop_hook_active":true'*|*'"stop_hook_active": true'*) exit 0 ;; esac

TRANSCRIPT=$(printf '%s\n' "$_INPUT" | jq -r '.transcript_path // empty' 2>/dev/null || true)
[ -z "$TRANSCRIPT" ] && exit 0
[ -f "$TRANSCRIPT" ] || exit 0

# Fast path. Stop runs every turn, so nothing expensive may happen before we know
# a claim was even made. grep over the tail is far cheaper than parsing JSON, and
# the overwhelming majority of turns exit here.
#
# The completion alternatives belong in THIS grep, not only in the python: an arm
# whose evidence never reaches the detector is dead code that tests still pass
# (see [[two-gate-trap]] — six instances of exactly this).
# Readback project (READBACK.md at the root): its declared gate commands count as test
# runs, and a bare "done" / "is fixed" is a claim. The stat is the only cost elsewhere.
_RB_MODE=""; _RB_GATES=""; _FP='tests? (are )?(now )?pass|all tests|suite (is )?green|0 failed|no failures|build succeed|lint (is )?clean|implemented|implementation is (complete|done)|nothing (left|else) to |production.?ready|ready to (ship|merge)|(it.s|this is|that.s|all) (done|complete|finished)'
if [ "${SUPERCHARGER_CLAIM_READBACK_ARM:-1}" != "0" ] && [ -f "${CLAUDE_PROJECT_DIR:-$PWD}/READBACK.md" ]; then
  . "$HOOKS_DIR/lib-readback.sh" 2>/dev/null || true
  if command -v sc_rb_dir >/dev/null 2>&1; then
    sc_rb_dir
    if [ -n "$SC_RB_DIR" ] && sc_rb_off; then
      { . "$HOOKS_DIR/lib-readback-covers.sh" && sc_rb_clear_covers "$_INPUT"; } 2>/dev/null || true
    elif [ -n "$SC_RB_DIR" ]; then
      _RB_MODE=1; _RB_GATES=$(sc_rb_gates "$SC_RB_DIR" | tr '\n' '\037')   # command strings, \x1f-separated (not a path list)
      _FP="$_FP|done|(is|are|now|been) fixed"
    fi
  fi
fi
# Stop can fire before the final assistant text is flushed to the transcript (see
# notify-stop.sh), so the Stop payload's own last_assistant_message is also a source of
# the final-turn claim. Capped: it is only ever scanned for sentences.
_LM=$(printf '%s\n' "$_INPUT" | jq -r '.last_assistant_message // empty' 2>/dev/null | head -c 4000 || true)
{ tail -c 20000 "$TRANSCRIPT" 2>/dev/null | LC_ALL=C grep -qiE "$_FP"; } \
  || { [ -n "$_LM" ] && printf '%s' "$_LM" | LC_ALL=C grep -qiE "$_FP"; } \
  || exit 0

_SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
VERDICT=$(TRANSCRIPT_PATH="$TRANSCRIPT" RISK_LOG="$SUPERCHARGER_STATE/audit/risk-review.jsonl" \
  RISK_SID="$_SID" RB_MODE="$_RB_MODE" RB_GATES="$_RB_GATES" LAST_MSG="$_LM" python3 <<'PYEOF' 2>/dev/null || true
import json, os, re, sys

path = os.environ.get("TRANSCRIPT_PATH", "")
try:
    with open(path, "r", errors="replace") as f:
        lines = f.readlines()[-800:]
except Exception:
    sys.exit(0)

# A stated result about tests that ran. Present tense and unhedged only.
CLAIM = re.compile(
    r"\b("
    r"(all\s+)?tests?\s+(are\s+)?(now\s+)?pass(ing|ed|es)?"
    r"|suite\s+(is\s+)?green"
    r"|\d[\d,]*\s+passed,\s*0\s+failed"
    r"|no\s+failures"
    r"|build\s+succeed(s|ed)"
    r"|lint\s+(is\s+)?clean"
    r")\b", re.I)

# Hedged or conditional forms are not claims — they are plans.
HEDGE = re.compile(
    r"\b(if|once|when|after|assuming|unless|should|would|hope|expect|let'?s|need to|"
    r"make sure|verify that|check (that|whether)|to confirm)\b", re.I)

# v2.29.27: a sentence that DISCLAIMS a figure is not a claim about it. The gate
# fired on "...is accurate the way it was measured, and wrong in a clean checkout"
# -- a sentence whose whole point was that the quoted number does not hold. HEDGE
# covers conditionals ("once tests pass"); this covers retractions.
DISCLAIM = re.compile(
    r"\b(wrong|incorrect|inaccurate|misleading|stale|outdated|no longer|used to|"
    r"overstated|does not hold|did not hold|not\s+(accurate|true|correct|the case))\b",
    re.I)

TEST_CMD = re.compile(
    r"\b(npm\s+(run\s+)?test|yarn\s+test|pnpm\s+(run\s+)?test|bun\s+test"
    r"|cargo\s+test|pytest|go\s+test|jest|vitest|mocha|rspec|phpunit"
    r"|dotnet\s+test|gradle\s+test|mvn\s+test|make\s+test"
    r"|tests?/run\.sh|run_tests|test\.sh)\b", re.I)

# Readback projects only (bash sets RB_MODE when READBACK.md is at the project root).
# The gate strings come from untrusted repo content: compared as literals, never as a regex.
RB = os.environ.get("RB_MODE") == "1"
RB_GATES = [g for g in os.environ.get("RB_GATES", "").split("\x1f") if g]
RB_CLAIM = re.compile(r"\bdone\b|\b(is|are|now|been)\s+fixed\b", re.I)
RB_NEG = re.compile(r"\bnot\s+(done|fixed|checked|run)\b", re.I)

# Wrappers that do not change which gate runs: ( { time env VAR=x python -m
_WRAP = re.compile(r"(^|&& )\s*(?:[({]\s*|time\s+|env\s+(?:\w+=\S*\s+)*|python3?\s+-m\s+)+")

# A gate segment counts only if what follows it cannot replace its exit status.
_SAFE_TAIL = re.compile(r"^(?:echo|printf|true|:|cd|\|\|\s*exit)\b|^$")

_EXITQ = re.compile(r'exit\s+(?:\$\?|"\$\?")\s*$')

_HD = re.compile(r"<<(-?)[ \t]*(?:'([^'\n]*)'|\"([^\"\n]*)\"|\\?([\w.-]+))")

def _split(cmd, marks=None):
    """Split on `;` and newline outside quotes, dropping heredoc bodies and # comments.
    None if a quote is left open (caller treats that as not a gate).
    marks (a list) collects (index, kind): "op" an unquoted ;|& operator, "#" a comment
    start, "q" a ;|& that is quoted, escaped or part of a redirect (>&2, &>)."""
    segs, cur, i, n, q, pend = [], [], 0, len(cmd), None, []
    dep, bt = 0, False      # $( nesting depth, inside backticks: a ; there is "c" (command substitution), not a split
    mk = marks.append if marks is not None else (lambda x: None)
    while i < n:
        c = cmd[i]
        if q:
            if c in ";&|": mk((i, "q"))
            cur.append(c)
            if c == "\\" and q == '"' and i + 1 < n:
                cur.append(cmd[i + 1]); i += 2; continue
            if c == q: q = None
            i += 1; continue
        if c not in "\\'\"#<`$)&|;\n": cur.append(c); i += 1; continue
        if c == "\\" and i + 1 < n:
            if cmd[i + 1] in ";&|": mk((i + 1, "q"))
            cur.append(cmd[i:i + 2]); i += 2; continue
        if c in "'\"":
            q = c
        elif c == "#" and (not cur or cur[-1] in " \t"):
            mk((i, "#"))
            while i < n and cmd[i] != "\n": i += 1
            continue
        elif cmd.startswith("<<<", i):
            cur.append("<<<"); i += 3; continue
        elif cmd.startswith("<<", i):
            m = _HD.match(cmd, i)
            if m:
                pend.append((m.group(1) == "-", next(g for g in m.groups()[1:] if g is not None)))
                cur.append(m.group(0)); i = m.end(); continue
        elif c == "`": bt = not bt
        elif c == "$" and cmd.startswith("$(", i):
            dep += 1; cur.append("$("); i += 2; continue
        elif c == ")" and dep: dep -= 1
        elif c == ";" and (dep or bt):
            mk((i, "c")); cur.append(c); i += 1; continue
        elif c in "&|":
            mk((i, "c" if dep or bt else "q" if c == "&" and ((cur and cur[-1] in "<>") or cmd[i + 1:i + 2] == ">") else "op"))
        elif c in ";\n":
            mk((i, "op" if c == ";" else "c" if dep or bt else "nl"))
            segs.append("".join(cur)); cur = []; i += 1
            if c == "\n":
                for dash, word in pend:
                    while i < n:
                        j = cmd.find("\n", i); j = n if j < 0 else j
                        line = cmd[i:j].rstrip("\r"); i = j + 1
                        if (line.lstrip("\t") if dash else line) == word: break
                pend = []
            continue
        cur.append(c); i += 1
    if q: return None
    segs.append("".join(cur))
    return segs

def is_gate(cmd):
    cmd = re.sub(r"&&[ \t]+", "&& ", re.sub(r"\\\r?\n\s*", " ", cmd))      # line continuation
    cmd = cmd.strip()
    # shortcut: any absolute-path command with a shrink word before ` -- ` counts as a gate; caveman form only, upgrade if seen
    w = ""
    if cmd[:1] == "/" or cmd[:2] in ("'/", '"/') or re.match(r"[\x27\x22]?[A-Za-z]:[/\\]", cmd):
        head, sep, tail = cmd.partition(" -- ")
        if sep and not any(c in head for c in "|;&<>") and "shrink" in head.replace("'", " ").replace('"', " ").replace("/", " ").split(" "):
            w = tail
    raw = _split(cmd) or []
    segs = [_WRAP.sub(r"\1", x.strip()).rstrip(" )}") for x in raw]
    rest = [re.sub(r"^[)}\s]+", "", x) for x in raw]
    suf = [True] * (len(rest) + 1)       # suf[k]: every segment from k on leaves the gate's status alone
    for k in range(len(rest) - 1, -1, -1):
        suf[k] = suf[k + 1] and bool(_SAFE_TAIL.match(rest[k]))
    return any((w != "" and (w == g or w.startswith(g + " ")))
               or any((x == g or x.startswith(g + " ") or x.endswith("&& " + g) or ("&& " + g + " ") in x)
                      and (suf[i + 1] or (i + 1 < len(rest) and _EXITQ.match(rest[i + 1].strip()) and suf[i + 2]))
                      for i, x in enumerate(segs))
               for g in RB_GATES)

# Evidence-only: consulted ONLY to suppress the unevidenced advisory. Deliberately
# NOT part of TEST_CMD, which feeds the blocking arms; widening that would create
# new blocks. A single test file, a CI read, or any Agent/Task call (the subagent's
# own Bash calls are not in this transcript) shows a result may have a source.
EVIDENCE_CMD = re.compile(
    # A test file counts only in command position (a runner), not as an argument to
    # cat/grep/git diff/shellcheck.
    # The optional path prefix cannot cross whitespace or ;&|( so it stays one linear scan.
    r"(?:^|[;&|(]\s*|\b(?:bash|sh)\s+(?:-\w+\s+)?)(?:[\w.~/-]*/)?tests?/test-[\w.-]+\.sh"
    r"|\bbash\s+(?:-\w+\s+)?(?:[\w.~/-]*/)?tests?/[\w./-]+\.sh"
    r"|\bgh\s+(pr\s+checks|run\s+(view|watch|list))\b", re.I | re.M)

# Failure markers, split by case sensitivity — this distinction is the whole
# correctness of the hook. The uppercase forms are runner markers (pytest's
# "FAILED test_x::test_y", a red FAIL row) and MUST stay case-sensitive: under
# re.I, r"\bFAILED\b" matches the ordinary word "failed" in "3043 passed, 0
# failed", so a perfectly green run read as a failing one and blocked the stop.
# Caught by the clean-run test below, which is why that test exists.
# v4.1.15: key=value summaries ("total=2719 passed=2711 failed=0", Unity, JUnit
# "failures: 3"). The count before "failed" there belongs to the PREVIOUS key, so
# "passed=2711 failed=0" read as "2711 failed" and blocked a green run. A number
# right after "=" is a value, and "N failed: 0" is a key followed by ITS value —
# neither is a count of failures; the key=value form is judged by its own value.
# ("Test Suites: 1 failed" must still count: the colon there belongs to a label.)
# v4.5.1: the number may not END in a comma: in "passed 871, failed 0" the 871
# belongs to the earlier key, and "N failed M" reads as key/value. The third arm keeps
# "passed 871, failed 2" red.
FAIL_NUM = re.compile(
    r"(?<![\d,=])(?<!passed )(?<!pass )(?!0\b)\d(?:[\d,]*\d)?\s+(tests?\s+)?fail(ed|ures?)\b(?!\s*[=:]\s*\d)"
    r"|(?<![\d,=])(?<=pass )(?!0\b)\d(?:[\d,]*\d)?\s+(tests?\s+)?fail(ed|ures?)\b(?!\s*[=:]?\s*\d)"
    r"|(?<![\d,=])(?<=passed )(?!0\b)\d(?:[\d,]*\d)?\s+(tests?\s+)?fail(ed|ures?)\b(?!\s*[=:]?\s*\d)"
    r"|\bfail(ed|ures?)\s*(=|:\s*)(?!0\b)\d"
    r"|\bpass(?:ed)?\s+\d[\d,]*,?\s+fail(?:ed|ures?)\s+(?!0\b)\d", re.I)
FAIL_UPPER = re.compile(r"\bFAILED\b|\bFAIL\b|\bAssertionError\b|✗|✘")

ANSI_RE = re.compile(r"\x1b\[[0-9;]*m")
PASS_LINE = re.compile(r"^\s*(?:PASS|OK|ok|\u2713|\u2714)\b")

# v2.29.27: a line whose OWN verdict marker is PASS is not failure evidence, no
# matter what its test NAME contains. This repo's suite emits the green line
#   PASS pytest FAILED markers are detected
# and FAIL_UPPER matched "FAILED" inside that name -- so a fully green run read as
# failing, and the block quoted a PASSING line as proof of failure. Strip ANSI
# first: the suite colours its markers, so the prefix match would never fire.
def _line_fails(line):
    s = ANSI_RE.sub("", line)
    if PASS_LINE.match(s):
        return False
    return bool(FAIL_NUM.search(s) or FAIL_UPPER.search(s))

def is_failure(text):
    return any(_line_fails(ln) for ln in text.splitlines())

# v2.29.29: a test command that ran NOTHING is not evidence of a passing suite.
# Borrowed from ggwhite/4x's ac_checks linter, which rejects `true`, `echo` and
# bare `grep` as verification on the principle that a check must EXECUTE the thing
# under test. Our version of that hole is the invocation that collects, deselects
# or finds nothing: it matches TEST_CMD, exits 0, and reports no failures, so the
# gate read it as a green run. Probed before the fix -- all five shapes below were
# waved through while the turn claimed "All tests pass."
ZERO_OUT = re.compile(
    r"\bcollected 0 items\b"
    r"|\bno tests ran\b"
    r"|\bno tests found\b"
    r"|\bno tests to run\b"
    r"|\bran 0 tests\b"
    r"|\b0 tests? (?:ran|executed|passed|selected)\b"
    # Exactly zero passed AND zero failed. The lookbehind stops this matching the
    # "0 passed" inside "10 passed, 0 failed", which is a real (if small) run.
    r"|(?<![\d,])0\s+passed,\s*0\s+failed\b"
    # pytest: everything collected was deselected, so nothing executed.
    r"|\bcollected (\d+) items? / \1 deselected\b",
    re.I)
# Command-side tells, for runners that print nothing conclusive.
ZERO_CMD = re.compile(r"--collect-only|--passwithnotests|--list-tests|--dry-run", re.I)

def zero_test_reason(cmd, text):
    m = ZERO_CMD.search(cmd)
    if m:
        return "the command carried %s, which runs no tests" % m.group(0)
    for ln in text.splitlines():
        if ZERO_OUT.search(ln):
            return ln.strip()[:160]
    return ""

def blocks(entry):
    msg = entry.get("message") or {}
    c = msg.get("content")
    return c if isinstance(c, list) else []

# --- placeholder arm --------------------------------------------------------
# Idea from ezBuilder/code-brain's completion_guard signal 4, with its scoping fix
# kept: only markers the turn ITSELF introduced count, else every repo with a TODO
# backlog fires forever. Where it diffs the tree, this reads the transcript's own
# Write/Edit inputs — added text by definition, and no git fork on a Stop hook.
#
# Case-SENSITIVE on purpose. Under re.I, "todo" matches `todos.map(...)` and a
# prose "to do"; the runner-marker lesson above is the same lesson.
PLACEHOLDER = re.compile(r"\bTODO\b|\bFIXME\b|\bNotImplementedError\b")

# A marker in prose is a note, not a stub. The rule being enforced is about
# implementations, so only code files can contradict a completion claim.
PROSE_EXT = frozenset({".md", ".markdown", ".rst", ".txt", ".adoc", ".org"})

DONE = re.compile(
    r"\b(fully|now|already)\s+implemented\b"
    r"|\bimplementation\s+is\s+(complete|done|finished)\b"
    r"|\bcomplete(d)?\s+the\s+implementation\b"
    r"|\bno\s+(remaining\s+)?(todos?|placeholders?|stubs?)\b"
    r"|\bnothing\s+(left|else)\s+to\s+(do|implement)\b"
    r"|\bproduction[- ]ready\b"
    r"|\bready\s+to\s+(ship|merge)\b"
    r"|\b(it'?s|this is|that'?s|all)\s+(done|complete|finished)\b"
    r"|\bfully\s+working\b", re.I)

def edits_of(name, inp):
    """(path, added, removed) per edit, for the three file-writing tools."""
    if name == "Write":
        return [(inp.get("file_path") or "", inp.get("content") or "", "")]
    if name == "Edit":
        return [(inp.get("file_path") or "",
                 inp.get("new_string") or "", inp.get("old_string") or "")]
    if name == "MultiEdit":
        p = inp.get("file_path") or ""
        return [(p, e.get("new_string") or "", e.get("old_string") or "")
                for e in (inp.get("edits") or []) if isinstance(e, dict)]
    return []

def placeholder_hit(writes):
    """First marker this turn ADDED that is STILL on disk, or None.

    Two filters, and both are load-bearing. `line not in removed` keeps an Edit
    from being blamed for a marker it merely carried through unchanged context.
    The disk read then drops the common honest sequence: write a stub, replace
    it later in the same turn, say it is done -- which it now is.
    """
    for path, added, removed in writes:
        if not path or os.path.splitext(path)[1].lower() in PROSE_EXT:
            continue
        for line in added.splitlines():
            s = line.strip()
            if not s or not PLACEHOLDER.search(line) or s in removed:
                continue
            try:
                with open(path, "r", errors="replace") as f:
                    on_disk = s in f.read(400000)
            except Exception:
                on_disk = False       # unwritten or deleted: no evidence, no block
            if on_disk:
                return path, s[:160]
    return None

# --- risk-review arm (REPORT-ONLY) ------------------------------------------
# docs/RISK-REVIEW-PLAN.md. A completed turn whose ADDED code lines touch error
# handling, data conversion or concurrency, with no reviewer dispatched after the
# last edit. Logs to audit/risk-review.jsonl and never blocks: the signal list is
# unmeasured, and blocking waits until two weeks of logs show it is not noise.
# Every claim turn with code edits is logged, hit or not, so the log carries its
# own denominator. Off: SUPERCHARGER_RISK_REVIEW=0.
RISK = (
    ("error-handling", re.compile(
        r"\bcatch\b|\bexcept\b|\brescue\b|\brecover\(\)|\bfinally\b"
        r"|\|\|\s*true\b|2>\s*/dev/null|\.catch\(")),
    ("data-conversion", re.compile(
        r"\b(?:parse|serialize|deserialize|decode|encode)\w*\(|\bJSON\.|\bstrconv\."
        r"|\bparse(?:Int|Float)\b|\bNumber\(|\bDate\(|\btimezone\b|\b[Uu][Tt][Ff]-?8\b")),
    ("concurrency", re.compile(
        r"\b(?:R?W?Mutex|Lock|lock|unlock|atomic|flock|Semaphore|threading|Thread)\b"
        r"|\bgo\s+func\b|Promise\.all|\basync\s+def\b|\bawait\b")),
)
TESTISH = re.compile(r"(^|/)(tests?|spec|__tests__)/|(^|/)test_|[._-](test|spec)\.", re.I)
COMMENT = re.compile(r"^\s*(#|//|\*|/\*|--)")

def risk_hits(writes):
    hits = []
    for path, added, removed in writes:
        if (not path or os.path.splitext(path)[1].lower() in PROSE_EXT
                or TESTISH.search(path)):
            continue
        for line in added.splitlines():
            s = line.strip()
            if not s or s in removed or COMMENT.match(s):
                continue
            for cls, rx in RISK:
                m = rx.search(s)
                if m:
                    hits.append({"file": path, "class": cls,
                                 "signal": m.group(0), "line": s[:120]})
    return hits

def is_reviewer(name, inp):
    if name not in ("Agent", "Task"):
        return False
    who = " ".join(str(inp.get(k) or "") for k in ("subagent_type", "description"))
    return re.search(r"review|critic", who, re.I) is not None

last_claim = None
turn_text = ""       # assistant text of the CURRENT turn, to tell whether the Stop payload's is already in
def scan_text(txt):
    global last_claim, done_claim
    # A quoted span is an example or a quote, not this turn's claim.
    txt = re.sub(r'"[^"\n]{0,200}"|“[^”\n]{0,200}”|`[^`\n]{0,200}`', '""', txt)
    for sent in re.split(r"(?<=[.!?\n])\s+", txt):
        hedged = HEDGE.search(sent) or DISCLAIM.search(sent)
        if (CLAIM.search(sent) or (RB and RB_CLAIM.search(sent)
                                   and not RB_NEG.search(sent))) and not hedged:
            last_claim = sent.strip()[:180]
        if DONE.search(sent) and not hedged:
            done_claim = sent.strip()[:180]

test_calls = {}      # tool_use_id -> command
last_result = None   # (command, is_error, text)
other_evidence = False  # EVIDENCE_CMD Bash call in the window
agent_evidence = False  # Agent/Task call, or a task-notification report, in the CURRENT turn
edited_after = None  # a code file edited after last_result was recorded
writes = []          # (path, added, removed) — CURRENT turn only
done_claim = None    # completion stated in the CURRENT turn
reviewed = False     # a reviewer COMPLETED after the CURRENT turn's last code edit
reviews = {}         # reviewer tool_use_id -> "launched" | "async", since that edit

def is_turn_start(entry):
    """A user entry that is a real message, not a tool_result carrier.

    The placeholder arm must be scoped to this turn: a stub written five turns
    ago and since replaced is not evidence against anything said now.
    """
    c = (entry.get("message") or {}).get("content")
    if isinstance(c, str):
        return True
    if isinstance(c, list):
        return not any(isinstance(b, dict) and b.get("type") == "tool_result"
                       for b in c)
    return False

ents = []
for ln in lines:
    try:
        ents.append(json.loads(ln))
    except Exception:
        pass

# Readback: the masked-gate judge walks every Bash command, so the commands judged are
# capped at 700 KB total, newest first. The first call that does not fit ends the walk
# (never skipped past): an older call may not stand in as evidence once a newer one is unjudged.
_OK = set()
_trunc = False   # the walk ended at a call that did not fit: older Bash calls were not judged
if RB:
    _left = 700000
    for _e in reversed(ents):
        if _e.get("type") != "assistant":
            continue
        for _b in reversed(blocks(_e)):
            if _b.get("type") == "tool_use" and _b.get("name") == "Bash":
                _c = (_b.get("input") or {}).get("command", "") or ""
                _left -= len(_c)
                if _left < 0:
                    _trunc = True
                    break
                _OK.add(_b.get("id"))
        else:
            continue
        break

for e in ents:
    t = e.get("type")
    if t == "assistant":
        for b in blocks(e):
            if b.get("type") == "text":
                turn_text += " " + (b.get("text") or "")
                scan_text(b.get("text") or "")
            elif b.get("type") == "tool_use" and b.get("name") == "Bash":
                if RB and b.get("id") not in _OK:
                    continue
                cmd = (b.get("input") or {}).get("command", "") or ""
                try:
                    _g = bool(RB and is_gate(cmd))
                except Exception:
                    _g = False       # a gate check that crashes is not a gate
                if TEST_CMD.search(cmd) or _g:
                    test_calls[b.get("id")] = cmd
                elif EVIDENCE_CMD.search(cmd):
                    other_evidence = True
            elif b.get("type") == "tool_use":
                if b.get("name") in ("Agent", "Task"):
                    agent_evidence = True
                _ed = edits_of(b.get("name") or "", b.get("input") or {})
                writes.extend(_ed)
                for _p, _a, _r in _ed:
                    if _p and os.path.splitext(_p)[1].lower() not in PROSE_EXT:
                        edited_after = _p
                        reviewed = False
                        reviews.clear()   # a review started before this edit did not see it
                # Launching a reviewer proves nothing: it may error ("Agent type not
                # found") or still be running in the background. Credit on completion.
                if is_reviewer(b.get("name") or "", b.get("input") or {}):
                    reviews[b.get("id")] = "launched"
    elif t == "user":
        if is_turn_start(e):
            writes = []
            reviewed = False
            reviews.clear()
            done_claim = None
            last_claim = None   # each turn's Stop judges that turn's claims only
            turn_text = ""
            # An async subagent report arrives as a task-notification turn start.
            agent_evidence = "<task-notification>" in str((e.get("message") or {}).get("content"))
            continue
        for b in blocks(e):
            if b.get("type") != "tool_result":
                continue
            tid = b.get("tool_use_id")
            if reviews.get(tid) == "launched":
                _tr = e.get("toolUseResult")
                if b.get("is_error"):
                    del reviews[tid]
                elif isinstance(_tr, dict) and _tr.get("status") == "async_launched":
                    reviews[tid] = "async"   # completes later as a task-notification
                else:
                    reviewed = True
            if tid not in test_calls:
                continue
            content = b.get("content")
            if isinstance(content, list):
                text = " ".join(x.get("text", "") for x in content if isinstance(x, dict))
            else:
                text = str(content or "")
            last_result = (test_calls[tid], bool(b.get("is_error")), text[-4000:])
            edited_after = None
    elif t == "attachment":
        _a = e.get("attachment") or {}
        _p = str(_a.get("prompt") or "") if _a.get("type") == "queued_command" else ""
        if "<task-notification>" in _p:
            agent_evidence = True   # async subagent report delivered as an attachment
        _m = re.search(r"<tool-use-id>\s*([^<\s]+)\s*</tool-use-id>", _p)
        if _m and reviews.get(_m.group(1)) == "async" and re.search(r"<status>\s*completed\s*</status>", _p):
            reviewed = True

# The Stop payload carries the final reply; the transcript may not have it yet. Judge it
# as the last sentence of the turn unless the transcript already holds that text.
_lm = (os.environ.get("LAST_MSG") or "").strip()
if _lm and _lm[:80] not in turn_text:
    scan_text(_lm)

if os.environ.get("SUPERCHARGER_RISK_REVIEW", "1") != "0" and (done_claim or last_claim):
    _code = [w for w in writes if w[0] and os.path.splitext(w[0])[1].lower() not in PROSE_EXT
             and not TESTISH.search(w[0])]
    if _code:
        try:
            import time
            _log = os.environ.get("RISK_LOG", "")
            os.makedirs(os.path.dirname(_log), exist_ok=True)
            _hits = risk_hits(_code)
            with open(_log, "a") as _f:
                _f.write(json.dumps({
                    "ts": time.strftime("%Y-%m-%dT%H:%M:%S"),
                    "session": os.environ.get("RISK_SID", ""),
                    "code_edits": len(_code), "reviewed": reviewed,
                    "would_block": bool(_hits) and not reviewed,
                    "hits": _hits[:20]}) + "\n")
        except Exception:
            pass

# Evaluated BEFORE the test-claim exits below, not after. Placed after them it
# would be unreachable on any turn that made no test claim -- which is most turns
# that say "implemented" -- and its tests would still pass. Both verdicts block,
# so precedence costs nothing but the wording of the message.
if os.environ.get("SUPERCHARGER_PLACEHOLDER_CLAIM", "1") != "0" and done_claim:
    _hit = placeholder_hit(writes)
    if _hit:
        print(json.dumps({"verdict": "placeholder", "claim": done_claim,
                          "cmd": _hit[0], "evidence": _hit[1]}))
        sys.exit(0)

if not last_claim:
    sys.exit(0)

if last_result is None:
    if (other_evidence or agent_evidence) and not (RB and _trunc):
        sys.exit(0)
    # Readback projects: code edited this turn and no test or gate run after it is a
    # block-once, not an advisory (the continuation carries stop_hook_active).
    _edited = edited_after and any(w[0] and os.path.splitext(w[0])[1].lower() not in PROSE_EXT
                                   for w in writes)
    # A truncated scan with no run in it fails closed: the skipped calls may hold a red gate.
    print(json.dumps({"verdict": "unevidenced_edit" if RB and (_edited or _trunc) else "unevidenced",
                      "claim": last_claim, "budget": bool(RB and _trunc and not _edited)}))
    sys.exit(0)

cmd, is_error, out = last_result

# v2.26.47: a run KILLED before it finished is not a run that reported failures.
# `is_error` is set for any non-zero exit, including SIGTERM from a harness
# timeout (143) and SIGINT (130). Blocking on that told the author "the tests
# failed" when nothing had failed — the command simply never produced a verdict.
# Observed on a suite run cut off by a 10-minute tool timeout: the completed run
# immediately before it was 3251/0.
#
# Treat it as NO EVIDENCE rather than contradiction: an interrupted run genuinely
# tells us nothing about whether the tests pass, so the honest response is the
# advisory ("no result in this session"), not a hard block asserting failure.
# Only when the output carries no failure markers of its own — a real failure
# that also happened to be killed still contradicts the claim.
TERMINATED_RE = re.compile(
    r'command timed out after'
    r'|\bexit code (13[0-9]|14[0-9]|15[0-9])\b'
    r'|terminated by signal|\bsigterm\b|\bsigkill\b|\bsigint\b',
    re.IGNORECASE)

if is_error and not is_failure(out) and TERMINATED_RE.search(out):
    print(json.dumps({"verdict": "unevidenced", "claim": last_claim}))
    sys.exit(0)

# Guarded on `not is_error and not is_failure`, not on position: a run that both
# failed AND ran nothing is a FAILING run, and must fall through to the
# contradicted block below rather than be softened to this advisory tier.
if not is_error and not is_failure(out):
    _zt = zero_test_reason(cmd, out)
    if _zt:
        print(json.dumps({"verdict": "zerotest", "claim": last_claim,
                          "cmd": cmd[:120], "evidence": _zt}))
        sys.exit(0)

# From chipfighter/coding-discipline's verify-before-done: evidence counts only
# if gathered after the last relevant change. Advisory: the edit may not touch
# what the suite covers; it blocks once (see the shell arm). A FAILED run still
# falls through to the contradicted block below.
if not is_error and not is_failure(out) and edited_after:
    print(json.dumps({"verdict": "stale", "claim": last_claim,
                      "cmd": cmd[:120], "evidence": edited_after[:160]}))
    sys.exit(0)

# Readback only: a gate whose exit status is swallowed (`|| true`, `; echo done`,
# `& wait`) proves nothing when its output has no failure text (ruff, mypy, a secret
# scan). Runs after the failure-text arm above, so real failure text still wins.
# `||` runs only when the gate FAILED, so `|| echo` / `|| printf` always hides it. A `;` form that
# prints the status ($?, PIPESTATUS) is honest only when the output's last line shows a zero.
# MASK judges the tail after the LAST operator; _pass judges the rest (`|| true && echo`, `; exit $?`,
# a mask followed by a later gate run) in one right-to-left walk over the split pieces.
# Known gaps (not detected): a gate word inside a later `echo "pytest ..."` counts as a later gate
# run; `cd x || true; [ -f f ] && exit 1` (_RESTORE keys on `exit [1-9]`); `ruff check; cd x` counted
# honest; `{ ...; }` grouping and `$((1<<2))`; an unbalanced quote or unclosed `$(` is not masked.
MASK = re.compile(r"(?:\|\|\s*(?:true|:|echo\b[^;&|]*|printf\b[^;&|]*|exit\s+0)|;\s*(?:true|:|exit\s+0|echo\b[^;&|]*|printf\b[^;&|]*)|&\s*wait)$")
_PS = re.compile(r"\$\?|PIPESTATUS", re.I)
_ZERO = re.compile(r"(?:^|[=\s])0\s*$")
_ROP = r"\d*(?:[<>]{1,2}|_>{1,2})"           # a redirect operator, its & already "_"
_RDR = re.compile(_ROP + r"(?:_\d+|_-|[^\s<>]+)")
_MB = re.compile(r"(?:true|:|echo|printf|exit\s+0)(?![\w.-])")
_RESTORE = re.compile(r"(?:exit|return)\s+[1-9]|false(?![\w-])")
def _glike(x): return any(g in x for g in RB_GATES) or TEST_CMD.search(x)
def _pass(cmd, mk):
    """Judge what MASK cannot see: one split at the operator runs, one right-to-left walk, first hit wins."""
    if "||" not in cmd and "$?" not in cmd: return False
    pieces, st, sp = [], 0, ""                # pieces: (separator before it, text)
    run = None                                # [start, end] of the current operator run
    bs = []
    lr, cf = None, 0                          # lr: last operator run, cf: where the blanks after it start
    for j, k in mk:
        if k == "op":
            if run and j == run[1]: run[1] = j + 1
            else:
                run = [j, j + 1]; bs.append(run)
            lr, cf = run, j + 1
        elif k in ("nl", "#"):
            # a newline (blank lines, CR) right after `||`/`&&` continues the and-or list
            if k == "nl" and lr and cmd[lr[0]:lr[1]] in ("||", "&&") and not cmd[cf:j].strip():
                cf = j + 1; run = None; continue
            lr = None
            bs.append([j, j + 1, k]); run = None
    for b in bs:
        pieces.append((sp, cmd[st:b[0]]))
        sp = b[2] if len(b) > 2 else cmd[b[0]:b[1]]
        if sp == "nl": sp = "\n"
        st = b[1]
    pieces.append((sp, cmd[st:]))
    ok, need, pend, nxt = True, False, False, ""   # pend: a `||` mask seen, its and-or list not yet left
    for sep, x in reversed(pieces):
        if sep == "#": continue
        if pend and nxt in (";", "\n", "&"): pend = False   # `||` binds only inside its own and-or list
        nxt = sep
        x = x.replace("\\\r\n", " ").replace("\\\n", " ").strip()
        if not x: continue
        if need: return not _glike(x)
        if sep in (";", "\n") and _EXITQ.match(x) and ok: need = True; continue
        if sep == "||" and ok and _MB.match(x): pend = True; continue
        if _glike(x): return pend
        if _RESTORE.match(x): ok = False
    return need
def _masked(cmd, out):
    cmd = cmd.strip()
    mk = []
    if _split(cmd, mk) is None: return False
    ops = [k for k, (_, t) in enumerate(mk) if t == "op"]
    if not ops: return _pass(cmd, mk)
    p = mk[ops[-1]][0]                        # MASK starts at the last UNQUOTED operator: no fixed window
    e = next((j for j, t in mk[ops[-1]:] if t == "#"), len(cmd))   # a trailing # comment is not part of it
    if cmd[p] == ";" and not cmd[p + 1:e].strip():   # a trailing `;` hides nothing: judge the operator before it
        ops.pop(); e = p
        if not ops: return _pass(cmd, mk)
        p = mk[ops[-1]][0]
    t = list(cmd[max(0, p - 1):e])
    for j, k in mk[ops[-1]:]:
        # shortcut: after a ';' a quoted ;&| keeps the pre-R3 not-masked reading (row r2_g); unify once that row is re-ruled
        if (k == "c" or (k == "q" and cmd[p] != ";")) and p - 1 <= j < e: t[j - max(0, p - 1)] = "_"
    t = "".join(t).replace("\\\r\n", " ").replace("\\\n", " ")
    w = t.split()                             # trailing redirects (2>/dev/null, >&2) do not change the status
    while len(w) > 1:
        if _RDR.fullmatch(w[-1]): w.pop()
        elif len(w) > 2 and re.fullmatch(_ROP, w[-2]): del w[-2:]
        else: break
    m = MASK.search(" ".join(w))
    if not m: return _pass(cmd, mk)
    if m.group(0)[0] == ";" and _PS.search(m.group(0)):
        lines = out.strip().splitlines()
        return not (lines and _ZERO.search(lines[-1]))
    return True
try:
    _mv = bool(RB and not is_error and not is_failure(out) and _masked(cmd, out))
except Exception:
    print(json.dumps({"verdict": "unevidenced", "claim": last_claim}))   # a judge that crashes must not pass silently
    sys.exit(0)
if _mv:
    print(json.dumps({"verdict": "masked", "claim": last_claim,
                      "cmd": cmd[:120], "evidence": "the command ends in a construct that hides its exit status"}))
    sys.exit(0)

if is_error or is_failure(out):
    excerpt = ""
    for line in out.splitlines():
        if is_failure(line):
            excerpt = line.strip()[:160]
            break
    print(json.dumps({"verdict": "contradicted", "claim": last_claim,
                      "cmd": cmd[:120], "evidence": excerpt or "the run exited non-zero"}))
PYEOF
)

[ -z "$VERDICT" ] && exit 0

KIND=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('verdict',''))" 2>/dev/null || true)

if [ "$KIND" = "placeholder" ]; then
  CLAIM=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('claim',''))" 2>/dev/null || true)
  CMD=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('cmd',''))" 2>/dev/null || true)
  EV=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('evidence',''))" 2>/dev/null || true)
  {
    echo "[Supercharger] claim-evidence-gate: you stated the work is complete, but this turn wrote a placeholder into the code and it is still there."
    echo "  You wrote : ${CLAIM}"
    echo "  In file   : ${CMD}"
    echo "  The line  : ${EV}"
    echo "  Finish it, or say plainly what is left and why it is left. Do not restate the claim."
  } >&2
  BLOG="$SUPERCHARGER_STATE/scope/.blocked-commands"
  mkdir -p "$(dirname "$BLOG")" 2>/dev/null || true
  printf '[%s] completion claimed with a placeholder this turn wrote — stop blocked\n' "$(date '+%Y-%m-%d %H:%M')" >> "$BLOG" 2>/dev/null || true
  exit 2
fi

if [ "$KIND" = "contradicted" ]; then
  CLAIM=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('claim',''))" 2>/dev/null || true)
  CMD=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('cmd',''))" 2>/dev/null || true)
  EV=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('evidence',''))" 2>/dev/null || true)
  {
    echo "[Supercharger] claim-evidence-gate: you stated a passing result, but the last test run in this session reported failures."
    echo "  You wrote : ${CLAIM}"
    echo "  Last ran  : ${CMD}"
    echo "  It said   : ${EV}"
    echo "  Re-run it and report the real result, or say plainly which tests fail and why. Do not restate the claim."
  } >&2
  BLOG="$SUPERCHARGER_STATE/scope/.blocked-commands"
  mkdir -p "$(dirname "$BLOG")" 2>/dev/null || true
  printf '[%s] claim contradicted by recorded test result — stop blocked\n' "$(date '+%Y-%m-%d %H:%M')" >> "$BLOG" 2>/dev/null || true
  exit 2
fi

# Unevidenced: advisory only. The claim may legitimately be about a prior
# session, a CI run, or something the user reported, and this must never hold a
# session open on that guess.
# Zero-test: advisory, never a block. The run did not FAIL -- it proved nothing,
# which is the same standing as no run at all, so it gets the same soft tier.
if [ "$KIND" = "zerotest" ]; then
  CLAIM=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('claim',''))" 2>/dev/null || true)
  CMD=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('cmd',''))" 2>/dev/null || true)
  EV=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('evidence',''))" 2>/dev/null || true)
  {
    echo "[Supercharger] claim-evidence-gate: you stated a passing result, but the last test run executed NO tests."
    echo "  You wrote : ${CLAIM}"
    echo "  Last ran  : ${CMD}"
    echo "  It said   : ${EV}"
    echo "  A run that collected, deselected or found nothing is not evidence. Run the real suite before restating this."
  } >&2
  BLOG="$SUPERCHARGER_STATE/scope/.blocked-commands"
  mkdir -p "$(dirname "$BLOG")" 2>/dev/null || true
  printf '[%s] pass claimed on a run that executed no tests — stop blocked\n' "$(date '+%Y-%m-%d %H:%M')" >> "$BLOG" 2>/dev/null || true
  exit 2   # once: the continuation carries stop_hook_active
fi

if [ "$KIND" = "stale" ]; then
  CLAIM=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('claim',''))" 2>/dev/null || true)
  EV=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('evidence',''))" 2>/dev/null || true)
  {
    echo "[Supercharger] claim-evidence-gate: you stated a passing result, but code was edited after the last test run."
    echo "  You wrote : ${CLAIM}"
    echo "  Edited    : ${EV}"
    echo "  That run tested the code before this edit. Re-run it, or say the result predates the change."
  } >&2
  BLOG="$SUPERCHARGER_STATE/scope/.blocked-commands"
  mkdir -p "$(dirname "$BLOG")" 2>/dev/null || true
  printf '[%s] pass claimed after a code edit newer than the last test run — stop blocked\n' "$(date '+%Y-%m-%d %H:%M')" >> "$BLOG" 2>/dev/null || true
  # Blocks once: a Stop continuation carries stop_hook_active and exits at the top.
  # Exit 0 stderr reaches neither the agent nor a -p user (verified live, CC 2.1.318).
  exit 2
fi

if [ "$KIND" = "masked" ]; then
  CLAIM=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('claim',''))" 2>/dev/null || true)
  CMD=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('cmd',''))" 2>/dev/null || true)
  {
    echo "[Supercharger] claim-evidence-gate: you stated a passing result, but the last gate run ended in a construct that hides its exit status."
    echo "  You wrote : ${CLAIM}"
    echo "  Last ran  : ${CMD}"
    echo "  '|| true', '; echo ...' and '& wait' make a failing gate look like exit 0. Re-run it unmasked and report the real result."
  } >&2
  BLOG="$SUPERCHARGER_STATE/scope/.blocked-commands"
  mkdir -p "$(dirname "$BLOG")" 2>/dev/null || true
  printf '[%s] readback project: pass claimed on a gate run whose exit status was masked — stop blocked\n' "$(date '+%Y-%m-%d %H:%M')" >> "$BLOG" 2>/dev/null || true
  exit 2   # once: the continuation carries stop_hook_active
fi

if [ "$KIND" = "unevidenced_edit" ]; then
  CLAIM=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('claim',''))" 2>/dev/null || true)
  BUD=$(printf '%s' "$VERDICT" | python3 -c "import sys,json; print(json.load(sys.stdin).get('budget',False))" 2>/dev/null || true)
  {
    if [ "$BUD" = "True" ]; then
      echo "[Supercharger] claim-evidence-gate: you claimed this work is done or passing, but the newest Bash calls exceeded the scan budget and no test or gate command ran in the part that was scanned."
    else
      echo "[Supercharger] claim-evidence-gate: you claimed this work is done or passing, but code was edited this turn and no test or gate command ran after it."
    fi
    echo "  You wrote : ${CLAIM}"
    echo "  Run the project's gate (READBACK.md) and report the real result, or say plainly that it was not run."
  } >&2
  BLOG="$SUPERCHARGER_STATE/scope/.blocked-commands"
  mkdir -p "$(dirname "$BLOG")" 2>/dev/null || true
  printf '[%s] readback project: completion claimed after a code edit with no test or gate run — stop blocked\n' "$(date '+%Y-%m-%d %H:%M')" >> "$BLOG" 2>/dev/null || true
  exit 2   # once: the continuation carries stop_hook_active
fi

if [ "$KIND" = "unevidenced" ]; then
  # Advisory: the claim may be about CI or an earlier session. Exit-0 stderr reaches
  # nobody (verified on CC 2.1.318), so it also goes out as a systemMessage.
  _UE="[Supercharger] claim-evidence-gate: a passing test result was stated, but no test command ran in this session. If the result is from earlier or from CI, say so; otherwise run it."
  echo "$_UE" >&2
  printf '{"systemMessage":%s}\n' "$(printf '%s' "$_UE" | python3 -c 'import sys,json;print(json.dumps(sys.stdin.read()))' 2>/dev/null || echo '""')"
fi

exit 0
