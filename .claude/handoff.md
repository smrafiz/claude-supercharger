# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-20 (session `ddc8d265`, after #431-#433 merged).*
- master `091dea72`; last release **v4.5.2**; **4.5.3 HELD by the user**. Unreleased on master: #408, #409, #412, #414-#417, #419, #420, #422, #423, #425-#433. New this stretch: #432 (git-safety collapses whitespace runs into one `tr -s` copy before its -c/alias regexes when a long segment carries `hookspath`/`.path=`/`alias.`; `cmd-normalize.sh:627` glob prefilter), #433 (agents: no `<example>` blocks, report caps, maxTurns + PARTIAL, Context7 for researcher/code-helper).
- Open PRs: none. No MUST open. AWS re-probe after #432: G435/G524 262-269 / 254-261 ms on AWS hosts.
- Next T2 chunk (not started): `git-safety.sh` alias regex ~:229 runs unprefiltered on uncollapsed `$seg`; `--no-verify` regexes ~:234/:235 same shape; G-HD's regex check is pinned to line 627 (moved regex passes vacuously, Opus R4 repro). Also: `normalize_cmd` collapses spaces only, TAB runs reach `$seg` rules (~:226/:250/:271).
- Agents: quality unmeasured. `tests/eval-agents.sh` cannot score at `--max-budget-usd 0.20` (0/18 old and new); fix = pass each agent's model, cap about $1, probe one scenario first; full old-vs-new run about $36 worst case is the user's call. Open design calls: reviewer on Opus vs Sonnet, read-only Bash for reviewer/debugger, reviewer's 0.8 confidence cut.
- Still deferred from earlier: reverse-shell R5 SHOULDs (`| sudo /bin/sh`, `| exec /bin/sh`, gawk `/inet[46]?/`), `scan_text` quadratic, compactor PowerShell shape. macOS `G2SP` timing flakes occasionally (12294 ms vs 5664 limit once, rerun green).
- Branches: local `docs/handoff-2026-12-10`, `fix/guard-work-cap` (unmerged), plus merged `docs/handoff-2026-12-17c`, `feat/agents-upgrade`, `fix/git-safety-collapse`; about 30 remote branches of merged PRs remain (deletion not authorized).
- Per-machine (this Mac): installed Supercharger `091dea72` (update.sh --yes 2026-12-20, `/sc-health` 100/100); `~/.claude/agents` matches the repo. The claude CLI warned its sign-in ends by 2026-12-21: run `claude auth login` before long jobs. No bash 5 locally: verify xtrace/glibc behaviour via a probe branch.

### Log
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

#### 2026-12-14 — 9c8cc57a
E2 finished and merged (#420): R1 M1 -> one-char arm; R2 MUST (2+ char gaps) -> 1024-char probe; R3 MUST (1024+ gaps, user waived one round beyond the cap) -> second 8192 probe; R4 review clean. Dispatch CI green on all OSes, PR CI green on the same sha. Two load-only timing flakes in the local full suite.
Detail: `.claude/handoff-9c8cc57a-8988-4a33-b53c-22623e83c57e.md`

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

