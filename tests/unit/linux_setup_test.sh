#!/bin/sh
# Hermetic unit tests for linux/setup.sh using mock binaries.
set -eu

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=../lib/harness.sh
. "$SCRIPT_DIR/../lib/harness.sh"

REPO_DIR="$(CDPATH='' cd "$SCRIPT_DIR/../.." && pwd)"
readonly REPO_DIR
readonly SCRIPT="$REPO_DIR/linux/setup.sh"
readonly ALL_UNITS="docker.socket docker.service containerd.service"

# The script runs under the same shell family as this suite.
if [ -n "${BASH_VERSION:-}" ]; then
  readonly TEST_SHELL="sh"
else
  readonly TEST_SHELL="dash"
fi

_create_mock_upower() {
  cat <<'EOF' >"$1/upower"
#!/bin/sh
[ "${MOCK_NO_BATTERY:-0}" -eq 1 ] && exit 0
printf '/org/freedesktop/UPower/devices/line_power_AC\n'
printf '/org/freedesktop/UPower/devices/battery_hidpp_battery_0\n'
printf '/org/freedesktop/UPower/devices/battery_BAT0\n'
EOF
  chmod +x "$1/upower"
}

_create_mock_busctl() {
  cat <<'EOF' >"$1/busctl"
#!/bin/sh
set -eu
case "$1" in
  get-property)
    case "$5" in
      ChargeThresholdSupported)
        case "$3" in
          *hidpp*) printf 'b false\n' ;;
          *) printf 'b %s\n' "${MOCK_THRESHOLD_SUPPORTED:-true}" ;;
        esac
        ;;
      ChargeThresholdEnabled) printf 'b %s\n' "${MOCK_THRESHOLD_ENABLED:-false}" ;;
    esac
    ;;
  call)
    printf 'busctl %s\n' "$*" >> "$ACTION_LOG"
    ;;
esac
EOF
  chmod +x "$1/busctl"
}

_create_mock_systemctl() {
  cat <<'EOF' >"$1/systemctl"
#!/bin/sh
set -eu
case "$1" in
  --user)
    printf '%s\n' "${MOCK_ROOTLESS:-enabled}"
    [ "${MOCK_ROOTLESS:-enabled}" = enabled ]
    ;;
  is-enabled)
    case " $MOCK_ENABLED_UNITS " in
      *" $2 "*) echo enabled ;;
      *) echo disabled; exit 1 ;;
    esac
    ;;
  disable)
    printf 'systemctl %s\n' "$*" >> "$ACTION_LOG"
    ;;
esac
EOF
  chmod +x "$1/systemctl"
}

_create_mock_sudo() {
  cat <<'EOF' >"$1/sudo"
#!/bin/sh
printf 'sudo %s\n' "$*" >> "$ACTION_LOG"
exec "$@"
EOF
  chmod +x "$1/sudo"
}

_create_mock_id() {
  cat <<'EOF' >"$1/id"
#!/bin/sh
case "${1:-}" in
  -u) echo "${MOCK_UID:-1000}" ;;
esac
EOF
  chmod +x "$1/id"
}

_create_mocks() {
  mkdir -p "$1"
  create_mock_uname "$1"
  _create_mock_upower "$1"
  _create_mock_busctl "$1"
  _create_mock_systemctl "$1"
  _create_mock_sudo "$1"
  _create_mock_id "$1"
}

setup() {
  setup_test_tmp
  export ACTION_LOG="$TEST_TMP/actions.log"
  export UNAME_OS="Linux"
  export MOCK_UID=1000
  export MOCK_NO_BATTERY=0
  export MOCK_THRESHOLD_SUPPORTED=true
  export MOCK_THRESHOLD_ENABLED=true
  export MOCK_ROOTLESS=enabled
  export MOCK_ENABLED_UNITS=""
  : > "$ACTION_LOG"
  _create_mocks "$TEST_TMP/bin"
  export PATH="$TEST_TMP/bin:$PATH"
}

_run_script() {
  run_capture "$TEST_SHELL" "$SCRIPT" "$@"
}

test_help() {
  setup
  _run_script --help
  assert_status "exits 0 on --help" 0 "$RUN_STATUS"
  assert_contains "shows usage" "$RUN_STDOUT" "Usage: setup.sh"
  assert_contains "mentions the charge threshold" "$RUN_STDOUT" "charge threshold"
  teardown
}

test_invalid_option() {
  setup
  _run_script -x
  assert_status "exits 1 on invalid option" 1 "$RUN_STATUS"
  assert_contains "shows usage on invalid option" "$RUN_STDOUT" "Usage: setup.sh"
  teardown
}

test_non_linux_os() {
  setup
  UNAME_OS="Darwin"
  _run_script
  assert_status "exits 1 on non-Linux OS" 1 "$RUN_STATUS"
  assert_contains "reports Linux required" "$RUN_STDOUT" "Linux required"
  teardown
}

test_rejects_root() {
  setup
  MOCK_UID=0
  _run_script
  assert_status "exits 1 as root" 1 "$RUN_STATUS"
  assert_contains "reports do not run as root" "$RUN_STDOUT" "do not run as root"
  teardown
}

test_threshold_already_enabled() {
  setup
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports the threshold as set" "$RUN_STDOUT" "already set: battery charge threshold"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  teardown
}

test_threshold_disabled_is_enabled() {
  setup
  MOCK_THRESHOLD_ENABLED=false
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "enables the threshold once, without sudo" \
    "busctl call org.freedesktop.UPower /org/freedesktop/UPower/devices/battery_BAT0 org.freedesktop.UPower.Device EnableChargeThreshold b true" \
    "$(cat "$ACTION_LOG")"
  teardown
}

test_no_battery_skips_threshold() {
  setup
  MOCK_NO_BATTERY=1
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports the skip" "$RUN_STDOUT" "skipped: no battery charge threshold"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  teardown
}

test_unsupported_threshold_skips() {
  setup
  MOCK_THRESHOLD_SUPPORTED=false
  MOCK_THRESHOLD_ENABLED=false
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports the skip" "$RUN_STDOUT" "skipped: no battery charge threshold"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  teardown
}

test_rootless_not_enabled_keeps_rootful() {
  setup
  MOCK_ROOTLESS=disabled
  MOCK_ENABLED_UNITS="$ALL_UNITS"
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports the skip" "$RUN_STDOUT" "skipped: rootless Docker not enabled"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  teardown
}

test_rootful_enabled_is_disabled_socket_first() {
  setup
  MOCK_ENABLED_UNITS="containerd.service docker.service docker.socket"
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "disables both in one sudo call, socket first and containerd untouched" \
    "sudo systemctl disable --now docker.socket docker.service
systemctl disable --now docker.socket docker.service" \
    "$(cat "$ACTION_LOG")"
  teardown
}

test_partly_disabled_touches_only_enabled() {
  setup
  MOCK_ENABLED_UNITS="docker.service"
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "disables only the enabled unit" "$(cat "$ACTION_LOG")" "systemctl disable --now docker.service"
  assert_not_contains "leaves the socket alone" "$(cat "$ACTION_LOG")" "docker.socket"
  assert_not_contains "leaves containerd alone" "$(cat "$ACTION_LOG")" "containerd"
  teardown
}

test_rootful_already_disabled() {
  setup
  _run_script
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports it as set" "$RUN_STDOUT" "already set: rootful Docker disabled"
  assert_not_contains "does not use sudo" "$(cat "$ACTION_LOG")" "sudo"
  teardown
}

test_dry_run_changes_nothing() {
  setup
  MOCK_THRESHOLD_ENABLED=false
  MOCK_ENABLED_UNITS="$ALL_UNITS"
  _run_script --dry-run
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "previews the threshold" "$RUN_STDOUT" "would run busctl call org.freedesktop.UPower"
  assert_contains "previews the disable" "$RUN_STDOUT" "would run sudo systemctl disable --now docker.socket docker.service"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  teardown
}

main() {
  test_help
  test_invalid_option
  test_non_linux_os
  test_rejects_root
  test_threshold_already_enabled
  test_threshold_disabled_is_enabled
  test_no_battery_skips_threshold
  test_unsupported_threshold_skips
  test_rootless_not_enabled_keeps_rootful
  test_rootful_enabled_is_disabled_socket_first
  test_partly_disabled_touches_only_enabled
  test_rootful_already_disabled
  test_dry_run_changes_nothing
  test_summary
}

main "$@"
