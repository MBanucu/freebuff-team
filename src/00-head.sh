#!/usr/bin/env bash
# fb-team - run a team of Freebuff agents against a GitHub repository.
#
# The repository is the organisation. An issue is a task, a label is a queue, a
# comment is a message, a pull request is a deliverable, and the repository's
# own `VISION.md` is the goal the team keeps improving toward. This tool reads
# that state, claims the next piece of work and hands it to
# `spawn-freebuff-agent` (Freebuff's supervisor); it never edits a file,
# commits, merges or closes anything itself.
#
# Map. One block per `# ---- <area> ----` banner, in file order, naming the
# part in src/ that owns it and the functions defined under it at column 0.
#
#   the vocabulary and helpers [src/00-head.sh]
#     die, say, note, now, iso, is_num, have, opt_value, self_dir
#   GitHub reads and writes [src/10-gh.sh]
#     gh_require, repo_slug, numbers, title_of, pr_head, labels_of
#     comments_of, comment_on, edit_labels, label_create, iso_url
#   the brief a role receives [src/20-brief.sh]
#     valid_role, render_brief, brief_footer, cmd_brief
#   the tick [src/30-tick.sh]
#     marker, agent_id, claim_field, default_queue, paused
#     claim, release_claim, reconcile, wip_count, first_number, starved
#     planner_lease, planner_hold, planner_release, planner_busy
#     json_str, iso_at, loop_write
#     live_session, missing_tool, brief_refused, refusal_reason, blocked_hint
#     block_claim
#     next_task, dispatch
#     launch_reason, launch_message, launch, tick_run, cmd_tick
#   the loop [src/40-run.sh]
#     cmd_run
#   the other commands [src/50-commands.sh]
#     label_spec, cmd_init, cmd_pause, cmd_resume, board_run
#     cmd_status, cmd_board, cmd_ask, cmd_send
#   the manual [src/70-help.sh]
#     usage, usage_for
#   the dispatch [src/99-dispatch.sh]
#     no functions
set -euo pipefail

PROG=${0##*/}
ROLES='planner builder reviewer integrator'

# The queue a task sits in. One label per state, named in docs/protocol.md.
LABEL_READY='fb:ready'
LABEL_CHANGES='fb:changes'
LABEL_REVIEW='fb:review'
LABEL_APPROVED='fb:approved'
LABEL_BLOCKED='fb:blocked'
LABEL_WIP='fb:wip'

# The marker every comment this tool writes starts with. A reader greps for it;
# a lease is read back out of it, so an operator can release a claim by hand.
MARK='fb-team:v1'

self_dir() {
    local self=$0 target
    case $self in
        */*) ;;
        *) self=$(command -v -- "$self" 2>/dev/null || printf '%s' "$0") ;;
    esac
    # Install's `ln -s` puts the tool on PATH and its charters next to the real
    # file, so the symlink is followed before the directory is taken.
    while [ -L "$self" ]; do
        target=$(readlink -- "$self") || break
        case $target in
            /*) self=$target ;;
            *) self=$(dirname -- "$self")/$target ;;
        esac
    done
    CDPATH='' cd -- "$(dirname -- "$self")" && pwd
}

TOOL_DIR=$(self_dir) || exit 1

TEAM_DIR=${FB_TEAM_DIR:-.team}
SUPERVISOR=${FB_TEAM_SUPERVISOR:-spawn-freebuff-agent}
GH=${FB_TEAM_GH:-gh}
PYTHON=${FB_TEAM_PYTHON:-python3}
ROLES_DIR=${FB_TEAM_ROLES:-$TOOL_DIR/roles}
BASE=${FB_TEAM_BASE:-main}
MAX_PARALLEL=${FB_TEAM_MAX_PARALLEL:-2}
# Per-role dispatch spacing: ROLE=SECONDS. The reviewer default is the answer
# to 2026-12-03, when three reviewer briefs in fifteen minutes were refused as
# one message sent over and over (#29).
LEASE_MINUTES=${FB_TEAM_LEASE_MINUTES:-90}
INTERVAL=${FB_TEAM_INTERVAL:-300}
BACKOFF=${FB_TEAM_BACKOFF:-900}
AUTO_STOP=${FB_TEAM_AUTO_STOP:-0}
GAPS=${FB_TEAM_GAPS:-reviewer=1800}
# Per-role model: ROLE:NAME. The vendor allows one concurrent session per
# model, so spreading roles over models is what makes them parallel at all
# (#15). Empty means every role launches on the client's own default.
MODELS=${FB_TEAM_MODELS:-}

# Per-invocation state, set by tick's parser.
DRY_RUN=no
NO_PLAN=no
# The dispatch generation: bumped for every launch attempt, so two dispatches
# of the same task from this process never render the same brief.
DISPATCH_GEN=0
# The supervisor's own words on a failed launch, set by `launch` and read by
# `refusal_reason` and the loop's report. Empty when the launch failed before
# the supervisor ran; LAUNCH_RC is its exit status, 127 when it is missing.
LAUNCH_SAID=''
LAUNCH_RC=0

die() {
    printf '%s: %s\n' "$PROG" "$*" >&2
    exit 1
}

say() {
    printf '%s\n' "$*"
}

note() {
    printf '%s\n' "$*" >&2
}

now() {
    date +%s
}

iso() {
    date -u +%Y-%m-%dT%H:%M:%SZ
}

is_num() {
    case ${1:-} in
        ''|*[!0-9]*) return 1 ;;
    esac
    return 0
}

have() {
    command -v -- "$1" >/dev/null 2>&1
}

# opt_value FLAG VALUE... -> VALUE, or a usage error. A flag's value may not be
# empty or start with a dash: every value this tool takes is a name or a
# positive number, and a swallowed flag reads as a value that makes no sense
# later, far from the typo.
opt_value() {
    [ $# -ge 2 ] || die "$1 needs a value"
    case $2 in
        ''|-*) die "$1 needs a value" ;;
    esac
    printf '%s' "$2"
}

# The loop's own report, `.team/loop.json`: what this process and its last tick
# did. It is written for a reader, never read back by a decision, so a missing
# or stale file costs one tick and nothing else.
LOOP_STARTED=$(iso)
LOOP_PID=$$
LOOP_TICK_AT=''
LOOP_TICK_STATE=''
LOOP_DISPATCHED=0
LOOP_BACKOFF_SECONDS=0
LOOP_BACKOFF_UNTIL=''
LOOP_BACKOFF_REASON=''
LOOP_ATTEMPT_ROLE=''
LOOP_ATTEMPT_TASK=''
LOOP_ATTEMPT_NAME=''
LOOP_ATTEMPT_RESULT=''
LOOP_ATTEMPT_REASON=''
LOOP_ATTEMPT_MESSAGE=''
LOOP_OK_AT=''
LOOP_OK_ROLE=''
LOOP_OK_TASK=''
LOOP_OK_RESULT=''
LOOP_PAUSE_ROLE=''
LOOP_PAUSE_UNTIL=''
