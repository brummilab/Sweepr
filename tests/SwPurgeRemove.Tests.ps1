# Sweepr - tests for the removal of the purge command: Remove-SwPurgeArtifacts (one call of Remove-SwItem per artifact,
# the guard bound to the artifact through its path, the dry-run state, Ctrl+C between two artifacts, the counts), the
# check right before the removal (Test-SwPurgeGuard: identity, kind, proof, git, content, in both directions, no cache),
# the real chain with substitute identities (what stays and what goes), and the summary of a real run through
# Invoke-SwPurgeMain (frame, counts, free space, abort, exit code).
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeMain, SwPurgeRoots, SwPurgeSearch, SwPurgeArtifacts, SwPurgeGit, SwPurgeList and
# SwPurgeSelect.
#
# Interface pinned here (bin\purge.ps1):
#   Remove-SwPurgeArtifacts -Artifacts -Projects   gives nothing; in the dry-run state it calls no helper; otherwise it fills
#                                                  $script:SwPurgeGuardArtifacts (path -> artifact), resets the counters, writes a head
#                                                  line per project and calls Remove-SwItem -Path <full path> -Description <RelativePath>
#                                                  -Guard { param($p) Test-SwPurgeGuard -Path $p } once per artifact, asks
#                                                  Test-SwPurgeCtrlCPressed before each call, wraps the loop in Set-SwPurgeCtrlCInput
#   Test-SwPurgeGuard -Path                        one [bool], $true only when every check passes fresh
#   Counts come only from Get-SwCleanupStats (the helper counts a removed artifact once)
#
# Seams used with Mock: Remove-SwItem (spy, or the real helper with substitute identities), Reset-SwCleanupStats,
# Set-SwPurgeCtrlCInput, Test-SwPurgeCtrlCPressed, Test-SwPurgeGuard, Invoke-SwGitQuery (a stand-in for git, or the
# real git when it is installed), Get-SwPurgeFolderMarker, Get-SwTreeItems, Get-SwPurgeReparseKind, Select-SwPurgeArtifacts,
# Read-SwPurgeKey, Read-Host, Show-SwResultFrame, Get-SwFreeSpace, the writers of the log module and the operations log.
# Real removal happens only below $TestDrive, in folders the tests made.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host. Paths on drives C: and D: for the lines with free
#     space are written as text in substitute objects.
#   - Tests marked [W] need real Windows. They are meant to fail on Linux and belong in
#     tests/linux-known-failures.txt.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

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
            foreach ($part in $rel.Split([char[]]@('\', '/'))) { $full = [System.IO.Path]::Combine($full, $part) }
            $inner = $Path
            $parts = @($rel.Split([char[]]@('\', '/')))
            if ($parts.Count -gt 1) { foreach ($part in @($parts[0..($parts.Count - 2)])) { $inner = [System.IO.Path]::Combine($inner, $part) } }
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
            Path = $Path; Name = [System.IO.Path]::GetFileName($Path.TrimEnd([char[]]@('\', '/'))); DisplayPath = $DisplayPath; Marker = $Marker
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
    $script:RootEnv = Save-Env ($script:EnvNames + @('SWEEPR_NO_OPLOG'))
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'file_ops.ps1', 'ui.ps1', 'common.ps1', 'tui_binaries.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:PurgeScript

    $script:MB = 1048576
    function script:New-GitFolder([string]$Folder) { [void][System.IO.Directory]::CreateDirectory((P $Folder '.git')) }

    # Spies for the helpers around the removal: Remove-SwItem (answers true and counts like the helper unless a result is set
    # for its path), the counters, Ctrl+C and the dry-run state. They keep what they were given.
    function script:Use-RemoveSpies {
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:Modes = [System.Collections.Generic.List[bool]]::new()
        $script:Items = [System.Collections.Generic.List[object]]::new()
        $script:ItemResults = @{}
        $script:ItemThrow = $null
        $script:CtrlCQueue = [System.Collections.Generic.Queue[bool]]::new()
        $script:CtrlCSet = [System.Collections.Generic.List[bool]]::new()
        Mock Remove-SwItem {
            $script:Calls.Add('remove-item')
            $script:Timeline.Add('CALL|remove-item|' + $Path)
            $keys = @()
            if ($null -ne $script:SwPurgeGuardArtifacts) { $keys = @($script:SwPurgeGuardArtifacts.Keys) }
            $script:Items.Add([pscustomobject]@{ Path = $Path; Description = $Description; Guard = $Guard; Recycle = [bool]$Recycle; TableKeys = $keys })
            if ($null -ne $script:ItemThrow -and $script:ItemThrow -eq $Path) { throw 'item failure' }
            if ($script:ItemResults.ContainsKey($Path)) { return [bool]$script:ItemResults[$Path] }
            $script:FilesCleaned++
            $script:TotalSizeCleaned += 8
            $true
        }
        Mock Remove-SwItems { $script:Calls.Add('remove-items') }
        Mock Clear-SwDirectoryContents { $script:Calls.Add('clear-contents') }
        Mock Remove-SwOldFiles { $script:Calls.Add('remove-old') }
        Mock Remove-SwDirectoryTree { $script:Calls.Add('remove-tree') }
        Mock Remove-SwTreeEntry { $script:Calls.Add('remove-entry') }
        Mock Reset-SwCleanupStats {
            $script:Calls.Add('reset-stats')
            $script:Timeline.Add('CALL|reset')
            $script:TotalSizeCleaned = 0
            $script:FilesCleaned = 0
            $script:TotalItems = 0
            $script:OwnerCleanups = 0
        }
        Mock Set-SwPurgeCtrlCInput { $script:CtrlCSet.Add([bool]$Enabled); $script:Timeline.Add('CALL|ctrlc-input|' + [bool]$Enabled) }
        Mock Test-SwPurgeCtrlCPressed {
            $script:Calls.Add('ctrlc-ask')
            $script:Timeline.Add('CALL|ctrlc-ask')
            if ($script:CtrlCQueue.Count -gt 0) { return $script:CtrlCQueue.Dequeue() }
            $false
        }
        Mock Set-SwDryRunMode { $script:Modes.Add([bool]$Enabled); $script:SweeprDryRunMode = [bool]$Enabled }
    }
    function script:Initialize-RemoveCase {
        Initialize-Case
        Use-RemoveSpies
        $script:Base2 = P $script:Work 'second'
    }
    function script:New-TwoFakeProjects {
        $one = New-FakeProject (P $script:Base 'shop' 'frontend') @((New-ArtSpec 'node_modules' 8192), (New-ArtSpec 'dist' 4096)) -DisplayPath ('~' + $script:Sep + 'shop' + $script:Sep + 'frontend')
        $two = New-FakeProject (P $script:Base 'blog' 'frontend') @((New-ArtSpec 'node_modules' 8192)) -DisplayPath ('~' + $script:Sep + 'blog' + $script:Sep + 'frontend')
        , @($one, $two)
    }
    function script:Test-NoHelperCalled { -not ((Test-Called 'remove-item') -or (Test-Called 'remove-items') -or (Test-Called 'clear-contents') -or (Test-Called 'remove-old') -or (Test-Called 'remove-tree') -or (Test-Called 'remove-entry')) }
    function script:Invoke-WithDecoys([scriptblock]$Block, $Argument) {
        $p = 'WRONG-p'
        $Path = 'WRONG-path'
        $Artifact = 'WRONG-artifact'
        $artifacts = 'WRONG-artifacts'
        & $Block $Argument
    }

    # ---- the real chain: real tree, real preview, substitute identities, real helper ---------------------------------------

    # A project below the search folder; gives the preview. $Repo: a real repository whose .gitignore names node_modules.
    function script:New-RealProject {
        param([string]$Name = 'app', [string[]]$Files = @('package.json'), [string[]]$Folders = @('node_modules'), [int]$Bytes = 8192, [switch]$Repo)
        $project = New-Project $script:Base $Name -Files $Files -Folders $Folders -Bytes $Bytes
        if ($Repo) { New-TestRepo $project @('node_modules/') }
        $project
    }
    # Puts the artifacts of a preview into the table the guard reads, the way Remove-SwPurgeArtifacts does.
    function script:Set-GuardTable($Preview) {
        $table = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($artifact in @(Get-Artifacts $Preview)) { $table[[string]$artifact.Path] = $artifact }
        $script:SwPurgeGuardArtifacts = $table
    }
    function script:New-FakeLinkItem([string]$Path, [bool]$Folder) {
        $attributes = [System.IO.FileAttributes]::ReparsePoint
        if ($Folder) { $attributes = $attributes -bor [System.IO.FileAttributes]::Directory }
        [pscustomobject]@{ Name = [System.IO.Path]::GetFileName($Path); FullName = $Path; Attributes = $attributes; PSIsContainer = $Folder; Length = [long]0 }
    }
    function script:Assert-GuardIs($Artifact, [bool]$Expected) {
        $answers = @(Test-SwPurgeGuard -Path ([string]$Artifact.Path))
        $answers.Count | Should -Be 1
        $answers[0] | Should -BeOfType [bool]
        $answers[0] | Should -Be $Expected
    }
    function script:Skip-NoGit { if ($null -eq $script:GitExe) { Set-ItResult -Skipped -Because 'git is not installed'; return $true }; $false }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The removal loop with spies (PU-37, PU-39, PU-44, S-1, S-17, S-21)
# ============================================================================

Describe 'Remove-SwPurgeArtifacts: the calls' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RemoveCase
        $script:SweeprDryRunMode = $false
        $script:Projects = New-TwoFakeProjects
        $script:Artifacts = @((Get-AllArtifacts $script:Projects)[0..2])
    }
    AfterEach { Stop-Case }

    It 'PU-37 S-17 calls no helper in the dry-run state, not even the counters and Ctrl+C, writes one line, and leaves the state' {
        $script:SweeprDryRunMode = $true
        $out = @(Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects)
        $out.Count | Should -Be 0
        Test-NoHelperCalled | Should -BeTrue
        (Test-Called 'reset-stats') | Should -BeFalse
        $script:CtrlCSet.Count | Should -Be 0
        (Test-Called 'ctrlc-ask') | Should -BeFalse
        $script:Modes.Count | Should -Be 0
        (Test-SwDryRunMode) | Should -BeTrue
        (Get-AllText) | Should -Match '(?i)nothing|no change|not removed|dry'
    }

    It 'PU-37 S-3 treats a dry-run state that is missing as a dry run: no helper is called' {
        Remove-Variable -Name SweeprDryRunMode -Scope Script -ErrorAction SilentlyContinue
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        Test-NoHelperCalled | Should -BeTrue
    }

    It 'PU-37 S-17 does not set the dry-run state, whatever it is' -ForEach @(
        @{ State = $true }
        @{ State = $false }
    ) {
        $script:SweeprDryRunMode = $State
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $script:Modes.Count | Should -Be 0
        $script:SweeprDryRunMode | Should -Be $State
    }

    It 'PU-37 S-1 calls Remove-SwItem once for each artifact, with the full path, the relative path as description, a guard and no -Recycle, and no other helper' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $script:Items.Count | Should -Be 3
        for ($i = 0; $i -lt 3; $i++) {
            $script:Items[$i].Path | Should -Be $script:Artifacts[$i].Path
            $script:Items[$i].Description | Should -Be $script:Artifacts[$i].RelativePath
            $script:Items[$i].Guard | Should -BeOfType [scriptblock]
            $script:Items[$i].Recycle | Should -BeFalse
        }
        foreach ($name in 'remove-items', 'clear-contents', 'remove-old', 'remove-tree', 'remove-entry') { (Test-Called $name) | Should -BeFalse -Because $name }
    }

    It 'PU-37 gives nothing in the pipeline' {
        $out = @(Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects)
        $out.Count | Should -Be 0
    }

    It 'PU-37 resets the counters once, before the first removal' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        (Get-CallCount 'reset-stats') | Should -Be 1
        $script:Timeline.IndexOf('CALL|reset') | Should -BeLessThan ($script:Timeline.FindIndex({ param($x) $x.StartsWith('CALL|remove-item|') }))
    }

    It 'PU-37 writes a head line with the display path for each project that has a chosen artifact, before its artifacts, and none for the others' {
        $chosen = @($script:Projects[1].Artifacts[0])
        $null = Remove-SwPurgeArtifacts -Artifacts $chosen -Projects $script:Projects
        $texts = @($script:Timeline | Where-Object { $_.StartsWith('TEXT|') })
        $head = '~' + $script:Sep + 'blog' + $script:Sep + 'frontend'
        $at = $script:Timeline.FindIndex({ param($x) $x.StartsWith('TEXT|') -and $x.Contains('blog') })
        $at | Should -BeGreaterOrEqual 0
        $at | Should -BeLessThan $script:Timeline.IndexOf('CALL|remove-item|' + $chosen[0].Path)
        (@($script:Timeline) -join "`n").Contains('shop') | Should -BeFalse
        (@($texts) -join "`n").Contains($head) | Should -BeTrue
    }

    It 'PU-37 keeps the order of the selection: the head line of the first project, its artifacts, then the next project' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        @($script:Items | ForEach-Object { $_.Path }) | Should -Be @($script:Artifacts | ForEach-Object { $_.Path })
        $shop = $script:Timeline.FindIndex({ param($x) $x.StartsWith('TEXT|') -and $x.Contains('shop') })
        $blog = $script:Timeline.FindIndex({ param($x) $x.StartsWith('TEXT|') -and $x.Contains('blog') })
        $shop | Should -BeLessThan $blog
    }

    It 'PU-37 fills $script:SwPurgeGuardArtifacts with the chosen artifacts during the loop and empties it afterwards' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        @($script:Items[0].TableKeys).Count | Should -Be 3
        foreach ($artifact in $script:Artifacts) { @($script:Items[0].TableKeys | Where-Object { (Fold $_) -eq (Fold $artifact.Path) }).Count | Should -Be 1 }
        $table = $script:SwPurgeGuardArtifacts
        if ($null -ne $table) { @($table.Keys).Count | Should -Be 0 }
    }

    It 'PU-37 empties the table also when a removal throws' {
        $script:ItemThrow = $script:Artifacts[1].Path
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $table = $script:SwPurgeGuardArtifacts
        if ($null -ne $table) { @($table.Keys).Count | Should -Be 0 }
    }

    It 'PU-37 S-21 hands over a guard of the form { param($p) ... Test-SwPurgeGuard -Path $p } that reads no variable of the caller' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $guard = $script:Items[0].Guard
        $ast = $guard.Ast
        $ast.ParamBlock | Should -Not -BeNullOrEmpty
        @($ast.ParamBlock.Parameters).Count | Should -Be 1
        $ast.ParamBlock.Parameters[0].Name.VariablePath.UserPath | Should -BeExactly 'p'
        $names = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.VariableExpressionAst] }, $true) | ForEach-Object { $_.VariablePath.UserPath } | Where-Object { $_ -notin @('true', 'false', 'null') } | Select-Object -Unique)
        @($names | Where-Object { $_ -ne 'p' }).Count | Should -Be 0 -Because ($names -join ',')
        $commands = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() })
        $commands | Should -Contain 'Test-SwPurgeGuard'
    }

    It 'PU-37 S-21 asks the guard for the path it is given, and for no variable of the scope it is called from' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $script:Asked = [System.Collections.Generic.List[object]]::new()
        Mock Test-SwPurgeGuard { $script:Asked.Add($Path); $true }
        $answer = Invoke-WithDecoys $script:Items[0].Guard 'RIGHT'
        @($answer).Count | Should -Be 1
        $answer | Should -BeTrue
        $script:Asked[0] | Should -BeExactly 'RIGHT'
        $null = & $script:Items[0].Guard
        [string]::IsNullOrEmpty([string]$script:Asked[1]) | Should -BeTrue
    }

    It 'PU-37 counts a refused artifact as not removed with one line that names it, and goes on with the next' {
        $script:ItemResults[$script:Artifacts[0].Path] = $false
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $script:Items.Count | Should -Be 3
        $text = (@($script:HostLines) + @($script:Log)) -join "`n"
        $text | Should -Match '(?i)not removed'
        $text.Contains($script:Artifacts[0].RelativePath) | Should -BeTrue
        (Get-SwCleanupStats).FilesCleaned | Should -Be 2
    }

    It 'PU-4 PU-37 goes on after a removal that throws: the others are tried, nothing leaves the function' {
        $script:ItemThrow = $script:Artifacts[0].Path
        { $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects } | Should -Not -Throw
        $script:Items.Count | Should -Be 3
        (Get-AllText) | Should -Match '(?i)not removed'
    }

    It 'PU-44 puts Ctrl+C on before the loop and back after it, once each, also when a removal throws' {
        $script:ItemThrow = $script:Artifacts[1].Path
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        @($script:CtrlCSet) | Should -Be @($true, $false)
        $script:Timeline.IndexOf('CALL|ctrlc-input|True') | Should -BeLessThan ($script:Timeline.FindIndex({ param($x) $x.StartsWith('CALL|remove-item|') }))
    }

    It 'PU-44 asks for Ctrl+C before each removal' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        (Get-CallCount 'ctrlc-ask') | Should -Be 3
        for ($i = 0; $i -lt 3; $i++) {
            $ask = @($script:Timeline | Where-Object { $_ -like 'CALL|ctrlc-ask' -or $_ -like 'CALL|remove-item|*' })
            $ask[2 * $i] | Should -BeExactly 'CALL|ctrlc-ask'
            $ask[2 * $i + 1] | Should -BeLike 'CALL|remove-item|*'
        }
    }

    It 'PU-44 does not start the artifacts that are left after Ctrl+C, calls Remove-SwItem once, and puts Ctrl+C back' {
        $script:CtrlCQueue.Enqueue($false)
        $script:CtrlCQueue.Enqueue($true)
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $script:Items.Count | Should -Be 1
        @($script:CtrlCSet) | Should -Be @($true, $false)
        $table = $script:SwPurgeGuardArtifacts
        if ($null -ne $table) { @($table.Keys).Count | Should -Be 0 }
    }

    It 'PU-44 writes no operations log line for an artifact that was not started' {
        $script:CtrlCQueue.Enqueue($true)
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $script:Items.Count | Should -Be 0
        $script:Ops.Count | Should -Be 0
    }

    It 'S-13 PU-37 never sets the path guard of the clean command' {
        $null = Remove-SwPurgeArtifacts -Artifacts $script:Artifacts -Projects $script:Projects
        $script:SweeprCleanPathGuard | Should -BeFalse
    }
}

# ============================================================================
# The check right before the removal (PU-38, S-4, S-5, S-8, S-19, S-21)
# ============================================================================

Describe 'Test-SwPurgeGuard' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Folder = New-Dir (P $script:Work 'unused')
    }
    AfterEach { Stop-Case }

    It 'PU-38 gives one [bool] true for a fresh artifact outside a repository, and starts no git' {
        $null = New-RealProject
        Use-GitFake
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $true
        $script:GitCalls.Count | Should -Be 0
    }

    It 'PU-38 gives $false for a path that is not in the table, for an empty path, for $null and for a path of another case that names nothing' {
        $null = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        foreach ($value in (P $script:Base 'other' 'node_modules'), '', $null, '   ') {
            $answers = @(Test-SwPurgeGuard -Path $value)
            $answers.Count | Should -Be 1
            $answers[0] | Should -BeOfType [bool]
            $answers[0] | Should -BeFalse
        }
    }

    It 'PU-38 gives $false when no table exists, and does not throw' {
        $null = New-RealProject
        $preview = Get-Preview @($script:Base)
        Remove-Variable -Name SwPurgeGuardArtifacts -Scope Script -ErrorAction SilentlyContinue
        $answers = @(Test-SwPurgeGuard -Path ([string]$preview.Projects[0].Artifacts[0].Path))
        $answers.Count | Should -Be 1
        $answers[0] | Should -BeFalse
        $script:SwPurgeGuardArtifacts = $null
        (Test-SwPurgeGuard -Path ([string]$preview.Projects[0].Artifacts[0].Path)) | Should -BeFalse
    }

    It 'PU-38 S-8 gives $false when the identity of the search no longer matches' {
        $null = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = $preview.Projects[0].Artifacts[0]
        $script:FakeReplaced.Add([string]$artifact.Path)
        Assert-GuardIs $artifact $false
    }

    It 'PU-38 gives $false when the project file is gone' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Remove-Item -LiteralPath (P $project 'package.json') -Force
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 gives $false when the project file is no longer an ordinary file' {
        $null = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Mock Test-SwPurgePlainFile { $false }
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 gives $false when the proof of dist was taken away (the build script of package.json is gone)' {
        $project = New-RealProject -Folders @('dist')
        $null = New-Text (P $project 'package.json') '{"scripts":{"build":"vite build"}}'
        $preview = Get-Preview @($script:Base)
        $artifact = Find-Artifact $preview 'dist'
        $artifact | Should -Not -BeNullOrEmpty
        Set-GuardTable $preview
        Assert-GuardIs $artifact $true
        $null = New-Text (P $project 'package.json') '{"name":"x"}'
        Assert-GuardIs $artifact $false
    }

    It 'PU-38 gives $false when pyvenv.cfg of a virtual environment is gone' {
        $project = New-RealProject -Files @('requirements.txt') -Folders @('.venv')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Remove-Item -LiteralPath (P $project '.venv' 'pyvenv.cfg') -Force
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 gives $false when the artifact became a file' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Remove-Item -LiteralPath (P $project 'node_modules') -Recurse -Force
        $null = New-File (P $project 'node_modules') 4
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 S-7 gives $false when the artifact became a link' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $other = New-Dir (P $script:Work 'other')
        $null = New-File (P $other 'keep.txt') 4
        Remove-Item -LiteralPath (P $project 'node_modules') -Recurse -Force
        if (-not (New-TestLink (P $project 'node_modules') $other)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
        [System.IO.File]::Exists((P $other 'keep.txt')) | Should -BeTrue
    }

    It 'PU-38 S-5 gives $false when a .git has come into the artifact since the search' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $null = New-File (P $project 'node_modules' 'child' '.git' 'HEAD') 4
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 walks the artifact once, fresh, and does not take the walk of the search' {
        $null = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $script:Walks = 0
        Mock Get-SwTreeItems { $script:Walks++; @() }
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $true
        $script:Walks | Should -Be 1
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $true
        $script:Walks | Should -Be 2
    }

    It 'PU-38 gives $false when the walk throws, or lists a link of another kind than a junction, and $true for a junction' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = $preview.Projects[0].Artifacts[0]
        Mock Get-SwTreeItems { throw 'walk failure' }
        Assert-GuardIs $artifact $false
        $script:FakeLink = P $project 'node_modules' 'dep'
        Mock Get-SwTreeItems { New-FakeLinkItem $script:FakeLink $true }
        Mock Get-SwPurgeReparseKind { 'other' }
        Assert-GuardIs $artifact $false
        Mock Get-SwPurgeReparseKind { 'junction' }
        Assert-GuardIs $artifact $true
    }

    It 'PU-38 S-19 gives $false and starts no git when the marker of the project or an ancestor is unknown or other' -ForEach @(
        @{ Answer = 'unknown' }
        @{ Answer = 'other' }
    ) {
        $project = New-RealProject
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = $preview.Projects[0].Artifacts[0]
        $script:GitCalls.Clear()
        $script:MarkerAnswer = $Answer
        Mock Get-SwPurgeFolderMarker { $script:MarkerAnswer }
        Assert-GuardIs $artifact $false
        $script:GitCalls.Count | Should -Be 0
    }

    It 'PU-38 asks again for the repository when it is called: the marker of the project and of every ancestor is asked each time, no cache' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = $preview.Projects[0].Artifacts[0]
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwPurgeFolderMarker { $script:Asked.Add((Fold $Folder)); 'none' }
        Assert-GuardIs $artifact $true
        $first = $script:Asked.Count
        $first | Should -BeGreaterThan 1
        $script:Asked | Should -Contain (Fold $project)
        $script:Asked | Should -Contain (Fold $script:Base)
        Assert-GuardIs $artifact $true
        $script:Asked.Count | Should -Be (2 * $first)
    }

    It 'PU-38 asks git twice for an artifact in a repository, with its own name only, ls-files first, and gives $true when it is ignored and not tracked' {
        $project = New-RealProject -Folders @('node_modules', '__pycache__') -Files @('package.json', 'requirements.txt')
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules', '__pycache__')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = Find-Artifact $preview 'node_modules'
        $script:GitCalls.Clear()
        Assert-GuardIs $artifact $true
        $script:GitCalls.Count | Should -Be 2
        $script:GitCalls[0].Arguments[0] | Should -BeExactly 'ls-files'
        $script:GitCalls[1].Arguments[0] | Should -BeExactly 'check-ignore'
        $script:GitCalls[0].ProjectPath | Should -Be $project
        $script:GitCalls[0].Arguments | Should -Contain ':(literal,icase)node_modules'
        $script:GitCalls[0].Arguments | Should -Not -Contain ':(literal,icase)__pycache__'
        $script:GitCalls[1].Arguments | Should -Contain 'node_modules'
        $script:GitCalls[1].Arguments | Should -Not -Contain '__pycache__'
    }

    It 'PU-38 S-4 gives $false when git lists the artifact as tracked now, and does not remember the earlier answer' {
        $project = New-RealProject
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = $preview.Projects[0].Artifacts[0]
        Assert-GuardIs $artifact $true
        $script:GitTracked = @('node_modules/x.js')
        Assert-GuardIs $artifact $false
        $script:GitTracked = @()
        Assert-GuardIs $artifact $true
    }

    It 'PU-38 gives $false when git does not call the artifact ignored any more' {
        $project = New-RealProject
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $script:GitIgnored = @()
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 S-11 gives $false when a git query fails: <Mode>' -ForEach @(
        @{ Mode = 'fail1' }
        @{ Mode = 'fail2' }
        @{ Mode = 'empty2' }
    ) {
        $project = New-RealProject
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $script:GitMode = $Mode
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 gives $false when a repository has come since the search (the search found none)' {
        $project = New-RealProject -Folders @('node_modules')
        Use-GitFake -Ignored @('node_modules')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $preview.Projects[0].Artifacts[0].InRepository | Should -BeFalse
        New-GitFolder $project
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 gives $false when the repository of the search is gone (the .git was renamed)' {
        $project = New-RealProject
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $preview.Projects[0].Artifacts[0].InRepository | Should -BeTrue
        Rename-Item -LiteralPath (P $project '.git') -NewName '.git-renamed'
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 never throws: a failure inside gives one [bool] $false' {
        $null = New-RealProject
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Mock Get-SwPathSnapshot { throw 'snapshot failure' }
        Mock Test-SwPathSnapshot { throw 'snapshot failure' }
        Mock Get-SwPurgeFolderMarker { throw 'marker failure' }
        Mock Get-SwTreeItems { throw 'walk failure' }
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 S-4 [real git] gives $false when a file of the artifact is tracked after the search' {
        if (Skip-NoGit) { return }
        $project = New-RealProject -Repo
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = $preview.Projects[0].Artifacts[0]
        Assert-GuardIs $artifact $true
        $null = Invoke-TestGit $project @('add', '-f', 'node_modules/x.js')
        Assert-GuardIs $artifact $false
    }

    It 'PU-38 [real git] gives $false when the .gitignore line is gone after the search' {
        if (Skip-NoGit) { return }
        $project = New-RealProject -Repo
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Remove-Item -LiteralPath (P $project '.gitignore') -Force
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }

    It 'PU-38 [real git] gives $false when the search found no repository and one has been made since: with the file added by force, and without a .gitignore' {
        if (Skip-NoGit) { return }
        $project = New-RealProject -Folders @('build') -Files @('package.json')
        $null = New-Text (P $project 'package.json') '{"scripts":{"build":"x"}}'
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        $artifact = $preview.Projects[0].Artifacts[0]
        $artifact.InRepository | Should -BeFalse
        $artifact.NoGit | Should -BeTrue
        Assert-GuardIs $artifact $true
        New-TestRepo $project @()
        Assert-GuardIs $artifact $false
        $null = Invoke-TestGit $project @('add', '-f', 'build/x.js')
        Assert-GuardIs $artifact $false
    }

    It 'PU-38 [real git] gives $false when the search found a repository and its .git was renamed' {
        if (Skip-NoGit) { return }
        $project = New-RealProject -Repo
        $preview = Get-Preview @($script:Base)
        Set-GuardTable $preview
        Rename-Item -LiteralPath (P $project '.git') -NewName '.git-renamed'
        Assert-GuardIs $preview.Projects[0].Artifacts[0] $false
    }
}

# ============================================================================
# The real chain: what is removed and what stays (PU-37, PU-38, PU-39, S-4, S-8, S-13)
# ============================================================================

Describe 'Remove-SwPurgeArtifacts with the real helper' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Reset-SwCleanupStats
        $script:SweeprDryRunMode = $false
    }
    AfterEach { Stop-Case }

    It 'PU-37 PU-39 removes the artifact for good and counts its size once: 8 KiB are 8 KB, one artifact' {
        $project = New-RealProject -Bytes 8192
        $preview = Get-Preview @($script:Base)
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.Directory]::Exists((P $project 'node_modules')) | Should -BeFalse
        [System.IO.File]::Exists((P $project 'package.json')) | Should -BeTrue
        $stats = Get-SwCleanupStats
        $stats.TotalSizeKB | Should -Be 8
        $stats.FilesCleaned | Should -Be 1
        $script:SwPurgeGuardArtifacts | Should -BeNullOrEmpty
    }

    It 'PU-37 S-13 removes node_modules\cookies, which the path guard of the clean command would keep, and leaves that guard off' {
        $project = New-RealProject -Folders @()
        $null = New-File (P $project 'node_modules' 'cookies' 'x.js') 100
        $preview = Get-Preview @($script:Base)
        $script:SweeprCleanPathGuard = $false
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.Directory]::Exists((P $project 'node_modules')) | Should -BeFalse
        $script:SweeprCleanPathGuard | Should -BeFalse
    }

    It 'PU-37 removes nothing in the dry-run state, leaves the files, and writes no operations log line' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        $script:SweeprDryRunMode = $true
        $listing = Get-Listing $project
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        Same-Listing (Get-Listing $project) $listing | Should -BeTrue
        $script:Ops.Count | Should -Be 0
        (Get-SwCleanupStats).FilesCleaned | Should -Be 0
    }

    It 'PU-37 writes a REMOVED line with the full path of the artifact for a real removal' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        $lines = @($script:Ops | Where-Object { $_.Action -eq 'REMOVED' })
        $lines.Count | Should -Be 1
        $lines[0].Path | Should -Be (P $project 'node_modules')
        @($script:Ops | Where-Object { $_.Action -ne 'REMOVED' }).Count | Should -Be 0
    }

    It 'PU-39 counts one artifact refused by the check as not removed: the other is removed, FilesCleaned is 1' {
        $one = New-RealProject -Name 'one'
        $two = New-RealProject -Name 'two'
        $preview = Get-Preview @($script:Base)
        $first = Find-Project $preview 'one'
        $script:FakeReplaced.Add([string]$first.Artifacts[0].Path)
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.Directory]::Exists((P $one 'node_modules')) | Should -BeTrue
        [System.IO.Directory]::Exists((P $two 'node_modules')) | Should -BeFalse
        (Get-SwCleanupStats).FilesCleaned | Should -Be 1
        (Get-AllText) | Should -Match '(?i)not removed'
    }

    It 'PU-38 S-5 leaves the artifact where a .git has come in since the search, and writes no log line for it' {
        $project = New-RealProject
        $preview = Get-Preview @($script:Base)
        $null = New-File (P $project 'node_modules' 'child' '.git' 'HEAD') 4
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.File]::Exists((P $project 'node_modules' 'x.js')) | Should -BeTrue
        $script:Ops.Count | Should -Be 0
        (Get-SwCleanupStats).FilesCleaned | Should -Be 0
    }

    It 'PU-38 leaves the artifact where a file was tracked while the helper measured it' {
        if (Skip-NoGit) { return }
        $project = New-RealProject -Repo
        $preview = Get-Preview @($script:Base)
        $script:OriginalSize = (Get-Command -Name Get-SwValidatedTreeSize -CommandType Function).ScriptBlock
        $script:TrackedRepo = $project
        Mock Get-SwValidatedTreeSize {
            $null = Invoke-TestGit $script:TrackedRepo @('add', '-f', 'node_modules/x.js')
            & $script:OriginalSize @PesterBoundParameters
        }
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.File]::Exists((P $project 'node_modules' 'x.js')) | Should -BeTrue
        (Get-SwCleanupStats).FilesCleaned | Should -Be 0
    }

    It 'PU-37 S-21 [real git] binds each guard to its own artifact: the one tracked after the search stays, the other goes' {
        if (Skip-NoGit) { return }
        $a = New-RealProject -Name 'a' -Repo
        $b = New-RealProject -Name 'b' -Repo
        $preview = Get-Preview @($script:Base)
        $null = Invoke-TestGit $a @('add', '-f', 'node_modules/x.js')
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.File]::Exists((P $a 'node_modules' 'x.js')) | Should -BeTrue
        [System.IO.Directory]::Exists((P $b 'node_modules')) | Should -BeFalse
        (Get-SwCleanupStats).FilesCleaned | Should -Be 1
        @($script:Ops | Where-Object { $_.Action -eq 'REMOVED' }).Count | Should -Be 1
    }

    It 'PU-37 S-21 gives the guard, called while the loop runs, true for its path, false for a foreign path, and false without an argument' {
        $one = New-RealProject -Name 'one'
        $preview = Get-Preview @($script:Base)
        $script:Answers = [System.Collections.Generic.List[object]]::new()
        Mock Remove-SwItem {
            $own = @(& $Guard $Path)
            $foreign = @(& $Guard (Join-Path $script:Work 'foreign'))
            $none = @(& $Guard)
            $script:Answers.Add([pscustomobject]@{ Own = $own; Foreign = $foreign; None = $none })
            $false
        }
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        $answer = $script:Answers[0]
        @($answer.Own).Count | Should -Be 1
        $answer.Own[0] | Should -BeOfType [bool]
        $answer.Own[0] | Should -BeTrue
        @($answer.Foreign).Count | Should -Be 1
        $answer.Foreign[0] | Should -BeFalse
        @($answer.None).Count | Should -Be 1
        $answer.None[0] | Should -BeFalse
    }
}

# The identity checks of the removal path need the real file identities, so these cases run without the
# substitute identities that the other cases use.
Describe 'Remove-SwPurgeArtifacts with real file identities' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case -RealIdentity
        Reset-SwCleanupStats
        $script:SweeprDryRunMode = $false
    }
    AfterEach { Stop-Case }

    It 'PU-37 S-8 [W] leaves a node_modules that was replaced by a junction after the search, and its target' {
        Assert-Windows
        $project = New-RealProject
        $preview = Get-Preview @($script:Base) -Fresh
        $other = New-Dir (P $script:Work 'other')
        $null = New-File (P $other 'keep.txt') 4
        Remove-Item -LiteralPath (P $project 'node_modules') -Recurse -Force
        [void](New-Item -ItemType Junction -Path (P $project 'node_modules') -Target $other)
        $script:Links.Add((P $project 'node_modules'))
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.File]::Exists((P $other 'keep.txt')) | Should -BeTrue
    }

    It 'PU-37 S-8 [W] leaves a folder of the same name with a new identity, and the moved original' {
        Assert-Windows
        $project = New-RealProject -Bytes 100
        $preview = Get-Preview @($script:Base)
        Rename-Item -LiteralPath (P $project 'node_modules') -NewName 'moved'
        $null = New-File (P $project 'node_modules' 'replacement.txt') 4
        $null = Remove-SwPurgeArtifacts -Artifacts @(Get-Artifacts $preview) -Projects @($preview.Projects)
        [System.IO.File]::Exists((P $project 'node_modules' 'replacement.txt')) | Should -BeTrue
        [System.IO.File]::Exists((P $project 'moved' 'x.js')) | Should -BeTrue
    }
}

# ============================================================================
# The run through Invoke-SwPurgeMain: summary, Ctrl+C, exit code (PU-36, PU-40, PU-44, S-22)
# ============================================================================

Describe 'Invoke-SwPurgeMain: a real run with the removal helper replaced by a spy' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RemoveCase
        $script:Interactive = $true
        $script:Answer = 'y'
        $script:Frames = [System.Collections.Generic.List[object]]::new()
        $script:Questions = [System.Collections.Generic.List[string]]::new()
        $script:Projects = New-TwoFakeProjects
        $script:Preview = New-FakePreview @($script:Projects)
        $script:Selection = @(Get-AllArtifacts $script:Projects)
        Mock Test-SwInteractiveOutput { $script:Calls.Add('console'); $script:Interactive }
        Mock Test-SwPurgeListAsJson { $false }
        Mock Get-SwPurgePreview { $script:Calls.Add('preview'); $script:Preview }
        Mock Select-SwPurgeArtifacts { $script:Calls.Add('select'); $script:Selection }
        Mock Read-Host { $script:Calls.Add('read-host'); $script:Questions.Add([string]$Prompt); $script:Answer }
        Mock Clear-SwPurgeInputBuffer { $script:Calls.Add('clear-input') }
        Mock Show-SwResultFrame { $script:Calls.Add('frame'); $script:Frames.Add([pscustomobject]@{ Heading = [string]$Heading; Details = @($Details) }) }
        Mock Get-SwFreeSpace { 'FREE[' + $Drive + ']' }
        Mock Get-SwConsoleSize { @{ Width = 100; Height = 40 } }
        Mock Start-SwSpinner { }
        Mock Clear-Host { $script:Calls.Add('clear-host') }
    }
    AfterEach { Stop-Case }

    It 'PU-40 shows the frame Purge complete with the size removed, from the counters of the helper, and a line with the free space, and gives 0' {
        $result = @(Invoke-SwPurgeMain)
        $result.Count | Should -Be 1
        $result[0] | Should -Be 0
        $script:Items.Count | Should -Be 3
        $script:Frames.Count | Should -Be 1
        $script:Frames[0].Heading | Should -BeExactly 'Purge complete'
        $details = @($script:Frames[0].Details) -join "`n"
        $details.Contains((Format-SwByteSize -Bytes (3 * 8 * 1024))) | Should -BeTrue
        $details | Should -Match 'Free space: '
        (Test-SwDryRunMode) | Should -BeTrue
    }

    It 'PU-40 names the number of artifacts removed' {
        $null = Invoke-SwPurgeMain
        $details = @($script:Frames[0].Details) -join "`n"
        $details | Should -Match '(?<!\d)3(?!\d)'
    }

    It 'PU-40 gives 0 and a line with the number of artifacts not removed when one was refused' {
        $script:ItemResults[$script:Selection[1].Path] = $false
        $result = @(Invoke-SwPurgeMain)
        $result[0] | Should -Be 0
        $details = @($script:Frames[0].Details) -join "`n"
        $details | Should -Match '(?i)not removed'
        $details | Should -Match '(?<!\d)1(?!\d)'
    }

    It 'PU-40 says that nothing was removed when no artifact was, and still gives 0' {
        foreach ($artifact in $script:Selection) { $script:ItemResults[$artifact.Path] = $false }
        $result = @(Invoke-SwPurgeMain)
        $result[0] | Should -Be 0
        $script:Frames[0].Heading | Should -BeExactly 'Purge complete'
        (@($script:Frames[0].Details) -join "`n") | Should -Match '(?i)nothing|no artifact|none'
    }

    It 'PU-40 F-7 writes a line with the free space for each drive of the artifacts that were tried, in the order of the letters' {
        $c = New-FakeProject 'C:\Users\Example\code\app' @((New-ArtSpec 'node_modules' 100)) -DisplayPath 'C'
        $d = New-FakeProject 'D:\Work\other' @((New-ArtSpec 'node_modules' 100)) -DisplayPath 'D'
        $script:Preview = New-FakePreview @($d, $c)
        $script:Selection = @(Get-AllArtifacts @($d, $c))
        $null = Invoke-SwPurgeMain
        $lines = @($script:Frames[0].Details | Where-Object { $_ -like 'Free space: *' })
        $lines.Count | Should -Be 2
        $lines[0] | Should -Match '\(C:\)$'
        $lines[1] | Should -Match '\(D:\)$'
    }

    It 'PU-44 gives 1 after Ctrl+C, calls the helper only for the artifacts begun, and names the abort and the number not begun in the frame' {
        $script:CtrlCQueue.Enqueue($false)
        $script:CtrlCQueue.Enqueue($true)
        $result = @(Invoke-SwPurgeMain)
        $result.Count | Should -Be 1
        $result[0] | Should -Be 1
        $script:Items.Count | Should -Be 1
        $script:Frames.Count | Should -Be 1
        $details = @($script:Frames[0].Details) -join "`n"
        $details | Should -Match '(?i)abort|interrupt|cancel|stopp'
        $details | Should -Match '(?<!\d)2(?!\d)'
        @($script:CtrlCSet) | Should -Be @($true, $false)
        (Test-SwDryRunMode) | Should -BeTrue
    }

    It 'PU-36 S-2 asks nothing and removes nothing when the answer is n, and the Ctrl+C seam is not touched' {
        $script:Answer = 'n'
        $result = @(Invoke-SwPurgeMain)
        $result[0] | Should -Be 0
        $script:Items.Count | Should -Be 0
        $script:CtrlCSet.Count | Should -Be 0
    }
}

Describe 'Invoke-SwPurgeMain: the input buffer around the real selection' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-RemoveCase
        $script:Answer = 'y'
        $script:Questions = [System.Collections.Generic.List[string]]::new()
        $script:Projects = New-TwoFakeProjects
        $script:Preview = New-FakePreview @($script:Projects)
        Mock Test-SwInteractiveOutput { $true }
        Mock Test-SwPurgeListAsJson { $false }
        Mock Get-SwPurgePreview { $script:Preview }
        Mock Read-Host { $script:Calls.Add('read-host'); $script:Questions.Add([string]$Prompt); $script:Answer }
        Mock Clear-SwPurgeInputBuffer { $script:Calls.Add('clear-input') }
        Mock Show-SwResultFrame { $script:Calls.Add('frame') }
        Mock Get-SwFreeSpace { 'FREE' }
        Mock Get-SwConsoleSize { @{ Width = 100; Height = 40 } }
        Mock Start-SwSpinner { }
        Mock Clear-Host { $script:Calls.Add('clear-host') }
        $script:KeyQueue = [System.Collections.Generic.Queue[object]]::new()
        foreach ($key in @(@(32, ' '), @(13, "`r"))) { $script:KeyQueue.Enqueue($key) }
        Mock Read-SwPurgeKey {
            $script:Calls.Add('key')
            $entry = $script:KeyQueue.Dequeue()
            [pscustomobject]@{ VirtualKeyCode = [int]$entry[0]; Character = [char]$entry[1] }
        }
    }
    AfterEach { Stop-Case }

    It 'PU-44 S-22 clears the input before the first key and again right before the question: two clears, keys in between, then the question' {
        $result = @(Invoke-SwPurgeMain)
        $result[0] | Should -Be 0
        (Get-CallCount 'clear-input') | Should -Be 2
        $order = @($script:Calls | Where-Object { $_ -in @('clear-input', 'key', 'read-host') })
        $order | Should -Be @('clear-input', 'key', 'key', 'clear-input', 'read-host')
        $script:Items.Count | Should -Be 2
    }
}
