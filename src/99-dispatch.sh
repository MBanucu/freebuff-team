# ---- the dispatch ----
#
# `main` is the whole command table; `usage` and `usage_for` live in
# src/70-help.sh. An unknown command is a usage error (2), not a crash, because
# this tool is meant to be wired into cron and a wrapper script.
main() {
    [ $# -gt 0 ] || {
        usage >&2
        return 2
    }
    local cmd=$1
    shift
    case $cmd in
        init) cmd_init "$@" ;;
        tick) cmd_tick "$@" ;;
        run) cmd_run "$@" ;;
        brief) cmd_brief "$@" ;;
        status) cmd_status "$@" ;;
        board) cmd_board "$@" ;;
        pause) cmd_pause "$@" ;;
        resume) cmd_resume "$@" ;;
        ask) cmd_ask "$@" ;;
        send) cmd_send "$@" ;;
        help|-h|--help)
            if [ $# -eq 0 ]; then
                usage
            else
                usage_for "$1"
            fi
            ;;
        *)
            printf '%s: unknown command: %s (try %s help)\n' "$PROG" "$cmd" "$PROG" >&2
            return 2
            ;;
    esac
}

main "$@"
