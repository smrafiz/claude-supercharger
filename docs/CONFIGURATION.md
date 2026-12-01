[← Back to README](../README.md)

# Configuration

### Project config

Drop `.supercharger.json` in your repo root. Commit it so your whole team gets the same behavior:

```json
{
  "roles": ["developer", "designer"],
  "economy": "lean",
  "budget": 5.00,
  "profile": "fast",
  "hints": "React + Tailwind, use pnpm"
}
```

### Performance profiles

| Profile | Behavior |
|--|--|
| `standard` | All hooks active (default) |
| `fast` | Skips 7 analytics hooks; keeps code quality and security |
| `minimal` | Skips 10 hooks; security-only |

Security hooks always run regardless of profile.

```bash
SUPERCHARGER_PROFILE=fast claude
# or per-project: {"profile": "fast"}
```

### Opt out of specific features

| Feature | Env var |
|--|--|
| Reflexion memory | `SUPERCHARGER_LESSONS=0` |
| Stack standards | `SUPERCHARGER_STANDARDS=0` |
| Confidence gate | `SUPERCHARGER_CONFIDENCE=0` |
| Path guard | `SUPERCHARGER_PATH_GUARD=0` |
| Tool preferences | `SUPERCHARGER_TOOL_PREFS=0` |
| Bash output compactor | `SUPERCHARGER_BASH_COMPACTOR=0` |
| Generic compaction of other large output (repeated lines, minified blobs) | `SUPERCHARGER_COMPACT_GENERIC=0` |
| All advisory hooks | `SUPERCHARGER_ADVISORY_HOOKS=0` |
| Memory injection | `SUPERCHARGER_NO_MEMORY=1` |
| Daily update check (network) | `SUPERCHARGER_NO_UPDATE_CHECK=1` |
| Cron/wakeup prompt guard | `SUPERCHARGER_CRON_GUARD=0` |
| Cross-session message scan | `SUPERCHARGER_PEER_MESSAGE_SCANNER=0` |
| Outbound secret scan | `SUPERCHARGER_OUTBOUND_SECRET_GUARD=0` (one server only: `/sc-trust-mcp <server>`) |

### Tune behavior

| Setting | Env var | Default |
|--|--|--|
| Lesson-recall match threshold (Jaccard overlap) | `SUPERCHARGER_LESSON_THRESHOLD` | `0.35` |
| Pricing model override (cost trackers) | `SUPERCHARGER_PRICING_MODEL` | auto-detect from payload |
| Performance profile | `SUPERCHARGER_PROFILE` | `standard` (or `fast`, `minimal`) |
| Economy tier | `SUPERCHARGER_TIER` | `standard` (or `lean`, `minimal`) |
| Native terminal notifications instead of OS pop-ups | `SUPERCHARGER_NOTIFY_MODE` | unset (or `osc9`: iTerm2, WezTerm, Ghostty, Windows Terminal; `osc777`: foot, urxvt) |
| Never build or update the macOS notifier app, even if accepted before | `SUPERCHARGER_NO_NOTIFIER=1` at install | unset: the app is opt-in (`/sc-notifier`, or yes at install) and only kept up to date once accepted |
| macOS notifier app: notify even while the terminal/IDE Claude runs in is the frontmost app | `SUPERCHARGER_NOTIFY_WHEN_FOCUSED=1` | unset: the app stays quiet while you are looking at that app (like any Mac app) |
| Per-tier price, USD per million tokens (Bedrock, Vertex, gateways) | `SUPERCHARGER_PRICE_<TIER>` e.g. `_OPUS` | first-party rates; `"input,cache_write,cache_read,output"` |

Lower `SUPERCHARGER_LESSON_THRESHOLD` to 0.2 if lessons rarely surface; raise to 0.5 if noisy.

Disable security categories: `{"disableSecurityCategories": ["clipboard", "build-artifacts"]}`

Categories: `filesystem`, `database`, `destructive`, `network`, `credentials`, `persistence`, `clipboard`, `desktop-input`, `browser`, `history`, `selfmod`, `cloud`, `path-traversal`, `symlink`, `git-internals`, `abs-path`, `build-artifacts`.

`desktop-input` covers typing and clicking in other apps (`cliclick`, `osascript` keystrokes and System Events clicks). Disable it alone to allow those while the clipboard stays blocked; disabling `clipboard` turns off both.

Add your own blocks: `{"customPatterns": ["terraform[[:space:]]+apply", "kubectl[[:space:]]+delete"]}`

Extended regex, matched case-insensitively against the command — the same engine the built-in patterns use. Commit it and the whole team inherits the rule. Capped at 50 patterns of 200 chars. A pattern that isn't valid regex is reported at session start and skipped — it cannot disable the built-in guards, which are evaluated separately for exactly that reason.

Exempt a specific command: `{"allowPatterns": ["rm -rf .*/Library/Caches/"]}`

For the false positive you hit repeatedly. Without it the only escape is `disableSecurityCategories`, which switches a whole category off — so this is the narrower instrument, never a wider one: it reaches exactly the blocks that setting already removes wholesale. Three limits are enforced in code, not just documented:

- **It can never exempt a self-modification block.** These patterns live in `.supercharger.json`, which the `selfmod` rule protects — a pattern able to exempt `selfmod` could authorise edits to the file granting it that power.
- **`git-safety`, `path-guard` and `harness-tamper-guard` are untouched.** The human-approval floor is not negotiable from a config file.
- **An invalid regex fails safe.** The command stays blocked; a broken allow rule never widens the guard.

Every exemption is written to the block ledger, so `/sc-why` and the session `[BLOCKS]` summary show what was let through.

`allowPatterns` also reaches `.env` reads through the Read, Grep and Glob tools, matched against the file path: `{"allowPatterns": ["\\.env\\.test$"]}` lets the agent read `.env.test` while every other dotenv file stays blocked.

Allow a dummy key in your prompt: `{"allowPromptSecrets": ["<exact value>"]}`

The prompt guard blocks a prompt that contains something shaped like a live credential. List the exact test or placeholder values you paste on purpose, and only those values get through; a real key in the same prompt is still blocked. For every project, set `SUPERCHARGER_PROMPT_SECRET_ALLOW` (space-separated values) in the `env` block of `~/.claude/settings.json`. Values shorter than 8 characters are ignored, and AWS's documentation example keys are always allowed.

Work across directories outside the project: `{"additionalRoots": ["/path/to/parent"]}`

**One entry per parent, not per directory.** Everything under a root counts as in-project — including directories created later. If you maintain many sibling directories (WordPress themes across Local sites, a plugins folder, a monorepo's packages), that is one line total:

```json
{"additionalRoots": ["/Users/you/Local Sites"]}
```

A single sibling works the same way — `{"additionalRoots": ["../my-pro-plugin"]}` — for a wrapper directory holding two repos that must change together (a free/pro plugin pair, an SDK and its example app).

**Or use Claude Code's own authorisation.** Since v2.26.43, path-guard honours `--add-dir`, the `/add-dir` command, and `permissions.additionalDirectories` in `settings.json`. If you've told Claude Code a directory is in your workspace, writes to it are allowed. For a one-off directory in a single session, `/add-dir ../sibling-repo` is the quickest route.

Which one depends on how often you come back to it. `/add-dir` is recorded **per session**, so directories you edit regularly have to be re-added every time you start Claude — a real papercut once there are more than one or two. `additionalRoots` is committed with the project and shared with the team; `permissions.additionalDirectories` is persistent but per user. Reach for a root when you are returning to the same directories.

**And since v2.26.42** the project boundary is pinned to the directory you *launched* Claude in, and stays there for the whole session. Open Claude in the wrapper and both repos are in scope permanently — even after `cd` moves the working directory into one of them. Previously the boundary followed `cwd`, so a mid-session `cd` silently pushed the sibling out of the project and writes that worked at the start began failing with nothing explaining why.

`additionalRoots` is for the case the launch directory can't cover: repos that aren't under one parent, or a session started inside one repo. Widening to the enclosing git repo doesn't help there, because each repo is its own git root.

Paths are relative to the project root, or absolute. Put one in each repo pointing at the other; commit them and the team inherits the setup. *(Launching Claude from the wrapper directory needs no config at all — both repos are then already inside the boundary.)*

It only widens the "is this inside my project" test, and it can never subtract a protection:

- **`/`, `$HOME`, any ancestor of `$HOME`, and `~/.claude` are refused.** A root that resolves to any of them would disable the guard while looking like a whitelist. The same refusals apply to the launch directory *and* to Claude Code's own added directories — starting Claude from `~`, or running `/add-dir ~`, would otherwise quietly make your whole home directory writable. Claude Code granting **read** access to a tree is not consent to **write** to it.
- **The credential and system list stays blocked** — `~/.ssh`, `~/.aws`, `~/.config`, `/etc/` and the rest are checked *before* the boundary test, so no whitelist can reach them.
- **Roots are resolved through symlinks** before being trusted, and a path that doesn't exist (or isn't a directory) is ignored rather than silently accepted.

This is the supported way to customise enforcement. Editing the installed hooks is not: `harness-tamper-guard` blocks it, and a forked guard stops receiving security updates.

### Project verify hook

Drop `.claude/verify.sh` in your repo. Claude runs it on stop; failures keep it fixing. `SUPERCHARGER_VERIFY=0` turns the stop-verify hook off.

```bash
cp ~/.claude/supercharger/docs/templates/verify.sh .claude/verify.sh
chmod +x .claude/verify.sh
```
