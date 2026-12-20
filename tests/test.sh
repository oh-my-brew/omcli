#!/bin/sh

set -eu

REPOSITORY_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$REPOSITORY_DIR"

# Only parse source and built scripts. The functional subcommands are never run.
for source_file in src/sentry.sh src/core.sh src/commands/*.sh src/main.sh; do
  sh -n "$source_file"
done
sh -n bin/omcli
sh -n scripts/sentry-smoke.sh

expected_version="$(tr -d '\n' < VERSION)"
printf '%s\n' "$expected_version" | grep -Eq '^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[1-9][0-9]*$'
grep -F 'OMCLI_VERSION="@VERSION@"' src/core.sh >/dev/null
if grep -F '@VERSION@' bin/omcli >/dev/null; then
  echo "unexpanded version placeholder" >&2
  exit 1
fi

# Source-only mode prevents dispatch. All external execution is replaced before
# any router behavior is exercised, so this test cannot reach the real helpers.
OMCLI_SOURCE_ONLY=1
export OMCLI_SOURCE_ONLY
. ./bin/omcli

# Sentry transport tests use a mock sender and never contact the network. The
# DSN below is intentionally non-routable test data, not a project credential.
sentry_test_endpoint=''
sentry_test_payload=''
omcli_sentry_send() {
  sentry_test_endpoint="$1"
  sentry_test_payload="$2"
}
SENTRY_DSN='https://public@example.invalid/42'
SENTRY_ENVIRONMENT='test'
OMCLI_SENTRY_SAMPLE_RATE='1'
OMCLI_SENTRY_CAPTURE_USER_ERRORS='1'
export SENTRY_DSN SENTRY_ENVIRONMENT OMCLI_SENTRY_SAMPLE_RATE OMCLI_SENTRY_CAPTURE_USER_ERRORS
omcli_sentry_init
omcli_sentry_capture_failure lockscreen "token=secret path=$HOME/private" 3
printf '%s\n' "$sentry_test_endpoint" | grep -F 'https://example.invalid/api/42/envelope/' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"environment":"test"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"release":"omcli@' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"exception":{"values"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"type":"omcli.Error"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"timestamp":' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"fingerprint":["omcli"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"handled":true' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"platform":"other"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"command":"lockscreen"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"exit_code":"3"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '"contexts":{"runtime"' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F '[REDACTED]' >/dev/null
if printf '%s\n' "$sentry_test_payload" | grep -F 'https://public@example.invalid/42' >/dev/null; then
  echo "Sentry payload leaked the DSN" >&2
  exit 1
fi
if printf '%s\n' "$sentry_test_payload" | grep -F '"dsn"' >/dev/null; then
  echo "Sentry envelope leaked a DSN header" >&2
  exit 1
fi
if printf '%s\n' "$sentry_test_payload" | grep -F 'token=secret' >/dev/null; then
  echo "Sentry payload leaked a credential-shaped value" >&2
  exit 1
fi
if printf '%s\n' "$sentry_test_payload" | grep -F "$HOME/private" >/dev/null; then
  echo "Sentry payload leaked the home path" >&2
  exit 1
fi
[ "${#OMCLI_SENTRY_LAST_EVENT_ID}" -eq 32 ]
[ "$OMCLI_SENTRY_SEND_STATUS" = success ]

OMCLI_SENTRY_LAST_EVENT_ID=''
omcli_sentry_capture_failure iphone 'ssh --password hunter2 --path /tmp/private-file' 1
printf '%s\n' "$sentry_test_payload" | grep -F '"message":{"formatted":"ssh --password [REDACTED] --path [REDACTED_PATH]"' >/dev/null
first_sentry_event_id="$OMCLI_SENTRY_LAST_EVENT_ID"
omcli_sentry_capture_failure unknown-command 'path=/private/file?token=secret' 2 false
printf '%s\n' "$sentry_test_payload" | grep -F '"handled":false' >/dev/null
printf '%s\n' "$sentry_test_payload" | grep -F 'path=[REDACTED]' >/dev/null
[ "$OMCLI_SENTRY_LAST_EVENT_ID" != "$first_sentry_event_id" ]

OMCLI_SENTRY_SAMPLE_RATE='0'
sentry_test_payload=''
omcli_sentry_capture_failure lockscreen 'sampled out' 3
[ -z "$sentry_test_payload" ]

OMCLI_SENTRY_SAMPLE_RATE='1'
OMCLI_SENTRY_CAPTURE_USER_ERRORS='0'
sentry_test_payload=''
omcli_sentry_capture_failure help 'unknown command: typo' 2
[ -z "$sentry_test_payload" ]
sentry_test_payload=''
omcli_sentry_capture_failure 'lockscreen status' 'unlocked' 1
[ -z "$sentry_test_payload" ]
unset SENTRY_DSN SENTRY_ENVIRONMENT OMCLI_SENTRY_SAMPLE_RATE OMCLI_SENTRY_CAPTURE_USER_ERRORS

sentry_test_payload='unchanged'
omcli_sentry_capture_failure lockscreen 'no DSN' 1
[ "$sentry_test_payload" = 'unchanged' ]
[ -z "$OMCLI_SENTRY_LAST_EVENT_ID" ]
[ -z "$OMCLI_SENTRY_SEND_STATUS" ]

[ "$(omcli_main --version)" = "omcli $expected_version" ]
help_output="$(omcli_main)"
for command_name in lockscreen ncdu sidecar iphone codex update; do
  printf '%s\n' "$help_output" | grep -F "$command_name" >/dev/null
done

if [ "${OMCLI_PORTABLE_ONLY:-0}" = 1 ]; then
  echo "portable tests passed"
  exit 0
fi

# Native helpers are packaged beside the executable in both supported layouts:
# Homebrew uses libexec, while user-level updates use bin.
[ "$(
  omcli_resolve_self() { printf '/mock/homebrew/libexec/omcli\n'; }
  omcli_lockscreen_path
)" = /mock/homebrew/libexec/omcli-lockscreen ]
[ "$(
  omcli_resolve_self() { printf '/mock/update/bin/omcli\n'; }
  omcli_lockscreen_path
)" = /mock/update/bin/omcli-lockscreen ]
[ "$(
  omcli_resolve_self() { printf '/mock/homebrew/libexec/omcli\n'; }
  omcli_sidecar_path
)" = /mock/homebrew/libexec/omcli-sidecar ]
[ "$(
  omcli_resolve_self() { printf '/mock/update/bin/omcli\n'; }
  omcli_sidecar_path
)" = /mock/update/bin/omcli-sidecar ]

omcli_external() {
  for argument in "$@"; do printf '%s\n' "$argument"; done
}
omcli_run() {
  for argument in "$@"; do printf '%s\n' "$argument"; done
}
omcli_lockscreen_path() { printf '/mock/omcli-lockscreen\n'; }
omcli_helper_is_executable() { [ "$1" = /mock/omcli-lockscreen ]; }
omcli_lockscreen_is_locked() { return 1; }
omcli_lockscreen_auto() { printf '%s\n' "auto:$1"; }
omcli_lockscreen_try_method() { printf '%s\n' "$2:$1"; }
omcli_lockscreen_doctor() { printf '%s\n' "doctor:$1"; }
[ "$(omcli_main lockscreen)" = "auto:/mock/omcli-lockscreen" ]
[ "$(omcli_main lockscreen lock)" = "auto:/mock/omcli-lockscreen" ]
[ "$(omcli_main lockscreen lock --method direct)" = "direct:/mock/omcli-lockscreen" ]
[ "$(omcli_main lockscreen --method direct)" = "direct:/mock/omcli-lockscreen" ]
[ "$(omcli_main lockscreen lock --method agent)" = "agent:/mock/omcli-lockscreen" ]
[ "$(omcli_main lockscreen lock --method display-sleep)" = "display-sleep:/mock/omcli-lockscreen" ]
[ "$(omcli_main lockscreen lock --method hotkey)" = "hotkey:/mock/omcli-lockscreen" ]
[ "$(omcli_main lockscreen status)" = "$(printf '%s\n' /mock/omcli-lockscreen status)" ]
[ "$(omcli_main lockscreen doctor)" = "doctor:/mock/omcli-lockscreen" ]

omcli_lockscreen_is_locked() { return 0; }
[ "$(omcli_main lockscreen lock --method direct)" = "screen is already locked" ]
omcli_lockscreen_is_locked() { return 1; }

lockscreen_help_output="$(omcli_main lockscreen help)"
[ "$lockscreen_help_output" = "$(omcli_main lockscreen -h)" ]
[ "$lockscreen_help_output" = "$(omcli_main lockscreen --help)" ]
for lockscreen_command_name in lock status doctor auto direct agent display-sleep hotkey; do
  printf '%s\n' "$lockscreen_help_output" | grep -F "$lockscreen_command_name" >/dev/null
done

sidecar_help_output="$(omcli_main sidecar)"
[ "$sidecar_help_output" = "$(omcli_main sidecar help)" ]
[ "$sidecar_help_output" = "$(omcli_main sidecar -h)" ]
[ "$sidecar_help_output" = "$(omcli_main sidecar --help)" ]
for sidecar_command_name in list connect disconnect; do
  printf '%s\n' "$sidecar_help_output" | grep -F "$sidecar_command_name" >/dev/null
done

omcli_sidecar_path() { printf '/mock/omcli-sidecar\n'; }
omcli_helper_is_executable() { [ "$1" = /mock/omcli-sidecar ]; }
[ "$(omcli_main sidecar list)" = "$(printf '%s\n' /mock/omcli-sidecar list)" ]
[ "$(omcli_main sidecar connect)" = "$(printf '%s\n' /mock/omcli-sidecar connect)" ]
[ "$(omcli_main sidecar connect 'Desk iPad')" = "$(printf '%s\n' /mock/omcli-sidecar connect 'Desk iPad')" ]
[ "$(omcli_main sidecar disconnect)" = "$(printf '%s\n' /mock/omcli-sidecar disconnect)" ]
[ "$(omcli_main sidecar disconnect 'Desk iPad')" = "$(printf '%s\n' /mock/omcli-sidecar disconnect 'Desk iPad')" ]

omcli_has_ncdu() { return 0; }
omcli_epoch() { printf '1234567890\n'; }
omcli_ncdu_timestamp() { printf '20261010-143015\n'; }
omcli_ncdu_threads() { printf '10\n'; }
ncdu_test_home="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/omcli-ncdu-test.XXXXXX")"
trap 'rm -rf "$ncdu_test_home"' EXIT HUP INT TERM
HOME="$ncdu_test_home"
XDG_STATE_HOME="$HOME/state with spaces"
export HOME
export XDG_STATE_HOME
mkdir -p "$HOME/Code folder"

omcli_run() {
  omcli_mock_output=""
  omcli_mock_previous=""
  for argument in "$@"; do
    printf '%s\n' "$argument"
    if [ "$omcli_mock_previous" = -O ]; then omcli_mock_output="$argument"; fi
    omcli_mock_previous="$argument"
  done
  [ -z "$omcli_mock_output" ] || : > "$omcli_mock_output"
}

ncdu_help_output="$(omcli_main ncdu)"
[ "$ncdu_help_output" = "$(omcli_main ncdu help)" ]
[ "$ncdu_help_output" = "$(omcli_main ncdu -h)" ]
[ "$ncdu_help_output" = "$(omcli_main ncdu --help)" ]
for ncdu_command_name in dump read list prune; do
  printf '%s\n' "$ncdu_help_output" | grep -F "$ncdu_command_name" >/dev/null
done

root_target_dir="$(omcli_ncdu_target_dir /)"
root_snapshot="$root_target_dir/20261010-143015-001.ncdu"
ncdu_output="$(omcli_main ncdu dump)"
expected_ncdu_output="$(printf '%s\n' \
  ncdu -0 -x -t 10 -O "$root_target_dir/.20261010-143015-001.ncdu.partial.$$" \
  --exclude System --exclude Volumes --exclude "$HOME/.Trash" -- / \
  'target: /' \
  "snapshot: $root_snapshot" \
  'actual: 0s')"
[ "$ncdu_output" = "$expected_ncdu_output" ]
[ -f "$root_snapshot" ]
[ "$(cat "$root_target_dir/target")" = / ]

code_target="$(CDPATH='' cd -- "$HOME/Code folder" && pwd -P)"
code_target_dir="$(omcli_ncdu_target_dir "$code_target")"
code_snapshot="$code_target_dir/20261010-143015-001.ncdu"
ncdu_output="$(omcli_main ncdu dump "$HOME/Code folder")"
expected_ncdu_output="$(printf '%s\n' \
  ncdu -0 -x -t 10 -O "$code_target_dir/.20261010-143015-001.ncdu.partial.$$" -- "$code_target" \
  "target: $code_target" \
  "snapshot: $code_snapshot" \
  'actual: 0s')"
[ "$ncdu_output" = "$expected_ncdu_output" ]
[ -f "$code_snapshot" ]
[ "$(cat "$code_target_dir/target")" = "$code_target" ]

explicit_snapshot="$HOME/snapshot with spaces"
: > "$explicit_snapshot"
expected_read_output="$(printf '%s\n' \
  ncdu -f "$explicit_snapshot" --show-itemcount --show-percent)"
[ "$(omcli_main ncdu read "$explicit_snapshot")" = "$expected_read_output" ]

: > "$code_target_dir/20261010-153015-001.ncdu"
expected_read_output="$(printf '%s\n' \
  ncdu -f "$code_target_dir/20261010-153015-001.ncdu" --show-itemcount --show-percent)"
[ "$(omcli_main ncdu read "$HOME/Code folder")" = "$expected_read_output" ]
[ "$(omcli_main ncdu read)" = "$expected_read_output" ]

list_output="$(omcli_main ncdu list)"
printf '%s\n' "$list_output" | grep -F 'CREATED' >/dev/null
printf '%s\n' "$list_output" | grep -F "$code_target" >/dev/null
printf '%s\n' "$list_output" | grep -F "$code_target_dir/20261010-153015-001.ncdu" >/dev/null

# Pruning is per target, ignores unknown files, and defaults to keeping three.
for stamp in 20261008-100000-001 20261009-100000-001 20261011-100000-001; do
  : > "$root_target_dir/$stamp.ncdu"
done
for stamp in 20261008-110000-001 20261009-110000-001; do
  : > "$code_target_dir/$stamp.ncdu"
done
: > "$root_target_dir/not-managed.ncdu"
prune_preview="$(omcli_main ncdu prune --dry-run)"
printf '%s\n' "$prune_preview" | grep -F 'would remove 2 snapshot(s)' >/dev/null
[ -f "$root_target_dir/20261008-100000-001.ncdu" ]
[ -f "$code_target_dir/20261008-110000-001.ncdu" ]

prune_output="$(omcli_main ncdu prune)"
printf '%s\n' "$prune_output" | grep -F 'removed 2 snapshot(s)' >/dev/null
[ ! -e "$root_target_dir/20261008-100000-001.ncdu" ]
[ ! -e "$code_target_dir/20261008-110000-001.ncdu" ]
[ -f "$root_target_dir/not-managed.ncdu" ]
[ "$(find "$root_target_dir" -type f -name '*.ncdu' ! -name 'not-managed.ncdu' | wc -l | tr -d ' ')" = 3 ]
[ "$(find "$code_target_dir" -type f -name '*.ncdu' | wc -l | tr -d ' ')" = 3 ]
printf '%s\n' "$(omcli_main ncdu prune --keep 10)" | grep -F 'removed 0 snapshot(s)' >/dev/null
if omcli_main ncdu prune --keep 0 >/dev/null 2>&1; then
  echo "accepted zero ncdu retention" >&2
  exit 1
fi
if omcli_main ncdu prune --keep 00 >/dev/null 2>&1; then
  echo "accepted zero-padded zero ncdu retention" >&2
  exit 1
fi

if omcli_main ncdu read "$HOME/missing" >/dev/null 2>&1; then
  echo "accepted missing ncdu snapshot" >&2
  exit 1
fi
if omcli_main ncdu read "$explicit_snapshot" extra >/dev/null 2>&1; then
  echo "accepted too many ncdu read arguments" >&2
  exit 1
fi
if omcli_main ncdu help extra >/dev/null 2>&1; then
  echo "accepted too many ncdu help arguments" >&2
  exit 1
fi
if omcli_main ncdu dump "$HOME" "$HOME/Code folder" >/dev/null 2>&1; then
  echo "accepted too many ncdu dump arguments" >&2
  exit 1
fi
if omcli_main ncdu list extra >/dev/null 2>&1; then
  echo "accepted ncdu list arguments" >&2
  exit 1
fi

# Legacy ~/.ncdu.* files are deliberately ignored.
legacy_state_home="$XDG_STATE_HOME"
XDG_STATE_HOME="$HOME/empty-state"
export XDG_STATE_HOME
: > "$HOME/.ncdu.9999999999"
if omcli_main ncdu read >/dev/null 2>&1; then
  echo "read a legacy ncdu snapshot" >&2
  exit 1
fi
XDG_STATE_HOME="$legacy_state_home"
export XDG_STATE_HOME

omcli_run() {
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "-O" ]; then
      shift
      : > "$1"
      return 23
    fi
    shift
  done
  return 23
}
if omcli_main ncdu dump >/dev/null 2>&1; then
  echo "accepted failed ncdu dump" >&2
  exit 1
fi
if find "$root_target_dir" -type f -name '*.partial.*' | grep . >/dev/null; then
  echo "left an incomplete ncdu snapshot" >&2
  exit 1
fi

iphone_help_output="$(omcli_main iphone)"
[ "$iphone_help_output" = "$(omcli_main iphone help)" ]
[ "$iphone_help_output" = "$(omcli_main iphone -h)" ]
[ "$iphone_help_output" = "$(omcli_main iphone --help)" ]
printf '%s\n' "$iphone_help_output" | grep -F 'localhost:2222 -> iPhone:22' >/dev/null

iphone_test_dir="$HOME/iphone-test"
mkdir -p "$iphone_test_dir"
cat > "$iphone_test_dir/iproxy" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" > "$OMCLI_TEST_IPROXY_ARGS"
printf '%s\n' "$$" > "$OMCLI_TEST_IPROXY_PID"
trap 'exit 0' HUP INT TERM
while :; do /bin/sleep 0.1; done
EOF
cat > "$iphone_test_dir/ssh" <<'EOF'
#!/bin/sh
for argument in "$@"; do printf '%s\n' "$argument"; done
exit "${OMCLI_TEST_SSH_STATUS:-0}"
EOF
chmod +x "$iphone_test_dir/iproxy" "$iphone_test_dir/ssh"
OMCLI_TEST_IPROXY_ARGS="$iphone_test_dir/iproxy.args"
OMCLI_TEST_IPROXY_PID="$iphone_test_dir/iproxy.pid"
OMCLI_TEST_SSH_STATUS=0
export OMCLI_TEST_IPROXY_ARGS OMCLI_TEST_IPROXY_PID OMCLI_TEST_SSH_STATUS
omcli_iphone_iproxy_path() { printf '%s\n' "$iphone_test_dir/iproxy"; }
omcli_iphone_ssh_path() { printf '%s\n' "$iphone_test_dir/ssh"; }
omcli_iphone_port_ready() { [ -f "$OMCLI_TEST_IPROXY_ARGS" ]; }

rm -f "$OMCLI_TEST_IPROXY_ARGS" "$OMCLI_TEST_IPROXY_PID"
iphone_output="$(omcli_main iphone ssh uname -a)"
expected_iphone_output="$(printf '%s\n' \
  'USB SSH tunnel: localhost:2222 -> iPhone:22' \
  iphone.jb uname -a)"
[ "$iphone_output" = "$expected_iphone_output" ]
[ "$(cat "$OMCLI_TEST_IPROXY_ARGS")" = '2222:22' ]
iphone_proxy_pid="$(cat "$OMCLI_TEST_IPROXY_PID")"
if /bin/kill -0 "$iphone_proxy_pid" 2>/dev/null; then
  echo "left the test iproxy process running" >&2
  exit 1
fi

rm -f "$OMCLI_TEST_IPROXY_ARGS" "$OMCLI_TEST_IPROXY_PID"
OMCLI_TEST_SSH_STATUS=23
export OMCLI_TEST_SSH_STATUS
iphone_status=0
omcli_main iphone ssh >/dev/null 2>&1 || iphone_status=$?
[ "$iphone_status" -eq 23 ]
OMCLI_TEST_SSH_STATUS=0
export OMCLI_TEST_SSH_STATUS

omcli_run() {
  for argument in "$@"; do printf '%s\n' "$argument"; done
}
omcli_thread_writer_lock_pids() {
  printf '%s\n' 101 202
}
expected_codex_output="$(printf '%s\n' \
  /bin/kill -TERM 101 202 \
  'sent SIGTERM to Codex thread-writer lock holders: 101 202')"
[ "$(omcli_main codex recover)" = "$expected_codex_output" ]

omcli_thread_writer_lock_pids() { return 0; }
[ "$(omcli_main codex recover)" = "no Codex thread-writer lock holders found" ]

omcli_thread_writer_lock_pids() { printf 'not-a-pid\n'; }
if omcli_main codex recover >/dev/null 2>&1; then
  echo "accepted invalid thread-writer lock holder PID" >&2
  exit 1
fi

codex_help_output="$(omcli_main codex)"
[ "$codex_help_output" = "$(omcli_main codex help)" ]
[ "$codex_help_output" = "$(omcli_main codex -h)" ]
printf '%s\n' "$codex_help_output" | grep -F 'recover' >/dev/null

# Self-update tests use a synthetic signed-layout release and never access the
# network or modify the Homebrew installation.
[ "$(omcli_version_is_greater 2026.10.16.2 2026.10.16.1 && printf yes)" = yes ]
[ "$(omcli_version_is_greater 2027.01.01.1 2026.12.31.9 && printf yes)" = yes ]
if omcli_version_is_greater 2026.10.16.1 2026.10.16.1; then
  echo "treated equal versions as newer" >&2
  exit 1
fi
if omcli_version_is_valid 2026.10.16; then
  echo "accepted a three-part update version" >&2
  exit 1
fi

update_test_version=2099.01.02.3
update_fixture="$HOME/update-fixture"
update_payload="$update_fixture/omcli-$update_test_version"
mkdir -p "$update_payload/bin"
sed "s/OMCLI_VERSION=\"$expected_version\"/OMCLI_VERSION=\"$update_test_version\"/" \
  bin/omcli > "$update_payload/bin/omcli"
cp bin/omcli-lockscreen bin/omcli-sidecar "$update_payload/bin/"
printf '%s\n' "$update_test_version" > "$update_payload/VERSION"
chmod +x "$update_payload/bin/"*
(
  cd "$update_fixture"
  tar -czf "omcli-$update_test_version.tar.gz" "omcli-$update_test_version"
  shasum -a 256 "omcli-$update_test_version.tar.gz" > \
    "omcli-$update_test_version.tar.gz.sha256"
)
omcli_update_latest_stable() { printf '%s\n%s\n' "$update_test_version" "v$update_test_version"; }
omcli_update_fetch_release() {
  cp "$update_fixture/omcli-$update_test_version.tar.gz" "$3/"
  cp "$update_fixture/omcli-$update_test_version.tar.gz.sha256" "$3/"
}
[ "$(omcli_main update --check)" = "update available: $expected_version -> $update_test_version (v$update_test_version)" ]
printf '%s\n' "$(omcli_main update)" | grep -F "updated omcli to $update_test_version (v$update_test_version)" >/dev/null
[ -L "$(omcli_update_root)/current" ]
[ "$(cat "$(omcli_update_root)/current/.release-tag")" = "v$update_test_version" ]
[ "$(HOME="$HOME" OMCLI_SOURCE_ONLY=0 bin/omcli --version)" = "omcli $update_test_version" ]
[ "$(HOME="$HOME" OMCLI_SOURCE_ONLY=0 OMCLI_USE_BUNDLED=1 bin/omcli --version)" = "omcli $expected_version" ]

# A newer beta counter for the same future stable version remains detectable.
omcli_update_latest_beta() { printf '%s\n%s\n' "$update_test_version" "v$update_test_version-beta.2"; }
[ "$(omcli_main update --check-beta)" = "update available: $expected_version -> $update_test_version (v$update_test_version-beta.2)" ]
printf '%s\n' "$(omcli_main update --beta)" | grep -F "updated omcli to $update_test_version (v$update_test_version-beta.2)" >/dev/null
[ "$(cat "$(omcli_update_root)/current/.release-tag")" = "v$update_test_version-beta.2" ]
# Once the same payload version is promoted, stable update switches the channel
# marker and target without treating the beta marker as already stable.
OMCLI_VERSION="$update_test_version"
[ "$(omcli_main update --check)" = "update available: $update_test_version -> $update_test_version (v$update_test_version)" ]
printf '%s\n' "$(omcli_main update)" | grep -F "updated omcli to $update_test_version (v$update_test_version)" >/dev/null
[ "$(cat "$(omcli_update_root)/current/.release-tag")" = "v$update_test_version" ]
OMCLI_VERSION="$expected_version"
printf '%s\n' "$(HOME="$HOME" OMCLI_SOURCE_ONLY=0 bin/omcli update --reset)" | \
  grep -F 'removed user-level omcli updates' >/dev/null
[ ! -e "$(omcli_update_root)/current" ]
[ "$(HOME="$HOME" OMCLI_SOURCE_ONLY=0 bin/omcli --version)" = "omcli $expected_version" ]

for rejected in 'lockscreen extra' 'lockscreen bogus' 'lockscreen lock direct' 'lockscreen lock --method' 'lockscreen lock --method bogus' 'lockscreen lock --method direct extra' 'lockscreen status extra' 'lockscreen doctor extra' 'lockscreen help extra' 'ncdu unknown' 'sidecar list extra' 'sidecar connect one two' 'sidecar disconnect one two' 'iphone help extra' 'iphone unknown' 'codex recover extra' 'codex unknown' 'update bogus' 'update --check extra' 'update --beta extra'; do
  set -- $rejected
  if omcli_main "$@" >/dev/null 2>&1; then
    echo "accepted unexpected arguments: $rejected" >&2
    exit 1
  fi
done
if omcli_main unknown >/dev/null 2>&1; then
  echo "accepted unknown command" >&2
  exit 1
fi

file bin/omcli-lockscreen | grep -F 'Mach-O' >/dev/null
if otool -L bin/omcli-lockscreen | grep -F '/System/Library/PrivateFrameworks/' >/dev/null; then
  echo "lockscreen helper links a private framework" >&2
  exit 1
fi
file bin/omcli-sidecar | grep -F 'Mach-O' >/dev/null

# Exercises the read-only path of the helper; the lock itself is never requested.
lockscreen_status_output="$(bin/omcli-lockscreen status 2>/dev/null)" && lockscreen_status_code=0 || lockscreen_status_code=$?
case "$lockscreen_status_code" in
  0)
    [ "$lockscreen_status_output" = "locked" ] || { echo "lockscreen status reported locked with unexpected output" >&2; exit 1; }
    ;;
  1)
    [ "$lockscreen_status_output" = "unlocked" ] || { echo "lockscreen status reported unlocked with unexpected output" >&2; exit 1; }
    ;;
  3)
    # No console lock state to read in this environment; the helper reported that.
    ;;
  *)
    echo "lockscreen status exited with status $lockscreen_status_code" >&2
    exit 1
    ;;
esac

lockscreen_capabilities_output="$(bin/omcli-lockscreen capabilities)"
printf '%s\n' "$lockscreen_capabilities_output" | grep -E '^direct\.symbol=(available|unavailable)$' >/dev/null
printf '%s\n' "$lockscreen_capabilities_output" | grep -E '^hotkey\.accessibility=(authorized|unauthorized)$' >/dev/null

echo "tests passed"
