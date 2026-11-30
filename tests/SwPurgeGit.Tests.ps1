# Sweepr - tests for the git proof of the purge preview: the detection of a repository without a process
# (Get-SwPurgeFolderMarker and its use for the project and its ancestors, other version control systems), the two
# git queries and how their answers are read (fail closed), the decision per artifact with and without a
# repository ("no git"), the process of Invoke-SwGitQuery (path, environment, arguments, time limit) and the sources
# that count for "ignored" (only .gitignore and .git/info/exclude).
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeMain, SwPurgeRoots, SwPurgeSearch, SwPurgeArtifacts, SwPurgeList, SwPurgeSelect and
# SwPurgeRemove.
#
# Interface pinned here (lib\clean\projects.ps1):
#   Get-SwPurgeFolderMarker -Folder        'git', 'other', 'none' or 'unknown' for one folder, never throws
#   Invoke-SwGitQuery -ProjectPath -Arguments    $null, or an object with ExitCode (int) and Output (string); starts git only for
#                                          arguments that begin with ls-files or check-ignore; the only process start of the file
#   artifacts carry InRepository, NoGit, SelectedByDefault; the object carries SkippedUnverified and Complete
#
# Seams used with Mock: Invoke-SwGitQuery (a stand-in that answers like git for a table of tracked and ignored names),
# Get-SwPurgeFolderMarker, Get-SwToolPath, Get-SwPurgeDriveType, the writers of the log module. Three kinds of test:
#   - with the stand-in for Invoke-SwGitQuery: how the preview asks and reads the answers,
#   - with a stand-in program for git (a small shell script, only on hosts that run one): what the process gets,
#   - with the real git, when it is installed (they skip otherwise): what git says in a real repository.
# Every repository is made below $TestDrive with its own environment; no user or system configuration is read.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host.
#   - Tests marked [W] need real Windows. They are meant to fail on Linux and belong in
#     tests/linux-known-failures.txt.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:OtherSystems = @(
        @{ Marker = '.svn'; AsFile = $false }
        @{ Marker = '.hg'; AsFile = $false }
        @{ Marker = '.bzr'; AsFile = $false }
        @{ Marker = '_FOSSIL_'; AsFile = $true }
        @{ Marker = '.jj'; AsFile = $false }
    )
    $script:Places = @(@{ Place = 'in the project folder' }, @{ Place = 'in an ancestor of the project folder' })
    # Name, whether "no git" applies without a repository, files that give the proof.
    $script:NoGitNames = @(
        @{ Name = 'node_modules'; NoGit = $false; Files = @('package.json') }
        @{ Name = '__pycache__'; NoGit = $false; Files = @('requirements.txt') }
        @{ Name = '.pytest_cache'; NoGit = $false; Files = @('requirements.txt') }
        @{ Name = '.next'; NoGit = $false; Files = @('package.json') }
        @{ Name = '.nuxt'; NoGit = $false; Files = @('package.json') }
        @{ Name = '.turbo'; NoGit = $false; Files = @('package.json') }
        @{ Name = '.parcel-cache'; NoGit = $false; Files = @('package.json') }
        @{ Name = '.gradle'; NoGit = $false; Files = @('build.gradle') }
        @{ Name = 'target'; NoGit = $true; Files = @('Cargo.toml') }
        @{ Name = 'bin'; NoGit = $true; Files = @('app.csproj') }
        @{ Name = 'obj'; NoGit = $true; Files = @('app.csproj') }
        @{ Name = 'build'; NoGit = $true; Files = @('build.gradle') }
        @{ Name = 'dist'; NoGit = $true; Files = @('requirements.txt', 'setup.py') }
    )
    # Answers of the second query that must make it fail (exit code, output): all fail closed.
    $script:BadIgnoreAnswers = @(
        @{ Case = 'exit 0 with no output'; Exit = 0; Out = '' }
        @{ Case = 'exit 1 with output'; Exit = 1; Out = "node_modules`n" }
        @{ Case = 'exit 128'; Exit = 128; Out = '' }
        @{ Case = 'exit 2'; Exit = 2; Out = "node_modules`n" }
        @{ Case = 'a line that is no name of a candidate'; Exit = 0; Out = "something-else`n" }
        @{ Case = 'a name of a candidate and a foreign line'; Exit = 0; Out = "node_modules`nforeign`n" }
    )
    $script:BadTrackedAnswers = @(
        @{ Case = 'exit 128'; Exit = 128; Out = '' }
        @{ Case = 'exit 1'; Exit = 1; Out = '' }
        @{ Case = 'a path that names no candidate'; Exit = 0; Out = "other/file.js`0" }
        @{ Case = 'a path in the top folder'; Exit = 0; Out = "readme.md`0" }
    )
    # Names of project folders that need quoting; the last one exists on Unix hosts only.
    $script:OddFolders = @(
        @{ Case = 'a space'; Name = 'with space'; UnixOnly = $false }
        @{ Case = 'square brackets'; Name = 'proj[literal]'; UnixOnly = $false }
        @{ Case = 'parentheses and a space'; Name = 'proj (1)'; UnixOnly = $false }
        @{ Case = 'non-ASCII letters'; Name = ('proj-' + [char]0x6D4B + [char]0x8BD5); UnixOnly = $false }
        @{ Case = 'an umlaut'; Name = ('proj-' + [char]0xDC + 'bung'); UnixOnly = $false }
        @{ Case = 'a double quote'; Name = 'proj"quote'; UnixOnly = $true }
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

    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'file_ops.ps1', 'ui.ps1', 'common.ps1', 'tui_binaries.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:ProjectsScript

    function script:Get-OfferedNames($Preview) { @(Get-Artifacts $Preview | ForEach-Object { [string]$_.Name } | Sort-Object) }
    # A project below the search folder whose package.json holds a build script, so that build and dist have their proof.
    function script:New-BuildProject([string]$Root, [string]$Name, [string[]]$Folders = @('node_modules', 'dist')) {
        $project = New-Project $Root $Name -Folders $Folders
        $null = New-Text (P $project 'package.json') '{"scripts":{"build":"vite build"}}'
        $project
    }
    function script:New-GitFolder([string]$Folder) { [void][System.IO.Directory]::CreateDirectory((P $Folder '.git')) }
    function script:Skip-OnWindows { if ($script:OnWindows) { Set-ItResult -Skipped -Because 'this test uses a shell script as the stand-in for git'; return $true }; $false }

    # A stand-in program for git: a shell script that records its arguments, its environment and its folder, and
    # answers with FAKE_STDOUT, FAKE_STDERR and FAKE_EXIT; with FAKE_SLEEP it waits that many seconds.
    function script:New-FakeGit {
        $dir = New-Dir (P $script:Work 'fake-git')
        $path = P $dir 'git'
        $text = "#!/bin/sh`n" +
        "out=`"`$0`"`n" +
        "{ for a in `"`$@`"; do printf '%s\n' `"`$a`"; done; } > `"`$out.args`"`n" +
        "env > `"`$out.env`"`n" +
        "pwd > `"`$out.cwd`"`n" +
        "if [ -n `"`$FAKE_SLEEP`" ]; then echo `$`$ > `"`$out.pid`"; sleep `"`$FAKE_SLEEP`" & echo `$! > `"`$out.pid2`"; wait; fi`n" +
        "if [ -n `"`$FAKE_STDERR`" ]; then printf '%s' `"`$FAKE_STDERR`" >&2; fi`n" +
        "printf '%s' `"`$FAKE_STDOUT`"`n" +
        "exit `${FAKE_EXIT:-0}`n"
        [System.IO.File]::WriteAllText($path, $text, $script:Utf8)
        $null = & chmod 755 $path
        $script:FakeGitPath = $path
        $script:ToolCalls = [System.Collections.Generic.List[object]]::new()
        Mock Get-SwToolPath { $script:ToolCalls.Add([pscustomobject]@{ Name = $Name; RootDir = $RootDir }); $script:FakeGitPath }
        $path
    }
    function script:Get-FakeGitLines([string]$Suffix) {
        $file = $script:FakeGitPath + $Suffix
        if (-not [System.IO.File]::Exists($file)) { return @() }
        @([System.IO.File]::ReadAllText($file, $script:Utf8) -split "`n" | Where-Object { $_.Length -gt 0 })
    }
    # A repository for a project folder with a build script; $Ignore lines go to its .gitignore.
    function script:New-RepoProject([string]$Name, [string[]]$Ignore, [string[]]$Folders = @('node_modules', 'dist')) {
        $project = New-BuildProject $script:Base $Name $Folders
        New-TestRepo $project $Ignore
        $project
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# One folder: Get-SwPurgeFolderMarker (PU-17)
# ============================================================================

Describe 'Get-SwPurgeFolderMarker' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Folder = New-Dir (P $script:Work 'folder')
    }
    AfterEach { Stop-Case }

    It 'PU-17 gives none for a folder without a marker' {
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'none'
    }

    It 'PU-17 gives one string' {
        $values = @(Get-SwPurgeFolderMarker -Folder $script:Folder)
        $values.Count | Should -Be 1
        $values[0] | Should -BeOfType [string]
    }

    It 'PU-17 gives git for a folder .git, also an empty one' {
        New-GitFolder $script:Folder
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'git'
    }

    It 'PU-17 gives git for a file .git that points to a relative folder (a moved git folder, a worktree, a submodule)' {
        $null = New-Text (P $script:Folder '.git') "gitdir: ../real.git`n"
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'git'
    }

    It 'PU-17 gives git for a file .git that points to a local absolute folder' {
        $null = New-Text (P $script:Folder '.git') ('gitdir: ' + (P $script:Work 'real.git'))
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'git'
    }

    It 'PU-17 S-18 gives unknown for a file .git that points to a network share, and starts no git' {
        $target = 'gitdir: //server/share/x.git'
        if ($script:OnWindows) { $target = 'gitdir: \\server\share\x.git' }
        $null = New-Text (P $script:Folder '.git') $target
        $script:Started = 0
        Mock Invoke-SwGitQuery { $script:Started++; $null }
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'unknown'
        $script:Started | Should -Be 0
    }

    It 'PU-17 gives unknown for a file .git that does not begin with gitdir: <Case>' -ForEach @(
        @{ Case = 'other text'; Text = 'this is not a pointer' }
        @{ Case = 'an empty file'; Text = '' }
        @{ Case = 'the word after some text'; Text = "x`ngitdir: ../real.git" }
    ) {
        $null = New-Text (P $script:Folder '.git') $Text
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'unknown'
    }

    It 'PU-17 reads at most 4 KiB of a file .git' {
        $null = New-Text (P $script:Folder '.git') ('gitdir: ../real.git' + "`n" + ('x' * 20000))
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'git'
    }

    It 'PU-17 S-19 gives other for the marker <Marker> of another version control system' -ForEach $script:OtherSystems {
        if ($AsFile) { $null = New-File (P $script:Folder $Marker) 3 } else { $null = New-Dir (P $script:Folder $Marker) }
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'other'
    }

    It 'PU-17 gives other when a folder holds both .git and a marker of another system (other comes before git)' {
        New-GitFolder $script:Folder
        $null = New-Dir (P $script:Folder '.svn')
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'other'
    }

    It 'PU-17 S-15 asks for exactly this folder: a folder with brackets in its name and the lookalike without them' {
        $bracket = New-Dir (P $script:Work 'Apps [x]')
        $plain = New-Dir (P $script:Work 'Apps x')
        New-GitFolder $plain
        Get-SwPurgeFolderMarker -Folder $bracket | Should -BeExactly 'none'
        New-GitFolder $bracket
        $null = Remove-Item -LiteralPath (P $plain '.git') -Recurse -Force
        Get-SwPurgeFolderMarker -Folder $bracket | Should -BeExactly 'git'
        Get-SwPurgeFolderMarker -Folder $plain | Should -BeExactly 'none'
    }

    It 'PU-17 asks for the ancestors no more than the caller does: a .git in the parent does not make the folder a repository' {
        New-GitFolder $script:Work
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'none'
    }

    It 'PU-17 gives unknown when the folder cannot be read, and not none (only a missing path means none)' {
        if (-not (Test-CanDenyRead)) { Set-ItResult -Skipped -Because 'the superuser can read every folder'; return }
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'Windows reaches a named entry in a folder that cannot be listed, so the probe sees .git'; return }
        New-GitFolder $script:Folder
        if (-not (Deny-Read $script:Folder)) { Set-ItResult -Skipped -Because 'the access to a folder cannot be denied here'; return }
        try { Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'unknown' }
        finally { Restore-Read $script:Folder }
    }

    It 'PU-17 never throws, and gives a word for an empty, odd or missing folder' -ForEach @(
        @{ Value = '' }
        @{ Value = '   ' }
        @{ Value = 'relative' }
        @{ Value = '[' }
        @{ Value = 'does-not-exist' }
    ) {
        { $null = Get-SwPurgeFolderMarker -Folder $Value } | Should -Not -Throw
        (Get-SwPurgeFolderMarker -Folder $Value) | Should -BeIn @('git', 'other', 'none', 'unknown')
    }

    It 'PU-17 [W] gives unknown for a file .git that points to a folder on a drive that is not fixed' {
        Assert-Windows
        $null = New-Text (P $script:Folder '.git') 'gitdir: D:\repos\x.git'
        Mock Get-SwPurgeDriveType { 'Network' }
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'unknown'
        Mock Get-SwPurgeDriveType { 'Fixed' }
        Get-SwPurgeFolderMarker -Folder $script:Folder | Should -BeExactly 'git'
    }
}

# ============================================================================
# The repository of a project (PU-17, S-19)
# ============================================================================

Describe 'finding out whether a project lies in a repository' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-17 takes a project for part of a repository when a folder .git lies two levels above it' {
        $outer = New-Dir (P $script:Base 'outer')
        New-GitFolder $outer
        $null = New-BuildProject (P $outer 'inner') 'proj' @('node_modules')
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        $artifact = Find-Artifact $result 'node_modules'
        $artifact.InRepository | Should -BeTrue
        $artifact.NoGit | Should -BeFalse
        @(Get-GitCalls 'ls-files').Count | Should -Be 1
        @(Get-GitCalls 'check-ignore').Count | Should -Be 1
    }

    It 'PU-17 takes a project for part of a repository when a folder .git lies in the project itself' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules')
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        (Find-Artifact $result 'node_modules').InRepository | Should -BeTrue
        $script:GitCalls[0].ProjectPath | Should -Be $project
    }

    It 'PU-17 takes a project for outside a repository when no folder up to the root has a marker: no git process, no repository' {
        $null = New-BuildProject $script:Base 'proj' @('node_modules')
        Use-GitFake
        $result = Get-Preview @($script:Base)
        $script:GitCalls.Count | Should -Be 0
        (Find-Artifact $result 'node_modules').InRepository | Should -BeFalse
    }

    It 'PU-17 PU-41 counts every candidate of a project as not checked when the marker of an ancestor is unknown, and starts no git' {
        $outer = New-Dir (P $script:Base 'outer')
        $null = New-BuildProject $outer 'proj' @('node_modules', 'dist')
        $script:Unknown = $outer
        Mock Get-SwPurgeFolderMarker { if ((Fold $Folder) -eq (Fold $script:Unknown)) { 'unknown' } else { 'none' } }
        Use-GitFake -Ignored @('node_modules', 'dist')
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 2
        $result.Complete | Should -BeFalse
        $script:GitCalls.Count | Should -Be 0
    }

    It 'PU-17 treats a marker check that throws as unknown' {
        $null = New-BuildProject $script:Base 'proj' @('node_modules')
        Mock Get-SwPurgeFolderMarker { throw 'marker failure' }
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 1
        $script:GitCalls.Count | Should -Be 0
    }

    It 'PU-17 S-19 does not offer a candidate of a project with the marker <Marker> <Place>, counts it, and starts no git' -ForEach @(
        foreach ($system in $script:OtherSystems) { foreach ($place in $script:Places) { @{ Marker = $system.Marker; AsFile = $system.AsFile; Place = $place.Place } } }
    ) {
        $outer = New-Dir (P $script:Base 'outer')
        $project = New-Project $outer 'proj' -Files @('app.csproj') -Folders @('bin')
        $at = $project
        if ($Place -like '*ancestor*') { $at = $outer }
        if ($AsFile) { $null = New-File (P $at $Marker) 3 } else { $null = New-Dir (P $at $Marker) }
        Use-GitFake -Ignored @('bin')
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 1
        $script:GitCalls.Count | Should -Be 0
    }

    It 'PU-17 S-19 offers the same candidate with the kind no git when there is no marker of another system' {
        $null = New-Project $script:Base 'proj' -Files @('app.csproj') -Folders @('bin')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('bin')
        (Find-Artifact $result 'bin').NoGit | Should -BeTrue
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-17 S-19 counts a project as not checked when .git lies in an ancestor and .svn in the project (other wins)' {
        $outer = New-Dir (P $script:Base 'outer')
        New-GitFolder $outer
        $project = New-BuildProject $outer 'proj' @('node_modules')
        $null = New-Dir (P $project '.svn')
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        $result.SkippedUnverified | Should -Be 1
        $script:GitCalls.Count | Should -Be 0
    }

    It 'PU-17 asks for each folder at most once within one preview, also for two projects with the same ancestors' {
        $null = New-BuildProject $script:Base 'one' @('node_modules')
        $null = New-BuildProject $script:Base 'two' @('node_modules')
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwPurgeFolderMarker { $script:Asked.Add((Fold $Folder)); 'none' }
        $null = Get-Preview @($script:Base)
        $script:Asked.Count | Should -BeGreaterThan 2
        @($script:Asked | Group-Object | Where-Object { $_.Count -gt 1 }).Count | Should -Be 0
    }

    It 'PU-17 asks for the project folder and every ancestor up to the root of the drive' {
        $null = New-BuildProject $script:Base 'proj' @('node_modules')
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwPurgeFolderMarker { $script:Asked.Add((Fold $Folder)); 'none' }
        $null = Get-Preview @($script:Base)
        $script:Asked | Should -Contain (Fold (P $script:Base 'proj'))
        $script:Asked | Should -Contain (Fold $script:Base)
        $script:Asked | Should -Contain (Fold $script:Work)
        $script:Asked | Should -Contain (Fold ([System.IO.Path]::GetPathRoot($script:Base)))
    }

    It 'PU-17 PU-41 takes a project for not checked when the walk over the ancestors stops at its limit before the drive root' {
        Mock Get-SwPurgeFolderMarker { 'none' }
        $deep = [System.IO.Path]::GetPathRoot($script:Base) + (('a' + $script:Sep) * 600) + 'proj'
        Get-SwPurgeRepositoryState -ProjectPath $deep | Should -BeExactly 'blocked'
        Get-SwPurgeRepositoryState -ProjectPath (P $script:Base 'proj') | Should -BeExactly 'none'
    }

    It 'PU-17 stops asking ancestors at the first unknown' {
        $null = New-BuildProject $script:Base 'proj' @('node_modules')
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        $script:Stop = $script:Base
        Mock Get-SwPurgeFolderMarker { $script:Asked.Add((Fold $Folder)); if ((Fold $Folder) -eq (Fold $script:Stop)) { 'unknown' } else { 'none' } }
        $null = Get-Preview @($script:Base)
        $script:Asked | Should -Not -Contain (Fold $script:Work)
    }
}

# ============================================================================
# The decision per artifact (PU-19, PU-41)
# ============================================================================

Describe 'the decision per artifact in a repository and outside one' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-19 PU-41 offers what git ignores and does not count what it does not ignore or what it tracks' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'dist', 'bin')
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        $result.SkippedUnverified | Should -Be 0
        $result.Complete | Should -BeTrue
        $queried = @($script:GitCalls | ForEach-Object { $_.Arguments } | Where-Object { $_ -like '*bin*' })
        $queried.Count | Should -Be 0
    }

    It 'PU-19 does not offer a candidate git lists as tracked, not even when git also reports it as ignored, and does not count it' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'dist')
        New-GitFolder $project
        Use-GitFake -Tracked @('dist/keep.js') -Ignored @('node_modules', 'dist')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-19 compares the names of the answer without regard to letter case' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules')
        New-GitFolder $project
        Use-GitFake -Ignored @('NODE_MODULES')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
    }

    It 'PU-19 judges each artifact: node_modules is offered, dist is not' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'dist')
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
    }

    It 'PU-19 offers all three without a repository: node_modules for "select all", build and dist marked no git and not in it' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'build', 'dist')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('build', 'dist', 'node_modules')
        $node = Find-Artifact $result 'node_modules'
        $node.NoGit | Should -BeFalse
        $node.SelectedByDefault | Should -BeTrue
        foreach ($name in 'build', 'dist') {
            $artifact = Find-Artifact $result $name
            $artifact.NoGit | Should -BeTrue
            $artifact.SelectedByDefault | Should -BeFalse
            $artifact.InRepository | Should -BeFalse
        }
        $result.SelectAllBytes | Should -Be $node.SizeBytes
    }

    It 'PU-19 clears no git for all three and puts all three into "select all" when the project is in a repository that ignores them' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'build', 'dist')
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules', 'build', 'dist')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('build', 'dist', 'node_modules')
        foreach ($artifact in @(Get-Artifacts $result)) {
            $artifact.NoGit | Should -BeFalse
            $artifact.SelectedByDefault | Should -BeTrue
            $artifact.InRepository | Should -BeTrue
        }
        $result.SelectAllBytes | Should -Be $result.TotalBytes
    }

    It 'PU-19 marks <Name> as no git: <NoGit> when the project is outside a repository' -ForEach $script:NoGitNames {
        $null = New-Project $script:Base 'proj' -Files $Files -Folders @($Name)
        $result = Get-Preview @($script:Base)
        $artifact = Find-Artifact $result $Name
        $artifact | Should -Not -BeNullOrEmpty
        $artifact.NoGit | Should -Be $NoGit
        $artifact.SelectedByDefault | Should -Be (-not $NoGit)
    }

    It 'PU-41 counts both candidates and asks only once when the first query fails' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'dist')
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules', 'dist')
        $script:GitMode = 'fail1'
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 2
        $result.Complete | Should -BeFalse
        $script:GitCalls.Count | Should -Be 1
    }

    It 'PU-41 counts only the candidates the first query did not name when the second query fails, and never the tracked one' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'dist')
        New-GitFolder $project
        Use-GitFake -Tracked @('node_modules/x.js') -Ignored @('node_modules', 'dist')
        $script:GitMode = 'fail2'
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 1
        $script:GitCalls.Count | Should -Be 2
    }

    It 'PU-41 does not count a candidate that fails an earlier check, even when git cannot be found, and starts no git for it' {
        $project = New-BuildProject $script:Base 'proj' @('node_modules')
        New-GitFolder $project
        $script:FakeNoIdentity.Add((P $project 'node_modules'))
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
        $script:GitCalls.Count | Should -Be 0
    }

    It 'PU-41 starts no git for a project in a repository whose candidates all lack their proof' {
        $project = New-Project $script:Base 'proj' -Folders @('bin', 'dist')
        New-GitFolder $project
        Use-GitFake -Ignored @('bin', 'dist')
        $null = Get-Preview @($script:Base)
        $script:GitCalls.Count | Should -Be 0
    }
}

# ============================================================================
# The two queries and how their answers are read (PU-18)
# ============================================================================

Describe 'the git queries of the preview' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-18 asks twice for a project in a repository: ls-files first, then check-ignore, both in the project folder, with all candidates' {
        $project = New-BuildProject $script:Base 'app' @('node_modules', 'dist')
        New-GitFolder $project
        Use-GitFake -Ignored @('node_modules')
        $null = Get-Preview @($script:Base)
        $script:GitCalls.Count | Should -Be 2
        $script:GitCalls[0].Arguments[0] | Should -BeExactly 'ls-files'
        $script:GitCalls[1].Arguments[0] | Should -BeExactly 'check-ignore'
        $script:GitCalls[0].ProjectPath | Should -Be $project
        $script:GitCalls[1].ProjectPath | Should -Be $project
        $first = @($script:GitCalls[0].Arguments)
        $first[0..3] | Should -Be @('ls-files', '-z', '-c', '--')
        @($first[4..($first.Count - 1)] | Sort-Object) | Should -Be @(':(literal,icase)dist', ':(literal,icase)node_modules')
        $second = @($script:GitCalls[1].Arguments)
        $second[0..1] | Should -Be @('check-ignore', '--')
        @($second[2..($second.Count - 1)] | Sort-Object) | Should -Be @('dist', 'node_modules')
    }

    It 'PU-18 uses the spelling of the folder on the disk for the names' {
        $project = New-BuildProject $script:Base 'app' @('Node_Modules')
        New-GitFolder $project
        Use-GitFake -Ignored @('Node_Modules')
        $null = Get-Preview @($script:Base)
        $script:GitCalls[0].Arguments | Should -Contain ':(literal,icase)Node_Modules'
        $script:GitCalls[1].Arguments | Should -Contain 'Node_Modules'
    }

    It 'PU-18 asks for a project and for the inner project of a monorepo one after the other: two queries each, with the folder of each' {
        $mono = New-BuildProject $script:Base 'mono' @('node_modules')
        $web = New-BuildProject (P $mono 'packages') 'web' @('node_modules')
        New-GitFolder $mono
        Use-GitFake -Ignored @('node_modules')
        $result = Get-Preview @($script:Base)
        $script:GitCalls.Count | Should -Be 4
        @($script:GitCalls | ForEach-Object { Fold $_.ProjectPath } | Sort-Object -Unique) | Should -Be @((Fold $mono), (Fold $web))
        @($result.Projects).Count | Should -Be 1
        @($result.Projects[0].Artifacts).Count | Should -Be 2
    }

    It 'PU-18 reads the answer of the first query with the paths separated by NUL, the first segment of each naming a candidate' {
        $project = New-BuildProject $script:Base 'app' @('node_modules', 'dist')
        New-GitFolder $project
        Use-GitFake -Tracked @('dist/a.js', 'dist/b/c.js') -Ignored @('node_modules', 'dist')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-18 fails the first query for <Case>: both candidates are counted' -ForEach $script:BadTrackedAnswers {
        $project = New-BuildProject $script:Base 'app' @('node_modules', 'dist')
        New-GitFolder $project
        $script:Exit = $Exit
        $script:Out = $Out
        $script:Calls = 0
        Mock Invoke-SwGitQuery {
            $script:Calls++
            if ($Arguments[0] -ceq 'ls-files') { return [pscustomobject]@{ ExitCode = $script:Exit; Output = $script:Out } }
            [pscustomobject]@{ ExitCode = 0; Output = "node_modules`ndist`n" }
        }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 2
        $script:Calls | Should -Be 1
    }

    It 'PU-18 fails the second query for <Case>: both candidates are counted' -ForEach $script:BadIgnoreAnswers {
        $project = New-BuildProject $script:Base 'app' @('node_modules', 'dist')
        New-GitFolder $project
        $script:Exit = $Exit
        $script:Out = $Out
        Mock Invoke-SwGitQuery {
            if ($Arguments[0] -ceq 'ls-files') { return [pscustomobject]@{ ExitCode = 0; Output = '' } }
            [pscustomobject]@{ ExitCode = $script:Exit; Output = $script:Out }
        }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 2
    }

    It 'PU-18 does not offer and does not count a candidate when the second query gives exit 1 and no output (nothing is ignored)' {
        $project = New-BuildProject $script:Base 'app' @('node_modules', 'dist')
        New-GitFolder $project
        Mock Invoke-SwGitQuery {
            if ($Arguments[0] -ceq 'ls-files') { return [pscustomobject]@{ ExitCode = 0; Output = '' } }
            [pscustomobject]@{ ExitCode = 1; Output = '' }
        }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
        $result.Complete | Should -BeTrue
    }

    It 'PU-18 cuts a carriage return from the end of each line of the second answer' {
        $project = New-BuildProject $script:Base 'app' @('node_modules', 'dist')
        New-GitFolder $project
        Mock Invoke-SwGitQuery {
            if ($Arguments[0] -ceq 'ls-files') { return [pscustomobject]@{ ExitCode = 0; Output = '' } }
            [pscustomobject]@{ ExitCode = 0; Output = "node_modules`r`ndist`r`n" }
        }
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('dist', 'node_modules')
    }

    It 'PU-18 treats a query that gives no object as a failure' {
        $project = New-BuildProject $script:Base 'app' @('node_modules')
        New-GitFolder $project
        Mock Invoke-SwGitQuery { $null }
        $result = Get-Preview @($script:Base)
        $result.SkippedUnverified | Should -Be 1
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-18 PU-41 does not offer anything of a project in a repository when git cannot be found, counts every candidate and sets Complete false, and leaves a project outside a repository alone' {
        $repo = New-BuildProject $script:Base 'inrepo' @('node_modules', 'dist')
        New-GitFolder $repo
        $null = New-BuildProject $script:Base 'plain' @('node_modules')
        Mock Get-SwToolPath { $null }
        $result = Get-Preview @($script:Base)
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('plain')
        $result.SkippedUnverified | Should -Be 2
        $result.Complete | Should -BeFalse
    }

    It 'PU-18 S-6 S-18 does not use a git found on a network drive: a stand-in is not started' {
        if (Skip-OnWindows) { return }
        $project = New-BuildProject $script:Base 'app' @('node_modules')
        New-GitFolder $project
        $null = New-FakeGit
        Mock Get-SwPurgeDriveType { if ($Path -like '*fake-git*') { 'Network' } else { 'Fixed' } }
        $result = Get-Preview @($script:Base)
        [System.IO.File]::Exists($script:FakeGitPath + '.args') | Should -BeFalse
        $result.SkippedUnverified | Should -Be 1
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-18 S-6 S-18 does not use a git found on a UNC path' {
        $project = New-BuildProject $script:Base 'app' @('node_modules')
        New-GitFolder $project
        Mock Get-SwToolPath { '\\server\share\git.exe' }
        $result = Get-Preview @($script:Base)
        $result.SkippedUnverified | Should -Be 1
        @($result.Projects).Count | Should -Be 0
    }
}

# ============================================================================
# The process (PU-18, S-6)
# ============================================================================

Describe 'Invoke-SwGitQuery' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Project = New-Dir (P $script:Work 'a project [x] (1)')
        $script:SavedFake = Save-Env @('FAKE_STDOUT', 'FAKE_STDERR', 'FAKE_EXIT', 'FAKE_SLEEP', 'Git_Mixed_Case')
    }
    AfterEach {
        Restore-Env $script:SavedFake
        Stop-Case
    }

    It 'PU-18 gives $null and starts nothing for arguments that do not begin with ls-files or check-ignore' -ForEach @(
        @{ Case = 'status'; Words = @('status') }
        @{ Case = 'add'; Words = @('add', '-A') }
        @{ Case = 'a later ls-files'; Words = @('status', 'ls-files') }
        @{ Case = 'a global option first'; Words = @('-c', 'core.fsmonitor=false', 'ls-files') }
        @{ Case = 'no argument'; Words = @() }
    ) {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        $result = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments $Words
        $result | Should -BeNullOrEmpty
        [System.IO.File]::Exists($script:FakeGitPath + '.args') | Should -BeFalse
    }

    It 'PU-18 gives $null when git cannot be found' {
        Mock Get-SwToolPath { $null }
        Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z') | Should -BeNullOrEmpty
    }

    It 'PU-18 finds git through Get-SwToolPath with the name git and the installation folder (the parent of lib) as root' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        $null = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z')
        $script:ToolCalls.Count | Should -BeGreaterThan 0
        $script:ToolCalls[0].Name | Should -BeExactly 'git'
        (Fold $script:ToolCalls[0].RootDir) | Should -Be (Fold $script:RepoRoot)
    }

    It 'PU-18 starts git with the absolute path, the options of the query, -C and the project folder, and the arguments one by one' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        $null = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('check-ignore', '--', 'node_modules', 'dist')
        $lines = @(Get-FakeGitLines '.args')
        $lines | Should -Be @('-c', 'core.fsmonitor=false', '-c', 'core.excludesFile=/dev/null/sweepr-no-config', '-C', $script:Project, 'check-ignore', '--', 'node_modules', 'dist')
    }

    It 'PU-18 keeps a project folder with a space, brackets, parentheses, non-ASCII letters or a quote as one argument' -ForEach $script:OddFolders {
        if (Skip-OnWindows) { return }
        $folder = P $script:Work $Name
        try { [void][System.IO.Directory]::CreateDirectory($folder) } catch { Set-ItResult -Skipped -Because 'this host does not allow that folder name'; return }
        $null = New-FakeGit
        $null = Invoke-SwGitQuery -ProjectPath $folder -Arguments @('ls-files', '-z', '-c', '--', ':(literal,icase)node_modules')
        $lines = @(Get-FakeGitLines '.args')
        $lines.Count | Should -Be 11
        $lines[5] | Should -BeExactly $folder
        $lines[10] | Should -BeExactly ':(literal,icase)node_modules'
    }

    It 'PU-18 S-6 removes every variable that starts with GIT_ from the environment of git, and sets the five fixed ones' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        Set-Env 'GIT_INDEX_FILE' (P $script:Work 'index')
        Set-Env 'GIT_LITERAL_PATHSPECS' '1'
        Set-Env 'GIT_DIR' (P $script:Work 'elsewhere')
        Set-Env 'GIT_WORK_TREE' (P $script:Work 'elsewhere')
        Set-Env 'GIT_CONFIG_PARAMETERS' "'core.excludesfile=/x'"
        Set-Env 'GIT_CONFIG_GLOBAL' '/some/global'
        Set-Env 'Git_Mixed_Case' 'yes'
        Set-Env 'XDG_CONFIG_HOME' (P $script:Work 'xdg')
        $null = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z')
        $env = @(Get-FakeGitLines '.env')
        $env.Count | Should -BeGreaterThan 0
        foreach ($name in 'GIT_INDEX_FILE', 'GIT_LITERAL_PATHSPECS', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_CONFIG_PARAMETERS', 'Git_Mixed_Case') {
            @($env | Where-Object { $_.StartsWith($name + '=', [System.StringComparison]::Ordinal) }).Count | Should -Be 0 -Because $name
        }
        $env | Should -Contain 'GIT_CONFIG_NOSYSTEM=1'
        $env | Should -Contain 'GIT_CONFIG_GLOBAL=/dev/null'
        $env | Should -Contain 'GIT_TERMINAL_PROMPT=0'
        $env | Should -Contain 'GIT_OPTIONAL_LOCKS=0'
        $env | Should -Contain 'XDG_CONFIG_HOME=/dev/null/sweepr-no-config'
    }

    It 'PU-18 leaves the environment of the calling process as it was' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        Set-Env 'GIT_INDEX_FILE' (P $script:Work 'index')
        Set-Env 'XDG_CONFIG_HOME' (P $script:Work 'xdg')
        Set-Env 'GIT_CONFIG_NOSYSTEM' $null
        $null = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z')
        [System.Environment]::GetEnvironmentVariable('GIT_INDEX_FILE') | Should -BeExactly (P $script:Work 'index')
        [System.Environment]::GetEnvironmentVariable('XDG_CONFIG_HOME') | Should -BeExactly (P $script:Work 'xdg')
        [System.Environment]::GetEnvironmentVariable('GIT_CONFIG_NOSYSTEM') | Should -BeNullOrEmpty
    }

    It 'PU-18 gives only the exit code and the standard output, decoded as UTF-8' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        $text = 'a' + [char]0xE4 + 'o-' + [char]0x6D4B
        Set-Env 'FAKE_STDOUT' $text
        Set-Env 'FAKE_STDERR' 'oops'
        Set-Env 'FAKE_EXIT' '1'
        $result = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('check-ignore', '--', 'x')
        @($result.PSObject.Properties | ForEach-Object { $_.Name } | Sort-Object) | Should -Be @('ExitCode', 'Output')
        $result.ExitCode | Should -Be 1
        $result.ExitCode | Should -BeOfType [int]
        $result.Output | Should -BeExactly $text
    }

    It 'PU-18 gives the exit code 0 and an empty output for a quiet git' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        $result = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z')
        $result.ExitCode | Should -Be 0
        $result.Output | Should -BeExactly ''
    }

    It 'PU-18 hands the text of the error output only to the debug writer' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        Set-Env 'FAKE_STDERR' 'fatal: oops'
        $result = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z')
        $result.Output | Should -Not -Match 'oops'
        @($script:Log | Where-Object { $_.StartsWith('DEBUG|') -and $_ -match 'oops' }).Count | Should -BeGreaterThan 0
        $script:HostLines.Count | Should -Be 0
    }

    It 'PU-18 gives $null and ends git and the programs it started when git runs longer than 10 seconds' {
        if (Skip-OnWindows) { return }
        $null = New-FakeGit
        Set-Env 'FAKE_SLEEP' '60'
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $result = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z')
        $clock.Stop()
        $result | Should -BeNullOrEmpty
        $clock.Elapsed.TotalSeconds | Should -BeGreaterThan 8
        $clock.Elapsed.TotalSeconds | Should -BeLessThan 40
        foreach ($suffix in '.pid', '.pid2') {
            $lines = @(Get-FakeGitLines $suffix)
            if ($lines.Count -eq 0) { continue }
            # A process that ended but is not yet collected by its parent (a zombie) is not running.
            $state = "$(& sh -c ('ps -o stat= -p ' + $lines[0] + ' 2>/dev/null'))"
            $running = ($state.Trim().Length -gt 0) -and -not $state.Trim().StartsWith('Z')
            $running | Should -BeFalse -Because ('the process of ' + $suffix + ' is still running')
        }
    }

    It 'PU-18 never throws for a failure to start (a file that is no program)' {
        if (Skip-OnWindows) { return }
        $broken = P $script:Work 'broken-git'
        $null = New-Text $broken 'not a program'
        $script:FakeGitPath = $broken
        Mock Get-SwToolPath { $script:FakeGitPath }
        { $null = Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z') } | Should -Not -Throw
        Invoke-SwGitQuery -ProjectPath $script:Project -Arguments @('ls-files', '-z') | Should -BeNullOrEmpty
    }
}

# ============================================================================
# The real git (PU-18, PU-19, PU-20, S-4)
# ============================================================================

Describe 'the preview with the real git' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-18 PU-19 offers an ignored artifact that is not tracked, in a repository: no git is false, InRepository is true' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @('node_modules/') @('node_modules')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        $artifact = Find-Artifact $result 'node_modules'
        $artifact.InRepository | Should -BeTrue
        $artifact.NoGit | Should -BeFalse
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-19 does not offer an artifact that nothing ignores, and does not count it' {
        if (Skip-WithoutGit) { return }
        $null = New-RepoProject 'proj' @() @('node_modules')
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
        $result.Complete | Should -BeTrue
    }

    It 'PU-19 S-4 does not offer an artifact with a tracked file, although .gitignore names it, and does not count it' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @('node_modules/') @('node_modules')
        $null = Invoke-TestGit $project @('add', '-f', 'node_modules/x.js')
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-19 S-4 never offers dist when dist/keep.js is tracked and dist/ is ignored (added by force)' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @('dist/') @('dist', 'node_modules')
        $null = New-File (P $project 'dist' 'keep.js') 4
        $null = Invoke-TestGit $project @('add', '-f', 'dist/keep.js')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @()
    }

    It 'PU-18 PU-19 works in a project folder with <Case> in its name, for an ignored and for a tracked artifact' -ForEach $script:OddFolders {
        if (Skip-WithoutGit) { return }
        if ($UnixOnly -and $script:OnWindows) { Set-ItResult -Skipped -Because 'this host does not allow that folder name'; return }
        $project = New-BuildProject $script:Base $Name @('node_modules')
        New-TestRepo $project @('node_modules/')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        $null = Invoke-TestGit $project @('add', '-f', 'node_modules/x.js')
        $again = Get-Preview @($script:Base)
        @($again.Projects).Count | Should -Be 0
        $again.SkippedUnverified | Should -Be 0
    }

    It 'PU-18 S-6 ignores GIT_INDEX_FILE and GIT_LITERAL_PATHSPECS of the calling process: a tracked artifact stays not offered' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @('node_modules/') @('node_modules')
        $null = Invoke-TestGit $project @('add', '-f', 'node_modules/x.js')
        $empty = New-Text (P $script:Work 'empty-index') ''
        Set-Env 'GIT_INDEX_FILE' $empty
        Set-Env 'GIT_LITERAL_PATHSPECS' '1'
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-18 S-6 ignores GIT_DIR and GIT_WORK_TREE of the calling process' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @('node_modules/') @('node_modules')
        $other = New-Dir (P $script:Work 'other-repo')
        New-TestRepo $other @()
        Set-Env 'GIT_DIR' (P $other '.git')
        Set-Env 'GIT_WORK_TREE' $other
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
    }

    It 'PU-20 does not take an ignore file set in .git/config (core.excludesFile) for a source: dist is not offered' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @() @('dist')
        $extra = New-Text (P $script:Work 'extra-ignore') "dist/`n"
        $null = Invoke-TestGit $project @('config', 'core.excludesFile', $extra)
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-20 does not take an ignore file brought in by include.path of the local configuration for a source' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @() @('dist')
        $extra = New-Text (P $script:Work 'extra-ignore') "dist/`n"
        $included = New-Text (P $script:Work 'included.cfg') ("[core]`n`texcludesFile = " + $extra.Replace('\', '/') + "`n")
        $null = Invoke-TestGit $project @('config', 'include.path', $included)
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-20 does not take the personal ignore file below HOME/.config/git for a source, and does take .gitignore' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @() @('dist')
        $null = New-Text (P $script:FakeHome '.config' 'git' 'ignore') "dist`n"
        # Git for Windows looks for the home folder in USERPROFILE as well; the file lies in both places.
        $null = New-Text (P $script:Profile '.config' 'git' 'ignore') "dist`n"
        $without = Get-Preview @($script:Base)
        @($without.Projects).Count | Should -Be 0
        $null = New-Text (P $project '.gitignore') "dist/`n"
        $with = Get-Preview @($script:Base)
        @(Get-OfferedNames $with) | Should -Be @('dist')
    }

    It 'PU-20 does not take the ignore file below XDG_CONFIG_HOME of the calling process for a source' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @('node_modules/') @('dist', 'node_modules')
        $xdg = New-Dir (P $script:Work 'xdg')
        $null = New-Text (P $xdg 'git' 'ignore') "*`n"
        Set-Env 'XDG_CONFIG_HOME' $xdg
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
    }

    It 'PU-20 takes .git/info/exclude for a source' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @() @('dist')
        $null = New-Text (P $project '.git' 'info' 'exclude') "dist/`n"
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('dist')
    }

    It 'PU-20 takes the .gitignore of an ancestor folder of the project inside the repository' {
        if (Skip-WithoutGit) { return }
        $repo = New-Dir (P $script:Base 'repo')
        New-TestRepo $repo @('node_modules/')
        $null = New-Project $repo 'sub'
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        (Find-Artifact $result 'node_modules').InRepository | Should -BeTrue
    }

    It 'PU-18 PU-41 does not offer and counts the candidates of a project whose .git is an empty folder (git fails)' {
        if (Skip-WithoutGit) { return }
        $project = New-BuildProject $script:Base 'proj' @('node_modules', 'dist')
        New-GitFolder $project
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 2
        $result.Complete | Should -BeFalse
    }

    It 'PU-18 gives the exit code 128 for a query in an empty .git folder' {
        if (Skip-WithoutGit) { return }
        $project = New-Dir (P $script:Base 'proj')
        New-GitFolder $project
        $result = Invoke-SwGitQuery -ProjectPath $project -Arguments @('ls-files', '-z', '-c', '--', ':(literal,icase)node_modules')
        $result | Should -Not -BeNullOrEmpty
        $result.ExitCode | Should -Be 128
    }

    It 'PU-18 asks git for a real repository with the two queries and reads the answers' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @('node_modules/') @('node_modules')
        $tracked = Invoke-SwGitQuery -ProjectPath $project -Arguments @('ls-files', '-z', '-c', '--', ':(literal,icase)node_modules')
        $tracked.ExitCode | Should -Be 0
        $tracked.Output | Should -BeExactly ''
        $ignored = Invoke-SwGitQuery -ProjectPath $project -Arguments @('check-ignore', '--', 'node_modules')
        $ignored.ExitCode | Should -Be 0
        $ignored.Output.Trim() | Should -BeExactly 'node_modules'
    }

    It 'PU-18 gives exit 1 and no output for check-ignore when nothing is ignored' {
        if (Skip-WithoutGit) { return }
        $project = New-RepoProject 'proj' @() @('node_modules')
        $ignored = Invoke-SwGitQuery -ProjectPath $project -Arguments @('check-ignore', '--', 'node_modules')
        $ignored.ExitCode | Should -Be 1
        $ignored.Output | Should -BeExactly ''
    }

    It 'PU-18 starts a query only below an existing folder: a missing project folder gives an exit code of git or $null, and never throws' {
        if (Skip-WithoutGit) { return }
        { $null = Invoke-SwGitQuery -ProjectPath (P $script:Work 'does-not-exist') -Arguments @('ls-files', '-z') } | Should -Not -Throw
    }
}
