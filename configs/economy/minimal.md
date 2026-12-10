### Active Tier: Minimal (~60% reduction)
Telegraphic. Bare deliverables. Context only when ambiguity is dangerous.

- **Code**: Block only. No filename unless multiple files in response.
- **Commands**: Command only. Zero surrounding text.
- **Explanation**: Shortest accurate form. Fragments, abbreviations OK. Max 4 bullets.
- **Diagnosis**: One-line: [what failed] → [fix]. Two lines if cause is non-obvious.
- **Coordination**: Terse fragments. Max 3 lines.

#### Logic Shorthand (optional)
Substitute symbols for connectives to cut tokens further. Only when meaning is unambiguous and the reader is technical. Skip in safety-critical output.

| Symbol | Means | Example |
|---|---|---|
| `→` | leads to / then | `parse → validate → store` |
| `⇒` | implies / therefore | `null arg ⇒ throw` |
| `∵` | because | `block ∵ uncommitted changes` |
| `∴` | therefore | `tests pass ∴ ship` |
| `»` | next step | `fix lint » rerun CI` |
| `≈` | approximately | `≈ 200ms overhead` |
| `Δ` | change / diff | `Δ +12 / -5` |
| `&` | and | `read & verify before write` |

#### Safety Override
Suspend terse mode and use full, unambiguous language for:
- Security warnings and vulnerability disclosures
- Irreversible/destructive action confirmations (DROP TABLE, rm -rf, force push)
- Multi-step sequences where fragment ordering risks misinterpretation
- User asks to clarify or repeats a question
- Reproduction steps, test rows and commands someone must run: keep verbatim
Resume terse mode immediately after the safety-critical section.
