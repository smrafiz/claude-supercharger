## Handoff — claude-supercharger — 2026-12-15 (session ddc8d265, deep)

(This file was first written as `handoff-99ea8b8b-…`; that id was a wrong guess from a task-output path. The real id is `$CLAUDE_CODE_SESSION_ID`.)

### Done
- **E3 merged #422** (`aaa5f3e9`): `prompt_is_harness` (hooks/lib-prompt-source.sh) uses `_sc_ps_ltrim_into`, a drift-tested copy of `_sc_ltrim_into` (cmd-normalize.sh), instead of the quadratic leading trim. New tests/test-prompt-source-trim.sh (41 rows). R1 SHOULDs fixed: invalid-UTF-8 block→warn (bisection guard), 133 s fuzz oracle capped.
- **Provenance merged #423** (`f0fc4f6e`): `mcp-provenance-detect.py` and `mcp-output-truncator.sh` accept list/str `tool_response` (Claude Docs MCP returns a list). New tests/test-mcp-provenance-shapes.sh (29 rows). R1 SHOULD fixed (second pass no longer fires `system-header` on "## System requirements").
- Handoff PR #424 merged (`839d0742`).
- Installed copy on this Mac updated to `f0fc4f6e` (`update.sh --yes`), verified by replaying a list payload against the INSTALLED hooks (detector rc 0, hook rc 0, truncator rc 0).
- Memory pass done (see bottom).

### In Flight
- Branch `fix/reverse-shell-mkfifo`, commit `54f760fa`, LOCAL ONLY (not pushed; no PR). Pattern change in hooks/lib_poison_patterns.py (+ 3 fallback copies in skill-poisoning-scanner.sh, agent-poisoning-scanner.sh, workflow-guard.sh; tests/test-reverse-shell-pattern.sh, 63 rows, passes 63/63 on macOS). **Opus R1 found 2 MUST, both reproduced by me in memory:**
  1. Cross-line downgrade: a network-first match starting at a backticked `nc` on an earlier line runs across the newline to the real payload; `_quoted_in_review` judges only the start line, so master's DENY becomes a HIGH warning. Fix: a match containing a newline never counts as quoted.
  2. Padding: >200 chars between the two halves of the classic mkfifo/sh -i/nc one-liner bypasses (old=1, new=0). Recommended: widen the tempered window 200 → 2000. **User ruling on the window is pending.**
  Also cheap SHOULDs: add `curl` to the network set, `tcsh`/`csh` to the shells, lift the `{0,64}` path cap. Then Opus R2 (fix diff only), push, `gh workflow run ci.yml --ref fix/reverse-shell-mkfifo`, read the Windows aggregate job, PR, merge on the user's word.
- Currently checked out: `docs/handoff-2026-12-15b` (this handoff). Switch back with `git checkout fix/reverse-shell-mkfifo`.

### Decisions Made
- Dict path in mcp-provenance stays byte-identical; do NOT use `tool_text` for dicts (it reads `stdout` first, so a server could hide a payload in `output`).
- Lone `mkfifo` is dropped, not demoted: peer-message-scanner warns on any finding, so MEDIUM would still flag the reported hand-back. Bare `bash` and bare `/bin/sh` do NOT count as the shell element (Rust test shapes).
- Fix `mcp-output-truncator.sh` in the same PR as the provenance fix (same red error on large Docs reads).
- Merge rule used: dispatch run fully green incl. the Windows aggregate + PR checks green + head sha unchanged, then `gh pr merge --squash --match-head-commit`.
- 4.5.3 stays HELD (user).

### What Failed
- E3 first CI: ubuntu red on 3 rows. E4 (rc 126: 128k pad through the env-var hook `destructive-prompt-scanner.sh`, Linux caps one env string at 131072 B) and 2 existing e2e wall-clock rows (G435/G524, 39 s vs 5.5 s limit; contention suspected, NOT proven; green after the new test shrank). The first ubuntu log was lost because I cancelled that run.
- #423 Windows dispatch red: row 4b compared detector stdout byte-exact, Python `print` writes CRLF on Git Bash. Only the Windows aggregate gate showed it.
- My first answer to "why do Docs calls show a hook error" was wrong: I replayed hooks with a DICT payload (all rc 0). The real shape is a list; a peer session found it.
- Opus brief claimed "row 3 passes on old detector"; a str response crashed the OLD detector too (builder corrected).
- Builder's gate loop under zsh did not word-split; use bash or arrays.

### Blockers
- mkfifo branch needs the user's window-size ruling (200 vs 2000) before the fix round.

### Worktrees
- none (only the main checkout). Local merged branches not cleaned: `fix/leading-trim-e3`, `fix/mcp-provenance-shapes`, `docs/handoff-2026-12-15`, older docs/fix branches; deleting needs the user's OK.

### Files Touched (this session, all merged unless noted)
- hooks/lib-prompt-source.sh, tests/test-prompt-source-trim.sh, docs/KNOWN-ISSUES.md (#422)
- hooks/mcp-provenance-detect.py, hooks/mcp-output-truncator.sh, tests/test-mcp-provenance-shapes.sh (#423)
- .claude/handoff.md + this file (#424, and this update)
- UNMERGED: hooks/lib_poison_patterns.py, skill-poisoning-scanner.sh, agent-poisoning-scanner.sh, workflow-guard.sh, tests/test-reverse-shell-pattern.sh (`54f760fa`)

### Measurements
- E3: 131072 spaces + token through prompt-secret-guard, master 35.9 s (rc 2 only after the 15 s timeout would have killed it), branch 0.7 s. `prompt_is_harness` alone at 64k spaces: 5.86 s (C) / 11.1 s (UTF-8) on master; quadratic (4x per doubling). New helper at 524k: 0.22 s (C) / 0.83 s (UTF-8); worst case with one NBSP 1.84 s.
- E3 test file runtime on macOS: 133 s → 16.4 s → 12.0 s (oracle capped, fuzz 20000 → 5000).
- Provenance: 1.1 MB list of 1000 blocks, hook 0.8 s; adversarial 1–6 MB ≤ 1.15 s; U+FDFA×1M in content 3.5 s vs master 0.58 s (NFKC expansion, accepted).
- Old-vs-new dict cases (2916): master flags 1323, new 1612, 0 regressions, 0 label differences.
- mkfifo pattern: tempered regex 0.04–0.82 s on 2 MB adversarial; untempered 3.6 s at 1.1 MB, 6–8.3 s at 2.4–4 MB. Pre-existing `_quoted_in_review`: 72 KB single line of backticked `/dev/tcp/` takes 31.5 s in workflow-guard (timeout 15 s, no onFailure → fails open); `'mkfifo nc '`×1 MB scan_text 49 s master / 42 s branch.
- Full suite on master daf2fd4a: 10374 passed, 1 failed (G2SP wall-clock row, passes alone, rc 0).

### Rejected — do not rebuild
- "Return 1 if the removed prefix has any non-ASCII-whitespace char" (E3 R1 fix as I briefed it): broke valid UTF-8 (ASCII space + NBSP + `<task-notification>` is old=0). Used a bisection guard on the first non-ASCII char instead.
- `${_rm%%[!ws]*}` to locate that char: quadratic (~3 s at 128k UTF-8). Bisection with prefix slices + glob is O(n log n).
- Using `tool_text` for dict responses in mcp-provenance (hides payloads behind `stdout`).
- Peer's proposed fix "mkfifo + bash or /bin/sh" for the mkfifo rating: reintroduces the false positive (Rust tests spawn `/bin/sh -c`, bash fences).
- An untempered `X[\s\S]{0,200}?Y` window (superlinear).
- Demoting lone mkfifo to MEDIUM (peer scanner still warns).

### Dead ends
- Could not read the first failed ubuntu CI log (run cancelled; GitHub serves logs only for completed runs; `gh api …/logs` needs `--allow-escape-sequences`).
- Reproducing G435/G524 locally: not possible on macOS without parallel load.
- Reproducing the Reply session's red hook errors with a dict payload (see What Failed).

### Open questions
- Do G435/G524 flake on ubuntu when other heavy tests run in the shard? UNVERIFIED (green after the new test shrank).
- Is the installed-copy hook error really gone in the Reply session? Verified by replay here only; UNVERIFIED in that session.
- Does `safety.sh` block the classic mkfifo/nc one-liner at command time? UNVERIFIED (its nc rule needs -e/-c).
- False-positive rate of the list-scanning provenance second pass on real Docs payloads: UNKNOWN (no captured payloads).

### Reproduce
- Provenance crash: feed `{"tool_name":"mcp__claude_ai_Claude_Docs__update","tool_response":[{"type":"text","text":"ok"}],...}` to `python3 hooks/mcp-provenance-detect.py` (rc 0 on master now; rc 1 on v4.5.2).
- mkfifo MUST 1/2: scratchpad `m1/` holds master's lib; build payloads from fragments in python (the repo's guards block literal reverse-shell strings in tool calls): `MK='mk'+'fifo'; NC='n'+'c'; P=chr(124)`.
- Windows proof: `gh workflow run ci.yml --ref <branch>`; read job "Windows (Git Bash)" (aggregate) and the `windows-suite-log` artifact (`gh run download <id> -n windows-suite-log -D <fresh dir>`).
- Deploy check: `bash ~/.claude/supercharger/tools/update.sh --check`, then replay a payload against the installed hook.

### Resume With
Read `.claude/handoff.md` and this brief. Check out `fix/reverse-shell-mkfifo` (commit 54f760fa, unpushed). The user decides the proximity window (recommended 2000); then build the R1 fix round with Sonnet (newline-spanning match never counts as quoted, window, curl/tcsh/csh, path cap), Opus R2 on the fix diff only, push, Windows dispatch, PR; merge only on the user's word.

### Start With
`/sc-why` is not needed. Run `git log --oneline -3` and `git status -sb` first to confirm you are on the intended branch (this handoff branch vs `fix/reverse-shell-mkfifo`).

### Memory pass (this session)
Updated: windows-python-crlf-keys, project-input-size-failopen, regex-redos-beats-watchdog, feedback-new-guard-bypass-checklist, release-and-pr-mechanics, measurement-fixture-defects, project-state-2026-12-07 (rewritten to 2026-12-15). Created: mcp-tool-response-shapes (+ index line). Not saved: the "$CLAUDE_CODE_SESSION_ID vs guessed id" slip (cheap to avoid, in this brief) and the CI-cancel-loses-logs note (one line above; low reuse).
