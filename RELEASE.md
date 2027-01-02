# Releasing Sweepr

A release is built by the `Release` workflow on GitHub as a draft. The maintainer checks the draft on a Windows PC and publishes it by hand. Nothing is published automatically.

`<version>` stands for the three numbers in `VERSION`, for example `0.2.0`. There are no pre-releases. The tag and the title of a release are `v<version>`; GitHub creates the tag when the release is published.

## Before the first release

Switch on "Immutable releases" in the repository settings. From then on the tag and the files of a published release are fixed; its text can still be edited.

## 1. Prepare

Bring these changes to `main`, in one commit or several:

- the new version in `VERSION`,
- the same version in `$script:SwFallbackVersion` in `lib/core/version.ps1`,
- `<version> - <date>` instead of `Unreleased` in `CHANGELOG.md` and instead of `Unveröffentlicht` in `CHANGELOG.de.md`, for example `0.2.0 - 2027-01-15`, the same in both files.

Only the last of these commits has to be green: wait until `Check` and `Validation` are green for it. Red runs of the ones before it do not matter. Push nothing else to `main` until the release is published.

## 2. Start the workflow

On GitHub open Actions > Release > Run workflow, choose the branch `main` and tick "Create a draft release". Without the tick the run is only a trial: it builds and tries the files but creates no draft.

## 3. When a run is red

Follow the message of the failed job. Delete the draft if there is one, then start the workflow again.

The draft is on the "Releases" page of the repository, marked "Draft"; only people with write access see it. To delete it, click the trash icon next to it there and then "Delete this release".

After a change on `main`, always start the workflow with "Run workflow", never with "Re-run": a repeated run takes the old commit.

Never delete a tag. The version stays the same as long as it was never published.

## 4. Check and publish

Work through the checklist below, which includes publishing. Do not change the tag or the "Target" of the draft.

If GitHub refuses to publish the draft, delete it and start the workflow again.

### Checklist

Use a normal Windows PC without Git and without Go. "PowerShell" means Windows PowerShell from the Start menu, not started as administrator.

If the answer to any of points 1 to 8 is no, do not publish. Delete only the draft.

1. The draft is called `v<version>`, has five files and its text is right. The link to the German version does not work yet. When you edit the draft, "Target" shows the commit from the summary of the run. If the page shows no commit there, the green job `draft` is enough, because it has checked the commit. The five files are:
   - `sweepr-<version>-x64.zip`
   - `sweepr-<version>-x64-portable.zip`
   - `analyze-windows-x64.exe`
   - `status-windows-x64.exe`
   - `SHA256SUMS.txt`
2. Download `sweepr-<version>-x64.zip` in the browser. `Get-FileHash .\sweepr-<version>-x64.zip` shows the same value as `SHA256SUMS.txt`.
3. First release only: if the old folder `%LOCALAPPDATA%\Programs\sweepr-cli` exists, rename it. For later releases, leave the previous version installed.
4. Unzip the file into a new folder and run `powershell -ExecutionPolicy Bypass -File .\install.ps1` there. If a selection appears, confirm it with Enter. The final message names the new version.
5. Open a new PowerShell window. `sw --version` shows the new version.
6. `sw status` and `sw analyze` open, show values and close with `q`.
7. `sw clean --dry-run` shows a preview and ends without an error.
8. Run `sw remove`. Answer the first question with `y` and the second one, about the settings, with `n`. The message confirms the removal, and in a new window `sw` no longer exists.
9. From the second release on, first install the previous version with the line from the [README](README.md#one-line-in-powershell); it still fetches the previous one. Then, for every release, publish the draft on GitHub with "Set as the latest release" switched on. The release page now names the same commit, and the link to the German version works.
10. First release: run the line from the README in a new window; afterwards `sw update` says that Sweepr is up to date. Later releases: `sw update` brings the previous version to the new one.

If point 10 fails or the release names a wrong commit, the release is already public. Follow it with a higher version.

## 5. Afterwards

After the first release only, remove the sentences that say there is no release yet:

- `README.md` and `README.de.md`, in the section about the one line in PowerShell
- `site/index.html` and `site/de/index.html`, in the note below the line

## Rules

- Always replace a withdrawn release with a higher version. `sw update` never goes back to an older one.
- Do not rename the repository. Updates do not follow the redirect from the old name.
