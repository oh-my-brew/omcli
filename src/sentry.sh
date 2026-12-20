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
  # Never include file paths, user input, or common credential-shaped values in
  # an event. The DSN is only used to derive the transport URL.
  omcli_sentry_redacted="${1:-}"
  if [ -n "${HOME:-}" ]; then
    omcli_sentry_redacted="$({
      printf '%s' "$omcli_sentry_redacted"
    } | /usr/bin/awk -v home="$HOME" '
      BEGIN { ORS = "" }
      {
        line = $0
        while ((at = index(line, home)) > 0) {
          printf "%s[REDACTED]", substr(line, 1, at - 1)
          line = substr(line, at + length(home))
        }
        printf "%s", line
      }
    ')"
  fi
  omcli_sentry_redacted="$(printf '%s' "$omcli_sentry_redacted" | /usr/bin/sed -E \
    -e 's#https?://[^[:space:]]+#[REDACTED_URL]#Ig' \
    -e 's#(^|[[:space:]?&])(token|password|passwd|secret|authorization|api[_-]?key|dsn|path)[[:space:]]*[:=][^[:space:]]+#\1\2=[REDACTED]#Ig' \
    -e 's#(^|[[:space:]])(--?(token|password|passwd|secret|authorization|api[_-]?key|dsn))[[:space:]]+[^[:space:]]+#\1\2 [REDACTED]#Ig' \
    -e 's#(^|[[:space:](=?&])/([^[:space:]])+#\1[REDACTED_PATH]#g')"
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

omcli_sentry_expected_user_error() {
  case "${1:-}" in
    help*|unknown\ *|*"does not accept arguments"|*"accepts at most"*|\
    *"expects "*|*"unknown option"*|*"unknown command"*|*"invalid "*|\
    *"must be a positive integer"|*"scan target is not a directory"*|\
    *"scan target is not readable"*|*"not a snapshot file or directory"*|\
    *"snapshot is not a file"*|*"no managed ncdu snapshots found")
      return 0
      ;;
  esac
  return 1
}

omcli_sentry_should_capture() {
  [ "${OMCLI_SENTRY_DISABLED:-0}" != 1 ] || return 1
  [ -n "${SENTRY_DSN:-}" ] || return 1
  omcli_sentry_sampled || return 1

  # Argument/usage failures are expected user feedback, not actionable
  # production errors. Set OMCLI_SENTRY_CAPTURE_USER_ERRORS=1 to intentionally
  # include one when diagnosing a CLI invocation.
  if [ "${OMCLI_SENTRY_CAPTURE_USER_ERRORS:-0}" != 1 ] &&
     omcli_sentry_expected_user_error "${2:-}"; then
    return 1
  fi

  # Some commands use a non-zero status for a normal, read-only result. Keep
  # those expected outcomes out of the error stream unless explicitly forced.
  case "${1:-}" in
    lockscreen\ status|lockscreen\ help|ncdu\ help|sidecar\ help|iphone\ help|codex\ help|update\ help)
      return 1
      ;;
  esac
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
  omcli_sentry_path="${omcli_sentry_host_path#*/}"
  case "$omcli_sentry_path" in
    */*)
      omcli_sentry_prefix="${omcli_sentry_path%/*}"
      omcli_sentry_project="${omcli_sentry_path##*/}"
      omcli_sentry_api_path="/$omcli_sentry_prefix/api/$omcli_sentry_project/envelope/"
      ;;
    *)
      omcli_sentry_project="$omcli_sentry_path"
      omcli_sentry_api_path="/api/$omcli_sentry_project/envelope/"
      ;;
  esac
  [ -n "$omcli_sentry_host" ] || return 1
  [ -n "$omcli_sentry_project" ] || return 1
  printf '%s://%s%s?sentry_version=7&sentry_key=%s&sentry_client=omcli%%2F%s\n' \
    "$omcli_sentry_scheme" "$omcli_sentry_host" "$omcli_sentry_api_path" \
    "$omcli_sentry_public_key" "${OMCLI_VERSION:-unknown}"
}

omcli_sentry_event_id() {
  if [ -x /usr/bin/uuidgen ]; then
    /usr/bin/uuidgen | /usr/bin/awk '{ gsub(/-/, ""); print tolower($0) }'
  elif [ -r /dev/urandom ] && [ -x /usr/bin/od ]; then
    /usr/bin/od -An -N16 -tx1 /dev/urandom | /usr/bin/tr -d ' \n' | /usr/bin/cut -c 1-32
  else
    printf '%s-%s-%s' "$(/bin/date +%s)" "$$" "${RANDOM:-0}" |
      /usr/bin/shasum | /usr/bin/awk '{print substr($1, 1, 32)}'
  fi
}

omcli_sentry_send() {
  /usr/bin/curl -fsS --max-time "${OMCLI_SENTRY_TIMEOUT_SECONDS:-2}" \
    -H 'Content-Type: application/x-sentry-envelope' \
    --data-binary "$2" "$1" >/dev/null 2>&1 || return 1
}

omcli_sentry_capture_failure() {
  OMCLI_SENTRY_LAST_EVENT_ID=''
  OMCLI_SENTRY_SEND_STATUS=''
  export OMCLI_SENTRY_LAST_EVENT_ID
  export OMCLI_SENTRY_SEND_STATUS
  omcli_sentry_message="${2:-}"
  omcli_sentry_should_capture "${1:-unknown}" "$omcli_sentry_message" || return 0
  omcli_sentry_endpoint="$(omcli_sentry_dsn_endpoint 2>/dev/null || true)"
  [ -n "$omcli_sentry_endpoint" ] || return 0

  omcli_sentry_event="$(omcli_sentry_event_id)"
  [ "${#omcli_sentry_event}" -eq 32 ] || return 0
  omcli_sentry_command="$(omcli_sentry_redact "${1:-unknown}")"
  omcli_sentry_message="$(omcli_sentry_redact "$omcli_sentry_message")"
  omcli_sentry_environment="$(omcli_sentry_redact "${OMCLI_SENTRY_ENVIRONMENT:-${SENTRY_ENVIRONMENT:-production}}")"
  omcli_sentry_release="$(omcli_sentry_redact "${OMCLI_SENTRY_RELEASE:-${SENTRY_RELEASE:-omcli@${OMCLI_VERSION:-unknown}}}")"
  omcli_sentry_fingerprint="$(omcli_sentry_redact "${1:-unknown}")|$(omcli_sentry_redact "$omcli_sentry_message")"
  omcli_sentry_handled="${4:-true}"
  omcli_sentry_timestamp="$(/bin/date +%s)"
  omcli_sentry_payload="$(cat <<EOF
{"event_id":"$omcli_sentry_event","timestamp":$omcli_sentry_timestamp,"platform":"other","level":"error","logger":"omcli","release":"$(omcli_sentry_json_escape "$omcli_sentry_release")","environment":"$(omcli_sentry_json_escape "$omcli_sentry_environment")","message":{"formatted":"$(omcli_sentry_json_escape "$omcli_sentry_message")"},"exception":{"values":[{"type":"omcli.Error","value":"$(omcli_sentry_json_escape "$omcli_sentry_message")","mechanism":{"type":"omcli","handled":$omcli_sentry_handled}}]},"fingerprint":["omcli","$(omcli_sentry_json_escape "$omcli_sentry_fingerprint")"],"tags":{"command":"$(omcli_sentry_json_escape "$omcli_sentry_command")","exit_code":"$(omcli_sentry_json_escape "${3:-1}")"},"contexts":{"runtime":{"name":"macOS shell CLI","version":"$(omcli_sentry_json_escape "${OMCLI_VERSION:-unknown}")"}}}
EOF
)"
  omcli_sentry_payload_length="$(printf '%s' "$omcli_sentry_payload" | LC_ALL=C /usr/bin/wc -c | /usr/bin/tr -d ' ')"
  omcli_sentry_envelope="$(printf '{"event_id":"%s","sent_at":"%s"}\n{"type":"event","length":%s}\n%s' \
    "$omcli_sentry_event" \
    "$(/bin/date -u +%Y-%m-%dT%H:%M:%SZ)" "$omcli_sentry_payload_length" "$omcli_sentry_payload")"
  OMCLI_SENTRY_LAST_EVENT_ID="$omcli_sentry_event"
  export OMCLI_SENTRY_LAST_EVENT_ID
  if omcli_sentry_send "$omcli_sentry_endpoint" "$omcli_sentry_envelope"; then
    OMCLI_SENTRY_SEND_STATUS=success
  else
    OMCLI_SENTRY_SEND_STATUS=failure
  fi
  export OMCLI_SENTRY_SEND_STATUS
}
