## Handoff — claude-supercharger — 2026-12-15 (session ddc8d265, deep, final)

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
