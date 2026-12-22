#!/bin/sh
# Hermetic unit tests for bin/check.sh.
set -eu

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=../lib/harness.sh
. "$SCRIPT_DIR/../lib/harness.sh"

REPO_DIR="$(CDPATH='' cd "$SCRIPT_DIR/../.." && pwd)"
readonly REPO_DIR

# Runs a copy of bin/check.sh against a scratch repo so the recursive
# `tests/run.sh` step in check.sh's own main() does not re-invoke this suite.
_create_scratch_repo() {
  _create_scratch_repo_dir="$1"
  mkdir -p "$_create_scratch_repo_dir/bin" "$_create_scratch_repo_dir/tests"
  cp "$REPO_DIR/bin/check.sh" "$_create_scratch_repo_dir/bin/check.sh"
  chmod +x "$_create_scratch_repo_dir/bin/check.sh"

  cat <<'EOF' >"$_create_scratch_repo_dir/tests/run.sh"
#!/bin/sh
exit 0
EOF
  chmod +x "$_create_scratch_repo_dir/tests/run.sh"

  cat <<'EOF' >"$_create_scratch_repo_dir/bin/sample.sh"
#!/bin/sh
exit 0
EOF
  chmod +x "$_create_scratch_repo_dir/bin/sample.sh"
}

# Builds $TEST_TMP/path/ with symlinks to exactly the external commands
# bin/check.sh invokes, so shellcheck stays hidden regardless of where the
# host installs it.
_create_minimal_path() {
  _create_minimal_path_dir="$1"
  mkdir -p "$_create_minimal_path_dir"
  for _create_minimal_path_cmd in sh dirname find tail; do
    ln -s "$(command -v "$_create_minimal_path_cmd")" "$_create_minimal_path_dir/$_create_minimal_path_cmd"
  done
}

# Fails the listing for one name pattern. `-exec` calls pass through, so the
# lint step cannot mask the failure.
_create_failing_find() {
  _create_failing_find_dir="$1"
  _create_failing_find_pattern="$2"
  _create_failing_find_real="$(command -v find)"
  # Writing through the symlink would target the real find.
  rm "$_create_failing_find_dir/find"
  cat <<EOF >"$_create_failing_find_dir/find"
#!/bin/sh
case " \$* " in
  *" -exec "*) ;;
  *" -name $_create_failing_find_pattern "*) exit 1 ;;
esac
exec "$_create_failing_find_real" "\$@"
EOF
  chmod +x "$_create_failing_find_dir/find"
}

setup() {
  setup_test_tmp
  _create_scratch_repo "$TEST_TMP/repo"
  _create_minimal_path "$TEST_TMP/path"
}

test_warns_when_shellcheck_missing() {
  setup
  run_capture env PATH="$TEST_TMP/path" "$TEST_TMP/repo/bin/check.sh"
  assert_status "still exits 0 when shellcheck is missing" 0 "$RUN_STATUS"
  assert_contains "warns that shellcheck is missing" "$RUN_STDOUT" "shellcheck not found"
  teardown
}

test_no_warning_when_shellcheck_present() {
  setup
  if command -v shellcheck >/dev/null 2>&1; then
    run_capture "$TEST_TMP/repo/bin/check.sh"
    assert_status "exits 0 when shellcheck is present" 0 "$RUN_STATUS"
    assert_not_contains "does not warn when shellcheck is present" "$RUN_STDOUT" "shellcheck not found"
  fi
  teardown
}

test_fails_on_non_executable_script() {
  setup
  printf '#!/bin/sh\nexit 0\n' >"$TEST_TMP/repo/bin/x.sh"
  run_capture env PATH="$TEST_TMP/path" "$TEST_TMP/repo/bin/check.sh"
  assert_status "exits 1 on a non-executable script" 1 "$RUN_STATUS"
  assert_contains "names the non-executable script" "$RUN_STDOUT" "Script is not executable: $TEST_TMP/repo/bin/x.sh"
  teardown
}

test_fails_on_markdown_without_trailing_newline() {
  setup
  printf 'no newline' >"$TEST_TMP/repo/notes.md"
  run_capture env PATH="$TEST_TMP/path" "$TEST_TMP/repo/bin/check.sh"
  assert_status "exits 1 on a missing trailing newline" 1 "$RUN_STATUS"
  assert_contains "names the markdown file" "$RUN_STDOUT" "Missing trailing newline: "
  teardown
}

test_fails_on_unreadable_markdown() {
  # Root reads a mode 000 file.
  [ "$(id -u)" -ne 0 ] || return 0
  setup
  printf 'text\n' >"$TEST_TMP/repo/notes.md"
  chmod 000 "$TEST_TMP/repo/notes.md"
  run_capture env PATH="$TEST_TMP/path" "$TEST_TMP/repo/bin/check.sh"
  assert_status "exits 1 on an unreadable markdown file" 1 "$RUN_STATUS"
  teardown
}

test_fails_on_dotfile_syntax_error() {
  setup
  mkdir -p "$TEST_TMP/repo/macos/dotfiles"
  printf 'if true; then\n' >"$TEST_TMP/repo/macos/dotfiles/bashrc"
  run_capture "$TEST_TMP/repo/bin/check.sh"
  assert_status "exits 1 on a dotfile syntax error" 1 "$RUN_STATUS"
  assert_contains "names the dotfile" "$RUN_STDOUT" "$TEST_TMP/repo/macos/dotfiles/bashrc"
  teardown
}

test_passes_valid_dotfile() {
  setup
  mkdir -p "$TEST_TMP/repo/macos/dotfiles"
  printf 'export A=1\n' >"$TEST_TMP/repo/macos/dotfiles/bashrc"
  run_capture "$TEST_TMP/repo/bin/check.sh"
  assert_status "exits 0 on a valid dotfile" 0 "$RUN_STATUS"
  teardown
}

test_fails_when_script_listing_fails() {
  setup
  _create_failing_find "$TEST_TMP/path" '*.sh'
  run_capture env PATH="$TEST_TMP/path" "$TEST_TMP/repo/bin/check.sh"
  assert_status "exits 1 when listing scripts fails" 1 "$RUN_STATUS"
  teardown
}

test_fails_when_markdown_listing_fails() {
  setup
  _create_failing_find "$TEST_TMP/path" '*.md'
  run_capture env PATH="$TEST_TMP/path" "$TEST_TMP/repo/bin/check.sh"
  assert_status "exits 1 when listing markdown fails" 1 "$RUN_STATUS"
  teardown
}

main() {
  test_warns_when_shellcheck_missing
  test_no_warning_when_shellcheck_present
  test_fails_on_non_executable_script
  test_fails_on_markdown_without_trailing_newline
  test_fails_on_unreadable_markdown
  test_fails_on_dotfile_syntax_error
  test_passes_valid_dotfile
  test_fails_when_script_listing_fails
  test_fails_when_markdown_listing_fails
  test_summary
}

main "$@"
