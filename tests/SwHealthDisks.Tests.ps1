# Sweepr - tests for the drives in lib\core\health.ps1: Get-SwDiskInfo (drives, free space, health of the disk under each
# drive, the list of physical disks, the media type, the date of the last optimization) and Get-SwVolumeHealth (the state of
# one volume).
#
# The rule numbers in the test names (HE-, S-) number the rules and the safety invariants of the system state behavior; each
# rule and invariant has at least one test. The other test files of the module are SwHealthLoad, SwHealthData, SwHealthStartup,
# SwHealthReport, SwHealthInterrupt and SwHealthAst.
#
# Interface pinned here (lib\core\health.ps1):
#   Get-SwDiskInfo [-Now]   Measured, Reason, Drives (Drive, Label, FileSystem, SizeBytes, FreeBytes, FreePercent, IsSystem,
#                           Health, DiskNumber, DiskName, External, MediaType, LastOptimized, OptimizedState), PhysicalDisks
#                           (Measured, Reason, Items: Name, DeviceId, Health, MediaType)
#   Get-SwVolumeHealth -DriveLetter   Measured, Reason, Present, HealthStatus, Health
#
# Seams used with Mock: Invoke-SwCimQuery (a table of answers per class), Read-SwRegistryKey (a table of keys),
# Get-SwSystemDrive, Get-SwHealthNow, Test-SwAdmin, the writers of the log module (spies that count). Nothing real is queried.
#
# Platform notes:
#   - No test needs real Windows; the data comes from stand-ins for the system queries.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:Roundings = @(
        @{ Size = 8; Free = 1; Expected = 12.5 }
        @{ Size = 40; Free = 1; Expected = 2.5 }
        @{ Size = 400; Free = 9; Expected = 2.3 }
        @{ Size = 3; Free = 1; Expected = 33.3 }
        @{ Size = 3; Free = 2; Expected = 66.7 }
        @{ Size = 1000; Free = 1000; Expected = 100 }
        @{ Size = 1000; Free = 0; Expected = 0 }
    )
    $script:DiskStates = @(
        @{ Raw = 0; Expected = 'Healthy' }
        @{ Raw = 1; Expected = 'Warning' }
        @{ Raw = 2; Expected = 'Unhealthy' }
        @{ Raw = 3; Expected = 'NotRead' }
        @{ Raw = 5; Expected = 'NotRead' }
        @{ Raw = 7; Expected = 'NotRead' }
        @{ Raw = -1; Expected = 'NotRead' }
        @{ Raw = $null; Expected = 'NotRead' }
        @{ Raw = 'Healthy'; Expected = 'NotRead' }
    )
    $script:ExternalBuses = @(
        @{ Bus = 4; Expected = $true }
        @{ Bus = 7; Expected = $true }
        @{ Bus = 9; Expected = $true }
        @{ Bus = 12; Expected = $true }
        @{ Bus = 13; Expected = $true }
        @{ Bus = 0; Expected = $false }
        @{ Bus = 1; Expected = $false }
        @{ Bus = 3; Expected = $false }
        @{ Bus = 8; Expected = $false }
        @{ Bus = 11; Expected = $false }
        @{ Bus = 16; Expected = $false }
        @{ Bus = 17; Expected = $false }
    )
    $script:PhysicalStates = @(
        @{ Raw = 0; Expected = 'Healthy' }
        @{ Raw = 1; Expected = 'Warning' }
        @{ Raw = 2; Expected = 'Unhealthy' }
        @{ Raw = 5; Expected = 'Unknown' }
        @{ Raw = 8; Expected = 'Unknown' }
        @{ Raw = $null; Expected = 'Unknown' }
    )
    $script:MediaTypes = @(
        @{ Raw = 3; Expected = 'HDD' }
        @{ Raw = 4; Expected = 'SSD' }
        @{ Raw = 5; Expected = 'SCM' }
        @{ Raw = 0; Expected = 'Unspecified' }
        @{ Raw = 7; Expected = 'Unspecified' }
        @{ Raw = $null; Expected = 'Unspecified' }
    )
    $script:VolumeStates = @(
        @{ Raw = 0; Expected = 'Healthy'; Stored = 0 }
        @{ Raw = 1; Expected = 'ScanNeeded'; Stored = 1 }
        @{ Raw = 2; Expected = 'SpotFixNeeded'; Stored = 2 }
        @{ Raw = 3; Expected = 'FullRepairNeeded'; Stored = 3 }
        @{ Raw = 4; Expected = 'NotRead'; Stored = 4 }
        @{ Raw = -1; Expected = 'NotRead'; Stored = -1 }
        @{ Raw = $null; Expected = 'NotRead'; Stored = $null }
        @{ Raw = 'Healthy'; Expected = 'NotRead'; Stored = $null }
    )
    $script:BadLetters = @(
        @{ Label = 'a digit'; Value = '1' }
        @{ Label = 'two letters'; Value = 'CD' }
        @{ Label = 'an empty string'; Value = '' }
        @{ Label = 'a path'; Value = 'C:\' }
        @{ Label = 'a filter injection'; Value = "C' OR DriveLetter='D" }
        @{ Label = 'a wildcard'; Value = '*' }
        @{ Label = 'a space'; Value = ' ' }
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

    function script:Get-Disks { param([switch]$NoNow) if ($NoNow) { Get-SwDiskInfo } else { Get-SwDiskInfo -Now $script:Now } }
    function script:Get-Drive($Info, [string]$Letter) { @($Info.Drives | Where-Object { $_.Drive -eq $Letter })[0] }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Drives and free space (HE-2, HE-4)
# ============================================================================

Describe 'Get-SwDiskInfo: the drives' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        Use-StandardDisks
    }
    AfterEach { Stop-Case }

    It 'HE-4 gives one object, measured, without a reason, with the fixed drives in the order of their letters' {
        $gib = [long]1073741824
        $script:CimData['win32_logicaldisk'] = @((New-LogicalDisk 'D:' (200 * $gib) (150 * $gib)), (New-LogicalDisk 'C:' (100 * $gib) (25 * $gib)))
        $all = @(Get-Disks)
        $all.Count | Should -Be 1
        $info = $all[0]
        $info.Measured | Should -BeTrue
        $info.Measured | Should -BeOfType [bool]
        $info.Reason | Should -BeNullOrEmpty
        @($info.Drives | ForEach-Object { $_.Drive }) | Should -Be @('C:', 'D:')
    }

    It 'HE-4 asks Win32_LogicalDisk with the filter DriveType=3 and no other filter' {
        $null = Get-Disks
        $calls = @(Get-CimCalls 'Win32_LogicalDisk')
        $calls.Count | Should -Be 1
        $calls[0].Filter | Should -BeExactly 'DriveType=3'
        if ($calls[0].HasNamespace) { $calls[0].Namespace | Should -BeExactly 'root/cimv2' }
    }

    It 'HE-4 gives label, file system, size, free space, free percent and the system flag for each drive' {
        $info = Get-Disks
        $c = Get-Drive $info 'C:'
        $d = Get-Drive $info 'D:'
        $c.Label | Should -BeExactly 'System'
        $c.FileSystem | Should -BeExactly 'NTFS'
        $c.SizeBytes | Should -Be 107374182400
        $c.FreeBytes | Should -Be 26843545600
        $c.SizeBytes | Should -BeOfType [long]
        $c.FreeBytes | Should -BeOfType [long]
        $c.FreePercent | Should -Be 25
        $c.FreePercent | Should -BeOfType [double]
        $d.FreePercent | Should -Be 75
        $c.IsSystem | Should -BeTrue
        $c.IsSystem | Should -BeOfType [bool]
        $d.IsSystem | Should -BeFalse
    }

    It 'HE-2 HE-4 marks the drive of Get-SwSystemDrive as the system drive, whatever the letter case, and no drive when there is none' -ForEach @(
        @{ SystemDrive = 'C:'; Expected = @('C:') }
        @{ SystemDrive = 'c:'; Expected = @('C:') }
        @{ SystemDrive = 'D:'; Expected = @('D:') }
        @{ SystemDrive = $null; Expected = @() }
    ) {
        $script:SystemDriveForTest = $SystemDrive
        Mock Get-SwSystemDrive { $script:SystemDriveForTest }
        $info = Get-Disks
        @($info.Drives | Where-Object { $_.IsSystem } | ForEach-Object { $_.Drive }) | Should -Be $Expected
    }

    It 'HE-4 rounds the free percent to one place, half away from zero: <Free> of <Size> is <Expected>' -ForEach $script:Roundings {
        $script:CimData['win32_logicaldisk'] = @((New-LogicalDisk 'C:' $Size $Free))
        $info = Get-Disks
        (Get-Drive $info 'C:').FreePercent | Should -Be $Expected
    }

    It 'HE-4 gives no free percent for a size of 0 and for more free space than size' -ForEach @(
        @{ Size = 0; Free = 0 }
        @{ Size = 0; Free = 100 }
        @{ Size = 100; Free = 101 }
    ) {
        $script:CimData['win32_logicaldisk'] = @((New-LogicalDisk 'C:' $Size $Free))
        $info = Get-Disks
        (Get-Drive $info 'C:').FreePercent | Should -BeNullOrEmpty
    }

    It 'HE-4 reads a size or free space that is missing or $null as 0' {
        $script:CimData['win32_logicaldisk'] = @(
            [pscustomobject]@{ DeviceID = 'C:' }
            [pscustomobject]@{ DeviceID = 'D:'; Size = $null; FreeSpace = $null; VolumeName = $null; FileSystem = $null }
        )
        $info = Get-Disks
        foreach ($letter in 'C:', 'D:') {
            $drive = Get-Drive $info $letter
            $drive.SizeBytes | Should -Be 0
            $drive.FreeBytes | Should -Be 0
            $drive.FreePercent | Should -BeNullOrEmpty
        }
    }

    It 'HE-4 gives Drives as an array for no, one and several drives' -ForEach @(
        @{ Count = 0 }
        @{ Count = 1 }
        @{ Count = 2 }
    ) {
        $gib = [long]1073741824
        $script:CimData['win32_logicaldisk'] = @(@((New-LogicalDisk 'C:' (100 * $gib) (25 * $gib)), (New-LogicalDisk 'D:' (100 * $gib) (25 * $gib)))[0..($Count - 1)] | Where-Object { $Count -gt 0 })
        $info = Get-Disks
        $info.Measured | Should -BeTrue
        ($info.PSObject.Properties['Drives'].Value -is [System.Array]) | Should -BeTrue
        @($info.Drives).Count | Should -Be $Count
    }

    It 'HE-4 when the list of drives cannot be read: not measured, a reason, no drives, and the physical disks are still read' {
        $script:CimThrow['win32_logicaldisk'] = 'drive query failed'
        $info = Get-Disks
        $info.Measured | Should -BeFalse
        $info.Reason | Should -Match 'drive query failed'
        @($info.Drives).Count | Should -Be 0
        @(Get-CimCalls 'MSFT_PhysicalDisk').Count | Should -Be 1
        $info.PhysicalDisks.Measured | Should -BeTrue
        @($info.PhysicalDisks.Items).Count | Should -Be 2
    }

    It 'HE-4 works without -Now' {
        $info = Get-Disks -NoNow
        $info.Measured | Should -BeTrue
    }
}

# ============================================================================
# Health, number, name and bus of the disk under each drive (HE-4 point 3)
# ============================================================================

Describe 'Get-SwDiskInfo: the disk under each drive' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        Use-StandardDisks
    }
    AfterEach { Stop-Case }

    It 'HE-4 reads the number of the disk from the first partition of the drive letter and the disk from that number' {
        $info = Get-Disks
        $c = Get-Drive $info 'C:'
        $d = Get-Drive $info 'D:'
        $c.DiskNumber | Should -Be 0
        $c.DiskName | Should -BeExactly 'System SSD'
        $d.DiskNumber | Should -Be 1
        $d.DiskName | Should -BeExactly 'Data HDD'
    }

    It 'HE-4 asks the storage namespace with the filters DriveLetter and Number' {
        $null = Get-Disks
        $partitions = @(Get-CimCalls 'MSFT_Partition')
        $partitions.Count | Should -Be 2
        @($partitions | ForEach-Object { $_.Filter } | Sort-Object) | Should -Be @("DriveLetter='C'", "DriveLetter='D'")
        foreach ($call in $partitions) { $call.Namespace | Should -BeExactly $script:StorageNamespace }
        $disks = @(Get-CimCalls 'MSFT_Disk')
        $disks.Count | Should -Be 2
        @($disks | ForEach-Object { $_.Filter } | Sort-Object) | Should -Be @('Number=0', 'Number=1')
        foreach ($call in $disks) { $call.Namespace | Should -BeExactly $script:StorageNamespace }
        @(Get-CimCalls 'MSFT_PhysicalDisk')[0].Namespace | Should -BeExactly $script:StorageNamespace
    }

    It 'HE-4 reads the health of the disk as 0 Healthy, 1 Warning, 2 Unhealthy and everything else as NotRead: <Raw>' -ForEach $script:DiskStates {
        $script:DiskTable[0] = New-CimDisk 0 $Raw 'System SSD'
        $info = Get-Disks
        (Get-Drive $info 'C:').Health | Should -BeExactly $Expected
        (Get-Drive $info 'D:').Health | Should -BeExactly 'Healthy'
    }

    It 'HE-4 reads a disk without the property HealthStatus as NotRead' {
        $script:DiskTable[0] = [pscustomobject]@{ Number = 0; FriendlyName = 'System SSD'; BusType = 11 }
        $info = Get-Disks
        (Get-Drive $info 'C:').Health | Should -BeExactly 'NotRead'
    }

    It 'HE-4 marks the buses 1394, USB, iSCSI, SD and MMC as external and every other number as not: bus <Bus>' -ForEach $script:ExternalBuses {
        $script:DiskTable[1] = New-CimDisk 1 0 'Data HDD' $Bus
        $info = Get-Disks
        (Get-Drive $info 'D:').External | Should -Be $Expected
        (Get-Drive $info 'D:').External | Should -BeOfType [bool]
    }

    It 'HE-4 gives External $null when the disk has no bus type' {
        $script:DiskTable[1] = [pscustomobject]@{ Number = 1; HealthStatus = 0; FriendlyName = 'Data HDD' }
        $info = Get-Disks
        (Get-Drive $info 'D:').External | Should -BeNullOrEmpty
        (Get-Drive $info 'D:').Health | Should -BeExactly 'Healthy'
    }

    It 'HE-4 takes the first partition when a drive letter has several' {
        $script:CimData['msft_partition'] = { param($call) @([pscustomobject]@{ DriveLetter = 'C'; DiskNumber = 1 }, [pscustomobject]@{ DriveLetter = 'C'; DiskNumber = 0 }) }
        $info = Get-Disks
        (Get-Drive $info 'C:').DiskNumber | Should -Be 1
    }

    It 'HE-4 a drive without a partition is NotRead and the disk query is not made for it' {
        $script:PartitionTable.Remove('D')
        $info = Get-Disks
        $d = Get-Drive $info 'D:'
        $d.Health | Should -BeExactly 'NotRead'
        $d.DiskNumber | Should -BeNullOrEmpty
        $d.DiskName | Should -BeNullOrEmpty
        $d.External | Should -BeNullOrEmpty
        $d.MediaType | Should -BeNullOrEmpty
        @(Get-CimCalls 'MSFT_Disk').Count | Should -Be 1
        (Get-Drive $info 'C:').Health | Should -BeExactly 'Healthy'
    }

    It 'HE-4 a disk that the query does not give is NotRead' {
        $script:DiskTable.Remove(1)
        $info = Get-Disks
        $d = Get-Drive $info 'D:'
        $d.Health | Should -BeExactly 'NotRead'
        $d.DiskName | Should -BeNullOrEmpty
        $d.External | Should -BeNullOrEmpty
        $d.MediaType | Should -BeNullOrEmpty
    }

    It 'HE-4 a failing partition query makes every drive NotRead, keeps the sizes, and asks MSFT_Partition only once' {
        $script:CimThrow['msft_partition'] = 'Access denied'
        $info = Get-Disks
        $info.Measured | Should -BeTrue
        @(Get-CimCalls 'MSFT_Partition').Count | Should -Be 1
        foreach ($letter in 'C:', 'D:') {
            $drive = Get-Drive $info $letter
            $drive.Health | Should -BeExactly 'NotRead'
            $drive.DiskNumber | Should -BeNullOrEmpty
            $drive.DiskName | Should -BeNullOrEmpty
            $drive.External | Should -BeNullOrEmpty
            $drive.MediaType | Should -BeNullOrEmpty
            $drive.SizeBytes | Should -BeGreaterThan 0
        }
    }

    It 'HE-4 a failing disk query makes every drive NotRead and asks MSFT_Disk only once, while MSFT_Partition is still asked for each drive' {
        $script:CimThrow['msft_disk'] = 'Access denied'
        $info = Get-Disks
        $info.Measured | Should -BeTrue
        @(Get-CimCalls 'MSFT_Disk').Count | Should -Be 1
        @(Get-CimCalls 'MSFT_Partition').Count | Should -Be 2
        foreach ($letter in 'C:', 'D:') {
            $drive = Get-Drive $info $letter
            $drive.Health | Should -BeExactly 'NotRead'
            $drive.DiskName | Should -BeNullOrEmpty
            $drive.MediaType | Should -BeNullOrEmpty
            $drive.SizeBytes | Should -BeGreaterThan 0
        }
    }

    It 'HE-4 does not let a failing disk query change the list of physical disks' {
        $script:CimThrow['msft_disk'] = 'Access denied'
        $info = Get-Disks
        $info.PhysicalDisks.Measured | Should -BeTrue
        @($info.PhysicalDisks.Items).Count | Should -Be 2
    }

    It 'HE-4 never throws, also when a query gives odd data' {
        $script:CimData['msft_partition'] = { param($call) @($null, 'text', 5) }
        { $null = Get-Disks } | Should -Not -Throw
    }
}

# ============================================================================
# Physical disks and media type (HE-4 points 4 and 5)
# ============================================================================

Describe 'Get-SwDiskInfo: physical disks and the media type' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        Use-StandardDisks
    }
    AfterEach { Stop-Case }

    It 'HE-4 lists the physical disks with name, device id as text, health and media type' {
        $info = Get-Disks
        $info.PhysicalDisks.Measured | Should -BeTrue
        $info.PhysicalDisks.Measured | Should -BeOfType [bool]
        $info.PhysicalDisks.Reason | Should -BeNullOrEmpty
        $items = @($info.PhysicalDisks.Items)
        $items.Count | Should -Be 2
        $items[0].Name | Should -BeExactly 'System SSD'
        $items[0].DeviceId | Should -BeExactly '0'
        $items[0].Health | Should -BeExactly 'Healthy'
        $items[0].MediaType | Should -BeExactly 'SSD'
        $items[1].MediaType | Should -BeExactly 'HDD'
    }

    It 'HE-4 reads the health of a physical disk as 0 Healthy, 1 Warning, 2 Unhealthy and everything else as Unknown: <Raw>' -ForEach $script:PhysicalStates {
        $script:CimData['msft_physicaldisk'] = @((New-CimPhysical 'Example Disk' '0' $Raw 4))
        $info = Get-Disks
        @($info.PhysicalDisks.Items)[0].Health | Should -BeExactly $Expected
    }

    It 'HE-4 reads the media type of a physical disk: <Raw> is <Expected>' -ForEach $script:MediaTypes {
        $script:CimData['msft_physicaldisk'] = @((New-CimPhysical 'Example Disk' '0' 0 $Raw))
        $info = Get-Disks
        @($info.PhysicalDisks.Items)[0].MediaType | Should -BeExactly $Expected
    }

    It 'HE-4 gives Items as an array for one and for no physical disk' -ForEach @(
        @{ Count = 0 }
        @{ Count = 1 }
    ) {
        $script:CimData['msft_physicaldisk'] = @(@((New-CimPhysical 'Example Disk' '0' 0 4))[0..($Count - 1)] | Where-Object { $Count -gt 0 })
        $info = Get-Disks
        $info.PhysicalDisks.Measured | Should -BeTrue
        ($info.PhysicalDisks.PSObject.Properties['Items'].Value -is [System.Array]) | Should -BeTrue
        @($info.PhysicalDisks.Items).Count | Should -Be $Count
    }

    It 'HE-4 a failing list of physical disks is not measured, has a reason and no items, and does not change the health of the drives' {
        $script:CimThrow['msft_physicaldisk'] = 'inventory failed'
        $info = Get-Disks
        $info.Measured | Should -BeTrue
        $info.PhysicalDisks.Measured | Should -BeFalse
        $info.PhysicalDisks.Reason | Should -Match 'inventory failed'
        @($info.PhysicalDisks.Items).Count | Should -Be 0
        (Get-Drive $info 'C:').Health | Should -BeExactly 'Healthy'
        (Get-Drive $info 'C:').DiskName | Should -BeExactly 'System SSD'
        (Get-Drive $info 'C:').MediaType | Should -BeNullOrEmpty
    }

    It 'HE-4 the media type of a drive is the media type of the physical disk whose device id is the disk number' {
        $info = Get-Disks
        (Get-Drive $info 'C:').MediaType | Should -BeExactly 'SSD'
        (Get-Drive $info 'D:').MediaType | Should -BeExactly 'HDD'
    }

    It 'HE-4 the media type is $null when two physical disks have the device id of the disk number' {
        $script:CimData['msft_physicaldisk'] = @((New-CimPhysical 'First' '0' 0 4), (New-CimPhysical 'Second' '0' 0 3), (New-CimPhysical 'Data HDD' '1' 0 3))
        $info = Get-Disks
        (Get-Drive $info 'C:').MediaType | Should -BeNullOrEmpty
        (Get-Drive $info 'D:').MediaType | Should -BeExactly 'HDD'
    }

    It 'HE-4 the media type is $null when no physical disk has the device id of the disk number' {
        $script:CimData['msft_physicaldisk'] = @((New-CimPhysical 'Other' '7' 0 4))
        $info = Get-Disks
        (Get-Drive $info 'C:').MediaType | Should -BeNullOrEmpty
    }

    It 'HE-4 writes the disk number in the decimal form, so the number 10 finds the device id 10' {
        $script:PartitionTable['C'] = 10
        $script:DiskTable[10] = New-CimDisk 10 0 'Ten' 11
        $script:CimData['msft_physicaldisk'] = @((New-CimPhysical 'Ten' '10' 0 3), (New-CimPhysical 'One' '1' 0 4))
        $info = Get-Disks
        (Get-Drive $info 'C:').MediaType | Should -BeExactly 'HDD'
    }

    It 'HE-4 reads the device id of a physical disk as text, also when the query gives a number' {
        $script:CimData['msft_physicaldisk'] = @([pscustomobject]@{ FriendlyName = 'System SSD'; DeviceId = 0; HealthStatus = 0; MediaType = 4 }, (New-CimPhysical 'Data HDD' '1' 0 3))
        $info = Get-Disks
        @($info.PhysicalDisks.Items)[0].DeviceId | Should -BeOfType [string]
        (Get-Drive $info 'C:').MediaType | Should -BeExactly 'SSD'
    }

    It 'HE-4 the media type is $null when the disk number is not known' {
        $script:PartitionTable.Remove('C')
        $info = Get-Disks
        (Get-Drive $info 'C:').MediaType | Should -BeNullOrEmpty
    }
}

# ============================================================================
# The date of the last optimization (HE-5)
# ============================================================================

Describe 'Get-SwDiskInfo: the last optimization' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        Use-StandardDisks
        $script:GuidD = '11111111-2222-3333-4444-555555555555'
        $script:GuidC = 'aaaaaaaa-1111-2222-3333-444444444444'
        $script:RunUtc = [datetime]::new(2026, 11, 24, 8, 0, 0, [System.DateTimeKind]::Utc)
    }
    AfterEach { Stop-Case }

    It 'HE-5 reads LastRunTime as a QWord file time and gives the local time, OptimizedState known' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        $info = Get-Disks
        $d = Get-Drive $info 'D:'
        $d.OptimizedState | Should -BeExactly 'known'
        $d.LastOptimized | Should -BeOfType [datetime]
        $d.LastOptimized.ToUniversalTime() | Should -Be $script:RunUtc
        $d.LastOptimized.Kind | Should -Be ([System.DateTimeKind]::Local)
    }

    It 'HE-5 reads LastRunTime as eight bytes of binary data, little endian' {
        Set-LastRun $script:GuidD 'Binary' ([System.BitConverter]::GetBytes([long]$script:RunUtc.ToFileTimeUtc()))
        $d = Get-Drive (Get-Disks) 'D:'
        $d.OptimizedState | Should -BeExactly 'known'
        $d.LastOptimized.ToUniversalTime() | Should -Be $script:RunUtc
    }

    It 'HE-5 a drive without an entry is unknown and has no date, never "never": the other drive' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        $info = Get-Disks
        $c = Get-Drive $info 'C:'
        $c.OptimizedState | Should -BeExactly 'unknown'
        $c.LastOptimized | Should -BeNullOrEmpty
    }

    It 'HE-5 gives only the states known and unknown, for every drive' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        foreach ($drive in @((Get-Disks).Drives)) { $drive.OptimizedState | Should -BeIn @('known', 'unknown') }
    }

    It 'HE-5 is unknown for a value of the wrong kind or length: <Label>' -ForEach @(
        @{ Label = 'seven bytes'; Kind = 'Binary'; Data = [byte[]](1, 2, 3, 4, 5, 6, 7) }
        @{ Label = 'nine bytes'; Kind = 'Binary'; Data = [byte[]](1, 2, 3, 4, 5, 6, 7, 8, 9) }
        @{ Label = 'a DWord'; Kind = 'DWord'; Data = 123456 }
        @{ Label = 'a string'; Kind = 'String'; Data = '134000000000000000' }
        @{ Label = 'zero'; Kind = 'QWord'; Data = [long]0 }
        @{ Label = 'a negative number'; Kind = 'QWord'; Data = [long]-5 }
        @{ Label = 'a number that is no time'; Kind = 'QWord'; Data = [long]::MaxValue }
    ) {
        Set-LastRun $script:GuidD $Kind $Data
        $d = Get-Drive (Get-Disks) 'D:'
        $d.OptimizedState | Should -BeExactly 'unknown'
        $d.LastOptimized | Should -BeNullOrEmpty
    }

    It 'HE-5 is unknown for a time more than one day after Now, and known for a time within one day' {
        Set-LastRun $script:GuidD 'QWord' $script:Now.ToUniversalTime().AddDays(2).ToFileTimeUtc()
        (Get-Drive (Get-Disks) 'D:').OptimizedState | Should -BeExactly 'unknown'
        Set-LastRun $script:GuidD 'QWord' $script:Now.ToUniversalTime().AddHours(23).ToFileTimeUtc()
        (Get-Drive (Get-Disks) 'D:').OptimizedState | Should -BeExactly 'known'
    }

    It 'HE-5 is unknown when the key Statistics does not exist, and reads the key once' {
        $info = Get-Disks
        foreach ($drive in @($info.Drives)) { $drive.OptimizedState | Should -BeExactly 'unknown' }
        @(Get-RegCalls $script:StatsPath).Count | Should -Be 1
    }

    It 'HE-5 is unknown when the key Statistics cannot be read' {
        Set-RegThrow 'LocalMachine' $script:StatsPath 'registry not allowed'
        $info = Get-Disks
        foreach ($drive in @($info.Drives)) { $drive.OptimizedState | Should -BeExactly 'unknown' }
        $info.Measured | Should -BeTrue
    }

    It 'HE-5 is unknown when the key of the volume is not listed' {
        Set-Reg 'LocalMachine' $script:StatsPath (New-RegKey -SubKeyNames @('Volume{99999999-9999-9999-9999-999999999999}'))
        (Get-Drive (Get-Disks) 'D:').OptimizedState | Should -BeExactly 'unknown'
    }

    It 'HE-5 is unknown when the key of the volume cannot be read' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        Set-RegThrow 'LocalMachine' ($script:StatsPath + '\Volume{' + $script:GuidD + '}') 'registry not allowed'
        (Get-Drive (Get-Disks) 'D:').OptimizedState | Should -BeExactly 'unknown'
    }

    It 'HE-5 is unknown when the key of the volume has no value LastRunTime' {
        $name = 'Volume{' + $script:GuidD + '}'
        Set-Reg 'LocalMachine' $script:StatsPath (New-RegKey -SubKeyNames @($name))
        Set-Reg 'LocalMachine' ($script:StatsPath + '\' + $name) (New-RegKey -Values @((New-RegValue 'SomethingElse' 'QWord' $script:RunUtc.ToFileTimeUtc())))
        (Get-Drive (Get-Disks) 'D:').OptimizedState | Should -BeExactly 'unknown'
    }

    It 'HE-5 compares the name of the key without regard to letter case' {
        $name = 'VOLUME{' + $script:GuidD.ToUpperInvariant() + '}'
        Set-Reg 'LocalMachine' $script:StatsPath (New-RegKey -SubKeyNames @($name))
        Set-Reg 'LocalMachine' ($script:StatsPath + '\' + $name) (New-RegKey -Values @((New-RegValue 'LastRunTime' 'QWord' $script:RunUtc.ToFileTimeUtc())))
        (Get-Drive (Get-Disks) 'D:').OptimizedState | Should -BeExactly 'known'
    }

    It 'HE-5 is unknown when the list of volumes cannot be read or does not hold the drive' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        $script:CimThrow['win32_volume'] = 'volume query failed'
        $info = Get-Disks
        (Get-Drive $info 'D:').OptimizedState | Should -BeExactly 'unknown'
        $info.Measured | Should -BeTrue
        $script:CimThrow.Remove('win32_volume')
        $script:CimData['win32_volume'] = @([pscustomobject]@{ DriveLetter = 'C:'; DeviceID = '\\?\Volume{aaaaaaaa-1111-2222-3333-444444444444}\' })
        (Get-Drive (Get-Disks) 'D:').OptimizedState | Should -BeExactly 'unknown'
    }

    It 'HE-5 asks Win32_Volume once for all drives, without a filter, and the key Statistics once, in LocalMachine' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        Set-LastRun $script:GuidC 'QWord' $script:RunUtc.AddDays(-3).ToFileTimeUtc()
        $null = Get-Disks
        $volumes = @(Get-CimCalls 'Win32_Volume')
        $volumes.Count | Should -Be 1
        $volumes[0].HasFilter | Should -BeFalse
        @(Get-RegCalls $script:StatsPath).Count | Should -Be 1
        foreach ($call in @($script:RegCalls | Where-Object { $_.Path -like '*Dfrg*' })) { $call.Hive | Should -BeExactly 'LocalMachine' }
    }

    It 'HE-5 gives each drive its own date' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        $second = 'Volume{' + $script:GuidC + '}'
        $stats = New-RegKey -SubKeyNames @(('Volume{' + $script:GuidD + '}'), $second)
        Set-Reg 'LocalMachine' $script:StatsPath $stats
        Set-Reg 'LocalMachine' ($script:StatsPath + '\' + $second) (New-RegKey -Values @((New-RegValue 'LastRunTime' 'QWord' $script:RunUtc.AddDays(-10).ToFileTimeUtc())))
        $info = Get-Disks
        (Get-Drive $info 'C:').LastOptimized.ToUniversalTime() | Should -Be $script:RunUtc.AddDays(-10)
        (Get-Drive $info 'D:').LastOptimized.ToUniversalTime() | Should -Be $script:RunUtc
    }

    It 'HE-5 does not use an administrator query, defrag or an analysis: no call of Test-SwAdmin, no operation' {
        Set-LastRun $script:GuidD 'QWord' $script:RunUtc.ToFileTimeUtc()
        $null = Get-Disks
        Should -Invoke Test-SwAdmin -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }
}

# ============================================================================
# The state of one volume (HE-16)
# ============================================================================

Describe 'Get-SwVolumeHealth' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        $script:CimData['msft_volume'] = @([pscustomobject]@{ DriveLetter = 'C'; HealthStatus = 0 })
    }
    AfterEach { Stop-Case }

    It 'HE-16 asks MSFT_Volume once with the filter DriveLetter=C in the storage namespace' {
        $null = Get-SwVolumeHealth -DriveLetter 'C'
        $calls = @(Get-CimCalls 'MSFT_Volume')
        $calls.Count | Should -Be 1
        $script:CimCalls.Count | Should -Be 1
        $calls[0].Filter | Should -BeExactly "DriveLetter='C'"
        $calls[0].Namespace | Should -BeExactly $script:StorageNamespace
    }

    It 'HE-16 reads the state: <Raw> is <Expected>' -ForEach $script:VolumeStates {
        $script:CimData['msft_volume'] = @([pscustomobject]@{ DriveLetter = 'C'; HealthStatus = $Raw })
        $all = @(Get-SwVolumeHealth -DriveLetter 'C')
        $all.Count | Should -Be 1
        $result = $all[0]
        $result.Health | Should -BeExactly $Expected
        $result.Measured | Should -BeTrue
        $result.Present | Should -BeTrue
        $result.Reason | Should -BeNullOrEmpty
        if ($null -eq $Stored) { $result.HealthStatus | Should -BeNullOrEmpty }
        else { $result.HealthStatus | Should -Be $Stored }
    }

    It 'HE-16 reads a volume without the property HealthStatus as NotRead, measured' {
        $script:CimData['msft_volume'] = @([pscustomobject]@{ DriveLetter = 'C' })
        $result = Get-SwVolumeHealth -DriveLetter 'C'
        $result.Health | Should -BeExactly 'NotRead'
        $result.Measured | Should -BeTrue
        $result.Present | Should -BeTrue
    }

    It 'HE-16 two volumes are not present: Present $false and NotRead' {
        $script:CimData['msft_volume'] = @([pscustomobject]@{ DriveLetter = 'C'; HealthStatus = 0 }, [pscustomobject]@{ DriveLetter = 'C'; HealthStatus = 0 })
        $result = Get-SwVolumeHealth -DriveLetter 'C'
        $result.Present | Should -BeFalse
        $result.Health | Should -BeExactly 'NotRead'
    }

    It 'HE-16 no volume is not present: Present $false and NotRead' {
        $script:CimData['msft_volume'] = @()
        $result = Get-SwVolumeHealth -DriveLetter 'C'
        $result.Present | Should -BeFalse
        $result.Health | Should -BeExactly 'NotRead'
    }

    It 'HE-16 a failing query is not measured: Present $false, no raw value, NotRead, a reason' {
        $script:CimThrow['msft_volume'] = 'volume query failed'
        $result = Get-SwVolumeHealth -DriveLetter 'C'
        $result.Measured | Should -BeFalse
        $result.Present | Should -BeFalse
        $result.HealthStatus | Should -BeNullOrEmpty
        $result.Health | Should -BeExactly 'NotRead'
        $result.Reason | Should -Match 'volume query failed'
    }

    It 'HE-16 accepts the drive letter with a colon and in lower case, and asks for the same letter' -ForEach @(
        @{ Value = 'C:' }
        @{ Value = 'c' }
        @{ Value = 'c:' }
    ) {
        $result = Get-SwVolumeHealth -DriveLetter $Value
        $result.Health | Should -BeExactly 'Healthy'
        $calls = @(Get-CimCalls 'MSFT_Volume')
        $calls.Count | Should -Be 1
        $calls[0].Filter | Should -BeIn @("DriveLetter='C'", "DriveLetter='c'")
    }

    It 'HE-16 S-10 gives NotRead without any query for <Label>' -ForEach $script:BadLetters {
        $result = Get-SwVolumeHealth -DriveLetter $Value
        $result.Health | Should -BeExactly 'NotRead'
        $script:CimCalls.Count | Should -Be 0
    }

    It 'HE-16 gives NotRead without a query for $null' {
        $result = Get-SwVolumeHealth -DriveLetter $null
        $result.Health | Should -BeExactly 'NotRead'
        $script:CimCalls.Count | Should -Be 0
    }
}
