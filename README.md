# workstation-scripts

POSIX shell utilities for workstation administration and configuration.

## Scripts

Run the `macos/` scripts from a checkout: they source `macos/lib/` relative to their own path, so a copy or a symlink
to a script does not run. The `linux/` scripts are self-contained and run from anywhere.

### macos/mount-smb.sh

Mounts an SMB share on macOS with safe defaults.

```sh
macos/mount-smb.sh [-h|--help] [-o extra_opts] [--] <//user@server/share> <mount_point>
```

Arguments:
- `<//user@server/share>`: SMB share URL or UNC path (e.g. `//user@server/share` or `smb://server/share`).
- `<mount_point>`: Local directory where the share will be mounted.

Options:
- `-o extra_opts`: Additional comma-delimited options passed to `mount -t smbfs`. May be specified multiple times.
- `-h`, `--help`: Show usage.
- `--`: Treat subsequent arguments as positional arguments.

Behavior:
- Runs as the unprivileged user so the mounted share is owned by and accessible to that user account;
  rejects running as root.
- Prompts for sudo only if needed to create or chown the mount point (e.g. when mounting under
  `/Volumes`).
- Applies default mount options: `nodatacache`, `nomdatacache`, and `nobrowse`.
- Normalizes share URLs by stripping leading `smb:`, reducing leading slashes to `//`, and removing trailing slashes.
- Rejects URLs with a password embedded before the `@` (e.g. `smb://user:pass@server/share`); it
  leaks into `ps` output and shell history. Omit the password and let macOS prompt or use Keychain.
- Creates the mount point directory if it does not already exist, and removes it again if the
  mount fails, but only if this run created it.
- Disables Spotlight indexing on the mount point via `mdutil -i off`.
- Requires macOS (Darwin).

Examples:

```sh
# Basic mount in home directory
macos/mount-smb.sh //user@nas.local/share ~/mnt/share

# Mount under /Volumes (prompts for sudo only to prepare /Volumes/nas)
macos/mount-smb.sh //user@nas.local/share /Volumes/nas

# Full SMB URI with extra mount options
macos/mount-smb.sh -o ro,nostreams smb://nas.local/data ~/mnt/data
```

### macos/keep-awake.sh

Prevents macOS from sleeping when idle or when the laptop lid is closed.

```sh
macos/keep-awake.sh [-h|--help] [--] [command [args...]]
```

Arguments:
- `command [args...]`: Optional command to run. When specified, executes the command under `caffeinate` while sleep is
  disabled, restores original sleep settings on completion, and exits with the command's exit code. When omitted, keeps
  the system awake interactively until interrupted with `Ctrl-C`.

Options:
- `-h`, `--help`: Show usage.
- `--`: Treat subsequent arguments as a command.

Behavior:
- Disables sleep via `pmset -a disablesleep 1` and runs `caffeinate`.
- If a command is specified, executes that command under `caffeinate` and exits with the command's exit code.
- If no command is specified, keeps the system awake until interrupted with `Ctrl-C`.
- Maintains a background `sudo` keep-alive loop so authentication does not expire during long executions.
- Restores original sleep settings on exit or signal (`SIGINT`, `SIGTERM`, `SIGHUP`).
- Requires macOS (Darwin) and sudo access for `pmset`.

Examples:

```sh
# Keep awake interactively until Ctrl-C
macos/keep-awake.sh

# Keep awake while running a long task
macos/keep-awake.sh claude
```

### macos/prune-caches.sh

Prunes caches and unused Docker data, then reports disk usage.

```sh
macos/prune-caches.sh [-h|--help] [-n|--dry-run] [--install-agent]
```

Options:
- `-n`, `--dry-run`: Print each action as `would remove <path>` or `would run <command>` and change nothing.
- `--install-agent`: Write `~/Library/LaunchAgents/local.workstation-scripts.prune-caches.plist` and load it with
  `launchctl bootout` then `launchctl bootstrap`, replacing a loaded agent. The agent runs this script daily at
  10:00, logs to `~/Library/Logs/prune-caches.log`, keeps the previous run in `prune-caches.log.1`, and gets a `PATH`
  that includes `/opt/homebrew/bin`, `~/.local/bin` and the default fnm Node. The plist is checked with
  `plutil -lint`. With `--dry-run`, prints what would be written and run.
- `-h`, `--help`: Show usage.

Behavior:
- Runs `brew cleanup --prune=all`.
- Wipes download and build caches, which are fetched again on next use: `npm cache clean --force`, `uv cache clean`,
  and `pip3 cache purge`. Runs `pre-commit gc`. Removes the Go build cache, `~/Library/Caches/esphome`, and `_npx`
  installs unmodified for 2 days. Also cleans `npm-cache` and `uv-cache` under `$PRUNE_SANDBOX_CACHE_DIR`
  (default `/private/tmp/claude`). A cache whose directory does not exist, or a uv cache that stays in use for 30
  seconds, is skipped.
- Runs `docker image prune -a -f --filter until=168h`, `docker volume prune -f`, and `docker builder prune -f`.
  This removes images that no container uses and that were added to the local image store over 7 days ago (locally
  built ones included), and unused anonymous volumes. Stopped containers and named volumes are left alone. Docker is
  skipped unless `$DOCKER_HOST` or the current context is a local `unix://` socket.
- Removes Terraform plugin cache versions that no `.terraform.lock.hcl` under the source directories pins, plus every
  symlink in the cache. The cache is `$TF_PLUGIN_CACHE_DIR` (default `~/.terraform.d/plugin-cache`); the source
  directories are the colon-separated `$PRUNE_SRC_DIRS` (default `~/src`). Skipped if a source directory is missing or
  holds no lock files.
- Removes Claude session directories, scratchpads (`s/<id>`), and loose files under `$PRUNE_CLAUDE_TMP_DIR` (default
  `/private/tmp/claude-<uid>`) that contain nothing modified in the last 2 days. `bash-edit-diff` and
  `plugin-tool-staging` are kept, and symlinks are never followed.
- In each Hugging Face repo under `$HF_HUB_CACHE` (default `~/.cache/huggingface/hub`), keeps the snapshots that
  `refs/` names and the newest by modification time. Removes the other snapshots, and blobs over 60 minutes old that no
  kept snapshot links to. A repo with no snapshots is left alone.
- Removes the VS Code extension directories that `~/.vscode/extensions/.obsolete` names (needs `jq`), and the entries in
  `Code/CachedExtensionVSIXs` and `Code/logs` under `~/Library/Application Support` with nothing modified in the last
  2 days.
- Prints `df -h /System/Volumes/Data` and shows a macOS notification at 80% used or more.
- Reports a missing tool or an unreachable Docker daemon on stderr and skips it.
- Requires macOS (Darwin).

Examples:

```sh
# Preview what would be removed
macos/prune-caches.sh --dry-run

# Prune
macos/prune-caches.sh

# Install the daily LaunchAgent
macos/prune-caches.sh --install-agent
```

### macos/wifi-roam-log.sh

Streams the kernel Wi-Fi roam rows. The unified log keeps them for about a day; a LaunchAgent running this script keeps
them in a file.

```sh
macos/wifi-roam-log.sh [-h|--help] [-n|--dry-run] [--install-agent]
```

Options:
- `-n`, `--dry-run`: Print `would run <command>` and change nothing.
- `--install-agent`: Write `~/Library/LaunchAgents/local.workstation-scripts.wifi-roam-log.plist` and load it with
  `launchctl bootout` then `launchctl bootstrap`, replacing a loaded agent. The agent runs this script at login
  (`RunAtLoad`), restarts it if it exits (`KeepAlive`), and appends its output to `~/Library/Logs/wifi-roam.log`.
  The plist is checked with `plutil -lint`. With `--dry-run`, prints what would be written and run.
- `-h`, `--help`: Show usage.

Behavior:
- Runs `log stream --style compact --predicate 'process == "kernel" AND (eventMessage CONTAINS "handleBssTransEvent"
  OR eventMessage CONTAINS "Link down because assoc fail" OR eventMessage CONTAINS "handleRoam")'`, which matches
  kernel BSS transition, association failure and roam rows. The predicate omits the kernel source line
  numbers (`@402`), which change between macOS builds.
- The log file is never rotated; delete it when the data is no longer needed.
- Remove the agent with `launchctl bootout gui/<uid>/local.workstation-scripts.wifi-roam-log` and delete the plist.
- Requires macOS (Darwin).

Examples:

```sh
# Preview the command
macos/wifi-roam-log.sh --dry-run

# Stream roam rows to the terminal
macos/wifi-roam-log.sh

# Install the LaunchAgent
macos/wifi-roam-log.sh --install-agent
```

### macos/setup.sh

Locks the Dock size, links the bash dotfiles, and makes Homebrew bash the login shell.

```sh
macos/setup.sh [-h|--help] [-n|--dry-run]
```

Options:
- `-n`, `--dry-run`: Print each action as `would run <command>` and change nothing.
- `-h`, `--help`: Show usage.

Behavior:
- Sets `com.apple.dock` `tilesize` to 48, `magnification` to false, and `size-immutable` to true, so dragging the Dock
  separator cannot resize it. Runs `killall Dock` only if a setting changed.
- Symlinks `~/.bashrc` and `~/.bash_profile` to `macos/dotfiles/bashrc` and `macos/dotfiles/bash_profile` in this
  checkout. After moving the checkout, rerun the script to repoint the links. Fails before changing anything if either
  target exists as anything else; move it aside first.
- Runs `brew install bash` if `$(brew --prefix)/bin/bash` is missing, adds it to `/etc/shells` with `sudo tee -a`, and
  runs `chsh -s` on it. New login shells pick it up; log out and back in for GUI apps.
- Skips every setting that already has the wanted value.
- Runs as the unprivileged user; rejects running as root. Prompts for sudo only to edit `/etc/shells`.
- Requires macOS (Darwin) and Homebrew.

Examples:

```sh
# Preview the changes
macos/setup.sh --dry-run

# Apply them
macos/setup.sh
```

### linux/setup.sh

Turns on the battery charge threshold and disables the rootful Docker daemon on a laptop that runs rootless Docker.

```sh
sh setup.sh [-h|--help] [-n|--dry-run]
```

Options:
- `-n`, `--dry-run`: Print each action as `would run <command>` and change nothing.
- `-h`, `--help`: Show usage.

Behavior:
- Enables the UPower charge threshold with `busctl call ... EnableChargeThreshold b true`, which polkit allows for the
  active session without sudo. Skipped when there is no battery or UPower reports no threshold support.
- When the user unit `docker.service` is enabled, runs `sudo systemctl disable --now` on whichever of `docker.socket`
  and `docker.service` are enabled at the system level, socket first so it cannot restart the service. Rootless Docker
  runs its own dockerd and containerd and is unaffected; the system `containerd.service` is left alone for other
  runtimes. Skipped when rootless Docker is not enabled.
- Skips every setting that already has the wanted value.
- Runs as the unprivileged user; rejects running as root. Prompts for sudo only to disable the Docker units.
- Requires Linux with UPower and systemd. Does not pin the power profile, which the desktop's power menu sets.

Examples:

```sh
# Preview the changes
sh setup.sh --dry-run

# Apply them
sh setup.sh
```

### linux/kdbx-drive.sh

Prepares Ubuntu to sync a KeePass database with Google Drive through KeePassXC's Remote Sync and rclone. The
[procedure](#keepass-database-on-google-drive-from-linux) shows where each phase fits.

```sh
sh kdbx-drive.sh [-h|--help] <install|connect|fetch>
```

Phases:
- `install`: Install KeePassXC 2.8.0 or later from `ppa:phoerious/keepassxc`, and the rclone release package that the
  script pins, after checking its signature against the pinned rclone key and its SHA-256 against the signed list.
- `connect`: Prompt for a Google OAuth client ID and secret (the secret is not echoed), open the browser for consent,
  and create the rclone remote `kdbx-file`.
- `fetch`: Download `keepass/Database.kdbx` from the remote to `~/opt/keepass/Database.kdbx`, then print the Remote
  Sync download and upload commands, with the resolved rclone path, to enter in KeePassXC.

Options:
- `-h`, `--help`: Show usage.

Behavior:
- `install` uses `sudo` for `apt-get` and `add-apt-repository`, and installs nothing from a download that fails
  verification.
- `connect` requests only the `drive.file` scope: rclone sees the files it uploaded and nothing else in the Drive.
- `connect` never replaces an existing `kdbx-file` remote. If that remote cannot list Drive, `connect` fails and
  prints the command that deletes it.
- `fetch` never replaces an existing local copy, which may hold unsynced edits. It prints the settings either way.
- Requires Ubuntu on amd64.

Examples:

```sh
# Install KeePassXC and rclone
sh kdbx-drive.sh install

# Authorize rclone for Google Drive
sh kdbx-drive.sh connect

# Download the database and print the Remote Sync settings
sh kdbx-drive.sh fetch
```

## KeePass database on Google Drive from Linux

Linux has no Google Drive client, so each Linux machine keeps a local copy of the database, and KeePassXC's Remote Sync
merges it with the copy on Drive through rclone. Other devices open the Drive file with Google's own clients.

KeePassXC keeps the Remote Sync settings in the local copy and never uploads them, and `keepassxc-cli` cannot set them.
Each Linux machine enters them once, by hand; `fetch` prints exactly what to enter.

### Once per Google account: create the OAuth client

A Personal mode client works only for the account that created it, including an account in Advanced Protection.

1. Open <https://console.cloud.google.com/auth/overview/personal>.
2. Choose **Create a new project**.
3. Choose the application type **Desktop app**, leave the AI agent box unticked, accept the terms, and continue.
4. Keep the dialog with the client ID and secret open: the secret cannot be shown again. Save both in an entry of the
   KeePass database.
5. Open <https://console.cloud.google.com/apis/library/drive.googleapis.com>, select the new project, and click
   **Enable**.
6. If the project's left panel offers **Data Access**, add the scope `https://www.googleapis.com/auth/drive.file` there
   and no other.

### First machine: put the database on Drive

rclone sees only files it uploaded, so it uploads the database once, as a new Drive file.

1. Run `install` and `connect`.
2. Put the database at `~/opt/keepass/Database.kdbx`, renaming it if it has another name, and upload it:

   ```sh
   rclone copyto ~/opt/keepass/Database.kdbx kdbx-file:keepass/Database.kdbx
   ```

3. Run `fetch`. It keeps the local copy and prints the Remote Sync settings. Open the database in KeePassXC and enter
   them under **Database > Database Settings... > Remote**.
4. Point every other device at the new file, `My Drive/keepass/Database.kdbx`.

KeePassXC runs the commands without a shell, so `~`, `$HOME`, and pipes do not work in them.

### Each later machine

1. In a browser, download
   [`kdbx-drive.sh`](https://github.com/kjiwa/workstation-scripts/blob/main/linux/kdbx-drive.sh) from GitHub.
2. Run `sh ~/Downloads/kdbx-drive.sh install`.
3. Run `sh ~/Downloads/kdbx-drive.sh connect`, copying the client ID and secret from their entry in the database on
   another device.
4. Run `sh ~/Downloads/kdbx-drive.sh fetch`. It downloads the database to `~/opt/keepass/Database.kdbx` and prints the
   Remote Sync settings.
5. Open the database in KeePassXC and enter the settings under **Database > Database Settings... > Remote**, then
   choose **Database > Remote Sync... > Google Drive**.

### Daily use

- On Linux, save, then choose **Database > Remote Sync... > Google Drive**. It does not run on its own.
- In KeePassDX, when it warns that the file changed elsewhere, choose **Merge** before saving.

## Development

Run the test suite and repository consistency checks:

```sh
./bin/check.sh
```

`bin/check.sh` validates script executability, lints with ShellCheck (or `sh -n`), syntax-checks the files under any
`dotfiles/` directory with `bash -n`, checks markdown formatting, and runs the unit test suite (`tests/run.sh`).
