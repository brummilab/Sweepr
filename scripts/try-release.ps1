# Sweepr - trial run of the finished files of a release
#
#   try-release.ps1 -ReleaseFolder <folder with the five files>
#
# Installs Sweepr from the ZIP file into the default folder, runs it, updates it, removes it and starts the
# portable ZIP file. It changes the profile, the PATH and the start menu of the user, so it runs only on a
# computer of GitHub Actions that is thrown away afterwards. The first step that does not give exactly what
# is expected ends it with exit code 1.

#Requires -Version 5.1
param([string]$ReleaseFolder)

$ErrorActionPreference = 'Stop'
if ($args.Count -gt 0 -or -not $ReleaseFolder) {
    Write-Host 'Usage: try-release.ps1 -ReleaseFolder <folder with the files of a release>' -ForegroundColor Red
    exit 1
}
if ($env:GITHUB_ACTIONS -cne 'true' -or [System.Environment]::OSVersion.Platform -ne 'Win32NT') {
    Write-Host 'try-release.ps1 changes the user profile and runs only on a Windows computer of GitHub Actions. Nothing was changed.' -ForegroundColor Red
    exit 1
}
$install = [System.IO.Path]::Combine([System.Environment]::GetFolderPath('LocalApplicationData'), 'Programs', 'sweepr-cli')
if (Test-Path -LiteralPath $install) {
    Write-Host "Sweepr is already installed in $install. Nothing was changed." -ForegroundColor Red
    exit 1
}

$step = 'Preparation'
$last = $null

function Start-Step {
    param([string]$Name)

    $script:step = $Name
    $script:last = $null
    Write-Host "== $Name"
}

function Assert-That {
    param([bool]$Condition, [string]$Message)

    if (-not $Condition) { throw $Message }
}

function Invoke-Program {
    # Runs a program without console input for at most 10 minutes. It must end with exit code 0 and an empty
    # error output. Returns the standard output; the last run is kept for the report of a failure.
    param([string]$FileName, [string]$Arguments)

    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $FileName
    $info.Arguments = $Arguments
    $info.WorkingDirectory = $work
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    Write-Host "$FileName $Arguments"
    $script:last = @{ Command = "$FileName $Arguments"; ExitCode = 'none'; Output = ''; Errors = '' }

    $process = [System.Diagnostics.Process]::Start($info)
    $process.StandardInput.Close()
    # Collected as it arrives, so that the report also has the output of a program that does not end.
    $output = New-Object System.IO.MemoryStream
    $errors = New-Object System.IO.MemoryStream
    $copies = [System.Threading.Tasks.Task[]]@(
        $process.StandardOutput.BaseStream.CopyToAsync($output), $process.StandardError.BaseStream.CopyToAsync($errors))
    $ended = $process.WaitForExit(600000)
    if (-not $ended) {
        $process.Kill()
        $null = $process.WaitForExit(30000)
    }
    $complete = [System.Threading.Tasks.Task]::WaitAll($copies, 30000)
    $script:last.Output = [System.Text.Encoding]::UTF8.GetString($output.ToArray()).TrimStart([char]0xFEFF)
    $script:last.Errors = [System.Text.Encoding]::UTF8.GetString($errors.ToArray()).TrimStart([char]0xFEFF)
    Assert-That $ended 'The program did not end within 10 minutes and was stopped.'
    $script:last.ExitCode = $process.ExitCode
    Assert-That $complete 'The output of the program did not end: a program that it started still runs.'
    Assert-That ($process.ExitCode -eq 0) "Exit code $($process.ExitCode) instead of 0."
    Assert-That (-not $script:last.Errors.Trim()) 'The error output is not empty.'
    return $script:last.Output
}

function Invoke-Script {
    # A script in the shell that runs this one.
    param([string]$File, [string]$Arguments)

    return Invoke-Program -FileName $shell -Arguments "-NoProfile -ExecutionPolicy Bypass -File `"$File`" $Arguments"
}

function Invoke-Sw {
    # sw as a user starts it, through sw.cmd and cmd.exe.
    param([string]$Arguments)

    $launcher = [System.IO.Path]::Combine($install, 'sw.cmd')
    return Invoke-Program -FileName $cmd -Arguments "/d /s /c `"`"$launcher`" $Arguments`""
}

function Assert-Version {
    param([string]$Output, [string]$Expected)

    Assert-That ($Output -cmatch ('(?m)^Sweepr version ' + [regex]::Escape($Expected) + '\r?$')) "The version is not $Expected."
}

function Assert-Json {
    param([string]$Output)

    Assert-That $Output.TrimStart().StartsWith('{') 'The output is not a JSON document.'
    $null = ConvertFrom-Json -InputObject $Output
}

function Expand-Zip {
    # Unpacks a ZIP file with the code of the update, which refuses entries that leave the folder.
    param([string]$Archive, [string]$Destination, [string]$CheckVersion)

    $null = [System.IO.Directory]::CreateDirectory($Destination)
    $zip = New-Object System.IO.Compression.ZipArchive([System.IO.File]::OpenRead($Archive))
    try {
        if ($CheckVersion) {
            $problem = Get-SwReleaseArchiveProblem -Archive $zip -Version $CheckVersion
            Assert-That (-not $problem) "The update would refuse the archive: $problem"
        }
        Expand-SwReleaseArchive -Archive $zip -Destination $Destination -Created (New-Object System.Collections.Generic.List[string])
    }
    finally { $zip.Dispose() }
}

function Get-UserPathEntries {
    return @(([string][System.Environment]::GetEnvironmentVariable('Path', 'User')).Split(';') | ForEach-Object { $_.TrimEnd('\') })
}

function Get-Snapshot {
    # What sw remove must not change in a dry run.
    $files = [string[]]@([System.IO.Directory]::GetFiles($install, '*', [System.IO.SearchOption]::AllDirectories))
    [System.Array]::Sort($files, [System.StringComparer]::Ordinal)
    $lines = @($files | ForEach-Object { "$_ $(Get-SwFileSha256 -Path $_)" })
    $lines += [string][System.Environment]::GetEnvironmentVariable('Path', 'User')
    if ([System.IO.File]::Exists($shortcut)) { $lines += Get-SwFileSha256 -Path $shortcut }
    return $lines -join "`n"
}

function Assert-Installation {
    # What has to be there after the installation and again after the update: what the ZIP file holds, without
    # the change lists and sw.exe, and the two launchers, each as the file list says, the PATH entry and the
    # shortcut. Only VERSION is judged by the version it names, which the update raises.
    param([string]$Version)

    $list = Read-SwSetupFileList -Path ([System.IO.Path]::Combine($install, 'sweepr-files.txt'))
    Assert-That ($null -ne $list) 'There is no valid file list.'
    $files = @([System.IO.Directory]::GetFiles($package, '*', [System.IO.SearchOption]::AllDirectories) |
            ForEach-Object { $_.Substring($package.Length + 1).Replace('\', '/') } |
            Where-Object { $_ -cnotmatch '\A(CHANGELOG(\.de)?\.md|sw\.exe)\z' })
    $wanted = [string[]]@($files + 'sw.cmd' + 'sweepr.cmd')
    $listed = [string[]]@($list.Keys)
    [System.Array]::Sort($wanted, [System.StringComparer]::Ordinal)
    [System.Array]::Sort($listed, [System.StringComparer]::Ordinal)
    Assert-That (($listed -join '|') -ceq ($wanted -join '|')) "The file list names '$($listed -join ', ')' instead of '$($wanted -join ', ')'."
    foreach ($name in $listed) {
        $file = [System.IO.Path]::Combine($install, $name)
        Assert-That ([System.IO.File]::Exists($file)) "$name is missing."
        $hash = Get-SwFileSha256 -Path $file
        Assert-That ($hash -ceq $list[$name]) "$name does not have the hash of the file list."
        if ($name -ceq 'VERSION') {
            Assert-That ([System.IO.File]::ReadAllText($file).Trim() -ceq $Version) "VERSION does not name $Version."
        }
        elseif ($files -ccontains $name) {
            Assert-That ($hash -ceq (Get-SwFileSha256 -Path ([System.IO.Path]::Combine($package, $name)))) "$name is not the file of the ZIP file."
        }
    }
    Assert-That ((Get-UserPathEntries) -contains $install) 'The PATH of the user does not name the program folder.'
    Assert-That ([System.IO.File]::Exists($shortcut)) 'There is no start menu shortcut.'
}

try {
    . ([System.IO.Path]::Combine($PSScriptRoot, 'release-functions.ps1'))
    . ([System.IO.Path]::Combine((Split-Path -Parent $PSScriptRoot), 'lib', 'setup', 'recovery.ps1'))
    Add-Type -AssemblyName System.IO.Compression
    $release = Get-SwBuildPath $ReleaseFolder
    $version = Get-SwBuildVersion -Root (Split-Path -Parent $PSScriptRoot)
    $shell = (Get-Process -Id $PID).Path
    $cmd = [System.IO.Path]::Combine([System.Environment]::SystemDirectory, 'cmd.exe')
    $shortcut = [System.IO.Path]::Combine([System.Environment]::GetFolderPath('Programs'), 'Sweepr CLI.lnk')
    # A new folder of its own; it stays, as the computer is thrown away.
    $work = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), 'sweepr-try-' + [guid]::NewGuid().ToString('N'))
    $null = [System.IO.Directory]::CreateDirectory($work)

    Start-Step 'Files of the release'
    $zipName = "sweepr-$version-x64.zip"
    $portableName = "sweepr-$version-x64-portable.zip"
    $programs = 'analyze-windows-x64.exe', 'status-windows-x64.exe'
    $expected = [string[]]@($programs + $zipName + $portableName + 'SHA256SUMS.txt')
    $present = [string[]]@([System.IO.Directory]::GetFileSystemEntries($release) | ForEach-Object { [System.IO.Path]::GetFileName($_) })
    [System.Array]::Sort($expected, [System.StringComparer]::Ordinal)
    [System.Array]::Sort($present, [System.StringComparer]::Ordinal)
    Assert-That (($present -join '|') -ceq ($expected -join '|')) "The folder holds '$($present -join ', ')' instead of '$($expected -join ', ')'."
    $sums = [System.IO.File]::ReadAllText([System.IO.Path]::Combine($release, 'SHA256SUMS.txt'))
    foreach ($name in $zipName, $portableName) {
        $actual = Get-SwFileSha256 -Path ([System.IO.Path]::Combine($release, $name))
        Assert-That ((Get-SwReleaseChecksum -Text $sums -FileName $name) -ceq $actual) "$name does not match SHA256SUMS.txt."
    }
    foreach ($name in $programs) {
        $actual = Get-SwFileSha256 -Path ([System.IO.Path]::Combine($release, $name))
        Assert-That ((Get-SwPublishedChecksum -SumsText $sums -AssetName $name) -ceq $actual) "$name does not match SHA256SUMS.txt."
    }
    $zipPath = [System.IO.Path]::Combine($release, $zipName)
    $package = [System.IO.Path]::Combine($work, 'release files')
    Expand-Zip -Archive $zipPath -Destination $package -CheckVersion $version

    Start-Step 'Installation'
    $null = Invoke-Script -File ([System.IO.Path]::Combine($package, 'install.ps1')) -Arguments '-NoPrompt -Components path,shortcut,analyze,status'
    Assert-Installation -Version $version

    Start-Step 'Commands'
    Assert-Version (Invoke-Sw '--version') $version
    Assert-Json (Invoke-Sw 'status --json')
    $null = Invoke-Sw 'clean --dry-run'

    Start-Step 'Command in a new terminal'
    # Only what a terminal opened now would get from the registry. Set for this process and inherited, as
    # .NET Framework cannot list an environment that holds both Path and PATH.
    $searchPath = $env:PATH
    try {
        $env:PATH = [System.Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [System.Environment]::GetEnvironmentVariable('Path', 'User')
        Assert-Version (Invoke-Program -FileName $cmd -Arguments '/d /s /c "sw --version"') $version
    }
    finally { $env:PATH = $searchPath }

    Start-Step 'Programs'
    $null = Invoke-Script -File ([System.IO.Path]::Combine($PSScriptRoot, 'check-programs.ps1')) -Arguments "-Folder `"$([System.IO.Path]::Combine($install, 'bin'))`""

    # The release to update to is not on GitHub: the installation gets its answers from a folder.
    Start-Step 'Update'
    $next = [System.IO.Path]::Combine($work, 'next release')
    $null = [System.IO.Directory]::CreateDirectory($next)
    $nextVersion = New-SwBuildNextRelease -Archive $zipPath -OutputFolder $next
    $request = @'
function Invoke-SwReleaseRequest {
    param([string]$Address, [long]$MaximumBytes, [string]$OutFile)

    $download = 'https://github.com/brummilab/sweepr/releases/download/v<version>/'
    if ($Address -ceq 'https://api.github.com/repos/brummilab/sweepr/releases?per_page=100') { $name = 'releases.json' }
    elseif ($Address -ceq ($download + 'SHA256SUMS.txt')) { $name = 'SHA256SUMS.txt' }
    elseif ($Address -ceq ($download + 'sweepr-<version>-x64.zip')) { $name = 'sweepr-<version>-x64.zip' }
    else { throw "Unexpected address: $Address" }
    $file = [System.IO.Path]::Combine('<folder>', $name)
    $bytes = $null
    if ($OutFile) { [System.IO.File]::Copy($file, $OutFile, $true) }
    else { $bytes = [System.IO.File]::ReadAllBytes($file) }
    return [pscustomobject]@{ Status = 200; Location = $null; RateRemaining = $null; Bytes = $bytes }
}
'@
    $request = $request.Replace('<version>', $nextVersion).Replace('<folder>', $next.Replace("'", "''"))
    Add-SwBuildStandIn -Root $install -File 'lib/setup/release.ps1' -Text $request
    $null = Invoke-Sw 'update'
    Assert-Version (Invoke-Sw '--version') $nextVersion
    $left = @([System.IO.Directory]::GetFileSystemEntries($install) | ForEach-Object { [System.IO.Path]::GetFileName($_) } |
            Where-Object { $_ -like 'kept-*' -or $_ -eq '.sweepr-update' })
    Assert-That ($left.Count -eq 0) "The update left $($left -join ', ')."
    Assert-Installation -Version $nextVersion

    Start-Step 'Preview of the removal'
    $before = Get-Snapshot
    $null = Invoke-Sw 'remove --dry-run'
    Assert-That ((Get-Snapshot) -ceq $before) 'The preview changed files, the PATH or the shortcut.'

    # sw remove deletes only on a console and after a yes, and this computer has no console.
    Start-Step 'Removal'
    Add-SwBuildStandIn -Root $install -File 'lib/core/log.ps1' -Text 'function Test-SwInteractiveOutput { return $true }'
    Add-SwBuildStandIn -Root $install -File 'lib/setup/removal.ps1' -Text "function Read-Host { return 'y' }"
    $null = Invoke-Sw 'remove'
    Assert-That (-not (Test-Path -LiteralPath $install)) 'The program folder is still there.'
    Assert-That (-not ((Get-UserPathEntries) -contains $install)) 'The PATH of the user still names the program folder.'
    Assert-That (-not [System.IO.File]::Exists($shortcut)) 'The start menu shortcut is still there.'
    $cache = [System.IO.Path]::Combine([System.Environment]::GetFolderPath('UserProfile'), '.cache', 'sweepr')
    Assert-That (-not (Test-Path -LiteralPath $cache)) "$cache is still there."

    Start-Step 'Portable version'
    $portable = [System.IO.Path]::Combine($work, 'portable files')
    Expand-Zip -Archive ([System.IO.Path]::Combine($release, $portableName)) -Destination $portable
    $launcher = [System.IO.Path]::Combine($portable, 'sw.exe')
    Assert-Version (Invoke-Program -FileName $launcher -Arguments '--version') $version
    Assert-Json (Invoke-Program -FileName $launcher -Arguments 'status --json')
    Assert-That ([System.IO.Directory]::Exists([System.IO.Path]::Combine($portable, 'data'))) 'There is no folder data.'
    Assert-That (-not (Test-Path -LiteralPath $install)) "The portable version created $install."
    Assert-That (-not (Test-Path -LiteralPath $cache)) "The portable version created $cache."

    Write-Host "The trial run of $version passed."
    exit 0
}
catch {
    Write-Host "Step failed: $step" -ForegroundColor Red
    Write-Host $_.Exception.Message
    if ($last) {
        Write-Host "Command: $($last.Command)"
        Write-Host "Exit code: $($last.ExitCode)"
        Write-Host '--- output'
        Write-Host $last.Output
        Write-Host '--- error output'
        Write-Host $last.Errors
    }
    exit 1
}
