# The protocol

This is the normative description of how the team coordinates. The tool
implements it, the role charters explain it to an agent, and a person can follow
it by hand with `gh`. Where this page and the tool disagree, the tool is a bug:
the labels and markers below are the contract.

`VISION.md` and this file are the two documents a person owns. A change to
either takes the `vision` label and a person merges it.

## Objects

Everything is an issue or a pull request, and both are addressed the same way:

| the tool says | means |
| --- | --- |
| `issue/12` | issue 12 |
| `pr/7` | pull request 7 |

A pull request is *also* an issue to GitHub, but the tool keeps them apart: a
queue says which kind it holds, and a claim marker says `object=pr/7` or
`object=issue/12`. Nothing is ever claimed on one kind and released on the
other.

## Labels

Exactly one *queue* label per task, or one `fb:wip:<role>` while a role holds it.
The tool creates all of them in `fb-team init`.

| Label | On | Means | Written by |
| --- | --- | --- | --- |
| `fb:ready` | issue | specified, waiting for a builder | planner |
| `fb:changes` | pull request | a review asked for changes; the builder takes it before new work | reviewer |
| `fb:review` | pull request | waiting for a reviewer | builder |
| `fb:approved` | pull request | approved, waiting for the integrator | reviewer |
| `fb:blocked` | issue or PR | a person has to decide something | any role |
| `fb:wip:planner` | issue | a planner holds this task | `fb-team tick` |
| `fb:wip:builder` | issue or PR | a builder holds this task | `fb-team tick` |
| `fb:wip:reviewer` | PR | a reviewer holds this task | `fb-team tick` |
| `fb:wip:integrator` | PR | an integrator holds this task | `fb-team tick` |
| `vision` | issue or PR | a person's decision; the team may propose, not merge | a person |

A task has **one** label from the queue set at a time. The claim is what moves
it: `fb:ready` → `fb:wip:builder` while the builder works → `fb:review` on the
pull request when the work is ready. There is no `fb:done`: a task is done when
its pull request is merged and the `Closes #N` line closes the issue.

`fb:blocked` replaces the queue label. A blocked task is invisible to the loop
by design; unblocking it means a person writes the answer and moves the label
back.

## Markers

Every comment the tool writes starts with one line:

```
<!-- fb-team:v1 kind=claim role=builder object=issue/12 queue=fb:ready agent=builder@host-1234.1 until=1764800000 -->
```

Fields are `key=value`, space-separated, and the values never contain a space.
`v1` is the marker version; a reader that does not know a version ignores it.

| Field | Meaning |
| --- | --- |
| `kind` | `claim`, `release` or `event` |
| `role` | `planner`, `builder`, `reviewer` or `integrator`; `-` for `event` |
| `object` | `issue/12` or `pr/7` |
| `queue` | the label the task came from, or `-` |
| `agent` | `role@host-pid.N`: the process that claimed it, and the dispatch's generation |
| `until` | epoch seconds the claim is valid until; `0` on a release / event |

There is at most one live claim per role per object: the reader takes the newest
marker carrying that role. Two claims for the same role are a race, and the
newest wins; the older session's writes are the reviewer's problem to spot, not
the tool's to prevent.

Agents are told to put the marker at the top of every comment they write, with
`kind=claim` omitted (they write `role`, `task`, `agent`). Only the tool writes
`kind=claim` / `kind=release`: a claim is a fact about a lease, not an opinion.

`.N` is the dispatch's **generation**. A process bumps it for every attempt to
claim a task, and both the claim marker and the brief carry it, so the same loop
dispatching the same task twice writes two different markers and renders two
different briefs. That is not decoration: Freebuff refuses a message identical
to one it has already been sent, and without a generation a retry of a task
that never started is refused as a repeat.

## A task's life

```
        planner files it                    builder opens PR
              |                                   |
          fb:ready  --claim-->  fb:wip:builder  --handoff-->  fb:review
              ^                       |                          |
              |                       | launch failed            | claim
              |                       v                          v
              |                    release                 fb:wip:reviewer
              |                       |                          |
              |                       |            +-------------+-------------+
              |                       |            |             |             |
              |                       |        approve       changes        block
              |                       |            |             |             |
              |                       |      fb:approved   fb:changes     fb:blocked
              |                       |            |             |             |
              |                       |            |  builder claims, pushes   |
              |                       |            |  to the PR head, back to  |
              |                       |            |  fb:review                |
              |                       |            v
              |                       |      fb:wip:integrator
              |                       |            |
              |                       |        merge + close
              |                       |            v
              |                       |          main
              |                       |
              +---- lease expired ----+
```

The builder's handoff removes `fb:wip:builder` from the *issue* and puts
`fb:review` on the *pull request*. The issue has no label until it is closed by
the merge; if its pull request is abandoned, the planner re-queues or blocks it.

## Leases

A claim is a lease. It expires at `until`, which is the dispatch time plus
`--lease-minutes` (default 90). Expiry is the only clock in the system, and it
exists so a crashed session cannot hold a task forever.

A tick reconciles before it dispatches:

1. For every object carrying any `fb:wip:<role>` label, read that role's newest
   claim marker.
2. No marker, or `until` in the past: remove the wip label, add the queue label
   the marker names (or the role's default queue when there is no marker), and
   comment a `kind=release` marker with the reason (`lease-expired`,
   `no-marker`, `launch-failed`).
3. Otherwise leave it alone.

A lease is *not* extended by activity: a session that runs past its lease loses
the task, and its next write races the re-queued one. The role charters say to
stop before that happens. To extend a claim by hand, comment a `claim` marker
with a later `until`; to release early, comment a `release` marker and move the
label.

A dispatch that the supervisor refuses as a duplicate brief does not end its
lease. Nothing reached the session, so the tick renders the brief again with the
next generation and launches once more; only a second refusal releases the claim
with `launch-failed` and puts the task back in its queue. It is never a
`fb:blocked`: the reason a retry was refused is this process's message, not the
task's content.

## Dispatch order

A tick fills free slots up to `--max-parallel` (default 2) in this order:

| # | Role | Picks | Queue |
| --- | --- | --- | --- |
| 1 | integrator | the lowest-numbered approved pull request | `fb:approved` |
| 2 | reviewer | the lowest-numbered pull request awaiting review | `fb:review` |
| 3 | builder | the lowest-numbered change round, else the lowest-numbered issue | `fb:changes` on a PR, then `fb:ready` on an issue |
| 4 | planner | the next one to three issues, only when nobody is working and every other queue is empty | none — a local lease |

A tick gives each able role one slot per round and only then a second, so the
order is a priority for the first slot, not a rule that starves a lower role
when two reviews and a build queue compete for two slots (#20).

Lowest number first is the only priority inside a role, and it is deliberate:
the tool does not read a priority field, so an issue's order is the order
someone cared enough to write it. A planner keeps `fb:ready` at three issues or fewer; a longer
queue is a wish list.

The planner is the loop's answer to "what now?". It is also the one role that
could bury a queue under a planning round, so it only runs when the team is
idle: no live claim and no dispatch in the same tick.

The planner is the only role with no GitHub object to claim, because its output
— the issues — does not exist until it writes them. Its claim is therefore the
one exception: a lease file, `.team/planner.lease`, carrying `until=<epoch>`
and the session name. It expires exactly like a marker lease, a failed launch
removes it, and it is local for the same reason `PAUSED` is: there is no object
on GitHub to hold it, and inventing one (a "log" issue) would be a second
communication channel beside the issues themselves.

## The change round

A reviewer that wants changes moves the pull request to `fb:changes`. The next
tick dispatches a builder with:

- `--base <the pull request's head branch>` — the round starts at the work that
  was reviewed, not at `main`;
- `--branch fb/builder/pr-7` — a fresh worktree, so the previous one is left as
  evidence;
- a brief whose push line is `git push -u origin HEAD:<head branch>`, so the
  commits land on the pull request's own branch and the pull request updates.

That is why the tool asks `gh` for `headRefName` on that path and nowhere else.

## Failures

| What happened | What the protocol says |
| --- | --- |
| The launch is refused (vendor strike, launch gap, hours, no supervisor) | release the claim with `launch-failed`, put the task back in its queue, fail the tick (exit 2). `run` backs off `--backoff` seconds instead of retrying at `--interval`. |
| The brief is refused as a duplicate | render it again with the next generation and launch once more; a second refusal releases the claim with `launch-failed` and fails the tick. Never `fb:blocked`: the supervisor refused this process's text before starting anything. |
| The supervisor dies mid-turn | nothing to do: the lease expires and step 2 of the reconcile re-queues it. |
| The agent forgets its label move | the lease expires; the work may be duplicated, which is why the planner checks for an open pull request before queuing an issue. |
| A person needs to decide | `fb:blocked`, a comment naming the decision, and the task leaves every queue. |
| Two machines run the loop | not supported: both read the same labels and can claim the same task in the window between read and write. One dispatcher per repository. |
| GitHub is down or unauthenticated | the tick dies before dispatch (`gh_require`), with no claim written. A failure inside a tick leaves at most one stuck lease, which the next tick reaps. |

## Invariants

These are what the tests exist to protect:

1. A task is in at most one queue, and a queue label is present only when no
   role holds a claim.
2. A claim without a lease marker is treated as expired, never as live.
3. A failed dispatch leaves no claim and no `fb:wip:` label behind.
4. A dispatch never runs while `--max-parallel` sessions are live, and never
   starts a planner while another role was dispatched in the same tick.
5. The tool writes only: labels, comments carrying the marker, and files under
   `.team/`. It never commits, pushes, merges or closes.
