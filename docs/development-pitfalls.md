# Development pitfalls

Failure mechanisms that have cost time in this code base, and what to do instead. The rules that follow from them are in [engineering-rules.md](engineering-rules.md).

## Windows PowerShell 5.1

### A typed `catch` in the middle

A typed `catch` that is neither the first nor the last clause can also catch the errors meant for the clauses after it, once the code is compiled. A test seldom runs a function often enough to show it. Use at most a first and a last clause, or test the type inside one `catch`. Guard: `tests/SwCatchClauses.Tests.ps1` reads the source.

### `.Count` on a single result

A function that returns one item does not return an array, and under strict mode `.Count` on `$null` or on a single `PSCustomObject` is an error. Wrap the call in `@()` before `.Count` or an index. Example: `tests/SwCleanDevGroups.Tests.ps1`, the case with a single profile folder.

### The culture decides the sort order

`Sort-Object` sorts by the culture of the PC, so a list can come out in another order on another machine. Where the order matters (file lists, checksums, test shares), sort with `[System.Array]::Sort` and `[System.StringComparer]::Ordinal`. Guards: `tests/SwBuildFiles.Tests.ps1`, `tests/SwSetupSwapStage.Tests.ps1`, `tests/SwTestRunner.Tests.ps1`.

### Scripts that are not ASCII

Windows PowerShell 5.1 reads a script without a byte order mark in the ANSI code page, where a typographic dash or quote can end a string early. Keep `.ps1` files ASCII, or save them with a byte order mark; `quick-install.ps1` must be ASCII without one. Guards: the parse step with 5.1 in `.github/workflows/check.yml` and `tests/SwQuickInstall.Tests.ps1`.

### The module path of PowerShell 7

Windows PowerShell started from PowerShell 7 inherits its `PSModulePath`, loads modules built for 7 and loses commands such as `Get-FileHash`. Sweepr removes those folders when it starts (`Repair-SwModuleSearchPath`). Code that runs in PowerShell 7 and starts `powershell.exe` takes the variable out of the child's environment. Guards: `tests/SwVersion.Tests.ps1`, `tests/SwReleaseInstaller.Tests.ps1`.

### CLIXML on a redirected error stream

Started with `-EncodedCommand`, Windows PowerShell writes its records as CLIXML to a redirected error stream, whatever `-OutputFormat` says. A first-run progress message then looks like an error output. Pass `-Command` or `-File` where that text is read, or remove the records. Guard: `tests/SwQuickInstall.Tests.ps1`.

### Brackets in paths

5.1 reads `[ ]` in a path as a wildcard pattern in many places, including dot-sourcing and `Start-Process`, so a folder `d[1]` can match `d1`. Use `-LiteralPath` and .NET methods, and start programs through `System.Diagnostics.Process`. Guards: `tests/LiteralPath.Tests.ps1`, `tests/SwTuiBinariesBasics.Tests.ps1`.

## Scripts, processes and launchers

### A script run through `irm | iex`

The text runs in the scope of the user's session: a `param` block and any variable can overwrite the user's own, and `exit` can close the window. `quick-install.ps1` therefore runs everything inside a script block of an empty module. Guard: `tests/SwQuickInstall.Tests.ps1`.

### The same code in two files

`quick-install.ps1` runs before anything is installed and can load no file, so it carries the download functions of `lib/setup/release.ps1` between two marks. Change both blocks together; they must match character for character. Guard: `tests/SwQuickInstall.Tests.ps1`.

### Quoting code for a child process

PowerShell also reads the typographic quotes U+2018 to U+201B as single quotes, so doubling only the apostrophe lets a folder name run code. Build literals with `ConvertTo-SwPsLiteral`. Guard: `tests/ArgumentQuoting.Tests.ps1`.

### Deleting a folder that has gained entries

`Remove-Item` without `-Recurse` asks the user when a folder is not empty, and a yes removes content that nothing has checked. Delete folders with `[System.IO.Directory]::Delete($path, $false)`, which fails instead. Guard: `tests/Core.Tests.ps1`.

## Git

### The environment moves the repository

`GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE` and similar variables of the calling process point Git somewhere else than the folder being checked, and a tracked file can then look ignored. Remove the `GIT_` variables from the environment of the child process. Guard: `tests/SwPurgeGit.Tests.ps1`.

## Analyze (Go)

### Late results

A scan or measurement can finish after the user has left the folder or started it again, even for the same path. Give every request its own identity and drop results that do not carry the current one. Guard: `cmd/analyze/explorer_scan_test.go`.

## Tests

### Cleanup follows links

A junction in the test folder can lead the recursive cleanup out of it, or in a circle that never ends. Remove every link a test creates, as a link, before the cleanup runs. Example: `Remove-Links` in `tests/SwSetupSwapStates.Tests.ps1`.

### Git objects are read-only

Git writes its object files read-only, and Windows does not delete such files with the test folder. Clear the attribute in `AfterAll`. Examples: `tests/PurgeBoundary.Tests.ps1`, `tests/SwReleaseFlowCheck.Tests.ps1`.

### Known folders are remembered per process

Windows can remember the answers of `[System.Environment]::GetFolderPath` for the life of a process, so a test that changes the profile variables, or runs after one that did, may get the folder of another test. Ask in a new process. Example: `tests/SwUninstallInventoryWindows.Tests.ps1`.

### A run is judged by its result

Counting failed tests is not enough: a file that ends before its first test, a failed `BeforeAll` or a run with only skipped tests can all show none. `scripts/test.ps1` requires the result `Passed`, at least one passed test, no failed block or container and no empty file. Guard: `tests/SwTestRunner.Tests.ps1`.
