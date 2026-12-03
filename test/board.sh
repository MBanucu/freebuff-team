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
   "labels": [{"name": "fb:wip:builder"}], "updatedAt": "2026-12-03T09:00:00Z"},
  {"number": 9, "title": "Pick a license", "url": "https://example.invalid/9",
   "labels": [{"name": "fb:blocked"}], "updatedAt": "2026-12-03T08:00:00Z"}
]
EOF
cat >"$GH_STATE/json/pr-list.json" <<'EOF'
[
  {"number": 7, "title": "Board renderer", "url": "https://example.invalid/7",
   "labels": [{"name": "fb:review"}], "isDraft": false, "updatedAt": "2026-12-03T09:10:00Z"}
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

# --- errors --------------------------------------------------------------
run_tool "$PYTHON" "$board" --format text --input "$TMP/absent.json"
assert_eq "$AREA: missing snapshot exits" "$RC" '1'
assert_contains "$AREA: missing snapshot named" "$OUT" 'cannot read'
finish
