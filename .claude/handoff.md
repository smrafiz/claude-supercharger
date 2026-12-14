# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-14 (session `9c8cc57a`).*
- master `31c8d7c8` (#420, E2 merged); last release **v4.5.2**; **4.5.3 HELD by the user**. Unreleased on master: #408, #409, #412, #414, #415, #416 (E1), #417, #419, #420.
- **E2 (KNOWN-ISSUES #10) merged as #420**, squash of head `869ad12b` (E2 swaps, M1, R3 probe arm, R4 second probe). Opus R4: no MUST/SHOULD, 2 CONSIDERs. Gates rc 0 (leading-trim 147/147, e2e 24/24); dispatch CI run 49267577596 green on ubuntu bash 5, macOS, Windows x4; PR CI green on the same sha. Local full suite rc=1 from 2 timing rows under load, both pass alone.
- Next, all unstarted: delete local `fix/leading-trim-e2`; E3 `lib-prompt-source.sh:21`; long-first-token class doc; hoist sites ~1240/1246 arm; R4 CONSIDER 1 (helper under-strips NBSP on invalid UTF-8) and 2 (no row for non-ASCII gaps 1400-1999); PR-B masked-grep; `.pub`-run; env-file-guard `.env`+trailing spaces; Readback C8 (after their gates fixture), C5 only after replay shows FPs.
- Open: PR #418 (handoff, open); E3 `lib-prompt-source.sh:21`; PR-B masked-grep; `.pub`-run; env-file-guard `.env`+trailing spaces; Readback C8 (after their gates fixture), C5 only after replay shows FPs. Throwaway remote branches `probe/trim-10`, `probe/diag-415` await the user's OK to delete; unanswered: OK to run a `claude -p` probe; local `feat/readback-c6` not deleted.
- Per-machine: autopilot full on this Mac until 17:21 (2026-12-14) unless renewed; bash 3.2 only measured locally, glibc/Windows via dispatch.

### Log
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

#### 2026-12-08 — 7727109f (deep)
Ran the sibling ReDoS probe #9's plan asked for: 103 literal regexes, 7 quadratic, one reachable (grep args, 25k-36k char window past the 15 s hook timeout). Logged as KNOWN-ISSUES #10; merged #410 (the 12-07 handoff). Memory pass; no code change.
Detail: `.claude/handoff-7727109f-e250-44a1-b8b5-5a158e8baf6c.md` (the 12-07 entry below shares this brief).

#### 2026-12-07 — 7727109f
Profiled KNOWN-ISSUES #9 (71 of 71.2 s in `_SED_READS_RE`, exponential on backslash runs), Opus plan, Sonnet build; Opus R1 caught a lost unquoted-delimiter deny (fixed), R2 clean. Merged #407, #408, #409; #408 turned master's Windows gate red (bare `bash` = WSL stub), fixed in #409 and verified by a Windows dispatch run. Release held.
Detail: `.claude/handoff-7727109f-e250-44a1-b8b5-5a158e8baf6c.md`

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

