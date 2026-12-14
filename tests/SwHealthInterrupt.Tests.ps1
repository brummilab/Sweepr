# Sweepr - tests for the interruption of the data functions of lib\core\health.ps1 (Ctrl+C): a PipelineStoppedException from
# any query always passes through; no data function turns it into "not measured", and the job function still stops and removes
# its job.
#
# The rule numbers in the test names (HE-, OP-, S-) number the rules and the safety invariants of the system state behavior and
# the command; each rule and invariant has at least one test. The other test files of the module are SwHealthLoad,
# SwHealthDisks, SwHealthData, SwHealthStartup, SwHealthReport and SwHealthAst.
#
# A PipelineStoppedException cannot be caught in the runspace of the test: it ends the pipeline there. Each case therefore runs
# in a second runspace of the process (Invoke-Isolated). The code runs there with stand-in functions for the seams, which write
# their events to a shared list; the marker END is written after the call, so a call that returned normally has the marker and a
# call that was stopped does not. Nothing real is queried.
#
# Platform notes:
#   - No test needs real Windows. A real Ctrl+C is not tested here.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:PseCases = @(
        @{ Name = 'Get-SwDiskInfo when the list of drives is interrupted'; Call = 'Get-SwDiskInfo'; Stubs = 'cim-first'; Events = @('cim:Win32_LogicalDisk') }
        @{ Name = 'Get-SwDiskInfo when the query for the partition is interrupted'; Call = 'Get-SwDiskInfo'; Stubs = 'cim-partition'; Events = @('cim:MSFT_Partition') }
        @{ Name = 'Get-SwDiskInfo when the query for the disk is interrupted'; Call = 'Get-SwDiskInfo'; Stubs = 'cim-disk'; Events = @('cim:MSFT_Disk') }
        @{ Name = 'Get-SwDiskInfo when the query for the physical disks is interrupted'; Call = 'Get-SwDiskInfo'; Stubs = 'cim-physical'; Events = @('cim:MSFT_PhysicalDisk') }
        @{ Name = 'Get-SwDiskInfo when the query for the volumes is interrupted'; Call = 'Get-SwDiskInfo'; Stubs = 'cim-volume'; Events = @('cim:Win32_Volume') }
        @{ Name = 'Get-SwDiskInfo when the read of the optimization statistics is interrupted'; Call = 'Get-SwDiskInfo'; Stubs = 'reg-statistics'; Events = @('reg:SOFTWARE\Microsoft\Dfrg\Statistics') }
        @{ Name = 'Get-SwVolumeHealth when the query is interrupted'; Call = "Get-SwVolumeHealth -DriveLetter 'C'"; Stubs = 'cim-first'; Events = @('cim:MSFT_Volume') }
        @{ Name = 'Get-SwMemoryInfo when the query is interrupted'; Call = 'Get-SwMemoryInfo'; Stubs = 'cim-first'; Events = @('cim:Win32_OperatingSystem') }
        @{ Name = 'Get-SwUptimeInfo when the query is interrupted'; Call = 'Get-SwUptimeInfo'; Stubs = 'cim-first'; Events = @('cim:Win32_OperatingSystem') }
        @{ Name = 'Get-SwUpdateInfo when the query is interrupted'; Call = 'Get-SwUpdateInfo'; Stubs = 'cim-first'; Events = @('cim:Win32_QuickFixEngineering') }
        @{ Name = 'Get-SwRebootInfo when a key read is interrupted'; Call = 'Get-SwRebootInfo'; Stubs = 'reg-first'; Events = @('reg:') }
        @{ Name = 'Get-SwStartupInfo when a key read is interrupted'; Call = 'Get-SwStartupInfo'; Stubs = 'reg-first'; Events = @('reg:') }
        @{ Name = 'Get-SwStartupInfo when the read of a startup folder is interrupted'; Call = 'Get-SwStartupInfo'; Stubs = 'folder'; Events = @('folder:') }
        @{ Name = 'Get-SwPendingUpdates when the job is interrupted'; Call = 'Get-SwPendingUpdates'; Stubs = 'job'; Events = @('job') }
        @{ Name = 'Get-SwImageHealth when the job is interrupted'; Call = 'Get-SwImageHealth'; Stubs = 'job'; Events = @('job') }
        @{ Name = 'Get-SwPowerState when the query for batteries is interrupted'; Call = 'Get-SwPowerState'; Stubs = 'cim-first'; Events = @('cim:Win32_Battery') }
        @{ Name = 'Get-SwPowerState when the read of the power line is interrupted'; Call = 'Get-SwPowerState'; Stubs = 'power-line'; Events = @('power-line') }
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

    $script:Pse = $script:PseText
    # Stand-in functions for the seams; the answer of the first and every later call is defined by the kind of the case.
    $script:StubKinds = @{
        'cim-first' = @"
function Invoke-SwCimQuery { param([string]`$ClassName, [string]`$Namespace, [string]`$Filter, [int]`$TimeoutSeconds) `$Shared.Add('cim:' + `$ClassName); throw $script:Pse }
function Get-SwSystemPowerStatus { [pscustomobject]@{ PowerLineStatus = 'Online'; NoSystemBattery = `$true } }
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$null }
"@
        'cim-partition' = @"
function Invoke-SwCimQuery {
    param([string]`$ClassName, [string]`$Namespace, [string]`$Filter, [int]`$TimeoutSeconds)
    `$Shared.Add('cim:' + `$ClassName)
    if (`$ClassName -eq 'Win32_LogicalDisk') { return @([pscustomobject]@{ DeviceID = 'C:'; VolumeName = 'System'; FileSystem = 'NTFS'; Size = 1000; FreeSpace = 500; DriveType = 3 }) }
    if (`$ClassName -eq 'MSFT_Partition') { throw $script:Pse }
    @()
}
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$null }
"@
        'cim-disk' = @"
function Invoke-SwCimQuery {
    param([string]`$ClassName, [string]`$Namespace, [string]`$Filter, [int]`$TimeoutSeconds)
    `$Shared.Add('cim:' + `$ClassName)
    if (`$ClassName -eq 'Win32_LogicalDisk') { return @([pscustomobject]@{ DeviceID = 'C:'; VolumeName = 'System'; FileSystem = 'NTFS'; Size = 1000; FreeSpace = 500; DriveType = 3 }) }
    if (`$ClassName -eq 'MSFT_Partition') { return @([pscustomobject]@{ DriveLetter = 'C'; DiskNumber = 0 }) }
    if (`$ClassName -eq 'MSFT_Disk') { throw $script:Pse }
    @()
}
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$null }
"@
        'cim-physical' = @"
function Invoke-SwCimQuery {
    param([string]`$ClassName, [string]`$Namespace, [string]`$Filter, [int]`$TimeoutSeconds)
    `$Shared.Add('cim:' + `$ClassName)
    if (`$ClassName -eq 'Win32_LogicalDisk') { return @([pscustomobject]@{ DeviceID = 'C:'; VolumeName = 'System'; FileSystem = 'NTFS'; Size = 1000; FreeSpace = 500; DriveType = 3 }) }
    if (`$ClassName -eq 'MSFT_PhysicalDisk') { throw $script:Pse }
    @()
}
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$null }
"@
        'cim-volume' = @"
function Invoke-SwCimQuery {
    param([string]`$ClassName, [string]`$Namespace, [string]`$Filter, [int]`$TimeoutSeconds)
    `$Shared.Add('cim:' + `$ClassName)
    if (`$ClassName -eq 'Win32_LogicalDisk') { return @([pscustomobject]@{ DeviceID = 'C:'; VolumeName = 'System'; FileSystem = 'NTFS'; Size = 1000; FreeSpace = 500; DriveType = 3 }) }
    if (`$ClassName -eq 'Win32_Volume') { throw $script:Pse }
    @()
}
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$null }
"@
        'reg-statistics' = @"
function Invoke-SwCimQuery {
    param([string]`$ClassName, [string]`$Namespace, [string]`$Filter, [int]`$TimeoutSeconds)
    `$Shared.Add('cim:' + `$ClassName)
    if (`$ClassName -eq 'Win32_LogicalDisk') { return @([pscustomobject]@{ DeviceID = 'C:'; VolumeName = 'System'; FileSystem = 'NTFS'; Size = 1000; FreeSpace = 500; DriveType = 3 }) }
    if (`$ClassName -eq 'Win32_Volume') { return @([pscustomobject]@{ DriveLetter = 'C:'; DeviceID = '\\?\Volume{aaaaaaaa-1111-2222-3333-444444444444}\' }) }
    @()
}
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$Shared.Add('reg:' + `$Path); throw $script:Pse }
"@
        'reg-first' = @"
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$Shared.Add('reg:' + `$Path); throw $script:Pse }
function Get-SwFolderFiles { param([string]`$Path) [pscustomobject]@{ Exists = `$false; Files = @() } }
function Get-SwKnownFolder { param([string]`$Name) '' }
"@
        'folder' = @"
function Read-SwRegistryKey { param([string]`$Hive, [string]`$Path) `$null }
function Get-SwKnownFolder { param([string]`$Name) 'C:\Users\Example\Startup' }
function Get-SwFolderFiles { param([string]`$Path) `$Shared.Add('folder:' + `$Path); throw $script:Pse }
"@
        'job' = @"
function Invoke-SwBoundedJob { param([scriptblock]`$ScriptBlock, [int]`$TimeoutSeconds) `$Shared.Add('job'); throw $script:Pse }
"@
        'power-line' = @"
function Invoke-SwCimQuery { param([string]`$ClassName, [string]`$Namespace, [string]`$Filter, [int]`$TimeoutSeconds) `$Shared.Add('cim:' + `$ClassName); @() }
function Get-SwSystemPowerStatus { `$Shared.Add('power-line'); throw $script:Pse }
"@
    }
    # Runs the call in a second runspace with the stand-ins; gives State, Output, Errors and Events.
    function script:Invoke-Pse([string]$Stubs, [string]$Call) {
        $header = "param(`$Shared, `$Cfg)`nSet-StrictMode -Version Latest`n`$ErrorActionPreference = 'Stop'`n"
        $text = $header + (Get-LoadText @($script:HealthScript)) + $Stubs + "`n`$null = $Call`n`$Shared.Add('END')`n"
        $run = Invoke-Isolated -Script $text
        # A run that could not even start (the file does not load) is a failure of the test, never a stop.
        if ($run.State -cne 'Stopped' -and $run.State -cne 'Completed') { throw ('the run in the second runspace failed: ' + $run.State + ' ' + (@($run.Errors) -join '; ')) }
        $run
    }
}

AfterAll {
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

Describe 'the second runspace of these tests' {
    It 'HE-1 a script that is stopped has the state Stopped and runs nothing after the throw' {
        $run = Invoke-Isolated -Script ('param($Shared, $Cfg); $Shared.Add(''A''); throw ' + $script:Pse + '; $Shared.Add(''END'')')
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Be @('A')
    }

    It 'HE-1 a script that fails with a normal exception and catches it goes on to the end' {
        $run = Invoke-Isolated -Script 'param($Shared, $Cfg); try { throw ''boom'' } catch { $Shared.Add(''caught'') }; $Shared.Add(''END'')'
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Be @('caught', 'END')
    }
}

Describe 'the data functions when a query is interrupted' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'HE-1 OP-9 OP-10 <Name>: the stop passes through, and the function does not return' -ForEach $script:PseCases {
        $run = Invoke-Pse $script:StubKinds[$Stubs] $Call
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'END'
        $first = $Events[0]
        @($run.Events | Where-Object { $_.StartsWith($first, [System.StringComparison]::Ordinal) }).Count | Should -BeGreaterThan 0
    }

    It 'HE-1 OP-9 the same query with a normal exception is only "not measured", and the function returns: <Call>' -ForEach @(
        @{ Call = 'Get-SwMemoryInfo' }
        @{ Call = 'Get-SwUptimeInfo' }
        @{ Call = 'Get-SwUpdateInfo' }
        @{ Call = 'Get-SwDiskInfo' }
        @{ Call = "Get-SwVolumeHealth -DriveLetter 'C'" }
        @{ Call = 'Get-SwPowerState' }
    ) {
        $stubs = $script:StubKinds['cim-first'].Replace('throw ' + $script:Pse, "throw 'boom'")
        $run = Invoke-Pse $stubs $Call
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Contain 'END'
    }

    It 'HE-1 OP-9 a normal exception from a key read is only "not measured": Get-SwRebootInfo and Get-SwStartupInfo' -ForEach @(
        @{ Call = 'Get-SwRebootInfo' }
        @{ Call = 'Get-SwStartupInfo' }
    ) {
        $stubs = $script:StubKinds['reg-first'].Replace('throw ' + $script:Pse, "throw 'boom'")
        $run = Invoke-Pse $stubs $Call
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Contain 'END'
    }
}

Describe 'Get-SwHealth when a part is interrupted' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:HealthStubs = @"
function Test-SwAdmin { `$false }
function Get-SwHealthNow { [datetime]::new(2026, 12, 1, 10, 0, 0) }
function Get-SwDiskInfo { param(`$Now) `$Shared.Add('Disks'); [pscustomobject]@{ Measured = `$true; Reason = `$null } }
function Get-SwMemoryInfo { `$Shared.Add('Memory'); MEMORYBODY }
function Get-SwUptimeInfo { param(`$Now) `$Shared.Add('Uptime'); [pscustomobject]@{ Measured = `$true; Reason = `$null } }
function Get-SwUpdateInfo { param(`$Now) `$Shared.Add('Updates'); [pscustomobject]@{ Measured = `$true; Reason = `$null } }
function Get-SwPendingUpdates { `$Shared.Add('PendingUpdates'); [pscustomobject]@{ Measured = `$true; Reason = `$null } }
function Get-SwStartupInfo { `$Shared.Add('Startup'); [pscustomobject]@{ Measured = `$true; Reason = `$null } }
function Get-SwRebootInfo { `$Shared.Add('Reboot'); [pscustomobject]@{ Measured = `$true; Reason = `$null } }
"@
    }

    It 'HE-18 OP-9 a part that is interrupted stops Get-SwHealth: the parts before ran, the parts after did not, and nothing is "not measured"' {
        $stubs = $script:HealthStubs.Replace('MEMORYBODY', 'throw ' + $script:Pse)
        $run = Invoke-Pse $stubs 'Get-SwHealth -Now ([datetime]::new(2026, 12, 1, 10, 0, 0))'
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Be @('Disks', 'Memory')
    }

    It 'HE-18 the same part with a normal exception is only "not measured", and Get-SwHealth goes on to the end' {
        $stubs = $script:HealthStubs.Replace('MEMORYBODY', "throw 'boom'")
        $run = Invoke-Pse $stubs 'Get-SwHealth -Now ([datetime]::new(2026, 12, 1, 10, 0, 0))'
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Be @('Disks', 'Memory', 'Uptime', 'Updates', 'PendingUpdates', 'Startup', 'Reboot', 'END')
    }

    It 'HE-18 OP-8 a stop in the administrator query passes through' {
        $stubs = $script:HealthStubs.Replace('MEMORYBODY', '$null').Replace('function Test-SwAdmin { $false }', 'function Test-SwAdmin { throw ' + $script:Pse + ' }')
        $stubs | Should -Match 'Test-SwAdmin \{ throw'
        $run = Invoke-Pse $stubs 'Get-SwHealth -Now ([datetime]::new(2026, 12, 1, 10, 0, 0))'
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'END'
    }
}

Describe 'Invoke-SwBoundedJob when it is interrupted' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        # The job commands are plain functions of the second runspace; $Plan says where the stop happens.
        $script:JobStubs = @"
`$fake = [pscustomobject]@{ State = 'Running'; Id = 7 }
function Start-Job { [CmdletBinding()] param(`$ScriptBlock) `$Shared.Add('start'); START_BODY; `$fake }
function Wait-Job {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = `$true, Position = 0)]`$Job, `$Id, `$Name, `$Timeout, [switch]`$Any, [switch]`$Force)
    process { `$Shared.Add('wait'); WAIT_BODY }
}
function Receive-Job {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = `$true, Position = 0)]`$Job, `$Id, `$Name, [switch]`$Keep, [switch]`$Wait, [switch]`$AutoRemoveJob)
    process { `$Shared.Add('receive'); RECEIVE_BODY }
}
function Stop-Job {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = `$true, Position = 0)]`$Job, `$Id, `$Name, [switch]`$PassThru)
    process { `$Shared.Add('stop'); `$fake.State = 'Stopped' }
}
function Remove-Job {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = `$true, Position = 0)]`$Job, `$Id, `$Name, [switch]`$Force)
    process { `$Shared.Add('remove') }
}
"@
        $script:JobCall = 'Invoke-SwBoundedJob -ScriptBlock { 1 } -TimeoutSeconds 5'
    }

    It 'HE-13 OP-10 a stop while waiting stops the running job, removes it, and passes through' {
        $stubs = $script:JobStubs.Replace('START_BODY', '$null').Replace('WAIT_BODY', 'throw ' + $script:Pse).Replace('RECEIVE_BODY', '$null')
        $run = Invoke-Pse $stubs $script:JobCall
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Contain 'stop'
        @($run.Events) | Should -Contain 'remove'
        @($run.Events) | Should -Not -Contain 'receive'
        @($run.Events) | Should -Not -Contain 'END'
    }

    It 'HE-13 OP-10 a stop while reading a finished job removes it and passes through' {
        $stubs = $script:JobStubs.Replace('START_BODY', '$null').Replace('WAIT_BODY', '$fake.State = ''Completed''; $fake').Replace('RECEIVE_BODY', 'throw ' + $script:Pse)
        $run = Invoke-Pse $stubs $script:JobCall
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Contain 'remove'
        @($run.Events) | Should -Not -Contain 'END'
    }

    It 'HE-13 OP-10 a stop while starting the job passes through' {
        $stubs = $script:JobStubs.Replace('START_BODY', 'throw ' + $script:Pse).Replace('WAIT_BODY', '$null').Replace('RECEIVE_BODY', '$null')
        $run = Invoke-Pse $stubs $script:JobCall
        $run.State | Should -BeExactly 'Stopped'
        @($run.Events) | Should -Not -Contain 'END'
        @($run.Events) | Should -Not -Contain 'wait'
    }

    It 'HE-13 a normal exception while waiting is only an error result: the job is stopped and removed and the function returns' {
        $stubs = $script:JobStubs.Replace('START_BODY', '$null').Replace('WAIT_BODY', "throw 'wait failed'").Replace('RECEIVE_BODY', '$null')
        $run = Invoke-Pse $stubs $script:JobCall
        $run.State | Should -BeExactly 'Completed'
        @($run.Events) | Should -Contain 'remove'
        @($run.Events) | Should -Contain 'END'
    }
}
