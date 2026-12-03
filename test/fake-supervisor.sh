#!/usr/bin/env bash
# A fake `spawn-freebuff-agent`: it records the argv of every launch and can be
# told to refuse one, which is how the tick's release path is tested without a
# vendor account.
set -uo pipefail

log=${FAKE_DIR:?FAKE_DIR must name the fake state directory}/supervisor.log

# `status` is how the tick asks whether a session is still running: the names in
# $FAKE_DIR/live-sessions are the live ones. It is not a launch, so it stays out
# of the log the launch assertions count.
if [ "${1:-}" = status ]; then
    [ -f "$FAKE_DIR/live-sessions" ] && cat "$FAKE_DIR/live-sessions"
    exit 0
fi

printf '%s\n' "$*" >>"$log"

if [ -n "${FAKE_SUPERVISOR_REFUSE:-}" ]; then
    printf 'launch=no reason=%s\n' "$FAKE_SUPERVISOR_REFUSE"
    # The sentence a person would read. It is on a second line on purpose: the
    # tick's report has to quote the supervisor, not repeat its own guess.
    printf 'refusing to launch: %s\n' "$FAKE_SUPERVISOR_REFUSE" >&2
    exit 2
fi

issue=''
while [ $# -gt 0 ]; do
    case $1 in
        --issue) issue=${2:-}; shift 2 ;;
        *) shift ;;
    esac
done
printf 'launch=ok issue=%s sent=yes ready=yes\n' "${issue:--}"
exit 0
