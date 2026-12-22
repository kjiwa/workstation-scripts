#!/bin/sh
# Repository consistency and validation check.
set -eu

REPO_DIR="$(CDPATH='' cd "$(dirname "$0")/.." && pwd)"
readonly REPO_DIR

_check_executables() {
  _check_executables_dir="$1"
  _check_executables_files=$(find "$_check_executables_dir" -name "*.sh" -not -path '*/.*' -not -path '*/lib/*') || exit 1
  while IFS= read -r _check_executables_file; do
    [ -n "$_check_executables_file" ] || continue
    if [ ! -x "$_check_executables_file" ]; then
      printf 'Script is not executable: %s\n' "$_check_executables_file" >&2
      exit 1
    fi
  done <<EOF
$_check_executables_files
EOF
}

_lint_scripts() {
  _lint_scripts_dir="$1"
  if command -v shellcheck >/dev/null 2>&1; then
    find "$_lint_scripts_dir" -name "*.sh" -not -path '*/.*' -exec shellcheck -s sh -x -P SCRIPTDIR {} +
  else
    printf 'warning: shellcheck not found; falling back to sh -n (syntax only, no lint checks)\n' >&2
    find "$_lint_scripts_dir" -name "*.sh" -not -path '*/.*' -exec sh -n {} +
  fi
}

_check_dotfiles() {
  _check_dotfiles_dir="$1"
  _check_dotfiles_files=$(find "$_check_dotfiles_dir" -path "$_check_dotfiles_dir/*/dotfiles/*" -type f -not -path "$_check_dotfiles_dir/.*") || exit 1
  while IFS= read -r _check_dotfiles_file; do
    [ -n "$_check_dotfiles_file" ] || continue
    if ! bash -n "$_check_dotfiles_file"; then
      printf 'Syntax error in dotfile: %s\n' "$_check_dotfiles_file" >&2
      exit 1
    fi
  done <<EOF
$_check_dotfiles_files
EOF
}

_check_markdown() {
  _check_markdown_dir="$1"
  _check_markdown_files=$(find "$_check_markdown_dir" -name "*.md" -not -path '*/.*') || exit 1
  while IFS= read -r _check_markdown_file; do
    [ -n "$_check_markdown_file" ] || continue
    _check_markdown_last=$(tail -c 1 "$_check_markdown_file") || exit 1
    if [ -n "$_check_markdown_last" ]; then
      printf 'Missing trailing newline: %s\n' "$_check_markdown_file" >&2
      exit 1
    fi
  done <<EOF
$_check_markdown_files
EOF
}

_run_tests() {
  _run_tests_dir="$1"
  "$_run_tests_dir/tests/run.sh"
}

main() {
  _check_executables "$REPO_DIR"
  _lint_scripts "$REPO_DIR"
  _check_dotfiles "$REPO_DIR"
  _check_markdown "$REPO_DIR"
  _run_tests "$REPO_DIR"
}

main "$@"
