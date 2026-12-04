# ---- the loop ----
#
# `run` is a tick on a timer. It is the whole "endless" claim of the tool: no
# daemon, no queue file, no database. Everything a tick needs is on GitHub, so
# killing the loop loses at most one interval and the lease of whatever was in
# flight.
#
# Two pauses exist and they mean different things. `.team/PAUSED` stops
# dispatching on this machine at once. A launch refusal (the vendor's strike,
# the launch gap, the hours budget) is not a decision to stop: the loop backs
# off for --backoff seconds, because retrying inside the vendor's window is
# what turns a refusal into a strike.

cmd_run() {
    local interval=$INTERVAL max_ticks='' backoff=$BACKOFF tick_args=() ticks=0 rc=0

    while [ $# -gt 0 ]; do
        case $1 in
            --interval)
                interval=$(opt_value "$@")
                shift 2
                ;;
            --max-ticks)
                max_ticks=$(opt_value "$@")
                shift 2
                ;;
            --backoff)
                backoff=$(opt_value "$@")
                shift 2
                ;;
            --)
                shift
                tick_args=("$@")
                break
                ;;
            -h|--help)
                usage_for run
                exit 0
                ;;
            *)
                # Anything else belongs to `tick`: --dry-run, --no-plan,
                # --max-parallel, --lease-minutes.
                tick_args+=("$1")
                shift
                ;;
        esac
    done
    is_num "$interval" || die "--interval needs a number, not $interval"
    is_num "$backoff" || die "--backoff needs a number, not $backoff"
    if [ -n "$max_ticks" ]; then
        is_num "$max_ticks" || die "--max-ticks needs a number, not $max_ticks"
    fi
    # The tick writes the report, and the report names the window a refusal
    # waits for: the flag has to reach it.
    BACKOFF=$backoff

    # A bare `exit` from the trap runs no other command, so the loop's last
    # line is not repeated on the way out.
    trap 'say "run=stopped reason=signal ticks=$ticks"; exit 0' INT TERM
    while :; do
        rc=0
        cmd_tick "${tick_args[@]}" || rc=$?
        ticks=$(( ticks + 1 ))
        if [ "$rc" -eq 3 ]; then
            # A vendor policy refusal rejected the brief's shape, not the task,
            # and every role's next brief has that shape: another interval
            # would only re-send a sentence the vendor has already read (#40).
            say "run=stopped reason=vendor-policy ticks=$ticks"
            exit 3
        fi
        if [ -n "$max_ticks" ] && [ "$ticks" -ge "$max_ticks" ]; then
            break
        fi
        if [ "$rc" -eq 2 ]; then
            note "run=backoff seconds=$backoff reason=dispatch-refused"
            sleep "$backoff"
        else
            sleep "$interval"
        fi
    done
    say "run=done ticks=$ticks"
}
