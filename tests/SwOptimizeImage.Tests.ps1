# Sweepr - tests for the section System image of the optimize command and for the questions it asks: checking the image,
# the offer to repair it with its Y/N question, the repair with its outcomes and log lines, the offer of the System File
# Checker, and Read-SwOptimizeAnswer / Clear-SwOptimizeInputBuffer (OP-25 to OP-29, S-13).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeDrives, SwOptimizeReport, SwOptimizeSfc, SwOptimizeActions, SwOptimizeSummary,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: every seam of the command (see SwOptimizeStatus). The three actions are replaced. For the tests of
# Read-SwOptimizeAnswer the seams under it (Stop-SwSpinner, Clear-SwOptimizeInputBuffer, Read-Host) are replaced and record
# their order. Nothing real is queried, changed or asked.
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    # The answers of Read-SwOptimizeAnswer: the text given by Read-Host and the result.
    $script:AnswerCases = @(
        @{ Label = 'y'; Answer = 'y'; Expect = $true }
        @{ Label = 'Y'; Answer = 'Y'; Expect = $true }
        @{ Label = 'Y with spaces around it'; Answer = ' Y '; Expect = $true }
        @{ Label = 'y with a tab and a line break around it'; Answer = ("`t" + 'y' + "`r`n"); Expect = $true }
        @{ Label = 'yes'; Answer = 'yes'; Expect = $false }
        @{ Label = 'YES'; Answer = 'YES'; Expect = $false }
        @{ Label = 'n'; Answer = 'n'; Expect = $false }
        @{ Label = 'N'; Answer = 'N'; Expect = $false }
        @{ Label = 'an empty answer'; Answer = ''; Expect = $false }
        @{ Label = 'spaces only'; Answer = '   '; Expect = $false }
        @{ Label = 'null'; Answer = $null; Expect = $false }
        @{ Label = 'y followed by a letter'; Answer = 'yy'; Expect = $false }
        @{ Label = 'a y inside other text'; Answer = 'y n'; Expect = $false }
        @{ Label = 'the digit 1'; Answer = '1'; Expect = $false }
    )
    # The flows after the repair was confirmed: what the actions give, and what the command does with it (OP-28).
    # Second: the state that the second Get-SwImageHealth gives ($null: not measured). Restart: what Invoke-SwImageRepair gives.
    $script:RepairFlows = @(
        @{ Label = 'repair throws'; Throws = 'access denied'; Restart = $false; Second = 'Healthy'; Action = 'FAILED'; Detail = 'RestoreHealth: access denied'; ImageCalls = 1; Exit = 1; Problems = 1; Failed = $true }
        @{ Label = 'restart needed'; Throws = $null; Restart = $true; Second = 'Healthy'; Action = 'UNVERIFIED'; Detail = 'RestoreHealth; restart Windows to finish'; ImageCalls = 1; Exit = 0; Problems = 2; Failed = $false }
        @{ Label = 'second check Healthy'; Throws = $null; Restart = $false; Second = 'Healthy'; Action = 'OPTIMIZED'; Detail = 'RestoreHealth; state Healthy'; ImageCalls = 2; Exit = 0; Problems = 0; Failed = $false }
        @{ Label = 'restart answer is null, second check Healthy'; Throws = $null; Restart = $null; Second = 'Healthy'; Action = 'OPTIMIZED'; Detail = 'RestoreHealth; state Healthy'; ImageCalls = 2; Exit = 0; Problems = 0; Failed = $false }
        @{ Label = 'restart answer is the text True, second check Healthy'; Throws = $null; Restart = 'True'; Second = 'Healthy'; Action = 'OPTIMIZED'; Detail = 'RestoreHealth; state Healthy'; ImageCalls = 2; Exit = 0; Problems = 0; Failed = $false }
        @{ Label = 'second check Repairable'; Throws = $null; Restart = $false; Second = 'Repairable'; Action = 'FAILED'; Detail = 'RestoreHealth; state Repairable'; ImageCalls = 2; Exit = 1; Problems = 1; Failed = $true }
        @{ Label = 'second check NonRepairable'; Throws = $null; Restart = $false; Second = 'NonRepairable'; Action = 'FAILED'; Detail = 'RestoreHealth; state NonRepairable'; ImageCalls = 2; Exit = 1; Problems = 1; Failed = $true }
        @{ Label = 'second check not measured'; Throws = $null; Restart = $false; Second = $null; Action = 'UNVERIFIED'; Detail = 'RestoreHealth; state could not be checked'; ImageCalls = 2; Exit = 0; Problems = 1; Failed = $false }
    )
    # What a console, a preview and a missing administrator do to the questions (OP-26): asks = how many questions.
    $script:AskCases = @(
        @{ Label = 'a real run with administrator and a console'; Dry = $false; Admin = $true; Console = $true; Asks = 2 }
        @{ Label = 'a preview with administrator and a console'; Dry = $true; Admin = $true; Console = $true; Asks = 0 }
        @{ Label = 'a real run with administrator and no console'; Dry = $false; Admin = $true; Console = $false; Asks = 0 }
        @{ Label = 'a preview with administrator and no console'; Dry = $true; Admin = $true; Console = $false; Asks = 0 }
        @{ Label = 'a real run without administrator and a console'; Dry = $false; Admin = $false; Console = $true; Asks = 0 }
        @{ Label = 'a preview without administrator'; Dry = $true; Admin = $false; Console = $true; Asks = 0 }
        @{ Label = 'a real run without administrator and without a console'; Dry = $false; Admin = $false; Console = $false; Asks = 0 }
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
    foreach ($module in $script:Modules) {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:OptimizeScript

    function script:Set-Image([object[]]$Sequence) { $script:ImageSeq = @($Sequence) }
    function script:New-ImageState($State, [bool]$TimedOut = $false) { @{ State = $State; TimedOut = $TimedOut } }
    # A damaged but repairable image; the second check gives $Second.
    function script:Use-Repairable($Second = 'Healthy') {
        $script:ImageSeq = @((New-ImageState 'Repairable'), (New-ImageState $Second))
        $script:RepairAnswer = $true
    }
    function script:Get-AskCount([string]$Part) { @($script:Questions | Where-Object { $_.IndexOf($Part, [System.StringComparison]::Ordinal) -ge 0 }).Count }
    # The text lines of a section before the question that contains $AskPart (or the end of the run).
    function script:Get-LinesBefore([string]$Section, [string]$AskPart) {
        $lines = [System.Collections.Generic.List[string]]::new()
        $inside = $false
        foreach ($entry in $script:Timeline) {
            if ($entry -ceq ('section:' + $Section)) { $inside = $true; continue }
            if (-not $inside) { continue }
            if ($entry -ceq 'stop-section') { break }
            if ($entry.StartsWith('ask:', [System.StringComparison]::Ordinal) -and $entry.IndexOf($AskPart, [System.StringComparison]::Ordinal) -ge 0) { break }
            if ($entry.StartsWith('TEXT|', [System.StringComparison]::Ordinal)) { $lines.Add((Remove-Ansi $entry.Substring(5))) }
        }
        $lines.ToArray()
    }
    function script:Get-AskIndex([string]$Part) {
        $found = @(0..($script:Timeline.Count - 1) | Where-Object { $script:Timeline[$_].StartsWith('ask:', [System.StringComparison]::Ordinal) -and $script:Timeline[$_].IndexOf($Part, [System.StringComparison]::Ordinal) -ge 0 })
        if ($found.Count -eq 0) { return -1 }
        $found[0]
    }
    function script:Test-Summary([string]$Text) { (Get-FrameText).Contains($Text) }
    function script:Get-OpsOf([string]$Path) { @(Get-Ops | Where-Object { $_.Path -ceq $Path }) }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Checking the image (OP-25)
# ============================================================================

Describe 'the section System image' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-25 a healthy image: the line says No corruption recorded in the system image, there is no problem, and Get-SwImageHealth is called once' {
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-SectionText 'System image') | Should -Match 'No corruption recorded in the system image'
        (Get-AllText) | Should -Not -Match '(?i)system image is healthy'
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-25 the image is checked inside the section System image, before the section System files' {
        $null = Invoke-Run -DryRun $false
        $start = Get-Index 'section:System image'
        $check = Get-Index 'image'
        $files = Get-Index 'section:System files'
        $start | Should -BeGreaterOrEqual 0
        $check | Should -BeGreaterThan $start
        $files | Should -BeGreaterThan $check
    }

    It 'OP-25 a repairable image: the line says it can be repaired, and the finding has its text and its hint' {
        Set-Image @((New-ImageState 'Repairable'))
        $script:Interactive = $false
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-SectionText 'System image') | Should -Match 'System image can be repaired'
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 1'
        $frame | Should -Match 'System image can be repaired'
        $frame | Should -Match 'Run sw optimize in an interactive console and answer y'
    }

    It 'OP-25 a non-repairable image: the line says Windows cannot repair it, the finding has its text and hint, and no repair is asked or started' {
        Set-Image @((New-ImageState 'NonRepairable'))
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-SectionText 'System image') | Should -Match 'cannot be repaired by Windows'
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 1'
        $frame | Should -Match 'System image cannot be repaired by Windows'
        $frame | Should -Match 'Reset or reinstall Windows'
        (Get-AskCount 'Repair the system image') | Should -Be 0
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
    }

    It 'OP-25 a check that reached the time limit: the line says it did not finish and to run sw optimize again later, no finding, result 0' {
        Set-Image @((New-ImageState $null $true))
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        $text = Get-SectionText 'System image'
        $text | Should -Match 'did not finish'
        $text | Should -Match 'run sw optimize again later'
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 0'
        $frame | Should -Not -Match 'Failed:'
    }

    It 'OP-25 a check that reached the time limit: no question is asked, not even for the System File Checker, and the System files section says why' {
        Set-Image @((New-ImageState $null $true))
        $null = Invoke-Run -DryRun $false
        $script:Questions.Count | Should -Be 0
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
        @(Get-SectionLines 'System files').Count | Should -BeGreaterThan 0
    }

    It 'OP-25 a check that could not be done for another reason: the line says Could not check the system image, no finding, no abort' {
        Set-Image @((New-ImageState $null $false))
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-SectionText 'System image') | Should -Match 'Could not check the system image'
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 0'
        $frame | Should -Not -Match 'Failed:'
    }

    It 'OP-25 a check that could not be done is not the time limit: the line does not say it did not finish' {
        Set-Image @((New-ImageState $null $false))
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System image') | Should -Not -Match 'did not finish'
    }

    It 'OP-25 a check that could not be done still offers the System File Checker' {
        Set-Image @((New-ImageState $null $false))
        $null = Invoke-Run -DryRun $false
        (Get-AskCount 'System File Checker') | Should -Be 1
    }

    It 'OP-25 a check that could not be done in a 32-bit process on 64-bit Windows: the line has start a 64-bit PowerShell' {
        Set-Image @((New-ImageState $null $false))
        $script:Is64Process = $false
        $script:Is64Os = $true
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System image') | Should -Match '64-bit PowerShell'
        (Get-AskCount 'System File Checker') | Should -Be 1
    }

    It 'OP-25 a check that could not be done with <Label>: the line has no hint about a 64-bit PowerShell' -ForEach @(
        @{ Label = 'a 64-bit process on 64-bit Windows'; Process = $true; Os = $true }
        @{ Label = 'a 32-bit process on 32-bit Windows'; Process = $false; Os = $false }
        @{ Label = 'a 64-bit process on 32-bit Windows'; Process = $true; Os = $false }
    ) {
        Set-Image @((New-ImageState $null $false))
        $script:Is64Process = $Process
        $script:Is64Os = $Os
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System image') | Should -Not -Match '64-bit PowerShell'
    }

    It 'OP-25 a healthy image in a 32-bit process on 64-bit Windows: no hint about a 64-bit PowerShell' {
        $script:Is64Process = $false
        $script:Is64Os = $true
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System image') | Should -Not -Match '64-bit PowerShell'
    }

    It 'OP-25 a throwing Get-SwImageHealth is one aborted step: an error line, Failed with the section title, result 1, and the next section still runs' {
        $script:ImageThrows = 'image query failed'
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        @(Get-LogLines 'ERROR' | Where-Object { $_ -match 'image query failed' }).Count | Should -BeGreaterThan 0
        (Get-FrameText) | Should -Match '(?i)Failed: .*System image'
        (Get-Index 'section:System files') | Should -BeGreaterThan 0
    }

    It 'OP-25 without administrator rights the image is not read, no question is asked, and the section says that it needs administrator rights' {
        $script:AdminValue = $false
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Get-SwPlatformInfo -Times 0 -Exactly
        $script:Questions.Count | Should -Be 0
        (Get-SectionText 'System image') | Should -Match '(?i)administrator'
    }

    It 'OP-25 a preview with administrator rights reads the image once, because reading changes nothing' {
        $result = Invoke-Run -DryRun $true
        $result | Should -Be 0
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
        (Get-SectionText 'System image') | Should -Match 'No corruption recorded in the system image'
    }

    It 'OP-25 a run without a console reads the image once and gives the same lines' {
        $script:Interactive = $false
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
        (Get-SectionText 'System image') | Should -Match 'No corruption recorded in the system image'
    }

    It 'OP-25 the platform is read only when a result needs it: a healthy image and a declined System File Checker do not read it' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwPlatformInfo -Times 0 -Exactly
    }

    It 'OP-25 the section sets an activity, so the report never says that there was nothing to tidy' {
        $null = Invoke-Run -DryRun $false
        $start = Get-Index 'section:System image'
        $stop = $script:Timeline.IndexOf('stop-section', $start)
        $inside = @($script:Timeline.GetRange($start, $stop - $start))
        @($inside | Where-Object { $_ -ceq 'activity' }).Count | Should -BeGreaterThan 0
    }
}

# ============================================================================
# The questions (OP-26, OP-27, OP-29, S-13)
# ============================================================================

Describe 'the questions of the command' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-26 asks <Asks> question(s) in <Label>' -ForEach $script:AskCases {
        Use-Repairable
        $script:SfcAnswer = $false
        $script:AdminValue = $Admin
        $script:Interactive = $Console
        $null = Invoke-Run -DryRun $Dry
        $script:Questions.Count | Should -Be $Asks
        Should -Invoke Read-SwOptimizeAnswer -Times $Asks -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
    }

    It 'S-13 never asks without a console, in a preview or without administrator rights, whatever the answers would be' -ForEach @(
        @{ Dry = $true; Admin = $true; Console = $true }
        @{ Dry = $false; Admin = $true; Console = $false }
        @{ Dry = $false; Admin = $false; Console = $true }
    ) {
        Use-Repairable
        $script:SfcAnswer = $true
        $script:AdminValue = $Admin
        $script:Interactive = $Console
        $null = Invoke-Run -DryRun $Dry
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
    }

    It 'OP-26 the answer to the first test of the console holds for the whole run: a console that goes away later does not stop the questions' {
        Use-Repairable
        $script:InteractiveSeq = @($true, $false, $false, $false, $false)
        $null = Invoke-Run -DryRun $false
        Should -Invoke Read-SwOptimizeAnswer -Times 2 -Exactly
    }

    It 'OP-26 the answer to the first test of the console holds for the whole run: a console that appears later does not start the questions' {
        Use-Repairable
        $script:InteractiveSeq = @($false, $true, $true, $true, $true)
        $null = Invoke-Run -DryRun $false
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
    }

    It 'OP-27 the question for the repair has the words Repair the system image, Windows Update, 30 minutes and [y/N]' {
        Use-Repairable
        $null = Invoke-Run -DryRun $false
        $question = @($script:Questions | Where-Object { $_ -match 'Repair the system image' })
        $question.Count | Should -Be 1
        $plain = Remove-Ansi $question[0]
        $plain | Should -Match 'Windows Update'
        $plain | Should -Match '30 minutes'
        $plain.Contains('[y/N]') | Should -BeTrue
    }

    It 'OP-29 the question for the System File Checker has the words System File Checker, minutes and [y/N]' {
        $null = Invoke-Run -DryRun $false
        $question = @($script:Questions | Where-Object { $_ -match 'System File Checker' })
        $question.Count | Should -Be 1
        $plain = Remove-Ansi $question[0]
        $plain | Should -Match 'minutes'
        $plain.Contains('[y/N]') | Should -BeTrue
    }

    It 'OP-26 asks the repair question in the section System image and the System File Checker question in the section System files' {
        Use-Repairable
        $null = Invoke-Run -DryRun $false
        $repairAsk = Get-AskIndex 'Repair the system image'
        $sfcAsk = Get-AskIndex 'System File Checker'
        $imageSection = Get-Index 'section:System image'
        $filesSection = Get-Index 'section:System files'
        $repairAsk | Should -BeGreaterThan $imageSection
        $repairAsk | Should -BeLessThan $filesSection
        $sfcAsk | Should -BeGreaterThan $filesSection
    }

    It 'OP-27 an answer of no: a line says the image was not repaired, no repair is started, the finding stays and the count has it' {
        Use-Repairable
        $script:RepairAnswer = $false
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-SectionText 'System image') | Should -Match '(?i)not repaired'
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        @(Get-OpsOf 'System image').Count | Should -Be 0
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 1'
        $frame | Should -Match 'System image can be repaired'
    }

    It 'OP-29 an answer of no to the System File Checker: a line says it was not run, nothing is started or logged' {
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-SectionText 'System files') | Should -Match '(?i)not run'
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
        @(Get-OpsOf 'System files').Count | Should -Be 0
    }

    It 'OP-26 a preview says what a real run would ask: would ask whether to repair the system image, and would offer System File Checker' {
        Use-Repairable
        $null = Invoke-Run -DryRun $true
        (Get-SectionText 'System image') | Should -Match '(?i)would ask whether to repair the system image'
        (Get-SectionText 'System files') | Should -Match '(?i)would offer System File Checker'
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }

    It 'OP-26 a preview with a healthy image does not say that it would ask for a repair' {
        $null = Invoke-Run -DryRun $true
        (Get-SectionText 'System image') | Should -Not -Match '(?i)would ask'
        (Get-SectionText 'System files') | Should -Match '(?i)would offer System File Checker'
    }

    It 'OP-26 without a console the sections say not offered: no interactive console, for the repair and for the System File Checker' {
        Use-Repairable
        $script:Interactive = $false
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System image') | Should -Match 'not offered: no interactive console'
        (Get-SectionText 'System files') | Should -Match 'not offered: no interactive console'
        $script:Questions.Count | Should -Be 0
    }

    It 'OP-41 a preview without a console says not offered, not would ask, because a real run under the same conditions would not ask' {
        Use-Repairable
        $script:Interactive = $false
        $null = Invoke-Run -DryRun $true
        (Get-SectionText 'System image') | Should -Match 'not offered: no interactive console'
        (Get-SectionText 'System image') | Should -Not -Match '(?i)would ask'
        (Get-SectionText 'System files') | Should -Not -Match '(?i)would offer'
    }

    It 'OP-28 a repairable image without a console: no question, no repair, the finding is counted, result 0' {
        Use-Repairable
        $script:Interactive = $false
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Problems found: 1'
    }

    It 'OP-28 a preview with a repairable image: no question and no repair, the finding is counted' {
        Use-Repairable
        $result = Invoke-Run -DryRun $true
        $result | Should -Be 0
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        (Get-FrameText) | Should -Match 'Problems found: 1'
    }
}

# ============================================================================
# The repair (OP-28)
# ============================================================================

Describe 'the repair of the system image' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-28 after a confirmed repair (<Label>) the command logs <Action> with the path System image and the detail <Detail>' -ForEach $script:RepairFlows {
        $script:ImageSeq = @((New-ImageState 'Repairable'), (New-ImageState $Second))
        $script:RepairAnswer = $true
        $script:RepairThrows = $Throws
        $script:RepairRestart = $Restart
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwImageRepair -Times 1 -Exactly
        $ops = @(Get-OpsOf 'System image')
        $ops.Count | Should -Be 1
        $ops[0].Action | Should -BeExactly $Action
        $ops[0].Detail | Should -BeExactly $Detail
    }

    It 'OP-28 after a confirmed repair (<Label>) the image is read <ImageCalls> time(s), the result is <Exit> and the count is <Problems>' -ForEach $script:RepairFlows {
        $script:ImageSeq = @((New-ImageState 'Repairable'), (New-ImageState $Second))
        $script:RepairAnswer = $true
        $script:RepairThrows = $Throws
        $script:RepairRestart = $Restart
        $result = Invoke-Run -DryRun $false
        $result | Should -Be $Exit
        Should -Invoke Get-SwImageHealth -Times $ImageCalls -Exactly
        (Get-FrameText) | Should -Match ('Problems found: ' + $Problems + '(?!\d)')
        if ($Failed) { (Get-FrameText) | Should -Match 'Failed: .*system image repair' }
        else { (Get-FrameText) | Should -Not -Match 'Failed:' }
    }

    It 'OP-28 a repair that throws shows an error line with the message' {
        Use-Repairable
        $script:RepairThrows = 'access denied'
        $null = Invoke-Run -DryRun $false
        @(Get-LogLines 'ERROR' | Where-Object { $_ -match 'access denied' }).Count | Should -BeGreaterThan 0
    }

    It 'OP-28 a repair that throws still lets the System File Checker be offered, once, and the offer comes after the repair' {
        Use-Repairable
        $script:RepairThrows = 'access denied'
        $script:SfcAnswer = $true
        $null = Invoke-Run -DryRun $false
        (Get-AskCount 'System File Checker') | Should -Be 1
        Should -Invoke Invoke-SwSystemFileCheck -Times 1 -Exactly
        (Get-Index 'repair') | Should -BeLessThan (Get-Index 'sfc')
    }

    It 'OP-28 after a repair the second check is made after the repair, not before it' {
        Use-Repairable
        $null = Invoke-Run -DryRun $false
        $repair = Get-Index 'repair'
        (Get-Index 'image' 0) | Should -BeLessThan $repair
        (Get-Index 'image' 1) | Should -BeGreaterThan $repair
    }

    It 'OP-28 a repair that finished with the state Healthy shows a success line and no problem' {
        Use-Repairable
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        @(Get-LogLines 'SUCCESS').Count | Should -BeGreaterThan 0
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 0'
        $frame | Should -Not -Match 'System image can be repaired'
    }

    It 'OP-28 a repair that left a repairable image keeps the finding ImageRepairable and does not add ImageNonRepairable' {
        Use-Repairable 'Repairable'
        $null = Invoke-Run -DryRun $false
        $frame = Get-FrameText
        $frame | Should -Match 'System image can be repaired'
        $frame | Should -Not -Match 'cannot be repaired by Windows'
    }

    It 'OP-28 a repair that left a non-repairable image replaces the finding: the second state applies' {
        Use-Repairable 'NonRepairable'
        $null = Invoke-Run -DryRun $false
        $frame = Get-FrameText
        $frame | Should -Match 'System image cannot be repaired by Windows'
        $frame | Should -Not -Match 'System image can be repaired'
        $frame | Should -Match 'Problems found: 1(?!\d)'
    }

    It 'OP-28 a repair that finished but could not be checked shows the line repair finished; state could not be checked' {
        Use-Repairable $null
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System image') | Should -Match 'repair finished; state could not be checked'
    }

    It 'OP-28 a repair that needs a restart shows the line with restart Windows to finish the repair, and nothing else repairs or restarts' {
        Use-Repairable
        $script:RepairRestart = $true
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Get-AllText) | Should -Match 'restart Windows to finish the repair'
        Should -Invoke Invoke-SwImageRepair -Times 1 -Exactly
        Should -Invoke Get-SwImageHealth -Times 1 -Exactly
    }

    It 'OP-28 a repair that needs a restart makes no System File Checker offer and says why in the System files section' {
        Use-Repairable
        $script:RepairRestart = $true
        $script:SfcAnswer = $true
        $null = Invoke-Run -DryRun $false
        (Get-AskCount 'System File Checker') | Should -Be 0
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
        @(Get-SectionLines 'System files').Count | Should -BeGreaterThan 0
        (Get-AskCount 'Repair the system image') | Should -Be 1
    }

    It 'OP-28 a repair that needs a restart adds the finding RestartPending exactly once, with its text and hint' {
        Use-Repairable
        $script:RepairRestart = $true
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-FrameLines | Where-Object { $_ -match 'Restart pending' })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match 'Restart Windows'
        (Get-FrameText) | Should -Match 'Problems found: 2(?!\d)'
    }

    It 'OP-28 a repair that needs a restart does not add the finding RestartPending twice when the health data already has it' {
        Use-Repairable
        $script:RepairRestart = $true
        $script:Health.Reboot = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $true; Markers = @('CBS') }
        $null = Invoke-Run -DryRun $false
        @(Get-FrameLines | Where-Object { $_ -match 'Restart pending' }).Count | Should -Be 1
        (Get-FrameText) | Should -Match 'Problems found: 2(?!\d)'
    }

    It 'OP-28 a repair that needs a restart does not add the finding RestartPending when the repair did not ask for a restart' {
        Use-Repairable
        $null = Invoke-Run -DryRun $false
        @(Get-FrameLines | Where-Object { $_ -match 'Restart pending' }).Count | Should -Be 0
    }

    It 'OP-28 the repair is called once, with the spinner started before it and stopped after it' {
        Use-Repairable
        $null = Invoke-Run -DryRun $false
        $repair = Get-Index 'repair'
        $before = @(0..($repair - 1) | Where-Object { $script:Timeline[$_].StartsWith('spinner-start', [System.StringComparison]::Ordinal) })
        $before.Count | Should -BeGreaterThan 0
        $after = @(($repair + 1)..($script:Timeline.Count - 1) | Where-Object { $script:Timeline[$_] -ceq 'spinner-stop' })
        $after.Count | Should -BeGreaterThan 0
    }

    It 'OP-3 the repair runs with the dry-run state off, set off immediately before it and on again immediately after it' {
        Use-Repairable
        $null = Invoke-Run -DryRun $false
        $script:RepairCalls.Count | Should -Be 1
        $script:RepairCalls[0].DryMode | Should -BeFalse
        $repair = Get-Index 'repair'
        $script:Timeline[$repair - 1] | Should -BeExactly 'set:False'
        $script:Timeline[$repair + 1] | Should -BeExactly 'set:True'
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-28 the state of the repair is not taken from its result: a result with a state field Healthy does not replace the second check' {
        Use-Repairable 'NonRepairable'
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwImageHealth -Times 2 -Exactly
        (Get-OpsOf 'System image')[0].Action | Should -BeExactly 'FAILED'
    }

    It 'OP-28 a repair writes exactly one log line and nothing for the questions' {
        Use-Repairable
        $null = Invoke-Run -DryRun $false
        @(Get-Ops | Where-Object { $_.Path -ceq 'System image' }).Count | Should -Be 1
    }

    It 'OP-29 after <Label> the System File Checker is offered once, and a line before the question says that it usually cannot repair files while the system image is damaged' -ForEach @(
        @{ Label = 'a non-repairable image'; Sequence = @(@{ State = 'NonRepairable'; TimedOut = $false }); Repair = $false; Throws = $null }
        @{ Label = 'a declined repair'; Sequence = @(@{ State = 'Repairable'; TimedOut = $false }); Repair = $false; Throws = $null }
        @{ Label = 'a failed repair'; Sequence = @(@{ State = 'Repairable'; TimedOut = $false }); Repair = $true; Throws = 'access denied' }
    ) {
        $script:ImageSeq = $Sequence
        $script:RepairAnswer = $Repair
        $script:RepairThrows = $Throws
        $null = Invoke-Run -DryRun $false
        (Get-AskCount 'System File Checker') | Should -Be 1
        $before = (Get-LinesBefore 'System files' 'System File Checker') -join "`n"
        $before | Should -Match '(?i)(damaged|corrupt)'
        $before | Should -Match '(?i)(System File Checker|SFC)'
    }

    It 'OP-29 after <Label> the System File Checker offer has no such line before the question' -ForEach @(
        @{ Label = 'a healthy image'; Sequence = @(@{ State = 'Healthy'; TimedOut = $false }); Repair = $false }
        @{ Label = 'a repair that gave a healthy image'; Sequence = @(@{ State = 'Repairable'; TimedOut = $false }, @{ State = 'Healthy'; TimedOut = $false }); Repair = $true }
    ) {
        $script:ImageSeq = $Sequence
        $script:RepairAnswer = $Repair
        $null = Invoke-Run -DryRun $false
        (Get-AskCount 'System File Checker') | Should -Be 1
        $before = (Get-LinesBefore 'System files' 'System File Checker') -join "`n"
        $before | Should -Not -Match '(?i)(damaged|corrupt)'
    }

    It 'OP-29 a confirmed System File Checker offer after a non-repairable image starts the check once' {
        $script:ImageSeq = @((New-ImageState 'NonRepairable'))
        $script:SfcAnswer = $true
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwSystemFileCheck -Times 1 -Exactly
    }

    It 'OP-29 a failed repair and a confirmed System File Checker offer: the summary has Failed: system image repair' {
        Use-Repairable
        $script:RepairThrows = 'access denied'
        $script:SfcAnswer = $true
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        (Get-FrameText) | Should -Match 'Failed: .*system image repair'
    }
}

# ============================================================================
# Read-SwOptimizeAnswer and Clear-SwOptimizeInputBuffer (OP-26)
# ============================================================================

Describe 'Read-SwOptimizeAnswer' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase -RealAnswer
        $script:NextAnswer = $null
        $script:AnswerThrows = $null
        $script:ReadHostArgs = $null
        Mock Read-Host {
            $script:Timeline.Add('read-host:' + [string]$PesterBoundParameters['Prompt'])
            $script:ReadHostArgs = @($PesterBoundParameters.Keys)
            if ($null -ne $script:AnswerThrows) { throw $script:AnswerThrows }
            $script:NextAnswer
        }
    }
    AfterEach { Stop-Case }

    It 'OP-26 gives <Expect> for the answer: <Label>' -ForEach $script:AnswerCases {
        $script:NextAnswer = $Answer
        $out = @(Read-SwOptimizeAnswer -Prompt 'Question [y/N]')
        $out.Count | Should -Be 1
        $out[0] | Should -BeOfType [bool]
        $out[0] | Should -Be $Expect
    }

    It 'OP-26 gives no for a Read-Host that throws a normal exception, and writes nothing to the pipeline besides the answer' -ForEach @(
        @{ Label = 'a plain error'; Thrown = 'boom' }
        @{ Label = 'an invalid operation'; Thrown = [System.InvalidOperationException]::new('not interactive') }
        @{ Label = 'a host that cannot read'; Thrown = [System.NotSupportedException]::new('no input') }
    ) {
        $script:AnswerThrows = $Thrown
        $out = @(Read-SwOptimizeAnswer -Prompt 'Question [y/N]')
        $out.Count | Should -Be 1
        $out[0] | Should -BeOfType [bool]
        $out[0] | Should -BeFalse
    }

    It 'OP-26 calls Stop-SwSpinner, then Clear-SwOptimizeInputBuffer, then Read-Host, and nothing is written between them' {
        $script:NextAnswer = 'y'
        $null = Read-SwOptimizeAnswer -Prompt 'Question [y/N]'
        $relevant = @($script:Timeline | Where-Object { $_ -ceq 'spinner-stop' -or $_ -ceq 'clear-input' -or $_.StartsWith('read-host:', [System.StringComparison]::Ordinal) -or $_.StartsWith('TEXT|', [System.StringComparison]::Ordinal) -or $_.StartsWith('spinner-start', [System.StringComparison]::Ordinal) })
        ($relevant -join '|') | Should -BeExactly 'spinner-stop|clear-input|read-host:Question [y/N]'
    }

    It 'OP-26 stops the spinner exactly once and does not start it again' {
        $script:NextAnswer = 'n'
        $null = Read-SwOptimizeAnswer -Prompt 'Question [y/N]'
        Should -Invoke Stop-SwSpinner -Times 1 -Exactly
        Should -Invoke Start-SwSpinner -Times 0 -Exactly
        Should -Invoke Clear-SwOptimizeInputBuffer -Times 1 -Exactly
        Should -Invoke Read-Host -Times 1 -Exactly
    }

    It 'OP-26 gives the question to Read-Host as its only argument, unchanged' {
        $script:NextAnswer = 'y'
        $null = Read-SwOptimizeAnswer -Prompt 'Repair the system image? [y/N]'
        $script:ReadHostArgs | Should -Be @('Prompt')
        Should -Invoke Read-Host -Times 1 -Exactly -ParameterFilter { $Prompt -ceq 'Repair the system image? [y/N]' }
    }

    It 'OP-26 writes no line of its own with any writer of the log module' {
        $script:NextAnswer = 'y'
        $null = Read-SwOptimizeAnswer -Prompt 'Question [y/N]'
        Should -Invoke Write-SwInfo -Times 0 -Exactly
        Should -Invoke Write-SwWarning -Times 0 -Exactly
        Should -Invoke Write-SwError -Times 0 -Exactly
        Should -Invoke Write-SwSuccess -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
    }

    It 'OP-26 a question is asked again with the same order each time' {
        $script:NextAnswer = 'n'
        $null = Read-SwOptimizeAnswer -Prompt 'First [y/N]'
        $null = Read-SwOptimizeAnswer -Prompt 'Second [y/N]'
        $relevant = @($script:Timeline | Where-Object { $_ -ceq 'spinner-stop' -or $_ -ceq 'clear-input' -or $_.StartsWith('read-host:', [System.StringComparison]::Ordinal) })
        ($relevant -join '|') | Should -BeExactly 'spinner-stop|clear-input|read-host:First [y/N]|spinner-stop|clear-input|read-host:Second [y/N]'
    }

    It 'OP-26 a prompt that contains square brackets and a percent sign reaches Read-Host unchanged' {
        $script:NextAnswer = 'y'
        $null = Read-SwOptimizeAnswer -Prompt 'Repair 100% [y/N] now?'
        Should -Invoke Read-Host -Times 1 -Exactly -ParameterFilter { $Prompt -ceq 'Repair 100% [y/N] now?' }
    }
}

Describe 'Clear-SwOptimizeInputBuffer' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'OP-26 is defined as a function without parameters' {
        Assert-Defined @('Clear-SwOptimizeInputBuffer')
        $command = Get-Command -Name Clear-SwOptimizeInputBuffer -CommandType Function
        @($command.Parameters.Keys | Where-Object { $_ -notin @('Verbose', 'Debug', 'ErrorAction', 'WarningAction', 'InformationAction', 'ErrorVariable', 'WarningVariable', 'InformationVariable', 'OutVariable', 'OutBuffer', 'PipelineVariable', 'ProgressAction') }).Count | Should -Be 0
    }

    It 'OP-26 reads at most 1000 waiting keys: the function has the limit 1000' {
        $ast = (Get-Command -Name Clear-SwOptimizeInputBuffer -CommandType Function).ScriptBlock.Ast
        $numbers = @($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.ConstantExpressionAst] -and $node.Value -is [int] }, $true) | ForEach-Object { $_.Value })
        $numbers | Should -Contain 1000
    }

    It 'OP-26 gives nothing, does not throw and does not block when the input is redirected (no console)' {
        $text = (Get-LoadText ($script:Modules | ForEach-Object { P $script:CoreDir $_ })) + '. ' + (ConvertTo-TestLiteral $script:OptimizeScript) + "`n" +
            '$out = @(Clear-SwOptimizeInputBuffer); "count=" + $out.Count; "done"' + "`n"
        $run = Invoke-ChildPowerShell -Script $text
        $run.Out | Should -Match 'count=0'
        $run.Out | Should -Match 'done'
        $run.Err | Should -BeNullOrEmpty
    }
}
