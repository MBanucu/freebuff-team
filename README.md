# freebuff-team

A platform for a team of [Freebuff](https://freebuff.com) agents that works a
GitHub repository toward a written vision, indefinitely, without a person in
the loop between tasks.

An issue is a task. A label is a queue. A comment is a message. A pull request
is a deliverable. `VISION.md` is the goal. There is no database, no server and
no private state: if you can read the repository, you can read the team, and if
you can label an issue, you can steer it.

```text
                         VISION.md
                             |
                        [ planner ]  (only when the team is idle)
                             |
                        fb:ready issue
                             |
                        [ builder ]  one worktree, one branch
                             |
                 PR fb:review ------+
                             |        |
                       [ reviewer ]   | fb:changes -> [ builder ] (same PR)
                             |        |
                       fb:approved    |
                             |        |
                      [ integrator ] -+
                             |
                           main
```

This repository is the platform and its first user: the team's job is to improve
the platform toward [`VISION.md`](VISION.md), one merged pull request at a time.

## Contents

- [What it does](#what-it-does)
- [Requirements](#requirements)
- [Install](#install)
- [Quickstart](#quickstart)
- [The loop](#the-loop)
- [Commands](#commands)
- [The protocol in one screen](#the-protocol-in-one-screen)
- [Roles](#roles)
- [Guards and safety](#guards-and-safety)
- [Languages and layout](#languages-and-layout)
- [Limitations](#limitations)
- [Tests](#tests)
- [Operating it](#operating-it)

## What it does

`fb-team` is one bash file. A tick:

1. **reaps expired leases** — a claim is a label plus a `<!-- fb-team:v1 ... -->`
   comment carrying an `until` epoch; a claim past it goes back to its queue;
2. **picks the next task** in a fixed order: an approved pull request to merge,
   a pull request to review, a change round or a new issue to build, and only
   then — when nobody is working and nothing is queued — a planning round;
3. **claims it on GitHub** — moves the queue label to `fb:wip:<role>` and writes
   the claim marker, so a person sees the same state the tool does;
4. **renders the role's brief** from `roles/<role>.md` plus a generated
   reporting contract, into `.team/briefs/`;
5. **launches** `spawn-freebuff-agent start` on it, which creates a worktree and
   a branch and hands the brief to a Freebuff session.

`fb-team run` is that on a timer. That is the whole "endless": everything a tick
needs is on GitHub, so killing the loop costs one interval and at most one
lease.

The tool never edits code, commits, pushes, merges or closes anything. Those are
the agents' jobs, described in their charters, with the labels as the interface
between them.

## Requirements

- `gh`, authenticated, in a GitHub checkout.
- [`spawn-freebuff-agent`](https://github.com/MBanucu/freebuff-agent-supervisor)
  on `PATH` (or `FB_TEAM_SUPERVISOR=/path/to/it`) — the launcher. The team is a
  thin layer over it: it owns sessions, worktrees and the vendor's refusals.
- `python3` for `fb-team status` and `fb-team board` only. `tick` and `run`
  never touch it.
- A POSIX shell and `git`. No other runtime dependency, no build step.

On Termux the supervisor's own notes apply (tmux, a checkout under `$HOME`,
a wake lock for a run that outlives the screen). If `/usr/bin/env` does not
exist on your phone — Termux normally provides it through `termux-exec` — run
the tool as `bash fb-team`, and the suite already does.

## Install

Copy the artifact and the two directories it reads:

```bash
git clone <this repo> freebuff-team
ln -s "$PWD/freebuff-team/fb-team" ~/bin/fb-team   # or copy it
```

`fb-team` finds its role charters in `roles/` beside itself, so keep the
checkout together or set `FB_TEAM_ROLES`. It is one file because that is the
whole install: `chmod +x` and run.

Then, in the repository the team should work on:

```bash
fb-team init          # the label set; safe to re-run, creates no issue
```

## Quickstart

```bash
cd /path/to/the/repository
fb-team init

# See what the loop would do, without a label, a comment or a session:
fb-team tick --dry-run

# One real round (starts a Freebuff session, which costs a vendor hour):
fb-team tick

# The same, every five minutes, until Ctrl-C:
fb-team run --interval 300

# What is queued, what is in flight, what waits on a person:
fb-team status
```

To give the team its first task, write an issue with a `## Acceptance` block and
label it `fb:ready`. The planner will do that itself once the queue is empty;
there is no log issue to write to, because the issues are the conversation.

## The loop

A tick prints one summary line:

```
tick=ok repo=owner/name live=1/2 dispatched=1
```

and one line per decision. `--dry-run` prints the same lines and writes nothing:

```
would-dispatch role=builder task=issue/12 name=builder-issue-12 branch=fb/builder/issue-12 base=main queue=fb:ready
```

`run` backs off differently from a normal interval on purpose: a refused launch
(vendor strike, hours, launch gap, missing supervisor) sleeps `--backoff`
seconds (default 900) rather than `--interval`, because retrying inside the
vendor's window is how a refusal becomes a strike. A vendor **policy** refusal
is the one exception: when the brief itself is rejected as work handed over by
another agent, every role's next brief has the same shape, so the loop writes
`.team/PAUSED` and stops with `run=stopped reason=vendor-policy` instead of
re-sending it.

Pausing is a local file, `.team/PAUSED`, not a GitHub label: the loop is
single-machine by design (see [Limitations](#limitations)), and a pause should
work when `gh` does not.

## Commands

| Command | What it does |
| --- | --- |
| `fb-team init [--dry-run]` | create the label set; idempotent, creates no issue |
| `fb-team tick [--dry-run] [--no-plan] [--max-parallel N] [--lease-minutes N]` | one reconcile + dispatch round |
| `fb-team run [--interval S] [--max-ticks N] [--backoff S] [tick flags]` | tick forever |
| `fb-team status [--json\|--markdown]` | queues, leases, blocked tasks and the loop's last tick (needs `python3`) |
| `fb-team board` | `status --markdown`, for `BOARD.md` |
| `fb-team brief ROLE TASK` | print the exact brief a dispatch would write |
| `fb-team ask [--role R] [--base REF] TEXT...` | one session for a request with no issue behind it |
| `fb-team send NAME TEXT...` | type a follow-up into a live session |
| `fb-team pause [reason]` / `fb-team resume` | stop / restart dispatching on this machine |
| `fb-team help [COMMAND]` | the manual |

`fb-team brief builder issue/12` is the fastest way to see what an agent will be
told, and the suite uses it as the contract for the charters.

`ask` and `send` are the direct channel, for work that is not a queued task.
`fb-team ask 'make the board show the lease clock'` writes a brief from that
sentence alone — no issue, no claim, no label, so there is nothing to release
when the session ends — and starts one session on `fb/ask/<epoch>`; `fb-team
send ask-1764800000 'also update docs/operations.md'` types a follow-up into it.
Use the queues for work the team should keep doing, and `ask` for a one-off you
would otherwise have written into an issue just to hold the prompt.

## The protocol in one screen

Queues, one per task:

| Label | On | Waiting for |
| --- | --- | --- |
| `fb:ready` | issue | a builder |
| `fb:changes` | pull request | a builder, for a review round |
| `fb:review` | pull request | a reviewer |
| `fb:approved` | pull request | the integrator |
| `fb:blocked` | either | a person |

Claims: `fb:wip:planner`, `fb:wip:builder`, `fb:wip:reviewer`,
`fb:wip:integrator`, plus one comment that carries the lease:

```
<!-- fb-team:v1 kind=claim role=builder object=issue/12 queue=fb:ready agent=builder@host-1234.1 until=1764800000 -->
```

A label without that marker is treated as expired; a marker past `until` is
released with a `kind=release` comment and the task returns to its queue. Only
`VISION.md` and `docs/protocol.md` are a person's: a change to them takes the
`vision` label, and the team may propose one but not merge it.

The normative version, with the state machine and the invariants the tests
protect, is [`docs/protocol.md`](docs/protocol.md).

## Roles

Four fixed roles, one charter each in [`roles/`](roles/):

| Role | Owns |
| --- | --- |
| [planner](roles/planner.md) | the next 1–3 issues, ordered against the vision; never code |
| [builder](roles/builder.md) | one task to one pull request, with tests |
| [reviewer](roles/reviewer.md) | approve, request changes, or block; never merges |
| [integrator](roles/integrator.md) | re-read, merge with squash, verify the close |

A brief is a charter with the task substituted (`{{TASK}}`, `{{BRANCH}}`,
`{{PUSH_TO}}`, …) plus a generated footer carrying the marker, the result-file
contract and the safety rules. Add a role by adding a charter and teaching the
protocol; there is no config file.

## Guards and safety

- **The lease.** The only clock. A crashed session costs a task at most one
  lease (90 minutes by default).
- **Claim before launch, release on failure.** A refused or missing supervisor
  leaves no claim behind; the tick exits 2 and `run` backs off. A refusal no
  retry can fix — the branch or worktree is a leftover nobody is running, a
  preflight tool is missing — ends the task as `fb:blocked` with one comment
  naming the fix, instead of a loop.
- **Every dispatch has a generation.** The agent id ends in `.N` and both the
  brief and the claim carry it, so a retry of the same task reads differently.
  Freebuff refuses text it has already been sent; a brief refused that way is
  rendered again once, never blocked.
- **`--max-parallel`** (default 2) caps live sessions. On a phone, two is
  already ambitious.
- **The planner is last.** It runs only when nothing is queued and nobody is
  working, so a planning round cannot bury a build.
- **The tool is not a merge bot.** It never merges; the integrator does, with
  `gh`, after re-reading the checks. The tool cannot approve anything either.
- **Vision is a person's.** `vision` pull requests are never approved into
  `main` by the team.
- **No secrets on GitHub.** The charters forbid pasting tokens, cookies or
  `local.properties` into a comment; the markers carry names and epoch times
  only.

## Languages and layout

The mix is deliberate — each language is used for what it is best at here:

| Language | Where | Why |
| --- | --- | --- |
| Bash | `src/*.sh` → `fb-team`, `test/*.sh`, `build.sh` | the loop is process orchestration: `gh`, labels, leases, `tmux`/worktrees. No build, no runtime beyond what the supervisor already needs. |
| Python 3 (stdlib) | `tools/board.py` | the read-only board is a join over four `gh --json` reads; that is a JSON parser's job. Only `status`/`board` need it. |
| Java | `android/` | the phone board of point 7: one activity, no AndroidX, no Compose, no Gradle. `android/build.sh` builds the APK with `aapt2`/`javac`/`d8`; `android/test.sh` checks the board logic on a plain JDK. |
| Markdown | `VISION.md`, `roles/*.md`, `docs/*.md` | the actual product: what the agents are told and what a person reads. |
| YAML | `.github/workflows/suite.yml` | CI runs the same suite a person runs. |

```
fb-team              the shipped artifact (generated from src/)
src/                 one part per area; build.sh concatenates them
roles/               the four charters, and the briefs' source
docs/                protocol.md (normative), operations.md (running it)
tools/board.py       the read-only view
android/             the phone board: Java, no Gradle, built by android/build.sh
test/                areas + a file-backed fake gh + a fake supervisor
.team/               local state: briefs, PAUSED (git-ignored)
```

The phone board is the read-only screen of `VISION.md` point 7: the five queues
and the live leases with their remaining minutes, read from the REST API and
refreshed on a timer. It cannot label, comment, approve, merge or dispatch, so
GitHub stays the only truth. `android/build.sh` needs `APKBUILD` (a Gradle-free
APK builder) and an SDK; CI has no Android SDK and runs `android/test.sh` only,
which checks the reading logic without Android.

## Limitations

Stated plainly, because a loop that pretends otherwise is worse than no loop:

- **One dispatcher per repository.** Two machines running `run` can both claim
  the same task in the window between reading the label and writing it. GitHub
  has no compare-and-swap for labels.
- **A lease is not a heartbeat.** An agent that works past `until` loses the
  task even if it is alive. The charters say to stop before that; nothing
  enforces it.
- **A forgotten label move duplicates work.** The expired claim re-queues the
  task; the planner is told to check for an open pull request first, but a
  second builder can still start.
- **The vendor controls capacity.** Hours, strikes and the launch gap are the
  supervisor's and Freebuff's; the team only backs off. `FB_TEAM_AUTO_STOP=1`
  lets the supervisor stop finished sessions so they do not hold a slot.
- **Worktrees accumulate.** Nothing here removes a worktree or a branch: they
  are the audit trail, and a person prunes them.
- **`status` needs `python3`.** `tick` does not.
- **The team cannot change its own rules.** `VISION.md` and `docs/protocol.md`
  take a person's merge; everything else is fair game.

## Tests

```bash
./fb-team-test.sh          # build check, then every area
./fb-team-test.sh tick     # one area
```

Each area runs in its own process with its own temp repository, a fake `gh`
backed by files and a fake supervisor, so no account, network or session is
needed. The areas are `brief`, `tick`, `guards` and `board`; each prints one
`ok N checks` line, and a failure prints `FAIL area: label` with the output that
failed.

`./build.sh` regenerates `fb-team` from `src/`; `./build.sh --check` fails when
the committed artifact is stale, and CI runs it first.

## Operating it

[`docs/operations.md`](docs/operations.md) covers running the loop for days:
tmux and wake locks, cron, the vendor's budget, what to do when a claim is
stuck, and how to hand the vision to a new goal.
