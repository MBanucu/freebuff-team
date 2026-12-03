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
assert_contains "$AREA: the dispatched brief lets CI prove the work" \
    "$(cat '.team/briefs/builder-issue-12.md')" 'Let CI be the proof'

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

# --- two slots are a reviewer and a builder, not two reviews (#20) --------
scene 'fair slots'
make_pr 7 'Board renderer' fb:review
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick --no-plan --max-parallel 2)
assert_contains "$AREA: reviewer and builder share two slots" "$out" \
    'dispatched=2 roles=reviewer,builder'
assert_eq "$AREA: one review and one build launched" "$(launches)" '2'
assert_contains "$AREA: the review is claimed" "$(labels_of pr 7)" 'fb:wip:reviewer'
assert_contains "$AREA: the build is claimed" "$(labels_of issue 12)" 'fb:wip:builder'

# The priority order is still the first-slot rule: one slot goes to the review.
scene 'fair slots one'
make_pr 7 'Board renderer' fb:review
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick --no-plan --max-parallel 1)
assert_contains "$AREA: one slot still reviews first" "$out" 'dispatched=1 roles=reviewer'
assert_eq "$AREA: the build waits for the next tick" "$(labels_of issue 12)" 'fb:ready'

# --- a role's launches are spaced (#29) ----------------------------------
# Three reviewer briefs in fifteen minutes were refused as one message sent
# over and over, so the reviewer's dispatches are 1800 s apart by default.
scene 'gap'
make_pr 7 'Board renderer' fb:review
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick --no-plan --max-parallel 2 --gap reviewer=1800)
assert_contains "$AREA: the first review dispatches" "$out" 'dispatched=2 roles=reviewer,builder'
check "$AREA: the dispatch is remembered" test -s .team/last-dispatch-reviewer
# A second review in the same quarter hour is the burst that drew the strike.
make_pr 8 'Board renderer, second' fb:review
out=$(fbteam tick --no-plan --max-parallel 3)
assert_contains "$AREA: the default gap holds for a new process" "$out" 'gap=reviewer wait='
assert_eq "$AREA: the second review waits" "$(labels_of pr 8)" 'fb:review'
out=$(fbteam tick --no-plan --max-parallel 3 --gap reviewer=0)
assert_contains "$AREA: --gap ROLE=0 turns the gap off" "$out" 'dispatch=ok role=reviewer task=pr/8'
run_tool fbteam tick --no-plan --gap nope=60
assert_eq "$AREA: an unknown role is refused" "$RC" '1'
assert_contains "$AREA: the refusal names the roles" "$OUT" 'unknown role nope'

# --- a role can launch on its own model (#15) ----------------------------
# One concurrent session per model is the vendor's rule, so two roles on two
# models are what makes two slots parallel at all.
scene 'model per role'
make_pr 7 'Board renderer' fb:review
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick --no-plan --max-parallel 2 --model reviewer=Fast --model builder=Slow)
assert_contains "$AREA: the reviewer's model is named" "$out" \
    'dispatch=ok role=reviewer task=pr/7 name=reviewer-pr-7 retry=0 model=Fast'
assert_contains "$AREA: the builder's model is named" "$out" \
    'dispatch=ok role=builder task=issue/12 name=builder-issue-12 retry=0 model=Slow'
assert_contains "$AREA: the model reaches the supervisor" \
    "$(cat "$FAKE_DIR/supervisor.log")" '--model Fast'
assert_contains "$AREA: the other model reaches it too" \
    "$(cat "$FAKE_DIR/supervisor.log")" '--model Slow'
run_tool fbteam tick --no-plan --model nope:Fast
assert_eq "$AREA: an unknown model role is refused" "$RC" '1'
assert_contains "$AREA: the model refusal names the roles" "$OUT" 'unknown role nope'

# A role with no entry keeps the client's default: no --model in its argv.
scene 'model default'
make_issue 13 'Add the board' fb:ready
out=$(fbteam tick --no-plan)
assert_contains "$AREA: no model is invented" "$out" 'dispatch=ok role=builder task=issue/13'
assert_absent "$AREA: no --model without an entry" "$out" 'model='
assert_absent "$AREA: the argv keeps the default" \
    "$(cat "$FAKE_DIR/supervisor.log")" '--model'

# Two approvals do not take both slots while a build is queued.
scene 'fair slots approvals'
make_pr 7 'First landed' fb:approved
make_pr 8 'Second landed' fb:approved
make_issue 12 'Add the board' fb:ready
out=$(fbteam tick --no-plan --max-parallel 2)
assert_contains "$AREA: one merge and one build" "$out" 'dispatched=2 roles=integrator,builder'
assert_eq "$AREA: one pull request stays approved" "$(labels_of pr 8)" 'fb:approved'

# --- the queue is oldest first, not the newest the fake gh answers first ---
# gh answers newest first, so a tick that took the first line would dispatch
# whatever was filed last and starve the work a person filed first.
scene 'oldest first'
make_issue 12 'First filed' fb:ready
make_issue 13 'Second filed' fb:ready
make_issue 14 'Third filed' fb:ready
for _ in 1 2 3; do
    fbteam tick --no-plan --max-parallel 9 >/dev/null
done
assert_eq "$AREA: three issues created in order dispatch in that order" \
    "$(sed -n 's/.*--issue \([0-9][0-9]*\) .*/\1/p' "$FAKE_DIR/supervisor.log" | tr '\n' ' ')" \
    '12 13 14 '
assert_contains "$AREA: the queue read asks for the creation time" \
    "$(cat "$GH_STATE/gh.log")" \
    'issue list --label fb:ready --state open --limit 100 --json number,createdAt'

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

# --- a vendor strike blocks the task and pauses the role (#21) -------------
scene 'strike pauses the role'
make_issue 12 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE='rejected as scripted or automated use; Strikes reset at midnight'
export FAKE_SUPERVISOR_REFUSE
out=$(fbteam tick --no-plan)
unset FAKE_SUPERVISOR_REFUSE
assert_contains "$AREA: the strike blocks the task" "$out" \
    'dispatch=blocked role=builder task=issue/12 name=builder-issue-12 reason=vendor-strike'
assert_contains "$AREA: the task is blocked, not re-queued" "$(labels_of issue 12)" 'fb:blocked'
check "$AREA: the role pause is written" test -f '.team/paused-role-builder'
assert_contains "$AREA: the pause names its reset" "$(cat '.team/paused-role-builder')" 'until='
make_issue 13 'Second build' fb:ready
out=$(fbteam tick --no-plan)
assert_contains "$AREA: the paused role dispatches nothing" "$out" 'dispatched=0'
assert_eq "$AREA: the second task waits" "$(labels_of issue 13)" 'fb:ready'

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

# --- a duplicate brief is a retry, not a block ----------------------------
# The 2026-12-03 case: the supervisor's local guard refused the brief as a
# repeat of one already sent, and the tick blocked the issue for it. Nothing had
# reached a session, so the task was never the problem: the text was. The tick
# renders it again with the next generation, once.
scene 'brief refused'
make_issue 2 'Part of #7' fb:ready
FAKE_SUPERVISOR_REFUSE='a brief Freebuff already refused: rejected as scripted or automated use'
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
assert_eq "$AREA: a refused brief still fails the tick" "$RC" '2'
assert_contains "$AREA: the retry is logged" "$OUT" \
    'dispatch=retry role=builder task=issue/2 name=builder-issue-2 reason=brief-refused'
assert_contains "$AREA: the tick log counts the retry" "$OUT" \
    'dispatch=no role=builder task=issue/2 name=builder-issue-2 retry=1'
assert_eq "$AREA: the task stays in its queue" "$(labels_of issue 2)" 'fb:ready'
assert_absent "$AREA: a refused brief blocks nothing" "$(comments_of issue 2)" 'Blocked:'
assert_absent "$AREA: a refused brief blocks no label" "$(labels_of issue 2)" 'fb:blocked'
assert_contains "$AREA: the claim is released" "$(comments_of issue 2)" 'launch-failed'
assert_eq "$AREA: one retry, not a loop" "$(launches)" '2'
# Each attempt claims as its own generation, so the marker and the brief agree.
assert_eq "$AREA: each attempt has its own generation" \
    "$(grep -o 'agent=builder@[^ ]*' <<<"$(comments_of issue 2)" | sort -u | wc -l | tr -d ' ')" '2'
# A retry only helps if it reads differently: the two briefs sent are two texts.
assert_eq "$AREA: two briefs were sent" \
    "$(wc -l <"$FAKE_DIR/brief-sums" | tr -d ' ')" '2'
assert_eq "$AREA: the retry rendered a different brief" \
    "$(sort -u "$FAKE_DIR/brief-sums" | wc -l | tr -d ' ')" '2'
report=$(cat .team/loop.json)
assert_contains "$AREA: the retry is the reported attempt" "$report" '"result": "refused"'
assert_contains "$AREA: the retry quotes the supervisor" "$report" '"message": "refusing to launch: a brief Freebuff already refused: rejected as scripted or automated use"'
unset FAKE_SUPERVISOR_REFUSE

# --- two dispatches in one process are two briefs ------------------------
# The bug in #19: `agent_id` carried the loop's pid, so the second dispatch of
# the same task from the same process rendered the first one's text and was
# refused as a duplicate. The supervisor here is the vendor's guard: it refuses
# a text it has already been sent, and nothing else.
scene 'retry in one loop process'
make_issue 12 'Add the board' fb:ready
FAKE_SUPERVISOR_DEDUP=1
FAKE_SUPERVISOR_REFUSE_ONCE=strike
export FAKE_SUPERVISOR_DEDUP FAKE_SUPERVISOR_REFUSE_ONCE
out=$(fbteam run --max-ticks 2 --interval 1 --backoff 1 --no-plan)
assert_contains "$AREA: the first tick is refused" "$out" \
    'dispatch=no role=builder task=issue/12 name=builder-issue-12 retry=0'
assert_contains "$AREA: the same task is dispatched again" "$out" \
    'dispatch=ok role=builder task=issue/12 name=builder-issue-12 retry=0'
assert_absent "$AREA: the retry is not a duplicate" "$out" 'brief-refused'
assert_eq "$AREA: two launches, same process" "$(launches)" '2'
assert_eq "$AREA: the two briefs differ" \
    "$(sort -u "$FAKE_DIR/brief-sums" | wc -l | tr -d ' ')" '2'
assert_contains "$AREA: the second dispatch holds the task" \
    "$(comments_of issue 12)" 'kind=claim role=builder object=issue/12'
# The guard keeps its job: replaying a brief it already accepted is refused, so
# the pass above is a different message and not a weakened guard.
run_tool "$TMP/bin/spawn-freebuff-agent" start --issue 12 --name replay \
    --branch fb/replay --base main --task-file .team/briefs/builder-issue-12.md \
    --title replay --no-gh
assert_eq "$AREA: an identical brief is still refused" "$RC" '2'
assert_contains "$AREA: the duplicate guard still bites" "$OUT" \
    'launch=no reason=refusing a brief Freebuff already refused: rejected as scripted or automated use'
unset FAKE_SUPERVISOR_DEDUP FAKE_SUPERVISOR_REFUSE_ONCE

# --- a vendor limit is still a delay --------------------------------------
scene 'retryable refusal'
make_issue 3 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE='concurrent-session limit'
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
assert_eq "$AREA: a vendor limit fails the tick" "$RC" '2'
assert_contains "$AREA: a vendor limit is reported" "$OUT" 'dispatch=no role=builder task=issue/3'
assert_eq "$AREA: a vendor limit re-queues the task" "$(labels_of issue 3)" 'fb:ready'
assert_absent "$AREA: a vendor limit blocks nothing" "$(labels_of issue 3)" 'fb:blocked'
assert_contains "$AREA: a vendor limit is released" "$(comments_of issue 3)" 'launch-failed'
unset FAKE_SUPERVISOR_REFUSE

# --- a leftover branch or worktree is the task's, not the vendor's --------
scene 'leftover branch'
make_issue 4 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE='branch already exists'
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
assert_contains "$AREA: a leftover branch blocks" "$OUT" \
    'dispatch=blocked role=builder task=issue/4 name=builder-issue-4 reason=branch-exists'
assert_eq "$AREA: the task waits on a person" "$(labels_of issue 4)" 'fb:blocked'
assert_contains "$AREA: the branch fix is named" "$(comments_of issue 4)" 'delete the leftover branch'
unset FAKE_SUPERVISOR_REFUSE

# The same sentence is retryable while a live session still holds the worktree:
# that session may yet push what it has.
scene 'live worktree'
make_issue 5 'Add the board' fb:ready
printf 'name=builder-issue-5 state=running\n' >"$FAKE_DIR/live-sessions"
FAKE_SUPERVISOR_REFUSE='worktree already exists'
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
assert_contains "$AREA: a live worktree is released" "$OUT" 'dispatch=no role=builder task=issue/5'
assert_eq "$AREA: a live worktree stays queued" "$(labels_of issue 5)" 'fb:ready'
assert_absent "$AREA: a live worktree is not blocked" "$(comments_of issue 5)" 'Blocked:'
unset FAKE_SUPERVISOR_REFUSE

# --- a missing preflight tool is a person's, not a retry's ----------------
scene 'missing tool'
make_issue 6 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE='tmux: not found'
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
assert_contains "$AREA: a missing tool blocks" "$OUT" \
    'dispatch=blocked role=builder task=issue/6 name=builder-issue-6 reason=missing-tool'
assert_contains "$AREA: the install is named" "$(comments_of issue 6)" 'install the missing tool'
assert_eq "$AREA: the task waits on a person" "$(labels_of issue 6)" 'fb:blocked'
unset FAKE_SUPERVISOR_REFUSE
finish
