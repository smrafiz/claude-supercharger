# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-27 ~12:15 UTC (session `5645504d`, office Mac).*
- Released: **v4.5.4** (`e0a33dd5`). Public master is `f05d8262`. No open PR.
- **4.5.5 is on hold** (user, 2026-12-27): more fixes and improvements first. Release, push and merge only on the user's word.
- 4.5.5 work is on branches in `smrafiz/claude-supercharger-private` only: 5 finished and reviewed, 2 waiting for a second review, 3 waiting for a first review, 4 planned.
- **Start here:** `git fetch private`, then `private-notes/RESUME-2026-12-27.md` on branch `private/notes-2026-12-24`. Deep notes: `ENGINEERING-NOTES-2026-12-27.md` beside it.
- Never run GitHub Actions in the private repo (user, 2026-12-27). Linux and Windows results come from public CI, on the user's word.
- Three decisions wait for the user; they are listed in the resume note.
- Per-machine (office Mac): v4.5.4 installed. No bash 5 locally.

### Log
#### 2026-12-27 — 5645504d (deep, office Mac)
Updated this Mac to v4.5.4. Built and reviewed 4.5.5 fixes in parallel, and compared Supercharger with Claude Code 2.1.358 (new features, overlap, guardrails); the user added six fixes to 4.5.5. Nothing pushed publicly.
Detail: `.claude/handoff-5645504d-5036-4731-ac0b-214ece2a0cc0.md`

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

