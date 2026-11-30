# Sweepr - acceptance tests for the purge command: whole runs from the search to the removal, and edge cases that
# cross several functions of bin\purge.ps1 and lib\clean\projects.ps1.
#
# Each run here uses the real search (Get-SwPurgePreview), the real selection (Select-SwPurgeArtifacts, fed with
# keys), the real confirmation and the real removal helper (Remove-SwItem with the real guard). Only the console,
# the drive type of the test folders (a fixed local drive) and the identity of a path (a substitute object, as on
# every host other than Windows) are stand-ins. Git is the real program where a test needs it.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host.
#   - A folder link is a junction on Windows and a symbolic link elsewhere; Git tests skip without git.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar
    $script:Utf8 = New-Object System.Text.UTF8Encoding($false)
    $script:WorkCounter = 0
    $script:HasGit = $null -ne (Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue)
    $script:EnvNames = @('USERPROFILE', 'HOME', 'XDG_CONFIG_HOME', 'SWEEPR_DRY_RUN', 'SWEEPR_NO_OPLOG', 'SWEEPR_DEBUG', 'SWEEPR_DATA_DIR',
        '_SWEEPR_OPLOG_RUN_COMMAND', '_SWEEPR_OPLOG_RUN_ID')
    $script:VariableNames = @('Config', 'DefaultSearchPaths', 'SwPurgeRecentBudgetSeconds', 'SwPurgeGuardArtifacts', 'SwPurgeListJson',
        'SweeprDryRunMode', 'SpinnerDisabled', 'SweeprCleanPathGuard')

    # Dot-sourcing the command script loads its modules and defines its functions; it runs nothing.
    . ([System.IO.Path]::Combine($script:RepoRoot, 'bin', 'purge.ps1'))

    # ---- file system helpers ----------------------------------------------------------------------

    function script:P {
        param([string]$Base, [Parameter(ValueFromRemainingArguments = $true)][string[]]$Parts)
        $result = $Base
        foreach ($part in $Parts) { $result = [System.IO.Path]::Combine($result, $part) }
        $result
    }
    function script:New-Dir([string]$Path) { [void][System.IO.Directory]::CreateDirectory($Path); $Path }
    function script:New-File([string]$Path, [int]$Bytes = 10) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllBytes($Path, (New-Object byte[] $Bytes))
        $Path
    }
    function script:New-Text([string]$Path, [string]$Text) {
        [void][System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($Path))
        [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8)
        $Path
    }
    function script:Exists([string]$Path) { [System.IO.File]::Exists($Path) -or [System.IO.Directory]::Exists($Path) }
    # Sets the creation and write time of every file and folder below a folder (links are not entered).
    function script:Set-AgeAll([string]$Root, [double]$Days = 30) {
        $time = [datetime]::Now.AddDays(-$Days)
        $stack = New-Object System.Collections.Generic.Stack[string]
        $stack.Push($Root)
        $folders = New-Object System.Collections.Generic.List[string]
        while ($stack.Count -gt 0) {
            $folder = $stack.Pop()
            $folders.Add($folder)
            foreach ($info in @((New-Object System.IO.DirectoryInfo($folder)).GetFileSystemInfos())) {
                if (($info.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                if (($info.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) { $stack.Push($info.FullName); continue }
                # Git writes its object files read-only; Windows PowerShell 5.1 cannot set their times then.
                if (($info.Attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
                    [System.IO.File]::SetAttributes($info.FullName, ($info.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
                }
                [System.IO.File]::SetCreationTime($info.FullName, $time)
                [System.IO.File]::SetLastWriteTime($info.FullName, $time)
            }
        }
        foreach ($folder in $folders) {
            [System.IO.Directory]::SetCreationTime($folder, $time)
            [System.IO.Directory]::SetLastWriteTime($folder, $time)
        }
    }
    # A project folder with a package.json (with a build script when asked) and artifact folders, each with
    # one file; a virtual environment also gets its pyvenv.cfg.
    function script:New-Project {
        param([string]$Path, [string[]]$Folders = @('node_modules'), [switch]$BuildScript, [int]$Bytes = 100)
        $null = New-Dir $Path
        $json = '{"name":"example"}'
        if ($BuildScript) { $json = '{"name":"example","scripts":{"build":"vite build"}}' }
        $null = New-Text (P $Path 'package.json') $json
        $null = New-Text (P $Path 'src' 'main.js') 'example'
        foreach ($folder in $Folders) {
            $null = New-File (P $Path $folder 'x.bin') $Bytes
            if ($folder -eq '.venv' -or $folder -eq 'venv') { $null = New-Text (P $Path $folder 'pyvenv.cfg') 'home = /usr/bin' }
        }
        $Path
    }
    function script:New-TestLink([string]$Link, [string]$Target) {
        try {
            if ($script:OnWindows) { [void](New-Item -ItemType Junction -Path $Link -Target $Target) }
            else { [void](New-Item -ItemType SymbolicLink -Path $Link -Target $Target) }
        }
        catch { return $false }
        $true
    }
    function script:Invoke-TestGit {
        param([string]$Folder, [string[]]$Arguments)
        $output = & git -C $Folder @Arguments 2>&1
        if ($LASTEXITCODE -ne 0) { throw ('git ' + ($Arguments -join ' ') + ' failed: ' + ($output -join ' ')) }
    }
    function script:New-TestRepo([string]$Folder, [string[]]$IgnoreLines) {
        Invoke-TestGit $Folder @('init', '-q')
        if (@($IgnoreLines).Count -gt 0) { $null = New-Text (P $Folder '.gitignore') ((@($IgnoreLines) -join "`n") + "`n") }
    }

    # ---- one case ---------------------------------------------------------------------------------

    function script:Initialize-Case {
        $script:SavedEnv = @{}
        foreach ($name in $script:EnvNames) { $script:SavedEnv[$name] = [System.Environment]::GetEnvironmentVariable($name) }
        $script:SavedVariables = @{}
        foreach ($name in $script:VariableNames) {
            $variable = Get-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue
            if ($null -eq $variable) { $script:SavedVariables[$name] = @{ Exists = $false } }
            else {
                $value = $variable.Value
                if ($value -is [hashtable]) { $value = $value.Clone() }
                $script:SavedVariables[$name] = @{ Exists = $true; Value = $value }
            }
        }
        $script:WorkCounter++
        $script:Work = New-Dir (P $TestDrive ('a' + $script:WorkCounter))
        $script:Profile = New-Dir (P $script:Work 'profile')
        $script:Base = New-Dir (P $script:Work 'code')
        $script:Data = New-Dir (P $script:Work 'data')
        [System.Environment]::SetEnvironmentVariable('USERPROFILE', $script:Profile)
        [System.Environment]::SetEnvironmentVariable('HOME', (New-Dir (P $script:Work 'home')))
        [System.Environment]::SetEnvironmentVariable('XDG_CONFIG_HOME', [NullString]::Value)
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', [NullString]::Value)
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DEBUG', [NullString]::Value)
        [System.Environment]::SetEnvironmentVariable('SWEEPR_NO_OPLOG', '1')
        $script:Config = @{ ConfigPath = (New-Dir (P $script:Data 'config')); CachePath = (P $script:Data 'cache'); WhitelistFile = (P $script:Data 'config' 'whitelist.txt') }
        $script:DefaultSearchPaths = @($script:Base)
        $script:SpinnerDisabled = $true
        $script:SweeprCleanPathGuard = $false
        Remove-Variable -Name SwPurgeRecentBudgetSeconds -Scope Script -ErrorAction SilentlyContinue
        Set-SwDryRunMode -Enabled $true

        $script:Interactive = $true
        $script:AsJson = $false
        $script:Answer = 'y'
        $script:Keys = New-Object System.Collections.Generic.Queue[object]
        $script:KeyReads = 0
        $script:Questions = 0
        $script:RemoveCalls = New-Object System.Collections.Generic.List[string]

        Mock Get-SwPurgeDriveType { 'Fixed' }
        Mock Get-SwPurgeDocumentsFolder { '' }
        Mock Get-SwPathSnapshot { if (Exists $Path) { [pscustomobject]@{ Path = $Path } } }
        Mock Test-SwPathSnapshot { $null -ne $Snapshot -and (Exists ([string]$Snapshot.Path)) }
        Mock Test-SwInteractiveOutput { $script:Interactive }
        Mock Test-SwPurgeListAsJson { $script:AsJson }
        Mock Clear-SwPurgeInputBuffer {}
        Mock Set-SwPurgeCtrlCInput {}
        Mock Test-SwPurgeCtrlCPressed { $false }
        Mock Clear-Host {}
        Mock Start-SwSpinner {}
        Mock Read-SwPurgeKey {
            $script:KeyReads++
            if ($script:Keys.Count -eq 0) { throw 'no key left in this test' }
            $script:Keys.Dequeue()
        }
        Mock Read-Host { $script:Questions++; $script:Answer }
    }
    function script:Stop-Case {
        foreach ($name in $script:EnvNames) {
            $value = $script:SavedEnv[$name]
            if ($null -eq $value) { $value = [NullString]::Value }
            [System.Environment]::SetEnvironmentVariable($name, $value)
        }
        foreach ($name in $script:VariableNames) {
            $entry = $script:SavedVariables[$name]
            if ($entry.Exists) { Set-Variable -Name $name -Scope Script -Value $entry.Value }
            else { Remove-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue }
        }
    }
    # Keys for the selection: names of keys or single letters.
    function script:Add-Keys([string[]]$Names) {
        foreach ($name in $Names) {
            switch ($name) {
                'Space' { $script:Keys.Enqueue([pscustomobject]@{ VirtualKeyCode = 32; Character = [char]' ' }) }
                'Enter' { $script:Keys.Enqueue([pscustomobject]@{ VirtualKeyCode = 13; Character = [char]13 }) }
                'Escape' { $script:Keys.Enqueue([pscustomobject]@{ VirtualKeyCode = 27; Character = [char]27 }) }
                'Down' { $script:Keys.Enqueue([pscustomobject]@{ VirtualKeyCode = 40; Character = [char]0 }) }
                'Right' { $script:Keys.Enqueue([pscustomobject]@{ VirtualKeyCode = 39; Character = [char]0 }) }
                default { $script:Keys.Enqueue([pscustomobject]@{ VirtualKeyCode = [int][char]$name.ToUpperInvariant(); Character = [char]$name.ToLowerInvariant() }) }
            }
        }
    }
    # Lets every call of the removal helper through to the real one, and notes its path.
    function script:Use-RemoveSpy {
        $script:RealRemove = (Get-Command -Name Remove-SwItem -CommandType Function).ScriptBlock
        Mock Remove-SwItem {
            $script:RemoveCalls.Add([string]$Path)
            & $script:RealRemove @PesterBoundParameters
        }
    }
    # Runs the command; it must give one [int] and nothing else.
    function script:Invoke-Main {
        param([switch]$DryRun, [switch]$List)
        $out = @(Invoke-SwPurgeMain -DryRun ([bool]$DryRun) -List ([bool]$List) 6>$null)
        $out.Count | Should -Be 1 -Because 'the command gives its exit code and nothing else'
        $out[0] | Should -BeOfType [int]
        [int]$out[0]
    }
}

Describe 'A real purge run from the search to the removal' {
    BeforeEach { Initialize-Case; Use-RemoveSpy }
    AfterEach { Stop-Case }

    It 'removes with the project tick only the plain artifact of a project without Git, and keeps build and the virtual environment' {
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules', 'build', '.venv') -BuildScript
        Set-AgeAll $script:Base
        Add-Keys @('Space', 'Enter')
        Invoke-Main | Should -Be 0
        Exists (P $app 'node_modules') | Should -BeFalse
        Exists (P $app 'build' 'x.bin') | Should -BeTrue
        Exists (P $app '.venv' 'pyvenv.cfg') | Should -BeTrue
        Exists (P $app 'package.json') | Should -BeTrue
        Exists (P $app 'src' 'main.js') | Should -BeTrue
        @($script:RemoveCalls) | Should -Be @((P $app 'node_modules'))
        $script:Questions | Should -Be 1
    }

    It 'removes a flagged artifact only when its own row is ticked' {
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules', 'build') -BuildScript
        Set-AgeAll $script:Base
        # Rows after unfolding: app, build, node_modules (sorted by relative path). Tick build only.
        Add-Keys @('Right', 'Down', 'Space', 'Enter')
        Invoke-Main | Should -Be 0
        Exists (P $app 'build') | Should -BeFalse
        Exists (P $app 'node_modules' 'x.bin') | Should -BeTrue
    }

    It 'removes with select all the artifacts of old projects only, and keeps recent projects, virtual environments and artifacts without Git' {
        $old = New-Project (P $script:Base 'old') -Folders @('node_modules', 'dist', '.venv') -BuildScript
        $fresh = New-Project (P $script:Base 'fresh') -Folders @('node_modules')
        Set-AgeAll $script:Base
        # A file of the fresh project changed today: it is recent.
        $null = New-Text (P $fresh 'src' 'main.js') 'changed today'
        Add-Keys @('a', 'Enter')
        Invoke-Main | Should -Be 0
        Exists (P $old 'node_modules') | Should -BeFalse
        Exists (P $old 'dist' 'x.bin') | Should -BeTrue
        Exists (P $old '.venv' 'x.bin') | Should -BeTrue
        Exists (P $fresh 'node_modules' 'x.bin') | Should -BeTrue
        @($script:RemoveCalls).Count | Should -Be 1
    }

    It 'selects nothing with select all when the change check of every project could not finish, and removes nothing' {
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules')
        Set-AgeAll $script:Base
        $script:SwPurgeRecentBudgetSeconds = 0
        # Select all has an empty target, Enter does nothing without a tick, Escape ends the selection.
        Add-Keys @('a', 'Enter', 'Escape')
        Invoke-Main | Should -Be 0
        Exists (P $app 'node_modules' 'x.bin') | Should -BeTrue
        $script:Questions | Should -Be 0
        @($script:RemoveCalls).Count | Should -Be 0
    }

    It 'removes nothing when the answer is not y, and keeps the dry-run state on' {
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules')
        Set-AgeAll $script:Base
        $script:Answer = 'yes'
        Add-Keys @('a', 'Enter')
        Invoke-Main | Should -Be 0
        Exists (P $app 'node_modules' 'x.bin') | Should -BeTrue
        @($script:RemoveCalls).Count | Should -Be 0
        Test-SwDryRunMode | Should -BeTrue
    }

    It 'leaves the dry-run state on after a real removal' {
        $null = New-Project (P $script:Base 'app') -Folders @('node_modules')
        Set-AgeAll $script:Base
        Add-Keys @('a', 'Enter')
        Invoke-Main | Should -Be 0
        @($script:RemoveCalls).Count | Should -Be 1
        Test-SwDryRunMode | Should -BeTrue
    }

    It 'never removes anything of the profile folder, also with select all, when the profile is a search folder' {
        $null = New-Project $script:Profile -Folders @('node_modules', '.gradle')
        $null = New-Text (P $script:Profile 'build.gradle') 'plugins {}'
        $app = New-Project (P $script:Profile 'Code' 'app') -Folders @('node_modules')
        $script:DefaultSearchPaths = @($script:Profile)
        Set-AgeAll $script:Profile
        Add-Keys @('a', 'Enter')
        Invoke-Main | Should -Be 0
        Exists (P $script:Profile 'node_modules' 'x.bin') | Should -BeTrue
        Exists (P $script:Profile '.gradle' 'x.bin') | Should -BeTrue
        Exists (P $app 'node_modules') | Should -BeFalse
        @($script:RemoveCalls) | Should -Be @((P $app 'node_modules'))
    }

    It 'never removes anything of a protected folder that looks like a project, also with select all' {
        $guarded = New-Project (P $script:Base 'guarded') -Folders @('node_modules')
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules')
        Set-AgeAll $script:Base
        $script:GuardedFolder = $guarded
        Mock Test-SwProtectedPath { [string]::Equals(([string]$Path).TrimEnd([char[]]@('\', '/')), $script:GuardedFolder, [System.StringComparison]::OrdinalIgnoreCase) }
        Add-Keys @('a', 'Enter')
        Invoke-Main | Should -Be 0
        Exists (P $guarded 'node_modules' 'x.bin') | Should -BeTrue
        Exists (P $app 'node_modules') | Should -BeFalse
    }

    It 'never follows a folder link to a project outside the search folder' {
        $outside = New-Project (P $script:Work 'outside' 'proj') -Folders @('node_modules')
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules')
        Set-AgeAll $script:Work
        (New-TestLink (P $script:Base 'linked') (P $script:Work 'outside')) | Should -BeTrue
        try {
            Add-Keys @('a', 'Enter')
            Invoke-Main | Should -Be 0
            Exists (P $outside 'node_modules' 'x.bin') | Should -BeTrue
            Exists (P $app 'node_modules') | Should -BeFalse
            @($script:RemoveCalls | Where-Object { $_.IndexOf('linked', [System.StringComparison]::OrdinalIgnoreCase) -ge 0 }).Count | Should -Be 0
        }
        finally {
            if ($script:OnWindows) { [System.IO.Directory]::Delete((P $script:Base 'linked'), $false) } else { [System.IO.File]::Delete((P $script:Base 'linked')) }
        }
    }

    It 'never removes an artifact that is a folder link, nor what it points to' {
        $store = New-Dir (P $script:Work 'store')
        $null = New-File (P $store 'keep.bin') 50
        $app = P $script:Base 'app'
        $null = New-Text (P $app 'package.json') '{"name":"example"}'
        Set-AgeAll $script:Work
        (New-TestLink (P $app 'node_modules') $store) | Should -BeTrue
        try {
            Add-Keys @('a', 'Enter', 'Escape')
            Invoke-Main | Should -Be 0
            Exists (P $store 'keep.bin') | Should -BeTrue
            @($script:RemoveCalls).Count | Should -Be 0
        }
        finally {
            if ($script:OnWindows) { [System.IO.Directory]::Delete((P $app 'node_modules'), $false) } else { [System.IO.File]::Delete((P $app 'node_modules')) }
        }
    }

    It 'removes an ignored artifact of a repository and never one with a tracked file, also with select all' {
        if (-not $script:HasGit) { Set-ItResult -Skipped -Because 'git is not installed'; return }
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules', 'dist', 'build') -BuildScript
        New-TestRepo $app @('node_modules/', 'dist/')
        Invoke-TestGit $app @('add', '-f', '--', 'node_modules/x.bin')
        Set-AgeAll $script:Base
        Add-Keys @('a', 'Enter')
        Invoke-Main | Should -Be 0
        # dist is ignored and untracked; node_modules holds a tracked file; build is not ignored.
        Exists (P $app 'dist') | Should -BeFalse
        Exists (P $app 'node_modules' 'x.bin') | Should -BeTrue
        Exists (P $app 'build' 'x.bin') | Should -BeTrue
        @($script:RemoveCalls) | Should -Be @((P $app 'dist'))
    }

    It 'keeps an artifact whose file was tracked between the search and the answer' {
        if (-not $script:HasGit) { Set-ItResult -Skipped -Because 'git is not installed'; return }
        $app = New-Project (P $script:Base 'app') -Folders @('node_modules', 'dist') -BuildScript
        New-TestRepo $app @('node_modules/', 'dist/')
        Set-AgeAll $script:Base
        $script:TrackFolder = $app
        Mock Read-Host {
            $script:Questions++
            & git -C $script:TrackFolder add -f -- 'dist/x.bin' 2>&1 | Out-Null
            'y'
        }
        Add-Keys @('a', 'Enter')
        Invoke-Main | Should -Be 0
        Exists (P $app 'dist' 'x.bin') | Should -BeTrue
        Exists (P $app 'node_modules') | Should -BeFalse
        (Get-SwCleanupStats).FilesCleaned | Should -Be 1
    }

    It 'keeps an artifact without Git when a repository was made between the search and the answer' {
        if (-not $script:HasGit) { Set-ItResult -Skipped -Because 'git is not installed'; return }
        $app = New-Project (P $script:Base 'app') -Folders @('build') -BuildScript
        Set-AgeAll $script:Base
        $script:TrackFolder = $app
        Mock Read-Host {
            $script:Questions++
            & git -C $script:TrackFolder init -q 2>&1 | Out-Null
            'y'
        }
        Add-Keys @('Right', 'Down', 'Space', 'Enter')
        Invoke-Main | Should -Be 0
        $script:Questions | Should -Be 1
        Exists (P $app 'build' 'x.bin') | Should -BeTrue
        @($script:RemoveCalls).Count | Should -Be 1
    }
}

Describe 'Purge runs that must never remove anything' {
    BeforeEach {
        Initialize-Case
        $script:App = New-Project (P $script:Base 'app') -Folders @('node_modules', 'dist') -BuildScript
        Set-AgeAll $script:Base
        Mock Remove-SwItem { $script:RemoveCalls.Add([string]$Path); throw 'Remove-SwItem must not run here' }
        Mock Remove-SwItems { throw 'Remove-SwItems must not run here' }
        Mock Clear-SwDirectoryContents { throw 'Clear-SwDirectoryContents must not run here' }
        Mock Remove-Item { throw 'Remove-Item must not run here' }
        Add-Keys @('a', 'Enter')
    }
    AfterEach { Stop-Case }

    It 'removes nothing for --dry-run, reads no key, asks nothing and gives 0' {
        Invoke-Main -DryRun | Should -Be 0
        Exists (P $script:App 'node_modules' 'x.bin') | Should -BeTrue
        Exists (P $script:App 'dist' 'x.bin') | Should -BeTrue
        $script:KeyReads | Should -Be 0
        $script:Questions | Should -Be 0
        @($script:RemoveCalls).Count | Should -Be 0
    }

    It 'removes nothing for a run with SWEEPR_DRY_RUN set, and gives 0' {
        [System.Environment]::SetEnvironmentVariable('SWEEPR_DRY_RUN', 'true')
        Invoke-Main | Should -Be 0
        Exists (P $script:App 'node_modules' 'x.bin') | Should -BeTrue
        $script:KeyReads | Should -Be 0
        @($script:RemoveCalls).Count | Should -Be 0
    }

    It 'removes nothing without an interactive console, reads no key, asks nothing and gives 1' {
        $script:Interactive = $false
        Invoke-Main | Should -Be 1
        Exists (P $script:App 'node_modules' 'x.bin') | Should -BeTrue
        $script:KeyReads | Should -Be 0
        $script:Questions | Should -Be 0
        @($script:RemoveCalls).Count | Should -Be 0
        Test-SwDryRunMode | Should -BeTrue
        [System.Environment]::GetEnvironmentVariable('SWEEPR_DRY_RUN') | Should -Be '1'
    }

    It 'removes nothing without an interactive console also when nothing deletable is found, and gives 1' {
        $script:DefaultSearchPaths = @((New-Dir (P $script:Work 'empty')))
        $script:Interactive = $false
        Invoke-Main | Should -Be 1
        @($script:RemoveCalls).Count | Should -Be 0
    }

    It 'removes nothing for --list, reads no key, asks nothing and gives 0' {
        Invoke-Main -List | Should -Be 0
        Exists (P $script:App 'node_modules' 'x.bin') | Should -BeTrue
        $script:KeyReads | Should -Be 0
        $script:Questions | Should -Be 0
    }

    It 'removes nothing for --list without a console and with JSON output, and gives 0' {
        $script:Interactive = $false
        $script:AsJson = $true
        Invoke-Main -List | Should -Be 0
        Exists (P $script:App 'node_modules' 'x.bin') | Should -BeTrue
        $script:SwPurgeListJson | Should -Not -BeNullOrEmpty
    }
}

Describe 'The JSON of --list for a real search' {
    BeforeEach {
        Initialize-Case
        $script:AsJson = $true
        # old: a monorepo without Git; its package web is an inner project. fresh: changed today.
        $script:Mono = New-Project (P $script:Base 'mono') -Folders @('node_modules', 'dist', '.venv') -BuildScript
        $script:Web = New-Project (P $script:Mono 'packages' 'web') -Folders @('node_modules')
        $script:Fresh = New-Project (P $script:Base 'fresh') -Folders @('node_modules')
        Set-AgeAll $script:Base
        $null = New-Text (P $script:Fresh 'src' 'main.js') 'changed today'
        Invoke-Main -List | Should -Be 0
        $script:Json = [string]$script:SwPurgeListJson
        $script:Doc = $script:Json | ConvertFrom-Json
    }
    AfterEach { Stop-Case }

    It 'is one ASCII object with the keys of the root, a project and an artifact in the fixed order' {
        $script:Json.TrimStart().StartsWith('{') | Should -BeTrue
        [regex]::IsMatch($script:Json, '[^\x00-\x7F]') | Should -BeFalse
        @($script:Doc.PSObject.Properties.Name) | Should -Be @('complete', 'size_complete', 'skipped_unverified', 'unsearched_folders', 'total_bytes', 'select_all_bytes', 'roots', 'projects')
        @($script:Doc.roots[0].PSObject.Properties.Name) | Should -Be @('path', 'exists', 'searched', 'timed_out')
        foreach ($project in @($script:Doc.projects)) {
            @($project.PSObject.Properties.Name) | Should -Be @('name', 'path', 'display_path', 'marker', 'recent', 'recent_reason', 'size', 'size_bytes', 'size_complete', 'artifacts')
            foreach ($artifact in @($project.artifacts)) {
                @($artifact.PSObject.Properties.Name) | Should -Be @('name', 'path', 'relative_path', 'project_path', 'virtual_env', 'no_git', 'size', 'size_bytes', 'size_complete', 'selected_by_default')
            }
        }
    }

    It 'gives the outer project with the artifacts of the inner one, with relative paths and the project that holds each' {
        $mono = @($script:Doc.projects | Where-Object { $_.name -eq 'mono' })
        $mono.Count | Should -Be 1
        @($script:Doc.projects | Where-Object { $_.name -eq 'web' }).Count | Should -Be 0
        $relative = @($mono[0].artifacts | ForEach-Object { $_.relative_path })
        $relative | Should -Be @('.venv', 'dist', 'node_modules', (@('packages', 'web', 'node_modules') -join $script:Sep))
        $inner = @($mono[0].artifacts | Where-Object { $_.relative_path -eq (@('packages', 'web', 'node_modules') -join $script:Sep) })[0]
        $inner.project_path | Should -Be $script:Web
        $inner.path | Should -Be (P $script:Web 'node_modules')
        $mono[0].marker | Should -Be 'package.json'
    }

    It 'leaves the virtual environment, the artifacts without Git and the recent project out of select all, and sums right' {
        $all = New-Object System.Collections.Generic.List[object]
        foreach ($project in @($script:Doc.projects)) { foreach ($artifact in @($project.artifacts)) { $all.Add([pscustomobject]@{ Project = $project; Artifact = $artifact }) } }
        $total = [long]0
        $selected = [long]0
        foreach ($entry in $all) {
            $artifact = $entry.Artifact
            $expected = (-not $artifact.virtual_env) -and (-not $artifact.no_git) -and (-not $entry.Project.recent)
            $artifact.selected_by_default | Should -Be $expected -Because $artifact.path
            $total += [long]$artifact.size_bytes
            if ($artifact.selected_by_default) { $selected += [long]$artifact.size_bytes }
        }
        $script:Doc.total_bytes | Should -Be $total
        $script:Doc.select_all_bytes | Should -Be $selected
        $fresh = @($script:Doc.projects | Where-Object { $_.name -eq 'fresh' })[0]
        $fresh.recent | Should -BeTrue
        $fresh.recent_reason | Should -Be 'changed'
        $mono = @($script:Doc.projects | Where-Object { $_.name -eq 'mono' })[0]
        $mono.recent | Should -BeFalse
        $mono.recent_reason | Should -BeNullOrEmpty
        @($mono.artifacts | Where-Object { $_.name -eq 'dist' })[0].no_git | Should -BeTrue
        @($mono.artifacts | Where-Object { $_.name -eq '.venv' })[0].virtual_env | Should -BeTrue
        @($mono.artifacts | Where-Object { $_.relative_path -eq 'node_modules' })[0].selected_by_default | Should -BeTrue
    }

    It 'writes numbers as numbers and flags as true and false' {
        $script:Json | Should -Match '"total_bytes":\d+'
        $script:Json | Should -Match '"complete":(true|false)'
        $script:Json | Should -Not -Match '"size_bytes":"'
        $script:Json | Should -Not -Match '"selected_by_default":"'
    }
}

Describe 'A search folder and the projects below it' {
    BeforeEach { Initialize-Case }
    AfterEach { Stop-Case }

    It 'keeps the packages of a search folder that is itself a repository as projects of their own' {
        if (-not $script:HasGit) { Set-ItResult -Skipped -Because 'git is not installed'; return }
        $mono = New-Project (P $script:Base 'mono') -Folders @('node_modules')
        $web = New-Project (P $mono 'packages' 'web') -Folders @('node_modules')
        New-TestRepo $mono @('node_modules/')
        Set-AgeAll $script:Base
        $asRoot = Get-SwPurgePreview -SearchPaths @($mono)
        @($asRoot.Projects | ForEach-Object Path | Sort-Object) | Should -Be @(@($mono, $web) | Sort-Object)
        foreach ($project in @($asRoot.Projects)) { @($project.Artifacts).Count | Should -Be 1 }
        # Positive control: below a search folder the same monorepo is one outer project with both artifacts.
        $below = Get-SwPurgePreview -SearchPaths @($script:Base)
        @($below.Projects).Count | Should -Be 1
        $below.Projects[0].Path | Should -Be $mono
        @($below.Projects[0].Artifacts | ForEach-Object RelativePath) | Should -Be @('node_modules', (@('packages', 'web', 'node_modules') -join $script:Sep))
    }

    It 'does not group the repositories below a search folder that holds a stray project file' {
        $null = New-Text (P $script:Base 'package.json') '{}'
        $a = New-Project (P $script:Base 'a') -Folders @('node_modules')
        $b = New-Project (P $script:Base 'b') -Folders @('node_modules')
        Set-AgeAll $script:Base
        $preview = Get-SwPurgePreview -SearchPaths @($script:Base)
        @($preview.Projects | ForEach-Object Path | Sort-Object) | Should -Be @(@($a, $b) | Sort-Object)
    }
}

Describe 'The guard of an artifact' {
    BeforeEach {
        Initialize-Case
        $script:App = New-Project (P $script:Base 'app') -Folders @('node_modules')
        Set-AgeAll $script:Base
        $preview = Get-SwPurgePreview -SearchPaths @($script:Base)
        $script:Artifact = @($preview.Projects[0].Artifacts)[0]
        $table = New-Object System.Collections.Hashtable ([System.StringComparer]::OrdinalIgnoreCase)
        $table[$script:Artifact.Path] = $script:Artifact
        $script:SwPurgeGuardArtifacts = $table
    }
    AfterEach { $script:SwPurgeGuardArtifacts = $null; Stop-Case }

    It 'gives true for the exact path of the artifact (positive control)' {
        $answer = @(Test-SwPurgeGuard -Path $script:Artifact.Path)
        $answer.Count | Should -Be 1
        $answer[0] | Should -BeOfType [bool]
        $answer[0] | Should -BeTrue
    }

    It 'refuses another spelling of the artifact path: <Label>' -ForEach @(
        @{ Label = 'a closing separator'; Kind = 'trailing' }
        @{ Label = 'a dot segment'; Kind = 'dot' }
        @{ Label = 'the parent folder'; Kind = 'parent' }
        @{ Label = 'a sibling with the same name'; Kind = 'sibling' }
    ) {
        switch ($Kind) {
            'trailing' { $path = $script:Artifact.Path + $script:Sep }
            'dot' { $path = P $script:App '.' 'node_modules' }
            'parent' { $path = $script:App }
            'sibling' {
                $other = New-Project (P $script:Base 'other') -Folders @('node_modules')
                $path = P $other 'node_modules'
            }
        }
        $answer = @(Test-SwPurgeGuard -Path $path)
        $answer.Count | Should -Be 1
        $answer[0] | Should -BeOfType [bool]
        $answer[0] | Should -BeFalse
    }

    It 'refuses the artifact when its project file was replaced by a folder of the same name' {
        [System.IO.File]::Delete((P $script:App 'package.json'))
        $null = New-Dir (P $script:App 'package.json')
        Test-SwPurgeGuard -Path $script:Artifact.Path | Should -BeFalse
    }

    It 'refuses the artifact when a project of another version control system holds it now' {
        $null = New-Dir (P $script:App '.hg')
        Test-SwPurgeGuard -Path $script:Artifact.Path | Should -BeFalse
    }
}
