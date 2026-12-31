# Sweepr - tests for one program from the checks before the start to the proof of removal and the log lines
# (Invoke-SwUninstallProgram in lib\uninstall\removal.ps1).
#
# Rule numbers in the test names (UB-, S-) number the rules and safety invariants of the uninstall command.
# The registry, the session, the process start and the log are replaced; nothing is started or written.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'uninstall', 'removal.ps1'))
    $script:Counter = 0
    $script:UninstallKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-TestDir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:New-TestFile([string]$Path, [string]$Content = 'MZ') {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Content)
        $Path
    }
    function script:Q([string]$Path) { '"' + $Path + '"' }

    # A program object and, in the fake registry, the entry it was made from.
    function script:New-TestProgram {
        param([hashtable]$Set = @{}, [string]$KeyName = 'Contoso', [string]$Hive = 'HKEY_LOCAL_MACHINE')
        $key = $Hive + '\' + $script:UninstallKey + '\' + $KeyName
        $program = [pscustomobject]@{
            Id = 'registry:' + $key; Name = 'Contoso Editor'; Version = '1.0'; Publisher = 'Contoso'; PublisherDisplay = $null
            Source = 'Registry'; InstallLocation = $script:App; SizeBytes = $null; RegistryKey = $key; KeyName = $KeyName
            UninstallString = (Q $script:Exe) + ' /x'; QuietUninstallString = $null; WindowsInstaller = $false; PackageFullName = $null
            MergedKeys = @($key); Selectable = $true; OwnsFolder = $true
        }
        foreach ($name in $Set.Keys) { $program.$name = $Set[$name] }
        $values = @{ DisplayName = $program.Name; DisplayVersion = $program.Version; Publisher = $program.Publisher }
        foreach ($name in 'UninstallString', 'QuietUninstallString', 'InstallLocation') {
            if ($null -ne $program.$name) { $values[$name] = $program.$name }
        }
        if ($program.WindowsInstaller) { $values['WindowsInstaller'] = 1 }
        foreach ($entry in @($program.MergedKeys)) { $script:Registry[$entry] = $values.Clone() }
        $program
    }
    function script:ConvertTo-TestRegistryResult([hashtable]$Values) {
        $list = @()
        foreach ($name in $Values.Keys) {
            $kind = 'String'
            if ($Values[$name] -is [int]) { $kind = 'DWord' }
            $list += [pscustomobject]@{ Name = $name; Kind = $kind; Data = $Values[$name] }
        }
        [pscustomobject]@{ Values = $list; SubKeyNames = [string[]]@() }
    }
    function script:New-TestOutcome([string]$Outcome = 'Completed', $ExitCode = 0, $ErrorCode = $null, $Message = $null) {
        [pscustomobject]@{ Outcome = $Outcome; ExitCode = $ExitCode; ErrorCode = $ErrorCode; Message = $Message }
    }
    function script:Invoke-TestProgram {
        param($Program, [hashtable]$Extra = @{})
        $splat = @{ Program = $Program; ExpectedLaunch = (Get-SwUninstallLaunch -Program $Program) }
        foreach ($key in $Extra.Keys) { $splat[$key] = $Extra[$key] }
        Invoke-SwUninstallProgram @splat
    }
    function script:Get-TestActions { @($script:Ops | ForEach-Object { $_.Action }) -join ',' }
    function script:Get-TestTail($Program) {
        $launch = Get-SwUninstallLaunch -Program $Program
        '; location ' + $Program.InstallLocation + '; key ' + $Program.RegistryKey + '; command ' + $launch.FilePath + ' ' + $launch.Arguments
    }
}

Describe 'Invoke-SwUninstallProgram' {
    BeforeEach {
        $script:Counter++
        $script:Work = New-TestDir (P $TestDrive ('g' + $script:Counter))
        $script:Sys = New-TestDir (P $script:Work 'win' 'System32')
        $script:App = New-TestDir (P $script:Work 'App')
        $script:Exe = New-TestFile (P $script:App 'uninstall.exe')
        $script:HostPath = P $script:Work 'sweepr' 'pwsh.exe'
        $script:Registry = @{}
        $script:Unreadable = @()
        $script:Ops = New-Object System.Collections.Generic.List[object]
        $script:Session = 'Normal'
        $script:Started = $false
        $script:StateBefore = @{}
        $script:StateAfter = @{}
        $script:StateChecksAfter = 0
        $script:Outcome = New-TestOutcome
        $script:SavedSettle = $script:SwUninstallSettleSeconds
        $script:SavedTimeout = $script:SwUninstallTimeoutMilliseconds
        $script:SwUninstallSettleSeconds = 0
        $script:SweeprDryRunMode = $false

        Mock Get-SwUninstallSystemFolder { $script:Sys }
        Mock Test-SwUninstallFixedDrive { $true }
        Mock Get-SwUninstallHostPaths { $script:HostPath }
        Mock Get-SwUninstallSessionType { $script:Session }
        Mock Get-SwUninstallProcessTable {
            [pscustomobject]@{ ProcessId = 4; ParentProcessId = 0; CreationDate = [datetime]'2020-01-01'; Name = 'System'; ExecutablePath = $null }
            [pscustomobject]@{ ProcessId = 8; ParentProcessId = 4; CreationDate = [datetime]'2020-01-01'; Name = 'services.exe'; ExecutablePath = $null }
        }
        Mock Read-SwRegistryKey {
            $root = 'HKEY_CURRENT_USER\'
            if ($Hive -ceq 'LocalMachine') { $root = 'HKEY_LOCAL_MACHINE\' }
            $full = $root + $Path
            if ($script:Unreadable -contains $full) { throw 'access denied' }
            if ($script:Registry.ContainsKey($full)) { return ConvertTo-TestRegistryResult $script:Registry[$full] }
            $children = @($script:Registry.Keys | Where-Object { $_.StartsWith($full + '\') } | ForEach-Object { $_.Substring($full.Length + 1) })
            if ($children.Count -gt 0) { return [pscustomobject]@{ Values = @(); SubKeyNames = [string[]]$children } }
            return $null
        }
        Mock Get-SwUninstallRegistryEntries {
            $entries = @($script:Registry.Keys | Where-Object { $script:Unreadable -notcontains $_ } | ForEach-Object {
                    [pscustomobject]@{ KeyPath = $_; KeyName = $_.Substring($_.LastIndexOf('\') + 1); Values = $script:Registry[$_].Clone() }
                })
            [pscustomobject]@{ Entries = $entries; Complete = (@($script:Unreadable).Count -eq 0); RootsRead = 4 }
        }
        Mock Get-SwUninstallEntryState {
            if ($script:Started) {
                $script:StateChecksAfter++
                if ($script:StateAfter.ContainsKey($KeyPath)) { return $script:StateAfter[$KeyPath] }
                return 'Gone'
            }
            if ($script:StateBefore.ContainsKey($KeyPath)) { return $script:StateBefore[$KeyPath] }
            return 'Present'
        }
        Mock Test-SwUninstallCtrlCPressed { $false }
        Mock Invoke-SwUninstallProcess { $script:Started = $true; $script:Outcome }
        Mock Start-SwUninstallNativeProcess { throw 'no process is started in this test' }
        Mock Write-SwOperation { $script:Ops.Add([pscustomobject]@{ Action = $Action; Path = $Path; Detail = $Detail; Started = $script:Started }) }
    }
    AfterEach {
        $script:SwUninstallSettleSeconds = $script:SavedSettle
        $script:SwUninstallTimeoutMilliseconds = $script:SavedTimeout
        $script:SweeprDryRunMode = $true
    }

    Context 'checks before the start' {
        It 'S-2 UB-8 gives Preview in the dry-run state without reading, starting or logging' {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $script:SweeprDryRunMode = $true
            $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch
            $result.Result | Should -BeExactly 'Preview'
            Should -Invoke Read-SwRegistryKey -Times 0 -Exactly
            Should -Invoke Get-SwUninstallEntryState -Times 0 -Exactly
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
            $script:Ops.Count | Should -Be 0
        }

        It 'S-2 UB-8 counts an unknown dry-run state as a dry run' {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $script:SweeprDryRunMode = $null
            (Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch).Result | Should -BeExactly 'Preview'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'UB-8 skips a program of the current user in a session of type <Session>' -TestCases @(
            @{ Session = 'ElevatedByUac'; Detail = 'needs a session without administrator rights' }
            @{ Session = 'Unknown'; Detail = 'session type unknown' }
        ) {
            $program = New-TestProgram -Hive 'HKEY_CURRENT_USER'
            $script:Session = $Session
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Skipped'
            $result.Detail | Should -BeExactly $Detail
            $result.StopReason | Should -BeNullOrEmpty
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
            Get-TestActions | Should -BeExactly 'SKIPPED'
            $script:Ops[0].Detail | Should -Match ('^' + [regex]::Escape($Detail) + '; ')
        }

        It 'UB-8 skips a program that is not selectable' {
            $program = New-TestProgram -Set @{ Selectable = $false }
            (Invoke-TestProgram $program).Result | Should -BeExactly 'Skipped'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'UB-8 runs <Label>' -TestCases @(
            @{ Label = 'a program of the current user with administrator rights without a split token'; Hive = 'HKEY_CURRENT_USER'; Session = 'ElevatedNoSplit' }
            @{ Label = 'a program of the machine in a session elevated over UAC'; Hive = 'HKEY_LOCAL_MACHINE'; Session = 'ElevatedByUac' }
        ) {
            $program = New-TestProgram -Hive $Hive
            $script:Session = $Session
            (Invoke-TestProgram $program).Result | Should -BeExactly 'Removed'
        }

        It 'UB-8 reports AlreadyRemoved when every key of the program is gone' {
            $keys = @(('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso'), ('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso2'))
            $program = New-TestProgram -Set @{ MergedKeys = $keys }
            foreach ($key in $keys) { $script:StateBefore[$key] = 'Gone' }
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'AlreadyRemoved'
            $result.Detail | Should -BeExactly 'already removed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
            Get-TestActions | Should -BeExactly 'SKIPPED'
        }

        It 'UB-8 goes on when one key of the program is still there' {
            $keys = @(('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso'), ('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso2'))
            $program = New-TestProgram -Set @{ MergedKeys = $keys }
            $script:StateBefore[$keys[1]] = 'Gone'
            $null = Invoke-TestProgram $program
            Should -Invoke Invoke-SwUninstallProcess -Times 1 -Exactly
        }

        It 'UB-8 fails without a start when the registration cannot be read' {
            $program = New-TestProgram
            $script:StateBefore[$program.RegistryKey] = 'Unknown'
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'removal could not be verified'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'S-5 UB-8 fails when <Value> has changed since the list was made' -TestCases @(
            @{ Value = 'UninstallString'; Data = 'UNINSTALL' }
            @{ Value = 'QuietUninstallString'; Data = 'QUIET' }
            @{ Value = 'DisplayName'; Data = 'Contoso Editor 2' }
            @{ Value = 'InstallLocation'; Data = 'OTHER' }
            @{ Value = 'WindowsInstaller'; Data = 1 }
            @{ Value = 'SystemComponent'; Data = 1 }
            @{ Value = 'NoRemove'; Data = 1 }
        ) {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            if ($Data -ceq 'UNINSTALL') { $Data = (Q $script:Exe) + ' /y' }
            elseif ($Data -ceq 'QUIET') { $Data = (Q $script:Exe) + ' /q' }
            elseif ($Data -ceq 'OTHER') { $Data = P $script:Work 'Other' }
            $script:Registry[$program.RegistryKey][$Value] = $Data
            $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'UB-8 compares the values trimmed and the folder cleaned' {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $entry = $script:Registry[$program.RegistryKey]
            $entry['DisplayName'] = '  Contoso Editor  '
            $entry['UninstallString'] = '  ' + $program.UninstallString + ' '
            $entry['InstallLocation'] = '"' + $program.InstallLocation + [System.IO.Path]::DirectorySeparatorChar + '"'
            (Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch).Result | Should -BeExactly 'Removed'
        }

        It 'UB-8 fails for a program that is protected now' {
            $program = New-TestProgram -Set @{ Name = 'Microsoft Edge' }
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'S-4 UB-8 fails for a program that Sweepr runs from' {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $script:HostPath = P $script:App 'pwsh.exe'
            $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'UB-8 fails when the entry cannot be read again' {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $script:Unreadable = @($program.RegistryKey)
            $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'UB-8 fails when the program has no runnable uninstaller' {
            $program = New-TestProgram -Set @{ UninstallString = (Q (P $script:App 'gone.exe')) }
            $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch ([pscustomobject]@{ FilePath = 'x'; Arguments = ''; Kind = 'registered'; HandsOff = $false })
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'no runnable uninstaller'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'S-5 UB-8 fails <Label>' -TestCases @(
            @{ Label = 'without an expected command'; Mode = 'none' }
            @{ Label = 'with an expected command of null'; Mode = 'null' }
        ) {
            $program = New-TestProgram
            if ($Mode -eq 'none') { $result = Invoke-SwUninstallProgram -Program $program }
            else { $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $null }
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'S-5 UB-8 fails when the confirmed command differs in <Field>' -TestCases @(
            @{ Field = 'FilePath'; Value = 'C:\Other\uninstall.exe' }
            @{ Field = 'Arguments'; Value = '/X' }
            @{ Field = 'Kind'; Value = 'quiet' }
        ) {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $launch.$Field = $Value
            $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
        }

        It 'UB-8 compares the confirmed file without case' {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $launch.FilePath = $launch.FilePath.ToUpperInvariant()
            (Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch).Result | Should -BeExactly 'Removed'
        }
    }

    Context 'the start' {
        It 'S-6 UB-9 starts the confirmed command exactly once' {
            $program = New-TestProgram
            $result = Invoke-TestProgram $program
            Should -Invoke Invoke-SwUninstallProcess -Times 1 -Exactly
            Should -Invoke Invoke-SwUninstallProcess -Times 1 -Exactly -ParameterFilter { $FilePath -ceq $script:Exe -and $Arguments -ceq '/x' }
            $result.Launch.FilePath | Should -BeExactly $script:Exe
            $result.Launch.Arguments | Should -BeExactly '/x'
        }

        It 'S-6 UB-9 tries no second command after a quiet command that <Label>' -TestCases @(
            @{ Label = 'did not start'; Outcome = 'NotStarted'; State = 'Gone' }
            @{ Label = 'removed nothing'; Outcome = 'Completed'; State = 'Present' }
        ) {
            $program = New-TestProgram -Set @{ QuietUninstallString = (Q $script:Exe) + ' /s' }
            $script:Outcome = New-TestOutcome $Outcome 1 2 'not found'
            $script:StateAfter[$program.RegistryKey] = $State
            $null = Invoke-TestProgram $program
            Should -Invoke Invoke-SwUninstallProcess -Times 1 -Exactly
        }

        It 'UB-12 waits with the time limit of the script variable and without -NoWait' {
            $program = New-TestProgram
            $script:SwUninstallTimeoutMilliseconds = 4321
            $null = Invoke-TestProgram $program
            Should -Invoke Invoke-SwUninstallProcess -Times 1 -Exactly -ParameterFilter { $TimeoutMilliseconds -eq 4321 -and -not $NoWait }
        }

        It 'UB-12 UB-17 starts a hand-over to another program without waiting' {
            $steam = New-TestFile (P $script:App 'steam.exe')
            $program = New-TestProgram -Set @{ UninstallString = (Q $steam) + ' steam://uninstall/1' }
            $script:Outcome = New-TestOutcome 'Unproven' $null
            $result = Invoke-TestProgram $program
            Should -Invoke Invoke-SwUninstallProcess -Times 1 -Exactly -ParameterFilter { $NoWait }
            $result.Result | Should -BeExactly 'Unproven'
            $result.StopReason | Should -BeExactly 'Unproven'
        }

        It 'UB-12 passes OnWait on to the waiting with the time and the names' {
            $program = New-TestProgram
            $script:Seen = New-Object System.Collections.ArrayList
            Mock Invoke-SwUninstallProcess {
                $script:Started = $true
                if ($OnWait) { & $OnWait ([timespan]::FromSeconds(7)) ([string[]]@('child.exe')) }
                $script:Outcome
            }
            $null = Invoke-TestProgram $program -Extra @{ OnWait = { param($First, $Second) $null = $script:Seen.Add(@{ Time = $First; Names = $Second }) } }
            $script:Seen.Count | Should -Be 1
            $script:Seen[0].Time | Should -Be ([timespan]::FromSeconds(7))
            $script:Seen[0].Names -is [string[]] | Should -BeTrue
            $script:Seen[0].Names -join ',' | Should -BeExactly 'child.exe'
        }
    }

    Context 'not started, not proven, stopped' {
        It 'UB-11 reports a declined administrator prompt as failed and lets the run go on' {
            $program = New-TestProgram
            $script:Outcome = New-TestOutcome 'NotStarted' $null 1223 'canceled'
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'administrator prompt declined'
            $result.StopReason | Should -BeNullOrEmpty
        }

        It 'UB-11 reports another start error with its message' {
            $program = New-TestProgram
            $script:Outcome = New-TestOutcome 'NotStarted' $null 193 'not a valid application'
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'could not start: not a valid application'
            $result.StopReason | Should -BeNullOrEmpty
        }

        It 'S-7 S-8 UB-13 never reports Removed after <Outcome> and ends the run' -TestCases @(
            @{ Outcome = 'Unproven'; Detail = 'end of removal not confirmed' }
            @{ Outcome = 'TimedOut'; Detail = 'timed out after 30 minutes, uninstaller still running' }
            @{ Outcome = 'Cancelled'; Detail = 'stopped by Ctrl+C, uninstaller still running' }
        ) {
            $program = New-TestProgram
            $script:Outcome = New-TestOutcome $Outcome $null
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly $Outcome
            $result.StopReason | Should -BeExactly $Outcome
            $result.Detail | Should -BeExactly $Detail
            $script:StateChecksAfter | Should -Be 0
            Get-TestActions | Should -BeExactly 'STARTED,FAILED'
            $script:Ops[1].Detail | Should -BeExactly ($Detail + (Get-TestTail $program))
        }

        It 'UB-16 does not throw and reports Unproven when the waiting throws' {
            $program = New-TestProgram
            Mock Invoke-SwUninstallProcess { throw 'unexpected' }
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Unproven'
            $result.StopReason | Should -BeExactly 'Unproven'
        }
    }

    Context 'proof of removal' {
        It 'S-7 UB-13 reports StillInstalled after exit code 0 while the key is there' {
            $program = New-TestProgram
            $script:StateAfter[$program.RegistryKey] = 'Present'
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'StillInstalled'
            $result.Detail | Should -BeExactly 'still installed, exit code 0'
            $result.ExitCode | Should -Be 0
            $result.StopReason | Should -BeNullOrEmpty
        }

        It 'UB-13 reports Removed after exit code <ExitCode> when the key is gone' -TestCases @(
            @{ ExitCode = 1; Detail = 'exit code 1' }
            @{ ExitCode = $null; Detail = 'exit code unknown' }
        ) {
            $program = New-TestProgram
            $script:Outcome = New-TestOutcome 'Completed' $ExitCode
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Removed'
            $result.Detail | Should -BeExactly $Detail
        }

        It 'UB-13 reports another registration that remains' {
            $keys = @(('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso'), ('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso2'))
            $program = New-TestProgram -Set @{ MergedKeys = $keys }
            $script:StateAfter[$keys[1]] = 'Present'
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'StillInstalled'
            $result.Detail | Should -BeExactly 'another registration remains'
        }

        It 'UB-13 reports StillInstalled while the main key is there' {
            $keys = @(('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso'), ('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso2'))
            $program = New-TestProgram -Set @{ MergedKeys = $keys }
            $script:StateAfter[$keys[0]] = 'Present'
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'StillInstalled'
            $result.Detail | Should -BeExactly 'still installed, exit code 0'
        }

        It 'S-7 UB-13 fails when the registration cannot be read afterwards' {
            $program = New-TestProgram
            $script:StateAfter[$program.RegistryKey] = 'Unknown'
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'removal could not be verified'
            $result.StopReason | Should -BeNullOrEmpty
        }

        It 'UB-13 UB-17 waits for the registration to go' {
            $program = New-TestProgram
            $script:SwUninstallSettleSeconds = 10
            Mock Get-SwUninstallEntryState {
                if (-not $script:Started) { return 'Present' }
                $script:StateChecksAfter++
                if ($script:StateChecksAfter -le 2) { return 'Present' }
                return 'Gone'
            }
            (Invoke-TestProgram $program).Result | Should -BeExactly 'Removed'
            $script:StateChecksAfter | Should -BeGreaterThan 2
        }

        It 'UB-13 UB-17 does not wait for the registration after exit code 1602' {
            $program = New-TestProgram
            $script:SwUninstallSettleSeconds = 30
            $script:Outcome = New-TestOutcome 'Completed' 1602
            $script:StateAfter[$program.RegistryKey] = 'Present'
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = Invoke-TestProgram $program
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
            $result.Result | Should -BeExactly 'StillInstalled'
            $result.Detail | Should -BeExactly 'still installed, exit code 1602'
            $result.StopReason | Should -BeNullOrEmpty
        }

        It 'S-8 UB-13 ends the waiting on Ctrl+C and ends the run' {
            $program = New-TestProgram
            $script:SwUninstallSettleSeconds = 30
            $script:StateAfter[$program.RegistryKey] = 'Present'
            Mock Test-SwUninstallCtrlCPressed { $script:Started }
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $result = Invoke-TestProgram $program
            $watch.Elapsed.TotalSeconds | Should -BeLessThan 10
            $result.Result | Should -BeExactly 'StillInstalled'
            $result.StopReason | Should -BeExactly 'Cancelled'
        }
    }

    Context 'exit codes with consequences' {
        It 'UB-14 exit code <ExitCode>: restart needed <Restart>, stop reason "<Reason>"' -TestCases @(
            @{ ExitCode = 0; Restart = $false; Reason = '' }
            @{ ExitCode = 3010; Restart = $true; Reason = '' }
            @{ ExitCode = 1641; Restart = $true; Reason = 'Reboot' }
            @{ ExitCode = 1618; Restart = $false; Reason = 'Busy' }
        ) {
            $program = New-TestProgram
            $script:Outcome = New-TestOutcome 'Completed' $ExitCode
            $result = Invoke-TestProgram $program
            $result.RestartNeeded | Should -Be $Restart
            [string]$result.StopReason | Should -BeExactly $Reason
            $result.Result | Should -BeExactly 'Removed'
        }
    }

    Context 'a difference of one character without width' {
        It 'UB-8 UB-10 starts nothing when the confirmed <Field> differs only by such a character' -TestCases @(
            @{ Field = 'FilePath' }
            @{ Field = 'Arguments' }
        ) {
            $program = New-TestProgram
            $expected = Get-SwUninstallLaunch -Program $program
            $expected.$Field = $expected.$Field.Insert($expected.$Field.Length - 1, [string][char]0x200B)
            $result = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $expected
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
            Get-TestActions | Should -BeExactly 'FAILED'
        }

        It 'UB-8 takes <Name> that now differs only by such a character as changed' -TestCases @(
            @{ Name = 'UninstallString' }
            @{ Name = 'QuietUninstallString' }
            @{ Name = 'DisplayName' }
            @{ Name = 'InstallLocation' }
        ) {
            $program = New-TestProgram -Set @{ QuietUninstallString = (Q $script:Exe) + ' /quiet' }
            Test-SwUninstallRegistration -Program $program | Should -BeTrue
            $value = [string]$script:Registry[$program.RegistryKey][$Name]
            $script:Registry[$program.RegistryKey][$Name] = $value.Insert($value.Length - 2, [string][char]0x200B)

            Test-SwUninstallRegistration -Program $program | Should -BeFalse
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Failed'
            $result.Detail | Should -BeExactly 'registration changed'
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
            Get-TestActions | Should -BeExactly 'FAILED'
        }
    }

    Context 'another installation is running' {
        It 'UB-14 adds it to the text and the log line after exit code 1618 for <Label>' -TestCases @(
            @{ Label = 'a program that stays'; Main = 'Present'; Other = $null; Result = 'StillInstalled'; Text = 'still installed, exit code 1618, another installation is running' }
            @{ Label = 'another registration that remains'; Main = 'Gone'; Other = 'Present'; Result = 'StillInstalled'; Text = 'another registration remains, another installation is running' }
            @{ Label = 'a removal that cannot be verified'; Main = 'Unknown'; Other = $null; Result = 'Failed'; Text = 'removal could not be verified, another installation is running' }
        ) {
            $keys = @(('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso'), ('HKEY_LOCAL_MACHINE\' + $script:UninstallKey + '\Contoso2'))
            $program = New-TestProgram -Set @{ MergedKeys = $keys }
            $script:StateAfter[$keys[0]] = $Main
            if ($Other) { $script:StateAfter[$keys[1]] = $Other }
            $script:Outcome = New-TestOutcome 'Completed' 1618
            $answer = Invoke-TestProgram $program
            $answer.Result | Should -BeExactly $Result
            $answer.Detail | Should -BeExactly $Text
            $answer.StopReason | Should -BeExactly 'Busy'
            Get-TestActions | Should -BeExactly 'STARTED,FAILED'
            $script:Ops[1].Detail | Should -BeExactly ($Text + (Get-TestTail $program))
        }

        It 'UB-14 adds nothing after exit code 1618 when the program is removed' {
            $program = New-TestProgram
            $script:Outcome = New-TestOutcome 'Completed' 1618
            $result = Invoke-TestProgram $program
            $result.Result | Should -BeExactly 'Removed'
            $result.Detail | Should -BeExactly 'exit code 1618'
            $result.StopReason | Should -BeExactly 'Busy'
            Get-TestActions | Should -BeExactly 'STARTED,UNINSTALLED'
            $script:Ops[1].Detail | Should -BeExactly ('exit code 1618' + (Get-TestTail $program))
        }
    }

    Context 'operations log' {
        It 'UB-10 writes STARTED before the start and one result line after it' {
            $program = New-TestProgram
            $null = Invoke-TestProgram $program
            Get-TestActions | Should -BeExactly 'STARTED,UNINSTALLED'
            $script:Ops[0].Started | Should -BeFalse
            $script:Ops[1].Started | Should -BeTrue
            $script:Ops[0].Path | Should -BeExactly 'Contoso Editor'
            $script:Ops[1].Path | Should -BeExactly 'Contoso Editor'
            $script:Ops[0].Detail | Should -BeExactly ('uninstall started' + (Get-TestTail $program))
            $script:Ops[1].Detail | Should -BeExactly ('exit code 0' + (Get-TestTail $program))
        }

        It 'writes <Action> with "<Text>"' -TestCases @(
            @{ Action = 'FAILED'; Text = 'still installed, exit code 0'; Outcome = 'Completed'; ExitCode = 0; ErrorCode = $null; State = 'Present' }
            @{ Action = 'FAILED'; Text = 'still installed, exit code unknown'; Outcome = 'Completed'; ExitCode = $null; ErrorCode = $null; State = 'Present' }
            @{ Action = 'FAILED'; Text = 'removal could not be verified'; Outcome = 'Completed'; ExitCode = 0; ErrorCode = $null; State = 'Unknown' }
            @{ Action = 'FAILED'; Text = 'administrator prompt declined'; Outcome = 'NotStarted'; ExitCode = $null; ErrorCode = 1223; State = 'Present' }
            @{ Action = 'FAILED'; Text = 'could not start: boom'; Outcome = 'NotStarted'; ExitCode = $null; ErrorCode = 2; State = 'Present' }
        ) {
            $program = New-TestProgram
            $script:Outcome = New-TestOutcome $Outcome $ExitCode $ErrorCode 'boom'
            $script:StateAfter[$program.RegistryKey] = $State
            $null = Invoke-TestProgram $program
            Get-TestActions | Should -BeExactly ('STARTED,' + $Action)
            $script:Ops[1].Detail | Should -BeExactly ($Text + (Get-TestTail $program))
        }

        It 'writes only the result line with the registered command when nothing was started' {
            $program = New-TestProgram
            $launch = Get-SwUninstallLaunch -Program $program
            $launch.Arguments = '/other'
            $null = Invoke-SwUninstallProgram -Program $program -ExpectedLaunch $launch
            Get-TestActions | Should -BeExactly 'FAILED'
            $script:Ops[0].Detail | Should -BeExactly ('registration changed; location ' + $program.InstallLocation + '; key ' + $program.RegistryKey + '; registered ' + $program.UninstallString)
        }

        It 'leaves out the folder of a program without one' {
            $program = New-TestProgram -Set @{ InstallLocation = $null }
            $null = Invoke-TestProgram $program
            $script:Ops[1].Detail | Should -BeExactly ('exit code 0; key ' + $program.RegistryKey + '; command ' + $script:Exe + ' /x')
        }

        It 'S-14 writes no control or format character from data into the log' {
            $name = 'Contoso' + [char]27 + '[2J' + [char]0x202E + 'Editor' + [char]13 + [char]10
            $program = New-TestProgram -Set @{ Name = $name; UninstallString = (Q $script:Exe) + ' /x' + [char]0x200B + [char]7 }
            $null = Invoke-TestProgram $program
            $script:Ops.Count | Should -BeGreaterThan 0
            $pattern = '[\x00-\x1F\x7F-\x9F' + [char]0x200B + [char]0x202A + '-' + [char]0x202E + [char]0x2066 + '-' + [char]0x2069 + [char]0xFEFF + ']'
            foreach ($line in $script:Ops) {
                $line.Path | Should -Not -Match $pattern
                $line.Detail | Should -Not -Match $pattern
                $line.Path | Should -Match 'Contoso'
            }
        }
    }
}
