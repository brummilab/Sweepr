# Sweepr Windows - optimize step tests
# The run of bin/optimize.ps1 (Start-SwOptimizeRun) with the system state, the questions and the actions replaced
# by stand-ins, so no real repair, optimization or prompt runs on the test machine. Where a test needs the real
# actions, only the Windows cmdlets below them (Optimize-Volume, Repair-WindowsImage, Start-Process) are replaced.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:CoreDir = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'core')
    $script:BinDir = [System.IO.Path]::Combine($script:RepoRoot, 'bin')
    $script:OptimizeScript = [System.IO.Path]::Combine($script:BinDir, 'optimize.ps1')
    $script:HealthScript = [System.IO.Path]::Combine($script:CoreDir, 'health.ps1')
    $script:CheckScript = [System.IO.Path]::Combine($script:BinDir, 'check.ps1')
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'

    # ---- environment and script variables ---------------------------------------------------------

    $script:EnvNames = @('SWEEPR_DRY_RUN', 'SWEEPR_NO_OPLOG', 'SWEEPR_DEBUG', '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID', 'TEMP', 'TMP', 'TMPDIR')
    $script:StateNames = @('Config', 'SweeprDryRunMode', 'SweeprOperationsLogFile', 'SweeprOperationsLogStarted', 'CurrentSection', 'SectionCollector', 'SpinnerDisabled')
    function script:Save-Env {
        $saved = @{}
        foreach ($name in $script:EnvNames) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        $saved
    }
    function script:Restore-Env([hashtable]$Saved) {
        foreach ($name in @($Saved.Keys)) { Set-Env $name $Saved[$name] }
    }
    # An empty value removes the variable.
    function script:Set-Env([string]$Name, [AllowNull()][AllowEmptyString()][string]$Value) {
        if ([string]::IsNullOrEmpty($Value)) { [System.Environment]::SetEnvironmentVariable($Name, [NullString]::Value) }
        else { [System.Environment]::SetEnvironmentVariable($Name, $Value) }
    }
    function script:Save-State {
        $state = @{}
        foreach ($name in $script:StateNames) {
            $variable = Get-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue
            if ($null -eq $variable) { $state[$name] = @{ Exists = $false; Value = $null }; continue }
            $value = $variable.Value
            if ($value -is [hashtable]) { $value = $value.Clone() }
            $state[$name] = @{ Exists = $true; Value = $value }
        }
        $state
    }
    function script:Restore-State([hashtable]$State) {
        foreach ($name in $script:StateNames) {
            $entry = $State[$name]
            if ($entry.Exists) { Set-Variable -Name $name -Scope Script -Value $entry.Value }
            else { Remove-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue }
        }
    }
    function script:Remove-Ansi([string]$Text) { [regex]::Replace($Text, "$([char]27)\[[0-9;]*[A-Za-z]", '') }

    # ---- data of the system state (the objects of the health module) ------------------------------

    $script:Now = [datetime]::new(2026, 12, 1, 10, 0, 0)

    function script:New-Drive {
        param([string]$Drive = 'C:', [AllowNull()]$Health = 'Healthy', [AllowNull()]$MediaType = 'SSD', [AllowNull()]$External = $false,
            [string]$State = 'unknown', [AllowNull()]$Last = $null, [AllowNull()]$DiskName = 'Example Disk', [bool]$IsSystem = $false)
        [pscustomobject]@{
            Drive = $Drive; Label = 'Data'; FileSystem = 'NTFS'; SizeBytes = [long]536870912000; FreeBytes = [long]128849018880; FreePercent = 24.0
            IsSystem = $IsSystem; Health = $Health; DiskNumber = 0; DiskName = $DiskName; External = $External; MediaType = $MediaType
            LastOptimized = $Last; OptimizedState = $State
        }
    }
    function script:New-PhysicalDisk([string]$Name, [string]$Health = 'Healthy', [string]$Media = 'SSD', [string]$DeviceId = '0') {
        [pscustomobject]@{ Name = $Name; DeviceId = $DeviceId; Health = $Health; MediaType = $Media }
    }
    function script:New-StartEntry([string]$Name, [string]$Source = 'HKCU Run', [bool]$Active = $true) {
        [pscustomobject]@{ Name = $Name; Command = ('C:\Example\' + $Name + '.exe'); Source = $Source; Active = $Active }
    }
    # A complete, healthy set of data; a test changes the fields it needs.
    function script:New-HealthData {
        [pscustomobject]@{
            IsAdmin = $true
            Disks = [pscustomobject]@{
                Measured = $true; Reason = $null
                Drives = @((New-Drive -Drive 'C:' -IsSystem $true -DiskName 'System SSD' -MediaType 'SSD'))
                PhysicalDisks = [pscustomobject]@{ Measured = $true; Reason = $null; Items = @((New-PhysicalDisk 'System SSD')) }
            }
            Memory = [pscustomobject]@{ Measured = $true; Reason = $null; TotalBytes = [long]17179869184; FreeBytes = [long]6442450944; UsedBytes = [long]10737418240; UsedPercent = 62.5 }
            Uptime = [pscustomobject]@{ Measured = $true; Reason = $null; LastBoot = $script:Now.AddDays(-5.2); UptimeDays = 5.2 }
            Updates = [pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = $script:Now.AddDays(-10); DaysSinceLastInstall = 10; Recent = @() }
            PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 0; Important = 0 }
            Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = 0; Registered = 0; Entries = @(); Missing = @() }
            Reboot = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $false; Markers = @() }
            NotMeasured = @()
            Findings = @()
        }
    }
    function script:Get-SystemEntry { @($script:Health.Disks.Drives | Where-Object { $_.Drive -eq 'C:' }) | Select-Object -First 1 }
    function script:Set-SystemDisk([hashtable]$Values) { $drive = Get-SystemEntry; foreach ($key in $Values.Keys) { $drive.$key = $Values[$key] } }

    # ---- one case: environment, spies and stand-ins for the seams of the command -----------------------

    function script:Initialize-Optimize {
        param([switch]$RealActions, [switch]$RealPower)
        $script:SavedState = Save-State
        $script:SavedEnv = Save-Env
        $work = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($work)
        $script:Work = $work
        Set-Env 'SWEEPR_NO_OPLOG' '1'
        Set-Env 'SWEEPR_DRY_RUN' $null
        Set-Env 'SWEEPR_DEBUG' $null
        Set-Env '_SWEEPR_OPLOG_RUN_COMMAND' $null
        Set-Env '_SWEEPR_OPLOG_RUN_ID' $null
        $script:Config = @{ ConfigPath = (Join-Path $work 'config'); CachePath = (Join-Path $work 'cache') }
        $script:SweeprDryRunMode = $true
        $script:SectionCollector = $null
        $script:SpinnerDisabled = $true
        $script:CurrentSection = @{ Active = $false; Activity = $false; Name = 'Example section' }
        $script:SweeprOperationsLogFile = Join-Path $work 'operations.log'
        $script:SweeprOperationsLogStarted = $false

        $script:Health = New-HealthData
        $script:FixedFindings = $null
        $script:AdminValue = $true
        $script:Interactive = $true
        $script:SysDrive = 'C:'
        $script:Power = 'external'
        $script:VolumeHealth = 'Healthy'
        $script:ImageSeq = @('Healthy')
        $script:ImageCalls = 0
        $script:Answers = @{ repair = 'n'; sfc = 'n' }
        $script:RepairRestart = $false
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = 'Windows Resource Protection did not find any integrity violations.'; Reason = $null }
        $script:SfcText = 'Windows Resource Protection did not find any integrity violations.'
        $script:SfcExit = 0
        $script:Said = [System.Collections.Generic.List[string]]::new()
        $script:Ops = [System.Collections.Generic.List[object]]::new()
        $script:Frames = [System.Collections.Generic.List[object]]::new()
        $script:Questions = [System.Collections.Generic.List[string]]::new()
        $script:Modes = [System.Collections.Generic.List[bool]]::new()
        $script:ActionModes = [System.Collections.Generic.List[string]]::new()

        Mock Get-SwHealth {
            $data = $script:Health
            if ($null -eq $script:FixedFindings) { $data.Findings = @(Get-SwHealthFindings -Health $data) } else { $data.Findings = @($script:FixedFindings) }
            $data
        }
        Mock Get-SwHealthNow { $script:Now }
        Mock Test-SwAdmin { $script:AdminValue }
        Mock Get-SwSystemDrive { $script:SysDrive }
        Mock Test-SwInteractiveOutput { [bool]$script:Interactive }
        Mock Test-SwOutputRedirected { $false }
        if (-not $RealPower) { Mock Get-SwPowerState { [pscustomobject]@{ State = $script:Power } } }
        Mock Get-SwVolumeHealth { [pscustomobject]@{ Measured = ($script:VolumeHealth -ne 'NotRead'); Reason = $null; Present = $true; HealthStatus = $null; Health = $script:VolumeHealth } }
        Mock Get-SwImageHealth {
            $script:ImageCalls++
            $sequence = @($script:ImageSeq)
            $state = $sequence[[Math]::Min($script:ImageCalls - 1, $sequence.Count - 1)]
            [pscustomobject]@{ Measured = ($null -ne $state); Reason = $null; State = $state; TimedOut = $false }
        }
        Mock Get-SwPlatformInfo { [pscustomobject]@{ SystemDirectory = 'C:\Windows\System32'; Is64BitProcess = $true; Is64BitOs = $true } }
        Mock Set-SwDryRunMode {
            $value = $false
            if ($PesterBoundParameters.ContainsKey('Enabled')) { $value = [bool]$PesterBoundParameters['Enabled'] }
            $script:Modes.Add($value)
            $script:SweeprDryRunMode = $value
        }
        if ($RealActions) {
            Mock Optimize-Volume { $script:ActionModes.Add('volume:' + (Test-SwDryRunMode)) }
            Mock Repair-WindowsImage {
                $script:ActionModes.Add('image:' + (Test-SwDryRunMode))
                [pscustomobject]@{ ImageHealthState = 'Healthy'; RestartNeeded = $script:RepairRestart }
            }
            Mock Start-Process {
                $script:ActionModes.Add('process:' + (Test-SwDryRunMode))
                [System.IO.File]::WriteAllBytes($RedirectStandardOutput, [System.Text.Encoding]::Unicode.GetBytes($script:SfcText))
                [pscustomobject]@{ ExitCode = $script:SfcExit }
            }
        }
        else {
            Mock Invoke-SwVolumeOptimize { $script:ActionModes.Add('volume:' + (Test-SwDryRunMode)) }
            Mock Invoke-SwImageRepair { $script:ActionModes.Add('image:' + (Test-SwDryRunMode)); [pscustomobject]@{ RestartNeeded = $script:RepairRestart } }
            Mock Invoke-SwSystemFileCheck { $script:ActionModes.Add('sfc:' + (Test-SwDryRunMode)); [pscustomobject]$script:SfcResult }
        }
        Mock Read-Host {
            $prompt = [string]$PesterBoundParameters['Prompt']
            $script:Questions.Add($prompt)
            if ($prompt -match 'Repair the system image') { return $script:Answers['repair'] }
            if ($prompt -match 'System File Checker') { return $script:Answers['sfc'] }
            'n'
        }
        Mock Clear-SwOptimizeInputBuffer { }
        Mock Write-SwOperation {
            $script:Ops.Add([pscustomobject]@{ Action = [string]$PesterBoundParameters['Action']; Path = [string]$PesterBoundParameters['Path']; Detail = [string]$PesterBoundParameters['Detail'] })
        }
        Mock Show-SwResultFrame { $script:Frames.Add([pscustomobject]@{ Heading = [string]$PesterBoundParameters['Heading']; Details = @($PesterBoundParameters['Details']) }) }
        Mock Start-SwSpinner { }
        Mock Stop-SwSpinner { }
        Mock Clear-Host { }
        Mock Start-SwSection { $script:Said.Add('== ' + [string]$PesterBoundParameters['Title']) }
        Mock Set-SwSectionActivity { }
        Mock Stop-SwSection { }
        foreach ($writer in @('Write-SwInfo', 'Write-SwSuccess', 'Write-SwWarning', 'Write-SwError', 'Write-SwDryRun')) {
            Mock $writer { $script:Said.Add((Remove-Ansi ([string]$PesterBoundParameters['Message']))) }
        }
        Mock Write-Host {
            $object = ''
            if ($PesterBoundParameters.ContainsKey('Object')) { $object = (@($PesterBoundParameters['Object'] | ForEach-Object { [string]$_ }) -join ' ') }
            $script:Said.Add((Remove-Ansi $object))
        }
    }
    function script:Stop-Optimize {
        Restore-Env $script:SavedEnv
        Restore-State $script:SavedState
    }

    # Runs the command; checks that it gives one [int] and nothing else; gives it.
    function script:Invoke-Run {
        param([bool]$DryRun = $false)
        $out = @(Start-SwOptimizeRun -IsDryRun $DryRun)
        $out.Count | Should -Be 1 -Because 'the run gives the exit code and nothing else'
        $out[0] | Should -BeOfType [int]
        [int]$out[0]
    }
    function script:Get-FrameLines { @($script:Frames | ForEach-Object { @($_.Details) } | ForEach-Object { Remove-Ansi ([string]$_) }) }
    function script:Get-FrameHeading { if ($script:Frames.Count -gt 0) { Remove-Ansi ([string]$script:Frames[$script:Frames.Count - 1].Heading) } else { '' } }
    function script:Get-AllText { (@($script:Said) + @(Get-FrameHeading) + @(Get-FrameLines)) -join "`n" }
    function script:Get-ProblemCount {
        $line = @(Get-FrameLines | Where-Object { $_ -like 'Problems found: *' })
        if ($line.Count -ne 1) { return -1 }
        [int]$line[0].Substring('Problems found: '.Length)
    }
    # The words that never appear on the console, in the help or in the log.
    function script:Get-ForbiddenHits([string]$Text) {
        $hits = @()
        foreach ($word in @('DNS', 'ARP', 'Winsock', 'Search Index', 'Icon Cache', 'Font Cache', 'Store Cache', 'wsreset', 'System image is healthy', 'No restart pending', 'never optimized')) {
            if ($word -ceq 'DNS' -or $word -ceq 'ARP') { if ([regex]::IsMatch($Text, '\b' + $word + '\b')) { $hits += $word } }
            elseif ($Text.IndexOf($word, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hits += $word }
        }
        $hits
    }
    function script:Get-FileAst([string]$Path) {
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    }
    function script:Get-CommandsNamed($Ast, [string[]]$Names) {
        @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | Where-Object { $name = $_.GetCommandName(); $null -ne $name -and $Names -contains $name })
    }

    $script:RootState = Save-State
    $script:RootEnv = Save-Env
    foreach ($module in 'base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1', 'health.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:OptimizeScript

    # Plain functions stand in for the Windows cmdlets, so that Pester can mock and count them on every platform.
    function script:Optimize-Volume { param($DriveLetter) }
    function script:Repair-WindowsImage { param([switch]$Online, [switch]$CheckHealth, [switch]$RestoreHealth, [switch]$NoRestart) }
    function script:Clear-DnsClientCache { }
    function script:netsh { }
    foreach ($name in @('Restart-Computer', 'Stop-Computer', 'Set-Service', 'Stop-Service', 'Start-Service', 'Restart-Service', 'Get-Service')) {
        if (-not (Get-Command $name -ErrorAction SilentlyContinue)) { Set-Item -Path "function:script:$name" -Value { param() } }
    }
}

AfterAll {
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
}

Describe 'Power before the drive optimization' {
    BeforeEach {
        Initialize-Optimize -RealPower
        $script:PowerLine = 'Online'
        $script:NoBattery = $false
        $script:Batteries = @([pscustomobject]@{ DeviceID = 'pack' })
        $script:BatteryStatus = @()
        $script:BatteryStatusThrows = $false
        Mock Get-SwSystemPowerStatus { [pscustomobject]@{ PowerLineStatus = $script:PowerLine; NoSystemBattery = $script:NoBattery } }
        Mock Invoke-SwCimQuery {
            if ($ClassName -eq 'Win32_Battery') { return @($script:Batteries) }
            if ($ClassName -eq 'BatteryStatus') { if ($script:BatteryStatusThrows) { throw 'power source unreadable' }; return @($script:BatteryStatus) }
            @()
        }
    }
    AfterEach { Stop-Optimize }

    It 'Keeps disk optimization off battery and unknown power: <State>' -TestCases @(
        @{ State = 'battery' }, @{ State = 'unknown' }, @{ State = 'partial' }, @{ State = 'line offline' }
    ) {
        param($State)
        switch ($State) {
            'battery' { $script:PowerLine = 'Offline'; $script:BatteryStatus = @([pscustomobject]@{ Active = $true; PowerOnline = $false; Discharging = $true }) }
            'unknown' { $script:BatteryStatusThrows = $true }
            'partial' { $script:BatteryStatus = @() }
            'line offline' { $script:PowerLine = 'Offline'; $script:BatteryStatus = @([pscustomobject]@{ Active = $true; PowerOnline = $true; Discharging = $false }) }
        }
        $null = Invoke-Run
        @($script:ActionModes | Where-Object { $_ -like 'volume:*' }).Count | Should -Be 0
        @(Get-FrameLines) | Should -Contain 'Not optimized: C: (no external power confirmed)'
    }

    It 'Allows a laptop only with complete online non-discharging power evidence and the power line online' {
        $script:BatteryStatus = @([pscustomobject]@{ Active = $true; PowerOnline = $true; Discharging = $false })
        $null = Invoke-Run
        @($script:ActionModes | Where-Object { $_ -like 'volume:*' }).Count | Should -Be 1
        @(Get-FrameLines) | Should -Contain 'Optimized: C:'
    }
}

Describe 'sw optimize steps' {
    BeforeEach { Initialize-Optimize }
    AfterEach { Stop-Optimize }

    It 'Checks target disk health before optimization and keeps a failing target untouched' {
        Set-SystemDisk @{ Health = 'Warning' }
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk 'System SSD' 'Warning'))
        $null = Invoke-Run
        @($script:ActionModes | Where-Object { $_ -like 'volume:*' }).Count | Should -Be 0
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        @(Get-FrameLines) | Should -Contain 'Not optimized: C: (disk reports Warning)'
    }

    It 'An unrelated unhealthy disk does not block the healthy system disk' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk 'System SSD' 'Healthy' 'SSD' '0'), (New-PhysicalDisk 'External' 'Unhealthy' 'HDD' '1'))
        $null = Invoke-Run
        @($script:ActionModes | Where-Object { $_ -like 'volume:*' }).Count | Should -Be 1
    }

    It 'Still checks the target disk when the physical inventory fails: <Health>' -TestCases @(
        @{ Health = 'Unhealthy'; Writes = 0 }, @{ Health = 'Warning'; Writes = 0 }, @{ Health = 'Healthy'; Writes = 1 }, @{ Health = 'NotRead'; Writes = 0 }
    ) {
        param($Health, $Writes)
        $script:Health.Disks.PhysicalDisks = [pscustomobject]@{ Measured = $false; Reason = 'storage inventory unavailable'; Items = @() }
        Set-SystemDisk @{ Health = $Health }
        $null = Invoke-Run
        @($script:ActionModes | Where-Object { $_ -like 'volume:*' }).Count | Should -Be $Writes
        (Get-AllText) | Should -Match 'The list of disks could not be read'
    }

    It 'Unknown disk health does not invent a critical failure' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk 'RAID' 'Unknown'))
        $null = Invoke-Run
        $text = Get-AllText
        $text | Should -Match 'RAID: health unknown'
        $text | Should -Not -Match '(?i)critical|back up'
        Get-ProblemCount | Should -Be 0
    }

    It 'OP-40 changes nothing, asks nothing and logs nothing in an elevated dry run' {
        $script:ImageSeq = @('Repairable')
        $code = Invoke-Run -DryRun $true
        $code | Should -Be 0
        $script:ActionModes.Count | Should -Be 0
        $script:Ops.Count | Should -Be 0
        $script:Questions.Count | Should -Be 0
        @($script:Modes | Where-Object { -not $_ }).Count | Should -Be 0
        (Get-AllText) | Should -Match 'Would optimize C:'
        @(Get-FrameLines) | Should -Contain 'Would optimize: C:'
        Get-FrameHeading | Should -BeExactly 'Dry run complete - no changes made'
        @(Get-ForbiddenHits (Get-AllText)) | Should -Be @()
    }

    It 'Uses the singular noun for one active startup app and one important update' {
        $script:Health.Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = 1; Registered = 1; Entries = @((New-StartEntry 'NotesSync')); Missing = @() }
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 1; Important = 1 }
        $null = Invoke-Run
        $text = Get-AllText
        $text | Should -Match '(?m)^1 active startup app$'
        $text | Should -Match '(?m)^1 important update pending - Open Windows Update$'
        $text | Should -Not -Match '1 active startup apps|1 important updates'
    }

    It 'No longer defines the removed repair functions' {
        $names = @((Get-FileAst $script:OptimizeScript).FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { [string]$_.Name })
        foreach ($name in @('Repair-FontCache', 'Repair-IconCache', 'Repair-SearchIndex', 'Repair-StoreCache', 'Optimize-Network', 'Clear-DnsCache', 'Reset-Winsock')) {
            $names | Should -Not -Contain $name
        }
    }
}

Describe 'sw optimize steps with the real actions' {
    BeforeEach { Initialize-Optimize -RealActions }
    AfterEach { Stop-Optimize }

    It 'Never resets Winsock, flushes DNS or ARP, or rebuilds search, icon, font or Store caches when elevated' {
        Mock netsh { $global:LASTEXITCODE = 0 }
        Mock Clear-DnsClientCache { }
        Mock Get-Service { throw 'Get-Service must not run' }
        Mock Stop-Service { }
        Mock Start-Service { }
        Mock Stop-Process { }
        Mock Remove-Item { }

        $code = Invoke-Run
        $code | Should -Be 0

        Should -Invoke netsh -Times 0 -Exactly
        Should -Invoke Clear-DnsClientCache -Times 0 -Exactly
        Should -Invoke Get-Service -Times 0 -Exactly
        Should -Invoke Stop-Service -Times 0 -Exactly
        Should -Invoke Start-Service -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Stop-Process -Times 0 -Exactly
        Should -Invoke Remove-Item -Times 0 -Exactly
        @(Get-ForbiddenHits (Get-AllText)) | Should -Be @()

        # The bounded step that remains still runs, and leaves exactly one operations.log row.
        Should -Invoke Optimize-Volume -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'C' }
        $script:Ops.Count | Should -Be 1
        $script:Ops[0].Action | Should -BeExactly 'OPTIMIZED'
        $script:Ops[0].Path | Should -BeExactly 'C:'
        $script:Ops[0].Detail | Should -BeExactly 'Optimize-Volume default action'
    }
}

Describe 'Startup registration counts are not failures' {
    BeforeEach { Initialize-Optimize }
    AfterEach { Stop-Optimize }

    It 'Does not infer a problem from <Count> registrations' -TestCases @(@{ Count = 6 }, @{ Count = 11 }) {
        param($Count)
        $entries = @()
        foreach ($index in 1..$Count) { $entries += New-StartEntry ('app' + $index) }
        $script:Health.Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = $Count; Registered = $Count; Entries = $entries; Missing = @() }
        $null = Invoke-Run
        $text = Get-AllText
        $text | Should -Match "$Count active startup apps"
        $text | Should -Not -Match '(?i)high|moderate|Consider disabling'
        Get-ProblemCount | Should -Be 0
    }
}

Describe 'System image and file checks' {
    BeforeEach { Initialize-Optimize }
    AfterEach { Stop-Optimize }

    It "Reads the image verdict as '<State>' and only repairs after a yes" -ForEach @(
        @{ State = 'Healthy'; Line = 'No corruption recorded in the system image'; Issues = 0; Asked = 0 }
        @{ State = 'Repairable'; Line = 'System image can be repaired'; Issues = 1; Asked = 1 }
        @{ State = 'NonRepairable'; Line = 'System image cannot be repaired by Windows'; Issues = 1; Asked = 0 }
    ) {
        $script:ImageSeq = @($State)
        $null = Invoke-Run
        (Get-AllText) | Should -Match ([regex]::Escape($Line))
        Get-ProblemCount | Should -Be $Issues
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
        @($script:ActionModes | Where-Object { $_ -like 'image:*' }).Count | Should -Be 0
        @($script:Questions | Where-Object { $_ -match 'Repair the system image' }).Count | Should -Be $Asked
        if ($State -eq 'Repairable') { @($script:Questions)[0] | Should -Match '30 minutes' }
    }

    It 'Says it could not check when DISM fails, without counting an issue' {
        $script:ImageSeq = @($null)
        $null = Invoke-Run
        (Get-AllText) | Should -Match 'Could not check the system image'
        @(Get-FrameLines) | Should -Contain 'System image: could not be checked'
        Get-ProblemCount | Should -Be 0
    }

    It 'Does not check the image without administrator rights, and only checks it in a dry run' {
        $script:AdminValue = $false
        $null = Invoke-Run
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        $script:AdminValue = $true
        $script:ImageSeq = @('Repairable')
        $null = Invoke-Run -DryRun $true
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
        @($script:ActionModes | Where-Object { $_ -like 'image:*' }).Count | Should -Be 0
    }

    It 'Decodes sfc output, which is UTF-16 without a byte order mark' {
        $text = 'Windows Resource Protection did not find any integrity violations.'
        ConvertFrom-SwSfcBytes -Bytes ([System.Text.Encoding]::Unicode.GetBytes($text)) | Should -BeExactly $text
        ConvertFrom-SwSfcBytes -Bytes ([byte[]]@()) | Should -BeExactly ''
        ConvertFrom-SwSfcBytes -Bytes $null | Should -BeExactly ''
    }
}

Describe 'System File Checker results' {
    BeforeEach { Initialize-Optimize -RealActions }
    AfterEach { Stop-Optimize }

    It "Reports '<Expect>' for sfc output '<SfcOutput>'" -ForEach @(
        @{ SfcOutput = 'Windows Resource Protection did not find any integrity violations.'; Expect = 'System File Checker found no integrity violations'; Action = 'OPTIMIZED'; Detail = 'sfc /scannow exit code 0: no integrity violations' }
        @{ SfcOutput = 'Windows Resource Protection found corrupt files and successfully repaired them.'; Expect = 'System File Checker found corrupt files and repaired them'; Action = 'OPTIMIZED'; Detail = 'sfc /scannow exit code 0: repaired corrupt files' }
        @{ SfcOutput = 'Der Windows-Ressourcenschutz hat keine Integritaetsverletzungen gefunden.'; Expect = 'The result of System File Checker was not recognized'; Action = 'UNVERIFIED'; Detail = 'sfc /scannow exit code 0: result not recognized, see CBS.log' }
    ) {
        $script:Answers = @{ repair = 'n'; sfc = 'y' }
        $script:SfcText = $SfcOutput
        $null = Invoke-Run
        (Get-AllText) | Should -Match ([regex]::Escape($Expect))
        $rows = @($script:Ops | Where-Object { $_.Path -eq 'System files' })
        $rows.Count | Should -Be 1
        $rows[0].Action | Should -BeExactly $Action
        $rows[0].Detail | Should -BeExactly $Detail
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -eq 'C:\Windows\System32\sfc.exe' -and @($ArgumentList) -contains '/scannow' }
    }
}

Describe 'Review regressions: health summary' {
    BeforeEach { Initialize-Optimize }
    AfterEach { Stop-Optimize }

    It 'Does not turn an unknown DISM result into a healthy summary' -ForEach @('failure', 'unknown') {
        if ($_ -eq 'failure') { Mock Get-SwImageHealth { throw 'unavailable' } }
        else { $script:ImageSeq = @('Unknown') }
        $null = Invoke-Run
        Get-ProblemCount | Should -Be 0
        $summary = (Get-FrameLines) -join "`n"
        $summary | Should -Not -Match 'no corruption recorded|System image is healthy'
    }
}

Describe 'SFC scratch ownership and outcome' {
    BeforeEach {
        Initialize-Optimize -RealActions
        $script:Answers = @{ repair = 'n'; sfc = 'y' }
        $script:Scratch = Join-Path $script:Work 'temp'
        [void][System.IO.Directory]::CreateDirectory($script:Scratch)
        Set-Env 'TEMP' $script:Scratch
        Set-Env 'TMP' $script:Scratch
        Set-Env 'TMPDIR' $script:Scratch
        $script:SfcFile = $null
    }
    AfterEach { Stop-Optimize }

    It 'Preserves an existing fixed-name file and removes its own scratch after <Mode>' -ForEach @(
        @{ Mode = 'success' }, @{ Mode = 'start failure' }, @{ Mode = 'read failure' }
    ) {
        $script:SfcMode = $Mode
        $existing = Join-Path $script:Scratch 'sfc_output.txt'
        [System.IO.File]::WriteAllText($existing, 'unrelated')
        Mock Start-Process {
            $script:SfcFile = $RedirectStandardOutput
            [System.IO.File]::Exists($RedirectStandardOutput) | Should -BeTrue
            if ($script:SfcMode -eq 'start failure') { throw 'fixture startup failure' }
            [System.IO.File]::WriteAllBytes($RedirectStandardOutput, [System.Text.Encoding]::Unicode.GetBytes('did not find any integrity violations'))
            [pscustomobject]@{ ExitCode = 0 }
        }
        if ($Mode -eq 'read failure') { Mock ConvertFrom-SwSfcBytes { throw 'fixture read failure' } }
        $null = Invoke-Run
        [System.IO.File]::ReadAllText($existing) | Should -BeExactly 'unrelated'
        $script:SfcFile | Should -Not -BeNullOrEmpty
        $script:SfcFile | Should -Not -Be $existing
        [System.IO.File]::Exists($script:SfcFile) | Should -BeFalse
    }

    It 'Does not claim a successful repair from stdout when SFC exits nonzero' {
        $script:SfcText = 'found corrupt files and successfully repaired'
        $script:SfcExit = 5
        $code = Invoke-Run
        $code | Should -Be 1
        $text = Get-AllText
        $text | Should -Match 'System File Checker ended with exit code 5'
        $text | Should -Not -Match 'repaired them'
        @(Get-FrameLines) | Should -Contain 'System files: failed with exit code 5'
        $rows = @($script:Ops | Where-Object { $_.Path -eq 'System files' })
        $rows.Count | Should -Be 1
        $rows[0].Action | Should -BeExactly 'FAILED'
        $rows[0].Detail | Should -BeExactly 'sfc /scannow exit code 5'
    }
}

Describe 'Bounded local Windows Update inspection' {
    BeforeAll {
        # Job cmdlets coerce their typed Job[] argument before Pester's mock runs.
        # Untyped stand-ins keep these tests on disposable data, with no worker launch.
        function script:Start-Job { param($ScriptBlock) throw 'Start-Job must be mocked' }
        function script:Wait-Job { param($Job, $Timeout) throw 'Wait-Job must be mocked' }
        function script:Receive-Job { param($Job, $ErrorAction) throw 'Receive-Job must be mocked' }
        function script:Stop-Job { param($Job, $ErrorAction) throw 'Stop-Job must be mocked' }
        function script:Remove-Job { param($Job, [switch]$Force, $ErrorAction) throw 'Remove-Job must be mocked' }
    }
    BeforeEach { Initialize-Optimize }
    AfterEach { Stop-Optimize }

    It 'Keeps a query that did not finish unknown and reports no problem' {
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $false; Reason = 'time limit'; Total = $null; Important = $null }
        $null = Invoke-Run
        $text = Get-AllText
        $text | Should -Match 'Pending updates could not be read'
        $text | Should -Not -Match 'up to date|No pending updates'
        Get-ProblemCount | Should -Be 0
    }

    It 'Reports <Expected> only after a complete result' -ForEach @(
        @{ Total = 0; Important = 0; Expected = 'No pending updates in the local catalog'; Issues = 0 }
        @{ Total = 1; Important = 0; Expected = '1 optional update pending'; Issues = 0 }
        @{ Total = 2; Important = 1; Expected = '1 important update pending - Open Windows Update'; Issues = 1 }
        @{ Total = 3; Important = 2; Expected = '2 important updates pending - Open Windows Update'; Issues = 1 }
    ) {
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = $Total; Important = $Important }
        $null = Invoke-Run
        (Get-AllText) | Should -Match ([regex]::Escape($Expected))
        Get-ProblemCount | Should -Be $Issues
    }

    It 'Queries the local catalog and counts a single important result' {
        $script:UpdateJob = [pscustomobject]@{ State = 'Completed'; ChildJobs = @() }
        $script:UpdateSearcher = [pscustomobject]@{ Online = $true; Criteria = $null }
        $script:UpdateSearcher | Add-Member ScriptMethod Search {
            param($criteria)
            $this.Criteria = $criteria
            [pscustomobject]@{ Updates = @([pscustomobject]@{ MsrcSeverity = 'Important' }) }
        }
        $script:UpdateSession = [pscustomobject]@{}
        $script:UpdateSession | Add-Member ScriptMethod CreateUpdateSearcher { $script:UpdateSearcher }
        Mock Start-Job {
            # The job body runs here, with a stand-in for the COM object of the update service.
            function New-Object { param($ComObject) if ($ComObject -ne 'Microsoft.Update.Session') { throw 'unexpected object' }; $script:UpdateSession }
            $script:UpdateResult = . ([scriptblock]::Create([string]$ScriptBlock))
            $script:UpdateJob
        }
        Mock Wait-Job { $script:UpdateJob }
        Mock Receive-Job { $script:UpdateResult }
        Mock Stop-Job { }
        Mock Remove-Job { }
        $info = Get-SwPendingUpdates
        $script:UpdateSearcher.Online | Should -BeFalse
        $script:UpdateSearcher.Criteria | Should -BeExactly 'IsInstalled=0 and IsHidden=0'
        $info.Measured | Should -BeTrue
        $info.Total | Should -Be 1
        $info.Important | Should -Be 1
        Should -Invoke Wait-Job -Times 1 -Exactly -ParameterFilter { $Timeout -eq 10 }
        Should -Invoke Remove-Job -Times 1 -Exactly
    }
}
