# Sweepr - tests for the System File Checker part of the optimize command: Get-SwSfcPath, ConvertFrom-SwSfcBytes,
# Get-SwSfcVerdict, Invoke-SwSystemFileCheck (with its own temp file) and the command around it (OP-30 to OP-33, S-11, S-16).
#
# The rule numbers in the test names (OP-, S-) number the rules and the safety invariants of the optimize command's behavior;
# each rule and invariant has at least one test. The other optimize test files are SwOptimizeLoad, SwOptimizeMain,
# SwOptimizeStatus, SwOptimizeDrives, SwOptimizeReport, SwOptimizeImage, SwOptimizeActions, SwOptimizeSummary,
# SwOptimizeInterrupt and SwOptimizeAst.
#
# Seams used with Mock: Start-Process and Get-SwPlatformInfo for Invoke-SwSystemFileCheck (the real sfc.exe is never started);
# every seam of the command for the flows. The temp folder is a folder below the test drive (TEMP, TMP and TMPDIR are set).
#
# Platform notes:
#   - No test needs real Windows. The paths of sfc.exe are only built as text and never opened.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:GermanClean = 'Der Windows-Ressourcenschutz hat keine Integrit' + [char]0xE4 + 'tsverletzungen gefunden.'
    $script:PathCases = @(
        @{ Label = '64-bit process on 64-bit Windows'; Dir = 'C:\Windows\System32'; P64 = $true; O64 = $true; Expect = 'C:\Windows\System32\sfc.exe' }
        @{ Label = '32-bit process on 64-bit Windows'; Dir = 'C:\Windows\System32'; P64 = $false; O64 = $true; Expect = 'C:\Windows\Sysnative\sfc.exe' }
        @{ Label = '32-bit process on 64-bit Windows with the folder SysWOW64'; Dir = 'C:\Windows\SysWOW64'; P64 = $false; O64 = $true; Expect = 'C:\Windows\Sysnative\sfc.exe' }
        @{ Label = '32-bit process on 32-bit Windows'; Dir = 'C:\Windows\System32'; P64 = $false; O64 = $false; Expect = 'C:\Windows\System32\sfc.exe' }
        @{ Label = '64-bit process on 32-bit Windows'; Dir = 'C:\Windows\System32'; P64 = $true; O64 = $false; Expect = 'C:\Windows\System32\sfc.exe' }
        @{ Label = 'a folder with one trailing backslash'; Dir = 'C:\Windows\System32\'; P64 = $true; O64 = $true; Expect = 'C:\Windows\System32\sfc.exe' }
        @{ Label = 'a folder with several trailing backslashes'; Dir = 'C:\Windows\System32\\\'; P64 = $true; O64 = $true; Expect = 'C:\Windows\System32\sfc.exe' }
        @{ Label = 'a trailing backslash and a 32-bit process on 64-bit Windows'; Dir = 'C:\Windows\System32\'; P64 = $false; O64 = $true; Expect = 'C:\Windows\Sysnative\sfc.exe' }
        @{ Label = 'a lower-case drive letter'; Dir = 'c:\windows\system32'; P64 = $true; O64 = $true; Expect = 'c:\windows\system32\sfc.exe' }
        @{ Label = 'another drive'; Dir = 'D:\Win\System32'; P64 = $true; O64 = $true; Expect = 'D:\Win\System32\sfc.exe' }
        @{ Label = 'a drive that does not exist (the path is only built, never opened)'; Dir = 'Q:\Example\System32'; P64 = $true; O64 = $true; Expect = 'Q:\Example\System32\sfc.exe' }
    )
    $script:NoPathCases = @(
        @{ Label = 'an empty folder'; Dir = '' }
        @{ Label = 'a folder with spaces only'; Dir = '   ' }
        @{ Label = 'a Unix path'; Dir = '/usr/lib' }
        @{ Label = 'a relative path'; Dir = 'Windows\System32' }
        @{ Label = 'a drive without a folder'; Dir = 'C:\' }
        @{ Label = 'a drive with a colon only'; Dir = 'C:' }
        @{ Label = 'a drive letter and a colon, then forward slashes'; Dir = 'C:/Windows/System32' }
        @{ Label = 'a drive letter followed by a folder without a backslash'; Dir = 'C:Windows' }
        @{ Label = 'a digit as the drive letter'; Dir = '1:\Windows' }
        @{ Label = 'two letters before the colon'; Dir = 'CC:\Windows' }
        @{ Label = 'a network path'; Dir = '\\server\share\Windows' }
        @{ Label = 'an opening bracket'; Dir = 'C:\Win[1\System32' }
        @{ Label = 'a closing bracket'; Dir = 'C:\Win1]\System32' }
        @{ Label = 'brackets around a number'; Dir = 'C:\Win[1]\System32' }
        @{ Label = 'an asterisk'; Dir = 'C:\Win*\System32' }
        @{ Label = 'a question mark'; Dir = 'C:\Win?\System32' }
        @{ Label = 'a bracket in the last part'; Dir = 'C:\Windows\System[32]' }
    )
    $script:VerdictCases = @(
        @{ Label = 'a code of 5 with a repaired sentence'; Code = 5; Output = 'Windows Resource Protection found corrupt files and successfully repaired them.'; Expect = 'failedcode' }
        @{ Label = 'a code of 5 with a clean sentence'; Code = 5; Output = 'Windows Resource Protection did not find any integrity violations.'; Expect = 'failedcode' }
        @{ Label = 'a code of 1 with no text'; Code = 1; Output = ''; Expect = 'failedcode' }
        @{ Label = 'a code of -1 with no text'; Code = -1; Output = ''; Expect = 'failedcode' }
        @{ Label = 'a code of 2 with the not-performed sentence'; Code = 2; Output = 'Windows Resource Protection could not perform the requested operation.'; Expect = 'failedcode' }
        @{ Label = 'a code of 0 with the not-performed sentence'; Code = 0; Output = 'Windows Resource Protection could not perform the requested operation.'; Expect = 'notperformed' }
        @{ Label = 'a code of 0 with the clean sentence'; Code = 0; Output = 'Windows Resource Protection did not find any integrity violations.'; Expect = 'clean' }
        @{ Label = 'a code of 0 with the repaired sentence'; Code = 0; Output = 'Windows Resource Protection found corrupt files and successfully repaired them.'; Expect = 'repaired' }
        @{ Label = 'a code of 0 with the unrepaired sentence'; Code = 0; Output = 'Windows Resource Protection found corrupt files but was unable to fix some of them.'; Expect = 'unrepaired' }
        @{ Label = 'a code of 0 with no text'; Code = 0; Output = ''; Expect = 'unknown' }
        @{ Label = 'a code of 0 with a German clean sentence'; Code = 0; Output = $script:GermanClean; Expect = 'unknown' }
        @{ Label = 'a code of 0 with only a part of the clean sentence'; Code = 0; Output = 'did not find any integrity'; Expect = 'unknown' }
        @{ Label = 'a code of 0 with the clean sentence in capitals'; Code = 0; Output = 'WINDOWS RESOURCE PROTECTION DID NOT FIND ANY INTEGRITY VIOLATIONS.'; Expect = 'clean' }
        @{ Label = 'a code of 0 with the repaired sentence in lower case'; Code = 0; Output = 'windows resource protection found corrupt files and successfully repaired them.'; Expect = 'repaired' }
        @{ Label = 'a code of 0 with the clean sentence among other lines'; Code = 0; Output = ("Beginning system scan.`r`n`r`nWindows Resource Protection did not find any integrity violations.`r`n"); Expect = 'clean' }
        @{ Label = 'a code of 0 with the not-performed and the clean sentences'; Code = 0; Output = 'could not perform the requested operation. did not find any integrity violations.'; Expect = 'notperformed' }
        @{ Label = 'a code of 0 with the clean and the unrepaired sentences'; Code = 0; Output = 'did not find any integrity violations. found corrupt files but was unable to fix'; Expect = 'clean' }
        @{ Label = 'a code of 0 with the repaired and the unrepaired sentences'; Code = 0; Output = 'found corrupt files and successfully repaired. found corrupt files but was unable to fix'; Expect = 'repaired' }
    )
    # The flows of the command after the System File Checker ran: what the action gives, what is logged and how the run ends.
    $script:SfcFlows = @(
        @{ Label = 'a code of 5 and a repaired sentence'; Code = 5; Output = 'Windows Resource Protection found corrupt files and successfully repaired them.'; Action = 'FAILED'; Detail = 'sfc /scannow exit code 5'; Exit = 1; Problems = 0; Failed = $true }
        @{ Label = 'a code of 1 and no text'; Code = 1; Output = ''; Action = 'FAILED'; Detail = 'sfc /scannow exit code 1'; Exit = 1; Problems = 0; Failed = $true }
        @{ Label = 'a code of 0 and the not-performed sentence'; Code = 0; Output = 'Windows Resource Protection could not perform the requested operation.'; Action = 'FAILED'; Detail = 'sfc /scannow exit code 0: could not perform the requested operation'; Exit = 1; Problems = 0; Failed = $true }
        @{ Label = 'a code of 0 and the clean sentence'; Code = 0; Output = 'Windows Resource Protection did not find any integrity violations.'; Action = 'OPTIMIZED'; Detail = 'sfc /scannow exit code 0: no integrity violations'; Exit = 0; Problems = 0; Failed = $false }
        @{ Label = 'a code of 0 and the repaired sentence'; Code = 0; Output = 'Windows Resource Protection found corrupt files and successfully repaired them.'; Action = 'OPTIMIZED'; Detail = 'sfc /scannow exit code 0: repaired corrupt files'; Exit = 0; Problems = 0; Failed = $false }
        @{ Label = 'a code of 0 and the unrepaired sentence'; Code = 0; Output = 'Windows Resource Protection found corrupt files but was unable to fix some of them.'; Action = 'FAILED'; Detail = 'sfc /scannow exit code 0: found corrupt files it could not repair'; Exit = 0; Problems = 1; Failed = $false }
        @{ Label = 'a code of 0 and a German sentence'; Code = 0; Output = $script:GermanClean; Action = 'UNVERIFIED'; Detail = 'sfc /scannow exit code 0: result not recognized, see CBS.log'; Exit = 0; Problems = 0; Failed = $false }
        @{ Label = 'a code of 0 and no text'; Code = 0; Output = ''; Action = 'UNVERIFIED'; Detail = 'sfc /scannow exit code 0: result not recognized, see CBS.log'; Exit = 0; Problems = 0; Failed = $false }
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

    $script:GermanClean = 'Der Windows-Ressourcenschutz hat keine Integrit' + [char]0xE4 + 'tsverletzungen gefunden.'
    $script:CleanText = 'Windows Resource Protection did not find any integrity violations.'

    function script:Get-Bytes([int[]]$Values) { [byte[]]@($Values) }
    function script:Get-Utf16Bytes([string]$Text, [bool]$Bom = $false) {
        $body = [System.Text.Encoding]::Unicode.GetBytes($Text)
        if ($Bom) { return [byte[]](@(0xFF, 0xFE) + @($body)) }
        $body
    }

    # ---- the real action with its seams replaced ------------------------------------------------------

    # A temp folder below the test drive for the case; TEMP, TMP and TMPDIR point to it.
    function script:Use-TempArea([string]$Name = 'tmp') {
        $script:TempDir = New-Dir (P $script:Work $Name)
        Set-Env 'TEMP' $script:TempDir
        Set-Env 'TMP' $script:TempDir
        Set-Env 'TMPDIR' $script:TempDir
    }
    function script:Use-ActionCase {
        Initialize-Case
        $script:SweeprDryRunMode = $false
        $script:PlatformDir = 'C:\Windows\System32'
        $script:PlatformCalls = 0
        $script:SpCalls = [System.Collections.Generic.List[object]]::new()
        $script:SpBytes = (Get-Utf16Bytes $script:CleanText)
        $script:SpThrow = $null
        $script:SpHook = $null
        $script:SpProcess = [pscustomobject]@{ ExitCode = 0 }
        $script:SpNoProcess = $false
        Mock Get-SwPlatformInfo { $script:PlatformCalls++; [pscustomobject]@{ SystemDirectory = $script:PlatformDir; Is64BitProcess = $true; Is64BitOs = $true } }
        Mock Write-SwOperation { $script:Ops.Add([pscustomobject]@{ Action = [string]$PesterBoundParameters['Action']; Path = [string]$PesterBoundParameters['Path']; Detail = [string]$PesterBoundParameters['Detail'] }) }
        Mock Start-SwSpinner { }
        Mock Stop-SwSpinner { }
        Mock Start-Process {
            $file = ''
            if ($PesterBoundParameters.ContainsKey('RedirectStandardOutput')) { $file = [string]$PesterBoundParameters['RedirectStandardOutput'] }
            $existed = $false
            $length = -1
            if ($file.Length -gt 0 -and [System.IO.File]::Exists($file)) { $existed = $true; $length = ([System.IO.FileInfo]::new($file)).Length }
            $script:SpCalls.Add([pscustomobject]@{
                Keys = @($PesterBoundParameters.Keys | Sort-Object)
                FilePath = [string]$PesterBoundParameters['FilePath']
                Arguments = (@($PesterBoundParameters['ArgumentList'] | ForEach-Object { [string]$_ }) -join ' ')
                Redirect = $file
                Existed = $existed
                Length = $length
                Wait = [bool]$PesterBoundParameters['Wait']
                PassThru = [bool]$PesterBoundParameters['PassThru']
                NoNewWindow = [bool]$PesterBoundParameters['NoNewWindow']
                ErrorAction = [string]$PesterBoundParameters['ErrorAction']
            })
            if ($null -ne $script:SpThrow) { throw $script:SpThrow }
            if ($null -ne $script:SpHook) { & $script:SpHook $file }
            elseif ($null -ne $script:SpBytes) { [System.IO.File]::WriteAllBytes($file, $script:SpBytes) }
            if (-not $script:SpNoProcess) { $script:SpProcess }
        }
    }
    function script:Invoke-Sfc { @(Invoke-SwSystemFileCheck) }
    function script:Get-TempNames { Get-Names $script:TempDir }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Get-SwSfcPath (OP-31)
# ============================================================================

Describe 'Get-SwSfcPath' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-31 gives <Expect> for <Label>' -ForEach $script:PathCases {
        $result = Get-SwSfcPath -SystemDirectory $Dir -Is64BitProcess $P64 -Is64BitOs $O64
        $result | Should -BeOfType [string]
        $result | Should -BeExactly $Expect
    }

    It 'OP-31 gives nothing for <Label>' -ForEach $script:NoPathCases {
        $result = Get-SwSfcPath -SystemDirectory $Dir -Is64BitProcess $true -Is64BitOs $true
        $result | Should -BeNullOrEmpty
    }

    It 'OP-31 gives nothing for <Label>, also in a 32-bit process on 64-bit Windows' -ForEach $script:NoPathCases {
        $result = Get-SwSfcPath -SystemDirectory $Dir -Is64BitProcess $false -Is64BitOs $true
        $result | Should -BeNullOrEmpty
    }

    It 'OP-31 never throws, also for a value that is nothing like a path' -ForEach @(
        @{ Dir = '' }
        @{ Dir = 'C:\Win[1' }
        @{ Dir = ('C:\' + ('a' * 300)) }
        @{ Dir = "C:\Win`tdows" }
    ) {
        { Get-SwSfcPath -SystemDirectory $Dir -Is64BitProcess $false -Is64BitOs $true } | Should -Not -Throw
    }

    It 'OP-31 gives one value that does not depend on the file system: no call of a cmdlet that reads it' {
        Mock Test-Path { throw 'the file system is not read' }
        Mock Get-Item { throw 'the file system is not read' }
        Mock Resolve-Path { throw 'the file system is not read' }
        $result = @(Get-SwSfcPath -SystemDirectory 'Q:\Example\System32' -Is64BitProcess $true -Is64BitOs $true)
        $result.Count | Should -Be 1
        $result[0] | Should -BeExactly 'Q:\Example\System32\sfc.exe'
    }
}

# ============================================================================
# ConvertFrom-SwSfcBytes (OP-31)
# ============================================================================

Describe 'ConvertFrom-SwSfcBytes' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-31 reads UTF-16LE without a byte order mark: the sentence of a clean run' {
        $text = 'Windows Resource Protection did not find any integrity violations.'
        $result = ConvertFrom-SwSfcBytes -Bytes (Get-Utf16Bytes $text)
        $result | Should -BeOfType [string]
        $result | Should -BeExactly $text
    }

    It 'OP-31 reads UTF-16LE with a byte order mark and leaves the two bytes out' {
        $result = ConvertFrom-SwSfcBytes -Bytes (Get-Utf16Bytes 'Beginning system scan.' $true)
        $result | Should -BeExactly 'Beginning system scan.'
    }

    It 'OP-31 reads the bytes 41 42 43 as UTF-8: ABC' {
        ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0x41, 0x42, 0x43) | Should -BeExactly 'ABC'
    }

    It 'OP-31 reads the bytes 41 00 as UTF-16LE: A' {
        ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0x41, 0x00) | Should -BeExactly 'A'
    }

    It 'OP-31 reads text as UTF-16LE when only one byte with an odd index is 00' {
        $result = ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0x41, 0x00, 0x42, 0x43)
        $result | Should -BeExactly ('A' + [string][char]0x4342)
    }

    It 'OP-31 reads text as UTF-8 when only bytes with an even index are 00' {
        $result = ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0x00, 0x41, 0x00, 0x42)
        $result | Should -BeExactly 'AB'
    }

    It 'OP-31 reads UTF-8 text with a character beyond ASCII' {
        $text = 'Integrit' + [char]0xE4 + 't'
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
        ConvertFrom-SwSfcBytes -Bytes $bytes | Should -BeExactly $text
    }

    It 'OP-31 reads UTF-16LE text with a character beyond ASCII' {
        $text = 'Integrit' + [char]0xE4 + 'tsverletzungen'
        ConvertFrom-SwSfcBytes -Bytes (Get-Utf16Bytes $text) | Should -BeExactly $text
    }

    It 'OP-31 removes every character U+0000 from UTF-8 text' {
        ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0x41, 0x42, 0x00, 0x43) | Should -BeExactly 'ABC'
    }

    It 'OP-31 removes every character U+0000 from UTF-16LE text' {
        $text = 'AB' + [char]0 + 'C'
        ConvertFrom-SwSfcBytes -Bytes (Get-Utf16Bytes $text) | Should -BeExactly 'ABC'
    }

    It 'OP-31 keeps line breaks' {
        $text = "Line one`r`nLine two`r`n"
        ConvertFrom-SwSfcBytes -Bytes (Get-Utf16Bytes $text) | Should -BeExactly $text
    }

    It 'OP-31 gives an empty text for no bytes' {
        $result = ConvertFrom-SwSfcBytes -Bytes ([byte[]]@())
        $result | Should -BeOfType [string]
        $result | Should -BeExactly ''
    }

    It 'OP-31 gives an empty text for missing bytes' {
        $result = ConvertFrom-SwSfcBytes -Bytes $null
        $result | Should -BeExactly ''
    }

    It 'OP-31 gives an empty text for a byte order mark alone' {
        ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0xFF, 0xFE) | Should -BeExactly ''
    }

    It 'OP-31 never throws, also for bytes that are not valid text' {
        { ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0xFF, 0xFF, 0xFF, 0x00, 0xD8) } | Should -Not -Throw
        { ConvertFrom-SwSfcBytes -Bytes (Get-Bytes 0xC3) } | Should -Not -Throw
    }
}

# ============================================================================
# Get-SwSfcVerdict (OP-32)
# ============================================================================

Describe 'Get-SwSfcVerdict' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'OP-32 gives <Expect> for <Label>' -ForEach $script:VerdictCases {
        $result = @(Get-SwSfcVerdict -ExitCode $Code -Text $Output)
        $result.Count | Should -Be 1
        $result[0] | Should -BeOfType [string]
        $result[0] | Should -BeExactly $Expect
    }

    It 'OP-32 gives unknown for a text that is not given at all, with the code 0' {
        Get-SwSfcVerdict -ExitCode 0 -Text '' | Should -BeExactly 'unknown'
    }

    It 'OP-32 never throws for a very large or very small code' -ForEach @(
        @{ Code = 2147483647 }
        @{ Code = -2147483648 }
    ) {
        { Get-SwSfcVerdict -ExitCode $Code -Text 'x' } | Should -Not -Throw
        Get-SwSfcVerdict -ExitCode $Code -Text 'did not find any integrity violations' | Should -BeExactly 'failedcode'
    }
}

# ============================================================================
# Invoke-SwSystemFileCheck (OP-31, S-16)
# ============================================================================

Describe 'Invoke-SwSystemFileCheck' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Use-ActionCase
        Use-TempArea
    }
    AfterEach { Stop-Case }

    It 'OP-31 a run gives one object with Started true, the exit code, the decoded text and no reason' {
        $out = @(Invoke-Sfc)
        $out.Count | Should -Be 1
        $out[0].Started | Should -BeTrue
        $out[0].Started | Should -BeOfType [bool]
        $out[0].ExitCode | Should -Be 0
        $out[0].ExitCode | Should -BeOfType [int]
        $out[0].Text | Should -BeExactly $script:CleanText
        $out[0].Reason | Should -BeNullOrEmpty
    }

    It 'OP-31 starts sfc.exe with exactly one call of Start-Process, with the path from the platform and the arguments of the rule' {
        $null = Invoke-Sfc
        Should -Invoke Start-Process -Times 1 -Exactly
        $call = $script:SpCalls[0]
        $call.FilePath | Should -BeExactly 'C:\Windows\System32\sfc.exe'
        $call.Arguments | Should -BeExactly '/scannow'
        $call.Wait | Should -BeTrue
        $call.PassThru | Should -BeTrue
        $call.NoNewWindow | Should -BeTrue
        $call.ErrorAction | Should -Be 'Stop'
    }

    It 'OP-31 the call of Start-Process has exactly the parameters of the rule: the standard input is not redirected, and nothing else is added' {
        $null = Invoke-Sfc
        ($script:SpCalls[0].Keys -join ',') | Should -BeExactly 'ArgumentList,ErrorAction,FilePath,NoNewWindow,PassThru,RedirectStandardOutput,Wait'
    }

    It 'OP-31 a 32-bit process on 64-bit Windows starts the path with Sysnative' {
        Mock Get-SwPlatformInfo { [pscustomobject]@{ SystemDirectory = 'C:\Windows\SysWOW64'; Is64BitProcess = $false; Is64BitOs = $true } }
        $null = Invoke-Sfc
        $script:SpCalls[0].FilePath | Should -BeExactly 'C:\Windows\Sysnative\sfc.exe'
    }

    It 'OP-31 the output goes to a new file in the temp folder: it exists and is empty when the process starts, and its name is not a fixed name' {
        $null = Invoke-Sfc
        $call = $script:SpCalls[0]
        $call.Existed | Should -BeTrue
        $call.Length | Should -Be 0
        [System.IO.Path]::GetDirectoryName($call.Redirect) | Should -BeExactly $script:TempDir
        [System.IO.Path]::GetFileName($call.Redirect) | Should -Not -BeExactly 'sfc_output.txt'
    }

    It 'OP-31 two runs use two different files' {
        $null = Invoke-Sfc
        $null = Invoke-Sfc
        $script:SpCalls.Count | Should -Be 2
        $script:SpCalls[0].Redirect | Should -Not -BeExactly $script:SpCalls[1].Redirect
    }

    It 'OP-31 the file is removed after a run, and the temp folder holds what it held before' {
        $null = New-Text (P $script:TempDir 'other.txt') 'keep'
        $before = Get-TempNames
        $null = Invoke-Sfc
        (Get-TempNames) | Should -Be $before
    }

    It 'OP-31 a file named sfc_output.txt that was there before is neither used nor changed nor removed' {
        $existing = New-Text (P $script:TempDir 'sfc_output.txt') 'earlier content'
        $null = Invoke-Sfc
        [System.IO.File]::Exists($existing) | Should -BeTrue
        (Get-FileText $existing) | Should -BeExactly 'earlier content'
        $script:SpCalls[0].Redirect | Should -Not -BeExactly $existing
    }

    It 'OP-31 a failing Start-Process: the function throws with the message, and the file is removed' {
        $existing = New-Text (P $script:TempDir 'sfc_output.txt') 'earlier content'
        $before = Get-TempNames
        $script:SpThrow = 'access denied'
        { Invoke-SwSystemFileCheck } | Should -Throw '*access denied*'
        $script:SpCalls[0].Existed | Should -BeTrue
        (Get-TempNames) | Should -Be $before
        (Get-FileText $existing) | Should -BeExactly 'earlier content'
    }

    It 'OP-31 gives the exit code of the process: <Code>' -ForEach @(
        @{ Code = 0 }
        @{ Code = 1 }
        @{ Code = 5 }
        @{ Code = 255 }
    ) {
        $script:SpProcess = [pscustomobject]@{ ExitCode = $Code }
        $out = @(Invoke-Sfc)
        $out[0].ExitCode | Should -Be $Code
        $out[0].Started | Should -BeTrue
    }

    It 'OP-31 gives the code -1 when the process object has no exit code, or the code is not a number, or there is no process object' -ForEach @(
        @{ Label = 'no ExitCode'; Process = [pscustomobject]@{ Id = 1 }; None = $false }
        @{ Label = 'an ExitCode of $null'; Process = [pscustomobject]@{ ExitCode = $null }; None = $false }
        @{ Label = 'an ExitCode that is text'; Process = [pscustomobject]@{ ExitCode = 'abc' }; None = $false }
        @{ Label = 'no process object'; Process = $null; None = $true }
    ) {
        $script:SpProcess = $Process
        $script:SpNoProcess = $None
        $out = @(Invoke-Sfc)
        $out.Count | Should -Be 1
        $out[0].ExitCode | Should -Be -1
        $out[0].Started | Should -BeTrue
    }

    It 'OP-31 decodes the output as UTF-16LE with a byte order mark' {
        $script:SpBytes = (Get-Utf16Bytes 'Beginning system scan.' $true)
        (Invoke-Sfc)[0].Text | Should -BeExactly 'Beginning system scan.'
    }

    It 'OP-31 decodes the output as UTF-8' {
        $script:SpBytes = [System.Text.Encoding]::UTF8.GetBytes('Beginning system scan.')
        (Invoke-Sfc)[0].Text | Should -BeExactly 'Beginning system scan.'
    }

    It 'OP-31 an output that is empty gives an empty text, not a failure' {
        $script:SpBytes = [byte[]]@()
        $out = @(Invoke-Sfc)
        $out[0].Started | Should -BeTrue
        $out[0].Text | Should -BeExactly ''
    }

    It 'OP-31 does not write a log line itself' {
        $null = Invoke-Sfc
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }

    It 'OP-31 an unknown sfc.exe path (<Label>) throws sfc.exe path unknown, before a file is created and before sfc.exe is started' -ForEach @(
        @{ Label = 'an empty system folder'; Dir = '' }
        @{ Label = 'a Unix path'; Dir = '/usr/lib' }
        @{ Label = 'brackets in the folder'; Dir = 'C:\Win[1]\System32' }
    ) {
        $script:PlatformDir = $Dir
        $before = Get-TempNames
        { Invoke-SwSystemFileCheck } | Should -Throw '*sfc.exe path unknown*'
        Should -Invoke Start-Process -Times 0 -Exactly
        (Get-TempNames) | Should -Be $before
    }

    It 'OP-31 a temp path with <Character> does not start sfc.exe: Started false with a reason, nothing is left in the folder' -ForEach @(
        @{ Character = '[' ; Folder = 't[x' }
        @{ Character = ']'; Folder = 't]x' }
        @{ Character = '[ and ]'; Folder = 't[x]' }
    ) {
        $script:TempDir = New-Dir (P $script:Work $Folder)
        Set-Env 'TEMP' $script:TempDir
        Set-Env 'TMP' $script:TempDir
        Set-Env 'TMPDIR' $script:TempDir
        $before = Get-TempNames
        $out = @(Invoke-Sfc)
        $out.Count | Should -Be 1
        $out[0].Started | Should -BeFalse
        $out[0].Started | Should -BeOfType [bool]
        $out[0].Reason | Should -Not -BeNullOrEmpty
        $out[0].ExitCode | Should -BeNullOrEmpty
        Should -Invoke Start-Process -Times 0 -Exactly
        (Get-TempNames) | Should -Be $before
    }

    It 'OP-31 a temp path with <Character> does not start sfc.exe (a file name that Windows does not allow, so not on Windows)' -ForEach @(
        @{ Character = '*'; Folder = 't*x' }
        @{ Character = '?'; Folder = 't?x' }
    ) {
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'Windows does not allow this character in a folder name'; return }
        $script:TempDir = New-Dir (P $script:Work $Folder)
        Set-Env 'TEMP' $script:TempDir
        Set-Env 'TMP' $script:TempDir
        Set-Env 'TMPDIR' $script:TempDir
        $out = @(Invoke-Sfc)
        $out[0].Started | Should -BeFalse
        Should -Invoke Start-Process -Times 0 -Exactly
        @(Get-TempNames).Count | Should -Be 0
    }

    It 'S-16 a temp path with brackets is not an error: nothing is thrown' {
        $script:TempDir = New-Dir (P $script:Work 't[x]')
        Set-Env 'TEMP' $script:TempDir
        Set-Env 'TMP' $script:TempDir
        Set-Env 'TMPDIR' $script:TempDir
        { Invoke-SwSystemFileCheck } | Should -Not -Throw
    }

    It 'OP-3 a dry-run state that is not exactly false throws dry run: not started, before anything else: <Label>' -ForEach @(
        @{ Label = 'the state is true'; Value = $true }
        @{ Label = 'the state is $null'; Value = $null }
    ) {
        $script:SweeprDryRunMode = $Value
        $before = Get-TempNames
        { Invoke-SwSystemFileCheck } | Should -Throw '*dry run: not started*'
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Get-SwPlatformInfo -Times 0 -Exactly
        (Get-TempNames) | Should -Be $before
    }

    It 'OP-3 a dry-run test that does not give exactly false throws dry run: not started: <Label>' -ForEach @(
        @{ Label = 'it gives $null'; Block = { $null } }
        @{ Label = 'it gives 0'; Block = { 0 } }
        @{ Label = 'it gives the text False'; Block = { 'False' } }
        @{ Label = 'it gives true'; Block = { $true } }
        @{ Label = 'it throws'; Block = { throw 'state unreadable' } }
    ) {
        $script:ModeBlock = $Block
        Mock Test-SwDryRunMode { & $script:ModeBlock }
        { Invoke-SwSystemFileCheck } | Should -Throw '*dry run: not started*'
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Get-SwPlatformInfo -Times 0 -Exactly
    }

    It 'OP-3 a dry-run test that gives exactly false lets the action run' {
        Mock Test-SwDryRunMode { $false }
        $out = @(Invoke-Sfc)
        $out[0].Started | Should -BeTrue
        Should -Invoke Start-Process -Times 1 -Exactly
    }

    It 'S-11 a temp file that was replaced by a link while sfc.exe ran: the target of the link is not deleted and not changed' {
        $bait = New-Text (P $script:Work 'bait.txt') 'bait content'
        $script:SpHook = {
            param($file)
            [System.IO.File]::Delete($file)
            $null = New-TestLink $file $script:BaitPath
        }
        $script:BaitPath = $bait
        $null = Invoke-Sfc
        [System.IO.File]::Exists($bait) | Should -BeTrue
        (Get-FileText $bait) | Should -BeExactly 'bait content'
    }

    It 'S-11 a link in place of the temp file is not followed: nothing is written into the target' {
        $bait = New-Text (P $script:Work 'bait2.txt') 'bait content'
        $script:BaitPath = $bait
        $script:SpHook = {
            param($file)
            [System.IO.File]::Delete($file)
            $null = New-TestLink $file $script:BaitPath
        }
        $null = Invoke-Sfc
        (Get-FileText $bait) | Should -BeExactly 'bait content'
        [System.IO.FileInfo]::new($bait).Length | Should -Be 12
    }
}

# ============================================================================
# The command: the System File Checker flows (OP-30, OP-32, OP-33)
# ============================================================================

Describe 'the section System files' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RunCase
        $script:SfcAnswer = $true
    }
    AfterEach { Stop-Case }

    It 'OP-30 after a yes the command calls Invoke-SwSystemFileCheck once, with the spinner started before it, and the dry-run state off' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Invoke-SwSystemFileCheck -Times 1 -Exactly
        $script:SfcCalls[0].DryMode | Should -BeFalse
        $sfc = Get-Index 'sfc'
        $before = @(0..($sfc - 1) | Where-Object { $script:Timeline[$_].StartsWith('spinner-start', [System.StringComparison]::Ordinal) -and $_ -gt (Get-Index 'section:System files') })
        $before.Count | Should -BeGreaterThan 0
    }

    It 'OP-3 the dry-run state is set off immediately before Invoke-SwSystemFileCheck and on again immediately after it' {
        $null = Invoke-Run -DryRun $false
        $sfc = Get-Index 'sfc'
        $script:Timeline[$sfc - 1] | Should -BeExactly 'set:False'
        $script:Timeline[$sfc + 1] | Should -BeExactly 'set:True'
        $script:SweeprDryRunMode | Should -BeTrue
    }

    It 'OP-30 a preview does not start the System File Checker and writes no log' {
        $result = Invoke-Run -DryRun $true
        $result | Should -Be 0
        Should -Invoke Invoke-SwSystemFileCheck -Times 0 -Exactly
        Should -Invoke Write-SwOperation -Times 0 -Exactly
    }

    It 'OP-32 after <Label> the command logs <Action> with the path System files and the detail <Detail>' -ForEach $script:SfcFlows {
        $script:SfcResult = @{ Started = $true; ExitCode = $Code; Text = $Output; Reason = $null }
        $null = Invoke-Run -DryRun $false
        $ops = @(Get-Ops | Where-Object { $_.Path -ceq 'System files' })
        $ops.Count | Should -Be 1
        $ops[0].Action | Should -BeExactly $Action
        $ops[0].Detail | Should -BeExactly $Detail
    }

    It 'OP-32 after <Label> the run ends with <Exit>, the count is <Problems> and the summary has Failed: system files only when the step is aborted (<Failed>)' -ForEach $script:SfcFlows {
        $script:SfcResult = @{ Started = $true; ExitCode = $Code; Text = $Output; Reason = $null }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be $Exit
        $frame = Get-FrameText
        $frame | Should -Match ('Problems found: ' + $Problems + '(?!\d)')
        if ($Failed) { $frame | Should -Match 'Failed: .*system files' }
        else { $frame | Should -Not -Match 'Failed:' }
    }

    It 'OP-32 a result that is clean shows a success line and no error line from the check' {
        $null = Invoke-Run -DryRun $false
        @(Get-LogLines 'SUCCESS' | Where-Object { $_ -match '(?i)(integrity|system files|clean|no )' }).Count | Should -BeGreaterThan 0
        @(Get-LogLines 'ERROR').Count | Should -Be 0
    }

    It 'OP-32 a repaired result shows a line that says repaired' {
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = 'Windows Resource Protection found corrupt files and successfully repaired them.'; Reason = $null }
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System files') | Should -Match '(?i)repaired'
    }

    It 'OP-32 a code other than 0 shows an error line with the code and CBS.log, and no line that says repaired, even when the text says so' {
        $script:SfcResult = @{ Started = $true; ExitCode = 5; Text = 'Windows Resource Protection found corrupt files and successfully repaired them.'; Reason = $null }
        $null = Invoke-Run -DryRun $false
        $errors = (Get-LogLines 'ERROR') -join "`n"
        $errors | Should -Match '5'
        $errors | Should -Match 'CBS.log'
        (Get-SectionText 'System files') | Should -Not -Match '(?i)repaired'
        @(Get-LogLines 'SUCCESS' | Where-Object { $_ -match '(?i)repaired' }).Count | Should -Be 0
    }

    It 'OP-32 the log detail of a code other than 0 holds the code and no sentence' {
        $script:SfcResult = @{ Started = $true; ExitCode = 5; Text = 'Windows Resource Protection could not perform the requested operation.'; Reason = $null }
        $null = Invoke-Run -DryRun $false
        @(Get-Ops | Where-Object { $_.Path -ceq 'System files' })[0].Detail | Should -BeExactly 'sfc /scannow exit code 5'
    }

    It 'OP-32 a not-performed result shows an error line' {
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = 'Windows Resource Protection could not perform the requested operation.'; Reason = $null }
        $null = Invoke-Run -DryRun $false
        @(Get-LogLines 'ERROR').Count | Should -BeGreaterThan 0
    }

    It 'OP-32 an unrepaired result adds the finding FilesUnrepaired with its text and hint, and does not abort the step' {
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = 'Windows Resource Protection found corrupt files but was unable to fix some of them.'; Reason = $null }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        $frame = Get-FrameText
        $frame | Should -Match 'System File Checker found corrupt files it could not repair'
        $frame | Should -Match 'Repair the system image, then run System File Checker again'
        $frame | Should -Not -Match 'Failed:'
    }

    It 'OP-32 an unknown result shows a line with CBS.log and the full path of the log below the Windows folder, and is no error' {
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = $script:GermanClean; Reason = $null }
        $null = Invoke-Run -DryRun $false
        $text = Get-SectionText 'System files'
        $text | Should -Match 'CBS\.log'
        $text.Contains('C:\Windows\Logs\CBS\CBS.log') | Should -BeTrue
        @(Get-LogLines 'ERROR').Count | Should -Be 0
        @(Get-LogLines 'SUCCESS' | Where-Object { $_ -match 'integrity|no violations' }).Count | Should -Be 0
    }

    It 'OP-33 the Windows folder is the parent of the system folder: <Dir> gives <Expect>' -ForEach @(
        @{ Dir = 'C:\Windows\System32'; Expect = 'C:\Windows\Logs\CBS\CBS.log' }
        @{ Dir = 'D:\Win\System32'; Expect = 'D:\Win\Logs\CBS\CBS.log' }
        @{ Dir = ''; Expect = '%windir%\Logs\CBS\CBS.log' }
    ) {
        $script:SysDir = $Dir
        $script:SfcResult = @{ Started = $true; ExitCode = 0; Text = $script:GermanClean; Reason = $null }
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System files').Contains($Expect) | Should -BeTrue
    }

    It 'OP-33 the code other than 0 gives the same log path in its error line' {
        $script:SysDir = 'D:\Win\System32'
        $script:SfcResult = @{ Started = $true; ExitCode = 3; Text = ''; Reason = $null }
        $null = Invoke-Run -DryRun $false
        ((Get-LogLines 'ERROR') -join "`n").Contains('D:\Win\Logs\CBS\CBS.log') | Should -BeTrue
    }

    It 'OP-31 a check that was not started shows the line System File Checker was not started with sfc /scannow, no log, no finding, no abort, result 0' {
        $script:SfcResult = @{ Started = $false; ExitCode = $null; Text = ''; Reason = 'the temp path has brackets' }
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 0
        $text = Get-SectionText 'System files'
        $text | Should -Match 'System File Checker was not started'
        $text | Should -Match 'sfc /scannow'
        @(Get-Ops | Where-Object { $_.Path -ceq 'System files' }).Count | Should -Be 0
        $frame = Get-FrameText
        $frame | Should -Match 'Problems found: 0'
        $frame | Should -Not -Match 'Failed:'
    }

    It 'OP-31 a check that was not started gives the reason in the line' {
        $script:SfcResult = @{ Started = $false; ExitCode = $null; Text = ''; Reason = 'the temp path has brackets' }
        $null = Invoke-Run -DryRun $false
        (Get-SectionText 'System files') | Should -Match 'the temp path has brackets'
    }

    It 'OP-32 a check that cannot be started (the function throws) logs FAILED with sfc /scannow and the message, shows an error line and aborts the step' {
        $script:SfcThrows = 'sfc.exe path unknown'
        $result = Invoke-Run -DryRun $false
        $result | Should -Be 1
        $ops = @(Get-Ops | Where-Object { $_.Path -ceq 'System files' })
        $ops.Count | Should -Be 1
        $ops[0].Action | Should -BeExactly 'FAILED'
        $ops[0].Detail | Should -BeExactly 'sfc /scannow: sfc.exe path unknown'
        @(Get-LogLines 'ERROR' | Where-Object { $_ -match 'sfc\.exe path unknown' }).Count | Should -BeGreaterThan 0
        (Get-FrameText) | Should -Match 'Failed: .*system files'
    }

    It 'OP-32 after a check that cannot be started the later summary and the run still end normally' {
        $script:SfcThrows = 'boom'
        $null = Invoke-Run -DryRun $false
        $script:Frames.Count | Should -Be 1
        (Get-FrameHeading) | Should -BeExactly 'Optimization complete'
    }

    It 'OP-32 writes exactly one log line for the check, for every result' -ForEach $script:SfcFlows {
        $script:SfcResult = @{ Started = $true; ExitCode = $Code; Text = $Output; Reason = $null }
        $null = Invoke-Run -DryRun $false
        @(Get-Ops | Where-Object { $_.Path -ceq 'System files' }).Count | Should -Be 1
    }

    It 'OP-32 a recognized result does not read the platform' {
        $null = Invoke-Run -DryRun $false
        Should -Invoke Get-SwPlatformInfo -Times 0 -Exactly
    }

    It 'OP-32 sets an activity in the section, so the report never says that there was nothing to tidy' {
        $script:SfcAnswer = $false
        $null = Invoke-Run -DryRun $false
        $start = Get-Index 'section:System files'
        $stop = $script:Timeline.IndexOf('stop-section', $start)
        @($script:Timeline.GetRange($start, $stop - $start) | Where-Object { $_ -ceq 'activity' }).Count | Should -BeGreaterThan 0
    }
}
