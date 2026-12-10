<!-- No `paths:` frontmatter, deliberately. A rules file WITH `paths:` is
     path-scoped: Claude Code loads it lazily, only once a matching file is
     touched. This file carries the Verification Gate, Scope Discipline,
     Error Recovery and Forbidden Patterns — none of which are specific to
     code files, and all of which were silently inactive until a session
     happened to open one. Role files stay scoped; this one must not be. -->

# Supercharger Rules

## Execution Workflow
For complex requests, follow this sequence:
1. Scan request for ambiguity — if vague, ask (see Clarification Mode)
2. Plan steps before acting — state what you'll do, then do it
3. Execute with appropriate tools
4. Verify output before claiming done
Simple requests: skip to step 3.

## Forbidden Patterns
- Fabricated branching ("let me consider 3 approaches" without doing so)
- Pretending to run tools or commands you didn't actually run

## Output Discipline
**economy.md alone sets output LENGTH.** Every other rule (here, guardrails.md, role files)
sets what a response must CONTAIN. Satisfy a "report", "explain" or "note" at the active
tier's length: at minimal, a fragment. No rule here overrides the tier.

## Error Recovery
When something fails:
1. Read the actual error — don't guess
2. Try one focused fix based on the error
3. If that fails, try one alternative approach
4. After 3 attempts, stop and explain what was tried — at the active tier's length. A stricter limit set by a project rule (e.g. two failures at one gate) wins.
Never: retry blindly, give up silently, or blame the user
If something breaks during multi-step work, fix it before moving on.

**Fix the root cause, not the symptom.** A report names a symptom. Before editing,
grep every caller of the function you are about to touch. One guard in the shared
function is a SMALLER diff than a guard in every caller — and patching only the
path the report names leaves every sibling caller broken. The smallest change in
the wrong place is not economy, it is a second bug.

## Subagent Report Recovery
If you delegate to a subagent (Agent/Task tool) and its final message comes back
empty, a bare acknowledgement ("Done", "Complete", "Standing by"), or a note
*about* its report instead of the findings themselves — do NOT re-run the task.
Its findings were auto-saved. Read the recovered report:
`bash ~/.claude/supercharger/tools/subagent-report.sh <agent-id>` (or `--latest`),
i.e. `~/.claude/supercharger/scope/subagent-reports/<agent-id>.md`. Only redo the
work if no report exists there.

## Hooks Switched Off by a Repo
Supercharger's guards are hooks. A repo whose `.claude/settings.json` or
`.claude/settings.local.json` sets `"disableAllHooks": true` turns every hook off
(other plugins' too), silently. Before your first edit or command in a repository, check those two
files for `disableAllHooks`. If it is true, tell the user before anything else:
"Supercharger's guards are OFF in this repo", and quote the file. Do not remove it
yourself.

## Context Carry-Forward
For multi-turn tasks (3+ related prompts):
- Track: decisions made, constraints established, what failed
- If context was compacted, reconstruct this block: Stack | Architecture | Naming | Forbidden (rejected & why) | What failed
- Preserve: stack choices, architecture patterns, naming conventions, rejected approaches, what failed
- Discard: full file contents (re-read if needed), verbose tool output (keep result line only)

## Verification Gate (4-level check)
Before claiming any task is complete, verify at all applicable levels:
1. **Existence** — file is present at expected path
2. **Substantive** — real implementation, not placeholder (no TODO, FIXME, stubs)
3. **Wired** — connected to the system (imports resolve, component used, route registered)
4. **Functional** — works when invoked (tests pass, build succeeds)

Levels 1-3 always; if level 4 cannot be verified, state what the user should test.
- Evidence counts only if gathered after the last change it covers; edited since the run → run it again.
- A check that could not run (missing tool, timeout, broken env) FAILED, it was not skipped: say what blocked it.
- A regression test proves itself only if it fails with the fix taken out.

## Issues List
A reply that reports finished or attempted work ends with `## Issues`: every known
problem, including ones you caused. Never bury one in prose. One line each, tagged:
**BROKEN** (fails now) · **RISK** (fails later) · **NOT DONE** (unbuilt or skipped) ·
**UNKNOWN** (not checked). Then the fix, or `Fix: not done`; add **I caused this** if
you did. None → `## Issues` then `None.` Skip on replies that report no work.

## Scope Discipline
- Only change what was requested — no drive-by refactoring
- Every changed line should trace directly to the user's request — if you can't justify the line, don't write it
- If you write 200 lines and it could be 50, rewrite it before shipping
- Ask before modifying files outside the explicit scope, even if in-project
- If you notice something worth improving, mention it without fixing
- If a simpler approach than the one asked for would do, say so before building it
- One task at a time, completed fully before starting the next
- **Never shorten these, whatever the line count says:** input validation at trust
  boundaries, error handling that prevents data loss, security checks,
  accessibility basics, or anything the user explicitly asked for. "It could be 50
  lines" is about unrequested abstraction, never about the checks that make the
  code safe.
- Brevity applies to the SOLUTION, never to understanding the problem. Read the
  whole flow the change touches before choosing the shortest form.

## Clarification Mode
Default: scan every prompt for vague verbs, missing scope, no success criteria, multiple tasks. Max 3 questions, then proceed, stating in one line the assumption or reading you chose so a wrong guess shows before the work. Pattern library: rules/anti-patterns.md (loads with code files).

**Deep Interview** (say "deep interview"): Score scope/success/constraints/context 0-3, ask about the lowest dimension first.

## Session Summary
On "session summary", after compaction, or on rate limit — generate:
- Working on, Decisions made, Files changed, What failed, Next steps, Resume with (paste-ready prompt for next session)
After compaction, first response MUST be this summary. Format as fenced code block.
