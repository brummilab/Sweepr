# Sweepr - tests for the flow of the purge command in bin\purge.ps1: the order of the options (Invoke-SwPurgeMain),
# the dry-run switch and SWEEPR_DRY_RUN, the dry-run state until the answer y, the error path, the help, the
# run without an interactive console (never deletes), --dry-run, --list as text and as JSON, the message for a
# purge_paths.txt that names no existing folder, the confirmation, and the whole script in a child process.
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeRoots, SwPurgeSearch, SwPurgeArtifacts, SwPurgeGit, SwPurgeList, SwPurgeSelect and
# SwPurgeRemove.
#
# Interface pinned here (bin\purge.ps1):
#   Invoke-SwPurgeMain -DryRun -List -Paths -DebugMode -ShowHelp   one [int] and nothing else in the pipeline: 0, or 1
#   Show-SwPurgeHelp                                               text on the host only
#   $script:SwPurgeListJson                                        the JSON text of --list, $null at the start of each call
#   Exit codes: 0 done (also nothing found, dry run, list, help, answer no), 1 no console / error / abort
#
# Seams used with Mock: Get-SwPurgePreview (a substitute object), Test-SwInteractiveOutput, Test-SwPurgeListAsJson,
# Test-SwOutputRedirected, Select-SwPurgeArtifacts, Remove-SwPurgeArtifacts, Read-Host, Read-SwPurgeKey,
# Clear-SwPurgeInputBuffer, Clear-Host, Start-Process, Start-SwSpinner, Show-SwResultFrame, Get-SwFreeSpace,
# Get-SwConsoleSize, Enable-SwDebugMode, the delete helpers (spies that count), the writers of the log module.
# The dry-run state is the real one (Set-SwDryRunMode is wrapped to log its calls). Nothing is deleted, no editor
# is started, nothing outside $TestDrive is touched. The child-process tests run the script from a fake
# installation folder with a profile and a data folder below $TestDrive.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host. Paths on drives C: and D: for the lines
#     with free space are written as text in substitute objects; they need no such drive.
#   - Tests marked [W] need real Windows. They are meant to fail on Linux and belong in
#     tests/linux-known-failures.txt.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:DryValues = @(
        @{ Label = 'the value 1'; Value = '1'; Dry = $true }
        @{ Label = 'the value 1 with spaces'; Value = ' 1 '; Dry = $true }
        @{ Label = 'the value true'; Value = 'true'; Dry = $true }
        @{ Label = 'the value TRUE'; Value = 'TRUE'; Dry = $true }
        @{ Label = 'the value yes'; Value = 'yes'; Dry = $true }
        @{ Label = 'the value 0'; Value = '0'; Dry = $false }
        @{ Label = 'the value 0 with spaces'; Value = ' 0 '; Dry = $false }
        @{ Label = 'blank'; Value = '   '; Dry = $false }
        @{ Label = 'not set'; Value = $null; Dry = $false }
    )
    $script:Answers = @(
        @{ Label = 'n'; Value = 'n' }
        @{ Label = 'an empty answer'; Value = '' }
        @{ Label = 'yes'; Value = 'yes' }
        @{ Label = 'no answer at all'; Value = $null }
        @{ Label = 'yy'; Value = 'yy' }
        @{ Label = 'ja'; Value = 'ja' }
        @{ Label = 'the number 1'; Value = '1' }
    )
    $script:Confirming = @(
        @{ Label = 'y'; Value = 'y' }
        @{ Label = 'Y'; Value = 'Y' }
        @{ Label = 'y with spaces around'; Value = '  y  ' }
    )
}

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:CoreDir = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'core')
    $script:CleanDir = [System.IO.Path]::Combine($script:RepoRoot, 'lib', 'clean')
    $script:BinDir = [System.IO.Path]::Combine($script:RepoRoot, 'bin')
    $script:PurgeScript = [System.IO.Path]::Combine($script:BinDir, 'purge.ps1')
    $script:ProjectsScript = [System.IO.Path]::Combine($script:CleanDir, 'projects.ps1')
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:IsDesktop = $PSVersionTable['PSEdition'] -eq 'Desktop'
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:WorkCounter = 0
    $script:Links = [System.Collections.Generic.List[string]]::new()
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:GitExe = $null
    try {
        $gitCommand = @(Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($gitCommand.Count -gt 0) { $script:GitExe = [string]$gitCommand[0].Source }
    }
    catch { $script:GitExe = $null }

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
        '_SWEEPR_OPLOG_RUN_ID', 'USERPROFILE', 'HOME', 'XDG_CONFIG_HOME', 'LOCALAPPDATA', 'APPDATA', 'TEMP', 'TERM',
        'GIT_INDEX_FILE', 'GIT_LITERAL_PATHSPECS', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'PURGE_TEST_ROOT')
    $script:StateNames = @('Config', 'ProtectedPaths', 'ExactProtectedPaths', 'DefaultWhitelistPatterns', 'SweeprCleanPathGuard',
        'SweeprDryRunMode', 'TotalSizeCleaned', 'FilesCleaned', 'TotalItems', 'OwnerCleanups', 'DryRunCollector',
        'NotMeasuredCollector', 'SectionCollector', 'ExportListFile', 'SwWalkBudgetSeconds', 'SwProbeBudgetSeconds',
        'CurrentSection', 'SweeprOperationsLogFile', 'SweeprOperationsLogStarted', 'SpinnerDisabled',
        'DefaultSearchPaths', 'SwPurgeRecentBudgetSeconds', 'SwPurgeGuardArtifacts', 'SwPurgeListJson')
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
    # Comparison form of a path: normalized, one separator kind, no trailing separator, no case.
    function script:Fold([string]$Path) {
        $text = $Path
        try { if ([System.IO.Path]::IsPathRooted($text)) { $text = [System.IO.Path]::GetFullPath($text) } } catch { $null = $_ }
        $text.Replace('/', '\').TrimEnd('\').ToLowerInvariant()
    }
    function script:New-Work {
        $script:WorkCounter++
        New-Dir (P $TestDrive ('w' + $script:WorkCounter))
    }
    # Time stamps of a file or folder: creation and last write, days in the past. On a host that cannot set
    # the creation time apart from the write time the creation time follows the write time.
    function script:Set-Age([string]$Path, [double]$Days) {
        $time = [datetime]::Now.AddDays(-$Days)
        if ([System.IO.Directory]::Exists($Path)) {
            [System.IO.Directory]::SetCreationTime($Path, $time)
            [System.IO.Directory]::SetLastWriteTime($Path, $time)
        }
        else {
            [System.IO.File]::SetCreationTime($Path, $time)
            [System.IO.File]::SetLastWriteTime($Path, $time)
        }
    }
    # Every entry below a folder without entering links, and without the content of a .git folder.
    function script:Get-TreeEntryPaths([string]$Root) {
        $found = [System.Collections.Generic.List[string]]::new()
        $stack = [System.Collections.Generic.Stack[string]]::new()
        $stack.Push($Root)
        while ($stack.Count -gt 0) {
            $folder = $stack.Pop()
            $infos = @()
            try { $infos = @((New-Object System.IO.DirectoryInfo($folder)).GetFileSystemInfos()) } catch { continue }
            foreach ($info in $infos) {
                $found.Add($info.FullName)
                $isLink = (($info.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
                $isFolder = (($info.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0)
                if ($isFolder -and -not $isLink -and $info.Name -ne '.git') { $stack.Push($info.FullName) }
            }
        }
        $found.ToArray()
    }
    # Ages every entry below a folder (and not the content of .git); a folder keeps the age it is given last.
    function script:Set-AgeAll([string]$Root, [double]$Days = 30) {
        foreach ($path in @(Get-TreeEntryPaths $Root)) {
            try {
                $attributes = [System.IO.File]::GetAttributes($path)
                if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                Set-Age $path $Days
            }
            catch { $null = $_ }
        }
    }
    # Name, kind, length and time stamps of everything below a folder (links are listed, never entered).
    function script:Get-Listing([string]$Root) {
        if (-not [System.IO.Directory]::Exists($Root)) { return '<missing>' }
        $rows = [System.Collections.Generic.List[string]]::new()
        foreach ($path in @(Get-TreeEntryPaths $Root)) {
            $rel = $path.Substring($Root.Length)
            if ([System.IO.Directory]::Exists($path)) { $rows.Add(('D {0}' -f $rel)) }
            else {
                try { $rows.Add(('F {0} {1}' -f $rel, ([System.IO.FileInfo]$path).Length)) } catch { $rows.Add(('F {0}' -f $rel)) }
            }
        }
        @($rows | Sort-Object)
    }
    function script:Same-Listing($Left, $Right) { (@($Left) -join '|') -ceq (@($Right) -join '|') }
    function script:Get-FileText([string]$Path) { [System.IO.File]::ReadAllText($Path, $script:Utf8) }
    # Non-ASCII text is built from code points, so the test files stay ASCII.
    function script:S([int[]]$CodePoints) {
        $sb = New-Object System.Text.StringBuilder
        foreach ($cp in $CodePoints) { [void]$sb.Append([char]::ConvertFromUtf32($cp)) }
        $sb.ToString()
    }
    function script:Remove-Ansi([string]$Text) { [regex]::Replace($Text, "$([char]27)\[[0-9;]*[A-Za-z]", '') }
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

    # ---- fakes for the identity functions ---------------------------------------------------------

    # Answers like the real functions, with substitute objects: an existing path inside the case folder has
    # an identity, a link as the entry only with -AllowLeafLink, a link above the entry never. Paths in
    # $script:FakeNoIdentity have none; paths in $script:FakeReplaced fail the identity test.
    function script:Test-FakeLinkAbove([string]$Path, [bool]$Leaf, [bool]$AllowLeafLink) {
        $work = [System.IO.Path]::GetFullPath($script:Work)
        $current = [System.IO.Path]::GetFullPath($Path)
        while (-not [string]::IsNullOrEmpty($current) -and $current.StartsWith($work, [System.StringComparison]::OrdinalIgnoreCase)) {
            $attributes = $null
            try { $attributes = [System.IO.File]::GetAttributes($current) } catch { return $true }
            if (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                if (-not $Leaf -or -not $AllowLeafLink) { return $true }
            }
            $Leaf = $false
            $current = [System.IO.Path]::GetDirectoryName($current)
        }
        $false
    }
    function script:Use-FakeIdentity {
        $script:FakeNoIdentity = [System.Collections.Generic.List[string]]::new()
        $script:FakeReplaced = [System.Collections.Generic.List[string]]::new()
        $script:SnapshotCalls = [System.Collections.Generic.List[object]]::new()
        $script:SnapshotTests = [System.Collections.Generic.List[string]]::new()
        if ($null -eq (Get-Command -Name Get-SwPathSnapshot -CommandType Function -ErrorAction SilentlyContinue)) { return }
        Mock Get-SwPathSnapshot {
            $script:SnapshotCalls.Add([pscustomobject]@{ Path = $Path; AllowLeafLink = [bool]$AllowLeafLink })
            if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
            if (-not (Exists $Path)) { return $null }
            foreach ($listed in @($script:FakeNoIdentity)) { if ((Fold $listed) -eq (Fold $Path)) { return $null } }
            if (Test-FakeLinkAbove $Path $true ([bool]$AllowLeafLink)) { return $null }
            [pscustomobject]@{ Path = $Path; AllowLeafLink = [bool]$AllowLeafLink }
        }
        Mock Test-SwPathSnapshot {
            if ($null -eq $Snapshot) { return $false }
            $path = [string]$Snapshot.Path
            $script:SnapshotTests.Add($path)
            if ([string]::IsNullOrEmpty($path)) { return $false }
            if (-not (Exists $path)) { return $false }
            foreach ($listed in @($script:FakeReplaced)) { if ((Fold $listed) -eq (Fold $path)) { return $false } }
            $true
        }
    }

    # ---- spies --------------------------------------------------------------------------------------

    # Everything the code says on the host through the writers of the log module, and the operation lines.
    function script:Use-Spies {
        $script:Log = [System.Collections.Generic.List[string]]::new()
        $script:HostLines = [System.Collections.Generic.List[string]]::new()
        $script:Diag = [System.Collections.Generic.List[string]]::new()
        $script:Ops = [System.Collections.Generic.List[object]]::new()
        # Raw copies (colors not removed) of everything written, and one timeline of writes and calls.
        $script:RawText = [System.Collections.Generic.List[string]]::new()
        $script:Timeline = [System.Collections.Generic.List[string]]::new()
        Mock Write-SwInfo { $script:Log.Add('INFO|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwSuccess { $script:Log.Add('SUCCESS|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwWarning { $script:Log.Add('WARN|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwError { $script:Log.Add('ERROR|' + (Remove-Ansi ([string]$Message))); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        Mock Write-SwDebug { $script:Log.Add('DEBUG|' + (Remove-Ansi ([string]$Message))) }
        Mock Write-SwDiagnosticLine { $script:Diag.Add([string]$Message); $script:RawText.Add([string]$Message); $script:Timeline.Add('TEXT|' + [string]$Message) }
        $script:Pending = ''
        Mock Write-Host {
            # A write without a line break goes on the same line as the next write.
            $script:Pending += (@($Object | ForEach-Object { [string]$_ }) -join ' ')
            if ($NoNewline) { return }
            $joined = $script:Pending
            $script:Pending = ''
            $script:HostLines.Add((Remove-Ansi $joined))
            $script:RawText.Add($joined)
            $script:Timeline.Add('TEXT|' + $joined)
        }
        Mock Write-SweeprOperation { $script:Ops.Add([pscustomobject]@{ Action = $Action; Path = $Path; Detail = $Detail }) }
    }
    # Everything a code path wrote, with colors removed: writer lines, diagnostic lines and host lines.
    function script:Get-AllText { (@($script:Log) + @($script:Diag) + @($script:HostLines)) -join "`n" }
    function script:Get-LogLines([string]$Level) {
        @($script:Log | Where-Object { $_.StartsWith($Level + '|', [System.StringComparison]::Ordinal) } | ForEach-Object { $_.Substring($Level.Length + 1) })
    }

    # ---- one case: a fake profile and a search folder below the test drive -----------------------

    function script:Initialize-Case {
        param([switch]$RealIdentity, [switch]$NoDriveMock)
        $script:SavedState = Save-State
        $script:SavedEnv = Save-Env $script:EnvNames
        $script:SavedCwd = [System.Environment]::CurrentDirectory
        $script:SavedLocation = (Get-Location).Path
        $script:Work = New-Work
        $script:Profile = New-Dir (P $script:Work 'profile')
        $script:Base = New-Dir (P $script:Work 'code')
        $script:FakeHome = New-Dir (P $script:Work 'home')
        $script:WinDir = New-Dir (P $script:Work 'windows')
        $script:Data = P $script:Work 'appdata'
        Set-Env 'USERPROFILE' $script:Profile
        Set-Env 'HOME' $script:FakeHome
        Set-Env 'XDG_CONFIG_HOME' $null
        Set-Env 'SWEEPR_NO_OPLOG' '1'
        Set-Env 'SWEEPR_DRY_RUN' $null
        Set-Env 'SWEEPR_DEBUG' $null
        Set-Env 'SWEEPR_DATA_DIR' $null
        Set-Env '_SWEEPR_OPLOG_RUN_COMMAND' $null
        Set-Env '_SWEEPR_OPLOG_RUN_ID' $null
        $script:Config = @{ ConfigPath = (P $script:Data 'config'); CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        $script:DefaultWhitelistPatterns = @()
        $script:ProtectedPaths = @($script:WinDir)
        $script:ExactProtectedPaths = @($script:Profile)
        $script:SweeprCleanPathGuard = $false
        $script:SweeprDryRunMode = $true
        $script:TotalSizeCleaned = 0
        $script:FilesCleaned = 0
        $script:TotalItems = 0
        $script:OwnerCleanups = 0
        $script:DryRunCollector = $null
        $script:NotMeasuredCollector = $null
        $script:SectionCollector = $null
        $script:SpinnerDisabled = $true
        Remove-Variable -Name ExportListFile -Scope Script -ErrorAction SilentlyContinue
        $script:SwWalkBudgetSeconds = 15
        $script:SwProbeBudgetSeconds = 2
        $script:CurrentSection = @{ Active = $false; Activity = $false; Name = 'Example section' }
        $script:SweeprOperationsLogFile = P $script:Work 'oplog' 'operations.log'
        $script:SweeprOperationsLogStarted = $false
        foreach ($name in 'DefaultSearchPaths', 'SwPurgeRecentBudgetSeconds', 'SwPurgeGuardArtifacts', 'SwPurgeListJson') {
            Remove-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue
        }
        if (-not $RealIdentity) { Use-FakeIdentity }
        Use-Spies
        if (-not $NoDriveMock) {
            Mock Get-SwPurgeDriveType { 'Fixed' }
            Mock Get-SwPurgeDocumentsFolder { '' }
        }
    }
    function script:Stop-Case {
        Clear-TestLinks
        Restore-Env $script:SavedEnv
        Restore-State $script:SavedState
        [System.Environment]::CurrentDirectory = $script:SavedCwd
        try { Set-Location -LiteralPath $script:SavedLocation } catch { $null = $_ }
    }
    function script:Set-Whitelist([string[]]$Lines) {
        $file = $script:Config.WhitelistFile
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file))
        [System.IO.File]::WriteAllText($file, (($Lines -join "`r`n") + "`r`n"), $script:Utf8)
    }

    # ---- projects -------------------------------------------------------------------------------------

    # A project folder below $Root: the given files (a package.json holds a small object) and artifact
    # folders, each artifact with one file of $Bytes bytes (a virtual environment also gets pyvenv.cfg).
    function script:New-Project {
        param([string]$Root, [string]$Name, [string[]]$Files = @('package.json'), [string[]]$Folders = @('node_modules'), [int]$Bytes = 10)
        $dir = New-Dir (P $Root $Name)
        foreach ($file in $Files) {
            if ($file -eq 'package.json') { $null = New-Text (P $dir $file) '{"name":"example"}' }
            else { $null = New-Text (P $dir $file) 'example' }
        }
        foreach ($folder in $Folders) {
            $null = New-File (P $dir $folder 'x.js') $Bytes
            if ($folder -eq '.venv' -or $folder -eq 'venv') { $null = New-Text (P $dir $folder 'pyvenv.cfg') 'home = /usr/bin' }
        }
        $dir
    }
    # The preview of a set of search folders; the tree below the base folder is aged first (so that no project
    # is "recent" by accident) unless -Fresh is given.
    function script:Get-Preview {
        param([string[]]$Roots, [hashtable]$Extra = @{}, [switch]$Fresh)
        if (-not $Fresh) { Set-AgeAll $script:Base 30 }
        $splat = @{ SearchPaths = @($Roots) }
        foreach ($key in $Extra.Keys) { $splat[$key] = $Extra[$key] }
        Get-SwPurgePreview @splat
    }
    function script:Get-RelativePaths($Preview) {
        $list = [System.Collections.Generic.List[string]]::new()
        foreach ($project in @($Preview.Projects)) { foreach ($artifact in @($project.Artifacts)) { $list.Add([string]$artifact.RelativePath) } }
        $list.ToArray()
    }
    function script:Get-Artifacts($Preview) {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($project in @($Preview.Projects)) { foreach ($artifact in @($project.Artifacts)) { $list.Add($artifact) } }
        $list.ToArray()
    }
    function script:Find-Project($Preview, [string]$Name) { @($Preview.Projects | Where-Object { $_.Name -eq $Name }) | Select-Object -First 1 }
    function script:Find-Artifact($Preview, [string]$Relative) { @(Get-Artifacts $Preview | Where-Object { $_.RelativePath -eq $Relative }) | Select-Object -First 1 }

    # ---- git ------------------------------------------------------------------------------------------

    function script:ConvertTo-TestArgument([string]$Argument) {
        if ($Argument.Length -gt 0 -and $Argument.IndexOfAny([char[]]@(' ', "`t", '"')) -lt 0) { return $Argument }
        '"' + ($Argument -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
    }
    # Runs the real git for a fixture with its own environment (no user or system configuration).
    function script:Invoke-TestGit {
        param([string]$Dir, [string[]]$GitArgs)
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $script:GitExe
        $all = @('-c', 'init.defaultBranch=main', '-c', 'user.name=Example', '-c', 'user.email=example@example.invalid', '-c', 'core.autocrlf=false', '-C', $Dir) + @($GitArgs)
        $psi.Arguments = (@($all | ForEach-Object { ConvertTo-TestArgument ([string]$_) }) -join ' ')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.RedirectStandardInput = $true
        foreach ($name in @($psi.EnvironmentVariables.Keys | Where-Object { $_ -like 'GIT_*' })) { $psi.EnvironmentVariables.Remove($name) }
        $psi.EnvironmentVariables['HOME'] = $script:FakeHome
        $psi.EnvironmentVariables['XDG_CONFIG_HOME'] = (P $script:FakeHome '.config')
        $psi.EnvironmentVariables['GIT_CONFIG_NOSYSTEM'] = '1'
        $psi.EnvironmentVariables['GIT_CONFIG_GLOBAL'] = '/dev/null'
        $psi.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
        $process = [System.Diagnostics.Process]::Start($psi)
        $process.StandardInput.Close()
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(60000)) { $process.Kill(); throw 'git timed out' }
        [pscustomobject]@{ ExitCode = $process.ExitCode; Out = $stdout.Result; Err = $stderr.Result }
    }
    function script:Skip-WithoutGit {
        if ($null -eq $script:GitExe) { Set-ItResult -Skipped -Because 'git is not installed'; return $true }
        $false
    }
    # A repository at a folder, with the given lines in its .gitignore (committed files are not needed).
    function script:New-TestRepo([string]$Dir, [string[]]$IgnoreLines = @()) {
        [void][System.IO.Directory]::CreateDirectory($Dir)
        $null = Invoke-TestGit $Dir @('init', '-q')
        if (@($IgnoreLines).Count -gt 0) { $null = New-Text (P $Dir '.gitignore') ((@($IgnoreLines) -join "`n") + "`n") }
    }

    # A stand-in for Invoke-SwGitQuery that answers like git for a table of tracked and ignored names, and
    # records every call. Tracked: paths relative to the project folder with '/'. Ignored: names.
    # $script:GitCalls holds ProjectPath and Arguments of each call; $script:GitMode 'fail1' / 'fail2' make the
    # first or second query fail (no answer), 'empty2' answers the second query with exit 0 and no output.
    function script:Use-GitFake {
        param([string[]]$Tracked = @(), [string[]]$Ignored = @())
        $script:GitCalls = [System.Collections.Generic.List[object]]::new()
        $script:GitTracked = @($Tracked)
        $script:GitIgnored = @($Ignored)
        $script:GitMode = ''
        Mock Invoke-SwGitQuery {
            $script:GitCalls.Add([pscustomobject]@{ ProjectPath = $ProjectPath; Arguments = @($Arguments) })
            $words = @($Arguments)
            if ($words.Count -eq 0) { return $null }
            if ($words[0] -ceq 'ls-files') {
                if ($script:GitMode -eq 'fail1') { return $null }
                $names = @($words | Where-Object { $_.StartsWith(':(literal,icase)', [System.StringComparison]::Ordinal) } | ForEach-Object { $_.Substring(16) })
                $out = ''
                foreach ($path in @($script:GitTracked)) {
                    $first = $path.Split('/')[0]
                    foreach ($name in $names) { if ([string]::Equals($first, $name, [System.StringComparison]::OrdinalIgnoreCase)) { $out += $path + [char]0; break } }
                }
                return [pscustomobject]@{ ExitCode = 0; Output = $out }
            }
            if ($words[0] -ceq 'check-ignore') {
                if ($script:GitMode -eq 'fail2') { return $null }
                $at = [array]::IndexOf($words, '--')
                $names = @()
                if ($at -ge 0 -and ($at + 1) -lt $words.Count) { $names = @($words[($at + 1)..($words.Count - 1)]) }
                $hit = @($names | Where-Object { $n = $_; @($script:GitIgnored | Where-Object { [string]::Equals($_, $n, [System.StringComparison]::OrdinalIgnoreCase) }).Count -gt 0 })
                if ($script:GitMode -eq 'empty2') { return [pscustomobject]@{ ExitCode = 0; Output = '' } }
                if ($hit.Count -eq 0) { return [pscustomobject]@{ ExitCode = 1; Output = '' } }
                return [pscustomobject]@{ ExitCode = 0; Output = (($hit -join "`n") + "`n") }
            }
            $null
        }
    }
    function script:Get-GitCalls([string]$Verb) { @($script:GitCalls | Where-Object { $_.Arguments.Count -gt 0 -and $_.Arguments[0] -ceq $Verb }) }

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
    # A fake installation folder: the script, the core modules and the clean modules; -NoLib leaves lib out.
    $script:InstallCounter = 0
    function script:New-FakeInstall([switch]$NoLib) {
        $script:InstallCounter++
        $root = New-Dir (P $TestDrive ('install' + $script:InstallCounter))
        $null = New-Dir (P $root 'bin')
        Copy-Item -LiteralPath $script:PurgeScript -Destination (P $root 'bin' 'purge.ps1')
        if (-not $NoLib) {
            $null = New-Dir (P $root 'lib' 'core')
            $null = New-Dir (P $root 'lib' 'clean')
            foreach ($file in Get-ChildItem -LiteralPath $script:CoreDir -Filter '*.ps1' -File) { Copy-Item -LiteralPath $file.FullName -Destination (P $root 'lib' 'core' $file.Name) }
            foreach ($file in Get-ChildItem -LiteralPath $script:CleanDir -Filter '*.ps1' -File) { Copy-Item -LiteralPath $file.FullName -Destination (P $root 'lib' 'clean' $file.Name) }
            $version = P $script:RepoRoot 'VERSION'
            if ([System.IO.File]::Exists($version)) { Copy-Item -LiteralPath $version -Destination (P $root 'VERSION') }
        }
        $root
    }
    # Runs the script of a fake installation as a file, like pwsh -File bin\purge.ps1. The child gets a profile
    # and a data folder below the test drive; standard output is redirected (as in a pipeline) unless the caller
    # reads it anyway.
    function script:Invoke-PurgeScript {
        param([string]$Install, [string]$Arguments = '', [hashtable]$Environment = @{}, [string[]]$RemoveEnvironment = @())
        $profileDir = New-Dir (P $TestDrive 'childprofile')
        $childEnv = @{
            USERPROFILE = $profileDir; HOME = $profileDir; LOCALAPPDATA = (P $profileDir 'AppData' 'Local'); APPDATA = (P $profileDir 'AppData' 'Roaming')
            TEMP = (New-Dir (P $TestDrive 'childtemp')); SWEEPR_DATA_DIR = (P $TestDrive 'childdata'); SWEEPR_NO_OPLOG = '1'
        }
        foreach ($key in $Environment.Keys) { $childEnv[$key] = $Environment[$key] }
        $remove = @('SWEEPR_DRY_RUN', 'SWEEPR_DEBUG', '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID') + @($RemoveEnvironment)
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $Install 'bin' 'purge.ps1') + '" ' + $Arguments
        $result = Invoke-ChildProcess -FileName $script:Pwsh -Arguments $arguments -Environment $childEnv -RemoveEnvironment $remove -WorkingDirectory (New-Dir (P $TestDrive 'childcwd'))
        $result | Add-Member -NotePropertyName Install -NotePropertyValue $Install
        $result
    }
    function script:ConvertTo-TestLiteral([string]$Value) { "'" + $Value.Replace("'", "''") + "'" }
    # Runs a script text in a child PowerShell of the same kind as this one, with a profile and data folder
    # below the test drive (never the real ones).
    function script:Invoke-ChildPowerShell {
        param([string]$Script, [hashtable]$Environment = @{}, [string[]]$RemoveEnvironment = @(), [string]$WorkingDirectory = $TestDrive)
        $profileDir = New-Dir (P $TestDrive 'childprofile')
        $childEnv = @{
            USERPROFILE = $profileDir; HOME = $profileDir; LOCALAPPDATA = (P $profileDir 'AppData' 'Local'); APPDATA = (P $profileDir 'AppData' 'Roaming')
            TEMP = (New-Dir (P $TestDrive 'childtemp')); SWEEPR_DATA_DIR = (P $TestDrive 'childdata'); SWEEPR_NO_OPLOG = '1'
        }
        foreach ($key in $Environment.Keys) { $childEnv[$key] = $Environment[$key] }
        $remove = @('SWEEPR_DRY_RUN', 'SWEEPR_DEBUG', '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID') + @($RemoveEnvironment)
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($Script))
        Invoke-ChildProcess -FileName $script:Pwsh -Arguments "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded" -Environment $childEnv -RemoveEnvironment $remove -WorkingDirectory $WorkingDirectory
    }
    # True when this process can make a folder it cannot read (not as the superuser on a Unix host).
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
    # ---- substitute preview objects (what Get-SwPurgePreview gives, with the fields the command reads) ----

    # One artifact spec: Relative path, size in bytes, flags.
    function script:New-ArtSpec {
        param([string]$Relative, [long]$Size = 1000, [switch]$VirtualEnv, [switch]$NoGit, [switch]$Incomplete)
        @{ Relative = $Relative; Size = $Size; VirtualEnv = [bool]$VirtualEnv; NoGit = [bool]$NoGit; Incomplete = [bool]$Incomplete }
    }
    # A project with artifacts built from specs; "select all" holds an artifact that is no virtual environment, not
    # marked no git, in a project that is not recent.
    function script:New-FakeProject {
        param([string]$Path, [object[]]$Specs, [switch]$Recent, [string]$RecentReason = '', [string]$DisplayPath = '', [string]$Marker = 'package.json')
        $artifacts = [System.Collections.Generic.List[object]]::new()
        foreach ($spec in @($Specs | Sort-Object { $_.Relative.ToLowerInvariant() })) {
            $rel = [string]$spec.Relative
            $leaf = $rel.Split([char[]]@('\', '/'))[-1]
            $full = $Path
            # Joined as text: Path.Combine in Windows PowerShell 5.1 refuses the control characters some names hold.
            foreach ($part in $rel.Split([char[]]@('\', '/'))) { $full = $full.TrimEnd([char]$script:Sep) + $script:Sep + $part }
            $inner = $Path
            $parts = @($rel.Split([char[]]@('\', '/')))
            if ($parts.Count -gt 1) { foreach ($part in @($parts[0..($parts.Count - 2)])) { $inner = $inner.TrimEnd([char]$script:Sep) + $script:Sep + $part } }
            $default = (-not $spec.VirtualEnv) -and (-not $spec.NoGit) -and (-not $Recent)
            $artifacts.Add([pscustomobject]@{
                    Path = $full; Name = $leaf; Type = 'Directory'; Language = 'General'; SizeBytes = [long]$spec.Size
                    SizeComplete = (-not $spec.Incomplete); RelativePath = ($rel.Replace('/', $script:Sep).Replace('\', $script:Sep)); ProjectPath = $inner
                    VirtualEnv = [bool]$spec.VirtualEnv; NoGit = [bool]$spec.NoGit; SelectedByDefault = [bool]$default; Snapshot = $null; InRepository = $false
                })
        }
        $total = [long]0
        $complete = $true
        foreach ($artifact in $artifacts) { $total += $artifact.SizeBytes; if (-not $artifact.SizeComplete) { $complete = $false } }
        if ([string]::IsNullOrEmpty($DisplayPath)) { $DisplayPath = $Path }
        $reason = $null
        if ($Recent) { $reason = 'changed'; if ($RecentReason.Length -gt 0) { $reason = $RecentReason } }
        [pscustomobject]@{
            Path = $Path; Name = $Path.TrimEnd([char[]]@('\', '/')).Split([char[]]@('\', '/'))[-1]; DisplayPath = $DisplayPath; Marker = $Marker
            TotalBytes = $total; SizeComplete = $complete; Artifacts = @($artifacts.ToArray()); Recent = [bool]$Recent; RecentReason = $reason
        }
    }
    function script:New-FakeRoot([string]$Path, [bool]$Exists = $true, [bool]$Searched = $true, [bool]$TimedOut = $false) {
        [pscustomobject]@{ Path = $Path; Exists = $Exists; Searched = $Searched; TimedOut = $TimedOut }
    }
    function script:New-FakePreview {
        param([object[]]$Projects = @(), [object[]]$Roots = $null, [int]$Skipped = 0, [int]$Unsearched = 0, [switch]$WhitelistUnreadable, [object]$Complete = $null)
        $total = [long]0
        $selectAll = [long]0
        $sizeComplete = $true
        foreach ($project in @($Projects)) {
            $total += [long]$project.TotalBytes
            if (-not $project.SizeComplete) { $sizeComplete = $false }
            foreach ($artifact in @($project.Artifacts)) { if ($artifact.SelectedByDefault) { $selectAll += [long]$artifact.SizeBytes } }
        }
        if ($null -eq $Roots) { $Roots = @((New-FakeRoot $script:Base)) }
        $whole = $sizeComplete -and ($Skipped -eq 0) -and ($Unsearched -eq 0) -and (-not $WhitelistUnreadable)
        foreach ($root in @($Roots)) { if (($root.Exists -and -not $root.Searched) -or $root.TimedOut) { $whole = $false } }
        if ($null -ne $Complete) { $whole = [bool]$Complete }
        [pscustomobject]@{
            Projects = @($Projects); TotalBytes = $total; Roots = @($Roots); SkippedUnverified = $Skipped; UnsearchedFolders = $Unsearched
            WhitelistUnreadable = [bool]$WhitelistUnreadable; Complete = $whole; SelectAllBytes = $selectAll; SizeComplete = $sizeComplete
        }
    }
    # The artifacts of a list of projects, in order.
    function script:Get-AllArtifacts([object[]]$Projects) {
        $list = [System.Collections.Generic.List[object]]::new()
        foreach ($project in @($Projects)) { foreach ($artifact in @($project.Artifacts)) { $list.Add($artifact) } }
        $list.ToArray()
    }

    # ---- one case for the command: everything around the preview is a stand-in ----------------------------

    function script:Initialize-MainCase {
        param([switch]$KeepSelect)
        Initialize-Case
        $script:Interactive = $true
        $script:AsJson = $false
        $script:Answer = 'n'
        $script:Preview = New-FakePreview
        $script:Selection = @()
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:Frames = [System.Collections.Generic.List[object]]::new()
        $script:Questions = [System.Collections.Generic.List[string]]::new()
        $script:PreviewBound = $null
        $script:PreviewState = $null
        $script:RemoveState = $null
        $script:RemoveArgs = $null
        $script:Modes = [System.Collections.Generic.List[bool]]::new()
        Mock Test-SwInteractiveOutput { $script:Calls.Add('console'); $script:Interactive }
        Mock Test-SwPurgeListAsJson { $script:AsJson }
        Mock Get-SwPurgePreview {
            $script:Calls.Add('preview')
            $bound = @{}
            foreach ($key in @($PesterBoundParameters.Keys)) { $bound[$key] = $PesterBoundParameters[$key] }
            $script:PreviewBound = $bound
            $script:PreviewState = Test-SwDryRunMode
            $script:Preview
        }
        Mock Show-SwResultFrame { $script:Calls.Add('frame'); $script:Frames.Add([pscustomobject]@{ Heading = [string]$Heading; Details = @($Details) }) }
        Mock Get-SwFreeSpace { 'FREE[' + $Drive + ']' }
        Mock Get-SwConsoleSize { @{ Width = 400; Height = 40 } }
        Mock Enable-SwDebugMode { $script:Calls.Add('debug') }
        Mock Read-Host { $script:Calls.Add('read-host'); $script:Questions.Add([string]$Prompt); $script:Answer }
        Mock Read-SwPurgeKey { $script:Calls.Add('key'); throw 'no key is given in this test' }
        Mock Clear-SwPurgeInputBuffer { $script:Calls.Add('clear-input') }
        Mock Clear-Host { $script:Calls.Add('clear-host') }
        if (-not $KeepSelect) { Mock Select-SwPurgeArtifacts { $script:Calls.Add('select'); $script:Selection } }
        Mock Remove-SwPurgeArtifacts {
            $script:Calls.Add('remove')
            $script:RemoveState = Test-SwDryRunMode
            $script:RemoveArgs = [pscustomobject]@{ Artifacts = @($Artifacts); Projects = @($Projects) }
        }
        Mock Remove-SwItem { $script:Calls.Add('remove-item'); $false }
        Mock Remove-SwItems { $script:Calls.Add('remove-items') }
        Mock Clear-SwDirectoryContents { $script:Calls.Add('clear-contents') }
        Mock Start-Process { $script:Calls.Add('start-process') }
        Mock Start-SwSpinner { $script:Calls.Add('spinner') }
        Mock Set-SwDryRunMode { $script:Modes.Add([bool]$Enabled); $script:SweeprDryRunMode = [bool]$Enabled }
    }
    # Runs the command with the given options; checks that it gives one [int] and nothing else; gives it.
    function script:Invoke-Main {
        param([switch]$DryRun, [switch]$List, [switch]$Paths, [switch]$DebugMode, [switch]$ShowHelp)
        $out = @(Invoke-SwPurgeMain -DryRun ([bool]$DryRun) -List ([bool]$List) -Paths ([bool]$Paths) -DebugMode ([bool]$DebugMode) -ShowHelp ([bool]$ShowHelp))
        $out.Count | Should -Be 1 -Because 'Invoke-SwPurgeMain gives the exit code and nothing else'
        $out[0] | Should -BeOfType [int]
        [int]$out[0]
    }
    function script:Get-RawAll { ($script:RawText -join "`n") }
    function script:Test-Called([string]$Name) { @($script:Calls | Where-Object { $_ -eq $Name }).Count -gt 0 }
    function script:Get-CallCount([string]$Name) { @($script:Calls | Where-Object { $_ -eq $Name }).Count }

    $script:RootState = Save-State
    $script:RootEnv = Save-Env ($script:EnvNames + @('PURGE_TEST_MARK'))
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'file_ops.ps1', 'ui.ps1', 'common.ps1', 'tui_binaries.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:PurgeScript

    # A preview with one or two projects whose artifacts lie on the given drives (written as text).
    function script:New-TwoProjectPreview {
        $app = New-FakeProject (P $script:Base 'app') @((New-ArtSpec 'node_modules' 3000)) -DisplayPath ('~' + $script:Sep + 'app')
        $py = New-FakeProject (P $script:Base 'py') @((New-ArtSpec '.venv' 5000 -VirtualEnv), (New-ArtSpec '__pycache__' 200)) -Recent -DisplayPath ('~' + $script:Sep + 'py')
        New-FakePreview @($app, $py)
    }
    function script:New-OneProjectPreview([string]$Path = '') {
        if ([string]::IsNullOrEmpty($Path)) { $Path = P $script:Base 'app' }
        New-FakePreview @((New-FakeProject $Path @((New-ArtSpec 'node_modules' 3000)) -DisplayPath ('~' + $script:Sep + 'app')))
    }
    function script:Use-HelpSpy { Mock Show-SwPurgeHelp { $script:Calls.Add('help') } }
    function script:Use-EditSpy { Mock Edit-SwPurgePaths { $script:Calls.Add('edit') } }
    # True when nothing that deletes was started.
    function script:Test-NothingRemoved { -not ((Test-Called 'remove') -or (Test-Called 'remove-item') -or (Test-Called 'remove-items') -or (Test-Called 'clear-contents')) }
    function script:Get-FrameText { (@($script:Frames | ForEach-Object { $_.Heading; $_.Details }) -join "`n") }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The order of the options (PU-2)
# ============================================================================

Describe 'Invoke-SwPurgeMain: the order of the options' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        Use-HelpSpy
        Use-EditSpy
    }
    AfterEach { Stop-Case }

    It 'PU-2 PU-5 shows the help and ends with 0 for -ShowHelp, and touches nothing else: no dry-run state, no SWEEPR_DRY_RUN, no search' {
        Set-Env 'SWEEPR_DRY_RUN' 'sentinel'
        $global:LASTEXITCODE = 77
        (Invoke-Main -ShowHelp) | Should -Be 0
        $script:Calls | Should -Be @('help')
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeExactly 'sentinel'
        $script:Modes.Count | Should -Be 0
        $global:LASTEXITCODE | Should -Be 77
    }

    It 'PU-2 shows only the help for -ShowHelp together with <Others>' -ForEach @(
        @{ Others = '-Paths'; Paths = $true; List = $false; Dry = $false }
        @{ Others = '-List'; Paths = $false; List = $true; Dry = $false }
        @{ Others = '-DryRun'; Paths = $false; List = $false; Dry = $true }
        @{ Others = '-Paths -List -DryRun'; Paths = $true; List = $true; Dry = $true }
    ) {
        (Invoke-Main -ShowHelp -Paths:$Paths -List:$List -DryRun:$Dry) | Should -Be 0
        $script:Calls | Should -Be @('help')
        $script:Modes.Count | Should -Be 0
    }

    It 'PU-2 enables the debug mode once, before the help, for -DebugMode -ShowHelp' {
        (Invoke-Main -DebugMode -ShowHelp) | Should -Be 0
        $script:Calls | Should -Be @('debug', 'help')
    }

    It 'PU-2 enables the debug mode before anything else in a run' {
        $script:Preview = New-OneProjectPreview
        (Invoke-Main -DebugMode -DryRun) | Should -Be 0
        $script:Calls[0] | Should -BeExactly 'debug'
        (Get-CallCount 'debug') | Should -Be 1
    }

    It 'PU-2 PU-9 opens the editor way for -Paths and ends with 0 without a search, with <Others>' -ForEach @(
        @{ Others = 'nothing else'; List = $false; Dry = $false }
        @{ Others = '-List'; List = $true; Dry = $false }
        @{ Others = '-DryRun'; List = $false; Dry = $true }
        @{ Others = '-List -DryRun'; List = $true; Dry = $true }
    ) {
        Set-Env 'SWEEPR_DRY_RUN' $null
        $script:SweeprDryRunMode = $false
        (Invoke-Main -Paths -List:$List -DryRun:$Dry) | Should -Be 0
        $script:Calls | Should -Be @('edit')
        $script:Modes.Count | Should -Be 0
        $script:SweeprDryRunMode | Should -BeFalse
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeNullOrEmpty
    }

    It 'PU-4 PU-9 gives 1 and a message with the reason when the editor way fails, and does not throw' {
        Mock Edit-SwPurgePaths { throw ('cannot start' + [char]27 + '[31m') }
        (Invoke-Main -Paths) | Should -Be 1
        $text = Get-AllText
        $text | Should -Match 'cannot start'
        (Get-RawAll).IndexOf([char]27) | Should -Be -1
    }

    It 'PU-2 sets the dry-run state before it searches, for -List, and leaves SWEEPR_DRY_RUN as it was' -ForEach @(
        @{ Before = $null }
        @{ Before = '0' }
        @{ Before = 'x' }
    ) {
        $script:SweeprDryRunMode = $false
        Set-Env 'SWEEPR_DRY_RUN' $Before
        $script:Preview = New-OneProjectPreview
        (Invoke-Main -List) | Should -Be 0
        $script:PreviewState | Should -BeTrue
        (Test-SwDryRunMode) | Should -BeTrue
        $actual = [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN')
        if ($null -eq $Before) { $actual | Should -BeNullOrEmpty } else { $actual | Should -BeExactly $Before }
        Test-NothingRemoved | Should -BeTrue
    }

    It 'PU-2 treats -List -DryRun like -List' {
        $script:Preview = New-OneProjectPreview
        (Invoke-Main -List -DryRun) | Should -Be 0
        (Get-CallCount 'preview') | Should -Be 1
        (Test-Called 'frame') | Should -BeFalse
        Test-NothingRemoved | Should -BeTrue
    }

    It 'PU-2 sets $script:SwPurgeListJson to $null at the start of every call' {
        $script:SwPurgeListJson = 'stale'
        (Invoke-Main -ShowHelp) | Should -Be 0
        $script:SwPurgeListJson | Should -BeNullOrEmpty
    }

    It 'PU-2 S-17 sets the dry-run state before a run without a switch (a console), asks for the console first, and keeps it until the answer' {
        $script:SweeprDryRunMode = $false
        $script:Preview = New-OneProjectPreview
        $script:Selection = @()
        (Invoke-Main) | Should -Be 0
        $script:PreviewState | Should -BeTrue
        (Test-SwDryRunMode) | Should -BeTrue
    }

    It 'PU-2 gives one [int] and nothing else in the pipeline, also for the paths that write a lot' -ForEach @(
        @{ Case = 'dry run'; Dry = $true; List = $false }
        @{ Case = 'list'; Dry = $false; List = $true }
        @{ Case = 'normal run with an empty selection'; Dry = $false; List = $false }
    ) {
        $script:Preview = New-TwoProjectPreview
        $out = @(Invoke-SwPurgeMain -DryRun $Dry -List $List)
        $out.Count | Should -Be 1
        $out[0] | Should -BeOfType [int]
    }
}

# ============================================================================
# The dry-run switch (PU-3)
# ============================================================================

Describe 'Invoke-SwPurgeMain: dry run or real run' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        $script:Preview = New-OneProjectPreview
    }
    AfterEach { Stop-Case }

    It 'PU-3 takes SWEEPR_DRY_RUN with <Label> for a dry run: <Dry>, and leaves the variable at 1 or 0 afterwards' -ForEach $script:DryValues {
        Set-Env 'SWEEPR_DRY_RUN' $Value
        (Invoke-Main) | Should -Be 0
        if ($Dry) {
            (Test-Called 'frame') | Should -BeTrue
            (Test-Called 'select') | Should -BeFalse
            [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeExactly '1'
        }
        else {
            (Test-Called 'select') | Should -BeTrue
            [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeExactly '0'
        }
        (Test-SwDryRunMode) | Should -BeTrue
        Test-NothingRemoved | Should -BeTrue
    }

    It 'PU-3 takes -DryRun for a dry run also when SWEEPR_DRY_RUN is 0, and sets the variable to 1' {
        Set-Env 'SWEEPR_DRY_RUN' '0'
        (Invoke-Main -DryRun) | Should -Be 0
        (Test-Called 'select') | Should -BeFalse
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeExactly '1'
    }

    It 'PU-3 S-17 keeps the dry-run state at true until the answer y: it is true for the search, the selection and the question' {
        $script:Seen = [System.Collections.Generic.List[bool]]::new()
        $app = (New-OneProjectPreview).Projects[0]
        $script:Selection = @($app.Artifacts[0])
        Mock Select-SwPurgeArtifacts { $script:Seen.Add((Test-SwDryRunMode)); $script:Selection }
        Mock Read-Host { $script:Seen.Add((Test-SwDryRunMode)); 'n' }
        $script:SweeprDryRunMode = $false
        (Invoke-Main) | Should -Be 0
        @($script:Seen) | Should -Be @($true, $true)
        $script:PreviewState | Should -BeTrue
    }
}

# ============================================================================
# The error path (PU-4)
# ============================================================================

Describe 'Invoke-SwPurgeMain: errors' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
    }
    AfterEach { Stop-Case }

    It 'PU-4 gives 1 and a line with the message when the preview throws, calls no delete helper, and does not throw' {
        Mock Get-SwPurgePreview { throw 'boom' }
        (Invoke-Main) | Should -Be 1
        (Get-AllText) | Should -Match 'boom'
        Test-NothingRemoved | Should -BeTrue
    }

    It 'PU-4 S-14 replaces control characters of the message of the error by spaces' {
        Mock Get-SwPurgePreview { throw ('boom' + [char]27 + '[31m' + [char]9 + 'tail') }
        (Invoke-Main) | Should -Be 1
        $raw = Get-RawAll
        $raw | Should -Match 'boom'
        $raw.IndexOf([char]27) | Should -Be -1
        (Test-ControlChar $raw) | Should -BeFalse
    }

    It 'PU-4 PU-28 S-14 gives 1, no JSON, an empty $script:SwPurgeListJson, and the message on the diagnostic channel without control characters, for -List with JSON output' {
        $script:AsJson = $true
        Mock Get-SwPurgePreview { throw ('boom' + [char]27 + '[31m') }
        (Invoke-Main -List) | Should -Be 1
        $script:SwPurgeListJson | Should -BeNullOrEmpty
        @($script:Diag | Where-Object { $_ -match 'boom' }).Count | Should -BeGreaterThan 0
        foreach ($line in @($script:Diag)) { $line.IndexOf([char]27) | Should -Be -1 }
        $script:HostLines.Count | Should -Be 0
    }

    It 'PU-4 gives 1 when the selection throws, and the dry-run state is true again' {
        $script:Preview = New-OneProjectPreview
        Mock Select-SwPurgeArtifacts { throw 'selection failure' }
        (Invoke-Main) | Should -Be 1
        (Get-AllText) | Should -Match 'selection failure'
        (Test-SwDryRunMode) | Should -BeTrue
        Test-NothingRemoved | Should -BeTrue
    }

    It 'PU-4 S-17 S-16 gives 1 when the removal throws after the answer y, and the dry-run state is true again (finally)' {
        $script:Preview = New-OneProjectPreview
        $script:Selection = @($script:Preview.Projects[0].Artifacts[0])
        $script:Answer = 'y'
        Mock Remove-SwPurgeArtifacts { $script:Calls.Add('remove'); throw 'removal failure' }
        (Invoke-Main) | Should -Be 1
        (Get-AllText) | Should -Match 'removal failure'
        (Test-SwDryRunMode) | Should -BeTrue
    }

    It 'PU-4 gives 1 when the list throws' {
        $script:Preview = New-OneProjectPreview
        Mock Show-SwPurgeList { throw 'list failure' }
        (Invoke-Main -DryRun) | Should -Be 1
        (Get-AllText) | Should -Match 'list failure'
    }
}

# ============================================================================
# --paths with the real editor way (PU-2, PU-9)
# ============================================================================

Describe 'Invoke-SwPurgeMain: --paths with the real editor way' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
    }
    AfterEach { Stop-Case }

    It 'PU-2 PU-9 makes the file and starts the editor once for -Paths -DryRun, and leaves the dry-run state and SWEEPR_DRY_RUN as they are' {
        $script:SweeprDryRunMode = $false
        (Invoke-Main -Paths -DryRun) | Should -Be 0
        [System.IO.File]::Exists((P $script:Config.ConfigPath 'purge_paths.txt')) | Should -BeTrue
        (Get-CallCount 'start-process') | Should -Be 1
        $script:SweeprDryRunMode | Should -BeFalse
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeNullOrEmpty
        (Test-Called 'preview') | Should -BeFalse
    }

    It 'PU-2 PU-9 gives 1 and a message and starts no editor when ConfigPath is empty' {
        $script:Config = @{ ConfigPath = ''; CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        (Invoke-Main -Paths) | Should -Be 1
        (Test-Called 'start-process') | Should -BeFalse
        (Get-AllText).Length | Should -BeGreaterThan 0
    }
}

# ============================================================================
# Help (PU-5)
# ============================================================================

Describe 'Show-SwPurgeHelp' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        Mock Get-SwPurgeDriveType { 'Fixed' }
    }
    AfterEach { Stop-Case }

    It 'PU-5 F-1 writes text with the command, every option, node_modules and the words recent, venv and no git' {
        Show-SwPurgeHelp
        $text = Get-AllText
        foreach ($word in 'sw purge', '--dry-run', '--list', '--paths', '--debug', '--help', 'node_modules', 'recent', 'venv', 'no git') {
            $text.Contains($word) | Should -BeTrue -Because $word
        }
    }

    It 'PU-5 F-1 does not name vendor or *.log' {
        Show-SwPurgeHelp
        $text = Get-AllText
        $text | Should -Not -Match 'vendor'
        $text.Contains('*.log') | Should -BeFalse
    }

    It 'PU-5 names the short form of each option' {
        Show-SwPurgeHelp
        $text = Get-AllText
        $text | Should -Match '(?<![\w-])-p(?![\w-])'
        $text | Should -Match '(?<![\w-])-d(?![\w-])'
        $text | Should -Match '(?<![\w-])-h(?![\w-])'
    }

    It 'PU-5 says that deleting is final and never happens without an interactive console' {
        Show-SwPurgeHelp
        $text = Get-AllText
        $text | Should -Match '(?i)permanent|cannot be undone|forever|irrevers|no recycle|not .{0,20}recycle'
        $text | Should -Match '(?i)console'
    }

    It 'PU-5 names the standard folders and the folder of purge_paths.txt' {
        Show-SwPurgeHelp
        $text = Get-AllText
        $text.Contains((P $script:Profile 'Documents' 'GitHub')) | Should -BeTrue
        $text.Contains((P $script:Profile 'source' 'repos')) | Should -BeTrue
        $text | Should -Match 'purge_paths\.txt'
        $text.Contains($script:Config.ConfigPath) | Should -BeTrue
    }

    It 'PU-5 says that a folder on a drive that is not fixed is not searched, and does not check it' {
        Mock Get-SwPurgeDriveType { 'Network' }
        Show-SwPurgeHelp
        (Get-AllText) | Should -Match '(?i)not searched'
    }

    It 'PU-5 writes only on the host, makes no file or folder, and does not need a data folder' {
        $listing = Get-Listing $script:Work
        Show-SwPurgeHelp
        Same-Listing (Get-Listing $script:Work) $listing | Should -BeTrue
        [System.IO.Directory]::Exists($script:Data) | Should -BeFalse
        $script:Ops.Count | Should -Be 0
    }

    It 'PU-5 PU-43 S-14 passes every path in the text through the cleaning of control characters' {
        Set-Env 'USERPROFILE' ((P $script:Work 'profile') + [char]27 + '[31mx')
        Show-SwPurgeHelp
        (Get-RawAll).IndexOf([char]27) | Should -Be -1
    }

    It 'PU-5 gives nothing in the pipeline' {
        $out = @(Show-SwPurgeHelp)
        $out.Count | Should -Be 0
    }
}

# ============================================================================
# Without an interactive console (PU-30, S-2, S-3)
# ============================================================================

Describe 'Invoke-SwPurgeMain: without an interactive console' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        $script:Interactive = $false
        $script:Preview = New-TwoProjectPreview
    }
    AfterEach { Stop-Case }

    It 'PU-30 writes the list and the hint, gives 1, deletes nothing, and keeps the dry-run state and SWEEPR_DRY_RUN at true and 1' {
        (Invoke-Main) | Should -Be 1
        $text = Get-AllText
        $text | Should -Match 'needs an interactive console to delete'
        $text.Contains('~' + $script:Sep + 'app') | Should -BeTrue
        Test-NothingRemoved | Should -BeTrue
        (Test-SwDryRunMode) | Should -BeTrue
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -BeExactly '1'
        $script:PreviewState | Should -BeTrue
    }

    It 'PU-30 asks no key, no question, makes no selection and clears nothing' {
        (Invoke-Main) | Should -Be 1
        foreach ($name in 'key', 'read-host', 'select', 'clear-host', 'clear-input') { (Test-Called $name) | Should -BeFalse -Because $name }
    }

    It 'PU-30 asks for the console before the search' {
        (Invoke-Main) | Should -Be 1
        $script:Calls.IndexOf('console') | Should -BeLessThan $script:Calls.IndexOf('preview')
    }

    It 'PU-30 writes the list as text, never as JSON, also when the output is redirected and the JSON switch would be on' {
        $script:AsJson = $true
        (Invoke-Main) | Should -Be 1
        $script:SwPurgeListJson | Should -BeNullOrEmpty
        (Get-AllText).Contains('~' + $script:Sep + 'app') | Should -BeTrue
    }

    It 'PU-30 writes the hint on the diagnostic channel when the standard output is redirected' {
        Mock Test-SwOutputRedirected { $true }
        (Invoke-Main) | Should -Be 1
        @($script:Diag | Where-Object { $_ -match 'needs an interactive console to delete' }).Count | Should -BeGreaterThan 0
    }

    It 'PU-30 gives 1 also when nothing was found' {
        $script:Preview = New-FakePreview
        (Invoke-Main) | Should -Be 1
        (Get-AllText) | Should -Match 'needs an interactive console to delete'
    }

    It 'PU-30 gives 0 for --dry-run without a console, and no hint to delete' {
        (Invoke-Main -DryRun) | Should -Be 0
        (Get-AllText) | Should -Not -Match 'needs an interactive console to delete'
    }

    It 'PU-30 gives 0 for --list without a console' {
        (Invoke-Main -List) | Should -Be 0
        (Get-AllText) | Should -Not -Match 'needs an interactive console to delete'
    }

    It 'PU-30 S-2 S-3 never removes anything, for each way of calling it without a console' -ForEach @(
        @{ Way = 'plain'; Dry = $false; List = $false }
        @{ Way = 'dry run'; Dry = $true; List = $false }
        @{ Way = 'list'; Dry = $false; List = $true }
    ) {
        $selection = @($script:Preview.Projects[0].Artifacts[0])
        $script:Selection = $selection
        $script:Answer = 'y'
        $null = Invoke-Main -DryRun:$Dry -List:$List
        Test-NothingRemoved | Should -BeTrue
        $script:Ops.Count | Should -Be 0
        (Test-SwDryRunMode) | Should -BeTrue
    }
}

# ============================================================================
# --dry-run (PU-29)
# ============================================================================

Describe 'Invoke-SwPurgeMain: --dry-run' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
    }
    AfterEach { Stop-Case }

    It 'PU-29 shows the list and the frame with the heading of a dry run, asks nothing, removes nothing, and gives 0' {
        $script:Preview = New-TwoProjectPreview
        (Invoke-Main -DryRun) | Should -Be 0
        $script:Frames.Count | Should -Be 1
        $script:Frames[0].Heading | Should -BeExactly 'Dry run complete - no changes made'
        (Get-AllText).Contains('~' + $script:Sep + 'app') | Should -BeTrue
        foreach ($name in 'key', 'read-host', 'select', 'clear-host', 'clear-input') { (Test-Called $name) | Should -BeFalse -Because $name }
        Test-NothingRemoved | Should -BeTrue
        $script:Ops.Count | Should -Be 0
    }

    It 'PU-29 runs the same way with SWEEPR_DRY_RUN=1 and no switch' {
        $script:Preview = New-TwoProjectPreview
        Set-Env 'SWEEPR_DRY_RUN' '1'
        (Invoke-Main) | Should -Be 0
        $script:Frames[0].Heading | Should -BeExactly 'Dry run complete - no changes made'
        (Test-Called 'select') | Should -BeFalse
    }

    It 'PU-29 leaves the artifacts as they are' {
        $project = New-Project $script:Base 'app'
        $listing = Get-Listing $project
        $script:Preview = New-OneProjectPreview $project
        (Invoke-Main -DryRun) | Should -Be 0
        Same-Listing (Get-Listing $project) $listing | Should -BeTrue
    }

    It 'PU-29 names the size of select all and of everything, and a line with the free space, in the details of the frame' {
        $script:Preview = New-TwoProjectPreview
        (Invoke-Main -DryRun) | Should -Be 0
        $details = @($script:Frames[0].Details) -join "`n"
        $details.Contains((Format-SwByteSize -Bytes $script:Preview.SelectAllBytes)) | Should -BeTrue
        $details.Contains((Format-SwByteSize -Bytes $script:Preview.TotalBytes)) | Should -BeTrue
        $details | Should -Match 'Free space: '
    }

    It 'PU-29 F-7 gives one line Free space with the value for the drive when all artifacts lie on one drive' {
        $project = New-FakeProject 'C:\Users\Example\code\app' @((New-ArtSpec 'node_modules' 100))
        $script:Preview = New-FakePreview @($project)
        (Invoke-Main -DryRun) | Should -Be 0
        $lines = @($script:Frames[0].Details | Where-Object { $_ -like 'Free space: *' })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '^Free space: FREE\[C:?\]$'
    }

    It 'PU-29 F-7 gives one line per drive, in the order of the letters, with the drive in brackets, for artifacts on C: and D:' {
        $c = New-FakeProject 'C:\Users\Example\code\app' @((New-ArtSpec 'node_modules' 100))
        $d = New-FakeProject 'D:\Work\other' @((New-ArtSpec 'node_modules' 200))
        $script:Preview = New-FakePreview @($d, $c)
        (Invoke-Main -DryRun) | Should -Be 0
        $lines = @($script:Frames[0].Details | Where-Object { $_ -like 'Free space: *' })
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match '^Free space: FREE\[C:?\] \(C:\)$'
        $lines[1] | Should -Match '^Free space: FREE\[D:?\] \(D:\)$'
    }

    It 'PU-29 F-7 gives one line for the system drive when there is no artifact or no drive letter' {
        $script:Preview = New-FakePreview
        (Invoke-Main -DryRun) | Should -Be 0
        $lines = @($script:Frames[0].Details | Where-Object { $_ -like 'Free space: *' })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Not -Match '\([A-Za-z]:\)$'
    }

    It 'PU-29 shows a hint and a frame with sums of 0 when no project was found' {
        $script:Preview = New-FakePreview
        (Invoke-Main -DryRun) | Should -Be 0
        $script:Frames.Count | Should -Be 1
        $script:Frames[0].Heading | Should -BeExactly 'Dry run complete - no changes made'
        (Get-AllText) | Should -Match '(?i)\bno\b|nothing'
    }

    It 'PU-29 asks the preview for the search folders of purge_paths.txt, depth 4, 15 seconds per folder, 300 in all and a size without limit' {
        $folder = New-Dir (P $script:Work 'listed')
        $null = New-Text (P $script:Config.ConfigPath 'purge_paths.txt') $folder
        (Invoke-Main -DryRun) | Should -Be 0
        @($script:PreviewBound.Keys | Sort-Object) | Should -Be @('MaxDepth', 'MaxSecondsPerRoot', 'MaxSizeFiles', 'MaxTotalSeconds', 'SearchPaths')
        $script:PreviewBound['MaxDepth'] | Should -Be 4
        $script:PreviewBound['MaxSecondsPerRoot'] | Should -Be 15
        $script:PreviewBound['MaxTotalSeconds'] | Should -Be 300
        $script:PreviewBound['MaxSizeFiles'] | Should -Be 0
        @($script:PreviewBound['SearchPaths']) | Should -Be @($folder)
    }

    It 'PU-29 PU-6 asks the preview for the standard folders when there is no purge_paths.txt' {
        (Invoke-Main -DryRun) | Should -Be 0
        @($script:PreviewBound['SearchPaths']) | Should -Be @(Get-SwPurgeDefaultRoots)
    }
}

# ============================================================================
# purge_paths.txt without an existing folder (PU-7, F-8)
# ============================================================================

Describe 'Invoke-SwPurgeMain: a purge_paths.txt that names no existing folder' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        $script:Gone = P $script:Work 'does-not-exist'
        $null = New-Text (P $script:Config.ConfigPath 'purge_paths.txt') $script:Gone
        $script:Preview = New-FakePreview @() @((New-FakeRoot $script:Gone $false $false))
    }
    AfterEach { Stop-Case }

    It 'PU-7 says that none of the folders exists and names sw purge --paths, and gives 0 with a console, and selects nothing' {
        (Invoke-Main) | Should -Be 0
        $text = Get-AllText
        $text | Should -Match 'none of the folders in purge_paths\.txt exists'
        $text | Should -Match 'sw purge --paths'
        (Test-Called 'select') | Should -BeFalse
        Test-NothingRemoved | Should -BeTrue
    }

    It 'PU-7 gives 0 for --dry-run and for --list as text, with the message' -ForEach @(
        @{ Way = '--dry-run'; Dry = $true; List = $false }
        @{ Way = '--list'; Dry = $false; List = $true }
    ) {
        (Invoke-Main -DryRun:$Dry -List:$List) | Should -Be 0
        (Get-AllText) | Should -Match 'none of the folders in purge_paths\.txt exists'
    }

    It 'PU-7 PU-30 gives 1, the message and the hint for a run without a console' {
        $script:Interactive = $false
        (Invoke-Main) | Should -Be 1
        $text = Get-AllText
        $text | Should -Match 'none of the folders in purge_paths\.txt exists'
        $text | Should -Match 'needs an interactive console to delete'
    }

    It 'PU-7 PU-28 gives the JSON with an empty projects array and the missing folder, the message on the diagnostic channel, and 0, for --list with JSON output' {
        $script:AsJson = $true
        (Invoke-Main -List) | Should -Be 0
        $json = $script:SwPurgeListJson | ConvertFrom-Json
        @($json.projects).Count | Should -Be 0
        @($json.roots).Count | Should -Be 1
        $json.roots[0].exists | Should -BeFalse
        @($script:Diag | Where-Object { $_ -match 'none of the folders in purge_paths\.txt exists' }).Count | Should -BeGreaterThan 0
        $script:HostLines.Count | Should -Be 0
    }

    It 'F-8 writes the message in exactly the spelling of the message table, in lower case' {
        (Invoke-Main -DryRun) | Should -Be 0
        (Get-AllText).Contains('none of the folders in purge_paths.txt exists') | Should -BeTrue
        (Get-AllText).Contains('sw purge --paths') | Should -BeTrue
    }

    It 'PU-4 PU-28 leaves $script:SwPurgeListJson empty and gives 1 when an error follows the building of the JSON text' {
        $script:AsJson = $true
        Mock Write-SwPurgeMessage { if ($Level -eq 'Warning') { throw 'message failure' } }
        (Invoke-Main -List) | Should -Be 1
        $script:SwPurgeListJson | Should -BeNullOrEmpty
    }

    It 'PU-7 does not say it when the file holds one folder that exists' {
        $real = New-Dir (P $script:Work 'real')
        $null = New-Text (P $script:Config.ConfigPath 'purge_paths.txt') ($script:Gone + "`n" + $real)
        $script:Preview = New-FakePreview @() @((New-FakeRoot $script:Gone $false $false), (New-FakeRoot $real $true $true))
        (Invoke-Main -DryRun) | Should -Be 0
        (Get-AllText) | Should -Not -Match 'none of the folders in purge_paths\.txt exists'
    }

    It 'PU-7 does not say it when there is no purge_paths.txt, although no standard folder exists' {
        Remove-Item -LiteralPath (P $script:Config.ConfigPath 'purge_paths.txt') -Force
        $script:Preview = New-FakePreview @() @((New-FakeRoot (P $script:Profile 'Code') $false $false))
        (Invoke-Main -DryRun) | Should -Be 0
        (Get-AllText) | Should -Not -Match 'none of the folders in purge_paths\.txt exists'
    }

    It 'PU-7 PU-43 S-14 shows a name of a missing folder from the file without control characters' {
        $bad = $script:Gone + [char]27 + '[31mb'
        $null = New-Text (P $script:Config.ConfigPath 'purge_paths.txt') $bad
        $script:Preview = New-FakePreview @() @((New-FakeRoot $bad $false $false))
        (Invoke-Main -DryRun) | Should -Be 0
        (Get-RawAll).IndexOf([char]27) | Should -Be -1
    }
}

# ============================================================================
# --list: text and JSON (PU-28)
# ============================================================================

Describe 'Invoke-SwPurgeMain: --list' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        $script:Preview = New-TwoProjectPreview
    }
    AfterEach { Stop-Case }

    It 'PU-28 gives 0 and only the code in the pipeline, keeps the JSON text in $script:SwPurgeListJson, and writes nothing else, with JSON output' {
        $script:AsJson = $true
        $out = @(Invoke-SwPurgeMain -List $true)
        $out.Count | Should -Be 1
        $out[0] | Should -Be 0
        $out[0] | Should -BeOfType [int]
        $script:SwPurgeListJson | Should -Not -BeNullOrEmpty
        $json = $script:SwPurgeListJson | ConvertFrom-Json
        @($json.projects).Count | Should -Be 2
        foreach ($project in @($json.projects)) {
            foreach ($artifact in @($project.artifacts)) { $artifact.PSObject.Properties.Name | Should -Contain 'selected_by_default' }
        }
    }

    It 'PU-28 writes nothing on the host, no info, warning or success line, no spinner, no frame, with JSON output' {
        $script:AsJson = $true
        (Invoke-Main -List) | Should -Be 0
        $script:HostLines.Count | Should -Be 0
        @($script:Log | Where-Object { -not $_.StartsWith('DEBUG|') }).Count | Should -Be 0
        (Test-Called 'spinner') | Should -BeFalse
        (Test-Called 'frame') | Should -BeFalse
    }

    It 'PU-28 gives the JSON no information record on the information stream' {
        $script:AsJson = $true
        $all = @(& { Invoke-SwPurgeMain -List $true } 6>&1)
        @($all | Where-Object { $_ -is [System.Management.Automation.InformationRecord] }).Count | Should -Be 0
    }

    It 'PU-28 gives 0 and the JSON also when the result is not complete' {
        $script:AsJson = $true
        $script:Preview = New-FakePreview @() @((New-FakeRoot $script:Base $true $true $true)) -Skipped 3
        (Invoke-Main -List) | Should -Be 0
        ($script:SwPurgeListJson | ConvertFrom-Json).complete | Should -BeFalse
    }

    It 'PU-28 PU-27 shows the text list on the host and keeps $script:SwPurgeListJson empty when the output is not redirected' {
        $script:AsJson = $false
        (Invoke-Main -List) | Should -Be 0
        $script:SwPurgeListJson | Should -BeNullOrEmpty
        (Get-AllText).Contains('~' + $script:Sep + 'app') | Should -BeTrue
        (Test-Called 'frame') | Should -BeFalse
    }

    It 'PU-28 PU-7 sends a warning of an unreadable purge_paths.txt through the diagnostic channel, not through the warning writer, with JSON output' {
        $script:AsJson = $true
        $null = New-Text (P $script:Config.ConfigPath 'purge_paths.txt') $script:Base
        Mock Read-SwListBytes { throw 'cannot read the list' }
        (Invoke-Main -List) | Should -Be 0
        @($script:Diag | Where-Object { $_ -match 'purge_paths\.txt' }).Count | Should -BeGreaterThan 0
        @($script:Log | Where-Object { $_.StartsWith('WARN|') }).Count | Should -Be 0
    }

    It 'PU-28 writes no operations log, no file, and does not start a delete helper' {
        $script:AsJson = $true
        $listing = Get-Listing $script:Work
        (Invoke-Main -List) | Should -Be 0
        Same-Listing (Get-Listing $script:Work) $listing | Should -BeTrue
        $script:Ops.Count | Should -Be 0
        Test-NothingRemoved | Should -BeTrue
    }
}

# ============================================================================
# Selection, confirmation and the dry-run state (PU-35, PU-36, S-2, S-17)
# ============================================================================

Describe 'Invoke-SwPurgeMain: selection and confirmation' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        $script:Preview = New-TwoProjectPreview
        $script:Selection = @((Get-AllArtifacts $script:Preview.Projects)[0])
    }
    AfterEach { Stop-Case }

    It 'PU-36 starts the removal after the answer <Label>: with the state false, then true again; the result is 0' -ForEach $script:Confirming {
        $script:Answer = $Value
        (Invoke-Main) | Should -Be 0
        (Get-CallCount 'remove') | Should -Be 1
        $script:RemoveState | Should -BeFalse
        (Test-SwDryRunMode) | Should -BeTrue
        $script:Modes | Should -Contain $false
    }

    It 'PU-36 gives the removal the selected artifacts and the projects of the list' {
        $script:Answer = 'y'
        (Invoke-Main) | Should -Be 0
        @($script:RemoveArgs.Artifacts).Count | Should -Be 1
        [object]::ReferenceEquals($script:RemoveArgs.Artifacts[0], $script:Selection[0]) | Should -BeTrue
        @($script:RemoveArgs.Projects).Count | Should -Be 2
    }

    It 'PU-36 S-2 S-17 starts no removal after the answer <Label>, and the dry-run state was never false' -ForEach $script:Answers {
        $script:Answer = $Value
        (Invoke-Main) | Should -Be 0
        (Test-Called 'remove') | Should -BeFalse
        Test-NothingRemoved | Should -BeTrue
        $script:Modes | Should -Not -Contain $false
        (Test-SwDryRunMode) | Should -BeTrue
        (Get-AllText) | Should -Match '(?i)cancel|abort|nothing'
    }

    It 'PU-35 gives 0 and a line that nothing is selected, asks no question and removes nothing, for an empty selection' {
        $script:Selection = @()
        (Invoke-Main) | Should -Be 0
        (Test-Called 'read-host') | Should -BeFalse
        (Test-Called 'remove') | Should -BeFalse
        (Get-AllText) | Should -Match '(?i)nothing|no .*selected'
    }

    It 'PU-35 does not start the selection and gives 0 when no project was found' {
        $script:Preview = New-FakePreview
        (Invoke-Main) | Should -Be 0
        (Test-Called 'select') | Should -BeFalse
        (Test-Called 'read-host') | Should -BeFalse
        (Get-AllText) | Should -Match '(?i)\bno\b|nothing'
    }

    It 'PU-36 PU-44 clears the input directly before the question, which is asked through Read-Host with a question as the first argument' {
        $script:Answer = 'n'
        (Invoke-Main) | Should -Be 0
        $at = $script:Calls.IndexOf('read-host')
        $at | Should -BeGreaterThan 0
        $script:Calls[$at - 1] | Should -BeExactly 'clear-input'
        $script:Questions[0].Length | Should -BeGreaterThan 0
    }

    It 'PU-36 shows the selected artifacts by project before the question: display path, relative path, size, and a note for venv, no git and recent' {
        $recent = New-FakeProject (P $script:Base 'rec') @((New-ArtSpec 'node_modules' 4096), (New-ArtSpec 'build' 2048 -NoGit), (New-ArtSpec '.venv' 1024 -VirtualEnv)) -Recent -DisplayPath ('~' + $script:Sep + 'rec')
        $script:Preview = New-FakePreview @($recent)
        $script:Selection = @(Get-AllArtifacts @($recent))
        $script:Answer = 'n'
        (Invoke-Main) | Should -Be 0
        $text = (@($script:HostLines) + @($script:Log)) -join "`n"
        foreach ($word in ('~' + $script:Sep + 'rec'), 'node_modules', 'build', '.venv', 'venv', 'no git', 'recent') { $text.Contains($word) | Should -BeTrue -Because $word }
        $text.Contains((Format-SwByteSize -Bytes 4096)) | Should -BeTrue
        $text | Should -Match '(?i)permanent|cannot be undone|forever|irrevers|no recycle|not .{0,20}recycle'
    }

    It 'PU-36 PU-22 writes at least before the total when a selected size is not complete' {
        $part = New-FakeProject (P $script:Base 'big') @((New-ArtSpec 'node_modules' 4096 -Incomplete))
        $script:Preview = New-FakePreview @($part)
        $script:Selection = @(Get-AllArtifacts @($part))
        (Invoke-Main) | Should -Be 0
        (Get-AllText) | Should -Match 'at least'
    }

    It 'PU-36 PU-43 shows a name with control characters without them' {
        $bad = New-FakeProject ((P $script:Base 'bad') + [char]27 + '[31mx') @((New-ArtSpec 'node_modules' 10))
        $script:Preview = New-FakePreview @($bad)
        $script:Selection = @(Get-AllArtifacts @($bad))
        (Invoke-Main) | Should -Be 0
        (Get-RawAll).IndexOf([char]27) | Should -Be -1
    }

    It 'PU-36 gives the question only after the selection, in this order of calls: console, search, selection, clear, question, removal' {
        $script:Answer = 'y'
        (Invoke-Main) | Should -Be 0
        $order = @($script:Calls | Where-Object { $_ -in @('console', 'preview', 'select', 'clear-input', 'read-host', 'remove') })
        $order | Should -Be @('console', 'preview', 'select', 'clear-input', 'read-host', 'remove')
    }

    It 'PU-36 offers no way around the question: with the answer given, the removal always follows the question' {
        $script:Answer = 'y'
        (Invoke-Main) | Should -Be 0
        $script:Calls.IndexOf('read-host') | Should -BeLessThan $script:Calls.IndexOf('remove')
    }
}

# ============================================================================
# The whole script in a child process (PU-1, PU-28, PU-30, S-2)
# ============================================================================

Describe 'bin\purge.ps1 as a file in a child process' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:Install = New-FakeInstall
    }

    It 'PU-28 writes exactly one JSON text to a redirected standard output for -List, ends with 0, and the object has projects and roots as arrays' {
        $result = Invoke-PurgeScript -Install $script:Install -Arguments '-List'
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 0 -Because $report
        { $null = $result.Out | ConvertFrom-Json } | Should -Not -Throw -Because $report
        $json = $result.Out | ConvertFrom-Json
        @($json.projects).Count | Should -Be 0
        ($result.Out.Trim()) | Should -Match '"projects":\s*\[\s*\]' -Because $report
        ($result.Out.Trim()) | Should -Match '"roots":\s*\[' -Because $report
        $result.Out.Trim().StartsWith('{') | Should -BeTrue -Because $report
        $result.Out.Trim().EndsWith('}') | Should -BeTrue -Because $report
    }

    It 'PU-28 creates no file below the data folder for -List' {
        $result = Invoke-PurgeScript -Install $script:Install -Arguments '-List'
        $result.ExitCode | Should -Be 0 -Because $result.Err
        [System.IO.File]::Exists((P $TestDrive 'childdata' 'config' 'purge_paths.txt')) | Should -BeFalse
    }

    It 'PU-29 shows the list and the frame of a dry run for --dry-run, and ends with 0' {
        $result = Invoke-PurgeScript -Install $script:Install -Arguments '-DryRun'
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 0 -Because $report
        $result.Out | Should -Match 'Dry run complete - no changes made' -Because $report
    }

    It 'PU-30 ends with 1 and the hint when no console is there (input and output redirected), and shows the hint on standard error' {
        $result = Invoke-PurgeScript -Install $script:Install
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 1 -Because $report
        ($result.Out + $result.Err) | Should -Match 'needs an interactive console to delete' -Because $report
        $result.Err | Should -Match 'needs an interactive console to delete' -Because $report
    }

    It 'PU-30 S-2 leaves a project in the profile of the child as it is for a run without a console' {
        $profileDir = New-Dir (P $TestDrive 'childprofile')
        $project = New-Project (P $profileDir 'Code') 'app'
        $listing = Get-Listing $project
        $result = Invoke-PurgeScript -Install $script:Install
        $result.ExitCode | Should -Be 1 -Because $result.Err
        Same-Listing (Get-Listing $project) $listing | Should -BeTrue
    }

    It 'PU-5 shows the help for -ShowHelp and ends with 0, with the text of the options' {
        $result = Invoke-PurgeScript -Install $script:Install -Arguments '-ShowHelp'
        $result.ExitCode | Should -Be 0 -Because $result.Err
        foreach ($word in 'sw purge', '--dry-run', '--list', '--paths', 'node_modules') { $result.Out.Contains($word) | Should -BeTrue -Because $word }
    }

    It 'PU-5 shows the help for the alias -h as well' {
        $result = Invoke-PurgeScript -Install $script:Install -Arguments '-h'
        $result.ExitCode | Should -Be 0 -Because $result.Err
        $result.Out.Contains('sw purge') | Should -BeTrue
    }

    It 'PU-2 ends with 0 for -DebugMode -ShowHelp and shows the help' {
        $result = Invoke-PurgeScript -Install $script:Install -Arguments '-DebugMode -ShowHelp'
        $result.ExitCode | Should -Be 0 -Because $result.Err
        $result.Out | Should -Match 'sw purge'
    }

    It 'PU-1 [W] shows the JSON of -List under Windows PowerShell 5.1 with exit 0' {
        Assert-Windows
        $powershell = (Get-Command -Name powershell.exe -ErrorAction Stop).Source
        $profileDir = New-Dir (P $TestDrive 'childprofile51')
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script:PurgeScript + '" -List'
        $result = Invoke-ChildProcess -FileName $powershell -Arguments $arguments -Environment @{ USERPROFILE = $profileDir; SWEEPR_DATA_DIR = (P $TestDrive 'childdata51'); SWEEPR_NO_OPLOG = '1' }
        $result.ExitCode | Should -Be 0 -Because $result.Err
        $json = $result.Out | ConvertFrom-Json
        @($json.roots).Count | Should -BeGreaterThan 0
    }

    It 'PU-30 [W] ends with 1 for a run in a pipeline (input redirected), and leaves the artifacts as they are' {
        Assert-Windows
        $profileDir = New-Dir (P $TestDrive 'childprofile-pipe')
        $project = New-Project (P $profileDir 'Code') 'app'
        $listing = Get-Listing $project
        $result = Invoke-PurgeScript -Install $script:Install -Environment @{ USERPROFILE = $profileDir }
        $result.ExitCode | Should -Be 1 -Because $result.Err
        Same-Listing (Get-Listing $project) $listing | Should -BeTrue
    }
}
