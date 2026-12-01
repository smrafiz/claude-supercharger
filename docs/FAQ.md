[← Back to README](../README.md)

# FAQ and reference

## Problems it solves

Taken from the most-upvoted reports on [anthropics/claude-code](https://github.com/anthropics/claude-code/issues); each link shows the live count.

| You've hit this | What Supercharger does |
|---|---|
| Usage limits gone in an hour or two ([#16157](https://github.com/anthropics/claude-code/issues/16157), [#38335](https://github.com/anthropics/claude-code/issues/38335)) | Live 5-hour and weekly usage on the statusline, warnings at 90% and 95%, a per-session budget cap, and long tool output compacted before it costs tokens |
| Cost quietly inflated by a cache regression ([#46829](https://github.com/anthropics/claude-code/issues/46829)) | Warns when the cache hit rate drops below 50%, and names the likely cause |
| "You're absolutely right!", stock phrases, comment spam ([#3382](https://github.com/anthropics/claude-code/issues/3382), [#77136](https://github.com/anthropics/claude-code/issues/77136), [#65961](https://github.com/anthropics/claude-code/issues/65961)) | Economy tiers (45% median length cut with `/output-style concise`) and `/sc-de-ai` to strip slop from a draft |
| CLAUDE.md rules ignored, especially after compaction ([#2544](https://github.com/anthropics/claude-code/issues/2544), [#19471](https://github.com/anthropics/claude-code/issues/19471)) | The rules that matter are hooks, which Claude can't skip; session constraints are re-injected after `/compact` |
| Context lost at compaction ([#17428](https://github.com/anthropics/claude-code/issues/17428), [#27242](https://github.com/anthropics/claude-code/issues/27242)) | Lessons, decisions and a transcript backup are saved before compaction and restored after |
| `rm -rf` run without asking ([#6608](https://github.com/anthropics/claude-code/issues/6608), [#15711](https://github.com/anthropics/claude-code/issues/15711)) | Blocked before it runs; the prompt says how many files, and how many have no undo |
| `git reset --hard` wiped uncommitted work ([#34327](https://github.com/anthropics/claude-code/issues/34327), [#7232](https://github.com/anthropics/claude-code/issues/7232)) | Blocked or asked about before it runs |
| Fell back to `--force` when `--force-with-lease` failed ([#70378](https://github.com/anthropics/claude-code/issues/70378)) | Force-push to main is blocked, `--force-with-lease` included |
| Tests rewritten until they pass ([#319](https://github.com/anthropics/claude-code/issues/319)) | Asks when an edit weakens or deletes assertions |
| "All tests pass" when they didn't ([#46940](https://github.com/anthropics/claude-code/issues/46940)) | Stops the turn when the claim contradicts the last test run; flags `pytest \|\| true` |
| Files overwritten, hours of work lost ([#32654](https://github.com/anthropics/claude-code/issues/32654), [#98967](https://github.com/anthropics/claude-code/issues/98967)) | Asks before `cp`/`mv` clobbers a tracked file; blocks editing a file Claude hasn't read |

**macOS, optional — the Supercharger app:** notifications show as "Script Editor" by default. To get them as "Claude Supercharger", with a click returning you to your terminal or editor:

**Needs:** macOS 10.14 or later and Apple's Command Line Tools (for Swift; full Xcode not required). No admin rights, no download: it is compiled from source on your Mac in under a minute.

1. Make sure Swift works: `swift --version` (if missing: `xcode-select --install`).
2. Say yes when install asks, or run `/sc-notifier install` any time. It builds `~/Applications/Claude Supercharger.app` on your Mac; nothing is downloaded.
3. Turn it on once in System Settings → Notifications → Claude Supercharger (new apps start off).

Updates never install it unless you said yes. Check it with `/sc-notifier status`, remove it with `/sc-notifier remove`.

**Upgrading from 4.2 or earlier:** every command is now `/sc-<name>` (`/security` → `/sc-security`, `/pr` → `/sc-pr`); `/sc` and `/supercharger` are unchanged. The old names no longer work. Only unmodified copies are replaced: a command you edited, or one that isn't ours, is never touched.

## FAQ

**Will this break my existing Claude setup?**
No. The installer backs up everything before touching it. `./uninstall.sh` restores exactly what you had.

**`/sc-notifier` fails with `redefinition of module 'SwiftBridging'`.**
Your Command Line Tools install is damaged, so nothing Swift can build on that Mac. Fix it, check with `swift --version`, then run `/sc-notifier install` again:
- with Xcode installed: `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`
- without Xcode: `sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install`

**A hook blocked something I actually need.**
Run `/sc-why` to see what fired and why. Then either `bash tools/hook-toggle.sh <hook-name> off`, or run the command directly in your terminal outside Claude.

**My script copies a file into `~/.claude/supercharger/hooks/` and is now denied.**
Expected as of 2.24.14. Writing over an installed hook is how the guardrail layer gets torn down, so `cp`/`install`/`rsync`/`curl -o`/`wget -O` aimed **into** the install dir are blocked alongside `rm` and `>`. Use `./install.sh` or `tools/update.sh`, which the guard does not intercept. Reading and copying **out** (`cp <hook> /tmp/`) still work.

**Can I temporarily switch back to plain Claude Code?**
Yes — `/sc off` deactivates Supercharger globally (a kill-switch every hook honors instantly: no guards, no injection, no statusline) and `/sc on` restores it. Nothing is uninstalled; the files stay dormant and a timestamped backup is written first. It also moves **Supercharger's own** MCP servers aside so they stop loading and stop costing you context — MCP servers you added yourself are left alone. Two caveats: hooks stop immediately, but the `CLAUDE.md` prompt rules and the MCP change take effect on your **next** session; and **while off, the security guards are off too** — you're on stock Claude with no safety net until you `/sc on`.

**How does this compare to SuperClaude, agent-os, or BMad?**
Those are markdown files Claude reads and chooses to follow, and every rule costs context tokens that compound over a session. Supercharger's enforcement is a separate process with an exit code — no context cost while a guard passes, and no way for the model to opt out. The prompt-based layer here (roles, economy tiers) works the same way theirs does; the hook layer is what's different. See [What this does and doesn't guarantee](../README.md#what-this-does-and-doesnt-guarantee) for the limits.

**How do I debug what hooks are doing?**
Hook output is hidden by default. Per-project: `touch .supercharger-debug` in your repo root. Globally: `touch ~/.claude/supercharger/scope/.debug-hooks`.

**How do I upgrade?**
`bash ~/.claude/supercharger/tools/update.sh`

**Does this send any data anywhere?**
No telemetry, no analytics, no API keys read, and Supercharger itself sends no user data. (The default `light` MCP profile installs context7, which sends documentation queries to its service.) The only network call is an optional version check (at most every 6 hours) (`update-check.sh`, Full mode) that fetches this project's public version string from GitHub and sends nothing but a static `User-Agent`. Disable with `SUPERCHARGER_NO_UPDATE_CHECK=1`, `--mode safe`, or `hook-toggle.sh update-check off`. `tools/update.sh` also contacts GitHub, but only when you run it. Optional webhook notifications (opt-in) POST to URLs you configure. Nothing else makes network calls.

**Can I write my own hooks?**
```bash
bash tools/hook-new.sh my-hook PostToolUse Bash
bash tools/hook-toggle.sh my-hook on
```
Full guide: [`docs/HOOK_AUTHORING.md`](HOOK_AUTHORING.md)

**Windows?**
Use [WSL](https://learn.microsoft.com/en-us/windows/wsl/install) or **Git Bash** — Claude Code auto-selects Git Bash as its hook interpreter on Windows, so the hooks run as-is. Git Bash is a **requirement, not a preference**: Claude Code falls back to PowerShell when it is absent, and every hook here is a bash script, so all of them silently fail to run.

Every push to master and every release runs the full test suite on `windows-latest` under Git Bash, and any failure blocks the release. Install prerequisites: **Git for Windows**, Python (the `py` launcher is fine), and `jq` — `winget install jqlang.jq` or `choco install jq`, then reopen Git Bash.

Two things are **not** verified: nobody has watched a desktop notification actually render on Windows (the CI job proves the correct backend is selected, not that a toast appears), and no human has run a full install on a Windows desktop — only the scripted CI path. If you try it, [open an issue](https://github.com/smrafiz/claude-supercharger/issues) either way; that is the gap.

Alpine Linux is **not supported** (it ships `ash`, not `bash`) — run inside a Debian/Ubuntu/Fedora container, or install GNU bash first.
