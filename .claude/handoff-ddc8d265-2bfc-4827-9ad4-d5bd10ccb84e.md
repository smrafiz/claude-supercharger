## Handoff — claude-supercharger — 2026-12-23 (session 5645504d, continuing ddc8d265's brief)

- PR1 verified on macOS: e2e 74/0, test-hooks 697/0, workloss 80/0, collapse fuzz 12/0 (all rc 0), shellcheck counts = master. Opus R1: no MUST/SHOULD; R2 skipped (no fix diff).
- Merged #439 `54f4a703` (macOS bound 10 s on the provenance 1.1 MB timing row; security half unchanged), #438 `0c74fb70` (PR1), #437 `6b148519`.
- R1 pre-existing finding: one more option-spelling gap passes git-safety on master and PR1 (reproduced). Details in the private memory note only.
- What failed: macOS runners not acquired 3 times (0 steps, cancelled after 15 min); reruns fixed it.
- Next: user decides 4.5.3; then PR2 (Opus plan first); E-HG1 read-only investigation; update this Mac's install.

## Handoff — claude-supercharger — 2026-12-21 18:20 (session ddc8d265, shutdown update)

### State at shutdown (verified 18:13–18:20)
- Master `1a761a73` (#436 merged). Master push CI 50771291570 rerun: ubuntu GREEN (E-HG1 passed), Windows green, macOS RED only on `tests/test-mcp-provenance-shapes.sh:86` timing (`secs=6`, bound 5 s; 4th failure today).
- E-HG1 (`tests/test-leading-trim-e2e.sh:67`) failed once on ubuntu (verdict pass, want deny), then passed. Root cause UNKNOWN. Investigate read-only (suspect shared state between parallel tests).
- Branch `fix/normalize-tab-abbrev` (from `1a761a73`): PR1 (item 3, R1/R2/R3/R7 of the Opus plan) UNCOMMITTED in the working tree, 6 files, +131/-16: cmd-normalize.sh, git-safety.sh, test-git-safety-collapse-fuzz.sh, test-git-workloss-family.sh, test-hooks.sh, test-leading-trim-e2e.sh. Sonnet builder (af92335f0839dc41a) FINISHED, reported PARTIAL (claims UNVERIFIED by me): test-hooks 697/0, e2e 74/0, workloss 80/0, claude-skills 21/0, fail-closed 2/0; new rows fail on master (workloss 10, hooks 5, e2e 6); full suite (fuzz skipped) 10638/1, the 1 = G2SP timing under load avg 27-95; shellcheck counts equal master. NOT run: fuzz. Builder RISKs: new 131k rows sit near the 3000 ms floor; sed path is line-based (`\n--force=` not rewritten, segments split anyway, untested); bash 5/Windows not run. Full report: `~/.claude/supercharger/scope/subagent-reports/af92335f0839dc41a.md`.
- Opus plan text: `/private/tmp/claude-501/s/336519787901/scratchpad/plan-abbr/PLAN.md` (scratchpad, may be lost on reboot; the plan summary is in the transcript ddc8d265 jsonl).
- Docs PR #437 (`b1db13b0`) open: macOS red on the same `:86` timing row; everything else green. Not merged.
- 4.5.3 release HELD. Autopilot expired 17:31.

### Next, in order
1. Read the builder report; `git diff` review by me; run gates unpiped (e2e, test-hooks, workloss-family, fuzz ~40 min, shellcheck).
2. Opus R1 full diff → triage → R2 fix diff only. Then commit `--only`, show stat, push/PR on the user's word, Windows dispatch `gh workflow run ci.yml --ref fix/normalize-tab-abbrev`.
3. Small PR: relax the `:86` macOS timing bound. Then #437 rerun/merge.
4. E-HG1 read-only investigation (Sherlock).

### Done 2026-12-21
- Agent eval: old 49fec70e 16/1/1 $2.9865; new 952d284e 17/1/0 $3.3331. No regression.
- #435 `952d284e`, #436 `1a761a73` merged (squash, `--match-head-commit`). #437 opened.
- Opus T2 plan for item 3 → `.claude/PLAN-pr1-tab-abbrev.md`. PR1 built (uncommitted, see above).

### Decisions Made 2026-12-21 (user "go")
- Fuzz old-vs-new = space-normalised equality + never-weaker on raw input (raw equality was wrong: the fix changes verdicts by design).
- Item 3 defaults: convert TAB only; accept widened git-safety gate; remaining spelling gaps = PR2 (details private, see memory); harnesses use `timeout -k` (builder used a process-group `pgrun` helper instead — check in review).
- #436 merged with macOS `:86` failure judged a timing flake (local 3/3 pass; PR rerun green) and Windows proven on dispatch.

### What Failed 2026-12-21
- Opus planner in read-only mode could not write PLAN.md; saved from transcript.
- Builder edited via python-through-Bash (d6be28a1) without a block; brief now requires Edit/Write. PR1 builder hit one classifier deny on a python patch, redid with Edit.
- Local e2e on clean m1a76 tree under builder load: 62/6, 64/4, 65/3 (rows unidentified) — local timing results are worthless while a builder runs tests.

### Measurements 2026-12-21
- Cap `abc` on #436 pre-fix: 4096 tabs, default 0 s vs `abc` 10 s (git-safety). `cmd-normalize.sh:697` pre-PR1: `abc` echo 16k = 14 s, 131k > 40 s.
- Abbrev loop `:542-549` on master: `git commit -m x<N spaces>--no-ver` 0 s @4k, 4 s @8k, 23 s @16k, >40 s @131k. PR1 prototype: 131072 TAB/SP ≈1 s (builder: ≈2 s on 131k).
- Plan differential, 700 cmds: master→PR1 9 pass→deny, 1 ask→deny, 54 pass→ask, 0 weaker; PR1+PR2 14/2/54, 0 weaker. 900 cmds 0 weaker; sed vs bash path 450 cmds 0 diff.
- Builder PR1 fail-on-master: workloss 70/10 of 80, hooks 692/5 of 697, e2e 68/6 of 74.
- `:86` macOS: secs=5, 5, 6, 6 across 4 runs vs bound <5.

### Rejected — do not rebuild (2026-12-21)
- Raw old==new fuzz equality (see Decisions).
- Reading `SUPERCHARGER_COLLAPSE_FORK_BYTES` raw: non-numeric/overflow makes `-gt` false → superlinear path (measured above).

### Dead ends 2026-12-21
- E-HG1 local repro: 3/3 PASS on clean tree; not reproducible on macOS bash 3.2.

### Open questions 2026-12-21
- E-HG1 one-off pass-instead-of-deny on ubuntu: UNVERIFIED cause (shared state between parallel test files? 377 ms, so not a timeout).
- G-CAP xtrace needle `== *\ \ *` on bash 5: unverified it ever matches (row asserts absence → could pass vacuously).
- `$.process.run` in a mod pane vs PreToolUse guards (GUI research): unknown.

### Reproduce 2026-12-21
- Verdict probe: `scratchpad/r1/v.sh <hooksdir> '<cmd>'` (ephemeral; spelling-gap table in memory `project-queue-git-safety-spelling-gaps.md`).
- Gates: `bash tests/test-leading-trim-e2e.sh; bash tests/test-hooks.sh; bash tests/test-git-workloss-family.sh; bash tests/test-git-safety-collapse-fuzz.sh` (fuzz rc is 0 on failure — read the counts).
- CI: `gh run view 50771291570 --json jobs`; Windows proof `gh workflow run ci.yml --ref fix/normalize-tab-abbrev`.

---- Earlier brief (2026-12-20) below ----


### Done
- **#431** (`49fec70e`) deep brief + KNOWN-ISSUES #10 AWS finding.
- **#432** (`091dea72`) git-safety whitespace collapse: one `tr -s ' \t\n\r\v\f' ' '` copy (`_gs_lc_rx`, `_gs_cmd_rx`) is the `=~` operand for the core.hookspath / include.path / `git config` hookspath / alias regexes, only when the segment is longer than `SUPERCHARGER_COLLAPSE_FORK_BYTES` (default 1024) AND carries `hookspath` or `.path=` (alias: `alias.`). `cmd-normalize.sh:627` gets `<<` + newline glob prefilters. New `tests/test-git-safety-collapse-fuzz.sh` (in `_HEAVY`); e2e rows G-RXLEN/-C/-T/-IP/-HP, G-NOFORK, G-HD, G-HP..G-CFGGET. Opus plan, R1 (MUST shallow-clone e2e + SHOULD fork cost), R2 (SHOULD gate-literal rows), R3 clean, R4 (user-waived, G-HD bash 5 needle) clean.
- **#433** (`e672ad8c`) agents: `<example>` blocks dropped (descriptions 12088 -> 3574 bytes, files 39123 -> 31066), role-matched rules, report caps, `maxTurns` (80; 120 code-helper/batch-editor; 40 explorer) + "report PARTIAL near the turn limit", `effort: low` explorer, Context7 tools for researcher/code-helper, planner `magenta` -> `purple`, code-helper asks one targeted question on ambiguity; token figure "about 880 tokens". T1 R1 (2 SHOULD fixed `eb75fedb`), R2 clean. `configs/commands-shipped.txt` regenerated (`396591c7`).
- Installed on this Mac (per-machine): `tools/update.sh --yes` rc 0 -> `091dea72`; `~/.claude/agents/*.md` byte-identical to repo; installed git-safety denies `git -c core.hooksPath=/x commit` (rc 2); `/sc-health` 100/100.
- Probe branch `probe/collapse-aws` pushed, used, deleted (remote + local).

### In Flight
- none. Open PRs: none. Master `091dea72`. Release 4.5.3 HELD (user).

### Decisions Made
- Collapse via one `tr -s` copy, gated on length + literal: pure-bash halving is quadratic (36.4 s at 16k), capping the operand is a bypass, a tokenizer is a rewrite, `tr -s '[:space:]'` differs GNU vs BSD.
- Agents PR merged on structural gates + routing check only; quality eval deferred (eval-agents.sh cannot score, see What Failed). User accepted.
- G-HD bash 5 fix past the T2 cap: user waived one narrow round.

### What Failed
- `tests/eval-agents.sh` scores 0/18 on old AND new: `--max-budget-usd 0.20` on an Opus default model exceeds budget even on "Say OK" ("Error: Exceeded USD budget (0.2)"); stderr discarded at `tests/eval-agents.sh:311-317`.
- First CI on #432/#433 red, both my misses: (1) G-HD needle only knew bash 3.2's xtrace `== *\<\<*`; bash 5 prints `== *<<*` (ubuntu + Windows); (2) edited `configs/commands/sc.md` without running `tools/gen-commands-shipped.sh` -> "stale manifest" (ubuntu `test-plugin-commands`, Windows `test-commands-migrate`).
- `/sc-handoff` cannot be invoked by the model (disable-model-invocation); user must type it.

### Blockers
- none.

### Worktrees
- none (main checkout only).

### Files Touched
- `hooks/git-safety.sh`, `hooks/cmd-normalize.sh`, `tests/test-leading-trim-e2e.sh`, `tests/test-git-safety-collapse-fuzz.sh`, `tests/run.sh` (#432).
- `configs/agents/*.md` (11), `tests/test-agents.sh`, `configs/commands/sc.md`, `configs/commands-shipped.txt`, `install.sh`, `tools/sc-toggle.sh`, `tests/test-sc-toggle.sh` (#433).
- `.claude/handoff.md`, this file (uncommitted, docs).

### Resume With
Read `.claude/handoff.md`. Next chunk is T2: glob-prefilter the remaining unanchored regexes in `hooks/git-safety.sh` (alias regex ~:229 on uncollapsed `$seg`, `--no-verify` ~:234/:235) and make G-HD's regex check content-based instead of pinned to line 627; Opus plan first. Standing rules: Opus plans and reviews T2, Sonnet builds, never Fable, no worktrees, push and merge only on my word, merge only on green with tested sha == PR head, Windows proof via gh workflow run ci.yml --ref <branch>, 4.5.3 release HELD, one step at a time, wait for "go".

### Start With
- `/sc-health` — confirms the installed `091dea72` hooks load in the new session; then check the agent list shows the short descriptions (no `<example>` blocks).

### Measurements
- Probe run 50593868538 (20 jobs, `probe/collapse-aws` at `4deb72a2`, `probe/g435.py`, 131072-space pad, C.utf8): AWS (5 jobs, `m8id.xlarge`) G435 262-269 ms, G524 254-261 ms; Azure (15) G435 255-667 ms, G524 246-656 ms. Every e2e row passed on all 20 except G-HD (needle).
- Probe run 50597361102 (bash 5, ubuntu): with `765a7a1c` G-HD PASS; xtrace of line 627 = `[[ <cmd> == *<<* ]]`, no `=~` line.
- Opus R2 mutation: removing `|| "$seg_lc" == *.path=*` made the include regex run on a 131189-char operand while e2e stayed 40/40 -> rows G-RXLEN-IP/HP added; with each gate half removed they fail on 131203 / 131198 chars.
- Opus R4: a copy with the 627 regex moved to line 628 (globs left on 627) passes G-HD vacuously (`_hd_rx` pinned to `^\++627:`).
- Fuzz (builder, `tests/test-git-safety-collapse-fuzz.sh`): C 20007 strings 0 mismatches, UTF-8 16125 / 0; e2e 2000 commands per locale 0 diffs; about 10 min on macOS at default counts.
- Agent routing check (`scratchpad/ag/delegation-check/`, 32 prompts, one `claude -p` on opus each): old 31/32 (MISS 28 writer->general, needed $1.50 cap), new 32/32 at $0.50.
- CI flake: macOS G2SP "slow:12294 ms, limit 5664 (old walk 3776)" on dispatch 50597691482 attempt 1; attempt 2 green, same sha; PR run green.

### Rejected — do not rebuild
- Pure-bash `${v//  / }` halving: 1.17 s at 4k, 3.5 s at 8k, 36.4 s at 16k (C).
- Capping the `=~` operand at 4096: bypass (`git` + pad + `-c core.hookspath=/dev/null commit` missed).
- Fuzz e2e reading `1b52e5d4` from git history: fails on CI's shallow clone (rc 128); replaced by collapse forced (`=0`) vs disabled (`=999999999`).

### Dead ends
- Running eval-agents.sh old vs new: invalid at the $0.20 cap (both 0/18), money spent for nothing.
- Local bash 5 for xtrace checks: none on this Mac (no brew bash, no docker); use a probe branch.

### Open questions
- Do agents actually emit PARTIAL at maxTurns? Unverified; needs a live run.
- Reviewer agent pinned to Opus vs rules' T1-on-Sonnet; read-only Bash for reviewer/debugger; reviewer's 0.8 confidence cut drops 70% MUSTs. Undecided, settle with a working eval.
- `normalize_cmd` collapses spaces only (`tr -s ' '`): TAB runs reach `$seg` rules at git-safety ~:226/:250/:271 on 131k operands; speed on glibc unverified.
- 880-token figure: by-chars estimate about 955; no test.

### Reproduce
- `bash tests/test-leading-trim-e2e.sh` (42 rows), `bash tests/test-git-safety-collapse-fuzz.sh` (9, ~10 min), `bash tests/test-agents.sh` (120).
- Mutation: copy `hooks/` to the scratchpad, edit, run with `SC_HOOKS_DIR=<copy>`.
- Probe workflow template: `git show b3117280:.github/workflows/probe-g435.yml` + `probe/g435.py` (push-triggered, 20-job matrix, DMI sys_vendor).

---

## Handoff — claude-supercharger — 2026-12-17 (session ddc8d265, deep, final)

### Done
- **#425** handoff, **#426** Windows CPU cap 4 -> 12 s (`tests/test-prompt-source-trim.sh:18`), **#427** reverse-shell mkfifo (Opus R1-R5, 0 MUST; 7 dropped detections restored; Windows-only 15 s ReDoS bound), **#428** compactors emit the Bash output object (`hooks/bash-output-compactor.sh`, `hooks/trace-compactor.sh`), **#429** git-safety glob prefilters (`hooks/git-safety.sh`, `tests/test-leading-trim-e2e.sh` rows G-PF, G-PF-LIT), **#430** carry file. All squash-merged on a green tested sha with `--match-head-commit`.
- Root cause of the ubuntu G435/G524 flake found and fixed (see Measurements). Installed on this Mac: `tools/update.sh --yes` rc 0, commit `1b52e5d4`, claude-check hooks 184/184, installed hooks contain the prefilter, `_TC_SUM` and the object shape (only the shebang differs, installer rewrite).
- Cleanup: remote `probe/g435-aws`, `probe/trim-10`, `probe/diag-415` deleted; 33 merged local branches deleted (each verified: PR merged with the same tip, or ancestor of master).

### In Flight
- none merged-pending. Open PRs: none (the docs PR for this brief is the only thing in progress, see Files Touched).
- Kept local, unmerged: `docs/handoff-2026-12-10` (1 ahead), `fix/guard-work-cap` (4 ahead). Their remote branches and about 30 remote branches of merged PRs still exist (the user authorized only the 3 probes).

### Decisions Made
- Do not loosen G435/G524 bounds: the rows catch a real fail-open (Opus advice, confirmed by the AWS probe).
- Ship the prefilter fix alone; hold R1's SHOULD (crafted-literal variant) and CONSIDERs for a separate T2 PR: each extra round on a guard has surfaced a new defect.
- Probe via a push-triggered throwaway workflow on a branch that is never merged and is deleted after.
- Merge #429 only after 3 green runs on the same sha (PR runs, Windows dispatch); macOS "cancelled with 0 steps" is rerun, not diagnosed.

### What Failed
- `probe` named commit message: a hook blocked a conventional-commit `probe:` prefix; reworded to `test: probe ...`.
- A carry-file rewrite tripped Supercharger's credential-read guard on wording; the user approved a retry with reworded text.
- I told the user I would push #428 "unless you say hold": violates "push only on my word". Corrected; now I always wait for the explicit word.
- Windows dispatch red on #428 was a test-harness artifact (CRLF inflated 127971 -> 132384 bytes past an emulated 131072 cap), not a hook bug.

### Blockers
- none.

### Worktrees
- none (main checkout only; `git worktree list` shows one entry).

### Files Touched
- `hooks/git-safety.sh` (+6/-3, #429), `tests/test-leading-trim-e2e.sh` (+17, #429).
- `.claude/handoff.md`, this file: carry file and brief. `docs/KNOWN-ISSUES.md` #10: AWS finding (docs PR in progress).
- Memory (outside repo): `aws-runner-slow-regex-utf8.md` and `bash-updatedtooloutput-object-shape.md` created; `project-state-2026-12-07.md`, `macos-runner-not-acquired.md`, `padded-path-guard-hang-facts.md`, `MEMORY.md` updated.

### Resume With
Read `.claude/handoff.md`. Standing rules: Opus plans and reviews T2, Sonnet builds, never Fable, no worktrees, push and merge only on my word, merge only on green with tested sha == PR head, Windows proof via `gh workflow run ci.yml --ref <branch>`, 4.5.3 HELD, one step at a time. Next: Opus T2 plan for whitespace-collapse hardening of git-safety and `cmd-normalize.sh:627`.

### Start With
- `/sc-health` first: confirms the freshly installed hooks load in the new session. Then watch for the error "does not match Bash's output shape" on a large Bash output (live acceptance of #428 is unconfirmed).

### Measurements
- G435 (`script -c` + 131072 spaces + quoted `git push --force`), C.utf8, AWS-hosted ubuntu (Intel Xeon 6975P-C, kernel 7.0.0-1018-aws, bash 5.3.9): 27194 ms before the fix; G524 18188 ms. Same payload in `C`: 261 ms. Azure (AMD EPYC 9V74): 1702 ms and 1312 ms. After #429 (run 50026529834, 20 jobs: 5 AWS, 15 Azure): AWS 260-264 ms and 255-260 ms; Azure 246-548 ms and 243-533 ms. Probe script `probe/g435.py` lived only on the deleted branch; trace showed 8.954 s, 8.959 s, 8.966 s after git-safety.sh lines 176, 180, 207 (pre-fix numbering).
- Before the fix, across 38 ubuntu "Test suite" jobs over 34 CI runs since 2026-12-10: 5 of 5 AWS jobs slow, 0 of 33 Azure (about 1 in 500k by chance). Failing job ids 49461414926, 49500272463, 49505430596, 49977158875, 49990868962.
- Mac bash 3.2, UTF-8: G435 2.18 s before, 0.33 s after (load 35-50, indicative). Linear: 0.53 s at 131k, 1.02 s at 262k, 1.93 s at 524k.
- R1 fuzz: 20000 strings, original vs prefilter, 0 mismatches in en_US.UTF-8 and C; 32 commands, 0 verdict diffs master vs branch.
- #428: Linux execve fails rc 126 for any single env/argv string over 131072 bytes (old `TC_INPUT`). Windows: python `print` writes CRLF.
- mkfifo #427 ReDoS: 4.4 MB about 4x the 1.1 MB time (linear); `scan_text` single-line many-hit still quadratic, 312 s at 4.4 MB.

### Rejected — do not rebuild
- Loosening or raising the G435/G524 timing bounds: would hide a real fail-open (the hook takes 27 s on AWS, past the 15 s hook timeout).
- Passing the compactor payload in an env var (`TC_INPUT`): rc 126 on Linux at 96k-131k outputs. Use a `mktemp` file plus jq on stdin.
- Bare-string `updatedToolOutput` for Bash: rejected by Claude Code, compaction never landed.
- Prefilter-only as the final answer: R1 shows three added literal words restore the slow path (SHOULD, pre-existing).

### Dead ends
- Runner image (same ubuntu-26.04 image 20261129.15 on AWS and Azure), slower machine (AWS finished the suite in 352-357 s vs Azure 346-586 s), load, cold first call, bound tightness: none explained it.
- Local reproduction on macOS bash 3.2: linear, cannot reproduce; only an AWS-class runner does.
- glibc mechanism (alignment-dependent memcpy vs regex engine n^2) is unproven; the fix does not depend on it.

### Open questions
- UNVERIFIED: does Claude Code accept the compactor Bash object live? Evidence: a new session after the 2026-12-17 install compacts a large Bash output without the shape error.
- UNVERIFIED: other regexes on the padded path (R1 flagged `cmd-normalize.sh:627`; lines 329, 331, 335, 426 are `^`-anchored, low risk). Evidence: re-run `probe/g435.py`-style trace on an AWS runner after the hardening.
- UNVERIFIED: PowerShell output shape for both compactors.

### Reproduce
- AWS slowness: create a throwaway branch with `on: push: branches: [<branch>]`, a 20-job `ubuntu-latest` matrix (`fail-fast: false`) printing `/sys/class/dmi/id/sys_vendor`, then a `bash -x` timestamped run of `hooks/git-safety.sh` on the G435 payload (see `tests/test-leading-trim-e2e.sh` rows G435/G524 for the payload). Delete the branch after.
- Gates: `bash tests/test-leading-trim-e2e.sh` (26 passed after #429); `gh workflow run ci.yml --ref <branch>` for Windows; `gh run rerun <id> --failed` for a macOS job cancelled with 0 steps.
- Scratchpad (per session, may be cleared): `/private/tmp/claude-501/s/336519787901/scratchpad/p435`, `p435b` (probe logs), `pf1` (R1 fuzz).

### Memory pass (this session, final)
- Created: `aws-runner-slow-regex-utf8`, `bash-updatedtooloutput-object-shape`. Updated: `project-state-2026-12-07` (rewritten to 2026-12-17), `macos-runner-not-acquired`, `padded-path-guard-hang-facts`, `MEMORY.md` (verified the files exist).
- Not saved: probe job ids and run numbers (CI keeps them), the R1 finding list (in KNOWN-ISSUES #10 and the carry file), the guard false positive on carry-file wording (already covered by [[probing-guards-blocks-the-prober]]).

---

## Earlier brief — 2026-12-15 (session ddc8d265, deep)

> **Superseded 2026-12-17:** the "In Flight" section below is history. #426, #427 (mkfifo, no MUST open; 7 dropped detections restored in R5) and #428 (compactor Bash output object) merged; master is `1ae779f3`. The carry file `.claude/handoff.md` holds the verified current state, the deferred SHOULDs and the open items. Lessons from the tail of this session: a Windows dispatch run can fail on a test-harness artifact (CRLF from the python fallback inflated a 128k row past an emulated 131072-byte cap), so diagnose with a throwaway `probe/` branch before changing the hook; and a cancelled macOS job with 0 steps run is "runner not acquired", so rerun it.

### Done
- **E3 #422** (`aaa5f3e9`): `prompt_is_harness` (hooks/lib-prompt-source.sh) uses `_sc_ps_ltrim_into`, a drift-tested copy of `_sc_ltrim_into` (cmd-normalize.sh). tests/test-prompt-source-trim.sh, 41 rows.
- **Provenance #423** (`f0fc4f6e`): `mcp-provenance-detect.py` and `mcp-output-truncator.sh` accept list/str `tool_response`. tests/test-mcp-provenance-shapes.sh, 29 rows.
- **#426** (`eaf0d318`): Windows CPU cap in test-prompt-source-trim 4 -> 12 s (T5 row flaked 4.47/4.71 s on master 839d0742's Windows aggregate). Dispatch run 49505430596 green on the PR head `27a30251` after a rerun of one ubuntu job.
- Handoff PR #424 merged; **#425 open** (branch docs/handoff-2026-12-15b; the local carry-file update `f1ac5d3c` is NOT pushed).
- Installed copy on this Mac at `f0fc4f6e` (update.sh --yes); list-payload replay rc 0 on installed hooks.
- Memory pass done (bottom).

### In Flight
- **`fix/reverse-shell-mkfifo` @ `2970f01c`, 3 commits over master, LOCAL ONLY (no push, no PR).** Reverse-shell regex needs a network/shell-pipe tool near `mkfifo` (lone mkfifo no longer CRITICAL). 79/79 on tests/test-reverse-shell-pattern.sh and 6 neighbour gates rc 0 (run by me, idle machine).
- **T2 cap (3 rounds) reached, 1 MUST open (Opus R3, reproduced by me):** `_quoted_in_review` (hooks/lib_poison_patterns.py ~L180-195) multi-line branch checks only first/last line and counts the verb inside the match, so a live curl|sh / env|curl / base64 -d|sh on a MIDDLE line, line-broken by CR or U+2028, is HIGH on the branch and CRITICAL on master (scratchpad/r3/probe_c.py V1-V4). Candidate fix (R3, verified in a scratch copy, 0 differences over 5,083 .md): `if m.re.pattern != _REVERSE_SHELL: return False` before the multi-line logic, plus a V1 test row. **User decides:** waive one narrow round (recommended) / re-plan / accept in writing.
- SHOULD S1 (deferred): a quoted `nc`...`mkfifo` match consumes the FIFO of a live payload (finditer is non-overlapping); fix direction = overlapping re-search plus a timing check.
- Undecided: restore the 8 pre-existing misses 54f760fa dropped: gawk /inet/tcp, python socket, `sh -il`, `| sudo sh`, `| exec sh`, `"$SHELL" -i`, busybox sh, fish.

### Decisions Made
- Window 200 -> 2000 (user: "push and continue" after my recommendation): kills the padding bypass; tempered form stays linear (0.57 s at 2.4 MB vs 71 s untempered).
- Quoting is per-token (both ends in a review code span on their own lines), not blanket "newline => not quoted": the blanket rule denied two benign review bullets (R2 MUST B).
- T5 Windows bound raised, not the test weakened: the quadratic old trim at 35.9 s still fails at 12 s.
- Merged #426 only after Windows, ubuntu and macOS were all green on the exact PR head; never acted on a subagent's word.

### What Failed
- Opus R1 (54f760fa): 2 MUST. R2 (c48caf69): 2 MUST (same-line variant; benign-doc FP from my own blanket rule). R3 (2970f01c): 1 MUST (both-ends rule is unsafe for greedy `.*` patterns). Each fix opened the next edge; in memory.
- Local parallel gates under load average 104-120: reverse-shell ReDoS rows 5.6-10.7 s, rc=5, and a loop timed out at 400 s. Alone: 73/73 rc 0.
- #426's first dispatch: ubuntu red on G435/G524 again (39062/26132 ms), macOS cancelled; a rerun of the failed jobs passed.
- `sleep 100` to wait: blocked by the harness (use run_in_background plus the notification).

### Blockers
- User ruling on the open MUST and on the 8 dropped detections.
- User's word to push `fix/reverse-shell-mkfifo`, push `f1ac5d3c` to #425, merge #425, close #418, delete the `probe/*` remotes.

### Worktrees
- none (main checkout only). Merged local branches uncleaned: fix/leading-trim-e3, fix/mcp-provenance-shapes, fix/prompt-source-trim-t5-windows, several docs/*.

### Files Touched
- Merged: hooks/lib-prompt-source.sh, tests/test-prompt-source-trim.sh, docs/KNOWN-ISSUES.md (#422); hooks/mcp-provenance-detect.py, hooks/mcp-output-truncator.sh, tests/test-mcp-provenance-shapes.sh (#423); tests/test-prompt-source-trim.sh (#426).
- Unmerged mkfifo branch: hooks/lib_poison_patterns.py, fallback literals in hooks/skill-poisoning-scanner.sh:124, agent-poisoning-scanner.sh:101, workflow-guard.sh:102, tests/test-reverse-shell-pattern.sh (79 rows).
- This handoff: .claude/handoff.md and this brief.

### Measurements
- Ubuntu G435/G524 (test-leading-trim-e2e, 128k pad, git-safety): 39304/26327, 39758/26389, 39062/26132 ms vs limits ~4-6 s; 4 failures with near-identical times; passed on reruns. Cause unproven.
- ReDoS (builder, idle): mkfifo-rep 2.4 MB 0.57 s, nc-rep 2.4 MB 0.80 s, sh-i-rep 4 MB 1.20 s; untempered variant 71 s at 2.4 MB. R2: 3 MB worst case 1.81 s, 4 MB 2.40 s, linear.
- scan_text, 1 MB single line, ('mkfifo nc ')*100000: master 37.9 s, c48caf69 48.9 s, 2970f01c 19.5 s; U+2028 variant 50.6 -> 0.88 s; 100k short lines about 0.85 s (R3, scratchpad/r3/timing.py). Above the 15 s hook timeout on master too.
- Corpus diff: 5,083 real .md files, master vs branch, 0 outcome differences (scratchpad/r3/corpus2.py).
- Windows T5: 4.47 s and 4.71 s vs cap 4; old trim 35.9 s.
- Load average during parallel gates: 103.89 / 119.54 / 116.19.

### Rejected — do not rebuild
- Blanket "match contains newline => never quoted": denied benign two-bullet review docs (S3: master HIGH, branch CRITICAL).
- Untempered `X[\s\S]{0,N}?Y` windows: 71 s at 2.4 MB.
- Both-ends-only quoting for ALL patterns: bypass for greedy curl|sh / env|curl / base64 via CR/U+2028 middle lines.
- Non-piped `curl -T -` / `--data-binary @-` sinks: no linear regex found (builder); only `| curl` and `| wget` are sinks.

### Dead ends
- The Reply-session Docs hook errors: I cannot see that session; replaying the installed hooks (rc 0) is all I verified.
- G435/G524 caused by the new E3 test's CPU contention: disproved, they fail on a docs-only PR (#425).

### Open questions
- Why G435/G524 take a near-constant 39 s / 26 s on some ubuntu runs: UNVERIFIED; needs an Opus plan and a runner-side probe (git-safety timing on a 128k pad; locale/UTF-8 availability).
- Does the R3 MUST reproduce end to end through the hook scripts? Only checked in-process with scan_text: UNVERIFIED.
- New quoting code on Windows/glibc: not run.

### Reproduce
- R3 MUST: `cd /private/tmp/claude-501/s/336519787901/scratchpad/r3 && python3 -I probe_c.py` (V1-V4, master vs branch).
- R2 repros: `.../scratchpad/r2/probe.py` (S1 S2 S3 S9 S10 M1).
- Tests: `/bin/bash tests/test-reverse-shell-pattern.sh` (79 expected; run alone on an idle machine).
- Windows proof: `gh workflow run ci.yml --ref <branch>`, read the aggregate job; logs via `gh run download <id> -n windows-suite-log`.
- Master gate: `gh run list --workflow ci.yml --branch master`.

### Resume With
Read .claude/handoff.md. Wait for the user's ruling on the mkfifo MUST (recommend one narrow round: scope the multi-line quoting to _REVERSE_SHELL plus a V1 row, Opus R4 on the fix diff only), then Sonnet builds, run gates alone, push, `gh workflow run ci.yml --ref fix/reverse-shell-mkfifo`, PR, merge on the user's word.

### Start With
none. (/sc-why only if a guard fires unexpectedly.)

### Memory pass (this session, final)
Updated: windows-timing-rows-flake, load-flake-detector-budget, feedback-new-guard-bypass-checklist, project-input-size-failopen, project-state-2026-12-07 (rewritten; index line refreshed). Earlier today: windows-python-crlf-keys, regex-redos-beats-watchdog, release-and-pr-mechanics, measurement-fixture-defects, mcp-tool-response-shapes (new). Not saved: the session-id slip and the blocked `sleep` (cheap; recorded here).
