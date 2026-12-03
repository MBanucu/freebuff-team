#!/usr/bin/env bash
# A fake `spawn-freebuff-agent`: it records the argv of every launch and can be
# told to refuse one, which is how the tick's release path is tested without a
# vendor account.
#
# It can also behave like the vendor's own duplicate guard (`FAKE_SUPERVISOR_DEDUP=1`):
# a brief whose text was already sent is refused as scripted or automated use,
# which is exactly the refusal a retry must not be blocked by.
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

issue=''
brief=''
while [ $# -gt 0 ]; do
    case $1 in
        --issue) issue=${2:-}; shift 2 ;;
        --task-file) brief=${2:-}; shift 2 ;;
        *) shift ;;
    esac
done

# The duplicate guard. Every brief sent is checked against the texts already
# sent, and only a repeat is refused; $FAKE_DIR/brief-sums is that record, so a
# test can read the hashes back and assert a retry rendered a different one.
if [ -n "$brief" ] && [ -f "$brief" ]; then
    sum=$(cksum <"$brief" | awk '{ print $1 }')
    seen=0
    if [ -f "$FAKE_DIR/brief-sums" ]; then
        seen=$(grep -c -x -- "$sum" "$FAKE_DIR/brief-sums" || true)
    fi
    printf '%s\n' "$sum" >>"$FAKE_DIR/brief-sums"
    if [ "${FAKE_SUPERVISOR_DEDUP:-}" = 1 ] && [ "${seen:-0}" -gt 0 ]; then
        printf 'launch=no reason=refusing a brief Freebuff already refused: rejected as scripted or automated use\n'
        printf 'refusing to launch: this brief was already sent\n' >&2
        exit 2
    fi
fi

# `FAKE_SUPERVISOR_REFUSE_ONCE=strike` refuses the first launch only, which is
# how a retry inside one loop process is staged: the first tick is delayed by
# the vendor, the second dispatches the same task from the same pid.
if [ -n "${FAKE_SUPERVISOR_REFUSE_ONCE:-}" ] && [ ! -f "$FAKE_DIR/refused-once" ]; then
    : >"$FAKE_DIR/refused-once"
    printf 'launch=no reason=%s\n' "$FAKE_SUPERVISOR_REFUSE_ONCE"
    printf 'refusing to launch: %s\n' "$FAKE_SUPERVISOR_REFUSE_ONCE" >&2
    exit 2
fi

if [ -n "${FAKE_SUPERVISOR_REFUSE:-}" ]; then
    printf 'launch=no reason=%s\n' "$FAKE_SUPERVISOR_REFUSE"
    # The sentence a person would read. It is on a second line on purpose: the
    # tick's report has to quote the supervisor, not repeat its own guess.
    printf 'refusing to launch: %s\n' "$FAKE_SUPERVISOR_REFUSE" >&2
    exit 2
fi

printf 'launch=ok issue=%s sent=yes ready=yes\n' "${issue:--}"
exit 0
