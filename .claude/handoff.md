# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-17 (session `ddc8d265`, end of session, after #425-#430 merged).*
- master `1b52e5d4`; last release **v4.5.2**; **4.5.3 HELD by the user**. Unreleased on master: #425 (handoff), #429 (git-safety glob-prefilters three unanchored regexes; fixes a 27 s/18 s slowdown on AWS runners in UTF-8), #408, #409, #412, #414-#417, #419, #420, #422 (E3), #423 (provenance/truncator list/str), #426 (Windows CPU cap 4 -> 12 s, prompt-source-trim T5), #427 (reverse-shell: a lone `mkfifo` is no longer CRITICAL; needs a network/shell-pipe tool within 2000 chars; 7 master detections restored; Windows-only 15 s ReDoS bound), #428 (bash-output-compactor and trace-compactor return `updatedToolOutput` as the Bash object `{stdout,stderr,interrupted,isImage}`; a bare string was rejected by Claude Code so compaction never landed).
- **No MUST open.** #427 went through Opus R1-R5 (R3 MUST fixed in R4; 7 dropped detections restored in R5, 0 MUST). #428 went through R1 (env-size MUST, fixed), R2, R3 (clean).
- Open PRs: none besides this docs update. #418 closed (stale). Probe branches deleted (remote `probe/g435-aws`, `probe/trim-10`, `probe/diag-415`) and 33 merged local branches deleted; kept local `docs/handoff-2026-12-10` (1 ahead) and `fix/guard-work-cap` (4 ahead), unmerged; about 30 remote branches of merged PRs remain (not authorized for deletion).
- Deferred, unbuilt (Opus R5 SHOULDs): reverse-shell `| sudo /bin/sh` and `| exec /bin/sh` (path after the launcher) and gawk `/inet4/` `/inet6/` (`/inet[46]?/`). CONSIDER gaps vs master: `${SHELL} -i`, `fish -i`, `sudo -E`/`-u`, `env -i`, doas/nohup/setsid, `from socket import *`. Open design item: P1/P2 quoting downgrades (a match ending in a quoted span hides a live tail; same-line greedy live middle).
- Root cause of the ubuntu G435/G524 flake (FIXED by #429): on AWS-hosted runners (Intel Xeon 6975P-C, bash 5.3.9, glibc) three unanchored regexes in `git-safety.sh` (`-c core.hookspath`, `-c include.path=`, `-c|--config-env alias.`) took about 9 s each on a 131072-space padded command in a UTF-8 locale (27 s G435, 18 s G524, past the 15 s hook timeout, so fail-open); Azure runners took 1.7 s, the C locale 0.26 s. A 20-job probe (5 AWS, 15 Azure) after the fix: 0.25-0.55 s on both. Still open (Opus R1 of #429): (a) SHOULD, adding the literals `hookspath`, `.path=`, `alias.` as plain words to a padded command re-runs all three regexes (same on master); fix = collapse whitespace runs first; (b) CONSIDER, `cmd-normalize.sh:627` `(^|[^<])\<\<-?` is the same unanchored shape on the padded raw command; (c) the G-PF row asserts only the `*hookspath*` prefilter positively. A cancelled macOS job with 0 steps run is the "runner not acquired" case: rerun it (#429 needed 2 reruns). Pre-existing: `scan_text` is quadratic on a 1 MB single line with many reverse-shell hits (312 s at 4.4 MB); workflow-guard fails open on it. Bash outputs of about 131k or more never compact on Linux (TC_OUTPUT is passed in an env var).
- Queued, unstarted: dotenv-file guard with trailing spaces; output-scanner placeholders; provenance follow-ups; PR-B masked-grep, `.pub`-run, R4 CONSIDER 1/2, Readback C8/C5; replace wall-clock timing bounds with a scaling check (time at S vs 4S); PowerShell output shape for the two compactors (unchecked).
- Per-machine (this Mac): installed Supercharger is `1b52e5d4` (update.sh --yes 2026-12-17, claude-check 184/184), so #427-#430 ARE live locally from the next session; live acceptance of the compactors' Bash object shape in Claude Code is unconfirmed; autopilot full until 17:24 on 2026-12-17; load average above 30 during gates fails timing rows (rerun alone before believing).

### Log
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

#### 2026-12-13 — 9c8cc57a
C6 merged (#419; Opus R1 MUST: flag created mid-session left nobody enforcing, fixed with `sc_rb_clear_covers`). E2 built by Sonnet (19 sites) and pushed WIP; gates, mutation proof, fuzz, timing done; Opus R1 found M1 (helper slower on per-option loops, fail-open at lower input size) + S1 (12 missing e2e rows). Fix plan pending.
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

