# Handoff — claude-supercharger

The project's carry file: **one per project, tracked in git, read first by a fresh
session on any machine.**

### Current State
*Verified 2026-12-09 (session `2a32f519`, "Claude SC").*
- master `5c88a639` (#412 squash: KNOWN-ISSUES #10 part A, regexes only; its subject says "bash trims" but NO trim is in it) on `6a2fc62f`; last release **v4.5.2**; **4.5.3 HELD by the user**. Unreleased on master: #408, #409, #412.
- #412 CI on `0aafd72c` (tested sha = PR head): all green incl. Windows gate + 4 shards + ubuntu + macOS (dispatch run 48221078104). The bash trailing-whitespace trims in `cmd-normalize.sh` are **unchanged and still quadratic on bash 3.2** (3 replacement designs failed glibc/Windows; see KNOWN-ISSUES #10).
- Open follow-ups: bash trim (T2, Windows+glibc proof in the plan), PR-B masked-grep, `.pub`-run quadratic, Readback coexistence C2/C3/C7, C8 (waiting on their fixture path), C6, C5 (replay first); **D3 needs the user's confirmation**.
- Per-machine: autopilot window on this Mac ends 17:23 on 2026-12-09; disk free swung to ~2 GB on 2026-12-08, 39 GB on 2026-12-09.
- Installed here: not rechecked (4.5.2 per the previous session; per-machine, mac).

### Log
#### 2026-12-08 — 2a32f519
Opus plan for #10 found the doc's cause wrong (bash trim, not the regex) and 3 more reachable fail-opens; built PR #412 (R1-R3, no MUST); three bash-trim designs each failed a different platform (glibc quadratic; Windows multibyte tear twice), so #412 shipped the regex fixes only and was merged green 2026-12-09 (`5c88a639`). Replied to the Readback coexistence request (accepts + narrowed C6).
Detail: `.claude/handoff-2a32f519-8f17-4e0d-b435-ca944dd7b825.md`

#### 2026-12-08 — 7727109f (deep)
Ran the sibling ReDoS probe #9's plan asked for: 103 literal regexes, 7 quadratic, one reachable (grep args, 25k-36k char window past the 15 s hook timeout). Logged as KNOWN-ISSUES #10; merged #410 (the 12-07 handoff). Memory pass; no code change.
Detail: `.claude/handoff-7727109f-e250-44a1-b8b5-5a158e8baf6c.md` (the 12-07 entry below shares this brief).

#### 2026-12-07 — 7727109f
Profiled KNOWN-ISSUES #9 (71 of 71.2 s in `_SED_READS_RE`, exponential on backslash runs), Opus plan, Sonnet build; Opus R1 caught a lost unquoted-delimiter deny (fixed), R2 clean. Merged #407, #408, #409; #408 turned master's Windows gate red (bare `bash` = WSL stub), fixed in #409 and verified by a Windows dispatch run. Release held.
Detail: `.claude/handoff-7727109f-e250-44a1-b8b5-5a158e8baf6c.md`

#### 2026-12-07 — 482bed59
Fixed #404's Windows key row (jq CRLF), merged #404 + #405 (T0), released v4.5.2 from a clean clone, updated this machine.
Detail: `.claude/handoff-2d3fa15a-7bce-4288-982f-19aa581820a0.md` (deep; same session, resumed — the 482bed59 file is its short brief).

#### 2026-12-06 — 2d3fa15a
Merged #402 and #403 (claim-gate 4.5.2: replay caught 8 false blocks, Opus R1 MUST on the work budget, both fixed). Built #404 notebook guard + shared ask-key fix through Opus R1-R3 (two MUSTs on autopilot approving unrecorded asks). User's probe: CC replaces lone surrogates before hooks.
Detail: `.claude/handoff-2d3fa15a-7bce-4288-982f-19aa581820a0.md`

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

