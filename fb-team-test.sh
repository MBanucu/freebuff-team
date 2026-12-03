#!/usr/bin/env bash
# Run the suite. Each area is its own process with its own temp repository, so
# an area cannot pass on another's leftovers.
#
#   ./fb-team-test.sh            every area, after the build check
#   ./fb-team-test.sh brief      the named areas only
set -uo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1

bash "$here/build.sh" --check || exit 1

areas=("$@")
if [ ${#areas[@]} -eq 0 ]; then
    areas=(brief tick guards board)
fi

failed=0
for area in "${areas[@]}"; do
    [ -f "$here/test/$area.sh" ] || {
        printf 'runner: no such area: %s\n' "$area" >&2
        exit 2
    }
    printf 'area=%s\n' "$area" >&2
    bash "$here/test/$area.sh" || failed=1
done
exit "$failed"
