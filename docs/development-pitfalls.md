# Windows CLI development pitfalls

Read only the section matching the change. [Engineering rules](engineering-rules.md) own current safety and compatibility policy; this reference explains verified failure mechanisms from the October 2026 Windows review.

## PowerShell path and Git probes

Windows PowerShell 5.1 can return no item for a missing `.git` path without the expected exception, including under bracket-containing paths. Absence of an exception is not proof of existence. The purge ancestor probe uses `File.GetAttributes` and classifies only file/path-not-found errors as missing; other failures retain the candidate. Read its current implementation in [lib/clean/projects.ps1](../lib/clean/projects.ps1) before changing the probe.

Git for Windows rejects `GIT_CONFIG_GLOBAL=NUL` in the tested configuration; the isolated purge process uses `/dev/null`. Preserve its Git environment isolation, literal case-insensitive pathspecs and explicit UTF-8 output decoding. Test a tracked artifact and an eligible untracked artifact under the same bracket-containing path. A test that only expects zero candidates can pass because discovery is entirely broken. [PurgeBoundary.Tests.ps1](../tests/PurgeBoundary.Tests.ps1) includes these controls, Unicode paths and inherited index/pathspec overrides.

## CMD launchers and PowerShell binding

Do not turn paths or arguments into interpolated PowerShell source. The generated launcher uses `DisableDelayedExpansion` and native `-File` argument forwarding. Its `(goto)` transfer also supports removing the running batch file; changing that sequence can lose scoped environment variables, report a missing batch file or overwrite the child's exit status.

Root and command-local flags have different PowerShell binding paths: a long root help flag may arrive in remaining arguments, while a short help flag may bind to the root switch even for a child command. Exercise both routing and the real generated launcher. [SwSetupLaunchers.Tests.ps1](../tests/SwSetupLaunchers.Tests.ps1) covers the content of the launchers, special characters, command-local flags and exit status after self-removal.

When checking decoded JSON argument arrays in PowerShell 5.1, assign the decoded value before asserting its elements. Wrapping the conversion pipeline in an array can count one emitted array object rather than its individual arguments, falsely suggesting argument loss.

PowerShell pipelines unwrap a single result to a scalar. Keep a collection-shaped result with `@(...)` before inspecting its count or indexing it, and test zero, one and multiple matches. The real uninstall search found the one-match case that multi-match fixtures missed; [SwUninstallCommandMenu.Tests.ps1](../tests/SwUninstallCommandMenu.Tests.ps1) keeps that regression.

## Test isolation and false success

A global `git` function left by one Pester file can intercept later tests that need the real executable. A passing isolated file does not prove suite isolation. Pester callbacks can also inherit the caller's local variables: a fixture named `$Health` resolved to `Main`'s health hashtable instead of its expected status string. Use a uniquely named, explicitly scoped fixture and inspect the runtime value before changing production logic. Keep mocks file-scoped, restore modified process environment in `finally` or teardown, and run the full suite after changes to shared mocks.

For process-tree timeout fixtures, have the parent record the spawned child PID immediately. Waiting for a cold child PowerShell to write its own PID can fail on CI even when cancellation works. Keep a positive child-existence assertion, verify termination, and bound fixture cleanup by both PID and start time; do not change production timeouts to accommodate the harness.

Menu-output tests launch one owned native process with redirected streams and bounded cleanup. Windows PowerShell 5.1 `Receive-Job` also consults Workflow adapters: a missing/empty persistence path can fail a menu test even when its own job started correctly. This reproduced on the unchanged baseline while the isolated menu case passed; avoid involving unrelated job adapters in a native-process test.

Use the runner's result and exit status, not a count of matching output lines. [SwTestRunner.Tests.ps1](../tests/SwTestRunner.Tests.ps1) executes child runners with real passing, failing, empty and skipped suites plus native Go failures. Keep positive controls alongside refusal cases; an always-failing runner is not a safety improvement.

For Windows VM tests launched as SYSTEM, create a private fixture profile before starting jobs, and set process-local `USERPROFILE`, `APPDATA` and `LOCALAPPDATA`. Set `SystemTemp`, `TEMP` and `TMP` together to an unprotected fixture directory outside Windows and other protected roots. Setting only `TEMP` and `TMP` can leave Pester or .NET using the system temp directory. Do not change the host's permanent environment or weaken production protection for test fixtures. If Pester is installed outside standard module locations, prepend that directory to process-local `PSModulePath` so child PowerShell processes can find it too.

A long `prlctl exec` encoded command can report a guest-session error while a short command still succeeds. Confirm guest availability with a short read-only command, then stage the fixture script in the shared folder and invoke it with a short encoded wrapper. Keep the runner and its baseline files outside the source directory, so that they are neither discovered as tests nor shipped.

When copying a source archive from macOS, exclude AppleDouble `._*` files and extended attributes at export. Those metadata files can be discovered as tests or shipped files on Windows. Inspect the extracted inventory before interpreting a new parse or discovery failure as a product bug. Keep machine-specific runners and temporary paths outside tracked documentation.

On physical Windows, keep the isolated temporary root short: fixture GUIDs plus realistic application paths can exceed Windows PowerShell 5.1 path limits before the test reaches production code. File symbolic-link fixtures separately require the creation privilege; do not count a fixture setup refusal as a passed protection test. Record it separately from the privileged VM/CI run. Keep Go deletion fixtures out of the protected Public tree as well: an intended positive fixture there is correctly refused before its target assertion. Never weaken production policy to make that fixture pass.

## Asynchronous Analyze actions

Two scans can target the same path and still represent different requests. Establish request identity before dispatch, then validate both identity and path when accepting results. Separately test that busy deletion rejects action keys and still permits quit. [explorer_scan_test.go](../cmd/analyze/explorer_scan_test.go) and [explorer_delete_test.go](../cmd/analyze/explorer_delete_test.go) cover these boundaries; path equality alone or a busy rendering state does not enforce them.

## Native evidence and release evidence

Cross-compilation proves the Go source builds for Windows; it does not exercise PowerShell, junction behavior, shell recycling or CMD quoting. Use actual Windows fixtures for those surfaces and mock destructive third-party owner commands. Preserve dry-run and positive eligible-target controls alongside protected-target tests.

A passing CI run and pushed source do not establish delivery in a published release. Keep source, native validation and release evidence separate, and verify the actual release channel before telling users an update contains a fix.

## Replacing a running installation

Windows refuses to rename a folder while a file in it or in a subfolder is open, and a file while it is open itself. A terminal whose current folder is the program folder is enough to block the folder. Exchange its parts instead of the folder, and expect each rename to fail: a virus scanner can hold a file for a moment. Replacing a file also fails when the target is read-only or is a running program.

`File.Replace` is not a safe single step. When it fails with error 1176 and no backup name was given, the replaced file no longer exists under its name. Rename over the target, or pass a backup name and restore from it.

In Windows PowerShell 5.1 a typed `catch` that is neither the first nor the last clause of its `try` can also take the errors of the clauses after it. This starts once PowerShell has compiled the code, so a test with few calls passes. A file held by another program was taken for a missing one that way. Put the types into one clause, `catch [A], [B] { }`, or sort the error out inside a single `catch`. Locked by `tests/SwCatchClauses.Tests.ps1`.

On Ctrl+C PowerShell runs `finally` but not `catch`. A way back that stands only in `catch` is skipped, so put it in `finally` and decide there by a flag whether the work was finished. This was observed with `Stop()` on PowerShell 7.4 on Linux; Windows PowerShell 5.1 and a real console are not verified yet.

A familiar directory name such as `bin` or `lib` does not establish ownership of its contents. Delete only files that the file list names with the same hash, and test a changed file, a foreign file in a shared folder and a linked ancestor independently.

## Release source and native tools

A clone uses the release files of `analyze` and `status` only when the native source matches the release tag. A shallow clone may lack the tag even when the source is unchanged; missing evidence must not silently select an older binary. Test unrelated source changes separately from native source changes.

## Parent selections and accounting

Whitelist canonicalization can add a second row for a junction's final path. Keep the pattern, literal root, directory prefix and wildcard flag associated for every added row; expanding only some parallel arrays makes later wildcards use another pattern or index past the end. [CleanupBoundary.Tests.ps1](../tests/CleanupBoundary.Tests.ps1) mixes junction, wildcard and literal rules in different orders and checks the final wildcard through the real removal sink alongside an eligible neighbor. Testing one junction alone misses this interaction.

Protecting a child path is insufficient when another entry point moves its whole parent. Analyze must inspect protected descendants at review and at its final recycle boundary, while uninstall moves nothing and calls a folder left behind only after checking all installed-app owners from a complete inventory rather than its filtered menu. Keep unknown ownership or incomplete traversal read-only. Keep registered path identity independent of removal eligibility: clearing a protected InstallLocation makes the display merger collapse distinct same-name registrations. Apply static path restrictions separately to recursive size measurement and the full content/ownership policy to the folder report; the size cache is valid only for the same app and version. Store selection caches are also not removal authority: re-read the exact current package and reject protected metadata or a known sparse manifest, and keep a package whose manifest cannot be read.

Owner pruning may retain most of its store. A preview lists the root but cannot call its full size reclaimable; a successful command can still release zero measurable bytes. Preserve that distinction through summary rendering. Empty PowerShell pipelines can produce no `Measure-Object` result under strict mode, so accumulating file lengths must handle an empty set explicitly. Native nonzero exit codes also do not throw automatically in Windows PowerShell 5.1: check `LASTEXITCODE` before counting success.

## Terminal cells and read-only Store sizes

Windows ConsoleHost's `LengthInBufferCells` can count a Chinese character as one cell, just like .NET format-field widths. Neither is an oracle for CJK alignment. Truncate and pad app/project names through `Format-SizeListEntry`; test the rendered menu with an independent ASCII/CJK cell count, not only the formatter. Keep size columns fixed while shrinking the name budget for narrow terminals.

A standard user can enumerate files inside an installed Store package while lacking `FILE_READ_ATTRIBUTES` on its WindowsApps ancestor. The deletion snapshot therefore returns unknown even when display sizing is possible. Use the bounded, no-follow, display-only `Measure-SwUninstallFolder` for that inventory; never reuse its result as deletion authority or relax the cleanup snapshot. An incomplete or failed measurement remains unknown. Change the size-cache schema when correcting persisted size computation.
