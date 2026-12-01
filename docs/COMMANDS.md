[← Back to README](../README.md)

# Commands and tools

## Slash commands

Commands that change state or settings (`/sc`, the time-boxed modes, `/sc-update`, `/sc-pr`, `/sc-cleanup`…) run only when you type them: Claude can't invoke them on its own.

**Control & modes** — the everyday levers, several unique to Supercharger:

| Command | Purpose |
|--|--|
| `/sc-autopilot 2h` | Stop the yes/no permission prompts for a set time — the safety floor stays on. The single biggest speed win |
| `/sc-readonly 20m` | "Look, don't touch" — blocks all edits **and** mutating shell commands, allows reads / searches / planning |
| `/sc-strict 30m` | Confirm **every** call — auto-approves nothing. Overrides autopilot while active |
| `/sc off\|on\|status` | Flip to plain Claude Code and back — guards, statusline, prompt rules and Supercharger's MCP servers all stand down; no uninstall |
| `/sc-status` | What's active now — session cost, economy tier, disabled hooks, per-subagent spend |
| `/sc-profile [fast\|minimal]` | Show or switch the performance profile (skips analytics hooks to cut overhead) |
| `/sc-update` | Check for and apply Supercharger updates *(classic install; the plugin uses `/plugin update`)* |
| `/sc-mcp-audit [--accept] [--server NAME]` | Scan every MCP server's tool descriptions for hidden instructions (tool poisoning) and report tools whose description changed since you accepted it (rug pull). Hooks never see descriptions, so this is the only check on them |
| `/sc-notifier [install\|status\|remove]` | macOS: install, check or remove the optional notifier app (notifications as "Claude Supercharger" instead of Script Editor) |
| `/sc-doctor` | Diagnose the install — registration, deployed-code integrity, state permissions, update status. Ends with one pasteable line to send when asking for help |
| `/sc-health` | Check that the install is healthy and the core guards actually stop a known-bad call |
| `/sc-ste on\|off\|status` | Clear writing mode: Simplified Technical English, about 80% |

**Workflow:**

| Command | Purpose |
|--|--|
| `/sc-handoff [--deep] [context]` | Session resume brief → `.claude/handoff-<session>.md`, auto-loaded next session |
| `/sc-pr [description]` | Prepare and create a pull request |
| `/sc-scope [task]` | Pre-flight check — files to touch, risks, blast radius |
| `/sc-estimate [task]` | Time + complexity report. Halts before code starts |
| `/sc-interview [topic]` | Structured requirements gathering, one question at a time |
| `/sc-de-ai [is this slop?] <text\|file>` | Strip AI-slop patterns from a draft without flattening its voice, or flag them without rewriting |
| `/sc-multi-review [quick\|standard\|deep] [target]` | Parallel specialist reviewers, then a separate pass that tries to refute each finding |
| `/sc-security [scope]` | OWASP-anchored review with severity-ranked findings |
| `/sc-audit [scope]` | Consistency sweep across naming, patterns, docs, interfaces |
| `/sc-cleanup [scope]` | Dead code / unused-import removal with two-tier safety |
| `/sc-resolve-conflicts [context]` | Resolve an in-progress merge or rebase conflict, then verify it with the typecheck and tests |

**Reasoning & debugging:**

| Command | Purpose |
|--|--|
| `/sc-think [problem]` | Structured reasoning for ambiguous problems |
| `/sc-challenge [decision]` | Adversarial stress-test — assumptions, failure modes, strongest alternative |
| `/sc-stuck [symptom]` | Breaks debug loops with fresh hypotheses |
| `/sc-why [hook]` | Explain the most recent hook firing — what triggered, what was blocked, fix step |

**Insight, memory & housekeeping:**

| Command | Purpose |
|--|--|
| `/sc-learn <rule>` | Record an explicit project rule. Shown on every prompt in this project |
| `/sc-memory-prune` | Archive resolved memory entries so they stop loading into context |
| `/sc-perf [--slow]` | Hook timing report |
| `/sc-receipts` | List what left the machine: pushes, publishes, sends and uploads |
| `/sc-cache-stats` · `/sc-cache-clear` | Typecheck / quality-gate cache state, or clear the hash caches |
| `/sc-trust-mcp <server>` | Trust an MCP server to request credential-style fields (elicitation) and to receive credentials as tool arguments |
| `/sc-reflect` | Evidence-based retrospective; keeps only grounded, checkable lessons in `.claude/session-observations.md` |
| `/sc-devlog [entry]` | Append a decision to `DEV-LOG.md` |
| `/sc-design [brand]` | Generate `DESIGN.md` — tokens read from the project's theme, typography, components |
| `/sc-design-review [pages]` | Review UI: WCAG 2.2 AA with measured values, hierarchy, responsiveness (read-only) |
| `/supercharger` | List all slash commands |

## Tools

All in `~/.claude/supercharger/tools/` after install:

| Script | Purpose |
|--|--|
| `update.sh` | Self-update |
| `claude-check.sh` | Full diagnostic |
| `hook-toggle.sh` | Enable/disable individual hooks |
| `hook-new.sh` | Scaffold a custom hook |
| `hook-doctor.sh` | Diagnose broken hook installs |
| `economy-switch.sh` | Change economy tier permanently |
| `mcp-profile.sh` | Switch MCP profile |
| `token-report.sh` | Per-session token cost breakdown |
| `session-analytics.sh` | Daily cost rollup (`--days N`) |
| `hook-perf.sh` | Hook timing analysis |
