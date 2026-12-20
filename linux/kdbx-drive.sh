#!/bin/sh
# Self-contained: a browser download of this one file must run on a new machine.
set -eu

readonly PROGRAM="${0##*/}"
readonly KEEPASSXC_PPA="ppa:phoerious/keepassxc"
readonly KEEPASSXC_MIN="2.8.0"
readonly RCLONE_TAG="v1.76.1"
readonly RCLONE_FINGERPRINT="FBF737ECE9F8AB18604BD2AC93935E02FF3B54FA"
# The Remote Sync commands that each machine enters in KeePassXC name this remote.
readonly REMOTE="kdbx-file"
readonly REMOTE_DATABASE="keepass/Database.kdbx"
readonly SYNC_NAME="Google Drive"
readonly RCLONE_DEB="rclone-$RCLONE_TAG-linux-amd64.deb"
readonly RCLONE_URL="https://github.com/rclone/rclone/releases/download/$RCLONE_TAG"
readonly RCLONE_KEYS_URL="https://raw.githubusercontent.com/rclone/rclone/$RCLONE_TAG/docs/content/KEYS"
readonly DOWNLOAD_TIMEOUT=300

DOWNLOAD_DIR=""

_usage() {
  cat <<EOF
Usage: $PROGRAM [-h|--help] <install|connect|fetch>

Prepare Ubuntu to sync a KeePass database with Google Drive.

Phases, in order:
  install     Install KeePassXC $KEEPASSXC_MIN or later from
              $KEEPASSXC_PPA and rclone $RCLONE_TAG from its
              signed release. amd64 only; asks for your sudo password.
  connect     Authorize rclone for Google Drive as the remote
              $REMOTE, with your own OAuth client ID and secret.
  fetch       Download $REMOTE_DATABASE to ~/opt/keepass/ unless a copy is
              there, then print the Remote Sync settings to enter in
              KeePassXC by hand.

Options:
  -h, --help  Show this help message and exit.

Examples:
  sh $PROGRAM install
  sh $PROGRAM connect
  sh $PROGRAM fetch
EOF
}

_die() {
  printf '%s: error: %s\n' "$PROGRAM" "$1" >&2
  exit 1
}

_require_tools() {
  for _require_tools_name in "$@"; do
    if ! command -v "$_require_tools_name" >/dev/null 2>&1; then
      _die "$_require_tools_name is required but not installed"
    fi
  done
}

_restore_tty() {
  if [ -t 0 ]; then
    stty echo
  fi
}

_cleanup() {
  _restore_tty
  if [ -n "$DOWNLOAD_DIR" ]; then
    rm -rf "$DOWNLOAD_DIR"
  fi
}

_set_traps() {
  trap '_cleanup' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

_require_amd64() {
  _require_amd64_arch=$(dpkg --print-architecture) ||
    _die "dpkg could not report the architecture"
  if [ "$_require_amd64_arch" != "amd64" ]; then
    _die "amd64 only; this machine is $_require_amd64_arch"
  fi
}

_install_keepassxc() {
  sudo apt-get update
  sudo apt-get install -y curl gnupg software-properties-common
  sudo add-apt-repository "$KEEPASSXC_PPA"
  sudo apt-get update
  sudo apt-get install -y keepassxc
}

_require_keepassxc_version() {
  _rkv_output=$(keepassxc-cli --version) || _die "keepassxc-cli --version failed"
  # Prints "KeePassXC 2.8.0" or "keepassxc-cli 2.8.0", by platform.
  _rkv_version=${_rkv_output##* }
  _rkv_lowest=$(printf '%s\n%s\n' "$KEEPASSXC_MIN" "$_rkv_version" | sort -V | head -n 1)
  if [ "$_rkv_lowest" != "$KEEPASSXC_MIN" ]; then
    _die "KeePassXC $_rkv_version is older than $KEEPASSXC_MIN"
  fi
  printf '\nKeePassXC %s\n' "$_rkv_version"
}

# _download URL FILE
_download() {
  curl -fsSL --max-time "$DOWNLOAD_TIMEOUT" -o "$2" "$1" ||
    _die "download failed: $1"
}

_download_rclone() {
  printf '\nDownloading rclone %s...\n' "$RCLONE_TAG"
  _download "$RCLONE_URL/$RCLONE_DEB" "$1/$RCLONE_DEB"
  _download "$RCLONE_URL/SHA256SUMS" "$1/SHA256SUMS"
  _download "$RCLONE_KEYS_URL" "$1/KEYS"
}

# _verify_signature DIR: writes the signed text of SHA256SUMS to
# SHA256SUMS.signed, only if the pinned key signed it.
_verify_signature() {
  _vs_gnupg="$1/gnupg"
  mkdir -m 700 "$_vs_gnupg" || _die "could not create a keyring"
  gpg --homedir "$_vs_gnupg" --batch --quiet --import "$1/KEYS" ||
    _die "could not import the rclone signing keys"
  _vs_status=$(gpg --homedir "$_vs_gnupg" --batch --status-fd 1 \
    --verify "$1/SHA256SUMS" 2>/dev/null) ||
    _die "rclone SHA256SUMS has no valid signature"
  printf '%s\n' "$_vs_status" | grep -q "^\[GNUPG:\] VALIDSIG $RCLONE_FINGERPRINT " ||
    _die "rclone SHA256SUMS is not signed by $RCLONE_FINGERPRINT"
  gpg --homedir "$_vs_gnupg" --batch --quiet --output "$1/SHA256SUMS.signed" \
    --decrypt "$1/SHA256SUMS" 2>/dev/null ||
    _die "could not read the signed rclone checksums"
  printf 'rclone signature: good, key %s\n' "$RCLONE_FINGERPRINT"
}

_verify_checksum() {
  _vc_want=$(awk -v f="$RCLONE_DEB" '$2 == f { print $1 }' "$1/SHA256SUMS.signed") ||
    _die "could not read the signed rclone checksums"
  _vc_have=$(sha256sum "$1/$RCLONE_DEB") || _die "sha256sum failed"
  _vc_have=${_vc_have%% *}
  if [ -z "$_vc_want" ] || [ "$_vc_want" != "$_vc_have" ]; then
    _die "rclone package checksum does not match the signed list"
  fi
  printf 'rclone checksum: good, SHA-256\n  %s\n' "$_vc_have"
}

_install_rclone() {
  DOWNLOAD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/kdbx-drive.XXXXXX") ||
    _die "could not create a download directory"
  _download_rclone "$DOWNLOAD_DIR"
  _verify_signature "$DOWNLOAD_DIR"
  _verify_checksum "$DOWNLOAD_DIR"
  (cd "$DOWNLOAD_DIR" && sudo apt-get install -y "./$RCLONE_DEB")
}

_require_rclone_version() {
  _rrv_output=$(rclone version) || _die "rclone version failed"
  _rrv_line=$(printf '%s\n' "$_rrv_output" | head -n 1)
  case "$_rrv_line" in
    "rclone $RCLONE_TAG") ;;
    *) _die "expected rclone $RCLONE_TAG, found: $_rrv_line" ;;
  esac
  _rrv_path=$(command -v rclone)
  printf '\n%s at %s\n' "$_rrv_line" "$_rrv_path"
}

_phase_install() {
  _require_tools dpkg sudo apt-get awk grep head mktemp sha256sum sort
  _require_amd64
  printf 'Installing KeePassXC and rclone. Type your password if asked, and\n'
  printf 'press Enter when add-apt-repository asks to confirm.\n\n'
  _install_keepassxc
  _require_keepassxc_version
  _install_rclone
  _require_rclone_version
  printf '\nNext: sh %s connect\n' "$0"
}

_remote_lists() {
  rclone lsf "$REMOTE:" >/dev/null
}

_remote_configured() {
  _remote_configured_all=$(rclone listremotes) || _die "rclone listremotes failed"
  printf '%s\n' "$_remote_configured_all" | grep -q -x "$REMOTE:"
}

# Prints one line of input; fails when input has ended.
_read_line() {
  # The default IFS trims the whitespace that a paste often carries.
  if ! read -r _read_line_value; then
    printf '\nNo more input; stopping.\n' >&2
    return 1
  fi
  printf '%s\n' "$_read_line_value"
}

# Prompts on stderr without echo and prints the typed value.
_read_secret() {
  printf '%s' "$1" >&2
  if [ -t 0 ]; then
    stty -echo
  fi
  _read_secret_status=0
  _read_secret_value=$(_read_line) || _read_secret_status=1
  _restore_tty
  printf '\n' >&2
  if [ "$_read_secret_status" -ne 0 ]; then
    return 1
  fi
  printf '%s\n' "$_read_secret_value"
}

# _authorize CLIENT_ID CLIENT_SECRET: runs rclone's browser consent.
_authorize() {
  cat <<'EOF'

rclone now opens the browser at a 127.0.0.1:53682 address. If it does
not, open the link printed below.
  - Choose your Google account and touch your security key if asked.
  - On Google's consent page click Allow or Continue.
  - If the page says "Access blocked" instead, come back to this
    window and press Ctrl+C once.

EOF
  # Ctrl+C must end only rclone, so the listing below still reports.
  trap ':' INT
  rclone config create "$REMOTE" drive scope=drive.file \
    client_id="$1" client_secret="$2" --no-output || true
  trap 'exit 130' INT
}

_print_next_step() {
  printf '\nNext: sh %s fetch\n' "$0"
}

# Being offline looks like an expired token, so an existing remote is never
# deleted here.
_require_remote_lists() {
  if ! _remote_lists; then
    printf 'If the error above is about the token, run this, then connect again:\n' >&2
    printf '  rclone config delete %s\n' "$REMOTE" >&2
    _die "remote $REMOTE exists but cannot list Google Drive"
  fi
}

_create_remote() {
  printf 'Client ID (paste with Ctrl+Shift+V): '
  _create_remote_id=$(_read_line) || exit 1
  [ -n "$_create_remote_id" ] || _die "no client ID given"
  _create_remote_secret=$(_read_secret 'Client secret (stays hidden): ') || exit 1
  [ -n "$_create_remote_secret" ] || _die "no client secret given"
  _authorize "$_create_remote_id" "$_create_remote_secret"
  if ! _remote_lists; then
    rclone config delete "$REMOTE"
    _die "Google Drive is not connected"
  fi
}

_phase_connect() {
  _require_tools grep rclone
  if _remote_configured; then
    _require_remote_lists
    printf 'Remote %s is already connected.\n' "$REMOTE"
  else
    _create_remote
    printf '\nRemote %s is connected.\n' "$REMOTE"
  fi
  _print_next_step
}

# _fetch_database FILE: never replaces a copy that may hold unsynced edits.
_fetch_database() {
  if [ -e "$1" ]; then
    printf '\n%s exists and is kept.\n' "$1"
    return 0
  fi
  mkdir -p "${1%/*}" || _die "could not create ${1%/*}"
  rclone copyto "$REMOTE:$REMOTE_DATABASE" "$1" ||
    _die "download failed: $REMOTE:$REMOTE_DATABASE"
  printf '\nDownloaded %s\n' "$1"
}

# _print_remote_settings FILE: KeePassXC keeps these settings in the local
# database only, and keepassxc-cli cannot set them.
_print_remote_settings() {
  _print_remote_settings_rclone=$(command -v rclone)
  cat <<EOF

Open $1 in KeePassXC, then enter these once:
  Database > Database Settings... > Remote
  Name: $SYNC_NAME
  Download command:
    $_print_remote_settings_rclone copyto $REMOTE:$REMOTE_DATABASE {TEMP_DATABASE}
  Upload command:
    $_print_remote_settings_rclone copyto {TEMP_DATABASE} $REMOTE:$REMOTE_DATABASE
Then choose Test, Save, OK.

To sync: Database > Remote Sync... > $SYNC_NAME
EOF
}

_phase_fetch() {
  _require_tools grep mkdir rclone
  _remote_configured || _die "remote $REMOTE is not set up; run: sh $0 connect"
  _phase_fetch_file="$HOME/opt/keepass/${REMOTE_DATABASE##*/}"
  _fetch_database "$_phase_fetch_file"
  _print_remote_settings "$_phase_fetch_file"
}

main() {
  if [ "$#" -ne 1 ]; then
    _usage >&2
    exit 2
  fi
  case "$1" in
    -h | --help) _usage ;;
    install)
      _set_traps
      _phase_install
      ;;
    connect)
      _set_traps
      _phase_connect
      ;;
    fetch) _phase_fetch ;;
    *)
      _usage >&2
      exit 2
      ;;
  esac
}

main "$@"
