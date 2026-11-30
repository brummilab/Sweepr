# Sweepr - tests for the lists of the purge command: the text list (Show-SwPurgeList: --list without redirection,
# --dry-run, a run without a console) with its projects, artifacts, marks, sums and notes, and the JSON text of
# --list with redirected output (ConvertTo-SwPurgeListJson): keys and their order, types, size texts, arrays of one
# element, escaping of non-ASCII and control characters, defaults for fields a substitute object lacks.
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeMain, SwPurgeRoots, SwPurgeSearch, SwPurgeArtifacts, SwPurgeGit, SwPurgeSelect and
# SwPurgeRemove.
#
# Interface pinned here (bin\purge.ps1):
#   Show-SwPurgeList -Preview            writes the list on the host, gives nothing
#   ConvertTo-SwPurgeListJson -Preview   gives the JSON text (one string): keys complete, size_complete, skipped_unverified,
#                                        unsearched_folders, total_bytes, select_all_bytes, roots (path, exists, searched,
#                                        timed_out), projects (name, path, display_path, marker, recent, recent_reason, size,
#                                        size_bytes, size_complete, artifacts (name, path, relative_path, project_path,
#                                        virtual_env, no_git, size, size_bytes, size_complete, selected_by_default))
#   Fixed words of the list: recent, venv, no git, not measured, at least, <n> artifacts
#
# Seams used with Mock: Get-SwConsoleSize (width), Get-SwPurgeDefaultRoots (which missing folders stay unnamed), the
# commands that ask, clear or delete (spies that count), the writers of the log module. The preview objects are
# substitute objects with the fields of the interface.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host.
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
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'file_ops.ps1', 'ui.ps1', 'common.ps1', 'tui_binaries.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:PurgeScript

    # Sizes chosen so that every size text in the fixtures is different.
    $script:MB = 1048576
    function script:New-ListFixture {
        $app = New-FakeProject (P $script:Base 'app') @((New-ArtSpec 'node_modules' (3 * $script:MB))) -DisplayPath ('~' + $script:Sep + 'app')
        $py = New-FakeProject (P $script:Base 'py') @((New-ArtSpec '.venv' (5 * $script:MB) -VirtualEnv), (New-ArtSpec '__pycache__' 204800)) -DisplayPath ('~' + $script:Sep + 'py')
        $rec = New-FakeProject (P $script:Base 'rec') @((New-ArtSpec 'node_modules' 7000000)) -Recent -DisplayPath ('~' + $script:Sep + 'rec')
        $nog = New-FakeProject (P $script:Base 'nog') @((New-ArtSpec 'build' 102400 -NoGit)) -DisplayPath ('~' + $script:Sep + 'nog')
        New-FakePreview @($app, $py, $rec, $nog)
    }
    function script:Get-ListLines { @($script:HostLines) }
    function script:Get-ListText { (@($script:HostLines) -join "`n") }
    function script:Get-LineWith([string]$Text) { @(Get-ListLines | Where-Object { $_.Contains($Text) }) }
    function script:Remove-Text([string]$Line, [string]$Text) { $Line.Replace($Text, '') }
    function script:Test-Token([string]$Line, [string]$Token) { [regex]::IsMatch($Line, '(?<![\w.])' + [regex]::Escape($Token) + '(?![\w.])') }
    function script:Get-JsonKeys($Object) { @($Object.PSObject.Properties | ForEach-Object { $_.Name }) }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The text list (PU-27)
# ============================================================================

Describe 'Show-SwPurgeList' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        Mock Get-SwPurgeDefaultRoots { @() }
        $script:Preview = New-ListFixture
    }
    AfterEach { Stop-Case }

    It 'PU-27 gives nothing in the pipeline and writes on the host' {
        $out = @(Show-SwPurgeList -Preview $script:Preview)
        $out.Count | Should -Be 0
        $script:HostLines.Count | Should -BeGreaterThan 0
    }

    It 'PU-27 writes one line per project with the display path, the size and the count of artifacts' {
        Show-SwPurgeList -Preview $script:Preview
        $app = @(Get-LineWith ('~' + $script:Sep + 'app'))[0]
        $app | Should -Not -BeNullOrEmpty
        $app.Contains((Format-SwByteSize -Bytes (3 * $script:MB))) | Should -BeTrue
        (Test-Token $app '1 artifacts') | Should -BeTrue
        $py = @(Get-LineWith ('~' + $script:Sep + 'py'))[0]
        (Test-Token $py '2 artifacts') | Should -BeTrue
        $py.Contains((Format-SwByteSize -Bytes ((5 * $script:MB) + 204800))) | Should -BeTrue
    }

    It 'PU-27 writes the projects in the order of the preview' {
        Show-SwPurgeList -Preview $script:Preview
        $lines = @(Get-ListLines)
        $positions = @()
        foreach ($name in 'app', 'py', 'rec', 'nog') {
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i].Contains('~' + $script:Sep + $name)) { $positions += $i; break }
            }
        }
        $positions.Count | Should -Be 4
        $positions | Should -Be @($positions | Sort-Object)
    }

    It 'PU-27 shows all projects and all artifacts, nothing is folded or left out' {
        Show-SwPurgeList -Preview $script:Preview
        $text = Get-ListText
        foreach ($word in 'node_modules', '.venv', '__pycache__', 'build') { $text.Contains($word) | Should -BeTrue -Because $word }
    }

    It 'PU-27 writes below each project one line per artifact with its relative path and size' {
        Show-SwPurgeList -Preview $script:Preview
        $line = @(Get-LineWith '__pycache__')[0]
        $line.Contains((Format-SwByteSize -Bytes 204800)) | Should -BeTrue
    }

    It 'PU-27 F-6 marks a virtual environment with venv, an artifact without git with no git, and a recent project with recent' {
        Show-SwPurgeList -Preview $script:Preview
        @(Get-LineWith '.venv')[0] | Should -Match 'venv'
        @(Get-LineWith 'build')[0].Contains('no git') | Should -BeTrue
        @(Get-LineWith ('~' + $script:Sep + 'rec'))[0].Contains('recent') | Should -BeTrue
    }

    It 'PU-27 does not mark what is not so: the project app is not recent, node_modules has no venv and no no git' {
        Show-SwPurgeList -Preview $script:Preview
        @(Get-LineWith ('~' + $script:Sep + 'app'))[0].Contains('recent') | Should -BeFalse
        $node = @(Get-ListLines | Where-Object { $_.Contains('node_modules') -and $_.Contains((Format-SwByteSize -Bytes (3 * $script:MB))) -and -not $_.Contains('~' + $script:Sep + 'app') })
        foreach ($line in $node) { $line.Contains('no git') | Should -BeFalse }
    }

    It 'PU-27 marks a project whose check was not finished (unverified) as recent' {
        $script:Preview = New-FakePreview @((New-FakeProject (P $script:Base 'unv') @((New-ArtSpec 'node_modules' 10)) -Recent -RecentReason 'unverified' -DisplayPath ('~' + $script:Sep + 'unv')))
        Show-SwPurgeList -Preview $script:Preview
        @(Get-LineWith ('~' + $script:Sep + 'unv'))[0].Contains('recent') | Should -BeTrue
    }

    It 'PU-27 writes the sums of select all (count and size of the artifacts it takes) and of everything' {
        Show-SwPurgeList -Preview $script:Preview
        $selectSize = Format-SwByteSize -Bytes $script:Preview.SelectAllBytes
        $totalSize = Format-SwByteSize -Bytes $script:Preview.TotalBytes
        $selectLine = @(Get-ListLines | Where-Object { $_.Contains($selectSize) -and -not $_.Contains('~' + $script:Sep) })
        $totalLine = @(Get-ListLines | Where-Object { $_.Contains($totalSize) -and -not $_.Contains('~' + $script:Sep) })
        $selectLine.Count | Should -BeGreaterThan 0
        $totalLine.Count | Should -BeGreaterThan 0
        (Test-Token (Remove-Text $selectLine[0] $selectSize) '2') | Should -BeTrue
        (Test-Token (Remove-Text $totalLine[0] $totalSize) '5') | Should -BeTrue
    }

    It 'PU-27 PU-22 writes at least before a size that is not complete, and not measured for a size of 0 that is not complete' {
        $part = New-FakeProject (P $script:Base 'big') @((New-ArtSpec 'node_modules' 4096 -Incomplete), (New-ArtSpec '__pycache__' 0 -Incomplete)) -DisplayPath ('~' + $script:Sep + 'big')
        $script:Preview = New-FakePreview @($part)
        Show-SwPurgeList -Preview $script:Preview
        $node = @(Get-LineWith 'node_modules')[0]
        $node.Contains('at least ' + (Format-SwByteSize -Bytes 4096)) | Should -BeTrue
        @(Get-LineWith '__pycache__')[0].Contains('not measured') | Should -BeTrue
        @(Get-LineWith ('~' + $script:Sep + 'big'))[0].Contains('at least') | Should -BeTrue
        @(Get-ListLines | Where-Object { $_.Contains('at least ' + (Format-SwByteSize -Bytes 4096)) }).Count | Should -BeGreaterThan 1
    }

    It 'PU-27 writes the size of a complete artifact without at least' {
        Show-SwPurgeList -Preview $script:Preview
        (Get-ListText).Contains('at least') | Should -BeFalse
        (Get-ListText).Contains('not measured') | Should -BeFalse
    }

    It 'PU-27 writes one line that no deletable artifact was found, when there is no project' {
        $script:Preview = New-FakePreview
        Show-SwPurgeList -Preview $script:Preview
        (Get-ListText) | Should -Match '(?i)\bno\b|nothing'
    }

    It 'PU-27 names the number of candidates that could not be checked' {
        $script:Preview = New-FakePreview @() -Skipped 17
        Show-SwPurgeList -Preview $script:Preview
        (Get-ListText) | Should -Match '(?<!\d)17(?!\d)'
    }

    It 'PU-27 names the number of folders that were not searched' {
        $script:Preview = New-FakePreview @() -Unsearched 23
        Show-SwPurgeList -Preview $script:Preview
        (Get-ListText) | Should -Match '(?<!\d)23(?!\d)'
    }

    It 'PU-27 says that the whitelist cannot be read, so that nothing is offered' {
        $script:Preview = New-FakePreview @() -WhitelistUnreadable
        Show-SwPurgeList -Preview $script:Preview
        (Get-ListText) | Should -Match '(?i)whitelist'
    }

    It 'PU-27 says nothing about checks that did not happen when all is whole' {
        Show-SwPurgeList -Preview $script:Preview
        (Get-ListText) | Should -Not -Match '(?i)whitelist'
    }

    It 'PU-27 names a search folder that exists but was not searched, and one from purge_paths.txt that does not exist, and not a standard folder that does not exist' {
        $roots = @(
            (New-FakeRoot (P $script:Base 'DefaultRootXyz') $false $false),
            (New-FakeRoot (P $script:Base 'FileRootAbc') $false $false),
            (New-FakeRoot (P $script:Base 'LinkRootQrs') $true $false)
        )
        $default = P $script:Base 'DefaultRootXyz'
        Mock Get-SwPurgeDefaultRoots { @($default) }
        $script:Preview = New-FakePreview @() $roots
        Show-SwPurgeList -Preview $script:Preview
        $text = Get-ListText
        $text.Contains('FileRootAbc') | Should -BeTrue
        $text.Contains('LinkRootQrs') | Should -BeTrue
        $text.Contains('DefaultRootXyz') | Should -BeFalse
    }

    It 'PU-27 does not name a search folder that was searched and found' {
        $script:Preview = New-FakePreview @() @((New-FakeRoot (P $script:Base 'SearchedRootOk') $true $true))
        Show-SwPurgeList -Preview $script:Preview
        (Get-ListText).Contains('SearchedRootOk') | Should -BeFalse
    }

    It 'PU-27 cuts a long display path at its start and keeps its end' {
        Mock Get-SwConsoleSize { @{ Width = 60; Height = 40 } }
        $long = '~' + $script:Sep + ('very-long-folder-name' + $script:Sep) * 5 + 'project-end'
        $script:Preview = New-FakePreview @((New-FakeProject (P $script:Base 'long') @((New-ArtSpec 'node_modules' 10)) -DisplayPath $long))
        Show-SwPurgeList -Preview $script:Preview
        $line = @(Get-LineWith 'project-end')[0]
        $line | Should -Not -BeNullOrEmpty
        $line.Contains('...') | Should -BeTrue
        $line.Contains($long) | Should -BeFalse
    }

    It 'PU-27 PU-43 S-14 writes no control character of a name: display path, relative path and folder name are cleaned' {
        $esc = [string][char]27
        $bad = New-FakeProject (P $script:Base 'bad') @((New-ArtSpec ('node' + $esc + '[31m_modules') 10)) -DisplayPath ('~' + $script:Sep + 'bad' + $esc + '[31mx' + [char]9 + 'y')
        $roots = @((New-FakeRoot ((P $script:Base 'root') + $esc + '[31mb') $false $false))
        $script:Preview = New-FakePreview @($bad) $roots
        Show-SwPurgeList -Preview $script:Preview
        $raw = Get-RawAll
        $raw.IndexOf([char]27) | Should -Be -1
        (Test-ControlChar $raw) | Should -BeFalse
        $raw.Contains('bad') | Should -BeTrue
    }

    It 'PU-27 asks nothing, clears nothing, removes nothing, writes no file and no operations log line' {
        $listing = Get-Listing $script:Work
        Show-SwPurgeList -Preview $script:Preview
        foreach ($name in 'key', 'read-host', 'clear-host', 'clear-input', 'select', 'start-process', 'remove', 'remove-item', 'remove-items', 'clear-contents') {
            (Test-Called $name) | Should -BeFalse -Because $name
        }
        Same-Listing (Get-Listing $script:Work) $listing | Should -BeTrue
        $script:Ops.Count | Should -Be 0
    }

    It 'PU-27 fills fields a substitute object lacks with defaults: not recent, no flags, whole size, searched root' {
        $artifact = [pscustomobject]@{ Path = (P $script:Base 'min' 'node_modules'); Name = 'node_modules'; RelativePath = 'node_modules'; SizeBytes = [long]2048 }
        $project = [pscustomobject]@{ Path = (P $script:Base 'min'); Name = 'min'; DisplayPath = ('~' + $script:Sep + 'min'); Artifacts = @($artifact); TotalBytes = [long]2048 }
        $preview = [pscustomobject]@{
            Projects = @($project); Roots = @([pscustomobject]@{ Path = $script:Base; Exists = $true; TimedOut = $false }); TotalBytes = [long]2048; SelectAllBytes = [long]0
            SkippedUnverified = 0; WhitelistUnreadable = $false; Complete = $true
        }
        { Show-SwPurgeList -Preview $preview } | Should -Not -Throw
        $line = @(Get-LineWith ('~' + $script:Sep + 'min'))[0]
        $line.Contains('recent') | Should -BeFalse
        $line.Contains('at least') | Should -BeFalse
    }
}

# ============================================================================
# The JSON text (PU-28)
# ============================================================================

Describe 'ConvertTo-SwPurgeListJson' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase
        $script:Preview = New-ListFixture
    }
    AfterEach { Stop-Case }

    It 'PU-28 gives one string that holds one JSON object, not an array' {
        $values = @(ConvertTo-SwPurgeListJson -Preview $script:Preview)
        $values.Count | Should -Be 1
        $values[0] | Should -BeOfType [string]
        $values[0].Trim().StartsWith('{') | Should -BeTrue
        $values[0].Trim().EndsWith('}') | Should -BeTrue
        $json = $values[0] | ConvertFrom-Json
        ($json -is [array]) | Should -BeFalse
    }

    It 'PU-28 gives the keys of the object in the fixed order' {
        $json = (ConvertTo-SwPurgeListJson -Preview $script:Preview) | ConvertFrom-Json
        (Get-JsonKeys $json) | Should -Be @('complete', 'size_complete', 'skipped_unverified', 'unsearched_folders', 'total_bytes', 'select_all_bytes', 'roots', 'projects')
    }

    It 'PU-28 gives the keys of a root, a project and an artifact in the fixed order' {
        $json = (ConvertTo-SwPurgeListJson -Preview $script:Preview) | ConvertFrom-Json
        (Get-JsonKeys $json.roots[0]) | Should -Be @('path', 'exists', 'searched', 'timed_out')
        (Get-JsonKeys $json.projects[0]) | Should -Be @('name', 'path', 'display_path', 'marker', 'recent', 'recent_reason', 'size', 'size_bytes', 'size_complete', 'artifacts')
        (Get-JsonKeys $json.projects[0].artifacts[0]) | Should -Be @('name', 'path', 'relative_path', 'project_path', 'virtual_env', 'no_git', 'size', 'size_bytes', 'size_complete', 'selected_by_default')
    }

    It 'PU-28 writes numbers as numbers and flags as true and false, never as text' {
        $text = ConvertTo-SwPurgeListJson -Preview $script:Preview
        $text | Should -Match '"total_bytes":\s*\d+'
        $text | Should -Match '"select_all_bytes":\s*\d+'
        $text | Should -Match '"skipped_unverified":\s*0'
        $text | Should -Match '"unsearched_folders":\s*0'
        $text | Should -Match '"complete":\s*(true|false)'
        $text | Should -Match '"size_bytes":\s*\d+'
        $text | Should -Not -Match '"(total_bytes|select_all_bytes|skipped_unverified|unsearched_folders|size_bytes)":\s*"'
        $text | Should -Not -Match '"(complete|size_complete|recent|virtual_env|no_git|exists|searched|timed_out|selected_by_default)":\s*"'
    }

    It 'PU-28 gives the values of the preview: sums, flags, names, paths and marker' {
        $json = (ConvertTo-SwPurgeListJson -Preview $script:Preview) | ConvertFrom-Json
        $json.complete | Should -BeTrue
        $json.size_complete | Should -BeTrue
        $json.total_bytes | Should -Be $script:Preview.TotalBytes
        $json.select_all_bytes | Should -Be $script:Preview.SelectAllBytes
        @($json.projects).Count | Should -Be 4
        $app = @($json.projects | Where-Object { $_.name -eq 'app' })[0]
        $app.path | Should -Be (P $script:Base 'app')
        $app.display_path | Should -Be ('~' + $script:Sep + 'app')
        $app.marker | Should -Be 'package.json'
        $app.recent | Should -BeFalse
        $app.recent_reason | Should -BeNullOrEmpty
        $app.size_bytes | Should -Be (3 * $script:MB)
        $artifact = $app.artifacts[0]
        $artifact.name | Should -Be 'node_modules'
        $artifact.path | Should -Be (P $script:Base 'app' 'node_modules')
        $artifact.relative_path | Should -Be 'node_modules'
        $artifact.project_path | Should -Be (P $script:Base 'app')
        $artifact.virtual_env | Should -BeFalse
        $artifact.no_git | Should -BeFalse
        $artifact.selected_by_default | Should -BeTrue
    }

    It 'PU-28 writes the flags of a virtual environment, an artifact without git and a recent project' {
        $json = (ConvertTo-SwPurgeListJson -Preview $script:Preview) | ConvertFrom-Json
        $venv = @(@($json.projects | ForEach-Object { $_.artifacts }) | Where-Object { $_.name -eq '.venv' })[0]
        $venv.virtual_env | Should -BeTrue
        $venv.selected_by_default | Should -BeFalse
        $build = @(@($json.projects | ForEach-Object { $_.artifacts }) | Where-Object { $_.name -eq 'build' })[0]
        $build.no_git | Should -BeTrue
        $build.selected_by_default | Should -BeFalse
        $rec = @($json.projects | Where-Object { $_.name -eq 'rec' })[0]
        $rec.recent | Should -BeTrue
        $rec.recent_reason | Should -BeExactly 'changed'
        $rec.artifacts[0].selected_by_default | Should -BeFalse
    }

    It 'PU-28 writes recent_reason as null when the project is not recent, and unverified when it is' {
        $unverified = New-FakeProject (P $script:Base 'unv') @((New-ArtSpec 'node_modules' 10)) -Recent -RecentReason 'unverified'
        $preview = New-FakePreview @($unverified, (New-FakeProject (P $script:Base 'ok') @((New-ArtSpec 'node_modules' 10))))
        $text = ConvertTo-SwPurgeListJson -Preview $preview
        $text | Should -Match '"recent_reason":\s*null'
        $json = $text | ConvertFrom-Json
        @($json.projects | Where-Object { $_.name -eq 'unv' })[0].recent_reason | Should -BeExactly 'unverified'
    }

    It 'PU-28 PU-22 gives size as a size text, at least with a size for a part, not measured for nothing, and size_bytes null for nothing' {
        $part = New-FakeProject (P $script:Base 'big') @((New-ArtSpec 'node_modules' 4096 -Incomplete), (New-ArtSpec '__pycache__' 0 -Incomplete), (New-ArtSpec 'build' 512)) -DisplayPath 'big'
        $preview = New-FakePreview @($part)
        $json = (ConvertTo-SwPurgeListJson -Preview $preview) | ConvertFrom-Json
        $artifacts = @($json.projects[0].artifacts)
        $node = @($artifacts | Where-Object { $_.name -eq 'node_modules' })[0]
        $node.size | Should -BeExactly ('at least ' + (Format-SwByteSize -Bytes 4096))
        $node.size_bytes | Should -Be 4096
        $node.size_complete | Should -BeFalse
        $cache = @($artifacts | Where-Object { $_.name -eq '__pycache__' })[0]
        $cache.size | Should -BeExactly 'not measured'
        $cache.size_bytes | Should -BeNullOrEmpty
        $cache.size_complete | Should -BeFalse
        $build = @($artifacts | Where-Object { $_.name -eq 'build' })[0]
        $build.size | Should -BeExactly (Format-SwByteSize -Bytes 512)
        $build.size_complete | Should -BeTrue
        $json.projects[0].size_complete | Should -BeFalse
        $json.projects[0].size | Should -Match '^at least '
        $json.size_complete | Should -BeFalse
        $json.complete | Should -BeFalse
    }

    It 'PU-28 writes size_bytes as null (the word null, not 0) when nothing was counted' {
        $part = New-FakeProject (P $script:Base 'big') @((New-ArtSpec '__pycache__' 0 -Incomplete))
        $text = ConvertTo-SwPurgeListJson -Preview (New-FakePreview @($part))
        $text | Should -Match '"size_bytes":\s*null'
    }

    It 'PU-28 keeps one project and one artifact and one root in arrays, and an empty list as []' {
        $single = New-FakePreview @((New-FakeProject (P $script:Base 'one') @((New-ArtSpec 'node_modules' 10))))
        $text = ConvertTo-SwPurgeListJson -Preview $single
        $text | Should -Match '"projects":\s*\['
        $text | Should -Match '"artifacts":\s*\['
        $text | Should -Match '"roots":\s*\['
        $json = $text | ConvertFrom-Json
        ($json.projects -is [array]) | Should -BeTrue
        ($json.projects[0].artifacts -is [array]) | Should -BeTrue
        ($json.roots -is [array]) | Should -BeTrue
        $empty = ConvertTo-SwPurgeListJson -Preview (New-FakePreview)
        $empty | Should -Match '"projects":\s*\[\s*\]'
        $empty | Should -Match '"roots":\s*\['
    }

    It 'PU-28 writes every character outside ASCII as an escape, so that the text is ASCII only, and the name reads back right' {
        $name = S @(0xDC, 0x62, 0x75, 0x6E, 0x67)
        $preview = New-FakePreview @((New-FakeProject (P $script:Base $name) @((New-ArtSpec 'node_modules' 10))))
        $text = ConvertTo-SwPurgeListJson -Preview $preview
        @($text.ToCharArray() | Where-Object { [int]$_ -gt 127 }).Count | Should -Be 0
        $text | Should -Match '(?i)\\u00dcbung'
        $json = $text | ConvertFrom-Json
        $json.projects[0].name | Should -BeExactly $name
    }

    It 'PU-28 writes every non-BMP and CJK character as an escape and reads it back right' {
        $name = 'proj-' + (S @(0x6D4B, 0x8BD5)) + '-' + (S @(0x1F600))
        $preview = New-FakePreview @((New-FakeProject (P $script:Base $name) @((New-ArtSpec 'node_modules' 10))))
        $text = ConvertTo-SwPurgeListJson -Preview $preview
        @($text.ToCharArray() | Where-Object { [int]$_ -gt 127 }).Count | Should -Be 0
        ($text | ConvertFrom-Json).projects[0].name | Should -BeExactly $name
    }

    It 'PU-28 S-14 writes a control character of a name as an escape, never raw, and the name reads back unchanged' {
        $name = 'a' + [char]27 + '[31mb' + [char]9 + 'c'
        $preview = New-FakePreview @((New-FakeProject (P $script:Base 'x') @((New-ArtSpec 'node_modules' 10))))
        $preview.Projects[0].Name = $name
        $text = ConvertTo-SwPurgeListJson -Preview $preview
        (Test-ControlChar $text) | Should -BeFalse
        ($text | ConvertFrom-Json).projects[0].name | Should -BeExactly $name
    }

    It 'PU-28 escapes the backslashes of a Windows path, so that it reads back right' {
        $project = New-FakeProject 'C:\Users\Example\code\app' @((New-ArtSpec 'node_modules' 10))
        $text = ConvertTo-SwPurgeListJson -Preview (New-FakePreview @($project) @((New-FakeRoot 'C:\Users\Example\code')))
        $json = $text | ConvertFrom-Json
        $json.projects[0].path | Should -BeExactly 'C:\Users\Example\code\app'
        $json.roots[0].path | Should -BeExactly 'C:\Users\Example\code'
    }

    It 'PU-28 does not cut a nested level: the artifacts of the projects are there with all keys' {
        $json = (ConvertTo-SwPurgeListJson -Preview $script:Preview) | ConvertFrom-Json
        @($json.projects | ForEach-Object { @($_.artifacts).Count } | Measure-Object -Sum).Sum | Should -Be 5
        $json.projects[1].artifacts[0].relative_path | Should -Not -BeNullOrEmpty
    }

    It 'PU-28 writes the roots with their flags, also for a root that was not searched or timed out' {
        $roots = @((New-FakeRoot (P $script:Base 'a') $true $true $false), (New-FakeRoot (P $script:Base 'b') $true $false $false), (New-FakeRoot (P $script:Base 'c') $false $false $false), (New-FakeRoot (P $script:Base 'd') $true $true $true))
        $json = (ConvertTo-SwPurgeListJson -Preview (New-FakePreview @() $roots)) | ConvertFrom-Json
        @($json.roots).Count | Should -Be 4
        @($json.roots | ForEach-Object { $_.exists }) | Should -Be @($true, $true, $false, $true)
        @($json.roots | ForEach-Object { $_.searched }) | Should -Be @($true, $false, $false, $true)
        @($json.roots | ForEach-Object { $_.timed_out }) | Should -Be @($false, $false, $false, $true)
        $json.complete | Should -BeFalse
    }

    It 'PU-28 writes the counts of the checks that could not be done' {
        $json = (ConvertTo-SwPurgeListJson -Preview (New-FakePreview @() -Skipped 5 -Unsearched 2)) | ConvertFrom-Json
        $json.skipped_unverified | Should -Be 5
        $json.unsearched_folders | Should -Be 2
        $json.complete | Should -BeFalse
    }

    It 'PU-28 fills fields a substitute object lacks with defaults: not recent, no flags, whole size, a searched root, no unsearched folder' {
        $artifact = [pscustomobject]@{ Path = (P $script:Base 'min' 'node_modules'); Name = 'node_modules'; RelativePath = 'node_modules'; ProjectPath = (P $script:Base 'min'); SizeBytes = [long]2048 }
        $project = [pscustomobject]@{ Path = (P $script:Base 'min'); Name = 'min'; DisplayPath = 'min'; Artifacts = @($artifact); TotalBytes = [long]2048 }
        $preview = [pscustomobject]@{
            Projects = @($project); Roots = @([pscustomobject]@{ Path = $script:Base; Exists = $true; TimedOut = $false }); TotalBytes = [long]2048; SelectAllBytes = [long]0
            SkippedUnverified = 0; WhitelistUnreadable = $false; Complete = $true
        }
        $json = (ConvertTo-SwPurgeListJson -Preview $preview) | ConvertFrom-Json
        $json.projects[0].recent | Should -BeFalse
        $json.projects[0].size_complete | Should -BeTrue
        $json.projects[0].artifacts[0].virtual_env | Should -BeFalse
        $json.projects[0].artifacts[0].no_git | Should -BeFalse
        $json.projects[0].artifacts[0].selected_by_default | Should -BeFalse
        $json.roots[0].searched | Should -BeTrue
        $json.unsearched_folders | Should -Be 0
    }

    It 'PU-28 writes nothing on the host, asks nothing and removes nothing' {
        $null = ConvertTo-SwPurgeListJson -Preview $script:Preview
        $script:HostLines.Count | Should -Be 0
        foreach ($name in 'key', 'read-host', 'clear-host', 'select', 'remove', 'remove-item') { (Test-Called $name) | Should -BeFalse -Because $name }
    }
}
