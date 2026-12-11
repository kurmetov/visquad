<p align="center">
  <img src="assets/logo.svg" alt="visquad" width="220">
</p>

<p align="center">
  <b>A squad of coding agents in tmux, one orchestrator, no tokens spent waiting.</b><br>
  Claude Code and Antigravity agents that survive SSH drops and reboots, with a board whose cards are accepted by shell checks.
</p>

<p align="center">
  <a href="https://github.com/kurmetov/visquad/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/kurmetov/visquad/actions/workflows/ci.yml/badge.svg"></a>
  <img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-555">
  <img alt="Platform: Linux" src="https://img.shields.io/badge/platform-Linux-555">
  <img alt="Single bash file" src="https://img.shields.io/badge/bash-single%20file-555">
  <img alt="Claude Code" src="https://img.shields.io/badge/Claude%20Code-%2B%20Antigravity-555">
</p>

---

Run many [Claude Code](https://docs.claude.com/en/docs/claude-code) and Antigravity CLI (`agy`) agents in tmux,
from one shell script. Agents survive SSH drops and reboots; an orchestrator agent starts, watches and talks to
the others; long waits cost no tokens.

It is a single bash file plus hooks. There is no daemon, no server and no database: state is plain files under
`~/.cache/visquad`.

## Two ideas that are different here

**1. Cards are accepted only by shell conditions.** A task on the board (`visquad card add`) must carry at least
one done condition: a one-line shell command where `exit 0` means done (a test, a run whose output is compared, a
number against a threshold). The agent cannot mark its card `review` until every condition passes in its working
directory, and the orchestrator cannot mark it `done` until the conditions pass again in the main repo after the
merge. "Done" is checked by the board, not claimed by the agent.

**2. `visquad park` — sleep without holding context.** Before a long wait (a CI run, a training job, another agent)
the agent writes a handoff note to itself and runs `visquad park '<shell condition>'` as its last action. After the
turn ends its context is cleared (`/clear`), a watcher polls the condition, and when it exits 0 the agent is woken
up with "read your handoff and continue". Hours of waiting cost nothing, and the next turn starts from a short,
deliberate summary instead of a stale cache. The same mechanism (`visquad auto`) asks an agent for a handoff and
clears it automatically when its context passes a token threshold (200k by default).

## Requirements

- bash 4+, coreutils, `tmux`, `jq`, `perl`, `git`, `flock` (util-linux), `setsid`
- Claude Code (`claude`) and/or the Antigravity CLI (`agy`)
- Optional: Linux with systemd user units (to bring parked agents back after a reboot), `notify-send` for desktop
  notifications, `shellcheck` for development

Linux only for now. macOS is not supported yet: `park`, `auto` and `lock` rely on `setsid`, `flock` and GNU `stat`.

## Install

```sh
git clone https://github.com/kurmetov/visquad && cd visquad
./install.sh
```

`install.sh` is idempotent (re-run it to update) and does exactly this:

- copies `visquad` to `~/.local/bin/visquad` (make sure it is on your `PATH`);
- installs two skills, `visquad` and `visquad-board`, into `~/.claude/skills/` (and `~/.gemini/antigravity/skills/` if `~/.gemini` exists);
- adds hooks to `~/.claude/settings.json`: `Stop`, `UserPromptSubmit`, `Notification`, `SessionEnd` -> `visquad hook ...`;
- adds hooks to `~/.gemini/config/hooks.json` for `agy`: `SessionStart`, `PreInvocation`, `Stop`;
- if systemd user units are available, installs and enables `visquad-revive.service` with the `PATH` of the shell
  that ran `install.sh` (so `claude`/`agy` are found after a reboot).

The hooks do nothing outside tmux and never fail a turn.

## Quick start

```sh
cd ~/src                      # the orchestrator works here (or set VISQUAD_ORCH_DIR)
visquad orch                  # Claude orchestrator in tmux session "orch"; you talk to it
```

Inside it, or from any shell:

```sh
visquad new ~/src/myrepo fix-parser -w -t 'Make tests/test_parser.py pass; do not touch tests/.'
visquad ls                    # every agent: status, context size, branch, what it waits for
visquad read fix-parser       # its screen
visquad a fix-parser          # attach (Ctrl-b d to detach)
```

With a board:

```sh
visquad card add parser -r ~/src/myrepo -p src/parser -c 'pytest -q tests/test_parser.py' 'Fix the header parser'
visquad card run parser -w    # a new agent in its own worktree gets the card and its conditions
visquad board
# the agent finishes: visquad card parser review '<hash> fixed headers'  (refused unless the conditions pass)
# you merge, then:   visquad card parser done                            (re-checked in the repo)
```

An agent waiting for that card from another session:

```sh
# write ~/.cache/visquad/handoff/<my-session>.md with ## Goal / ## Done / ## In progress / ## Next, then:
visquad park 'visquad card is parser done'
```

## Commands

| command | what it does |
|---|---|
| `visquad` | pick a tmux session and attach |
| `visquad new <dir> [name] [-t task\|file] [-w] [-m model] [--agy]` | start an agent in `<dir>`; `-t` sends the first task once it is up; `-w` creates a git worktree `<repo>/.claude/worktrees/<name>` on branch `wt/<name>`; `-m` picks the model; `--agy` uses Antigravity instead of Claude |
| `visquad ls [--md [FILE]\|--tsv]` | all Claude sessions (tmux, cli, desktop) and agy sessions in tmux; `--md FILE` rewrites a `<!-- visquad ls -->` block in FILE with sessions of that repo |
| `visquad a <name>` | attach |
| `visquad send <name> <text>` | type text + Enter into an agent (refused for human sessions) |
| `visquad read <name> [N]` | last N lines of its screen |
| `visquad kill <name>` | kill the session and forget it (also cleans up after a session that is already gone) |
| `visquad msg <to> <text\|file>` | leave a message in `<to>`'s inbox: any session, any model, human sessions too; nothing is typed into a window. Text over 2 KB or 4 lines goes to a file under `inbox/blobs/`, the inbox line carries a preview and its path |
| `visquad ask <thread> [-b claude\|agy\|--agy] [-m model] [-d dir] <prompt\|file>` | a headless question to `claude -p` / `agy` that keeps a conversation per thread (`threads/<thread>`), prints the answer; `--ls` lists threads, `--rm <thread>` forgets one |
| `visquad ctx [name\|self]` | tokens currently in its context |
| `visquad auto [name\|self] [on [tokens]\|ask [tokens]\|off\|<tokens>\|+<tokens>]` | auto-handoff at a token threshold (default 200000; tokens as `350000` or `350k`). `on` (agents started by visquad): the agent writes a handoff, clears and continues. `ask` (human sessions): a tmux message, `notify-send` and an inbox line, no model turn spent; the human runs `/clear` or raises the threshold. `<tokens>` / `+<tokens>` set / raise the threshold keeping the mode, e.g. `visquad auto orch +100k` |
| `visquad clear [self]` | from inside a session, after the human's yes: handoff written, clear after this turn and continue |
| `visquad park '<cond>' [sec]` | from inside an agent: clear after this turn, wake when `<cond>` exits 0 (checked every `sec`, default 300) |
| `visquad unpark <name>` | cancel a park |
| `visquad revive [--parked]` | after a reboot, restart agents whose sessions are gone, resuming their conversations |
| `visquad lock <name> [sec]` / `visquad unlock [--force] <name>` | a cross-agent lock (e.g. `merge`) with a first-come queue; `0` waits with no limit; a dead holder's lock is released; only the holder unlocks unless `--force` |
| `visquad inbox [--dump] [key]` | stream of messages (`visquad msg`) and "my agent is stuck on a prompt/question" lines; `--dump` prints what is there and exits |
| `visquad orch [--agy] [-m model] [--from <id\|name>]` | start/attach the orchestrator (`orch` or `orch-agy`); `--from` feeds it a previous Claude conversation |
| `visquad board [--repo dir] [--compact]` | cards by column, who holds them, what blocks them; `--repo` only that repo, `--compact` without done |
| `visquad card add <id> -c '<cmd>' [-c ...] [-r repo] [-n id,id] [-p path,path] <task\|file>` | add a card; `-n` dependencies, `-p` paths it touches (overlapping taken cards block each other) |
| `visquad card run <id> [-w] [-m model] [--agy]` | hand a ready card to a new agent named `<id>` |
| `visquad card check <id>` | run its conditions in the agent's directory |
| `visquad card <id> <todo\|taken\|review\|done\|failed> [result]` | move it (`review`/`done` only when the conditions pass) |
| `visquad card is <id> <status>` / `visquad card show <id>` | test a status (for `park`) / print the card |

### Environment

| variable | default | meaning |
|---|---|---|
| `VISQUAD_STATE` | `~/.cache/visquad` | state directory |
| `VISQUAD_NOTIFY` | unset | command (may include arguments) run with the message appended as its last argument when an agent nobody is looking at waits for a human (at most once per 10 min per agent), e.g. `ntfy publish mytopic` |
| `VISQUAD_HUMAN_SESSIONS` | `orch\|orch-agy` | extended regex (anchored) of tmux sessions where a human types: `send` refuses them, `park` refuses them, auto-handoff asks the human there by default |
| `VISQUAD_ORCH_DIR` | current directory | where `visquad orch` starts |
| `VISQUAD_FORCE` | unset | let `visquad send` type into a human session anyway |
| `VISQUAD_FROM_MAX_KB` | `60` | `orch --from` keeps only the last N KB of the previous conversation |

## How it knows what agents are doing

Be aware: much of this relies on **undocumented Claude Code internals** that can change in any release.

- `~/.claude/sessions/<pid>.json` — Claude Code keeps one per running process with `sessionId`, `cwd`, `status`
  (`idle`/`busy`/...), `name` and `tmux`. visquad finds the `claude` process inside a tmux pane and reads it to
  tell idle from busy and to find the session id.
- `~/.claude/projects/<mangled cwd>/<sessionId>.jsonl` — the transcript. The input token count of the last
  assistant message is used as "context size". `--from` reads user/assistant text from it.
- When neither is available it falls back to the screen (`esc to interrupt`).
- Hooks (documented) record `work` / `wait` / `done` per session and, on `Stop`, the directory and session id needed
  by `revive` (`claude --resume <id>`).
- Typing into an agent is `tmux paste-buffer` (bracketed paste) plus Enter; `/clear` is typed key by key.
- For `agy`, visquad passes `--settings` with a `statusLine` command that streams the agent state, model, context
  usage and quota into `~/.cache/visquad/agy/<session>.json`, and adds the working directory to
  `trustedWorkspaces`. Transcripts are read from `~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/`,
  which is also an internal layout.

If a Claude Code or agy update breaks one of these, `visquad ls` shows wrong statuses or `-` for context, and
`park`/`auto` may wait for an idle state that never comes (they give up after 30 minutes). Please open an issue.

## Safety notes

- visquad types into tmux panes. It never types into sessions matching `VISQUAD_HUMAN_SESSIONS` (they get inbox
  lines instead: `visquad msg`, stuck-agent alerts), and `park` refuses to clear them. Add your own interactive sessions to that regex.
- `visquad kill` only kills the named session. Nothing in visquad kills the tmux server.
- Card conditions and park conditions are arbitrary shell run as you. Treat them like any script you run.
- The tests use a private tmux socket under a temporary directory and never touch your running tmux server.

## Tests

```sh
sh test/board.sh     # the board: conditions, dependencies, path overlap, statuses
bash test/agy.sh     # agy support with a fake agy on a private tmux server
bash test/put.sh     # typing into a pane stuck in tree-mode, idle detection with a background shell
```

## License

MIT, see [LICENSE](LICENSE).
