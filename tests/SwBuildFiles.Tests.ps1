# Sweepr - tests for the parts of the release build that choose the files, write the ZIP and write the checksums.
# The repositories are made with git in TestDrive.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'scripts', 'release-functions.ps1'))
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $script:Fixed = @('install.ps1', 'sweepr.ps1', 'VERSION', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md', 'CHANGELOG.md', 'CHANGELOG.de.md')

    function script:Get-PathBelow([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }
    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = '') {
        $path = Get-PathBelow $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        if (-not $Text) { $Text = "content of $Relative`n" }
        [System.IO.File]::WriteAllText($path, $Text)
    }
    function script:New-Folder([string]$Name = '') {
        if (-not $Name) { $Name = [guid]::NewGuid().ToString('N').Substring(0, 8) }
        $path = [System.IO.Path]::GetFullPath((Join-Path $TestDrive $Name))
        $null = [System.IO.Directory]::CreateDirectory($path)
        return $path
    }
    function script:Get-Ordinal([string[]]$Names) {
        $sorted = [string[]]$Names.Clone()
        [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
        return $sorted
    }
    function script:Get-Problem([scriptblock]$Call) {
        try { $null = & $Call }
        catch { return [string]$_.Exception.Message }
        return $null
    }

    function script:Invoke-Git([string]$Root, [string[]]$Words) {
        $options = @('-c', 'core.autocrlf=false', '-c', 'core.safecrlf=false', '-c', 'user.name=Example',
            '-c', 'user.email=example@example.invalid', '-c', 'commit.gpgsign=false')
        $info = [System.Diagnostics.ProcessStartInfo]::new()
        $info.FileName = 'git'
        $info.Arguments = (@($options + $Words) | ForEach-Object { '"' + $_ + '"' }) -join ' '
        $info.WorkingDirectory = $Root
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        foreach ($name in 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE') { $info.EnvironmentVariables.Remove($name) }
        $process = [System.Diagnostics.Process]::Start($info)
        $errors = $process.StandardError.ReadToEndAsync()
        $null = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(60000)) {
            $process.Kill()
            throw 'git did not end'
        }
        if ($process.ExitCode -ne 0) { throw "git $($Words -join ' '): $($errors.Result)" }
    }

    $script:Shipped = @($script:Fixed) + @('bin/Zeta.ps1', 'bin/alpha.ps1', 'lib/a-b.ps1', 'lib/a/b/deep.ps1', 'lib/a/c.ps1', 'lib/ab.ps1')
    $script:Outside = @('cmd/analyze/main.go', 'go.mod', 'go.sum', 'scripts/build.ps1', 'tests/Example.Tests.ps1', 'docs/guide.md',
        'quick-install.ps1', 'check.ps1', 'LICENSE.txt', 'other.ps1', '.gitignore')

    # A repository with everything committed and, beside it, files that Git does not track.
    function script:New-Repository([string]$Name = '') {
        $root = New-Folder $Name
        foreach ($file in $script:Shipped + $script:Outside) { Add-File $root $file }
        Invoke-Git $root @('init', '-q')
        Invoke-Git $root @('add', '-A', '-f')
        Invoke-Git $root @('commit', '-q', '-m', 'start')
        foreach ($file in 'bin/neu.ps1', 'bin/alt.exe', 'bin/analyze.exe', 'bin/status.exe', 'sw.exe', 'lib/untracked.ps1', 'secret.txt') {
            Add-File $root $file
        }
        return $root
    }
}

Describe 'Get-SwBuildFiles' {
    It 'RB-3 lists exactly the tracked files that belong into the ZIP, sorted by ordinal, with forward slashes' {
        $root = New-Repository
        @(Get-SwBuildFiles -Root $root) -join "`n" | Should -BeExactly ((Get-Ordinal $script:Shipped) -join "`n")
    }

    It 'RB-3 counts a file that is added to the index as tracked' {
        $root = New-Repository
        Invoke-Git $root @('add', 'bin/neu.ps1')
        @(Get-SwBuildFiles -Root $root) | Should -Contain 'bin/neu.ps1'
    }

    It 'RB-3 works in a folder with spaces and brackets from another current folder' {
        $root = New-Repository "a repository [1] & 'more'"
        Push-Location -LiteralPath (New-Folder)
        try { $files = @(Get-SwBuildFiles -Root $root) }
        finally { Pop-Location }
        $files -join "`n" | Should -BeExactly ((Get-Ordinal $script:Shipped) -join "`n")
    }

    It 'RB-3 stops with the name when a file of the fixed list is gone' {
        $root = New-Repository
        foreach ($name in $script:Fixed) {
            $path = Get-PathBelow $root $name
            [System.IO.File]::Move($path, "$path.away")
            $problem = Get-Problem { Get-SwBuildFiles -Root $root }
            [System.IO.File]::Move("$path.away", $path)
            $problem | Should -Not -BeNullOrEmpty -Because "$name is gone"
            $problem.Contains($name) | Should -BeTrue -Because $problem
        }
    }

    It 'RB-3 stops with the name when <Name> is there but not tracked' -ForEach @(
        @{ Name = 'NOTICE.md' }
        @{ Name = 'CHANGELOG.de.md' }
    ) {
        $root = New-Repository
        Invoke-Git $root @('rm', '-q', '--cached', $Name)
        $problem = Get-Problem { Get-SwBuildFiles -Root $root }
        $problem | Should -Not -BeNullOrEmpty
        $problem.Contains($Name) | Should -BeTrue -Because $problem
    }

    It 'RB-3 stops with the path for the tracked file <Name>, which nothing would take along' -ForEach @(
        @{ Name = 'lib/a/x.txt' }
        @{ Name = 'lib/a/module.psm1' }
        @{ Name = 'bin/sub/tool.ps1' }
        @{ Name = 'bin/notes.md' }
        @{ Name = 'bin/extra.exe' }
    ) {
        $root = New-Repository
        Add-File $root $Name
        Invoke-Git $root @('add', '-f', $Name)
        $problem = Get-Problem { Get-SwBuildFiles -Root $root }
        $problem | Should -Not -BeNullOrEmpty
        $problem.Replace('\', '/').Contains($Name) | Should -BeTrue -Because $problem
    }

    # The mode is set in the index alone, so that this also runs where the system makes no links. The file in the
    # working folder holds the target of the link, as Git writes it there.
    It 'RB-3 stops with the path for <Name> when Git tracks it as a link' -ForEach @(
        @{ Name = 'lib/a/c.ps1' }
        @{ Name = 'lib/link.ps1' }
    ) {
        $root = New-Repository
        $target = '../ab.ps1'
        Add-File $root $Name $target
        Invoke-Git $root @('add', '-f', $Name)
        $sha = [System.Security.Cryptography.SHA1]::Create()
        try { $blob = [System.BitConverter]::ToString($sha.ComputeHash([System.Text.Encoding]::ASCII.GetBytes("blob $($target.Length)`0$target"))) }
        finally { $sha.Dispose() }
        Invoke-Git $root @('update-index', '--add', '--cacheinfo', "120000,$($blob.Replace('-', '').ToLowerInvariant()),$Name")

        $problem = Get-Problem { Get-SwBuildFiles -Root $root }
        $problem | Should -Not -BeNullOrEmpty
        $problem.Replace('\', '/').Contains($Name) | Should -BeTrue -Because $problem
    }

    It 'RB-3 stops when there is no script below <Folder>' -ForEach @(
        @{ Folder = 'bin' }
        @{ Folder = 'lib' }
    ) {
        $root = New-Repository
        Invoke-Git $root @('rm', '-q', '-r', $Folder)
        $problem = Get-Problem { Get-SwBuildFiles -Root $root }
        $problem | Should -Match "\b$Folder\b"
    }

    It 'RB-3 accepts every tracked file of this repository' -Skip:(-not (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $PSScriptRoot) '.git'))) {
        $files = @(Get-SwBuildFiles -Root $script:RepoRoot)
        foreach ($name in $script:Fixed + 'bin/update.ps1', 'bin/remove.ps1', 'lib/setup/recovery.ps1', 'lib/setup/swap.ps1') {
            $files | Should -Contain $name
        }
        @($files | Where-Object { $_ -cmatch '\A(cmd|scripts|tests|docs|site)/|\A(quick-install|check)\.ps1\z' }) | Should -BeNullOrEmpty
    }
}

Describe 'New-SwBuildArchive' {
    It 'RB-5 writes the files at the top of the ZIP, by ordinal, with forward slashes and without folder entries' {
        $source = New-Folder "source [1] & 'more'"
        $names = @('zeta.txt', 'Alpha.txt', 'a-c.txt', 'ab.txt', 'bin/a/b.txt', 'lib/x.ps1', '.settings', 'hidden.txt')
        foreach ($name in $names) { Add-File $source $name }
        $null = [System.IO.Directory]::CreateDirectory((Get-PathBelow $source 'empty/below'))
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
            [System.IO.File]::SetAttributes((Get-PathBelow $source 'hidden.txt'), [System.IO.FileAttributes]::Hidden)
        }
        $zip = Join-Path (New-Folder 'out [1]') 'a.zip'
        New-SwBuildArchive -SourceDir $source -Destination $zip
        $archive = [System.IO.Compression.ZipFile]::OpenRead($zip)
        try {
            @($archive.Entries | ForEach-Object { $_.FullName }) -join "`n" | Should -BeExactly ((Get-Ordinal $names) -join "`n")
            foreach ($entry in $archive.Entries) {
                $reader = [System.IO.StreamReader]::new($entry.Open())
                try { $reader.ReadToEnd() | Should -BeExactly "content of $($entry.FullName)`n" }
                finally { $reader.Dispose() }
            }
        }
        finally { $archive.Dispose() }
    }

    It 'RB-5 leaves an existing file at the destination as it is' {
        $source = New-Folder
        Add-File $source 'a.txt'
        $zip = Join-Path (New-Folder) 'a.zip'
        [System.IO.File]::WriteAllText($zip, 'already here')
        Get-Problem { New-SwBuildArchive -SourceDir $source -Destination $zip } | Should -Not -BeNullOrEmpty
        [System.IO.File]::ReadAllText($zip) | Should -BeExactly 'already here'
    }
}

Describe 'New-SwBuildChecksums' {
    It 'RB-6 writes one line per file by ordinal, in ASCII with line feeds and no byte order mark' {
        $folder = New-Folder 'sums [1]'
        $names = @('b.zip', 'ab.exe', 'A.exe', 'a-c.exe')
        foreach ($name in $names) { Add-File $folder $name }
        New-SwBuildChecksums -Folder $folder -Name $names
        $expected = foreach ($name in 'A.exe', 'a-c.exe', 'ab.exe', 'b.zip') {
            (Get-FileHash -LiteralPath (Join-Path $folder $name) -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $name + "`n"
        }
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $folder 'SHA256SUMS.txt'))
        [System.BitConverter]::ToString($bytes) | Should -BeExactly ([System.BitConverter]::ToString([System.Text.Encoding]::ASCII.GetBytes($expected -join '')))
    }

    It 'RB-6 names a missing file and writes no checksum file' {
        $folder = New-Folder
        Add-File $folder 'there.zip'
        $problem = Get-Problem { New-SwBuildChecksums -Folder $folder -Name 'there.zip', 'gone.exe' }
        $problem | Should -Match 'gone\.exe'
        [System.IO.File]::Exists((Join-Path $folder 'SHA256SUMS.txt')) | Should -BeFalse
    }
}
