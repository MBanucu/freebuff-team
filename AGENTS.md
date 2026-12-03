# AGENTS.md

Rules for anyone — agent or person — changing this repository.

## What this repository is

Two things at once: a tool (`fb-team`) and the organisation that uses it to
improve itself. `VISION.md` is the goal, `docs/protocol.md` is the rules, and
`roles/*.md` is what the four roles are told. Those three are the product;
`src/` is how the loop is implemented.

`roles/` is content, not configuration: a role's charter is the brief an agent
receives, with `{{TASK}}`, `{{BRANCH}}`, `{{PUSH_TO}}`, `{{BASE}}`, `{{AGENT}}`,
`{{REPO}}` and `{{LEASE_MINUTES}}` substituted. If a brief needs a new fact,
add the placeholder to `render_brief` and to this list; an unsubstituted
`{{...}}` in a charter is a bug.

## The shipped artifact

- `fb-team` is one bash file, built from `src/` by `./build.sh`. **Edit `src/`,
  not the artifact.** `./build.sh --check` fails on a stale artifact, and CI
  runs it first.
- It may not gain a runtime dependency. `bash`, `git`, `gh` and the supervisor
  are the environment; `python3` is optional and only for `status`/`board`
  (`tools/board.py`). No `jq`, no JSON parser in the artifact.
- Keep the command surface flat: one command per verb, flags per command, and
  `help COMMAND` for each. `usage` in `src/70-help.sh` is the manual.
- A new function goes in the part that owns its area and in the map at the top
  of `src/00-head.sh`, which is hand-maintained and reviewed.

## The protocol

- `docs/protocol.md` and `VISION.md` are a person's: a change to either takes
  the `vision` label and a person merges it. The team may propose one.
- A new label, marker field or queue is a protocol change: it needs
  `docs/protocol.md`, `label_spec` in `src/50-commands.sh`, and a test in the
  area that owns the behaviour. The three drifting apart is the failure this
  repository exists to avoid.
- The tool writes labels and comments, never commits, merges or closes. Keep it
  that way: the safety argument in the README depends on it.

## Checks

```bash
bash build.sh --check      # the artifact matches src/
bash fb-team-test.sh       # every area (brief, tick, guards, board)
bash fb-team-test.sh tick  # one area while you work
```

A change to the loop needs a test in the area that owns it: `tick` for
selection, claims and dispatch, `guards` for pause/refusal/recovery, `brief` for
the charters, `board` for the view. The suite uses a file-backed fake `gh` and a
fake supervisor, so it needs no account and no network; do not add a test that
does.

Check counts must not drop. A pure move keeps the count; new behaviour says the
new count in its pull request.

## Commits and pull requests

- Commit style: `type: sentence (#issue)`, for example
  `fix: release a claim whose marker is gone (#12)`. Use a conventional type
  (`fix`, `feat`, `docs`, `test`, `refactor`) and one sentence.
- `main` only takes pull requests. Work on a branch, push it, open a PR; never
  push to `main`.
- Link the issue in the PR body and list what you actually ran.
- No AI attribution: no `Generated with ...` line, no `Co-Authored-By` trailer,
  no tool signature.

## Do not commit

`.team/` (briefs, `PAUSED`), `.worktrees/`, `.task.md`, `.agent-result`,
`session.cast*` and any local log. They are run state, and a fresh checkout must
be able to rebuild all of it from GitHub.
