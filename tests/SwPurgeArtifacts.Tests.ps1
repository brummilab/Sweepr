# Sweepr - tests for the artifacts the purge preview offers: the list of names and the proof each name needs
# (node_modules, .next, target, bin and obj, .gradle, build and dist, virtual environments), the checks before a
# candidate is offered (link, identity, protection, whitelist), the content check of an artifact (nested
# repositories, links inside, a walk that fails or runs out of time) and the size with its limit.
#
# The rule numbers in the test names (PU-, S-) number the rules and the safety invariants of the purge
# command's behavior; each rule and invariant has at least one test. The other purge test files are
# SwPurgeLoad, SwPurgeMain, SwPurgeRoots, SwPurgeSearch, SwPurgeGit, SwPurgeList, SwPurgeSelect and
# SwPurgeRemove.
#
# Interface pinned here (lib\clean\projects.ps1): Get-SwPurgePreview -SearchPaths -MaxSizeFiles; artifacts carry
# Name Path Type Language SizeBytes SizeComplete RelativePath ProjectPath VirtualEnv NoGit SelectedByDefault;
# the object carries SkippedUnverified, Complete, WhitelistUnreadable; the content walk is Get-SwTreeItems -Path.
#
# Seams used with Mock: Get-SwPurgeDriveType (Fixed), Test-SwPurgePlainFile, Get-SwPurgeReparseKind,
# Get-SwTreeItems, Get-SwWhitelistState, Test-SwProtectedPath, Test-SwSafePath, Get-SwPathSnapshot and
# Test-SwPathSnapshot (substitute objects), the writers of the log module. Projects here lie in no repository
# (the tree of the test drive has none), so Name and proof decide, as the rules say for that case.
#
# Platform notes:
#   - Paths are built from $TestDrive with the separator of the host. A folder name that differs only in letter
#     case or holds unusual letters is made where the host allows it.
#   - A junction in a folder tree, a cloud placeholder and a real symbolic link need Windows or a link right: marked [W]
#     where they cannot be made on any host.
#   - Tests marked [W] need real Windows. They are meant to fail on Linux and belong in
#     tests/linux-known-failures.txt.
#   - Non-ASCII text is built from code points, so this file stays ASCII.

BeforeDiscovery {
    # Case, files of the project (the first holds the project marker), text of files by name, artifact folders to make,
    # artifact names that must be offered.
    $script:EvidenceCases = @(
        @{ Case = 'node_modules needs no proof'; Files = @('package.json'); Texts = @{}; Folders = @('node_modules'); Expect = @('node_modules') }
        @{ Case = '.next needs no proof'; Files = @('package.json'); Texts = @{}; Folders = @('.next'); Expect = @('.next') }
        @{ Case = '.nuxt needs no proof'; Files = @('package.json'); Texts = @{}; Folders = @('.nuxt'); Expect = @('.nuxt') }
        @{ Case = '.turbo needs no proof'; Files = @('package.json'); Texts = @{}; Folders = @('.turbo'); Expect = @('.turbo') }
        @{ Case = '.parcel-cache needs no proof'; Files = @('package.json'); Texts = @{}; Folders = @('.parcel-cache'); Expect = @('.parcel-cache') }
        @{ Case = '__pycache__ needs no proof'; Files = @('requirements.txt'); Texts = @{}; Folders = @('__pycache__'); Expect = @('__pycache__') }
        @{ Case = '.pytest_cache needs no proof'; Files = @('requirements.txt'); Texts = @{}; Folders = @('.pytest_cache'); Expect = @('.pytest_cache') }
        @{ Case = 'target with Cargo.toml'; Files = @('Cargo.toml'); Texts = @{}; Folders = @('target'); Expect = @('target') }
        @{ Case = 'target with pom.xml'; Files = @('pom.xml'); Texts = @{}; Folders = @('target'); Expect = @('target') }
        @{ Case = 'target in a node project is not offered'; Files = @('package.json'); Texts = @{}; Folders = @('target'); Expect = @() }
        @{ Case = 'bin and obj with a csproj'; Files = @('app.csproj'); Texts = @{}; Folders = @('bin', 'obj'); Expect = @('bin', 'obj') }
        @{ Case = 'bin with an fsproj'; Files = @('app.fsproj'); Texts = @{}; Folders = @('bin'); Expect = @('bin') }
        @{ Case = 'obj with a vbproj'; Files = @('app.vbproj'); Texts = @{}; Folders = @('obj'); Expect = @('obj') }
        @{ Case = 'bin and obj in a Go project are not offered'; Files = @('go.mod'); Texts = @{}; Folders = @('bin', 'obj'); Expect = @() }
        @{ Case = 'bin with only an sln is not offered'; Files = @('app.sln'); Texts = @{}; Folders = @('bin'); Expect = @() }
        @{ Case = '.gradle with build.gradle'; Files = @('build.gradle'); Texts = @{}; Folders = @('.gradle'); Expect = @('.gradle') }
        @{ Case = '.gradle with build.gradle.kts'; Files = @('build.gradle.kts'); Texts = @{}; Folders = @('.gradle'); Expect = @('.gradle') }
        @{ Case = '.gradle with settings.gradle.kts in a node project'; Files = @('package.json', 'settings.gradle.kts'); Texts = @{}; Folders = @('.gradle'); Expect = @('.gradle') }
        @{ Case = '.gradle with settings.gradle in a node project'; Files = @('package.json', 'settings.gradle'); Texts = @{}; Folders = @('.gradle'); Expect = @('.gradle') }
        @{ Case = '.gradle in a node project without a gradle file is not offered'; Files = @('package.json'); Texts = @{}; Folders = @('.gradle'); Expect = @() }
        @{ Case = 'build with build.gradle'; Files = @('build.gradle'); Texts = @{}; Folders = @('build', 'dist'); Expect = @('build') }
        @{ Case = 'build with build.gradle.kts'; Files = @('build.gradle.kts'); Texts = @{}; Folders = @('build', 'dist'); Expect = @('build') }
        @{ Case = 'build and dist with setup.py'; Files = @('requirements.txt', 'setup.py'); Texts = @{}; Folders = @('build', 'dist'); Expect = @('build', 'dist') }
        @{ Case = 'build and dist with a build-system section'; Files = @('pyproject.toml'); Texts = @{ 'pyproject.toml' = "[project]`nname = 'x'`n`n[build-system]`nrequires = []`n" }; Folders = @('build', 'dist'); Expect = @('build', 'dist') }
        @{ Case = 'build and dist with an indented build-system section'; Files = @('pyproject.toml'); Texts = @{ 'pyproject.toml' = "[project]`n  [build-system]`nrequires = []`n" }; Folders = @('build', 'dist'); Expect = @('build', 'dist') }
        @{ Case = 'build and dist with pyproject.toml without a build-system section are not offered'; Files = @('pyproject.toml'); Texts = @{ 'pyproject.toml' = "[project]`nname = 'x'`n" }; Folders = @('build', 'dist'); Expect = @() }
        @{ Case = 'build and dist with a build-system section only in a comment are not offered'; Files = @('pyproject.toml'); Texts = @{ 'pyproject.toml' = "# [build-system]`nname = '[build-system]'`n" }; Folders = @('build', 'dist'); Expect = @() }
        @{ Case = 'build only, with CMakeLists.txt in a project of another file'; Files = @('requirements.txt', 'CMakeLists.txt'); Texts = @{}; Folders = @('build', 'dist'); Expect = @('build') }
        @{ Case = 'build and dist with a build script in package.json'; Files = @('package.json'); Texts = @{ 'package.json' = '{"scripts":{"build":"vite build"}}' }; Folders = @('build', 'dist'); Expect = @('build', 'dist') }
        @{ Case = 'build and dist with an empty build script are not offered'; Files = @('package.json'); Texts = @{ 'package.json' = '{"scripts":{"build":""}}' }; Folders = @('build', 'dist'); Expect = @() }
        @{ Case = 'build and dist with a build script that is no text are not offered'; Files = @('package.json'); Texts = @{ 'package.json' = '{"scripts":{"build":123}}' }; Folders = @('build', 'dist'); Expect = @() }
        @{ Case = 'build and dist with a package.json without scripts are not offered'; Files = @('package.json'); Texts = @{ 'package.json' = '{"name":"x"}' }; Folders = @('build', 'dist'); Expect = @() }
        @{ Case = 'build and dist with invalid JSON are not offered'; Files = @('package.json'); Texts = @{ 'package.json' = '{"scripts":{"build":"x"' }; Folders = @('build', 'dist'); Expect = @() }
        @{ Case = 'vendor in a Go project is not offered'; Files = @('go.mod'); Texts = @{}; Folders = @('vendor'); Expect = @() }
        @{ Case = 'vendor in a PHP project is not offered'; Files = @('composer.json'); Texts = @{}; Folders = @('vendor'); Expect = @() }
        @{ Case = '.idea is never offered'; Files = @('package.json'); Texts = @{}; Folders = @('.idea'); Expect = @() }
    )
    # Artifact name, project files, expected language.
    $script:Languages = @(
        @{ Name = 'node_modules'; Files = @('package.json'); Language = 'JavaScript/Node.js' }
        @{ Name = '.next'; Files = @('package.json'); Language = 'Next.js' }
        @{ Name = '.nuxt'; Files = @('package.json'); Language = 'Nuxt.js' }
        @{ Name = '.turbo'; Files = @('package.json'); Language = 'Turborepo' }
        @{ Name = '.parcel-cache'; Files = @('package.json'); Language = 'Parcel' }
        @{ Name = '__pycache__'; Files = @('requirements.txt'); Language = 'Python' }
        @{ Name = '.pytest_cache'; Files = @('requirements.txt'); Language = 'Python' }
        @{ Name = 'target'; Files = @('Cargo.toml'); Language = 'Rust/Java' }
        @{ Name = 'bin'; Files = @('app.csproj'); Language = '.NET' }
        @{ Name = 'obj'; Files = @('app.csproj'); Language = '.NET' }
        @{ Name = '.gradle'; Files = @('build.gradle'); Language = 'Java/Gradle' }
        @{ Name = 'build'; Files = @('build.gradle'); Language = 'General' }
    )
    # Names that are no candidate: wrong letters (dotless i, long s, accents), a name that only looks like the right one.
    $script:LookalikeFolders = @(
        @{ Case = 'dotless i in bin'; Name = ('b' + [char]0x131 + 'n'); Files = @('app.csproj') }
        @{ Case = 'dotless i in dist'; Name = ('d' + [char]0x131 + 'st'); Files = @('requirements.txt', 'setup.py') }
        @{ Case = 'long s in node_modules'; Name = ('node_module' + [char]0x17F); Files = @('package.json') }
        @{ Case = 'accent in node_modules'; Name = ('node_m' + [char]0xF6 + 'dules'); Files = @('package.json') }
        @{ Case = 'a longer name'; Name = 'node_modules2'; Files = @('package.json') }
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
    # A project with the given files (texts by name override the default text) and artifact folders.
    function script:New-CaseProject([string]$Name, [string[]]$Files, [hashtable]$Texts, [string[]]$Folders) {
        $project = New-Project $script:Base $Name -Files $Files -Folders $Folders
        foreach ($key in @($Texts.Keys)) { $null = New-Text (P $project $key) ([string]$Texts[$key]) }
        $project
    }
    function script:New-FakeLinkItem([string]$Path, [bool]$Folder) {
        $attributes = [System.IO.FileAttributes]::ReparsePoint
        if ($Folder) { $attributes = $attributes -bor [System.IO.FileAttributes]::Directory }
        [pscustomobject]@{ Name = [System.IO.Path]::GetFileName($Path); FullName = $Path; Attributes = $attributes; PSIsContainer = $Folder; Length = [long]0 }
    }
}

AfterAll {
    Clear-TestLinks
    Restore-State $script:RootState
    Restore-Env $script:RootEnv
    [System.Environment]::CurrentDirectory = $script:RootDirectory
}

# ============================================================================
# The list of names and the proof each name needs (PU-14)
# ============================================================================

Describe 'artifact names and proofs' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-14 offers the right folders: <Case>' -ForEach $script:EvidenceCases {
        $null = New-CaseProject 'proj' $Files $Texts $Folders
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @($Expect | Sort-Object)
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-14 gives the language of <Name> as <Language>' -ForEach $script:Languages {
        $null = New-CaseProject 'proj' $Files @{} @($Name)
        $result = Get-Preview @($script:Base)
        $artifact = Find-Artifact $result $Name
        $artifact | Should -Not -BeNullOrEmpty
        $artifact.Language | Should -BeExactly $Language
        $artifact.Type | Should -BeExactly 'Directory'
    }

    It 'PU-14 offers a Node project with .idea, bin, obj, vendor, target, build, dist and node_modules only node_modules' {
        $null = New-Project $script:Base 'proj' -Folders @('.idea', 'bin', 'obj', 'vendor', 'target', 'build', 'dist', 'node_modules')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
    }

    It 'PU-14 never offers a file, a log file or a file named like an artifact' {
        $project = New-Project $script:Base 'proj' -Folders @()
        $null = New-File (P $project 'debug.log') 20
        $null = New-File (P $project 'node_modules') 20
        $null = New-File (P $project 'npm-debug.log') 20
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-14 offers a folder with the spelling it has on the disk, and ignores the letter case of ASCII letters' {
        $null = New-Project $script:Base 'proj' -Folders @('Node_Modules')
        $result = Get-Preview @($script:Base)
        $artifact = Find-Artifact $result 'Node_Modules'
        $artifact | Should -Not -BeNullOrEmpty
        $artifact.Name | Should -BeExactly 'Node_Modules'
        $artifact.Path | Should -Be (P $script:Base 'proj' 'Node_Modules')
    }

    It 'PU-14 S-10 compares ordinally, so no candidate comes from a name with another letter (<Case>)' -ForEach $script:LookalikeFolders {
        $project = New-Project $script:Base 'proj' -Files $Files -Folders @()
        $folder = P $project $Name
        try { $null = New-File (P $folder 'x.js') 4 }
        catch { Set-ItResult -Skipped -Because 'this host does not allow that folder name'; return }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-14 offers a node_modules folder with a name written in capital letters' {
        $null = New-Project $script:Base 'proj' -Folders @('NODE_MODULES')
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('NODE_MODULES')
    }

    It 'PU-14 reads package.json up to 1 MiB: a build script in a larger file gives no proof, in a smaller one it does' {
        $project = New-Project $script:Base 'big' -Folders @('build')
        $padding = 'a' * 1200000
        $null = New-Text (P $project 'package.json') ('{"pad":"' + $padding + '","scripts":{"build":"x"}}')
        $small = New-Project $script:Base 'small' -Folders @('build')
        $null = New-Text (P $small 'package.json') ('{"pad":"' + ('a' * 400000) + '","scripts":{"build":"x"}}')
        $result = Get-Preview @($script:Base)
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('small')
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-14 S-23 gives no proof from a file that is not an ordinary file, and counts nothing for it' {
        $null = New-CaseProject 'proj' @('requirements.txt', 'setup.py') @{} @('build', 'dist')
        Mock Test-SwPurgePlainFile { -not $Path.EndsWith('setup.py', [System.StringComparison]::OrdinalIgnoreCase) }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-14 S-10 offers only a folder of a fixed name that lies directly in the project folder, never the project, a file, .git, .idea or vendor' {
        $project = New-Project $script:Base 'proj' -Files @('package.json', 'app.csproj') -Folders @('node_modules', 'bin', '.idea', 'vendor', 'src')
        $null = New-File (P $project 'src' 'node_modules' 'x.js') 4
        $result = Get-Preview @($script:Base)
        $names = @('node_modules', '.next', '.nuxt', '.turbo', '.parcel-cache', '__pycache__', '.pytest_cache', '.venv', 'venv', 'target', 'bin', 'obj', '.gradle', 'build', 'dist')
        foreach ($artifact in @(Get-Artifacts $result)) {
            $names | Should -Contain $artifact.Name
            (Fold ([System.IO.Path]::GetDirectoryName($artifact.Path))) | Should -Be (Fold $artifact.ProjectPath)
            $artifact.Path | Should -Not -Be $project
        }
        @(Get-OfferedNames $result) | Should -Be @('bin', 'node_modules')
    }
}

# ============================================================================
# Virtual environments (PU-15)
# ============================================================================

Describe 'virtual environments' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-15 offers <Name> with pyvenv.cfg as a virtual environment that "select all" leaves out' -ForEach @(
        @{ Name = '.venv' }
        @{ Name = 'venv' }
    ) {
        $null = New-Project $script:Base 'proj' -Files @('requirements.txt') -Folders @($Name)
        $result = Get-Preview @($script:Base)
        $artifact = Find-Artifact $result $Name
        $artifact | Should -Not -BeNullOrEmpty
        $artifact.VirtualEnv | Should -BeTrue
        $artifact.SelectedByDefault | Should -BeFalse
        $artifact.NoGit | Should -BeFalse
        $artifact.Language | Should -BeExactly 'Python'
        $result.SelectAllBytes | Should -Be 0
        $result.Projects[0].TotalBytes | Should -Be $artifact.SizeBytes
    }

    It 'PU-15 does not offer <Name> without pyvenv.cfg (a folder made by hand, a conda environment)' -ForEach @(
        @{ Name = '.venv' }
        @{ Name = 'venv' }
    ) {
        $project = New-Project $script:Base 'proj' -Files @('requirements.txt') -Folders @()
        $null = New-File (P $project $Name 'bin' 'python') 4
        $null = New-Dir (P $project $Name 'conda-meta')
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-15 S-23 does not offer an environment whose pyvenv.cfg is not an ordinary file' {
        $null = New-Project $script:Base 'proj' -Files @('requirements.txt') -Folders @('venv')
        Mock Test-SwPurgePlainFile { -not $Path.EndsWith('pyvenv.cfg', [System.StringComparison]::OrdinalIgnoreCase) }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-15 does not offer an environment whose pyvenv.cfg is a folder' {
        $project = New-Project $script:Base 'proj' -Files @('requirements.txt') -Folders @()
        $null = New-File (P $project 'venv' 'pyvenv.cfg' 'x') 4
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-15 keeps the environment in the size of the project and out of SelectAllBytes, and offers it next to node_modules' {
        $null = New-Project $script:Base 'both' -Files @('package.json', 'requirements.txt') -Folders @('node_modules', '.venv') -Bytes 100
        $result = Get-Preview @($script:Base)
        $node = Find-Artifact $result 'node_modules'
        $venv = Find-Artifact $result '.venv'
        $result.Projects[0].TotalBytes | Should -Be ($node.SizeBytes + $venv.SizeBytes)
        $result.SelectAllBytes | Should -Be $node.SizeBytes
    }
}

# ============================================================================
# Offering: link, identity, protection, whitelist (PU-16)
# ============================================================================

Describe 'what stops a candidate before it is offered' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-16 S-7 does not offer a candidate that is a link, and does not count it as not checked' {
        $project = New-Project $script:Base 'proj' -Folders @()
        $target = New-Dir (P $script:Work 'shared-store')
        $null = New-File (P $target 'keep.txt') 4
        if (-not (New-TestLink (P $project 'node_modules') $target)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-16 S-8 does not offer a candidate that has no file identity, silently' {
        $project = New-Project $script:Base 'proj' -Folders @('node_modules', '__pycache__')
        $script:FakeNoIdentity.Add((P $project 'node_modules'))
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('__pycache__')
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-16 S-8 takes the identity for the Snapshot of the artifact, asked for without -AllowLeafLink' {
        $null = New-Project $script:Base 'proj'
        $result = Get-Preview @($script:Base)
        $path = $result.Projects[0].Artifacts[0].Path
        @($script:SnapshotCalls | Where-Object { (Fold $_.Path) -eq (Fold $path) -and -not $_.AllowLeafLink }).Count | Should -BeGreaterThan 0
        (Fold ([string]$result.Projects[0].Artifacts[0].Snapshot.Path)) | Should -Be (Fold $path)
    }

    It 'PU-16 S-9 [W] does not offer what the whitelist names: a line with the project folder keeps all its artifacts, the other project stays' {
        Assert-Windows
        $kept = New-Project $script:Base 'kept'
        $null = New-Project $script:Base 'other'
        Set-Whitelist @($kept)
        $result = Get-Preview @($script:Base)
        @($result.Projects | ForEach-Object { $_.Name }) | Should -Be @('other')
        $result.SkippedUnverified | Should -Be 0
        $result.WhitelistUnreadable | Should -BeFalse
    }

    It 'PU-16 S-9 does not offer a candidate the whitelist names by its own path' {
        $project = New-Project $script:Base 'proj' -Folders @('node_modules', '__pycache__')
        Set-Whitelist @((P $project 'node_modules'))
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('__pycache__')
    }

    It 'PU-16 S-9 does not offer what the protected list names, however the search folder was reached' {
        $null = New-Project $script:Base 'proj'
        $script:ProtectedPaths = @($script:Base)
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
    }

    It 'PU-16 does not offer a candidate Test-SwSafePath refuses, and does not count it' {
        $project = New-Project $script:Base 'proj' -Folders @('node_modules', '__pycache__')
        $script:RefusedPath = P $project '__pycache__'
        Mock Test-SwSafePath { (Fold $Path) -ne (Fold $script:RefusedPath) }
        $result = Get-Preview @($script:Base)
        @(Get-OfferedNames $result) | Should -Be @('node_modules')
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-16 S-9 offers nothing and says so when the whitelist cannot be read: WhitelistUnreadable true, Complete false' {
        $null = New-Project $script:Base 'proj'
        Mock Get-SwWhitelistState { @{ KeepAll = $true; Rows = [System.Collections.Generic.List[object]]::new() } }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.WhitelistUnreadable | Should -BeTrue
        $result.Complete | Should -BeFalse
    }

    It 'PU-16 S-11 offers nothing when the whitelist file is a folder (real state), and says so' {
        $null = New-Project $script:Base 'proj'
        $null = New-Dir $script:Config.WhitelistFile
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.WhitelistUnreadable | Should -BeTrue
        $result.Complete | Should -BeFalse
    }

    It 'PU-16 tells the preview is whole when the whitelist is readable: WhitelistUnreadable false' {
        $null = New-Project $script:Base 'proj'
        $result = Get-Preview @($script:Base)
        $result.WhitelistUnreadable | Should -BeFalse
        $result.Complete | Should -BeTrue
    }

    It 'PU-16 S-7 [W] does not offer a node_modules that is a junction, and does not count it' {
        Assert-Windows
        $project = New-Project $script:Base 'proj' -Folders @()
        $target = New-Dir (P $script:Work 'shared-store')
        $null = New-File (P $target 'keep.txt') 4
        $junction = P $project 'node_modules'
        [void](New-Item -ItemType Junction -Path $junction -Target $target)
        $script:Links.Add($junction)
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }
}

# ============================================================================
# The content check (PU-21)
# ============================================================================

Describe 'the content check of a candidate' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-21 S-5 does not offer an artifact with a folder .git anywhere inside, and does not count it' {
        $project = New-Project $script:Base 'proj'
        $null = New-File (P $project 'node_modules' 'child' '.git' 'HEAD') 4
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-21 S-5 does not offer an artifact with a file .git anywhere inside, also written in capital letters' -ForEach @(
        @{ Name = '.git' }
        @{ Name = '.GIT' }
    ) {
        $project = New-Project $script:Base 'proj'
        $null = New-File (P $project 'node_modules' 'a' 'b' 'c' $Name) 4
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-21 offers the artifact when no .git lies inside (positive control)' {
        $project = New-Project $script:Base 'proj'
        $null = New-File (P $project 'node_modules' 'child' 'index.js') 4
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 1
    }

    It 'PU-21 does not offer an artifact whose walk throws, and counts it as not checked with Complete false' {
        $null = New-Project $script:Base 'proj'
        Mock Get-SwTreeItems { throw 'walk failure' }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 1
        $result.Complete | Should -BeFalse
        $result.Roots[0].TimedOut | Should -BeFalse
    }

    It 'PU-21 with a walk budget of 0 offers nothing, counts every candidate, and leaves TimedOut false' {
        $null = New-Project $script:Base 'proj' -Folders @('node_modules', '__pycache__')
        $script:SwWalkBudgetSeconds = 0
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 2
        $result.Roots[0].TimedOut | Should -BeFalse
        $result.Complete | Should -BeFalse
    }

    It 'PU-21 walks each candidate once, with its own path and without -SkipUnreadable' {
        $project = New-Project $script:Base 'proj' -Folders @('node_modules', '__pycache__')
        $script:Walks = [System.Collections.Generic.List[object]]::new()
        Mock Get-SwTreeItems { $script:Walks.Add([pscustomobject]@{ Path = $Path; Skip = [bool]$SkipUnreadable }); @() }
        $null = Get-Preview @($script:Base)
        $script:Walks.Count | Should -Be 2
        @($script:Walks | ForEach-Object { Fold $_.Path } | Sort-Object) | Should -Be @((Fold (P $project '__pycache__')), (Fold (P $project 'node_modules')))
        @($script:Walks | Where-Object { $_.Skip }).Count | Should -Be 0
    }

    It 'PU-21 walks a candidate that is dropped afterwards because of a .git inside (the walk comes first)' {
        $project = New-Project $script:Base 'proj'
        $null = New-File (P $project 'node_modules' 'child' '.git' 'HEAD') 4
        $script:Walks = 0
        Mock Get-SwTreeItems { $script:Walks++; @(New-Object System.IO.DirectoryInfo (P $project 'node_modules' 'child' '.git')) }
        $result = Get-Preview @($script:Base)
        $script:Walks | Should -Be 1
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-21 does not walk a candidate that an earlier check refused' {
        $project = New-Project $script:Base 'proj' -Folders @('node_modules', '__pycache__')
        $script:FakeNoIdentity.Add((P $project 'node_modules'))
        $script:Walks = [System.Collections.Generic.List[string]]::new()
        Mock Get-SwTreeItems { $script:Walks.Add([string]$Path); @() }
        $null = Get-Preview @($script:Base)
        $script:Walks.Count | Should -Be 1
        (Fold $script:Walks[0]) | Should -Be (Fold (P $project '__pycache__'))
    }

    It 'PU-21 S-7 does not offer an artifact with a link of another kind than a junction inside, and counts it as not checked' {
        $project = New-Project $script:Base 'proj'
        $script:FakeLink = P $project 'node_modules' 'dep'
        Mock Get-SwTreeItems { New-FakeLinkItem $script:FakeLink $true }
        Mock Get-SwPurgeReparseKind { 'other' }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 1
        $result.Complete | Should -BeFalse
    }

    It 'PU-21 offers an artifact with a junction inside, which is listed and never entered (the way pnpm builds node_modules)' {
        $project = New-Project $script:Base 'proj'
        $script:FakeLink = P $project 'node_modules' 'dep'
        Mock Get-SwTreeItems { New-FakeLinkItem $script:FakeLink $true }
        Mock Get-SwPurgeReparseKind { 'junction' }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 1
        $result.SkippedUnverified | Should -Be 0
    }

    It 'PU-21 asks Get-SwPurgeReparseKind only for an entry that has the link attribute' {
        $project = New-Project $script:Base 'proj'
        $script:Kinds = 0
        Mock Get-SwPurgeReparseKind { $script:Kinds++; 'other' }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 1
        $script:Kinds | Should -Be 0
    }

    It 'PU-21 S-7 does not offer an artifact that holds a real symbolic link to a file, and counts it as not checked' {
        $project = New-Project $script:Base 'proj'
        $outside = New-File (P $script:Work 'outside.txt') 4
        if (-not (New-TestLink (P $project 'node_modules' 'linked.txt') $outside)) { Set-ItResult -Skipped -Because 'a link cannot be made here'; return }
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 0
        $result.SkippedUnverified | Should -Be 1
    }

    It 'PU-21 [W] offers a node_modules that holds a junction, never enters it and counts nothing of its target' {
        Assert-Windows
        $project = New-Project $script:Base 'proj' -Bytes 100
        $target = New-Dir (P $script:Work 'store')
        $null = New-File (P $target 'big.bin') 5000
        $junction = P $project 'node_modules' 'dep'
        [void](New-Item -ItemType Junction -Path $junction -Target $target)
        $script:Links.Add($junction)
        $result = Get-Preview @($script:Base)
        @($result.Projects).Count | Should -Be 1
        $result.Projects[0].Artifacts[0].SizeBytes | Should -Be 100
        $result.SkippedUnverified | Should -Be 0
    }
}

# ============================================================================
# Size and its limit (PU-22)
# ============================================================================

Describe 'the size of an artifact' {
    BeforeEach {
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        Initialize-Case
    }
    AfterEach { Stop-Case }

    It 'PU-22 adds the lengths of the files, also in nested folders, and calls the size whole' {
        $project = New-Project $script:Base 'proj' -Folders @()
        $null = New-File (P $project 'node_modules' 'a.bin') 1000
        $null = New-File (P $project 'node_modules' 'nested' 'b.bin') 500
        $result = Get-Preview @($script:Base)
        $artifact = $result.Projects[0].Artifacts[0]
        $artifact.SizeBytes | Should -Be 1500
        $artifact.SizeComplete | Should -BeTrue
        $result.Projects[0].SizeComplete | Should -BeTrue
        $result.SizeComplete | Should -BeTrue
        $result.Complete | Should -BeTrue
    }

    It 'PU-22 counts a folder as 0: an empty artifact is offered with size 0' {
        $project = New-Project $script:Base 'proj' -Folders @()
        $null = New-Dir (P $project 'node_modules' 'empty')
        $result = Get-Preview @($script:Base)
        $result.Projects[0].Artifacts[0].SizeBytes | Should -Be 0
        $result.Projects[0].Artifacts[0].SizeComplete | Should -BeTrue
    }

    It 'PU-22 stops counting at the limit MaxSizeFiles: a part is counted, SizeComplete is false for the artifact, the project, the object, and Complete is false' {
        $project = New-Project $script:Base 'proj' -Folders @()
        for ($i = 1; $i -le 10; $i++) { $null = New-File (P $project 'node_modules' ('f' + $i + '.bin')) 100 }
        $result = Get-Preview @($script:Base) @{ MaxSizeFiles = 3 }
        $artifact = $result.Projects[0].Artifacts[0]
        $artifact.SizeBytes | Should -BeGreaterThan 0
        $artifact.SizeBytes | Should -BeLessThan 1000
        $artifact.SizeComplete | Should -BeFalse
        $result.Projects[0].SizeComplete | Should -BeFalse
        $result.SizeComplete | Should -BeFalse
        $result.Complete | Should -BeFalse
        $result.Roots[0].TimedOut | Should -BeFalse
        @($result.Projects).Count | Should -Be 1
    }

    It 'PU-22 counts everything with a limit of 50 files' {
        $project = New-Project $script:Base 'proj' -Folders @()
        for ($i = 1; $i -le 10; $i++) { $null = New-File (P $project 'node_modules' ('f' + $i + '.bin')) 100 }
        $result = Get-Preview @($script:Base) @{ MaxSizeFiles = 50 }
        $result.Projects[0].Artifacts[0].SizeBytes | Should -Be 1000
        $result.Projects[0].Artifacts[0].SizeComplete | Should -BeTrue
    }

    It 'PU-22 counts without a limit for MaxSizeFiles <Value>' -ForEach @(
        @{ Value = 0 }
        @{ Value = -1 }
    ) {
        $project = New-Project $script:Base 'proj' -Folders @()
        for ($i = 1; $i -le 10; $i++) { $null = New-File (P $project 'node_modules' ('f' + $i + '.bin')) 100 }
        $result = Get-Preview @($script:Base) @{ MaxSizeFiles = $Value }
        $result.Projects[0].Artifacts[0].SizeBytes | Should -Be 1000
        $result.Projects[0].Artifacts[0].SizeComplete | Should -BeTrue
    }

    It 'PU-22 makes the sum of the project incomplete when one of its artifacts is incomplete' {
        $project = New-Project $script:Base 'proj' -Files @('package.json', 'requirements.txt') -Folders @()
        $null = New-File (P $project 'node_modules' 'a.bin') 100
        for ($i = 1; $i -le 10; $i++) { $null = New-File (P $project '__pycache__' ('f' + $i + '.bin')) 100 }
        $result = Get-Preview @($script:Base) @{ MaxSizeFiles = 3 }
        @(Get-Artifacts $result).Count | Should -Be 2
        (Find-Artifact $result '__pycache__').SizeComplete | Should -BeFalse
        $result.Projects[0].SizeComplete | Should -BeFalse
        $result.SizeComplete | Should -BeFalse
    }

    It 'PU-22 uses a limit of 50000 files when none is given' {
        $project = New-Project $script:Base 'proj' -Folders @()
        for ($i = 1; $i -le 20; $i++) { $null = New-File (P $project 'node_modules' ('f' + $i + '.bin')) 10 }
        $result = Get-Preview @($script:Base)
        $result.Projects[0].Artifacts[0].SizeBytes | Should -Be 200
        $result.Projects[0].Artifacts[0].SizeComplete | Should -BeTrue
    }

    It 'PU-22 the size of the whole object is the sum of the sizes of the projects' {
        $null = New-Project $script:Base 'one' -Bytes 700
        $null = New-Project $script:Base 'two' -Bytes 300
        $result = Get-Preview @($script:Base)
        $result.TotalBytes | Should -Be 1000
        @($result.Projects | ForEach-Object { $_.TotalBytes }) | Should -Be @(700, 300)
    }
}
