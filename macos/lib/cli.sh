# Sourced by macos scripts. The caller defines _usage.

readonly PROGRAM="${0##*/}"

_warn() {
  printf '%s: %s\n' "$PROGRAM" "$1" >&2
}

_die() {
  _warn "error: $1"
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

_check_platform() {
  if [ "$(uname -s)" != "Darwin" ]; then
    _die "macOS (Darwin) required"
  fi
}

_check_not_root() {
  if [ "$(id -u)" -eq 0 ]; then
    _die "do not run as root; run as your normal user (sudo will be requested if needed)"
  fi
}

_check_sudo() {
  if ! sudo -v; then
    _die "sudo authentication failed"
  fi
}
