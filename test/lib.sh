#!/usr/bin/env bash
# Shared harness: a temp tree, a fake `gh` backed by files, a fake supervisor
# and the assertion helpers every area uses.
#
# `set -e` is deliberately off: an assertion that fails must not abort the
# remaining checks, or a run would report the first failure only.
set -uo pipefail

TEST_DIR=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
ROOT=$(CDPATH='' cd -- "$TEST_DIR/.." && pwd) || exit 1
TOOL="$ROOT/fb-team"
# Read by the areas that call tools/board.py; shellcheck sees only this file.
# shellcheck disable=SC2034
PYTHON=${FB_TEAM_PYTHON:-python3}
CHECKS=0
FAILED=0
# Set by run_tool and read by the areas, not by this file.
# shellcheck disable=SC2034
OUT=''
# shellcheck disable=SC2034
RC=0

# The artifact is run through bash rather than by its shebang: this suite runs
# on phones that have no /usr/bin/env, and the shipped shebang stays the
# portable one. FB_TEAM_PYTHON is the interpreter for tools/board.py.
fbteam() {
    bash "$TOOL" "$@"
}

# fbteam_setup: a fresh repository state and a PATH whose `gh` and supervisor
# are the fakes. Calling it again starts a new scene, which is how an area gets
# more than one independent repository.
fbteam_setup() {
    TMP=$(mktemp -d "${TMPDIR:-/tmp}/fb-team-test.XXXXXX") || exit 1
    trap 'rm -rf "$TMP"' EXIT
    export TMP
    export GH_STATE="$TMP/gh"
    mkdir -p "$GH_STATE/issues" "$GH_STATE/prs" "$GH_STATE/json" "$TMP/bin"
    printf 'team/demo\n' >"$GH_STATE/repo"
    : >"$GH_STATE/labels"
    printf '100\n' >"$GH_STATE/next"
    : >"$GH_STATE/gh.log"
    cp "$TEST_DIR/fake-gh.sh" "$TMP/bin/gh"
    cp "$TEST_DIR/fake-supervisor.sh" "$TMP/bin/spawn-freebuff-agent"
    # The fakes are exec'd from Python too (tools/board.py calls gh), and a
    # shebang this machine cannot resolve is not a failure Python retries: it
    # falls through to the next `gh` on PATH, which would be the real one. The
    # suite rewrites both shebangs to this machine's bash.
    _abs_shebang "$TMP/bin/gh"
    _abs_shebang "$TMP/bin/spawn-freebuff-agent"
    export PATH="$TMP/bin:$PATH"
    export FAKE_DIR="$TMP/fake"
    mkdir -p "$FAKE_DIR"
    WORK="$TMP/work"
    mkdir -p "$WORK"
    cd "$WORK" || exit 1
    unset FB_TEAM_DIR FB_TEAM_MAX_PARALLEL FB_TEAM_LEASE_MINUTES \
        FB_TEAM_SUPERVISOR FB_TEAM_GH FB_TEAM_INTERVAL FB_TEAM_BACKOFF \
        FB_TEAM_AUTO_STOP FB_TEAM_ROLES
    unset FAKE_SUPERVISOR_REFUSE
}

_abs_shebang() { # file
    local bashbin
    bashbin=$(command -v bash) || return 1
    {
        printf '#!%s\n' "$bashbin"
        tail -n +2 "$1"
    } >"$1.tmp" && mv "$1.tmp" "$1"
    chmod +x "$1"
}

# make_issue NUMBER TITLE LABEL...
make_issue() {
    local n=$1 title=$2
    shift 2
    _make_object issues "$n" "$title" "$@"
}

# make_pr NUMBER TITLE LABEL...
make_pr() {
    local n=$1 title=$2
    shift 2
    _make_object prs "$n" "$title" "$@"
}

# _created_now: an ISO creation time from a per-state counter, so "created in
# this order" is a fact the fake can answer: the first object made in a scene
# is the oldest. A test that needs another date calls set_created.
_created_now() {
    local seq=0
    [ -f "$GH_STATE/created-seq" ] && seq=$(cat "$GH_STATE/created-seq")
    seq=$(( seq + 1 ))
    printf '%s\n' "$seq" >"$GH_STATE/created-seq"
    date -u -d "@$(( 1764800000 + seq * 60 ))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null ||
        date -u -r "$(( 1764800000 + seq * 60 ))" +%Y-%m-%dT%H:%M:%SZ
}

_make_object() {
    local dir=$1 n=$2 title=$3 label
    shift 3
    mkdir -p "$GH_STATE/$dir/$n"
    printf '%s\n' "$title" >"$GH_STATE/$dir/$n/title"
    printf 'open\n' >"$GH_STATE/$dir/$n/state"
    _created_now >"$GH_STATE/$dir/$n/created"
    : >"$GH_STATE/$dir/$n/labels"
    : >"$GH_STATE/$dir/$n/comments"
    printf 'fb/head\n' >"$GH_STATE/$dir/$n/head"
    for label in "$@"; do
        printf '%s\n' "$label" >>"$GH_STATE/$dir/$n/labels"
    done
}

labels_of() { # kind n -> the fake's label lines
    local dir='issues'
    if [ "$1" = pr ]; then dir='prs'; fi
    cat "$GH_STATE/$dir/$2/labels"
}

comments_of() { # kind n
    local dir='issues'
    if [ "$1" = pr ]; then dir='prs'; fi
    cat "$GH_STATE/$dir/$2/comments"
}

# run_tool COMMAND... -> OUT (stdout and stderr) and RC, for a command that is
# expected to fail.
run_tool() {
    # shellcheck disable=SC2034  # read by the sourcing area
    OUT=$("$@" 2>&1)
    # shellcheck disable=SC2034
    RC=$?
}

# set_created KIND NUMBER ISO -> when the fake says the object was created.
set_created() {
    local dir='issues'
    if [ "$1" = pr ]; then dir='prs'; fi
    printf '%s\n' "$3" >"$GH_STATE/$dir/$2/created"
}

# set_head KIND NUMBER REF -> the branch a fake pull request is pushed from.
set_head() {
    local dir='issues'
    if [ "$1" = pr ]; then dir='prs'; fi
    printf '%s\n' "$3" >"$GH_STATE/$dir/$2/head"
}

# have_python: whether the area can read `status`, which is the python3 half of
# the tool. An area that asks is skipped rather than failed without it.
have_python() {
    command -v "${FB_TEAM_PYTHON:-python3}" >/dev/null 2>&1
}

launches() {
    if [ -f "$FAKE_DIR/supervisor.log" ]; then
        wc -l <"$FAKE_DIR/supervisor.log" | tr -d ' '
    else
        printf '0'
    fi
}

check() { # check LABEL COMMAND...
    local label=$1 out
    shift
    CHECKS=$(( CHECKS + 1 ))
    if out=$("$@" 2>&1); then
        return 0
    fi
    printf 'FAIL %s: %s\n' "$label" "$*"
    printf '%s\n' "$out" | sed 's/^/    /'
    FAILED=$(( FAILED + 1 ))
}

assert_contains() { # assert_contains LABEL HAYSTACK NEEDLE
    CHECKS=$(( CHECKS + 1 ))
    case $2 in
        *"$3"*) return 0 ;;
    esac
    printf 'FAIL %s: output lacks %s\n' "$1" "$3"
    printf '%s\n' "$2" | sed 's/^/    /'
    FAILED=$(( FAILED + 1 ))
}

assert_absent() { # assert_absent LABEL HAYSTACK NEEDLE
    CHECKS=$(( CHECKS + 1 ))
    case $2 in
        *"$3"*)
            printf 'FAIL %s: output still carries %s\n' "$1" "$3"
            printf '%s\n' "$2" | sed 's/^/    /'
            FAILED=$(( FAILED + 1 ))
            ;;
    esac
    return 0
}

assert_eq() { # assert_eq LABEL GOT WANT
    CHECKS=$(( CHECKS + 1 ))
    [ "$2" = "$3" ] && return 0
    printf 'FAIL %s: got %q want %q\n' "$1" "$2" "$3"
    FAILED=$(( FAILED + 1 ))
}

finish() {
    if [ "$FAILED" -gt 0 ]; then
        printf 'FAIL %s: %s of %s checks failed\n' "${AREA:-suite}" "$FAILED" "$CHECKS"
        exit 1
    fi
    printf 'ok %s checks\n' "$CHECKS"
}
