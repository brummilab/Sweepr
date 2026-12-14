# Sweepr - syntax tree tests for lib\core\health.ps1: the positive list of commands and methods (S-1), no dynamic calls (S-12),
# the registry and the folders only read (S-8), bounded queries (S-9), no removed steps (S-15), and the shape of the file.
#
# The rule numbers in the test names (HE-, S-) number the rules and the safety invariants of the system state behavior; each
# rule and invariant has at least one test. The other test files of the module are SwHealthLoad, SwHealthDisks, SwHealthData,
# SwHealthStartup, SwHealthReport and SwHealthInterrupt.
#
# The checker applies the positive lists to every command and every method call of the file, in functions and in script
# blocks, also in the script blocks of the jobs. A command or method that is not on the list fails the test; an alias does
# not count as listed. The tests also hold the checker to account: a copy of the file with one extra line (a mutant) must be
# found. The copies are only parsed, never run.
#
# Platform notes:
#   - No test needs real Windows; the file is only parsed.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:HealthMutants = @(
        @{ Label = 'Invoke-CimMethod'; Extra = "Invoke-CimMethod -ClassName Win32_Process -MethodName Create" }
        @{ Label = 'Get-CimInstance with -ComputerName'; Extra = "Get-CimInstance -ClassName Win32_Volume -ComputerName example -OperationTimeoutSec 5" }
        @{ Label = 'a second Get-CimInstance outside the seam'; Extra = "Get-CimInstance -ClassName Win32_Volume -OperationTimeoutSec 5" }
        @{ Label = 'Get-WmiObject'; Extra = "Get-WmiObject Win32_Volume" }
        @{ Label = 'Get-HotFix'; Extra = "Get-HotFix" }
        @{ Label = 'Get-PhysicalDisk'; Extra = "Get-PhysicalDisk" }
        @{ Label = 'Get-Partition'; Extra = "Get-Partition" }
        @{ Label = 'Get-Disk'; Extra = "Get-Disk" }
        @{ Label = 'Get-Volume'; Extra = "Get-Volume" }
        @{ Label = 'OpenSubKey with a second argument'; Extra = "`$key.OpenSubKey('x', `$true)" }
        @{ Label = 'SetValue'; Extra = "`$key.SetValue('x', 1)" }
        @{ Label = 'DeleteValue'; Extra = "`$key.DeleteValue('x')" }
        @{ Label = 'CreateSubKey'; Extra = "`$key.CreateSubKey('x')" }
        @{ Label = 'Set-ItemProperty'; Extra = "Set-ItemProperty -Path HKCU:\Software\Example -Name x -Value 1" }
        @{ Label = 'Remove-Item'; Extra = "Remove-Item -LiteralPath C:\Example\file.txt" }
        @{ Label = 'a write of a file'; Extra = "[System.IO.File]::WriteAllText('C:\Example\a.txt', 'x')" }
        @{ Label = 'Online set to $true'; Extra = "`$searcher.Online = `$true" }
        @{ Label = 'Online set from a variable'; Extra = "`$searcher.Online = `$flag" }
        @{ Label = 'a second New-Object'; Extra = "New-Object -ComObject Microsoft.Update.Session" }
        @{ Label = 'New-Object of a type'; Extra = "New-Object System.Text.StringBuilder" }
        @{ Label = 'Start-Job outside the job function'; Extra = "Start-Job -ScriptBlock { 1 }" }
        @{ Label = 'CreateUpdateInstaller'; Extra = "`$session.CreateUpdateInstaller()" }
        @{ Label = 'CreateUpdateDownloader'; Extra = "`$session.CreateUpdateDownloader()" }
        @{ Label = 'a script block made from text'; Extra = "[scriptblock]::Create('1')" }
        @{ Label = 'Invoke-Expression'; Extra = "Invoke-Expression 'Get-Date'" }
        @{ Label = 'a call with a name from a variable'; Extra = "& `$name" }
        @{ Label = 'a call with a script block from a variable'; Extra = "& `$block" }
        @{ Label = 'ForEach-Object -MemberName'; Extra = "1 | ForEach-Object -MemberName ToString" }
        @{ Label = 'Get-Command'; Extra = "Get-Command Get-Date" }
        @{ Label = 'a job with a script block from a variable'; Extra = "Invoke-SwBoundedJob -ScriptBlock `$block -TimeoutSeconds 5" }
        @{ Label = 'Start-Process'; Extra = "Start-Process -FilePath C:\Example\a.exe" }
        @{ Label = 'Restart-Computer'; Extra = "Restart-Computer" }
        @{ Label = 'Invoke-WebRequest'; Extra = "Invoke-WebRequest -Uri https://example.invalid" }
        @{ Label = 'Write-Host'; Extra = "Write-Host 'x'" }
        @{ Label = 'Write-Progress'; Extra = "Write-Progress -Activity x" }
        @{ Label = 'Read-Host'; Extra = "Read-Host 'x'" }
        @{ Label = 'Clear-DnsClientCache'; Extra = "Clear-DnsClientCache" }
        @{ Label = 'netsh'; Extra = "netsh winsock reset" }
        @{ Label = 'Repair-WindowsImage with -RestoreHealth'; Extra = "Repair-WindowsImage -Online -RestoreHealth" }
        @{ Label = 'Start-Sleep'; Extra = "Start-Sleep -Seconds 1" }
        @{ Label = 'Write-SwOperation'; Extra = "Write-SwOperation -Action X -Path Y" }
        @{ Label = 'a method with a name that is a variable'; Extra = "`$object.`$method()" }
        @{ Label = 'a constructor call'; Extra = "[System.IO.DirectoryInfo]::new('C:\Example')" }
    )
    $script:HealthBenign = @(
        @{ Label = 'a Trim call'; Extra = "`$x = 'a '.Trim()" }
        @{ Label = 'Online set to the literal $false'; Extra = "`$searcher.Online = `$false" }
        @{ Label = 'a Where-Object'; Extra = "@(1, 2) | Where-Object { `$_ -gt 1 }" }
    )
    $script:RemovedWords = @('DNS', 'ARP', 'Winsock', 'Search Index', 'Icon Cache', 'Font Cache', 'Store Cache', 'wsreset')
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
    if (-not [System.IO.File]::Exists($script:HealthScript)) { throw ('the file does not exist: ' + $script:HealthScript) }
    $script:Ast = Get-FileAst $script:HealthScript
    $script:Baseline = @(Get-AstViolations $script:HealthScript 'health')
    $script:CatchBase = @(Get-CatchViolations $script:HealthScript).Count
    $script:FunctionNames = @(Get-FunctionNames $script:Ast)
    function script:Get-Function([string]$Name) { @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $Name }, $true))[0] }
    function script:Get-NamedIn($Node, [string[]]$Names) { @(Get-CommandsNamed $Node $Names) }
}

Describe 'lib\core\health.ps1 syntax tree: positive lists (S-1, S-12)' {
    It 'S-1 the file parses without errors' {
        $tokens = $null
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($script:HealthScript, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0
    }

    It 'S-1 every command is on the list of the file, every method is on the list, and each sits where the list allows it' {
        $script:Baseline | Should -BeNullOrEmpty
    }

    It 'S-1 the checker finds the mutant: <Label>' -ForEach $script:HealthMutants {
        $mutant = New-Mutant $script:HealthScript $Extra
        @(Get-AstViolations $mutant 'health').Count | Should -BeGreaterThan $script:Baseline.Count
    }

    It 'S-1 the checker accepts the harmless extra line: <Label>' -ForEach $script:HealthBenign {
        $mutant = New-Mutant $script:HealthScript $Extra
        @(Get-AstViolations $mutant 'health').Count | Should -Be $script:Baseline.Count
    }

    It 'S-1 the file defines the functions of the interface' {
        foreach ($name in 'Invoke-SwCimQuery', 'Read-SwRegistryKey', 'Get-SwFolderFiles', 'Get-SwKnownFolder', 'Invoke-SwBoundedJob', 'Get-SwSystemDrive', 'Get-SwHealthNow',
            'Get-SwSystemPowerStatus', 'Get-SwDiskInfo', 'Get-SwMemoryInfo', 'Get-SwUptimeInfo', 'Get-SwUpdateInfo', 'Get-SwPendingUpdates', 'Get-SwStartupInfo',
            'Get-SwRebootInfo', 'Get-SwHealth', 'Get-SwHealthFindings', 'Get-SwPowerState', 'Get-SwVolumeHealth', 'Get-SwImageHealth', 'Get-SweeprHealth') {
            $script:FunctionNames | Should -Contain $name
        }
    }

    It 'S-12 no call uses a name, a script block or a method name that is not written out' {
        $found = @($script:Baseline | Where-Object { $_ -match 'not a literal|without a literal script block|MemberName|without -ScriptBlock' })
        $found | Should -BeNullOrEmpty
    }

    It 'S-12 the only dot-sourcing is the load of base.ps1 at the top of the file, with the path built by [IO.Path]::Combine' {
        $dots = @(Get-Commands $script:Ast | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot })
        $dots.Count | Should -Be 1
        (Get-EnclosingFunction $dots[0]) | Should -BeExactly ''
        $text = $script:Ast.Extent.Text
        $text | Should -Match 'Combine\s*\('
        $text | Should -Match "base\.ps1"
        $text | Should -Match 'PSScriptRoot'
    }

    It 'S-12 no call operator & and no Invoke-Expression' {
        @(Get-Commands $script:Ast | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand }).Count | Should -Be 0
        @(Get-NamedIn $script:Ast @('Invoke-Expression', 'iex', 'Get-Command')).Count | Should -Be 0
    }

    It 'S-12 Invoke-SwBoundedJob is called with script blocks that are written out, and from the two data functions only' {
        $calls = @(Get-NamedIn $script:Ast @('Invoke-SwBoundedJob'))
        $calls.Count | Should -Be 2
        @($calls | ForEach-Object { Get-EnclosingFunction $_ } | Sort-Object) | Should -Be @('Get-SwImageHealth', 'Get-SwPendingUpdates')
        foreach ($call in $calls) {
            @($call.CommandElements | Where-Object { $_ -is [System.Management.Automation.Language.ScriptBlockExpressionAst] }).Count | Should -Be 1
        }
    }

    It 'S-1 the parameters -ComputerName, -CimSession, -Credential and -Verb are used nowhere' {
        foreach ($command in (Get-Commands $script:Ast)) {
            $names = @(Get-CommandParameters $command)
            foreach ($forbidden in 'ComputerName', 'CimSession', 'Credential', 'Verb') {
                @($names | Where-Object { $_ -ieq $forbidden }).Count | Should -Be 0
            }
        }
    }
}

Describe 'lib\core\health.ps1 syntax tree: read only (S-3, S-8)' {
    It 'S-8 no method that changes the registry, a file or a process is called' {
        $forbidden = @('SetValue', 'DeleteValue', 'DeleteSubKey', 'DeleteSubKeyTree', 'CreateSubKey', 'WriteAllText', 'WriteAllBytes', 'Move', 'Copy', 'Kill', 'Start',
            'Win32Shutdown', 'Defrag', 'CreateUpdateInstaller', 'CreateUpdateDownloader', 'ShellExecute', 'Create', 'Invoke', 'Run', 'InvokeMethod')
        $names = @(Get-Members $script:Ast | ForEach-Object { [string]$_.Member.Value })
        foreach ($name in $forbidden) { @($names | Where-Object { $_ -ceq $name }).Count | Should -Be 0 -Because "the method $name must not be called" }
    }

    It 'S-8 the registry is opened only in Read-SwRegistryKey and only with one argument (read only)' {
        $opens = @(Get-Members $script:Ast | Where-Object { [string]$_.Member.Value -ceq 'OpenSubKey' })
        $opens.Count | Should -BeGreaterThan 0
        foreach ($open in $opens) {
            (Get-EnclosingFunction $open) | Should -BeExactly 'Read-SwRegistryKey'
            @($open.Arguments).Count | Should -Be 1
        }
        @(Get-Members $script:Ast | Where-Object { [string]$_.Member.Value -ceq 'OpenBaseKey' } | ForEach-Object { Get-EnclosingFunction $_ } | Sort-Object -Unique) | Should -Be @('Read-SwRegistryKey')
    }

    It 'S-8 the registry is opened in the 64-bit view, with the view named in the code' {
        $function = Get-Function 'Read-SwRegistryKey'
        $function.Extent.Text | Should -Match 'Registry64'
    }

    It 'HE-1 no command of the file writes to the console, asks, shows progress or writes the log: the writers and the questions are not called' {
        $names = @('Write-Host', 'Write-Output', 'Write-Progress', 'Write-Information', 'Write-Verbose', 'Write-Warning', 'Write-Error', 'Write-Debug', 'Read-Host', 'Clear-Host',
            'Out-Host', 'Out-File', 'Write-SwInfo', 'Write-SwSuccess', 'Write-SwWarning', 'Write-SwError', 'Write-SwDryRun', 'Write-SwDebug', 'Write-SwDiagnosticLine',
            'Write-SwOperation', 'Start-SwSpinner', 'Stop-SwSpinner', 'Start-SwSection', 'Stop-SwSection', 'Show-SwResultFrame')
        @(Get-NamedIn $script:Ast $names).Count | Should -Be 0
    }

    It 'HE-1 the file changes the session only by the three statements of the head: the strict mode, the error preference and the guard variable' {
        $statements = @($script:Ast.EndBlock.Statements)
        foreach ($statement in $statements) {
            ($statement -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
                $statement -is [System.Management.Automation.Language.PipelineAst] -or
                $statement -is [System.Management.Automation.Language.AssignmentStatementAst] -or
                $statement -is [System.Management.Automation.Language.IfStatementAst]) | Should -BeTrue -Because ('the top-level statement ' + $statement.Extent.Text.Split("`n")[0] + ' is not a function, a command, an assignment or a guard')
        }
        $script:Ast.Extent.Text | Should -Match 'SWEEPR_HEALTH_LOADED'
        $script:Ast.Extent.Text | Should -Match "Set-StrictMode\s+-Version\s+Latest"
        $script:Ast.Extent.Text | Should -Match "ErrorActionPreference\s*=\s*'Stop'"
    }

    It 'HE-1 the command Set-StrictMode and the preference are set at the top level, not in a function' {
        foreach ($command in (Get-NamedIn $script:Ast @('Set-StrictMode'))) { (Get-EnclosingFunction $command) | Should -BeExactly '' }
    }
}

Describe 'lib\core\health.ps1 syntax tree: bounded queries (S-9, HE-3, HE-13, HE-14, HE-17)' {
    It 'HE-3 S-9 Get-CimInstance is called once, in Invoke-SwCimQuery, with -ClassName, -Namespace, -OperationTimeoutSec and -ErrorAction, and with -Filter only as an option' {
        $calls = @(Get-NamedIn $script:Ast @('Get-CimInstance'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Invoke-SwCimQuery'
        $parameters = @(Get-CommandParameters $calls[0] | ForEach-Object { $_.ToLowerInvariant() })
        foreach ($required in 'classname', 'namespace', 'operationtimeoutsec', 'erroraction') { $parameters | Should -Contain $required }
        foreach ($name in $parameters) { $name | Should -BeIn @('classname', 'namespace', 'filter', 'operationtimeoutsec', 'erroraction') }
        $calls[0].Extent.Text | Should -Match "ErrorAction\s+Stop"
    }

    It 'HE-3 the module has no other way to ask: no Get-WmiObject, no -Query, no storage cmdlet, no Get-HotFix' {
        @(Get-NamedIn $script:Ast @('Get-WmiObject', 'Get-CimClass', 'Invoke-CimMethod', 'Get-PhysicalDisk', 'Get-Partition', 'Get-Disk', 'Get-Volume', 'Get-HotFix', 'Get-ItemProperty', 'Get-ChildItem')).Count | Should -Be 0
        foreach ($command in (Get-Commands $script:Ast)) { @(Get-CommandParameters $command | Where-Object { $_ -ieq 'Query' }).Count | Should -Be 0 }
    }

    It 'HE-13 S-9 the five job commands are used only in Invoke-SwBoundedJob, Start-Job once, Remove-Job with -Force, and Stop-Job there' {
        $names = @('Start-Job', 'Wait-Job', 'Receive-Job', 'Stop-Job', 'Remove-Job')
        foreach ($command in (Get-NamedIn $script:Ast $names)) { (Get-EnclosingFunction $command) | Should -BeExactly 'Invoke-SwBoundedJob' }
        @(Get-NamedIn $script:Ast @('Start-Job')).Count | Should -Be 1
        @(Get-NamedIn $script:Ast @('Wait-Job')).Count | Should -BeGreaterThan 0
        $remove = @(Get-NamedIn $script:Ast @('Remove-Job'))
        $remove.Count | Should -BeGreaterThan 0
        foreach ($call in $remove) { @(Get-CommandParameters $call | Where-Object { $_ -ieq 'Force' }).Count | Should -Be 1 }
        @(Get-NamedIn $script:Ast @('Stop-Job')).Count | Should -BeGreaterThan 0
    }

    It 'HE-13 the job is removed in a finally block of Invoke-SwBoundedJob' {
        $function = Get-Function 'Invoke-SwBoundedJob'
        $tries = @($function.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true))
        $tries.Count | Should -BeGreaterThan 0
        @($tries | Where-Object { @(Get-CommandsNamed $_.Finally @('Remove-Job')).Count -gt 0 }).Count | Should -BeGreaterThan 0
    }

    It 'HE-14 the update session is made once, with -ComObject Microsoft.Update.Session written out, in the job of Get-SwPendingUpdates, and nowhere else' {
        $calls = @(Get-NamedIn $script:Ast @('New-Object'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Get-SwPendingUpdates'
        (Test-InJobBlock $calls[0] 'Get-SwPendingUpdates') | Should -BeTrue
        @(Get-CommandParameters $calls[0]) | Should -Be @('ComObject')
        $calls[0].Extent.Text | Should -Match 'Microsoft\.Update\.Session'
    }

    It 'HE-14 S-7 the catalog is searched offline: Online is set, only to the literal $false, and the search is for IsInstalled=0 and IsHidden=0' {
        $function = Get-Function 'Get-SwPendingUpdates'
        $assignments = @($function.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.MemberExpressionAst] -and [string]$n.Left.Member.Value -ceq 'Online' }, $true))
        $assignments.Count | Should -BeGreaterThan 0
        foreach ($assignment in $assignments) { $assignment.Right.Extent.Text.Trim() | Should -BeExactly '$false' }
        @(Get-StringConstants $function) | Should -Contain 'IsInstalled=0 and IsHidden=0'
        $searches = @(Get-Members $function | Where-Object { [string]$_.Member.Value -ceq 'Search' })
        $searches.Count | Should -Be 1
    }

    It 'HE-14 the severity words Critical and Important are in the job of Get-SwPendingUpdates' {
        $function = Get-Function 'Get-SwPendingUpdates'
        $strings = @(Get-StringConstants $function)
        $strings | Should -Contain 'Critical'
        $strings | Should -Contain 'Important'
    }

    It 'HE-17 S-9 the check of the image is Repair-WindowsImage -Online -CheckHealth, once, in the job of Get-SwImageHealth, and without a restore switch' {
        $calls = @(Get-NamedIn $script:Ast @('Repair-WindowsImage'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Get-SwImageHealth'
        (Test-InJobBlock $calls[0] 'Get-SwImageHealth') | Should -BeTrue
        @(Get-CommandParameters $calls[0] | Sort-Object) | Should -Be @('CheckHealth', 'Online')
    }

    It 'S-6 no command restarts the computer and no Repair-WindowsImage is called without being only a check' {
        @(Get-NamedIn $script:Ast @('Restart-Computer', 'Stop-Computer', 'shutdown', 'shutdown.exe')).Count | Should -Be 0
        foreach ($call in (Get-NamedIn $script:Ast @('Repair-WindowsImage'))) { @(Get-CommandParameters $call | Where-Object { $_ -in @('RestoreHealth', 'StartComponentCleanup', 'ScanHealth') }).Count | Should -Be 0 }
    }

    It 'HE-15 the forms assembly is loaded once, in Get-SwSystemPowerStatus, written out' {
        $calls = @(Get-NamedIn $script:Ast @('Add-Type'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Get-SwSystemPowerStatus'
        @(Get-CommandParameters $calls[0]) | Should -Be @('AssemblyName')
        $calls[0].Extent.Text | Should -Match 'System\.Windows\.Forms'
    }

    It 'HE-18 S-9 Get-SwHealth measures its own time with a stopwatch' {
        $function = Get-Function 'Get-SwHealth'
        $names = @(Get-Members $function | ForEach-Object { [string]$_.Member.Value })
        $names | Should -Contain 'StartNew'
        $function.Extent.Text | Should -Match 'SwHealthTotalTimeoutSeconds'
    }

    It 'S-9 the time limit variable of the CIM queries is read in Invoke-SwCimQuery' {
        (Get-Function 'Invoke-SwCimQuery').Extent.Text | Should -Match 'SwHealthCimTimeoutSeconds'
    }

    It 'HE-1 the file does not create the two limit variables when it loads' {
        foreach ($statement in @($script:Ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] })) {
            $statement.Left.Extent.Text | Should -Not -Match 'SwHealth(Cim|Total)TimeoutSeconds'
        }
    }
}

Describe 'lib\core\health.ps1 syntax tree: stops and removed steps (S-15, S-17)' {
    It 'S-17 OP-9 no catch clause treats a PipelineStoppedException as an error: each catch-all names the stop, or a clause for the stop comes with it' {
        @(Get-CatchViolations $script:HealthScript) | Should -BeNullOrEmpty
    }

    It 'S-17 the checker for the catch clauses finds a mutant with a plain catch-all and accepts the two ways to let the stop pass' {
        @(Get-CatchViolations (New-Mutant $script:HealthScript "try { 1 } catch { 2 }")).Count | Should -Be ($script:CatchBase + 1)
        @(Get-CatchViolations (New-Mutant $script:HealthScript "try { 1 } catch [System.Management.Automation.PipelineStoppedException] { throw } catch { 2 }")).Count | Should -Be $script:CatchBase
        @(Get-CatchViolations (New-Mutant $script:HealthScript "try { 1 } catch { if (`$_.Exception -is [System.Management.Automation.PipelineStoppedException]) { throw }; 2 }")).Count | Should -Be $script:CatchBase
        @(Get-CatchViolations (New-Mutant $script:HealthScript "try { 1 } catch [System.IO.IOException] { 2 }")).Count | Should -Be $script:CatchBase
    }

    It 'S-15 no text in the file names a removed step: <Word>' -ForEach @($script:RemovedWords | ForEach-Object { @{ Word = $_ } }) {
        $strings = @(Get-StringConstants $script:Ast)
        $hits = @($strings | Where-Object {
            if ($Word -ceq 'DNS' -or $Word -ceq 'ARP') { [regex]::IsMatch($_, '\b' + $Word + '\b') }
            else { $_.IndexOf($Word, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }
        })
        $hits.Count | Should -Be 0
    }

    It 'S-15 no command of a removed step: DNS and ARP cache, Winsock, network reset, caches' {
        @(Get-NamedIn $script:Ast @('Clear-DnsClientCache', 'ipconfig', 'netsh', 'arp', 'wsreset', 'wsreset.exe', 'Get-Service', 'Restart-Service', 'Stop-Service', 'Start-Service')).Count | Should -Be 0
    }
}
