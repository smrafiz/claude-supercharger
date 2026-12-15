# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-15 (session `ddc8d265`).*
- master `839d0742` (#424); last release **v4.5.2**; **4.5.3 HELD by the user**. Unreleased on master: #408, #409, #412, #414, #415, #416, #417, #419, #420, #422 (E3), #423 (provenance/truncator list-str fix).
- **IN FLIGHT:** local branch `fix/reverse-shell-mkfifo` (`54f760fa`, unpushed, no PR): mkfifo CRITICAL false-positive fix. Opus R1 found **2 MUST** (both reproduced): a cross-line network-first match gets downgraded to "quoted in review" (master DENY becomes a warning); >200-char padding bypass. Waiting on the user's ruling on the window (recommended 200 → 2000), then a fix round, Opus R2, push, Windows dispatch, PR.
- Queued, unstarted: env-file-guard `.env`+trailing spaces; URL-credential placeholders (output scanner only); provenance follow-ups; pre-existing `_quoted_in_review` O(hits x line) fail-open on workflow/peer scanners; PR-B masked-grep; `.pub`-run; R4 CONSIDER 1/2; Readback C8/C5. Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`.
- Open: PR #418 (stale 2026-12-10 handoff, superseded; close on the user's word). Remote `probe/trim-10`, `probe/diag-415` await the user's OK to delete; merged local branches uncleaned.
- Per-machine (this Mac): installed Supercharger updated to `f0fc4f6e` on 2026-12-15 via `update.sh --yes` (list-payload replay rc 0 on installed hooks); autopilot full until 16:44 (2026-12-15); bash 3.2 only measured locally, glibc/Windows via dispatch.

### Log
#### 2026-12-15 — ddc8d265 (deep)
E3 (#422) and the Claude Docs provenance/truncator crash fix (#423) merged (Opus plan, Sonnet build, R1+R2 each); installed copy updated and replay-verified. Windows gate caught a CRLF byte-compare in the new test; ubuntu caught the 131072-byte env-string cap on a 128k pad. mkfifo rating fix built (`54f760fa`); Opus R1 found 2 MUST, fix round pending the user's window ruling. Memory pass: 7 entries updated, 1 created.
Detail: `.claude/handoff-ddc8d265-2bfc-4827-9ad4-d5bd10ccb84e.md`

#### 2026-12-14 — 9c8cc57a
E2 finished and merged (#420): R1 M1 -> one-char arm; R2 MUST (2+ char gaps) -> 1024-char probe; R3 MUST (1024+ gaps, user waived one round beyond the cap) -> second 8192 probe; R4 review clean. Dispatch CI green on all OSes, PR CI green on the same sha. Two load-only timing flakes in the local full suite.
Detail: `.claude/handoff-9c8cc57a-8988-4a33-b53c-22623e83c57e.md`

#### 2026-12-13 — 9c8cc57a
C6 merged (#419; Opus R1 MUST: flag created mid-session left nobody enforcing, fixed with `sc_rb_clear_covers`). E2 built by Sonnet (19 sites) and pushed WIP; gates, mutation proof, fuzz, timing done; Opus R1 found M1 (helper slower on per-option loops, fail-open at lower input size) + S1 (12 missing e2e rows). Fix plan pending.
Detail: `.claude/handoff-9c8cc57a-8988-4a33-b53c-22623e83c57e.md`

#### 2026-12-09 — 2a32f519 (deep)
Continued #10: Opus probe plan, glob-only linear trim helper (probe runs proved it on ubuntu/macOS/Windows), merged #414 and #415 (Windows gate caught a test-only HOME spelling bug via a diag branch). Opus R1 on #415 found the leading trim and lib-deny line 83 still quadratic; Opus PR-E plan, E1 built and R1-reviewed (unpushed). R1 also found a decoy-symlink ask bypass in critical-infra and a probable `.env`+trailing-spaces bypass. Memory pass + engineering notes (KNOWN-ISSUES #10) done.
Detail: `.claude/handoff-2a32f519-8f17-4e0d-b435-ca944dd7b825.md`

#### 2026-12-08 — 2a32f519
Opus plan for #10 found the doc's cause wrong (bash trim, not the regex) and 3 more reachable fail-opens; built PR #412 (R1-R3, no MUST); three bash-trim designs each failed a different platform (glibc quadratic; Windows multibyte tear twice), so #412 shipped the regex fixes only and was merged green 2026-12-09 (`5c88a639`). Replied to the Readback coexistence request (accepts + narrowed C6).
Detail: `.claude/handoff-2a32f519-8f17-4e0d-b435-ca944dd7b825.md`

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

