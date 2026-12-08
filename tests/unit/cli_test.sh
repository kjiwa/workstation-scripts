#!/bin/sh
# Unit tests for what every macos script does before running.
set -eu

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=../lib/harness.sh
. "$SCRIPT_DIR/../lib/harness.sh"

REPO_DIR="$(CDPATH='' cd "$SCRIPT_DIR/../.." && pwd)"
readonly REPO_DIR

test_runs_by_relative_path_with_cdpath_exported() {
  cd "$REPO_DIR"
  for _test_script in macos/*.sh; do
    run_capture env CDPATH="$REPO_DIR" "$_test_script" --help
    assert_status "$_test_script starts with CDPATH exported" 0 "$RUN_STATUS"
  done
}

main() {
  test_runs_by_relative_path_with_cdpath_exported
  test_summary
}

main "$@"
