[← Back to README](../README.md)

### Install as a plugin

Supercharger ships the **full** framework through Claude Code's native plugin system, with no install script to run:

```
/plugin marketplace add smrafiz/claude-supercharger
/plugin install supercharger@claude-supercharger
```

At enable time you're prompted for role, economy tier, and MCP profile. Update with `/plugin update`, toggle with `/plugin enable|disable`.

> **On Windows the plugin still needs Git Bash.** There is no install script to run,
> but every hook *is* a bash script. Claude Code picks Git Bash as its hook
> interpreter when it is installed and **falls back to PowerShell when it is not** —
> and under PowerShell none of these hooks run. The classic installer cannot hit this
> (it needs bash to execute at all); the plugin can, because nothing in the install
> path requires bash. Install Git for Windows first.

**Every guard runs identically on both channels.** What differs is packaging:

- **Slash commands are namespaced** — `/sc-audit` becomes `/supercharger:audit`
- **`/sc-update` → `/plugin update`** and **`/sc on|off` → `/plugin enable|disable`** (those two aren't shipped in the plugin)
- The guardrail layer is delivered as **SessionStart context** instead of a `CLAUDE.md` block — same rules, and uninstalling leaves zero residue
- **Statusline, 1h prompt cache and attribution** need three `settings.json` keys a plugin cannot declare (its manifest supports only `agent` and `subagentStatusLine`). Answer **yes** to *"Write statusline + prompt-cache settings"* when enabling and they're written for you on first run — backed up first, never overwriting a statusline you already set, and undoable with `tools/plugin-setup.sh --revert`. Answer **no** to keep the plugin strictly inside its own space; you can run that script yourself later instead.
- **MCP profile filtering doesn't apply.** The plugin ships its MCP servers through the manifest, so Claude Code's per-server approval is what selects them — the `light`/`dev`/`research`/`full` profiles only work when Supercharger writes `~/.claude.json` itself.
- Hooks keep the portable `#!/usr/bin/env bash` shebang, so they're **~1.8 ms/exec slower** than a classic install, which rewrites them to an absolute interpreter path.

> **Pick one channel.** Don't run `install.sh` and the plugin at the same time — they'd double-fire hooks and split state across two directories. The plugin's setup detects a classic install and stands down rather than repointing your working statusline.
