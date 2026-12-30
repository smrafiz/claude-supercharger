#!/usr/bin/env bash
# Sourced by the test files with split-reading rows. Needs REPO_DIR and helpers.sh.
# split_rows <hook[,hook]> <<'PY' .. ROWS = [(id, command, want), ..] .. PY   (tests/lib-split-rows.py)
split_rows() {
  local _got _want _hook _id _n=0 _out
  _out=$(python3 "$(dirname "${BASH_SOURCE[0]}")/lib-split-rows.py" "$REPO_DIR" "$BASH" "$1")
  while IFS=$'\t' read -r _got _want _hook _id; do
    _want="${_want%$'\r'}"; _id="${_id%$'\r'}"
    [ -n "$_hook" ] || continue
    _n=$((_n + 1))
    begin_test "split: $_hook ${SPLIT_LABEL:-}$_id: $_want"
    [ "$_got" = "$_want" ] && pass || fail "got $_got"
  done <<< "$_out"
  begin_test "split: ${SPLIT_LABEL:-}$1 rows ran"
  [ "$_n" -gt 0 ] && pass || fail "no row ran"
}
