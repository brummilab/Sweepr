# Sweepr - tests for the whole release build: the output folder, the two ZIP files, the checksums and the checks
# before success. The repository is made with git in TestDrive and small files stand for the Go programs.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    . ([System.IO.Path]::Combine($script:RepoRoot, 'scripts', 'release-functions.ps1'))
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $script:Version = '1.4.12'
    $script:Zip = "sweepr-$($script:Version)-x64.zip"
    $script:Portable = "sweepr-$($script:Version)-x64-portable.zip"
    $script:Results = @('analyze-windows-x64.exe', 'status-windows-x64.exe', $script:Portable, $script:Zip, 'SHA256SUMS.txt')
    $script:Tracked = @('install.ps1', 'sweepr.ps1', 'VERSION', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md', 'CHANGELOG.md',
        'CHANGELOG.de.md', 'bin/check.ps1', 'bin/update.ps1', 'lib/core/base.ps1', 'lib/setup/recovery.ps1', 'lib/setup/swap.ps1')
    $script:InZip = @($script:Tracked) + @('bin/analyze.exe', 'bin/status.exe', 'sw.exe')

    function script:Get-PathBelow([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }
    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = '') {
        $path = Get-PathBelow $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        if (-not $Text) { $Text = "content of $Relative`n" }
        [System.IO.File]::WriteAllText($path, $Text)
    }
    function script:New-Folder {
        $path = [System.IO.Path]::GetFullPath((Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))))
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

    # Everything of a release is committed; beside it lie old programs and files that Git does not track.
    function script:New-Repository([string]$Version = $script:Version) {
        $root = New-Folder
        foreach ($file in $script:Tracked + 'cmd/analyze/main.go', 'go.mod', 'scripts/build.ps1', 'check.ps1') { Add-File $root $file }
        Add-File $root 'VERSION' "$Version`n"
        foreach ($list in 'CHANGELOG.md', 'CHANGELOG.de.md') { Add-File $root $list "# Changelog`n`n## Unreleased`n- Start.`n" }
        Invoke-Git $root @('init', '-q')
        Invoke-Git $root @('add', '-A', '-f')
        Invoke-Git $root @('commit', '-q', '-m', 'start')
        foreach ($file in 'bin/analyze.exe', 'bin/status.exe', 'sw.exe', 'bin/neu.ps1', 'lib/untracked.ps1', 'secret.txt') { Add-File $root $file 'old' }
        return $root
    }

    function script:Get-Entries([string]$Zip) {
        $archive = [System.IO.Compression.ZipFile]::OpenRead($Zip)
        try {
            $entries = [ordered]@{}
            foreach ($entry in $archive.Entries) {
                $memory = [System.IO.MemoryStream]::new()
                $stream = $entry.Open()
                try { $stream.CopyTo($memory) }
                finally { $stream.Dispose() }
                if ($entries.Contains($entry.FullName)) { throw "$($entry.FullName) is twice in $Zip" }
                $entries[$entry.FullName] = [System.Convert]::ToBase64String($memory.ToArray())
            }
            return $entries
        }
        finally { $archive.Dispose() }
    }
    function script:ConvertFrom-Entry([string]$Text) { return [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Text)) }
    function script:Get-Names([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return @() }
        return @(Get-Ordinal ([string[]]@([System.IO.Directory]::GetFileSystemEntries($Folder) | ForEach-Object { [System.IO.Path]::GetFileName($_) })))
    }

    # Small files instead of the Go programs.
    function script:Set-ProgramStandIn {
        $script:Built = [System.Collections.Generic.List[object]]::new()
        $script:FailingProgram = ''
        Mock Invoke-SwBuildProgram {
            $script:Built.Add([pscustomobject]@{ Name = $Name; OutFile = [System.IO.Path]::GetFullPath($OutFile) })
            if ($Name -eq $script:FailingProgram) { throw "go build of $Name failed" }
            [System.IO.File]::WriteAllText($OutFile, "new $Name program")
        }
    }
}

Describe 'New-SwBuildPackage: a complete release' {
    BeforeAll {
        Set-ProgramStandIn
        $script:Root = New-Repository
        Add-File $script:Root 'lib/core/base.ps1' "changed after the commit`n"
        $script:Out = Join-Path (New-Folder) 'release'
        New-SwBuildPackage -Root $script:Root -OutputFolder $script:Out
        $script:Normal = Get-Entries (Join-Path $script:Out $script:Zip)
        $script:Carried = Get-Entries (Join-Path $script:Out $script:Portable)
    }

    It 'RB-4 makes exactly the five files in a folder that it creates' {
        (Get-Names $script:Out) -join "`n" | Should -BeExactly ((Get-Ordinal $script:Results) -join "`n")
    }

    It 'RB-4 builds sw.exe outside the output folder and deletes it there' {
        $sw = @($script:Built | Where-Object { $_.Name -eq 'sw' })
        $sw.Count | Should -Be 1
        $sw[0].OutFile.StartsWith($script:Out + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase) | Should -BeFalse
        [System.IO.File]::Exists($sw[0].OutFile) | Should -BeFalse -Because $sw[0].OutFile
    }

    It 'RB-3 puts exactly the listed files into the ZIP' {
        @($script:Normal.Keys) -join "`n" | Should -BeExactly ((Get-Ordinal $script:InZip) -join "`n")
    }

    It 'RB-3 takes the content of the working folder' {
        ConvertFrom-Entry $script:Normal['lib/core/base.ps1'] | Should -BeExactly "changed after the commit`n"
    }

    It 'RB-4 puts the programs that it built into both ZIP files, not the ones that lay around' {
        foreach ($name in 'analyze', 'status') {
            ConvertFrom-Entry $script:Normal["bin/$name.exe"] | Should -BeExactly "new $name program"
            $script:Carried["bin/$name.exe"] | Should -BeExactly $script:Normal["bin/$name.exe"]
            [System.IO.File]::ReadAllText((Join-Path $script:Out "$name-windows-x64.exe")) | Should -BeExactly "new $name program"
        }
        ConvertFrom-Entry $script:Normal['sw.exe'] | Should -BeExactly 'new sw program'
    }

    It 'RB-5 adds only sweepr.portable to the portable ZIP and keeps every other byte' {
        @($script:Carried.Keys) -join "`n" | Should -BeExactly ((Get-Ordinal (@($script:InZip) + 'sweepr.portable')) -join "`n")
        foreach ($name in $script:Normal.Keys) { $script:Carried[$name] | Should -BeExactly $script:Normal[$name] -Because $name }
    }

    It 'RB-5 explains the portable mode in sweepr.portable, in ASCII with CRLF' {
        $bytes = [System.Convert]::FromBase64String($script:Carried['sweepr.portable'])
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        $text = [System.Text.Encoding]::ASCII.GetString($bytes)
        $text.EndsWith("`r`n", [System.StringComparison]::Ordinal) | Should -BeTrue
        $text.Replace("`r`n", '') | Should -Not -Match "[`r`n]"
        $text | Should -Match 'portable'
        $text | Should -Match '\bdata\b'
        $text | Should -Match '(?i)delet|remov'
    }

    It 'RB-6 lists both ZIP files and both programs with their real hashes' {
        $expected = foreach ($name in 'analyze-windows-x64.exe', 'status-windows-x64.exe', $script:Portable, $script:Zip) {
            (Get-FileHash -LiteralPath (Join-Path $script:Out $name) -Algorithm SHA256).Hash.ToLowerInvariant() + '  ' + $name + "`n"
        }
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $script:Out 'SHA256SUMS.txt'))
        [System.BitConverter]::ToString($bytes) | Should -BeExactly ([System.BitConverter]::ToString([System.Text.Encoding]::ASCII.GetBytes($expected -join '')))
    }

    It 'RB-7 makes a release that the code of the installer and of the tool download accepts' {
        $archive = [System.IO.Compression.ZipFile]::OpenRead((Join-Path $script:Out $script:Zip))
        try { Get-SwReleaseArchiveProblem -Archive $archive -Version $script:Version | Should -BeNullOrEmpty }
        finally { $archive.Dispose() }
        $sums = [System.IO.File]::ReadAllText((Join-Path $script:Out 'SHA256SUMS.txt'))
        foreach ($name in $script:Zip, $script:Portable) { Get-SwReleaseChecksum -Text $sums -FileName $name | Should -Not -BeNullOrEmpty }
        foreach ($name in 'analyze-windows-x64.exe', 'status-windows-x64.exe') { Get-SwPublishedChecksum -SumsText $sums -AssetName $name | Should -Not -BeNullOrEmpty }
    }
}

Describe 'New-SwBuildPackage: the output folder' {
    BeforeEach {
        Set-ProgramStandIn
        $script:Root = New-Repository
    }

    It 'RB-4 uses an empty folder that is there' {
        $out = New-Folder
        New-SwBuildPackage -Root $script:Root -OutputFolder $out
        (Get-Names $out) -join "`n" | Should -BeExactly ((Get-Ordinal $script:Results) -join "`n")
    }

    It 'RB-4 stops without a change for a folder that holds <Label>' -ForEach @(
        @{ Label = 'a file'; Name = 'mine.txt' }
        @{ Label = 'an empty folder'; Name = 'mine' }
        @{ Label = 'a hidden file'; Name = '.mine' }
    ) {
        $out = New-Folder
        $path = Join-Path $out $Name
        if ($Name -eq 'mine') { $null = [System.IO.Directory]::CreateDirectory($path) }
        else { [System.IO.File]::WriteAllText($path, 'my text') }
        if ($Name -eq '.mine' -and [System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) {
            [System.IO.File]::SetAttributes($path, [System.IO.FileAttributes]::Hidden)
        }
        Get-Problem { New-SwBuildPackage -Root $script:Root -OutputFolder $out } | Should -Not -BeNullOrEmpty
        (Get-Names $out) -join "`n" | Should -BeExactly $Name
        if ($Name -ne 'mine') { [System.IO.File]::ReadAllText($path) | Should -BeExactly 'my text' }
        $script:Built.Count | Should -Be 0
    }

    It 'RB-4 stops when the output folder is a file' {
        $out = Join-Path (New-Folder) 'release'
        [System.IO.File]::WriteAllText($out, 'my text')
        Get-Problem { New-SwBuildPackage -Root $script:Root -OutputFolder $out } | Should -Not -BeNullOrEmpty
        [System.IO.File]::ReadAllText($out) | Should -BeExactly 'my text'
    }
}

Describe 'New-SwBuildPackage: failures' {
    BeforeEach {
        Set-ProgramStandIn
        $script:Root = New-Repository
        $script:Out = Join-Path (New-Folder) 'release'

        function script:Assert-Failed([string]$Because) {
            $problem = Get-Problem { New-SwBuildPackage -Root $script:Root -OutputFolder $script:Out }
            $problem | Should -Not -BeNullOrEmpty -Because $Because
            [System.IO.File]::Exists((Join-Path $script:Out 'SHA256SUMS.txt')) | Should -BeFalse -Because $problem
            return $problem
        }
    }

    It 'RB-4 writes no checksum file when <Name> cannot be built' -ForEach @(
        @{ Name = 'analyze' }
        @{ Name = 'status' }
        @{ Name = 'sw' }
    ) {
        $script:FailingProgram = $Name
        $null = Assert-Failed "$Name is not built"
    }

    It 'RB-7 fails for a tracked file whose name the installer refuses' {
        Add-File $script:Root 'lib/a b.ps1'
        Invoke-Git $script:Root @('add', 'lib/a b.ps1')
        $null = Assert-Failed 'the installer refuses the name'
    }

    It 'S-5 does not leave a tracked module with a name outside ASCII out without a word' {
        $name = 'lib/' + [char]0x00E4 + '.ps1'
        Add-File $script:Root $name
        Invoke-Git $script:Root @('add', '-A', '--', 'lib')
        $null = Assert-Failed 'the module cannot be shipped'
    }

    It 'S-5 stops with the name when the tracked file <Name> is gone from the working folder' -ForEach @(
        @{ Name = 'bin/check.ps1' }
        @{ Name = 'lib/core/base.ps1' }
    ) {
        [System.IO.File]::Delete((Get-PathBelow $script:Root $Name))
        $problem = Assert-Failed "$Name is gone"
        $problem.Replace('\', '/').Contains($Name) | Should -BeTrue -Because $problem
    }

    It 'RA-1 makes no release for a version that is not three numbers' {
        Add-File $script:Root 'VERSION' "1.4`n"
        $null = Assert-Failed 'the version is not valid'
    }

    It 'RB-5 fails when the portable ZIP <Case>' -ForEach @(
        @{ Case = 'lacks a file of the other ZIP'; Gone = 'lib/core/base.ps1'; Instead = '' }
        @{ Case = 'lacks sweepr.portable'; Gone = 'sweepr.portable'; Instead = '' }
        @{ Case = 'holds another file instead of one of the other ZIP'; Gone = 'lib/core/base.ps1'; Instead = 'lib/core/other.ps1' }
    ) {
        $script:Gone = $Gone
        $script:Instead = $Instead
        $script:RealArchive = ${function:New-SwBuildArchive}
        # The second ZIP is made from a folder that has changed in between.
        Mock New-SwBuildArchive {
            if ($Destination.EndsWith('-portable.zip')) {
                $path = Get-PathBelow $SourceDir $script:Gone
                if (-not [System.IO.File]::Exists($path)) { throw "$($script:Gone) is not in the folder" }
                if ($script:Instead) { [System.IO.File]::Move($path, (Get-PathBelow $SourceDir $script:Instead)) }
                else { [System.IO.File]::Delete($path) }
            }
            & $script:RealArchive -SourceDir $SourceDir -Destination $Destination
        }
        $problem = Assert-Failed 'the portable ZIP is not complete'
        $problem.Contains($script:Portable) | Should -BeTrue -Because $problem
    }

    It 'RB-7 fails when <Check> does not accept the result' -ForEach @(
        @{ Check = 'Get-SwReleaseArchiveProblem'; Answer = 'planted problem' }
        @{ Check = 'Get-SwReleaseChecksum'; Answer = '0' * 64 }
        @{ Check = 'Get-SwPublishedChecksum'; Answer = '0' * 64 }
    ) {
        $script:Answer = $Answer
        Mock $Check { $script:Answer }
        $null = Assert-Failed "$Check said no"
    }
}

Describe 'New-SwBuildPackage: what it starts' {
    It 'RB-8 starts only git and three times go build' {
        $script:Started = [System.Collections.Generic.List[string]]::new()
        $script:RealTool = ${function:Invoke-SwBuildTool}
        Mock Invoke-SwBuildTool {
            $program = [System.IO.Path]::GetFileNameWithoutExtension($FilePath)
            $words = [string[]]$ArgumentList
            if ($program -ne 'go') {
                $script:Started.Add($program)
                return & $script:RealTool -FilePath $FilePath -ArgumentList $words -WorkingDirectory $WorkingDirectory -Environment $Environment
            }
            $script:Started.Add("go $($words[0]) $($words[-1])")
            $target = $words[[array]::IndexOf($words, '-o') + 1]
            foreach ($word in $words) { if ($word -cmatch '\A-o=(.+)\z') { $target = $Matches[1] } }
            if (-not [System.IO.Path]::IsPathRooted($target)) { $target = Join-Path $WorkingDirectory $target }
            [System.IO.File]::WriteAllText($target, 'built')
            [pscustomobject]@{ ExitCode = 0; Output = '' }
        }
        New-SwBuildPackage -Root (New-Repository) -OutputFolder (Join-Path (New-Folder) 'release')
        @($script:Started | Where-Object { $_ -ne 'git' } | Sort-Object) -join ', ' | Should -BeExactly 'go build ./cmd/analyze, go build ./cmd/status, go build ./cmd/sw'
        $script:Started | Should -Contain 'git'
    }
}
