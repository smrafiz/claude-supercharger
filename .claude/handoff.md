# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-25 ~13:22 UTC (session `37b288b3`).*
- Released: **v4.5.4** (`e0a33dd5`), master is the same commit. Security advisory GHSA-qpvh-59rq-j7rw is public (High 7.8, <= 4.5.3).
- CI: green on `e927adca` on all three systems, Windows included. The run on the release commit (51791463824) was still queued.
- No open PR from this work. Next: 4.5.5. Its list is private: `private-notes/NEXT.md` in `smrafiz/claude-supercharger-private`, branch `private/notes-2026-12-24`.
- Merge, push and release only on the user's word.
- Per-machine (both Macs): v4.5.3 installed when this was written; update from the home folder, not from inside a project. The 4.5.4 installer keeps text after our CLAUDE.md section and backs the file up. No bash 5 locally.

### Log
#### 2026-12-25 — 37b288b3 (home Mac)
Finished the last four 4.5.4 items, merged everything as #445, released v4.5.4 and published the security advisory. macOS runners were not acquired several times; reruns fixed it.
Detail: `.claude/handoff-37b288b3-e043-402d-8cf9-25e33cbc388d.md`

#### 2026-12-24 — 6d82b605 (deep, home Mac)
Finished the Opus review rounds on the 4.5.4 hardening branches and fixed what they found; pushed to the private repo only. Trimmed this project's start-up context with a local settings script.
Detail: `.claude/handoff-6d82b605-e778-4f12-b1d5-37cc235db269.md`

#### 2026-12-24 — 5645504d (continued)
Re-planned the fence handling with Opus and took #443 through three Opus rounds; merged #442 (model 5.6 prices). Found the cause of the flaky session-memory row (SIGPIPE under pipefail). macOS runners were not acquired several times; full dispatch runs were green on all three systems.
Detail: `.claude/handoff-5645504d-5036-4731-ac0b-214ece2a0cc0.md`

#### 2026-12-23 — 5645504d (deep)
Merged #438/#439/#437/#440, released v4.5.3, installed it here. Found update.sh deleting content after our CLAUDE.md block; Opus plan, Sonnet build, R1 MUST fixed, R2 found a new MUST (open), uncommitted. Opened docs #441 from a README audit.
Detail: `.claude/handoff-5645504d-5036-4731-ac0b-214ece2a0cc0.md`

#### 2026-12-21 — ddc8d265 (deep, shutdown)
Ran the agent eval (no regression), merged #435 and #436 (Opus R1 SHOULD: non-numeric cap → superlinear path, fixed with tests; R2 clean). Opened docs #437. Opus planned item 3 (7 root causes, 700-command differential, 0 weaker); Sonnet built PR1, uncommitted. macOS `:86` timing row red 4 times; E-HG1 flaked once.
Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`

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

