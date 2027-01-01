# Roadmap

[Deutsch](ROADMAP.de.md) · **English**

Planned work. The order may change. Please report wishes and bugs as an [issue](https://github.com/brummilab/Sweepr/issues).

## Done

- **Core features:** `sw clean`, `sw uninstall`, `sw optimize`, `sw purge`, disk explorer `sw analyze` and system monitor
  `sw status`
- **Safety:** protected system and profile folders, whitelist, `--dry-run` for everything that deletes, Recycle Bin for
  files deleted in `sw analyze`, log `operations.log` with `sw history`
- **Portable version** (runs from a USB stick, for example; data stays in the program folder) and **installation with component selection**
- **Debloat Windows** (`sw features`): reviewed list of preinstalled apps and optional features, with `--restore` to bring
  them back
- **Check a PC once** (`sw check`): read-only, with an HTML report, no installation
- Launcher `sw.exe`, notice about new versions
- Leaner `sw analyze` and `sw status`; `sw analyze` shows OneDrive folders without deleting in them
- `sw clean` reworked: `--system` now only removes old Windows error reports in `ProgramData` (the targets under `C:\Windows` had no effect), exit code 1 when a section stops; developer and application caches reworked: tool caches only through the tool's own command, Office and Drive temporary files only when old and the app is closed, game recordings only from the recording apps' own folders
- `sw purge` reworked: in Git repositories only ignored artifacts, never tracked content; virtual environments, artifacts without Git and recently changed projects only when chosen; new `--list` (JSON when redirected); without a console it only lists
- Installation, `sw update` and `sw remove` reworked: always the latest release as a ZIP with a checksum check, without Git; a failed or interrupted update leaves the previous version; `sw remove --dry-run` shows what would go; a Git clone is never deleted

## Next

- **First release** for the new installation and `sw update`, with prebuilt `analyze` and `status` tools, so both run without Go again
- **Fix known bugs:** release workflow, paths with special characters, smaller bugs from
  the last review
- **Rework the core:** rebuild history (`sw history`), protection and deletion logic, log and command dispatch, each with
  tests first
- **Acceptance on real Windows 10 and 11 PCs** (installation, portable, `sw features`, `sw check`)

## After that

- Commands `clean`, `purge`, `optimize` and `uninstall` on the reworked core
- Polish for `sw features` and the `sw check` report, one health check for all commands
- All Go and PowerShell tests fully in CI

## Later

- Installation through **winget** and **Scoop**
- Introduction on Reddit
- **Desktop app with a window** (Rust with egui) as a second way to use Sweepr next to `sw`, built from the same behaviour descriptions and tests as the command line. The Go parts (`sw.exe`, `status`, `analyze`) move first: their current behaviour is recorded, and the Rust version must give the same answers before it replaces them
