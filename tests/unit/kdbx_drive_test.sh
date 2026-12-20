#!/bin/sh
# Hermetic unit tests for linux/kdbx-drive.sh using mock binaries.
set -eu

SCRIPT_DIR="$(CDPATH='' cd "$(dirname "$0")" && pwd)"
readonly SCRIPT_DIR
# shellcheck source=../lib/harness.sh
. "$SCRIPT_DIR/../lib/harness.sh"

REPO_DIR="$(CDPATH='' cd "$SCRIPT_DIR/../.." && pwd)"
readonly REPO_DIR
readonly SCRIPT="$REPO_DIR/linux/kdbx-drive.sh"
readonly SECRET="s3cr3t-do-not-leak"
readonly DEB_INSTALL="apt-get install -y ./rclone-v1.76.1-linux-amd64.deb"

# The script runs under the same shell family as this suite.
if [ -n "${BASH_VERSION:-}" ]; then
  readonly TEST_SHELL="sh"
else
  readonly TEST_SHELL="dash"
fi

_create_mock_dpkg() {
  cat <<'EOF' >"$1/dpkg"
#!/bin/sh
set -eu
printf 'dpkg %s\n' "$*" >> "$TEST_TMP/calls"
printf '%s\n' "${MOCK_ARCH:-amd64}"
EOF
}

_create_mock_sudo() {
  cat <<'EOF' >"$1/sudo"
#!/bin/sh
set -eu
exec "$@"
EOF
}

_create_mock_loggers() {
  for _create_mock_loggers_tool in apt-get add-apt-repository stty; do
    cat <<'EOF' >"$1/$_create_mock_loggers_tool"
#!/bin/sh
set -eu
printf '%s %s\n' "${0##*/}" "$*" >> "$TEST_TMP/calls"
EOF
  done
}

_create_mock_curl() {
  cat <<'EOF' >"$1/curl"
#!/bin/sh
set -eu
printf 'curl %s\n' "$*" >> "$TEST_TMP/calls"
[ "${MOCK_CURL_EXIT:-0}" -eq 0 ] || exit "$MOCK_CURL_EXIT"
out=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-o" ]; then
    out="$2"
  fi
  shift
done
printf 'stub download\n' > "$out"
EOF
}

_create_mock_gpg() {
  cat <<'EOF' >"$1/gpg"
#!/bin/sh
set -eu
printf 'gpg %s\n' "$*" >> "$TEST_TMP/calls"
out=""
mode=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --output) out="$2" ;;
    --verify) mode="verify" ;;
    --decrypt) mode="decrypt" ;;
  esac
  shift
done
case "$mode" in
  verify)
    printf '[GNUPG:] VALIDSIG %s 2026-12-09 0\n' \
      "${MOCK_FPR:-FBF737ECE9F8AB18604BD2AC93935E02FF3B54FA}"
    ;;
  decrypt)
    printf 'goodhash  rclone-v1.76.1-linux-amd64.deb\n' > "$out"
    ;;
esac
EOF
}

_create_mock_sha256sum() {
  cat <<'EOF' >"$1/sha256sum"
#!/bin/sh
set -eu
printf '%s  %s\n' "${MOCK_SHA:-goodhash}" "$1"
EOF
}

# $TEST_TMP/remote is a remote that lists; $TEST_TMP/stale is one that is
# configured but cannot list.
_create_mock_rclone() {
  cat <<'EOF' >"$1/rclone"
#!/bin/sh
set -eu
printf 'rclone %s\n' "$*" >> "$TEST_TMP/calls"
case "$1" in
  version)
    printf 'rclone v1.76.1\n- os/version: stub\n'
    ;;
  listremotes)
    if [ -f "$TEST_TMP/remote" ] || [ -f "$TEST_TMP/stale" ]; then
      printf 'kdbx-file:\n'
    fi
    ;;
  lsf)
    [ -f "$TEST_TMP/remote" ] || exit 1
    ;;
  copyto)
    [ "${MOCK_COPY_EXIT:-0}" -eq 0 ] || exit "$MOCK_COPY_EXIT"
    printf 'stub database\n' > "$3"
    ;;
  config)
    case "$2" in
      create)
        [ "${MOCK_CONSENT_EXIT:-0}" -eq 0 ] || exit "$MOCK_CONSENT_EXIT"
        : > "$TEST_TMP/remote"
        ;;
      delete)
        rm -f "$TEST_TMP/remote" "$TEST_TMP/stale"
        ;;
    esac
    ;;
esac
EOF
}

_create_mock_keepassxc() {
  cat <<'EOF' >"$1/keepassxc-cli"
#!/bin/sh
set -eu
printf 'keepassxc-cli %s\n' "$*" >> "$TEST_TMP/calls"
printf '%s\n' "${MOCK_KEEPASSXC:-keepassxc-cli 2.8.0}"
EOF
}

_create_mocks() {
  _create_mocks_dir="$1"
  mkdir -p "$_create_mocks_dir"
  _create_mock_dpkg "$_create_mocks_dir"
  _create_mock_sudo "$_create_mocks_dir"
  _create_mock_loggers "$_create_mocks_dir"
  _create_mock_curl "$_create_mocks_dir"
  _create_mock_gpg "$_create_mocks_dir"
  _create_mock_sha256sum "$_create_mocks_dir"
  _create_mock_rclone "$_create_mocks_dir"
  _create_mock_keepassxc "$_create_mocks_dir"
  chmod +x "$_create_mocks_dir"/*
}

setup() {
  setup_test_tmp
  export MOCK_ARCH="amd64"
  export MOCK_CURL_EXIT=0
  export MOCK_FPR="FBF737ECE9F8AB18604BD2AC93935E02FF3B54FA"
  export MOCK_SHA="goodhash"
  export MOCK_KEEPASSXC="keepassxc-cli 2.8.0"
  export MOCK_CONSENT_EXIT=0
  export MOCK_COPY_EXIT=0
  export HOME="$TEST_TMP/home"
  LOCAL_DATABASE="$HOME/opt/keepass/Database.kdbx"
  mkdir -p "$HOME" "$TEST_TMP/tmp"
  : > "$TEST_TMP/calls"
  : > "$TEST_TMP/stdin"

  _create_mocks "$TEST_TMP/bin"

  export PATH="$TEST_TMP/bin:$PATH"
}

_run_script() {
  TMPDIR="$TEST_TMP/tmp" "$TEST_SHELL" "$SCRIPT" "$@" \
    <"$TEST_TMP/stdin" 2>"$TEST_TMP/stderr"
}

# Sets RUN_STATUS, RUN_STDOUT, RUN_STDERR, and CALLS.
_run() {
  run_capture _run_script "$@"
  RUN_STDERR=$(cat "$TEST_TMP/stderr")
  CALLS=$(cat "$TEST_TMP/calls")
}

_assert_failed() {
  if [ "$RUN_STATUS" -ne 0 ]; then
    pass "$1"
  else
    fail "$1" "exit status 0"
  fi
}

test_help() {
  setup
  for _test_help_flag in -h --help; do
    _run "$_test_help_flag"
    assert_status "exits 0 on $_test_help_flag" 0 "$RUN_STATUS"
    assert_contains "shows usage on $_test_help_flag" "$RUN_STDOUT" "Usage: kdbx-drive.sh"
    assert_contains "lists fetch on $_test_help_flag" "$RUN_STDOUT" "fetch"
  done
  teardown
}

test_usage_errors() {
  setup
  _run
  assert_status "exits 2 with no argument" 2 "$RUN_STATUS"
  assert_contains "shows usage with no argument" "$RUN_STDERR" "Usage: kdbx-drive.sh"

  _run seed
  assert_status "exits 2 on unknown phase" 2 "$RUN_STATUS"
  assert_contains "shows usage on unknown phase" "$RUN_STDERR" "Usage: kdbx-drive.sh"
  assert_eq "runs nothing on a usage error" "" "$CALLS"
  teardown
}

test_install_ok() {
  setup
  _run install
  assert_status "install exits 0" 0 "$RUN_STATUS"
  assert_contains "adds the PPA" "$CALLS" "add-apt-repository ppa:phoerious/keepassxc"
  assert_contains "installs keepassxc" "$CALLS" "apt-get install -y keepassxc"
  assert_contains "installs the verified package" "$CALLS" "$DEB_INSTALL"
  assert_contains "says to press Enter" "$RUN_STDOUT" "press Enter"
  assert_contains "reports the signature" "$RUN_STDOUT" "rclone signature: good"
  assert_contains "reports the checksum" "$RUN_STDOUT" "rclone checksum: good"
  assert_contains "prints the keepassxc version" "$RUN_STDOUT" "KeePassXC 2.8.0"
  assert_contains "prints the rclone version" "$RUN_STDOUT" "rclone v1.76.1"
  assert_eq "removes the download directory" "" "$(ls -A "$TEST_TMP/tmp")"
  assert_contains "prints a runnable next command" "$RUN_STDOUT" "Next: sh $SCRIPT connect"
  teardown
}

test_install_bad_signature() {
  setup
  MOCK_FPR=DEADBEEF
  _run install
  _assert_failed "fails on a wrong signature fingerprint"
  assert_contains "reports the signature failure" "$RUN_STDERR" "not signed by"
  assert_not_contains "installs nothing on a bad signature" "$CALLS" "$DEB_INSTALL"
  assert_eq "removes the download directory on failure" "" "$(ls -A "$TEST_TMP/tmp")"
  teardown
}

test_install_bad_checksum() {
  setup
  MOCK_SHA=badhash
  _run install
  _assert_failed "fails on a wrong checksum"
  assert_contains "reports the checksum failure" "$RUN_STDERR" "checksum"
  assert_not_contains "installs nothing on a bad checksum" "$CALLS" "$DEB_INSTALL"
  teardown
}

test_install_download_failure() {
  setup
  MOCK_CURL_EXIT=22
  _run install
  _assert_failed "fails when the download fails"
  assert_contains "reports the download failure" "$RUN_STDERR" "download failed"
  assert_not_contains "installs nothing without a download" "$CALLS" "$DEB_INSTALL"
  teardown
}

test_install_wrong_arch() {
  setup
  MOCK_ARCH=arm64
  _run install
  _assert_failed "fails on a non-amd64 machine"
  assert_contains "names the architecture" "$RUN_STDERR" "arm64"
  assert_not_contains "stops before any apt-get" "$CALLS" "apt-get"
  teardown
}

test_install_old_keepassxc() {
  setup
  MOCK_KEEPASSXC="keepassxc-cli 2.7.10"
  _run install
  _assert_failed "fails on keepassxc 2.7.10"
  assert_contains "reports the old version" "$RUN_STDERR" "2.7.10"
  teardown
}

test_install_newer_keepassxc() {
  setup
  MOCK_KEEPASSXC="KeePassXC 2.10.1"
  _run install
  assert_status "accepts keepassxc 2.10.1" 0 "$RUN_STATUS"
  assert_contains "prints the newer version" "$RUN_STDOUT" "KeePassXC 2.10.1"
  teardown
}

test_connect_ok() {
  setup
  printf 'client-id-123\n%s\n' "$SECRET" >"$TEST_TMP/stdin"
  _run connect
  assert_status "connect exits 0" 0 "$RUN_STATUS"
  assert_contains "creates the remote with drive.file" "$CALLS" "config create kdbx-file drive scope=drive.file client_id=client-id-123 client_secret=$SECRET --no-output"
  assert_not_contains "deletes no remote when none exists" "$CALLS" "config delete"
  assert_contains "prints the next step" "$RUN_STDOUT" "Next: sh $SCRIPT fetch"
  assert_not_contains "keeps the secret off stdout" "$RUN_STDOUT" "$SECRET"
  assert_not_contains "keeps the secret off stderr" "$RUN_STDERR" "$SECRET"
  teardown
}

test_connect_consent_fails() {
  setup
  MOCK_CONSENT_EXIT=1
  printf 'client-id-123\n%s\n' "$SECRET" >"$TEST_TMP/stdin"
  _run connect
  _assert_failed "fails when consent fails"
  assert_contains "reports the failure" "$RUN_STDERR" "not connected"
  assert_contains "removes the half-made remote" "$CALLS" "config delete kdbx-file"
  assert_not_contains "keeps the secret off stdout on failure" "$RUN_STDOUT" "$SECRET"
  assert_not_contains "keeps the secret off stderr on failure" "$RUN_STDERR" "$SECRET"
  teardown
}

test_connect_empty_input() {
  setup
  printf '\n' >"$TEST_TMP/stdin"
  _run connect
  _assert_failed "fails on an empty client ID"
  assert_not_contains "creates nothing without a client ID" "$CALLS" "config create"

  printf 'client-id-123\n\n' >"$TEST_TMP/stdin"
  _run connect
  _assert_failed "fails on an empty client secret"
  assert_not_contains "creates nothing without a secret" "$CALLS" "config create"

  : >"$TEST_TMP/stdin"
  _run connect
  _assert_failed "fails when input has ended"
  assert_not_contains "creates nothing without input" "$CALLS" "config create"
  teardown
}

test_connect_already_connected() {
  setup
  : >"$TEST_TMP/remote"
  _run connect
  assert_status "exits 0 when the remote lists" 0 "$RUN_STATUS"
  assert_contains "says it is already connected" "$RUN_STDOUT" "already connected"
  assert_not_contains "leaves the remote undeleted" "$CALLS" "config delete"
  assert_not_contains "leaves the remote uncreated" "$CALLS" "config create"
  teardown
}

test_connect_keeps_unlisted_remote() {
  setup
  : >"$TEST_TMP/stale"
  printf 'client-id-123\n%s\n' "$SECRET" >"$TEST_TMP/stdin"
  _run connect
  _assert_failed "fails when an existing remote cannot list"
  assert_contains "says how to replace it" "$RUN_STDERR" "rclone config delete kdbx-file"
  assert_not_contains "never deletes an existing remote" "$CALLS" "config delete"
  assert_not_contains "never overwrites an existing remote" "$CALLS" "config create"
  teardown
}

test_connect_trims_pasted_input() {
  setup
  printf '  client-id-123  \n\t%s \n' "$SECRET" >"$TEST_TMP/stdin"
  _run connect
  assert_status "accepts padded input" 0 "$RUN_STATUS"
  assert_contains "trims pasted whitespace" "$CALLS" "client_id=client-id-123 client_secret=$SECRET --no-output"
  teardown
}

test_fetch_ok() {
  setup
  : >"$TEST_TMP/remote"
  _run fetch
  assert_status "fetch exits 0" 0 "$RUN_STATUS"
  assert_contains "downloads the database" "$CALLS" "rclone copyto kdbx-file:keepass/Database.kdbx $LOCAL_DATABASE"
  assert_eq "writes the local copy" "stub database" "$(cat "$LOCAL_DATABASE")"
  assert_contains "prints the local path" "$RUN_STDOUT" "$LOCAL_DATABASE"
  assert_contains "prints the menu path" "$RUN_STDOUT" "Database > Database Settings... > Remote"
  assert_contains "prints the entry name" "$RUN_STDOUT" "Google Drive"
  assert_contains "prints the download command" "$RUN_STDOUT" "$TEST_TMP/bin/rclone copyto kdbx-file:keepass/Database.kdbx {TEMP_DATABASE}"
  assert_contains "prints the upload command" "$RUN_STDOUT" "$TEST_TMP/bin/rclone copyto {TEMP_DATABASE} kdbx-file:keepass/Database.kdbx"
  teardown
}

test_fetch_keeps_local_copy() {
  setup
  : >"$TEST_TMP/remote"
  mkdir -p "$HOME/opt/keepass"
  printf 'unsynced edits\n' >"$LOCAL_DATABASE"
  _run fetch
  assert_status "fetch exits 0 with a local copy" 0 "$RUN_STATUS"
  assert_not_contains "downloads nothing over a local copy" "$CALLS" "copyto"
  assert_eq "leaves the local copy unchanged" "unsynced edits" "$(cat "$LOCAL_DATABASE")"
  assert_contains "says it kept the copy" "$RUN_STDOUT" "kept"
  assert_contains "still prints the download command" "$RUN_STDOUT" "$TEST_TMP/bin/rclone copyto kdbx-file:keepass/Database.kdbx {TEMP_DATABASE}"
  assert_contains "still prints the upload command" "$RUN_STDOUT" "$TEST_TMP/bin/rclone copyto {TEMP_DATABASE} kdbx-file:keepass/Database.kdbx"
  teardown
}

test_fetch_download_fails() {
  setup
  : >"$TEST_TMP/remote"
  MOCK_COPY_EXIT=1
  _run fetch
  _assert_failed "fails when the download fails"
  assert_contains "reports the download failure" "$RUN_STDERR" "download failed"
  assert_not_contains "prints no settings after a failure" "$RUN_STDOUT" "{TEMP_DATABASE}"
  teardown
}

test_fetch_not_connected() {
  setup
  _run fetch
  _assert_failed "fails without the remote"
  assert_contains "says to connect first" "$RUN_STDERR" "not set up; run: sh $SCRIPT connect"
  assert_not_contains "downloads nothing without the remote" "$CALLS" "copyto"
  teardown
}

main() {
  test_help
  test_usage_errors
  test_install_ok
  test_install_bad_signature
  test_install_bad_checksum
  test_install_download_failure
  test_install_wrong_arch
  test_install_old_keepassxc
  test_install_newer_keepassxc
  test_connect_ok
  test_connect_consent_fails
  test_connect_empty_input
  test_connect_already_connected
  test_connect_keeps_unlisted_remote
  test_connect_trims_pasted_input
  test_fetch_ok
  test_fetch_keeps_local_copy
  test_fetch_download_fails
  test_fetch_not_connected
  test_summary
}

main "$@"
