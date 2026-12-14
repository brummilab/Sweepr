# Sweepr - tests for the active startup entries in lib\core\health.ps1: Get-SwStartupInfo (the five sources, the approval
# state of each entry, and what counts as read).
#
# The rule numbers in the test names (HE-, S-) number the rules and the safety invariants of the system state behavior; each
# rule and invariant has at least one test. The other test files of the module are SwHealthLoad, SwHealthDisks, SwHealthData,
# SwHealthReport, SwHealthInterrupt and SwHealthAst.
#
# Interface pinned here (lib\core\health.ps1):
#   Get-SwStartupInfo   Measured, Reason, Count (active entries), Registered (all entries), Entries (Name, Command, Source,
#                       Active), Missing ([string[]]: sources that exist but could not be read)
#
# Seams used with Mock: Read-SwRegistryKey (a table of keys), Get-SwFolderFiles (a table of folders), Get-SwKnownFolder.
# The code reads the registry and the folders only through these seams; nothing real is read.
#
# Platform notes:
#   - The source "HKLM Run (32-bit)" exists on 64-bit Windows only; its tests are skipped on a 32-bit host.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:Is64 = [System.Environment]::Is64BitOperatingSystem
    $approved = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $hklmApproved = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $script:Sources = @(
        @{ Source = 'HKCU Run'; Kind = 'registry'; Hive = 'CurrentUser'; Path = 'Software\Microsoft\Windows\CurrentVersion\Run'; ApprovalHive = 'CurrentUser'; ApprovalPath = ($approved + '\Run'); Index = 0; Skip = $false }
        @{ Source = 'HKLM Run'; Kind = 'registry'; Hive = 'LocalMachine'; Path = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; ApprovalHive = 'LocalMachine'; ApprovalPath = ($hklmApproved + '\Run'); Index = 1; Skip = $false }
        @{ Source = 'HKLM Run (32-bit)'; Kind = 'registry'; Hive = 'LocalMachine'; Path = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; ApprovalHive = 'LocalMachine'; ApprovalPath = ($hklmApproved + '\Run32'); Index = 2; Skip = (-not $script:Is64) }
        @{ Source = 'Startup folder'; Kind = 'folder'; Folder = 'Startup'; ApprovalHive = 'CurrentUser'; ApprovalPath = ($approved + '\StartupFolder'); Index = 3; Skip = $false }
        @{ Source = 'Common Startup folder'; Kind = 'folder'; Folder = 'CommonStartup'; ApprovalHive = 'LocalMachine'; ApprovalPath = ($hklmApproved + '\StartupFolder'); Index = 4; Skip = $false }
    )
    $script:Bits = @(
        @{ First = 2; Active = $true }
        @{ First = 6; Active = $true }
        @{ First = 8; Active = $true }
        @{ First = 0; Active = $true }
        @{ First = 3; Active = $false }
        @{ First = 7; Active = $false }
        @{ First = 9; Active = $false }
        @{ First = 1; Active = $false }
        @{ First = 255; Active = $false }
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

    $script:RunCu = 'Software\Microsoft\Windows\CurrentVersion\Run'
    $script:RunLm = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
    $script:RunLm32 = 'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
    $script:ApprovedCu = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $script:ApprovedLm = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $script:SourceOrder = @('HKCU Run', 'HKLM Run', 'HKLM Run (32-bit)', 'Startup folder', 'Common Startup folder')
    $script:KnownFolderPaths = @{ Startup = 'C:\Users\Example\Startup'; CommonStartup = 'C:\ProgramData\Example\Startup' }

    # A registry key with string values: -Values is a table name to command.
    function script:New-RunKey([hashtable]$Values) {
        New-RegKey -Values @($Values.Keys | Sort-Object | ForEach-Object { New-RegValue $_ 'String' $Values[$_] })
    }
    # An approval value: binary data whose first byte is given, 12 bytes long (4 flag bytes and 8 bytes of time).
    function script:New-Approval([string]$Name, [int]$First = 2) {
        $bytes = [byte[]]::new(12)
        $bytes[0] = [byte]$First
        New-RegValue $Name 'Binary' $bytes
    }
    function script:New-ApprovalKey([object[]]$Values) { New-RegKey -Values @($Values) }
    function script:New-StartFile([string]$Name, [bool]$Hidden = $false, [bool]$System = $false, [string]$Folder = 'C:\Users\Example\Startup') {
        [pscustomobject]@{ Name = $Name; FullName = ($Folder + '\' + $Name); Hidden = $Hidden; System = $System }
    }
    function script:Set-Folder([string]$Which, [object[]]$Files) {
        $script:FolderTable[$script:KnownFolderPaths[$Which].ToLowerInvariant()] = [pscustomobject]@{ Exists = $true; Files = @($Files) }
    }
    function script:Get-Startup { $all = @(Get-SwStartupInfo); $all.Count | Should -Be 1; $all[0] }
    function script:Get-EntryNamed($Info, [string]$Name) { @($Info.Entries | Where-Object { $_.Name -eq $Name })[0] }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

Describe 'Get-SwStartupInfo' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        $script:FolderTable = @{}
        $script:FolderThrow = @{}
        $script:FolderCalls = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwKnownFolder { $script:KnownFolderPaths[[string]$PesterBoundParameters['Name']] }
        Mock Get-SwFolderFiles {
            $path = [string]$PesterBoundParameters['Path']
            $script:FolderCalls.Add($path)
            $key = $path.ToLowerInvariant()
            if ($script:FolderThrow.ContainsKey($key)) { throw $script:FolderThrow[$key] }
            if ($script:FolderTable.ContainsKey($key)) { return $script:FolderTable[$key] }
            [pscustomobject]@{ Exists = $false; Files = @() }
        }
    }
    AfterEach { Stop-Case }

    # ---- shape and sources (HE-9) ----------------------------------------------------------------------------

    It 'HE-9 gives one object with Measured, Reason, the two counts, Entries and Missing' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ NotesSync = 'C:\Example\notes.exe' })
        $info = Get-Startup
        $info.Measured | Should -BeTrue
        $info.Measured | Should -BeOfType [bool]
        $info.Reason | Should -BeNullOrEmpty
        $info.Count | Should -BeOfType [int]
        $info.Registered | Should -BeOfType [int]
        ($info.PSObject.Properties['Entries'].Value -is [System.Array]) | Should -BeTrue
        ($info.PSObject.Properties['Missing'].Value -is [System.Array]) | Should -BeTrue
    }

    It 'HE-9 reads <Source> from <Hive> and gives its entries with the fixed source text' -ForEach @($script:Sources | Where-Object { $_.Kind -eq 'registry' -and -not $_.Skip }) {
        Set-Reg $Hive $Path (New-RunKey @{ Example = 'C:\Example\example.exe' })
        $info = Get-Startup
        $entry = Get-EntryNamed $info 'Example'
        $entry.Source | Should -BeExactly $Source
        $entry.Command | Should -BeExactly 'C:\Example\example.exe'
        $entry.Active | Should -BeTrue
        $entry.Active | Should -BeOfType [bool]
        @($info.Entries).Count | Should -Be 1
        $info.Count | Should -Be 1
        $info.Registered | Should -Be 1
    }

    It 'HE-9 reads the folder <Folder> and gives its files with the fixed source text and the full path' -ForEach @($script:Sources | Where-Object { $_.Kind -eq 'folder' }) {
        Set-Folder $Folder @((New-StartFile 'Tool.lnk'))
        $info = Get-Startup
        $entry = Get-EntryNamed $info 'Tool.lnk'
        $entry.Source | Should -BeExactly $Source
        $entry.Command | Should -BeExactly 'C:\Users\Example\Startup\Tool.lnk'
        @($info.Entries).Count | Should -Be 1
    }

    It 'HE-9 lists the entries in the order of the sources' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ A = 'a.exe' })
        Set-Reg 'LocalMachine' $script:RunLm (New-RunKey @{ B = 'b.exe' })
        Set-Reg 'LocalMachine' $script:RunLm32 (New-RunKey @{ C = 'c.exe' })
        Set-Folder 'Startup' @((New-StartFile 'D.lnk'))
        Set-Folder 'CommonStartup' @((New-StartFile 'E.lnk'))
        $info = Get-Startup
        $positions = @($info.Entries | ForEach-Object { [array]::IndexOf($script:SourceOrder, $_.Source) })
        @($positions | Where-Object { $_ -lt 0 }).Count | Should -Be 0
        $sorted = @($positions | Sort-Object)
        $positions | Should -Be $sorted
        @($info.Entries | ForEach-Object { $_.Source } | Sort-Object -Unique).Count | Should -BeGreaterOrEqual 4
    }

    It 'HE-9 asks the folders for the known folders Startup and CommonStartup' {
        $null = Get-Startup
        Should -Invoke Get-SwKnownFolder -Times 1 -Exactly -ParameterFilter { $Name -eq 'Startup' }
        Should -Invoke Get-SwKnownFolder -Times 1 -Exactly -ParameterFilter { $Name -eq 'CommonStartup' }
    }

    It 'HE-9 reads no key outside Run and StartupApproved, and never RunOnce' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ A = 'a.exe' })
        Set-Reg 'LocalMachine' $script:RunLm (New-RunKey @{ B = 'b.exe' })
        Set-Folder 'Startup' @((New-StartFile 'D.lnk'))
        $null = Get-Startup
        $script:RegCalls.Count | Should -BeGreaterThan 0
        foreach ($call in $script:RegCalls) {
            $call.Hive | Should -BeIn @('CurrentUser', 'LocalMachine')
            $call.Path | Should -Match '(\\Run|\\Run32|\\StartupFolder)$'
            $call.Path | Should -Not -Match 'RunOnce'
            $call.Path | Should -Match '^(Software|SOFTWARE)\\(WOW6432Node\\)?Microsoft\\Windows\\CurrentVersion\\'
        }
    }

    # ---- which values are entries (HE-10) ---------------------------------------------------------------------

    It 'HE-10 takes only String and ExpandString values with a name and data that is not empty after trimming' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RegKey -Values @(
            (New-RegValue 'Good' 'String' 'C:\Example\good.exe')
            (New-RegValue 'Expanded' 'ExpandString' '%ProgramFiles%\Example\expanded.exe')
            (New-RegValue '' 'String' 'C:\Example\default.exe')
            (New-RegValue 'Blank' 'String' '   ')
            (New-RegValue 'Empty' 'String' '')
            (New-RegValue 'Number' 'DWord' 1)
            (New-RegValue 'Bytes' 'Binary' ([byte[]](1, 2, 3)))
            (New-RegValue 'Many' 'MultiString' @('a', 'b'))
        ))
        $info = Get-Startup
        @($info.Entries | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Expanded', 'Good')
        $info.Registered | Should -Be 2
        (Get-EntryNamed $info 'Expanded').Command | Should -BeExactly '%ProgramFiles%\Example\expanded.exe'
    }

    It 'HE-10 gives a file of a startup folder as an entry with its name with extension and its full path' {
        Set-Folder 'Startup' @((New-StartFile 'Tool.lnk'), (New-StartFile 'Other.url'))
        $info = Get-Startup
        @($info.Entries | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Other.url', 'Tool.lnk')
        (Get-EntryNamed $info 'Tool.lnk').Command | Should -BeExactly 'C:\Users\Example\Startup\Tool.lnk'
    }

    It 'HE-10 skips hidden files, system files and desktop.ini in any letter case' {
        Set-Folder 'Startup' @(
            (New-StartFile 'desktop.ini' $true $false)
            (New-StartFile 'Desktop.INI' $false $false)
            (New-StartFile 'Hidden.lnk' $true $false)
            (New-StartFile 'System.lnk' $false $true)
            (New-StartFile 'Tool.lnk')
        )
        $info = Get-Startup
        @($info.Entries | ForEach-Object { $_.Name }) | Should -Be @('Tool.lnk')
    }

    # ---- approval (HE-10) ---------------------------------------------------------------------------------------

    It 'HE-10 a value in the approval key with the first byte <First> makes the entry active: <Active>' -ForEach $script:Bits {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ ChatApp = 'C:\Example\chat.exe'; NotesSync = 'C:\Example\notes.exe' })
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run') (New-ApprovalKey @((New-Approval 'ChatApp' $First)))
        $info = Get-Startup
        (Get-EntryNamed $info 'ChatApp').Active | Should -Be $Active
        (Get-EntryNamed $info 'NotesSync').Active | Should -BeTrue
        $info.Registered | Should -Be 2
        $info.Count | Should -Be $(if ($Active) { 2 } else { 1 })
    }

    It 'HE-10 counts HKCU Run NotesSync and ChatApp with ChatApp switched off as Registered 2 and Count 1' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ NotesSync = 'C:\Example\notes.exe'; ChatApp = 'C:\Example\chat.exe' })
        $bytes = [byte[]](3, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8)
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run') (New-ApprovalKey @((New-RegValue 'ChatApp' 'Binary' $bytes)))
        $info = Get-Startup
        $info.Registered | Should -Be 2
        $info.Count | Should -Be 1
        (Get-EntryNamed $info 'ChatApp').Active | Should -BeFalse
        (Get-EntryNamed $info 'NotesSync').Active | Should -BeTrue
    }

    It 'HE-10 an approval value of another kind than Binary or with no bytes leaves the entry active: <Label>' -ForEach @(
        @{ Label = 'DWord 3'; Kind = 'DWord'; Data = 3 }
        @{ Label = 'String'; Kind = 'String'; Data = '03' }
        @{ Label = 'empty binary'; Kind = 'Binary'; Data = 'empty' }
    ) {
        $data = $Data
        if (([string]$Data) -ceq 'empty') { $data = [byte[]]::new(0) }
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ ChatApp = 'C:\Example\chat.exe' })
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run') (New-ApprovalKey @((New-RegValue 'ChatApp' $Kind $data)))
        (Get-EntryNamed (Get-Startup) 'ChatApp').Active | Should -BeTrue
    }

    It 'HE-10 an entry without a value in the approval key, and without the approval key, is active' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ ChatApp = 'C:\Example\chat.exe' })
        (Get-EntryNamed (Get-Startup) 'ChatApp').Active | Should -BeTrue
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run') (New-ApprovalKey @((New-Approval 'SomethingElse' 3)))
        (Get-EntryNamed (Get-Startup) 'ChatApp').Active | Should -BeTrue
    }

    It 'HE-10 compares the name of the approval value without regard to letter case' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ ChatApp = 'C:\Example\chat.exe' })
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run') (New-ApprovalKey @((New-Approval 'chatapp' 3)))
        (Get-EntryNamed (Get-Startup) 'ChatApp').Active | Should -BeFalse
    }

    It 'HE-9 HE-10 the approval of <Source> is read from <ApprovalHive> and the key ending <ApprovalPath>' -ForEach @($script:Sources | Where-Object { -not $_.Skip }) {
        if ($Kind -eq 'registry') {
            Set-Reg $Hive $Path (New-RunKey @{ Example = 'C:\Example\example.exe' })
            $name = 'Example'
        }
        else {
            Set-Folder $Folder @((New-StartFile 'Example.lnk'))
            $name = 'Example.lnk'
        }
        (Get-EntryNamed (Get-Startup) $name).Active | Should -BeTrue
        Set-Reg $ApprovalHive $ApprovalPath (New-ApprovalKey @((New-Approval $name 3)))
        $info = Get-Startup
        (Get-EntryNamed $info $name).Active | Should -BeFalse
        $info.Count | Should -Be 0
        $info.Registered | Should -Be 1
    }

    It 'HE-10 the approval key of another source does not switch an entry off' {
        Set-Reg 'LocalMachine' $script:RunLm (New-RunKey @{ Example = 'C:\Example\example.exe' })
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run') (New-ApprovalKey @((New-Approval 'Example' 3)))
        Set-Reg 'LocalMachine' ($script:ApprovedLm + '\StartupFolder') (New-ApprovalKey @((New-Approval 'Example' 3)))
        (Get-EntryNamed (Get-Startup) 'Example').Active | Should -BeTrue
    }

    It 'HE-9 HE-10 the approval key Run32 of the current user also applies to HKCU Run' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ Example = 'C:\Example\example.exe' })
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run32') (New-ApprovalKey @((New-Approval 'Example' 3)))
        $info = Get-Startup
        (Get-EntryNamed $info 'Example').Active | Should -BeFalse
        $info.Count | Should -Be 0
    }

    It 'HE-10 an entry is off when one of the two approval keys of HKCU Run switches it off' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ Example = 'C:\Example\example.exe' })
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run') (New-ApprovalKey @((New-Approval 'Example' 2)))
        Set-Reg 'CurrentUser' ($script:ApprovedCu + '\Run32') (New-ApprovalKey @((New-Approval 'Example' 3)))
        (Get-EntryNamed (Get-Startup) 'Example').Active | Should -BeFalse
    }

    It 'HE-10 an approval key that exists but cannot be read leaves the entries of its source active and is named in Missing' -ForEach @($script:Sources | Where-Object { -not $_.Skip }) {
        if ($Kind -eq 'registry') {
            Set-Reg $Hive $Path (New-RunKey @{ Example = 'C:\Example\example.exe' })
            $name = 'Example'
        }
        else {
            Set-Folder $Folder @((New-StartFile 'Example.lnk'))
            $name = 'Example.lnk'
        }
        Set-RegThrow $ApprovalHive $ApprovalPath 'not allowed'
        $info = Get-Startup
        (Get-EntryNamed $info $name).Active | Should -BeTrue
        $info.Measured | Should -BeTrue
        @($info.Missing) | Should -Contain ($Source + ' approval')
    }

    # ---- what counts as read (HE-11) ------------------------------------------------------------------------------

    It 'HE-11 sources without a key or a folder are empty and count as read' {
        $info = Get-Startup
        $info.Measured | Should -BeTrue
        $info.Reason | Should -BeNullOrEmpty
        $info.Count | Should -Be 0
        $info.Registered | Should -Be 0
        @($info.Entries).Count | Should -Be 0
        @($info.Missing).Count | Should -Be 0
    }

    It 'HE-11 an empty path from Get-SwKnownFolder is an empty source that counts as read' {
        Mock Get-SwKnownFolder { '' }
        $info = Get-Startup
        $info.Measured | Should -BeTrue
        @($info.Missing).Count | Should -Be 0
        @($info.Entries).Count | Should -Be 0
    }

    It 'HE-11 a key of HKLM that cannot be read goes to Missing with its source text, the other sources count on' {
        Set-RegThrow 'LocalMachine' $script:RunLm 'not allowed'
        Set-RegThrow 'LocalMachine' $script:RunLm32 'not allowed'
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ NotesSync = 'C:\Example\notes.exe' })
        Set-Folder 'Startup' @((New-StartFile 'Tool.lnk'))
        $info = Get-Startup
        $info.Measured | Should -BeTrue
        @($info.Missing) | Should -Contain 'HKLM Run'
        if ([System.Environment]::Is64BitOperatingSystem) { @($info.Missing) | Should -Contain 'HKLM Run (32-bit)' }
        $info.Registered | Should -Be 2
        $info.Count | Should -Be 2
    }

    It 'HE-11 a source that cannot be read: <Source>' -ForEach @($script:Sources | Where-Object { -not $_.Skip }) {
        if ($Kind -eq 'registry') { Set-RegThrow $Hive $Path 'not allowed' }
        else { $script:FolderThrow[$script:KnownFolderPaths[$Folder].ToLowerInvariant()] = 'not allowed' }
        $info = Get-Startup
        $info.Measured | Should -BeTrue
        @($info.Missing) | Should -Be @($Source)
    }

    It 'HE-11 when all five sources cannot be read: not measured, no counts, no entries, five names in Missing' {
        if (-not [System.Environment]::Is64BitOperatingSystem) { Set-ItResult -Skipped -Because 'needs a 64-bit host'; return }
        Set-RegThrow 'CurrentUser' $script:RunCu 'not allowed'
        Set-RegThrow 'LocalMachine' $script:RunLm 'not allowed'
        Set-RegThrow 'LocalMachine' $script:RunLm32 'not allowed'
        $script:FolderThrow[$script:KnownFolderPaths['Startup'].ToLowerInvariant()] = 'not allowed'
        $script:FolderThrow[$script:KnownFolderPaths['CommonStartup'].ToLowerInvariant()] = 'not allowed'
        $info = Get-Startup
        $info.Measured | Should -BeFalse
        $info.Reason | Should -Not -BeNullOrEmpty
        $info.Count | Should -BeNullOrEmpty
        $info.Registered | Should -BeNullOrEmpty
        @($info.Entries).Count | Should -Be 0
        @($info.Missing).Count | Should -Be 5
        @($info.Missing | Sort-Object) | Should -Be @($script:SourceOrder | Sort-Object)
    }

    It 'HE-11 a count of 0 is not "not read": a source that exists and is empty is measured' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RegKey)
        Set-Folder 'Startup' @()
        $info = Get-Startup
        $info.Measured | Should -BeTrue
        $info.Count | Should -Be 0
    }

    It 'HE-11 gives Missing as an array of text, also when nothing is missing' {
        $info = Get-Startup
        ($info.PSObject.Properties['Missing'].Value -is [System.Array]) | Should -BeTrue
        $info.PSObject.Properties['Missing'].Value.GetType().GetElementType().FullName | Should -BeIn @('System.String', 'System.Object')
    }

    It 'HE-11 does not write: no writer, no spinner, no question' {
        Set-Reg 'CurrentUser' $script:RunCu (New-RunKey @{ NotesSync = 'C:\Example\notes.exe' })
        $null = Get-Startup
        Should -Invoke Write-Host -Times 0 -Exactly
        Should -Invoke Start-SwSpinner -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }
}
