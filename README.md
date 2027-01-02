<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/img/logo-wordmark-dark.svg">
    <img src="docs/img/logo-wordmark-light.svg" alt="Sweepr" width="480">
  </picture>
  <p><b>Clean up a Windows PC, uninstall apps, optimize, analyze disk usage, monitor the system. Free and open-source CLI.</b></p>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL_v3-blue.svg?style=flat-square" alt="License"></a>
  <p><a href="README.de.md">Deutsch</a> · <b>English</b></p>
  <p><a href="https://brummilab.github.io/Sweepr/">Project page</a> · <a href="ROADMAP.md">Roadmap</a> · <a href="CHANGELOG.md">Changelog</a></p>
</div>

## Features

- **Deep clean** (`sw clean`): remove temp files, caches, logs and browser leftovers
- **Uninstall** (`sw uninstall`): remove apps with their own uninstaller and see which install folders are left behind
- **Optimize** (`sw optimize`): optimize the system drive (needs administrator rights and AC power; healthy disk only; without a console only an SSD is trimmed), check the system image and repair it on request, run System File Checker on request, report the problems found; never restarts Windows
- **Disk analysis** (`sw analyze`): interactive disk explorer (TUI), find large files
- **Live monitoring** (`sw status`): CPU, RAM, disk, network and processes in real time
- **Project purge** (`sw purge`): remove old build artifacts (`node_modules`, `bin/obj`, ...)
- **Debloat Windows** (`sw features`): remove or turn off preinstalled Microsoft apps and optional Windows features from a reviewed list

## Quick start

Sweepr runs on Windows 10 and 11 with the built-in Windows PowerShell 5.1. Release files are at [github.com/brummilab/Sweepr/releases](https://github.com/brummilab/Sweepr/releases):

| File | Purpose |
| --- | --- |
| `sweepr-<version>-x64.zip` | Program files with `install.ps1` and the prebuilt TUI tools; regular installation. The `sw.exe` in it is for package managers and is not installed |
| `sweepr-<version>-x64-portable.zip` | The same plus the marker file `sweepr.portable`; started with `sw.exe`, runs without installation, see [Portable version](#portable-version) |
| `analyze-windows-x64.exe`, `status-windows-x64.exe` | The two TUI tools on their own; Sweepr downloads them when needed and checks them against `SHA256SUMS.txt` |
| `SHA256SUMS.txt` | SHA-256 checksums of both ZIPs and both TUI tools |

Ways to get Sweepr:

### One line in PowerShell

```powershell
irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1 | iex
```

Downloads the ZIP of the latest release, checks it against `SHA256SUMS.txt` and runs its `install.ps1`. Needs neither Git nor Go. Run it in a normal PowerShell, not as administrator; Sweepr installs for the current user only. Running it again updates or repairs the installation.

With another program folder:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1))) -InstallDir D:\Tools\sweepr
```

Give the same folder again when you repeat the line; without it, the line uses the default folder. `sw update` finds its folder by itself.

There is no release yet. Until the first one is published, the line above only reports that and installs nothing; use a [Git clone](#git-clone) until then.

### Release ZIP

Unzip `sweepr-<version>-x64.zip` into a folder of its own, not into the program folder, and run the installer in it. Afterwards the unzipped folder is no longer needed.

```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

### Portable ZIP

Install nothing: unzip the folder and run `sw.exe`, see [Portable version](#portable-version).

### Git clone

For development, or to read the code first. `install.ps1` sets the clone up where it is and copies nothing:

```powershell
git clone https://github.com/brummilab/Sweepr.git
powershell -ExecutionPolicy Bypass -File .\Sweepr\install.ps1
```

For `analyze.exe` and `status.exe` the installer uses the release files only when the source in the clone matches the release; otherwise it builds them with **Go**. To update, run `git pull` and then `install.ps1` again; `sw update` changes nothing in a clone.

### Checksum

```powershell
Get-FileHash .\sweepr-<version>-x64.zip -Algorithm SHA256   # compare with SHA256SUMS.txt
```

The checksum shows that a file is complete and is the one from the release. It is not a signature: it comes from the same place as the file, and releases are not code-signed.

## Installation with component selection

The program goes to the folder given with `-InstallDir`. Without it, `install.ps1` sets up its own folder when that is a Git clone or an installation, and otherwise installs to `%LOCALAPPDATA%\Programs\sweepr-cli`. The folder must be empty or hold a Sweepr installation, be on a local drive, have a path of at most 100 characters, and must not be inside Windows, Program Files, ProgramData or `%LOCALAPPDATA%\Temp`. Four components can be selected; the core (program files, `sw.cmd`, `sweepr.cmd`) is always installed:

| Component | Effect | Default |
| --- | --- | --- |
| `path` | Add the program folder to the user PATH | on |
| `shortcut` | Create the Start menu entry "Sweepr CLI" | off |
| `analyze` | Provide `analyze.exe` during installation | on |
| `status` | Provide `status.exe` during installation | on |

A TUI tool that is not selected is downloaded at the first `sw analyze` or `sw status`.

For a new installation the first matching rule decides:

1. `-Components path,shortcut,analyze,status`: exactly these components. Separated by spaces, the list needs quotes: `-Components "path status"`.
2. Environment variable `SWEEPR_COMPONENTS` (same format): exactly these components.
3. A real console and no `-NoPrompt`: a menu with the default preselected. Up/Down moves, Space toggles, Enter installs, Esc or Q cancels (nothing is installed, exit code 3).
4. Otherwise the default.

An unknown component name stops with exit code 2 before anything is changed.

```powershell
# Without a menu: only PATH and the status tool
powershell -ExecutionPolicy Bypass -File .\install.ps1 -Components path,status -NoPrompt
```

When Sweepr is already installed there is no menu, and PATH entry, shortcut and tools stay as they are: a PATH entry you removed does not come back. Use `-Components` to add something later.

## Update and remove

**Update:** `sw update` installs the latest release. It checks the download against `SHA256SUMS.txt`, loads nothing when Sweepr is up to date and never installs an older version. When an update fails, the previous version stays; an interrupted update is undone at the next start of `sw`. Program files you changed yourself are kept in a folder `kept-<date>` in the program folder. The portable version, a Git clone and packages from winget or Scoop are not changed; `sw update` names the right way for them.

**Remove:** `sw remove --dry-run` lists everything that would go and everything that stays, and changes nothing. `sw remove` asks `(y/N)` for the program first and then for the settings; it needs an interactive console. These stay:

- files in the program folder that are not from Sweepr or that you changed, and the `kept-<date>` folders
- the log `operations.log` and `features-removed.json`, which `sw features --restore` needs; the other settings unless you agree to remove them
- the folder of `SWEEPR_DATA_DIR`
- the folder of a Git clone; there `sw remove` only takes away the PATH entry, the shortcut, the cache and, after asking, the settings
- the cache or the settings folder when it holds a Git clone or the program folder

An installation and a Git clone of the same user share settings and cache.

Installation, `sw update` and `sw remove` refuse to run as administrator. The only exception is a PC without a normal session, with UAC switched off or the built-in administrator account.

**Reinstall once:** installations made with Git before the first release cannot be updated with `sw update`. Rename the old folder (`%LOCALAPPDATA%\Programs\sweepr-cli`), for example to `sweepr-cli-old`, run the line from [One line in PowerShell](#one-line-in-powershell), and copy files of your own back if there are any. Then delete the old folder. Settings and log are in the profile and stay.

## Portable version

The portable version needs no installation. It stores none of its own files in the user profile and does not change PATH or the Start menu.

1. Unzip `sweepr-<version>-x64-portable.zip` from the [releases](https://github.com/brummilab/Sweepr/releases) into a writable folder (for example on a USB stick).
2. Run `sw.exe` in that folder (`.\sw.exe`, `.\sw.exe clean --dry-run`, ...). It starts `sweepr.ps1` from the same folder.

Portable mode is recognized by the file `sweepr.portable` next to `sweepr.ps1`. All of Sweepr's own files then live in the `data` subfolder of the program folder: settings, whitelist and the log `operations.log` in `data\config`, caches (update check, app scan cache) in `data\cache`. The log therefore moves with the folder; `sw history` shows it, `SWEEPR_NO_OPLOG=1` turns it off. The update check runs as usual and points out new versions.

- **Update:** `sw update` updates nothing; it names the download (`sweepr-<version>-x64-portable.zip`) and exits with code 1. Download the new ZIP, replace the program files and keep the `data` folder.
- **Remove:** `sw remove` deletes nothing and exits with code 1. To remove, delete the folder itself; your own data is in `data`. `install.ps1 -Uninstall` refuses a portable folder as well.
- **Folder not writable:** If Sweepr cannot create or write its data folder, it stops with the message `Sweepr data folder is not writable: <path>. Sweepr does not fall back to your user profile.` and exit code 1. It never falls back to the user profile.
- **Other data folder:** The environment variable `SWEEPR_DATA_DIR` (also usable without the portable ZIP) sets the data folder; see [Folders](#folders). It takes precedence over `data`.

The cleanup targets of `sw clean` and the other commands are still the folders of the Windows profile; only Sweepr's own data is portable.

## Check a PC once (`sw check`)

Look at someone else's PC without installing or changing anything:

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; iwr -useb https://raw.githubusercontent.com/brummilab/Sweepr/main/check.ps1 | iex
```

`check.ps1` downloads the latest portable release into its own folder under `%TEMP%`, checks it against `SHA256SUMS.txt` (nothing runs on a mismatch), runs `sw check --report` in it (read-only, nothing is deleted) and then removes the folder. Only the HTML report remains in `%TEMP%`. In Constrained Language Mode, or when a group policy sets the execution policy to `Restricted` or `AllSigned`, it stops before the download with a message. Needs Sweepr 0.2 or later.

## Commands

```powershell
sw                           # Interactive menu
sw clean                     # Clean up
sw uninstall                 # Remove apps
sw optimize                  # Check the system, optimize the system drive
sw analyze                   # Disk explorer
sw status                    # Live system monitor
sw purge                     # Remove project build artifacts
sw features                  # Remove preinstalled apps / Windows features

sw update                    # Update to the latest release (portable, clone: names the way)
sw remove                    # Remove Sweepr from the PC (portable: deletes nothing)
sw --help                    # Help
sw --version                 # Version
```

**Look first, then delete**

```powershell
sw clean --dry-run
sw uninstall --dry-run
sw optimize --dry-run
sw purge --dry-run
sw features --dry-run        # Shows the exact commands, changes nothing
sw remove --dry-run          # Lists what would go and what stays
sw features --list           # List only (JSON when redirected)
sw features --restore        # Restore what was removed earlier (preview only with --dry-run)
sw history                   # What was removed, and when?
sw history --json

sw clean --dry-run --debug   # Preview plus detailed log
sw clean --whitelist         # Manage protected paths
sw clean --system            # Also old Windows error reports in ProgramData (administrator PowerShell)
sw clean --game-media        # Also game recordings older than 90 days (folders the recording apps create)
sw purge --paths             # Set project search folders
sw purge --list              # List projects and artifacts only (JSON when redirected)
sw analyze D:\               # Analyze another drive
sw uninstall --list          # List installed apps (JSON when redirected)
sw uninstall --rescan        # Measure all app sizes again
sw analyze --json D:\        # Disk report as JSON
```

## Debloat Windows (`sw features`)

`sw features` offers only entries from a **reviewed list** (preinstalled Microsoft apps such as Weather, News, Solitaire, Xbox apps, and optional features such as PowerShell 2.0, XPS services, Internet Explorer 11, Windows Media Player). What Windows needs to run (Store, App Installer, security, Edge, WebView2, runtimes, Hyper-V, WSL, SMB, .NET) is never offered.

- Menu with arrow keys, Space selects, Enter confirms, Esc/Q cancels. **Nothing is preselected**; Sweepr asks `(y/N)` before removing.
- Apps are removed for the current user (no administrator needed). `--all-users-future` also removes them for future users (administrator needed).
- Optional features are only turned off (not deleted) and need an administrator PowerShell. Sweepr does not request rights and never restarts; when Windows needs a restart, the last line reads "Restart Windows to finish."
- Each entry is checked again right before removal; every action is in the log (`sw history`).
- Undo with `sw features --restore`: before each removal Sweepr saves an entry in `features-removed.json` in the data folder (profile, portable or `SWEEPR_DATA_DIR`). If the list cannot be read or saved, nothing is removed; `sw remove` keeps the file like `operations.log`. `--restore` shows the saved entries in the menu (nothing preselected), `--restore --dry-run` shows the exact commands, then Sweepr asks `(y/N)`.
  - Optional features: `Enable-WindowsOptionalFeature -Online -FeatureName <Name> -NoRestart` (needs an administrator PowerShell; a restart is only reported, never performed).
  - Apps: `winget install --id <Store ID> --source msstore`; without a known Store ID or without winget, Sweepr names the Microsoft Store. If the app is already installed, only the entry is removed.
  - Entries restored successfully leave the list; failed ones stay for another attempt. `--restore` cannot be combined with `--list` or `--all-users-future`.

## Safety

Sweepr can delete files, so paths are validated and system and profile folders are protected. `uninstall`, `purge` and `remove` ask before removing. Whatever is not shown to be safe is skipped.

- Look at `clean`, `uninstall` and `purge` with `--dry-run` first, add `--debug` when needed
- `sw clean` empties the caches of npm, pnpm, pip, Go and mise only with the tool's own clean command, in the folder the tool reports; if the tool is missing or its answer is unclear, the cache stays. Office and Google Drive temporary files go only when they are older than 7 days and the app is not running
- `sw clean` ends with exit code 1 when a section stops on an unexpected error or the run cannot start; a single skipped or failed item keeps exit code 0
- `sw purge` searches the project folders (`Documents\GitHub`, `source\repos`, `Projects`, `Code`, `repos` and similar under the profile, `D:\Projects`, `D:\Code`, `D:\Development`; `sw purge --paths` replaces the list) on local drives only. In a Git repository it offers only artifacts that the repository's `.gitignore` or `.git/info/exclude` ignores, never tracked content; when Git cannot confirm it, the artifact is not offered and counted as not verified. Virtual environments (`.venv`/`venv` with `pyvenv.cfg`) and `build`, `dist`, `bin`, `obj`, `target` outside a Git repository are marked and only removed when chosen one by one; projects changed in the last 7 days are marked "recent" and left out of select all. Without an interactive console `sw purge` only lists and ends with exit code 1
- `sw uninstall` starts the app's own uninstaller and calls an app removed only when Windows no longer lists it. The list before `Continue?` shows whether an uninstaller runs silently or opens a window. `--dry-run` shows the menu and then the exact commands. Without an interactive console nothing is uninstalled: it lists the apps and ends with exit code 1, as it does when a selected app was not removed
- `sw uninstall` deletes no folders. It names install folders that are left behind, with their size; "shared or unclear" means something else may still use the folder. Check for your own files before you delete one
- Store apps are removed together with their data. In a PowerShell elevated to administrator through UAC, desktop apps installed only for your user account are shown but cannot be selected
- `clean` and `purge` delete permanently; files deleted in `sw analyze` go to the Recycle Bin
- `sw analyze` shows OneDrive and other cloud folders but never deletes in them; files that are only online count as 0 bytes on the disk and appear as "online". Links, protected folders and Sweepr's data folders cannot be deleted there either. `sw analyze` does not read the whitelist yet
- Run as a normal user; system steps run only in an administrator PowerShell. Installation, `sw update` and `sw remove` refuse to run as administrator
- Protect paths with `sw clean --whitelist`. Entries may be in quotes (like "Copy as path"), contain `/` instead of `\` and use `%VAR%` and `~` (profile folder). Entries with `*` or `?` also protect all subfolders. The file is written as UTF-8 (with BOM); non-ASCII characters work. The same spellings apply to `purge_paths.txt`.
- Activity is logged in `%USERPROFILE%\.config\sweepr\operations.log` (portable: `data\config\operations.log`; `sw history`; turn off with `SWEEPR_NO_OPLOG=1`)
- `C:\Windows`, `C:\Program Files`, Windows Defender folders and the profile root are never touched

Please report security issues privately through [GitHub Security Advisories](https://github.com/brummilab/Sweepr/security/advisories/new), not as a public issue. Details: [SECURITY.md](SECURITY.md).

## Folders

| | Installed (default) | Portable | with `SWEEPR_DATA_DIR=<folder>` |
| --- | --- | --- | --- |
| Command | `sw`, `sweepr` | `sw.exe` in the program folder | as installed |
| Programs (incl. TUI tools in `bin\`) | `%LOCALAPPDATA%\Programs\sweepr-cli` | the unzipped folder | as installed |
| Configuration and log | `%USERPROFILE%\.config\sweepr` | `<program folder>\data\config` | `<folder>\config` |
| Cache | `%USERPROFILE%\.cache\sweepr` | `<program folder>\data\cache` | `<folder>\cache` |
| Update source | latest release of `brummilab/Sweepr` (Git clone: `git pull`) | new ZIP from the releases | as installed |

- **Configuration and log** hold the whitelist (`whitelist.txt`), `operations.log`, the search folders of `sw purge` (`purge_paths.txt`), the list of the last `sw clean` (`clean-list.txt`), the debug log (`--debug`) and the settings of `sw status`.
- **Cache** holds the measured app sizes of `sw uninstall` and the update check data. The TUI tools `analyze.exe` and `status.exe` are not here but in the program folder under `bin\`.
- **`SWEEPR_DATA_DIR`** takes precedence over portable mode and the profile. A relative path is resolved against the current folder. If the folder is not writable, Sweepr stops instead of falling back to the profile. `sw remove` and `install.ps1 -Uninstall` remove only the installation, name the data folder and never delete it.
- The active data and cache folder is always protected like a whitelist entry, even when it lies inside a cleanup target.

Sweepr is not yet available through winget or Scoop. Releases are not code-signed.

## Development

```powershell
.\scripts\test.ps1                 # Pester and Go tests
Invoke-Pester -Path .\tests        # PowerShell tests only
go test ./cmd/...                  # Go tests only
go build -o bin\analyze.exe .\cmd\analyze
go build -o bin\status.exe .\cmd\status
.\sweepr.ps1 clean --dry-run
```

Every push and pull request to `main` runs the GitHub Actions workflows **Validation** (Pester under PowerShell 5.1 and 7, Go tests, Windows builds) and **Check** on `windows-latest`, plus the gate on Linux.

The gate must be green before every merge:

```bash
./scripts/gate.sh                  # gofmt, go vet/test, Windows build, PowerShell syntax, Pester
```

On Windows (Git Bash) all Pester tests run; elsewhere the full suite runs and only the known Windows-only failures are allowed.

Rules for changes (safety, compatibility, CI, release): [docs/engineering-rules.md](docs/engineering-rules.md). Planned work: [ROADMAP.md](ROADMAP.md). The project page (GitHub Pages) lives in `site/` and is published automatically when it changes.

## License

GPL-3.0, see [LICENSE](LICENSE).
