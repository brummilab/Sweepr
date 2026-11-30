# Sweepr - tests for the search folders of the purge command: the standard folders (Get-SwPurgeDefaultRoots,
# $script:DefaultSearchPaths), purge_paths.txt (Get-SwPurgeSearchRoots), the roots a preview forms and checks
# (links, drive types, protected folders), the editor way --paths (Edit-SwPurgePaths) and the display path
# (Get-SwPurgeDisplayPath).
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeMain, SwPurgeSearch, SwPurgeArtifacts, SwPurgeGit, SwPurgeList, SwPurgeSelect and
# SwPurgeRemove.
#
# Interface pinned here:
#   Get-SwPurgeDefaultRoots                    string[] of complete paths, one by one, no check for existence
#   Get-SwPurgeSearchRoots                     string[]: the entries of <ConfigPath>\purge_paths.txt, else the standard folders
#   Edit-SwPurgePaths                          creates the file when it is missing, starts the editor, throws on failure
#   Get-SwPurgeDisplayPath -Path               the path with the profile folder written as ~
#   Get-SwPurgePreview -SearchPaths            Roots: Path, Exists, Searched, TimedOut; Complete
#   $script:DefaultSearchPaths                 optional seam that replaces the standard list
#
# Seams used with Mock: Get-SwPurgeDriveType (Fixed for the test drive), Get-SwPurgeDocumentsFolder, Get-SwBaseProfileRoot,
# Read-SwListBytes, ConvertFrom-SwListBytes, Start-Process (no editor is ever started), Test-SwReparsePoint,
# Get-SwTreeItems (counting), the writers of the log module. Nothing is read from or written to a real profile.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host. Entries of purge_paths.txt on a host
#     other than Windows are complete when they start with a slash; the three folders on drive D: belong to
#     Windows only. Entries that need %VAR% expansion into a drive path, ~ with a backslash, or drive letters are
#     marked [W].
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
    . $script:PurgeScript

    # The folder of purge_paths.txt for a case, and the file with the given lines (UTF-8 with BOM unless stated).
    function script:Get-PathsFile { P $script:Config.ConfigPath 'purge_paths.txt' }
    function script:Write-PathsFile([string[]]$Lines, [string]$Encoding = 'utf8bom') {
        $file = Get-PathsFile
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file))
        $text = (@($Lines) -join "`r`n") + "`r`n"
        switch ($Encoding) {
            'utf8bom' { $bytes = [byte[]]((New-Object System.Text.UTF8Encoding($true)).GetPreamble() + $script:Utf8.GetBytes($text)) }
            'utf8' { $bytes = $script:Utf8.GetBytes($text) }
            'utf16le' { $bytes = [byte[]]([System.Text.Encoding]::Unicode.GetPreamble() + [System.Text.Encoding]::Unicode.GetBytes($text)) }
            'utf16be' { $bytes = [byte[]]([System.Text.Encoding]::BigEndianUnicode.GetPreamble() + [System.Text.Encoding]::BigEndianUnicode.GetBytes($text)) }
        }
        [System.IO.File]::WriteAllBytes($file, $bytes)
        $file
    }
    function script:Use-EditorSpy {
        $script:Started = [System.Collections.Generic.List[object]]::new()
        Mock Start-Process {
            $script:Started.Add([pscustomobject]@{ FilePath = $FilePath; ArgumentList = @($ArgumentList); Wait = [bool]$Wait })
        }
    }
    function script:Get-WarnText { (@(Get-LogLines 'WARN') -join "`n") }
    # The standard list without the folders on drive D: (the host has none of them unless it is Windows).
    function script:Get-ExpectedProfileRoots([string]$ProfileRoot) {
        @(
            (P $ProfileRoot 'Documents' 'GitHub'), (P $ProfileRoot 'source' 'repos'), (P $ProfileRoot 'Projects'), (P $ProfileRoot 'Code'),
            (P $ProfileRoot 'Development'), (P $ProfileRoot 'workspace'), (P $ProfileRoot 'github'), (P $ProfileRoot 'repos'), (P $ProfileRoot 'src')
        )
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Standard folders (PU-6)
# ============================================================================

Describe 'Get-SwPurgeDefaultRoots' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-6 gives the nine folders below the profile in the fixed order, and the three on drive D: only on Windows' {
        $roots = @(Get-SwPurgeDefaultRoots)
        $expected = @(Get-ExpectedProfileRoots $script:Profile)
        if ($script:OnWindows) { $expected += @('D:\Projects', 'D:\Code', 'D:\Development') }
        $roots | Should -Be $expected
    }

    It 'PU-6 gives them one by one in the pipeline, as strings' {
        $count = (Get-SwPurgeDefaultRoots | Measure-Object).Count
        $expectedCount = 9
        if ($script:OnWindows) { $expectedCount = 12 }
        $count | Should -Be $expectedCount
        foreach ($root in @(Get-SwPurgeDefaultRoots)) { $root | Should -BeOfType [string] }
    }

    It 'PU-6 does not offer Documents as a whole, and checks nothing for existence (no folder is made)' {
        $roots = @(Get-SwPurgeDefaultRoots)
        $roots | Should -Not -Contain (P $script:Profile 'Documents')
        [System.IO.Directory]::Exists((P $script:Profile 'Documents')) | Should -BeFalse
        [System.IO.Directory]::Exists((P $script:Profile 'source')) | Should -BeFalse
    }

    It 'PU-6 drops a closing separator of the profile folder' {
        Set-Env 'USERPROFILE' ($script:Profile + $script:Sep)
        $roots = @(Get-SwPurgeDefaultRoots)
        $roots[0] | Should -Be (P $script:Profile 'Documents' 'GitHub')
        foreach ($root in $roots) { $root.Contains($script:Sep + $script:Sep) | Should -BeFalse -Because $root }
    }

    It 'PU-6 builds the list at every call from the environment' {
        $first = @(Get-SwPurgeDefaultRoots)
        $other = New-Dir (P $script:Work 'other-profile')
        Set-Env 'USERPROFILE' $other
        $second = @(Get-SwPurgeDefaultRoots)
        $first[0] | Should -Be (P $script:Profile 'Documents' 'GitHub')
        $second[0] | Should -Be (P $other 'Documents' 'GitHub')
    }

    It 'PU-6 adds the GitHub folder of the known folder Documents right after Documents\GitHub when it lies elsewhere' {
        $moved = P $script:Profile 'OneDrive' 'Documents'
        Mock Get-SwPurgeDocumentsFolder { $moved }
        $roots = @(Get-SwPurgeDefaultRoots)
        $roots[0] | Should -Be (P $script:Profile 'Documents' 'GitHub')
        $roots[1] | Should -Be (P $moved 'GitHub')
        $roots[2] | Should -Be (P $script:Profile 'source' 'repos')
        $expectedCount = 10
        if ($script:OnWindows) { $expectedCount = 13 }
        $roots.Count | Should -Be $expectedCount
    }

    It 'PU-6 adds nothing when the known folder is the same as Documents below the profile (<Case>)' -ForEach @(
        @{ Case = 'same spelling'; Suffix = '' }
        @{ Case = 'with a closing separator'; Suffix = '/' }
        @{ Case = 'in other letter case'; Suffix = 'case' }
    ) {
        $documents = P $script:Profile 'Documents'
        if ($Suffix -eq 'case') { $documents = P $script:Profile 'DOCUMENTS' } elseif ($Suffix -eq '/') { $documents = $documents + $script:Sep }
        Mock Get-SwPurgeDocumentsFolder { $documents }
        $roots = @(Get-SwPurgeDefaultRoots)
        $expectedCount = 9
        if ($script:OnWindows) { $expectedCount = 12 }
        $roots.Count | Should -Be $expectedCount
    }

    It 'PU-6 adds nothing when the known folder is empty or not a complete path' -ForEach @(
        @{ Value = '' }
        @{ Value = 'Documents' }
        @{ Value = '   ' }
    ) {
        Mock Get-SwPurgeDocumentsFolder { $Value }
        $roots = @(Get-SwPurgeDefaultRoots)
        $expectedCount = 9
        if ($script:OnWindows) { $expectedCount = 12 }
        $roots.Count | Should -Be $expectedCount
    }

    It 'PU-6 takes the profile from Get-SwBaseProfileRoot when USERPROFILE is empty' {
        Set-Env 'USERPROFILE' $null
        $fake = New-Dir (P $script:Work 'fallback-profile')
        Mock Get-SwBaseProfileRoot { $fake }
        $roots = @(Get-SwPurgeDefaultRoots)
        $roots | Should -Contain (P $fake 'Documents' 'GitHub')
        $roots | Should -Contain (P $fake 'src')
    }

    It 'PU-6 gives no folder below the profile when the profile folder is empty, and never a relative path' -ForEach @(
        @{ Value = '' }
        @{ Value = 'relative-profile' }
        @{ Value = '   ' }
    ) {
        Mock Get-SwBaseProfileRoot { $Value }
        $roots = @(Get-SwPurgeDefaultRoots)
        $expectedCount = 0
        if ($script:OnWindows) { $expectedCount = 3 }
        $roots.Count | Should -Be $expectedCount
        foreach ($root in $roots) { [System.IO.Path]::IsPathRooted($root) | Should -BeTrue -Because $root }
    }

    It 'PU-6 [W] gives twelve folders with the three on drive D: in order for a profile on drive C:' {
        Assert-Windows
        Mock Get-SwBaseProfileRoot { 'C:\Users\Example' }
        $roots = @(Get-SwPurgeDefaultRoots)
        $roots | Should -Be @(
            'C:\Users\Example\Documents\GitHub', 'C:\Users\Example\source\repos', 'C:\Users\Example\Projects', 'C:\Users\Example\Code',
            'C:\Users\Example\Development', 'C:\Users\Example\workspace', 'C:\Users\Example\github', 'C:\Users\Example\repos',
            'C:\Users\Example\src', 'D:\Projects', 'D:\Code', 'D:\Development')
    }

    It 'PU-6 [W] gives only the three folders on drive D: when the profile folder is empty' {
        Assert-Windows
        Mock Get-SwBaseProfileRoot { '' }
        @(Get-SwPurgeDefaultRoots) | Should -Be @('D:\Projects', 'D:\Code', 'D:\Development')
    }

    It 'PU-6 replaces the list by $script:DefaultSearchPaths when it is set' {
        $folder = New-Dir (P $script:Work 'seam')
        $script:DefaultSearchPaths = @($folder)
        @(Get-SwPurgeDefaultRoots) | Should -Be @($folder)
    }

    It 'PU-6 does not fail under strict mode when $script:DefaultSearchPaths does not exist, and ignores $null' {
        Remove-Variable -Name DefaultSearchPaths -Scope Script -ErrorAction SilentlyContinue
        { $null = Get-SwPurgeDefaultRoots } | Should -Not -Throw
        $script:DefaultSearchPaths = $null
        @(Get-SwPurgeDefaultRoots).Count | Should -BeGreaterThan 0
    }

    It 'PU-6 a project directly below Documents\Alt is not found with the standard folders, one below Code is' {
        $null = New-Project (P $script:Profile 'Documents') 'Alt'
        $null = New-Project (P $script:Profile 'Code') 'app'
        Set-AgeAll $script:Profile 30
        $result = Get-SwPurgePreview
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('app')
    }

    It 'PU-6 a preview without -SearchPaths lists the standard folders as roots, missing ones with Exists false' {
        $null = New-Project (P $script:Profile 'Code') 'app'
        Set-AgeAll $script:Profile 30
        $result = Get-SwPurgePreview
        $paths = @($result.Roots | ForEach-Object { $_.Path })
        $paths | Should -Contain (P $script:Profile 'Documents' 'GitHub')
        $code = @($result.Roots | Where-Object { (Fold $_.Path) -eq (Fold (P $script:Profile 'Code')) })[0]
        $code.Exists | Should -BeTrue
        $code.Searched | Should -BeTrue
        $github = @($result.Roots | Where-Object { (Fold $_.Path) -eq (Fold (P $script:Profile 'Documents' 'GitHub')) })[0]
        $github.Exists | Should -BeFalse
        $github.Searched | Should -BeFalse
    }
}

# ============================================================================
# purge_paths.txt (PU-7)
# ============================================================================

Describe 'Get-SwPurgeSearchRoots' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:A = P $script:Work 'search' 'a'
        $script:B = P $script:Work 'search' 'b'
    }
    AfterEach { Stop-Case }

    It 'PU-7 gives the standard list when the file is missing, without a warning' {
        $roots = @(Get-SwPurgeSearchRoots)
        $roots | Should -Be @(Get-SwPurgeDefaultRoots)
        (Get-WarnText) | Should -BeExactly ''
    }

    It 'PU-7 gives the entries of the file only, in order, with comments and empty lines skipped, also when none of them exists' {
        $null = Write-PathsFile @('# my folders', '', $script:A, '   ', ('# ' + $script:B), $script:B)
        $roots = @(Get-SwPurgeSearchRoots)
        $roots | Should -Be @($script:A, $script:B)
        [System.IO.Directory]::Exists($script:A) | Should -BeFalse
    }

    It 'PU-7 removes enclosing quotes and surrounding spaces of an entry' {
        $null = Write-PathsFile @(('"' + $script:A + '"'), ('   ' + $script:B + '   '))
        @(Get-SwPurgeSearchRoots) | Should -Be @($script:A, $script:B)
    }

    It 'PU-7 gives them one by one in the pipeline' {
        $null = Write-PathsFile @($script:A, $script:B)
        (Get-SwPurgeSearchRoots | Measure-Object).Count | Should -Be 2
    }

    It 'PU-7 reads <Encoding> with a non-ASCII name right' -ForEach @(
        @{ Encoding = 'utf8bom' }
        @{ Encoding = 'utf8' }
        @{ Encoding = 'utf16le' }
        @{ Encoding = 'utf16be' }
    ) {
        $name = P $script:Work 'search' ('Projekte-' + (S @(0xDC, 0x62, 0x65, 0x72, 0x73, 0x69, 0x63, 0x68, 0x74)))
        $null = Write-PathsFile @($name) $Encoding
        @(Get-SwPurgeSearchRoots) | Should -Be @($name)
    }

    It 'PU-7 uses the standard list when the file holds only comments, only blank lines, or nothing' -ForEach @(
        @{ Case = 'comments'; Lines = @('# one', '# two') }
        @{ Case = 'blank lines'; Lines = @('', '   ', '') }
        @{ Case = 'nothing'; Lines = @() }
    ) {
        $null = Write-PathsFile $Lines
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
    }

    It 'PU-7 uses the standard list when the file holds no valid entry (relative, drive-relative, empty quotes)' {
        $null = Write-PathsFile @('Projects', 'Projects/src', '.', '..', '""', 'C:Projects')
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
    }

    It 'PU-7 skips a relative entry and keeps the valid ones, and does not resolve the relative one against the working folder' {
        $cwd = New-Dir (P $script:Work 'cwd')
        $null = New-Dir (P $cwd 'Projects')
        [System.Environment]::CurrentDirectory = $cwd
        Set-Location -LiteralPath $cwd
        $null = Write-PathsFile @('Projects', $script:A)
        @(Get-SwPurgeSearchRoots) | Should -Be @($script:A)
    }

    It 'PU-7 skips an entry that keeps a percent sign (an undefined variable stays literal), also behind a drive letter' {
        $null = Write-PathsFile @('%PURGE_TEST_NEVER_DEFINED%\Foo', 'C:\%PURGE_TEST_NEVER_DEFINED%\Foo', '/%PURGE_TEST_NEVER_DEFINED%/Foo', $script:A)
        @(Get-SwPurgeSearchRoots) | Should -Be @($script:A)
    }

    It 'PU-7 skips a UNC entry' {
        $null = Write-PathsFile @('\\server\share\code', $script:A)
        @(Get-SwPurgeSearchRoots) | Should -Be @($script:A)
    }

    It 'PU-7 uses the standard list and a warning that names the file and the reason when reading fails' {
        $null = Write-PathsFile @($script:A)
        Mock Read-SwListBytes { throw ('boom' + [char]27 + '[31m') }
        $roots = @(Get-SwPurgeSearchRoots)
        $roots | Should -Be @(Get-SwPurgeDefaultRoots)
        $warning = Get-WarnText
        $warning | Should -Match 'purge_paths\.txt'
        $warning | Should -Match 'boom'
        $warning.IndexOf([char]27) | Should -Be -1
    }

    It 'PU-7 uses the standard list and a warning when decoding fails' {
        $null = Write-PathsFile @($script:A)
        Mock ConvertFrom-SwListBytes { throw 'decode failure' }
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
        (Get-WarnText) | Should -Match 'decode failure'
    }

    It 'PU-7 uses the standard list and a warning when the text holds a NUL character' {
        $file = Get-PathsFile
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file))
        [System.IO.File]::WriteAllBytes($file, [byte[]]@(0x2F, 0x61, 0x00, 0x62, 0x0D, 0x0A))
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
        (Get-WarnText) | Should -Match 'purge_paths\.txt'
    }

    It 'PU-7 uses the standard list and a warning when purge_paths.txt is a folder' {
        $null = New-Dir (Get-PathsFile)
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
        (Get-WarnText) | Should -Match 'purge_paths\.txt'
    }

    It 'PU-7 uses the standard list and a warning when ConfigPath is <Case>' -ForEach @(
        @{ Case = 'empty'; Value = '' }
        @{ Case = 'blank'; Value = '   ' }
        @{ Case = 'not a complete path'; Value = 'relative/config' }
    ) {
        $script:Config = @{ ConfigPath = $Value; CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
        (Get-WarnText).Length | Should -BeGreaterThan 0
    }

    It 'PU-7 reads the file under a folder name with brackets, and never the lookalike without them' {
        $script:Config = @{ ConfigPath = (P $script:Work 'Apps [x]' 'config'); CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        $lookalike = New-Text (P $script:Work 'Apps x' 'config' 'purge_paths.txt') $script:B
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
        $null = New-Text (P $script:Work 'Apps [x]' 'config' 'purge_paths.txt') $script:A
        @(Get-SwPurgeSearchRoots) | Should -Be @($script:A)
        (Get-FileText $lookalike).Trim() | Should -BeExactly $script:B
    }

    It 'PU-7 reads a file that another process holds open for writing' {
        $file = Write-PathsFile @($script:A)
        $holder = [System.IO.FileStream]::new($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        try { @(Get-SwPurgeSearchRoots) | Should -Be @($script:A) }
        finally { $holder.Dispose() }
    }

    It 'PU-7 never changes the file and creates nothing' {
        $file = Write-PathsFile @($script:A, $script:B)
        $before = [System.IO.File]::ReadAllBytes($file)
        $time = [System.IO.File]::GetLastWriteTimeUtc($file)
        $listing = Get-Listing $script:Work
        $null = Get-SwPurgeSearchRoots
        [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($file)) | Should -BeExactly ([System.Convert]::ToBase64String($before))
        [System.IO.File]::GetLastWriteTimeUtc($file) | Should -Be $time
        Same-Listing (Get-Listing $script:Work) $listing | Should -BeTrue
    }

    It 'PU-7 [W] normalizes / and ~ and drive paths in the entries' {
        Assert-Windows
        $null = Write-PathsFile @('# x', '"C:\Code\Mine"', 'D:/Work', '~/Code')
        $roots = @(Get-SwPurgeSearchRoots)
        $roots | Should -Be @('C:\Code\Mine', 'D:\Work', (Join-Path $script:Profile 'Code'))
    }

    It 'PU-7 [W] expands a defined %VAR% and skips an undefined one' {
        Assert-Windows
        Set-Env 'PURGE_TEST_ROOT' (P $script:Work 'expanded')
        try {
            $null = Write-PathsFile @('%PURGE_TEST_ROOT%\Foo', '%PURGE_TEST_NEVER_DEFINED%\Foo')
            @(Get-SwPurgeSearchRoots) | Should -Be @((P $script:Work 'expanded' 'Foo'))
        }
        finally { Set-Env 'PURGE_TEST_ROOT' $null }
    }
}

# ============================================================================
# Roots of a preview (PU-8)
# ============================================================================

Describe 'the roots of a preview' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        $script:TreeWalks = 0
    }
    AfterEach { Stop-Case }

    It 'PU-8 forms one root from spellings of the same folder (closing separator, dot segments)' {
        $null = New-Project $script:Base 'app'
        $roots = @($script:Base, ($script:Base + $script:Sep), (P $script:Base 'app' '..'))
        $result = Get-Preview $roots
        @($result.Roots).Count | Should -Be 1
        @($result.Projects).Count | Should -Be 1
    }

    It 'PU-8 keeps the order of the roots' {
        $second = New-Dir (P $script:Work 'second')
        $result = Get-Preview @($second, $script:Base)
        @($result.Roots | ForEach-Object { $_.Path }) | Should -Be @((P $script:Work 'second'), $script:Base)
    }

    It 'PU-8 reports a folder that does not exist as Exists false, Searched false, without an error and without making Complete false' {
        $missing = P $script:Work 'does-not-exist'
        $null = New-Project $script:Base 'app'
        $result = Get-Preview @($missing, $script:Base)
        @($result.Roots).Count | Should -Be 2
        $result.Roots[0].Path | Should -Be $missing
        $result.Roots[0].Exists | Should -BeFalse
        $result.Roots[0].Searched | Should -BeFalse
        $result.Roots[0].TimedOut | Should -BeFalse
        $result.Roots[1].Exists | Should -BeTrue
        $result.Roots[1].Searched | Should -BeTrue
        $result.Roots[1].TimedOut | Should -BeFalse
        $result.Complete | Should -BeTrue
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-8 counts a file as no folder (Exists false)' {
        $file = New-File (P $script:Work 'a-file') 3
        $result = Get-Preview @($file)
        $result.Roots[0].Exists | Should -BeFalse
        $result.Roots[0].Searched | Should -BeFalse
    }

    It 'PU-8 counts a path that is not complete as not present, also when the folder exists relative to the working folder' {
        $cwd = New-Dir (P $script:Work 'cwd')
        $null = New-Project $cwd 'relative-code'
        [System.Environment]::CurrentDirectory = $cwd
        Set-Location -LiteralPath $cwd
        $result = Get-Preview @('relative-code') -Fresh
        @($result.Roots).Count | Should -Be 1
        $result.Roots[0].Exists | Should -BeFalse
        $result.Roots[0].Searched | Should -BeFalse
        @($result.Projects).Count | Should -Be 0
        $result.Complete | Should -BeTrue
    }

    It 'PU-8 with -SearchPaths @() has no roots and no projects, Complete is true, and the standard folders are not searched' {
        $null = New-Project (P $script:Profile 'Code') 'app'
        Set-AgeAll $script:Profile 30
        $result = Get-SwPurgePreview -SearchPaths @()
        @($result.Roots).Count | Should -Be 0
        @($result.Projects).Count | Should -Be 0
        $result.Complete | Should -BeTrue
    }

    It 'PU-8 with -SearchPaths $null has no roots either' {
        $null = New-Project (P $script:Profile 'Code') 'app'
        Set-AgeAll $script:Profile 30
        $result = Get-SwPurgePreview -SearchPaths $null
        @($result.Roots).Count | Should -Be 0
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-8 S-18 searches a root on a fixed drive (<Type>) and not one on another drive type' -ForEach @(
        @{ Type = 'Fixed'; Searched = $true }
        @{ Type = 'Network'; Searched = $false }
        @{ Type = 'Removable'; Searched = $false }
        @{ Type = 'CDRom'; Searched = $false }
        @{ Type = 'Ram'; Searched = $false }
        @{ Type = 'NoRootDirectory'; Searched = $false }
        @{ Type = 'Unknown'; Searched = $false }
    ) {
        $null = New-Project $script:Base 'app'
        $script:DriveType = $Type
        Mock Get-SwPurgeDriveType { $script:DriveType }
        Mock Get-SwTreeItems { $script:TreeWalks++; @() }
        $result = Get-Preview @($script:Base)
        $result.Roots[0].Exists | Should -BeTrue
        $result.Roots[0].Searched | Should -Be $Searched
        $result.Roots[0].TimedOut | Should -BeFalse
        if ($Searched) {
            @($result.Projects).Count | Should -Be 1
        }
        else {
            @($result.Projects).Count | Should -Be 0
            $result.Complete | Should -BeFalse
            $script:TreeWalks | Should -Be 0
        }
    }

    It 'PU-8 S-7 does not search a root that is a link, reports Exists true and Complete false, and finds nothing behind it' {
        $target = New-Dir (P $script:Work 'target')
        $null = New-Project $target 'app'
        $link = P $script:Work 'link-root'
        if (-not (New-TestLink $link $target)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        $result = Get-Preview @($link)
        $result.Roots[0].Exists | Should -BeTrue
        $result.Roots[0].Searched | Should -BeFalse
        $result.Roots[0].TimedOut | Should -BeFalse
        $result.Complete | Should -BeFalse
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-8 S-7 does not search a root below a link, and Complete is false' {
        $target = New-Dir (P $script:Work 'target-parent')
        $null = New-Project (P $target 'sub') 'app'
        $link = P $script:Work 'link-parent'
        if (-not (New-TestLink $link $target)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        $result = Get-Preview @((P $link 'sub'))
        $result.Roots[0].Exists | Should -BeTrue
        $result.Roots[0].Searched | Should -BeFalse
        $result.Complete | Should -BeFalse
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-8 S-7 does not search a root whose ancestor Test-SwReparsePoint reports as a link' {
        $null = New-Project (P $script:Base 'inner') 'app'
        $ancestor = $script:Base
        $script:AncestorLink = $ancestor
        Mock Test-SwReparsePoint { (Fold $Path) -eq (Fold $script:AncestorLink) }
        $result = Get-Preview @((P $script:Base 'inner'))
        $result.Roots[0].Exists | Should -BeTrue
        $result.Roots[0].Searched | Should -BeFalse
        $result.Complete | Should -BeFalse
    }

    It 'PU-8 S-9 searches a root in a protected area, but offers nothing from it' {
        $null = New-Project $script:Base 'app'
        $script:ProtectedPaths = @($script:Base)
        $result = Get-Preview @($script:Base)
        $result.Roots[0].Searched | Should -BeTrue
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-8 [W] does not search a root that is a junction, nor one below a junction' {
        Assert-Windows
        $target = New-Dir (P $script:Work 'junction-target')
        $null = New-Project (P $target 'repos') 'app'
        $junction = P $script:Work 'junction'
        [void](New-Item -ItemType Junction -Path $junction -Target $target)
        $script:Links.Add($junction)
        $direct = Get-Preview @($junction)
        $direct.Roots[0].Searched | Should -BeFalse
        $direct.Complete | Should -BeFalse
        $below = Get-Preview @((P $junction 'repos'))
        $below.Roots[0].Searched | Should -BeFalse
        $below.Complete | Should -BeFalse
    }

    It 'PU-8 S-18 [W] names the type of a network drive Network, and so a root on it is not searched' {
        Assert-Windows
        $network = @([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.DriveType -eq [System.IO.DriveType]::Network } | Select-Object -First 1)
        if ($network.Count -eq 0) { Set-ItResult -Skipped -Because 'this host has no network drive'; return }
        (Get-SwPurgeDriveType -Path $network[0].Name) | Should -BeExactly 'Network'
    }
}

# ============================================================================
# Get-SwPurgeDriveType and Get-SwPurgeReparseKind (the real seams, [W])
# ============================================================================

Describe 'the real drive type of a path' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
    }

    It 'PU-8 gives Unknown for a path without a drive letter, for an empty path and for a UNC path, and never throws' -ForEach @(
        @{ Value = '' }
        @{ Value = 'relative\path' }
        @{ Value = '\\server\share\x' }
        @{ Value = '::' }
    ) {
        { $null = Get-SwPurgeDriveType -Path $Value } | Should -Not -Throw
        Get-SwPurgeDriveType -Path $Value | Should -BeExactly 'Unknown'
    }

    It 'PU-8 [W] names the type of the system drive Fixed' {
        Assert-Windows
        Get-SwPurgeDriveType -Path ([System.Environment]::SystemDirectory) | Should -BeExactly 'Fixed'
    }
}

# ============================================================================
# --paths: Edit-SwPurgePaths (PU-9)
# ============================================================================

Describe 'Edit-SwPurgePaths' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
        Use-EditorSpy
    }
    AfterEach { Stop-Case }

    It 'PU-9 makes the folder and the file with a UTF-8 byte order mark, and starts the editor once' {
        Edit-SwPurgePaths
        $file = Get-PathsFile
        [System.IO.File]::Exists($file) | Should -BeTrue
        $bytes = [System.IO.File]::ReadAllBytes($file)
        $bytes[0] | Should -Be 0xEF
        $bytes[1] | Should -Be 0xBB
        $bytes[2] | Should -Be 0xBF
        $script:Started.Count | Should -Be 1
    }

    It 'PU-9 writes a template whose every line is empty or a comment, with the title and the standard folders as comments' {
        Edit-SwPurgePaths
        $text = Get-FileText (Get-PathsFile)
        $text | Should -Match 'Sweepr Purge - Custom Search Paths'
        foreach ($line in @($text.TrimStart([char]0xFEFF) -split "`r?`n")) {
            ($line.Trim().Length -eq 0 -or $line.TrimStart().StartsWith('#')) | Should -BeTrue -Because $line
        }
        foreach ($root in @(Get-SwPurgeDefaultRoots)) { $text.Contains($root) | Should -BeTrue -Because $root }
    }

    It 'PU-9 leaves the standard list as it is when the template is not changed (the file reads as no entry)' {
        Edit-SwPurgePaths
        @(Get-SwPurgeSearchRoots) | Should -Be @(Get-SwPurgeDefaultRoots)
        (Get-WarnText) | Should -BeExactly ''
    }

    It 'PU-9 writes a non-ASCII profile folder into the template unchanged' {
        $unicode = New-Dir (P $script:Work ('profile-' + (S @(0xDC, 0x62, 0x75, 0x6E, 0x67))))
        Set-Env 'USERPROFILE' $unicode
        Edit-SwPurgePaths
        $text = Get-FileText (Get-PathsFile)
        $text.Contains($unicode) | Should -BeTrue
    }

    It 'PU-9 starts the editor with one argument, the quoted full path of the file, and waits' {
        Edit-SwPurgePaths
        $call = $script:Started[0]
        $call.ArgumentList.Count | Should -Be 1
        $call.ArgumentList[0] | Should -BeExactly ('"' + (Get-PathsFile) + '"')
        $call.Wait | Should -BeTrue
        $call.FilePath | Should -BeLike '*notepad.exe'
    }

    It 'PU-9 names the editor by the system folder and not by PATH, or notepad.exe alone when the host has no system folder' {
        Edit-SwPurgePaths
        $folder = [System.Environment]::SystemDirectory
        if ([string]::IsNullOrEmpty($folder)) { $script:Started[0].FilePath | Should -BeExactly 'notepad.exe' }
        else { $script:Started[0].FilePath | Should -BeExactly ([System.IO.Path]::Combine($folder, 'notepad.exe')) }
    }

    It 'PU-9 keeps one argument for a path with spaces, parentheses and brackets' {
        $script:Config = @{ ConfigPath = (P $script:Work 'Max Muster (old) [x]' 'config'); CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        Edit-SwPurgePaths
        $file = P $script:Work 'Max Muster (old) [x]' 'config' 'purge_paths.txt'
        [System.IO.File]::Exists($file) | Should -BeTrue
        $script:Started[0].ArgumentList.Count | Should -Be 1
        $script:Started[0].ArgumentList[0] | Should -BeExactly ('"' + $file + '"')
    }

    It 'PU-9 S-15 makes the folder with brackets literally and leaves the lookalike folder without them as it is' {
        $script:Config = @{ ConfigPath = (P $script:Work 'Apps [x]' 'config'); CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        $lookalike = New-Text (P $script:Work 'Apps x' 'config' 'purge_paths.txt') 'other'
        $listing = Get-Listing (P $script:Work 'Apps x')
        Edit-SwPurgePaths
        [System.IO.File]::Exists((P $script:Work 'Apps [x]' 'config' 'purge_paths.txt')) | Should -BeTrue
        (Get-FileText $lookalike) | Should -BeExactly 'other'
        Same-Listing (Get-Listing (P $script:Work 'Apps x')) $listing | Should -BeTrue
    }

    It 'PU-9 never overwrites an existing file, and the editor opens it as it is' {
        $file = New-Text (Get-PathsFile) 'keep me'
        $before = [System.IO.File]::ReadAllBytes($file)
        Edit-SwPurgePaths
        [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($file)) | Should -BeExactly ([System.Convert]::ToBase64String($before))
        $script:Started.Count | Should -Be 1
        $script:Started[0].ArgumentList[0] | Should -BeExactly ('"' + $file + '"')
    }

    It 'PU-9 never overwrites an existing empty file' {
        $file = Get-PathsFile
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($file))
        [System.IO.File]::WriteAllBytes($file, [byte[]]@())
        Edit-SwPurgePaths
        ([System.IO.FileInfo]$file).Length | Should -Be 0
        $script:Started.Count | Should -Be 1
    }

    It 'PU-9 writes nothing through a link, and the editor opens the link as it is' {
        $target = P $script:Work 'elsewhere' 'target.txt'
        [void][System.IO.Directory]::CreateDirectory((P $script:Work 'elsewhere'))
        [void][System.IO.Directory]::CreateDirectory($script:Config.ConfigPath)
        if (-not (New-TestLink (Get-PathsFile) $target)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        Edit-SwPurgePaths
        [System.IO.File]::Exists($target) | Should -BeFalse
        $script:Started.Count | Should -Be 1
    }

    It 'PU-9 throws with a reason and starts no editor when ConfigPath is <Case>' -ForEach @(
        @{ Case = 'empty'; Value = '' }
        @{ Case = 'blank'; Value = '   ' }
        @{ Case = 'not a complete path'; Value = 'relative/config' }
    ) {
        $script:Config = @{ ConfigPath = $Value; CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        $listing = Get-Listing $script:Work
        $failure = $null
        try { Edit-SwPurgePaths } catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        $failure.Exception.Message.Length | Should -BeGreaterThan 0
        $script:Started.Count | Should -Be 0
        Same-Listing (Get-Listing $script:Work) $listing | Should -BeTrue
    }

    It 'PU-9 throws with the path and the reason and starts no editor when purge_paths.txt is a folder, and writes nothing into it' {
        $folder = New-Dir (Get-PathsFile)
        $failure = $null
        try { Edit-SwPurgePaths } catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        $failure.Exception.Message | Should -Match 'purge_paths\.txt'
        $script:Started.Count | Should -Be 0
        @(Get-TreeEntryPaths $folder).Count | Should -Be 0
    }

    It 'PU-9 throws with the path and the reason and starts no editor when the file cannot be made' {
        $null = New-File $script:Data 3
        $failure = $null
        try { Edit-SwPurgePaths } catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        $failure.Exception.Message | Should -Match 'purge_paths\.txt|config'
        $script:Started.Count | Should -Be 0
    }

    It 'PU-9 throws with the path and the reason when the editor cannot be started, and leaves the file made' {
        Mock Start-Process { throw 'editor failure' }
        $failure = $null
        try { Edit-SwPurgePaths } catch { $failure = $_ }
        $failure | Should -Not -BeNullOrEmpty
        $failure.Exception.Message | Should -Match 'editor failure'
        $failure.Exception.Message | Should -Match 'purge_paths\.txt'
    }

    It 'PU-9 says nothing that claims a save happened' {
        Edit-SwPurgePaths
        $text = Get-AllText
        $text.Length | Should -BeGreaterThan 0
        $text | Should -Not -Match '(?i)\bsaved\b'
    }

    It 'PU-9 [W] writes nothing at the target of a link to a file that does not exist' {
        Assert-Windows
        $target = P $script:Work 'elsewhere' 'target.txt'
        [void][System.IO.Directory]::CreateDirectory((P $script:Work 'elsewhere'))
        [void][System.IO.Directory]::CreateDirectory($script:Config.ConfigPath)
        # Windows PowerShell 5.1 links only to a target that exists, so the target is removed after linking.
        [System.IO.File]::WriteAllText($target, '')
        [void](New-Item -ItemType SymbolicLink -Path (Get-PathsFile) -Target $target)
        [System.IO.File]::Delete($target)
        $script:Links.Add((Get-PathsFile))
        Edit-SwPurgePaths
        [System.IO.File]::Exists($target) | Should -BeFalse
    }
}

# ============================================================================
# Display path (PU-13)
# ============================================================================

Describe 'Get-SwPurgeDisplayPath' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-13 writes a path below the profile folder with ~ and the separator of the host' {
        $path = P $script:Profile 'shop' 'frontend'
        Get-SwPurgeDisplayPath -Path $path | Should -BeExactly ('~' + $script:Sep + 'shop' + $script:Sep + 'frontend')
    }

    It 'PU-13 gives ~ for the profile folder itself, also with a closing separator' {
        Get-SwPurgeDisplayPath -Path $script:Profile | Should -BeExactly '~'
        Get-SwPurgeDisplayPath -Path ($script:Profile + $script:Sep) | Should -BeExactly '~'
    }

    It 'PU-13 compares without regard to letter case' {
        $upper = (Split-Path -Parent $script:Profile) + $script:Sep + 'PROFILE' + $script:Sep + 'shop'
        Get-SwPurgeDisplayPath -Path $upper | Should -BeExactly ('~' + $script:Sep + 'shop')
    }

    It 'PU-13 compares at a segment border: a sibling that only shares the prefix keeps its path' {
        $sibling = $script:Profile + '2' + $script:Sep + 'shop' + $script:Sep + 'frontend'
        Get-SwPurgeDisplayPath -Path $sibling | Should -BeExactly $sibling
    }

    It 'PU-13 keeps a path outside the profile folder' {
        $outside = P $script:Work 'work' 'shop' 'frontend'
        Get-SwPurgeDisplayPath -Path $outside | Should -BeExactly $outside
    }

    It 'PU-13 resolves dot segments without touching the file system before it compares' {
        $path = (P $script:Profile 'shop') + $script:Sep + '..' + $script:Sep + 'other' + $script:Sep + 'app'
        Get-SwPurgeDisplayPath -Path $path | Should -BeExactly ('~' + $script:Sep + 'other' + $script:Sep + 'app')
    }

    It 'PU-13 never gives ~ when the profile folder is empty' {
        Mock Get-SwBaseProfileRoot { '' }
        $path = P $script:Profile 'shop' 'frontend'
        Get-SwPurgeDisplayPath -Path $path | Should -BeExactly $path
    }

    It 'PU-13 [W] writes the profile of drive C: as ~ for both separators and any letter case' {
        Assert-Windows
        Mock Get-SwBaseProfileRoot { 'C:\Users\dev' }
        Get-SwPurgeDisplayPath -Path 'C:\Users\dev\code\shop\frontend' | Should -BeExactly '~\code\shop\frontend'
        Get-SwPurgeDisplayPath -Path 'c:\users\DEV\code\blog\frontend' | Should -BeExactly '~\code\blog\frontend'
        Get-SwPurgeDisplayPath -Path 'C:\Users\dev' | Should -BeExactly '~'
        Get-SwPurgeDisplayPath -Path 'C:/Users/dev/code/app' | Should -BeExactly '~\code\app'
        Get-SwPurgeDisplayPath -Path 'D:\work\shop\frontend' | Should -BeExactly 'D:\work\shop\frontend'
        Get-SwPurgeDisplayPath -Path 'C:\Users\dev2\shop\frontend' | Should -BeExactly 'C:\Users\dev2\shop\frontend'
    }
}
