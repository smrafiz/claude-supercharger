# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-13 (session `9c8cc57a`; Opus M1 planner may still be running, nothing else).*
- master `c0a64363` (#419, C6 merged); last release **v4.5.2**; **4.5.3 HELD by the user**. Unreleased on master: #408, #409, #412, #414, #415, #416 (E1), #417, #419.
- **Checked out: `fix/leading-trim-e2` (E2, pushed `6f891aff` + handoff commit; NO PR, no Windows dispatch).** 19 leading-trim sites swapped; unit 83/83, e2e 8/8, 19/19 mutants red, differential fuzz identical, shellcheck clean. **Opus R1: 1 MUST (M1)**: helper copies the whole string per call, per-option loops (cmd-normalize 425/435/444/474) ~2-3x slower CPU than old idiom, so git-safety hits the 15 s timeout at about half the input size (fails open). Plus S1: 12 sites lack git-safety e2e rows. Not mergeable until M1 is fixed and R2 passes.
- Next: Opus plan for M1 (fast path + call-site guard), Sonnet builds with timing row + 12 S1 rows, Opus R2 (fix diff only, round 2 of 3), full suite, `gh workflow run ci.yml --ref fix/leading-trim-e2`, PR/merge on the user's word only.
- Open: PR #418 (handoff, open); E3 `lib-prompt-source.sh:21`; PR-B masked-grep; `.pub`-run; env-file-guard `.env`+trailing spaces; Readback C8 (after their gates fixture), C5 only after replay shows FPs. Throwaway remote branches `probe/trim-10`, `probe/diag-415` await the user's OK to delete; unanswered: OK to run a `claude -p` probe; local `feat/readback-c6` not deleted.
- Per-machine: autopilot full on this Mac until 01:02 (2026-12-14); bash 3.2 only measured, glibc/Windows via dispatch.

### Log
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

