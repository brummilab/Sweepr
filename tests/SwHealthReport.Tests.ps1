# Sweepr - tests for the whole system state in lib\core\health.ps1: Get-SwHealth (the seven parts, the total time limit, the
# list of parts that are not measured) and Get-SwHealthFindings (the problems found, with their fixed texts).
#
# The rule numbers in the test names (HE-, S-) number the rules and the safety invariants of the system state behavior; each
# rule and invariant has at least one test. The other test files of the module are SwHealthLoad, SwHealthDisks, SwHealthData,
# SwHealthStartup, SwHealthInterrupt and SwHealthAst.
#
# Interface pinned here (lib\core\health.ps1):
#   Get-SwHealth [-Now]            IsAdmin, Disks, Memory, Uptime, Updates, PendingUpdates, Startup, Reboot, NotMeasured
#                                  (Name, Reason), Findings
#   Get-SwHealthFindings -Health   Id, Text, Hint for each problem found
#
# Seams used with Mock: the seven data functions (they count and give prepared parts), Test-SwAdmin, Get-SwHealthNow,
# and for the end-to-end case the system queries Invoke-SwCimQuery, Read-SwRegistryKey, Get-SwFolderFiles, Get-SwKnownFolder,
# Invoke-SwBoundedJob. Nothing real is queried, except in the test marked [W].
#
# Platform notes:
#   - The test marked [W] reads the real system and needs Windows; the gate lists it as a known failure on other hosts.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:PartNames = @(
        @{ Part = 'Disks'; Command = 'Get-SwDiskInfo' }
        @{ Part = 'Memory'; Command = 'Get-SwMemoryInfo' }
        @{ Part = 'Uptime'; Command = 'Get-SwUptimeInfo' }
        @{ Part = 'Updates'; Command = 'Get-SwUpdateInfo' }
        @{ Part = 'PendingUpdates'; Command = 'Get-SwPendingUpdates' }
        @{ Part = 'Startup'; Command = 'Get-SwStartupInfo' }
        @{ Part = 'Reboot'; Command = 'Get-SwRebootInfo' }
    )
    $script:BadTimeLimits = @(
        @{ Label = 'zero'; Value = 0 }
        @{ Label = 'negative'; Value = -3 }
        @{ Label = 'text'; Value = 'abc' }
        @{ Label = '$null'; Value = $null }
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
    # ---- stand-ins for the system queries of the health module -------------------------------------------------

    $script:Now = [datetime]::new(2026, 12, 1, 10, 0, 0)
    $script:StorageNamespace = 'root/Microsoft/Windows/Storage'

    function script:Initialize-Case {
        $script:SavedState = Save-State
        $script:SavedEnv = Save-Env $script:EnvNames
        $script:Work = New-Work
        Set-Env 'SWEEPR_NO_OPLOG' '1'
        Set-Env 'SWEEPR_DRY_RUN' $null
        Remove-Variable -Name SwHealthCimTimeoutSeconds -Scope Script -ErrorAction SilentlyContinue
        Remove-Variable -Name SwHealthTotalTimeoutSeconds -Scope Script -ErrorAction SilentlyContinue
        $script:Log = [System.Collections.Generic.List[string]]::new()
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        Mock Write-SwInfo { $script:Calls.Add('write') }
        Mock Write-SwSuccess { $script:Calls.Add('write') }
        Mock Write-SwWarning { $script:Calls.Add('write') }
        Mock Write-SwError { $script:Calls.Add('write') }
        Mock Write-SwDryRun { $script:Calls.Add('write') }
        Mock Write-SwOperation { $script:Calls.Add('operation') }
        Mock Write-Host { $script:Calls.Add('write') }
        Mock Start-SwSpinner { $script:Calls.Add('spinner') }
    }
    function script:Stop-Case {
        Clear-TestLinks
        Restore-Env $script:SavedEnv
        Restore-State $script:SavedState
    }
    function script:Get-CallCount([string]$Name) { @($script:Calls | Where-Object { $_ -eq $Name }).Count }

    # Stand-in for Invoke-SwCimQuery: a table of answers per class name (lower case). An answer is a value (array), or a
    # script block that gets the call. A class in $script:CimThrow throws its text. Every call is recorded.
    function script:Use-CimFake {
        $script:CimCalls = [System.Collections.Generic.List[object]]::new()
        $script:CimData = @{}
        $script:CimThrow = @{}
        Mock Invoke-SwCimQuery {
            $class = [string]$PesterBoundParameters['ClassName']
            $call = [pscustomobject]@{
                ClassName = $class
                Namespace = [string]$PesterBoundParameters['Namespace']
                HasNamespace = $PesterBoundParameters.ContainsKey('Namespace')
                Filter = [string]$PesterBoundParameters['Filter']
                HasFilter = $PesterBoundParameters.ContainsKey('Filter')
                HasTimeout = $PesterBoundParameters.ContainsKey('TimeoutSeconds')
                TimeoutSeconds = $PesterBoundParameters['TimeoutSeconds']
                Keys = @($PesterBoundParameters.Keys)
            }
            $script:CimCalls.Add($call)
            $key = $class.ToLowerInvariant()
            if ($script:CimThrow.ContainsKey($key)) { throw $script:CimThrow[$key] }
            if ($script:CimData.ContainsKey($key)) {
                $answer = $script:CimData[$key]
                if ($answer -is [scriptblock]) { return (& $answer $call) }
                return $answer
            }
            @()
        }
    }
    function script:Get-CimCalls([string]$Class) { @($script:CimCalls | Where-Object { $_.ClassName -ieq $Class }) }

    # Stand-in for Read-SwRegistryKey: a table "Hive|Path" (lower case) to a key object, $null (key is missing) or a
    # script block (throws or answers). Every call is recorded.
    function script:Use-RegFake {
        $script:RegCalls = [System.Collections.Generic.List[object]]::new()
        $script:RegData = @{}
        Mock Read-SwRegistryKey {
            $hive = [string]$PesterBoundParameters['Hive']
            $path = [string]$PesterBoundParameters['Path']
            $script:RegCalls.Add([pscustomobject]@{ Hive = $hive; Path = $path })
            $key = ($hive + '|' + $path).ToLowerInvariant()
            if ($script:RegData.ContainsKey($key)) {
                $answer = $script:RegData[$key]
                if ($answer -is [scriptblock]) { return (& $answer) }
                return $answer
            }
            $null
        }
    }
    function script:New-RegKey { param($Values = @(), [string[]]$SubKeyNames = @()) [pscustomobject]@{ Values = @($Values); SubKeyNames = @($SubKeyNames) } }
    function script:New-RegValue([string]$Name, [string]$Kind, $Data) { [pscustomobject]@{ Name = $Name; Kind = $Kind; Data = $Data } }
    function script:Set-Reg([string]$Hive, [string]$Path, $Value) { $script:RegData[($Hive + '|' + $Path).ToLowerInvariant()] = $Value }
    function script:Set-RegThrow([string]$Hive, [string]$Path, [string]$Message = 'not allowed') {
        $text = $Message
        Set-Reg $Hive $Path ({ throw $text }.GetNewClosure())
    }
    function script:Get-RegCalls([string]$Path) { @($script:RegCalls | Where-Object { $_.Path -ieq $Path }) }

    function script:Use-HealthBase {
        Mock Get-SwSystemDrive { 'C:' }
        Mock Get-SwHealthNow { $script:Now }
        Mock Test-SwAdmin { $false }
    }

    # ---- fake storage: two drives on two disks ------------------------------------------------------------------

    function script:New-LogicalDisk([string]$Id, [long]$Size, [long]$Free, [string]$Label = 'Data', [string]$FileSystem = 'NTFS') {
        [pscustomobject]@{ DeviceID = $Id; VolumeName = $Label; FileSystem = $FileSystem; Size = $Size; FreeSpace = $Free; DriveType = 3 }
    }
    function script:New-CimDisk([int]$Number, $Health = 0, [string]$Name = 'Example Disk', $BusType = 11) {
        [pscustomobject]@{ Number = $Number; HealthStatus = $Health; FriendlyName = $Name; BusType = $BusType }
    }
    function script:New-CimPhysical([string]$Name, [string]$DeviceId, $Health = 0, $Media = 4) {
        [pscustomobject]@{ FriendlyName = $Name; DeviceId = $DeviceId; HealthStatus = $Health; MediaType = $Media }
    }
    function script:Use-StandardDisks {
        $gib = [long]1073741824
        $script:CimData['win32_logicaldisk'] = @((New-LogicalDisk 'C:' (100 * $gib) (25 * $gib) 'System'), (New-LogicalDisk 'D:' (200 * $gib) (150 * $gib) 'Data'))
        $script:PartitionTable = @{ 'C' = 0; 'D' = 1 }
        $script:DiskTable = @{ 0 = (New-CimDisk 0 0 'System SSD' 11); 1 = (New-CimDisk 1 0 'Data HDD' 11) }
        $script:CimData['msft_partition'] = {
            param($call)
            $letter = [regex]::Match($call.Filter, "DriveLetter='([A-Za-z])'").Groups[1].Value.ToUpperInvariant()
            if ($script:PartitionTable.ContainsKey($letter)) { return @([pscustomobject]@{ DriveLetter = [char]$letter; DiskNumber = $script:PartitionTable[$letter] }) }
            @()
        }
        $script:CimData['msft_disk'] = {
            param($call)
            $number = [int][regex]::Match($call.Filter, 'Number=(\d+)').Groups[1].Value
            if ($script:DiskTable.ContainsKey($number)) { return @($script:DiskTable[$number]) }
            @()
        }
        $script:CimData['msft_physicaldisk'] = @((New-CimPhysical 'System SSD' '0' 0 4), (New-CimPhysical 'Data HDD' '1' 0 3))
        $script:CimData['win32_volume'] = @(
            [pscustomobject]@{ DriveLetter = 'C:'; DeviceID = '\\?\Volume{aaaaaaaa-1111-2222-3333-444444444444}\' }
            [pscustomobject]@{ DriveLetter = 'D:'; DeviceID = '\\?\Volume{11111111-2222-3333-4444-555555555555}\' }
        )
    }
    $script:StatsPath = 'SOFTWARE\Microsoft\Dfrg\Statistics'
    function script:Set-LastRun([string]$Guid, $Kind, $Data) {
        $name = 'Volume{' + $Guid + '}'
        Set-Reg 'LocalMachine' $script:StatsPath (New-RegKey -SubKeyNames @($name))
        Set-Reg 'LocalMachine' ($script:StatsPath + '\' + $name) (New-RegKey -Values @((New-RegValue 'LastRunTime' $Kind $Data)))
    }
    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:HealthScript

    $script:PartOrder = @('Disks', 'Memory', 'Uptime', 'Updates', 'PendingUpdates', 'Startup', 'Reboot')
    function script:New-Part([string]$Name, [bool]$Measured = $true, [string]$Reason = $null) {
        [pscustomobject]@{ Measured = $Measured; Reason = $Reason; Marker = $Name }
    }
    # The answer of the mocked data function of a part: a prepared object, a delay, or an exception.
    function script:Resolve-Part([string]$Name) {
        $script:Order.Add($Name)
        if ($script:PartThrows.ContainsKey($Name)) { throw $script:PartThrows[$Name] }
        if ($script:PartDelay.ContainsKey($Name)) { Start-Sleep -Milliseconds $script:PartDelay[$Name] }
        $script:Parts[$Name]
    }
    function script:Use-PartMocks {
        $script:Order = [System.Collections.Generic.List[string]]::new()
        $script:PartThrows = @{}
        $script:PartDelay = @{}
        $script:Parts = @{}
        foreach ($name in $script:PartOrder) { $script:Parts[$name] = New-Part $name }
        $script:NowArgs = @{}
        Mock Get-SwDiskInfo { $script:NowArgs['Disks'] = $PesterBoundParameters; Resolve-Part 'Disks' }
        Mock Get-SwMemoryInfo { Resolve-Part 'Memory' }
        Mock Get-SwUptimeInfo { $script:NowArgs['Uptime'] = $PesterBoundParameters; Resolve-Part 'Uptime' }
        Mock Get-SwUpdateInfo { $script:NowArgs['Updates'] = $PesterBoundParameters; Resolve-Part 'Updates' }
        Mock Get-SwPendingUpdates { Resolve-Part 'PendingUpdates' }
        Mock Get-SwStartupInfo { Resolve-Part 'Startup' }
        Mock Get-SwRebootInfo { Resolve-Part 'Reboot' }
        $script:AdminValue = $true
        $script:AdminThrows = $false
        Mock Test-SwAdmin { if ($script:AdminThrows) { throw 'identity unavailable' }; $script:AdminValue }
    }
    function script:Get-Health { param([switch]$NoNow) $all = if ($NoNow) { @(Get-SwHealth) } else { @(Get-SwHealth -Now $script:Now) }; $all.Count | Should -Be 1; $all[0] }

    # ---- builders for the findings ---------------------------------------------------------------------------
    function script:New-Findable {
        param($PhysicalItems = @(), $Drives = @(), $PendingImportant = $null, $Days = $null, $RebootPending = $null)
        $h = [ordered]@{}
        $h['Disks'] = [pscustomobject]@{ Measured = $true; Reason = $null; Drives = @($Drives); PhysicalDisks = [pscustomobject]@{ Measured = $true; Reason = $null; Items = @($PhysicalItems) } }
        if ($null -ne $PendingImportant) { $h['PendingUpdates'] = [pscustomobject]@{ Measured = $true; Reason = $null; Total = ($PendingImportant + 2); Important = $PendingImportant } }
        if ($null -ne $Days) { $h['Updates'] = [pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = $script:Now.AddDays(-$Days); DaysSinceLastInstall = $Days; Recent = @() } }
        if ($null -ne $RebootPending) { $h['Reboot'] = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $RebootPending; Markers = @() } }
        [pscustomobject]$h
    }
    function script:New-PhysItem([string]$Name, [string]$Health) { [pscustomobject]@{ Name = $Name; DeviceId = '0'; Health = $Health; MediaType = 'SSD' } }
    function script:New-DriveRow([string]$Drive, [string]$Health, $DiskName) {
        [pscustomobject]@{ Drive = $Drive; Health = $Health; DiskName = $DiskName; DiskNumber = 0; External = $false; MediaType = 'SSD'; OptimizedState = 'unknown'; LastOptimized = $null; IsSystem = $false }
    }
    function script:Get-Found($Health) { , @(Get-SwHealthFindings -Health $Health) }
    function script:Get-FoundIds($Health) { @(Get-Found $Health | ForEach-Object { $_.Id }) }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Get-SwHealth (HE-18)
# ============================================================================

Describe 'Get-SwHealth' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-HealthBase
        Use-PartMocks
    }
    AfterEach { Stop-Case }

    It 'HE-18 gives one object with the admin flag, the seven parts, NotMeasured and Findings' {
        $health = Get-Health
        foreach ($name in @('IsAdmin') + $script:PartOrder + @('NotMeasured', 'Findings')) {
            ($null -ne $health.PSObject.Properties[$name]) | Should -BeTrue -Because "the field $name must exist"
        }
        $health.IsAdmin | Should -BeOfType [bool]
        foreach ($name in $script:PartOrder) { $health.$name.Marker | Should -BeExactly $name }
        ($health.PSObject.Properties['NotMeasured'].Value -is [System.Array]) | Should -BeTrue
        ($health.PSObject.Properties['Findings'].Value -is [System.Array]) | Should -BeTrue
    }

    It 'HE-18 calls the data functions in the order Disks, Memory, Uptime, Updates, PendingUpdates, Startup, Reboot, each once' {
        $null = Get-Health
        @($script:Order) | Should -Be $script:PartOrder
    }

    It 'HE-18 IsAdmin is the answer of Test-SwAdmin only when it is exactly $true: <Label>' -ForEach @(
        @{ Label = 'true'; Value = $true; Throws = $false; Expected = $true }
        @{ Label = 'false'; Value = $false; Throws = $false; Expected = $false }
        @{ Label = 'the number 1'; Value = 1; Throws = $false; Expected = $false }
        @{ Label = 'the text true'; Value = 'true'; Throws = $false; Expected = $false }
        @{ Label = 'nothing'; Value = $null; Throws = $false; Expected = $false }
        @{ Label = 'an exception'; Value = $null; Throws = $true; Expected = $false }
    ) {
        $script:AdminValue = $Value
        $script:AdminThrows = $Throws
        $health = Get-Health
        $health.IsAdmin | Should -Be $Expected
        $health.IsAdmin | Should -BeOfType [bool]
        @($script:Order).Count | Should -Be 7
    }

    It 'HE-18 passes -Now to Get-SwDiskInfo, Get-SwUptimeInfo and Get-SwUpdateInfo' {
        $null = Get-Health
        foreach ($name in 'Disks', 'Uptime', 'Updates') {
            $script:NowArgs[$name].ContainsKey('Now') | Should -BeTrue -Because "$name gets -Now"
            $script:NowArgs[$name]['Now'] | Should -Be $script:Now
        }
    }

    It 'HE-18 works without -Now' {
        $health = Get-Health -NoNow
        @($script:Order).Count | Should -Be 7
        $health.Disks.Marker | Should -BeExactly 'Disks'
    }

    It 'HE-18 NotMeasured lists the parts that are not measured, with their reasons, in the order of the parts' {
        $script:Parts['Memory'] = New-Part 'Memory' $false 'memory not readable'
        $script:Parts['Uptime'] = New-Part 'Uptime' $false 'no boot time'
        $script:Parts['PendingUpdates'] = New-Part 'PendingUpdates' $false 'time limit'
        $health = Get-Health
        $missing = @($health.NotMeasured)
        @($missing | ForEach-Object { $_.Name }) | Should -Be @('Memory', 'Uptime', 'PendingUpdates')
        @($missing | ForEach-Object { $_.Reason }) | Should -Be @('memory not readable', 'no boot time', 'time limit')
        $health.Disks.Measured | Should -BeTrue
    }

    It 'HE-18 NotMeasured is empty when everything is measured' {
        @((Get-Health).NotMeasured).Count | Should -Be 0
    }

    It 'HE-18 a part whose function throws is an object not measured with the message, and no other part is affected: <Part>' -ForEach $script:PartNames {
        $script:PartThrows[$Part] = 'unexpected failure'
        $all = @(Get-SwHealth -Now $script:Now)
        $all.Count | Should -Be 1
        $health = $all[0]
        $health.$Part.Measured | Should -BeFalse
        $health.$Part.Reason | Should -Match 'unexpected failure'
        @($health.NotMeasured | ForEach-Object { $_.Name }) | Should -Be @($Part)
        @($health.NotMeasured)[0].Reason | Should -Match 'unexpected failure'
        @($script:Order).Count | Should -Be 7
        foreach ($other in @($script:PartOrder | Where-Object { $_ -ne $Part })) { $health.$other.Measured | Should -BeTrue }
    }

    It 'HE-18 the parts run without administrator rights' {
        $script:AdminValue = $false
        $health = Get-Health
        $health.IsAdmin | Should -BeFalse
        @($script:Order) | Should -Be $script:PartOrder
    }

    It 'HE-18 Findings is what Get-SwHealthFindings gives for the object itself' {
        $script:SeenHealth = $null
        Mock Get-SwHealthFindings {
            $script:SeenHealth = $PesterBoundParameters['Health']
            @([pscustomobject]@{ Id = 'ExampleFinding'; Text = 'Example'; Hint = 'Example hint' })
        }
        $health = Get-Health
        Should -Invoke Get-SwHealthFindings -Times 1 -Exactly
        @($health.Findings).Count | Should -Be 1
        $health.Findings[0].Id | Should -BeExactly 'ExampleFinding'
        foreach ($name in $script:PartOrder) { $script:SeenHealth.$name.Marker | Should -BeExactly $name }
    }

    It 'HE-18 Findings are found from the parts: an unhealthy disk and a pending restart' {
        $script:Parts['Disks'] = [pscustomobject]@{ Measured = $true; Reason = $null; Drives = @(); PhysicalDisks = [pscustomobject]@{ Measured = $true; Reason = $null; Items = @((New-PhysItem 'Backup HDD' 'Unhealthy')) } }
        $script:Parts['Reboot'] = [pscustomobject]@{ Measured = $true; Reason = $null; Pending = $true; Markers = @('CBS') }
        $ids = @((Get-Health).Findings | ForEach-Object { $_.Id })
        $ids | Should -Be @('DiskUnhealthy', 'RestartPending')
    }

    It 'HE-18 does not call the system image check, the power state or the volume check' {
        Mock Get-SwImageHealth { throw 'must not be called' }
        Mock Get-SwPowerState { throw 'must not be called' }
        Mock Get-SwVolumeHealth { throw 'must not be called' }
        $null = Get-Health
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
        Should -Invoke Get-SwPowerState -Times 0 -Exactly
        Should -Invoke Get-SwVolumeHealth -Times 0 -Exactly
    }

    Context 'the total time limit' {
        It 'HE-18 after the limit is reached, the next parts are not called and are not measured with the reason health check time limit reached' {
            $script:SwHealthTotalTimeoutSeconds = 1
            $script:PartDelay['Disks'] = 1500
            $health = Get-Health
            @($script:Order) | Should -Be @('Disks')
            $health.Disks.Marker | Should -BeExactly 'Disks'
            foreach ($name in 'Memory', 'Uptime', 'Updates', 'PendingUpdates', 'Startup', 'Reboot') {
                $health.$name.Measured | Should -BeFalse
                $health.$name.Reason | Should -BeExactly 'health check time limit reached'
            }
            @($health.NotMeasured | ForEach-Object { $_.Name }) | Should -Be @('Memory', 'Uptime', 'Updates', 'PendingUpdates', 'Startup', 'Reboot')
            foreach ($entry in @($health.NotMeasured)) { $entry.Reason | Should -BeExactly 'health check time limit reached' }
        }

        It 'HE-18 the limit is checked before each part from the second on: a slow second part stops the rest' {
            $script:SwHealthTotalTimeoutSeconds = 1
            $script:PartDelay['Memory'] = 1500
            $health = Get-Health
            @($script:Order) | Should -Be @('Disks', 'Memory')
            $health.Memory.Marker | Should -BeExactly 'Memory'
            $health.Uptime.Reason | Should -BeExactly 'health check time limit reached'
            $health.Reboot.Measured | Should -BeFalse
        }

        It 'HE-18 the limit is read at each call: a small value set before the call applies' {
            $script:SwHealthTotalTimeoutSeconds = 1
            $script:PartDelay['Uptime'] = 1500
            $null = Get-Health
            @($script:Order) | Should -Be @('Disks', 'Memory', 'Uptime')
        }

        It 'HE-18 a limit that is not a positive number gives the default of 60 seconds: <Label>' -ForEach $script:BadTimeLimits {
            $script:SwHealthTotalTimeoutSeconds = $Value
            $script:PartDelay['Disks'] = 1100
            $null = Get-Health
            @($script:Order) | Should -Be $script:PartOrder
        }

        It 'HE-18 with the limit not set, all parts are called' {
            Remove-Variable -Name SwHealthTotalTimeoutSeconds -Scope Script -ErrorAction SilentlyContinue
            $null = Get-Health
            @($script:Order) | Should -Be $script:PartOrder
        }
    }
}

# ============================================================================
# Get-SwHealth with the parts themselves, on stand-ins for the system queries (S-3, S-9, S-10)
# ============================================================================

Describe 'Get-SwHealth with the data functions of the module' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        Use-StandardDisks
        $script:CimData['win32_operatingsystem'] = @([pscustomobject]@{ TotalVisibleMemorySize = 8388608; FreePhysicalMemory = 2097152; LastBootUpTime = $script:Now.AddDays(-2.5) })
        $script:CimData['win32_quickfixengineering'] = @([pscustomobject]@{ HotFixID = 'KB5000002'; Description = 'Update'; InstalledOn = $null; CimInstanceProperties = @{ InstalledOn = [pscustomobject]@{ Value = $script:Now.AddDays(-10) } } })
        $script:CimData['win32_battery'] = @()
        Mock Get-SwKnownFolder { '' }
        Mock Get-SwFolderFiles { [pscustomobject]@{ Exists = $false; Files = @() } }
        $script:JobCalls = 0
        Mock Invoke-SwBoundedJob { $script:JobCalls++; [pscustomobject]@{ Completed = $true; TimedOut = $false; Output = @([pscustomobject]@{ Total = 3; Important = 1 }); Error = $null } }
        Mock Get-SwImageHealth { throw 'must not be called' }
        Mock Get-SwPowerState { throw 'must not be called' }
        Mock Get-SwVolumeHealth { throw 'must not be called' }
        Mock Read-Host { throw 'must not be called' }
        Mock Clear-Host { throw 'must not be called' }
        Mock Stop-SwSpinner { throw 'must not be called' }
        Mock Write-SwDebug { throw 'must not be called' }
    }
    AfterEach { Stop-Case }

    It 'HE-18 measures every part from the stand-ins' {
        $all = @(Get-SwHealth -Now $script:Now)
        $all.Count | Should -Be 1
        $health = $all[0]
        foreach ($name in $script:PartOrder) { $health.$name.Measured | Should -BeTrue -Because "$name should be measured" }
        @($health.NotMeasured).Count | Should -Be 0
        $health.Memory.UsedPercent | Should -Be 75
        $health.Updates.DaysSinceLastInstall | Should -Be 10
        $health.PendingUpdates.Total | Should -Be 3
        @($health.Disks.Drives).Count | Should -Be 2
    }

    It 'HE-18 asks the update catalog in exactly one bounded job and the system image in none' {
        $null = Get-SwHealth -Now $script:Now
        $script:JobCalls | Should -Be 1
        Should -Invoke Get-SwImageHealth -Times 0 -Exactly
    }

    It 'S-3 shows nothing, asks nothing and writes nothing: no spinner, no host output, no writer, no question, no operation log' {
        $out = @(Get-SwHealth -Now $script:Now *>&1)
        $out.Count | Should -Be 1
        ($out[0] -is [System.Management.Automation.InformationRecord]) | Should -BeFalse
        Should -Invoke Start-SwSpinner -Times 0 -Exactly
        Should -Invoke Stop-SwSpinner -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
        Should -Invoke Write-SwInfo -Times 0 -Exactly
        Should -Invoke Write-SwSuccess -Times 0 -Exactly
        Should -Invoke Write-SwWarning -Times 0 -Exactly
        Should -Invoke Write-SwError -Times 0 -Exactly
        Should -Invoke Write-SwDryRun -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Clear-Host -Times 0 -Exactly
    }

    It 'S-3 changes no file: the test drive is unchanged by a run' {
        $before = @(Get-ChildItem -LiteralPath $TestDrive -Recurse -Force | ForEach-Object { $_.FullName } | Sort-Object)
        $null = Get-SwHealth -Now $script:Now
        $after = @(Get-ChildItem -LiteralPath $TestDrive -Recurse -Force | ForEach-Object { $_.FullName } | Sort-Object)
        $after | Should -Be $before
    }

    It 'S-9 every CIM query of the run is made through the seam with a time limit that is passed on or left to the default' {
        $null = Get-SwHealth -Now $script:Now
        $script:CimCalls.Count | Should -BeGreaterThan 5
        foreach ($call in $script:CimCalls) {
            if ($call.HasTimeout) { $call.TimeoutSeconds | Should -BeGreaterThan 0 }
        }
    }

    It 'S-10 a part that cannot be read is never healthy, zero or none: all queries fail' {
        foreach ($class in 'win32_logicaldisk', 'win32_operatingsystem', 'win32_quickfixengineering', 'win32_volume', 'msft_physicaldisk', 'msft_partition', 'msft_disk') {
            $script:CimThrow[$class] = 'query failed'
        }
        Mock Invoke-SwBoundedJob { [pscustomobject]@{ Completed = $false; TimedOut = $true; Output = @(); Error = 'time limit' } }
        Set-RegThrow 'LocalMachine' 'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending' 'denied'
        $health = Get-SwHealth -Now $script:Now
        foreach ($name in 'Disks', 'Memory', 'Uptime', 'Updates', 'PendingUpdates') { $health.$name.Measured | Should -BeFalse -Because "$name must be not measured" }
        $health.Memory.UsedBytes | Should -BeNullOrEmpty
        $health.Uptime.UptimeDays | Should -BeNullOrEmpty
        $health.PendingUpdates.Total | Should -BeNullOrEmpty
        $health.Reboot.Pending | Should -BeNullOrEmpty
        @($health.Findings).Count | Should -Be 0
        @($health.NotMeasured).Count | Should -BeGreaterOrEqual 5
    }
}

Describe 'Get-SwHealth on real Windows' {
    It 'HE-18 [W] reads the real system: every part is measured or has a reason, and the run gives one object' {
        Assert-Windows
        $all = @(Get-SwHealth)
        $all.Count | Should -Be 1
        $health = $all[0]
        foreach ($name in $script:PartOrder) {
            $health.$name.Measured | Should -BeOfType [bool]
            if (-not $health.$name.Measured) { $health.$name.Reason | Should -Not -BeNullOrEmpty }
        }
        @($health.NotMeasured).Count | Should -BeLessOrEqual 7
    }
}

# ============================================================================
# Get-SwHealthFindings (HE-20)
# ============================================================================

Describe 'Get-SwHealthFindings' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'HE-20 gives an empty array, and no error, for an object without parts' {
        $found = @(Get-SwHealthFindings -Health ([pscustomobject]@{}))
        $found.Count | Should -Be 0
    }

    It 'HE-20 gives nothing for parts and fields that are missing, $null or of the wrong kind' {
        $weird = [pscustomobject]@{ Disks = $null; Memory = 5; Updates = 'text'; PendingUpdates = @{}; Reboot = $null; Startup = [pscustomobject]@{ Measured = $true } }
        $found = @(Get-SwHealthFindings -Health $weird)
        $found.Count | Should -Be 0
    }

    It 'HE-20 gives nothing for an object that is partly filled' {
        $half = [pscustomobject]@{ Disks = [pscustomobject]@{ Measured = $true }; Updates = [pscustomobject]@{ Measured = $true }; Reboot = [pscustomobject]@{ Measured = $true } }
        @(Get-SwHealthFindings -Health $half).Count | Should -Be 0
    }

    It 'HE-20 an unhealthy physical disk: DiskUnhealthy with the fixed text and hint' {
        $found = Get-Found (New-Findable -PhysicalItems @((New-PhysItem 'Backup HDD' 'Unhealthy')))
        $found.Count | Should -Be 1
        $found[0].Id | Should -BeExactly 'DiskUnhealthy'
        $found[0].Text | Should -BeExactly 'Disk Backup HDD reports Unhealthy'
        $found[0].Hint | Should -BeExactly 'Back up your data now'
    }

    It 'HE-20 a physical disk with a warning: DiskWarning with the fixed text and hint' {
        $found = Get-Found (New-Findable -PhysicalItems @((New-PhysItem 'Backup HDD' 'Warning')))
        $found.Count | Should -Be 1
        $found[0].Id | Should -BeExactly 'DiskWarning'
        $found[0].Text | Should -BeExactly 'Disk Backup HDD reports Warning'
        $found[0].Hint | Should -BeExactly 'Back up your data; the disk may fail'
    }

    It 'HE-20 a disk that is healthy or of unknown health gives no finding and no advice to back up' {
        $found = Get-Found (New-Findable -PhysicalItems @((New-PhysItem 'System SSD' 'Healthy'), (New-PhysItem 'RAID volume' 'Unknown')))
        $found.Count | Should -Be 0
    }

    It 'HE-20 a drive with a disk that warns or is unhealthy gives a finding for the name of the disk' -ForEach @(
        @{ State = 'Warning'; Id = 'DiskWarning' }
        @{ State = 'Unhealthy'; Id = 'DiskUnhealthy' }
    ) {
        $found = Get-Found (New-Findable -Drives @((New-DriveRow 'C:' $State 'System SSD')))
        $found.Count | Should -Be 1
        $found[0].Id | Should -BeExactly $Id
        $found[0].Text | Should -BeExactly ('Disk System SSD reports ' + $State)
    }

    It 'HE-20 a drive with the health NotRead or Healthy gives no finding' {
        $found = Get-Found (New-Findable -Drives @((New-DriveRow 'C:' 'NotRead' 'System SSD'), (New-DriveRow 'D:' 'Healthy' 'Data HDD')))
        $found.Count | Should -Be 0
    }

    It 'HE-20 a drive without a disk name is named with the prefix drive and its letter' {
        $found = Get-Found (New-Findable -Drives @((New-DriveRow 'D:' 'Unhealthy' $null)))
        $found.Count | Should -Be 1
        $found[0].Text | Should -BeExactly 'Disk drive D: reports Unhealthy'
    }

    It 'HE-20 one finding for each disk name, without regard to letter case, and the worst state wins' {
        $found = Get-Found (New-Findable -PhysicalItems @((New-PhysItem 'Samsung SSD' 'Warning')) -Drives @((New-DriveRow 'C:' 'Unhealthy' 'samsung ssd')))
        $found.Count | Should -Be 1
        $found[0].Id | Should -BeExactly 'DiskUnhealthy'
        $found[0].Text | Should -BeExactly 'Disk Samsung SSD reports Unhealthy'
    }

    It 'HE-20 one finding for a disk under two drives' {
        $found = Get-Found (New-Findable -Drives @((New-DriveRow 'C:' 'Warning' 'Shared Disk'), (New-DriveRow 'D:' 'Warning' 'Shared Disk')))
        $found.Count | Should -Be 1
    }

    It 'HE-20 two different disks give two findings' {
        $found = Get-Found (New-Findable -PhysicalItems @((New-PhysItem 'Disk One' 'Unhealthy'), (New-PhysItem 'Disk Two' 'Warning')))
        $found.Count | Should -Be 2
        @($found | ForEach-Object { $_.Text } | Sort-Object) | Should -Be @('Disk Disk One reports Unhealthy', 'Disk Disk Two reports Warning')
    }

    It 'HE-20 a disk name goes through the replacement of control characters and direction marks' {
        $name = 'Disk' + [char]27 + '[31m' + [char]13 + 'X' + [char]0x202E + 'Y'
        $found = Get-Found (New-Findable -PhysicalItems @((New-PhysItem $name 'Unhealthy')))
        $found.Count | Should -Be 1
        Test-DirtyText $found[0].Text | Should -BeFalse
        $found[0].Text.Contains([string][char]27) | Should -BeFalse
        $found[0].Text | Should -Match '^Disk Disk'
    }

    It 'HE-20 important updates pending: ImportantUpdates, one update in the singular' {
        $found = Get-Found (New-Findable -PendingImportant 1)
        $found.Count | Should -Be 1
        $found[0].Id | Should -BeExactly 'ImportantUpdates'
        $found[0].Text | Should -BeExactly '1 important update pending'
        $found[0].Hint | Should -BeExactly 'Open Windows Update'
    }

    It 'HE-20 important updates pending: the plural for three' {
        $found = Get-Found (New-Findable -PendingImportant 3)
        $found[0].Text | Should -BeExactly '3 important updates pending'
    }

    It 'HE-20 no important update, only optional ones: no finding' {
        (Get-Found (New-Findable -PendingImportant 0)).Count | Should -Be 0
    }

    It 'HE-20 pending updates that are not measured give no finding, even with a count left over' {
        $h = New-Findable
        $h | Add-Member -NotePropertyName PendingUpdates -NotePropertyValue ([pscustomobject]@{ Measured = $false; Reason = 'time limit'; Total = $null; Important = 5 })
        (Get-Found $h).Count | Should -Be 0
    }

    It 'HE-20 the last update is old: UpdatesOld, with the days in the text' {
        $found = Get-Found (New-Findable -Days 46)
        $found.Count | Should -Be 1
        $found[0].Id | Should -BeExactly 'UpdatesOld'
        $found[0].Text | Should -BeExactly 'Last update installed 46 days ago'
        $found[0].Hint | Should -BeExactly 'Open Windows Update'
    }

    It 'HE-20 45 days is not old, 46 is' -ForEach @(
        @{ Days = 45; Count = 0 }
        @{ Days = 46; Count = 1 }
        @{ Days = 0; Count = 0 }
        @{ Days = 400; Count = 1 }
    ) {
        (Get-Found (New-Findable -Days $Days)).Count | Should -Be $Count
    }

    It 'HE-20 an update date that is not measured or unknown gives no finding' {
        $h = New-Findable
        $h | Add-Member -NotePropertyName Updates -NotePropertyValue ([pscustomobject]@{ Measured = $false; Reason = 'ambiguous date format'; LastInstalledOn = $null; DaysSinceLastInstall = $null; Recent = @() })
        (Get-Found $h).Count | Should -Be 0
        $h2 = New-Findable
        $h2 | Add-Member -NotePropertyName Updates -NotePropertyValue ([pscustomobject]@{ Measured = $true; Reason = $null; LastInstalledOn = $null; DaysSinceLastInstall = $null; Recent = @() })
        (Get-Found $h2).Count | Should -Be 0
    }

    It 'HE-20 a pending restart: RestartPending with the fixed text and hint' {
        $found = Get-Found (New-Findable -RebootPending $true)
        $found.Count | Should -Be 1
        $found[0].Id | Should -BeExactly 'RestartPending'
        $found[0].Text | Should -BeExactly 'Restart pending'
        $found[0].Hint | Should -BeExactly 'Restart Windows'
    }

    It 'HE-20 a restart state that is false, $null or not exactly $true gives no finding: <Label>' -ForEach @(
        @{ Label = 'false'; Value = $false }
        @{ Label = '$null'; Value = $null }
        @{ Label = 'the number 1'; Value = 1 }
        @{ Label = 'the text True'; Value = 'True' }
    ) {
        $h = New-Findable
        $h | Add-Member -NotePropertyName Reboot -NotePropertyValue ([pscustomobject]@{ Measured = $true; Reason = $null; Pending = $Value; Markers = @() })
        (Get-Found $h).Count | Should -Be 0
    }

    It 'HE-20 gives the findings in the order of the disks, the important updates, the old update and the restart' {
        $h = New-Findable -PhysicalItems @((New-PhysItem 'Backup HDD' 'Unhealthy')) -PendingImportant 2 -Days 60 -RebootPending $true
        Get-FoundIds $h | Should -Be @('DiskUnhealthy', 'ImportantUpdates', 'UpdatesOld', 'RestartPending')
    }

    It 'HE-20 every finding has an id, a text and a hint, all text' {
        $h = New-Findable -PhysicalItems @((New-PhysItem 'Backup HDD' 'Warning')) -PendingImportant 2 -Days 60 -RebootPending $true
        foreach ($finding in (Get-Found $h)) {
            $finding.Id | Should -BeOfType [string]
            $finding.Text | Should -BeOfType [string]
            $finding.Hint | Should -BeOfType [string]
            $finding.Text | Should -Not -BeNullOrEmpty
            $finding.Hint | Should -Not -BeNullOrEmpty
        }
    }

    It 'HE-20 never gives a finding for the things that are not problems: unknown values, optional updates, many startup apps, long uptime, an old optimization date, volume health' {
        $h = [pscustomobject]@{
            IsAdmin = $false
            Disks = [pscustomobject]@{
                Measured = $true; Reason = $null
                Drives = @((New-DriveRow 'C:' 'NotRead' 'System SSD'))
                PhysicalDisks = [pscustomobject]@{ Measured = $true; Reason = $null; Items = @((New-PhysItem 'RAID volume' 'Unknown')) }
            }
            Memory = [pscustomobject]@{ Measured = $true; Reason = $null; TotalBytes = [long]1; FreeBytes = [long]0; UsedBytes = [long]1; UsedPercent = 100.0 }
            Uptime = [pscustomobject]@{ Measured = $true; Reason = $null; LastBoot = $script:Now.AddDays(-900); UptimeDays = 900.0 }
            Updates = [pscustomobject]@{ Measured = $false; Reason = 'ambiguous date format'; LastInstalledOn = $null; DaysSinceLastInstall = $null; Recent = @() }
            PendingUpdates = [pscustomobject]@{ Measured = $true; Reason = $null; Total = 40; Important = 0 }
            Startup = [pscustomobject]@{ Measured = $true; Reason = $null; Count = 80; Registered = 99; Entries = @(); Missing = @('HKLM Run') }
            Reboot = [pscustomobject]@{ Measured = $false; Reason = 'denied'; Pending = $null; Markers = @() }
        }
        (Get-Found $h).Count | Should -Be 0
    }

    It 'HE-20 does not give the findings that only the command adds: image, files' {
        $h = New-Findable -PhysicalItems @((New-PhysItem 'Backup HDD' 'Unhealthy')) -PendingImportant 2 -Days 60 -RebootPending $true
        foreach ($id in (Get-FoundIds $h)) { $id | Should -Not -BeIn @('ImageRepairable', 'ImageNonRepairable', 'FilesUnrepaired') }
    }

    It 'HE-20 writes nothing' {
        $h = New-Findable -PhysicalItems @((New-PhysItem 'Backup HDD' 'Unhealthy')) -RebootPending $true
        $null = Get-Found $h
        Should -Invoke Write-Host -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }
}
