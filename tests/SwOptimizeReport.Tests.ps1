# Sweepr - tests for the report sections of the optimize command that only show data: Windows Update (pending updates from the
# local catalog and the date of the last update), Restart (the pending restart) and Startup apps (the active startup programs)
# (OP-21 to OP-24).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeDrives, SwOptimizeImage, SwOptimizeSfc, SwOptimizeActions, SwOptimizeSummary,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: every seam of the command (see SwOptimizeStatus). The problems come from the real Get-SwHealthFindings
# applied to the prepared data. Nothing real is queried, changed or asked.
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:DayCases = @(
        @{ Last = '2026-10-17'; Days = 45; Finding = $false }
        @{ Last = '2026-10-16'; Days = 46; Finding = $true }
        @{ Last = '2026-11-21'; Days = 10; Finding = $false }
        @{ Last = '2025-01-02'; Days = 333; Finding = $true }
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

    function script:Set-Pending([int]$Total, [int]$Important) {
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = $Total; Important = $Important }
    }
    function script:Set-Updates($Last, [int]$Days) {
        $script:Health.Updates = [pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = $Last; DaysSinceLastInstall = $Days; Recent = @() }
    }
    function script:Set-Startup([object[]]$Entries, [int]$Registered = -1, [string[]]$Missing = @()) {
        $active = @($Entries | Where-Object { $_.Active })
        if ($Registered -lt 0) { $Registered = @($Entries).Count }
        $script:Health.Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = $active.Count; Registered = $Registered; Entries = @($Entries); Missing = @($Missing) }
    }
    function script:Get-SectionIndex([string]$Text, [string]$Name) { $Text.IndexOf($Name, [System.StringComparison]::Ordinal) }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Windows Update (OP-21, OP-22)
# ============================================================================

Describe 'the section Windows Update' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-21 one important update: the line says 1 important update pending, in the singular, with the hint Open Windows Update, and it is one problem' {
        Set-Pending 3 1
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Windows Update'
        $text | Should -Match '1 important update pending'
        $text | Should -Not -Match '1 important updates'
        $text | Should -Match 'Open Windows Update'
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 1'
        $frame | Should -Match '1 important update pending'
    }

    It 'OP-21 several important updates: the plural' {
        Set-Pending 5 2
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Windows Update') | Should -Match '2 important updates pending'
    }

    It 'OP-21 important updates win over the optional ones in the line' {
        Set-Pending 9 2
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Windows Update') | Should -Not -Match 'optional'
    }

    It 'OP-21 only optional updates: <Expect>, and no problem' -ForEach @(
        @{ Total = 3; Expect = '3 optional updates pending' }
        @{ Total = 1; Expect = '1 optional update pending' }
    ) {
        Set-Pending $Total 0
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Windows Update') | Should -Match $Expect
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-21 no pending updates: No pending updates in the local catalog' {
        Set-Pending 0 0
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Windows Update') | Should -Match 'No pending updates in the local catalog'
    }

    It 'OP-21 pending updates that are not measured: could not be read, never "no updates", and no problem' {
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $false; Reason = 'time limit'; Total = $null; Important = $null }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        $text = Get-SectionText 'Windows Update'
        $text | Should -Match 'Pending updates could not be read'
        $text | Should -Not -Match 'No pending updates'
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-22 a last update of <Days> days ago (<Last>): the line has the date and the days, and a problem only above 45 days' -ForEach $script:DayCases {
        Set-Updates ([datetime]::ParseExact($Last, 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)) $Days
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Windows Update'
        $text | Should -Match $Last
        $text | Should -Match ([string]$Days + ' days')
        $frame = Get-FrameText
        if ($Finding) {
            $frame | Should -Match 'Problems found: 1'
            $frame | Should -Match ('Last update installed ' + $Days + ' days ago')
            $frame | Should -Match 'Open Windows Update'
        }
        else { $frame | Should -Match 'Problems found: 0' }
    }

    It 'OP-22 the date of the last update is written as yyyy-MM-dd under the culture de-DE' {
        Set-Updates ([datetime]::new(2026, 10, 17)) 45
        $null = Use-Culture 'de-DE' { Invoke-Run -DryRun $false }
        (Get-SectionText 'Windows Update') | Should -Match '2026-10-17'
    }

    It 'OP-22 an update date that is unknown while the part is measured: the date of the last update unknown, and no problem' {
        $script:Health.Updates = [pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = $null; DaysSinceLastInstall = $null; Recent = @() }
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Windows Update') | Should -Match 'date of the last update unknown'
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-22 an update part that is not measured, also for an ambiguous date format: could not be read, and no problem' -ForEach @(
        @{ Reason = 'hotfix query failed' }
        @{ Reason = 'ambiguous date format' }
    ) {
        $script:Health.Updates = [pscustomobject]@{ Measured = $false; Reason = $Reason; LastInstalledOn = $null; DaysSinceLastInstall = $null; Recent = @() }
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Windows Update') | Should -Match 'could not be read'
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-21 OP-22 the section works without administrator rights and in a preview, with the same lines' -ForEach @(
        @{ Admin = $false; Dry = $false }
        @{ Admin = $true; Dry = $true }
    ) {
        $script:AdminValue = $Admin
        Set-Pending 3 1
        $null = Invoke-Run -DryRun $Dry
        (Get-SectionText 'Windows Update') | Should -Match '1 important update pending'
    }

    It 'OP-21 does not search online: the section asks nothing but the data it was given' {
        Set-Pending 3 1
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwHealth -Times 1 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
    }
}

# ============================================================================
# Restart (OP-23)
# ============================================================================

Describe 'the section Restart' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-23 a pending restart: Restart pending - restart Windows, and it is one problem with its text and hint' {
        $script:Health.Reboot = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $true; Markers = @('WindowsUpdate') }
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Restart') | Should -Match 'Restart pending - restart Windows'
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 1'
        $frame | Should -Match 'Restart pending'
        $frame | Should -Match 'Restart Windows'
    }

    It 'OP-23 no pending restart: the line says Windows reports no pending restart for updates, and never No restart pending' {
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Restart'
        $text | Should -Match 'Windows reports no pending restart for updates'
        (Get-AllText) | Should -Not -Match 'No restart pending'
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-23 a restart state that is not read: Restart state could not be read, never "no restart", and no problem' {
        $script:Health.Reboot = [pscustomobject]@{ Measured = $false; Reason = 'denied'; Pending = $null; Markers = @() }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        $text = Get-SectionText 'Restart'
        $text | Should -Match 'Restart state could not be read'
        $text | Should -Not -Match 'no pending restart'
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-23 shows no uptime and no advice to restart because of a long uptime' {
        $script:Health.Uptime.UptimeDays = 400.0
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Restart'
        $text | Should -Not -Match '(?i)uptime'
        $text | Should -Not -Match '400'
    }

    It 'OP-23 never restarts: no action is called, nothing is asked' {
        $script:Health.Reboot = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $true; Markers = @('CBS', 'WindowsUpdate') }
        $null = Invoke-Run -DryRun $false
        Should -Invoke Read-Host -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Problems found: 1'
    }

    It 'OP-23 the section is the same in a preview and without administrator rights' -ForEach @(
        @{ Admin = $false; Dry = $false }
        @{ Admin = $true; Dry = $true }
    ) {
        $script:AdminValue = $Admin
        $script:Health.Reboot = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $true; Markers = @('CBS') }
        $null = Invoke-Run -DryRun $Dry
        (Get-SectionText 'Restart') | Should -Match 'Restart pending - restart Windows'
    }
}

# ============================================================================
# Startup apps (OP-24)
# ============================================================================

Describe 'the section Startup apps' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-24 one active entry: 1 active startup app, in the singular, its name and the hint with Task Manager > Startup' {
        Set-Startup @((New-StartEntry 'NotesSync'))
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Startup apps'
        $text | Should -Match '1 active startup app(?!s)'
        $text | Should -Match 'NotesSync'
        $text | Should -Match 'Task Manager > Startup'
    }

    It 'OP-24 several active entries: n active startup apps, and the names' {
        Set-Startup @((New-StartEntry 'NotesSync'), (New-StartEntry 'ChatApp'), (New-StartEntry 'OffApp' 'HKCU Run' $false))
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Startup apps'
        $text | Should -Match '2 active startup apps'
        $text | Should -Match 'NotesSync'
        $text | Should -Match 'ChatApp'
    }

    It 'OP-24 an entry that is not active is not listed, and not counted' {
        Set-Startup @((New-StartEntry 'NotesSync'), (New-StartEntry 'OffApp' 'HKCU Run' $false))
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Startup apps'
        $text | Should -Not -Match 'OffApp'
        $text | Should -Match '1 active startup app'
    }

    It 'OP-24 no active entry: 0 active startup apps, and no hint' {
        Set-Startup @()
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Startup apps'
        $text | Should -Match '0 active startup apps'
        $text | Should -Not -Match 'Task Manager'
    }

    It 'OP-24 twelve active and three switched-off entries: 12 active startup apps, ten names, and and 2 more, then the hint' {
        $entries = @(1..12 | ForEach-Object { New-StartEntry ('App' + $_.ToString('00')) })
        $entries += @(1..3 | ForEach-Object { New-StartEntry ('Off' + $_.ToString('00')) 'HKCU Run' $false })
        Set-Startup $entries
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Startup apps'
        $text | Should -Match '12 active startup apps'
        foreach ($n in 1..10) { $text | Should -Match ('App' + $n.ToString('00')) }
        $text | Should -Not -Match 'App11'
        $text | Should -Not -Match 'App12'
        $text | Should -Not -Match 'Off0'
        $text | Should -Match 'and 2 more'
        $text.IndexOf('Task Manager > Startup', [System.StringComparison]::Ordinal) | Should -BeGreaterThan ($text.IndexOf('and 2 more', [System.StringComparison]::Ordinal))
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-24 exactly ten active entries show no line and N more' {
        Set-Startup @(1..10 | ForEach-Object { New-StartEntry ('App' + $_.ToString('00')) })
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Startup apps') | Should -Not -Match ' more'
    }

    It 'OP-24 orders the names by source, then by name without regard to letter case' {
        Set-Startup @(
            (New-StartEntry 'beta' 'HKLM Run')
            (New-StartEntry 'AppC' 'HKCU Run')
            (New-StartEntry 'Zed' 'Startup folder')
            (New-StartEntry 'gamma' 'HKLM Run (32-bit)')
            (New-StartEntry 'appB' 'HKCU Run')
            (New-StartEntry 'Common' 'Common Startup folder')
        )
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Startup apps'
        $positions = @('appB', 'AppC', 'beta', 'gamma', 'Zed', 'Common' | ForEach-Object { Get-SectionIndex $text $_ })
        @($positions | Where-Object { $_ -lt 0 }).Count | Should -Be 0
        $positions | Should -Be @($positions | Sort-Object)
    }

    It 'OP-24 shows no problem for any number of startup apps' {
        Set-Startup @(1..80 | ForEach-Object { New-StartEntry ('App' + $_.ToString('00')) })
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-24 a startup part that is not measured: Startup apps could not be read' {
        $script:Health.Startup = [pscustomobject]@{ Measured = $false; Reason = 'denied'; Count = $null; Registered = $null; Entries = @(); Missing = @('HKCU Run') }
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Startup apps') | Should -Match 'Startup apps could not be read'
    }

    It 'OP-24 sources that could not be read are named in one line' {
        Set-Startup @((New-StartEntry 'NotesSync')) -Missing @('HKLM Run', 'Common Startup folder')
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Startup apps'
        $text | Should -Match 'HKLM Run'
        $text | Should -Match 'Common Startup folder'
    }

    It 'OP-24 changes nothing: no action and no question for the startup apps' {
        Set-Startup @((New-StartEntry 'NotesSync'))
        $null = Invoke-Run -DryRun $false
        Should -Invoke Read-Host -Times 0 -Exactly
        @(Get-Ops | Where-Object { $_.Path -match 'tart' }).Count | Should -Be 0
    }

    It 'OP-24 the section is the same in a preview and without administrator rights' -ForEach @(
        @{ Admin = $false; Dry = $false }
        @{ Admin = $true; Dry = $true }
    ) {
        $script:AdminValue = $Admin
        Set-Startup @((New-StartEntry 'NotesSync'))
        $null = Invoke-Run -DryRun $Dry
        (Get-SectionText 'Startup apps') | Should -Match '1 active startup app'
    }
}
