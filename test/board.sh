#!/bin/sh
# The visquad board without agents: done conditions, dependencies, path overlap, statuses. sh test/board.sh
set -eu
tp=$(cd "$(dirname "$0")/.." && pwd)/visquad
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export VISQUAD_STATE="$TMP/state"
# isolated tmux: the board asks tmux about owners; never talk to the user's server
export TMUX_TMPDIR="$TMP/tmux"; mkdir -p "$TMUX_TMPDIR"; unset TMUX TMUX_PANE || true
repo=$TMP/repo; mkdir -p "$repo"
fail() { echo "FAIL: $*"; "$tp" board; exit 1; }

"$tp" card add nocheck -r "$repo" 'no condition' 2>/dev/null && fail "card without a condition accepted"
"$tp" card add base -r "$repo" -p src/geom -c 'test -f base.ok' -c 'grep -q 42 base.ok' 'shared part' >/dev/null
"$tp" card add top -r "$repo" -n base -c true 'on top of the shared part' >/dev/null
"$tp" card add side -r "$repo" -p src/geom/arc -c true 'same corner' >/dev/null
"$tp" card add free -r "$repo" -p src/geometry -c true 'sibling directory, not nested' >/dev/null
"$tp" card add base -r "$repo" -c true x 2>/dev/null && fail "duplicate id accepted"

"$tp" board | grep -q '^todo  *top .*needs base' || fail "top does not wait for base"
"$tp" card base taken >/dev/null
"$tp" board | grep -q '^todo  *side .*src/geom/arc held by base' || fail "path overlap not shown"
"$tp" board | grep -q '^todo  *free .*ready' || fail "src/geometry treated as inside src/geom"
"$tp" card run side 2>/dev/null && fail "run took a blocked card"

# conditions: review and done are refused until the commands exit 0
"$tp" card base review 'abc' >/dev/null 2>&1 && fail "review without met conditions"
echo 41 > "$repo/base.ok"
"$tp" card check base | grep -q '1 of 2' || fail "check does not count conditions"
"$tp" card is base taken || fail "status moved with unmet conditions"
echo 42 > "$repo/base.ok"
"$tp" card base review 'abc123 | a/b & \1' >/dev/null || fail "review with met conditions"
grep -q '^\$ grep -q 42 base.ok' "$VISQUAD_STATE/cards/base.log" || fail "no conditions log"
"$tp" card base done >/dev/null || fail "done"
"$tp" card is base 'done' || fail "is base done"
"$tp" card show base | grep -qF 'result: abc123 | a/b & \1' || fail "result mangled"
"$tp" card show base | grep -q '^shared part$' || fail "text mangled"
"$tp" board | grep -q '^todo  *top .*ready' || fail "top not ready after done"
"$tp" card base wat 2>/dev/null && fail "bad status accepted"
echo ok
