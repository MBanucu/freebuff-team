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
fb:wip:planner|ededed|A planner currently holds this round
fb:wip:builder|ededed|A builder currently holds this task
fb:wip:reviewer|ededed|A reviewer currently holds this task
fb:wip:integrator|ededed|An integrator currently holds this task
vision|d4c5f9|Changes VISION.md; only a person merges these
EOF
}

cmd_init() {
    local dry=no name colour description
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
}

cmd_pause() {
    local reason=${1:-'by the operator'}
    mkdir -p "$TEAM_DIR"
    printf '%s %s\n' "$(iso)" "$reason" >"$TEAM_DIR/PAUSED"
    say "paused=yes file=$TEAM_DIR/PAUSED"
}

cmd_resume() {
    rm -f "$TEAM_DIR/PAUSED"
    say "paused=no file=$TEAM_DIR/PAUSED"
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
    DISPATCH_GEN=$(( DISPATCH_GEN + 1 ))
    agent=$(agent_id "$role" "$DISPATCH_GEN")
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
