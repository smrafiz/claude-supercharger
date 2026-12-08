# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-08 (session `7727109f`, "Claude SC").*
- master `3c5fb7fc` (#410 docs) on `f4bdcd7d` (#409) on `0cc1f751` (#408); last release **v4.5.2** (`1eeb3fbc`). Master CI on `f4bdcd7d`: all green incl. Windows gate + 4 shards; CI on `3c5fb7fc` not checked (docs-only).
- **4.5.3 release is HELD by the user** ("hold the release for now", 2026-12-07). Unreleased on master: KNOWN-ISSUES #9 fix (#408) and #409 (Windows `$BASH`).
- Open PRs: the docs PR for KNOWN-ISSUES #10 + this carry file/brief + memory pass (branch `docs/handoff-2026-12-08-readerargs`), once opened.
- **New, OPEN: KNOWN-ISSUES #10** (T2): 7 literal regexes in the detectors are quadratic; only the grep-args regex is reachable end to end (grep + spaces: 11 s at 24k chars, 18 s at 32k, then the cap asks at about 40k). Fix plan = Opus plan for `_READER_ARGS` linear time, in a fresh session.
- Installed here: not rechecked this session (4.5.2 per the previous session; per-machine, mac).
- Next (4.5.3 candidates): #10 fix; covers-path alignment (tell Readback first); bash-test-write-guard; ReDoS 2 s row load margin; stale hand-written counts in docs. Pre-existing unfixed: unquoted `sed s/a/cat\ .env/\e x` allowed.

### Log
#### 2026-12-08 — 7727109f (deep)
Ran the sibling ReDoS probe #9's plan asked for: 103 literal regexes, 7 quadratic, one reachable (grep args, 25k-36k char window past the 15 s hook timeout). Logged as KNOWN-ISSUES #10; merged #410 (the 12-07 handoff). Memory pass; no code change.
Detail: `.claude/handoff-7727109f-e250-44a1-b8b5-5a158e8baf6c.md` (the 12-07 entry below shares this brief).

#### 2026-12-07 — 7727109f
Profiled KNOWN-ISSUES #9 (71 of 71.2 s in `_SED_READS_RE`, exponential on backslash runs), Opus plan, Sonnet build; Opus R1 caught a lost unquoted-delimiter deny (fixed), R2 clean. Merged #407, #408, #409; #408 turned master's Windows gate red (bare `bash` = WSL stub), fixed in #409 and verified by a Windows dispatch run. Release held.
Detail: `.claude/handoff-7727109f-e250-44a1-b8b5-5a158e8baf6c.md`

#### 2026-12-07 — 482bed59
Fixed #404's Windows key row (jq CRLF), merged #404 + #405 (T0), released v4.5.2 from a clean clone, updated this machine.
Detail: `.claude/handoff-2d3fa15a-7bce-4288-982f-19aa581820a0.md` (deep; same session, resumed — the 482bed59 file is its short brief).

#### 2026-12-06 — 2d3fa15a
Merged #402 and #403 (claim-gate 4.5.2: replay caught 8 false blocks, Opus R1 MUST on the work budget, both fixed). Built #404 notebook guard + shared ask-key fix through Opus R1-R3 (two MUSTs on autopilot approving unrecorded asks). User's probe: CC replaces lone surrogates before hooks.
Detail: `.claude/handoff-2d3fa15a-7bce-4288-982f-19aa581820a0.md`

#### 2026-12-03 (deep) — c7ed25f1
Merged #399 (readback selfmod, 3 Opus MUSTs accepted in writing), #400 (claim-gate; the fix-all round was reverted after 3 Opus MUSTs), #401 (Windows timing rows). Master CI had gone red on a Windows timing row; fixed. Released 4.5.1 (`55544409`, tag v4.5.1) via stage/promote from a clean clone.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

### Per-machine / per-account facts
- **Worktrees are per-machine.** `.claude/worktrees/` is not in git. On 2026-11-03 this machine had
  none of the four the previous brief listed; recreate from `origin/<branch>`. On 2026-11-07 this machine
  has no extra worktrees, only the `master` branch and 0 stashes (cleaned this session).
- **This session's machine (2026-10-30):** 0 stashes, no extra worktrees, Caveman active (it elides
  tool output lines). The "4 stashes on Machine A" earlier note was not seen here.
- **`claude-supercharger` is PUBLIC — its Actions are free and unmetered.**
  Sept usage: Windows 10,678 min, macOS 1,977, Linux 3,652, **all netting $0.00**.
  Windows is trending hard: Jul 166 → Aug 7,744 → Sep 10,678.
- **`smrafiz/radius-apps` Actions were DISABLED 2026-09-22** over a quota email —
  but it does **not appear in the billing usage at all**. Re-enable when
  convenient; with Actions off, its PRs merge with no CI. Billing cycle is
  calendar-month, resets **2026-10-01**.
- `radiustheme/radius-bundles` is an ORG repo, billed separately, already tuned.

### Decisions parked, not blocked
- **Default-branch prompt stays on** for this repo (user, 2026-11-01): no `allowDefaultBranchCommits`.
- **Install the tag rather than master?** Merging to master currently IS
  shipping. Against: users lose immediate fixes. Mitigating: PRs run all 8 jobs.
- **Never seize the output-style slot.** One global field; `force-for-plugin`
  overrides the user's own choice.

### Open, not started
- **What is actually at 90%?** Every billing line nets $0.00 yet the email fired.
  The included-minutes counter is not exposed by the API — read the Billing page.
- **An unexplained deny.** A `sensitive file access` block fired on a commit
  command, unreproduced in five attempts. If it recurs, capture the command first.
- **Stacked PRs**: merging a parent and deleting its branch CLOSES the child.
---

## Log

