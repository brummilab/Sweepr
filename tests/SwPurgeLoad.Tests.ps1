# Sweepr - tests for the structure of the purge command: bin\purge.ps1 and lib\clean\projects.ps1 as files
# (parameter block, loading and dot-sourcing, load markers, the functions and their parameters, the forwarding
# function of the old preview name), the check of the installation path (Get-SwPurgePathCollision), the text
# cleaning (ConvertTo-SwPurgeText), the read-only preview and the structure checks over both syntax trees
# (what the files may call).
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeMain (options, exit codes, help, lists without a console, JSON), SwPurgeRoots (search folders,
# purge_paths.txt, display path), SwPurgeSearch (projects, preview fields, time limits, recent),
# SwPurgeArtifacts (artifact list, checks, content, size), SwPurgeGit (repository detection, git queries),
# SwPurgeList (text and JSON lists), SwPurgeSelect (selection menu) and SwPurgeRemove (confirmation, removal,
# guard).
#
# Interface pinned here:
#   bin\purge.ps1        [CmdletBinding(PositionalBinding = $false)], five [switch] parameters DryRun (dry-run),
#                        List, Paths (p), DebugMode (d), ShowHelp (h); functions Invoke-SwPurgeMain,
#                        Show-SwPurgeHelp, Get-SwPurgeSearchRoots, Edit-SwPurgePaths, Select-SwPurgeArtifacts,
#                        Read-SwPurgeKey, Clear-SwPurgeInputBuffer, Set-SwPurgeCtrlCInput,
#                        Test-SwPurgeCtrlCPressed, Test-SwPurgeListAsJson, Show-SwPurgeList,
#                        ConvertTo-SwPurgeListJson, ConvertTo-SwPurgeText, Remove-SwPurgeArtifacts,
#                        Test-SwPurgeGuard, Get-SwPurgePathCollision
#   lib\clean\projects.ps1  marker $script:SWEEPR_CLEAN_PROJECTS_LOADED; functions Get-SwPurgePreview,
#                        Get-SwPurgeDefaultRoots, Get-SwPurgeDisplayPath, Invoke-SwGitQuery,
#                        Get-SwPurgeFolderMarker, Get-SwPurgeChangeState, Get-SwPurgeNow, Get-SwPurgeDriveType,
#                        Get-SwPurgeReparseKind, Test-SwPurgePlainFile, Get-SwPurgeDocumentsFolder, and the
#                        forwarding function Get-SweeprPurgePreview with the old parameters
#
# Seams used with Mock: Get-SwPurgePreview (forwarding), the delete helpers and the commands that change
# something (read-only check of the preview). Loading and the whole script are checked in child PowerShell
# processes below $TestDrive, with the environment variables pointing there, without input and without any
# real editor or removal.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host. The collision check is called with
#     the edition Desktop on every host (the pattern rules of pwsh 7 are enough); the real Windows
#     PowerShell 5.1 case is marked [W].
#   - Tests marked [W] need real Windows. They are meant to fail on Linux and belong in
#     tests/linux-known-failures.txt.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    # Function, parameter, type, default text of the parameter (empty: no default).
    $script:Signatures = @(
        @{ Function = 'Invoke-SwPurgeMain'; Parameter = 'DryRun'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Invoke-SwPurgeMain'; Parameter = 'List'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Invoke-SwPurgeMain'; Parameter = 'Paths'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Invoke-SwPurgeMain'; Parameter = 'DebugMode'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Invoke-SwPurgeMain'; Parameter = 'ShowHelp'; Type = 'System.Boolean'; Default = '$false' }
        @{ Function = 'Select-SwPurgeArtifacts'; Parameter = 'Projects'; Type = 'System.Object[]'; Default = '' }
        @{ Function = 'Set-SwPurgeCtrlCInput'; Parameter = 'Enabled'; Type = 'System.Boolean'; Default = '' }
        @{ Function = 'Show-SwPurgeList'; Parameter = 'Preview'; Type = 'System.Object'; Default = '' }
        @{ Function = 'ConvertTo-SwPurgeListJson'; Parameter = 'Preview'; Type = 'System.Object'; Default = '' }
        @{ Function = 'ConvertTo-SwPurgeText'; Parameter = 'Text'; Type = 'System.String'; Default = '' }
        @{ Function = 'Remove-SwPurgeArtifacts'; Parameter = 'Artifacts'; Type = 'System.Object[]'; Default = '' }
        @{ Function = 'Remove-SwPurgeArtifacts'; Parameter = 'Projects'; Type = 'System.Object[]'; Default = '' }
        @{ Function = 'Test-SwPurgeGuard'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwPurgePathCollision'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwPurgePathCollision'; Parameter = 'Edition'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwPurgePreview'; Parameter = 'SearchPaths'; Type = 'System.String[]'; Default = '' }
        @{ Function = 'Get-SwPurgePreview'; Parameter = 'MaxDepth'; Type = 'System.Int32'; Default = '4' }
        @{ Function = 'Get-SwPurgePreview'; Parameter = 'MaxSecondsPerRoot'; Type = 'System.Int32'; Default = '15' }
        @{ Function = 'Get-SwPurgePreview'; Parameter = 'MaxTotalSeconds'; Type = 'System.Int32'; Default = '120' }
        @{ Function = 'Get-SwPurgePreview'; Parameter = 'MaxSizeFiles'; Type = 'System.Int32'; Default = '50000' }
        @{ Function = 'Get-SwPurgeDisplayPath'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Invoke-SwGitQuery'; Parameter = 'ProjectPath'; Type = 'System.String'; Default = '' }
        @{ Function = 'Invoke-SwGitQuery'; Parameter = 'Arguments'; Type = 'System.String[]'; Default = '' }
        @{ Function = 'Get-SwPurgeFolderMarker'; Parameter = 'Folder'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwPurgeChangeState'; Parameter = 'ProjectPath'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwPurgeChangeState'; Parameter = 'Since'; Type = 'System.DateTime'; Default = '' }
        @{ Function = 'Get-SwPurgeChangeState'; Parameter = 'ExcludePaths'; Type = 'System.String[]'; Default = '' }
        @{ Function = 'Get-SwPurgeChangeState'; Parameter = 'Seconds'; Type = 'System.Double'; Default = '' }
        @{ Function = 'Get-SwPurgeDriveType'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SwPurgeReparseKind'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Test-SwPurgePlainFile'; Parameter = 'Path'; Type = 'System.String'; Default = '' }
        @{ Function = 'Get-SweeprPurgePreview'; Parameter = 'SearchPaths'; Type = 'System.String[]'; Default = '' }
        @{ Function = 'Get-SweeprPurgePreview'; Parameter = 'MaxDepth'; Type = 'System.Int32'; Default = '4' }
        @{ Function = 'Get-SweeprPurgePreview'; Parameter = 'MaxSecondsPerRoot'; Type = 'System.Int32'; Default = '15' }
        @{ Function = 'Get-SweeprPurgePreview'; Parameter = 'MaxTotalSeconds'; Type = 'System.Int32'; Default = '120' }
        @{ Function = 'Get-SweeprPurgePreview'; Parameter = 'MaxSizeFiles'; Type = 'System.Int32'; Default = '50000' }
    )
    $script:ScriptFunctions = @(
        'Invoke-SwPurgeMain', 'Show-SwPurgeHelp', 'Get-SwPurgeSearchRoots', 'Edit-SwPurgePaths', 'Select-SwPurgeArtifacts',
        'Read-SwPurgeKey', 'Clear-SwPurgeInputBuffer', 'Set-SwPurgeCtrlCInput', 'Test-SwPurgeCtrlCPressed',
        'Test-SwPurgeListAsJson', 'Show-SwPurgeList', 'ConvertTo-SwPurgeListJson', 'ConvertTo-SwPurgeText',
        'Remove-SwPurgeArtifacts', 'Test-SwPurgeGuard', 'Get-SwPurgePathCollision'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:ProjectsFunctions = @(
        'Get-SwPurgePreview', 'Get-SwPurgeDefaultRoots', 'Get-SwPurgeDisplayPath', 'Invoke-SwGitQuery', 'Get-SwPurgeFolderMarker',
        'Get-SwPurgeChangeState', 'Get-SwPurgeNow', 'Get-SwPurgeDriveType', 'Get-SwPurgeReparseKind', 'Test-SwPurgePlainFile',
        'Get-SwPurgeDocumentsFolder', 'Get-SweeprPurgePreview'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:OldNames = @(
        'Find-Projects', 'Find-ProjectArtifacts', 'Get-PurgeProjectDirectories', 'Test-PurgeArtifactKind', 'Test-PurgeArtifactContent',
        'Invoke-PurgeGit', 'Get-PurgeDisplayPath', 'Remove-ProjectArtifacts', 'Get-SearchPaths', 'Edit-SearchPaths',
        'Show-ProjectSelectionMenu', 'Show-PurgeSummary', 'Show-PurgeHelp', 'Measure-PurgeArtifactBytes'
    ) | ForEach-Object { @{ Name = $_ } }
    $script:Preferences = @(@{ Preference = 'Stop' }, @{ Preference = 'Continue' }, @{ Preference = 'SilentlyContinue' })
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

    # What the whole file changes in the process is put back after the last test. The core modules are
    # loaded here, so that a test never depends on what the files under test load themselves.
    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'file_ops.ps1', 'ui.ps1', 'common.ps1', 'tui_binaries.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:PurgeScript

    $script:PurgeAst = Get-FileAst $script:PurgeScript
    $script:ProjectsAst = Get-FileAst $script:ProjectsScript

    function script:Get-Commands($Ast) {
        $Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true)
    }
    function script:Get-CommandsNamed($Ast, [string[]]$Names) {
        @(Get-Commands $Ast | Where-Object { $name = $_.GetCommandName(); $null -ne $name -and $Names -contains $name })
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The parameter block (PU-1)
# ============================================================================

Describe 'bin\purge.ps1 parameter block' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:Block = $script:PurgeAst.ParamBlock
    }

    It 'PU-1 declares a param block' {
        $script:Block | Should -Not -BeNullOrEmpty
    }

    It 'PU-1 declares exactly the five options as [switch] parameters, and no option that deletes without menu and confirmation' {
        $names = @($script:Block.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        @($names | Sort-Object) | Should -Be @('DebugMode', 'DryRun', 'List', 'Paths', 'ShowHelp')
        foreach ($parameter in $script:Block.Parameters) {
            $parameter.StaticType.FullName | Should -Be 'System.Management.Automation.SwitchParameter' -Because $parameter.Name.VariablePath.UserPath
        }
    }

    It 'PU-1 gives each option its alias: <Parameter> as <Alias>' -ForEach @(
        @{ Parameter = 'DryRun'; Alias = 'dry-run' }
        @{ Parameter = 'Paths'; Alias = 'p' }
        @{ Parameter = 'DebugMode'; Alias = 'd' }
        @{ Parameter = 'ShowHelp'; Alias = 'h' }
    ) {
        $parameter = @($script:Block.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq $Parameter })[0]
        $aliases = @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Alias' } | ForEach-Object { $_.PositionalArguments | ForEach-Object { $_.Value } })
        $aliases | Should -Be @($Alias)
    }

    It 'PU-1 gives List no alias' {
        $parameter = @($script:Block.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'List' })[0]
        $aliases = @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Alias' })
        $aliases.Count | Should -Be 0
    }

    It 'PU-1 gives no option a fixed position' {
        foreach ($parameter in $script:Block.Parameters) {
            foreach ($attribute in @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Parameter' })) {
                @($attribute.NamedArguments | Where-Object { $_.ArgumentName -eq 'Position' }).Count | Should -Be 0 -Because $parameter.Name.VariablePath.UserPath
            }
        }
    }

    It 'PU-1 turns positional binding off for the script, so that a word is not taken as an option' {
        $binding = @($script:Block.Attributes | Where-Object { $_.TypeName.Name -eq 'CmdletBinding' })
        $binding.Count | Should -Be 1
        $named = @($binding[0].NamedArguments | Where-Object { $_.ArgumentName -eq 'PositionalBinding' })
        $named.Count | Should -Be 1
        $named[0].Argument.Extent.Text | Should -BeExactly '$false'
    }

    It 'PU-1 reads no word: no parameter takes the remaining arguments' {
        foreach ($parameter in $script:Block.Parameters) {
            foreach ($attribute in @($parameter.Attributes | Where-Object { $_.TypeName.Name -eq 'Parameter' })) {
                @($attribute.NamedArguments | Where-Object { $_.ArgumentName -eq 'ValueFromRemainingArguments' }).Count | Should -Be 0
            }
        }
    }
}

# ============================================================================
# Loading by dot-sourcing (PU-1)
# ============================================================================

Describe 'bin\purge.ps1 and lib\clean\projects.ps1 loaded by dot-sourcing' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-1 defines the function <Name> of purge.ps1' -ForEach $script:ScriptFunctions {
        Assert-Defined @($Name)
    }

    It 'PU-1 defines the function <Name> of projects.ps1' -ForEach $script:ProjectsFunctions {
        Assert-Defined @($Name)
    }

    It 'PU-1 has the parameter <Parameter> of <Function> with the type <Type>' -ForEach $script:Signatures {
        $line = Get-ParamLine $Function $Parameter
        $line | Should -Not -BeNullOrEmpty -Because "$Function must have the parameter $Parameter"
        $line.StartsWith($Parameter + '|' + $Type + '|', [System.StringComparison]::Ordinal) | Should -BeTrue -Because $line
        if ($Default.Length -gt 0) { $line.EndsWith('|default=' + $Default, [System.StringComparison]::Ordinal) | Should -BeTrue -Because $line }
    }

    It 'PU-1 leaves the old name <Name> undefined (no forwarding function, no alias)' -ForEach $script:OldNames {
        Get-Command -Name $Name -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }

    It 'PU-1 keeps the old preview name Get-SweeprPurgePreview as a function, not as an alias' {
        $command = Get-Command -Name 'Get-SweeprPurgePreview' -ErrorAction Stop
        $command.CommandType | Should -Be 'Function'
    }

    It 'PU-1 declares the old preview function with [CmdletBinding()] and the old order of parameters' {
        $names = @(Get-ParamSignature 'Get-SweeprPurgePreview' | ForEach-Object { $_.Split('|')[0] })
        $names | Should -Be @('SearchPaths', 'MaxDepth', 'MaxSecondsPerRoot', 'MaxTotalSeconds', 'MaxSizeFiles')
        $ast = (Get-Command -Name 'Get-SweeprPurgePreview').ScriptBlock.Ast
        $text = $ast.Extent.Text
        $text | Should -Match '\[CmdletBinding\(\)\]'
    }

    It 'PU-1 the old preview function forwards only the bound parameters, and gives the result unchanged' {
        $script:Answer = [pscustomobject]@{ Projects = @(); Marker = 'unchanged' }
        $script:Seen = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwPurgePreview { $script:Seen.Add((@($PesterBoundParameters.Keys | Sort-Object) -join ',')); $script:Answer }
        $first = Get-SweeprPurgePreview
        $first | Should -Be $script:Answer
        $second = Get-SweeprPurgePreview -SearchPaths @('/example/a') -MaxDepth 2
        $second | Should -Be $script:Answer
        $third = Get-SweeprPurgePreview -MaxSecondsPerRoot 3 -MaxTotalSeconds 9 -MaxSizeFiles 7
        $third | Should -Be $script:Answer
        $script:Seen[0] | Should -BeExactly ''
        $script:Seen[1] | Should -BeExactly 'MaxDepth,SearchPaths'
        $script:Seen[2] | Should -BeExactly 'MaxSecondsPerRoot,MaxSizeFiles,MaxTotalSeconds'
    }

    It 'PU-1 a mock of the old preview name takes the call (it is a function, so Mock finds it)' {
        Mock Get-SweeprPurgePreview { [pscustomobject]@{ Marker = 'mocked' } }
        (Get-SweeprPurgePreview).Marker | Should -BeExactly 'mocked'
    }

    It 'PU-1 the old preview function without -SearchPaths leaves the standard folders, and never reads purge_paths.txt' {
        $empty = New-Dir (P $script:Work 'empty')
        $other = New-Dir (P $script:Work 'other')
        $script:DefaultSearchPaths = @($empty)
        $null = New-Text (P $script:Config.ConfigPath 'purge_paths.txt') $other
        $result = Get-SweeprPurgePreview
        @($result.Roots).Count | Should -Be 1
        (Fold $result.Roots[0].Path) | Should -Be (Fold $empty)
    }

    It 'PU-1 the load marker is set, and the script variables named in the interface exist as nothing but empty values' {
        [bool]$script:SWEEPR_CLEAN_PROJECTS_LOADED | Should -BeTrue
        $table = Get-Variable -Name SwPurgeGuardArtifacts -Scope Script -ErrorAction SilentlyContinue
        if ($null -ne $table) { @($table.Value.Keys).Count | Should -Be 0 }
    }
}

Describe 'loading the files in a child process' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:SavedEnvChild = Save-Env $script:EnvNames
    }
    AfterEach { Restore-Env $script:SavedEnvChild }

    It 'PU-1 dot-sourcing purge.ps1 writes nothing, leaves $LASTEXITCODE, creates no file and no data folder' {
        $data = P $TestDrive 'nodata-load'
        $script = '$global:LASTEXITCODE = 42' + "`n" + '. ' + (ConvertTo-TestLiteral $script:PurgeScript) + "`n" +
        "'RESULT=' + [string]`$LASTEXITCODE + ';' + [string][bool](Get-Command -Name Invoke-SwPurgeMain -CommandType Function -ErrorAction SilentlyContinue)"
        $result = Invoke-ChildPowerShell -Script $script -Environment @{ SWEEPR_DATA_DIR = $data }
        $result.Err | Should -BeExactly '' -Because $result.Err
        @($result.Out -split "`r?`n" | Where-Object { $_.Length -gt 0 }) | Should -Be @('RESULT=42;True')
        $result.ExitCode | Should -Be 0
        [System.IO.Directory]::Exists($data) | Should -BeFalse
    }

    It 'PU-1 dot-sourcing projects.ps1 writes nothing, creates nothing and starts no process' {
        $data = P $TestDrive 'nodata-projects'
        $script = '. ' + (ConvertTo-TestLiteral $script:ProjectsScript) + "`n" +
        "'RESULT=' + [string][bool](Get-Command -Name Get-SwPurgePreview -CommandType Function -ErrorAction SilentlyContinue)"
        $result = Invoke-ChildPowerShell -Script $script -Environment @{ SWEEPR_DATA_DIR = $data }
        $result.Err | Should -BeExactly '' -Because $result.Err
        @($result.Out -split "`r?`n" | Where-Object { $_.Length -gt 0 }) | Should -Be @('RESULT=True')
        [System.IO.Directory]::Exists($data) | Should -BeFalse
    }

    It 'PU-1 dot-sourcing purge.ps1 leaves strict mode and error preference as loading its modules leaves them (<Preference>)' -ForEach $script:Preferences {
        $modules = @('base.ps1', 'log.ps1', 'ui.ps1', 'file_ops.ps1', 'common.ps1', 'tui_binaries.ps1') | ForEach-Object { '. ' + (ConvertTo-TestLiteral (P $script:CoreDir $_)) }
        $probe = 'try { $null = $undefinedVariableForTest; $strict = ''off'' } catch { $strict = ''on'' }' + "`n" + "'STATE=' + `$ErrorActionPreference + ';' + `$strict"
        $head = '$ErrorActionPreference = ' + (ConvertTo-TestLiteral $Preference) + "`n" + 'Set-StrictMode -Off' + "`n"
        $reference = Invoke-ChildPowerShell -Script ($head + ($modules -join "`n") + "`n" + '. ' + (ConvertTo-TestLiteral $script:ProjectsScript) + "`n" + $probe)
        $actual = Invoke-ChildPowerShell -Script ($head + '. ' + (ConvertTo-TestLiteral $script:PurgeScript) + "`n" + $probe)
        $actual.Err | Should -BeExactly '' -Because $actual.Err
        $stateLine = { param($Text) @($Text -split "`r?`n" | Where-Object { $_.StartsWith('STATE=') })[0] }
        (& $stateLine $actual.Out) | Should -BeExactly (& $stateLine $reference.Out)
    }

    It 'PU-1 projects.ps1 sets strict mode Latest and the error action Stop in the loading scope' {
        $script = '$ErrorActionPreference = ''Continue''' + "`n" + 'Set-StrictMode -Off' + "`n" + '. ' + (ConvertTo-TestLiteral $script:ProjectsScript) + "`n" +
        'try { $null = $undefinedVariableForTest; $strict = ''off'' } catch { $strict = ''on'' }' + "`n" + "'STATE=' + `$ErrorActionPreference + ';' + `$strict"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match 'STATE=Stop;on'
    }

    It 'PU-1 projects.ps1 creates no variable in the loading scope except its own script variables and the error preference' {
        $modules = @('base.ps1', 'log.ps1', 'file_ops.ps1', 'tui_binaries.ps1') | ForEach-Object { '. ' + (ConvertTo-TestLiteral (P $script:CoreDir $_)) }
        $script = ($modules -join "`n") + "`n" + 'function Test-Load {' + "`n" +
        '    $before = @(Get-Variable -Scope 0 | ForEach-Object { $_.Name })' + "`n" +
        '    . ' + (ConvertTo-TestLiteral $script:ProjectsScript) + "`n" +
        '    $after = @(Get-Variable -Scope 0 | ForEach-Object { $_.Name })' + "`n" +
        '    @($after | Where-Object { $before -notcontains $_ -and $_ -ne ''before'' -and $_ -ne ''ErrorActionPreference'' }) -join '',''' + "`n" +
        '}' + "`n" + "'NEW=' + (Test-Load)"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match '(?m)^NEW=\s*$' -Because $result.Out
    }

    It 'PU-1 the marker stops a second load, and setting it to $false defines everything again' {
        $script = '. ' + (ConvertTo-TestLiteral $script:ProjectsScript) + "`n" +
        'function Get-SwPurgeDisplayPath { ''sentinel'' }' + "`n" +
        '. ' + (ConvertTo-TestLiteral $script:ProjectsScript) + "`n" +
        '$kept = Get-SwPurgeDisplayPath -Path ''x''' + "`n" +
        '$script:SWEEPR_CLEAN_PROJECTS_LOADED = $false' + "`n" +
        '. ' + (ConvertTo-TestLiteral $script:ProjectsScript) + "`n" +
        '$again = Get-SwPurgeDisplayPath -Path ''x''' + "`n" +
        "'KEPT=' + `$kept + ';AGAIN=' + (`$again -ne 'sentinel')"
        $result = Invoke-ChildPowerShell -Script $script
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match 'KEPT=sentinel;AGAIN=True'
    }

    It 'PU-1 projects.ps1 loads base, log, file_ops and tui_binaries from ..\core of its own folder, whatever the working folder holds' {
        $install = New-FakeInstall
        $decoy = New-Dir (P $TestDrive 'decoy-projects')
        $null = New-Text (P $decoy 'lib' 'core' 'base.ps1') 'throw ''the decoy was loaded'''
        $null = New-Text (P $decoy 'core' 'base.ps1') 'throw ''the decoy was loaded'''
        $script = '. ' + (ConvertTo-TestLiteral (P $install 'lib' 'clean' 'projects.ps1')) + "`n" +
        "'LOADED=' + ((@('Get-SwBaseProfileRoot', 'Write-SwDebug', 'Remove-SwItem', 'Get-SwToolPath', 'Get-SwPurgePreview') | Where-Object { Get-Command -Name `$_ -CommandType Function -ErrorAction SilentlyContinue }).Count)"
        $result = Invoke-ChildPowerShell -Script $script -WorkingDirectory $decoy
        $result.Err | Should -BeExactly '' -Because $result.Err
        $result.Out | Should -Match 'LOADED=5'
    }

    It 'PU-1 a fake installation shows the help as a file from another working folder and ends with 0' {
        $install = New-FakeInstall
        $decoy = New-Dir (P $TestDrive 'decoy-purge')
        $null = New-Text (P $decoy 'lib' 'core' 'base.ps1') 'throw ''the decoy was loaded'''
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $install 'bin' 'purge.ps1') + '" -ShowHelp'
        $result = Invoke-ChildProcess -FileName $script:Pwsh -Arguments $arguments -WorkingDirectory $decoy -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-help'); SWEEPR_NO_OPLOG = '1' }
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 0 -Because $report
        $result.Out | Should -Match 'sw purge' -Because $report
        $result.Out | Should -Not -Match 'the decoy was loaded' -Because $report
        [System.IO.Directory]::Exists((P $TestDrive 'nodata-help')) | Should -BeFalse
    }

    It 'PU-1 a module that cannot be loaded ends the script with exit 1, a message on standard error and an empty standard output' {
        $install = New-FakeInstall -NoLib
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $install 'bin' 'purge.ps1') + '" -List'
        $result = Invoke-ChildProcess -FileName $script:Pwsh -Arguments $arguments -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-nolib'); SWEEPR_NO_OPLOG = '1' }
        $report = 'exit ' + $result.ExitCode + '; out: ' + $result.Out + '; err: ' + $result.Err
        $result.ExitCode | Should -Be 1 -Because $report
        $result.Out.Trim() | Should -BeExactly '' -Because $report
        $result.Err.Length | Should -BeGreaterThan 0 -Because $report
    }
}

# ============================================================================
# Get-SwPurgePathCollision (PU-1)
# ============================================================================

Describe 'Get-SwPurgePathCollision' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Install = New-Dir (P $script:Work 'Tools [USB]' 'sweepr')
        $script:Decoy = New-Dir (P $script:Work 'Tools U' 'sweepr')
    }
    AfterEach { Stop-Case }

    It 'PU-1 gives a message that names the folder when a pattern folder lies beside it (Desktop)' {
        $message = Get-SwPurgePathCollision -Path $script:Install -Edition 'Desktop'
        $message | Should -Not -BeNullOrEmpty
        $message | Should -BeOfType [string]
        $message.Contains($script:Install) | Should -BeTrue
    }

    It 'PU-1 gives $null without the lookalike folder (Desktop)' {
        Remove-Item -LiteralPath (P $script:Work 'Tools U') -Recurse -Force
        Get-SwPurgePathCollision -Path $script:Install -Edition 'Desktop' | Should -BeNullOrEmpty
    }

    It 'PU-1 gives $null for the edition Core, also with the lookalike folder' {
        Get-SwPurgePathCollision -Path $script:Install -Edition 'Core' | Should -BeNullOrEmpty
    }

    It 'PU-1 gives $null for a folder without a pattern character' {
        $plain = New-Dir (P $script:Work 'Plain' 'sweepr')
        Get-SwPurgePathCollision -Path $plain -Edition 'Desktop' | Should -BeNullOrEmpty
    }

    It 'PU-1 never throws, also for an empty or odd path' -ForEach @(
        @{ Value = '' }
        @{ Value = '   ' }
        @{ Value = 'C:\Tools [USB]\sweepr' }
        @{ Value = '[' }
    ) {
        { $null = Get-SwPurgePathCollision -Path $Value -Edition 'Desktop' } | Should -Not -Throw
    }

    It 'PU-1 replaces control characters of the path in the message by spaces' {
        # Windows does not allow control characters in a name, so the folder cannot be made there.
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'Windows does not allow control characters in a folder name'; return }
        $tabbed = New-Dir (P $script:Work ('Tools [US' + [char]9 + [char]10 + 'B]') 'sweepr')
        $null = New-Dir (P $script:Work 'Tools S' 'sweepr')
        $message = Get-SwPurgePathCollision -Path $tabbed -Edition 'Desktop'
        $message | Should -Not -BeNullOrEmpty
        (Test-ControlChar $message) | Should -BeFalse
    }

    It 'PU-1 checks the installation folder once, before the script loads its first module' {
        $calls = @(Get-CommandsNamed $script:PurgeAst @('Get-SwPurgePathCollision') | Where-Object { (Get-EnclosingFunction $_) -eq '' })
        $calls.Count | Should -Be 1
        $dots = @(Get-Commands $script:PurgeAst | Where-Object { $_.InvocationOperator -eq [System.Management.Automation.Language.TokenKind]::Dot -and (Get-EnclosingFunction $_) -eq '' })
        $dots.Count | Should -BeGreaterThan 0
        $first = ($dots | Sort-Object { $_.Extent.StartOffset } | Select-Object -First 1)
        $calls[0].Extent.StartOffset | Should -BeLessThan $first.Extent.StartOffset
    }

    It 'PU-1 [W] stops Windows PowerShell 5.1 with exit 1 and an empty standard output when a pattern folder lies beside the installation' {
        Assert-Windows
        $install = New-Dir (P $TestDrive 'Tools [USB]' 'sweepr')
        $lookalike = New-Dir (P $TestDrive 'Tools U' 'sweepr')
        foreach ($name in 'bin', 'lib') { Copy-Item -LiteralPath (P $script:RepoRoot $name) -Destination (P $install $name) -Recurse }
        $null = Copy-Item -LiteralPath (P $script:RepoRoot 'lib') -Destination (P $lookalike 'lib') -Recurse
        $powershell = (Get-Command -Name powershell.exe -ErrorAction Stop).Source
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + (P $install 'bin' 'purge.ps1') + '" -ShowHelp'
        $result = Invoke-ChildProcess -FileName $powershell -Arguments $arguments
        $report = 'exit ' + $result.ExitCode + '; stdout: [' + $result.Out + ']; stderr: [' + $result.Err + ']'
        $result.ExitCode | Should -Be 1 -Because $report
        $result.Out.Trim() | Should -BeExactly '' -Because $report
        $result.Err.Length | Should -BeGreaterThan 0 -Because $report
    }

    It 'PU-1 [W] shows the help under Windows PowerShell 5.1 as a file, with exit 0' {
        Assert-Windows
        $powershell = (Get-Command -Name powershell.exe -ErrorAction Stop).Source
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $script:PurgeScript + '" -ShowHelp'
        $result = Invoke-ChildProcess -FileName $powershell -Arguments $arguments -Environment @{ SWEEPR_DATA_DIR = (P $TestDrive 'nodata-51'); SWEEPR_NO_OPLOG = '1' }
        $result.ExitCode | Should -Be 0 -Because $result.Err
        $result.Out | Should -Match 'node_modules'
    }
}

# ============================================================================
# ConvertTo-SwPurgeText (PU-43, S-14)
# ============================================================================

Describe 'ConvertTo-SwPurgeText' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'PU-43 replaces a tab by one space' {
        ConvertTo-SwPurgeText -Text "a`tb" | Should -BeExactly 'a b'
    }

    It 'PU-43 replaces line feed and carriage return by a space each, so the length stays' {
        ConvertTo-SwPurgeText -Text "a`r`nb" | Should -BeExactly 'a  b'
    }

    It 'PU-43 replaces every character from U+0000 to U+001F and from U+007F to U+009F, one space each' {
        $codes = @(0..31) + @(127..159)
        foreach ($code in $codes) {
            $text = 'x' + [char]$code + 'y'
            $result = ConvertTo-SwPurgeText -Text $text
            $result | Should -BeExactly 'x y' -Because ('U+{0:X4}' -f $code)
        }
    }

    It 'PU-43 replaces the escape character of a color sequence, so that no U+001B reaches the console' {
        $result = ConvertTo-SwPurgeText -Text ('a' + [char]27 + '[31mb')
        $result.IndexOf([char]27) | Should -Be -1
        $result | Should -BeExactly 'a [31mb'
    }

    It 'PU-43 leaves ordinary text, spaces and non-ASCII letters as they are' {
        $text = 'Example ' + (S @(0xDC, 0x62, 0x75, 0x6E, 0x67)) + ' ' + (S @(0x6D4B, 0x8BD5)) + ' [x] (y)'
        ConvertTo-SwPurgeText -Text $text | Should -BeExactly $text
    }

    It 'PU-43 gives an empty string for $null and for an empty string' {
        ConvertTo-SwPurgeText -Text $null | Should -BeExactly ''
        ConvertTo-SwPurgeText -Text '' | Should -BeExactly ''
    }

    It 'PU-43 gives one string' {
        $result = @(ConvertTo-SwPurgeText -Text "a`tb")
        $result.Count | Should -Be 1
        $result[0] | Should -BeOfType [string]
    }
}

# ============================================================================
# Structure checks over both syntax trees (S-1, S-6, S-13)
# ============================================================================

Describe 'what the two files may call' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        $script:Asts = @(
            @{ Name = 'bin\purge.ps1'; Ast = $script:PurgeAst }
            @{ Name = 'lib\clean\projects.ps1'; Ast = $script:ProjectsAst }
        )
        $script:ForbiddenCommands = @(
            'Remove-Item', 'rm', 'del', 'erase', 'rd', 'rmdir', 'ri', 'Move-Item', 'mv', 'move', 'mi', 'Rename-Item', 'ren', 'rni',
            'Copy-Item', 'copy', 'cp', 'cpi', 'Clear-Content', 'clc', 'Clear-Item', 'cli', 'Set-Content', 'sc', 'Add-Content', 'ac',
            'Out-File', 'Set-Item', 'New-Item', 'ni', 'Remove-ItemProperty', 'Set-ItemProperty', 'Invoke-Expression', 'iex',
            'Start-Job', 'Invoke-Command', 'icm', 'cmd', 'Remove-SwDirectoryTree', 'Remove-SwTreeEntry', 'Remove-SwItems',
            'Clear-SwDirectoryContents', 'Remove-SwOldFiles', 'Move-SwItemToRecycleBin'
        )
    }

    It 'S-1 PU-37 calls none of the commands that remove, move, overwrite or run text (<Name>)' -ForEach @(
        @{ Name = 'bin\purge.ps1'; Index = 0 }
        @{ Name = 'lib\clean\projects.ps1'; Index = 1 }
    ) {
        $ast = $script:Asts[$Index].Ast
        $violations = @()
        foreach ($command in @(Get-Commands $ast)) {
            $called = $command.GetCommandName()
            if ($null -eq $called) { continue }
            if ($script:ForbiddenCommands -contains $called) {
                # New-Item makes the data folder of the template, and only there.
                if ($called -ieq 'New-Item' -and (Get-EnclosingFunction $command) -eq 'Edit-SwPurgePaths') { continue }
                $violations += ($called + ' in ' + (Get-EnclosingFunction $command))
            }
        }
        $violations | Should -Be @() -Because ($Name + ': ' + ($violations -join '; '))
    }

    It 'S-1 PU-37 the only call of Remove-SwItem is in Remove-SwPurgeArtifacts, and it never passes -Recycle' {
        $calls = @()
        foreach ($entry in $script:Asts) { $calls += @(Get-CommandsNamed $entry.Ast @('Remove-SwItem')) }
        $calls.Count | Should -BeGreaterThan 0
        foreach ($call in $calls) { (Get-EnclosingFunction $call) | Should -Be 'Remove-SwPurgeArtifacts' }
        foreach ($entry in $script:Asts) {
            foreach ($command in @(Get-Commands $entry.Ast)) {
                foreach ($element in @($command.CommandElements)) {
                    if ($element -is [System.Management.Automation.Language.CommandParameterAst]) {
                        $element.ParameterName | Should -Not -BeLike 'Recycle*' -Because $entry.Name
                    }
                }
            }
        }
    }

    It 'S-1 starts a process only in Edit-SwPurgePaths (Start-Process) and Invoke-SwGitQuery (the process class and taskkill)' {
        foreach ($entry in $script:Asts) {
            foreach ($command in @(Get-CommandsNamed $entry.Ast @('Start-Process', 'saps', 'start'))) {
                (Get-EnclosingFunction $command) | Should -Be 'Edit-SwPurgePaths' -Because $entry.Name
            }
            foreach ($node in @($entry.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TypeExpressionAst] -or $n -is [System.Management.Automation.Language.TypeConstraintAst] }, $true))) {
                $typeName = [string]$node.TypeName.FullName
                if ($typeName -match '(^|\.)Process(StartInfo)?$') { (Get-EnclosingFunction $node) | Should -Be 'Invoke-SwGitQuery' -Because ($entry.Name + ' ' + $typeName) }
            }
            foreach ($node in @($entry.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true))) {
                if ([string]$node.Extent.Text -match 'taskkill') { (Get-EnclosingFunction $node) | Should -Be 'Invoke-SwGitQuery' -Because $entry.Name }
            }
        }
    }

    It 'S-1 writes a file only in Edit-SwPurgePaths (FileStream, CreateDirectory, Open, OpenWrite)' {
        foreach ($entry in $script:Asts) {
            foreach ($node in @($entry.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.TypeExpressionAst] -or $n -is [System.Management.Automation.Language.TypeConstraintAst] }, $true))) {
                if ([string]$node.TypeName.FullName -match 'FileStream') { (Get-EnclosingFunction $node) | Should -Be 'Edit-SwPurgePaths' -Because $entry.Name }
            }
            foreach ($node in @($entry.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))) {
                $member = [string]$node.Member.Extent.Text
                if ($member -in @('CreateDirectory', 'OpenWrite', 'Open', 'CreateNew')) {
                    (Get-EnclosingFunction $node) | Should -Be 'Edit-SwPurgePaths' -Because ($entry.Name + ' ' + $member)
                }
            }
        }
    }

    It 'S-1 calls none of the methods that delete, move, copy or write on an object or a file type' {
        $instance = @('Delete', 'MoveTo', 'CopyTo', 'WriteAllText', 'WriteAllBytes', 'WriteAllLines', 'AppendAllText', 'CreateText', 'SetAttributes', 'SetLastWriteTime')
        $static = @('Delete', 'Move', 'Replace', 'Copy', 'Create')
        $fileTypes = '^(System\.)?IO\.(File|Directory|FileInfo|DirectoryInfo|FileSystem)$|^(File|Directory|FileInfo|DirectoryInfo)$'
        $violations = @()
        foreach ($entry in $script:Asts) {
            foreach ($node in @($entry.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))) {
                $member = [string]$node.Member.Extent.Text
                $onType = ($node.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) -and ([string]$node.Expression.TypeName.FullName -match $fileTypes)
                if ($onType -and (($instance -contains $member) -or ($static -contains $member))) { $violations += ($entry.Name + ': [' + $node.Expression.TypeName.FullName + ']::' + $member) }
                elseif (-not ($node.Expression -is [System.Management.Automation.Language.TypeExpressionAst]) -and ($instance -contains $member)) { $violations += ($entry.Name + ': .' + $member) }
            }
        }
        $violations | Should -Be @() -Because ($violations -join '; ')
    }

    It 'S-1 Kill is called only in Invoke-SwGitQuery' {
        foreach ($entry in $script:Asts) {
            foreach ($node in @($entry.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.InvokeMemberExpressionAst] }, $true))) {
                if ([string]$node.Member.Extent.Text -eq 'Kill') { (Get-EnclosingFunction $node) | Should -Be 'Invoke-SwGitQuery' -Because $entry.Name }
            }
        }
    }

    It 'S-1 starts no COM object (Shell.Application) and builds no script block from text' {
        foreach ($entry in $script:Asts) {
            $text = $entry.Ast.Extent.Text
            $text | Should -Not -Match 'Shell\.Application' -Because $entry.Name
            $text | Should -Not -Match '(?i)-ComObject' -Because $entry.Name
            $text | Should -Not -Match '(?i)\[scriptblock\]::Create' -Because $entry.Name
            $text | Should -Not -Match '(?i)ForEach-Object\s+-MemberName' -Because $entry.Name
        }
    }

    It 'S-1 calls no command through & with a value that is not a literal command name, and dot-sources only at the top of the file' {
        foreach ($entry in $script:Asts) {
            foreach ($command in @(Get-Commands $entry.Ast)) {
                $operator = $command.InvocationOperator
                if ($operator -eq [System.Management.Automation.Language.TokenKind]::Ampersand) {
                    $first = $command.CommandElements[0]
                    ($first -is [System.Management.Automation.Language.StringConstantExpressionAst]) | Should -BeTrue -Because ($entry.Name + ' in ' + (Get-EnclosingFunction $command) + ': ' + $command.Extent.Text)
                }
                if ($operator -eq [System.Management.Automation.Language.TokenKind]::Dot) {
                    (Get-EnclosingFunction $command) | Should -Be '' -Because ($entry.Name + ': ' + $command.Extent.Text)
                }
            }
        }
    }

    It 'S-6 every call of Invoke-SwGitQuery has a literal first argument ls-files or check-ignore' {
        $calls = @()
        foreach ($entry in $script:Asts) { $calls += @(Get-CommandsNamed $entry.Ast @('Invoke-SwGitQuery') | Where-Object { (Get-EnclosingFunction $_) -ne 'Invoke-SwGitQuery' }) }
        $calls.Count | Should -BeGreaterThan 0
        foreach ($call in $calls) {
            $elements = @($call.CommandElements)
            $expression = $null
            for ($i = 0; $i -lt $elements.Count; $i++) {
                if ($elements[$i] -is [System.Management.Automation.Language.CommandParameterAst] -and $elements[$i].ParameterName -like 'Arg*') {
                    if ($null -ne $elements[$i].Argument) { $expression = $elements[$i].Argument } elseif ($i + 1 -lt $elements.Count) { $expression = $elements[$i + 1] }
                }
            }
            $expression | Should -Not -BeNullOrEmpty -Because $call.Extent.Text
            $literals = @($expression.FindAll({ param($n) $n -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true) | Sort-Object { $_.Extent.StartOffset })
            if ($expression -is [System.Management.Automation.Language.StringConstantExpressionAst]) { $literals = @($expression) }
            $literals.Count | Should -BeGreaterThan 0 -Because $call.Extent.Text
            $literals[0].Value | Should -BeIn @('ls-files', 'check-ignore') -Because $call.Extent.Text
        }
    }

    It 'S-13 PU-37 never sets SweeprCleanPathGuard to anything but $false' {
        foreach ($entry in $script:Asts) {
            $assignments = @($entry.Ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true))
            foreach ($assignment in $assignments) {
                if ($assignment.Left.Extent.Text -match 'SweeprCleanPathGuard') {
                    $assignment.Right.Extent.Text | Should -BeExactly '$false' -Because $entry.Name
                }
            }
        }
    }

    It 'PU-1 the script ends its run in a finally block that calls Stop-SwSpinner' {
        $tries = @($script:PurgeAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] }, $true) | Where-Object { (Get-EnclosingFunction $_) -eq '' })
        $found = $false
        foreach ($try in $tries) {
            if ($null -eq $try.Finally) { continue }
            $inside = @($try.Finally.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Stop-SwSpinner' }, $true))
            if ($inside.Count -gt 0) { $found = $true }
        }
        $found | Should -BeTrue
    }
}
