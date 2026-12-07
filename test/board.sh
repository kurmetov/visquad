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

# a long result does not blow up the board; --repo: only its repo (also from its worktree), --compact: without done
"$tp" card top done "$(printf 'x%.0s' $(seq 5000))" >/dev/null
"$tp" board | awk 'length > 300 { exit 1 }' || fail "a long result blew up the board lines"
other=$TMP/other; mkdir -p "$other"
"$tp" card add alien -r "$other" -c true 'another repo' >/dev/null
"$tp" board | grep -q alien || fail "alien missing from the full board"
"$tp" board --repo "$repo" | grep -q alien && fail "--repo showed another repo"
"$tp" board --repo "$repo" | grep -q '^done  *base' || fail "--repo lost its own cards"
git -C "$repo" init -q && git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m i
git -C "$repo" worktree add -q "$repo/.claude/worktrees/w" 2>/dev/null
"$tp" board --repo "$repo/.claude/worktrees/w" | grep -q '^done  *base' || fail "--repo from a worktree missed the repo"
"$tp" board --compact | grep -q '^done' && fail "--compact showed done"

# taken by hand: the owner is the calling claude (here the pid of this test, like claude outside tmux)
mkdir -p "$TMP/home/.claude/sessions"; echo '{}' > "$TMP/home/.claude/sessions/$$.json"
HOME=$TMP/home "$tp" card free taken >/dev/null
"$tp" card show free | grep -q "^owner: pid$$\$" || fail "taken did not record the owner"
"$tp" board | grep -q "^taken  *free  *pid$$ working" || fail "the board does not see a live owner"

# Stop hook: an agent holding a taken card ended its turn - one nudge; not with stop_hook_active, not when parked
tmux new-session -d -s nud 'sleep 60'; pane=$(tmux display -p -t nud '#{pane_id}')
"$tp" card add nud -r "$repo" -c true 'nudge' >/dev/null && "$tp" card nud taken >/dev/null
sed -i 's/^owner: .*/owner: nud/' "$VISQUAD_STATE/cards/nud.md"
echo '{}' | TMUX_PANE=$pane "$tp" hook stop | grep -q '"decision":"block".*nud' || fail "no nudge with a taken card"
[ -z "$(echo '{"stop_hook_active":true}' | TMUX_PANE=$pane "$tp" hook stop)" ] || fail "nudge loop"
mkdir -p "$VISQUAD_STATE/auto"; echo true > "$VISQUAD_STATE/auto/nud.park"
[ -z "$(echo '{}' | TMUX_PANE=$pane "$tp" hook stop)" ] || fail "nudge while parked"
tmux kill-server

# lock: a first-come queue, 0 = no limit, the limit expires
"$tp" lock q >/dev/null
"$tp" lock q 0 > "$TMP/a.out" 2>&1 & a=$!
sleep 1
"$tp" lock q 0 > "$TMP/b.out" 2>&1 & b=$!
sleep 1
"$tp" lock q 1 2>/dev/null && fail "lock taken while held"
"$tp" unlock q >/dev/null
wait $a || fail "the first in the queue did not take the lock"
kill -0 $b 2>/dev/null || fail "the second jumped the queue"
"$tp" unlock q >/dev/null; wait $b || fail "the second did not take it after the first"
"$tp" unlock q >/dev/null
echo ok
