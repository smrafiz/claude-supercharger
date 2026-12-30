#!/usr/bin/env bash
# The second pass (cmd-normalize.sh sc_extra_pass): commands the released splitter missed are judged
# after the verdict, so no released ask or deny, its text or its record can be lost. Payloads and
# literal expected verdicts are in tests/lib-extra-pass-rows.py.
REPO_DIR="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
source "$(dirname "${BASH_SOURCE[0]}")/helpers.sh"

echo "=== Second pass: verdict, text and records ==="

for _g in asks shapes fail limits; do
  _out=$(python3 "$(dirname "${BASH_SOURCE[0]}")/lib-extra-pass-rows.py" "$REPO_DIR" "$BASH" "$_g")
  _n=0
  while IFS=$'\t' read -r _ok _name _why; do
    [ -n "$_ok" ] || continue
    _n=$((_n + 1))
    begin_test "second pass: ${_name%$'\r'}"
    [ "${_ok}" = ok ] && pass || fail "${_why%$'\r'}"
  done <<< "$_out"
  begin_test "second pass: $_g rows ran"
  [ "$_n" -gt 8 ] && pass || fail "only $_n rows"
done

report
