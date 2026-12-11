---
name: visquad
description: Claude Code and Antigravity (agy) agents on this machine via visquad — who is working now (visquad ls), how to start an agent with a task and its own worktree (visquad new -t -w -m --agy), write to it or read its screen, wait for someone else's work without holding context (visquad park), a handoff to yourself, a lock on a shared step (visquad lock merge), bringing agents back after a reboot. Use when handing work to parallel agents, waiting for an agent, a build or a run longer than ~30 minutes, merging into a shared main, or when the user says "agent", "visquad", "orchestrator", "orch", "park", "handoff".
---

# visquad: agents in tmux

`visquad` is a single shell script (`~/.local/bin/visquad`). State lives in `~/.cache/visquad/`
(or `$VISQUAD_STATE`). Cards with done conditions are described in the separate `visquad-board` skill.

## Who is where

```
visquad ls                  # all Claude sessions (tmux, cli, desktop) and Antigravity sessions (tmux)
visquad ctx self            # how many tokens are in my context
```

Columns: `SESSION` — tmux session name (for `visquad send/read/park`; `-` = not in tmux); `NAME` — for
`SendMessage` (or `agy · model`); `STATUS` busy / idle / wait (waiting for a human) / shell; context; branch;
directory; what it waits for or which task it got. Locks held are listed at the bottom.
Your own name: `tmux display -p '#S'`.

## Start an agent

```
visquad new <dir> [name] -t '<task>'|file [-w] [-m model] [--agy]
```

- `--agy` — start the Antigravity CLI (`agy`) instead of `claude` (also works in `visquad card run <id> --agy` and
  `visquad orch --agy`). The working directory and `--add-dir` are added to the session's `trustedWorkspaces`;
  status and tokens are read via `statusLine` and the hooks in `~/.gemini/config/hooks.json`.
- Orchestrator: `visquad orch` — Claude in tmux session `orch`, `visquad orch --agy` — Antigravity in `orch-agy`
  (both can run at once). It starts in `$VISQUAD_ORCH_DIR` or the current directory.
  `--from <id|id prefix|name from visquad ls>` feeds a new orchestrator the conversation of a previous Claude
  session (cli or desktop): messages without tool calls go to `~/.cache/visquad/handoff/<orch>-history.md`, and
  reading it is the first task.
- `-t` — the task is sent as soon as the agent is up. Write it like a brief to a colleague: the goal, what is
  already ruled out, which files to read, how to tell it is done. The agent sees only this.
- `-w` — own git worktree `<repo>/.claude/worktrees/<name>`, branch `wt/<name>`. Use it when someone else works
  in the same repo. An untracked `data/`, `.claude/settings.local.json` and `CLAUDE.local.md` are symlinked to the
  root there, project memory is shared. Remove it with `git worktree remove`.
- `-m` — model (`sonnet` for simple work in Claude; for `--agy` a name from `agy models`). With `--agy`,
  `visquad new` warns when the 5-hour quota window is over 80 % used.
- Do not spawn agents for what takes a couple of tool calls — plan limits are finite.

## See when an agent is stuck

`visquad new` remembers who started it. When the agent stops on a permission prompt or a question, a line goes to
the starter's inbox (and, if the starter is in tmux, into its window). Right after `visquad new` put a Monitor on
`visquad inbox` (no screen polling: tokens are spent only on events) and answer yourself: `visquad read <agent>`,
`tmux send-keys -t <agent> <key>`. Allow what is harmless (reading and running inside the project), refuse what is
dangerous (deletion, push, other people's branches) and explain it to the agent.
An agent in a worktree starts with `--add-dir` on the symlinked directories (`data/`), so it gets no prompts for them.

## Talk to an agent

- An agent with a name in `visquad ls` — `SendMessage` (the answer comes by itself). Reports to the orchestrator —
  also `SendMessage`.
- `visquad msg <name> '<text>'|file` — a line in its inbox, nothing typed into a window: works for any model and
  for human sessions (`orch`, `orch-agy`). Long text goes to a file, the line carries its path. Read your own:
  `visquad inbox --dump` (or `visquad inbox` under Monitor to be woken by new lines).
- `visquad send <session> '<text>'` — type into its window; `visquad read <session> [N]` — its screen.
  Never type into `orch`, `orch-agy` or sessions where a human sits (`VISQUAD_HUMAN_SESSIONS`): you would
  interrupt their input. `visquad send` refuses them.
- `visquad ask <thread> [--agy] [-m model] [-d dir] '<question>'|file` — a headless second opinion from `claude -p` or
  `agy` that remembers the thread (ask again with the same thread name to continue); prints the answer.
  `visquad ask --ls`, `visquad ask --rm <thread>`.

## Long waits: park

Waiting longer than ~30 minutes (a server run, a queue, another agent) — do not hold the context:

1. Write a handoff to `~/.cache/visquad/handoff/<name>.md` with the sections `## Goal` (the user's rules
   verbatim), `## Done` (hashes), `## In progress` (IDs/PIDs of background jobs and where their output goes, who you
   are waiting for), `## Next`.
2. As the last action of the turn: `visquad park '<shell condition, exit 0 = ready>' [sec]`.

The session is cleared and woken up when the condition holds, with a request to read the handoff. The condition
checks what you are waiting for: `test -s out/result.json`, `! pgrep -f my-long-job`, `visquad card is X done`.
Background jobs and subscriptions of the old context will not wake you — write in the handoff where their output is.

If a hook asks for an auto-handoff (context near the threshold, `visquad auto`), write the handoff with the same
four sections and end the turn with the line "handoff ready": without the sections `/clear` will not happen.

The threshold is 200000 tokens by default. In a human session (the orchestrator, `VISQUAD_HUMAN_SESSIONS`) the default
is `ask`: at the threshold the human gets a tmux message, a desktop notification and an inbox line — no turn of yours.
If they ask you to clear: the handoff with the same sections, then as the last action of the turn `visquad clear self`.
To raise the threshold keeping the mode: `visquad auto <name|self> +100k` (or a value: `350k`). "Do it yourself" -
`visquad auto <name|self> on`; back to notifications - `visquad auto <name> ask`.

## Shared step: lock

```
visquad lock merge     # waits by itself if taken (up to 30 min), first come first served; a dead holder's lock is released
...merge into the shared main, push...
visquad unlock merge   # right after
```

The same goes for any step where two agents get in each other's way (`visquad lock deploy`). Never bypass a held lock.
Only the holder can unlock (a dead holder's lock is released by itself); `visquad unlock --force <name>` only when the
user tells you to.
A long queue (a GPU for hours): `visquad lock gpu 0 && <run>; visquad unlock gpu` in the background - `0` waits with no
limit, whoever queued first takes it; do not write your own while-queues over the locks directory. `visquad ls` shows the queue.

## After a reboot

`visquad-revive.service` brings parked agents back by itself; `visquad revive` brings back by hand all agents whose
tmux sessions are gone (with their conversation via `claude --resume` / `agy --resume`). `visquad kill <name>` —
kill and forget.

When an agent waits for a human and nobody is looking at its window, the hook runs `$VISQUAD_NOTIFY` with the
message (if set; at most once per 10 minutes per agent).
