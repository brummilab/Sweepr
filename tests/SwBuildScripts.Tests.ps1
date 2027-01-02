# Sweepr - tests for scripts/build.ps1 and scripts/build-release.ps1 run as scripts in processes of their own.
#
# The scripts run from copies in a repository below TestDrive. The copy of release-functions.ps1 gets a stand-in
# for Invoke-SwBuildTool appended, so that the later definition wins: go is not started, a small file is written
# instead. A script is started only when it names release-functions.ps1.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Scripts = [System.IO.Path]::Combine($script:RepoRoot, 'scripts')
    $script:Shell = (Get-Process -Id $PID).Path
    $script:Names = @('release-functions.ps1', 'build.ps1', 'build-release.ps1')
    $script:StandIn = @'
$script:SwBuildTestTool = ${function:Invoke-SwBuildTool}
function Invoke-SwBuildTool {
    param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [hashtable]$Environment)
    $program = [System.IO.Path]::GetFileNameWithoutExtension($FilePath)
    if ($program -ne 'go') { return & $script:SwBuildTestTool @PSBoundParameters }
    $name = $ArgumentList[-1].Split('/')[-1]
    [System.IO.File]::AppendAllText($env:SWEEPR_BUILD_LOG, "go $($ArgumentList[0]) $name`n")
    $target = $ArgumentList[[array]::IndexOf($ArgumentList, '-o') + 1]
    foreach ($word in $ArgumentList) { if ($word -cmatch '\A-o=(.+)\z') { $target = $Matches[1] } }
    if (-not [System.IO.Path]::IsPathRooted($target)) { $target = [System.IO.Path]::Combine($WorkingDirectory, $target) }
    if ($env:SWEEPR_BUILD_FAIL -eq $name) {
        [System.IO.File]::WriteAllText($target, 'half a program')
        return [pscustomobject]@{ ExitCode = 2; Output = 'compile error' }
    }
    [System.IO.File]::WriteAllText($target, "built $name")
    [pscustomobject]@{ ExitCode = 0; Output = '' }
}
'@

    function script:Get-PathBelow([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }
    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = 'content') {
        $path = Get-PathBelow $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $Text)
    }

    # Old scripts would build, test or download on the computer that runs the tests.
    function script:Assert-NewScript([string]$Name) {
        foreach ($file in 'release-functions.ps1', $Name) {
            if (-not [System.IO.File]::Exists((Join-Path $script:Scripts $file))) { throw "scripts/$file is missing" }
        }
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:Scripts $Name), [ref]$null, [ref]$null)
        $found = $ast.Find({
                param($n)
                ($n -is [System.Management.Automation.Language.StringConstantExpressionAst] -or
                $n -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) -and $n.Value -like '*release-functions.ps1'
            }, $true)
        if (-not $found) { throw "scripts/$Name is not the new script: it is not started" }
    }

    # A repository with the scripts and the modules of this one and what else a release needs.
    function script:New-Repository([string]$Name) {
        Assert-NewScript $Name
        $work = [System.IO.Path]::GetFullPath((Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))))
        $root = Join-Path $work 'repository'
        foreach ($file in $script:Names) {
            $from = Join-Path $script:Scripts $file
            if ([System.IO.File]::Exists($from)) { Add-File $root "scripts/$file" ([System.IO.File]::ReadAllText($from)) }
        }
        [System.IO.File]::AppendAllText((Get-PathBelow $root 'scripts/release-functions.ps1'), "`r`n" + $script:StandIn + "`r`n")
        $lib = Join-Path $script:RepoRoot 'lib'
        foreach ($file in [System.IO.Directory]::GetFiles($lib, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $to = Join-Path $root ('lib' + $file.Substring($lib.Length))
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to)
        }
        foreach ($list in 'CHANGELOG.md', 'CHANGELOG.de.md') { Add-File $root $list "# Changelog`n`n## Unreleased`n- Start.`n" }
        foreach ($file in 'install.ps1', 'sweepr.ps1', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md', 'bin/update.ps1') {
            Add-File $root $file
        }
        Add-File $root 'VERSION' "1.4.12`n"
        $options = @('-c', 'core.autocrlf=false', '-c', 'core.safecrlf=false', '-c', 'user.name=Example', '-c', 'user.email=example@example.invalid', '-c', 'commit.gpgsign=false')
        foreach ($words in @(@('init', '-q'), @('add', '-A', '-f'), @('commit', '-q', '-m', 'start'))) {
            $result = Start-Program 'git' ((@($options + $words) | ForEach-Object { '"' + $_ + '"' }) -join ' ') $root
            if ($result.Code -ne 0) { throw "git failed: $($result.Text)" }
        }
        Add-File $root 'bin/analyze.exe' 'old analyze'
        Add-File $root 'bin/status.exe' 'old status'
        return @{ Root = $root; Work = $work; Log = (Join-Path $work 'tools.log') }
    }

    function script:Start-Program([string]$File, [string]$Arguments, [string]$Folder, [hashtable]$Environment = @{}) {
        $info = [System.Diagnostics.ProcessStartInfo]::new()
        $info.FileName = $File
        $info.Arguments = $Arguments
        $info.WorkingDirectory = $Folder
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        foreach ($name in 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE') { $info.EnvironmentVariables.Remove($name) }
        foreach ($name in $Environment.Keys) { $info.EnvironmentVariables[$name] = $Environment[$name] }
        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(90000)) {
            $process.Kill()
            throw "$File did not end"
        }
        $text = ($outputTask.Result + "`n" + $errorTask.Result) -replace '\x1B\[[0-9;]*[A-Za-z]', ''
        return [pscustomobject]@{ Code = $process.ExitCode; Text = $text }
    }

    # Runs a script of the copy from another current folder. Nothing may be fetched, should go be started after all.
    function script:Invoke-Script([hashtable]$Case, [string]$Name, [string]$Words = '', [hashtable]$Environment = @{}) {
        $values = @{ SWEEPR_BUILD_LOG = $Case.Log; SWEEPR_BUILD_FAIL = ''; GOPROXY = 'off'; GOTOOLCHAIN = 'local' }
        foreach ($key in $Environment.Keys) { $values[$key] = $Environment[$key] }
        $file = Get-PathBelow $Case.Root "scripts/$Name"
        return Start-Program $script:Shell ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $file + '" ' + $Words) $Case.Work $values
    }
    function script:Get-Log([hashtable]$Case) {
        if (-not [System.IO.File]::Exists($Case.Log)) { return '' }
        return @([System.IO.File]::ReadAllText($Case.Log).TrimEnd("`n").Split("`n") | Sort-Object) -join ', '
    }
    function script:Get-Programs([hashtable]$Case) {
        $folder = Join-Path $Case.Root 'bin'
        return @([System.IO.Directory]::GetFiles($folder) | Sort-Object | ForEach-Object {
                [System.IO.Path]::GetFileName($_) + '=' + [System.IO.File]::ReadAllText($_)
            }) -join ', '
    }
    function script:Get-Names([string]$Folder) {
        if (-not [System.IO.Directory]::Exists($Folder)) { return '' }
        $names = [string[]]@([System.IO.Directory]::GetFileSystemEntries($Folder) | ForEach-Object { [System.IO.Path]::GetFileName($_) })
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        return $names -join ', '
    }
    $script:Five = 'SHA256SUMS.txt, analyze-windows-x64.exe, status-windows-x64.exe, sweepr-1.4.12-x64-portable.zip, sweepr-1.4.12-x64.zip'
}

Describe 'build.ps1' {
    It 'RB-2 builds analyze and status into bin of its repository' {
        $case = New-Repository 'build.ps1'
        $result = Invoke-Script $case 'build.ps1'
        $result.Code | Should -Be 0 -Because $result.Text
        Get-Log $case | Should -BeExactly 'go build analyze, go build status'
        Get-Programs $case | Should -BeExactly 'analyze.exe=built analyze, status.exe=built status, update.ps1=content'
    }

    It 'RB-2 leaves <Name>.exe as it was and no other file behind when its build fails' -ForEach @(
        @{ Name = 'analyze' }
        @{ Name = 'status' }
    ) {
        $case = New-Repository 'build.ps1'
        $result = Invoke-Script $case 'build.ps1' '' @{ SWEEPR_BUILD_FAIL = $Name }
        $result.Code | Should -Be 1 -Because $result.Text
        [System.IO.File]::ReadAllText((Get-PathBelow $case.Root "bin/$Name.exe")) | Should -BeExactly "old $Name"
        Get-Names (Join-Path $case.Root 'bin') | Should -BeExactly 'analyze.exe, status.exe, update.ps1'
    }

    It 'RB-2 ends with exit code 1 and names Go when there is no Go' {
        $case = New-Repository 'build.ps1'
        # The real function instead of the stand-in, and a search path without go.
        [System.IO.File]::Copy((Join-Path $script:Scripts 'release-functions.ps1'), (Get-PathBelow $case.Root 'scripts/release-functions.ps1'), $true)
        $search = Join-Path $case.Work 'empty'
        $null = [System.IO.Directory]::CreateDirectory($search)
        if ([System.Environment]::OSVersion.Platform -eq [System.PlatformID]::Win32NT) { $search = [System.Environment]::SystemDirectory }
        $result = Invoke-Script $case 'build.ps1' '' @{ PATH = $search }
        $result.Code | Should -Be 1 -Because $result.Text
        $result.Text | Should -Match '\b[Gg]o\b'
        Get-Programs $case | Should -BeExactly 'analyze.exe=old analyze, status.exe=old status, update.ps1=content'
    }

    It 'RB-2 refuses the parameter <Word>' -ForEach @(
        @{ Word = '-Release' }
        @{ Word = '-Clean' }
    ) {
        $case = New-Repository 'build.ps1'
        $result = Invoke-Script $case 'build.ps1' $Word
        $result.Code | Should -Not -Be 0 -Because $result.Text
        Get-Log $case | Should -BeExactly ''
        Get-Programs $case | Should -BeExactly 'analyze.exe=old analyze, status.exe=old status, update.ps1=content'
    }
}

Describe 'build-release.ps1' {
    It 'RB-4 makes the release in the folder release of its repository' {
        $case = New-Repository 'build-release.ps1'
        $result = Invoke-Script $case 'build-release.ps1'
        $result.Code | Should -Be 0 -Because $result.Text
        Get-Names (Join-Path $case.Root 'release') | Should -BeExactly $script:Five
        Get-Log $case | Should -BeExactly 'go build analyze, go build status, go build sw'
        Get-Programs $case | Should -BeExactly 'analyze.exe=old analyze, status.exe=old status, update.ps1=content'
    }

    It 'RB-4 makes the release in the folder of -OutputFolder' {
        $case = New-Repository 'build-release.ps1'
        $out = Join-Path $case.Work 'out here'
        $result = Invoke-Script $case 'build-release.ps1' ('-OutputFolder "' + $out + '"')
        $result.Code | Should -Be 0 -Because $result.Text
        Get-Names $out | Should -BeExactly $script:Five
        [System.IO.Directory]::Exists((Join-Path $case.Root 'release')) | Should -BeFalse
    }

    It 'S-7 ends with exit code 1 and changes nothing when the output folder holds a file' {
        $case = New-Repository 'build-release.ps1'
        Add-File $case.Root 'release/mine.txt' 'my text'
        $result = Invoke-Script $case 'build-release.ps1'
        $result.Code | Should -Be 1 -Because $result.Text
        Get-Names (Join-Path $case.Root 'release') | Should -BeExactly 'mine.txt'
        [System.IO.File]::ReadAllText((Get-PathBelow $case.Root 'release/mine.txt')) | Should -BeExactly 'my text'
    }

    It 'S-5 ends with exit code 1 and without checksums when a build fails' {
        $case = New-Repository 'build-release.ps1'
        $result = Invoke-Script $case 'build-release.ps1' '' @{ SWEEPR_BUILD_FAIL = 'sw' }
        $result.Code | Should -Be 1 -Because $result.Text
        [System.IO.File]::Exists((Get-PathBelow $case.Root 'release/SHA256SUMS.txt')) | Should -BeFalse
    }

    It 'RB-8 refuses <Words>' -ForEach @(
        @{ Words = '-Version 9.9.9' }
        @{ Words = '-SkipTests' }
    ) {
        $case = New-Repository 'build-release.ps1'
        $result = Invoke-Script $case 'build-release.ps1' $Words
        $result.Code | Should -Not -Be 0 -Because $result.Text
        Get-Log $case | Should -BeExactly ''
        [System.IO.Directory]::Exists((Join-Path $case.Root 'release')) | Should -BeFalse
    }
}

Describe 'the build scripts' {
    It 'keeps <Name> in ASCII and starts no tests from it' -ForEach @(
        @{ Name = 'release-functions.ps1' }
        @{ Name = 'build.ps1' }
        @{ Name = 'build-release.ps1' }
    ) {
        $file = Join-Path $script:Scripts $Name
        [System.IO.File]::Exists($file) | Should -BeTrue
        @([System.IO.File]::ReadAllBytes($file) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
        ([System.IO.File]::ReadAllText($file) -match 'Invoke-Pester|\btest\.ps1') | Should -BeFalse
    }

    It 'no longer has <Name>' -ForEach @(
        @{ Name = 'scripts/new-release-zip.ps1' }
        @{ Name = 'scripts/write-checksums.ps1' }
        @{ Name = 'Makefile' }
    ) {
        Test-Path -LiteralPath (Get-PathBelow $script:RepoRoot $Name) | Should -BeFalse
    }
}
