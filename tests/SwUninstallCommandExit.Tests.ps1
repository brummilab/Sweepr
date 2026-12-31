# Sweepr - tests for how the uninstall command ends when a Store removal does not return
# (Test-SwUninstallStoreRemovalPending in lib\uninstall\removal.ps1, Stop-SwUninstallHost and the head of
# bin\uninstall.ps1).
#
# Rule numbers in the test names (UB-, S-) number the rules and safety invariants of the uninstall command.
# Everything runs in child PowerShell processes on a copy of the installation below $TestDrive with the real
# script and the real removal.ps1. The reading module is replaced, the console answers by itself, and
# Remove-AppxPackage comes from a module of the test that only waits: no package is touched.
# It waits in a .NET call on purpose; Start-Sleep would not keep the process alive at its end.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Package = 'Contoso.Notes_1.2.0.0_x64__0123456789abc'
    $script:QuickPackage = 'Quick.Notes_1.0.0.0_x64__0123456789abc'

    function script:P {
        $path = [string]$args[0]
        for ($i = 1; $i -lt $args.Count; $i++) { $path = [System.IO.Path]::Combine($path, [string]$args[$i]) }
        $path
    }
    function script:New-TestFile([string]$Path, [string]$Content) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Content)
        $Path
    }
    function script:ConvertTo-TestLiteral([string]$Text) { "'" + $Text.Replace("'", "''") + "'" }

    $script:Install = P $TestDrive 'install'
    $null = New-TestFile (P $script:Install 'bin' 'uninstall.ps1') ([System.IO.File]::ReadAllText((P $script:RepoRoot 'bin' 'uninstall.ps1')))
    $null = New-TestFile (P $script:Install 'lib' 'uninstall' 'removal.ps1') ([System.IO.File]::ReadAllText((P $script:RepoRoot 'lib' 'uninstall' 'removal.ps1')))
    [void][System.IO.Directory]::CreateDirectory((P $script:Install 'lib' 'core'))
    foreach ($file in Get-ChildItem -LiteralPath (P $script:RepoRoot 'lib' 'core') -Filter '*.ps1' -File) {
        Copy-Item -LiteralPath $file.FullName -Destination (P $script:Install 'lib' 'core' $file.Name)
    }
    Copy-Item -LiteralPath (P $script:RepoRoot 'VERSION') -Destination (P $script:Install 'VERSION')

    # The copy of the log module also gets a console that is there, confirms and selects everything.
    [System.IO.File]::AppendAllText((P $script:Install 'lib' 'core' 'log.ps1'), @'

function Test-SwInteractiveOutput { $true }
function Read-Host { 'y' }
function Clear-Host { }
function Clear-SwUninstallInputBuffer { }
function Select-SwUninstallPrograms { param($Programs, $ProtectedCount, $Notices, $SessionType) $Programs }
'@)

    $null = New-TestFile (P $script:Install 'lib' 'uninstall' 'inventory.ps1') @'
function ConvertTo-SwUninstallText { param([string]$Text) $Text }
function Get-SwUninstallSessionType { 'Normal' }
function Get-SwUninstallProcessTable { }
function Test-SwUninstallStoreEligibility { param([string]$PackageFullName) 'Eligible' }
function Get-SwUninstallFolderReport { param([object[]]$Outcomes) }
function Get-SwUninstallStorePackages {
    $packages = @()
    if ($env:SWTEST_PRESENT -eq '1') { $packages = @([pscustomobject]@{ PackageFullName = 'Contoso.Notes_1.2.0.0_x64__0123456789abc' }) }
    [pscustomobject]@{ Packages = $packages; Complete = $true }
}
function Get-SwUninstallInventory {
    param([switch]$Rescan, [switch]$NoCacheWrite)
    $env:PSModulePath = $env:SWTEST_MODULES + [System.IO.Path]::PathSeparator + $env:PSModulePath
    $script:SwUninstallTimeoutMilliseconds = [int]$env:SWTEST_LIMIT
    if ($env:SWTEST_CTRLC -eq '1') { function script:Test-SwUninstallCtrlCPressed { [System.IO.File]::Exists($env:SWTEST_MARKER) } }
    $full = 'Contoso.Notes_1.2.0.0_x64__0123456789abc'
    $program = [pscustomobject]@{
        Id = 'package:' + $full; Name = 'Contoso Notes'; Version = '1.2.0.0'; Publisher = 'CN=Contoso'; PublisherDisplay = 'Contoso'
        Source = 'WindowsStore'; InstallLocation = $null; SizeBytes = $null; RegistryKey = $null; KeyName = $null; UninstallString = $null
        QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $full; MergedKeys = [string[]]@(); Selectable = $true; OwnsFolder = $false
    }
    [pscustomobject]@{ Programs = @($program); ProtectedCount = 0; RegistryComplete = $true; StoreComplete = $true; Available = $true; SessionType = 'Normal' }
}
'@

    $script:Modules = P $TestDrive 'modules'
    $null = New-TestFile (P $script:Modules 'ContosoAppx' 'ContosoAppx.psm1') @'
function Remove-AppxPackage {
    [CmdletBinding()]
    param([string]$Package)
    [System.IO.File]::WriteAllText($env:SWTEST_MARKER, $Package)
    $wait = [int]$env:SWTEST_HANG
    if ($Package -like 'Quick.*') { $wait = 100 }
    [System.Threading.Thread]::Sleep($wait)
}
'@
    $null = New-TestFile (P $script:Modules 'ContosoAppx' 'ContosoAppx.psd1') @'
@{ RootModule = 'ContosoAppx.psm1'; ModuleVersion = '1.0.0'; GUID = '6f1c2b1e-8d0a-4c55-9a3e-2f4f0c7b9d11'
    FunctionsToExport = @('Remove-AppxPackage'); CmdletsToExport = @(); AliasesToExport = @(); VariablesToExport = @() }
'@

    # Runs a script of the test in its own PowerShell process. A process that does not end is ended here.
    function script:Invoke-TestHost([string]$Text, [hashtable]$Environment = @{}) {
        $script:Runs++
        $driver = New-TestFile (P $TestDrive ('driver' + $script:Runs + '.ps1')) $Text
        $marker = P $TestDrive ('marker' + $script:Runs + '.txt')
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $script:Pwsh
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $driver + '"'
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $set = @{ SWEEPR_NO_OPLOG = '1'; SWEEPR_DATA_DIR = (P $TestDrive ('data' + $script:Runs)); SWTEST_MODULES = $script:Modules
            SWTEST_MARKER = $marker; SWTEST_HANG = '100'; SWTEST_LIMIT = '60000' }
        foreach ($name in $Environment.Keys) { $set[$name] = [string]$Environment[$name] }
        $info.EnvironmentVariables.Remove('SWEEPR_DRY_RUN')
        foreach ($name in $set.Keys) { $info.EnvironmentVariables[$name] = $set[$name] }
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $process = [System.Diagnostics.Process]::Start($info)
        try {
            $output = $process.StandardOutput.ReadToEndAsync()
            $errors = $process.StandardError.ReadToEndAsync()
            $process.StandardInput.Close()
            $ended = $process.WaitForExit(90000)
            $seconds = $watch.Elapsed.TotalSeconds
            if (-not $ended) { $process.Kill(); $process.WaitForExit() }
            $called = $null
            if ([System.IO.File]::Exists($marker)) { $called = [System.IO.File]::ReadAllText($marker) }
            [pscustomobject]@{ ExitCode = $process.ExitCode; Seconds = $seconds; Called = $called
                Output = [string]$output.Result; Errors = [string]$errors.Result }
        }
        finally { $process.Dispose() }
    }

    # The command called by another script, as the menu of sw does it.
    function script:Get-TestCallerText {
        "& " + (ConvertTo-TestLiteral (P $script:Install 'bin' 'uninstall.ps1')) + "`r`n'CALLER-GOES-ON ' + `$LASTEXITCODE`r`n"
    }
    function script:Get-TestPendingText {
        '. ' + (ConvertTo-TestLiteral (P $script:Install 'lib' 'uninstall' 'removal.ps1')) + "`r`n" + @'
$env:PSModulePath = $env:SWTEST_MODULES + [System.IO.Path]::PathSeparator + $env:PSModulePath
'before=' + (Test-SwUninstallStoreRemovalPending)
Set-SwDryRunMode -Enabled ($env:SWTEST_DRY -eq '1')
$script:SwUninstallTimeoutMilliseconds = [int]$env:SWTEST_LIMIT
if ($env:SWTEST_CTRLC -eq '1') { function script:Test-SwUninstallCtrlCPressed { [System.IO.File]::Exists($env:SWTEST_MARKER) } }
foreach ($package in $env:SWTEST_PACKAGES.Split(',')) {
    'status=' + (Remove-SwUninstallStorePackage -PackageFullName $package -Name 'Contoso Notes').Status
}
'pending=' + (Test-SwUninstallStoreRemovalPending)
Start-Sleep -Milliseconds ([int]$env:SWTEST_AFTER)
'later=' + (Test-SwUninstallStoreRemovalPending)
[System.Environment]::Exit(0)
'@
    }
    function script:Get-TestAnswers($Run) { @($Run.Output -split "`r?`n" | Where-Object { $_ -match '^(before|status|pending|later)=' }) -join ' ' }
}

Describe 'A Store removal that does not return' {
    Context 'Test-SwUninstallStoreRemovalPending' {
        It 'UB-15 is true from the time limit until the removal has ended' {
            $run = Invoke-TestHost (Get-TestPendingText) @{ SWTEST_PACKAGES = $script:Package; SWTEST_HANG = '4000'; SWTEST_LIMIT = '1000'; SWTEST_AFTER = '6000' }
            Get-TestAnswers $run | Should -BeExactly 'before=False status=TimedOut pending=True later=False' -Because $run.Errors
            $run.Called | Should -BeExactly $script:Package
        }

        It 'UB-15 is true after Ctrl+C while the removal goes on' {
            $run = Invoke-TestHost (Get-TestPendingText) @{ SWTEST_PACKAGES = $script:Package; SWTEST_HANG = '60000'; SWTEST_CTRLC = '1'; SWTEST_AFTER = '0' }
            Get-TestAnswers $run | Should -BeExactly 'before=False status=Cancelled pending=True later=True' -Because $run.Errors
        }

        It 'UB-15 is true while an earlier removal of the run goes on, also when a later one has ended' {
            $packages = $script:Package + ',' + $script:QuickPackage
            $run = Invoke-TestHost (Get-TestPendingText) @{ SWTEST_PACKAGES = $packages; SWTEST_HANG = '60000'; SWTEST_LIMIT = '2000'; SWTEST_AFTER = '0' }
            Get-TestAnswers $run | Should -BeExactly 'before=False status=TimedOut status=Removed pending=True later=True' -Because $run.Errors
        }

        It 'UB-15 is false after <Label>' -TestCases @(
            @{ Label = 'a removal that has ended'; Dry = '0'; Status = 'Removed' }
            @{ Label = 'a preview, which starts nothing'; Dry = '1'; Status = 'Preview' }
        ) {
            $run = Invoke-TestHost (Get-TestPendingText) @{ SWTEST_PACKAGES = $script:Package; SWTEST_DRY = $Dry; SWTEST_AFTER = '0' }
            Get-TestAnswers $run | Should -BeExactly ('before=False status=' + $Status + ' pending=False later=False') -Because $run.Errors
        }
    }

    Context 'the end of the command' {
        It 'UB-15 S-13 Stop-SwUninstallHost ends the process at once with the code' {
            $text = '. ' + (ConvertTo-TestLiteral (P $script:Install 'bin' 'uninstall.ps1')) + "`r`nStop-SwUninstallHost -ExitCode 7`r`n'CALLER-GOES-ON'`r`n"
            $run = Invoke-TestHost $text
            $run.ExitCode | Should -Be 7 -Because $run.Errors
            $run.Output | Should -Not -Match 'CALLER-GOES-ON'
        }

        It 'UB-15 ends the process with the code of the run, after the summary, <Label>' -TestCases @(
            @{ Label = 'after the time limit'; CtrlC = '0'; Limit = '1500' }
            @{ Label = 'after Ctrl+C'; CtrlC = '1'; Limit = '60000' }
        ) {
            $run = Invoke-TestHost (Get-TestCallerText) @{ SWTEST_HANG = '60000'; SWTEST_CTRLC = $CtrlC; SWTEST_LIMIT = $Limit; SWTEST_PRESENT = '1' }
            $run.Called | Should -BeExactly $script:Package -Because ($run.Output + $run.Errors)
            $run.Seconds | Should -BeLessThan 30
            $run.ExitCode | Should -Be 1
            $run.Output | Should -Match 'Uninstall incomplete'
            # Called like from the menu of sw: the caller does not go on either.
            $run.Output | Should -Not -Match 'CALLER-GOES-ON'
        }

        It 'UB-15 ends the script as before when <Label>' -TestCases @(
            @{ Label = 'the package is removed'; Present = '0'; Heading = 'Uninstall complete'; After = 'CALLER-GOES-ON' }
            @{ Label = 'the package stays'; Present = '1'; Heading = 'Uninstall incomplete'; After = 'CALLER-GOES-ON 1' }
        ) {
            $run = Invoke-TestHost (Get-TestCallerText) @{ SWTEST_PRESENT = $Present }
            $run.Called | Should -BeExactly $script:Package -Because ($run.Output + $run.Errors)
            $run.Output | Should -Match $Heading
            $run.Output | Should -Match ('(?m)^' + $After)
            $run.ExitCode | Should -Be 0
        }
    }
}
