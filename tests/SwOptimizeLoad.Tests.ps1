# Sweepr - tests for the structure of the optimize command: bin\optimize.ps1 as a file (parameter block, loading and
# dot-sourcing, the functions and their parameters, the check of the installation path), the text cleaning
# (ConvertTo-SwOptimizeText) and the shape of the head of the script.
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeMain (options, exit codes, help,
# the whole script in a child process), SwOptimizeStatus (head, status line, steps and sections), SwOptimizeDrives (disk
# health, the decision, drive optimization), SwOptimizeReport (updates, restart, startup apps), SwOptimizeImage (system image,
# questions), SwOptimizeSfc (System File Checker), SwOptimizeActions (the three actions), SwOptimizeSummary (summary, exit
# codes, words that never appear), SwOptimizeInterrupt (Ctrl+C) and SwOptimizeAst (what the file may call).
#
# Interface pinned here:
#   bin\optimize.ps1   [CmdletBinding(PositionalBinding = $false)], three [switch] parameters DryRun (dry-run), DebugMode (d),
#                      ShowHelp (h); functions Invoke-SwOptimizeMain, Start-SwOptimizeRun, Show-SwOptimizeHelp,
#                      Get-SwOptimizePathCollision, Get-SwOptimizeDecision, Get-SwPlatformInfo, Get-SwSfcPath,
#                      Invoke-SwVolumeOptimize, Invoke-SwImageRepair, Invoke-SwSystemFileCheck, ConvertFrom-SwSfcBytes,
#                      Get-SwSfcVerdict, Read-SwOptimizeAnswer, Clear-SwOptimizeInputBuffer, ConvertTo-SwOptimizeText
#
# The whole script and its loading run in child PowerShell processes below $TestDrive, with the environment variables pointing
# there, without input and without any real action.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host. The collision check is called with the edition Desktop on
#     every host (the pattern rules of pwsh 7 are enough); the real Windows PowerShell 5.1 cases are marked [W].
#   - Tests marked [W] need real Windows. They are meant to fail on Linux and belong in tests/linux-known-failures.txt.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:Signatures = @(
        @{ Function = 'Invoke-SwOptimizeMain'; Parameter = 'DryRun'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Invoke-SwOptimizeMain'; Parameter = 'DebugMode'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Invoke-SwOptimizeMain'; Parameter = 'ShowHelp'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Start-SwOptimizeRun'; Parameter = 'IsDryRun'; Type = 'System.Boolean'; Default = '' }
        @{ Function = 'Get-SwOptimizePathCollision'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwOptimizePathCollision'; Parameter = 'Edition'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwOptimizeDecision'; Parameter = 'IsAdmin'; Type = 'System.Boolean'; Default = '' }
        @{ Function = 'Get-SwOptimizeDecision'; Parameter = 'Interactive'; Type = 'System.Boolean'; Default = '' }
        @{ Function = 'Get-SwSfcPath'; Parameter = 'SystemDirectory'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwSfcPath'; Parameter = 'Is64BitProcess'; Type = 'System.Boolean'; Default = '' }
        @{ Function = 'Get-SwSfcPath'; Parameter = 'Is64BitOs'; Type = 'System.Boolean'; Default = '' }
        @{ Function = 'Invoke-SwVolumeOptimize'; Parameter = 'DriveLetter'; Type = 'System.String'; Default = '' }
        @{ Function = 'ConvertFrom-SwSfcBytes'; Parameter = 'Bytes'; Type = 'System.Byte[]'; Default = '' }
        @{ Function = 'Get-SwSfcVerdict'; Parameter = 'ExitCode'; Type = 'System.Int32'; Default = '' }
        @{ Function = 'Get-SwSfcVerdict'; Parameter = 'Text'; Type = 'System.String'; Default = '' }
        @{ Function = 'Read-SwOptimizeAnswer'; Parameter = 'Prompt'; Type = 'System.String'; Default = '' }
        @{ Function = 'ConvertTo-SwOptimizeText'; Parameter = 'Text'; Type = 'System.String'; Default = '' }
    )
    $script:DecisionParameters = @('IsAdmin', 'SystemDrive', 'DiskHealth', 'Interactive', 'MediaType', 'Power', 'VolumeHealth') | ForEach-Object { @{ Parameter = $_ } }
    $script:ScriptFunctions = @(
        'Invoke-SwOptimizeMain', 'Start-SwOptimizeRun', 'Show-SwOptimizeHelp', 'Get-SwOptimizePathCollision', 'Get-SwOptimizeDecision',
        'Get-SwPlatformInfo', 'Get-SwSfcPath', 'Invoke-SwVolumeOptimize', 'Invoke-SwImageRepair', 'Invoke-SwSystemFileCheck',
        'ConvertFrom-SwSfcBytes', 'Get-SwSfcVerdict', 'Read-SwOptimizeAnswer', 'Clear-SwOptimizeInputBuffer', 'ConvertTo-SwOptimizeText'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:ModuleFunctions = @(
        'Format-SwByteSize', 'Test-SwAdmin', 'Write-SwInfo', 'Write-SwOperation', 'Start-SwSection', 'Show-SwResultFrame', 'Set-SwDryRunMode',
        'Test-SwDryRunMode', 'Get-SwHealth', 'Get-SwHealthNow', 'Get-SwSystemDrive', 'Get-SwPowerState', 'Get-SwVolumeHealth', 'Get-SwImageHealth'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:OldNames = @(
        'Main', 'Get-SystemHealth', 'Show-SystemHealth', 'Clear-DnsCache', 'Optimize-Network', 'Get-StartupPrograms', 'Test-SystemImage', 'Test-DiskHealth',
        'Test-WindowsUpdate', 'Show-OptimizeSummary', 'Show-OptimizeHelp', 'Optimize-DiskDrive', 'Test-SweeprDiskPowerReady', 'Test-SystemDriveOptimizable',
        'Get-SystemDriveLetter', 'Test-SystemFiles', 'Read-SfcOutput', 'Test-SwVolumePresent'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:OldVariables = @('OptimizationsApplied', 'IssuesFound', 'IssuesFixed', 'DryRun') | ForEach-Object { @{ Name = $_ } }
    $script:CleanedRanges = @(
        @{ From = 0x00; To = 0x1F; Label = 'U+0000 to U+001F' }
        @{ From = 0x7F; To = 0x9F; Label = 'U+007F to U+009F' }
        @{ From = 0x202A; To = 0x202E; Label = 'U+202A to U+202E' }
        @{ From = 0x2066; To = 0x2069; Label = 'U+2066 to U+2069' }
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
    # ---- the positive lists of commands and members, and the checker that applies them to a file ------------------------

    $script:CommonCommands = @('Where-Object', 'ForEach-Object', 'Sort-Object', 'Select-Object', 'Measure-Object', 'Set-StrictMode')
    $script:CommonMembers = @('ToString', 'Trim', 'TrimStart', 'TrimEnd', 'ToUpperInvariant', 'ToLowerInvariant', 'Equals', 'StartsWith', 'EndsWith',
        'Contains', 'ContainsKey', 'IndexOf', 'IndexOfAny', 'Substring', 'Replace', 'Split', 'Join', 'Format', 'IsNullOrEmpty', 'IsNullOrWhiteSpace',
        'IsMatch', 'Match', 'Add', 'ToArray', 'GetType', 'Round', 'TryParse', 'Combine', 'HasFlag')
    $script:HealthCommands = @('Test-SwAdmin', 'Get-Date', 'Get-CimInstance', 'Start-Job', 'Wait-Job', 'Receive-Job', 'Stop-Job', 'Remove-Job',
        'Repair-WindowsImage', 'New-Object', 'Add-Type')
    $script:HealthMembers = @('OpenBaseKey', 'OpenSubKey', 'GetValueNames', 'GetValue', 'GetValueKind', 'GetSubKeyNames', 'Dispose', 'Close', 'Exists',
        'GetFiles', 'GetFolderPath', 'GetPathRoot', 'GetFileName', 'FromFileTimeUtc', 'ToLocalTime', 'TryParseExact', 'ToInt64', 'ToInt32', 'StartNew',
        'Stop', 'CreateUpdateSearcher', 'Search')
    $script:OptimizeCommands = @('Enable-SwDebugMode', 'Set-SwDryRunMode', 'Test-SwDryRunMode', 'Test-SwAdmin', 'Format-SwByteSize', 'Get-SwColor',
        'Get-SwIcon', 'Write-SwInfo', 'Write-SwSuccess', 'Write-SwWarning', 'Write-SwError', 'Write-SwDryRun', 'Write-SwOperation', 'Start-SwSection',
        'Stop-SwSection', 'Set-SwSectionActivity', 'Start-SwSpinner', 'Stop-SwSpinner', 'Test-SwInteractiveOutput', 'Test-SwOutputRedirected',
        'Show-SwResultFrame', 'Get-SwHealth', 'Get-SwHealthNow', 'Get-SwSystemDrive', 'Get-SwPowerState', 'Get-SwVolumeHealth', 'Get-SwImageHealth',
        'Write-Host', 'Read-Host', 'Clear-Host', 'Optimize-Volume', 'Repair-WindowsImage', 'Start-Process')
    $script:OptimizeMembers = @('GetFullPath', 'GetResolvedProviderPathFromPSPath', 'GetTempFileName', 'ReadAllBytes', 'GetAttributes', 'Delete',
        'GetDirectoryName', 'GetString', 'ReadKey', 'WriteLine')

    # Where a restricted command may appear: In = the functions; Job = the function whose job script block holds it; Exact = the
    # parameters it is called with (all and only these); Allowed = the parameters it may be called with; Text = a literal that
    # must be in the call.
    $script:HealthCommandRules = @{
        'get-date' = @{ In = @('Get-SwHealthNow') }
        'get-ciminstance' = @{ In = @('Invoke-SwCimQuery'); Allowed = @('ClassName', 'Namespace', 'Filter', 'OperationTimeoutSec', 'ErrorAction') }
        'start-job' = @{ In = @('Invoke-SwBoundedJob') }
        'wait-job' = @{ In = @('Invoke-SwBoundedJob') }
        'receive-job' = @{ In = @('Invoke-SwBoundedJob') }
        'stop-job' = @{ In = @('Invoke-SwBoundedJob') }
        'remove-job' = @{ In = @('Invoke-SwBoundedJob') }
        'repair-windowsimage' = @{ Job = 'Get-SwImageHealth'; Exact = @('Online', 'CheckHealth') }
        'new-object' = @{ Job = 'Get-SwPendingUpdates'; Exact = @('ComObject'); Text = 'Microsoft.Update.Session' }
        'add-type' = @{ In = @('Get-SwSystemPowerStatus'); Exact = @('AssemblyName'); Text = 'System.Windows.Forms' }
    }
    $script:OptimizeCommandRules = @{
        'read-host' = @{ In = @('Read-SwOptimizeAnswer') }
        'optimize-volume' = @{ In = @('Invoke-SwVolumeOptimize'); Allowed = @('DriveLetter', 'ErrorAction') }
        'repair-windowsimage' = @{ In = @('Invoke-SwImageRepair'); Exact = @('Online', 'RestoreHealth', 'NoRestart', 'ErrorAction') }
        'start-process' = @{ In = @('Invoke-SwSystemFileCheck'); Exact = @('FilePath', 'ArgumentList', 'Wait', 'PassThru', 'NoNewWindow', 'RedirectStandardOutput', 'ErrorAction') }
    }
    $script:HealthMemberRules = @{
        'openbasekey' = @{ In = @('Read-SwRegistryKey') }
        'opensubkey' = @{ In = @('Read-SwRegistryKey'); Args = 1 }
        'getvaluenames' = @{ In = @('Read-SwRegistryKey') }
        'getvalue' = @{ In = @('Read-SwRegistryKey') }
        'getvaluekind' = @{ In = @('Read-SwRegistryKey') }
        'getsubkeynames' = @{ In = @('Read-SwRegistryKey') }
        'dispose' = @{ In = @('Read-SwRegistryKey') }
        'close' = @{ In = @('Read-SwRegistryKey') }
        'exists' = @{ In = @('Get-SwFolderFiles', 'Get-SwKnownFolder', 'Get-SwSystemDrive') }
        'getfiles' = @{ In = @('Get-SwFolderFiles', 'Get-SwKnownFolder', 'Get-SwSystemDrive') }
        'getfolderpath' = @{ In = @('Get-SwFolderFiles', 'Get-SwKnownFolder', 'Get-SwSystemDrive') }
        'getpathroot' = @{ In = @('Get-SwFolderFiles', 'Get-SwKnownFolder', 'Get-SwSystemDrive') }
        'getfilename' = @{ In = @('Get-SwFolderFiles', 'Get-SwKnownFolder', 'Get-SwSystemDrive') }
        'createupdatesearcher' = @{ Job = 'Get-SwPendingUpdates' }
        'search' = @{ Job = 'Get-SwPendingUpdates' }
    }
    $script:OptimizeMemberRules = @{
        'getfullpath' = @{ In = @('Get-SwOptimizePathCollision') }
        'getresolvedproviderpathfrompspath' = @{ In = @('Get-SwOptimizePathCollision') }
        'gettempfilename' = @{ In = @('Invoke-SwSystemFileCheck', 'Get-SwSfcPath') }
        'readallbytes' = @{ In = @('Invoke-SwSystemFileCheck', 'Get-SwSfcPath') }
        'getattributes' = @{ In = @('Invoke-SwSystemFileCheck', 'Get-SwSfcPath') }
        'delete' = @{ In = @('Invoke-SwSystemFileCheck', 'Get-SwSfcPath') }
        'getdirectoryname' = @{ In = @('Invoke-SwSystemFileCheck', 'Get-SwSfcPath') }
        'getstring' = @{ In = @('ConvertFrom-SwSfcBytes') }
        'readkey' = @{ In = @('Clear-SwOptimizeInputBuffer') }
        'writeline' = @{ In = @(''); Receiver = 'Console\]::Error' }
    }

    # True when the node lies in a script block that is an argument of Invoke-SwBoundedJob in the given function.
    function script:Test-InJobBlock($Node, [string]$FunctionName) {
        $parent = $Node.Parent
        while ($null -ne $parent) {
            if ($parent -is [System.Management.Automation.Language.ScriptBlockExpressionAst] -and $parent.Parent -is [System.Management.Automation.Language.CommandAst]) {
                if ($parent.Parent.GetCommandName() -ieq 'Invoke-SwBoundedJob') { return ((Get-EnclosingFunction $parent) -ceq $FunctionName) }
            }
            $parent = $parent.Parent
        }
        $false
    }
    function script:Test-Place($Node, [hashtable]$Rule) {
        if ($Rule.ContainsKey('In')) { return (@($Rule.In) -contains (Get-EnclosingFunction $Node)) }
        if ($Rule.ContainsKey('Job')) { return (Test-InJobBlock $Node $Rule.Job) }
        $true
    }

    # The list of violations of the positive lists (S-1), the dynamic calls (S-12) and the other rules of the syntax tree tests.
    # Each violation is one line of text with the line number.
    function script:Get-AstViolations([string]$Path, [ValidateSet('health', 'optimize')][string]$Kind) {
        $ast = Get-FileAst $Path
        $violations = [System.Collections.Generic.List[string]]::new()
        if ($Kind -eq 'health') { $commands = $script:CommonCommands + $script:HealthCommands; $members = $script:CommonMembers + $script:HealthMembers; $commandRules = $script:HealthCommandRules; $memberRules = $script:HealthMemberRules }
        else { $commands = $script:CommonCommands + $script:OptimizeCommands; $members = $script:CommonMembers + $script:OptimizeMembers; $commandRules = $script:OptimizeCommandRules; $memberRules = $script:OptimizeMemberRules }
        $defined = @(Get-FunctionNames $ast)
        $forbiddenParameters = @('ComputerName', 'CimSession', 'Credential', 'Verb')
        foreach ($command in (Get-Commands $ast)) {
            $line = $command.Extent.StartLineNumber
            $name = $command.GetCommandName()
            $where = Get-EnclosingFunction $command
            if ($null -eq $name) {
                $isDot = ($command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot)
                if ($isDot -and $where -eq '') { continue }
                $violations.Add("line ${line}: a call with a name that is not a literal: " + $command.Extent.Text)
                continue
            }
            if ($command.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -and $where -ne '') {
                $violations.Add("line ${line}: dot-sourcing outside the head of the file: " + $command.Extent.Text)
            }
            $parameters = @(Get-CommandParameters $command)
            foreach ($parameter in $parameters) {
                if (@($forbiddenParameters | Where-Object { $_ -ieq $parameter }).Count -gt 0) { $violations.Add("line ${line}: the parameter -$parameter is forbidden") }
            }
            if ($name -ieq 'ForEach-Object' -and @($parameters | Where-Object { $_ -ieq 'MemberName' }).Count -gt 0) { $violations.Add("line ${line}: ForEach-Object -MemberName") }
            $listed = (@($commands | Where-Object { $_ -ieq $name }).Count -gt 0) -or (@($defined | Where-Object { $_ -ieq $name }).Count -gt 0)
            if (-not $listed) { $violations.Add("line ${line}: the command $name is not on the list"); continue }
            $key = $name.ToLowerInvariant()
            if ($commandRules.ContainsKey($key)) {
                $rule = $commandRules[$key]
                if (-not (Test-Place $command $rule)) { $violations.Add("line ${line}: $name in the wrong place (in '$where')") }
                if ($rule.ContainsKey('Exact')) {
                    $have = @($parameters | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object)
                    $want = @($rule.Exact | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object)
                    if (($have -join ',') -ne ($want -join ',')) { $violations.Add("line ${line}: $name with the parameters (" + ($parameters -join ' ') + ') instead of (' + ($rule.Exact -join ' ') + ')') }
                }
                if ($rule.ContainsKey('Allowed')) {
                    foreach ($parameter in $parameters) {
                        if (@($rule.Allowed | Where-Object { $_ -ieq $parameter }).Count -eq 0) { $violations.Add("line ${line}: $name with the parameter -$parameter") }
                    }
                }
                if ($rule.ContainsKey('Text') -and -not $command.Extent.Text.Contains($rule.Text)) { $violations.Add("line ${line}: $name without the literal " + $rule.Text) }
            }
            if ($name -ieq 'Invoke-SwBoundedJob') {
                $elements = @($command.CommandElements)
                $found = $false
                for ($i = 0; $i -lt $elements.Count; $i++) {
                    if ($elements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $elements[$i].ParameterName -ieq 'ScriptBlock') {
                        $found = $true
                        if ($i + 1 -ge $elements.Count -or -not ($elements[$i + 1] -is [System.Management.Automation.Language.ScriptBlockExpressionAst])) { $violations.Add("line ${line}: Invoke-SwBoundedJob without a literal script block") }
                    }
                }
                if (-not $found) { $violations.Add("line ${line}: Invoke-SwBoundedJob without -ScriptBlock") }
            }
        }
        foreach ($member in (Get-Members $ast)) {
            $line = $member.Extent.StartLineNumber
            $where = Get-EnclosingFunction $member
            if (-not ($member.Member -is [System.Management.Automation.Language.StringConstantExpressionAst])) { $violations.Add("line ${line}: a method with a name that is not a literal: " + $member.Extent.Text); continue }
            $name = [string]$member.Member.Value
            if (@($members | Where-Object { $_ -ieq $name }).Count -eq 0) { $violations.Add("line ${line}: the method $name is not on the list"); continue }
            $key = $name.ToLowerInvariant()
            if ($memberRules.ContainsKey($key)) {
                $rule = $memberRules[$key]
                if (-not (Test-Place $member $rule)) { $violations.Add("line ${line}: the method $name in the wrong place (in '$where')") }
                if ($rule.ContainsKey('Args') -and @($member.Arguments).Count -ne $rule.Args) { $violations.Add("line ${line}: the method $name with " + @($member.Arguments).Count + ' arguments') }
                if ($rule.ContainsKey('Receiver') -and -not [regex]::IsMatch($member.Expression.Extent.Text, $rule.Receiver)) { $violations.Add("line ${line}: the method $name on " + $member.Expression.Extent.Text) }
            }
        }
        $assignments = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))
        foreach ($assignment in $assignments) {
            $left = $assignment.Left
            if ($left -is [System.Management.Automation.Language.MemberExpressionAst] -and $left.Member -is [System.Management.Automation.Language.StringConstantExpressionAst] -and [string]$left.Member.Value -ieq 'Online') {
                if ($assignment.Right.Extent.Text.Trim() -cne '$false') { $violations.Add("line $($assignment.Extent.StartLineNumber): Online is set to something else than the literal `$false") }
            }
        }
        $violations.ToArray()
    }

    # Catch clauses that would treat a PipelineStoppedException as an error: a catch-all clause in a try statement that has no clause
    # for the stop, and whose own body does not name the stop.
    function script:Get-CatchViolations([string]$Path) {
        $ast = Get-FileAst $Path
        $violations = [System.Collections.Generic.List[string]]::new()
        $tries = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] }, $true))
        foreach ($try in $tries) {
            $clauses = @($try.CatchClauses)
            if ($clauses.Count -eq 0) { continue }
            $named = @($clauses | Where-Object { @($_.CatchTypes | Where-Object { $_.TypeName.Name -match 'PipelineStoppedException' }).Count -gt 0 })
            foreach ($clause in $clauses) {
                $catchAll = (@($clause.CatchTypes).Count -eq 0)
                if (-not $catchAll) { continue }
                if ($named.Count -gt 0) { continue }
                if ($clause.Body.Extent.Text.Contains('PipelineStoppedException')) { continue }
                $violations.Add("line $($clause.Extent.StartLineNumber): a catch clause that does not let a PipelineStoppedException pass")
            }
        }
        $violations.ToArray()
    }

    # A copy of a file with extra text after it (a mutant that must break the rules); the copy is only parsed, never run.
    function script:New-Mutant([string]$Source, [string]$Extra) {
        $dir = New-Work
        $path = P $dir 'mutant.ps1'
        $text = [System.IO.File]::ReadAllText($Source) + "`r`n" + $Extra + "`r`n"
        [System.IO.File]::WriteAllText($path, $text, $script:Utf8)
        $path
    }
    # The text of all string constants of a file (comments are not included).
    function script:Get-StringConstants($Ast) {
        @($Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true) |
            ForEach-Object { [string]$_.Value })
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
    $script:OptimizeAst = Get-FileAst $script:OptimizeScript
    foreach ($module in 'base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1', 'health.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:OptimizeScript

    function script:Initialize-Case {
        $script:SavedState = Save-State
        $script:SavedEnv = Save-Env $script:EnvNames
        $script:Work = New-Work
        Set-Env 'SWEEPR_NO_OPLOG' '1'
        Set-Env 'SWEEPR_DRY_RUN' $null
    }
    function script:Stop-Case {
        Clear-TestLinks
        Restore-Env $script:SavedEnv
        Restore-State $script:SavedState
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Parameter block (OP-1)
# ============================================================================

Describe 'bin\optimize.ps1 parameter block' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:Block = $script:OptimizeAst.ParamBlock
    }

    It 'OP-1 declares a param block' {
        $script:Block | Should -Not -BeNullOrEmpty
    }

    It 'OP-1 declares exactly the three options as [switch] parameters' {
        $names = @($script:Block.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        @($names | Sort-Object) | Should -Be @('DebugMode', 'DryRun', 'ShowHelp')
        foreach ($parameter in $script:Block.Parameters) {
            $parameter.StaticType.FullName | Should -Be 'System.Management.Automation.SwitchParameter' -Because $parameter.Name.VariablePath.UserPath
        }
    }

    It 'OP-1 gives each option its alias: <Parameter> as <Alias>' -ForEach @(
        @{ Parameter = 'DryRun'; Alias = 'dry-run' }
        @{ Parameter = 'DebugMode'; Alias = 'd' }
        @{ Parameter = 'ShowHelp'; Alias = 'h' }
    ) {
        $parameter = @($script:Block.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $Parameter })[0]
        $aliases = @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Alias' } | ForEach-Object { $_.PositionalArguments | ForEach-Object { $_.Value } })
        $aliases | Should -Be @($Alias)
    }

    It 'OP-1 gives no option a fixed position' {
        foreach ($parameter in $script:Block.Parameters) {
            foreach ($attribute in @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Parameter' })) {
                @($attribute.NamedArguments | Where-Object { $_.ArgumentName -eq 'Position' }).Count | Should -Be 0 -Because $parameter.Name.VariablePath.UserPath
            }
        }
    }

    It 'OP-1 turns positional binding off for the script, so that a word is not taken as an option' {
        $binding = @($script:Block.Attributes | Where-Object { $_.TypeName.Name -eq 'CmdletBinding' })
        $binding.Count | Should -Be 1
        $named = @($binding[0].NamedArguments | Where-Object { $_.ArgumentName -eq 'PositionalBinding' })
        $named.Count | Should -Be 1
        $named[0].Argument.Extent.Text | Should -BeExactly '$false'
    }

    It 'OP-1 reads no word: no parameter takes the remaining arguments' {
        foreach ($parameter in $script:Block.Parameters) {
            foreach ($attribute in @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Parameter' })) {
                @($attribute.NamedArguments | Where-Object { $_.ArgumentName -eq 'ValueFromRemainingArguments' }).Count | Should -Be 0
            }
        }
    }

    It 'OP-1 the command itself knows the three options and their aliases' {
        $command = Get-Command -Name $script:OptimizeScript -ErrorAction Stop
        $common = @('Verbose', 'Debug', 'ErrorAction', 'WarningAction', 'InformationAction', 'ErrorVariable', 'WarningVariable', 'InformationVariable', 'OutVariable', 'OutBuffer', 'PipelineVariable', 'ProgressAction')
        $names = @($command.Parameters.Keys | Where-Object { $common -notcontains $_ } | Sort-Object)
        $names | Should -Be @('DebugMode', 'DryRun', 'ShowHelp')
        @($command.Parameters['DryRun'].Aliases) | Should -Contain 'dry-run'
        @($command.Parameters['DebugMode'].Aliases) | Should -Contain 'd'
        @($command.Parameters['ShowHelp'].Aliases) | Should -Contain 'h'
    }
}

# ============================================================================
# Loading by dot-sourcing (OP-1)
# ============================================================================

Describe 'bin\optimize.ps1 loaded by dot-sourcing' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'OP-1 defines the function <Name> of optimize.ps1' -ForEach $script:ScriptFunctions {
        Assert-Defined @($Name)
    }

    It 'OP-1 has loaded the modules: it defines <Name>' -ForEach $script:ModuleFunctions {
        Assert-Defined @($Name)
    }

    It 'OP-1 has the parameter <Parameter> of <Function> with the type <Type>' -ForEach $script:Signatures {
        $line = Get-ParamLine $Function $Parameter
        $line | Should -Not -BeNullOrEmpty -Because "$Function must have the parameter $Parameter"
        $line.StartsWith($Parameter + '|' + $Type + '|', [System.StringComparison]::Ordinal) | Should -BeTrue -Because $line
        if ($Default.Length -gt 0) { $line.EndsWith('|default=' + $Default, [System.StringComparison]::Ordinal) | Should -BeTrue -Because $line }
    }

    It 'OP-1 Start-SwOptimizeRun needs -IsDryRun (the parameter is mandatory)' {
        (Get-ParamLine 'Start-SwOptimizeRun' 'IsDryRun') | Should -Match '\|mandatory=True\|'
    }

    It 'OP-17 Get-SwOptimizeDecision has the parameter <Parameter>' -ForEach $script:DecisionParameters {
        (Get-ParamLine 'Get-SwOptimizeDecision' $Parameter) | Should -Not -BeNullOrEmpty
    }

    It 'OP-1 the functions Show-SwOptimizeHelp, Get-SwPlatformInfo, Invoke-SwImageRepair, Invoke-SwSystemFileCheck and Clear-SwOptimizeInputBuffer take no parameter' -ForEach @(
        @{ Name = 'Show-SwOptimizeHelp' }
        @{ Name = 'Get-SwPlatformInfo' }
        @{ Name = 'Invoke-SwImageRepair' }
        @{ Name = 'Invoke-SwSystemFileCheck' }
        @{ Name = 'Clear-SwOptimizeInputBuffer' }
    ) {
        @(Get-ParamSignature $Name).Count | Should -Be 0
    }

    It 'OP-1 leaves the old name <Name> undefined (no forwarding function, no alias)' -ForEach $script:OldNames {
        Get-Command -Name $Name -CommandType Function, Alias, Filter, Cmdlet -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'OP-1 leaves the old script variable <Name> undefined' -ForEach $script:OldVariables {
        Get-Variable -Name $Name -Scope Script -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
}

Describe 'loading the script in a child process' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:SavedEnvChild = Save-Env $script:EnvNames
    }
    AfterEach { Restore-Env $script:SavedEnvChild }

    It 'OP-1 dot-sourcing optimize.ps1 writes nothing, leaves $LASTEXITCODE, creates no file and no data folder, and defines the command and the health data' {
        $data = P $TestDrive 'nodata-load'
        $script = '$global:LASTEXITCODE = 42' + "`n" + '. ' + (ConvertTo-TestLiteral $script:OptimizeScript) + "`n" +
        "'RESULT=' + [string]`$LASTEXITCODE + ';' + [string][bool](Get-Command -Name Invoke-SwOptimizeMain -CommandType Function -ErrorAction SilentlyContinue) + ';' + [string][bool](Get-Command -Name Get-SwHealth -CommandType Function -ErrorAction SilentlyContinue)"
        $result = Invoke-ChildPowerShell -Script $script -Environment @{ SWEEPR_DATA_DIR = $data }
        $result.Err | Should -BeExactly '' -Because $result.Err
        @($result.Out -split "`r?`n" | Where-Object { $_.Length -gt 0 }) | Should -Be @('RESULT=42;True;True')
        $result.ExitCode | Should -Be 0
        [System.IO.Directory]::Exists($data) | Should -BeFalse
        @(Get-Names (P $TestDrive 'childtemp')).Count | Should -Be 0
    }

    It 'OP-1 dot-sourcing optimize.ps1 starts no run: no question, no action, the command is not started' {
        $script = '. ' + (ConvertTo-TestLiteral $script:OptimizeScript) + "`n" + "'DONE'"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Err | Should -BeExactly '' -Because $result.Err
        @($result.Out -split "`r?`n" | Where-Object { $_.Length -gt 0 }) | Should -Be @('DONE')
    }

    It 'OP-1 dot-sourcing from an installation without the modules throws, writes no message of its own and does not exit' {
        $install = New-FakeInstall -NoLib
        $script = 'try { . ' + (ConvertTo-TestLiteral (P $install 'bin' 'optimize.ps1')) + "; 'LOADED' } catch { 'THREW' }" + "`n" + "'AFTER'"
        $result = Invoke-ChildPowerShell -Script $script
        @($result.Out -split "`r?`n" | Where-Object { $_.Length -gt 0 }) | Should -Be @('THREW', 'AFTER')
        $result.ExitCode | Should -Be 0
    }

    It 'OP-1 a fake installation shows the help as a file from another working folder and ends with 0, with no data folder made' {
        $install = New-FakeInstall
        $decoy = New-Dir (P $TestDrive 'decoy-optimize')
        $null = New-Text (P $decoy 'lib' 'core' 'base.ps1') 'throw ''the decoy was loaded'''
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $install 'bin' 'optimize.ps1') + '" -ShowHelp'
        $result = Invoke-ChildProcess -FileName $script:Pwsh -Arguments $arguments -WorkingDirectory $decoy -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-help'); SWEEPR_NO_OPLOG = '1' }
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 0 -Because $report
        $result.Out | Should -Match 'sw optimize' -Because $report
        $result.Out | Should -Not -Match 'the decoy was loaded' -Because $report
        $result.Err | Should -BeExactly '' -Because $report
        [System.IO.Directory]::Exists((P $TestDrive 'nodata-help')) | Should -BeFalse
    }

    It 'OP-1 the options -h and -ShowHelp show the help: <Arguments>' -ForEach @(
        @{ Arguments = '-h' }
        @{ Arguments = '-ShowHelp' }
    ) {
        $install = New-FakeInstall
        $result = Invoke-OptimizeScript -Install $install -Arguments $Arguments
        $result.ExitCode | Should -Be 0 -Because $result.Err
        $result.Out | Should -Match '--dry-run'
    }

    It 'OP-1 a word is not taken as an option: the script stops with an error and runs nothing' {
        $install = New-FakeInstall
        $result = Invoke-OptimizeScript -Install $install -Arguments 'extra'
        $result.ExitCode | Should -Not -Be 0
        $result.Err.Length | Should -BeGreaterThan 0
        $result.Out | Should -Not -Match 'Optimization complete'
    }

    It 'OP-1 a module that cannot be loaded ends the script with exit 1, one line Sweepr cannot start on standard error and an empty standard output' {
        $install = New-FakeInstall -NoLib
        $result = Invoke-OptimizeScript -Install $install -Arguments '-DryRun'
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 1 -Because $report
        $result.Out.Trim() | Should -BeExactly '' -Because $report
        @($result.Err -split "`r?`n" | Where-Object { $_.Length -gt 0 }).Count | Should -Be 1 -Because $report
        $result.Err | Should -Match '^Sweepr cannot start: ' -Because $report
        (Test-ControlChar $result.Err) | Should -BeFalse
    }

    It 'OP-1 the message about a module that cannot be loaded has its control characters replaced by spaces' {
        $install = New-FakeInstall
        $broken = P $install 'lib' 'core' 'health.ps1'
        $null = New-Text $broken ('throw ("first" + [char]27 + "[31m" + [char]9 + "second" + [char]13 + "third")')
        $result = Invoke-OptimizeScript -Install $install -Arguments '-DryRun'
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 1 -Because $report
        $result.Err | Should -Match 'Sweepr cannot start: ' -Because $report
        $result.Err | Should -Match 'first' -Because $report
        $result.Err.Contains([string][char]27) | Should -BeFalse -Because $report
        $result.Err.Contains([string][char]9) | Should -BeFalse -Because $report
        @($result.Err -split "`r?`n" | Where-Object { $_.Length -gt 0 }).Count | Should -Be 1 -Because $report
    }

    It 'OP-1 [W] shows the help under Windows PowerShell 5.1 as a file, with exit 0' {
        Assert-Windows
        $powershell = (Get-Command -Name powershell.exe -ErrorAction Stop).Source
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script:OptimizeScript + '" -ShowHelp'
        $result = Invoke-ChildProcess -FileName $powershell -Arguments $arguments -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-51'); SWEEPR_NO_OPLOG = '1' }
        $result.ExitCode | Should -Be 0 -Because $result.Err
        $result.Out | Should -Match 'sw optimize'
    }

    It 'OP-1 [W] shows the help under PowerShell 7 as a file, with exit 0' {
        Assert-Windows
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script:OptimizeScript + '" -ShowHelp'
        $result = Invoke-ChildProcess -FileName $script:Pwsh -Arguments $arguments -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-7'); SWEEPR_NO_OPLOG = '1' }
        $result.ExitCode | Should -Be 0 -Because $result.Err
    }
}

# ============================================================================
# Get-SwOptimizePathCollision (OP-1)
# ============================================================================

Describe 'Get-SwOptimizePathCollision' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Install = New-Dir (P $script:Work 'Tools [USB]' 'sweepr')
        $script:Decoy = New-Dir (P $script:Work 'Tools U' 'sweepr')
    }
    AfterEach { Stop-Case }

    It 'OP-1 gives a message that names the folder when a pattern folder lies beside it (Desktop)' {
        $message = Get-SwOptimizePathCollision -Path $script:Install -Edition 'Desktop'
        $message | Should -Not -BeNullOrEmpty
        $message | Should -BeOfType [string]
        $message.Contains($script:Install) | Should -BeTrue
    }

    It 'OP-1 gives $null without the lookalike folder (Desktop)' {
        Remove-Item -LiteralPath (P $script:Work 'Tools U') -Recurse -Force
        Get-SwOptimizePathCollision -Path $script:Install -Edition 'Desktop' | Should -BeNullOrEmpty
    }

    It 'OP-1 gives $null for the edition Core, also with the lookalike folder' {
        Get-SwOptimizePathCollision -Path $script:Install -Edition 'Core' | Should -BeNullOrEmpty
    }

    It 'OP-1 gives $null for a folder without a pattern character' {
        $plain = New-Dir (P $script:Work 'Plain' 'sweepr')
        Get-SwOptimizePathCollision -Path $plain -Edition 'Desktop' | Should -BeNullOrEmpty
    }

    It 'OP-1 never throws, also for an empty or odd path' -ForEach @(
        @{ Value = '' }
        @{ Value = '   ' }
        @{ Value = 'C:\Tools [USB]\sweepr' }
        @{ Value = '[' }
    ) {
        { $null = Get-SwOptimizePathCollision -Path $Value -Edition 'Desktop' } | Should -Not -Throw
    }

    It 'OP-1 replaces control characters of the path in the message by spaces' {
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'Windows does not allow control characters in a folder name'; return }
        $tabbed = New-Dir (P $script:Work ('Tools [US' + [char]9 + [char]10 + 'B]') 'sweepr')
        $null = New-Dir (P $script:Work 'Tools S' 'sweepr')
        $message = Get-SwOptimizePathCollision -Path $tabbed -Edition 'Desktop'
        $message | Should -Not -BeNullOrEmpty
        (Test-ControlChar $message) | Should -BeFalse
    }

    It 'OP-1 checks the installation folder once, before the script loads its first module' {
        $calls = @(Get-CommandsNamed $script:OptimizeAst @('Get-SwOptimizePathCollision') | Where-Object { (Get-EnclosingFunction $_) -eq '' })
        $calls.Count | Should -Be 1
        $dots = @(Get-Commands $script:OptimizeAst | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -and (Get-EnclosingFunction $_) -eq '' })
        $dots.Count | Should -BeGreaterThan 0
        $first = ($dots | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1)
        $calls[0].Extent.StartOffset | Should -BeLessThan $first.Extent.StartOffset
    }

    It 'OP-1 [W] stops Windows PowerShell 5.1 with exit 1 and an empty standard output when a pattern folder lies beside the installation' {
        Assert-Windows
        $install = New-Dir (P $TestDrive 'Tools [USB]' 'sweepr')
        $lookalike = New-Dir (P $TestDrive 'Tools U' 'sweepr')
        foreach ($name in 'bin', 'lib') { Copy-Item -LiteralPath (P $script:RepoRoot $name) -Destination (P $install $name) -Recurse }
        $null = Copy-Item -LiteralPath (P $script:RepoRoot 'lib') -Destination (P $lookalike 'lib') -Recurse
        $powershell = (Get-Command -Name powershell.exe -ErrorAction Stop).Source
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $install 'bin' 'optimize.ps1') + '" -ShowHelp'
        $result = Invoke-ChildProcess -FileName $powershell -Arguments $arguments
        $report = 'exit ' + $result.ExitCode + '; stdout: [' + $result.Out + ']; stderr: [' + $result.Err + ']'
        $result.ExitCode | Should -Be 1 -Because $report
        $result.Out.Trim() | Should -BeExactly '' -Because $report
        $result.Err | Should -Match 'Sweepr cannot start: ' -Because $report
    }
}

# ============================================================================
# ConvertTo-SwOptimizeText (OP-13)
# ============================================================================

Describe 'ConvertTo-SwOptimizeText' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-13 replaces a tab by one space' {
        ConvertTo-SwOptimizeText -Text "a`tb" | Should -BeExactly 'a b'
    }

    It 'OP-13 replaces line feed and carriage return by a space each, so the length stays' {
        ConvertTo-SwOptimizeText -Text "a`r`nb" | Should -BeExactly 'a  b'
    }

    It 'OP-13 replaces every character of the range <Label>, one space each' -ForEach $script:CleanedRanges {
        foreach ($code in $From..$To) {
            $result = ConvertTo-SwOptimizeText -Text ('x' + [char]$code + 'y')
            $result | Should -BeExactly 'x y' -Because ('U+{0:X4}' -f $code)
        }
    }

    It 'OP-13 replaces the escape character of a color sequence, so that no U+001B reaches the console' {
        $result = ConvertTo-SwOptimizeText -Text ('Up' + [char]27 + '[31mdater')
        $result.IndexOf([char]27) | Should -Be -1
        $result | Should -BeExactly 'Up [31mdater'
    }

    It 'OP-13 gives the same text with a space for a disk name with a carriage return: Disk and OK' {
        ConvertTo-SwOptimizeText -Text ('Disk' + [char]13 + 'OK') | Should -BeExactly 'Disk OK'
    }

    It 'OP-13 replaces the right-to-left override U+202E' {
        $result = ConvertTo-SwOptimizeText -Text ('Disk' + [char]0x202E + 'Name')
        $result | Should -BeExactly 'Disk Name'
    }

    It 'OP-13 leaves ordinary text, spaces, brackets and non-ASCII letters as they are, also the characters next to the cleaned ranges' {
        $text = 'Example ' + (S @(0xDC, 0x62, 0x75, 0x6E, 0x67)) + ' ' + (S @(0x6D4B, 0x8BD5)) + ' [x] (y) ' + (S @(0xA0, 0xA1, 0x2029, 0x202F, 0x2065, 0x206A))
        ConvertTo-SwOptimizeText -Text $text | Should -BeExactly $text
    }

    It 'OP-13 gives an empty string for $null and for an empty string' {
        ConvertTo-SwOptimizeText -Text $null | Should -BeExactly ''
        ConvertTo-SwOptimizeText -Text '' | Should -BeExactly ''
    }

    It 'OP-13 gives one string and never throws' {
        $all = @(ConvertTo-SwOptimizeText -Text "a`tb")
        $all.Count | Should -Be 1
        $all[0] | Should -BeOfType [string]
    }
}

# ============================================================================
# Head of the script (OP-1)
# ============================================================================

Describe 'the head of bin\optimize.ps1' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:Text = $script:OptimizeAst.Extent.Text
    }

    It 'OP-1 sets strict mode Latest and the error action Stop for a normal run, outside the functions' {
        $strict = @(Get-CommandsNamed $script:OptimizeAst @('Set-StrictMode') | Where-Object { (Get-EnclosingFunction $_) -eq '' })
        $strict.Count | Should -BeGreaterThan 0
        $strict[0].Extent.Text | Should -Match 'Latest'
        $assigns = @($script:OptimizeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$ErrorActionPreference' }, $true) | Where-Object { (Get-EnclosingFunction $_) -eq '' })
        $assigns.Count | Should -BeGreaterThan 0
        $assigns[0].Right.Extent.Text | Should -Match "'Stop'"
    }

    It 'OP-1 tells a dot-sourced load from a normal run by the invocation name' {
        $script:Text | Should -Match 'InvocationName'
    }

    It 'OP-1 loads the five modules from its own folder: base, log, ui, file_ops and health' {
        $strings = @(Get-StringConstants $script:OptimizeAst)
        foreach ($name in 'base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1', 'health.ps1') { $strings | Should -Contain $name }
        $script:Text | Should -Match 'Combine\s*\('
    }

    It 'OP-1 loads no other module: no common, no tui_binaries' {
        $strings = @(Get-StringConstants $script:OptimizeAst)
        foreach ($name in 'common.ps1', 'tui_binaries.ps1') { $strings | Should -Not -Contain $name }
    }

    It 'OP-1 stops the spinner in a finally block of the head, on every way out' {
        $tries = @($script:OptimizeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true) | Where-Object { (Get-EnclosingFunction $_) -eq '' })
        @($tries | Where-Object { @(Get-CommandsNamed $_.Finally @('Stop-SwSpinner')).Count -gt 0 }).Count | Should -BeGreaterThan 0
    }

    It 'OP-1 ends with exit only for a result other than 0: exit is a statement of the head, never in a function' {
        $exits = @($script:OptimizeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.ExitStatementAst] }, $true))
        $exits.Count | Should -BeGreaterThan 0
        foreach ($exit in $exits) { (Get-EnclosingFunction $exit) | Should -BeExactly '' }
    }

    It 'OP-1 calls Invoke-SwOptimizeMain once, from the head, with the bound parameters' {
        $calls = @(Get-CommandsNamed $script:OptimizeAst @('Invoke-SwOptimizeMain'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly ''
        $names = @(Get-CommandParameters $calls[0] | Sort-Object)
        $names | Should -Be @('DebugMode', 'DryRun', 'ShowHelp')
    }

    It 'OP-1 writes Sweepr cannot start on standard error and nowhere else' {
        $strings = @(Get-StringConstants $script:OptimizeAst)
        @($strings | Where-Object { $_ -like '*Sweepr cannot start*' }).Count | Should -Be 1
        $script:Text | Should -Match 'Console\]::Error'
    }
}
