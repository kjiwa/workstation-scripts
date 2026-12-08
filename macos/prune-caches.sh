#!/bin/sh
set -eu

readonly STALE_MAX_AGE_DAYS=2
readonly HF_BLOB_MIN_AGE_MINUTES=60
readonly UV_LOCK_TIMEOUT_SECONDS=30
readonly DISK_WARN_PERCENT=80
readonly DATA_VOLUME="/System/Volumes/Data"
readonly DOCKER_IMAGE_MAX_AGE_HOURS=168
readonly CLAUDE_TMP_INTERNAL_ENTRIES="bash-edit-diff plugin-tool-staging"
_tf_cache_dir="${TF_PLUGIN_CACHE_DIR:-$HOME/.terraform.d/plugin-cache}"
readonly TF_CACHE_DIR="${_tf_cache_dir%/}"
readonly SRC_DIRS="${PRUNE_SRC_DIRS:-$HOME/src}"
readonly AGENT_LABEL="local.workstation-scripts.prune-caches"
readonly AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
readonly AGENT_LOG="$HOME/Library/Logs/prune-caches.log"
readonly AGENT_PATH_ENV="$HOME/.local/share/fnm/aliases/default/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
readonly CLAUDE_TMP_DIR="${PRUNE_CLAUDE_TMP_DIR:-/private/tmp/claude-$(id -u)}"
readonly SANDBOX_CACHE_DIR="${PRUNE_SANDBOX_CACHE_DIR:-/private/tmp/claude}"
readonly NPM_CACHE="${npm_config_cache:-$HOME/.npm}"
readonly UV_CACHE="${UV_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/uv}"
readonly GO_CACHE="${GOCACHE:-$HOME/Library/Caches/go-build}"
readonly PIP_CACHE="${PIP_CACHE_DIR:-$HOME/Library/Caches/pip}"
readonly PRE_COMMIT_CACHE="${PRE_COMMIT_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/pre-commit}"
readonly ESPHOME_CACHE="$HOME/Library/Caches/esphome"
readonly HF_CACHE="${HF_HUB_CACHE:-${HF_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/huggingface}/hub}"
readonly VSCODE_EXTENSIONS_DIR="$HOME/.vscode/extensions"
readonly VSCODE_DATA_DIR="$HOME/Library/Application Support/Code"
readonly NEWLINE="
"

_prog=""
_dry_run=0
_install_agent=0
_failed=0
_step_kb=0
_step_count=0

_usage() {
  _usage_prog="$1"
  cat <<EOF
Usage: $_usage_prog [-h|--help] [-n|--dry-run] [--install-agent]

Prune caches and unused Docker data, then report disk usage.

Options:
  -h, --help     Show this help message and exit.
  -n, --dry-run  Print each action as 'would remove <path>' or
                 'would run <command>' and change nothing.
      --install-agent
                 Install and load a LaunchAgent that runs this script
                 daily at 10:00, replacing a loaded one. Logs to
                 ~/Library/Logs/prune-caches.log. With --dry-run, print
                 what would be written and run.

Behavior:
  - Runs 'brew cleanup --prune=all'.
  - Wipes download caches with 'npm cache clean --force',
    'uv cache clean', and 'pip3 cache purge', and runs 'pre-commit gc'.
    A uv cache that stays in use for $UV_LOCK_TIMEOUT_SECONDS seconds is skipped.
  - Removes the Go build cache and ~/Library/Caches/esphome, and npx
    installs unmodified for $STALE_MAX_AGE_DAYS days.
  - Wipes npm-cache and uv-cache under \$PRUNE_SANDBOX_CACHE_DIR
    (default /private/tmp/claude).
  - Skips a cache whose directory does not exist.
  - Runs 'docker image prune -a', 'docker volume prune', and
    'docker builder prune'. Removes images that no container uses and
    that were added to the local image store over $DOCKER_IMAGE_MAX_AGE_HOURS hours
    ago, and unused anonymous volumes. Stopped containers and named
    volumes are left alone.
    Skipped unless the Docker endpoint is a local unix:// socket.
  - Removes Terraform plugin cache versions that no .terraform.lock.hcl
    under the source directories pins, and every symlink in the cache.
    Cache: \$TF_PLUGIN_CACHE_DIR (default ~/.terraform.d/plugin-cache).
    Source directories: colon-separated \$PRUNE_SRC_DIRS (default ~/src).
    Skipped if a source directory is missing or holds no lock files.
  - Removes Claude session directories, scratchpads, and loose files
    under \$PRUNE_CLAUDE_TMP_DIR (default /private/tmp/claude-<uid>)
    that contain nothing modified in the last $STALE_MAX_AGE_DAYS days.
  - In each Hugging Face repo under \$HF_HUB_CACHE (default
    ~/.cache/huggingface/hub), keeps the snapshots that refs name and
    the newest one. Removes the rest, and blobs over $HF_BLOB_MIN_AGE_MINUTES minutes old
    that no kept snapshot links to.
  - Removes the VS Code extensions that ~/.vscode/extensions/.obsolete
    names (needs jq), and cached VSIXs and logs unmodified for $STALE_MAX_AGE_DAYS days.
  - Prints the data volume usage and shows a notification at $DISK_WARN_PERCENT% or
    more.
  - Reports a missing tool on stderr and skips it.
  - Requires macOS.
EOF
}

_exit_usage() {
  _exit_usage_code="$1"
  if [ "$_exit_usage_code" -eq 0 ]; then
    _usage "$_prog"
  else
    _usage "$_prog" >&2
  fi
  exit "$_exit_usage_code"
}

_check_platform() {
  if [ "$(uname -s)" != "Darwin" ]; then
    printf '%s: error: macOS (Darwin) required\n' "$_prog" >&2
    exit 1
  fi
}

_warn() {
  printf '%s: %s\n' "$_prog" "$1" >&2
}

_have_tool() {
  _have_tool_name="$1"
  if command -v "$_have_tool_name" >/dev/null 2>&1; then
    return 0
  fi
  _warn "skipping $_have_tool_name: not found"
  return 1
}

_run_tool() {
  if [ "$_dry_run" -eq 1 ]; then
    printf 'would run %s\n' "$*"
    return 0
  fi
  printf 'running %s\n' "$*"
  if ! "$@"; then
    _warn "command failed: $*"
    _failed=1
  fi
}

_remove_path() {
  _remove_path_target="$1"
  _remove_path_kb="$(du -sk "$_remove_path_target" 2>/dev/null | awk '{print $1}')"
  _step_kb=$((_step_kb + ${_remove_path_kb:-0}))
  _step_count=$((_step_count + 1))
  if [ "$_dry_run" -eq 1 ]; then
    printf 'would remove %s\n' "$_remove_path_target"
    return 0
  fi
  printf 'removing %s\n' "$_remove_path_target"
  if ! rm -rf -- "$_remove_path_target"; then
    _warn "failed to remove $_remove_path_target"
    _failed=1
  fi
}

_remove_empty_parents() {
  _remove_empty_parents_path="$1"
  _remove_empty_parents_root="$2"
  [ "$_dry_run" -eq 0 ] || return 0
  _remove_empty_parents_dir="$(dirname "$_remove_empty_parents_path")"
  while [ "$_remove_empty_parents_dir" != "$_remove_empty_parents_root" ]; do
    rmdir "$_remove_empty_parents_dir" 2>/dev/null || break
    _remove_empty_parents_dir="$(dirname "$_remove_empty_parents_dir")"
  done
}

_report_step() {
  _report_step_label="$1"
  printf '%s: %d path(s), %d MiB\n' "$_report_step_label" "$_step_count" "$((_step_kb / 1024))"
  _step_kb=0
  _step_count=0
}

_prune_brew() {
  _have_tool brew || return 0
  _run_tool brew cleanup --prune=all
}

_wipe_cache() {
  _wipe_cache_dir="$1"
  shift
  [ -d "$_wipe_cache_dir" ] || return 0
  _have_tool "$1" || return 0
  _run_tool "$@"
}

_wipe_uv_cache() {
  _wipe_uv_cache_dir="$1"
  [ -d "$_wipe_uv_cache_dir" ] || return 0
  _have_tool uv || return 0
  if [ "$_dry_run" -eq 1 ]; then
    printf 'would run uv cache clean --cache-dir %s\n' "$_wipe_uv_cache_dir"
    return 0
  fi
  printf 'running uv cache clean --cache-dir %s\n' "$_wipe_uv_cache_dir"
  if _wipe_uv_cache_output="$(UV_LOCK_TIMEOUT="$UV_LOCK_TIMEOUT_SECONDS" uv cache clean --cache-dir "$_wipe_uv_cache_dir" 2>&1)"; then
    printf '%s\n' "$_wipe_uv_cache_output"
    return 0
  fi
  case "$_wipe_uv_cache_output" in
    *"waiting for lock"*) _warn "skipping uv cache in use: $_wipe_uv_cache_dir" ;;
    *)
      printf '%s\n' "$_wipe_uv_cache_output" >&2
      _warn "command failed: uv cache clean --cache-dir $_wipe_uv_cache_dir"
      _failed=1
      ;;
  esac
}

# Older pip exits non-zero when there is nothing to purge.
_prune_pip() {
  [ -d "$PIP_CACHE" ] || return 0
  if ! _prune_pip_files="$(find "$PIP_CACHE" -type f ! -name selfcheck.json ! -path "*/selfcheck/*")"; then
    _warn "skipping pip3: cannot read $PIP_CACHE"
    _failed=1
    return 0
  fi
  [ -n "$_prune_pip_files" ] || return 0
  _wipe_cache "$PIP_CACHE" pip3 cache purge
}

_prune_tool_caches() {
  _wipe_cache "$NPM_CACHE" npm cache clean --force
  _wipe_uv_cache "$UV_CACHE"
  _prune_pip
  _wipe_cache "$PRE_COMMIT_CACHE" pre-commit gc
}

_prune_sandbox_caches() {
  _wipe_cache "$SANDBOX_CACHE_DIR/npm-cache" npm cache clean --force --cache "$SANDBOX_CACHE_DIR/npm-cache"
  _wipe_uv_cache "$SANDBOX_CACHE_DIR/uv-cache"
}

_prune_build_caches() {
  for _prune_build_caches_dir in "$GO_CACHE" "$ESPHOME_CACHE"; do
    [ ! -d "$_prune_build_caches_dir" ] || _remove_path "$_prune_build_caches_dir"
  done
  _prune_stale_children "$NPM_CACHE/_npx"
  _report_step "build caches"
}

_docker_endpoint() {
  if [ -n "${DOCKER_HOST:-}" ]; then
    printf '%s\n' "$DOCKER_HOST"
    return 0
  fi
  docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null || :
}

_prune_docker() {
  _have_tool docker || return 0
  _prune_docker_endpoint="$(_docker_endpoint)"
  case "$_prune_docker_endpoint" in
    unix://*) ;;
    *)
      _warn "skipping docker: remote daemon ${_prune_docker_endpoint:-unknown}"
      return 0
      ;;
  esac
  if ! docker info >/dev/null 2>&1; then
    _warn "skipping docker: daemon unreachable"
    return 0
  fi
  _run_tool docker image prune -a -f --filter "until=${DOCKER_IMAGE_MAX_AGE_HOURS}h"
  _run_tool docker volume prune -f
  _run_tool docker builder prune -f
}

_collect_terraform_pins() {
  (
    IFS=:
    set -f
    for _collect_terraform_pins_dir in $SRC_DIRS; do
      if [ ! -d "$_collect_terraform_pins_dir" ]; then
        _warn "source directory not found: $_collect_terraform_pins_dir"
        exit 1
      fi
      find "$_collect_terraform_pins_dir" -name .terraform.lock.hcl -type f -exec awk '
        FNR == 1 { source = "" }
        $1 == "provider" { source = $2; gsub(/"/, "", source) }
        $1 == "version" && source != "" {
          version = $3; gsub(/"/, "", version)
          print source "/" version
          source = ""
        }
      ' {} +
    done
  )
}

_prune_terraform_symlinks() {
  _prune_terraform_symlinks_link=""
  while IFS= read -r _prune_terraform_symlinks_link; do
    [ -n "$_prune_terraform_symlinks_link" ] || continue
    _remove_path "$_prune_terraform_symlinks_link"
    _remove_empty_parents "$_prune_terraform_symlinks_link" "$TF_CACHE_DIR"
  done <<EOF
$(find "$TF_CACHE_DIR" -type l)
EOF
}

_prune_terraform_versions() {
  _prune_terraform_versions_pins="$1"
  for _prune_terraform_versions_dir in "$TF_CACHE_DIR"/*/*/*/*; do
    [ -d "$_prune_terraform_versions_dir" ] || continue
    [ ! -L "$_prune_terraform_versions_dir" ] || continue
    _prune_terraform_versions_key="${_prune_terraform_versions_dir#"$TF_CACHE_DIR"/}"
    if printf '%s\n' "$_prune_terraform_versions_pins" | grep -Fxq -- "$_prune_terraform_versions_key"; then
      continue
    fi
    _remove_path "$_prune_terraform_versions_dir"
    _remove_empty_parents "$_prune_terraform_versions_dir" "$TF_CACHE_DIR"
  done
}

_prune_terraform() {
  if [ ! -d "$TF_CACHE_DIR" ]; then
    _warn "skipping terraform: $TF_CACHE_DIR not found"
    return 0
  fi
  if ! _prune_terraform_pins="$(_collect_terraform_pins)"; then
    _warn "skipping terraform: cannot determine pinned versions"
    return 0
  fi
  if [ -z "$_prune_terraform_pins" ]; then
    _warn "skipping terraform: no .terraform.lock.hcl found under $SRC_DIRS"
    return 0
  fi
  _prune_terraform_symlinks
  _prune_terraform_versions "$_prune_terraform_pins"
  _report_step "terraform"
}

_is_stale() {
  _is_stale_path="$1"
  _is_stale_recent="$(find "$_is_stale_path" -mtime "-$STALE_MAX_AGE_DAYS" -print 2>/dev/null)" || return 1
  [ -z "$_is_stale_recent" ]
}

_prune_if_stale() {
  _prune_if_stale_path="$1"
  if _is_stale "$_prune_if_stale_path"; then
    _remove_path "$_prune_if_stale_path"
  fi
}

_prune_stale_children() {
  _prune_stale_children_dir="$1"
  for _prune_stale_children_path in "$_prune_stale_children_dir"/* "$_prune_stale_children_dir"/.[!.]*; do
    [ -e "$_prune_stale_children_path" ] || [ -L "$_prune_stale_children_path" ] || continue
    _prune_if_stale "$_prune_stale_children_path"
  done
}

_is_claude_internal() {
  _is_claude_internal_name="$1"
  for _is_claude_internal_entry in $CLAUDE_TMP_INTERNAL_ENTRIES; do
    [ "$_is_claude_internal_name" != "$_is_claude_internal_entry" ] || return 0
  done
  return 1
}

_is_session_container() {
  _is_session_container_path="$1"
  [ -d "$_is_session_container_path" ] && [ ! -L "$_is_session_container_path" ] || return 1
  case "$(basename "$_is_session_container_path")" in
    -* | s) return 0 ;;
    *) return 1 ;;
  esac
}

_prune_claude_tmp() {
  if [ ! -d "$CLAUDE_TMP_DIR" ]; then
    _warn "skipping claude tmp: $CLAUDE_TMP_DIR not found"
    return 0
  fi
  for _prune_claude_tmp_entry in "$CLAUDE_TMP_DIR"/* "$CLAUDE_TMP_DIR"/.[!.]*; do
    [ -e "$_prune_claude_tmp_entry" ] || [ -L "$_prune_claude_tmp_entry" ] || continue
    if _is_claude_internal "$(basename "$_prune_claude_tmp_entry")"; then
      continue
    fi
    if _is_session_container "$_prune_claude_tmp_entry"; then
      _prune_stale_children "$_prune_claude_tmp_entry"
      [ "$_dry_run" -eq 1 ] || rmdir "$_prune_claude_tmp_entry" 2>/dev/null || true
    else
      _prune_if_stale "$_prune_claude_tmp_entry"
    fi
  done
  _report_step "claude tmp"
}

_has_snapshots() {
  for _has_snapshots_dir in "$1"/snapshots/*/; do
    [ ! -d "$_has_snapshots_dir" ] || return 0
  done
  return 1
}

_hf_kept_snapshots() {
  _hf_kept_snapshots_repo="$1"
  _hf_kept_snapshots_newest="$(ls -td "$_hf_kept_snapshots_repo"/snapshots/*/)" || return 1
  _hf_kept_snapshots_newest="${_hf_kept_snapshots_newest%%"$NEWLINE"*}"
  _hf_kept_snapshots_newest="${_hf_kept_snapshots_newest%/}"
  printf '%s\n' "${_hf_kept_snapshots_newest##*/}"
  [ -d "$_hf_kept_snapshots_repo/refs" ] || return 0
  find "$_hf_kept_snapshots_repo/refs" -type f -exec awk '{ print $1 }' {} +
}

_hf_linked_blobs() {
  _hf_linked_blobs_repo="$1"
  _hf_linked_blobs_kept="$2"
  while IFS= read -r _hf_linked_blobs_name; do
    [ -n "$_hf_linked_blobs_name" ] || continue
    [ -d "$_hf_linked_blobs_repo/snapshots/$_hf_linked_blobs_name" ] || continue
    _hf_linked_blobs_links="$(find "$_hf_linked_blobs_repo/snapshots/$_hf_linked_blobs_name" -type l)" || return 1
    while IFS= read -r _hf_linked_blobs_link; do
      [ -n "$_hf_linked_blobs_link" ] || continue
      _hf_linked_blobs_target="$(readlink "$_hf_linked_blobs_link")" || return 1
      printf '%s\n' "${_hf_linked_blobs_target##*/}"
    done <<EOF
$_hf_linked_blobs_links
EOF
  done <<EOF
$_hf_linked_blobs_kept
EOF
}

_remove_hf_snapshots() {
  _remove_hf_snapshots_repo="$1"
  _remove_hf_snapshots_kept="$2"
  for _remove_hf_snapshots_dir in "$_remove_hf_snapshots_repo"/snapshots/*/; do
    _remove_hf_snapshots_dir="${_remove_hf_snapshots_dir%/}"
    [ -d "$_remove_hf_snapshots_dir" ] && [ ! -L "$_remove_hf_snapshots_dir" ] || continue
    case "$NEWLINE$_remove_hf_snapshots_kept$NEWLINE" in
      *"$NEWLINE${_remove_hf_snapshots_dir##*/}$NEWLINE"*) continue ;;
    esac
    _remove_path "$_remove_hf_snapshots_dir"
  done
}

# A recent unlinked blob may belong to a download in progress.
_remove_hf_blobs() {
  _remove_hf_blobs_repo="$1"
  _remove_hf_blobs_linked="$2"
  [ -d "$_remove_hf_blobs_repo/blobs" ] || return 0
  if ! _remove_hf_blobs_old="$(find "$_remove_hf_blobs_repo/blobs" -type f -mmin "+$HF_BLOB_MIN_AGE_MINUTES")"; then
    _warn "cannot read $_remove_hf_blobs_repo/blobs"
    _failed=1
    return 0
  fi
  while IFS= read -r _remove_hf_blobs_blob; do
    [ -n "$_remove_hf_blobs_blob" ] || continue
    case "$NEWLINE$_remove_hf_blobs_linked$NEWLINE" in
      *"$NEWLINE${_remove_hf_blobs_blob##*/}$NEWLINE"*) continue ;;
    esac
    _remove_path "$_remove_hf_blobs_blob"
  done <<EOF
$_remove_hf_blobs_old
EOF
}

_prune_hf_repo() {
  _prune_hf_repo_dir="$1"
  _has_snapshots "$_prune_hf_repo_dir" || return 0
  if ! _prune_hf_repo_kept="$(_hf_kept_snapshots "$_prune_hf_repo_dir")" ||
    ! _prune_hf_repo_linked="$(_hf_linked_blobs "$_prune_hf_repo_dir" "$_prune_hf_repo_kept")"; then
    _warn "skipping huggingface repo: cannot read $_prune_hf_repo_dir"
    _failed=1
    return 0
  fi
  _remove_hf_snapshots "$_prune_hf_repo_dir" "$_prune_hf_repo_kept"
  _remove_hf_blobs "$_prune_hf_repo_dir" "$_prune_hf_repo_linked"
}

_prune_huggingface() {
  if [ ! -d "$HF_CACHE" ]; then
    _warn "skipping huggingface: $HF_CACHE not found"
    return 0
  fi
  for _prune_huggingface_repo in "${HF_CACHE%/}"/*; do
    [ -d "$_prune_huggingface_repo" ] && [ ! -L "$_prune_huggingface_repo" ] || continue
    _prune_hf_repo "$_prune_huggingface_repo"
  done
  _report_step "huggingface"
}

_prune_obsolete_extensions() {
  _prune_obsolete_extensions_file="$VSCODE_EXTENSIONS_DIR/.obsolete"
  [ -e "$_prune_obsolete_extensions_file" ] || return 0
  _have_tool jq || return 0
  # jq accepts an empty file, so test for one separately.
  if [ ! -s "$_prune_obsolete_extensions_file" ] ||
    ! _prune_obsolete_extensions_names="$(jq -r 'keys[]' "$_prune_obsolete_extensions_file")"; then
    _warn "cannot read $_prune_obsolete_extensions_file"
    return 0
  fi
  while IFS= read -r _prune_obsolete_extensions_name; do
    case "$_prune_obsolete_extensions_name" in
      '' | . | .. | */*) continue ;;
    esac
    [ -d "$VSCODE_EXTENSIONS_DIR/$_prune_obsolete_extensions_name" ] || continue
    _remove_path "$VSCODE_EXTENSIONS_DIR/$_prune_obsolete_extensions_name"
  done <<EOF
$_prune_obsolete_extensions_names
EOF
}

_prune_vscode() {
  _prune_obsolete_extensions
  _prune_stale_children "$VSCODE_DATA_DIR/CachedExtensionVSIXs"
  _prune_stale_children "$VSCODE_DATA_DIR/logs"
  _report_step "vscode"
}

_fail_disk_check() {
  _warn "cannot read disk usage of $DATA_VOLUME"
  _failed=1
}

_notify_disk_full() {
  _have_tool osascript || return 0
  _run_tool osascript -e "display notification \"Data volume is $1% full\" with title \"prune-caches\""
}

_check_disk() {
  if ! _check_disk_usage="$(df -h "$DATA_VOLUME")"; then
    _fail_disk_check
    return 0
  fi
  printf '%s\n' "$_check_disk_usage"
  _check_disk_percent="$(printf '%s\n' "$_check_disk_usage" | awk 'NR == 2 { sub(/%$/, "", $5); print $5 }')"
  case "$_check_disk_percent" in
    '' | *[!0-9]*)
      _fail_disk_check
      return 0
      ;;
  esac
  [ "$_check_disk_percent" -ge "$DISK_WARN_PERCENT" ] || return 0
  _notify_disk_full "$_check_disk_percent"
}

# shellcheck source=lib/launch-agent.sh
. "$(cd "$(dirname "$0")" && pwd -P)/lib/launch-agent.sh"

_agent_plist_content() {
  _agent_plist_content_script="$(_xml_escape "$1")"
  _agent_plist_content_log="$(_xml_escape "$AGENT_LOG")"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$AGENT_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$_agent_plist_content_script</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>10</integer>
    <key>Minute</key>
    <integer>0</integer>
  </dict>
  <key>StandardOutPath</key>
  <string>$_agent_plist_content_log</string>
  <key>StandardErrorPath</key>
  <string>$_agent_plist_content_log</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$AGENT_PATH_ENV</string>
  </dict>
</dict>
</plist>
EOF
}

main() {
  _prog="$(basename "$0")"

  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)
        _exit_usage 0
        ;;
      -n|--dry-run)
        _dry_run=1
        shift
        ;;
      --install-agent)
        _install_agent=1
        shift
        ;;
      *)
        _exit_usage 1
        ;;
    esac
  done

  _check_platform

  if [ "$_install_agent" -eq 1 ]; then
    _install_agent_main || exit 1
    exit 0
  fi

  _prune_brew
  _prune_tool_caches
  _prune_sandbox_caches
  _prune_build_caches
  _prune_docker
  _prune_terraform
  _prune_claude_tmp
  _prune_huggingface
  _prune_vscode
  _check_disk

  exit "$_failed"
}

main "$@"
