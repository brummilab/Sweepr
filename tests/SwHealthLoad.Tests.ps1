# Sweepr - tests for the structure of the system state module lib\core\health.ps1: loading and dot-sourcing, the load
# marker, the functions and their parameters, the old name of the data function (Get-SweeprHealth), the query seams
# (Invoke-SwCimQuery, Read-SwRegistryKey, Get-SwFolderFiles, Get-SwKnownFolder, Invoke-SwBoundedJob, Get-SwSystemDrive,
# Get-SwHealthNow, Get-SwSystemPowerStatus) and that the module writes nothing to the console.
#
# The rule numbers in the test names (HE-, S-) number the rules and the safety invariants of the system state behavior; each
# rule and invariant has at least one test. The other test files of the module are SwHealthDisks (drives, last
# optimization, volume), SwHealthData (memory, uptime, updates, restart, power, image), SwHealthStartup (start entries),
# SwHealthReport (Get-SwHealth, findings), SwHealthInterrupt (Ctrl+C) and SwHealthAst (what the file may call).
#
# Interface pinned here (lib\core\health.ps1):
#   marker $script:SWEEPR_HEALTH_LOADED; seams Invoke-SwCimQuery -ClassName -Namespace -Filter -TimeoutSeconds,
#   Read-SwRegistryKey -Hive -Path, Get-SwFolderFiles -Path, Get-SwKnownFolder -Name, Invoke-SwBoundedJob -ScriptBlock
#   -TimeoutSeconds, Get-SwSystemDrive, Get-SwHealthNow, Get-SwSystemPowerStatus; the data functions of the module; the
#   forwarding function Get-SweeprHealth
#
# Seams used with Mock: the seams above, Get-CimInstance (a function of the test shadows it), Start-Job, Wait-Job,
# Receive-Job, Stop-Job and Remove-Job (functions of the test shadow them, because the cmdlets convert their Job argument
# before a mock sees it). Loading and the module as a file are checked in child PowerShell processes below $TestDrive.
#
# Platform notes:
#   - Tests marked [W] need real Windows (registry, known folders, system power status, a job that does not end). They are
#     meant to fail on Linux and belong in tests/linux-known-failures.txt.
#   - The test of a job runs a real job under PowerShell 7 only.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:Functions = @(
        'Invoke-SwCimQuery', 'Read-SwRegistryKey', 'Get-SwFolderFiles', 'Get-SwKnownFolder', 'Invoke-SwBoundedJob', 'Get-SwSystemDrive',
        'Get-SwHealthNow', 'Get-SwSystemPowerStatus', 'Get-SwDiskInfo', 'Get-SwMemoryInfo', 'Get-SwUptimeInfo', 'Get-SwUpdateInfo',
        'Get-SwPendingUpdates', 'Get-SwStartupInfo', 'Get-SwRebootInfo', 'Get-SwHealth', 'Get-SwHealthFindings', 'Get-SwPowerState',
        'Get-SwVolumeHealth', 'Get-SwImageHealth', 'Get-SweeprHealth'
    ) | ForEach-Object { @{ Name = $_ } }
    # Function, parameter, type, default text of the parameter (empty: not checked).
    $script:Signatures = @(
        @{ Function = 'Invoke-SwCimQuery'; Parameter = 'ClassName'; Type = 'System.String'; Default = '' }
        @{ Function = 'Invoke-SwCimQuery'; Parameter = 'Namespace'; Type = 'System.String'; Default = '' }
        @{ Function = 'Invoke-SwCimQuery'; Parameter = 'Filter'; Type = 'System.String'; Default = '' }
        @{ Function = 'Invoke-SwCimQuery'; Parameter = 'TimeoutSeconds'; Type = 'System.Int32'; Default = '' }
        @{ Function = 'Read-SwRegistryKey'; Parameter = 'Hive'; Type = 'System.String'; Default = '' }
        @{ Function = 'Read-SwRegistryKey'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwFolderFiles'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwKnownFolder'; Parameter = 'Name'; Type = 'System.String'; Default = '' }
        @{ Function = 'Invoke-SwBoundedJob'; Parameter = 'ScriptBlock'; Type = 'System.Management.Automation.ScriptBlock'; Default = '' }
        @{ Function = 'Invoke-SwBoundedJob'; Parameter = 'TimeoutSeconds'; Type = 'System.Int32'; Default = '' }
        @{ Function = 'Get-SwDiskInfo'; Parameter = 'Now'; Type = 'System.DateTime'; Default = '' }
        @{ Function = 'Get-SwUptimeInfo'; Parameter = 'Now'; Type = 'System.DateTime'; Default = '' }
        @{ Function = 'Get-SwUpdateInfo'; Parameter = 'Count'; Type = 'System.Int32'; Default = '5' }
        @{ Function = 'Get-SwUpdateInfo'; Parameter = 'Now'; Type = 'System.DateTime'; Default = '' }
        @{ Function = 'Get-SwPendingUpdates'; Parameter = 'TimeoutSeconds'; Type = 'System.Int32'; Default = '10' }
        @{ Function = 'Get-SwHealth'; Parameter = 'Now'; Type = 'System.DateTime'; Default = '' }
        @{ Function = 'Get-SwVolumeHealth'; Parameter = 'DriveLetter'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwImageHealth'; Parameter = 'TimeoutSeconds'; Type = 'System.Int32'; Default = '120' }
        @{ Function = 'Get-SweeprHealth'; Parameter = 'Now'; Type = 'System.DateTime'; Default = '' }
    )
    $script:OldNames = @(
        'Get-SweeprDiskInfo', 'Get-SweeprMemoryInfo', 'Get-SweeprUptimeInfo', 'Get-SweeprUpdateInfo', 'Get-SweeprPendingUpdates',
        'Get-SweeprStartupEntries', 'Get-SystemHealth', 'Show-SystemHealth', 'Test-DiskHealth', 'Test-WindowsUpdate', 'Test-SystemImage',
        'Get-StartupPrograms', 'Clear-DnsCache', 'Optimize-Network'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:Preferences = @(@{ Preference = 'Stop' }, @{ Preference = 'Continue' }, @{ Preference = 'SilentlyContinue' })
    $script:BadTimeouts = @(
        @{ Label = 'zero'; Value = 0 }
        @{ Label = 'a negative number'; Value = -5 }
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
    function script:Test-CanDenyRead {
        if ($script:OnWindows) { return $true }
        try { return ((& id -u) -ne '0') } catch { return $false }
    }
    function script:Deny-Read([string]$Folder) {
        if ($script:OnWindows) {
            $null = & icacls.exe $Folder /deny ('*S-1-1-0:(OI)(CI)(RD,X)') 2>&1
            return ($LASTEXITCODE -eq 0)
        }
        $null = & chmod 000 $Folder
        return ($LASTEXITCODE -eq 0)
    }
    function script:Restore-Read([string]$Folder) {
        if ($script:OnWindows) { $null = & icacls.exe $Folder /remove:d '*S-1-1-0' 2>&1 }
        else { $null = & chmod 755 $Folder }
    }

    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:HealthScript
    $script:HealthAst = Get-FileAst $script:HealthScript
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Loading by dot-sourcing (HE-1)
# ============================================================================

Describe 'lib\core\health.ps1 loaded by dot-sourcing' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'HE-1 defines the function <Name>' -ForEach $script:Functions {
        Assert-Defined @($Name)
    }

    It 'HE-1 has the parameter <Parameter> of <Function> with the type <Type>' -ForEach $script:Signatures {
        $line = Get-ParamLine $Function $Parameter
        $line | Should -Not -BeNullOrEmpty -Because "$Function must have the parameter $Parameter"
        $parts = $line.Split('|')
        $parts[1] | Should -BeExactly $Type
        if ($Default.Length -gt 0) { $parts[3] | Should -BeExactly ('default=' + $Default) }
    }

    It 'HE-1 leaves the old name <Name> undefined (no forwarding function, no alias)' -ForEach $script:OldNames {
        (Get-Command -Name $Name -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
    }

    It 'HE-19 keeps the old name Get-SweeprHealth as a function, not as an alias' {
        $command = Get-Command -Name 'Get-SweeprHealth' -ErrorAction Stop
        $command.CommandType | Should -Be 'Function'
    }

    It 'HE-1 the load marker is set' {
        $script:SWEEPR_HEALTH_LOADED | Should -BeTrue
    }
}

Describe 'loading health.ps1 in a child process' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:SavedEnvChild = Save-Env $script:EnvNames
    }
    AfterEach { Restore-Env $script:SavedEnvChild }

    It 'HE-1 a fresh process loads health.ps1 alone: nothing on either stream, exit 0, the functions are defined' {
        $data = P $TestDrive 'nodata-load'
        $script = '$global:LASTEXITCODE = 42' + "`n" + '. ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" +
        "'RESULT=' + [string]`$LASTEXITCODE + ';' + ((@('Get-SwHealth', 'Get-SwDiskInfo', 'Get-SwStartupInfo', 'Get-SweeprHealth', 'Test-SwAdmin') | Where-Object { Get-Command -Name `$_ -CommandType Function -ErrorAction SilentlyContinue }).Count)"
        $result = Invoke-ChildPowerShell -Script $script -Environment @{ SWEEPR_DATA_DIR = $data }
        $result.Err | Should -BeExactly '' -Because $result.Err
        @(Get-OutLines $result.Out) | Should -Be @('RESULT=42;5')
        $result.ExitCode | Should -Be 0
        [System.IO.Directory]::Exists($data) | Should -BeFalse
    }

    It 'HE-1 loading creates no file in the temp folder and no data folder' {
        $temp = New-Dir (P $TestDrive 'childtemp')
        $before = @(Get-Names $temp)
        $script = '. ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" + "'LOADED'"
        $result = Invoke-ChildPowerShell -Script $script -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-files') }
        $result.Err | Should -BeExactly '' -Because $result.Err
        @(Get-Names $temp) | Should -Be $before
        [System.IO.Directory]::Exists((P $TestDrive 'nodata-files')) | Should -BeFalse
    }

    It 'HE-1 sets strict mode Latest and the error action Stop in the loading scope' {
        $script = '$ErrorActionPreference = ''Continue''' + "`n" + 'Set-StrictMode -Off' + "`n" + '. ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" +
        'try { $null = $undefinedVariableForTest; $strict = ''off'' } catch { $strict = ''on'' }' + "`n" + "'STATE=' + `$ErrorActionPreference + ';' + `$strict"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match 'STATE=Stop;on'
    }

    It 'HE-1 creates no variable in the loading scope except its own script variables and the error preference' {
        $script = '. ' + (ConvertTo-TestLiteral (P $script:CoreDir 'base.ps1')) + "`n" + 'function Test-Load {' + "`n" +
        '    $before = @(Get-Variable -Scope 0 | ForEach-Object { $_.Name })' + "`n" +
        '    . ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" +
        '    $after = @(Get-Variable -Scope 0 | ForEach-Object { $_.Name })' + "`n" +
        '    @($after | Where-Object { $before -notcontains $_ -and $_ -ne ''before'' -and $_ -ne ''ErrorActionPreference'' }) -join '',''' + "`n" +
        '}' + "`n" + "'NEW=' + (Test-Load)"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match '(?m)^NEW=\s*$' -Because $result.Out
    }

    It 'HE-1 the marker stops a second load, and setting it to $false defines everything again' {
        $script = '. ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" +
        'function Get-SwHealthNow { ''sentinel'' }' + "`n" +
        '. ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" +
        '$kept = Get-SwHealthNow' + "`n" +
        '$script:SWEEPR_HEALTH_LOADED = $false' + "`n" +
        '. ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" +
        '$again = Get-SwHealthNow' + "`n" +
        "'KEPT=' + `$kept + ';AGAIN=' + (`$again -ne 'sentinel')"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match 'KEPT=sentinel;AGAIN=True'
    }

    It 'HE-1 loads base.ps1 from its own folder, whatever the working folder holds' {
        $folder = New-Dir (P $TestDrive 'health-own')
        Copy-Item -LiteralPath $script:HealthScript -Destination (P $folder 'health.ps1')
        Copy-Item -LiteralPath (P $script:CoreDir 'base.ps1') -Destination (P $folder 'base.ps1')
        $decoy = New-Dir (P $TestDrive 'decoy-health')
        $null = New-Text (P $decoy 'base.ps1') 'throw ''the decoy was loaded'''
        $null = New-Text (P $decoy 'lib' 'core' 'base.ps1') 'throw ''the decoy was loaded'''
        $script = '. ' + (ConvertTo-TestLiteral (P $folder 'health.ps1')) + "`n" +
        "'LOADED=' + ((@('Test-SwAdmin', 'Format-SwByteSize', 'Get-SwHealth') | Where-Object { Get-Command -Name `$_ -CommandType Function -ErrorAction SilentlyContinue }).Count)"
        $result = Invoke-ChildPowerShell -Script $script -WorkingDirectory $decoy
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match 'LOADED=3'
    }

    It 'HE-1 a folder without base.ps1 makes the load throw' {
        $folder = New-Dir (P $TestDrive 'health-nobase')
        Copy-Item -LiteralPath $script:HealthScript -Destination (P $folder 'health.ps1')
        $script = 'try { . ' + (ConvertTo-TestLiteral (P $folder 'health.ps1')) + "; 'RESULT=NOTHROW' } catch { 'RESULT=THREW' }"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Out | Should -Match 'RESULT=THREW' -Because ($result.Out + $result.Err)
    }

    It 'HE-1 [W] loads alone under Windows PowerShell 5.1 without output on either stream' {
        Assert-Windows
        $powershell = (Get-Command -Name powershell.exe -ErrorAction Stop).Source
        $script = '. ' + (ConvertTo-TestLiteral $script:HealthScript) + "`n" + "'LOADED=' + [bool](Get-Command -Name Get-SwHealth -CommandType Function -ErrorAction SilentlyContinue)"
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($script))
        $result = Invoke-ChildProcess -FileName $powershell -Arguments "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded" -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-51'); SWEEPR_NO_OPLOG = '1' }
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match 'LOADED=True'
        $result.ExitCode | Should -Be 0
    }
}

# ============================================================================
# The module writes nothing, asks nothing, starts nothing (HE-1, S-3)
# ============================================================================

Describe 'the module and the console' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-CimFake
        Use-RegFake
        Use-HealthBase
        Mock Get-SwFolderFiles { [pscustomobject]@{ Exists = $false; Files = @() } }
        Mock Get-SwKnownFolder { '' }
        Mock Invoke-SwBoundedJob { [pscustomobject]@{ Completed = $false; TimedOut = $false; Output = @(); Error = 'not run in this test' } }
        Mock Read-Host { $script:Calls.Add('ask') }
        Mock Clear-Host { $script:Calls.Add('clear') }
    }
    AfterEach { Stop-Case }

    It 'HE-1 S-3 Get-SwHealth gives one object and no information record, and writes nothing' {
        $all = @(Get-SwHealth -Now $script:Now *>&1)
        $all.Count | Should -Be 1
        $all[0] | Should -Not -BeOfType [System.Management.Automation.InformationRecord]
        Should -Invoke Start-SwSpinner -Times 0 -Exactly
        Should -Invoke Write-Host -Times 0 -Exactly
        Should -Invoke Write-SwInfo -Times 0 -Exactly
        Should -Invoke Write-SwSuccess -Times 0 -Exactly
        Should -Invoke Write-SwWarning -Times 0 -Exactly
        Should -Invoke Write-SwError -Times 0 -Exactly
        Should -Invoke Write-SwDryRun -Times 0 -Exactly
    }

    It 'S-3 Get-SwHealth asks nothing, clears nothing and writes no log line' {
        $null = Get-SwHealth -Now $script:Now
        Should -Invoke Read-Host -Times 0 -Exactly
        Should -Invoke Clear-Host -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }

    It 'HE-1 the data functions write nothing to any stream (<Name>)' -ForEach @(
        @{ Name = 'Get-SwDiskInfo' }
        @{ Name = 'Get-SwMemoryInfo' }
        @{ Name = 'Get-SwUptimeInfo' }
        @{ Name = 'Get-SwUpdateInfo' }
        @{ Name = 'Get-SwPendingUpdates' }
        @{ Name = 'Get-SwStartupInfo' }
        @{ Name = 'Get-SwRebootInfo' }
        @{ Name = 'Get-SwPowerState' }
        @{ Name = 'Get-SwImageHealth' }
    ) {
        Mock Get-SwSystemPowerStatus { [pscustomobject]@{ PowerLineStatus = 'Unknown'; NoSystemBattery = $null } }
        $all = @(& $Name *>&1)
        $all.Count | Should -Be 1 -Because ($Name + ' gives one object')
        $all[0] | Should -Not -BeOfType [System.Management.Automation.InformationRecord]
        $script:Calls.Count | Should -Be 0 -Because ($Name + ' writes nothing and asks nothing')
    }

    It 'HE-1 Get-SwVolumeHealth gives one object and writes nothing' {
        $all = @(Get-SwVolumeHealth -DriveLetter 'C' *>&1)
        $all.Count | Should -Be 1
        $script:Calls.Count | Should -Be 0
    }
}

# ============================================================================
# Get-SwSystemDrive (HE-2), Get-SwHealthNow, Get-SwSystemPowerStatus
# ============================================================================

Describe 'Get-SwSystemDrive, Get-SwHealthNow and Get-SwSystemPowerStatus' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'HE-2 gives $null on a host that has no drive letters' {
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'this host has drive letters'; return }
        Get-SwSystemDrive | Should -BeNullOrEmpty
    }

    It 'HE-2 [W] gives a capital letter and a colon' {
        Assert-Windows
        Get-SwSystemDrive | Should -MatchExactly '^[A-Z]:$'
    }

    It 'HE-2 gives one value and never throws' {
        { $null = Get-SwSystemDrive } | Should -Not -Throw
        @(Get-SwSystemDrive).Count | Should -BeLessOrEqual 1
    }

    It 'Get-SwHealthNow gives the current local time as a [datetime]' {
        $now = Get-SwHealthNow
        $now | Should -BeOfType [datetime]
        ([Math]::Abs(([datetime]::Now - $now).TotalSeconds)) | Should -BeLessThan 30
    }

    It 'HE-15 Get-SwSystemPowerStatus gives Unknown and $null on a host without System.Windows.Forms' {
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'this host has System.Windows.Forms'; return }
        $status = Get-SwSystemPowerStatus
        $status.PowerLineStatus | Should -BeExactly 'Unknown'
        $status.NoSystemBattery | Should -BeNullOrEmpty
    }

    It 'HE-15 [W] gives a known power line value and a boolean or $null for the missing battery' {
        Assert-Windows
        $status = Get-SwSystemPowerStatus
        $status.PowerLineStatus | Should -BeIn @('Online', 'Offline', 'Unknown')
        if ($null -ne $status.NoSystemBattery) { $status.NoSystemBattery | Should -BeOfType [bool] }
    }
}

# ============================================================================
# Get-SwKnownFolder and Get-SwFolderFiles (HE-9, HE-10)
# ============================================================================

Describe 'Get-SwKnownFolder' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'HE-9 gives an empty string for a name that is not Startup or CommonStartup (<Label>)' -ForEach @(
        @{ Label = 'Desktop'; Value = 'Desktop' }
        @{ Label = 'an empty name'; Value = '' }
        @{ Label = 'a path'; Value = 'C:\Windows' }
        @{ Label = 'lower case'; Value = 'bogus' }
    ) {
        Get-SwKnownFolder -Name $Value | Should -BeExactly ''
    }

    It 'HE-9 never throws, also for $null' {
        { $null = Get-SwKnownFolder -Name $null } | Should -Not -Throw
    }

    It 'HE-9 gives an empty string on a host without these folders' {
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'this host has these folders'; return }
        Get-SwKnownFolder -Name 'Startup' | Should -BeExactly ''
        Get-SwKnownFolder -Name 'CommonStartup' | Should -BeExactly ''
    }

    It 'HE-9 [W] gives the full path of the Startup folder and of the Common Startup folder' {
        Assert-Windows
        $user = Get-SwKnownFolder -Name 'Startup'
        $common = Get-SwKnownFolder -Name 'CommonStartup'
        $user | Should -Match '^[A-Za-z]:\\'
        $common | Should -Match '^[A-Za-z]:\\'
        $user | Should -Not -BeExactly $common
        $user | Should -Match 'Startup$'
        $common | Should -Match 'Startup$'
    }
}

Describe 'Get-SwFolderFiles' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:Folder = New-Dir (P (New-Work) 'Startup [x]')
    }

    It 'HE-10 gives Exists $false and no files for an empty path, a missing folder and a file' -ForEach @(
        @{ Case = 'empty' }
        @{ Case = 'missing' }
        @{ Case = 'file' }
    ) {
        $path = ''
        if ($Case -eq 'missing') { $path = P $script:Folder 'nothing' }
        if ($Case -eq 'file') { $path = New-File (P $script:Folder 'afile.txt') }
        $result = Get-SwFolderFiles -Path $path
        $result.Exists | Should -BeFalse
        @($result.Files).Count | Should -Be 0
    }

    It 'HE-10 lists the direct files with Name, FullName, Hidden and System, and neither folders nor files below them' {
        $null = New-File (P $script:Folder 'Tool.lnk')
        $null = New-File (P $script:Folder 'Other.url')
        $null = New-File (P $script:Folder 'sub' 'Deep.lnk')
        $result = Get-SwFolderFiles -Path $script:Folder
        $result.Exists | Should -BeTrue
        $files = @($result.Files)
        $files.Count | Should -Be 2
        @($files | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('Other.url', 'Tool.lnk')
        $tool = @($files | Where-Object { $_.Name -eq 'Tool.lnk' })[0]
        $tool.FullName | Should -BeExactly (P $script:Folder 'Tool.lnk')
        $tool.Hidden | Should -BeFalse
        $tool.System | Should -BeFalse
        $tool.Hidden | Should -BeOfType [bool]
        $tool.System | Should -BeOfType [bool]
    }

    It 'HE-10 gives an array for one file and for none' {
        $empty = Get-SwFolderFiles -Path $script:Folder
        $empty.Exists | Should -BeTrue
        @($empty.Files).Count | Should -Be 0
        $null = New-File (P $script:Folder 'Single.lnk')
        $one = Get-SwFolderFiles -Path $script:Folder
        @($one.Files).Count | Should -Be 1
        ($one.PSObject.Properties['Files'].Value -is [System.Array]) | Should -BeTrue
    }

    It 'HE-10 marks a hidden file as Hidden' {
        $name = 'hidden.lnk'
        if (-not $script:OnWindows) { $name = '.hidden.lnk' }
        $path = New-File (P $script:Folder $name)
        if ($script:OnWindows) { [System.IO.File]::SetAttributes($path, [System.IO.FileAttributes]::Hidden) }
        $result = Get-SwFolderFiles -Path $script:Folder
        $hidden = @($result.Files | Where-Object { $_.Name -eq $name })[0]
        $hidden.Hidden | Should -BeTrue
        $hidden.System | Should -BeFalse
    }

    It 'HE-10 [W] marks a system file as System' {
        Assert-Windows
        $path = New-File (P $script:Folder 'system.lnk')
        [System.IO.File]::SetAttributes($path, [System.IO.FileAttributes]::System)
        $result = Get-SwFolderFiles -Path $script:Folder
        $entry = @($result.Files | Where-Object { $_.Name -eq 'system.lnk' })[0]
        $entry.System | Should -BeTrue
    }

    It 'HE-10 reads a folder whose name holds brackets literally' {
        $other = New-Dir (P (Split-Path -Parent $script:Folder) 'Startup x')
        $null = New-File (P $other 'Wrong.lnk')
        $null = New-File (P $script:Folder 'Right.lnk')
        $result = Get-SwFolderFiles -Path $script:Folder
        @($result.Files | ForEach-Object { $_.Name }) | Should -Be @('Right.lnk')
    }

    It 'HE-10 throws for a folder that exists and cannot be read' {
        if (-not (Test-CanDenyRead)) { Set-ItResult -Skipped -Because 'this user can read every folder'; return }
        $null = New-File (P $script:Folder 'One.lnk')
        if (-not (Deny-Read $script:Folder)) { Set-ItResult -Skipped -Because 'the folder could not be made unreadable'; return }
        try { { $null = Get-SwFolderFiles -Path $script:Folder } | Should -Throw }
        finally { Restore-Read $script:Folder }
    }
}

# ============================================================================
# Read-SwRegistryKey (HE-9, S-8) - the registry of Windows
# ============================================================================

Describe 'Read-SwRegistryKey' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'HE-9 [W] gives $null for a key that does not exist' {
        Assert-Windows
        Read-SwRegistryKey -Hive 'LocalMachine' -Path 'SOFTWARE\Sweepr\Example\DoesNotExist' | Should -BeNullOrEmpty
        Read-SwRegistryKey -Hive 'CurrentUser' -Path 'Software\Sweepr\Example\DoesNotExist' | Should -BeNullOrEmpty
    }

    It 'HE-9 [W] gives values with Name, Kind and Data, and the names of the subkeys as strings' {
        Assert-Windows
        $key = Read-SwRegistryKey -Hive 'LocalMachine' -Path 'SOFTWARE\Microsoft\Windows\CurrentVersion'
        $key | Should -Not -BeNullOrEmpty
        $values = @($key.Values)
        $values.Count | Should -BeGreaterThan 0
        $dir = @($values | Where-Object { $_.Name -eq 'ProgramFilesDir' })[0]
        $dir.Kind | Should -BeExactly 'String'
        $dir.Data | Should -BeOfType [string]
        @($key.SubKeyNames) | Should -Contain 'Run'
        @($key.SubKeyNames)[0] | Should -BeOfType [string]
    }

    It 'HE-9 [W] reads a key of the current user' {
        Assert-Windows
        $key = Read-SwRegistryKey -Hive 'CurrentUser' -Path 'Software\Microsoft\Windows\CurrentVersion'
        $key | Should -Not -BeNullOrEmpty
        @($key.SubKeyNames) | Should -Contain 'Explorer'
    }

    It 'HE-9 [W] gives only the kinds String, ExpandString, Binary, DWord, QWord, MultiString and Unknown' {
        Assert-Windows
        $key = Read-SwRegistryKey -Hive 'LocalMachine' -Path 'SOFTWARE\Microsoft\Windows NT\CurrentVersion'
        $key | Should -Not -BeNullOrEmpty
        foreach ($value in @($key.Values)) { $value.Kind | Should -BeIn @('String', 'ExpandString', 'Binary', 'DWord', 'QWord', 'MultiString', 'Unknown') }
    }

    It 'HE-9 opens the key read-only and LocalMachine in the 64-bit view (the text of the function)' {
        $function = @($script:HealthAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Read-SwRegistryKey' }, $true))[0]
        $text = $function.Extent.Text
        $text | Should -Match 'Registry64'
        $text | Should -Match 'OpenBaseKey'
        $opens = @(Get-Members $function | Where-Object { $_.Member.Extent.Text -eq 'OpenSubKey' })
        $opens.Count | Should -BeGreaterThan 0
        foreach ($open in $opens) { @($open.Arguments).Count | Should -Be 1 -Because $open.Extent.Text }
    }
}

# ============================================================================
# Invoke-SwCimQuery (HE-3, S-9)
# ============================================================================

Describe 'Invoke-SwCimQuery' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Answer = @([pscustomobject]@{ Name = 'one' }, [pscustomobject]@{ Name = 'two' })
        $script:CimShadowCalls = [System.Collections.Generic.List[object]]::new()
        # The CIM cmdlet does not exist on every host; a function of the same name stands in for it (a function wins over a cmdlet).
        function Get-CimInstance {
            [CmdletBinding()]
            param($ClassName, $Namespace, $Filter, $OperationTimeoutSec, $ComputerName, $CimSession, $Query)
            $null
        }
        Mock Get-CimInstance {
            $script:CimShadowCalls.Add([pscustomobject]@{
                    ClassName = $PesterBoundParameters['ClassName']; Namespace = $PesterBoundParameters['Namespace']; Filter = $PesterBoundParameters['Filter']
                    Timeout = $PesterBoundParameters['OperationTimeoutSec']; ErrorAction = $PesterBoundParameters['ErrorAction']; Keys = @($PesterBoundParameters.Keys)
                })
            if ($null -ne $script:CimShadowThrow) { throw $script:CimShadowThrow }
            $script:Answer
        }
        $script:CimShadowThrow = $null
    }
    AfterEach { Stop-Case }

    It 'HE-3 calls Get-CimInstance once with the class, the namespace, the filter, the time limit and ErrorAction Stop' {
        $result = @(Invoke-SwCimQuery -ClassName 'Win32_LogicalDisk' -Namespace 'root/cimv2' -Filter 'DriveType=3' -TimeoutSeconds 7)
        $script:CimShadowCalls.Count | Should -Be 1
        $call = $script:CimShadowCalls[0]
        $call.ClassName | Should -BeExactly 'Win32_LogicalDisk'
        $call.Namespace | Should -BeExactly 'root/cimv2'
        $call.Filter | Should -BeExactly 'DriveType=3'
        $call.Timeout | Should -Be 7
        [string]$call.ErrorAction | Should -BeExactly 'Stop'
        $result.Count | Should -Be 2
        $result[0].Name | Should -BeExactly 'one'
    }

    It 'HE-3 uses the namespace root/cimv2 when none is given' {
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem')
        $script:CimShadowCalls[0].Namespace | Should -BeExactly 'root/cimv2'
    }

    It 'HE-3 passes no filter when none is given' {
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem')
        $script:CimShadowCalls[0].Keys | Should -Not -Contain 'Filter'
    }

    It 'HE-3 S-9 passes no other parameter than the five (no computer name, no session, no query)' {
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_LogicalDisk' -Filter 'DriveType=3')
        foreach ($key in @($script:CimShadowCalls[0].Keys)) { $key | Should -BeIn @('ClassName', 'Namespace', 'Filter', 'OperationTimeoutSec', 'ErrorAction') }
        $script:CimShadowCalls[0].Keys | Should -Contain 'OperationTimeoutSec'
    }

    It 'HE-3 S-9 uses 10 seconds when no time limit is given and the variable is not set' {
        Remove-Variable -Name SwHealthCimTimeoutSeconds -Scope Script -ErrorAction SilentlyContinue
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem')
        $script:CimShadowCalls[0].Timeout | Should -Be 10
    }

    It 'HE-3 S-9 reads the time limit from the variable SwHealthCimTimeoutSeconds at every call' {
        $script:SwHealthCimTimeoutSeconds = 3
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem')
        $script:SwHealthCimTimeoutSeconds = 4
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem')
        $script:CimShadowCalls[0].Timeout | Should -Be 3
        $script:CimShadowCalls[1].Timeout | Should -Be 4
    }

    It 'HE-3 S-9 takes the explicit time limit before the variable' {
        $script:SwHealthCimTimeoutSeconds = 3
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem' -TimeoutSeconds 9)
        $script:CimShadowCalls[0].Timeout | Should -Be 9
    }

    It 'HE-3 S-9 uses 10 seconds when the variable is <Label>' -ForEach $script:BadTimeouts {
        $script:SwHealthCimTimeoutSeconds = $Value
        $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem')
        $script:CimShadowCalls[0].Timeout | Should -Be 10
    }

    It 'HE-3 throws when the query fails' {
        $script:CimShadowThrow = 'query failed'
        { $null = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem') } | Should -Throw '*query failed*'
    }

    It 'HE-3 gives no object for no result' {
        $script:Answer = @()
        @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem').Count | Should -Be 0
    }
}

Describe 'Invoke-SwCimQuery on Windows' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'HE-3 [W] answers a real local query within a time limit of one second' {
        Assert-Windows
        $result = @(Invoke-SwCimQuery -ClassName 'Win32_OperatingSystem' -TimeoutSeconds 1)
        $result.Count | Should -Be 1
    }

    It 'HE-3 [W] throws for a class that does not exist' {
        Assert-Windows
        { $null = @(Invoke-SwCimQuery -ClassName 'Win32_SweeprDoesNotExist' -TimeoutSeconds 5) } | Should -Throw
    }
}

# ============================================================================
# Invoke-SwBoundedJob (HE-13, S-9)
# ============================================================================

Describe 'Invoke-SwBoundedJob with the job commands replaced' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:JobEvents = [System.Collections.Generic.List[string]]::new()
        $script:JobPlan = @{ StateAfterWait = 'Completed'; Output = @(); StartThrows = $null; WaitThrows = $null; ReceiveThrows = $null }
        $script:FakeJob = [pscustomobject]@{ State = 'Running'; Id = 7; Name = 'Job7' }
        $script:StartedWith = $null
        $script:WaitTimeout = $null
        $script:RemovedForce = $null
        function Start-Job {
            [CmdletBinding()]
            param($ScriptBlock, $ArgumentList, $InitializationScript, $Name, $InputObject)
            $script:JobEvents.Add('start')
            $script:StartedWith = $ScriptBlock
            if ($null -ne $script:JobPlan.StartThrows) { throw $script:JobPlan.StartThrows }
            $script:FakeJob
        }
        function Wait-Job {
            [CmdletBinding()]
            param([Parameter(ValueFromPipeline = $true, Position = 0)]$Job, $Id, $Name, $Timeout, [switch]$Any, [switch]$Force)
            process {
                $script:JobEvents.Add('wait')
                $script:WaitTimeout = $Timeout
                if ($null -ne $script:JobPlan.WaitThrows) { throw $script:JobPlan.WaitThrows }
                if ($script:JobPlan.StateAfterWait -ne 'Running') { $script:FakeJob.State = $script:JobPlan.StateAfterWait; $script:FakeJob }
            }
        }
        function Receive-Job {
            [CmdletBinding()]
            param([Parameter(ValueFromPipeline = $true, Position = 0)]$Job, $Id, $Name, [switch]$Keep, [switch]$Wait, [switch]$AutoRemoveJob)
            process {
                $script:JobEvents.Add('receive')
                if ($null -ne $script:JobPlan.ReceiveThrows) { throw $script:JobPlan.ReceiveThrows }
                $script:JobPlan.Output
            }
        }
        function Stop-Job {
            [CmdletBinding()]
            param([Parameter(ValueFromPipeline = $true, Position = 0)]$Job, $Id, $Name, [switch]$PassThru)
            process { $script:JobEvents.Add('stop'); $script:FakeJob.State = 'Stopped' }
        }
        function Remove-Job {
            [CmdletBinding()]
            param([Parameter(ValueFromPipeline = $true, Position = 0)]$Job, $Id, $Name, [switch]$Force)
            process { $script:JobEvents.Add('remove'); $script:RemovedForce = [bool]$Force }
        }
        function Get-JobEventCount([string]$Name) { @($script:JobEvents | Where-Object { $_ -eq $Name }).Count }
    }

    It 'HE-13 starts one job with the script block, waits with the time limit, reads a finished job, and removes it with -Force' {
        $block = { 1 + 1 }
        $script:JobPlan.Output = @(2)
        $result = Invoke-SwBoundedJob -ScriptBlock $block -TimeoutSeconds 5
        Get-JobEventCount 'start' | Should -Be 1
        Get-JobEventCount 'wait' | Should -Be 1
        Get-JobEventCount 'receive' | Should -Be 1
        Get-JobEventCount 'remove' | Should -Be 1
        $script:StartedWith.ToString() | Should -BeExactly $block.ToString()
        $script:WaitTimeout | Should -Be 5
        $script:RemovedForce | Should -BeTrue
        $result.Completed | Should -BeTrue
        $result.TimedOut | Should -BeFalse
        $result.Error | Should -BeNullOrEmpty
        @($result.Output) | Should -Be @(2)
    }

    It 'HE-13 a finished job gets no Stop-Job' {
        $script:JobPlan.Output = @(1)
        $null = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 5
        Get-JobEventCount 'stop' | Should -Be 0
    }

    It 'HE-13 a job that runs after the wait is stopped and removed, not read: Completed $false, TimedOut $true, Error time limit' {
        $script:JobPlan.StateAfterWait = 'Running'
        $result = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2
        Get-JobEventCount 'receive' | Should -Be 0
        Get-JobEventCount 'stop' | Should -Be 1
        Get-JobEventCount 'remove' | Should -Be 1
        $result.Completed | Should -BeFalse
        $result.TimedOut | Should -BeTrue
        $result.Error | Should -BeExactly 'time limit'
        @($result.Output).Count | Should -Be 0
    }

    It 'HE-13 stops the job before it removes it' {
        $script:JobPlan.StateAfterWait = 'Running'
        $null = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2
        $script:JobEvents.IndexOf('stop') | Should -BeLessThan $script:JobEvents.IndexOf('remove')
    }

    It 'HE-13 a job in the state <State> is neither completed nor timed out, has an error text, and is removed' -ForEach @(
        @{ State = 'Failed' }
        @{ State = 'Stopped' }
        @{ State = 'Blocked' }
    ) {
        $script:JobPlan.StateAfterWait = $State
        $result = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2
        $result.Completed | Should -BeFalse
        $result.TimedOut | Should -BeFalse
        $result.Error | Should -Not -BeNullOrEmpty
        Get-JobEventCount 'remove' | Should -Be 1
    }

    It 'HE-13 a failing start gives Completed $false, TimedOut $false, the reason, and no Remove-Job' {
        $script:JobPlan.StartThrows = 'cannot start the job'
        $result = $null
        { $script:Result = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2 } | Should -Not -Throw
        $result = $script:Result
        $result.Completed | Should -BeFalse
        $result.TimedOut | Should -BeFalse
        $result.Error | Should -Match 'cannot start the job'
        Get-JobEventCount 'remove' | Should -Be 0
        Get-JobEventCount 'wait' | Should -Be 0
    }

    It 'HE-13 a failing read gives Completed $false and the reason, and still removes the job' {
        $script:JobPlan.ReceiveThrows = 'cannot read the job'
        $result = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2
        $result.Completed | Should -BeFalse
        $result.TimedOut | Should -BeFalse
        $result.Error | Should -Match 'cannot read the job'
        Get-JobEventCount 'remove' | Should -Be 1
    }

    It 'HE-13 a failing wait gives no completed job, never throws, and removes the job' {
        $script:JobPlan.WaitThrows = 'cannot wait'
        { $script:Result = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2 } | Should -Not -Throw
        $script:Result.Completed | Should -BeFalse
        Get-JobEventCount 'remove' | Should -Be 1
    }

    It 'HE-13 gives one object and writes nothing' {
        Mock Write-Host {}
        $script:JobPlan.Output = @(1)
        $all = @(Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2 *>&1)
        $all.Count | Should -Be 1
        Should -Invoke Write-Host -Times 0 -Exactly
    }

    It 'HE-13 gives Output as an array for no, one and several results' -ForEach @(
        @{ Results = @(); Expected = 0 }
        @{ Results = @('a'); Expected = 1 }
        @{ Results = @('a', 'b'); Expected = 2 }
    ) {
        $script:JobPlan.Output = $Results
        $result = Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 2
        @($result.Output).Count | Should -Be $Expected
        $result.PSObject.Properties['Output'].Value -is [System.Array] | Should -BeTrue
    }
}

Describe 'Invoke-SwBoundedJob with a real job' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'HE-13 a job that ends gives its output, and no job is left behind' {
        if ($script:IsDesktop) { Set-ItResult -Skipped -Because 'the real job test runs under PowerShell 7'; return }
        $before = @(Get-Job).Count
        $result = Invoke-SwBoundedJob -ScriptBlock { 1 + 1 } -TimeoutSeconds 60
        $result.Completed | Should -BeTrue
        $result.TimedOut | Should -BeFalse
        @($result.Output) | Should -Be @(2)
        @(Get-Job).Count | Should -Be $before
    }

    It 'HE-13 a job that fails is not completed, and no job is left behind' {
        if ($script:IsDesktop) { Set-ItResult -Skipped -Because 'the real job test runs under PowerShell 7'; return }
        $before = @(Get-Job).Count
        $result = Invoke-SwBoundedJob -ScriptBlock { throw 'example failure' } -TimeoutSeconds 60
        $result.Completed | Should -BeFalse
        $result.TimedOut | Should -BeFalse
        $result.Error | Should -Not -BeNullOrEmpty
        @(Get-Job).Count | Should -Be $before
    }

    It 'HE-13 a job that runs past the time limit is stopped: TimedOut, and no job is left behind' {
        if ($script:IsDesktop) { Set-ItResult -Skipped -Because 'the real job test runs under PowerShell 7'; return }
        $before = @(Get-Job).Count
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-SwBoundedJob -ScriptBlock { Start-Sleep -Seconds 120 } -TimeoutSeconds 2
        $watch.Stop()
        $result.TimedOut | Should -BeTrue
        $result.Completed | Should -BeFalse
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 30
        @(Get-Job).Count | Should -Be $before
    }

    It 'HE-13 [W] a job that blocks for good is given up within 12 seconds, under Windows PowerShell 5.1 and 7' {
        Assert-Windows
        $before = @(Get-Job).Count
        $watch = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-SwBoundedJob -ScriptBlock { [System.Threading.Thread]::Sleep(-1) } -TimeoutSeconds 2
        $watch.Stop()
        $watch.Elapsed.TotalSeconds | Should -BeLessThan 12
        $result.TimedOut | Should -BeTrue
        @(Get-Job).Count | Should -Be $before
    }
}

# ============================================================================
# The forwarding function of the old name (HE-19)
# ============================================================================

Describe 'Get-SweeprHealth' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:Marker = [pscustomobject]@{ Name = 'result of Get-SwHealth' }
        $script:ForwardedKeys = $null
        $script:ForwardedNow = $null
        Mock Get-SwHealth {
            $script:ForwardedKeys = @($PesterBoundParameters.Keys)
            if ($PesterBoundParameters.ContainsKey('Now')) { $script:ForwardedNow = $PesterBoundParameters['Now'] }
            $script:Marker
        }
    }

    It 'HE-19 calls Get-SwHealth once and gives its result unchanged' {
        $result = @(Get-SweeprHealth)
        Should -Invoke Get-SwHealth -Times 1 -Exactly
        $result.Count | Should -Be 1
        [object]::ReferenceEquals($result[0], $script:Marker) | Should -BeTrue
    }

    It 'HE-19 forwards -Now' {
        $moment = [datetime]::new(2026, 1, 2, 3, 4, 5)
        $null = Get-SweeprHealth -Now $moment
        $script:ForwardedNow | Should -Be $moment
    }

    It 'HE-19 forwards no parameter that was not given' {
        $null = Get-SweeprHealth
        @($script:ForwardedKeys).Count | Should -Be 0
    }
}
