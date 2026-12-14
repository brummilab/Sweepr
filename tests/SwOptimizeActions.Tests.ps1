# Sweepr - tests for the three actions of the optimize command and for the dry-run lock around them: Invoke-SwVolumeOptimize and
# Invoke-SwImageRepair with their own checks, the order of the dry-run state in a whole run, the local progress setting, and a
# complete preview (OP-3, OP-28, OP-35, OP-40, S-2, S-3).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeDrives, SwOptimizeReport, SwOptimizeImage, SwOptimizeSfc, SwOptimizeSummary,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: for the two actions, functions of the same name as Optimize-Volume and Repair-WindowsImage (a function
# takes precedence over the cmdlet, and the cmdlet of the storage module is not available on every host); for the command, every
# seam of the command (see SwOptimizeStatus). Nothing real is queried, changed or asked.
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    # A dry-run state or a dry-run test that does not give exactly false stops an action before it starts anything.
    $script:StopStates = @(
        @{ Label = 'the state is true'; Kind = 'state'; Value = $true }
        @{ Label = 'the state is $null'; Kind = 'state'; Value = $null }
        @{ Label = 'the state is missing'; Kind = 'missing'; Value = $null }
        @{ Label = 'the test gives $null'; Kind = 'mock'; Value = $null }
        @{ Label = 'the test gives true'; Kind = 'mock'; Value = $true }
        @{ Label = 'the test gives 0'; Kind = 'mock'; Value = 0 }
        @{ Label = 'the test gives the text False'; Kind = 'mock'; Value = 'False' }
        @{ Label = 'the test gives an empty text'; Kind = 'mock'; Value = '' }
        @{ Label = 'the test throws'; Kind = 'throw'; Value = $null }
    )
    # What Repair-WindowsImage gives, and what the function gives back as RestartNeeded.
    $script:RestartCases = @(
        @{ Label = 'true'; Result = 'object'; Value = $true; Expect = $true }
        @{ Label = 'false'; Result = 'object'; Value = $false; Expect = $false }
        @{ Label = '$null'; Result = 'object'; Value = $null; Expect = $null }
        @{ Label = 'the text True'; Result = 'object'; Value = 'True'; Expect = $null }
        @{ Label = 'the number 1'; Result = 'object'; Value = 1; Expect = $null }
        @{ Label = 'the number 0'; Result = 'object'; Value = 0; Expect = $null }
        @{ Label = 'no such property'; Result = 'noproperty'; Value = $null; Expect = $null }
        @{ Label = 'no result at all'; Result = 'nothing'; Value = $null; Expect = $null }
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

    # A state of the dry-run lock, or a dry-run test, for the case of the table StopStates.
    function script:Set-StopState([string]$Kind, $Value) {
        switch ($Kind) {
            'state' { $script:SweeprDryRunMode = $Value }
            'missing' { Remove-Variable -Name SweeprDryRunMode -Scope Script -ErrorAction SilentlyContinue }
            'mock' { $script:ModeValue = $Value; Mock Test-SwDryRunMode { $script:ModeValue } }
            'throw' { Mock Test-SwDryRunMode { throw 'state unreadable' } }
        }
    }
    function script:Get-AllFiles([string]$Folder) {
        @([System.IO.Directory]::GetFileSystemEntries($Folder, '*', [System.IO.SearchOption]::AllDirectories) | Sort-Object)
    }
    function script:Test-Summary([string]$Text) { (Get-FrameText).Contains($Text) }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Invoke-SwVolumeOptimize (OP-19, OP-35)
# ============================================================================

Describe 'Invoke-SwVolumeOptimize' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:SweeprDryRunMode = $false
        $script:OvCalls = [System.Collections.Generic.List[object]]::new()
        $script:OvThrow = $null
        $script:OvOutput = $null
        $script:OvOrder = [System.Collections.Generic.List[string]]::new()
        function script:Optimize-Volume {
            [CmdletBinding()]
            param([string[]]$DriveLetter, [switch]$Defrag, [switch]$ReTrim, [switch]$SlabConsolidate, [switch]$TierOptimize, [switch]$Analyze,
                [switch]$Normal, [switch]$AsJob, $CimSession)
            $script:OvOrder.Add('optimize')
            $script:OvCalls.Add([pscustomobject]@{ Keys = @($PSBoundParameters.Keys | Sort-Object); Letters = @($DriveLetter); Progress = [string]$ProgressPreference; ErrorAction = [string]$PSBoundParameters['ErrorAction'] })
            if ($null -ne $script:OvThrow) { throw $script:OvThrow }
            if ($null -ne $script:OvOutput) { $script:OvOutput }
        }
        Mock Write-SwOperation { $script:Ops.Add([pscustomobject]@{ Action = [string]$PesterBoundParameters['Action']; Path = ''; Detail = '' }) }
    }
    AfterEach {
        Remove-Item -Path Function:\Optimize-Volume -ErrorAction SilentlyContinue
        Stop-Case
    }

    It 'OP-19 calls Optimize-Volume once with the drive letter and -ErrorAction Stop, and no other parameter' {
        Invoke-SwVolumeOptimize -DriveLetter 'C'
        $script:OvCalls.Count | Should -Be 1
        $script:OvCalls[0].Letters | Should -Be @('C')
        $script:OvCalls[0].ErrorAction | Should -Be 'Stop'
        ($script:OvCalls[0].Keys -join ',') | Should -BeExactly 'DriveLetter,ErrorAction'
    }

    It 'OP-19 gives nothing on the pipeline, also when Optimize-Volume gives objects' {
        $script:OvOutput = @([pscustomobject]@{ Name = 'C' }, 'second object', 3)
        $out = @(Invoke-SwVolumeOptimize -DriveLetter 'C')
        $out.Count | Should -Be 0
    }

    It 'OP-19 passes a failure on, with the message' {
        $script:OvThrow = 'access denied'
        { Invoke-SwVolumeOptimize -DriveLetter 'C' } | Should -Throw '*access denied*'
        $script:OvCalls.Count | Should -Be 1
    }

    It 'OP-19 writes no log line and no text of its own' {
        Invoke-SwVolumeOptimize -DriveLetter 'C'
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        Should -Invoke Write-SwInfo -Times 0 -Exactly
        Should -Invoke Write-SwError -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
    }

    It 'OP-3 does not start Optimize-Volume when <Label>, and throws dry run: not started' -ForEach $script:StopStates {
        Set-StopState $Kind $Value
        { Invoke-SwVolumeOptimize -DriveLetter 'C' } | Should -Throw '*dry run: not started*'
        $script:OvCalls.Count | Should -Be 0
    }

    It 'OP-3 does not start Optimize-Volume in the dry-run state of a preview, and gives no other output' {
        $script:SweeprDryRunMode = $true
        $out = @()
        try { $out = @(Invoke-SwVolumeOptimize -DriveLetter 'C') } catch { $null = $_ }
        $out.Count | Should -Be 0
        $script:OvCalls.Count | Should -Be 0
    }

    It 'OP-3 asks for the dry-run state first: before anything else, and before Optimize-Volume' {
        Mock Test-SwDryRunMode { $script:OvOrder.Add('mode'); $false }
        Invoke-SwVolumeOptimize -DriveLetter 'C'
        ($script:OvOrder -join ',') | Should -BeExactly 'mode,optimize'
    }

    It 'OP-35 sets the progress setting to SilentlyContinue inside the function' {
        Invoke-SwVolumeOptimize -DriveLetter 'C'
        $script:OvCalls[0].Progress | Should -BeExactly 'SilentlyContinue'
    }

    It 'OP-35 leaves the progress setting of the caller as it was: <When>' -ForEach @(
        @{ When = 'after a run'; Throws = $false }
        @{ When = 'after a failure'; Throws = $true }
    ) {
        $saved = $global:ProgressPreference
        try {
            $global:ProgressPreference = 'Continue'
            if ($Throws) { $script:OvThrow = 'access denied' }
            try { Invoke-SwVolumeOptimize -DriveLetter 'C' } catch { $null = $_ }
            $global:ProgressPreference | Should -BeExactly 'Continue'
            $ProgressPreference | Should -BeExactly 'Continue'
        }
        finally { $global:ProgressPreference = $saved }
    }
}

# ============================================================================
# Invoke-SwImageRepair (OP-28, OP-35)
# ============================================================================

Describe 'Invoke-SwImageRepair' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:SweeprDryRunMode = $false
        $script:RwCalls = [System.Collections.Generic.List[object]]::new()
        $script:RwThrow = $null
        $script:RwKind = 'object'
        $script:RwValue = $false
        $script:RwOrder = [System.Collections.Generic.List[string]]::new()
        $script:JobStarts = 0
        function script:Repair-WindowsImage {
            [CmdletBinding()]
            param([switch]$Online, [switch]$RestoreHealth, [switch]$NoRestart, [switch]$LimitAccess, [string[]]$Source, [switch]$CheckHealth,
                [switch]$ScanHealth, [switch]$StartComponentCleanup, [switch]$ResetBase, [string]$Path)
            $script:RwOrder.Add('repair')
            $script:RwCalls.Add([pscustomobject]@{ Keys = @($PSBoundParameters.Keys | Sort-Object); Online = [bool]$Online; RestoreHealth = [bool]$RestoreHealth; NoRestart = [bool]$NoRestart
                Progress = [string]$ProgressPreference; ErrorAction = [string]$PSBoundParameters['ErrorAction'] })
            if ($null -ne $script:RwThrow) { throw $script:RwThrow }
            switch ($script:RwKind) {
                'object' { [pscustomobject]@{ ImageHealthState = 'Healthy'; RestartNeeded = $script:RwValue; LogPath = 'C:\Example\dism.log' } }
                'noproperty' { [pscustomobject]@{ ImageHealthState = 'Healthy' } }
                'nothing' { }
            }
        }
        function script:Start-Job { [CmdletBinding()] param([scriptblock]$ScriptBlock, [object[]]$ArgumentList) $script:JobStarts++ }
        Mock Invoke-SwBoundedJob { $script:JobStarts++ }
        Mock Get-SwImageHealth { $script:JobStarts++ }
        Mock Write-SwOperation { $script:Ops.Add([pscustomobject]@{ Action = [string]$PesterBoundParameters['Action']; Path = ''; Detail = '' }) }
    }
    AfterEach {
        Remove-Item -Path Function:\Repair-WindowsImage -ErrorAction SilentlyContinue
        Remove-Item -Path Function:\Start-Job -ErrorAction SilentlyContinue
        Stop-Case
    }

    It 'OP-28 calls Repair-WindowsImage once with -Online -RestoreHealth -NoRestart -ErrorAction Stop and no other parameter, so no -LimitAccess and no -Source' {
        $null = Invoke-SwImageRepair
        $script:RwCalls.Count | Should -Be 1
        $call = $script:RwCalls[0]
        $call.Online | Should -BeTrue
        $call.RestoreHealth | Should -BeTrue
        $call.NoRestart | Should -BeTrue
        $call.ErrorAction | Should -Be 'Stop'
        ($call.Keys -join ',') | Should -BeExactly 'ErrorAction,NoRestart,Online,RestoreHealth'
    }

    It 'OP-28 runs in the running process, with no time limit: no job is started and the check function is not called' {
        $null = Invoke-SwImageRepair
        $script:JobStarts | Should -Be 0
        Should -Invoke Invoke-SwBoundedJob -Times 0 -Exactly
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
    }

    It 'OP-28 gives one object with the property RestartNeeded and no other property, when the result is <Label>' -ForEach $script:RestartCases {
        $script:RwKind = $Result
        $script:RwValue = $Value
        $out = @(Invoke-SwImageRepair)
        $out.Count | Should -Be 1
        @($out[0].PSObject.Properties.Name) | Should -Be @('RestartNeeded')
        if ($null -eq $Expect) { $out[0].RestartNeeded | Should -BeNullOrEmpty; $null -eq $out[0].RestartNeeded | Should -BeTrue }
        else { $out[0].RestartNeeded | Should -BeOfType [bool]; $out[0].RestartNeeded | Should -Be $Expect }
    }

    It 'OP-28 does not give the result object of the cmdlet on the pipeline' {
        $out = @(Invoke-SwImageRepair)
        $out.Count | Should -Be 1
        $out[0].PSObject.Properties.Name | Should -Not -Contain 'ImageHealthState'
        $out[0].PSObject.Properties.Name | Should -Not -Contain 'LogPath'
    }

    It 'OP-28 passes a failure on, with the message, and gives no object' {
        $script:RwThrow = 'access denied'
        { Invoke-SwImageRepair } | Should -Throw '*access denied*'
        $script:RwCalls.Count | Should -Be 1
    }

    It 'OP-3 does not start Repair-WindowsImage when <Label>, and throws dry run: not started' -ForEach $script:StopStates {
        Set-StopState $Kind $Value
        { Invoke-SwImageRepair } | Should -Throw '*dry run: not started*'
        $script:RwCalls.Count | Should -Be 0
        $script:JobStarts | Should -Be 0
    }

    It 'OP-3 asks for the dry-run state first, before Repair-WindowsImage' {
        Mock Test-SwDryRunMode { $script:RwOrder.Add('mode'); $false }
        $null = Invoke-SwImageRepair
        ($script:RwOrder -join ',') | Should -BeExactly 'mode,repair'
    }

    It 'OP-35 sets the progress setting to SilentlyContinue inside the function' {
        $null = Invoke-SwImageRepair
        $script:RwCalls[0].Progress | Should -BeExactly 'SilentlyContinue'
    }

    It 'OP-35 leaves the progress setting of the caller as it was: <When>' -ForEach @(
        @{ When = 'after a run'; Throws = $false }
        @{ When = 'after a failure'; Throws = $true }
    ) {
        $saved = $global:ProgressPreference
        try {
            $global:ProgressPreference = 'Continue'
            if ($Throws) { $script:RwThrow = 'access denied' }
            try { $null = Invoke-SwImageRepair } catch { $null = $_ }
            $global:ProgressPreference | Should -BeExactly 'Continue'
        }
        finally { $global:ProgressPreference = $saved }
    }

    It 'OP-28 writes no log line and no text of its own' {
        $null = Invoke-SwImageRepair
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        Should -Invoke Write-SwInfo -Times 0 -Exactly
        Should -Invoke Write-SwError -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
    }
}

# ============================================================================
# The dry-run state in a whole run (OP-3)
# ============================================================================

Describe 'the dry-run state in a whole run' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:SfcAnswer = $true
        $script:RepairAnswer = $true
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false }, @{ State = 'Healthy'; TimedOut = $false })
    }
    AfterEach { Stop-Case }

    It 'OP-3 a real run with all three actions sets the state true first, then off and on around each action, and ends with true' {
        $null = Invoke-Run -DryRun $false
        $collapsed = [System.Collections.Generic.List[string]]::new()
        foreach ($mode in $script:Modes) { if ($collapsed.Count -eq 0 -or $collapsed[$collapsed.Count - 1] -ne [string]$mode) { $collapsed.Add([string]$mode) } }
        ($collapsed -join ',') | Should -BeExactly 'True,False,True,False,True,False,True'
        $script:Modes[0] | Should -BeTrue
        @($script:Modes | Where-Object { -not $_ }).Count | Should -Be 3
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-3 the first call of Set-SwDryRunMode is the first step: before the system check, the sections and every action' {
        $null = Invoke-Run -DryRun $false
        $first = Get-Index 'set:True'
        $first | Should -BeGreaterOrEqual 0
        foreach ($entry in @('health', 'section', 'optimize', 'repair', 'sfc', 'admin', 'image')) {
            $index = Get-Index $entry
            if ($index -ge 0) { $first | Should -BeLessThan $index -Because ('set:True comes before ' + $entry) }
        }
    }

    It 'OP-3 the state is set to true first even when the caller had set it to false before' {
        $script:SweeprDryRunMode = $false
        $null = Invoke-Run -DryRun $true
        $script:Modes[0] | Should -BeTrue
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-3 each action is called with the state false, and the state is set false immediately before it and true immediately after it: <Action>' -ForEach @(
        @{ Action = 'optimize:C' }
        @{ Action = 'repair' }
        @{ Action = 'sfc' }
    ) {
        $null = Invoke-Run -DryRun $false
        $index = $script:Timeline.IndexOf($Action)
        $index | Should -BeGreaterThan 0
        $script:Timeline[$index - 1] | Should -BeExactly 'set:False'
        $script:Timeline[$index + 1] | Should -BeExactly 'set:True'
    }

    It 'OP-3 an action that fails still has the state set to true after it: <Label>' -ForEach @(
        @{ Label = 'drive optimization'; Name = 'OptimizeThrows'; Entry = 'optimize:C' }
        @{ Label = 'image repair'; Name = 'RepairThrows'; Entry = 'repair' }
        @{ Label = 'system file check'; Name = 'SfcThrows'; Entry = 'sfc' }
    ) {
        Set-Variable -Name $Name -Scope Script -Value 'boom'
        $null = Invoke-Run -DryRun $false
        $index = $script:Timeline.IndexOf($Entry)
        $script:Timeline[$index - 1] | Should -BeExactly 'set:False'
        $script:Timeline[$index + 1] | Should -BeExactly 'set:True'
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-3 a preview never sets the state to false' {
        $null = Invoke-Run -DryRun $true
        $script:Modes | Should -Not -Contain $false
        Should -Invoke Set-SwDryRunMode -Times 0 -Exactly -ParameterFilter { $PesterBoundParameters.ContainsKey('Enabled') -and -not [bool]$PesterBoundParameters['Enabled'] }
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-3 a real run without a reason for an action never sets the state to false: no administrator rights' {
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        $script:Modes | Should -Not -Contain $false
    }

    It 'OP-3 a real run without a console and with a hard disk never sets the state to false' {
        $script:Interactive = $false
        $drive = Get-SystemEntry $script:Health
        $drive.MediaType = 'HDD'
        $null = Invoke-Run -DryRun $false
        $script:Modes | Should -Not -Contain $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }

    It 'OP-3 every action is called with the right arguments and nothing else: the drive letter without the colon, and no parameter for the other two' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly -ParameterFilter { $PesterBoundParameters.Count -eq 1 -and $PesterBoundParameters['DriveLetter'] -ceq 'C' }
        Should -Invoke Invoke-SwImageRepair -Times 1 -Exactly -ParameterFilter { $PesterBoundParameters.Count -eq 0 }
        Should -Invoke Invoke-SwSystemFileCheck -Times 1 -Exactly -ParameterFilter { $PesterBoundParameters.Count -eq 0 }
    }

    It 'OP-3 the actions come in the order of the sections: drive, image, files' {
        $null = Invoke-Run -DryRun $false
        (Get-Index 'optimize') | Should -BeLessThan (Get-Index 'repair')
        (Get-Index 'repair') | Should -BeLessThan (Get-Index 'sfc')
    }

    It 'OP-35 the progress setting of the caller is the same after a whole run' {
        $saved = $global:ProgressPreference
        try {
            $global:ProgressPreference = 'Continue'
            $null = Invoke-Run -DryRun $false
            $global:ProgressPreference | Should -BeExactly 'Continue'
        }
        finally { $global:ProgressPreference = $saved }
    }
}

# ============================================================================
# A whole preview (OP-40, S-2)
# ============================================================================

Describe 'a whole preview' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:SfcAnswer = $true
        $script:RepairAnswer = $true
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false }, @{ State = 'Healthy'; TimedOut = $false })
        $script:StartProcessCalls = 0
        Mock Start-Process { $script:StartProcessCalls++ }
    }
    AfterEach { Stop-Case }

    It 'OP-40 reads like a real run: the power state, the volume health and the image are read once each, as an administrator' {
        $result = Invoke-Run -DryRun $true
        $result | Should -Be 0
        Should -Invoke Get-SwHealth -Times 1 -Exactly
        Should -Invoke Get-SwPowerState -Times 1 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 1 -Exactly
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
    }

    It 'OP-40 calls none of the actions, asks nothing, and writes no log line' {
        $null = Invoke-Run -DryRun $true
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        $script:StartProcessCalls | Should -Be 0
    }

    It 'OP-40 says for each action what a real run would do' {
        $null = Invoke-Run -DryRun $true
        (Get-SectionText 'Drive optimization') | Should -Match '(?i)would optimi[sz]e C:'
        (Get-SectionText 'System image') | Should -Match '(?i)would ask whether to repair the system image'
        (Get-SectionText 'System files') | Should -Match '(?i)would offer System File Checker'
    }

    It 'OP-40 the heading says Dry run complete - no changes made, and the drive line says Would optimize: C:' {
        $null = Invoke-Run -DryRun $true
        (Get-FrameHeading) | Should -BeExactly 'Dry run complete - no changes made'
        (Test-Summary 'Would optimize: C:') | Should -BeTrue
    }

    It 'OP-40 counts the findings like a real run: a repairable image is one problem, and an important update another' {
        $script:Health.PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 2; Important = 1 }
        $null = Invoke-Run -DryRun $true
        (Get-FrameText) | Should -Match 'Problems found: 2(?!\d)'
    }

    It 'OP-40 never turns the dry-run state off, and leaves it true' {
        $null = Invoke-Run -DryRun $true
        $script:Timeline | Should -Not -Contain 'set:False'
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-40 writes no file: the folders of the case hold the same entries before and after' {
        $before = Get-AllFiles $script:Work
        $null = Invoke-Run -DryRun $true
        (Get-AllFiles $script:Work) | Should -Be $before
    }

    It 'OP-40 a preview without administrator rights reads and shows what it can, and asks and starts nothing' {
        $script:AdminValue = $false
        $result = Invoke-Run -DryRun $true
        $result | Should -Be 0
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Skipped \(admin\): drive optimization, system image, system files'
    }

    It 'OP-40 the whole preview gives exactly one integer and nothing else on the pipeline' {
        $out = @(Start-SwOptimizeRun -IsDryRun $true)
        $out.Count | Should -Be 1
        $out[0] | Should -BeOfType [int]
    }
}

Describe 'the operations log of a whole run' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase -RealLog
        $script:SfcAnswer = $true
        $script:RepairAnswer = $true
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false }, @{ State = 'Healthy'; TimedOut = $false })
        $script:StartProcessCalls = 0
        Mock Start-Process { $script:StartProcessCalls++ }
    }
    AfterEach { Stop-Case }

    It 'OP-40 writes no operations log in a preview, even when the log is switched on' {
        Set-Env 'SWEEPR_NO_OPLOG' $null
        Set-Env '_SWEEPR_OPLOG_RUN_COMMAND' 'optimize'
        Set-Env '_SWEEPR_OPLOG_RUN_ID' '20261201100000-4242-17'
        $folder = P $script:Work 'realoplog'
        $script:SweeprOperationsLogFile = P $folder 'operations.log'
        $script:SweeprOperationsLogStarted = $false
        $script:SfcAnswer = $true
        $null = Invoke-Run -DryRun $true
        [System.IO.File]::Exists($script:SweeprOperationsLogFile) | Should -BeFalse
        [System.IO.Directory]::Exists($folder) | Should -BeFalse
    }

    It 'OP-40 control: the same setup in a real run writes the operations log, so the test above can fail' {
        Set-Env 'SWEEPR_NO_OPLOG' $null
        Set-Env '_SWEEPR_OPLOG_RUN_COMMAND' 'optimize'
        Set-Env '_SWEEPR_OPLOG_RUN_ID' '20261201100000-4242-17'
        $folder = P $script:Work 'realoplog'
        $script:SweeprOperationsLogFile = P $folder 'operations.log'
        $script:SweeprOperationsLogStarted = $false
        $null = Invoke-Run -DryRun $false
        [System.IO.File]::Exists($script:SweeprOperationsLogFile) | Should -BeTrue
        (Get-FileText $script:SweeprOperationsLogFile) | Should -Match 'OPTIMIZED C:'
    }
}
