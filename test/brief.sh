#!/usr/bin/env bash
# Area: the brief - the charter a role receives, its placeholders, and the
# reporting contract the tool appends to every one of them.
AREA=brief
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

fbteam_setup

out=$(fbteam brief builder issue/12)
assert_contains "$AREA: builder charter" "$out" 'You are the builder for team/demo'
assert_contains "$AREA: task substituted" "$out" 'issue/12 is yours'
assert_absent "$AREA: no placeholders left" "$out" '{{'
assert_contains "$AREA: branch" "$out" 'fb/builder/issue-12'
assert_contains "$AREA: push refspec" "$out" 'git push -u origin fb/builder/issue-12'
assert_contains "$AREA: claim marker" "$out" '<!-- fb-team:v1 role=builder task=issue/12 agent=brief-preview -->'
assert_contains "$AREA: result contract" "$out" 'state=done|blocked|failed'
assert_contains "$AREA: no attribution" "$out" 'no `Co-Authored-By` trailer'
assert_contains "$AREA: lease named" "$out" '90 minutes'

# Issue #16: a brief that does not say to let CI prove the work tells an agent
# to burn the phone on a suite CI already runs from the pushed branch.
assert_contains "$AREA: four contract rules" "$out" 'Four things make that possible.'
assert_contains "$AREA: the brief lets CI prove the work" "$out" \
    '**4. Let CI be the proof.** Push your branch and read `gh pr checks <n>`.'
assert_contains "$AREA: the CI rule names the result field" "$out" '`tests=`'
assert_contains "$AREA: the CI rule rules out a whole suite" "$out" \
    'Do not run a whole suite on this machine'

out=$(fbteam brief reviewer pr/7)
assert_contains "$AREA: reviewer charter" "$out" 'You are the reviewer'
assert_contains "$AREA: review task" "$out" 'pr/7 is a pull request'
assert_contains "$AREA: approve label" "$out" 'fb:approved'

out=$(fbteam brief integrator pr/7)
assert_contains "$AREA: integrator charter" "$out" 'You are the integrator'
assert_contains "$AREA: merge command" "$out" 'gh pr merge <number> --squash'

# Every dispatch names its work, branch, minute and round, and opens with a
# sentence that differs by role and by round, so three reviewer briefs are not
# one message repeated (#21).
out_build=$(fbteam brief builder pr/7)
assert_contains "$AREA: the brief names its dispatch" "$out_build" '## This dispatch'
assert_contains "$AREA: the dispatch names the work" "$out_build" 'Work `pr/7` on `fb/builder/pr-7`'
assert_contains "$AREA: a change round says so" "$out_build" 'Round: change'
assert_contains "$AREA: a change round opens differently" "$out_build" \
    'Continue the pull request on its existing branch.'
out_review=$(fbteam brief reviewer pr/8)
assert_contains "$AREA: a review round says so" "$out_review" 'Round: review'
assert_contains "$AREA: a review opens differently" "$out_review" \
    'Read this pull request as its reviewer.'
assert_contains "$AREA: a new task says first" "$(fbteam brief builder issue/9)" 'Round: first'

out=$(fbteam brief planner plan)
assert_contains "$AREA: planner charter" "$out" 'You are the planner'
assert_contains "$AREA: planner round" "$out" 'This is a planning round'
assert_absent "$AREA: planner has no log issue" "$out" 'team log'
assert_absent "$AREA: planner claims nothing" "$out" 'kind=claim'

run_tool fbteam brief builder plan
assert_eq "$AREA: plan belongs to the planner" "$RC" '1'
assert_contains "$AREA: plan refusal says whose it is" "$OUT" "plan is the planner's round"

out=$(fbteam brief builder 12)
assert_contains "$AREA: bare number is an issue" "$out" 'issue/12 is yours'

# Install recommends `ln -s` on PATH, so the charters are resolved beside the
# real file and not beside the link.
ln -s "$TOOL" "$TMP/bin/fb-team-link"
out=$(bash "$TMP/bin/fb-team-link" brief builder issue/12)
assert_contains "$AREA: symlinked install finds the charters" "$out" 'You are the builder for team/demo'

# A role that does not exist is a usage error, not a rendered brief.
run_tool fbteam brief wizard issue/12
assert_eq "$AREA: unknown role exits 1" "$RC" 1
assert_contains "$AREA: unknown role names the roles" "$OUT" 'roles: planner builder reviewer integrator'

run_tool fbteam brief builder nonsense
assert_eq "$AREA: bad task exits 1" "$RC" 1
assert_contains "$AREA: bad task names the shape" "$OUT" 'issue/N, pr/N, plan or N'

# The charters are the roster: every role the tool dispatches has one, and each
# names the labels it moves so the protocol has a single written home.
for role in planner builder reviewer integrator; do
    check "$AREA: charter $role" test -f "$ROOT/roles/$role.md"
done
finish
