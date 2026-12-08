#!/bin/sh
# Hermetic unit tests for macos/prune-caches.sh using mock binaries and temp trees.
set -eu

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=../lib/harness.sh
. "$SCRIPT_DIR/../lib/harness.sh"

REPO_DIR="$(CDPATH='' cd "$SCRIPT_DIR/../.." && pwd)"
readonly REPO_DIR
readonly OLD_STAMP="202001010000"

_create_mock_tool() {
  _create_mock_tool_dir="$1"
  _create_mock_tool_name="$2"
  cat <<'MOCK' >"$_create_mock_tool_dir/$_create_mock_tool_name"
#!/bin/sh
set -eu
printf '%s %s\n' "$(basename "$0")" "$*" >> "$TOOL_LOG"
if [ "$(basename "$0")" = "uv" ] && [ -n "${MOCK_UV_ERROR:-}" ]; then
  printf '%s\n' "$MOCK_UV_ERROR" >&2
  exit 2
fi
if [ "$(basename "$0")" = "docker" ] && [ "${1:-}" = "info" ]; then
  exit "${MOCK_DOCKER_INFO_EXIT:-0}"
fi
if [ "$(basename "$0")" = "docker" ] && [ "${1:-}" = "context" ]; then
  printf '%s\n' "$MOCK_DOCKER_CONTEXT_HOST"
fi
if [ "$(basename "$0")" = "launchctl" ] && [ "${1:-}" = "bootout" ]; then
  exit "${MOCK_BOOTOUT_EXIT:-0}"
fi
if [ "$(basename "$0")" = "plutil" ]; then
  exit "${MOCK_PLUTIL_EXIT:-0}"
fi
if [ "$(basename "$0")" = "${MOCK_FAIL_TOOL:-}" ]; then
  exit 1
fi
exit 0
MOCK
  chmod +x "$_create_mock_tool_dir/$_create_mock_tool_name"
}

_create_mock_df() {
  cat <<'MOCK' >"$1/df"
#!/bin/sh
set -eu
[ "${MOCK_DF_EXIT:-0}" -eq 0 ] || exit "$MOCK_DF_EXIT"
printf 'Filesystem Size Used Avail Capacity iused ifree %%iused Mounted on\n'
printf '/dev/disk3s5 228Gi 100Gi 100Gi %s%% 1 2 1%% /System/Volumes/Data\n' "${MOCK_DF_PERCENT:-50}"
MOCK
  chmod +x "$1/df"
}

_age() {
  find "$1" -exec touch -h -t "$OLD_STAMP" {} +
}

_age_days() {
  _age_days_stamp="$(date -v-"$2"d +%Y%m%d%H%M 2>/dev/null || date -d "$2 days ago" +%Y%m%d%H%M)"
  find "$1" -exec touch -h -t "$_age_days_stamp" {} +
}

_make_caches() {
  mkdir -p "$HOME/.npm" "$HOME/.cache/uv" "$HOME/.cache/pre-commit" \
    "$HOME/Library/Caches/go-build" "$HOME/Library/Caches/pip/http" \
    "$PRUNE_SANDBOX_CACHE_DIR/npm-cache" "$PRUNE_SANDBOX_CACHE_DIR/uv-cache"
  : > "$HOME/Library/Caches/pip/http/entry"
}

_make_snapshot_link() {
  _make_snapshot_link_repo="$1"
  _make_snapshot_link_path="$2"
  _make_snapshot_link_target="$3"
  mkdir -p "$(dirname "$_make_snapshot_link_repo/snapshots/$_make_snapshot_link_path")" "$_make_snapshot_link_repo/blobs"
  : > "$_make_snapshot_link_repo/blobs/${_make_snapshot_link_target##*/}"
  ln -s "$_make_snapshot_link_target" "$_make_snapshot_link_repo/snapshots/$_make_snapshot_link_path"
}

_make_hf_repo() {
  _make_hf_repo_dir="$HOME/.cache/huggingface/hub/models--org--name"
  _make_snapshot_link "$_make_hf_repo_dir" superseded/file ../../blobs/superseded-blob
  _make_snapshot_link "$_make_hf_repo_dir" newest/file ../../blobs/newest-blob
  _make_snapshot_link "$_make_hf_repo_dir" newest/a/b/deep ../../../../blobs/nested-blob
  _make_snapshot_link "$_make_hf_repo_dir" main-ref/file ../../blobs/main-blob
  _make_snapshot_link "$_make_hf_repo_dir" pr-ref/file ../../blobs/pr-blob
  mkdir -p "$_make_hf_repo_dir/refs/pr"
  printf 'main-ref' > "$_make_hf_repo_dir/refs/main"
  printf 'pr-ref' > "$_make_hf_repo_dir/refs/pr/1"
  : > "$_make_hf_repo_dir/blobs/orphan-blob"
  : > "$_make_hf_repo_dir/blobs/partial.incomplete"
  _age "$_make_hf_repo_dir"
  touch -t 202101010000 "$_make_hf_repo_dir/snapshots/newest"
  : > "$_make_hf_repo_dir/blobs/downloading-blob"
}

_make_vscode() {
  mkdir -p "$HOME/.vscode/extensions/old.one-1" "$HOME/.vscode/extensions/old.two-1" "$HOME/.vscode/extensions/kept-1"
  printf '%s\n' '{"old.one-1":true,"old.two-1":true,"gone-1":true,"":true,".":true,"..":true,"kept-1/../kept-1":true}' \
    > "$HOME/.vscode/extensions/.obsolete"
  for _make_vscode_dir in logs CachedExtensionVSIXs; do
    mkdir -p "$HOME/Library/Application Support/Code/$_make_vscode_dir/stale" "$HOME/Library/Application Support/Code/$_make_vscode_dir/fresh"
    _age_days "$HOME/Library/Application Support/Code/$_make_vscode_dir/stale" 3
  done
}

_make_provider() {
  mkdir -p "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/$1/$2/$3/darwin_arm64"
  : > "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/$1/$2/$3/darwin_arm64/terraform-provider-$2"
}

_make_lock() {
  mkdir -p "$PRUNE_SRC_DIRS/$1"
  cat <<LOCK >"$PRUNE_SRC_DIRS/$1/.terraform.lock.hcl"
provider "registry.terraform.io/$2/$3" {
  version     = "$4"
  constraints = "$4"
  hashes = [
    "h1:abc",
  ]
}
LOCK
}

setup() {
  setup_test_tmp
  export TOOL_LOG="$TEST_TMP/tool.log"
  export UNAME_OS="Darwin"
  export MOCK_DOCKER_INFO_EXIT=0
  export MOCK_DOCKER_CONTEXT_HOST="unix:///var/run/docker.sock"
  unset DOCKER_HOST XPC_SERVICE_NAME
  unset HF_HUB_CACHE npm_config_cache UV_CACHE_DIR GOCACHE PIP_CACHE_DIR PRE_COMMIT_HOME XDG_CACHE_HOME
  export MOCK_FAIL_TOOL=""
  export MOCK_DF_EXIT=0
  export MOCK_DF_PERCENT=50
  export MOCK_BOOTOUT_EXIT=0
  export MOCK_PLUTIL_EXIT=0
  export HOME="$TEST_TMP/home"
  export TF_PLUGIN_CACHE_DIR="$TEST_TMP/plugin-cache"
  export PRUNE_SRC_DIRS="$TEST_TMP/src"
  export PRUNE_CLAUDE_TMP_DIR="$TEST_TMP/claude"
  export PRUNE_SANDBOX_CACHE_DIR="$TEST_TMP/sandbox"
  mkdir -p "$HOME" "$TF_PLUGIN_CACHE_DIR" "$PRUNE_SRC_DIRS" "$PRUNE_CLAUDE_TMP_DIR" "$TEST_TMP/bin"
  : > "$TOOL_LOG"

  create_mock_uname "$TEST_TMP/bin"
  _create_mock_df "$TEST_TMP/bin"
  for _setup_tool in brew uv npm go pip3 pre-commit docker launchctl plutil osascript; do
    _create_mock_tool "$TEST_TMP/bin" "$_setup_tool"
  done

  export PATH="$TEST_TMP/bin:$PATH"
}

_exists() {
  if [ -e "$1" ] || [ -L "$1" ]; then echo yes; else echo no; fi
}

test_help_and_invalid_option() {
  setup
  run_capture "$REPO_DIR/macos/prune-caches.sh" --help
  assert_status "exits 0 on --help" 0 "$RUN_STATUS"
  assert_contains "shows usage" "$RUN_STDOUT" "Usage: prune-caches.sh"
  assert_contains "documents dry-run" "$RUN_STDOUT" "--dry-run"
  assert_contains "documents install-agent" "$RUN_STDOUT" "--install-agent"
  run_capture "$REPO_DIR/macos/prune-caches.sh" -x
  assert_status "exits 1 on invalid option" 1 "$RUN_STATUS"
  assert_contains "shows usage on invalid option" "$RUN_STDOUT" "Usage: prune-caches.sh"
  teardown
}

test_non_darwin_os() {
  setup
  UNAME_OS="Linux"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 1 on non-Darwin OS" 1 "$RUN_STATUS"
  assert_contains "reports macOS required" "$RUN_STDOUT" "macOS (Darwin) required"
  teardown
}

test_runs_tool_prunes() {
  setup
  _make_caches
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  _test_log="$(cat "$TOOL_LOG")"
  assert_eq "runs cache commands in order" "brew cleanup --prune=all
npm cache clean --force
uv cache clean --cache-dir $HOME/.cache/uv
pip3 cache purge
pre-commit gc
npm cache clean --force --cache $PRUNE_SANDBOX_CACHE_DIR/npm-cache
uv cache clean --cache-dir $PRUNE_SANDBOX_CACHE_DIR/uv-cache" "$(grep -E '^(brew|npm|uv|go|pip3|pre-commit) ' "$TOOL_LOG")"
  assert_contains "runs docker image prune" "$_test_log" "docker image prune -a -f --filter until=168h"
  assert_eq "prunes anonymous volumes only" "docker volume prune -f" "$(grep '^docker volume' "$TOOL_LOG")"
  assert_contains "runs docker builder prune" "$_test_log" "docker builder prune -f"
  teardown
}

test_docker_daemon_unreachable_is_skipped() {
  setup
  MOCK_DOCKER_INFO_EXIT=1
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports daemon unreachable" "$RUN_STDOUT" "daemon unreachable"
  assert_not_contains "does not prune images" "$(cat "$TOOL_LOG")" "docker image prune"
  assert_not_contains "does not prune volumes" "$(cat "$TOOL_LOG")" "docker volume prune"
  teardown
}

test_docker_remote_daemon_is_skipped() {
  setup
  MOCK_DOCKER_CONTEXT_HOST="ssh://user@example.com"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports remote daemon" "$RUN_STDOUT" "skipping docker: remote daemon ssh://user@example.com"
  assert_not_contains "does not prune a remote context" "$(cat "$TOOL_LOG")" "prune -"
  MOCK_DOCKER_CONTEXT_HOST="unix:///var/run/docker.sock"
  export DOCKER_HOST="tcp://example.com:2375"
  : > "$TOOL_LOG"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_contains "honours DOCKER_HOST" "$RUN_STDOUT" "skipping docker: remote daemon tcp://example.com:2375"
  assert_not_contains "does not prune a remote host" "$(cat "$TOOL_LOG")" "docker image prune"
  unset DOCKER_HOST
  teardown
}

test_absent_caches_are_skipped_quietly() {
  setup
  mkdir -p "$HOME/Library/Caches/pip"
  : > "$HOME/Library/Caches/pip/selfcheck.json"
  mkdir -p "$HOME/Library/Caches/pip/selfcheck"
  : > "$HOME/Library/Caches/pip/selfcheck/0123abcd"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "runs no cache commands" "brew cleanup --prune=all" "$(grep -E '^(brew|npm|uv|go|pip3|pre-commit) ' "$TOOL_LOG")"
  assert_not_contains "does not report skipped caches" "$RUN_STDOUT" "skipping npm"
  teardown
}

test_failed_wipe_fails_the_run() {
  setup
  _make_caches
  MOCK_FAIL_TOOL=pip3
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 1" 1 "$RUN_STATUS"
  assert_contains "reports the failed command" "$RUN_STDOUT" "command failed: pip3 cache purge"
  assert_contains "runs later steps" "$(cat "$TOOL_LOG")" "pre-commit gc"
  teardown
}

test_busy_uv_cache_is_skipped() {
  setup
  _make_caches
  MOCK_UV_ERROR="error: Timeout (30s) when waiting for lock"
  export MOCK_UV_ERROR
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports the busy cache" "$RUN_STDOUT" "skipping uv cache in use: $HOME/.cache/uv"
  MOCK_UV_ERROR="error: disk on fire"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 1 on other uv errors" 1 "$RUN_STATUS"
  unset MOCK_UV_ERROR
  teardown
}

test_build_caches_are_removed() {
  setup
  mkdir -p "$HOME/Library/Caches/esphome/build" "$HOME/Library/Caches/go-build" "$HOME/.npm/_npx/old" "$HOME/.npm/_npx/new"
  _age "$HOME/.npm/_npx/old"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "removes esphome cache" no "$(_exists "$HOME/Library/Caches/esphome")"
  assert_eq "removes go build cache" no "$(_exists "$HOME/Library/Caches/go-build")"
  assert_eq "removes stale npx install" no "$(_exists "$HOME/.npm/_npx/old")"
  assert_eq "keeps recent npx install" yes "$(_exists "$HOME/.npm/_npx/new")"
  teardown
}

test_huggingface_keeps_ref_and_newest_snapshots() {
  setup
  _make_hf_repo
  _test_repo="$HOME/.cache/huggingface/hub/models--org--name"
  _test_bare="$HOME/.cache/huggingface/hub/datasets--org--bare"
  _test_empty="$HOME/.cache/huggingface/hub/datasets--org--empty"
  mkdir -p "$_test_bare/blobs" "$_test_empty/blobs" "$_test_empty/snapshots"
  : > "$_test_bare/blobs/blob"
  : > "$_test_empty/blobs/blob"
  _age "$_test_bare"
  _age "$_test_empty"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "removes superseded snapshot" no "$(_exists "$_test_repo/snapshots/superseded")"
  assert_eq "keeps newest snapshot" yes "$(_exists "$_test_repo/snapshots/newest/a/b/deep")"
  assert_eq "keeps main ref snapshot" yes "$(_exists "$_test_repo/snapshots/main-ref")"
  assert_eq "keeps nested ref snapshot" yes "$(_exists "$_test_repo/snapshots/pr-ref")"
  for _test_blob in newest-blob nested-blob main-blob pr-blob downloading-blob; do
    assert_eq "keeps $_test_blob" yes "$(_exists "$_test_repo/blobs/$_test_blob")"
  done
  for _test_blob in superseded-blob orphan-blob partial.incomplete; do
    assert_eq "removes $_test_blob" no "$(_exists "$_test_repo/blobs/$_test_blob")"
  done
  assert_eq "leaves a repo without snapshots dir" yes "$(_exists "$_test_bare/blobs/blob")"
  assert_eq "leaves a repo with no snapshots" yes "$(_exists "$_test_empty/blobs/blob")"
  teardown
}

test_huggingface_honours_hub_cache_variable() {
  setup
  export HF_HUB_CACHE="$TEST_TMP/hub"
  _make_snapshot_link "$HF_HUB_CACHE/models--org--name" old/file ../../blobs/old-blob
  _make_snapshot_link "$HF_HUB_CACHE/models--org--name" new/file ../../blobs/new-blob
  _age "$HF_HUB_CACHE"
  touch -t 202101010000 "$HF_HUB_CACHE/models--org--name/snapshots/new"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_eq "prunes the configured hub" no "$(_exists "$HF_HUB_CACHE/models--org--name/snapshots/old")"
  assert_eq "keeps its newest snapshot" yes "$(_exists "$HF_HUB_CACHE/models--org--name/snapshots/new")"
  unset HF_HUB_CACHE
  teardown
}

test_vscode_removes_obsolete_and_stale() {
  setup
  _make_vscode
  _test_code="$HOME/Library/Application Support/Code"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "removes first obsolete extension" no "$(_exists "$HOME/.vscode/extensions/old.one-1")"
  assert_eq "removes second obsolete extension" no "$(_exists "$HOME/.vscode/extensions/old.two-1")"
  assert_eq "keeps other extensions" yes "$(_exists "$HOME/.vscode/extensions/kept-1")"
  assert_eq "keeps the .obsolete file" yes "$(_exists "$HOME/.vscode/extensions/.obsolete")"
  for _test_dir in logs CachedExtensionVSIXs; do
    assert_eq "removes stale $_test_dir child" no "$(_exists "$_test_code/$_test_dir/stale")"
    assert_eq "keeps fresh $_test_dir child" yes "$(_exists "$_test_code/$_test_dir/fresh")"
  done
  teardown
}

test_vscode_bad_obsolete_warns() {
  setup
  mkdir -p "$HOME/.vscode/extensions/kept-1"
  for _test_content in 'not json' ''; do
    printf '%s' "$_test_content" > "$HOME/.vscode/extensions/.obsolete"
    run_capture "$REPO_DIR/macos/prune-caches.sh"
    assert_status "exits 0 on [$_test_content]" 0 "$RUN_STATUS"
    assert_contains "warns on [$_test_content]" "$RUN_STDOUT" "cannot read $HOME/.vscode/extensions/.obsolete"
    assert_eq "keeps extensions on [$_test_content]" yes "$(_exists "$HOME/.vscode/extensions/kept-1")"
  done
  teardown
}

test_disk_check_notifies_at_threshold() {
  setup
  MOCK_DF_PERCENT=79
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0 below threshold" 0 "$RUN_STATUS"
  assert_contains "logs disk usage" "$RUN_STDOUT" "/System/Volumes/Data"
  assert_not_contains "stays silent below threshold" "$(cat "$TOOL_LOG")" "osascript"
  MOCK_DF_PERCENT=80
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0 at threshold" 0 "$RUN_STATUS"
  assert_contains "notifies at threshold" "$(cat "$TOOL_LOG")" "osascript -e display notification"
  : > "$TOOL_LOG"
  MOCK_DF_PERCENT=95
  run_capture "$REPO_DIR/macos/prune-caches.sh" --dry-run
  assert_contains "dry run reports the notification" "$RUN_STDOUT" "would run osascript"
  assert_not_contains "dry run shows no notification" "$(cat "$TOOL_LOG")" "osascript"
  teardown
}

test_disk_check_read_failure_is_an_error() {
  setup
  MOCK_DF_EXIT=1
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 1" 1 "$RUN_STATUS"
  assert_contains "reports unreadable disk usage" "$RUN_STDOUT" "cannot read disk usage"
  assert_not_contains "does not notify" "$(cat "$TOOL_LOG")" "osascript"
  teardown
}

_make_core_path() {
  mkdir -p "$TEST_TMP/core"
  for _core_tool in uname id basename dirname du awk find head grep sed rm rmdir mkdir cat sleep sort ls readlink; do
    ln -sf "$(command -v "$_core_tool")" "$TEST_TMP/core/$_core_tool"
  done
}

test_missing_tools_are_skipped() {
  setup
  _make_caches
  _make_vscode
  for _test_tool in brew uv npm pip3 pre-commit docker; do
    rm -f "$TEST_TMP/bin/$_test_tool"
  done
  _make_core_path
  PATH="$TEST_TMP/bin:$TEST_TMP/core"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0 with tools missing" 0 "$RUN_STATUS"
  assert_contains "reports brew missing" "$RUN_STDOUT" "skipping brew: not found"
  assert_contains "reports uv missing" "$RUN_STDOUT" "skipping uv: not found"
  assert_contains "reports npm missing" "$RUN_STDOUT" "skipping npm: not found"
  assert_contains "reports docker missing" "$RUN_STDOUT" "skipping docker: not found"
  assert_contains "reports pip3 missing" "$RUN_STDOUT" "skipping pip3: not found"
  assert_contains "reports pre-commit missing" "$RUN_STDOUT" "skipping pre-commit: not found"
  assert_contains "reports jq missing" "$RUN_STDOUT" "skipping jq: not found"
  assert_eq "keeps extensions without jq" yes "$(_exists "$HOME/.vscode/extensions/old.one-1")"
  teardown
}

test_terraform_prunes_unpinned_and_symlinks() {
  setup
  _make_provider hashicorp aws 6.72.0
  _make_provider hashicorp aws 6.60.0
  _make_provider hashicorp google 1.0.0
  _make_provider hashicorp random 3.0.0
  _make_lock repo-a hashicorp aws 6.72.0
  _make_lock repo-b hashicorp random 3.0.0
  mkdir -p "$TEST_TMP/target"
  mkdir -p "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.99.0"
  ln -s "$TEST_TMP/target" "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.99.0/darwin_arm64"
  ln -s "$TEST_TMP/target" "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.98.0"

  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  _test_aws="$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws"
  assert_eq "keeps pinned aws version" yes "$(_exists "$_test_aws/6.72.0")"
  assert_eq "keeps version pinned by another repo" yes "$(_exists "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/random/3.0.0")"
  assert_eq "removes unpinned aws version" no "$(_exists "$_test_aws/6.60.0")"
  assert_eq "removes unpinned provider version" no "$(_exists "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/google/1.0.0")"
  assert_eq "removes empty provider dir" no "$(_exists "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/google")"
  assert_eq "removes top-level symlink entry" no "$(_exists "$_test_aws/6.98.0")"
  assert_eq "removes nested symlink entry" no "$(_exists "$_test_aws/6.99.0/darwin_arm64")"
  assert_eq "does not follow symlinks" yes "$(_exists "$TEST_TMP/target")"
  teardown
}

test_terraform_skipped_when_source_dir_missing() {
  setup
  _make_provider hashicorp aws 6.60.0
  PRUNE_SRC_DIRS="$TEST_TMP/nonexistent"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports missing source dir" "$RUN_STDOUT" "source directory not found"
  assert_eq "keeps everything" yes "$(_exists "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.60.0")"
  teardown
}

test_terraform_skipped_when_no_lock_files() {
  setup
  _make_provider hashicorp aws 6.60.0
  mkdir -p "$TEST_TMP/emptysrc"
  PRUNE_SRC_DIRS="$TEST_TMP/emptysrc"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports no lock files" "$RUN_STDOUT" "no .terraform.lock.hcl found"
  assert_eq "keeps everything" yes "$(_exists "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.60.0")"
  teardown
}

test_unreadable_terraform_cache_fails_the_run() {
  # Root reads a mode 000 directory.
  [ "$(id -u)" -ne 0 ] || return 0
  setup
  _make_provider hashicorp aws 6.60.0
  _make_lock repo-a hashicorp aws 6.72.0
  mkdir -p "$TF_PLUGIN_CACHE_DIR/locked"
  ln -s /nonexistent "$TF_PLUGIN_CACHE_DIR/dangling"
  chmod 000 "$TF_PLUGIN_CACHE_DIR/locked"
  run_capture "$REPO_DIR/macos/prune-caches.sh"
  chmod 700 "$TF_PLUGIN_CACHE_DIR/locked"
  assert_status "exits 1" 1 "$RUN_STATUS"
  assert_contains "reports the unreadable cache" "$RUN_STDOUT" "cannot list symlinks under $TF_PLUGIN_CACHE_DIR"
  assert_eq "still removes the listed symlinks" no "$(_exists "$TF_PLUGIN_CACHE_DIR/dangling")"
  assert_eq "still prunes unpinned versions" no "$(_exists "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.60.0")"
  teardown
}

test_claude_tmp_prune() {
  setup
  _test_root="$PRUNE_CLAUDE_TMP_DIR"
  mkdir -p "$_test_root/-proj/stale/sub" "$_test_root/-proj/recent-deep/a/b" "$_test_root/-gone/stale"
  : > "$_test_root/-proj/stale/sub/f"
  : > "$_test_root/-proj/recent-deep/a/b/old"
  : > "$_test_root/-gone/stale/f"
  : > "$_test_root/loose-old"
  : > "$_test_root/loose-new"
  mkdir -p "$_test_root/loosedir-old" "$_test_root/bash-edit-diff" "$_test_root/plugin-tool-staging"
  : > "$_test_root/loosedir-old/f"
  : > "$_test_root/bash-edit-diff/f"
  : > "$_test_root/plugin-tool-staging/f"
  mkdir -p "$TEST_TMP/outside"
  : > "$TEST_TMP/outside/new"
  ln -s "$TEST_TMP/outside" "$_test_root/-proj/stale/link"
  _age "$_test_root/-proj/stale"
  _age "$_test_root/-gone"
  _age "$_test_root/loose-old"
  _age "$_test_root/loosedir-old"
  _age "$_test_root/bash-edit-diff"
  _age "$_test_root/plugin-tool-staging"
  _age "$_test_root/-proj/recent-deep"
  : > "$_test_root/-proj/recent-deep/a/b/new"
  mkdir -p "$_test_root/s/stale/scratchpad" "$_test_root/s/fresh/scratchpad" "$_test_root/three-days" "$_test_root/one-day"
  _age "$_test_root/s/stale"
  _age_days "$_test_root/three-days" 3
  _age_days "$_test_root/one-day" 1

  run_capture "$REPO_DIR/macos/prune-caches.sh"
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "removes stale session" no "$(_exists "$_test_root/-proj/stale")"
  assert_eq "keeps session with recent deep file" yes "$(_exists "$_test_root/-proj/recent-deep/a/b/new")"
  assert_eq "removes empty project dir" no "$(_exists "$_test_root/-gone")"
  assert_eq "keeps project dir with live sessions" yes "$(_exists "$_test_root/-proj")"
  assert_eq "removes stale loose file" no "$(_exists "$_test_root/loose-old")"
  assert_eq "keeps recent loose file" yes "$(_exists "$_test_root/loose-new")"
  assert_eq "removes stale loose dir" no "$(_exists "$_test_root/loosedir-old")"
  assert_eq "keeps bash-edit-diff" yes "$(_exists "$_test_root/bash-edit-diff/f")"
  assert_eq "keeps plugin-tool-staging" yes "$(_exists "$_test_root/plugin-tool-staging/f")"
  assert_eq "does not follow symlinks" yes "$(_exists "$TEST_TMP/outside/new")"
  assert_eq "removes stale scratchpad" no "$(_exists "$_test_root/s/stale")"
  assert_eq "keeps fresh scratchpad" yes "$(_exists "$_test_root/s/fresh")"
  assert_eq "removes an entry 3 days old" no "$(_exists "$_test_root/three-days")"
  assert_eq "keeps an entry 1 day old" yes "$(_exists "$_test_root/one-day")"
  teardown
}

test_dry_run_changes_nothing() {
  setup
  _make_provider hashicorp aws 6.60.0
  _make_lock repo-a hashicorp aws 6.72.0
  ln -s "$TEST_TMP" "$TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.98.0"
  mkdir -p "$PRUNE_CLAUDE_TMP_DIR/-proj/stale"
  : > "$PRUNE_CLAUDE_TMP_DIR/-proj/stale/f"
  : > "$PRUNE_CLAUDE_TMP_DIR/loose-old"
  _age "$PRUNE_CLAUDE_TMP_DIR/-proj/stale"
  _age "$PRUNE_CLAUDE_TMP_DIR/loose-old"
  mkdir -p "$PRUNE_CLAUDE_TMP_DIR/s/stale" "$HOME/Library/Caches/esphome"
  _age "$PRUNE_CLAUDE_TMP_DIR/s/stale"
  _make_caches
  _make_hf_repo
  _make_vscode
  _test_before="$(find "$TF_PLUGIN_CACHE_DIR" "$PRUNE_CLAUDE_TMP_DIR" "$HOME" "$PRUNE_SANDBOX_CACHE_DIR" | sort)"

  run_capture "$REPO_DIR/macos/prune-caches.sh" --dry-run
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports unpinned version" "$RUN_STDOUT" "would remove $TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.60.0"
  assert_contains "reports symlink" "$RUN_STDOUT" "would remove $TF_PLUGIN_CACHE_DIR/registry.terraform.io/hashicorp/aws/6.98.0"
  assert_contains "reports stale session" "$RUN_STDOUT" "would remove $PRUNE_CLAUDE_TMP_DIR/-proj/stale"
  assert_contains "reports stale loose file" "$RUN_STDOUT" "would remove $PRUNE_CLAUDE_TMP_DIR/loose-old"
  assert_contains "reports tool commands" "$RUN_STDOUT" "would run brew cleanup --prune=all"
  assert_contains "reports stale scratchpad" "$RUN_STDOUT" "would remove $PRUNE_CLAUDE_TMP_DIR/s/stale"
  assert_contains "reports esphome cache" "$RUN_STDOUT" "would remove $HOME/Library/Caches/esphome"
  assert_contains "reports superseded snapshot" "$RUN_STDOUT" "would remove $HOME/.cache/huggingface/hub/models--org--name/snapshots/superseded"
  assert_contains "reports orphaned blob" "$RUN_STDOUT" "would remove $HOME/.cache/huggingface/hub/models--org--name/blobs/superseded-blob"
  assert_contains "reports obsolete extension" "$RUN_STDOUT" "would remove $HOME/.vscode/extensions/old.one-1"
  assert_eq "tree unchanged" "$_test_before" "$(find "$TF_PLUGIN_CACHE_DIR" "$PRUNE_CLAUDE_TMP_DIR" "$HOME" "$PRUNE_SANDBOX_CACHE_DIR" | sort)"
  assert_eq "runs only the read-only docker probes" "docker context inspect --format {{.Endpoints.docker.Host}}
docker info" "$(cat "$TOOL_LOG")"
  teardown
}

# macOS sh overrides an exported XPC_SERVICE_NAME in its children; env passes it through.
_run_as_agent() {
  run_capture env XPC_SERVICE_NAME=local.workstation-scripts.prune-caches "$REPO_DIR/macos/prune-caches.sh" "$@"
}

_make_agent_log() {
  mkdir -p "$HOME/Library/Logs"
  printf 'previous run\n' > "$HOME/Library/Logs/prune-caches.log"
  printf 'older run\n' > "$HOME/Library/Logs/prune-caches.log.1"
}

test_agent_run_rotates_log() {
  setup
  _make_agent_log
  _run_as_agent
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_eq "keeps the previous run in .1" "previous run" "$(cat "$HOME/Library/Logs/prune-caches.log.1")"
  assert_eq "empties the log" "" "$(cat "$HOME/Library/Logs/prune-caches.log")"
  teardown
}

test_manual_run_leaves_log() {
  setup
  _make_agent_log
  for _test_service in unset 0; do
    if [ "$_test_service" = unset ]; then
      run_capture env -u XPC_SERVICE_NAME "$REPO_DIR/macos/prune-caches.sh"
    else
      run_capture env XPC_SERVICE_NAME="$_test_service" "$REPO_DIR/macos/prune-caches.sh"
    fi
    assert_status "exits 0 with service $_test_service" 0 "$RUN_STATUS"
    assert_eq "keeps the log with service $_test_service" "previous run" "$(cat "$HOME/Library/Logs/prune-caches.log")"
    assert_eq "keeps .1 with service $_test_service" "older run" "$(cat "$HOME/Library/Logs/prune-caches.log.1")"
  done
  teardown
}

test_agent_dry_run_leaves_log() {
  setup
  _make_agent_log
  _run_as_agent --dry-run
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports the rotation" "$RUN_STDOUT" "would rotate $HOME/Library/Logs/prune-caches.log"
  assert_eq "keeps the log" "previous run" "$(cat "$HOME/Library/Logs/prune-caches.log")"
  assert_eq "keeps .1" "older run" "$(cat "$HOME/Library/Logs/prune-caches.log.1")"
  teardown
}

test_failed_log_copy_keeps_log() {
  setup
  _make_agent_log
  _create_mock_tool "$TEST_TMP/bin" cp
  MOCK_FAIL_TOOL="cp"
  _run_as_agent
  assert_status "exits 1" 1 "$RUN_STATUS"
  assert_contains "reports the failed rotation" "$RUN_STDOUT" "cannot rotate $HOME/Library/Logs/prune-caches.log"
  assert_eq "keeps the log" "previous run" "$(cat "$HOME/Library/Logs/prune-caches.log")"
  assert_contains "still prunes" "$(cat "$TOOL_LOG")" "brew cleanup"
  teardown
}

test_install_agent_escapes_home_in_plist() {
  setup
  export HOME="$TEST_TMP/a&b"
  run_capture "$REPO_DIR/macos/prune-caches.sh" --install-agent --dry-run
  assert_contains "escapes the PATH entries" "$RUN_STDOUT" "a&amp;b/.local/bin"
  assert_not_contains "leaves no bare ampersand" "$RUN_STDOUT" "a&b/.local/bin"
  teardown
}

test_install_agent_writes_plist_and_loads() {
  setup
  run_capture "$REPO_DIR/macos/prune-caches.sh" --install-agent
  assert_status "exits 0" 0 "$RUN_STATUS"
  _test_plist="$HOME/Library/LaunchAgents/local.workstation-scripts.prune-caches.plist"
  _test_content="$(cat "$_test_plist")"
  _test_script="$(CDPATH='' cd "$REPO_DIR/macos" && pwd -P)/prune-caches.sh"
  assert_contains "has label" "$_test_content" "<string>local.workstation-scripts.prune-caches</string>"
  assert_contains "has absolute script path" "$_test_content" "<string>$_test_script</string>"
  assert_not_contains "runs daily" "$_test_content" "<key>Weekday</key>"
  assert_contains "runs at 10:00" "$_test_content" "<key>Hour</key>
    <integer>10</integer>
    <key>Minute</key>
    <integer>0</integer>"
  assert_contains "logs stdout" "$_test_content" "<key>StandardOutPath</key>
  <string>$HOME/Library/Logs/prune-caches.log</string>"
  assert_contains "logs stderr" "$_test_content" "<key>StandardErrorPath</key>
  <string>$HOME/Library/Logs/prune-caches.log</string>"
  assert_contains "sets Homebrew PATH" "$_test_content" "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>"
  assert_eq "calls bootout then bootstrap" "launchctl bootout gui/$(id -u)/local.workstation-scripts.prune-caches
launchctl bootstrap gui/$(id -u) $_test_plist" "$(grep '^launchctl' "$TOOL_LOG")"
  assert_eq "plist lints" 0 "$(plutil -lint "$_test_plist" >/dev/null 2>&1; echo $?)"
  teardown
}

test_install_agent_is_idempotent() {
  setup
  MOCK_BOOTOUT_EXIT=1
  run_capture "$REPO_DIR/macos/prune-caches.sh" --install-agent
  assert_status "first install exits 0" 0 "$RUN_STATUS"
  _test_first="$(cat "$HOME/Library/LaunchAgents/local.workstation-scripts.prune-caches.plist")"
  run_capture "$REPO_DIR/macos/prune-caches.sh" --install-agent
  assert_status "reinstall exits 0 when bootout fails" 0 "$RUN_STATUS"
  assert_eq "plist unchanged" "$_test_first" "$(cat "$HOME/Library/LaunchAgents/local.workstation-scripts.prune-caches.plist")"
  assert_eq "bootstraps each time" 2 "$(grep -c '^launchctl bootstrap' "$TOOL_LOG")"
  teardown
}

test_install_agent_dry_run_changes_nothing() {
  setup
  run_capture "$REPO_DIR/macos/prune-caches.sh" --install-agent --dry-run
  assert_status "exits 0" 0 "$RUN_STATUS"
  assert_contains "reports write" "$RUN_STDOUT" "would write $HOME/Library/LaunchAgents/local.workstation-scripts.prune-caches.plist"
  assert_contains "reports bootout" "$RUN_STDOUT" "would run launchctl bootout"
  assert_contains "reports bootstrap" "$RUN_STDOUT" "would run launchctl bootstrap"
  assert_eq "writes no plist" no "$(_exists "$HOME/Library")"
  assert_eq "runs no tools" "" "$(cat "$TOOL_LOG")"
  teardown
}

test_install_agent_invalid_plist_fails() {
  setup
  MOCK_PLUTIL_EXIT=1
  run_capture "$REPO_DIR/macos/prune-caches.sh" --install-agent
  assert_status "exits 1" 1 "$RUN_STATUS"
  assert_contains "reports invalid plist" "$RUN_STDOUT" "invalid plist"
  assert_not_contains "does not load" "$(cat "$TOOL_LOG")" "launchctl"
  teardown
}

test_install_agent_rejects_extra_option() {
  setup
  run_capture "$REPO_DIR/macos/prune-caches.sh" --install-agent --bogus
  assert_status "exits 1" 1 "$RUN_STATUS"
  assert_contains "shows usage" "$RUN_STDOUT" "Usage: prune-caches.sh"
  assert_eq "writes nothing" no "$(_exists "$HOME/Library")"
  teardown
}

main() {
  test_help_and_invalid_option
  test_non_darwin_os
  test_runs_tool_prunes
  test_absent_caches_are_skipped_quietly
  test_failed_wipe_fails_the_run
  test_busy_uv_cache_is_skipped
  test_build_caches_are_removed
  test_huggingface_keeps_ref_and_newest_snapshots
  test_huggingface_honours_hub_cache_variable
  test_vscode_removes_obsolete_and_stale
  test_vscode_bad_obsolete_warns
  test_disk_check_notifies_at_threshold
  test_disk_check_read_failure_is_an_error
  test_docker_daemon_unreachable_is_skipped
  test_docker_remote_daemon_is_skipped
  test_missing_tools_are_skipped
  test_terraform_prunes_unpinned_and_symlinks
  test_terraform_skipped_when_source_dir_missing
  test_terraform_skipped_when_no_lock_files
  test_unreadable_terraform_cache_fails_the_run
  test_claude_tmp_prune
  test_dry_run_changes_nothing
  test_agent_run_rotates_log
  test_manual_run_leaves_log
  test_agent_dry_run_leaves_log
  test_failed_log_copy_keeps_log
  test_install_agent_escapes_home_in_plist
  test_install_agent_writes_plist_and_loads
  test_install_agent_is_idempotent
  test_install_agent_dry_run_changes_nothing
  test_install_agent_invalid_plist_fails
  test_install_agent_rejects_extra_option
  test_summary
}

main "$@"
