# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-07 (session `482bed59`, "Claude SC").*
- master `98e69fc6` (handoff #406 merged) on top of `1eeb3fbc` = **v4.5.2 released** (tag + GitHub release 2026-12-07). Branch `docs/handoff-2026-12-07-deep`: KNOWN-ISSUES #9 + deep brief (docs PR pending).
- 4.5.2 = #403 claim gate, #404 notebook guard + ask keys (merged `3b5fbecd`), #405 T0 (merged `8ab00e2c`).
- Open PRs: none (the deep docs PR once opened).
- Installed here: 4.5.2 (per-machine, mac).
- Next (4.5.3 candidates): safety.sh slow sed-cred command; covers-path alignment (tell Readback first); bash-test-write-guard; ReDoS 2 s row load margin; stale hand-written counts in docs.

### Log
#### 2026-12-07 — 482bed59
Fixed #404's Windows key row (jq CRLF), merged #404 + #405 (T0), released v4.5.2 from a clean clone, updated this machine.
Detail: `.claude/handoff-2d3fa15a-7bce-4288-982f-19aa581820a0.md` (deep; same session, resumed — the 482bed59 file is its short brief).

#### 2026-12-06 — 2d3fa15a
Merged #402 and #403 (claim-gate 4.5.2: replay caught 8 false blocks, Opus R1 MUST on the work budget, both fixed). Built #404 notebook guard + shared ask-key fix through Opus R1-R3 (two MUSTs on autopilot approving unrecorded asks). User's probe: CC replaces lone surrogates before hooks.
Detail: `.claude/handoff-2d3fa15a-7bce-4288-982f-19aa581820a0.md`

#### 2026-12-03 (deep) — c7ed25f1
Merged #399 (readback selfmod, 3 Opus MUSTs accepted in writing), #400 (claim-gate; the fix-all round was reverted after 3 Opus MUSTs), #401 (Windows timing rows). Master CI had gone red on a Windows timing row; fixed. Released 4.5.1 (`55544409`, tag v4.5.1) via stage/promote from a clean clone.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-12-02 (deep) — c7ed25f1
Merged #395-#398 (README revamp + wording, guard parity/CRLF heredoc fixes after Opus R1-R4 and one waived round); built and pushed the readback selfmod protection (R2: 3 MUSTs open) and the claim-gate numeric-parse/masked-exit fix (R1 fixes in, R2 pending). Windows CI caught CR-CR-LF test construction and a flaky notebook row; timing rows flake under load.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

#### 2026-12-01 (deep) — c7ed25f1
Merged #389-#397 (work cap, uninstall re-strip, statusline, README revamp), consulted readback, released v4.5.0 and updated this machine. Planned the 4.5.1 guard fixes (continuation-join parity, notebook guard); join fix built and pushed, review and suite stopped at shutdown. Windows CI caught env-var, fd 3 and WSL-bash traps macOS hid.
Detail: `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`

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

