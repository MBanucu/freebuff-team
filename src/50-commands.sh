# ---- the other commands ----

# The label set `init` creates, one `name|colour|description` per line. A label
# that already exists is updated (`--force`), so init is safe to re-run.
label_spec() {
    cat <<'EOF'
fb:ready|0e8a16|Specified and waiting for a builder
fb:changes|fbca04|A review asked for changes; the builder picks it up first
fb:review|1d76db|A pull request waiting for a reviewer
fb:approved|0e8a16|Reviewed and waiting for the integrator to merge
fb:blocked|b60205|A person has to decide something before this can move
fb:log|c5def5|The team log issue that `fb-team` comments into
fb:wip:planner|ededed|A planner currently holds this task
fb:wip:builder|ededed|A builder currently holds this task
fb:wip:reviewer|ededed|A reviewer currently holds this task
fb:wip:integrator|ededed|An integrator currently holds this task
vision|d4c5f9|Changes VISION.md; only a person merges these
EOF
}

log_body() {
    cat <<'EOF'
This issue is the team's log. `fb-team` comments here when a role is
dispatched, when a lease expires, and when the loop is paused or resumed; the
comments are informational, and the queues themselves are the labels on the
other issues and pull requests.

The team reads [`VISION.md`](../blob/main/VISION.md) as its goal and
[`docs/protocol.md`](../blob/main/docs/protocol.md) as its rules.

## Operating this loop

```bash
fb-team init       # labels and this issue (idempotent)
fb-team tick       # one round: reconcile leases, dispatch what is queued
fb-team run        # the same, every --interval seconds
fb-team status     # queues, leases, blocked tasks
fb-team pause      # stop dispatching; nothing in flight is killed
```

A commit to `main` only lands through a pull request, and the integrator only
merges one that a reviewer approved. Leave this issue open: its number is what
the planner role works on.
EOF
}

cmd_init() {
    local dry=no name colour description num existing
    while [ $# -gt 0 ]; do
        case $1 in
            --dry-run) dry=yes; shift ;;
            -h|--help)
                usage_for init
                exit 0
                ;;
            *) die "init: unknown argument $1" ;;
        esac
    done
    gh_require
    while IFS='|' read -r name colour description; do
        [ -n "$name" ] || continue
        if [ "$dry" = yes ]; then
            say "would-create label=$name"
            continue
        fi
        if label_create "$name" "$colour" "$description" >/dev/null 2>&1; then
            say "label=ok name=$name"
        else
            note "label=failed name=$name"
        fi
    done <<<"$(label_spec)"

    existing=$(log_issue)
    if [ -n "$existing" ]; then
        say "log=existing issue=$existing"
        return 0
    fi
    if [ "$dry" = yes ]; then
        say "would-create log=team-log"
        return 0
    fi
    num=$("$GH" issue create --title 'Team log' --body "$(log_body)" --label "$LABEL_LOG" | iso_url)
    is_num "$num" || die "init: gh issue create printed no issue number"
    say "log=created issue=$num"
}

cmd_pause() {
    local reason=${1:-'by the operator'} n
    mkdir -p "$TEAM_DIR"
    printf '%s %s\n' "$(iso)" "$reason" >"$TEAM_DIR/PAUSED"
    say "paused=yes file=$TEAM_DIR/PAUSED"
    # The log comment is a courtesy: pause must work on a machine with no gh,
    # so it never fails the command.
    if have "$GH" && repo_slug >/dev/null 2>&1; then
        n=$(log_issue)
        if [ -n "$n" ]; then
            comment_on issue "$n" \
                "$(marker event - - - - 0)"$'\n'"The loop is paused: $reason. Nothing in flight is stopped; no new task is dispatched on this machine until \`fb-team resume\`." || true
        fi
    fi
}

cmd_resume() {
    local n
    rm -f "$TEAM_DIR/PAUSED"
    say "paused=no file=$TEAM_DIR/PAUSED"
    if have "$GH" && repo_slug >/dev/null 2>&1; then
        n=$(log_issue)
        if [ -n "$n" ]; then
            comment_on issue "$n" \
                "$(marker event - - - - 0)"$'\n'"The loop is resumed; the next tick dispatches from the queues." || true
        fi
    fi
}

# The read-only view is tools/board.py. It is the one Python in the tool: the
# queues, leases and titles are a join over four `gh --json` reads, which is
# exactly what a JSON parser is for and what bash is worst at. `tick` does not
# need it.
board_run() { # format
    have "$PYTHON" ||
        die "this view needs $PYTHON (tools/board.py); FB_TEAM_PYTHON names another binary"
    [ -f "$TOOL_DIR/tools/board.py" ] ||
        die "missing tools/board.py beside $PROG"
    "$PYTHON" "$TOOL_DIR/tools/board.py" \
        --format "$1" \
        --gh "$GH" \
        --team-dir "$TEAM_DIR"
}

cmd_status() {
    local format=text
    while [ $# -gt 0 ]; do
        case $1 in
            --json) format=json; shift ;;
            --markdown) format=markdown; shift ;;
            -h|--help)
                usage_for status
                exit 0
                ;;
            *) die "status: unknown argument $1" ;;
        esac
    done
    board_run "$format"
}

cmd_board() {
    [ $# -eq 0 ] || die "board takes no arguments (write the output to a file instead)"
    board_run markdown
}

# ask: one session for a request that has no issue behind it. Nothing is
# claimed and nothing is labelled, because both of those exist to hand a GitHub
# task back to its queue. The session's name is printed so `fb-team send` can
# steer it, and the brief is kept in .team/briefs/ like any other.
#
# The supervisor's `start` requires a numeric --issue, so an asked session
# passes 0 and --no-gh: there is no issue to mirror and no label to move.
cmd_ask() {
    local role=builder base=$BASE text='' dry=no agent name branch brief title
    while [ $# -gt 0 ]; do
        case $1 in
            --role)
                role=$(opt_value "$@")
                shift 2
                ;;
            --base)
                base=$(opt_value "$@")
                shift 2
                ;;
            --dry-run) dry=yes; shift ;;
            --)
                shift
                while [ $# -gt 0 ]; do text+=${text:+ }$1; shift; done
                ;;
            -h|--help)
                usage_for ask
                exit 0
                ;;
            -*)
                die "ask: unknown argument $1 (put the request after --)"
                ;;
            *)
                text+=${text:+ }$1
                shift
                ;;
        esac
    done
    [ -n "$text" ] ||
        die "ask: a request is required, for example: $PROG ask 'make the board show leases'"
    valid_role "$role" || die "ask: unknown role: $role (roles: $ROLES)"
    agent=$(agent_id "$role")
    name="ask-$(now)"
    branch="fb/ask/$name"
    brief="$TEAM_DIR/briefs/$name.md"
    title="asked directly: $text"
    if [ "$dry" = yes ]; then
        say "would-ask role=$role name=$name branch=$branch base=$base text=$text"
        return 0
    fi
    mkdir -p "$TEAM_DIR/briefs"
    ask_brief "$role" "$name" "$branch" "$base" "$agent" "$text" >"$brief"
    if launch "$role" 0 "$name" "$branch" "$brief" "$title" "$base"; then
        say "ask=ok name=$name branch=$branch brief=$brief"
        return 0
    fi
    say "ask=no name=$name"
    return 2
}

# send: a follow-up to a live session, which is the supervisor's `send` typed
# into the pane. Nothing here decides whether the text is a correction or a new
# task; that is exactly the point of an arbitrary command channel.
cmd_send() {
    local name='' text=''
    while [ $# -gt 0 ]; do
        case $1 in
            --)
                shift
                while [ $# -gt 0 ]; do text+=${text:+ }$1; shift; done
                ;;
            -h|--help)
                usage_for send
                exit 0
                ;;
            -*)
                die "send: unknown argument $1 (put the text after --)"
                ;;
            *)
                if [ -z "$name" ]; then
                    name=$1
                else
                    text+=${text:+ }$1
                fi
                shift
                ;;
        esac
    done
    [ -n "$name" ] ||
        die "send: a session name is required, for example: $PROG send builder-issue-12 'also run the suite'"
    [ -n "$text" ] || die "send: a message is required"
    have "$SUPERVISOR" ||
        die "supervisor=missing cmd=$SUPERVISOR (FB_TEAM_SUPERVISOR names the binary)"
    "$SUPERVISOR" send "$name" -- "$text"
}
