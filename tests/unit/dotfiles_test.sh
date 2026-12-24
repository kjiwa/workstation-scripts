#!/bin/sh
# Unit tests for the PATH a bash login shell gets from macos/dotfiles.
set -eu

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=../lib/harness.sh
. "$SCRIPT_DIR/../lib/harness.sh"

REPO_DIR="$(CDPATH='' cd "$SCRIPT_DIR/../.." && pwd)"
readonly REPO_DIR

_login_path() {
  ln -s "$REPO_DIR/macos/dotfiles/bashrc" "$TEST_TMP/.bashrc"
  ln -s "$REPO_DIR/macos/dotfiles/bash_profile" "$TEST_TMP/.bash_profile"
  # shellcheck disable=SC2016
  env -i HOME="$TEST_TMP" PATH=/usr/bin:/bin bash --norc -c '. "$HOME/.bash_profile"; printf "%s\n" "$PATH"'
}

_assert_precedes() {
  _assert_precedes_path="$1"
  _assert_precedes_first="$2"
  _assert_precedes_second="$3"
  _assert_precedes_desc="$_assert_precedes_first precedes $_assert_precedes_second"
  _assert_precedes_wrapped=":$_assert_precedes_path:"
  _assert_precedes_head="${_assert_precedes_wrapped%%":$_assert_precedes_first:"*}:"
  case "$_assert_precedes_wrapped" in
    *":$_assert_precedes_first:"*) ;;
    *) _assert_precedes_head="$_assert_precedes_wrapped" ;;
  esac
  case "$_assert_precedes_head|$_assert_precedes_wrapped" in
    *":$_assert_precedes_second:"*"|"*) fail "$_assert_precedes_desc" "PATH is [$_assert_precedes_path]" ;;
    *"|"*":$_assert_precedes_second:"*) pass "$_assert_precedes_desc" ;;
    *) fail "$_assert_precedes_desc" "PATH is [$_assert_precedes_path]" ;;
  esac
}

test_login_shell_path_order() {
  setup_test_tmp
  _test_path="$(_login_path)"
  _assert_precedes "$_test_path" "$TEST_TMP/.local/bin" /usr/bin
  if [ -x /opt/homebrew/bin/brew ]; then
    _assert_precedes "$_test_path" /opt/homebrew/bin /usr/bin
    _assert_precedes "$_test_path" "$TEST_TMP/.local/bin" /opt/homebrew/bin
  fi
  teardown
}

main() {
  test_login_shell_path_order
  test_summary
}

main "$@"
