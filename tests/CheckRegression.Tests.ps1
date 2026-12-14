# Sweepr - sw clean and sw purge behave as before
#
# Logic of bin/clean.ps1 and bin/purge.ps1 lives in lib/. These tests pin what the commands show and
# return, so that a later move of code keeps them as they are. Signatures and results of these functions
# stay. Platform neutral: path identity checks, the system version and every query are mocked.

BeforeAll {
    $script:Root = Split-Path -Parent $PSScriptRoot
    $script:LibDir = Join-Path $script:Root 'lib'
    foreach ($module in @('core\base', 'core\log', 'core\ui', 'core\file_ops', 'clean\user', 'clean\caches', 'clean\dev', 'clean\apps', 'clean\system')) {
        . (Join-Path $script:LibDir "$module.ps1")
    }
    # The shared preview and the project search, when they exist.
    foreach ($optional in @('clean\preview.ps1', 'clean\projects.ps1')) {
        $file = Join-Path $script:LibDir $optional
        if (Test-Path -LiteralPath $file) { . $file }
    }
    # The command script defines the run and the summary; dot-sourcing it runs nothing.
    . (Join-Path $script:Root 'bin\clean.ps1')

    # The text a command wrote with Write-Host, ANSI colours removed; other output is left to the caller.
    function script:Get-HostText {
        param($Captured)
        $builder = New-Object System.Text.StringBuilder
        foreach ($record in @($Captured)) {
            if ($record -isnot [System.Management.Automation.InformationRecord]) { continue }
            [void]$builder.Append([string]$record.MessageData)
            if (-not $record.MessageData.NoNewLine) { [void]$builder.Append("`n") }
        }
        return ($builder.ToString() -replace '\x1b\[[0-9;]*m', '')
    }
    function script:Write-Bytes {
        param([string]$Path, [int]$Count, [int]$DaysOld = 0)
        # Forward slashes work on every platform; a backslash is a file name character on Linux.
        $Path = $Path.Replace('\', '/')
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        [IO.File]::WriteAllBytes($Path, (New-Object byte[] $Count))
        if ($DaysOld -gt 0) { (Get-Item -LiteralPath $Path).LastWriteTime = (Get-Date).AddDays(-$DaysOld) }
    }

    $script:SavedEnv = @{}
    foreach ($name in @('TEMP', 'TMP', 'LOCALAPPDATA', 'APPDATA', 'USERPROFILE', 'ProgramData', 'WINDIR', 'SystemDrive')) {
        $script:SavedEnv[$name] = [Environment]::GetEnvironmentVariable($name)
    }
}

AfterAll {
    foreach ($name in $script:SavedEnv.Keys) { [Environment]::SetEnvironmentVariable($name, $script:SavedEnv[$name]) }
    Set-SwDryRunMode -Enabled $false
}

Describe 'sw clean console output in a dry run' {
    BeforeAll { $script:SavedGuard = $script:SweeprCleanPathGuard }
    AfterAll { $script:SweeprCleanPathGuard = $script:SavedGuard }
    BeforeEach {
        $script:FakeHome = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:USERPROFILE = $script:FakeHome
        $env:TEMP = Join-Path $script:FakeHome 'tmp'
        $env:TMP = $env:TEMP
        $env:LOCALAPPDATA = Join-Path $script:FakeHome 'Local'
        $env:APPDATA = Join-Path $script:FakeHome 'Roaming'
        $env:ProgramData = Join-Path $script:FakeHome 'ProgramData'
        $env:WINDIR = Join-Path $script:FakeHome 'Windows'
        $script:OldFile = Join-Path $env:TEMP 'old.tmp'
        Write-Bytes -Path $script:OldFile -Count 4096 -DaysOld 30
        $script:ExportListFile = Join-Path $script:FakeHome 'config/clean-list.txt'
        $script:StartCleanupParameters = @{ IsDryRun = $true; IncludeSystem = $false; IncludeGameMedia = $false; IncludeGpuShaders = $false }

        Set-SwDryRunMode -Enabled $false
        Mock Get-SwPathSnapshot { [pscustomobject]@{ Path = $Path } }
        Mock Test-SwPathSnapshot { $true }
        Mock Test-SwAdmin { $false }
        Mock Clear-Host {}
        Mock Get-SwWindowsVersion { @{ Name = 'Example OS' } }
        Mock Test-SwOutputRedirected { $false }
        Mock Get-SwFreeSpace { '10.0GB' }
        Mock Clear-SwBrowserCaches {}
        Mock Clear-SwAppCaches {}
        Mock Invoke-SwDevCleanup {}
        Mock Invoke-SwAppCleanup {}
        Mock Invoke-SwSystemCleanup {}
        Mock Remove-Item { throw 'Remove-Item must not run in a dry run' }
    }

    It 'Shows the dry-run banner, the potential space and the summary, and clears the screen once' {
        $output = Get-HostText (Start-SwCleanRun @script:StartCleanupParameters 6>&1)
        $output | Should -Match 'Clean Your Windows'
        $output | Should -Match 'Dry Run Mode'
        $output | Should -Match 'Preview only, no deletions'
        $output | Should -Match 'Example OS'
        $output | Should -Match 'User essentials'
        $output | Should -Match 'User temp files'
        $output | Should -Match 'Dry run complete - no changes made'
        $output | Should -Match 'Potential space: 4KB \| Items: 1'
        $output | Should -Match 'Free space: 10.0GB'
        $output | Should -Match 'Detailed file list: '
        Should -Invoke Clear-Host -Times 1 -Exactly
    }

    It 'Keeps the file, writes the preview list with header, description and path, and stays in dry-run mode' {
        $null = Start-SwCleanRun @script:StartCleanupParameters 6>&1
        Test-Path -LiteralPath $script:OldFile | Should -BeTrue
        $list = Get-Content -LiteralPath $script:ExportListFile
        $list | Should -Contain '# User temp files (>7d old)'
        $list | Should -Contain $script:OldFile
        ($list | Select-Object -First 1) | Should -Match '^# Sweepr Cleanup Preview - '
        Test-SwDryRunMode | Should -BeTrue
    }

    It 'Runs the system cleanup in a dry run only for an administrator who asked for it' {
        $script:StartCleanupParameters.IncludeSystem = $true
        $null = Start-SwCleanRun @script:StartCleanupParameters 6>&1
        Should -Invoke Invoke-SwSystemCleanup -Times 0 -Exactly
        Mock Test-SwAdmin { $true }
        $null = Start-SwCleanRun @script:StartCleanupParameters 6>&1
        Should -Invoke Invoke-SwSystemCleanup -Times 1 -Exactly
    }

    It 'Passes game media and GPU shader requests on to their sections' {
        Mock Clear-SwGpuShaderCaches {}
        $script:StartCleanupParameters.IncludeGameMedia = $true
        $script:StartCleanupParameters.IncludeGpuShaders = $true
        $null = Start-SwCleanRun @script:StartCleanupParameters 6>&1
        Should -Invoke Clear-SwGpuShaderCaches -Times 1 -Exactly
        Should -Invoke Invoke-SwAppCleanup -Times 1 -Exactly -ParameterFilter { $IncludeGameMedia }
    }
}

Describe 'sw purge discovery result' {
    BeforeEach {
        $script:Base = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Write-Bytes -Path (Join-Path $script:Base 'app/package.json') -Count 10
        Write-Bytes -Path (Join-Path $script:Base 'app/node_modules/a.js') -Count 1500
        Write-Bytes -Path (Join-Path $script:Base 'py/requirements.txt') -Count 10
        Write-Bytes -Path (Join-Path $script:Base 'py/.venv/bin/python') -Count 3000
        Write-Bytes -Path (Join-Path $script:Base 'py/.venv/pyvenv.cfg') -Count 0
        Mock Get-SwPurgeDriveType { 'Fixed' }
        Mock Get-SwPathSnapshot { [pscustomobject]@{ Path = $Path } }
        Mock Test-SwPathSnapshot { $true }
        Mock Remove-Item { throw 'Remove-Item must not run in a discovery' }
    }

    It 'Keeps the project and artifact objects that the selection menu and the removal use' {
        $preview = Get-SwPurgePreview -SearchPaths @($script:Base)
        $projects = @($preview.Projects)
        $projects.Count | Should -Be 2
        @($projects | ForEach-Object Name) | Should -Be @('py', 'app')
        $app = $projects | Where-Object Name -eq 'app'
        $app.Path | Should -Be (Join-Path $script:Base 'app')
        $app.Marker | Should -Be 'package.json'
        $app.DisplayPath | Should -Not -BeNullOrEmpty
        $app.TotalBytes | Should -Be 1500
        $app.SizeComplete | Should -BeTrue
        $app.Recent | Should -BeOfType [bool]
        $artifact = @($app.Artifacts)[0]
        $artifact.Name | Should -Be 'node_modules'
        $artifact.Path | Should -Be (Join-Path $script:Base 'app/node_modules')
        $artifact.Type | Should -Be 'Directory'
        $artifact.Language | Should -Be 'JavaScript/Node.js'
        $artifact.SizeBytes | Should -Be 1500
        $artifact.SizeComplete | Should -BeTrue
        $artifact.RelativePath | Should -Be 'node_modules'
        $artifact.ProjectPath | Should -Be (Join-Path $script:Base 'app')
        $artifact.VirtualEnv | Should -BeFalse
        $artifact.NoGit | Should -BeFalse
        $artifact.SelectedByDefault | Should -BeOfType [bool]
        $artifact.InRepository | Should -BeFalse
        $artifact.Snapshot | Should -Not -BeNullOrEmpty
        $venv = @(($projects | Where-Object Name -eq 'py').Artifacts)[0]
        $venv.Name | Should -Be '.venv'
        $venv.VirtualEnv | Should -BeTrue
        $venv.SelectedByDefault | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:Base 'app/node_modules/a.js') | Should -BeTrue
    }
}
