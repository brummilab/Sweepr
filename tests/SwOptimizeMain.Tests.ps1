# Sweepr - tests for the options and the frame of the optimize command: Invoke-SwOptimizeMain (order of the options, the
# decision for a preview, the environment variable), the help (Show-SwOptimizeHelp), the operations log lines of a real run, and
# the whole script in a child process with a stand-in for the health module.
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeStatus,
# SwOptimizeDrives, SwOptimizeReport, SwOptimizeImage, SwOptimizeSfc, SwOptimizeActions, SwOptimizeSummary,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: Start-SwOptimizeRun and Show-SwOptimizeHelp (for Invoke-SwOptimizeMain), and for the log and the whole
# run the seams of the command (health data, administrator, console, the three actions, the writers). Nothing real is
# queried, changed or asked. The child processes run with a stand-in health module that only gives prepared data, a data folder
# and temp folder below $TestDrive, closed input, and no way to start an action (the system drive is a hard disk, and without
# a console a hard disk is not optimized).
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    # Value of SWEEPR_DRY_RUN, the option -DryRun, the expected preview decision and the value left in the environment.
    $script:DryRunCases = @(
        @{ Label = 'not set, no option'; Env = $null; Switch = $false; Dry = $false; After = '0' }
        @{ Label = 'empty, no option'; Env = ''; Switch = $false; Dry = $false; After = '0' }
        @{ Label = '0, no option'; Env = '0'; Switch = $false; Dry = $false; After = '0' }
        @{ Label = '" 0 " with spaces, no option'; Env = ' 0 '; Switch = $false; Dry = $false; After = '0' }
        @{ Label = 'only spaces, no option'; Env = '   '; Switch = $false; Dry = $false; After = '0' }
        @{ Label = '1, no option'; Env = '1'; Switch = $false; Dry = $true; After = '1' }
        @{ Label = '" 1 " with spaces, no option'; Env = ' 1 '; Switch = $false; Dry = $true; After = '1' }
        @{ Label = 'yes, no option'; Env = 'yes'; Switch = $false; Dry = $true; After = '1' }
        @{ Label = 'true, no option'; Env = 'true'; Switch = $false; Dry = $true; After = '1' }
        @{ Label = '00, no option'; Env = '00'; Switch = $false; Dry = $true; After = '1' }
        @{ Label = 'not set, with the option'; Env = $null; Switch = $true; Dry = $true; After = '1' }
        @{ Label = '0, with the option'; Env = '0'; Switch = $true; Dry = $true; After = '1' }
        @{ Label = '1, with the option'; Env = '1'; Switch = $true; Dry = $true; After = '1' }
    )
    $script:HelpWords = @('sw optimize', '--dry-run', '--debug', '--help', 'administrator', 'interactive console', 'SSD')
    $script:ExamplePhrases = @('sw optimize', 'sw optimize --dry-run')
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
    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1', 'health.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:OptimizeScript

    # A stand-in for lib\core\health.ps1 in a fake installation: the seams of the command with prepared answers.
    # BODY is the text of Get-SwHealth; MARK writes a file when it is called.
    $script:HealthStubText = @'
$script:SWEEPR_HEALTH_LOADED = $true
function Get-SwHealthNow { [datetime]::new(2026, 12, 1, 10, 0, 0) }
function Get-SwSystemDrive { 'C:' }
function Get-SwPowerState { [pscustomobject]@{ Measured = $true; Reason = $null; State = 'external' } }
function Get-SwVolumeHealth { param([string]$DriveLetter) [pscustomobject]@{ Measured = $true; Reason = $null; Present = $true; HealthStatus = 0; Health = 'Healthy' } }
function Get-SwImageHealth { param([int]$TimeoutSeconds = 120) [pscustomobject]@{ Measured = $true; Reason = $null; State = 'Healthy'; TimedOut = $false } }
function Get-SwHealth {
    param($Now)
    [System.IO.File]::WriteAllText([System.IO.Path]::Combine($env:TEMP, 'health-called.txt'), 'called')
    BODY
}
'@
    $script:HealthStubOk = @'
[pscustomobject]@{
        IsAdmin = $false
        Disks = [pscustomobject]@{ Measured = $true; Reason = $null
            Drives = @([pscustomobject]@{ Drive = 'C:'; Label = 'System'; FileSystem = 'NTFS'; SizeBytes = [long]536870912000; FreeBytes = [long]128849018880; FreePercent = 24.0; IsSystem = $true; Health = 'Healthy'; DiskNumber = 0; DiskName = 'System HDD'; External = $false; MediaType = 'HDD'; LastOptimized = $null; OptimizedState = 'unknown' })
            PhysicalDisks = [pscustomobject]@{ Measured = $true; Reason = $null; Items = @([pscustomobject]@{ Name = 'System HDD'; DeviceId = '0'; Health = 'Healthy'; MediaType = 'HDD' }) } }
        Memory = [pscustomobject]@{ Measured = $true; Reason = $null; TotalBytes = [long]17179869184; FreeBytes = [long]6442450944; UsedBytes = [long]10737418240; UsedPercent = 62.5 }
        Uptime = [pscustomobject]@{ Measured = $true; Reason = $null; LastBoot = [datetime]::new(2026, 11, 26, 9, 0, 0); UptimeDays = 5.2 }
        Updates = [pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = [datetime]::new(2026, 11, 21); DaysSinceLastInstall = 10; Recent = @() }
        PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 0; Important = 0 }
        Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = 0; Registered = 0; Entries = @(); Missing = @() }
        Reboot = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $false; Markers = @() }
        NotMeasured = @()
        Findings = @()
    }
'@
    function script:New-StubInstall([string]$Body) {
        $install = New-FakeInstall
        $text = $script:HealthStubText.Replace('BODY', $Body)
        $null = New-Text (P $install 'lib' 'core' 'health.ps1') $text
        $install
    }
    function script:Get-Combined($Result) { ([string]$Result.Out) + "`n" + ([string]$Result.Err) }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Invoke-SwOptimizeMain (OP-2, OP-3, OP-4)
# ============================================================================

Describe 'Invoke-SwOptimizeMain' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:RunArgs = [System.Collections.Generic.List[object]]::new()
        $script:RunResult = 0
        $script:RunThrows = $null
        Mock Start-SwOptimizeRun {
            $script:Timeline.Add('run')
            $script:RunArgs.Add([pscustomobject]@{ IsDryRun = $PesterBoundParameters['IsDryRun']; Keys = @($PesterBoundParameters.Keys); EnvDuring = [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') })
            if ($null -ne $script:RunThrows) { throw $script:RunThrows }
            $script:RunResult
        }
        Mock Show-SwOptimizeHelp { $script:Timeline.Add('help') }
    }
    AfterEach { Stop-Case }

    It 'OP-2 -DebugMode and -ShowHelp: debug mode is enabled once, then the help is shown, nothing is read, the result is 0' {
        $result = Invoke-Main -DebugMode -ShowHelp
        $result | Should -Be 0
        Should -Invoke Enable-SwDebugMode -Times 1 -Exactly
        Should -Invoke Show-SwOptimizeHelp -Times 1 -Exactly
        Should -Invoke Get-SwHealth -Times 0 -Exactly
        Should -Invoke Start-SwOptimizeRun -Times 0 -Exactly
        (Get-Index 'debug') | Should -BeLessThan (Get-Index 'help')
    }

    It 'OP-2 -ShowHelp alone gives the help and 0 and leaves SWEEPR_DRY_RUN and the dry-run state alone: <Env>' -ForEach @(
        @{ Env = $null }
        @{ Env = 'abc' }
        @{ Env = '1' }
    ) {
        Set-Env 'SWEEPR_DRY_RUN' $Env
        $script:SweeprDryRunMode = $false
        (Invoke-Main -ShowHelp) | Should -Be 0
        Should -Invoke Show-SwOptimizeHelp -Times 1 -Exactly
        Should -Invoke Enable-SwDebugMode -Times 0 -Exactly
        Should -Invoke Set-SwDryRunMode -Times 0 -Exactly
        Should -Invoke Test-SwAdmin -Times 0 -Exactly
        Should -Invoke Get-SwSystemDrive -Times 0 -Exactly
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -Be $Env
        $script:SweeprDryRunMode | Should -BeFalse
    }

    It 'OP-2 -DebugMode without -ShowHelp enables debug mode once and starts the run' {
        $null = Invoke-Main -DebugMode
        Should -Invoke Enable-SwDebugMode -Times 1 -Exactly
        Should -Invoke Start-SwOptimizeRun -Times 1 -Exactly
        Should -Invoke Show-SwOptimizeHelp -Times 0 -Exactly
        (Get-Index 'debug') | Should -BeLessThan (Get-Index 'run')
    }

    It 'OP-2 without -DebugMode debug mode is not enabled' {
        $null = Invoke-Main
        Should -Invoke Enable-SwDebugMode -Times 0 -Exactly
    }

    It 'OP-2 gives the result of the run unchanged: <Result>' -ForEach @(
        @{ Result = 0 }
        @{ Result = 1 }
    ) {
        $script:RunResult = $Result
        (Invoke-Main) | Should -Be $Result
    }

    It 'OP-3 decides the preview and the environment variable: <Label>' -ForEach $script:DryRunCases {
        Set-Env 'SWEEPR_DRY_RUN' $Env
        $null = Invoke-Main -DryRun:$Switch
        Should -Invoke Start-SwOptimizeRun -Times 1 -Exactly
        $script:RunArgs[0].IsDryRun | Should -Be $Dry
        $script:RunArgs[0].IsDryRun | Should -BeOfType [bool]
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeExactly $After
    }

    It 'OP-3 sets the environment variable before the run starts' {
        Set-Env 'SWEEPR_DRY_RUN' 'yes'
        $null = Invoke-Main
        $script:RunArgs[0].EnvDuring | Should -BeExactly '1'
    }

    It 'OP-3 passes the decision as the named parameter -IsDryRun only' {
        $null = Invoke-Main
        @($script:RunArgs[0].Keys) | Should -Be @('IsDryRun')
    }

    It 'OP-4 never throws: an exception of the run gives an error line with the message and the result 1' {
        $script:RunThrows = 'boom'
        $result = Invoke-Main
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('boom') }).Count | Should -BeGreaterThan 0
    }

    It 'OP-4 the message of an exception goes through the text cleaning: no line feed reaches the writer' {
        $script:RunThrows = ('a' + [char]10 + 'b' + [char]27 + '[31m')
        $result = Invoke-Main
        $result | Should -Be 1
        foreach ($raw in @($script:RawText)) { $raw.Contains([string][char]10) | Should -BeFalse }
        foreach ($raw in @($script:RawText)) { $raw.Contains([string][char]27) | Should -BeFalse }
    }

    It 'OP-4 gives one integer and nothing else, also for a run that gives more' {
        Mock Start-SwOptimizeRun { 'noise'; 0 }
        $out = @(Invoke-SwOptimizeMain -DryRun $false -DebugMode $false -ShowHelp $false)
        $out.Count | Should -Be 1
        $out[0] | Should -BeOfType [int]
    }
}

# ============================================================================
# The help (OP-5)
# ============================================================================

Describe 'Show-SwOptimizeHelp' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        Set-Env 'SWEEPR_DATA_DIR' (P $script:Work 'nodata')
    }
    AfterEach { Stop-Case }

    It 'OP-5 gives nothing in the pipeline and leaves $LASTEXITCODE alone' {
        $global:LASTEXITCODE = 42
        $out = @(Show-SwOptimizeHelp)
        $out.Count | Should -Be 0
        $global:LASTEXITCODE | Should -Be 42
    }

    It 'OP-5 names <Word>' -ForEach @($script:HelpWords | ForEach-Object { @{ Word = $_ } }) {
        Show-SwOptimizeHelp
        (Get-AllText) | Should -Match ([regex]::Escape($Word))
    }

    It 'OP-5 shows the examples: <Phrase>' -ForEach @($script:ExamplePhrases | ForEach-Object { @{ Phrase = $_ } }) {
        Show-SwOptimizeHelp
        (Get-AllText).Contains($Phrase) | Should -BeTrue
    }

    It 'OP-5 names the short forms of the options: -d and -h' {
        Show-SwOptimizeHelp
        $text = Get-AllText
        $text | Should -Match '(?<![-\w])-d(?!\w)'
        $text | Should -Match '(?<![-\w])-h(?!\w)'
    }

    It 'OP-5 does not name a step that was removed, or a claim that was not checked' {
        Show-SwOptimizeHelp
        @(Test-ForbiddenWord (Get-AllText)).Count | Should -Be 0
    }

    It 'OP-5 names the steps: disk health, drive optimization of the system drive only, other drives, Windows Update and the 45 days, restart, startup apps, system image, System File Checker' {
        Show-SwOptimizeHelp
        $text = Get-AllText
        $text | Should -Match '(?i)disk'
        $text | Should -Match '(?i)optimi[sz]'
        $text | Should -Match '(?i)system drive'
        $text | Should -Match '(?i)windows update'
        $text | Should -Match '45'
        $text | Should -Match '(?i)restart'
        $text | Should -Match '(?i)startup'
        $text | Should -Match '(?i)system image'
        $text | Should -Match 'System File Checker'
    }

    It 'OP-5 says which steps need administrator rights, that Sweepr never asks for them, that nothing is asked without a console, and that it never restarts or changes the startup' {
        Show-SwOptimizeHelp
        $text = Get-AllText
        $text | Should -Match '(?i)administrator'
        $text | Should -Match '(?i)never'
        $text | Should -Match '(?i)redirect|task scheduler|scheduled'
        $text | Should -Match '(?i)restart'
        $text | Should -Match '(?i)startup'
    }

    It 'OP-5 writes only to the host: no operation log line, no question, no query for data, no dry-run state' {
        Show-SwOptimizeHelp
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Get-SwHealth -Times 0 -Exactly
        Should -Invoke Set-SwDryRunMode -Times 0 -Exactly
        Should -Invoke Test-SwAdmin -Times 0 -Exactly
        [System.IO.Directory]::Exists((P $script:Work 'nodata')) | Should -BeFalse
    }

    It 'OP-5 shows no control character from data, and no escape sequence of its own beyond colors' {
        Show-SwOptimizeHelp
        foreach ($raw in @($script:RawText)) { (Test-ControlChar (Remove-Ansi $raw)) | Should -BeFalse }
    }
}

# ============================================================================
# The operations log of a real run (OP-3, S-2)
# ============================================================================

Describe 'the operations log lines of the command' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase -RealLog
        Set-Env 'SWEEPR_NO_OPLOG' $null
        Set-Env '_SWEEPR_OPLOG_RUN_COMMAND' 'optimize'
        Set-Env '_SWEEPR_OPLOG_RUN_ID' '20261201100000-4242-17'
        $script:LogFile = $script:SweeprOperationsLogFile
        function script:Get-RecordLines {
            if (-not [System.IO.File]::Exists($script:LogFile)) { return @() }
            @([System.IO.File]::ReadAllLines($script:LogFile) | Where-Object { $_.StartsWith('[', [System.StringComparison]::Ordinal) })
        }
    }
    AfterEach { Stop-Case }

    It 'OP-3 S-2 a real run that optimizes writes one line in the shape of the log: time, command and run id, action, path, detail' {
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-RecordLines)
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] \[optimize run=20261201100000-4242-17\] OPTIMIZED C: \(Optimize-Volume default action\)$'
    }

    It 'OP-3 S-2 a dry run writes no log file and no line' {
        $null = Invoke-Run -DryRun $true
        [System.IO.File]::Exists($script:LogFile) | Should -BeFalse
    }

    It 'OP-3 a failed optimization is one FAILED line with the message, and round brackets of the message are square brackets' {
        $script:OptimizeThrows = 'access denied (code 5)'
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-RecordLines)
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '\] FAILED C: \(Optimize-Volume: access denied \[code 5\]\)$'
    }

    It 'OP-3 a line of the log shows the word UNVERIFIED for a result that is not recognized' {
        $script:SfcAnswer = $true
        $script:ImageSeq = @(@{ State = 'Healthy'; TimedOut = $false })
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = 'a text that says nothing known'; Reason = $null }
        $script:Power = 'battery'
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-RecordLines)
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '\] UNVERIFIED System files \(sfc /scannow exit code 0: result not recognized, see CBS\.log\)$'
    }

    It 'OP-3 with SWEEPR_NO_OPLOG=1 nothing is written' {
        Set-Env 'SWEEPR_NO_OPLOG' '1'
        $null = Invoke-Run -DryRun $false
        [System.IO.File]::Exists($script:LogFile) | Should -BeFalse
    }
}

# ============================================================================
# The whole script in a child process (OP-1, OP-3, OP-4, exit codes)
# ============================================================================

Describe 'the whole script in a child process with a stand-in health module' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:SavedEnvChild = Save-Env $script:EnvNames
    }
    AfterEach { Restore-Env $script:SavedEnvChild }

    It 'OP-3 --dry-run: the preview runs to its summary, exits 0, writes the head and the summary on standard output and nothing on standard error' {
        $install = New-StubInstall $script:HealthStubOk
        $result = Invoke-OptimizeScript -Install $install -Arguments '-DryRun'
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 0 -Because $report
        $result.Err | Should -BeExactly '' -Because $report
        $result.Out | Should -Match 'Optimize Windows' -Because $report
        $result.Out | Should -Match 'Dry Run Mode' -Because $report
        $result.Out | Should -Match 'nothing is changed' -Because $report
        $result.Out | Should -Match 'Dry run complete - no changes made' -Because $report
        $result.Out | Should -Match 'Problems found: 0' -Because $report
        $result.Out | Should -Not -Match 'Nothing to tidy' -Because $report
        @(Test-ForbiddenWord $result.Out).Count | Should -Be 0 -Because $report
    }

    It 'OP-3 SWEEPR_DRY_RUN=1 without the option gives the same preview' {
        $install = New-StubInstall $script:HealthStubOk
        $result = Invoke-OptimizeScript -Install $install -Arguments '' -Environment @{ SWEEPR_DRY_RUN = '1' }
        $result.ExitCode | Should -Be 0 -Because $result.Err
        $result.Out | Should -Match 'Dry run complete - no changes made'
    }

    It 'OP-3 SWEEPR_DRY_RUN=0 gives a real run that, without a console and with a hard disk, starts no action and ends with its summary' {
        $install = New-StubInstall $script:HealthStubOk
        $result = Invoke-OptimizeScript -Install $install -Arguments '' -Environment @{ SWEEPR_DRY_RUN = '0' }
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 0 -Because $report
        $result.Out | Should -Match 'Optimization complete' -Because $report
        $result.Out | Should -Not -Match 'Dry run complete' -Because $report
    }

    It 'OP-2 -ShowHelp does not ask the system: the health module is not called' {
        $null = New-Dir (P $TestDrive 'childtemp')
        $marker = P $TestDrive 'childtemp' 'health-called.txt'
        if ([System.IO.File]::Exists($marker)) { [System.IO.File]::Delete($marker) }
        $install = New-StubInstall $script:HealthStubOk
        $result = Invoke-OptimizeScript -Install $install -Arguments '-ShowHelp'
        $result.ExitCode | Should -Be 0 -Because $result.Err
        [System.IO.File]::Exists((P $TestDrive 'childtemp' 'health-called.txt')) | Should -BeFalse
    }

    It 'OP-7 a run asks the health module once' {
        $null = New-Dir (P $TestDrive 'childtemp')
        $marker = P $TestDrive 'childtemp' 'health-called.txt'
        if ([System.IO.File]::Exists($marker)) { [System.IO.File]::Delete($marker) }
        $install = New-StubInstall $script:HealthStubOk
        $result = Invoke-OptimizeScript -Install $install -Arguments '-DryRun'
        $result.ExitCode | Should -Be 0 -Because $result.Err
        [System.IO.File]::Exists($marker) | Should -BeTrue
    }

    It 'OP-4 a health module that throws makes the run end with exit 1, the message on the console, and the step system check in the summary' {
        $install = New-StubInstall "throw 'boom from the stand-in'"
        $result = Invoke-OptimizeScript -Install $install -Arguments '-DryRun'
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 1 -Because $report
        (Get-Combined $result) | Should -Match 'boom from the stand-in' -Because $report
        $result.Out | Should -Match 'Failed: system check' -Because $report
        $result.Out | Should -Match 'Dry run complete - no changes made' -Because $report
    }

    It 'OP-1 an exit code of the run other than 0 is the exit code of the script, and 0 is no explicit exit' {
        $okInstall = New-StubInstall $script:HealthStubOk
        (Invoke-OptimizeScript -Install $okInstall -Arguments '-DryRun').ExitCode | Should -Be 0
        $badInstall = New-StubInstall "throw 'boom'"
        (Invoke-OptimizeScript -Install $badInstall -Arguments '-DryRun').ExitCode | Should -Be 1
    }

    It 'OP-1 a run with the standard output redirected still gives the whole text on standard output and no object' {
        $install = New-StubInstall $script:HealthStubOk
        $result = Invoke-OptimizeScript -Install $install -Arguments '-DryRun'
        $lines = @(Get-OutLines $result.Out)
        $lines.Count | Should -BeGreaterThan 5
        foreach ($line in $lines) { $line | Should -Not -Match 'System\.Management\.Automation|^\s*Measured\s*:' }
    }

    It 'OP-1 the run needs no data folder: with a data folder that cannot be made the run still ends with 0' {
        $install = New-StubInstall $script:HealthStubOk
        $blocked = New-Text (P $TestDrive 'blocked-data') 'a file where the data folder should be'
        $result = Invoke-OptimizeScript -Install $install -Arguments '-DryRun' -Environment @{ SWEEPR_DATA_DIR = $blocked }
        $result.ExitCode | Should -Be 0 -Because ($result.Out + $result.Err)
    }
}
