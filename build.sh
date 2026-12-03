#!/usr/bin/env bash
# Build the shipped artifact from src/.
#
# `fb-team` is one file on purpose: install says copy it and `chmod +x`, and a
# checkout has nothing to build. Editing one growing file is what src/ is for:
# this script concatenates the parts, in the order listed below, into that one
# shipped file byte for byte.
#
#   ./build.sh              rewrite the artifact
#   ./build.sh --check      fail when the artifact is not what src/ builds
#   ./build.sh --out FILE   write the build elsewhere (review, tests)
#
# The parts are listed, not globbed: a new part has to be added here, and a
# missing one fails the build instead of being silently skipped.
set -euo pipefail

PARTS=(
    00-head.sh
    10-gh.sh
    20-brief.sh
    30-tick.sh
    40-run.sh
    50-commands.sh
    70-help.sh
    99-dispatch.sh
)

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
artifact="$here/fb-team"

die() {
    printf 'build.sh: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'USAGE'
Build the one shipped file from src/.

  ./build.sh              rewrite fb-team
  ./build.sh --check      compare it with src/ and fail on a difference
  ./build.sh --out FILE   write the build to FILE instead
USAGE
}

mode=build
out=$artifact
while [ $# -gt 0 ]; do
    case "$1" in
        --check) mode=check; shift ;;
        --out)
            out=${2:-}
            [ -n "$out" ] || die '--out needs a file'
            shift 2
            ;;
        -h|--help) usage; exit 0 ;;
        *) die "unsupported argument: $1" ;;
    esac
done

tmp=$(mktemp) || die 'mktemp failed'
trap 'rm -f "$tmp"' EXIT

for part in "${PARTS[@]}"; do
    [ -f "$here/src/$part" ] || die "missing part: src/$part (add it to PARTS in this file)"
    cat "$here/src/$part" >>"$tmp"
done

# The artifact has to stay runnable, and the shebang is its first byte: a build
# that reordered a part ahead of it would ship a file that cannot run.
[ "$(head -n 1 "$tmp")" = '#!/usr/bin/env bash' ] ||
    die 'the first part must start with the shebang'
bash -n "$tmp" || die 'the concatenated parts do not parse'

if [ "$mode" = check ]; then
    if cmp -s "$tmp" "$artifact"; then
        printf 'build=ok artifact=%s parts=%s\n' "$(basename "$artifact")" "${#PARTS[@]}"
        exit 0
    fi
    printf 'build=stale artifact=%s\n' "$(basename "$artifact")" >&2
    diff -u "$artifact" "$tmp" | head -40 >&2 || true
    printf 'run ./build.sh and commit the result\n' >&2
    exit 1
fi

cat "$tmp" >"$out"
chmod +x "$out"
printf 'build=ok out=%s parts=%s\n' "$out" "${#PARTS[@]}"
