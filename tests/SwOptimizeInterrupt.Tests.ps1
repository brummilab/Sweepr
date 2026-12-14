# Sweepr - tests for the interruption of the optimize command (Ctrl+C): a PipelineStoppedException from any step always passes
# through to the caller, is never turned into "no", "failed" or "not measured", leaves no summary, and an action that was running
# is logged once as interrupted with the dry-run state set back to true (OP-9, OP-10, S-17).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeDrives, SwOptimizeReport, SwOptimizeImage, SwOptimizeSfc, SwOptimizeActions, SwOptimizeSummary
# and SwOptimizeAst.
#
# A PipelineStoppedException cannot be caught in the runspace of the test: it ends the pipeline there. Each case therefore runs
# in a second runspace of the process (Invoke-Isolated). The run there uses stand-in functions for every seam; they write their
# events to a shared list. The marker END is written after the call, so a call that returned has the marker and a call that was
# stopped does not. The test shows the logic only; a real Ctrl+C proves nothing here. Nothing real is queried, changed or asked.
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    # The seam that throws the stop, the configuration of the run, and the sections that must not have started afterwards.
    $script:SeamStops = @(
        @{ Seam = 'health'; Label = 'the system check'; Image = 'Healthy' }
        @{ Seam = 'admin'; Label = 'the administrator test'; Image = 'Healthy' }
        @{ Seam = 'sysdrive'; Label = 'the system drive query'; Image = 'Healthy' }
        @{ Seam = 'console'; Label = 'the console test'; Image = 'Healthy' }
        @{ Seam = 'power'; Label = 'the power state'; Image = 'Healthy' }
        @{ Seam = 'volume'; Label = 'the volume health'; Image = 'Healthy' }
        @{ Seam = 'image'; Label = 'the image check'; Image = 'Healthy' }
        @{ Seam = 'frame'; Label = 'the result frame'; Image = 'Healthy' }
        @{ Seam = 'ask-repair'; Label = 'the question for the repair'; Image = 'Repairable' }
        @{ Seam = 'ask-sfc'; Label = 'the question for the System File Checker'; Image = 'Healthy' }
        @{ Seam = 'spinner'; Label = 'the spinner'; Image = 'Healthy' }
        @{ Seam = 'clear-input'; Label = 'the clearing of the input'; Image = 'Healthy' }
    )
    # A running action that is stopped: what is logged, and what must not happen after it.
    $script:ActionStops = @(
        @{ Seam = 'optimize'; Label = 'the drive optimization'; Image = 'Healthy'; Path = 'C:'; Detail = 'Optimize-Volume: interrupted'; Later = @('image', 'sfc', 'repair') }
        @{ Seam = 'repair'; Label = 'the image repair'; Image = 'Repairable'; Path = 'System image'; Detail = 'RestoreHealth: interrupted'; Later = @('sfc') }
        @{ Seam = 'sfc'; Label = 'the System File Checker'; Image = 'Healthy'; Path = 'System files'; Detail = 'sfc /scannow: interrupted'; Later = @() }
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
    # ---- child processes ---------------------------------------------------------------------------------

    # Windows PowerShell serializes progress records into redirected stderr as CLIXML: drop that envelope.
    function script:Get-ChildStderr([string]$Text) {
        if ([string]::IsNullOrEmpty($Text)) { return '' }
        $clean = [regex]::Replace($Text, '(?s)<Obj S="progress".*?</Obj>', '')
        $clean = [regex]::Replace($clean, '<Objs[^>]*>|</Objs>|#< CLIXML', '')
        $clean.Trim()
    }
    function script:Invoke-ChildProcess {
        param([string]$FileName, [string]$Arguments, [hashtable]$Environment = @{}, [string[]]$RemoveEnvironment = @(), [string]$WorkingDirectory = $TestDrive, [int]$TimeoutMs = 180000)
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $FileName
        $psi.Arguments = $Arguments
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        $psi.WorkingDirectory = $WorkingDirectory
        foreach ($name in $RemoveEnvironment) { if ($psi.EnvironmentVariables.ContainsKey($name)) { $psi.EnvironmentVariables.Remove($name) } }
        foreach ($key in $Environment.Keys) { if ($null -ne $Environment[$key]) { $psi.EnvironmentVariables[$key] = [string]$Environment[$key] } }
        $process = [System.Diagnostics.Process]::Start($psi)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMs)) { $process.Kill(); throw 'child process timed out' }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $stdout.Result; Err = (Get-ChildStderr $stderr.Result) }
    }
    function script:ConvertTo-TestLiteral([string]$Value) { "'" + $Value.Replace("'", "''") + "'" }
    # Runs a script text in a child PowerShell of the same kind as this one, with a profile, a data folder and a
    # temp folder below the test drive (never the real ones).
    function script:Invoke-ChildPowerShell {
        param([string]$Script, [hashtable]$Environment = @{}, [string[]]$RemoveEnvironment = @(), [string]$WorkingDirectory = $TestDrive)
        $profileDir = New-Dir (P $TestDrive 'childprofile')
        $childEnv = @{
            USERPROFILE = $profileDir; HOME = $profileDir; LOCALAPPDATA = (P $profileDir 'AppData' 'Local'); APPDATA = (P $profileDir 'AppData' 'Roaming')
            TEMP = (New-Dir (P $TestDrive 'childtemp')); TMP = (P $TestDrive 'childtemp'); TMPDIR = (P $TestDrive 'childtemp')
            SWEEPR_DATA_DIR = (P $TestDrive 'childdata'); SWEEPR_NO_OPLOG = '1'
        }
        foreach ($key in $Environment.Keys) { $childEnv[$key] = $Environment[$key] }
        $remove = @('SWEEPR_DRY_RUN', 'SWEEPR_DEBUG', '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID') + @($RemoveEnvironment)
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Script))
        Invoke-ChildProcess -FileName $script:Pwsh -Arguments "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded" -Environment $childEnv -RemoveEnvironment $remove -WorkingDirectory $WorkingDirectory
    }
    # A fake installation folder: the script and the core modules; -NoLib leaves lib out.
    $script:InstallCounter = 0
    function script:New-FakeInstall([switch]$NoLib) {
        $script:InstallCounter++
        $root = New-Dir (P $TestDrive ('install' + $script:InstallCounter))
        $null = New-Dir (P $root 'bin')
        Copy-Item -LiteralPath $script:OptimizeScript -Destination (P $root 'bin' 'optimize.ps1')
        if (-not $NoLib) {
            $null = New-Dir (P $root 'lib' 'core')
            foreach ($file in Get-ChildItem -LiteralPath $script:CoreDir -Filter '*.ps1' -File) { Copy-Item -LiteralPath $file.FullName -Destination (P $root 'lib' 'core' $file.Name) }
            $version = P $script:RepoRoot 'VERSION'
            if ([System.IO.File]::Exists($version)) { Copy-Item -LiteralPath $version -Destination (P $root 'VERSION') }
        }
        $root
    }
    # Runs the script of a fake installation as a file, like pwsh -File bin\optimize.ps1. The child gets a profile,
    # a data folder and a temp folder below the test drive; standard output is redirected (as in a pipeline).
    function script:Invoke-OptimizeScript {
        param([string]$Install, [string]$Arguments = '', [hashtable]$Environment = @{}, [string[]]$RemoveEnvironment = @(), [string]$Shell = '')
        if ([string]::IsNullOrEmpty($Shell)) { $Shell = $script:Pwsh }
        $profileDir = New-Dir (P $TestDrive 'childprofile')
        $childEnv = @{
            USERPROFILE = $profileDir; HOME = $profileDir; LOCALAPPDATA = (P $profileDir 'AppData' 'Local'); APPDATA = (P $profileDir 'AppData' 'Roaming')
            TEMP = (New-Dir (P $TestDrive 'childtemp')); TMP = (P $TestDrive 'childtemp'); TMPDIR = (P $TestDrive 'childtemp')
            SWEEPR_DATA_DIR = (P $TestDrive 'childdata'); SWEEPR_NO_OPLOG = '1'
        }
        foreach ($key in $Environment.Keys) { $childEnv[$key] = $Environment[$key] }
        $remove = @('SWEEPR_DRY_RUN', 'SWEEPR_DEBUG', '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID') + @($RemoveEnvironment)
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $Install 'bin' 'optimize.ps1') + '" ' + $Arguments
        $result = Invoke-ChildProcess -FileName $Shell -Arguments $arguments -Environment $childEnv -RemoveEnvironment $remove -WorkingDirectory (New-Dir (P $TestDrive 'childcwd'))
        $result | Add-Member -NotePropertyName Install -NotePropertyValue $Install
        $result
    }
    function script:Get-OutLines([string]$Text) { @($Text -split "`r?`n" | Where-Object { $_.Length -gt 0 }) }
    # ---- a second runspace -----------------------------------------------------------------------------------------

    # A PipelineStoppedException (what Ctrl+C raises) cannot be caught in the runspace of the test: it ends the pipeline.
    # A case that throws it runs here, in a second runspace of this process. A script that is stopped has the state
    # Stopped, and no statement after the throw runs. The script gets $Shared (a list the script writes its events to) and
    # $Cfg (a table of settings) as arguments.
    function script:Invoke-Isolated {
        param([string]$Script, [hashtable]$Cfg = @{})
        $shared = [System.Collections.Generic.List[string]]::new()
        $ps = [powershell]::Create()
        $state = ''
        $out = @()
        try {
            $null = $ps.AddScript($Script).AddArgument($shared).AddArgument($Cfg)
            try { $out = @($ps.Invoke()); $state = [string]$ps.InvocationStateInfo.State }
            catch {
                if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) { $state = 'Stopped' }
                else { $state = 'Threw: ' + $_.Exception.GetType().Name + ': ' + $_.Exception.Message }
            }
            $errors = @($ps.Streams.Error | ForEach-Object { [string]$_ })
        }
        finally { $ps.Dispose() }
        [pscustomobject]@{ State = $state; Output = $out; Errors = $errors; Events = @($shared) }
    }
    function script:Get-LoadText([string[]]$Files) {
        (@($Files | ForEach-Object { '. ' + (ConvertTo-TestLiteral $_) }) -join "`n") + "`n"
    }
    $script:PseText = '[System.Management.Automation.PipelineStoppedException]::new()'
    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    $script:Modules = @('base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1', 'health.ps1')
    $script:Pse = $script:PseText

    # The stand-ins for every seam of the command; PseAt names the seam that throws the stop. The answers of Read-Host come
    # from Cfg.RepairAnswer and Cfg.SfcAnswer.
    $script:RunStubs = @'
$env:SWEEPR_NO_OPLOG = '1'
$script:Config = @{ ConfigPath = $Cfg.ConfigPath; CachePath = $Cfg.CachePath }
$script:SpinnerDisabled = $true
$script:SweeprDryRunMode = $true
$script:LastSection = ''
function Write-Host { param([Parameter(ValueFromRemainingArguments = $true)]$Object, [switch]$NoNewline, $ForegroundColor, $BackgroundColor) }
function Write-SwInfo { param([string]$Message) }
function Write-SwSuccess { param([string]$Message) }
function Write-SwWarning { param([string]$Message) }
function Write-SwDryRun { param([string]$Message) }
function Write-SwError { param([string]$Message) $Shared.Add('error:' + $Message) }
function Write-SwDebug { param([string]$Message) }
function Write-SwDiagnosticLine { param([string]$Message) }
function Start-SwSection { param([string]$Title) $script:LastSection = $Title; $Shared.Add('section:' + $Title) }
function Set-SwSectionActivity { $Shared.Add('activity'); if ($Cfg.PseAt -eq ('activity:' + $script:LastSection)) { throw PSEEXPR } }
function Stop-SwSection { $Shared.Add('stop-section') }
function Start-SwSpinner { param($Message) $Shared.Add('spinner-start') }
function Stop-SwSpinner { $Shared.Add('spinner-stop'); if ($Cfg.PseAt -eq 'spinner') { throw PSEEXPR } }
function Clear-Host { }
function Show-SwResultFrame { param($Heading, $Details) if ($Cfg.PseAt -eq 'frame') { throw PSEEXPR }; $Shared.Add('frame') }
function Get-SwHealth { param($Now) $Shared.Add('health'); if ($Cfg.PseAt -eq 'health') { throw PSEEXPR }; $Cfg.Health }
function Get-SwHealthNow { [datetime]::new(2026, 12, 1, 10, 0, 0) }
function Test-SwAdmin { if ($Cfg.PseAt -eq 'admin') { throw PSEEXPR }; $true }
function Get-SwSystemDrive { if ($Cfg.PseAt -eq 'sysdrive') { throw PSEEXPR }; 'C:' }
function Test-SwInteractiveOutput { if ($Cfg.PseAt -eq 'console') { throw PSEEXPR }; $true }
function Test-SwOutputRedirected { $false }
function Get-SwPowerState { $Shared.Add('power'); if ($Cfg.PseAt -eq 'power') { throw PSEEXPR }; [pscustomobject]@{ Measured = $true; Reason = $null; State = 'external' } }
function Get-SwVolumeHealth { param($DriveLetter) $Shared.Add('volume'); if ($Cfg.PseAt -eq 'volume') { throw PSEEXPR }; [pscustomobject]@{ Measured = $true; Reason = $null; Present = $true; HealthStatus = $null; Health = 'Healthy' } }
function Get-SwImageHealth {
    $Shared.Add('image')
    if ($Cfg.PseAt -eq 'image') { throw PSEEXPR }
    $count = @($Shared | Where-Object { $_ -ceq 'image' }).Count
    $state = $Cfg.ImageState
    if ($count -gt 1) { $state = 'Healthy' }
    [pscustomobject]@{ Measured = $true; Reason = $null; State = $state; TimedOut = $false }
}
function Get-SwPlatformInfo { [pscustomobject]@{ SystemDirectory = 'C:\Windows\System32'; Is64BitProcess = $true; Is64BitOs = $true } }
function Set-SwDryRunMode { param([bool]$Enabled) $script:SweeprDryRunMode = $Enabled; $Shared.Add('set:' + $Enabled) }
function Invoke-SwVolumeOptimize { param($DriveLetter) $Shared.Add('optimize'); if ($Cfg.PseAt -eq 'optimize') { throw PSEEXPR } }
function Invoke-SwImageRepair { $Shared.Add('repair'); if ($Cfg.PseAt -eq 'repair') { throw PSEEXPR }; [pscustomobject]@{ RestartNeeded = $false } }
function Invoke-SwSystemFileCheck { $Shared.Add('sfc'); if ($Cfg.PseAt -eq 'sfc') { throw PSEEXPR }; [pscustomobject]@{ Started = $true; ExitCode = 0; Text = 'Windows Resource Protection did not find any integrity violations.'; Reason = $null } }
function Write-SwOperation { param($Action, $Path, $Detail) $Shared.Add('op:' + $Action + '|' + $Path + '|' + $Detail) }
function Clear-SwOptimizeInputBuffer { $Shared.Add('clear-input'); if ($Cfg.PseAt -eq 'clear-input') { throw PSEEXPR } }
function Read-Host {
    param($Prompt)
    $Shared.Add('read-host:' + [string]$Prompt)
    if ($Cfg.PseAt -eq 'ask-repair' -and [string]$Prompt -match 'Repair the system image') { throw PSEEXPR }
    if ($Cfg.PseAt -eq 'ask-sfc' -and [string]$Prompt -match 'System File Checker') { throw PSEEXPR }
    if ([string]$Prompt -match 'Repair the system image') { return $Cfg.RepairAnswer }
    $Cfg.SfcAnswer
}
'@.Replace('PSEEXPR', $script:Pse)

    function script:Get-CaseText([string]$Call, [string]$Stubs) {
        $header = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n"
        $files = @($script:Modules | ForEach-Object { P $script:CoreDir $_ }) + @($script:OptimizeScript)
        $header + (Get-LoadText $files) + $Stubs + "`ntry { `$value = $Call; `$Shared.Add('result:' + (@(`$value) -join ',')); `$Shared.Add('END') } finally { `$Shared.Add('final-mode:' + (Test-SwDryRunMode)) }`n"
    }
    function script:Get-CaseConfig([hashtable]$Settings) {
        $cfg = @{ PseAt = ''; ImageState = 'Healthy'; RepairAnswer = 'n'; SfcAnswer = 'n'; Health = (New-HealthData)
            ConfigPath = (P $TestDrive 'config'); CachePath = (P $TestDrive 'cache') }
        foreach ($key in $Settings.Keys) { $cfg[$key] = $Settings[$key] }
        $cfg
    }
    # A run that could not even start (the files do not load) is a failure of the test, never a stop.
    function script:Assert-Ran($Run) {
        if ($Run.State -cne 'Stopped' -and $Run.State -cne 'Completed') { throw ('the run in the second runspace failed: ' + $Run.State + ' ' + (@($Run.Errors) -join '; ')) }
        $Run
    }
    function script:New-IsolatedCase([string]$Call, [hashtable]$Settings = @{}) {
        Assert-Ran (Invoke-Isolated -Script (Get-CaseText $Call $script:RunStubs) -Cfg (Get-CaseConfig $Settings))
    }
    function script:Get-After([object[]]$Events, [string]$First) {
        $index = [Array]::IndexOf([string[]]@($Events), $First)
        if ($index -lt 0 -or $index + 1 -ge @($Events).Count) { return @() }
        @($Events)[($index + 1)..(@($Events).Count - 1)]
    }
}

AfterAll {
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The harness itself
# ============================================================================

Describe 'the run in a second runspace' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-10 a run without a stop completes: the marker END is there, the frame was shown, and the dry-run state ends true' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false'
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Contain 'END'
        @($run.Events) | Should -Contain 'frame'
        @($run.Events) | Should -Contain 'final-mode:True'
        @($run.Events) | Should -Contain 'result:0'
    }

    It 'OP-10 a run with the repair and the System File Checker confirmed calls both actions' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ ImageState = 'Repairable'; RepairAnswer = 'y'; SfcAnswer = 'y' }
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Contain 'repair'
        @($run.Events) | Should -Contain 'sfc'
        @($run.Events) | Should -Contain 'END'
    }
}

# ============================================================================
# A stop in any step (OP-9)
# ============================================================================

Describe 'a stop in a step of the run' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-9 a stop in <Label> reaches the caller: the run does not return, shows no error line and no frame' -ForEach $script:SeamStops {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = $Seam; ImageState = $Image; RepairAnswer = 'n'; SfcAnswer = 'n' }
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'END'
        @($run.Events) | Should -Not -Contain 'frame'
        @($run.Events | Where-Object { $_.StartsWith('error:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }

    It 'OP-9 a stop in <Label> is not an exit code: the run gives no number' -ForEach $script:SeamStops {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = $Seam; ImageState = $Image }
        @($run.Events | Where-Object { $_.StartsWith('result:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }

    It 'OP-9 a stop in the question for the repair: the question for the System File Checker is not asked, and the repair is not started' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = 'ask-repair'; ImageState = 'Repairable'; RepairAnswer = 'y'; SfcAnswer = 'y' }
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events | Where-Object { $_ -match '^read-host:.*System File Checker' }).Count | Should -Be 0
        @($run.Events) | Should -Not -Contain 'repair'
        @($run.Events) | Should -Not -Contain 'sfc'
        @($run.Events | Where-Object { $_ -match '^op:[A-Z]+\|System ' }).Count | Should -Be 0
    }

    It 'OP-9 a stop in the question for the System File Checker: it is not started, and nothing is logged for the check' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = 'ask-sfc'; SfcAnswer = 'y' }
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'sfc'
        @($run.Events | Where-Object { $_ -match '^op:[A-Z]+\|System ' }).Count | Should -Be 0
    }

    It 'OP-9 a stop in the health query is not "system check failed": there is no error line, and the sections do not start' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = 'health' }
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events | Where-Object { $_.StartsWith('section:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }

    It 'OP-6 OP-9 a stop in a section still closes the section, and the next section does not start' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = 'activity:Restart' }
        $run.State | Should -BeExactly 'Stopped'
        $events = @($run.Events)
        $events | Should -Contain 'section:Restart'
        $events | Should -Not -Contain 'section:Startup apps'
        $start = [Array]::IndexOf([string[]]$events, 'section:Restart')
        $after = @($events[($start + 1)..($events.Count - 1)])
        $after | Should -Contain 'stop-section'
        $events | Should -Not -Contain 'frame'
    }

    It 'OP-9 a stop in a preview reaches the caller too' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $true' @{ PseAt = 'image' }
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'frame'
        @($run.Events) | Should -Not -Contain 'END'
    }

    It 'OP-4 a stop in the run is not caught by the main function: it gives no error line and no result 1' {
        $call = 'Invoke-SwOptimizeMain -DryRun $false -DebugMode $false -ShowHelp $false'
        $run = New-IsolatedCase $call @{ PseAt = 'image' }
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'END'
        @($run.Events | Where-Object { $_.StartsWith('error:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
        @($run.Events | Where-Object { $_.StartsWith('result:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }

    It 'OP-4 a normal exception in the same seam is only a failed step, and the run completes with result 1 (control)' {
        $text = Get-CaseText 'Start-SwOptimizeRun -IsDryRun $false' $script:RunStubs.Replace($script:Pse, "'boom'")
        $run = Assert-Ran (Invoke-Isolated -Script $text -Cfg (Get-CaseConfig @{ PseAt = 'image' }))
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Contain 'END'
        @($run.Events) | Should -Contain 'frame'
        @($run.Events) | Should -Contain 'result:1'
    }
}

# ============================================================================
# A stop in a running action (OP-10)
# ============================================================================

Describe 'a stop in a running action' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-10 a stop in <Label> logs exactly one line FAILED with the path <Path> and the detail <Detail>' -ForEach $script:ActionStops {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = $Seam; ImageState = $Image; RepairAnswer = 'y'; SfcAnswer = 'y' }
        $run.State | Should -BeExactly 'Stopped'
        $ops = @($run.Events | Where-Object { $_.StartsWith('op:FAILED|', [System.StringComparison]::Ordinal) })
        $ops.Count | Should -Be 1
        $ops[0] | Should -BeExactly ('op:FAILED|' + $Path + '|' + $Detail)
    }

    It 'OP-10 a stop in <Label> logs no OPTIMIZED and no UNVERIFIED line' -ForEach $script:ActionStops {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = $Seam; ImageState = $Image; RepairAnswer = 'y'; SfcAnswer = 'y' }
        @($run.Events | Where-Object { $_.StartsWith('op:OPTIMIZED|' + $Path + '|', [System.StringComparison]::Ordinal) -or $_.StartsWith('op:UNVERIFIED|' + $Path + '|', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }

    It 'OP-10 a stop in <Label> ends the run: no summary, and the marker END is missing' -ForEach $script:ActionStops {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = $Seam; ImageState = $Image; RepairAnswer = 'y'; SfcAnswer = 'y' }
        @($run.Events) | Should -Not -Contain 'frame'
        @($run.Events) | Should -Not -Contain 'END'
    }

    It 'OP-10 a stop in <Label> sets the dry-run state to true again, and the spinner is stopped, in the order: state, log line, spinner' -ForEach $script:ActionStops {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = $Seam; ImageState = $Image; RepairAnswer = 'y'; SfcAnswer = 'y' }
        $events = @($run.Events)
        @($events) | Should -Contain 'final-mode:True'
        $after = @(Get-After $events $Seam)
        $after.Count | Should -BeGreaterThan 0
        $set = [Array]::IndexOf([string[]]$after, 'set:True')
        $line = -1
        for ($i = 0; $i -lt $after.Count; $i++) { if ($after[$i].StartsWith('op:FAILED', [System.StringComparison]::Ordinal)) { $line = $i; break } }
        $spinner = [Array]::IndexOf([string[]]$after, 'spinner-stop')
        $set | Should -BeGreaterOrEqual 0
        $line | Should -BeGreaterOrEqual 0
        $spinner | Should -BeGreaterOrEqual 0
        $set | Should -BeLessThan $line
        $line | Should -BeLessThan $spinner
    }

    It 'OP-10 a stop in <Label> starts nothing after it: <Later>' -ForEach $script:ActionStops {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = $Seam; ImageState = $Image; RepairAnswer = 'y'; SfcAnswer = 'y' }
        $after = @(Get-After @($run.Events) $Seam)
        foreach ($later in $Later) {
            if ($Seam -eq 'optimize' -and $later -eq 'image') { @($after | Where-Object { $_ -ceq 'image' }).Count | Should -Be 0 -Because 'Get-SwImageHealth is not called after the stop' }
            else { @($after | Where-Object { $_ -ceq $later }).Count | Should -Be 0 -Because ($later + ' does not run after the stop') }
        }
        @($after | Where-Object { $_.StartsWith('section:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }

    It 'OP-10 a stop in the image repair does not make the second check' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = 'repair'; ImageState = 'Repairable'; RepairAnswer = 'y'; SfcAnswer = 'y' }
        @($run.Events | Where-Object { $_ -ceq 'image' }).Count | Should -Be 1
    }

    It 'OP-10 a stop is not logged when no action is running: a stop in the image check writes no FAILED line' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = 'image' }
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events | Where-Object { $_.StartsWith('op:FAILED', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }

    It 'OP-10 a stop is not logged for an action that already ended: a stop in the question for the System File Checker, after the optimization, writes only the OPTIMIZED line' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $false' @{ PseAt = 'ask-sfc'; ImageState = 'Healthy' }
        $ops = @($run.Events | Where-Object { $_.StartsWith('op:', [System.StringComparison]::Ordinal) })
        $ops.Count | Should -Be 1
        $ops[0] | Should -BeExactly 'op:OPTIMIZED|C:|Optimize-Volume default action'
    }

    It 'OP-10 a preview never reaches a question, so the stop at the question does not happen: no action runs and nothing is logged' {
        $run = New-IsolatedCase 'Start-SwOptimizeRun -IsDryRun $true' @{ PseAt = 'ask-sfc' }
        $run.State | Should -BeExactly 'Completed'
        @($run.Events | Where-Object { $_.StartsWith('op:', [System.StringComparison]::Ordinal) }).Count | Should -Be 0
    }
}

# ============================================================================
# A stop in the functions of the actions and the answer (OP-9, OP-10, S-17)
# ============================================================================

Describe 'a stop in the functions of the actions' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'S-17 Read-SwOptimizeAnswer lets a stop in <Where> pass, and gives no answer' -ForEach @(
        @{ Where = 'Read-Host'; Stub = 'function Read-Host { param($Prompt) $Shared.Add(''read-host''); throw PSEEXPR }' }
        @{ Where = 'Stop-SwSpinner'; Stub = 'function Stop-SwSpinner { $Shared.Add(''spinner-stop''); throw PSEEXPR }' }
        @{ Where = 'Clear-SwOptimizeInputBuffer'; Stub = 'function Clear-SwOptimizeInputBuffer { $Shared.Add(''clear-input''); throw PSEEXPR }' }
    ) {
        $stub = $Stub.Replace('PSEEXPR', $script:Pse)
        $files = @($script:Modules | ForEach-Object { P $script:CoreDir $_ }) + @($script:OptimizeScript)
        $text = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" + (Get-LoadText $files) +
            "function Stop-SwSpinner { `$Shared.Add('spinner-stop') }`nfunction Clear-SwOptimizeInputBuffer { `$Shared.Add('clear-input') }`nfunction Read-Host { param(`$Prompt) `$Shared.Add('read-host'); 'y' }`n" +
            $stub + "`n`$answer = Read-SwOptimizeAnswer -Prompt 'Question [y/N]'`n`$Shared.Add('END')`n"
        $run = Invoke-Isolated -Script $text
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'END'
        @($run.Output).Count | Should -Be 0
    }

    It 'S-17 Read-SwOptimizeAnswer turns a normal exception of Read-Host into no (control)' {
        $files = @($script:Modules | ForEach-Object { P $script:CoreDir $_ }) + @($script:OptimizeScript)
        $text = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" + (Get-LoadText $files) +
            "function Stop-SwSpinner { }`nfunction Clear-SwOptimizeInputBuffer { }`nfunction Read-Host { param(`$Prompt) throw 'boom' }`n" +
            "`$answer = Read-SwOptimizeAnswer -Prompt 'Question [y/N]'`n`$Shared.Add('answer=' + `$answer)`n`$Shared.Add('END')`n"
        $run = Invoke-Isolated -Script $text
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Be @('answer=False', 'END')
    }

    It 'S-17 Invoke-SwVolumeOptimize lets a stop of Optimize-Volume pass, and the function does not return' {
        $files = @($script:Modules | ForEach-Object { P $script:CoreDir $_ }) + @($script:OptimizeScript)
        $text = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" + (Get-LoadText $files) +
            "`$script:SweeprDryRunMode = `$false`nfunction Optimize-Volume { [CmdletBinding()] param([string[]]`$DriveLetter) `$Shared.Add('optimize-volume'); throw " + $script:Pse + " }`n" +
            "Invoke-SwVolumeOptimize -DriveLetter 'C'`n`$Shared.Add('END')`n"
        $run = Invoke-Isolated -Script $text
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Be @('optimize-volume')
    }

    It 'S-17 Invoke-SwImageRepair lets a stop of Repair-WindowsImage pass, and the function does not return' {
        $files = @($script:Modules | ForEach-Object { P $script:CoreDir $_ }) + @($script:OptimizeScript)
        $text = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" + (Get-LoadText $files) +
            "`$script:SweeprDryRunMode = `$false`nfunction Repair-WindowsImage { [CmdletBinding()] param([switch]`$Online, [switch]`$RestoreHealth, [switch]`$NoRestart) `$Shared.Add('repair-image'); throw " + $script:Pse + " }`n" +
            "`$null = Invoke-SwImageRepair`n`$Shared.Add('END')`n"
        $run = Invoke-Isolated -Script $text
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Be @('repair-image')
    }

    It 'OP-10 Invoke-SwSystemFileCheck removes its temp file when the start is stopped, and passes the stop on' {
        $folder = New-Dir (P $TestDrive 'sfctemp')
        $saved = Save-Env @('TEMP', 'TMP', 'TMPDIR')
        try {
            Set-Env 'TEMP' $folder
            Set-Env 'TMP' $folder
            Set-Env 'TMPDIR' $folder
            $files = @($script:Modules | ForEach-Object { P $script:CoreDir $_ }) + @($script:OptimizeScript)
            $text = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" + (Get-LoadText $files) +
                "`$script:SweeprDryRunMode = `$false`nfunction Get-SwPlatformInfo { [pscustomobject]@{ SystemDirectory = 'C:\Windows\System32'; Is64BitProcess = `$true; Is64BitOs = `$true } }`n" +
                "function Start-Process { [CmdletBinding()] param(`$FilePath, `$ArgumentList, [switch]`$Wait, [switch]`$PassThru, [switch]`$NoNewWindow, `$RedirectStandardOutput) `$Shared.Add('start-process:' + [System.IO.File]::Exists([string]`$RedirectStandardOutput)); throw " + $script:Pse + " }`n" +
                "`$null = Invoke-SwSystemFileCheck`n`$Shared.Add('END')`n"
            $run = Invoke-Isolated -Script $text
            $run.State | Should -BeExactly 'Stopped'
            @($run.Events) | Should -Be @('start-process:True')
            @(Get-Names $folder).Count | Should -Be 0
        }
        finally { Restore-Env $saved }
    }

    It 'OP-10 Invoke-SwSystemFileCheck removes its temp file after a normal failure of the start too (control)' {
        $folder = New-Dir (P $TestDrive 'sfctemp2')
        $saved = Save-Env @('TEMP', 'TMP', 'TMPDIR')
        try {
            Set-Env 'TEMP' $folder
            Set-Env 'TMP' $folder
            Set-Env 'TMPDIR' $folder
            $files = @($script:Modules | ForEach-Object { P $script:CoreDir $_ }) + @($script:OptimizeScript)
            $text = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n" + (Get-LoadText $files) +
                "`$script:SweeprDryRunMode = `$false`nfunction Get-SwPlatformInfo { [pscustomobject]@{ SystemDirectory = 'C:\Windows\System32'; Is64BitProcess = `$true; Is64BitOs = `$true } }`n" +
                "function Start-Process { [CmdletBinding()] param(`$FilePath, `$ArgumentList, [switch]`$Wait, [switch]`$PassThru, [switch]`$NoNewWindow, `$RedirectStandardOutput) throw 'boom' }`n" +
                "try { `$null = Invoke-SwSystemFileCheck } catch { `$Shared.Add('threw:' + `$_.Exception.Message) }`n`$Shared.Add('END')`n"
            $run = Invoke-Isolated -Script $text
            $run.State | Should -BeExactly 'Completed'
            @($run.Events) | Should -Contain 'threw:boom'
            @(Get-Names $folder).Count | Should -Be 0
        }
        finally { Restore-Env $saved }
    }
}
