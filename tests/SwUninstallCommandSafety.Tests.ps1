# Sweepr - tests of the uninstall command from Invoke-SwUninstallMain down to a real, harmless process: nothing
# starts in a preview, a list or without a console; the waiting messages; the run that Ctrl+C ends; and on
# Windows one whole run against a registry key of its own.
#
# Rule numbers in the test names (UB-, UC-, S-) number the rules and safety invariants of the uninstall command.
# The "uninstaller" is a script below $TestDrive that writes a marker file and ends. The registry, the process
# table and the console are replaced (the Windows run at the end uses its own registry key).

BeforeDiscovery {
    $script:HostIsWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'uninstall.ps1'))
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Counter = 0

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:New-TestMarkerScript([string]$Path, [string]$Marker, [int]$DelaySeconds = 0) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        if ($script:OnWindows) {
            $lines = @('@echo off')
            if ($DelaySeconds -gt 0) { $lines += 'ping -n ' + ($DelaySeconds + 1) + ' 127.0.0.1 >nul' }
            $lines += "echo ran> `"$Marker`""
            [System.IO.File]::WriteAllText($Path, ($lines -join "`r`n") + "`r`n")
        }
        else {
            $lines = @('#!/bin/sh')
            if ($DelaySeconds -gt 0) { $lines += "sleep $DelaySeconds" }
            $lines += "printf ran > '$Marker'"
            [System.IO.File]::WriteAllText($Path, ($lines -join "`n") + "`n")
            $null = & /bin/chmod 755 $Path
        }
        $Path
    }
    function script:Add-TestLine($Text) { $script:Lines.Add([string]$Text) }
    function script:Get-TestText { [regex]::Replace(($script:Lines -join "`n"), "$([char]27)\[[0-9;]*[A-Za-z]", '') }
    function script:Get-TestLineCount([string]$Pattern) { @($script:Lines | Where-Object { $_ -match $Pattern }).Count }

    # A program whose uninstaller is a marker script, with its entry in the substitute registry.
    function script:New-TestMarkerProgram([string]$Name, [int]$DelaySeconds = 0) {
        $folder = P $script:Work $Name
        $marker = P $script:Work ($Name + '.marker')
        $exe = New-TestMarkerScript (P $folder 'un.cmd') $marker $DelaySeconds
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\' + $Name
        $command = '"' + $exe + '"'
        $script:Registry[$key] = @{ DisplayName = $Name; UninstallString = $command; InstallLocation = $folder }
        $script:Markers[$key] = $marker
        [pscustomobject]@{
            Id = 'registry:' + $key; Name = $Name; Version = $null; Publisher = $null; PublisherDisplay = $null
            Source = 'Registry'; InstallLocation = $folder; SizeBytes = $null; RegistryKey = $key; KeyName = $Name
            UninstallString = $command; QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $null
            MergedKeys = @($key); Selectable = $true; OwnsFolder = $true
        }
    }
    function script:Use-TestPrograms([object[]]$Programs) {
        $script:Selection = @($Programs)
        $script:Inventory = [pscustomobject]@{ Programs = @($Programs); ProtectedCount = 0; RegistryComplete = $true; StoreComplete = $true; Available = $true; SessionType = 'Normal' }
    }
    function script:Get-TestMarker($Program) { $script:Markers[$Program.RegistryKey] }
}

Describe 'sw uninstall down to a real process' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('f' + $script:Counter))
        $script:Sys = New-TestDir (P $script:Work 'win' 'System32')
        $script:Registry = @{}
        $script:Markers = @{}
        $script:Lines = New-Object System.Collections.Generic.List[string]
        $script:Frames = New-Object System.Collections.Generic.List[object]
        $script:SavedEnv = $env:SWEEPR_DRY_RUN
        $env:SWEEPR_DRY_RUN = $null
        $script:SavedState = $script:SweeprDryRunMode
        $script:SavedSettle = $script:SwUninstallSettleSeconds
        $script:SavedHint = $script:SwUninstallHintSeconds
        $script:SwUninstallSettleSeconds = 1
        $script:Interactive = $true

        Mock Get-SwUninstallInventory { $script:Inventory }
        Mock Select-SwUninstallPrograms { $script:Selection }
        Mock Get-SwUninstallSystemFolder { $script:Sys }
        Mock Test-SwUninstallFixedDrive { $true }
        Mock Get-SwUninstallHostPaths { P $script:Work 'sweepr' 'pwsh.exe' }
        Mock Get-SwUninstallSessionType { 'Normal' }
        Mock Get-SwUninstallProcessTable {
            [pscustomobject]@{ ProcessId = 4; ParentProcessId = 0; CreationDate = [datetime]'2020-01-01'; Name = 'System'; ExecutablePath = $null }
            [pscustomobject]@{ ProcessId = 8; ParentProcessId = 4; CreationDate = [datetime]'2020-01-01'; Name = 'services.exe'; ExecutablePath = $null }
        }
        Mock Get-SwUninstallEntryState {
            if ($script:Markers.ContainsKey($KeyPath) -and [System.IO.File]::Exists($script:Markers[$KeyPath])) { return 'Gone' }
            'Present'
        }
        Mock Read-SwRegistryKey {
            $full = 'HKEY_LOCAL_MACHINE\' + $Path
            if (-not $script:Registry.ContainsKey($full)) { return $null }
            $values = @($script:Registry[$full].Keys | ForEach-Object { [pscustomobject]@{ Name = $_; Kind = 'String'; Data = $script:Registry[$full][$_] } })
            [pscustomobject]@{ Values = $values; SubKeyNames = [string[]]@() }
        }
        Mock Get-SwUninstallRegistryEntries {
            $entries = @($script:Registry.Keys | ForEach-Object {
                    [pscustomobject]@{ KeyPath = $_; KeyName = $_.Substring($_.LastIndexOf('\') + 1); Values = $script:Registry[$_].Clone() }
                })
            [pscustomobject]@{ Entries = $entries; Complete = $true; RootsRead = 4 }
        }
        Mock Get-SwUninstallFolderReport { }
        Mock Write-SwOperation { }
        Mock Test-SwInteractiveOutput { $script:Interactive }
        Mock Test-SwOutputRedirected { $false }
        Mock Test-SwUninstallListAsJson { $false }
        Mock ConvertTo-SwUninstallListJson { '[]' }
        Mock Read-SwUninstallKey { throw 'no key is given in this test' }
        Mock Clear-SwUninstallInputBuffer { }
        Mock Set-SwUninstallCtrlCInput { }
        Mock Test-SwUninstallCtrlCPressed { $false }
        Mock Read-Host { 'y' }
        Mock Clear-Host { }
        Mock Start-SwSpinner { Add-TestLine $Message }
        Mock Update-SwSpinner { Add-TestLine $Message }
        Mock Stop-SwSpinner { }
        Mock Write-Host { Add-TestLine $Object }
        Mock Write-SwInfo { Add-TestLine $Message }
        Mock Write-SwSuccess { Add-TestLine $Message }
        Mock Write-SwWarning { Add-TestLine $Message }
        Mock Write-SwDryRun { Add-TestLine $Message }
        Mock Write-SwError { Add-TestLine $Message }
        Mock Write-SwDiagnosticLine { Add-TestLine $Message }
        Mock Show-SwResultFrame { $script:Frames.Add([pscustomobject]@{ Heading = [string]$Heading; Details = @($Details) }) }
        Mock Get-SwConsoleSize { @{ Width = 80; Height = 24 } }
    }
    AfterEach {
        $env:SWEEPR_DRY_RUN = $script:SavedEnv
        $script:SweeprDryRunMode = $script:SavedState
        $script:SwUninstallSettleSeconds = $script:SavedSettle
        $script:SwUninstallHintSeconds = $script:SavedHint
    }

    Context 'nothing starts' {
        It 'S-2 S-3 starts nothing <Label>' -TestCases @(
            @{ Label = 'with --dry-run'; Options = @{ DryRun = $true }; Variable = $null; Interactive = $true; Code = 0 }
            @{ Label = 'with SWEEPR_DRY_RUN=1'; Options = @{}; Variable = '1'; Interactive = $true; Code = 0 }
            @{ Label = 'with --dry-run without a console'; Options = @{ DryRun = $true }; Variable = $null; Interactive = $false; Code = 0 }
            @{ Label = 'with --list'; Options = @{ List = $true }; Variable = $null; Interactive = $true; Code = 0 }
            @{ Label = 'without a console'; Options = @{}; Variable = $null; Interactive = $false; Code = 1 }
            @{ Label = 'for the help'; Options = @{ ShowHelp = $true }; Variable = $null; Interactive = $true; Code = 0 }
        ) {
            $program = New-TestMarkerProgram 'Contoso Editor'
            Use-TestPrograms @($program)
            $env:SWEEPR_DRY_RUN = $Variable
            $script:Interactive = $Interactive
            (Invoke-SwUninstallMain @Options) | Should -Be $Code
            Start-Sleep -Seconds 1
            [System.IO.File]::Exists((Get-TestMarker $program)) | Should -BeFalse
        }

        It 'S-3 starts nothing after the answer n' {
            $program = New-TestMarkerProgram 'Contoso Editor'
            Use-TestPrograms @($program)
            Mock Read-Host { 'n' }
            (Invoke-SwUninstallMain) | Should -Be 0
            Start-Sleep -Seconds 1
            [System.IO.File]::Exists((Get-TestMarker $program)) | Should -BeFalse
        }

        It 'S-2 counter-check: the answer y starts the uninstaller and the program is removed' {
            $program = New-TestMarkerProgram 'Contoso Editor'
            Use-TestPrograms @($program)
            (Invoke-SwUninstallMain) | Should -Be 0
            [System.IO.File]::Exists((Get-TestMarker $program)) | Should -BeTrue
            $script:Frames[0].Details | Should -Contain 'Removed: 1'
        }

        It 'S-4 starts only the selected program and deletes no folder' {
            $chosen = New-TestMarkerProgram 'Contoso Editor'
            $other = New-TestMarkerProgram 'Fabrikam Viewer'
            Use-TestPrograms @($chosen, $other)
            $script:Selection = @($chosen)
            $null = Invoke-SwUninstallMain
            Start-Sleep -Seconds 1
            [System.IO.File]::Exists((Get-TestMarker $chosen)) | Should -BeTrue
            [System.IO.File]::Exists((Get-TestMarker $other)) | Should -BeFalse
            [System.IO.File]::Exists((P $chosen.InstallLocation 'un.cmd')) | Should -BeTrue
            [System.IO.File]::Exists((P $other.InstallLocation 'un.cmd')) | Should -BeTrue
        }

        It 'S-8 UB-16 starts no second program after Ctrl+C while waiting for the registration' {
            $first = New-TestMarkerProgram 'Contoso Editor'
            $second = New-TestMarkerProgram 'Fabrikam Viewer'
            Use-TestPrograms @($first, $second)
            $script:SwUninstallSettleSeconds = 30
            $script:Pressed = $false
            Mock Get-SwUninstallEntryState {
                if ([System.IO.File]::Exists($script:Markers[$KeyPath])) { $script:Settling = $true }
                'Present'
            }
            $script:Settling = $false
            Mock Test-SwUninstallCtrlCPressed {
                if ($script:Settling -and -not $script:Pressed) { $script:Pressed = $true; return $true }
                $false
            }
            (Invoke-SwUninstallMain) | Should -Be 1
            Start-Sleep -Seconds 1
            [System.IO.File]::Exists((Get-TestMarker $first)) | Should -BeTrue
            [System.IO.File]::Exists((Get-TestMarker $second)) | Should -BeFalse
            Should -Invoke Get-SwUninstallFolderReport -Times 0 -Exactly
            $script:Frames[0].Details | Should -Contain 'Not started: 1'
        }
    }

    Context 'waiting' {
        BeforeEach {
            $script:Start = [datetime]::Now
            Mock Start-SwUninstallNativeProcess {
                $script:Start = [datetime]::Now
                $script:Current = [System.IO.Path]::GetFileNameWithoutExtension([System.IO.Path]::GetDirectoryName($FilePath))
                $process = [pscustomobject]@{ Id = 1000; ExitCode = 0; ExitAt = [datetime]::Now.AddSeconds(2.2) }
                $process | Add-Member -MemberType ScriptProperty -Name HasExited -Value { [datetime]::Now -ge $this.ExitAt }
                foreach ($program in $script:Selection) {
                    if ($program.Name -eq $script:Current) { [System.IO.File]::WriteAllText((Get-TestMarker $program), 'ran') }
                }
                $process
            }
            Mock Get-SwUninstallProcessTable {
                $seconds = ([datetime]::Now - $script:Start).TotalSeconds
                [pscustomobject]@{ ProcessId = 4; ParentProcessId = 0; CreationDate = [datetime]'2020-01-01'; Name = 'System'; ExecutablePath = $null }
                [pscustomobject]@{ ProcessId = 8; ParentProcessId = 4; CreationDate = [datetime]'2020-01-01'; Name = 'services.exe'; ExecutablePath = $null }
                if ($script:WithChildren -and $seconds -lt 5.5) {
                    [pscustomobject]@{ ProcessId = 2000; ParentProcessId = 1000; CreationDate = $script:Start; Name = 'browser.exe'; ExecutablePath = $null }
                }
                if ($script:WithChildren -and $seconds -ge 1 -and $seconds -lt 7.5 -and $seconds -ge 3.8) {
                    [pscustomobject]@{ ProcessId = 3000; ParentProcessId = 2000; CreationDate = $script:Start.AddSeconds(1); Name = 'helper.exe'; ExecutablePath = $null }
                }
            }
            $script:WithChildren = $false
        }

        It 'UC-12 shows the waiting time and writes the hint once for each program' {
            Use-TestPrograms @((New-TestMarkerProgram 'Contoso Editor'), (New-TestMarkerProgram 'Fabrikam Viewer'))
            $script:SwUninstallHintSeconds = 0
            (Invoke-SwUninstallMain) | Should -Be 0
            Get-TestLineCount ([regex]::Escape('The uninstaller may be waiting in its own window. Press Ctrl+C to stop; the uninstaller keeps running.')) | Should -Be 2
            Get-TestLineCount '(?<!\d)0:0\d(?!\d)' | Should -BeGreaterThan 0
        }

        It 'UC-12 writes no hint before the hint time' {
            Use-TestPrograms @(New-TestMarkerProgram 'Contoso Editor')
            $script:SwUninstallHintSeconds = 120
            $null = Invoke-SwUninstallMain
            Get-TestLineCount 'may be waiting in its own window' | Should -Be 0
        }

        It 'UC-12 UB-17 names the processes it still waits for, again only when they change' {
            Use-TestPrograms @(New-TestMarkerProgram 'Contoso Editor')
            $script:WithChildren = $true
            (Invoke-SwUninstallMain) | Should -Be 0
            $waiting = @($script:Lines | Where-Object { $_ -match 'Still waiting for: ' })
            $waiting.Count | Should -BeGreaterOrEqual 2
            $waiting.Count | Should -BeLessOrEqual 3
            $waiting[0] | Should -Match 'Still waiting for: browser\.exe'
            $waiting[0] | Should -Not -Match 'helper\.exe'
            @($waiting | Where-Object { $_ -match 'helper\.exe' }).Count | Should -BeGreaterOrEqual 1
        }
    }
}

Describe 'sw uninstall on real Windows' {
    BeforeAll {
        if ($script:OnWindows) {
            $script:TestId = 'SweeprTest-' + [guid]::NewGuid().ToString('N')
            $script:KeyRoot = 'HKCU:\Software\' + $script:TestId
            $script:Folder = Join-Path (Join-Path $env:LOCALAPPDATA 'Programs') $script:TestId
        }
    }
    AfterAll {
        if ($script:OnWindows -and $script:TestId) {
            if (Test-Path -LiteralPath $script:KeyRoot) { Remove-Item -LiteralPath $script:KeyRoot -Recurse -Force }
            if (Test-Path -LiteralPath $script:Folder) { Remove-Item -LiteralPath $script:Folder -Recurse -Force }
        }
    }

    It 'UB-22 [W] removes a program of its own, names the folder that stays and logs both lines' -Skip:(-not $script:HostIsWindows) {
        if (@('Normal', 'ElevatedNoSplit') -notcontains [string](Get-SwUninstallSessionType)) {
            Set-ItResult -Skipped -Because 'programs of the current user cannot be selected in this session'
            return
        }
        $entry = Join-Path (Join-Path $script:KeyRoot 'Uninstall') 'Contoso'
        $null = New-Item -Path $entry -Force
        $null = New-Item -ItemType Directory -Path $script:Folder -Force
        $uninstaller = Join-Path $script:Folder 'uninstall.cmd'
        $regKey = 'HKCU\Software\' + $script:TestId + '\Uninstall\Contoso'
        [System.IO.File]::WriteAllText($uninstaller, "@echo off`r`nreg delete `"$regKey`" /f >nul`r`n")
        [System.IO.File]::WriteAllText((Join-Path $script:Folder 'left.txt'), ('x' * 3000))
        Set-ItemProperty -LiteralPath $entry -Name DisplayName -Value $script:TestId
        Set-ItemProperty -LiteralPath $entry -Name UninstallString -Value ('"' + $uninstaller + '"')
        Set-ItemProperty -LiteralPath $entry -Name InstallLocation -Value $script:Folder

        $savedRoots = $script:SwUninstallRegistryRoots
        $savedLog = $script:SweeprOperationsLogFile
        $savedNoLog = $env:SWEEPR_NO_OPLOG
        $savedDry = $env:SWEEPR_DRY_RUN
        $savedState = $script:SweeprDryRunMode
        $savedConfig = $script:Config
        $log = Join-Path $TestDrive 'w5.log'
        try {
            $script:SwUninstallRegistryRoots = @('HKEY_CURRENT_USER\Software\' + $script:TestId + '\Uninstall')
            $script:SweeprOperationsLogFile = $log
            $script:Config = @{ ConfigPath = (Join-Path $TestDrive 'w5config'); CachePath = (Join-Path $TestDrive 'w5cache'); WhitelistFile = (Join-Path $TestDrive 'w5white.txt') }
            $env:SWEEPR_NO_OPLOG = $null
            $env:SWEEPR_DRY_RUN = $null
            $script:Lines = New-Object System.Collections.Generic.List[string]

            Mock Get-SwUninstallStorePackages { [pscustomobject]@{ Packages = @(); Complete = $true } }
            Mock Get-SwUninstallOtherUserEntries { [pscustomobject]@{ Entries = @(); Complete = $true; RootsRead = 0 } }
            Mock Select-SwUninstallPrograms { $Programs }
            Mock Test-SwInteractiveOutput { $true }
            Mock Set-SwUninstallCtrlCInput { }
            Mock Test-SwUninstallCtrlCPressed { $false }
            Mock Clear-SwUninstallInputBuffer { }
            Mock Read-Host { 'y' }
            Mock Start-SwSpinner { }
            Mock Stop-SwSpinner { }
            Mock Write-Host { $script:Lines.Add([string]$Object) }
            Mock Write-SwInfo { $script:Lines.Add([string]$Message) }
            Mock Write-SwSuccess { $script:Lines.Add([string]$Message) }
            Mock Write-SwWarning { $script:Lines.Add([string]$Message) }
            Mock Write-SwError { $script:Lines.Add([string]$Message) }
            Mock Show-SwResultFrame { }

            $code = Invoke-SwUninstallMain
        }
        finally {
            $script:SwUninstallRegistryRoots = $savedRoots
            $script:SweeprOperationsLogFile = $savedLog
            $env:SWEEPR_NO_OPLOG = $savedNoLog
            $env:SWEEPR_DRY_RUN = $savedDry
            $script:SweeprDryRunMode = $savedState
            $script:Config = $savedConfig
        }

        $code | Should -Be 0
        Test-Path -LiteralPath $entry | Should -BeFalse
        $text = $script:Lines -join "`n"
        $text | Should -Match ([regex]::Escape($script:TestId + ': left behind: ' + $script:Folder + ' ('))
        $text | Should -Not -Match 'left behind: .*\(not measured\)'
        Test-Path -LiteralPath $uninstaller | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:Folder 'left.txt') | Should -BeTrue
        $logged = [System.IO.File]::ReadAllText($log)
        $logged | Should -Match (' STARTED ' + [regex]::Escape($script:TestId))
        $logged | Should -Match (' UNINSTALLED ' + [regex]::Escape($script:TestId))
    }
}
