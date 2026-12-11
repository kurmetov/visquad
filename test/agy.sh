#!/usr/bin/env bash
# Antigravity (agy) support in visquad, on an isolated tmux server and state dir. bash test/agy.sh
set -euo pipefail
tp=$(realpath "$(dirname "$0")/../visquad")
TMP=$(mktemp -d)
export VISQUAD_STATE="$TMP/state"
# tmux safety: visquad and this test only ever reach the private server under $TMP; never a bare kill-server
export TMUX_TMPDIR="$TMP/tmux"
unset TMUX TMUX_PANE || true
SOCK="$TMUX_TMPDIR/tmux-$(id -u)/default"
T() { env -u TMUX tmux -S "$SOCK" "$@"; }
mkdir -p "$TMUX_TMPDIR" "$TMP/bin" "$TMP/repo"
cleanup() { T kill-server 2>/dev/null || true; rm -rf "$TMP"; }
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# fake agy (a direct #!/bin/bash so the process comm is exactly "agy")
cat > "$TMP/bin/agy" <<'EOF'
#!/bin/bash
set -eu
printf '%s\n' "$@" > "${MOCK_AGY_LOG:?}"
settings=
while [ $# -gt 0 ]; do
  case $1 in
    --settings) settings=$2; shift 2 ;;
    *) shift ;;
  esac
done
if [ -n "$settings" ]; then
  cmd=$(jq -r '.statusLine.command // empty' <<<"$settings")
  if [ -n "$cmd" ]; then
    jq -nc --arg cwd "$PWD" --arg cid "${MOCK_CID:-cid-1111}" '{
      cwd: $cwd,
      session_id: $cid,
      conversation_id: $cid,
      model: {id: "gemini-4-neon-high", display_name: "Gemini 4 Neon (High)"},
      agent_state: "idle",
      context_window: {current_usage: {input_tokens: 42000, cache_read_input_tokens: 8000, cache_creation_input_tokens: 0}}
    }' | sh -c "$cmd"
  fi
fi
sleep 300
EOF
chmod +x "$TMP/bin/agy"
export PATH="$TMP/bin:$PATH"
export MOCK_AGY_LOG="$TMP/agy.args"

git -C "$TMP/repo" init -q -b main

# 1. visquad new --agy
out=$("$tp" new "$TMP/repo" demo --agy -m gemini-4-neon-high)
[ "$out" = demo ] || fail "visquad new returned \"$out\" instead of demo"
[ -S "$SOCK" ] || fail "visquad did not use the private tmux socket $SOCK"
for _ in $(seq 20); do [ -f "$VISQUAD_STATE/agy/demo.json" ] && break; sleep 0.2; done
[ -f "$VISQUAD_STATE/agy/demo.json" ] || fail "statusLine did not write agy/demo.json"
grep -qx -- '--model' "$MOCK_AGY_LOG" && grep -qx 'gemini-4-neon-high' "$MOCK_AGY_LOG" || fail "--model not passed to agy"
grep -q "$TMP/repo" "$MOCK_AGY_LOG" || fail "trustedWorkspaces lacks repo"
[ "$(cut -f3 "$VISQUAD_STATE/agents/demo")" = agy ] || fail "agents/demo not marked as agy"

# 2. visquad ls --tsv and visquad ctx
row=$("$tp" ls --tsv | grep '^demo	') || fail "demo missing from ls --tsv"
[ "$(awk -F'\t' '{print NF}' <<<"$row")" = 7 ] || fail "not 7 columns: $row"
grep -q $'^demo\tagy · Gemini 4 Neon (High)\tidle\t50k\tmain\t' <<<"$row" || fail "unexpected ls row: $row"
ctx=$("$tp" ctx demo)
[ "$ctx" = "demo 50000 / 200000" ] || fail "ctx: \"$ctx\""

# 3. reviewing -> wait + parent's inbox
pane=$(T list-panes -t =demo: -F '#{pane_id}')
mkdir -p "$VISQUAD_STATE/parent"
echo "pid999999" > "$VISQUAD_STATE/parent/demo"
TMUX_PANE=$pane "$tp" hook agy-status <<EOF
{"cwd":"$TMP/repo","conversation_id":"cid-1111","agent_state":"reviewing","model":{"display_name":"Gemini 4 Neon (High)"}}
EOF
"$tp" ls --tsv | grep -q $'^demo\tagy · Gemini 4 Neon (High)\twait\t' || fail "reviewing did not become wait in ls"
grep -q 'agent demo is waiting for an answer' "$VISQUAD_STATE/inbox/pid999999" || fail "parent inbox not notified"

# 4. agy-start: outside tmux -> {}, in tmux with a sysprompt -> injectSteps
res=$("$tp" hook agy-start <<<'{}')
[ "$res" = '{}' ] || fail "agy-start outside tmux: \"$res\""
mkdir -p "$VISQUAD_STATE/sysprompt"
echo "SYSTEM TEST PROMPT" > "$VISQUAD_STATE/sysprompt/demo"
res=$(TMUX_PANE=$pane "$tp" hook agy-start <<<'{"cwd":"'"$TMP/repo"'","conversationId":"cid-2222"}')
[ "$(jq -r '.injectSteps[0].systemMessage.systemMessage' <<<"$res")" = "SYSTEM TEST PROMPT" ] || fail "agy-start did not inject the sysprompt: $res"

# 5. agy-stop: outside tmux -> {}, past the token threshold -> continue + handoff section check
res=$("$tp" hook agy-stop <<<'{}')
[ "$res" = '{}' ] || fail "agy-stop outside tmux: \"$res\""
tr="$TMP/transcript.jsonl"
printf '%s\n' '{"step_index":1,"type":"PLANNER_RESPONSE","input_tokens":150000,"cache_read_tokens":60000}' > "$tr"
res=$(TMUX_PANE=$pane "$tp" hook agy-stop <<<"{\"cwd\":\"$TMP/repo\",\"conversationId\":\"cid-2222\",\"transcriptPath\":\"$tr\",\"continuationActive\":false}")
[ "$(jq -r .decision <<<"$res")" = continue ] || fail "agy-stop did not ask for a handoff: $res"
[ -f "$VISQUAD_STATE/auto/demo.phase" ] || fail "no auto/demo.phase"
sleep 1
mkdir -p "$VISQUAD_STATE/handoff"
printf '## Goal\nok\n' > "$VISQUAD_STATE/handoff/demo.md"
res=$(TMUX_PANE=$pane "$tp" hook agy-stop <<<"{\"cwd\":\"$TMP/repo\",\"conversationId\":\"cid-2222\",\"transcriptPath\":\"$tr\",\"continuationActive\":true}")
[ "$(jq -r .decision <<<"$res")" = continue ] || fail "agy-stop accepted an incomplete handoff: $res"
printf '## Goal\nok\n## Done\nok\n## In progress\nok\n## Next\nok\n' > "$VISQUAD_STATE/handoff/demo.md"
res=$(TMUX_PANE=$pane "$tp" hook agy-stop <<<"{\"cwd\":\"$TMP/repo\",\"conversationId\":\"cid-2222\",\"transcriptPath\":\"$tr\",\"continuationActive\":true}")
[ "$res" = '{}' ] || fail "agy-stop after a complete handoff: \"$res\""
[ ! -f "$VISQUAD_STATE/auto/demo.phase" ] || fail "auto/demo.phase not removed"

# 6. visquad kill clears all state
"$tp" kill demo
! T has-session -t =demo 2>/dev/null || fail "session demo alive after kill"
[ ! -e "$VISQUAD_STATE/agy/demo.json" ] && [ ! -e "$VISQUAD_STATE/agents/demo" ] && [ ! -e "$VISQUAD_STATE/sysprompt/demo" ] || fail "kill left state behind"

# 7. visquad revive brings agy back with --resume
printf '%s\t%s\tagy\n' "$TMP/repo" "cid-9999" > "$VISQUAD_STATE/agents/revdemo"
: > "$MOCK_AGY_LOG"
"$tp" revive | grep -q 'revdemo: revived (agy) with conversation cid-9999' || fail "revive did not start agy"
for _ in $(seq 20); do [ -s "$MOCK_AGY_LOG" ] && break; sleep 0.2; done
grep -qx -- '--resume' "$MOCK_AGY_LOG" && grep -qx 'cid-9999' "$MOCK_AGY_LOG" || fail "revive did not pass --resume cid-9999"

# 8. visquad card run --agy
"$tp" card add c1 -r "$TMP/repo" -c true 'trial card' >/dev/null
"$tp" card run c1 --agy >/dev/null
T has-session -t =c1 2>/dev/null || fail "card run --agy did not start session c1"
"$tp" card is c1 taken || fail "card c1 not taken"
[ "$(cut -f3 "$VISQUAD_STATE/agents/c1")" = agy ] || fail "card run --agy did not mark c1 as agy"

# 9. human sessions (VISQUAD_HUMAN_SESSIONS, default orch|orch-agy) refuse typed input
T new-session -d -s orch sleep 300
rc=0; "$tp" send orch hi 2>/dev/null || rc=$?
[ "$rc" = 2 ] || fail "send into orch was not refused (rc=$rc)"
rc=0; VISQUAD_HUMAN_SESSIONS='me-.*' "$tp" send orch hi 2>/dev/null || rc=$?
[ "$rc" = 0 ] || fail "custom VISQUAD_HUMAN_SESSIONS ignored (rc=$rc)"

echo ok
