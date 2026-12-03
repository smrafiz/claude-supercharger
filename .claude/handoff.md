# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State

*Verified 2026-12-03 (session `c7ed25f1`, "Claude SC"); machine `/Users/radiustheme` (per-machine). Re-check `gh pr list`, `git log origin/master -3` and `gh run list --branch rel/4.5.1` first.*

- **Released: v4.5.1** (tag `v4.5.1`, master `55544409`, GitHub release published, `rel/4.5.1` deleted; verified 2026-12-03). It carries #398-#401. Installed copy on this machine is still 4.5.0 until the user types `/sc-update` (per-machine). Readback was told 4.5.1 is out.
- **No agent running, no open PR, checkout on master.** Stale merged remote branches to prune on the user's word (verify with `gh pr list --head <b> --state merged`).
- **Next (4.5.2, none started):** claim-gate follow-up (Opus plan first), notebook guard size check before jq + lone surrogate, covers-path alignment (tell Readback first), `bash-test-write-guard`, docs-figures follow-up, load-aware margins for four Windows timing rows.
- **Needs the user:** `/sc-update` to install 4.5.1; permission-prompt datapoint on 4.5.0; #373 probe; branch pruning yes/no.
- **Rules that hold:** Sonnet builds / Opus plans+reviews (Opus fixes only when the user asks), never Fable, no worktrees, one builder at a time on the checkout, suites and reviews from `git archive` copies, Windows dispatched once per round, merge on green only after verifying the tested sha equals the PR head, at the round cap revert own follow-up code to the last Opus-cleared bytes. Uncommitted `.claude/handoff*.md` must NEVER enter a commit.
- **Readback peer** (`Readback`; sessions get renamed: `ListAgents` first): waits for the `bash-test-write-guard` name in the covers file and a heads-up BEFORE the covers path changes.

### Log
#### 2026-12-03 (deep) — c7ed25f1
Merged #399 (readback selfmod, 3 Opus MUSTs accepted in writing), #400 (claim-gate; the fix-all round was reverted after 3 Opus MUSTs), #401 (Windows timing rows). Master CI had gone red on a Windows timing row; fixed. Released 4.5.1 (`55544409`, tag v4.5.1) via stage/promote from a clean clone.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-12-02 (deep) — c7ed25f1
Merged #395-#398 (README revamp + wording, guard parity/CRLF heredoc fixes after Opus R1-R4 and one waived round); built and pushed the readback selfmod protection (R2: 3 MUSTs open) and the claim-gate numeric-parse/masked-exit fix (R1 fixes in, R2 pending). Windows CI caught CR-CR-LF test construction and a flaky notebook row; timing rows flake under load.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-12-01 (deep) — c7ed25f1
Merged #389-#397 (work cap, uninstall re-strip, statusline, README revamp), consulted readback, released v4.5.0 and updated this machine. Planned the 4.5.1 guard fixes (continuation-join parity, notebook guard); join fix built and pushed, review and suite stopped at shutdown. Windows CI caught env-var, fd 3 and WSL-bash traps macOS hid.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-11-30 (deep) — c7ed25f1
Merged #386-#388 (Fable guard, scanner stdin, guard linear scan) after Opus loops with a MUST in 5 of 6 T2 changes; split the input-size PR at the round cap; built the work cap (R1/R2 fixed, R3 pending). Windows/ubuntu CI red three times on test assumptions macOS hid. Open: prompt dialogs despite autopilot, two pre-existing Rule 0 bypasses.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-11-29 (deep) — c7ed25f1
Merged #381-#385 after Opus loops (readback gaps, stop-verify kill switch, smart-approve registry, guard detector race); built #386 Fable guard and input-size PR-1 (Opus R1/R2 each found a MUST). Windows red on two new tests. Full suites 9122-9199. Memory: new-guard bypass checklist, load flake was a real fail-open.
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

