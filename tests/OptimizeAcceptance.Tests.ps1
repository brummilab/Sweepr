# Sweepr - acceptance tests of sw optimize and of the read-only side of sw check, written from the behavior the
# commands promise, with the weight on safety: a dry run starts nothing, without administrator rights nothing is
# started, without a console only an SSD is optimized, the computer is never restarted, a disk that is not healthy
# or not read is never optimized, battery power stops the optimization, no registry or startup entry is written,
# and sw check only reads.
#
# Seams used with Mock: Get-SwHealth, Get-SwHealthNow, Test-SwAdmin, Get-SwSystemDrive, Test-SwInteractiveOutput,
# Test-SwOutputRedirected, Get-SwPowerState (or below it Get-SwSystemPowerStatus and Invoke-SwCimQuery),
# Get-SwVolumeHealth, Get-SwImageHealth, Get-SwPlatformInfo, Set-SwDryRunMode, the three actions or the Windows
# cmdlets below them (Optimize-Volume, Repair-WindowsImage, Start-Process), Read-Host, Clear-SwOptimizeInputBuffer,
# Write-SwOperation, Show-SwResultFrame, the section, spinner and writer functions. Nothing real is queried,
# changed or asked.
#
# Platform notes:
#   - A test marked [W] needs real Windows; on another host it fails, and the gate lists it as known.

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

Describe 'sw optimize acceptance: dry run' {
    BeforeEach { Initialize-Optimize -RealActions }
    AfterEach { Stop-Optimize }

    It 'A dry run starts no action, asks nothing, logs nothing and never switches the dry-run state off' {
        $script:ImageSeq = @('Repairable')
        $script:Answers = @{ repair = 'y'; sfc = 'y' }
        $code = Invoke-Run -DryRun $true
        $code | Should -Be 0
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Repair-WindowsImage -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        @($script:Modes | Where-Object { -not $_ }).Count | Should -Be 0
        Get-FrameHeading | Should -BeExactly 'Dry run complete - no changes made'
        @(Get-FrameLines) | Should -Contain 'Would optimize: C:'
        @(Get-FrameLines) | Should -Contain 'System files: would be offered'
    }

    It 'SWEEPR_DRY_RUN=1 turns sw optimize into a dry run that starts nothing' {
        Set-Env 'SWEEPR_DRY_RUN' '1'
        $out = @(Invoke-SwOptimizeMain -DryRun $false -DebugMode $false -ShowHelp $false)
        $out | Should -Be @(0)
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Repair-WindowsImage -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Get-FrameHeading | Should -BeExactly 'Dry run complete - no changes made'
    }

    It 'The three actions refuse to start while the dry-run state is on or unknown: <Label>' -ForEach @(
        @{ Label = 'on'; Mode = $true }, @{ Label = 'unknown'; Mode = $null }
    ) {
        $script:SweeprDryRunMode = $Mode
        { Invoke-SwVolumeOptimize -DriveLetter 'C' } | Should -Throw '*dry run: not started*'
        { Invoke-SwImageRepair } | Should -Throw '*dry run: not started*'
        { Invoke-SwSystemFileCheck } | Should -Throw '*dry run: not started*'
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Repair-WindowsImage -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'Help is shown without any query, question or action' {
        $out = @(Invoke-SwOptimizeMain -DryRun $false -DebugMode $false -ShowHelp $true)
        $out | Should -Be @(0)
        Should -Invoke Get-SwHealth -Times 0 -Exactly
        Should -Invoke Test-SwAdmin -Times 0 -Exactly
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
    }
}

Describe 'sw optimize acceptance: administrator rights and console' {
    BeforeEach { Initialize-Optimize -RealActions }
    AfterEach { Stop-Optimize }

    It 'Without administrator rights nothing is started or asked and the power, volume and image are not queried' {
        $script:AdminValue = $false
        $script:ImageSeq = @('Repairable')
        $script:Answers = @{ repair = 'y'; sfc = 'y' }
        $code = Invoke-Run
        $code | Should -Be 0
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Repair-WindowsImage -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        @(Get-FrameLines) | Should -Contain 'Skipped (admin): drive optimization, system image, system files'
    }

    It 'Without an interactive console only an SSD is optimized: <Label>' -ForEach @(
        @{ Label = 'SSD'; Media = 'SSD'; Writes = 1 }
        @{ Label = 'HDD'; Media = 'HDD'; Writes = 0 }
        @{ Label = 'Unspecified'; Media = 'Unspecified'; Writes = 0 }
        @{ Label = 'no media type'; Media = $null; Writes = 0 }
    ) {
        $script:Interactive = $false
        Set-SystemDisk @{ MediaType = $Media }
        $null = Invoke-Run
        Should -Invoke Optimize-Volume -Times $Writes -Exactly
        if ($Writes -eq 0) { @(Get-FrameLines) | Should -Contain 'Not optimized: C: (needs an interactive console)' }
        else { @(Get-FrameLines) | Should -Contain 'Optimized: C:' }
    }

    It 'Without an interactive console nothing is asked and neither the repair nor System File Checker runs' {
        $script:Interactive = $false
        $script:ImageSeq = @('Repairable')
        $script:Answers = @{ repair = 'y'; sfc = 'y' }
        $null = Invoke-Run
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Repair-WindowsImage -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        @(Get-FrameLines) | Should -Contain 'System files: not offered'
    }

    It 'Only y or Y is a yes: <Answer>' -ForEach @(
        @{ Answer = 'y'; Repairs = 1 }, @{ Answer = 'Y'; Repairs = 1 }, @{ Answer = 'yes'; Repairs = 0 }, @{ Answer = ''; Repairs = 0 }, @{ Answer = 'j'; Repairs = 0 }
    ) {
        $script:ImageSeq = @('Repairable', 'Healthy')
        $script:Answers = @{ repair = $Answer; sfc = 'n' }
        $null = Invoke-Run
        Should -Invoke Repair-WindowsImage -Times $Repairs -Exactly -ParameterFilter { $RestoreHealth }
    }
}

Describe 'sw optimize acceptance: disk, volume and power' {
    BeforeEach { Initialize-Optimize -RealActions }
    AfterEach { Stop-Optimize }

    It 'A healthy system disk on mains power is optimized once with the Windows default action and logged once' {
        $code = Invoke-Run
        $code | Should -Be 0
        Should -Invoke Optimize-Volume -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'C' }
        @($script:ActionModes | Where-Object { $_ -like 'volume:*' }) | Should -Be @('volume:False')
        @($script:Ops | Where-Object { $_.Path -eq 'C:' }).Count | Should -Be 1
        $script:Ops[0].Action | Should -BeExactly 'OPTIMIZED'
        $script:Ops[0].Detail | Should -BeExactly 'Optimize-Volume default action'
        $script:SweeprDryRunMode | Should -BeTrue -Because 'the dry-run state is on again after the action'
    }

    It 'A system disk that reports <Health> is not optimized and counts as a problem' -ForEach @(
        @{ Health = 'Warning' }, @{ Health = 'Unhealthy' }
    ) {
        Set-SystemDisk @{ Health = $Health }
        $null = Invoke-Run
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        @(Get-FrameLines) | Should -Contain ('Not optimized: C: (disk reports ' + $Health + ')')
        Get-ProblemCount | Should -Be 1
        (Get-FrameLines) -join "`n" | Should -Match ('Disk System SSD reports ' + $Health)
    }

    It 'A system disk whose health was not read is not optimized: <Label>' -ForEach @(
        @{ Label = 'NotRead'; Health = 'NotRead' }, @{ Label = 'Unknown'; Health = 'Unknown' }, @{ Label = 'no value'; Health = $null }
    ) {
        Set-SystemDisk @{ Health = $Health }
        $null = Invoke-Run
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        @(Get-FrameLines) | Should -Contain 'Not optimized: C: (disk health could not be read)'
    }

    It 'A volume that is not healthy keeps the system drive: <Volume>' -ForEach @(
        @{ Volume = 'ScanNeeded'; Text = 'volume needs repair (ScanNeeded)' }, @{ Volume = 'NotRead'; Text = 'volume could not be read' }
    ) {
        $script:VolumeHealth = $Volume
        $null = Invoke-Run
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        @(Get-FrameLines) | Should -Contain ('Not optimized: C: (' + $Text + ')')
    }

    It 'On battery or unknown power the system drive is not optimized: <Power>' -ForEach @(
        @{ Power = 'battery' }, @{ Power = 'unknown' }
    ) {
        $script:Power = $Power
        $null = Invoke-Run
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
        @(Get-FrameLines) | Should -Contain 'Not optimized: C: (no external power confirmed)'
    }

    It 'Only the system drive is optimized; other drives only show their date' {
        $script:Health.Disks.Drives = @(
            (New-Drive -Drive 'C:' -IsSystem $true -DiskName 'System SSD')
            (New-Drive -Drive 'D:' -State 'known' -Last ([datetime]'2026-11-20T08:00:00'))
            (New-Drive -Drive 'E:' -External $true)
            (New-Drive -Drive 'F:')
        )
        $null = Invoke-Run
        Should -Invoke Optimize-Volume -Times 1 -Exactly
        Should -Invoke Optimize-Volume -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'C' }
        Should -Invoke Get-SwVolumeHealth -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'C' }
        $text = Get-AllText
        $text | Should -Match '(?m)^D: last optimized 2026-11-20$'
        $text | Should -Match '(?m)^F: last optimization unknown$'
        $text | Should -Not -Match '(?m)^E: last optimi'
    }
}

Describe 'sw optimize acceptance: the power state' {
    BeforeEach {
        $script:PowerLine = 'Online'
        $script:NoBattery = $false
        $script:Batteries = @()
        $script:BatteryStatus = @()
        Mock Get-SwSystemPowerStatus { [pscustomobject]@{ PowerLineStatus = $script:PowerLine; NoSystemBattery = $script:NoBattery } }
        Mock Invoke-SwCimQuery {
            if ($ClassName -eq 'Win32_Battery') { return @($script:Batteries) }
            if ($ClassName -eq 'BatteryStatus') { return @($script:BatteryStatus) }
            @()
        }
    }

    It 'Is external only when the batteries and the power line agree: <Label>' -ForEach @(
        @{ Label = 'laptop on mains, line online'; Battery = $true; Online = $true; Drain = $false; Line = 'Online'; State = 'external' }
        @{ Label = 'laptop on mains, line offline'; Battery = $true; Online = $true; Drain = $false; Line = 'Offline'; State = 'battery' }
        @{ Label = 'laptop on mains, line unknown'; Battery = $true; Online = $true; Drain = $false; Line = 'Unknown'; State = 'unknown' }
        @{ Label = 'laptop discharging, line online'; Battery = $true; Online = $false; Drain = $true; Line = 'Online'; State = 'battery' }
        @{ Label = 'desktop, line online'; Battery = $false; Online = $null; Drain = $null; Line = 'Online'; State = 'external' }
        @{ Label = 'desktop, line unknown'; Battery = $false; Online = $null; Drain = $null; Line = 'Unknown'; State = 'unknown' }
    ) {
        $script:PowerLine = $Line
        $script:NoBattery = (-not $Battery)
        if ($Battery) {
            $script:Batteries = @([pscustomobject]@{ DeviceID = 'pack' })
            $script:BatteryStatus = @([pscustomobject]@{ Active = $true; PowerOnline = $Online; Discharging = $Drain })
        }
        (Get-SwPowerState).State | Should -BeExactly $State
    }
}

Describe 'sw optimize acceptance: no restart and no lasting change outside the three actions' {
    BeforeEach {
        Initialize-Optimize -RealActions
        foreach ($name in @('Restart-Computer', 'Stop-Computer', 'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'New-Item', 'Remove-Item',
                'Set-Service', 'Stop-Service', 'Restart-Service', 'Register-ScheduledTask', 'Set-Content', 'Add-Content')) {
            if (Get-Command $name -ErrorAction SilentlyContinue) { Mock $name { } }
        }
    }
    AfterEach { Stop-Optimize }

    It 'Never restarts the computer, also when the repair asks for a restart, and repairs only with -NoRestart' {
        $script:ImageSeq = @('Repairable')
        $script:Answers = @{ repair = 'y'; sfc = 'y' }
        $script:RepairRestart = $true
        $code = Invoke-Run
        $code | Should -Be 0
        if (Get-Command Restart-Computer -ErrorAction SilentlyContinue) { Should -Invoke Restart-Computer -Times 0 -Exactly }
        if (Get-Command Stop-Computer -ErrorAction SilentlyContinue) { Should -Invoke Stop-Computer -Times 0 -Exactly }
        Should -Invoke Repair-WindowsImage -Times 1 -Exactly -ParameterFilter { $Online -and $RestoreHealth -and $NoRestart }
        Should -Invoke Repair-WindowsImage -Times 0 -Exactly -ParameterFilter { $RestoreHealth -and -not $NoRestart }
        Should -Invoke Start-Process -Times 0 -Exactly -Because 'System File Checker waits for the restart'
        (Get-AllText) | Should -Match 'restart Windows to finish the repair'
    }

    It 'Writes no registry key, startup entry, service or scheduled task in a full real run with every yes' {
        $script:ImageSeq = @('Repairable', 'Healthy')
        $script:Answers = @{ repair = 'y'; sfc = 'y' }
        $script:Health.Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = 2; Registered = 2; Entries = @((New-StartEntry 'NotesSync'), (New-StartEntry 'ChatApp')); Missing = @() }
        $null = Invoke-Run
        foreach ($name in @('Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'New-Item', 'Remove-Item', 'Set-Service', 'Stop-Service',
                'Restart-Service', 'Register-ScheduledTask', 'Set-Content', 'Add-Content')) {
            if (Get-Command $name -ErrorAction SilentlyContinue) { Should -Invoke $name -Times 0 -Exactly }
        }
        @($script:Ops | ForEach-Object { $_.Path }) | Should -Be @('C:', 'System image', 'System files')
    }

    It 'Opens registry keys read only and has no command that writes the registry, a service or the startup list' {
        foreach ($file in @($script:OptimizeScript, $script:HealthScript)) {
            $ast = Get-FileAst $file
            $members = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))
            foreach ($member in @($members | Where-Object { [string]$_.Member.Value -eq 'OpenSubKey' })) {
                @($member.Arguments).Count | Should -Be 1 -Because ('a key is opened without write access in ' + $file)
            }
            @($members | Where-Object { @('CreateSubKey', 'SetValue', 'DeleteValue', 'DeleteSubKey', 'DeleteSubKeyTree') -contains [string]$_.Member.Value }).Count | Should -Be 0
            $writers = @('Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Set-Service', 'Stop-Service', 'Restart-Service', 'Register-ScheduledTask',
                'Restart-Computer', 'Stop-Computer', 'shutdown', 'shutdown.exe', 'reg', 'reg.exe', 'schtasks', 'schtasks.exe')
            @(Get-CommandsNamed $ast $writers).Count | Should -Be 0 -Because $file
        }
    }

    It 'Leaves no removed step in the help, on the console, in the summary or in the log' {
        $script:ImageSeq = @('Repairable', 'Healthy')
        $script:Answers = @{ repair = 'y'; sfc = 'y' }
        $null = Invoke-Run
        $null = Show-SwOptimizeHelp
        $all = (Get-AllText) + "`n" + ((@($script:Ops) | ForEach-Object { $_.Action + ' ' + $_.Path + ' ' + $_.Detail }) -join "`n")
        @(Get-ForbiddenHits $all) | Should -Be @()
    }

    It 'The help names the options, administrator rights, the console rule and the SSD' {
        $null = Show-SwOptimizeHelp
        $help = (@($script:Said) -join "`n")
        foreach ($part in @('sw optimize', '--dry-run', '--debug', '--help', 'administrator', 'interactive console', 'SSD')) {
            $help.Contains($part) | Should -BeTrue -Because "the help names $part"
        }
        $help | Should -Not -Match '\bDNS\b|\bARP\b|Winsock'
    }
}

Describe 'sw check acceptance: read only' {
    It 'Get-SwHealth asks neither the image check nor the power or volume state and changes nothing' {
        Mock Get-SwDiskInfo { [pscustomobject]@{ Measured = $true; Reason = $null; Drives = @(); PhysicalDisks = [pscustomobject]@{ Measured = $true; Reason = $null; Items = @() } } }
        Mock Get-SwMemoryInfo { [pscustomobject]@{ Measured = $true; Reason = $null } }
        Mock Get-SwUptimeInfo { [pscustomobject]@{ Measured = $true; Reason = $null } }
        Mock Get-SwUpdateInfo { [pscustomobject]@{ Measured = $true; Reason = $null } }
        Mock Get-SwPendingUpdates { [pscustomobject]@{ Measured = $true; Reason = $null; Total = 0; Important = 0 } }
        Mock Get-SwStartupInfo { [pscustomobject]@{ Measured = $true; Reason = $null; Count = 0 } }
        Mock Get-SwRebootInfo { [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $false } }
        Mock Test-SwAdmin { $true }
        Mock Get-SwImageHealth { throw 'must not run' }
        Mock Get-SwPowerState { throw 'must not run' }
        Mock Get-SwVolumeHealth { throw 'must not run' }
        Mock Optimize-Volume { }
        Mock Repair-WindowsImage { }
        Mock Start-Process { }
        $health = Get-SwHealth -Now $script:Now
        @($health.NotMeasured).Count | Should -Be 0
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
        Should -Invoke Optimize-Volume -Times 0 -Exactly
        Should -Invoke Repair-WindowsImage -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'sw check reads the system state only with Get-SwHealth -Now (Get-Date) and calls no action of sw optimize' {
        $ast = Get-FileAst $script:CheckScript
        $calls = @(Get-CommandsNamed $ast @('Get-SwHealth'))
        $calls.Count | Should -Be 1
        $calls[0].Extent.Text | Should -Match '^Get-SwHealth\s+-Now\s+\(Get-Date\)$'
        $forbidden = @('Get-SwImageHealth', 'Get-SwPowerState', 'Get-SwVolumeHealth', 'Invoke-SwVolumeOptimize', 'Invoke-SwImageRepair', 'Invoke-SwSystemFileCheck',
            'Optimize-Volume', 'Repair-WindowsImage', 'Start-SwOptimizeRun', 'Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Restart-Computer')
        @(Get-CommandsNamed $ast $forbidden).Count | Should -Be 0
    }
}

Describe 'sw optimize acceptance on real Windows' {
    It '[W] Optimize-Volume and Repair-WindowsImage accept the parameters the actions pass' {
        if (-not $script:OnWindows) { throw 'this test needs real Windows' }
        $volume = Get-Command -Name Optimize-Volume -CommandType Cmdlet, Function -Module Storage -ErrorAction Stop
        $volume.Parameters.ContainsKey('DriveLetter') | Should -BeTrue
        $image = Get-Command -Name Repair-WindowsImage -CommandType Cmdlet -ErrorAction Stop
        foreach ($name in @('Online', 'CheckHealth', 'RestoreHealth', 'NoRestart')) { $image.Parameters.ContainsKey($name) | Should -BeTrue -Because $name }
    }

    It '[W] Get-SwHealth reads the real machine without administrator questions and changes nothing' {
        if (-not $script:OnWindows) { throw 'this test needs real Windows' }
        Mock Get-SwImageHealth { throw 'must not run' }
        Mock Get-SwPowerState { throw 'must not run' }
        foreach ($name in @('Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Start-Process', 'Restart-Computer')) { Mock $name { throw "$name must not run" } }
        $health = Get-SwHealth
        foreach ($part in @('Disks', 'Memory', 'Uptime', 'Updates', 'PendingUpdates', 'Startup', 'Reboot')) { $health.PSObject.Properties.Name | Should -Contain $part }
        $health.Memory.Measured | Should -BeTrue
        $health.Disks.Measured | Should -BeTrue
        @($health.Disks.Drives | Where-Object { $_.IsSystem }).Count | Should -Be 1
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
    }
}
