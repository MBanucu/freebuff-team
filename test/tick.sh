#!/usr/bin/env bash
# Area: the tick - queue order, claiming, leases and the dispatch it hands the
# supervisor. Every scene starts its own repository, so an assertion about a
# label cannot pass on another scene's leftovers.
AREA=tick
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

scene() {
    fbteam_setup
    printf '  scene: %s\n' "$1" >&2
}

# --- a dry run decides without changing anything --------------------------
scene 'dry run'
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick --dry-run --no-plan)
assert_contains "$AREA: dry run names the task" "$out" 'would-dispatch role=builder task=issue/12 name=builder-issue-12 branch=fb/builder/issue-12 base=main'
assert_eq "$AREA: dry run leaves the queue" "$(labels_of issue 12)" 'fb:ready'
assert_eq "$AREA: dry run launches nothing" "$(launches)" '0'
check "$AREA: dry run writes no brief" test ! -f '.team/briefs/builder-issue-12.md'
check "$AREA: dry run writes no report" test ! -f '.team/loop.json'

# --- a real tick claims, briefs and launches ------------------------------
out=$(fbteam tick --no-plan)
assert_contains "$AREA: dispatch accepted" "$out" 'dispatch=ok role=builder task=issue/12'
assert_contains "$AREA: supervisor argv" "$(cat "$FAKE_DIR/supervisor.log")" \
    'start --issue 12 --name builder-issue-12 --branch fb/builder/issue-12 --base main --task-file .team/briefs/builder-issue-12.md --title Add the board --no-gh'
assert_contains "$AREA: wip label" "$(labels_of issue 12)" 'fb:wip:builder'
assert_absent "$AREA: queue label moved" "$(labels_of issue 12)" 'fb:ready'
assert_contains "$AREA: claim marker" "$(comments_of issue 12)" 'kind=claim role=builder object=issue/12 queue=fb:ready'
assert_contains "$AREA: lease written" "$(comments_of issue 12)" 'until='
check "$AREA: brief written" test -s '.team/briefs/builder-issue-12.md'
assert_contains "$AREA: brief is the charter" "$(cat '.team/briefs/builder-issue-12.md')" 'You are the builder'

# --- the tick reports what it did -----------------------------------------
report=$(cat .team/loop.json)
assert_contains "$AREA: report is versioned" "$report" '"v": 1'
assert_contains "$AREA: report state" "$report" '"state": "ok"'
assert_contains "$AREA: report counted the dispatch" "$report" '"dispatched": 1'
assert_contains "$AREA: report records the dispatch" "$report" '"last_ok": {"at": '
assert_contains "$AREA: last_ok names the task" "$report" '"task": "issue/12"'
assert_contains "$AREA: last_ok names the result" "$report" '"result": "dispatched"'
check "$AREA: no half-written report" test -z "$(ls -A .team | grep '^loop\.json\.' || true)"
if have_python; then
    check "$AREA: report parses" "$PYTHON" -c \
        'import json,sys; d=json.load(open(sys.argv[1])); assert d["v"]==1, d; assert d["tick"]["state"]=="ok", d["tick"]; assert d["tick"]["dispatched"]==1, d["tick"]; assert d["last_ok"]["task"]=="issue/12", d["last_ok"]; assert d["last_ok"]["result"]=="dispatched", d["last_ok"]' \
        .team/loop.json
    out=$(fbteam status)
    assert_contains "$AREA: status shows the loop" "$out" 'loop state=ok'
else
    printf '  skip tick: no python3 (report parse, status)\n' >&2
fi

# A second tick sees the live claim and does not dispatch the same work.
out=$(fbteam tick --no-plan)
assert_contains "$AREA: no second dispatch" "$out" 'dispatched=0'
assert_eq "$AREA: one launch" "$(launches)" '1'

# --- --max-parallel caps a tick -------------------------------------------
scene 'max parallel'
make_issue 12 'First' fb:ready
make_issue 13 'Second' fb:ready
out=$(fbteam tick --no-plan --max-parallel 1)
assert_contains "$AREA: one slot filled" "$out" 'live=1/1 dispatched=1'
assert_contains "$AREA: oldest issue first" "$(cat "$FAKE_DIR/supervisor.log")" '--issue 12'
assert_eq "$AREA: only one launch" "$(launches)" '1'
assert_eq "$AREA: the second issue waits" "$(labels_of issue 13)" 'fb:ready'

# --- a refused launch is reported in the supervisor's own words -------------
scene 'refused dispatch'
make_issue 12 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE=strike
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
assert_eq "$AREA: refusal is a failed tick" "$RC" '2'
report=$(cat .team/loop.json)
assert_contains "$AREA: refusal is a backoff tick" "$report" '"state": "backoff"'
assert_contains "$AREA: backoff names its reason" "$report" '"reason": "dispatch-refused"'
assert_contains "$AREA: backoff names the next attempt" "$report" '"until": "'
assert_contains "$AREA: attempt is the builder task" "$report" '"task": "issue/12"'
assert_contains "$AREA: attempt says it was refused" "$report" '"result": "refused"'
assert_contains "$AREA: attempt quotes the supervisor reason" "$report" '"reason": "strike"'
assert_contains "$AREA: attempt quotes the supervisor sentence" "$report" \
    '"message": "refusing to launch: strike"'
unset FAKE_SUPERVISOR_REFUSE
if have_python; then
    out=$(fbteam status)
    assert_contains "$AREA: status shows the refusal" "$out" \
        'loop state=backoff reason=dispatch-refused until='
    assert_contains "$AREA: status shows the attempt" "$out" \
        'attempt=builder issue/12 refused:strike'
else
    printf '  skip tick: no python3 (status)\n' >&2
fi

# --- an approved pull request outranks a queued issue ---------------------
scene 'priority'
make_pr 7 'Board renderer' fb:approved
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick --no-plan --max-parallel 1)
assert_contains "$AREA: integrator first" "$out" 'dispatch=ok role=integrator task=pr/7'
assert_contains "$AREA: integrator argv" "$(cat "$FAKE_DIR/supervisor.log")" \
    '--issue 7 --name integrator-pr-7 --branch fb/integrator/pr-7'
assert_eq "$AREA: builder still queued" "$(labels_of issue 12)" 'fb:ready'

# --- an expired lease is released and the work re-queued ------------------
scene 'expired lease'
make_issue 12 'Add the board' fb:wip:builder
printf '%s\n<!-- fb-team:sep -->\n' \
    '<!-- fb-team:v1 kind=claim role=builder object=issue/12 queue=fb:ready agent=builder@old-1 until=1 -->' \
    >"$GH_STATE/issues/12/comments"
out=$(fbteam tick --no-plan)
assert_contains "$AREA: release recorded" "$(comments_of issue 12)" 'kind=release role=builder object=issue/12 queue=fb:ready'
assert_contains "$AREA: release reason" "$(comments_of issue 12)" 'lease-expired'
assert_contains "$AREA: work re-queued" "$(comments_of issue 12)" 'queued again as `fb:ready`'
assert_eq "$AREA: new claim is live" "$(labels_of issue 12)" 'fb:wip:builder'
assert_eq "$AREA: dispatched again" "$(launches)" '1'

# --- a live lease is left alone -------------------------------------------
scene 'live lease'
make_issue 12 'Add the board' fb:wip:builder
printf '%s\n<!-- fb-team:sep -->\n' \
    "<!-- fb-team:v1 kind=claim role=builder object=issue/12 queue=fb:ready agent=builder@live-1 until=$(( $(date +%s) + 3600 )) -->" \
    >"$GH_STATE/issues/12/comments"
out=$(fbteam tick --no-plan)
assert_contains "$AREA: nothing dispatched" "$out" 'dispatched=0'
assert_absent "$AREA: no release" "$(comments_of issue 12)" 'kind=release'
assert_eq "$AREA: no launch" "$(launches)" '0'

# --- the planner runs only when the team is idle --------------------------
# A planning round has no issue behind it: the output is the issues it writes,
# so its claim is a local lease rather than a label and a marker.
scene 'planner'
out=$(fbteam tick)
assert_contains "$AREA: planner dispatched" "$out" 'dispatch=ok role=planner task=plan name=planner-'
assert_contains "$AREA: planner argv" "$(cat "$FAKE_DIR/supervisor.log")" \
    '--issue 0 --name planner-'
assert_contains "$AREA: planner branch" "$(cat "$FAKE_DIR/supervisor.log")" \
    '--branch fb/planner/planner-'
assert_contains "$AREA: planner stays off github" "$(cat "$FAKE_DIR/supervisor.log")" '--no-gh'
check "$AREA: planner lease written" test -f '.team/planner.lease'
assert_absent "$AREA: planner labels nothing" "$out" 'fb:wip:planner'
assert_eq "$AREA: planner created no object" "$(ls "$GH_STATE/issues" | wc -l | tr -d ' ')" '0'

out=$(fbteam tick)
assert_absent "$AREA: one planner at a time" "$out" 'role=planner'
assert_eq "$AREA: no second planner launched" "$(launches)" '1'

scene 'planner waits'
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick)
assert_contains "$AREA: builder first" "$out" 'role=builder task=issue/12'
assert_absent "$AREA: no planner over a build" "$out" 'role=planner'

scene 'no plan'
out=$(fbteam tick --no-plan)
assert_absent "$AREA: --no-plan dispatches no planner" "$out" 'role=planner'
assert_eq "$AREA: --no-plan launches nothing" "$(launches)" '0'

# --- a pull request is the reviewer's task -------------------------------
scene 'review'
make_pr 7 'Board renderer' fb:review
out=$(fbteam tick --no-plan)
assert_contains "$AREA: reviewer dispatched" "$out" 'dispatch=ok role=reviewer task=pr/7'
assert_contains "$AREA: reviewer argv" "$(cat "$FAKE_DIR/supervisor.log")" \
    '--issue 7 --name reviewer-pr-7 --branch fb/reviewer/pr-7'
assert_contains "$AREA: pull request claimed" "$(labels_of pr 7)" 'fb:wip:reviewer'

# --- a change round continues the pull request's branch -------------------
scene 'change round'
make_pr 7 'Board renderer' fb:changes
set_head pr 7 'fb/builder/issue-12'
out=$(fbteam tick --no-plan)
assert_contains "$AREA: builder takes the round" "$out" 'dispatch=ok role=builder task=pr/7'
assert_contains "$AREA: base is the head" "$(cat "$FAKE_DIR/supervisor.log")" '--base fb/builder/issue-12'
assert_contains "$AREA: push updates the pull request" \
    "$(cat '.team/briefs/builder-pr-7.md')" 'git push -u origin HEAD:fb/builder/issue-12'
finish
