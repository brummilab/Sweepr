# Sweepr - tests for a real run of bin\uninstall.ps1 from the confirmation to the summary: the question, the
# pass over the programs, the lines about folders that are left behind, the preview and the summary frame.
#
# Rule numbers in the test names (UB-, UC-, S-) number the rules and safety invariants of the uninstall command.
# The inventory, the menu, the removal of one program, the folder report and the console are replaced.

BeforeDiscovery {
    $script:StopCases = @(
        @{ Result = 'TimedOut'; Reason = 'TimedOut'; Text = 'time limit'; Report = $false }
        @{ Result = 'Cancelled'; Reason = 'Cancelled'; Text = 'Ctrl\+C'; Report = $false }
        @{ Result = 'Unproven'; Reason = 'Unproven'; Text = 'end not confirmed'; Report = $false }
        @{ Result = 'StillInstalled'; Reason = 'Busy'; Text = 'another installation is running'; Report = $true }
        @{ Result = 'Removed'; Reason = 'Reboot'; Text = 'Windows is restarting'; Report = $true }
        @{ Result = 'Removed'; Reason = 'Cancelled'; Text = 'Ctrl\+C'; Report = $false }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'uninstall.ps1'))

    $script:RestartText = 'Windows needs a restart to finish. Sweepr does not restart it.'
    $script:StoreData = 'Store apps are removed together with their data.'
    $script:UserText = 'Registered for the current user; this command runs with administrator rights:'
    $script:WatchText = 'Sweepr cannot watch child processes here and will stop after the first desktop program.'
    $script:FolderNotice = 'Sweepr did not delete or move any folder. Check them for your own files before you delete them.'
    $script:HiddenText = 'shared or unclear, check yourself: folder name contains hidden characters'

    function script:New-TestProgram([string]$Name, [hashtable]$Set = @{}) {
        $key = 'HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\' + $Name
        $program = [pscustomobject]@{
            Id = 'registry:' + $key; Name = $Name; Version = '1.0'; Publisher = 'Contoso'; PublisherDisplay = $null
            Source = 'Registry'; InstallLocation = $null; SizeBytes = [long]1048576; RegistryKey = $key; KeyName = $Name
            UninstallString = '"C:\Tools\' + $Name + '\uninstall.exe" /registered'; QuietUninstallString = $null; WindowsInstaller = $false
            PackageFullName = $null; MergedKeys = @($key); Selectable = $true; OwnsFolder = $false
        }
        foreach ($field in $Set.Keys) { $program.$field = $Set[$field] }
        $program
    }
    function script:New-TestStoreProgram([string]$Name, [hashtable]$Set = @{}) {
        $full = ($Name -replace ' ', '.') + '_1.0.0.0_x64__0123456789abc'
        $defaults = @{ Id = 'package:' + $full; Source = 'WindowsStore'; PackageFullName = $full; RegistryKey = $null; UninstallString = $null
            MergedKeys = @(); Publisher = 'CN=1234ABCD'; PublisherDisplay = 'Contoso Studio' }
        foreach ($field in $Set.Keys) { $defaults[$field] = $Set[$field] }
        New-TestProgram $Name $defaults
    }
    function script:New-TestLaunch([string]$Name, [string]$Kind = 'nsis', [bool]$HandsOff = $false, [string]$Arguments = '/S') {
        [pscustomobject]@{ FilePath = 'C:\Tools\' + $Name + '\uninstall.exe'; Arguments = $Arguments; Kind = $Kind; HandsOff = $HandsOff }
    }
    function script:New-TestResult([string]$Result = 'Removed', $StopReason = $null, [string]$Detail = '', [bool]$Restart = $false) {
        if (-not $Detail) { $Detail = 'detail of ' + $Result }
        [pscustomobject]@{ Result = $Result; Detail = $Detail; ExitCode = 0; RestartNeeded = $Restart; StopReason = $StopReason; Launch = $null }
    }
    function script:New-TestFolder([string[]]$Names, [string]$Path, [string]$Status = 'LeftBehind', [bool]$Measurable = $true, [bool]$Hidden = $false) {
        [pscustomobject]@{ Path = $Path; Names = $Names; Status = $Status; Measurable = $Measurable; HasHiddenCharacters = $Hidden; Reason = '' }
    }
    function script:Use-TestPrograms([object[]]$Programs, [hashtable]$InventorySet = @{}) {
        $script:Selection = @($Programs)
        $script:Inventory = [pscustomobject]@{ Programs = @($Programs); ProtectedCount = 0; RegistryComplete = $true; StoreComplete = $true; Available = $true; SessionType = 'Normal' }
        foreach ($field in $InventorySet.Keys) { $script:Inventory.$field = $InventorySet[$field] }
    }
    function script:Remove-TestAnsi([string]$Text) { [regex]::Replace($Text, "$([char]27)\[[0-9;]*[A-Za-z]", '') }
    function script:Get-TestText { Remove-TestAnsi ($script:Lines -join "`n") }
    function script:Get-TestTextAfter([int]$Index) {
        if ($Index -ge $script:Lines.Count) { return '' }
        Remove-TestAnsi (@($script:Lines.ToArray())[$Index..($script:Lines.Count - 1)] -join "`n")
    }
    function script:Get-TestLineCount([string]$Text) { @($script:Lines | Where-Object { $_.Contains($Text) }).Count }
    # A written line and whether Ctrl+C was taken as a key when it was written.
    function script:Add-TestLine($Text) {
        $script:Lines.Add([string]$Text)
        $script:LineStates.Add([bool]$script:CtrlCEnabled)
    }
    function script:Get-TestFrame {
        $script:Frames.Count | Should -Be 1
        $script:Frames[0]
    }
    function script:Invoke-TestRun([hashtable]$Options = @{}) { [int](Invoke-SwUninstallMain @Options) }
}

Describe 'A run of sw uninstall' {
    BeforeEach {
        $script:SavedEnv = $env:SWEEPR_DRY_RUN
        $env:SWEEPR_DRY_RUN = $null
        $script:SavedState = $script:SweeprDryRunMode
        $script:Lines = New-Object System.Collections.Generic.List[string]
        $script:LineStates = New-Object System.Collections.Generic.List[bool]
        $script:Frames = New-Object System.Collections.Generic.List[object]
        $script:Events = New-Object System.Collections.Generic.List[string]
        $script:Invoked = New-Object System.Collections.Generic.List[string]
        $script:Expected = @{}
        $script:Launches = @{}
        $script:Results = @{}
        $script:Folders = @()
        $script:Outcomes = @()
        $script:Answer = 'y'
        $script:CtrlCEnabled = $false
        $script:StateSeen = @{}
        $script:Table = $true
        $script:ReportCalls = 0
        $script:Sizes = @{}
        $script:Eligibility = 'Eligible'
        Use-TestPrograms @((New-TestProgram 'Contoso Editor'), (New-TestProgram 'Fabrikam Viewer'), (New-TestProgram 'Northwind Sync'))

        Mock Get-SwUninstallInventory { $script:Inventory }
        Mock Select-SwUninstallPrograms { $script:Selection }
        Mock Get-SwUninstallLaunch {
            if ($Program.Source -ceq 'WindowsStore') { return $null }
            if ($script:Launches.ContainsKey($Program.Name)) { return $script:Launches[$Program.Name] }
            New-TestLaunch $Program.Name
        }
        Mock Invoke-SwUninstallProgram {
            $script:Invoked.Add($Program.Name)
            $script:Events.Add('invoke:' + $Program.Name)
            $script:Expected[$Program.Name] = $ExpectedLaunch
            $script:StateSeen['ctrlc-invoke'] = $script:CtrlCEnabled
            $script:LinesAtInvoke = $script:Lines.Count
            if ($script:Results.ContainsKey($Program.Name)) {
                $result = $script:Results[$Program.Name]
                if ($result -is [scriptblock]) { return & $result }
                return $result
            }
            New-TestResult 'Removed'
        }
        Mock Get-SwUninstallFolderReport {
            $script:ReportCalls++
            $script:Outcomes = @($Outcomes)
            $script:StateSeen['ctrlc-report'] = $script:CtrlCEnabled
            $script:Folders
        }
        Mock Measure-SwUninstallFolder {
            $script:Events.Add('measure:' + $Path)
            $script:StateSeen['ctrlc-measure:' + $Path] = $script:CtrlCEnabled
            $script:TimeoutSeen = $TimeoutSeconds
            if ($script:Sizes.ContainsKey($Path)) { return $script:Sizes[$Path] }
            [pscustomobject]@{ Complete = $true; Bytes = [long]2097152 }
        }
        Mock Get-SwUninstallProcessTable {
            if ($script:Table) { [pscustomobject]@{ ProcessId = 4 }; [pscustomobject]@{ ProcessId = 8 } }
            else { $null }
        }
        Mock Test-SwUninstallStoreEligibility { $script:Eligibility }
        Mock Invoke-SwUninstallProcess { throw 'nothing is started in this test' }
        Mock Start-SwUninstallNativeProcess { throw 'nothing is started in this test' }
        Mock Start-SwUninstallStoreRemoval { throw 'nothing is removed in this test' }
        Mock Remove-SwUninstallStorePackage { throw 'nothing is removed in this test' }
        Mock Write-SwOperation { throw 'the command itself writes no log line' }
        Mock Test-SwInteractiveOutput { $true }
        Mock Test-SwOutputRedirected { $false }
        Mock Read-SwUninstallKey { throw 'no key is given in this test' }
        Mock Clear-SwUninstallInputBuffer { $script:Events.Add('clear-input') }
        Mock Set-SwUninstallCtrlCInput { $script:CtrlCEnabled = $Enabled; $script:Events.Add('ctrlc:' + $Enabled) }
        Mock Test-SwUninstallCtrlCPressed { $false }
        Mock Read-Host {
            $script:Events.Add('read')
            $script:StateSeen['ctrlc-read'] = $script:CtrlCEnabled
            $script:Question = ($script:Lines -join "`n") + "`n" + [string]$Prompt
            $script:Answer
        }
        Mock Clear-Host { }
        Mock Start-SwSpinner { }
        Mock Stop-SwSpinner { }
        Mock Write-Host { Add-TestLine $Object }
        Mock Write-SwInfo { Add-TestLine $Message }
        Mock Write-SwSuccess { Add-TestLine $Message }
        Mock Write-SwWarning { Add-TestLine $Message }
        Mock Write-SwDryRun { Add-TestLine $Message }
        Mock Write-SwError { Add-TestLine $Message }
        Mock Write-SwDiagnosticLine { Add-TestLine $Message }
        Mock Show-SwResultFrame {
            $script:Events.Add('frame')
            $script:StateSeen['ctrlc-frame'] = $script:CtrlCEnabled
            $script:Frames.Add([pscustomobject]@{ Heading = [string]$Heading; Details = @($Details) })
        }
        Mock Get-SwConsoleSize { @{ Width = 80; Height = 24 } }
    }
    AfterEach {
        $env:SWEEPR_DRY_RUN = $script:SavedEnv
        $script:SweeprDryRunMode = $script:SavedState
    }

    Context 'confirmation' {
        It 'UC-10 names each program with version, publisher and kind before the question' {
            $script:Launches['Contoso Editor'] = New-TestLaunch 'Contoso Editor' 'msi'
            $script:Launches['Fabrikam Viewer'] = New-TestLaunch 'Fabrikam Viewer' 'registered'
            $script:Launches['Northwind Sync'] = $null
            $script:Selection[0].Version = '7.3.1'
            $script:Selection[0].PublisherDisplay = 'Contoso Displayed'
            $script:Selection[1].Publisher = 'Fabrikam Works'
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Match 'Continue\? \(y/N\)'
            $script:Question | Should -Match '7\.3\.1'
            $script:Question | Should -Match 'Contoso Displayed'
            $script:Question | Should -Match 'Fabrikam Works'
            $script:Question | Should -Match '(?<!not )silent'
            $script:Question | Should -Match 'opens a window'
            $script:Question | Should -Match 'no runnable uninstaller'
        }

        It 'UC-10 calls a command of kind <Kind> silent' -TestCases @(@{ Kind = 'msi' }, @{ Kind = 'quiet' }, @{ Kind = 'inno' }, @{ Kind = 'nsis' }) {
            $script:Selection = @($script:Selection[0])
            $script:Launches['Contoso Editor'] = New-TestLaunch 'Contoso Editor' $Kind
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Match 'silent'
            $script:Question | Should -Not -Match 'opens a window'
        }

        It 'UC-10 marks a Store app, calls it silent and warns that its data goes' {
            Use-TestPrograms @(New-TestStoreProgram 'Contoso Notes')
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Match 'Store'
            $script:Question | Should -Match 'silent'
            $script:Question | Should -Match 'Contoso Studio'
            $script:Question | Should -Not -Match 'CN=1234ABCD'
            $script:Question | Should -Not -Match 'no runnable uninstaller'
            $script:Question | Should -Match ([regex]::Escape($script:StoreData))
        }

        It 'UC-10 says nothing about Store data without a Store app' {
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Not -Match ([regex]::Escape($script:StoreData))
        }

        It 'UC-10 adds folder or id for programs that share name and version' {
            Use-TestPrograms @((New-TestProgram 'Contoso Editor' @{ InstallLocation = 'C:\Tools\EditorA' }), (New-TestProgram 'Contoso Editor' @{ Id = 'registry:second-entry' }))
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Match 'C:\\Tools\\EditorA'
            $script:Question | Should -Match 'registry:second-entry'
        }

        It 'UC-10 shows the full command of a program of the current user in a session with administrator rights' {
            $program = New-TestProgram 'Contoso Editor' @{ RegistryKey = 'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso' }
            Use-TestPrograms @($program) @{ SessionType = 'ElevatedNoSplit' }
            $script:Launches['Contoso Editor'] = New-TestLaunch 'Contoso Editor' 'quiet' $false '/quiet /user'
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Match ([regex]::Escape($script:UserText))
            $script:Question | Should -Match ([regex]::Escape('C:\Tools\Contoso Editor\uninstall.exe'))
            $script:Question | Should -Match ([regex]::Escape('/quiet /user'))
        }

        It 'UC-10 gives no such warning <Label>' -TestCases @(
            @{ Label = 'in a normal session'; Hive = 'HKEY_CURRENT_USER'; Session = 'Normal' }
            @{ Label = 'for a program of the machine'; Hive = 'HKEY_LOCAL_MACHINE'; Session = 'ElevatedNoSplit' }
        ) {
            $program = New-TestProgram 'Contoso Editor' @{ RegistryKey = ($Hive + '\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso') }
            Use-TestPrograms @($program) @{ SessionType = $Session }
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Not -Match ([regex]::Escape($script:UserText))
        }

        It 'UC-10 names a program that hands the removal to another program' {
            $script:Launches['Fabrikam Viewer'] = New-TestLaunch 'Fabrikam Viewer' 'registered' $true 'steam://uninstall/1'
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $script:Question | Should -Match 'Fabrikam Viewer hands the removal to another program; Sweepr stops after it\.'
            $script:Question | Should -Not -Match 'Contoso Editor hands the removal'
        }

        It 'UC-10 warns when child processes cannot be watched: <Label>' -TestCases @(
            @{ Label = 'a desktop program'; Table = $false; Store = $false; Warned = $true }
            @{ Label = 'only Store apps'; Table = $false; Store = $true; Warned = $false }
            @{ Label = 'the processes can be read'; Table = $true; Store = $false; Warned = $false }
        ) {
            $script:Table = $Table
            if ($Store) { Use-TestPrograms @(New-TestStoreProgram 'Contoso Notes') }
            $script:Answer = 'n'
            $null = Invoke-TestRun
            if ($Warned) { $script:Question | Should -Match ([regex]::Escape($script:WatchText)) }
            else { $script:Question | Should -Not -Match ([regex]::Escape($script:WatchText)) }
        }

        It 'UC-10 clears the input buffer right before the question' {
            $script:Answer = 'n'
            $null = Invoke-TestRun
            $at = $script:Events.IndexOf('read')
            $at | Should -BeGreaterThan 0
            $script:Events[$at - 1] | Should -BeExactly 'clear-input'
            @($script:Events | Where-Object { $_ -eq 'read' }).Count | Should -Be 1
        }

        It 'S-3 UC-10 takes "<Answer>" as no' -TestCases @(
            @{ Answer = '' }, @{ Answer = 'n' }, @{ Answer = 'yes' }, @{ Answer = 'j' }, @{ Answer = $null }
        ) {
            $script:Answer = $Answer
            $code = Invoke-TestRun
            $code | Should -Be 0
            $script:Invoked.Count | Should -Be 0
            (Get-TestText) | Should -Match 'Cancelled\.'
        }

        It 'UC-10 takes "<Answer>" as yes' -TestCases @(@{ Answer = 'y' }, @{ Answer = 'Y' }, @{ Answer = ' y ' }) {
            $script:Answer = $Answer
            $null = Invoke-TestRun
            $script:Invoked.Count | Should -Be 3
        }

        It 'S-5 UC-10 hands the command that was confirmed to the removal' {
            $script:Launches['Contoso Editor'] = New-TestLaunch 'Contoso Editor' 'msi' $false '/confirmed'
            $null = Invoke-TestRun
            $script:Expected['Contoso Editor'].Arguments | Should -BeExactly '/confirmed'
            $script:Expected['Contoso Editor'].Kind | Should -BeExactly 'msi'
            $script:Expected['Fabrikam Viewer'].FilePath | Should -BeExactly 'C:\Tools\Fabrikam Viewer\uninstall.exe'
        }
    }

    Context 'the pass' {
        It 'S-4 S-6 works through the selected programs only, each once' {
            $script:Selection = @($script:Selection[0], $script:Selection[2])
            $script:Results['Contoso Editor'] = New-TestResult 'Failed'
            $null = Invoke-TestRun
            $script:Invoked -join ',' | Should -BeExactly 'Contoso Editor,Northwind Sync'
        }

        It 'UB-16 takes programs that hand over to another program last' {
            Use-TestPrograms @((New-TestProgram 'A'), (New-TestProgram 'B'), (New-TestProgram 'C'), (New-TestProgram 'D'))
            $script:Launches['A'] = New-TestLaunch 'A' 'registered' $true
            $script:Launches['C'] = New-TestLaunch 'C' 'registered' $true
            $null = Invoke-TestRun
            $script:Invoked -join ',' | Should -BeExactly 'B,D,A,C'
        }

        It 'UC-11 takes Ctrl+C as a key from the first start on, not at the question' {
            $null = Invoke-TestRun
            $script:StateSeen['ctrlc-read'] | Should -BeFalse
            $script:StateSeen['ctrlc-invoke'] | Should -BeTrue
            $script:StateSeen['ctrlc-report'] | Should -BeTrue
            $script:CtrlCEnabled | Should -BeFalse
        }

        It 'UC-11 keeps the Ctrl+C mode through the last folder line and ends it before the summary frame' {
            $script:Folders = @((New-TestFolder 'Contoso Editor' 'C:\Tools\First'), (New-TestFolder 'Fabrikam Viewer' 'C:\Tools\Second' 'CheckYourself'))
            $null = Invoke-TestRun
            foreach ($path in 'C:\Tools\First', 'C:\Tools\Second') {
                $written = @(0..($script:Lines.Count - 1) | Where-Object { $script:Lines[$_].Contains($path) })
                $written.Count | Should -Be 1
                $script:LineStates[$written[0]] | Should -BeTrue
                $script:StateSeen['ctrlc-measure:' + $path] | Should -BeTrue
            }
            $script:Frames.Count | Should -Be 1
            $script:StateSeen['ctrlc-frame'] | Should -BeFalse
        }

        It 'UC-11 has ended the Ctrl+C mode when the frame appears <Label>' -TestCases @(
            @{ Label = 'after a run without folder lines'; Result = 'Removed'; Reason = $null }
            @{ Label = 'after a pass that ends at the time limit'; Result = 'TimedOut'; Reason = 'TimedOut' }
            @{ Label = 'after a pass that Ctrl+C ends'; Result = 'Cancelled'; Reason = 'Cancelled' }
        ) {
            $script:Results['Contoso Editor'] = New-TestResult $Result $Reason
            $null = Invoke-TestRun
            $script:Events | Should -Contain 'ctrlc:True'
            $script:Frames.Count | Should -Be 1
            $script:StateSeen['ctrlc-frame'] | Should -BeFalse
        }

        It 'UC-11 ends the Ctrl+C mode when <Label>' -TestCases @(
            @{ Label = 'the folder report fails'; Fail = 'report' }
            @{ Label = 'a measurement fails'; Fail = 'measure' }
        ) {
            if ($Fail -eq 'report') { Mock Get-SwUninstallFolderReport { throw 'report failed' } }
            else {
                $script:Folders = @(New-TestFolder 'Contoso Editor' 'C:\Tools\Left')
                Mock Measure-SwUninstallFolder { throw 'measurement failed' }
            }
            $null = Invoke-TestRun
            $script:Events | Should -Contain 'ctrlc:True'
            $script:CtrlCEnabled | Should -BeFalse
            if ($script:Frames.Count -gt 0) { $script:StateSeen['ctrlc-frame'] | Should -BeFalse }
        }

        It 'UC-12 shows the time and the names that OnWait is given by position' {
            Use-TestPrograms @(New-TestProgram 'Contoso Editor')
            $script:Shown = New-Object System.Collections.Generic.List[string]
            Mock Start-SwSpinner { $script:Shown.Add([string]$Message) }
            Mock Update-SwSpinner { $script:Shown.Add([string]$Message) }
            Mock Invoke-SwUninstallProgram {
                & $OnWait ([timespan]::FromSeconds(65)) ([string[]]@())
                & $OnWait ([timespan]::FromSeconds(121)) ([string[]]@('browser.exe', 'helper.exe'))
                & $OnWait ([timespan]::FromSeconds(122)) ([string[]]@('browser.exe', 'helper.exe'))
                New-TestResult 'Removed'
            }
            $saved = $script:SwUninstallHintSeconds
            try {
                $script:SwUninstallHintSeconds = 120
                (Invoke-TestRun) | Should -Be 0
            }
            finally { $script:SwUninstallHintSeconds = $saved }
            $shown = $script:Shown -join "`n"
            $shown | Should -Match '(?<!\d)1:05(?!\d)'
            $shown | Should -Match '(?<!\d)2:01(?!\d)'
            Get-TestLineCount 'The uninstaller may be waiting in its own window. Press Ctrl+C to stop; the uninstaller keeps running.' | Should -Be 1
            Get-TestLineCount 'Still waiting for:' | Should -Be 1
            Get-TestLineCount 'Still waiting for: browser.exe' | Should -Be 1
            Get-TestLineCount 'helper.exe' | Should -Be 1
        }

        It 'UC-11 names each program before it starts and writes its result after it' {
            $script:Results['Contoso Editor'] = { $script:BeforeFirst = Get-TestText; New-TestResult 'Removed' }
            $script:Selection = @($script:Selection[0])
            $script:Events.Clear()
            $null = Invoke-TestRun
            @(($script:BeforeFirst -split 'Continue')[-1] -split "`n" | Where-Object { $_ -match 'Contoso Editor' }).Count | Should -BeGreaterThan 0
            (Get-TestTextAfter $script:LinesAtInvoke) | Should -Match 'Contoso Editor.*removed'
        }

        It 'UC-11 writes "<Word>" for the result <Result>' -TestCases @(
            @{ Result = 'Removed'; Word = 'removed'; Detail = $false }
            @{ Result = 'AlreadyRemoved'; Word = 'already removed'; Detail = $false }
            @{ Result = 'StillInstalled'; Word = 'still installed'; Detail = $true }
            @{ Result = 'Failed'; Word = 'failed'; Detail = $true }
            @{ Result = 'Unproven'; Word = 'not confirmed'; Detail = $true }
            @{ Result = 'TimedOut'; Word = 'timed out'; Detail = $true }
            @{ Result = 'Cancelled'; Word = 'stopped'; Detail = $true }
            @{ Result = 'Skipped'; Word = 'skipped'; Detail = $true }
        ) {
            $script:Selection = @($script:Selection[0])
            $script:Results['Contoso Editor'] = New-TestResult $Result -Detail 'reason-marker-42'
            $null = Invoke-TestRun
            (Get-TestTextAfter $script:LinesAtInvoke) | Should -Match ('Contoso Editor.*' + $Word)
            if ($Detail) { (Get-TestTextAfter $script:LinesAtInvoke) | Should -Match 'reason-marker-42' }
            else { (Get-TestTextAfter $script:LinesAtInvoke) | Should -Not -Match 'reason-marker-42' }
        }

        It 'S-8 UB-16 starts nothing after a result <Result> with stop reason <Reason>' -TestCases $script:StopCases {
            $script:Results['Contoso Editor'] = New-TestResult $Result $Reason
            $script:Folders = @(New-TestFolder 'Contoso Editor' 'C:\Tools\Left')
            $code = Invoke-TestRun
            $code | Should -Be 1
            $script:Invoked -join ',' | Should -BeExactly 'Contoso Editor'
            $after = Get-TestTextAfter $script:LinesAtInvoke
            $after | Should -Match 'Fabrikam Viewer'
            $after | Should -Match 'Northwind Sync'
            $after | Should -Match $Text
            $frame = Get-TestFrame
            $frame.Heading | Should -BeExactly 'Uninstall incomplete'
            $frame.Details | Should -Contain 'Not started: 2'
            @($frame.Details | Where-Object { $_ -match $Text }).Count | Should -BeGreaterThan 0
            if ($Report) { $script:ReportCalls | Should -Be 1 }
            else {
                $script:ReportCalls | Should -Be 0
                (Get-TestText) | Should -Not -Match 'C:\\Tools\\Left'
            }
        }

        It 'S-8 UB-16 ends the pass when one program throws, and counts it as not confirmed' {
            $script:Results['Contoso Editor'] = { throw 'unexpected' }
            $code = Invoke-TestRun
            $code | Should -Be 1
            $script:Invoked -join ',' | Should -BeExactly 'Contoso Editor'
            $script:ReportCalls | Should -Be 0
            (Get-TestFrame).Details | Should -Contain 'Not confirmed: 1'
            (Get-TestFrame).Details | Should -Contain 'Not started: 2'
        }

        It 'UB-16 goes on after <Result> without a stop reason' -TestCases @(
            @{ Result = 'StillInstalled' }, @{ Result = 'Failed' }, @{ Result = 'Skipped' }
        ) {
            $script:Results['Contoso Editor'] = New-TestResult $Result
            $null = Invoke-TestRun
            $script:Invoked.Count | Should -Be 3
        }

        It 'S-8 UB-16 starts nothing after Ctrl+C between two programs and names no folder' {
            $script:Pressed = $false
            Mock Test-SwUninstallCtrlCPressed {
                if (-not $script:Pressed -and $script:Invoked.Count -eq 1) { $script:Pressed = $true; return $true }
                $false
            }
            $script:Folders = @(New-TestFolder 'Contoso Editor' 'C:\Tools\Left')
            $code = Invoke-TestRun
            $code | Should -Be 1
            $script:Invoked -join ',' | Should -BeExactly 'Contoso Editor'
            $script:ReportCalls | Should -Be 0
            $frame = Get-TestFrame
            $frame.Details | Should -Contain 'Removed: 1'
            $frame.Details | Should -Contain 'Not started: 2'
            @($frame.Details | Where-Object { $_ -match 'Ctrl\+C' }).Count | Should -BeGreaterThan 0
        }

        It 'exits 0 and names no folder after Ctrl+C once the last program is removed' {
            $script:Selection = @($script:Selection[0], $script:Selection[1])
            $script:Pressed = $false
            Mock Test-SwUninstallCtrlCPressed {
                if (-not $script:Pressed -and $script:Invoked.Count -eq 2) { $script:Pressed = $true; return $true }
                $false
            }
            $script:Folders = @(New-TestFolder 'Contoso Editor' 'C:\Tools\Left')
            $code = Invoke-TestRun
            $code | Should -Be 0
            $script:ReportCalls | Should -Be 0
            $frame = Get-TestFrame
            $frame.Heading | Should -BeExactly 'Uninstall complete'
            (Get-TestText) | Should -Not -Match 'C:\\Tools\\Left'
            @($frame.Details | Where-Object { $_ -match '^Folders' }).Count | Should -Be 0
        }

        It 'UB-14 writes the restart line once for a run' {
            $script:Results['Contoso Editor'] = New-TestResult 'Removed' -Restart $true
            $script:Results['Fabrikam Viewer'] = New-TestResult 'Removed' -Restart $true
            $null = Invoke-TestRun
            $inFrame = @($script:Frames[0].Details | Where-Object { $_.Contains($script:RestartText) }).Count
            ((Get-TestLineCount $script:RestartText) + $inFrame) | Should -Be 1
        }

        It 'UB-14 writes no restart line when none is needed' {
            $null = Invoke-TestRun
            Get-TestLineCount $script:RestartText | Should -Be 0
        }
    }

    Context 'folders that are left behind' {
        It 'UC-13 asks the folder report with every selected program and its result' {
            $script:Results['Contoso Editor'] = New-TestResult 'Removed'
            $script:Results['Fabrikam Viewer'] = New-TestResult 'StillInstalled'
            $null = Invoke-TestRun
            $script:ReportCalls | Should -Be 1
            foreach ($name in 'Contoso Editor', 'Fabrikam Viewer') {
                $outcome = @($script:Outcomes | Where-Object { $_.Program.Name -eq $name })
                $outcome.Count | Should -Be 1
            }
            @($script:Outcomes | Where-Object { $_.Program.Name -eq 'Contoso Editor' })[0].Result.Result | Should -BeExactly 'Removed'
            @($script:Outcomes | Where-Object { $_.Program.Name -eq 'Fabrikam Viewer' })[0].Result.Result | Should -BeExactly 'StillInstalled'
        }

        It 'UB-22 writes path and size of a folder that is left behind and the notice after the lines' {
            $script:Folders = @(New-TestFolder 'Contoso Editor' 'C:\Tools\Contoso Editor')
            $null = Invoke-TestRun
            $line = 'Contoso Editor: left behind: C:\Tools\Contoso Editor (' + (Format-SwByteSize -Bytes 2097152) + ')'
            Get-TestLineCount $line | Should -Be 1
            Get-TestLineCount $script:FolderNotice | Should -Be 1
            $text = Get-TestText
            $text.IndexOf($script:FolderNotice) | Should -BeGreaterThan $text.IndexOf($line)
            $script:TimeoutSeen | Should -Be $script:SwUninstallMeasureSeconds
            @($script:Events | Where-Object { $_ -eq 'measure:C:\Tools\Contoso Editor' }).Count | Should -Be 1
        }

        It 'UB-22 writes "in total" after the size of a folder to check, with all names' {
            $script:Folders = @(New-TestFolder @('Contoso Editor', 'Fabrikam Viewer') 'C:\Tools\Shared' 'CheckYourself')
            $null = Invoke-TestRun
            Get-TestLineCount ('Contoso Editor, Fabrikam Viewer: shared or unclear, check yourself: C:\Tools\Shared (' + (Format-SwByteSize -Bytes 2097152) + ' in total)') | Should -Be 1
        }

        It 'UB-22 writes "not measured" without a measurement for a folder that may not be measured' {
            $script:Folders = @(New-TestFolder 'Contoso Editor' 'C:\Program Files' 'CheckYourself' $false)
            $null = Invoke-TestRun
            Get-TestLineCount 'Contoso Editor: shared or unclear, check yourself: C:\Program Files (not measured)' | Should -Be 1
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UB-22 writes "not measured" for an incomplete measurement: <Status>' -TestCases @(
            @{ Status = 'LeftBehind'; Line = 'Contoso Editor: left behind: C:\Tools\Big (not measured)' }
            @{ Status = 'CheckYourself'; Line = 'Contoso Editor: shared or unclear, check yourself: C:\Tools\Big (not measured)' }
        ) {
            $script:Sizes['C:\Tools\Big'] = [pscustomobject]@{ Complete = $false; Bytes = [long]0 }
            $script:Folders = @(New-TestFolder 'Contoso Editor' 'C:\Tools\Big' $Status)
            $null = Invoke-TestRun
            Get-TestLineCount $Line | Should -Be 1
        }

        It 'UB-22 writes the whole path, however long' {
            $path = 'C:\Tools\' + ('very long folder name ' * 8) + 'end'
            $script:Folders = @(New-TestFolder 'Contoso Editor' $path)
            $null = Invoke-TestRun
            Get-TestLineCount $path | Should -Be 1
        }

        It 'S-10 UB-22 shows no path with hidden characters and measures nothing' {
            $path = 'C:\Tools\App' + [char]0x200B
            $script:Folders = @(New-TestFolder 'Contoso Editor' $path 'CheckYourself' $false $true)
            $null = Invoke-TestRun
            Get-TestLineCount ('Contoso Editor: ' + $script:HiddenText) | Should -Be 1
            (Get-TestText) | Should -Not -Match ([regex]::Escape('C:\Tools\App'))
            Get-TestLineCount $script:FolderNotice | Should -Be 1
            Should -Invoke Measure-SwUninstallFolder -Times 0 -Exactly
        }

        It 'UC-13 writes no notice without a folder line' {
            $null = Invoke-TestRun
            Get-TestLineCount $script:FolderNotice | Should -Be 0
        }

        It 'UC-13 stops the folder lines on Ctrl+C and counts only the lines shown' {
            $script:Folders = @((New-TestFolder 'Contoso Editor' 'C:\Tools\First'), (New-TestFolder 'Fabrikam Viewer' 'C:\Tools\Second'), (New-TestFolder 'Northwind Sync' 'C:\Tools\Third'))
            $script:Pressed = $false
            Mock Test-SwUninstallCtrlCPressed {
                if (-not $script:Pressed -and (Get-TestLineCount 'C:\Tools\First') -gt 0) { $script:Pressed = $true; return $true }
                $false
            }
            $code = Invoke-TestRun
            $code | Should -Be 0
            Get-TestLineCount 'C:\Tools\First' | Should -Be 1
            Get-TestLineCount 'C:\Tools\Second' | Should -Be 0
            Get-TestLineCount 'C:\Tools\Third' | Should -Be 0
            (Get-TestFrame).Details | Should -Contain 'Folders left behind: 1'
        }

        It 'UB-22 a folder never changes the exit code: <Code>' -TestCases @(
            @{ Result = 'Removed'; Code = 0 }, @{ Result = 'StillInstalled'; Code = 1 }
        ) {
            $script:Results['Contoso Editor'] = New-TestResult $Result
            $script:Folders = @((New-TestFolder 'Fabrikam Viewer' 'C:\Tools\Left'), (New-TestFolder 'Northwind Sync' 'C:\Tools\Unclear' 'CheckYourself'))
            (Invoke-TestRun) | Should -Be $Code
        }
    }

    Context 'summary' {
        It 'UC-13 T-22 gives the frame "Uninstall complete" with the count of removed programs' {
            $script:Results['Fabrikam Viewer'] = New-TestResult 'AlreadyRemoved'
            $code = Invoke-TestRun
            $code | Should -Be 0
            $frame = Get-TestFrame
            $frame.Heading | Should -BeExactly 'Uninstall complete'
            ($frame.Details -join '|') | Should -BeExactly 'Removed: 3'
        }

        It 'UC-13 counts every kind of result' {
            Use-TestPrograms @((New-TestProgram 'A'), (New-TestProgram 'B'), (New-TestProgram 'C'), (New-TestProgram 'D'), (New-TestProgram 'E'))
            $script:Results['A'] = New-TestResult 'StillInstalled'
            $script:Results['B'] = New-TestResult 'Failed'
            $script:Results['C'] = New-TestResult 'Skipped'
            $script:Results['D'] = New-TestResult 'TimedOut' 'TimedOut'
            $script:Folders = @((New-TestFolder 'A' 'C:\Tools\One'), (New-TestFolder 'B' 'C:\Tools\Two' 'CheckYourself'))
            $null = Invoke-TestRun
            $frame = Get-TestFrame
            $frame.Heading | Should -BeExactly 'Uninstall incomplete'
            foreach ($line in 'Removed: 0', 'Still installed: 1', 'Failed: 2', 'Not confirmed: 1', 'Not started: 1') { $frame.Details | Should -Contain $line }
            @($frame.Details | Where-Object { $_ -match '^Folders' }).Count | Should -Be 0
        }

        It 'UC-13 counts the folder lines by status' {
            $script:Folders = @((New-TestFolder 'A' 'C:\Tools\One'), (New-TestFolder 'B' 'C:\Tools\Two' 'CheckYourself'), (New-TestFolder 'C' 'C:\Tools\Three'))
            $null = Invoke-TestRun
            $frame = Get-TestFrame
            $frame.Details | Should -Contain 'Folders left behind: 2'
            $frame.Details | Should -Contain 'Folders to check yourself: 1'
        }
    }

    Context 'preview' {
        It 'UC-14 names program, kind, exact command and folder' {
            Use-TestPrograms @(New-TestProgram 'Contoso Editor' @{ InstallLocation = 'C:\Tools\EditorA' })
            $script:Launches['Contoso Editor'] = New-TestLaunch 'Contoso Editor' 'inno' $false '/SILENT /NORESTART'
            $code = Invoke-TestRun @{ DryRun = $true }
            $code | Should -Be 0
            $text = Get-TestText
            $text | Should -Match 'Contoso Editor'
            $text | Should -Match 'silent'
            $text | Should -Match ([regex]::Escape('C:\Tools\Contoso Editor\uninstall.exe'))
            $text | Should -Match ([regex]::Escape('/SILENT /NORESTART'))
            $text | Should -Match ([regex]::Escape('C:\Tools\EditorA'))
            $frame = Get-TestFrame
            $frame.Heading | Should -BeExactly 'Dry run complete - no changes made'
            $frame.Details | Should -Contain 'Would uninstall: 1'
        }

        It 'UA-10 UC-14 names the number of protected programs' {
            Use-TestPrograms @(New-TestProgram 'Contoso Editor') @{ ProtectedCount = 5 }
            $null = Invoke-TestRun @{ DryRun = $true }
            Get-TestLineCount 'Not listed: 5 protected (Windows components, Edge and WebView2, runtimes, drivers, programs Sweepr runs from)' | Should -Be 1
        }

        It 'UC-14 names the removal of a Store app' {
            $app = New-TestStoreProgram 'Contoso Notes'
            Use-TestPrograms @($app)
            $null = Invoke-TestRun @{ DryRun = $true }
            (Get-TestText) | Should -Match ([regex]::Escape('Remove-AppxPackage -Package ' + $app.PackageFullName))
            (Get-TestText) | Should -Match ([regex]::Escape($script:StoreData))
            (Get-TestFrame).Details | Should -Contain 'Would uninstall: 1'
        }

        It 'UC-14 does not count <Label>' -TestCases @(
            @{ Label = 'a Store app that is not eligible'; Mode = 'ineligible' }
            @{ Label = 'a program without a runnable uninstaller'; Mode = 'nolaunch' }
            @{ Label = 'a program that cannot be selected'; Mode = 'locked' }
        ) {
            $other = New-TestProgram 'Contoso Editor'
            if ($Mode -eq 'ineligible') {
                $subject = New-TestStoreProgram 'Contoso Notes'
                $script:Eligibility = 'Ineligible'
            }
            elseif ($Mode -eq 'nolaunch') {
                $subject = New-TestProgram 'Fabrikam Viewer'
                $script:Launches['Fabrikam Viewer'] = $null
            }
            else { $subject = New-TestProgram 'Northwind Sync' @{ Selectable = $false } }
            Use-TestPrograms @($other, $subject) @{ SessionType = 'ElevatedByUac' }
            Mock Test-SwInteractiveOutput { $false }
            $code = Invoke-TestRun @{ DryRun = $true }
            $code | Should -Be 0
            (Get-TestFrame).Details | Should -Contain 'Would uninstall: 1'
            if ($Mode -eq 'nolaunch') { (Get-TestText) | Should -Match ([regex]::Escape($subject.UninstallString)) }
            if ($Mode -eq 'locked') { (Get-TestText) | Should -Match 'run sw without administrator rights to remove this' }
        }

        It 'UC-14 gives the notices about another program and the current user' {
            $program = New-TestProgram 'Contoso Editor' @{ RegistryKey = 'HKEY_CURRENT_USER\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Contoso' }
            $handOff = New-TestProgram 'Fabrikam Viewer'
            Use-TestPrograms @($program, $handOff) @{ SessionType = 'ElevatedNoSplit' }
            $script:Launches['Fabrikam Viewer'] = New-TestLaunch 'Fabrikam Viewer' 'registered' $true 'steam://uninstall/1'
            $null = Invoke-TestRun @{ DryRun = $true }
            (Get-TestText) | Should -Match ([regex]::Escape($script:UserText))
            (Get-TestText) | Should -Match 'Fabrikam Viewer hands the removal to another program; Sweepr stops after it\.'
        }

        It 'S-2 S-3 UC-14 asks nothing, starts nothing, logs nothing and reports no folder' {
            Use-TestPrograms @((New-TestProgram 'Contoso Editor'), (New-TestStoreProgram 'Contoso Notes'))
            $null = Invoke-TestRun @{ DryRun = $true }
            $script:Invoked.Count | Should -Be 0
            $script:ReportCalls | Should -Be 0
            Should -Invoke Read-Host -Times 0 -Exactly
            Should -Invoke Invoke-SwUninstallProcess -Times 0 -Exactly
            Should -Invoke Start-SwUninstallStoreRemoval -Times 0 -Exactly
            Should -Invoke Remove-SwUninstallStorePackage -Times 0 -Exactly
            Should -Invoke Write-SwOperation -Times 0 -Exactly
        }
    }

    Context 'text from data' {
        It 'S-14 UC-16 writes no control or format character from a name, a command, a detail or an error' {
            $dirty = [string][char]27 + '[2J' + [char]0x202E + [char]0x200B + [char]0xFEFF + [char]7
            $program = New-TestProgram ('Contoso' + $dirty) @{ Publisher = 'Pub' + $dirty; Version = '1' + $dirty }
            Use-TestPrograms @($program)
            $script:Launches[$program.Name] = New-TestLaunch 'Contoso' 'registered' $true ('/x' + $dirty)
            $script:DirtyResult = New-TestResult 'Failed' -Detail ('boom' + $dirty)
            $script:Results[$program.Name] = $script:DirtyResult
            $script:Folders = @(New-TestFolder ('Contoso' + $dirty) 'C:\Tools\Left')
            $null = Invoke-TestRun
            $pattern = '[\x07\x1B' + [char]0x202E + [char]0x200B + [char]0xFEFF + ']'
            (Get-TestText) | Should -Not -Match $pattern
            $script:Question | Should -Not -Match $pattern
            (Get-TestText) | Should -Match 'Contoso'
        }

        It 'S-14 UC-16 writes no control or format character in the preview' {
            $dirty = [string][char]27 + '[2J' + [char]0x202E + [char]7
            Use-TestPrograms @(New-TestProgram ('Contoso' + $dirty) @{ InstallLocation = 'C:\Tools\App' + $dirty; UninstallString = 'x.exe' + $dirty })
            $script:Launches[('Contoso' + $dirty)] = $null
            $null = Invoke-TestRun @{ DryRun = $true }
            (Get-TestText) | Should -Not -Match ('[\x07\x1B' + [char]0x202E + ']')
        }
    }
}
