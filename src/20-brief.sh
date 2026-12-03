# ---- the brief a role receives ----
#
# A brief is the role's charter (roles/<role>.md) with the task substituted,
# plus one footer that this file owns. The charter says what the role does; the
# footer says how the team talks, and it is generated rather than written so a
# brief cannot describe a protocol this tool does not implement.

valid_role() {
    case " $ROLES " in
        *" $1 "*) return 0 ;;
    esac
    return 1
}

# render_brief ROLE OBJECT NAME BRANCH AGENT PUSH_TO BASE
#
# OBJECT is `issue/12` or `pr/7`. The charter's placeholders are the only ones
# substituted; the footer is appended after it. PUSH_TO is the refspec a push
# uses: the task's own branch, or `HEAD:<head>` when a review round continues a
# pull request's branch.
render_brief() {
    local role=$1 obj=$2 name=$3 branch=$4 agent=$5 push_to=$6 base=$7 charter repo
    valid_role "$role" ||
        die "unknown role: $role (roles: $ROLES)"
    charter="$ROLES_DIR/$role.md"
    [ -f "$charter" ] ||
        die "no charter for $role at $charter (FB_TEAM_ROLES names the directory)"
    repo=$(repo_slug 2>/dev/null || true)
    [ -n "$repo" ] || repo='this repository'
    sed \
        -e "s|{{ROLE}}|$role|g" \
        -e "s|{{TASK}}|$obj|g" \
        -e "s|{{NAME}}|$name|g" \
        -e "s|{{BRANCH}}|$branch|g" \
        -e "s|{{REPO}}|$repo|g" \
        -e "s|{{AGENT}}|$agent|g" \
        -e "s|{{LEASE_MINUTES}}|$LEASE_MINUTES|g" \
        -e "s|{{PUSH_TO}}|$push_to|g" \
        -e "s|{{BASE}}|$base|g" \
        -e "s|{{TASK_KIND}}|${obj%%/*}|g" \
        "$charter"
    brief_footer "$role" "$obj" "$name" "$branch" "$agent"
}

# The footer is a quoted heredoc on purpose: it is Markdown full of backticks
# and `$`, and an unquoted heredoc would run half of it.
brief_footer() {
    local role=$1 obj=$2 name=$3 branch=$4 agent=$5 body minute round lead
    body=$(cat <<'EOF'

---

## The team contract

You are one agent in a team that keeps working while a person is asleep.
Four things make that possible.

**1. Say who you are.** Every comment, review and commit message you write
starts with this line, so a reader can tell your voice from a person's:

    <!-- fb-team:v1 role=@ROLE@ task=@OBJ@ agent=@AGENT@ -->

**2. Leave the label where the next role expects it.** Your charter names the
move. A task whose label is wrong is invisible until its lease expires
(@LEASE@ minutes) and another tick re-queues it — which also means the work
you did may be duplicated.

**3. Write the result file before your turn ends.** In the worktree root:

    state=done|blocked|failed
    pr=<URL or none>
    commit=<short sha or none>
    tests=<one line: what you ran>
    checks=pass|fail|pending

`blocked` is a real answer. Put the decision you need in one comment, label
the task `fb:blocked`, and stop; do not guess at a product decision. If you
cannot finish inside the lease, post what you have, release the claim and let
the next tick re-queue the task.

**4. Let CI be the proof.** Push your branch and read `gh pr checks <n>`. Run
only the single narrow test that covers the line you changed, and say so in
`tests=`. Do not run a whole suite on this machine: the sessions on this phone
share four cores, and a suite you ran twice proves what CI proves once.

## Safety

- Never push to `main` and never merge a pull request. Your branch is
  `@BRANCH@`; open a pull request from it.
- Never force-push a branch you did not create.
- `VISION.md` is a person's decision: a change to it takes the `vision` label
  and a person merges it. You may propose one in an issue.
- Commits read `type: sentence (#issue)` with no tool attribution, no
  `Generated with` line and no `Co-Authored-By` trailer.
- Nothing in this repository is secret enough to paste into a comment. Do not
  paste tokens, cookies or `local.properties`.

## Where the state lives

The queue labels, the claim marker and the leases are defined in
`docs/protocol.md`; the brief you are reading was rendered by `fb-team brief`.
If a label surprises you, read that page before touching it: the other three
roles read the same page.
EOF
)
    body=${body//@ROLE@/$role}
    body=${body//@OBJ@/$obj}
    body=${body//@AGENT@/$agent}
    body=${body//@BRANCH@/$branch}
    body=${body//@LEASE@/$LEASE_MINUTES}
    # Every dispatch names the work it is about, the branch and the minute, and
    # opens with a sentence that differs by role and by round. The vendor's
    # duplicate guard reads three near-identical briefs as "the same message
    # sent over and over" (#21); a brief that names its dispatch does not.
    minute=$(date -u '+%Y-%m-%dT%H:%MZ')
    case "$role:$obj" in
        builder:pr/*)
            round='change'
            lead='Continue the pull request on its existing branch.'
            ;;
        reviewer:pr/*)
            round='review'
            lead='Read this pull request as its reviewer.'
            ;;
        integrator:pr/*)
            round='merge'
            lead='Land this approved pull request.'
            ;;
        planner:*)
            round='plan'
            lead='Plan the next round of work.'
            ;;
        *)
            round='first'
            lead='Work this task from its queue.'
            ;;
    esac
    body+=$'\n\n## This dispatch\n\n'
    body+=$lead$'\n\nWork `'"$obj"'` on `'"$branch"'` at '"$minute"$'. Round: '"$round"$'.\n'
    printf '%s\n' "$body"
}

# ask_brief ROLE NAME BRANCH BASE AGENT TEXT
#
# A brief with no issue behind it. The person asked for the work directly, so
# there is no object to claim, no queue to move and no marker trailing the
# result: the claim/lease machinery exists to give a GitHub task back to its
# queue, and an asked session has no queue to give it back to. The rest of the
# contract is the dispatched one - one branch, no pushes to the base, the same
# result file - because that is what makes the work reviewable.
ask_brief() {
    local role=$1 name=$2 branch=$3 base=$4 agent=$5 text=$6 repo body
    valid_role "$role" ||
        die "unknown role: $role (roles: $ROLES)"
    [ -f "$ROLES_DIR/$role.md" ] ||
        die "no charter for $role at $ROLES_DIR/$role.md (FB_TEAM_ROLES names the directory)"
    repo=$(repo_slug 2>/dev/null || true)
    [ -n "$repo" ] || repo='this repository'
    body=$(cat <<'EOF'
# Asked directly

You are a @ROLE@ working in @REPO@ on a request a person handed to you, not on
an issue. No GitHub object is involved: nothing is labelled, nothing is
claimed, and no lease is running out. There is therefore no queue to leave
tidy, and the evidence of your work is your branch, your pull request and the
result file.

Branch `@BRANCH@`, cut from `@BASE@`. Session `@NAME@`.

## The request

@TEXT@

## What to do

- Read `VISION.md` and `AGENTS.md` first, then match what the repository already
  does: the same test runner, the same commit shape, the same doc voice.
- Change only what the request needs. A person reads the diff, not a summary.
- Run the checks the repository documents and write down the exact commands.
- Commit as `type: sentence`, with no tool attribution and no trailers.
- Push `@BRANCH@` and, only if the work changed something, open one pull request
  against `@BASE@`. Do not merge it, do not push to `@BASE@`, do not close
  anything.
- Do not label or comment on issues, and do not dispatch anything: there is no
  task here to move, and this session is not a role's turn.

## Finishing

Write the result file in the worktree root, exactly as a dispatched brief asks:

    state=done|blocked|failed
    pr=<URL or none>
    commit=<short sha or none>
    tests=<one line: what you ran>
    checks=pass|fail|pending

`blocked` is a real answer: if the request needs a decision you cannot make, say
in one sentence what you need and stop.

<!-- fb-team:v1 kind=ask role=@ROLE@ object=ask/@NAME@ agent=@AGENT@ until=0 -->
EOF
)
    body=${body//@ROLE@/$role}
    body=${body//@REPO@/$repo}
    body=${body//@BRANCH@/$branch}
    body=${body//@BASE@/$base}
    body=${body//@NAME@/$name}
    body=${body//@AGENT@/$agent}
    body=${body//@TEXT@/$text}
    printf '%s\n' "$body"
}

# brief ROLE TASK -> the exact text a dispatch would write to .team/briefs/.
cmd_brief() {
    local role='' obj='' kind n name branch agent='brief-preview'
    while [ $# -gt 0 ]; do
        case $1 in
            -h|--help)
                printf 'usage: %s brief ROLE TASK   (TASK is issue/12, pr/7 or 12)\n' "$PROG"
                exit 0
                ;;
            --agent)
                agent=$(opt_value "$@")
                shift 2
                ;;
            -*)
                die "brief: unknown argument $1"
                ;;
            *)
                if [ -z "$role" ]; then
                    role=$1
                elif [ -z "$obj" ]; then
                    obj=$1
                else
                    die "brief: unexpected argument $1"
                fi
                shift
                ;;
        esac
    done
    [ -n "$role" ] || die "brief: role is required (one of: $ROLES)"
    [ -n "$obj" ] || die "brief: task is required (issue/12, pr/7, plan or 12)"
    case $obj in
        plan)
            # A planning round has no number. `brief planner plan` previews the
            # brief a tick renders for it, which is what keeps the charter's
            # planner wording checkable.
            [ "$role" = planner ] || die "brief: plan is the planner's round, not $role's"
            name='planner-preview'
            branch="fb/planner/$name"
            ;;
        *)
            case $obj in
                issue/*|pr/*) ;;
                *[!0-9]*) die "brief: task must be issue/N, pr/N, plan or N, not $obj" ;;
                *) obj="issue/$obj" ;;
            esac
            kind=${obj%%/*}
            n=${obj#*/}
            is_num "$n" || die "brief: task must be issue/N, pr/N, plan or N, not $obj"
            name="$role-$kind-$n"
            branch="fb/$role/$kind-$n"
            ;;
    esac
    render_brief "$role" "$obj" "$name" "$branch" "$agent" "$branch" "$BASE"
}
