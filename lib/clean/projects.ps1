# Sweepr - project search of sw purge
#
# Finds projects (folders with the project file of a build tool) below a few search folders and the
# artifacts in them (folders that a build or package tool can make again, such as node_modules), checks
# each artifact and reports what Sweepr offers. Loaded by dot-sourcing; loading writes nothing, creates
# no file or folder and starts no process, it only defines functions. A second load in the same scope
# changes nothing. Setting $script:SWEEPR_CLEAN_PROJECTS_LOADED to $false makes the next load define
# everything again.
#
# This file never removes, moves or writes anything. The only process it starts is git, through
# Invoke-SwGitQuery, with two read-only subcommands (ls-files, check-ignore). bin\purge.ps1 is the
# command: options, lists, selection and the removal through Remove-SwItem.
#
# An artifact is offered only when Sweepr has good reason to think it can be made again:
#   - inside a Git repository only when Git ignores it (.gitignore and .git/info/exclude, nothing else)
#     and tracks nothing in it; a failed or impossible Git check keeps it and is counted;
#   - outside a repository by name and project file; build, dist, bin, obj and target then carry the
#     mark "no git" and stay out of "select all".
# A candidate that cannot be checked completely is not offered and is counted in SkippedUnverified.
#
# Script variables that callers read or replace:
#   DefaultSearchPaths             replaces the built-in standard folders when set (tests)
#   SwPurgeRecentBudgetSeconds     seconds the change check may take per project (10 when missing; 0 or
#                                  something that is no number counts as used up)
#   SwWalkBudgetSeconds            owned by file_ops.ps1; every walk of an artifact obeys it

if ($(try { [bool]$script:SWEEPR_CLEAN_PROJECTS_LOADED } catch { $false })) { return }

# The dependencies come from the folder of this file, never from the working directory.
. ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'core', 'base.ps1'))
. ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'core', 'log.ps1'))
. ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'core', 'file_ops.ps1'))
. ([System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($PSScriptRoot), 'core', 'tui_binaries.ps1'))

# ============================================================================
# Small helpers
# ============================================================================

function Get-SwPurgeField {
    # One field of a table or an object, or the default when it is not there (also under strict mode).
    # Tests hand over substitute objects that carry only some fields.
    param($Object, [string]$Name, $Default = $null)

    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $Default }
    return $property.Value
}

function Test-SwPurgeFullPath {
    # A path that means the same place for every API: a drive letter with a separator on Windows, a leading
    # slash elsewhere. Relative, drive-relative and UNC paths are not complete: a relative one would depend
    # on the working folder, and nothing can be offered below a network share.
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    if ($Path.IndexOf([char]0) -ge 0) { return $false }
    if ([System.IO.Path]::DirectorySeparatorChar -eq [char]92) { return [regex]::IsMatch($Path, '\A[A-Za-z]:[\\/]') }
    return ($Path.StartsWith('/', [System.StringComparison]::Ordinal) -and -not $Path.StartsWith('//', [System.StringComparison]::Ordinal))
}

function ConvertTo-SwPurgeFolder {
    # The normalized full path of a folder without a closing separator (a drive root keeps its one), or
    # $null when the text is empty or cannot be normalized. The file system is not asked.
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if ($Path.IndexOf([char]0) -ge 0) { return $null }
    try { $full = [System.IO.Path]::GetFullPath($Path) }
    catch { return $null }
    $root = [System.IO.Path]::GetPathRoot($full)
    if ($null -eq $root) { $root = '' }
    if ($full.Length -gt $root.Length) {
        $full = $full.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
        if ($full.Length -lt $root.Length) { $full = $root }
    }
    return $full
}

function Test-SwPurgeSameFolder {
    # Same folder by spelling: normalized, without case, without a closing separator.
    param([string]$Left, [string]$Right)

    $one = ConvertTo-SwPurgeFolder -Path $Left
    $two = ConvertTo-SwPurgeFolder -Path $Right
    if ($null -eq $one -or $null -eq $two) { return $false }
    return [string]::Equals($one, $two, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-SwPurgeInnerException {
    # The exception behind a wrapper such as MethodInvocationException.
    param([System.Exception]$Exception)

    $current = $Exception
    while ($null -ne $current -and $null -ne $current.InnerException -and $current -is [System.Management.Automation.RuntimeException]) {
        $current = $current.InnerException
    }
    return $current
}

function Get-SwPurgeAttributes {
    # The attributes of a path through the .NET call that tells "missing" from "cannot be read".
    # Gives a table: Status is 'present', 'missing' or 'unknown'; Attributes only for 'present'.
    # Test-Path and Get-Item are not used: Windows PowerShell 5.1 does not always fail for a missing
    # path, also with brackets in the name.
    param([string]$Path)

    try { return @{ Status = 'present'; Attributes = [System.IO.File]::GetAttributes($Path) } }
    catch {
        $inner = Get-SwPurgeInnerException -Exception $_.Exception
        if ($inner -is [System.IO.FileNotFoundException] -or $inner -is [System.IO.DirectoryNotFoundException]) { return @{ Status = 'missing'; Attributes = 0 } }
        return @{ Status = 'unknown'; Attributes = 0 }
    }
}

function Test-SwPurgeUncPath {
    param([string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return $false }
    return ($Path.StartsWith('\\', [System.StringComparison]::Ordinal) -or $Path.StartsWith('//', [System.StringComparison]::Ordinal))
}

function Get-SwPurgeChildPath {
    # Path of a child by plain concatenation, so odd characters in a name never throw.
    param([string]$Folder, [string]$Name)

    return $Folder.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)) + [string][System.IO.Path]::DirectorySeparatorChar + $Name
}

# ============================================================================
# Seams: the small functions that touch the system (tests replace them)
# ============================================================================

function Get-SwPurgeNow {
    # "Now" for the change check and the age of a file. The only clock read of the change check; the time
    # limits use a stopwatch.
    return [datetime]::Now
}

function Get-SwPurgeDocumentsFolder {
    # The known folder Documents, which Windows can move (for example into OneDrive), or an empty string.
    try {
        $folder = [string][System.Environment]::GetFolderPath([System.Environment+SpecialFolder]::MyDocuments)
        if ([string]::IsNullOrWhiteSpace($folder)) { return '' }
        return $folder
    }
    catch { return '' }
}

function Get-SwPurgeDriveType {
    # The type of the drive a path starts on: Fixed, Removable, Network, CDRom, Ram, NoRootDirectory or
    # Unknown. Every failure, a path without a drive letter and a UNC path give Unknown. Only a fixed
    # drive is searched: file identities over a network are not reliable, and a query there has no limit.
    param([string]$Path)

    try {
        if ([string]::IsNullOrWhiteSpace($Path)) { return 'Unknown' }
        if (Test-SwPurgeUncPath -Path $Path) { return 'Unknown' }
        $match = [regex]::Match($Path, '\A([A-Za-z]):[\\/]')
        if (-not $match.Success) { return 'Unknown' }
        if ([System.IO.Path]::DirectorySeparatorChar -ne [char]92) { return 'Unknown' }
        $info = [System.IO.DriveInfo]::new($match.Groups[1].Value.ToUpperInvariant() + ':\')
        return [string]$info.DriveType
    }
    catch { return 'Unknown' }
}

function Get-SwPurgeReparseKind {
    # What a link is: 'none' (no reparse point), 'junction' (a folder junction) or 'other' (symbolic link,
    # cloud placeholder, any other and any unreadable tag). The tag is only looked at for an entry that has
    # the reparse attribute. A path that cannot be read counts as 'other': nothing is known about it.
    param([string]$Path)

    try {
        if ([string]::IsNullOrWhiteSpace($Path)) { return 'other' }
        $answer = Get-SwPurgeAttributes -Path $Path
        if ($answer.Status -ne 'present') { return 'other' }
        if (([int]$answer.Attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -eq 0) { return 'none' }
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ([string]$item.LinkType -eq 'Junction') { return 'junction' }
        return 'other'
    }
    catch { return 'other' }
}

function Test-SwPurgePlainFile {
    # True only for an existing file that is no link and not moved out to the cloud: such a file can be
    # read without following a link and without a download. Never throws.
    param([string]$Path)

    try {
        if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
        if (-not [System.IO.File]::Exists($Path)) { return $false }
        # ReparsePoint, Offline, RecallOnOpen and RecallOnDataAccess; the last two are not in every .NET.
        $unwanted = 0x400 -bor 0x1000 -bor 0x40000 -bor 0x400000
        return ((([int][System.IO.File]::GetAttributes($Path)) -band $unwanted) -eq 0)
    }
    catch { return $false }
}

function Get-SwPurgeFolderMarker {
    <#
    .SYNOPSIS
        Whether one folder holds a marker of a version control system: git, other, none or unknown.
    .DESCRIPTION
        Looks only in this folder (the caller asks the ancestors). Uses the attribute query of .NET; only
        "file not found" and "path not found" mean missing, any other error gives unknown. A .git file
        (moved git folder, worktree, submodule) must begin with gitdir: within its first 4 KiB, and its
        target must be local: a network target or a drive that is not fixed gives unknown, so that no
        network connection is made. Markers of other systems give other. unknown comes before other,
        other before git, git before none. No process is started. Never throws.
    #>
    param([string]$Folder)

    try {
        if (-not (Test-SwPurgeFullPath -Path $Folder)) { return 'unknown' }
        $found = 'none'

        foreach ($leaf in @('.svn', '.hg', '.bzr', '_FOSSIL_', '.jj')) {
            $answer = Get-SwPurgeAttributes -Path (Get-SwPurgeChildPath -Folder $Folder -Name $leaf)
            if ($answer.Status -eq 'unknown') { return 'unknown' }
            if ($answer.Status -eq 'present') { $found = 'other' }
        }

        $path = Get-SwPurgeChildPath -Folder $Folder -Name '.git'
        $answer = Get-SwPurgeAttributes -Path $path
        if ($answer.Status -eq 'unknown') { return 'unknown' }
        if ($answer.Status -eq 'present') {
            $isFolder = (([int]$answer.Attributes -band [int][System.IO.FileAttributes]::Directory) -ne 0)
            if (-not $isFolder) {
                $target = Get-SwPurgeGitDirTarget -Path $path
                if ($null -eq $target) { return 'unknown' }
                if (Test-SwPurgeUncPath -Path $target) { return 'unknown' }
                if ([regex]::IsMatch($target, '\A[A-Za-z]:[\\/]')) {
                    $type = [string](Get-SwPurgeDriveType -Path $target)
                    if ($type -cne 'Fixed') { return 'unknown' }
                }
            }
            if ($found -eq 'none') { $found = 'git' }
        }
        return $found
    }
    catch { return 'unknown' }
}

function Get-SwPurgeGitDirTarget {
    # The target a .git file names after gitdir:, or $null when the file cannot be read or does not begin
    # that way. At most 4 KiB are read.
    param([string]$Path)

    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $buffer = New-Object byte[] 4096
            $count = $stream.Read($buffer, 0, $buffer.Length)
        }
        finally { $stream.Dispose() }
        if ($count -le 0) { return $null }
        $text = (New-Object System.Text.UTF8Encoding($false)).GetString($buffer, 0, $count)
        if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
        if (-not $text.StartsWith('gitdir:', [System.StringComparison]::Ordinal)) { return $null }
        $line = ([regex]::Split($text.Substring(7), "\r\n|\r|\n"))[0].Trim()
        if ($line.Length -eq 0) { return $null }
        return $line
    }
    catch { return $null }
}

function Get-SwPurgeChangeState {
    <#
    .SYNOPSIS
        Whether a file below a project changed since a moment: changed, unchanged or unknown.
    .DESCRIPTION
        Looks at files and links, never at the time of a folder (it changes when artifacts are made or
        removed, also by Sweepr). The time of a file is the newer of its creation and write time. The
        folders in ExcludePaths and every folder named .git are left out with everything in them. Links
        are never entered; they count with their own time. The first newer entry ends the look. A folder
        that cannot be read, a missing project folder and a used-up Seconds give unknown when nothing
        newer was found. Never throws.
    #>
    param(
        [string]$ProjectPath,
        [datetime]$Since,
        [string[]]$ExcludePaths = @(),
        [double]$Seconds
    )

    try {
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        if ([string]::IsNullOrWhiteSpace($ProjectPath) -or -not [System.IO.Directory]::Exists($ProjectPath)) { return 'unknown' }

        $skip = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($path in @($ExcludePaths)) {
            $folder = ConvertTo-SwPurgeFolder -Path ([string]$path)
            if ($null -ne $folder) { [void]$skip.Add($folder) }
        }

        $incomplete = $false
        $pending = New-Object 'System.Collections.Generic.Stack[string]'
        $pending.Push((ConvertTo-SwPurgeFolder -Path $ProjectPath))
        while ($pending.Count -gt 0 -and -not $incomplete) {
            if ($clock.Elapsed.TotalSeconds -ge $Seconds) { $incomplete = $true; break }
            $folder = $pending.Pop()
            try { $entries = [System.IO.DirectoryInfo]::new($folder).GetFileSystemInfos() }
            catch { $incomplete = $true; continue }

            foreach ($entry in $entries) {
                if ($clock.Elapsed.TotalSeconds -ge $Seconds) { $incomplete = $true; break }
                try {
                    $attributes = [int]$entry.Attributes
                    $isFolder = (($attributes -band [int][System.IO.FileAttributes]::Directory) -ne 0)
                    $isLink = (($attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0)
                    if ($isFolder -and -not $isLink) {
                        if ([string]::Equals([string]$entry.Name, '.git', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                        $full = ConvertTo-SwPurgeFolder -Path ([string]$entry.FullName)
                        if ($null -ne $full -and $skip.Contains($full)) { continue }
                        $pending.Push([string]$entry.FullName)
                        continue
                    }
                    $time = $entry.LastWriteTime
                    if ($entry.CreationTime -gt $time) { $time = $entry.CreationTime }
                    if ($time -gt $Since) { return 'changed' }
                }
                catch { $incomplete = $true }
            }
        }
        if ($incomplete) { return 'unknown' }
        return 'unchanged'
    }
    catch { return 'unknown' }
}

# ============================================================================
# Git
# ============================================================================

function Invoke-SwGitQuery {
    <#
    .SYNOPSIS
        Runs one read-only git query in a project folder. Gives ExitCode and Output, or $null.
    .DESCRIPTION
        The only process this file starts. Only ls-files and check-ignore are accepted as the first
        argument. git is found by Get-SwToolPath (absolute path of an .exe outside the working folder and
        the installation folder), must lie on a fixed local drive (a network entry in PATH could start
        foreign programs) and is started by that path, without a shell, a window or input. Every
        argument is quoted one by one; the project folder comes through -C.
        The environment of the child process drops every GIT_ variable and sets GIT_CONFIG_NOSYSTEM,
        GIT_CONFIG_GLOBAL, GIT_TERMINAL_PROMPT and GIT_OPTIONAL_LOCKS, and XDG_CONFIG_HOME and
        core.excludesFile point to a path below an existing file, where nothing can exist: so neither the
        personal ignore file nor one named by the local configuration is read (only .gitignore files and
        .git/info/exclude count). The calling process keeps its environment. After 10 seconds git and
        the processes it started are ended and the answer is $null. Standard error goes to the debug
        writer only. Never throws.
    #>
    param(
        [string]$ProjectPath,
        [string[]]$Arguments
    )

    $process = $null
    try {
        $words = @($Arguments | Where-Object { $null -ne $_ })
        if ($words.Count -lt 1) { return $null }
        if ([string]$words[0] -cne 'ls-files' -and [string]$words[0] -cne 'check-ignore') { return $null }
        if ([string]::IsNullOrWhiteSpace($ProjectPath) -or -not [System.IO.Directory]::Exists($ProjectPath)) { return $null }

        $installRoot = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetDirectoryName($PSScriptRoot))
        $git = Get-SwToolPath -Name 'git' -RootDir $installRoot
        if ([string]::IsNullOrWhiteSpace($git)) { return $null }
        if (Test-SwPurgeUncPath -Path ([string]$git)) { return $null }
        if ([string](Get-SwPurgeDriveType -Path ([string]$git)) -cne 'Fixed') { return $null }

        $system = [string][System.Environment]::SystemDirectory
        if ([string]::IsNullOrEmpty($system)) { $lock = '/dev/null/sweepr-no-config' }
        else { $lock = [System.IO.Path]::Combine($system, 'kernel32.dll', 'sweepr-no-config') }

        $all = @('-c', 'core.fsmonitor=false', '-c', ('core.excludesFile=' + $lock), '-C', $ProjectPath) + $words
        $info = [System.Diagnostics.ProcessStartInfo]::new()
        $info.FileName = [string]$git
        $info.Arguments = [string]::Join(' ', @($all | ForEach-Object { ConvertTo-SwTuiArgument -Argument ([string]$_) }))
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = New-Object System.Text.UTF8Encoding($false)
        $info.StandardErrorEncoding = New-Object System.Text.UTF8Encoding($false)
        if (-not [string]::IsNullOrEmpty($system) -and [System.IO.Directory]::Exists($system)) { $info.WorkingDirectory = $system }

        foreach ($name in @($info.EnvironmentVariables.Keys | ForEach-Object { [string]$_ })) {
            if ($name -like 'GIT_*') { $info.EnvironmentVariables.Remove($name) }
        }
        $info.EnvironmentVariables['GIT_CONFIG_NOSYSTEM'] = '1'
        $info.EnvironmentVariables['GIT_CONFIG_GLOBAL'] = '/dev/null'
        $info.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
        $info.EnvironmentVariables['GIT_OPTIONAL_LOCKS'] = '0'
        $info.EnvironmentVariables['XDG_CONFIG_HOME'] = $lock

        $process = [System.Diagnostics.Process]::Start($info)
        $process.StandardInput.Close()
        $outTask = $process.StandardOutput.ReadToEndAsync()
        $errTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(10000)) {
            Stop-SwTuiProcessTree -Process $process
            [void]$process.WaitForExit(5000)
            Write-SwDebug 'git did not answer within 10 seconds and was ended'
            return $null
        }
        # A child that outlives git may still hold the pipes; do not wait for it for ever.
        [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($outTask, $errTask), 10000)
        if (-not $outTask.IsCompleted -or $outTask.IsFaulted) { return $null }
        $text = [string]$outTask.Result
        if ($errTask.IsCompleted -and -not $errTask.IsFaulted -and -not [string]::IsNullOrWhiteSpace([string]$errTask.Result)) {
            Write-SwDebug ('git said: ' + [string]$errTask.Result)
        }
        return [pscustomobject]@{ ExitCode = [int]$process.ExitCode; Output = $text }
    }
    catch {
        Write-SwDebug ('git query failed: ' + $_.Exception.Message)
        return $null
    }
    finally {
        if ($null -ne $process) {
            try { $process.Dispose() }
            catch { $null = $_ }
        }
    }
}

function Get-SwPurgeRepositoryState {
    # Whether a project lies in a Git repository, decided without a git process: every folder from the
    # project up to the drive root is asked through Get-SwPurgeFolderMarker (a question that throws is
    # unknown). 'blocked' when any answer is unknown or other (another version control system, or a
    # folder that cannot be judged), 'git' when a folder has a git marker, otherwise 'none'. The asking
    # stops at the first blocking answer. -Cache keeps the answers per folder for one preview; the guard
    # passes none, so that it asks again.
    param(
        [string]$ProjectPath,
        $Cache = $null
    )

    $folder = ConvertTo-SwPurgeFolder -Path $ProjectPath
    if ($null -eq $folder) { return 'blocked' }
    $sawGit = $false
    $reachedRoot = $false
    $guardCount = 0
    while ($null -ne $folder -and $folder.Length -gt 0 -and $guardCount -lt 512) {
        $guardCount++
        $word = $null
        if ($null -ne $Cache -and $Cache.ContainsKey($folder)) { $word = [string]$Cache[$folder] }
        else {
            try { $word = [string](Get-SwPurgeFolderMarker -Folder $folder) }
            catch { $word = 'unknown' }
            if ($null -ne $Cache) { $Cache[$folder] = $word }
        }
        if ($word -ceq 'unknown' -or $word -ceq 'other') { return 'blocked' }
        if ($word -ceq 'git') { $sawGit = $true }
        elseif ($word -cne 'none') { return 'blocked' }
        $parent = [System.IO.Path]::GetDirectoryName($folder)
        if ([string]::IsNullOrEmpty($parent) -or [string]::Equals($parent, $folder, [System.StringComparison]::Ordinal)) { $reachedRoot = $true; break }
        $folder = $parent
    }
    # A walk that stopped at its level limit did not look at every ancestor: that cannot be verified.
    if (-not $reachedRoot) { return 'blocked' }
    if ($sawGit) { return 'git' }
    return 'none'
}

function Get-SwPurgeGitVerdict {
    <#
    .SYNOPSIS
        What Git says about candidate folders of one project folder: offer, drop or unverified per name.
    .DESCRIPTION
        Two queries, both with all names: ls-files (is anything in it tracked?) and check-ignore (does
        Git ignore it?). A tracked candidate is dropped for good, also when Git calls it ignored. A
        candidate that is not tracked is offered when Git ignores it and dropped when it does not. A
        query that fails (no answer, wrong exit code, an unexpected line) leaves every candidate it
        concerns unverified; the second query does not run when the first failed. The answers are read
        strictly: a line that names no candidate makes the whole query a failure.
    #>
    param(
        [string]$ProjectPath,
        [string[]]$Names
    )

    $names = @($Names)
    $verdict = @{}
    foreach ($name in $names) { $verdict[$name] = 'unverified' }

    $specs = @($names | ForEach-Object { ':(literal,icase)' + $_ })
    $first = Invoke-SwGitQuery -ProjectPath $ProjectPath -Arguments (@('ls-files', '-z', '-c', '--') + $specs)
    if ($null -eq $first) { return $verdict }
    $exit = Get-SwPurgeField $first 'ExitCode'
    $text = Get-SwPurgeField $first 'Output'
    if ($null -eq $exit -or $exit -isnot [int] -or $exit -ne 0 -or $text -isnot [string]) { return $verdict }

    $tracked = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($path in @($text.Split([char]0))) {
        if ($path.Length -eq 0) { continue }
        $segment = $path
        $slash = $path.IndexOf('/')
        if ($slash -ge 0) { $segment = $path.Substring(0, $slash) }
        $known = $false
        foreach ($name in $names) {
            if ([string]::Equals($segment, $name, [System.StringComparison]::OrdinalIgnoreCase)) { [void]$tracked.Add($name); $known = $true; break }
        }
        # An answer that names none of the candidates is not what was asked: do not trust any of it.
        if (-not $known) { return $verdict }
    }

    $second = Invoke-SwGitQuery -ProjectPath $ProjectPath -Arguments (@('check-ignore', '--') + $names)
    $ignored = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    $understood = $false
    if ($null -ne $second) {
        $exit = Get-SwPurgeField $second 'ExitCode'
        $text = Get-SwPurgeField $second 'Output'
        if ($exit -is [int] -and $text -is [string]) {
            $lines = @($text.Split([char]10) | ForEach-Object { $_.TrimEnd([char]13) } | Where-Object { $_.Length -gt 0 })
            if ($exit -eq 0 -and $lines.Count -gt 0) {
                $understood = $true
                foreach ($line in $lines) {
                    $hit = $false
                    foreach ($name in $names) {
                        if ([string]::Equals($line, $name, [System.StringComparison]::OrdinalIgnoreCase)) { [void]$ignored.Add($name); $hit = $true; break }
                    }
                    if (-not $hit) { $understood = $false; break }
                }
            }
            elseif ($exit -eq 1 -and $lines.Count -eq 0) { $understood = $true }
        }
    }

    foreach ($name in $names) {
        if ($tracked.Contains($name)) { $verdict[$name] = 'drop'; continue }
        if (-not $understood) { continue }
        if ($ignored.Contains($name)) { $verdict[$name] = 'offer' }
        else { $verdict[$name] = 'drop' }
    }
    return $verdict
}

# ============================================================================
# Artifacts: names, proofs, content
# ============================================================================

function Get-SwPurgeArtifactTable {
    # The folder names that can be artifacts (lower case) with their language and the kind of proof the
    # project must give. The comparison with a name on disk is ordinal; the name on disk is kept for
    # paths, display and Git.
    return @{
        'node_modules'  = @{ Language = 'JavaScript/Node.js'; Proof = 'none'; NoGitMark = $false; VirtualEnv = $false }
        '.next'         = @{ Language = 'Next.js'; Proof = 'none'; NoGitMark = $false; VirtualEnv = $false }
        '.nuxt'         = @{ Language = 'Nuxt.js'; Proof = 'none'; NoGitMark = $false; VirtualEnv = $false }
        '.turbo'        = @{ Language = 'Turborepo'; Proof = 'none'; NoGitMark = $false; VirtualEnv = $false }
        '.parcel-cache' = @{ Language = 'Parcel'; Proof = 'none'; NoGitMark = $false; VirtualEnv = $false }
        '__pycache__'   = @{ Language = 'Python'; Proof = 'none'; NoGitMark = $false; VirtualEnv = $false }
        '.pytest_cache' = @{ Language = 'Python'; Proof = 'none'; NoGitMark = $false; VirtualEnv = $false }
        '.venv'         = @{ Language = 'Python'; Proof = 'venv'; NoGitMark = $false; VirtualEnv = $true }
        'venv'          = @{ Language = 'Python'; Proof = 'venv'; NoGitMark = $false; VirtualEnv = $true }
        'target'        = @{ Language = 'Rust/Java'; Proof = 'target'; NoGitMark = $true; VirtualEnv = $false }
        'bin'           = @{ Language = '.NET'; Proof = 'dotnet'; NoGitMark = $true; VirtualEnv = $false }
        'obj'           = @{ Language = '.NET'; Proof = 'dotnet'; NoGitMark = $true; VirtualEnv = $false }
        '.gradle'       = @{ Language = 'Java/Gradle'; Proof = 'gradle'; NoGitMark = $false; VirtualEnv = $false }
        'build'         = @{ Language = 'General'; Proof = 'build'; NoGitMark = $true; VirtualEnv = $false }
        'dist'          = @{ Language = 'General'; Proof = 'dist'; NoGitMark = $true; VirtualEnv = $false }
    }
}

function Test-SwPurgeMarkerName {
    # True for the name of a project file: package.json, composer.json, Cargo.toml, go.mod, pom.xml,
    # build.gradle, build.gradle.kts, requirements.txt, pyproject.toml, *.csproj, *.fsproj, *.vbproj, *.sln.
    param([string]$Name)

    if ([string]::IsNullOrEmpty($Name)) { return $false }
    foreach ($fixed in @('package.json', 'composer.json', 'Cargo.toml', 'go.mod', 'pom.xml', 'build.gradle', 'build.gradle.kts', 'requirements.txt', 'pyproject.toml')) {
        if ([string]::Equals($Name, $fixed, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    foreach ($extension in @('.csproj', '.fsproj', '.vbproj', '.sln')) {
        if ($Name.Length -gt $extension.Length -and $Name.EndsWith($extension, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-SwPurgeProjectFacts {
    # One listing of a folder: the names of its folders, which of them are links, and the names of its
    # files. Names are taken literally. $null when the folder cannot be listed. The proofs that need
    # file content are read on demand and kept in the table.
    param([string]$Path)

    try {
        $entries = [System.IO.DirectoryInfo]::new($Path).GetFileSystemInfos()
    }
    catch { return $null }

    $folders = New-Object 'System.Collections.Generic.List[string]'
    $links = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    $files = New-Object 'System.Collections.Generic.List[string]'
    foreach ($entry in $entries) {
        try {
            $attributes = [int]$entry.Attributes
            $name = [string]$entry.Name
            if (($attributes -band [int][System.IO.FileAttributes]::Directory) -ne 0) {
                $folders.Add($name)
                if (($attributes -band [int][System.IO.FileAttributes]::ReparsePoint) -ne 0) { [void]$links.Add($name) }
            }
            else { $files.Add($name) }
        }
        catch { Write-SwDebug ('an entry of ' + $Path + ' cannot be read: ' + $_.Exception.Message) }
    }
    return @{ Path = $Path; Folders = $folders; LinkFolders = $links; Files = $files; Plain = @{}; Build = $null }
}

function Test-SwPurgeProjectFile {
    # True when the folder of the facts holds an ordinary file of that name (without regard to case).
    # Links and cloud placeholders do not count and are never read.
    param($Facts, [string]$Name)

    $key = $Name.ToLowerInvariant()
    if ($Facts.Plain.ContainsKey($key)) { return [bool]$Facts.Plain[$key] }
    $result = $false
    foreach ($file in $Facts.Files) {
        if ([string]::Equals($file, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
            if (Test-SwPurgePlainFile -Path (Get-SwPurgeChildPath -Folder ([string]$Facts.Path) -Name $file)) { $result = $true; break }
        }
    }
    $Facts.Plain[$key] = $result
    return $result
}

function Get-SwPurgeMarkerName {
    # The project file of a folder: the first ordinary file with a project file name in ascending order of
    # the names (without regard to case), or $null.
    param($Facts)

    $names = @($Facts.Files | Where-Object { Test-SwPurgeMarkerName -Name $_ })
    if ($names.Count -eq 0) { return $null }
    [array]::Sort($names, [System.StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $names) {
        if (Test-SwPurgeProjectFile -Facts $Facts -Name $name) { return [string]$name }
    }
    return $null
}

function Test-SwPurgeAnyProjectFile {
    # True when an ordinary file of one of the names, or one with one of the extensions, lies in the folder.
    param($Facts, [string[]]$Names = @(), [string[]]$Extensions = @())

    foreach ($name in $Names) {
        if (Test-SwPurgeProjectFile -Facts $Facts -Name $name) { return $true }
    }
    foreach ($extension in $Extensions) {
        foreach ($file in $Facts.Files) {
            if ($file.Length -gt $extension.Length -and $file.EndsWith($extension, [System.StringComparison]::OrdinalIgnoreCase)) {
                if (Test-SwPurgeProjectFile -Facts $Facts -Name $file) { return $true }
            }
        }
    }
    return $false
}

function Read-SwPurgeSmallFile {
    # The text of an ordinary file up to 1 MiB, or $null for a larger or unreadable file.
    param([string]$Path)

    try {
        $length = ([System.IO.FileInfo]::new($Path)).Length
        if ($length -gt 1048576) { return $null }
        return (New-Object System.Text.UTF8Encoding($false)).GetString([System.IO.File]::ReadAllBytes($Path))
    }
    catch { return $null }
}

function Test-SwPurgeBuildProof {
    # The proof that build and dist need besides the build tool files: setup.py, a [build-system] section in
    # pyproject.toml, or a non-empty build script in package.json. A file that cannot be read or parsed
    # gives no proof (the artifact is then not offered, and not counted either). Kept in the facts.
    param($Facts)

    if ($null -ne $Facts.Build) { return [bool]$Facts.Build }
    $proof = $false
    try {
        if (Test-SwPurgeProjectFile -Facts $Facts -Name 'setup.py') { $proof = $true }
        if (-not $proof -and (Test-SwPurgeProjectFile -Facts $Facts -Name 'pyproject.toml')) {
            $text = Read-SwPurgeSmallFile -Path (Get-SwPurgeChildPath -Folder ([string]$Facts.Path) -Name 'pyproject.toml')
            if ($null -ne $text -and [regex]::IsMatch($text, '(?m)^[ \t]*\[build-system\]')) { $proof = $true }
        }
        if (-not $proof -and (Test-SwPurgeProjectFile -Facts $Facts -Name 'package.json')) {
            $text = Read-SwPurgeSmallFile -Path (Get-SwPurgeChildPath -Folder ([string]$Facts.Path) -Name 'package.json')
            if ($null -ne $text) {
                $json = $text | ConvertFrom-Json -ErrorAction Stop
                $scripts = Get-SwPurgeField $json 'scripts'
                $build = Get-SwPurgeField $scripts 'build'
                if ($build -is [string] -and $build.Trim().Length -gt 0) { $proof = $true }
            }
        }
    }
    catch { $proof = $false }
    $Facts.Build = $proof
    return $proof
}

function Test-SwPurgeArtifactProof {
    # The proof an artifact name needs: a condition on the project folder (and for a virtual environment on
    # the folder itself), read fresh from the facts. True when it is given.
    param($Facts, [string]$Proof, [string]$ArtifactPath)

    switch ($Proof) {
        'none' { return $true }
        'venv' { return [bool](Test-SwPurgePlainFile -Path (Get-SwPurgeChildPath -Folder $ArtifactPath -Name 'pyvenv.cfg')) }
        'target' { return (Test-SwPurgeAnyProjectFile -Facts $Facts -Names @('Cargo.toml', 'pom.xml')) }
        'dotnet' { return (Test-SwPurgeAnyProjectFile -Facts $Facts -Extensions @('.csproj', '.fsproj', '.vbproj')) }
        'gradle' { return (Test-SwPurgeAnyProjectFile -Facts $Facts -Names @('build.gradle', 'build.gradle.kts', 'settings.gradle', 'settings.gradle.kts')) }
        'build' {
            if (Test-SwPurgeAnyProjectFile -Facts $Facts -Names @('build.gradle', 'build.gradle.kts', 'CMakeLists.txt')) { return $true }
            return (Test-SwPurgeBuildProof -Facts $Facts)
        }
        'dist' { return (Test-SwPurgeBuildProof -Facts $Facts) }
        default { return $false }
    }
}

function Get-SwPurgeTreeInfo {
    <#
    .SYNOPSIS
        One complete walk of an artifact: is there a .git, is every link a junction, and how large is it.
    .DESCRIPTION
        Status is 'clean', 'git' (an entry named .git anywhere inside, a file or a folder: a nested
        repository or something fetched through Git; never offered) or 'unverified' (the walk failed
        or stopped early, or a link of a kind other than a junction is inside: a cloud placeholder cannot
        be opened without a download, and removing it can delete content in the cloud that was never
        looked at). A junction is fine: it is listed, never entered, and only the link is removed. Bytes
        is the sum of the file lengths; with MaxFiles above 0 files beyond that number are not added and
        Complete is false. Links and folders count 0. The walk is Get-SwTreeItems with its own time budget.
    #>
    param(
        [string]$Path,
        [long]$MaxFiles = 0
    )

    $state = @{ Git = $false; Unverified = $false; Failed = $false; Files = [long]0; Bytes = [long]0; Complete = $true }
    $linkBit = [int][System.IO.FileAttributes]::ReparsePoint
    try {
        Get-SwTreeItems -Path $Path | ForEach-Object {
            $item = $_
            if ([string]::Equals([string]$item.Name, '.git', [System.StringComparison]::OrdinalIgnoreCase)) {
                $state.Git = $true
                throw 'a .git was found'
            }
            if (([int]$item.Attributes -band $linkBit) -ne 0) {
                if ([string](Get-SwPurgeReparseKind -Path ([string]$item.FullName)) -cne 'junction') { $state.Unverified = $true }
            }
            elseif (-not $item.PSIsContainer) {
                $state.Files++
                if ($MaxFiles -le 0 -or $state.Files -le $MaxFiles) { $state.Bytes += [long]$item.Length }
                else { $state.Complete = $false }
            }
        }
    }
    catch {
        if (-not $state.Git) {
            $state.Failed = $true
            Write-SwDebug ('the content of ' + $Path + ' cannot be checked completely: ' + $_.Exception.Message)
        }
    }
    $status = 'clean'
    if ($state.Git) { $status = 'git' }
    elseif ($state.Failed -or $state.Unverified) { $status = 'unverified' }
    return @{ Status = $status; Bytes = [long]$state.Bytes; Complete = [bool]$state.Complete }
}

# ============================================================================
# Roots
# ============================================================================

function Get-SwPurgeDefaultRoots {
    <#
    .SYNOPSIS
        The standard search folders, one by one. Nothing is checked for existence.
    .DESCRIPTION
        Below the profile folder: Documents\GitHub, then the GitHub folder of the known folder Documents
        when Windows has moved it elsewhere (OneDrive), source\repos, Projects, Code, Development,
        workspace, github, repos, src; then D:\Projects, D:\Code, D:\Development. Documents as a whole is
        not searched. An empty or incomplete profile folder drops the nine profile folders; a folder that
        is no complete path on this host is dropped. $script:DefaultSearchPaths replaces the list when
        it is set. The list is built at every call.
    #>
    $preset = Get-Variable -Name 'DefaultSearchPaths' -Scope Script -ErrorAction SilentlyContinue
    if ($null -ne $preset -and $null -ne $preset.Value) {
        foreach ($item in @($preset.Value)) { [string]$item }
        return
    }

    $list = New-Object 'System.Collections.Generic.List[string]'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    $profileRoot = ([string](Get-SwBaseProfileRoot)).Trim()
    $profileOk = Test-SwPurgeFullPath -Path $profileRoot

    $documentsGitHub = $null
    if ($profileOk) {
        $documents = Join-SwBasePath -Base $profileRoot -Child 'Documents'
        $documentsGitHub = Join-SwBasePath -Base $documents -Child 'GitHub'
        $list.Add($documentsGitHub)
    }

    $known = ([string](Get-SwPurgeDocumentsFolder)).Trim()
    if (Test-SwPurgeFullPath -Path $known) {
        $same = $false
        if ($profileOk) { $same = Test-SwPurgeSameFolder -Left $known -Right $documents }
        if (-not $same) { $list.Add((Join-SwBasePath -Base $known -Child 'GitHub')) }
    }

    if ($profileOk) {
        $list.Add((Join-SwBasePath -Base (Join-SwBasePath -Base $profileRoot -Child 'source') -Child 'repos'))
        foreach ($name in @('Projects', 'Code', 'Development', 'workspace', 'github', 'repos', 'src')) {
            $list.Add((Join-SwBasePath -Base $profileRoot -Child $name))
        }
    }
    foreach ($other in @('D:\Projects', 'D:\Code', 'D:\Development')) {
        if (Test-SwPurgeFullPath -Path $other) { $list.Add($other) }
    }

    foreach ($path in $list) {
        if ($seen.Add($path)) { $path }
    }
}

function Get-SwPurgeDisplayPath {
    # The path as shown to the user: below the profile folder it starts with ~, otherwise it is unchanged.
    # Dot segments are resolved and the other separator becomes the one of the host before the comparison,
    # without asking the file system. The comparison ignores case and stops at a segment border. An empty
    # profile folder never gives ~.
    param([string]$Path)

    $text = [string]$Path
    $separator = [string][System.IO.Path]::DirectorySeparatorChar
    if ($separator -eq '\') { $text = $text.Replace('/', '\') }
    try { if ([System.IO.Path]::IsPathRooted($text)) { $text = [System.IO.Path]::GetFullPath($text) } }
    catch { $null = $_ }

    $profileRoot = ([string](Get-SwBaseProfileRoot)).Trim()
    if ($profileRoot.Length -eq 0) { return $text }
    if ($separator -eq '\') { $profileRoot = $profileRoot.Replace('/', '\') }
    try { if ([System.IO.Path]::IsPathRooted($profileRoot)) { $profileRoot = [System.IO.Path]::GetFullPath($profileRoot) } }
    catch { $null = $_ }
    $profileRoot = $profileRoot.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
    if ($profileRoot.Length -eq 0) { return $text }

    if ([string]::Equals($text.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)), $profileRoot, [System.StringComparison]::OrdinalIgnoreCase)) { return '~' }
    if ($text.StartsWith($profileRoot + $separator, [System.StringComparison]::OrdinalIgnoreCase)) { return '~' + $text.Substring($profileRoot.Length) }
    return $text
}

# ============================================================================
# The search
# ============================================================================

function Find-SwPurgeProjects {
    <#
    .SYNOPSIS
        Finds the project folders below one search folder.
    .DESCRIPTION
        The walk is its own and never enters a link (Get-ChildItem -Recurse would, in Windows PowerShell
        5.1). The root is level 0; folders down to MaxDepth are looked at. Never entered below the root:
        the artifact names, vendor, .git, .idea, AppData, $RECYCLE.BIN, System Volume Information,
        steamapps, every folder whose name begins with a dot, and every folder that holds steamapps or
        libraryfolder.vdf (a game library). A link that is no junction and a folder that cannot be read
        are counted in Unsearched. The profile folder, a drive root and a protected folder are never a
        project, but the search goes on below them. Gives Projects (path and facts), Unsearched, TimedOut
        and RootUnreadable. The time is checked between steps, with "greater or equal", so a limit of 0
        stops before the first folder.
    #>
    param(
        [string]$Root,
        [int]$MaxDepth,
        $RootClock,
        [double]$RootSeconds,
        $TotalClock,
        [double]$TotalSeconds,
        [string]$ProfileFolder,
        $Table
    )

    $found = New-Object 'System.Collections.Generic.List[object]'
    $result = @{ Projects = $found; Unsearched = 0; TimedOut = $false; RootUnreadable = $false }
    $never = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $Table.Keys) { [void]$never.Add([string]$name) }
    foreach ($name in @('vendor', '.git', '.idea', 'AppData', '$RECYCLE.BIN', 'System Volume Information', 'steamapps')) { [void]$never.Add($name) }

    $pending = New-Object 'System.Collections.Generic.Stack[object]'
    $pending.Push(@{ Path = $Root; Depth = 0 })
    while ($pending.Count -gt 0) {
        if ($RootClock.Elapsed.TotalSeconds -ge $RootSeconds -or $TotalClock.Elapsed.TotalSeconds -ge $TotalSeconds) { $result.TimedOut = $true; break }
        $current = $pending.Pop()
        $folder = [string]$current.Path
        $depth = [int]$current.Depth
        $facts = Get-SwPurgeProjectFacts -Path $folder
        if ($null -eq $facts) {
            if ($depth -eq 0) { $result.RootUnreadable = $true }
            else { $result.Unsearched++; Write-SwDebug ('a folder cannot be listed: ' + $folder) }
            continue
        }

        if ($depth -gt 0) {
            # A game library holds games, not projects of the user.
            $library = $false
            foreach ($name in $facts.Folders) { if ([string]::Equals($name, 'steamapps', [System.StringComparison]::OrdinalIgnoreCase)) { $library = $true; break } }
            if (-not $library) {
                foreach ($name in $facts.Files) { if ([string]::Equals($name, 'libraryfolder.vdf', [System.StringComparison]::OrdinalIgnoreCase)) { $library = $true; break } }
            }
            if ($library) { continue }
        }

        $marker = Get-SwPurgeMarkerName -Facts $facts
        if ($null -ne $marker) {
            $neverProject = $false
            if ($ProfileFolder.Length -gt 0 -and (Test-SwPurgeSameFolder -Left $folder -Right $ProfileFolder)) { $neverProject = $true }
            elseif ([string]::Equals([System.IO.Path]::GetPathRoot($folder), $folder, [System.StringComparison]::OrdinalIgnoreCase)) { $neverProject = $true }
            elseif (Test-SwProtectedPath -Path $folder) { $neverProject = $true }
            if ($neverProject) { Write-SwDebug ('not a project (profile, drive root or protected folder): ' + $folder) }
            else { $found.Add(@{ Path = $folder; Marker = $marker; Facts = $facts }) }
        }

        if ($depth -ge $MaxDepth) { continue }
        foreach ($name in $facts.Folders) {
            if ($name.StartsWith('.', [System.StringComparison]::Ordinal) -or $never.Contains($name)) { continue }
            $child = Get-SwPurgeChildPath -Folder $folder -Name $name
            if ($facts.LinkFolders.Contains($name)) {
                if ([string](Get-SwPurgeReparseKind -Path $child) -cne 'junction') { $result.Unsearched++; Write-SwDebug ('a link was not entered: ' + $child) }
                continue
            }
            $pending.Push(@{ Path = $child; Depth = ($depth + 1) })
        }
    }
    return $result
}

function Set-SwPurgeRootTimedOut {
    # Marks the root a project came from as cut short by the time limit.
    param($Roots, [int]$Index)

    $Roots[$Index].TimedOut = $true
}

function Get-SwPurgeRecentBudget {
    # Seconds the change check may take per project. A value that is no number or is negative counts as 0.
    $value = Get-Variable -Name 'SwPurgeRecentBudgetSeconds' -Scope Script -ErrorAction SilentlyContinue
    if ($null -eq $value -or $null -eq $value.Value) { return [double]10 }
    try {
        $seconds = [double]$value.Value
        if ([double]::IsNaN($seconds) -or $seconds -lt 0) { return [double]0 }
        return $seconds
    }
    catch { return [double]0 }
}

function Get-SwPurgeRelativePath {
    # The path of a child relative to a folder above it, without a leading separator.
    param([string]$Folder, [string]$Path)

    $base = $Folder.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
    if ($Path.Length -le $base.Length) { return $Path }
    return $Path.Substring($base.Length).TrimStart([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
}

function Get-SwPurgePreview {
    <#
    .SYNOPSIS
        Searches for projects and gives what Sweepr would offer, as one object. Reads only.
    .DESCRIPTION
        Without -SearchPaths the built-in standard folders are searched and purge_paths.txt is never read.
        With -SearchPaths exactly that list is searched (an empty list or $null: no folder).
        Roots (in the order given) tell Path, Exists, Searched and TimedOut. A root is not searched when it
        is a link, lies below a link, is not on a fixed drive or cannot be read. Projects holds the outer
        projects, largest first. The object also tells TotalBytes, SelectAllBytes, SizeComplete,
        SkippedUnverified (candidates that could not be checked), UnsearchedFolders, WhitelistUnreadable
        (nothing is offered then) and Complete (false when any limit, unsearched root or folder,
        unmeasured size, unchecked candidate or unreadable whitelist took away from the result).
        MaxSecondsPerRoot limits the search of one root, MaxTotalSeconds the whole run; both are checked
        between steps, so a running walk or git query still ends first. MaxSizeFiles above 0 limits the
        files counted for a size. Writes nothing, asks nothing, removes nothing, and calls no command
        that changes anything; the only process it starts is git for the two read-only queries.
    #>
    [CmdletBinding()]
    param(
        [string[]]$SearchPaths,
        [int]$MaxDepth = 4,
        [int]$MaxSecondsPerRoot = 15,
        [int]$MaxTotalSeconds = 120,
        [int]$MaxSizeFiles = 50000
    )

    $ErrorActionPreference = 'Stop'
    $total = [System.Diagnostics.Stopwatch]::StartNew()
    $table = Get-SwPurgeArtifactTable
    $caseless = [System.StringComparer]::OrdinalIgnoreCase

    # ---- the roots ----
    if ($PSBoundParameters.ContainsKey('SearchPaths')) { $paths = @($SearchPaths | Where-Object { $null -ne $_ }) }
    else { $paths = @(Get-SwPurgeDefaultRoots) }

    $roots = New-Object 'System.Collections.Generic.List[object]'
    $seenRoots = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList $caseless
    foreach ($entry in $paths) {
        $text = [string]$entry
        $full = $null
        if (Test-SwPurgeFullPath -Path $text) { $full = ConvertTo-SwPurgeFolder -Path $text }
        $shown = $text
        if ($null -ne $full) { $shown = $full }
        if (-not $seenRoots.Add($shown)) { continue }
        $exists = $false
        if ($null -ne $full) { try { $exists = [System.IO.Directory]::Exists($full) } catch { $exists = $false } }
        $roots.Add(@{ Path = $shown; Full = $full; Exists = $exists; Searched = $false; TimedOut = $false })
    }

    $whitelist = $null
    try { $whitelist = Get-SwWhitelistState }
    catch { $whitelist = $null }
    $whitelistUnreadable = ($null -eq $whitelist -or ([bool](Get-SwPurgeField $whitelist 'KeepAll' $true)))
    $now = Get-SwPurgeNow
    $profileFolder = ([string](Get-SwBaseProfileRoot)).Trim()
    $profileFolder = [string](ConvertTo-SwPurgeFolder -Path $profileFolder)

    # ---- the search ----
    $unsearched = 0
    $skipped = 0
    $projectsFound = New-Object 'System.Collections.Generic.Dictionary[string,object]' -ArgumentList $caseless
    $rootIndexOf = @{}
    for ($index = 0; $index -lt $roots.Count; $index++) {
        $root = $roots[$index]
        if (-not $root.Exists) { continue }
        if ($total.Elapsed.TotalSeconds -ge $MaxTotalSeconds) { $root.TimedOut = $true; continue }

        # A link as the root or above it would make Get-SwPathSnapshot refuse every artifact, and the walk
        # would end in silence; a drive that is not fixed has no reliable file identity and no time limit.
        $blocked = $false
        if (Test-SwReparsePoint -Path $root.Full) { $blocked = $true }
        if (-not $blocked) {
            $above = [System.IO.Path]::GetDirectoryName($root.Full)
            $count = 0
            while (-not [string]::IsNullOrEmpty($above) -and $count -lt 512) {
                $count++
                if (Test-SwReparsePoint -Path $above) { $blocked = $true; break }
                $next = [System.IO.Path]::GetDirectoryName($above)
                if ([string]::Equals($next, $above, [System.StringComparison]::Ordinal)) { break }
                $above = $next
            }
        }
        if (-not $blocked -and [string](Get-SwPurgeDriveType -Path $root.Full) -cne 'Fixed') { $blocked = $true }
        if ($blocked) { Write-SwDebug ('search folder not searched: ' + $root.Full); continue }

        $rootClock = [System.Diagnostics.Stopwatch]::StartNew()
        $answer = Find-SwPurgeProjects -Root $root.Full -MaxDepth $MaxDepth -RootClock $rootClock -RootSeconds $MaxSecondsPerRoot `
            -TotalClock $total -TotalSeconds $MaxTotalSeconds -ProfileFolder $profileFolder -Table $table
        if ($answer.RootUnreadable) { Write-SwDebug ('search folder cannot be read: ' + $root.Full); continue }
        $root.Searched = $true
        $root.TimedOut = [bool]$answer.TimedOut
        $unsearched += [int]$answer.Unsearched
        foreach ($project in $answer.Projects) {
            if (-not $projectsFound.ContainsKey([string]$project.Path)) {
                $projectsFound[[string]$project.Path] = $project
                $rootIndexOf[[string]$project.Path] = $index
            }
        }
    }

    # ---- outer and inner projects ----
    # A project inside the folder of another is an inner project and belongs to the outermost one. A
    # search folder takes no inner projects: a stray package.json in a folder of many repositories must
    # not turn them into one line.
    $rootSet = New-Object 'System.Collections.Generic.HashSet[string]' -ArgumentList $caseless
    foreach ($root in $roots) { if ($null -ne $root.Full) { [void]$rootSet.Add([string]$root.Full) } }
    $groups = New-Object 'System.Collections.Generic.Dictionary[string,object]' -ArgumentList $caseless
    $order = New-Object 'System.Collections.Generic.List[string]'
    foreach ($path in $projectsFound.Keys) { $order.Add([string]$path) }
    $order.Sort($caseless)
    foreach ($path in $order) {
        $outer = $path
        $above = [System.IO.Path]::GetDirectoryName($path)
        $count = 0
        while (-not [string]::IsNullOrEmpty($above) -and $count -lt 512) {
            $count++
            if ($projectsFound.ContainsKey($above) -and -not $rootSet.Contains($above)) { $outer = [string]$projectsFound[$above].Path }
            $next = [System.IO.Path]::GetDirectoryName($above)
            if ([string]::Equals($next, $above, [System.StringComparison]::Ordinal)) { break }
            $above = $next
        }
        if (-not $groups.ContainsKey($outer)) { $groups[$outer] = New-Object 'System.Collections.Generic.List[object]' }
        $groups[$outer].Add($projectsFound[$path])
    }

    # ---- the checks ----
    $result = New-Object 'System.Collections.Generic.List[object]'
    $markers = New-Object 'System.Collections.Generic.Dictionary[string,string]' -ArgumentList $caseless
    $limit = [long]$MaxSizeFiles
    $outerPaths = New-Object 'System.Collections.Generic.List[string]'
    foreach ($path in $groups.Keys) { $outerPaths.Add([string]$path) }
    $outerPaths.Sort($caseless)
    $timeIsUp = $false
    foreach ($outerPath in $outerPaths) {
        $members = $groups[$outerPath]
        if ($whitelistUnreadable) { continue }
        if ($timeIsUp -or $total.Elapsed.TotalSeconds -ge $MaxTotalSeconds) {
            $timeIsUp = $true
            foreach ($member in $members) { Set-SwPurgeRootTimedOut -Roots $roots -Index $rootIndexOf[[string]$member.Path] }
            continue
        }

        $artifacts = New-Object 'System.Collections.Generic.List[object]'
        $outerMarker = $null
        foreach ($member in $members) {
            if ([string]::Equals([string]$member.Path, $outerPath, [System.StringComparison]::OrdinalIgnoreCase)) { $outerMarker = [string]$member.Marker }
            $facts = $member.Facts
            $folderPath = [string]$member.Path

            # Name, proof, link, identity and protection.
            $candidates = New-Object 'System.Collections.Generic.List[object]'
            foreach ($name in $facts.Folders) {
                if (-not [regex]::IsMatch($name, '\A[\x20-\x7E]+\z')) { continue }
                $row = $table[$name.ToLowerInvariant()]
                if ($null -eq $row) { continue }
                $artifactPath = Get-SwPurgeChildPath -Folder $folderPath -Name $name
                if (-not (Test-SwPurgeArtifactProof -Facts $facts -Proof ([string]$row.Proof) -ArtifactPath $artifactPath)) { continue }
                if (Test-SwReparsePoint -Path $artifactPath) { Write-SwDebug ('a link is not offered: ' + $artifactPath); continue }
                $snapshot = Get-SwPathSnapshot -Path $artifactPath
                if ($null -eq $snapshot) { Write-SwDebug ('no file identity, not offered: ' + $artifactPath); continue }
                if (-not (Test-SwSafePath -Path $artifactPath -WhitelistState $whitelist)) { Write-SwDebug ('protected or kept, not offered: ' + $artifactPath); continue }
                if (-not (Test-SwPurgeSameFolder -Left ([System.IO.Path]::GetDirectoryName($artifactPath)) -Right $folderPath)) { continue }
                $candidates.Add(@{ Name = $name; Path = $artifactPath; Row = $row; Snapshot = $snapshot; Project = $folderPath })
            }
            if ($candidates.Count -eq 0) { continue }

            # Repository or not, decided without a process.
            if ($total.Elapsed.TotalSeconds -ge $MaxTotalSeconds) { $timeIsUp = $true; $skipped += $candidates.Count; continue }
            $state = Get-SwPurgeRepositoryState -ProjectPath $folderPath -Cache $markers
            if ($state -ceq 'blocked') { $skipped += $candidates.Count; Write-SwDebug ('not checked (version control state unknown): ' + $folderPath); continue }
            $inRepository = ($state -ceq 'git')

            # Git, only inside a repository.
            $verdict = $null
            if ($inRepository) {
                $verdict = @{}
                if ($total.Elapsed.TotalSeconds -ge $MaxTotalSeconds) {
                    $timeIsUp = $true
                    foreach ($candidate in $candidates) { $verdict[[string]$candidate.Name] = 'unverified' }
                }
                else { $verdict = Get-SwPurgeGitVerdict -ProjectPath $folderPath -Names @($candidates | ForEach-Object { [string]$_.Name }) }
            }

            foreach ($candidate in $candidates) {
                if ($inRepository) {
                    $word = [string]$verdict[[string]$candidate.Name]
                    if ($word -ceq 'drop') { continue }
                    if ($word -cne 'offer') { $skipped++; continue }
                }
                # One walk gives the content check and the size.
                if ($total.Elapsed.TotalSeconds -ge $MaxTotalSeconds) { $timeIsUp = $true; $skipped++; continue }
                $tree = Get-SwPurgeTreeInfo -Path ([string]$candidate.Path) -MaxFiles $limit
                if ($tree.Status -ceq 'git') { continue }
                if ($tree.Status -cne 'clean') { $skipped++; continue }

                $row = $candidate.Row
                $noGit = ((-not $inRepository) -and [bool]$row.NoGitMark)
                $artifacts.Add([pscustomobject]@{
                        Path              = [string]$candidate.Path
                        Name              = [string]$candidate.Name
                        Type              = 'Directory'
                        Language          = [string]$row.Language
                        SizeBytes         = [long]$tree.Bytes
                        SizeComplete      = [bool]$tree.Complete
                        RelativePath      = (Get-SwPurgeRelativePath -Folder $outerPath -Path ([string]$candidate.Path))
                        ProjectPath       = [string]$candidate.Project
                        VirtualEnv        = [bool]$row.VirtualEnv
                        NoGit             = [bool]$noGit
                        SelectedByDefault = $false
                        Snapshot          = $candidate.Snapshot
                        InRepository      = [bool]$inRepository
                    })
            }
        }
        if ($timeIsUp) { foreach ($member in $members) { Set-SwPurgeRootTimedOut -Roots $roots -Index $rootIndexOf[[string]$member.Path] } }
        if ($artifacts.Count -eq 0) { continue }

        # The change check, once for the whole outer project.
        $recent = $true
        $reason = 'unverified'
        $remaining = [double]$MaxTotalSeconds - $total.Elapsed.TotalSeconds
        if ($remaining -le 0) { foreach ($member in $members) { Set-SwPurgeRootTimedOut -Roots $roots -Index $rootIndexOf[[string]$member.Path] } }
        else {
            $seconds = [Math]::Min((Get-SwPurgeRecentBudget), $remaining)
            $change = 'unknown'
            try { $change = [string](Get-SwPurgeChangeState -ProjectPath $outerPath -Since $now.AddDays(-7) -ExcludePaths @($artifacts | ForEach-Object { [string]$_.Path }) -Seconds $seconds) }
            catch { $change = 'unknown' }
            if ($change -ceq 'unchanged') { $recent = $false; $reason = $null }
            elseif ($change -ceq 'changed') { $reason = 'changed' }
        }

        $sorted = New-Object 'System.Collections.Generic.List[object]'
        $sorted.AddRange($artifacts)
        $sorted.Sort([System.Comparison[object]]{ param($a, $b) [string]::Compare([string]$a.RelativePath, [string]$b.RelativePath, [System.StringComparison]::OrdinalIgnoreCase) })
        $sum = [long]0
        $whole = $true
        foreach ($artifact in $sorted) {
            $artifact.SelectedByDefault = ((-not $artifact.VirtualEnv) -and (-not $artifact.NoGit) -and (-not $recent))
            $sum += [long]$artifact.SizeBytes
            if (-not $artifact.SizeComplete) { $whole = $false }
        }
        $name = [System.IO.Path]::GetFileName($outerPath)
        if ([string]::IsNullOrEmpty($name)) { $name = $outerPath }
        if ($null -eq $outerMarker) { $outerMarker = '' }
        $result.Add([pscustomobject]@{
                Path         = $outerPath
                Name         = $name
                DisplayPath  = (Get-SwPurgeDisplayPath -Path $outerPath)
                Marker       = $outerMarker
                TotalBytes   = [long]$sum
                SizeComplete = [bool]$whole
                Artifacts    = [object[]]$sorted.ToArray()
                Recent       = [bool]$recent
                RecentReason = $reason
            })
    }

    # ---- the object ----
    $result.Sort([System.Comparison[object]]{
            param($a, $b)
            if ($a.TotalBytes -ne $b.TotalBytes) { if ($a.TotalBytes -gt $b.TotalBytes) { return -1 } else { return 1 } }
            return [string]::Compare([string]$a.Path, [string]$b.Path, [System.StringComparison]::OrdinalIgnoreCase)
        })
    $totalBytes = [long]0
    $selectBytes = [long]0
    $sizeComplete = $true
    foreach ($project in $result) {
        $totalBytes += [long]$project.TotalBytes
        if (-not $project.SizeComplete) { $sizeComplete = $false }
        foreach ($artifact in $project.Artifacts) { if ($artifact.SelectedByDefault) { $selectBytes += [long]$artifact.SizeBytes } }
    }
    $complete = ($sizeComplete -and $skipped -eq 0 -and $unsearched -eq 0 -and -not $whitelistUnreadable)
    $rootRows = New-Object 'System.Collections.Generic.List[object]'
    foreach ($root in $roots) {
        if ($root.TimedOut -or ($root.Exists -and -not $root.Searched)) { $complete = $false }
        $rootRows.Add([pscustomobject]@{ Path = [string]$root.Path; Exists = [bool]$root.Exists; Searched = [bool]$root.Searched; TimedOut = [bool]$root.TimedOut })
    }
    return [pscustomobject]@{
        Projects            = [object[]]$result.ToArray()
        TotalBytes          = [long]$totalBytes
        Roots               = [object[]]$rootRows.ToArray()
        SkippedUnverified   = [int]$skipped
        UnsearchedFolders   = [int]$unsearched
        WhitelistUnreadable = [bool]$whitelistUnreadable
        Complete            = [bool]$complete
        SelectAllBytes      = [long]$selectBytes
        SizeComplete        = [bool]$sizeComplete
    }
}

# The old name of the preview, kept as a function (not an alias, so that a mock of either name behaves)
# until sw check calls the new one. It forwards only the parameters that were given, so that no
# -SearchPaths means the standard folders.
function Get-SweeprPurgePreview {
    [CmdletBinding()]
    param(
        [string[]]$SearchPaths,
        [int]$MaxDepth = 4,
        [int]$MaxSecondsPerRoot = 15,
        [int]$MaxTotalSeconds = 120,
        [int]$MaxSizeFiles = 50000
    )

    $forward = @{}
    foreach ($key in @($PSBoundParameters.Keys)) { $forward[$key] = $PSBoundParameters[$key] }
    Get-SwPurgePreview @forward
}

$script:SWEEPR_CLEAN_PROJECTS_LOADED = $true
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
