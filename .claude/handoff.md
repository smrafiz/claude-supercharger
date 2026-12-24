# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-24 ~08:35 UTC (session `5645504d`).*
- Released: **v4.5.3** (`bf5e9a7c`). On master since: #441 (docs), #442 `cb0706a3` (Opus/Sonnet 5.6 and Fable 5.2 prices, `compress.py` fixes), and #443 (this change: end marker for the CLAUDE.md block, so update/uninstall/`/sc off` keep text after it).
- Branch `fix/session-memory-large-brief`: a large handoff brief no longer kills the session-start hook (cause of the flaky `test-malformed-input` row). Reviewed; PR next.
- Before 4.5.4: guard hardening chunks, each T2 (details private, not in this repo), then PR2 (remaining git-safety spelling gaps, private too).
- Merge and release only on the user's word.
- Per-machine (this Mac): installed v4.5.3. Do NOT update it before 4.5.4 ships: the update deletes the Token Optimizer block in `~/.claude/CLAUDE.md`. No bash 5 locally.

### Log
#### 2026-12-24 — 5645504d (continued)
Re-planned the fence handling with Opus and took #443 through three Opus rounds; merged #442 (model 5.6 prices). Found the cause of the flaky session-memory row (SIGPIPE under pipefail). macOS runners were not acquired several times; full dispatch runs were green on all three systems.
Detail: `.claude/handoff-5645504d-5036-4731-ac0b-214ece2a0cc0.md`

#### 2026-12-23 — 5645504d (deep)
Merged #438/#439/#437/#440, released v4.5.3, installed it here. Found update.sh deleting content after our CLAUDE.md block; Opus plan, Sonnet build, R1 MUST fixed, R2 found a new MUST (open), uncommitted. Opened docs #441 from a README audit.
Detail: `.claude/handoff-5645504d-5036-4731-ac0b-214ece2a0cc0.md`

#### 2026-12-21 — ddc8d265 (deep, shutdown)
Ran the agent eval (no regression), merged #435 and #436 (Opus R1 SHOULD: non-numeric cap → superlinear path, fixed with tests; R2 clean). Opened docs #437. Opus planned item 3 (7 root causes, 700-command differential, 0 weaker); Sonnet built PR1, uncommitted. macOS `:86` timing row red 4 times; E-HG1 flaked once.
Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`

#### 2026-12-20 — ddc8d265 (deep)
Merged #431 (docs), #432 (git-safety whitespace collapse; Opus plan, R1-R3 + one user-waived R4; AWS re-probe 0.26 s) and #433 (agents upgrade; T1 R1-R2). First CI red on both from my misses: bash 5 xtrace spells the G-HD glob `== *<<*`, and `configs/commands-shipped.txt` was not regenerated. Installed `091dea72` locally.
Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`

#### 2026-12-17 — ddc8d265 (AWS root cause)
Ran a 20-job throwaway probe workflow (`probe/g435-aws`, never merged): all 5 AWS-hosted jobs reproduced G435 at 27 s and G524 at 18 s in C.utf8, 0 of 15 Azure jobs; a timestamped xtrace pinned about 9 s on each of three unanchored regexes in `git-safety.sh`. Fix #429 (Sonnet build, Opus R1: no MUST, 20000-string superset fuzz 0 mismatches); re-probe 0.26 s on AWS. Merged #425 and #429; macOS needed 2 reruns (runner not acquired).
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

