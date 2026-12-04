#!/usr/bin/env bash
# Area: guards - pause, refusals, a missing supervisor, init and the loop. These
# are the paths that decide whether a bad night costs one tick or the whole
# queue.
AREA=guards
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

scene() {
    fbteam_setup
    printf '  scene: %s\n' "$1" >&2
}

# --- a loop that has never ticked says so ----------------------------------
# No report is a fact, not an error: `status` names it and the JSON omits it.
scene 'no loop report'
if have_python; then
    run_tool fbteam status
    assert_eq "$AREA: status without a report exits 0" "$RC" '0'
    assert_contains "$AREA: no report is not-running" "$OUT" 'loop state=not-running'
    run_tool fbteam status --json
    assert_absent "$AREA: the absent loop has no object" "$OUT" '"loop"'
else
    printf '  skip guards: no python3 (status)\n' >&2
fi

# --- pause stops dispatch and nothing else --------------------------------
scene 'pause'
make_issue 12 'Add the board' fb:ready
run_tool fbteam pause 'maintenance window'
assert_eq "$AREA: pause exits 0" "$RC" '0'
assert_contains "$AREA: pause says so" "$OUT" 'paused=yes'
check "$AREA: pause writes the file" test -f '.team/PAUSED'

run_tool fbteam tick --no-plan
assert_contains "$AREA: tick skips" "$OUT" 'tick=skipped reason=paused'
assert_eq "$AREA: nothing launched" "$(launches)" '0'
assert_eq "$AREA: queue untouched" "$(labels_of issue 12)" 'fb:ready'
assert_contains "$AREA: a paused tick is reported" "$(cat .team/loop.json)" '"state": "skipped"'

run_tool fbteam resume
assert_eq "$AREA: resume exits 0" "$RC" '0'
assert_contains "$AREA: resume says so" "$OUT" 'paused=no'
check "$AREA: resume removes the file" test ! -f '.team/PAUSED'

out=$(fbteam tick --no-plan)
assert_contains "$AREA: dispatch resumes" "$out" 'dispatch=ok role=builder task=issue/12'

# --- a refused launch releases its claim ----------------------------------
scene 'refusal'
make_issue 12 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE=strike
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
assert_eq "$AREA: refusal is a failed tick" "$RC" '2'
assert_contains "$AREA: refusal reported" "$OUT" 'dispatch=no role=builder task=issue/12'
assert_eq "$AREA: no wip label" "$(labels_of issue 12)" 'fb:ready'
assert_contains "$AREA: release reason" "$(comments_of issue 12)" 'launch-failed'
unset FAKE_SUPERVISOR_REFUSE

# --- the report carries the backoff the loop will actually wait -----------
scene 'refused run'
make_issue 12 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE=strike
export FAKE_SUPERVISOR_REFUSE
out=$(fbteam run --max-ticks 1 --interval 1 --backoff 42 --no-plan)
assert_contains "$AREA: the refused run ends" "$out" 'run=done ticks=1'
assert_contains "$AREA: the report carries the backoff" "$(cat .team/loop.json)" '"seconds": 42'
assert_contains "$AREA: the report carries the attempt" "$(cat .team/loop.json)" \
    '"message": "refusing to launch: strike"'
unset FAKE_SUPERVISOR_REFUSE

# --- a vendor policy refusal stops the machine (#40) ----------------------
# The sentence names the brief's shape (a job handed over by another agent),
# which no other role's brief changes. The task is not at fault, so it stays
# queued; the machine is what stops.
scene 'vendor policy'
make_issue 12 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE='Freebuff did not send this message to the model. It breaks the usage policy (Driven by another agent)'
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam tick --no-plan
unset FAKE_SUPERVISOR_REFUSE
assert_eq "$AREA: a policy refusal is its own exit" "$RC" '3'
assert_contains "$AREA: the dispatch is paused" "$OUT" \
    'dispatch=paused role=builder task=issue/12 name=builder-issue-12 reason=vendor-policy'
assert_contains "$AREA: the tick says it paused" "$OUT" 'tick=paused repo='
assert_contains "$AREA: the task stays queued" "$(labels_of issue 12)" 'fb:ready'
assert_absent "$AREA: the task is not blocked" "$(labels_of issue 12)" 'fb:blocked'
check "$AREA: the machine is paused" test -f '.team/PAUSED'
assert_contains "$AREA: the pause quotes the vendor" "$(cat '.team/PAUSED')" 'usage policy'
assert_contains "$AREA: the report is paused" "$(cat .team/loop.json)" '"state": "paused"'
assert_contains "$AREA: the report names the reason" "$(cat .team/loop.json)" '"reason": "vendor-policy"'
run_tool fbteam tick --no-plan
assert_contains "$AREA: the next tick skips" "$OUT" 'tick=skipped reason=paused'

# --- the loop stops on a policy refusal instead of backing off ------------
scene 'policy refusal stops the run'
make_issue 12 'Add the board' fb:ready
FAKE_SUPERVISOR_REFUSE='it breaks the usage policy (Driven by another agent)'
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam run --max-ticks 3 --interval 1 --backoff 1 --no-plan
unset FAKE_SUPERVISOR_REFUSE
assert_eq "$AREA: a policy refusal stops the run" "$RC" '3'
assert_contains "$AREA: the run says why it stopped" "$OUT" 'run=stopped reason=vendor-policy ticks=1'
assert_absent "$AREA: the run does not run to the tick cap" "$OUT" 'run=done'

# --- a missing supervisor is a failed tick, not a stuck claim -------------
scene 'missing supervisor'
make_issue 12 'Add the board' fb:ready
# Not just off PATH: a machine that has the real supervisor installed would
# launch a session here, and the test would pass for the wrong reason.
FB_TEAM_SUPERVISOR="$TMP/bin/absent-supervisor"
export FB_TEAM_SUPERVISOR
run_tool fbteam tick --no-plan
assert_eq "$AREA: missing supervisor fails" "$RC" '2'
assert_contains "$AREA: missing supervisor named" "$OUT" 'supervisor=missing'
assert_eq "$AREA: claim released" "$(labels_of issue 12)" 'fb:ready'
unset FB_TEAM_SUPERVISOR

# --- init is idempotent, and creates no issue of its own ------------------
scene 'init'
out=$(fbteam init)
assert_contains "$AREA: label created" "$out" 'label=ok name=fb:ready'
assert_contains "$AREA: wip label created" "$out" 'label=ok name=fb:wip:integrator'
assert_absent "$AREA: init creates no issue" "$out" 'issue='
assert_absent "$AREA: no log label any more" "$(cat "$GH_STATE/labels")" 'fb:log'
assert_eq "$AREA: no issue exists" "$(ls "$GH_STATE/issues" | wc -l | tr -d ' ')" '0'

out=$(fbteam init)
assert_contains "$AREA: second init is harmless" "$out" 'label=ok name=fb:ready'
assert_eq "$AREA: still no issue" "$(ls "$GH_STATE/issues" | wc -l | tr -d ' ')" '0'

scene 'init dry run'
out=$(fbteam init --dry-run)
assert_contains "$AREA: dry run names a label" "$out" 'would-create label=fb:ready'
assert_absent "$AREA: dry run creates nothing" "$(cat "$GH_STATE/labels")" 'fb:ready'
assert_eq "$AREA: dry run creates no issue" "$(ls "$GH_STATE/issues" | wc -l | tr -d ' ')" '0'

# --- the loop -------------------------------------------------------------
scene 'run'
make_issue 12 'Add the board' fb:ready
out=$(fbteam run --max-ticks 1 --interval 1 --no-plan)
assert_contains "$AREA: run finishes" "$out" 'run=done ticks=1'
assert_eq "$AREA: run dispatched" "$(launches)" '1'

out=$(fbteam run --max-ticks 2 --interval 1 --dry-run --no-plan)
assert_contains "$AREA: dry run loops" "$out" 'run=done ticks=2'
assert_eq "$AREA: dry run launched nothing" "$(launches)" '1'

run_tool fbteam run --max-ticks 1 --interval nope
assert_eq "$AREA: bad interval exits 1" "$RC" '1'

# --- the command surface --------------------------------------------------
scene 'command surface'
run_tool fbteam
assert_eq "$AREA: no command exits 2" "$RC" '2'
assert_contains "$AREA: no command prints usage" "$OUT" 'a team of Freebuff agents working a GitHub repository'

run_tool fbteam nonsense
assert_eq "$AREA: unknown command exits 2" "$RC" '2'
assert_contains "$AREA: unknown command named" "$OUT" 'unknown command: nonsense'

run_tool fbteam help tick
assert_eq "$AREA: help exits 0" "$RC" '0'
assert_contains "$AREA: help is the command's" "$OUT" 'usage: fb-team tick'

run_tool fbteam tick --max-parallel many
assert_eq "$AREA: bad number exits 1" "$RC" '1'
assert_contains "$AREA: bad number named" "$OUT" '--max-parallel needs a number'

# --- ask: one session, no issue behind it ---------------------------------
scene 'ask'
make_issue 12 'Add the board' fb:ready
run_tool fbteam ask
assert_eq "$AREA: ask without a request exits 1" "$RC" '1'
assert_contains "$AREA: ask names the missing request" "$OUT" 'a request is required'

run_tool fbteam ask --role nonsense 'do a thing'
assert_eq "$AREA: ask rejects an unknown role" "$RC" '1'
assert_contains "$AREA: ask names the roles" "$OUT" 'unknown role: nonsense'

out=$(fbteam ask --dry-run 'make the board show leases')
assert_contains "$AREA: ask dry run plans a session" "$out" 'would-ask role=builder'
assert_contains "$AREA: ask dry run names the branch" "$out" 'branch=fb/ask/ask-'
assert_eq "$AREA: ask dry run launches nothing" "$(launches)" '0'
assert_eq "$AREA: ask dry run labels nothing" "$(labels_of issue 12)" 'fb:ready'

out=$(fbteam ask 'make the board show leases')
assert_contains "$AREA: ask launches" "$out" 'ask=ok name=ask-'
assert_eq "$AREA: ask launched one session" "$(launches)" '1'
assert_contains "$AREA: ask uses the issue sentinel" "$(cat "$FAKE_DIR/supervisor.log")" '--issue 0'
assert_contains "$AREA: ask stays off github" "$(cat "$FAKE_DIR/supervisor.log")" '--no-gh'
assert_eq "$AREA: ask did not touch the queue" "$(labels_of issue 12)" 'fb:ready'
assert_absent "$AREA: ask comments nowhere" "$(comments_of issue 12)" 'fb-team:v1'
brief=$(ls .team/briefs/ask-*.md | head -1)
assert_contains "$AREA: brief carries the request" "$(cat "$brief")" 'make the board show leases'
assert_contains "$AREA: brief says nothing is labelled" "$(cat "$brief")" 'nothing is labelled'
assert_absent "$AREA: brief is not a claim" "$(cat "$brief")" 'kind=claim'
assert_absent "$AREA: brief expects no queue move" "$(cat "$brief")" 'fb:ready'

FAKE_SUPERVISOR_REFUSE=strike
export FAKE_SUPERVISOR_REFUSE
run_tool fbteam ask 'another request'
assert_eq "$AREA: a refused ask exits 2" "$RC" '2'
assert_contains "$AREA: a refused ask says so" "$OUT" 'ask=no name=ask-'
unset FAKE_SUPERVISOR_REFUSE

# --- send: a follow-up to a live session ----------------------------------
scene 'send'
run_tool fbteam send
assert_eq "$AREA: send without a name exits 1" "$RC" '1'
run_tool fbteam send ask-1
assert_eq "$AREA: send without a message exits 1" "$RC" '1'
run_tool fbteam send ask-1 'also update the docs'
assert_eq "$AREA: send exits 0" "$RC" '0'
assert_eq "$AREA: send passes name and text" \
    "$(tail -1 "$FAKE_DIR/supervisor.log")" 'send ask-1 -- also update the docs'
run_tool fbteam send ask-1 -- '-a line that starts with a dash'
assert_contains "$AREA: send keeps a leading dash" \
    "$(tail -1 "$FAKE_DIR/supervisor.log")" '-a line that starts with a dash'
FB_TEAM_SUPERVISOR="$TMP/bin/absent-supervisor"
export FB_TEAM_SUPERVISOR
run_tool fbteam send ask-1 'text'
assert_eq "$AREA: send without a supervisor exits 1" "$RC" '1'
assert_contains "$AREA: send names the missing supervisor" "$OUT" 'supervisor=missing'
unset FB_TEAM_SUPERVISOR
finish
