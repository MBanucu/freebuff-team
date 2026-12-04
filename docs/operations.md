# Operating the loop

A tick is cheap, boring and safe to re-run. This page is about the part that is
not: leaving it running for days, on a phone or a server, spending a vendor
budget, and recovering when something sticks.

## Before the first tick

1. `gh auth status` succeeds and the checkout has an `origin` on GitHub.
2. `spawn-freebuff-agent` is on `PATH` and can start one session by hand. If it
   cannot, the team cannot either — the supervisor's `status` and `stop` are the
   tools you will need at 3am.
3. `fb-team init` created the label set (it creates no issue: the tasks are
   the issues).
4. The repository has a `VISION.md` and an `AGENTS.md`. The charters point every
   agent at both; without them a builder invents conventions.
5. Try `fb-team tick --dry-run` and read the plan. If it names a task you did
   not expect, fix the labels before a session spends an hour on it.

## Running it for days

### On a workstation or server

`tmux` keeps the loop alive across a disconnect:

```bash
tmux new -s fb-team 'cd /srv/repo && fb-team run --interval 300 2>&1 | tee -a .team/run.log'
```

`systemd` is the same thing with a restart policy:

```ini
[Service]
WorkingDirectory=/srv/repo
ExecStart=/usr/local/bin/fb-team run --interval 300
Restart=on-failure
RestartSec=60
```

The loop holds no state that a restart loses, so `Restart=always` is fine.

### On a phone (Termux)

- Keep the checkout under `$HOME`, never on `~/storage/shared`.
- `termux-wake-lock` before `fb-team run`, or the phone sleeps the loop.
- Run `bash fb-team` if `/usr/bin/env` is missing (no `termux-exec`).
- Two sessions (`--max-parallel 2`) is the ceiling worth trying on four cores;
  one is the honest default for a phone.
- `FB_TEAM_AUTO_STOP=1` asks the supervisor to stop a session when its turn
  ends, so an idle TUI does not hold the vendor slot.

### From cron

One tick per interval is enough; the labels are the memory:

```cron
*/5 * * * * cd /srv/repo && fb-team tick --no-plan >>.team/cron.log 2>&1
```

`--no-plan` is worth it in cron: planning deserves a person's eye on the first
few rounds, and a planner that runs every five minutes burns hours.

## The budget

Freebuff's hours, model prices and the automated-use detector are the vendor's.
The team inherits them and only ever backs off:

- a refused launch exits the tick with 2; `run` sleeps `--backoff` (900 s);
- a vendor **policy** refusal (the brief is rejected as work handed over by
  another agent) is the exception: the tick writes `PAUSED` and exits 3, and
  `run` stops with `run=stopped reason=vendor-policy`, because the next brief
  from any role reads the same way;
- the supervisor's own launch gap (600 s by default) refuses a burst of launches
  even when the team asks for them;
- `FB_TEAM_AUTO_STOP=1` and the supervisor's `--keep-warm`/`gc` decide whether a
  finished session keeps its hour.

If the account is out of hours, the loop keeps ticking and keeps being refused.
That is intentional: it costs nothing, and the next day's reset picks the queue
up unchanged. If you would rather it stop, `fb-team pause out of hours`.

### Spacing a role's dispatches

A role's brief is its charter plus the task, so two dispatches in the same
quarter hour read to the vendor as one message sent over and over — that is
what drew the strike on 2026-12-03 (three reviewer briefs in fifteen minutes).
`--gap ROLE=SECONDS` (repeatable, comma-separated) keeps a role's launches
apart, and the `reviewer` default is 1800 s:

```
fb-team tick --gap reviewer=1800 --gap builder=60
```

The last dispatch of each role is kept in `.team/last-dispatch-ROLE`, so a new
process respects it too; a role whose gap has not elapsed is skipped and the
tick names it (`gap=reviewer wait=1740s`), and `status`/the board print the
same `gap role=reviewer wait=1740s` line from `.team/last-dispatch-ROLE` while
the wait stands — an empty queue with a reason instead of an idle one. `--gap ROLE=0` turns it off for that
role, and a role with no `--gap` and no default keeps today's behavior.

### One model per role

The vendor allows one concurrent session per model and a smaller account-wide
cap, so four agents asking for the default model is one slot and a refusal, not
four slots of work. `--model ROLE:NAME` (repeatable, comma-separated; or
`FB_TEAM_MODELS='builder:…,reviewer:…'`) passes the name through to the
supervisor's `--model`:

```
fb-team run --model builder:Fast --model reviewer:Slow --model integrator:Fast
```

The dispatch line names what it used (`dispatch=ok role=builder ... model=Fast`),
so a log answers "which model was that". `status` and the board read the same
`FB_TEAM_MODELS` and print one `model role=NAME` line per role, with `-` where
the client's default applies — the board cannot see a `--model` flag passed to
one tick, so the environment is the only place it reads. A role with no entry
keeps the client's own default: no model name is invented here, and the picker
still owns the names.

## Reading the board

`fb-team status` prints one line per queue and per claim, and one for the
loop itself:

```
repo=owner/name
paused=no
loop state=ok
queue role=builder label=fb:ready kind=issue count=3 oldest=12
queue role=builder label=fb:changes kind=pr count=0 oldest=-
...
wip role=builder task=issue/12 agent=builder@phone-4411.1 remaining=41
blocked task=issue/9 title=Pick a license reason=branch-exists
```

The `loop` line is the last tick's own report, kept in `.team/loop.json`:
`state=ok` when it finished, `state=skipped` while `PAUSED` holds, and
`state=backoff` when a launch was refused — with the supervisor's own reason
and sentence, and the window the loop will wait:

```
loop state=backoff reason=dispatch-refused until=2026-12-03T14:17:11Z attempt=builder issue/2 refused:brief-refused
```

`loop state=not-running` means no tick has written on this machine yet. The
file is a report, not a decision: no tick reads it, deleting it costs one tick,
and it is replaced by `mv` so a reader never sees it half-written.

When a vendor strike paused a role, the same report carries the pause and the
board and `status` draw it under the loop line, so an empty queue has a reason:

```
paused-role role=reviewer until=2026-12-04T00:00:00Z reason=vendor-strike
```

The line is left out when the reset time has passed or cannot be read: a pause
that no longer stands is not a fact worth drawing.

The `reason=` code is `-` for a task a person blocked by hand, and one of
`branch-exists`, `worktree-exists` or `missing-tool` for one the tick blocked
after a refusal (see [Recovery](#recovery)).

`--json` is the same data for a script (`"loop"` is absent when no tick has run),
`fb-team board > BOARD.md` is the Markdown version to commit or paste. The
board is a read; it changes nothing.

## Recovery

**A claim looks stuck and the session is dead.** Wait for the lease, or release
it by hand:

```bash
gh issue edit 12 --remove-label fb:wip:builder --add-label fb:ready
gh issue comment 12 --body '<!-- fb-team:v1 kind=release role=builder object=issue/12 queue=fb:ready agent=- until=0 -->
released by hand, session died'
```

**A task is claimed twice.** The newest claim wins for the tool, but two agents
may be writing. Stop the older session (`spawn-freebuff-agent stop NAME`), let
the lease expire, and re-queue. Then read the planner's last log comment: a
duplicate is almost always an issue queued while its pull request was open.

**A pull request is approved but never merges.** Check `fb:approved` is on the
PR (not the issue), that no `fb:wip:` label is left, and that
`gh pr checks <n>` is green. An integrator session that dies leaves
`fb:wip:integrator` behind until the lease expires.

**The loop dispatches nothing and prints `tick=idle ... reason=full`.** Every
slot is held by a lease. Look at `wip` lines in `status`; either the sessions
are real, or the leases are stale and the next reconcile will release them.

**The loop refuses everything with `launch=no`.** Read the supervisor's line: a
strike and an hours refusal are the vendor's, a missing tmux/freebuff is the
machine's. The team's tick is not the problem.

**A task is labelled `fb:blocked` after a refused dispatch.** The supervisor
said something no retry fixes — the branch or worktree is a leftover from a
session that is not running, or a preflight tool is missing — so the tick
released the claim, wrote one comment quoting the sentence and naming the fix,
and stopped dispatching the task. Do what the comment says, then move the label
back to `fb:ready` (or `fb:changes` for a pull request). A refusal a retry can
fix (a concurrency limit, the launch gap, a network error, a worktree a live
session still holds) never blocks anything: the task goes back to its queue and
the next tick tries again.

**A brief is refused as a duplicate.** The supervisor refuses text it has
already been sent; nothing reached the session, so the tick renders the brief
again with the next generation (`agent=...-19719.2`) and launches once more. A
`dispatch=retry ... reason=brief-refused` line followed by `dispatch=ok` is the
system working. If both attempts are refused, the task stays in its queue and
the tick exits 2, which `run` backs off from; the fix is on this machine, not in
the task — read the supervisor's sentence.

**The vision is done.** Do not leave the planner inventing work: change
`VISION.md` through a `vision` pull request, then `fb-team pause`. A loop with
no goal is the only failure mode this design cannot detect.

## Environment

| Variable | Default | What it changes |
| --- | --- | --- |
| `FB_TEAM_DIR` | `.team` | where briefs, `PAUSED` and the loop's report live |
| `FB_TEAM_SUPERVISOR` | `spawn-freebuff-agent` | the launcher binary |
| `FB_TEAM_GH` | `gh` | the GitHub CLI |
| `FB_TEAM_PYTHON` | `python3` | the board renderer's interpreter |
| `FB_TEAM_ROLES` | `roles/` beside the tool | the charters |
| `FB_TEAM_BASE` | `main` | the branch a session starts from |
| `FB_TEAM_MAX_PARALLEL` | `2` | live sessions allowed |
| `FB_TEAM_LEASE_MINUTES` | `90` | how long a claim is believed |
| `FB_TEAM_INTERVAL` | `300` | seconds between ticks in `run` |
| `FB_TEAM_BACKOFF` | `900` | seconds after a refused dispatch |
| `FB_TEAM_AUTO_STOP` | `0` | `1` lets the supervisor stop finished sessions |

Flags win over the environment for the run they are given; `run` forwards its
unknown flags to `tick`, so `fb-team run --max-parallel 1 --no-plan` works.
