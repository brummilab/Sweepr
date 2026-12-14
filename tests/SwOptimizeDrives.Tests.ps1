# Sweepr - tests for disk health and drive optimization in the optimize command: the lines of the section Disk health, the
# decision for the system drive (Get-SwOptimizeDecision and how the command uses it), the other drives with their date, the
# optimization itself, the dry-run state around it, and the behavior without a console (OP-14 to OP-19, OP-41, S-4).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeReport, SwOptimizeImage, SwOptimizeSfc, SwOptimizeActions, SwOptimizeSummary,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: every seam of the command (see SwOptimizeStatus). The three actions are replaced; nothing real is
# queried, changed or asked. Get-SwOptimizeDecision is a pure function and is called directly.
#
# Platform notes:
#   - No test needs real Windows.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:DecisionBase = @{ IsAdmin = $true; SystemDrive = 'C:'; DiskHealth = 'Healthy'; Interactive = $true; MediaType = 'HDD'; Power = 'external'; VolumeHealth = 'Healthy' }
    # Changes to the base values, and the reason that the first check that fails gives.
    $script:DecisionCases = @(
        @{ Label = 'no administrator'; Change = @{ IsAdmin = $false }; Reason = 'admin' }
        @{ Label = 'an empty system drive'; Change = @{ SystemDrive = '' }; Reason = 'system-drive' }
        @{ Label = 'a system drive of $null'; Change = @{ SystemDrive = $null }; Reason = 'system-drive' }
        @{ Label = 'disk health Warning'; Change = @{ DiskHealth = 'Warning' }; Reason = 'disk-warning' }
        @{ Label = 'disk health Unhealthy'; Change = @{ DiskHealth = 'Unhealthy' }; Reason = 'disk-unhealthy' }
        @{ Label = 'disk health NotRead'; Change = @{ DiskHealth = 'NotRead' }; Reason = 'disk-not-read' }
        @{ Label = 'disk health Unknown'; Change = @{ DiskHealth = 'Unknown' }; Reason = 'disk-not-read' }
        @{ Label = 'disk health $null'; Change = @{ DiskHealth = $null }; Reason = 'disk-not-read' }
        @{ Label = 'disk health empty'; Change = @{ DiskHealth = '' }; Reason = 'disk-not-read' }
        @{ Label = 'disk health warning in lower case'; Change = @{ DiskHealth = 'warning' }; Reason = 'disk-not-read' }
        @{ Label = 'disk health healthy in lower case'; Change = @{ DiskHealth = 'healthy' }; Reason = 'disk-not-read' }
        @{ Label = 'disk health of another word'; Change = @{ DiskHealth = 'Fine' }; Reason = 'disk-not-read' }
        @{ Label = 'no console and a hard disk'; Change = @{ Interactive = $false; MediaType = 'HDD' }; Reason = 'needs-console' }
        @{ Label = 'no console and no media type'; Change = @{ Interactive = $false; MediaType = $null }; Reason = 'needs-console' }
        @{ Label = 'no console and Unspecified'; Change = @{ Interactive = $false; MediaType = 'Unspecified' }; Reason = 'needs-console' }
        @{ Label = 'no console and SCM'; Change = @{ Interactive = $false; MediaType = 'SCM' }; Reason = 'needs-console' }
        @{ Label = 'no console and ssd in lower case'; Change = @{ Interactive = $false; MediaType = 'ssd' }; Reason = 'needs-console' }
        @{ Label = 'power unknown'; Change = @{ Power = 'unknown' }; Reason = 'power' }
        @{ Label = 'power battery'; Change = @{ Power = 'battery' }; Reason = 'power' }
        @{ Label = 'power External in capitals'; Change = @{ Power = 'External' }; Reason = 'power' }
        @{ Label = 'power $null'; Change = @{ Power = $null }; Reason = 'power' }
        @{ Label = 'volume ScanNeeded'; Change = @{ VolumeHealth = 'ScanNeeded' }; Reason = 'volume-health' }
        @{ Label = 'volume SpotFixNeeded'; Change = @{ VolumeHealth = 'SpotFixNeeded' }; Reason = 'volume-health' }
        @{ Label = 'volume FullRepairNeeded'; Change = @{ VolumeHealth = 'FullRepairNeeded' }; Reason = 'volume-health' }
        @{ Label = 'volume NotRead'; Change = @{ VolumeHealth = 'NotRead' }; Reason = 'volume' }
        @{ Label = 'volume $null'; Change = @{ VolumeHealth = $null }; Reason = 'volume' }
        @{ Label = 'volume healthy in lower case'; Change = @{ VolumeHealth = 'healthy' }; Reason = 'volume' }
        @{ Label = 'volume of another word'; Change = @{ VolumeHealth = 'Fine' }; Reason = 'volume' }
        @{ Label = 'warning and battery together'; Change = @{ DiskHealth = 'Warning'; Power = 'battery' }; Reason = 'disk-warning' }
        @{ Label = 'no administrator and everything else wrong'; Change = @{ IsAdmin = $false; SystemDrive = ''; DiskHealth = 'Warning'; Power = 'battery'; VolumeHealth = 'NotRead' }; Reason = 'admin' }
        @{ Label = 'no system drive and everything after wrong'; Change = @{ SystemDrive = ''; DiskHealth = 'Warning'; Power = 'battery'; VolumeHealth = 'NotRead' }; Reason = 'system-drive' }
        @{ Label = 'unhealthy disk and no console'; Change = @{ DiskHealth = 'Unhealthy'; Interactive = $false }; Reason = 'disk-unhealthy' }
        @{ Label = 'no console on a hard disk and battery'; Change = @{ Interactive = $false; Power = 'battery' }; Reason = 'needs-console' }
        @{ Label = 'battery and a volume that cannot be read'; Change = @{ Power = 'battery'; VolumeHealth = 'NotRead' }; Reason = 'power' }
    )
    $script:AllowedCases = @(
        @{ Label = 'all conditions on a hard disk with a console'; Change = @{} }
        @{ Label = 'no console on a solid-state disk'; Change = @{ Interactive = $false; MediaType = 'SSD' } }
        @{ Label = 'a console and no media type'; Change = @{ MediaType = $null } }
        @{ Label = 'a console and Unspecified'; Change = @{ MediaType = 'Unspecified' } }
        @{ Label = 'a console and SCM'; Change = @{ MediaType = 'SCM' } }
    )
    # Setup of the system drive entry and the other inputs, the text in the summary, and how often the later queries are made.
    $script:RunReasons = @(
        @{ Label = 'disk-warning'; DiskHealth = 'Warning'; Console = $true; Media = 'SSD'; Power = 'external'; Volume = 'Healthy'; Text = 'disk reports Warning'; PowerCalls = 0; VolumeCalls = 0 }
        @{ Label = 'disk-unhealthy'; DiskHealth = 'Unhealthy'; Console = $true; Media = 'SSD'; Power = 'external'; Volume = 'Healthy'; Text = 'disk reports Unhealthy'; PowerCalls = 0; VolumeCalls = 0 }
        @{ Label = 'disk-not-read'; DiskHealth = 'NotRead'; Console = $true; Media = 'SSD'; Power = 'external'; Volume = 'Healthy'; Text = 'disk health could not be read'; PowerCalls = 0; VolumeCalls = 0 }
        @{ Label = 'needs-console'; DiskHealth = 'Healthy'; Console = $false; Media = 'HDD'; Power = 'external'; Volume = 'Healthy'; Text = 'needs an interactive console'; PowerCalls = 0; VolumeCalls = 0 }
        @{ Label = 'power battery'; DiskHealth = 'Healthy'; Console = $true; Media = 'SSD'; Power = 'battery'; Volume = 'Healthy'; Text = 'no external power confirmed'; PowerCalls = 1; VolumeCalls = 0 }
        @{ Label = 'power unknown'; DiskHealth = 'Healthy'; Console = $true; Media = 'SSD'; Power = 'unknown'; Volume = 'Healthy'; Text = 'no external power confirmed'; PowerCalls = 1; VolumeCalls = 0 }
        @{ Label = 'volume'; DiskHealth = 'Healthy'; Console = $true; Media = 'SSD'; Power = 'external'; Volume = 'NotRead'; Text = 'volume could not be read'; PowerCalls = 1; VolumeCalls = 1 }
        @{ Label = 'volume-health ScanNeeded'; DiskHealth = 'Healthy'; Console = $true; Media = 'SSD'; Power = 'external'; Volume = 'ScanNeeded'; Text = 'volume needs repair (ScanNeeded)'; PowerCalls = 1; VolumeCalls = 1 }
        @{ Label = 'volume-health SpotFixNeeded'; DiskHealth = 'Healthy'; Console = $true; Media = 'SSD'; Power = 'external'; Volume = 'SpotFixNeeded'; Text = 'volume needs repair (SpotFixNeeded)'; PowerCalls = 1; VolumeCalls = 1 }
        @{ Label = 'volume-health FullRepairNeeded'; DiskHealth = 'Healthy'; Console = $true; Media = 'SSD'; Power = 'external'; Volume = 'FullRepairNeeded'; Text = 'volume needs repair (FullRepairNeeded)'; PowerCalls = 1; VolumeCalls = 1 }
    )
    $script:ConsoleMedia = @(
        @{ Media = 'HDD'; Optimizes = $false }
        @{ Media = 'SCM'; Optimizes = $false }
        @{ Media = 'Unspecified'; Optimizes = $false }
        @{ Media = $null; Optimizes = $false }
        @{ Media = 'SSD'; Optimizes = $true }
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
    $script:DecisionBase = @{ IsAdmin = $true; SystemDrive = 'C:'; DiskHealth = 'Healthy'; Interactive = $true; MediaType = 'HDD'; Power = 'external'; VolumeHealth = 'Healthy' }
    function script:Get-Decision([hashtable]$Change) {
        $arguments = $script:DecisionBase.Clone()
        foreach ($key in $Change.Keys) { $arguments[$key] = $Change[$key] }
        $all = @(Get-SwOptimizeDecision @arguments)
        $all.Count | Should -Be 1 -Because 'one object'
        $all[0]
    }
    function script:Set-SystemDisk([hashtable]$Values) { $drive = Get-SystemEntry $script:Health; foreach ($key in $Values.Keys) { $drive.$key = $Values[$key] } }
    function script:Test-Summary([string]$Text) { (Get-FrameText).Contains($Text) }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Get-SwOptimizeDecision (OP-17)
# ============================================================================

Describe 'Get-SwOptimizeDecision' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-17 allows with no reason when <Label>' -ForEach $script:AllowedCases {
        $decision = Get-Decision $Change
        $decision.Allowed | Should -BeTrue
        $decision.Allowed | Should -BeOfType [bool]
        $decision.Reason | Should -BeNullOrEmpty
    }

    It 'OP-17 does not allow, and gives the reason <Reason>, with <Label>' -ForEach $script:DecisionCases {
        $decision = Get-Decision $Change
        $decision.Allowed | Should -BeFalse
        $decision.Allowed | Should -BeOfType [bool]
        $decision.Reason | Should -BeExactly $Reason
    }

    It 'OP-17 gives one object with the two fields Allowed and Reason, and nothing else on the pipeline' {
        $all = @(Get-SwOptimizeDecision -IsAdmin $true -SystemDrive 'C:' -DiskHealth 'Healthy' -Interactive $true -MediaType 'SSD' -Power 'external' -VolumeHealth 'Healthy')
        $all.Count | Should -Be 1
        @($all[0].PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Allowed', 'Reason')
    }

    It 'OP-17 does not write and does not query: it is a pure function' {
        Mock Get-SwPowerState { throw 'must not be called' }
        Mock Get-SwVolumeHealth { throw 'must not be called' }
        Mock Write-Host { throw 'must not be called' }
        $null = Get-Decision @{ Power = 'battery' }
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
    }

    It 'OP-17 never throws, also for odd values' -ForEach @(
        @{ Value = '' }
        @{ Value = '   ' }
        @{ Value = "a`r`nb" }
        @{ Value = '*' }
    ) {
        { $null = Get-SwOptimizeDecision -IsAdmin $true -SystemDrive $Value -DiskHealth $Value -Interactive $false -MediaType $Value -Power $Value -VolumeHealth $Value } | Should -Not -Throw
    }
}

# ============================================================================
# The section Disk health (OP-14)
# ============================================================================

Describe 'the section Disk health' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:Health.Disks.PhysicalDisks.Items = @()
    }
    AfterEach { Stop-Case }

    It 'OP-14 shows one line for each physical disk with its name and its state, and the advice to back up for Unhealthy' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk 'System SSD' 'Healthy'), (New-PhysicalDisk 'Backup HDD' 'Unhealthy'))
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-SectionLines 'Disk health')
        @($lines | Where-Object { $_.Contains('System SSD') -and $_.Contains('Healthy') }).Count | Should -BeGreaterThan 0
        @($lines | Where-Object { $_.Contains('Backup HDD') -and $_.Contains('Unhealthy') }).Count | Should -BeGreaterThan 0
        (Get-SectionText 'Disk health') | Should -Match 'Back up your data now'
    }

    It 'OP-14 an unhealthy disk that is not the system disk does not stop the optimization, and the problem is counted with its text' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk 'System SSD' 'Healthy'), (New-PhysicalDisk 'Backup HDD' 'Unhealthy'))
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly
        $text = Get-FrameText
        $text | Should -Match 'Problems found: 1'
        $text | Should -Match 'Disk Backup HDD reports Unhealthy'
    }

    It 'OP-14 a disk with a warning shows the state and the advice that the disk may fail' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk 'Backup HDD' 'Warning'))
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Disk health'
        $text | Should -Match 'Backup HDD'
        $text | Should -Match 'Warning'
        $text | Should -Match 'Back up your data; the disk may fail'
    }

    It 'OP-14 a disk of unknown health is shown as health unknown, with no warning, no problem and no advice to back up' {
        $script:Health.Disks.PhysicalDisks.Items = @((New-PhysicalDisk 'RAID volume' 'Unknown'))
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Disk health'
        $text | Should -Match 'RAID volume'
        $text | Should -Match 'health unknown'
        (Get-AllText) | Should -Not -Match '(?i)back up'
        (Get-FrameText) | Should -Match 'Problems found: 0'
        @(Get-LogLines 'WARN').Count | Should -Be 0
    }

    It 'OP-14 when the list of disks is not measured, says so in one line and names the drives that warn or are unhealthy' {
        $script:Health.Disks.PhysicalDisks = New-Unmeasured 'list failed'
        $script:Health.Disks.Drives = @((New-Drive -Drive 'C:' -IsSystem $true -Health 'Healthy'), (New-Drive -Drive 'D:' -Health 'Unhealthy' -DiskName 'Data HDD'), (New-Drive -Drive 'E:' -Health 'Warning' -DiskName 'Other HDD'), (New-Drive -Drive 'F:' -Health 'Healthy' -DiskName 'Fine HDD'))
        $null = Invoke-Run -DryRun $false
        $lines = @(Get-SectionLines 'Disk health')
        $text = $lines -join "`n"
        $text | Should -Match '(?i)(list|disks).*(not|could not)|(not|could not).*(list|disks)'
        @($lines | Where-Object { $_.Contains('D:') -and $_.Contains('Unhealthy') }).Count | Should -BeGreaterThan 0
        @($lines | Where-Object { $_.Contains('E:') -and $_.Contains('Warning') }).Count | Should -BeGreaterThan 0
        $text | Should -Not -Match 'F:'
    }

    It 'OP-14 shows the line for the system drive from its entry: <Health>' -ForEach @(
        @{ Health = 'Healthy'; Expect = 'Healthy' }
        @{ Health = 'Warning'; Expect = 'Warning' }
        @{ Health = 'Unhealthy'; Expect = 'Unhealthy' }
        @{ Health = 'NotRead'; Expect = 'could not be read' }
    ) {
        Set-SystemDisk @{ Health = $Health }
        $null = Invoke-Run -DryRun $true
        $lines = @(Get-SectionLines 'Disk health')
        @($lines | Where-Object { $_.Contains('C:') -and $_.Contains($Expect) }).Count | Should -BeGreaterThan 0
    }

    It 'OP-14 says could not be read for the system drive when it has no entry' {
        $script:Health.Disks.Drives = @((New-Drive -Drive 'D:' -DiskName 'Data HDD'))
        $null = Invoke-Run -DryRun $true
        $lines = @(Get-SectionLines 'Disk health')
        @($lines | Where-Object { $_.Contains('C:') -and $_.Contains('could not be read') }).Count | Should -BeGreaterThan 0
    }

    It 'OP-14 looks at the disk health in a preview too: the section is there and says something about the system drive' {
        $null = Invoke-Run -DryRun $true
        $lines = @(Get-SectionLines 'Disk health')
        $lines.Count | Should -BeGreaterThan 0
        @($lines | Where-Object { $_.Contains('C:') }).Count | Should -BeGreaterThan 0
    }

    It 'OP-14 writes the disk health lines before it calls the optimization' {
        $null = Invoke-Run -DryRun $false
        (Get-Index 'section' 0) | Should -BeLessThan (Get-Index 'optimize')
        $stop = Get-Index 'stop-section' 0
        $stop | Should -BeLessThan (Get-Index 'optimize')
    }
}

# ============================================================================
# Reasons and the queries behind them (OP-15, OP-16, OP-17, S-4)
# ============================================================================

Describe 'the decision in the command' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-17 <Label>: no optimization, the reason in the section and in the summary, the later queries only as far as the reason allows' -ForEach $script:RunReasons {
        Set-SystemDisk @{ Health = $DiskHealth; MediaType = $Media }
        $script:Interactive = $Console
        $script:Power = $Power
        $script:VolumeHealth = $Volume
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times $PowerCalls -Exactly
        Should -Invoke Get-SwVolumeHealth -Times $VolumeCalls -Exactly
        (Test-Summary ('Not optimized: C: (' + $Text + ')')) | Should -BeTrue -Because (Get-FrameText)
        (Get-SectionText 'Drive optimization').Contains($Text) | Should -BeTrue
        @(Get-Ops).Count | Should -Be 0
    }

    It 'OP-17 <Label>: the same decision in a preview, with the same summary line' -ForEach $script:RunReasons {
        Set-SystemDisk @{ Health = $DiskHealth; MediaType = $Media }
        $script:Interactive = $Console
        $script:Power = $Power
        $script:VolumeHealth = $Volume
        $null = Invoke-Run -DryRun $true
        (Test-Summary ('Not optimized: C: (' + $Text + ')')) | Should -BeTrue -Because (Get-FrameText)
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }

    It 'OP-15 an unknown system drive gives the reason system-drive, the summary line without a drive letter, and no query for power, volume or optimization' {
        $script:SysDrive = $null
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        (Test-Summary 'Not optimized: system drive (system drive unknown)') | Should -BeTrue -Because (Get-FrameText)
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }

    It 'OP-16 asks for the power only when no earlier reason applies: <Label>' -ForEach @(
        @{ Label = 'administrator missing'; Admin = $false; Disk = 'Healthy'; Calls = 0 }
        @{ Label = 'disk warning'; Admin = $true; Disk = 'Warning'; Calls = 0 }
        @{ Label = 'everything fine'; Admin = $true; Disk = 'Healthy'; Calls = 1 }
    ) {
        $script:AdminValue = $Admin
        Set-SystemDisk @{ Health = $Disk }
        $null = Invoke-Run -DryRun $true
        Should -Invoke Get-SwPowerState -Times $Calls -Exactly
    }

    It 'OP-16 asks for the volume with the drive letter of the system drive, once' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwVolumeHealth -Times 1 -Exactly
        $script:VolumeCalls[0] | Should -Match '^C:?$'
    }

    It 'S-4 optimizes only after the disk data, the volume health and the decision: health, then the volume, then the call' {
        $null = Invoke-Run -DryRun $false
        $health = Get-Index 'health'
        $power = Get-Index 'power'
        $volume = Get-Index 'volume'
        $optimize = Get-Index 'optimize'
        $health | Should -BeGreaterOrEqual 0
        $health | Should -BeLessThan $power
        $power | Should -BeLessThan $volume
        $volume | Should -BeLessThan $optimize
    }

    It 'S-4 never optimizes when the volume health could not be read, whatever else is fine' {
        $script:VolumeHealth = 'NotRead'
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }

    It 'S-4 never optimizes a disk that is not known to be healthy: the health of the disk is read as <Value>' -ForEach @(
        @{ Value = 'Warning' }
        @{ Value = 'Unhealthy' }
        @{ Value = 'NotRead' }
        @{ Value = 'Unknown' }
        @{ Value = $null }
    ) {
        Set-SystemDisk @{ Health = $Value }
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }
}

# ============================================================================
# The other drives (OP-18)
# ============================================================================

Describe 'the other drives' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:Health.Disks.Drives = @(
            (New-Drive -Drive 'C:' -IsSystem $true -DiskName 'System SSD')
            (New-Drive -Drive 'D:' -External $false -State 'known' -Last ([datetime]::new(2026, 11, 24, 8, 0, 0)) -DiskName 'Data HDD' -MediaType 'HDD')
            (New-Drive -Drive 'E:' -External $true -State 'known' -Last ([datetime]::new(2026, 11, 1, 8, 0, 0)) -DiskName 'Stick' -MediaType 'Unspecified')
            (New-Drive -Drive 'F:' -External $null -State 'unknown' -DiskName 'Other HDD' -MediaType 'HDD')
        )
    }
    AfterEach { Stop-Case }

    It 'OP-18 shows D: with its date and F: as unknown, and no line for the external drive E:' {
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Drive optimization'
        $text | Should -Match 'D: last optimized 2026-11-24'
        $text | Should -Match 'F: last optimization unknown'
        $text | Should -Not -Match 'E:'
    }

    It 'OP-18 shows the same lines in a preview and without administrator rights' -ForEach @(
        @{ Dry = $true; Admin = $true }
        @{ Dry = $false; Admin = $false }
    ) {
        $script:AdminValue = $Admin
        $null = Invoke-Run -DryRun $Dry
        $text = Get-SectionText 'Drive optimization'
        $text | Should -Match 'D: last optimized 2026-11-24'
        $text | Should -Match 'F: last optimization unknown'
    }

    It 'OP-18 never optimizes another drive: the optimization is called for the system drive only' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly -ParameterFilter { $DriveLetter -ne 'C' }
    }

    It 'OP-18 gives no problem and no rating of the age of the date: a date from years ago is only shown' {
        $script:Health.Disks.Drives[1].LastOptimized = [datetime]::new(2019, 1, 2, 8, 0, 0)
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Drive optimization') | Should -Match 'D: last optimized 2019-01-02'
        (Get-FrameText) | Should -Match 'Problems found: 0'
    }

    It 'OP-18 writes the date as yyyy-MM-dd under the culture de-DE' {
        $null = Use-Culture 'de-DE' { Invoke-Run -DryRun $false }
        (Get-SectionText 'Drive optimization') | Should -Match 'D: last optimized 2026-11-24'
    }

    It 'OP-18 never says never optimized' {
        $null = Invoke-Run -DryRun $false
        (Get-AllText) | Should -Not -Match '(?i)never optimi[sz]ed'
    }

    It 'OP-18 shows every drive that is not external when the system drive is unknown, the former system drive too' {
        $script:SysDrive = $null
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Drive optimization'
        $text | Should -Match 'C: last optimization unknown'
        $text | Should -Match 'D: last optimized 2026-11-24'
        $text | Should -Match 'F: last optimization unknown'
        $text | Should -Not -Match 'E:'
    }

    It 'OP-18 says one line when the drives are not measured, and no line for a drive' {
        $script:Health.Disks = New-Unmeasured
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Drive optimization'
        $text | Should -Match '(?i)other drives'
        $text | Should -Not -Match 'last optimiz'
    }

    It 'OP-18 does not take the system drive from the field IsSystem: the drive that is the system drive is not listed as another one' {
        $script:Health.Disks.Drives[0].IsSystem = $false
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'Drive optimization') | Should -Not -Match 'C: last optimiz'
    }
}

# ============================================================================
# The optimization itself (OP-19, OP-41)
# ============================================================================

Describe 'the drive optimization' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
    }
    AfterEach { Stop-Case }

    It 'OP-19 a real run calls Invoke-SwVolumeOptimize once with the letter without the colon' {
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly
        $script:OptimizeCalls[0].DriveLetter | Should -BeExactly 'C'
    }

    It 'OP-19 a real run writes one OPTIMIZED line for the drive and shows a success line and the summary line Optimized: C:' {
        $null = Invoke-Run -DryRun $false
        $ops = @(Get-Ops)
        $ops.Count | Should -Be 1
        $ops[0].Action | Should -BeExactly 'OPTIMIZED'
        $ops[0].Path | Should -BeExactly 'C:'
        $ops[0].Detail | Should -BeExactly 'Optimize-Volume default action'
        @(Get-LogLines 'SUCCESS').Count | Should -BeGreaterThan 0
        (Test-Summary 'Optimized: C:') | Should -BeTrue
    }

    It 'OP-19 a real run shows a hint line that Windows chooses trim for a solid-state disk and defragmentation for a hard disk' {
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'Drive optimization'
        $text | Should -Match '(?i)trim'
        $text | Should -Match '(?i)defrag'
    }

    It 'OP-19 a real run shows the spinner while the optimization runs' {
        $null = Invoke-Run -DryRun $false
        $optimize = Get-Index 'optimize'
        $starts = @(0..($script:Timeline.Count - 1) | Where-Object { $script:Timeline[$_].StartsWith('spinner-start', [System.StringComparison]::Ordinal) -and $_ -lt $optimize -and $_ -gt (Get-Index 'section' 1) })
        $starts.Count | Should -BeGreaterThan 0
    }

    It 'OP-19 a preview does not call the optimization, writes no log, says would optimize C: and summarizes Would optimize: C:' {
        $result = Invoke-Run -DryRun $true
        $result | Should -Be 0
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        (Get-SectionText 'Drive optimization') | Should -Match '(?i)would optimi[sz]e C:'
        (Test-Summary 'Would optimize: C:') | Should -BeTrue
        (Test-Summary 'Optimized: C:') | Should -BeFalse
    }

    It 'OP-19 a failed optimization writes FAILED with the message, an error line, and the summary Not optimized: C: (failed) with Failed: drive optimization, result 1, and the next sections run' {
        $script:OptimizeThrows = 'access denied'
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        $ops = @(Get-Ops)
        $ops.Count | Should -Be 1
        $ops[0].Action | Should -BeExactly 'FAILED'
        $ops[0].Path | Should -BeExactly 'C:'
        $ops[0].Detail | Should -BeExactly 'Optimize-Volume: access denied'
        @(Get-LogLines 'ERROR' | Where-Object { $_.Contains('access denied') }).Count | Should -BeGreaterThan 0
        (Test-Summary 'Not optimized: C: (failed)') | Should -BeTrue
        (Test-Summary 'Failed: drive optimization') | Should -BeTrue
        @($script:Sections) | Should -Be $script:Titles
    }

    It 'OP-19 does not log OPTIMIZED and FAILED both: one line for one action' {
        $script:OptimizeThrows = 'access denied'
        $null = Invoke-Run -DryRun $false
        @(Get-Ops | Where-Object { $_.Action -ceq 'OPTIMIZED' }).Count | Should -Be 0
    }

    It 'OP-19 a battery gives Not optimized: C: (no external power confirmed), and result 0' {
        $script:Power = 'battery'
        (Invoke-Run -DryRun $false) | Should -Be 0
        (Test-Summary 'Not optimized: C: (no external power confirmed)') | Should -BeTrue
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
    }

    It 'OP-19 without a console, without preview, on a hard disk gives Not optimized: C: (needs an interactive console), no power query, result 0' {
        $script:Interactive = $false
        Set-SystemDisk @{ MediaType = 'HDD' }
        (Invoke-Run -DryRun $false) | Should -Be 0
        (Test-Summary 'Not optimized: C: (needs an interactive console)') | Should -BeTrue
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
    }

    It 'OP-3 keeps the dry-run state on before the first step, turns it off directly before the call of the optimization, and on again directly after it' {
        $null = Invoke-Run -DryRun $false
        $first = @($script:Timeline | Where-Object { $_.StartsWith('set:', [System.StringComparison]::Ordinal) } | Select-Object -First 1)
        $first[0] | Should -BeExactly 'set:True'
        (Get-Index 'set:True') | Should -BeLessThan (Get-Index 'health')
        $off = Get-Index 'set:False'
        $call = Get-Index 'optimize'
        $off | Should -BeGreaterOrEqual 0
        $call | Should -Be ($off + 1) -Because 'nothing lies between switching the state off and the call'
        $script:Timeline[$call + 1] | Should -BeExactly 'set:True' -Because 'the state is switched on again at once'
        @($script:Timeline | Where-Object { $_ -ceq 'set:False' }).Count | Should -Be 1
    }

    It 'OP-3 the dry-run state is on when the real run is over' {
        $null = Invoke-Run -DryRun $false
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-3 the dry-run state is on when the real run is over, also when the optimization fails' {
        $script:OptimizeThrows = 'access denied'
        $null = Invoke-Run -DryRun $false
        $script:SweeprDryRunMode | Should -BeTrue
        $script:Modes[$script:Modes.Count - 1] | Should -BeTrue
    }

    It 'OP-3 the optimization is called while the dry-run state is off, in a real run' {
        $null = Invoke-Run -DryRun $false
        $script:OptimizeCalls[0].DryMode | Should -BeFalse
    }

    It 'OP-3 a preview never turns the dry-run state off' {
        $null = Invoke-Run -DryRun $true
        Should -Invoke Set-SwDryRunMode -Times 0 -Exactly -ParameterFilter { $Enabled -eq $false }
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-3 a run that does not call an action never turns the dry-run state off: <Label>' -ForEach @(
        @{ Label = 'battery'; Power = 'battery' }
        @{ Label = 'power unknown'; Power = 'unknown' }
    ) {
        $script:Power = $Power
        $script:AdminValue = $false
        $null = Invoke-Run -DryRun $false
        Should -Invoke Set-SwDryRunMode -Times 0 -Exactly -ParameterFilter { $Enabled -eq $false }
    }

    It 'OP-3 the dry-run state is turned on before the first step also on a direct call of the run: the state starts off and is on afterwards' {
        $script:SweeprDryRunMode = $false
        $null = Invoke-Run -DryRun $true
        $script:SweeprDryRunMode | Should -BeTrue
        $first = @($script:Timeline | Where-Object { $_.StartsWith('set:', [System.StringComparison]::Ordinal) } | Select-Object -First 1)
        $first[0] | Should -BeExactly 'set:True'
    }
}

Describe 'the drive optimization without a console' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:Interactive = $false
    }
    AfterEach { Stop-Case }

    It 'OP-41 without a console the system drive is optimized only for the media type SSD, never for <Media>' -ForEach $script:ConsoleMedia {
        Set-SystemDisk @{ MediaType = $Media }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        $calls = $(if ($Optimizes) { 1 } else { 0 })
        Should -Invoke Invoke-SwVolumeOptimize -Times $calls -Exactly
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
    }

    It 'OP-41 without a console a solid-state disk is optimized and the summary says Optimized: C:' {
        Set-SystemDisk @{ MediaType = 'SSD' }
        $null = Invoke-Run -DryRun $false
        (Test-Summary 'Optimized: C:') | Should -BeTrue
    }

    It 'OP-41 without a console and with no media type, the summary says Not optimized: C: (needs an interactive console)' {
        Set-SystemDisk @{ MediaType = $null }
        $null = Invoke-Run -DryRun $false
        (Test-Summary 'Not optimized: C: (needs an interactive console)') | Should -BeTrue
        Should -Invoke Invoke-SwVolumeOptimize -Times 0 -Exactly
    }

    It 'OP-41 a preview without a console makes the same decision: SSD would be optimized, a hard disk would not' -ForEach @(
        @{ Media = 'SSD'; Expect = 'Would optimize: C:' }
        @{ Media = 'HDD'; Expect = 'Not optimized: C: (needs an interactive console)' }
    ) {
        Set-SystemDisk @{ MediaType = $Media }
        $null = Invoke-Run -DryRun $true
        (Test-Summary $Expect) | Should -BeTrue -Because (Get-FrameText)
    }

    It 'OP-41 with a console and no media type the system drive is optimized' {
        $script:Interactive = $true
        Set-SystemDisk @{ MediaType = $null }
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwVolumeOptimize -Times 1 -Exactly
    }

    It 'OP-41 without a console the repair and the System File Checker are not offered and not started, and the sections say it' {
        $script:ImageSeq = @(@{ State = 'Repairable'; TimedOut = $false })
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        Should -Invoke Read-SwOptimizeAnswer -Times 0 -Exactly
        Should -Invoke Invoke-SwImageRepair -Times 0 -Exactly
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
        (Get-SectionText 'System image') | Should -Match '(?i)console'
        (Get-SectionText 'System files') | Should -Match '(?i)console'
    }

    It 'OP-41 clears the screen only as the head says: a redirected output is no console and no clear screen' {
        $script:Redirected = $true
        $null = Invoke-Run -DryRun $false
        Should -Invoke Clear-Host -Times 0 -Exactly
    }
}
