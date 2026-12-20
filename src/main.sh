omcli_main() {
  omcli_command="${1:-help}"
  if [ "$#" -gt 0 ]; then shift; fi
  case "$omcli_command" in
    help|-h|--help)
      [ "$#" -eq 0 ] || omcli_fail "help does not accept arguments" || return
      omcli_usage
      ;;
    version|-v|--version)
      [ "$#" -eq 0 ] || omcli_fail "version does not accept arguments" || return
      printf 'omcli %s\n' "$OMCLI_VERSION"
      ;;
    lockscreen) omcli_lockscreen "$@" ;;
    ncdu) omcli_ncdu "$@" ;;
    sidecar) omcli_sidecar "$@" ;;
    iphone) omcli_iphone "$@" ;;
    codex) omcli_codex "$@" ;;
    update) omcli_update "$@" ;;
    *) omcli_usage >&2; omcli_fail "unknown command: $omcli_command" ;;
  esac
}

if [ "${OMCLI_SOURCE_ONLY:-0}" != "1" ]; then
  omcli_sentry_init
  omcli_maybe_delegate "$@"
  omcli_invoked_command="${1:-help}"
  omcli_main "$@"
  omcli_status=$?
  if [ "$omcli_status" -ne 0 ]; then
    omcli_sentry_handled=true
    [ -n "${OMCLI_LAST_ERROR:-}" ] || omcli_sentry_handled=false
    case "$omcli_invoked_command" in
      lockscreen|ncdu|sidecar|iphone|codex|update|help|version)
        omcli_sentry_failure_command="$omcli_invoked_command"
        case "$omcli_invoked_command:${2:-}" in
          lockscreen:status|lockscreen:help|ncdu:help|sidecar:help|iphone:help|codex:help|update:help)
            omcli_sentry_failure_command="$omcli_invoked_command ${2:-}"
            ;;
        esac
        ;;
      *)
        omcli_sentry_failure_command=unknown
        ;;
    esac
    omcli_sentry_capture_failure "$omcli_sentry_failure_command" \
      "${OMCLI_LAST_ERROR:-command failed with exit status $omcli_status}" \
      "$omcli_status" "$omcli_sentry_handled"
  fi
  exit "$omcli_status"
fi
