# Vision

A one-page goal, four roles, and a repository that improves itself while nobody
is watching.

> A person writes the vision once. A team of Freebuff agents reads it, decides
> what to do next, builds it, reviews it, and merges it — forever, in public, on
> GitHub — and the only thing a person has to do afterwards is change the
> vision.

This repository is both the platform and its first user. The loop described in
[`docs/protocol.md`](docs/protocol.md) is what the team uses to improve the
platform; the improvements are pull requests against this file's neighbours.

## What the team is trying to reach

A team that can take a goal in **prose** and move a **real repository** toward
it, with these properties:

1. **GitHub is the state.** If the website is down, the team is down. There is
   no private queue, no database and no local truth: an issue, a label and a
   comment are the whole coordination layer, so a person can read, audit or
   steer the team with the same tools they use to read a pull request.
2. **Every step is reviewable.** One task, one session, one branch, one pull
   request. The history of `main` is the history of the team's decisions.
3. **Nothing is lost when a machine dies.** A claim is a lease with an expiry,
   so a crashed session costs one lease, not a task. Briefs are regenerated;
   `.team/` holds nothing the loop cannot rebuild.
4. **A person stays the author of the goal.** The team may propose a vision
   change; only a person merges one. Everything else — code, tests, docs,
   protocol mechanics — is the team's to improve.
5. **Honest failure beats invented progress.** `blocked` is a first-class
   outcome. A tick that dispatches nothing is cheaper than a session that
   guesses at a decision a person has to make.
6. **Small enough to run on a phone.** The loop is one bash file, one optional
   Python file and `gh`; it has to be as usable on a Termux checkout as on a
   server.
7. **Watchable from a phone.** A person who is not at a keyboard can see what
   the team is doing *now*: the queues, the live leases with their remaining
   time, and the stream of claims, releases and results, as an Android app that
   reads the same GitHub state this document describes.

   The app shows two things and keeps them apart. **Work** — queues, leases,
   claims, results — comes from GitHub and nowhere else: the app never labels,
   comments, approves, merges or dispatches, and if the app and the website
   disagree, the website is right and the app is the bug. **The machine** —
   which sessions exist, what each is doing, which slot is free, the reason a
   launch was refused, and the loop's own backoff line — comes from the
   supervisor's read-only endpoint, because it is not on GitHub and never will
   be. That pane is labelled and read-only, it is never mistaken for
   coordination state, and when the supervisor cannot be reached the app says so
   instead of showing stale sessions as live.

## How "improvement" is judged

An improvement is a merged pull request that either:

- makes a documented check pass that did not before,
- makes the suite or a doc true again after it drifted, or
- adds a capability the vision above names, with a test that would fail without
  it.

A pull request that only moves code around is not an improvement unless the
vision's principles need it (for example, a refactor that lets the loop run on a
machine without `gh`). "It looks cleaner" is not an acceptance criterion.

## What the team must never do

- Merge without a reviewer's approval and green checks.
- Change `VISION.md` or `docs/protocol.md` without a person.
- Push to `main`, force-push a shared branch, or delete another agent's work.
- Invent a credential, a policy or a product decision.
- Hide a failure: a blocked task, a red check or a flaky test is reported, not
  worked around.

## How the vision changes

A person edits this file through a pull request labelled `vision`. The team may
open a `vision` issue arguing for a change, with the evidence; it may not merge
one. When the vision changes, the planner reads the new file on its next run:
nothing else has to be restarted.

## What is deliberately out of scope

- A general-purpose multi-agent framework. This is one organisation with four
  fixed roles; a new role is a change to the protocol, not a config file.
- Replacing CI. The team reads the checks; it does not run its own judgement of
  them.
- Autonomy over money. Hours, strikes and the vendor's limits are facts the
  loop backs off from, not budgets it decides.
- A general web UI, and any board that writes. GitHub is the UI; the phone
  board in point 7 is a read-only view of it.
