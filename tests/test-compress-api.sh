#!/usr/bin/env bash
# tools/compress/compress.py API path: it overwrites the user's file, so only a
# complete text reply may reach disk. A stub `anthropic` module stands in for the
# SDK (no network, no real key).
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

D=$(mktemp -d)
mkdir -p "$D/stub" "$D/bin"
# STUB_REPLIES: JSON list of [stop_reason, [[block type, text], ...]], one per call.
cat > "$D/stub/anthropic.py" <<'PY'
import json, os
from types import SimpleNamespace as NS

class Anthropic:
    def __init__(self, api_key=None):
        self.messages = self

    def create(self, model, max_tokens, messages):
        log = os.environ['STUB_LOG']
        n = sum(1 for _ in open(log)) if os.path.exists(log) else 0
        with open(log, 'a') as f:
            f.write('%s %d\n' % (model, max_tokens))
        stop, blocks = json.loads(os.environ['STUB_REPLIES'])[n]
        content = [NS(type=t, text=v) if t == 'text' else NS(type=t, thinking=v)
                   for t, v in blocks]
        return NS(stop_reason=stop, content=content)
PY
# If the stub were skipped, the CLI fallback must not reach a real `claude`.
printf '#!/bin/sh\nexit 1\n' > "$D/bin/claude"; chmod +x "$D/bin/claude"

ORIG=$'# Notes\n\nThe deploy script is in the tools folder of the repository.'
# compress <replies json>: runs the tool on a fresh file; sets RC and OUT.
compress() {
  rm -f "$D/notes.md" "$D/notes.original.md" "$D/log"
  printf '%s\n' "$ORIG" > "$D/notes.md"
  OUT=$(cd "$REPO_DIR" && env -u SUPERCHARGER_MODEL PATH="$D/bin:$PATH" PYTHONPATH="$D/stub" \
    PYTHONDONTWRITEBYTECODE=1 ANTHROPIC_API_KEY=dummy STUB_LOG="$D/log" STUB_REPLIES="$1" \
    python3 -m tools.compress "$D/notes.md" 2>&1)
  RC=$?
}
untouched() { [ "$(cat "$D/notes.md")" = "$ORIG" ] && [ ! -e "$D/notes.original.md" ]; }
# refused <error text>: non-zero, that error, original file intact, no backup left.
refused() {
  if [ "$RC" -ne 0 ] && printf '%s' "$OUT" | grep -q "$1" && untouched; then pass
  else fail "rc=$RC file=$(cat "$D/notes.md") out=$(printf '%s' "$OUT" | tail -1)"; fi
}

echo "=== compress API reply handling ==="

begin_test "compress-api: a thinking block then text writes the text"
compress '[["end_turn", [["thinking", "hmm"], ["text", "# Notes\n\nDeploy script in tools folder."]]]]'
[ "$RC" -eq 0 ] && [ "$(tr -d '\r' < "$D/notes.md")" = $'# Notes\n\nDeploy script in tools folder.' ] \
  && pass || fail "rc=$RC out=$(printf '%s' "$OUT" | tail -1)"

begin_test "compress-api: default model is claude-sonnet-5-6 with max_tokens 16000"
[ "$(cat "$D/log")" = "claude-sonnet-5-6 16000" ] && pass || fail "sent: $(cat "$D/log")"

begin_test "compress-api: only a thinking block is an error, file unchanged"
compress '[["end_turn", [["thinking", "hmm"]]]]'
refused 'RuntimeError: Claude response unusable: no text'

begin_test "compress-api: a refusal is an error, file unchanged"
compress '[["refusal", [["text", "I cannot help with that."]]]]'
refused 'RuntimeError: Claude response unusable: stop_reason=refusal'

begin_test "compress-api: a truncated reply is an error, file unchanged"
compress '[["max_tokens", [["text", "# Notes\n\nDeploy"]]]]'
refused 'RuntimeError: Claude response unusable: stop_reason=max_tokens'

begin_test "compress-api: a truncated fix pass restores the original"
# The first reply drops the heading, so it is on disk when the fix call fails.
compress '[["end_turn", [["text", "Deploy script in tools."]]], ["max_tokens", [["text", "# No"]]]]'
refused 'RuntimeError: Claude response unusable: stop_reason=max_tokens'

begin_test "compress-api: empty output from the claude CLI is an error, file unchanged"
# No heading in the file: nothing for the validator to miss, so empty output used to pass.
# subprocess.run is stubbed: Windows Python cannot start a shell script named claude.
rm -f "$D/notes.md" "$D/notes.original.md"
ORIG='The deploy script is in the tools folder of the repository.'
printf '%s\n' "$ORIG" > "$D/notes.md"
OUT=$(cd "$REPO_DIR" && env -u ANTHROPIC_API_KEY PYTHONDONTWRITEBYTECODE=1 python3 -c '
import runpy, subprocess, sys
subprocess.run = lambda *a, **k: subprocess.CompletedProcess(a, 0, "", "")
runpy.run_module("tools.compress", run_name="__main__", alter_sys=True)' "$D/notes.md" 2>&1); RC=$?
refused 'RuntimeError: Claude response unusable: no text'

begin_test "compress-api: a restore puts back the exact bytes (CRLF, non-UTF-8)"
ORIG=$'# Notes\r\n\r\nThe deploy script is in the caf\351 folder of the repository.\r'
compress '[["end_turn", [["text", "Deploy script."]]], ["max_tokens", [["text", "# No"]]]]'
printf '%s\n' "$ORIG" > "$D/want"
[ "$RC" -ne 0 ] && grep -q '^claude' "$D/log" && cmp -s "$D/want" "$D/notes.md" && pass \
  || fail "rc=$RC $(od -c "$D/notes.md" | head -4)"

rm -rf "$D"
report
