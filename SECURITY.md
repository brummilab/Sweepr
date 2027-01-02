# Security

Deutsch: [SECURITY.de.md](SECURITY.de.md)

## Report a vulnerability

Report it privately through [GitHub Security Advisories](https://github.com/brummilab/Sweepr/security/advisories/new). Please do not open a public issue for it.

One person maintains Sweepr in their free time. Security reports come first, but an answer can take a while, and there are no fixed response times.

## What belongs in the report

- the output of `sw --version` and how Sweepr was installed (installer, portable ZIP or Git clone)
- the Windows version
- the command with its options and the steps to reproduce
- what happened and what you expected
- for a removal: the affected path and the matching lines of the log (`%USERPROFILE%\.config\sweepr\operations.log`, portable `data\config\operations.log`)

Replace user names, computer names and company names.

## Supported versions

Fixes go into the `main` branch and the latest release. Older releases get no fixes.

## What is a security problem

- Sweepr deletes, moves or overwrites something that the limits below say it keeps.
- A preview deletes, uninstalls or changes something on the PC.
- Another program or user gains rights through Sweepr, or gets their own code run by it.
- An installation or update unpacks or runs a release file that does not match the published checksum, or takes it from somewhere else.

These are ordinary bugs; please use the [bug form](https://github.com/brummilab/Sweepr/issues/new?template=bug.yml):

- a crash, an error message or wrong output with none of the above
- caches that applications have to build again after `sw clean`
- what the uninstaller of another program does
- warnings from Windows or antivirus software because the files are not signed
- a case that needs someone who can already run programs under your account, as long as Sweepr gives them nothing they did not have

## Protective limits

- Sweepr's delete functions refuse `C:\Windows`, `C:\Program Files`, `C:\Program Files (x86)` and the Windows Defender folders with everything in them, the profile folder itself, and the Windows credential and certificate stores. `sw clean` also keeps key folders such as `.ssh` and `.aws`, and browser profile data.
- `--dry-run` (`clean`, `uninstall`, `purge`, `optimize`, `features`, `remove`) shows what would happen and removes nothing. The environment variable `SWEEPR_DRY_RUN=1` does the same for these commands; with it, `sw analyze` also moves nothing and the installer and `sw update` change nothing.
- `sw clean` and `sw purge` delete permanently. `sw clean` does not ask first, `sw purge` does. Both keep the paths on the whitelist (`sw clean --whitelist`).
- `sw analyze` only moves to the Recycle Bin. When that is not possible, the entry stays. It does not move links, cloud entries, protected folders or Sweepr's data folders, and it does not read the whitelist.
- `sw uninstall` starts the program's own uninstaller (Store apps are removed together with their data) and deletes no folder itself.
- In the program folder, `sw remove` deletes only files that are unchanged compared with Sweepr's file list or that Sweepr makes itself. Changed files and files from elsewhere stay.
- Sweepr never asks for administrator rights. The installer, `sw update` and `sw remove` refuse a PowerShell that was elevated to administrator through UAC.
- The release files that Sweepr downloads come from this repository's releases over HTTPS. They are unpacked or started only when their SHA-256 matches `SHA256SUMS.txt` of the same release.

## What these limits do not cover

- The checksum comes from the same place as the file. It shows that a download is complete and is the published one, not who published it: releases are not code-signed.
- The one-line commands in the README fetch a script from the `main` branch and run it without a check. To avoid that, download the release ZIP and compare its checksum by hand.
- Uninstallers of other programs and the Windows tools that `sw optimize` starts work by their own rules.
