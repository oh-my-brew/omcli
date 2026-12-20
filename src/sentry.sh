omcli_sentry_init() {
  # Initialization is intentionally lazy and side-effect free: without a DSN,
  # omcli never opens a socket or emits telemetry.
  OMCLI_SENTRY_ENVIRONMENT="${SENTRY_ENVIRONMENT:-production}"
  OMCLI_SENTRY_RELEASE="${SENTRY_RELEASE:-omcli@${OMCLI_VERSION:-unknown}}"
  export OMCLI_SENTRY_ENVIRONMENT OMCLI_SENTRY_RELEASE
}

omcli_sentry_json_escape() {
  # Error messages are treated as data. Keep the encoder dependency-free and
  # emit one JSON string value even when a message contains newlines or tabs.
  printf '%s' "${1:-}" | /usr/bin/awk '
    BEGIN { ORS = "" }
    {
      if (NR > 1) printf "\\n"
      gsub(/\\/, "\\\\")
      gsub(/"/, "\\\"")
      gsub(/\r/, "\\r")
      gsub(/\t/, "\\t")
      printf "%s", $0
    }
  '
}

omcli_sentry_redact() {
  # Never include the user's home path or common credential-shaped values in
  # an event. The DSN itself is only used to derive the transport URL and is
  # never placed in the event payload.
  omcli_sentry_redacted="${1:-}"
  if [ -n "${HOME:-}" ]; then
    omcli_sentry_redacted="$({
      printf '%s' "$omcli_sentry_redacted"
    } | /usr/bin/awk -v home="$HOME" '
      BEGIN { ORS = "" }
      {
        line = $0
        while ((at = index(line, home)) > 0) {
          printf "%s~", substr(line, 1, at - 1)
          line = substr(line, at + length(home))
        }
        printf "%s", line
      }
    ')"
  fi
  omcli_sentry_redacted="$(printf '%s' "$omcli_sentry_redacted" | /usr/bin/sed -E \
    's/((token|password|passwd|secret|authorization|api[_-]?key|dsn)[=:])[^[:space:]]+/\1[REDACTED]/Ig')"
  printf '%s' "$omcli_sentry_redacted"
}

omcli_sentry_sampled() {
  omcli_sentry_rate="${OMCLI_SENTRY_SAMPLE_RATE:-1.0}"
  /usr/bin/awk -v rate="$omcli_sentry_rate" 'BEGIN {
    if (rate !~ /^[0-9]+(\.[0-9]+)?$/ || rate < 0 || rate > 1) exit 1
    if (rate >= 1) exit 0
    if (rate <= 0) exit 1
    srand()
    exit (rand() < rate ? 0 : 1)
  }'
}

omcli_sentry_should_capture() {
  [ "${OMCLI_SENTRY_DISABLED:-0}" != 1 ] || return 1
  [ -n "${SENTRY_DSN:-}" ] || return 1
  omcli_sentry_sampled || return 1

  # Argument/usage failures are expected user feedback, not actionable
  # production errors. Set OMCLI_SENTRY_CAPTURE_USER_ERRORS=1 to intentionally
  # include one when diagnosing a CLI invocation.
  if [ "${OMCLI_SENTRY_CAPTURE_USER_ERRORS:-0}" != 1 ]; then
    case "${1:-}" in
      unknown\ *|*"does not accept arguments"|*"accepts at most"|\
      *"unknown option"*|*"unknown command"*|*"invalid "*|*"usage"*)
        return 1
        ;;
    esac
  fi
  return 0
}

omcli_sentry_dsn_endpoint() {
  omcli_sentry_dsn="${SENTRY_DSN:-}"
  case "$omcli_sentry_dsn" in
    http://*|https://*) ;;
    *) return 1 ;;
  esac
  omcli_sentry_scheme="${omcli_sentry_dsn%%://*}"
  omcli_sentry_dsn_rest="${omcli_sentry_dsn#*://}"
  omcli_sentry_public_key="${omcli_sentry_dsn_rest%%@*}"
  [ "$omcli_sentry_public_key" != "$omcli_sentry_dsn_rest" ] || return 1
  omcli_sentry_host_path="${omcli_sentry_dsn_rest#*@}"
  omcli_sentry_host="${omcli_sentry_host_path%%/*}"
  omcli_sentry_project="${omcli_sentry_host_path#*/}"
  omcli_sentry_project="${omcli_sentry_project%%/*}"
  [ -n "$omcli_sentry_host" ] || return 1
  [ -n "$omcli_sentry_project" ] || return 1
  printf '%s://%s/api/%s/envelope/?sentry_version=7&sentry_key=%s&sentry_client=omcli%%2F%s\n' \
    "$omcli_sentry_scheme" "$omcli_sentry_host" "$omcli_sentry_project" \
    "$omcli_sentry_public_key" "${OMCLI_VERSION:-unknown}"
}

omcli_sentry_event_id() {
  if [ -x /usr/bin/uuidgen ]; then
    /usr/bin/uuidgen | /usr/bin/tr -d '-\n' | /usr/bin/tr '[:upper:]' '[:lower:]'
  else
    printf '%s-%s-%s' "$(/bin/date +%s)" "$$" "${RANDOM:-0}" | /usr/bin/shasum | /usr/bin/awk '{print substr($1, 1, 32)}'
  fi
}

omcli_sentry_send() {
  /usr/bin/curl -fsS --max-time "${OMCLI_SENTRY_TIMEOUT_SECONDS:-2}" \
    -H 'Content-Type: application/x-sentry-envelope' \
    --data-binary "$2" "$1" >/dev/null 2>&1 || return 1
}

omcli_sentry_capture_failure() {
  omcli_sentry_message="${2:-}"
  omcli_sentry_should_capture "$omcli_sentry_message" || return 0
  omcli_sentry_endpoint="$(omcli_sentry_dsn_endpoint 2>/dev/null || true)"
  [ -n "$omcli_sentry_endpoint" ] || return 0

  omcli_sentry_event="$(omcli_sentry_event_id)"
  [ "${#omcli_sentry_event}" -eq 32 ] || return 0
  omcli_sentry_command="$(omcli_sentry_redact "${1:-unknown}")"
  omcli_sentry_message="$(omcli_sentry_redact "$omcli_sentry_message")"
  omcli_sentry_environment="$(omcli_sentry_redact "${OMCLI_SENTRY_ENVIRONMENT:-${SENTRY_ENVIRONMENT:-production}}")"
  omcli_sentry_release="$(omcli_sentry_redact "${OMCLI_SENTRY_RELEASE:-${SENTRY_RELEASE:-omcli@${OMCLI_VERSION:-unknown}}}")"
  omcli_sentry_timestamp="$(/bin/date +%s)"
  omcli_sentry_payload="$(cat <<EOF
{"event_id":"$omcli_sentry_event","timestamp":$omcli_sentry_timestamp,"platform":"other","level":"error","logger":"omcli","release":"$(omcli_sentry_json_escape "$omcli_sentry_release")","environment":"$(omcli_sentry_json_escape "$omcli_sentry_environment")","message":{"formatted":"$(omcli_sentry_json_escape "$omcli_sentry_message")"},"exception":{"values":[{"type":"omcli.Error","value":"$(omcli_sentry_json_escape "$omcli_sentry_message")","mechanism":{"type":"omcli","handled":true}}]},"tags":{"command":"$(omcli_sentry_json_escape "$omcli_sentry_command")","exit_code":"$(omcli_sentry_json_escape "${3:-1}")"},"contexts":{"runtime":{"name":"macOS shell CLI","version":"$(omcli_sentry_json_escape "${OMCLI_VERSION:-unknown}")"}}}
EOF
)"
  omcli_sentry_payload_length="$(printf '%s' "$omcli_sentry_payload" | LC_ALL=C /usr/bin/wc -c | /usr/bin/tr -d ' ')"
  omcli_sentry_envelope="$(printf '{"event_id":"%s","dsn":"%s","sent_at":"%s"}\n{"type":"event","length":%s}\n%s' \
    "$omcli_sentry_event" "$(omcli_sentry_json_escape "${SENTRY_DSN:-}")" \
    "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" "$omcli_sentry_payload_length" "$omcli_sentry_payload")"
  OMCLI_SENTRY_LAST_EVENT_ID="$omcli_sentry_event"
  export OMCLI_SENTRY_LAST_EVENT_ID
  omcli_sentry_send "$omcli_sentry_endpoint" "$omcli_sentry_envelope" || :
}
