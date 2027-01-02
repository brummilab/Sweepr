# Sweepr - functions for building a release
#
# Loading defines functions and loads the two modules whose checks the build applies to its own result:
# what the installer, the update and the tool download accept is decided by their code, not by a copy here.

. ([System.IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), 'lib', 'setup', 'release.ps1'))
. ([System.IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), 'lib', 'core', 'tui_binaries.ps1'))

# ============================================================================
# Tools, version and programs
# ============================================================================

function Get-SwBuildPath {
    # A path as the user means it: relative to the current location of PowerShell, which .NET does not know.
    param([string]$Path)

    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Invoke-SwBuildTool {
    # Starts go, git or gh and waits. Output is the standard output; the error output goes on to the console.
    # Environment holds variables for the program only; $null takes one away.
    param([string]$FilePath, [string[]]$ArgumentList, [string]$WorkingDirectory, [hashtable]$Environment)

    $program = $FilePath
    if (-not [System.IO.Path]::IsPathRooted($program)) {
        # Through the search path only: Windows would also look in the current folder.
        $found = @(Get-Command -Name $FilePath -CommandType Application -ErrorAction SilentlyContinue)
        if ($found.Count -eq 0) { throw "$FilePath was not found in the search path" }
        $program = $found[0].Source
    }

    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $program
    $info.Arguments = @($ArgumentList | ForEach-Object { ConvertTo-SwTuiArgument -Argument $_ }) -join ' '
    $info.WorkingDirectory = $WorkingDirectory
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
    if ($null -ne $Environment) {
        foreach ($name in $Environment.Keys) {
            if ($null -eq $Environment[$name]) { $info.EnvironmentVariables.Remove($name) }
            else { $info.EnvironmentVariables[$name] = [string]$Environment[$name] }
        }
    }

    try { $process = [System.Diagnostics.Process]::Start($info) }
    catch { throw "Cannot start ${FilePath}: $($_.Exception.Message)" }
    try {
        $output = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        return [pscustomobject]@{ ExitCode = $process.ExitCode; Output = [string]$output }
    }
    finally { $process.Dispose() }
}

function Get-SwBuildVersionPattern {
    # X.Y.Z, each number 0 to 99999 without a leading zero.
    $number = '(0|[1-9][0-9]{0,4})'
    return "$number\.$number\.$number"
}

function Get-SwBuildVersion {
    param([string]$Root)

    $path = [System.IO.Path]::Combine((Get-SwBuildPath $Root), 'VERSION')
    if (-not [System.IO.File]::Exists($path)) { throw "VERSION is missing: $path" }
    $text = [System.IO.File]::ReadAllText($path).Trim([char[]]" `t`r`n")
    if ($text -cnotmatch ('\A' + (Get-SwBuildVersionPattern) + '\z')) {
        throw "VERSION must be three numbers X.Y.Z, each 0 to 99999 without a leading zero. It reads: '$text'"
    }
    return $text
}

function Invoke-SwBuildProgram {
    # Builds one Go program for 64-bit Windows, without cgo, symbol table, debug data and local paths.
    param([string]$Root, [ValidateSet('analyze', 'status', 'sw')][string]$Name, [string]$OutFile)

    $result = Invoke-SwBuildTool -FilePath 'go' -WorkingDirectory (Get-SwBuildPath $Root) `
        -ArgumentList @('build', '-trimpath', '-ldflags', '-s -w', '-o', (Get-SwBuildPath $OutFile), "./cmd/$Name") `
        -Environment @{ CGO_ENABLED = '0'; GOOS = 'windows'; GOARCH = 'amd64' }
    if ($result.ExitCode -ne 0) {
        throw "go build of $Name failed with exit code $($result.ExitCode). $($result.Output)".TrimEnd()
    }
}

# ============================================================================
# Release files
# ============================================================================

function Get-SwBuildGitEnvironment {
    # For Invoke-SwBuildTool: takes away the variables that would point git at another repository.
    $environment = @{}
    foreach ($name in $script:SwTuiGitEnvironment) {
        if ($null -ne [System.Environment]::GetEnvironmentVariable($name)) { $environment[$name] = $null }
    }
    return $environment
}

function Get-SwBuildFiles {
    # The files of the repository that belong into the ZIP, with /, sorted by ordinal. Tracked means in the
    # index of Git. Whatever is unexpected is an error, so that nothing is left out without a word.
    param([string]$Root)

    $Root = Get-SwBuildPath $Root
    $listing = Invoke-SwBuildTool -FilePath 'git' -ArgumentList @('ls-files', '-s', '-z') -WorkingDirectory $Root -Environment (Get-SwBuildGitEnvironment)
    if ($listing.ExitCode -ne 0) { throw "git ls-files failed in $Root with exit code $($listing.ExitCode)" }

    $fixed = 'install.ps1', 'sweepr.ps1', 'VERSION', 'LICENSE', 'NOTICE.md', 'README.md', 'README.de.md', 'CHANGELOG.md', 'CHANGELOG.de.md'
    $files = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($line in $listing.Output.Split([char]0)) {
        if (-not $line) { continue }
        # <mode> <object> <stage> <tab> <path>
        $name = $line.Substring($line.IndexOf([char]9) + 1)
        if ($name -cmatch '[^\x20-\x7E]') { throw "$name has characters outside ASCII" }
        if (-not [System.IO.File]::Exists([System.IO.Path]::Combine($Root, $name))) {
            throw "$name is tracked by Git but missing in the working folder"
        }
        if ($fixed -cnotcontains $name) {
            if ($name -notmatch '\A(bin|lib)/') { continue }
            if ($name -cnotmatch '\A(bin/[^/]+|lib/(.+/)?[^/]+)\.ps1\z') {
                throw "$name is below bin or lib but is not a script that a release takes along"
            }
        }
        # A link would put the content of another file into the ZIP.
        if (-not $line.StartsWith('100', [System.StringComparison]::Ordinal)) { throw "$name is not a regular file in Git" }
        $null = $files.Add($name)
    }

    foreach ($name in $fixed) {
        if (-not $files.Contains($name)) { throw "$name is missing or not tracked by Git" }
    }
    $sorted = [string[]]@($files)
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    foreach ($folder in 'bin/', 'lib/') {
        if (@($sorted | Where-Object { $_.StartsWith($folder, [System.StringComparison]::Ordinal) }).Count -eq 0) {
            throw "There is no tracked script below $folder"
        }
    }
    return $sorted
}

function New-SwBuildArchive {
    # A ZIP of all files below SourceDir: at the top of the archive, with /, sorted by ordinal and without
    # entries for folders. An existing Destination is an error.
    param([string]$SourceDir, [string]$Destination)

    Add-Type -AssemblyName System.IO.Compression
    $separator = [System.IO.Path]::DirectorySeparatorChar
    $source = (Get-SwBuildPath $SourceDir).TrimEnd($separator) + $separator
    $names = [string[]]@([System.IO.Directory]::GetFiles($source, '*', [System.IO.SearchOption]::AllDirectories) |
            ForEach-Object { $_.Substring($source.Length).Replace($separator, [char]'/') })
    [System.Array]::Sort($names, [System.StringComparer]::Ordinal)

    $stream = [System.IO.File]::Open((Get-SwBuildPath $Destination), [System.IO.FileMode]::CreateNew)
    try {
        $archive = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($name in $names) {
                $file = [System.IO.Path]::Combine($source, $name)
                $entry = $archive.CreateEntry($name, [System.IO.Compression.CompressionLevel]::Optimal)
                $entry.LastWriteTime = [System.IO.File]::GetLastWriteTime($file)
                $from = [System.IO.File]::OpenRead($file)
                try {
                    $to = $entry.Open()
                    try { $from.CopyTo($to) }
                    finally { $to.Dispose() }
                }
                finally { $from.Dispose() }
            }
        }
        finally { $archive.Dispose() }
    }
    finally { $stream.Dispose() }
}

function New-SwBuildChecksums {
    # Writes SHA256SUMS.txt for the named files of Folder, in the form of sha256sum.
    param([string]$Folder, [string[]]$Name)

    $Folder = Get-SwBuildPath $Folder
    $sorted = [string[]]$Name.Clone()
    [System.Array]::Sort($sorted, [System.StringComparer]::Ordinal)
    $text = ''
    foreach ($item in $sorted) {
        $path = [System.IO.Path]::Combine($Folder, $item)
        if (-not [System.IO.File]::Exists($path)) { throw "$item is missing in $Folder" }
        $text += (Get-SwFileSha256 -Path $path) + '  ' + $item + "`n"
    }
    [System.IO.File]::WriteAllText([System.IO.Path]::Combine($Folder, 'SHA256SUMS.txt'), $text, [System.Text.Encoding]::ASCII)
}

function Get-SwBuildEntryNames {
    param([string]$Path)

    $archive = New-Object System.IO.Compression.ZipArchive([System.IO.File]::OpenRead($Path))
    try { return @($archive.Entries | ForEach-Object { $_.FullName }) }
    finally { $archive.Dispose() }
}

function New-SwBuildPackage {
    # All files of a release in OutputFolder, which is missing or empty. SHA256SUMS.txt is written last and
    # only stays when the code of the installer and of the tool download accepts the result.
    param([string]$Root, [string]$OutputFolder)

    $Root = Get-SwBuildPath $Root
    $OutputFolder = Get-SwBuildPath $OutputFolder
    $version = Get-SwBuildVersion -Root $Root
    $files = @(Get-SwBuildFiles -Root $Root)
    if ([System.IO.File]::Exists($OutputFolder) -or
        ([System.IO.Directory]::Exists($OutputFolder) -and @([System.IO.Directory]::GetFileSystemEntries($OutputFolder)).Count -gt 0)) {
        throw "The output folder must be missing or empty: $OutputFolder"
    }
    $null = [System.IO.Directory]::CreateDirectory($OutputFolder)

    $zip = "sweepr-$version-x64.zip"
    $portable = "sweepr-$version-x64-portable.zip"
    $programs = 'analyze-windows-x64.exe', 'status-windows-x64.exe'
    $zipPath = [System.IO.Path]::Combine($OutputFolder, $zip)
    $portablePath = [System.IO.Path]::Combine($OutputFolder, $portable)
    $work = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'sweepr-build-' + [guid]::NewGuid().ToString('N'))
    $stage = [System.IO.Path]::Combine($work, 'stage')
    try {
        $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::Combine($stage, 'bin'))
        foreach ($file in $files) {
            $target = [System.IO.Path]::Combine($stage, $file)
            $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($target))
            [System.IO.File]::Copy([System.IO.Path]::Combine($Root, $file), $target)
        }
        # The programs of the release and those in the ZIP files are the same bytes.
        foreach ($name in 'analyze', 'status') {
            $built = [System.IO.Path]::Combine($OutputFolder, "$name-windows-x64.exe")
            Invoke-SwBuildProgram -Root $Root -Name $name -OutFile $built
            [System.IO.File]::Copy($built, [System.IO.Path]::Combine($stage, 'bin', "$name.exe"))
        }
        $launcher = [System.IO.Path]::Combine($stage, 'sw.exe')
        Invoke-SwBuildProgram -Root $Root -Name sw -OutFile $launcher
        if (-not [System.IO.File]::Exists($launcher)) { throw 'go build of sw left no sw.exe' }

        New-SwBuildArchive -SourceDir $stage -Destination $zipPath
        $note = "This file switches on the portable mode of Sweepr.`r`n" +
        "Sweepr then keeps its data in the folder data next to this file.`r`n" +
        "Delete this file to switch the portable mode off.`r`n"
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($stage, 'sweepr.portable'), $note, [System.Text.Encoding]::ASCII)
        New-SwBuildArchive -SourceDir $stage -Destination $portablePath

        $archive = New-Object System.IO.Compression.ZipArchive([System.IO.File]::OpenRead($zipPath))
        try { $problem = Get-SwReleaseArchiveProblem -Archive $archive -Version $version }
        finally { $archive.Dispose() }
        if ($problem) { throw "The installer would refuse ${zip}: $problem" }
        $names = @(Get-SwBuildEntryNames -Path $zipPath)
        $carried = @(Get-SwBuildEntryNames -Path $portablePath)
        if ($carried.Count -ne $names.Count + 1 -or $carried -cnotcontains 'sweepr.portable' -or
            @($names | Where-Object { $carried -cnotcontains $_ }).Count -gt 0) {
            throw "$portable does not hold the files of $zip and sweepr.portable"
        }
        foreach ($path in $zipPath, $portablePath) {
            if ([System.IO.FileInfo]::new($path).Length -gt 100MB) { throw "$path is larger than 100 MiB" }
        }

        New-SwBuildChecksums -Folder $OutputFolder -Name ($programs + $zip + $portable)
        $sumsPath = [System.IO.Path]::Combine($OutputFolder, 'SHA256SUMS.txt')
        try {
            $sums = [System.IO.File]::ReadAllText($sumsPath)
            foreach ($name in $zip, $portable) {
                $actual = Get-SwFileSha256 -Path ([System.IO.Path]::Combine($OutputFolder, $name))
                if ((Get-SwReleaseChecksum -Text $sums -FileName $name) -cne $actual) { throw "The installer would not find the checksum of $name" }
            }
            foreach ($name in $programs) {
                $actual = Get-SwFileSha256 -Path ([System.IO.Path]::Combine($OutputFolder, $name))
                if ((Get-SwPublishedChecksum -SumsText $sums -AssetName $name) -cne $actual) { throw "The tool download would not find the checksum of $name" }
            }
        }
        catch {
            [System.IO.File]::Delete($sumsPath)
            throw
        }
    }
    finally {
        try { if ([System.IO.Directory]::Exists($work)) { [System.IO.Directory]::Delete($work, $true) } }
        catch { Write-Warning "The temporary folder could not be removed: $work" }
    }
}

# ============================================================================
# Change lists and release text
# ============================================================================

function Get-SwBuildChangelogBlocks {
    # The second level headings of a change list, each with the lines below it.
    param([string]$Text)

    $blocks = New-Object System.Collections.Generic.List[object]
    $lines = $null
    foreach ($line in $Text.Replace("`r`n", "`n").Split("`n")) {
        if ($line.StartsWith('## ', [System.StringComparison]::Ordinal)) {
            $lines = New-Object System.Collections.Generic.List[string]
            $blocks.Add([pscustomobject]@{ Heading = $line.TrimEnd(); Lines = $lines })
        }
        elseif ($null -ne $lines) { $lines.Add($line) }
    }
    return $blocks.ToArray()
}

function Get-SwBuildChangelogProblem {
    # The first fault of the two change lists, or $null. With a Version, the lists must also be ready for the
    # release of it: its section comes first in both.
    param([string]$English, [string]$German, [string]$Version)

    $lists = @(
        @{ Label = 'English (CHANGELOG.md)'; Text = $English; Unreleased = 'Unreleased' }
        @{ Label = 'German (CHANGELOG.de.md)'; Text = $German; Unreleased = 'Unver' + [char]0x00F6 + 'ffentlicht' }
    )
    $heading = '\A## (?<version>' + (Get-SwBuildVersionPattern) + ') - (?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})\z'
    $sequences = @()
    foreach ($list in $lists) {
        # Per section 'Unreleased' or '<version> - <date>', which must be the same in both languages.
        $sections = New-Object System.Collections.Generic.List[string]
        $previous = $null
        foreach ($block in @(Get-SwBuildChangelogBlocks -Text $list.Text)) {
            $where = "$($list.Label): section '$($block.Heading)'"
            if ($block.Heading -cmatch ('\A## ' + $list.Unreleased + '\z')) {
                if ($sections.Count -gt 0) { return "$where must come first and only once" }
                $sections.Add('Unreleased')
            }
            elseif ($block.Heading -cmatch $heading) {
                $number = [version]$Matches['version']
                $date = $Matches['date']
                $parsed = [datetime]::MinValue
                if (-not [datetime]::TryParseExact($date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) {
                    return "$where has a date that does not exist"
                }
                if ($null -ne $previous -and $number -ge $previous) { return "$where must be older than the section above it" }
                $previous = $number
                $sections.Add("$number - $date")
            }
            else { return "$($list.Label): unknown heading '$($block.Heading)'" }
            if (@($block.Lines | Where-Object { $_.StartsWith('- ', [System.StringComparison]::Ordinal) }).Count -eq 0) {
                return "$where has no line that starts with '- '"
            }
        }
        $sequences += , $sections.ToArray()
    }

    $left = $sequences[0]
    $right = $sequences[1]
    for ($i = 0; $i -lt [Math]::Max($left.Count, $right.Count); $i++) {
        $a = 'no further section'
        $b = 'no further section'
        if ($i -lt $left.Count) { $a = $left[$i] }
        if ($i -lt $right.Count) { $b = $right[$i] }
        if ($a -cne $b) { return "The change lists differ: CHANGELOG.md has '$a' where CHANGELOG.de.md has '$b'" }
    }

    if ($Version -and ($left.Count -eq 0 -or -not $left[0].StartsWith("$Version - ", [System.StringComparison]::Ordinal))) {
        return "The first section of both change lists must be $Version with its date"
    }
    return $null
}

function Get-SwBuildChangelogSection {
    # The lines of the section of Version without blank lines at its ends, or $null when there is none.
    param([string]$Text, [string]$Version)

    foreach ($block in @(Get-SwBuildChangelogBlocks -Text $Text)) {
        if ($block.Heading -cnotmatch ('\A## ' + [regex]::Escape($Version) + '(\s|\z)')) { continue }
        return (($block.Lines -join "`n") -replace '\A(\s*\n)+', '').TrimEnd()
    }
    return $null
}

function Get-SwBuildNotes {
    # The text of a release: the section of the change list, then how to get the version.
    param([string]$Section, [string]$Version)

    $lines = @(
        $Section
        ''
        "German change list: https://github.com/brummilab/sweepr/blob/v$Version/CHANGELOG.de.md"
        ''
        '## Install'
        ''
        'In PowerShell, not as administrator:'
        ''
        '```powershell'
        'irm https://raw.githubusercontent.com/brummilab/Sweepr/main/quick-install.ps1 | iex'
        '```'
        ''
        'An existing installation is updated with `sw update`, unless the list above says otherwise.'
        ''
        '`SHA256SUMS.txt` holds the SHA-256 of both ZIP files and both programs. The files are not signed.'
    )
    return ($lines -join "`n") + "`n"
}

# ============================================================================
# Conditions of a release
# ============================================================================

function Get-SwBuildRunState {
    # The state of the run of one workflow for the push of a commit to main, from the answer of the GitHub
    # API: Green, Waiting, Missing or Failed, and the address of the run. An answer that cannot be read is
    # an error, so that it never counts as green.
    param([string]$Json, [string]$Sha)

    $unreadable = 'The answer is not a list of runs'
    # Windows PowerShell and PowerShell 7 convert lists differently, so the text says what it is.
    if (-not $Json.TrimStart().StartsWith('{', [System.StringComparison]::Ordinal)) { throw $unreadable }
    $answer = ConvertFrom-Json -InputObject $Json -ErrorAction Stop
    if ($answer.workflow_runs -isnot [System.Array]) { throw $unreadable }

    $newest = $null
    foreach ($run in $answer.workflow_runs) {
        # Asked for these, and looked at again: a run of anything else says nothing about the commit.
        if ($run.head_sha -cne $Sha -or $run.event -cne 'push' -or $run.head_branch -cne 'main') { continue }
        # A repeated run keeps its number and shows the state of the last attempt.
        if ($null -eq $newest -or [long]$run.run_number -gt [long]$newest.run_number) { $newest = $run }
    }

    $state = 'Failed'
    if ($null -eq $newest) { $state = 'Missing' }
    elseif ($newest.status -cne 'completed') { $state = 'Waiting' }
    elseif ($newest.conclusion -ceq 'success') { $state = 'Green' }
    $url = $null
    if ($null -ne $newest) { $url = [string]$newest.html_url }
    return [pscustomobject]@{ State = $state; Url = $url }
}

# ============================================================================
# Trial run of a release
# ============================================================================

function New-SwBuildNextRelease {
    # The release that the trial run updates to: the ZIP file of this one with the next patch version, its
    # checksum file and a list of releases as the API returns it. Returns the version.
    param([string]$Archive, [string]$OutputFolder)

    Add-Type -AssemblyName System.IO.Compression
    $OutputFolder = Get-SwBuildPath $OutputFolder
    $draft = [System.IO.Path]::Combine($OutputFolder, 'next.zip')
    [System.IO.File]::Copy((Get-SwBuildPath $Archive), $draft)
    $stream = [System.IO.File]::Open($draft, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite)
    try {
        $zip = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Update)
        try {
            $entry = $zip.GetEntry('VERSION')
            $reader = New-Object System.IO.StreamReader($entry.Open())
            try { $text = $reader.ReadToEnd() }
            finally { $reader.Dispose() }
            $current = $text.Trim()
            if ($current -cnotmatch ('\A' + (Get-SwBuildVersionPattern) + '\z')) { throw "VERSION in the archive is not a version: '$current'" }
            $number = [version]$current
            $next = '{0}.{1}.{2}' -f $number.Major, $number.Minor, ($number.Build + 1)

            $entry.Delete()
            $writer = New-Object System.IO.StreamWriter($zip.CreateEntry('VERSION').Open(), [System.Text.Encoding]::ASCII)
            try { $writer.Write($text.Replace($current, $next)) }
            finally { $writer.Dispose() }
        }
        finally { $zip.Dispose() }
    }
    finally { $stream.Dispose() }

    $name = "sweepr-$next-x64.zip"
    [System.IO.File]::Move($draft, [System.IO.Path]::Combine($OutputFolder, $name))
    New-SwBuildChecksums -Folder $OutputFolder -Name $name
    $release = [ordered]@{
        tag_name = "v$next"; draft = $false; prerelease = $false
        assets = @(@{ name = $name; state = 'uploaded' }, @{ name = 'SHA256SUMS.txt'; state = 'uploaded' })
    }
    [System.IO.File]::WriteAllText([System.IO.Path]::Combine($OutputFolder, 'releases.json'),
        (ConvertTo-Json -InputObject @($release) -Depth 4), [System.Text.Encoding]::ASCII)
    return $next
}

function Add-SwBuildStandIn {
    # Appends Text to a file of an installation and writes its new hash into the file list, so that the
    # update and the removal still take the file for one that Sweepr installed.
    param([string]$Root, [string]$File, [string]$Text)

    $Root = Get-SwBuildPath $Root
    $path = [System.IO.Path]::Combine($Root, $File)
    $list = [System.IO.Path]::Combine($Root, 'sweepr-files.txt')
    $lines = [System.IO.File]::ReadAllText($list).Split("`n")
    # A line is 64 characters of hash, two spaces and the name.
    $found = @(0..($lines.Count - 1) | Where-Object { $lines[$_].Length -gt 66 -and $lines[$_].Substring(66) -ceq $File })
    if ($found.Count -ne 1) { throw "$File is not in the file list of $Root" }

    [System.IO.File]::AppendAllText($path, "`r`n$Text`r`n")
    $lines[$found[0]] = (Get-SwFileSha256 -Path $path) + '  ' + $File
    [System.IO.File]::WriteAllText($list, ($lines -join "`n"), [System.Text.Encoding]::ASCII)
}
