# Sweepr - acceptance tests of sw uninstall: what a person sees and gets when the command runs as a whole.
#
# Every test starts a new PowerShell process on a copy of the installation below $TestDrive and calls sweepr.ps1
# uninstall as a person does. The copy is the real code. After its last module it loads a small file that puts a
# substitute machine around it: the registry entries, the Store packages, the session, the keys, the answer and the
# width of the console come from a file that the test writes.
#
# The uninstallers are real processes: a script in $TestDrive that writes a marker file, sometimes after a delay. An
# entry counts as gone when its marker exists. No other program is started, no Store package is touched, and the
# registry is neither read nor written.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Counter = 0
    $script:MachineRoot = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\'
    $script:UserRoot = 'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\'
    $script:ProtectedText = 'Not listed: 2 protected (Windows components, Edge and WebView2, runtimes, drivers, programs Sweepr runs from)'
    $script:NoFolderText = 'Sweepr did not delete or move any folder. Check them for your own files before you delete them.'

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }

    # ---- the copy of the installation ---------------------------------------------------------------

    $script:Install = New-TestDir (P $TestDrive 'install')
    foreach ($file in 'sweepr.ps1', 'VERSION') { Copy-Item -LiteralPath (P $script:RepoRoot $file) -Destination (P $script:Install $file) }
    $null = New-TestDir (P $script:Install 'bin')
    Copy-Item -LiteralPath (P $script:RepoRoot 'bin' 'uninstall.ps1') -Destination (P $script:Install 'bin' 'uninstall.ps1')
    Copy-Item -LiteralPath (P $script:RepoRoot 'lib') -Destination (P $script:Install 'lib') -Recurse
    [System.IO.File]::Move((P $script:Install 'lib' 'uninstall' 'removal.ps1'), (P $script:Install 'lib' 'uninstall' 'removal-real.ps1'))
    [System.IO.File]::WriteAllText((P $script:Install 'lib' 'uninstall' 'removal.ps1'), @'
. ([System.IO.Path]::Combine($PSScriptRoot, 'removal-real.ps1'))

$script:Machine = ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($env:SWTEST_MACHINE))
$script:MachineKeys = [System.Collections.Generic.Queue[string]]::new([string[]]@($script:Machine.Keys))
$script:MachineStarted = $false
Set-Item -Path 'function:script:Test-RealFolderName' -Value (Get-Item -Path 'function:Test-SwUninstallFolderName').ScriptBlock
if ($script:Machine.TimeoutMilliseconds) { $script:SwUninstallTimeoutMilliseconds = [int]$script:Machine.TimeoutMilliseconds }
if ($null -ne $script:Machine.HintSeconds) { $script:SwUninstallHintSeconds = [int]$script:Machine.HintSeconds }
$script:SwUninstallSettleSeconds = 1

function Read-SwRegistryKey {
    param([string]$Hive, [string]$Path)
    $full = 'HKEY_CURRENT_USER\' + $Path
    if ($Hive -ceq 'LocalMachine') { $full = 'HKEY_LOCAL_MACHINE\' + $Path }
    $children = @()
    foreach ($entry in @($script:Machine.Entries)) {
        if ($entry.Marker -and [System.IO.File]::Exists($entry.Marker)) { continue }
        if ($entry.Key -eq $full) {
            $values = @($entry.Values.PSObject.Properties | ForEach-Object {
                    $data = $_.Value
                    if ($data -is [long]) { $data = [int]$data }
                    [pscustomobject]@{ Name = $_.Name; Kind = 'String'; Data = $data }
                })
            return [pscustomobject]@{ Values = $values; SubKeyNames = [string[]]@() }
        }
        if ($entry.Key.StartsWith($full + '\')) { $children += $entry.Key.Substring($full.Length + 1) }
    }
    if ($full -notin $script:SwUninstallRegistryRoots) { return $null }
    [pscustomobject]@{ Values = @(); SubKeyNames = [string[]]$children }
}
function Get-SwUninstallOtherUserEntries { [pscustomobject]@{ Entries = @(); Complete = $true; RootsRead = 0 } }
function Get-AppxPackage {
    [CmdletBinding()] param([string]$Name)
    foreach ($package in @($script:Machine.Packages)) { if ($package -and (-not $Name -or $package.Name -like $Name)) { $package } }
}
function Get-AppxPackageManifest {
    [CmdletBinding()] param([string]$Package)
    [xml]'<Package><Properties><PublisherDisplayName>Store Vendor</PublisherDisplayName></Properties></Package>'
}
function Start-SwUninstallStoreRemoval { throw 'no package is removed in this test' }
function Get-SwUninstallTokenInfo {
    [pscustomobject]@{ ElevationType = [int]$script:Machine.ElevationType; IsAdministrator = [bool]$script:Machine.IsAdministrator }
}
function Get-SwUninstallSystemFolder { [string]$script:Machine.System }
function Test-SwUninstallFixedDrive { $true }
function Resolve-SwSafePath { param([Parameter(Position = 0)][string]$Path) $Path }
function Test-SwUninstallFolderName {
    param([string]$Path)
    $folder = $Path
    if ($folder.StartsWith($script:Machine.Work)) { $folder = 'C:\Apps' + $folder.Substring($script:Machine.Work.Length).Replace('/', '\') }
    Test-RealFolderName -Path $folder
}
function Get-SwUninstallProcessTable {
    $script:MachineStarted = $true
    [pscustomobject]@{ ProcessId = 4; ParentProcessId = 0; CreationDate = [datetime]'2020-01-01'; Name = 'System'; ExecutablePath = $null }
    [pscustomobject]@{ ProcessId = 8; ParentProcessId = 4; CreationDate = [datetime]'2020-01-01'; Name = 'services.exe'; ExecutablePath = $null }
}
function Test-SwInteractiveOutput { [bool]$script:Machine.Interactive }
function Get-SwConsoleSize { @{ Width = [int]$script:Machine.Width; Height = 40 } }
function Clear-Host { }
function Start-SwSpinner { param([string]$Message) Write-Host $Message }
function Stop-SwSpinner { }
function Clear-SwUninstallInputBuffer { }
function Set-SwUninstallCtrlCInput { param([bool]$Enabled) $script:MachineStarted = $false }
function Test-SwUninstallCtrlCPressed {
    # Pressed once, while the first uninstaller runs: the process table is read right after its start.
    if ($script:Machine.CtrlC -and $script:MachineStarted) { $script:Machine.CtrlC = $false; return $true }
    $false
}
function Read-SwUninstallKey {
    if ($script:MachineKeys.Count -eq 0) { throw 'no key is left' }
    $codes = @{ Up = 38; Down = 40; Space = 32; Enter = 13; Esc = 27 }
    [pscustomobject]@{ VirtualKeyCode = $codes[$script:MachineKeys.Dequeue()]; Character = [char]0 }
}
function Read-Host { param([string]$Prompt) Write-Host ('ASKED ' + $Prompt); [string]$script:Machine.Answer }
'@)

    # ---- the substitute machine of one test ---------------------------------------------------------

    function script:New-TestUninstaller([string]$Path, [string]$Marker, [int]$DelaySeconds = 0) {
        $null = New-TestDir ([System.IO.Path]::GetDirectoryName($Path))
        if ($script:OnWindows) {
            $lines = @('@echo off')
            if ($DelaySeconds -gt 0) { $lines += 'ping -n ' + ($DelaySeconds + 1) + ' 127.0.0.1 >nul' }
            $lines += 'echo ran> "' + $Marker + '"'
            [System.IO.File]::WriteAllText($Path, ($lines -join "`r`n") + "`r`n")
        }
        else {
            $lines = @('#!/bin/sh')
            if ($DelaySeconds -gt 0) { $lines += 'sleep ' + $DelaySeconds }
            $lines += "printf ran > '" + $Marker + "'"
            [System.IO.File]::WriteAllText($Path, ($lines -join "`n") + "`n")
            $null = & /bin/chmod 755 $Path
        }
    }
    # A program with a folder, an uninstaller and an entry. With -Stays the uninstaller runs, but the entry stays.
    function script:Add-TestApp {
        param([string]$Name, [hashtable]$Values = @{}, [string]$Root = $script:MachineRoot, [int]$DelaySeconds = 0, [switch]$Stays)
        $folder = P $script:Work $Name
        $exe = P $folder 'un.cmd'
        $marker = P $script:Work ($Name + '.marker')
        New-TestUninstaller -Path $exe -Marker $marker -DelaySeconds $DelaySeconds
        $entry = @{ DisplayName = $Name; DisplayVersion = '4.5.6'; Publisher = 'Contoso'; EstimatedSize = 2048; UninstallString = '"' + $exe + '"'; InstallLocation = $folder }
        foreach ($field in $Values.Keys) {
            if ($null -eq $Values[$field]) { $entry.Remove($field) }
            else { $entry[$field] = $Values[$field] }
        }
        $watched = $marker
        if ($Stays) { $watched = $null }
        $script:Machine.Entries += @{ Key = $Root + $Name; Marker = $watched; Values = $entry }
        [pscustomobject]@{ Name = $Name; Folder = $folder; Exe = $exe; Marker = $marker; Key = $Root + $Name }
    }
    function script:Add-TestProtected {
        $script:Machine.Entries += @{ Key = $script:MachineRoot + 'Edge'; Marker = $null; Values = @{ DisplayName = 'Microsoft Edge'; UninstallString = 'C:\edge.exe' } }
        $script:Machine.Entries += @{ Key = $script:MachineRoot + 'WebView'; Marker = $null
            Values = @{ DisplayName = 'Microsoft Edge WebView2 Runtime'; UninstallString = 'C:\webview.exe' } }
    }
    function script:Test-TestRan($App) { [System.IO.File]::Exists($App.Marker) }
    function script:Wait-TestRan($App) {
        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-TestRan $App) -and $timer.Elapsed.TotalSeconds -lt 20) { Start-Sleep -Milliseconds 200 }
        Test-TestRan $App
    }

    # Runs the command as a new process. Out and Err are its two outputs without color codes, Log is its log.
    function script:Invoke-TestCommand {
        param([string]$Arguments = '', [hashtable]$Environment = @{})
        $machineFile = P $script:Work 'machine.json'
        [System.IO.File]::WriteAllText($machineFile, (ConvertTo-Json -InputObject $script:Machine -Depth 6))
        $childEnv = @{
            USERPROFILE = $script:Profile; HOME = $script:Profile; LOCALAPPDATA = (P $script:Profile 'AppData' 'Local'); APPDATA = (P $script:Profile 'AppData' 'Roaming')
            SWEEPR_DATA_DIR = ''; SWEEPR_NO_OPLOG = ''; SWEEPR_DRY_RUN = ''; SWEEPR_DEBUG = ''; WT_SESSION = ''; XDG_CONFIG_HOME = ''; XDG_CACHE_HOME = ''
            _SWEEPR_OPLOG_RUN_COMMAND = ''; _SWEEPR_OPLOG_RUN_ID = ''; SWTEST_MACHINE = $machineFile
        }
        foreach ($key in $Environment.Keys) { $childEnv[$key] = $Environment[$key] }
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $script:Pwsh
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $script:Install 'sweepr.ps1') + '" uninstall ' + $Arguments
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.RedirectStandardInput = $true
        $info.WorkingDirectory = $script:Work
        foreach ($key in $childEnv.Keys) {
            if ($childEnv[$key]) { $info.EnvironmentVariables[$key] = [string]$childEnv[$key] }
            elseif ($info.EnvironmentVariables.ContainsKey($key)) { $info.EnvironmentVariables.Remove($key) }
        }
        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(120000)) { $process.Kill(); throw 'the command did not end' }
        $color = "$([char]27)\[[0-9;]*[A-Za-z]"
        $log = @(Get-ChildItem -LiteralPath $script:Profile -Filter 'operations.log' -Recurse -File -Force | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName) }) -join "`n"
        [pscustomobject]@{ ExitCode = $process.ExitCode; Out = [regex]::Replace([string]$stdout.Result, $color, ''); Err = [regex]::Replace([string]$stderr.Result, $color, ''); Log = $log }
    }
}

Describe 'sw uninstall for the person at the console' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('a' + $script:Counter))
        $script:Profile = New-TestDir (P $script:Work 'profile')
        $script:Machine = @{
            Work = $script:Work; System = (New-TestDir (P $script:Work 'win' 'System32')); Entries = @(); Packages = @(); ElevationType = 3; IsAdministrator = $false
            Interactive = $true; Width = 100; Keys = @(); Answer = 'y'; CtrlC = $false; TimeoutMilliseconds = $null; HintSeconds = $null
        }
    }

    Context 'without a console' {
        It 'lists the programs, says what is missing, ends with 1 and uninstalls nothing' {
            $app = Add-TestApp 'Contoso Editor'
            $script:Machine.Interactive = $false
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 1
            $result.Out | Should -Match 'Contoso Editor'
            ($result.Out + $result.Err) | Should -Match 'needs an interactive console to uninstall'
            $result.Out | Should -Not -Match 'ASKED'
            Test-TestRan $app | Should -BeFalse
            $result.Log | Should -Not -Match 'Contoso Editor'
        }

        It 'previews every program with --dry-run and ends with 0' {
            $apps = @((Add-TestApp 'Contoso Editor'), (Add-TestApp 'Fabrikam Viewer'))
            $script:Machine.Interactive = $false
            $result = Invoke-TestCommand '--dry-run'
            $result.ExitCode | Should -Be 0
            foreach ($app in $apps) {
                $result.Out | Should -Match ([regex]::Escape($app.Exe))
                Test-TestRan $app | Should -BeFalse
            }
            $result.Out | Should -Match 'Would uninstall: 2'
        }

        It 'gives scripts a JSON array and nothing else with --list' {
            $null = Add-TestApp 'Contoso Editor'
            Add-TestProtected
            $result = Invoke-TestCommand '--list'
            $result.ExitCode | Should -Be 0
            $result.Out.TrimStart()[0] | Should -Be '['
            $items = @(ConvertFrom-Json -InputObject $result.Out | ForEach-Object { $_ })
            $items.Count | Should -Be 1
            $items[0].name | Should -BeExactly 'Contoso Editor'
            $items[0].size_bytes | Should -Be 2097152
            $items[0].selectable | Should -BeTrue
        }
    }

    Context 'the preview' {
        It 'lets the person choose, shows command and folder, asks nothing and leaves no trace (<Label>)' -TestCases @(
            @{ Label = '--dry-run'; Arguments = '--dry-run'; Variable = '' }
            @{ Label = 'SWEEPR_DRY_RUN=1'; Arguments = ''; Variable = '1' }
        ) {
            $app = Add-TestApp 'Contoso Editor'
            $other = Add-TestApp 'Fabrikam Viewer' -Values @{ EstimatedSize = $null }
            $script:Machine.Keys = @('Space', 'Enter')
            $result = Invoke-TestCommand $Arguments -Environment @{ SWEEPR_DRY_RUN = $Variable }
            $result.ExitCode | Should -Be 0
            $result.Out | Should -Match 'Select programs to uninstall'
            $result.Out | Should -Match ([regex]::Escape($app.Exe))
            $result.Out | Should -Match ([regex]::Escape('Folder: ' + $app.Folder))
            $result.Out | Should -Not -Match ([regex]::Escape($other.Exe))
            $result.Out | Should -Match 'Dry run complete - no changes made'
            $result.Out | Should -Match 'Would uninstall: 1'
            $result.Out | Should -Not -Match 'ASKED'
            Test-TestRan $app | Should -BeFalse
            $result.Log | Should -Not -Match 'STARTED|UNINSTALLED'
            @(Get-ChildItem -LiteralPath $script:Profile -Filter 'uninstall_sizes.json' -Recurse -File -Force).Count | Should -Be 0
        }
    }

    Context 'what is offered' {
        It 'does not offer protected programs and says how many there are' {
            $null = Add-TestApp 'Contoso Editor'
            Add-TestProtected
            $script:Machine.Keys = @('Esc')
            $result = Invoke-TestCommand
            $result.Out | Should -Not -Match 'WebView2 Runtime'
            $result.Out | Should -Match ([regex]::Escape($script:ProtectedText))
        }

        It 'names the protected groups in the help and that no folder is deleted' {
            $result = Invoke-TestCommand '--help'
            $result.ExitCode | Should -Be 0
            foreach ($text in 'Windows components', 'Edge and WebView2', 'runtimes', 'drivers', '--dry-run', '--list', '--rescan') { $result.Out | Should -Match ([regex]::Escape($text)) }
            ($result.Out -replace '\s+', ' ') | Should -Match 'not delete or move folders'
        }

        It 'shows name, version and size and marks a Store app' {
            $null = Add-TestApp 'Contoso Editor'
            $script:Machine.Packages = @(@{ Name = 'Contoso.Notes'; PackageFullName = 'Contoso.Notes_1.2.0.0_x64__abc'; Version = '1.2.0.0'; Publisher = 'CN=Test'; SignatureKind = 'Store' })
            $script:Machine.Keys = @('Esc')
            $result = Invoke-TestCommand
            $result.Out | Should -Match 'Contoso Editor\s+4\.5\.6\s+2(\.0)?MB'
            $result.Out | Should -Match 'Contoso\.Notes\s+1\.2\.0\.0\s+not measured\s+Store'
        }

        It 'drops the version first in a narrow window' {
            $null = Add-TestApp 'Contoso Editor'
            $script:Machine.Width = 60
            $script:Machine.Keys = @('Esc')
            $result = Invoke-TestCommand
            $result.Out | Should -Match 'Contoso Editor\s+2(\.0)?MB'
            $result.Out | Should -Not -Match '4\.5\.6'
        }

        It 'reads the programs anew in every run and stores only sizes, which --rescan measures again' {
            $app = Add-TestApp 'Contoso Editor' -Values @{ EstimatedSize = $null }
            $size = { param($Text) @(ConvertFrom-Json -InputObject $Text | ForEach-Object { $_ } | Where-Object { $_.name -eq 'Contoso Editor' })[0].size_bytes }
            $before = & $size (Invoke-TestCommand '--list').Out

            [System.IO.File]::WriteAllText((P $app.Folder 'more.dat'), ('x' * 5000))
            $null = Add-TestApp 'Fabrikam Viewer'
            $second = Invoke-TestCommand '--list'
            $second.Out | Should -Match 'Fabrikam Viewer'
            (& $size $second.Out) | Should -Be $before
            (& $size (Invoke-TestCommand '--list --rescan').Out) | Should -Be ($before + 5000)

            $script:Machine.Entries = @($script:Machine.Entries | Select-Object -Last 1)
            (Invoke-TestCommand '--list').Out | Should -Not -Match 'Contoso Editor'
        }
    }

    Context 'the question' {
        It 'names the program and how it is removed before it asks, and starts nothing on <Label>' -TestCases @(
            @{ Label = 'n'; Answer = 'n' }, @{ Label = 'Enter alone'; Answer = '' }
        ) {
            $app = Add-TestApp 'Contoso Editor'
            $script:Machine.Keys = @('Space', 'Enter')
            $script:Machine.Answer = $Answer
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 0
            $result.Out | Should -Match '(?s)Contoso Editor\s+4\.5\.6\s+Contoso\s+opens a window.*ASKED Continue\? \(y/N\)'
            $result.Out | Should -Match 'Cancelled\.'
            Test-TestRan $app | Should -BeFalse
        }

        It 'says "silent" for a quiet command' {
            $app = Add-TestApp 'Contoso Editor'
            $script:Machine.Entries[0].Values.QuietUninstallString = '"' + $app.Exe + '" /quiet'
            $script:Machine.Keys = @('Space', 'Enter')
            $script:Machine.Answer = 'n'
            (Invoke-TestCommand).Out | Should -Match 'Contoso Editor\s+4\.5\.6\s+Contoso\s+silent'
        }

        It 'ends with 0 when the person leaves the menu' {
            $app = Add-TestApp 'Contoso Editor'
            $script:Machine.Keys = @('Space', 'Esc')
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 0
            $result.Out | Should -Match 'Nothing selected\.'
            Test-TestRan $app | Should -BeFalse
        }
    }

    Context 'the run' {
        It 'removes the program, names its folder with the size and leaves the folder alone' {
            $app = Add-TestApp 'Contoso Editor'
            $other = Add-TestApp 'Fabrikam Viewer'
            $kept = P $app.Folder 'my settings.ini'
            [System.IO.File]::WriteAllText($kept, ('x' * 3000))
            $script:Machine.Keys = @('Space', 'Enter')
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 0
            Test-TestRan $app | Should -BeTrue
            Test-TestRan $other | Should -BeFalse
            $result.Out | Should -Match 'Uninstall complete'
            $result.Out | Should -Match 'Removed: 1'
            $result.Out | Should -Match ([regex]::Escape('Contoso Editor: left behind: ' + $app.Folder + ' (') + '[\d.,]+KB\)')
            $result.Out | Should -Match 'Folders left behind: 1'
            $result.Out | Should -Match ([regex]::Escape($script:NoFolderText))
            [System.IO.File]::Exists($kept) | Should -BeTrue
            [System.IO.File]::Exists($app.Exe) | Should -BeTrue
            $result.Log | Should -Match '(?s) STARTED Contoso Editor.* UNINSTALLED Contoso Editor'
        }

        It 'names a folder that another program uses as unclear' {
            $app = Add-TestApp 'Contoso Editor'
            $null = Add-TestApp 'Fabrikam Viewer' -Values @{ InstallLocation = (P $app.Folder 'plugin') }
            $script:Machine.Keys = @('Space', 'Enter')
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 0
            $result.Out | Should -Match ([regex]::Escape('Contoso Editor: shared or unclear, check yourself: ' + $app.Folder + ' (') + '.+ in total\)')
        }

        It 'ends with 1 when one of two programs is still installed' {
            $null = Add-TestApp 'Contoso Editor'
            $null = Add-TestApp 'Fabrikam Viewer' -Stays
            $script:Machine.Keys = @('Space', 'Down', 'Space', 'Enter')
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 1
            $result.Out | Should -Match 'Uninstall incomplete'
            $result.Out | Should -Match 'Removed: 1'
            $result.Out | Should -Match 'Still installed: 1'
            $result.Out | Should -Match 'Fabrikam Viewer: still installed'
        }

        It 'ends the run at the time limit, names what was not started and leaves the uninstaller running' {
            $slow = Add-TestApp 'Contoso Editor' -DelaySeconds 6
            $next = Add-TestApp 'Fabrikam Viewer'
            $script:Machine.Keys = @('Space', 'Down', 'Space', 'Enter')
            $script:Machine.TimeoutMilliseconds = 1500
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 1
            $result.Out | Should -Match 'Contoso Editor: timed out'
            $result.Out | Should -Match 'Not started \(time limit reached\): Fabrikam Viewer'
            $result.Out | Should -Not -Match 'left behind|shared or unclear'
            Wait-TestRan $slow | Should -BeTrue
            Test-TestRan $next | Should -BeFalse
        }

        It 'ends the run on Ctrl+C, names what was not started and leaves the uninstaller running' {
            $slow = Add-TestApp 'Contoso Editor' -DelaySeconds 6
            $next = Add-TestApp 'Fabrikam Viewer'
            $script:Machine.Keys = @('Space', 'Down', 'Space', 'Enter')
            $script:Machine.CtrlC = $true
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 1
            $result.Out | Should -Match 'Contoso Editor: stopped'
            $result.Out | Should -Match 'Not started \(Ctrl\+C pressed\): Fabrikam Viewer'
            $result.Out | Should -Not -Match 'left behind|shared or unclear'
            Wait-TestRan $slow | Should -BeTrue
            Test-TestRan $next | Should -BeFalse
        }

        It 'shows the waiting time and says after a while that the uninstaller may wait in its window' {
            $null = Add-TestApp 'Contoso Editor' -DelaySeconds 4
            $script:Machine.Keys = @('Space', 'Enter')
            $script:Machine.HintSeconds = 1
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 0
            $result.Out | Should -Match 'Waiting \(0:0[1-9]\)'
            @([regex]::Matches($result.Out, 'The uninstaller may be waiting in its own window\. Press Ctrl\+C to stop; the uninstaller keeps running\.')).Count | Should -Be 1
        }
    }

    Context 'programs of the current user in a session with administrator rights' {
        It 'shows them, does not let them be ticked and says why (<Label>)' -TestCases @(
            @{ Label = 'elevated'; Type = 2; Hint = 'run sw without administrator rights to remove this' }
            @{ Label = 'unknown session'; Type = 0; Hint = 'Sweepr could not determine the session type' }
        ) {
            $app = Add-TestApp 'Contoso Editor' -Root $script:UserRoot
            $script:Machine.ElevationType = $Type
            $script:Machine.IsAdministrator = $true
            $script:Machine.Keys = @('Space', 'Enter', 'Esc')
            $result = Invoke-TestCommand
            $result.ExitCode | Should -Be 0
            $result.Out | Should -Match '\[-\] Contoso Editor'
            $result.Out | Should -Not -Match '\[x\]'
            $result.Out | Should -Match ([regex]::Escape($Hint))
            $result.Out | Should -Match 'Nothing selected\.'
            Test-TestRan $app | Should -BeFalse

            $list = Invoke-TestCommand '--list'
            @(ConvertFrom-Json -InputObject $list.Out | ForEach-Object { $_ })[0].selectable | Should -BeFalse
        }

        It 'still removes programs of the machine' {
            $app = Add-TestApp 'Contoso Editor'
            $script:Machine.ElevationType = 2
            $script:Machine.IsAdministrator = $true
            $script:Machine.Keys = @('Space', 'Enter')
            (Invoke-TestCommand).ExitCode | Should -Be 0
            Test-TestRan $app | Should -BeTrue
        }

        It 'warns with the full command when every session has administrator rights' {
            $app = Add-TestApp 'Contoso Editor' -Root $script:UserRoot
            $script:Machine.ElevationType = 1
            $script:Machine.IsAdministrator = $true
            $script:Machine.Keys = @('Space', 'Enter')
            $script:Machine.Answer = 'n'
            $result = Invoke-TestCommand
            $result.Out | Should -Match ('(?s)' + [regex]::Escape('Registered for the current user; this command runs with administrator rights:') + '\s+' + [regex]::Escape($app.Exe) + '.*ASKED')
            Test-TestRan $app | Should -BeFalse
        }
    }
}
