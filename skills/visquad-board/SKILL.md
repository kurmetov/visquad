---
name: visquad-board
description: The task board for Claude Code / Antigravity agents (visquad board / visquad card) and how to write a card with checkable done conditions. Use when handing work to agents, putting a task on the board, taking or handing in a card, waiting for someone else's card, or when the user says "board", "card", "visquad card", "visquad board".
---

# The visquad board

A card is a contract with an agent: what "done" means is written down in advance as commands, and the board checks
it, not the agent. `review` does not accept a card until the conditions pass in the agent's directory; `done`
re-checks them in the repo after the merge.

```
visquad board [--repo .] [--compact]             # columns: taken / review / todo / failed / done, what blocks a start;
                                                 # --repo: only this repo, --compact: without done
visquad card add <id> -r <repo> -c '<condition>' [-c ...] [-n id,id] [-p path,path] '<task>'|file
visquad card check <id>                          # run the conditions, output in ~/.cache/visquad/cards/<id>.log
visquad card run <id> [-w] [-m model] [--agy]   # hand to a new agent (only a ready one: -n done, -p free)
visquad card <id> review|failed|done|todo|taken '<hash and a summary line>'
visquad card is <id> done                        # exit 0 if so: visquad park 'visquad card is <id> done'
visquad card show <id>
```

`-n` — cards it comes after; `-p` — paths (prefixes) in the repo the card touches: two taken cards with nested
paths do not run at the same time. The orchestrator hands cards out; `-w` gives the agent its own worktree when
others work in the same repo in parallel.

## The done condition

A condition is one line of shell, run from the repo root (or the agent's worktree); `exit 0` = met.

1. **It checks behaviour, not traces of work.** Not `test -f report.md`, not `grep TODO` — empty work satisfies
   those. Yes: a test, a run on an input with the output compared, a number from the output against a threshold.
2. **It fails now.** After adding a card run `visquad card check <id>`: a condition that already says `ok` checks
   nothing. The exception is a "do not break anything" condition: `make test` next to the new one.
3. **Deterministic and self-contained.** No network, no human, no "look at it"; seconds to minutes.
   Long ones go into a script in the repo that the condition calls.
4. **It cannot be gamed.** A test that does not exist yet and that the agent will write itself is a weak condition:
   the agent will write one that passes. The test or reference output is written by whoever adds the card, or the
   condition compares against something the agent does not touch (`-p` does not include the reference).
5. **If you cannot write a condition, the task is not understood.** Ask the user before adding the card.

Bad -> good:

| bad | good |
|---|---|
| `test -f src/parser.py` | `pytest -q tests/test_parser.py` (test written before the card) |
| `grep -q 'def parse_header' src/parser.py` | `./run cases/header.txt \| grep -q '"header": "ok"'` |
| "it is faster" | `scripts/bench.sh parse \| awk '{exit !($1 < 3.0)}'` |
| `true` | nothing: do not add such a card |

## If you are the agent on a card

- Took a card yourself (`visquad card <id> taken`, not via `card run`): you are recorded as the owner, the board shows your session.
  It is refused while another live agent owns the card. `visquad card <id> todo` returns it to the pool (owner and directory cleared).
- Ended a turn while the card is still `taken`: the Stop hook reminds you once - finish, hand in, `failed` or `visquad park`.
- Card ids are plain names (letters, digits, `_.-`); `add`, `run`, `check`, `is`, `show` are reserved.
- The conditions are your finish line. Do not change them and do not edit what they read as a reference.
- Check as you go: `visquad card check <id>`; the output of failing commands is in `~/.cache/visquad/cards/<id>.log`.
- Passed — commit and `visquad card <id> review '<hash> <summary line>'`.
- A condition is wrong or the task is impossible — `visquad card <id> failed '<why>'`; do not work around it.
