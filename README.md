# Claude Supercharger

Safety hooks for Claude Code that run **outside Claude's process** — before commands execute, outside the model's reach. The guards live in your shell, not in your prompt, so they cost no context while they pass; a block adds its short reason.

![Version](https://img.shields.io/badge/version-4.5.4-blue) ![License](https://img.shields.io/badge/license-MIT-green) ![Platform](https://img.shields.io/badge/platform-macOS%20%7C%20Linux%20%7C%20Windows-lightgrey) [![CI](https://github.com/smrafiz/claude-supercharger/actions/workflows/ci.yml/badge.svg)](https://github.com/smrafiz/claude-supercharger/actions/workflows/ci.yml) [![Tests](https://img.shields.io/endpoint?url=https://gist.githubusercontent.com/smrafiz/b57e04622039cbdf04f2a2ed338d36e7/raw/supercharger-tests.json)](https://github.com/smrafiz/claude-supercharger/actions/workflows/ci.yml)

![A real Claude Code session: Supercharger asks before an rm -rf that would lose uncommitted files, then blocks a force push to main](assets/demo/claude.gif)


## Highlights

- **Dangerous commands are stopped before they run.** `rm -rf`, force-push to main, `DROP TABLE`, `curl | bash`, a secret about to be committed or echoed: blocked before execution, by a process Claude can't argue with (pattern-based, best effort: see [what this does and doesn't guarantee](#what-this-does-and-doesnt-guarantee)).
- **Fewer prompts, not more.** Read-only tools auto-approve. `/sc-autopilot 2h` drops the yes/no permission prompts while every guard keeps running; add `full` to also approve the confirms Supercharger's own guards raise.
- **Long output stops eating your context.** Verbose test, build, install and log output is compacted before Claude reads it; every failing test is kept.
- **You know what a session costs.** Live cost on the statusline, a per-session budget cap, and warnings before you hit the 5-hour or weekly limit.
- **Claims get checked.** A turn that says "tests pass" right after a failing run is stopped, not handed to you.
- **Weakening a test asks you first.** Weakening an assertion, adding a skip or `.only` to make a test pass asks you first.
- **Lessons survive the session.** Root causes, decisions and corrections are saved and brought back next time, and put back after `/compact`.
- **Off in one command.** `/sc off` returns you to stock Claude Code; `/sc on` brings it back. Nothing is uninstalled.
- **Works with readback.** Its overlapping hooks stand down while Supercharger runs the matching guard.

Full list: [What you get](#what-you-get).

## Problems it solves

Taken from the most-upvoted reports on [anthropics/claude-code](https://github.com/anthropics/claude-code/issues); each link shows the live count.

| You've hit this | What Supercharger does |
|---|---|
| Usage limits gone in an hour or two ([#16157](https://github.com/anthropics/claude-code/issues/16157)) | Live 5-hour and weekly usage on the statusline, warnings at 90% and 95%, a per-session budget cap, and long tool output compacted before it costs tokens |
| CLAUDE.md rules ignored, especially after compaction ([#2544](https://github.com/anthropics/claude-code/issues/2544)) | The rules that matter are hooks, which Claude can't skip; session constraints are re-injected after `/compact` |
| `rm -rf` run without asking ([#6608](https://github.com/anthropics/claude-code/issues/6608)) | Blocked before it runs; the prompt says how many files, and how many have no undo |
| `git reset --hard` wiped uncommitted work ([#34327](https://github.com/anthropics/claude-code/issues/34327)) | Blocked or asked about before it runs |
| Tests rewritten until they pass ([#319](https://github.com/anthropics/claude-code/issues/319)) | Asks when an edit weakens or deletes assertions |
| "All tests pass" when they didn't ([#46940](https://github.com/anthropics/claude-code/issues/46940)) | Stops the turn when the claim contradicts the last test run; flags `pytest \|\| true` |
| Files overwritten, hours of work lost ([#32654](https://github.com/anthropics/claude-code/issues/32654)) | Asks before `cp`/`mv` clobbers a tracked file; blocks editing a file Claude hasn't read |

Full table: [docs/FAQ.md](docs/FAQ.md#problems-it-solves).

---

## Install

```bash
git clone https://github.com/smrafiz/claude-supercharger.git && cd claude-supercharger && ./install.sh
```

Don't want the repo lying around? This clones to a temp dir, installs, and cleans up:

```bash
bash -c 'TMP=$(mktemp -d) && git clone https://github.com/smrafiz/claude-supercharger.git "$TMP/cs" && "$TMP/cs/install.sh" && rm -rf "$TMP"'
```

Takes about 30 seconds. Your existing config is backed up first, and `./uninstall.sh` restores it exactly.

Prefer Claude Code's native plugin system? See [Install as a plugin](#install-as-a-plugin).

**Requirements:** Claude Code CLI · Bash 3.2+ (macOS, Linux, or Git Bash on Windows) · Python 3.7+ · `jq`

macOS notifier app and upgrading from 4.2 or earlier: see [docs/FAQ.md](docs/FAQ.md).

---

## Your first five minutes

Everything else is optional. These five are what you'll use day to day.

| Do this | What happens |
|---|---|
| Just work normally | Destructive commands (`rm -rf`, force-push to main, `curl \| bash`, credential leaks) are blocked before they run. Read-only tools auto-approve, so you're prompted less, not more. |
| **`/sc-autopilot 2h`** | Stops the yes/no permission prompts for two hours. The safety floor stays on. This is the single biggest speed win. |
| **`/sc-status`** | What's active right now — session cost, economy tier, disabled hooks, per-subagent spend. |
| **`/sc-why`** | Something got blocked and you don't know why? This explains the last hook firing and how to get past it. |
| **`/sc off`** | Flips you back to plain, stock Claude Code — every hook, the statusline, the prompt rules, and Supercharger's own MCP servers all stand down. Nothing is uninstalled; `/sc on` restores it. |

Two things worth setting once, per project, in a `.supercharger.json` at your repo root:

```json
{
  "economy": "lean",
  "budget": 5.00
}
```

`economy: lean` tells Claude to answer tersely — no preamble, no restating the request. For the largest cut in length, add `/output-style concise`: measured at a **45% median cut** with a tier already active ([method](configs/universal/economy.md#length)). `budget` caps what a single session can spend. Commit the file and your whole team gets the same behavior. [Full config reference →](docs/CONFIGURATION.md)

---

## Why hooks instead of prompt rules

Prompts are suggestions, and Claude is good at finding reasons to ignore suggestions.

Every Claude Code user has a version of the same story: you ask to fix a typo and Claude rewrites the component. You ask a quick question and get an essay. You come back to find files overwritten, commands run, work undone — with no warning.

The fix is to move enforcement somewhere the model can't reach.

```
You ──▶ Claude ──▶ Tool call ──▶ [Hook] ──▶ exit 0 or exit 2
                                    │
                                    └── Runs outside Claude's view
```

Supercharger has two layers, and they come with different guarantees:

- **Shell hooks run outside Claude's process, before commands execute.** Claude doesn't run them and can't be talked into skipping them; it does see a block's short reason. Exit code 2 means the command doesn't run.
- **Prompt rules in `CLAUDE.md` shape behavior** — roles, economy tier, agent routing. Claude follows these reliably, but not unconditionally.

|  | Prompt-only frameworks (`CLAUDE.md` rules) | `/permissions` (inside Claude) | Supercharger hooks (outside Claude) |
|---|---|---|---|
| Claude sees the rules | Yes | Yes | No |
| Can be argued with | Yes | Yes | No — exit code 2 is not a negotiation |
| Advisory or enforced | Advisory | Advisory | Enforced |
| **Cost in context tokens** | **the whole rule set, every prompt** | a few hundred | **0** for the guards |

Rules written as prompt text are re-read every session and shrink the window available for actual work. Supercharger's enforcement lives in the shell, so it costs nothing. The optional extras (economy hints, memory, advisories) add a few tokens per prompt.

### What this does and doesn't guarantee

- **The mechanism is not bypassable by the model.** A hook is a separate process. Claude cannot see it, disable it, or argue with its exit code. This is a hard guarantee.
- **The patterns are best-effort.** The guards match commands and file writes against known-dangerous shapes. `cmd-normalize.sh` unwraps common obfuscation, but string matching has limits — a determined adversary with shell access can construct evasions.

The threat model this is built for is a capable agent making mistakes, plus opportunistic prompt-injection from tool output. It raises the cost of both a great deal. It is not a sandbox, and it is not a defense against a targeted attacker who already controls your prompts. For that, layer real OS-level isolation underneath.

---

## What you get

### Runtime enforcement

- **Destructive commands** — `rm -rf /`, `DROP TABLE`, `curl | bash`, force-push to main, `git reset --hard`, disk wipes, fork bombs
- **Path and self-modification guard** — traversal, symlinks, `.git/hooks/`, `~/.ssh/`, and writes to its own config or settings
- **Secrets and credentials** — leak detection in Bash and Read output, staged-diff scan, outbound scan of MCP and `WebFetch` arguments
- **Cloud, persistence and exfiltration** — metadata SSRF, container escape, `sudoers`/cron persistence, reverse tunnels, DNS exfil
- **Supply chain and injection** — exec-capable git config, install-script exec, MCP and web prompt injection, rules and memory poisoning, elicitation phishing
- **Test integrity and confidence gate** — asks on skips, `.only` and weakened assertions; blocks edits when confidence is low
- **Fails closed** — a guard that crashes or times out blocks the call instead of letting it through; a command too large to scan in time asks and says it was not checked
- **Models and downloads** — denies a subagent on a Fable model, asks before a subagent or command uses a listed model, asks before running a file downloaded in an earlier call, denies reads of Discord and Telegram desktop tokens
- **Receipts and MCP audit** — `/sc-receipts` lists what left the machine (pushes, publishes, sends, uploads); `/sc-mcp-audit` checks MCP tool descriptions for hidden instructions and tools changed since you accepted them

### Cost & context control

- **Cost and budget** — live session cost, a per-session budget cap, pre-spawn forecast, 5-hour and weekly rate-limit warnings
- **Context savings** — verbose Bash output compacted before Claude reads it; cache-health warnings

### Memory across sessions

- **Lessons and decisions** — root causes and decisions are saved, recalled by topic, and preserved across `/compact`, with crash-resilient checkpoints

### Developer experience

- **DX guards** — merge-conflict markers, unparseable config, generated files, hallucinated imports, masked exit codes
- **Statusline, roles and economy tiers** — 8 roles, 3 economy tiers, 11 agents, desktop notifications, 30+ slash commands
- **Time-boxed modes** — `/sc-autopilot`, `/sc-readonly` and `/sc-strict`, with one rule: tighten beats loosen

Full list: [docs/FEATURES.md](docs/FEATURES.md)

---

## Install modes

| Mode | Hooks | Use when |
|--|--|--|
| **Safe** | 47 | Security blocks + smart auto-approve + audit trail. Minimal footprint. |
| **Full** | 168 | Everything: cost tracking, memory, learning loop, statusline, confidence gate. Recommended. |

```bash
./install.sh                                    # interactive
./install.sh --mode full --roles developer      # non-interactive (CI/scripts)
```

Install writes hooks/agents/commands/rules to `~/.claude/`, registers them in `~/.claude/settings.json`, and appends a managed block to `~/.claude/CLAUDE.md`. It also sets two `settings.json` keys — `env.ENABLE_PROMPT_CACHING_1H=1` and an `attribution` override. `./uninstall.sh` reverses all of it from the pre-install backup.


### Install as a plugin

Supercharger ships the **full** framework through Claude Code's native plugin system, with no install script to run:

```
/plugin marketplace add smrafiz/claude-supercharger
/plugin install supercharger@claude-supercharger
```

> **On Windows the plugin still needs Git Bash.** There is no install script to run,
> but every hook *is* a bash script. Claude Code picks Git Bash as its hook
> interpreter when it is installed and **falls back to PowerShell when it is not** —
> and under PowerShell none of these hooks run. The classic installer cannot hit this
> (it needs bash to execute at all); the plugin can, because nothing in the install
> path requires bash. Install Git for Windows first.

> **Pick one channel.** Don't run `install.sh` and the plugin at the same time — they'd double-fire hooks and split state across two directories. The plugin's setup detects a classic install and stands down rather than repointing your working statusline.

Channel differences, settings keys and latency: [docs/PLUGIN.md](docs/PLUGIN.md).

---

## Configure

Moved to [docs/CONFIGURATION.md](docs/CONFIGURATION.md#project-config).

```json
{
  "economy": "lean",
  "budget": 5.00,
  "profile": "fast"
}
```

Reference: [configuration](docs/CONFIGURATION.md) · [performance](docs/PERFORMANCE.md) · [commands](docs/COMMANDS.md) · [MCP profiles](docs/MCP.md)

## Speed & tokens

Moved to [docs/PERFORMANCE.md](docs/PERFORMANCE.md#speed--tokens).

## Statusline indicators

Moved to [docs/FEATURES.md](docs/FEATURES.md#statusline-indicators).

## Slash commands

Commands that change state or settings (`/sc`, the time-boxed modes, `/sc-update`, `/sc-pr`, `/sc-cleanup`…) run only when you type them: Claude can't invoke them on its own.

Moved to [docs/COMMANDS.md](docs/COMMANDS.md#slash-commands).

## MCP profiles

The default `light` profile loads only context7, about 300 tokens. Moved to [docs/MCP.md](docs/MCP.md#mcp-profiles).

## Tools

Moved to [docs/COMMANDS.md](docs/COMMANDS.md#tools).

---

## FAQ

**Will this break my existing Claude setup?**
No. The installer backs up everything before touching it. `./uninstall.sh` restores exactly what you had.

**A hook blocked something I actually need.**
Run `/sc-why` to see what fired and why. Then either `bash tools/hook-toggle.sh <hook-name> off`, or run the command directly in your terminal outside Claude.

**Can I temporarily switch back to plain Claude Code?**
Yes — `/sc off` deactivates Supercharger globally (a kill-switch every hook honors instantly: no guards, no injection, no statusline) and `/sc on` restores it. Nothing is uninstalled; the files stay dormant and a timestamped backup is written first. It also moves **Supercharger's own** MCP servers aside so they stop loading and stop costing you context — MCP servers you added yourself are left alone. Two caveats: hooks stop immediately, but the `CLAUDE.md` prompt rules and the MCP change take effect on your **next** session; and **while off, the security guards are off too** — you're on stock Claude with no safety net until you `/sc on`.

**How does this compare to SuperClaude, agent-os, or BMad?**
Those are markdown files Claude reads and chooses to follow, and every rule costs context tokens that compound over a session. Supercharger's enforcement is a separate process with an exit code — no context cost while a guard passes, and no way for the model to opt out. The prompt-based layer here (roles, economy tiers) works the same way theirs does; the hook layer is what's different. See [What this does and doesn't guarantee](#what-this-does-and-doesnt-guarantee) for the limits.

**How do I upgrade?**
`bash ~/.claude/supercharger/tools/update.sh`

**Does this send any data anywhere?**
No telemetry, no analytics, no API keys read, and Supercharger itself sends no user data. (The default `light` MCP profile installs context7, which sends documentation queries to its service.) The only network call is an optional version check (at most every 6 hours) (`update-check.sh`, Full mode) that fetches this project's public version string from GitHub and sends nothing but a static `User-Agent`. Disable with `SUPERCHARGER_NO_UPDATE_CHECK=1`, `--mode safe`, or `hook-toggle.sh update-check off`. `tools/update.sh` also contacts GitHub, but only when you run it. Optional webhook notifications (opt-in) POST to URLs you configure. Nothing else makes network calls.

**Windows?**
Use [WSL](https://learn.microsoft.com/en-us/windows/wsl/install) or **Git Bash** — Claude Code auto-selects Git Bash as its hook interpreter on Windows, so the hooks run as-is. Git Bash is a **requirement, not a preference**: Claude Code falls back to PowerShell when it is absent, and every hook here is a bash script, so all of them silently fail to run.

More questions, notifier fixes and Windows details: [docs/FAQ.md](docs/FAQ.md#faq).

---

## Scope of protection

Supercharger guards **agent-initiated** tool calls — anything the model invokes through Claude Code's tool channel passes through PreToolUse hooks first. Two flows fall outside that channel and cannot be enforced by exit-code blocking:

- **User `!` shell escapes** — Claude Code's `! <cmd>` prompt prefix runs commands directly in your shell, not through the Bash tool, so PreToolUse hooks never fire. `shell-escape-advisor.sh` scans `!` prompts for `rm -rf`, `curl|bash`, `git push --force`, and `git reset --hard` and warns — but the shell still executes the command. Treat `!` like a separate terminal: Supercharger does not see it.
- **Commands run in your terminal outside the Claude Code session** — by design. This is a Claude Code layer, not a shell-level guard.

If you need shell-level enforcement regardless of source, layer that separately (e.g. an `rm` function in `~/.zshrc`).

### Standards alignment

Supercharger maps to the [**OWASP Top 10 for Agentic Applications 2026**](https://genai.owasp.org/resource/owasp-top-10-for-agentic-applications-for-2026/):

- **Least-Agency** — every guardrail category is opt-out per project
- **Strong Observability** — blocks and decisions are logged to `scope/.blocked-commands` and `audit/`
- **Self-modification defense** — the `selfmod` category covers the Bash and Write/Edit channels
- **Sandbox-bypass detection** — `config-scan.sh` covers four documented CVEs at session start

Detail: [docs/FEATURES.md](docs/FEATURES.md#standards-alignment).

---

## Works with readback

Pairs with [readback](https://github.com/smrafiz/readback), a tiered plan/test/review loop for Claude Code. readback's overlapping hooks stand down while Supercharger runs the matching guard (Supercharger 4.5.0+). Supercharger also honours readback's covers file and hook-asks registry, and denies Bash writes and deletes in `~/.claude/readback-covers/` and `~/.claude/hook-asks/` (best effort).

---

## Going deeper

- [`docs/CONFIGURATION.md`](docs/CONFIGURATION.md) — project config, opt-outs, tuning, verify hook
- [`docs/PERFORMANCE.md`](docs/PERFORMANCE.md) — speed and token levers
- [`docs/FEATURES.md`](docs/FEATURES.md) — full feature list, statusline, standards alignment
- [`docs/COMMANDS.md`](docs/COMMANDS.md) — slash commands and bundled tools
- [`docs/MCP.md`](docs/MCP.md) — MCP profiles
- [`docs/PLUGIN.md`](docs/PLUGIN.md) — installing as a plugin
- [`docs/FAQ.md`](docs/FAQ.md) — problems it solves, FAQ, notifier app
- Every hook documented: [`docs/HOOKS.md`](docs/HOOKS.md) — event, matcher, purpose
- Hook authoring guide: [`docs/HOOK_AUTHORING.md`](docs/HOOK_AUTHORING.md)
- Roadmap: [`docs/ROADMAP.md`](docs/ROADMAP.md)
- Contributing: [`CONTRIBUTING.md`](CONTRIBUTING.md)
- Changelog: [`CHANGELOG.md`](CHANGELOG.md) · [archive](docs/CHANGELOG-archive.md)

---

## Credits

Built on patterns from [SuperClaude](https://github.com/SuperClaude-Org/SuperClaude_Framework), [agent-guardrails-template](https://github.com/TheArchitectit/agent-guardrails-template), [Trail of Bits claude-code-config](https://github.com/trailofbits/claude-code-config), [claude-code-quality-hook](https://github.com/dhofheinz/claude-code-quality-hook), [prompt-master](https://github.com/nidhinjs/prompt-master), [oh-my-claudecode](https://github.com/Yeachan-Heo/oh-my-claudecode), [get-shit-done](https://github.com/gsd-build/get-shit-done), [claude-code-system-prompts](https://github.com/Piebald-AI/claude-code-system-prompts), [claude-code-tips](https://github.com/ykdojo/claude-code-tips), and others.

Security-hardening attributions: see [NOTICE](NOTICE).


## License

MIT — see [LICENSE](LICENSE)
