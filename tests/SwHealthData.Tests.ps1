# Sweepr - tests for the data functions of lib\core\health.ps1: memory, uptime, installed updates, pending restart, pending
# updates from the local catalog, power supply and the check of the system image.
#
# The rule numbers in the test names (HE-, S-) number the rules and the safety invariants of the system state behavior; each
# rule and invariant has at least one test. The other test files of the module are SwHealthLoad, SwHealthDisks,
# SwHealthStartup, SwHealthReport, SwHealthInterrupt and SwHealthAst.
#
# Interface pinned here (lib\core\health.ps1):
#   Get-SwMemoryInfo        Measured, Reason, TotalBytes, FreeBytes, UsedBytes ([long]), UsedPercent ([double])
#   Get-SwUptimeInfo [-Now] Measured, Reason, LastBoot ([datetime]), UptimeDays ([double])
#   Get-SwUpdateInfo [-Count 5] [-Now]   Measured, Reason, LastInstalledOn, DaysSinceLastInstall, Recent (Id, Description, InstalledOn)
#   Get-SwRebootInfo        Measured, Reason, Pending ([bool] or $null), Markers ([string[]])
#   Get-SwPendingUpdates [-TimeoutSeconds 10]   Measured, Reason, Total, Important
#   Get-SwPowerState        State (external, battery, unknown)
#   Get-SwImageHealth [-TimeoutSeconds 120]     Measured, Reason, State, TimedOut
#
# Seams used with Mock: Invoke-SwCimQuery (a table of answers per class), Read-SwRegistryKey (a table of keys),
# Invoke-SwBoundedJob, Get-SwSystemPowerStatus, Get-SwHealthNow; New-Object (for the update session) is a stand-in function. Nothing real is queried;
# Repair-WindowsImage is a stand-in function.
#
# Platform notes:
#   - No test needs real Windows; the data comes from stand-ins for the system queries.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:MemoryCases = @(
        @{ Label = 'free space is larger than the total'; Total = 8388608; Free = 9000000 }
        @{ Label = 'free space is negative'; Total = 8388608; Free = -1 }
        @{ Label = 'the total is 0'; Total = 0; Free = 0 }
        @{ Label = 'the total is negative'; Total = -5; Free = 1 }
        @{ Label = 'the total is $null'; Total = $null; Free = 100 }
        @{ Label = 'the free space is $null'; Total = 8388608; Free = $null }
    )
    $script:DateTexts = @(
        @{ Text = '10/23/2013'; Expected = [datetime]::new(2013, 10, 23) }
        @{ Text = '1/5/2026'; Expected = [datetime]::new(2026, 1, 5) }
        @{ Text = '01/05/2026'; Expected = [datetime]::new(2026, 1, 5) }
        @{ Text = '10/23/2013 8:05:00 AM'; Expected = [datetime]::new(2013, 10, 23) }
        @{ Text = '12/1/2025 11:59:59 PM'; Expected = [datetime]::new(2025, 12, 1) }
    )
    $script:AmbiguousTexts = @(
        @{ Text = '25/10/2026' }
        @{ Text = '23-10-2013' }
        @{ Text = '23.10.2013' }
        @{ Text = '2026-10-23' }
        @{ Text = 'yesterday' }
        @{ Text = '13/13/2026' }
    )
    $script:ImageStates = @(
        @{ Raw = 'Healthy' }
        @{ Raw = 'Repairable' }
        @{ Raw = 'NonRepairable' }
    )
    $script:BadImageStates = @(
        @{ Raw = 'healthy' }
        @{ Raw = 'HEALTHY' }
        @{ Raw = 'Unknown' }
        @{ Raw = '' }
        @{ Raw = ' Healthy' }
        @{ Raw = 'Healthy ' }
        @{ Raw = 'Not repairable' }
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

    function script:New-OsObject {
        param($Total = 8388608, $Free = 2097152, $Boot = $script:Now.AddDays(-2.5), [switch]$NoFree, [switch]$NoTotal)
        $object = [ordered]@{ LastBootUpTime = $Boot }
        if (-not $NoTotal) { $object['TotalVisibleMemorySize'] = $Total }
        if (-not $NoFree) { $object['FreePhysicalMemory'] = $Free }
        [pscustomobject]$object
    }
    # A hotfix as the CIM query gives it: the raw value of InstalledOn is behind CimInstanceProperties. The typed property
    # InstalledOn is deliberately a different, wrong date: the function must read the raw value.
    function script:New-Hotfix([string]$Id, $Raw, [string]$Description = 'Security Update') {
        [pscustomobject]@{
            HotFixID = $Id
            Description = $Description
            InstalledOn = [datetime]::new(1999, 1, 1)
            CimInstanceProperties = @{ InstalledOn = [pscustomobject]@{ Value = $Raw } }
        }
    }
    $script:CbsKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
    $script:WuKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Memory (HE-6)
# ============================================================================

Describe 'Get-SwMemoryInfo' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        $script:CimData['win32_operatingsystem'] = @(New-OsObject)
    }
    AfterEach { Stop-Case }

    It 'HE-6 converts kilobytes to bytes: 8388608 KB total and 2097152 KB free are 8589934592, 2147483648 and 6442450944 bytes used, 75 percent' {
        $all = @(Get-SwMemoryInfo)
        $all.Count | Should -Be 1
        $info = $all[0]
        $info.Measured | Should -BeTrue
        $info.Reason | Should -BeNullOrEmpty
        $info.TotalBytes | Should -Be 8589934592
        $info.FreeBytes | Should -Be 2147483648
        $info.UsedBytes | Should -Be 6442450944
        $info.UsedPercent | Should -Be 75
        $info.TotalBytes | Should -BeOfType [long]
        $info.FreeBytes | Should -BeOfType [long]
        $info.UsedBytes | Should -BeOfType [long]
        $info.UsedPercent | Should -BeOfType [double]
    }

    It 'HE-6 asks Win32_OperatingSystem' {
        $null = Get-SwMemoryInfo
        @(Get-CimCalls 'Win32_OperatingSystem').Count | Should -BeGreaterThan 0
    }

    It 'HE-6 rounds the used percent to one place, half away from zero: 9 of 400 KB used is 2.3' {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Total 400 -Free 391)
        (Get-SwMemoryInfo).UsedPercent | Should -Be 2.3
    }

    It 'HE-6 rounds a third to 66.7' {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Total 3 -Free 1)
        (Get-SwMemoryInfo).UsedPercent | Should -Be 66.7
    }

    It 'HE-6 is measured when nothing is free and when everything is free' -ForEach @(
        @{ Free = 0; Used = 100 }
        @{ Free = 1000; Used = 0 }
    ) {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Total 1000 -Free $Free)
        $info = Get-SwMemoryInfo
        $info.Measured | Should -BeTrue
        $info.UsedPercent | Should -Be $Used
    }

    It 'HE-6 is not measured, with a reason and no values, when <Label>' -ForEach $script:MemoryCases {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Total $Total -Free $Free)
        $info = Get-SwMemoryInfo
        $info.Measured | Should -BeFalse
        $info.Reason | Should -Not -BeNullOrEmpty
        $info.TotalBytes | Should -BeNullOrEmpty
        $info.FreeBytes | Should -BeNullOrEmpty
        $info.UsedBytes | Should -BeNullOrEmpty
        $info.UsedPercent | Should -BeNullOrEmpty
    }

    It 'HE-6 is not measured when the free-memory property is missing' {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -NoFree)
        $info = Get-SwMemoryInfo
        $info.Measured | Should -BeFalse
        $info.UsedBytes | Should -BeNullOrEmpty
    }

    It 'HE-6 is not measured when the total-memory property is missing' {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -NoTotal)
        (Get-SwMemoryInfo).Measured | Should -BeFalse
    }

    It 'HE-6 is not measured when the query gives nothing' {
        $script:CimData['win32_operatingsystem'] = @()
        $info = Get-SwMemoryInfo
        $info.Measured | Should -BeFalse
        $info.UsedPercent | Should -BeNullOrEmpty
    }

    It 'HE-6 is not measured, with the message as the reason, when the query fails' {
        $script:CimThrow['win32_operatingsystem'] = 'memory query failed'
        $all = @(Get-SwMemoryInfo)
        $all.Count | Should -Be 1
        $all[0].Measured | Should -BeFalse
        $all[0].Reason | Should -Match 'memory query failed'
        $all[0].TotalBytes | Should -BeNullOrEmpty
    }
}

# ============================================================================
# Uptime (HE-7)
# ============================================================================

Describe 'Get-SwUptimeInfo' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        $script:CimData['win32_operatingsystem'] = @(New-OsObject)
    }
    AfterEach { Stop-Case }

    It 'HE-7 gives the last boot and the uptime in days: started 2026-10-20 08:00, now 2026-10-22 20:00 is 2.5' {
        $boot = [datetime]::new(2026, 10, 20, 8, 0, 0)
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Boot $boot)
        $all = @(Get-SwUptimeInfo -Now ([datetime]::new(2026, 10, 22, 20, 0, 0)))
        $all.Count | Should -Be 1
        $info = $all[0]
        $info.Measured | Should -BeTrue
        $info.Reason | Should -BeNullOrEmpty
        $info.LastBoot | Should -Be $boot
        $info.LastBoot | Should -BeOfType [datetime]
        $info.UptimeDays | Should -Be 2.5
        $info.UptimeDays | Should -BeOfType [double]
    }

    It 'HE-7 rounds the days to one place, half away from zero: 30 hours is 1.3' {
        $boot = [datetime]::new(2026, 10, 20, 0, 0, 0)
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Boot $boot)
        (Get-SwUptimeInfo -Now $boot.AddHours(30)).UptimeDays | Should -Be 1.3
    }

    It 'HE-7 takes the time from Get-SwHealthNow when -Now is missing' {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Boot $script:Now.AddDays(-4))
        (Get-SwUptimeInfo).UptimeDays | Should -Be 4
        Should -Invoke Get-SwHealthNow -Times 1 -Exactly
    }

    It 'HE-7 is measured with 0 days for a boot at the moment of the run' {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Boot $script:Now)
        $info = Get-SwUptimeInfo -Now $script:Now
        $info.Measured | Should -BeTrue
        $info.UptimeDays | Should -Be 0
    }

    It 'HE-7 is not measured when the boot time is not a [datetime]: <Label>' -ForEach @(
        @{ Label = 'a string'; Boot = '20261020080000.000000+000' }
        @{ Label = 'a number'; Boot = 12345 }
        @{ Label = '$null'; Boot = $null }
    ) {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Boot $Boot)
        $info = Get-SwUptimeInfo -Now $script:Now
        $info.Measured | Should -BeFalse
        $info.Reason | Should -Not -BeNullOrEmpty
        $info.LastBoot | Should -BeNullOrEmpty
        $info.UptimeDays | Should -BeNullOrEmpty
    }

    It 'HE-7 is not measured when the boot time is missing' {
        $script:CimData['win32_operatingsystem'] = @([pscustomobject]@{ TotalVisibleMemorySize = 1; FreePhysicalMemory = 1 })
        (Get-SwUptimeInfo -Now $script:Now).Measured | Should -BeFalse
    }

    It 'HE-7 is not measured when the boot time lies after the time of the run' {
        $script:CimData['win32_operatingsystem'] = @(New-OsObject -Boot $script:Now.AddMinutes(5))
        $info = Get-SwUptimeInfo -Now $script:Now
        $info.Measured | Should -BeFalse
        $info.UptimeDays | Should -BeNullOrEmpty
    }

    It 'HE-7 is not measured when the query gives nothing or fails' -ForEach @(
        @{ Mode = 'nothing' }
        @{ Mode = 'throw' }
    ) {
        if ($Mode -eq 'throw') { $script:CimThrow['win32_operatingsystem'] = 'uptime query failed' } else { $script:CimData['win32_operatingsystem'] = @() }
        $info = Get-SwUptimeInfo -Now $script:Now
        $info.Measured | Should -BeFalse
        $info.UptimeDays | Should -BeNullOrEmpty
        if ($Mode -eq 'throw') { $info.Reason | Should -Match 'uptime query failed' }
    }
}

# ============================================================================
# Installed updates (HE-8)
# ============================================================================

Describe 'Get-SwUpdateInfo' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
    }
    AfterEach { Stop-Case }

    It 'HE-8 asks Win32_QuickFixEngineering and gives the newest date, the days since then and the newest entries first' {
        $script:CimData['win32_quickfixengineering'] = @(
            (New-Hotfix 'KB5000001' ([datetime]::new(2026, 8, 12)))
            (New-Hotfix 'KB5000002' ([datetime]::new(2026, 10, 8)))
            (New-Hotfix 'KB5000003' $null)
            (New-Hotfix 'KB5000004' ([datetime]::new(2026, 9, 10)))
        )
        $all = @(Get-SwUpdateInfo -Count 2 -Now $script:Now)
        $all.Count | Should -Be 1
        $info = $all[0]
        @(Get-CimCalls 'Win32_QuickFixEngineering').Count | Should -BeGreaterThan 0
        $info.Measured | Should -BeTrue
        $info.Reason | Should -BeNullOrEmpty
        @($info.Recent | ForEach-Object { $_.Id }) | Should -Be @('KB5000002', 'KB5000004')
        $info.LastInstalledOn.Date | Should -Be ([datetime]::new(2026, 10, 8))
        $info.DaysSinceLastInstall | Should -Be 54
        $info.DaysSinceLastInstall | Should -BeOfType [int]
    }

    It 'HE-8 gives id, description and date of each recent entry' {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000002' ([datetime]::new(2026, 10, 8)) 'Update'))
        $info = Get-SwUpdateInfo -Now $script:Now
        $entry = @($info.Recent)[0]
        $entry.Id | Should -BeExactly 'KB5000002'
        $entry.Description | Should -BeExactly 'Update'
        $entry.InstalledOn | Should -BeOfType [datetime]
        $entry.InstalledOn.Date | Should -Be ([datetime]::new(2026, 10, 8))
    }

    It 'HE-8 reads the raw value of InstalledOn, not the typed property' {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000002' ([datetime]::new(2026, 10, 8))))
        $info = Get-SwUpdateInfo -Now $script:Now
        $info.LastInstalledOn.Year | Should -Be 2026
    }

    It 'HE-8 orders entries of the same date by id, ascending: KB5000009 before KB5000010' {
        $script:CimData['win32_quickfixengineering'] = @(
            (New-Hotfix 'KB5000010' ([datetime]::new(2026, 10, 8)))
            (New-Hotfix 'KB5000009' ([datetime]::new(2026, 10, 8)))
        )
        $info = Get-SwUpdateInfo -Count 2 -Now $script:Now
        @($info.Recent | ForEach-Object { $_.Id }) | Should -Be @('KB5000009', 'KB5000010')
    }

    It 'HE-8 gives at most five entries by default and at most Count entries' {
        $entries = @()
        for ($i = 1; $i -le 7; $i++) { $entries += (New-Hotfix ('KB50000' + $i.ToString('00')) ([datetime]::new(2026, 9, $i))) }
        $script:CimData['win32_quickfixengineering'] = $entries
        @((Get-SwUpdateInfo -Now $script:Now).Recent).Count | Should -Be 5
        @((Get-SwUpdateInfo -Count 3 -Now $script:Now).Recent).Count | Should -Be 3
        @((Get-SwUpdateInfo -Count 10 -Now $script:Now).Recent).Count | Should -Be 7
        @((Get-SwUpdateInfo -Now $script:Now).Recent)[0].Id | Should -BeExactly 'KB5000007'
    }

    It 'HE-8 reads a 16-digit hexadecimal text as a FILETIME' -ForEach @(
        @{ Text = '01d9c5a1b2c3d4e5' }
        @{ Text = '0x01d9c5a1b2c3d4e5' }
        @{ Text = '01D9C5A1B2C3D4E5' }
    ) {
        $expected = [datetime]::FromFileTimeUtc([Convert]::ToInt64('01d9c5a1b2c3d4e5', 16)).ToLocalTime()
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000002' $Text))
        $info = Get-SwUpdateInfo -Now ([datetime]::new(2030, 1, 1))
        $info.Measured | Should -BeTrue
        $info.LastInstalledOn.Date | Should -Be $expected.Date
    }

    It 'HE-8 reads the text <Text> in the month-first format' -ForEach $script:DateTexts {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000002' $Text))
        $info = Get-SwUpdateInfo -Now ([datetime]::new(2030, 1, 1))
        $info.Measured | Should -BeTrue
        $info.LastInstalledOn.Date | Should -Be $Expected
    }

    It 'HE-8 reads the month-first format the same under the culture de-DE' {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000002' '10/23/2013'))
        $info = Use-Culture 'de-DE' { Get-SwUpdateInfo -Now ([datetime]::new(2030, 1, 1)) }
        $info.Measured | Should -BeTrue
        $info.LastInstalledOn.Date | Should -Be ([datetime]::new(2013, 10, 23))
    }

    It 'HE-8 ignores entries without a date: empty text and $null' -ForEach @(
        @{ Raw = '' }
        @{ Raw = $null }
    ) {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000001' $Raw), (New-Hotfix 'KB5000002' ([datetime]::new(2026, 10, 8))))
        $info = Get-SwUpdateInfo -Now $script:Now
        $info.Measured | Should -BeTrue
        @($info.Recent).Count | Should -Be 1
    }

    It 'HE-8 is measured, with no date, when the query works but no entry has a date' {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000001' $null), (New-Hotfix 'KB5000002' ''))
        $info = Get-SwUpdateInfo -Now $script:Now
        $info.Measured | Should -BeTrue
        $info.LastInstalledOn | Should -BeNullOrEmpty
        $info.DaysSinceLastInstall | Should -BeNullOrEmpty
        @($info.Recent).Count | Should -Be 0
    }

    It 'HE-8 is measured, with no date, when the query gives no entry' {
        $script:CimData['win32_quickfixengineering'] = @()
        $info = Get-SwUpdateInfo -Now $script:Now
        $info.Measured | Should -BeTrue
        $info.LastInstalledOn | Should -BeNullOrEmpty
        @($info.Recent).Count | Should -Be 0
    }

    It 'HE-8 gives Recent as an array also for one entry and for none' {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000002' ([datetime]::new(2026, 10, 8))))
        (Get-SwUpdateInfo -Now $script:Now).PSObject.Properties['Recent'].Value -is [System.Array] | Should -BeTrue
        $script:CimData['win32_quickfixengineering'] = @()
        (Get-SwUpdateInfo -Now $script:Now).PSObject.Properties['Recent'].Value -is [System.Array] | Should -BeTrue
    }

    It 'HE-8 a text in another format makes the whole part not measured: <Text>' -ForEach $script:AmbiguousTexts {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000001' ([datetime]::new(2026, 10, 8))), (New-Hotfix 'KB5000002' $Text))
        $info = Get-SwUpdateInfo -Now $script:Now
        $info.Measured | Should -BeFalse
        $info.Reason | Should -BeExactly 'ambiguous date format'
        $info.LastInstalledOn | Should -BeNullOrEmpty
        $info.DaysSinceLastInstall | Should -BeNullOrEmpty
        @($info.Recent).Count | Should -Be 0
    }

    It 'HE-8 the dates 10/11/2026 and 25/10/2026 in one query make the part not measured' {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000001' '10/11/2026'), (New-Hotfix 'KB5000002' '25/10/2026'))
        $info = Get-SwUpdateInfo -Now $script:Now
        $info.Measured | Should -BeFalse
        $info.Reason | Should -BeExactly 'ambiguous date format'
    }

    It 'HE-8 ignores a date later than one day after the time of the run' {
        $script:CimData['win32_quickfixengineering'] = @(
            (New-Hotfix 'KB5000001' ([datetime]::new(2026, 10, 8)))
            (New-Hotfix 'KB5000002' $script:Now.AddDays(3))
        )
        $info = Get-SwUpdateInfo -Now $script:Now
        $info.LastInstalledOn.Date | Should -Be ([datetime]::new(2026, 10, 8))
        @($info.Recent).Count | Should -Be 1
    }

    It 'HE-8 gives 0 days for a date later the same day than the run (never negative)' {
        $now = [datetime]::new(2026, 12, 1, 0, 30, 0)
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000001' ([datetime]::new(2026, 12, 1, 23, 0, 0))))
        (Get-SwUpdateInfo -Now $now).DaysSinceLastInstall | Should -Be 0
    }

    It 'HE-8 counts the days between the dates, not between the times: <Days> days' -ForEach @(
        @{ Date = [datetime]::new(2026, 10, 17, 23, 59, 0); Days = 45 }
        @{ Date = [datetime]::new(2026, 10, 16, 0, 1, 0); Days = 46 }
        @{ Date = [datetime]::new(2026, 12, 1, 9, 0, 0); Days = 0 }
    ) {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000001' $Date))
        (Get-SwUpdateInfo -Now $script:Now).DaysSinceLastInstall | Should -Be $Days
    }

    It 'HE-8 takes the time from Get-SwHealthNow when -Now is missing' {
        $script:CimData['win32_quickfixengineering'] = @((New-Hotfix 'KB5000001' ([datetime]::new(2026, 11, 21))))
        (Get-SwUpdateInfo).DaysSinceLastInstall | Should -Be 10
        Should -Invoke Get-SwHealthNow -Times 1 -Exactly
    }

    It 'HE-8 is not measured, with the message as the reason, when the query fails' {
        $script:CimThrow['win32_quickfixengineering'] = 'hotfix query failed'
        $all = @(Get-SwUpdateInfo -Now $script:Now)
        $all.Count | Should -Be 1
        $all[0].Measured | Should -BeFalse
        $all[0].Reason | Should -Match 'hotfix query failed'
        $all[0].LastInstalledOn | Should -BeNullOrEmpty
        @($all[0].Recent).Count | Should -Be 0
    }
}

# ============================================================================
# Pending restart (HE-12)
# ============================================================================

Describe 'Get-SwRebootInfo' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
    }
    AfterEach { Stop-Case }

    It 'HE-12 finds no marker: not pending, measured, no markers' {
        $all = @(Get-SwRebootInfo)
        $all.Count | Should -Be 1
        $info = $all[0]
        $info.Measured | Should -BeTrue
        $info.Reason | Should -BeNullOrEmpty
        $info.Pending | Should -BeFalse
        $info.Pending | Should -BeOfType [bool]
        @($info.Markers).Count | Should -Be 0
    }

    It 'HE-12 reads the two keys from LocalMachine and no other' {
        $null = Get-SwRebootInfo
        @($script:RegCalls | ForEach-Object { $_.Hive } | Sort-Object -Unique) | Should -Be @('LocalMachine')
        $paths = @($script:RegCalls | ForEach-Object { $_.Path })
        $paths | Should -Contain $script:CbsKey
        $paths | Should -Contain $script:WuKey
        $paths.Count | Should -Be 2
    }

    It 'HE-12 never reads a path under Session Manager, so PendingFileRenameOperations is not evaluated' {
        $null = Get-SwRebootInfo
        @($script:RegCalls | Where-Object { $_.Path -match 'Session Manager' }).Count | Should -Be 0
        @($script:RegCalls | Where-Object { $_.Path -match 'ComputerName|Netlogon' }).Count | Should -Be 0
    }

    It 'HE-12 the key RebootRequired alone is pending with the marker WindowsUpdate' {
        Set-Reg 'LocalMachine' $script:WuKey (New-RegKey)
        $info = Get-SwRebootInfo
        $info.Pending | Should -BeTrue
        $info.Measured | Should -BeTrue
        @($info.Markers) | Should -Be @('WindowsUpdate')
    }

    It 'HE-12 the key RebootPending alone is pending with the marker CBS' {
        Set-Reg 'LocalMachine' $script:CbsKey (New-RegKey)
        $info = Get-SwRebootInfo
        $info.Pending | Should -BeTrue
        @($info.Markers) | Should -Be @('CBS')
    }

    It 'HE-12 both keys give both markers' {
        Set-Reg 'LocalMachine' $script:CbsKey (New-RegKey)
        Set-Reg 'LocalMachine' $script:WuKey (New-RegKey)
        $info = Get-SwRebootInfo
        $info.Pending | Should -BeTrue
        @($info.Markers).Count | Should -Be 2
        @($info.Markers) | Should -Contain 'CBS'
        @($info.Markers) | Should -Contain 'WindowsUpdate'
    }

    It 'HE-12 only the existence of the key counts, not its values' {
        Set-Reg 'LocalMachine' $script:CbsKey (New-RegKey -Values @((New-RegValue 'Anything' 'DWord' 0)))
        (Get-SwRebootInfo).Pending | Should -BeTrue
    }

    It 'HE-12 a marker that cannot be read, with the other missing, is not measured and not pending' {
        Set-RegThrow 'LocalMachine' $script:CbsKey 'not allowed'
        $info = Get-SwRebootInfo
        $info.Measured | Should -BeFalse
        $info.Pending | Should -BeNullOrEmpty
        $info.Reason | Should -Not -BeNullOrEmpty
        @($info.Markers).Count | Should -Be 0
    }

    It 'HE-12 the other marker that cannot be read is also not measured' {
        Set-RegThrow 'LocalMachine' $script:WuKey 'not allowed'
        $info = Get-SwRebootInfo
        $info.Measured | Should -BeFalse
        $info.Pending | Should -BeNullOrEmpty
    }

    It 'HE-12 a marker that is present wins over a marker that cannot be read' {
        Set-RegThrow 'LocalMachine' $script:CbsKey 'not allowed'
        Set-Reg 'LocalMachine' $script:WuKey (New-RegKey)
        $info = Get-SwRebootInfo
        $info.Measured | Should -BeTrue
        $info.Pending | Should -BeTrue
        @($info.Markers) | Should -Be @('WindowsUpdate')
    }

    It 'HE-12 both markers that cannot be read are not measured' {
        Set-RegThrow 'LocalMachine' $script:CbsKey 'not allowed'
        Set-RegThrow 'LocalMachine' $script:WuKey 'not allowed'
        $info = Get-SwRebootInfo
        $info.Measured | Should -BeFalse
        $info.Pending | Should -BeNullOrEmpty
    }

    It 'HE-12 gives Markers as an array for none, one and two markers' {
        (Get-SwRebootInfo).PSObject.Properties['Markers'].Value -is [System.Array] | Should -BeTrue
        Set-Reg 'LocalMachine' $script:WuKey (New-RegKey)
        (Get-SwRebootInfo).PSObject.Properties['Markers'].Value -is [System.Array] | Should -BeTrue
    }

    It 'HE-12 does not use the uptime as a marker' {
        $null = Get-SwRebootInfo
        @(Get-CimCalls 'Win32_OperatingSystem').Count | Should -Be 0
    }
}

# ============================================================================
# Pending updates from the local catalog (HE-14)
# ============================================================================

Describe 'Get-SwPendingUpdates' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        $script:JobCalls = [System.Collections.Generic.List[object]]::new()
        $script:JobAnswer = @{ Completed = $true; TimedOut = $false; Output = @(); Error = $null }
        Mock Invoke-SwBoundedJob {
            $script:JobCalls.Add([pscustomobject]@{ TimeoutSeconds = $PesterBoundParameters['TimeoutSeconds']; ScriptBlock = $PesterBoundParameters['ScriptBlock'] })
            [pscustomobject]$script:JobAnswer
        }
        # New-Object has no -ComObject on every platform, so it is shadowed by a function (a Mock could not bind the parameter).
        $script:ComRequests = [System.Collections.Generic.List[string]]::new()
        $script:ComFactory = $null
        function script:New-Object {
            param([string]$ComObject, [string]$TypeName, [object[]]$ArgumentList)
            $script:ComRequests.Add($ComObject)
            if ($null -eq $script:ComFactory) { throw 'a COM object was created in the process of the caller' }
            & $script:ComFactory
        }
    }
    AfterEach {
        Remove-Item -Path Function:\New-Object -ErrorAction SilentlyContinue
        Stop-Case
    }

    It 'HE-14 gives the counts when the job gives one object with Total 3 and Important 1' {
        $script:JobAnswer.Output = @([pscustomobject]@{ Total = 3; Important = 1 })
        $all = @(Get-SwPendingUpdates)
        $all.Count | Should -Be 1
        $info = $all[0]
        $info.Measured | Should -BeTrue
        $info.Reason | Should -BeNullOrEmpty
        $info.Total | Should -Be 3
        $info.Important | Should -Be 1
        $info.Total | Should -BeOfType [int]
        $info.Important | Should -BeOfType [int]
    }

    It 'HE-14 accepts 0 and 0 as measured' {
        $script:JobAnswer.Output = @([pscustomobject]@{ Total = 0; Important = 0 })
        $info = Get-SwPendingUpdates
        $info.Measured | Should -BeTrue
        $info.Total | Should -Be 0
    }

    It 'HE-14 runs exactly one job, with the time limit 10 by default' {
        $script:JobAnswer.Output = @([pscustomobject]@{ Total = 0; Important = 0 })
        $null = Get-SwPendingUpdates
        Should -Invoke Invoke-SwBoundedJob -Times 1 -Exactly
        $script:JobCalls[0].TimeoutSeconds | Should -Be 10
        $script:JobCalls[0].ScriptBlock | Should -BeOfType [scriptblock]
    }

    It 'HE-14 passes -TimeoutSeconds 2 on to the job' {
        $script:JobAnswer.Output = @([pscustomobject]@{ Total = 0; Important = 0 })
        $null = Get-SwPendingUpdates -TimeoutSeconds 2
        $script:JobCalls[0].TimeoutSeconds | Should -Be 2
    }

    It 'HE-14 is not measured, with no counts, for an answer that is not valid: <Label>' -ForEach @(
        @{ Label = 'Important larger than Total'; Output = @([pscustomobject]@{ Total = 1; Important = 2 }) }
        @{ Label = 'a negative total'; Output = @([pscustomobject]@{ Total = -1; Important = 0 }) }
        @{ Label = 'a negative important count'; Output = @([pscustomobject]@{ Total = 2; Important = -1 }) }
        @{ Label = 'a fraction'; Output = @([pscustomobject]@{ Total = 1.5; Important = 1 }) }
        @{ Label = 'no output'; Output = @() }
        @{ Label = 'two output objects'; Output = @([pscustomobject]@{ Total = 1; Important = 0 }, [pscustomobject]@{ Total = 1; Important = 0 }) }
        @{ Label = 'a missing property'; Output = @([pscustomobject]@{ Total = 1 }) }
        @{ Label = 'a $null value'; Output = @([pscustomobject]@{ Total = $null; Important = $null }) }
        @{ Label = 'text instead of an object'; Output = @('3') }
    ) {
        $script:JobAnswer.Output = $Output
        $info = Get-SwPendingUpdates
        $info.Measured | Should -BeFalse
        $info.Reason | Should -Not -BeNullOrEmpty
        $info.Total | Should -BeNullOrEmpty
        $info.Important | Should -BeNullOrEmpty
    }

    It 'HE-14 is not measured when the time limit is reached, and never 0' {
        $script:JobAnswer = @{ Completed = $false; TimedOut = $true; Output = @(); Error = 'time limit' }
        $info = Get-SwPendingUpdates
        $info.Measured | Should -BeFalse
        $info.Total | Should -BeNullOrEmpty
        $info.Important | Should -BeNullOrEmpty
        $info.Total | Should -Not -Be 0
    }

    It 'HE-14 is not measured when the job failed, with the error in the reason' {
        $script:JobAnswer = @{ Completed = $false; TimedOut = $false; Output = @(); Error = 'job failed here' }
        $info = Get-SwPendingUpdates
        $info.Measured | Should -BeFalse
        $info.Reason | Should -Match 'job failed here'
    }

    It 'HE-14 does not use the output of a job that did not complete' {
        $script:JobAnswer = @{ Completed = $false; TimedOut = $false; Output = @([pscustomobject]@{ Total = 5; Important = 1 }); Error = 'stopped' }
        (Get-SwPendingUpdates).Measured | Should -BeFalse
    }

    It 'HE-14 creates no update session in the process of the caller' {
        $script:JobAnswer.Output = @([pscustomobject]@{ Total = 0; Important = 0 })
        $null = Get-SwPendingUpdates
        $script:ComRequests.Count | Should -Be 0
    }

    It 'HE-14 shows no progress and writes nothing' {
        $script:JobAnswer.Output = @([pscustomobject]@{ Total = 0; Important = 0 })
        $null = Get-SwPendingUpdates
        Should -Invoke Start-SwSpinner -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
    }

    Context 'the script block of the job' {
        BeforeEach {
            $script:Searches = [System.Collections.Generic.List[string]]::new()
            $script:SearcherOnline = $true
            $script:Updates = @()
            Mock Invoke-SwBoundedJob {
                $script:JobCalls.Add([pscustomobject]@{ TimeoutSeconds = $PesterBoundParameters['TimeoutSeconds']; ScriptBlock = $PesterBoundParameters['ScriptBlock'] })
                $output = @(& $PesterBoundParameters['ScriptBlock'])
                [pscustomobject]@{ Completed = $true; TimedOut = $false; Output = $output; Error = $null }
            }
            $script:ComFactory = {
                $searcher = [pscustomobject]@{ Online = $true }
                $searcher | Add-Member -MemberType ScriptMethod -Name Search -Value {
                    param($criteria)
                    $script:Searches.Add([string]$criteria)
                    $script:SearcherOnline = $this.Online
                    [pscustomobject]@{ Updates = @($script:Updates) }
                }
                $session = [pscustomobject]@{}
                $session | Add-Member -MemberType ScriptMethod -Name CreateUpdateSearcher -Value { $searcher }.GetNewClosure()
                $session
            }
        }

        It 'HE-14 turns Online off and searches once for IsInstalled=0 and IsHidden=0' {
            $script:Updates = @([pscustomobject]@{ MsrcSeverity = 'Moderate' })
            $null = Get-SwPendingUpdates
            $script:ComRequests.Count | Should -Be 1
            $script:ComRequests[0] | Should -BeExactly 'Microsoft.Update.Session'
            $script:Searches.Count | Should -Be 1
            $script:Searches[0] | Should -BeExactly 'IsInstalled=0 and IsHidden=0'
            $script:SearcherOnline | Should -BeFalse
        }

        It 'HE-14 counts the hits, and the hits with the severity Critical or Important as important' {
            $script:Updates = @(
                [pscustomobject]@{ MsrcSeverity = 'Critical' }
                [pscustomobject]@{ MsrcSeverity = 'Important' }
                [pscustomobject]@{ MsrcSeverity = 'Moderate' }
                [pscustomobject]@{ MsrcSeverity = 'Low' }
                [pscustomobject]@{ MsrcSeverity = '' }
                [pscustomobject]@{ MsrcSeverity = $null }
            )
            $info = Get-SwPendingUpdates
            $info.Measured | Should -BeTrue
            $info.Total | Should -Be 6
            $info.Important | Should -Be 2
        }

        It 'HE-14 gives 0 and 0 for an empty catalog' {
            $script:Updates = @()
            $info = Get-SwPendingUpdates
            $info.Measured | Should -BeTrue
            $info.Total | Should -Be 0
            $info.Important | Should -Be 0
        }
    }
}

# ============================================================================
# Power supply (HE-15)
# ============================================================================

Describe 'Get-SwPowerState' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        $script:LineStatus = 'Online'
        $script:NoBattery = $true
        $script:PowerStatusCalls = 0
        Mock Get-SwSystemPowerStatus {
            $script:PowerStatusCalls++
            [pscustomobject]@{ PowerLineStatus = $script:LineStatus; NoSystemBattery = $script:NoBattery }
        }
        $script:CimData['win32_battery'] = @()
        function script:New-BatteryStatus($Active = $true, $PowerOnline = $true, $Discharging = $false) {
            [pscustomobject]@{ Active = $Active; PowerOnline = $PowerOnline; Discharging = $Discharging }
        }
        function script:Get-PowerResult { $all = @(Get-SwPowerState); $all.Count | Should -Be 1; $all[0] }
    }
    AfterEach { Stop-Case }

    It 'HE-15 no battery, line Online and NoSystemBattery true: external' {
        (Get-PowerResult).State | Should -BeExactly 'external'
    }

    It 'HE-15 asks Win32_Battery and the power line, and for no battery not BatteryStatus' {
        $null = Get-PowerResult
        @(Get-CimCalls 'Win32_Battery').Count | Should -Be 1
        @(Get-CimCalls 'BatteryStatus').Count | Should -Be 0
        $script:PowerStatusCalls | Should -BeGreaterThan 0
    }

    It 'HE-15 no battery and a line that is not known: unknown' {
        $script:LineStatus = 'Unknown'
        (Get-PowerResult).State | Should -BeExactly 'unknown'
    }

    It 'HE-15 no battery, line Online and NoSystemBattery false: unknown' {
        $script:NoBattery = $false
        (Get-PowerResult).State | Should -BeExactly 'unknown'
    }

    It 'HE-15 no battery, line Online and NoSystemBattery not known: external' {
        $script:NoBattery = $null
        (Get-PowerResult).State | Should -BeExactly 'external'
    }

    It 'HE-15 no battery and line Offline: battery' {
        $script:LineStatus = 'Offline'
        (Get-PowerResult).State | Should -BeExactly 'battery'
    }

    It 'HE-15 the query for batteries fails: unknown, and the state of the line is not enough' {
        $script:CimThrow['win32_battery'] = 'battery query failed'
        (Get-PowerResult).State | Should -BeExactly 'unknown'
    }

    It 'HE-15 one battery, on power and not discharging, line Online: external' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus))
        (Get-PowerResult).State | Should -BeExactly 'external'
    }

    It 'HE-15 asks BatteryStatus in the namespace root/wmi' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus))
        $null = Get-PowerResult
        $calls = @(Get-CimCalls 'BatteryStatus')
        $calls.Count | Should -Be 1
        $calls[0].Namespace | Should -BeExactly 'root/wmi'
    }

    It 'HE-15 one battery, on power and not discharging, line <Line>: <Expected>' -ForEach @(
        @{ Line = 'Online'; Expected = 'external' }
        @{ Line = 'Unknown'; Expected = 'unknown' }
        @{ Line = 'Offline'; Expected = 'battery' }
    ) {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus))
        $script:LineStatus = $Line
        (Get-PowerResult).State | Should -BeExactly $Expected
    }

    It 'HE-15 one battery that does not report power online and discharges: battery' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 1 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus -PowerOnline $false -Discharging $true))
        (Get-PowerResult).State | Should -BeExactly 'battery'
    }

    It 'HE-15 one battery, power online false: battery, whatever the line says' -ForEach @(
        @{ Line = 'Online' }
        @{ Line = 'Unknown' }
    ) {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 1 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus -PowerOnline $false -Discharging $false))
        $script:LineStatus = $Line
        (Get-PowerResult).State | Should -BeExactly 'battery'
    }

    It 'HE-15 one battery that discharges although power is online: battery' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 1 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus -PowerOnline $true -Discharging $true))
        (Get-PowerResult).State | Should -BeExactly 'battery'
    }

    It 'HE-15 the query BatteryStatus fails: unknown' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 })
        $script:CimThrow['batterystatus'] = 'wmi battery failed'
        (Get-PowerResult).State | Should -BeExactly 'unknown'
    }

    It 'HE-15 two batteries and one active object: unknown' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 }, [pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus))
        (Get-PowerResult).State | Should -BeExactly 'unknown'
    }

    It 'HE-15 two batteries and two active objects, both on power: external' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 }, [pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus), (New-BatteryStatus))
        (Get-PowerResult).State | Should -BeExactly 'external'
    }

    It 'HE-15 two batteries, one discharges: battery' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 }, [pscustomobject]@{ BatteryStatus = 1 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus), (New-BatteryStatus -PowerOnline $false -Discharging $true))
        (Get-PowerResult).State | Should -BeExactly 'battery'
    }

    It 'HE-15 an object that is not active is not counted: one battery, one active object and one inactive object, line Online' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus), (New-BatteryStatus -Active $false -PowerOnline $false -Discharging $true))
        (Get-PowerResult).State | Should -BeExactly 'external'
    }

    It 'HE-15 only an inactive object for one battery: unknown' {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @((New-BatteryStatus -Active $false))
        (Get-PowerResult).State | Should -BeExactly 'unknown'
    }

    It 'HE-15 a value that is missing or not a boolean: unknown (<Label>)' -ForEach @(
        @{ Label = 'PowerOnline $null'; Status = ([pscustomobject]@{ Active = $true; PowerOnline = $null; Discharging = $false }) }
        @{ Label = 'Discharging $null'; Status = ([pscustomobject]@{ Active = $true; PowerOnline = $true; Discharging = $null }) }
        @{ Label = 'PowerOnline text'; Status = ([pscustomobject]@{ Active = $true; PowerOnline = 'yes'; Discharging = $false }) }
        @{ Label = 'Discharging text'; Status = ([pscustomobject]@{ Active = $true; PowerOnline = $true; Discharging = 'no' }) }
        @{ Label = 'PowerOnline missing'; Status = ([pscustomobject]@{ Active = $true; Discharging = $false }) }
        @{ Label = 'Discharging missing'; Status = ([pscustomobject]@{ Active = $true; PowerOnline = $true }) }
    ) {
        $script:CimData['win32_battery'] = @([pscustomobject]@{ BatteryStatus = 2 })
        $script:CimData['batterystatus'] = @($Status)
        (Get-PowerResult).State | Should -BeExactly 'unknown'
    }

    It 'HE-15 gives only a state of the three words' -ForEach @(
        @{ Line = 'Online' }
        @{ Line = 'Offline' }
        @{ Line = 'Unknown' }
        @{ Line = 'Garbage' }
    ) {
        $script:LineStatus = $Line
        (Get-PowerResult).State | Should -BeIn @('external', 'battery', 'unknown')
    }

    It 'HE-15 a line state that is not one of the three words is not external' {
        $script:LineStatus = 'Garbage'
        (Get-PowerResult).State | Should -Not -BeExactly 'external'
    }
}

# ============================================================================
# Check of the system image (HE-17)
# ============================================================================

Describe 'Get-SwImageHealth' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        $script:JobCalls = [System.Collections.Generic.List[object]]::new()
        $script:JobAnswer = @{ Completed = $true; TimedOut = $false; Output = @('Healthy'); Error = $null }
        Mock Invoke-SwBoundedJob {
            $script:JobCalls.Add([pscustomobject]@{ TimeoutSeconds = $PesterBoundParameters['TimeoutSeconds']; ScriptBlock = $PesterBoundParameters['ScriptBlock'] })
            [pscustomobject]$script:JobAnswer
        }
    }
    AfterEach { Stop-Case }

    It 'HE-17 gives the state the job reports: <Raw>' -ForEach $script:ImageStates {
        $script:JobAnswer.Output = @($Raw)
        $all = @(Get-SwImageHealth)
        $all.Count | Should -Be 1
        $all[0].Measured | Should -BeTrue
        $all[0].Reason | Should -BeNullOrEmpty
        $all[0].State | Should -BeExactly $Raw
        $all[0].TimedOut | Should -BeFalse
        $all[0].TimedOut | Should -BeOfType [bool]
    }

    It 'HE-17 runs exactly one job, with the time limit 120 by default and the given limit otherwise' {
        $null = Get-SwImageHealth
        Should -Invoke Invoke-SwBoundedJob -Times 1 -Exactly
        $script:JobCalls[0].TimeoutSeconds | Should -Be 120
        $null = Get-SwImageHealth -TimeoutSeconds 7
        $script:JobCalls[1].TimeoutSeconds | Should -Be 7
    }

    It 'HE-17 gives no state, and is not measured, for the word <Raw>' -ForEach $script:BadImageStates {
        $script:JobAnswer.Output = @($Raw)
        $info = Get-SwImageHealth
        $info.Measured | Should -BeFalse
        $info.State | Should -BeNullOrEmpty
        $info.Reason | Should -Not -BeNullOrEmpty
    }

    It 'HE-17 gives no state when the job gives no output or more than one output' -ForEach @(
        @{ Output = @() }
        @{ Output = @('Healthy', 'Healthy') }
        @{ Output = @($null) }
    ) {
        $script:JobAnswer.Output = $Output
        $info = Get-SwImageHealth
        $info.Measured | Should -BeFalse
        $info.State | Should -BeNullOrEmpty
    }

    It 'HE-17 the time limit of the job gives no state and TimedOut true' {
        $script:JobAnswer = @{ Completed = $false; TimedOut = $true; Output = @(); Error = 'time limit' }
        $info = Get-SwImageHealth
        $info.Measured | Should -BeFalse
        $info.State | Should -BeNullOrEmpty
        $info.TimedOut | Should -BeTrue
    }

    It 'HE-17 a failed job gives no state, TimedOut false and the error in the reason' {
        $script:JobAnswer = @{ Completed = $false; TimedOut = $false; Output = @(); Error = 'dism is not available' }
        $info = Get-SwImageHealth
        $info.Measured | Should -BeFalse
        $info.State | Should -BeNullOrEmpty
        $info.TimedOut | Should -BeFalse
        $info.Reason | Should -Match 'dism is not available'
    }

    It 'HE-17 a state of a job that did not complete is not used' {
        $script:JobAnswer = @{ Completed = $false; TimedOut = $false; Output = @('Healthy'); Error = 'stopped' }
        (Get-SwImageHealth).State | Should -BeNullOrEmpty
    }

    It 'HE-17 the job runs Repair-WindowsImage -Online -CheckHealth and gives the state as text' {
        $script:RepairCalls = [System.Collections.Generic.List[string]]::new()
        function script:Repair-WindowsImage {
            [CmdletBinding()]
            param([switch]$Online, [switch]$CheckHealth, [switch]$RestoreHealth, [switch]$NoRestart)
            $script:RepairCalls.Add(('Online={0} CheckHealth={1} RestoreHealth={2} NoRestart={3}' -f [bool]$Online, [bool]$CheckHealth, [bool]$RestoreHealth, [bool]$NoRestart))
            [pscustomobject]@{ ImageHealthState = 'Repairable'; RestartNeeded = $false }
        }
        try {
            Mock Invoke-SwBoundedJob {
                $output = @(& $PesterBoundParameters['ScriptBlock'])
                [pscustomobject]@{ Completed = $true; TimedOut = $false; Output = $output; Error = $null }
            }
            $info = Get-SwImageHealth
            $info.State | Should -BeExactly 'Repairable'
            $script:RepairCalls.Count | Should -Be 1
            $script:RepairCalls[0] | Should -BeExactly 'Online=True CheckHealth=True RestoreHealth=False NoRestart=False'
        }
        finally { Remove-Item -Path Function:\Repair-WindowsImage -ErrorAction SilentlyContinue }
    }

    It 'HE-17 the script block gives the state as a string, also when Repair-WindowsImage gives an enumeration value' {
        function script:Repair-WindowsImage {
            [CmdletBinding()]
            param([switch]$Online, [switch]$CheckHealth)
            [pscustomobject]@{ ImageHealthState = [System.DayOfWeek]::Monday }
        }
        try {
            Mock Invoke-SwBoundedJob {
                $script:JobCalls.Add([pscustomobject]@{ TimeoutSeconds = $PesterBoundParameters['TimeoutSeconds']; ScriptBlock = $PesterBoundParameters['ScriptBlock'] })
                $output = @(& $PesterBoundParameters['ScriptBlock'])
                [pscustomobject]@{ Completed = $true; TimedOut = $false; Output = $output; Error = $null }
            }
            $info = Get-SwImageHealth
            $info.Measured | Should -BeFalse -Because 'Monday is no image state'
            $captured = @(& $script:JobCalls[0].ScriptBlock)
            $captured.Count | Should -Be 1
            $captured[0] | Should -BeOfType [string]
            $captured[0] | Should -BeExactly 'Monday'
        }
        finally { Remove-Item -Path Function:\Repair-WindowsImage -ErrorAction SilentlyContinue }
    }
}
