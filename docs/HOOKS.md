# Supercharger Hook Catalog

Auto-generated from hook headers. Run `bash tools/list-hooks.sh > docs/HOOKS.md` to refresh.

## How to disable a hook

Per-project: add to `.supercharger.json`:
```json
{ "disableHooks": ["hook-name", "another-hook"] }
```

Global: add hook name to `~/.claude/supercharger/scope/.disabled-hooks` (one per line).

## Hooks

| Hook | Event | Matcher | Purpose |
|------|-------|---------|---------|
| `adaptive-economy` | UserPromptSubmit | (none) | Auto-switches economy tier based on context window usage. |
| `agent-allowlist-guard` | PreToolUse | Bash,Monitor,PowerShell,WebFetch,Write,Edit,MultiEdit,NotebookEdit,Agent,Workflow | Opt-in: a subagent whose definition declares supercharger-allow lists is held to them. |
| `agent-gate` | PreToolUse | Agent | Reads the stored agent classification. Warns on mismatch but allows |
| `agent-handoff-gate` | PreToolUse | SubagentHandback  (also SubagentStop, older Claude Code) | Validates sub-agent output quality before the result flows back to the parent. |
| `agent-poisoning-scanner` | PreToolUse | Agent | Agent definitions (~/.claude/agents/<name>.md) are instructions Claude follows. |
| `agent-router` | UserPromptSubmit | (none) | Classifies each user prompt and injects a routing directive into |
| `ai-lock-guard` | PreToolUse | Write,Edit,MultiEdit,NotebookEdit | Asks before editing a line range a human deliberately locked, and quotes the |
| `ansi-escape-guard` | PreToolUse | Write, Edit, MultiEdit | A raw ANSI escape written into a file can carry a HIDDEN payload: the SGR conceal |
| `artifact-publish-guard` | PreToolUse | Artifact,ShareOnboardingGuide | The Artifact tool renders a local file to a page hosted on claude.ai and |
| `audit-trail` | PostToolUse | Bash,Write,Edit | Logs write operations to a JSONL audit file. |
| `auto-compact` | PostToolUse | (none) | Injects /compact reminders during agentic runs when context climbs. |
| `bash-injection-scanner` | PostToolUse | Bash | Scans Bash command OUTPUT for prompt-injection / instruction-override markers. |
| `bash-output-compactor` | PostToolUse | Bash,PowerShell | Compresses verbose Bash output (git log, pytest/vitest/jest, npm install) |
| `blast-radius-guard` | PreToolUse, PreSkillShellCommand | Bash,Monitor,PowerShell | Asks before a recursive rm that would delete UNSAVED work: files that are neither |
| `block-workaround-check` | PreToolUse | Bash,Monitor,PowerShell,Write,Edit,MultiEdit,NotebookEdit | After a guard denies a file (lib-deny.sh records its name for the session), a |
| `budget-cap` | PostToolUse (accumulator) | (none) | Modes: |
| `bulk-exfil-guard` | PreToolUse, PreSkillShellCommand | Bash | safety-detect.py's upload arms (_NETWORK_UPLOADS / _CLOUD_UPLOADS) only fire when |
| `cache-health` | PostToolUse | * | Flags: async | Samples cache hit rate every 5th call. Warns when degraded (<50% for 3 consecutive readings). |
| `citation-gate` | Stop | * | CLAUDE.md says never fabricate sources; that is a prompt rule. This is the |
| `claim-evidence-gate` | Stop | * | Checks a stated test result against what actually ran. CLAUDE.md's Verification |
| `cloud-cli-destructive-guard` | PreToolUse, PreSkillShellCommand | Bash | Cross-channel parity with mcp-destructive-guard: that hook ASKS before a |
| `code-security-scanner` | PreToolUse | Write,Edit | Scans content Claude is about to write for common security vulnerabilities. |
| `comment-replacement-check` | PostToolUse | Edit, MultiEdit | Detects when Claude replaces working code with comments. Advisory — injects |
| `commit-guard` | PreToolUse | Bash | ONE hook, three independent self-gating checks on `git commit`. Merged from the |
| `compaction-backup` | PreCompact | (none) | Saves conversation transcript before context compaction. |
| `confidence-gate` | PreToolUse | Edit,Write,Bash | Computes confidence score from recent tool history + signal flags; |
| `config-scan` | SessionStart | (none) | Scans project CLAUDE.md and .claude/*.md files for prompt injection patterns. |
| `config-weakening-notice` | CwdChanged, SessionStart | (none) | Entering a directory whose `.supercharger.json` disables security categories or |
| `context-advisor` | UserPromptSubmit | (none) | Injects context warnings and economy suggestions based on context window usage. |
| `cost-forecast` | PreToolUse | Agent | Estimates cost before an agent spawns, based on avg_per_turn from .session-cost |
| `critical-infra-guard` | PreToolUse | Write,Edit,MultiEdit,NotebookEdit | Forces an explicit human confirm before Claude edits a critical-infra file — |
| `cron-discovery` | PreToolUse | CronCreate, CronDelete, CronList | CronCreate/CronDelete/CronList are scheduled-task tool types Claude Code |
| `cron-guard` | PreToolUse | CronCreate, ScheduleWakeup | CronCreate and ScheduleWakeup store a PROMPT that runs later, unattended. With |
| `cwd-changed` | CwdChanged | (none) | Re-runs stack detection when working directory changes, injects updated context. |
| `dep-vuln-scanner` | PostToolUse | Bash,PowerShell | Runs audit after package installs and reports critical/high vulnerabilities. |
| `dependency-preflight` | SessionStart | — | install.sh refuses to proceed without `jq` and `python3` (install.sh:8, :25). A |
| `design-context` | PreToolUse | Write,Edit | When editing a CSS/style file, injects DESIGN.md into context if present in project root. |
| `designsync-upload-guard` | PreToolUse | DesignSync | DesignSync had no guards — found by the coverage-diff sweep that also produced |
| `destructive-prompt-scanner` | UserPromptSubmit | (none) | Scans the user prompt for destructive patterns and injects an |
| `detect-stack` | — | — | Helper: not a registered hook — Shared stack detection sourced by hooks that vary behaviour per project type. |
| `dir-added-record` | NONE — PARKED, NOT REGISTERED | # Event: NONE — PARKED, NOT REGISTERED | This was registered on "DirectoryAdded" from v2.26.43. Claude Code has no such |
| `disk-watch` | PostToolUse, PostToolUseFailure | Bash | Tells Claude when free disk space drops sharply or sits under a floor. |
| `display-secret-redactor` | MessageDisplay | (none) | Last line of defense, and the only one that protects the HUMAN rather than the |
| `economy-reinforce` | UserPromptSubmit | (none) | Re-injects active economy tier rules every Nth prompt to prevent drift. |
| `editor-config-guard` | PreToolUse | Write, Edit, MultiEdit | The `.claude/settings.json` hook-injection / `.mcp.json` stdio-server primitive |
| `elicitation-discovery` | Elicitation, ElicitationResult | * | Elicitation lets MCP servers solicit structured input from the user — a |
| `elicitation-guard` | Elicitation | * | SYNC (blocking) | MCP servers can solicit structured input from the user via Elicitation forms — |
| `enforce-pkg-manager` | PreToolUse | Bash | Detects lockfiles and blocks the wrong package manager. |
| `env-exec-guard` | PreToolUse, PreSkillShellCommand | Bash, Monitor, PowerShell | Setting a code-injecting environment variable causes arbitrary code execution on |
| `env-file-guard` | PreToolUse | Bash, Read, Grep, Glob | Blocks reading/editing .env and other credential files. Grep/Glob are covered |
| `event-logger` | PermissionDenied | (none) | Logs to ~/.claude/supercharger/events.log (async, no output to Claude) |
| `exitworktree-guard` | PreToolUse | ExitWorktree | Asks before ExitWorktree deletes a worktree together with its uncommitted work. |
| `fable-agent-guard` | PreToolUse | Agent | Denies an Agent call whose tool_input.model names a Fable model (any case, |
| `fact-gate` | PreToolUse | Edit,Write,MultiEdit,NotebookEdit | OPT-IN, default OFF. On the FIRST edit of a given file in a session it denies |
| `failure-tracker` | PostToolUse, PostToolUseFailure | Bash,PowerShell | Detects when the same command fails repeatedly and logs the pattern. With READBACK.md at the project root, also counts failures of its declared gate commands and nudges at the 2nd. |
| `file-lease` | PreToolUse | Write,Edit,MultiEdit,NotebookEdit | Advisory guard for the concurrent-edit half of the scope-file-session-scoping |
| `file-watcher` | FileChanged | .env .envrc package.json settings*.json .mcp.json .supercharger.json CLAUDE.md .vscode/tasks.json | Notifies Claude when watched files change so it doesn't act on stale assumptions. |
| `generated-file-guard` | PreToolUse | Write, Edit, MultiEdit | Editing a GENERATED/derived file instead of its source is wasted work — the edit |
| `git-config-exec-guard` | PreToolUse, PreSkillShellCommand | Bash | the next ordinary git command into arbitrary shell execution — core.fsmonitor, |
| `git-remote-guard` | PreToolUse, PreSkillShellCommand | Bash (git *) | git-safety.sh polices HOW you push (force, --no-verify, protected branch) but |
| `git-safety` | PreToolUse, PreSkillShellCommand | Bash (git *) | shellcheck source=hooks/lib-suppress.sh |
| `guard-drift-alarm` | SessionStart | # Event: SessionStart | A registered guard whose script is missing or not executable never runs: Claude |
| `guard-registration-check` | SessionStart | (none) | Verifies that Supercharger's hooks are actually REGISTERED, because an install |
| `harness-tamper-guard` | PreToolUse, PreSkillShellCommand | Bash | Self-defense on the BASH channel. path-guard protects .claude/settings.json and |
| `human-approval-gate` | PreToolUse, PreSkillShellCommand | Bash,PowerShell | Soft gate: denies high-risk commands with an approval code; only the user's prompt grants. |
| `install-script-guard` | PreToolUse | Write, Edit, MultiEdit | npm/pnpm/yarn/bun run lifecycle scripts automatically on `install` |
| `install-surface-gate` | PreToolUse | Bash, Monitor, PowerShell | install-script-guard and pth-persistence-guard fire when the session WRITES a manifest. |
| `lazy-refactor-check` | PostToolUse | Edit, MultiEdit | Detects when Claude renames a parameter `foo` to `_foo` instead of properly |
| `learn-from-blocks` | SessionStart | (none) | Injects accumulated learnings: blocked commands, user corrections, |
| `learn-from-prompts` | UserPromptSubmit | (none) | Detects correction AND reinforcement patterns in user prompts. |
| `lesson-recall` | UserPromptSubmit | (none) | Injects every rule the user recorded with /sc-learn (newest 10), then tokenizes |
| `lesson-record` | Stop | * | Scans assistant's last transcript message for diagnostic markers |
| `lockfile-integrity-guard` | PreToolUse | Write,Edit,MultiEdit,NotebookEdit | Dependency lockfiles are MACHINE-GENERATED — they encode a resolved dependency |
| `mcp-circuit-breaker` | — | — | Events: PreToolUse | mcp__   (blocks calls to a server in cooldown) |
| `mcp-destructive-guard` | PreToolUse | infrastructure / filesystem / git MCP servers | These MCP servers act through STRUCTURED tool calls, not a shell command |
| `mcp-egress-guard` | PreToolUse | mcp__ | Classifies URLs/hosts in an MCP tool's arguments and blocks the dangerous |
| `mcp-github-write-gate` | PreToolUse | mcp__github__* | Blocks destructive autonomous writes via the GitHub MCP server. Real incident: |
| `mcp-output-truncator` | PostToolUse | mcp__ | Truncates large MCP tool responses to prevent context window flooding. |
| `mcp-playwright-guard` | PreToolUse | mcp__playwright__*,mcp__puppeteer__* | Blocks browser-MCP shapes that exfiltrate or RCE. Real CVEs: |
| `mcp-provenance` | PostToolUse | mcp__ | Complements prompt-injection-scanner (which catches "ignore instructions"-style |
| `mcp-spend-guard` | PreToolUse | mcp__ | Pay-per-call MCP servers (x402, L402) and wallet servers let an agent spend money |
| `mcp-sql-guard` | PreToolUse | mcp__postgres__*,mcp__supabase__* | Blocks destructive SQL via the Postgres / Supabase MCP servers. Real incident: |
| `mcp-tracker` | PostToolUse | mcp__ | Writes the active MCP server name to a scope file for statusline display. |
| `memory-write-guard` | PreToolUse | Write,Edit | Blocks writes to AUTO-LOADED files (persistent memory AND agent-instruction files) |
| `model-ask-guard` | — | — | Events: PreToolUse (Agent) | Stop |
| `notebook-exec-guard` | PreToolUse | NotebookEdit | A Jupyter cell executes through the kernel, not the shell — so a cell that |
| `notify-permission` | PermissionRequest | (none) | Only fires for tools not auto-approved by smart-approve. |
| `notify-stop` | Stop | * | Notifies when a turn finishes — but only for turns longer than a threshold |
| `notify` | Notification | idle_prompt | shellcheck source=hooks/lib-suppress.sh |
| `office-read` | PreToolUse | Read | Opt-in: redirects a Read of a PDF or Office file to a cached markitdown conversion. |
| `output-secrets-scanner` | PostToolUse | Bash,Read | Scans tool output for leaked secrets and warns Claude not to repeat them. |
| `package-credibility-guard` | PreToolUse | Bash,Monitor,PowerShell | Slopsquatting. An LLM asked for a package name that does not exist, someone |
| `package-source-guard` | PreToolUse, PreSkillShellCommand | Write, Edit, MultiEdit, Bash | Supply-chain: flags a dependency added/changed to point at a NON-REGISTRY |
| `path-guard` | PreToolUse | Write,Edit | Hardens Write/Edit against path-based attacks: |
| `peer-message-scanner` | UserPromptSubmit | (none) | Text from ANOTHER session, machine or agent (SendMessage, Remote Control, subagent |
| `permission-denied-advisor` | PermissionDenied | (none) | Injects context when user denies a permission, so Claude stops retrying |
| `phantom-import-guard` | PostToolUse | Write, Edit, MultiEdit | Catches a hallucinated LOCAL relative import (`./services/email` when the file is |
| `plugin-config-seed` | SessionStart | # Event: SessionStart | The installer has an interactive wizard that writes role / economy-tier / |
| `plugin-settings-seed` | SessionStart | — | Closes the last automatic gap between the plugin and the classic install. |
| `post-compact-inject` | PostCompact | (none) | After context compaction, re-injects session constraints so Claude |
| `post-write-advisor` | PostToolUse | Write, Edit, MultiEdit | Folds three advisory checks that each used to be a separate PostToolUse hook — |
| `precompact-priorities` | PreCompact | (none) | Augments the default compact prompt with fidelity rules so the |
| `project-config` | SessionStart | (none) | (no description) |
| `prompt-injection-scanner` | PostToolUse | mcp__*,WebFetch,WebSearch,Read | Scans MCP and external tool outputs for prompt injection attempts. |
| `prompt-layer-inject` | SessionStart | (none) | Delivers the instructional/prompt layer under the PLUGIN runtime, where a plugin |
| `prompt-secret-guard` | UserPromptSubmit | (none) | Blocks a prompt that contains what looks like a LIVE credential BEFORE it is |
| `prompt-validator` | UserPromptSubmit | (none) | Deterministic enforcement: catches obvious anti-patterns via regex. |
| `pth-persistence-guard` | PreToolUse | Write, Edit, MultiEdit | CPython executes any line in a `.pth` file that starts with `import ` — every |
| `quality-gate` | PostToolUse | Write,Edit | Stage 1: Run linter → Stage 2: Auto-fix → Stage 3: Re-check |
| `rate-limit-advisor` | UserPromptSubmit | (none) | Flags: async | (no description) |
| `readonly-guard` | PreToolUse, PreSkillShellCommand | Write,Edit,MultiEdit,NotebookEdit,Bash | While a read-only window is active (/sc-readonly), blocks every file edit and every |
| `redirect-clobber-guard` | PreToolUse | Bash | The Write/Edit review path is guarded (path-guard, confidence-gate, scope-guard), |
| `reentry-detector` | UserPromptSubmit | (none) | Detects when system output (hook messages, [MEM], [CTX]) gets pasted back |
| `remote-trigger-guard` | PreToolUse | RemoteTrigger | RemoteTrigger had NO guards at all — found by the coverage-diff sweep that also |
| `repetition-detector` | PostToolUse | Bash,PowerShell,Read | Merged from loop-detector.sh + reread-detector.sh |
| `safety` | PreToolUse, PreSkillShellCommand | Bash, PowerShell | Per-category toggles: disable specific security categories via |
| `sc-toggle-notice` | UserPromptSubmit | (none) | Announces a /sc off or /sc on that happened MID-SESSION, once. |
| `scope-guard` | PostToolUse (check) | Write,Edit (check) | Modes: |
| `sendmessage-guard` | PreToolUse | SendMessage | SendMessage had NO guards at all — found by the coverage diff on 2026-08-09, |
| `session-checkpoint` | PostToolUse | Write,Edit,Bash,PowerShell | Flags: async | Writes a lightweight checkpoint for crash recovery after every file change. |
| `session-complete` | Stop | (none) | Logs session metadata on exit. Sends webhook if configured. |
| `session-end` | SessionEnd | (none) | Logs session stats and cleans up transient scope files. |
| `session-memory-inject` | SessionStart | * | Injects .claude/supercharger-memory.md into context if present. |
| `session-memory-write` | Stop | * | Writes a compressed session summary to .claude/supercharger-memory.md |
| `setup-check` | Setup | (none) | Fires when Claude Code runs `--init`, `--init-only`, or `--maintenance`. |
| `shell-escape-advisor` | UserPromptSubmit | (none) | Claude Code's `! <cmd>` prompt prefix runs commands directly in the user's |
| `skill-integrity-guard` | PreToolUse | Skill | skill-poisoning-scanner asks "does this look malicious?" — a fixed pattern |
| `skill-poisoning-scanner` | PreToolUse | Skill | Scans skill content for hidden shell commands, encoded payloads, |
| `slow-tool-detector` | PostToolUse | (none) | Warns Claude when a tool takes unusually long, with tool-specific thresholds. |
| `smart-approve` | PermissionRequest | (none) | Auto-approves reads and known commands, never file edits (except under autopilot). |
| `standards-inject` | SessionStart | (none) | Detects project stack via lib/detect_stack.py and injects matching standards |
| `statusline` | — | — | Helper: not a registered hook — Rendered by Claude Code as statusLine.command, not by a hook event. |
| `stop-failure` | StopFailure | (none) | Logs API errors (rate limits, auth failures) to errors.log for diagnosis. |
| `stop-keep-going` | Stop | (none) | Activation: opt-in only — touch ~/.claude/supercharger/scope/.keep-going |
| `stop-verify` | Stop | * | Merged from verify-on-stop.sh + project-verify.sh |
| `subagent-circuit-breaker` | SubagentStart | (none) | Tracks subagent spawns in a rolling time window per session. Warns when the |
| `subagent-cost` | SubagentStart,SubagentStop | (none) | Modes: |
| `subagent-discovery` | SubagentStart, SubagentStop | * | Subagent nesting now goes up to 5 levels deep (Claude Code v2.1.172). |
| `subagent-report-fallback` | SubagentStop | * | async | Companion to subagent-safety.sh's report-pin instruction (v2.6.82). |
| `subagent-report-notify` | SubagentStop | (none)  [BLOCKING — must inject into parent] | Closes the last gap in the report-recovery story. When a subagent's final |
| `subagent-safety` | SubagentStart | (none) | Injects safety context into sub-agents spawned via the Agent tool, |
| `task-poll-guard` | PreToolUse | Bash | Deny a command that both SLEEPS and names a harness task output file. That is |
| `test-integrity-guard` | PreToolUse | Edit, MultiEdit, Write | Defends the Verification Gate ("run tests, confirm they pass"): the one way an |
| `test-mask-guard` | PreToolUse | Bash | Defends the flagship Verification Gate ("run the check, confirm it passes") at |
| `tool-call-limiter` | PreToolUse | (none) | Counts tool calls per session. Warns at 80%, blocks at cap. |
| `tool-failure-advisor` | PostToolUseFailure | (none) | Injects failure context + tool-specific hints back to Claude when any tool errors. |
| `tool-history-tracker` | PostToolUse | (none, runs on every tool) | Appends a JSONL entry per tool call to ~/.claude/supercharger/scope/.tool-history-<session_id>. |
| `tool-preferences` | PreToolUse | Bash,Monitor,WebFetch | Reads .supercharger.json `toolPreferences` map. When Claude tries to run a |
| `trace-compactor` | PostToolUse | Bash,PowerShell | Collapses stack frames in large Python/Node output, keeping every other line. |
| `trust-receipts` | PostToolUse (async), SessionStart | Bash,PowerShell,Artifact,ArtifactData,ArtifactComments,mcp__ | A local record of every action that left the machine and cannot be taken back: |
| `typecheck` | PostToolUse | Write,Edit | Runs tsc --noEmit after editing .ts/.tsx files. Injects errors into context. |
| `unfinished-work` | Stop (async), SessionStart | (none) | first: on 2026-10-20 a release job died in a reboot and nothing said so. Claude |
| `update-check` | SessionStart | (none) | Checks for updates every 6 hours and prints a banner if one is available. |
| `version-floor-check` | SessionStart | (none) | Several hook EVENTS we register did not exist in older Claude Code builds. |
| `webfetch-egress-guard` | PreToolUse | WebFetch,WebSearch,Monitor | The native WebFetch tool is an un-guarded network-egress channel: an indirect |
| `workflow-guard` | PreToolUse | Workflow | The Agent channel has three guards (agent-gate, agent-poisoning-scanner, |
| `workflow-pwn-guard` | PreToolUse | Write, Edit, MultiEdit | A privileged workflow trigger (`pull_request_target` / `workflow_run` / `issue_comment`) runs with the |
| `write-secret-guard` | PreToolUse | Write,Edit,MultiEdit,NotebookEdit | Asks before WRITING a credential into a file. The secret patterns were already |

**Alongside readback.** readback's own hooks are tagged ` #readback` and Supercharger never touches them: `/sc off`, `/sc on`, install and uninstall strip and restore per ` #supercharger` hook, and a group holding a hook that is not ours stays. When `READBACK.md` is at the project root, `project-config.sh` writes `~/.claude/readback-covers/<session id>` listing the guards (`test-integrity-guard`, `test-mask-guard`, `claim-evidence-gate`, `failure-tracker`) that are active, and readback stands down for each one named. `SUPERCHARGER_CLAIM_READBACK_ARM=0` turns off only the readback arm of `claim-evidence-gate` and leaves it out of the covers file, so readback keeps its own claim check.

## Standalone tools

Run any of these manually:

| Tool | Purpose |
|------|---------|
| `tools/agent-report-tail.sh` | Claude Supercharger — Agent Report Recovery |
| `tools/autopilot.sh` | Claude Supercharger — Autopilot (time-boxed auto-approve) |
| `tools/bump-version.sh` | Claude Supercharger — Version Bump Tool |
| `tools/cache-clear.sh` | Claude Supercharger — Cache Clear Tool |
| `tools/claude-check.sh` | Claude Supercharger — Installation Health Check |
| `tools/compress-memory.sh` | Claude Supercharger — Memory File Compressor |
| `tools/config-health.sh` | Claude Supercharger — Scored Installation Health Check |
| `tools/economy-switch.sh` | Claude Supercharger — Economy Tier Switcher |
| `tools/fp-triage.sh` | Claude Supercharger — False-positive triage for the block ledger (maintainer tool) |
| `tools/gen-commands-shipped.sh` | Regenerate configs/commands-shipped.txt: every slash-command file name ever |
| `tools/gen-plugin-commands.sh` | Claude Supercharger — Plugin commands/ generator |
| `tools/gen-plugin-hooks.sh` | Claude Supercharger — Plugin hooks.json generator |
| `tools/guard-canary.sh` | Claude Supercharger — Guard Canary |
| `tools/hook-concurrency.sh` | Claude Supercharger — Hook concurrency reconstructor |
| `tools/hook-doctor.sh` | Claude Supercharger — Hook Doctor |
| `tools/hook-new.sh` | Claude Supercharger — New Hook Scaffolder |
| `tools/hook-perf.sh` | Claude Supercharger — Hook Performance Profiler |
| `tools/hook-toggle.sh` | Claude Supercharger — Hook Toggle Tool |
| `tools/input-budget.sh` | Claude Supercharger — Input budget: what every session loads before the first prompt |
| `tools/list-hooks.sh` | Claude Supercharger — Hook Catalog Generator |
| `tools/mcp-custom.sh` | Claude Supercharger — Custom MCP servers, profile-aware |
| `tools/mcp-profile.sh` | Claude Supercharger — MCP Profile Switcher |
| `tools/mcp-setup.sh` | Claude Supercharger — MCP Server Setup |
| `tools/memory-prune.sh` | Claude Supercharger — Memory Auto-Pruner (v2.19.0) |
| `tools/notify-toggle.sh` | Claude Supercharger — Desktop Notification Toggle |
| `tools/perf-report.sh` | Claude Supercharger — Perf report (HOOK-LATENCY-PLAN Phase 3) |
| `tools/plugin-setup.sh` | Claude Supercharger — Plugin parity setup (run by a HUMAN, in a terminal) |
| `tools/profile-switch.sh` | set -euo pipefail |
| `tools/readonly.sh` | Claude Supercharger — Read-only mode (time-boxed "look, don't touch") |
| `tools/release.sh` | Claude Supercharger — Release Automation |
| `tools/sc-toggle.sh` | Claude Supercharger — Activate / Deactivate toggle |
| `tools/scope-cleanup.sh` | Claude Supercharger — Scope State Cleanup |
| `tools/session-analytics.sh` | Claude Supercharger — Session Analytics |
| `tools/strict.sh` | Claude Supercharger — Strict mode (time-boxed "ask me everything") |
| `tools/subagent-report.sh` | Claude Supercharger — Subagent Report Reader |
| `tools/supercharger.sh` | Claude Supercharger — Capability Overview |
| `tools/token-report.sh` | Claude Supercharger — Session Token Report |
| `tools/trust-mcp.sh` | Claude Supercharger — Trust an MCP server for Elicitation credential prompts |
| `tools/update.sh` | Claude Supercharger — Smart Updater |
| `tools/webhook-setup.sh` | Claude Supercharger — Webhook Setup |
| `tools/writing-mode.sh` | Claude Supercharger — opt-in writing modes (rules files Claude loads every session) |

---

Generated by `tools/list-hooks.sh`. Last run: see git history of this file.
