#!/usr/bin/env bash
# A fake `gh` for the suite: one directory per issue and pull request, labels
# as lines, comments as bodies separated by a marker.
#
# It answers exactly the shapes fb-team uses, including the Go templates, and
# it keeps a log of every invocation so a test can assert what the tool asked
# for rather than only what it printed. GH_STATE names the state directory.
set -uo pipefail

state=${GH_STATE:?GH_STATE must name the fake state directory}
printf '%s\n' "$*" >>"$state/gh.log"

die() {
    printf 'fake-gh: %s\n' "$*" >&2
    exit 1
}

obj_dir() { # kind n
    case $1 in
        issue) printf '%s/issues/%s' "$state" "$2" ;;
        pr) printf '%s/prs/%s' "$state" "$2" ;;
        *) die "unknown kind $1" ;;
    esac
}

[ $# -gt 0 ] || die 'no arguments'
cmd=$1
shift

case $cmd in
    repo)
        sub=${1:-}
        shift || true
        [ "$sub" = view ] || die "repo $sub"
        template=no
        while [ $# -gt 0 ]; do
            case $1 in
                --template) template=yes; shift 2 ;;
                --json) shift 2 ;;
                *) shift ;;
            esac
        done
        if [ "$template" = yes ]; then
            cat "$state/repo"
        elif [ -f "$state/json/repo.json" ]; then
            cat "$state/json/repo.json"
        else
            printf '{"nameWithOwner": "%s"}\n' "$(cat "$state/repo")"
        fi
        ;;
    label)
        sub=${1:-}
        shift || true
        case $sub in
            create)
                name=${1:-}
                [ -n "$name" ] || die 'label create needs a name'
                grep -qxF -- "$name" "$state/labels" ||
                    printf '%s\n' "$name" >>"$state/labels"
                ;;
            list) cat "$state/labels" ;;
            *) die "label $sub" ;;
        esac
        ;;
    issue|pr)
        sub=${1:-}
        shift || true
        dir=$state/issues
        [ "$cmd" = pr ] && dir=$state/prs
        case $sub in
            list)
                label=''
                template=no
                json=no
                while [ $# -gt 0 ]; do
                    case $1 in
                        --label) label=${2:-}; shift 2 ;;
                        --template) template=yes; shift 2 ;;
                        --json) json=yes; shift 2 ;;
                        --state|--limit) shift 2 ;;
                        *) shift ;;
                    esac
                done
                if [ "$template" = yes ]; then
                    # `number createdAt`, newest first, which is what real gh
                    # answers: a test that asserts a dispatch order has to see
                    # the newest task on the first line the fake prints.
                    for d in "$dir"/*; do
                        [ -d "$d" ] || continue
                        [ "$(cat "$d/state")" = open ] || continue
                        if [ -n "$label" ]; then
                            grep -qxF -- "$label" "$d/labels" || continue
                        fi
                        printf '%s %s\n' "$(basename "$d")" \
                            "$(cat "$d/created" 2>/dev/null || printf '1970-01-01T00:00:00Z')"
                    done | LC_ALL=C sort -k2,2r -k1,1nr
                elif [ "$json" = yes ]; then
                    key=issue-list
                    [ "$cmd" = pr ] && key=pr-list
                    if [ -f "$state/json/$key.json" ]; then
                        cat "$state/json/$key.json"
                    else
                        printf '[]\n'
                    fi
                else
                    die "list without a template or --json"
                fi
                ;;
            view)
                n=${1:-}
                shift || true
                d=$(obj_dir "$cmd" "$n")
                [ -d "$d" ] || die "no $cmd $n"
                field=''
                template=no
                while [ $# -gt 0 ]; do
                    case $1 in
                        --json) field=${2:-}; shift 2 ;;
                        --template) template=yes; shift 2 ;;
                        *) shift ;;
                    esac
                done
                if [ "$template" = no ]; then
                    case $field in
                        comments)
                            python3 - "$d/comments" <<'PY'
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
body = path.read_text() if path.exists() else ""
bodies = [part for part in body.split("<!-- fb-team:sep -->") if part.strip()]
print(json.dumps({"comments": [{"body": item.strip()} for item in bodies]}))
PY
                            ;;
                        *) printf '{}\n' ;;
                    esac
                    exit 0
                fi
                case $field in
                    title) cat "$d/title" ;;
                    labels) cat "$d/labels" ;;
                    headRefName) cat "$d/head" 2>/dev/null || printf 'fb/head\n' ;;
                    comments) [ -f "$d/comments" ] && cat "$d/comments" ;;
                    *) die "view $field" ;;
                esac
                ;;
            comment)
                n=${1:-}
                shift || true
                body=''
                while [ $# -gt 0 ]; do
                    case $1 in
                        --body) body=${2:-}; shift 2 ;;
                        *) shift ;;
                    esac
                done
                d=$(obj_dir "$cmd" "$n")
                [ -d "$d" ] || die "no $cmd $n"
                printf '%s\n<!-- fb-team:sep -->\n' "$body" >>"$d/comments"
                ;;
            edit)
                n=${1:-}
                shift || true
                d=$(obj_dir "$cmd" "$n")
                [ -d "$d" ] || die "no $cmd $n"
                while [ $# -gt 0 ]; do
                    case $1 in
                        --add-label)
                            grep -qxF -- "$2" "$d/labels" ||
                                printf '%s\n' "$2" >>"$d/labels"
                            shift 2
                            ;;
                        --remove-label)
                            grep -vxF -- "$2" "$d/labels" >"$d/labels.tmp" || true
                            mv "$d/labels.tmp" "$d/labels"
                            shift 2
                            ;;
                        *) shift ;;
                    esac
                done
                ;;
            create)
                [ "$cmd" = issue ] || die 'only issues are created here'
                title=''
                labels=()
                while [ $# -gt 0 ]; do
                    case $1 in
                        --title) title=${2:-}; shift 2 ;;
                        --body) shift 2 ;;
                        --label) labels+=("${2:-}"); shift 2 ;;
                        *) shift ;;
                    esac
                done
                n=$(cat "$state/next")
                printf '%s\n' $(( n + 1 )) >"$state/next"
                d=$(obj_dir issue "$n")
                mkdir -p "$d"
                printf '%s\n' "$title" >"$d/title"
                printf 'open\n' >"$d/state"
                date -u +%Y-%m-%dT%H:%M:%SZ >"$d/created"
                : >"$d/labels"
                : >"$d/comments"
                for label in "${labels[@]}"; do
                    printf '%s\n' "$label" >>"$d/labels"
                done
                printf 'https://github.com/%s/issues/%s\n' "$(cat "$state/repo")" "$n"
                ;;
            *)
                die "$cmd $sub"
                ;;
        esac
        ;;
    *)
        die "unknown command $cmd"
        ;;
esac
