#!/bin/sh
# Hermetic unit tests for macos/setup.sh using mock binaries.
set -eu

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=../lib/harness.sh
. "$SCRIPT_DIR/../lib/harness.sh"

REPO_DIR="$(CDPATH='' cd "$SCRIPT_DIR/../.." && pwd)"
readonly REPO_DIR

_create_mock_defaults() {
  _create_mock_defaults_dir="$1"
  cat <<'EOF' >"$_create_mock_defaults_dir/defaults"
#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$DEFAULTS_LOG"
case "$1" in
  read)
    [ -f "$DEFAULTS_STATE/$3" ] || exit 1
    cat "$DEFAULTS_STATE/$3"
    ;;
  write)
    case "$5" in
      true) _value=1 ;;
      false) _value=0 ;;
      *) _value="$5" ;;
    esac
    printf '%s\n' "$_value" > "$DEFAULTS_STATE/$3"
    ;;
esac
EOF
  chmod +x "$_create_mock_defaults_dir/defaults"
}

_create_mock_logger() {
  _create_mock_logger_dir="$1"
  _create_mock_logger_name="$2"
  cat <<EOF >"$_create_mock_logger_dir/$_create_mock_logger_name"
#!/bin/sh
printf '%s %s\n' "$_create_mock_logger_name" "\$*" >> "\$ACTION_LOG"
EOF
  chmod +x "$_create_mock_logger_dir/$_create_mock_logger_name"
}

_create_mock_brew() {
  _create_mock_brew_dir="$1"
  cat <<'EOF' >"$_create_mock_brew_dir/brew"
#!/bin/sh
set -eu
case "$1" in
  --prefix)
    echo "$BREW_PREFIX"
    ;;
  install)
    printf 'brew %s\n' "$*" >> "$ACTION_LOG"
    mkdir -p "$BREW_PREFIX/bin"
    : > "$BREW_PREFIX/bin/bash"
    chmod +x "$BREW_PREFIX/bin/bash"
    ;;
esac
EOF
  chmod +x "$_create_mock_brew_dir/brew"
}

_create_mock_sudo() {
  _create_mock_sudo_dir="$1"
  cat <<'EOF' >"$_create_mock_sudo_dir/sudo"
#!/bin/sh
printf 'sudo %s\n' "$*" >> "$ACTION_LOG"
exec "$@"
EOF
  chmod +x "$_create_mock_sudo_dir/sudo"
}

_create_mock_dscl() {
  _create_mock_dscl_dir="$1"
  cat <<'EOF' >"$_create_mock_dscl_dir/dscl"
#!/bin/sh
[ "${MOCK_DSCL_EXIT:-0}" -eq 0 ] || exit "$MOCK_DSCL_EXIT"
printf 'UserShell: %s\n' "$MOCK_LOGIN_SHELL"
EOF
  chmod +x "$_create_mock_dscl_dir/dscl"
}

_create_mock_id() {
  _create_mock_id_dir="$1"
  cat <<'EOF' >"$_create_mock_id_dir/id"
#!/bin/sh
case "${1:-}" in
  -u) echo "${MOCK_UID:-501}" ;;
  -un) echo tester ;;
esac
EOF
  chmod +x "$_create_mock_id_dir/id"
}

_create_mocks() {
  _create_mocks_dir="$1"
  mkdir -p "$_create_mocks_dir"
  create_mock_uname "$_create_mocks_dir"
  _create_mock_defaults "$_create_mocks_dir"
  _create_mock_logger "$_create_mocks_dir" killall
  _create_mock_logger "$_create_mocks_dir" chsh
  _create_mock_brew "$_create_mocks_dir"
  _create_mock_sudo "$_create_mocks_dir"
  _create_mock_dscl "$_create_mocks_dir"
  _create_mock_id "$_create_mocks_dir"
}

_set_dock_state() {
  printf '%s\n' "$2" > "$DEFAULTS_STATE/$1"
}

_install_mock_bash() {
  mkdir -p "$BREW_PREFIX/bin"
  : > "$BREW_PREFIX/bin/bash"
  chmod +x "$BREW_PREFIX/bin/bash"
}

setup() {
  setup_test_tmp
  export DEFAULTS_LOG="$TEST_TMP/defaults.log"
  export DEFAULTS_STATE="$TEST_TMP/defaults"
  export ACTION_LOG="$TEST_TMP/actions.log"
  export BREW_PREFIX="$TEST_TMP/brew"
  export SETUP_SHELLS_FILE="$TEST_TMP/shells"
  export HOME="$TEST_TMP/home"
  export UNAME_OS="Darwin"
  export MOCK_UID=501
  export MOCK_LOGIN_SHELL="/bin/zsh"
  export MOCK_DSCL_EXIT=0

  mkdir -p "$DEFAULTS_STATE" "$HOME"
  : > "$DEFAULTS_LOG"
  : > "$ACTION_LOG"
  printf '/bin/bash\n/bin/zsh\n' > "$SETUP_SHELLS_FILE"

  _create_mocks "$TEST_TMP/bin"
  export PATH="$TEST_TMP/bin:$PATH"
}

_set_dock_correct() {
  _set_dock_state tilesize 48
  _set_dock_state magnification 0
  _set_dock_state size-immutable 1
}

test_help() {
  setup
  run_capture "$REPO_DIR/macos/setup.sh" --help
  assert_status "exits 0 on --help" 0 "$RUN_STATUS"
  assert_contains "shows usage" "$RUN_STDOUT" "Usage: setup.sh"
  assert_contains "mentions size-immutable" "$RUN_STDOUT" "size-immutable"
  teardown
}

test_invalid_option() {
  setup
  run_capture "$REPO_DIR/macos/setup.sh" -x
  assert_status "exits 1 on invalid option" 1 "$RUN_STATUS"
  assert_contains "shows usage on invalid option" "$RUN_STDOUT" "Usage: setup.sh"
  teardown
}

test_non_darwin_os() {
  setup
  UNAME_OS="Linux"
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 1 on non-Darwin OS" 1 "$RUN_STATUS"
  assert_contains "reports macOS required" "$RUN_STDOUT" "macOS (Darwin) required"
  teardown
}

test_rejects_root() {
  setup
  MOCK_UID=0
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 1 as root" 1 "$RUN_STATUS"
  assert_contains "reports do not run as root" "$RUN_STDOUT" "do not run as root"
  teardown
}

test_dock_applies_missing_settings() {
  setup
  _install_mock_bash
  MOCK_LOGIN_SHELL="$BREW_PREFIX/bin/bash"
  printf '%s\n' "$BREW_PREFIX/bin/bash" >> "$SETUP_SHELLS_FILE"
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"

  _test_defaults_log="$(cat "$DEFAULTS_LOG")"
  assert_contains "sets tile size" "$_test_defaults_log" "write com.apple.dock tilesize -int 48"
  assert_contains "turns magnification off" "$_test_defaults_log" "write com.apple.dock magnification -bool false"
  assert_contains "locks the size" "$_test_defaults_log" "write com.apple.dock size-immutable -bool true"
  assert_contains "restarts the Dock" "$(cat "$ACTION_LOG")" "killall Dock"
  teardown
}

test_dock_writes_only_drifted_settings() {
  setup
  _install_mock_bash
  MOCK_LOGIN_SHELL="$BREW_PREFIX/bin/bash"
  printf '%s\n' "$BREW_PREFIX/bin/bash" >> "$SETUP_SHELLS_FILE"
  _set_dock_correct
  _set_dock_state tilesize 60
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"

  _test_defaults_log="$(cat "$DEFAULTS_LOG")"
  assert_contains "rewrites the drifted tile size" "$_test_defaults_log" "write com.apple.dock tilesize -int 48"
  assert_not_contains "leaves magnification alone" "$_test_defaults_log" "write com.apple.dock magnification"
  assert_not_contains "leaves the lock alone" "$_test_defaults_log" "write com.apple.dock size-immutable"
  assert_contains "restarts the Dock" "$(cat "$ACTION_LOG")" "killall Dock"
  teardown
}

test_dock_already_correct_changes_nothing() {
  setup
  _install_mock_bash
  MOCK_LOGIN_SHELL="$BREW_PREFIX/bin/bash"
  printf '%s\n' "$BREW_PREFIX/bin/bash" >> "$SETUP_SHELLS_FILE"
  _set_dock_correct
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_not_contains "writes no Dock default" "$(cat "$DEFAULTS_LOG")" "write"
  assert_eq "performs no action at all" "" "$(cat "$ACTION_LOG")"
  assert_contains "reports the lock as set" "$RUN_STDOUT" "already set: dock size-immutable"
  teardown
}

test_shell_installs_registers_and_switches() {
  setup
  _set_dock_correct
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"

  _test_actions="$(cat "$ACTION_LOG")"
  assert_contains "installs bash" "$_test_actions" "brew install bash"
  assert_contains "appends to the shells file with sudo" "$_test_actions" "sudo tee -a $SETUP_SHELLS_FILE"
  assert_contains "switches the login shell" "$_test_actions" "chsh -s $BREW_PREFIX/bin/bash"
  assert_contains "lists the new shell" "$(cat "$SETUP_SHELLS_FILE")" "$BREW_PREFIX/bin/bash"
  teardown
}

test_shell_already_registered_skips_tee() {
  setup
  _set_dock_correct
  _install_mock_bash
  printf '%s\n' "$BREW_PREFIX/bin/bash" >> "$SETUP_SHELLS_FILE"
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"

  _test_actions="$(cat "$ACTION_LOG")"
  assert_not_contains "does not install bash" "$_test_actions" "brew install"
  assert_not_contains "does not edit the shells file" "$_test_actions" "sudo"
  assert_contains "still switches the login shell" "$_test_actions" "chsh -s $BREW_PREFIX/bin/bash"
  teardown
}

test_shell_already_set_skips_chsh() {
  setup
  _set_dock_correct
  _install_mock_bash
  printf '%s\n' "$BREW_PREFIX/bin/bash" >> "$SETUP_SHELLS_FILE"
  MOCK_LOGIN_SHELL="$BREW_PREFIX/bin/bash"
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "performs no action at all" "" "$(cat "$ACTION_LOG")"
  assert_contains "reports the login shell as set" "$RUN_STDOUT" "already set: login shell"
  teardown
}

test_login_shell_read_failure_changes_nothing() {
  setup
  _set_dock_correct
  _install_mock_bash
  MOCK_DSCL_EXIT=1
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 1 when the login shell cannot be read" 1 "$RUN_STATUS"
  assert_contains "reports the read failure" "$RUN_STDOUT" "failed to read the login shell"
  assert_not_contains "does not run chsh" "$(cat "$ACTION_LOG")" "chsh"
  teardown
}

test_dotfiles_linked_to_checkout() {
  setup
  _set_dock_correct
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "links bashrc" "$REPO_DIR/macos/dotfiles/bashrc" "$(readlink "$HOME/.bashrc")"
  assert_eq "links bash_profile" "$REPO_DIR/macos/dotfiles/bash_profile" "$(readlink "$HOME/.bash_profile")"

  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "second run exits 0" 0 "$RUN_STATUS"
  assert_contains "reports bashrc as set" "$RUN_STDOUT" "already set: $HOME/.bashrc"
  teardown
}

test_dotfile_from_moved_checkout_is_repointed() {
  setup
  _set_dock_correct
  ln -s "/old/checkout/macos/dotfiles/bashrc" "$HOME/.bashrc"
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "repoints bashrc" "$REPO_DIR/macos/dotfiles/bashrc" "$(readlink "$HOME/.bashrc")"
  teardown
}

test_existing_dotfile_changes_nothing() {
  setup
  printf 'mine\n' > "$HOME/.bash_profile"
  run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 1 when a dotfile exists" 1 "$RUN_STATUS"
  assert_contains "names the file" "$RUN_STDOUT" "$HOME/.bash_profile already exists"
  assert_eq "keeps the existing file" "mine" "$(cat "$HOME/.bash_profile")"
  assert_eq "links nothing else" ".bash_profile" "$(ls -A "$HOME")"
  assert_not_contains "writes no Dock default" "$(cat "$DEFAULTS_LOG")" "write"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  teardown
}

test_missing_brew_changes_nothing() {
  setup
  rm "$TEST_TMP/bin/brew"
  PATH="$TEST_TMP/bin:/usr/bin:/bin" run_capture "$REPO_DIR/macos/setup.sh"
  assert_status "exits 1 without Homebrew" 1 "$RUN_STATUS"
  assert_contains "reports Homebrew required" "$RUN_STDOUT" "Homebrew required"
  assert_not_contains "writes no Dock default" "$(cat "$DEFAULTS_LOG")" "write"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  teardown
}

test_dry_run_changes_nothing() {
  setup
  run_capture "$REPO_DIR/macos/setup.sh" --dry-run
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "previews the tile size" "$RUN_STDOUT" "would run defaults write com.apple.dock tilesize -int 48"
  assert_contains "previews the Dock restart" "$RUN_STDOUT" "would run killall Dock"
  assert_contains "previews the bash install" "$RUN_STDOUT" "would run brew install bash"
  assert_contains "previews the shells file edit" "$RUN_STDOUT" "would add $BREW_PREFIX/bin/bash to $SETUP_SHELLS_FILE"
  assert_contains "previews the shell switch" "$RUN_STDOUT" "would run chsh -s $BREW_PREFIX/bin/bash"
  assert_contains "previews the bashrc link" "$RUN_STDOUT" "would run ln -sfn $REPO_DIR/macos/dotfiles/bashrc $HOME/.bashrc"
  assert_eq "links nothing" "" "$(ls -A "$HOME")"
  assert_not_contains "writes no Dock default" "$(cat "$DEFAULTS_LOG")" "write"
  assert_eq "performs no action" "" "$(cat "$ACTION_LOG")"
  assert_eq "leaves the shells file alone" "/bin/bash
/bin/zsh" "$(cat "$SETUP_SHELLS_FILE")"
  teardown
}

main() {
  test_help
  test_invalid_option
  test_non_darwin_os
  test_rejects_root
  test_dock_applies_missing_settings
  test_dock_writes_only_drifted_settings
  test_dock_already_correct_changes_nothing
  test_shell_installs_registers_and_switches
  test_shell_already_registered_skips_tee
  test_shell_already_set_skips_chsh
  test_login_shell_read_failure_changes_nothing
  test_dotfiles_linked_to_checkout
  test_dotfile_from_moved_checkout_is_repointed
  test_existing_dotfile_changes_nothing
  test_missing_brew_changes_nothing
  test_dry_run_changes_nothing
  test_summary
}

main "$@"
