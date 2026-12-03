# ---- the tick ----
#
# One tick reconciles expired leases, then fills free slots in priority order:
# an approved pull request is merged before a queued issue is built, because a
# merged pull request is the only thing that moves the vision. A planner runs
# only when the other three queues are empty, which is what keeps the loop
# moving once the first issues are done instead of stopping at an empty board.

marker() { # kind role object queue agent until
    printf '<!-- %s kind=%s role=%s object=%s queue=%s agent=%s until=%s -->' \
        "$MARK" "$1" "$2" "$3" "${4:--}" "$5" "$6"
}

agent_id() { # role
    printf '%s@%s-%s' "$1" "${HOSTNAME%%.*}" "$$"
}

# claim_field KIND NUMBER ROLE FIELD -> the field of that role's newest claim.
# An object carries one claim per role, so the role is part of the key: the
# reviewer's marker on a PR cannot be read as the builder's.
claim_field() {
    local kind=$1 n=$2 role=$3 field=$4 line
    line=$(comments_of "$kind" "$n" 2>/dev/null | tr -d '\r' |
        grep -F -- "role=$role " | tail -1 || true)
    [ -n "$line" ] || return 0
    printf '%s\n' "$line" |
        awk -v key="$field" '{
            for (i = 1; i <= NF; i++)
                if (index($i, key "=") == 1) { print substr($i, length(key) + 2); exit }
        }'
}

# Which queue a released claim returns to when its marker is gone.
default_queue() {
    case $1 in
        builder) printf '%s' "$LABEL_READY" ;;
        reviewer) printf '%s' "$LABEL_REVIEW" ;;
        integrator) printf '%s' "$LABEL_APPROVED" ;;
        *) printf '%s' '-' ;;
    esac
}

paused() {
    [ -f "$TEAM_DIR/PAUSED" ]
}

claim() { # kind n role queue agent until minutes
    local kind=$1 n=$2 role=$3 queue=$4 agent=$5 until=$6 minutes=$7
    local obj="$kind/$n"
    if [ -n "$queue" ] && [ "$queue" != '-' ]; then
        edit_labels "$kind" "$n" --remove-label "$queue" || true
    fi
    edit_labels "$kind" "$n" --add-label "$LABEL_WIP:$role"
    comment_on "$kind" "$n" \
        "$(marker claim "$role" "$obj" "$queue" "$agent" "$until")"$'\n'"$role claimed this task at $(iso) for $minutes minutes as \`$agent\`."
}

release_claim() { # kind n role reason queue agent
    local kind=$1 n=$2 role=$3 reason=$4 queue=$5 agent=$6
    local obj="$kind/$n" body
    if [ "$DRY_RUN" = yes ]; then
        say "would-release role=$role task=$obj reason=$reason"
        return 0
    fi
    edit_labels "$kind" "$n" --remove-label "$LABEL_WIP:$role" || true
    case $queue in
        ''|-) ;;
        *) edit_labels "$kind" "$n" --add-label "$queue" || true ;;
    esac
    body=$(marker release "$role" "$obj" "$queue" "${agent:--}" 0)
    body+=$'\n'"Lease released ($reason); the task is queued again as \`${queue:--}\`."
    comment_on "$kind" "$n" "$body" || true
}

# reconcile: a claim past its `until` is a dead session, not a decision. It goes
# back to the queue its marker names and the next tick can pick it up. A claim
# whose marker is gone (a hand edit, a wiped comment) is treated the same way:
# the label without a lease is a task nobody can prove is being worked, and
# guessing "still working" would stall it forever.
reconcile() {
    local role kind n until queue agent
    for role in $ROLES; do
        for kind in issue pr; do
            while IFS= read -r n; do
                [ -n "$n" ] || continue
                until=$(claim_field "$kind" "$n" "$role" until)
                if ! is_num "$until"; then
                    until=''
                    queue=$(default_queue "$role")
                    agent='-'
                    release_claim "$kind" "$n" "$role" no-marker "$queue" "$agent"
                    continue
                fi
                [ "$until" -le "$(now)" ] || continue
                queue=$(claim_field "$kind" "$n" "$role" queue)
                case $queue in
                    ''|-) queue=$(default_queue "$role") ;;
                esac
                agent=$(claim_field "$kind" "$n" "$role" agent)
                release_claim "$kind" "$n" "$role" lease-expired "$queue" "${agent:--}"
            done <<<"$(numbers "$kind" "$LABEL_WIP:$role" 2>/dev/null || true)"
        done
    done
    # A planner lease is local, so its own expiry is the release.
    if [ "$DRY_RUN" = no ] && ! planner_busy; then
        planner_release
    fi
}

wip_count() {
    local role kind total=0 live
    for role in $ROLES; do
        for kind in issue pr; do
            live=$(numbers "$kind" "$LABEL_WIP:$role" 2>/dev/null | wc -l | tr -d ' ')
            total=$(( total + live ))
        done
    done
    printf '%s' "$total"
}

first_number() { # kind label
    numbers "$1" "$2" 2>/dev/null | sed -n '1p' || true
}

# starved: nothing to build, fix, review or merge, and no planner already at
# work. This is the only condition that starts a planner, so a tick can never
# bury a queue behind a planning round.
starved() {
    [ -z "$(first_number issue "$LABEL_READY")" ] || return 1
    [ -z "$(first_number pr "$LABEL_CHANGES")" ] || return 1
    [ -z "$(first_number pr "$LABEL_REVIEW")" ] || return 1
    [ -z "$(first_number pr "$LABEL_APPROVED")" ] || return 1
    planner_busy && return 1
    return 0
}

# The planner is the one role with no GitHub object to claim: its work is the
# issues it is about to write, and those do not exist yet. A lease in the team
# directory is what stops a second tick from starting a second planner while
# the first is still reading; an expired lease is simply forgotten. It is the
# only local state besides PAUSED, and it is named as such in the protocol.
planner_lease() {
    printf '%s/planner.lease' "$TEAM_DIR"
}

planner_hold() { # until name
    mkdir -p "$TEAM_DIR"
    printf 'until=%s\nname=%s\nat=%s\n' "$1" "$2" "$(iso)" >"$(planner_lease)"
}

planner_release() {
    rm -f "$(planner_lease)"
}

planner_busy() {
    local f until
    f=$(planner_lease)
    [ -f "$f" ] || return 1
    until=$(sed -n 's/^until=//p' "$f" | head -1)
    is_num "$until" || return 1
    [ "$until" -gt "$(now)" ]
}

# next_task ROLE -> "kind|number|queue", or nothing. The delimiter is `|`
# because a label contains a colon.
next_task() {
    local role=$1 n='' queue='' kind=''
    case $role in
        integrator)
            n=$(first_number pr "$LABEL_APPROVED")
            [ -z "$n" ] || printf 'pr|%s|%s' "$n" "$LABEL_APPROVED"
            ;;
        reviewer)
            n=$(first_number pr "$LABEL_REVIEW")
            [ -z "$n" ] || printf 'pr|%s|%s' "$n" "$LABEL_REVIEW"
            ;;
        builder)
            # A review round continues the pull request's own branch, so it is
            # a PR task; a new task is an issue.
            kind='pr'
            n=$(first_number pr "$LABEL_CHANGES")
            queue=$LABEL_CHANGES
            if [ -z "$n" ]; then
                kind='issue'
                n=$(first_number issue "$LABEL_READY")
                queue=$LABEL_READY
            fi
            [ -z "$n" ] || printf '%s|%s|%s' "$kind" "$n" "$queue"
            ;;
        planner)
            [ "$NO_PLAN" = yes ] && return 0
            starved || return 0
            printf 'plan|0|-'
            ;;
    esac
    return 0
}

# dispatch ROLE KIND NUMBER QUEUE LEASE_MINUTES -> 0 when a session started.
#
# The claim is written before the launch and released if the launch fails: a
# crash between the two leaves a lease that expires, while the other order
# leaves a live session nobody can see and two ticks dispatching it.
dispatch() {
    local role=$1 kind=$2 n=$3 queue=$4 lease=$5
    local obj agent until name branch brief title
    local base=$BASE push_to=''

    agent=$(agent_id "$role")
    until=$(( $(now) + lease * 60 ))
    if [ "$kind" = plan ]; then
        # A planning round has no GitHub object: no label, no marker and
        # nothing to release but its own lease. The vendor still needs a number
        # for --issue, so the launch passes 0 with --no-gh: there is no issue to
        # mirror and no label to move.
        obj='plan'
        name="planner-$(now)"
        branch="fb/planner/$name"
        brief="$TEAM_DIR/briefs/$name.md"
        title='planning round: what moves the vision next'
        push_to=$branch
    else
        obj="$kind/$n"
        name="$role-$kind-$n"
        branch="fb/$role/$kind-$n"
        brief="$TEAM_DIR/briefs/$name.md"
        title=$(title_of "$kind" "$n" 2>/dev/null || true)
        [ -n "$title" ] || title="$obj"
        push_to=$branch
        if [ "$queue" = "$LABEL_CHANGES" ]; then
            base=$(pr_head "$n" 2>/dev/null || true)
            [ -n "$base" ] || base=$BASE
            push_to="HEAD:$base"
        fi
    fi

    if [ "$DRY_RUN" = yes ]; then
        say "would-dispatch role=$role task=$obj name=$name branch=$branch base=$base queue=${queue:--}"
        return 0
    fi

    mkdir -p "$TEAM_DIR/briefs"
    render_brief "$role" "$obj" "$name" "$branch" "$agent" "$push_to" "$base" >"$brief"
    if [ "$kind" = plan ]; then
        planner_hold "$until" "$name"
    else
        claim "$kind" "$n" "$role" "$queue" "$agent" "$until" "$lease"
    fi
    if launch "$role" "$n" "$name" "$branch" "$brief" "$title" "$base"; then
        say "dispatch=ok role=$role task=$obj name=$name"
        return 0
    fi
    if [ "$kind" = plan ]; then
        planner_release
    else
        release_claim "$kind" "$n" "$role" launch-failed "$queue" "$agent"
    fi
    say "dispatch=no role=$role task=$obj name=$name"
    return 1
}

launch() { # role issue name branch brief title base
    local role=$1 issue=$2 name=$3 branch=$4 brief=$5 title=$6 base=$7
    local rc=0 out
    local args=(start --issue "$issue" --name "$name" --branch "$branch" --base "$base" --task-file "$brief" --title "$title" --no-gh)

    have "$SUPERVISOR" || {
        note "supervisor=missing cmd=$SUPERVISOR (FB_TEAM_SUPERVISOR names the binary)"
        return 127
    }
    if [ "$AUTO_STOP" = 1 ]; then
        args+=(--auto-stop)
    fi
    out=$("$SUPERVISOR" "${args[@]}" 2>&1) || rc=$?
    if [ -n "$out" ]; then
        printf '%s\n' "$out" | sed 's/^/  /' >&2
    fi
    if [ "$rc" -ne 0 ]; then
        note "supervisor=refused role=$role task=$issue rc=$rc$(printf '%s' "$out" | grep -m1 'launch=no' | sed 's/^/ /' || true)"
    fi
    return "$rc"
}

tick_run() { # max_parallel lease_minutes
    local max=$1 lease=$2
    local repo live slots role task kind n queue dispatched=0 refused=0 rest

    gh_require
    repo=$(repo_slug)
    if paused; then
        say "tick=skipped reason=paused repo=$repo"
        return 0
    fi
    reconcile
    live=$(wip_count)
    if [ "$live" -ge "$max" ]; then
        say "tick=idle repo=$repo live=$live/$max dispatched=0 reason=full"
        return 0
    fi
    slots=$(( max - live ))
    for role in integrator reviewer builder planner; do
        [ "$slots" -gt 0 ] || break
        # A planner is the last resort: it runs only when the other roles have
        # nothing to do and nobody is working. A tick that just dispatched a
        # builder is not an idle team, even though its queue is now empty.
        if [ "$role" = planner ] && [ $(( live + dispatched )) -gt 0 ]; then
            continue
        fi
        task=$(next_task "$role")
        [ -n "$task" ] || continue
        kind=${task%%|*}
        rest=${task#*|}
        n=${rest%%|*}
        queue=${rest#*|}
        [ "$queue" != "$rest" ] || queue=''
        if dispatch "$role" "$kind" "$n" "$queue" "$lease"; then
            dispatched=$(( dispatched + 1 ))
            slots=$(( slots - 1 ))
        else
            refused=1
            break
        fi
    done
    say "tick=ok repo=$repo live=$(( live + dispatched ))/$max dispatched=$dispatched"
    [ "$refused" -eq 0 ] || return 2
    return 0
}

cmd_tick() {
    local max=$MAX_PARALLEL lease=$LEASE_MINUTES
    while [ $# -gt 0 ]; do
        case $1 in
            --dry-run) DRY_RUN=yes; shift ;;
            --no-plan) NO_PLAN=yes; shift ;;
            --max-parallel)
                max=$(opt_value "$@")
                shift 2
                ;;
            --lease-minutes)
                lease=$(opt_value "$@")
                shift 2
                ;;
            --roles)
                ROLES_DIR=$(opt_value "$@")
                shift 2
                ;;
            -h|--help)
                usage_for tick
                exit 0
                ;;
            *)
                die "tick: unknown argument $1"
                ;;
        esac
    done
    is_num "$max" || die "--max-parallel needs a number, not $max"
    is_num "$lease" || die "--lease-minutes needs a number, not $lease"
    tick_run "$max" "$lease"
}
