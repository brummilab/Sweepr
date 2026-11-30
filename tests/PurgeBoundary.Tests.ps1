BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    # Dot-sourcing the command script loads its modules (lib\core and lib\clean\projects.ps1) and runs nothing.
    . (Join-Path $script:RepoRoot 'bin/purge.ps1')
    $script:OnWindows = [System.IO.Path]::DirectorySeparatorChar -eq '\'
    $script:Sep = [string][System.IO.Path]::DirectorySeparatorChar

    function New-PurgeFixture {
        param([string]$Marker = 'package.json', [string]$Content = '{}', [string[]]$Artifacts = @('node_modules'))
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root
        Set-Content -LiteralPath (Join-Path $root $Marker) -Value $Content
        foreach ($name in $Artifacts) {
            $dir = New-Item -ItemType Directory -Path (Join-Path $root $name)
            Set-Content -LiteralPath (Join-Path $dir.FullName 'payload.txt') -Value 'fixture'
        }
        return $root
    }
    # The search of the purge command for one project folder (the folder is its own search root).
    function Get-PurgeFixturePreview {
        param([string]$Root)
        Get-SwPurgePreview -SearchPaths @($Root)
    }
    # The artifacts the search offers for one project folder.
    function Find-FixtureArtifacts {
        param([string]$Root)
        $preview = Get-PurgeFixturePreview $Root
        foreach ($project in @($preview.Projects)) { foreach ($artifact in @($project.Artifacts)) { $artifact } }
    }
    # A Git repository in the folder that ignores node_modules, so an untracked node_modules is offered.
    function Initialize-FixtureRepository {
        param([string]$Root)
        & git -C $Root init -q
        Set-Content -LiteralPath (Join-Path $Root '.gitignore') -Value 'node_modules/'
    }
    # A test marked [W] needs real Windows; on another host it fails here.
    function Assert-Windows {
        if (-not $script:OnWindows) { throw 'this test needs real Windows' }
    }
}

Describe 'Purge project boundaries' {
    BeforeEach {
        Reset-SwCleanupStats
        Set-SwDryRunMode -Enabled $false
        # Test folders have no drive letter on every host: they count as a fixed local drive. The identity
        # of a path is a substitute object, as on every host other than Windows.
        Mock Get-SwPurgeDriveType { 'Fixed' }
        Mock Get-SwPathSnapshot { if ([IO.Directory]::Exists($Path) -or [IO.File]::Exists($Path)) { [pscustomobject]@{ Path = $Path } } }
        Mock Test-SwPathSnapshot { $null -ne $Snapshot -and ([IO.Directory]::Exists([string]$Snapshot.Path) -or [IO.File]::Exists([string]$Snapshot.Path)) }
    }

    AfterEach {
        Set-SwDryRunMode -Enabled $true
    }

    It 'keeps authored and unrelated generic folders in a Node project' {
        $root = New-PurgeFixture -Artifacts @('.idea', 'bin', 'obj', 'vendor', 'target', 'build', 'dist', 'node_modules')
        $names = @(Find-FixtureArtifacts $root | ForEach-Object Name)
        $names | Should -Contain 'node_modules'
        foreach ($name in @('.idea', 'bin', 'obj', 'vendor', 'target', 'build', 'dist')) { $names | Should -Not -Contain $name }
    }

    It 'keeps authored bin in an unversioned Go project' {
        $root = New-PurgeFixture -Marker 'go.mod' -Content 'module fixture' -Artifacts @('bin', 'vendor')
        $names = @(Find-FixtureArtifacts $root | ForEach-Object Name)
        $names | Should -Not -Contain 'bin'
        # vendor holds code that is checked in on purpose; it is never offered.
        $names | Should -Not -Contain 'vendor'
    }

    It 'keeps real ecosystem artifacts eligible' {
        foreach ($case in @(
                @{ Marker = 'app.csproj'; Content = '<Project />'; Names = @('bin', 'obj') },
                @{ Marker = 'Cargo.toml'; Content = '[package]'; Names = @('target') },
                @{ Marker = 'pom.xml'; Content = '<project />'; Names = @('target') },
                @{ Marker = 'package.json'; Content = '{"scripts":{"build":"vite build"}}'; Names = @('build', 'dist') },
                @{ Marker = 'build.gradle'; Content = 'plugins {}'; Names = @('build', '.gradle') }
            )) {
            $root = New-PurgeFixture -Marker $case.Marker -Content $case.Content -Artifacts $case.Names
            $names = @(Find-FixtureArtifacts $root | ForEach-Object Name)
            foreach ($name in $case.Names) { $names | Should -Contain $name -Because $case.Marker }
        }
    }

    It 'never offers vendor, also not in a Go or PHP project' {
        foreach ($case in @(
                @{ Marker = 'go.mod'; Content = 'module fixture' },
                @{ Marker = 'composer.json'; Content = '{}' }
            )) {
            $root = New-PurgeFixture -Marker $case.Marker -Content $case.Content -Artifacts @('vendor')
            @(Find-FixtureArtifacts $root).Count | Should -Be 0 -Because $case.Marker
            Test-Path -LiteralPath (Join-Path $root 'vendor/payload.txt') | Should -BeTrue
        }
    }

    It 'matches tracked artifacts under literal bracket project names' {
        $root = New-PurgeFixture
        $repository = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $repository
        $project = Join-Path $repository 'project[literal]'
        Move-Item -LiteralPath $root -Destination $project
        Initialize-FixtureRepository $repository
        # Positive control: ignored and untracked, the candidate is offered.
        @(Find-FixtureArtifacts $project).Count | Should -Be 1
        & git --literal-pathspecs -C $repository add -f -- 'project[literal]/node_modules/payload.txt'
        $LASTEXITCODE | Should -Be 0
        @(Find-FixtureArtifacts $project).Count | Should -Be 0
    }

    It 'reads Git root paths as UTF8 for Unicode projects' {
        $root = New-PurgeFixture
        $unicodeRoot = $root + [char]0x6D4B + [char]0x8BD5
        Move-Item -LiteralPath $root -Destination $unicodeRoot
        Initialize-FixtureRepository $unicodeRoot
        @(Find-FixtureArtifacts $unicodeRoot).Count | Should -Be 1
        & git -C $unicodeRoot add -f -- 'node_modules/payload.txt'
        $LASTEXITCODE | Should -Be 0
        @(Find-FixtureArtifacts $unicodeRoot).Count | Should -Be 0
    }

    It 'keeps tracked content without relying on wildcard path failure' {
        $root = New-PurgeFixture
        Initialize-FixtureRepository $root
        # Positive control: ignored and untracked, the candidate is offered.
        @(Find-FixtureArtifacts $root).Count | Should -Be 1
        & git -C $root add -f -- 'node_modules/payload.txt'
        $LASTEXITCODE | Should -Be 0
        @(Find-FixtureArtifacts $root).Count | Should -Be 0
    }

    It 'does not offer an untracked artifact that the repository does not ignore' {
        $root = New-PurgeFixture
        & git -C $root init -q
        $preview = Get-PurgeFixturePreview $root
        @($preview.Projects).Count | Should -Be 0
        # The decision is final, so the candidate is not counted as unverified.
        $preview.SkippedUnverified | Should -Be 0
    }

    It 'finds untracked artifacts under literal bracket project paths' {
        $root = New-PurgeFixture
        $bracketRoot = $root + '[literal]'
        Move-Item -LiteralPath $root -Destination $bracketRoot
        @(Find-FixtureArtifacts $bracketRoot).Count | Should -Be 1
    }

    It 'keeps nested repositories' {
        $root = New-PurgeFixture
        $nested = Join-Path $root 'node_modules/child'
        $null = New-Item -ItemType Directory -Path $nested
        # Positive control: without the protecting condition the candidate is found.
        @(Find-FixtureArtifacts $root).Count | Should -Be 1
        & git -C $nested init -q
        $LASTEXITCODE | Should -Be 0
        @(Find-FixtureArtifacts $root).Count | Should -Be 0
    }

    It 'keeps candidates when Git inspection fails' {
        $root = New-PurgeFixture
        # Positive control: without the protecting condition the candidate is found.
        @(Find-FixtureArtifacts $root).Count | Should -Be 1
        $null = New-Item -ItemType Directory -Path (Join-Path $root '.git')
        $preview = Get-PurgeFixturePreview $root
        @($preview.Projects).Count | Should -Be 0
        $preview.SkippedUnverified | Should -Be 1
        $preview.Complete | Should -BeFalse
    }

    It 'checks Git again immediately before removal after sizing' {
        $root = New-PurgeFixture
        Initialize-FixtureRepository $root
        $preview = Get-PurgeFixturePreview $root
        $artifact = @(Find-FixtureArtifacts $root)
        $artifact.Count | Should -Be 1
        $script:ChangingProject = $root
        Mock Get-SwValidatedTreeSize {
            & git -C $script:ChangingProject add -f -- 'node_modules/payload.txt'
            if ($LASTEXITCODE -ne 0) { throw 'fixture Git add failed' }
            return [long]8
        }
        Remove-SwPurgeArtifacts -Artifacts $artifact -Projects @($preview.Projects) 6>$null
        Test-Path -LiteralPath (Join-Path $root 'node_modules/payload.txt') | Should -BeTrue
        (Get-SwCleanupStats).FilesCleaned | Should -Be 0
    }

    It 'removes an ignored artifact when nothing changed before removal' {
        # Positive control for the check before removal: the same chain removes the unchanged artifact.
        $root = New-PurgeFixture
        Initialize-FixtureRepository $root
        $preview = Get-PurgeFixturePreview $root
        $artifact = @(Find-FixtureArtifacts $root)
        $artifact.Count | Should -Be 1
        Remove-SwPurgeArtifacts -Artifacts $artifact -Projects @($preview.Projects) 6>$null
        Test-Path -LiteralPath (Join-Path $root 'node_modules') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $root 'package.json') | Should -BeTrue
        (Get-SwCleanupStats).FilesCleaned | Should -Be 1
    }

    It 'keeps candidates when the content walk is incomplete' {
        $root = New-PurgeFixture
        # Positive control: without the protecting condition the candidate is found.
        @(Find-FixtureArtifacts $root).Count | Should -Be 1
        Mock Get-SwTreeItems { throw 'fixture walk timeout' }
        $preview = Get-PurgeFixturePreview $root
        @($preview.Projects).Count | Should -Be 0
        $preview.SkippedUnverified | Should -Be 1
    }

    It 'does not discover dependency packages as independent projects' {
        $root = New-PurgeFixture
        $package = Join-Path $root 'node_modules/dependency'
        $null = New-Item -ItemType Directory -Path $package
        Set-Content -LiteralPath (Join-Path $package 'package.json') '{}'
        $preview = Get-SwPurgePreview -SearchPaths @(Split-Path -Parent $root)
        $projects = @($preview.Projects | Where-Object { $_.Path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) })
        $projects.Count | Should -Be 1
        $projects[0].Path | Should -Be $root
        @($projects[0].Artifacts | ForEach-Object RelativePath) | Should -Be @('node_modules')
    }

    It 'does not inherit Git index or pathspec overrides' {
        $root = New-PurgeFixture
        Initialize-FixtureRepository $root
        # Positive control: ignored and untracked, the candidate is offered.
        @(Find-FixtureArtifacts $root).Count | Should -Be 1
        & git -C $root add -f -- 'node_modules/payload.txt'
        $oldIndex = $env:GIT_INDEX_FILE
        $oldLiteral = $env:GIT_LITERAL_PATHSPECS
        try {
            $env:GIT_INDEX_FILE = Join-Path $TestDrive 'empty-index'
            $env:GIT_LITERAL_PATHSPECS = '1'
            @(Find-FixtureArtifacts $root).Count | Should -Be 0
        }
        finally { $env:GIT_INDEX_FILE = $oldIndex; $env:GIT_LITERAL_PATHSPECS = $oldLiteral }
    }
}

Describe 'Purge project labels' {
    BeforeAll { $script:OldProfile = $env:USERPROFILE }
    BeforeEach { $env:USERPROFILE = 'C:\Users\dev' }
    AfterAll { $env:USERPROFILE = $script:OldProfile }

    It 'shows paths under the profile from ~' {
        # Drive letter paths and \ as the separator need real Windows.
        Assert-Windows
        Get-SwPurgeDisplayPath -Path 'C:\Users\dev\code\shop\frontend' | Should -BeExactly '~\code\shop\frontend'
        Get-SwPurgeDisplayPath -Path 'c:\users\DEV\code\blog\frontend' | Should -BeExactly '~\code\blog\frontend'
        Get-SwPurgeDisplayPath -Path 'C:\Users\dev' | Should -BeExactly '~'
        Get-SwPurgeDisplayPath -Path 'C:/Users/dev/code/app' | Should -BeExactly '~\code\app'
    }

    It 'keeps other paths, including a profile prefix sibling, in full' {
        $profileRoot = Join-Path $TestDrive 'dev'
        $script:LabelProfile = $profileRoot
        Mock Get-SwBaseProfileRoot { $script:LabelProfile }
        $work = [IO.Path]::Combine($TestDrive, 'work', 'shop', 'frontend')
        $sibling = [IO.Path]::Combine($profileRoot + '2', 'shop', 'frontend')
        $inside = [IO.Path]::Combine($profileRoot, 'shop', 'frontend')
        Get-SwPurgeDisplayPath -Path $work | Should -BeExactly $work
        Get-SwPurgeDisplayPath -Path $sibling | Should -BeExactly $sibling
        Get-SwPurgeDisplayPath -Path $inside | Should -BeExactly ('~' + $script:Sep + 'shop' + $script:Sep + 'frontend')
        # An empty profile folder never gives ~.
        $script:LabelProfile = ''
        Get-SwPurgeDisplayPath -Path $inside | Should -BeExactly $inside
    }

    It 'labels same-named projects by their path' {
        $profileRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:LabelProfile = $profileRoot
        Mock Get-SwBaseProfileRoot { $script:LabelProfile }
        Mock Get-SwPurgeDriveType { 'Fixed' }
        Mock Get-SwPathSnapshot { if ([IO.Directory]::Exists($Path) -or [IO.File]::Exists($Path)) { [pscustomobject]@{ Path = $Path } } }
        Mock Test-SwPathSnapshot { $true }
        $code = Join-Path $profileRoot 'code'
        foreach ($parent in 'shop', 'blog') {
            $project = [IO.Path]::Combine($code, $parent, 'frontend')
            $null = New-Item -ItemType Directory -Path (Join-Path $project 'node_modules') -Force
            Set-Content -LiteralPath (Join-Path $project 'package.json') -Value '{}'
            Set-Content -LiteralPath (Join-Path $project 'node_modules/a.js') -Value 'x'
        }
        $projects = @((Get-SwPurgePreview -SearchPaths @($code)).Projects)
        $labels = @($projects | ForEach-Object DisplayPath)
        $labels | Should -Contain (@('~', 'code', 'shop', 'frontend') -join $script:Sep)
        $labels | Should -Contain (@('~', 'code', 'blog', 'frontend') -join $script:Sep)
        @($projects | ForEach-Object Name) | Should -Be @('frontend', 'frontend')
    }

    It 'names each project by its path while cleaning' {
        $profileRoot = Join-Path $TestDrive 'profile'
        $script:LabelProfile = $profileRoot
        Mock Get-SwBaseProfileRoot { $script:LabelProfile }
        Mock Remove-SwItem { $true }
        $projects = foreach ($parent in 'shop', 'blog') {
            $path = [IO.Path]::Combine($profileRoot, $parent, 'frontend')
            $artifact = [pscustomobject]@{ Path = (Join-Path $path 'node_modules'); Name = 'node_modules'; RelativePath = 'node_modules'; ProjectPath = $path }
            [pscustomobject]@{ Path = $path; Name = 'frontend'; DisplayPath = (Get-SwPurgeDisplayPath -Path $path); Artifacts = @($artifact) }
        }
        $artifacts = @($projects | ForEach-Object { $_.Artifacts })
        Set-SwDryRunMode -Enabled $false
        try { $lines = @(Remove-SwPurgeArtifacts -Artifacts $artifacts -Projects @($projects) 6>&1 | ForEach-Object { "$_" }) }
        finally { Set-SwDryRunMode -Enabled $true }
        $text = $lines -join "`n"
        $text | Should -Match ([regex]::Escape('~' + $script:Sep + 'shop' + $script:Sep + 'frontend'))
        $text | Should -Match ([regex]::Escape('~' + $script:Sep + 'blog' + $script:Sep + 'frontend'))
        Should -Invoke Remove-SwItem -Times 2 -Exactly
    }
}

AfterAll {
    # Git fixtures create read-only object files; clear only their attributes so
    # Pester can remove its own TestDrive after the tests.
    Get-ChildItem -LiteralPath $TestDrive -Recurse -Force -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match '[\\/]\.git[\\/]' } |
        ForEach-Object { $_.IsReadOnly = $false }
}
