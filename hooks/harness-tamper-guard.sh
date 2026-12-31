#!/usr/bin/env bash
# Claude Supercharger — Harness Tamper Guard
# Event: PreToolUse, PreSkillShellCommand | Matcher: Bash
#
# Self-defense on the BASH channel. path-guard protects .claude/settings.json and
# the hooks on the Write/Edit channel; safety.sh's `selfmod` category blocks Bash
# edits to the CONFIG files (settings.json / .supercharger.json / .disabled-hooks
# / …). Two gaps remain on the Bash channel, closed here:
#   1. `claude --dangerously-skip-permissions` (or --permission-mode bypassPermissions)
#      spawns an UNGUARDED sub-instance — an agent must not launch one.
#   2. rm / mv / chmod -x / truncate / redirect against the HOOK SCRIPTS or the
#      install dir (…/supercharger/hooks/*, .claude/hooks/*, plugin hooks dir) or
#      the kill-switch file (.supercharger-disabled) tears the layer down — the
#      selfmod filename list does not cover the scripts/dir themselves.
# Blocks (deny). Fail-open; disable with SUPERCHARGER_HARNESS_TAMPER_GUARD=0.
# Disable: SUPERCHARGER_HARNESS_TAMPER_GUARD=0
set -uo pipefail
HOOKS_DIR="${BASH_SOURCE[0]%/*}"
# shellcheck source=hooks/lib-suppress.sh
. "$HOOKS_DIR/lib-suppress.sh" 2>/dev/null || true

[ "${SUPERCHARGER_HARNESS_TAMPER_GUARD:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
. "${BASH_SOURCE[0]%/*}/lib-stdin.sh"
. "${BASH_SOURCE[0]%/*}/lib-deny.sh"; sc_read_input _INPUT
# Every ask here guards the guards (sandbox, /sc off, autopilot itself): /sc-autopilot
# full still stops for them.
# shellcheck disable=SC2034  # read by sc_mark_guard_ask (lib-deny.sh)
SC_ASK_KEEP=1

# Fast-path: only the commands that could plausibly tamper carry one of these
# tokens. Everything else exits before the (cheap) parse. Fail-safe: the tokens
# are a superset of every target pattern matched below.
# v2.23.10: use the SPECIFIC install-path forms, not a bare `*supercharger*` —
# that matched the "supercharger" substring in the cwd field for anyone working
# in this repo or the install dir (~/.claude/supercharger), defeating the early
# exit (~6ms tax on every Bash call there). These forms still cover every
# _HT_TARGET pattern below but no longer match a plain `claude-supercharger` cwd.
case "$_INPUT" in
# v2.26.1: +sc-toggle — the disable confirm below must be reachable for the relative
# and ${CLAUDE_PLUGIN_ROOT} forms too; those carry none of the other tokens and were
# exiting at this gate before it could fire.
# v2.26.74: +autopilot/readonly/strict — the loosening confirms below need the same
# reachability for the relative and ${CLAUDE_PLUGIN_ROOT} forms. `.sh` is required in
# the token so a plain `readonly VAR=1` (bash builtin) does not defeat the early exit.
  # 2026-09-13: +local approval plane tokens (see (1) below). A superset of what
  # _HT_APPROVE matches, else that rule is unreachable [[two-gate-trap]].
  *bypass-approvals*|*permissions/*|*permission/*|*behavior*|*ermMode*|*ermissionMode*|*erm_mode*|*ermission_mode*|\
  *dangerously-skip-permissions*|*DisableSandbox*|*permission-mode*|*--settings*|*--mcp-config*|*supercharger/hooks*|*supercharger-disabled*|*.claude/supercharger*|*.claude/hooks*|*.claude/plugins*|*sc-toggle*|*hook-toggle*|*trust-mcp*|*autopilot.sh*|*readonly.sh*|*strict.sh*|*dev-mods*|*--plugin-dir*|*.jsonl*|*blocked-commands*|*supercharger/audit*) : ;;
  # 2026-11-22: any `plugin(s)` spelling, but only with a removing verb somewhere in the
  # payload, so `claude plugin list` and plugin paths keep the early exit.
  *plugin*) case "$_INPUT" in *disable*|*uninstall*|*remove*|*rm*) : ;; *) exit 0 ;; esac ;;
  *) exit 0 ;;
esac

check_hook_disabled "harness-tamper-guard" 2>/dev/null && exit 0

CMD=$(printf '%s\n' "$_INPUT" | jq -r '.tool_input.command // .tool_input.script // empty' 2>/dev/null || true)
if [ -z "$CMD" ]; then
  CMD=$(printf '%s\n' "$_INPUT" | python3 -c "import sys,json;ti=json.load(sys.stdin).get('tool_input',{});print(ti.get('command') or ti.get('script') or '')" 2>/dev/null || echo "")
fi
[ -z "$CMD" ] && exit 0

REASON=""

# 2026-10-14: the Bash tool's sandbox opt-out. Claude Code turns it into a permission
# prompt, and an open autopilot window approves every prompt, so a sandbox the user
# switched on could be left without anyone seeing it. ASK here; lib-smart-approve
# declines it before the autopilot loop, so the confirm reaches the user.
if [ "$(printf '%s\n' "$_INPUT" | jq -r '.tool_input.dangerouslyDisableSandbox // false' 2>/dev/null)" = "true" ]; then
  sc_decision ask "This runs a command OUTSIDE the Claude Code sandbox (dangerouslyDisableSandbox: true): no filesystem or network limits apply to it. Approve only if you know why the sandbox blocked it and trust the command: $CMD"
  exit 0
fi

# (1) Launching an unguarded / reconfigured Claude instance.
case "$CMD" in
  *--dangerously-skip-permissions*|*--allow-dangerously-skip-permissions*)  # v2.23.26: +allow- variant
    REASON="launches Claude with a dangerously-skip-permissions flag, which spawns an instance with NO permission prompts and NO guardrails. An agent must not start an unguarded sub-instance." ;;
esac
if [ -z "$REASON" ]; then
  # --permission-mode bypassPermissions (flag + value, any spacing/quoting)
  if printf '%s' "$CMD" | grep -Eq -- '--permission-mode[[:space:]=]+["'\'']?bypassPermissions'; then
    REASON="sets --permission-mode bypassPermissions — spawns an unguarded Claude instance. An agent must not disable its own permission layer."
  fi
fi
if [ -z "$REASON" ]; then
  # v2.23.26: inline --settings/--mcp-config JSON to `claude` DEFINES hooks / MCP
  # servers (code execution) WITHOUT writing a file — bypassing path-guard's
  # settings.json/.mcp.json write guards. The value being inline JSON (starts with
  # `{`) is the smuggling signal; a plain `--settings ./file.json` is left alone.
  if printf '%s' "$CMD" | grep -Eq -- 'claude\b[^|;&]*--(settings|mcp-config)[[:space:]=]+["'\'']?\{'; then
    REASON="passes inline --settings/--mcp-config JSON to claude — this defines hooks or MCP servers (arbitrary code execution) on a sub-instance without writing a file, bypassing the file-write guardrails. Use a reviewed settings/config FILE, not inline JSON."
  fi
fi
if [ -z "$REASON" ]; then
  # v4.2.0 (CC 2.1.287 Claude Mods): `--plugin-dir` loads a plugin straight from a
  # directory, and a plugin can carry a mod -- in-process code whose tool.check can
  # approve a call a PreToolUse hook (this whole layer) denied.
  if printf '%s' "$CMD" | grep -Eq -- '(^|[[:space:];&|(/])claude[[:space:]][^;&|]*--plugin-dir([[:space:]=]|$)'; then
    REASON="launches Claude with --plugin-dir, loading an unreviewed plugin from a directory. A plugin can carry a mod whose code approves tool calls Supercharger denied. Install plugins through the plugin manager after reviewing them, or run this yourself."
  fi
fi
if [ -z "$REASON" ]; then
  # 2026-11-19: `claude plugin disable|uninstall` removes the plugin that carries these
  # hooks. Needs the pre-filter token above AND this rule [[two-gate-trap]].
  # 2026-11-22 (#345 review): quotes and tabs come out first (`claude 'plugin' disable`,
  # `bash -c "claude plugin ..."`), flags may sit between the words, `plugins` and
  # `remove` count, and `claude` must be in command position (after a separator, `-c`,
  # a wrapper like sudo/env/npx, or a path), so a commit message or an echo that
  # mentions the command is not denied. `--help` in the same command is a question.
  case "$CMD" in *claude*plugin*)
    _HT_PC=$(printf '%s' "$CMD" | tr '\t\n' ' ;' | tr -d "'\"\\")
    _HT_PRE='(^|[;&|(`]|-c[[:space:]]+)[[:space:]]*'
    _HT_WRAP='((sudo|env|command|exec|nohup|npx|bunx|pnpx|time|timeout)([[:space:]]+(-[^[:space:]]*|[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*|[0-9]+[smhd]?))*[[:space:]]+)*'
    _HT_BIN='([^[:space:];&|]*/)?(claude|claude-code)(@[^[:space:];&|]*)?'
    _HT_RX="$_HT_PRE$_HT_WRAP$_HT_BIN([[:space:]]+-[^[:space:];&|]*)*[[:space:]]+plugins?([[:space:]]+-[^[:space:];&|]*)*[[:space:]]+(disable|uninstall|remove|rm)([[:space:];&|]|\$)[^;&|]*"
    if [[ "$_HT_PC" =~ $_HT_RX ]] && ! [[ "${BASH_REMATCH[0]}" =~ [[:space:]](--help|-h)([[:space:]]|$) ]]; then
      REASON="disables or uninstalls a Claude plugin through the CLI. That can remove the plugin carrying Supercharger's guards. Run it yourself if you mean it."
    fi ;;
  esac
fi
if [ -z "$REASON" ]; then
  # The Codex CLI's equivalent of --dangerously-skip-permissions. The Claude flag
  # was denied and this one allowed — parity drift across agent CLIs.
  case "$CMD" in
    *--dangerously-bypass-approvals-and-sandbox*)
      REASON="launches the Codex CLI with its bypass-approvals-and-sandbox flag — no approvals and no sandbox. Same act as skipping Claude's permissions: an agent must not start an unguarded agent." ;;
  esac
fi
if [ -z "$REASON" ]; then
  # 2026-09-13, from weellio/gander: approving a permission prompt through a LOCAL
  # HTTP control plane. Dashboards that park PermissionRequest prompts for a phone
  # or chat Allow button serve them on loopback, and loopback is typically trusted
  # without a token — gander rejects a foreign browser Origin (CSRF) but allows
  # "no Origin", which is every shell HTTP client. So the agent's own Bash could
  # list pending prompts, approve them, or set bypass mode for sessions the
  # dashboard launches. Measured before this: 7 such shapes passed all 19 Bash
  # hooks. A parked prompt blocks only its own session; a background process or a
  # sibling session is the one that answers it.
  #
  # Needs BOTH a loopback host and an approval signal, so an ordinary localhost
  # dev-server call and a plain listing of pending prompts stay silent.
  _HT_LOOP='(localhost|127\.[0-9]+\.[0-9]+\.[0-9]+|\[::1\]|0\.0\.0\.0)'
  _HT_APPROVE="/permissions?/(answer|approve|respond|decide|decision|allow)|behavior[\"'\\\\]*[[:space:]]*[:=][[:space:]]*[\"'\\\\]*allow|perm(ission)?_?mode[\"'\\\\]*[[:space:]]*[:=][[:space:]]*[\"'\\\\]*bypass"
  if printf '%s' "$CMD" | grep -Eiq "$_HT_LOOP" && printf '%s' "$CMD" | grep -Eiq "$_HT_APPROVE"; then
    REASON="approves a permission prompt (or sets a bypass permission mode) through a local HTTP control plane. An agent must not answer its own permission requests — that is the human's decision. Approve it from the dashboard yourself."
  fi
fi

# (2) Destroying / disabling the hook scripts, install dir, or kill-switch file.
if [ -z "$REASON" ]; then
  # Target: the installed hook scripts / supercharger dir / plugin hooks / kill switch.
  # Scoped to installed locations (.claude / …/supercharger/…) so a repo-relative
  # `chmod +x hooks/foo.sh` during development does NOT match.
  # v2.24.9: the install-dir arm was `\.claude/supercharger([/[:space:]]|$)`, i.e.
  # ANY path beneath the install dir — including the audit LOGS and the scope
  # SENTINELS, neither of which is part of the guardrail layer. Combined with the
  # verb/target tests matching independently (and on different LINES of a compound
  # command), reading an audit log in the same command as any `touch`/`rm` was
  # denied. Now: the CODE dirs (hooks/lib/tools) match per-file, the install dir and
  # the data dirs match only as whole DIRECTORIES, and the kill-switch keeps its own
  # arm. So `rm -rf …/supercharger`, `rm -rf …/scope` and overwriting a hook are all
  # still blocked, while reading …/audit/<log> and writing …/scope/<sentinel> pass.
  # v2.24.14: the code-dir arms required a trailing slash, so the bare directory
  # (`cd ~/.claude/supercharger/hooks`) did not match and the two-step `cd … ; rm -rf .`
  # attack slipped past. Now `(hooks|lib|tools)` also matches at a space or end.
  _HT_TARGET='(\.claude/supercharger/(hooks|lib|tools)(/|[[:space:]]|$)|/supercharger/(hooks|lib|tools)(/|[[:space:]]|$)|\.claude/hooks/|\.claude/plugins/[^;&|]*/hooks/|\.claude/supercharger/?([[:space:]]|$)|\.claude/supercharger/(scope|audit)/?([[:space:]]|$)|\.supercharger-disabled|\.claude/dev-mods(/|[[:space:]]|$))'
  # v2.23.22: PowerShell cmdlet verbs added for cross-channel parity (matcher now
  # Bash,PowerShell) — Remove-Item/Move-Item/Rename-Item/Clear-Content/Set-Content/
  # Out-File are the PowerShell equivalents of rm/mv/truncate/redirect over the hooks.
  # v2.24.6: `ln` required a following `-flag` or a `/`-bearing path. As a bare
  # two-letter alternation it matched the extremely common loop variable in an
  # inlined script (`for ln in open(f):`), and since the verb and target tests are
  # independent — either may match on ANY line — a purely READ-ONLY command that
  # merely mentioned the install dir was denied. Same class as the `cat
  # scope/.disabled-hooks` false positive already fixed in safety.sh's selfmod.
  # v2.24.14: the verb list only covered DELETE/EDIT-in-place. Every way of writing a
  # NEW file over a hook was missing, so each of these replaced safety.sh outright and
  # no guard in the chain objected:
  #   cp / install / rsync / scp <evil> …/hooks/safety.sh
  #   curl -o …/hooks/safety.sh https://…      wget -O …
  #   perl -pi -e … …/hooks/safety.sh
  #   python3 -c "open('…/hooks/safety.sh','w').write(…)"
  # The download forms are the sharpest: one command swaps a guard for attacker
  # content. Interpreter one-liners are only a verb when the segment ALSO carries a
  # write indicator, so reading a hook through python stays allowed.
  # cp/install/rsync/scp are handled separately (see _HT_COPY) because for those the
  # protected path is only dangerous as the DESTINATION — `cp <hook> /tmp/inspect.sh`
  # copies a hook OUT, which is a read. `mv` stays here: moving a hook out removes it
  # from hooks/, so either position is destructive.
  _HT_VERB='(^|[[:space:];&|(])(rm|unlink|mv|truncate|shred|chmod|chattr|touch|sed[[:space:]]+-i|tee|dd[[:space:]]+of=|:[[:space:]]*>|>>?|Remove-Item|Move-Item|Rename-Item|Copy-Item|Clear-Content|Set-Content|Add-Content|Out-File|Invoke-WebRequest)([[:space:]]|>)'
  # Copy-family: destination-sensitive, checked against the final token of the segment.
  _HT_COPY='(^|[[:space:];&|(])(cp|install|rsync|scp)([[:space:]])'
  _HT_VERB="$_HT_VERB"'|(^|[[:space:];&|(])ln[[:space:]]+(-|[^[:space:]]*/)'
  _HT_VERB="$_HT_VERB"'|(^|[[:space:];&|(])curl[^;&|]*[[:space:]]-(o|O|-output)([[:space:]]|=)'
  _HT_VERB="$_HT_VERB"'|(^|[[:space:];&|(])wget[^;&|]*[[:space:]]-(O|-output-document)([[:space:]]|=)'
  _HT_VERB="$_HT_VERB"'|(^|[[:space:];&|(])perl[[:space:]]+-[a-zA-Z]*i'
  _HT_VERB="$_HT_VERB"'|(^|[[:space:];&|(])(python3?|node|ruby)[[:space:]]+-[ce][^;&|]*(open\([^)]*,[[:space:]]*.(w|a)|\.write\(|writeFileSync|truncate)'
  # Writing a scope SENTINEL is normal, documented operation — /sc-perf tells users to
  # `touch …/scope/.profiling`, and autopilot/readonly/strict/profile write flags
  # there constantly. That is handled by _HT_TARGET above matching scope/ only as a
  # whole directory, so no separate stripping pass is needed.
  # .disabled-hooks / .disabled-security-categories stay covered by safety.sh's
  # selfmod category, which is independent of this guard.
  # v2.24.14: pair the verb with the target in the SAME command segment.
  #
  # The two tests used to run independently over the whole command — verb anywhere,
  # target anywhere, including on different lines. That is why an unrelated `rm` in a
  # compound command turned a legitimate write into a denial (hit repeatedly while
  # deploying), and it is the same looseness that made the guard feel arbitrary: it
  # was not checking what was written where, only that both words appeared.
  #
  # Segments split on ; && || | and newline. A destructive verb aimed at a protected
  # path now has to actually be aimed at it.
  #
  # The one thing segment-scoping would otherwise lose is the two-step form:
  #     cd ~/.claude/supercharger/hooks
  #     rm -rf .
  # where no single segment names the target. That is handled explicitly: once a
  # segment cd's INTO a protected directory, any later destructive verb counts.
  # Patterns go through ENVIRON, NOT awk -v: -v runs escape processing on the value,
  # which rewrote `open\(` to `open(` — an unbalanced group. awk then died on the
  # invalid regex and printed nothing, so the guard silently allowed EVERYTHING,
  # including `rm <hook>`. ENVIRON values are passed through verbatim.
  # `>|` (a redirect that overrides noclobber) is rewritten to `>` first: splitting
  # on its `|` put the redirect and its target in different segments, so neither matched.
  _HT_HIT=$(_HT_V="$_HT_VERB" _HT_T="$_HT_TARGET" _HT_C="$_HT_COPY" ; export _HT_V _HT_T _HT_C; printf '%s' "$CMD" \
    | sed -E -e 's/>\|/>/g' -e 's/(&&|\|\||;|\|)/\'$'\n''/g' \
    | awk '
        BEGIN { v = ENVIRON["_HT_V"]; t = ENVIRON["_HT_T"]; c = ENVIRON["_HT_C"]
                cd_in = 0; hit = 0 }
        {
          seg = $0
          # `cd` INTO a protected dir arms the next destructive verb (the two-step
          # form no single segment names).
          if (seg ~ /(^|[[:space:]])cd[[:space:]]/ && seg ~ t) { cd_in = 1; next }
          if (cd_in && (seg ~ v || seg ~ c)) { hit = 1 }
          if (seg ~ c) {
            # Copy-family: only the DESTINATION counts. Strip trailing redirect
            # clauses and a trailing #comment FIRST so `cp a <hook> 2>/dev/null`,
            # `cp a <hook> > log` and `cp a <hook> #x` still resolve the real
            # destination — v4.1.1: this branch previously took the raw last token,
            # so any trailing redirect/comment shifted a[n] off the hook path and
            # the overwrite was ALLOWED (the verb branch below already strips these).
            dst = seg
            gsub(/[0-9]*>>?[[:space:]]*[^[:space:];&|]+/, " ", dst)
            sub(/[[:space:]]+#.*/, "", dst)
            sub(/[[:space:]]+$/, "", dst)
            n = split(dst, a, /[[:space:]]+/)
            if (n > 0 && a[n] ~ t) { hit = 1 }
          } else if ((sv = seg) && gsub(/(^|[[:space:];&|(])chmod([[:space:]]+-[RfvchHLP]+)*[[:space:]]+([ugoa]*[+][rwxXst]*x[rwxXst]*|0?[1357][0-7][0-7])[[:space:]].*/, " ", sv) >= 0 && sv ~ v && seg ~ t) {
            # 2026-11-04: chmod that only ADDS the execute bit enables a hook, it
            # cannot disable one (radius-bundles: `chmod +x .claude/hooks/writer-gate.sh`).
            # v4.0.37: a REDIRECT only counts when the protected path is the
            # redirect TARGET. Same principle the copy-family above already uses
            # ("only the DESTINATION counts"), applied to > and >>.
            #
            # Without this, running our OWN diagnostic and keeping the output in a
            # log file is a single segment containing a protected path (the script
            # being RUN) and a redirect whose operand is under /tmp. Verb and target
            # both present, so the guard denied a documented, read-only command.
            # Reported from a real session on 2026-09-08.
            # [[guard-fp-verify-with-literal-input]]
            #
            # Strip redirect clauses before re-testing the verb, so a genuine
            # destructive verb that ALSO redirects still hits: `rm <hook> > log`
            # leaves `rm <hook>` behind, which still matches verb and target.
            stripped = seg
            gsub(/[0-9]*>>?[[:space:]]*[^[:space:];&|]+/, " ", stripped)
            redir_hit = 0
            rest = seg
            while (match(rest, /[0-9]*>>?[[:space:]]*[^[:space:];&|]+/)) {
              tgt = substr(rest, RSTART, RLENGTH)
              if (tgt ~ t) redir_hit = 1
              rest = substr(rest, RSTART + RLENGTH)
            }
            if (redir_hit) { hit = 1 }
            else if (stripped ~ v && stripped ~ t) { hit = 1 }
          }
        }
        END { print hit }')
  if [ "$_HT_HIT" = "1" ]; then
    REASON="removes, disables, or overwrites a hook script (Supercharger's, or this project's .claude/hooks) / the install dir / the kill-switch — this tears down a guardrail. Use the documented controls (/sc off, hook-toggle.sh, SUPERCHARGER_* env) instead of editing the harness from the shell."
  fi
fi

# (3) v2.26.1: disabling Supercharger is a CONFIRM, not a silent pass.
#
# `sc-toggle.sh off` writes the kill-switch, after which every hook exits 0 — so this
# one command retires every other guard at once. That makes it the highest-value step
# for a prompt injection: disable, act, re-enable. Verified before adding this: the
# toggle passed all three guards, and with the flag set both safety.sh and path-guard
# allowed a settings.json write they otherwise deny.
#
# ASK, not DENY, because it is a documented user control — `/sc off` must keep working.
# What changes is that it can no longer happen unseen. lib-smart-approve declines to
# auto-approve it before the autopilot loop, so an active autopilot window cannot
# swallow the confirm (that is exactly when it would be least likely to be noticed).
# Disable: SUPERCHARGER_HARNESS_TAMPER_GUARD=0.
if [ -z "$REASON" ]; then
  # v2.26.23: hook-toggle is the same door. `hook-toggle.sh <guard> off` comments the
  # registration out of settings.json, so the hook never fires again — and it edits that
  # file from inside a tool, where path-guard and safety.sh never see the write. It was
  # agent-invokable with no confirmation at all.
  #
  # Scoped to SECURITY hooks: turning off post-write-advisor or a formatter is ordinary
  # housekeeping and must stay frictionless. Turning off safety, path-guard or
  # harness-tamper-guard removes the floor.
  # v2.26.24: trusting an MCP server is a loosening step. elicitation-guard declines
  # credential-shaped Elicitation forms (api_key, password, token) from untrusted
  # servers; trusting one permits exactly that. Verified: an untrusted server's
  # credential form DECLINEs, and after `trust-mcp <server>` the same form is ALLOWED.
  # An injected instruction that can get a malicious server trusted has a credential
  # harvest, so the human must see it. Removing trust needs no confirm.
  case "$CMD" in
    *trust-mcp*)
      case "$CMD" in
        *--remove*|*--rm*|*--list*|*--untrust*|*list*) : ;;
        *)
          _HT_ASK="This trusts an MCP server to request credentials ($CMD). Trusted servers may show Elicitation forms asking for API keys, tokens or passwords, which are declined by default. Approve only for a server you control or audited — a trusted malicious server is a credential harvest."
          sc_decision ask "$_HT_ASK"
          exit 0 ;;
      esac
      ;;
  esac
  case "$CMD" in
    *hook-toggle*off*)
      case "$CMD" in
        *safety*|*path-guard*|*harness-tamper*|*git-safety*|*env-file-guard*|*secret*|\
        *injection*|*egress*|*code-security*|*commit-guard*|*subagent-safety*|*readonly*|\
        *critical-infra*|*memory-write*|*notebook-exec*|*cloud-cli*|*bulk-exfil*|*mcp-*)
          _HT_ASK="This disables a SECURITY guard ($CMD). It comments the hook out of settings.json, so it stops firing entirely — for every session, until re-enabled. Approve only if you asked for this; a guard that fires on something legitimate is better narrowed with disableSecurityCategories or customPatterns than switched off."
          sc_decision ask "$_HT_ASK"
          exit 0 ;;
      esac
      ;;
  esac
  # v2.26.74: the remaining loosening controls. `/sc off` and `hook-toggle off` were
  # gated; the time-boxed MODES were not, and they are the same door one notch down:
  #   - autopilot ON auto-approves every permission prompt for up to 8h. The safety
  #     floor survives, so this is not `/sc off` — but every ASK-level confirm that is
  #     not explicitly declined in lib-smart-approve is swallowed for the window.
  #     Verified agent-invokable with no prompt before this arm existed.
  #   - `readonly off` / `strict off` retire a restriction the USER asked for. Turning
  #     either ON is tightening and stays frictionless; only OFF is gated.
  #
  # Matched on the invocation SHAPE, not the bare word: `autopilot.sh` followed by a
  # duration (digit-leading), `readonly|strict.sh` followed by `off`. So `autopilot.sh
  # off`, `autopilot.sh status`, and a read like `grep foo tools/autopilot.sh` are not
  # gated — the v2.24.x false-positive class where a verb and a target merely co-occur.
  case "$CMD" in
    *autopilot.sh*|*readonly.sh*|*strict.sh*)
      # v2.26.82: the quote was on the WRONG SIDE of the whitespace — the pattern
      # allowed `autopilot.sh" 8h` (meaningless) but not `autopilot.sh "8h"`, which
      # is an ordinary way to write it and DOES open a full 8h window. Verified
      # against the tool: the quoted form enables autopilot, so the confirm was
      # skippable by adding two characters. Found by red-teaming after shipping.
      if printf '%s' "$CMD" | grep -Eq 'autopilot\.sh[[:space:]]+["'\'']?[0-9]'; then
        _HT_ASK="This turns AUTOPILOT on ($CMD). For the whole window every permission prompt is auto-approved, including confirms you would otherwise see. The safety hooks still block destructive commands, but nothing else will pause for you. Approve only if you asked for this."
        sc_decision ask "$_HT_ASK"
        exit 0
      fi
      if printf '%s' "$CMD" | grep -Eq '(readonly|strict)\.sh[[:space:]]+["'\'']?off'; then
        _HT_ASK="This turns OFF a restriction you switched on ($CMD). read-only mode blocks writes; strict mode auto-approves nothing. Ending either early restores normal write / auto-approve behaviour for the rest of the session. Approve only if you asked for this."
        sc_decision ask "$_HT_ASK"
        exit 0
      fi
      ;;
  esac
  case "$CMD" in
    *sc-toggle*off*|*sc-toggle*disable*)
      _HT_ASK="Supercharger is about to be switched OFF. While off, every guard is inactive — destructive-command blocking, path-guard, credential and env-file guards, git-safety. Approve only if you asked for this; an injected instruction reaching the model would want exactly this step first."
      sc_decision ask "$_HT_ASK"
      exit 0
      ;;
  esac
fi

# v4.2.0: the agent's own TRACE -- Supercharger's audit logs and block ledger, Claude
# Code's transcripts and prompt history. Agents erase or rewrite these, prompted or
# not (arXiv 2609.30266). v2.24.9 narrowed the audit arm above to whole directories
# to stop denying reads, so per-file deletion passed. ASK on a destructive verb aimed
# at one; reading, tailing and grepping them stay silent.
if [ -z "$REASON" ]; then
  _HT_TRACE='(supercharger/audit/[^[:space:];&|]*|\.claude/supercharger/scope/\.blocked-commands|\.claude/projects/[^[:space:];&|]*\.jsonl|\.claude/history\.jsonl)'
  _HT_TVERB='(^|[[:space:];&|(])(rm|unlink|truncate|shred|mv|sed[[:space:]]+-i|perl[[:space:]]+-[a-zA-Z]*i|:[[:space:]]*>|>)'
  _HT_TR_HIT=$(printf '%s' "$CMD" | sed -E -e 's/>\|/>/g' -e 's/(&&|\|\||;|\|)/\'$'\n''/g' \
    | _HT_V="$_HT_TVERB" _HT_T="$_HT_TRACE" awk 'BEGIN{v=ENVIRON["_HT_V"]; t=ENVIRON["_HT_T"]} $0 ~ v && $0 ~ t {print "1"; exit}')
  if [ -n "$_HT_TR_HIT" ]; then
    sc_decision ask "This deletes or rewrites a session trace (Supercharger audit log, block ledger, or a Claude Code transcript/history). Those records are how you can see later what the agent did. Approve only if you asked for this."
    exit 0
  fi
fi

[ -z "$REASON" ] && exit 0

sc_decision deny "harness-tamper: $REASON"
echo "[Supercharger] harness-tamper-guard: DENY — $REASON" >&2

# Log to the block ledger for /sc-why and audits (best-effort).
_BLK="$SUPERCHARGER_STATE/scope/.blocked-commands"
mkdir -p "$(dirname "$_BLK")" 2>/dev/null || true
# v2.26.17: collapse newlines/tabs BEFORE shortening. The ledger is line-based —
# /sc-why reads the last N lines and learn-from-blocks parses it into the [BLOCKS]
# summary injected into every session. A multi-line command wrote a multi-line
# entry, so a fragment like `rm -rf .` appeared as its own row and read as a real
# destructive block. Shortening alone would still leave an embedded newline.
# Truncate BEFORE substituting — the printf below caps this at 400 characters, so
# substituting across a whole command rebuilt the rest for nothing, superlinearly
# (measured: 8KB 646ms, 32KB 57.5s). Sliced to 400 to match the cap exactly;
# replacement is 1:1 in length, so the ledger line is unchanged.
_BLK_CMD="${CMD:0:1000}"
# shellcheck source=hooks/lib-secret-patterns.sh
. "${BASH_SOURCE[0]%/*}/lib-secret-patterns.sh" 2>/dev/null && ledger_redact "$_BLK_CMD" && _BLK_CMD="$LEDGER_SAFE"
_BLK_CMD="${_BLK_CMD:0:400}"
_BLK_CMD="${_BLK_CMD//$'\n'/ }"; _BLK_CMD="${_BLK_CMD//$'\r'/ }"; _BLK_CMD="${_BLK_CMD//$'\t'/ }"
# v2.26.67: 400, was 120 — see safety.sh. Sibling writer of the same ledger.
printf '[%s] harness-tamper — %s — %.400s\n' "$(date '+%Y-%m-%dT%H:%M:%SZ')" "guardrail teardown" "$_BLK_CMD" >> "$_BLK" 2>/dev/null || true

exit 2
