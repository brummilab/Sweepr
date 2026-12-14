# Sweepr - tests for the end of an optimize run and for steps that fail: the result frame (heading, lines, order, count of
# problems, text from data), the list of aborted steps, the exit code, an exception in a section, in the head, in the result
# frame and in the system check, and the words that never appear (OP-4, OP-9, OP-13, OP-34, OP-6).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeDrives, SwOptimizeReport, SwOptimizeImage, SwOptimizeSfc, SwOptimizeActions,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: every seam of the command (see SwOptimizeStatus). A writer that throws for one text is a stand-in
# for an unexpected exception in a section. Nothing real is queried, changed or asked.
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    # A text that makes a writer throw, and the name that the aborted step gets in the line Failed:.
    $script:SectionFailures = @(
        @{ Title = 'Disk health'; Trigger = 'System SSD'; Name = 'Disk health' }
        @{ Title = 'Windows Update'; Trigger = 'local catalog'; Name = 'Windows Update' }
        @{ Title = 'Restart'; Trigger = 'no pending restart'; Name = 'Restart' }
        @{ Title = 'Startup apps'; Trigger = 'active startup app'; Name = 'Startup apps' }
        @{ Title = 'System image'; Trigger = 'No corruption recorded'; Name = 'System image' }
        @{ Title = 'System files'; Trigger = '(?i)not run'; Name = 'System files' }
    )
    $script:AllSections = @('Disk health', 'Drive optimization', 'Windows Update', 'Restart', 'Startup apps', 'System image', 'System files')
    # Runs for the check of the words that never appear: the setup of each and a name.
    $script:WordRuns = @(
        @{ Label = 'a normal real run'; Dry = $false; Setup = 'normal' }
        @{ Label = 'a preview'; Dry = $true; Setup = 'normal' }
        @{ Label = 'a run without administrator rights'; Dry = $false; Setup = 'noadmin' }
        @{ Label = 'a run without a console'; Dry = $false; Setup = 'noconsole' }
        @{ Label = 'a run with a hard disk on battery power'; Dry = $false; Setup = 'battery' }
        @{ Label = 'a run with a repair, a restart and an unrecognized check'; Dry = $false; Setup = 'repair' }
        @{ Label = 'a run in which every action fails'; Dry = $false; Setup = 'failures' }
        @{ Label = 'a run in which the health data is missing'; Dry = $false; Setup = 'nodata' }
        @{ Label = 'a run with findings from the data'; Dry = $false; Setup = 'findings' }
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

    $script:AllSections = @('Disk health', 'Drive optimization', 'Windows Update', 'Restart', 'Startup apps', 'System image', 'System files')
    $script:GermanClean = 'Der Windows-Ressourcenschutz hat keine Integrit' + [char]0xE4 + 'tsverletzungen gefunden.'
    function script:Test-Summary([string]$Text) { (Get-FrameText).Contains($Text) }
    function script:Get-Bidi { [string]([char]0x202E) + [string]([char]0x2066) }
    function script:Test-Bidi([string]$Text) { [regex]::IsMatch($Text, '[' + [char]0x202A + '-' + [char]0x202E + [char]0x2066 + '-' + [char]0x2069 + ']') }

    # Writers that throw when the text matches the pattern; they record like the writers of the case.
    function script:Use-ThrowOnText([string]$Pattern) {
        $script:ThrowPattern = $Pattern
        Mock Write-SwInfo { if ([string]$Message -match $script:ThrowPattern) { throw 'boom' }; $script:Log.Add('INFO|' + (Remove-Ansi ([string]$Message))); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwSuccess { if ([string]$Message -match $script:ThrowPattern) { throw 'boom' }; $script:Log.Add('SUCCESS|' + (Remove-Ansi ([string]$Message))); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwWarning { if ([string]$Message -match $script:ThrowPattern) { throw 'boom' }; $script:Log.Add('WARN|' + (Remove-Ansi ([string]$Message))); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwDryRun { if ([string]$Message -match $script:ThrowPattern) { throw 'boom' }; $script:Log.Add('DRYRUN|' + (Remove-Ansi ([string]$Message))); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-Host {
            $object = ''
            if ($PesterBoundParameters.ContainsKey('Object')) { $object = (@($PesterBoundParameters['Object'] | ForEach-Object { [string]$_ }) -join ' ') }
            if ($object -match $script:ThrowPattern) { throw 'boom' }
            $script:Pending += $object
            if ($PesterBoundParameters.ContainsKey('NoNewline') -and [bool]$PesterBoundParameters['NoNewline']) { return }
            $joined = $script:Pending
            $script:Pending = ''
            $script:HostLines.Add((Remove-Ansi $joined))
            $script:Timeline.Add('TEXT|' + $joined)
        }
    }
    function script:Set-WordRun([string]$Setup) {
        $script:SfcAnswer = $false
        $script:RepairAnswer = $false
        switch ($Setup) {
            'noadmin' { $script:AdminValue = $false }
            'noconsole' { $script:Interactive = $false }
            'battery' { $script:Power = 'battery'; (Get-SystemEntry $script:Health).MediaType = 'HDD' }
            'repair' {
                $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false })
                $script:RepairAnswer = $true; $script:RepairRestart = $true
            }
            'failures' {
                $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false })
                $script:RepairAnswer = $true; $script:SfcAnswer = $true
                $script:OptimizeThrows = 'access denied'; $script:RepairThrows = 'access denied'; $script:SfcThrows = 'access denied'
            }
            'nodata' { $script:HealthThrows = 'system check failed' }
            'findings' {
                $script:FixedFindings = @((New-Finding 'DiskWarning' 'Disk Backup HDD reports Warning' 'Back up your data'), (New-Finding 'UpdatesOld' 'Last update installed 60 days ago' 'Open Windows Update'))
                $script:SfcAnswer = $true
                $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = $script:GermanClean; Reason = $null }
            }
        }
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The result frame (OP-34)
# ============================================================================

Describe 'the result frame' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-34 shows the frame once, at the end, with the heading Optimization complete in a real run' {
        $null = Invoke-Run -DryRun $false
        $script:Frames.Count | Should -Be 1
        Should -Invoke Show-SwResultFrame -Times 1 -Exactly
        (Get-FrameHeading) | Should -BeExactly 'Optimization complete'
        (Get-Index 'frame') | Should -BeGreaterThan (Get-Index 'section:System files')
    }

    It 'OP-34 shows the frame once with the heading Dry run complete - no changes made in a preview' {
        $null = Invoke-Run -DryRun $true
        $script:Frames.Count | Should -Be 1
        (Get-FrameHeading) | Should -BeExactly 'Dry run complete - no changes made'
    }

    It 'OP-34 gives the frame the parameters Heading and Details, and the details are an array of text without empty entries that are null' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Show-SwResultFrame -Times 1 -Exactly -ParameterFilter { $PesterBoundParameters.ContainsKey('Heading') -and $PesterBoundParameters.ContainsKey('Details') }
        $details = @($script:Frames[0].Details)
        $details.Count | Should -BeGreaterThan 0
        @($details | Where-Object { $null -eq $_ }).Count | Should -Be 0
        foreach ($line in $details) { $line | Should -BeOfType [string] }
    }

    It 'OP-34 always has a line Problems found: n' -ForEach @(
        @{ Label = 'a real run'; Dry = $false; Admin = $true }
        @{ Label = 'a preview'; Dry = $true; Admin = $true }
        @{ Label = 'a run without administrator rights'; Dry = $false; Admin = $false }
    ) {
        $script:AdminValue = $Admin
        $null = Invoke-Run -DryRun $Dry
        @(Get-FrameLines | Where-Object { $_ -match '^Problems found: \d+$' }).Count | Should -Be 1
    }

    It 'OP-34 the lines come in the order: the drive, the image and the files, the count, one line for each problem' {
        $script:FixedFindings = @((New-Finding 'FindingOne' 'First finding text' 'First hint'), (New-Finding 'FindingTwo' 'Second finding text' 'Second hint'))
        $script:SfcAnswer = $true
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-FrameLines)
        $find = { param([string]$Pattern) $hits = @(0..($lines.Count - 1) | Where-Object { $lines[$_] -match $Pattern }); if ($hits.Count -eq 0) { -1 } else { $hits[0] } }
        $drive = & $find '^Optimized: C:'
        $image = & $find 'System image'
        $files = & $find 'System files'
        $count = & $find '^Problems found: 2$'
        $one = & $find 'First finding text'
        $two = & $find 'Second finding text'
        $drive | Should -BeGreaterOrEqual 0
        $drive | Should -BeLessThan $image
        $image | Should -BeLessThan $files
        $files | Should -BeLessThan $count
        $count | Should -BeLessThan $one
        $one | Should -BeLessThan $two
    }

    It 'OP-34 each finding is one line with its text and its hint' {
        $script:FixedFindings = @((New-Finding 'FindingOne' 'First finding text' 'First hint'), (New-Finding 'FindingTwo' 'Second finding text' 'Second hint'))
        $null = Invoke-Run -DryRun $false
        $first = @(Get-FrameLines | Where-Object { $_ -match 'First finding text' })
        $first.Count | Should -Be 1
        $first[0] | Should -Match 'First hint'
        $second = @(Get-FrameLines | Where-Object { $_ -match 'Second finding text' })
        $second.Count | Should -Be 1
        $second[0] | Should -Match 'Second hint'
    }

    It 'OP-34 gives the image line and the files line a result: no corruption recorded, and the check result' {
        $script:SfcAnswer = $true
        $null = Invoke-Run -DryRun $false
        $frame = Get-FrameText
        $frame | Should -Match 'System image.*no corruption recorded'
        $frame | Should -Match '(?i)System files'
    }

    It 'OP-34 leaves out the image line and the files line without administrator rights, and has the line Skipped (admin) instead' {
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-FrameLines)
        @($lines | Where-Object { $_ -ceq 'Skipped (admin): drive optimization, system image, system files' }).Count | Should -Be 1
        @($lines | Where-Object { $_ -match '^System (image|files)' }).Count | Should -Be 0
        @($lines | Where-Object { $_ -match '^(Optimized|Would optimize|Not optimized):' }).Count | Should -Be 0
    }

    It 'OP-34 the drive line is the first line of the details' {
        $null = Invoke-Run -DryRun $false
        @(Get-FrameLines)[0] | Should -Match '^Optimized: C:'
    }

    It 'OP-34 counts the problems of the data, and each added problem only once' -ForEach @(
        @{ Label = 'three findings of the data'; Findings = 3; Image = 'Healthy'; Repair = $false; Expect = 3 }
        @{ Label = 'two findings and a repairable image that stays'; Findings = 2; Image = 'Repairable'; Repair = $false; Expect = 3 }
        @{ Label = 'two findings and a non-repairable image'; Findings = 2; Image = 'NonRepairable'; Repair = $false; Expect = 3 }
        @{ Label = 'no findings and a repairable image that was repaired'; Findings = 0; Image = 'Repairable'; Repair = $true; Expect = 0 }
    ) {
        $script:FixedFindings = @(1..$Findings | ForEach-Object { New-Finding ('Finding' + $_) ('Finding text ' + $_) ('Finding hint ' + $_) })
        if ($Findings -eq 0) { $script:FixedFindings = @() }
        $script:ImageSeq = @(@{ State = $Image; TimedOut = $false }, @{ State = 'Healthy'; TimedOut = $false })
        $script:RepairAnswer = $Repair
        $null = Invoke-Run -DryRun $false
        (Get-FrameText) | Should -Match ('Problems found: ' + $Expect + '(?!\d)')
        @(Get-FrameLines | Where-Object { $_ -match '^Problems found:' }).Count | Should -Be 1
    }

    It 'OP-34 does not count skipped steps, unknown values, an unverified check, optional updates or the startup number' {
        $h = $script:Health
        $h.Memory = New-Unmeasured
        $h.Uptime = New-Unmeasured
        $h.Updates = New-Unmeasured
        $h.Reboot = New-Unmeasured
        $h.PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 7; Important = 0 }
        $h.Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = 40; Registered = 40; Entries = @(1..40 | ForEach-Object { New-StartEntry ('App' + $_) }); Missing = @() }
        $script:SfcAnswer = $true
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = $script:GermanClean; Reason = $null }
        $script:Interactive = $true
        $script:ImageSeq = @(@{ State = $null; TimedOut = $false })
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-34 the count of a preview is the same as the count of a real run' {
        $script:Interactive = $true
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false })
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 4; Important = 2 }
        $null = Invoke-Run -DryRun $true
        $dry = @(Get-FrameLines | Where-Object { $_ -match '^Problems found:' })[0]
        Stop-Case
        Initialize-RunCase
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false })
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 4; Important = 2 }
        $null = Invoke-Run -DryRun $false
        $real = @(Get-FrameLines | Where-Object { $_ -match '^Problems found:' })[0]
        $dry | Should -BeExactly 'Problems found: 2'
        $real | Should -BeExactly $dry
    }

    It 'OP-13 a text in a finding is cleaned before it reaches the frame: control characters, line breaks and bidirectional marks become spaces' {
        $bidi = Get-Bidi
        $script:FixedFindings = @((New-Finding 'FindingOne' ("Disk" + [char]13 + "OK" + [char]10 + "line" + [char]9 + "tab" + $bidi + "end") ("Hint" + [char]10 + "more" + $bidi)))
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-FrameLines | Where-Object { $_ -match 'Disk' })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match 'Disk OK line tab'
        (Test-ControlChar $lines[0]) | Should -BeFalse
        (Test-Bidi $lines[0]) | Should -BeFalse
        $lines[0].Contains([string][char]10) | Should -BeFalse
        $lines[0].Contains([string][char]13) | Should -BeFalse
    }

    It 'OP-13 every line of the frame is free of control characters and bidirectional marks' {
        $script:FixedFindings = @((New-Finding 'FindingOne' ('Text' + [char]7 + 'bell') ('Hint' + [char]0x85 + 'next')))
        $null = Invoke-Run -DryRun $false
        foreach ($line in (Get-FrameLines)) {
            (Test-ControlChar $line) | Should -BeFalse
            (Test-Bidi $line) | Should -BeFalse
        }
    }
}

# ============================================================================
# Aborted steps (OP-9, OP-34, OP-6)
# ============================================================================

Describe 'aborted steps' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:SfcAnswer = $false
    }
    AfterEach { Stop-Case }

    It 'OP-9 an exception in the section <Title> shows an error line with the message, aborts that step, and the next sections still run, result 1' -ForEach $script:SectionFailures {
        Use-ThrowOnText $Trigger
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('boom') }).Count | Should -BeGreaterThan 0
        (Get-FrameText) | Should -Match ('Failed: .*' + [regex]::Escape($Name))
        foreach ($title in $script:AllSections) { (Get-Index ('section:' + $title)) | Should -BeGreaterOrEqual 0 -Because ('the section ' + $title + ' still runs') }
        $script:Frames.Count | Should -Be 1
        (Get-FrameHeading) | Should -BeExactly 'Optimization complete'
    }

    It 'OP-6 closes every section that was opened, also after an exception in <Title>' -ForEach $script:SectionFailures {
        Use-ThrowOnText $Trigger
        $null = Invoke-Run -DryRun $false
        (Get-Count 'section') | Should -Be (Get-Count 'stop-section')
        Should -Invoke Stop-SwSection -Times 7 -Exactly
    }

    It 'OP-9 an exception that Windows reports the usual way is a normal exception: the message goes through ConvertTo-SwOptimizeText, with no line break and no control character' {
        $script:OptimizeThrows = ('first' + [char]10 + 'second' + [char]13 + 'third' + [char]27 + '[31mred')
        $null = Invoke-Run -DryRun $false
        foreach ($line in (Get-LogLines 'ERROR')) {
            $line.Contains([string][char]10) | Should -BeFalse
            $line.Contains([string][char]13) | Should -BeFalse
            $line.Contains([string][char]27) | Should -BeFalse
        }
        @(Get-LogLines 'ERROR' | Where-Object { $_ -match 'first second third' }).Count | Should -BeGreaterThan 0
        foreach ($op in (Get-Ops)) { (Test-ControlChar $op.Detail) | Should -BeFalse }
    }

    It 'OP-9 a failed drive optimization: FAILED in the log, the summary Failed: drive optimization, result 1, and the later sections run' {
        $script:OptimizeThrows = 'access denied'
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        $ops = @(Get-Ops | Where-Object { $_.Path -ceq 'C:' })
        $ops.Count | Should -Be 1
        $ops[0].Action | Should -BeExactly 'FAILED'
        $ops[0].Detail | Should -BeExactly 'Optimize-Volume: access denied'
        (Get-FrameText) | Should -Match 'Failed: drive optimization'
        (Get-Index 'section:System files') | Should -BeGreaterThan 0
    }

    It 'OP-9 a seam of the drive optimization that throws (<Label>) aborts the step drive optimization, with an error line, and the later sections run' -ForEach @(
        @{ Label = 'the power state'; Seam = 'power' }
        @{ Label = 'the volume health'; Seam = 'volume' }
    ) {
        if ($Seam -eq 'power') { Mock Get-SwPowerState { throw 'power query failed' } }
        else { Mock Get-SwVolumeHealth { throw 'volume query failed' } }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_ -match 'query failed' }).Count | Should -BeGreaterThan 0
        (Get-FrameText) | Should -Match 'Failed: .*drive optimization'
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        (Get-Index 'section:Windows Update') | Should -BeGreaterThan 0
    }

    It 'OP-34 lists the aborted steps in the order in which they happened, separated by a comma and a space, in one line' {
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false }, @{ State = 'Healthy'; TimedOut = $false })
        $script:RepairAnswer = $true
        $script:SfcAnswer = $true
        $script:OptimizeThrows = 'a'
        $script:RepairThrows = 'b'
        $script:SfcThrows = 'c'
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        $lines = @(Get-FrameLines | Where-Object { $_ -match '^Failed:' })
        $lines.Count | Should -Be 1
        $lines[0] | Should -BeExactly 'Failed: drive optimization, system image repair, system files'
    }

    It 'OP-34 the line Failed: is the last line of the details' {
        $script:OptimizeThrows = 'a'
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-FrameLines)
        $lines[$lines.Count - 1] | Should -Match '^Failed:'
    }

    It 'OP-34 has no line Failed: when no step was aborted, also with problems found and with a check that was not recognized' {
        $script:FixedFindings = @((New-Finding))
        $script:SfcAnswer = $true
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = $script:GermanClean; Reason = $null }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-FrameText) | Should -Not -Match 'Failed:'
    }

    It 'OP-4 the run never throws for a normal exception: <Label>' -ForEach @(
        @{ Label = 'the system check'; Name = 'HealthThrows'; Value = 'boom' }
        @{ Label = 'the result frame'; Name = 'FrameThrows'; Value = 'boom' }
        @{ Label = 'the administrator test'; Name = 'AdminThrows'; Value = $true }
        @{ Label = 'the drive optimization'; Name = 'OptimizeThrows'; Value = 'boom' }
        @{ Label = 'the image check'; Name = 'ImageThrows'; Value = 'boom' }
    ) {
        Set-Variable -Name $Name -Scope Script -Value $Value
        { $null = Start-SwOptimizeRun -IsDryRun $false } | Should -Not -Throw
    }

    It 'OP-4 an exception in the result frame shows an error line with the message, and the result is 1' {
        $script:FrameThrows = 'boom'
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('boom') }).Count | Should -BeGreaterThan 0
        Should -Invoke Show-SwResultFrame -Times 1 -Exactly
    }

    It 'OP-4 an exception while the status line is built shows an error line, the result is 1, and the sections still run' {
        Mock Format-SwByteSize { throw 'boom' }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('boom') }).Count | Should -BeGreaterThan 0
        foreach ($title in $script:AllSections) { (Get-Index ('section:' + $title)) | Should -BeGreaterOrEqual 0 }
        $script:Frames.Count | Should -Be 1
    }
}

# ============================================================================
# The system check fails (OP-4)
# ============================================================================

Describe 'a system check that throws' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:HealthThrows = 'boom'
        $script:SfcAnswer = $false
    }
    AfterEach { Stop-Case }

    It 'OP-4 shows an error line with the message, ends with 1, and shows the frame once' {
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('boom') }).Count | Should -BeGreaterThan 0
        $script:Frames.Count | Should -Be 1
        Should -Invoke Show-SwResultFrame -Times 1 -Exactly
    }

    It 'OP-4 the summary says Not optimized: C: (disk health could not be read) and Failed: system check, and the drive is not optimized' {
        $null = Invoke-Run -DryRun $false
        $frame = Get-FrameText
        $frame | Should -Match 'Not optimized: C: \(disk health could not be read\)'
        $frame | Should -Match 'Failed: .*system check'
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }

    It 'OP-4 the image check and the question for the System File Checker still run by their rules' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
        (@($script:Questions | Where-Object { $_ -match 'System File Checker' })).Count | Should -Be 1
        Should -Invoke Get-SwHealth -Times 1 -Exactly
    }

    It 'OP-4 the status line has the not measured texts and the sections say that the data could not be read' {
        $null = Invoke-Run -DryRun $false
        $all = Get-AllText
        $all | Should -Match 'RAM not measured'
        $all | Should -Match 'Uptime not measured'
        (Get-SectionText 'Windows Update') | Should -Match 'could not be read'
        (Get-SectionText 'Restart') | Should -Match 'could not be read'
        (Get-SectionText 'Startup apps') | Should -Match 'could not be read'
    }

    It 'OP-4 every section still runs, in the order of the list' {
        $null = Invoke-Run -DryRun $false
        $positions = @($script:AllSections | ForEach-Object { Get-Index ('section:' + $_) })
        @($positions | Where-Object { $_ -lt 0 }).Count | Should -Be 0
        $positions | Should -Be @($positions | Sort-Object)
    }

    It 'OP-4 a system check that throws in a preview gives the same result and the same summary lines' {
        $result = Invoke-Run -DryRun $true
        $result | Should -Be 1
        (Get-FrameText) | Should -Match 'Failed: .*system check'
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }

    It 'OP-4 a system check that throws without administrator rights gives the lines for that case and the result 1' {
        $script:AdminValue = $false
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        (Get-FrameText) | Should -Match 'Skipped \(admin\)'
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
    }

    It 'OP-4 the message of the system check goes through ConvertTo-SwOptimizeText' {
        $script:HealthThrows = ('boom' + [char]10 + 'second' + [char]27 + '[31m')
        $null = Invoke-Run -DryRun $false
        foreach ($line in (Get-LogLines 'ERROR')) { $line.Contains([string][char]10) | Should -BeFalse }
        @(Get-LogLines 'ERROR' | Where-Object { $_ -match 'boom second' }).Count | Should -BeGreaterThan 0
    }
}

# ============================================================================
# Words that never appear (O-5, S-12)
# ============================================================================

Describe 'the words that never appear' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-34 no text of <Label> has a forbidden word' -ForEach $script:WordRuns {
        Set-WordRun $Setup
        $null = Invoke-Run -DryRun $Dry
        $all = (Get-AllText) + "`n" + (((Get-Ops) | ForEach-Object { $_.Path + ' ' + $_.Detail }) -join "`n") + "`n" + ($script:Questions -join "`n")
        @(Test-ForbiddenWord $all).Count | Should -Be 0 -Because ((Test-ForbiddenWord $all) -join ', ')
    }

    It 'OP-34 no text of <Label> has a control character, apart from the colors' -ForEach $script:WordRuns {
        Set-WordRun $Setup
        $null = Invoke-Run -DryRun $Dry
        foreach ($line in ((Get-AllText) -split "`n")) { (Test-DirtyText $line) | Should -BeFalse }
    }

    It 'OP-34 the titles of the sections are exactly the titles of the list, in a real run and in a preview' -ForEach @(
        @{ Dry = $false }
        @{ Dry = $true }
    ) {
        $null = Invoke-Run -DryRun $Dry
        ($script:Sections -join '|') | Should -BeExactly ($script:AllSections -join '|')
    }
}
