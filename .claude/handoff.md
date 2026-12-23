# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-23 ~11:40 UTC (session `5645504d`).*
- master `bf5e9a7c` = **v4.5.3 released** (tag + GitHub release). Includes #438 (PR1 tab/abbrev), #439, #437, #440.
- Open PR #441 (`docs/readme-gaps`, README/FEATURES gaps + installer Safe count): CI green (ubuntu + macOS). Not merged; waiting on the user's word.
- IN FLIGHT, UNCOMMITTED on `fix/claude-md-end-marker`: end marker for the CLAUDE.md block (`tools/claude_md_block.py` + install/uninstall/sc-toggle/input-budget). Opus R1 MUST fixed; R2 MUST + SHOULDs fixed in R3 (commit on branch, gates green, repros keep user text); Opus R3 DONE: 1 MUST (reproduced: end-marker search not fence-aware; old anchor-ended block + user's fenced full-block sample ⇒ sample deleted, no backup) + 2 SHOULD (inline/indented ``` mis-pairs and hides our block ⇒ duplicate block; stacked old+marked blocks no longer stripped in one pass). T2 cap reached ⇒ USER DECIDES: re-plan/split, waive one narrow round, or accept risk. Details: brief R3 section. Then rebase on master (#441 touched install.sh), PR, Windows dispatch. Targeted gates green on macOS.
- Next T2 after that: PR2 (remaining git-safety spelling gaps; details private). E-HG1 cause still unknown.
- Per-machine (this Mac): installed v4.5.3. Token Optimizer block in `~/.claude/CLAUDE.md` restored by hand after the update wiped it; the next update wipes it again until the end-marker fix ships. No bash 5 locally.

### Log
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

#### 2026-12-17 — ddc8d265 (continued)
Merged #426 (T5 Windows cap), #427 (mkfifo reverse-shell, Opus R1-R5, 7 dropped detections restored after I measured master vs branch) and #428 (compactors emit the Bash output object; Opus R1 found an env-size MUST, R2 a timing-trap SHOULD). Windows dispatch caught two test-only issues, both fixed: T5 on a stale base, and a CRLF-inflated env-cap row (a diag probe branch showed the hook was fine). Closed stale #418; deleted `probe/diag-trace-win`.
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

