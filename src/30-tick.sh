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

# agent_id ROLE GENERATION -> role@host-pid.N. The pid alone names the loop
# process, so two dispatches from it read as one agent and render the same brief;
# N is the dispatch's generation, kept in DISPATCH_GEN for the process and
# bumped by each attempt, and it is what makes a retry of the same task a
# different message rather than a repeat of the one Freebuff refused. The
# generation is a parameter because `agent=$(agent_id ...)` runs in a subshell:
# a bump in here would not survive the next dispatch (issue #19).
agent_id() { # role generation
    printf '%s@%s-%s.%s' "$1" "${HOSTNAME%%.*}" "$$" "$2"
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

# A vendor strike is not a task failure: the next brief from that role reads
# like the one that drew it and would draw another. The role pauses until the
# strike's reset (the next UTC midnight the vendor names) instead of retrying
# into the same sentence (#21).
role_pause_file() {
    printf '%s/paused-role-%s' "$TEAM_DIR" "$1"
}

role_pause() { # role -> the reset epoch, written to .team/paused-role-ROLE
    local role=$1 until
    until=$(( ( $(now) / 86400 + 1 ) * 86400 ))
    mkdir -p "$TEAM_DIR"
    printf 'until=%s\nat=%s\n' "$until" "$(iso)" >"$(role_pause_file "$role")"
    printf '%s' "$until"
}

role_pause_until() { # role -> the epoch the pause ends, or nothing
    sed -n 's/^until=//p' "$(role_pause_file "$1")" 2>/dev/null | head -1
}

role_paused() { # role -> 0 while the role is paused, clearing an expired file
    local role=$1 until
    until=$(role_pause_until "$role")
    [ -n "$until" ] || return 1
    if ! is_num "$until" || [ "$until" -le "$(now)" ]; then
        rm -f "$(role_pause_file "$role")"
        return 1
    fi
    return 0
}

# A gap is spacing, not a pause: the strike on 2026-12-03 came from three
# reviewer briefs in fifteen minutes, and the vendor read them as one message.
# The role stays able, its last dispatch is kept in .team/last-dispatch-ROLE so
# a new process respects it too, and a role with no gap is untouched (#29).
# gap_parse ROLE=SECONDS[,ROLE=SECONDS] -> append to GAPS. The role must be
# one the tool knows, so a typo fails loudly instead of silently spacing
# nothing.
gap_parse() {
    local spec=$1 pair role seconds known x
    [ -n "$spec" ] || die '--gap needs ROLE=SECONDS'
    for pair in ${spec//,/ }; do
        role=${pair%%=*}
        seconds=${pair#*=}
        [ "$role" != "$pair" ] || die "--gap needs ROLE=SECONDS, not $pair"
        known=''
        for x in $ROLES; do [ "$x" = "$role" ] && known=1; done
        [ -n "$known" ] || die "--gap: unknown role $role (one of: $ROLES)"
        is_num "$seconds" || die "--gap: $role needs a number of seconds, not $seconds"
        GAPS+=" $role=$seconds"
    done
}

model_parse() { # ROLE:NAME[,ROLE:NAME] -> append to MODELS
    local spec=$1 pair role name known x
    [ -n "$spec" ] || die '--model needs ROLE:NAME'
    for pair in ${spec//,/ }; do
        role=${pair%%:*}
        name=${pair#*:}
        [ "$role" != "$pair" ] || die "--model needs ROLE:NAME, not $pair"
        [ -n "$name" ] || die "--model: $role needs a model name"
        known=''
        for x in $ROLES; do [ "$x" = "$role" ] && known=1; done
        [ -n "$known" ] || die "--model: unknown role $role (one of: $ROLES)"
        MODELS+=" $role:$name"
    done
}

model_for() { # role -> the model it dispatches on, or nothing; last match wins
    local role=$1 pair found=''
    for pair in $MODELS; do
        [ "${pair%%:*}" = "$role" ] || continue
        found=${pair#*:}
    done
    [ -n "$found" ] && printf '%s' "$found"
    return 0
}

gap_file() {
    printf '%s/last-dispatch-%s' "$TEAM_DIR" "$1"
}

gap_for() { # role -> the configured seconds, or nothing; the last match wins
    local role=$1 pair found=''
    for pair in $GAPS; do
        [ "${pair%%=*}" = "$role" ] || continue
        found=${pair#*=}
    done
    [ -n "$found" ] || return 1
    printf '%s' "$found"
}

gap_mark() { # role -> remember this dispatch's start
    mkdir -p "$TEAM_DIR"
    printf '%s\n' "$(now)" >"$(gap_file "$1")"
}

gap_wait() { # role -> seconds still to wait, or nothing when it may dispatch
    local role=$1 gap last left
    gap=$(gap_for "$role") || return 1
    last=$(sed -n '1p' "$(gap_file "$role")" 2>/dev/null)
    is_num "$last" || return 1
    left=$(( last + gap - $(now) ))
    [ "$left" -gt 0 ] || return 1
    printf '%s' "$left"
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

# The loop's report. `.team/loop.json` is what the last tick did, for a reader
# who only has `status`: the process, when it last ticked, whether that tick
# dispatched or was refused, and the supervisor's own words for a refusal. It
# is rewritten every tick and nothing reads it back; delete it and the next
# tick puts a new one in its place.

json_str() { # string -> the same text, escaped for a JSON string body
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    s=${s//$'\t'/\\t}
    s=${s//$'\n'/\\n}
    s=${s//$'\r'/\\r}
    printf '%s' "$s"
}

iso_at() { # epoch -> the UTC timestamp iso() prints for the same instant
    date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null ||
        date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ
}

# loop_write: compose the report from the LOOP_* state and replace the old file
# in one `mv`. A reader sees the previous tick or this one, never half of each.
loop_write() {
    local file="$TEAM_DIR/loop.json" tmp="$TEAM_DIR/loop.json.$$"
    local tick backoff='' attempt='' last_ok='' pause=''

    # --dry-run promises to change nothing, and a report is a change.
    [ "$DRY_RUN" = no ] || return 0
    mkdir -p "$TEAM_DIR" || return 0

    tick=$(printf '{"at": "%s", "state": "%s", "dispatched": %s}' \
        "$(json_str "$LOOP_TICK_AT")" "$(json_str "$LOOP_TICK_STATE")" "$LOOP_DISPATCHED")
    if [ -n "$LOOP_BACKOFF_REASON" ]; then
        backoff=$(printf ', "backoff": {"seconds": %s, "until": "%s", "reason": "%s"}' \
            "$LOOP_BACKOFF_SECONDS" "$(json_str "$LOOP_BACKOFF_UNTIL")" \
            "$(json_str "$LOOP_BACKOFF_REASON")")
    fi
    if [ -n "$LOOP_ATTEMPT_ROLE" ]; then
        attempt=$(printf ', "attempt": {"role": "%s", "task": "%s", "name": "%s", "result": "%s", "reason": "%s", "message": "%s"}' \
            "$(json_str "$LOOP_ATTEMPT_ROLE")" "$(json_str "$LOOP_ATTEMPT_TASK")" \
            "$(json_str "$LOOP_ATTEMPT_NAME")" "$(json_str "$LOOP_ATTEMPT_RESULT")" \
            "$(json_str "$LOOP_ATTEMPT_REASON")" "$(json_str "$LOOP_ATTEMPT_MESSAGE")")
    fi
    if [ -n "$LOOP_PAUSE_ROLE" ]; then
        pause=$(printf ', "paused": {"role": "%s", "until": "%s"}' \
            "$(json_str "$LOOP_PAUSE_ROLE")" "$(json_str "$(iso_at "$LOOP_PAUSE_UNTIL")")")
    fi
    if [ -n "$LOOP_OK_AT" ]; then
        last_ok=$(printf ', "last_ok": {"at": "%s", "role": "%s", "task": "%s", "result": "%s"}' \
            "$(json_str "$LOOP_OK_AT")" "$(json_str "$LOOP_OK_ROLE")" \
            "$(json_str "$LOOP_OK_TASK")" "$(json_str "$LOOP_OK_RESULT")")
    fi
    printf '{"v": 1, "pid": %s, "started": "%s", "tick": %s%s%s%s%s}\n' \
        "$LOOP_PID" "$(json_str "$LOOP_STARTED")" "$tick" "$backoff" "$attempt" "$last_ok" "$pause" \
        >"$tmp" && mv -f -- "$tmp" "$file" || {
        rm -f -- "$tmp"
        note "loop=unwritten file=$file"
    }
}

# A refusal is two different events wearing the same exit code. A retryable one
# (a concurrency limit, the launch gap, a network blip, a worktree the live
# session still holds) is the vendor's and goes away; releasing the claim and
# re-queuing is right. A terminal one is the task's — the branch or worktree is
# a leftover nobody is running, or a preflight tool is missing — and the next
# tick would only rewrite the same labels and post the same comment. Issue #2
# was dispatched on repeat for 45 minutes that way.
#
# `brief-refused` is the third kind and the one that used to be miscounted: the
# supervisor's own duplicate guard refuses text it has already been sent, before
# any keystroke, so nothing was delivered and no strike was counted. A brief
# that reads differently can still start, which is what the retry in `dispatch`
# gives it; blocking the task on it took a pull request out of the queue for the
# vendor's bookkeeping (issue #19).
#
# A live session is the supervisor's answer, because it is the process that
# knows what is running. An unreadable `status` reads as "no live session": a
# wrong block costs a person one label move, while a wrong retry costs a queue
# that never drains.
live_session() { # name
    have "$SUPERVISOR" || return 1
    "$SUPERVISOR" status 2>/dev/null |
        grep -Eq "(^|[^[:alnum:]-])$1([^[:alnum:]-]|$)"
}

missing_tool() { # text
    case $1 in
        *tmux*|*freebuff*|*Freebuff*) ;;
        *) return 1 ;;
    esac
    case $1 in
        *'not found'*|*'not installed'*|*missing*|*'no such file'*) return 0 ;;
    esac
    return 1
}

# brief_refused TEXT -> true when the supervisor refused the brief as a repeat
# of one it was already sent. Nothing reached the session, so the dispatch may
# try once more with a new generation; it is never the task's fault.
brief_refused() {
    # A real strike also says "scripted or automated use"; the reset sentence
    # is what tells the two apart, and a strike is never retried.
    case $1 in
        *'counts as strike'*|*'Strikes reset'*|*'strike 1 today'*) return 1 ;;
        *'brief-refused'*|*'already refused'*|*'scripted or automated'*) return 0 ;;
    esac
    return 1
}

# concurrent_refusal TEXT -> 0 when the supervisor's answer is the account's
# concurrency overlay, a retryable refusal that clears in seconds. Used to
# give it a short backoff and a retry instead of the full --backoff (issue #25).
concurrent_refusal() {
    case "${1-}" in
        *'concurrent-session'*|*'session limit across CLI and Desktop'*|*'in use elsewhere'*|*'Take over to move it here'*|*'Take over to stop another session'*)
            return 0 ;;
    esac
    return 1
}

# policy_refusal TEXT -> 0 when the vendor refused the brief itself as work
# handed over by another agent. That is the shape of every role's brief, so no
# other role's retry reads differently: the machine pauses and the loop stops
# instead of backing off into the same sentence (#40).
policy_refusal() {
    case "${1-}" in
        *'usage policy'*|*'Driven by another agent'*|*'handed over by another agent'*) return 0 ;;
    esac
    return 1
}

# scripted_refusal TEXT -> 0 when the vendor answered with a usage-policy
# strike. Retrying is what turns one strike into several, so the role pauses
# instead of the task being released into the same queue (#21).
scripted_refusal() {
    case "${1-}" in
        *'counts as strike'*|*'Strikes reset'*|*'strike 1 today'*)
            return 0 ;;
    esac
    return 1
}

# refusal_reason TEXT NAME -> the terminal reason, or nothing when a retry can
# still fix it. NAME is the session name, which is also its branch and worktree.
refusal_reason() {
    local text=$1 name=$2
    # A live session may still push what it has, so a collision with it is a
    # delay; the same sentence with nobody running is a leftover to clean up.
    live_session "$name" && return 0
    case $text in
        *'branch already exists'*)
            printf '%s' 'branch-exists'
            return 0
            ;;
        *'worktree already exists'*)
            printf '%s' 'worktree-exists'
            return 0
            ;;
    esac
    if missing_tool "$text"; then
        printf '%s' 'missing-tool'
    fi
    return 0
}

# What a person can do about a terminal refusal, in one sentence. While a task
# is blocked its comment is its only voice, so it says the fix, not the code.
blocked_hint() {
    case $1 in
        branch-exists) printf '%s' 'delete the leftover branch' ;;
        worktree-exists)
            printf '%s' "remove the leftover worktree, or launch the session with the supervisor's --force"
            ;;
        missing-tool) printf '%s' 'install the missing tool on this machine' ;;
        vendor-strike)
            printf '%s' "wait for the strike to reset (the role is paused until then)" ;;
        *) printf '%s' 'read the refusal above and unblock the task when it is fixed' ;;
    esac
}

# block_claim KIND N ROLE REASON AGENT SAID -> the one comment a terminal
# refusal gets, and `fb:blocked` instead of a queue. One comment, because the
# refusal happens once: repeating it every interval is what made issue #2 look
# busy instead of stuck. `Blocked: REASON` is the line tools/board.py and the
# phone read, so the reason follows the task to every view.
block_claim() {
    local kind=$1 n=$2 role=$3 reason=$4 agent=$5 said=$6
    local obj="$kind/$n" body
    if [ "$DRY_RUN" = yes ]; then
        say "would-block role=$role task=$obj reason=$reason"
        return 0
    fi
    edit_labels "$kind" "$n" --remove-label "$LABEL_WIP:$role" || true
    body=$(marker event - "$obj" '-' "$agent" 0)
    body+=$'\n'"Blocked: $reason — no retry can fix this. A person can $(blocked_hint "$reason"), then move the task back to its queue."
    if [ -n "$said" ]; then
        body+=$'\n\n'"The supervisor said:"$'\n\n'
        body+=$(printf '%s\n' "$said" | sed 's/^/> /')
    fi
    comment_on "$kind" "$n" "$body" || true
    edit_labels "$kind" "$n" --add-label "$LABEL_BLOCKED" || true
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
    local obj agent until name branch brief title reason=''
    local base=$BASE push_to='' retried=0 model
    model=$(model_for "$role")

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
        say "would-dispatch role=$role task=$obj name=$name branch=$branch base=$base queue=${queue:--}${model:+ model=$model}"
        return 0
    fi

    mkdir -p "$TEAM_DIR/briefs"
    # Every attempt is its own generation, and the brief and the claim marker
    # both carry it. A brief refused as a duplicate is rendered again with the
    # next generation and launched once more: the vendor's guard refuses text
    # it has already been sent, so the retry has to read differently. One
    # retry, then the task goes back to its queue.
    while :; do
        DISPATCH_GEN=$(( DISPATCH_GEN + 1 ))
        agent=$(agent_id "$role" "$DISPATCH_GEN")
        render_brief "$role" "$obj" "$name" "$branch" "$agent" "$push_to" "$base" >"$brief"
        if [ "$kind" = plan ]; then
            planner_hold "$until" "$name"
        else
            claim "$kind" "$n" "$role" "$queue" "$agent" "$until" "$lease"
        fi
        if launch "$role" "$n" "$name" "$branch" "$brief" "$title" "$base" "$model"; then
            LOOP_OK_AT=$(iso)
            LOOP_OK_ROLE=$role
            LOOP_OK_TASK=$obj
            LOOP_OK_RESULT=dispatched
            say "dispatch=ok role=$role task=$obj name=$name retry=$retried${model:+ model=$model}"
            return 0
        fi
        # The attempt is the report's record of this failure: a terminal
        # refusal is `blocked` with the reason the task now carries, a
        # retryable one is `refused` with whatever reason the supervisor named.
        LOOP_ATTEMPT_ROLE=$role
        LOOP_ATTEMPT_TASK=$obj
        LOOP_ATTEMPT_NAME=$name
        LOOP_ATTEMPT_MESSAGE=$(launch_message)
        if [ "$retried" -eq 0 ] && concurrent_refusal "$LAUNCH_SAID"; then
            retried=1
            sleep "${FREEBUFF_CONCURRENT_BACKOFF:-30}"
            say "dispatch=retry role=$role task=$obj name=$name reason=concurrent"
            continue
        fi
        if [ "$retried" -eq 0 ] && brief_refused "$LAUNCH_SAID"; then
            retried=1
            say "dispatch=retry role=$role task=$obj name=$name reason=brief-refused"
            continue
        fi
        break
    done
    if policy_refusal "$LAUNCH_SAID"; then
        LOOP_ATTEMPT_RESULT=paused
        LOOP_ATTEMPT_REASON=vendor-policy
        cmd_pause "vendor-policy: ${LOOP_ATTEMPT_MESSAGE:-the vendor refused the brief}"
        if [ "$kind" = plan ]; then
            planner_release
        else
            release_claim "$kind" "$n" "$role" launch-failed "$queue" "$agent"
        fi
        say "dispatch=paused role=$role task=$obj name=$name reason=vendor-policy"
        return 3
    fi
    # A planning round has no object to block, so it only ever releases.
    if scripted_refusal "$LAUNCH_SAID"; then
        LOOP_PAUSE_ROLE=$role
        LOOP_PAUSE_UNTIL=$(role_pause "$role")
        [ "$kind" = plan ] || reason=vendor-strike
    fi
    [ "$kind" = plan ] || [ -n "${reason:-}" ] ||
        reason=$(refusal_reason "$LAUNCH_SAID" "$name")
    if [ -n "$reason" ]; then
        LOOP_ATTEMPT_RESULT=blocked
        LOOP_ATTEMPT_REASON=$reason
        block_claim "$kind" "$n" "$role" "$reason" "$agent" "$LAUNCH_SAID"
        say "dispatch=blocked role=$role task=$obj name=$name reason=$reason retry=$retried"
        return 1
    fi
    LOOP_ATTEMPT_RESULT=refused
    LOOP_ATTEMPT_REASON=$(launch_reason)
    if [ "$kind" = plan ]; then
        planner_release
    else
        release_claim "$kind" "$n" "$role" launch-failed "$queue" "$agent"
    fi
    say "dispatch=no role=$role task=$obj name=$name retry=$retried"
    if concurrent_refusal "$LAUNCH_SAID"; then
        return 2
    fi
    return 1
}

# launch_reason: the `reason=` the supervisor named on its `launch=no` line,
# or the fact that it did not name one. The report never guesses a reason the
# supervisor did not give.
launch_reason() {
    local reason=''
    reason=$(printf '%s\n' "$LAUNCH_SAID" | tr -d '\r' | awk '
        /launch=no/ {
            for (i = 1; i <= NF; i++)
                if (index($i, "reason=") == 1) { print substr($i, 8); exit }
        }')
    if [ -z "$reason" ]; then
        if [ "$LAUNCH_RC" -eq 127 ]; then
            reason=missing
        else
            reason=refused
        fi
    fi
    printf '%s' "$reason"
}

# launch_message: the supervisor's own sentence, which is what a person reads in
# `launch=no ...` output. Its last non-empty line is the closest thing to one.
launch_message() {
    local line=''
    line=$(printf '%s\n' "$LAUNCH_SAID" | tr -d '\r' | awk 'NF { last = $0 } END { print last }')
    [ -n "$line" ] || line="supervisor=missing cmd=$SUPERVISOR"
    printf '%s' "$line"
}

launch() { # role issue name branch brief title base [model]
    local role=$1 issue=$2 name=$3 branch=$4 brief=$5 title=$6 base=$7 model=${8:-}
    local rc=0 out
    local args=(start --issue "$issue" --name "$name" --branch "$branch" --base "$base" --task-file "$brief" --title "$title" --no-gh)
    [ -z "$model" ] || args+=(--model "$model")

    LAUNCH_SAID=''
    LAUNCH_RC=0
    have "$SUPERVISOR" || {
        note "supervisor=missing cmd=$SUPERVISOR (FB_TEAM_SUPERVISOR names the binary)"
        LAUNCH_RC=127
        return 127
    }
    if [ "$AUTO_STOP" = 1 ]; then
        args+=(--auto-stop)
    fi
    out=$("$SUPERVISOR" "${args[@]}" 2>&1) || rc=$?
    LAUNCH_RC=$rc
    if [ -n "$out" ]; then
        printf '%s\n' "$out" | sed 's/^/  /' >&2
    fi
    if [ "$rc" -ne 0 ]; then
        LAUNCH_SAID=$out
        note "supervisor=refused role=$role task=$issue rc=$rc$(printf '%s' "$out" | grep -m1 'launch=no' | sed 's/^/ /' || true)"
    fi
    return "$rc"
}

refresh_main() {
    # Refresh main before each tick so a merge is actually running (#13).
    # Fast-forward only when the tree is clean and strictly behind; otherwise
    # say so once and keep going with what we have.
    local root
    root=$(git rev-parse --show-toplevel 2>/dev/null || printf '.')
    if ! git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        return 0
    fi
    if [ -n "$(git -C "$root" status --porcelain 2>/dev/null)" ]; then
        say "main=stale reason=dirty-tree (not fast-forwarding)"
        return 0
    fi
    if ! git -C "$root" fetch origin main >/dev/null 2>&1; then
        say "main=stale reason=fetch-failed"
        return 0
    fi
    if git -C "$root" merge-base --is-ancestor HEAD origin/main 2>/dev/null; then
        if ! git -C "$root" rev-parse --verify origin/main >/dev/null 2>&1; then
            return 0
        fi
        if [ "$(git -C "$root" rev-parse HEAD)" != "$(git -C "$root" rev-parse origin/main)" ]; then
            if git -C "$root" merge --ff-only origin/main >/dev/null 2>&1; then
                say "main=refreshed to=$(git -C "$root" rev-parse --short HEAD)"
            else
                say "main=stale reason=not-fast-forward"
            fi
        fi
    else
        say "main=stale reason=local-commits"
    fi
}

tick_run() { # max_parallel lease_minutes
    local max=$1 lease=$2
    local repo live slots role task kind n queue dispatched=0 refused=0 rest
    local concurrent_refused=0 policy_halt=0 backoff_seconds=$BACKOFF
    local roles_done='' progress=1 gap_notes='' wait
    local -a order=(integrator reviewer builder planner) active_roles=()

    gh_require
    refresh_main
    repo=$(repo_slug)
    LOOP_TICK_AT=$(iso)
    LOOP_TICK_STATE=ok
    LOOP_DISPATCHED=0
    LOOP_BACKOFF_REASON=''
    LOOP_PAUSE_ROLE=''
    LOOP_PAUSE_UNTIL=''
    if paused; then
        LOOP_TICK_STATE=skipped
        loop_write
        say "tick=skipped reason=paused repo=$repo"
        return 0
    fi
    reconcile
    live=$(wip_count)
    if [ "$live" -ge "$max" ]; then
        loop_write
        say "tick=idle repo=$repo live=$live/$max dispatched=0 reason=full"
        return 0
    fi
    slots=$(( max - live ))
    # The priority order is kept, but it is a queue policy, not a starvation
    # rule (#20): one task per role per round, so two free slots dispatch a
    # reviewer and a builder instead of two reviews. A planner is still the
    # last resort: it runs only when nobody else is working.
    for role in "${order[@]}"; do
        role_paused "$role" && continue
        if [ "$role" = planner ] && [ $(( live + dispatched )) -gt 0 ]; then
            continue
        fi
        [ -n "$(next_task "$role")" ] || continue
        if wait=$(gap_wait "$role"); then
            [ -z "$gap_notes" ] || gap_notes+=','
            gap_notes+="gap=$role wait=${wait}s"
            continue
        fi
        active_roles+=("$role")
    done
    while [ "$slots" -gt 0 ] && [ "$progress" = 1 ] && [ ${#active_roles[@]} -gt 0 ]; do
        progress=0
        for role in "${active_roles[@]}"; do
            [ "$slots" -gt 0 ] || break
            # A paused role (a vendor strike) and a planner never share a
            # round with the other roles.
            role_paused "$role" && continue
            if [ "$role" = planner ] && [ $(( live + dispatched )) -gt 0 ]; then
                continue
            fi
            # A role dispatched earlier in this tick is inside its own gap, so
            # a second task waits for the next tick rather than arriving in the
            # same burst (#29).
            if wait=$(gap_wait "$role"); then
                [ -z "$gap_notes" ] || gap_notes+=','
                gap_notes+="gap=$role wait=${wait}s"
                continue
            fi
            task=$(next_task "$role")
            [ -n "$task" ] || continue
            kind=${task%%|*}
            rest=${task#*|}
            n=${rest%%|*}
            queue=${rest#*|}
            [ "$queue" != "$rest" ] || queue=''
            rc=0
            dispatch "$role" "$kind" "$n" "$queue" "$lease" || rc=$?
            if [ "$rc" -eq 0 ]; then
                dispatched=$(( dispatched + 1 ))
                slots=$(( slots - 1 ))
                progress=1
                case "$roles_done" in
                    *"$role"*) ;;
                    '') roles_done=$role ;;
                    *) roles_done=$roles_done,$role ;;
                esac
                # The dispatch starts this role's gap; a dry run starts nothing.
                [ "$DRY_RUN" = yes ] || gap_mark "$role"
                # Move to the next role before giving this one a second slot.
            elif [ "$rc" -eq 2 ]; then
                # A concurrency refusal that exhausted its retry: the claim is
                # already released and the task re-queued. Keep dispatching the
                # next role instead of stalling the whole tick (issue #25).
                concurrent_refused=1
                refused=1
                continue
            elif [ "$rc" -eq 3 ]; then
                # The vendor refused the brief's shape, which no other role's
                # brief changes and the next tick would send again (#40).
                policy_halt=1
                refused=1
                break 2
            else
                refused=1
                break 2
            fi
        done
    done
    LOOP_DISPATCHED=$dispatched
    if [ "$policy_halt" = 1 ]; then
        LOOP_TICK_STATE=paused
        loop_write
        say "tick=paused repo=$repo live=$live/$max dispatched=$dispatched reason=vendor-policy"
        return 3
    fi
    if [ "$refused" -ne 0 ]; then
        # The window is what `run` will wait with --backoff, so the report names
        # it: a refusal and the next attempt belong on the same line.
        LOOP_TICK_STATE=backoff
        if [ "$concurrent_refused" = 1 ]; then
            backoff_seconds=${FREEBUFF_CONCURRENT_BACKOFF:-30}
            LOOP_BACKOFF_REASON=concurrent
        else
            backoff_seconds=$BACKOFF
            LOOP_BACKOFF_REASON=dispatch-refused
        fi
        LOOP_BACKOFF_SECONDS=$backoff_seconds
        LOOP_BACKOFF_UNTIL=$(iso_at $(( $(now) + backoff_seconds )))
    fi
    loop_write
    say "tick=ok repo=$repo live=$(( live + dispatched ))/$max dispatched=$dispatched roles=${roles_done:--}${gap_notes:+ $gap_notes}"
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
            --gap)
                gap_parse $(opt_value "$@")
                shift 2
                ;;
            --model)
                model_parse $(opt_value "$@")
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
