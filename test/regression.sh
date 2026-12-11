#!/usr/bin/env bash
# Regression suite for visquad: msg, ask, auto, hooks, security, races, board, park, revive, locks.
# Runs on an isolated tmux server, HOME, and VISQUAD_STATE. bash test/regression.sh
set -euo pipefail

tp=$(realpath "$(dirname "$0")/../visquad")
TMP=$(mktemp -d)
export VISQUAD_STATE="$TMP/state"
export HOME="$TMP/home"
# tmux safety: visquad and this test only ever reach the private server under $TMP
export TMUX_TMPDIR="$TMP/tmux"
unset TMUX TMUX_PANE || true
SOCK="$TMUX_TMPDIR/tmux-$(id -u)/default"
T() { env -u TMUX tmux -S "$SOCK" "$@"; }

mkdir -p "$TMUX_TMPDIR/tmux-$(id -u)" "$TMP/bin" "$TMP/repo" "$TMP/home/.claude/sessions"
chmod 700 "$TMUX_TMPDIR/tmux-$(id -u)"
extra_pids=()
cleanup() {
  local p wf
  T kill-server 2>/dev/null || true
  if [ -d "$VISQUAD_STATE/auto" ]; then
    for wf in "$VISQUAD_STATE/auto"/*.watch; do
      [ -f "$wf" ] && kill "$(cat "$wf" 2>/dev/null || true)" 2>/dev/null || true
    done
  fi
  for p in "${extra_pids[@]:-}"; do
    [ -n "$p" ] && kill "$p" 2>/dev/null || true
  done
  rm -rf "$TMP"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
wait_for_file() {
  local f=$1
  for _ in $(seq 40); do [ -s "$f" ] && return 0; sleep 0.1; done
  return 1
}

# Mock claude binary: supports headless JSON RPC (--output-format json) and interactive tmux mode
cat > "$TMP/bin/claude" <<'EOF'
#!/bin/bash
set -eu
printf '%s\n' "$@" > "${MOCK_CLAUDE_LOG:?}"
json=0
resume=
while [ $# -gt 0 ]; do
  case $1 in
    --output-format) [ "${2:-}" = json ] && json=1; shift 2 ;;
    --resume) resume=${2:-}; shift 2 ;;
    *) shift ;;
  esac
done
if [ "$json" = 1 ]; then
  sid=${resume:-claude-sid-1}
  res="claude-ok:${resume:-new}"
  jq -nc --arg sid "$sid" --arg res "$res" '{type:"result",session_id:$sid,result:$res}'
  exit 0
fi
sleep 300
EOF
chmod +x "$TMP/bin/claude"

# Mock agy binary (direct #!/bin/bash so comm is "agy"): supports headless JSON RPC and interactive mode
cat > "$TMP/bin/agy" <<'EOF'
#!/bin/bash
set -eu
printf '%s\n' "$@" > "${MOCK_AGY_LOG:?}"
json=0
resume=
while [ $# -gt 0 ]; do
  case $1 in
    --output-format) [ "${2:-}" = json ] && json=1; shift 2 ;;
    --resume) resume=${2:-}; shift 2 ;;
    *) shift ;;
  esac
done
if [ "$json" = 1 ]; then
  sid=${resume:-agy-sid-1}
  res="agy-ok:${resume:-new}"
  jq -nc --arg sid "$sid" --arg res "$res" \
    '{session_id:$sid,conversation_id:$sid,sessionId:$sid,conversationId:$sid,response:$res}'
  exit 0
fi
sleep 300
EOF
chmod +x "$TMP/bin/agy"

export PATH="$TMP/bin:$PATH"
export MOCK_CLAUDE_LOG="$TMP/claude.args"
export MOCK_AGY_LOG="$TMP/agy.args"

git -C "$TMP/repo" init -q -b main

# ---------------------------------------------------------------------------
# 1. visquad msg to orch (short + >2.5 KB blob spill) + visquad inbox --dump orch
# ---------------------------------------------------------------------------
T new-session -d -s orch "cat > '$TMP/orch.stdin'"
sleep 0.2
"$tp" msg orch "short hello" >/dev/null
grep -qE '^[0-9]{2}:[0-9]{2}:[0-9]{2} \[.+ -> orch\] short hello$' "$VISQUAD_STATE/inbox/orch" \
  || fail "1: short msg missing or malformed in inbox/orch"

{ printf '%02600d' 0 | tr 0 x; printf '\nBIG_PAYLOAD_TAIL_MARKER\n'; } > "$TMP/big.txt"
"$tp" msg orch "$TMP/big.txt" >/dev/null
blob=$(sed -n 's/.*\[full: \([^]]*\)\].*/\1/p' "$VISQUAD_STATE/inbox/orch" | tail -1)
[ -n "$blob" ] || fail "1: >2.5KB msg did not spill to [full: <path>]"
[[ "$blob" == "$VISQUAD_STATE/inbox/blobs/"*.md ]] || fail "1: unexpected blob path: $blob"
[ -f "$blob" ] || fail "1: blob file missing: $blob"
grep -q 'BIG_PAYLOAD_TAIL_MARKER' "$blob" || fail "1: blob truncated or missing payload"

dump=$("$tp" inbox --dump orch)
grep -q 'short hello' <<<"$dump" || fail "1: inbox --dump missing short msg"
grep -q '\[full: ' <<<"$dump" || fail "1: inbox --dump missing blob reference"
sleep 0.3
[ ! -s "$TMP/orch.stdin" ] || fail "1: msg typed into orch pane: $(cat "$TMP/orch.stdin")"

# ---------------------------------------------------------------------------
# 2. visquad ask (mock claude & agy): turn 1 creates thread, turn 2 --resume, --ls, --rm
# ---------------------------------------------------------------------------
: > "$MOCK_CLAUDE_LOG"
out=$("$tp" ask t-claude -b claude -m sonnet "first question")
[ "$out" = "claude-ok:new" ] || fail "2: ask claude turn 1 output: $out"
[ -f "$VISQUAD_STATE/threads/t-claude" ] || fail "2: thread file not created for t-claude"
grep -q 'claude-sid-1' "$VISQUAD_STATE/threads/t-claude" || fail "2: thread file missing claude sid"
grep -qx -- '--model' "$MOCK_CLAUDE_LOG" && grep -qx 'sonnet' "$MOCK_CLAUDE_LOG" || fail "2: ask claude missing --model"
! grep -qx -- '--resume' "$MOCK_CLAUDE_LOG" || fail "2: ask claude passed --resume on turn 1"

: > "$MOCK_CLAUDE_LOG"
out=$("$tp" ask t-claude "second question")
[ "$out" = "claude-ok:claude-sid-1" ] || fail "2: ask claude turn 2 output: $out"
grep -qx -- '--resume' "$MOCK_CLAUDE_LOG" && grep -qx 'claude-sid-1' "$MOCK_CLAUDE_LOG" \
  || fail "2: ask claude turn 2 did not pass --resume claude-sid-1"

: > "$MOCK_AGY_LOG"
out=$("$tp" ask t-agy --agy -m gemini-4 "agy first")
[ "$out" = "agy-ok:new" ] || fail "2: ask agy turn 1 output: $out"
[ -f "$VISQUAD_STATE/threads/t-agy" ] || fail "2: thread file not created for t-agy"
grep -q 'agy-sid-1' "$VISQUAD_STATE/threads/t-agy" || fail "2: thread file missing agy sid"
grep -qx -- '--model' "$MOCK_AGY_LOG" && grep -qx 'gemini-4' "$MOCK_AGY_LOG" || fail "2: ask agy missing --model"
! grep -qx -- '--resume' "$MOCK_AGY_LOG" || fail "2: ask agy passed --resume on turn 1"

: > "$MOCK_AGY_LOG"
out=$("$tp" ask t-agy -b agy "agy second")
[ "$out" = "agy-ok:agy-sid-1" ] || fail "2: ask agy turn 2 output: $out"
grep -qx -- '--resume' "$MOCK_AGY_LOG" && grep -qx 'agy-sid-1' "$MOCK_AGY_LOG" \
  || fail "2: ask agy turn 2 did not pass --resume agy-sid-1"

ls_out=$("$tp" ask --ls)
grep -q 't-claude' <<<"$ls_out" && grep -q 't-agy' <<<"$ls_out" || fail "2: ask --ls missing threads: $ls_out"
"$tp" ask --rm t-claude >/dev/null
[ ! -e "$VISQUAD_STATE/threads/t-claude" ] || fail "2: ask --rm did not delete t-claude"
! "$tp" ask --ls | grep -q 't-claude' || fail "2: t-claude still listed after --rm"
"$tp" ask --rm t-agy >/dev/null
[ ! -e "$VISQUAD_STATE/threads/t-agy" ] || fail "2: ask --rm did not delete t-agy"

# ---------------------------------------------------------------------------
# 3. visquad auto: default 200000, k/K suffix, +100k bump clears .asked, ask non-blocking
# ---------------------------------------------------------------------------
"$tp" auto orch ask >/dev/null
[ "$(cat "$VISQUAD_STATE/auto/orch")" = "ask 200000" ] || fail "3: default ask threshold not 200000: $(cat "$VISQUAD_STATE/auto/orch")"
"$tp" auto worker-auto on >/dev/null
[ "$(cat "$VISQUAD_STATE/auto/worker-auto")" = "200000" ] || fail "3: default on threshold not 200000"

tr_claude="$TMP/tr-claude-220k.jsonl"
printf '%s\n' '{"type":"assistant","message":{"model":"claude-opus-4-6","usage":{"input_tokens":150000,"cache_read_input_tokens":70000,"cache_creation_input_tokens":0}}}' > "$tr_claude"
orch_pane=$(T list-panes -t =orch: -F '#{pane_id}')
: > "$VISQUAD_STATE/inbox/orch"
rm -f "$VISQUAD_STATE/auto/orch.asked"
res=$(TMUX_PANE=$orch_pane "$tp" hook stop <<<"{\"cwd\":\"$TMP/repo\",\"transcript_path\":\"$tr_claude\",\"stop_hook_active\":false}")
[ -z "$res" ] || fail "3: claude ask mode blocked turn: $res"
[ -f "$VISQUAD_STATE/auto/orch.asked" ] || fail "3: claude ask mode did not create .asked"
[ -s "$VISQUAD_STATE/inbox/orch" ] || fail "3: claude ask mode did not write notice to inbox/orch"

# agy ask mode returns {} + creates .asked + writes inbox
T new-session -d -s orch-agy sleep 300
orch_agy_pane=$(T list-panes -t =orch-agy: -F '#{pane_id}')
"$tp" auto orch-agy ask >/dev/null
tr_agy="$TMP/tr-agy-210k.jsonl"
printf '%s\n' '{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":150000,"cache_read_tokens":60000}' > "$tr_agy"
res=$(TMUX_PANE=$orch_agy_pane "$tp" hook agy-stop <<<"{\"cwd\":\"$TMP/repo\",\"conversationId\":\"cid-oa\",\"transcriptPath\":\"$tr_agy\",\"continuationActive\":false}")
[ "$res" = '{}' ] || fail "3: agy ask mode did not return {}: $res"
[ -f "$VISQUAD_STATE/auto/orch-agy.asked" ] || fail "3: agy ask mode did not create .asked"
[ -s "$VISQUAD_STATE/inbox/orch-agy" ] || fail "3: agy ask mode did not write notice to inbox/orch-agy"

"$tp" auto orch 350k >/dev/null
[ "$(cat "$VISQUAD_STATE/auto/orch")" = "ask 350000" ] || fail "3: 350k did not preserve ask: $(cat "$VISQUAD_STATE/auto/orch")"
touch "$VISQUAD_STATE/auto/orch.asked"
"$tp" auto orch +100k >/dev/null
[ "$(cat "$VISQUAD_STATE/auto/orch")" = "ask 450000" ] || fail "3: +100k did not bump to ask 450000: $(cat "$VISQUAD_STATE/auto/orch")"
[ ! -e "$VISQUAD_STATE/auto/orch.asked" ] || fail "3: +100k did not clear .asked"

"$tp" auto worker-auto +50K >/dev/null
[ "$(cat "$VISQUAD_STATE/auto/worker-auto")" = "250000" ] || fail "3: +50K did not preserve on mode: $(cat "$VISQUAD_STATE/auto/worker-auto")"

# ---------------------------------------------------------------------------
# 4. wait_alert on agy-status reviewing does NOT type into orch pane + empty session guard
# ---------------------------------------------------------------------------
T new-session -d -s child1 sleep 300
child1_pane=$(T list-panes -t =child1: -F '#{pane_id}')
mkdir -p "$VISQUAD_STATE/parent"
echo orch > "$VISQUAD_STATE/parent/child1"
: > "$VISQUAD_STATE/inbox/orch"
: > "$TMP/orch.stdin"
TMUX_PANE=$child1_pane "$tp" hook agy-status <<EOF
{"cwd":"$TMP/repo","conversation_id":"cid-c1","agent_state":"reviewing"}
EOF
grep -q 'child1' "$VISQUAD_STATE/inbox/orch" || fail "4: wait_alert did not write to inbox/orch"
sleep 0.4
[ ! -s "$TMP/orch.stdin" ] || fail "4: wait_alert typed into orch pane: $(cat "$TMP/orch.stdin")"

# agy-status with invalid pane must ignore empty session name and not write .json
TMUX_PANE=%99999 "$tp" hook agy-status <<<'{"agent_state":"idle"}'
[ ! -e "$VISQUAD_STATE/agy/.json" ] || fail "4: agy-status wrote .json for empty session name"

# ---------------------------------------------------------------------------
# 5. agy-stop returns {} on terminal terminationReasons and fullyIdle: false even with taken card
# ---------------------------------------------------------------------------
"$tp" card add c-agystop -r "$TMP/repo" -c true 'agy stop card' >/dev/null
"$tp" card c-agystop taken >/dev/null
sed -i 's/^owner: .*/owner: child1/' "$VISQUAD_STATE/cards/c-agystop.md"

res=$(TMUX_PANE=$child1_pane "$tp" hook agy-stop <<<"{\"cwd\":\"$TMP/repo\",\"conversationId\":\"cid-c1\",\"continuationActive\":false,\"fullyIdle\":true}")
[ "$(jq -r '.decision // empty' <<<"$res")" = "continue" ] || fail "5: sanity check failed (normal agy-stop did not nudge): $res"

for reason in USER_CANCELED ERROR MAX_TOKEN_BUDGET_EXCEEDED MAX_INVOCATIONS MAX_FORCED_INVOCATIONS TERMINAL_CUSTOM_HOOK; do
  res=$(TMUX_PANE=$child1_pane "$tp" hook agy-stop <<<"{\"cwd\":\"$TMP/repo\",\"conversationId\":\"cid-c1\",\"continuationActive\":false,\"terminationReason\":\"$reason\"}")
  [ "$res" = '{}' ] || fail "5: agy-stop did not return {} for $reason: $res"
done

res=$(TMUX_PANE=$child1_pane "$tp" hook agy-stop <<<"{\"cwd\":\"$TMP/repo\",\"conversationId\":\"cid-c1\",\"continuationActive\":false,\"fullyIdle\":false}")
[ "$res" = '{}' ] || fail "5: agy-stop did not return {} for fullyIdle:false: $res"

# ---------------------------------------------------------------------------
# 6. taken card does NOT suppress auto ask (or auto on) when over threshold
# ---------------------------------------------------------------------------
T new-session -d -s worker-card sleep 300
wc_pane=$(T list-panes -t =worker-card: -F '#{pane_id}')
"$tp" card add c-order -r "$TMP/repo" -c true 'order card' >/dev/null
"$tp" card c-order taken >/dev/null
sed -i 's/^owner: .*/owner: worker-card/' "$VISQUAD_STATE/cards/c-order.md"
"$tp" auto worker-card ask 200000 >/dev/null
rm -f "$VISQUAD_STATE/auto/worker-card.asked" "$VISQUAD_STATE/inbox/worker-card"

TMUX_PANE=$wc_pane "$tp" hook stop <<<"{\"cwd\":\"$TMP/repo\",\"transcript_path\":\"$tr_claude\",\"stop_hook_active\":false}" >/dev/null
[ -f "$VISQUAD_STATE/auto/worker-card.asked" ] || fail "6: auto ask did not write .asked when holding taken card"
[ -s "$VISQUAD_STATE/inbox/worker-card" ] || fail "6: auto ask did not write inbox notice when holding taken card"

"$tp" auto worker-card on 200000 >/dev/null
res=$(TMUX_PANE=$wc_pane "$tp" hook stop <<<"{\"cwd\":\"$TMP/repo\",\"transcript_path\":\"$tr_claude\",\"stop_hook_active\":false}")
[ -f "$VISQUAD_STATE/auto/worker-card.phase" ] || fail "6: auto on did not start handoff when holding taken card"
grep -qi 'handoff' <<<"$res" || fail "6: auto on returned non-handoff decision: $res"

# ---------------------------------------------------------------------------
# 7. Parallel visquad send (10+10 concurrent to paneA and paneB): 0 cross-talk, 100% delivery
# ---------------------------------------------------------------------------
T new-session -d -s paneA "cat > '$TMP/paneA.out'"
T new-session -d -s paneB "cat > '$TMP/paneB.out'"
sleep 0.3
send_pids=()
for i in $(seq 1 10); do
  "$tp" send paneA "MSG_A_${i}_END" >/dev/null &
  send_pids+=($!)
  "$tp" send paneB "MSG_B_${i}_END" >/dev/null &
  send_pids+=($!)
done
for p in "${send_pids[@]}"; do
  wait "$p" || fail "7: concurrent visquad send failed (pid $p)"
done
sleep 0.5
! grep -q 'MSG_B_' "$TMP/paneA.out" || fail "7: cross-talk into paneA"
! grep -q 'MSG_A_' "$TMP/paneB.out" || fail "7: cross-talk into paneB"
for i in $(seq 1 10); do
  grep -qF "MSG_A_${i}_END" "$TMP/paneA.out" || fail "7: paneA missed MSG_A_${i}_END"
  grep -qF "MSG_B_${i}_END" "$TMP/paneB.out" || fail "7: paneB missed MSG_B_${i}_END"
done

# ---------------------------------------------------------------------------
# 8. visquad kill on dead session exits 0 and cleans state + kills _watch PID
# ---------------------------------------------------------------------------
mkdir -p "$VISQUAD_STATE/agents" "$VISQUAD_STATE/auto" "$VISQUAD_STATE/parent" "$VISQUAD_STATE/inbox"
printf '%s\tsid-dead\tclaude\n' "$TMP/repo" > "$VISQUAD_STATE/agents/deadbot"
touch "$VISQUAD_STATE/auto/deadbot.asked" "$VISQUAD_STATE/deadbot.notify" \
      "$VISQUAD_STATE/parent/deadbot" "$VISQUAD_STATE/inbox/deadbot"
echo false > "$VISQUAD_STATE/auto/deadbot.park"
setsid -f "$tp" _watch deadbot 60 0 >/dev/null 2>&1
for _ in $(seq 20); do [ -s "$VISQUAD_STATE/auto/deadbot.watch" ] && break; sleep 0.1; done
dead_wpid=$(cat "$VISQUAD_STATE/auto/deadbot.watch" 2>/dev/null || true)
[ -n "$dead_wpid" ] || fail "8: _watch did not write deadbot.watch"
extra_pids+=("$dead_wpid")

"$tp" kill deadbot >/dev/null || fail "8: kill on dead session returned non-zero"
[ ! -e "$VISQUAD_STATE/agents/deadbot" ] || fail "8: agents/deadbot survived kill"
[ ! -e "$VISQUAD_STATE/auto/deadbot.asked" ] || fail "8: auto/deadbot.asked survived kill"
[ ! -e "$VISQUAD_STATE/deadbot.notify" ] || fail "8: deadbot.notify survived kill"
[ ! -e "$VISQUAD_STATE/parent/deadbot" ] || fail "8: parent/deadbot survived kill"
[ ! -e "$VISQUAD_STATE/inbox/deadbot" ] || fail "8: inbox/deadbot survived kill"
for _ in $(seq 20); do ! kill -0 "$dead_wpid" 2>/dev/null && break; sleep 0.1; done
! kill -0 "$dead_wpid" 2>/dev/null || fail "8: _watch PID $dead_wpid still alive after kill"

# ---------------------------------------------------------------------------
# 9. safe_name(): visquad unlock ../cards (and lock/kill/card add/msg/ask) rejected; cards survive
# ---------------------------------------------------------------------------
"$tp" card add safe-keep -r "$TMP/repo" -c true 'sentinel card' >/dev/null
"$tp" unlock ../cards 2>/dev/null && fail "9: unlock ../cards was accepted"
"$tp" lock ../cards 1 2>/dev/null && fail "9: lock ../cards was accepted"
"$tp" kill ../cards 2>/dev/null && fail "9: kill ../cards was accepted"
"$tp" card add ../evil -r "$TMP/repo" -c true x 2>/dev/null && fail "9: card add ../evil was accepted"
"$tp" msg ../cards hi 2>/dev/null && fail "9: msg ../cards was accepted"
"$tp" ask ../cards hi 2>/dev/null && fail "9: ask ../cards was accepted"
[ -d "$VISQUAD_STATE/cards" ] && [ -f "$VISQUAD_STATE/cards/safe-keep.md" ] \
  || fail "9: cards directory damaged after traversal attempts"

# ---------------------------------------------------------------------------
# 10. <synthetic> 0-usage assistant line does NOT zero out tokens() or delete .asked
# ---------------------------------------------------------------------------
T new-session -d -s synth sleep 300
synth_pane=$(T list-panes -t =synth: -F '#{pane_id}')
synth_pid=$(T list-panes -t =synth: -F '#{pane_pid}')
mangled=$(printf '%s' "$TMP/repo" | tr -c 'A-Za-z0-9\n' -)
mkdir -p "$HOME/.claude/projects/$mangled"
synth_tr="$HOME/.claude/projects/$mangled/synth-sid.jsonl"
cat > "$synth_tr" <<'EOF'
{"type":"assistant","message":{"model":"claude-opus-4-6","usage":{"input_tokens":150000,"cache_read_input_tokens":70000,"cache_creation_input_tokens":0}}}
{"type":"assistant","message":{"model":"<synthetic>","usage":{"input_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}
EOF
jq -nc --arg cwd "$TMP/repo" '{sessionId:"synth-sid",cwd:$cwd,status:"idle"}' \
  > "$HOME/.claude/sessions/$synth_pid.json"
"$tp" auto synth ask 200000 >/dev/null
touch "$VISQUAD_STATE/auto/synth.asked"

ctx=$("$tp" ctx synth)
[ "$ctx" = "synth 220000 / ask 200000" ] || fail "10: synthetic line corrupted ctx: $ctx"
TMUX_PANE=$synth_pane "$tp" hook stop <<<"{\"cwd\":\"$TMP/repo\",\"transcript_path\":\"$synth_tr\",\"stop_hook_active\":false}" >/dev/null
[ -f "$VISQUAD_STATE/auto/synth.asked" ] || fail "10: synthetic line caused .asked to be deleted"

# ---------------------------------------------------------------------------
# 11. blocker() detects overlap between src/foo/ and ./src/foo
# ---------------------------------------------------------------------------
"$tp" card add ov1 -r "$TMP/repo" -p src/foo/ -c true 'first path' >/dev/null
"$tp" card add ov2 -r "$TMP/repo" -p ./src/foo -c true 'normalized overlap' >/dev/null
"$tp" card add ov-free -r "$TMP/repo" -p ./src/foobar -c true 'non-overlapping sibling' >/dev/null
"$tp" card ov1 taken >/dev/null
"$tp" board | grep -qE '^todo +ov2 .*held by ov1' || fail "11: src/foo/ vs ./src/foo overlap not detected"
"$tp" card run ov2 2>/dev/null && fail "11: card run allowed overlapping normalized path"
"$tp" board | grep -qE '^todo +ov-free .*ready' || fail "11: ./src/foobar falsely blocked by src/foo/"

# ---------------------------------------------------------------------------
# 12. card add rejects reserved IDs; card <id> todo clears owner and dir
# ---------------------------------------------------------------------------
for rid in add run check is show; do
  "$tp" card add "$rid" -r "$TMP/repo" -c true x 2>/dev/null && fail "12: reserved card id '$rid' accepted"
  [ ! -e "$VISQUAD_STATE/cards/$rid.md" ] || fail "12: reserved card file '$rid.md' created"
done
"$tp" card add reset-me -r "$TMP/repo" -c true 'reset owner and dir' >/dev/null
"$tp" card reset-me taken >/dev/null
sed -i 's/^owner: .*/owner: some-agent/; s|^dir: .*|dir: /tmp/some-wt|' "$VISQUAD_STATE/cards/reset-me.md"
"$tp" card reset-me todo >/dev/null
"$tp" card is reset-me todo || fail "12: card status not reset to todo"
"$tp" card show reset-me | grep -qx 'owner: -' || fail "12: todo did not clear owner"
"$tp" card show reset-me | grep -qx 'dir: -' || fail "12: todo did not clear dir"

# ---------------------------------------------------------------------------
# 13. park rejects handoff missing required sections; unpark kills _watch process
# ---------------------------------------------------------------------------
T new-session -d -s parker sleep 300
parker_pane=$(T list-panes -t =parker: -F '#{pane_id}')
mkdir -p "$VISQUAD_STATE/handoff"
printf '## Goal\nonly goal\n' > "$VISQUAD_STATE/handoff/parker.md"
TMUX_PANE=$parker_pane "$tp" park 'false' 60 2>/dev/null && fail "13: park accepted incomplete handoff"
[ ! -e "$VISQUAD_STATE/auto/parker.park" ] || fail "13: rejected park still created .park file"

printf '## Goal\ng\n## Done\nd\n## In progress\np\n## Next\nn\n' > "$VISQUAD_STATE/handoff/parker.md"
TMUX_PANE=$parker_pane "$tp" park 'false' 60 >/dev/null
wait_for_file "$VISQUAD_STATE/auto/parker.watch" || fail "13: park did not spawn _watch"
park_wpid=$(cat "$VISQUAD_STATE/auto/parker.watch")
kill -0 "$park_wpid" 2>/dev/null || fail "13: _watch process not alive after park"
"$tp" unpark parker >/dev/null
for _ in $(seq 20); do ! kill -0 "$park_wpid" 2>/dev/null && break; sleep 0.1; done
! kill -0 "$park_wpid" 2>/dev/null || fail "13: unpark did not kill _watch PID $park_wpid"
[ ! -e "$VISQUAD_STATE/auto/parker.park" ] || fail "13: unpark left .park behind"

# ---------------------------------------------------------------------------
# 14. revive passes saved -m <model> to mock agy / claude and skips --resume when sid empty
# ---------------------------------------------------------------------------
rm -f "$VISQUAD_STATE/agents"/*
printf '%s\t%s\tagy\t%s\n' "$TMP/repo" "cid-rev-1" "gemini-4-pro" > "$VISQUAD_STATE/agents/rev-agy"
: > "$MOCK_AGY_LOG"
"$tp" revive >/dev/null
wait_for_file "$MOCK_AGY_LOG" || fail "14: revive did not start mock agy"
grep -qx -- '--model' "$MOCK_AGY_LOG" && grep -qx 'gemini-4-pro' "$MOCK_AGY_LOG" \
  || fail "14: revive did not pass --model gemini-4-pro to agy"
grep -qx -- '--resume' "$MOCK_AGY_LOG" && grep -qx 'cid-rev-1' "$MOCK_AGY_LOG" \
  || fail "14: revive did not pass --resume cid-rev-1 to agy"

printf '%s\t%s\tclaude\t%s\n' "$TMP/repo" "sid-rev-2" "claude-opus-4-6" > "$VISQUAD_STATE/agents/rev-claude"
: > "$MOCK_CLAUDE_LOG"
"$tp" revive >/dev/null
wait_for_file "$MOCK_CLAUDE_LOG" || fail "14: revive did not start mock claude"
grep -qx -- '--model' "$MOCK_CLAUDE_LOG" && grep -qx 'claude-opus-4-6' "$MOCK_CLAUDE_LOG" \
  || fail "14: revive did not pass --model claude-opus-4-6 to claude"
grep -qx -- '--resume' "$MOCK_CLAUDE_LOG" && grep -qx 'sid-rev-2' "$MOCK_CLAUDE_LOG" \
  || fail "14: revive did not pass --resume sid-rev-2 to claude"

printf '%s\t\tclaude\t%s\n' "$TMP/repo" "sonnet" > "$VISQUAD_STATE/agents/rev-nosid"
: > "$MOCK_CLAUDE_LOG"
"$tp" revive >/dev/null
wait_for_file "$MOCK_CLAUDE_LOG" || fail "14: revive did not start rev-nosid"
grep -qx -- '--model' "$MOCK_CLAUDE_LOG" && grep -qx 'sonnet' "$MOCK_CLAUDE_LOG" \
  || fail "14: revive did not pass --model sonnet for empty-sid session"
! grep -qx -- '--resume' "$MOCK_CLAUDE_LOG" || fail "14: revive passed --resume when sid was empty"

# ---------------------------------------------------------------------------
# 15. unlock refuses when held by another live PID, succeeds with --force
# ---------------------------------------------------------------------------
"$tp" lock shared >/dev/null
sleep 300 &
holder_pid=$!
extra_pids+=("$holder_pid")
printf 'other-agent\t%s\t2026-01-01 00:00:00\n' "$holder_pid" > "$VISQUAD_STATE/locks/shared/owner"

"$tp" unlock shared 2>/dev/null && fail "15: unlock released lock held by another live PID"
[ -d "$VISQUAD_STATE/locks/shared" ] || fail "15: lock directory vanished despite refusal"
"$tp" unlock shared --force >/dev/null 2>&1 || "$tp" unlock --force shared >/dev/null
[ ! -d "$VISQUAD_STATE/locks/shared" ] || fail "15: unlock --force did not release lock"

echo ok
