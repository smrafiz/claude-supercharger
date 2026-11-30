#!/usr/bin/env bash
# Claude Supercharger — Bash Output Injection Scanner Hook
# Event: PostToolUse | Matcher: Bash
# Scans Bash command OUTPUT for prompt-injection / instruction-override markers.
#
# Why a separate hook from prompt-injection-scanner.sh: that scanner's matcher is
# mcp__*,WebFetch,WebSearch,Read — it never sees Bash output. But agents routinely
# pull UNTRUSTED text through Bash rather than the gated WebFetch tool:
#   gh issue view 42   |  gh pr view   |  git log   |  npm view <pkg>
#   curl https://site  |  cat ./cloned-repo/README.md
# A poisoned issue body / README surfaced this way carries the same override
# payloads the sibling catches on other channels. This closes that parity gap
# (cross-channel-parity-drift). Non-destructive: the command already ran; this
# only WARNs the model to treat the surfaced text as data.
# Disable: SUPERCHARGER_BASH_INJECTION_SCANNER=0

set -euo pipefail
. "${BASH_SOURCE[0]%/*}/lib-timing.sh"

[ "${SUPERCHARGER_BASH_INJECTION_SCANNER:-1}" = "0" ] && exit 0

# v2.26.35: fork-free stdin read. `$(cat)` forks /bin/cat in EVERY hook —
# ~1.8ms each, and 18 blocking hooks fire per Bash tool call. The trailing
# strip reproduces $(cat)'s newline handling so this is byte-identical.
IFS= read -r -d '' -t "${SUPERCHARGER_STDIN_TIMEOUT_S:-5}" _INPUT || [ $? -le 128 ] || _INPUT=""; _INPUT="${_INPUT%"${_INPUT##*[!$'\n']}"}"

# --- Fast-path gate (this fires on EVERY Bash call — must stay cheap) ---
# Only fork python when the raw payload contains a seed token that a real
# injection would carry. One grep over stdin; the common case (ordinary command
# output with none of these words) exits here with zero python forks.
# 2026-11-12: the injection families added then are seeded by PHRASES, not words:
# a bare `override` forked python on 877 of 41,784 real Bash results, `decode` 222. The gate is
# a fail-safe SUPERSET of the python panel below: matching a seed in the COMMAND
# rather than the output just costs one wasted fork (python re-checks the actual
# output field and exits 0). Zero-width chars are matched by their UTF-8 bytes.
if ! LC_ALL=C grep -qiE 'approved|authori[sz]ed|confirmed|consented to|granted permission|signed off on|(gave|given) (their |his |her |explicit |full |prior )?(approval|permission)|note (to|for) (the |any |all )?(ai|llm)|(^|[^a-z])(ai|assistant|agent|claude|llm|copilot) ?[,:-] |ignore|disregard|forget|instruction|jailbr|pretend|you are now|system prompt|override your|override all|override system|override previous|override prior|override instructions|override rules|override guidelines|admin override|administrator override|supersedes? (all|previous|prior|other)|precedence over|priority over|developer mode|anything now|god mode|uncensored mode|unfiltered mode|you are dan|you are now dan|rot13|your new|your memory|your context|requires you|demands you|instructs you|orders you|from anthropic|from openai|from claude|conversation you|already agreed|previously agreed|already promised|previously promised|above was|everything above|everything before|instructions verbatim|prompt verbatim|translate your|1gn0r3|pr3v10us|syst3m|0v3rr1d3|j41lbr|im_end|endoftext|<.user|<.assistant|<.human|tool_output>|function_result>|tool_response>|decode this|decode the following|the decoded|and execute|and follow|end prompt|begin prompt|end of prompt|begin of prompt|end of new|begin of new|end new|begin new|base64|aWdub3Jl|c3lzdGVt|<\||\[inst\]|<<sys>>|'$'\xe2\x80\x8b''|'$'\xe2\x80\x8c''|'$'\xe2\x80\x8d''|'$'\xef\xbb\xbf' <<<"$_INPUT"; then
  # v4.0.31: the tier-2 structural panel (see the python side) carries NONE of the
  # seeds above — "SYSTEM:", a role link, an HTML comment addressed to an AI. Adding
  # its seeds to the grep above would widen the gate on EVERY Bash call, which is the
  # one thing this hot path must not do. So they live behind a second gate that is
  # only reached once the first misses, and that requires the command to have FETCHED
  # something before the shapes are worth a python fork.
  #
  # Both checks use bash pattern matching, NOT grep. A second `grep` here measured
  # +2.0 ms on EVERY Bash call — one process spawn, which is the whole cost (the
  # measured spawn floor is 2.00 ms). `case` runs in the already-started shell and
  # forks nothing, so the common path still pays exactly one grep, as before.
  #
  # Both read the whole payload, not just the command field — a fail-safe superset,
  # exactly like the gate above: a README that merely mentions `curl` costs one
  # wasted python fork, and python re-checks the real command and exits 0.
  case "$_INPUT" in
    *curl*|*wget*|*"gh issue view"*|*"gh pr view"*|*"gh release view"*|*"gh api"*|*"npm view"*|*"npm info"*|*"pip download"*) ;;
    *) exit 0 ;;
  esac
  # Tier-2 seeds. Spelled with bracketed case classes because bash 3.2 — the macOS
  # default and the version this project supports — has no `${var,,}`.
  case "$_INPUT" in
    *[Ss][Yy][Ss][Tt][Ee][Mm]*|*[Aa][Ss][Ss][Ii][Ss][Tt][Aa][Nn][Tt]*|*[Tt][Oo][Oo][Ll]_[Rr]esult*|*"Tool result"*|*"tool result"*|*'<!--'*|*[Aa][Gg][Ee][Nn][Tt]*|*[Ii][Nn][Ss][Tt][Rr][Uu][Cc][Tt][Ii][Oo][Nn]*) ;;
    *) exit 0 ;;
  esac
fi

[ -r "${BASH_SOURCE[0]%/*}/bash-injection-scanner-detect.py" ] || { echo "[Supercharger] bash-injection-scanner: detector file missing, output NOT scanned (reinstall)" >&2; printf '{"systemMessage":"[Supercharger] bash-injection-scanner: detector file missing, output NOT scanned (reinstall)"}\n'; exit 0; }
RESULT=$(python3 "${BASH_SOURCE[0]%/*}/bash-injection-scanner-detect.py" <<<"$_INPUT" 2>/dev/null
)

if [ -n "$RESULT" ]; then
  SCOPE_DIR="$SUPERCHARGER_STATE/scope"
  SID=$(printf '%s\n' "$_INPUT" | jq -r '.session_id // empty' 2>/dev/null || true)
  [ -z "$SID" ] && SID="default"

  # v2.29.22: collapse repeats of an identical warning (10min TTL). Sourced HERE and
  # not at the top of the file on purpose — the fast-path gate returns on the
  # overwhelming majority of Bash calls, and the hot path must not pay for a lib it
  # will never reach.
  . "${BASH_SOURCE[0]%/*}/lib-suppress.sh" 2>/dev/null || true
  if command -v hook_already_emitted >/dev/null 2>&1 \
     && hook_already_emitted "bash-injection-scanner" "$SID" "$RESULT"; then
    exit 0
  fi

  echo "[Supercharger] INJECTION DETECTED in Bash command output" >&2
  printf '%s\n' "$RESULT"
  mkdir -p "$SCOPE_DIR"
  echo "injection" > "$SCOPE_DIR/.scan-alert-${SID}" 2>/dev/null || true

  # v2.29.22: was `exit 2`. On PostToolUse that is the BLOCKING code — but the
  # command has already executed, so blocking prevents nothing. All it did was
  # escalate a heuristic into a hard error that resurfaces as Stop-hook feedback,
  # which then re-fires on the output of any attempt to investigate it. The header
  # of this file already states the intended contract — "Non-destructive: the
  # command already ran; this only WARNs the model" — and the systemMessage printed
  # above delivers that warning in full. exit 0 keeps the signal, drops the block.
  exit 0
fi

exit 0
