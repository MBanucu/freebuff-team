#!/usr/bin/env bash
# Area: the board - the read-only view over queues, leases and blocked work,
# rendered from a snapshot and from the fake gh.
AREA=board
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

need_python() {
    command -v "${FB_TEAM_PYTHON:-python3}" >/dev/null 2>&1 || {
        printf 'skip board: no python3 (0 checks)\n'
        exit 0
    }
}
need_python
fbteam_setup
board="$ROOT/tools/board.py"
fixture="$TEST_DIR/fixtures/board.json"

# --- text ----------------------------------------------------------------
NOW=1764800000
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: repo" "$out" 'repo=team/demo'
assert_contains "$AREA: paused default" "$out" 'paused=no'
assert_contains "$AREA: builder queue" "$out" 'queue role=builder label=fb:ready kind=issue count=1 oldest=12'
assert_contains "$AREA: reviewer queue" "$out" 'queue role=reviewer label=fb:review kind=pr count=1 oldest=7'
assert_contains "$AREA: lease row" "$out" 'wip role=reviewer task=pr/7 agent=reviewer@host-1'
assert_contains "$AREA: lease remaining" "$out" 'remaining=4m'
assert_contains "$AREA: blocked row" "$out" 'blocked task=issue/9 title=Pick a license'
assert_contains "$AREA: blocked reason" "$out" 'blocked task=issue/9 title=Pick a license reason=brief-refused'

# --- which model each role launches on (#36) -----------------------------
# The board resolves the same environment the tick reads, and never names a
# model that was not configured.
out=$(FB_TEAM_MODELS='reviewer:Fast,builder:Slow' "$PYTHON" "$board" \
    --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: a configured model is named" "$out" 'model role=reviewer name=Fast'
assert_contains "$AREA: a second configured model is named" "$out" 'model role=builder name=Slow'
assert_contains "$AREA: an unset role reads dash" "$out" 'model role=integrator name=-'
out=$(FB_TEAM_MODELS='nobody:X' "$PYTHON" "$board" \
    --format text --input "$fixture" --now "$NOW")
assert_absent "$AREA: an unknown role names nothing" "$out" 'name=X'
out=$(FB_TEAM_MODELS='reviewer:Fast' "$PYTHON" "$board" \
    --format markdown --input "$fixture" --now "$NOW")
assert_contains "$AREA: markdown names the model" "$out" 'reviewer `Fast`'
out=$(FB_TEAM_MODELS='reviewer:Fast' "$PYTHON" "$board" \
    --format json --input "$fixture" --now "$NOW")
printf '%s' "$out" >"$TMP/models-board.json"
check "$AREA: json carries the models" "$PYTHON" -c \
    'import json,sys; d=json.load(open(sys.argv[1])); rows={r["role"]: r["model"] for r in d["models"]}; assert rows["reviewer"]=="Fast" and rows["builder"] is None, rows' \
    "$TMP/models-board.json"

# PAUSED is the same file the tick reads.
mkdir -p .team
: >.team/PAUSED
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: paused read" "$out" 'paused=yes'
rm -f .team/PAUSED

# --- json ----------------------------------------------------------------
out=$("$PYTHON" "$board" --format json --input "$fixture" --now "$NOW")
printf '%s' "$out" >"$TMP/board.json"
check "$AREA: json parses" "$PYTHON" -c \
    'import json,sys; d=json.load(open(sys.argv[1])); assert len(d["queues"])==4, d; assert d["queues"][0]["count"]==1, d["queues"][0]; assert d["wip"][0]["remaining_minutes"]==4, d["wip"][0]; assert d["blocked"][0]["number"]==9; assert d["blocked"][0]["reason"]=="brief-refused", d["blocked"][0]' \
    "$TMP/board.json"

# --- markdown ------------------------------------------------------------
out=$("$PYTHON" "$board" --format markdown --input "$fixture" --now "$NOW")
assert_contains "$AREA: markdown title" "$out" '# Team board'
assert_contains "$AREA: markdown goal" "$out" '[VISION.md](VISION.md)'
assert_contains "$AREA: markdown queue row" "$out" '| builder | `fb:ready` | 1 | #12 Add the board |'
assert_contains "$AREA: markdown wip row" "$out" '| reviewer | #7 Board renderer | `reviewer@host-1` | 4 min |'
assert_contains "$AREA: markdown blocked" "$out" '- #9 Pick a license'
assert_contains "$AREA: markdown blocked reason" "$out" 'Pick a license — `brief-refused`'

# --- from gh -------------------------------------------------------------
cat >"$GH_STATE/json/repo.json" <<'EOF'
{"nameWithOwner": "team/demo"}
EOF
cat >"$GH_STATE/json/issue-list.json" <<'EOF'
[
  {"number": 12, "title": "Add the board", "url": "https://example.invalid/12",
   "labels": [{"name": "fb:wip:builder"}], "createdAt": "2026-12-03T07:00:00Z",
   "updatedAt": "2026-12-03T09:00:00Z"},
  {"number": 9, "title": "Pick a license", "url": "https://example.invalid/9",
   "labels": [{"name": "fb:blocked"}], "createdAt": "2026-12-01T08:00:00Z",
   "updatedAt": "2026-12-03T08:00:00Z"}
]
EOF
cat >"$GH_STATE/json/pr-list.json" <<'EOF'
[
  {"number": 7, "title": "Board renderer", "url": "https://example.invalid/7",
   "labels": [{"name": "fb:review"}], "isDraft": false,
   "createdAt": "2026-12-03T09:05:00Z", "updatedAt": "2026-12-03T09:10:00Z"}
]
EOF
# The lease clock is pinned with --now, so the assertion is a number rather
# than a race between the fixture and the render.
GH_NOW=$(date +%s)
make_issue 12 'Add the board' fb:wip:builder
printf '%s\n<!-- fb-team:sep -->\n' \
    "<!-- fb-team:v1 kind=claim role=builder object=issue/12 queue=fb:ready agent=builder@host-1 until=$(( GH_NOW + 1200 )) -->" \
    >"$GH_STATE/issues/12/comments"

# A blocked task's reason is read from its own comment, the same read the app
# makes.
make_issue 9 'Pick a license' fb:blocked
printf '%s\n<!-- fb-team:sep -->\n' \
    '<!-- fb-team:v1 kind=event role=- object=issue/9 queue=- agent=builder@host-1 until=0 -->
Blocked: brief-refused — no retry can fix this.' \
    >"$GH_STATE/issues/9/comments"

out=$("$PYTHON" "$board" --format text --now "$GH_NOW")
assert_contains "$AREA: gh repo" "$out" 'repo=team/demo'
assert_contains "$AREA: gh queue" "$out" 'queue role=reviewer label=fb:review kind=pr count=1 oldest=7'
assert_contains "$AREA: gh lease" "$out" 'wip role=builder task=issue/12 agent=builder@host-1'
assert_contains "$AREA: gh lease clock" "$out" 'remaining=20m'
assert_contains "$AREA: gh blocked reason" "$out" 'blocked task=issue/9 title=Pick a license reason=brief-refused'

# --- oldest= is the object the tick picks ---------------------------------
# The queue is oldest first in exactly one place: the board's `oldest=` and the
# tick's `next_task` have to name the same object, or the board lies. Both read
# the same three issues, one through the fake's `number createdAt` template and
# one through its `--json` snapshot.
rm -rf "$GH_STATE/issues/12" "$GH_STATE/issues/9"
make_issue 31 'First filed' fb:ready
make_issue 32 'Second filed' fb:ready
make_issue 33 'Third filed' fb:ready
set_created issue 31 '2026-12-03T00:01:00Z'
set_created issue 32 '2026-12-03T00:02:00Z'
set_created issue 33 '2026-12-03T00:03:00Z'
cat >"$GH_STATE/json/issue-list.json" <<'EOF'
[
  {"number": 33, "title": "Third filed", "url": "https://example.invalid/33",
   "labels": [{"name": "fb:ready"}], "createdAt": "2026-12-03T00:03:00Z"},
  {"number": 32, "title": "Second filed", "url": "https://example.invalid/32",
   "labels": [{"name": "fb:ready"}], "createdAt": "2026-12-03T00:02:00Z"},
  {"number": 31, "title": "First filed", "url": "https://example.invalid/31",
   "labels": [{"name": "fb:ready"}], "createdAt": "2026-12-03T00:01:00Z"}
]
EOF
out=$("$PYTHON" "$board" --format text --now "$GH_NOW")
assert_contains "$AREA: oldest is the issue filed first" "$out" \
    'queue role=builder label=fb:ready kind=issue count=3 oldest=31'
run_tool fbteam tick --dry-run --no-plan
assert_contains "$AREA: the tick picks the board's oldest" "$OUT" \
    'would-dispatch role=builder task=issue/31'

# --- the loop's report, which is local rather than GitHub state -----------
mkdir -p .team
cat >.team/loop.json <<'EOF'
{"v": 1, "pid": 22993, "started": "2026-12-03T13:50:00Z",
 "tick": {"at": "2026-12-03T14:02:11Z", "state": "backoff", "dispatched": 0},
 "backoff": {"seconds": 900, "until": "2026-12-03T14:17:11Z", "reason": "dispatch-refused"},
 "attempt": {"role": "builder", "task": "issue/2", "name": "builder-issue-2", "result": "refused", "reason": "brief-refused", "message": "refusing a brief Freebuff already refused"},
 "last_ok": {"at": "2026-12-03T12:05:00Z", "role": "builder", "task": "issue/3", "result": "dispatched"}}
EOF
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: loop line" "$out" \
    'loop state=backoff reason=dispatch-refused until=2026-12-03T14:17:11Z attempt=builder issue/2 refused:brief-refused'

out=$("$PYTHON" "$board" --format markdown --input "$fixture" --now "$NOW")
assert_contains "$AREA: markdown loop line" "$out" 'loop state=backoff reason=dispatch-refused'

out=$("$PYTHON" "$board" --format json --input "$fixture" --now "$NOW")
printf '%s' "$out" >"$TMP/loop-board.json"
check "$AREA: json carries the report" "$PYTHON" -c \
    'import json,sys; d=json.load(open(sys.argv[1])); assert d["loop"]["tick"]["state"]=="backoff", d.get("loop"); assert d["loop"]["attempt"]["message"].startswith("refusing a brief"), d["loop"]' \
    "$TMP/loop-board.json"

rm -f .team/loop.json
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: an absent report is not-running" "$out" 'loop state=not-running'
assert_absent "$AREA: no pause line without a pause" "$out" 'paused-role'

# --- a role an answer paused (#31) ----------------------------------------
cat >.team/loop.json <<'EOF'
{"v": 1,
 "tick": {"at": "2025-12-03T22:00:00Z", "state": "backoff", "dispatched": 0},
 "paused": {"role": "reviewer", "until": "2025-12-04T00:00:00Z"}}
EOF
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: a paused role is named" "$out" \
    'paused-role role=reviewer until=2025-12-04T00:00:00Z reason=vendor-strike'

out=$("$PYTHON" "$board" --format markdown --input "$fixture" --now "$NOW")
assert_contains "$AREA: markdown names the paused role" "$out" \
    'Role `reviewer` is paused by a vendor strike until 2025-12-04T00:00:00Z.'

out=$("$PYTHON" "$board" --format json --input "$fixture" --now "$NOW")
printf '%s' "$out" >"$TMP/paused-board.json"
check "$AREA: json carries the pause" "$PYTHON" -c \
    'import json,sys; d=json.load(open(sys.argv[1])); assert d["paused_role"]=={"role":"reviewer","until":"2025-12-04T00:00:00Z"}, d.get("paused_role")' \
    "$TMP/paused-board.json"

# A pause that already reset, or one the file wrote badly, is not drawn.
cat >.team/loop.json <<'EOF'
{"v": 1, "tick": {"state": "idle"},
 "paused": {"role": "reviewer", "until": "2025-12-03T00:00:00Z"}}
EOF
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_absent "$AREA: a reset pause is not drawn" "$out" 'paused-role'
cat >.team/loop.json <<'EOF'
{"v": 1, "tick": {"state": "idle"},
 "paused": {"role": "reviewer", "until": "soon"}}
EOF
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_absent "$AREA: an unreadable reset is not drawn" "$out" 'paused-role'

# --- change rounds and blocked pull requests (#2) ------------------------
# protocol.md puts `fb:changes` on a pull request and `fb:blocked` on either, so
# a board that reads issues only hides the task a builder picks up first.
cat >"$TMP/change-round.json" <<'EOF'
{"repo":"team/demo",
 "issues":[{"number":9,"title":"Pick a license","url":"u","labels":[{"name":"fb:blocked"}]}],
 "prs":[{"number":7,"title":"Change round","url":"u","labels":[{"name":"fb:changes"}]},
        {"number":8,"title":"Needs a decision","url":"u","labels":[{"name":"fb:blocked"}]}],
 "comments":{}}
EOF
out=$("$PYTHON" "$board" --format text --input "$TMP/change-round.json" --now "$NOW")
assert_contains "$AREA: a change round is a pull request" "$out" \
    'queue role=builder label=fb:changes kind=pr count=1 oldest=7'
assert_contains "$AREA: a blocked pull request is drawn" "$out" \
    'blocked task=pr/8 title=Needs a decision'
assert_contains "$AREA: a blocked issue keeps its shape" "$out" \
    'blocked task=issue/9 title=Pick a license'

out=$("$PYTHON" "$board" --format markdown --input "$TMP/change-round.json" --now "$NOW")
assert_contains "$AREA: markdown lists the blocked issue" "$out" '#9 Pick a license'
assert_contains "$AREA: markdown lists the blocked pull request" "$out" '#8 Needs a decision'

out=$("$PYTHON" "$board" --format json --input "$TMP/change-round.json" --now "$NOW")
printf '%s' "$out" >"$TMP/change-round-board.json"
check "$AREA: json names the blocked pull request" "$PYTHON" -c \
    'import json,sys; d=json.load(open(sys.argv[1])); rows={(r["kind"],r["number"]) for r in d["blocked"]}; assert rows=={("issue",9),("pr",8)}, rows' \
    "$TMP/change-round-board.json"

# --- a role inside its dispatch gap (#38) --------------------------------
# The tick skipped the role; without this line an empty queue reads as idle.
printf '%s\n' "$((NOW - 60))" >.team/last-dispatch-reviewer
printf '%s\n' "$((NOW - 2000))" >.team/last-dispatch-builder
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: a waiting role is named" "$out" 'gap role=reviewer wait=1740s'
assert_absent "$AREA: a role past its gap is not named" "$out" 'gap role=builder'
assert_absent "$AREA: a role with no gap is not named" "$out" 'gap role=integrator'
out=$(FB_TEAM_GAPS='reviewer=120,builder=0' "$PYTHON" "$board" \
    --format text --input "$fixture" --now "$NOW")
assert_contains "$AREA: a configured gap is read" "$out" 'gap role=reviewer wait=60s'
assert_absent "$AREA: a disabled gap is not named" "$out" 'gap role=builder'
out=$("$PYTHON" "$board" --format markdown --input "$fixture" --now "$NOW")
assert_contains "$AREA: markdown names the wait" "$out" 'Waiting on a gap: reviewer 1740s'
out=$("$PYTHON" "$board" --format json --input "$fixture" --now "$NOW")
printf '%s' "$out" >"$TMP/gap-board.json"
check "$AREA: json carries the gap" "$PYTHON" -c \
    'import json,sys; d=json.load(open(sys.argv[1])); rows=d["gaps"]; assert len(rows)==1 and rows[0]["role"]=="reviewer" and rows[0]["wait_seconds"]==1740, rows' \
    "$TMP/gap-board.json"
rm -f .team/last-dispatch-reviewer .team/last-dispatch-builder
out=$("$PYTHON" "$board" --format text --input "$fixture" --now "$NOW")
assert_absent "$AREA: no file means no gap line" "$out" 'gap role='

# --- errors --------------------------------------------------------------
run_tool "$PYTHON" "$board" --format text --input "$TMP/absent.json"
assert_eq "$AREA: missing snapshot exits" "$RC" '1'
assert_contains "$AREA: missing snapshot named" "$OUT" 'cannot read'
finish
