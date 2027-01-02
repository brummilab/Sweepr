# Sweepr - tests for the parts of the trial run of a release that work on any computer: the protection of
# scripts/try-release.ps1, the stand-ins it puts into an installation and the replacement release for the
# update.
#
# try-release.ps1 is started with GITHUB_ACTIONS unset or wrong only. The release folder it gets holds an
# installer that writes one file and does nothing else.

BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    $script:Scripts = [System.IO.Path]::Combine($script:RepoRoot, 'scripts')
    $script:Functions = Join-Path $script:Scripts 'release-functions.ps1'
    $script:Shell = (Get-Process -Id $PID).Path
    Add-Type -AssemblyName System.IO.Compression
    if ([System.IO.File]::Exists($script:Functions)) { . $script:Functions }
    . ([System.IO.Path]::Combine($script:RepoRoot, 'lib', 'setup', 'recovery.ps1'))

    function script:Assert-Functions {
        if (-not [System.IO.File]::Exists($script:Functions)) { throw 'scripts/release-functions.ps1 is missing' }
    }

    function script:Get-PathBelow([string]$Root, [string]$Relative) {
        return [System.IO.Path]::Combine([string[]](@($Root) + $Relative.Split('/')))
    }

    function script:Add-File([string]$Root, [string]$Relative, [string]$Text = 'content') {
        $path = Get-PathBelow $Root $Relative
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($path))
        [System.IO.File]::WriteAllText($path, $Text, [System.Text.UTF8Encoding]::new($false))
    }

    function script:New-Folder {
        $path = [System.IO.Path]::GetFullPath((Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))))
        $null = [System.IO.Directory]::CreateDirectory($path)
        return $path
    }

    function script:Get-Hash([string]$Path) {
        return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
    }

    # A ZIP archive with / in its names, which also Windows PowerShell does not do by itself.
    function script:New-Zip([string]$Path, [System.Collections.IDictionary]$Files) {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew)
        try {
            $zip = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Create)
            try {
                foreach ($name in $Files.Keys) {
                    $sink = $zip.CreateEntry($name).Open()
                    try { $bytes = [byte[]]$Files[$name]; $sink.Write($bytes, 0, $bytes.Length) }
                    finally { $sink.Dispose() }
                }
            }
            finally { $zip.Dispose() }
        }
        finally { $stream.Dispose() }
    }

    function script:Read-Zip([string]$Path) {
        $found = [ordered]@{}
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $zip = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Read)
            try {
                foreach ($entry in $zip.Entries) {
                    $source = $entry.Open()
                    $bytes = [System.IO.MemoryStream]::new()
                    try { $source.CopyTo($bytes) }
                    finally { $source.Dispose() }
                    $found[$entry.FullName] = [System.Convert]::ToBase64String($bytes.ToArray())
                }
            }
            finally { $zip.Dispose() }
        }
        finally { $stream.Dispose() }
        return $found
    }

    # The files of a release, small but with every part that an installation needs.
    function script:Get-PackageContent([string]$Version, [string]$Installer = 'exit 0') {
        $text = @{
            'install.ps1' = $Installer
            'sweepr.ps1' = "'router'"
            'VERSION' = "$Version`n"
            'bin/analyze.exe' = 'analyze'
            'bin/status.exe' = 'status'
            'lib/setup/recovery.ps1' = "'recovery'"
            'lib/setup/swap.ps1' = "'swap'"
            'lib/setup/release.ps1' = "'release'"
        }
        $files = [ordered]@{}
        foreach ($name in ($text.Keys | Sort-Object)) { $files[$name] = [System.Text.Encoding]::ASCII.GetBytes($text[$name]) }
        $files['README.md'] = [byte[]](0..255)
        return $files
    }

    # A repository with the scripts and modules, a release folder and the file that its installer would write.
    function script:New-TryRun {
        $work = New-Folder
        $root = Join-Path $work 'repository'
        foreach ($file in 'release-functions.ps1', 'try-release.ps1') {
            $from = Join-Path $script:Scripts $file
            if ([System.IO.File]::Exists($from)) { Add-File $root "scripts/$file" ([System.IO.File]::ReadAllText($from)) }
        }
        $lib = Join-Path $script:RepoRoot 'lib'
        foreach ($file in [System.IO.Directory]::GetFiles($lib, '*.ps1', [System.IO.SearchOption]::AllDirectories)) {
            $to = Join-Path $root ('lib' + $file.Substring($lib.Length))
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($to))
            [System.IO.File]::Copy($file, $to)
        }
        $release = Join-Path $work 'release'
        $null = [System.IO.Directory]::CreateDirectory($release)
        $installer = "[System.IO.File]::WriteAllText(`$env:SWEEPR_TRY_MARKER, 'installed')"
        New-Zip (Join-Path $release 'sweepr-0.2.0-x64.zip') (Get-PackageContent '0.2.0' $installer)
        New-Zip (Join-Path $release 'sweepr-0.2.0-x64-portable.zip') ([ordered]@{ 'sweepr.portable' = [byte[]]@() })
        Add-File $release 'analyze-windows-x64.exe' 'analyze'
        Add-File $release 'status-windows-x64.exe' 'status'
        $sums = foreach ($name in 'analyze-windows-x64.exe', 'status-windows-x64.exe', 'sweepr-0.2.0-x64-portable.zip', 'sweepr-0.2.0-x64.zip') {
            "$(Get-Hash (Join-Path $release $name))  $name"
        }
        Add-File $release 'SHA256SUMS.txt' (($sums -join "`n") + "`n")
        $temp = Join-Path $work 'temp'
        $null = [System.IO.Directory]::CreateDirectory($temp)
        return @{ Work = $work; Root = $root; Release = $release; Temp = $temp; Marker = (Join-Path $work 'installed') }
    }

    function script:Get-Snapshot([string]$Folder) {
        $names = [string[]]@([System.IO.Directory]::GetFiles($Folder, '*', [System.IO.SearchOption]::AllDirectories))
        [System.Array]::Sort($names, [System.StringComparer]::Ordinal)
        return @($names | ForEach-Object { "$($_.Substring($Folder.Length)) $(Get-Hash $_)" }) -join "`n"
    }

    # Actions is the value of GITHUB_ACTIONS; $null leaves it unset.
    function script:Invoke-TryRun([hashtable]$Case, $Actions) {
        $file = Get-PathBelow $Case.Root 'scripts/try-release.ps1'
        if (-not [System.IO.File]::Exists($file)) { throw 'scripts/try-release.ps1 is missing' }
        $errors = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
        if ($errors) { throw "scripts/try-release.ps1 does not parse: $($errors[0].Message)" }
        if ([System.IO.File]::ReadAllText($file) -cnotmatch 'GITHUB_ACTIONS') { throw 'scripts/try-release.ps1 is not started: it does not look at GITHUB_ACTIONS' }

        $info = [System.Diagnostics.ProcessStartInfo]::new()
        $info.FileName = $script:Shell
        $info.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $file + '" -ReleaseFolder "' + $Case.Release + '"'
        $info.WorkingDirectory = $Case.Work
        $info.UseShellExecute = $false
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.EnvironmentVariables.Remove('GITHUB_ACTIONS')
        if ($null -ne $Actions) { $info.EnvironmentVariables['GITHUB_ACTIONS'] = $Actions }
        $info.EnvironmentVariables['SWEEPR_TRY_MARKER'] = $Case.Marker
        $info.EnvironmentVariables['SWEEPR_NO_OPLOG'] = '1'
        $info.EnvironmentVariables['HTTPS_PROXY'] = 'http://127.0.0.1:9'
        foreach ($name in 'TEMP', 'TMP') { $info.EnvironmentVariables[$name] = $Case.Temp }
        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        if (-not $process.WaitForExit(90000)) {
            $process.Kill()
            throw 'try-release.ps1 did not end'
        }
        return [pscustomobject]@{ Code = $process.ExitCode; Text = ($outputTask.Result + "`n" + $errorTask.Result) }
    }

    # An installation with its file list. release.ps1 ends without a line break.
    function script:New-Installation {
        $root = Join-Path (New-Folder) 'sweepr cli'
        Add-File $root 'VERSION' "0.2.0`n"
        Add-File $root 'lib/core/log.ps1' "function Test-SwInteractiveOutput { `$false }`r`n"
        Add-File $root 'lib/setup/release.ps1' "function Invoke-SwReleaseRequest { 'original' }`r`n# The end."
        Add-File $root 'lib/setup/removal.ps1' "function Get-Answer { Read-Host }`r`n"
        Add-File $root 'sweepr.ps1' "'router'`r`n"
        $lines = foreach ($name in 'VERSION', 'lib/core/log.ps1', 'lib/setup/release.ps1', 'lib/setup/removal.ps1', 'sweepr.ps1') {
            "$(Get-Hash (Get-PathBelow $root $name))  $name"
        }
        Add-File $root 'sweepr-files.txt' (($lines -join "`n") + "`n")
        return $root
    }

    function script:Get-ListLine([string]$Root) {
        return [System.IO.File]::ReadAllText((Join-Path $Root 'sweepr-files.txt')).Split("`n")
    }
}

Describe 'try-release.ps1' {
    It 'is written in ASCII' {
        $file = Join-Path $script:Scripts 'try-release.ps1'
        [System.IO.File]::Exists($file) | Should -BeTrue
        @([System.IO.File]::ReadAllBytes($file) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }

    It 'RE-1 ends with exit code 1 and changes nothing when GITHUB_ACTIONS is <Label>' -ForEach @(
        @{ Label = 'not set'; Value = $null }
        @{ Label = 'empty'; Value = '' }
        @{ Label = 'false'; Value = 'false' }
        @{ Label = '1'; Value = '1' }
    ) {
        $case = New-TryRun
        $before = Get-Snapshot $case.Release
        $result = Invoke-TryRun $case $Value
        $result.Code | Should -Be 1 -Because $result.Text
        [System.IO.File]::Exists($case.Marker) | Should -BeFalse -Because 'the installer must not have been started'
        Get-Snapshot $case.Release | Should -BeExactly $before
        @([System.IO.Directory]::GetFileSystemEntries($case.Temp, 'sweepr*')).Count | Should -Be 0
        @([System.IO.Directory]::GetFileSystemEntries($case.Work) | ForEach-Object { [System.IO.Path]::GetFileName($_) } | Sort-Object) -join ', ' |
            Should -BeExactly 'release, repository, temp'
    }

    It 'RE-1 ends with exit code 1 on a computer without Windows, also in GitHub Actions' -Skip:([System.Environment]::OSVersion.Platform -eq 'Win32NT') {
        $case = New-TryRun
        $result = Invoke-TryRun $case 'true'
        $result.Code | Should -Be 1 -Because $result.Text
        [System.IO.File]::Exists($case.Marker) | Should -BeFalse
    }
}

Describe 'Add-SwBuildStandIn' {
    BeforeAll {
        $script:Request = "function Invoke-SwReleaseRequest { 'stand-in' }"
    }

    It 'RE-6 appends the text, so that the stand-in applies after loading the file' {
        Assert-Functions
        $root = New-Installation
        $file = Get-PathBelow $root 'lib/setup/release.ps1'
        $original = [System.IO.File]::ReadAllText($file)
        Add-SwBuildStandIn -Root $root -File 'lib/setup/release.ps1' -Text $script:Request
        [System.IO.File]::ReadAllText($file).StartsWith($original, [System.StringComparison]::Ordinal) | Should -BeTrue
        & { param($Path) . $Path; Invoke-SwReleaseRequest } $file | Should -BeExactly 'stand-in'
    }

    It 'RE-6 writes the new hash into the line of the file and leaves every other line' {
        Assert-Functions
        $root = New-Installation
        $before = Get-ListLine $root
        Add-SwBuildStandIn -Root $root -File 'lib/setup/release.ps1' -Text $script:Request
        $after = Get-ListLine $root
        $after.Count | Should -Be $before.Count
        for ($i = 0; $i -lt $before.Count; $i++) {
            if ($before[$i].EndsWith('  lib/setup/release.ps1')) {
                $after[$i] | Should -BeExactly "$(Get-Hash (Get-PathBelow $root 'lib/setup/release.ps1'))  lib/setup/release.ps1"
                $after[$i] | Should -Not -BeExactly $before[$i]
            }
            else { $after[$i] | Should -BeExactly $before[$i] }
        }
    }

    It 'RE-9 keeps the list readable and right after stand-ins in two more files' {
        Assert-Functions
        $root = New-Installation
        Add-SwBuildStandIn -Root $root -File 'lib/core/log.ps1' -Text 'function Test-SwInteractiveOutput { $true }'
        Add-SwBuildStandIn -Root $root -File 'lib/setup/removal.ps1' -Text "function Read-Host { 'y' }"
        $list = Read-SwSetupFileList -Path (Join-Path $root 'sweepr-files.txt')
        $list | Should -Not -BeNullOrEmpty
        foreach ($name in $list.Keys) { $list[$name] | Should -BeExactly (Get-Hash (Get-PathBelow $root $name)) }
        & { param($Path) . $Path; Test-SwInteractiveOutput } (Get-PathBelow $root 'lib/core/log.ps1') | Should -BeTrue
        & { param($Path) . $Path; Get-Answer } (Get-PathBelow $root 'lib/setup/removal.ps1') | Should -BeExactly 'y'
    }
}

Describe 'New-SwBuildNextRelease' {
    BeforeAll {
        function script:New-Next([string]$Version) {
            Assert-Functions
            $work = New-Folder
            $archive = Join-Path $work "sweepr-$Version-x64.zip"
            New-Zip $archive (Get-PackageContent $Version)
            $output = Join-Path $work 'next release'
            $null = [System.IO.Directory]::CreateDirectory($output)
            $hash = Get-Hash $archive
            $result = New-SwBuildNextRelease -Archive $archive -OutputFolder $output
            return @{ Archive = $archive; Hash = $hash; Output = $output; Result = "$result" }
        }

        # The list of releases is the one file that is neither the archive nor the checksum file.
        function script:Get-ReleaseList([string]$Folder, [string]$Version) {
            $other = @([System.IO.Directory]::GetFiles($Folder) | Where-Object {
                    [System.IO.Path]::GetFileName($_) -notin "sweepr-$Version-x64.zip", 'SHA256SUMS.txt'
                })
            $other.Count | Should -Be 1
            return [System.IO.File]::ReadAllText($other[0])
        }
    }

    It 'RE-7 returns the next patch version of <From>, <To>' -ForEach @(
        @{ From = '0.2.0'; To = '0.2.1' }
        @{ From = '1.4.9'; To = '1.4.10' }
    ) {
        $next = New-Next $From
        $next.Result | Should -BeExactly $To
        [System.IO.File]::Exists((Join-Path $next.Output "sweepr-$To-x64.zip")) | Should -BeTrue
    }

    It 'RE-7 makes the same archive with another VERSION and leaves the given one' {
        $next = New-Next '0.2.0'
        $old = Read-Zip $next.Archive
        $new = Read-Zip (Join-Path $next.Output 'sweepr-0.2.1-x64.zip')
        @($new.Keys | Sort-Object) -join ', ' | Should -BeExactly (@($old.Keys | Sort-Object) -join ', ')
        foreach ($name in $old.Keys) {
            if ($name -ne 'VERSION') { $new[$name] | Should -BeExactly $old[$name] -Because $name }
        }
        [System.Text.Encoding]::ASCII.GetString([System.Convert]::FromBase64String($new['VERSION'])).Trim() | Should -BeExactly '0.2.1'
        Get-Hash $next.Archive | Should -BeExactly $next.Hash
    }

    It 'RE-7 makes an archive that the update accepts' {
        $next = New-Next '0.2.0'
        $stream = [System.IO.File]::OpenRead((Join-Path $next.Output 'sweepr-0.2.1-x64.zip'))
        try {
            $zip = [System.IO.Compression.ZipArchive]::new($stream, [System.IO.Compression.ZipArchiveMode]::Read)
            try { Get-SwReleaseArchiveProblem -Archive $zip -Version '0.2.1' | Should -BeNullOrEmpty }
            finally { $zip.Dispose() }
        }
        finally { $stream.Dispose() }
    }

    It 'RE-7 writes the checksum of the new archive into SHA256SUMS.txt' {
        $next = New-Next '0.2.0'
        $text = [System.IO.File]::ReadAllText((Join-Path $next.Output 'SHA256SUMS.txt'))
        Get-SwReleaseChecksum -Text $text -FileName 'sweepr-0.2.1-x64.zip' |
            Should -BeExactly (Get-Hash (Join-Path $next.Output 'sweepr-0.2.1-x64.zip'))
    }

    It 'RE-7 writes a list of releases from which the update picks the new one' {
        $next = New-Next '0.2.0'
        $release = Select-SwRelease -Json (Get-ReleaseList $next.Output '0.2.1')
        $release.Version | Should -BeExactly '0.2.1'
        $release.Tag | Should -BeExactly 'v0.2.1'
        $release.Assets | Should -Contain 'sweepr-0.2.1-x64.zip'
        $release.Assets | Should -Contain 'SHA256SUMS.txt'
    }
}
