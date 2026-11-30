# Sweepr - tests for the selection menu of the purge command (Select-SwPurgeArtifacts): the rows of projects
# and of their artifacts, the keys, the rules of the project tick and of "select all", the pages, what the menu
# gives back and how it ends, the clearing of the input before the first display.
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeMain, SwPurgeRoots, SwPurgeSearch, SwPurgeArtifacts, SwPurgeGit, SwPurgeList and
# SwPurgeRemove.
#
# Interface pinned here (bin\purge.ps1):
#   Select-SwPurgeArtifacts -Projects   the chosen artifact objects (those of the projects), one by one; nothing when it ends with
#                                       Escape or Q; in the order of the projects, then of the relative paths
#   Read-SwPurgeKey                     an object with VirtualKeyCode (int) and Character (char); throws when the input is redirected
#   Clear-SwPurgeInputBuffer            drops the keys that wait in the console
#   Rows: a project row has a tick (none, some, all), the display path, the size, recent, and (<k> of <n>); an artifact row of an
#   expanded project has a tick, the relative path, the size, venv, no git. Lines: Selected: <n> artifacts in <m> projects (<size>)
#   and Page <p> of <N>, with 12 rows per page.
#
# Seams used with Mock: Read-SwPurgeKey (a queue of keys; each call also keeps what was written since the one before, which
# is the screen of that moment), Clear-SwPurgeInputBuffer, Clear-Host, Get-SwConsoleSize, the writers of the log module and the
# host. Substitute project objects carry the fields of the interface. No real console, key or file is used.
#
# Platform notes:
#   - The screen of a moment is what was written between two reads of a key; the tests take it as one full redraw.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    $script:KeySets = @(
        @{ Label = 'Escape'; Presses = @('space', 'esc') }
        @{ Label = 'q'; Presses = @('space', 'q') }
        @{ Label = 'Q'; Presses = @('space', 'q-upper') }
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
    $script:RootEnv = Save-Env $script:EnvNames
    $script:RootDirectory = [System.Environment]::CurrentDirectory
    foreach ($module in 'base.ps1', 'log.ps1', 'file_ops.ps1', 'ui.ps1', 'common.ps1', 'tui_binaries.ps1') {
        . ([System.IO.Path]::Combine($script:CoreDir, $module))
    }
    . $script:PurgeScript

    $script:MB = 1048576
    $script:KeyTable = @{
        'up' = @(38, [char]0); 'down' = @(40, [char]0); 'left' = @(37, [char]0); 'right' = @(39, [char]0); 'pgup' = @(33, [char]0); 'pgdn' = @(34, [char]0)
        'space' = @(32, [char]32); 'enter' = @(13, [char]13); 'esc' = @(27, [char]27); 'a' = @(65, [char]97); 'a-upper' = @(65, [char]65)
        'q' = @(81, [char]113); 'q-upper' = @(81, [char]81); 'x' = @(88, [char]120); 'f5' = @(116, [char]0)
    }
    # Gives the keys one by one to Read-SwPurgeKey; when they are used up, the call throws (the input is gone).
    # The screen of each moment is what was written since the call before.
    function script:Use-Keys([string[]]$Names) {
        $script:KeyQueue = [System.Collections.Generic.Queue[string]]::new()
        foreach ($name in $Names) { $script:KeyQueue.Enqueue($name) }
        $script:Screens = [System.Collections.Generic.List[string]]::new()
        $script:Mark = $script:HostLines.Count
        Mock Read-SwPurgeKey {
            $script:Calls.Add('key')
            $lines = @($script:HostLines)
            $new = @()
            if ($lines.Count -gt $script:Mark) { $new = @($lines[$script:Mark..($lines.Count - 1)]) }
            $script:Screens.Add((($new + @($script:Pending)) -join "`n"))
            $script:Mark = $lines.Count
            if ($script:KeyQueue.Count -eq 0) { throw 'the input is gone' }
            $entry = $script:KeyTable[$script:KeyQueue.Dequeue()]
            [pscustomobject]@{ VirtualKeyCode = [int]$entry[0]; Character = [char]$entry[1] }
        }
    }
    function script:Get-Screen([int]$Index) { $script:Screens[$Index] }
    function script:Select-With([object[]]$Projects, [string[]]$Keys) {
        Use-Keys $Keys
        @(Select-SwPurgeArtifacts -Projects $Projects)
    }
    function script:Get-Chosen($Result) { @($Result | ForEach-Object { [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($_.Path)) + ':' + $_.RelativePath }) }
    function script:Test-Same($Left, $Right) { [object]::ReferenceEquals($Left, $Right) }

    # The project app in a repository: node_modules and dist can be ticked, .venv is a virtual environment.
    function script:New-App([string]$Name = 'app') {
        New-FakeProject (P $script:Base $Name) @((New-ArtSpec 'node_modules' $script:MB), (New-ArtSpec 'dist' 524288), (New-ArtSpec '.venv' (2 * $script:MB) -VirtualEnv)) -DisplayPath ('~' + $script:Sep + $Name)
    }
    function script:New-Plain([string]$Name, [switch]$Recent) {
        New-FakeProject (P $script:Base $Name) @((New-ArtSpec 'node_modules' 1000)) -Recent:$Recent -DisplayPath ('~' + $script:Sep + $Name)
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# Rows and lines (PU-31)
# ============================================================================

Describe 'Select-SwPurgeArtifacts: the rows' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase -KeepSelect
    }
    AfterEach { Stop-Case }

    It 'PU-31 shows each project as a row: display path, size, and the count of ticked artifacts as (0 of n) at the start, with all projects folded' {
        $app = New-App
        $null = Select-With @($app) @('esc')
        $screen = Get-Screen 0
        $screen.Contains('~' + $script:Sep + 'app') | Should -BeTrue
        $screen.Contains((Format-SwByteSize -Bytes $app.TotalBytes)) | Should -BeTrue
        $screen.Contains('(0 of 3)') | Should -BeTrue
        $screen.Contains('node_modules') | Should -BeFalse
    }

    It 'PU-31 shows nothing as selected at the start: no line Selected:' {
        $null = Select-With @((New-App)) @('esc')
        (Get-Screen 0).Contains('Selected:') | Should -BeFalse
    }

    It 'PU-31 F-6 marks a recent project with recent, and not a project that is not recent' {
        $null = Select-With @((New-Plain 'quiet'), (New-Plain 'busy' -Recent)) @('esc')
        $lines = @((Get-Screen 0) -split "`n")
        @($lines | Where-Object { $_.Contains('busy') })[0].Contains('recent') | Should -BeTrue
        @($lines | Where-Object { $_.Contains('quiet') })[0].Contains('recent') | Should -BeFalse
    }

    It 'PU-31 PU-24 marks a project whose check was not finished (unverified) like a recent one' {
        $unv = New-FakeProject (P $script:Base 'unv') @((New-ArtSpec 'node_modules' 1000)) -Recent -RecentReason 'unverified' -DisplayPath ('~' + $script:Sep + 'unv')
        $null = Select-With @($unv) @('esc')
        @((Get-Screen 0) -split "`n" | Where-Object { $_.Contains('unv') })[0].Contains('recent') | Should -BeTrue
    }

    It 'PU-31 shows the artifacts of an expanded project as rows with relative path, size and the marks venv and no git' {
        $project = New-FakeProject (P $script:Base 'mix') @((New-ArtSpec 'node_modules' $script:MB), (New-ArtSpec 'build' 524288 -NoGit), (New-ArtSpec '.venv' (2 * $script:MB) -VirtualEnv)) -DisplayPath ('~' + $script:Sep + 'mix')
        $null = Select-With @($project) @('right', 'esc')
        $lines = @((Get-Screen 1) -split "`n")
        @($lines | Where-Object { $_.Contains('node_modules') }).Count | Should -BeGreaterThan 0
        $buildLine = @($lines | Where-Object { $_.Contains('build') })[0]
        $buildLine.Contains('no git') | Should -BeTrue
        $buildLine.Contains((Format-SwByteSize -Bytes 524288)) | Should -BeTrue
        $venvLine = @($lines | Where-Object { $_.Contains('.venv') })[0]
        $venvLine | Should -Match 'venv'
        @($lines | Where-Object { $_.Contains('node_modules') })[0].Contains('no git') | Should -BeFalse
    }

    It 'PU-31 gives the count n of a project as all its artifacts, also those marked venv and no git' {
        $project = New-FakeProject (P $script:Base 'mix') @((New-ArtSpec 'node_modules' 1000), (New-ArtSpec 'build' 1000 -NoGit), (New-ArtSpec '.venv' 1000 -VirtualEnv)) -DisplayPath ('~' + $script:Sep + 'mix')
        $null = Select-With @($project) @('esc')
        (Get-Screen 0).Contains('(0 of 3)') | Should -BeTrue
    }

    It 'PU-31 shows the artifacts of the project rows after Right and hides them after Left' {
        $null = Select-With @((New-App)) @('right', 'left', 'esc')
        (Get-Screen 0).Contains('node_modules') | Should -BeFalse
        (Get-Screen 1).Contains('node_modules') | Should -BeTrue
        (Get-Screen 2).Contains('node_modules') | Should -BeFalse
    }

    It 'PU-31 PU-22 writes at least before a size that is not complete, in the row and in the line Selected:' {
        $part = New-FakeProject (P $script:Base 'big') @((New-ArtSpec 'node_modules' 4096 -Incomplete)) -DisplayPath ('~' + $script:Sep + 'big')
        $null = Select-With @($part) @('space', 'esc')
        (Get-Screen 0).Contains('at least ' + (Format-SwByteSize -Bytes 4096)) | Should -BeTrue
        $selected = @((Get-Screen 1) -split "`n" | Where-Object { $_.Contains('Selected:') })[0]
        $selected.Contains('at least ' + (Format-SwByteSize -Bytes 4096)) | Should -BeTrue
    }

    It 'PU-31 PU-22 writes not measured for a size of 0 that is not complete' {
        $part = New-FakeProject (P $script:Base 'none') @((New-ArtSpec 'node_modules' 0 -Incomplete)) -DisplayPath ('~' + $script:Sep + 'none')
        $null = Select-With @($part) @('right', 'esc')
        (Get-Screen 1).Contains('not measured') | Should -BeTrue
    }

    It 'PU-31 PU-43 S-14 shows names with control characters without them' {
        $esc = [string][char]27
        $project = New-FakeProject (P $script:Base 'bad') @((New-ArtSpec 'node_modules' 10)) -DisplayPath ('~' + $script:Sep + 'bad' + $esc + '[31mx' + [char]9 + 'y')
        $null = Select-With @($project) @('right', 'esc')
        $raw = Get-RawAll
        $raw.IndexOf([char]27) | Should -Be -1
        (Test-ControlChar $raw) | Should -BeFalse
    }

    It 'PU-31 cuts a long display path at its start' {
        Mock Get-SwConsoleSize { @{ Width = 60; Height = 40 } }
        $long = '~' + $script:Sep + ('very-long-folder-name' + $script:Sep) * 5 + 'project-end'
        $project = New-FakeProject (P $script:Base 'long') @((New-ArtSpec 'node_modules' 10)) -DisplayPath $long
        $null = Select-With @($project) @('esc')
        $line = @((Get-Screen 0) -split "`n" | Where-Object { $_.Contains('project-end') })[0]
        $line.Contains('...') | Should -BeTrue
        $line.Contains($long) | Should -BeFalse
    }
}

# ============================================================================
# Keys and the rules of ticking (PU-32, PU-33)
# ============================================================================

Describe 'Select-SwPurgeArtifacts: keys and ticking' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase -KeepSelect
    }
    AfterEach { Stop-Case }

    It 'PU-33 ticks all artifacts of a project except venv and no git with Space on the project row: (2 of 3), then none again with a second Space' {
        $app = New-App
        $result = @(Select-With @($app) @('space', 'space', 'space', 'enter'))
        (Get-Screen 1).Contains('(2 of 3)') | Should -BeTrue
        (Get-Screen 2).Contains('(0 of 3)') | Should -BeTrue
        (Get-Screen 3).Contains('(2 of 3)') | Should -BeTrue
        (Get-Chosen $result) | Should -Be @('app:dist', 'app:node_modules')
    }

    It 'PU-33 gives the line Selected: with the count, the projects and the size, only while something is ticked' {
        $app = New-App
        $null = Select-With @($app) @('space', 'space', 'esc')
        $selected = @((Get-Screen 1) -split "`n" | Where-Object { $_.Contains('Selected:') })
        $selected.Count | Should -Be 1
        $selected[0].Contains('Selected: 2 artifacts in 1 projects (' + (Format-SwByteSize -Bytes ($script:MB + 524288)) + ')') | Should -BeTrue
        (Get-Screen 2).Contains('Selected:') | Should -BeFalse
    }

    It 'PU-33 ticks and unticks a single artifact with Space on its row, also a virtual environment' {
        $app = New-App
        $result = @(Select-With @($app) @('right', 'down', 'space', 'enter'))
        (Get-Screen 3).Contains('(1 of 3)') | Should -BeTrue
        (Get-Chosen $result) | Should -Be @('app:.venv')
    }

    It 'PU-33 unticks all with Space on the project row when one artifact is ticked, also one that "select" would not tick' {
        $app = New-App
        $null = Select-With @($app) @('right', 'down', 'space', 'up', 'space', 'esc')
        (Get-Screen 3).Contains('(1 of 3)') | Should -BeTrue
        (Get-Screen 5).Contains('(0 of 3)') | Should -BeTrue
    }

    It 'PU-33 ticks only the artifacts without no git with Space on a project row, and a no git artifact only by its own row' {
        $project = New-FakeProject (P $script:Base 'plain') @((New-ArtSpec 'node_modules' 1000), (New-ArtSpec 'build' 500 -NoGit)) -DisplayPath ('~' + $script:Sep + 'plain')
        $result = @(Select-With @($project) @('space', 'enter'))
        (Get-Screen 1).Contains('(1 of 2)') | Should -BeTrue
        (Get-Chosen $result) | Should -Be @('plain:node_modules')
        $second = @(Select-With @($project) @('space', 'right', 'down', 'space', 'enter'))
        (Get-Screen 4).Contains('(2 of 2)') | Should -BeTrue
        (Get-Chosen $second) | Should -Be @('plain:build', 'plain:node_modules')
    }

    It 'PU-33 ticks the artifacts of a recent project with Space on its row, except venv and no git' {
        $busy = New-Plain 'busy' -Recent
        $result = @(Select-With @($busy) @('space', 'enter'))
        (Get-Chosen $result) | Should -Be @('busy:node_modules')
    }

    It 'PU-33 leaves Space on the row of a project that holds only a virtual environment without effect' {
        $only = New-FakeProject (P $script:Base 'only') @((New-ArtSpec '.venv' 1000 -VirtualEnv)) -DisplayPath ('~' + $script:Sep + 'only')
        $null = Select-With @($only) @('space', 'esc')
        (Get-Screen 1).Contains('(0 of 1)') | Should -BeTrue
        (Get-Screen 1).Contains('Selected:') | Should -BeFalse
    }

    It 'PU-33 select all ticks the artifacts that are not recent, venv or no git, in all projects, and a second A unticks all' {
        $quiet = New-Plain 'quiet'
        $busy = New-Plain 'busy' -Recent
        $env1 = New-FakeProject (P $script:Base 'env1') @((New-ArtSpec '.venv' 1000 -VirtualEnv), (New-ArtSpec 'node_modules' 700)) -DisplayPath ('~' + $script:Sep + 'env1')
        $result = @(Select-With @($quiet, $busy, $env1) @('a-upper', 'enter'))
        (Get-Chosen $result) | Should -Be @('quiet:node_modules', 'env1:node_modules')
        $null = Select-With @($quiet, $busy, $env1) @('a', 'a', 'esc')
        (Get-Screen 1).Contains('Selected: 2 artifacts in 2 projects') | Should -BeTrue
        (Get-Screen 2).Contains('Selected:') | Should -BeFalse
    }

    It 'PU-33 select all has no effect when the target is empty (every project recent or only venv), also not on artifacts ticked one by one' {
        $only = New-FakeProject (P $script:Base 'only') @((New-ArtSpec '.venv' 1000 -VirtualEnv)) -DisplayPath ('~' + $script:Sep + 'only')
        $busy = New-Plain 'busy' -Recent
        $result = @(Select-With @($busy, $only) @('right', 'down', 'down', 'right', 'down', 'space', 'a', 'enter'))
        @(Get-Chosen $result).Count | Should -Be 1
    }

    It 'PU-33 select all adds to what was ticked one by one, and unticks everything, also those ticked one by one, when all of its target is ticked' {
        $app = New-App
        $null = Select-With @($app) @('right', 'down', 'space', 'up', 'a', 'a', 'esc')
        (Get-Screen 3).Contains('(1 of 3)') | Should -BeTrue
        (Get-Screen 5).Contains('(3 of 3)') | Should -BeTrue
        (Get-Screen 6).Contains('(0 of 3)') | Should -BeTrue
    }

    It 'PU-33 changes no tick by folding and unfolding' {
        $app = New-App
        $null = Select-With @($app) @('space', 'right', 'left', 'right', 'esc')
        (Get-Screen 2).Contains('(2 of 3)') | Should -BeTrue
        (Get-Screen 3).Contains('(2 of 3)') | Should -BeTrue
        (Get-Screen 4).Contains('(2 of 3)') | Should -BeTrue
    }

    It 'PU-32 moves the mark with Up and Down without a wrap: Up at the top stays, Down at the end stays' {
        $first = New-Plain 'first'
        $last = New-Plain 'last'
        $up = @(Select-With @($first, $last) @('up', 'space', 'enter'))
        (Get-Chosen $up) | Should -Be @('first:node_modules')
        $down = @(Select-With @($first, $last) @('down', 'down', 'down', 'space', 'enter'))
        (Get-Chosen $down) | Should -Be @('last:node_modules')
    }

    It 'PU-32 expands only a project row with Right, and Right on an artifact row or an expanded project has no effect' {
        $app = New-App
        $result = @(Select-With @($app) @('right', 'right', 'down', 'right', 'space', 'enter'))
        (Get-Chosen $result) | Should -Be @('app:.venv')
    }

    It 'PU-32 folds the project with Left on an artifact row and puts the mark on the project row' {
        $app = New-App
        $result = @(Select-With @($app) @('right', 'down', 'left', 'space', 'enter'))
        (Get-Screen 3).Contains('node_modules') | Should -BeFalse
        (Get-Chosen $result) | Should -Be @('app:dist', 'app:node_modules')
    }

    It 'PU-32 gives Left on a folded project row no effect' {
        $result = @(Select-With @((New-App)) @('left', 'space', 'enter'))
        (Get-Chosen $result) | Should -Be @('app:dist', 'app:node_modules')
    }

    It 'PU-32 ends with an empty selection for <Label>, also when something is ticked' -ForEach $script:KeySets {
        $result = @(Select-With @((New-App)) $Presses)
        @($result).Count | Should -Be 0
    }

    It 'PU-32 does not end with Enter when nothing is ticked, and goes on until a key ends it' {
        $app = New-App
        $result = @(Select-With @($app) @('enter', 'enter', 'space', 'enter'))
        (Get-CallCount 'key') | Should -Be 4
        (Get-Chosen $result) | Should -Be @('app:dist', 'app:node_modules')
    }

    It 'PU-32 gives every other key no effect' {
        $result = @(Select-With @((New-App)) @('f5', 'x', 'space', 'enter'))
        (Get-CallCount 'key') | Should -Be 4
        (Get-Chosen $result) | Should -Be @('app:dist', 'app:node_modules')
    }

    It 'PU-32 ends with an empty selection and no error when reading a key throws (input redirected)' {
        Use-Keys @()
        $result = @()
        { $result = @(Select-SwPurgeArtifacts -Projects @((New-App))) } | Should -Not -Throw
        $result.Count | Should -Be 0
    }

    It 'PU-35 gives the chosen artifact objects themselves, in the order of the projects and then of the relative paths' {
        $one = New-App 'one'
        $two = New-App 'two'
        $result = @(Select-With @($one, $two) @('down', 'space', 'up', 'space', 'enter'))
        $items = @($result)
        $items.Count | Should -Be 4
        (Get-Chosen $items) | Should -Be @('one:dist', 'one:node_modules', 'two:dist', 'two:node_modules')
        (Test-Same $items[0] $one.Artifacts[1]) | Should -BeTrue
        (Test-Same $items[2] $two.Artifacts[1]) | Should -BeTrue
    }

    It 'PU-35 orders the artifacts of a project by relative path when they were ticked in another order' {
        $app = New-App
        $result = @(Select-With @($app) @('right', 'down', 'down', 'down', 'space', 'up', 'up', 'space', 'enter'))
        (Get-Chosen $result) | Should -Be @('app:.venv', 'app:node_modules')
    }

    It 'PU-35 asks nothing, removes nothing and writes no file' {
        $listing = Get-Listing $script:Work
        $null = Select-With @((New-App)) @('space', 'enter')
        foreach ($name in 'read-host', 'remove', 'remove-item', 'remove-items', 'start-process') { (Test-Called $name) | Should -BeFalse -Because $name }
        Same-Listing (Get-Listing $script:Work) $listing | Should -BeTrue
    }
}

# ============================================================================
# Pages (PU-34)
# ============================================================================

Describe 'Select-SwPurgeArtifacts: pages' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase -KeepSelect
        $script:Thirty = @(1..30 | ForEach-Object { New-Plain ('p' + $_.ToString('00')) })
    }
    AfterEach { Stop-Case }

    It 'PU-34 F-10 shows 30 folded projects on three pages of 12 rows: Page 1 of 3' {
        $null = Select-With $script:Thirty @('esc')
        $screen = Get-Screen 0
        $screen.Contains('Page 1 of 3') | Should -BeTrue
        $screen.Contains('p01') | Should -BeTrue
        $screen.Contains('p12') | Should -BeTrue
        $screen.Contains('p13') | Should -BeFalse
    }

    It 'PU-34 goes a page on with Page Down, to the first row of that page, and stays on the last page' {
        $null = Select-With $script:Thirty @('pgdn', 'pgdn', 'pgdn', 'pgdn', 'esc')
        (Get-Screen 1).Contains('Page 2 of 3') | Should -BeTrue
        (Get-Screen 1).Contains('p13') | Should -BeTrue
        (Get-Screen 1).Contains('p12') | Should -BeFalse
        (Get-Screen 2).Contains('Page 3 of 3') | Should -BeTrue
        (Get-Screen 3).Contains('Page 3 of 3') | Should -BeTrue
        (Get-Screen 4).Contains('Page 3 of 3') | Should -BeTrue
    }

    It 'PU-34 puts the mark on row 13 after Page Down from page 1, and on row 25 after a second one' {
        $first = @(Select-With $script:Thirty @('pgdn', 'space', 'enter'))
        (Get-Chosen $first) | Should -Be @('p13:node_modules')
        $second = @(Select-With $script:Thirty @('pgdn', 'pgdn', 'space', 'enter'))
        (Get-Chosen $second) | Should -Be @('p25:node_modules')
    }

    It 'PU-34 goes back with Page Up, and stays on the first page' {
        $back = @(Select-With $script:Thirty @('pgdn', 'pgup', 'space', 'enter'))
        (Get-Chosen $back) | Should -Be @('p01:node_modules')
        $top = @(Select-With $script:Thirty @('pgup', 'space', 'enter'))
        (Get-Chosen $top) | Should -Be @('p01:node_modules')
        (Get-Screen 1).Contains('Page 1 of 3') | Should -BeTrue
    }

    It 'PU-34 changes the page when the mark moves over the border of a page with Down' {
        $keys = @(1..12 | ForEach-Object { 'down' }) + @('esc')
        $null = Select-With $script:Thirty $keys
        (Get-Screen 11).Contains('Page 1 of 3') | Should -BeTrue
        (Get-Screen 12).Contains('Page 2 of 3') | Should -BeTrue
    }

    It 'PU-34 counts the rows of expanded projects: 12 folded projects are one page, and one project unfolded with three artifacts makes two' {
        $twelve = @(1..12 | ForEach-Object { New-App ('a' + $_.ToString('00')) })
        $null = Select-With $twelve @('right', 'esc')
        (Get-Screen 0).Contains('Page 1 of 1') | Should -BeTrue
        (Get-Screen 1).Contains('Page 1 of 2') | Should -BeTrue
    }

    It 'PU-34 keeps the mark on the same row when a project is unfolded' {
        $twelve = @(1..3 | ForEach-Object { New-App ('a' + $_.ToString('00')) })
        $result = @(Select-With $twelve @('down', 'right', 'space', 'enter'))
        (Get-Chosen $result) | Should -Be @('a02:dist', 'a02:node_modules')
    }
}

# ============================================================================
# Input before the first display (PU-44, S-22)
# ============================================================================

Describe 'Select-SwPurgeArtifacts: the input buffer' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-MainCase -KeepSelect
    }
    AfterEach { Stop-Case }

    It 'PU-44 S-22 clears the input once before the first display, before the first key is read' {
        $null = Select-With @((New-App)) @('esc')
        $script:Calls[0] | Should -BeExactly 'clear-input'
        $script:Calls.IndexOf('clear-input') | Should -BeLessThan $script:Calls.IndexOf('key')
        (Get-CallCount 'clear-input') | Should -Be 1
    }

    It 'PU-44 shows nothing before the input is cleared' {
        $script:Order = [System.Collections.Generic.List[string]]::new()
        Mock Clear-SwPurgeInputBuffer { $script:Order.Add('clear:' + $script:HostLines.Count) }
        $null = Select-With @((New-App)) @('esc')
        $script:Order[0] | Should -BeExactly 'clear:0'
    }
}
