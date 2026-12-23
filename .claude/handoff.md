# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-21 (session `ddc8d265`, after #435 and #436 merged).*
- master `1a761a73`; last release **v4.5.2**; **4.5.3 HELD by the user** (recommended right after the next git-safety PR merges). New since 2026-12-20: #435 (eval-agents.sh passes each agent's model, budget knob), #436 (git-safety squeezes tab/space runs per segment, glob-gates its -n/--no-verify/alias regexes, non-numeric `SUPERCHARGER_COLLAPSE_FORK_BYTES` falls back to 1024; Opus plan, R1 one SHOULD fixed, R2 clean).
- Open PRs: this docs PR only. Pending list in priority order: `docs/PENDING-2026-12-21.md`.
- Next T2 chunk: item 3 (option-abbreviation and tab handling in `normalize_cmd`, plus the same fork-cap check inside `normalize_cmd`). Opus plan done (scratchpad, per-machine); split into PR1 (tabs/space runs + cap) and PR2 (quoting and segment splitting). Details stay out of the public repo until fixed.
- Keyword eval 2026-12-21: old agents 16/1/1 ($2.99), new 17/1/0 ($3.33); no regression, not a quality measure. Judged eval planned (item 11).
- CI: `tests/test-mcp-provenance-shapes.sh:86` (<5 s) failed twice on macOS CI for #436, passed on rerun. macOS runners are sometimes not acquired (job cancelled with no steps): rerun.
- Per-machine (this Mac): installed Supercharger still `091dea72` (not updated to #435/#436). No bash 5 locally.

### Log
#### 2026-12-21 — ddc8d265
Reran the old-vs-new agent keyword eval (no regression). Merged #435 and #436 (git-safety per-segment squeeze; T2 Opus plan, R1, R2; macOS timing flake and an unacquired runner needed reruns). Opus planned the next git-safety chunk; wrote the prioritised pending list.
Detail: `docs/PENDING-2026-12-21.md`

#### 2026-12-20 — ddc8d265 (deep)
Merged #431 (docs), #432 (git-safety whitespace collapse; Opus plan, R1-R3 + one user-waived R4; AWS re-probe 0.26 s) and #433 (agents upgrade; T1 R1-R2). First CI red on both from my misses: bash 5 xtrace spells the G-HD glob `== *<<*`, and `configs/commands-shipped.txt` was not regenerated. Installed `091dea72` locally.
Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`

#### 2026-12-17 — ddc8d265 (AWS root cause)
Ran a 20-job throwaway probe workflow (`probe/g435-aws`, never merged): all 5 AWS-hosted jobs reproduced G435 at 27 s and G524 at 18 s in C.utf8, 0 of 15 Azure jobs; a timestamped xtrace pinned about 9 s on each of three unanchored regexes in `git-safety.sh`. Fix #429 (Sonnet build, Opus R1: no MUST, 20000-string superset fuzz 0 mismatches); re-probe 0.26 s on AWS. Merged #425 and #429; macOS needed 2 reruns (runner not acquired).
Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`

#### 2026-12-17 — ddc8d265 (continued)
Merged #426 (T5 Windows cap), #427 (mkfifo reverse-shell, Opus R1-R5, 7 dropped detections restored after I measured master vs branch) and #428 (compactors emit the Bash output object; Opus R1 found an env-size MUST, R2 a timing-trap SHOULD). Windows dispatch caught two test-only issues, both fixed: T5 on a stale base, and a CRLF-inflated env-cap row (a diag probe branch showed the hook was fine). Closed stale #418; deleted `probe/diag-trace-win`.
Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`

#### 2026-12-15 — ddc8d265 (deep)
E3 (#422) and the Claude Docs provenance/truncator crash fix (#423) merged (Opus plan, Sonnet build, R1+R2 each); installed copy updated and replay-verified. Windows gate caught a CRLF byte-compare in the new test; ubuntu caught the 131072-byte env-string cap on a 128k pad. mkfifo rating fix built (`54f760fa`); Opus R1 found 2 MUST, fix round pending the user's window ruling. Memory pass: 7 entries updated, 1 created.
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

