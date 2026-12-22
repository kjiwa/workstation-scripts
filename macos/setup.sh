#!/bin/sh
set -eu

# shellcheck source=lib/cli.sh
. "$(CDPATH='' cd "$(dirname "$0")" && pwd -P)/lib/cli.sh"

readonly DOCK_DOMAIN="com.apple.dock"
DOTFILES_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd -P)/dotfiles"
readonly DOTFILES_DIR
readonly DOTFILES="bashrc bash_profile"
# Overridable so the tests need not touch /etc/shells.
readonly SHELLS_FILE="${SETUP_SHELLS_FILE:-/etc/shells}"

_dry_run=0
_dock_changed=0
_brew_bash=""
_login_shell=""

_usage() {
  cat <<EOF
Usage: $PROGRAM [-h|--help] [-n|--dry-run]

Configure macOS: lock the Dock size, link the bash dotfiles, and make Homebrew
bash the login shell.

Options:
  -n, --dry-run  Print each action as 'would run <command>' and change
                 nothing.
  -h, --help     Show this help message and exit.

Behavior:
  - Sets the Dock tile size to 48, turns magnification off, and sets
    size-immutable so dragging the Dock separator cannot resize it. Restarts
    the Dock only if a setting changed.
  - Symlinks ~/.bashrc and ~/.bash_profile to macos/dotfiles in this checkout.
    Fails before changing anything if either already exists as something
    else.
  - Installs bash with Homebrew if missing, adds it to /etc/shells, and makes
    it the login shell with chsh.
  - Skips every setting that already has the wanted value.
  - Runs as the unprivileged user; rejects running as root. Prompts for sudo
    only to edit /etc/shells.
  - Requires macOS and Homebrew.
EOF
}

_run() {
  if [ "$_dry_run" -eq 1 ]; then
    printf 'would run %s\n' "$*"
    return 0
  fi
  printf 'running %s\n' "$*"
  "$@" || _die "command failed: $*"
}

# $1 key, $2 defaults type flag, $3 value as given to defaults write.
_set_dock_default() {
  _set_dock_default_key="$1"
  _set_dock_default_type="$2"
  _set_dock_default_value="$3"
  case "$_set_dock_default_value" in
    true) _set_dock_default_wanted=1 ;;
    false) _set_dock_default_wanted=0 ;;
    *) _set_dock_default_wanted="$_set_dock_default_value" ;;
  esac
  _set_dock_default_current="$(defaults read "$DOCK_DOMAIN" "$_set_dock_default_key" 2>/dev/null || true)"
  if [ "$_set_dock_default_current" = "$_set_dock_default_wanted" ]; then
    printf 'already set: dock %s\n' "$_set_dock_default_key"
    return 0
  fi
  _run defaults write "$DOCK_DOMAIN" "$_set_dock_default_key" "$_set_dock_default_type" "$_set_dock_default_value"
  _dock_changed=1
}

_configure_dock() {
  _set_dock_default tilesize -int 48
  _set_dock_default magnification -bool false
  _set_dock_default size-immutable -bool true
  if [ "$_dock_changed" -eq 1 ]; then
    _run killall Dock
  fi
}

_dotfile_linked() {
  [ -L "$2" ] && [ "$(readlink "$2")" = "$1" ]
}

# A link into another checkout of this repository, which a rerun repoints.
_dotfile_stale() {
  [ -L "$2" ] || return 1
  case "$(readlink "$2")" in
    */macos/dotfiles/"$1") return 0 ;;
    *) return 1 ;;
  esac
}

_check_dotfile_targets() {
  for _check_dotfile_targets_name in $DOTFILES; do
    _check_dotfile_targets_src="$DOTFILES_DIR/$_check_dotfile_targets_name"
    _check_dotfile_targets_dest="$HOME/.$_check_dotfile_targets_name"
    if _dotfile_linked "$_check_dotfile_targets_src" "$_check_dotfile_targets_dest" ||
      _dotfile_stale "$_check_dotfile_targets_name" "$_check_dotfile_targets_dest"; then
      continue
    fi
    if [ -e "$_check_dotfile_targets_dest" ] || [ -L "$_check_dotfile_targets_dest" ]; then
      _die "$_check_dotfile_targets_dest already exists; move it aside and rerun"
    fi
  done
}

_link_dotfiles() {
  for _link_dotfiles_name in $DOTFILES; do
    _link_dotfiles_src="$DOTFILES_DIR/$_link_dotfiles_name"
    _link_dotfiles_dest="$HOME/.$_link_dotfiles_name"
    if _dotfile_linked "$_link_dotfiles_src" "$_link_dotfiles_dest"; then
      printf 'already set: %s\n' "$_link_dotfiles_dest"
      continue
    fi
    _run ln -sfn "$_link_dotfiles_src" "$_link_dotfiles_dest"
  done
}

_find_brew_bash() {
  command -v brew >/dev/null 2>&1 || _die "Homebrew required"
  _find_brew_bash_prefix="$(brew --prefix)" || _die "brew --prefix failed"
  _brew_bash="$_find_brew_bash_prefix/bin/bash"
  if [ ! -x "$_brew_bash" ]; then
    _run brew install bash
  fi
}

_register_shell() {
  if grep -Fqx "$_brew_bash" "$SHELLS_FILE"; then
    printf 'already set: %s lists %s\n' "$SHELLS_FILE" "$_brew_bash"
    return 0
  fi
  if [ "$_dry_run" -eq 1 ]; then
    printf 'would add %s to %s\n' "$_brew_bash" "$SHELLS_FILE"
    return 0
  fi
  printf 'adding %s to %s\n' "$_brew_bash" "$SHELLS_FILE"
  printf '%s\n' "$_brew_bash" | sudo tee -a "$SHELLS_FILE" >/dev/null ||
    _die "failed to add $_brew_bash to $SHELLS_FILE"
}

_read_login_shell() {
  _read_login_shell_record="$(dscl . -read "/Users/$(id -un)" UserShell)" || _die "failed to read the login shell"
  _login_shell="$(printf '%s\n' "$_read_login_shell_record" | awk '{print $2}')"
}

_configure_shell() {
  _register_shell
  _read_login_shell
  if [ "$_login_shell" = "$_brew_bash" ]; then
    printf 'already set: login shell %s\n' "$_brew_bash"
    return 0
  fi
  _run chsh -s "$_brew_bash"
  [ "$_dry_run" -eq 1 ] ||
    printf 'New login shells use %s; log out and back in for GUI apps.\n' "$_brew_bash"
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
  _check_dotfile_targets
  _find_brew_bash
  _configure_dock
  _link_dotfiles
  _configure_shell
}

main "$@"
