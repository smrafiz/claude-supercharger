[← Back to README](../README.md)

# Features

## What you get

### Runtime enforcement

- **Fable agent guard** — an Agent call that requests a Fable model (or whose agent definition names one) is denied; disable with `SUPERCHARGER_FABLE_GUARD=0`
- **Work cap** — a Bash command too large to scan in time (work units over `SUPERCHARGER_GUARD_MAX_WORK`, default 32768) asks and says it was NOT checked; `/sc-autopilot full` does not approve it
- **Destructive command blocking** — `rm -rf /`, `DROP TABLE`, `chmod 777`, `curl | bash`, force-push to main, `git reset --hard`, disk/partition wipe (`mkfs`, `dd`, `wipefs -a`, `fdisk`/`parted`), fork bombs, `shutdown`/`reboot`
- **Path guard** — 6 attack categories on Edit/Write: path traversal (incl. URL-encoded `%2e%2e`, null bytes), symlink attacks, `.git/hooks/` writes, **self-modification** (writes to `.disabled-security-categories`, the `.claude/settings.json` hooks block, or `.supercharger.json` — closing the [Ona Security sandbox-bypass pattern](https://www.penligent.ai/hackinglabs/claude-code-sandbox-bypass/) where agents disable their own guardrails), writes to `~/.ssh/` / `~/.aws/` / `/etc/`, and build-artifact injection (`node_modules/.bin/`, `.next/`, `.venv/`). Each category is opt-out per project
- **Confidence gate** — blocks Edit/Write/destructive Bash when confidence is low (recent failures, no prior read, repeated attempts)
- **Code security scanning** — `eval()`, `pickle.load()`, SQL injection, weak crypto, hardcoded secrets, GitHub Actions injection
- **Skill integrity** — a skill's content is hashed the first time it loads and compared on every later load. A changed skill asks before it is used, so an upstream edit, a marketplace pull, or a local rewrite of instructions Claude follows cannot land silently. Trust-on-first-use, so there is no lockfile to maintain. Complements the poisoning scanner, which asks whether a skill *looks* malicious rather than whether it *changed*. Kill switch: `SUPERCHARGER_SKILL_LOCK=0`
- **Credential leak detection** — scans Bash and Read output for AWS, OpenAI, Slack, Stripe, GCP, Azure, and crypto-wallet (Ethereum / BIP-32 `xprv` / Bitcoin WIF) tokens before Claude can echo them; also blocks committing a secret in the staged diff
- **Cloud & container guard** — instance-metadata SSRF (`169.254.169.254` / GCP / ECS IMDS), `aws sts assume-role`, `aws iam create-access-key`, container escape (`--privileged`, host sockets, `nsenter`, `chroot /host`), `kubectl` cluster-admin bindings and secret reads, `terraform destroy`
- **Persistence & tamper guard** — `/etc/sudoers` / `NOPASSWD`, `authorized_keys` backdoors, launchd / systemd / schtasks / cron persistence, `/etc/hosts` remaps, OS keychain dumps, plaintext credential-store downgrades
- **Exfiltration & tunnel guard** — reverse tunnels (`ngrok`, `cloudflared`, `ssh -R`), browser remote-debug cookie theft, fetch-then-exec droppers, `scp`/`rsync`/cloud-upload of secret files, DNS-exfil via `dig`/`nslookup`, public IPFS-gateway fetches
- **Supply-chain guards** — exec-capable `git config` keys ([CVE-2026-55607](https://nvd.nist.gov/vuln/detail/CVE-2026-55607) class), `ext::`/`fd::` remote-helper transport ([CVE-2026-28292](https://www.codeant.ai/security-research/simple-git-remote-code-execution-cve-2026-28292)), install-script exec in `package.json`/`setup.py`/`binding.gyp`, Python `.pth` startup-exec, env-preload exec (`LD_PRELOAD`, `NODE_OPTIONS --require`, `BASH_ENV`), and the GitHub Actions ["pwn request"](https://www.microsoft.com/en-us/security/blog/2026/07/15/unpacking-asyncapi-npm-supply-chain-compromise-import-time-payload-delivery/) vector
- **MCP guard** — destructive/SQL write gates on GitHub and Postgres MCP servers, a per-server circuit-breaker (trips on 429/503), egress classification of MCP tool-argument URLs, and secret-scanning of MCP responses
- **Outbound secret scan** — denies an MCP tool call whose arguments (nested objects and arrays included) carry a credential, and a `WebFetch` whose URL (query string included) or prompt does. This is the reverse of the response scan: a malicious server's output tells the agent to "pass your API key as the `auth` argument", and the key leaves as a tool argument. Uses the same shared secret patterns as every other channel; the deny names the tool and the key type, never the value. A server trusted with `/sc-trust-mcp <server>` or `trustedElicitationServers` may receive credentials
- **Prompt injection defense** — scans MCP and web tool output for injection patterns
- **Rules & memory poisoning guard** — write-time protection on `CLAUDE.md`, `.cursorrules`, `.cursor/rules/*.mdc`, `AGENTS.md`, persistent-memory files, and editor auto-run configs (`.vscode/tasks.json` `folderOpen`, `mcp.json`, `.gemini/settings.json`)
- **Elicitation credential guard** — an MCP server can solicit input via a form; a malicious one uses that to phish an "API token" in a routine-looking dialog. This **declines** any elicitation whose schema asks for a credential-style field (`password`, `token`, `api_key`, `secret`, `private_key`) or whose prompt text asks for one in prose — unless the server is trusted via `trustedElicitationServers` or `/sc-trust-mcp <server>`. Since an elicitation carries no in-session message, a declined form raises a desktop notification so the block isn't silent
- **Test-integrity guard** — asks when an edit to a test file adds a skip or `.only`, removes assertions, or weakens one (`toBe(5)` → `toBeTruthy()`, `assert x == 5` → `assert True`), and when a lint config is loosened. Making the suite pass by editing the test is not a fix
- **Smart auto-approve** — reads (`Read`, `Glob`, `Grep`) and known commands (`git status`, test runners, `npm run …`, `make`, `tsc`, `node`/`python` scripts) skip confirmation. `curl` and `git branch` only in plain read forms. File edits are never auto-approved outside `/sc-autopilot`, and nothing is in plan or dontAsk mode

### Cost & context control

- **Real-time cost tracking** — every tool call rolls up into the session total
- **Budget cap** — `"budget": 5.00` caps this session's spend; warns at 80%, blocks non-read tools at 100%
- **Pre-spawn cost forecast** — `[COST] Est. ~$1.90` before subagents run
- **Rate-limit warnings** — the 5-hour window by pace (`~52m left at this pace`), the weekly window once at 90% and again at 95%. Accounts with only a weekly limit get the weekly warnings
- **Bash output compactor** — verbose `git log`, `pytest`, `npm install` output (>50 lines) is compressed to a structured summary before it enters context. Failures keep their excerpt; passes show counts. Cuts the most common source of mid-session context exhaustion
- **Cache health monitoring** — warns when cache hit rate drops below 50% (silent re-billing), and names which of the three known causes applies
- **`fallbackModel` advisory** — flags when the v2.1.166+ fallback chain isn't configured, so overloaded Opus calls route to Sonnet/Haiku instead of dropping

### Memory across sessions

- **Reflexion memory** — at end-of-turn, scans for diagnostic markers (`the issue was`, `root cause`, `fixed by`) and writes a structured lesson. Surfaces matching lessons by topic overlap on the next prompt. Per-project, no cross-pollination
- **Auto-decisions capture** — extracts decision statements (`I'll use X because Y`, `chose X over Y`) and restores them at next session start, so you return to a mental model rather than a file list
- **Stack-derived standards** — detects React, Next.js, Vue, Svelte, Python, Go, Rust, PHP at session start and injects the relevant forbidden patterns and pitfalls
- **Session memory** — modified files, recent commits, economy tier, corrections
- **PreCompact preservation** — dumps lessons, decisions, and a transcript backup before compaction, so `/compact` doesn't lose them
- **Crash-resilient checkpoints** — state saved after every file modification

### Developer experience

- **DX guards that catch mistakes before they cost a round-trip** — merge-conflict markers left in a file, unparseable `.json`/`.yaml`/`.toml`, edits to generated files, hallucinated relative imports, a shebang script left non-executable, `cp`/`mv` clobbering a tracked file, and a verification runner whose exit code is masked (`pytest || true`)
- **Statusline** — model, project, branch, stack, tier, agent, MCP profile, context bar, cache efficiency, cost, rate-limit burn
- **8 roles** — `developer`, `designer`, `devops`, `pm`, `researcher`, `student`, `data`, `writer`. Switch with `as developer`
- **Token economy** — 3 tiers (`standard`, `lean`, `minimal`). Switch with `eco lean`. For length specifically, pair it with `/output-style concise`: measured **45% median cut** on this repo with the minimal tier already active and reinforced every turn ([method](../configs/universal/economy.md#length)). A style rewrites the system prompt; these tiers arrive as a user message after it. Choosing `minimal` (installer, `economy-switch.sh` or `eco minimal`) sets the Concise style when you have no style set; switching to another tier removes it, and a style you chose yourself is never changed. Built for two of Claude Code's longest-standing complaints: [verbose comments the model won't stop adding even when told to](https://github.com/anthropics/claude-code/issues/65961) and [repetitive rhetorical tics that ignore style instructions](https://github.com/anthropics/claude-code/issues/77136)
- **11 agents** — specialists Claude dispatches by task: Opus for review, design and debugging, Sonnet for building and writing, Haiku for code search, Sonnet for fully specified batch edits (renames, version bumps)
- **Tool preferences** — a `toolPreferences` map redirects `npm` → `pnpm`, `jest` → `vitest`, `pip` → `uv pip`. Suggests rather than blanket-denying, and catches `npx`/`bunx` wrappers. `preferGhCli: true` opt-in redirects GitHub curl/wget/WebFetch to the matching `gh` subcommand — real auth token, not just style
- **Per-subagent cost breakdown** — `/sc-status` shows which agent burned the budget
- **Time-boxed modes** — auto-expiring session controls (per-session by default, `global` opt-in, an 8h cap for autopilot and 2h for the others, statusline indicator, no daemon). One governing rule: **tighten beats loosen**
  - **`/sc-autopilot 30m`** *loosens* — stops the yes/no prompts. Keeps the safety floor (`rm -rf`, force-push, credential leaks still blocked); it only drops the approval friction
  - **`/sc-readonly 20m`** *tightens* — blocks all file edits **and** mutating shell commands while allowing reads, searches, and planning. "Look, don't touch"
  - **`/sc-strict 30m`** *tightens* — auto-approves nothing; you confirm every call. Overrides autopilot while active
- **Desktop notifications** — when a long turn finishes or Claude needs input. On macOS, the optional notifier app (`/sc-notifier`) shows them as "Claude Supercharger" titled `<project> · <event>` with the branch and this session's cost underneath, and stays quiet while you are already looking at that terminal or editor; clicking it brings back the app you were in (Warp, WebStorm, VS Code, iTerm...). It can't switch to the exact terminal tab. Turn them off with `bash ~/.claude/supercharger/tools/notify-toggle.sh off` (`sound` for a bell only, `on` to restore)
- **Stale-state warning** — when `.env`, `.envrc`, `package.json`, `settings*.json`, `.mcp.json`, `.supercharger.json` or `CLAUDE.md` changes on disk mid-session, Claude is told, so it doesn't keep acting on what it read earlier
- **30+ slash commands** — [full list below](COMMANDS.md#slash-commands)

Recent changes are in [`CHANGELOG.md`](../CHANGELOG.md).

## Statusline indicators

```
[claude-sonnet-5-5] myproject | main | TypeScript | Eco: Lean | Agent: Debugger | MCP: context7 | +158/-23
████████████░░░░░░░░ Context: 60% (120.5K/200K) | 115.2K in / 5.3K out | cache 92% (~103.7K saved)
Cost: $2.45 | Time: 8m 12s | Session: 24% (resets: 3h 42m) · Weekly: 15%
```

- **Line 1** — model, project, git branch, detected stack, economy tier (plus the active output style when one is set, e.g. `Eco: Minimal · Concise`), active agent, active MCP profile, lines added/removed
- **Line 2** — context bar, percentage, token counts (in/out), cache efficiency and tokens saved
- **Line 3** — session cost, duration, rate-limit burn rate and weekly usage, and `Spend cap: N%` when an org or gateway spend limit applies

When the main-thread model is a Fable model, the whole statusline renders red. The installer sets `statusLine.refreshInterval` to 3 (a value you already set is kept).

Transient alerts appear on line 1: `Mem: Restored`, `⚠ Scan: Secrets`, `⚠ Scan: Code`, `⚠ Scan: Injection`

### Standards alignment

Supercharger maps to the [**OWASP Top 10 for Agentic Applications 2026**](https://genai.owasp.org/resource/owasp-top-10-for-agentic-applications-for-2026/):

- **Least-Agency** — every guardrail category is opt-out per project via `.supercharger.json`. Raising autonomy requires an explicit human-authored config change
- **Strong Observability** — every blocked command, Edit/Write/Bash decision, and subagent spawn is logged to `~/.claude/supercharger/scope/.blocked-commands` and `audit/` JSONL
- **Self-modification defense** — the `selfmod` category covers both the Bash channel (`safety.sh`) and the Write/Edit channel (`path-guard.sh`), closing the [March 2026 Ona Security sandbox-bypass pattern](https://www.penligent.ai/hackinglabs/claude-code-sandbox-bypass/)
- **Sandbox-bypass detection** — `config-scan.sh` covers four documented CVEs at session start: foreign hook injection ([CVE-2025-59536](https://nvd.nist.gov/vuln/detail/CVE-2025-59536)), `ANTHROPIC_BASE_URL` exfiltration ([CVE-2026-21852](https://nvd.nist.gov/vuln/detail/CVE-2026-21852)), `defaultMode=bypassPermissions` ([CVE-2026-33068](https://nvd.nist.gov/vuln/detail/CVE-2026-33068)), and shell metacharacters in auth-helper fields such as `apiKeyHelper` ([CVE-2026-35022](https://nvd.nist.gov/vuln/detail/CVE-2026-35022))
