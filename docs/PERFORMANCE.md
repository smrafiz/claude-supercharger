[← Back to README](../README.md)

# Performance

### Speed & tokens

**Claude Code runs same-event hooks concurrently** (measured: about 11 at a time), so a tool call's *felt* cost is the slowest wave, not the sum of every hook.

| machine | felt / tool call | chain sum (CPU) | statusline (cold / warm) |
|---|---:|---:|---:|
| M4 Pro, bash 3.2 | **6.8 ms** | 66.8 ms | 45.0 / 6.8 ms |
| GitHub ubuntu runner | **10.0 ms** | 98.4 ms | 74.8 / 3.0 ms |
| 2020 Intel Mac, bash 3.2 | 20–40 ms | — | — |

**More than half the chain sum is not ours to give back.** Starting bash and exiting costs 2.00 ms on the M4 Pro, so 19 hooks pay 38 ms in process creation before one of them runs a line — 57% of the 66.8 ms. The per-hook spread is flat (2.4–6.8 ms, no outlier), and the cheapest guard is already *at* that floor. Optimising individual hooks can only touch the rest, and none of it is perceptible: the felt number is what you feel, and it is under 10 ms everywhere we measure.

Reproduce it on your own machine with `bash tests/perf-chain.sh` (from a clone) — it reports the felt estimate, the sequential sum split into process spawn and hook work, and the slowest single hook. `--target statusline` measures the status bar separately. CI runs both on every push and posts the table to the job summary.

**A caveat on `/sc-perf`:** on bash 3.2 — the macOS default — its `avg_ms` column is inflated, sometimes 10–60×, because the profiler forks `python` per hook fire to read the clock and that fork lands inside the measurement. `/sc-perf` prints a warning to this effect; rank by its **Calls** column and measure a specific hook independently before optimising it. On bash 5+ the clock is fork-free and the numbers are accurate.

That said, most felt slowness is not the hooks. Biggest levers, in order of impact:

**Faster**
- **`/sc-autopilot 2h`** — stop the per-command yes/no prompts for a while (safety hooks still run). Permission waits dwarf hook overhead; this is the single biggest latency win
- **Background long commands** — run `tsc`, builds, tests, and dev servers in the background so they don't block the turn
- **`/sc-profile fast`** (skips 7 analytics hooks) or **`/sc-profile minimal`** (skips 10; security-only)
- **`.supercharger-no-typecheck`** in a repo root — skip type-checking on just that repo (the one real per-edit cost on big projects)
- **Thinking a long time on a *simple* request?** That's native Claude reasoning effort, not Supercharger — use `/effort low` or `/effort medium`

**Fewer tokens**
- **`/compact`** when context is high; **`/clear`** when switching to unrelated work
- **`/sc-memory-prune`** — archive resolved memory entries so they stop loading every session
- Supercharger's own footprint is small — rule files are path-scoped and per-prompt injections are a few tokens — so the dominant token cost is **conversation length**, not the hooks
