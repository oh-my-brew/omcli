#!/bin/sh

set -eu

if [ -z "${SENTRY_DSN:-}" ]; then
  echo "SENTRY_DSN is required" >&2
  exit 2
fi

if [ -n "${SENTRY_ENVIRONMENT:-}" ] && [ "$SENTRY_ENVIRONMENT" != sentry-smoke ]; then
  echo "SENTRY_ENVIRONMENT must be sentry-smoke for this check" >&2
  exit 2
fi

repository_dir="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
version="$(tr -d '\n' < "$repository_dir/VERSION")"
temporary_directory="$(mktemp -d "${TMPDIR:-/tmp}/omcli-sentry-smoke.XXXXXX")"
trap 'rm -rf "$temporary_directory"' EXIT HUP INT TERM

cat \
  "$repository_dir/src/sentry.sh" \
  "$repository_dir/src/core.sh" \
  "$repository_dir/src/commands/lockscreen.sh" \
  "$repository_dir/src/commands/sidecar.sh" \
  "$repository_dir/src/commands/ncdu.sh" \
  "$repository_dir/src/commands/iphone.sh" \
  "$repository_dir/src/commands/codex.sh" \
  "$repository_dir/src/commands/update.sh" \
  "$repository_dir/src/main.sh" |
  sed "s/@VERSION@/$version/g" > "$temporary_directory/omcli"
chmod +x "$temporary_directory/omcli"

export OMCLI_VERSION="$version"
export SENTRY_ENVIRONMENT=sentry-smoke
export SENTRY_RELEASE="${SENTRY_RELEASE:-omcli@$version}"
export OMCLI_SENTRY_CAPTURE_USER_ERRORS=1
export OMCLI_SENTRY_SAMPLE_RATE=1
export OMCLI_SOURCE_ONLY=1

. "$temporary_directory/omcli"
omcli_sentry_init
omcli_sentry_capture_failure sentry-smoke \
  "synthetic omcli Sentry smoke event" 1 true

if [ "${OMCLI_SENTRY_SEND_STATUS:-}" != success ]; then
  echo "Sentry smoke event was not accepted by the transport" >&2
  exit 1
fi

printf 'event_id=%s environment=%s release=%s\n' \
  "$OMCLI_SENTRY_LAST_EVENT_ID" "$OMCLI_SENTRY_ENVIRONMENT" "$OMCLI_SENTRY_RELEASE"
