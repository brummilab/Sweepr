# Sweepr - tests for the search of the purge command in lib\clean\projects.ps1: the walk below a search folder
# (depth, folders that are never entered, links, unreadable folders, time limits), the project files, outer and
# inner projects, the result object of Get-SwPurgePreview (fields, sorting, sums), the preview as data for
# sw check (only reads, old name), "recent" (Get-SwPurgeChangeState, Get-SwPurgeNow, the budget per project)
# and the effect of the time limits per phase.
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeMain, SwPurgeRoots, SwPurgeArtifacts, SwPurgeGit, SwPurgeList, SwPurgeSelect and
# SwPurgeRemove.
#
# Interface pinned here (lib\clean\projects.ps1):
#   Get-SwPurgePreview -SearchPaths -MaxDepth -MaxSecondsPerRoot -MaxTotalSeconds -MaxSizeFiles   one object:
#     Projects (outer projects: Path Name DisplayPath Marker TotalBytes SizeComplete Artifacts Recent RecentReason),
#     TotalBytes, Roots (Path Exists Searched TimedOut), SkippedUnverified, UnsearchedFolders,
#     WhitelistUnreadable, Complete, SelectAllBytes, SizeComplete;
#     artifacts: Path Name Type Language SizeBytes SizeComplete RelativePath ProjectPath VirtualEnv NoGit
#     SelectedByDefault Snapshot InRepository
#   Get-SwPurgeChangeState -ProjectPath -Since -ExcludePaths -Seconds   'changed', 'unchanged' or 'unknown'
#   Get-SwPurgeNow                                                      [datetime], once per preview
#   $script:SwPurgeRecentBudgetSeconds                                  seconds per project for the change check
#
# Seams used with Mock: Get-SwPurgeDriveType (Fixed), Get-SwPurgeNow, Get-SwPurgeChangeState, Get-SwPurgeReparseKind,
# Get-SwPurgeFolderMarker, Test-SwPurgePlainFile, Test-SwProtectedPath, Get-SwWhitelistState, Get-SwTreeItems, the
# commands that change something (read-only check), the writers of the log module. The identity functions are
# replaced by substitute objects, as on every host other than Windows. Nothing outside $TestDrive is touched.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host.
#   - A creation time that differs from the write time can only be set on Windows ([W]).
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

    $script:RootState = Save-State
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'file_ops.ps1', 'ui.ps1', 'common.ps1', 'tui_binaries.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:ProjectsScript

    function script:Get-ProjectNames($Preview) { @($Preview.Projects | ForEach-Object { [string]$_.Name } | Sort-Object) }
    # A time as a whole second, so that a file system with coarse time stamps keeps it exactly.
    function script:Get-WholeSecond([datetime]$Time) { [System.DateTime]::new(($Time.Ticks - ($Time.Ticks % [TimeSpan]::TicksPerSecond)), $Time.Kind) }
    function script:Set-FileTimes([string]$Path, [datetime]$Time) {
        [System.IO.File]::SetCreationTime($Path, $Time)
        [System.IO.File]::SetLastWriteTime($Path, $Time)
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The search: depth, folders never entered, links, unreadable folders, time limits (PU-10)
# ============================================================================

Describe 'the search for projects' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-10 finds projects by depth: MaxDepth <Depth> gives <Expected>' -ForEach @(
        @{ Depth = 0; Expected = @() }
        @{ Depth = 1; Expected = @('app', 'py') }
        @{ Depth = 2; Expected = @('app', 'depth1', 'py') }
        @{ Depth = 3; Expected = @('app', 'deep', 'depth1', 'py') }
        @{ Depth = 4; Expected = @('app', 'deep', 'depth1', 'py') }
    ) {
        $null = New-Project $script:Base 'app'
        $null = New-Project $script:Base 'py' -Files @('requirements.txt') -Folders @('.venv')
        $null = New-Project (P $script:Base 'level1') 'depth1'
        $null = New-Project (P $script:Base 'x' 'y') 'deep'
        $result = Get-Preview @($script:Base) @{ MaxDepth = $Depth }
        (Get-ProjectNames $result) | Should -Be $Expected
    }

    It 'PU-10 finds a project on the level MaxDepth and not one on the level MaxDepth plus one (standard 4)' {
        $null = New-Project (P $script:Base 'q' 'r' 's') 't'
        $null = New-Project (P $script:Base 'u' 'v' 'w' 'x') 'y'
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('t')
    }

    It 'PU-10 treats the search folder itself as level 0 and as a possible project' {
        $null = New-Text (P $script:Base 'package.json') '{}'
        $null = New-File (P $script:Base 'node_modules' 'x.js') 4
        $result = Get-Preview @($script:Base) @{ MaxDepth = 0 }
        @($result.Projects).Count | Should -Be 1
        $result.Projects[0].Path | Should -Be $script:Base
    }

    It 'PU-10 does not take a package inside node_modules for a project of its own' {
        $project = New-Project $script:Base 'app'
        $null = New-Text (P $project 'node_modules' 'dependency' 'package.json') '{}'
        $null = New-File (P $project 'node_modules' 'dependency' 'node_modules' 'x.js') 4
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('app')
        @($result.Projects[0].Artifacts).Count | Should -Be 1
    }

    It 'PU-10 S-20 never enters the folder <Folder> below the search folder, and finds a project in a folder named Work' -ForEach @(
        @{ Folder = 'AppData' }
        @{ Folder = 'appdata' }
        @{ Folder = '$RECYCLE.BIN' }
        @{ Folder = 'System Volume Information' }
        @{ Folder = 'steamapps' }
        @{ Folder = '.cursor' }
        @{ Folder = '.hidden-tool' }
        @{ Folder = '.git' }
        @{ Folder = '.idea' }
        @{ Folder = 'vendor' }
        @{ Folder = 'node_modules' }
        @{ Folder = 'build' }
        @{ Folder = 'dist' }
        @{ Folder = 'target' }
        @{ Folder = 'bin' }
        @{ Folder = 'obj' }
        @{ Folder = '__pycache__' }
    ) {
        $null = New-Project (P $script:Base $Folder) 'inner'
        $null = New-Project (P $script:Base 'Work') 'x'
        Mock Get-SwPurgeFolderMarker { 'none' }
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('x')
    }

    It 'PU-10 S-20 never enters a folder that holds steamapps, or a file libraryfolder.vdf, and finds its neighbor' {
        $null = New-Dir (P $script:Base 'SteamLibrary' 'steamapps')
        $null = New-Project (P $script:Base 'SteamLibrary') 'game'
        $null = New-Text (P $script:Base 'SteamLibrary2' 'libraryfolder.vdf') '"libraryfolder"'
        $null = New-Project (P $script:Base 'SteamLibrary2') 'game'
        $null = New-Project (P $script:Base 'steamapps' 'common') 'game'
        $null = New-Project (P $script:Base 'Games') 'normal'
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('normal')
    }

    It 'PU-10 enters a search folder that is named like a folder never entered below one (.config)' {
        $root = New-Dir (P $script:Work '.config')
        $null = New-Project $root 'app'
        $result = Get-Preview @($root)
        (Get-ProjectNames $result) | Should -Be @('app')
    }

    It 'PU-10 does not take a project in a folder build, dist, target, bin or vendor for a find (by design)' {
        $null = New-Project (P $script:Base 'app' 'build') 'tool'
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('app')
    }

    It 'PU-10 S-7 never enters a folder link, and a link is not a project; with kind junction nothing is counted' {
        $target = New-Dir (P $script:Work 'target')
        $null = New-Project $target 'behind'
        $null = New-Project $script:Base 'app'
        if (-not (New-TestLink (P $script:Base 'link') $target)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        Mock Get-SwPurgeReparseKind { 'junction' }
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('app')
        $result.UnsearchedFolders | Should -Be 0
    }

    It 'PU-10 S-7 counts a link of another kind than a junction in UnsearchedFolders, and Complete is false' {
        $target = New-Dir (P $script:Work 'target')
        $null = New-Project $target 'behind'
        $null = New-Project $script:Base 'app'
        if (-not (New-TestLink (P $script:Base 'link') $target)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        Mock Get-SwPurgeReparseKind { 'other' }
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('app')
        $result.UnsearchedFolders | Should -Be 1
        $result.Complete | Should -BeFalse
    }

    It 'PU-10 skips an unreadable folder, finds the others, counts the folder in UnsearchedFolders and makes Complete false' {
        if (-not (Test-CanDenyRead)) { Set-ItResult -Skipped -Because 'the superuser can read every folder'; return }
        $null = New-Project $script:Base 'good'
        $locked = New-Dir (P $script:Base 'locked')
        $null = New-Project $locked 'hidden'
        Set-AgeAll $script:Base 30
        if (-not (Deny-Read $locked)) { Set-ItResult -Skipped -Because 'the access to a folder cannot be denied here'; return }
        try {
            $result = Get-Preview @($script:Base) -Fresh
            (Get-ProjectNames $result) | Should -Be @('good')
            $result.UnsearchedFolders | Should -Be 1
            $result.Complete | Should -BeFalse
        }
        finally { Restore-Read $locked }
    }

    It 'PU-10 with -MaxSecondsPerRoot 0 finds no project, TimedOut of the root is true and Complete is false' {
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base) @{ MaxSecondsPerRoot = 0 }
        @($result.Projects).Count | Should -Be 0
        $result.Roots[0].TimedOut | Should -BeTrue
        $result.Complete | Should -BeFalse
    }

    It 'PU-10 PU-42 with -MaxTotalSeconds 0 every root is TimedOut, and both roots are listed' {
        $second = New-Dir (P $script:Work 'second')
        $null = New-Project $script:Base 'app'
        $null = New-Project $second 'other'
        $result = Get-Preview @($script:Base, $second) @{ MaxTotalSeconds = 0 }
        @($result.Roots).Count | Should -Be 2
        $result.Roots[0].TimedOut | Should -BeTrue
        $result.Roots[1].TimedOut | Should -BeTrue
        @($result.Projects).Count | Should -Be 0
        $result.Complete | Should -BeFalse
    }

    It 'PU-10 PU-42 leaves TimedOut false and Complete true when the limits are not reached' {
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base) @{ MaxSecondsPerRoot = 60; MaxTotalSeconds = 600 }
        $result.Roots[0].TimedOut | Should -BeFalse
        $result.Complete | Should -BeTrue
    }

    It 'PU-10 [W] does not enter a junction and counts nothing for it, and finds no project behind it' {
        Assert-Windows
        $target = New-Dir (P $script:Work 'junction-target')
        $null = New-Project $target 'behind'
        $null = New-Project $script:Base 'app'
        $junction = P $script:Base 'link'
        [void](New-Item -ItemType Junction -Path $junction -Target $target)
        $script:Links.Add($junction)
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('app')
        $result.UnsearchedFolders | Should -Be 0
    }

    It 'PU-10 [W] does not enter a symbolic link to a folder and counts it in UnsearchedFolders' {
        Assert-Windows
        $target = New-Dir (P $script:Work 'symlink-target')
        $null = New-Project $target 'behind'
        $null = New-Project $script:Base 'app'
        $link = P $script:Base 'symlink'
        [void](New-Item -ItemType SymbolicLink -Path $link -Target $target)
        $script:Links.Add($link)
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('app')
        $result.UnsearchedFolders | Should -Be 1
    }
}

# ============================================================================
# Project files (PU-11)
# ============================================================================

Describe 'what makes a folder a project' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-11 takes a folder with the file <Marker> for a project, and gives its name as Marker' -ForEach @(
        @{ Marker = 'package.json' }
        @{ Marker = 'composer.json' }
        @{ Marker = 'Cargo.toml' }
        @{ Marker = 'go.mod' }
        @{ Marker = 'pom.xml' }
        @{ Marker = 'build.gradle' }
        @{ Marker = 'build.gradle.kts' }
        @{ Marker = 'requirements.txt' }
        @{ Marker = 'pyproject.toml' }
        @{ Marker = 'app.csproj' }
        @{ Marker = 'app.fsproj' }
        @{ Marker = 'app.vbproj' }
        @{ Marker = 'app.sln' }
        @{ Marker = 'PACKAGE.JSON' }
        @{ Marker = 'App.CSPROJ' }
    ) {
        $null = New-Project $script:Base 'proj' -Files @($Marker)
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 1
        $result.Projects[0].Marker | Should -BeExactly $Marker
    }

    It 'PU-11 does not take a folder with only <File> for a project' -ForEach @(
        @{ File = 'CMakeLists.txt' }
        @{ File = 'setup.py' }
        @{ File = 'Makefile' }
        @{ File = 'settings.gradle' }
        @{ File = 'readme.txt' }
        @{ File = 'package.json.bak' }
    ) {
        $null = New-Project $script:Base 'proj' -Files @($File)
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-11 gives the first file name in ascending order, without regard to letter case, as Marker' -ForEach @(
        @{ Files = @('package.json', 'go.mod'); Expected = 'go.mod' }
        @{ Files = @('b.csproj', 'a.sln'); Expected = 'a.sln' }
        @{ Files = @('Cargo.toml', 'build.gradle', 'package.json'); Expected = 'build.gradle' }
        @{ Files = @('B.sln', 'a.csproj'); Expected = 'a.csproj' }
    ) {
        $null = New-Project $script:Base 'proj' -Files $Files
        $result = Get-Preview @($script:Base)
        $result.Projects[0].Marker | Should -BeExactly $Expected
    }

    It 'PU-11 does not show a project without an offered artifact' {
        $null = New-Project $script:Base 'clean' -Files @('package.json') -Folders @()
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-11 S-23 takes a folder named like a project file for no marker' {
        $project = New-Dir (P $script:Base 'proj')
        $null = New-Dir (P $project 'package.json')
        $null = New-File (P $project 'node_modules' 'x.js') 4
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-11 S-23 takes a project file that is not an ordinary file (link, placeholder) for no marker, and reads nothing from it' {
        $null = New-Project $script:Base 'proj'
        Mock Test-SwPurgePlainFile { $false }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-11 S-23 asks Test-SwPurgePlainFile for the path of the project file' {
        $project = New-Project $script:Base 'proj'
        $script:Asked = [System.Collections.Generic.List[string]]::new()
        Mock Test-SwPurgePlainFile { $script:Asked.Add([string]$Path); $true }
        $null = Get-Preview @($script:Base)
        @($script:Asked | Where-Object { (Fold $_) -eq (Fold (P $project 'package.json')) }).Count | Should -BeGreaterThan 0
    }

    It 'PU-11 S-20 never takes the profile folder for a project, offers nothing from it, and finds a project below it' {
        $script:ProtectedPaths = @()
        $script:ExactProtectedPaths = @()
        $null = New-Text (P $script:Profile 'package.json') '{}'
        $null = New-File (P $script:Profile 'node_modules' 'y.js') 4
        $null = New-File (P $script:Profile '.gradle' 'x') 4
        $null = New-Project (P $script:Profile 'Code') 'app'
        Set-AgeAll $script:Profile 30
        $result = Get-SwPurgePreview -SearchPaths @($script:Profile)
        (Get-ProjectNames $result) | Should -Be @('app')
    }

    It 'PU-11 S-20 takes a project of the same shape below the profile folder (positive control)' {
        $script:ProtectedPaths = @()
        $script:ExactProtectedPaths = @()
        $null = New-Project (P $script:Profile 'Code') 'other' -Folders @('node_modules')
        Set-AgeAll $script:Profile 30
        $result = Get-SwPurgePreview -SearchPaths @($script:Profile)
        (Get-ProjectNames $result) | Should -Be @('other')
    }

    It 'PU-11 S-20 S-9 never takes a protected folder for a project, but finds the projects below it' {
        $protected = New-Project $script:Base 'prot'
        $null = New-Project $protected 'sub'
        $script:ProtFolder = $protected
        Mock Test-SwProtectedPath { (Fold $Path) -eq (Fold $script:ProtFolder) }
        $result = Get-Preview @($script:Base)
        (Get-ProjectNames $result) | Should -Be @('sub')
    }
}

# ============================================================================
# Outer and inner projects (PU-12)
# ============================================================================

Describe 'outer and inner projects' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-12 puts the artifacts of an inner project at the outer project, with the path relative to it' {
        $mono = New-Project $script:Base 'mono' -Bytes 10
        $null = New-Project (P $mono 'packages') 'web' -Bytes 20
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 1
        $project = $result.Projects[0]
        $project.Name | Should -BeExactly 'mono'
        @($project.Artifacts | ForEach-Object { $_.RelativePath }) | Should -Be @('node_modules', ('packages' + $script:Sep + 'web' + $script:Sep + 'node_modules'))
        $project.TotalBytes | Should -Be 30
    }

    It 'PU-12 keeps ProjectPath at the project that holds the artifact directly' {
        $mono = New-Project $script:Base 'mono'
        $web = New-Project (P $mono 'packages') 'web'
        $result = Get-Preview @($script:Base)
        $outer = Find-Artifact $result 'node_modules'
        $inner = Find-Artifact $result ('packages' + $script:Sep + 'web' + $script:Sep + 'node_modules')
        $outer.ProjectPath | Should -Be $mono
        $inner.ProjectPath | Should -Be $web
        $inner.Path | Should -Be (P $web 'node_modules')
    }

    It 'PU-12 puts inner projects found deep below the outer project, and a chain of three, with the outermost' {
        $a = New-Project $script:Base 'a'
        $b = New-Project (P $a 'b') 'c'
        $null = New-Project $b 'd'
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 1
        @($result.Projects[0].Artifacts).Count | Should -Be 3
    }

    It 'PU-12 sorts the artifacts of a project by RelativePath without regard to letter case' {
        $mono = New-Project $script:Base 'mono'
        $null = New-Project (P $mono 'Zeta') 'z'
        $null = New-Project (P $mono 'alpha') 'a'
        $result = Get-Preview @($script:Base)
        $paths = @($result.Projects[0].Artifacts | ForEach-Object { $_.RelativePath })
        $paths | Should -Be @('alpha/a/node_modules'.Replace('/', $script:Sep), 'node_modules', 'Zeta/z/node_modules'.Replace('/', $script:Sep))
    }

    It 'PU-12 does not let a search folder take inner projects: a folder named as search folder keeps the packages below it as projects of their own' {
        $mono = New-Project $script:Base 'mono'
        $null = New-Project (P $mono 'packages') 'web'
        $result = Get-Preview @($script:Base, $mono)
        $names = Get-ProjectNames $result
        $names | Should -Be @('mono', 'web')
        @($result.Roots).Count | Should -Be 2
    }

    It 'PU-12 takes the search folder itself as an outer project with its own artifacts, and the projects below as projects of their own' {
        $null = New-Text (P $script:Base 'package.json') '{}'
        $null = New-File (P $script:Base 'node_modules' 'x.js') 4
        $null = New-Project $script:Base 'a'
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 2
        (Get-ProjectNames $result) | Should -Be @('a', 'code')
    }

    It 'PU-12 counts a project that two search folders reach once' {
        $mono = New-Project $script:Base 'mono'
        $result = Get-Preview @($script:Base, $mono)
        @($result.Projects).Count | Should -Be 1
        $result.TotalBytes | Should -Be $result.Projects[0].TotalBytes
    }

    It 'PU-12 gives two projects with the same folder name below different parents two entries' {
        $null = New-Project (P $script:Base 'shop') 'frontend'
        $null = New-Project (P $script:Base 'blog') 'frontend'
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 2
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('frontend', 'frontend')
        @($result.Projects | ForEach-Object { $_.Path } | Select-Object -Unique).Count | Should -Be 2
    }

    It 'PU-12 gives a relative path of only the name for an artifact of the outer project itself' {
        $null = New-Project $script:Base 'single'
        $result = Get-Preview @($script:Base)
        $result.Projects[0].Artifacts[0].RelativePath | Should -BeExactly 'node_modules'
    }
}

# ============================================================================
# The result of the preview (PU-25)
# ============================================================================

Describe 'Get-SwPurgePreview result' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-25 gives the projects sorted by size, with sums and the fields of a node and a python project' {
        $null = New-Project $script:Base 'app' -Bytes 1500
        $null = New-Project $script:Base 'py' -Files @('requirements.txt') -Folders @('.venv') -Bytes 2985
        $result = Get-Preview @($script:Base)
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('py', 'app')
        $result.TotalBytes | Should -Be 4500
        $app = Find-Project $result 'app'
        $app.TotalBytes | Should -Be 1500
        $app.Artifacts[0].Language | Should -BeExactly 'JavaScript/Node.js'
        $app.Artifacts[0].Type | Should -BeExactly 'Directory'
        $app.Artifacts[0].Path | Should -Be (P $script:Base 'app' 'node_modules')
        $app.Artifacts[0].SizeBytes | Should -Be 1500
        $result.SelectAllBytes | Should -Be 1500
    }

    It 'PU-25 gives a project name that is the last segment of the folder, a path, a marker and a display path' {
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base)
        $project = $result.Projects[0]
        $project.Name | Should -BeExactly 'app'
        $project.Path | Should -Be (P $script:Base 'app')
        $project.Marker | Should -BeExactly 'package.json'
        $project.DisplayPath | Should -Not -BeNullOrEmpty
    }

    It 'PU-25 sorts projects of the same size by path without regard to letter case, ascending' {
        $null = New-Project $script:Base 'beta' -Bytes 10
        $null = New-Project $script:Base 'Alpha' -Bytes 10
        $null = New-Project $script:Base 'gamma' -Bytes 10
        $result = Get-Preview @($script:Base)
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('Alpha', 'beta', 'gamma')
    }

    It 'PU-25 reads two roots of which the second lies in the first: the project once, both roots listed, the sum of all' {
        $null = New-Project $script:Base 'app' -Bytes 1500
        $null = New-Project $script:Base 'py' -Files @('requirements.txt') -Folders @('.venv') -Bytes 2985
        $result = Get-Preview @($script:Base, (P $script:Base 'app'))
        @($result.Roots).Count | Should -Be 2
        $result.TotalBytes | Should -Be 4500
        @($result.Projects | Where-Object { $_.Name -eq 'app' }).Count | Should -Be 1
    }

    It 'PU-25 keeps the order of the roots for a missing and an existing folder' {
        $missing = P $script:Work 'gone'
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($missing, $script:Base)
        @($result.Roots | ForEach-Object { $_.Path }) | Should -Be @($missing, $script:Base)
        @($result.Roots | ForEach-Object { $_.Exists }) | Should -Be @($false, $true)
        @($result.Roots | ForEach-Object { $_.Searched }) | Should -Be @($false, $true)
        @($result.Roots | ForEach-Object { $_.TimedOut }) | Should -Be @($false, $false)
        $result.Complete | Should -BeTrue
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-25 shows neither a folder without a project file nor a project without an artifact' {
        $null = New-File (P $script:Base 'loose' 'node_modules' 'x.js') 4
        $null = New-Project $script:Base 'empty' -Folders @()
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.TotalBytes | Should -Be 0
    }

    It 'PU-25 gives exactly one object and writes nothing to the console or to the streams' {
        $null = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 30
        $all = @(& { Get-SwPurgePreview -SearchPaths @($script:Base) } *>&1)
        $all.Count | Should -Be 1
        ($all[0] -is [System.Management.Automation.InformationRecord]) | Should -BeFalse
        $script:HostLines.Count | Should -Be 0
        @($script:Log | Where-Object { -not $_.StartsWith('DEBUG|') }).Count | Should -Be 0
    }

    It 'PU-25 gives the fields of the object, a project and an artifact with the types of the interface' {
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base)
        $names = @($result.PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($name in 'Projects', 'TotalBytes', 'Roots', 'SkippedUnverified', 'UnsearchedFolders', 'WhitelistUnreadable', 'Complete', 'SelectAllBytes', 'SizeComplete') {
            $names | Should -Contain $name
        }
        $result.TotalBytes | Should -BeOfType [long]
        $result.SelectAllBytes | Should -BeOfType [long]
        $result.SkippedUnverified | Should -BeOfType [int]
        $result.UnsearchedFolders | Should -BeOfType [int]
        $result.Complete | Should -BeOfType [bool]
        $result.SizeComplete | Should -BeOfType [bool]
        $result.WhitelistUnreadable | Should -BeOfType [bool]
        $projectNames = @($result.Projects[0].PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($name in 'Path', 'Name', 'DisplayPath', 'Marker', 'TotalBytes', 'SizeComplete', 'Artifacts', 'Recent', 'RecentReason') { $projectNames | Should -Contain $name }
        $result.Projects[0].TotalBytes | Should -BeOfType [long]
        $artifactNames = @($result.Projects[0].Artifacts[0].PSObject.Properties | ForEach-Object { $_.Name })
        foreach ($name in 'Path', 'Name', 'Type', 'Language', 'SizeBytes', 'SizeComplete', 'RelativePath', 'ProjectPath', 'VirtualEnv', 'NoGit', 'SelectedByDefault', 'Snapshot', 'InRepository') {
            $artifactNames | Should -Contain $name
        }
        $result.Projects[0].Artifacts[0].SizeBytes | Should -BeOfType [long]
        $result.Projects[0].Artifacts[0].SelectedByDefault | Should -BeOfType [bool]
        $result.Roots[0].Exists | Should -BeOfType [bool]
    }

    It 'PU-25 gives the project and the artifacts as arrays, also for one project with one artifact' {
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base)
        ($result.Projects -is [array]) | Should -BeTrue
        ($result.Projects[0].Artifacts -is [array]) | Should -BeTrue
        ($result.Roots -is [array]) | Should -BeTrue
    }

    It 'PU-25 selects an artifact by default only when it is no virtual environment, not marked no git, and its project is not recent' {
        $null = New-Project $script:Base 'py' -Files @('requirements.txt', 'package.json') -Folders @('.venv', 'node_modules') -Bytes 100
        $result = Get-Preview @($script:Base)
        (Find-Artifact $result 'node_modules').SelectedByDefault | Should -BeTrue
        (Find-Artifact $result '.venv').SelectedByDefault | Should -BeFalse
        (Find-Artifact $result '.venv').VirtualEnv | Should -BeTrue
        (Find-Artifact $result 'node_modules').VirtualEnv | Should -BeFalse
        $result.SelectAllBytes | Should -Be (Find-Artifact $result 'node_modules').SizeBytes
    }

    It 'PU-25 gives SelectAllBytes 0 when every project is recent' {
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base) -Fresh
        $result.Projects[0].Recent | Should -BeTrue
        $result.Projects[0].Artifacts[0].SelectedByDefault | Should -BeFalse
        $result.SelectAllBytes | Should -Be 0
    }

    It 'PU-25 gives a Snapshot for each artifact, the one Get-SwPathSnapshot gave for it' {
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($script:Base)
        $artifact = $result.Projects[0].Artifacts[0]
        $artifact.Snapshot | Should -Not -BeNullOrEmpty
        (Fold ([string]$artifact.Snapshot.Path)) | Should -Be (Fold $artifact.Path)
    }

    It 'PU-25 puts no path outside the searched roots into the object' {
        $null = New-Project $script:Base 'app'
        $outside = New-Dir (P $script:Work 'outside')
        $null = New-Project $outside 'foreign'
        $result = Get-Preview @($script:Base)
        $rootFold = Fold $script:Base
        foreach ($project in @($result.Projects)) {
            (Fold $project.Path).StartsWith($rootFold) | Should -BeTrue
            foreach ($artifact in @($project.Artifacts)) { (Fold $artifact.Path).StartsWith($rootFold) | Should -BeTrue }
        }
    }

    It 'PU-25 reads the state of the whitelist once for the whole preview' {
        $null = New-Project $script:Base 'one'
        $null = New-Project $script:Base 'two' -Folders @('node_modules', '__pycache__')
        $script:StateReads = 0
        Mock Get-SwWhitelistState { $script:StateReads++; @{ KeepAll = $false; Rows = [System.Collections.Generic.List[object]]::new() } }
        $result = Get-Preview @($script:Base)
        @(Get-Artifacts $result).Count | Should -Be 3
        $script:StateReads | Should -Be 1
    }

    It 'PU-25 reads the clock once per preview, also with several projects' {
        $null = New-Project $script:Base 'one'
        $null = New-Project $script:Base 'two'
        $null = New-Project $script:Base 'three'
        $script:Clock = 0
        Mock Get-SwPurgeNow { $script:Clock++; [datetime]::Now }
        $null = Get-Preview @($script:Base)
        $script:Clock | Should -Be 1
    }

    It 'PU-25 the old preview name finds the same as the new one' {
        $null = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 30
        $old = Get-SweeprPurgePreview -SearchPaths @($script:Base)
        $new = Get-SwPurgePreview -SearchPaths @($script:Base)
        @($old.Projects | ForEach-Object { $_.Path }) | Should -Be @($new.Projects | ForEach-Object { $_.Path })
        $old.TotalBytes | Should -Be $new.TotalBytes
    }
}

# ============================================================================
# The preview only reads (PU-26)
# ============================================================================

Describe 'the preview as data for sw check' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-26 runs through with every command that changes something replaced by one that throws, and leaves the files' {
        $project = New-Project $script:Base 'app'
        $null = New-File (P $project '.venv' 'bin' 'python') 4
        $null = New-Text (P $project '.venv' 'pyvenv.cfg') 'home = /usr/bin'
        Set-AgeAll $script:Base 30
        $listing = Get-Listing $script:Base
        foreach ($name in 'Remove-Item', 'New-Item', 'Set-Content', 'Add-Content', 'Out-File', 'Move-Item', 'Copy-Item', 'Rename-Item', 'Start-Process',
            'Stop-Process', 'Set-ItemProperty', 'Clear-Host', 'Read-Host', 'Remove-SwItem', 'Remove-SwItems', 'Clear-SwDirectoryContents',
            'Remove-SwOldFiles', 'Remove-SwDirectoryTree', 'Remove-SwTreeEntry', 'Write-SweeprOperation', 'Write-SwOperation') {
            Mock -CommandName $name -MockWith { throw 'a command that changes something was called' }
        }
        $result = Get-SwPurgePreview -SearchPaths @($script:Base)
        @($result.Projects).Count | Should -Be 1
        Same-Listing (Get-Listing $script:Base) $listing | Should -BeTrue
        [System.IO.File]::Exists((P $project 'node_modules' 'x.js')) | Should -BeTrue
        [System.IO.File]::Exists((P $project '.venv' 'bin' 'python')) | Should -BeTrue
    }

    It 'PU-26 writes no operations log line, and creates no file below the data folder' {
        $null = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 30
        $null = Get-SwPurgePreview -SearchPaths @($script:Base)
        $script:Ops.Count | Should -Be 0
        [System.IO.Directory]::Exists($script:Data) | Should -BeFalse
    }

    It 'PU-26 without -SearchPaths searches the standard folders and never reads purge_paths.txt' {
        $listed = New-Dir (P $script:Work 'listed')
        $empty = New-Dir (P $script:Work 'empty')
        $null = New-Project $listed 'app'
        Set-AgeAll $script:Work 30
        $script:DefaultSearchPaths = @($empty)
        $null = New-Text (P $script:Config.ConfigPath 'purge_paths.txt') $listed
        $result = Get-SwPurgePreview
        @($result.Roots | ForEach-Object { Fold $_.Path }) | Should -Be @((Fold $empty))
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-26 the old name Get-SweeprPurgePreview without -SearchPaths asks Get-SwPurgePreview without -SearchPaths' {
        $script:Seen = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwPurgePreview { $script:Seen.Add((@($PesterBoundParameters.Keys | Sort-Object) -join ',')); [pscustomobject]@{ Projects = @() } }
        $null = Get-SweeprPurgePreview -MaxDepth 4 -MaxSecondsPerRoot 15 -MaxTotalSeconds 120 -MaxSizeFiles 50000
        $script:Seen[0] | Should -BeExactly 'MaxDepth,MaxSecondsPerRoot,MaxSizeFiles,MaxTotalSeconds'
    }
}

# ============================================================================
# recent: Get-SwPurgeChangeState (PU-23, PU-24)
# ============================================================================

Describe 'Get-SwPurgeChangeState' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Now = Get-WholeSecond ([datetime]::Now)
        $script:Since = $script:Now.AddDays(-7)
        $script:Project = New-Dir (P $script:Work 'proj')
        $null = New-Text (P $script:Project 'src' 'main.js') 'x'
        $null = New-Text (P $script:Project 'readme.txt') 'x'
        $null = New-Text (P $script:Project 'node_modules' 'x.js') 'x'
        Set-AgeAll $script:Project 30
    }
    AfterEach { Stop-Case }

    It 'PU-23 gives one of the three words as one string' {
        $result = @(Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10)
        $result.Count | Should -Be 1
        $result[0] | Should -BeOfType [string]
        $result[0] | Should -BeIn @('changed', 'unchanged', 'unknown')
    }

    It 'PU-23 gives unchanged when every file is older than the day it is asked about' {
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'unchanged'
    }

    It 'PU-23 gives changed when a file in a subfolder is newer' {
        Set-FileTimes (P $script:Project 'src' 'main.js') $script:Now.AddDays(-2)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'changed'
    }

    It 'PU-23 gives unchanged for a file with exactly the time asked about, and changed for one a second newer' {
        Set-FileTimes (P $script:Project 'readme.txt') $script:Since
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'unchanged'
        Set-FileTimes (P $script:Project 'readme.txt') $script:Since.AddSeconds(1)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'changed'
    }

    It 'PU-23 counts a time in the future as new' {
        Set-FileTimes (P $script:Project 'readme.txt') $script:Now.AddDays(2)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'changed'
    }

    It 'PU-23 leaves out the excluded folders with everything in them' {
        Set-FileTimes (P $script:Project 'node_modules' 'x.js') $script:Now.AddDays(-1)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @((P $script:Project 'node_modules')) -Seconds 10 | Should -BeExactly 'unchanged'
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'changed'
    }

    It 'PU-23 leaves out an excluded folder whose name holds brackets, and does not take a lookalike for it' {
        $null = New-File (P $script:Project 'lib [x]' 'a.js') 4
        $null = New-File (P $script:Project 'lib x' 'a.js') 4
        Set-AgeAll $script:Project 30
        Set-FileTimes (P $script:Project 'lib [x]' 'a.js') $script:Now.AddDays(-1)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @((P $script:Project 'lib [x]')) -Seconds 10 | Should -BeExactly 'unchanged'
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @((P $script:Project 'lib x')) -Seconds 10 | Should -BeExactly 'changed'
    }

    It 'PU-23 leaves out a folder .git at every depth' {
        $null = New-File (P $script:Project '.git' 'HEAD') 4
        $null = New-File (P $script:Project 'sub' '.git' 'index') 4
        Set-AgeAll $script:Project 30
        Set-FileTimes (P $script:Project '.git' 'HEAD') $script:Now.AddDays(-1)
        Set-FileTimes (P $script:Project 'sub' '.git' 'index') $script:Now.AddDays(-1)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'unchanged'
    }

    It 'PU-23 does not leave out the folder <Folder>, which Sweepr does not offer as an artifact' -ForEach @(
        @{ Folder = 'bin' }
        @{ Folder = '.idea' }
        @{ Folder = '.vs' }
        @{ Folder = '.vscode' }
        @{ Folder = 'coverage' }
        @{ Folder = 'out' }
        @{ Folder = 'dist' }
    ) {
        $file = New-File (P $script:Project $Folder 'f.txt') 4
        Set-FileTimes $file $script:Now.AddDays(-1)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'changed'
    }

    It 'PU-23 does not count the time of a folder' {
        [System.IO.Directory]::SetLastWriteTime((P $script:Project 'src'), $script:Now)
        [System.IO.Directory]::SetLastWriteTime($script:Project, $script:Now)
        [System.IO.Directory]::SetCreationTime($script:Project, $script:Now)
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'unchanged'
    }

    It 'PU-23 S-7 does not enter a folder link, so a new file behind it does not count' {
        if ($script:OnWindows) { Set-ItResult -Skipped -Because 'the time of a link itself cannot be set apart from the time of its target here'; return }
        $target = New-Dir (P $script:Work 'elsewhere')
        $file = New-File (P $target 'new.txt') 4
        Set-FileTimes $file $script:Now
        $linkPath = P $script:Project 'linked'
        if (-not (New-TestLink $linkPath $target)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        $null = & touch -h -d '30 days ago' $linkPath
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'unchanged'
    }

    It 'PU-24 gives unknown when the budget of seconds is used up at once (0), also for a project that has only old files' {
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 0 | Should -BeExactly 'unknown'
    }

    It 'PU-24 gives unknown for a folder that cannot be read, and never throws' {
        { $null = Get-SwPurgeChangeState -ProjectPath (P $script:Work 'does-not-exist') -Since $script:Since -ExcludePaths @() -Seconds 10 } | Should -Not -Throw
        Get-SwPurgeChangeState -ProjectPath (P $script:Work 'does-not-exist') -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'unknown'
    }

    It 'PU-23 [W] counts the newer of the creation time and the write time: written 30 days ago, created yesterday is changed' {
        Assert-Windows
        $file = P $script:Project 'readme.txt'
        [System.IO.File]::SetLastWriteTime($file, $script:Now.AddDays(-30))
        [System.IO.File]::SetCreationTime($file, $script:Now.AddDays(-1))
        Get-SwPurgeChangeState -ProjectPath $script:Project -Since $script:Since -ExcludePaths @() -Seconds 10 | Should -BeExactly 'changed'
    }
}

Describe 'Get-SwPurgeNow' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'PU-23 gives one [datetime] that is now' {
        $before = [datetime]::Now
        $values = @(Get-SwPurgeNow)
        $after = [datetime]::Now
        $values.Count | Should -Be 1
        $values[0] | Should -BeOfType [datetime]
        $values[0] | Should -BeGreaterOrEqual $before.AddSeconds(-2)
        $values[0] | Should -BeLessOrEqual $after.AddSeconds(2)
    }
}

# ============================================================================
# recent in the preview (PU-23, PU-24, PU-42)
# ============================================================================

Describe 'recent projects in the preview' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:Now = Get-WholeSecond ([datetime]::Now)
        Mock Get-SwPurgeNow { $script:Now }
    }
    AfterEach { Stop-Case }

    It 'PU-23 takes a project for recent with the reason changed when a file outside the artifacts was changed 2 days ago' {
        $project = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 30
        Set-FileTimes (P $project 'package.json') $script:Now.AddDays(-2)
        $result = Get-Preview @($script:Base) -Fresh
        $result.Projects[0].Recent | Should -BeTrue
        $result.Projects[0].RecentReason | Should -BeExactly 'changed'
        $result.Projects[0].Artifacts[0].SelectedByDefault | Should -BeFalse
    }

    It 'PU-23 takes a project for not recent when every file outside the artifacts is 8 days old, and the reason is null' {
        $project = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 8
        $result = Get-Preview @($script:Base) -Fresh
        $result.Projects[0].Recent | Should -BeFalse
        $result.Projects[0].RecentReason | Should -BeNullOrEmpty
        $result.Projects[0].Artifacts[0].SelectedByDefault | Should -BeTrue
    }

    It 'PU-23 does not count a file inside an artifact: only node_modules\x.js is one day old' {
        $project = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 30
        Set-FileTimes (P $project 'node_modules' 'x.js') $script:Now.AddDays(-1)
        $result = Get-Preview @($script:Base) -Fresh
        $result.Projects[0].Recent | Should -BeFalse
    }

    It 'PU-23 takes a project for not recent when the newest file is exactly 7 days old, and for recent a second newer' {
        $project = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 30
        Set-FileTimes (P $project 'package.json') $script:Now.AddDays(-7)
        (Get-Preview @($script:Base) -Fresh).Projects[0].Recent | Should -BeFalse
        Set-FileTimes (P $project 'package.json') $script:Now.AddDays(-7).AddSeconds(1)
        (Get-Preview @($script:Base) -Fresh).Projects[0].Recent | Should -BeTrue
    }

    It 'PU-23 takes the outer project for recent when a file of an inner project changed' {
        $mono = New-Project $script:Base 'mono'
        $web = New-Project (P $mono 'packages') 'web'
        $null = New-Text (P $web 'src' 'a.ts') 'x'
        Set-AgeAll $script:Base 30
        Set-FileTimes (P $web 'src' 'a.ts') $script:Now.AddDays(-1)
        $result = Get-Preview @($script:Base) -Fresh
        @($result.Projects).Count | Should -Be 1
        $result.Projects[0].Recent | Should -BeTrue
    }

    It 'PU-23 does not take a project for recent only because the time of a folder is new' {
        $project = New-Project $script:Base 'app'
        Set-AgeAll $script:Base 30
        [System.IO.Directory]::SetLastWriteTime($project, $script:Now)
        $result = Get-Preview @($script:Base) -Fresh
        $result.Projects[0].Recent | Should -BeFalse
    }

    It 'PU-23 asks Get-SwPurgeChangeState once per project with an offered artifact, with the outer folder, the day seven days back, the artifacts to leave out and a number of seconds' {
        $mono = New-Project $script:Base 'mono'
        $web = New-Project (P $mono 'packages') 'web'
        $null = New-Project $script:Base 'none' -Folders @()
        $script:Asked = [System.Collections.Generic.List[object]]::new()
        Mock Get-SwPurgeChangeState {
            $script:Asked.Add([pscustomobject]@{ ProjectPath = $ProjectPath; Since = $Since; ExcludePaths = @($ExcludePaths); Seconds = $Seconds })
            'unchanged'
        }
        $null = Get-Preview @($script:Base)
        $script:Asked.Count | Should -Be 1
        $script:Asked[0].ProjectPath | Should -Be $mono
        $script:Asked[0].Since | Should -Be $script:Now.AddDays(-7)
        @($script:Asked[0].ExcludePaths | ForEach-Object { Fold $_ }) | Should -Contain (Fold (P $mono 'node_modules'))
        @($script:Asked[0].ExcludePaths | ForEach-Object { Fold $_ }) | Should -Contain (Fold (P $web 'node_modules'))
        $script:Asked[0].Seconds | Should -BeGreaterThan 0
        $script:Asked[0].Seconds | Should -BeLessOrEqual 10
    }

    It 'PU-24 takes a project for recent with the reason unverified when the check answers <Answer>' -ForEach @(
        @{ Answer = 'unknown' }
        @{ Answer = 'throw' }
    ) {
        $null = New-Project $script:Base 'app'
        $script:Answer = $Answer
        Mock Get-SwPurgeChangeState { if ($script:Answer -eq 'throw') { throw 'check failure' }; $script:Answer }
        $result = Get-Preview @($script:Base)
        $result.Projects[0].Recent | Should -BeTrue
        $result.Projects[0].RecentReason | Should -BeExactly 'unverified'
        $result.Projects[0].Artifacts[0].SelectedByDefault | Should -BeFalse
    }

    It 'PU-24 takes the answer changed as recent with the reason changed, and unchanged as not recent' {
        $null = New-Project $script:Base 'app'
        Mock Get-SwPurgeChangeState { 'changed' }
        $changed = Get-Preview @($script:Base)
        $changed.Projects[0].RecentReason | Should -BeExactly 'changed'
        Mock Get-SwPurgeChangeState { 'unchanged' }
        $same = Get-Preview @($script:Base)
        $same.Projects[0].Recent | Should -BeFalse
    }

    It 'PU-24 PU-42 with a budget of 0 seconds per project every project is recent with the reason unverified, and Complete and TimedOut stay as they are' -ForEach @(
        @{ Value = 0 }
        @{ Value = -5 }
        @{ Value = 'abc' }
    ) {
        $null = New-Project $script:Base 'app'
        $null = New-Project $script:Base 'other'
        $script:SwPurgeRecentBudgetSeconds = $Value
        $result = Get-Preview @($script:Base)
        foreach ($project in @($result.Projects)) {
            $project.Recent | Should -BeTrue
            $project.RecentReason | Should -BeExactly 'unverified'
        }
        $result.Complete | Should -BeTrue
        $result.Roots[0].TimedOut | Should -BeFalse
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-24 with a large budget and only old files a project is not recent' {
        $null = New-Project $script:Base 'app'
        $script:SwPurgeRecentBudgetSeconds = 600
        $result = Get-Preview @($script:Base)
        $result.Projects[0].Recent | Should -BeFalse
    }

    It 'PU-24 reads the budget at every project, so a changed value counts for the next preview' {
        $null = New-Project $script:Base 'app'
        $script:SwPurgeRecentBudgetSeconds = 0
        (Get-Preview @($script:Base)).Projects[0].Recent | Should -BeTrue
        $script:SwPurgeRecentBudgetSeconds = 600
        (Get-Preview @($script:Base)).Projects[0].Recent | Should -BeFalse
    }

    It 'PU-23 asks Get-SwPurgeChangeState for no project that has no offered artifact' {
        $null = New-Project $script:Base 'none' -Folders @('build')
        $script:Calls = 0
        Mock Get-SwPurgeChangeState { $script:Calls++; 'unchanged' }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $script:Calls | Should -Be 0
    }
}

# ============================================================================
# Project folders with unusual names (S-15)
# ============================================================================

Describe 'project folders with names that look like patterns' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'S-15 finds a project in a folder named <Case> exactly once, with its own path and its own size' -ForEach @(
        @{ Case = 'brackets'; Name = 'app [x]'; UnixOnly = $false }
        @{ Case = 'parentheses and a space'; Name = 'app (1)'; UnixOnly = $false }
        @{ Case = 'a backtick'; Name = 'a`b'; UnixOnly = $false }
        @{ Case = 'an asterisk'; Name = 'a*b'; UnixOnly = $true }
        @{ Case = 'a question mark'; Name = 'a?b'; UnixOnly = $true }
    ) {
        if ($UnixOnly -and $script:OnWindows) { Set-ItResult -Skipped -Because 'this host does not allow that folder name'; return }
        $null = New-Project $script:Base $Name -Bytes 123
        $null = New-Project $script:Base 'lookalike' -Bytes 7
        $result = Get-Preview @($script:Base)
        $mine = @($result.Projects | Where-Object { $_.Name -eq $Name })
        $mine.Count | Should -Be 1
        $mine[0].Path | Should -Be (P $script:Base $Name)
        $mine[0].TotalBytes | Should -Be 123
        $mine[0].Artifacts[0].Path | Should -Be (P $script:Base $Name 'node_modules')
    }

    It 'S-15 keeps a folder with brackets apart from the folder without them: each has its own artifacts and size' {
        $null = New-Project $script:Base 'app [x]' -Bytes 100
        $null = New-Project $script:Base 'app x' -Bytes 200
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 2
        (Find-Project $result 'app [x]').TotalBytes | Should -Be 100
        (Find-Project $result 'app x').TotalBytes | Should -Be 200
    }

    It 'S-15 searches a root with brackets in its name and not the lookalike root' {
        $bracket = New-Dir (P $script:Work 'Code [x]')
        $plain = New-Dir (P $script:Work 'Code x')
        $null = New-Project $bracket 'inside-bracket'
        $null = New-Project $plain 'inside-plain'
        $result = Get-Preview @($bracket) -Fresh
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('inside-bracket')
    }
}

# ============================================================================
# The small seams, real (PU-8, PU-10, PU-11, PU-6)
# ============================================================================

Describe 'Get-SwPurgeReparseKind, Test-SwPurgePlainFile and Get-SwPurgeDocumentsFolder' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-10 gives none for a folder and for a file that are no links' {
        $folder = New-Dir (P $script:Work 'plain-folder')
        $file = New-File (P $script:Work 'plain-file.txt') 3
        Get-SwPurgeReparseKind -Path $folder | Should -BeExactly 'none'
        Get-SwPurgeReparseKind -Path $file | Should -BeExactly 'none'
    }

    It 'PU-10 gives one of the three words for a path that is missing, empty or odd, and never throws' -ForEach @(
        @{ Value = '' }
        @{ Value = '   ' }
        @{ Value = 'does-not-exist' }
        @{ Value = '[' }
    ) {
        { $null = Get-SwPurgeReparseKind -Path $Value } | Should -Not -Throw
        (Get-SwPurgeReparseKind -Path $Value) | Should -BeIn @('none', 'junction', 'other')
    }

    It 'PU-10 gives other for a link of a kind that is no junction (a symbolic link)' {
        $target = New-Dir (P $script:Work 'link-target')
        $link = P $script:Work 'a-link'
        try { [void](New-Item -ItemType SymbolicLink -Path $link -Target $target) } catch { Set-ItResult -Skipped -Because 'a symbolic link cannot be made here'; return }
        $script:Links.Add($link)
        Get-SwPurgeReparseKind -Path $link | Should -BeExactly 'other'
    }

    It 'PU-10 [W] gives junction for a junction' {
        Assert-Windows
        $target = New-Dir (P $script:Work 'junction-target')
        $junction = P $script:Work 'a-junction'
        [void](New-Item -ItemType Junction -Path $junction -Target $target)
        $script:Links.Add($junction)
        Get-SwPurgeReparseKind -Path $junction | Should -BeExactly 'junction'
    }

    It 'PU-11 gives true only for an existing file that is no link and not moved out' {
        $file = New-File (P $script:Work 'plain.txt') 3
        Test-SwPurgePlainFile -Path $file | Should -BeTrue
        Test-SwPurgePlainFile -Path (New-Dir (P $script:Work 'a-folder')) | Should -BeFalse
        Test-SwPurgePlainFile -Path (P $script:Work 'missing.txt') | Should -BeFalse
        Test-SwPurgePlainFile -Path '' | Should -BeFalse
    }

    It 'PU-11 gives false for a link to a file' {
        $file = New-File (P $script:Work 'target.txt') 3
        $link = P $script:Work 'link.txt'
        if (-not (New-TestLink $link $file)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        Test-SwPurgePlainFile -Path $link | Should -BeFalse
    }

    It 'PU-11 gives one [bool] and never throws' {
        $values = @(Test-SwPurgePlainFile -Path ('x' + [char]0 + 'y'))
        $values.Count | Should -Be 1
        $values[0] | Should -BeOfType [bool]
    }

    It 'PU-11 [W] gives false for a file with the attribute Offline' {
        Assert-Windows
        $file = New-File (P $script:Work 'offline.txt') 3
        [System.IO.File]::SetAttributes($file, ([System.IO.File]::GetAttributes($file) -bor [System.IO.FileAttributes]::Offline))
        Test-SwPurgePlainFile -Path $file | Should -BeFalse
    }

    It 'PU-6 gives one string for the known folder Documents, and never throws' {
        $values = @(Get-SwPurgeDocumentsFolder)
        $values.Count | Should -BeLessOrEqual 1
        foreach ($value in $values) { $value | Should -BeOfType [string] }
    }
}
