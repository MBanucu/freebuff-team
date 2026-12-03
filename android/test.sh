#!/usr/bin/env bash
# The phone board's rules, without Android and without an SDK.
#
#   ./android/test.sh
#
# The app's reading logic (Json.java, Board.java) imports nothing from Android,
# so a JDK can compile and run it anywhere. That is what CI runs: it has no
# Android SDK, and `android/build.sh` needs one. A machine with neither is
# skipped rather than failed, the way the `board` area skips without python3.
set -uo pipefail

here=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1

for tool in javac java; do
    command -v "$tool" >/dev/null 2>&1 || {
        printf 'skip board: no %s (0 checks)\n' "$tool"
        exit 0
    }
done

out=$(mktemp -d "${TMPDIR:-/tmp}/fb-team-board.XXXXXX") || exit 1
trap 'rm -rf "$out"' EXIT

javac -d "$out" \
    "$here/src/org/freebuff/board/Json.java" \
    "$here/src/org/freebuff/board/Board.java" \
    "$here/test/org/freebuff/board/BoardTest.java" || exit 1

exec java -cp "$out" org.freebuff.board.BoardTest
