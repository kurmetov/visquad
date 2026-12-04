#!/bin/bash
# put() delivers Enter while the pane is in tree-mode; idle() treats status shell without a turn as free. bash test/put.sh
set -eu
vq=$(cd "$(dirname "$0")/.." && pwd)/visquad
H=$(mktemp -d); T=vqtest$$
# isolated tmux: never talk to the user's server
export TMUX_TMPDIR="$H/tmux"; mkdir -p "$TMUX_TMPDIR"; unset TMUX TMUX_PANE || true
trap 'tmux kill-server 2>/dev/null; rm -rf "$H"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
tmux new-session -d -s "$T" "cat > $H/out"
tmux choose-tree -t "=$T:"
[ "$(tmux display -p -t "=$T:" '#{pane_in_mode}')" = 1 ] || fail "pane is not in a mode"
eval "$(sed -n '/^put() {/,/^}/p' "$vq")"
put "$T" "hello"; command sleep 0.5
grep -q hello "$H/out" || fail "text did not arrive"
[ "$(tmux display -p -t "=$T:" '#{pane_in_mode}')" = 0 ] || fail "mode not left"
eval "$(sed -n '/^in_turn() /p;/^idle() {/,/^}/p' "$vq")"
SESS=$H; export SESS; cpid() { echo 1; }; apid() { return 1; }; sleep() { :; }
echo '{"status":"shell"}' > "$H/1.json"
idle "$T"; echo "ok: put and idle(shell)"
