#!/bin/sh
# Self-contained: a browser download of this one file must run on a new machine.
set -eu

readonly PROGRAM="${0##*/}"
readonly UPOWER_BUS="org.freedesktop.UPower"
readonly UPOWER_DEVICE_IFACE="org.freedesktop.UPower.Device"
readonly ROOTFUL_DOCKER_UNITS="docker.socket docker.service"

_dry_run=0
_battery_path=""

_usage() {
  cat <<EOF
Usage: $PROGRAM [-h|--help] [-n|--dry-run]

Configure Ubuntu on a laptop for battery life: turn on the UPower battery
charge limit and disable the rootful Docker daemon when rootless Docker is in
use.

Options:
  -n, --dry-run  Print each action as 'would run <command>' and change
                 nothing.
  -h, --help     Show this help message and exit.

Behavior:
  - Enables the UPower battery charge threshold. Skipped without a battery
    that supports it.
  - If the user systemd unit docker.service is enabled, disables and stops
    docker.socket and docker.service at the system level. Skipped otherwise.
  - Skips every setting that already has the wanted value.
  - Runs as the unprivileged user; rejects running as root. Prompts for sudo
    only to disable the system Docker units.
  - Requires Linux with UPower and systemd.
EOF
}

_die() {
  printf '%s: error: %s\n' "$PROGRAM" "$1" >&2
  exit 1
}

_exit_usage() {
  _exit_usage_code="$1"
  if [ "$_exit_usage_code" -eq 0 ]; then
    _usage
  else
    _usage >&2
  fi
  exit "$_exit_usage_code"
}

_run() {
  if [ "$_dry_run" -eq 1 ]; then
    printf 'would run %s\n' "$*"
    return 0
  fi
  printf 'running %s\n' "$*"
  "$@" || _die "command failed: $*"
}

_check_platform() {
  if [ "$(uname -s)" != "Linux" ]; then
    _die "Linux required"
  fi
}

_check_not_root() {
  if [ "$(id -u)" -eq 0 ]; then
    _die "do not run as root; run as your normal user (sudo will be requested if needed)"
  fi
}

# $1 device path, $2 property name; prints the busctl value, e.g. "b true".
_battery_property() {
  busctl get-property "$UPOWER_BUS" "$1" "$UPOWER_DEVICE_IFACE" "$2" 2>/dev/null || true
}

# Peripheral batteries (mice, keyboards) are listed too; take the first that supports a threshold.
_find_battery() {
  for _find_battery_path in $(upower -e 2>/dev/null | grep 'battery_' || true); do
    if [ "$(_battery_property "$_find_battery_path" ChargeThresholdSupported)" = "b true" ]; then
      _battery_path="$_find_battery_path"
      return 0
    fi
  done
}

_configure_charge_limit() {
  _find_battery
  if [ -z "$_battery_path" ]; then
    printf 'skipped: no battery charge threshold\n'
    return 0
  fi
  if [ "$(_battery_property "$_battery_path" ChargeThresholdEnabled)" = "b true" ]; then
    printf 'already set: battery charge threshold\n'
    return 0
  fi
  _run busctl call "$UPOWER_BUS" "$_battery_path" "$UPOWER_DEVICE_IFACE" EnableChargeThreshold b true
}

_unit_enabled() {
  [ "$("$@" 2>/dev/null || true)" = "enabled" ]
}

_disable_rootful_docker() {
  if ! _unit_enabled systemctl --user is-enabled docker.service; then
    printf 'skipped: rootless Docker not enabled\n'
    return 0
  fi
  set --
  for _disable_rootful_docker_unit in $ROOTFUL_DOCKER_UNITS; do
    if _unit_enabled systemctl is-enabled "$_disable_rootful_docker_unit"; then
      set -- "$@" "$_disable_rootful_docker_unit"
    fi
  done
  if [ $# -eq 0 ]; then
    printf 'already set: rootful Docker disabled\n'
    return 0
  fi
  _run sudo systemctl disable --now "$@"
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        _exit_usage 0
        ;;
      -n|--dry-run)
        _dry_run=1
        shift
        ;;
      *)
        _exit_usage 1
        ;;
    esac
  done

  _check_platform
  _check_not_root
  _configure_charge_limit
  _disable_rootful_docker
}

main "$@"
