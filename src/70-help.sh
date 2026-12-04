# ---- the manual ----

usage() {
    cat <<EOF
$PROG - a team of Freebuff agents working a GitHub repository, forever.

The repository is the organisation: an issue is a task, a label is a queue, a
comment is a message, a pull request is a deliverable, VISION.md is the goal.

  $PROG init [--dry-run]
        create the queue labels (idempotent; creates no issue)

  $PROG tick [--dry-run] [--no-plan] [--max-parallel N] [--lease-minutes N]
            [--gap ROLE=SECONDS] [--model ROLE:NAME]
        one round: release expired leases, then claim and dispatch queued work

  $PROG run [--interval S] [--max-ticks N] [--backoff S] [tick flags]
        tick forever; a refused launch backs off instead of retrying at once

  $PROG status [--json|--markdown]
        queues, in-flight leases, blocked tasks and the loop's last tick
        (needs python3)

  $PROG board
        status as Markdown, for BOARD.md

  $PROG brief ROLE TASK [--agent ID]
        print the brief a role would receive (TASK is issue/12, pr/7, plan, 12)

  $PROG ask [--role ROLE] [--base REF] [--dry-run] TEXT...
        start one session for a request with no issue behind it

  $PROG send NAME TEXT...
        type a follow-up into a live session (the supervisor's send)

  $PROG pause [reason]
  $PROG resume
        stop or restart dispatching on this machine; nothing in flight is killed

  $PROG help [COMMAND]

Roles, in dispatch order: integrator, reviewer, builder, planner. A planner
runs only when the other three queues are empty, so the loop never plans over
a backlog.

Environment:
  FB_TEAM_DIR           local state directory (default: .team)
  FB_TEAM_SUPERVISOR    the launcher (default: spawn-freebuff-agent)
  FB_TEAM_GH            the GitHub CLI (default: gh)
  FB_TEAM_PYTHON        the renderer for status/board (default: python3)
  FB_TEAM_ROLES         role charters (default: roles/ beside this file)
  FB_TEAM_BASE          base branch a session starts from (default: main)
  FB_TEAM_MAX_PARALLEL  live sessions allowed at once (default: 2)
  FB_TEAM_LEASE_MINUTES how long a claim is believed (default: 90)
  FB_TEAM_INTERVAL      seconds between ticks in run (default: 300)
  FB_TEAM_BACKOFF       seconds to wait after a refused launch (default: 900)
  FB_TEAM_AUTO_STOP     1 asks the supervisor to stop finished sessions

The protocol - every label, marker and lease - is docs/protocol.md.
EOF
}

usage_for() {
    case $1 in
        init)
            printf 'usage: %s init [--dry-run]\n\nCreate the label set in this repository. Nothing else: the loop needs no\nissue of its own, because the tasks are the issues. Idempotent.\n' "$PROG"
            ;;
        tick)
            printf 'usage: %s tick [--dry-run] [--no-plan] [--max-parallel N] [--lease-minutes N] [--gap ROLE=SECONDS] [--roles DIR]\n\nRelease expired leases, then dispatch up to the free slots, integrator first\nand planner last. --dry-run prints the same decisions without a label, a\ncomment or a session. --no-plan leaves the planner role off. --gap spaces a\nrole\x27s dispatches: the reviewer waits 1800 s by default, because three\nreviewer briefs in fifteen minutes were refused as one message sent over and\nover, and a role whose last dispatch is younger than its gap waits for the\nnext tick (the line says gap=ROLE wait=NS). --model hands a role\x27s launch to\nthe supervisor as --model NAME: the vendor allows one concurrent session per\nmodel, so putting roles on different models is what makes them parallel. A\nrole with no entry keeps the client\x27s own default, and the dispatch line\nnames the model it used.\n' "$PROG"
            ;;
        run)
            printf 'usage: %s run [--interval S] [--max-ticks N] [--backoff S] [tick flags]\n\nTick forever. Ctrl-C stops between ticks. A tick that could not launch a\nsession (the vendor refused, the supervisor is missing) sleeps --backoff\nseconds instead of --interval, so a refusal is not retried in a tight loop.\nA vendor policy refusal (the brief reads as work handed over by another\nagent) is the exception: every role\x27s brief has that shape, so the loop\nwrites PAUSED and stops with run=stopped reason=vendor-policy.\n' "$PROG"
            ;;
        status)
            printf 'usage: %s status [--json|--markdown]\n\nRead the queues, the leases and the loop s last report (.team/loop.json) and\nprint them. One `loop ...` line says what the last tick did and why; with no\nreport it reads `loop state=not-running`. Read-only, and the only command\nthat needs python3 (tools/board.py).\n' "$PROG"
            ;;
        brief)
            printf 'usage: %s brief ROLE TASK [--agent ID]\n\nPrint the exact brief a dispatch would write. ROLE is one of: %s.\nTASK is issue/12, pr/7, plan (the planner s round) or a bare issue number.\n' "$PROG" "$ROLES"
            ;;
        pause)
            printf 'usage: %s pause [reason]\n\nWrite %s/PAUSED. A tick on this machine then prints\n`tick=skipped reason=paused` and changes nothing. Sessions already running\nare not stopped.\n' "$PROG" "$TEAM_DIR"
            ;;
        resume)
            printf 'usage: %s resume\n\nRemove %s/PAUSED. The next tick dispatches from the queues\nagain.\n' "$PROG" "$TEAM_DIR"
            ;;
        board)
            printf 'usage: %s board > BOARD.md\n\nPrint the team board as Markdown. Needs python3.\n' "$PROG"
            ;;
        ask)
            printf 'usage: %s ask [--role ROLE] [--base REF] [--dry-run] TEXT...\n\nStart one session whose whole brief is TEXT: no issue, no claim, no label.\nROLE defaults to builder. Nothing is queued, so nothing is released when the\nsession ends; the name it prints is what `%s send` steers.\n' "$PROG" "$PROG"
            ;;
        send)
            printf 'usage: %s send NAME TEXT...\n\nType a follow-up into a live session, through the supervisor. NAME is what\nthe tick or `%s ask` printed (builder-issue-12, ask-1764...). Text that\nstarts with a dash goes after --.\n' "$PROG" "$PROG"
            ;;
        *)
            printf '%s: no help for %s (try %s help)\n' "$PROG" "$1" "$PROG" >&2
            return 2
            ;;
    esac
}
