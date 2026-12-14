# Sweepr - tests for the frame of a run of the optimize command: the head (clear screen, title, preview and administrator
# lines), the status line, the order of the seven sections, reading the data once with one source for each value, the
# administrator check, and the cleaning of text from data (OP-6, OP-7, OP-8, OP-11, OP-12, OP-13).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeDrives, SwOptimizeReport, SwOptimizeImage, SwOptimizeSfc, SwOptimizeActions, SwOptimizeSummary,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: every seam of the command (Get-SwHealth with prepared data, Test-SwAdmin, Get-SwSystemDrive,
# Test-SwInteractiveOutput, Test-SwOutputRedirected, Get-SwPowerState, Get-SwVolumeHealth, Get-SwImageHealth, Get-SwPlatformInfo,
# Set-SwDryRunMode, the three actions, Read-SwOptimizeAnswer, Write-SwOperation, Show-SwResultFrame, the section and spinner
# functions, Clear-Host) and the writers of the log module (spies). Nothing real is queried, changed or asked.
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:Titles = @('Disk health', 'Drive optimization', 'Windows Update', 'Restart', 'Startup apps', 'System image', 'System files')
    $script:NotAdmin = @(
        @{ Label = 'false'; Value = $false; Throws = $false }
        @{ Label = 'an exception'; Value = $null; Throws = $true }
        @{ Label = 'the number 1'; Value = 1; Throws = $false }
        @{ Label = 'the text True'; Value = 'True'; Throws = $false }
        @{ Label = 'nothing'; Value = $null; Throws = $false }
    )
    $script:DirtyChars = @(
        @{ Label = 'tab'; Code = 9 }
        @{ Label = 'line feed'; Code = 10 }
        @{ Label = 'carriage return'; Code = 13 }
        @{ Label = 'vertical tab'; Code = 11 }
        @{ Label = 'escape'; Code = 27 }
        @{ Label = 'delete'; Code = 127 }
        @{ Label = 'next line U+0085'; Code = 0x85 }
        @{ Label = 'left-to-right embedding U+202A'; Code = 0x202A }
        @{ Label = 'right-to-left override U+202E'; Code = 0x202E }
        @{ Label = 'left-to-right isolate U+2066'; Code = 0x2066 }
        @{ Label = 'pop directional isolate U+2069'; Code = 0x2069 }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:CoreDir = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'core')
    $script:BinDir = [System.IO.Path]::Combine($script:RepoRoot, 'bin')
    $script:OptimizeScript = [System.IO.Path]::Combine($script:BinDir, 'optimize.ps1')
    $script:HealthScript = [System.IO.Path]::Combine($script:CoreDir, 'health.ps1')
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:IsDesktop = $PSVersionTable['PSEdition'] -eq 'Desktop'
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:WorkCounter = 0
    $script:Links = [System.Collections.Generic.List[string]]::new()
    $script:Pwsh = (Get-Process -Id $PID).Path

    # ---- environment and script variables ---------------------------------------------------------

    function script:Save-Env([string[]]$Names) {
        $saved = @{}
        foreach ($name in $Names) { $saved[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        $saved
    }
    function script:Restore-Env([hashtable]$Saved) {
        foreach ($name in @($Saved.Keys)) {
            $value = $Saved[$name]
            if ($null -eq $value) { $value = [NullString]::Value }
            [System.Environment]::SetEnvironmentVariable($name, $value)
        }
    }
    # An empty value removes the variable (an empty value would stay set on newer .NET versions).
    function script:Set-Env([string]$Name, [AllowNull()][AllowEmptyString()][string]$Value) {
        if ([string]::IsNullOrEmpty($Value)) { [System.Environment]::SetEnvironmentVariable($Name, [NullString]::Value) }
        else { [System.Environment]::SetEnvironmentVariable($Name, $Value) }
    }

    $script:EnvNames = @('SWEEPR_DRY_RUN', 'SWEEPR_NO_OPLOG', 'SWEEPR_DEBUG', 'SWEEPR_DATA_DIR', '_SWEEPR_OPLOG_RUN_COMMAND',
        '_SWEEPR_OPLOG_RUN_ID', 'USERPROFILE', 'HOME', 'XDG_CONFIG_HOME', 'LOCALAPPDATA', 'APPDATA', 'TEMP', 'TMP', 'TMPDIR', 'TERM')
    $script:StateNames = @('Config', 'SweeprDryRunMode', 'SweeprOperationsLogFile', 'SweeprOperationsLogStarted', 'CurrentSection',
        'SectionCollector', 'SpinnerDisabled', 'SwHealthCimTimeoutSeconds', 'SwHealthTotalTimeoutSeconds')
    function script:Save-State {
        $state = @{}
        foreach ($name in $script:StateNames) {
            $variable = Get-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue
            if ($null -eq $variable) { $state[$name] = @{ Exists = $false; Value = $null }; continue }
            $value = $variable.Value
            if ($value -is [hashtable]) { $value = $value.Clone() }
            elseif ($value -is [array]) { $value = @($value) }
            $state[$name] = @{ Exists = $true; Value = $value }
        }
        $state
    }
    function script:Restore-State([hashtable]$State) {
        foreach ($name in $script:StateNames) {
            $entry = $State[$name]
            if ($entry.Exists) {
                $value = $entry.Value
                if ($value -is [hashtable]) { $value = $value.Clone() }
                elseif ($value -is [array]) { $value = @($value) }
                Set-Variable -Name $name -Scope Script -Value $value
            }
            else { Remove-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue }
        }
    }

    # A test marked [W] needs real Windows; on another host it fails here, and the gate lists it as known.
    function script:Assert-Windows {
        if (-not $script:OnWindows) { throw 'this test needs real Windows' }
    }

    # ---- file system helpers ----------------------------------------------------------------------

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-Dir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:New-File([string]$Path, [int]$Bytes = 3) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        $data = New-Object byte[] $Bytes
        for ($i = 0; $i -lt $Bytes; $i++) { $data[$i] = 65 }
        [System.IO.File]::WriteAllBytes($Path, $data)
        $Path
    }
    function script:New-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8)
        $Path
    }
    function script:Exists([string]$Path) { [System.IO.File]::Exists($Path) -or [System.IO.Directory]::Exists($Path) }
    function script:New-Work {
        $script:WorkCounter++
        New-Dir (P $TestDrive ('w' + $script:WorkCounter))
    }
    function script:Get-FileText([string]$Path) { [System.IO.File]::ReadAllText($Path, $script:Utf8) }
    # The names of the entries of a folder (files and folders), sorted; empty for a folder that does not exist.
    function script:Get-Names([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        @([System.IO.Directory]::GetFileSystemEntries($Folder) | ForEach-Object { [System.IO.Path]::GetFileName($_) } | Sort-Object)
    }
    # Non-ASCII text is built from code points, so the test files stay ASCII.
    function script:S([int[]]$CodePoints) {
        $sb = New-Object System.Text.StringBuilder
        foreach ($cp in $CodePoints) { [void]$sb.Append([char]::ConvertFromUtf32($cp)) }
        $sb.ToString()
    }
    function script:Remove-Ansi([string]$Text) { [regex]::Replace($Text, "$([char]27)\[[0-9;]*[A-Za-z]", '') }
    # Control characters (tab, line feed and carriage return included, the escape character of a color sequence
    # not) and the bidirectional controls: what text from data must never carry onto the console.
    function script:Test-DirtyText([string]$Text) {
        $pattern = '[\x00-\x1A\x1C-\x1F\x7F-\x9F' + [char]0x202A + '-' + [char]0x202E + [char]0x2066 + '-' + [char]0x2069 + ']'
        [regex]::IsMatch($Text, $pattern)
    }
    function script:Test-ControlChar([string]$Text) { [regex]::IsMatch($Text, '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F]') }

    function script:New-TestLink([string]$Link, [string]$Target) {
        try {
            if ($script:OnWindows -and [System.IO.Directory]::Exists($Target)) { [void](New-Item -ItemType Junction -Path $Link -Target $Target) }
            else { [void](New-Item -ItemType SymbolicLink -Path $Link -Target $Target) }
        }
        catch { return $false }
        $script:Links.Add($Link)
        $true
    }
    # Removes only the link itself, never anything it points to.
    function script:Remove-TestLink([string]$Link) {
        try {
            if ($script:OnWindows -and [System.IO.Directory]::Exists($Link)) { [System.IO.Directory]::Delete($Link, $false) }
            else { [System.IO.File]::Delete($Link) }
        }
        catch { $null = $_ }
    }
    function script:Clear-TestLinks {
        foreach ($link in @($script:Links)) { Remove-TestLink $link }
        $script:Links.Clear()
    }

    # ---- functions, parameters, syntax trees ----------------------------------------------------------

    function script:Assert-Defined([string[]]$Names) {
        foreach ($name in $Names) {
            ($null -ne (Get-Command -Name $name -CommandType Function -ErrorAction SilentlyContinue)) | Should -BeTrue -Because "$name must be defined after loading"
        }
    }
    # Parameters of a function: name, type, mandatory flag and default text, one line each.
    function script:Get-ParamSignature([string]$Name) {
        $command = Get-Command -Name $Name -CommandType Function -ErrorAction Stop
        $common = @('Verbose', 'Debug', 'ErrorAction', 'WarningAction', 'InformationAction', 'ErrorVariable', 'WarningVariable',
            'InformationVariable', 'OutVariable', 'OutBuffer', 'PipelineVariable', 'WhatIf', 'Confirm', 'ProgressAction')
        $ast = $command.ScriptBlock.Ast
        $declared = @()
        if ($ast -is [System.Management.Automation.Language.FunctionDefinitionAst]) {
            if ($ast.Parameters) { $declared = @($ast.Parameters) }
            elseif ($ast.Body.ParamBlock) { $declared = @($ast.Body.ParamBlock.Parameters) }
        }
        elseif ($ast.ParamBlock) { $declared = @($ast.ParamBlock.Parameters) }
        $lines = @()
        foreach ($parameter in $declared) {
            $paramName = $parameter.Name.VariablePath.UserPath
            if ($paramName -in $common) { continue }
            $meta = $command.Parameters[$paramName]
            $attribute = $meta.Attributes | Where-Object { $_ -is [System.Management.Automation.ParameterAttribute] } | Select-Object -First 1
            $mandatory = $false
            if ($null -ne $attribute) { $mandatory = [bool]$attribute.Mandatory }
            $default = ''
            if ($null -ne $parameter.DefaultValue) { $default = $parameter.DefaultValue.Extent.Text }
            $lines += ('{0}|{1}|mandatory={2}|default={3}' -f $paramName, $meta.ParameterType.FullName, $mandatory, $default)
        }
        $lines
    }
    function script:Get-ParamLine([string]$Function, [string]$Parameter) {
        $all = Get-ParamSignature $Function
        $all | Where-Object { $_.StartsWith($Parameter + '|', [System.StringComparison]::Ordinal) } | Select-Object -First 1
    }
    function script:Get-FileAst([string]$Path) {
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    }
    # The name of the function a node lies in, or an empty string at the top level of the file.
    function script:Get-EnclosingFunction($Node) {
        $parent = $Node.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.FunctionDefinitionAst]) { return [string]$parent.Name }
            $parent = $parent.Parent
        }
        ''
    }
    function script:Get-Commands($Ast) {
        $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
    }
    function script:Get-CommandsNamed($Ast, [string[]]$Names) {
        @(Get-Commands $Ast | Where-Object { $name = $_.GetCommandName(); $null -ne $name -and $Names -contains $name })
    }
    function script:Get-Members($Ast) {
        @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))
    }
    # The text of the parameters a command is called with (names without the dash), in order.
    function script:Get-CommandParameters($Command) {
        @($Command.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.CommandParameterAst] } | ForEach-Object { [string]$_.ParameterName })
    }
    function script:Get-FunctionNames($Ast) {
        @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object { [string]$_.Name })
    }

    # Runs a script block with another current culture and puts the old one back.
    function script:Use-Culture([string]$Name, [scriptblock]$Block) {
        $thread = [System.Threading.Thread]::CurrentThread
        $old = $thread.CurrentCulture
        try {
            $thread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo($Name)
            & $Block
        }
        finally { $thread.CurrentCulture = $old }
    }
    # ---- data of the health module (the objects of the data functions) -------------------------------------

    $script:Now = [datetime]::new(2026, 12, 1, 10, 0, 0)

    function script:New-Drive {
        param([string]$Drive = 'C:', [string]$Health = 'Healthy', [AllowNull()]$MediaType = 'SSD', [AllowNull()]$External = $false,
            [string]$State = 'unknown', [AllowNull()]$Last = $null, [AllowNull()]$DiskName = 'Example Disk', [bool]$IsSystem = $false,
            [long]$Size = 536870912000, [long]$Free = 128849018880)
        [pscustomobject]@{
            Drive = $Drive; Label = 'Data'; FileSystem = 'NTFS'; SizeBytes = $Size; FreeBytes = $Free; FreePercent = 24.0; IsSystem = $IsSystem
            Health = $Health; DiskNumber = 0; DiskName = $DiskName; External = $External; MediaType = $MediaType; LastOptimized = $Last; OptimizedState = $State
        }
    }
    function script:New-PhysicalDisk([string]$Name, [string]$Health = 'Healthy', [string]$Media = 'SSD', [string]$DeviceId = '0') {
        [pscustomobject]@{ Name = $Name; DeviceId = $DeviceId; Health = $Health; MediaType = $Media }
    }
    function script:New-Unmeasured([string]$Reason = 'not read in this test') { [pscustomobject]@{ Measured = $false; Reason = $Reason } }
    function script:New-StartEntry([string]$Name, [string]$Source = 'HKCU Run', [bool]$Active = $true) {
        [pscustomobject]@{ Name = $Name; Command = ('C:\Example\' + $Name + '.exe'); Source = $Source; Active = $Active }
    }
    # A complete, healthy set of data; a test changes the fields it needs. $script:Now is the time of the run.
    function script:New-HealthData {
        $disks = [pscustomobject]@{
            Measured = $true; Reason = $null
            Drives = @((New-Drive -Drive 'C:' -IsSystem $true -DiskName 'System SSD' -MediaType 'SSD'))
            PhysicalDisks = [pscustomobject]@{ Measured = $true; Reason = $null; Items = @((New-PhysicalDisk 'System SSD')) }
        }
        [pscustomobject]@{
            IsAdmin = $true
            Disks = $disks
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
    function script:New-Finding([string]$Id = 'ExampleFinding', [string]$Text = 'Example finding text', [string]$Hint = 'Example hint') {
        [pscustomobject]@{ Id = $Id; Text = $Text; Hint = $Hint }
    }
    function script:Get-SystemEntry($Health) { @($Health.Disks.Drives | Where-Object { $_.Drive -eq 'C:' }) | Select-Object -First 1 }

    # ---- one case: environment, spies, and stand-ins for every seam of the command ------------------------------

    function script:Initialize-Case {
        $script:SavedState = Save-State
        $script:SavedEnv = Save-Env $script:EnvNames
        $script:Work = New-Work
        Set-Env 'SWEEPR_NO_OPLOG' '1'
        Set-Env 'SWEEPR_DRY_RUN' $null
        Set-Env 'SWEEPR_DEBUG' $null
        Set-Env '_SWEEPR_OPLOG_RUN_COMMAND' $null
        Set-Env '_SWEEPR_OPLOG_RUN_ID' $null
        $script:Config = @{ ConfigPath = (P $script:Work 'config'); CachePath = (P $script:Work 'cache') }
        $script:SweeprDryRunMode = $true
        $script:SectionCollector = $null
        $script:SpinnerDisabled = $true
        $script:CurrentSection = @{ Active = $false; Activity = $false; Name = 'Example section' }
        $script:SweeprOperationsLogFile = P $script:Work 'oplog' 'operations.log'
        $script:SweeprOperationsLogStarted = $false
        Remove-Variable -Name SwHealthCimTimeoutSeconds -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name SwHealthTotalTimeoutSeconds -Scope Script -ErrorAction SilentlyContinue
        Use-Spies
    }
    function script:Stop-Case {
        Clear-TestLinks
        Restore-Env $script:SavedEnv
        Restore-State $script:SavedState
    }

    # Everything the code says on the host through the writers of the log module, and one timeline of writes and calls.
    function script:Use-Spies {
        $script:Log = [System.Collections.Generic.List[string]]::new()
        $script:HostLines = [System.Collections.Generic.List[string]]::new()
        $script:Diag = [System.Collections.Generic.List[string]]::new()
        $script:Ops = [System.Collections.Generic.List[object]]::new()
        $script:RawText = [System.Collections.Generic.List[string]]::new()
        $script:Timeline = [System.Collections.Generic.List[string]]::new()
        Mock Write-SwInfo { $script:Log.Add('INFO|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwSuccess { $script:Log.Add('SUCCESS|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwWarning { $script:Log.Add('WARN|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwError { $script:Log.Add('ERROR|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwDryRun { $script:Log.Add('DRYRUN|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwDebug { $script:Log.Add('DEBUG|' + (Remove-Ansi ([string]$Message))) }
        Mock Write-SwDiagnosticLine { $script:Diag.Add([string]$Message); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        $script:Pending = ''
        Mock Write-Host {
            # A write without a line break goes on the same line as the next write.
            $object = ''
            if ($PesterBoundParameters.ContainsKey('Object')) { $object = (@($PesterBoundParameters['Object'] | ForEach-Object { [string]$_ }) -join ' ') }
            $script:Pending += $object
            if ($PesterBoundParameters.ContainsKey('NoNewline') -and [bool]$PesterBoundParameters['NoNewline']) { return }
            $joined = $script:Pending
            $script:Pending = ''
            $script:HostLines.Add((Remove-Ansi $joined))
            $script:RawText.Add($joined)
            $script:Timeline.Add('TEXT|' + $joined)
        }
    }

    # Everything a code path wrote, with colors removed: writer lines, diagnostic lines, host lines and result frames.
    function script:Get-AllText {
        $frames = @($script:Frames | ForEach-Object { $_.Heading; @($_.Details) })
        (@($script:Log) + @($script:Diag) + @($script:HostLines) + @($frames | ForEach-Object { Remove-Ansi ([string]$_) })) -join "`n"
    }
    function script:Get-LogLines([string]$Level) {
        @($script:Log | Where-Object { $_.StartsWith($Level + '|', [System.StringComparison]::Ordinal) } | ForEach-Object { $_.Substring($Level.Length + 1) })
    }
    function script:Get-FrameLines { @($script:Frames | ForEach-Object { @($_.Details) } | ForEach-Object { Remove-Ansi ([string]$_) } | Where-Object { $_.Length -gt 0 }) }
    function script:Get-FrameHeading { if ($script:Frames.Count -gt 0) { Remove-Ansi ([string]$script:Frames[$script:Frames.Count - 1].Heading) } else { '' } }
    function script:Get-FrameText { (@(Get-FrameHeading) + @(Get-FrameLines)) -join "`n" }
    # The text lines of one section (mocked section functions): between its Start-SwSection and Stop-SwSection.
    function script:Get-SectionLines([string]$Title) {
        $lines = [System.Collections.Generic.List[string]]::new()
        $inside = $false
        foreach ($entry in $script:Timeline) {
            if ($entry -ceq ('section:' + $Title)) { $inside = $true; continue }
            if ($inside -and $entry -ceq 'stop-section') { break }
            if ($inside -and $entry.StartsWith('TEXT|', [System.StringComparison]::Ordinal)) { $lines.Add((Remove-Ansi $entry.Substring(5))) }
        }
        $lines.ToArray()
    }
    function script:Get-SectionText([string]$Title) { (@(Get-SectionLines $Title)) -join "`n" }
    function script:Get-Count([string]$Prefix) { @($script:Timeline | Where-Object { $_.Equals($Prefix) -or $_.StartsWith($Prefix + ':', [System.StringComparison]::Ordinal) }).Count }
    function script:Get-Index([string]$Prefix, [int]$Nth = 0) {
        $found = 0
        for ($i = 0; $i -lt $script:Timeline.Count; $i++) {
            $entry = $script:Timeline[$i]
            if ($entry.Equals($Prefix) -or $entry.StartsWith($Prefix + ':', [System.StringComparison]::Ordinal)) {
                if ($found -eq $Nth) { return $i }
                $found++
            }
        }
        -1
    }
    function script:Get-Ops { @($script:Ops) }

    # Stand-ins for the seams of the command; the data they give is set in the variables below before the run.
    function script:Initialize-RunCase {
        param([switch]$RealAnswer, [switch]$RealSections, [switch]$RealLog)
        Initialize-Case
        $script:Health = New-HealthData
        $script:FixedFindings = $null
        $script:HealthThrows = $null
        $script:AdminValue = $true
        $script:AdminThrows = $false
        $script:Interactive = $true
        $script:InteractiveSeq = $null
        $script:ConsoleCalls = 0
        $script:Redirected = $false
        $script:ClearThrows = $false
        $script:SysDrive = 'C:'
        $script:Power = 'external'
        $script:VolumeHealth = 'Healthy'
        $script:ImageSeq = @(@{ State = 'Healthy'; TimedOut = $false })
        $script:ImageCalls = 0
        $script:ImageThrows = $null
        $script:SysDir = 'C:\Windows\System32'
        $script:Is64Process = $true
        $script:Is64Os = $true
        $script:OptimizeThrows = $null
        $script:RepairThrows = $null
        $script:RepairRestart = $false
        $script:SfcThrows = $null
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = 'Windows Resource Protection did not find any integrity violations.'; Reason = $null }
        $script:RepairAnswer = $false
        $script:SfcAnswer = $false
        $script:ReadHostAnswers = @{ repair = 'n'; sfc = 'n' }
        $script:ReadHostThrows = $null
        $script:FrameThrows = $null
        $script:HealthCalls = [System.Collections.Generic.List[object]]::new()
        $script:OptimizeCalls = [System.Collections.Generic.List[object]]::new()
        $script:RepairCalls = [System.Collections.Generic.List[object]]::new()
        $script:SfcCalls = [System.Collections.Generic.List[object]]::new()
        $script:VolumeCalls = [System.Collections.Generic.List[string]]::new()
        $script:Questions = [System.Collections.Generic.List[string]]::new()
        $script:Frames = [System.Collections.Generic.List[object]]::new()
        $script:Modes = [System.Collections.Generic.List[bool]]::new()
        $script:Sections = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwHealth {
            $script:Timeline.Add('health')
            $now = $null
            if ($PesterBoundParameters.ContainsKey('Now')) { $now = $PesterBoundParameters['Now'] }
            $script:HealthCalls.Add([pscustomobject]@{ Now = $now; Keys = @($PesterBoundParameters.Keys) })
            if ($null -ne $script:HealthThrows) { throw $script:HealthThrows }
            $data = $script:Health
            if ($null -eq $script:FixedFindings) { $data.Findings = @(Get-SwHealthFindings -Health $data) } else { $data.Findings = @($script:FixedFindings) }
            $data
        }
        Mock Get-SwHealthNow { $script:Timeline.Add('now'); $script:Now }
        Mock Test-SwAdmin { $script:Timeline.Add('admin'); if ($script:AdminThrows) { throw 'identity unavailable' }; $script:AdminValue }
        Mock Get-SwSystemDrive { $script:Timeline.Add('sysdrive'); $script:SysDrive }
        Mock Test-SwInteractiveOutput {
            $script:Timeline.Add('console')
            $script:ConsoleCalls++
            if ($null -ne $script:InteractiveSeq) {
                $seq = @($script:InteractiveSeq)
                return [bool]$seq[[Math]::Min($script:ConsoleCalls - 1, $seq.Count - 1)]
            }
            [bool]$script:Interactive
        }
        Mock Test-SwOutputRedirected { $script:Timeline.Add('redirected'); [bool]$script:Redirected }
        Mock Get-SwPowerState { $script:Timeline.Add('power'); [pscustomobject]@{ Measured = ($script:Power -ne 'unknown'); Reason = $null; State = $script:Power } }
        Mock Get-SwVolumeHealth {
            $letter = [string]$PesterBoundParameters['DriveLetter']
            $script:Timeline.Add('volume:' + $letter)
            $script:VolumeCalls.Add($letter)
            [pscustomobject]@{ Measured = ($script:VolumeHealth -ne 'NotRead'); Reason = $null; Present = $true; HealthStatus = $null; Health = $script:VolumeHealth }
        }
        Mock Get-SwImageHealth {
            $script:Timeline.Add('image')
            $script:ImageCalls++
            if ($null -ne $script:ImageThrows) { throw $script:ImageThrows }
            $sequence = @($script:ImageSeq)
            $entry = $sequence[[Math]::Min($script:ImageCalls - 1, $sequence.Count - 1)]
            [pscustomobject]@{ Measured = ($null -ne $entry.State); Reason = $null; State = $entry.State; TimedOut = [bool]$entry.TimedOut }
        }
        Mock Get-SwPlatformInfo {
            $script:Timeline.Add('platform')
            [pscustomobject]@{ SystemDirectory = $script:SysDir; Is64BitProcess = $script:Is64Process; Is64BitOs = $script:Is64Os }
        }
        Mock Set-SwDryRunMode {
            $value = $false
            if ($PesterBoundParameters.ContainsKey('Enabled')) { $value = [bool]$PesterBoundParameters['Enabled'] }
            $script:Timeline.Add('set:' + $value)
            $script:Modes.Add($value)
            $script:SweeprDryRunMode = $value
        }
        Mock Invoke-SwVolumeOptimize {
            $script:Timeline.Add('optimize:' + [string]$PesterBoundParameters['DriveLetter'])
            $script:OptimizeCalls.Add([pscustomobject]@{ DriveLetter = [string]$PesterBoundParameters['DriveLetter']; DryMode = (Test-SwDryRunMode) })
            if ($null -ne $script:OptimizeThrows) { throw $script:OptimizeThrows }
        }
        Mock Invoke-SwImageRepair {
            $script:Timeline.Add('repair')
            $script:RepairCalls.Add([pscustomobject]@{ DryMode = (Test-SwDryRunMode) })
            if ($null -ne $script:RepairThrows) { throw $script:RepairThrows }
            [pscustomobject]@{ RestartNeeded = $script:RepairRestart }
        }
        Mock Invoke-SwSystemFileCheck {
            $script:Timeline.Add('sfc')
            $script:SfcCalls.Add([pscustomobject]@{ DryMode = (Test-SwDryRunMode) })
            if ($null -ne $script:SfcThrows) { throw $script:SfcThrows }
            [pscustomobject]$script:SfcResult
        }
        if ($RealAnswer) {
            Mock Read-Host {
                $prompt = [string]$PesterBoundParameters['Prompt']
                $script:Timeline.Add('read-host:' + $prompt)
                $script:Questions.Add($prompt)
                if ($null -ne $script:ReadHostThrows) { throw $script:ReadHostThrows }
                if ($prompt -match 'Repair the system image') { return $script:ReadHostAnswers['repair'] }
                if ($prompt -match 'System File Checker') { return $script:ReadHostAnswers['sfc'] }
                'n'
            }
            Mock Clear-SwOptimizeInputBuffer { $script:Timeline.Add('clear-input') }
        }
        else {
            Mock Read-SwOptimizeAnswer {
                $prompt = [string]$PesterBoundParameters['Prompt']
                $script:Timeline.Add('ask:' + $prompt)
                $script:Questions.Add($prompt)
                if ($prompt -match 'Repair the system image') { return [bool]$script:RepairAnswer }
                if ($prompt -match 'System File Checker') { return [bool]$script:SfcAnswer }
                $false
            }
            Mock Read-Host { $script:Timeline.Add('read-host:' + [string]$PesterBoundParameters['Prompt']); 'n' }
        }
        if (-not $RealLog) { Mock Write-SwOperation {
            $script:Ops.Add([pscustomobject]@{ Action = [string]$PesterBoundParameters['Action']; Path = [string]$PesterBoundParameters['Path']; Detail = [string]$PesterBoundParameters['Detail'] })
            $script:Timeline.Add('op:' + [string]$PesterBoundParameters['Action'] + '|' + [string]$PesterBoundParameters['Path'] + '|' + [string]$PesterBoundParameters['Detail'])
        } }
        Mock Show-SwResultFrame {
            $script:Timeline.Add('frame')
            if ($null -ne $script:FrameThrows) { throw $script:FrameThrows }
            $script:Frames.Add([pscustomobject]@{ Heading = [string]$PesterBoundParameters['Heading']; Details = @($PesterBoundParameters['Details']) })
        }
        Mock Start-SwSpinner { $script:Timeline.Add('spinner-start:' + [string]$PesterBoundParameters['Message']) }
        Mock Stop-SwSpinner { $script:Timeline.Add('spinner-stop') }
        Mock Enable-SwDebugMode { $script:Timeline.Add('debug') }
        Mock Clear-Host { $script:Timeline.Add('clear-host'); if ($script:ClearThrows) { throw 'no console' } }
        if (-not $RealSections) {
            Mock Start-SwSection { $title = [string]$PesterBoundParameters['Title']; $script:Timeline.Add('section:' + $title); $script:Sections.Add($title) }
            Mock Set-SwSectionActivity { $script:Timeline.Add('activity') }
            Mock Stop-SwSection { $script:Timeline.Add('stop-section') }
        }
    }

    # Runs the command with the given dry-run flag; checks that it gives one [int] and nothing else; gives it.
    function script:Invoke-Run {
        param([bool]$DryRun = $false)
        $out = @(Start-SwOptimizeRun -IsDryRun $DryRun)
        $out.Count | Should -Be 1 -Because 'Start-SwOptimizeRun gives the exit code and nothing else'
        $out[0] | Should -BeOfType [int]
        [int]$out[0]
    }
    function script:Invoke-Main {
        param([switch]$DryRun, [switch]$DebugMode, [switch]$ShowHelp)
        $out = @(Invoke-SwOptimizeMain -DryRun ([bool]$DryRun) -DebugMode ([bool]$DebugMode) -ShowHelp ([bool]$ShowHelp))
        $out.Count | Should -Be 1 -Because 'Invoke-SwOptimizeMain gives the exit code and nothing else'
        $out[0] | Should -BeOfType [int]
        [int]$out[0]
    }
    function script:Test-Contains([string]$Text, [string]$Part) { $Text.IndexOf($Part, [System.StringComparison]::Ordinal) -ge 0 }
    # The words that never appear on the console, in the help or in the log (DNS, ARP, Winsock, caches, claims that were not checked).
    function script:Get-ForbiddenWords {
        @('DNS', 'ARP', 'Winsock', 'Search Index', 'Icon Cache', 'Font Cache', 'Store Cache', 'wsreset', 'System image is healthy', 'No restart pending', 'never optimized')
    }
    function script:Test-ForbiddenWord([string]$Text) {
        $hits = @()
        foreach ($word in (Get-ForbiddenWords)) {
            if ($word -ceq 'DNS' -or $word -ceq 'ARP') {
                if ([regex]::IsMatch($Text, '\b' + $word + '\b')) { $hits += $word }
            }
            elseif ($Text.IndexOf($word, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) { $hits += $word }
        }
        $hits
    }
    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1', 'health.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:OptimizeScript

    $script:Titles = @('Disk health', 'Drive optimization', 'Windows Update', 'Restart', 'Startup apps', 'System image', 'System files')
    # The text lines written before the first section: the head and the status line.
    function script:Get-HeadLines {
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($entry in $script:Timeline) {
            if ($entry.StartsWith('section:', [System.StringComparison]::Ordinal)) { break }
            if ($entry.StartsWith('TEXT|', [System.StringComparison]::Ordinal)) { $lines.Add((Remove-Ansi $entry.Substring(5))) }
        }
        $lines.ToArray()
    }
    function script:Get-StatusLine { @(Get-HeadLines | Where-Object { $_ -match 'RAM|free on|not measured|Uptime' })[0] }
    function script:Get-Raw { (@($script:RawText) + @($script:Frames | ForEach-Object { $_.Heading; @($_.Details) })) | ForEach-Object { [string]$_ } }
    function script:Set-SystemDisk([hashtable]$Values) { $drive = Get-SystemEntry $script:Health; foreach ($key in $Values.Keys) { $drive.$key = $Values[$key] } }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Sections and their order (OP-6)
# ============================================================================

Describe 'the sections of a run' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-6 runs the seven sections in the order of the titles, and no other' {
        $null = Invoke-Run -DryRun $false
        @($script:Sections) | Should -Be $script:Titles
        (Get-Count 'section') | Should -Be 7
    }

    It 'OP-6 runs the same seven sections in a preview' {
        $null = Invoke-Run -DryRun $true
        @($script:Sections) | Should -Be $script:Titles
    }

    It 'OP-6 runs the same seven sections without administrator rights and without a console' {
        $script:AdminValue = $false
        $script:Interactive = $false
        $null = Invoke-Run -DryRun $false
        @($script:Sections) | Should -Be $script:Titles
    }

    It 'OP-6 each section calls Set-SwSectionActivity before it stops, so "Nothing to tidy" never appears' {
        $null = Invoke-Run -DryRun $false
        $inside = $false
        $active = $false
        $closed = 0
        foreach ($entry in $script:Timeline) {
            if ($entry.StartsWith('section:', [System.StringComparison]::Ordinal)) { $inside = $true; $active = $false }
            elseif ($inside -and $entry -ceq 'activity') { $active = $true }
            elseif ($inside -and $entry -ceq 'stop-section') { $active | Should -BeTrue; $inside = $false; $closed++ }
        }
        $closed | Should -Be 7
        (Get-AllText) | Should -Not -Match 'Nothing to tidy'
    }

    It 'OP-6 stops every section that was started, also when a section throws' {
        Mock Get-SwPowerState { throw 'power query broke' }
        $null = Invoke-Run -DryRun $false
        (Get-Count 'section') | Should -Be 7
        (Get-Count 'stop-section') | Should -Be 7
    }

    It 'OP-6 does the head and the status line first, then reads the data, then the sections, then the summary' {
        $null = Invoke-Run -DryRun $false
        $clear = Get-Index 'clear-host'
        $health = Get-Index 'health'
        $first = Get-Index 'section'
        $frame = Get-Index 'frame'
        $clear | Should -BeGreaterOrEqual 0
        $clear | Should -BeLessThan $health
        $health | Should -BeLessThan $first
        $first | Should -BeLessThan $frame
        (Get-Index 'section' 6) | Should -BeLessThan $frame
    }

    It 'OP-6 shows the summary once, after the last section has stopped' {
        $null = Invoke-Run -DryRun $false
        (Get-Count 'frame') | Should -Be 1
        $lastStop = -1
        for ($i = 0; $i -lt $script:Timeline.Count; $i++) { if ($script:Timeline[$i] -ceq 'stop-section') { $lastStop = $i } }
        (Get-Index 'frame') | Should -BeGreaterThan $lastStop
    }
}

# ============================================================================
# Reading the data (OP-7)
# ============================================================================

Describe 'reading the data once, one source for each value' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-7 asks Get-SwHealth once, with the time from Get-SwHealthNow, and Get-SwHealthNow once' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwHealth -Times 1 -Exactly
        Should -Invoke Get-SwHealthNow -Times 1 -Exactly
        @($script:HealthCalls).Count | Should -Be 1
        $script:HealthCalls[0].Now | Should -Be $script:Now
        @($script:HealthCalls[0].Keys) | Should -Contain 'Now'
    }

    It 'OP-7 shows the spinner "Checking the system" around the query and stops it afterwards' {
        $null = Invoke-Run -DryRun $false
        $start = Get-Index 'spinner-start'
        $start | Should -BeGreaterOrEqual 0
        $script:Timeline[$start] | Should -Match 'Checking the system'
        $start | Should -BeLessThan (Get-Index 'health')
        $stopAfter = -1
        for ($i = (Get-Index 'health'); $i -lt $script:Timeline.Count; $i++) { if ($script:Timeline[$i] -ceq 'spinner-stop') { $stopAfter = $i; break } }
        $stopAfter | Should -BeGreaterThan (Get-Index 'health')
    }

    It 'OP-7 asks Test-SwAdmin once and Get-SwSystemDrive for the system drive' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Test-SwAdmin -Times 1 -Exactly
        (Get-Count 'sysdrive') | Should -BeGreaterThan 0
    }

    It 'OP-7 takes the answer of the first Test-SwInteractiveOutput for the whole run: console at the start, then none' {
        $script:InteractiveSeq = @($true, $false, $false, $false, $false, $false)
        Set-SystemDisk @{ MediaType = 'HDD' }
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false }, @{ State = 'Healthy'; TimedOut = $false })
        $script:RepairAnswer = $true
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly
        Should -Invoke Read-SwOptimizeAnswer -Times 2 -Exactly
        Should -Invoke Invoke-SwImageRepair -Times 1 -Exactly
    }

    It 'OP-7 takes the answer of the first Test-SwInteractiveOutput for the whole run: no console at the start, then a console' {
        $script:InteractiveSeq = @($false, $true, $true, $true, $true, $true)
        Set-SystemDisk @{ MediaType = 'HDD' }
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false })
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Not optimized: C: \(needs an interactive console\)'
    }

    It 'OP-7 ignores Health.IsAdmin: the data says admin, Test-SwAdmin says no, so the run is a run without administrator rights' {
        $script:Health.IsAdmin = $true
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Skipped \(admin\)'
    }

    It 'OP-7 ignores Health.IsAdmin: the data says no admin, Test-SwAdmin says yes, so the run is a run with administrator rights' {
        $script:Health.IsAdmin = $false
        $script:AdminValue = $true
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly
        (Get-FrameText) | Should -Not -Match 'Skipped \(admin\)'
    }

    It 'OP-7 ignores the field IsSystem: a drive D: flagged as the system drive, no entry for C:, Get-SwSystemDrive C: gives C: not measured and the reason disk-not-read' {
        $script:Health.Disks.Drives = @((New-Drive -Drive 'D:' -IsSystem $true -DiskName 'Data disk'))
        $null = Invoke-Run -DryRun $false
        (Get-StatusLine) | Should -Match 'C: not measured'
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Not optimized: C: \(disk health could not be read\)'
    }

    It 'OP-7 finds the system drive entry without regard to the letter case of the drive' {
        Set-SystemDisk @{ Drive = 'c:' }
        $null = Invoke-Run -DryRun $false
        (Get-StatusLine) | Should -Match 'free on'
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly
    }

    It 'OP-7 takes the system drive from Get-SwSystemDrive, also when it is not C:' {
        $script:SysDrive = 'D:'
        $script:Health.Disks.Drives = @((New-Drive -Drive 'C:' -DiskName 'Other disk'), (New-Drive -Drive 'D:' -DiskName 'System SSD' -MediaType 'SSD'))
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly -ParameterFilter { $DriveLetter -eq 'D' }
        (Get-FrameText) | Should -Match 'Optimized: D:'
    }

    It 'OP-7 takes the problems from Health.Findings and does not evaluate the data a second time' {
        $script:FixedFindings = @((New-Finding 'ExampleFinding' 'Example finding text' 'Example finding hint'))
        $null = Invoke-Run -DryRun $true
        $text = Get-FrameText
        $text | Should -Match 'Problems found: 1'
        $text | Should -Match 'Example finding text'
        $text | Should -Match 'Example finding hint'
    }

    It 'OP-7 asks Get-SwPlatformInfo only for the System File Checker and the 32-bit hint, so never without administrator rights' {
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwPlatformInfo -Times 0 -Exactly
    }
}

# ============================================================================
# The administrator (OP-8)
# ============================================================================

Describe 'the administrator check' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-8 counts only the answer $true as administrator, anything else is none: <Label>' -ForEach $script:NotAdmin {
        $script:AdminValue = $Value
        $script:AdminThrows = $Throws
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        Should -Invoke Test-SwAdmin -Times 1 -Exactly
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
        Should -Invoke Get-SwPlatformInfo -Times 0 -Exactly
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Skipped \(admin\): drive optimization, system image, system files'
    }

    It 'OP-8 without administrator rights the head has one line that says checks only, in the administrator PowerShell' {
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-HeadLines | Where-Object { $_.Contains('checks only') })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match 'administrator PowerShell'
    }

    It 'OP-8 with administrator rights the head has no such line and the summary no line about skipped steps' {
        $null = Invoke-Run -DryRun $false
        @(Get-HeadLines | Where-Object { $_.Contains('checks only') }).Count | Should -Be 0
        (Get-FrameText) | Should -Not -Match 'Skipped \(admin\)'
    }

    It 'OP-8 without administrator rights the sections Drive optimization, System image and System files say that they need administrator rights' -ForEach @(
        @{ Title = 'Drive optimization' }
        @{ Title = 'System image' }
        @{ Title = 'System files' }
    ) {
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        (Get-SectionText $Title) | Should -Match '(?i)needs administrator'
    }

    It 'OP-8 without administrator rights the other drives are listed as with them: D: last optimized 2026-11-24' {
        $script:AdminValue = $false
        $script:Health.Disks.Drives = @((New-Drive -Drive 'C:' -IsSystem $true), (New-Drive -Drive 'D:' -State 'known' -Last ([datetime]::new(2026, 11, 24, 8, 0, 0)) -DiskName 'Data HDD' -MediaType 'HDD'))
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Drive optimization'
        $text | Should -Match 'needs administrator'
        $text | Should -Match 'D: last optimized 2026-11-24'
    }

    It 'OP-8 without administrator rights, the sections that need no rights still show their data' {
        $script:AdminValue = $false
        $script:Health.PendingUpdates.Total = 4
        $script:Health.PendingUpdates.Important = 2
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Windows Update') | Should -Match '2 important updates pending'
        (Get-SectionText 'Disk health') | Should -Match 'System SSD'
    }

    It 'OP-8 asks nothing and starts nothing without administrator rights' {
        $script:AdminValue = $false
        $script:Health.Reboot.Pending = $true
        $null = Invoke-Run -DryRun $false
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }

    It 'OP-8 starts no System File Checker without administrator rights' {
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
    }
}

# ============================================================================
# The head (OP-11)
# ============================================================================

Describe 'the head of a run' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-11 clears the screen once when the output is not redirected' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Clear-Host -Times 1 -Exactly
        Should -Invoke Test-SwOutputRedirected -Times 1 -Exactly
        (Get-Index 'redirected') | Should -BeLessThan (Get-Index 'clear-host')
    }

    It 'OP-11 does not clear the screen when the output is redirected' {
        $script:Redirected = $true
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        Should -Invoke Clear-Host -Times 0 -Exactly
    }

    It 'OP-11 ignores an error while clearing the screen and goes on to the end with result 0' {
        $script:ClearThrows = $true
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        @($script:Sections) | Should -Be $script:Titles
        @(Get-LogLines 'ERROR').Count | Should -Be 0
    }

    It 'OP-11 writes a blank line, the title Optimize Windows, and a blank line, in this order, after clearing the screen' {
        $null = Invoke-Run -DryRun $false
        $start = Get-Index 'clear-host'
        $entries = @($script:Timeline | Select-Object -Skip ($start + 1) | Where-Object { $_.StartsWith('TEXT|', [System.StringComparison]::Ordinal) } | Select-Object -First 3 | ForEach-Object { Remove-Ansi $_.Substring(5) })
        $entries.Count | Should -Be 3
        $entries[0].Trim() | Should -BeExactly ''
        $entries[1] | Should -Match 'Optimize Windows'
        $entries[2].Trim() | Should -BeExactly ''
    }

    It 'OP-11 writes the title when the screen is not cleared as well' {
        $script:Redirected = $true
        $null = Invoke-Run -DryRun $false
        (Get-HeadLines) -join "`n" | Should -Match 'Optimize Windows'
    }

    It 'OP-11 shows the preview lines in a preview: Dry Run Mode and nothing is changed' {
        $null = Invoke-Run -DryRun $true
        $head = (Get-HeadLines) -join "`n"
        $head | Should -Match 'Dry Run Mode'
        $head | Should -Match 'nothing is changed'
    }

    It 'OP-11 shows no preview line in a real run' {
        $null = Invoke-Run -DryRun $false
        (Get-HeadLines) -join "`n" | Should -Not -Match 'Dry Run Mode'
    }

    It 'OP-11 says without a console and without preview that no questions are asked' {
        $script:Interactive = $false
        $null = Invoke-Run -DryRun $false
        (Get-HeadLines) -join "`n" | Should -Match '(?i)question|ask'
    }

    It 'OP-11 the head asks nothing and starts nothing' {
        $null = Invoke-Run -DryRun $false
        $indexHealth = Get-Index 'health'
        $before = @($script:Timeline | Select-Object -First $indexHealth)
        @($before | Where-Object { $_.StartsWith('ask:', [System.StringComparison]::Ordinal) -or $_.StartsWith('read-host', [System.StringComparison]::Ordinal) -or $_ -ceq 'sfc' -or $_ -ceq 'repair' -or $_.StartsWith('optimize:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }
}

# ============================================================================
# The status line (OP-12)
# ============================================================================

Describe 'the status line' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:GiB = [long]1073741824
        Set-SystemDisk @{ SizeBytes = (500 * $script:GiB); FreeBytes = (120 * $script:GiB) }
        $script:Health.Memory.TotalBytes = 16 * $script:GiB
        $script:Health.Memory.UsedBytes = 10 * $script:GiB
        $script:Health.Memory.FreeBytes = 6 * $script:GiB
        $script:Health.Uptime.UptimeDays = 5.2
    }
    AfterEach { Stop-Case }

    It 'OP-12 shows used and total memory with RAM, the free space with free on C:, and Uptime 5.2 days in one line' {
        $null = Invoke-Run -DryRun $false
        $line = Get-StatusLine
        $line | Should -Match 'RAM'
        $line | Should -Match 'free on C:'
        $line | Should -Match 'Uptime 5\.2 days'
    }

    It 'OP-12 formats the used and the total memory and the free space with Format-SwByteSize' {
        $null = Invoke-Run -DryRun $false
        $line = Get-StatusLine
        $line.Contains((Format-SwByteSize (10 * $script:GiB))) | Should -BeTrue
        $line.Contains((Format-SwByteSize (16 * $script:GiB))) | Should -BeTrue
        $line.Contains((Format-SwByteSize (120 * $script:GiB))) | Should -BeTrue
    }

    It 'OP-12 shows the uptime with one decimal and a point under the culture de-DE' {
        $result = Use-Culture 'de-DE' { Invoke-Run -DryRun $false }
        $result | Should -Be 0
        $line = Get-StatusLine
        $line | Should -Match 'Uptime 5\.2 days'
        $line | Should -Not -Match '5,2'
    }

    It 'OP-12 shows the uptime with one decimal: <Days> gives <Text>' -ForEach @(
        @{ Days = 0.0; Text = '0.0' }
        @{ Days = 12.0; Text = '12.0' }
        @{ Days = 0.5; Text = '0.5' }
    ) {
        $script:Health.Uptime.UptimeDays = $Days
        $null = Invoke-Run -DryRun $false
        (Get-StatusLine) | Should -Match ('Uptime ' + [regex]::Escape($Text) + ' days')
    }

    It 'OP-12 shows RAM not measured when the memory is not measured, and the other parts as measured' {
        $script:Health.Memory = New-Unmeasured
        $null = Invoke-Run -DryRun $false
        $line = Get-StatusLine
        $line | Should -Match 'RAM not measured'
        $line | Should -Match 'free on C:'
        $line | Should -Match 'Uptime 5\.2 days'
    }

    It 'OP-12 shows C: not measured when the system drive is known but has no measured entry' {
        $script:Health.Disks = New-Unmeasured
        $null = Invoke-Run -DryRun $false
        $line = Get-StatusLine
        $line | Should -Match 'C: not measured'
        $line | Should -Match 'RAM'
        $line | Should -Match 'Uptime 5\.2 days'
    }

    It 'OP-12 shows System drive not measured when Get-SwSystemDrive gives $null' {
        $script:SysDrive = $null
        $null = Invoke-Run -DryRun $false
        (Get-StatusLine) | Should -Match 'System drive not measured'
    }

    It 'OP-12 shows Uptime not measured when the uptime is not measured' {
        $script:Health.Uptime = New-Unmeasured
        $null = Invoke-Run -DryRun $false
        $line = Get-StatusLine
        $line | Should -Match 'Uptime not measured'
        $line | Should -Match 'RAM'
    }

    It 'OP-12 shows all three not measured texts in one line when nothing is measured' {
        $script:Health.Memory = New-Unmeasured
        $script:Health.Disks = New-Unmeasured
        $script:Health.Uptime = New-Unmeasured
        $null = Invoke-Run -DryRun $false
        $line = Get-StatusLine
        $line | Should -Match 'RAM not measured'
        $line | Should -Match 'C: not measured'
        $line | Should -Match 'Uptime not measured'
    }

    It 'OP-12 shows the uptime only and never rates it: a long uptime is no problem and no advice to restart' {
        $script:Health.Uptime.UptimeDays = 900.0
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-StatusLine) | Should -Match 'Uptime 900\.0 days'
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-12 shows no CPU and no name of the computer' {
        $null = Invoke-Run -DryRun $false
        $text = Get-AllText
        $text | Should -Not -Match '(?i)\bCPU\b'
        $name = [System.Environment]::MachineName
        if ($name.Length -ge 5) { $text.IndexOf($name, [System.StringComparison]::OrdinalIgnoreCase) | Should -Be -1 }
    }

    It 'OP-12 an exception while the status line is built gives an error line, the result 1, and the sections go on' {
        Mock Format-SwByteSize { throw 'format boom' }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('format boom') }).Count | Should -BeGreaterThan 0
        (Get-Count 'section') | Should -Be 7
        (Get-Count 'frame') | Should -Be 1
    }
}

# ============================================================================
# Text from data (OP-13, S-14)
# ============================================================================

Describe 'text from data on the console' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-13 S-14 a name with the character <Label> in the disk name, the startup name and the finding text does not reach the console with it' -ForEach $script:DirtyChars {
        $dirty = 'Mark' + [string][char]$Code + 'End'
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk $dirty 'Warning'))
        $script:Health.Startup.Count = 1
        $script:Health.Startup.Registered = 1
        $script:Health.Startup.Entries = @((New-StartEntry $dirty))
        $script:FixedFindings = @((New-Finding 'ExampleFinding' ('Text ' + $dirty) ('Hint ' + $dirty)))
        $null = Invoke-Run -DryRun $true
        $text = (Get-Raw) -join "`n"
        $text.Contains('Mark' + [string][char]$Code) | Should -BeFalse
        $text | Should -Match 'Mark End'
    }

    It 'OP-13 a startup name with an escape sequence is shown without the escape character: Up and dater' {
        $name = 'Up' + [char]27 + '[38;5;199mdater'
        $script:Health.Startup.Count = 1
        $script:Health.Startup.Registered = 1
        $script:Health.Startup.Entries = @((New-StartEntry $name))
        $null = Invoke-Run -DryRun $true
        $text = (Get-Raw) -join "`n"
        $text.Contains([string][char]27 + '[38;5;199m') | Should -BeFalse
        (Get-SectionText 'Startup apps') | Should -Match 'Up \[38;5;199mdater'
    }

    It 'OP-13 a disk name with a carriage return is shown as Disk OK, with no carriage return' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk ('Disk' + [char]13 + 'OK')))
        $null = Invoke-Run -DryRun $true
        (Get-SectionText 'Disk health') | Should -Match 'Disk OK'
        foreach ($raw in (Get-Raw)) { $raw.Contains([string][char]13) | Should -BeFalse }
    }

    It 'OP-13 a disk name with the character U+202E is shown without it' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk ('Disk' + [char]0x202E + 'Name')))
        $null = Invoke-Run -DryRun $true
        foreach ($raw in (Get-Raw)) { $raw.Contains([string][char]0x202E) | Should -BeFalse }
        (Get-SectionText 'Disk health') | Should -Match 'Disk Name'
    }

    It 'OP-13 the message of an exception from the optimization reaches Write-SwError without a line feed, and the log detail has none either' {
        $script:OptimizeThrows = ('first' + [char]10 + 'second' + [char]9 + 'third')
        $null = Invoke-Run -DryRun $false
        $errors = @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('first') })
        $errors.Count | Should -BeGreaterThan 0
        foreach ($raw in (Get-Raw)) { $raw.Contains([string][char]10) | Should -BeFalse }
        $ops = @(Get-Ops)
        $ops.Count | Should -Be 1
        $ops[0].Detail | Should -BeExactly 'Optimize-Volume: first second third'
    }

    It 'OP-13 a reason from the data that is shown is cleaned: a pending-updates reason with control characters' {
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $false; Reason = ('time' + [char]10 + [char]27 + '[38;5;199mlimit'); Total = $null; Important = $null }
        $null = Invoke-Run -DryRun $true
        foreach ($raw in (Get-Raw)) { $raw.Contains([string][char]10) | Should -BeFalse }
        (Get-Raw) -join "`n" | Should -Not -Match ([regex]::Escape([string][char]27 + '[38;5;199m'))
    }
}
