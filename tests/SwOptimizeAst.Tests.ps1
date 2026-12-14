# Sweepr - syntax tree tests for bin\optimize.ps1: the positive list of commands and methods (S-1), no dynamic calls (S-12), no
# request for rights, no restart, no network, nothing for the startup apps, no removed step (S-5 to S-8, S-15), the shape of the
# three actions and of the dry-run lock around them (S-2, OP-3, OP-35), the temp file cleanup (S-11), the questions (S-13) and
# the catch clauses (S-17).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeDrives, SwOptimizeReport, SwOptimizeImage, SwOptimizeSfc, SwOptimizeActions, SwOptimizeSummary
# and SwOptimizeInterrupt.
#
# The checker applies the positive lists to every command and every method call of the file, in functions and in script blocks.
# A command or method that is not on the list fails the test; an alias does not count as listed. The tests also hold the checker
# to account: a copy of the file with one extra line (a mutant) must be found. The copies are only parsed, never run.
#
# Platform notes:
#   - No test needs real Windows; the file is only parsed.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:OptimizeMutants = @(
        @{ Label = 'Start-Process with -Verb RunAs'; Extra = "Start-Process -FilePath C:\Example\a.exe -Verb RunAs" }
        @{ Label = 'a second Start-Process outside the check'; Extra = "Start-Process -FilePath C:\Example\a.exe -ArgumentList x" }
        @{ Label = 'Start-Process with other parameters inside no function'; Extra = "Start-Process -FilePath C:\Example\a.exe -Wait" }
        @{ Label = 'Restart-Computer'; Extra = "Restart-Computer" }
        @{ Label = 'Stop-Computer'; Extra = "Stop-Computer" }
        @{ Label = 'shutdown'; Extra = "shutdown /r /t 0" }
        @{ Label = 'Remove-Item'; Extra = "Remove-Item -LiteralPath C:\Example\file.txt" }
        @{ Label = 'Clear-DnsClientCache'; Extra = "Clear-DnsClientCache" }
        @{ Label = 'netsh'; Extra = "netsh winsock reset" }
        @{ Label = 'ipconfig'; Extra = "ipconfig /flushdns" }
        @{ Label = 'wsreset'; Extra = "wsreset.exe" }
        @{ Label = 'Invoke-WebRequest'; Extra = "Invoke-WebRequest -Uri https://example.invalid" }
        @{ Label = 'Invoke-RestMethod'; Extra = "Invoke-RestMethod -Uri https://example.invalid" }
        @{ Label = 'Start-BitsTransfer'; Extra = "Start-BitsTransfer -Source https://example.invalid -Destination C:\Example\a" }
        @{ Label = 'Optimize-Volume outside its function'; Extra = "Optimize-Volume -DriveLetter C -ErrorAction Stop" }
        @{ Label = 'Optimize-Volume with -Defrag'; Extra = "function Show-Mutant { Optimize-Volume -DriveLetter C -Defrag -ErrorAction Stop }" }
        @{ Label = 'Repair-WindowsImage outside its function'; Extra = "Repair-WindowsImage -Online -RestoreHealth -NoRestart -ErrorAction Stop" }
        @{ Label = 'Repair-WindowsImage without -NoRestart'; Extra = "function Show-Mutant { Repair-WindowsImage -Online -RestoreHealth -ErrorAction Stop }" }
        @{ Label = 'Repair-WindowsImage with -LimitAccess'; Extra = "function Show-Mutant { Repair-WindowsImage -Online -RestoreHealth -NoRestart -LimitAccess -ErrorAction Stop }" }
        @{ Label = 'Repair-WindowsImage with -CheckHealth'; Extra = "function Show-Mutant { Repair-WindowsImage -Online -CheckHealth }" }
        @{ Label = 'Read-Host outside the answer function'; Extra = "function Show-Mutant { Read-Host 'x' }" }
        @{ Label = 'Get-CimInstance'; Extra = "Get-CimInstance -ClassName Win32_Volume" }
        @{ Label = 'Get-WmiObject'; Extra = "Get-WmiObject Win32_Volume" }
        @{ Label = 'Invoke-Expression'; Extra = "Invoke-Expression 'Get-Date'" }
        @{ Label = 'a call with a name from a variable'; Extra = "& `$name" }
        @{ Label = 'a call with a script block from a variable'; Extra = "& `$block" }
        @{ Label = 'dot-sourcing inside a function'; Extra = "function Show-Mutant { . `$path }" }
        @{ Label = 'a script block made from text'; Extra = "[scriptblock]::Create('1')" }
        @{ Label = 'ForEach-Object -MemberName'; Extra = "1 | ForEach-Object -MemberName ToString" }
        @{ Label = 'Get-Command'; Extra = "Get-Command Get-Date" }
        @{ Label = 'a method with a name from a variable'; Extra = "`$object.`$method()" }
        @{ Label = 'Set-ItemProperty'; Extra = "Set-ItemProperty -Path HKCU:\Software\Example -Name x -Value 1" }
        @{ Label = 'New-ItemProperty'; Extra = "New-ItemProperty -Path HKCU:\Software\Example -Name x -Value 1" }
        @{ Label = 'Remove-ItemProperty'; Extra = "Remove-ItemProperty -Path HKCU:\Software\Example -Name x" }
        @{ Label = 'SetValue on a key'; Extra = "`$key.SetValue('x', 1)" }
        @{ Label = 'DeleteValue on a key'; Extra = "`$key.DeleteValue('x')" }
        @{ Label = 'CreateSubKey on a key'; Extra = "`$key.CreateSubKey('x')" }
        @{ Label = 'OpenSubKey'; Extra = "`$key.OpenSubKey('x', `$true)" }
        @{ Label = 'a write of a file'; Extra = "[System.IO.File]::WriteAllText('C:\Example\a.txt', 'x')" }
        @{ Label = 'Set-Content'; Extra = "Set-Content -LiteralPath C:\Example\a.txt -Value x" }
        @{ Label = 'Out-File'; Extra = "'x' | Out-File C:\Example\a.txt" }
        @{ Label = 'a move of a file'; Extra = "[System.IO.File]::Move('C:\Example\a', 'C:\Example\b')" }
        @{ Label = 'a delete outside the check'; Extra = "function Show-Mutant { [System.IO.File]::Delete('C:\Example\a') }" }
        @{ Label = 'GetTempFileName outside the check'; Extra = "function Show-Mutant { [System.IO.Path]::GetTempFileName() }" }
        @{ Label = 'ReadKey outside the clearing of the input'; Extra = "function Show-Mutant { [Console]::ReadKey(`$true) }" }
        @{ Label = 'WriteLine inside a function'; Extra = "function Show-Mutant { [Console]::Error.WriteLine('x') }" }
        @{ Label = 'WriteLine on the standard output'; Extra = "[Console]::Out.WriteLine('x')" }
        @{ Label = 'Online set to $true'; Extra = "`$searcher.Online = `$true" }
        @{ Label = 'Online set from a variable'; Extra = "`$searcher.Online = `$flag" }
        @{ Label = 'New-Object'; Extra = "New-Object -ComObject Microsoft.Update.Session" }
        @{ Label = 'Start-Job'; Extra = "Start-Job -ScriptBlock { 1 }" }
        @{ Label = 'Invoke-SwBoundedJob'; Extra = "Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 5" }
        @{ Label = 'Register-ScheduledTask'; Extra = "Register-ScheduledTask -TaskName x" }
        @{ Label = 'schtasks'; Extra = "schtasks /create" }
        @{ Label = 'runas'; Extra = "runas /user:Example x" }
        @{ Label = 'Stop-Service'; Extra = "Stop-Service -Name Example" }
        @{ Label = 'Restart-Service'; Extra = "Restart-Service -Name Example" }
        @{ Label = 'Write-Output'; Extra = "Write-Output 'x'" }
        @{ Label = 'Write-Progress'; Extra = "Write-Progress -Activity x" }
        @{ Label = 'Start-Sleep'; Extra = "Start-Sleep -Seconds 1" }
        @{ Label = 'a parameter -ComputerName'; Extra = "Get-Date -ComputerName example" }
        @{ Label = 'a parameter -CimSession'; Extra = "Get-Date -CimSession example" }
        @{ Label = 'a parameter -Credential'; Extra = "Get-Date -Credential example" }
        @{ Label = 'a constructor call'; Extra = "[System.IO.DirectoryInfo]::new('C:\Example')" }
    )
    $script:OptimizeBenign = @(
        @{ Label = 'a Trim call'; Extra = "`$x = 'a '.Trim()" }
        @{ Label = 'Online set to the literal $false'; Extra = "`$searcher.Online = `$false" }
        @{ Label = 'a Where-Object'; Extra = "@(1, 2) | Where-Object { `$_ -gt 1 }" }
        @{ Label = 'a Sort-Object'; Extra = "@(2, 1) | Sort-Object" }
        @{ Label = 'a call of a function of the file'; Extra = "Start-SwOptimizeRun -IsDryRun `$true" }
        @{ Label = 'a call of a seam of the command'; Extra = "Write-SwInfo 'x'" }
    )
    $script:RemovedWords = @('DNS', 'ARP', 'Winsock', 'Search Index', 'Icon Cache', 'Font Cache', 'Store Cache', 'wsreset')
    $script:ActionFunctions = @('Invoke-SwVolumeOptimize', 'Invoke-SwImageRepair', 'Invoke-SwSystemFileCheck')
    $script:PureFunctions = @('Get-SwSfcPath', 'ConvertFrom-SwSfcBytes', 'Get-SwSfcVerdict', 'Get-SwOptimizeDecision', 'ConvertTo-SwOptimizeText')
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
    if (-not [System.IO.File]::Exists($script:OptimizeScript)) { throw ('the file does not exist: ' + $script:OptimizeScript) }
    $script:Ast = Get-FileAst $script:OptimizeScript
    $script:ActionFunctions = @('Invoke-SwVolumeOptimize', 'Invoke-SwImageRepair', 'Invoke-SwSystemFileCheck')
    $script:PureFunctions = @('Get-SwSfcPath', 'ConvertFrom-SwSfcBytes', 'Get-SwSfcVerdict', 'Get-SwOptimizeDecision', 'ConvertTo-SwOptimizeText')
    $script:Baseline = @(Get-AstViolations $script:OptimizeScript 'optimize')
    $script:CatchBase = @(Get-CatchViolations $script:OptimizeScript).Count
    $script:FunctionNames = @(Get-FunctionNames $script:Ast)
    function script:Get-Function([string]$Name) { @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $Name }, $true))[0] }
    function script:Get-NamedIn($Node, [string[]]$Names) { @(Get-CommandsNamed $Node $Names) }
    function script:Get-Ordered($Node) { @(Get-Commands $Node | Sort-Object { $_.Extent.StartOffset }) }
    # The text of the argument of a command for a parameter, or of its first word that is not a parameter.
    function script:Get-ArgumentText($Command, [string]$Parameter) {
        $elements = @($Command.CommandElements)
        for ($i = 1; $i -lt $elements.Count; $i++) {
            if ($elements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $elements[$i].ParameterName -ieq $Parameter) {
                if ($null -ne $elements[$i].Argument) { return $elements[$i].Argument.Extent.Text }
                if ($i + 1 -lt $elements.Count) { return $elements[$i + 1].Extent.Text }
            }
        }
        for ($i = 1; $i -lt $elements.Count; $i++) {
            if (-not ($elements[$i] -is [System.Management.Automation.Language.CommandParameterAst])) { return $elements[$i].Extent.Text }
        }
        $null
    }
    function script:Get-Assignments($Node, [string]$Variable) {
        @($Node.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true) |
            Where-Object { $_.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $_.Left.VariablePath.UserPath -ieq $Variable })
    }
}

# ============================================================================
# The positive lists (S-1, S-12)
# ============================================================================

Describe 'bin\optimize.ps1 syntax tree: positive lists (S-1, S-12)' {
    It 'S-1 the file parses without errors' {
        $tokens = $null
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($script:OptimizeScript, [ref]$tokens, [ref]$errors)
        @($errors).Count | Should -Be 0
    }

    It 'S-1 every command is on the list of the file, every method is on the list, and each sits where the list allows it' {
        $script:Baseline | Should -BeNullOrEmpty
    }

    It 'S-1 the checker finds the mutant: <Label>' -ForEach $script:OptimizeMutants {
        $mutant = New-Mutant $script:OptimizeScript $Extra
        @(Get-AstViolations $mutant 'optimize').Count | Should -BeGreaterThan $script:Baseline.Count
    }

    It 'S-1 the checker accepts the harmless extra line: <Label>' -ForEach $script:OptimizeBenign {
        $mutant = New-Mutant $script:OptimizeScript $Extra
        @(Get-AstViolations $mutant 'optimize').Count | Should -Be $script:Baseline.Count
    }

    It 'S-1 the file defines the functions of the interface' {
        foreach ($name in 'Invoke-SwOptimizeMain', 'Start-SwOptimizeRun', 'Show-SwOptimizeHelp', 'Get-SwOptimizeDecision', 'Get-SwPlatformInfo', 'Get-SwSfcPath',
            'Invoke-SwVolumeOptimize', 'Invoke-SwImageRepair', 'Invoke-SwSystemFileCheck', 'ConvertFrom-SwSfcBytes', 'Get-SwSfcVerdict', 'Read-SwOptimizeAnswer',
            'Clear-SwOptimizeInputBuffer', 'ConvertTo-SwOptimizeText', 'Get-SwOptimizePathCollision') {
            $script:FunctionNames | Should -Contain $name
        }
    }

    It 'S-12 no call uses a name, a script block or a method name that is not written out' {
        $found = @($script:Baseline | Where-Object { $_ -match 'not a literal|without a literal script block|MemberName|without -ScriptBlock' })
        $found | Should -BeNullOrEmpty
    }

    It 'S-12 dot-sourcing happens only in the head of the file, never inside a function' {
        foreach ($command in (Get-Commands $script:Ast | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot })) {
            (Get-EnclosingFunction $command) | Should -BeExactly ''
        }
    }

    It 'S-12 the modules are loaded with a path built by [IO.Path]::Combine from the folder of the script' {
        $dots = @(Get-Commands $script:Ast | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot })
        $dots.Count | Should -BeGreaterThan 0
        $script:Ast.Extent.Text | Should -Match 'Combine\s*\('
    }

    It 'S-12 no call operator & and no Invoke-Expression, Get-Command or script block made from text' {
        @(Get-Commands $script:Ast | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Ampersand }).Count | Should -Be 0
        @(Get-NamedIn $script:Ast @('Invoke-Expression', 'iex', 'Get-Command', 'Invoke-Command')).Count | Should -Be 0
        @(Get-Members $script:Ast | Where-Object { [string]$_.Member.Value -ceq 'Create' }).Count | Should -Be 0
    }

    It 'S-12 the file starts no job and has no bounded job of its own' {
        @(Get-NamedIn $script:Ast @('Invoke-SwBoundedJob', 'Start-Job', 'Wait-Job', 'Receive-Job', 'Stop-Job', 'Remove-Job', 'Start-ThreadJob')).Count | Should -Be 0
    }

    It 'S-1 the parameters -ComputerName, -CimSession, -Credential and -Verb are used nowhere' {
        foreach ($command in (Get-Commands $script:Ast)) {
            $names = @(Get-CommandParameters $command)
            foreach ($forbidden in 'ComputerName', 'CimSession', 'Credential', 'Verb') {
                @($names | Where-Object { $_ -ieq $forbidden }).Count | Should -Be 0
            }
        }
    }

    It 'S-1 the file asks the CIM and registry layers for nothing: no Get-CimInstance, no registry call, no storage cmdlet' {
        @(Get-NamedIn $script:Ast @('Get-CimInstance', 'Get-WmiObject', 'Get-PhysicalDisk', 'Get-Partition', 'Get-Disk', 'Get-Volume', 'Get-HotFix', 'Get-ItemProperty', 'Get-ChildItem', 'New-Object')).Count | Should -Be 0
        $names = @(Get-Members $script:Ast | ForEach-Object { [string]$_.Member.Value })
        foreach ($name in 'OpenBaseKey', 'OpenSubKey', 'GetValue', 'SetValue') { $names | Should -Not -Contain $name }
    }
}

# ============================================================================
# The calls that change something (S-1, S-5, S-6, S-7, S-8)
# ============================================================================

Describe 'bin\optimize.ps1 syntax tree: the calls that change something' {
    It 'S-1 Optimize-Volume is called once, in Invoke-SwVolumeOptimize, with only -DriveLetter and -ErrorAction Stop, and its output is thrown away' {
        $calls = @(Get-NamedIn $script:Ast @('Optimize-Volume'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Invoke-SwVolumeOptimize'
        @(Get-CommandParameters $calls[0] | Sort-Object) | Should -Be @('DriveLetter', 'ErrorAction')
        (Get-ArgumentText $calls[0] 'ErrorAction') | Should -BeExactly 'Stop'
        $assignment = $calls[0].Parent.Parent
        $assignment | Should -BeOfType [System.Management.Automation.Language.AssignmentStatementAst]
        $assignment.Left.Extent.Text | Should -BeExactly '$null'
    }

    It 'S-1 S-6 Repair-WindowsImage is called once, in Invoke-SwImageRepair, with exactly -Online -RestoreHealth -NoRestart -ErrorAction Stop' {
        $calls = @(Get-NamedIn $script:Ast @('Repair-WindowsImage'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Invoke-SwImageRepair'
        @(Get-CommandParameters $calls[0] | Sort-Object) | Should -Be @('ErrorAction', 'NoRestart', 'Online', 'RestoreHealth')
        (Get-ArgumentText $calls[0] 'ErrorAction') | Should -BeExactly 'Stop'
    }

    It 'S-1 Start-Process is called once, in Invoke-SwSystemFileCheck, with the parameters of the rule and the argument /scannow written out' {
        $calls = @(Get-NamedIn $script:Ast @('Start-Process'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Invoke-SwSystemFileCheck'
        @(Get-CommandParameters $calls[0] | Sort-Object) | Should -Be @('ArgumentList', 'ErrorAction', 'FilePath', 'NoNewWindow', 'PassThru', 'RedirectStandardOutput', 'Wait')
        $calls[0].Extent.Text | Should -Match '/scannow'
        (Get-ArgumentText $calls[0] 'ErrorAction') | Should -BeExactly 'Stop'
    }

    It 'S-1 no other command or method starts a program or a process' {
        @(Get-NamedIn $script:Ast @('Invoke-Item', 'Start-Service', 'Invoke-CimMethod', 'Invoke-WmiMethod', 'cmd', 'cmd.exe', 'powershell', 'powershell.exe', 'pwsh', 'pwsh.exe', 'sfc', 'sfc.exe', 'dism', 'dism.exe', 'defrag', 'defrag.exe')).Count | Should -Be 0
        $names = @(Get-Members $script:Ast | ForEach-Object { [string]$_.Member.Value })
        foreach ($name in 'Start', 'Kill', 'ShellExecute', 'Run') { $names | Should -Not -Contain $name }
    }

    It 'S-5 the file does not ask for rights: no RunAs, no runas, no scheduled task, no -Verb, no restart of itself with other rights' {
        $strings = @(Get-StringConstants $script:Ast)
        @($strings | Where-Object { $_ -match '(?i)\brunas\b' }).Count | Should -Be 0
        @(Get-NamedIn $script:Ast @('runas', 'runas.exe', 'schtasks', 'schtasks.exe', 'Register-ScheduledTask', 'New-ScheduledTask', 'Start-ScheduledTask', 'Set-ExecutionPolicy', 'Invoke-Elevated')).Count | Should -Be 0
        foreach ($command in (Get-NamedIn $script:Ast @('Start-Process'))) { @(Get-CommandParameters $command | Where-Object { $_ -ieq 'Verb' }).Count | Should -Be 0 }
    }

    It 'S-6 the file never restarts the computer: no Restart-Computer, Stop-Computer, shutdown, and no Win32Shutdown' {
        @(Get-NamedIn $script:Ast @('Restart-Computer', 'Stop-Computer', 'shutdown', 'shutdown.exe')).Count | Should -Be 0
        $names = @(Get-Members $script:Ast | ForEach-Object { [string]$_.Member.Value })
        $names | Should -Not -Contain 'Win32Shutdown'
        @(Get-StringConstants $script:Ast | Where-Object { $_ -match '(?i)(restart-computer|shutdown\s+/|stop-computer)' }).Count | Should -Be 0
    }

    It 'S-7 the file uses no network: no web command, no download, no -ComputerName, and no web address in a string' {
        @(Get-NamedIn $script:Ast @('Invoke-WebRequest', 'Invoke-RestMethod', 'Start-BitsTransfer', 'curl', 'wget', 'Test-Connection', 'Test-NetConnection', 'Resolve-DnsName', 'Send-MailMessage')).Count | Should -Be 0
        @(Get-StringConstants $script:Ast | Where-Object { $_ -match '(?i)\bhttps?://' }).Count | Should -Be 0
        $script:Ast.Extent.Text | Should -Not -Match '(?i)System\.Net\.(WebClient|Http)'
    }

    It 'S-7 the file sets no search online: no member Online is set, and nothing is searched' {
        @(Get-Members $script:Ast | Where-Object { [string]$_.Member.Value -ceq 'Search' }).Count | Should -Be 0
        $assignments = @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.MemberExpressionAst] -and [string]$n.Left.Member.Value -ieq 'Online' }, $true))
        $assignments.Count | Should -Be 0
    }

    It 'S-8 the file touches no startup entry: no registry command, no key of the autostart, no startup folder' {
        @(Get-NamedIn $script:Ast @('Set-ItemProperty', 'New-ItemProperty', 'Remove-ItemProperty', 'Remove-Item', 'New-Item', 'Set-Item', 'Copy-Item', 'Move-Item', 'Rename-Item', 'Clear-Item')).Count | Should -Be 0
        $strings = @(Get-StringConstants $script:Ast)
        @($strings | Where-Object { $_ -match '(?i)(CurrentVersion\\Run|StartupApproved|\\Startup\\|HKCU:|HKLM:|HKEY_)' }).Count | Should -Be 0
    }

    It 'S-1 the file writes no file of its own and removes no file but the temp file: the only write is the redirect of the System File Checker' {
        $names = @(Get-Members $script:Ast | ForEach-Object { [string]$_.Member.Value })
        foreach ($name in 'WriteAllText', 'WriteAllBytes', 'AppendAllText', 'Move', 'Copy', 'Create', 'CreateText', 'OpenWrite', 'SetValue', 'DeleteValue') { $names | Should -Not -Contain $name }
        @(Get-NamedIn $script:Ast @('Set-Content', 'Add-Content', 'Out-File', 'New-Item', 'Remove-Item', 'Export-Csv', 'Tee-Object')).Count | Should -Be 0
        $deletes = @(Get-Members $script:Ast | Where-Object { [string]$_.Member.Value -ceq 'Delete' })
        foreach ($delete in $deletes) { (Get-EnclosingFunction $delete) | Should -BeExactly 'Invoke-SwSystemFileCheck' }
    }
}

# ============================================================================
# The three actions and the dry-run lock (S-2, OP-3, OP-35)
# ============================================================================

Describe 'bin\optimize.ps1 syntax tree: the actions and the dry-run lock' {
    It 'OP-3 the first command of <Name> is Test-SwDryRunMode' -ForEach @($script:ActionFunctions | ForEach-Object { @{ Name = $_ } }) {
        $function = Get-Function $Name
        $function | Should -Not -BeNullOrEmpty
        $first = @(Get-Ordered $function.Body)[0]
        $first.GetCommandName() | Should -BeExactly 'Test-SwDryRunMode'
    }

    It 'OP-3 <Name> throws the text dry run: not started' -ForEach @($script:ActionFunctions | ForEach-Object { @{ Name = $_ } }) {
        $function = Get-Function $Name
        @(Get-StringConstants $function) | Should -Contain 'dry run: not started'
    }

    It 'OP-3 <Name> never calls Set-SwDryRunMode and never writes the operations log' -ForEach @($script:ActionFunctions | ForEach-Object { @{ Name = $_ } }) {
        $function = Get-Function $Name
        @(Get-NamedIn $function @('Set-SwDryRunMode', 'Write-SwOperation', 'Write-SwInfo', 'Write-SwSuccess', 'Write-SwWarning', 'Write-SwError', 'Write-SwDryRun', 'Write-Host', 'Read-Host', 'Start-SwSpinner', 'Stop-SwSpinner')).Count | Should -Be 0
    }

    It 'OP-3 Set-SwDryRunMode is called only in Start-SwOptimizeRun' {
        foreach ($command in (Get-NamedIn $script:Ast @('Set-SwDryRunMode'))) { (Get-EnclosingFunction $command) | Should -BeExactly 'Start-SwOptimizeRun' }
    }

    It 'OP-3 Start-SwOptimizeRun sets the state to true before every other command of the run' {
        $function = Get-Function 'Start-SwOptimizeRun'
        $first = @(Get-Ordered $function.Body | Where-Object { $_.GetCommandName() -ceq 'Set-SwDryRunMode' })[0]
        $first | Should -Not -BeNullOrEmpty
        (Get-ArgumentText $first 'Enabled') | Should -BeExactly '$true'
        $others = @(Get-NamedIn $function.Body @('Get-SwHealth', 'Test-SwAdmin', 'Start-SwSection', 'Clear-Host', 'Invoke-SwVolumeOptimize', 'Invoke-SwImageRepair', 'Invoke-SwSystemFileCheck', 'Read-SwOptimizeAnswer'))
        foreach ($other in $others) { $first.Extent.StartOffset | Should -BeLessThan $other.Extent.StartOffset }
    }

    It 'OP-3 each action is called with Set-SwDryRunMode -Enabled $false as the command immediately before it, and a finally block that sets the state back to true: <Name>' -ForEach @($script:ActionFunctions | ForEach-Object { @{ Name = $_ } }) {
        $function = Get-Function 'Start-SwOptimizeRun'
        $calls = @(Get-NamedIn $function.Body @($Name))
        $calls.Count | Should -BeGreaterThan 0
        $ordered = @(Get-Ordered $function.Body)
        foreach ($call in $calls) {
            $index = 0
            for ($i = 0; $i -lt $ordered.Count; $i++) { if ([object]::ReferenceEquals($ordered[$i], $call)) { $index = $i } }
            $index | Should -BeGreaterThan 0
            $before = $ordered[$index - 1]
            $before.GetCommandName() | Should -BeExactly 'Set-SwDryRunMode'
            (Get-ArgumentText $before 'Enabled') | Should -BeExactly '$false'
            $parent = $call.Parent
            $try = $null
            while ($null -ne $parent) {
                if ($parent -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $parent.Finally) { $try = $parent; break }
                $parent = $parent.Parent
            }
            $try | Should -Not -BeNullOrEmpty -Because 'the call lies in a try statement with a finally block'
            $reset = @(Get-NamedIn $try.Finally @('Set-SwDryRunMode'))
            $reset.Count | Should -Be 1
            (Get-ArgumentText $reset[0] 'Enabled') | Should -BeExactly '$true'
        }
    }

    It 'OP-3 Set-SwDryRunMode with false is called exactly three times: once for each action' {
        $off = @(Get-NamedIn $script:Ast @('Set-SwDryRunMode') | Where-Object { (Get-ArgumentText $_ 'Enabled') -ceq '$false' })
        $off.Count | Should -Be 3
    }

    It 'OP-3 each action is called once in the file, with no parameter other than the drive letter for the optimization' {
        foreach ($name in $script:ActionFunctions) { @(Get-NamedIn $script:Ast @($name)).Count | Should -Be 1 }
        $optimize = @(Get-NamedIn $script:Ast @('Invoke-SwVolumeOptimize'))[0]
        @(Get-CommandParameters $optimize) | Should -Be @('DriveLetter')
        foreach ($name in 'Invoke-SwImageRepair', 'Invoke-SwSystemFileCheck') { @(Get-CommandParameters (Get-NamedIn $script:Ast @($name))[0]).Count | Should -Be 0 }
    }

    It 'OP-35 Invoke-SwVolumeOptimize and Invoke-SwImageRepair set $ProgressPreference to SilentlyContinue, as a local variable, and no other function does' {
        $all = @(Get-Assignments $script:Ast 'ProgressPreference')
        $all.Count | Should -Be 2
        foreach ($assignment in $all) {
            $assignment.Left.VariablePath.IsUnscopedVariable | Should -BeTrue
            $assignment.Right.Extent.Text | Should -Match "^'SilentlyContinue'$|^`"SilentlyContinue`"$"
        }
        @($all | ForEach-Object { Get-EnclosingFunction $_ } | Sort-Object) | Should -Be @('Invoke-SwImageRepair', 'Invoke-SwVolumeOptimize')
    }

    It 'OP-35 no global or script scope progress setting is changed' {
        $script:Ast.Extent.Text | Should -Not -Match '(?i)(global|script):ProgressPreference'
        @(Get-NamedIn $script:Ast @('Write-Progress')).Count | Should -Be 0
    }

    It 'OP-3 the progress setting is set after the dry-run check, so that a refused call changes nothing' {
        foreach ($name in 'Invoke-SwVolumeOptimize', 'Invoke-SwImageRepair') {
            $function = Get-Function $name
            $check = @(Get-Ordered $function.Body)[0]
            $assignment = @(Get-Assignments $function 'ProgressPreference')[0]
            $check.Extent.StartOffset | Should -BeLessThan $assignment.Extent.StartOffset
        }
    }

    It 'OP-19 Invoke-SwVolumeOptimize has only the dry-run test and Optimize-Volume as commands' {
        $function = Get-Function 'Invoke-SwVolumeOptimize'
        $names = @(Get-Commands $function.Body | ForEach-Object { $_.GetCommandName() } | Sort-Object -Unique)
        $names | Should -Be @('Optimize-Volume', 'Test-SwDryRunMode')
    }

    It 'OP-28 Invoke-SwImageRepair has only the dry-run test and Repair-WindowsImage as commands' {
        $function = Get-Function 'Invoke-SwImageRepair'
        $names = @(Get-Commands $function.Body | ForEach-Object { $_.GetCommandName() } | Sort-Object -Unique)
        $names | Should -Be @('Repair-WindowsImage', 'Test-SwDryRunMode')
    }

    It 'S-2 Write-SwOperation is called in the command and nowhere else, and never in a function that only reads or decides' {
        $calls = @(Get-NamedIn $script:Ast @('Write-SwOperation'))
        $calls.Count | Should -BeGreaterThan 0
        foreach ($call in $calls) {
            (Get-EnclosingFunction $call) | Should -Not -BeIn (@($script:ActionFunctions) + @($script:PureFunctions) + @('Show-SwOptimizeHelp', 'Get-SwPlatformInfo', 'Read-SwOptimizeAnswer', 'Clear-SwOptimizeInputBuffer', 'Get-SwOptimizePathCollision'))
        }
    }

    It 'S-2 the text of the log lines uses only the three words OPTIMIZED, FAILED and UNVERIFIED as actions' {
        $strings = @(Get-StringConstants $script:Ast)
        foreach ($word in 'OPTIMIZED', 'FAILED', 'UNVERIFIED') { $strings | Should -Contain $word }
        foreach ($call in (Get-NamedIn $script:Ast @('Write-SwOperation'))) {
            $action = Get-ArgumentText $call 'Action'
            $action | Should -Not -BeNullOrEmpty
        }
    }
}

# ============================================================================
# The System File Checker (S-11, S-16, OP-31)
# ============================================================================

Describe 'bin\optimize.ps1 syntax tree: the System File Checker' {
    BeforeAll {
        $script:SfcFunction = Get-Function 'Invoke-SwSystemFileCheck'
    }

    It 'OP-31 the path of sfc.exe is asked first, before a temp file is made, and the temp file is made before the program is started' {
        $path = @(Get-Ordered $script:SfcFunction | Where-Object { $_.GetCommandName() -ceq 'Get-SwSfcPath' })
        $path.Count | Should -Be 1
        $platform = @(Get-Ordered $script:SfcFunction | Where-Object { $_.GetCommandName() -ceq 'Get-SwPlatformInfo' })
        $platform.Count | Should -Be 1
        $temp = @(Get-Members $script:SfcFunction | Where-Object { [string]$_.Member.Value -ceq 'GetTempFileName' })
        $temp.Count | Should -Be 1
        $start = @(Get-NamedIn $script:SfcFunction @('Start-Process'))
        $start.Count | Should -Be 1
        $platform[0].Extent.StartOffset | Should -BeLessThan $path[0].Extent.StartOffset
        $path[0].Extent.StartOffset | Should -BeLessThan $temp[0].Extent.StartOffset
        $temp[0].Extent.StartOffset | Should -BeLessThan $start[0].Extent.StartOffset
    }

    It 'OP-31 the text sfc.exe path unknown is thrown by the function' {
        @(Get-StringConstants $script:SfcFunction) | Should -Contain 'sfc.exe path unknown'
    }

    It 'OP-31 the function has a finally block that removes the temp file, and it holds no command at all: only .NET calls' {
        $tries = @($script:SfcFunction.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true))
        $tries.Count | Should -BeGreaterThan 0
        $cleanup = @($tries | Where-Object { @(Get-Members $_.Finally | Where-Object { [string]$_.Member.Value -ceq 'Delete' }).Count -gt 0 })
        $cleanup.Count | Should -Be 1
        @(Get-Commands $cleanup[0].Finally).Count | Should -Be 0 -Because 'a command in the finally block could itself be stopped by Ctrl+C'
    }

    It 'OP-31 the finally block asks for the attributes of the file before it deletes it, so a link is not followed' {
        $tries = @($script:SfcFunction.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true))
        $cleanup = @($tries | Where-Object { @(Get-Members $_.Finally | Where-Object { [string]$_.Member.Value -ceq 'Delete' }).Count -gt 0 })[0]
        $attributes = @(Get-Members $cleanup.Finally | Where-Object { [string]$_.Member.Value -ceq 'GetAttributes' })
        $delete = @(Get-Members $cleanup.Finally | Where-Object { [string]$_.Member.Value -ceq 'Delete' })
        $attributes.Count | Should -BeGreaterThan 0
        $attributes[0].Extent.StartOffset | Should -BeLessThan $delete[0].Extent.StartOffset
        $cleanup.Finally.Extent.Text | Should -Match 'ReparsePoint'
    }

    It 'OP-31 the file that is deleted is the file that GetTempFileName gave: the only Delete in the file is in this function and has one argument' {
        $deletes = @(Get-Members $script:Ast | Where-Object { [string]$_.Member.Value -ceq 'Delete' })
        $deletes.Count | Should -BeGreaterThan 0
        foreach ($delete in $deletes) {
            (Get-EnclosingFunction $delete) | Should -BeExactly 'Invoke-SwSystemFileCheck'
            @($delete.Arguments).Count | Should -Be 1
        }
    }

    It 'OP-31 the characters [ ] * ? are written out together in one string of the function, for the test of the temp path' {
        $found = @(Get-StringConstants $script:SfcFunction | Where-Object { $_.Contains('[') -and $_.Contains(']') -and $_.Contains('*') -and $_.Contains('?') })
        $found.Count | Should -BeGreaterThan 0
    }

    It 'OP-31 the standard input is not redirected and no other redirect is used' {
        $start = @(Get-NamedIn $script:SfcFunction @('Start-Process'))[0]
        @(Get-CommandParameters $start | Where-Object { $_ -match 'Redirect' }) | Should -Be @('RedirectStandardOutput')
    }

    It 'OP-31 the output of sfc.exe is read with ReadAllBytes and decoded by ConvertFrom-SwSfcBytes' {
        @(Get-Members $script:SfcFunction | Where-Object { [string]$_.Member.Value -ceq 'ReadAllBytes' }).Count | Should -Be 1
        @(Get-NamedIn $script:SfcFunction @('ConvertFrom-SwSfcBytes')).Count | Should -Be 1
    }

    It 'OP-31 the function that decodes the bytes is plain text work: it has no cmdlet that reads a file' {
        $function = Get-Function 'ConvertFrom-SwSfcBytes'
        @(Get-Commands $function.Body | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -notin @('Where-Object', 'ForEach-Object', 'Sort-Object', 'Select-Object', 'Measure-Object') }).Count | Should -Be 0
        @(Get-Members $function | ForEach-Object { [string]$_.Member.Value }) | Should -Contain 'GetString'
    }

    It 'S-1 the pure functions call no command of the file and no command that reads or changes the system: <Name>' -ForEach @($script:PureFunctions | ForEach-Object { @{ Name = $_ } }) {
        $function = Get-Function $Name
        $function | Should -Not -BeNullOrEmpty
        $names = @(Get-Commands $function.Body | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -notin @('Where-Object', 'ForEach-Object', 'Sort-Object', 'Select-Object', 'Measure-Object') })
        $names | Should -BeNullOrEmpty
    }
}

# ============================================================================
# The questions and the screen (S-13, OP-11, OP-26)
# ============================================================================

Describe 'bin\optimize.ps1 syntax tree: the questions and the screen' {
    It 'S-13 Read-Host is called once, in Read-SwOptimizeAnswer, with one argument' {
        $calls = @(Get-NamedIn $script:Ast @('Read-Host'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Read-SwOptimizeAnswer'
        @($calls[0].CommandElements).Count | Should -Be 2
    }

    It 'OP-26 Read-SwOptimizeAnswer calls Stop-SwSpinner, then Clear-SwOptimizeInputBuffer, then Read-Host, and no writer and no Start-SwSpinner' {
        $function = Get-Function 'Read-SwOptimizeAnswer'
        $ordered = @(Get-Ordered $function.Body | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -in @('Stop-SwSpinner', 'Clear-SwOptimizeInputBuffer', 'Read-Host') })
        $ordered | Should -Be @('Stop-SwSpinner', 'Clear-SwOptimizeInputBuffer', 'Read-Host')
        @(Get-NamedIn $function.Body @('Start-SwSpinner', 'Write-SwInfo', 'Write-SwSuccess', 'Write-SwWarning', 'Write-SwError', 'Write-SwDryRun', 'Write-Host', 'Write-SwOperation')).Count | Should -Be 0
        @(Get-NamedIn $function.Body @('Stop-SwSpinner')).Count | Should -Be 1
    }

    It 'OP-26 the answer is trimmed and compared with y, exactly' {
        $function = Get-Function 'Read-SwOptimizeAnswer'
        $function.Extent.Text | Should -Match 'Trim\s*\('
        @(Get-StringConstants $function) | Should -Contain 'y'
    }

    It 'S-13 Read-SwOptimizeAnswer is called from the command only, and at least twice: the repair and the System File Checker' {
        $calls = @(Get-NamedIn $script:Ast @('Read-SwOptimizeAnswer'))
        $calls.Count | Should -BeGreaterOrEqual 2
        foreach ($call in $calls) { (Get-EnclosingFunction $call) | Should -BeExactly 'Start-SwOptimizeRun' }
    }

    It 'OP-11 Clear-Host is called once, in Start-SwOptimizeRun, and Test-SwOutputRedirected is asked before it' {
        $calls = @(Get-NamedIn $script:Ast @('Clear-Host'))
        $calls.Count | Should -Be 1
        (Get-EnclosingFunction $calls[0]) | Should -BeExactly 'Start-SwOptimizeRun'
        $redirected = @(Get-NamedIn (Get-Function 'Start-SwOptimizeRun').Body @('Test-SwOutputRedirected'))
        $redirected.Count | Should -BeGreaterThan 0
        $redirected[0].Extent.StartOffset | Should -BeLessThan $calls[0].Extent.StartOffset
    }

    It 'OP-7 Get-SwHealth is called once in the file, and Test-SwAdmin once' {
        @(Get-NamedIn $script:Ast @('Get-SwHealth')).Count | Should -Be 1
        @(Get-NamedIn $script:Ast @('Test-SwAdmin')).Count | Should -Be 1
        @(Get-CommandParameters (Get-NamedIn $script:Ast @('Get-SwHealth'))[0]) | Should -Be @('Now')
    }

    It 'OP-34 Show-SwResultFrame is called once in the file' {
        @(Get-NamedIn $script:Ast @('Show-SwResultFrame')).Count | Should -Be 1
    }

    It 'OP-5 the help is written with Write-Host only, and the file writes nothing to the pipeline: no Write-Output' {
        @(Get-NamedIn $script:Ast @('Write-Output', 'Out-Host', 'Out-String', 'Write-Information', 'Write-Verbose', 'Write-Warning', 'Write-Error', 'Write-Debug')).Count | Should -Be 0
    }

    It 'S-4 the optimization is called after the health of the disk and of the volume are read, and after the decision' {
        $function = Get-Function 'Start-SwOptimizeRun'
        $health = @(Get-NamedIn $function.Body @('Get-SwHealth'))
        $volume = @(Get-NamedIn $function.Body @('Get-SwVolumeHealth'))
        $decision = @(Get-NamedIn $function.Body @('Get-SwOptimizeDecision'))
        $optimize = @(Get-NamedIn $function.Body @('Invoke-SwVolumeOptimize'))
        foreach ($list in @($health, $volume, $decision, $optimize)) { $list.Count | Should -BeGreaterThan 0 }
        $health[0].Extent.StartOffset | Should -BeLessThan $volume[0].Extent.StartOffset
        $volume[0].Extent.StartOffset | Should -BeLessThan $optimize[0].Extent.StartOffset
        $decision[0].Extent.StartOffset | Should -BeLessThan $optimize[0].Extent.StartOffset
    }
}

# ============================================================================
# Stops and removed steps (S-15, S-17)
# ============================================================================

Describe 'bin\optimize.ps1 syntax tree: stops and removed steps (S-15, S-17)' {
    It 'S-17 OP-9 no catch clause treats a PipelineStoppedException as an error: each catch-all names the stop, or a clause for the stop comes with it' {
        @(Get-CatchViolations $script:OptimizeScript) | Should -BeNullOrEmpty
    }

    It 'S-17 the file has catch clauses at all (the checker has something to check)' {
        @($script:Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CatchClauseAst] }, $true)).Count | Should -BeGreaterThan 0
    }

    It 'S-17 the checker for the catch clauses finds a mutant with a plain catch-all and accepts the ways to let the stop pass' {
        @(Get-CatchViolations (New-Mutant $script:OptimizeScript "try { 1 } catch { 2 }")).Count | Should -Be ($script:CatchBase + 1)
        @(Get-CatchViolations (New-Mutant $script:OptimizeScript "try { 1 } catch [System.Management.Automation.PipelineStoppedException] { throw } catch { 2 }")).Count | Should -Be $script:CatchBase
        @(Get-CatchViolations (New-Mutant $script:OptimizeScript "try { 1 } catch { if (`$_.Exception -is [System.Management.Automation.PipelineStoppedException]) { throw }; 2 }")).Count | Should -Be $script:CatchBase
        @(Get-CatchViolations (New-Mutant $script:OptimizeScript "try { 1 } catch [System.IO.IOException] { 2 }")).Count | Should -Be $script:CatchBase
    }

    It 'S-17 Read-SwOptimizeAnswer names the stop in its catch clause or has a clause for it' {
        $function = Get-Function 'Read-SwOptimizeAnswer'
        $function.Extent.Text | Should -Match 'PipelineStoppedException'
    }

    It 'S-15 no text in the file names a removed step: <Word>' -ForEach @($script:RemovedWords | ForEach-Object { @{ Word = $_ } }) {
        $strings = @(Get-StringConstants $script:Ast)
        $hits = @($strings | Where-Object {
            if ($Word -ceq 'DNS' -or $Word -ceq 'ARP') { [regex]::IsMatch($_, '\b' + $Word + '\b') }
            else { $_.IndexOf($Word, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }
        })
        $hits.Count | Should -Be 0
    }

    It 'S-15 no command of a removed step: DNS and ARP cache, Winsock, network reset, caches, services' {
        @(Get-NamedIn $script:Ast @('Clear-DnsClientCache', 'ipconfig', 'netsh', 'arp', 'wsreset', 'wsreset.exe', 'Get-Service', 'Restart-Service', 'Stop-Service', 'Start-Service', 'Remove-Item')).Count | Should -Be 0
    }

    It 'S-15 the text of the file has no phrase that claims an unchecked result: System image is healthy, No restart pending, never optimized' {
        $strings = @(Get-StringConstants $script:Ast)
        foreach ($phrase in 'System image is healthy', 'No restart pending', 'never optimized') {
            @($strings | Where-Object { $_.IndexOf($phrase, [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count | Should -Be 0
        }
    }
}
