# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State

> **UPDATE (end of 2026-11-30):** work-cap branch `fix/guard-work-cap-r` is now HEAD `cb4d5f15` (local, NOT pushed): the wrapper-bound work (`77fd0cc8`, `300ccc28`) was REVERTED (Opus narrow recheck: deny->allow at the 64-strip bound; user decision) plus one comment commit listing residuals; tree = the R2-reviewed `b21da97f` code (cap 32768 keep ask, linear case tests, CRLF sed, notebook length prefix). Full suite `scratchpad/suite-wc5.log` started on it; NEXT: read `rc=`, quick Opus recheck of the revert diff, push, Windows dispatch, PR, merge on green, then handoff docs PR, PR L, PR S, the two Rule 0 bypass fixes, the scan-deadline PR (plan: re-exec in own process group + sleep watchdog, ask 'NOT checked' ~8 s, safety.sh + git-safety.sh; never `pkill -f`). On CC >= 2.1.295 a hook timeout with onFailure block is a deny.

> **UPDATE 2 (latest, 2026-11-30): PR #389 (`fix/guard-work-cap-r`, head `cb4d5f15`, pushed) is OPEN and CI is RED on ubuntu (macOS also fail; Windows run 46418785571 was in progress). Opus recheck of the revert diff: no MUST (diff vs b21da97f is comment-only; 150-command differential 0 differences). Failing rows on ubuntu (run 46418804583): `work cap: W = 32768 exactly: allow — got timeout`; `work cap: notebook cell with 128 KB of a;: ask — got allow`; `the relayed notebook ask is a keep ask — keep file empty`; and EXISTING tests the cap now changes by design: `a LONG dangerous command is still blocked (via the fallback path)`, `the size gate makes safety.sh markedly faster on a large command — median 1.47x`, `PR A: 12000 quoted spans still block, inside the hook timeout — verdict=ASK after 0s` (a >32 KB command now gets the cap's keep ask where those tests expect a deny). NOT yet analysed: decide (a) update those existing rows to accept ask for >32 KB shapes (deliberate trade: padded dangerous commands ask instead of deny; on CC >= 2.1.295 the old behaviour on timeout was deny) or (b) rethink the cap; fix the Linux-specific rows (`W=32768 exactly` timeout, notebook rows allow on ubuntu: Linux bash 5/jq differences). The local full suite was SKIPPED by the user's order, which is why these were not seen locally. Do NOT merge #389 until green.**
*Verified 2026-11-30 (session `c7ed25f1`, "Claude SC"); machine `/Users/radiustheme` (per-machine). Re-check `gh pr list` first.*

- **Released: v4.4.9** (latest tag). Master `28a37d78` (#388). Unreleased and on hold (user): #366, #368, #370-#388. Merged this stretch: #381 covers-file arm switch + caveman-wrapped gates, #382 `stop-verify` kill switch, #383 smart-approve hook-asks registry, #384 pending doc, #385 detector race fix, #386 Fable deny hook, #387 scanners read stdin, #388 guard linear-time scan.
- **In flight:** branch `fix/guard-work-cap-r` (local, NOT pushed, HEAD `77fd0cc8`, 4 commits on master): the guard work cap (W = len + 16 x separators, keep ask above `SUPERCHARGER_GUARD_MAX_WORK` default 32768, stacked wrappers bounded at 64). Opus R1/R2 MUSTs fixed; **Opus round 3 and the local full suite were still running: results unread.** (see UPDATE).
- **Next, one builder at a time (plans done):** PR L (uninstall re-strip after backup restore + batch-editor sonnet), PR S (`statusLine.refreshInterval: 3` + red Fable statusline), then two PRE-EXISTING Rule 0 bypasses on master (escaped-backslash line continuation `cmd-normalize.sh:1197`; notebook-exec-guard lone-surrogate fail-open `:87`), then the handoff docs PR and `MEMORY.md` compaction.
- **RELEASE PLAN (user 2026-11-30): release 1 AFTER the work cap, PR L, PR S, the handoff docs PR and the MEMORY.md compaction merge; release 2 later (trust gate PR-B, input-size PR-2, small T2 PRs).** Then `/sc-update` and tell `Readback`.
- **Needs the user:** prompt-dialog datapoint (do dialogs vanish by themselves? did other projects run `/sc-autopilot`; `/sc-autopilot 8h global full`), #373 live probe, `origin/wip/download-ledger` (recommend delete), ruling on builders' re-runs after guard denials.
- **Readback peer:** told the registry contract and #376-#383. Rules (Sonnet builds / Opus reviews, no worktrees) hold; merge on green for ordinary PRs, guard PRs need a clean Opus round and green Windows.

### Log
#### 2026-11-30 (deep) — c7ed25f1
Merged #386-#388 (Fable guard, scanner stdin, guard linear scan) after Opus loops with a MUST in 5 of 6 T2 changes; split the input-size PR at the round cap; built the work cap (R1/R2 fixed, R3 pending). Windows/ubuntu CI red three times on test assumptions macOS hid. Open: prompt dialogs despite autopilot, two pre-existing Rule 0 bypasses.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-11-29 (deep) — c7ed25f1
Merged #381-#385 after Opus loops (readback gaps, stop-verify kill switch, smart-approve registry, guard detector race); built #386 Fable guard and input-size PR-1 (Opus R1/R2 each found a MUST). Windows red on two new tests. Full suites 9122-9199. Memory: new-guard bypass checklist, load flake was a real fail-open.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-11-27 (deep) — 5623ea04
Built and merged the readback covers-file writer (#376) with the CRLF `.disabled-hooks` fix it exposed on Windows CI, then #377 (`TERMINATED_RE` `\\b` raw-string bug, two readback nits). Full suite 9094/0. Researched a GUI for Supercharger (mod pane feasible, nothing built). Memory: eighth Windows trap, plus the vacuous-test lesson.
Detail: `.claude/handoff-5623ea04-b8ad-4148-977a-0f0a1aac8ffc.md`

#### 2026-11-26 (deep) — c7ed25f1
Merged #368-#374 after Opus loops (claim-gate false advisories, scanner screenshots fix, readback failure-tracker with a new sync PostToolUseFailure registration, pycache ignore, pending-items doc); deleted 7 merged branches. Planned (not built): stop-verify trust gate, covers file, claim-gate readback arm. Probe for the user not yet run.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-11-25 (deep) — c7ed25f1
Built and 3x Opus-reviewed guard-gaps-2 (PR #368, round 3 no MUST); researched the best workflow and shipped it as the private `readback` repo (plugin + install.sh, 3 review rounds). Builder looped 3h on the suite (stopped).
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

