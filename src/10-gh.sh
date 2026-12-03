# ---- GitHub reads and writes ----
#
# Every read here is a Go template, not JSON: the tool has no JSON parser and
# gains none (jq is not installed on a phone, and `gh --json` alone prints
# something only a parser can read). One template per shape, spelled once.
#
# A failed read is never fatal in the reconcile path: an unauthenticated or
# rate-limited gh costs a tick, not a session. The two places that must fail
# loudly are `gh_require` (nothing can be dispatched without a repository) and
# a mutation that would otherwise record a claim the tool cannot see.
TPL_NUMBERS='{{range .}}{{.number}} {{.createdAt}}{{"\n"}}{{end}}'
TPL_NAMES='{{range .}}{{.name}}{{"\n"}}{{end}}'
TPL_TITLE='{{.title}}'
TPL_BODIES='{{range .comments}}{{.body}}{{"\n<!-- fb-team:sep -->\n"}}{{end}}'

gh_require() {
    have "$GH" ||
        die "gh is required (FB_TEAM_GH names another binary)"
    repo_slug >/dev/null 2>&1 ||
        die "gh cannot read this repository: it is not a GitHub checkout, or gh is not authenticated"
}

repo_slug() {
    "$GH" repo view --json nameWithOwner --template '{{.nameWithOwner}}'
}

# numbers KIND LABEL -> one number per line, oldest first. KIND is `issue` or
# `pr`, which are different gh subcommands: `issue list` never returns a pull
# request.
#
# gh answers newest first, and a queue is oldest first, so the order is asked
# for rather than trusted: every caller reads the first line as "the next task",
# and the board's `oldest=` has to name the same object. createdAt is the
# protocol's rule (the oldest task is the one someone filed first); number is
# the tie-break, so two objects created in the same second still come out in a
# stable, lowest-first order.
numbers() {
    local kind=$1 label=$2 raw
    case $kind in
        issue)
            raw=$("$GH" issue list --label "$label" --state open --limit 100 \
                --json number,createdAt --template "$TPL_NUMBERS")
            ;;
        pr)
            raw=$("$GH" pr list --label "$label" --state open --limit 100 \
                --json number,createdAt --template "$TPL_NUMBERS")
            ;;
        *)
            die "numbers: unknown kind $kind"
            ;;
    esac
    [ -n "$raw" ] || return 0
    printf '%s\n' "$raw" | LC_ALL=C sort -k2,2 -k1,1n | awk '{ print $1 }'
}

title_of() {
    "$GH" issue view "$2" --json title --template "$TPL_TITLE"
}

# The branch a pull request is pushed from. A change round starts its worktree
# at that branch's tip, which is what makes the round a continuation instead of
# a second attempt from an old base.
pr_head() {
    "$GH" pr view "$1" --json headRefName --template '{{.headRefName}}'
}

labels_of() {
    case $1 in
        issue) "$GH" issue view "$2" --json labels --template "$TPL_NAMES" ;;
        pr) "$GH" pr view "$2" --json labels --template "$TPL_NAMES" ;;
    esac
}

# comments_of KIND NUMBER -> every comment body, separated by SEP. The
# separator is the same marker the tests' fake writes, so a lease is read the
# same way from a real issue and from the fixture.
comments_of() {
    case $1 in
        issue) "$GH" issue view "$2" --json comments --template "$TPL_BODIES" ;;
        pr) "$GH" pr view "$2" --json comments --template "$TPL_BODIES" ;;
    esac
}

comment_on() {
    case $1 in
        issue) "$GH" issue comment "$2" --body "$3" ;;
        pr) "$GH" pr comment "$2" --body "$3" ;;
    esac
}

edit_labels() {
    case $1 in
        issue) "$GH" issue edit "$2" "$3" "$4" ;;
        pr) "$GH" pr edit "$2" "$3" "$4" ;;
    esac
}

label_create() { # name colour description
    "$GH" label create "$1" --color "$2" --description "$3" --force
}

# The URL `gh issue create` prints, reduced to its last path segment. A real
# gh answers https://github.com/OWNER/REPO/issues/12; the fake answers the
# same shape, so both read the same way.
iso_url() {  # unused since init stopped creating an issue; kept for a caller

    sed -n 's#.*/##p'
}
