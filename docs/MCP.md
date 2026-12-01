[← Back to README](../README.md)

# MCP profiles

## MCP profiles

| Profile | Servers | Context cost |
|--|--|--|
| `light` (default) | context7 | ~300 tokens |
| `dev` | + Playwright, GitHub, Magic UI | ~1,200 tokens |
| `research` | + Memory, Sequential Thinking | ~1,500 tokens |
| `full` | everything (dev + research) | ~3,500 tokens |

Supercharger tags its entries `#supercharger` and never touches your existing servers. Heavy servers are opt-in via `SUPERCHARGER_MCP_EXTRAS="playwright,github"`.

```bash
bash tools/mcp-profile.sh [profile]
```

**Your own MCP servers.** Adding a server is Claude Code's job — `claude mcp add <name> -- <cmd>`, or `--transport http <name> <url>` — and Supercharger doesn't reimplement it. What it adds is *profile awareness*: register a server you already added, pick which profiles it belongs to, and it's configured only while one of those is active (and moved aside by `/sc off`).

```bash
claude mcp add my-thing -- npx -y my-mcp-server     # Claude Code adds it
bash tools/mcp-custom.sh adopt my-thing dev,full    # only loaded in dev + full
bash tools/mcp-custom.sh list
bash tools/mcp-custom.sh remove my-thing            # hands it back, untagged
```

Adopting takes ownership: the entry moves into a Supercharger registry (so a profile switch can add/remove it) and is restored to you untouched on `remove`. Servers you don't adopt are never modified.
