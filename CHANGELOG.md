# Changelog

What changes for users of Sweepr, newest version first.

## Unreleased

- First release: a command-line tool for Windows 10 and 11 that installs for the current user, updates with `sw update` and is also available as a portable version.
- `sw clean` deletes temporary files, caches and logs; `sw clean --dry-run` only shows what would go.
- `sw uninstall` removes programs with their own uninstallers and names installation folders that are left behind.
- `sw features` removes preinstalled apps and turns off optional Windows features; `sw features --restore` helps to bring them back.
- `sw check` looks over the PC once and reports what it finds, without changing anything.
- `sw optimize` checks the health of the system and, in an administrator PowerShell, optimizes the system drive.
- `sw analyze` shows which folders and files take up space and can move them to the Recycle Bin.
- `sw status` shows processor, memory, disks, network and the busiest programs live.
- `sw purge` finds build and package folders of old projects and permanently deletes the selected ones.
- `sw history` shows what Sweepr has removed.

### If you already have Sweepr installed

- Reinstall once: rename the old program folder (by default `%LOCALAPPDATA%\Programs\sweepr-cli`), run the [installation line](https://github.com/brummilab/Sweepr#one-line-in-powershell) and copy your own files back from the old folder.
