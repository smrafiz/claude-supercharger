## Handoff — claude-supercharger — 2026-12-03 (session c7ed25f1, --deep)

(Replaces the 2026-12-02 brief of the same session id; older text is in git history. Session is the second "Claude SC" instance, now named `Claude SC [9496b3]` in ListAgents.)

### Done
- **Merged to master, all UNRELEASED until 4.5.1 promotes** (squash; master `6f4cd3a8`, verified `git log origin/master`):
  - #398 `a2168c2b` guard parity/CRLF heredoc fixes.
  - #399 `629f9080` readback selfmod protection: Bash writes/deletes into `~/.claude/readback-covers/` and `~/.claude/hook-asks/` denied (`hooks/safety.sh` `_SELFMOD_RB*`, `_selfmod_rb_norm` depth counter, `_selfmod_rb_cd`; `hooks/path-guard.sh` component check; `tests/test-readback-dirs-selfmod.sh` 147 rows). Best effort: accepted limits are in the test header and `docs/PENDING-2026-11-26.md` 2.14 item 8.
  - #400 `def32c95` claim gate: `passed 871, failed 0` no longer reads as failed (FAIL_NUM comma bug, since 4.4.9) and a masked failing gate run no longer counts in readback mode. Shipped bytes = Opus-cleared `51cbb7c5`; tip is `6c51a5b8` (a revert of the rejected fix-all `9f01ec73`).
  - #401 `6f4cd3a8` test-only: Windows-only 60 s bounds for the work-cap notebook row and the 32000-space masked-gate row; `docs/PENDING-2026-11-26.md` 2.14 item 9 records the real Windows limit.
- **Release 4.5.1 RELEASED 2026-12-03 (tag `v4.5.1`, master `55544409`, release published, `rel/4.5.1` deleted; verified).** It was staged (not promoted) when the sections below were written: branch `rel/4.5.1`, commit `55544409` "chore: release v4.5.1" (6 files: version fields, one README line, one CHANGELOG line; no handoff files), pushed. CI run 47090516811 was `in_progress` when this brief was written. Staged from a CLEAN CLONE at `<scratchpad>/rel/repo`, because the two modified handoff files are tracked and `release.sh` runs `git add -A`.
- Readback was told (SendMessage, delivered) what 4.5.1 contains, that covers path/names are unchanged, and that the covers-path alignment and `bash-test-write-guard` name stay deferred. No reply seen.
- `origin/wip/download-ledger` deleted by the user's word (drafts of #360, already merged; I had wrongly said it was unbuilt, corrected).

### In Flight
- **DONE after this brief was written: `promote 4.5.1` ran from the clean clone, rc 0; Readback told 4.5.1 is out. Remaining: the user types `/sc-update`.** (Old note follows.) **`rel/4.5.1` CI** (run 47090516811, checked at write time: ubuntu, shellcheck, version, manifest, latency green; macOS test job `in_progress`; the Windows jobs are `skipped` on a rel push by design, and promote's Windows requirement is master's run at the base `6f4cd3a8`, which IS green; if promote refuses, dispatch `gh workflow run ci.yml --ref rel/4.5.1`). When EVERY job is green, run `bash tools/release.sh promote 4.5.1 --yes` FROM THE CLEAN CLONE (`cd <scratchpad>/rel/repo`), which fast-forwards master, tags `v4.5.1`, publishes the GitHub release and deletes the branch. Then the user types `/sc-update` (agents cannot). A macOS job can be cancelled with 0 steps = runner not acquired: `gh run rerun <id> --failed`. If promote is run from `/Users/radiustheme/GithubRepos/claude-supercharger` the dirty handoff files may be swept in: do not.
- Nothing else is mid-flight. No agent is running. Checkout is on `master` `6f4cd3a8` with the two handoff files modified (uncommitted by design).

### Decisions Made
- **4.5.1 scope = everything on master** (user, 2026-12-03): selfmod, claim-gate, #398.
- **Claim-gate pipeline mask (S3) skipped** (user agreed): 48% of 4006 real test/gate commands end in a single `| tail|cat|head|tee`, blocking them would false-block almost half of honest runs.
- **Selfmod shipped with 3 Opus MUSTs accepted in writing** (user, 2026-12-03): `.*`/`.claude/.claude` read as `..`, `.\.`, `pushd >|`/`<`/`--`; recorded in the test header and PENDING 2.14 item 8. Structural follow-up for release 2: make tampering DETECTABLE (checksum of covers file/hook-asks recorded at SessionStart, readback verifies); needs Readback's agreement (it rejected a nonce line).
- **Claim-gate fix-all round (`9f01ec73`) reverted** (user chose option 1): Opus found 3 MUSTs in it (F7 `exit $?` after any harmless segment, superlinear F2 `||` loop up to 538 s at 660 KB, F8 budget `continue` let an older passing run beat a newer failing one). Rule applied: at the cap, a MUST in my own follow-up is resolved by reverting to the last cleared bytes, not by adding code.
- **Block-workaround ruling:** keep "a Supercharger block is final for that action"; Edit/Write on guard source/tests only after a pattern-text-only false positive, one case at a time.
- **Windows timing rows relaxed** (user said yes twice): only rows that actually failed on Windows CI, and only on MINGW/MSYS/CYGWIN; Linux/macOS bounds unchanged.
- **Opus as fixer** only where the user asked (selfmod round 2, claim-gate round 4); default stays Sonnet builds / Opus reviews. Never Fable.
- Docs-figures follow-up approved by the user (drop hand-written counts and the unsourced "~5-20K" in docs): NOT started.

### What Failed
- Selfmod rounds (R1-R5, cap waived twice): every round found new spellings of "reach the protected dir by a path or cd trick"; regexes cannot model a dir stack or every glob expansion. Stopped at diminishing returns.
- Claim-gate fix-all (F1-F9): added 3 regressions, one a hang; reverted.
- Master CI went red on `def32c95`: `tests/test-guard-work-cap.sh` notebook row (128 KB payload, hard 15 s helper timeout) failed 3 reruns on the Windows runner; a Windows runner this slow also failed the 32000-space row. Fixed by #401.
- Full local suite under load average 40-275 shows timing failures AND a non-timing looking one (`co-author: heredoc message -> DENY — got ALLOW`, a killed hook failing open under load). All 7 failing files pass alone at load ~7.
- Reading a watcher output file full of `gh` hint lines flooded context; filter with `tail ... | grep -v '^hint\|^  -'`.

### Blockers
- None for promote except `rel/4.5.1` CI being green. Everything else waits on the user's word.

### Worktrees
- none (main checkout only; the clean clone in the scratchpad is a plain clone, not a worktree).

### Files Touched
- Merged: `hooks/safety.sh`, `hooks/path-guard.sh`, `hooks/claim-evidence-gate.sh`, `tests/test-readback-dirs-selfmod.sh`, `tests/test-claim-evidence-gate.sh`, `tests/test-claim-readback-arm.sh`, `tests/test-guard-work-cap.sh`, `docs/PENDING-2026-11-26.md`.
- Uncommitted (never commit): `.claude/handoff.md`, `.claude/handoff-c7ed25f1-03ea-465a-820d-7e75d4eaf0d9.md`.
- Stale remote branches to prune on the user's word (all merged/squashed): `docs/handoff-2026-11-30`, `docs/pending-bash-guard`, `docs/pending-followups-2026-12-01`, `docs/readme-claims-4-5-0`, `docs/readme-readback`, `docs/readme-revamp`, `feat/statusline-refresh-fable`, `fix/claim-gate-numeric-and-mask`, `fix/readback-dirs-selfmod`, `fix/work-cap-windows-row`, `fix/continuation-join-parity` and others: verify each with `gh pr list --head <b> --state merged` before deleting.

### Resume With
Read `.claude/handoff.md` and this brief. 4.5.1 is released; ask the user to confirm they ran `/sc-update` (check `~/.claude/supercharger/.version`). Then the 4.5.2 queue below, one item at a time.

### Start With
- `/sc-autopilot 8h full` — autopilot is per-session and expired with the old session.
- `/sc-status` — confirm the installed version after the user runs `/sc-update`.

### Measurements
- Claim-gate corpus of 846 counted commands: `73cc354a` newly blocked 60 (7.1%); `b4c132ea` 11 (1.3%). 1923 of 4006 real test/gate commands (48%) end in one `| tail|cat|head|tee` stage.
- Claim-gate hook time (macOS, other jobs running): `b4c132ea` `'ruff check;'*N` 7.6 s at N=30000 (330 KB), 25.8 s at 660 KB; `dabdf904` ~0.7 s at 660 KB; rejected `9f01ec73`: `"ruff check"+" || x"*800` (4 KB) 42 s, `"ruff check || true"+" ; true"*N` 200 KB 49 s, 660 KB 538 s (`51cbb7c5` under 1 s on all). Hook timeout in hooks.json: 15 s.
- Selfmod `96ca1412`: 30 KB hostile inputs 0.35-2.1 s, inputs over 90 KB stop early with `ask` in ~0.3 s (work cap W = len + 16 x separators, default 32768).
- Suites: selfmod full suite 9860 passed, 1 failed (40 KB linear-scan parity row 7.76 s vs 6 s bound under load; 311/0 alone). Claim-gate suite 9785 passed, 1 failed (same row, 7.96 s). Work-cap branch suite 9926 passed, 7 failed under load average >40; all 7 files pass alone.
- Windows (Git Bash) payload cost: 128 KB notebook cell exceeds the 15 s helper timeout on a slow runner; earlier note: 300 KB needs ~60 s.
- Master CI on `6f4cd3a8`: green after one macOS rerun (cancelled, 0 steps).

### Rejected — do not rebuild
- **Pipeline-mask blocking (S3):** 48% of real commands end in `| tail|cat|head|tee`; would false-block honest runs.
- **Claim-gate F7 "exit $? as safe tail after any segment", F2 eager per-`||` piece building, F8 budget walk that skips big calls:** the three MUSTs Opus found at `9f01ec73`. Correct designs if redone: `exit $?` only as the segment directly after the gate; build the blanked view once and AND suffixes in one pass, stop at first matching `||`; `break` at the first call that does not fit the budget.
- **Selfmod nonce line in covers/hook-asks:** Readback rejected it.
- **A fifth selfmod patch round:** each round finds new spellings; the structural fix is detect-not-block (checksum), not more regex.
- **Download ledger as new work:** already shipped as #360.

### Dead ends
- Claim-gate timing row at 330 KB `'ruff check;'*30000`: old hook only needed 1.2 s there on this machine, so it cannot fail the old code; 660 KB or relative-baseline rows are used instead.
- `git checkout -- <path>` / `git restore` to clean the handoff files before `release.sh`: blocked by Supercharger and would be a same-effect workaround; a clean clone avoids the problem.

### Open questions
- **Unverified:** whether 60 s is enough on a slow Windows runner for the relaxed rows; four more rows have tight absolute bounds with no Windows allowance and could flake: `tests/test-smart-approve-third-party-ask.sh:117` (<3 s), `tests/test-update-check.sh:80` (<2 s), `tests/test-budget-cap.sh:329` (<5 s), `tests/test-masked-grep-redos.sh:11` (5 s kill).
- **Unverified:** whether Readback has read the 4.5.1 heads-up or objects.
- **Unverified:** the permission-prompt datapoint on 4.5.0 (user's report that prompts appear despite autopilot full); needs the user to try in a new session.
- **Unverified:** P1: can Claude Code deliver a lone-surrogate escape to a Bash hook (`claude -p` probe); the notebook guard fail-open on a lone surrogate is a known bug, plan done.
- **Unverified:** #373 live probe (files inline in the pending doc); the user has not run it.
- **Unverified:** a 14-65 GB free-disk swing reported by a hook during this session; the scratchpad is 438 MB so it is not ours.

### Reproduce
- Windows CI per round: `gh workflow run ci.yml --ref <branch>`; per-row logs: `gh run download <id> -D <dir>` then `grep -rh FAIL <dir> | sed 's/\x1b\[[0-9;]*m//g'`.
- Full suite from a copy: `git archive <sha> | tar -x -C <dir>/c; (cd <dir>/c; git init -q .; git add -A; git commit -qm snap); cd <dir>/c; bash tests/run.sh > ../suite.log; echo rc=$?`; failing rows: the `sc-suite-failure-*` path printed at the end of the log. Rerun failing files alone (`bash tests/<file>.sh`) before blaming a change.
- Claim-gate end-to-end probe harness (scratchpad, may be cleared): `.../scratchpad/rv3/probe/e2e.py`, `rv5/probe/h.py` (transcript = Edit src/a.py, Bash call + output + is_error, reply `Done.`, readback mode, gates `ruff check` and `pytest`).
- Selfmod verdict probes (scratchpad, may be cleared): `.../scratchpad/v.sh`, `perf.sh`, `leak.sh`.
- Promote: `cd <scratchpad>/rel/repo && bash tools/release.sh promote 4.5.1 --yes`.

### 4.5.2 queue (none started)
1. Claim-gate follow-up (T2: Opus plan first, linear single-pass design): trailing `;` after a mask, `|| true && echo ok`/`&& :`/`&& ls`, backslash-newline after the operator, operators inside `$(...)`/backticks, `exit $?` directly after the gate, work budget with `break`. Replay real transcripts.
2. Notebook guard (T2): size check BEFORE any jq in `hooks/notebook-exec-guard.sh` (Windows 128 KB cell can outrun the 15 s hook timeout; present since 4.5.0), lone-surrogate replacement, cap exits 3, non-zero detector exit gives a keep ask "NOT checked"; replay 49 NotebookEdit transcripts with `tools/guard-replay.py` before any `|block`.
3. Covers-path alignment (T1): write both `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/readback-covers/<sid [A-Za-z0-9_-]>` and the legacy path, empty both in `tools/sc-toggle.sh`; tell Readback BEFORE it ships.
4. `bash-test-write-guard` (T2, release 2; Readback keeps its off-switch guard and stands down on that exact name).
5. Docs-figures follow-up (T0, user-approved); load-aware margins for the four timing rows above; dead tests-badge cleanup (`tools/release.sh:224`, `tests/run.sh:237`); selfmod detect-tamper checksum (needs Readback).
